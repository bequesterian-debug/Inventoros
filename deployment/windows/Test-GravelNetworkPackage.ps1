[CmdletBinding()]
param(
    [string]$PackageRoot = ''
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($PackageRoot)) {
    $PackageRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}
$commonScript = Join-Path $PSScriptRoot 'GravelNetworkCommon.ps1'
if (-not (Test-Path -LiteralPath $commonScript -PathType Leaf)) {
    throw "Shared network deployment helper not found: $commonScript"
}
. $commonScript
$PackageRoot = [System.IO.Path]::GetFullPath($PackageRoot)

function Assert-PackageFile([string]$RelativePath) {
    $full = Join-Path $PackageRoot $RelativePath
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Package is incomplete: missing file $RelativePath"
    }
}

function Assert-NoPackagePath([string]$RelativePath, [string]$Label) {
    $full = Join-Path $PackageRoot $RelativePath
    if (Test-Path -LiteralPath $full) {
        throw "Package must not contain $Label ($RelativePath)."
    }
}

$manifestPath = Join-Path $PackageRoot 'runtime\manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "Package manifest is missing: $manifestPath"
}
try {
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
} catch {
    throw "Package manifest is not valid JSON: $manifestPath"
}
if ($null -eq $manifest -or $manifest.schema -ne 1 -or $manifest.product -ne 'GRAVEL' -or $manifest.edition -ne 'network' -or $manifest.platform -ne 'windows-x64') {
    throw 'Package manifest has an unexpected product, edition, schema, or platform.'
}
$versionFile = Join-Path $PackageRoot 'GRAVEL_VERSION'
$packageVersion = Assert-GravelPackageVersion -VersionFilePath $versionFile -Manifest $manifest
if (-not $manifest.php -or -not $manifest.caddy -or -not $manifest.postgresql -or -not $manifest.files) {
    throw 'Package manifest is missing required sections.'
}
if ($manifest.postgresql.bundled -ne $false) {
    throw 'PostgreSQL must remain a separately installed native Windows service, not a bundled runtime.'
}
if (-not $manifest.php.version -or $manifest.php.version -notmatch '^8\.4\.') {
    throw 'Package manifest does not declare PHP 8.4.x.'
}
if (-not $manifest.caddy.version -or $manifest.caddy.version -notmatch '^v2\.') {
    throw 'Package manifest does not declare a Caddy 2.x version.'
}
if (-not $manifest.php.vc_runtime -or @($manifest.php.vc_runtime.dlls).Count -lt 3) {
    throw 'Package manifest does not declare the bundled Visual C++ 2015-2022 x64 runtime DLLs.'
}
if (-not $manifest.php.vc_runtime.version -or [string]$manifest.php.vc_runtime.version -ne $script:GravelVcRuntimeApprovedVersion) {
    throw "Package manifest vc_runtime.version must be $($script:GravelVcRuntimeApprovedVersion)."
}
if (-not $manifest.php.vc_runtime.sha256) {
    throw 'Package manifest vc_runtime.sha256 is missing.'
}
foreach ($vcDll in @($script:GravelVcRuntimeDlls)) {
    if (@($manifest.php.vc_runtime.dlls) -notcontains $vcDll) {
        throw "Package manifest vc_runtime.dlls is missing $vcDll."
    }
    $hashProperty = $manifest.php.vc_runtime.sha256.PSObject.Properties[$vcDll]
    if (-not $hashProperty -or [string]::IsNullOrWhiteSpace([string]$hashProperty.Value)) {
        throw "Package manifest vc_runtime.sha256 is missing $vcDll."
    }
    $expectedHash = [string]$script:GravelVcRuntimePinnedSha256[$vcDll]
    if ([string]$hashProperty.Value -ine $expectedHash) {
        throw "Package manifest vc_runtime.sha256 for $vcDll does not match the approved pinned hash."
    }
}
[void](Assert-GravelVcRuntimeDirectory -Directory (Join-Path $PackageRoot 'runtime\php'))

