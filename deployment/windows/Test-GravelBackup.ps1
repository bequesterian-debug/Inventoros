[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$BackupRoot,
    [string]$ExternalBackupRoot,
    [string]$OffsiteBackupRoot,
    [string]$PolicyPath,
    [string]$PgRestorePath,
    [string]$TaskName = 'GRAVEL-Network-Backup',
    [switch]$SkipScheduledTaskCheck
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelBackupCommon.ps1')

$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$errors = New-Object System.Collections.Generic.List[string]
$checks = New-Object System.Collections.Generic.List[string]

$policy = $null
try {
    $policy = Get-GravelBackupPolicy -DataRoot $DataRoot -PolicyPath $PolicyPath
    $checks.Add("Backup policy loaded (schedule $($policy.ScheduleTime), keep count $($policy.RetentionKeepCount), keep days $($policy.RetentionKeepDays), weekly $($policy.RetentionKeepWeekly))")
} catch {
    $errors.Add("Backup policy error: $($_.Exception.Message)")
}

if ($null -ne $policy) {
    $localRoot = if (-not [string]::IsNullOrWhiteSpace($BackupRoot)) { $BackupRoot } else { $policy.LocalBackupRoot }
    try {
        $localRoot = Assert-GravelSafeBackupRoot $localRoot 'Local backup root'
        $checks.Add("Local backup root is safe: $localRoot")
    } catch {
        $errors.Add($_.Exception.Message)
        $localRoot = $null
    }
    if ($localRoot) {
        if (-not (Test-Path -LiteralPath $localRoot -PathType Container)) {
            $errors.Add("Local backup root is missing or inaccessible: $localRoot")
        } else {
            $checks.Add("Local backup root exists: $localRoot")
            $entries = @()
            foreach ($directory in @(Get-ChildItem -LiteralPath $localRoot -Directory -Force -ErrorAction SilentlyContinue)) {
                $test = Test-GravelBackupSet -BackupDirectory $directory.FullName -PgRestorePath $PgRestorePath
                if ($test.IsValid) {
                    $entries += [pscustomobject]@{ Directory = $directory.FullName; Name = $directory.Name; CreatedUtc = $test.CreatedUtc }
                } else {
                    $errors.Add("Invalid backup folder $($directory.Name): $($test.Errors -join '; ')")
                }
            }
            if ($entries.Count -eq 0) {
                $errors.Add("No verified backup found in $localRoot")
            } else {
                $latest = @($entries | Sort-Object -Property CreatedUtc -Descending | Select-Object -First 1)[0]
                $ageHours = ([DateTimeOffset]::UtcNow - $latest.CreatedUtc).TotalHours
                $checks.Add("Latest verified local backup: $($latest.Name) (age $([Math]::Round($ageHours, 1)) hours)")
                if ($ageHours -gt $policy.MaximumBackupAgeHours) {
                    $errors.Add("Latest verified backup is $([Math]::Round($ageHours, 1)) hours old; policy maximum is $($policy.MaximumBackupAgeHours) hours. Check the scheduled backup task.")
                }
            }
            try {
                $free = Get-GravelFreeBytes $localRoot
                $required = [long]$policy.EstimatedBackupSizeMB * 1MB
                $reserve = [long]$policy.MinimumFreeSpaceMB * 1MB
                if (Test-GravelDiskSpace $free $required $reserve) {
                    $checks.Add("Local backup disk space is sufficient ($([Math]::Floor($free / 1MB)) MB free)")
                } else {
                    $errors.Add("Local backup disk space is low: $([Math]::Floor($free / 1MB)) MB free; required $([Math]::Floor(($required + $reserve) / 1MB)) MB")
                }
            } catch {
                $errors.Add("Disk space check failed: $($_.Exception.Message)")
            }
        }
    }
    foreach ($named in @(
        @{ Label = 'External backup root'; Path = if ($PSBoundParameters.ContainsKey('ExternalBackupRoot')) { $ExternalBackupRoot } else { $policy.ExternalBackupRoot } },
        @{ Label = 'Offsite backup root'; Path = if ($PSBoundParameters.ContainsKey('OffsiteBackupRoot')) { $OffsiteBackupRoot } else { $policy.OffsiteBackupRoot } }
    )) {
        if ([string]::IsNullOrWhiteSpace([string]$named.Path)) { continue }
        try {
            $validated = Assert-GravelSafeBackupRoot ([string]$named.Path) $named.Label -ForbiddenRoot $DataRoot
            if (-not (Test-Path -LiteralPath $validated -PathType Container)) {
                $errors.Add("$($named.Label) is not accessible: $validated")
                continue
            }
            $copyEntries = @()
            foreach ($directory in @(Get-ChildItem -LiteralPath $validated -Directory -Force -ErrorAction SilentlyContinue)) {
                $test = Test-GravelBackupSet -BackupDirectory $directory.FullName -PgRestorePath $PgRestorePath
                if ($test.IsValid) { $copyEntries += [pscustomobject]@{ Name = $directory.Name; CreatedUtc = $test.CreatedUtc } }
                else { $errors.Add("$($named.Label) has an invalid backup folder $($directory.Name): $($test.Errors -join '; ')") }
            }
            if ($copyEntries.Count -eq 0) {
                $errors.Add("$($named.Label) has no verified backup: $validated")
            } else {
                $latestCopy = @($copyEntries | Sort-Object -Property CreatedUtc -Descending | Select-Object -First 1)[0]
                $checks.Add("$($named.Label) latest verified copy: $($latestCopy.Name)")
            }
        } catch {
            $errors.Add("$($named.Label) error: $($_.Exception.Message)")
        }
    }
    if (Test-GravelRestoreInProgress $DataRoot) {
        $checks.Add('A restore lock is currently active in DataRoot')
    } else {
        $checks.Add('No active restore lock')
    }
    $backupLockPath = Get-GravelBackupLockPath $DataRoot
    if (Test-Path -LiteralPath $backupLockPath) {
        $checks.Add("A backup lock file exists: $backupLockPath")
    } else {
        $checks.Add('No active backup lock')
    }
}

if (-not $SkipScheduledTaskCheck) {
    try {
        if (-not (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue)) {
            $errors.Add('Scheduled task cmdlets are not available to check task GRAVEL-Network-Backup.')
        } else {
            $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
            if (-not $task) {
                $errors.Add("Scheduled backup task '$TaskName' was not found. Run Register-GravelBackupTask.ps1.")
            } elseif ([string]$task.State -eq 'Disabled') {
                $errors.Add("Scheduled backup task '$TaskName' is disabled.")
            } else {
                $logonType = [string]$task.Principal.LogonType
                if ($logonType -ne 'Password') {
                    $errors.Add("Scheduled backup task '$TaskName' uses logon type '$logonType'. Re-run Register-GravelBackupTask.ps1 with password logon so backups run when the account is logged off and can open DPAPI credentials.")
                } else {
                    $checks.Add("Scheduled backup task '$TaskName' exists (state: $($task.State), logon: $logonType)")
                }
            }
        }
    } catch {
        $errors.Add("Scheduled backup task check failed: $($_.Exception.Message)")
    }
}

if ($errors.Count -gt 0) {
    foreach ($check in $checks) { Write-Host "  [OK] $check" }
    foreach ($item in $errors) { Write-Host "  [FAIL] $item" }
    throw "GRAVEL backup diagnostics found $($errors.Count) problem(s): $($errors -join '; ')"
}
Write-Host 'GRAVEL backup diagnostics OK.'
foreach ($check in $checks) { Write-Host "  [OK] $check" }
