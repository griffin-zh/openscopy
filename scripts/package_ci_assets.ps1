param(
  [string]$OutDir = '',
  [string]$ReleaseTag = 'ci-assets-v1'
)

$ErrorActionPreference = 'Stop'
$openscopyDir = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path $openscopyDir 'build-ci-assets'
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$modelSrc = Join-Path $openscopyDir 'models\v5_acc_1024'
if (-not (Test-Path (Join-Path $modelSrc 'model_manifest.json'))) {
  throw "Model manifest not found at $modelSrc"
}

$modelZip = Join-Path $OutDir 'openscopy_v5_int8_model.zip'
if (Test-Path $modelZip) { Remove-Item -Force $modelZip }

# Package manifest + taxonomy + dual-variant ONNX weights (FP16 for GPU, INT8 QDQ for CPU fallback).
$stageModel = Join-Path $OutDir '_stage_model'
if (Test-Path $stageModel) { Remove-Item -Recurse -Force $stageModel }
New-Item -ItemType Directory -Force -Path $stageModel | Out-Null
Copy-Item (Join-Path $modelSrc 'model_manifest.json') $stageModel -Force
if (Test-Path (Join-Path $modelSrc 'taxonomy.json')) {
  Copy-Item (Join-Path $modelSrc 'taxonomy.json') $stageModel -Force
}
Get-ChildItem $modelSrc -Filter '*.onnx' | ForEach-Object {
  Copy-Item $_.FullName $stageModel -Force
}
Compress-Archive -Path "$stageModel\*" -DestinationPath $modelZip -Force
Remove-Item -Recurse -Force $stageModel

# Package required FFI/golden fixtures + 1 representative clip per category for GitHub CI real-media testing.
$dataSrc = Join-Path $openscopyDir 'data'
if (-not (Test-Path $dataSrc)) {
  $dataSrc = Join-Path (Split-Path -Parent $openscopyDir) 'data\openscopy\data'
}
$dataZip = Join-Path $OutDir 'openscopy_ci_mini_data.zip'
if (Test-Path $dataZip) { Remove-Item -Force $dataZip }

$stageData = Join-Path $OutDir '_stage_data'
if (Test-Path $stageData) { Remove-Item -Recurse -Force $stageData }
New-Item -ItemType Directory -Force -Path $stageData | Out-Null
if (Test-Path (Join-Path $dataSrc 'manifest.json')) {
  Copy-Item (Join-Path $dataSrc 'manifest.json') $stageData -Force
}

# Exact files required by C++ V5 ORT golden test (test_core.cpp) and Flutter FFI integration test.
$requiredFiles = @(
  'golden_v5\inputs\01_tardigrade.png',
  '02_eyepiece_crop\01_1vvde5q_my_first_tardigrade.mp4',
  '03_focus_stack\01_1tph0vj_pretty_pollen_or_medieval_ma.mp4'
)
foreach ($rel in $requiredFiles) {
  $srcFile = Join-Path $dataSrc $rel
  if (-not (Test-Path $srcFile)) {
    throw "Required CI fixture missing: $srcFile"
  }
  $dstFile = Join-Path $stageData $rel
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dstFile) | Out-Null
  Copy-Item $srcFile $dstFile -Force
}

# Add 1 compact representative video for remaining video categories (keep CI zip lightweight).
foreach ($cat in @('01_simple_isp', '04_darkfield_polarized', '05_water_id_ml')) {
  $srcCat = Join-Path $dataSrc $cat
  if (-not (Test-Path $srcCat)) { continue }
  $firstVid = Get-ChildItem $srcCat -Filter '*.mp4' | Sort-Object Length | Select-Object -First 1
  if ($firstVid) {
    $dstCat = Join-Path $stageData $cat
    New-Item -ItemType Directory -Force -Path $dstCat | Out-Null
    Copy-Item $firstVid.FullName $dstCat -Force
  }
}

# Add a compact 12-frame slice of a real 16-bit TIFF sequence for timelapse/sequence CI coverage.
$seqSrc = Join-Path $dataSrc '06_timelapse_scale\04_ctc_phc_u373_28h45m_seq'
if (Test-Path $seqSrc) {
  $seqDst = Join-Path $stageData '06_timelapse_scale\04_ctc_phc_u373_28h45m_seq'
  New-Item -ItemType Directory -Force -Path $seqDst | Out-Null
  Get-ChildItem $seqSrc -File | Sort-Object Name | Select-Object -First 12 | ForEach-Object {
    Copy-Item $_.FullName $seqDst -Force
  }
}

Compress-Archive -Path "$stageData\*" -DestinationPath $dataZip -Force
Remove-Item -Recurse -Force $stageData

Write-Host "Packaged GitHub CI assets into ${OutDir}:" -ForegroundColor Green
Get-ChildItem $OutDir -Filter '*.zip' | Select-Object Name, @{N='SizeMB';E={[Math]::Round($_.Length / 1MB, 2)}} | Format-Table -AutoSize
Write-Host "Upload to GitHub Release with:" -ForegroundColor Cyan
Write-Host "  gh release create $ReleaseTag `"$modelZip`" `"$dataZip`" --title `"OpenScopy CI Assets ($ReleaseTag)`" --notes `"INT8 V5 model and mini real microscopy video fixtures for GitHub Actions CI.`""
