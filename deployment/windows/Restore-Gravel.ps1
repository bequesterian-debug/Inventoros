[CmdletBinding()]
param(
    [string]$BackupDirectory,
    [string]$AppRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'),
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath($AppRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$phpPath = Join-Path $AppRoot 'runtime\php\php.exe'
if (-not (Test-Path -LiteralPath $phpPath)) { throw "GRAVEL PHP runtime not found: $phpPath" }

if ([string]::IsNullOrWhiteSpace($BackupDirectory)) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Select a verified GRAVEL backup folder (it contains BACKUP-MANIFEST.txt).'
    $dialog.ShowNewFolderButton = $false
    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $BackupDirectory = $dialog.SelectedPath
}
$BackupDirectory = [System.IO.Path]::GetFullPath($BackupDirectory)

$manifest = Join-Path $BackupDirectory 'BACKUP-MANIFEST.txt'
$backupEnv = Join-Path $BackupDirectory '.env'
$backupDatabase = Join-Path $BackupDirectory 'Data\gravel.sqlite'
$backupStorage = Join-Path $BackupDirectory 'Storage'
foreach ($required in @($manifest, $backupEnv, $backupDatabase, $backupStorage)) {
    if (-not (Test-Path -LiteralPath $required)) { throw "The selected backup is incomplete: missing $required" }
}
if (-not (Select-String -Path $manifest -Pattern '^Product=GRAVEL
    $confirmation = Read-Host "This replaces the current GRAVEL database, environment key, and uploaded files. Type RESTORE to continue"
    if ($confirmation -cne 'RESTORE') {
        Write-Host 'Restore cancelled. No files were changed.'
        return
    }
}

$databasePath = Join-Path (Join-Path $DataRoot 'Data') 'gravel.sqlite'
$envFile = Join-Path $DataRoot '.env'
$storagePath = Join-Path $DataRoot 'Storage'
$pidFile = Join-Path $DataRoot 'server.pid'
$wasRunning = $false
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

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$stageDatabase = Join-Path (Split-Path -Parent $databasePath) "gravel.restore.$timestamp.sqlite"
$stageEnv = Join-Path $DataRoot '.env.restore'
$stageStorage = Join-Path $DataRoot 'Storage.restore'
$oldDatabase = "$databasePath.pre-restore-$timestamp"
$oldWal = "$databasePath-wal.pre-restore-$timestamp"
$oldShm = "$databasePath-shm.pre-restore-$timestamp"
$oldEnv = "$envFile.pre-restore-$timestamp"
$oldStorage = "$storagePath.pre-restore-$timestamp"
$dbSwapped = $false
$walSwapped = $false
$shmSwapped = $false
$envSwapped = $false
$storageSwapped = $false

try {
    if (Test-Path -LiteralPath $databasePath) {
        & (Join-Path $PSScriptRoot 'Backup-Gravel.ps1') -AppRoot $AppRoot -DataRoot $DataRoot
        if ($LASTEXITCODE -ne 0) { throw 'A verified safety backup of the current GRAVEL data could not be created.' }
    }

    $restoreCode = '$source = new SQLite3($argv[1], SQLITE3_OPEN_READONLY); $target = new SQLite3($argv[2]); $ok = $source->backup($target); $target->close(); $source->close(); if (!$ok) { fwrite(STDERR, "SQLite restore staging failed.".PHP_EOL); exit(3); } $check = new SQLite3($argv[2], SQLITE3_OPEN_READONLY); $result = $check->querySingle("PRAGMA integrity_check"); $check->close(); if ($result !== "ok") { fwrite(STDERR, "Restored database integrity check failed: ".$result.PHP_EOL); exit(4); }'
    & $phpPath -r $restoreCode $backupDatabase $stageDatabase
    if ($LASTEXITCODE -ne 0) { throw 'The backup database failed verification; the live data was not replaced.' }

    Copy-Item -LiteralPath $backupEnv -Destination $stageEnv -Force
    if (Test-Path -LiteralPath $stageStorage) { Remove-Item -LiteralPath $stageStorage -Recurse -Force }
    Copy-Item -LiteralPath $backupStorage -Destination $stageStorage -Recurse -Force

    if (Test-Path -LiteralPath "$databasePath-wal") {
        Move-Item -LiteralPath "$databasePath-wal" -Destination $oldWal
        $walSwapped = $true
    }
    if (Test-Path -LiteralPath "$databasePath-shm") {
        Move-Item -LiteralPath "$databasePath-shm" -Destination $oldShm
        $shmSwapped = $true
    }
    if (Test-Path -LiteralPath $databasePath) { Move-Item -LiteralPath $databasePath -Destination $oldDatabase }
    Move-Item -LiteralPath $stageDatabase -Destination $databasePath
    $dbSwapped = $true

    if (Test-Path -LiteralPath $envFile) { Move-Item -LiteralPath $envFile -Destination $oldEnv }
    Move-Item -LiteralPath $stageEnv -Destination $envFile
    $envSwapped = $true

    if (Test-Path -LiteralPath $storagePath) { Move-Item -LiteralPath $storagePath -Destination $oldStorage }
    Move-Item -LiteralPath $stageStorage -Destination $storagePath
    $storageSwapped = $true

    Write-Host "GRAVEL data restored from $BackupDirectory"
    Write-Host "Pre-restore files were preserved with the suffix .pre-restore-$timestamp"
} catch {
    if ($storageSwapped -and (Test-Path -LiteralPath $storagePath)) { Remove-Item -LiteralPath $storagePath -Recurse -Force }
    if (Test-Path -LiteralPath $oldStorage) { Move-Item -LiteralPath $oldStorage -Destination $storagePath }
    if ($envSwapped -and (Test-Path -LiteralPath $envFile)) { Remove-Item -LiteralPath $envFile -Force }
    if (Test-Path -LiteralPath $oldEnv) { Move-Item -LiteralPath $oldEnv -Destination $envFile }
    if ($dbSwapped -and (Test-Path -LiteralPath $databasePath)) { Remove-Item -LiteralPath $databasePath -Force }
    if (Test-Path -LiteralPath $oldDatabase) { Move-Item -LiteralPath $oldDatabase -Destination $databasePath }
    if ($walSwapped -and (Test-Path -LiteralPath "$databasePath-wal")) { Remove-Item -LiteralPath "$databasePath-wal" -Force }
    if (Test-Path -LiteralPath $oldWal) { Move-Item -LiteralPath $oldWal -Destination "$databasePath-wal" }
    if ($shmSwapped -and (Test-Path -LiteralPath "$databasePath-shm")) { Remove-Item -LiteralPath "$databasePath-shm" -Force }
    if (Test-Path -LiteralPath $oldShm) { Move-Item -LiteralPath $oldShm -Destination "$databasePath-shm" }
    throw
} finally {
    Remove-Item -LiteralPath $stageDatabase -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stageEnv -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stageStorage -Recurse -Force -ErrorAction SilentlyContinue
    if ($wasRunning) {
        & (Join-Path $PSScriptRoot 'Start-Gravel.ps1') -AppRoot $AppRoot -DataRoot $DataRoot -NoBrowser
    }
}
 -Quiet)) {
    throw 'The selected folder is not a GRAVEL backup.'
}
$versionFile = Join-Path $AppRoot 'GRAVEL_VERSION'
$currentVersion = if (Test-Path -LiteralPath $versionFile) { (Get-Content -LiteralPath $versionFile -Raw).Trim() } else { 'unknown' }
$backupVersionLine = Select-String -Path $manifest -Pattern '^Version=' | Select-Object -First 1
$backupVersion = if ($backupVersionLine) { $backupVersionLine.Line.Substring(8).Trim() } else { 'unknown' }
if ($currentVersion -ne $backupVersion) {
    throw "Backup version $backupVersion does not match installed GRAVEL version $currentVersion. Restore using the matching application version to avoid a schema mismatch."
}
if (-not $Force) {
    $confirmation = Read-Host "This replaces the current GRAVEL database, environment key, and uploaded files. Type RESTORE to continue"
    if ($confirmation -cne 'RESTORE') {
        Write-Host 'Restore cancelled. No files were changed.'
        return
    }
}

