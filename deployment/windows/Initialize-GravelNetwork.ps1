[CmdletBinding()]
param(
    [string]$LanUrl = 'https://gravel.home.arpa',
    [string]$TailscaleUrl = '',
    [string]$PublicUrl = '',
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$DatabaseHost = '127.0.0.1',
    [ValidateRange(1, 65535)]
    [int]$DatabasePort = 5432,
    [ValidatePattern('^[A-Za-z0-9_.-]+$')]
    [string]$DatabaseName = 'gravel',
    [ValidatePattern('^[A-Za-z0-9_.-]+$')]
    [string]$DatabaseUser = 'gravel_app',
    [string]$ServiceAccount,
    [string]$TaskName = 'GRAVEL-Network-Server',
    [string]$SetupToken,
    [switch]$Resume
)

$ErrorActionPreference = 'Stop'
$AppRoot = [System.IO.Path]::GetFullPath((Split-Path -Parent (Split-Path -Parent $PSScriptRoot)))
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$AppRootPrefix = $AppRoot.TrimEnd('\') + '\'
if ($DataRoot.TrimEnd('\') -ieq $AppRoot.TrimEnd('\') -or $DataRoot.StartsWith($AppRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'GRAVEL network data must be stored outside the replaceable application directory.'
}
$envFile = Join-Path $DataRoot '.env'
$secretRoot = Join-Path $DataRoot 'Secrets'
$networkConfigPath = Join-Path $DataRoot 'network.json'
$passwordPath = Join-Path $secretRoot 'postgres-password.xml'

function Assert-GravelNetworkPreflight {
    if ($PSVersionTable.PSVersion -lt [Version]'5.1') {
        throw 'GRAVEL Network Edition requires PowerShell 5.1 or later.'
    }
    $principal = New-Object System.Security.Principal.WindowsPrincipal([System.Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run Initialize-GravelNetwork.ps1 from an elevated PowerShell window (Run as Administrator).'
    }
    foreach ($required in @(
        (Join-Path $AppRoot 'artisan'),
        (Join-Path $AppRoot 'vendor\autoload.php'),
        (Join-Path $AppRoot 'runtime\php\php.exe'),
        (Join-Path $AppRoot 'runtime\php\php-cgi.exe'),
        (Join-Path $AppRoot 'runtime\caddy\caddy.exe'),
        (Join-Path $AppRoot 'runtime\manifest.json')
    )) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "GRAVEL network preflight failed: missing $required. Install or extract the complete Network Edition package first."
        }
    }
    $phpExe = Join-Path $AppRoot 'runtime\php\php.exe'
    & $phpExe -r "exit(PHP_VERSION_ID >= 80401 && extension_loaded('pdo_pgsql') && extension_loaded('openssl') && extension_loaded('mbstring') ? 0 : 1);"
    if ($LASTEXITCODE -ne 0) {
        throw 'GRAVEL network preflight failed: bundled PHP must be 8.4.1+ with pdo_pgsql, openssl, and mbstring enabled.'
    }
    foreach ($vcDll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
        $candidates = @(
            (Join-Path $AppRoot "runtime\php\$vcDll"),
            (Join-Path $env:SystemRoot "System32\$vcDll")
        )
        $found = $false
        foreach ($candidate in $candidates) {
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { $found = $true; break }
        }
        if (-not $found) {
            throw "GRAVEL network preflight failed: Visual C++ 2015-2022 x64 runtime DLL '$vcDll' is missing. Install the Microsoft Visual C++ 2015-2022 Redistributable (x64) or use a package that includes runtime\php\$vcDll."
        }
    }
    $existingPath = $DataRoot
    while (-not (Test-Path -LiteralPath $existingPath)) {
        $parent = Split-Path -Parent $existingPath
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $existingPath) { break }
        $existingPath = $parent
    }
    try {
        $driveRoot = [System.IO.Path]::GetPathRoot($existingPath)
        $drive = New-Object System.IO.DriveInfo($driveRoot)
        if ($drive.AvailableFreeSpace -lt 1GB) {
            throw "GRAVEL network preflight failed: less than 1 GB free on $driveRoot."
        }
    } catch {
        if ($_.Exception.Message -match 'GRAVEL network preflight failed') { throw }
    }
    Write-Host 'GRAVEL network preflight checks passed.'
}
Assert-GravelNetworkPreflight

