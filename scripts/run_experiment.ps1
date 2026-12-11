<#
  run_experiment.ps1

  Trainiert ein Modell, wertet es aus (Float + INT8) und legt alles in
  runs\<lauf>\ ab. Jeder Lauf wird zusaetzlich als eine Zeile in
  runs\experimente.md eingetragen.

  Die aktiven Dateien bleiben unveraendert:
    artifacts\nids_mlp.pt, artifacts\*.json, weights\generated\, rtl\include\fnn_params.vh
  Ein Experiment ueberschreibt also nicht das Modell, das gerade fuer
  Simulation und FPGA gilt.

  Aufruf (im Repo-Ordner, ohne venv-Aktivierung):
    powershell -ExecutionPolicy Bypass -File scripts\run_experiment.ps1 -Epochs 40
    powershell -ExecutionPolicy Bypass -File scripts\run_experiment.ps1 -Layers 10,16,1 -Epochs 30 -Note "breiter"

  Parameter:
    -Layers  Netzgroesse, z.B. 10,6,1 (erste Zahl = Features, bei 10 lassen)
    -Epochs  Anzahl Durchlaeufe durch die Trainingsdaten (Standard 15)
    -Batch   Batch-Groesse (Standard 256)
    -Lr      Lernrate (Standard 0.001)
    -Note    freie Notiz fuer die Tabelle

  Inhalt von runs\<lauf>\:
    nids_mlp.pt            trainiertes Float-Modell
    features.json, selected_features.json
    weights\               weights.mem, biases.mem, fnn_params.vh, preprocess.json, export_meta.txt
    run.log                komplette Konsolenausgabe

  Einen Lauf als aktives Modell uebernehmen (fuer Simulation/FPGA):
    Copy-Item runs\<lauf>\nids_mlp.pt artifacts\nids_mlp.pt
    python sw\deploy.py
    python sw\generate_test_vectors.py
#>
param(
    [string[]]$Layers = @("10", "6", "1"),
    [int]$Epochs = 15,
    [int]$Batch = 256,
    [string]$Lr = "0.001",
    [string]$Note = ""
)

$ErrorActionPreference = "Continue"

# Repo-Ordner finden (Skript liegt in scripts\ oder direkt im Repo)
if (Test-Path (Join-Path $PSScriptRoot "sw")) {
    $root = $PSScriptRoot
} else {
    $root = Split-Path -Parent $PSScriptRoot
}
Set-Location $root

$py = Join-Path $root ".venv\Scripts\python.exe"
if (-not (Test-Path $py)) {
    Write-Host "Python der venv nicht gefunden: $py" -ForegroundColor Red
    exit 1
}
$env:PYTHONPATH = "sw"
$env:PYTHONUNBUFFERED = "1"   # Ausgabe live anzeigen statt am Ende
$env:PYTHONIOENCODING = "utf-8" # sonst Absturz bei Sonderzeichen (z.B. Pfeil in deploy.py), wenn die Ausgabe umgeleitet wird
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# Lauf-Ordner anlegen, z.B. runs\2026-12-09_1430_10-6-1_e40
$layersStr  = (($Layers -join ",") -replace "\s", "")
$stamp      = Get-Date -Format "yyyy-MM-dd_HHmm"
$runName    = "{0}_{1}_e{2}" -f $stamp, ($layersStr -replace ",", "-"), $Epochs
$runsDir    = Join-Path $root "runs"
$runDir     = Join-Path $runsDir $runName
$weightsDir = Join-Path $runDir "weights"
New-Item -ItemType Directory -Force -Path $weightsDir | Out-Null
$log = Join-Path $runDir "run.log"

# Fuehrt ein Python-Skript aus, zeigt die Ausgabe live, schreibt sie ins Log
# und gibt alle Zeilen zurueck.
function Invoke-Step {
    param([string]$Title, [string[]]$PyArgs)
    $header = "===== {0}: python {1}" -f $Title, ($PyArgs -join " ")
    Write-Host ""
    Write-Host $header -ForegroundColor Cyan
    Add-Content -Path $log -Value $header -Encoding UTF8
    $lines = New-Object System.Collections.Generic.List[string]
    & $py @PyArgs 2>&1 | ForEach-Object {
        $line = "$_"
        Write-Host $line
        Add-Content -Path $log -Value $line -Encoding UTF8
        $lines.Add($line)
    }
    if ($LASTEXITCODE -ne 0) {
        throw ("{0} fehlgeschlagen (Exit-Code {1}), Details in {2}" -f $Title, $LASTEXITCODE, $log)
    }
    return ,$lines
}

