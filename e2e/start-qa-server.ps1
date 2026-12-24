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

$php = Join-Path $repo 'runtime\php\php.exe'
$artisan = Join-Path $repo 'artisan'
$guard = Join-Path $repo 'e2e\verify-qa-database.php'

if (-not (Test-Path -LiteralPath $database)) { throw 'The QA database is missing. Run e2e/prepare-qa.ps1 before starting the browser suite.' }

& $php $guard
if ($LASTEXITCODE -ne 0) { throw 'The QA database configuration check failed. The QA server was not started.' }

& $php $artisan migrate:status --pending=1 --no-ansi
if ($LASTEXITCODE -ne 0) { throw 'The QA database has pending migrations. Run e2e/prepare-qa.ps1 before starting the browser suite.' }

& $php $artisan serve --host=127.0.0.1 --port=43891 --no-reload
exit $LASTEXITCODE
