param(
  [string]$Version = '0.1.0',
  [string]$ReleaseDir = '',
  [string]$OutDir = '',
  [string]$StageDir = '',
  [string]$IsccPath = '',
  [string]$VsDir = ''
)

$ErrorActionPreference = 'Stop'

function Resolve-IsccPath([string]$ExplicitPath) {
  if ($ExplicitPath -and (Test-Path $ExplicitPath)) {
    return (Resolve-Path $ExplicitPath).Path
  }
  $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
  if (-not $cmd) { $cmd = Get-Command iscc -ErrorAction SilentlyContinue }
  if ($cmd -and $cmd.Source -and (Test-Path $cmd.Source)) {
    return $cmd.Source
  }

  $regKeys = @(
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Inno Setup 6_is1',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Inno Setup 6_is1',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Inno Setup 6_is1'
  )
  foreach ($rk in $regKeys) {
    if (Test-Path $rk) {
      $loc = (Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue).InstallLocation
      if ($loc) {
        $cand = Join-Path $loc 'ISCC.exe'
        if (Test-Path $cand) { return $cand }
      }
    }
  }

  foreach ($cand in @(
    'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
    'C:\Program Files\Inno Setup 6\ISCC.exe',
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    'D:\tools\Inno Setup 6\ISCC.exe'
  )) {
    if ($cand -and (Test-Path $cand)) { return $cand }
  }

  throw "Inno Setup 6 compiler (ISCC.exe) not found. Install Inno Setup 6 (e.g. winget install JRSoftware.InnoSetup) or pass -IsccPath <path>."
}

$Version = $Version.Trim().TrimStart('v', 'V')
if (-not ($Version -match '^(\d+)\.(\d+)\.(\d+)([\-+][0-9A-Za-z\.-]+)?$')) {
  throw "Invalid semantic version '$Version'. Expected format like 0.1.0 or 0.1.0-rc.1."
}
$numericVersion = "$($Matches[1]).$($Matches[2]).$($Matches[3]).0"

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path $repoRoot 'dist'
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$issFile = Join-Path $repoRoot 'packaging\windows\openscopy_studio.iss'
if (-not (Test-Path $issFile)) {
  throw "Missing Inno Setup script: $issFile"
}

$iscc = Resolve-IsccPath $IsccPath
Write-Host "Using Inno Setup compiler: $iscc"

$ownStage = $false
if (-not $StageDir) {
  $ownStage = $true
  $StageDir = Join-Path $OutDir "_installer_stage_v$Version"
  Write-Host "[1/3] Preparing verified staging directory via package_release_win64.ps1..."
  $pkgArgs = @{
    Version     = $Version
    OutDir      = $OutDir
    StageOutDir = $StageDir
    SkipZip     = $true
  }
  if ($ReleaseDir) { $pkgArgs.ReleaseDir = $ReleaseDir }
  if ($VsDir) { $pkgArgs.VsDir = $VsDir }
  & (Join-Path $PSScriptRoot 'package_release_win64.ps1') @pkgArgs
} else {
  if (-not (Test-Path (Join-Path $StageDir 'openscopy_studio.exe'))) {
    throw "Provided StageDir does not contain openscopy_studio.exe: $StageDir"
  }
  Write-Host "[1/3] Reusing verified staging directory: $StageDir"
}

try {
  $setupName = "OpenScopy-Studio-v$Version-win64-setup.exe"
  $setupPath = Join-Path $OutDir $setupName
  if (Test-Path $setupPath) { Remove-Item -Force $setupPath }

  $isccArgs = @(
    "/DAppVersion=$Version",
    "/DAppNumericVersion=$numericVersion",
    "/DStageDir=$((Resolve-Path $StageDir).Path)",
    "/DOutputDir=$((Resolve-Path $OutDir).Path)",
    "/DRepoRoot=$((Resolve-Path $repoRoot).Path)"
  )

  # Enable Simplified Chinese wizard language when the matching .isl file is present.
  $zhCandidates = @(
    (Join-Path $repoRoot 'packaging\windows\languages\ChineseSimplified.isl'),
    (Join-Path (Split-Path -Parent $iscc) 'Languages\ChineseSimplified.isl')
  )
  $zhIsl = $zhCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
  if ($zhIsl) {
    Write-Host "  Enabling Simplified Chinese installer language: $zhIsl"
    $isccArgs += "/DHasChineseSimplified=1"
    $isccArgs += "/DChineseSimplifiedIsl=$zhIsl"
  } else {
    Write-Host "  ChineseSimplified.isl not found; building English installer wizard."
  }

  $isccArgs += $issFile

  Write-Host "[2/3] Compiling Windows installer: $setupName..."
  & $iscc @isccArgs
  if ($LASTEXITCODE -ne 0) {
    throw "ISCC compilation failed with exit code $LASTEXITCODE"
  }
  if (-not (Test-Path $setupPath)) {
    throw "Expected installer executable was not produced: $setupPath"
  }

  $setupMB = [math]::Round((Get-Item $setupPath).Length / 1MB, 2)
  $sha256 = (Get-FileHash -Path $setupPath -Algorithm SHA256).Hash
  Set-Content -Path "$setupPath.sha256" -Value "$sha256  $setupName" -Encoding ASCII

  Write-Host "[3/3] Installer verified."
  Write-Host ("SUCCESS: {0} ({1} MB, SHA256={2})" -f $setupPath, $setupMB, $sha256) -ForegroundColor Green
} finally {
  if ($ownStage -and (Test-Path $StageDir)) {
    Remove-Item -Recurse -Force $StageDir
  }
}
