[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BackupDirectory,
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$PsqlPath,
    [string]$PgRestorePath,
    [string]$PgDumpPath,
    [switch]$Force
)

<#
Safe PostgreSQL restore and atomic cutover procedure:
1. Validate backup manifest, version, and SHA-256 checksums for dump, .env, network.json, and secret file.
2. Require explicit RESTORE confirmation (unless -Force).
3. Stop Caddy and php-cgi so no application writers remain active.
4. Create a pre-restore safety backup of the current live database and storage.
5. Restore the dump into a brand-new STAGING database on loopback PostgreSQL.
6. Verify staging database contains core GRAVEL tables (users, organizations, products, orders, order_payments).
7. Terminate remaining idle connections to live DB and atomically swap via RENAME DATABASE:
   live -> <db>_prerestore_<ts>, staging -> live.
8. Preserve current installation secrets/configuration unless explicitly verified and backed up with .pre-restore-<ts>.
9. On ANY failure during swap, roll back database rename and restore original Storage/.env files.
#>

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$BackupDirectory = [System.IO.Path]::GetFullPath($BackupDirectory)

$manifestPath = Join-Path $BackupDirectory 'BACKUP-MANIFEST.txt'
$dumpFile = Join-Path $BackupDirectory 'gravel-postgres.dump'
$backupEnv = Join-Path $BackupDirectory '.env'
$backupNetwork = Join-Path $BackupDirectory 'network.json'
$backupSecret = Join-Path $BackupDirectory 'postgres-password.xml'
$backupStorage = Join-Path $BackupDirectory 'Storage'

foreach ($required in @($manifestPath, $dumpFile, $backupEnv, $backupNetwork, $backupSecret, $backupStorage)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "GRAVEL PostgreSQL backup is incomplete: missing $required"
    }
}

function Get-ManifestValue([string]$Key) {
    $line = Select-String -LiteralPath $manifestPath -Pattern "^$([regex]::Escape($Key))=" | Select-Object -First 1
    if (-not $line) { return $null }
    return $line.Line.Substring($Key.Length + 1).Trim()
}

if ((Get-ManifestValue 'Product') -ne 'GRAVEL' -or (Get-ManifestValue 'Edition') -ne 'network-postgresql') {
    throw 'The selected folder is not a GRAVEL network-postgresql backup.'
}

$versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
$currentVersion = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
$backupVersion = Get-ManifestValue 'Version'
if ($currentVersion -ne $backupVersion) {
    throw "Backup version $backupVersion does not match installed GRAVEL version $currentVersion. Restore cancelled."
}

function Assert-Checksum([string]$FilePath, [string]$ManifestKey, [string]$Label) {
    $expected = Get-ManifestValue $ManifestKey
    if (-not $expected) { return }
    $actual = (Get-FileHash -LiteralPath $FilePath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected.ToLowerInvariant()) {
        throw "$Label checksum mismatch. The backup may be corrupted or tampered with. Restore cancelled."
    }
}

Assert-Checksum $dumpFile 'DumpSha256' 'PostgreSQL dump'
Assert-Checksum $backupEnv 'EnvSha256' 'Environment file'
Assert-Checksum $backupNetwork 'NetworkConfigSha256' 'Network configuration'
Assert-Checksum $backupSecret 'SecretSha256' 'Encrypted PostgreSQL credential'

if (-not $PsqlPath) { $c = Get-Command psql.exe -ErrorAction SilentlyContinue; if ($c) { $PsqlPath = $c.Source } }
if (-not $PgRestorePath) { $c = Get-Command pg_restore.exe -ErrorAction SilentlyContinue; if ($c) { $PgRestorePath = $c.Source } }
if (-not $PgDumpPath) { $c = Get-Command pg_dump.exe -ErrorAction SilentlyContinue; if ($c) { $PgDumpPath = $c.Source } }
foreach ($tool in @(@($PsqlPath, 'psql.exe'), @($PgRestorePath, 'pg_restore.exe'), @($PgDumpPath, 'pg_dump.exe'))) {
    if (-not $tool[0] -or -not (Test-Path -LiteralPath $tool[0])) {
        throw "$($tool[1]) was not found. Pass it explicitly from the central PostgreSQL installation."
    }
}

& $PgRestorePath --list $dumpFile | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw 'pg_restore --list failed; the dump is unreadable. Live database was untouched.'
}

