[CmdletBinding()]
param([string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'GRAVEL'))

$ErrorActionPreference = 'Stop'
$DataRoot = [System.IO.Path]::GetFullPath($DataRoot)
$directories = @(
    $DataRoot,
    (Join-Path $DataRoot 'Data'),
    (Join-Path $DataRoot 'Storage'),
    (Join-Path $DataRoot 'Storage\app\private'),
    (Join-Path $DataRoot 'Storage\app\public'),
    (Join-Path $DataRoot 'Storage\framework\cache'),
    (Join-Path $DataRoot 'Storage\framework\sessions'),
    (Join-Path $DataRoot 'Storage\framework\views'),
    (Join-Path $DataRoot 'Storage\logs'),
    (Join-Path $DataRoot 'Backups'),
    (Join-Path $DataRoot 'Logs')
)
foreach ($directory in $directories) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }

$envFile = Join-Path $DataRoot '.env'
if (Test-Path -LiteralPath $envFile) {
    Write-Host "GRAVEL data profile already exists: $DataRoot"
    return
}

function New-RandomBase64([int]$Length = 32) {
    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return [Convert]::ToBase64String($bytes)
}
function New-Base64UrlToken([int]$Length = 32) {
    return (New-RandomBase64 $Length).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}
function ConvertTo-DotEnvValue([string]$Value) {
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace('$', '\$').Replace([string][char]13, '\r').Replace([string][char]10, '\n')
    return '"' + $escaped + '"'
}

$appKey = 'base64:' + (New-RandomBase64 32)
$setupToken = New-Base64UrlToken
$dbPath = Join-Path (Join-Path $DataRoot 'Data') 'gravel.sqlite'
$values = [ordered]@{
    APP_NAME = 'GRAVEL'
    APP_ENV = 'production'
    APP_KEY = $appKey
    APP_DEBUG = 'false'
    APP_URL = 'http://127.0.0.1:43127'
    APP_TIMEZONE = 'Africa/Nairobi'
    GRAVEL_OFFLINE = 'true'
    GRAVEL_DATA_PATH = $DataRoot
    DEFAULT_CURRENCY = 'KES'
    DB_CONNECTION = 'sqlite'
    DB_DATABASE = $dbPath
    SESSION_DRIVER = 'file'
    CACHE_STORE = 'file'
    QUEUE_CONNECTION = 'sync'
    MAIL_MAILER = 'log'
    SENTRY_LARAVEL_DSN = ''
    SENTRY_DSN = ''
    FILESYSTEM_DISK = 'local'
    LOG_CHANNEL = 'single'
    INVENTOROS_INSTALLED = 'false'
    INVENTOROS_SETUP_TOKEN = $setupToken
    INVENTOROS_ALLOW_PLUGIN_UPLOADS = 'false'
}
$lines = foreach ($entry in $values.GetEnumerator()) {
    $entry.Key + '=' + (ConvertTo-DotEnvValue ([string]$entry.Value))
}
[System.IO.File]::WriteAllLines($envFile, $lines, ([System.Text.UTF8Encoding]::new($false)))
Write-Host "Created the GRAVEL offline profile at $DataRoot"
