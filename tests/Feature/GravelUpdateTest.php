<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Organizations\Support\GravelRoles;
use App\Domains\Platform\Models\SystemSetting;
use App\Services\GravelUpdate\GravelUpdateService;
use App\Services\GravelUpdate\ReleaseFeedService;
use App\Services\GravelUpdate\UpdateStateStore;
use App\Support\AppVersion;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Http;
use Illuminate\Support\Str;
use Tests\Support\GravelUpdateTestFixtures as Fixtures;
use Tests\TestCase;

final class GravelUpdateTest extends TestCase
{
    use RefreshDatabase;

    private string $directory;

    private string $updatesDir;

    protected function setUp(): void
    {
        parent::setUp();
        SystemSetting::set('installed', true, 'boolean');
        $this->directory = storage_path('framework/testing/gravel-update-'.Str::uuid());
        $this->updatesDir = $this->directory.'/Updates';
        mkdir($this->directory, 0770, true);
        config([
            'gravel.offline' => true,
            'gravel.edition' => 'offline',
            'gravel.data_path' => $this->directory,
            'gravel_updates.updates_dir' => $this->updatesDir,
            'gravel_updates.feed_url' => 'https://feed.example.test/gravel/feed.json',
            'gravel_updates.allowed_hosts' => [],
            'gravel_updates.download_retries' => 3,
            'app.env' => 'testing',
        ]);
    }

    protected function tearDown(): void
    {
        $this->removeDirectory($this->directory);
        parent::tearDown();
    }

    private function removeDirectory(string $path): void
    {
        if (! is_dir($path)) {
            return;
        }
        $items = new \RecursiveIteratorIterator(
            new \RecursiveDirectoryIterator($path, \FilesystemIterator::SKIP_DOTS),
            \RecursiveIteratorIterator::CHILD_FIRST,
        );
        foreach ($items as $item) {
            $item->isDir() ? @rmdir($item->getPathname()) : @unlink($item->getPathname());
        }
        @rmdir($path);
    }

    private function currentVersion(): string
    {
        return AppVersion::current();
    }

    public function test_updates_are_disabled_when_feed_or_key_is_missing(): void
    {
        config(['gravel_updates.public_key' => '', 'gravel_updates.feed_url' => '']);
        $result = app(ReleaseFeedService::class)->check();

        $this->assertFalse($result['configured']);
        $this->assertNull($result['available']);
        $this->assertStringContainsString('disabled', (string) $result['error']);
    }

    public function test_feed_check_selects_the_newest_valid_release_for_the_edition(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel_updates.public_key' => $keys['public']]);

        $good = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'offline', [], $keys['secret']);
        $newer = Fixtures::signedRelease($this->directory, '0.3.0-alpha.1', 'offline', [], $keys['secret']);
        $wrongEdition = Fixtures::signedRelease($this->directory, '0.4.0-alpha.1', 'network', [], $keys['secret']);
        $downgrade = Fixtures::signedRelease($this->directory, '0.0.9-alpha.1', 'offline', [], $keys['secret']);

        $feed = Fixtures::feedJson('offline', [
            ['manifest' => $good['manifest'], 'signature' => $good['signature']],
            ['manifest' => $newer['manifest'], 'signature' => $newer['signature']],
            ['manifest' => $wrongEdition['manifest'], 'signature' => $wrongEdition['signature']],
            ['manifest' => $downgrade['manifest'], 'signature' => $downgrade['signature']],
        ]);
        Http::fake(['feed.example.test/*' => Http::response($feed, 200)]);

        $result = app(ReleaseFeedService::class)->check();