$hasExistingProfile = (Test-Path -LiteralPath $envFile) -or (Test-Path -LiteralPath $networkConfigPath) -or (Test-Path -LiteralPath $passwordPath)
if ($hasExistingProfile -and -not $Resume) {
    throw "A GRAVEL data profile already exists at $DataRoot. It was left untouched. Run Initialize-GravelNetwork.ps1 with -Resume to repair or complete a partial installation."
}
if ($Resume -and -not $hasExistingProfile) {
    Write-Host 'No existing GRAVEL network profile was found. Continuing as a normal first initialization.'
    $Resume = $false
}

function Resolve-GravelHttpsUrl([string]$Value, [string]$Label, [switch]$Optional) {
    if ([string]::IsNullOrWhiteSpace($Value)) {
        if ($Optional) { return '' }
        throw "$Label is required."
    }
    $trimmed = $Value.Trim().TrimEnd('/')
    $uri = $null
    if (-not [Uri]::TryCreate($trimmed, [UriKind]::Absolute, [ref]$uri)) {
        throw "$Label must be an absolute https:// URL."
    }
    if ($uri.Scheme -ne 'https') {
        throw "$Label must use https://. Plain HTTP is not allowed for the network edition."
    }
    if ($uri.UserInfo -or $uri.Query -or $uri.Fragment -or ($uri.AbsolutePath -ne '/' -and $uri.AbsolutePath -ne '')) {
        throw "$Label must contain only scheme, hostname, and optional port."
    }
    if ($uri.Host -notmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$') {
        throw "$Label has an invalid hostname: $($uri.Host)"
    }
    if ($uri.Port -lt 1 -or $uri.Port -gt 65535) {
        throw "$Label has an invalid port."
    }
    return $uri.GetLeftPart([UriPartial]::Authority)
}

$existingNetwork = $null
if ($Resume -and (Test-Path -LiteralPath $networkConfigPath)) {
    try {
        $existingNetwork = Get-Content -LiteralPath $networkConfigPath -Raw | ConvertFrom-Json
    } catch {
        throw "Existing network.json is not valid JSON: $networkConfigPath. Nothing was changed."
    }
    if ($null -eq $existingNetwork -or [string]::IsNullOrWhiteSpace([string]$existingNetwork.database_name) -or [string]::IsNullOrWhiteSpace([string]$existingNetwork.database_user)) {
        throw "Existing network.json is not a valid GRAVEL network profile: $networkConfigPath. Nothing was changed."
    }
}

if ($existingNetwork) {
    $DatabaseHost = [string]$existingNetwork.database_host
    $DatabasePort = if ($existingNetwork.database_port) { [int]$existingNetwork.database_port } else { 5432 }
    $DatabaseName = [string]$existingNetwork.database_name
    $DatabaseUser = [string]$existingNetwork.database_user
    $resolvedLanUrl = [string]$existingNetwork.lan_url
    $resolvedTailscaleUrl = [string]$existingNetwork.tailscale_url
    $resolvedPublicUrl = if ([string]::IsNullOrWhiteSpace([string]$existingNetwork.public_url)) { $resolvedLanUrl } else { [string]$existingNetwork.public_url }
    if ($DatabaseHost -notmatch '^(127\.0\.0\.1|::1|localhost)$') {
        throw "Existing network.json database_host must remain loopback-only. Got: $DatabaseHost"
    }
    $resolvedLanUrl = Resolve-GravelHttpsUrl $resolvedLanUrl 'network.json lan_url'
    if (-not [string]::IsNullOrWhiteSpace($resolvedTailscaleUrl)) {
        $resolvedTailscaleUrl = Resolve-GravelHttpsUrl $resolvedTailscaleUrl 'network.json tailscale_url' -Optional
    }
    $resolvedPublicUrl = Resolve-GravelHttpsUrl $resolvedPublicUrl 'network.json public_url'
} else {
    $resolvedLanUrl = Resolve-GravelHttpsUrl $LanUrl 'LanUrl'
    $resolvedTailscaleUrl = Resolve-GravelHttpsUrl $TailscaleUrl 'TailscaleUrl' -Optional
    $resolvedPublicUrl = if ([string]::IsNullOrWhiteSpace($PublicUrl)) {
        $resolvedLanUrl
    } else {
        Resolve-GravelHttpsUrl $PublicUrl 'PublicUrl'
    }
}

if ((Test-Path -LiteralPath $envFile) -and -not (Test-Path -LiteralPath $networkConfigPath)) {
    throw "Existing .env found without network.json at $DataRoot. This is not a resumable GRAVEL network profile. Nothing was overwritten."
}

