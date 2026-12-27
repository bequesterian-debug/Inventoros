[CmdletBinding()]
param(
    [ValidateSet('offline', 'network')]
    [string]$Edition = 'offline',
    [string]$InstallRoot,
    [string]$DataRoot,
    [switch]$NoShortcuts,
    [switch]$Force
)

<#
Safe GRAVEL uninstaller for both Standalone (SQLite) and Network (PostgreSQL) editions.
Removes ONLY application files, junctions, and shortcuts.
Business data (database, archived receipts, backups, .env, secrets) under $DataRoot is NEVER deleted.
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
$InstallRootPrefix = $InstallRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\') -or $DataRoot.StartsWith($InstallRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to uninstall: DataRoot ($DataRoot) is inside InstallRoot ($InstallRoot)."
}

if (-not $Force) {
    $confirm = Read-Host "This removes GRAVEL ($Edition) application files from '$InstallRoot'. Business data under '$DataRoot' will be PRESERVED. Type UNINSTALL to continue"
    if ($confirm -cne 'UNINSTALL') {
        Write-Host 'Uninstall cancelled. No changes were made.'
        return
    }
}

# 1. Stop running server cleanly
$stopScriptName = if ($Edition -eq 'network') { 'Stop-GravelNetwork.ps1' } else { 'Stop-Gravel.ps1' }
$stopScript = Join-Path $InstallRoot "deployment\windows\$stopScriptName"
if (Test-Path -LiteralPath $stopScript) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $stopScript -DataRoot $DataRoot -AppRoot $InstallRoot
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Stop script returned exit code $LASTEXITCODE; continuing check."
    }
}

# 2. Remove public\storage junction safely (never follow into DataRoot)
$publicStorageLink = Join-Path $InstallRoot 'public\storage'
if (Test-Path -LiteralPath $publicStorageLink) {
    $storageItem = Get-Item -LiteralPath $publicStorageLink -Force
    if (($storageItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        & $env:ComSpec /c ('rmdir "{0}"' -f $publicStorageLink)
        if ($LASTEXITCODE -ne 0) {
            throw "Could not safely remove public\storage junction: $publicStorageLink"
        }
    }
}

# 3. Remove Windows shortcuts created by the installer
if (-not $NoShortcuts) {
    $programs = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shortcuts = @(
        (Join-Path $programs 'GRAVEL.lnk'),
        (Join-Path $programs 'Backup GRAVEL.lnk'),
        (Join-Path $programs 'Stop GRAVEL.lnk'),
        (Join-Path $programs 'Restore GRAVEL.lnk'),
        (Join-Path $desktop 'GRAVEL.lnk')
    )
    foreach ($shortcut in $shortcuts) {
        if (Test-Path -LiteralPath $shortcut) {
            Remove-Item -LiteralPath $shortcut -Force -ErrorAction SilentlyContinue
        }
    }
}

# 4. Remove application files ONLY (never touch DataRoot)
if (Test-Path -LiteralPath $InstallRoot) {
    Remove-Item -LiteralPath $InstallRoot -Recurse -Force
    Write-Host "Removed GRAVEL ($Edition) application files from: $InstallRoot"
} else {
    Write-Host "InstallRoot not found (already removed): $InstallRoot"
}

Write-Host "Business data preserved untouched under: $DataRoot"
