<?php

declare(strict_types=1);

namespace App\Services\GravelUpdate;

use Illuminate\Support\Facades\Http;
use Psr\Http\Message\StreamInterface;
use RuntimeException;

/**
 * Downloads a release package to temporary storage with HTTPS and host checks,
 * size limits, resume of partial files, retries, and full verification before
 * the package is moved into the prepared package folder.
 */
final class PackageDownloader
{
    public function __construct(
        private readonly SignedReleaseVerifier $verifier,
        private readonly UpdateStateStore $store,
    ) {
    }

    /**
     * @param  array<string, mixed>  $available  Release entry from ReleaseFeedService
     * @return array{path: string, size: int, sha256: string}
     */
    public function download(array $available): array
    {
        $url = (string) ($available['download_url'] ?? '');
        $package = (string) ($available['package'] ?? '');
        $expectedHash = strtolower((string) ($available['sha256'] ?? ''));
        $manifestBytes = (string) ($available['manifest'] ?? '');
        $signature = (string) ($available['signature'] ?? '');
        $edition = (string) ($available['edition'] ?? '');
        $version = (string) ($available['version'] ?? '');

        if ($package === '' || ! preg_match('/^gravel-(offline|network)-\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?\.zip$/', $package)) {
            throw new RuntimeException('The release package name is not valid.');
        }
        if (! $this->isAllowedUrl($url)) {
            throw new RuntimeException('The package download URL is not an allowed HTTPS URL.');
        }

        $this->store->ensureDirectory();
        $downloadDir = $this->store->downloadDirectory();
        $packageDir = $this->store->packageDirectory();
        foreach ([$downloadDir, $packageDir] as $dir) {
            if (! is_dir($dir) && ! @mkdir($dir, 0700, true) && ! is_dir($dir)) {
                throw new RuntimeException("Could not create update folder: {$dir}");
            }
        }

        $partial = $downloadDir.DIRECTORY_SEPARATOR.$package.'.partial';
        $target = $packageDir.DIRECTORY_SEPARATOR.$package;

        // A package already prepared for this exact signed release can be reused.
        if (is_file($target) && hash_file('sha256', $target) === $expectedHash) {
            $this->verifier->verify($manifestBytes, $signature, $target, $edition, $this->currentVersion(), $this->publicKey());

            return ['path' => $target, 'size' => (int) filesize($target), 'sha256' => $expectedHash];
        }

        $maxBytes = (int) config('gravel_updates.max_package_bytes', 2 * 1024 * 1024 * 1024);
        $retries = max(1, (int) config('gravel_updates.download_retries', 3));
        $lastError = null;

        for ($attempt = 1; $attempt <= $retries; $attempt++) {
            try {
                $this->fetchWithResume($url, $partial, $maxBytes);
                $actual = hash_file('sha256', $partial);
                if (! is_string($actual) || ! hash_equals($expectedHash, $actual)) {
                    @unlink($partial);
                    throw new RuntimeException('The downloaded package checksum does not match the signed release manifest.');
                }
                if (file_exists($target)) {
                    @unlink($target);
                }
                if (! @rename($partial, $target)) {
                    throw new RuntimeException('Could not move the verified package into the prepared package folder.');
                }
                try {
                    $this->verifier->verify($manifestBytes, $signature, $target, $edition, $this->currentVersion(), $this->publicKey());
                } catch (\Throwable $verifyError) {
                    @unlink($target);
                    throw $verifyError;
                }

                return ['path' => $target, 'size' => (int) filesize($target), 'sha256' => $expectedHash];
            } catch (\Throwable $e) {
                $lastError = $e;
                if ($attempt < $retries) {
                    if (app()->environment('testing')) {
                        usleep(0);
                    } else {
                        usleep(250000 * $attempt);
                    }
                }
            }
        }

        throw new RuntimeException('Package download failed after '.$retries.' attempt(s): '.($lastError?->getMessage() ?? 'unknown error'), 0, $lastError);
    }

