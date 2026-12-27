<?php

declare(strict_types=1);

// Builds a signed GRAVEL release fixture for tests/windows/Test-GravelPhase5SafeUpdates.ps1.
// Usage: php make-gravel-release-fixture.php <outDir> <edition> <version> <secretBase64|-> [mode]

if ($argc < 5) {
    fwrite(STDERR, "Usage: make-gravel-release-fixture.php <outDir> <edition> <version> <secretBase64|-> [mode]\n");
    exit(2);
}

$outDir = rtrim($argv[1], "\\/");
$edition = $argv[2];
$version = $argv[3];
$secretArg = $argv[4];
$mode = $argv[5] ?? 'ok';
$deploymentTarget = 'deployment/windows/Watch-GravelPhpCgi.ps1';
foreach (['missing-deployment-file', 'modified-deployment-file'] as $deploymentMode) {
    $prefix = $deploymentMode.':';
    if (strpos($mode, $prefix) === 0) {
        $targetName = substr($mode, strlen($prefix));
        if ($targetName === '' || strpos($targetName, '/') !== false || strpos($targetName, '\\') !== false || strpos($targetName, '..') !== false) {
            fwrite(STDERR, "Bad deployment target\n");
            exit(2);
        }
        $deploymentTarget = 'deployment/windows/'.$targetName;
        $mode = $deploymentMode;
        break;
    }
}

if (! in_array($edition, ['offline', 'network'], true)) {
    fwrite(STDERR, "Bad edition\n");
    exit(2);
}
if (! is_dir($outDir) && ! mkdir($outDir, 0770, true) && ! is_dir($outDir)) {
    fwrite(STDERR, "Cannot create outDir\n");
    exit(2);
}

$generated = false;
if ($secretArg === '-') {
    $pair = sodium_crypto_sign_keypair();
    $public = base64_encode(sodium_crypto_sign_publickey($pair));
    $secret = base64_encode(sodium_crypto_sign_secretkey($pair));
    sodium_memzero($pair);
    $generated = true;
} else {
    $secret = $secretArg;
    $secretRaw = base64_decode($secret, true);
    if ($secretRaw === false || strlen($secretRaw) !== SODIUM_CRYPTO_SIGN_SECRETKEYBYTES) {
        fwrite(STDERR, "Bad secret key\n");
        exit(2);
    }
    $pair = sodium_crypto_sign_seed_keypair(substr($secretRaw, 0, SODIUM_CRYPTO_SIGN_SEEDBYTES));
    $public = base64_encode(sodium_crypto_sign_publickey($pair));
    sodium_memzero($pair);
}

