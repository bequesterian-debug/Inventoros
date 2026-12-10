<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Http\Controllers\Install\InstallerController;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\File;
use Illuminate\Support\Facades\Schema;
use Tests\Feature\Concerns\UnlocksInstaller;
use Tests\TestCase;

final class GravelOfflineInstallerTest extends TestCase
{
    use UnlocksInstaller;

    private string $directory;
    private string $databasePath;
    private string $envFile;

    protected function setUp(): void
    {
        parent::setUp();

        $this->directory = storage_path('framework/testing-gravel-offline');
        File::deleteDirectory($this->directory);
        File::ensureDirectoryExists($this->directory);
        $this->databasePath = $this->directory.DIRECTORY_SEPARATOR.'gravel.sqlite';
        $this->envFile = $this->directory.DIRECTORY_SEPARATOR.'.env';
        file_put_contents($this->envFile, "APP_NAME=GRAVEL\nAPP_ENV=production\nAPP_KEY=base64:".base64_encode(str_repeat('k', 32))."\nDB_CONNECTION=sqlite\nDB_DATABASE=".$this->databasePath."\n");

        config([
            'gravel.offline' => true,
            'gravel.default_currency' => 'KES',
            'gravel.default_timezone' => 'Africa/Nairobi',
            'app.env' => 'production',
            'app.installed' => false,
            'database.default' => 'sqlite',
            'database.connections.sqlite.database' => $this->databasePath,
        ]);
        DB::purge('sqlite');

        $envFile = $this->envFile;
        $this->app->bind(InstallerController::class, fn () => new class($envFile) extends InstallerController
        {
            public function __construct(private string $testEnvFile) {}

            protected function envFilePath(): string
            {
                return $this->testEnvFile;
            }
        });

        $this->unlockInstaller();
    }

    protected function tearDown(): void
    {
        DB::purge('sqlite');
        File::deleteDirectory($this->directory);

        parent::tearDown();
    }

    public function test_offline_installer_exposes_only_the_local_sqlite_profile(): void
    {
        $page = $this->get('/install/database')->assertOk()->viewData('page')['props'];

        $this->assertTrue($page['isGravelOffline']);
        $this->assertSame('sqlite', $page['currentConfig']['driver']);
        $this->assertSame($this->databasePath, $page['currentConfig']['database']);
    }

    public function test_offline_installer_refuses_a_database_path_outside_its_profile(): void
    {
        $this->postJson('/install/database/test', [
            'driver' => 'sqlite',
            'database' => $this->directory.DIRECTORY_SEPARATOR.'other.sqlite',
        ])->assertUnprocessable();
    }

    public function test_offline_installer_migrates_sqlite_and_creates_the_first_admin_in_kes(): void
    {
        $this->postJson('/install/database/test', [
            'driver' => 'sqlite',
            'database' => $this->databasePath,
        ])->assertOk()->assertJson(['success' => true]);

        $this->postJson('/install/database/install', [
            'driver' => 'sqlite',
            'database' => $this->databasePath,
        ])->assertOk()->assertJson(['success' => true]);

        $this->assertTrue(Schema::connection('sqlite')->hasTable('users'));
        $this->assertTrue(Schema::connection('sqlite')->hasTable('system_settings'));

        $this->postJson('/install/admin', [
            'organization_name' => 'GRAVEL Demo Business',
            'admin_name' => 'Owner',
            'admin_email' => 'owner@example.test',
            'admin_password' => 'StrongPass123',
            'admin_password_confirmation' => 'StrongPass123',
        ])->assertOk()->assertJson(['success' => true]);

        $organization = DB::connection('sqlite')->table('organizations')->first();
        $this->assertSame('KES', $organization->currency);
        $this->assertSame('Africa/Nairobi', $organization->timezone);
        $this->assertSame('Kenya', $organization->country);
        $this->assertSame('d/m/Y', $organization->date_format);
        $this->assertSame('H:i', $organization->time_format);

        $location = DB::connection('sqlite')->table('product_locations')->where('organization_id', $organization->id)->first();
        $this->assertNotNull($location);
        $this->assertSame('Main Stock', $location->name);
        $this->assertNull($location->warehouse_id);

        $environment = (string) file_get_contents($this->envFile);
        $this->assertStringContainsString('SESSION_DRIVER="file"', $environment);
        $this->assertStringContainsString('CACHE_STORE="file"', $environment);
        $this->assertStringContainsString('QUEUE_CONNECTION="sync"', $environment);
        $this->assertStringContainsString('INVENTOROS_INSTALLED="true"', $environment);
        $this->assertStringContainsString('INVENTOROS_SETUP_TOKEN=""', $environment);
    }
}
