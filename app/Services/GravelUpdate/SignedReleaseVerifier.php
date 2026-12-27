<?php

declare(strict_types=1);

namespace App\Services\GravelUpdate;

use RuntimeException;
use ZipArchive;

/** Verifies GRAVEL-signed release manifests and package contents. */
final class SignedReleaseVerifier
{
    private const REQUIRED_ENTRIES = [
        'artisan',
        'GRAVEL_VERSION',
        'vendor/autoload.php',
        'public/build/manifest.json',
        'runtime/manifest.json',
        'runtime/php/php.exe',
        'deployment/windows/GravelNetworkCommon.ps1',
        'deployment/windows/Watch-GravelPhpCgi.ps1',
        'deployment/windows/Start-GravelNetwork.ps1',
        'deployment/windows/Stop-GravelNetwork.ps1',
    ];

    private const REQUIRED_ENTRIES_BY_EDITION = [
        'network' => ['runtime/php/php-cgi.exe', 'runtime/caddy/caddy.exe'],
        'offline' => [],
    ];

    private const MAX_MANIFEST_BYTES = 16 * 1024 * 1024;

    private const ALLOWED_TOP_LEVEL_DIRECTORIES = [
        'app', 'bootstrap', 'config', 'database', 'deployment', 'lang',
        'plugins', 'public', 'resources', 'routes', 'runtime', 'vendor',
    ];

    private const ALLOWED_TOP_LEVEL_FILES = [
        'artisan', 'composer.json', 'composer.lock', 'GRAVEL_VERSION',
    ];

    /**
     * Verify a signed manifest without a package. Used to list releases from
     * the signed feed before any download starts.
     *
     * @return array<string, mixed>
     */
    public function verifyManifest(string $manifestBytes, string $signatureBase64, string $edition, string $currentVersion, string $publicKeyBase64): array
    {
        if (! function_exists('sodium_crypto_sign_verify_detached')) {
            throw new RuntimeException('libsodium is required to verify GRAVEL updates.');
        }

        if (strlen($manifestBytes) === 0 || strlen($manifestBytes) > self::MAX_MANIFEST_BYTES) {
            throw new RuntimeException('GRAVEL release manifest is empty or too large.');
        }

        $signature = base64_decode(trim($signatureBase64), true);
        $publicKey = base64_decode(trim($publicKeyBase64), true);
        if ($signature === false || strlen($signature) !== SODIUM_CRYPTO_SIGN_BYTES
            || $publicKey === false || strlen($publicKey) !== SODIUM_CRYPTO_SIGN_PUBLICKEYBYTES
            || ! sodium_crypto_sign_verify_detached($signature, $manifestBytes, $publicKey)) {
            throw new RuntimeException('GRAVEL release manifest signature is invalid.');
        }

        $manifest = json_decode($manifestBytes, true, 32, JSON_THROW_ON_ERROR);
        if (! is_array($manifest) || ($manifest['product'] ?? null) !== 'GRAVEL'
            || ($manifest['edition'] ?? null) !== $edition
            || ! is_string($manifest['version'] ?? null)
            || ! preg_match('/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/', $manifest['version'])
            || ! is_string($manifest['package'] ?? null)
            || $manifest['package'] !== 'gravel-'.$edition.'-'.$manifest['version'].'.zip'
            || ! is_string($manifest['sha256'] ?? null)
            || ! preg_match('/^[a-f0-9]{64}$/i', $manifest['sha256'])
            || ! is_string($manifest['release_notes'] ?? null)) {
            throw new RuntimeException('GRAVEL release manifest is malformed or targets another edition.');
        }

        if (isset($manifest['minimum_version'])
            && (! is_string($manifest['minimum_version'])
                || ! preg_match('/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/', $manifest['minimum_version'])
                || version_compare($currentVersion, $manifest['minimum_version'], '<'))) {
            throw new RuntimeException('This GRAVEL update requires an intermediate version before it can be installed.');
        }

        if (! preg_match('/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/', $currentVersion)
            || version_compare($manifest['version'], $currentVersion, '<=')) {
            throw new RuntimeException('GRAVEL update version is not newer than the installed version. Downgrades and replays are refused.');
        }

        $manifest['sha256'] = strtolower($manifest['sha256']);

        return $manifest;
    }

    /**
     * Manifest JSON must be signed as its exact UTF-8 bytes; signature is base64 Ed25519.
     * Required keys: product, version, edition, package, sha256, release_notes.
     *
     * @return array<string, mixed>
     */
    public function verify(string $manifestBytes, string $signatureBase64, string $packagePath, string $edition, string $currentVersion, string $publicKeyBase64): array
    {
        $manifest = $this->verifyManifest($manifestBytes, $signatureBase64, $edition, $currentVersion, $publicKeyBase64);

        $actualHash = is_file($packagePath) ? hash_file('sha256', $packagePath) : false;
        if (! is_string($actualHash) || ! hash_equals($manifest['sha256'], $actualHash)) {
            throw new RuntimeException('GRAVEL update package checksum does not match its signed manifest.');
        }

        if (basename($packagePath) !== $manifest['package']) {
            throw new RuntimeException('GRAVEL update package filename does not match its signed manifest.');
        }

        $this->verifyPackageContents($packagePath, $manifest, $edition);

        return $manifest;
    }

