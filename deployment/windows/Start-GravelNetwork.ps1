[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$CaddyPath,
    [ValidateRange(1, 65535)]
    [int]$FastCgiPort = 9000,
    [string]$PostgresServiceName = 'postgresql-x64-16',
    [ValidateRange(1, 65535)]
    [int]$TailscalePort = 8081,
    [string]$LanUrl,
    [switch]$OpenBrowser
)

$ErrorActionPreference = 'Stop'
$commonScript = Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1'
if (-not (Test-Path -LiteralPath $commonScript -PathType Leaf)) {
    throw "Shared network deployment helper not found: $commonScript"
}
. $commonScript
# Never start with a stale credential from the caller's session.
Clear-GravelDbPasswordEnvironment
$launchedProcesses = New-Object System.Collections.Generic.List[object]
$startupSucceeded = $false
$supervisorLaunched = $false
$startupFailure = $null
$cleanupFailures = New-Object System.Collections.Generic.List[string]
$fastCgiPidFile = ''
$fastCgiIdentityFile = ''
$stopMarkerFile = ''
try {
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
$fastCgiIdentityFile = Join-Path $DataRoot 'php-cgi.identity.json'
$stopMarkerFile = Join-Path $DataRoot 'php-cgi-supervisor.stop'
$caddyPidFile = Join-Path $DataRoot 'caddy.pid'
$caddyIdentityFile = Join-Path $DataRoot 'caddy.identity.json'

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
foreach ($vcDll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
    $bundled = Join-Path $AppRoot "runtime\php\$vcDll"
    $system = Join-Path $env:SystemRoot "System32\$vcDll"
    if (-not (Test-Path -LiteralPath $bundled -PathType Leaf) -and -not (Test-Path -LiteralPath $system -PathType Leaf)) {
        throw "GRAVEL network preflight failed: Visual C++ 2015-2022 x64 runtime DLL '$vcDll' is missing. Install the Microsoft Visual C++ 2015-2022 Redistributable (x64)."
    }
}
$envText = [System.IO.File]::ReadAllText($envFile)
foreach ($line in @($envText -split "`r?`n" | Where-Object { $_ -match '^\s*DB_PASSWORD\s*=' })) {
    $value = ($line -replace '^\s*DB_PASSWORD\s*=', '').Trim().Trim('"').Trim("'")
    if ($value -ne '') {
        throw 'The GRAVEL network .env file contains a plaintext DB_PASSWORD. Keep DB_PASSWORD empty; the runtime password must come from the DPAPI credential file.'
    }
}

function Resolve-GravelHttpsUrl([string]$Value, [string]$Label) {
    $trimmed = ([string]$Value).Trim().TrimEnd('/')
    $uri = $null
    if (-not [Uri]::TryCreate($trimmed, [UriKind]::Absolute, [ref]$uri)) {
        throw "$Label must be an absolute https:// URL."
    }
    if ($uri.Scheme -ne 'https') {
        throw "$Label must use https://. Plain HTTP is not allowed for the network edition."
    }
    if ($uri.UserInfo -or $uri.Query -or $uri.Fragment -or ($uri.AbsolutePath -ne '/' -and $uri.AbsolutePath -ne '')) {
        throw "$Label must contain only scheme, hostname, and optional port."
    }
    if ($uri.Host -notmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$') {
        throw "$Label has an invalid hostname: $($uri.Host)"
    }
    if ($uri.Port -lt 1 -or $uri.Port -gt 65535) {
        throw "$Label has an invalid port."
    }
    return $uri
}

$network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
if ($network.database_name -notmatch '^[A-Za-z0-9_.-]+$' -or $network.database_user -notmatch '^[A-Za-z0-9_.-]+$') {
    throw 'The central PostgreSQL connection settings contain unsupported characters.'
}
$databaseHost = Assert-GravelSupportedPostgresHost -Value ([string]$network.database_host) -Label 'PostgreSQL host'

# Validate the host and resolve the actual service account before any profile
# upgrade, DPAPI read, or CaddyData permission change.
$serviceIdentity = Resolve-GravelNetworkServiceAccount -DataRoot $DataRoot -Caller 'Start-GravelNetwork.ps1' -RequireCurrentAccount
$serviceAccount = $serviceIdentity.Name
if ([string]::IsNullOrWhiteSpace([string]$network.lan_url)) {
    Write-Host 'network.json is missing lan_url. Adding HTTPS URL settings and preserving all existing profile values.'
    $upgradeArgs = @{ DataRoot = $DataRoot }
    if (-not [string]::IsNullOrWhiteSpace($LanUrl)) { $upgradeArgs['LanUrl'] = $LanUrl }
    & (Join-Path $PSScriptRoot 'Update-GravelNetworkProfile.ps1') @upgradeArgs
    $network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    if ($network.database_name -notmatch '^[A-Za-z0-9_.-]+$' -or $network.database_user -notmatch '^[A-Za-z0-9_.-]+$') {
        throw 'The central PostgreSQL connection settings contain unsupported characters.'
    }
    $databaseHost = Assert-GravelSupportedPostgresHost -Value ([string]$network.database_host) -Label 'PostgreSQL host'
    $serviceIdentity = Resolve-GravelNetworkServiceAccount -DataRoot $DataRoot -Caller 'Start-GravelNetwork.ps1' -RequireCurrentAccount
    $serviceAccount = $serviceIdentity.Name
}
if ([string]::IsNullOrWhiteSpace([string]$network.lan_url)) {
    throw 'network.json is missing lan_url. Re-run Initialize-GravelNetwork.ps1 with an https:// LAN URL.'
}
$lanUri = Resolve-GravelHttpsUrl ([string]$network.lan_url) 'network.json lan_url'
if (-not [string]::IsNullOrWhiteSpace([string]$network.tailscale_url)) {
    Resolve-GravelHttpsUrl ([string]$network.tailscale_url) 'network.json tailscale_url' | Out-Null
}
$publicUri = if ([string]::IsNullOrWhiteSpace([string]$network.public_url)) {
    $lanUri
} else {
    Resolve-GravelHttpsUrl ([string]$network.public_url) 'network.json public_url'
}
$lanHostname = $lanUri.Host
$lanHttpsPort = $lanUri.Port

$secretFile = [string]$network.password_file
if (-not (Test-Path -LiteralPath $secretFile)) {
    throw "Encrypted PostgreSQL credential not found: $secretFile"
}
$securePassword = Import-Clixml -LiteralPath $secretFile
if ($securePassword -isnot [System.Security.SecureString] -or $securePassword.Length -lt 1) {
    throw "Encrypted PostgreSQL credential '$secretFile' is not a valid non-empty DPAPI SecureString. Re-run the GRAVEL setup under the service account."
}

$env:GRAVEL_DATA_PATH = $DataRoot
$env:GRAVEL_OFFLINE = 'false'
$env:GRAVEL_EDITION = 'network'
$env:APP_ENV = 'production'
$env:APP_DEBUG = 'false'
$env:DB_CONNECTION = 'pgsql'
$env:DB_HOST = $databaseHost
$env:DB_PORT = [string]$network.database_port
$env:DB_DATABASE = [string]$network.database_name
$env:DB_USERNAME = [string]$network.database_user
$env:APP_URL = $publicUri.GetLeftPart([UriPartial]::Authority)
# Network mode is HTTPS-only. Never weaken session or proxy settings.
$env:SESSION_SECURE_COOKIE = 'true'
$env:TRUSTED_PROXIES = '127.0.0.1'

$logsDir = Join-Path $DataRoot 'Logs'
$requiredDirs = @(
    $logsDir,
    (Join-Path $DataRoot 'CaddyData'),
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

$protectScript = Join-Path $PSScriptRoot 'Protect-GravelCaddyData.ps1'
& $protectScript -DataRoot $DataRoot -ServiceAccount $serviceAccount

function Test-GravelLoopbackOnlyListener([int]$Port) {
    $addresses = @(Get-GravelListenerAddresses $Port)
    if ($addresses.Count -eq 0) { return $false }
    foreach ($address in $addresses) {
        if ($address -ne '127.0.0.1') { return $false }
    }
    return $true
}

function Get-GravelProcessStateText([string]$Label, $LaunchedProcess) {
    if ($null -eq $LaunchedProcess) { return "$Label process was not started." }
    $alive = Get-Process -Id $LaunchedProcess.ProcessId -ErrorAction SilentlyContinue
    if ($alive) { return "$Label process PID $($LaunchedProcess.ProcessId) is running." }
    $exitText = ''
    try {
        if ($LaunchedProcess.Process -and $LaunchedProcess.Process.HasExited) {
            $exitText = " with exit code $($LaunchedProcess.Process.ExitCode)"
        }
    } catch { }
    return "$Label process PID $($LaunchedProcess.ProcessId) exited$exitText."
}

function Get-GravelLogTail([string]$Path, [int]$Lines = 6) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return "(missing file: $Path)" }
    try {
        $content = @(Get-Content -LiteralPath $Path -Tail $Lines -ErrorAction Stop)
        if ($content.Count -eq 0) { return "(empty file: $Path)" }
        return ($content -join [Environment]::NewLine)
    } catch {
        return "(could not read $Path : $($_.Exception.Message))"
    }
}

