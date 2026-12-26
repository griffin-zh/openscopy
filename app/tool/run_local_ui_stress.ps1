param(
  [int]$Rounds = 2,
  [string]$DataDir = '',
  [string]$ModelDir = '',
  [switch]$HeadlessOnly,
  [switch]$UseCnMirror,
  [switch]$NoCnMirror,
  [string]$FlutterRoot = ''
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
  return ''
}

$appDir = Split-Path -Parent $PSScriptRoot
$openscopyDir = Split-Path -Parent $appDir
if (-not $DataDir) {
  $candData = Join-Path $openscopyDir 'data'
  $candSamples = Join-Path $openscopyDir 'samples'
  $hasRealData = (Test-Path $candData) -and ((Get-ChildItem $candData -Recurse -File -Include *.mp4,*.png,*.tif,*.tiff -ErrorAction SilentlyContinue | Select-Object -First 1) -ne $null)
  if ($hasRealData) {
    $DataDir = $candData
  } elseif (Test-Path $candSamples) {
    $DataDir = $candSamples
  } else {
    $DataDir = $candData
  }
}
if (-not $ModelDir) { $ModelDir = Join-Path $openscopyDir 'models\v5_acc_1024' }

$resolvedFlutter = Resolve-FlutterRoot $FlutterRoot
if ($resolvedFlutter) {
  $env:PATH = "$resolvedFlutter\bin;$env:PATH"
}
$useMirror = (-not $NoCnMirror) -and (-not $env:GITHUB_ACTIONS) -and ($UseCnMirror -or ((Get-Culture).Name -like 'zh*'))
if ($useMirror) {
  if (-not $env:PUB_HOSTED_URL) { $env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn' }
  if (-not $env:FLUTTER_STORAGE_BASE_URL) { $env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn' }
}

$resultsRoot = Join-Path $appDir 'test_results'
$runsRoot = Join-Path $appDir 'build\stress_runs'
New-Item -ItemType Directory -Force -Path $resultsRoot, $runsRoot | Out-Null

$roundSummaries = @()
$resultLines = @()
$origTmp = $env:TMP
$origTemp = $env:TEMP

Push-Location $appDir
try {
  for ($r = 1; $r -le $Rounds; $r++) {
    # Strict per-round isolation: independent workdir, independent TMP/TEMP, independent report file.
    $roundId = "round_${r}_$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())"
    $roundDir = Join-Path $runsRoot $roundId
    $roundTmp = Join-Path $roundDir 'tmp'
    $roundReport = Join-Path $resultsRoot "round_${r}_report.json"
    New-Item -ItemType Directory -Force -Path $roundDir, $roundTmp | Out-Null

    $env:TMP = $roundTmp
    $env:TEMP = $roundTmp
    $env:OPENSCOPY_STRESS_WORKDIR = $roundDir
    $env:OPENSCOPY_STRESS_DATA_DIR = $DataDir
    $env:OPENSCOPY_STRESS_MODEL_DIR = $ModelDir
    $env:OPENSCOPY_STRESS_REPORT_JSON = $roundReport

    Write-Host "=== [UI Stress Round $r/$Rounds] Isolated dir: $roundDir ===" -ForegroundColor Cyan
    & flutter test test/local_data_ui_stress_test.dart -r expanded
    if ($LASTEXITCODE -ne 0) {
      "ui_stress_round_$r=failed" | Add-Content (Join-Path $resultsRoot 'test_result.txt') -Encoding UTF8
      throw "UI stress test failed in round $r (exit code $LASTEXITCODE)"
    }
    if (-not (Test-Path $roundReport)) {
      throw "Missing expected round report file: $roundReport"
    }

    $repObj = Get-Content $roundReport -Raw -Encoding UTF8 | ConvertFrom-Json
    $roundSummaries += $repObj
    $resultLines += "ui_stress_round_${r}=completed"
    Remove-Item -Recurse -Force $roundDir -ErrorAction SilentlyContinue
  }

  # Optional real Win32 Release window folder-tree + live playback smoke verification.
  $relExe = Join-Path $appDir 'build\windows\x64\runner\Release\openscopy_studio.exe'
  if ((-not $HeadlessOnly) -and (Test-Path $relExe) -and (Test-Path $DataDir)) {
    Write-Host "=== [Win32 Live Window Folder-Tree Smoke] Loading $DataDir ===" -ForegroundColor Cyan
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $relExe
    $psi.Arguments = "--load `"$DataDir`""
    $psi.WorkingDirectory = Split-Path -Parent $relExe
    $psi.UseShellExecute = $false
    $proc = [System.Diagnostics.Process]::Start($psi)
    Start-Sleep -Seconds 5
    $proc.Refresh()
    $alive = (-not $proc.HasExited) -and ($proc.MainWindowHandle -ne [IntPtr]::Zero)
    if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force }
    if (-not $alive) {
      throw "Win32 live window folder-tree smoke failed (HasExited=$($proc.HasExited))"
    }
    $resultLines += "win32_folder_tree_window_smoke=completed"
  }

  $summaryJson = @{
    ok = $true
    rounds_requested = $Rounds
    rounds_completed = $roundSummaries.Count
    data_dir = $DataDir
    rounds = $roundSummaries
  } | ConvertTo-Json -Depth 8
  $summaryPath = Join-Path $resultsRoot 'ui_stress_summary.json'
  Set-Content -Path $summaryPath -Value $summaryJson -Encoding UTF8

  $resultLines += "All tests completed"
  $txtPath = Join-Path $resultsRoot 'test_result.txt'
  Set-Content -Path $txtPath -Value ($resultLines -join "`n") -Encoding UTF8
  Write-Host "Stress suite PASSED ($Rounds/$Rounds rounds). Report: $summaryPath" -ForegroundColor Green
} finally {
  $env:TMP = $origTmp
  $env:TEMP = $origTemp
  Remove-Item Env:\OPENSCOPY_STRESS_WORKDIR -ErrorAction SilentlyContinue
  Remove-Item Env:\OPENSCOPY_STRESS_DATA_DIR -ErrorAction SilentlyContinue
  Remove-Item Env:\OPENSCOPY_STRESS_MODEL_DIR -ErrorAction SilentlyContinue
  Remove-Item Env:\OPENSCOPY_STRESS_REPORT_JSON -ErrorAction SilentlyContinue
  Pop-Location
}
