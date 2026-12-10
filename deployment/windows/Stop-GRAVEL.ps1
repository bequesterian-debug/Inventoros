[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ApplicationPath = Join-Path $InstallRoot 'ClientApplication'
$PhpPath = [System.IO.Path]::GetFullPath((Join-Path $ApplicationPath 'runtime\php\php.exe'))
$PidPath = Join-Path $ApplicationPath 'storage\app\gravel-server.pid'

if (-not (Test-Path -LiteralPath $PidPath -PathType Leaf)) {
    Write-Host 'GRAVEL is not running (no process marker found).'
    exit 0
}

$serverProcessId = 0
if (-not [int]::TryParse((Get-Content -LiteralPath $PidPath -Raw).Trim(), [ref]$serverProcessId)) {
    Remove-Item -LiteralPath $PidPath -Force
    throw 'The GRAVEL process marker is invalid; it was removed without stopping any process.'
}

$process = Get-CimInstance Win32_Process -Filter "ProcessId = $serverProcessId" -ErrorAction SilentlyContinue
if ($null -eq $process) {
    Remove-Item -LiteralPath $PidPath -Force
    Write-Host 'The previous GRAVEL server has already stopped.'
    exit 0
}

$actualExecutable = [System.IO.Path]::GetFullPath([string]$process.ExecutablePath)
$commandLine = [string]$process.CommandLine
if ($actualExecutable -ne $PhpPath -or $commandLine -notmatch 'artisan\s+serve') {
    throw 'The saved process ID no longer belongs to the GRAVEL server. No process was stopped.'
}

& taskkill.exe /PID $serverProcessId /T /F | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw 'Windows could not stop the GRAVEL server process tree.'
}

Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
Write-Host 'GRAVEL has stopped.'
