[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BackupDirectory,
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$PostgresServiceName = 'postgresql-x64-16',
    [string]$PsqlPath,
    [string]$PgRestorePath,
    [string]$LanUrl,
    [string]$TailscaleUrl,
    [string]$PublicUrl,
    [switch]$PreflightOnly,
    [switch]$Force
)

<#
Replacement shop computer recovery.

A DPAPI encrypted credential file from another Windows computer or Windows
account cannot be decrypted. This script therefore:
1. Validates the backup set and the backed-up .env APP_KEY.
2. Requires a new DataRoot and does not reuse the backed-up postgres-password.xml.
3. Preserves .env (including APP_KEY) and creates fresh DPAPI credentials under
   the current GRAVEL service account.
4. Creates least-privilege PostgreSQL roles and an empty database, restores the
   database dump and Storage, and verifies least-privilege grants and app access.
5. Never starts Caddy/php-cgi or registers scheduled tasks. The operator enables
   services only after validation passes.

No plaintext password is written to files, logs, or command lines.
#>

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelBackupCommon.ps1')

function Resolve-GravelReplacementUrl {
    param([string]$Value, [string]$Label, [switch]$Optional)
    if ([string]::IsNullOrWhiteSpace($Value)) {
        if ($Optional) { return '' }
        throw "$Label is required."
    }
    $trimmed = $Value.Trim().TrimEnd('/')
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
    return $uri.GetLeftPart([UriPartial]::Authority)
}

function Assert-GravelReplacementIdentifier {
    param([string]$Value, [string]$Label)
    if ($Value -notmatch '^[a-z_][a-z0-9_]*$') {
        throw "Unsupported $Label in backup network.json: $Value"
    }
}

function ConvertTo-GravelReplacementPlainText {
    param([System.Security.SecureString]$Secure)
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
}

$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$appPrefix = $AppRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $AppRoot.TrimEnd('\') -or $DataRoot.StartsWith($appPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data must be stored outside the replaceable application directory.'
}

if ($BackupDirectory -match '(^|[\\/])\.\.([\\/]|$)') {
    throw 'BackupDirectory must not contain path traversal (..). Replacement recovery cancelled.'
}
$BackupDirectory = ConvertTo-GravelTrimmedPath $BackupDirectory
if (-not (Test-Path -LiteralPath $BackupDirectory -PathType Container)) {
    throw "Backup directory not found or not accessible: $BackupDirectory"
}

$PgRestorePath = Find-GravelPgTool -ToolName 'pg_restore.exe' -ExplicitPath $PgRestorePath
$PsqlPath = Find-GravelPgTool -ToolName 'psql.exe' -ExplicitPath $PsqlPath -SiblingOf $PgRestorePath

$backupCheck = Assert-GravelBackupSet -BackupDirectory $BackupDirectory -PgRestorePath $PgRestorePath -RequirePgRestore
$manifest = $backupCheck.Manifest
$backupVersion = [string]$manifest['Version']

$versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
if (-not (Test-Path -LiteralPath $versionFile)) { $versionFile = Join-Path $AppRoot 'VERSION' }
$currentVersion = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
if ($currentVersion -ne $backupVersion) {
    throw "Backup version $backupVersion does not match installed GRAVEL version $currentVersion. Replacement recovery cancelled."
}

foreach ($profilePath in @(
    (Join-Path $DataRoot '.env'),
    (Join-Path $DataRoot 'network.json'),
    (Join-Path $DataRoot 'Secrets\postgres-password.xml')
)) {
    if (Test-Path -LiteralPath $profilePath) {
        throw "DataRoot already contains a GRAVEL profile ($profilePath). Replacement recovery only writes to a new DataRoot. Nothing was changed."
    }
}

[void](Assert-GravelBackupAppKey -BackupDirectory $BackupDirectory)

$backupNetworkPath = Join-Path $BackupDirectory 'network.json'
if (-not (Test-Path -LiteralPath $backupNetworkPath -PathType Leaf)) {
    throw 'Backup network.json is missing.'
}
try {
    $backupNetwork = Get-Content -LiteralPath $backupNetworkPath -Raw | ConvertFrom-Json
} catch {
    throw "Backup network.json is not valid JSON: $($_.Exception.Message)"
}
if ($null -eq $backupNetwork -or $backupNetwork -isnot [System.Management.Automation.PSCustomObject]) {
    throw 'Backup network.json must be a JSON object.'
}