if (-not $Force) {
    $confirm = Read-Host 'This restores the central PostgreSQL database and Storage from backup via staging cutover. Type RESTORE to continue'
    if ($confirm -cne 'RESTORE') {
        Write-Host 'Restore cancelled. No changes were made.'
        return
    }
}

$liveNetworkPath = Join-Path $DataRoot 'network.json'
$liveEnvPath = Join-Path $DataRoot '.env'
$liveStoragePath = Join-Path $DataRoot 'Storage'
$network = Get-Content -LiteralPath $liveNetworkPath -Raw | ConvertFrom-Json
$liveSecretPath = if ($network.maintenance_password_file) { [string]$network.maintenance_password_file } else { Join-Path $DataRoot 'Secrets\postgres-maintenance-password.xml' }
if (-not (Test-Path -LiteralPath $liveSecretPath)) {
    throw "Encrypted maintenance PostgreSQL credential not found: $liveSecretPath. Run Initialize-GravelPostgresRoles.ps1 before restoring."
}

$dbHost = [string]$network.database_host
if ($dbHost -notmatch '^(127\.0\.0\.1|::1|localhost)$') {
    throw "PostgreSQL host must remain loopback-only (127.0.0.1 / ::1 / localhost). Got: $dbHost"
}
$dbPort = [string]$network.database_port
$dbName = [string]$network.database_name
$dbUser = if ($network.maintenance_database_user) { [string]$network.maintenance_database_user } else { 'gravel_maint' }
$appRole = if ($network.database_user) { [string]$network.database_user } else { 'gravel_app' }
$backupRole = if ($network.backup_database_user) { [string]$network.backup_database_user } else { 'gravel_backup' }
function Assert-RestorePgIdentifier([string]$Value, [string]$Label) {
    if ($Value -notmatch '^[a-z_][a-z0-9_]*$') {
        throw "Unsupported $Label for safe restore: $Value"
    }
}
if ($dbName -notmatch '^[A-Za-z0-9_]+$') {
    throw "Unsupported database name for safe atomic rename: $dbName"
}
Assert-RestorePgIdentifier $dbUser 'maintenance role name'
Assert-RestorePgIdentifier $appRole 'application role name'
Assert-RestorePgIdentifier $backupRole 'backup role name'

$timestamp = Get-Date -Format 'yyyyMMddHHmmss'
$stagingDb = "${dbName}_staging_${timestamp}"
$oldDb = "${dbName}_prerestore_${timestamp}"
$oldStorage = "$liveStoragePath.pre-restore-$timestamp"
$stageStorage = "$liveStoragePath.restore-$timestamp"

