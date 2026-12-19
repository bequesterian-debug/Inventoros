<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Exports\ElectroManagerProductsExport;
use App\Domains\Catalog\Imports\ElectroManagerWorkbook;
use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductCategory;
use App\Domains\Catalog\Models\ProductUnit;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Organizations\Support\GravelRoles;
use App\Domains\Platform\Models\SystemSetting;
use App\Domains\Sales\Enums\DiscountType;
use App\Domains\Sales\Enums\PaymentMethod;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Models\OrderPayment;
use App\Domains\Sales\Services\OrderPaymentService;
use App\Domains\Sales\Services\OrderService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;
use Maatwebsite\Excel\Facades\Excel;
use PhpOffice\PhpSpreadsheet\IOFactory;
use PhpOffice\PhpSpreadsheet\Spreadsheet;
use Tests\TestCase;

final class GravelPhase5PerformanceAndReliabilityTest extends TestCase
{
    use RefreshDatabase;

    private Organization $org;

    private User $owner;

    /** @var array<int, ProductCategory> */
    private array $categories = [];

    protected function setUp(): void
    {
        parent::setUp();
        SystemSetting::set('installed', true, 'boolean');
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $this->org = Organization::create([
            'name' => 'GRAVEL Scale Benchmark Shop',
            'slug' => 'gravel-scale-benchmark',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $roles = GravelRoles::ensureForOrganization($this->org);

        $this->owner = User::create([
            'name' => 'Benchmark Owner',
            'email' => 'owner@benchmark.test',
            'password' => bcrypt('benchmark-pass'),
            'email_verified_at' => now(),
            'organization_id' => $this->org->id,
            'role' => 'admin',
        ]);
        $this->owner->roles()->syncWithoutDetaching([$roles['owner']->id => ['organization_id' => $this->org->id]]);

        foreach (['Cables & Wiring', 'Switches & Sockets', 'Lighting', 'Breakers & Panels', 'Conduits & Accessories'] as $index => $name) {
            $this->categories[] = ProductCategory::create([
                'organization_id' => $this->org->id,
                'name' => $name,
                'slug' => 'cat-'.($index + 1),
                'is_active' => true,
            ]);
        }
    }

    public function test_benchmarks_1200_products_and_350_orders_navigation_and_search(): void
    {
        $this->seedScaleDataset(1200, 350);

        $sampleOrder = Order::query()->where('organization_id', $this->org->id)->firstOrFail();
        $firstCategoryId = $this->categories[0]->id;

        $routes = [
            'dashboard' => route('dashboard'),
            'products.index' => route('products.index'),
            'products.search' => route('products.index', ['search' => 'Cable']),
            'products.category' => route('products.index', ['category' => $firstCategoryId]),
            'products.low_stock' => route('products.index', ['low_stock' => 1]),
            'products.per_page_100' => route('products.index', ['per_page' => 100]),
            'orders.index' => route('orders.index'),
            'orders.create' => route('orders.create'),
            'orders.show' => route('orders.show', $sampleOrder),
            'reports.index' => route('reports.index'),
        ];

        $driver = DB::connection()->getDriverName();
        $metrics = [];

        foreach ($routes as $label => $url) {
            DB::flushQueryLog();
            DB::enableQueryLog();
            $started = hrtime(true);

            $response = $this->authSession($this->owner)->get($url);

            $elapsedMs = (hrtime(true) - $started) / 1_000_000;
            $queries = count(DB::getQueryLog());
            DB::disableQueryLog();

            $response->assertOk();
            $metrics[$label] = [
                'ms' => round($elapsedMs, 2),
                'queries' => $queries,
            ];
        }

        // Write benchmark output for report capture
        $reportPath = sys_get_temp_dir().DIRECTORY_SEPARATOR."gravel-phase5-bench-{$driver}.json";
        file_put_contents($reportPath, (string) json_encode([
            'driver' => $driver,
            'products' => Product::query()->where('organization_id', $this->org->id)->count(),
            'orders' => Order::query()->where('organization_id', $this->org->id)->count(),
            'metrics' => $metrics,
        ], JSON_PRETTY_PRINT));

        // Guardrails: avoid N+1 explosions and catastrophic latencies
        $this->assertLessThan(30, $metrics['products.index']['queries'], 'products.index has unexpected query explosion');
        $this->assertLessThan(35, $metrics['products.per_page_100']['queries'], 'products.index per_page=100 has N+1 query explosion');
        $this->assertLessThan(30, $metrics['products.search']['queries'], 'products.search has unexpected query explosion');
        $this->assertLessThan(40, $metrics['orders.index']['queries'], 'orders.index has unexpected query explosion');
        $this->assertLessThan(5000, $metrics['dashboard']['ms'], 'dashboard exceeded 5s budget');
    }

    public function test_realistic_fractional_wholesale_discount_and_mpesa_duplicate_guards(): void
    {
        $cable = Product::create([
            'organization_id' => $this->org->id,
            'category_id' => $this->categories[0]->id,
            'sku' => 'CAB-SCALE-01',
            'name' => 'Twin & Earth Cable 2.5mm',
            'price' => '150.00',
            'wholesale_price' => '125.00',
            'purchase_price' => '100.00',
            'currency' => 'KES',
            'stock' => '20.00',
            'allow_fractional_sales' => true,
            'min_stock' => 2,
            'is_active' => true,
        ]);

        $metreUnit = ProductUnit::create([
            'organization_id' => $this->org->id,
            'product_id' => $cable->id,
            'name' => 'Metre',
            'abbreviation' => 'm',
            'conversion_factor' => '0.500',
            'price' => '75.00',
            'wholesale_price' => '62.50',
            'is_base' => false,
            'is_active' => true,
            'position' => 1,
        ]);

        $orderService = app(OrderService::class);
        $paymentService = app(OrderPaymentService::class);

        // 1. Wholesale fractional order with discount + split Cash + M-Pesa
        $order1 = $orderService->create([
            'customer_name' => '',
            'status' => 'pending',
            'order_date' => '2026-12-20',
            'pricing_mode' => 'wholesale',
            'discount_type' => DiscountType::FIXED->value,
            'discount_value' => '25.00',
            'items' => [[
                'product_id' => $cable->id,
                'product_unit_id' => $metreUnit->id,
                'quantity' => 5, // 5 * 0.50 = 2.50 base units
                'unit_price' => '62.50', // 312.50 subtotal - 25.00 = 287.50 total
            ]],
            'payments' => [
                ['method' => PaymentMethod::CASH->value, 'amount' => '87.50'],
                ['method' => PaymentMethod::MPESA->value, 'amount' => '200.00', 'reference' => '  qkt998877  '],
            ],
        ], $this->owner);

        $cable->refresh();
        $this->assertSame('17.50', number_format((float) $cable->stock, 2, '.', ''));
        $this->assertSame('287.50', number_format((float) $order1->total, 2, '.', ''));

        // 2. Duplicate M-Pesa reference (normalized case/whitespace) MUST be rejected
        $rejected = false;
        try {
            $orderService->create([
                'customer_name' => '',
                'status' => 'pending',
                'order_date' => '2026-12-20',
                'pricing_mode' => 'retail',
                'items' => [[
                    'product_id' => $cable->id,
                    'quantity' => '1.25',
                    'unit_price' => '150.00',
                ]],
                'payments' => [
                    ['method' => PaymentMethod::MPESA->value, 'amount' => '187.50', 'reference' => 'QKT998877'],
                ],
            ], $this->owner);
        } catch (ValidationException $e) {
            $this->assertArrayHasKey('reference', $e->errors());
            $rejected = true;
        }
        $this->assertTrue($rejected, 'Duplicate M-Pesa reference must be rejected.');

        // Stock must remain completely untouched after rejected order
        $cable->refresh();
        $this->assertSame('17.50', number_format((float) $cable->stock, 2, '.', ''));

        // 3. Voiding the earlier M-Pesa payment frees the reference for reuse
        $mpesaPayment = OrderPayment::query()
            ->where('order_id', $order1->id)
            ->where('method', PaymentMethod::MPESA->value)
            ->firstOrFail();
        $paymentService->void($mpesaPayment, $this->owner, 'Corrected reference entry');

        $order2 = $orderService->create([
            'customer_name' => '',
            'status' => 'pending',
            'order_date' => '2026-12-20',
            'pricing_mode' => 'retail',
            'items' => [[
                'product_id' => $cable->id,
                'quantity' => '2.50',
                'unit_price' => '150.00',
            ]],
            'payments' => [
                ['method' => PaymentMethod::MPESA->value, 'amount' => '375.00', 'reference' => 'QKT998877'],
            ],
        ], $this->owner);

        $cable->refresh();
        $this->assertSame('15.00', number_format((float) $cable->stock, 2, '.', ''));
        $this->assertNotNull($order2->id);

        // 4. Attempting to sell more than remaining stock must fail atomically without going negative
        $insufficientRejected = false;
        try {
            $orderService->create([
                'customer_name' => '',
                'status' => 'pending',
                'order_date' => '2026-12-20',
                'pricing_mode' => 'retail',
                'items' => [[
                    'product_id' => $cable->id,
                    'quantity' => '15.01',
                    'unit_price' => '150.00',
                ]],
            ], $this->owner);
        } catch (\Throwable) {
            $insufficientRejected = true;
        }
        $this->assertTrue($insufficientRejected, 'Overselling beyond stock must be rejected.');

        $cable->refresh();
        $this->assertSame('15.00', number_format((float) $cable->stock, 2, '.', ''));
    }

    public function test_large_electromanager_1050_product_import_export_round_trip(): void
    {
        $workbookPath = sys_get_temp_dir().DIRECTORY_SEPARATOR.'gravel-em-1050-'.uniqid('', true).'.xlsx';
        $spreadsheet = new Spreadsheet;
        $sheet = $spreadsheet->getActiveSheet();
        $sheet->setTitle('ELECTRO 1050');

        $rowNum = 1;
        $totalRows = 1050;
        $sectionSize = 150;
        $itemIndex = 0;

        while ($itemIndex < $totalRows) {
            $sectionNo = intdiv($itemIndex, $sectionSize) + 1;
            $sheet->setCellValue("B{$rowNum}", "SECTION {$sectionNo} ITEMS");
            $rowNum++;
            $sheet->setCellValue("B{$rowNum}", 'Item Description');
            $sheet->setCellValue("C{$rowNum}", 'Buying Price (KES)');
            $sheet->setCellValue("D{$rowNum}", 'Selling Price (KES)');
            $sheet->setCellValue("E{$rowNum}", 'Quantity');
            $rowNum++;

            for ($i = 0; $i < $sectionSize && $itemIndex < $totalRows; $i++, $itemIndex++) {
                $qty = ($itemIndex % 5 === 0) ? round(10.25 + ($itemIndex % 7) * 0.5, 2) : (float) (5 + ($itemIndex % 20));
                $sheet->setCellValue("B{$rowNum}", sprintf('Benchmark Electrical Item #%04d', $itemIndex + 1));
                $sheet->setCellValue("C{$rowNum}", round(100.50 + $itemIndex * 0.75, 2));
                $sheet->setCellValue("D{$rowNum}", round(150.75 + $itemIndex * 1.10, 2));
                $sheet->setCellValue("E{$rowNum}", $qty);
                $rowNum++;
            }
            $rowNum++; // Blank separator row
        }

        IOFactory::createWriter($spreadsheet, 'Xlsx')->save($workbookPath);

        try {
            $workbook = app(ElectroManagerWorkbook::class);

            $t0 = hrtime(true);
            $preview = $workbook->preview($workbookPath);
            $previewMs = (hrtime(true) - $t0) / 1_000_000;

            $this->assertTrue($preview['valid']);
            $this->assertCount(1050, $preview['rows']);
            $this->assertCount(0, $preview['errors']);

            $t1 = hrtime(true);
            $imported = $workbook->import($preview, $this->owner);
            $importMs = (hrtime(true) - $t1) / 1_000_000;

            $this->assertSame(1050, $imported['created']);
            $this->assertSame(0, $imported['updated']);

            // Export back to ElectroManager format and verify re-import produces 0 duplicates / 1050 updates
            $exportPath = sys_get_temp_dir().DIRECTORY_SEPARATOR.'gravel-em-1050-export-'.uniqid('', true).'.xlsx';
            $t2 = hrtime(true);
            file_put_contents($exportPath, Excel::raw(new ElectroManagerProductsExport((int) $this->org->id), \Maatwebsite\Excel\Excel::XLSX));
            $exportMs = (hrtime(true) - $t2) / 1_000_000;

            try {
                $roundTripPreview = $workbook->preview($exportPath);
                $this->assertTrue($roundTripPreview['valid']);
                $roundTripResult = $workbook->import($roundTripPreview, $this->owner);
                $this->assertSame(0, $roundTripResult['created']);
                $this->assertSame(1050, $roundTripResult['updated']);
            } finally {
                @unlink($exportPath);
            }

            $driver = DB::connection()->getDriverName();
            file_put_contents(
                sys_get_temp_dir().DIRECTORY_SEPARATOR."gravel-phase5-em-{$driver}.json",
                (string) json_encode([
                    'driver' => $driver,
                    'rows' => 1050,
                    'preview_ms' => round($previewMs, 2),
                    'import_ms' => round($importMs, 2),
                    'export_ms' => round($exportMs, 2),
                ], JSON_PRETTY_PRINT),
            );
        } finally {
            @unlink($workbookPath);
        }
    }

    private function seedScaleDataset(int $productCount, int $orderCount): void
    {
        $now = now()->toDateTimeString();
        $categoryIds = array_map(static fn (ProductCategory $c): int => $c->id, $this->categories);
        $catCount = count($categoryIds);

        $productRows = [];
        for ($i = 1; $i <= $productCount; $i++) {
            $isCable = ($i % 4 === 0);
            $isLow = ($i % 15 === 0);
            $name = $isCable
                ? sprintf('Armoured Cable %d.%dmm Roll #%04d', 1 + ($i % 6), $i % 10, $i)
                : sprintf('Electrical Component Item #%04d', $i);

            $productRows[] = [
                'organization_id' => $this->org->id,
                'category_id' => $categoryIds[$i % $catCount],
                'sku' => sprintf('SKU-%05d', $i),
                'name' => $name,
                'price' => number_format(120 + ($i % 50) * 15.5, 2, '.', ''),
                'wholesale_price' => number_format(100 + ($i % 50) * 12.0, 2, '.', ''),
                'purchase_price' => number_format(80 + ($i % 50) * 9.5, 2, '.', ''),
                'currency' => 'KES',
                'stock' => $isLow ? '1.50' : number_format(20 + ($i % 40) + (($i % 3 === 0) ? 0.25 : 0.0), 2, '.', ''),
                'min_stock' => 5,
                'allow_fractional_sales' => $isCable,
                'is_active' => true,
                'created_at' => $now,
                'updated_at' => $now,
            ];

            if (count($productRows) === 250) {
                DB::table('products')->insert($productRows);
                $productRows = [];
            }
        }
        if ($productRows !== []) {
            DB::table('products')->insert($productRows);
        }

        $orderRows = [];
        for ($i = 1; $i <= $orderCount; $i++) {
            $subtotal = 500 + ($i % 20) * 125.50;
            $discount = ($i % 5 === 0) ? 25.00 : 0.00;
            $total = $subtotal - $discount;
            $orderRows[] = [
                'organization_id' => $this->org->id,
                'order_number' => sprintf('ORD-BENCH-%05d', $i),
                'customer_name' => ($i % 3 === 0) ? null : "Demo Customer {$i}",
                'pricing_mode' => ($i % 4 === 0) ? 'wholesale' : 'retail',
                'status' => ($i % 6 === 0) ? 'pending' : 'shipped',
                'order_date' => now()->subDays($i % 28)->toDateString(),
                'subtotal' => number_format($subtotal, 2, '.', ''),
                'discount_type' => ($discount > 0) ? DiscountType::FIXED->value : null,
                'discount_value' => ($discount > 0) ? number_format($discount, 2, '.', '') : null,
                'discount_amount' => number_format($discount, 2, '.', ''),
                'total' => number_format($total, 2, '.', ''),
                'currency' => 'KES',
                'created_by' => $this->owner->id,
                'created_at' => $now,
                'updated_at' => $now,
            ];
            if (count($orderRows) === 100) {
                DB::table('orders')->insert($orderRows);
                $orderRows = [];
            }
        }
        if ($orderRows !== []) {
            DB::table('orders')->insert($orderRows);
        }
    }

    private function authSession(User $user): self
    {
        return $this->actingAs($user)->withSession([
            'password_hash_web' => Auth::guard('web')->hashPasswordForCookie($user->getAuthPassword()),
        ]);
    }
}
