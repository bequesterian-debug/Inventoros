<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Models\Product;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Auth;
use Tests\TestCase;

final class ProductEditingTest extends TestCase
{
    use RefreshDatabase;

    public function test_product_edit_and_save_preserves_fractional_on_hand_stock(): void
    {
        [$organization, $user] = $this->organizationAndAdmin();
        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'EDIT-001',
            'name' => 'Fractional product',
            'price' => '125.50',
            'purchase_price' => '80.25',
            'stock' => '6.75',
            'min_stock' => 2,
            'max_stock' => 12,
            'is_active' => true,
            'has_variants' => false,
            'allow_backorder' => false,
        ]);

        $this->authenticatedStaffSession($user)
            ->get(route('products.edit', $product))
            ->assertOk()
            ->assertInertia(fn ($page) => $page
                ->component('Products/Edit')
                ->where('product.sku', 'EDIT-001')
                ->where('product.price', '125.50'));

        $this->authenticatedStaffSession($user)
            ->put(route('products.update', $product), [
                'sku' => 'EDIT-001',
                'name' => 'Edited fractional product',
                'price' => '130.25',
                'purchase_price' => '80.25',
                'min_stock' => '2',
                'max_stock' => '12',
                'allow_backorder' => false,
                'is_active' => true,
                'has_variants' => false,
                // A stale/forged stock value must never bypass the stock ledger.
                'stock' => '999.99',
            ])
            ->assertRedirect(route('products.index'));

        $product->refresh();
        $this->assertSame('Edited fractional product', $product->name);
        $this->assertSame('130.25', $product->price);
        $this->assertSame('6.75', (string) $product->stock);
    }

    public function test_fractional_reorder_threshold_is_rejected_before_sqlite_or_postgresql_write(): void
    {
        [$organization, $user] = $this->organizationAndAdmin();
        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'EDIT-002',
            'name' => 'Threshold product',
            'price' => '10.00',
            'stock' => '1.25',
            'min_stock' => 1,
            'is_active' => true,
        ]);

        $this->authenticatedStaffSession($user)
            ->from(route('products.edit', $product))
            ->put(route('products.update', $product), [
                'sku' => 'EDIT-002',
                'name' => 'Threshold product',
                'price' => '10.00',
                'min_stock' => '1.25',
                'allow_backorder' => false,
                'is_active' => true,
                'has_variants' => false,
            ])
            ->assertSessionHasErrors('min_stock');

        $this->assertSame('1', (string) $product->fresh()->min_stock);
        $this->assertSame('1.25', (string) $product->fresh()->stock);
    }

    /** @return array{Organization, User} */
    private function organizationAndAdmin(): array
    {
        $organization = Organization::create([
            'name' => 'Product Editing Test',
            'slug' => 'product-editing-test',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $user = User::create([
            'name' => 'Product Admin',
            'email' => 'product-admin@example.test',
            'password' => bcrypt('test-password'),
            'email_verified_at' => now(),
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        return [$organization, $user];
    }

    private function authenticatedStaffSession(User $user): self
    {
        return $this->actingAs($user)->withSession([
            'password_hash_web' => Auth::guard('web')->hashPasswordForCookie($user->getAuthPassword()),
        ]);
    }
}
