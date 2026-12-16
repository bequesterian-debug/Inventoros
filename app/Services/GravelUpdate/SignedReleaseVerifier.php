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
    public function verify(string $manifestBytes, string $signatureBase64, string $packagePath, string $edition, string $publicKeyBase64): array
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
            || ! preg_match('/^gravel-'.preg_quote($edition, '/').'-[A-Za-z0-9.+-]+\.zip$/', $manifest['package'])
            || ! is_string($manifest['sha256'] ?? null)
            || ! preg_match('/^[a-f0-9]{64}$/i', $manifest['sha256'])
            || ! is_string($manifest['release_notes'] ?? null)) {
            throw new RuntimeException('GRAVEL release manifest is malformed or targets another edition.');
        }

        if (! is_file($packagePath) || ! hash_equals(strtolower($manifest['sha256']), hash_file('sha256', $packagePath))) {
            throw new RuntimeException('GRAVEL update package checksum does not match its signed manifest.');
        }

        return $manifest;
    }
}
