<#
.SYNOPSIS
    Standalone test harness for Modules\Summary.ps1.

.DESCRIPTION
    Dot-sources the real module and stubs the Logging.ps1 functions it calls
    with call tracking (same pattern as AbortPipeline.Harness.ps1). Only the
    last scenario loads the real Logging.ps1.

.EXAMPLE
    .\_Harness\Summary.Harness.ps1
#>

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "..\Modules\Summary.ps1")

$script:writeLogCalls = New-Object System.Collections.Generic.List[object]
function Write-Log {
    # -ForceConsole tracked explicitly -
    # a fake without this parameter declared doesn't throw when called with
    # -ForceConsole (PowerShell silently accepts it as if it
    # were positional/ignored on a non-CmdletBinding function), so a fake
    # missing the parameter can't catch a caller failing to pass it either -
    # it has to actually capture the value to be a meaningful test.
    param([string]$Message, [string]$Level = "Info", [switch]$ForceConsole)
    $script:writeLogCalls.Add(@{ Message = $Message; Level = $Level; ForceConsole = [bool]$ForceConsole })
}

$script:hostLines    = New-Object System.Collections.Generic.List[string]
$script:runFileLines = New-Object System.Collections.Generic.List[string]
$script:lineLevels   = New-Object System.Collections.Generic.List[string]
function Format-LogLine {
    param([string]$Message, [string]$Level)
    return "STAMP [" + $Level + "] " + $Message
}
function Write-LogLineToHost {
    param([string]$Line, [string]$Level)
    $script:hostLines.Add($Line)
    $script:lineLevels.Add($Level)
}
function Write-LogLineToRunFiles {
    param([string]$Line, [string]$Level)
    $script:runFileLines.Add($Line)
    $script:lineLevels.Add($Level)
}

$script:summaryLogCalls = New-Object System.Collections.Generic.List[string[]]
function Write-SummaryLog {
    param([string[]]$Lines)
    $script:summaryLogCalls.Add($Lines)
}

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

function Get-AllModeFlagsFalse {
    return @{ RunImageConversion = $false; RunAnimatedConversion = $false; RunZip = $false; RunZipOnly = $false }
}

Write-Host ""

# ==============================================================================
#  Scenario A: New-StatsTracker returns a fresh, independent copy each
#  call, including its nested Success/Fail/Skipped hashtables
# ==============================================================================
Write-Host "=== Scenario A: New-StatsTracker returns independent copies ===" -ForegroundColor Cyan
$statsA1 = New-StatsTracker
$statsA2 = New-StatsTracker
$statsA1.LooseImgConverted.Success = 999
Test-Assert ($statsA2.LooseImgConverted.Success -eq 0) "mutating one tracker's nested counter does not affect a second call's result"
Test-Assert (
    $statsA2.ContainsKey('LooseAnimatedConverted') -and $statsA2.ContainsKey('LooseAnimatedDeleted')
) "schema includes the new LooseAnimatedConverted/LooseAnimatedDeleted groups"
Test-Assert ($statsA2.ContainsKey('InspectFailed') -and $statsA2.InspectFailed.Count -eq 0) "schema includes InspectFailed, defaulting to 0"
Test-Assert ($statsA2.ContainsKey('Aborted') -and $statsA2.Aborted -eq $false) "schema includes Aborted, defaulting to `$false"
Test-Assert ($statsA2.ContainsKey('ForceKilledCount') -and $statsA2.ForceKilledCount -eq 0) "schema includes ForceKilledCount, defaulting to 0"
Write-Host ""

