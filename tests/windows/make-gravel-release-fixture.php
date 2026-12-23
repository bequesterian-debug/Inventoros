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
