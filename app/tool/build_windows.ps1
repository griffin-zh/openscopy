param(
  [ValidateSet('Release', 'Debug')]
  [string]$Config = 'Release',
  [switch]$Run,
  [switch]$UseCnMirror,
  [switch]$NoCnMirror,
  [string]$BuildName = '',
  [string]$BuildNumber = '',
  [string]$FlutterRoot = '',
  [string]$VsDir = ''
)

$ErrorActionPreference = 'Stop'

function Resolve-FlutterRoot([string]$ExplicitRoot) {
  if ($ExplicitRoot -and (Test-Path (Join-Path $ExplicitRoot 'bin\flutter.bat'))) {
    return $ExplicitRoot
  }
  if ($env:FLUTTER_ROOT -and (Test-Path (Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat'))) {
    return $env:FLUTTER_ROOT
  }
  $cmd = Get-Command flutter.bat -ErrorAction SilentlyContinue
  if (-not $cmd) { $cmd = Get-Command flutter -ErrorAction SilentlyContinue }
  if ($cmd -and $cmd.Source) {
    $binDir = Split-Path -Parent $cmd.Source
    $root = Split-Path -Parent $binDir
    if (Test-Path (Join-Path $root 'bin\flutter.bat')) { return $root }
  }
  foreach ($cand in @('C:\src\flutter', "$env:USERPROFILE\flutter", 'D:\tools\flutter')) {
    if ($cand -and (Test-Path (Join-Path $cand 'bin\flutter.bat'))) { return $cand }
  }
  throw "Flutter SDK not found. Add flutter to PATH, set FLUTTER_ROOT, or pass -FlutterRoot <path>."
}

function Resolve-VsInstallDir([string]$ExplicitVsDir) {
  if ($ExplicitVsDir -and (Test-Path (Join-Path $ExplicitVsDir 'VC\Auxiliary\Build\vcvars64.bat'))) {
    return $ExplicitVsDir
  }
  if ($env:VSINSTALLDIR -and (Test-Path (Join-Path $env:VSINSTALLDIR 'VC\Auxiliary\Build\vcvars64.bat'))) {
    return $env:VSINSTALLDIR.TrimEnd('\')
  }
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path $vswhere) {
    $found = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null | Select-Object -First 1
    if ($found -and (Test-Path (Join-Path $found 'VC\Auxiliary\Build\vcvars64.bat'))) {
      return $found
    }
  }
  foreach ($cand in @(
    'C:\Program Files\Microsoft Visual Studio\2022\Community',
    'C:\Program Files\Microsoft Visual Studio\2022\Professional',
    'C:\Program Files\Microsoft Visual Studio\2022\Enterprise',
    'C:\Program Files\Microsoft Visual Studio\2022\BuildTools',
    'D:\tools\VS_2022\Community'
  )) {
    if (Test-Path (Join-Path $cand 'VC\Auxiliary\Build\vcvars64.bat')) { return $cand }
  }
  throw "Visual Studio 2022 C++ toolchain (vcvars64.bat) not found. Install Desktop development with C++ or pass -VsDir <path>."
}

$FlutterRoot = Resolve-FlutterRoot $FlutterRoot
$VsDir = Resolve-VsInstallDir $VsDir
$vcvars = Join-Path $VsDir 'VC\Auxiliary\Build\vcvars64.bat'

$appDir = Split-Path -Parent $PSScriptRoot
$env:PATH = "$FlutterRoot\bin;$env:PATH"
$useMirror = (-not $NoCnMirror) -and (-not $env:GITHUB_ACTIONS) -and ($UseCnMirror -or ((Get-Culture).Name -like 'zh*'))
if ($useMirror) {
  if (-not $env:PUB_HOSTED_URL) { $env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn' }
  if (-not $env:FLUTTER_STORAGE_BASE_URL) { $env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn' }
}

Push-Location $appDir
try {
  Write-Host "[1/4] Syncing Dart packages and Windows plugin config..."
  & flutter pub get
  if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed ($LASTEXITCODE)" }

  # Flutter writes generated_config.cmake and .plugin_symlinks before checking vswhere.
  $modeFlag = if ($Config -eq 'Debug') { '--debug' } else { '--release' }
  $cfgArgs = @('build', 'windows', $modeFlag, '--config-only')
  if ($BuildName) { $cfgArgs += @('--build-name', $BuildName.TrimStart('v', 'V')) }
  if ($BuildNumber) { $cfgArgs += @('--build-number', $BuildNumber) }
  $prevPref = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  & flutter @cfgArgs 2>&1 | Out-Null
  $ErrorActionPreference = $prevPref

  $genConfig = Join-Path $appDir 'windows\flutter\ephemeral\generated_config.cmake'
  if (-not (Test-Path $genConfig)) {
    throw "Missing $genConfig after flutter config step."
  }

  $srcDir = (Join-Path $appDir 'windows') -replace '\\', '/'
  $buildDir = (Join-Path $appDir 'build\windows\x64') -replace '\\', '/'
  $installDirWin = Join-Path $appDir "build\windows\x64\runner\$Config"
  $installDir = $installDirWin -replace '\\', '/'

  # Remove any stale in-bundle workspace directory so portable builds remain clean.
  $staleWs = Join-Path $installDirWin 'workspace'
  if (Test-Path $staleWs) {
    Remove-Item -Recurse -Force $staleWs
  }

  Write-Host "[2/4] Configuring CMake (Ninja Multi-Config, MSVC via vcvars64)..."
  $cfgCmd = "call `"$vcvars`" >nul && cmake -S `"$srcDir`" -B `"$buildDir`" -G `"Ninja Multi-Config`" -DFLUTTER_TARGET_PLATFORM=windows-x64 -DCMAKE_INSTALL_PREFIX=`"$installDir`""
  & cmd /c $cfgCmd
  if ($LASTEXITCODE -ne 0) { throw "CMake configure failed ($LASTEXITCODE)" }

  Write-Host "[3/4] Running flutter_assemble and building $Config..."
  $libmpvImp = Join-Path $appDir 'build\windows\x64\libmpv\libmpv.dll.a'
  $angleImp = Join-Path $appDir 'build\windows\x64\ANGLE\lib\libEGL.dll.lib'
  if ((-not (Test-Path $libmpvImp)) -or (-not (Test-Path $angleImp))) {
    # media_kit omits Ninja BYPRODUCTS on its archive extract custom targets; run them before full graph build.
    $extCmd = "call `"$vcvars`" >nul && cmake --build `"$buildDir`" --config $Config --target media_kit_libs_windows_video_LIBMPV_EXTRACT media_kit_libs_windows_video_ANGLE_EXTRACT"
    & cmd /c $extCmd
  }
  $bldCmd = "call `"$vcvars`" >nul && cmake --build `"$buildDir`" --config $Config --target flutter_assemble && cmake --build `"$buildDir`" --config $Config"
  & cmd /c $bldCmd
  if ($LASTEXITCODE -ne 0) { throw "CMake build failed ($LASTEXITCODE)" }

  Write-Host "[4/4] Installing portable bundle to $installDir..."
  $instCmd = "call `"$vcvars`" >nul && cmake --install `"$buildDir`" --config $Config --prefix `"$installDir`""
  & cmd /c $instCmd
  if ($LASTEXITCODE -ne 0) { throw "CMake install failed ($LASTEXITCODE)" }

  $exe = Join-Path $installDirWin 'openscopy_studio.exe'
  if (-not (Test-Path $exe)) { throw "Expected executable not found: $exe" }
  Write-Host "Built successfully: $exe" -ForegroundColor Green

  if ($Run) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.WorkingDirectory = Split-Path -Parent $exe
    $psi.UseShellExecute = $false
    [void][System.Diagnostics.Process]::Start($psi)
  }
} finally {
  Pop-Location
}
