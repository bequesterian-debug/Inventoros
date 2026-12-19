[CmdletBinding()]
param(
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$TaskName = 'GRAVEL-Network-Server'
)

$ErrorActionPreference = 'Stop'
$stopScript = Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1'
if (Test-Path -LiteralPath $stopScript) {
    & $stopScript -DataRoot $DataRoot
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "Unregistered Windows startup task '$TaskName'. Business data at $DataRoot was NOT removed."
} else {
    Write-Host "Scheduled task '$TaskName' was not registered."
}