    /**
     * Check ZIP safety and every file listed in runtime/manifest.json before
     * any file is extracted into an installation.
     *
     * @param  array<string, mixed>  $manifest
     */
    public function verifyPackageContents(string $packagePath, array $manifest, string $edition): void
    {
        if (! class_exists(ZipArchive::class)) {
            throw new RuntimeException('The ZIP extension is required to validate GRAVEL update packages.');
        }

        $archive = new ZipArchive;
        if ($archive->open($packagePath, ZipArchive::CHECKCONS) !== true) {
            // CHECKCONS rejects duplicate names before we can report them.
            // Probe once without it so duplicate entries get a clear error.
            $probe = new ZipArchive;
            if ($probe->open($packagePath) === true) {
                try {
                    $probeNames = [];
                    for ($index = 0; $index < $probe->numFiles; $index++) {
                        $probeName = $probe->getNameIndex($index);
                        if (! is_string($probeName) || $probeName === '') {
                            continue;
                        }
                        $probeNormalized = rtrim($probeName, '/');
                        if ($probeNormalized !== '' && isset($probeNames[$probeNormalized])) {
                            throw new RuntimeException("GRAVEL update package contains a duplicate archive entry: {$probeName}");
                        }
                        if ($probeNormalized !== '') {
                            $probeNames[$probeNormalized] = true;
                        }
                    }
                } finally {
                    $probe->close();
                }
            }
            throw new RuntimeException('GRAVEL update package is incomplete or is not a valid ZIP archive.');
        }
        if ($archive->numFiles === 0 || $archive->numFiles > 50000) {
            throw new RuntimeException('GRAVEL update package is incomplete or is not a valid ZIP archive.');
        }

        $names = [];
        $entries = [];
        $fileNames = [];
        try {
            $uncompressedBytes = 0;
            for ($index = 0; $index < $archive->numFiles; $index++) {
                $entry = $archive->getNameIndex($index);
                $stats = $archive->statIndex($index);
                $uncompressedBytes += (int) ($stats['size'] ?? 0);
                if ($uncompressedBytes > 2_147_483_648) {
                    throw new RuntimeException('GRAVEL update package expands beyond the allowed size.');
                }

                if (! is_string($entry) || $entry === '' || str_contains($entry, '\\') || str_starts_with($entry, '/')
                    || preg_match('/^[A-Za-z]:/', $entry)
                    || preg_match('~(^|/)\.\.(/|$)~', $entry) || str_contains($entry, "\0")) {
                    throw new RuntimeException('GRAVEL update package contains an unsafe archive path.');
                }

                $isDirectory = str_ends_with($entry, '/');
                $normalized = rtrim($entry, '/');
                if ($normalized === '' || isset($entries[$normalized])) {
                    throw new RuntimeException("GRAVEL update package contains a duplicate archive entry: {$entry}");
                }
                $entries[$normalized] = $isDirectory;
                if (! $isDirectory) {
                    $names[$entry] = $stats;
                    $fileNames[$entry] = true;
                }
            }

            foreach (array_keys($fileNames) as $file) {
                $parts = explode('/', $file);
                $prefix = '';
                foreach ($parts as $part) {
                    if ($prefix !== '' && isset($fileNames[$prefix])) {
                        throw new RuntimeException("GRAVEL update package contains a file and directory name collision: {$prefix} / {$file}");
                    }
                    $prefix = $prefix === '' ? $part : $prefix.'/'.$part;
                }
            }

            foreach (self::REQUIRED_ENTRIES as $required) {
                if (! isset($names[$required])) {
                    throw new RuntimeException("GRAVEL update package is incomplete: {$required} is missing.");
                }
            }
            foreach (self::REQUIRED_ENTRIES_BY_EDITION[$edition] ?? [] as $required) {
                if (! isset($names[$required])) {
                    throw new RuntimeException("GRAVEL update package is incomplete for the {$edition} edition: {$required} is missing.");
                }
            }

            foreach ($names as $name => $stats) {
                if ($name === '.env' || str_starts_with($name, '.env.')
                    || str_starts_with($name, 'storage/') || $name === 'storage'
                    || str_starts_with($name, 'database/database.sqlite')
                    || preg_match('~(^|/)(\.git|node_modules|tests|e2e)(/|$)~', $name)
                    || str_ends_with($name, '.sqlite') || str_ends_with($name, '.sqlite3')) {
                    throw new RuntimeException("GRAVEL update package contains a forbidden path: {$name}");
                }
            }

            $versionFile = $this->entryContents($archive, 'GRAVEL_VERSION');
            if (trim($versionFile) !== $manifest['version']) {
                throw new RuntimeException('GRAVEL update package GRAVEL_VERSION does not match its signed manifest.');
            }

            $runtimeManifest = json_decode($this->entryContents($archive, 'runtime/manifest.json'), true, 32, JSON_THROW_ON_ERROR);
            if (! is_array($runtimeManifest)
                || ($runtimeManifest['schema'] ?? null) !== 1
                || ($runtimeManifest['product'] ?? null) !== 'GRAVEL'
                || ($runtimeManifest['edition'] ?? null) !== $edition
                || ($runtimeManifest['package_version'] ?? null) !== $manifest['version']
                || ! is_array($runtimeManifest['files'] ?? null)) {
                throw new RuntimeException('GRAVEL update package runtime manifest has an unexpected product, edition, or version.');
            }

            $files = $runtimeManifest['files'];
            if (count($files) < 10) {
                throw new RuntimeException('GRAVEL update package runtime manifest lists too few files to verify.');
            }

            $seen = [];
            foreach ($files as $entry) {
                if (! is_array($entry) || ! is_string($entry['path'] ?? null) || ! is_string($entry['sha256'] ?? null)) {
                    throw new RuntimeException('GRAVEL update package runtime manifest has a malformed file entry.');
                }
                $path = $entry['path'];
                if (str_contains($path, '\\') || str_starts_with($path, '/') || str_starts_with($path, '../')
                    || preg_match('~(^|/)\.\.(/|$)~', $path) || str_contains($path, "\0")) {
                    throw new RuntimeException("GRAVEL update package runtime manifest has an unsafe path: {$path}");
                }
                if (isset($seen[$path])) {
                    throw new RuntimeException("GRAVEL update package runtime manifest lists a file twice: {$path}");
                }
                $seen[$path] = true;

                if (! isset($names[$path])) {
                    throw new RuntimeException("GRAVEL update package is missing a file listed in runtime/manifest.json: {$path}");
                }

                $actualSize = (int) ($names[$path]['size'] ?? -1);
                if (isset($entry['bytes']) && $actualSize !== (int) $entry['bytes']) {
                    throw new RuntimeException("GRAVEL update package file size does not match runtime/manifest.json: {$path}");
                }

                $actualHash = hash_final($this->hashEntry($archive, $path, $actualSize));
                if (! hash_equals(strtolower((string) $entry['sha256']), $actualHash)) {
                    throw new RuntimeException("GRAVEL update package file checksum does not match runtime/manifest.json: {$path}");
                }
            }

            foreach (array_keys($names) as $name) {
                if ($name === 'runtime/manifest.json') {
                    continue;
                }
                if ($this->isInstallablePath($name) && ! isset($seen[$name])) {
                    throw new RuntimeException("GRAVEL update package contains a file not listed in runtime/manifest.json: {$name}");
                }
            }
        } finally {
            $archive->close();
        }
    }

