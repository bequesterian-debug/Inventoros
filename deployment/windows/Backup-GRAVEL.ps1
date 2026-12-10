[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'),
    [string]$DestinationPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ApplicationPath = Join-Path $InstallRoot 'ClientApplication'
$PhpPath = Join-Path $ApplicationPath 'runtime\php\php.exe'
$PhpIniPath = Join-Path $ApplicationPath 'runtime\php\php.ini'
$BackupDirectory = Join-Path $ApplicationPath 'storage\app\backups'

if (-not (Test-Path -LiteralPath (Join-Path $ApplicationPath 'artisan') -PathType Leaf)) {
    throw 'GRAVEL is not installed at the selected InstallRoot.'
}
if (-not (Test-Path -LiteralPath $PhpPath -PathType Leaf)) {
    throw "The bundled PHP runtime is missing: $PhpPath"
}
if (-not (Test-Path -LiteralPath $PhpIniPath -PathType Leaf)) {
    throw "The bundled PHP configuration is missing: $PhpIniPath"
}

if ([string]::IsNullOrWhiteSpace($DestinationPath)) {
    $DestinationPath = Read-Host 'Enter the USB backup folder (for example E:\GRAVEL-Backups)'
}
if ([string]::IsNullOrWhiteSpace($DestinationPath)) {
    throw 'A USB backup destination is required.'
}

New-Item -ItemType Directory -Force -Path $DestinationPath | Out-Null
$DestinationPath = (Resolve-Path -LiteralPath $DestinationPath).Path
$resolvedApplicationPath = [System.IO.Path]::GetFullPath($ApplicationPath)
if ($DestinationPath.StartsWith($resolvedApplicationPath, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'Choose a backup destination outside the GRAVEL application folder.'
}

$startedAt = Get-Date
Push-Location $ApplicationPath
try {
    $backupOutput = & $PhpPath -c $PhpIniPath artisan app:update --backup --no-interaction 2>&1
    $backupExitCode = $LASTEXITCODE
}
finally {
    Pop-Location
}
$backupOutput | ForEach-Object { Write-Host $_ }
if ($backupExitCode -ne 0) {
    throw "GRAVEL could not create a backup (exit code $backupExitCode)."
}

$sourceBackup = Get-ChildItem -LiteralPath $BackupDirectory -Filter 'backup_*.zip' -File |
    Where-Object { $_.LastWriteTime -ge $startedAt.AddSeconds(-2) } |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

if ($null -eq $sourceBackup) {
    throw "The backup command succeeded but no new archive was found in $BackupDirectory."
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Test-GravelBackupArchive {
    param(
        [Parameter(Mandatory = $true)][string]$ArchivePath,
        [Parameter(Mandatory = $true)][string]$PhpExecutable,
        [Parameter(Mandatory = $true)][string]$PhpIniPath
    )

    $temporaryDatabase = Join-Path $env:TEMP ("gravel-backup-check-" + [guid]::NewGuid().ToString('N') + '.sqlite')
    try {
        $archive = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
        try {
            $manifestEntry = $archive.GetEntry('backup-manifest.json')
            if ($null -eq $manifestEntry) {
                throw 'Backup archive is missing backup-manifest.json.'
            }

            $reader = [System.IO.StreamReader]::new($manifestEntry.Open())
            try {
                $manifest = ConvertFrom-Json -InputObject $reader.ReadToEnd()
            }
            finally {
                $reader.Dispose()
            }

            if ($manifest.format -ne 1 -or $null -eq $manifest.database) {
                throw 'Backup manifest is unsupported or does not contain a database snapshot.'
            }
            if ($manifest.database.driver -ne 'sqlite' -or $manifest.database.method -ne 'sqlite-snapshot') {
                throw "The backup database method is not a verifiable SQLite snapshot: $($manifest.database.method)"
            }

            $databaseEntry = $archive.GetEntry([string]$manifest.database.file)
            if ($null -eq $databaseEntry -or $databaseEntry.Length -le 0) {
                throw 'Backup archive is missing its SQLite database snapshot.'
            }

            $inputStream = $databaseEntry.Open()
            $outputStream = [System.IO.File]::Create($temporaryDatabase)
            try {
                $inputStream.CopyTo($outputStream)
            }
            finally {
                $outputStream.Dispose()
                $inputStream.Dispose()
            }
        }
        finally {
            $archive.Dispose()
        }

        $verifyCode = '$pdo = new PDO("sqlite:".$argv[1]); $pdo->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION); $integrity = $pdo->query("PRAGMA integrity_check")->fetchColumn(); if ($integrity !== "ok") { fwrite(STDERR, "SQLite integrity_check failed: ".$integrity.PHP_EOL); exit(2); } $violations = $pdo->query("PRAGMA foreign_key_check")->fetchAll(PDO::FETCH_ASSOC); if (count($violations) > 0) { fwrite(STDERR, "SQLite foreign_key_check found violations".PHP_EOL); exit(3); } echo "ok";'
        $verificationOutput = & $PhpExecutable -c $PhpIniPath -r $verifyCode $temporaryDatabase
        if ($LASTEXITCODE -ne 0 -or ($verificationOutput -join '').Trim() -ne 'ok') {
            throw "SQLite verification failed for backup archive: $ArchivePath"
        }

        return $manifest
    }
    finally {
        Remove-Item -LiteralPath $temporaryDatabase -Force -ErrorAction SilentlyContinue
    }
}

Write-Host 'Verifying the local backup archive...'
$manifest = Test-GravelBackupArchive -ArchivePath $sourceBackup.FullName -PhpExecutable $PhpPath -PhpIniPath $PhpIniPath

$destinationName = 'GRAVEL_backup_{0}.zip' -f (Get-Date -Format 'yyyyMMdd_HHmmss')
$destinationFile = Join-Path $DestinationPath $destinationName
if (Test-Path -LiteralPath $destinationFile) {
    throw "Refusing to overwrite an existing backup: $destinationFile"
}

Copy-Item -LiteralPath $sourceBackup.FullName -Destination $destinationFile
$sourceHash = (Get-FileHash -LiteralPath $sourceBackup.FullName -Algorithm SHA256).Hash
$destinationHash = (Get-FileHash -LiteralPath $destinationFile -Algorithm SHA256).Hash
if ($sourceHash -ne $destinationHash) {
    Remove-Item -LiteralPath $destinationFile -Force -ErrorAction SilentlyContinue
    throw 'The USB copy does not match the original backup (SHA-256 mismatch).'
}

# Verify the copied archive itself, not just the source file.
$null = Test-GravelBackupArchive -ArchivePath $destinationFile -PhpExecutable $PhpPath -PhpIniPath $PhpIniPath

Write-Host ''
Write-Host 'GRAVEL backup copied and verified successfully.' -ForegroundColor Green
Write-Host "USB backup: $destinationFile"
Write-Host "SHA-256: $destinationHash"
Write-Host "Database snapshot: $($manifest.database.method)"
Write-Host 'Keep the USB drive safely and make a second copy for important business data.'
