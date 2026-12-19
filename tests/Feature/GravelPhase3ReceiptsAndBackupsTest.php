<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductUnit;
use App\Domains\Documents\Services\DocumentPdfService;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Platform\Models\SystemSetting;
use App\Domains\Sales\Enums\PaymentMethod;
use App\Domains\Sales\Services\OrderService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\Storage;
use Tests\TestCase;

final class GravelPhase3ReceiptsAndBackupsTest extends TestCase
{
    use RefreshDatabase;

    protected function setUp(): void
    {
        parent::setUp();
        Storage::fake('local');
        SystemSetting::set('installed', true, 'boolean');
    }

    public function test_gravel_receipt_renders_fractional_units_wholesale_discounts_split_payments_and_archives_pdf(): void
    {
        config(['gravel.offline' => true, 'gravel.edition' => 'offline']);

        $organization = Organization::create([
            'name' => 'Nyandarua Electricals',
            'slug' => 'nyandarua-electricals',
            'email' => 'sales@nyandarua.test',
            'phone' => '+254 700 000 001',
            'address' => 'Biashara Street',
            'city' => 'Nairobi',
            'country' => 'Kenya',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);

        $admin = User::create([
            'name' => 'Shop Owner',
            'email' => 'owner@nyandarua.test',
            'password' => bcrypt('secret-pass'),
            'email_verified_at' => now(),
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $cable = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'CAB-2.5',
            'name' => '2.5mm Copper Cable',
            'price' => '120.00',
            'wholesale_price' => '100.00',
            'currency' => 'KES',
            'stock' => '500.00',
            'allow_fractional_sales' => true,
            'is_active' => true,
        ]);
        $roll = ProductUnit::create([
            'organization_id' => $organization->id,
            'product_id' => $cable->id,
            'name' => 'Roll',
            'abbreviation' => 'roll',
            'conversion_factor' => '100.000',
            'price' => '11000.00',
            'wholesale_price' => '9500.00',
            'is_base' => false,
            'is_active' => true,
            'position' => 1,
        ]);

        // 1.5 rolls @ KES 9,500.00 wholesale = 14,250.00 gross
        // 10% line discount = 1,425.00 -> net 12,825.00
        // KES 325.00 order discount -> total 12,500.00
        // Split payments: Cash 5,000.00 + M-Pesa 4,500.00 (ref: SHK999111) = 9,500.00 paid, 3,000.00 balance due
        $order = app(OrderService::class)->create([
            'customer_name' => '',
            'status' => 'pending',
            'pricing_mode' => 'wholesale',
            'order_date' => '2026-12-19',
            'discount_type' => 'fixed',
            'discount_value' => '325.00',
            'items' => [[
                'product_id' => $cable->id,
                'product_unit_id' => $roll->id,
                'quantity' => 1.5,
                'discount_type' => 'percent',
                'discount_value' => '10',
            ]],
            'payments' => [
                ['method' => PaymentMethod::CASH->value, 'amount' => '5000.00'],
                ['method' => PaymentMethod::MPESA->value, 'amount' => '4500.00', 'reference' => 'shk999111'],
            ],
        ], $admin);

        // Verify underlying transaction calculations before checking PDF rendering
        $this->assertSame('14250.00', (string) $order->subtotal);
        $this->assertSame('1750.00', (string) $order->discount_amount);
        $this->assertSame('12500.00', (string) $order->total);
        $this->assertSame('9500.00', (string) $order->amount_paid);
        $this->assertSame('3000.00', (string) $order->balanceDue());
        $this->assertSame(350.0, (float) $cable->fresh()->stock);

        $pdfs = app(DocumentPdfService::class);
        $html = view('pdf.invoice', $pdfs->orderInvoiceViewData($order->fresh(), false, true, 'receipt'))->render();

        $this->assertStringContainsString('GRAVEL', $html);
        $this->assertStringContainsString('RECEIPT', $html);
        $this->assertStringContainsString('Nyandarua Electricals', $html);
        $this->assertStringContainsString('Walk-in customer', $html);
        $this->assertStringContainsString('Wholesale Sale', $html);
        $this->assertStringContainsString('1.5 roll', $html);
        $this->assertStringContainsString('150 base units', $html);
        $this->assertStringContainsString('KES 9,500.00', $html);
        $this->assertStringContainsString('Line discounts', $html);
        $this->assertStringContainsString('-KES 1,425.00', $html);
        $this->assertStringContainsString('Order discount', $html);
        $this->assertStringContainsString('-KES 325.00', $html);
        $this->assertStringContainsString('KES 12,500.00', $html);
        $this->assertStringContainsString('Cash', $html);
        $this->assertStringContainsString('M-Pesa', $html);
        $this->assertStringContainsString('shk999111', $html);
        $this->assertStringContainsString('KES 3,000.00', $html);

        // Download endpoint must return a real PDF and archive it under receipts/
        $response = $this->actingAs($admin)
            ->withSession(['password_hash_web' => Auth::guard('web')->hashPasswordForCookie($admin->getAuthPassword())])
            ->get(route('orders.receipt.download', $order));

        $response->assertOk()->assertHeader('content-type', 'application/pdf');
        $this->assertStringStartsWith('%PDF', $response->getContent());

        $archived = Storage::disk('local')->allFiles('receipts/'.$organization->id.'/'.$order->fresh()->invoice_number);
        $this->assertCount(1, $archived);
        $this->assertStringStartsWith('%PDF', Storage::disk('local')->get($archived[0]));
    }
}