$dbHost = [string]$backupNetwork.database_host
if ($dbHost -notmatch '^(127\.0\.0\.1|::1|localhost)$') {
    throw "Backup network.json database_host must be loopback (127.0.0.1 / ::1 / localhost). Got: $dbHost"
}
$dbPort = 0
if (-not [int]::TryParse([string]$backupNetwork.database_port, [ref]$dbPort) -or $dbPort -lt 1 -or $dbPort -gt 65535) {
    throw "Backup network.json database_port is invalid: $($backupNetwork.database_port)"
}
$dbPortText = [string]$dbPort
$dbName = [string]$backupNetwork.database_name
if ($dbName -notmatch '^[A-Za-z0-9_]+$') {
    throw "Unsupported database name in backup network.json: $dbName"
}
if ([string]$manifest['DatabaseHost'] -ne $dbHost -or [string]$manifest['DatabasePort'] -ne $dbPortText -or [string]$manifest['DatabaseName'] -ne $dbName) {
    throw 'Backup manifest database identity does not match backup network.json. Replacement recovery cancelled.'
}
$appRole = if ($backupNetwork.database_user) { [string]$backupNetwork.database_user } else { 'gravel_app' }
$backupRole = if ($backupNetwork.backup_database_user) { [string]$backupNetwork.backup_database_user } else { 'gravel_backup' }
$maintRole = if ($backupNetwork.maintenance_database_user) { [string]$backupNetwork.maintenance_database_user } else { 'gravel_maint' }
Assert-GravelReplacementIdentifier $appRole 'application role'
Assert-GravelReplacementIdentifier $backupRole 'backup role'
Assert-GravelReplacementIdentifier $maintRole 'maintenance role'

$targetLanUrl = if ($PSBoundParameters.ContainsKey('LanUrl')) {
    Resolve-GravelReplacementUrl $LanUrl 'LanUrl'
} elseif (-not [string]::IsNullOrWhiteSpace([string]$backupNetwork.lan_url)) {
    Resolve-GravelReplacementUrl ([string]$backupNetwork.lan_url) 'Backup network.json lan_url'
} elseif (-not [string]::IsNullOrWhiteSpace([string]$backupNetwork.public_url)) {
    Resolve-GravelReplacementUrl ([string]$backupNetwork.public_url) 'Backup network.json public_url'
} else {
    'https://gravel.home.arpa'
}
$targetTailscaleUrl = if ($PSBoundParameters.ContainsKey('TailscaleUrl')) {
    Resolve-GravelReplacementUrl $TailscaleUrl 'TailscaleUrl' -Optional
} elseif (-not [string]::IsNullOrWhiteSpace([string]$backupNetwork.tailscale_url)) {
    Resolve-GravelReplacementUrl ([string]$backupNetwork.tailscale_url) 'Backup network.json tailscale_url' -Optional
} else {
    ''
}
$targetPublicUrl = if ($PSBoundParameters.ContainsKey('PublicUrl')) {
    Resolve-GravelReplacementUrl $PublicUrl 'PublicUrl'
} elseif (-not [string]::IsNullOrWhiteSpace([string]$backupNetwork.public_url)) {
    Resolve-GravelReplacementUrl ([string]$backupNetwork.public_url) 'Backup network.json public_url'
} else {
    $targetLanUrl
}
$publicUri = [Uri]$targetPublicUrl

if ($PreflightOnly) {
    Write-Host 'GRAVEL replacement recovery preflight OK. No files or database objects were changed.'
    Write-Host "Verified backup: $BackupDirectory (GRAVEL $backupVersion)"
    Write-Host "New DataRoot: $DataRoot"
    Write-Host "Database target: ${dbHost}:${dbPort}/${dbName} (roles: $appRole, $backupRole, $maintRole)"
    Write-Host "LAN HTTPS URL: $targetLanUrl"
    Write-Host 'Preserve .env APP_KEY from the backup. The backed-up database secret file is not reused.'
    Write-Host 'Fresh DPAPI credentials will be created under the current Windows GRAVEL service account.'
    return
}

