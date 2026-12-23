<?php

declare(strict_types=1);

namespace App\Services\GravelUpdate;

use App\Support\AppVersion;
use App\Support\GravelEdition;
use RuntimeException;

/**
 * GRAVEL update status, checking, download/verify, and local package import.
 *
 * It never installs an update. Installation is done by a local operator with
 * deployment\windows\Apply-GravelUpdate.ps1.
 */
final class GravelUpdateService
{
    public function __construct(
        private readonly SignedReleaseVerifier $verifier,
        private readonly ReleaseFeedService $feed,
        private readonly PackageDownloader $downloader,
        private readonly UpdateStateStore $store,
    ) {
    }

    /**
     * @return array<string, mixed>
     */
    public function status(): array
    {
        $edition = GravelEdition::current();
        $this->store->ensureDirectory();
        $state = $this->store->detectInterrupted();

        return [
            'edition' => $edition,
            'installed_version' => AppVersion::current(),
            'configured' => ! GravelEdition::isOffline()
                && trim((string) config('gravel_updates.feed_url', '')) !== ''
                && trim((string) config('gravel_updates.public_key', '')) !== '',
            'feed_url' => (string) config('gravel_updates.feed_url', ''),
            'state' => $state,
            'log' => $this->store->readLog(80),
            'data_loss_notice' => UpdateStateStore::dataLossNotice(),
            'operator_script' => $this->operatorScriptPath(),
        ];
    }

    /**
     * @return array<string, mixed>
     */
    public function checkForUpdates(): array
    {
        if (GravelEdition::isOffline()) {
            throw new RuntimeException('Release feed checks are disabled in the Offline Edition. Import a signed update folder from USB or local disk instead.');
        }
        $this->store->ensureDirectory();
        $state = $this->store->detectInterrupted();
        $result = $this->feed->check();

        $state['edition'] = GravelEdition::current();
        $state['installed_version'] = AppVersion::current();
        $state['last_check'] = [
            'checked_at' => $result['checked_at'] ?? gmdate('Y-m-d\TH:i:s\Z'),
            'configured' => (bool) ($result['configured'] ?? false),
            'up_to_date' => (bool) ($result['up_to_date'] ?? false),
            'error' => $result['error'] ?? null,
            'rejected_count' => count((array) ($result['rejected'] ?? [])),
        ];
        $state['available'] = $result['available'] ?? null;

        $this->store->appendLog(
            $result['error'] !== null
                ? 'Update check: '.$result['error']
                : (($result['available']['version'] ?? null) !== null
                    ? 'Update check: version '.$result['available']['version'].' is available.'
                    : 'Update check: no newer release is available.'),
            ($result['error'] !== null) ? 'WARN' : 'INFO'
        );
        $this->store->write($state);

        return $result;
    }

    /**
     * Download and verify the available release. This prepares a package for
     * the local operator and does not change application files or the database.
     *
     * @return array<string, mixed>
     */
    public function downloadAvailable(): array
    {
        if (GravelEdition::isOffline()) {
            throw new RuntimeException('Release downloads are disabled in the Offline Edition. Import a signed update folder from USB or local disk instead.');
        }
        $this->store->ensureDirectory();
        $state = $this->store->detectInterrupted();
        if (! empty($state['in_progress'])) {
            throw new RuntimeException('An update operation is in progress. Wait for it to finish.');
        }
        $available = $state['available'] ?? null;
        if (! is_array($available) || empty($available['version'])) {
            throw new RuntimeException('No verified update is available. Check for updates first.');
        }
        if (($available['edition'] ?? null) !== GravelEdition::current()) {
            throw new RuntimeException('The available release is for another edition.');
        }

        $highest = $this->store->highestAppliedVersion();
        if ($highest !== null && version_compare((string) $available['version'], $highest, '<=')) {
            throw new RuntimeException('This release is not newer than the highest version already applied. Replays are refused.');
        }

        $state['phase'] = 'downloading';
        $state['progress'] = 'Downloading and verifying '.$available['package'];
        $state['error'] = null;
        $this->store->write($state);
        $this->store->appendLog('Download started for '.$available['package'].'.');

        try {
            $package = $this->downloader->download($available);
        } catch (\Throwable $e) {
            $state['phase'] = 'failed';
            $state['progress'] = null;
            $state['error'] = $e->getMessage();
            $this->store->write($state);
            $this->store->appendLog('Download failed: '.$e->getMessage(), 'ERROR');
            throw $e;
        }

        $prepared = [
            'version' => $available['version'],
            'edition' => $available['edition'],
            'package' => $available['package'],
            'package_path' => $package['path'],
            'sha256' => $package['sha256'],
            'size' => $package['size'],
            'manifest' => $available['manifest'],
            'signature' => $available['signature'],
            'verified' => true,
            'prepared_at' => gmdate('Y-m-d\TH:i:s\Z'),
        ];
        $state['prepared'] = $prepared;
        $state['phase'] = 'ready';
        $state['progress'] = null;
        $state['error'] = null;
        $this->store->write($state);
        $this->store->appendLog('Package verified and prepared: '.$prepared['package'].' ('.$prepared['size'].' bytes). Installation still requires the local operator script.');

        return ['success' => true, 'prepared' => $prepared];
    }