# ==============================================================================
#  Scenario B: Format-ElapsedTime
# ==============================================================================
Write-Host "=== Scenario B: Format-ElapsedTime ===" -ForegroundColor Cyan
Test-Assert ((Format-ElapsedTime -Elapsed ([timespan]::new(1, 2, 3))) -eq "01h 02m 03s") "1h2m3s formats zero-padded"
Test-Assert ((Format-ElapsedTime -Elapsed ([timespan]::new(0, 0, 0))) -eq "00h 00m 00s") "zero elapsed formats as all zeros"
Test-Assert ((Format-ElapsedTime -Elapsed ([timespan]::new(25, 5, 9))) -eq "25h 05m 09s") "a run longer than a day shows its total hours (25h), not a wrapped 01h"
Test-Assert ((Format-ElapsedTime -Elapsed ([timespan]::new(0, 59, 59) + [timespan]::FromMilliseconds(900))) -eq "00h 59m 59s") "a fraction of a second below the hour doesn't round up to the next hour"
Write-Host ""

# ==============================================================================
#  Scenario C: Format-SummaryCount
# ==============================================================================
Write-Host "=== Scenario C: Format-SummaryCount ===" -ForegroundColor Cyan
Test-Assert ((Format-SummaryCount -Count 1 -Singular "folder") -eq "1 folder") "one gets the singular"
Test-Assert ((Format-SummaryCount -Count 0 -Singular "folder") -eq "0 folders") "zero gets the plural"
Test-Assert ((Format-SummaryCount -Count 24 -Singular "folder") -eq "24 folders") "more than one gets the plural"
Write-Host ""

function Get-FullPipelineFlags {
    return @{ Mode = 'FullPipeline'; RunImageConversion = $true; RunAnimatedConversion = $true; RunZip = $true; RunZipOnly = $false }
}

# ==============================================================================
#  Scenario D: a clean Full Pipeline run - one row per thing that happened,
#  nothing at zero, no Attention row
# ==============================================================================
Write-Host "=== Scenario D: clean Full Pipeline run ===" -ForegroundColor Cyan
$statsD = New-StatsTracker
$statsD.LooseImgConverted.Success = 463; $statsD.LooseImgDeleted.Success = 463
$statsD.LooseAnimatedConverted.Success = 12; $statsD.LooseAnimatedDeleted.Success = 12
$statsD.LooseFolderZipped.Success = 24; $statsD.LooseFolderDeleted.Success = 24
$statsD.CoversNormalized.Success = 3
$linesD = Get-SummaryLines -Stats $statsD -ElapsedString "00h 12m 41s" -ModeFlags (Get-FullPipelineFlags)
$expectedD = @(
    "=== SUMMARY: Full Pipeline (00h 12m 41s) ===",
    "Images    : 463 converted, 463 originals deleted",
    "Animated  : 12 converted, 12 originals deleted",
    "Chapters  : 24 zipped, 24 folders deleted",
    "Covers    : 3 normalized"
)
Test-Assert (($linesD -join "`n") -eq ($expectedD -join "`n")) ("exactly the expected lines (got: " + ($linesD -join " / ") + ")")
Write-Host ""

# ==============================================================================
#  Scenario D2: everything that can go wrong shows up, both on its own row
#  and in Attention
# ==============================================================================
Write-Host "=== Scenario D2: failures always show ===" -ForegroundColor Cyan
$statsD2 = New-StatsTracker
$statsD2.LooseImgConverted.Fail = 2; $statsD2.LooseImgConverted.Skipped = 5
$statsD2.LooseImgDeleted.Fail = 1; $statsD2.LooseStaleCleaned.Success = 4; $statsD2.LooseStaleCleaned.Fail = 1
$statsD2.LooseAnimatedConverted.Fail = 1; $statsD2.LooseAnimatedConverted.Skipped = 6; $statsD2.LooseAnimatedDeleted.Fail = 2
$statsD2.LooseFolderZipped.Fail = 1; $statsD2.LooseFolderZipped.Skipped = 3; $statsD2.LooseFolderDeleted.Fail = 1
$statsD2.CoversNormalized.Fail = 1
$statsD2.InspectFailed.Count = 7
$linesD2 = Get-SummaryLines -Stats $statsD2 -ElapsedString "00h 00m 05s" -ModeFlags (Get-FullPipelineFlags)
$expectedD2 = @(
    "=== SUMMARY: Full Pipeline (00h 00m 05s) ===",
    "Images    : 2 FAILED, 5 skipped, 1 original NOT deleted, 4 already-converted originals cleaned up, 1 already-converted original NOT cleaned up",
    "Animated  : 1 FAILED, 6 skipped (already converted), 2 originals NOT deleted",
    "Chapters  : 1 FAILED, 3 skipped, 1 folder NOT deleted",
    "Covers    : 1 FAILED",
    "Left alone: 7 files (name clash, or couldn't tell if animated)",
    "Attention : 2 images failed, 2 original images not deleted, 1 animated file failed, 2 animated originals not deleted, 4 chapters not zipped, 1 chapter folder not deleted, 1 cover failed, 7 files left alone - see the Errors/Warnings logs"
)
Test-Assert (($linesD2 -join "`n") -eq ($expectedD2 -join "`n")) ("exactly the expected lines (got: " + ($linesD2 -join " / ") + ")")
$linesD2Full = Get-SummaryLines -Stats $statsD2 -ElapsedString "00h 00m 05s" -ModeFlags (Get-FullPipelineFlags) -FullLogging $true
Test-Assert ($linesD2Full[-1] -like "Attention : *7 files left alone - see the log") "with full logging on, Attention points to the one log"

