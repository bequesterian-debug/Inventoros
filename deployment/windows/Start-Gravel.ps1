[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'),
    [int]$Port = 0,
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
if ($Port -lt 0 -or $Port -gt 65535) { throw 'The GRAVEL local port must be between 1 and 65535.' }
$portWasRequested = $Port -gt 0
$portFile = Join-Path $DataRoot 'server.port'
if (-not $portWasRequested) {
    $Port = 43127
    if (Test-Path -LiteralPath $portFile) {
        [int]$savedPort = 0
        if ([int]::TryParse((Get-Content -LiteralPath $portFile -Raw).Trim(), [ref]$savedPort) -and $savedPort -ge 1 -and $savedPort -le 65535) {
            $Port = $savedPort
        }
    }
}
$AppRootPrefix = $AppRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $AppRoot.TrimEnd('\') -or $DataRoot.StartsWith($AppRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL data must be stored outside the replaceable application directory.'
}
$envFile = Join-Path $DataRoot '.env'
$phpPath = Join-Path $AppRoot 'runtime\php\php.exe'

if (-not (Test-Path -LiteralPath $phpPath)) {
    $phpCommand = Get-Command php.exe -ErrorAction SilentlyContinue
    if ($phpCommand) { $phpPath = $phpCommand.Source }
}
if (-not (Test-Path -LiteralPath $phpPath)) { throw "GRAVEL PHP runtime was not found: $phpPath" }
& $phpPath -r "exit(PHP_VERSION_ID >= 80401 && extension_loaded('pdo_sqlite') && class_exists('SQLite3') ? 0 : 1);"
if ($LASTEXITCODE -ne 0) {
    throw 'GRAVEL requires PHP 8.4.1+ with PDO SQLite and SQLite3 enabled.'
}

foreach ($required in @('artisan', 'vendor\autoload.php', 'public\build\manifest.json')) {
    if (-not (Test-Path -LiteralPath (Join-Path $AppRoot $required))) {
        throw "GRAVEL package is incomplete: missing $required"
    }
}

& (Join-Path $PSScriptRoot 'Initialize-Gravel.ps1') -DataRoot $DataRoot

# Keep uploaded files in the user data directory, outside replaceable app files.
$publicStorageLink = Join-Path $AppRoot 'public\storage'
$publicStorageTarget = Join-Path $DataRoot 'Storage\app\public'
New-Item -ItemType Directory -Force -Path $publicStorageTarget | Out-Null
if (Test-Path -LiteralPath $publicStorageLink) {
    $storageItem = Get-Item -LiteralPath $publicStorageLink -Force
    if (($storageItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
        throw "Refusing to replace a real public\storage directory: $publicStorageLink"
    }
    & $env:ComSpec /c ('rmdir "{0}"' -f $publicStorageLink)
    if ($LASTEXITCODE -ne 0) { throw 'Could not remove the existing public storage junction.' }
}
& $env:ComSpec /c ('mklink /J "{0}" "{1}"' -f $publicStorageLink, $publicStorageTarget)
if ($LASTEXITCODE -ne 0) { throw 'Could not create the GRAVEL public storage junction.' }

$env:GRAVEL_DATA_PATH = $DataRoot
$env:GRAVEL_OFFLINE = 'true'
$env:APP_ENV = 'production'
$env:APP_DEBUG = 'false'
$env:APP_NAME = 'GRAVEL'
$env:APP_TIMEZONE = 'Africa/Nairobi'
$env:DEFAULT_CURRENCY = 'KES'
$env:DB_CONNECTION = 'sqlite'
$env:DB_DATABASE = Join-Path (Join-Path $DataRoot 'Data') 'gravel.sqlite'
$env:SESSION_DRIVER = 'file'
$env:CACHE_STORE = 'file'
$env:QUEUE_CONNECTION = 'sync'
$env:MAIL_MAILER = 'log'
$env:SENTRY_LARAVEL_DSN = ''
$env:SENTRY_DSN = ''
$env:FILESYSTEM_DISK = 'local'

$pidFile = Join-Path $DataRoot 'server.pid'
$logOut = Join-Path $DataRoot 'Logs\server.out.log'
$logErr = Join-Path $DataRoot 'Logs\server.err.log'
$url = "http://127.0.0.1:$Port"
$env:APP_URL = $url
function Open-GravelWindow([string]$Address) {
    $edgePath = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Microsoft\Edge\Application\msedge.exe'
    if (-not (Test-Path -LiteralPath $edgePath)) {
        $edgePath = Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'
    }
    if (Test-Path -LiteralPath $edgePath) {
        Start-Process -FilePath $edgePath -ArgumentList @("--app=$Address")
    } else {
        Start-Process $Address
    }
}

function Open-GravelEntry {
    $installed = Select-String -Path $envFile -Pattern '^INVENTOROS_INSTALLED="true"$' -Quiet
    if ($installed) {
        Open-GravelWindow $url
        return
    }

    $tokenMatch = Select-String -Path $envFile -Pattern '^INVENTOROS_SETUP_TOKEN="(.*)"$'
    $token = if ($tokenMatch) { $tokenMatch.Matches[0].Groups[1].Value } else { '(check the GRAVEL data .env file)' }
    try {
        Add-Type -AssemblyName PresentationFramework
        $message = 'GRAVEL is ready for first-time setup.' + [Environment]::NewLine + [Environment]::NewLine +
            "Open $url/install" + [Environment]::NewLine + [Environment]::NewLine +
            'Installer access code:' + [Environment]::NewLine + $token + [Environment]::NewLine + [Environment]::NewLine +
            'Keep this code private.'
        [System.Windows.MessageBox]::Show($message, 'GRAVEL setup', 'OK', 'Information') | Out-Null
    } catch {
        Write-Host "GRAVEL installer code: $token"
    }
    Open-GravelWindow "$url/install"
}

$existingPid = 0
if (Test-Path -LiteralPath $pidFile) {
    [int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$existingPid) | Out-Null
}
if ($existingPid -gt 0) {
    $existingProcess = Get-CimInstance Win32_Process -Filter "ProcessId = $existingPid" -ErrorAction SilentlyContinue
    if ($existingProcess) {
        if ($existingProcess.CommandLine -notmatch 'artisan\s+serve' -or $existingProcess.CommandLine -notmatch '127\.0\.0\.1') {
            throw 'The saved GRAVEL PID belongs to another process. It was not stopped.'
        }
        try {
            Invoke-WebRequest -Uri "$url/up" -UseBasicParsing -TimeoutSec 2 | Out-Null
            if (-not $NoBrowser) { Open-GravelEntry }
            return
        } catch {
            & taskkill.exe /PID $existingPid /T /F | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'The stale GRAVEL server process could not be stopped safely.' }
        }
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
}

function Test-GravelPortAvailable([int]$Candidate) {
    $probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse('127.0.0.1'), $Candidate)
    $started = $false
    try {
        $probe.Start()
        $started = $true
        return $true
    } catch {
        return $false
    } finally {
        if ($started) { $probe.Stop() }
    }
}

if (-not (Test-GravelPortAvailable $Port)) {
    if ($portWasRequested) {
        throw "The requested GRAVEL local port $Port is already in use."
    }

    $foundPort = $false
    for ($candidate = 43127; $candidate -le 43150; $candidate++) {
        if (Test-GravelPortAvailable $candidate) {
            $Port = $candidate
            $foundPort = $true
            break
        }
    }
    if (-not $foundPort) {
        throw 'No free GRAVEL loopback port was found in the range 43127-43150.'
    }
}

Set-Content -LiteralPath $portFile -Value $Port -NoNewline
$url = "http://127.0.0.1:$Port"
$env:APP_URL = $url

$server = Start-Process -FilePath $phpPath -ArgumentList @('artisan', 'serve', '--host=127.0.0.1', "--port=$Port") -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden -RedirectStandardOutput $logOut -RedirectStandardError $logErr
Set-Content -LiteralPath $pidFile -Value $server.Id -NoNewline

$ready = $false
for ($attempt = 0; $attempt -lt 40; $attempt++) {
    Start-Sleep -Milliseconds 500
    if (-not (Get-Process -Id $server.Id -ErrorAction SilentlyContinue)) { break }
    try {
        Invoke-WebRequest -Uri "$url/up" -UseBasicParsing -TimeoutSec 2 | Out-Null
        $ready = $true
        break
    } catch {}
}
if (-not $ready) {
    & taskkill.exe /PID $server.Id /T /F | Out-Null
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    throw "GRAVEL did not become ready. Review $logErr and $logOut."
}

if (-not $NoBrowser) { Open-GravelEntry }