    /**
     * Offline Edition: import a signed update folder from USB or local disk.
     * The folder must contain manifest.json, manifest.json.sig, and the
     * package file named in the signed manifest.
     *
     * @return array<string, mixed>
     */
    public function importLocalFolder(string $folder): array
    {
        if (! GravelEdition::isOffline()) {
            throw new RuntimeException('Local package import is only available in the Offline Edition. Use the release feed instead.');
        }
        $this->store->ensureDirectory();
        $state = $this->store->detectInterrupted();
        if (! empty($state['in_progress'])) {
            throw new RuntimeException('An update operation is in progress. Wait for it to finish.');
        }
        if ($folder === '' || ! is_dir($folder)) {
            throw new RuntimeException('The selected update folder was not found.');
        }
        $folder = rtrim($folder, "\\/");
        $manifestPath = $folder.DIRECTORY_SEPARATOR.'manifest.json';
        $signaturePath = $folder.DIRECTORY_SEPARATOR.'manifest.json.sig';
        if (! is_file($manifestPath) || ! is_file($signaturePath)) {
            throw new RuntimeException('The update folder must contain manifest.json and manifest.json.sig.');
        }
        $manifestBytes = (string) file_get_contents($manifestPath);
        $signature = trim((string) file_get_contents($signaturePath));
        $publicKey = trim((string) config('gravel_updates.public_key', ''));
        if ($publicKey === '') {
            throw new RuntimeException('No GRAVEL update signing public key is configured. Updates are disabled.');
        }

        $edition = 'offline';
        $decoded = json_decode($manifestBytes, true);
        if (! is_array($decoded) || ! is_string($decoded['package'] ?? null)
            || ! preg_match('/^[A-Za-z0-9._-]+\.zip$/', $decoded['package'])) {
            throw new RuntimeException('The update manifest is malformed.');
        }
        $packagePath = $folder.DIRECTORY_SEPARATOR.$decoded['package'];
        if (! is_file($packagePath)) {
            throw new RuntimeException('The update package is missing from the folder: '.$decoded['package']);
        }

        $manifest = $this->verifier->verify($manifestBytes, $signature, $packagePath, $edition, AppVersion::current(), $publicKey);
        $highest = $this->store->highestAppliedVersion();
        if ($highest !== null && version_compare($manifest['version'], $highest, '<=')) {
            throw new RuntimeException('This release is not newer than the highest version already applied. Replays are refused.');
        }

        $packageDir = $this->store->packageDirectory();
        if (! is_dir($packageDir) && ! @mkdir($packageDir, 0700, true) && ! is_dir($packageDir)) {
            throw new RuntimeException('Could not create the prepared package folder.');
        }
        $target = $packageDir.DIRECTORY_SEPARATOR.$manifest['package'];
        $in = @fopen($packagePath, 'rb');
        $out = @fopen($target.'.copy', 'wb');
        if ($in === false || $out === false) {
            if (is_resource($in)) {
                fclose($in);
            }
            if (is_resource($out)) {
                fclose($out);
            }
            throw new RuntimeException('Could not copy the update package into update storage.');
        }
        try {
            if (stream_copy_to_stream($in, $out) === false) {
                throw new RuntimeException('Could not copy the update package into update storage.');
            }
        } finally {
            fclose($in);
            fclose($out);
        }
        if (hash_file('sha256', $target.'.copy') !== $manifest['sha256']) {
            @unlink($target.'.copy');
            throw new RuntimeException('The copied package checksum does not match the signed manifest.');
        }
        if (file_exists($target)) {
            @unlink($target);
        }
        if (! @rename($target.'.copy', $target)) {
            @unlink($target.'.copy');
            throw new RuntimeException('Could not store the verified package.');
        }
        $this->verifier->verify($manifestBytes, $signature, $target, $edition, AppVersion::current(), $publicKey);

        $prepared = [
            'version' => $manifest['version'],
            'edition' => $edition,
            'package' => $manifest['package'],
            'package_path' => $target,
            'sha256' => $manifest['sha256'],
            'size' => (int) filesize($target),
            'manifest' => $manifestBytes,
            'signature' => $signature,
            'verified' => true,
            'imported_from' => $folder,
            'prepared_at' => gmdate('Y-m-d\TH:i:s\Z'),
        ];
        $state['prepared'] = $prepared;
        $state['available'] = [
            'version' => $manifest['version'],
            'edition' => $edition,
            'package' => $manifest['package'],
            'sha256' => $manifest['sha256'],
            'release_notes' => $manifest['release_notes'],
            'manifest' => $manifestBytes,
            'signature' => $signature,
        ];
        $state['phase'] = 'ready';
        $state['progress'] = null;
        $state['error'] = null;
        $this->store->write($state);
        $this->store->appendLog('Local package verified and prepared: '.$manifest['package'].' (version '.$manifest['version'].'). Installation still requires the local operator script.');

        return ['success' => true, 'prepared' => $prepared];
    }

    private function operatorScriptPath(): string
    {
        $isNetwork = GravelEdition::isNetwork();

        return $isNetwork
            ? 'deployment\\windows\\Apply-GravelUpdate.ps1 -Edition network -InstallRoot "'.$this->appRoot().'" -DataRoot "'.config('gravel.data_path', '').'"'
            : 'deployment\\windows\\Apply-GravelUpdate.ps1 -Edition offline -InstallRoot "'.$this->appRoot().'" -DataRoot "'.config('gravel.data_path', '').'"';
    }

    private function appRoot(): string
    {
        return base_path();
    }
}
