[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [ValidateRange(1, 65535)]
    [int]$Port = 43127,
    [switch]$OpenBrowser
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$AppRootPrefix = $AppRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $AppRoot.TrimEnd('\') -or $DataRoot.StartsWith($AppRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data must be outside the replaceable application directory.'
}

$phpPath = Join-Path $AppRoot 'runtime\php\php.exe'
$envFile = Join-Path $DataRoot '.env'
$networkConfigPath = Join-Path $DataRoot 'network.json'
$pidFile = Join-Path $DataRoot 'server.pid'
foreach ($required in @($phpPath, $envFile, $networkConfigPath, (Join-Path $AppRoot 'artisan'), (Join-Path $AppRoot 'vendor\autoload.php'), (Join-Path $AppRoot 'public\build\manifest.json'))) {
    if (-not (Test-Path -LiteralPath $required)) { throw "GRAVEL network installation is incomplete: missing $required" }
}

$phpCheck = "exit(PHP_VERSION_ID >= 80401 && extension_loaded('pdo_pgsql') ? 0 : 1);"
& $phpPath -r $phpCheck
if ($LASTEXITCODE -ne 0) { throw 'GRAVEL network mode requires PHP 8.4.1+ with PDO PostgreSQL enabled.' }

$network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
if ($network.database_host -notmatch '^[A-Za-z0-9_.:-]+$' -or $network.database_name -notmatch '^[A-Za-z0-9_.-]+$' -or $network.database_user -notmatch '^[A-Za-z0-9_.-]+$') {
    throw 'The central PostgreSQL connection settings contain unsupported characters.'
}

$secretFile = [string]$network.password_file
if (-not (Test-Path -LiteralPath $secretFile)) { throw "Encrypted PostgreSQL credential not found: $secretFile" }
$securePassword = Import-Clixml -LiteralPath $secretFile
$passwordPointer = [IntPtr]::Zero
try {
    $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
    $env:DB_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)
} finally {
    if ($passwordPointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer) }
}

$env:GRAVEL_DATA_PATH = $DataRoot
$env:GRAVEL_OFFLINE = 'false'
$env:APP_ENV = 'production'
$env:APP_DEBUG = 'false'
$env:DB_CONNECTION = 'pgsql'
$env:DB_HOST = [string]$network.database_host
$env:DB_PORT = [string]$network.database_port
$env:DB_DATABASE = [string]$network.database_name
$env:DB_USERNAME = [string]$network.database_user
$env:APP_URL = [string]$network.public_url

$connectionCheck = '$app = require "bootstrap/app.php"; $app->make(\Illuminate\Contracts\Console\Kernel::class)->bootstrap(); \Illuminate\Support\Facades\DB::connection()->getPdo();'
Push-Location $AppRoot
try {
    & $phpPath -r $connectionCheck
    if ($LASTEXITCODE -ne 0) { throw 'GRAVEL could not connect to its central PostgreSQL database. No server process was started.' }
} finally {
    Pop-Location
}

if (Test-Path -LiteralPath $pidFile) {
    [int]$existingPid = 0
    if ([int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$existingPid)) {
        $existing = Get-CimInstance Win32_Process -Filter "ProcessId = $existingPid" -ErrorAction SilentlyContinue
        if ($existing -and $existing.CommandLine -match 'artisan\s+serve' -and $existing.CommandLine -match '127\.0\.0\.1') {
            try {
                Invoke-WebRequest -Uri "http://127.0.0.1:$Port/up" -UseBasicParsing -TimeoutSec 2 | Out-Null
                if ($OpenBrowser) { Start-Process ([string]$network.public_url) }
                return
            } catch {
                & taskkill.exe /PID $existingPid /T /F | Out-Null
                if ($LASTEXITCODE -ne 0) { throw 'The stale GRAVEL network server could not be stopped safely.' }
            }
        } elseif ($existing) {
            throw 'The saved GRAVEL network PID belongs to another process. It was not stopped.'
        }
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
}

$probe = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
try { $probe.Start() } catch { throw "The GRAVEL network upstream port $Port is already in use." } finally { $probe.Stop() }

$logOut = Join-Path $DataRoot 'Logs\network-server.out.log'
$logErr = Join-Path $DataRoot 'Logs\network-server.err.log'
$server = Start-Process -FilePath $phpPath `
    -ArgumentList @('artisan', 'serve', '--host=127.0.0.1', "--port=$Port") `
    -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput $logOut -RedirectStandardError $logErr
Set-Content -LiteralPath $pidFile -Value $server.Id -NoNewline

$ready = $false
for ($attempt = 0; $attempt -lt 40; $attempt++) {
    Start-Sleep -Milliseconds 500
    if (-not (Get-Process -Id $server.Id -ErrorAction SilentlyContinue)) { break }
    try {
        Invoke-WebRequest -Uri "http://127.0.0.1:$Port/up" -UseBasicParsing -TimeoutSec 2 | Out-Null
        $ready = $true
        break
    } catch {}
}
if (-not $ready) {
    & taskkill.exe /PID $server.Id /T /F | Out-Null
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    throw "GRAVEL network server did not become healthy. Review $logErr and $logOut."
}

Remove-Item Env:\DB_PASSWORD -ErrorAction SilentlyContinue
if ($OpenBrowser) { Start-Process ([string]$network.public_url) }
Write-Host "GRAVEL network server is healthy on loopback port $Port."
Write-Host "Browser URL: $($network.public_url)"
