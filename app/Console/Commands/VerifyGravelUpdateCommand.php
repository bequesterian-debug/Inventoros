<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Services\GravelUpdate\SignedReleaseVerifier;
use App\Support\AppVersion;
use Illuminate\Console\Command;
use Throwable;

final class VerifyGravelUpdateCommand extends Command
{
    protected $signature = 'gravel:update-verify {manifest : Signed JSON manifest path} {signature : Detached signature path} {package : ZIP package path}';
    protected $description = 'Verify a GRAVEL update manifest signature and package checksum';

    public function handle(SignedReleaseVerifier $verifier): int
    {
        $key = (string) config('gravel_updates.public_key', '');
        if ($key === '') {
            $this->error('GRAVEL_UPDATE_PUBLIC_KEY is not configured; GRAVEL updates are disabled until an official signing key is pinned.');
            return self::FAILURE;
        }

        try {
            $manifest = $verifier->verify(
                (string) file_get_contents((string) $this->argument('manifest')),
                (string) file_get_contents((string) $this->argument('signature')),
                (string) $this->argument('package'),
                (string) config('gravel_updates.edition'),
                AppVersion::current(),
                $key,
            );
            $this->info("Verified GRAVEL {$manifest['edition']} update {$manifest['version']} ({$manifest['sha256']}).");
            return self::SUCCESS;
        } catch (Throwable $error) {
            $this->error($error->getMessage());
            return self::FAILURE;
        }
    }
}
