$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$qa = Join-Path $repo 'work\qa-browser'
$database = Join-Path $qa 'Data\gravel.sqlite'
if (-not (Test-Path -LiteralPath $database)) { throw 'Run e2e/prepare-qa.ps1 before starting the browser suite.' }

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
$php = Join-Path $repo 'runtime\php\php.exe'
& $php artisan serve --host=127.0.0.1 --port=43891
exit $LASTEXITCODE
