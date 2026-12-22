[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$PgDumpPath,
    [string]$PgRestorePath
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$networkConfigPath = Join-Path $DataRoot 'network.json'
$envFile = Join-Path $DataRoot '.env'
foreach ($required in @($networkConfigPath, $envFile)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "GRAVEL network profile is incomplete: missing $required"
    }
}

$network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
if ([string]$network.database_host -notmatch '^(127\.0\.0\.1|::1|localhost)$') {
    throw "PostgreSQL host must remain loopback-only (127.0.0.1 / ::1 / localhost). Got: $($network.database_host)"
}
$secretFile = if ($network.password_file) { [string]$network.password_file } else { Join-Path $DataRoot 'Secrets\postgres-password.xml' }
if (-not (Test-Path -LiteralPath $secretFile)) {
    throw "GRAVEL network profile is incomplete: missing $secretFile"
}
$backupUser = if ($network.backup_database_user) { [string]$network.backup_database_user } else { 'gravel_backup' }
$backupSecretFile = if ($network.backup_password_file) { [string]$network.backup_password_file } else { Join-Path $DataRoot 'Secrets\postgres-backup-password.xml' }
if (-not (Test-Path -LiteralPath $backupSecretFile)) {
    throw "Encrypted backup PostgreSQL credential not found: $backupSecretFile. Run Initialize-GravelPostgresRoles.ps1 to create the least-privilege backup role credential."
}
$pgDumpCommand = Get-Command pg_dump.exe -ErrorAction SilentlyContinue
$pgRestoreCommand = Get-Command pg_restore.exe -ErrorAction SilentlyContinue
if (-not $PgDumpPath -and $pgDumpCommand) { $PgDumpPath = $pgDumpCommand.Source }
if (-not $PgRestorePath -and $pgRestoreCommand) { $PgRestorePath = $pgRestoreCommand.Source }
if (-not $PgDumpPath -or -not (Test-Path -LiteralPath $PgDumpPath)) { throw 'pg_dump.exe was not found. Pass -PgDumpPath from the central PostgreSQL installation.' }
if (-not $PgRestorePath -or -not (Test-Path -LiteralPath $PgRestorePath)) { throw 'pg_restore.exe was not found. Pass -PgRestorePath from the central PostgreSQL installation.' }

$wasRunning = (Test-Path -LiteralPath (Join-Path $DataRoot 'caddy.pid')) -or (Test-Path -LiteralPath (Join-Path $DataRoot 'php-cgi.pid'))
if ($wasRunning) {
    & (Join-Path $PSScriptRoot 'Stop-GravelNetwork.ps1') -DataRoot $DataRoot
}

$password = Import-Clixml -LiteralPath $backupSecretFile
$passwordPointer = [IntPtr]::Zero
$backupDirectory = $null
try {
    $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
    $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupRoot = Join-Path $DataRoot 'Backups'
    $backupDirectory = Join-Path $backupRoot $timestamp
    $suffix = 1
    while (Test-Path -LiteralPath $backupDirectory) {
        $backupDirectory = Join-Path $backupRoot "$timestamp-$suffix"
        $suffix++
    }
    New-Item -ItemType Directory -Force -Path $backupDirectory | Out-Null

    Copy-Item -LiteralPath $envFile -Destination (Join-Path $backupDirectory '.env') -Force
    Copy-Item -LiteralPath $networkConfigPath -Destination (Join-Path $backupDirectory 'network.json') -Force
    Copy-Item -LiteralPath $secretFile -Destination (Join-Path $backupDirectory 'postgres-password.xml') -Force

    $storage = Join-Path $DataRoot 'Storage'
    if (Test-Path -LiteralPath $storage) {
        Copy-Item -LiteralPath $storage -Destination (Join-Path $backupDirectory 'Storage') -Recurse -Force
    } else {
        New-Item -ItemType Directory -Force -Path (Join-Path $backupDirectory 'Storage') | Out-Null
    }

    $dumpFile = Join-Path $backupDirectory 'gravel-postgres.dump'
    & $PgDumpPath --host ([string]$network.database_host) --port ([string]$network.database_port) --username $backupUser --dbname ([string]$network.database_name) --format=custom --no-owner --no-acl --file $dumpFile --no-password
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $dumpFile)) {
        throw 'pg_dump failed; the network backup was not accepted.'
    }

    & $PgRestorePath --list $dumpFile | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'pg_restore could not read the database dump; the network backup was not accepted.'
    }

    $dumpHash = (Get-FileHash -LiteralPath $dumpFile -Algorithm SHA256).Hash.ToLowerInvariant()
    $envHash = (Get-FileHash -LiteralPath (Join-Path $backupDirectory '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
    $networkHash = (Get-FileHash -LiteralPath (Join-Path $backupDirectory 'network.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    $secretHash = (Get-FileHash -LiteralPath (Join-Path $backupDirectory 'postgres-password.xml') -Algorithm SHA256).Hash.ToLowerInvariant()
    $storageFileCount = @(Get-ChildItem -LiteralPath (Join-Path $backupDirectory 'Storage') -Recurse -File -ErrorAction SilentlyContinue).Count

    $versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
    if (-not (Test-Path -LiteralPath $versionFile)) { $versionFile = Join-Path $AppRoot 'VERSION' }
    $version = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
    $manifest = @(
        'Product=GRAVEL'
        'Edition=network-postgresql'
        "Version=$version"
        "Created=$([DateTimeOffset]::Now.ToString('o'))"
        "Database=$($network.database_host):$($network.database_port)/$($network.database_name)"
        "DatabaseDump=gravel-postgres.dump"
        "DumpSha256=$dumpHash"
        "EnvSha256=$envHash"
        "NetworkConfigSha256=$networkHash"
        "SecretSha256=$secretHash"
        "StorageFiles=$storageFileCount"
        'Contents=.env, network.json, postgres-password.xml, gravel-postgres.dump, Storage'
    )
    [System.IO.File]::WriteAllLines((Join-Path $backupDirectory 'BACKUP-MANIFEST.txt'), $manifest, ([System.Text.UTF8Encoding]::new($false)))

    Write-Host "Verified GRAVEL PostgreSQL backup created: $backupDirectory"
    Write-Output $backupDirectory
} catch {
    if ($backupDirectory -and (Test-Path -LiteralPath $backupDirectory)) {
        Remove-Item -LiteralPath $backupDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }
    throw
} finally {
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    if ($passwordPointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer) }
    if ($wasRunning) {
        & (Join-Path $PSScriptRoot 'Start-GravelNetwork.ps1') -AppRoot $AppRoot -DataRoot $DataRoot
    }
}
