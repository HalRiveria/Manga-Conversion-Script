# Scratch folders for the harnesses: each run gets one folder in %TEMP%, named
# <prefix>-<process id>-<guid>. A harness runs its scenarios in a try and calls
# Remove-HarnessScratchDir in the finally, which covers a pass, a failure, an
# error and Ctrl+C. Nothing in a force-killed process can clean up, so the next
# run of the same harness deletes that run's folder.

function Test-HarnessRunAlive {
    param(
        [Parameter(Mandatory)][int]$ProcessId,
        [Parameter(Mandatory)][datetime]$FolderCreated
    )
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $process) { return $false }
    # Windows reuses process ids: one that started after the folder was made isn't its owner.
    try {
        return ($process.StartTime -le $FolderCreated)
    } catch {
        # The start time isn't readable (a protected process), so don't risk deleting a live run's folder.
        return $true
    }
}

function Remove-HarnessScratchDir {
    param([Parameter(Mandatory)][string]$Path)
    $lastError = $null
    # Retried because a just-exited test program or a virus scan can hold a file open for a moment.
    for ($attempt = 1; $attempt -le 5; $attempt++) {
        if (-not (Test-Path -LiteralPath $Path)) { return }
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            return
        } catch {
            $lastError = $_.Exception.Message
            Start-Sleep -Milliseconds 200
        }
    }
    Write-Warning ("Couldn't delete the test scratch folder '" + $Path + "': " + $lastError + " Delete it by hand.")
}

function New-HarnessScratchDir {
    param([Parameter(Mandatory)][string]$Prefix)
    $tempRoot = [System.IO.Path]::GetTempPath()
    $namePattern = '^' + [regex]::Escape($Prefix) + '-(\d{1,9})-[0-9a-f]{32}$'
    foreach ($folder in @(Get-ChildItem -LiteralPath $tempRoot -Directory -Filter ($Prefix + "-*") -ErrorAction SilentlyContinue)) {
        if ($folder.Name -notmatch $namePattern) { continue }
        if (Test-HarnessRunAlive -ProcessId ([int]$Matches[1]) -FolderCreated $folder.CreationTime) { continue }
        Remove-HarnessScratchDir -Path $folder.FullName
    }
    $path = Join-Path $tempRoot ($Prefix + "-" + $PID + "-" + [guid]::NewGuid().ToString("N"))
    $null = New-Item -ItemType Directory -Path $path
    return $path
}
