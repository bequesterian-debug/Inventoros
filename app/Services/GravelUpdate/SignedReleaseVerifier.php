<?php

declare(strict_types=1);

namespace App\Services\GravelUpdate;

use RuntimeException;

/** Verifies a GRAVEL-signed release manifest and its referenced package. */
final class SignedReleaseVerifier
{
    /**
     * Manifest JSON must be signed as its exact UTF-8 bytes; signature is base64 Ed25519.
     * Required keys: product, version, edition, package, sha256, release_notes.
     *
     * @return array<string, mixed>
     */
    public function verify(string $manifestBytes, string $signatureBase64, string $packagePath, string $edition, string $currentVersion, string $publicKeyBase64): array
    {
        if (! function_exists('sodium_crypto_sign_verify_detached')) {
            throw new RuntimeException('libsodium is required to verify GRAVEL updates.');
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

        if (! preg_match('/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/', $currentVersion)
            || version_compare($manifest['version'], $currentVersion, '<=')) {
            throw new RuntimeException('GRAVEL update version is not newer than the installed version. Downgrades and replays are refused.');
        }

        if (isset($manifest['minimum_version'])
            && (! is_string($manifest['minimum_version'])
                || ! preg_match('/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/', $manifest['minimum_version'])
                || version_compare($currentVersion, $manifest['minimum_version'], '<'))) {
            throw new RuntimeException('This GRAVEL update requires an intermediate version before it can be installed.');
        }

        $actualHash = is_file($packagePath) ? hash_file('sha256', $packagePath) : false;
        if (! is_string($actualHash) || ! hash_equals(strtolower($manifest['sha256']), $actualHash)) {
            throw new RuntimeException('GRAVEL update package checksum does not match its signed manifest.');
        }

        if (basename($packagePath) !== $manifest['package']) {
            throw new RuntimeException('GRAVEL update package filename does not match its signed manifest.');
        }

        if (! class_exists(\ZipArchive::class)) {
            throw new RuntimeException('The ZIP extension is required to validate GRAVEL update packages.');
        }

        $archive = new \ZipArchive();
        if ($archive->open($packagePath, \ZipArchive::CHECKCONS) !== true || $archive->numFiles === 0 || $archive->numFiles > 50000) {
            throw new RuntimeException('GRAVEL update package is incomplete or is not a valid ZIP archive.');
        }

        try {
            $uncompressedBytes = 0;
            for ($index = 0; $index < $archive->numFiles; $index++) {
                $entry = $archive->getNameIndex($index);
                $stats = $archive->statIndex($index);
                $uncompressedBytes += (int) ($stats['size'] ?? 0);
                if ($uncompressedBytes > 2_147_483_648) {
                    throw new RuntimeException('GRAVEL update package expands beyond the allowed size.');
                }

                if (! is_string($entry) || str_contains($entry, "\\") || str_starts_with($entry, '/')
                    || preg_match('/^[A-Za-z]:/', $entry)
                    || preg_match('~(^|/)\.\.(/|$)~', $entry)) {
                    throw new RuntimeException('GRAVEL update package contains an unsafe archive path.');
                }
            }
        } finally {
            $archive->close();
        }

        return $manifest;
    }
}
