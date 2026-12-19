[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$CaddyPath,
    [ValidateRange(1, 65535)]
    [int]$FastCgiPort = 9000,
    [ValidateRange(1, 65535)]
    [int]$HttpPort = 8080,
    [string]$ListenAddress,
    [switch]$OpenBrowser
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$AppRootPrefix = $AppRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $AppRoot.TrimEnd('\') -or $DataRoot.StartsWith($AppRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data must be stored outside the replaceable application directory.'
}

$phpCgiPath = Join-Path $AppRoot 'runtime\php\php-cgi.exe'
$phpCliPath = Join-Path $AppRoot 'runtime\php\php.exe'
$envFile = Join-Path $DataRoot '.env'
$networkConfigPath = Join-Path $DataRoot 'network.json'
$fastCgiPidFile = Join-Path $DataRoot 'php-cgi.pid'
$caddyPidFile = Join-Path $DataRoot 'caddy.pid'

if (-not $CaddyPath) {
    $bundledCaddy = Join-Path $AppRoot 'runtime\caddy\caddy.exe'
    if (Test-Path -LiteralPath $bundledCaddy) {
        $CaddyPath = $bundledCaddy
    } else {
        $caddyCmd = Get-Command caddy.exe -ErrorAction SilentlyContinue
        if ($caddyCmd) { $CaddyPath = $caddyCmd.Source }
    }
}

foreach ($required in @($phpCgiPath, $phpCliPath, $envFile, $networkConfigPath, (Join-Path $AppRoot 'artisan'), (Join-Path $AppRoot 'vendor\autoload.php'), (Join-Path $AppRoot 'public\build\manifest.json'))) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "GRAVEL network installation is incomplete: missing $required"
    }
}
if (-not $CaddyPath -or -not (Test-Path -LiteralPath $CaddyPath)) {
    throw 'Caddy web server (caddy.exe) was not found. Place caddy.exe under runtime\caddy\caddy.exe, install it in PATH, or pass -CaddyPath. (php artisan serve is intentionally not used for the production network edition.)'
}

& $phpCliPath -r "exit(PHP_VERSION_ID >= 80401 && extension_loaded('pdo_pgsql') ? 0 : 1);"
if ($LASTEXITCODE -ne 0) {
    throw 'GRAVEL network mode requires PHP 8.4.1+ with PDO PostgreSQL enabled.'
}

$network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
if ($network.database_host -notmatch '^(127\.0\.0\.1|::1|localhost)$') {
    throw "PostgreSQL host must remain loopback-only (127.0.0.1 / ::1 / localhost) on the central shop computer. Got: $($network.database_host)"
}
if ($network.database_name -notmatch '^[A-Za-z0-9_.-]+$' -or $network.database_user -notmatch '^[A-Za-z0-9_.-]+$') {
    throw 'The central PostgreSQL connection settings contain unsupported characters.'
}

$secretFile = [string]$network.password_file
if (-not (Test-Path -LiteralPath $secretFile)) {
    throw "Encrypted PostgreSQL credential not found: $secretFile"
}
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
$env:GRAVEL_EDITION = 'network'
$env:APP_ENV = 'production'
$env:APP_DEBUG = 'false'
$env:DB_CONNECTION = 'pgsql'
$env:DB_HOST = [string]$network.database_host
$env:DB_PORT = [string]$network.database_port
$env:DB_DATABASE = [string]$network.database_name
$env:DB_USERNAME = [string]$network.database_user
$env:APP_URL = [string]$network.public_url

$logsDir = Join-Path $DataRoot 'Logs'
$requiredDirs = @(
    $logsDir,
    (Join-Path $DataRoot 'Storage\app\public'),
    (Join-Path $DataRoot 'Storage\framework\cache\data'),
    (Join-Path $DataRoot 'Storage\framework\sessions'),
    (Join-Path $DataRoot 'Storage\framework\views'),
    (Join-Path $DataRoot 'Storage\logs'),
    (Join-Path $DataRoot 'Storage\receipts')
)
foreach ($dir in $requiredDirs) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
}