$requiredFiles = @(
    'artisan',
    'composer.json',
    'composer.lock',
    'vendor\autoload.php',
    'public\build\manifest.json',
    'GRAVEL_VERSION',
    'runtime\manifest.json',
    'runtime\php\php.exe',
    'runtime\php\php-cgi.exe',
    'runtime\php\php8.dll',
    'runtime\php\php.ini',
    'runtime\php\msvcp140.dll',
    'runtime\php\vcruntime140.dll',
    'runtime\php\vcruntime140_1.dll',
    'runtime\php\ext\php_curl.dll',
    'runtime\php\ext\php_fileinfo.dll',
    'runtime\php\ext\php_gd.dll',
    'runtime\php\ext\php_intl.dll',
    'runtime\php\ext\php_mbstring.dll',
    'runtime\php\ext\php_openssl.dll',
    'runtime\php\ext\php_pdo_pgsql.dll',
    'runtime\php\ext\php_pgsql.dll',
    'runtime\php\ext\php_pdo_sqlite.dll',
    'runtime\php\ext\php_sqlite3.dll',
    'runtime\php\ext\php_sodium.dll',
    'runtime\php\ext\php_zip.dll',
    'runtime\php\ext\php_opcache.dll',
    'runtime\caddy\caddy.exe',
    'deployment\windows\Caddyfile.network.template',
    'deployment\windows\Install-GravelNetwork.ps1',
    'deployment\windows\Initialize-GravelNetwork.ps1',
    'deployment\windows\Start-GravelNetwork.ps1',
    'deployment\windows\Watch-GravelPhpCgi.ps1',
    'deployment\windows\Stop-GravelNetwork.ps1',
    'deployment\windows\GravelNetworkCommon.ps1',
    'deployment\windows\Register-GravelNetworkService.ps1',
    'deployment\windows\Protect-GravelCaddyData.ps1',
    'deployment\windows\Update-GravelNetworkProfile.ps1',
    'deployment\windows\Set-GravelPostgresSecurity.ps1',
    'deployment\windows\Initialize-GravelPostgresRoles.ps1',
    'deployment\windows\Invoke-GravelNetworkMigration.ps1',
    'deployment\windows\Test-GravelPostgresSecurity.ps1',
    'deployment\windows\GravelBackupCommon.ps1',
    'deployment\windows\Backup-GravelNetwork.ps1',
    'deployment\windows\Restore-GravelNetwork.ps1',
    'deployment\windows\Restore-GravelReplacement.ps1',
    'deployment\windows\Register-GravelBackupTask.ps1',
    'deployment\windows\Test-GravelBackup.ps1',
    'deployment\windows\Apply-GravelUpdate.ps1',
    'deployment\windows\UPDATES.md',
    'deployment\windows\PostgreSQL\postgresql.gravel.conf.template',
    'deployment\windows\PostgreSQL\pg_hba.gravel.conf.template',
    'deployment\windows\PostgreSQL\roles-and-privileges.sql.template',
    'deployment\windows\Test-GravelNetworkPackage.ps1',
    'deployment\windows\NETWORK-EDITION.md',
    'deployment\windows\NETWORK-PACKAGE.md',
    'deployment\windows\NETWORK-POSTGRESQL.md',
    'deployment\windows\NETWORK-RECOVERY.md',
    'docs\network-installation\GRAVEL-Network-Installation-Manual.md',
    'docs\network-installation\Technician-Installation-Checklist.md',
    'docs\network-installation\Client-Handover-Checklist.md',
    'docs\network-installation\diagrams\one-computer.svg',
    'docs\network-installation\diagrams\shop-lan.svg',
    'docs\network-installation\diagrams\remote-owner.svg',
    'docs\network-installation\diagrams\combined.svg'
)
foreach ($required in $requiredFiles) {
    Assert-PackageFile $required
}

