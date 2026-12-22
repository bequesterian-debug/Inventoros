[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$TaskName = 'GRAVEL-Network-Backup',
    [string]$BackupTime,
    [string]$BackupRoot,
    [string]$ExternalBackupRoot,
    [string]$OffsiteBackupRoot,
    [int]$KeepCount = 14,
    [int]$KeepDays = 30,
    [int]$KeepWeekly = 8,
    [int]$MinimumFreeSpaceMB = 2048,
    [int]$EstimatedBackupSizeMB = 512,
    [int]$MaximumBackupAgeHours = 36,
    [switch]$PolicyOnly,
    [switch]$InteractiveOnly
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelBackupCommon.ps1')

$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$policyPath = Join-Path $DataRoot 'backup-policy.json'
$policy = Get-GravelBackupPolicy -DataRoot $DataRoot -PolicyPath $policyPath

if (-not [string]::IsNullOrWhiteSpace($BackupTime)) { $policy.ScheduleTime = $BackupTime }
if ($PSBoundParameters.ContainsKey('BackupRoot')) { $policy.LocalBackupRoot = $BackupRoot }
$localRoot = Assert-GravelSafeBackupRoot $policy.LocalBackupRoot 'Local backup root' -ForbiddenRoot $AppRoot
$defaultBackupsRoot = Join-Path $DataRoot 'Backups'
if ((Test-GravelPathWithin $localRoot $DataRoot) -and -not (Test-GravelPathWithin $localRoot $defaultBackupsRoot)) {
    throw "Local backup root inside DataRoot must stay under '$defaultBackupsRoot': $localRoot"
}
$policy.LocalBackupRoot = $localRoot

$external = if ($PSBoundParameters.ContainsKey('ExternalBackupRoot')) { $ExternalBackupRoot } else { $policy.ExternalBackupRoot }
$offsite = if ($PSBoundParameters.ContainsKey('OffsiteBackupRoot')) { $OffsiteBackupRoot } else { $policy.OffsiteBackupRoot }
foreach ($named in @(
    @{ Label = 'External backup root'; Path = $external; Property = 'ExternalBackupRoot' },
    @{ Label = 'Offsite backup root'; Path = $offsite; Property = 'OffsiteBackupRoot' }
)) {
    if ([string]::IsNullOrWhiteSpace([string]$named.Path)) {
        if ($named.Property -eq 'ExternalBackupRoot') { $policy.ExternalBackupRoot = '' } else { $policy.OffsiteBackupRoot = '' }
        continue
    }
    $validated = Assert-GravelSafeBackupRoot ([string]$named.Path) $named.Label -ForbiddenRoot $AppRoot -AlsoForbiddenRoot $DataRoot
    if ((Test-GravelPathWithin $validated $localRoot) -or (Test-GravelPathWithin $localRoot $validated)) {
        throw "$($named.Label) must be separate from the local backup root: $validated"
    }
    if ($named.Property -eq 'ExternalBackupRoot') { $policy.ExternalBackupRoot = $validated } else { $policy.OffsiteBackupRoot = $validated }
}
if ($PSBoundParameters.ContainsKey('KeepCount')) { $policy.RetentionKeepCount = $KeepCount }
if ($PSBoundParameters.ContainsKey('KeepDays')) { $policy.RetentionKeepDays = $KeepDays }
if ($PSBoundParameters.ContainsKey('KeepWeekly')) { $policy.RetentionKeepWeekly = $KeepWeekly }
if ($PSBoundParameters.ContainsKey('MinimumFreeSpaceMB')) { $policy.MinimumFreeSpaceMB = $MinimumFreeSpaceMB }
if ($PSBoundParameters.ContainsKey('EstimatedBackupSizeMB')) { $policy.EstimatedBackupSizeMB = $EstimatedBackupSizeMB }
if ($PSBoundParameters.ContainsKey('MaximumBackupAgeHours')) { $policy.MaximumBackupAgeHours = $MaximumBackupAgeHours }

$savedPolicyPath = Save-GravelBackupPolicy -DataRoot $DataRoot -Policy $policy -PolicyPath $policyPath
Write-Host "Backup policy saved: $savedPolicyPath"
if ($PolicyOnly) {
    return
}

$backupScript = Join-Path $AppRoot 'deployment\windows\Backup-GravelNetwork.ps1'
if (-not (Test-Path -LiteralPath $backupScript -PathType Leaf)) {
    throw "Backup script not found: $backupScript"
}
$taskNameCheck = 'GRAVEL-Network-Server'
$serviceAccount = $null
if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
    $serverTask = Get-ScheduledTask -TaskName $taskNameCheck -ErrorAction SilentlyContinue
    if ($serverTask -and $serverTask.Principal -and -not [string]::IsNullOrWhiteSpace([string]$serverTask.Principal.UserId)) {
        $serviceAccount = [string]$serverTask.Principal.UserId
    }
}
if ([string]::IsNullOrWhiteSpace($serviceAccount)) {
    $serviceAccount = "$env:USERDOMAIN\$env:USERNAME"
}
try {
    $serviceSid = ([System.Security.Principal.NTAccount]::new($serviceAccount)).Translate([System.Security.Principal.SecurityIdentifier]).Value
    $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $serviceName = ([System.Security.Principal.SecurityIdentifier]::new($serviceSid)).Translate([System.Security.Principal.NTAccount]).Value
} catch {
    throw "Could not resolve the GRAVEL service account '$serviceAccount'."
}
if ($currentSid -ne $serviceSid) {
    throw "Run Register-GravelBackupTask.ps1 under the GRAVEL service account '$serviceName'. DPAPI encrypted backup and restore credentials are tied to that Windows account."
}

