<?php

declare(strict_types=1);

namespace Tests\Support;

use ZipArchive;

/** Temporary release packages, signed manifests, and feeds for Phase 5 tests. */
final class GravelUpdateTestFixtures
{
    /** @return array{public: string, secret: string} */
    public static function keypair(): array
    {
        $pair = sodium_crypto_sign_keypair();
        $public = base64_encode(sodium_crypto_sign_publickey($pair));
        $secret = base64_encode(sodium_crypto_sign_secretkey($pair));
        sodium_memzero($pair);

        return ['public' => $public, 'secret' => $secret];
    }

    public static function sign(string $message, string $secretBase64): string
    {
        $secret = base64_decode($secretBase64, true);

        return base64_encode(sodium_crypto_sign_detached($message, $secret));
    }

    /**
     * Build a valid GRAVEL package ZIP with runtime/manifest.json hashes.
     *
     * @param  array<string, string>  $overrides
     * @param  array<int, string>  $remove
     * @param  array<string, mixed>  $runtimeOverrides
     */
    public static function package(string $path, string $version, string $edition, array $overrides = [], array $remove = [], array $runtimeOverrides = [], bool $duplicateEntry = false, array $extraFiles = []): string
    {
        $files = [
            'artisan' => "<?php // artisan {$version}\n",
            'GRAVEL_VERSION' => $version."\n",
            'vendor/autoload.php' => "<?php // autoload\n",
            'public/build/manifest.json' => '{"resources/js/app.js":{"file":"assets/app.js"}}',
            'public/index.php' => "<?php // front controller\n",
            'runtime/php/php.exe' => 'fake-php-binary-'.$version,
            'runtime/php/php.ini' => "memory_limit=256M\n",
            'composer.json' => '{"name":"gravel/release"}',
            'composer.lock' => '{"packages":[]}',
            'config/app.php' => "<?php return ['name' => 'GRAVEL'];\n",
            'bootstrap/app.php' => "<?php // bootstrap\n",
            'routes/web.php' => "<?php // routes\n",
            'deployment/windows/GravelNetworkCommon.ps1' => "# fake GravelNetworkCommon.ps1\n",
            'deployment/windows/Watch-GravelPhpCgi.ps1' => "# fake Watch-GravelPhpCgi.ps1\n",
            'deployment/windows/Start-GravelNetwork.ps1' => "# fake Start-GravelNetwork.ps1\n",
            'deployment/windows/Stop-GravelNetwork.ps1' => "# fake Stop-GravelNetwork.ps1\n",
        ];
        if ($edition === 'network') {
            $files['runtime/php/php-cgi.exe'] = 'fake-php-cgi-'.$version;
            $files['runtime/caddy/caddy.exe'] = 'fake-caddy-'.$version;
        }
        foreach ($overrides as $name => $contents) {
            $files[$name] = $contents;
        }
        foreach ($remove as $name) {
            unset($files[$name]);
        }

        $entries = [];
        foreach ($files as $name => $contents) {
            $entries[] = [
                'path' => $name,
                'sha256' => hash('sha256', $contents),
                'bytes' => strlen($contents),
            ];
        }

        $runtimeManifest = array_merge([
            'schema' => 1,
            'product' => 'GRAVEL',
            'edition' => $edition,
            'package_version' => $version,
            'platform' => 'windows-x64',
            'files' => $entries,
        ], $runtimeOverrides);
        $files['runtime/manifest.json'] = json_encode($runtimeManifest, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES);
        foreach ($extraFiles as $name => $contents) {
            $files[$name] = $contents;
        }

        @unlink($path);
        if ($duplicateEntry) {
            $entries = [];
            foreach ($files as $name => $contents) {
                $entries[] = [$name, $contents];
            }
            $entries[] = ['artisan', "<?php // duplicate entry\n"];
            self::writeRawZip($path, $entries);

            return $path;
        }
        $archive = new ZipArchive;
        if ($archive->open($path, ZipArchive::CREATE | ZipArchive::OVERWRITE) !== true) {
            throw new \RuntimeException('Could not create fixture package: '.$path);
        }
        foreach ($files as $name => $contents) {
            $archive->addFromString($name, $contents);
        }
        $archive->close();

        return $path;
    }

    /** @param array<int, array{0: string, 1: string}> $entries */
    private static function writeRawZip(string $path, array $entries): void
    {
        $local = '';
        $central = '';
        $offset = 0;
        $count = 0;
        $dosTime = 0;
        $dosDate = 0x0021;
        foreach ($entries as [$name, $contents]) {
            $crc = crc32($contents);
            $size = strlen($contents);
            $nameLen = strlen($name);
            $localHeader = pack('VvvvvvVVVvv', 0x04034b50, 20, 0x0800, 0, $dosTime, $dosDate, $crc, $size, $size, $nameLen, 0);
            $local .= $localHeader.$name.$contents;
            $central .= pack('VvvvvvvVVVvvvvvVV', 0x02014b50, 20, 20, 0x0800, 0, $dosTime, $dosDate, $crc, $size, $size, $nameLen, 0, 0, 0, 0, 0, $offset).$name;
            $offset += strlen($localHeader) + $nameLen + $size;
            $count++;
        }
        $end = pack('VvvvvVVv', 0x06054b50, 0, 0, $count, $count, strlen($central), $offset, 0);
        file_put_contents($path, $local.$central.$end);
    }

    /**
     * @param  array<string, mixed>  $extra
     * @return array{manifest: string, signature: string, package: string, sha256: string}
     */
    public static function signedRelease(string $directory, string $version, string $edition, array $extra = [], ?string $secret = null, array $packageOverrides = [], array $remove = [], array $runtimeOverrides = [], bool $duplicateEntry = false, array $extraFiles = []): array
    {
        $package = $directory.'/gravel-'.$edition.'-'.$version.'.zip';
        self::package($package, $version, $edition, $packageOverrides, $remove, $runtimeOverrides, $duplicateEntry, $extraFiles);
        $keys = $secret === null ? self::keypair() : ['public' => '', 'secret' => $secret];
        $manifest = array_merge([
            'product' => 'GRAVEL',
            'version' => $version,
            'edition' => $edition,
            'package' => basename($package),
            'sha256' => hash_file('sha256', $package),
            'release_notes' => 'Fixture release '.$version,
        ], $extra);
        $manifestBytes = json_encode($manifest, JSON_UNESCAPED_SLASHES);
        $signature = self::sign($manifestBytes, $keys['secret']);

        return [
            'manifest' => $manifestBytes,
            'signature' => $signature,
            'package' => $package,
            'sha256' => hash_file('sha256', $package),
            'public' => $keys['public'],
        ];
    }

    /**
     * @param  array<int, array{manifest: string, signature: string}>  $entries
     */
    public static function feedJson(string $edition, array $entries, array $extra = []): string
    {
        return json_encode(array_merge([
            'schema' => 1,
            'product' => 'GRAVEL',
            'edition' => $edition,
            'releases' => $entries,
        ], $extra), JSON_UNESCAPED_SLASHES);
    }
}
