param(
  [Parameter(Mandatory = $true)]
  [string]$InstallerPath,
  [string]$InstallDir = ''
)

$ErrorActionPreference = 'Stop'

$InstallerPath = (Resolve-Path $InstallerPath).Path
if (-not (Test-Path $InstallerPath)) {
  throw "Installer not found: $InstallerPath"
}

if (-not $InstallDir) {
  $InstallDir = Join-Path $env:TEMP ("openscopy_install_smoke_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
}
if (Test-Path $InstallDir) {
  Remove-Item -Recurse -Force $InstallDir
}

Write-Host "[1/4] Running silent per-user install to $InstallDir..."
$installLog = "$InstallDir.install.log"
$installArgString = "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /CURRENTUSER /DIR=`"$InstallDir`" /LOG=`"$installLog`" /TASKS="
$proc = Start-Process -FilePath $InstallerPath -ArgumentList $installArgString -Wait -PassThru
if ($proc.ExitCode -ne 0) {
  if (Test-Path $installLog) {
    Write-Host "=== Inno Setup Install Log ==="
    Get-Content $installLog | Select-Object -Last 60 | ForEach-Object { Write-Host $_ }
  }
  throw "Silent installation failed with exit code $($proc.ExitCode)"
}
if (Test-Path $installLog) { Remove-Item -Force $installLog -ErrorAction SilentlyContinue }

try {
  Write-Host "[2/4] Asserting installed files, runtime DLLs, and uninstaller..."
  $expectedFiles = @(
    'openscopy_studio.exe',
    'openscopy_cli.exe',
    'openscopy_c_api.dll',
    'flutter_windows.dll',
    'vcruntime140.dll',
    'vcruntime140_1.dll',
    'msvcp140.dll',
    'LICENSE',
    'NOTICE',
    'samples\01_eyepiece_live_demo.mp4',
    'samples\02_pollen_focus_sweep_demo.mp4',
    'samples\03_darkfield_crystal_demo.mp4',
    'unins000.exe'
  )
  foreach ($rel in $expectedFiles) {
    $fp = Join-Path $InstallDir $rel
    if (-not (Test-Path $fp)) {
      throw "Install verification FAILED: missing expected file '$rel' under $InstallDir"
    }
  }

  Write-Host "[3/4] Running installed openscopy_cli.exe smoke check..."
  $cliExe = Join-Path $InstallDir 'openscopy_cli.exe'
  $sampleClip = Join-Path $InstallDir 'samples\02_pollen_focus_sweep_demo.mp4'
  $jsonOut = & $cliExe advise --input $sampleClip
  if ($LASTEXITCODE -ne 0) {
    throw "Installed openscopy_cli.exe exited with code $LASTEXITCODE"
  }
  $parsed = ($jsonOut -join "`n") | ConvertFrom-Json
  if (-not $parsed) {
    throw "Installed openscopy_cli.exe returned empty or invalid JSON."
  }
  Write-Host "  CLI advise succeeded on installed sample clip."
} finally {
  $uninstaller = Join-Path $InstallDir 'unins000.exe'
  if (Test-Path $uninstaller) {
    Write-Host "[4/4] Running silent uninstall..."
    $uproc = Start-Process -FilePath $uninstaller -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') -Wait -PassThru
    if ($uproc.ExitCode -ne 0) {
      throw "Silent uninstall failed with exit code $($uproc.ExitCode)"
    }
    # Inno Setup uninstaller spawns a temp copy before deleting unins000.exe; wait until files clear.
    $deadline = (Get-Date).AddSeconds(30)
    while ((Test-Path (Join-Path $InstallDir 'openscopy_studio.exe')) -and ((Get-Date) -lt $deadline)) {
      Start-Sleep -Milliseconds 300
    }
    if (Test-Path (Join-Path $InstallDir 'openscopy_studio.exe')) {
      throw "Uninstall verification FAILED: openscopy_studio.exe still exists under $InstallDir"
    }
    if (Test-Path $InstallDir) {
      Remove-Item -Recurse -Force $InstallDir -ErrorAction SilentlyContinue
    }
  }
}

Write-Host "SUCCESS: Installer passed silent install, file/runtime checks, CLI smoke test, and silent uninstall." -ForegroundColor Green