$statsD2s = New-StatsTracker
$statsD2s.LooseImgConverted.Skipped = 5; $statsD2s.LooseAnimatedConverted.Skipped = 6
Test-Assert (((Get-SummaryLines -Stats $statsD2s -ElapsedString "x" -ModeFlags (Get-FullPipelineFlags)) -join "`n") -notmatch "Attention") "files skipped on purpose aren't an Attention item"
Write-Host ""

# ==============================================================================
#  Scenario D3: a mode only reports on what it runs - a counter belonging to
#  another mode never leaks into its summary
# ==============================================================================
Write-Host "=== Scenario D3: each mode shows only its own rows ===" -ForegroundColor Cyan
$statsD3 = New-StatsTracker
foreach ($key in @('LooseImgConverted', 'LooseImgDeleted', 'LooseStaleCleaned', 'CoversNormalized', 'LooseAnimatedConverted', 'LooseAnimatedDeleted', 'LooseFolderZipped', 'LooseFolderDeleted', 'ZipOnlyZipped', 'ZipOnlyFolderDeleted')) {
    $statsD3[$key].Success = 1; $statsD3[$key].Fail = 1
}
$statsD3.InspectFailed.Count = 1
$rowLabelsD3 = {
    param($Mode, $Flag)
    $flags = Get-AllModeFlagsFalse
    $flags['Mode'] = $Mode
    $flags[$Flag] = $true
    $lines = Get-SummaryLines -Stats $statsD3 -ElapsedString "x" -ModeFlags $flags
    return (@($lines | Select-Object -Skip 1 | ForEach-Object { ($_ -split ':')[0].Trim() }) -join ",")
}
Test-Assert ((& $rowLabelsD3 'ImageConversion' 'RunImageConversion') -eq "Images,Covers,Left alone,Attention") "Image Conversion: images, covers, left-alone files"
Test-Assert ((& $rowLabelsD3 'AnimatedConversion' 'RunAnimatedConversion') -eq "Animated,Left alone,Attention") "Animated Conversion: animated, left-alone files"
Test-Assert ((& $rowLabelsD3 'ZipFolders' 'RunZipOnly') -eq "Chapters,Attention") "Zip Folders: chapters only"
Write-Host ""

# ==============================================================================
#  Scenario E: Zip Folders reads its own counters, and says why a chapter
#  was skipped
# ==============================================================================
Write-Host "=== Scenario E: Zip Folders ===" -ForegroundColor Cyan
$statsE = New-StatsTracker
$statsE.ZipOnlyZipped.Success = 9; $statsE.ZipOnlyZipped.Skipped = 2; $statsE.ZipOnlyFolderDeleted.Success = 9
$flagsE = Get-AllModeFlagsFalse
$flagsE['Mode'] = 'ZipFolders'
$flagsE.RunZipOnly = $true
$linesE = Get-SummaryLines -Stats $statsE -ElapsedString "00h 00m 01s" -ModeFlags $flagsE
Test-Assert ($linesE[0] -eq "=== SUMMARY: Zip Folders (00h 00m 01s) ===") "the header names the mode"
Test-Assert ($linesE[1] -eq "Chapters  : 9 zipped, 2 skipped (animated originals kept), 9 folders deleted") ("the Chapters row (got: " + $linesE[1] + ")")
Test-Assert ($linesE[2] -eq "Attention : 2 chapters not zipped - see the Errors/Warnings logs") ("the Attention row (got: " + $linesE[2] + ")")
Write-Host ""

