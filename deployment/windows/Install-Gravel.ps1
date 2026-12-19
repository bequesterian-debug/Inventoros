[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'Programs\GRAVEL'),
    [string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'),
    [switch]$StartWhenFinished,
    [switch]$NoShortcuts
)

$ErrorActionPreference = 'Stop'
$sourceRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))
$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$InstallRootPrefix = $InstallRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\') -or $DataRoot.StartsWith($InstallRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL data must be stored outside the replaceable application directory.'
}

if ($sourceRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\')) {
    throw 'Run the installer from the extracted USB/download package, not from inside the installed GRAVEL folder.'
}
foreach ($required in @(
    'artisan',
    'GRAVEL_VERSION',
    'vendor\autoload.php',
    'public\build\manifest.json',
    'runtime\php\php.exe',
    'deployment\windows\Start-Gravel.ps1',
    'deployment\windows\Backup-Gravel.ps1',
    'deployment\windows\Restore-Gravel.ps1'
)) {
    if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot $required))) {
        throw "The GRAVEL package is incomplete: missing $required"
    }
}

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $InstallRoot) | Out-Null

$existingStop = Join-Path $InstallRoot 'deployment\windows\Stop-Gravel.ps1'
if (Test-Path -LiteralPath $existingStop) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $existingStop -DataRoot $DataRoot
    if ($LASTEXITCODE -ne 0) { throw 'Could not stop the existing GRAVEL server safely.' }
}