$argList = "-NoProfile -ExecutionPolicy Bypass -File `"$backupScript`" -AppRoot `"$AppRoot`" -DataRoot `"$DataRoot`""
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argList -WorkingDirectory $AppRoot
$trigger = New-ScheduledTaskTrigger -Daily -At $policy.ScheduleTime
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 15) `
    -ExecutionTimeLimit (New-TimeSpan -Hours 4)

function ConvertTo-GravelPlainText([System.Security.SecureString]$Secure) {
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
}

$currentAccount = "$env:USERDOMAIN\$env:USERNAME"
if ($InteractiveOnly) {
    Register-ScheduledTask `
        -TaskName $TaskName `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -User $currentAccount `
        -RunLevel Highest `
        -Description 'GRAVEL Network Edition daily verified PostgreSQL backup. Avoids overlap and applies retention.' `
        -Force | Out-Null
    Write-Host "Registered daily backup task '$TaskName' at $($policy.ScheduleTime) for interactive logon only under '$currentAccount'."
    Write-Warning 'Interactive logon only: this task will NOT run when the account is logged off. Use the default registration for scheduled backups.'
} else {
    $securePassword = Read-Host "Enter the Windows password for $currentAccount. The task uses it to run when the account is logged off and to open DPAPI credentials" -AsSecureString
    $plainPassword = ConvertTo-GravelPlainText $securePassword
    $securePassword = $null
    if ([string]::IsNullOrEmpty($plainPassword)) {
        throw 'A Windows password is required to register a backup task that runs when the account is logged off. Use -InteractiveOnly only for a logged-on test.'
    }
    try {
        Register-ScheduledTask `
            -TaskName $TaskName `
            -Action $action `
            -Trigger $trigger `
            -Settings $settings `
            -User $currentAccount `
            -Password $plainPassword `
            -RunLevel Highest `
            -Description 'GRAVEL Network Edition daily verified PostgreSQL backup. Avoids overlap and applies retention.' `
            -Force | Out-Null
    } finally {
        $plainPassword = $null
    }
    Write-Host "Registered daily backup task '$TaskName' at $($policy.ScheduleTime) under account '$currentAccount' with password logon. It can run when the account is logged off."
    Write-Host 'Windows Task Scheduler stores the password. Update the task password if the Windows account password changes.'
}

Write-Host "Backup script: $backupScript"
Write-Host 'Run Test-GravelBackup.ps1 to check backup freshness, integrity, disk space, destinations, logon type, and the scheduled task.'
