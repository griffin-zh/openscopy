param(
  [ValidateSet('Release', 'Debug')]
  [string]$Config = 'Release',
  [switch]$Run,
  [string]$FlutterRoot = $(if ($env:FLUTTER_ROOT) { $env:FLUTTER_ROOT } else { 'D:\tools\flutter' }),
  [string]$VsDir = 'D:\tools\VS_2022\Community'
)

$ErrorActionPreference = 'Stop'

$appDir = Split-Path -Parent $PSScriptRoot
$vcvars = Join-Path $VsDir 'VC\Auxiliary\Build\vcvars64.bat'
if (-not (Test-Path $vcvars)) {
  throw "vcvars64.bat not found at $vcvars. Pass -VsDir <path-to-VS2022>."
}
if (-not (Test-Path (Join-Path $FlutterRoot 'bin\flutter.bat'))) {
  throw "Flutter SDK not found at $FlutterRoot. Pass -FlutterRoot <path>."
}

$env:PATH = "$FlutterRoot\bin;$env:PATH"
if (-not $env:PUB_HOSTED_URL) { $env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn' }
if (-not $env:FLUTTER_STORAGE_BASE_URL) { $env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn' }

Push-Location $appDir
try {
  Write-Host "[1/4] Syncing Dart packages and Windows plugin config..."
  & flutter pub get
  if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed ($LASTEXITCODE)" }

  # Flutter writes generated_config.cmake and .plugin_symlinks before checking vswhere.
  $modeFlag = if ($Config -eq 'Debug') { '--debug' } else { '--release' }
  $prevPref = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  & flutter build windows $modeFlag --config-only 2>&1 | Out-Null
  $ErrorActionPreference = $prevPref

  $genConfig = Join-Path $appDir 'windows\flutter\ephemeral\generated_config.cmake'
  if (-not (Test-Path $genConfig)) {
    throw "Missing $genConfig after flutter config step."
  }

  $srcDir = (Join-Path $appDir 'windows') -replace '\\', '/'
  $buildDir = (Join-Path $appDir 'build\windows\x64') -replace '\\', '/'
  $installDir = (Join-Path $appDir "build\windows\x64\runner\$Config") -replace '\\', '/'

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

  $exe = Join-Path $appDir "build\windows\x64\runner\$Config\openscope_studio.exe"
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
