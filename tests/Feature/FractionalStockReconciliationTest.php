<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Models\Product;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Services\BackorderService;
use App\Domains\Sales\Services\OrderService;
use App\Domains\Stock\Models\ProductLocation;
use App\Domains\Stock\Models\ProductLocationStock;
use App\Domains\Stock\Services\LocationStockReconciliationService;
use App\Domains\Stock\Services\ProductLocationStockService;
use App\Domains\Stock\Services\StockAuditService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Mail;
use Illuminate\Support\Facades\Notification;
use Tests\Feature\Api\Concerns\BuildsApiFixtures;
use Tests\TestCase;

/**
 * Regression coverage for decimal stock reconciliation: fractional quantities
 * must survive location reconciliation, stock audit completion and backorder
 * reconciliation without integer truncation.
 */
final class FractionalStockReconciliationTest extends TestCase
{
    use BuildsApiFixtures, RefreshDatabase;

    private Organization $org;

    private User $admin;

    private ProductLocation $location;

    protected function setUp(): void
    {
        parent::setUp();
        Mail::fake();
        Notification::fake();
        $this->markInstalled();
        $this->org = $this->makeOrganization('Decimal Recon Co');
        $this->admin = $this->makeAdmin($this->org);
        $this->actingAs($this->admin);
        $this->location = $this->makeLocation($this->org, 'Front');
    }

    private function fractionalProduct(string $stock, array $attributes = []): Product
    {
        return $this->makeProduct($this->org, array_merge([
            'stock' => $stock,
            'location_id' => $this->location->id,
            'allow_fractional_sales' => true,
        ], $attributes));
    }

    private function bin(Product $product, string $quantity): void
    {
        ProductLocationStock::query()->withoutGlobalScopes()->updateOrCreate(
            ['product_id' => $product->id, 'location_id' => $this->location->id],
            ['organization_id' => $this->org->id, 'quantity' => $quantity],
        );
    }

    private function binTotal(Product $product): int|float
    {
        return \App\Domains\Stock\Casts\Quantity::normalize(
            ProductLocationStock::where('product_id', $product->id)->sum('quantity')
        ) ?? 0;
    }

    public function test_location_reconciliation_detects_and_fixes_fractional_drift(): void
    {
        $drifted = $this->fractionalProduct('10.50');
        $this->bin($drifted, '10.25');
        $inSync = $this->fractionalProduct('4.50');
        $this->bin($inSync, '4.50');

        $service = app(LocationStockReconciliationService::class);
        $rows = $service->discrepancies($this->org->id)->keyBy(fn (array $row) => $row['product']->id);

        $this->assertCount(1, $rows);
        $this->assertSame(10.5, $rows[$drifted->id]['recorded_stock']);
        $this->assertSame(10.25, $rows[$drifted->id]['binned_total']);
        $this->assertSame(0.25, $rows[$drifted->id]['difference']);

        $this->assertSame(1, $service->reconcile($this->org->id));
        $this->assertSame(10.5, $this->binTotal($drifted));
        $this->assertSame('10.50', number_format((float) $drifted->fresh()->stock, 2, '.', ''));
        $this->assertCount(0, $service->discrepancies($this->org->id));
    }

    public function test_stock_audit_completion_does_not_truncate_fractional_on_hand(): void
    {
        $product = $this->fractionalProduct('0.50');
        $this->bin($product, '0.50');

        $audits = app(StockAuditService::class);
        $audit = $audits->create($this->org->id, $this->admin, [
            'name' => 'Decimal count',
            'audit_type' => 'location',
            'warehouse_location_id' => $this->location->id,
            'product_ids' => [$product->id],
        ]);
        $audits->start($audit, $this->admin);
        $item = $audit->items()->sole();

        $this->assertSame(0.5, $item->system_quantity);

        // Counted 0 against 0.50 on hand: the variance is -0.50, which leaves
        // 0 in stock. Integer truncation of on-hand (0.50 -> 0) would wrongly
        // refuse this as driving stock negative.
        $audits->recordCount($audit, $item, $this->admin, 0);
        $this->assertSame(1, $audits->complete($audit->fresh(), $this->admin));

        $item->refresh();
        $this->assertSame(-0.5, $item->discrepancy);
        $this->assertSame(0.0, (float) $product->fresh()->stock);
        $this->assertSame(0.0, (float) $this->binTotal($product));
    }

    public function test_backorder_reconciliation_fulfils_fractional_quantities(): void
    {
        $this->org->update(['settings' => ['backorders' => ['enabled' => true, 'default_allow' => false]]]);
        $product = $this->fractionalProduct('0', ['allow_backorder' => true]);

        $order = app(OrderService::class)->create([
            'customer_name' => 'Decimal Buyer',
            'status' => 'pending',
            'order_date' => '2026-12-21',
            'items' => [[
                'product_id' => $product->id,
                'quantity' => 2.5,
                'unit_price' => '10.00',
            ]],
        ], $this->admin);

        $item = $order->items()->sole();
        $this->assertSame(2.5, (float) $item->quantity_backordered);
        $this->assertNotNull($order->fresh()->backordered_at);

        // Stock arrives without the hook, to isolate the reconciliation service.
        Product::whereKey($product->id)->increment('stock', 1.25);
        app(ProductLocationStockService::class)->receive($product->fresh(), 1.25);

        $fulfilled = app(BackorderService::class)->reconcileForProduct($this->org->id, $product->id, null);

        $this->assertSame(1.25, $fulfilled);
        $this->assertSame(1.25, (float) $item->fresh()->quantity_backordered);
        $this->assertSame(1.25, (float) $item->fresh()->quantity_fulfilled);
        $this->assertSame(0.0, (float) $product->fresh()->stock);
        $this->assertNotNull(Order::findOrFail($order->id)->backordered_at);
    }
}