if (-not $Force) {
    $confirm = Read-Host 'This prepares a new GRAVEL DataRoot, creates fresh DPAPI credentials, and restores the backup into a new PostgreSQL database. Type RECOVER to continue'
    if ($confirm -cne 'RECOVER') {
        Write-Host 'Replacement recovery cancelled. No changes were made.'
        return
    }
}

foreach ($required in @(
    (Join-Path $AppRoot 'artisan'),
    (Join-Path $AppRoot 'vendor\autoload.php'),
    (Join-Path $AppRoot 'runtime\php\php.exe'),
    (Join-Path $PSScriptRoot 'Initialize-GravelPostgresRoles.ps1'),
    (Join-Path $PSScriptRoot 'Protect-GravelCaddyData.ps1')
)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "Replacement recovery cannot continue: missing $required"
    }
}

$liveEnvPath = Join-Path $DataRoot '.env'
$liveNetworkPath = Join-Path $DataRoot 'network.json'
$secretRoot = Join-Path $DataRoot 'Secrets'
$appSecretPath = Join-Path $secretRoot 'postgres-password.xml'
$backupSecretPath = Join-Path $secretRoot 'postgres-backup-password.xml'
$maintSecretPath = Join-Path $secretRoot 'postgres-maintenance-password.xml'
$liveStoragePath = Join-Path $DataRoot 'Storage'
$timestamp = Get-Date -Format 'yyyyMMddHHmmss'
$stageStorage = Join-Path $DataRoot "Storage.recovery-$timestamp"
$maintenancePassword = $null
$appPassword = $null