$stopBody = <<<'PS'
param([string]$DataRoot = '')
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "STOP|DataRoot=$DataRoot" }
exit 0
PS;
$startBody = <<<'PS'
param(
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$NoBrowser,
    [string]$PostgresServiceName = ''
)
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "START|AppRoot=$AppRoot|DataRoot=$DataRoot" }
if ($env:GRAVEL_FAKE_START_FAIL -eq '1') { Write-Error 'Simulated health check failure'; exit 1 }
exit 0
PS;
$restoreBody = <<<'PS'
param(
    [string]$BackupDirectory = '',
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$Force,
    [switch]$LockHeldByUpdate,
    [string]$PgRestorePath = '',
    [string]$PgDumpPath = '',
    [string]$PsqlPath = '',
    [string]$PostgresServiceName = ''
)
$line = "RESTORE|BackupDirectory=$BackupDirectory|AppRoot=$AppRoot|DataRoot=$DataRoot|Force=$Force|LockHeldByUpdate=$LockHeldByUpdate"
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value $line }
if ($env:GRAVEL_FAKE_RESTORE_FAIL -eq '1') { Write-Error 'Simulated restore failure'; exit 1 }
exit 0
PS;
$offlineBackupBody = <<<'PS'
param(
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$LockHeldByUpdate
)
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "BACKUP|AppRoot=$AppRoot|DataRoot=$DataRoot|LockHeldByUpdate=$LockHeldByUpdate" }
$version = (Get-Content -LiteralPath (Join-Path $AppRoot 'GRAVEL_VERSION') -Raw).Trim()
$backupRoot = Join-Path $DataRoot 'Backups'
$backupDir = Join-Path $backupRoot ('backup-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $backupDir 'Data'), (Join-Path $backupDir 'Storage') | Out-Null
Copy-Item -LiteralPath (Join-Path $DataRoot '.env') -Destination (Join-Path $backupDir '.env') -Force
Copy-Item -LiteralPath (Join-Path $DataRoot 'Data\gravel.sqlite') -Destination (Join-Path $backupDir 'Data\gravel.sqlite') -Force
Copy-Item -Path (Join-Path $DataRoot 'Storage\*') -Destination (Join-Path $backupDir 'Storage') -Recurse -Force -ErrorAction SilentlyContinue
$dbHash = (Get-FileHash -LiteralPath (Join-Path $backupDir 'Data\gravel.sqlite') -Algorithm SHA256).Hash.ToLowerInvariant()
$envHash = (Get-FileHash -LiteralPath (Join-Path $backupDir '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
$lines = @('Product=GRAVEL', "Version=$version", "DatabaseSha256=$dbHash", "EnvSha256=$envHash")
[System.IO.File]::WriteAllLines((Join-Path $backupDir 'BACKUP-MANIFEST.txt'), $lines)
if ($env:GRAVEL_FAKE_BACKUP_FAIL -eq '1') {
    Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Error 'Simulated backup failure'
    exit 1
}
Write-Output $backupDir
exit 0
PS;
$networkBackupBody = <<<'PS'
param(
    [string]$AppRoot = '',
    [string]$DataRoot = '',
    [switch]$LockAlreadyHeld,
    [switch]$NoWebStackControl,
    [switch]$NoRetention,
    [string]$PostgresServiceName = '',
    [string]$PgDumpPath = '',
    [string]$PgRestorePath = '',
    [string]$PsqlPath = ''
)
if ($env:GRAVEL_TEST_LOG) { Add-Content -LiteralPath $env:GRAVEL_TEST_LOG -Value "BACKUP|AppRoot=$AppRoot|DataRoot=$DataRoot|LockAlreadyHeld=$LockAlreadyHeld|NoWebStackControl=$NoWebStackControl" }
$version = (Get-Content -LiteralPath (Join-Path $AppRoot 'GRAVEL_VERSION') -Raw).Trim()
$backupRoot = Join-Path $DataRoot 'Backups'
$backupDir = Join-Path $backupRoot ('backup-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path (Join-Path $backupDir 'Storage') | Out-Null
Copy-Item -LiteralPath (Join-Path $DataRoot '.env') -Destination (Join-Path $backupDir '.env') -Force
Copy-Item -LiteralPath (Join-Path $DataRoot 'network.json') -Destination (Join-Path $backupDir 'network.json') -Force
Copy-Item -LiteralPath (Join-Path $DataRoot 'Secrets\postgres-password.xml') -Destination (Join-Path $backupDir 'postgres-password.xml') -Force
Copy-Item -Path (Join-Path $DataRoot 'Storage\*') -Destination (Join-Path $backupDir 'Storage') -Recurse -Force -ErrorAction SilentlyContinue
$dump = Join-Path $backupDir 'gravel-postgres.dump'
[System.IO.File]::WriteAllText($dump, 'PGDMP-FAKE-DUMP-CONTENT')
$storageCount = @(Get-ChildItem -LiteralPath (Join-Path $backupDir 'Storage') -Recurse -File -ErrorAction SilentlyContinue).Count
$network = Get-Content -LiteralPath (Join-Path $DataRoot 'network.json') -Raw | ConvertFrom-Json
$values = [ordered]@{
    Product             = 'GRAVEL'
    Edition             = 'network-postgresql'
    ManifestVersion     = '2'
    Status              = 'complete'
    BackupId            = (Split-Path -Leaf $backupDir)
    Created             = [DateTimeOffset]::UtcNow.ToString('o')
    Version             = $version
    PostgreSQLVersion   = '16.16'
    DatabaseHost        = [string]$network.database_host
    DatabasePort        = [string]$network.database_port
    DatabaseName        = [string]$network.database_name
    Database            = ("{0}:{1}/{2}" -f $network.database_host, $network.database_port, $network.database_name)
    DatabaseDump        = 'gravel-postgres.dump'
    DumpSizeBytes       = [string](Get-Item -LiteralPath $dump).Length
    DumpSha256          = (Get-FileHash -LiteralPath $dump -Algorithm SHA256).Hash.ToLowerInvariant()
    EnvSha256           = (Get-FileHash -LiteralPath (Join-Path $backupDir '.env') -Algorithm SHA256).Hash.ToLowerInvariant()
    NetworkConfigSha256 = (Get-FileHash -LiteralPath (Join-Path $backupDir 'network.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    SecretSha256        = (Get-FileHash -LiteralPath (Join-Path $backupDir 'postgres-password.xml') -Algorithm SHA256).Hash.ToLowerInvariant()
    StorageFiles        = [string]$storageCount
    Contents            = '.env, network.json, postgres-password.xml, gravel-postgres.dump, Storage'
}
$lines = @()
foreach ($key in @('Product','Edition','ManifestVersion','Status','BackupId','Created','Version','PostgreSQLVersion','DatabaseHost','DatabasePort','DatabaseName','Database','DatabaseDump','DumpSizeBytes','DumpSha256','EnvSha256','NetworkConfigSha256','SecretSha256','StorageFiles','Contents')) {
    $lines += ($key + '=' + [string]$values[$key])
}
[System.IO.File]::WriteAllLines((Join-Path $backupDir 'BACKUP-MANIFEST.txt'), $lines)
if ($env:GRAVEL_FAKE_BACKUP_FAIL -eq '1') {
    Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Error 'Simulated backup failure'
    exit 1
}
Write-Output $backupDir
exit 0
PS;

$files = [
    'artisan' => "<?php // fixture artisan {$version}\n",
    'GRAVEL_VERSION' => $version."\n",
    'vendor/autoload.php' => "<?php // fixture autoload\n",
    'public/build/manifest.json' => '{"resources/js/app.js":{"file":"assets/app.js"}}',
    'public/index.php' => "<?php // fixture front controller\n",
    'runtime/php/php.exe' => 'fixture-php-'.$version,
    'runtime/php/php.ini' => "memory_limit=256M\n",
    'composer.json' => '{"name":"gravel/fixture"}',
    'composer.lock' => '{"packages":[]}',
    'config/app.php' => "<?php return ['fixture' => '{$version}'];\n",
    'bootstrap/app.php' => "<?php // fixture bootstrap\n",
    'routes/web.php' => "<?php // fixture routes\n",
    'app/Fixture/Marker.php' => "<?php // marker {$version}\n",
    'deployment/windows/GravelBackupCommon.ps1' => "# fixture placeholder\n",
    'deployment/windows/GravelNetworkCommon.ps1' => "# fixture placeholder\n",
    'deployment/windows/Watch-GravelPhpCgi.ps1' => "# fixture placeholder\n",
    'deployment/windows/Start-GravelNetwork.ps1' => $startBody,
    'deployment/windows/Stop-GravelNetwork.ps1' => $stopBody,
    'deployment/windows/Start-Gravel.ps1' => $startBody,
    'deployment/windows/Stop-Gravel.ps1' => $stopBody,
    'deployment/windows/Backup-GravelNetwork.ps1' => $networkBackupBody,
    'deployment/windows/Backup-Gravel.ps1' => $offlineBackupBody,
    'deployment/windows/Restore-GravelNetwork.ps1' => $restoreBody,
    'deployment/windows/Restore-Gravel.ps1' => $restoreBody,
];
if ($edition === 'network') {
    $files['runtime/php/php-cgi.exe'] = 'fixture-php-cgi-'.$version;
    $files['runtime/caddy/caddy.exe'] = 'fixture-caddy-'.$version;
}
if ($mode === 'include-env') {
    $files['.env'] = "APP_KEY=evil\n";
}
if ($mode === 'version-mismatch') {
    $files['GRAVEL_VERSION'] = "9.9.9\n";
}
if ($mode === 'missing-deployment-file') {
    unset($files[$deploymentTarget]);
}

$entries = [];
foreach ($files as $name => $contents) {
    $hash = hash('sha256', $contents);
    if ($mode === 'bad-runtime-hash' && $name === 'app/Fixture/Marker.php') {
        $hash = str_repeat('a', 64);
    }
    $entries[] = ['path' => $name, 'sha256' => $hash, 'bytes' => strlen($contents)];
}
$runtimeManifest = [
    'schema' => 1,
    'product' => 'GRAVEL',
    'edition' => $edition,
    'package_version' => $version,
    'platform' => 'windows-x64',
    'files' => $entries,
];
$runtimeManifestJson = json_encode($runtimeManifest, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES);
if ($mode !== 'missing-runtime-manifest') {
    $files['runtime/manifest.json'] = $runtimeManifestJson;
}
if ($mode === 'unlisted-file') {
    $files['app/Fixture/Unlisted.php'] = "<?php // not in runtime manifest\n";
}
if ($mode === 'modified-deployment-file') {
    $files[$deploymentTarget] = "# tampered after runtime manifest hash\n";
}

$packageName = "gravel-{$edition}-{$version}.zip";
$packagePath = $outDir.DIRECTORY_SEPARATOR.$packageName;
@unlink($packagePath);
$zip = new ZipArchive();
if ($zip->open($packagePath, ZipArchive::CREATE | ZipArchive::OVERWRITE) !== true) {
    fwrite(STDERR, "Cannot create zip\n");
    exit(2);
}
foreach ($files as $name => $contents) {
    $zip->addFromString($name, $contents);
}
if ($mode === 'duplicate-entry') {
    $zip->close();
    $entries = [];
    foreach ($files as $name => $contents) { $entries[] = [$name, $contents]; }
    $entries[] = ['app/Fixture/Marker.php', "<?php // duplicate entry\n"];
    $local = ''; $central = ''; $offset = 0; $count = 0; $dosTime = 0; $dosDate = 0x0021;
    foreach ($entries as [$entryName, $entryContents]) {
        $crc = crc32($entryContents); $size = strlen($entryContents); $nameLen = strlen($entryName);
        $localHeader = pack('VvvvvvVVVvv', 0x04034b50, 20, 0x0800, 0, $dosTime, $dosDate, $crc, $size, $size, $nameLen, 0);
        $local .= $localHeader.$entryName.$entryContents;
        $central .= pack('VvvvvvvVVVvvvvvVV', 0x02014b50, 20, 20, 0x0800, 0, $dosTime, $dosDate, $crc, $size, $size, $nameLen, 0, 0, 0, 0, 0, $offset).$entryName;
        $offset += strlen($localHeader) + $nameLen + $size; $count++;
    }
    $end = pack('VvvvvVVv', 0x06054b50, 0, 0, $count, $count, strlen($central), $offset, 0);
    file_put_contents($packagePath, $local.$central.$end);
} else {
    $zip->close();
}

$manifest = [
    'product' => 'GRAVEL',
    'version' => $version,
    'edition' => $edition,
    'package' => $packageName,
    'sha256' => hash_file('sha256', $packagePath),
    'release_notes' => "Fixture release {$version}",
];
$manifestBytes = json_encode($manifest, JSON_UNESCAPED_SLASHES);
$signature = base64_encode(sodium_crypto_sign_detached($manifestBytes, base64_decode($secret, true)));
$prefix = $outDir.DIRECTORY_SEPARATOR."{$edition}-{$version}-{$mode}";
file_put_contents($prefix.'.manifest.json', $manifestBytes);
file_put_contents($prefix.'.manifest.json.sig', $signature);
$result = [
    'public' => $public,
    'secret' => $generated ? $secret : null,
    'manifest_path' => $prefix.'.manifest.json',
    'signature_path' => $prefix.'.manifest.json.sig',
    'package_path' => $packagePath,
    'package_name' => $packageName,
    'version' => $version,
    'edition' => $edition,
    'mode' => $mode,
    'sha256' => $manifest['sha256'],
];
echo json_encode($result, JSON_UNESCAPED_SLASHES | JSON_PRETTY_PRINT);
