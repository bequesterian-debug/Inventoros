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
    [string]$CaddyPath
)

$ErrorActionPreference = 'Stop'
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

# Run as the current Windows account so DPAPI-encrypted postgres-password.xml remains decryptable.
$currentUser = "$env:USERDOMAIN\$env:USERNAME"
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

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -User $currentUser `
    -RunLevel Highest `
    -Description "GRAVEL Network Edition central server (Caddy HTTPS + php-cgi fronting loopback PostgreSQL service $PostgresServiceName)." `
    -Force | Out-Null

Write-Host "Registered Windows startup task '$TaskName' under account '$currentUser'."
Write-Host "PostgreSQL service dependency: $PostgresServiceName (GRAVEL startup waits for loopback readiness)."
Write-Host "It starts automatically at boot and retries up to 5 times (1-minute interval) on failure."
Write-Host "To start now:   Start-ScheduledTask -TaskName '$TaskName'"
Write-Host "To check state: Get-ScheduledTaskInfo -TaskName '$TaskName'"
