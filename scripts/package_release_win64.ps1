param(
  [string]$Version = '0.1.0',
  [string]$ReleaseDir = '',
  [string]$OutDir = '',
  [string]$StageOutDir = '',
  [string]$VsDir = '',
  [switch]$SkipZip,
  [int]$MaxUnzippedMB = 185
)

$ErrorActionPreference = 'Stop'

function Resolve-VcRedistCrtDir([string]$ExplicitVsDir) {
  $roots = New-Object System.Collections.Generic.List[string]
  if ($env:VCToolsRedistDir -and (Test-Path $env:VCToolsRedistDir)) {
    $roots.Add($env:VCToolsRedistDir.TrimEnd('\'))
  }
  $vsCandidates = New-Object System.Collections.Generic.List[string]
  if ($ExplicitVsDir) { $vsCandidates.Add($ExplicitVsDir.TrimEnd('\')) }
  if ($env:VSINSTALLDIR) { $vsCandidates.Add($env:VSINSTALLDIR.TrimEnd('\')) }
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (Test-Path $vswhere) {
    $found = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null | Select-Object -First 1
    if ($found) { $vsCandidates.Add($found.TrimEnd('\')) }
  }
  foreach ($cand in @(
    'C:\Program Files\Microsoft Visual Studio\2022\Enterprise',
    'C:\Program Files\Microsoft Visual Studio\2022\Professional',
    'C:\Program Files\Microsoft Visual Studio\2022\Community',
    'C:\Program Files\Microsoft Visual Studio\2022\BuildTools',
    'D:\tools\VS_2022\Community'
  )) {
    $vsCandidates.Add($cand)
  }

  foreach ($vs in ($vsCandidates | Select-Object -Unique)) {
    $msvcRedist = Join-Path $vs 'VC\Redist\MSVC'
    if (Test-Path $msvcRedist) {
      # Pick newest versioned VC redist directory first.
      $verDirs = Get-ChildItem -Directory $msvcRedist -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^\d+\.\d+' } |
        Sort-Object Name -Descending
      foreach ($vd in $verDirs) { $roots.Add($vd.FullName) }
    }
  }

  foreach ($root in ($roots | Select-Object -Unique)) {
    $x64Dir = Join-Path $root 'x64'
    if (Test-Path $x64Dir) {
      $crtDir = Get-ChildItem -Directory $x64Dir -Filter 'Microsoft.VC14*.CRT' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending |
        Select-Object -First 1
      if ($crtDir -and (Test-Path (Join-Path $crtDir.FullName 'vcruntime140.dll'))) {
        return $crtDir.FullName
      }
    }
  }
  return ''
}

$Version = $Version.Trim().TrimStart('v', 'V')
if (-not ($Version -match '^\d+\.\d+\.\d+([\-+][0-9A-Za-z\.-]+)?$')) {
  throw "Invalid semantic version '$Version'. Expected format like 0.1.0 or 0.1.0-rc.1."
}

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $ReleaseDir) {
  $ReleaseDir = Join-Path $repoRoot 'app\build\windows\x64\runner\Release'
}
if (-not $OutDir) {
  $OutDir = Join-Path $repoRoot 'dist'
}

if (-not (Test-Path (Join-Path $ReleaseDir 'openscopy_studio.exe'))) {
  throw "Release executable not found in $ReleaseDir. Build the Windows Release bundle first."
}

$pkgName = "OpenScopy-Studio-v$Version-win64-portable"
$stageRoot = Join-Path $OutDir "_staging_$pkgName"
$stageDir = Join-Path $stageRoot $pkgName
$zipPath = Join-Path $OutDir "$pkgName.zip"

if (Test-Path $stageRoot) { Remove-Item -Recurse -Force $stageRoot }
New-Item -ItemType Directory -Force -Path $stageDir, $OutDir | Out-Null

Write-Host "[1/4] Staging Windows x64 binaries (v$Version) from $ReleaseDir..."
Copy-Item (Join-Path $ReleaseDir '*') $stageDir -Recurse -Force

# Strip developer temp folders, debug symbols, or restricted model weights if present.
foreach ($forbiddenDir in @('workspace', 'openscopy_workspace', 'models')) {
  $p = Join-Path $stageDir $forbiddenDir
  if (Test-Path $p) { Remove-Item -Recurse -Force $p }
}
Get-ChildItem $stageDir -Recurse -File -Include *.onnx,*.pdb,*.exp,*.lib,*.tmp -ErrorAction SilentlyContinue |
  Remove-Item -Force

# Copy latest native openscopy_c_api.dll & openscopy_cli.exe if build-ort-dml exists.
$nativeDir = Join-Path $repoRoot 'build-ort-dml'
if (-not (Test-Path (Join-Path $nativeDir 'openscopy_c_api.dll'))) {
  $nativeDir = Join-Path $repoRoot 'build-installed'
}
if (Test-Path (Join-Path $nativeDir 'openscopy_c_api.dll')) {
  Copy-Item (Join-Path $nativeDir 'openscopy_c_api.dll') $stageDir -Force
}
if (Test-Path (Join-Path $nativeDir 'openscopy_cli.exe')) {
  Copy-Item (Join-Path $nativeDir 'openscopy_cli.exe') $stageDir -Force
}

# Bundle app-local MSVC CRT redistributable DLLs so clean Windows machines run without VS installed.
$crtDir = Resolve-VcRedistCrtDir $VsDir
if (-not $crtDir) {
  throw "MSVC Redistributable CRT directory not found. Install Visual Studio C++ Redistributable tools or pass -VsDir <path>."
}
Write-Host "  Bundling MSVC CRT runtime DLLs from $crtDir"
Copy-Item (Join-Path $crtDir '*.dll') $stageDir -Force

# Copy Apache-2.0 legal notices, bilingual READMEs, and copyright-free procedural demo samples.
foreach ($doc in @('LICENSE', 'NOTICE', 'README.md', 'README_ZH.md')) {
  $srcDoc = Join-Path $repoRoot $doc
  if (-not (Test-Path $srcDoc)) { throw "Missing required legal/documentation file: $srcDoc" }
  Copy-Item $srcDoc $stageDir -Force
}

$samplesSrc = Join-Path $repoRoot 'samples'
if (-not (Test-Path $samplesSrc)) {
  throw "Missing copyright-free procedural samples directory: $samplesSrc"
}
$samplesDst = Join-Path $stageDir 'samples'
New-Item -ItemType Directory -Force -Path $samplesDst | Out-Null
Copy-Item (Join-Path $samplesSrc '*') $samplesDst -Recurse -Force

Write-Host "[2/4] Running open-source compliance & hygiene assertions..."
$requiredFiles = @(
  'openscopy_studio.exe',
  'openscopy_c_api.dll',
  'flutter_windows.dll',
  'vcruntime140.dll',
  'vcruntime140_1.dll',
  'msvcp140.dll',
  'LICENSE',
  'NOTICE',
  'README.md',
  'README_ZH.md',
  'samples\01_eyepiece_live_demo.mp4',
  'samples\02_pollen_focus_sweep_demo.mp4',
  'samples\03_darkfield_crystal_demo.mp4'
)
foreach ($rel in $requiredFiles) {
  $fp = Join-Path $stageDir $rel
  if (-not (Test-Path $fp)) {
    throw "Hygiene gate FAILED: missing required portable file '$rel'"
  }
}

$leakedOnnx = @(Get-ChildItem $stageDir -Recurse -File -Filter *.onnx -ErrorAction SilentlyContinue)
if ($leakedOnnx.Count -gt 0) {
  throw "Compliance gate FAILED: found $($leakedOnnx.Count) restricted .onnx file(s) inside portable package!"
}
if (Test-Path (Join-Path $stageDir 'workspace')) {
  throw "Hygiene gate FAILED: temporary workspace/ directory found inside portable package!"
}
$leakedRedditClips = @(Get-ChildItem $stageDir -Recurse -File -Filter *_1*.mp4 -ErrorAction SilentlyContinue)
if ($leakedRedditClips.Count -gt 0) {
  throw "Compliance gate FAILED: unpermitted Reddit fixture clip(s) found inside portable package!"
}

$allFiles = @(Get-ChildItem $stageDir -Recurse -File)
$totalBytes = ($allFiles | Measure-Object -Property Length -Sum).Sum
$totalMB = [math]::Round($totalBytes / 1MB, 2)
Write-Host ("  Verified {0} files, unzipped total = {1} MB (budget <= {2} MB)" -f $allFiles.Count, $totalMB, $MaxUnzippedMB)
if ($totalMB -gt $MaxUnzippedMB) {
  throw "Size gate FAILED: unzipped size $totalMB MB exceeds budget $MaxUnzippedMB MB!"
}

if ($StageOutDir) {
  if (Test-Path $StageOutDir) { Remove-Item -Recurse -Force $StageOutDir }
  New-Item -ItemType Directory -Force -Path $StageOutDir | Out-Null
  Copy-Item (Join-Path $stageDir '*') $StageOutDir -Recurse -Force
  Write-Host "  Exported verified staging directory to $StageOutDir"
}

if (-not $SkipZip) {
  Write-Host "[3/4] Creating portable ZIP archive: $zipPath..."
  if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
  Compress-Archive -Path $stageDir -DestinationPath $zipPath -CompressionLevel Optimal -Force

  $zipMB = [math]::Round((Get-Item $zipPath).Length / 1MB, 2)
  $sha256 = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash
  Set-Content -Path "$zipPath.sha256" -Value "$sha256  $pkgName.zip" -Encoding ASCII
  Write-Host ("SUCCESS: {0} ({1} MB zipped, {2} MB unzipped, SHA256={3})" -f $zipPath, $zipMB, $totalMB, $sha256) -ForegroundColor Green
} else {
  Write-Host "[3/4] Skipped ZIP creation (-SkipZip)."
}

Write-Host "[4/4] Cleaning temporary staging directory..."
Remove-Item -Recurse -Force $stageRoot