$forbidden = @(
    @{ Path = '.git'; Label = 'Git metadata' },
    @{ Path = 'node_modules'; Label = 'Node.js development dependencies' },
    @{ Path = 'tests'; Label = 'development tests' },
    @{ Path = 'e2e'; Label = 'end-to-end tests' },
    @{ Path = 'storage'; Label = 'mutable storage data' },
    @{ Path = '.env'; Label = 'environment secrets' },
    @{ Path = 'public\hot'; Label = 'Vite development hot file' },
    @{ Path = 'database.sqlite'; Label = 'SQLite database' },
    @{ Path = 'gravel.sqlite'; Label = 'SQLite database' },
    @{ Path = 'runtime\php\composer.phar'; Label = 'Composer' },
    @{ Path = 'runtime\php\composer.bat'; Label = 'Composer' },
    @{ Path = 'runtime\php\phpdbg.exe'; Label = 'PHP debugger' },
    @{ Path = 'runtime\php\php8phpdbg.dll'; Label = 'PHP debugger library' },
    @{ Path = 'runtime\php\php-win.exe'; Label = 'PHP desktop binary' },
    @{ Path = 'runtime\php\php.ini-development'; Label = 'development PHP config' },
    @{ Path = 'runtime\php\php.ini-production'; Label = 'development PHP config' },
    @{ Path = 'runtime\caddy\Caddyfile'; Label = 'unrendered Caddy configuration' }
)
foreach ($item in $forbidden) {
    Assert-NoPackagePath $item.Path $item.Label
}
$zipFiles = @(Get-ChildItem -LiteralPath (Join-Path $PackageRoot 'runtime\php') -File -Filter 'php-*-Win32-*.zip' -ErrorAction SilentlyContinue)
if ($zipFiles.Count -gt 0) {
    throw 'Package must not contain PHP source ZIP archives in runtime\php.'
}

# The PHP config must be portable: no absolute build-machine paths.
$phpIniPath = Join-Path $PackageRoot 'runtime\php\php.ini'
$phpIniText = Get-Content -LiteralPath $phpIniPath -Raw
if ($phpIniText -match '(?m)[A-Za-z]:[\\/]') {
    throw 'runtime\php\php.ini contains an absolute Windows path.'
}
$caddyTemplatePath = Join-Path $PackageRoot 'deployment\windows\Caddyfile.network.template'
$caddyTemplateText = Get-Content -LiteralPath $caddyTemplatePath -Raw
foreach ($placeholder in @('__APP_ROOT__', '__DATA_ROOT__', '__LAN_HOSTNAME__', '__LAN_HTTPS_PORT__', '__TAILSCALE_PORT__', '__FASTCGI_PORT__')) {
    if ($caddyTemplateText -notmatch [regex]::Escape($placeholder)) {
        throw "Caddyfile template is missing placeholder $placeholder."
    }
}
if ($caddyTemplateText -match '(?i)[A-Za-z]:[\\/]Users[\\/]') {
    throw 'Caddyfile template contains a hard-coded user profile path.'
}
if ($caddyTemplateText -notmatch '(?m)^\s*auto_https\s+disable_redirects\s*$') {
    throw 'Caddyfile template must enable automatic certificate management with redirects disabled (auto_https disable_redirects).'
}
if ($caddyTemplateText -match '(?m)^\s*auto_https\s+off\s*$') {
    throw 'Caddyfile template must not disable automatic certificate management (auto_https off).'
}
if ($caddyTemplateText -notmatch '(?m)^\s*skip_install_trust\s*$') {
    throw 'Caddyfile template must not install the internal CA root into the Windows trust store (skip_install_trust).'
}

