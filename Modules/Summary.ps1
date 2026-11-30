# See module-descriptions.md for this module's full description.

function New-StatsTracker {
    return @{
        LooseImgConverted      = @{ Success = 0; Fail = 0; Skipped = 0 }
        LooseImgDeleted        = @{ Success = 0; Fail = 0 }
        LooseStaleCleaned      = @{ Success = 0; Fail = 0 }
        CoversNormalized       = @{ Success = 0; Fail = 0 }
        LooseAnimatedConverted = @{ Success = 0; Fail = 0; Skipped = 0 }
        LooseAnimatedDeleted   = @{ Success = 0; Fail = 0 }
        LooseFolderZipped      = @{ Success = 0; Fail = 0; Skipped = 0 }
        LooseFolderDeleted     = @{ Success = 0; Fail = 0 }
        ZipOnlyZipped          = @{ Success = 0; Fail = 0; Skipped = 0 }
        ZipOnlyFolderDeleted   = @{ Success = 0; Fail = 0 }
        InspectFailed          = @{ Count = 0 }
        Aborted                = $false
        ForceKilledCount       = 0
    }
}

function Format-ElapsedTime {
    param([Parameter(Mandatory)][timespan]$Elapsed)

    # Total hours, not .Hours: a run longer than a day must not wrap (25h -> "01h").
    return ("{0:D2}h {1:D2}m {2:D2}s" -f [int][Math]::Floor($Elapsed.TotalHours), $Elapsed.Minutes, $Elapsed.Seconds)
}

function Format-SummaryCount {
    param(
        [int]$Count,
        [Parameter(Mandatory)]
        [string]$Singular
    )

    $noun = $Singular
    if ($Count -ne 1) { $noun += "s" }
    return ($Count.ToString() + " " + $noun)
}

function Format-SummaryRow {
    param(
        [Parameter(Mandatory)]
        [string]$Label,
        [Parameter(Mandatory)]
        [string[]]$Parts
    )

    return ($Label.PadRight(10) + ": " + ($Parts -join ", "))
}