# Verify central PostgreSQL connectivity before starting web processes
$tempCheckScript = Join-Path ([System.IO.Path]::GetTempPath()) ("gravel-pg-check-" + [guid]::NewGuid().ToString('N') + '.php')
try {
    [System.IO.File]::WriteAllText($tempCheckScript, @'
<?php
require $argv[1] . '/vendor/autoload.php';
$app = require $argv[1] . '/bootstrap/app.php';
$app->make(\Illuminate\Contracts\Console\Kernel::class)->bootstrap();
\Illuminate\Support\Facades\DB::connection('pgsql')->getPdo();
'@, ([System.Text.UTF8Encoding]::new($false)))
    & $phpCliPath $tempCheckScript $AppRoot
    if ($LASTEXITCODE -ne 0) {
        throw 'GRAVEL could not connect to its central PostgreSQL database on loopback. No web server process was started.'
    }
} finally {
    Remove-Item -LiteralPath $tempCheckScript -Force -ErrorAction SilentlyContinue
}

# Clean up any stale processes started by this script
& (Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1') -DataRoot $DataRoot

# Render runtime Caddyfile inside DataRoot (never modifies AppRoot)
$templatePath = Join-Path $PSScriptRoot 'Caddyfile.network.template'
if (-not (Test-Path -LiteralPath $templatePath)) {
    throw "Missing Caddyfile template: $templatePath"
}
$bindAddr = if ($ListenAddress) {
    if ($ListenAddress -match '^https?://') { $ListenAddress } else { "http://$ListenAddress" }
} else {
    "http://:$HttpPort"
}
$caddyfile = [System.IO.File]::ReadAllText($templatePath)
$caddyfile = $caddyfile.Replace('__APP_ROOT__', $AppRoot.Replace('\', '/'))
$caddyfile = $caddyfile.Replace('__DATA_ROOT__', $DataRoot.Replace('\', '/'))
$caddyfile = $caddyfile.Replace('__LISTEN_ADDR__', $bindAddr)
$caddyfile = $caddyfile.Replace('__FASTCGI_PORT__', [string]$FastCgiPort)
$caddyfilePath = Join-Path $DataRoot 'Caddyfile'
[System.IO.File]::WriteAllText($caddyfilePath, $caddyfile, ([System.Text.UTF8Encoding]::new($false)))

# Validate Caddyfile before launching
& $CaddyPath validate --config $caddyfilePath --adapter caddyfile
if ($LASTEXITCODE -ne 0) {
    throw "Generated Caddyfile failed validation: $caddyfilePath"
}

# Start bundled php-cgi.exe strictly on loopback (127.0.0.1:$FastCgiPort)
$env:PHP_FCGI_MAX_REQUESTS = '500'
$fcgiOut = Join-Path $logsDir 'php-cgi.out.log'
$fcgiErr = Join-Path $logsDir 'php-cgi.err.log'
$fcgiProc = Start-Process -FilePath $phpCgiPath `
    -ArgumentList @('-b', "127.0.0.1:$FastCgiPort") `
    -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput $fcgiOut -RedirectStandardError $fcgiErr
Set-Content -LiteralPath $fastCgiPidFile -Value $fcgiProc.Id -NoNewline

# Start Caddy fronting php-cgi.exe
$caddyOut = Join-Path $logsDir 'caddy.out.log'
$caddyErr = Join-Path $logsDir 'caddy.err.log'
$caddyProc = Start-Process -FilePath $CaddyPath `
    -ArgumentList @('run', '--config', $caddyfilePath, '--adapter', 'caddyfile') `
    -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput $caddyOut -RedirectStandardError $caddyErr
Set-Content -LiteralPath $caddyPidFile -Value $caddyProc.Id -NoNewline

# Health check via Caddy -> php-cgi -> Laravel /up
$healthUrl = "http://127.0.0.1:$HttpPort/up"
$ready = $false
for ($attempt = 0; $attempt -lt 15; $attempt++) {
    Start-Sleep -Milliseconds 750
    if (-not (Get-Process -Id $fcgiProc.Id -ErrorAction SilentlyContinue)) { break }
    if (-not (Get-Process -Id $caddyProc.Id -ErrorAction SilentlyContinue)) { break }
    try {
        Invoke-WebRequest -Uri $healthUrl -UseBasicParsing -TimeoutSec 10 | Out-Null
        $ready = $true
        break
    } catch {}
}

Remove-Item Env:\DB_PASSWORD -ErrorAction SilentlyContinue

if (-not $ready) {
    & (Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1') -DataRoot $DataRoot
    throw "GRAVEL network server (Caddy + php-cgi) did not become healthy. Review $caddyErr and $fcgiErr."
}

if ($OpenBrowser) { Start-Process ([string]$network.public_url) }
Write-Host "GRAVEL network server (Caddy + php-cgi) is healthy."
Write-Host "Local health URL: $healthUrl"
Write-Host "Browser URL:      $($network.public_url)"
Write-Host "FastCGI loopback: 127.0.0.1:$FastCgiPort (internal only)"
Write-Host "PostgreSQL:       $($network.database_host):$($network.database_port) (loopback only)"
