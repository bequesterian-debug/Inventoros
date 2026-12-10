[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$PackageArchive,

    [Parameter(Mandatory = $true)]
    [string]$SmokeRoot
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$PackageArchive = (Resolve-Path -LiteralPath $PackageArchive).Path
$ExtractRoot = Join-Path $env:TEMP ('GRAVEL-smoke-package-' + [guid]::NewGuid().ToString('N'))
$PackageRoot = $ExtractRoot
$ApplicationRoot = Join-Path $SmokeRoot 'ClientApplication'
$PidPath = Join-Path $ApplicationRoot 'storage\app\gravel-server.pid'
$BaseUrl = 'http://127.0.0.1:8765'
$serverStarted = $false

try {
    if (Test-Path -LiteralPath $SmokeRoot) {
        Remove-Item -LiteralPath $SmokeRoot -Recurse -Force
    }

    New-Item -ItemType Directory -Force -Path $ExtractRoot | Out-Null
    Expand-Archive -LiteralPath $PackageArchive -DestinationPath $ExtractRoot -Force

    if (-not (Test-Path -LiteralPath (Join-Path $PackageRoot '.env.example') -PathType Leaf)) {
        throw 'The package is missing the documented environment template.'
    }
    foreach ($secretFile in @('.env', '.env.testing', '.env.local', '.env.production', '.env.staging')) {
        if (Test-Path -LiteralPath (Join-Path $PackageRoot $secretFile) -PathType Leaf) {
            throw "The package unexpectedly contains an environment-specific file: $secretFile"
        }
    }

    foreach ($required in @(
        (Join-Path $PackageRoot 'GRAVEL-PACKAGE.json'),
        (Join-Path $PackageRoot 'vendor\autoload.php'),
        (Join-Path $PackageRoot 'public\build\manifest.json'),
        (Join-Path $PackageRoot 'runtime\php\php.exe'),
        (Join-Path $PackageRoot 'runtime\php\php.ini'),
        (Join-Path $PackageRoot 'deployment\windows\Install-GRAVEL.ps1'),
        (Join-Path $PackageRoot 'deployment\windows\Start-GRAVEL.ps1'),
        (Join-Path $PackageRoot 'deployment\windows\Stop-GRAVEL.ps1'),
        (Join-Path $PackageRoot 'deployment\windows\Backup-GRAVEL.ps1')
    )) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "Extracted package is missing required file: $required"
        }
    }

    $installerPath = Join-Path $PackageRoot 'deployment\windows\Install-GRAVEL.ps1'

    # A non-empty database without its original .env/APP_KEY must be refused
    # before the installer copies or changes application files.
    $unsafeRoot = Join-Path $env:TEMP ('GRAVEL-unsafe-reinstall-' + [guid]::NewGuid().ToString('N'))
    $unsafeData = Join-Path $unsafeRoot 'Data'
    New-Item -ItemType Directory -Force -Path $unsafeData | Out-Null
    $unsafeDatabase = Join-Path $unsafeData 'gravel.sqlite'
    [System.IO.File]::WriteAllText($unsafeDatabase, 'preserve-this-database')
    $unsafeInstallError = $null
    try {
        & $installerPath -InstallRoot $unsafeRoot
    }
    catch {
        $unsafeInstallError = $_.Exception.Message
    }
    if ($unsafeInstallError -notlike '*database exists without its original .env and APP_KEY*') {
        throw 'The installer did not refuse the orphaned business database for the expected safety reason.'
    }
    if ([System.IO.File]::ReadAllText($unsafeDatabase) -ne 'preserve-this-database') {
        throw 'The installer changed a database it should have refused to touch.'
    }
    if (Test-Path -LiteralPath (Join-Path $unsafeRoot 'ClientApplication')) {
        throw 'The installer copied application files before refusing the unsafe database.'
    }
    Remove-Item -LiteralPath $unsafeRoot -Recurse -Force -ErrorAction SilentlyContinue

    & $installerPath -InstallRoot $SmokeRoot

    $envPath = Join-Path $ApplicationRoot '.env'
    $databasePath = Join-Path $SmokeRoot 'Data\gravel.sqlite'
    if (-not (Test-Path -LiteralPath $envPath -PathType Leaf)) {
        throw 'The installer did not create the local environment file.'
    }
    if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf)) {
        throw 'The installer did not create the external SQLite database file.'
    }
    $tokenPath = Join-Path $ApplicationRoot 'storage\app\private\setup-token'
    if (-not (Test-Path -LiteralPath $tokenPath -PathType Leaf) -or (Get-Item -LiteralPath $tokenPath).Length -lt 40) {
        throw 'The installer did not create a strong one-time setup token.'
    }
    $initialSetupToken = [System.IO.File]::ReadAllText($tokenPath).Trim()

    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        foreach ($shortcutName in @('GRAVEL.lnk', 'GRAVEL Backup.lnk', 'Stop GRAVEL.lnk')) {
            if (-not (Test-Path -LiteralPath (Join-Path $desktopPath $shortcutName) -PathType Leaf)) {
                throw "The installer did not create the expected desktop shortcut: $shortcutName"
            }
        }
    }

    $envText = [System.IO.File]::ReadAllText($envPath)
    $initialKeyMatch = [regex]::Match($envText, '(?m)^APP_KEY=(.+)$')
    if (-not $initialKeyMatch.Success) {
        throw 'The installer did not generate an application key.'
    }
    $initialAppKey = $initialKeyMatch.Groups[1].Value

    # Re-running the installer must preserve the existing APP_KEY and database.
    & $installerPath -InstallRoot $SmokeRoot
    $reinstalledEnv = [System.IO.File]::ReadAllText($envPath)
    $reinstalledKeyMatch = [regex]::Match($reinstalledEnv, '(?m)^APP_KEY=(.+)$')
    if (-not $reinstalledKeyMatch.Success -or $reinstalledKeyMatch.Groups[1].Value -ne $initialAppKey) {
        throw 'Re-running the installer changed or lost the original APP_KEY.'
    }
    if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf)) {
        throw 'Re-running the installer lost the existing SQLite database.'
    }
    if ([System.IO.File]::ReadAllText($tokenPath).Trim() -ne $initialSetupToken) {
        throw 'Re-running the installer changed or lost the existing one-time setup token.'
    }
    $envText = $reinstalledEnv

    foreach ($requiredSetting in @(
        '(?m)^APP_KEY=base64:.+',
        '(?m)^GRAVEL_LOCAL_MODE=true\s*$',
        '(?m)^GRAVEL_SINGLE_LOCATION=true\s*$',
        '(?m)^DEFAULT_CURRENCY="KES"\s*$',
        '(?m)^DB_CONNECTION="sqlite"\s*$'
    )) {
        if ($envText -notmatch $requiredSetting) {
            throw "The installed environment is missing expected setting: $requiredSetting"
        }
    }

    $databaseForEnv = $databasePath.Replace('\', '/')
    if ($envText -notmatch [regex]::Escape($databaseForEnv)) {
        throw 'The SQLite database path is not configured to the separate client data directory.'
    }

    & (Join-Path $PackageRoot 'deployment\windows\Start-GRAVEL.ps1') -InstallRoot $SmokeRoot -NoBrowser
    $serverStarted = $true

    $health = Invoke-WebRequest -Uri "$BaseUrl/up" -UseBasicParsing -TimeoutSec 10
    if ($health.StatusCode -ne 200) {
        throw "The local GRAVEL health endpoint returned HTTP $($health.StatusCode)."
    }

    $installerPage = Invoke-WebRequest -Uri "$BaseUrl/install" -UseBasicParsing -TimeoutSec 10
    if ($installerPage.StatusCode -ne 200) {
        throw "The first-run installer page returned HTTP $($installerPage.StatusCode)."
    }

    Write-Host 'GRAVEL clean-install smoke test passed: install, safe re-install, local configuration, shortcuts, loopback startup and installer page.' -ForegroundColor Green
}
finally {
    $stopError = $null
    if ($serverStarted -or (Test-Path -LiteralPath $PidPath -PathType Leaf)) {
        try {
            & (Join-Path $PackageRoot 'deployment\windows\Stop-GRAVEL.ps1') -InstallRoot $SmokeRoot
        }
        catch {
            $stopError = $_
        }
    }

    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        foreach ($shortcutName in @('GRAVEL.lnk', 'GRAVEL Backup.lnk', 'Stop GRAVEL.lnk')) {
            Remove-Item -LiteralPath (Join-Path $desktopPath $shortcutName) -Force -ErrorAction SilentlyContinue
        }
    }

    Remove-Item -LiteralPath $ExtractRoot -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $SmokeRoot -Recurse -Force -ErrorAction SilentlyContinue

    if ($null -ne $stopError) {
        throw "The GRAVEL smoke-test server could not be stopped cleanly: $($stopError.Exception.Message)"
    }
}
