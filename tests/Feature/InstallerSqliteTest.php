<?php

declare(strict_types=1);

namespace Tests\Feature;

use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\File;
use Tests\Feature\Concerns\UnlocksInstaller;
use Tests\TestCase;

class InstallerSqliteTest extends TestCase
{
    use RefreshDatabase;
    use UnlocksInstaller;

    public function test_database_step_keeps_sqlite_as_the_local_default(): void
    {
        $this->unlockInstaller();

        $this->withoutVite()
            ->get('/install/database')
            ->assertOk()
            ->assertInertia(fn ($page) => $page
                ->component('Install/Database')
                ->where('currentConfig.driver', 'sqlite'));
    }

    public function test_sqlite_connection_test_accepts_a_file_without_server_credentials(): void
    {
        $database = storage_path('app/testing/gravel-sqlite/gravel installer.sqlite');
        File::ensureDirectoryExists(dirname($database));
        File::delete($database);

        try {
            $this->unlockInstaller();

            $this->postJson('/install/database/test', [
                'driver' => 'sqlite',
                'database' => $database,
            ])
                ->assertOk()
                ->assertJson(['success' => true]);

            $this->assertFileExists($database);
        } finally {
            File::delete($database);
            File::deleteDirectory(storage_path('app/testing/gravel-sqlite'));
        }
    }

    public function test_sqlite_uri_databases_are_rejected_for_local_installations(): void
    {
        $this->unlockInstaller();

        $this->postJson('/install/database/test', [
            'driver' => 'sqlite',
            'database' => 'file::memory:?cache=shared',
        ])->assertUnprocessable()
            ->assertJsonValidationErrors('database');
    }

    public function test_network_database_names_remain_safe_for_pdo_dsn_construction(): void
    {
        $this->unlockInstaller();

        $this->postJson('/install/database/test', [
            'driver' => 'mysql',
            'host' => '127.0.0.1',
            'port' => 3306,
            'database' => 'gravel;unix_socket=/tmp/untrusted',
            'username' => 'gravel',
            'password' => '',
        ])->assertUnprocessable()
            ->assertJsonValidationErrors('database');
    }

    public function test_sqlite_memory_database_is_rejected_for_persistent_installations(): void
    {
        $this->unlockInstaller();

        $this->postJson('/install/database/test', [
            'driver' => 'sqlite',
            'database' => ':memory:',
        ])->assertUnprocessable()
            ->assertJsonValidationErrors('database');
    }
}