$directories = @(
    $DataRoot,
    (Join-Path $DataRoot 'CaddyData'),
    (Join-Path $DataRoot 'Storage\app\private'),
    (Join-Path $DataRoot 'Storage\app\public'),
    (Join-Path $DataRoot 'Storage\framework\cache'),
    (Join-Path $DataRoot 'Storage\framework\sessions'),
    (Join-Path $DataRoot 'Storage\framework\views'),
    (Join-Path $DataRoot 'Storage\logs'),
    (Join-Path $DataRoot 'Backups'),
    (Join-Path $DataRoot 'Logs'),
    $secretRoot
)
foreach ($directory in $directories) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }

function New-RandomBase64([int]$Length = 32) {
    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return [Convert]::ToBase64String($bytes)
}
function New-SetupToken([int]$Length = 32) {
    return (New-RandomBase64 $Length).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}
function ConvertTo-DotEnvValue([string]$Value) {
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace('$', '\$').Replace([string][char]13, '\r').Replace([string][char]10, '\n')
    return '"' + $escaped + '"'
}

if ([string]::IsNullOrWhiteSpace($SetupToken)) { $SetupToken = New-SetupToken }

# Resolve the service identity before creating the DPAPI credential. If the task
# exists and runs as another account, stop before an unreadable secret is written.
if ([string]::IsNullOrWhiteSpace($ServiceAccount)) {
    $task = $null
    if (Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) {
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    }
    if ($task -and $task.Principal -and -not [string]::IsNullOrWhiteSpace([string]$task.Principal.UserId)) {
        $ServiceAccount = [string]$task.Principal.UserId
    } else {
        $ServiceAccount = "$env:USERDOMAIN\$env:USERNAME"
    }
}
try {
    if ($ServiceAccount -match '^S-1-') {
        $serviceSid = [System.Security.Principal.SecurityIdentifier]::new($ServiceAccount)
    } else {
        $serviceSid = [System.Security.Principal.NTAccount]::new($ServiceAccount).Translate([System.Security.Principal.SecurityIdentifier])
    }
    $identity = $serviceSid.Translate([System.Security.Principal.NTAccount]).Value
} catch {
    throw "Could not resolve the GRAVEL service account '$ServiceAccount'. Pass -ServiceAccount with the Windows account that runs the GRAVEL-Network-Server task."
}
$currentSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($currentSid -ne $serviceSid.Value) {
    throw "Run Initialize-GravelNetwork.ps1 under the GRAVEL service account '$identity'. DPAPI encrypted credentials are tied to the Windows account that creates them, and DataRoot is granted only to that account and SYSTEM. Current account: $env:USERDOMAIN\$env:USERNAME"
}

if (Test-Path -LiteralPath $passwordPath) {
    $existingSecret = Import-Clixml -LiteralPath $passwordPath
    if ($existingSecret -isnot [System.Security.SecureString]) {
        throw "Existing credential file is not a DPAPI SecureString: $passwordPath"
    }
    $existingSecret = $null
    Write-Host "Preserving existing DPAPI PostgreSQL credential: $passwordPath"
} else {
    $password = Read-Host "PostgreSQL password for the GRAVEL application role ($DatabaseUser)" -AsSecureString
    if ($password.Length -lt 1) { throw 'The PostgreSQL password cannot be empty.' }
    $password | Export-Clixml -LiteralPath $passwordPath
    $password = $null
}

if ($existingNetwork) {
    Write-Host "Preserving existing network profile: $networkConfigPath"
} else {
    $realPasswordPath = if (Test-Path -LiteralPath $passwordPath) { $passwordPath } else { Join-Path $secretRoot 'postgres-password.xml' }
    $networkConfig = [ordered]@{
        database_host = $DatabaseHost
        database_port = $DatabasePort
        database_name = $DatabaseName
        database_user = $DatabaseUser
        password_file = $realPasswordPath
        backup_database_user = 'gravel_backup'
        backup_password_file = (Join-Path $secretRoot 'postgres-backup-password.xml')
        maintenance_database_user = 'gravel_maint'
        maintenance_password_file = (Join-Path $secretRoot 'postgres-maintenance-password.xml')
        lan_url = $resolvedLanUrl
        tailscale_url = $resolvedTailscaleUrl
        public_url = $resolvedPublicUrl
    }
    $networkConfig | ConvertTo-Json | Set-Content -LiteralPath $networkConfigPath -Encoding UTF8
}

