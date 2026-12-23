<?php

declare(strict_types=1);

namespace App\Services\GravelUpdate;

use RuntimeException;

/**
 * Stores GRAVEL update state, replay history, and the update log under
 * DataRoot\Updates, outside the application package and user data.
 */
final class UpdateStateStore
{
    public function directory(): string
    {
        $dir = config('gravel_updates.updates_dir');
        if (! is_string($dir) || trim($dir) === '') {
            throw new RuntimeException('The GRAVEL update state directory is not configured. Set GRAVEL_DATA_PATH.');
        }

        return rtrim($dir, "\\/");
    }

    public function statePath(): string
    {
        return $this->directory().DIRECTORY_SEPARATOR.'state.json';
    }

    public function logPath(): string
    {
        return $this->directory().DIRECTORY_SEPARATOR.'update.log';
    }

    public function lockPath(): string
    {
        return $this->directory().DIRECTORY_SEPARATOR.'.update.lock';
    }

    public function downloadDirectory(): string
    {
        return $this->directory().DIRECTORY_SEPARATOR.'Downloads';
    }

    public function packageDirectory(): string
    {
        return $this->directory().DIRECTORY_SEPARATOR.'Packages';
    }

    public function ensureDirectory(): void
    {
        $dir = $this->directory();
        if (! is_dir($dir) && ! @mkdir($dir, 0700, true) && ! is_dir($dir)) {
            throw new RuntimeException("Could not create the GRAVEL update state directory: {$dir}");
        }
    }

    /**
     * @return array<string, mixed>
     */
    public function defaults(): array
    {
        return [
            'schema' => 1,
            'product' => 'GRAVEL',
            'installed_version' => null,
            'edition' => null,
            'phase' => 'idle',
            'in_progress' => false,
            'progress' => null,
            'last_check' => null,
            'available' => null,
            'prepared' => null,
            'backup' => null,
            'app_snapshot' => null,
            'from_version' => null,
            'to_version' => null,
            'error' => null,
            'recovery' => null,
            'data_loss_notice' => null,
            'highest_applied_version' => null,
            'applied_versions' => [],
            'updated_at' => null,
        ];
    }

    /**
     * @return array<string, mixed>
     */
    public function read(): array
    {
        $defaults = $this->defaults();
        $path = $this->statePath();
        if (! is_file($path) && is_file($path.'.bak')) {
            $path = $path.'.bak';
        }
        if (! is_file($path)) {
            return $defaults;
        }

        $raw = @file_get_contents($path);
        if (! is_string($raw) || trim($raw) === '') {
            return $defaults;
        }

        $data = json_decode($raw, true);

        return is_array($data) ? array_merge($defaults, $data) : $defaults;
    }

    /**
     * @param  array<string, mixed>  $state
     */
    public function write(array $state): void
    {
        $this->ensureDirectory();
        $state['last_product'] = 'GRAVEL';
        $state['updated_at'] = gmdate('Y-m-d\TH:i:s\Z');
        $json = json_encode($state, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_THROW_ON_ERROR)."\n";
        $path = $this->statePath();
        $temp = $path.'.tmp-'.bin2hex(random_bytes(6));
        if (file_put_contents($temp, $json, LOCK_EX) === false) {
            throw new RuntimeException('Could not write the GRAVEL update state file.');
        }

        if (! file_exists($path)) {
            if (! @rename($temp, $path)) {
                @unlink($temp);
                throw new RuntimeException('Could not place the GRAVEL update state file.');
            }

            return;
        }

        // On POSIX, rename replaces the old state atomically. On Windows, keep
        // the last valid state as .bak until the new state is in place so a
        // crash during replacement never leaves no readable state file.
        if (@rename($temp, $path)) {
            return;
        }

        $backup = $path.'.bak';
        @unlink($backup);
        if (! @rename($path, $backup)) {
            @unlink($temp);
            throw new RuntimeException('Could not move the previous GRAVEL update state file aside.');
        }
        if (! @rename($temp, $path)) {
            @rename($backup, $path);
            @unlink($temp);
            throw new RuntimeException('Could not replace the GRAVEL update state file.');
        }
        @unlink($backup);
    }

