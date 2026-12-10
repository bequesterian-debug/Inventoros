[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'Programs\GRAVEL'),
    [switch]$StartWhenFinished
)

$ErrorActionPreference = 'Stop'
$sourceRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))
$InstallRoot = [System.IO.Path]::GetFullPath($InstallRoot)

if ($sourceRoot.TrimEnd('\') -ieq $InstallRoot.TrimEnd('\')) {
    throw 'Run the installer from the extracted USB/download package, not from inside the installed GRAVEL folder.'
}
foreach ($required in @('artisan', 'vendor\autoload.php', 'public\build\manifest.json', 'runtime\php\php.exe', 'deployment\windows\Start-Gravel.ps1')) {
    if (-not (Test-Path -LiteralPath (Join-Path $sourceRoot $required))) {
        throw "The GRAVEL package is incomplete: missing $required"
    }
}

$parent = Split-Path -Parent $InstallRoot
New-Item -ItemType Directory -Force -Path $parent | Out-Null

$existingStop = Join-Path $InstallRoot 'deployment\windows\Stop-Gravel.ps1'
if (Test-Path -LiteralPath $existingStop) {
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $existingStop } catch {
        throw "Could not stop the existing GRAVEL server safely: $($_.Exception.Message)"
    }
}

$dataRoot = Join-Path $env:LOCALAPPDATA 'GRAVEL'
$existingEnv = Join-Path $dataRoot '.env'
$existingDatabase = Join-Path (Join-Path $dataRoot 'Data') 'gravel.sqlite'
if (Test-Path -LiteralPath $existingEnv) {
    $installedMarker = Select-String -Path $existingEnv -Pattern '^INVENTOROS_INSTALLED="true"
$robocopy = Get-Command robocopy.exe -ErrorAction Stop
& $robocopy.Source $sourceRoot $InstallRoot /MIR /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' /XF '.env' 'database.sqlite' 'gravel.sqlite'
$copyCode = $LASTEXITCODE
if ($copyCode -ge 8) { throw "GRAVEL file copy failed with robocopy exit code $copyCode." }

$startScript = Join-Path $InstallRoot 'deployment\windows\Start-Gravel.ps1'
$stopScript = Join-Path $InstallRoot 'deployment\windows\Stop-Gravel.ps1'
$backupScript = Join-Path $InstallRoot 'deployment\windows\Backup-Gravel.ps1'
$restoreScript = Join-Path $InstallRoot 'deployment\windows\Restore-Gravel.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$programs = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$desktop = [Environment]::GetFolderPath('Desktop')
New-Item -ItemType Directory -Force -Path $programs | Out-Null

$shell = New-Object -ComObject WScript.Shell
function New-GravelShortcut([string]$Path, [string]$Script, [string]$Label) {
    $shortcut = $shell.CreateShortcut($Path)
    $shortcut.TargetPath = $powershell
    $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $Script + '"'
    $shortcut.WorkingDirectory = $InstallRoot
    $shortcut.Description = $Label
    $shortcut.Save()
}
New-GravelShortcut (Join-Path $programs 'GRAVEL.lnk') $startScript 'Start GRAVEL inventory management'
New-GravelShortcut (Join-Path $programs 'Backup GRAVEL.lnk') $backupScript 'Create a verified local GRAVEL data backup'
New-GravelShortcut (Join-Path $programs 'Stop GRAVEL.lnk') $stopScript 'Stop the GRAVEL local server'
New-GravelShortcut (Join-Path $programs 'Restore GRAVEL.lnk') $restoreScript 'Restore GRAVEL from a verified backup'
New-GravelShortcut (Join-Path $desktop 'GRAVEL.lnk') $startScript 'Start GRAVEL inventory management'

Write-Host "GRAVEL installed to $InstallRoot"
Write-Host "Business data remains separate under $env:LOCALAPPDATA\GRAVEL"
if ($StartWhenFinished) {
    & $startScript -AppRoot $InstallRoot
}
 -Quiet
    if ($installedMarker -and -not (Test-Path -LiteralPath $existingDatabase)) {
        throw 'The existing GRAVEL installation is marked installed but its database is missing. No application files were replaced.'
    }
    if (Test-Path -LiteralPath $existingDatabase) {
        $backupScript = Join-Path $InstallRoot 'deployment\windows\Backup-Gravel.ps1'
        if (-not (Test-Path -LiteralPath $backupScript)) {
            throw 'The current installation has no verified backup tool. Refusing to replace application files.'
        }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $backupScript -AppRoot $InstallRoot -DataRoot $dataRoot
        if ($LASTEXITCODE -ne 0) { throw 'The pre-update data backup failed. The existing application was not replaced.' }
    }
}

New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
$robocopy = Get-Command robocopy.exe -ErrorAction Stop
& $robocopy.Source $sourceRoot $InstallRoot /MIR /R:2 /W:1 /XD '.git' 'node_modules' 'tests' 'e2e' /XF '.env' 'database.sqlite' 'gravel.sqlite'
$copyCode = $LASTEXITCODE
if ($copyCode -ge 8) { throw "GRAVEL file copy failed with robocopy exit code $copyCode." }

$startScript = Join-Path $InstallRoot 'deployment\windows\Start-Gravel.ps1'
$stopScript = Join-Path $InstallRoot 'deployment\windows\Stop-Gravel.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$programs = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$desktop = [Environment]::GetFolderPath('Desktop')
New-Item -ItemType Directory -Force -Path $programs | Out-Null

$shell = New-Object -ComObject WScript.Shell
function New-GravelShortcut([string]$Path, [string]$Script, [string]$Label) {
    $shortcut = $shell.CreateShortcut($Path)
    $shortcut.TargetPath = $powershell
    $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $Script + '"'
    $shortcut.WorkingDirectory = $InstallRoot
    $shortcut.Description = $Label
    $shortcut.Save()
}
New-GravelShortcut (Join-Path $programs 'GRAVEL.lnk') $startScript 'Start GRAVEL inventory management'
New-GravelShortcut (Join-Path $programs 'Stop GRAVEL.lnk') $stopScript 'Stop the GRAVEL local server'
New-GravelShortcut (Join-Path $desktop 'GRAVEL.lnk') $startScript 'Start GRAVEL inventory management'

Write-Host "GRAVEL installed to $InstallRoot"
Write-Host "Business data remains separate under $env:LOCALAPPDATA\GRAVEL"
if ($StartWhenFinished) {
    & $startScript -AppRoot $InstallRoot
}
