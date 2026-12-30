# Tests HarnessScratch.ps1, the scratch-folder helper every other harness uses,
# and checks that no harness makes its own temp files without it.

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "HarnessScratch.ps1")

$script:passCount = 0
$script:failCount = 0
function Test-Assert {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        Write-Host ("  [PASS] " + $Message) -ForegroundColor Green
        $script:passCount++
    } else {
        Write-Host ("  [FAIL] " + $Message) -ForegroundColor Red
        $script:failCount++
    }
}

$scratchDir = New-HarnessScratchDir -Prefix "scratchhelper-harness"
# Not indented: the matching finally at the end of this file deletes $scratchDir.
try {
Write-Host ("Scratch dir: " + $scratchDir) -ForegroundColor DarkGray

# ==============================================================================
#  Scenario A: create and remove
# ==============================================================================
Write-Host "=== Scenario A: create and remove ===" -ForegroundColor Cyan
$dirA = New-HarnessScratchDir -Prefix "scratchhelper-a"
Test-Assert (Test-Path -LiteralPath $dirA -PathType Container) "the folder is created"
Test-Assert ((Split-Path -Leaf $dirA) -match ("^scratchhelper-a-" + $PID + "-[0-9a-f]{32}$")) "its name holds the prefix, this process's id and a guid"
$null = New-Item -ItemType Directory -Path (Join-Path $dirA "sub")
[System.IO.File]::WriteAllText((Join-Path $dirA "sub\file.txt"), "x")
Remove-HarnessScratchDir -Path $dirA
Test-Assert (-not (Test-Path -LiteralPath $dirA)) "the folder and its contents are deleted"
$threwA = $false
try { Remove-HarnessScratchDir -Path $dirA } catch { $threwA = $true }
Test-Assert (-not $threwA) "removing a folder that's already gone isn't an error"
Write-Host ""

# ==============================================================================
#  Scenario B: a new run deletes only folders whose own run is gone
# ==============================================================================
Write-Host "=== Scenario B: folders left by force-killed runs ===" -ForegroundColor Cyan
$exitedB = Start-Process -FilePath (Join-Path $env:SystemRoot "System32\cmd.exe") -ArgumentList "/c exit" -WindowStyle Hidden -PassThru
$exitedB.WaitForExit()
$tempB = [System.IO.Path]::GetTempPath()
$guidB = { [guid]::NewGuid().ToString("N") }
$deadB = Join-Path $tempB ("scratchhelper-b-" + $exitedB.Id + "-" + (& $guidB))
$liveB = Join-Path $tempB ("scratchhelper-b-" + $PID + "-" + (& $guidB))
$reusedB = Join-Path $tempB ("scratchhelper-b-" + $PID + "-" + (& $guidB))
$otherB = Join-Path $tempB ("scratchhelper-b-other-" + $exitedB.Id + "-" + (& $guidB))
$newB = $null
try {
    foreach ($d in $deadB, $liveB, $reusedB, $otherB) { $null = New-Item -ItemType Directory -Path $d }
    [System.IO.File]::WriteAllText((Join-Path $deadB "leftover.txt"), "x")
    # Older than this process, so this process can't have made it.
    [System.IO.Directory]::SetCreationTime($reusedB, (Get-Process -Id $PID).StartTime.AddHours(-1))
    $newB = New-HarnessScratchDir -Prefix "scratchhelper-b"
    Test-Assert (-not (Test-Path -LiteralPath $deadB)) "a folder whose process has exited is deleted"
    Test-Assert (Test-Path -LiteralPath $liveB) "a folder whose process is still running is kept"
    Test-Assert (-not (Test-Path -LiteralPath $reusedB)) "a folder older than the process now using its id is deleted"
    Test-Assert (Test-Path -LiteralPath $otherB) "a folder with a longer prefix is left alone"
} finally {
    foreach ($d in $deadB, $liveB, $reusedB, $otherB, $newB) { if ($d) { Remove-HarnessScratchDir -Path $d } }
}
Write-Host ""

# ==============================================================================
#  Scenario C: the try/finally pattern the harnesses use, in a real process
# ==============================================================================
Write-Host "=== Scenario C: a harness that throws or exits still cleans up ===" -ForegroundColor Cyan
$scriptC = Join-Path $scratchDir "run.ps1"
[System.IO.File]::WriteAllText($scriptC, @'
param([string]$Helper, [string]$PathFile, [switch]$Throw)
$ErrorActionPreference = "Stop"
. $Helper
$dir = New-HarnessScratchDir -Prefix "scratchhelper-c"
try {
    [System.IO.File]::WriteAllText($PathFile, $dir + "|" + (Test-Path -LiteralPath $dir))
    if ($Throw) { throw "stopped on purpose" }
    exit 3
} finally {
    Remove-HarnessScratchDir -Path $dir
}
'@)
foreach ($throwC in $false, $true) {
    $pathFileC = Join-Path $scratchDir ("path-" + $throwC + ".txt")
    $argsC = '-NoProfile -ExecutionPolicy Bypass -File "' + $scriptC + '" -Helper "' + (Join-Path $PSScriptRoot "HarnessScratch.ps1") + '" -PathFile "' + $pathFileC + '"'
    if ($throwC) { $argsC += " -Throw" }
    $psiC = [System.Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path, $argsC)
    $psiC.UseShellExecute = $false; $psiC.CreateNoWindow = $true; $psiC.RedirectStandardError = $true
    $procC = [System.Diagnostics.Process]::Start($psiC)
    $null = $procC.StandardError.ReadToEnd()
    $procC.WaitForExit()
    $partsC = ([System.IO.File]::ReadAllText($pathFileC)).Split('|')
    $labelC = if ($throwC) { "throws" } else { "calls exit" }
    $expectedC = if ($throwC) { 1 } else { 3 }
    Test-Assert ($partsC[1] -eq "True" -and -not (Test-Path -LiteralPath $partsC[0])) ("a script that " + $labelC + " inside the try leaves no folder")
    Test-Assert ($procC.ExitCode -eq $expectedC) ("its exit code still comes through (got " + $procC.ExitCode + ")")
}
Write-Host ""

# ==============================================================================
#  Scenario D: every harness gets its temp files from this helper
# ==============================================================================
Write-Host "=== Scenario D: no harness makes its own temp files ===" -ForegroundColor Cyan
$harnessesD = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter "*.Harness.ps1" -File | Where-Object { $_.Name -ne "HarnessScratch.Harness.ps1" })
Test-Assert ($harnessesD.Count -ge 15) ("the harness files were found (got " + $harnessesD.Count + ")")
foreach ($fileD in $harnessesD) {
    $textD = [System.IO.File]::ReadAllText($fileD.FullName)
    $ownTempD = $textD -match 'GetTempPath|GetTempFileName|New-TemporaryFile'
    $usesHelperD = $textD -match 'New-HarnessScratchDir'
    $removesD = $textD -match '(?s)\bfinally\s*\{[^}]*Remove-HarnessScratchDir'
    Test-Assert (-not $ownTempD -and (-not $usesHelperD -or $removesD)) ($fileD.Name + " has no temp path of its own, and removes its scratch folder in a finally")
}
Write-Host ""

Write-Host "==============================================="
if ($script:failCount -eq 0) {
    Write-Host ("ALL PASSED  (" + $script:passCount + " assertions)") -ForegroundColor Green
} else {
    Write-Host ($script:failCount.ToString() + " FAILED, " + $script:passCount + " passed") -ForegroundColor Red
}
Write-Host "==============================================="

if ($script:failCount -gt 0) { exit 1 } else { exit 0 }
} finally {
    Remove-HarnessScratchDir -Path $scratchDir
}