function Wait-GravelPostgresReady([string]$Name, [string]$HostAddress, [int]$Port) {
    $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $service) {
        throw "PostgreSQL service '$Name' was not found. Install the approved PostgreSQL 16 x64 Windows service, configure it with Set-GravelPostgresSecurity.ps1, and register it with Register-GravelNetworkService.ps1."
    }
    [void](Assert-GravelPostgresServiceNotLocalSystem -ServiceName $Name)
    if ($service.Status -eq 'Stopped') {
        Write-Host "PostgreSQL service '$Name' is stopped. Starting it..."
        try {
            Start-Service -Name $Name
        } catch {
            throw "PostgreSQL service '$Name' is stopped and could not be started: $($_.Exception.Message). Check the PostgreSQL service configuration and log, then start it manually."
        }
    }
    $deadline = (Get-Date).AddSeconds(60)
    do {
        $service.Refresh()
        if ($service.Status -eq 'Running') { break }
        if ($service.Status -eq 'Paused' -or $service.Status -eq 'Disabled' -or $service.Status -eq 'StopPending') {
            throw "PostgreSQL service '$Name' cannot become ready (status: $($service.Status)). Set startup type Automatic and start the service."
        }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    if ($service.Status -ne 'Running') {
        throw "PostgreSQL service '$Name' did not reach Running within 60 seconds (status: $($service.Status)). Check the PostgreSQL log and Windows Event Log, then retry."
    }
    $addresses = @(Get-GravelListenerAddresses $Port)
    if ($addresses.Count -eq 0) {
        throw "PostgreSQL service '$Name' is running but is not listening on loopback port $Port. It may still be starting or misconfigured; check listen_addresses, port, and the PostgreSQL log."
    }
    foreach ($address in $addresses) {
        if ($address -ne '127.0.0.1' -and $address -ne '::1') {
            throw "PostgreSQL service '$Name' is listening on non-loopback address '$address' (port $Port). Refusing to start GRAVEL. Fix listen_addresses and run Test-GravelPostgresSecurity.ps1."
        }
    }
    if ($HostAddress -in @('127.0.0.1', 'localhost') -and $addresses -notcontains '127.0.0.1') {
        throw "PostgreSQL service '$Name' is not listening on required loopback address 127.0.0.1:$Port."
    }
    Write-Host "PostgreSQL service '$Name' is running and listening only on loopback ($($addresses -join ', '):$Port)."
}

