<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Services\GravelUpdate\SignedReleaseVerifier;
use App\Support\AppVersion;
use Illuminate\Support\Str;
use RuntimeException;
use Tests\Support\GravelUpdateTestFixtures as Fixtures;
use Tests\TestCase;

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
        $release = $this->signedPackage('3.1.0', 'offline');

        $verified = app(SignedReleaseVerifier::class)->verify($release['manifest'], $release['signature'], $release['package'], 'offline', '3.0.0', $release['public']);

        $this->assertSame('3.1.0', $verified['version']);
    }

    public function test_accepts_a_valid_network_package_with_caddy_and_php_cgi(): void
    {
        $release = $this->signedPackage('3.1.0', 'network');

        $verified = app(SignedReleaseVerifier::class)->verify($release['manifest'], $release['signature'], $release['package'], 'network', '3.0.0', $release['public']);

        $this->assertSame('network', $verified['edition']);
    }

    public function test_verify_manifest_works_without_a_package_for_feed_listing(): void
    {
        $release = $this->signedPackage('3.1.0', 'offline');
        $manifest = app(SignedReleaseVerifier::class)->verifyManifest($release['manifest'], $release['signature'], 'offline', '3.0.0', $release['public']);
        $this->assertSame('3.1.0', $manifest['version']);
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
            $release = $this->signedPackage($target, 'offline');

            try {
                app(SignedReleaseVerifier::class)->verify($release['manifest'], $release['signature'], $release['package'], 'offline', '3.0.0', $release['public']);
                $this->fail('A downgrade or replay must not verify.');
            } catch (RuntimeException $exception) {
                $this->assertStringContainsString('not newer', $exception->getMessage());
            }
        }
    }

    public function test_rejects_wrong_editions_tampered_manifests_and_corrupt_or_partial_packages(): void
    {
        $release = $this->signedPackage('3.1.0', 'offline');
        $verifier = app(SignedReleaseVerifier::class);

        try {
            $verifier->verify($release['manifest'], $release['signature'], $release['package'], 'network', '3.0.0', $release['public']);
            $this->fail('An offline package must not verify for network edition.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('another edition', $exception->getMessage());
        }

        try {
            $verifier->verify($release['manifest'].' ', $release['signature'], $release['package'], 'offline', '3.0.0', $release['public']);
            $this->fail('Changing signed bytes must invalidate the signature.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('signature is invalid', $exception->getMessage());
        }

        file_put_contents($release['package'], 'truncated download');
        try {
            $verifier->verify($release['manifest'], $release['signature'], $release['package'], 'offline', '3.0.0', $release['public']);
            $this->fail('A partial download must fail checksum verification.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('checksum', $exception->getMessage());
        }
    }

    public function test_rejects_zip_paths_that_escape_the_install_root(): void
    {
        $release = $this->signedPackage('3.1.0', 'offline', ['../outside.php' => '<?php // outside']);

        try {
            app(SignedReleaseVerifier::class)->verify($release['manifest'], $release['signature'], $release['package'], 'offline', '3.0.0', $release['public']);
            $this->fail('Unsafe archive paths must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('unsafe archive path', $exception->getMessage());
        }
    }

    public function test_rejects_runtime_manifest_file_hash_mismatch(): void
    {
        $release = $this->signedPackage('3.1.0', 'offline', ['artisan' => "<?php // tampered\n"], [], ['files' => [
            ['path' => 'artisan', 'sha256' => str_repeat('a', 64), 'bytes' => 19],
        ]]);

        try {
            app(SignedReleaseVerifier::class)->verify($release['manifest'], $release['signature'], $release['package'], 'offline', '3.0.0', $release['public']);
            $this->fail('A file that does not match runtime/manifest.json must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('runtime manifest', strtolower($exception->getMessage()));
        }
    }

    public function test_rejects_runtime_manifest_wrong_edition_and_missing_required_entries(): void
    {
        $wrongEdition = $this->signedPackage('3.1.0', 'offline', [], [], ['edition' => 'network']);
        try {
            app(SignedReleaseVerifier::class)->verify($wrongEdition['manifest'], $wrongEdition['signature'], $wrongEdition['package'], 'offline', '3.0.0', $wrongEdition['public']);
            $this->fail('A runtime manifest for another edition must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('unexpected product, edition, or version', $exception->getMessage());
        }

        $missingArtisan = $this->signedPackage('3.1.0', 'offline', [], ['artisan']);
        try {
            app(SignedReleaseVerifier::class)->verify($missingArtisan['manifest'], $missingArtisan['signature'], $missingArtisan['package'], 'offline', '3.0.0', $missingArtisan['public']);
            $this->fail('A package missing required files must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('incomplete', $exception->getMessage());
        }

        $requiredDeploymentFiles = [
            'deployment/windows/GravelNetworkCommon.ps1',
            'deployment/windows/Watch-GravelPhpCgi.ps1',
            'deployment/windows/Start-GravelNetwork.ps1',
            'deployment/windows/Stop-GravelNetwork.ps1',
        ];
        foreach (['offline', 'network'] as $edition) {
            foreach ($requiredDeploymentFiles as $requiredDeploymentFile) {
                $missingDeployment = $this->signedPackage('3.1.0', $edition, [], [$requiredDeploymentFile]);
                try {
                    app(SignedReleaseVerifier::class)->verify($missingDeployment['manifest'], $missingDeployment['signature'], $missingDeployment['package'], $edition, '3.0.0', $missingDeployment['public']);
                    $this->fail('A package missing a required deployment file must be rejected: '.$edition.' '.$requiredDeploymentFile);
                } catch (RuntimeException $exception) {
                    $this->assertStringContainsString('incomplete', $exception->getMessage());
                    $this->assertStringContainsString($requiredDeploymentFile, $exception->getMessage());
                }
            }

            foreach ($requiredDeploymentFiles as $requiredDeploymentFile) {
                $modifiedDeployment = $this->signedPackage('3.1.0', $edition, [], [], [], false, [
                    $requiredDeploymentFile => "# tampered after runtime manifest hash\n",
                ]);
                try {
                    app(SignedReleaseVerifier::class)->verify($modifiedDeployment['manifest'], $modifiedDeployment['signature'], $modifiedDeployment['package'], $edition, '3.0.0', $modifiedDeployment['public']);
                    $this->fail('A package with a modified required deployment file must be rejected: '.$edition.' '.$requiredDeploymentFile);
                } catch (RuntimeException $exception) {
                    $this->assertStringContainsString('runtime/manifest.json', strtolower($exception->getMessage()));
                }
            }
        }
    }

    public function test_rejects_forbidden_paths_and_version_marker_mismatch(): void
    {
        $envPackage = $this->signedPackage('3.1.0', 'offline', ['.env' => 'APP_KEY=secret']);
        try {
            app(SignedReleaseVerifier::class)->verify($envPackage['manifest'], $envPackage['signature'], $envPackage['package'], 'offline', '3.0.0', $envPackage['public']);
            $this->fail('A package with .env must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('forbidden path', $exception->getMessage());
        }

        $badVersion = $this->signedPackage('3.1.0', 'offline', ['GRAVEL_VERSION' => "9.9.9\n"]);
        try {
            app(SignedReleaseVerifier::class)->verify($badVersion['manifest'], $badVersion['signature'], $badVersion['package'], 'offline', '3.0.0', $badVersion['public']);
            $this->fail('A package whose version marker does not match must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('GRAVEL_VERSION does not match', $exception->getMessage());
        }
    }

    public function test_rejects_unlisted_installable_files(): void
    {
        $release = $this->signedPackage('3.1.0', 'offline', [], [], [], false, [
            'app/Release/Unlisted.php' => "<?php // unlisted\n",
        ]);

        try {
            app(SignedReleaseVerifier::class)->verify($release['manifest'], $release['signature'], $release['package'], 'offline', '3.0.0', $release['public']);
            $this->fail('An unlisted installable package file must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertStringContainsString('not listed in runtime/manifest.json', $exception->getMessage());
        }
    }

    public function test_rejects_duplicate_zip_entries_and_file_directory_collisions(): void
    {
        $duplicate = $this->signedPackage('3.1.0', 'offline', [], [], [], true);

        try {
            app(SignedReleaseVerifier::class)->verify($duplicate['manifest'], $duplicate['signature'], $duplicate['package'], 'offline', '3.0.0', $duplicate['public']);
            $this->fail('A duplicate ZIP entry must be rejected.');
        } catch (RuntimeException $exception) {
            $this->assertMatchesRegularExpression('/duplicate|collision/i', $exception->getMessage());
        }
    }

    /** @return array{manifest: string, signature: string, package: string, public: string} */
    private function signedPackage(string $version, string $edition, array $overrides = [], array $remove = [], array $runtimeOverrides = [], bool $duplicateEntry = false, array $extraFiles = []): array
    {
        $keys = Fixtures::keypair();
        $release = Fixtures::signedRelease($this->directory, $version, $edition, [], $keys['secret'], $overrides, $remove, $runtimeOverrides, $duplicateEntry, $extraFiles);

        return [
            'manifest' => $release['manifest'],
            'signature' => $release['signature'],
            'package' => $release['package'],
            'public' => $keys['public'],
        ];
    }
}
