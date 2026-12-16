<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Services\GravelUpdate\SignedReleaseVerifier;
use App\Support\AppVersion;
use Illuminate\Support\Str;
use RuntimeException;
use Tests\TestCase;
use ZipArchive;

final class SignedGravelUpdateVerifierTest extends TestCase
{
    private string $directory;

    protected function setUp(): void
    {
        parent::setUp();
        $this->directory = storage_path('framework/testing/gravel-updates-'.Str::uuid());
        mkdir($this->directory, 0770, true);
    }

    protected function tearDown(): void
    {
        foreach (glob($this->directory.'/*') ?: [] as $path) {
            @unlink($path);
        }
        @rmdir($this->directory);
        parent::tearDown();
    }

    public function test_accepts_a_valid_forward_release_for_the_current_edition(): void
    {
        [$manifest, $signature, $package, $publicKey] = $this->signedPackage('3.1.0', 'offline');

        $verified = app(SignedReleaseVerifier::class)->verify($manifest, $signature, $package, 'offline', '3.0.0', $publicKey);

        $this->assertSame('3.1.0', $verified['version']);
    }

    public function test_network_gravel_reads_its_own_version_marker(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $this->assertSame(trim(file_get_contents(base_path('GRAVEL_VERSION'))), AppVersion::current());

        config(['gravel.edition' => null]);
        $this->assertSame(trim(file_get_contents(base_path('VERSION'))), AppVersion::current());
    }

    public function test_rejects_downgrades_and_same_version_replays(): void
    {
        foreach (['2.9.9', '3.0.0'] as $target) {
            [$manifest, $signature, $package, $publicKey] = $this->signedPackage($target, 'offline');

            try {
                app(SignedReleaseVerifier::class)->verify($manifest, $signature, $package, 'offline', '3.0.0', $publicKey);
                $this->fail('A downgrade or replay must not verify.');
            } catch (RuntimeException $exception) {
                $this->assertStringContainsString('not newer', $exception->getMessage());
            }
        }
    }

    public function test_rejects_wrong_editions_tampered_manifests_and_corrupt_or_partial_packages(): void
    {
        [$manifest, $signature, $package, $publicKey] = $this->signedPackage('3.1.0', 'offline');
        $verifier = app(SignedReleaseVerifier::class);

        try {
            $verifier->verify($manifest, $signature, $package, 'network', '3.0.0', $publicKey);
            $this->fail('An offline package must not verify for network edition.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('another edition', $exception->getMessage());
        }

        try {
            $verifier->verify($manifest.' ', $signature, $package, 'offline', '3.0.0', $publicKey);
            $this->fail('Changing signed bytes must invalidate the signature.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('signature is invalid', $exception->getMessage());
        }

        file_put_contents($package, 'truncated download');
        try {
            $verifier->verify($manifest, $signature, $package, 'offline', '3.0.0', $publicKey);
            $this->fail('A partial download must fail checksum verification.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('checksum', $exception->getMessage());
        }
    }

    public function test_rejects_zip_paths_that_escape_the_install_root(): void
    {
        [$manifest, $signature, $package, $publicKey] = $this->signedPackage('3.1.0', 'offline', '../outside.php');

        try {
            app(SignedReleaseVerifier::class)->verify($manifest, $signature, $package, 'offline', '3.0.0', $publicKey);
            $this->fail('Unsafe archive paths must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('unsafe archive path', $exception->getMessage());
        }
    }

    /** @return array{string, string, string, string} */
    private function signedPackage(string $version, string $edition, string $entry = 'artisan'): array
    {
        $package = $this->directory.'/gravel-'.$edition.'-'.$version.'.zip';
        $archive = new ZipArchive();
        $archive->open($package, ZipArchive::CREATE | ZipArchive::OVERWRITE);
        $archive->addFromString($entry, '<?php // fixture');
        $archive->close();

        $pair = sodium_crypto_sign_keypair();
        $publicKey = base64_encode(sodium_crypto_sign_publickey($pair));
        $secretKey = sodium_crypto_sign_secretkey($pair);
        $manifest = json_encode([
            'product' => 'GRAVEL',
            'version' => $version,
            'edition' => $edition,
            'package' => basename($package),
            'sha256' => hash_file('sha256', $package),
            'release_notes' => 'Fixture release',
        ], JSON_THROW_ON_ERROR);
        $signature = base64_encode(sodium_crypto_sign_detached($manifest, $secretKey));
        sodium_memzero($secretKey);
        sodium_memzero($pair);

        return [$manifest, $signature, $package, $publicKey];
    }
}
