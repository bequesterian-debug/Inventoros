[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'),
    [int]$Port = 43127,
    [switch]$NoBrowser
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$envFile = Join-Path $DataRoot '.env'
$phpPath = Join-Path $AppRoot 'runtime\php\php.exe'

if (-not (Test-Path -LiteralPath $phpPath)) {
    $phpCommand = Get-Command php.exe -ErrorAction SilentlyContinue
    if ($phpCommand) { $phpPath = $phpCommand.Source }
}
if (-not (Test-Path -LiteralPath $phpPath)) { throw "GRAVEL PHP runtime was not found: $phpPath" }
$null = & $phpPath -r "exit(PHP_VERSION_ID >= 80401 && extension_loaded('pdo_sqlite') && class_exists('SQLite3') ? 0 : 1);"
if ($LASTEXITCODE -ne 0) {
    throw 'GRAVEL requires PHP 8.4.1+ with the PDO SQLite extension enabled in its bundled runtime.'
}

if (-not (Test-Path -LiteralPath (Join-Path $AppRoot 'artisan')) -or
    -not (Test-Path -LiteralPath (Join-Path $AppRoot 'vendor\autoload.php')) -or
    -not (Test-Path -LiteralPath (Join-Path $AppRoot 'public\build\manifest.json'))) {
    throw 'GRAVEL package is incomplete: artisan, vendor, or built frontend assets are missing.'
}

& (Join-Path $PSScriptRoot 'Initialize-Gravel.ps1') -DataRoot $DataRoot

# Laravel's public disk is stored with the rest of the user's data. A Windows
# directory junction exposes it at /storage without requiring administrator
# privileges or placing uploads inside the replaceable application folder.
$publicStorageLink = Join-Path $AppRoot 'public\storage'
$publicStorageTarget = Join-Path $DataRoot 'Storage\app\public'
New-Item -ItemType Directory -Force -Path $publicStorageTarget | Out-Null
if (Test-Path -LiteralPath $publicStorageLink) {
    $storageItem = Get-Item -LiteralPath $publicStorageLink -Force
    if (($storageItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
        throw "GRAVEL expected public\storage to be a managed junction, but found a real directory: $publicStorageLink"
    }
    $removeJunction = 'rmdir "{0}"' -f $publicStorageLink
    & $env:ComSpec /c $removeJunction
    if ($LASTEXITCODE -ne 0) { throw 'Could not safely refresh the GRAVEL public storage junction.' }
}
$createJunction = 'mklink /J "{0}" "{1}"' -f $publicStorageLink, $publicStorageTarget
& $env:ComSpec /c $createJunction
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
$env:FILESYSTEM_DISK = 'local'

$pidFile = Join-Path $DataRoot 'server.pid'
$logOut = Join-Path $DataRoot 'Logs\server.out.log'
$logErr = Join-Path $DataRoot 'Logs\server.err.log'
$url = "http://127.0.0.1:$Port"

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
    $installed = Select-String -Path $envFile -Pattern '^INVENTOROS_INSTALLED="true"
if (Test-Path -LiteralPath $pidFile) {
    [int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$existingPid) | Out-Null
}
if ($existingPid -gt 0 -and (Get-Process -Id $existingPid -ErrorAction SilentlyContinue)) {
    try {
        Invoke-WebRequest -Uri "$url/up" -UseBasicParsing -TimeoutSec 2 | Out-Null
        if (-not $NoBrowser) { Open-GravelEntry }
        return
    } catch {
        $staleProcess = Get-CimInstance Win32_Process -Filter "ProcessId = $existingPid" -ErrorAction SilentlyContinue
        if ($staleProcess -and $staleProcess.CommandLine -match 'artisan\s+serve' -and $staleProcess.CommandLine -match '127\.0\.0\.1') {
            Stop-Process -Id $existingPid -Force
        } elseif ($staleProcess) {
            throw 'The saved GRAVEL PID belongs to another process. It was not stopped.'
        }
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    }
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse('127.0.0.1'), $Port)
try { $listener.Start() } catch {
    throw "The local GRAVEL port $Port is already in use."
} finally { $listener.Stop() }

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
    Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    throw "GRAVEL did not become ready. Review $logErr and $logOut."
}

if (-not $NoBrowser) { Open-GravelEntry }
 -Quiet
    if ($installed) {
        Open-GravelWindow $url
        return
    }

    $tokenMatch = Select-String -Path $envFile -Pattern '^INVENTOROS_SETUP_TOKEN="(.*)"
if (Test-Path -LiteralPath $pidFile) {
    [int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$existingPid) | Out-Null
}
if ($existingPid -gt 0 -and (Get-Process -Id $existingPid -ErrorAction SilentlyContinue)) {
    try {
        Invoke-WebRequest -Uri "$url/up" -UseBasicParsing -TimeoutSec 2 | Out-Null
        if (-not $NoBrowser) { Open-GravelWindow $url }
        return
    } catch {
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    }
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse('127.0.0.1'), $Port)
try { $listener.Start() } catch {
    throw "The local GRAVEL port $Port is already in use."
} finally { $listener.Stop() }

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
    Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    throw "GRAVEL did not become ready. Review $logErr and $logOut."
}

$installed = Select-String -Path $envFile -Pattern '^INVENTOROS_INSTALLED="true"$' -Quiet
if ($installed) {
    if (-not $NoBrowser) { Open-GravelWindow $url }
} elseif (-not $NoBrowser) {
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
if ($existingPid -gt 0 -and (Get-Process -Id $existingPid -ErrorAction SilentlyContinue)) {
    try {
        Invoke-WebRequest -Uri "$url/up" -UseBasicParsing -TimeoutSec 2 | Out-Null
        if (-not $NoBrowser) { Open-GravelWindow $url }
        return
    } catch {
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    }
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Parse('127.0.0.1'), $Port)
try { $listener.Start() } catch {
    throw "The local GRAVEL port $Port is already in use."
} finally { $listener.Stop() }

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
    Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    throw "GRAVEL did not become ready. Review $logErr and $logOut."
}

$installed = Select-String -Path $envFile -Pattern '^INVENTOROS_INSTALLED="true"$' -Quiet
if ($installed) {
    if (-not $NoBrowser) { Open-GravelWindow $url }
} elseif (-not $NoBrowser) {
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
