[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$PgDumpPath,
    [string]$PgRestorePath,
    [string]$PsqlPath,
    [string]$BackupRoot,
    [string]$ExternalBackupRoot,
    [string]$OffsiteBackupRoot,
    [string]$PolicyPath,
    [string]$PostgresServiceName = 'postgresql-x64-16',
    [switch]$SkipServiceCheck,
    [switch]$LockAlreadyHeld,
    [switch]$NoRetention,
    [switch]$NoWebStackControl
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelBackupCommon.ps1')
. (Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1')

$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
[void](Resolve-GravelNetworkServiceAccount -DataRoot $DataRoot -Caller 'Backup-GravelNetwork.ps1' -RequireCurrentAccount)
$networkConfigPath = Join-Path $DataRoot 'network.json'
$envFile = Join-Path $DataRoot '.env'
foreach ($required in @($networkConfigPath, $envFile)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "GRAVEL network profile is incomplete: missing $required"
    }
}

$network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
$databaseHost = Assert-GravelSupportedPostgresHost -Value ([string]$network.database_host) -Label 'PostgreSQL host'
$secretFile = if ($network.password_file) { [string]$network.password_file } else { Join-Path $DataRoot 'Secrets\postgres-password.xml' }
if (-not (Test-Path -LiteralPath $secretFile)) {
    throw "GRAVEL network profile is incomplete: missing $secretFile"
}
$backupUser = if ($network.backup_database_user) { [string]$network.backup_database_user } else { 'gravel_backup' }
$backupSecretFile = if ($network.backup_password_file) { [string]$network.backup_password_file } else { Join-Path $DataRoot 'Secrets\postgres-backup-password.xml' }
if (-not (Test-Path -LiteralPath $backupSecretFile)) {
    throw "Encrypted backup PostgreSQL credential not found: $backupSecretFile. Run Initialize-GravelPostgresRoles.ps1 to create the least-privilege backup role credential."
}

$PgDumpPath = Find-GravelPgTool -ToolName 'pg_dump.exe' -ExplicitPath $PgDumpPath
$PgRestorePath = Find-GravelPgTool -ToolName 'pg_restore.exe' -ExplicitPath $PgRestorePath -SiblingOf $PgDumpPath
$PsqlPath = Find-GravelPgTool -ToolName 'psql.exe' -ExplicitPath $PsqlPath -SiblingOf $PgDumpPath

$policy = Get-GravelBackupPolicy -DataRoot $DataRoot -PolicyPath $PolicyPath
$localBackupRoot = if (-not [string]::IsNullOrWhiteSpace($BackupRoot)) { $BackupRoot } else { $policy.LocalBackupRoot }
$localBackupRoot = Assert-GravelSafeBackupRoot $localBackupRoot 'Local backup root' -ForbiddenRoot $AppRoot
$defaultBackupsRoot = Join-Path $DataRoot 'Backups'
if ((Test-GravelPathWithin $localBackupRoot $DataRoot) -and -not (Test-GravelPathWithin $localBackupRoot $defaultBackupsRoot)) {
    throw "Local backup root inside DataRoot must stay under '$defaultBackupsRoot': $localBackupRoot"
}
$externalRoot = if ($PSBoundParameters.ContainsKey('ExternalBackupRoot')) { $ExternalBackupRoot } else { $policy.ExternalBackupRoot }
$offsiteRoot = if ($PSBoundParameters.ContainsKey('OffsiteBackupRoot')) { $OffsiteBackupRoot } else { $policy.OffsiteBackupRoot }
$destinationRoots = @()
foreach ($named in @(
    @{ Label = 'External backup root'; Path = $externalRoot },
    @{ Label = 'Offsite backup root'; Path = $offsiteRoot }
)) {
    if ([string]::IsNullOrWhiteSpace([string]$named.Path)) { continue }
    $validated = Assert-GravelSafeBackupRoot ([string]$named.Path) $named.Label -ForbiddenRoot $AppRoot -AlsoForbiddenRoot $DataRoot
    if ((Test-GravelPathWithin $validated $localBackupRoot) -or (Test-GravelPathWithin $localBackupRoot $validated)) {
        throw "$($named.Label) must be separate from the local backup root: $validated"
    }
    $destinationRoots += [pscustomobject]@{ Label = $named.Label; Path = $validated }
}

$restoreInProgress = Test-GravelRestoreInProgress $DataRoot
if (-not $LockAlreadyHeld) {
    Assert-GravelNoUpdateInProgress -DataRoot $DataRoot -Operation 'Backup'
}
if (-not $LockAlreadyHeld -and $restoreInProgress) {
    throw 'A GRAVEL restore is in progress. Backup aborted before changing any files.'
}

$backupLock = $null
$passwordPointer = [IntPtr]::Zero
$backupDirectory = $null
$wasRunning = $false
$networkStopped = $false

try {
    if (-not $LockAlreadyHeld) {
        $backupLock = Enter-GravelBackupLock $DataRoot
        # Recheck after acquiring the backup lock so an update cannot start
        # between the first check and lock acquisition.
        Assert-GravelNoUpdateInProgress -DataRoot $DataRoot -Operation 'Backup'
        $restoreInProgress = Test-GravelRestoreInProgress $DataRoot
        if ($restoreInProgress) {
            throw 'A GRAVEL restore is in progress. Backup aborted before changing any files.'
        }
    }
    Write-GravelBackupLog -DataRoot $DataRoot -Message "Backup started (database=$($network.database_name), role=$backupUser)."

    try {
        if (-not $SkipServiceCheck) {
            $service = Get-Service -Name $PostgresServiceName -ErrorAction SilentlyContinue
            if (-not $service) {
                throw "PostgreSQL service '$PostgresServiceName' was not found. Backup aborted. Existing backups were not changed."
            }
            if ($service.Status -ne 'Running') {
                throw "PostgreSQL service '$PostgresServiceName' is not running (status: $($service.Status)). Backup aborted before changing any files. Existing backups were not changed."
            }
        }

        $requiredBytes = [long]$policy.EstimatedBackupSizeMB * 1MB
        $reserveBytes = [long]$policy.MinimumFreeSpaceMB * 1MB
        [void](Assert-GravelDiskSpace -Path $localBackupRoot -RequiredBytes $requiredBytes -ReserveBytes $reserveBytes -Label 'Local backup destination')

        if (-not $NoWebStackControl -and -not $restoreInProgress) {
            $wasRunning = (Test-Path -LiteralPath (Join-Path $DataRoot 'caddy.pid')) -or (Test-Path -LiteralPath (Join-Path $DataRoot 'php-cgi.pid'))
            if ($wasRunning) {
                & (Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1') -DataRoot $DataRoot
                $networkStopped = $true
            }
        }

        $password = Import-Clixml -LiteralPath $backupSecretFile
        $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
        $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)

        $versionRows = @(& $PsqlPath --host $databaseHost --port ([string]$network.database_port) --username $backupUser --dbname ([string]$network.database_name) --no-password --tuples-only --no-align --field-separator '|' --command "SELECT current_setting('server_version'), current_database();" 2>&1 | ForEach-Object { [string]$_ })
        if ($LASTEXITCODE -ne 0) {
            throw 'Could not query the PostgreSQL server version with the backup role. Backup aborted; existing backups were not changed.'
        }
        $versionLine = @($versionRows | Where-Object { $_.Trim() -ne '' } | Select-Object -Last 1)
        if ($versionLine.Count -eq 0) {
            throw 'PostgreSQL server version query returned no result. Backup aborted.'
        }
        $versionParts = @(([string]$versionLine[0]).Trim() -split '\|')
        if ($versionParts.Count -lt 2 -or (($versionParts[0]).Trim() -notmatch '^([0-9]+(?:\.[0-9]+)+)')) {
            throw 'PostgreSQL server version query returned an unexpected value. Backup aborted.'
        }
        $postgresqlVersion = $Matches[1]
        if (($versionParts[1]).Trim() -ne [string]$network.database_name) {
            throw "Connected database '$((($versionParts[1]).Trim()))' does not match network.json database '$($network.database_name)'. Backup aborted."
        }

        if (-not (Test-Path -LiteralPath $localBackupRoot)) {
            New-Item -ItemType Directory -Force -Path $localBackupRoot | Out-Null
        }
        $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupDirectory = Join-Path $localBackupRoot $timestamp
        $suffix = 1
        while (Test-Path -LiteralPath $backupDirectory) {
            $backupDirectory = Join-Path $localBackupRoot "$timestamp-$suffix"
            $suffix++
        }
        $backupDirectory = Assert-GravelSafeBackupRoot $backupDirectory 'Backup folder' -ForbiddenRoot $AppRoot
        if (-not (Test-GravelPathWithin $backupDirectory $localBackupRoot) -or (Split-Path -Parent $backupDirectory) -ine $localBackupRoot) {
            throw "Backup folder is not a direct child of the local backup root: $backupDirectory"
        }
        New-Item -ItemType Directory -Force -Path $backupDirectory | Out-Null

        Copy-Item -LiteralPath $envFile -Destination (Join-Path $backupDirectory '.env') -Force
        Copy-Item -LiteralPath $networkConfigPath -Destination (Join-Path $backupDirectory 'network.json') -Force
        Copy-Item -LiteralPath $secretFile -Destination (Join-Path $backupDirectory 'postgres-password.xml') -Force
        $storage = Join-Path $DataRoot 'Storage'
        if (Test-Path -LiteralPath $storage) {
            Assert-GravelNoReparsePoints -Path $storage -Label 'Storage folder'
            Copy-Item -LiteralPath $storage -Destination (Join-Path $backupDirectory 'Storage') -Recurse -Force
        } else {
            New-Item -ItemType Directory -Force -Path (Join-Path $backupDirectory 'Storage') | Out-Null
        }

        $dumpFile = Join-Path $backupDirectory 'gravel-postgres.dump'
        $partialDumpFile = Join-Path $backupDirectory 'gravel-postgres.dump.partial'
        & $PgDumpPath --host $databaseHost --port ([string]$network.database_port) --username $backupUser --dbname ([string]$network.database_name) --format=custom --no-owner --no-acl --file $partialDumpFile --no-password
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $partialDumpFile) -or (Get-Item -LiteralPath $partialDumpFile).Length -le 0) {
            throw 'pg_dump failed or wrote an empty dump; the network backup was not accepted.'
        }
        Move-Item -LiteralPath $partialDumpFile -Destination $dumpFile -Force

        & $PgRestorePath --list $dumpFile 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw 'pg_restore could not read the database dump; the network backup was not accepted.'
        }

        $dumpSize = (Get-Item -LiteralPath $dumpFile).Length
        $dumpHash = Get-GravelFileSha256 $dumpFile
        $envHash = Get-GravelFileSha256 (Join-Path $backupDirectory '.env')
        $networkHash = Get-GravelFileSha256 (Join-Path $backupDirectory 'network.json')
        $secretHash = Get-GravelFileSha256 (Join-Path $backupDirectory 'postgres-password.xml')
        $storageFileCount = @(Get-ChildItem -LiteralPath (Join-Path $backupDirectory 'Storage') -Recurse -File -ErrorAction SilentlyContinue).Count

        $versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
        if (-not (Test-Path -LiteralPath $versionFile)) { $versionFile = Join-Path $AppRoot 'VERSION' }
        $version = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
        if ([string]::IsNullOrWhiteSpace($version)) { $version = 'unknown' }

        $createdUtc = [DateTimeOffset]::UtcNow.ToString('o')
        $manifestValues = [ordered]@{
            Product             = 'GRAVEL'
            Edition             = 'network-postgresql'
            ManifestVersion     = '2'
            Status              = 'complete'
            BackupId            = (Split-Path -Leaf $backupDirectory)
            Created             = $createdUtc
            Version             = $version
            PostgreSQLVersion   = $postgresqlVersion
            DatabaseHost        = $databaseHost
            DatabasePort        = [string]$network.database_port
            DatabaseName        = [string]$network.database_name
            Database            = "${databaseHost}:$($network.database_port)/$($network.database_name)"
            DatabaseDump        = 'gravel-postgres.dump'
            DumpSizeBytes       = [string]$dumpSize
            DumpSha256          = $dumpHash
            EnvSha256           = $envHash
            NetworkConfigSha256 = $networkHash
            SecretSha256        = $secretHash
            StorageFiles        = [string]$storageFileCount
            Contents            = '.env, network.json, postgres-password.xml, gravel-postgres.dump, Storage'
        }
        [void](Write-GravelBackupManifest -BackupDirectory $backupDirectory -Values $manifestValues)
        [void](Protect-GravelBackupAcl $backupDirectory)
        [void](Assert-GravelBackupAcl $backupDirectory)
        [void](Assert-GravelBackupSet -BackupDirectory $backupDirectory -PgRestorePath $PgRestorePath -RequirePgRestore)

        Write-GravelBackupLog -DataRoot $DataRoot -Message "Backup completed and verified: $backupDirectory (dump bytes=$dumpSize, PostgreSQL=$postgresqlVersion, version=$version)."
        Write-Host "Verified GRAVEL PostgreSQL backup created: $backupDirectory"
    } catch {
        if ($backupDirectory -and (Test-Path -LiteralPath $backupDirectory)) {
            Remove-Item -LiteralPath $backupDirectory -Recurse -Force -ErrorAction SilentlyContinue
        }
        Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Backup failed: $($_.Exception.Message)"
        throw
    } finally {
        Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
        if ($passwordPointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer)
            $passwordPointer = [IntPtr]::Zero
        }
        if ($networkStopped) {
            try {
                & (Join-Path $PSScriptRoot 'Start-GravelNetwork.ps1') -AppRoot $AppRoot -DataRoot $DataRoot
            } catch {
                Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Backup finished but the web stack did not restart: $($_.Exception.Message)"
                throw
            }
        }
    }

    foreach ($destination in $destinationRoots) {
        try {
            $copyTarget = Copy-GravelBackupToRoot -BackupDirectory $backupDirectory -DestinationRoot $destination.Path -Label $destination.Label -PgRestorePath $PgRestorePath
            Write-GravelBackupLog -DataRoot $DataRoot -Message "$($destination.Label) copy verified: $copyTarget"
            Write-Host "$($destination.Label) copy verified: $copyTarget"
        } catch {
            Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "$($destination.Label) copy failed. The local verified backup is still available: $($_.Exception.Message)"
            Write-Warning "$($destination.Label) copy failed. The local verified backup is still available: $($_.Exception.Message)"
        }
    }

    if (-not $NoRetention) {
        $retentionRoots = @([pscustomobject]@{ Label = 'Local backup root'; Path = $localBackupRoot })
        foreach ($destination in $destinationRoots) {
            if (Test-Path -LiteralPath $destination.Path -PathType Container) {
                $retentionRoots += [pscustomobject]@{ Label = $destination.Label; Path = $destination.Path }
            }
        }
        foreach ($rootEntry in $retentionRoots) {
            try {
                $retentionResult = Invoke-GravelRetention -BackupRoot $rootEntry.Path -DataRoot $DataRoot -KeepCount $policy.RetentionKeepCount -KeepDays $policy.RetentionKeepDays -KeepWeekly $policy.RetentionKeepWeekly -PgRestorePath $PgRestorePath -LockAlreadyHeld
                if (@($retentionResult.Failed).Count -gt 0) {
                    Write-Warning "Retention had $(@($retentionResult.Failed).Count) failure(s). See $DataRoot\Logs\backup.log."
                }
            } catch {
                Write-GravelBackupLog -DataRoot $DataRoot -Level ERROR -Message "Retention failed for $($rootEntry.Label): $($_.Exception.Message)"
                Write-Warning "Retention failed for $($rootEntry.Label). See $DataRoot\Logs\backup.log."
            }
        }
    }

    Write-Output $backupDirectory
} finally {
    if ($backupLock) {
        Exit-GravelBackupLock $backupLock
    }
}