$databasePort = 0
if (-not [int]::TryParse([string]$network.database_port, [ref]$databasePort) -or $databasePort -lt 1 -or $databasePort -gt 65535) {
    throw 'network.json database_port must be a valid TCP port.'
}
# Check PostgreSQL service state and loopback-only listening before starting web processes.
Wait-GravelPostgresReady $PostgresServiceName $databaseHost $databasePort

# Verify central PostgreSQL connectivity before starting web processes
$tempCheckScript = Join-Path ([System.IO.Path]::GetTempPath()) ("gravel-pg-check-" + [guid]::NewGuid().ToString('N') + '.php')
$dbCheckExitCode = 1
try {
    [System.IO.File]::WriteAllText($tempCheckScript, @'
<?php
require $argv[1] . '/vendor/autoload.php';
$app = require $argv[1] . '/bootstrap/app.php';
$app->make(\Illuminate\Contracts\Console\Kernel::class)->bootstrap();
\Illuminate\Support\Facades\DB::connection('pgsql')->getPdo();
$schema = \Illuminate\Support\Facades\Schema::connection('pgsql');
foreach (['migrations', 'system_settings', 'organizations', 'users', 'roles'] as $table) {
    if (! $schema->hasTable($table)) {
        fwrite(STDERR, 'The GRAVEL network database is not migrated: missing table ' . $table . PHP_EOL);
        exit(2);
    }
}
'@, ([System.Text.UTF8Encoding]::new($false)))
    Set-GravelDbPasswordEnvironment -SecurePassword $securePassword
    & $phpCliPath $tempCheckScript $AppRoot
    $dbCheckExitCode = $LASTEXITCODE
} finally {
    Clear-GravelDbPasswordEnvironment
    Remove-Item -LiteralPath $tempCheckScript -Force -ErrorAction SilentlyContinue
}
if ($dbCheckExitCode -ne 0) {
    throw "GRAVEL could not connect to its migrated central PostgreSQL database on loopback (${databaseHost}:$($network.database_port)/$($network.database_name) as user $($network.database_user)). No web server process was started. Check network.json, the encrypted password file, and pg_hba.conf; run Invoke-GravelNetworkMigration.ps1 under the service account if the database is empty; then run Test-GravelPostgresSecurity.ps1."
}

# Render runtime Caddyfile inside DataRoot (never modifies AppRoot)
$templatePath = Join-Path $PSScriptRoot 'Caddyfile.network.template'
if (-not (Test-Path -LiteralPath $templatePath)) {
    throw "Missing Caddyfile template: $templatePath"
}
$caddyfile = [System.IO.File]::ReadAllText($templatePath)
$caddyfile = $caddyfile.Replace('__APP_ROOT__', $AppRoot.Replace('\', '/'))
$caddyfile = $caddyfile.Replace('__DATA_ROOT__', $DataRoot.Replace('\', '/'))
$caddyfile = $caddyfile.Replace('__LAN_HOSTNAME__', $lanHostname)
$caddyfile = $caddyfile.Replace('__LAN_HTTPS_PORT__', [string]$lanHttpsPort)
$caddyfile = $caddyfile.Replace('__TAILSCALE_PORT__', [string]$TailscalePort)
$caddyfile = $caddyfile.Replace('__FASTCGI_PORT__', [string]$FastCgiPort)
$caddyfilePath = Join-Path $DataRoot 'Caddyfile'
[System.IO.File]::WriteAllText($caddyfilePath, $caddyfile, ([System.Text.UTF8Encoding]::new($false)))

# Validate Caddyfile before launching
& $CaddyPath validate --config $caddyfilePath --adapter caddyfile
if ($LASTEXITCODE -ne 0) {
    throw "Generated Caddyfile failed validation: $caddyfilePath"
}

# Start the PHP FastCGI supervisor crash guardian. The guardian keeps the
# supervisor process alive across unexpected supervisor exits. The supervisor
# owns php-cgi.exe, sets its environment and DPAPI credential, validates process
# identity and the loopback listener, and restarts php-cgi with bounded backoff
# when it exits or becomes unhealthy. Start-GravelNetwork.ps1 does not launch a
# second php-cgi.
$supervisorScript = Join-Path $PSScriptRoot 'Watch-GravelPhpCgi.ps1'
if (-not (Test-Path -LiteralPath $supervisorScript -PathType Leaf)) {
    throw "Missing PHP FastCGI supervisor script: $supervisorScript"
}

# All preflight and configuration validation has passed. Stop any stale stack
# only now, immediately before launching the new supervisor, so an earlier
# validation failure cannot stop an already-running healthy supervisor.
& (Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1') -DataRoot $DataRoot -AppRoot $AppRoot -FastCgiPort $FastCgiPort -CaddyPath $CaddyPath
$supervisorPidFile = Join-Path $DataRoot 'php-cgi-supervisor.pid'
$supervisorStopMarker = Join-Path $DataRoot 'php-cgi-supervisor.stop'
$supervisorLog = Join-Path $logsDir 'php-cgi-supervisor.log'
$supervisorOut = Join-Path $logsDir 'php-cgi-supervisor.out.log'
$supervisorErr = Join-Path $logsDir 'php-cgi-supervisor.err.log'
$fcgiOut = Join-Path $logsDir 'php-cgi.out.log'
$fcgiErr = Join-Path $logsDir 'php-cgi.err.log'
Remove-Item -LiteralPath $supervisorStopMarker -Force -ErrorAction SilentlyContinue
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$supervisorProc = Start-Process -FilePath $windowsPowerShell `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$supervisorScript`"", '-AppRoot', "`"$AppRoot`"", '-DataRoot', "`"$DataRoot`"", '-FastCgiPort', $FastCgiPort, '-Guardian') `
    -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput $supervisorOut -RedirectStandardError $supervisorErr
$supervisorLaunched = $true
try { [void]$supervisorProc.Handle } catch { }
$supervisorStartedAtUtc = [datetime]::MinValue
try { $supervisorStartedAtUtc = $supervisorProc.StartTime.ToUniversalTime() } catch { }
$launchedProcesses.Add([pscustomobject]@{
    Label = 'PHP FastCGI supervisor'
    ProcessId = $supervisorProc.Id
    ExpectedName = 'powershell'
    StartedAtUtc = $supervisorStartedAtUtc
    PidFile = $supervisorPidFile
    IdentityFile = ''
    Process = $supervisorProc
})
$fcgiProc = $null
$fcgiWaitDeadline = [DateTime]::UtcNow.AddSeconds(30)
while ([DateTime]::UtcNow -lt $fcgiWaitDeadline) {
    if ($null -eq (Get-Process -Id $supervisorProc.Id -ErrorAction SilentlyContinue)) { break }
    if (Test-Path -LiteralPath $fastCgiPidFile -PathType Leaf) {
        try {
            [int]$candidatePid = 0
            if ([int]::TryParse((Get-Content -LiteralPath $fastCgiPidFile -Raw).Trim(), [ref]$candidatePid) -and $candidatePid -gt 0) {
                $candidate = Get-Process -Id $candidatePid -ErrorAction SilentlyContinue
                if ($candidate -and $candidate.ProcessName -ieq 'php-cgi') { $fcgiProc = $candidate; break }
            }
        } catch { }
    }
    Start-Sleep -Milliseconds 250
}
$securePassword = $null
if ($null -eq $fcgiProc) {
    throw "PHP FastCGI supervisor (PID $($supervisorProc.Id)) did not start php-cgi.exe. See $supervisorLog and $supervisorErr."
}

# Start Caddy fronting php-cgi.exe (LAN HTTPS + Tailscale loopback HTTP)
$caddyOut = Join-Path $logsDir 'caddy.out.log'
$caddyErr = Join-Path $logsDir 'caddy.err.log'
$caddyProc = Start-Process -FilePath $CaddyPath `
    -ArgumentList @('run', '--config', $caddyfilePath, '--adapter', 'caddyfile') `
    -WorkingDirectory $AppRoot -PassThru -WindowStyle Hidden `
    -RedirectStandardOutput $caddyOut -RedirectStandardError $caddyErr
$caddyStartedAtUtc = [datetime]::MinValue
try { $caddyStartedAtUtc = $caddyProc.StartTime.ToUniversalTime() } catch { }
$launchedProcesses.Add([pscustomobject]@{
    Label = 'Caddy'
    ProcessId = $caddyProc.Id
    ExpectedName = 'caddy'
    StartedAtUtc = $caddyStartedAtUtc
    PidFile = $caddyPidFile
    IdentityFile = $caddyIdentityFile
    Process = $caddyProc
})
Set-Content -LiteralPath $caddyPidFile -Value $caddyProc.Id -NoNewline
Write-GravelProcessIdentityFile -Path $caddyIdentityFile -ProcessId $caddyProc.Id -ExpectedPath $CaddyPath -OwnerSid $serviceIdentity.Sid

# Validate the LAN certificate chain and hostname against Caddy's local root CA.
$caCertPath = Join-Path $DataRoot 'CaddyData\pki\authorities\local\root.crt'
$tempHealthScript = Join-Path ([System.IO.Path]::GetTempPath()) ("gravel-https-health-" + [guid]::NewGuid().ToString('N') + '.php')
try {
    [System.IO.File]::WriteAllText($tempHealthScript, @'
<?php
$port = (int) $argv[1];
$caFile = $argv[2];
$hostname = $argv[3];
$hostHeader = $port === 443 ? $hostname : $hostname . ':' . $port;
$context = stream_context_create([
    'ssl' => [
        'cafile' => $caFile,
        'verify_peer' => true,
        'verify_peer_name' => true,
        'peer_name' => $hostname,
        'allow_self_signed' => false,
        'SNI_enabled' => true,
    ],
    'http' => [
        'method' => 'GET',
        'header' => "Host: $hostHeader\r\nConnection: close\r\n",
        'timeout' => 5,
        'ignore_errors' => true,
    ],
]);
$streamError = '';
set_error_handler(static function (int $severity, string $message) use (&$streamError): bool {
    if ((error_reporting() & $severity) === 0) {
        return false;
    }
    $streamError = $message;
    return true;
}, E_WARNING);
$body = file_get_contents("https://127.0.0.1:$port/up", false, $context);
restore_error_handler();
$headers = $http_response_header ?? [];
$status = $headers[0] ?? '';
if ($body === false || ! preg_match('/\\s200(?:\\s|$)/', $status)) {
    fwrite(STDERR, 'PHP stream error: ' . ($streamError !== '' ? $streamError : '(none)') . PHP_EOL);
    fwrite(STDERR, 'HTTP status: ' . ($status !== '' ? $status : '(no HTTP response)') . PHP_EOL);
    fwrite(STDERR, 'Response headers:' . PHP_EOL);
    fwrite(STDERR, $headers !== [] ? implode(PHP_EOL, $headers) . PHP_EOL : '(none received)' . PHP_EOL);
    exit(1);
}
exit(0);
'@, ([System.Text.UTF8Encoding]::new($false)))

    $ready = $false
    $loopbackOk = $false
    $aclFailure = $null
    $caCertFailure = $null
    $httpsHealthLog = Join-Path $logsDir 'https-health.log'
    $lastHttpsHealthDiagnostic = $null
    $listenerTimeoutSeconds = 90
    $listenerDeadline = [DateTime]::UtcNow.AddSeconds($listenerTimeoutSeconds)
    $healthDeadline = $null
    $lastListenerStatus = @()
    $processExitReason = $null
    $healthAttempt = 0
    while ($true) {
        $now = [DateTime]::UtcNow
        $activeDeadline = if ($null -ne $healthDeadline) { $healthDeadline } else { $listenerDeadline }
        if ($now -ge $activeDeadline) { break }
        Start-Sleep -Milliseconds 500
        if (-not (Test-Path -LiteralPath $caCertPath)) {
            if (-not $caCertFailure) {
                $caCertFailure = Get-GravelMissingCaCertificateFailure $caCertPath
                Write-Host $caCertFailure
            }
        } else {
            $caCertFailure = $null
        }
        if ($null -eq (Get-Process -Id $supervisorProc.Id -ErrorAction SilentlyContinue)) {
            $processExitReason = "PHP FastCGI supervisor (PID $($supervisorProc.Id)) exited before its listener became ready."
            break
        }
        # The supervisor can replace php-cgi.exe during startup. Track the
        # current supervised PID from the PID file before checking ownership.
        if (Test-Path -LiteralPath $fastCgiPidFile -PathType Leaf) {
            try {
                [int]$currentFcgiPid = 0
                if ([int]::TryParse((Get-Content -LiteralPath $fastCgiPidFile -Raw).Trim(), [ref]$currentFcgiPid) -and $currentFcgiPid -gt 0) {
                    $currentFcgiProcess = Get-Process -Id $currentFcgiPid -ErrorAction SilentlyContinue
                    if ($currentFcgiProcess -and $currentFcgiProcess.ProcessName -ieq 'php-cgi') { $fcgiProc = $currentFcgiProcess }
                }
            } catch { }
        }
        $fcgiAlive = $null -ne $fcgiProc -and $null -ne (Get-Process -Id $fcgiProc.Id -ErrorAction SilentlyContinue)
        $caddyAlive = $null -ne (Get-Process -Id $caddyProc.Id -ErrorAction SilentlyContinue)
        if (-not $caddyAlive) {
            $processExitReason = "Caddy process (PID $($caddyProc.Id)) exited before its listener became ready."
            break
        }
        if (-not $fcgiAlive) {
            if ($null -ne (Get-Process -Id $supervisorProc.Id -ErrorAction SilentlyContinue)) { continue }
            $processExitReason = "PHP FastCGI process (PID $($fcgiProc.Id)) exited before its listener became ready."
            break
        }
        if ($caCertFailure) { continue }
        try {
            & $protectScript -DataRoot $DataRoot -ServiceAccount $serviceAccount -VerifyOnly
        } catch {
            $aclFailure = $_.Exception.Message
            break
        }
        $fcgiListener = Get-GravelListenerReadiness -Port $FastCgiPort -ExpectedProcessId $fcgiProc.Id
        $caddyListener = Get-GravelListenerReadiness -Port $TailscalePort -ExpectedProcessId $caddyProc.Id
        $lastListenerStatus = @($fcgiListener, $caddyListener)
        if ($fcgiListener.Reason -in @('NonLoopback', 'WrongOwner') -or $caddyListener.Reason -in @('NonLoopback', 'WrongOwner')) {
            $loopbackOk = $false
            break
        }
        if (-not $fcgiListener.Ready -or -not $caddyListener.Ready) {
            $loopbackOk = $false
            continue
        }
        $loopbackOk = $true
        if ($null -eq $healthDeadline) { $healthDeadline = [DateTime]::UtcNow.AddSeconds(30) }

        $healthAttempt++
        $healthOutput = @(& $phpCliPath $tempHealthScript $lanHttpsPort $caCertPath $lanHostname 2>&1)
        $healthExitCode = $LASTEXITCODE
        if ($healthExitCode -ne 0) {
            $healthDiagnostic = ($healthOutput | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
            if ([string]::IsNullOrWhiteSpace($healthDiagnostic)) {
                $healthDiagnostic = "PHP HTTPS health check exited with code $healthExitCode and returned no diagnostic output."
            }
            $lastHttpsHealthDiagnostic = "$(Get-Date -Format o) HTTPS health check attempt $healthAttempt failed for https://${lanHostname}:$lanHttpsPort/up`r`n$healthDiagnostic"
            Write-Host $lastHttpsHealthDiagnostic
            [System.IO.File]::AppendAllText($httpsHealthLog, $lastHttpsHealthDiagnostic + [Environment]::NewLine, ([System.Text.UTF8Encoding]::new($false)))
            continue
        }

        try {
            Invoke-WebRequest -Uri "http://127.0.0.1:$TailscalePort/up" -UseBasicParsing -TimeoutSec 5 | Out-Null
            $ready = $true
            break
        } catch {}
    }
} finally {
    Remove-Item -LiteralPath $tempHealthScript -Force -ErrorAction SilentlyContinue
    Clear-GravelDbPasswordEnvironment
}

if (-not $ready) {
    $observedFcgi = @(Get-GravelTcpListenerEntries -Port $FastCgiPort)
    $observedTailscale = @(Get-GravelTcpListenerEntries -Port $TailscalePort)
    $fcgiProcessState = Get-GravelProcessStateText 'PHP FastCGI supervisor' $launchedProcesses[0]
    $caddyProcessState = Get-GravelProcessStateText 'Caddy' $launchedProcesses[1]
    $listenerStateText = @(
        (Format-GravelListenerState -Port $FastCgiPort -ExpectedProcessId $fcgiProc.Id -Listeners $observedFcgi),
        (Format-GravelListenerState -Port $TailscalePort -ExpectedProcessId $caddyProc.Id -Listeners $observedTailscale),
        $fcgiProcessState,
        $caddyProcessState
    ) -join ' '
    if (-not (Test-Path -LiteralPath $caCertPath) -and -not $caCertFailure) {
        $caCertFailure = Get-GravelMissingCaCertificateFailure $caCertPath
    }
    $readinessMessages = @($lastListenerStatus | ForEach-Object { [string]$_.Message } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique) -join ' '
    if ($processExitReason) { $readinessMessages = ("$processExitReason $readinessMessages").Trim() }
    if ($caCertFailure) { $readinessMessages = ("$caCertFailure $readinessMessages").Trim() }
    $caCertStateText = if ($caCertFailure) {
        $caCertFailure
    } elseif (Test-Path -LiteralPath $caCertPath) {
        "Caddy root CA certificate present: $caCertPath"
    } else {
        Get-GravelMissingCaCertificateFailure $caCertPath
    }
    $startupFailureLog = Join-Path $logsDir 'startup-failure.log'
    $failureReport = @(
        "Time: $(Get-Date -Format o)",
        "Startup listener timeout: $listenerTimeoutSeconds seconds",
        "Caddy root CA certificate: $caCertStateText",
        "Caddy process exit state: $caddyProcessState",
        "Process exit reason: $(if ($processExitReason) { $processExitReason } else { '(none)' })",
        "Listener state: $listenerStateText",
        "Readiness details: $readinessMessages",
        "HTTPS health log: $httpsHealthLog",
        "Last HTTPS health diagnostic: $lastHttpsHealthDiagnostic",
        "Caddy stderr tail:`r`n$(Get-GravelLogTail $caddyErr)",
        "Caddy stdout tail:`r`n$(Get-GravelLogTail $caddyOut)",
        "PHP stderr tail:`r`n$(Get-GravelLogTail $fcgiErr)",
        "PHP stdout tail:`r`n$(Get-GravelLogTail $fcgiOut)",
        "PHP supervisor log tail:`r`n$(Get-GravelLogTail $supervisorLog)",
        "PHP supervisor stderr tail:`r`n$(Get-GravelLogTail $supervisorErr)",
        "Caddy access log tail:`r`n$(Get-GravelLogTail (Join-Path $logsDir 'caddy-access.log'))"
    ) -join [Environment]::NewLine
    try {
        [void](Write-GravelStartupFailureLog -Path $startupFailureLog -Report $failureReport)
    } catch { }
    throw (Get-GravelStartupFailureError -AclFailure $aclFailure -CaCertificateFailure $caCertFailure -LoopbackOk ([bool]$loopbackOk) -ListenerStateText $listenerStateText -ReadinessMessages $readinessMessages -HttpsHealthLog $httpsHealthLog -LastHttpsHealthDiagnostic $lastHttpsHealthDiagnostic -LanHostname $lanHostname -LanHttpsPort $lanHttpsPort -StartupFailureLog $startupFailureLog -ProcessStateText $caddyProcessState)
}

if ($OpenBrowser) { Start-Process ($publicUri.GetLeftPart([UriPartial]::Authority)) }
Write-Host "GRAVEL network server (Caddy + php-cgi) is healthy."
Write-Host "LAN HTTPS URL:    https://${lanHostname}:$lanHttpsPort (internal CA)"
Write-Host "Browser URL:      $($publicUri.GetLeftPart([UriPartial]::Authority))"
Write-Host "Tailscale proxy:  http://127.0.0.1:$TailscalePort (loopback only; run 'tailscale serve --bg http://127.0.0.1:$TailscalePort')"
Write-Host "FastCGI loopback: 127.0.0.1:$FastCgiPort (internal only)"
Write-Host "PostgreSQL:       ${databaseHost}:$($network.database_port) (loopback only)"
$startupSucceeded = $true
} catch {
    $startupFailure = $_
} finally {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    if (-not $startupSucceeded) {
        if ($supervisorLaunched) {
            if ($stopMarkerFile) {
                try {
                    [System.IO.File]::WriteAllText($stopMarkerFile, 'stop', $utf8)
                } catch {
                    $cleanupFailures.Add("Could not write PHP FastCGI supervisor stop marker '$stopMarkerFile': $($_.Exception.Message)")
                }
            }
            try {
                [void](Stop-GravelPhpCgiSupervisor -DataRoot $DataRoot -KeepStopMarker)
            } catch {
                $cleanupFailures.Add("Failed to stop PHP FastCGI supervisor stack: $($_.Exception.Message)")
            }
            if ($fastCgiPidFile -and $fastCgiIdentityFile) {
                try {
                    [void](Stop-GravelProcessFromIdentityFiles -PidFile $fastCgiPidFile -IdentityFile $fastCgiIdentityFile -ExpectedName 'php-cgi' -ExpectedPath $phpCgiPath -Label 'PHP FastCGI' -TimeoutSeconds 10)
                } catch {
                    $cleanupFailures.Add("Failed to stop PHP FastCGI php-cgi: $($_.Exception.Message)")
                }
            } else {
                $cleanupFailures.Add('Could not stop PHP FastCGI php-cgi because its tracking paths were not resolved.')
            }
        }
        foreach ($launched in $launchedProcesses) {
            try {
                [void](Stop-GravelLaunchedProcess -ProcessId $launched.ProcessId -ExpectedName $launched.ExpectedName -StartedAtUtc $launched.StartedAtUtc -PidFile $launched.PidFile -IdentityFile $launched.IdentityFile)
                if ($null -ne (Get-Process -Id $launched.ProcessId -ErrorAction SilentlyContinue)) {
                    $cleanupFailures.Add("Could not confirm termination of $($launched.Label) PID $($launched.ProcessId).")
                }
            } catch {
                $cleanupFailures.Add("Failed to stop $($launched.Label) PID $($launched.ProcessId): $($_.Exception.Message)")
            }
        }
        # Tracking files can be absent after a failed write or a supervisor crash.
        # Scan for remaining GRAVEL web processes before reporting cleanup success.
        $trackedCleanupIds = @(Get-GravelTrackedWebStackProcessIds -DataRoot $DataRoot)
        $ownedCleanup = Get-GravelOwnedWebStackProcesses -DataRoot $DataRoot -AppRoot $AppRoot -CaddyPath $CaddyPath
        if (-not $ownedCleanup.Available) {
            $cleanupFailures.Add("Could not enumerate processes to confirm web-stack termination: $($ownedCleanup.Error)")
        } else {
            foreach ($uncertain in @($ownedCleanup.Uncertain)) {
                if ($trackedCleanupIds -contains $uncertain.ProcessId) { continue }
                $cleanupFailures.Add("Could not verify whether $($uncertain.Kind) PID $($uncertain.ProcessId) belongs to GRAVEL ($($uncertain.Reason)).")
            }
            foreach ($ownedProcess in @($ownedCleanup.Processes)) {
                if ($trackedCleanupIds -contains $ownedProcess.ProcessId) { continue }
                $confirmed = Stop-GravelOwnedWebStackProcess -ProcessId $ownedProcess.ProcessId -Kind $ownedProcess.Kind -DataRoot $DataRoot -AppRoot $AppRoot -CaddyPath $CaddyPath
                if (-not $confirmed) {
                    $cleanupFailures.Add("Could not confirm termination of untracked $($ownedProcess.Kind) PID $($ownedProcess.ProcessId).")
                }
            }
        }
        if ($cleanupFailures.Count -gt 0) {
            if ($stopMarkerFile) {
                try {
                    [System.IO.File]::WriteAllText($stopMarkerFile, 'stop', $utf8)
                } catch {
                    $cleanupFailures.Add("Could not preserve PHP FastCGI supervisor stop marker '$stopMarkerFile': $($_.Exception.Message)")
                }
            }
        } elseif ($supervisorLaunched -and $stopMarkerFile) {
            Remove-Item -LiteralPath $stopMarkerFile -Force -ErrorAction SilentlyContinue
        }
    }
    Clear-GravelDbPasswordEnvironment
    $securePassword = $null
}
if ($null -ne $startupFailure -or $cleanupFailures.Count -gt 0) {
    if ($cleanupFailures.Count -eq 0 -and $null -ne $startupFailure) { throw $startupFailure }
    $originalMessage = if ($startupFailure -is [System.Management.Automation.ErrorRecord]) { $startupFailure.Exception.Message } elseif ($startupFailure -is [System.Exception]) { $startupFailure.Message } elseif ($null -ne $startupFailure) { [string]$startupFailure } else { 'Unknown startup failure.' }
    throw "GRAVEL network startup failed: $originalMessage Cleanup also failed: $($cleanupFailures -join ' ')"
}
