<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Organizations\Support\GravelRoles;
use App\Http\Controllers\Install\InstallerController;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\File;
use Tests\Feature\Concerns\UnlocksInstaller;
use Tests\TestCase;

final class GravelNetworkDeploymentFixesTest extends TestCase
{
    use RefreshDatabase;
    use UnlocksInstaller;

    private string $envFile;

    protected function setUp(): void
    {
        parent::setUp();

        $this->envFile = storage_path('app/testing-network-fixes/installer.env');
        File::ensureDirectoryExists(dirname($this->envFile));
        file_put_contents($this->envFile, implode("\n", [
            'APP_NAME=GRAVEL',
            'APP_ENV=local',
            'APP_DEBUG=true',
            'APP_URL=https://gravel.home.arpa',
            'GRAVEL_EDITION=network',
            'SESSION_DRIVER=file',
            'SESSION_SECURE_COOKIE="true"',
            'CACHE_STORE=file',
            'QUEUE_CONNECTION=sync',
            'DB_CONNECTION=pgsql',
            'DB_HOST=127.0.0.1',
            'DB_PORT=5432',
            'DB_DATABASE=gravel',
            'DB_USERNAME=gravel_app',
            'DB_PASSWORD=""',
        ])."\n");

        $envFile = $this->envFile;
        $this->app->bind(InstallerController::class, fn () => new class($envFile) extends InstallerController
        {
            public function __construct(private string $testEnvFile) {}

            protected function envFilePath(): string
            {
                return $this->testEnvFile;
            }

            protected function prepareDatabase(string $driver, array $input, bool $reset): void {}
        });

        config([
            'gravel.offline' => false,
            'gravel.edition' => 'network',
            'app.env' => 'production',
            'app.installed' => false,
        ]);

        $this->unlockInstaller();
    }

    protected function tearDown(): void
    {
        File::deleteDirectory(dirname($this->envFile));

        parent::tearDown();
    }

    public function test_network_database_step_redirects_to_admin_and_never_collects_credentials(): void
    {
        $this->get('/install/database')->assertRedirect(route('install.admin'));

        $this->postJson('/install/database/test', [
            'driver' => 'pgsql',
            'host' => '127.0.0.1',
            'port' => 5432,
            'database' => 'gravel',
            'username' => 'gravel_maint',
            'password' => 'plaintext-password',
        ])->assertForbidden()->assertJson(['success' => false]);

        $this->postJson('/install/database/install', [
            'driver' => 'pgsql',
            'host' => '127.0.0.1',
            'port' => 5432,
            'database' => 'gravel',
            'username' => 'gravel_maint',
            'password' => 'plaintext-password',
        ])->assertOk()->assertJson(['success' => true]);

        $env = (string) file_get_contents($this->envFile);
        $this->assertStringContainsString('DB_USERNAME=gravel_app', $env);
        $this->assertStringContainsString('DB_PASSWORD=""', $env);
        $this->assertStringNotContainsString('plaintext-password', $env);
        $this->assertStringNotContainsString('DB_USERNAME="gravel_maint"', $env);
    }

    public function test_network_database_reset_is_rejected(): void
    {
        $this->postJson('/install/database/install', ['reset_database' => true])
            ->assertForbidden()
            ->assertJson(['success' => false]);
    }

    public function test_network_admin_creation_keeps_file_file_sync_and_creates_gravel_roles(): void
    {
        $this->postJson('/install/admin', [
            'organization_name' => 'Shop',
            'admin_name' => 'Owner',
            'admin_email' => 'owner@example.test',
            'admin_password' => 'StrongPass123',
            'admin_password_confirmation' => 'StrongPass123',
        ])->assertOk()->assertJson(['success' => true]);

        $environment = (string) file_get_contents($this->envFile);
        $this->assertStringContainsString('SESSION_DRIVER="file"', $environment);
        $this->assertStringContainsString('CACHE_STORE="file"', $environment);
        $this->assertStringContainsString('QUEUE_CONNECTION="sync"', $environment);
        $this->assertStringContainsString('DB_USERNAME=gravel_app', $environment);
        $this->assertStringContainsString('DB_PASSWORD=""', $environment);

        $organization = \App\Domains\Organizations\Models\Organization::query()->firstOrFail();
        $this->assertDatabaseHas('roles', [
            'slug' => GravelRoles::OWNER_SLUG.'-'.$organization->id,
            'name' => 'Shop Owner',
        ]);
        $this->assertDatabaseHas('roles', [
            'slug' => GravelRoles::EMPLOYEE_SLUG.'-'.$organization->id,
            'name' => 'Shop Employee',
        ]);
    }

    public function test_offline_admin_creation_also_creates_gravel_roles(): void
    {
        config([
            'gravel.offline' => true,
            'gravel.edition' => 'offline',
        ]);

        $this->postJson('/install/admin', [
            'organization_name' => 'Offline Shop',
            'admin_name' => 'Owner',
            'admin_email' => 'offline@example.test',
            'admin_password' => 'StrongPass123',
            'admin_password_confirmation' => 'StrongPass123',
        ])->assertOk()->assertJson(['success' => true]);

        $organization = \App\Domains\Organizations\Models\Organization::query()->firstOrFail();
        $this->assertDatabaseHas('roles', ['slug' => GravelRoles::OWNER_SLUG.'-'.$organization->id]);
        $this->assertDatabaseHas('roles', ['slug' => GravelRoles::EMPLOYEE_SLUG.'-'.$organization->id]);
    }
}
