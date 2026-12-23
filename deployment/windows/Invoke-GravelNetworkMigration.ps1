[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$TaskName = 'GRAVEL-Network-Server',
    [switch]$ValidateOnly
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$AppRootPrefix = $AppRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $AppRoot.TrimEnd('\') -or $DataRoot.StartsWith($AppRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data must be stored outside the replaceable application directory.'
}

$networkConfigPath = Join-Path $DataRoot 'network.json'
$envFile = Join-Path $DataRoot '.env'
$phpCliPath = Join-Path $AppRoot 'runtime\php\php.exe'
$artisanPath = Join-Path $AppRoot 'artisan'
foreach ($required in @($networkConfigPath, $envFile, $phpCliPath, $artisanPath, (Join-Path $AppRoot 'vendor\autoload.php'))) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "GRAVEL network migration cannot start: missing $required"
    }
}

$network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
$databaseHost = [string]$network.database_host
$databasePort = if ($network.database_port) { [int]$network.database_port } else { 5432 }
$databaseName = [string]$network.database_name
$appRole = [string]$network.database_user
$maintRole = if ($network.maintenance_database_user) { [string]$network.maintenance_database_user } else { 'gravel_maint' }
$maintSecretPath = if ($network.maintenance_password_file) { [string]$network.maintenance_password_file } else { Join-Path $DataRoot 'Secrets\postgres-maintenance-password.xml' }
if ($databaseHost -notmatch '^(127\.0\.0\.1|::1|localhost)$') {
    throw "PostgreSQL host must remain loopback-only (127.0.0.1 / ::1 / localhost). Got: $databaseHost"
}
foreach ($pair in @(
    @{ Value = $databaseName; Label = 'database_name' },
    @{ Value = $appRole; Label = 'database_user' },
    @{ Value = $maintRole; Label = 'maintenance_database_user' }
)) {
    if ($pair.Value -notmatch '^[A-Za-z0-9_.-]+$') {
        throw "network.json $($pair.Label) contains unsupported characters: $($pair.Value)"
    }
}
if ($databasePort -lt 1 -or $databasePort -gt 65535) {
    throw 'network.json database_port must be a valid TCP port.'
}
if (-not (Test-Path -LiteralPath $maintSecretPath -PathType Leaf)) {
    throw "Encrypted maintenance PostgreSQL credential not found: $maintSecretPath. Run Initialize-GravelPostgresRoles.ps1 under the GRAVEL service account first."
}

# The application profile must never hold a plaintext database password.
$envLines = @(Get-Content -LiteralPath $envFile)
$dbPasswordLines = @($envLines | Where-Object { $_ -match '^\s*DB_PASSWORD\s*=' })
if ($dbPasswordLines.Count -eq 0) {
    throw 'The GRAVEL network .env file has no DB_PASSWORD entry. Run Initialize-GravelNetwork.ps1 again.'
}
foreach ($line in $dbPasswordLines) {
    $value = ($line -replace '^\s*DB_PASSWORD\s*=', '').Trim().Trim('"').Trim("'")
    if ($value -ne '') {
        throw 'The GRAVEL network .env file contains a plaintext DB_PASSWORD. Remove it and keep DB_PASSWORD empty; the password must stay in the DPAPI credential file.'
    }
}
$dbUsernameLines = @($envLines | Where-Object { $_ -match '^\s*DB_USERNAME\s*=' })
foreach ($line in $dbUsernameLines) {
    $value = ($line -replace '^\s*DB_USERNAME\s*=', '').Trim().Trim('"').Trim("'")
    if ($value -ne '' -and $value -ne $appRole) {
        throw "The GRAVEL network .env DB_USERNAME '$value' does not match network.json database_user '$appRole'."
    }
}

# DPAPI files are bound to the Windows account that created them. If the server
# task exists, require this script to run under that same account.
if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task -and $task.Principal -and -not [string]::IsNullOrWhiteSpace([string]$task.Principal.UserId)) {
        try {
            $taskSid = ([System.Security.Principal.NTAccount]::new([string]$task.Principal.UserId)).Translate([System.Security.Principal.SecurityIdentifier]).Value
            $currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $taskAccount = ([System.Security.Principal.SecurityIdentifier]::new($taskSid)).Translate([System.Security.Principal.NTAccount]).Value
        } catch {
            throw "Could not resolve the GRAVEL service account from scheduled task '$TaskName'. Run this script under the account that runs the GRAVEL-Network-Server task."
        }
        if ($currentSid -ne $taskSid) {
            throw "Run Invoke-GravelNetworkMigration.ps1 under the GRAVEL service account '$taskAccount'. DPAPI encrypted credentials are tied to that Windows account. Current account: $env:USERDOMAIN\$env:USERNAME"
        }
    }
}

