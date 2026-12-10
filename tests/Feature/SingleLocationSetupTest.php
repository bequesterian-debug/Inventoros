<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Stock\Models\ProductLocation;
use App\Domains\Stock\Models\StockAudit;
use App\Domains\Stock\Models\Warehouse;
use App\Domains\Stock\Services\SingleLocationSetupService;
use App\Domains\Stock\Services\StockAuditService;
use App\Domains\Stock\Services\WarehouseAccessService;
use App\Http\Controllers\Install\InstallerController;
use Illuminate\Support\Facades\File;
use Laravel\Sanctum\Sanctum;
use Tests\Feature\Concerns\UnlocksInstaller;
use App\Http\Middleware\CheckInstallation;
use App\Http\Middleware\EnsureActiveOrganizationMatches;
use App\Http\Middleware\CheckPermission;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

class SingleLocationSetupTest extends TestCase
{
    use RefreshDatabase;

    public function test_installer_creates_the_internal_location_and_keeps_local_services_local(): void
    {
        config([
            'gravel.local_mode' => true,
            'gravel.single_location' => true,
        ]);

        $envDirectory = storage_path('app/testing/gravel-local-setup');
        File::ensureDirectoryExists($envDirectory);
        $envPath = $envDirectory.'/gravel-installer.env';
        File::put($envPath, "APP_KEY=base64:testing-key\nSESSION_DRIVER=file\nCACHE_STORE=file\nQUEUE_CONNECTION=sync\nINVENTOROS_INSTALLED=false\n");

        $this->app->bind(InstallerController::class, function () use ($envPath) {
            return new class($envPath) extends InstallerController {
                public function __construct(private string $testEnvPath)
                {
                }

                protected function envFilePath(): string
                {
                    return $this->testEnvPath;
                }
            };
        });

        try {
            $this->unlockInstaller();

            $this->postJson('/install/admin', [
                'organization_name' => 'GRAVEL Test Shop',
                'admin_name' => 'Test Administrator',
                'admin_email' => 'gravel-installer@example.test',
                'admin_password' => 'StrongTestPassword123!',
                'admin_password_confirmation' => 'StrongTestPassword123!',
            ])->assertOk()->assertJson(['success' => true]);

            $organization = Organization::where('name', 'GRAVEL Test Shop')->firstOrFail();
            $this->assertSame(1, Warehouse::forOrganization($organization->id)->count());
            $this->assertSame(1, ProductLocation::forOrganization($organization->id)->count());

            $env = File::get($envPath);
            $this->assertStringContainsString('SESSION_DRIVER="file"', $env);
            $this->assertStringContainsString('CACHE_STORE="file"', $env);
            $this->assertStringContainsString('QUEUE_CONNECTION="sync"', $env);
            $this->assertStringContainsString('INVENTOROS_INSTALLED="true"', $env);
        } finally {
            File::deleteDirectory($envDirectory);
        }
    }

    public function test_warehouse_location_and_transfer_pages_are_hidden_in_single_location_mode(): void
    {
        config(['gravel.single_location' => true]);

        $organization = Organization::factory()->create();
        $admin = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $this->withoutMiddleware([
            CheckInstallation::class,
            EnsureActiveOrganizationMatches::class,
            CheckPermission::class,
        ])->actingAs($admin);

        $this->get('/warehouses')->assertNotFound();
        $this->get('/locations')->assertNotFound();
        $this->get('/stock-transfers')->assertNotFound();
        $this->get('/variant-replenishment')->assertNotFound();
    }

    public function test_single_location_mode_gives_staff_access_to_only_the_internal_stock_location(): void
    {
        config(['gravel.single_location' => true]);

        $organization = Organization::factory()->create();
        $admin = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $location = app(SingleLocationSetupService::class)->ensure($admin);
        $warehouse = $location->warehouse()->firstOrFail();

        $staff = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'staff',
        ]);

        $access = app(WarehouseAccessService::class);

        $this->assertSame([$warehouse->id], $access->accessibleWarehouseIds($staff));
        $this->assertTrue($access->canAccessLocation($staff, $location->id));

        $extraLocation = ProductLocation::create([
            'organization_id' => $organization->id,
            'warehouse_id' => $warehouse->id,
            'name' => 'Hidden secondary location',
            'code' => 'SECONDARY',
            'is_active' => true,
        ]);

        $this->assertFalse($access->canAccessLocation($staff, $extraLocation->id));
        $visibleLocationIds = ProductLocation::forOrganization($organization->id)
            ->tap(fn ($query) => $access->scopeLocations($query, $staff))
            ->pluck('id')
            ->all();
        $this->assertSame([$location->id], $visibleLocationIds);
    }

    public function test_warehouse_specific_replenishment_api_is_hidden_in_single_location_mode(): void
    {
        config(['gravel.single_location' => true]);

        $organization = Organization::factory()->create();
        $admin = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        Sanctum::actingAs($admin, ['*']);

        $this->getJson('/api/v1/variant-replenishment')->assertNotFound();
    }

    public function test_stock_audits_are_scoped_to_the_internal_location_in_single_location_mode(): void
    {
        config(['gravel.single_location' => true]);

        $organization = Organization::factory()->create();
        $admin = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $location = app(SingleLocationSetupService::class)->ensure($admin);
        $audit = app(StockAuditService::class)->create($organization->id, $admin, [
            'name' => 'GRAVEL stock count',
            'audit_type' => 'full',
        ]);

        $this->assertSame($location->id, $audit->warehouse_location_id);
        $this->assertSame($location->warehouse_id, $audit->warehouse_id);
        $this->assertSame(1, StockAudit::forOrganization($organization->id)->count());
    }

    public function test_local_install_creates_one_default_stock_location_and_is_idempotent(): void
    {
        $organization = Organization::factory()->create([
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'country' => 'KE',
        ]);
        $admin = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $service = app(SingleLocationSetupService::class);
        $first = $service->ensure($admin);
        $second = $service->ensure($admin);

        $this->assertSame($first->id, $second->id);
        $this->assertSame('General Stock', $first->name);
        $this->assertSame(1, Warehouse::forOrganization($organization->id)->count());
        $this->assertSame(1, ProductLocation::forOrganization($organization->id)->count());

        $warehouse = $first->warehouse()->firstOrFail();
        $this->assertTrue($warehouse->is_default);
        $this->assertSame('KES', $warehouse->currency);
        $this->assertSame('Africa/Nairobi', $warehouse->timezone);
    }
}