$existingPublicStorageLink = Join-Path $InstallRoot 'public\storage'
if (Test-Path -LiteralPath $existingPublicStorageLink) {
    $storageItem = Get-Item -LiteralPath $existingPublicStorageLink -Force
    if (($storageItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
        throw "Refusing to replace a real public\storage directory during update: $existingPublicStorageLink"
    }
    $removeJunction = 'rmdir "{0}"' -f $existingPublicStorageLink
    & $env:ComSpec /c $removeJunction
    if ($LASTEXITCODE -ne 0) { throw 'Could not safely remove the existing public storage junction before update.' }
}

$existingEnv = Join-Path $dataRoot '.env'
$existingDatabase = Join-Path (Join-Path $dataRoot 'Data') 'gravel.sqlite'
$installedMarker = $false
$backupPath = $null
$appBackupPath = $null

if (Test-Path -LiteralPath $existingEnv) {
    $installedMarker = Select-String -Path $existingEnv -SimpleMatch 'INVENTOROS_INSTALLED="true"' -Quiet
    if ($installedMarker -and -not (Test-Path -LiteralPath $existingDatabase)) {
        throw 'The existing GRAVEL installation is marked installed but its database is missing. No application files were replaced.'
    }

    if (Test-Path -LiteralPath $existingDatabase) {
        $backupScript = Join-Path $InstallRoot 'deployment\windows\Backup-Gravel.ps1'
        if (-not (Test-Path -LiteralPath $backupScript)) {
            throw 'The current installation has no verified backup tool. Refusing to replace application files.'
        }

        $backupOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $backupScript -AppRoot $InstallRoot -DataRoot $DataRoot
        if ($LASTEXITCODE -ne 0) { throw 'The pre-update data backup failed. The existing application was not replaced.' }
        $backupPath = [string]($backupOutput | Select-Object -Last 1)
        $backupPath = $backupPath.Trim()
        if (-not (Test-Path -LiteralPath (Join-Path $backupPath 'BACKUP-MANIFEST.txt'))) {
            throw 'The pre-update backup did not return a verifiable backup folder. The existing application was not replaced.'
        }

        $appBackupRoot = Join-Path $dataRoot 'Backups\AppVersions'
        $appBackupPath = Join-Path $appBackupRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
        New-Item -ItemType Directory -Force -Path $appBackupPath | Out-Null
        $robocopy = Get-Command robocopy.exe -ErrorAction Stop
        & $robocopy.Source $InstallRoot $appBackupPath /E /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' /XF '.env'
        if ($LASTEXITCODE -ge 8) { throw 'Could not preserve the previous GRAVEL application files. The update was stopped.' }
    }
}

New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
$robocopy = Get-Command robocopy.exe -ErrorAction Stop
& $robocopy.Source $sourceRoot $InstallRoot /MIR /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' /XF '.env' 'database.sqlite' 'gravel.sqlite'
$copyCode = $LASTEXITCODE
if ($copyCode -ge 8) {
    if ($appBackupPath -and (Test-Path -LiteralPath $appBackupPath)) {
        & $robocopy.Source $appBackupPath $InstallRoot /MIR /R:2 /W:1
    }
    throw "GRAVEL file copy failed with robocopy exit code $copyCode. Previous application files were restored where possible."
}

if ($installedMarker) {
    # Migrations run only after the customer data and previous app have been
    # backed up. Ordinary application startup never runs schema migrations.
    $env:GRAVEL_DATA_PATH = $dataRoot
    $env:GRAVEL_OFFLINE = 'true'
    $env:APP_ENV = 'production'
    $env:APP_DEBUG = 'false'
    $env:APP_NAME = 'GRAVEL'
    $env:APP_TIMEZONE = 'Africa/Nairobi'
    $env:DEFAULT_CURRENCY = 'KES'
    $env:DB_CONNECTION = 'sqlite'
    $env:DB_DATABASE = $existingDatabase
    $env:SESSION_DRIVER = 'file'
    $env:CACHE_STORE = 'file'
    $env:QUEUE_CONNECTION = 'sync'
    $env:MAIL_MAILER = 'log'
    $env:SENTRY_LARAVEL_DSN = ''
    $env:SENTRY_DSN = ''
    $env:FILESYSTEM_DISK = 'local'

    $phpPath = Join-Path $InstallRoot 'runtime\php\php.exe'
    & $phpPath (Join-Path $InstallRoot 'artisan') migrate --force
    $migrationCode = $LASTEXITCODE
    if ($migrationCode -ne 0) {
        Write-Warning 'GRAVEL database migration failed. Restoring the previous application and verified data backup.'
        if ($appBackupPath -and (Test-Path -LiteralPath $appBackupPath)) {
            & $robocopy.Source $appBackupPath $InstallRoot /MIR /R:2 /W:1
            if ($LASTEXITCODE -ge 8) { throw 'Migration failed and the previous application files could not be restored. Keep the data backup folder safe.' }
        }
        $restoreScript = Join-Path $InstallRoot 'deployment\windows\Restore-Gravel.ps1'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $restoreScript -BackupDirectory $backupPath -AppRoot $InstallRoot -DataRoot $DataRoot -Force
        if ($LASTEXITCODE -ne 0) { throw 'Migration failed. Automatic data restore also failed; the verified backup folder has been preserved for manual recovery.' }
        throw 'GRAVEL update was rolled back because the database migration failed. The previous version and data were restored.'
    }

    & $phpPath (Join-Path $InstallRoot 'artisan') optimize:clear
    if ($LASTEXITCODE -ne 0) { Write-Warning 'GRAVEL was migrated, but application caches could not be cleared. Review the local log and clear caches before normal use.' }
}

$startScript = Join-Path $InstallRoot 'deployment\windows\Start-Gravel.ps1'
$stopScript = Join-Path $InstallRoot 'deployment\windows\Stop-Gravel.ps1'
$backupScript = Join-Path $InstallRoot 'deployment\windows\Backup-Gravel.ps1'
$restoreScript = Join-Path $InstallRoot 'deployment\windows\Restore-Gravel.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$programs = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$desktop = [Environment]::GetFolderPath('Desktop')
New-Item -ItemType Directory -Force -Path $programs | Out-Null

if (-not $NoShortcuts) {
    $shell = New-Object -ComObject WScript.Shell
    $iconPath = Join-Path $InstallRoot 'public\images\brand\gravel-icon.ico'
    function New-GravelShortcut([string]$Path, [string]$Script, [string]$Label) {
        $shortcut = $shell.CreateShortcut($Path)
        $shortcut.TargetPath = $powershell
        $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $Script + '" -DataRoot "' + $DataRoot + '"'
        $shortcut.WorkingDirectory = $InstallRoot
        $shortcut.Description = $Label
        if (Test-Path -LiteralPath $iconPath) {
            $shortcut.IconLocation = "$iconPath,0"
        }
        $shortcut.Save()
    }
    New-GravelShortcut (Join-Path $programs 'GRAVEL.lnk') $startScript 'Start GRAVEL inventory management'
    New-GravelShortcut (Join-Path $programs 'Backup GRAVEL.lnk') $backupScript 'Create a verified local GRAVEL data backup'
    New-GravelShortcut (Join-Path $programs 'Stop GRAVEL.lnk') $stopScript 'Stop the GRAVEL local server'
    New-GravelShortcut (Join-Path $programs 'Restore GRAVEL.lnk') $restoreScript 'Restore GRAVEL from a verified backup'
    New-GravelShortcut (Join-Path $desktop 'GRAVEL.lnk') $startScript 'Start GRAVEL inventory management'
}

Write-Host "GRAVEL installed to $InstallRoot"
Write-Host "Business data remains separate under $DataRoot"
if ($StartWhenFinished) {
    & $startScript -AppRoot $InstallRoot -DataRoot $DataRoot
}
