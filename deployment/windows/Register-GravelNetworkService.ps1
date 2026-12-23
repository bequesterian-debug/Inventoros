[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$TaskName = 'GRAVEL-Network-Server',
    [string]$PostgresServiceName = 'postgresql-x64-16',
    [ValidateRange(1, 65535)]
    [int]$TailscalePort = 8081,
    [ValidateRange(1, 65535)]
    [int]$FastCgiPort = 9000,
    [string]$CaddyPath,
    [switch]$InteractiveOnly
)

$ErrorActionPreference = 'Stop'
$commonScript = Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1'
if (-not (Test-Path -LiteralPath $commonScript -PathType Leaf)) {
    throw "Shared network deployment helper not found: $commonScript"
}
. $commonScript
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$startScript = Join-Path $AppRoot 'deployment\windows\Start-GravelNetwork.ps1'
if (-not (Test-Path -LiteralPath $startScript)) {
    throw "Start-GravelNetwork.ps1 not found at $startScript"
}

if ($PostgresServiceName -notmatch '^[A-Za-z0-9_.-]+$') {
    throw "Invalid PostgreSQL service name: $PostgresServiceName"
}
if (-not (Get-Service -Name $PostgresServiceName -ErrorAction SilentlyContinue)) {
    throw "PostgreSQL service '$PostgresServiceName' was not found. Install the approved PostgreSQL 16 x64 Windows service and configure it with Set-GravelPostgresSecurity.ps1 before registering GRAVEL."
}
$argList = "-NoProfile -ExecutionPolicy Bypass -File `"$startScript`" -AppRoot `"$AppRoot`" -DataRoot `"$DataRoot`" -PostgresServiceName `"$PostgresServiceName`" -TailscalePort $TailscalePort -FastCgiPort $FastCgiPort"
if ($CaddyPath) {
    $argList += " -CaddyPath `"$CaddyPath`""
}

# Establish the initialized service account and verify the registering account,
# DataRoot access, and every DPAPI PostgreSQL credential before registering or
# replacing the task. This check also applies to -InteractiveOnly.
$existingTaskAccount = Get-GravelScheduledTaskAccount -TaskName $TaskName
$serviceIdentity = Assert-GravelRegisteringServiceAccount -DataRoot $DataRoot -TaskAccount $existingTaskAccount
$currentUser = $serviceIdentity.Name

$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argList -WorkingDirectory $AppRoot
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -RestartCount 5 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -MultipleInstances IgnoreNew

function ConvertTo-GravelPlainText([System.Security.SecureString]$Secure) {
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
}

if ($InteractiveOnly) {
    Register-ScheduledTask `
        -TaskName $TaskName `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -User $currentUser `
        -RunLevel Highest `
        -Description "GRAVEL Network Edition central server (Caddy HTTPS + php-cgi fronting loopback PostgreSQL service $PostgresServiceName)." `
        -Force | Out-Null
    Write-Host "Registered Windows startup task '$TaskName' under account '$currentUser' for interactive logon only."
    Write-Warning 'Interactive logon only: this task will NOT run when the account is logged off. Register again without -InteractiveOnly for the real server.'
} else {
    Assert-GravelSeBatchLogonRight -ServiceAccount $serviceIdentity.Name -ServiceSid $serviceIdentity.Sid | Out-Null
    $securePassword = Read-Host "Enter the Windows password for $currentUser. The task uses it to run when the account is logged off and to open DPAPI credentials" -AsSecureString
    $plainPassword = ConvertTo-GravelPlainText $securePassword
    $securePassword = $null
    if ([string]::IsNullOrEmpty($plainPassword)) {
        throw 'A Windows password is required to register a server task that runs when the account is logged off. Use -InteractiveOnly only for a logged-on test.'
    }
    try {
        Register-ScheduledTask `
            -TaskName $TaskName `
            -Action $action `
            -Trigger $trigger `
            -Settings $settings `
            -User $currentUser `
            -Password $plainPassword `
            -RunLevel Highest `
            -Description "GRAVEL Network Edition central server (Caddy HTTPS + php-cgi fronting loopback PostgreSQL service $PostgresServiceName)." `
            -Force | Out-Null
    } finally {
        $plainPassword = $null
    }

    $registered = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop
    $logonType = [string]$registered.Principal.LogonType
    if ($logonType -ne 'Password') {
        throw "The server task '$TaskName' was registered with LogonType '$logonType' instead of 'Password'. It will not start at boot while the account is logged off. Re-run Register-GravelNetworkService.ps1 elevated and enter the Windows password for '$currentUser'."
    }

    Write-Host "Registered Windows startup task '$TaskName' under account '$currentUser' with password logon (LogonType Password verified)."
    Write-Host 'It starts automatically at boot, even when the account is logged off, and retries up to 5 times (1-minute interval) on failure.'
    Write-Host 'Windows Task Scheduler stores the password. Update the task password if the Windows account password changes.'
}
Write-Host "PostgreSQL service dependency: $PostgresServiceName (GRAVEL startup waits for loopback readiness)."
Write-Host "To start now:   Start-ScheduledTask -TaskName '$TaskName'"
Write-Host "To check state: Get-ScheduledTaskInfo -TaskName '$TaskName'"