# Validate manifest checksums and reject unsafe paths.
if (-not ([System.Management.Automation.PSTypeName]'GravelValidatorHash').Type) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Threading.Tasks;
public static class GravelValidatorHash {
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
$checksumCount = 0
$manifestEntries = @($manifest.files)
$manifestFullPaths = New-Object string[] $manifestEntries.Count
for ($index = 0; $index -lt $manifestEntries.Count; $index++) {
    $entry = $manifestEntries[$index]
    if (-not $entry.path -or -not $entry.sha256) {
        throw 'Manifest contains a checksum entry without a path or SHA-256 value.'
    }
    if ([System.IO.Path]::IsPathRooted([string]$entry.path) -or ([string]$entry.path) -match '(^|[\\/])\.\.([\\/]|$)' -or ([string]$entry.path) -match '\\') {
        throw "Manifest contains an unsafe path: $($entry.path)"
    }
    $full = Join-Path $PackageRoot ([string]$entry.path).Replace('/', '\')
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Manifest checksum file is missing: $($entry.path)"
    }
    $manifestFullPaths[$index] = $full
}
$manifestHashes = [GravelValidatorHash]::Compute($manifestFullPaths)
for ($index = 0; $index -lt $manifestEntries.Count; $index++) {
    $entry = $manifestEntries[$index]
    $actualHash = $manifestHashes[$index]
    if ($actualHash -ne ([string]$entry.sha256).ToLowerInvariant()) {
        throw "Checksum mismatch for $($entry.path). The package may be corrupted or modified."
    }
    if ($null -ne $entry.bytes -and (Get-Item -LiteralPath $manifestFullPaths[$index]).Length -ne [long]$entry.bytes) {
        throw "Size mismatch for $($entry.path)."
    }
    $checksumCount++
}
if ($checksumCount -lt 20) {
    throw "Manifest has too few checksum entries ($checksumCount)."
}

# Every file the update applier can install must be covered by the signed
# runtime manifest. Unlisted installable files are refused by the verifier.
$manifestPaths = @{}
foreach ($entry in @($manifest.files)) {
    $manifestPaths[([string]$entry.path).Replace('\\', '/')] = $true
}
$installableDirs = @('app', 'bootstrap', 'config', 'database', 'deployment', 'lang', 'plugins', 'public', 'resources', 'routes', 'runtime', 'vendor')
$installableFiles = @('artisan', 'composer.json', 'composer.lock', 'GRAVEL_VERSION')
$packagePrefix = $PackageRoot.TrimEnd('\') + '\'
foreach ($item in @(Get-ChildItem -LiteralPath $PackageRoot -Recurse -File -Force)) {
    $relative = $item.FullName.Substring($packagePrefix.Length).Replace('\', '/')
    if ($relative -eq 'runtime/manifest.json') { continue }
    $slash = $relative.IndexOf('/')
    $installable = ($installableFiles -contains $relative) -or ($slash -gt 0 -and ($installableDirs -contains $relative.Substring(0, $slash)))
    if ($installable -and -not $manifestPaths.ContainsKey($relative)) {
        throw "Installable package file is not listed in runtime/manifest.json: $relative"
    }
}

# Check bundled PHP runtime without using any global PHP or PATH entry.
$phpExe = Join-Path $PackageRoot 'runtime\php\php.exe'
$phpCgi = Join-Path $PackageRoot 'runtime\php\php-cgi.exe'
$requiredExtensionList = @($manifest.php.required_extensions)
if ($requiredExtensionList -notcontains 'pdo_pgsql') {
    throw 'Manifest required_extensions must include pdo_pgsql.'
}
$probePath = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-package-probe-' + [guid]::NewGuid().ToString('N') + '.php')
try {
    [System.IO.File]::WriteAllText($probePath, @'
<?php
$extensions = array_filter(array_map('trim', explode(',', $argv[1] ?? '')));
$loaded = [];
foreach ($extensions as $extension) {
    $loaded[$extension] = extension_loaded($extension);
}
echo json_encode([
    'version' => PHP_VERSION,
    'version_id' => PHP_VERSION_ID,
    'zts' => PHP_ZTS ? 1 : 0,
    'int_size' => PHP_INT_SIZE,
    'sapi' => PHP_SAPI,
    'ini' => php_ini_loaded_file(),
    'extensions' => $loaded,
]);
'@, ([System.Text.UTF8Encoding]::new($false)))
    $phpOutput = & $phpExe -c $phpIniPath $probePath ($requiredExtensionList -join ',')
    if ($LASTEXITCODE -ne 0) {
        throw 'Bundled php.exe failed to run its validation probe.'
    }
    $phpInfo = ($phpOutput -join '') | ConvertFrom-Json
} finally {
    Remove-Item -LiteralPath $probePath -Force -ErrorAction SilentlyContinue
}
if ($phpInfo.version -ne $manifest.php.version) {
    throw "Bundled PHP version $($phpInfo.version) does not match manifest $($manifest.php.version)."
}
if ([int]$phpInfo.version_id -lt 80401) {
    throw "Bundled PHP must be 8.4.1 or newer; found $($phpInfo.version)."
}
if ([int]$phpInfo.zts -ne 0 -or [int]$phpInfo.int_size -ne 8) {
    throw 'Bundled PHP must be Non-Thread-Safe (NTS) x64.'
}
if ([string]$phpInfo.ini -ine [System.IO.Path]::GetFullPath($phpIniPath)) {
    throw "Bundled PHP loaded an unexpected php.ini: $($phpInfo.ini)"
}
foreach ($extension in $requiredExtensionList) {
    if (-not $phpInfo.extensions.$extension) {
        throw "Bundled PHP is missing required extension: $extension"
    }
}
$cgiVersion = (& $phpCgi -c $phpIniPath -v) -join "`n"
if ($LASTEXITCODE -ne 0 -or $cgiVersion -notmatch [regex]::Escape($manifest.php.version)) {
    throw 'Bundled php-cgi.exe failed its version check.'
}

# Check bundled Caddy version and validate the shipped configuration template.
$caddyExe = Join-Path $PackageRoot 'runtime\caddy\caddy.exe'
$caddyOutput = (& $caddyExe version) -join ' '
if ($LASTEXITCODE -ne 0) {
    throw 'Bundled caddy.exe failed its version check.'
}
if ($caddyOutput -notmatch [regex]::Escape($manifest.caddy.version)) {
    throw "Bundled Caddy version does not match manifest $($manifest.caddy.version): $caddyOutput"
}
if ($manifest.php.source_url -notmatch [regex]::Escape("php-$($manifest.php.version)-nts-Win32-vs17-x64.zip")) {
    throw 'Manifest PHP source URL does not match the bundled PHP build.'
}
if ($manifest.caddy.source_url -notmatch '_windows_amd64\.zip$') {
    throw 'Manifest Caddy source URL is not the Windows amd64 release archive.'
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('gravel-package-caddy-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force -Path (Join-Path $tempRoot 'app\public'), (Join-Path $tempRoot 'data\CaddyData'), (Join-Path $tempRoot 'data\Logs') | Out-Null
    $rendered = $caddyTemplateText
    $rendered = $rendered.Replace('__APP_ROOT__', (Join-Path $tempRoot 'app').Replace('\', '/'))
    $rendered = $rendered.Replace('__DATA_ROOT__', (Join-Path $tempRoot 'data').Replace('\', '/'))
    $rendered = $rendered.Replace('__LAN_HOSTNAME__', 'gravel.home.arpa')
    $rendered = $rendered.Replace('__LAN_HTTPS_PORT__', '443')
    $rendered = $rendered.Replace('__TAILSCALE_PORT__', '8081')
    $rendered = $rendered.Replace('__FASTCGI_PORT__', '9000')
    $renderedConfig = Join-Path $tempRoot 'Caddyfile'
    [System.IO.File]::WriteAllText($renderedConfig, $rendered, ([System.Text.UTF8Encoding]::new($false)))
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $caddyExe validate --config $renderedConfig --adapter caddyfile 2>&1 | Out-Null
        $caddyValidateExit = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    if ($caddyValidateExit -ne 0) {
        throw 'Bundled Caddy rejected the shipped Caddyfile template.'
    }
} finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "GRAVEL network package validation OK: $PackageRoot"
Write-Host "  GRAVEL $packageVersion; PHP $($manifest.php.version) NTS x64; Caddy $($manifest.caddy.version)"
Write-Host "  Files checked by SHA-256: $checksumCount"
Write-Host "  Required PHP extensions verified: $($requiredExtensionList.Count)"
Write-Host '  Caddyfile template validated; PostgreSQL separate (not bundled).'
