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

# Package 1 representative video per category + manifest.json for GitHub CI real-video testing.
$dataSrc = Join-Path $openscopyDir 'data'
$dataZip = Join-Path $OutDir 'openscopy_ci_mini_data.zip'
if (Test-Path $dataZip) { Remove-Item -Force $dataZip }

$stageData = Join-Path $OutDir '_stage_data'
if (Test-Path $stageData) { Remove-Item -Recurse -Force $stageData }
New-Item -ItemType Directory -Force -Path $stageData | Out-Null
if (Test-Path (Join-Path $dataSrc 'manifest.json')) {
  Copy-Item (Join-Path $dataSrc 'manifest.json') $stageData -Force
}
Get-ChildItem $dataSrc -Directory | ForEach-Object {
  $catDir = Join-Path $stageData $_.Name
  New-Item -ItemType Directory -Force -Path $catDir | Out-Null
  $firstVid = Get-ChildItem $_.FullName -Filter '*.mp4' | Sort-Object Length | Select-Object -First 1
  if ($firstVid) {
    Copy-Item $firstVid.FullName $catDir -Force
  }
}
Compress-Archive -Path "$stageData\*" -DestinationPath $dataZip -Force
Remove-Item -Recurse -Force $stageData

Write-Host "Packaged GitHub CI assets into ${OutDir}:" -ForegroundColor Green
Get-ChildItem $OutDir -Filter '*.zip' | Select-Object Name, @{N='SizeMB';E={[Math]::Round($_.Length / 1MB, 2)}} | Format-Table -AutoSize
Write-Host "Upload to GitHub Release with:" -ForegroundColor Cyan
Write-Host "  gh release create $ReleaseTag `"$modelZip`" `"$dataZip`" --title `"OpenScopy CI Assets ($ReleaseTag)`" --notes `"INT8 V5 model and mini real microscopy video fixtures for GitHub Actions CI.`""