    public function appendLog(string $message, string $level = 'INFO'): void
    {
        $this->ensureDirectory();
        $line = sprintf("[%s] [%s] %s\n", gmdate('Y-m-d\TH:i:s\Z'), strtoupper($level), str_replace(["\r", "\n"], ' ', $message));
        @file_put_contents($this->logPath(), $line, FILE_APPEND | LOCK_EX);
    }

    /**
     * @return list<string>
     */
    public function readLog(int $maxLines = 100): array
    {
        $path = $this->logPath();
        if (! is_file($path)) {
            return [];
        }

        $lines = file($path, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES);

        return is_array($lines) ? array_slice($lines, -$maxLines) : [];
    }

    public function isLockPresent(): bool
    {
        return is_file($this->lockPath());
    }

    /**
     * Return true when the update lock belongs to a live process. A PID that
     * no longer exists is stale and must not keep the UI in progress forever.
     */
    public function isLockActive(): bool
    {
        $path = $this->lockPath();
        if (! is_file($path)) {
            return false;
        }

        $raw = @file_get_contents($path);
        if (! is_string($raw)) {
            return true;
        }

        if (preg_match('/PID=(\d+)/', $raw, $matches) === 1) {
            $pid = (int) $matches[1];
            if ($pid <= 0) {
                return false;
            }
            if ($pid === getmypid()) {
                return true;
            }
            $alive = self::processExists($pid);
            if ($alive !== null) {
                return $alive;
            }
        }

        $modified = @filemtime($path);

        return $modified !== false && (time() - $modified) <= 86400;
    }

    private static function processExists(int $pid): ?bool
    {
        if (function_exists('posix_kill')) {
            return @posix_kill($pid, 0);
        }
        if (function_exists('exec')) {
            $output = [];
            $code = 0;
            @exec('tasklist /FI "PID eq '.$pid.'" /NH /FO CSV 2>NUL', $output, $code);
            foreach ($output as $line) {
                if (preg_match('/^"[^"]+","(\d+)"/', $line, $matches) === 1 && (int) $matches[1] === $pid) {
                    return true;
                }
            }

            return false;
        }

        return null;
    }

    public function lockRecoveryInstructions(): string
    {
        return 'Verify that no Apply-GravelUpdate.ps1 process is still running. If the update lock file '.$this->lockPath().' is stale, remove it as the local operator, then run deployment\\windows\\Apply-GravelUpdate.ps1 -RollbackLast.';
    }

    /**
     * Highest version ever applied or recorded, used to block replays even if
     * an older version marker is put back in place.
     */
    public function highestAppliedVersion(): ?string
    {
        $state = $this->read();
        $candidates = array_filter([
            $state['highest_applied_version'] ?? null,
            ...((array) ($state['applied_versions'] ?? [])),
        ], fn ($value): bool => is_string($value) && $value !== '');

        $highest = null;
        foreach ($candidates as $version) {
            if ($highest === null || version_compare($version, $highest, '>')) {
                $highest = $version;
            }
        }

        return $highest;
    }

    /**
     * Detect a crashed or killed update run: state says in progress, but no
     * update lock is held. Marks the state interrupted and logs it.
     *
     * @return array<string, mixed> Updated state
     */
    public function detectInterrupted(): array
    {
        $state = $this->read();
        if (! empty($state['in_progress']) && ! $this->isLockActive()) {
            $staleLock = $this->isLockPresent();
            $state['in_progress'] = false;
            $state['phase'] = 'interrupted';
            $state['error'] = 'The previous update did not finish. The application files or database may be partly updated.';
            $state['recovery'] = 'Run deployment\\windows\\Apply-GravelUpdate.ps1 with -RollbackLast as the local operator to restore the recorded application snapshot and pre-update backup. '.($staleLock ? $this->lockRecoveryInstructions() : 'Verify that the application server is running with the edition start script if recovery is not completed.');
            $state['data_loss_notice'] = self::dataLossNotice();
            $this->write($state);
            $this->appendLog($staleLock
                ? 'Interrupted update detected: stale update lock has no live process.'
                : 'Interrupted update detected: in-progress state found without an update lock.', 'ERROR');
        }

        return $state;
    }

    public static function dataLossNotice(): string
    {
        return 'Restoring a pre-update database backup can lose transactions entered after that backup was taken. Those transactions are not preserved.';
    }
}
