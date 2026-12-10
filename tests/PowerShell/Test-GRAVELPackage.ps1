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

    foreach ($required in @(
        (Join-Path $PackageRoot 'GRAVEL-PACKAGE.json'),
        (Join-Path $PackageRoot 'deployment\windows\Install-GRAVEL.ps1'),
        (Join-Path $PackageRoot 'deployment\windows\Start-GRAVEL.ps1'),
        (Join-Path $PackageRoot 'deployment\windows\Stop-GRAVEL.ps1')
    )) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "Extracted package is missing required file: $required"
        }
    }

    & (Join-Path $PackageRoot 'deployment\windows\Install-GRAVEL.ps1') -InstallRoot $SmokeRoot

    $envPath = Join-Path $ApplicationRoot '.env'
    $databasePath = Join-Path $SmokeRoot 'Data\gravel.sqlite'
    if (-not (Test-Path -LiteralPath $envPath -PathType Leaf)) {
        throw 'The installer did not create the local environment file.'
    }
    if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf)) {
        throw 'The installer did not create the external SQLite database file.'
    }

    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        foreach ($shortcutName in @('GRAVEL.lnk', 'GRAVEL Backup.lnk', 'Stop GRAVEL.lnk')) {
            if (-not (Test-Path -LiteralPath (Join-Path $desktopPath $shortcutName) -PathType Leaf)) {
                throw "The installer did not create the expected desktop shortcut: $shortcutName"
            }
        }
    }

    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        foreach ($shortcutName in @('GRAVEL.lnk', 'GRAVEL Backup.lnk', 'Stop GRAVEL.lnk')) {
            if (-not (Test-Path -LiteralPath (Join-Path $desktopPath $shortcutName) -PathType Leaf)) {
                throw "The installer did not create the expected desktop shortcut: $shortcutName"
            }
        }
    }

    $envText = [System.IO.File]::ReadAllText($envPath)
    $initialKeyMatch = [regex]::Match($envText, '(?m)^APP_KEY=(.+)        '(?m)^APP_KEY=base64:.+',
        '(?m)^GRAVEL_LOCAL_MODE=true\s*$',
        '(?m)^GRAVEL_SINGLE_LOCATION=true\s*$',
        '(?m)^DEFAULT_CURRENCY="KES"\s*$',
        '(?m)^DB_CONNECTION="sqlite"\s*$'
    )) {
        if ($envText -notmatch $requiredSetting) {
            throw "The installed environment is missing expected setting pattern: $requiredSetting"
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

    Write-Host 'GRAVEL clean-install smoke test: install, configuration and loopback startup passed.' -ForegroundColor Green
}
finally {
    if ($serverStarted -or (Test-Path -LiteralPath $PidPath -PathType Leaf)) {
        try {
            & (Join-Path $PackageRoot 'deployment\windows\Stop-GRAVEL.ps1') -InstallRoot $SmokeRoot
        }
        catch {
            Write-Warning "GRAVEL smoke-test cleanup could not stop the local server cleanly: $($_.Exception.Message)"
            throw
        }
    }

    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        foreach ($shortcutName in @('GRAVEL.lnk', 'GRAVEL Backup.lnk', 'Stop GRAVEL.lnk')) {
            Remove-Item -LiteralPath (Join-Path $desktopPath $shortcutName) -Force -ErrorAction SilentlyContinue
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
}
)
    if (-not $initialKeyMatch.Success) {
        throw 'The installer did not generate an application key.'
    }
    $initialAppKey = $initialKeyMatch.Groups[1].Value

    # A second install must preserve the existing database and APP_KEY.
    & (Join-Path $PackageRoot 'deployment\windows\Install-GRAVEL.ps1') -InstallRoot $SmokeRoot
    $reinstalledEnv = [System.IO.File]::ReadAllText($envPath)
    $reinstalledKeyMatch = [regex]::Match($reinstalledEnv, '(?m)^APP_KEY=(.+)        '(?m)^APP_KEY=base64:.+',
        '(?m)^GRAVEL_LOCAL_MODE=true\s*$',
        '(?m)^GRAVEL_SINGLE_LOCATION=true\s*$',
        '(?m)^DEFAULT_CURRENCY="KES"\s*$',
        '(?m)^DB_CONNECTION="sqlite"\s*$'
    )) {
        if ($envText -notmatch $requiredSetting) {
            throw "The installed environment is missing expected setting pattern: $requiredSetting"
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

    Write-Host 'GRAVEL clean-install smoke test: install, configuration and loopback startup passed.' -ForegroundColor Green
}
finally {
    if ($serverStarted -or (Test-Path -LiteralPath $PidPath -PathType Leaf)) {
        try {
            & (Join-Path $PackageRoot 'deployment\windows\Stop-GRAVEL.ps1') -InstallRoot $SmokeRoot
        }
        catch {
            Write-Warning "GRAVEL smoke-test cleanup could not stop the local server cleanly: $($_.Exception.Message)"
            throw
        }
    }

    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        foreach ($shortcutName in @('GRAVEL.lnk', 'GRAVEL Backup.lnk', 'Stop GRAVEL.lnk')) {
            Remove-Item -LiteralPath (Join-Path $desktopPath $shortcutName) -Force -ErrorAction SilentlyContinue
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
}
)
    if (-not $reinstalledKeyMatch.Success -or $reinstalledKeyMatch.Groups[1].Value -ne $initialAppKey) {
        throw 'Re-running the installer changed or lost the original APP_KEY.'
    }
    if (-not (Test-Path -LiteralPath $databasePath -PathType Leaf)) {
        throw 'Re-running the installer lost the existing SQLite database.'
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
            throw "The installed environment is missing expected setting pattern: $requiredSetting"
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

    Write-Host 'GRAVEL clean-install smoke test: install, configuration and loopback startup passed.' -ForegroundColor Green
}
finally {
    if ($serverStarted -or (Test-Path -LiteralPath $PidPath -PathType Leaf)) {
        try {
            & (Join-Path $PackageRoot 'deployment\windows\Stop-GRAVEL.ps1') -InstallRoot $SmokeRoot
        }
        catch {
            Write-Warning "GRAVEL smoke-test cleanup could not stop the local server cleanly: $($_.Exception.Message)"
            throw
        }
    }

    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        foreach ($shortcutName in @('GRAVEL.lnk', 'GRAVEL Backup.lnk', 'Stop GRAVEL.lnk')) {
            Remove-Item -LiteralPath (Join-Path $desktopPath $shortcutName) -Force -ErrorAction SilentlyContinue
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
}