function Get-SummaryLines {
    param(
        [Parameter(Mandatory)]
        [hashtable]$Stats,
        [Parameter(Mandatory)]
        [string]$ElapsedString,
        [Parameter(Mandatory)]
        [hashtable]$ModeFlags,
        [bool]$FullLogging = $false
    )

    $modeNames = @{
        FullPipeline        = "Full Pipeline"
        ImageConversion     = "Image Conversion"
        AnimatedConversion  = "Animated Conversion"
        ZipFolders          = "Zip Folders"
    }

    $rows      = New-Object System.Collections.Generic.List[string]
    $attention = New-Object System.Collections.Generic.List[string]

    if ($ModeFlags.RunImageConversion) {
        $conv = $Stats.LooseImgConverted; $del = $Stats.LooseImgDeleted; $stale = $Stats.LooseStaleCleaned
        $parts = New-Object System.Collections.Generic.List[string]
        if ($conv.Success -gt 0)  { $parts.Add([string]$conv.Success + " converted") }
        if ($conv.Fail -gt 0)     { $parts.Add([string]$conv.Fail + " FAILED") }
        if ($conv.Skipped -gt 0)  { $parts.Add([string]$conv.Skipped + " skipped") }
        if ($del.Success -gt 0)   { $parts.Add((Format-SummaryCount -Count $del.Success -Singular "original") + " deleted") }
        if ($del.Fail -gt 0)      { $parts.Add((Format-SummaryCount -Count $del.Fail -Singular "original") + " NOT deleted") }
        if ($stale.Success -gt 0) { $parts.Add((Format-SummaryCount -Count $stale.Success -Singular "already-converted original") + " cleaned up") }
        if ($stale.Fail -gt 0)    { $parts.Add((Format-SummaryCount -Count $stale.Fail -Singular "already-converted original") + " NOT cleaned up") }
        if ($parts.Count -gt 0)   { $rows.Add((Format-SummaryRow -Label "Images" -Parts $parts.ToArray())) }
        if ($conv.Fail -gt 0)     { $attention.Add((Format-SummaryCount -Count $conv.Fail -Singular "image") + " failed") }
        $notDeleted = [int]$del.Fail + [int]$stale.Fail
        if ($notDeleted -gt 0)    { $attention.Add((Format-SummaryCount -Count $notDeleted -Singular "original image") + " not deleted") }
    }

    if ($ModeFlags.RunAnimatedConversion) {
        $conv = $Stats.LooseAnimatedConverted; $del = $Stats.LooseAnimatedDeleted
        $parts = New-Object System.Collections.Generic.List[string]
        if ($conv.Success -gt 0) { $parts.Add([string]$conv.Success + " converted") }
        if ($conv.Fail -gt 0)    { $parts.Add([string]$conv.Fail + " FAILED") }
        if ($conv.Skipped -gt 0) { $parts.Add([string]$conv.Skipped + " skipped (already converted)") }
        if ($del.Success -gt 0)  { $parts.Add((Format-SummaryCount -Count $del.Success -Singular "original") + " deleted") }
        if ($del.Fail -gt 0)     { $parts.Add((Format-SummaryCount -Count $del.Fail -Singular "original") + " NOT deleted") }
        if ($parts.Count -gt 0)  { $rows.Add((Format-SummaryRow -Label "Animated" -Parts $parts.ToArray())) }
        if ($conv.Fail -gt 0)    { $attention.Add((Format-SummaryCount -Count $conv.Fail -Singular "animated file") + " failed") }
        if ($del.Fail -gt 0)     { $attention.Add((Format-SummaryCount -Count $del.Fail -Singular "animated original") + " not deleted") }
    }

    $zip = $null; $folders = $null; $skipLabel = "skipped"
    if ($ModeFlags.RunZip)         { $zip = $Stats.LooseFolderZipped; $folders = $Stats.LooseFolderDeleted }
    elseif ($ModeFlags.RunZipOnly) { $zip = $Stats.ZipOnlyZipped;     $folders = $Stats.ZipOnlyFolderDeleted; $skipLabel = "skipped (animated originals kept)" }
    if ($null -ne $zip) {
        $parts = New-Object System.Collections.Generic.List[string]
        if ($zip.Success -gt 0)     { $parts.Add([string]$zip.Success + " zipped") }
        if ($zip.Fail -gt 0)        { $parts.Add([string]$zip.Fail + " FAILED") }
        if ($zip.Skipped -gt 0)     { $parts.Add([string]$zip.Skipped + " " + $skipLabel) }
        if ($folders.Success -gt 0) { $parts.Add((Format-SummaryCount -Count $folders.Success -Singular "folder") + " deleted") }
        if ($folders.Fail -gt 0)    { $parts.Add((Format-SummaryCount -Count $folders.Fail -Singular "folder") + " NOT deleted") }
        if ($parts.Count -gt 0)     { $rows.Add((Format-SummaryRow -Label "Chapters" -Parts $parts.ToArray())) }
        $notZipped = [int]$zip.Fail + [int]$zip.Skipped
        if ($notZipped -gt 0)       { $attention.Add((Format-SummaryCount -Count $notZipped -Singular "chapter") + " not zipped") }
        if ($folders.Fail -gt 0)    { $attention.Add((Format-SummaryCount -Count $folders.Fail -Singular "chapter folder") + " not deleted") }
    }

    if ($ModeFlags.RunImageConversion) {
        $covers = $Stats.CoversNormalized
        $parts = New-Object System.Collections.Generic.List[string]
        if ($covers.Success -gt 0) { $parts.Add([string]$covers.Success + " normalized") }
        if ($covers.Fail -gt 0)    { $parts.Add([string]$covers.Fail + " FAILED") }
        if ($parts.Count -gt 0)    { $rows.Add((Format-SummaryRow -Label "Covers" -Parts $parts.ToArray())) }
        if ($covers.Fail -gt 0)    { $attention.Add((Format-SummaryCount -Count $covers.Fail -Singular "cover") + " failed") }
    }

    # Kept apart from the Fail counts: these files were never tried.
    if (($ModeFlags.RunImageConversion -or $ModeFlags.RunAnimatedConversion) -and $Stats.InspectFailed.Count -gt 0) {
        $left = (Format-SummaryCount -Count $Stats.InspectFailed.Count -Singular "file")
        $rows.Add((Format-SummaryRow -Label "Left alone" -Parts @($left + " (name clash, or couldn't tell if animated)")))
        $attention.Add($left + " left alone")
    }

    $modeName = [string]$modeNames[[string]$ModeFlags['Mode']]
    $title = "SUMMARY"
    if ($modeName) { $title += ": " + $modeName }
    if ($Stats.Aborted) { $title += " - ABORTED" }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("=== " + $title + " (" + $ElapsedString + ") ===")
    foreach ($row in $rows) { $lines.Add($row) }
    if ($Stats.Aborted) {
        $abortText = "stopped before finishing"
        if ($Stats.ForceKilledCount -gt 0) { $abortText += ", " + (Format-SummaryCount -Count $Stats.ForceKilledCount -Singular "job") + " force-stopped after the drain timeout" }
        $lines.Add((Format-SummaryRow -Label "Aborted" -Parts @($abortText)))
    } elseif ($rows.Count -eq 0) {
        $lines.Add("Nothing was converted or zipped.")
    }
    if ($attention.Count -gt 0) {
        $logText = " - see the Errors/Warnings logs"
        if ($FullLogging) { $logText = " - see the log" }
        # A chapter skipped only because the run was aborted isn't in the logs.
        if ($Stats.Aborted -and $attention.Count -eq 1 -and $null -ne $zip -and $zip.Skipped -gt 0 -and [int]$zip.Fail -eq 0) { $logText = "" }
        $lines.Add((Format-SummaryRow -Label "Attention" -Parts $attention.ToArray()) + $logText)
    }

    return ,$lines.ToArray()
}

function Write-SummaryReport {
    param(
        [Parameter(Mandatory)]
        [string[]]$Lines,
        [Parameter(Mandatory)]
        [bool]$FullLogging
    )

    Write-Host ""
    # Not Write-Log: the console gets the lines without a timestamp and level,
    # even with Clean Console Output on. The full log still gets both.
    foreach ($line in $Lines) {
        Write-LogLineToRunFiles -Line (Format-LogLine -Message $line -Level "Summary") -Level "Summary"
        Write-LogLineToHost -Line $line -Level "Summary"
    }

    if (-not $FullLogging) {
        Write-SummaryLog -Lines $Lines
    }
}
