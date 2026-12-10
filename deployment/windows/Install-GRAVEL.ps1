[CmdletBinding()]
param(
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$PackageRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$PhpSource = Join-Path $PackageRoot 'runtime\php\php.exe'
$VendorSource = Join-Path $PackageRoot 'vendor\autoload.php'
$ManifestSource = Join-Path $PackageRoot 'public\build\manifest.json'
$EnvExample = Join-Path $PackageRoot '.env.example'
$PackageManifestPath = Join-Path $PackageRoot 'GRAVEL-PACKAGE.json'

foreach ($required in @($PhpSource, $VendorSource, $ManifestSource, $EnvExample, $PackageManifestPath)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "GRAVEL package is incomplete. Required file is missing: $required"
    }
}

$PackageManifest = Get-Content -LiteralPath $PackageManifestPath -Raw | ConvertFrom-Json
if (
    $PackageManifest.product -ne 'GRAVEL'
    -or $PackageManifest.profile -ne 'local-single-location'
    -or [string]::IsNullOrWhiteSpace([string]$PackageManifest.version)
) {
    throw 'The selected package is not a supported GRAVEL local single-location build.'
}

$ApplicationPath = Join-Path $InstallRoot 'ClientApplication'
$DataPath = Join-Path $InstallRoot 'Data'
$DatabasePath = Join-Path $DataPath 'gravel.sqlite'
$StoragePath = Join-Path $ApplicationPath 'storage'
$PhpPath = Join-Path $ApplicationPath 'runtime\php\php.exe'
$PhpIniPath = Join-Path $ApplicationPath 'runtime\php\php.ini'
$envPath = Join-Path $ApplicationPath '.env'

New-Item -ItemType Directory -Force -Path $InstallRoot, $DataPath | Out-Null

# Do not regenerate the APP_KEY around an existing database, and do not let a
# re-install silently create an empty database when the configured one vanished.
$hasExistingConfiguration = Test-Path -LiteralPath $envPath -PathType Leaf
$hasExistingDatabase = Test-Path -LiteralPath $DatabasePath -PathType Leaf
if ($hasExistingConfiguration -and -not $hasExistingDatabase) {
    throw 'The configured GRAVEL database is missing. Restore a verified backup before reinstalling; no empty database was created.'
}
if (-not $hasExistingConfiguration -and $hasExistingDatabase -and (Get-Item -LiteralPath $DatabasePath).Length -gt 0) {
    throw 'A GRAVEL database exists without its original .env and APP_KEY. Refusing to generate a new key or risk business data.'
}

# Never mirror or delete destination files. Existing .env, storage and client
# data survive a re-run; only application files are refreshed from the package.
$copyArgs = @(
    $PackageRoot, $ApplicationPath,
    '/E', '/COPY:DAT', '/DCOPY:DAT', '/R:2', '/W:1',
    '/NFL', '/NDL', '/NJH', '/NJS', '/NP',
    '/XD', '.git', 'node_modules', 'tests', 'e2e', 'storage',
    '/XF', '.env', 'database.sqlite'
)
& robocopy.exe @copyArgs
$copyCode = $LASTEXITCODE
if ($copyCode -ge 8) {
    throw "GRAVEL application files could not be copied (robocopy exit code $copyCode)."
}

if (-not (Test-Path -LiteralPath $PhpIniPath -PathType Leaf)) {
    throw "The packaged PHP configuration is missing: $PhpIniPath"
}