    private function isInstallablePath(string $name): bool
    {
        if (in_array($name, self::ALLOWED_TOP_LEVEL_FILES, true)) {
            return true;
        }
        $slash = strpos($name, '/');
        if ($slash === false) {
            return false;
        }

        return in_array(substr($name, 0, $slash), self::ALLOWED_TOP_LEVEL_DIRECTORIES, true);
    }

    private function entryContents(ZipArchive $archive, string $name): string
    {
        $stream = $archive->getStream($name);
        if ($stream === false) {
            throw new RuntimeException("GRAVEL update package could not read {$name}.");
        }

        try {
            $contents = stream_get_contents($stream);
        } finally {
            fclose($stream);
        }

        if ($contents === false) {
            throw new RuntimeException("GRAVEL update package could not read {$name}.");
        }

        return $contents;
    }

    /**
     * @return \HashContext
     */
    private function hashEntry(ZipArchive $archive, string $path, int $expectedSize): \HashContext
    {
        $stream = $archive->getStream($path);
        if ($stream === false) {
            throw new RuntimeException("GRAVEL update package could not read {$path}.");
        }

        $context = hash_init('sha256');
        $read = 0;
        try {
            while (! feof($stream)) {
                $chunk = fread($stream, 1024 * 1024);
                if ($chunk === false) {
                    throw new RuntimeException("GRAVEL update package could not read {$path}.");
                }
                $read += strlen($chunk);
                if ($read > $expectedSize) {
                    throw new RuntimeException("GRAVEL update package file is larger than declared: {$path}");
                }
                hash_update($context, $chunk);
            }
        } finally {
            fclose($stream);
        }

        if ($read !== $expectedSize) {
            throw new RuntimeException("GRAVEL update package file size does not match runtime/manifest.json: {$path}");
        }

        return $context;
    }
}
