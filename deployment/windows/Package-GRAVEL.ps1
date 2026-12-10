[CmdletBinding()]
param(
    [string]$SourceRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path,
    [string]$OutputDirectory = (Join-Path $env:TEMP 'GRAVEL-Packages'),
    [string]$PhpRuntimeDirectory = (Split-Path (Get-Command php -ErrorAction Stop).Source -Parent)
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$SourceRoot = (Resolve-Path -LiteralPath $SourceRoot).Path
$PhpSource = Join-Path $PhpRuntimeDirectory 'php.exe'
$VendorSource = Join-Path $SourceRoot 'vendor\autoload.php'
$ManifestSource = Join-Path $SourceRoot 'public\build\manifest.json'
$EnvExampleSource = Join-Path $SourceRoot '.env.example'
$VersionFile = Join-Path $SourceRoot 'VERSION'

foreach ($required in @($PhpSource, $VendorSource, $ManifestSource, $EnvExampleSource, $VersionFile)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "GRAVEL cannot be packaged. Required build input is missing: $required"
    }
}

$version = (Get-Content -LiteralPath $VersionFile -Raw).Trim()
if ([string]::IsNullOrWhiteSpace($version)) {
    throw 'VERSION is empty.'
}

$stageRoot = Join-Path $env:TEMP ('GRAVEL-package-' + [guid]::NewGuid().ToString('N'))
$packageRoot = Join-Path $stageRoot 'GRAVEL'
$runtimeTarget = Join-Path $packageRoot 'runtime\php'
New-Item -ItemType Directory -Force -Path $packageRoot, $OutputDirectory | Out-Null