$databasePath = Join-Path (Join-Path $DataRoot 'Data') 'gravel.sqlite'
$envFile = Join-Path $DataRoot '.env'
$storagePath = Join-Path $DataRoot 'Storage'
$pidFile = Join-Path $DataRoot 'server.pid'
$wasRunning = $false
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

$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$stageDatabase = Join-Path (Split-Path -Parent $databasePath) "gravel.restore.$timestamp.sqlite"
$stageEnv = Join-Path $DataRoot '.env.restore'
$stageStorage = Join-Path $DataRoot 'Storage.restore'
$oldDatabase = "$databasePath.pre-restore-$timestamp"
$oldWal = "$databasePath-wal.pre-restore-$timestamp"
$oldShm = "$databasePath-shm.pre-restore-$timestamp"
$oldEnv = "$envFile.pre-restore-$timestamp"
$oldStorage = "$storagePath.pre-restore-$timestamp"
$dbSwapped = $false
$walSwapped = $false
$shmSwapped = $false
$envSwapped = $false
$storageSwapped = $false

try {
    if (Test-Path -LiteralPath $databasePath) {
        & (Join-Path $PSScriptRoot 'Backup-Gravel.ps1') -AppRoot $AppRoot -DataRoot $DataRoot
        if ($LASTEXITCODE -ne 0) { throw 'A verified safety backup of the current GRAVEL data could not be created.' }
    }

    $restoreCode = '$source = new SQLite3($argv[1], SQLITE3_OPEN_READONLY); $target = new SQLite3($argv[2]); $ok = $source->backup($target); $target->close(); $source->close(); if (!$ok) { fwrite(STDERR, "SQLite restore staging failed.".PHP_EOL); exit(3); } $check = new SQLite3($argv[2], SQLITE3_OPEN_READONLY); $result = $check->querySingle("PRAGMA integrity_check"); $check->close(); if ($result !== "ok") { fwrite(STDERR, "Restored database integrity check failed: ".$result.PHP_EOL); exit(4); }'
    & $phpPath -r $restoreCode $backupDatabase $stageDatabase
    if ($LASTEXITCODE -ne 0) { throw 'The backup database failed verification; the live data was not replaced.' }

    Copy-Item -LiteralPath $backupEnv -Destination $stageEnv -Force
    if (Test-Path -LiteralPath $stageStorage) { Remove-Item -LiteralPath $stageStorage -Recurse -Force }
    Copy-Item -LiteralPath $backupStorage -Destination $stageStorage -Recurse -Force

    if (Test-Path -LiteralPath "$databasePath-wal") {
        Move-Item -LiteralPath "$databasePath-wal" -Destination $oldWal
        $walSwapped = $true
    }
    if (Test-Path -LiteralPath "$databasePath-shm") {
        Move-Item -LiteralPath "$databasePath-shm" -Destination $oldShm
        $shmSwapped = $true
    }
    if (Test-Path -LiteralPath $databasePath) { Move-Item -LiteralPath $databasePath -Destination $oldDatabase }
    Move-Item -LiteralPath $stageDatabase -Destination $databasePath
    $dbSwapped = $true

    if (Test-Path -LiteralPath $envFile) { Move-Item -LiteralPath $envFile -Destination $oldEnv }
    Move-Item -LiteralPath $stageEnv -Destination $envFile
    $envSwapped = $true

    if (Test-Path -LiteralPath $storagePath) { Move-Item -LiteralPath $storagePath -Destination $oldStorage }
    Move-Item -LiteralPath $stageStorage -Destination $storagePath
    $storageSwapped = $true

    Write-Host "GRAVEL data restored from $BackupDirectory"
    Write-Host "Pre-restore files were preserved with the suffix .pre-restore-$timestamp"
} catch {
    if ($storageSwapped -and (Test-Path -LiteralPath $storagePath)) { Remove-Item -LiteralPath $storagePath -Recurse -Force }
    if (Test-Path -LiteralPath $oldStorage) { Move-Item -LiteralPath $oldStorage -Destination $storagePath }
    if ($envSwapped -and (Test-Path -LiteralPath $envFile)) { Remove-Item -LiteralPath $envFile -Force }
    if (Test-Path -LiteralPath $oldEnv) { Move-Item -LiteralPath $oldEnv -Destination $envFile }
    if ($dbSwapped -and (Test-Path -LiteralPath $databasePath)) { Remove-Item -LiteralPath $databasePath -Force }
    if (Test-Path -LiteralPath $oldDatabase) { Move-Item -LiteralPath $oldDatabase -Destination $databasePath }
    if ($walSwapped -and (Test-Path -LiteralPath "$databasePath-wal")) { Remove-Item -LiteralPath "$databasePath-wal" -Force }
    if (Test-Path -LiteralPath $oldWal) { Move-Item -LiteralPath $oldWal -Destination "$databasePath-wal" }
    if ($shmSwapped -and (Test-Path -LiteralPath "$databasePath-shm")) { Remove-Item -LiteralPath "$databasePath-shm" -Force }
    if (Test-Path -LiteralPath $oldShm) { Move-Item -LiteralPath $oldShm -Destination "$databasePath-shm" }
    throw
} finally {
    Remove-Item -LiteralPath $stageDatabase -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stageEnv -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stageStorage -Recurse -Force -ErrorAction SilentlyContinue
    if ($wasRunning) {
        & (Join-Path $PSScriptRoot 'Start-Gravel.ps1') -AppRoot $AppRoot -NoBrowser
    }
}
