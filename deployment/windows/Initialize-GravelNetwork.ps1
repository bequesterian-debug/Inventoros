[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^https://')]
    [string]$PublicUrl,
    [string]$DataRoot = (Join-Path $env:ProgramData 'GRAVEL\Network'),
    [string]$DatabaseHost = '127.0.0.1',
    [ValidateRange(1, 65535)]
    [int]$DatabasePort = 5432,
    [ValidatePattern('^[A-Za-z0-9_.-]+$')]
    [string]$DatabaseName = 'gravel',
    [ValidatePattern('^[A-Za-z0-9_.-]+$')]
    [string]$DatabaseUser = 'gravel_app',
    [string]$SetupToken
)

$ErrorActionPreference = 'Stop'
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$envFile = Join-Path $DataRoot '.env'
$secretRoot = Join-Path $DataRoot 'Secrets'
if (Test-Path -LiteralPath $envFile) {
    throw "A GRAVEL data profile already exists at $DataRoot. It was left untouched."
}

$directories = @(
    $DataRoot,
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
$password = Read-Host 'PostgreSQL password for the GRAVEL service account' -AsSecureString
if ($password.Length -lt 1) { throw 'The PostgreSQL password cannot be empty.' }
$passwordPath = Join-Path $secretRoot 'postgres-password.xml'
$password | Export-Clixml -LiteralPath $passwordPath

$networkConfig = [ordered]@{
    database_host = $DatabaseHost
    database_port = $DatabasePort
    database_name = $DatabaseName
    database_user = $DatabaseUser
    password_file = $passwordPath
    public_url = $PublicUrl.TrimEnd('/')
}
$networkConfigPath = Join-Path $DataRoot 'network.json'
$networkConfig | ConvertTo-Json | Set-Content -LiteralPath $networkConfigPath -Encoding UTF8

$values = [ordered]@{
    APP_NAME = 'GRAVEL'
    APP_ENV = 'production'
    APP_KEY = 'base64:' + (New-RandomBase64 32)
    APP_DEBUG = 'false'
    APP_URL = $PublicUrl.TrimEnd('/')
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

$identity = "$env:USERDOMAIN\$env:USERNAME"
& icacls.exe $DataRoot '/inheritance:r' '/grant:r' "${identity}:(OI)(CI)F" 'SYSTEM:(OI)(CI)F' '/T' '/C' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Could not restrict the GRAVEL network data directory to the service account and SYSTEM.' }

Write-Host "Created the GRAVEL network profile at $DataRoot"
Write-Host "PostgreSQL: $DatabaseHost`:$DatabasePort/$DatabaseName (one central database)"
Write-Host "Initial setup: $PublicUrl/install"
Write-Host "Setup access code: $SetupToken"
Write-Host 'Store the setup code privately. Run GRAVEL under the same Windows account that created the encrypted PostgreSQL password.'
