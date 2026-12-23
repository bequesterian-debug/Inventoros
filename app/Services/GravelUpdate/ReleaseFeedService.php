<?php

declare(strict_types=1);

namespace App\Services\GravelUpdate;

use App\Support\AppVersion;
use App\Support\GravelEdition;
use Illuminate\Support\Facades\Http;
use RuntimeException;

/**
 * Reads a configurable HTTPS signed JSON release feed.
 *
 * Feed format (schema 1):
 * {
 *   "schema": 1, "product": "GRAVEL", "edition": "network",
 *   "releases": [ { "manifest": "<exact signed UTF-8 JSON bytes>", "signature": "<base64 Ed25519>" } ]
 * }
 * Each release manifest is signed as its exact bytes. The feed container itself
 * is not trusted: an edited feed cannot forge a signed release.
 */
final class ReleaseFeedService
{
    public function __construct(
        private readonly SignedReleaseVerifier $verifier,
        private readonly UpdateStateStore $store,
    ) {
    }

    /**
     * @return array<string, mixed>
     */
    public function check(): array
    {
        $edition = GravelEdition::current();
        $current = AppVersion::current();
        $feedUrl = trim((string) config('gravel_updates.feed_url', ''));
        $publicKey = trim((string) config('gravel_updates.public_key', ''));

        if (! in_array($edition, ['offline', 'network'], true)) {
            return [
                'configured' => false,
                'available' => null,
                'up_to_date' => false,
                'error' => 'GRAVEL updates are not available in this product edition.',
                'rejected' => [],
            ];
        }

        if ($feedUrl === '' || $publicKey === '') {
            return [
                'configured' => false,
                'edition' => $edition,
                'installed_version' => $current,
                'available' => null,
                'up_to_date' => false,
                'error' => 'No release feed or signing public key is configured. Updates are disabled.',
                'rejected' => [],
                'checked_at' => gmdate('Y-m-d\TH:i:s\Z'),
            ];
        }

        if (! $this->isAllowedUrl($feedUrl)) {
            return [
                'configured' => true,
                'edition' => $edition,
                'installed_version' => $current,
                'available' => null,
                'up_to_date' => false,
                'error' => 'The release feed URL must be an HTTPS URL with no credentials or fragment.',
                'rejected' => [],
                'checked_at' => gmdate('Y-m-d\TH:i:s\Z'),
            ];
        }

        $result = [
            'configured' => true,
            'edition' => $edition,
            'installed_version' => $current,
            'feed_url' => $feedUrl,
            'available' => null,
            'releases' => [],
            'rejected' => [],
            'up_to_date' => false,
            'error' => null,
            'checked_at' => gmdate('Y-m-d\TH:i:s\Z'),
        ];

        try {
            $body = $this->fetchFeed($feedUrl);
            $feed = json_decode($body, true, 64, JSON_THROW_ON_ERROR);
            if (! is_array($feed)
                || ($feed['schema'] ?? null) !== 1
                || ($feed['product'] ?? null) !== 'GRAVEL'
                || ($feed['edition'] ?? null) !== $edition
                || ! is_array($feed['releases'] ?? null)) {
                throw new RuntimeException('The GRAVEL release feed is malformed or targets another edition.');
            }

            $highestApplied = $this->store->highestAppliedVersion();
            $floorVersion = $current;
            if ($highestApplied !== null && version_compare($highestApplied, $floorVersion, '>')) {
                $floorVersion = $highestApplied;
            }

            foreach ($feed['releases'] as $index => $entry) {
                if (! is_array($entry) || ! is_string($entry['manifest'] ?? null) || ! is_string($entry['signature'] ?? null)) {
                    $result['rejected'][] = ['index' => $index, 'reason' => 'Release entry is missing manifest or signature.'];
                    continue;
                }

                try {
                    $manifest = $this->verifier->verifyManifest($entry['manifest'], $entry['signature'], $edition, $current, $publicKey);
                    if ($highestApplied !== null && version_compare($manifest['version'], $highestApplied, '<=')) {
                        throw new RuntimeException('Release version is not newer than the highest version already applied. Replays are refused.');
                    }
                    $result['releases'][] = $this->manifestSummary($manifest, $entry, $feedUrl);
                } catch (\Throwable $e) {
                    $result['rejected'][] = ['index' => $index, 'reason' => $e->getMessage()];
                }
            }

            $best = null;
            foreach ($result['releases'] as $release) {
                if ($best === null || version_compare($release['version'], $best['version'], '>')) {
                    $best = $release;
                }
            }

            if ($best !== null) {
                $result['available'] = $best;
                $result['up_to_date'] = false;
            } else {
                $result['up_to_date'] = true;
                if ($result['rejected'] !== [] && count($result['rejected']) === count($feed['releases'])) {
                    $result['error'] = 'No release in the feed passed verification for this edition and version.';
                }
            }
        } catch (\Throwable $e) {
            $result['error'] = $e->getMessage();
            $result['up_to_date'] = false;
        }

        return $result;
    }

