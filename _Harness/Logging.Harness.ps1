<#
.SYNOPSIS
    Standalone test harness for Modules\Logging.ps1.

.DESCRIPTION
    Dot-sources the real module (not a reimplementation) and exercises it
    against real temp files - not mocked I/O - so it tests actual
    behavior, not a guess at it.

.EXAMPLE
    .\_Harness\Logging.Harness.ps1
#>

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "..\Modules\Logging.ps1")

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

. (Join-Path $PSScriptRoot "HarnessScratch.ps1")
$scratchDir = New-HarnessScratchDir -Prefix "logging-harness"
# Not indented: the matching finally at the end of this file deletes $scratchDir.
try {
Write-Host ("Scratch dir: " + $scratchDir) -ForegroundColor DarkGray
Write-Host ""

function Reset-LoggingState {
    $script:logMutex           = $null
    $script:workerConsoleQueue = $null
    $script:FullLogging        = $false
    $script:logFile            = $null
    $script:logSummaryFile     = $null
    $script:logErrorFile       = $null
    $script:logWarnFile        = $null
    $script:pathHash           = $null
    $script:SummaryFileEnabled = $true
    $script:CleanConsoleOutputEnabled = $false
}

# Logging.ps1's Initialize-LogPaths (full-logging branch) forward-references
# Move-ToRecycleBin - the not-yet-built FileDeletion module's function - to
# clean up old log files. Stubbed here so every scenario below runs against
# something real instead of Initialize-LogPaths' internal try/catch silently
# swallowing a "command not found". This stub actually deletes the file (so
# assertions can confirm cleanup happened) and records every path it was
# called with (so Scenario M can confirm it was called with the RIGHT path,
# not just "some" path).
$script:recycleBinCalls = [System.Collections.Generic.List[string]]::new()
function Move-ToRecycleBin {
    param([string]$ItemPath)
    $script:recycleBinCalls.Add($ItemPath)
    if (Test-Path -LiteralPath $ItemPath) { Remove-Item -LiteralPath $ItemPath -Force }
    # Returns $true, matching the real FileDeletion.ps1 function - an
    # unguarded call inside Initialize-LogPaths would leak this return value
    # onto its own output stream (a stray "True"/"False" line printed at
    # its real bare-statement call site). A stub returning nothing at
    # all couldn't catch that.
    return $true
}

# ==============================================================================
#  Scenario A: Initialize-LogPaths, full-logging mode
# ==============================================================================
Write-Host "=== Scenario A: Initialize-LogPaths, full-logging mode ===" -ForegroundColor Cyan
Reset-LoggingState

Initialize-LogPaths -TargetPath "C:\Fake\Manga\Path" -FullLogging $true -ScriptDir $scratchDir

Test-Assert ($script:pathHash -match '^[0-9A-F]{64}$') ("pathHash is a 64-char uppercase hex SHA-256 (got '" + $script:pathHash + "')")
Test-Assert ($null -ne $script:logFile) "logFile is set in full-logging mode"
Test-Assert ($script:logFile -like "*Conversion Log - *.log") "logFile name matches expected pattern"
Test-Assert ($script:logFile.StartsWith($scratchDir)) "logFile lives in the supplied ScriptDir"
Test-Assert ($null -eq $script:logSummaryFile -and $null -eq $script:logErrorFile -and $null -eq $script:logWarnFile) "split-log paths are null in full-logging mode"
Write-Host ""

# ==============================================================================
#  Scenario B: split-log mode's Errors/Warnings files ACCUMULATE across runs,
#  matching Write-SummaryLog's own append behavior,
#  instead of being cleared at the start of every run: a previous run's
#  own Error/Warn content survives a fresh Initialize-LogPaths call
#  against the same target, and a "=== Run: ... ===" header marks where
#  the new run's own content starts (set up by Start-LogRun, called
#  separately from Initialize-LogPaths, and written with the run's first
#  line in that file).
# ==============================================================================
Write-Host "=== Scenario B: Initialize-LogPaths, split-log mode, previous run's content survives ===" -ForegroundColor Cyan
Reset-LoggingState

# Pre-compute what the error/warn paths WILL be so we can seed prior-run
# content at those exact paths before calling Initialize-LogPaths.
$probeHashBytes = [System.Text.Encoding]::UTF8.GetBytes("C:\Fake\Manga\Path".ToLowerInvariant())
$probeSha256     = [System.Security.Cryptography.SHA256]::Create()
$probeHash       = ([System.BitConverter]::ToString($probeSha256.ComputeHash($probeHashBytes)) -replace "-", "")
$probeSha256.Dispose()
$probeHashShort  = $probeHash.Substring(0, 10)
$priorErrorPath  = Join-Path $scratchDir ("Conversion Log - Errors - "   + $probeHashShort + ".log")
$priorWarnPath   = Join-Path $scratchDir ("Conversion Log - Warnings - " + $probeHashShort + ".log")
"prior run's error content" | Out-File -FilePath $priorErrorPath -Encoding ASCII
"prior run's warn content"  | Out-File -FilePath $priorWarnPath  -Encoding ASCII

Initialize-LogPaths -TargetPath "C:\Fake\Manga\Path" -FullLogging $false -ScriptDir $scratchDir
Start-LogRun

Test-Assert ($null -eq $script:logFile) "logFile is null in split-log mode"
Test-Assert ($script:logSummaryFile -like "*Conversion Log - Summary - *.log") "logSummaryFile matches expected pattern"
Test-Assert ($script:logErrorFile -eq $priorErrorPath) "logErrorFile path matches the pre-computed hash-based name"
$bErrorContent = Get-Content -LiteralPath $priorErrorPath -Raw
$bWarnContent  = Get-Content -LiteralPath $priorWarnPath  -Raw
Test-Assert ($bErrorContent -like "*prior run's error content*") "prior run's error content survived - NOT deleted"
Test-Assert ($bWarnContent  -like "*prior run's warn content*")  "prior run's warn content survived - NOT deleted"
Test-Assert ($bErrorContent -notlike "*=== Run: *") "no run header in the Errors file before this run has logged an error"
Test-Assert ($bWarnContent  -notlike "*=== Run: *") "no run header in the Warnings file before this run has logged a warning"
Write-Log "b's own error" -Level Error
Write-Log "b's own second error" -Level Error
$bErrorLines = @(Get-Content -LiteralPath $priorErrorPath)
Test-Assert ($bErrorLines.Count -eq 4 -and $bErrorLines[1] -like "=== Run: *" -and $bErrorLines[2] -like "*b's own error*" -and $bErrorLines[3] -like "*b's own second error*") ("the run header is written once, right before the run's first error (got: " + ($bErrorLines -join " / ") + ")")
Test-Assert ((Get-Content -LiteralPath $priorWarnPath -Raw) -eq $bWarnContent) "an error leaves the Warnings file alone"
Write-Host ""

# ==============================================================================
#  Scenario B2: a run with no warnings or errors leaves no Errors/Warnings
#  file behind (and doesn't touch an existing one), and a run with only
#  warnings creates only the Warnings file.
# ==============================================================================
Write-Host "=== Scenario B2: no Errors/Warnings file unless there's something to put in it ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\B2\Path" -FullLogging $false -ScriptDir $scratchDir
Start-LogRun
Write-Log "b2 info" -Level Info
Complete-LogRun
Test-Assert (-not (Test-Path -LiteralPath $script:logErrorFile)) "a clean run creates no Errors file"
Test-Assert (-not (Test-Path -LiteralPath $script:logWarnFile))  "a clean run creates no Warnings file"

Write-Log "b2 warning between runs" -Level Warn
$b2BetweenRuns = @(Get-Content -LiteralPath $script:logWarnFile)
Test-Assert ($b2BetweenRuns.Count -eq 1) ("a warning logged after the run finished doesn't get that run's header (got " + $b2BetweenRuns.Count + " lines)")

Start-LogRun
Write-Log "b2 warning" -Level Warn
Complete-LogRun
Test-Assert (-not (Test-Path -LiteralPath $script:logErrorFile)) "a run with only warnings creates no Errors file"
$b2WarnLines = @(Get-Content -LiteralPath $script:logWarnFile)
Test-Assert ($b2WarnLines.Count -eq 3 -and $b2WarnLines[0] -like "=== Run: *" -and $b2WarnLines[1] -like "*b2 warning" -and $b2WarnLines[2] -like "*between runs*") ("the warning run's header and line are on top (got: " + ($b2WarnLines -join " / ") + ")")

$b2Old = [System.DateTime]::UtcNow.AddDays(-1)
[System.IO.File]::SetLastWriteTimeUtc($script:logWarnFile, $b2Old)
Start-LogRun
Complete-LogRun
Test-Assert ([System.IO.File]::GetLastWriteTimeUtc($script:logWarnFile) -eq $b2Old) "a clean run doesn't touch an existing Warnings file"

Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\B2\Locked" -FullLogging $false -ScriptDir $scratchDir
Initialize-LogMutex
Start-LogRun
$b2Lock = [System.IO.File]::Open($script:logErrorFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
try { Write-Log "b2 lost error" -Level Error } finally { $b2Lock.Close() }
Write-Log "b2 kept error" -Level Error
$b2ErrLines = @(Get-Content -LiteralPath $script:logErrorFile)
Test-Assert ($b2ErrLines.Count -eq 2 -and $b2ErrLines[0] -like "=== Run: *" -and $b2ErrLines[1] -like "*b2 kept error*") ("a failed first write keeps the header for the next line that does get written (got: " + ($b2ErrLines -join " / ") + ")")
Write-Host ""

# ==============================================================================
#  Scenario C: pathHash is deterministic per TargetPath
# ==============================================================================
Write-Host "=== Scenario C: pathHash determinism ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\Same\Path" -FullLogging $true -ScriptDir $scratchDir
$hashA = $script:pathHash
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\Same\Path" -FullLogging $true -ScriptDir $scratchDir
$hashB = $script:pathHash
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\Different\Path" -FullLogging $true -ScriptDir $scratchDir
$hashC = $script:pathHash

Test-Assert ($hashA -eq $hashB) "same TargetPath produces the same pathHash"
Test-Assert ($hashA -ne $hashC) "different TargetPath produces a different pathHash"
Write-Host ""

# ==============================================================================
#  Scenario D: Write-Log, full-logging mode - writes, appends, UTF-8 (not
#  ASCII-sanitized; the ASCII-only rule applies to the script's own
#  source, not log content).
# ==============================================================================
Write-Host "=== Scenario D: Write-Log, full-logging mode ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\D\Path" -FullLogging $true -ScriptDir $scratchDir

Write-Log "first line"
Write-Log "second line" -Level Warn
Write-Log "unicode: café 日本語" -Level Error

$content = Get-Content -LiteralPath $script:logFile
Test-Assert ($content.Count -eq 3) ("all 3 Write-Log calls appended (got " + $content.Count + " lines)")
Test-Assert ($content[0] -like "*[Info]*first line*") "first line has Info level and correct message"
Test-Assert ($content[1] -like "*[Warn]*second line*") "second line has Warn level and correct message"
Test-Assert ($content[2] -like "*café*") "non-ASCII (accented) characters are written through as-is, not sanitized"
Test-Assert ($content[2] -like "*日本語*") "non-ASCII (Japanese) characters are written through as-is, not sanitized"
Write-Host ""

# ==============================================================================
#  Scenario E: Write-Log, split-log mode - routes by level, Info not persisted
# ==============================================================================
Write-Host "=== Scenario E: Write-Log, split-log mode ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\E\Path" -FullLogging $false -ScriptDir $scratchDir
Start-LogRun

Write-Log "info line, should not persist" -Level Info
Write-Log "an error happened" -Level Error
Write-Log "a warning happened" -Level Warn
Write-Log "a summary line" -Level Summary

Test-Assert (-not (Test-Path -LiteralPath $script:logErrorFile) -or (Get-Content -LiteralPath $script:logErrorFile -Raw) -notlike "*info line*") "Info level did not leak into the error file"
# Get-Content on a single-line file returns a bare String, not a 1-element
# array - wrap in @() so indexing/Count below operate on the line, not on
# individual characters of it (the exact class of PowerShell collection-
# collapsing gotcha). Each file
# has 2 lines - Start-LogRun's own run-separator header (index 0),
# then this run's one real line (index 1) - see Complete-LogRun for why
# Write-Log itself still just appends here, not the header + line count.
$errContent = @(Get-Content -LiteralPath $script:logErrorFile)
$warnContent = @(Get-Content -LiteralPath $script:logWarnFile)
Test-Assert ($errContent.Count -eq 2 -and $errContent[1] -like "*[Error]*an error happened*") "Error level went to the error file only"
Test-Assert ($warnContent.Count -eq 2 -and $warnContent[1] -like "*[Warn]*a warning happened*") "Warn level went to the warn file only"
Test-Assert (-not (Test-Path -LiteralPath $script:logSummaryFile)) "Summary level does not write the summary file per-line (that's Write-SummaryLog's job)"
Write-Host ""

# ==============================================================================
#  Scenario F: Write-Log respects workerConsoleQueue instead of Write-Host
# ==============================================================================
Write-Host "=== Scenario F: Write-Log queues when workerConsoleQueue is set ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\F\Path" -FullLogging $true -ScriptDir $scratchDir
$script:workerConsoleQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()

Write-Log "queued message" -Level Warn

Test-Assert ($script:workerConsoleQueue.Count -eq 1) "message was enqueued instead of written directly to host"
$peeked = $null
$null = $script:workerConsoleQueue.TryPeek([ref]$peeked)
Test-Assert ($peeked.Message -eq "queued message" -and $peeked.Level -eq "Warn") "queued item has the correct Message/Level"
Test-Assert ($peeked.Line -like "*[[]Warn[]] queued message" -and $peeked.ForceConsole -eq $false) "queued item carries the pre-formatted Line and ForceConsole=false"
Test-Assert (-not (Test-Path -LiteralPath $script:logFile)) "a worker-side Write-Log does NOT write the log file itself - the main thread's Flush-ConsoleQueue does"
Flush-ConsoleQueue -Queue $script:workerConsoleQueue
Test-Assert ((Get-Content -LiteralPath $script:logFile -Raw) -like "*queued message*") "after the main thread flushes, the queued line IS in the log file"
$script:workerConsoleQueue = $null
Write-Host ""

# ==============================================================================
#  Scenario G: Flush-ConsoleQueue drains in order, handles empty queue
# ==============================================================================
Write-Host "=== Scenario G: Flush-ConsoleQueue ===" -ForegroundColor Cyan
$q = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
$q.Enqueue([pscustomobject]@{ Message = "one";   Level = "Info" })
$q.Enqueue([pscustomobject]@{ Message = "two";   Level = "Warn" })
$q.Enqueue([pscustomobject]@{ Message = "three"; Level = "Error" })

$flushThrew = $false
try { Flush-ConsoleQueue -Queue $q } catch { $flushThrew = $true }
Test-Assert (-not $flushThrew) "Flush-ConsoleQueue did not throw draining 3 items"
Test-Assert ($q.Count -eq 0) "queue is empty after flush"

$emptyFlushThrew = $false
try { Flush-ConsoleQueue -Queue $q } catch { $emptyFlushThrew = $true }
Test-Assert (-not $emptyFlushThrew) "Flush-ConsoleQueue on an already-empty queue does not throw"
Write-Host ""

# ==============================================================================
#  Scenario G2: under CCR, Flush-ConsoleQueue shows worker
#  Warn/Error/Summary lines (e.g. a per-file conversion failure) through
#  CCR's frozen-row path so they scroll cleanly above the live region, and
#  drops worker Info lines (the per-series milestone chatter CCR's display
#  replaces) unless the worker passed -ForceConsole. Every entry still gets
#  its file write. Failure lines stay visible
#  during a CCR run. Stub Write-GatedConsoleMessage here since
#  CleanConsoleRendering.ps1 isn't dot-sourced in this isolated harness.
# ==============================================================================
Write-Host "=== Scenario G2: Flush-ConsoleQueue under CCR ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\G2\Path" -FullLogging $true -ScriptDir $scratchDir
$script:ccrRouted = [System.Collections.Generic.List[hashtable]]::new()
function Write-GatedConsoleMessage {
    param([string]$Text, [string]$Color, [bool]$CleanConsoleOutputEnabled)
    $script:ccrRouted.Add(@{ Text = $Text; Color = $Color })
}
$script:CleanConsoleOutputEnabled = $true
$q2 = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
$q2.Enqueue(@{ Message = "=== Series 'X': 3 chapter(s) ==="; Level = "Info" })
$q2.Enqueue(@{ Message = "a forced info"; Level = "Info"; ForceConsole = $true })
$q2.Enqueue(@{ Message = "a warning"; Level = "Warn" })
$q2.Enqueue(@{ Message = "an error"; Level = "Error" })
$q2.Enqueue(@{ Message = "a summary"; Level = "Summary" })
$outputG2 = & { Flush-ConsoleQueue -Queue $q2 } 6>&1
$script:CleanConsoleOutputEnabled = $false

Test-Assert (@($outputG2).Count -eq 0) "under CCR, nothing is printed raw to the console"
Test-Assert ($script:ccrRouted.Count -eq 4) ("under CCR, the plain Info milestone is dropped and the other 4 are routed through CCR (got " + $script:ccrRouted.Count + ")")
Test-Assert (-not ($script:ccrRouted | Where-Object { $_.Text -like "*=== Series*" })) "the plain '=== Series ===' Info line is NOT shown under CCR"
Test-Assert (@($script:ccrRouted | Where-Object { $_.Text -like "*a forced info*" }).Count -eq 1) "a -ForceConsole Info line IS shown under CCR"
Test-Assert (@($script:ccrRouted | Where-Object { $_.Text -like "*a warning*" -and $_.Color -eq "Yellow" }).Count -eq 1) "a worker Warn line is shown through CCR in Yellow"
Test-Assert (@($script:ccrRouted | Where-Object { $_.Text -like "*an error*" -and $_.Color -eq "Red" }).Count -eq 1) "a worker Error line (e.g. a per-file failure) is shown through CCR in Red"
Test-Assert (@($script:ccrRouted | Where-Object { $_.Text -like "*a summary*" -and $_.Color -eq "Cyan" }).Count -eq 1) "a worker Summary line is shown through CCR in Cyan"
$g2Content = Get-Content -LiteralPath $script:logFile -Raw
Test-Assert ($g2Content -like "*=== Series 'X'*" -and $g2Content -like "*a warning*" -and $g2Content -like "*an error*") "every drained entry, shown or not, reached the log file"
Test-Assert ($q2.Count -eq 0) "queue is fully drained under CCR too"
Write-Host ""

# ==============================================================================
#  Scenario H: Write-SummaryLog prepends newest-first
# ==============================================================================
Write-Host "=== Scenario H: Write-SummaryLog prepends newest run first ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\H\Path" -FullLogging $false -ScriptDir $scratchDir

Write-SummaryLog -Lines @("=== SUMMARY ===", "first run's line")
Start-Sleep -Milliseconds 1100   # ensure a distinct HHmmss timestamp between the two runs
Write-SummaryLog -Lines @("=== SUMMARY ===", "second run's line")

$summaryText = [System.IO.File]::ReadAllText($script:logSummaryFile)
$firstRunIdx  = $summaryText.IndexOf("first run's line")
$secondRunIdx = $summaryText.IndexOf("second run's line")
Test-Assert ($secondRunIdx -ge 0 -and $firstRunIdx -ge 0 -and $secondRunIdx -lt $firstRunIdx) "the second (newer) Write-SummaryLog call appears before the first in the file"
Write-Host ""

# ==============================================================================
#  Scenario H2: -DisableSummaryFile - Summary file never created, but
#  Summary lines still reach the console via Write-Log regardless.
# ==============================================================================
Write-Host "=== Scenario H2: Initialize-LogPaths -DisableSummaryFile ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\H2\Path" -FullLogging $false -DisableSummaryFile $true -ScriptDir $scratchDir

Test-Assert ($script:SummaryFileEnabled -eq $false) "SummaryFileEnabled is false after -DisableSummaryFile `$true"
Test-Assert ($null -eq $script:logSummaryFile) "logSummaryFile stays null when the summary file is disabled"

$noThrow = $false
try { Write-SummaryLog -Lines @("=== SUMMARY ===", "should not be written anywhere") } catch { $noThrow = $true }
Test-Assert (-not $noThrow) "Write-SummaryLog does not throw when the summary file is disabled (clean no-op)"

$anyLogFileCreated = Get-ChildItem -Path $scratchDir -Filter "*Summary*H2*" -ErrorAction SilentlyContinue
Test-Assert ($null -eq $anyLogFileCreated -or $anyLogFileCreated.Count -eq 0) "no Summary file was created on disk for this run"

# Error/Warn files are unaffected by this toggle - still created normally.
Test-Assert ($null -ne $script:logErrorFile -and $null -ne $script:logWarnFile) "Error/Warn file paths are still set - the toggle only affects the Summary file"
Write-Host ""

# ==============================================================================
#  Scenario H3: -DisableSummaryFile is ignored when FullLogging is $true
# ==============================================================================
Write-Host "=== Scenario H3: -DisableSummaryFile ignored in full-logging mode ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\H3\Path" -FullLogging $true -DisableSummaryFile $true -ScriptDir $scratchDir

Test-Assert ($script:SummaryFileEnabled -eq $true) "SummaryFileEnabled stays true in full-logging mode regardless of -DisableSummaryFile"
Write-Log "a summary line in full-logging mode" -Level Summary
$fullLogContent = Get-Content -LiteralPath $script:logFile
Test-Assert ($fullLogContent -like "*a summary line in full-logging mode*") "Summary-level lines still land in the combined log file in full-logging mode"
Write-Host ""

# ==============================================================================
#  Scenario I: Write-Log with a real Mutex does not deadlock or throw
# ==============================================================================
Write-Host "=== Scenario I: Write-Log with a real Mutex ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\I\Path" -FullLogging $true -ScriptDir $scratchDir
$script:logMutex = [System.Threading.Mutex]::new($false, ("LoggingHarnessMutex_" + [guid]::NewGuid().ToString("N")))

$mutexThrew = $false
try {
    for ($i = 0; $i -lt 5; $i++) { Write-Log ("mutex-guarded line " + $i) }
} catch { $mutexThrew = $true }
Test-Assert (-not $mutexThrew) "5 sequential Write-Log calls through a real Mutex completed without throwing/deadlocking"
$script:logMutex.Dispose()
$script:logMutex = $null
Write-Host ""

# ==============================================================================
#  Scenario J: Write-Log inside
#  a REAL runspace worker, including the shape that is easy to break -
#  a Write-Log call from inside a .GetNewClosure()'d block created inside
#  another -SharedFunctionNames function (every [System.Lazy] factory in
#  Controller.ps1 is exactly this). There, a propagated function's $script:
#  resolves to the closure's own EMPTY module scope, so a naive Write-Log
#  would see no queue/paths/flags: print raw and write no file (the closure
#  line would never reach the queue or any file). Instead both calls enqueue, the
#  worker never writes a file itself, and the main thread's flush lands
#  both lines in the main run's log file.
# ==============================================================================
Write-Host "=== Scenario J: Write-Log from inside a runspace worker (direct + closure) ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\Main\Path" -FullLogging $true -ScriptDir $scratchDir
Write-Log "main thread's own line"
$mainThreadLogFile = $script:logFile

function Invoke-HarnessWorkerClosureLog {
    $closure = { Write-Log "worker line from a closure" -Level Error }.GetNewClosure()
    & $closure
}
$iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
foreach ($fn in @(Get-LoggingSharedFunctionNames) + @('Invoke-HarnessWorkerClosureLog')) {
    $fnDef = (Get-Item ("Function:\" + $fn)).Definition
    $iss.Commands.Add((New-Object System.Management.Automation.Runspaces.SessionStateFunctionEntry -ArgumentList $fn, $fnDef))
}
$pool = [RunspaceFactory]::CreateRunspacePool(1, 1, $iss, $Host)
$pool.Open()

$workerOwnLogFile = Join-Path $scratchDir "worker-own-log.log"
$jQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
# Seeded exactly the way Controller.ps1's/ZipPipeline.ps1's real worker
# bodies do it - including a worker-side log path, to prove it's ignored.
$worker = {
    param($ConsoleQueue, $LogFilePath)
    $script:workerConsoleQueue = $ConsoleQueue
    $script:FullLogging        = $true
    $script:logFile            = $LogFilePath
    Write-Log "worker line, direct" -Level Warn
    Invoke-HarnessWorkerClosureLog
}
$ps = [PowerShell]::Create()
$ps.RunspacePool = $pool
$null = $ps.AddScript($worker).AddArgument($jQueue).AddArgument($workerOwnLogFile)
$handle = $ps.BeginInvoke()
$null = $ps.EndInvoke($handle)
$jErrors = @($ps.Streams.Error)
$ps.Dispose()
$pool.Close(); $pool.Dispose()

Test-Assert ($jErrors.Count -eq 0) ("the worker ran without errors (got " + $jErrors.Count + ": " + ($jErrors -join '; ') + ")")
$jItems = @($jQueue.ToArray())
Test-Assert (@($jItems | Where-Object { $_.Message -eq "worker line, direct" }).Count -eq 1) "a direct worker Write-Log was enqueued"
Test-Assert (@($jItems | Where-Object { $_.Message -eq "worker line from a closure" -and $_.Level -eq "Error" }).Count -eq 1) "a worker Write-Log from inside a .GetNewClosure()'d block was ALSO enqueued (the case that used to print raw and drop from every log)"
Test-Assert (-not (Test-Path -LiteralPath $workerOwnLogFile)) "the worker never wrote a log file of its own"
Flush-ConsoleQueue -Queue $jQueue
$mainContent = Get-Content -LiteralPath $mainThreadLogFile -Raw
Test-Assert ($mainContent -like "*main thread's own line*") "the main thread's log file has its own message"
Test-Assert ($mainContent -like "*worker line, direct*" -and $mainContent -like "*[[]Error[]] worker line from a closure*") "after the main thread flushes, BOTH worker lines are in the main run's log file"
Write-Host ""

# ==============================================================================
#  Scenario K: Write-LogFileSummary smoke test (cosmetic, just must not throw)
# ==============================================================================
Write-Host "=== Scenario K: Write-LogFileSummary ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\K\Path" -FullLogging $true -ScriptDir $scratchDir
$fullThrew = $false
try { Write-LogFileSummary } catch { $fullThrew = $true }
Test-Assert (-not $fullThrew) "Write-LogFileSummary does not throw in full-logging mode"

Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\K2\Path" -FullLogging $false -ScriptDir $scratchDir
$splitThrew = $false
try { Write-LogFileSummary } catch { $splitThrew = $true }
Test-Assert (-not $splitThrew) "Write-LogFileSummary does not throw in split-log mode"
Write-Host ""

# ==============================================================================
#  Scenario L: WaitOne() on an abandoned mutex - Write-Log must not throw,
#  must still write the line, and must leave the mutex properly released
#  (not just "caught and moved on" while secretly still holding it, which
#  would re-trigger AbandonedMutexException on every subsequent call
#  forever). Abandonment is produced for real via a background runspace
#  (matching Scenario J's already-proven-safe machinery) that opens the
#  SAME named mutex, acquires it, and returns without releasing - NOT via
#  a raw System.Threading.Thread: a scriptblock cast to
#  [System.Threading.ThreadStart] run on a bare CLR thread would crash
#  the entire harness process outright (no PASS/FAIL output, no summary -
#  just exit 5), because a PowerShell
#  scriptblock needs an associated runspace to execute - invoking one on a
#  thread with no runspace throws immediately, and an unhandled exception
#  on a background thread terminates the whole process by default .NET
#  behavior. This uses the same runspace-based technique as the
#  rest of this harness.
# ==============================================================================
Write-Host "=== Scenario L: Write-Log recovers from an abandoned mutex ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\L\Path" -FullLogging $true -ScriptDir $scratchDir

$abandonMutexName = "LoggingHarnessAbandonMutex_" + [guid]::NewGuid().ToString("N")
$sharedMutex = [System.Threading.Mutex]::new($false, $abandonMutexName)

$abandonPool = [RunspaceFactory]::CreateRunspacePool(1, 1)
$abandonPool.Open()
$abandonPs = [PowerShell]::Create()
$abandonPs.RunspacePool = $abandonPool
$null = $abandonPs.AddScript({
    param($MutexName)
    $m = [System.Threading.Mutex]::OpenExisting($MutexName)
    $null = $m.WaitOne()
    # deliberately no ReleaseMutex - once this runspace worker finishes
    # and is torn down, the mutex is left genuinely abandoned.
})
$null = $abandonPs.AddArgument($abandonMutexName)
$abandonHandle = $abandonPs.BeginInvoke()
$null = $abandonPs.EndInvoke($abandonHandle)   # blocks until the worker has acquired-and-returned
$abandonPs.Dispose()
$abandonPool.Close()
$abandonPool.Dispose()

$script:logMutex = $sharedMutex

$abandonThrew = $false
try { Write-Log "line written despite an abandoned mutex" } catch { $abandonThrew = $true }
Test-Assert (-not $abandonThrew) "Write-Log does not throw when WaitOne() hits an abandoned mutex"

$logContentL = Get-Content -LiteralPath $script:logFile
Test-Assert ($logContentL -like "*line written despite an abandoned mutex*") "the line was still written despite the abandoned mutex"

$secondCallThrew = $false
try { Write-Log "second line, proving the mutex was properly released" } catch { $secondCallThrew = $true }
Test-Assert (-not $secondCallThrew) "a second Write-Log call afterward also succeeds - the mutex was released, not left held"

$script:logMutex.Dispose()
$script:logMutex = $null
Write-Host ""

# ==============================================================================
#  Scenario M: full-logging
#  mode must not Recycle-Bin a previous run's own timestamped log when
#  the NEXT run against the same target starts - the log the user was
#  actively looking at right after that run finished would vanish out from
#  under them. A uniquely-timestamped file has no
#  reason to ever be auto-deleted (split-log mode's fixed-name
#  Errors/Warnings files accumulate across runs instead - see
#  Scenario M3/M4 below). This scenario locks in that old timestamped
#  logs for the same target survive.
# ==============================================================================
Write-Host "=== Scenario M: full-logging mode no longer deletes a previous run's own log ===" -ForegroundColor Cyan
$script:recycleBinCalls.Clear()

Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\M-TargetA\Path" -FullLogging $true -ScriptDir $scratchDir
$aFirstLogFile = $script:logFile
Write-Log "target A, first run"

Start-Sleep -Milliseconds 1100   # distinct HHmmss timestamp for target A's second run
Reset-LoggingState
$outputM = Initialize-LogPaths -TargetPath "C:\M-TargetA\Path" -FullLogging $true -ScriptDir $scratchDir
$aSecondLogFile = $script:logFile
Write-Log "target A, second run"

Test-Assert ($null -eq $outputM) ("Initialize-LogPaths produced no stray output on a second run against the same target (got: " + ($outputM -join ", ") + ")")
Test-Assert ($aSecondLogFile -ne $aFirstLogFile) "target A's second run still got its own distinct timestamped file"
Test-Assert ($script:recycleBinCalls.Count -eq 0) ("Move-ToRecycleBin was never called for full-logging mode's own log files (got " + $script:recycleBinCalls.Count + " call(s))")
Test-Assert (Test-Path -LiteralPath $aFirstLogFile) "target A's FIRST run's log file is still on disk after the second run - not auto-deleted"
Test-Assert (Test-Path -LiteralPath $aSecondLogFile) "target A's second run's own log file exists too - both survive side by side"
Write-Host ""

# ==============================================================================
#  (There is no Scenario M2: full-logging mode has no old-log-cleanup
#  try/catch to test - see Scenario M above. Split-log mode's "a failing
#  Move-ToRecycleBin does not propagate" coverage lives in
#  Scenario M3 below.)
# ==============================================================================

# ==============================================================================
#  Scenario M3 (split-log mode never clears Errors/Warnings, so
#  Move-ToRecycleBin is never called for either of them): confirms real Error/Warn content written in
#  one run is still present, verbatim, after a second Initialize-LogPaths
#  call against the same target - multiple runs' content coexists in the
#  same file, separated by their own run headers.
# ==============================================================================
Write-Host "=== Scenario M3: split-mode Errors/Warnings accumulate real content across multiple runs ===" -ForegroundColor Cyan
$script:recycleBinCalls.Clear()
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\M3\Path" -FullLogging $false -ScriptDir $scratchDir
$m3ErrorFile = $script:logErrorFile
$m3WarnFile  = $script:logWarnFile
Write-Log "run 1 error content" -Level Error
Write-Log "run 1 warn content" -Level Warn

Initialize-LogPaths -TargetPath "C:\M3\Path" -FullLogging $false -ScriptDir $scratchDir
Write-Log "run 2 error content" -Level Error
Write-Log "run 2 warn content" -Level Warn

Test-Assert ($script:recycleBinCalls.Count -eq 0) ("Move-ToRecycleBin is never called for split-log Errors/Warnings anymore (got " + $script:recycleBinCalls.Count + " call(s))")
$m3ErrorContent = Get-Content -LiteralPath $m3ErrorFile -Raw
$m3WarnContentM3 = Get-Content -LiteralPath $m3WarnFile -Raw
Test-Assert ($m3ErrorContent -like "*run 1 error content*" -and $m3ErrorContent -like "*run 2 error content*") "both runs' error content are present in the same Errors file"
Test-Assert ($m3WarnContentM3 -like "*run 1 warn content*" -and $m3WarnContentM3 -like "*run 2 warn content*") "both runs' warn content are present in the same Warnings file"
Write-Host ""

# ==============================================================================
#  Scenario M4 (no clearing to fail at, but
#  Initialize-LogPaths' own run-header write must still produce no stray
#  output on its own output stream on a repeat call against an existing,
#  already-populated pair of Errors/Warnings files).
# ==============================================================================
Write-Host "=== Scenario M4: Initialize-LogPaths produces no stray output on a repeat call ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\M4\Path" -FullLogging $false -ScriptDir $scratchDir
Write-Log "existing content from an earlier run" -Level Warn

$outputM4 = Initialize-LogPaths -TargetPath "C:\M4\Path" -FullLogging $false -ScriptDir $scratchDir
Test-Assert ($null -eq $outputM4) ("Initialize-LogPaths produced no output on a repeat call (got: " + ($outputM4 -join ", ") + ")")
Write-Host ""

# ==============================================================================
#  Scenario M5: Complete-LogRun moves this run's own
#  newly-appended Errors/Warnings content above whatever existed before the
#  run started, preserving each side's own internal chronological order -
#  the newest run ends up on top, matching Write-SummaryLog's own
#  prepend-block behavior for Summary.
# ==============================================================================
Write-Host "=== Scenario M5: Complete-LogRun moves this run's content to the top ===" -ForegroundColor Cyan
# Deliberately ONE Initialize-LogPaths call for both "runs" - matches
# the real Invoke-MainLoop, which calls Initialize-LogPaths once at
# bootstrap and Start-LogRun once per iteration, NOT Initialize-LogPaths
# per iteration. Calling Initialize-LogPaths again for "run 2" would
# re-capture a fresh prior-content snapshot and mask a real bug (every run
# after the first getting no header and a stale snapshot, so
# Complete-LogRun's own StartsWith check silently no-ops).
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\M5\Path" -FullLogging $false -ScriptDir $scratchDir
$m5ErrorFile = $script:logErrorFile

Start-LogRun
Write-Log "run 1, first error" -Level Error
Write-Log "run 1, second error" -Level Error
Complete-LogRun

Start-LogRun
Write-Log "run 2, first error" -Level Error
Write-Log "run 2, second error" -Level Error
Complete-LogRun

$m5Lines = @(Get-Content -LiteralPath $m5ErrorFile | Where-Object { $_ -like "*error*" })
Test-Assert ($m5Lines.Count -eq 4) ("all 4 error lines across both runs are present (got " + $m5Lines.Count + ")")
Test-Assert ($m5Lines[0] -like "*run 2, first error*" -and $m5Lines[1] -like "*run 2, second error*") "run 2's own lines are on top, in their own chronological order"
Test-Assert ($m5Lines[2] -like "*run 1, first error*" -and $m5Lines[3] -like "*run 1, second error*") "run 1's older lines are preserved below, still in their own chronological order"
Write-Host ""

# ==============================================================================
#  Scenario M6: Complete-LogRun is a no-op in full-logging mode (nothing to
#  reorder - one combined file, no split Errors/Warnings) and a no-op when
#  a target file doesn't exist yet (a genuinely clean first-ever run).
# ==============================================================================
Write-Host "=== Scenario M6: Complete-LogRun no-ops in full-logging mode and for a missing file ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\M6\Path" -FullLogging $true -ScriptDir $scratchDir
Write-Log "full-logging content" -Level Error
$m6FullLogContentBefore = Get-Content -LiteralPath $script:logFile -Raw
$outputM6a = Complete-LogRun
$m6FullLogContentAfter = Get-Content -LiteralPath $script:logFile -Raw
Test-Assert ($null -eq $outputM6a) "Complete-LogRun produces no output in full-logging mode"
Test-Assert ($m6FullLogContentBefore -eq $m6FullLogContentAfter) "the full-logging file is untouched by Complete-LogRun"

Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\M6b\Path" -FullLogging $false -ScriptDir $scratchDir
Remove-Item -LiteralPath $script:logErrorFile -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $script:logWarnFile  -Force -ErrorAction SilentlyContinue
$outputM6b = Complete-LogRun
Test-Assert ($null -eq $outputM6b) "Complete-LogRun produces no output when the target file doesn't exist"
Write-Host ""

# ==============================================================================
#  Scenario M7: a locked
#  Warnings file must not make Start-LogRun/Complete-LogRun's own "degrade
#  to a Warn instead of throwing" catch throw a SECOND time, uncaught -
#  a Write-Log call in that catch would route straight back into the same locked
#  file it was reporting on. Both functions must survive a locked
#  Warnings file without throwing at all.
# ==============================================================================
Write-Host "=== Scenario M7: Start-LogRun/Complete-LogRun survive a locked Warnings file ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\M7\Path" -FullLogging $false -ScriptDir $scratchDir
# Establish a real prior run first so Complete-LogRun has something to
# (attempt to) reorder, then lock the file for both calls under test.
Start-LogRun
Write-Log "m7 pre-lock warning" -Level Warn
Complete-LogRun

$lockM7 = [System.IO.File]::Open($script:logWarnFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
try {
    $m7StartThrew = $false
    try { Start-LogRun } catch { $m7StartThrew = $true }
    $m7CompleteThrew = $false
    try { Complete-LogRun } catch { $m7CompleteThrew = $true }
} finally {
    $lockM7.Close()
}
Test-Assert (-not $m7StartThrew) "Start-LogRun does not throw when the Warnings file is locked"
Test-Assert (-not $m7CompleteThrew) "Complete-LogRun does not throw when the Warnings file is locked"
Write-Host ""

# ==============================================================================
#  Scenario N: Initialize-LogMutex creates a working mutex from
#  $script:pathHash (set by a prior Initialize-LogPaths call).
# ==============================================================================
Write-Host "=== Scenario N: Initialize-LogMutex from `$script:pathHash ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\N\Path" -FullLogging $true -ScriptDir $scratchDir
Initialize-LogMutex

Test-Assert ($null -ne $script:logMutex) "logMutex is set after Initialize-LogMutex"
$mutexUsable = $false
try {
    $null = $script:logMutex.WaitOne()
    $script:logMutex.ReleaseMutex()
    $mutexUsable = $true
} catch { }
Test-Assert $mutexUsable "the created mutex can be waited on and released without throwing"
$script:logMutex.Dispose()
Write-Host ""

# ==============================================================================
#  Scenario N2: two separate Initialize-LogMutex calls with the same
#  explicit -PathHash produce handles to the SAME underlying OS mutex -
#  proven via real cross-thread contention (a worker runspace opening the
#  mutex by its "JxlLogMutex_" + PathHash name cannot acquire it while the
#  main thread holds it), not just "both didn't throw".
# ==============================================================================
Write-Host "=== Scenario N2: Initialize-LogMutex -PathHash is the same mutex across callers ===" -ForegroundColor Cyan
$sharedHash = "N2TESTHASH0123456789"
Reset-LoggingState
Initialize-LogMutex -PathHash $sharedHash
$null = $script:logMutex.WaitOne()   # acquire on the main (harness) thread

$n2Pool = [RunspaceFactory]::CreateRunspacePool(1, 1)
$n2Pool.Open()
$n2Ps = [PowerShell]::Create()
$n2Ps.RunspacePool = $n2Pool
$null = $n2Ps.AddScript({
    param($MutexName)
    $m = [System.Threading.Mutex]::OpenExisting($MutexName)
    return $m.WaitOne(500)
})
$null = $n2Ps.AddArgument("JxlLogMutex_" + $sharedHash)
$n2Handle = $n2Ps.BeginInvoke()
$n2Output = @($n2Ps.EndInvoke($n2Handle))
$n2Ps.Dispose(); $n2Pool.Close(); $n2Pool.Dispose()

$acquiredByWorker = [bool]$n2Output[0]
Test-Assert (-not $acquiredByWorker) "a worker opening the mutex by its 'JxlLogMutex_' + PathHash name cannot acquire it while the main thread holds it (proves same underlying OS mutex)"

$script:logMutex.ReleaseMutex()
$script:logMutex.Dispose()
Write-Host ""

# ==============================================================================
#  Scenario N2b: calling
#  Initialize-LogMutex a SECOND time does NOT dispose whatever mutex was
#  already at $script:logMutex - locks in a deliberate contract, not an
#  oversight. ZipParallelProcessing.ps1's own caller saves the old
#  reference before calling this function specifically so it can restore
#  it afterward; if this function disposed the old mutex itself, that
#  saved reference would be dead by the time the caller tries to restore
#  and reuse it. Verified directly: the reference from the FIRST call
#  still works (WaitOne succeeds) after a second Initialize-LogMutex call
#  overwrites $script:logMutex.
# ==============================================================================
Write-Host "=== Scenario N2b: a second Initialize-LogMutex call does not dispose the previous mutex reference ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogMutex -PathHash "N2bFIRSTHASH0123456"
$firstMutexN2b = $script:logMutex
Initialize-LogMutex -PathHash "N2bSECONDHASH0123456"
Test-Assert (-not [object]::ReferenceEquals($firstMutexN2b, $script:logMutex)) "sanity check: the second call really did produce a different Mutex object"
$firstStillUsableN2b = $false
try { $firstStillUsableN2b = $firstMutexN2b.WaitOne(0) } catch { }
Test-Assert $firstStillUsableN2b "the FIRST call's mutex reference is still usable (not disposed) after a second Initialize-LogMutex call"
if ($firstStillUsableN2b) { $firstMutexN2b.ReleaseMutex() }
$firstMutexN2b.Dispose()
$script:logMutex.Dispose()
Write-Host ""

# ==============================================================================
#  Scenario N2c: Invoke-MutexGuardedWrite's own WaitOne() has a
#  timeout - without one, a mutex still held by a genuinely live process (not an
#  abandoned one - Scenario L already covers that case) blocked every
#  later write against the same target path forever. Same real
#  cross-thread contention setup as Scenario N2 (main thread holds the
#  named OS mutex, a worker calls through the real code path), but proving
#  Invoke-MutexGuardedWrite itself returns instead of hanging, skips the
#  write, and reports a console warning.
# ==============================================================================
Write-Host "=== Scenario N2c: Invoke-MutexGuardedWrite times out and skips the write instead of hanging forever ===" -ForegroundColor Cyan
Reset-LoggingState
$n2cHash = "N2cTESTHASH0123456"
Initialize-LogMutex -PathHash $n2cHash

# .NET Mutex is thread-affine and recursive for its OWNING thread - holding
# it on this same (harness) thread and then calling Invoke-MutexGuardedWrite
# from here too would just re-enter for free, proving nothing (it would
# return immediately). Needs genuine CROSS-THREAD contention, same as Scenario N2 - a
# worker runspace opens the mutex by name and holds it deliberately longer
# than Invoke-MutexGuardedWrite's own 10s timeout, standing in for an
# orphaned process that never released it.
$n2cPool = [RunspaceFactory]::CreateRunspacePool(1, 1)
$n2cPool.Open()
$n2cHolderPs = [PowerShell]::Create()
$n2cHolderPs.RunspacePool = $n2cPool
$null = $n2cHolderPs.AddScript({
    param($MutexName)
    $m = [System.Threading.Mutex]::OpenExisting($MutexName)
    $null = $m.WaitOne()
    Start-Sleep -Seconds 12
    $m.ReleaseMutex()
})
$null = $n2cHolderPs.AddArgument("JxlLogMutex_" + $n2cHash)
$n2cHolderHandle = $n2cHolderPs.BeginInvoke()
Start-Sleep -Milliseconds 500   # give the worker a real head start acquiring it

$script:hostLinesN2c = New-Object System.Collections.Generic.List[string]
$realWriteLogLineToHostN2c = ${function:Write-LogLineToHost}
function Write-LogLineToHost {
    param([string]$Line, [string]$Level)
    $script:hostLinesN2c.Add($Line)
    & $script:realWriteLogLineToHostN2cRef -Line $Line -Level $Level
}
$script:realWriteLogLineToHostN2cRef = $realWriteLogLineToHostN2c

$script:actionRanN2c = $false
$swN2c = [System.Diagnostics.Stopwatch]::StartNew()
Invoke-MutexGuardedWrite { $script:actionRanN2c = $true }
$swN2c.Stop()

${function:Write-LogLineToHost} = $realWriteLogLineToHostN2c
$null = $n2cHolderPs.EndInvoke($n2cHolderHandle)
$n2cHolderPs.Dispose(); $n2cPool.Close(); $n2cPool.Dispose()
$script:logMutex.Dispose()

Test-Assert ($swN2c.Elapsed.TotalSeconds -ge 9 -and $swN2c.Elapsed.TotalSeconds -lt 15) ("returned after roughly its own 10s timeout, not instantly and not hanging forever (took " + [math]::Round($swN2c.Elapsed.TotalSeconds, 2) + "s)")
Test-Assert (-not $script:actionRanN2c) "the write was skipped, not attempted, once the wait timed out"
Test-Assert (($script:hostLinesN2c | Where-Object { $_ -match "mutex" }).Count -ge 1) "a warning about the stuck mutex was reported straight to the console"
Write-Host ""

# ==============================================================================
#  Scenario N3: Initialize-LogMutex throws a clear, actionable error when
#  no -PathHash is supplied and $script:pathHash was never set.
# ==============================================================================
Write-Host "=== Scenario N3: Initialize-LogMutex with no PathHash available throws clearly ===" -ForegroundColor Cyan
Reset-LoggingState
$n3Threw = $false
try { Initialize-LogMutex } catch { $n3Threw = ($_.Exception.Message -like "*Initialize-LogPaths*") }
Test-Assert $n3Threw "Initialize-LogMutex throws a clear error pointing at Initialize-LogPaths when no PathHash is available"
Write-Host ""

# ==============================================================================
#  Scenario O: Initialize-CleanConsoleOutput - Write-Log's console echo is
#  fully suppressed on the main thread's direct-Write-Host path when
#  enabled, log file writes are completely unaffected, and disabling it
#  again resumes normal echo. Captured via a real 6>&1 redirect (the same
#  technique CleanConsoleRendering.Harness.ps1 uses), not by reasoning
#  about the code - confirms nothing is actually printed, not just that
#  the code "looks like" it wouldn't be.
# ==============================================================================
Write-Host "=== Scenario O: Initialize-CleanConsoleOutput suppresses console echo ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\O\Path" -FullLogging $true -ScriptDir $scratchDir
Initialize-CleanConsoleOutput -Enabled $true

$outputO = & { Write-Log "should not print to console" -Level Warn } 6>&1
Test-Assert ($outputO.Count -eq 0) ("no console output was produced while Clean Console Output is enabled (got " + $outputO.Count + " record(s))")

$logContentO = Get-Content -LiteralPath $script:logFile
Test-Assert ($logContentO -like "*should not print to console*") "the line was still written to the log FILE - only the console echo is suppressed"

# A worker never applies the CCR policy itself (it can't reliably see the
# toggle - see Scenario J) - it always enqueues, flagged ForceConsole=false,
# and Flush-ConsoleQueue applies the CCR policy on the main thread (Scenario G2).
$script:workerConsoleQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
Write-Log "queued, suppressed at flush" -Level Warn
$peekedO = $null
$null = $script:workerConsoleQueue.TryPeek([ref]$peekedO)
Test-Assert ($script:workerConsoleQueue.Count -eq 1 -and $peekedO.ForceConsole -eq $false) "a worker-side Write-Log still enqueues under CCR, flagged ForceConsole=false for the main thread to decide"
$script:workerConsoleQueue = $null

Initialize-CleanConsoleOutput -Enabled $false
$outputO2 = & { Write-Log "should print again" -Level Warn } 6>&1
Test-Assert ($outputO2.Count -gt 0) "disabling the toggle again resumes normal console echo"
Write-Host ""

# ==============================================================================
#  Scenario P: Write-Log called before Initialize-LogPaths has ever run
#  Without a guard this would throw ParameterBindingValidationException
#  ("Cannot bind argument to parameter 'FilePath' because it is null") in
#  both full-logging and split-log mode, as Write-SummaryLog's equivalent
#  case would. Not reachable in the real script
#  (Initialize-LogPaths always runs first), but this proves the
#  guard works, in both modes, for every level that
#  writes to a file.
# ==============================================================================
Write-Host "=== Scenario P: Write-Log before Initialize-LogPaths degrades instead of throwing ===" -ForegroundColor Cyan
Reset-LoggingState   # logFile/logErrorFile/logWarnFile/FullLogging all back to their un-initialized defaults

$threwP1 = $false
try { Write-Log "split-log mode, before init" -Level Error } catch { $threwP1 = $true }
Test-Assert (-not $threwP1) "split-log mode, -Level Error, before Initialize-LogPaths - does not throw"

$threwP2 = $false
try { Write-Log "split-log mode, before init" -Level Warn } catch { $threwP2 = $true }
Test-Assert (-not $threwP2) "split-log mode, -Level Warn, before Initialize-LogPaths - does not throw"

$script:FullLogging = $true
$threwP3 = $false
try { Write-Log "full-logging mode, before init" -Level Info } catch { $threwP3 = $true }
Test-Assert (-not $threwP3) "full-logging mode, before Initialize-LogPaths - does not throw"
$script:FullLogging = $false

# Once real paths ARE set, Write-Log still works normally - the guard
# only skips the file write when the target path is genuinely unset, it
# doesn't break the normal case.
Initialize-LogPaths -TargetPath "C:\P\Path" -FullLogging $false -ScriptDir $scratchDir
Write-Log "a real line after init" -Level Error
$logContentP = Get-Content -LiteralPath $script:logErrorFile -Raw
Test-Assert ($logContentP -like "*a real line after init*") "Write-Log still writes normally once Initialize-LogPaths has actually run"
Write-Host ""

# ==============================================================================
#  Scenario Q: -ForceConsole
#  bypasses the Clean Console Output console-echo gate. Mode 5/Cover
#  Deletion has no CCR live-progress display of its own to replace the
#  suppressed console lines with, so without -ForceConsole it would report nothing
#  to the console at all with CCO on, silently, while still working and
#  file-logging normally. Main-thread path checked via a real 6>&1
#  capture; the worker path via the flag the queued entry carries.
# ==============================================================================
Write-Host "=== Scenario Q: Write-Log -ForceConsole bypasses the Clean Console Output gate ===" -ForegroundColor Cyan
Reset-LoggingState
Initialize-LogPaths -TargetPath "C:\Q\Path" -FullLogging $true -ScriptDir $scratchDir
$script:CleanConsoleOutputEnabled = $true

$outputQ1 = & { Write-Log "suppressed under CCO" -Level Warn } 6>&1
Test-Assert (@($outputQ1).Count -eq 0) "without -ForceConsole, CCO suppresses the main thread's console echo"
$outputQ2 = & { Write-Log "forced through CCO" -Level Warn -ForceConsole } 6>&1
Test-Assert (@($outputQ2 | Where-Object { "$_" -like "*forced through CCO*" }).Count -eq 1) "-ForceConsole gets past the CCO gate on the main thread"

$script:workerConsoleQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
Write-Log "forced from a worker" -Level Warn -ForceConsole
$peekedQ = $null
$null = $script:workerConsoleQueue.TryPeek([ref]$peekedQ)
Test-Assert ($peekedQ.Message -eq "forced from a worker" -and $peekedQ.ForceConsole -eq $true) "a worker-side -ForceConsole is carried on the queued entry for the main thread to honour"

$script:workerConsoleQueue = $null
$script:CleanConsoleOutputEnabled = $false
Write-Host ""

# ==============================================================================
#  Scenario W: a locked/inaccessible log file must
#  not make Write-Log throw. A locked Errors file would otherwise throw
#  from inside the catch that's LOGGING the original error - escaping the
#  whole run over an unrelated conversion failure.
# ==============================================================================
Write-Host "=== Scenario W: Write-Log does not throw when its target file is locked ===" -ForegroundColor Cyan
Initialize-LogPaths -TargetPath "C:\W\Path" -FullLogging $false -ScriptDir $scratchDir
Initialize-LogMutex

$lockedStream = [System.IO.File]::Open($script:logErrorFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
$threwW = $false
try {
    Write-Log "this should not throw even though the target file is locked" -Level Error
} catch {
    $threwW = $true
}
$lockedStream.Close()

Test-Assert (-not $threwW) "Write-Log swallowed the locked-file write failure instead of throwing"

# Sanity check: once unlocked, later writes to the same file still work -
# the swallow above didn't leave the mutex or file handle in a bad state.
Write-Log "this one should actually land" -Level Error
$errorContentW = [System.IO.File]::ReadAllText($script:logErrorFile)
Test-Assert ($errorContentW.Contains("this one should actually land")) "a later write to the same file after the lock is released still succeeds"
Write-Host ""

# ==============================================================================
#  Scenario W2: a failed log write says so on the console, once
#  per file per run - not silently, and not once per line while the file
#  stays locked. Start-LogRun (a new run) re-arms the warning.
# ==============================================================================
Write-Host "=== Scenario W2: a locked log file warns once per run, not per line ===" -ForegroundColor Cyan
Initialize-LogPaths -TargetPath "C:\W2\Path" -FullLogging $false -ScriptDir $scratchDir
Initialize-LogMutex
Start-LogRun
$lockedW2 = [System.IO.File]::Open($script:logErrorFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
try {
    $firstW2  = @(& { Write-Log "first lost line" -Level Error } 6>&1)
    $secondW2 = @(& { Write-Log "second lost line" -Level Error; Write-Log "third lost line" -Level Error } 6>&1)
} finally {
    $lockedW2.Close()
}
Test-Assert (@($firstW2 | Where-Object { "$_" -like "*Could not write to the log file*" }).Count -eq 1) "the first failed write prints one console warning naming the problem"
Test-Assert (@($firstW2 | Where-Object { "$_" -like "*first lost line*" }).Count -eq 1) "the line itself still reaches the console"
Test-Assert (@($secondW2 | Where-Object { "$_" -like "*Could not write to the log file*" }).Count -eq 0) "later failed writes to the same file in the same run do not warn again"
Test-Assert (@($secondW2 | Where-Object { "$_" -like "*lost line*" }).Count -eq 2) "and their lines still reach the console"

Start-LogRun
$lockedW2 = [System.IO.File]::Open($script:logErrorFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
try {
    $nextRunW2 = @(& { Write-Log "lost line in the next run" -Level Error } 6>&1)
} finally {
    $lockedW2.Close()
}
Test-Assert (@($nextRunW2 | Where-Object { "$_" -like "*Could not write to the log file*" }).Count -eq 1) "a new run (Start-LogRun) warns again"
Write-Host ""

# ==============================================================================
#  Scenario W3: Write-SummaryLog with its file locked warns and
#  carries on. Without a catch, the end-
#  of-run summary would throw out of Write-SummaryReport.
# ==============================================================================
Write-Host "=== Scenario W3: Write-SummaryLog does not throw when the summary file is locked ===" -ForegroundColor Cyan
$lockedW3 = [System.IO.File]::Open($script:logSummaryFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
$threwW3 = $false
$outputW3 = @()
try {
    $outputW3 = @(& { Write-SummaryLog -Lines @("summary line") } 6>&1)
} catch {
    $threwW3 = $true
} finally {
    $lockedW3.Close()
}
Test-Assert (-not $threwW3) "Write-SummaryLog did not throw"
Test-Assert (@($outputW3 | Where-Object { "$_" -like "*Could not write this run's summary*" }).Count -eq 1) "it printed one console warning instead"
Write-SummaryLog -Lines @("summary line after unlock")
Test-Assert ([System.IO.File]::ReadAllText($script:logSummaryFile).Contains("summary line after unlock")) "a later summary write, once unlocked, still lands"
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

} finally {
    Remove-HarnessScratchDir -Path $scratchDir
}

if ($script:failCount -gt 0) { exit 1 } else { exit 0 }
