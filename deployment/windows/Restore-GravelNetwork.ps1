[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$BackupDirectory,
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$PsqlPath,
    [string]$PgRestorePath,
    [string]$PgDumpPath,
    [string]$PostgresServiceName = 'postgresql-x64-16',
    [switch]$SkipServiceCheck,
    [switch]$Force,
    [switch]$LockHeldByUpdate
)

<#
Safe PostgreSQL restore and atomic cutover procedure:
1. Reject unsafe paths and validate the strict manifest, version, database identity,
   file sizes, SHA-256 checksums, and dump readability.
2. Require explicit RESTORE confirmation (unless -Force).
3. Lock out backups and retention; mark the backup as in use by a restore.
4. Stop Caddy and php-cgi so no application writers remain active.
5. Create a pre-restore safety backup of the current live database and storage.
6. Restore the dump into a brand-new STAGING database on loopback PostgreSQL.
7. Verify core tables, reapply least-privilege grants, and verify maintenance and
   application role access to the staging database.
8. Terminate remaining live connections and atomically swap via RENAME DATABASE:
   live -> <db>_prerestore_<ts>, staging -> live.
9. Preserve current installation secrets/configuration.
10. On ANY failure, roll back database rename and Storage and keep the live data.
#>

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelBackupCommon.ps1')
. (Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1')

$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
if (-not $LockHeldByUpdate) {
    Assert-GravelNoUpdateInProgress -DataRoot $DataRoot -Operation 'Restore'
}
[void](Resolve-GravelNetworkServiceAccount -DataRoot $DataRoot -Caller 'Restore-GravelNetwork.ps1' -RequireCurrentAccount)
if ($BackupDirectory -match '(^|[\\/])\.\.([\\/]|$)') {
    throw 'BackupDirectory must not contain path traversal (..). Restore cancelled.'
}
$BackupDirectory = ConvertTo-GravelTrimmedPath $BackupDirectory
if (-not (Test-Path -LiteralPath $BackupDirectory -PathType Container)) {
    throw "Backup directory not found or not accessible: $BackupDirectory"
}

$PgRestorePath = Find-GravelPgTool -ToolName 'pg_restore.exe' -ExplicitPath $PgRestorePath
$PgDumpPath = Find-GravelPgTool -ToolName 'pg_dump.exe' -ExplicitPath $PgDumpPath -SiblingOf $PgRestorePath
$PsqlPath = Find-GravelPgTool -ToolName 'psql.exe' -ExplicitPath $PsqlPath -SiblingOf $PgRestorePath

$backupCheck = Assert-GravelBackupSet -BackupDirectory $BackupDirectory -PgRestorePath $PgRestorePath -RequirePgRestore
$manifest = $backupCheck.Manifest
$backupVersion = [string]$manifest['Version']

$versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
if (-not (Test-Path -LiteralPath $versionFile)) { $versionFile = Join-Path $AppRoot 'VERSION' }
$currentVersion = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
if ($currentVersion -ne $backupVersion) {
    throw "Backup version $backupVersion does not match installed GRAVEL version $currentVersion. Restore cancelled."
}

$liveNetworkPath = Join-Path $DataRoot 'network.json'
$liveEnvPath = Join-Path $DataRoot '.env'
$liveStoragePath = Join-Path $DataRoot 'Storage'
if (-not (Test-Path -LiteralPath $liveNetworkPath)) {
    throw "GRAVEL network profile not found: $liveNetworkPath. Restore cancelled."
}
$network = Get-Content -LiteralPath $liveNetworkPath -Raw | ConvertFrom-Json

$dbHost = Assert-GravelSupportedPostgresHost -Value ([string]$network.database_host) -Label 'PostgreSQL host'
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

if ([string]$manifest['DatabasePort'] -ne $dbPort -or [string]$manifest['DatabaseName'] -ne $dbName) {
    throw ("Backup database identity ({0}:{1}/{2}) does not match the live network profile ({3}:{4}/{5}). Restore cancelled." -f $manifest['DatabaseHost'], $manifest['DatabasePort'], $manifest['DatabaseName'], $dbHost, $dbPort, $dbName)
}

$liveSecretPath = if ($network.maintenance_password_file) { [string]$network.maintenance_password_file } else { Join-Path $DataRoot 'Secrets\postgres-maintenance-password.xml' }
if (-not (Test-Path -LiteralPath $liveSecretPath)) {
    throw "Encrypted maintenance PostgreSQL credential not found: $liveSecretPath. Run Initialize-GravelPostgresRoles.ps1 before restoring."
}
$appPasswordFileProperty = $network.PSObject.Properties['password_file']
$appSecretPath = if ($appPasswordFileProperty -and $appPasswordFileProperty.Value) { [string]$appPasswordFileProperty.Value } else { Join-Path $DataRoot 'Secrets\postgres-password.xml' }
if (-not (Test-Path -LiteralPath $appSecretPath)) {
    throw "Encrypted application PostgreSQL credential not found: $appSecretPath. Run Initialize-GravelNetwork.ps1 before restoring."
}

if (-not $Force) {
    $confirm = Read-Host 'This restores the central PostgreSQL database and Storage from backup via staging cutover. Type RESTORE to continue'
    if ($confirm -cne 'RESTORE') {
        Write-Host 'Restore cancelled. No changes were made.'
        return
    }
}

function ConvertTo-GravelPlainText([System.Security.SecureString]$Secure) {
    $pointer = [IntPtr]::Zero
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
}

$maintenanceSecure = Import-Clixml -LiteralPath $liveSecretPath
$appSecure = Import-Clixml -LiteralPath $appSecretPath
$maintenancePassword = ConvertTo-GravelPlainText $maintenanceSecure
$appPassword = ConvertTo-GravelPlainText $appSecure
$maintenanceSecure = $null
$appSecure = $null

$timestamp = Get-Date -Format 'yyyyMMddHHmmss'
$stagingDb = "${dbName}_staging_${timestamp}"
$oldDb = "${dbName}_prerestore_${timestamp}"
$oldStorage = "$liveStoragePath.pre-restore-$timestamp"
$stageStorage = "$liveStoragePath.restore-$timestamp"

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

$backupLock = $null
$restoreLock = $null
$wasRunning = $false
$networkStopped = $false
$stagingCreated = $false
$dbRenamedOld = $false
$dbPromoted = $false
$storageSwapped = $false
$oldStorageMoved = $false

try {
    $backupLock = Enter-GravelBackupLock $DataRoot
    $restoreLock = Set-GravelRestoreLock -DataRoot $DataRoot -BackupDirectory $BackupDirectory
    # Recheck after taking the locks so an update cannot start in the gap
    # between the early check and lock acquisition.
    if (-not $LockHeldByUpdate) {
        Assert-GravelNoUpdateInProgress -DataRoot $DataRoot -Operation 'Restore'
    }
    Write-GravelBackupLog -DataRoot $DataRoot -Message "Restore started from $BackupDirectory (database=$dbName)."

    try {
        $wasRunning = (Test-Path -LiteralPath (Join-Path $DataRoot 'caddy.pid')) -or (Test-Path -LiteralPath (Join-Path $DataRoot 'php-cgi.pid'))
        if ($wasRunning) {
            & (Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1') -DataRoot $DataRoot
            $networkStopped = $true
        }

        # Mandatory pre-restore safety backup of current live DB and files.
        & (Join-Path $PSScriptRoot 'Backup-GravelNetwork.ps1') -AppRoot $AppRoot -DataRoot $DataRoot -PgDumpPath $PgDumpPath -PgRestorePath $PgRestorePath -PsqlPath $PsqlPath -LockAlreadyHeld -SkipServiceCheck -NoRetention -NoWebStackControl | Out-Null
        Write-GravelBackupLog -DataRoot $DataRoot -Message 'Pre-restore safety backup completed.'

        $env:PGPASSWORD = $maintenancePassword

        # 1. Create staging database and restore into it (live DB remains untouched).
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "CREATE DATABASE `"$stagingDb`";"
        if ($LASTEXITCODE -ne 0) { throw "Could not create staging database $stagingDb." }
        $stagingCreated = $true

        & $PgRestorePath --host $dbHost --port $dbPort --username $dbUser --dbname $stagingDb --no-owner --no-acl --no-password --exit-on-error (Join-Path $BackupDirectory 'gravel-postgres.dump')
        if ($LASTEXITCODE -ne 0) { throw "pg_restore into staging database $stagingDb failed." }

        # A new database does not inherit the live database's grants or default privileges.
        # Reapply the least-privilege grants in the staging database before cutover.
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname $stagingDb --no-password --set ON_ERROR_STOP=1 --command $stagingGrantSql | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not apply least-privilege grants to staging database $stagingDb." }

        # 2. Verify required core tables exist in staging DB.
        $tableCount = (& $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname $stagingDb --no-password --tuples-only --no-align --command "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public' AND table_name IN ('users','organizations','products','orders','order_payments');" 2>&1 | Out-String).Trim()
        if ($tableCount -ne '5') {
            throw "Staging database verification failed: expected 5 core tables, found '$tableCount'. Live database was untouched."
        }

        # 2b. Verify the granted privileges on the staging database.
        $privQuery = "SELECT has_database_privilege('$appRole','$stagingDb','CONNECT')::text, has_database_privilege('$appRole','$stagingDb','CREATE')::text, has_database_privilege('$appRole','$stagingDb','TEMP')::text, has_schema_privilege('$appRole','public','USAGE')::text, has_schema_privilege('$appRole','public','CREATE')::text;"
        $privText = (@(& $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname $stagingDb --no-password --tuples-only --no-align --field-separator '|' --command $privQuery 2>&1 | ForEach-Object { [string]$_ } | Where-Object { $_.Trim() -ne '' }) -join "`n")
        if ($LASTEXITCODE -ne 0 -or $privText.Trim() -ne 'true|false|false|true|false') {
            throw "Staging privilege verification failed: application role privileges are not least-privilege. Live database was untouched."
        }

        # 2c. Verify application role access to the restored core tables.
        $env:PGPASSWORD = $appPassword
        $appAccessSql = @"
SELECT 1 FROM public.users LIMIT 0;
SELECT 1 FROM public.organizations LIMIT 0;
SELECT 1 FROM public.products LIMIT 0;
SELECT 1 FROM public.orders LIMIT 0;
SELECT 1 FROM public.order_payments LIMIT 0;
"@
        & $PsqlPath --host $dbHost --port $dbPort --username $appRole --dbname $stagingDb --no-password --set ON_ERROR_STOP=1 --command $appAccessSql | Out-Null
        $appAccessExit = $LASTEXITCODE
        $env:PGPASSWORD = $maintenancePassword
        if ($appAccessExit -ne 0) {
            throw "Application role access check failed on staging database $stagingDb. Live database was untouched."
        }

        # 3. Stage Storage directory.
        if (Test-Path -LiteralPath $stageStorage) { Remove-Item -LiteralPath $stageStorage -Recurse -Force -ErrorAction SilentlyContinue }
        Copy-Item -LiteralPath (Join-Path $BackupDirectory 'Storage') -Destination $stageStorage -Recurse -Force

        # 4. Terminate active connections to live DB and atomically swap via RENAME DATABASE.
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$dbName' AND pid <> pg_backend_pid();" | Out-Null
        & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "ALTER DATABASE `"$dbName`" RENAME TO `"$oldDb`";"
        if ($LASTEXITCODE -ne 0) { throw "Failed to rename live database $dbName to $oldDb. Live database was untouched." }
        $dbRenamedOld = $true
        Write-GravelBackupLog -DataRoot $DataRoot -Message "Renamed live database $dbName to $oldDb."

        try {
            & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "ALTER DATABASE `"$stagingDb`" RENAME TO `"$dbName`";"
            if ($LASTEXITCODE -ne 0) { throw "Failed to promote staging database $stagingDb to $dbName." }
            $dbPromoted = $true
            $stagingCreated = $false
            Write-GravelBackupLog -DataRoot $DataRoot -Message "Promoted staging database $stagingDb to $dbName."
        } catch {
            & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "ALTER DATABASE `"$oldDb`" RENAME TO `"$dbName`";" | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $dbRenamedOld = $false
                Write-GravelBackupLog -DataRoot $DataRoot -Level WARN -Message "Rolled back database name to $dbName after failed promote."
            } else {
                Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Promote failed and the immediate database rollback rename also failed. Previous database remains as $oldDb."
            }
            $dbPromoted = $false
            throw
        }

        # 5. Swap Storage (current .env, network.json, and DPAPI secret are preserved intact).
        if (Test-Path -LiteralPath $liveStoragePath) {
            Move-Item -LiteralPath $liveStoragePath -Destination $oldStorage
            $oldStorageMoved = $true
        }
        Move-Item -LiteralPath $stageStorage -Destination $liveStoragePath
        $storageSwapped = $true
        $oldStorageMoved = $false

        Write-GravelBackupLog -DataRoot $DataRoot -Message "Restore completed from $BackupDirectory. Old database: $oldDb. Old storage: $oldStorage."
        Write-Host "GRAVEL PostgreSQL database restored from $BackupDirectory"
        Write-Host "Previous live database preserved as: $oldDb"
        Write-Host "Previous Storage preserved as: $oldStorage"
        Write-Host "Current installation secrets (.env, network.json, DPAPI secret) were preserved intact."
    } catch {
        $restoreError = $_.Exception.Message
        Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore failed: $restoreError"
        try {
            if ($oldStorageMoved -or $storageSwapped) {
                if (-not (Test-Path -LiteralPath $oldStorage)) {
                    Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore rollback could not find the previous Storage folder at $oldStorage."
                } else {
                    try {
                        if (Test-Path -LiteralPath $liveStoragePath) {
                            Remove-Item -LiteralPath $liveStoragePath -Recurse -Force -ErrorAction Stop
                        }
                        Move-Item -LiteralPath $oldStorage -Destination $liveStoragePath -ErrorAction Stop
                        $oldStorageMoved = $false
                        $storageSwapped = $false
                        Write-GravelBackupLog -DataRoot $DataRoot -Level WARN -Message "Rolled back Storage to the previous live folder."
                    } catch {
                        Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore rollback could not restore the previous Storage. Previous Storage remains at ${oldStorage}: $($_.Exception.Message)"
                    }
                }
            }
            if ($dbPromoted) {
                & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$dbName' AND pid <> pg_backend_pid();" | Out-Null
                & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "ALTER DATABASE `"$dbName`" RENAME TO `"$stagingDb`";" | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "ALTER DATABASE `"$oldDb`" RENAME TO `"$dbName`";" | Out-Null
                    if ($LASTEXITCODE -eq 0) {
                        $dbPromoted = $false
                        $dbRenamedOld = $false
                        $stagingCreated = $true
                        Write-GravelBackupLog -DataRoot $DataRoot -Level WARN -Message "Rolled back database cutover to $dbName."
                    } else {
                        Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore rollback could not rename $oldDb back to $dbName. Previous database remains as $oldDb."
                    }
                } else {
                    Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore rollback could not rename $dbName back to $stagingDb. The old database remains as $oldDb and the restored database is still named $dbName."
                }
            } elseif ($dbRenamedOld) {
                & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --set ON_ERROR_STOP=1 --command "ALTER DATABASE `"$oldDb`" RENAME TO `"$dbName`";" | Out-Null
                if ($LASTEXITCODE -eq 0) {
                    $dbRenamedOld = $false
                    Write-GravelBackupLog -DataRoot $DataRoot -Level WARN -Message "Rolled back database rename to $dbName."
                } else {
                    Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore rollback could not rename $oldDb back to $dbName. Previous database remains as $oldDb."
                }
            }
            if ($stagingCreated) {
                & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$stagingDb' AND pid <> pg_backend_pid();" | Out-Null
                & $PsqlPath --host $dbHost --port $dbPort --username $dbUser --dbname postgres --no-password --command "DROP DATABASE IF EXISTS `"$stagingDb`";" | Out-Null
            }
        } catch {
            Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore rollback encountered an error: $($_.Exception.Message)"
        }
        throw
    }
} finally {
    if (Test-Path -LiteralPath $stageStorage) { Remove-Item -LiteralPath $stageStorage -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    $maintenancePassword = $null
    $appPassword = $null
    if ($networkStopped) {
        try {
            & (Join-Path $PSScriptRoot 'Start-GravelNetwork.ps1') -AppRoot $AppRoot -DataRoot $DataRoot
        } catch {
            Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Restore finished but the web stack did not restart: $($_.Exception.Message)"
            Write-Warning "Restore finished but the web stack did not restart. Run Start-GravelNetwork.ps1 manually."
        }
    }
    Clear-GravelRestoreLock -DataRoot $DataRoot -BackupDirectory $BackupDirectory
    if ($backupLock) {
        Exit-GravelBackupLock $backupLock
    }
}
