[CmdletBinding()]
param(
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'),
    [switch]$LockHeldByUpdate
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'GravelBackupCommon.ps1')
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$AppRootPrefix = $AppRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $AppRoot.TrimEnd('\') -or $DataRoot.StartsWith($AppRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL data must be stored outside the replaceable application directory.'
}

$backupLock = $null
$wasRunning = $false
$tempVerifyScript = $null
$tempBackupScript = $null

try {
    if (-not $LockHeldByUpdate) {
        Assert-GravelNoUpdateInProgress -DataRoot $DataRoot -Operation 'Backup'
        if (Test-GravelRestoreInProgress $DataRoot) {
            throw 'A GRAVEL restore is in progress. Backup aborted before changing any files.'
        }
        $backupLock = Enter-GravelBackupLock $DataRoot
        # Recheck after taking the backup lock so an update or restore cannot
        # start between the first check and lock acquisition.
        Assert-GravelNoUpdateInProgress -DataRoot $DataRoot -Operation 'Backup'
        if (Test-GravelRestoreInProgress $DataRoot) {
            throw 'A GRAVEL restore is in progress. Backup aborted before changing any files.'
        }
    }

    $phpPath = Join-Path $AppRoot 'runtime\php\php.exe'
    if (-not (Test-Path -LiteralPath $phpPath)) { throw "GRAVEL PHP runtime not found: $phpPath" }

    $databasePath = Join-Path (Join-Path $DataRoot 'Data') 'gravel.sqlite'
    $envFile = Join-Path $DataRoot '.env'
    if (-not (Test-Path -LiteralPath $envFile)) { throw "GRAVEL environment file is missing: $envFile" }
    if (-not (Test-Path -LiteralPath $databasePath)) { throw "GRAVEL database is missing: $databasePath" }

    $pidFile = Join-Path $DataRoot 'server.pid'
    if (Test-Path -LiteralPath $pidFile) {
        [int]$serverPid = 0
        if ([int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$serverPid) -and
            (Get-Process -Id $serverPid -ErrorAction SilentlyContinue)) {
            $wasRunning = $true
        }
    }
    if ($wasRunning) {
        & (Join-Path $PSScriptRoot 'Stop-Gravel.ps1') -DataRoot $DataRoot
    }

    $tempVerifyScript = Join-Path ([System.IO.Path]::GetTempPath()) ("gravel-verify-" + [guid]::NewGuid().ToString('N') + '.php')
    $tempBackupScript = Join-Path ([System.IO.Path]::GetTempPath()) ("gravel-backup-" + [guid]::NewGuid().ToString('N') + '.php')

    [System.IO.File]::WriteAllText($tempVerifyScript, @'
<?php
$db = new SQLite3($argv[1], SQLITE3_OPEN_READONLY);
$result = $db->querySingle('PRAGMA integrity_check');
$db->close();
if ($result !== 'ok') {
    fwrite(STDERR, 'SQLite integrity check failed: ' . $result . PHP_EOL);
    exit(2);
}
'@, ([System.Text.UTF8Encoding]::new($false)))
    & $phpPath $tempVerifyScript $databasePath
    if ($LASTEXITCODE -ne 0) { throw 'The live GRAVEL database failed its integrity check. No backup was accepted.' }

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

    $storageSource = Join-Path $DataRoot 'Storage'
    if (Test-Path -LiteralPath $storageSource) {
        Copy-Item -LiteralPath $storageSource -Destination (Join-Path $backupDirectory 'Storage') -Recurse -Force
    } else {
        New-Item -ItemType Directory -Force -Path (Join-Path $backupDirectory 'Storage') | Out-Null
    }

    $backupDatabase = Join-Path $backupDirectory 'Data\gravel.sqlite'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backupDatabase) | Out-Null
    [System.IO.File]::WriteAllText($tempBackupScript, @'
<?php
$source = new SQLite3($argv[1], SQLITE3_OPEN_READONLY);
$target = new SQLite3($argv[2]);
$ok = $source->backup($target);
$target->close();
$source->close();
if (!$ok) {
    fwrite(STDERR, 'SQLite online backup failed.' . PHP_EOL);
    exit(3);
}
$check = new SQLite3($argv[2], SQLITE3_OPEN_READONLY);
$result = $check->querySingle('PRAGMA integrity_check');
$check->close();
if ($result !== 'ok') {
    fwrite(STDERR, 'Backup integrity check failed: ' . $result . PHP_EOL);
    exit(4);
}
'@, ([System.Text.UTF8Encoding]::new($false)))
    & $phpPath $tempBackupScript $databasePath $backupDatabase
    if ($LASTEXITCODE -ne 0) {
        Remove-Item -LiteralPath $backupDirectory -Recurse -Force -ErrorAction SilentlyContinue
        throw 'The GRAVEL SQLite backup could not be created and verified.'
    }

    $dbHash = (Get-FileHash -LiteralPath $backupDatabase -Algorithm SHA256).Hash.ToLowerInvariant()
    $envHash = (Get-FileHash -LiteralPath (Join-Path $backupDirectory '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
    $storageFileCount = @(Get-ChildItem -LiteralPath (Join-Path $backupDirectory 'Storage') -Recurse -File -ErrorAction SilentlyContinue).Count

    $versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
    if (-not (Test-Path -LiteralPath $versionFile)) { $versionFile = Join-Path $AppRoot 'VERSION' }
    $version = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
    $manifest = @(
        'Product=GRAVEL'
        "Version=$version"
        "Created=$([DateTimeOffset]::Now.ToString('o'))"
        'Database=SQLite online backup; PRAGMA integrity_check=ok'
        "DatabaseSha256=$dbHash"
        "EnvSha256=$envHash"
        "StorageFiles=$storageFileCount"
        'Contents=.env, Data/gravel.sqlite, Storage'
    )
    [System.IO.File]::WriteAllLines((Join-Path $backupDirectory 'BACKUP-MANIFEST.txt'), $manifest, ([System.Text.UTF8Encoding]::new($false)))

    Write-Host "Verified GRAVEL data backup created: $backupDirectory"
    Write-Output $backupDirectory
} finally {
    if ($tempVerifyScript) { Remove-Item -LiteralPath $tempVerifyScript -Force -ErrorAction SilentlyContinue }
    if ($tempBackupScript) { Remove-Item -LiteralPath $tempBackupScript -Force -ErrorAction SilentlyContinue }
    if ($wasRunning) {
        & (Join-Path $PSScriptRoot 'Start-Gravel.ps1') -AppRoot $AppRoot -DataRoot $DataRoot -NoBrowser
    }
    if ($backupLock) { Exit-GravelBackupLock $backupLock }
}
