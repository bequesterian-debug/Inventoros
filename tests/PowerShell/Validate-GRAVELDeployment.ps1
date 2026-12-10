$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$DeploymentDirectory = Join-Path $RepositoryRoot 'deployment\windows'
$scripts = Get-ChildItem -LiteralPath $DeploymentDirectory -Filter '*.ps1' -File

if ($scripts.Count -lt 3) {
    throw 'Expected the GRAVEL install, start and stop PowerShell scripts.'
}

foreach ($script in $scripts) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile(
        $script.FullName,
        [ref]$tokens,
        [ref]$errors
    ) | Out-Null

    if ($errors.Count -gt 0) {
        $details = $errors | ForEach-Object { $_.ToString() }
        throw "PowerShell syntax errors in $($script.Name): $($details -join '; ')"
    }
    Write-Host "PowerShell syntax OK: $($script.Name)"
}

$startScript = [System.IO.File]::ReadAllText((Join-Path $DeploymentDirectory 'Start-GRAVEL.ps1'))
if ($startScript -notmatch '--host=127\.0\.0\.1') {
    throw 'The GRAVEL server must bind to loopback only.'
}
if ($startScript -match '--host=0\.0\.0\.0') {
    throw 'The GRAVEL server must not bind to all network interfaces.'
}
foreach ($requiredMarker in @('$PhpIniPath', "'-c'")) {
    if ($startScript -notmatch [regex]::Escape($requiredMarker)) {
        throw "The GRAVEL launcher must use its installed PHP configuration: $requiredMarker"
    }
}

$installerScript = [System.IO.File]::ReadAllText((Join-Path $DeploymentDirectory 'Install-GRAVEL.ps1'))
foreach ($requiredMarker in @('pdo_sqlite', 'vendor\autoload.php', 'public\build\manifest.json', 'INVENTOROS_INSTALLED', 'GRAVEL_SINGLE_LOCATION', 'GRAVEL-PACKAGE.json', 'extension_dir', '-c $PhpIniPath', 'WScript.Shell', 'GRAVEL Backup')) {
    if ($installerScript -notmatch [regex]::Escape($requiredMarker)) {
        throw "The Windows installer is missing required package check: $requiredMarker"
    }
}

$backupScript = [System.IO.File]::ReadAllText((Join-Path $DeploymentDirectory 'Backup-GRAVEL.ps1'))
foreach ($requiredMarker in @('backup-manifest.json', 'PRAGMA integrity_check', 'PRAGMA foreign_key_check', 'Get-FileHash', '-c $PhpIniPath')) {
    if ($backupScript -notmatch [regex]::Escape($requiredMarker)) {
        throw "The GRAVEL USB backup script is missing a verification step: $requiredMarker"
    }
}

$packageScript = [System.IO.File]::ReadAllText((Join-Path $DeploymentDirectory 'Package-GRAVEL.ps1'))
foreach ($requiredMarker in @('GRAVEL-PACKAGE.json', 'pdo_sqlite', 'public\build\manifest.json', 'SHA256', 'extension_dir = "ext"', '-d "extension_dir=$extensionDirectory"', "'.env*'", '$EnvExampleSource', "'.env.example'")) {
    if ($packageScript -notmatch [regex]::Escape($requiredMarker)) {
        throw "The GRAVEL package builder is missing a required check: $requiredMarker"
    }
}

Write-Host 'GRAVEL Windows deployment script checks passed.' -ForegroundColor Green
