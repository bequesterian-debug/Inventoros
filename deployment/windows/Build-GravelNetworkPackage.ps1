[CmdletBinding()]
param(
    [string]$SourceRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [string]$OutputRoot = (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'work\GRAVEL-Network-win-x64'),
    [string]$PhpArchivePath,
    [string]$CaddyArchivePath,
    [string]$VcRuntimeDirectory,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$commonScript = Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1'
if (-not (Test-Path -LiteralPath $commonScript -PathType Leaf)) {
    throw "Shared network deployment helper not found: $commonScript"
}
. $commonScript
$SourceRoot = [System.IO.Path]::GetFullPath($SourceRoot)
$OutputRoot = [System.IO.Path]::GetFullPath($OutputRoot)

# Pinned release inputs. These hashes are checked before any archive is extracted.
$pinnedPhpVersion = '8.4.28'
$pinnedPhpArchiveName = 'php-8.4.28-nts-Win32-vs17-x64.zip'
$pinnedPhpSha256 = 'c1f9280588b7b6ad7b518969022f0b0175f106fab9d0639ad0e4ce7cd47ac1ed'
$pinnedCaddyVersion = 'v2.11.9'
$pinnedCaddyArchiveName = 'caddy_2.11.9_windows_amd64.zip'
$pinnedCaddySha256 = 'ad93112d335ee687100c4c9f11bced16ca590377976b7fe7883882b9e797e472'
$pinnedCaddySha512 = '98753d5d42650383d00619ac70917a217141f9e92314185bf6c1b8b439cfcfdf8393da0ebb4675c8cb3b23d29a19aabe99dc5aca64fa1bfc3a1ba22509b06871'

if (-not $PhpArchivePath) { $PhpArchivePath = Join-Path $SourceRoot ("runtime\php\" + $pinnedPhpArchiveName) }
if (-not $CaddyArchivePath) { $CaddyArchivePath = Join-Path $SourceRoot ("runtime\caddy\" + $pinnedCaddyArchiveName) }
$PhpArchivePath = [System.IO.Path]::GetFullPath($PhpArchivePath)
$CaddyArchivePath = [System.IO.Path]::GetFullPath($CaddyArchivePath)

$sourcePrefix = $SourceRoot.TrimEnd('\') + '\'
$workRoot = Join-Path $SourceRoot 'work'
$workPrefix = $workRoot.TrimEnd('\') + '\'
$insideSource = $OutputRoot.StartsWith($sourcePrefix, [System.StringComparison]::OrdinalIgnoreCase)
$insideWork = $OutputRoot -ieq $workRoot -or $OutputRoot.StartsWith($workPrefix, [System.StringComparison]::OrdinalIgnoreCase)
if ($OutputRoot -ieq $SourceRoot -or ($insideSource -and -not $insideWork)) {
    throw "OutputRoot must be outside SourceRoot, or under SourceRoot\work, so the package cannot copy itself: $OutputRoot"
}
if ((Test-Path -LiteralPath $OutputRoot) -and -not $Force) {
    throw "Package output already exists: $OutputRoot. Pass -Force to replace it."
}

$requiredExtensions = @(
    'bcmath', 'ctype', 'curl', 'dom', 'fileinfo', 'filter', 'gd', 'hash', 'iconv',
    'intl', 'json', 'libxml', 'mbstring', 'openssl', 'pcre', 'pdo', 'pdo_pgsql',
    'pdo_sqlite', 'pgsql', 'phar', 'session', 'simplexml', 'sodium', 'sqlite3',
    'tokenizer', 'xml', 'xmlreader', 'xmlwriter', 'zip', 'zlib'
)
$extensionDlls = [ordered]@{
    curl       = 'php_curl.dll'
    fileinfo   = 'php_fileinfo.dll'
    gd         = 'php_gd.dll'
    intl       = 'php_intl.dll'
    mbstring   = 'php_mbstring.dll'
    openssl    = 'php_openssl.dll'
    pdo_pgsql  = 'php_pdo_pgsql.dll'
    pgsql      = 'php_pgsql.dll'
    pdo_sqlite = 'php_pdo_sqlite.dll'
    sqlite3    = 'php_sqlite3.dll'
    sodium     = 'php_sodium.dll'
    zip        = 'php_zip.dll'
    opcache    = 'php_opcache.dll'
}

$phpTemplate = Join-Path $PSScriptRoot 'php.network.ini'
$validatorScript = Join-Path $PSScriptRoot 'Test-GravelNetworkPackage.ps1'
$caddyfileTemplate = Join-Path $PSScriptRoot 'Caddyfile.network.template'
foreach ($required in @($phpTemplate, $validatorScript, $caddyfileTemplate, $commonScript)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Packaging source is incomplete: missing $required"
    }
}
foreach ($required in @('artisan', 'vendor\autoload.php', 'public\build\manifest.json')) {
    if (-not (Test-Path -LiteralPath (Join-Path $SourceRoot $required))) {
        throw "Source package is incomplete: missing $required. Run composer install and npm run build first."
    }
}

function Assert-GravelArchive([string]$Path, [string]$Label, [string]$ExpectedSha256, [string]$ExpectedSha512) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "$Label archive not found: $Path"
    }
    $actualSha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualSha256 -ne $ExpectedSha256) {
        throw "$Label archive SHA-256 mismatch. Expected $ExpectedSha256 but found $actualSha256 for $Path. Extraction was not started."
    }
    if ($ExpectedSha512) {
        $actualSha512 = (Get-FileHash -LiteralPath $Path -Algorithm SHA512).Hash.ToLowerInvariant()
        if ($actualSha512 -ne $ExpectedSha512) {
            throw "$Label archive SHA-512 mismatch. Expected $ExpectedSha512 but found $actualSha512 for $Path. Extraction was not started."
        }
    }
}

Assert-GravelArchive $PhpArchivePath 'PHP' $pinnedPhpSha256 $null
Assert-GravelArchive $CaddyArchivePath 'Caddy' $pinnedCaddySha256 $pinnedCaddySha512

# All three Visual C++ runtime DLLs must come from one trusted directory and
# must be Microsoft-signed x64 files with the approved version and pinned hash.
$vcSourceDirectory = Resolve-GravelVcRuntimeSourceDirectory -SourceRoot $SourceRoot -RequestedDirectory $VcRuntimeDirectory
$vcRuntime = Assert-GravelVcRuntimeDirectory -Directory $vcSourceDirectory

$versionFile = Join-Path $SourceRoot 'GRAVEL_VERSION'
$packageVersion = Read-GravelVersionFile -Path $versionFile

$parent = Split-Path -Parent $OutputRoot
if ($parent -and -not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
}
$stage = Join-Path $parent ((Split-Path -Leaf $OutputRoot) + '.b-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $stage | Out-Null
$extractRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-package-extract-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $extractRoot | Out-Null

try {
    # Copy the application without development tools, tests, source data, or the
    # unbundled runtime folder. Runtime files are extracted and copied below.
    $robocopy = Get-Command robocopy.exe -ErrorAction Stop
    $excludeDirs = @(
        '.git', '.github', '.freebuff', 'node_modules', 'tests', 'e2e', 'storage', 'work', 'runtime',
        'screenshots', 'recordings', 'audit-artifacts', 'playwright-report', 'blob-report',
        'deploy', 'docker'
    )
    $excludeFiles = @(
        '.env', '.env.*', '*.log', 'database.sqlite', 'gravel.sqlite', 'phpunit*.xml',
        'phpunit.result.cache', '.phpunit.result.cache', 'public\hot',
        'package.json', 'package-lock.json', 'vite.config.js', 'jsconfig.json',
        'playwright.config.ts', 'playwright.audit.config.ts', 'Dockerfile', 'docker-compose*.yml',
        '.dockerignore', '.gitignore', '.gitattributes', '.editorconfig'
    )
    $robocopyArgs = @($SourceRoot, $stage, '/E', '/R:2', '/W:1', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/XD') + $excludeDirs + @('/XF') + $excludeFiles
    & $robocopy.Source @robocopyArgs | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "Package application copy failed with robocopy exit code $LASTEXITCODE."
    }
    $stagedVersion = Read-GravelVersionFile -Path (Join-Path $stage 'GRAVEL_VERSION')
    if ($stagedVersion -cne $packageVersion) {
        throw "Staged package GRAVEL_VERSION '$stagedVersion' does not match source GRAVEL_VERSION '$packageVersion'."
    }

    # Extract the verified archives into temporary folders, then copy only the
    # runtime files needed by the network package.
    $phpExtract = Join-Path $extractRoot 'php'
    $caddyExtract = Join-Path $extractRoot 'caddy'
    Expand-Archive -LiteralPath $PhpArchivePath -DestinationPath $phpExtract -Force
    Expand-Archive -LiteralPath $CaddyArchivePath -DestinationPath $caddyExtract -Force

    if (-not (Test-Path -LiteralPath (Join-Path $phpExtract 'php.exe'))) {
        $nestedPhp = @(Get-ChildItem -LiteralPath $phpExtract -Recurse -File -Filter 'php.exe' -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($nestedPhp.Count -eq 1) { $phpExtract = $nestedPhp[0].DirectoryName }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $phpExtract 'php.exe'))) {
        throw 'Verified PHP archive did not contain php.exe.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $phpExtract 'php-cgi.exe'))) {
        throw 'Verified PHP archive did not contain php-cgi.exe.'
    }
    foreach ($entry in $extensionDlls.GetEnumerator()) {
        $dll = Join-Path (Join-Path $phpExtract 'ext') $entry.Value
        if (-not (Test-Path -LiteralPath $dll)) {
            throw "Verified PHP archive is missing required extension DLL: $($entry.Value)"
        }
    }

    $phpOut = Join-Path $stage 'runtime\php'
    $extOut = Join-Path $phpOut 'ext'
    New-Item -ItemType Directory -Force -Path $extOut | Out-Null
    foreach ($name in @('php.exe', 'php-cgi.exe', 'php8.dll', 'license.txt', 'readme-redist-bins.txt')) {
        $sourceFile = Join-Path $phpExtract $name
        if (Test-Path -LiteralPath $sourceFile) {
            Copy-Item -LiteralPath $sourceFile -Destination (Join-Path $phpOut $name) -Force
        }
    }
    foreach ($dll in @(Get-ChildItem -LiteralPath $phpExtract -File -Filter '*.dll')) {
        if ($dll.Name -ieq 'php8phpdbg.dll') { continue }
        Copy-Item -LiteralPath $dll.FullName -Destination (Join-Path $phpOut $dll.Name) -Force
    }

    # The official PHP ZIP depends on the Visual C++ 2015-2022 x64 runtime
    # but does not contain it. Copy the three prevalidated runtime DLLs from
    # the single trusted source directory selected and verified above.
    foreach ($vcDll in @($vcRuntime.Dlls)) {
        $vcSource = Join-Path $vcRuntime.Directory $vcDll
        Copy-Item -LiteralPath $vcSource -Destination (Join-Path $phpOut $vcDll) -Force
    }
    foreach ($entry in $extensionDlls.GetEnumerator()) {
        Copy-Item -LiteralPath (Join-Path (Join-Path $phpExtract 'ext') $entry.Value) -Destination (Join-Path $extOut $entry.Value) -Force
    }
    Copy-Item -LiteralPath $phpTemplate -Destination (Join-Path $phpOut 'php.ini') -Force
    $sslExtras = Join-Path $phpExtract 'extras\ssl'
    if (Test-Path -LiteralPath $sslExtras) {
        $sslOut = Join-Path $phpOut 'extras\ssl'
        New-Item -ItemType Directory -Force -Path $sslOut | Out-Null
        Copy-Item -Path (Join-Path $sslExtras '*') -Destination $sslOut -Recurse -Force
    }

    $caddyExeSource = Join-Path $caddyExtract 'caddy.exe'
    if (-not (Test-Path -LiteralPath $caddyExeSource)) {
        $nestedCaddy = @(Get-ChildItem -LiteralPath $caddyExtract -Recurse -File -Filter 'caddy.exe' -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($nestedCaddy.Count -eq 1) { $caddyExeSource = $nestedCaddy[0].FullName }
    }
    if (-not (Test-Path -LiteralPath $caddyExeSource)) {
        throw 'Verified Caddy archive did not contain caddy.exe.'
    }
    $caddyOut = Join-Path $stage 'runtime\caddy'
    New-Item -ItemType Directory -Force -Path $caddyOut | Out-Null
    $caddyExeOut = Join-Path $caddyOut 'caddy.exe'
    Copy-Item -LiteralPath $caddyExeSource -Destination $caddyExeOut -Force
    foreach ($licenseName in @('LICENSE', 'LICENSE.txt')) {
        $caddyLicense = Join-Path (Split-Path -Parent $caddyExeSource) $licenseName
        if (Test-Path -LiteralPath $caddyLicense) {
            Copy-Item -LiteralPath $caddyLicense -Destination (Join-Path $caddyOut 'LICENSE') -Force
            break
        }
    }

    $phpExe = Join-Path $phpOut 'php.exe'
    $phpIni = Join-Path $phpOut 'php.ini'
    $phpVersion = (& $phpExe -c $phpIni -r 'echo PHP_VERSION;').Trim()
    if ($LASTEXITCODE -ne 0 -or $phpVersion -ne $pinnedPhpVersion) {
        throw "Extracted PHP runtime failed its version check: expected $pinnedPhpVersion, found $phpVersion"
    }
    $caddyOutput = (& $caddyExeOut version) -join ' '
    if ($LASTEXITCODE -ne 0) {
        throw 'Extracted caddy.exe failed its version check.'
    }
    if ($caddyOutput -notmatch [regex]::Escape($pinnedCaddyVersion)) {
        throw "Extracted Caddy version mismatch: expected $pinnedCaddyVersion from $caddyOutput"
    }

    $phpSourceUrl = "https://windows.php.net/downloads/releases/$pinnedPhpArchiveName"
    $caddySourceUrl = "https://github.com/caddyserver/caddy/releases/download/$pinnedCaddyVersion/$pinnedCaddyArchiveName"

    # Checksums cover every file the update applier can install. The applier
    # only installs these allowlisted top-level paths, and the update verifier
    # rejects any unlisted file under them.
    $installDirs = @('app', 'bootstrap', 'config', 'database', 'deployment', 'lang', 'plugins', 'public', 'resources', 'routes', 'runtime', 'vendor')
    $checksumFiles = @()
    foreach ($installDir in $installDirs) {
        $dirPath = Join-Path $stage $installDir
        if (Test-Path -LiteralPath $dirPath -PathType Container) {
            $checksumFiles += @(Get-ChildItem -LiteralPath $dirPath -Recurse -File -Force)
        }
    }
    foreach ($relative in @('artisan', 'composer.json', 'composer.lock', 'GRAVEL_VERSION')) {
        $full = Join-Path $stage $relative
        if (Test-Path -LiteralPath $full -PathType Leaf) { $checksumFiles += Get-Item -LiteralPath $full }
    }
    if (-not ([System.Management.Automation.PSTypeName]'GravelPackageHash').Type) {
        Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Threading.Tasks;
public static class GravelPackageHash {
    public static string[] Compute(string[] paths) {
        var hashes = new string[paths.Length];
        var errors = new ConcurrentQueue<string>();
        Parallel.For(0, paths.Length, i => {
            try {
                using (var sha = SHA256.Create())
                using (var stream = File.OpenRead(paths[i])) {
                    hashes[i] = BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
                }
            } catch (Exception ex) {
                errors.Enqueue(paths[i] + " :: " + ex.GetType().Name + ": " + ex.Message);
            }
        });
        if (!errors.IsEmpty) {
            var list = new List<string>();
            string item;
            while (list.Count < 5 && errors.TryDequeue(out item)) { list.Add(item); }
            throw new IOException("Hash computation failed: " + string.Join(" | ", list.ToArray()));
        }
        return hashes;
    }
}
"@
    }
    $sortedFiles = @($checksumFiles | Sort-Object FullName)
    $hashPaths = [string[]]@($sortedFiles | ForEach-Object { $_.FullName })
    $hashValues = [GravelPackageHash]::Compute($hashPaths)
    $checksums = New-Object System.Collections.Generic.List[object]
    for ($index = 0; $index -lt $sortedFiles.Count; $index++) {
        $file = $sortedFiles[$index]
        $relativePath = $file.FullName.Substring($stage.Length).TrimStart('\').Replace('\', '/')
        [void]$checksums.Add([ordered]@{
            path   = $relativePath
            sha256 = $hashValues[$index]
            bytes  = $file.Length
        })
    }

    $manifest = [ordered]@{
        schema          = 1
        product         = 'GRAVEL'
        edition         = 'network'
        package_version = $packageVersion
        platform        = 'windows-x64'
        built_utc       = [DateTimeOffset]::UtcNow.ToString('o')
        php             = [ordered]@{
            version             = $phpVersion
            build               = 'NTS Visual C++ 2022 x64'
            executable          = 'runtime/php/php.exe'
            cgi_executable      = 'runtime/php/php-cgi.exe'
            ini                 = 'runtime/php/php.ini'
            source_url          = $phpSourceUrl
            source_archive      = $pinnedPhpArchiveName
            source_sha256       = $pinnedPhpSha256
            required_extensions = $requiredExtensions
            vc_runtime          = [ordered]@{
                distribution = 'Microsoft Visual C++ 2015-2022 Redistributable (x64)'
                bundled_in   = 'runtime/php'
                version      = $vcRuntime.Version
                dlls         = @($vcRuntime.Dlls)
                sha256       = $vcRuntime.Sha256
            }
        }
        caddy           = [ordered]@{
            version         = $pinnedCaddyVersion
            executable      = 'runtime/caddy/caddy.exe'
            config          = 'deployment/windows/Caddyfile.network.template'
            source_url      = $caddySourceUrl
            source_archive  = $pinnedCaddyArchiveName
            source_sha256   = $pinnedCaddySha256
            source_sha512   = $pinnedCaddySha512
        }
        postgresql      = [ordered]@{
            bundled          = $false
            required_version = 'PostgreSQL 16 (64-bit), native Windows service'
            default_service  = 'postgresql-x64-16'
            listen_address   = '127.0.0.1'
            download_url     = 'https://www.postgresql.org/download/windows/'
            notes            = 'Install separately with the EDB Windows installer. Do not bundle PostgreSQL data or binaries in the GRAVEL package.'
        }
        files           = $checksums
    }
    $manifestPath = Join-Path $stage 'runtime\manifest.json'
    $manifestJson = $manifest | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($manifestPath, $manifestJson + [Environment]::NewLine, ([System.Text.UTF8Encoding]::new($false)))

    & $validatorScript -PackageRoot $stage

    if (Test-Path -LiteralPath $OutputRoot) {
        Remove-Item -LiteralPath $OutputRoot -Recurse -Force
    }
    Move-Item -LiteralPath $stage -Destination $OutputRoot
    Write-Host "GRAVEL network package built: $OutputRoot"
    Write-Host "PHP $phpVersion; Caddy $pinnedCaddyVersion; GRAVEL $packageVersion"
    Write-Host 'Verified source archive hashes: PHP SHA-256 and Caddy SHA-256 + SHA-512 before extraction.'
} catch {
    if (Test-Path -LiteralPath $stage) {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
    throw
} finally {
    if (Test-Path -LiteralPath $extractRoot) {
        Remove-Item -LiteralPath $extractRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
