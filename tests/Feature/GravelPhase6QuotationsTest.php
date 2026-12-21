<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductUnit;
use App\Domains\Documents\Services\DocumentPdfService;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Organizations\Support\GravelRoles;
use App\Domains\Platform\Exceptions\InvalidStateException;
use App\Domains\Platform\Models\SystemSetting;
use App\Domains\Sales\Enums\DiscountType;
use App\Domains\Sales\Enums\OrderStatus;
use App\Domains\Sales\Enums\PaymentMethod;
use App\Domains\Sales\Enums\PaymentStatus;
use App\Domains\Sales\Enums\QuotationStatus;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Models\OrderPayment;
use App\Domains\Sales\Models\Quotation;
use App\Domains\Sales\Services\OrderPaymentService;
use App\Domains\Sales\Services\OrderService;
use App\Domains\Sales\Services\QuotationService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Artisan;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\Storage;
use Illuminate\Validation\ValidationException;
use Inertia\Testing\AssertableInertia as Assert;
use Tests\TestCase;

final class GravelPhase6QuotationsTest extends TestCase
{
    use RefreshDatabase;

    private Organization $org;

    private User $owner;

    private Product $cable;

    private ProductUnit $rollUnit;

    protected function setUp(): void
    {
        parent::setUp();
        Storage::fake('local');
        SystemSetting::set('installed', true, 'boolean');
        config(['gravel.offline' => false, 'gravel.edition' => 'network']);

        $this->org = Organization::create([
            'name' => 'Alpha Electrical Ltd',
            'slug' => 'alpha-electrical',
            'email' => 'sales@alpha.test',
            'phone' => '+254 700 111 222',
            'address' => '10 Industrial Way',
            'city' => 'Nairobi',
            'country' => 'Kenya',
            'tax_id' => 'P051112223A',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $roles = GravelRoles::ensureForOrganization($this->org);

        $this->owner = User::create([
            'name' => 'Alpha Owner',
            'email' => 'owner@alpha.test',
            'password' => bcrypt('secret-pass'),
            'email_verified_at' => now(),
            'organization_id' => $this->org->id,
            'role' => 'admin',
        ]);
        $this->owner->roles()->syncWithoutDetaching([$roles['owner']->id => ['organization_id' => $this->org->id]]);

        $this->cable = Product::create([
            'organization_id' => $this->org->id,
            'sku' => 'CAB-25',
            'name' => '2.5mm Copper Cable',
            'price' => '100.00',
            'wholesale_price' => '80.00',
            'purchase_price' => '60.00',
            'currency' => 'KES',
            'stock' => '50.00',
            'min_stock' => 5,
            'allow_fractional_sales' => true,
            'is_active' => true,
        ]);

        $this->rollUnit = ProductUnit::create([
            'organization_id' => $this->org->id,
            'product_id' => $this->cable->id,
            'name' => 'Half Roll',
            'abbreviation' => 'hroll',
            'conversion_factor' => '10.000',
            'price' => '950.00',
            'wholesale_price' => '750.00',
            'is_base' => false,
            'is_active' => true,
            'position' => 1,
        ]);
    }

    public function test_quotation_lifecycle_snapshots_pdf_archiving_and_no_stock_deduction(): void
    {
        $service = app(QuotationService::class);
        $pdfs = app(DocumentPdfService::class);

        $q1 = $service->create([
            'customer_name' => 'Acme Contractors',
            'customer_phone' => '+254 711 222 333',
            'pricing_mode' => 'wholesale',
            'discount_type' => DiscountType::FIXED->value,
            'discount_value' => '50.00',
            'notes' => 'Delivery within 24 hours',
            'terms' => 'Valid for 14 days',
            'items' => [
                [
                    'product_id' => $this->cable->id,
                    'product_unit_id' => $this->rollUnit->id,
                    'quantity' => 2, // 2 * 750 = 1500.00 (base qty 20.000)
                ],
                [
                    'is_custom' => true,
                    'description' => 'Site Inspection Fee',
                    'unit_name' => 'Visit',
                    'quantity' => 1,
                    'unit_price' => '500.00',
                    'tax_rate' => '16',
                ],
            ],
        ], $this->owner);

        // Sequential numbering check
        $q2 = $service->duplicate($q1, $this->owner);
        $this->assertNotSame($q1->quotation_number, $q2->quotation_number);
        $this->assertStringEndsWith('-0001', $q1->quotation_number);
        $this->assertStringEndsWith('-0002', $q2->quotation_number);

        // Math: subtotal = 1500 + 500 = 2000; tax = 80 (16% of 500); discount = 50; total = 2030.00
        $this->assertSame('2000.00', (string) $q1->subtotal);
        $this->assertSame('80.00', (string) $q1->tax);
        $this->assertSame('50.00', (string) $q1->discount_amount);
        $this->assertSame('2030.00', (string) $q1->total);

        // Custom item must NOT create an inventory product
        $this->assertSame(1, Product::query()->where('organization_id', $this->org->id)->count());

        // No order, no payment, no stock deduction
        $this->assertSame(0, Order::query()->where('organization_id', $this->org->id)->count());
        $this->assertSame(0, OrderPayment::query()->count());
        $this->assertSame('50.00', number_format((float) $this->cable->fresh()->stock, 2, '.', ''));

        // Issue freezes business profile & archives immutable PDF
        $issued = $service->issue($q1, $this->owner);
        $this->assertSame(QuotationStatus::ISSUED, $issued->status);
        $this->assertSame('Alpha Electrical Ltd', $issued->business_profile_snapshot['name']);
        $this->assertSame('P051112223A', $issued->business_profile_snapshot['tax_id']);
        $this->assertNotNull($issued->latest_pdf_path);
        $this->assertTrue(Storage::disk('local')->exists($issued->latest_pdf_path));
        $originalPdfBytes = Storage::disk('local')->get($issued->latest_pdf_path);
        $this->assertStringStartsWith('%PDF', (string) $originalPdfBytes);

        // Subsequent organization & product edits MUST NOT alter issued quotation snapshot or archived PDF
        $this->org->update(['name' => 'Renamed Electrical Corp', 'tax_id' => 'P999999999Z']);
        $this->cable->update(['name' => 'Changed Product Name', 'wholesale_price' => '999.00']);

        $issued->refresh();
        $firstItem = $issued->items()->firstOrFail();
        $this->assertSame('2.5mm Copper Cable', $firstItem->description);
        $this->assertSame('750.00', (string) $firstItem->unit_price);
        $this->assertSame('Alpha Electrical Ltd', $issued->business_profile_snapshot['name']);
        $this->assertSame($originalPdfBytes, Storage::disk('local')->get($issued->latest_pdf_path));

        // Reject & cancel safeguards on non-converted duplicate
        $rejected = $service->reject($q2, $this->owner, 'Price too high');
        $this->assertSame(QuotationStatus::REJECTED, $rejected->status);
        $this->assertSame('quotation_rejected', $rejected->overall_progress);

        // Re-check controller PDF download serves immutable archived bytes
        $resp = $this->authSession($this->owner)->get(route('quotations.pdf.download', $issued));
        $resp->assertOk();
        $this->assertSame($originalPdfBytes, $resp->getContent());
        $this->assertStringStartsWith('%PDF', $pdfs->quotationPdf($issued)->output());
    }

    public function test_conversion_creates_unpaid_order_deducts_stock_once_and_blocks_duplicates_and_custom_items(): void
    {
        $service = app(QuotationService::class);
        $payments = app(OrderPaymentService::class);

        // 1. Custom item quote MUST refuse conversion
        $customQuote = $service->create([
            'customer_name' => 'Custom Customer',
            'items' => [[
                'is_custom' => true,
                'description' => 'Unmapped Custom Service',
                'quantity' => 1,
                'unit_price' => '300.00',
            ]],
        ], $this->owner);

        $customBlocked = false;
        try {
            $service->convertToOrder($customQuote, $this->owner);
        } catch (ValidationException) {
            $customBlocked = true;
        }
        $this->assertTrue($customBlocked, 'Unmapped custom items must block automatic conversion.');
        $this->assertSame(0, Order::query()->where('organization_id', $this->org->id)->count());

        // 2. Catalogue-linked fractional wholesale quote converts cleanly to UNPAID order
        $quote = $service->create([
            'customer_name' => 'Verified Buyer',
            'pricing_mode' => 'wholesale',
            'discount_type' => DiscountType::FIXED->value,
            'discount_value' => '100.00',
            'items' => [[
                'product_id' => $this->cable->id,
                'product_unit_id' => $this->rollUnit->id,
                'quantity' => 1.5, // 1.5 * 10 = 15.00 base units deducted
            ]],
        ], $this->owner);

        $quote = $service->issue($quote, $this->owner);
        $this->assertSame('pending', $quote->overall_progress);
        $this->assertSame('50.00', number_format((float) $this->cable->fresh()->stock, 2, '.', ''));

        $order = $service->convertToOrder($quote, $this->owner);
        $this->assertSame(PaymentStatus::UNPAID, $order->payment_status);
        $this->assertSame('0.00', (string) $order->amount_paid);
        $this->assertSame(0, $order->payments()->count());
        $this->assertSame('35.00', number_format((float) $this->cable->fresh()->stock, 2, '.', ''));

        $quote->refresh();
        $this->assertSame(QuotationStatus::CONVERTED, $quote->status);
        $this->assertSame($order->id, $quote->converted_order_id);
        $this->assertSame('ordered_unpaid', $quote->overall_progress);

        // 3. Duplicate conversion MUST be rejected without touching stock
        $dupBlocked = false;
        try {
            $service->convertToOrder($quote, $this->owner);
        } catch (InvalidStateException) {
            $dupBlocked = true;
        }
        $this->assertTrue($dupBlocked, 'Duplicate conversion must be rejected.');
        $this->assertSame('35.00', number_format((float) $this->cable->fresh()->stock, 2, '.', ''));

        // 4. Separate payment & fulfilment progress dimensions
        $payments->record($order, $this->owner, [
            'method' => PaymentMethod::CASH->value,
            'amount' => '200.00',
        ]);
        $this->assertSame('partially_paid', $quote->fresh()->overall_progress);

        $remaining = (string) $order->fresh()->balanceDue();
        $payments->record($order->fresh(), $this->owner, [
            'method' => PaymentMethod::MPESA->value,
            'amount' => $remaining,
            'reference' => 'QKTPHASE6PAY1',
        ]);
        // Paid but NOT shipped => must NOT say completed!
        $this->assertSame('paid_awaiting_fulfilment', $quote->fresh()->overall_progress);

        $order->fresh()->forceFill(['status' => OrderStatus::DELIVERED->value])->save();
        $this->assertSame('completed_paid', $quote->fresh()->overall_progress);

        // 5. Cancelled linked order (separate quotation) reflects accurately without deleting/rewriting quotation
        $cancelQuote = $service->create([
            'customer_name' => 'Cancel Check Buyer',
            'pricing_mode' => 'retail',
            'items' => [[
                'product_id' => $this->cable->id,
                'quantity' => 1,
                'unit_price' => '100.00',
            ]],
        ], $this->owner);
        $cancelOrder = $service->convertToOrder($cancelQuote, $this->owner);
        $this->assertSame('ordered_unpaid', $cancelQuote->fresh()->overall_progress);
        app(OrderService::class)->cancel($cancelOrder->fresh(), $this->owner);
        $this->assertSame('order_cancelled', $cancelQuote->fresh()->overall_progress);
        $this->assertSame(QuotationStatus::CONVERTED, $cancelQuote->fresh()->status);
    }

    public function test_http_endpoints_and_cross_organization_isolation(): void
    {
        $otherOrg = Organization::create([
            'name' => 'Other Shop',
            'slug' => 'other-shop',
            'currency' => 'KES',
            'timezone' => 'Africa/Nairobi',
            'is_active' => true,
        ]);
        $otherRoles = GravelRoles::ensureForOrganization($otherOrg);
        $otherOwner = User::create([
            'name' => 'Other Owner',
            'email' => 'owner@other.test',
            'password' => bcrypt('other-pass'),
            'email_verified_at' => now(),
            'organization_id' => $otherOrg->id,
            'role' => 'admin',
        ]);
        $otherOwner->roles()->syncWithoutDetaching([$otherRoles['owner']->id => ['organization_id' => $otherOrg->id]]);

        // Create via HTTP POST (same endpoint used by Add Orders "Save as Quotation" button)
        $this->authSession($this->owner)->post(route('quotations.store'), [
            'customer_name' => 'HTTP Walk-in',
            'pricing_mode' => 'retail',
            'items' => [[
                'product_id' => $this->cable->id,
                'quantity' => '2.50',
                'unit_price' => '100.00',
            ]],
        ])->assertRedirect();

        $quote = Quotation::query()->where('organization_id', $this->org->id)->firstOrFail();
        $this->authSession($this->owner)->get(route('quotations.index'))->assertOk();
        $this->authSession($this->owner)->get(route('quotations.show', $quote))->assertOk();
        $this->authSession($this->owner)->get(route('quotations.edit', $quote))->assertOk();

        // Cross-organization user MUST receive 404
        $this->authSession($otherOwner)->get(route('quotations.show', $quote))->assertNotFound();
        $this->authSession($otherOwner)->get(route('quotations.pdf.download', $quote))->assertNotFound();
        $this->authSession($otherOwner)->post(route('quotations.convert', $quote))->assertNotFound();
    }

    public function test_electroquote_historical_import_dry_run_and_commit_without_orders_or_stock_changes(): void
    {
        $path = sys_get_temp_dir().DIRECTORY_SEPARATOR.'electroquote-import-'.uniqid('', true).'.json';
        $payload = [
            'quotations' => [
                [
                    'quotation_number' => 'EQ-2025-0042',
                    'issue_date' => '2025-11-10',
                    'valid_until' => '2025-11-24',
                    'customer_name' => 'Legacy Builder Ltd',
                    'status' => 'issued',
                    'items' => [
                        ['sku' => 'CAB-25', 'description' => '2.5mm Copper Cable', 'quantity' => 3, 'unit_price' => 95, 'tax_rate' => 16],
                        ['description' => 'Unmatched Legacy Fitting', 'quantity' => 2, 'unit_price' => 120, 'discount' => 20],
                    ],
                ],
            ],
        ];
        file_put_contents($path, (string) json_encode($payload));

        try {
            // 1. Dry run MUST not persist anything
            $dryCode = Artisan::call('gravel:import-electroquote', [
                'source' => $path,
                '--organization' => $this->org->id,
                '--user' => $this->owner->id,
            ]);
            $this->assertSame(0, $dryCode);
            $this->assertSame(0, Quotation::query()->where('organization_id', $this->org->id)->count());

            // 2. Commit imports 1 quotation, 0 orders, 0 payments, unchanged stock
            $commitCode = Artisan::call('gravel:import-electroquote', [
                'source' => $path,
                '--organization' => $this->org->id,
                '--user' => $this->owner->id,
                '--commit' => true,
            ]);
            $this->assertSame(0, $commitCode);
            $this->assertSame(1, Quotation::query()->where('organization_id', $this->org->id)->count());
            $this->assertSame(0, Order::query()->where('organization_id', $this->org->id)->count());
            $this->assertSame('50.00', number_format((float) $this->cable->fresh()->stock, 2, '.', ''));

            $imported = Quotation::query()->where('legacy_reference', 'EQ-2025-0042')->firstOrFail();
            $this->assertCount(2, $imported->items);
            $this->assertSame($this->cable->id, $imported->items[0]->product_id);
            $this->assertFalse($imported->items[0]->is_custom);
            $this->assertNull($imported->items[1]->product_id);
            $this->assertTrue($imported->items[1]->is_custom);

            // 3. Re-running skips duplicate legacy_reference
            Artisan::call('gravel:import-electroquote', [
                'source' => $path,
                '--organization' => $this->org->id,
                '--user' => $this->owner->id,
                '--commit' => true,
            ]);
            $this->assertSame(1, Quotation::query()->where('organization_id', $this->org->id)->count());
        } finally {
            @unlink($path);
        }
    }

    public function test_create_form_defaults_use_organization_timezone(): void
    {
        config(['app.timezone' => 'UTC']);
        $this->travelTo(Carbon::parse('2026-12-21 22:30:00', 'UTC'));

        // 22:30 UTC on 21 December is 01:30 on 22 December in Africa/Nairobi.
        $this->authSession($this->owner)
            ->get(route('quotations.create'))
            ->assertOk()
            ->assertInertia(fn (Assert $page) => $page
                ->component('Quotations/Create')
                ->where('defaultIssueDate', '2026-12-22')
                ->where('defaultValidUntil', '2027-01-05'));
    }

    private function authSession(User $user): self
    {
        return $this->actingAs($user)->withSession([
            'password_hash_web' => Auth::guard('web')->hashPasswordForCookie($user->getAuthPassword()),
        ]);
    }
}
