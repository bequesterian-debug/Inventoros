<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Models\Product;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Organizations\Support\GravelRoles;
use App\Domains\Platform\Models\SystemSetting;
use App\Domains\Sales\Enums\PaymentMethod;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Services\OrderService;
use App\Support\GravelEdition;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\Route;
use Tests\TestCase;

final class GravelPhase4NetworkPermissionsTest extends TestCase
{
    use RefreshDatabase;

    protected function setUp(): void
    {
        parent::setUp();
        SystemSetting::set('installed', true, 'boolean');
    }

    public function test_gravel_feature_gating_applies_to_both_offline_and_network_editions(): void
    {
        Route::get('/__gravel-edition-gate-test', fn () => response('enabled'))
            ->middleware('gravel.feature:warehouses');

        config([
            'gravel.offline' => true,
            'gravel.edition' => 'offline',
            'gravel.features.warehouses' => false,
        ]);
        $this->assertTrue(GravelEdition::isGravel());
        $this->assertTrue(GravelEdition::isOffline());
        $this->get('/__gravel-edition-gate-test')->assertNotFound();

        config([
            'gravel.offline' => false,
            'gravel.edition' => 'network',
            'gravel.features.warehouses' => false,
        ]);
        $this->assertTrue(GravelEdition::isGravel());
        $this->assertTrue(GravelEdition::isNetwork());
        $this->get('/__gravel-edition-gate-test')->assertNotFound();

        config([
            'gravel.offline' => false,
            'gravel.edition' => null,
        ]);
        $this->assertFalse(GravelEdition::isGravel());
        $this->get('/__gravel-edition-gate-test')->assertOk()->assertSeeText('enabled');
    }

    public function test_owner_and_employee_permissions_are_enforced_at_backend_endpoints(): void
    {
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $organization = Organization::create([
            'name' => 'GRAVEL Network Shop',
            'slug' => 'gravel-network-shop',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $roles = GravelRoles::ensureForOrganization($organization);

        $owner = User::create([
            'name' => 'Shop Owner',
            'email' => 'owner@network.test',
            'password' => bcrypt('owner-pass'),
            'email_verified_at' => now(),
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);
        $owner->roles()->syncWithoutDetaching([$roles['owner']->id => ['organization_id' => $organization->id]]);

        $employee = User::create([
            'name' => 'Shop Cashier',
            'email' => 'cashier@network.test',
            'password' => bcrypt('cashier-pass'),
            'email_verified_at' => now(),
            'organization_id' => $organization->id,
            'role' => 'member',
        ]);
        $employee->roles()->syncWithoutDetaching([$roles['employee']->id => ['organization_id' => $organization->id]]);

        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'NET-001',
            'name' => 'Network Test Switch',
            'price' => '450.00',
            'purchase_price' => '300.00',
            'currency' => 'KES',
            'stock' => '25',
            'min_stock' => 5,
            'is_active' => true,
        ]);

        // Employee can view products, create orders, record checkout payments, and download receipts
        $this->authSession($employee)->get(route('products.index'))->assertOk();
        $this->authSession($employee)->get(route('orders.create'))->assertOk();
        $this->authSession($employee)->post(route('orders.store'), [
            'customer_name' => '',
            'status' => 'pending',
            'order_date' => '2026-12-19',
            'pricing_mode' => 'retail',
            'items' => [[
                'product_id' => $product->id,
                'quantity' => 1,
                'unit_price' => '450.00',
            ]],
            'payments' => [[
                'method' => PaymentMethod::CASH->value,
                'amount' => '450.00',
            ]],
        ])->assertRedirect(route('orders.index'));

        $order = Order::query()->where('organization_id', $organization->id)->firstOrFail();
        $this->authSession($employee)->get(route('orders.show', $order))->assertOk();
        $this->authSession($employee)->get(route('orders.receipt.download', $order))->assertOk();

        // Employee can access the personal settings hub, but MUST be denied owner-level endpoints (403 Forbidden)
        $this->authSession($employee)->get(route('settings.index'))->assertOk();
        $this->authSession($employee)->get(route('users.index'))->assertForbidden();
        $this->authSession($employee)->get(route('roles.index'))->assertForbidden();
        $this->authSession($employee)->get(route('settings.organization.index'))->assertForbidden();
        $this->authSession($employee)->patch(route('settings.organization.update.general'), ['name' => 'Unauthorized Rename'])->assertForbidden();
        $this->authSession($employee)->get(route('activity-log.index'))->assertForbidden();
        $this->authSession($employee)->get(route('reports.index'))->assertForbidden();
        $this->authSession($employee)->get(route('import-export.index'))->assertForbidden();
        $this->authSession($employee)->delete(route('orders.destroy', $order))->assertForbidden();
        $this->authSession($employee)->delete(route('products.destroy', $product))->assertForbidden();

        // Owner CAN access oversight and management endpoints
        $this->authSession($owner)->get(route('users.index'))->assertOk();
        $this->authSession($owner)->get(route('roles.index'))->assertOk();
        $this->authSession($owner)->get(route('settings.organization.index'))->assertOk();
        $this->authSession($owner)->get(route('activity-log.index'))->assertOk();
        $this->authSession($owner)->get(route('reports.index'))->assertOk();
        $this->authSession($owner)->get(route('import-export.index'))->assertOk();
    }

    private function authSession(User $user): self
    {
        return $this->actingAs($user)->withSession([
            'password_hash_web' => Auth::guard('web')->hashPasswordForCookie($user->getAuthPassword()),
        ]);
    }
}
