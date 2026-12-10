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

$installerScript = [System.IO.File]::ReadAllText((Join-Path $DeploymentDirectory 'Install-GRAVEL.ps1'))
foreach ($requiredMarker in @('pdo_sqlite', 'vendor\autoload.php', 'public\build\manifest.json', 'INVENTOROS_INSTALLED')) {
    if ($installerScript -notmatch [regex]::Escape($requiredMarker)) {
        throw "The Windows installer is missing required package check: $requiredMarker"
    }
}

Write-Host 'GRAVEL Windows deployment script checks passed.' -ForegroundColor Green
