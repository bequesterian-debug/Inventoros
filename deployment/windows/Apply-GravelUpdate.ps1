[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$ManifestPath,
    [Parameter(Mandatory = $true)]
    [string]$SignaturePath,
    [Parameter(Mandatory = $true)]
    [string]$PackagePath,
    [ValidateSet('offline', 'network')]
    [string]$Edition = 'offline',
    [string]$InstallRoot,
    [string]$DataRoot,
    [string]$PublicKeyBase64 = $env:GRAVEL_UPDATE_PUBLIC_KEY,
    [switch]$NoShortcuts
)

<#
Safe, signed GRAVEL update applier with mandatory backup and automatic rollback.

Safety guarantees:
1. Refuses to run unless an official Ed25519 public key is explicitly configured.
2. Verifies manifest signature, edition, semver monotonicity (no downgrades/replays),
   SHA-256 package checksum, and ZIP archive safety via `php artisan gravel:update-verify`.
3. Extracts to an isolated staging directory outside InstallRoot and DataRoot.
4. Stops GRAVEL cleanly, backs up business data AND current application version.
5. Applies update via Install-Gravel.ps1 (offline) or safe mirror + migrate (network).
6. Rolls back application files AND data backup automatically if any step fails.
#>

$ErrorActionPreference = 'Stop'

if (-not $InstallRoot) {
    $InstallRoot = if ($Edition -eq 'network') {
        Join-Path $env:ProgramFiles 'GRAVEL\Network'
    } else {
        Join-Path $env:LOCALAPPDATA 'Programs\GRAVEL'
    }
}
if (-not $DataRoot) {
    $DataRoot = if ($Edition -eq 'network') {
        Join-Path $env:ProgramData 'GRAVEL\Network'
    } else {
        Join-Path $env:LOCALAPPDATA 'GRAVEL'
    }
}

$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$ManifestPath = [System.IO.Path]::GetFullPath($ManifestPath)
$SignaturePath = [System.IO.Path]::GetFullPath($SignaturePath)
$PackagePath = [System.IO.Path]::GetFullPath($PackagePath)

if (-not $PublicKeyBase64 -or [string]::IsNullOrWhiteSpace($PublicKeyBase64)) {
    throw 'GRAVEL_UPDATE_PUBLIC_KEY is not configured. Updates are refused until an official Ed25519 signing key is pinned.'
}

$phpPath = Join-Path $InstallRoot 'runtime\php\php.exe'
$artisanPath = Join-Path $InstallRoot 'artisan'
if (-not (Test-Path -LiteralPath $phpPath) -or -not (Test-Path -LiteralPath $artisanPath)) {
    throw "Current GRAVEL installation at '$InstallRoot' is incomplete."
}

# 1. Verify signature, edition, version monotonicity, SHA-256, and ZIP safety
$env:GRAVEL_UPDATE_PUBLIC_KEY = $PublicKeyBase64
$env:GRAVEL_EDITION = $Edition
$env:GRAVEL_OFFLINE = if ($Edition -eq 'offline') { 'true' } else { 'false' }

& $phpPath $artisanPath gravel:update-verify $ManifestPath $SignaturePath $PackagePath
if ($LASTEXITCODE -ne 0) {
    throw 'Signed update verification failed. No files or business data were modified.'
}

# 2. Extract verified package to an isolated staging directory
$stagingDir = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-update-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $stagingDir | Out-Null

try {
    Expand-Archive -LiteralPath $PackagePath -DestinationPath $stagingDir -Force

    # Locate package root (handle either flat ZIP or single top-level folder)
    $packageRoot = $stagingDir
    if (-not (Test-Path -LiteralPath (Join-Path $packageRoot 'GRAVEL_VERSION'))) {
        $children = @(Get-ChildItem -LiteralPath $stagingDir -Directory)
        if ($children.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $children[0].FullName 'GRAVEL_VERSION'))) {
            $packageRoot = $children[0].FullName
        } else {
            throw 'Verified update package does not contain GRAVEL_VERSION at expected root.'
        }
    }

    if ($Edition -eq 'offline') {
        $installer = Join-Path $packageRoot 'deployment\windows\Install-Gravel.ps1'
        if (-not (Test-Path -LiteralPath $installer)) {
            throw 'Offline update package is missing deployment\windows\Install-Gravel.ps1.'
        }
        $installerArgs = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass',
            '-File', $installer,
            '-InstallRoot', $InstallRoot,
            '-DataRoot', $DataRoot
        )
        if ($NoShortcuts) { $installerArgs += '-NoShortcuts' }
        & powershell.exe @installerArgs
        if ($LASTEXITCODE -ne 0) {
            throw 'Offline update installation failed (Install-Gravel.ps1 handles automatic rollback when a migration fails).'
        }
    } else {
        # Network edition: stop web stack, backup DB & storage, snapshot app, mirror, migrate, rollback on error
        $stopScript = Join-Path $InstallRoot 'deployment\windows\Stop-GravelNetwork.ps1'
        $backupScript = Join-Path $InstallRoot 'deployment\windows\Backup-GravelNetwork.ps1'
        $restoreScript = Join-Path $InstallRoot 'deployment\windows\Restore-GravelNetwork.ps1'
        $startScript = Join-Path $InstallRoot 'deployment\windows\Start-GravelNetwork.ps1'

        if (Test-Path -LiteralPath $stopScript) {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $stopScript -DataRoot $DataRoot
        }

        $backupOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $backupScript -AppRoot $InstallRoot -DataRoot $DataRoot
        if ($LASTEXITCODE -ne 0) {
            throw 'Pre-update PostgreSQL backup failed. Update aborted.'
        }
        $backupDir = [string]($backupOut | Where-Object { Test-Path $_ } | Select-Object -Last 1).Trim()

        $appBackupPath = Join-Path $DataRoot ('Backups\AppVersions\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        New-Item -ItemType Directory -Force -Path $appBackupPath | Out-Null
        $robocopy = (Get-Command robocopy.exe -ErrorAction Stop).Source
        & $robocopy $InstallRoot $appBackupPath /E /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' /XF '.env' | Out-Null
        if ($LASTEXITCODE -ge 8) {
            throw 'Could not snapshot previous network application files. Update aborted.'
        }

        & $robocopy $packageRoot $InstallRoot /MIR /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' /XF '.env' | Out-Null
        if ($LASTEXITCODE -ge 8) {
            & $robocopy $appBackupPath $InstallRoot /MIR /R:2 /W:1 | Out-Null
            throw 'Network update file copy failed; previous application files restored.'
        }

        & $phpPath (Join-Path $InstallRoot 'artisan') migrate --force
        if ($LASTEXITCODE -ne 0) {
            & $robocopy $appBackupPath $InstallRoot /MIR /R:2 /W:1 | Out-Null
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $restoreScript -BackupDirectory $backupDir -AppRoot $InstallRoot -DataRoot $DataRoot -Force
            throw 'Network update migration failed; rolled back previous application files and PostgreSQL backup.'
        }

        & $phpPath (Join-Path $InstallRoot 'artisan') optimize:clear | Out-Null
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $startScript -AppRoot $InstallRoot -DataRoot $DataRoot
        if ($LASTEXITCODE -ne 0) {
            & $robocopy $appBackupPath $InstallRoot /MIR /R:2 /W:1 | Out-Null
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $restoreScript -BackupDirectory $backupDir -AppRoot $InstallRoot -DataRoot $DataRoot -Force
            throw 'Network update failed health check after restart; rolled back previous application and database.'
        }
    }

    Write-Host "GRAVEL ($Edition) update verified and applied successfully."
} finally {
    Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
}