try {
    $directories = @(
        $DataRoot,
        (Join-Path $DataRoot 'CaddyData'),
        (Join-Path $DataRoot 'Backups'),
        (Join-Path $DataRoot 'Logs'),
        $secretRoot
    )
    foreach ($directory in $directories) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }
    [void](Protect-GravelBackupAcl $DataRoot)
    Write-GravelBackupLog -DataRoot $DataRoot -Message "Replacement recovery started from $BackupDirectory (database=$dbName)."

    Copy-Item -LiteralPath (Join-Path $BackupDirectory '.env') -Destination $liveEnvPath -Force
    if ((Get-GravelFileSha256 $liveEnvPath) -ne ([string]$manifest['EnvSha256']).ToLowerInvariant()) {
        throw 'Copied .env does not match the backup manifest checksum. Replacement recovery stopped.'
    }

    $networkConfig = [ordered]@{
        database_host               = $dbHost
        database_port               = $dbPort
        database_name               = $dbName
        database_user               = $appRole
        password_file               = $appSecretPath
        backup_database_user        = $backupRole
        backup_password_file        = $backupSecretPath
        maintenance_database_user   = $maintRole
        maintenance_password_file   = $maintSecretPath
        lan_url                     = $targetLanUrl
        tailscale_url               = $targetTailscaleUrl
        public_url                  = $targetPublicUrl
    }
    [System.IO.File]::WriteAllText($liveNetworkPath, ($networkConfig | ConvertTo-Json) + [Environment]::NewLine, ([System.Text.UTF8Encoding]::new($false)))

    # The backed-up postgres-password.xml is not reused on the replacement computer.
    $appSecure = New-GravelRandomSecureString -Length 40
    $backupSecure = New-GravelRandomSecureString -Length 40
    $maintSecure = New-GravelRandomSecureString -Length 40
    try {
        $appSecure | Export-Clixml -LiteralPath $appSecretPath
        $backupSecure | Export-Clixml -LiteralPath $backupSecretPath
        $maintSecure | Export-Clixml -LiteralPath $maintSecretPath
    } finally {
        $appSecure = $null
        $backupSecure = $null
        $maintSecure = $null
    }
    [void](Protect-GravelBackupAcl $DataRoot)
    [void](Assert-GravelBackupAcl $DataRoot)
    Write-GravelBackupLog -DataRoot $DataRoot -Message 'New .env profile, network.json, and DPAPI credentials created. Backed-up DPAPI XML was not reused.'

    Write-Host 'Provisioning PostgreSQL least-privilege roles and an empty database. Enter the PostgreSQL superuser credential when prompted.'
    & (Join-Path $PSScriptRoot 'Initialize-GravelPostgresRoles.ps1') -DataRoot $DataRoot -ServiceName $PostgresServiceName -PsqlPath $PsqlPath

    $maintSecure = Import-Clixml -LiteralPath $maintSecretPath
    $appSecure = Import-Clixml -LiteralPath $appSecretPath
    $maintenancePassword = ConvertTo-GravelReplacementPlainText $maintSecure
    $appPassword = ConvertTo-GravelReplacementPlainText $appSecure
    $maintSecure = $null
    $appSecure = $null

    $env:PGPASSWORD = $maintenancePassword
    $tableCountRaw = (& $PsqlPath --host $dbHost --port $dbPort --username $maintRole --dbname $dbName --no-password --tuples-only --no-align --command "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public';" 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        throw "Could not inspect target database $dbName. Replacement recovery stopped before restoring data."
    }
    if ($tableCountRaw -ne '0') {
        throw "Target database $dbName is not empty (found '$tableCountRaw' public tables). Replacement recovery will not overwrite existing data."
    }

    & $PgRestorePath --host $dbHost --port $dbPort --username $maintRole --dbname $dbName --no-owner --no-acl --no-password --exit-on-error (Join-Path $BackupDirectory 'gravel-postgres.dump')
    if ($LASTEXITCODE -ne 0) {
        throw "PostgreSQL dump restore into $dbName failed."
    }

    $grantSql = Get-GravelPrivilegeGrantSql -DatabaseName $dbName -AppRole $appRole -BackupRole $backupRole -MaintRole $maintRole
    & $PsqlPath --host $dbHost --port $dbPort --username $maintRole --dbname $dbName --no-password --set ON_ERROR_STOP=1 --command $grantSql | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Could not apply least-privilege grants to database $dbName."
    }

    $coreTables = (& $PsqlPath --host $dbHost --port $dbPort --username $maintRole --dbname $dbName --no-password --tuples-only --no-align --command "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public' AND table_name IN ('users','organizations','products','orders','order_payments');" 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $coreTables -ne '5') {
        throw "Restored database verification failed: expected 5 core tables, found '$coreTables'."
    }

    $privQuery = "SELECT has_database_privilege('$appRole','$dbName','CONNECT')::text, has_database_privilege('$appRole','$dbName','CREATE')::text, has_database_privilege('$appRole','$dbName','TEMP')::text, has_schema_privilege('$appRole','public','USAGE')::text, has_schema_privilege('$appRole','public','CREATE')::text;"
    $privText = (@(& $PsqlPath --host $dbHost --port $dbPort --username $maintRole --dbname $dbName --no-password --tuples-only --no-align --field-separator '|' --command $privQuery 2>&1 | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() -ne '' }) -join "`n")
    if ($LASTEXITCODE -ne 0 -or $privText.Trim() -ne 'true|false|false|true|false') {
        throw 'Restored privilege verification failed: application role privileges are not least-privilege.'
    }

    $env:PGPASSWORD = $appPassword
    $appAccessSql = @"
