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
foreach ($required in @($networkConfigPath, $envFile, (Join-Path $DataRoot 'Secrets\postgres-password.xml'))) {
    if (-not (Test-Path -LiteralPath $required)) { throw "GRAVEL network profile is incomplete: missing $required" }
}

$network = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
$pgDumpCommand = Get-Command pg_dump.exe -ErrorAction SilentlyContinue
$pgRestoreCommand = Get-Command pg_restore.exe -ErrorAction SilentlyContinue
if (-not $PgDumpPath -and $pgDumpCommand) { $PgDumpPath = $pgDumpCommand.Source }
if (-not $PgRestorePath -and $pgRestoreCommand) { $PgRestorePath = $pgRestoreCommand.Source }
if (-not $PgDumpPath -or -not (Test-Path -LiteralPath $PgDumpPath)) { throw 'pg_dump.exe was not found. Pass -PgDumpPath from the central PostgreSQL installation.' }
if (-not $PgRestorePath -or -not (Test-Path -LiteralPath $PgRestorePath)) { throw 'pg_restore.exe was not found. Pass -PgRestorePath from the central PostgreSQL installation.' }

$wasRunning = $false
$pidFile = Join-Path $DataRoot 'server.pid'
if (Test-Path -LiteralPath $pidFile) {
    [int]$serverPid = 0
    if ([int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$serverPid) -and (Get-Process -Id $serverPid -ErrorAction SilentlyContinue)) {
        $wasRunning = $true
    }
}
if ($wasRunning) {
    & (Join-Path $PSScriptRoot 'Stop-Gravel.ps1') -DataRoot $DataRoot
}

$password = Import-Clixml -LiteralPath (Join-Path $DataRoot 'Secrets\postgres-password.xml')
$passwordPointer = [IntPtr]::Zero
$backupDirectory = $null
try {
    $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
    $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)

    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backupDirectory = Join-Path (Join-Path $DataRoot 'Backups') $timestamp
    New-Item -ItemType Directory -Force -Path $backupDirectory | Out-Null

    Copy-Item -LiteralPath $envFile -Destination (Join-Path $backupDirectory '.env')
    Copy-Item -LiteralPath $networkConfigPath -Destination (Join-Path $backupDirectory 'network.json')
    Copy-Item -LiteralPath (Join-Path $DataRoot 'Secrets\postgres-password.xml') -Destination (Join-Path $backupDirectory 'postgres-password.xml')
    $storage = Join-Path $DataRoot 'Storage'
    if (Test-Path -LiteralPath $storage) {
        Copy-Item -LiteralPath $storage -Destination $backupDirectory -Recurse -Force
    }

    $dumpFile = Join-Path $backupDirectory 'gravel-postgres.dump'
    & $PgDumpPath --host ([string]$network.database_host) --port ([string]$network.database_port) --username ([string]$network.database_user) --dbname ([string]$network.database_name) --format=custom --no-owner --no-acl --file $dumpFile --no-password
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $dumpFile)) { throw 'pg_dump failed; the network backup was not accepted.' }

    & $PgRestorePath --list $dumpFile | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'pg_restore could not read the database dump; the network backup was not accepted.' }

    $hash = (Get-FileHash -LiteralPath $dumpFile -Algorithm SHA256).Hash
    $versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
    if (-not (Test-Path -LiteralPath $versionFile)) { $versionFile = Join-Path $AppRoot 'VERSION' }
    $version = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
    $manifest = @(
        'Product=GRAVEL'
        'Edition=network-postgresql'
        "Version=$version"
        "Created=$([DateTimeOffset]::Now.ToString('o'))"
        "Database=$($network.database_host):$($network.database_port)/$($network.database_name)"
        "DatabaseDump=gravel-postgres.dump; SHA256=$hash; pg_restore --list passed"
        'Contents=.env, network.json, encrypted PostgreSQL password, PostgreSQL custom dump, Storage'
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
