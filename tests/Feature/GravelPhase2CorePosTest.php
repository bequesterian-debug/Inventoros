<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Exports\ElectroManagerProductsExport;
use App\Domains\Catalog\Imports\ElectroManagerWorkbook;
use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductUnit;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Sales\Enums\PaymentMethod;
use App\Domains\Sales\Enums\PaymentStatus;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Models\OrderPayment;
use App\Domains\Sales\Services\OrderPaymentService;
use App\Domains\Sales\Services\OrderService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Auth;
use Illuminate\Validation\ValidationException;
use Maatwebsite\Excel\Facades\Excel;
use PhpOffice\PhpSpreadsheet\Spreadsheet;
use PhpOffice\PhpSpreadsheet\Writer\Xlsx;
use Tests\TestCase;

final class GravelPhase2CorePosTest extends TestCase
{
    use RefreshDatabase;

    /** @var array<int, string> */
    private array $temporaryFiles = [];

    protected function tearDown(): void
    {
        foreach ($this->temporaryFiles as $path) {
            if (is_file($path)) {
                @unlink($path);
            }
        }

        parent::tearDown();
    }

    public function test_selling_unit_converts_stock_and_restocks_accurately_on_cancel_and_edit(): void
    {
        [$organization, $user] = $this->organizationAndAdmin();
        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'CABLE-001',
            'name' => '2.5mm Copper Cable',
            'price' => '120.00',
            'wholesale_price' => '100.00',
            'purchase_price' => '75.00',
            'currency' => 'KES',
            'stock' => '500.00',
            'allow_fractional_sales' => true,
            'is_active' => true,
        ]);
        $roll = ProductUnit::create([
            'organization_id' => $organization->id,
            'product_id' => $product->id,
            'name' => 'Roll',
            'abbreviation' => 'roll',
            'conversion_factor' => '100.000',
            'price' => '11000.00',
            'wholesale_price' => '9500.00',
            'is_base' => false,
            'is_active' => true,
            'position' => 1,
        ]);

        $order = app(OrderService::class)->create([
            'status' => 'pending',
            'order_date' => '2026-12-19',
            'items' => [[
                'product_id' => $product->id,
                'product_unit_id' => $roll->id,
                'quantity' => 1.5,
            ]],
        ], $user);

        $item = $order->items()->firstOrFail();
        $this->assertSame('Roll', $item->unit_name);
        $this->assertSame('roll', $item->unit_abbreviation);
        $this->assertSame('100.000', (string) $item->unit_conversion_factor);
        $this->assertSame(1.5, (float) $item->quantity);
        $this->assertSame(150.0, (float) $item->base_quantity);
        $this->assertSame('11000.00', (string) $item->unit_price);
        $this->assertSame('7500.00', (string) $item->unit_cost);
        $this->assertSame(350.0, (float) $product->fresh()->stock);

        // Editing to 2 rolls should deduct 200m total (remaining 300m)
        app(OrderService::class)->replaceItems($order, [[
            'product_id' => $product->id,
            'product_unit_id' => $roll->id,
            'quantity' => 2,
        ]], $user);
        $this->assertSame(300.0, (float) $product->fresh()->stock);

        // Cancelling restores all 200m (back to 500m)
        app(OrderService::class)->cancel($order->fresh(), $user);
        $this->assertSame(500.0, (float) $product->fresh()->stock);
    }

    public function test_server_side_wholesale_pricing_resolves_and_validates_product_and_unit_prices(): void
    {
        [$organization, $user] = $this->organizationAndAdmin();
        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'WS-001',
            'name' => 'LED Bulb 15W',
            'price' => '250.00',
            'wholesale_price' => '180.00',
            'currency' => 'KES',
            'stock' => '100',
            'is_active' => true,
        ]);
        $carton = ProductUnit::create([
            'organization_id' => $organization->id,
            'product_id' => $product->id,
            'name' => 'Carton',
            'abbreviation' => 'ctn',
            'conversion_factor' => '10.000',
            'price' => '2400.00',
            'wholesale_price' => '1700.00',
            'is_base' => false,
            'is_active' => true,
            'position' => 1,
        ]);

        // Product-level wholesale
        $order1 = app(OrderService::class)->create([
            'status' => 'pending',
            'pricing_mode' => 'wholesale',
            'order_date' => '2026-12-19',
            'items' => [[
                'product_id' => $product->id,
                'quantity' => 2,
            ]],
        ], $user);
        $this->assertSame('wholesale', $order1->pricing_mode);
        $this->assertSame('wholesale', $order1->items()->firstOrFail()->pricing_mode);
        $this->assertSame('180.00', (string) $order1->items()->firstOrFail()->unit_price);
        $this->assertSame('360.00', (string) $order1->total);

        // Unit-level wholesale
        $order2 = app(OrderService::class)->create([
            'status' => 'pending',
            'pricing_mode' => 'wholesale',
            'order_date' => '2026-12-19',
            'items' => [[
                'product_id' => $product->id,
                'product_unit_id' => $carton->id,
                'quantity' => 1,
            ]],
        ], $user);
        $this->assertSame('1700.00', (string) $order2->items()->firstOrFail()->unit_price);
        $this->assertSame('1700.00', (string) $order2->total);

        // Reject invalid pricing mode
        try {
            app(OrderService::class)->create([
                'status' => 'pending',
                'pricing_mode' => 'vip',
                'order_date' => '2026-12-19',
                'items' => [[
                    'product_id' => $product->id,
                    'quantity' => 1,
                ]],
            ], $user);
            $this->fail('Invalid pricing_mode must be rejected.');
        } catch (ValidationException $e) {
            $this->assertArrayHasKey('pricing_mode', $e->errors());
        }
    }

    public function test_walk_in_sales_work_with_optional_customer_name_on_create_and_edit(): void
    {
        [$organization, $user] = $this->organizationAndAdmin();
        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'WALK-001',
            'name' => 'Socket Single',
            'price' => '300.00',
            'currency' => 'KES',
            'stock' => '20',
            'is_active' => true,
        ]);

        $this->authenticatedStaffSession($user)
            ->post(route('orders.store'), [
                'customer_name' => '',
                'status' => 'pending',
                'order_date' => '2026-12-19',
                'pricing_mode' => 'retail',
                'items' => [[
                    'product_id' => $product->id,
                    'quantity' => 1,
                    'unit_price' => '300.00',
                ]],
            ])
            ->assertRedirect(route('orders.index'));

        $order = Order::query()->where('organization_id', $organization->id)->firstOrFail();
        $this->assertNull($order->customer_id);
        $this->assertNull($order->customer_name);

        $this->authenticatedStaffSession($user)
            ->put(route('orders.update', $order), [
                'customer_name' => '',
                'status' => 'pending',
                'order_date' => '2026-12-19',
                'pricing_mode' => 'retail',
                'items' => [[
                    'product_id' => $product->id,
                    'quantity' => 2,
                    'unit_price' => '300.00',
                ]],
            ])
            ->assertRedirect(route('orders.index'));

        $order->refresh();
        $this->assertNull($order->customer_name);
        $this->assertSame('600.00', (string) $order->total);
    }

    public function test_pos_checkout_split_payments_and_mpesa_duplicate_protection(): void
    {
        [$organization, $user] = $this->organizationAndAdmin();
        $product = Product::create([
            'organization_id' => $organization->id,
            'sku' => 'PAY-001',
            'name' => 'Circuit Breaker 32A',
            'price' => '1000.00',
            'currency' => 'KES',
            'stock' => '10',
            'is_active' => true,
        ]);

        // Split payment: Cash (no reference) + M-Pesa (with reference)
        $order1 = app(OrderService::class)->create([
            'status' => 'pending',
            'order_date' => '2026-12-19',
            'items' => [[
                'product_id' => $product->id,
                'quantity' => 1,
                'unit_price' => '1000.00',
            ]],
            'payments' => [
                ['method' => PaymentMethod::CASH->value, 'amount' => '400.00'],
                ['method' => PaymentMethod::MPESA->value, 'amount' => '600.00', 'reference' => ' ubx123abc '],
            ],
        ], $user);

        $this->assertSame(PaymentStatus::PAID, $order1->payment_status);
        $this->assertSame('1000.00', (string) $order1->amount_paid);
        $this->assertSame(2, $order1->payments()->count());
        $this->assertSame(9.0, (float) $product->fresh()->stock);

        // Duplicate M-Pesa reference on a new order rolls back the entire order and stock deduction
        try {
            app(OrderService::class)->create([
                'status' => 'pending',
                'order_date' => '2026-12-19',
                'items' => [[
                    'product_id' => $product->id,
                    'quantity' => 1,
                    'unit_price' => '1000.00',
                ]],
                'payments' => [
                    ['method' => PaymentMethod::MPESA->value, 'amount' => '1000.00', 'reference' => 'UBX123ABC'],
                ],
            ], $user);
            $this->fail('Duplicate M-Pesa reference must be rejected.');
        } catch (ValidationException $e) {
            $this->assertArrayHasKey('reference', $e->errors());
        }
        $this->assertSame(1, Order::query()->where('organization_id', $organization->id)->count());
        $this->assertSame(9.0, (float) $product->fresh()->stock);

        // Blank M-Pesa reference is optional and allowed multiple times
        $order2 = app(OrderService::class)->create([
            'status' => 'pending',
            'order_date' => '2026-12-19',
            'items' => [[
                'product_id' => $product->id,
                'quantity' => 1,
                'unit_price' => '1000.00',
            ]],
            'payments' => [
                ['method' => PaymentMethod::MPESA->value, 'amount' => '1000.00', 'reference' => ''],
            ],
        ], $user);
        $this->assertSame(PaymentStatus::PAID, $order2->payment_status);

        // Voiding the original M-Pesa payment frees its reference for reuse
        $mpesaPayment = OrderPayment::query()
            ->where('order_id', $order1->id)
            ->where('method', PaymentMethod::MPESA->value)
            ->firstOrFail();
        app(OrderPaymentService::class)->void($mpesaPayment, $user, 'Recorded on wrong order');

        $reused = app(OrderPaymentService::class)->record($order1->fresh(), $user, [
            'method' => PaymentMethod::MPESA->value,
            'amount' => '600.00',
            'reference' => 'UBX123ABC',
        ]);
        $this->assertSame('UBX123ABC', $reused->normalized_reference);
    }

    public function test_electromanager_repeated_descriptions_round_trip_without_duplication(): void
    {
        [$organization, $user] = $this->organizationAndAdmin();

        $book = new Spreadsheet();
        $sheet = $book->getActiveSheet();
        $sheet->setTitle('SWITCHES');
        $sheet->setCellValue([1, 1], 'Brand A');
        foreach (ElectroManagerWorkbook::HEADERS as $i => $h) {
            $sheet->setCellValue([$i + 1, 2], $h);
        }
        $sheet->fromArray(['2 WAY SWITCH', '100', '150', '5'], null, 'A3');
        $sheet->setCellValue([1, 5], 'Brand B');
        foreach (ElectroManagerWorkbook::HEADERS as $i => $h) {
            $sheet->setCellValue([$i + 1, 6], $h);
        }
        $sheet->fromArray(['2 WAY SWITCH', '200', '280', '8'], null, 'A7');

        $importPath = $this->temporaryPath();
        (new Xlsx($book))->save($importPath);

        $importer = app(ElectroManagerWorkbook::class);
        $firstPreview = $importer->preview($importPath);
        $firstResult = $importer->import($firstPreview, $user);
        $this->assertSame(2, $firstResult['created']);
        $this->assertSame(2, Product::query()->where('organization_id', $organization->id)->count());

        // Export to 4-column XLSX and re-import
        $exportPath = $this->temporaryPath();
        file_put_contents($exportPath, Excel::raw(new ElectroManagerProductsExport((int) $organization->id), \Maatwebsite\Excel\Excel::XLSX));

        $roundTripPreview = $importer->preview($exportPath);
        $this->assertTrue($roundTripPreview['valid']);
        $roundTripResult = $importer->import($roundTripPreview, $user);
        $this->assertSame(0, $roundTripResult['created']);
        $this->assertSame(2, $roundTripResult['updated']);
        $this->assertSame(2, Product::query()->where('organization_id', $organization->id)->count());
    }

    /** @return array{Organization, User} */
    private function organizationAndAdmin(): array
    {
        $organization = Organization::create([
            'name' => 'GRAVEL Phase 2 Test',
            'slug' => 'gravel-phase2-test',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $user = User::create([
            'name' => 'Phase 2 Admin',
            'email' => 'phase2-admin@example.test',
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

    private function temporaryPath(): string
    {
        $path = tempnam(sys_get_temp_dir(), 'gravel-p2-');
        if ($path === false) {
            throw new \RuntimeException('Could not create temporary file.');
        }
        $this->temporaryFiles[] = $path;

        return $path;
    }
}