SELECT 1 FROM public.users LIMIT 0;
SELECT 1 FROM public.organizations LIMIT 0;
SELECT 1 FROM public.products LIMIT 0;
SELECT 1 FROM public.orders LIMIT 0;
SELECT 1 FROM public.order_payments LIMIT 0;
"@
    & $PsqlPath --host $dbHost --port $dbPort --username $appRole --dbname $dbName --no-password --set ON_ERROR_STOP=1 --command $appAccessSql | Out-Null
    $appAccessExit = $LASTEXITCODE
    $env:PGPASSWORD = $maintenancePassword
    if ($appAccessExit -ne 0) {
        throw 'Application role access check failed on the restored database.'
    }

    if (Test-Path -LiteralPath $liveStoragePath) {
        throw "Storage folder already exists at $liveStoragePath. Replacement recovery will not overwrite it."
    }
    $storageSource = Join-Path $BackupDirectory 'Storage'
    if (-not (Test-Path -LiteralPath $storageSource -PathType Container)) {
        throw 'Backup Storage folder is missing.'
    }
    Assert-GravelNoReparsePoints -Path $storageSource -Label 'Backup Storage folder'
    Copy-Item -LiteralPath $storageSource -Destination $stageStorage -Recurse -Force
    Assert-GravelNoReparsePoints -Path $stageStorage -Label 'Restored Storage folder'
    Move-Item -LiteralPath $stageStorage -Destination $liveStoragePath
    [void](Protect-GravelBackupAcl $DataRoot)
    [void](Assert-GravelBackupAcl $DataRoot)
    if ((Get-GravelFileSha256 $liveEnvPath) -ne ([string]$manifest['EnvSha256']).ToLowerInvariant()) {
        throw 'Preserved .env checksum changed during Storage restore.'
    }

    $phpExe = Join-Path $AppRoot 'runtime\php\php.exe'
    $probePath = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-recovery-probe-' + [guid]::NewGuid().ToString('N') + '.php')
    try {
        [System.IO.File]::WriteAllText($probePath, @'
<?php
require $argv[1] . '/vendor/autoload.php';
$app = require $argv[1] . '/bootstrap/app.php';
$app->make(\Illuminate\Contracts\Console\Kernel::class)->bootstrap();
if (!config('app.key')) { fwrite(STDERR, "APP_KEY is missing.\n"); exit(2); }
\Illuminate\Support\Facades\DB::connection('pgsql')->getPdo();
$count = \Illuminate\Support\Facades\DB::table('users')->count();
$probe = \Illuminate\Support\Facades\Crypt::encryptString('gravel-recovery-probe');
if (\Illuminate\Support\Facades\Crypt::decryptString($probe) !== 'gravel-recovery-probe') { exit(3); }
echo "probe users=$count\n";
'@, ([System.Text.UTF8Encoding]::new($false)))
        $env:DB_PASSWORD = $appPassword
        $env:GRAVEL_DATA_PATH = $DataRoot
        $env:GRAVEL_OFFLINE = 'false'
        $env:GRAVEL_EDITION = 'network'
        $env:APP_ENV = 'production'
        $env:APP_DEBUG = 'false'
        $env:DB_CONNECTION = 'pgsql'
        $env:DB_HOST = $dbHost
        $env:DB_PORT = $dbPortText
        $env:DB_DATABASE = $dbName
        $env:DB_USERNAME = $appRole
        $env:APP_URL = $publicUri.GetLeftPart([UriPartial]::Authority)
        $env:SESSION_SECURE_COOKIE = 'true'
        $env:TRUSTED_PROXIES = '127.0.0.1'
        & $phpExe $probePath $AppRoot
        if ($LASTEXITCODE -ne 0) {
            throw "Application validation failed (exit $LASTEXITCODE). GRAVEL services were not enabled."
        }
    } finally {
        Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue
        Remove-Item Env:\DB_PASSWORD -ErrorAction SilentlyContinue
    }

    & (Join-Path $PSScriptRoot 'Protect-GravelCaddyData.ps1') -DataRoot $DataRoot -ServiceAccount ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name)

    Write-GravelBackupLog -DataRoot $DataRoot -Message "Replacement recovery completed from $BackupDirectory. .env APP_KEY preserved. Fresh DPAPI credentials created. Database $dbName and Storage restored. GRAVEL services were not started."
    Write-Host 'GRAVEL replacement recovery completed and application access was validated.'
    Write-Host "Preserved .env (including APP_KEY): $liveEnvPath"
    Write-Host "New DPAPI credentials created under: $secretRoot"
    Write-Host 'GRAVEL services and scheduled tasks were NOT started or registered.'
    Write-Host 'Next: run Test-GravelPostgresSecurity.ps1, register the server task and backup task, export/trust the new Caddy root certificate, then start GRAVEL.'
} catch {
    $message = $_.Exception.Message
    try { Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Replacement recovery failed: $message" } catch {}
    throw "Replacement recovery failed: $message GRAVEL services were not enabled."
} finally {
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:\DB_PASSWORD -ErrorAction SilentlyContinue
    $maintenancePassword = $null
    $appPassword = $null
    if (Test-Path -LiteralPath $stageStorage) {
        Remove-Item -LiteralPath $stageStorage -Recurse -Force -ErrorAction SilentlyContinue
    }
}