$createdEnvFile = $false
if (Test-Path -LiteralPath $envFile) {
    # Resume keeps the existing .env (APP_KEY, setup token, URLs) untouched.
    $envText = [System.IO.File]::ReadAllText($envFile)
    if ($envText -notmatch '(?m)^\s*APP_KEY\s*=') {
        throw "Existing .env file is not a valid GRAVEL network profile (missing APP_KEY): $envFile. Nothing was overwritten."
    }
    Write-Host "Preserving existing environment file: $envFile"
} else {
    $values = [ordered]@{
        APP_NAME = 'GRAVEL'
        APP_ENV = 'production'
        APP_KEY = 'base64:' + (New-RandomBase64 32)
        APP_DEBUG = 'false'
        APP_URL = $resolvedPublicUrl
        APP_TIMEZONE = 'Africa/Nairobi'
        GRAVEL_OFFLINE = 'false'
        GRAVEL_EDITION = 'network'
        GRAVEL_DATA_PATH = $DataRoot
        DEFAULT_CURRENCY = 'KES'
        DB_CONNECTION = 'pgsql'
        DB_HOST = $DatabaseHost
        DB_PORT = [string]$DatabasePort
        DB_DATABASE = $DatabaseName
        DB_USERNAME = $DatabaseUser
        DB_PASSWORD = ''
        SESSION_DRIVER = 'file'
        SESSION_ENCRYPT = 'true'
        SESSION_SECURE_COOKIE = 'true'
        CACHE_STORE = 'file'
        QUEUE_CONNECTION = 'sync'
        MAIL_MAILER = 'log'
        FILESYSTEM_DISK = 'local'
        TRUSTED_PROXIES = '127.0.0.1'
        LOG_CHANNEL = 'single'
        INVENTOROS_INSTALLED = 'false'
        INVENTOROS_SETUP_TOKEN = $SetupToken
        INVENTOROS_ALLOW_PLUGIN_UPLOADS = 'false'
    }
    $lines = foreach ($entry in $values.GetEnumerator()) {
        $entry.Key + '=' + (ConvertTo-DotEnvValue ([string]$entry.Value))
    }
    [System.IO.File]::WriteAllLines($envFile, $lines, ([System.Text.UTF8Encoding]::new($false)))
    $createdEnvFile = $true
}

# The service identity was resolved and verified above. Use the same SID and name
# for the DataRoot and Caddy CA permissions. Directories get (OI)(CI)F; files
# get F only, because (OI)(CI) on files can leave an empty ACL.
$aclDirectories = @($DataRoot) + @(Get-ChildItem -LiteralPath $DataRoot -Recurse -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
foreach ($aclDirectory in $aclDirectories) {
    & icacls.exe $aclDirectory '/inheritance:r' '/grant:r' "${identity}:(OI)(CI)F" 'SYSTEM:(OI)(CI)F' '/Q' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not restrict the GRAVEL network data directory to the service account and SYSTEM: $aclDirectory" }
}
$aclFiles = @(Get-ChildItem -LiteralPath $DataRoot -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
foreach ($aclFile in $aclFiles) {
    & icacls.exe $aclFile '/inheritance:r' '/grant:r' "${identity}:F" 'SYSTEM:F' '/Q' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not restrict the GRAVEL network data file to the service account and SYSTEM: $aclFile" }
}
& (Join-Path $PSScriptRoot 'Protect-GravelCaddyData.ps1') -DataRoot $DataRoot -ServiceAccount $identity

if ($Resume) {
    Write-Host "Resumed and verified the GRAVEL network profile at $DataRoot"
    Write-Host 'Existing .env, network.json, and DPAPI credentials were preserved.'
    Write-Host 'Next: run Initialize-GravelPostgresRoles.ps1, then Invoke-GravelNetworkMigration.ps1 as the same Windows account.'
} else {
    Write-Host "Created the GRAVEL network profile at $DataRoot"
}
Write-Host "PostgreSQL: $DatabaseHost`:$DatabasePort/$DatabaseName (one central database)"
Write-Host "LAN HTTPS URL: $resolvedLanUrl"
if ($resolvedTailscaleUrl) { Write-Host "Tailscale HTTPS URL: $resolvedTailscaleUrl" }
Write-Host "Initial setup: $resolvedPublicUrl/install"
if ($createdEnvFile) {
    Write-Host "Setup access code: $SetupToken"
}
Write-Host 'Store the setup code privately. Run GRAVEL under the same Windows account that created the encrypted PostgreSQL password.'
Write-Host "GRAVEL service account for Caddy CA data: $identity"
