<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Models\Role;
use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Route;
use Inertia\Testing\AssertableInertia as Assert;
use Laravel\Sanctum\Sanctum;
use Tests\Feature\Warehouses\WarehouseAccessFixture;
use Tests\TestCase;

/**
 * Variant replenishment is available in GRAVEL Network Edition, but its
 * warehouse-specific feature gate must stay separate from Stock Transfers
 * and other warehouse modules. Offline single-location installs keep it hidden.
 */
final class GravelVariantReplenishmentNavigationTest extends TestCase
{
    use RefreshDatabase;
    use WarehouseAccessFixture;

    protected function setUp(): void
    {
        parent::setUp();
        $this->withoutVite();
        $this->setUpWarehouseAccess();
    }

    public function test_network_edition_serves_variant_replenishment_to_authorized_users(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $this->actingAs($this->admin)
            ->get(route('variant-replenishment.index'))
            ->assertOk()
            ->assertInertia(fn (Assert $page) => $page->component('Inventory/VariantReplenishment'));

        $this->actingAs($this->admin)
            ->get(route('variant-replenishment.options', ['warehouse_id' => $this->warehouseA->id]))
            ->assertOk()
            ->assertJsonFragment(['name' => 'Alpha Warehouse']);

        $this->actingAs($this->admin)
            ->get(route('products.index'))
            ->assertInertia(fn (Assert $page) => $page
                ->where('gravelOffline', true)
                ->where('gravelEdition', 'network')
                ->where('gravelFeatures.variant_replenishment', true)
                ->where('gravelFeatures.warehouses', false));
    }

    public function test_network_edition_serves_variant_replenishment_api_to_authorized_tokens(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        Sanctum::actingAs($this->admin, ['view_products']);

        $this->getJson('/api/v1/variant-replenishment')->assertOk();
    }

    public function test_network_edition_keeps_variant_replenishment_permission_protected(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $role = Role::create([
            'name' => 'Product Viewer Without Access',
            'slug' => 'product-viewer-without-access-'.uniqid(),
            'organization_id' => $this->organization->id,
            'is_system' => false,
            'permissions' => [],
        ]);
        $user = User::factory()->forOrganization($this->organization->id)->create(['name' => 'No Product Access']);
        $user->roles()->attach($role->id);

        $this->actingAs($user)->get(route('variant-replenishment.index'))->assertForbidden();
        $this->actingAs($user)->get(route('variant-replenishment.options'))->assertForbidden();
        $this->actingAs($user)->post(route('variant-replenishment.store'), [])->assertForbidden();
    }

    public function test_guest_cannot_open_variant_replenishment(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $this->get(route('variant-replenishment.index'))->assertRedirect(route('login'));
    }

    public function test_network_edition_keeps_stock_transfers_hidden(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $this->actingAs($this->admin)->get(route('stock-transfers.index'))->assertNotFound();
    }

    public function test_offline_edition_still_hides_variant_replenishment(): void
    {
        config(['gravel.offline' => true, 'gravel.edition' => 'offline']);

        $this->actingAs($this->admin)->get(route('variant-replenishment.index'))->assertNotFound();
        $this->actingAs($this->admin)->getJson('/api/v1/variant-replenishment')->assertNotFound();
    }

    public function test_variant_replenishment_routes_keep_feature_and_permission_middleware(): void
    {
        $web = Route::getRoutes()->getByName('variant-replenishment.index');
        $api = Route::getRoutes()->getByName('api.variant-replenishment.index');

        $this->assertNotNull($web);
        $this->assertNotNull($api);
        $this->assertContains('gravel.feature:variant_replenishment', $web->gatherMiddleware());
        $this->assertContains('permission:view_products', $web->gatherMiddleware());
        $this->assertContains('gravel.feature:variant_replenishment', $api->gatherMiddleware());
        $this->assertContains('api.permission:view_products', $api->gatherMiddleware());
    }

}
