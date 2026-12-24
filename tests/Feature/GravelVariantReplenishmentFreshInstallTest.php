<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductVariant;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\Role;
use App\Domains\Organizations\Models\User;
use App\Domains\Purchasing\Models\PurchaseOrder;
use App\Domains\Purchasing\Models\Supplier;
use App\Domains\Purchasing\Models\VariantReplenishmentPolicy;
use App\Domains\Stock\Models\ProductLocation;
use App\Domains\Stock\Services\WarehouseAccessService;
use App\Http\Controllers\Install\InstallerController;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\File;
use Inertia\Testing\AssertableInertia as Assert;
use Tests\Feature\Concerns\UnlocksInstaller;
use Tests\TestCase;

/**
 * The Network Edition installer creates the first shop with one standalone
 * stock location and no warehouse records. Replenishment must work there
 * without a warehouse setup step.
 */
final class GravelVariantReplenishmentFreshInstallTest extends TestCase
{
    use RefreshDatabase;
    use UnlocksInstaller;

    private string $envFile;

    protected function setUp(): void
    {
        parent::setUp();

        $this->envFile = storage_path('app/testing-replenishment-network/installer.env');
        File::ensureDirectoryExists(dirname($this->envFile));
        file_put_contents($this->envFile, implode("\n", [
            'APP_NAME=GRAVEL',
            'APP_ENV=production',
            'APP_KEY=base64:'.base64_encode(str_repeat('k', 32)),
            'GRAVEL_EDITION=network',
            'SESSION_DRIVER=file',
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

    public function test_a_fresh_network_installation_can_open_options_and_create_a_standalone_rule(): void
    {
        $this->postJson('/install/admin', [
            'organization_name' => 'Fresh Network Shop',
            'admin_name' => 'Owner',
            'admin_email' => 'owner@fresh.example.test',
            'admin_password' => 'StrongPass123',
            'admin_password_confirmation' => 'StrongPass123',
        ])->assertOk()->assertJson(['success' => true]);

        $organization = Organization::query()->firstOrFail();
        $admin = User::query()->firstOrFail();
        $location = ProductLocation::where('organization_id', $organization->id)->sole();

        $this->assertDatabaseCount('warehouses', 0);
        $this->assertSame('Main Stock', $location->name);
        $this->assertNull($location->warehouse_id);

        // Use a non-admin member with the installed Shop Owner role so the
        // regression proves the normal permission gates, not admin bypasses.
        $ownerRole = Role::where('slug', 'gravel-owner-'.$organization->id)->firstOrFail();
        $owner = User::create([
            'name' => 'Shop Owner',
            'email' => 'shop-owner@fresh.example.test',
            'password' => 'StrongPass123',
            'organization_id' => $organization->id,
            'role' => 'member',
            'email_verified_at' => now(),
        ]);
        $owner->roles()->attach($ownerRole->id);

        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'SHIRT',
            'name' => 'Replenishment shirt',
            'price' => 10,
            'currency' => 'USD',
            'stock' => 0,
            'min_stock' => 0,
            'has_variants' => true,
            'is_active' => true,
            'location_id' => $location->id,
        ]);
        $variant = ProductVariant::create([
            'organization_id' => $organization->id,
            'product_id' => $product->id,
            'sku' => 'SHIRT-RED',
            'title' => 'Red',
            'option_values' => [],
            'stock' => 0,
            'is_active' => true,
        ]);
        $supplier = Supplier::create([
            'organization_id' => $organization->id,
            'name' => 'Fresh supplier',
            'currency' => 'USD',
            'is_active' => true,
        ]);

        $this->actingAs($owner)
            ->get(route('variant-replenishment.index'))
            ->assertOk()
            ->assertInertia(fn (Assert $page) => $page
                ->component('Inventory/VariantReplenishment')
                ->has('policies.data', 0));

        $this->actingAs($owner)
            ->getJson(route('variant-replenishment.options'))
            ->assertOk()
            ->assertJsonCount(0, 'warehouses')
            ->assertJsonFragment(['id' => $location->id, 'name' => 'Main Stock', 'code' => 'MAIN']);

        $this->actingAs($owner)
            ->post(route('variant-replenishment.store'), [
                'product_variant_id' => $variant->id,
                'warehouse_id' => null,
                'location_id' => $location->id,
                'supplier_id' => $supplier->id,
                'reorder_point' => 5,
                'target_stock' => 10,
                'minimum_order_quantity' => 1,
                'unit_cost' => '2.50',
                'currency' => 'USD',
            ])
            ->assertRedirect(route('variant-replenishment.index'));

        $this->assertDatabaseHas('variant_replenishment_policies', [
            'organization_id' => $organization->id,
            'product_variant_id' => $variant->id,
            'warehouse_id' => null,
            'location_id' => $location->id,
            'supplier_id' => $supplier->id,
            'reorder_point' => 5,
            'target_stock' => 10,
        ]);
        $this->assertDatabaseCount('warehouses', 0);

        $this->actingAs($owner)
            ->get(route('variant-replenishment.index'))
            ->assertOk()
            ->assertInertia(fn (Assert $page) => $page
                ->where('policies.total', 1)
                ->where('policies.data.0.warehouse', null)
                ->where('policies.data.0.location.name', 'Main Stock')
                ->where('policies.data.0.available', true));

        $policy = VariantReplenishmentPolicy::query()->sole();
        $this->actingAs($owner)
            ->post(route('variant-replenishment.draft', $policy))
            ->assertRedirect();

        $this->assertDatabaseHas('purchase_order_items', [
            'replenishment_policy_id' => $policy->id,
            'receiving_location_id' => $location->id,
            'product_variant_id' => $variant->id,
            'quantity_ordered' => 10,
        ]);
        $this->assertDatabaseCount('warehouses', 0);

        $po = PurchaseOrder::where('organization_id', $organization->id)->sole();
        $line = $po->items()->sole();

        $this->actingAs($owner)
            ->put(route('purchase-orders.update', $po), [
                'supplier_id' => $supplier->id,
                'order_date' => now()->toDateString(),
                'expected_date' => null,
                'currency' => 'USD',
                'shipping' => 0,
                'tax' => 0,
                'notes' => 'Updated standalone draft',
                'items' => [[
                    'id' => $line->id,
                    'product_id' => $product->id,
                    'product_variant_id' => $variant->id,
                    'quantity' => 12,
                    'unit_cost' => '3.00',
                ]],
            ])
            ->assertRedirect(route('purchase-orders.show', $po))
            ->assertSessionHasNoErrors();

        $line->refresh();
        $this->assertSame(12, $line->quantity_ordered);
        $this->assertSame($location->id, $line->receiving_location_id);
        $this->assertSame($policy->id, $line->replenishment_policy_id);

        $po->update(['status' => PurchaseOrder::STATUS_SENT]);

        $clerkRole = Role::create([
            'name' => 'Receiving Clerk',
            'slug' => 'receiving-clerk-'.$organization->id,
            'organization_id' => $organization->id,
            'is_system' => false,
            'permissions' => ['view_products', 'edit_products', 'view_purchase_orders', 'edit_purchase_orders', 'receive_purchase_orders'],
        ]);
        $clerk = User::create([
            'name' => 'Receiving Clerk',
            'email' => 'clerk@fresh.example.test',
            'password' => 'StrongPass123',
            'organization_id' => $organization->id,
            'role' => 'member',
            'email_verified_at' => now(),
        ]);
        $clerk->roles()->attach($clerkRole->id);

        $access = app(WarehouseAccessService::class);
        $access->setOrganizationRestrictsToAssigned($organization->id, true);
        $this->actingAs($clerk)
            ->post(route('purchase-orders.process-receiving', $po), [
                'items' => [['id' => $line->id, 'quantity_to_receive' => 4]],
            ])
            ->assertForbidden();
        $this->assertSame(0, $line->fresh()->quantity_received);
        $this->assertDatabaseCount('stock_adjustments', 0);
        $access->setOrganizationRestrictsToAssigned($organization->id, false);

        $this->actingAs($owner)
            ->post(route('purchase-orders.process-receiving', $po), [
                'items' => [['id' => $line->id, 'quantity_to_receive' => 4]],
            ])
            ->assertRedirect(route('purchase-orders.show', $po))
            ->assertSessionHasNoErrors()
            ->assertSessionHas('success');

        $line->refresh();
        $this->assertSame(4, $line->quantity_received);
        $this->assertSame(4, (int) $variant->fresh()->stock);
        $this->assertDatabaseHas('variant_location_stocks', [
            'organization_id' => $organization->id,
            'product_variant_id' => $variant->id,
            'location_id' => $location->id,
            'quantity' => 4,
        ]);
        $this->assertDatabaseHas('stock_adjustments', [
            'organization_id' => $organization->id,
            'product_variant_id' => $variant->id,
            'location_id' => $location->id,
            'type' => 'purchase',
            'adjustment_quantity' => 4,
        ]);
        $this->assertSame(PurchaseOrder::STATUS_PARTIAL, $po->fresh()->status);

        $this->actingAs($owner)
            ->post(route('purchase-orders.process-receiving', $po), [
                'items' => [['id' => $line->id, 'quantity_to_receive' => 8]],
            ])
            ->assertRedirect(route('purchase-orders.show', $po))
            ->assertSessionHasNoErrors()
            ->assertSessionHas('success');

        $line->refresh();
        $this->assertSame(12, $line->quantity_received);
        $this->assertSame(12, (int) $variant->fresh()->stock);
        $this->assertDatabaseHas('variant_location_stocks', [
            'organization_id' => $organization->id,
            'product_variant_id' => $variant->id,
            'location_id' => $location->id,
            'quantity' => 12,
        ]);
        $this->assertSame(PurchaseOrder::STATUS_RECEIVED, $po->fresh()->status);
        $this->assertSame($location->id, $line->receiving_location_id);
        $this->assertSame($policy->id, $line->replenishment_policy_id);
        $this->assertDatabaseCount('warehouses', 0);
    }
}