    private function fetchWithResume(string $url, string $partial, int $maxBytes): void
    {
        $existing = is_file($partial) ? (int) filesize($partial) : 0;
        if ($existing > $maxBytes) {
            @unlink($partial);
            $existing = 0;
        }

        $current = $url;
        $redirects = (int) config('gravel_updates.max_redirects', 3);
        for ($hop = 0; ; $hop++) {
            if (! $this->isAllowedUrl($current)) {
                throw new RuntimeException('The package download redirected to a disallowed URL.');
            }

            $headers = [];
            if ($existing > 0) {
                $headers['Range'] = 'bytes='.$existing.'-';
            }

            $response = Http::withOptions(['allow_redirects' => false, 'stream' => true])
                ->timeout((int) config('gravel_updates.download_timeout_seconds', 300))
                ->withHeaders($headers)
                ->get($current);

            if ($response->redirect()) {
                if ($hop >= $redirects) {
                    throw new RuntimeException('The package download redirected too many times.');
                }
                $location = trim((string) $response->header('Location'));
                if ($location === '') {
                    throw new RuntimeException('The package download redirected without a target.');
                }
                $current = $this->resolveUrl($current, $location);
                continue;
            }

            if ($response->status() === 416 && $existing > 0) {
                // The partial file does not match what the server holds. Start again.
                @unlink($partial);
                throw new RuntimeException('The partial download could not be resumed. It will be downloaded again.');
            }

            if (! $response->successful()) {
                throw new RuntimeException('The package download failed (HTTP '.$response->status().').');
            }

            $status = $response->status();
            if ($existing > 0 && $status === 206) {
                $handle = @fopen($partial, 'ab');
                $written = $existing;
            } else {
                if ($existing > 0) {
                    @unlink($partial);
                }
                $handle = @fopen($partial, 'wb');
                $written = 0;
            }
            if ($handle === false) {
                throw new RuntimeException('Could not write the package download to temporary storage.');
            }

            $declared = $response->header('Content-Length');
            if ($declared !== '' && is_numeric($declared) && ($written + (int) $declared) > $maxBytes) {
                fclose($handle);
                @unlink($partial);
                throw new RuntimeException('The package download exceeds the allowed size.');
            }

            $complete = false;
            try {
                $this->copyBody($response->toPsrResponse()->getBody(), $handle, $written, $maxBytes);
                $complete = true;
            } finally {
                fclose($handle);
                if (! $complete) {
                    // Keep the partial file so the next attempt can resume.
                }
            }

            return;
        }
    }

    /**
     * @param  resource  $handle
     */
    private function copyBody(StreamInterface $body, $handle, int $written, int $maxBytes): void
    {
        while (! $body->eof()) {
            $chunk = $body->read(1024 * 1024);
            if ($chunk === '') {
                continue;
            }
            $written += strlen($chunk);
            if ($written > $maxBytes) {
                throw new RuntimeException('The package download exceeds the allowed size.');
            }
            if (fwrite($handle, $chunk) === false) {
                throw new RuntimeException('Could not write the package download to disk.');
            }
        }
    }

    private function isAllowedUrl(string $url): bool
    {
        $parts = parse_url($url);
        if (! is_array($parts) || strtolower((string) ($parts['scheme'] ?? '')) !== 'https'
            || empty($parts['host']) || isset($parts['user']) || isset($parts['pass']) || isset($parts['fragment'])
            || str_contains($url, '\\')) {
            return false;
        }
        $host = strtolower((string) $parts['host']);
        $allowed = array_map('strtolower', (array) config('gravel_updates.allowed_hosts', []));
        $feedHost = strtolower((string) parse_url((string) config('gravel_updates.feed_url', ''), PHP_URL_HOST));
        if ($feedHost !== '') {
            $allowed[] = $feedHost;
        }

        return in_array($host, $allowed, true);
    }

    private function resolveUrl(string $base, string $location): string
    {
        if (preg_match('#^[a-z][a-z0-9+.-]*://#i', $location)) {
            return $location;
        }
        $parts = parse_url($base);
        $authority = ($parts['host'] ?? '').(isset($parts['port']) ? ':'.$parts['port'] : '');
        if (str_starts_with($location, '//')) {
            return 'https:'.$location;
        }
        if (str_starts_with($location, '/')) {
            return 'https://'.$authority.$location;
        }
        $path = (string) ($parts['path'] ?? '/');
        $directory = substr($path, 0, (int) strrpos($path, '/') + 1);

        return 'https://'.$authority.$directory.$location;
    }

    private function currentVersion(): string
    {
        return \App\Support\AppVersion::current();
    }

    private function publicKey(): string
    {
        return (string) config('gravel_updates.public_key', '');
    }
}