if ($ValidateOnly) {
    Write-Host "GRAVEL network migration inputs are valid for database '$databaseName'."
    Write-Host "Migration role: $maintRole (DPAPI credential: $maintSecretPath)"
    Write-Host "Runtime role:   $appRole (kept in .env with empty DB_PASSWORD)"
    Write-Host 'No connection was made and no migration was run (-ValidateOnly).'
    return
}

$securePassword = Import-Clixml -LiteralPath $maintSecretPath
if ($securePassword -isnot [System.Security.SecureString]) {
    throw "The maintenance credential file is not a DPAPI SecureString: $maintSecretPath"
}
$passwordPointer = [IntPtr]::Zero
$plainPassword = $null
$previousEnv = @{}
$namesToRestore = @('DB_CONNECTION', 'DB_HOST', 'DB_PORT', 'DB_DATABASE', 'DB_USERNAME', 'DB_PASSWORD', 'GRAVEL_DATA_PATH', 'GRAVEL_OFFLINE', 'GRAVEL_EDITION', 'APP_ENV', 'APP_DEBUG')
foreach ($name in $namesToRestore) {
    $previousEnv[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

$probePath = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-network-schema-' + [guid]::NewGuid().ToString('N') + '.php')
try {
    $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
    $plainPassword = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)

    $env:DB_CONNECTION = 'pgsql'
    $env:DB_HOST = $databaseHost
    $env:DB_PORT = [string]$databasePort
    $env:DB_DATABASE = $databaseName
    $env:DB_USERNAME = $maintRole
    $env:DB_PASSWORD = $plainPassword
    $env:GRAVEL_DATA_PATH = $DataRoot
    $env:GRAVEL_OFFLINE = 'false'
    $env:GRAVEL_EDITION = 'network'
    $env:APP_ENV = 'production'
    $env:APP_DEBUG = 'false'

    Write-Host "Running GRAVEL network database migrations as $maintRole on ${databaseHost}:${databasePort}/${databaseName}..."
    $migrationOutput = @()
    try {
        $migrationOutput = @(& $phpCliPath $artisanPath migrate --force --database=pgsql 2>&1 | ForEach-Object { [string]$_ })
        $migrationExit = $LASTEXITCODE
    } catch {
        $migrationExit = 1
        $migrationOutput = @($_.Exception.Message)
    }
    if ($migrationExit -ne 0) {
        $diagnostic = ($migrationOutput -join "`n")
        if ($plainPassword) { $diagnostic = $diagnostic.Replace($plainPassword, '********') }
        if ($diagnostic.Length -gt 2000) { $diagnostic = $diagnostic.Substring(0, 2000) + '...' }
        throw "GRAVEL network database migration failed. No credential was written to .env. Fix the error and run this script again. Details: $diagnostic"
    }

    [System.IO.File]::WriteAllText($probePath, @'
<?php
$appRoot = $argv[1];
require $appRoot . '/vendor/autoload.php';
$app = require $appRoot . '/bootstrap/app.php';
$app->make(\Illuminate\Contracts\Console\Kernel::class)->bootstrap();
$schema = \Illuminate\Support\Facades\Schema::connection('pgsql');
$required = ['migrations', 'system_settings', 'organizations', 'users', 'roles'];
$missing = [];
foreach ($required as $table) {
    if (! $schema->hasTable($table)) {
        $missing[] = $table;
    }
}
if ($missing !== []) {
    fwrite(STDERR, 'Missing tables: ' . implode(', ', $missing) . PHP_EOL);
    exit(1);
}
'@, ([System.Text.UTF8Encoding]::new($false)))
    $probeOutput = @(& $phpCliPath $probePath $AppRoot 2>&1 | ForEach-Object { [string]$_ })
    if ($LASTEXITCODE -ne 0) {
        $diagnostic = ($probeOutput -join "`n")
        if ($plainPassword) { $diagnostic = $diagnostic.Replace($plainPassword, '********') }
        throw "GRAVEL network migration finished but the core tables are missing. Details: $diagnostic"
    }
} finally {
    Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue
    foreach ($name in $namesToRestore) {
        $previous = $previousEnv[$name]
        if ($null -eq $previous) {
            Remove-Item "Env:\$name" -ErrorAction SilentlyContinue
        } else {
            Set-Item -Path "Env:\$name" -Value $previous
        }
    }
    if ($passwordPointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer) }
    $plainPassword = $null
    $securePassword = $null
}

Write-Host "GRAVEL network database migrations are complete in '$databaseName'."
Write-Host "Migrations ran as $maintRole through the DPAPI credential. .env DB_PASSWORD stays empty."
Write-Host 'Next: register and start the server task, then open the HTTPS URL and finish initial setup.'
Write-Host 'The browser installer no longer asks for database credentials; it creates the first admin and GRAVEL roles.'