$wasRunning = (Test-Path -LiteralPath (Join-Path $DataRoot 'caddy.pid')) -or (Test-Path -LiteralPath (Join-Path $DataRoot 'php-cgi.pid'))
if ($wasRunning) {
    & (Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1') -DataRoot $DataRoot
}

$password = Import-Clixml -LiteralPath $liveSecretPath
$passwordPointer = [IntPtr]::Zero
$stagingCreated = $false
$dbSwapped = $false
$storageSwapped = $false

try {
    # Mandatory pre-restore safety backup of current live DB and files
    & (Join-Path $PSScriptRoot 'Backup-GravelNetwork.ps1') -AppRoot $AppRoot -DataRoot $DataRoot -PgDumpPath $PgDumpPath -PgRestorePath $PgRestorePath | Out-Null

    $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
    $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)

    # 1. Create staging database and restore into it (live DB remains untouched)
    & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "CREATE DATABASE `"$stagingDb`";"
    if ($LASTEXITCODE -ne 0) { throw "Could not create staging database $stagingDb." }
    $stagingCreated = $true

    & $PgRestorePath --host $dbHost --port $dbPort --username $dbUser --dbname $stagingDb --no-owner --no-acl --no-password --exit-on-error $dumpFile
    if ($LASTEXITCODE -ne 0) { throw "pg_restore into staging database $stagingDb failed." }

    # A new database does not inherit the live database's grants or default privileges.
    # Reapply the least-privilege grants in the staging database before cutover.
    $stagingGrantSql = @"
REVOKE ALL ON DATABASE "$stagingDb" FROM PUBLIC;
GRANT CONNECT ON DATABASE "$stagingDb" TO "$appRole";
GRANT CONNECT ON DATABASE "$stagingDb" TO "$backupRole";
GRANT CONNECT, TEMPORARY ON DATABASE "$stagingDb" TO "$dbUser";
REVOKE ALL ON SCHEMA public FROM PUBLIC;
ALTER SCHEMA public OWNER TO "$dbUser";
GRANT USAGE, CREATE ON SCHEMA public TO "$dbUser";
GRANT USAGE ON SCHEMA public TO "$appRole";
GRANT USAGE ON SCHEMA public TO "$backupRole";
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM "$appRole", "$backupRole";
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM "$appRole", "$backupRole";
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM "$appRole", "$backupRole";
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO "$appRole";
GRANT SELECT ON ALL TABLES IN SCHEMA public TO "$backupRole";
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO "$appRole";
GRANT SELECT ON ALL SEQUENCES IN SCHEMA public TO "$backupRole";
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO "$appRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO "$appRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public GRANT SELECT ON TABLES TO "$backupRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO "$appRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public GRANT SELECT ON SEQUENCES TO "$backupRole";
ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE "$dbUser" IN SCHEMA public GRANT EXECUTE ON FUNCTIONS TO "$appRole";
"@
    $stagingGrantSql | & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname $stagingDb --no-password --set ON_ERROR_STOP=1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not apply least-privilege grants to staging database $stagingDb." }

    # 2. Verify required core tables exist in staging DB
    $tableCount = (& $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname $stagingDb --no-password --tuples-only --no-align --command "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public' AND table_name IN ('users','organizations','products','orders','order_payments');").Trim()
    if ($tableCount -ne '5') {
        throw "Staging database verification failed: expected 5 core tables, found '$tableCount'. Live database was untouched."
    }

    # 3. Stage Storage directory
    Copy-Item -LiteralPath $backupStorage -Destination $stageStorage -Recurse -Force

    # 4. Terminate active connections to live DB and atomically swap via RENAME DATABASE
    & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$dbName' AND pid <> pg_backend_pid();" | Out-Null
    & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "ALTER DATABASE `"$dbName`" RENAME TO `"$oldDb`";"
    if ($LASTEXITCODE -ne 0) { throw "Failed to rename live database $dbName to $oldDb." }

    try {
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "ALTER DATABASE `"$stagingDb`" RENAME TO `"$dbName`";"
        if ($LASTEXITCODE -ne 0) { throw "Failed to promote staging database $stagingDb to $dbName." }
        $dbSwapped = $true
        $stagingCreated = $false
    } catch {
        # Roll back live DB name immediately
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "ALTER DATABASE `"$oldDb`" RENAME TO `"$dbName`";" | Out-Null
        throw
    }

    # 5. Swap Storage (current .env, network.json, and DPAPI secret are preserved intact)
    if (Test-Path -LiteralPath $liveStoragePath) { Move-Item -LiteralPath $liveStoragePath -Destination $oldStorage }
    Move-Item -LiteralPath $stageStorage -Destination $liveStoragePath
    $storageSwapped = $true

    Write-Host "GRAVEL PostgreSQL database restored from $BackupDirectory"
    Write-Host "Previous live database preserved as: $oldDb"
    Write-Host "Previous Storage preserved as: $oldStorage"
    Write-Host "Current installation secrets (.env, network.json, DPAPI secret) were preserved intact."
} catch {
    if ($storageSwapped -and (Test-Path -LiteralPath $liveStoragePath)) {
        Remove-Item -LiteralPath $liveStoragePath -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $oldStorage) {
        Move-Item -LiteralPath $oldStorage -Destination $liveStoragePath -ErrorAction SilentlyContinue
    }
    if ($dbSwapped) {
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$dbName' AND pid <> pg_backend_pid();" | Out-Null
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "ALTER DATABASE `"$dbName`" RENAME TO `"$stagingDb`";" | Out-Null
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "ALTER DATABASE `"$oldDb`" RENAME TO `"$dbName`";" | Out-Null
    }
    if ($stagingCreated) {
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$stagingDb' AND pid <> pg_backend_pid();" | Out-Null
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "DROP DATABASE IF EXISTS `"$stagingDb`";" | Out-Null
    }
    throw
} finally {
    Remove-Item -LiteralPath $stageStorage -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    if ($passwordPointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer) }
    if ($wasRunning) {
        & (Join-Path $PSScriptRoot 'Start-GravelNetwork.ps1') -AppRoot $AppRoot -DataRoot $DataRoot
    }
}