# Holt die Zahl aus der letzten Zeile, die zum Muster passt
function Get-Value {
    param($Lines, [string]$Pattern)
    $m = $Lines | Select-String -Pattern $Pattern | Select-Object -Last 1
    if ($m) { return $m.Matches[0].Groups[1].Value }
    return "?"
}

# Aktive Dateien sichern, damit das Experiment sie nicht ueberschreibt
$protect = @(
    (Join-Path $root "artifacts\nids_mlp.pt"),
    (Join-Path $root "artifacts\features.json"),
    (Join-Path $root "artifacts\selected_features.json"),
    (Join-Path $root "rtl\include\fnn_params.vh")
)
$backup = @{}
foreach ($f in $protect) {
    if (Test-Path $f) { $backup[$f] = [System.IO.File]::ReadAllBytes($f) }
}

try {
    # 1) Training (Float)
    $trainOut = Invoke-Step -Title "Training" -PyArgs @(
        "sw\train.py", "--layers", $layersStr, "--epochs", "$Epochs", "--batch", "$Batch", "--lr", $Lr)

    $ckptRun = Join-Path $runDir "nids_mlp.pt"
    Copy-Item (Join-Path $root "artifacts\nids_mlp.pt") $ckptRun
    foreach ($j in @("features.json", "selected_features.json")) {
        $src = Join-Path $root "artifacts\$j"
        if (Test-Path $src) { Copy-Item $src (Join-Path $runDir $j) }
    }

    # 2) Float-Genauigkeit auf dem offiziellen Testsatz
    $evalOut = Invoke-Step -Title "Evaluation (Float)" -PyArgs @("sw\eval.py", "--ckpt", $ckptRun)

    # 3) INT8-Quantisierung, ROMs in den Lauf-Ordner statt nach weights\generated
    $depOut = Invoke-Step -Title "Quantisierung (INT8)" -PyArgs @(
        "sw\deploy.py", "--ckpt", $ckptRun, "--out", $weightsDir)
    Copy-Item (Join-Path $root "rtl\include\fnn_params.vh") (Join-Path $weightsDir "fnn_params.vh")
}
finally {
    # Aktive Dateien wiederherstellen (auch wenn ein Schritt fehlschlaegt)
    foreach ($f in $backup.Keys) { [System.IO.File]::WriteAllBytes($f, $backup[$f]) }
}

# Kennzahlen aus der Ausgabe holen
$loss   = Get-Value $trainOut 'loss=([0-9.]+)'
$valAcc = Get-Value $trainOut 'val_acc=([0-9.]+)'
$fTest  = Get-Value $evalOut  'Float test accuracy: ([0-9.]+)'
$fResc  = Get-Value $depOut   'after Q1\.7 rescale: ([0-9.]+)'
$int8   = Get-Value $depOut   'INT8 accuracy on \d+ test samples: ([0-9.]+)'
$match  = Get-Value $depOut   'INT8 match rate[^:]*: ([0-9.]+)'

# Zeile in runs\experimente.md anhaengen (Datei wird beim ersten Mal angelegt)
$md = Join-Path $runsDir "experimente.md"
if (-not (Test-Path $md)) {
    $head = @(
        "# Experimente",
        "",
        "Automatisch erzeugt von scripts\run_experiment.ps1. Werte als Anteil (0.8090 = 80,90 %).",
        "",
        "| Lauf | Layers | Epochen | Batch | LR | Loss | val_acc | Float Test | Float nach Rescale | INT8 Test | INT8 = Float | Notiz |",
        "|---|---|---|---|---|---|---|---|---|---|---|---|"
    )
    Set-Content -Path $md -Value $head -Encoding UTF8
}
$row = "| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} | {10} | {11} |" -f `
    $runName, $layersStr, $Epochs, $Batch, $Lr, $loss, $valAcc, $fTest, $fResc, $int8, $match, $Note
Add-Content -Path $md -Value $row -Encoding UTF8

Write-Host ""
Write-Host "===== Fertig: $runName" -ForegroundColor Green
Write-Host ("Float Test {0} | Float nach Rescale {1} | INT8 Test {2} | INT8 = Float {3}" -f $fTest, $fResc, $int8, $match)
Write-Host "Ordner:  $runDir"
Write-Host "Tabelle: $md"
