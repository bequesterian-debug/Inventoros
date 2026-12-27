[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$TaskName = 'GRAVEL-Network-Server'
)

$ErrorActionPreference = 'Stop'
$stopScript = Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1'
if (Test-Path -LiteralPath $stopScript) {
    & $stopScript -DataRoot $DataRoot -AppRoot $AppRoot
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Unregistered Windows startup task '$TaskName'. Business data at $DataRoot was NOT removed."
} else {
    Write-Host "Scheduled task '$TaskName' was not registered."
}