# ==============================================================================
#  Scenario F: a run that did nothing says so - without claiming there was
#  nothing to do, since a scan that failed outright also leaves every counter
#  at zero
# ==============================================================================
Write-Host "=== Scenario F: nothing done ===" -ForegroundColor Cyan
$linesF = Get-SummaryLines -Stats (New-StatsTracker) -ElapsedString "00h 00m 02s" -ModeFlags (Get-FullPipelineFlags)
Test-Assert (($linesF -join "`n") -eq "=== SUMMARY: Full Pipeline (00h 00m 02s) ===`nNothing was converted or zipped.") ("just the header and one line (got: " + ($linesF -join " / ") + ")")
$linesFn = Get-SummaryLines -Stats (New-StatsTracker) -ElapsedString "00h 00m 02s" -ModeFlags (Get-AllModeFlagsFalse)
Test-Assert ($linesFn[0] -eq "=== SUMMARY (00h 00m 02s) ===") "flags with no mode name still get a header"
Write-Host ""

# ==============================================================================
#  Scenario F2: an aborted run says so in the header and on its own row, with
#  the force-stopped count when there is one
# ==============================================================================
Write-Host "=== Scenario F2: aborted runs ===" -ForegroundColor Cyan
$statsF2 = New-StatsTracker
$statsF2.Aborted = $true
$linesF2 = Get-SummaryLines -Stats $statsF2 -ElapsedString "00h 00m 05s" -ModeFlags (Get-FullPipelineFlags)
Test-Assert (($linesF2 -join "`n") -eq "=== SUMMARY: Full Pipeline - ABORTED (00h 00m 05s) ===`nAborted   : stopped before finishing") ("an abort with nothing done gets only the Aborted row (got: " + ($linesF2 -join " / ") + ")")
$statsF2.ForceKilledCount = 3
$statsF2.LooseImgConverted.Success = 8
$linesF2b = Get-SummaryLines -Stats $statsF2 -ElapsedString "00h 00m 05s" -ModeFlags (Get-FullPipelineFlags)
Test-Assert ($linesF2b[1] -eq "Images    : 8 converted") "what got done before the abort still shows"
$statsF2c = New-StatsTracker
$statsF2c.Aborted = $true
$statsF2c.LooseFolderZipped.Skipped = 2
Test-Assert ((Get-SummaryLines -Stats $statsF2c -ElapsedString "x" -ModeFlags (Get-FullPipelineFlags))[-1] -eq "Attention : 2 chapters not zipped") "chapters skipped by the abort don't point to the logs, which don't mention them"
$statsF2c.LooseImgConverted.Fail = 1
Test-Assert ((Get-SummaryLines -Stats $statsF2c -ElapsedString "x" -ModeFlags (Get-FullPipelineFlags))[-1] -like "* - see the Errors/Warnings logs") "a real failure on an aborted run still points to the logs"
Test-Assert ($linesF2b[2] -eq "Aborted   : stopped before finishing, 3 jobs force-stopped after the drain timeout") ("the force-stopped count shows (got: " + $linesF2b[2] + ")")
Write-Host ""

# ==============================================================================
#  Scenario G: Write-SummaryReport - the console gets the bare lines, the log
#  files get a timestamp and level, and Write-SummaryLog is only called when
#  full logging is off
# ==============================================================================
Write-Host "=== Scenario G: Write-SummaryReport ===" -ForegroundColor Cyan
$reportLinesG = @("=== SUMMARY: Zip Folders (00h 00m 01s) ===", "Nothing was converted or zipped.")