    /**
     * @param  array<string, mixed>  $entry
     * @param  array<string, mixed>  $manifest
     * @return array<string, mixed>
     */
    private function manifestSummary(array $manifest, array $entry, string $feedUrl): array
    {
        $packageUrl = $manifest['download_url'] ?? null;
        if (! is_string($packageUrl) || trim($packageUrl) === '') {
            $feedPath = (string) parse_url($feedUrl, PHP_URL_PATH);
            $directory = rtrim(str_replace('\\', '/', dirname($feedPath)), '/');
            $packageUrl = sprintf(
                '%s://%s%s/%s',
                (string) parse_url($feedUrl, PHP_URL_SCHEME),
                (string) parse_url($feedUrl, PHP_URL_HOST).((parse_url($feedUrl, PHP_URL_PORT) !== null) ? ':'.parse_url($feedUrl, PHP_URL_PORT) : ''),
                $directory === '/' ? '' : $directory,
                $manifest['package'],
            );
        }

        return [
            'version' => $manifest['version'],
            'edition' => $manifest['edition'],
            'package' => $manifest['package'],
            'sha256' => $manifest['sha256'],
            'release_notes' => $manifest['release_notes'],
            'minimum_version' => $manifest['minimum_version'] ?? null,
            'download_url' => $packageUrl,
            'manifest' => $entry['manifest'],
            'signature' => $entry['signature'],
        ];
    }

    private function fetchFeed(string $url): string
    {
        $response = Http::withOptions(['allow_redirects' => false])
            ->timeout((int) config('gravel_updates.feed_timeout_seconds', 20))
            ->get($url);

        $redirects = (int) config('gravel_updates.max_redirects', 3);
        $hop = 0;
        while ($response->redirect()) {
            if ($hop >= $redirects) {
                throw new RuntimeException('The release feed redirected too many times.');
            }
            $location = trim((string) $response->header('Location'));
            if ($location === '') {
                throw new RuntimeException('The release feed redirected without a target.');
            }
            $url = $this->resolveUrl($url, $location);
            if (! $this->isAllowedUrl($url)) {
                throw new RuntimeException('The release feed redirected to a disallowed URL.');
            }
            $response = Http::withOptions(['allow_redirects' => false])
                ->timeout((int) config('gravel_updates.feed_timeout_seconds', 20))
                ->get($url);
            $hop++;
        }

        if (! $response->successful()) {
            throw new RuntimeException('The release feed request failed (HTTP '.$response->status().').');
        }

        $body = $response->body();
        if (strlen($body) > (int) config('gravel_updates.max_feed_bytes', 512 * 1024)) {
            throw new RuntimeException('The release feed is larger than the allowed size.');
        }

        return $body;
    }

    public function isAllowedUrl(string $url): bool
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
}