        $this->assertNull($result['error']);
        $this->assertSame('0.3.0-alpha.1', $result['available']['version']);
        $this->assertCount(2, $result['rejected']);
    }

    public function test_feed_check_rejects_tampered_manifest_and_blocks_replay_history(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel_updates.public_key' => $keys['public']]);

        $release = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'offline', [], $keys['secret']);
        $tampered = $release['manifest'].' ';
        $feed = Fixtures::feedJson('offline', [
            ['manifest' => $tampered, 'signature' => $release['signature']],
            ['manifest' => $release['manifest'], 'signature' => $release['signature']],
        ]);
        Http::fake(['feed.example.test/*' => Http::response($feed, 200)]);

        $state = app(UpdateStateStore::class)->defaults();
        $state['applied_versions'] = ['0.2.0-alpha.1'];
        $state['highest_applied_version'] = '0.2.0-alpha.1';
        app(UpdateStateStore::class)->write($state);

        $result = app(ReleaseFeedService::class)->check();

        $this->assertNull($result['available']);
        $this->assertCount(2, $result['rejected']);
        $this->assertStringContainsString('Replays are refused', $result['rejected'][1]['reason']);
    }

    public function test_feed_rejects_non_https_and_redirect_to_other_host(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel_updates.public_key' => $keys['public'], 'gravel_updates.feed_url' => 'http://feed.example.test/feed.json']);
        $result = app(ReleaseFeedService::class)->check();
        $this->assertNull($result['available']);
        $this->assertStringContainsString('HTTPS', (string) $result['error']);

        config(['gravel_updates.feed_url' => 'https://feed.example.test/feed.json']);
        Http::fake(['feed.example.test/*' => Http::response('', 302, ['Location' => 'https://evil.example.test/feed.json'])]);
        $result = app(ReleaseFeedService::class)->check();
        $this->assertNull($result['available']);
        $this->assertStringContainsString('disallowed', (string) $result['error']);
    }

    public function test_download_verifies_package_and_resumes_a_partial_download(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel.offline' => false, 'gravel.edition' => 'network', 'gravel_updates.public_key' => $keys['public']]);
        $release = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'network', [], $keys['secret']);
        $bytes = (string) file_get_contents($release['package']);
        $split = (int) (strlen($bytes) / 2);
        $first = substr($bytes, 0, $split);
        $rest = substr($bytes, $split);

        $downloadDir = $this->updatesDir.'/Downloads';
        mkdir($downloadDir, 0700, true);
        $packageName = basename($release['package']);
        file_put_contents($downloadDir.'/'.$packageName.'.partial', $first);

        $seenRange = null;
        Http::fake(function ($request) use ($first, $rest, &$seenRange) {
            $seenRange = $request->header('Range')[0] ?? null;
            if ($seenRange === 'bytes='.strlen($first).'-') {
                return Http::response($rest, 206);
            }

            return Http::response($first.$rest, 200);
        });

        $state = app(UpdateStateStore::class)->defaults();
        $state['available'] = [
            'version' => '0.2.0-alpha.1',
            'edition' => 'network',
            'package' => $packageName,
            'sha256' => $release['sha256'],
            'release_notes' => 'Fixture',
            'download_url' => 'https://feed.example.test/gravel/'.$packageName,
            'manifest' => $release['manifest'],
            'signature' => $release['signature'],
        ];
        app(UpdateStateStore::class)->write($state);

        $result = app(GravelUpdateService::class)->downloadAvailable();

        $this->assertSame('bytes='.$split.'-', $seenRange);
        $this->assertTrue($result['prepared']['verified']);
        $this->assertSame(hash_file('sha256', $result['prepared']['package_path']), $release['sha256']);
        $this->assertFileExists($result['prepared']['package_path']);
        $this->assertSame(trim((string) file_get_contents(base_path('GRAVEL_VERSION'))), $this->currentVersion());
    }

    public function test_download_retries_after_a_server_error_and_rejects_corrupt_bytes(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel.offline' => false, 'gravel.edition' => 'network', 'gravel_updates.public_key' => $keys['public']]);
        $release = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'network', [], $keys['secret']);
        $packageName = basename($release['package']);
        $bytes = (string) file_get_contents($release['package']);

        $calls = 0;
        Http::fake(function () use (&$calls, $bytes) {
            $calls++;

            return $calls === 1 ? Http::response('temporary error', 503) : Http::response($bytes, 200);
        });

        $state = app(UpdateStateStore::class)->defaults();
        $state['available'] = [
            'version' => '0.2.0-alpha.1',
            'edition' => 'network',
            'package' => $packageName,
            'sha256' => $release['sha256'],
            'release_notes' => 'Fixture',
            'download_url' => 'https://feed.example.test/gravel/'.$packageName,
            'manifest' => $release['manifest'],
            'signature' => $release['signature'],
        ];
        app(UpdateStateStore::class)->write($state);

        $result = app(GravelUpdateService::class)->downloadAvailable();
        $this->assertSame(2, $calls);
        $this->assertSame($release['sha256'], hash_file('sha256', $result['prepared']['package_path']));

        // Now a corrupt download must fail and leave no prepared package.
        $other = Fixtures::signedRelease($this->directory, '0.2.0-alpha.2', 'network', [], $keys['secret']);
        $otherName = basename($other['package']);
        $state = app(UpdateStateStore::class)->defaults();
        $state['available'] = [
            'version' => '0.2.0-alpha.2',
            'edition' => 'network',
            'package' => $otherName,
            'sha256' => $other['sha256'],
            'release_notes' => 'Fixture',
            'download_url' => 'https://feed.example.test/gravel/'.$otherName,
            'manifest' => $other['manifest'],
            'signature' => $other['signature'],
        ];
        app(UpdateStateStore::class)->write($state);
        Http::fake(['feed.example.test/*' => Http::response('not the package', 200)]);

        try {
            app(GravelUpdateService::class)->downloadAvailable();
            $this->fail('A corrupt download must fail verification.');
        } catch (\RuntimeException $e) {
            $this->assertStringContainsString('checksum', $e->getMessage());
        }
        $this->assertFileDoesNotExist($this->updatesDir.'/Packages/'.$otherName);
        $this->assertSame('failed', app(UpdateStateStore::class)->read()['phase']);
    }

    public function test_download_refuses_disallowed_host(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel.offline' => false, 'gravel.edition' => 'network', 'gravel_updates.public_key' => $keys['public']]);
        $release = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'network', [], $keys['secret']);
        $state = app(UpdateStateStore::class)->defaults();
        $state['available'] = [
            'version' => '0.2.0-alpha.1',
            'edition' => 'network',
            'package' => basename($release['package']),
            'sha256' => $release['sha256'],
            'release_notes' => 'Fixture',
            'download_url' => 'https://evil.example.test/'.basename($release['package']),
            'manifest' => $release['manifest'],
            'signature' => $release['signature'],
        ];
        app(UpdateStateStore::class)->write($state);

        try {
            app(GravelUpdateService::class)->downloadAvailable();
            $this->fail('A disallowed host must be refused.');
        } catch (\RuntimeException $e) {
            $this->assertStringContainsString('not an allowed HTTPS URL', $e->getMessage());
        }
    }

    public function test_offline_usb_import_verifies_signed_folder_and_network_rejects_it(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel_updates.public_key' => $keys['public']]);
        $release = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'offline', [], $keys['secret']);
        $usb = $this->directory.'/USB-Update';
        mkdir($usb, 0700, true);
        file_put_contents($usb.'/manifest.json', $release['manifest']);
        file_put_contents($usb.'/manifest.json.sig', $release['signature']);
        copy($release['package'], $usb.'/'.basename($release['package']));

        $result = app(GravelUpdateService::class)->importLocalFolder($usb);
        $this->assertTrue($result['prepared']['verified']);
        $this->assertSame($release['sha256'], $result['prepared']['sha256']);

        config(['gravel.offline' => false, 'gravel.edition' => 'network']);
        try {
            app(GravelUpdateService::class)->importLocalFolder($usb);
            $this->fail('Network Edition must not accept local folder import.');
        } catch (\RuntimeException $e) {
            $this->assertStringContainsString('Offline Edition', $e->getMessage());
        }
    }

    public function test_offline_usb_import_rejects_tampered_signature_and_wrong_edition(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel_updates.public_key' => $keys['public']]);
        $release = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'offline', [], $keys['secret']);
        $usb = $this->directory.'/USB-Update-bad';
        mkdir($usb, 0700, true);
        file_put_contents($usb.'/manifest.json', $release['manifest']);
        file_put_contents($usb.'/manifest.json.sig', 'not-a-signature');
        copy($release['package'], $usb.'/'.basename($release['package']));

        try {
            app(GravelUpdateService::class)->importLocalFolder($usb);
            $this->fail('A bad signature must be rejected.');
        } catch (\RuntimeException $e) {
            $this->assertStringContainsString('signature', strtolower($e->getMessage()));
        }

        $network = Fixtures::signedRelease($this->directory, '0.2.0-alpha.2', 'network', [], $keys['secret']);
        $usb2 = $this->directory.'/USB-Update-network';
        mkdir($usb2, 0700, true);
        file_put_contents($usb2.'/manifest.json', $network['manifest']);
        file_put_contents($usb2.'/manifest.json.sig', $network['signature']);
        copy($network['package'], $usb2.'/'.basename($network['package']));

        try {
            app(GravelUpdateService::class)->importLocalFolder($usb2);
            $this->fail('A network package must not import in the offline edition.');
        } catch (\RuntimeException $e) {
            $this->assertStringContainsString('another edition', $e->getMessage());
        }
    }

    public function test_offline_edition_blocks_feed_check_and_download_server_side(): void
    {
        $keys = Fixtures::keypair();
        config(['gravel_updates.public_key' => $keys['public']]);
        $release = Fixtures::signedRelease($this->directory, '0.2.0-alpha.1', 'offline', [], $keys['secret']);
        $feed = Fixtures::feedJson('offline', [
            ['manifest' => $release['manifest'], 'signature' => $release['signature']],
        ]);
        Http::fake(['feed.example.test/*' => Http::response($feed, 200)]);
        $state = app(UpdateStateStore::class)->defaults();
        $state['available'] = [
            'version' => '0.2.0-alpha.1',
            'edition' => 'offline',
            'package' => basename($release['package']),
            'sha256' => $release['sha256'],
            'release_notes' => 'Fixture',
            'download_url' => 'https://feed.example.test/gravel/'.basename($release['package']),
            'manifest' => $release['manifest'],
            'signature' => $release['signature'],
        ];
        app(UpdateStateStore::class)->write($state);

        try {
            app(GravelUpdateService::class)->checkForUpdates();
            $this->fail('Offline Edition must block feed checks server-side.');
        } catch (\RuntimeException $e) {
            $this->assertStringContainsString('Offline Edition', $e->getMessage());
        }
        try {
            app(GravelUpdateService::class)->downloadAvailable();
            $this->fail('Offline Edition must block downloads server-side.');
        } catch (\RuntimeException $e) {
            $this->assertStringContainsString('Offline Edition', $e->getMessage());
        }
        Http::assertNothingSent();
        $this->assertFalse(app(GravelUpdateService::class)->status()['configured']);
    }

    public function test_offline_edition_controller_routes_refuse_feed_check_and_download(): void
    {
        config(['gravel.offline' => true, 'gravel.edition' => 'offline']);
        [$owner] = $this->makeOwnerAndEmployee('offline');

        $this->actingAs($owner)->postJson(route('admin.gravel-update.check'))->assertStatus(422)->assertJsonPath('success', false);
        $this->actingAs($owner)->postJson(route('admin.gravel-update.download'))->assertStatus(422)->assertJsonPath('success', false);
    }

    public function test_stale_update_lock_is_detected_but_live_lock_keeps_in_progress_state(): void
    {
        $store = app(UpdateStateStore::class);
        $store->ensureDirectory();
        $state = $store->defaults();
        $state['in_progress'] = true;
        $state['phase'] = 'applying';
        $state['backup'] = 'C:\\ProgramData\\GRAVEL\\Network\\Backups\\fixture';
        $store->write($state);
        file_put_contents($store->lockPath(), "PID=999999\nStartedUtc=2026-01-01T00:00:00Z\n");

        $status = app(GravelUpdateService::class)->status();

        $this->assertSame('interrupted', $status['state']['phase']);
        $this->assertFalse($status['state']['in_progress']);
        $this->assertStringContainsString('stale', strtolower((string) $status['state']['recovery']));
        $this->assertStringContainsString('RollbackLast', (string) $status['state']['recovery']);
        $this->assertStringContainsString((string) $store->lockPath(), (string) $status['state']['recovery']);

        $state = $store->defaults();
        $state['in_progress'] = true;
        $state['phase'] = 'applying';
        $store->write($state);
        file_put_contents($store->lockPath(), "PID=".getmypid()."\nStartedUtc=2026-01-01T00:00:00Z\n");
        try {
            $live = app(GravelUpdateService::class)->status();
            $this->assertSame('applying', $live['state']['phase']);
            $this->assertTrue($live['state']['in_progress']);
        } finally {
            @unlink($store->lockPath());
        }
    }

    public function test_state_write_keeps_recoverable_previous_state_without_deleting_it_first(): void
    {
        $store = app(UpdateStateStore::class);
        $store->ensureDirectory();
        $first = $store->defaults();
        $first['phase'] = 'ready';
        $first['in_progress'] = false;
        $store->write($first);
        $second = $first;
        $second['phase'] = 'success';
        $store->write($second);

        $this->assertSame('success', $store->read()['phase']);
        $this->assertSame([], glob($store->statePath().'.tmp-*') ?: []);
        $this->assertFileDoesNotExist($store->statePath().'.bak');

        // Simulate a crash between moving the old state aside and placing the
        // new state: the backup copy remains readable.
        rename($store->statePath(), $store->statePath().'.bak');
        $this->assertSame('success', $store->read()['phase']);
        rename($store->statePath().'.bak', $store->statePath());
    }

    public function test_status_detects_an_interrupted_update_without_a_lock(): void
    {
        $store = app(UpdateStateStore::class);
        $state = $store->defaults();
        $state['in_progress'] = true;
        $state['phase'] = 'applying';
        $state['backup'] = 'C:\\ProgramData\\GRAVEL\\Network\\Backups\\fixture';
        $store->write($state);

        $status = app(GravelUpdateService::class)->status();

        $this->assertSame('interrupted', $status['state']['phase']);
        $this->assertFalse($status['state']['in_progress']);
        $this->assertStringContainsString('RollbackLast', (string) $status['state']['recovery']);
        $this->assertStringContainsString('lose transactions', (string) $status['data_loss_notice']);
        $this->assertNotEmpty($status['log']);
    }

    public function test_network_owner_can_view_gravel_update_screen_and_employee_cannot(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);
        [$owner, $employee] = $this->makeOwnerAndEmployee('network');

        $this->actingAs($owner)->get(route('admin.gravel-update.index'))->assertOk();
        $this->actingAs($owner)->getJson(route('admin.gravel-update.status'))->assertOk()->assertJsonPath('success', true);
        $this->actingAs($owner)->getJson(route('admin.update.index'))->assertForbidden();
        $this->actingAs($employee)->get(route('admin.gravel-update.index'))->assertForbidden();
        $this->actingAs($employee)->postJson(route('admin.gravel-update.check'))->assertForbidden();
    }

    public function test_offline_owner_can_use_update_screen_and_non_gravel_gets_not_found(): void
    {
        config(['gravel.offline' => true, 'gravel.edition' => 'offline']);
        [$owner] = $this->makeOwnerAndEmployee('offline');
        $this->actingAs($owner)->get(route('admin.gravel-update.index'))->assertOk();

        config(['gravel.offline' => false, 'gravel.edition' => null]);
        $this->actingAs($owner)->get(route('admin.gravel-update.index'))->assertNotFound();
    }

    public function test_no_web_route_applies_or_installs_an_update(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);
        [$owner] = $this->makeOwnerAndEmployee('network');

        foreach (['/admin/gravel-updates/apply', '/admin/gravel-updates/install', '/admin/gravel-updates/perform'] as $path) {
            $this->actingAs($owner)->post($path)->assertNotFound();
        }

        $controller = file_get_contents(app_path('Http/Controllers/Admin/GravelUpdateController.php'));
        $this->assertStringNotContainsString('Apply-GravelUpdate', $controller);
        $this->assertStringNotContainsString('Process(', $controller);
        $this->assertStringNotContainsString('Shell', $controller);
        $this->assertStringContainsString('never installs an update', $controller);
    }

    public function test_phase5_contract_defaults_safety_texts_and_package_integration(): void
    {
        $config = file_get_contents(base_path('config/gravel_updates.php'));
        foreach (["env('GRAVEL_UPDATE_FEED_URL', '')", "env('GRAVEL_UPDATE_PUBLIC_KEY', '')", 'max_package_bytes', 'allowed_hosts', 'download_retries'] as $needle) {
            $this->assertStringContainsString($needle, $config);
        }

        $apply = file_get_contents(base_path('deployment/windows/Apply-GravelUpdate.ps1'));
        foreach ([
            'Enter-GravelUpdateLock',
            'Test-GravelRestoreInProgress',
            'Test-GravelBackupLockHeld',
            'LockHeldByUpdate',
            'runtime\manifest.json',
            'forbidden path',
            'AllowedTopLevelDirectories',
            'AllowedTopLevelFiles',
            'Backup-Gravel.ps1',
            'Backup-GravelNetwork.ps1',
            'Restore-Gravel.ps1',
            'Restore-GravelNetwork.ps1',
            'Type APPLY to continue',
            'RollbackLast',
            'lose transactions',
            'interrupted',
            'GRAVEL_VERSION',
            '-NoWebStackControl',
            'GRAVEL_UPDATE_PUBLIC_KEY',
            'PreflightOnly',
        ] as $needle) {
            $this->assertStringContainsString($needle, $apply);
        }
        $this->assertStringNotContainsString('BEGIN PRIVATE KEY', $apply);
        $this->assertStringNotContainsString('secretKey', $apply);

        foreach (['Backup-Gravel.ps1', 'Restore-Gravel.ps1', 'Backup-GravelNetwork.ps1', 'Restore-GravelNetwork.ps1'] as $script) {
            $this->assertStringContainsString('Assert-GravelNoUpdateInProgress', file_get_contents(base_path('deployment/windows/'.$script)), $script.' must refuse during an update');
        }
        $common = file_get_contents(base_path('deployment/windows/GravelBackupCommon.ps1'));
        foreach (['Enter-GravelUpdateLock', 'Exit-GravelUpdateLock', 'Test-GravelUpdateInProgress', 'Test-GravelBackupLockHeld', 'Assert-GravelNoUpdateInProgress'] as $needle) {
            $this->assertStringContainsString($needle, $common);
        }

        $routes = file_get_contents(base_path('routes/web/admin.php'));
        foreach (["admin/gravel-updates", "admin.gravel-update.", "->name('check')", "->name('download')", "->name('import')", "EnsureGravelUpdateAdministrator"] as $needle) {
            $this->assertStringContainsString($needle, $routes);
        }
        $this->assertStringNotContainsString("admin/gravel-updates/apply", $routes);
        $this->assertStringNotContainsString("admin/gravel-updates/install", $routes);
        $this->assertStringNotContainsString("admin/gravel-updates/perform", $routes);

        $docs = file_get_contents(base_path('deployment/windows/UPDATES.md'));
        foreach (['lose transactions', 'GRAVEL_UPDATE_FEED_URL', 'GRAVEL_UPDATE_PUBLIC_KEY', 'Apply-GravelUpdate.ps1', 'runtime/manifest.json', 'RollbackLast', 'USB'] as $needle) {
            $this->assertStringContainsString($needle, $docs);
        }

        $validator = file_get_contents(base_path('deployment/windows/Test-GravelNetworkPackage.ps1'));
        $this->assertStringContainsString("deployment\\windows\\Apply-GravelUpdate.ps1", $validator);
        $this->assertStringContainsString("deployment\\windows\\UPDATES.md", $validator);

        $vue = file_get_contents(base_path('resources/js/Pages/Admin/GravelUpdate/Index.vue'));
        foreach (['admin.gravel-update.check', 'admin.gravel-update.download', 'admin.gravel-update.import', 'gravelUpdate.neverSilent', 'dataLossNotice'] as $needle) {
            $this->assertStringContainsString($needle, $vue);
        }
        $sourceLocale = json_decode(file_get_contents(base_path('resources/js/i18n/locales/en.json')), true, 512, JSON_THROW_ON_ERROR);
        $this->assertStringContainsString('never installs', $sourceLocale['gravelUpdate']['neverSilent']);

        foreach (['tests/windows/Test-GravelPhase5SafeUpdates.ps1', 'tests/windows/make-gravel-release-fixture.php'] as $file) {
            $this->assertFileExists(base_path($file));
        }
    }

    /** @return array{0: User, 1: User} */
    private function makeOwnerAndEmployee(string $edition): array
    {
        $organization = Organization::create([
            'name' => 'GRAVEL '.$edition.' update shop',
            'slug' => 'gravel-'.$edition.'-update-shop-'.Str::lower(Str::random(6)),
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $roles = GravelRoles::ensureForOrganization($organization);
        $owner = User::create([
            'name' => 'Shop Owner',
            'email' => 'owner-'.$edition.'-'.Str::lower(Str::random(6)).'@test.local',
            'password' => bcrypt('owner-pass'),
            'email_verified_at' => now(),
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);
        $owner->roles()->syncWithoutDetaching([$roles['owner']->id => ['organization_id' => $organization->id]]);
        $employee = User::create([
            'name' => 'Shop Employee',
            'email' => 'employee-'.$edition.'-'.Str::lower(Str::random(6)).'@test.local',
            'password' => bcrypt('employee-pass'),
            'email_verified_at' => now(),
            'organization_id' => $organization->id,
            'role' => 'member',
        ]);
        $employee->roles()->syncWithoutDetaching([$roles['employee']->id => ['organization_id' => $organization->id]]);

        return [$owner, $employee];
    }
}
