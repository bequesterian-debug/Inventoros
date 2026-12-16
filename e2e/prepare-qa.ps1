param([switch] $Reset)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$qa = Join-Path $repo 'work\qa-browser'
$database = Join-Path $qa 'Data\gravel.sqlite'

if (Test-Path -LiteralPath $database) {
    $existing = Get-Item -LiteralPath $database
    if ($existing.Length -gt 0 -and -not $Reset) {
        throw "Refusing to replace the existing disposable QA database. Use -Reset only when its contents may be discarded: $database"
    }
}

foreach ($relative in @('Data','Storage\framework\cache','Storage\framework\sessions','Storage\framework\views','Storage\framework\testing','Storage\logs','Storage\app\private','Storage\app\public')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $qa $relative) | Out-Null
}
if (-not (Test-Path -LiteralPath $database)) { New-Item -ItemType File -Path $database | Out-Null }

$env:APP_ENV = 'testing'
$env:APP_DEBUG = 'false'
$env:APP_KEY = 'base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
$env:APP_URL = 'http://127.0.0.1:43891'
$env:GRAVEL_OFFLINE = 'true'
$env:GRAVEL_EDITION = 'offline'
$env:GRAVEL_DATA_PATH = $qa
$env:DB_CONNECTION = 'sqlite'
$env:DB_DATABASE = $database
$env:CACHE_STORE = 'file'
$env:SESSION_DRIVER = 'file'
$env:GRAVEL_E2E_EMAIL = 'gravel-e2e@example.test'
$env:GRAVEL_E2E_PASSWORD = 'GRAVEL-QA-Only-2026!'
$php = Join-Path $repo 'runtime\php\php.exe'
if ($Reset) { & $php artisan migrate:fresh --force --no-ansi }
else { & $php artisan migrate --force --no-ansi }
if ($LASTEXITCODE -ne 0) { throw 'QA migrations failed.' }
& $php e2e\seed-qa.php
if ($LASTEXITCODE -ne 0) { throw 'QA seeding failed.' }