$extensionDirectory = (Join-Path $ApplicationPath 'runtime\php\ext').Replace('\', '/')
$phpIniContents = [System.IO.File]::ReadAllText($PhpIniPath)
if ($phpIniContents -notmatch '(?m)^\s*extension_dir\s*=') {
    throw 'The packaged PHP configuration does not define extension_dir.'
}
$extensionSetting = 'extension_dir = "' + $extensionDirectory + '"'
$phpIniContents = [regex]::Replace(
    $phpIniContents,
    '(?m)^\s*extension_dir\s*=.*$',
    $extensionSetting
)
[System.IO.File]::WriteAllText($PhpIniPath, $phpIniContents, [System.Text.UTF8Encoding]::new($false))

$freshConfiguration = -not (Test-Path -LiteralPath $envPath -PathType Leaf)
if ($freshConfiguration) {
    Copy-Item -LiteralPath (Join-Path $ApplicationPath '.env.example') -Destination $envPath
}

function Set-DotEnvValue {
    param([string]$Key, [string]$Value, [switch]$Unquoted)

    $text = [System.IO.File]::ReadAllText($envPath)
    $pattern = '(?m)^\s*#?\s*' + [regex]::Escape($Key) + '=.*(?:\r?\n|$)'
    $text = [regex]::Replace($text, $pattern, '')
    if ($Unquoted) {
        $line = $Key + '=' + $Value
    }
    else {
        $escaped = $Value.Replace('\', '\\').Replace('"', '\"')
        $quote = [char]34
        $line = $Key + '=' + $quote + $escaped + $quote
    }
    $text = $text.TrimEnd() + [Environment]::NewLine + $line + [Environment]::NewLine
    [System.IO.File]::WriteAllText($envPath, $text, [System.Text.UTF8Encoding]::new($false))
}

if ($freshConfiguration) {
    $databaseForEnv = $DatabasePath.Replace('\', '/')
    Set-DotEnvValue 'APP_NAME' 'GRAVEL'
    Set-DotEnvValue 'APP_ENV' 'production'
    Set-DotEnvValue 'APP_DEBUG' 'false' -Unquoted
    Set-DotEnvValue 'APP_URL' 'http://127.0.0.1:8765'
    Set-DotEnvValue 'APP_TIMEZONE' 'Africa/Nairobi'
    Set-DotEnvValue 'GRAVEL_LOCAL_MODE' 'true' -Unquoted
    Set-DotEnvValue 'GRAVEL_SINGLE_LOCATION' 'true' -Unquoted
    Set-DotEnvValue 'GRAVEL_UPDATE_REPOSITORY' ''
    Set-DotEnvValue 'DB_CONNECTION' 'sqlite'
    Set-DotEnvValue 'DB_DATABASE' $databaseForEnv
    Set-DotEnvValue 'DB_FOREIGN_KEYS' 'true' -Unquoted
    Set-DotEnvValue 'SESSION_DRIVER' 'file'
    Set-DotEnvValue 'CACHE_STORE' 'file'
    Set-DotEnvValue 'QUEUE_CONNECTION' 'sync'
    Set-DotEnvValue 'MAIL_MAILER' 'log'
    Set-DotEnvValue 'FILESYSTEM_DISK' 'local'
    Set-DotEnvValue 'REGISTRATION_ENABLED' 'false' -Unquoted
    Set-DotEnvValue 'DEFAULT_CURRENCY' 'KES'
    Set-DotEnvValue 'INVENTOROS_INSTALLED' 'false' -Unquoted
    Set-DotEnvValue 'INVENTOROS_SETUP_TOKEN' ''
}
else {
    # A re-install must never silently reuse a different product's .env or a
    # backup whose absolute SQLite path belongs to another computer. Restore
    # path rebasing is a separate, explicitly verified workflow.
    $existingEnv = [System.IO.File]::ReadAllText($envPath)
    $expectedDatabase = [regex]::Escape($DatabasePath.Replace('\', '/'))
    foreach ($requiredSetting in @(
        '(?m)^APP_NAME="?GRAVEL"?\s*$',
        '(?m)^GRAVEL_LOCAL_MODE=(?:"true"|true)\s*$',
        '(?m)^GRAVEL_SINGLE_LOCATION=(?:"true"|true)\s*$',
        '(?m)^DB_CONNECTION="?sqlite"?\s*$',
        '(?m)^DB_DATABASE="?'+$expectedDatabase+'"?\s*$'
    )) {
        if ($existingEnv -notmatch $requiredSetting) {
            throw 'An existing configuration does not match this GRAVEL installation path. No files or business data were changed.'
        }
    }
}

foreach ($directory in @(
    'app\private',
    'app\public',
    'framework\cache\data',
    'framework\sessions',
    'framework\views',
    'logs'
)) {
    New-Item -ItemType Directory -Force -Path (Join-Path $StoragePath $directory) | Out-Null
}

New-Item -ItemType Directory -Force -Path (Join-Path $ApplicationPath 'bootstrap\cache') | Out-Null
if ($freshConfiguration -and -not (Test-Path -LiteralPath $DatabasePath)) {
    New-Item -ItemType File -Path $DatabasePath | Out-Null
}

$phpVersion = & $PhpPath -c $PhpIniPath -r 'echo PHP_VERSION_ID;'
if ($LASTEXITCODE -ne 0 -or [int]$phpVersion -lt 80401) {
    throw "The bundled PHP runtime must be PHP 8.4.1 or newer. Detected PHP_VERSION_ID=$phpVersion"
}

$missingExtensions = @(& $PhpPath -c $PhpIniPath -r 'foreach (["openssl","pdo_sqlite","sqlite3","mbstring","fileinfo","curl","dom","xml","gd","zip","intl","bcmath","tokenizer"] as $extension) { if (! extension_loaded($extension)) { echo $extension, PHP_EOL; } }')
if ($LASTEXITCODE -ne 0 -or $missingExtensions.Count -gt 0) {
    throw "The bundled PHP runtime is missing required extensions: $($missingExtensions -join ', ')"
}

Push-Location $ApplicationPath
try {
    $envContents = [System.IO.File]::ReadAllText($envPath)
    if ($envContents -notmatch '(?m)^APP_KEY=base64:.+') {
        & $PhpPath -c $PhpIniPath artisan key:generate --force --no-interaction
        if ($LASTEXITCODE -ne 0) {
            throw 'Could not generate the per-installation application key.'
        }
        $envContents = [System.IO.File]::ReadAllText($envPath)
    }

    & $PhpPath -c $PhpIniPath artisan config:clear --no-interaction
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not clear the application configuration cache.'
    }
}
finally {
    Pop-Location
}

$tokenPath = Join-Path $StoragePath 'app\private\setup-token'
$setupToken = $null
$alreadyInstalled = $envContents -match '(?m)^INVENTOROS_INSTALLED=(?:"true"|true)\s*$'
if (-not $alreadyInstalled) {
    if (Test-Path -LiteralPath $tokenPath) {
        $setupToken = [System.IO.File]::ReadAllText($tokenPath).Trim()
    }
    else {
        $bytes = New-Object byte[] 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $setupToken = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        [System.IO.File]::WriteAllText($tokenPath, $setupToken + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
    }
}

# Create ordinary-user shortcuts; no administrator rights or system-wide
# registration are required. Failure is non-fatal so the scripts remain usable.
try {
    $desktopPath = [Environment]::GetFolderPath('Desktop')
    if (-not [string]::IsNullOrWhiteSpace($desktopPath)) {
        New-Item -ItemType Directory -Force -Path $desktopPath | Out-Null
        $powershellPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (-not (Test-Path -LiteralPath $powershellPath -PathType Leaf)) {
            $powershellPath = (Get-Command powershell.exe -ErrorAction Stop).Source
        }
        $shell = New-Object -ComObject WScript.Shell
        $shortcuts = @(
            @{ Name = 'GRAVEL'; Script = 'Start-GRAVEL.ps1'; Description = 'Start GRAVEL inventory management' },
            @{ Name = 'GRAVEL Backup'; Script = 'Backup-GRAVEL.ps1'; Description = 'Create and verify a GRAVEL USB backup' },
            @{ Name = 'Stop GRAVEL'; Script = 'Stop-GRAVEL.ps1'; Description = 'Stop the local GRAVEL server' }
        )
        foreach ($item in $shortcuts) {
            $scriptPath = Join-Path $ApplicationPath ('deployment\windows\' + $item.Script)
            $shortcutPath = Join-Path $desktopPath ($item.Name + '.lnk')
            $shortcut = $shell.CreateShortcut($shortcutPath)
            $shortcut.TargetPath = $powershellPath
            $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $scriptPath + '" -InstallRoot "' + $InstallRoot + '"'
            $shortcut.WorkingDirectory = $ApplicationPath
            $shortcut.Description = $item.Description
            $shortcut.IconLocation = "$powershellPath,0"
            $shortcut.Save()
        }
    }
}
catch {
    Write-Warning "GRAVEL was installed, but desktop shortcuts could not be created: $($_.Exception.Message)"
}

Write-Host ''
Write-Host ("GRAVEL {0} application files installed." -f $PackageManifest.version) -ForegroundColor Green
Write-Host "Application: $ApplicationPath"
Write-Host "Business data: $DataPath"
Write-Host 'Desktop shortcuts: GRAVEL, GRAVEL Backup, Stop GRAVEL'
Write-Host 'Next: open GRAVEL from the desktop and complete the one-time setup.'
if ($setupToken) {
    Write-Host ''
    Write-Host 'One-time installer unlock token (keep it private):' -ForegroundColor Yellow
    Write-Host $setupToken -ForegroundColor Yellow
}
Write-Host 'No database migration or business-data import was run.'
