[CmdletBinding()]
param([string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'))

$ErrorActionPreference = 'Stop'
$pidFile = Join-Path $DataRoot 'server.pid'
if (-not (Test-Path -LiteralPath $pidFile)) {
    Write-Host 'GRAVEL is not running (no server PID file).'
    return
}

[int]$serverPid = 0
if (-not [int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$serverPid)) {
    Remove-Item -LiteralPath $pidFile -Force
    throw 'The GRAVEL server PID file is invalid; no process was stopped.'
}

$process = Get-CimInstance Win32_Process -Filter "ProcessId = $serverPid" -ErrorAction SilentlyContinue
if ($process -and $process.CommandLine -match 'artisan\s+serve' -and $process.CommandLine -match '127\.0\.0\.1') {
    & taskkill.exe /PID $serverPid /T /F | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Windows could not stop the GRAVEL server process tree.' }
    Write-Host 'GRAVEL local server stopped.'
} elseif ($process) {
    throw 'The saved PID does not identify the GRAVEL loopback server. It was not stopped.'
} else {
    Write-Host 'GRAVEL server process was already stopped.'
}
Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