Write-SummaryReport -Lines $reportLinesG -FullLogging $true
Test-Assert (($script:hostLines -join "`n") -eq ($reportLinesG -join "`n")) "the console gets each line exactly as given, with no timestamp or level"
Test-Assert (($script:runFileLines -join "`n") -eq (($reportLinesG | ForEach-Object { "STAMP [Summary] " + $_ }) -join "`n")) "each line goes to the run's log file with its timestamp and level"
Test-Assert (@($script:lineLevels | Where-Object { $_ -ne 'Summary' }).Count -eq 0) "every line is written at Summary level"
Test-Assert ($script:writeLogCalls.Count -eq 0) "Write-Log isn't used - it would hide the lines under Clean Console Output and add a prefix"
Test-Assert ($script:summaryLogCalls.Count -eq 0) "Write-SummaryLog was NOT called in full-logging mode"

$script:hostLines.Clear()
Write-SummaryReport -Lines $reportLinesG -FullLogging $false
Test-Assert (($script:hostLines -join "`n") -eq ($reportLinesG -join "`n")) "the console gets the same lines in non-full-logging mode"
Test-Assert ($script:summaryLogCalls.Count -eq 1) "Write-SummaryLog WAS called exactly once in non-full-logging mode"
Test-Assert (($script:summaryLogCalls[0] -join "`n") -eq ($reportLinesG -join "`n")) "the exact same lines were passed through to Write-SummaryLog"
Write-Host ""

# ==============================================================================
#  Scenario H: against the real Logging.ps1 - Clean Console Output doesn't hide
#  the summary, and the full log keeps the timestamp and level
# ==============================================================================
Write-Host "=== Scenario H: with the real Logging.ps1 ===" -ForegroundColor Cyan
$scratchH = Join-Path ([System.IO.Path]::GetTempPath()) ("summary-harness-" + [guid]::NewGuid().ToString("N"))
$null = New-Item -ItemType Directory -Path $scratchH
try {
    . (Join-Path $PSScriptRoot "..\Modules\Logging.ps1")
    Initialize-LogPaths -TargetPath "C:\SummaryH\Path" -FullLogging $true -ScriptDir $scratchH
    Initialize-CleanConsoleOutput -Enabled $true
    $consoleH = @(& { Write-SummaryReport -Lines $reportLinesG -FullLogging $true } 6>&1 | ForEach-Object { "$_" })
    Test-Assert (($consoleH -join "|") -eq ("|" + ($reportLinesG -join "|"))) ("a blank line, then the bare lines, with Clean Console Output on (got: " + ($consoleH -join "|") + ")")
    $fileH = @(Get-Content -LiteralPath $script:logFile)
    Test-Assert ($fileH.Count -eq 2 -and $fileH[1] -match '^\d{4}-\d\d-\d\d \d{6} \[Summary\] Nothing was converted or zipped.$') ("the full log has the timestamp and level (got: " + ($fileH -join " / ") + ")")

    Initialize-LogPaths -TargetPath "C:\SummaryH\Path" -FullLogging $false -ScriptDir $scratchH
    $null = & { Write-SummaryReport -Lines $reportLinesG -FullLogging $false } 6>&1
    Test-Assert (((Get-Content -LiteralPath $script:logSummaryFile) -join "`n") -match "(?m)^Nothing was converted or zipped.$") "the Summary file gets the bare lines"
} finally {
    Remove-Item -LiteralPath $scratchH -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host ""

# ==============================================================================
#  Summary
# ==============================================================================
Write-Host "==============================================="
if ($script:failCount -eq 0) {
    Write-Host ("ALL PASSED  (" + $script:passCount + " assertions)") -ForegroundColor Green
} else {
    Write-Host ($script:failCount.ToString() + " FAILED, " + $script:passCount + " passed") -ForegroundColor Red
}
Write-Host "==============================================="

if ($script:failCount -gt 0) { exit 1 } else { exit 0 }
