[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'),
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ApplicationPath = Join-Path $InstallRoot 'ClientApplication'
$PhpPath = Join-Path $ApplicationPath 'runtime\php\php.exe'
$PhpIniPath = Join-Path $ApplicationPath 'runtime\php\php.ini'
$Url = 'http://127.0.0.1:8765'
$InstallUrl = "$Url/install"
$PidPath = Join-Path $ApplicationPath 'storage\app\gravel-server.pid'
$LogPath = Join-Path $ApplicationPath 'storage\logs'

if (-not (Test-Path -LiteralPath (Join-Path $ApplicationPath 'artisan') -PathType Leaf)) {
    throw 'GRAVEL is not installed. Run Install-GRAVEL.ps1 from the installation package first.'
}
if (-not (Test-Path -LiteralPath $PhpPath -PathType Leaf)) {
    throw "The bundled PHP runtime is missing: $PhpPath"
}
if (-not (Test-Path -LiteralPath $PhpIniPath -PathType Leaf)) {
    throw "The bundled PHP configuration is missing: $PhpIniPath"
}
if (-not (Test-Path -LiteralPath (Join-Path $ApplicationPath '.env') -PathType Leaf)) {
    throw 'GRAVEL configuration is missing. Run Install-GRAVEL.ps1 first.'
}

$knownProcess = $null
if (Test-Path -LiteralPath $PidPath -PathType Leaf) {
    $savedId = 0
    if ([int]::TryParse((Get-Content -LiteralPath $PidPath -Raw).Trim(), [ref]$savedId)) {
        $candidate = Get-CimInstance Win32_Process -Filter "ProcessId = $savedId" -ErrorAction SilentlyContinue
        if ($null -ne $candidate) {
            $actualExecutable = [System.IO.Path]::GetFullPath([string]$candidate.ExecutablePath)
            $expectedExecutable = [System.IO.Path]::GetFullPath($PhpPath)
            if ($actualExecutable -eq $expectedExecutable -and [string]$candidate.CommandLine -match 'artisan\s+serve') {
                $knownProcess = $candidate
            }
        }
    }
    if ($null -eq $knownProcess) {
        Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
    }
}

try {
    $health = Invoke-WebRequest -Uri "$Url/up" -UseBasicParsing -TimeoutSec 2
    if ($health.StatusCode -eq 200) {
        if ($null -eq $knownProcess) {
            throw 'Port 8765 is responding, but its process could not be verified as this GRAVEL installation. No browser was opened.'
        }
        if (-not $NoBrowser) { Start-Process $InstallUrl }
        Write-Host "GRAVEL is already running at $Url"
        exit 0
    }
}
catch {
    if ($_.Exception.Message -like 'Port 8765 is responding*') { throw }
    # No healthy GRAVEL server is listening; verify that the port is free.
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 8765)
try {
    $listener.Start()
}
catch {
    throw 'Port 8765 is already in use by another application. Close it before starting GRAVEL.'
}
finally {
    $listener.Stop()
}

New-Item -ItemType Directory -Force -Path $LogPath, (Split-Path -Parent $PidPath) | Out-Null
$stdout = Join-Path $LogPath 'local-server.out.log'
$stderr = Join-Path $LogPath 'local-server.err.log'

$startArgs = @{
    FilePath = $PhpPath
    ArgumentList = @('-c', $PhpIniPath, 'artisan', 'serve', '--host=127.0.0.1', '--port=8765', '--no-reload')
    WorkingDirectory = $ApplicationPath
    WindowStyle = 'Hidden'
    RedirectStandardOutput = $stdout
    RedirectStandardError = $stderr
    PassThru = $true
}
$process = Start-Process @startArgs
Set-Content -LiteralPath $PidPath -Value $process.Id -Encoding ASCII

$ready = $false
for ($attempt = 0; $attempt -lt 30; $attempt++) {
    Start-Sleep -Seconds 1
    try {
        $health = Invoke-WebRequest -Uri "$Url/up" -UseBasicParsing -TimeoutSec 2
        if ($health.StatusCode -eq 200) {
            $ready = $true
            break
        }
    }
    catch {
        if ($process.HasExited) { break }
    }
}

if (-not $ready) {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
    Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
    throw "GRAVEL did not become ready. Review $stderr and $stdout."
}

if (-not $NoBrowser) {
    Start-Process $Url
}
Write-Host "GRAVEL is running locally at $Url"
Write-Host 'The server is bound to 127.0.0.1 and is not exposed to the local network.'