try {
    # Keep source, production vendor files and the built Vite assets. Exclude
    # developer state, tests, internal planning documents, local data and secrets.
    $excludedDirectories = @(
        (Join-Path $SourceRoot '.git'),
        (Join-Path $SourceRoot 'node_modules'),
        (Join-Path $SourceRoot 'tests'),
        (Join-Path $SourceRoot 'e2e'),
        (Join-Path $SourceRoot '.github'),
        (Join-Path $SourceRoot 'docs'),
        (Join-Path $SourceRoot 'storage'),
        (Join-Path $SourceRoot 'runtime'),
        (Join-Path $SourceRoot 'artifacts')
    )
    $copyArgs = @(
        $SourceRoot, $packageRoot,
        '/E', '/COPY:DAT', '/DCOPY:DAT', '/R:2', '/W:1',
        '/NFL', '/NDL', '/NJH', '/NJS', '/NP',
        '/XD'
    ) + $excludedDirectories + @(
        '/XF', '.env*', '*.sqlite', '*.sqlite3', '*.db', 'phpunit.xml', 'phpunit.xml.dist', 'Thumbs.db', '.DS_Store'
    )
    & robocopy.exe @copyArgs
    if ($LASTEXITCODE -ge 8) {
        throw "Could not stage GRAVEL application files (robocopy exit code $LASTEXITCODE)."
    }

    # Copy only the documented template; no environment-specific secret file
    # is allowed into a distributable customer package.
    Copy-Item -LiteralPath $EnvExampleSource -Destination (Join-Path $packageRoot '.env.example') -Force

    New-Item -ItemType Directory -Force -Path $runtimeTarget | Out-Null
    $runtimeCopyArgs = @(
        $PhpRuntimeDirectory, $runtimeTarget,
        '/E', '/COPY:DAT', '/DCOPY:DAT', '/R:2', '/W:1',
        '/NFL', '/NDL', '/NJH', '/NJS', '/NP'
    )
    & robocopy.exe @runtimeCopyArgs
    if ($LASTEXITCODE -ge 8) {
        throw "Could not stage the PHP runtime (robocopy exit code $LASTEXITCODE)."
    }

    $extensionDirectory = (Join-Path $runtimeTarget 'ext').Replace('\', '/')
    $phpIni = @"
[PHP]
engine = On
short_open_tag = Off
precision = 14
output_buffering = 4096
implicit_flush = Off
serialize_precision = -1
expose_php = Off
max_execution_time = 120
max_input_time = 120
memory_limit = 512M
error_reporting = E_ALL & ~E_DEPRECATED & ~E_STRICT
display_errors = Off
display_startup_errors = Off
log_errors = On
file_uploads = On
upload_max_filesize = 64M
post_max_size = 64M
date.timezone = Africa/Nairobi
extension_dir = "ext"

extension=openssl
extension=pdo_sqlite
extension=sqlite3
extension=mbstring
extension=fileinfo
extension=curl
extension=dom
extension=xml
extension=gd
extension=zip
extension=intl
extension=bcmath
"@

    [System.IO.File]::WriteAllText(
        (Join-Path $runtimeTarget 'php.ini'),
        $phpIni,
        [System.Text.UTF8Encoding]::new($false)
    )

    $packagedPhp = Join-Path $runtimeTarget 'php.exe'
    $iniPath = Join-Path $runtimeTarget 'php.ini'
    $oldPhprc = $env:PHPRC
    $oldScanDir = $env:PHP_INI_SCAN_DIR
    try {
        $env:PHPRC = $runtimeTarget
        Remove-Item Env:PHP_INI_SCAN_DIR -ErrorAction SilentlyContinue

        $phpVersionId = & $packagedPhp -c $iniPath -d "extension_dir=$extensionDirectory" -r 'echo PHP_VERSION_ID;'
        if ($LASTEXITCODE -ne 0 -or [int]$phpVersionId -lt 80401) {
            throw "Packaged PHP must be 8.4.1 or newer. Detected PHP_VERSION_ID=$phpVersionId"
        }
        $phpVersion = & $packagedPhp -c $iniPath -d "extension_dir=$extensionDirectory" -r 'echo PHP_VERSION;'
        if ($LASTEXITCODE -ne 0) {
            throw 'Could not read the packaged PHP version.'
        }

        $missingExtensions = @(& $packagedPhp -c $iniPath -d "extension_dir=$extensionDirectory" -r 'foreach (["openssl","pdo_sqlite","sqlite3","mbstring","fileinfo","curl","dom","xml","gd","zip","intl","bcmath","tokenizer"] as $extension) { if (! extension_loaded($extension)) { echo $extension, PHP_EOL; } }')
        if ($LASTEXITCODE -ne 0 -or $missingExtensions.Count -gt 0) {
            throw "The packaged PHP runtime is missing extensions: $($missingExtensions -join ', ')"
        }
    }
    finally {
        if ($null -eq $oldPhprc) { Remove-Item Env:PHPRC -ErrorAction SilentlyContinue } else { $env:PHPRC = $oldPhprc }
        if ($null -eq $oldScanDir) { Remove-Item Env:PHP_INI_SCAN_DIR -ErrorAction SilentlyContinue } else { $env:PHP_INI_SCAN_DIR = $oldScanDir }
    }

    $packageManifest = [ordered]@{
        product = 'GRAVEL'
        version = $version
        profile = 'local-single-location'
        database = 'SQLite'
        php_version = [string]$phpVersion
        built_at_utc = [DateTime]::UtcNow.ToString('o')
    }
    $manifestJson = $packageManifest | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText(
        (Join-Path $packageRoot 'GRAVEL-PACKAGE.json'),
        $manifestJson + [Environment]::NewLine,
        [System.Text.UTF8Encoding]::new($false)
    )

    foreach ($required in @(
        (Join-Path $packageRoot 'artisan'),
        (Join-Path $packageRoot 'vendor\autoload.php'),
        (Join-Path $packageRoot 'public\build\manifest.json'),
        (Join-Path $packageRoot '.env.example'),
        (Join-Path $packageRoot 'deployment\windows\Install-GRAVEL.ps1'),
        (Join-Path $packageRoot 'runtime\php\php.exe'),
        (Join-Path $packageRoot 'GRAVEL-PACKAGE.json')
    )) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "Staged GRAVEL package is incomplete: $required"
        }
    }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $fileName = 'GRAVEL-Windows-{0}-{1}.zip' -f $version, (Get-Date -Format 'yyyyMMdd_HHmmss')
    $archivePath = Join-Path $OutputDirectory $fileName
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $packageRoot,
        $archivePath,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $false
    )

    $hash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
    [System.IO.File]::WriteAllText(
        $archivePath + '.sha256',
        "$hash *$fileName" + [Environment]::NewLine,
        [System.Text.UTF8Encoding]::new($false)
    )

    Write-Host 'GRAVEL Windows package created and runtime-checked.' -ForegroundColor Green
    Write-Host "Package: $archivePath"
    Write-Host "SHA-256: $hash"
}
finally {
    Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
}
