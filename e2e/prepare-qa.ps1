param([switch] $Reset)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$qa = Join-Path $repo 'work\qa-browser'
$database = Join-Path $qa 'Data\gravel.sqlite'

$env:APP_ENV = 'testing'
$env:APP_DEBUG = 'false'
$env:APP_KEY = 'base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
$env:APP_URL = 'http://127.0.0.1:43891'
$env:GRAVEL_OFFLINE = 'true'
$env:GRAVEL_EDITION = 'offline'
$env:GRAVEL_DATA_PATH = $qa
$env:DB_CONNECTION = 'sqlite'
$env:DB_DATABASE = $database
Remove-Item Env:DB_URL -ErrorAction SilentlyContinue
$env:APP_CONFIG_CACHE = Join-Path $qa 'Storage\framework\qa-config-cache-disabled.php'
$env:CACHE_STORE = 'file'
$env:SESSION_DRIVER = 'file'
$env:GRAVEL_E2E_EMAIL = 'gravel-e2e@example.test'
$env:GRAVEL_E2E_PASSWORD = 'GRAVEL-QA-Only-2026!'

foreach ($relative in @('Data','Storage\framework\cache','Storage\framework\sessions','Storage\framework\views','Storage\framework\testing','Storage\logs','Storage\app\private','Storage\app\public')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $qa $relative) | Out-Null
}
if (-not (Test-Path -LiteralPath $database)) { New-Item -ItemType File -Path $database | Out-Null }

$php = Join-Path $repo 'runtime\php\php.exe'
$artisan = Join-Path $repo 'artisan'
$guard = Join-Path $repo 'e2e\verify-qa-database.php'
$seeder = Join-Path $repo 'e2e\seed-qa.php'

& $php $guard
if ($LASTEXITCODE -ne 0) { throw 'The QA database configuration check failed. No migrations were run.' }

if ($Reset) { & $php $artisan migrate:fresh --force --no-ansi }
else { & $php $artisan migrate --force --no-ansi }
if ($LASTEXITCODE -ne 0) { throw 'QA migrations failed.' }

& $php $guard
if ($LASTEXITCODE -ne 0) { throw 'The QA database configuration check failed. Seeding was stopped.' }

& $php $seeder
if ($LASTEXITCODE -ne 0) { throw 'QA seeding failed.' }
