<?php

declare(strict_types=1);

namespace App\Domains\Sales\Services;

use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductUnit;
use App\Domains\Currency\Support\Money;
use App\Domains\Documents\Services\DocumentPdfService;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Organizations\Support\OrganizationCalendar;
use App\Domains\Platform\Exceptions\InvalidStateException;
use App\Domains\Platform\Support\SequenceNumberRetry;
use App\Domains\Sales\Enums\DiscountType;
use App\Domains\Sales\Enums\OrderStatus;
use App\Domains\Sales\Enums\QuotationStatus;
use App\Domains\Sales\Models\Customer;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Models\Quotation;
use App\Domains\Sales\Models\QuotationItem;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Storage;
use Illuminate\Validation\ValidationException;

/**
 * Authoritative business service for GRAVEL Quotations.
 *
 * Guarantees:
 *  - Creating, editing, issuing, rejecting, expiring, cancelling, duplicating,
 *    and rendering PDFs NEVER create an order, deduct stock, or record payment.
 *  - Every line item stores an immutable historical snapshot independent of
 *    subsequent product catalogue changes.
 *  - Issuing freezes the organization's business profile and logo copy so
 *    issued PDFs remain immutable even if organization settings change later.
 *  - Converting to an order runs inside a DB transaction with row locking,
 *    refuses duplicate conversion and unmapped custom items, calls
 *    OrderService::create() with adjustStock: true and NO payments (unpaid),
 *    so stock is deducted exactly once.
 */
final class QuotationService
{
    private const MAX_AMOUNT = '99999999.99';

    public function __construct(
        private readonly OrderService $orders,
        private readonly DocumentPdfService $pdfs,
    ) {}

    /**
     * @param  array<string, mixed>  $data
     */
    public function create(array $data, User $actor): Quotation
    {
        $organizationId = (int) $actor->organization_id;
        abort_unless($organizationId > 0, 403);

        $pricingMode = $this->normalizePricingMode($data['pricing_mode'] ?? null);
        $issueDate = isset($data['issue_date']) && $data['issue_date']
            ? Carbon::parse((string) $data['issue_date'])->toDateString()
            : OrganizationCalendar::today($actor->organization)->toDateString();

        $validUntil = isset($data['valid_until']) && $data['valid_until']
            ? Carbon::parse((string) $data['valid_until'])->toDateString()
            : Carbon::parse($issueDate)->addDays(14)->toDateString();

        $rawItems = array_values((array) ($data['items'] ?? []));
        if ($rawItems === []) {
            throw ValidationException::withMessages(['items' => 'A quotation must contain at least one item.']);
        }

        return SequenceNumberRetry::create(fn () => DB::transaction(function () use ($data, $actor, $organizationId, $pricingMode, $issueDate, $validUntil, $rawItems): Quotation {
            $quotationNumber = isset($data['quotation_number']) && is_string($data['quotation_number']) && trim($data['quotation_number']) !== ''
                ? trim($data['quotation_number'])
                : Quotation::generateQuotationNumber($organizationId, Carbon::parse($issueDate));

            $customerSnapshot = $this->resolveCustomerSnapshot($data, $organizationId);
            $orgCurrency = Organization::currencyFor($organizationId);
            $currency = strtoupper(trim((string) ($data['currency'] ?? $orgCurrency))) ?: $orgCurrency;

            $quotation = Quotation::create([
                'organization_id' => $organizationId,
                'customer_id' => $customerSnapshot['customer_id'],
                'quotation_number' => $quotationNumber,
                'legacy_reference' => $this->nullIfBlank($data['legacy_reference'] ?? null),
                'status' => QuotationStatus::DRAFT,
                'pricing_mode' => $pricingMode,
                'currency' => $currency,
                'customer_name' => $customerSnapshot['customer_name'],
                'customer_email' => $customerSnapshot['customer_email'],
                'customer_phone' => $customerSnapshot['customer_phone'],
                'customer_address' => $customerSnapshot['customer_address'],
                'customer_tax_id' => $customerSnapshot['customer_tax_id'],
                'issue_date' => $issueDate,
                'valid_until' => $validUntil,
                'notes' => $this->nullIfBlank($data['notes'] ?? null),
                'terms' => $this->nullIfBlank($data['terms'] ?? null),
                'revision' => 1,
                'created_by' => $actor->id,
            ]);

            $this->syncItemsAndTotals($quotation, $rawItems, $data, $organizationId, $pricingMode);

            return $quotation->fresh(['items', 'customer', 'convertedOrder']);
        }));
    }

    /**
     * @param  array<string, mixed>  $data
     */
    public function updateDraft(Quotation $quotation, array $data, User $actor): Quotation
    {
        $this->assertOrganization($quotation, $actor);

        return DB::transaction(function () use ($quotation, $data): Quotation {
            $locked = Quotation::query()->whereKey($quotation->id)->lockForUpdate()->firstOrFail();
            if (! $locked->status->isEditable()) {
                throw new InvalidStateException('Only draft quotations can be edited. Duplicate the quotation or reissue a draft.');
            }

            $organizationId = (int) $locked->organization_id;
            $pricingMode = array_key_exists('pricing_mode', $data)
                ? $this->normalizePricingMode($data['pricing_mode'])
                : $locked->pricing_mode;

            $customerSnapshot = $this->resolveCustomerSnapshot($data, $organizationId, $locked);

            $locked->forceFill([
                'customer_id' => $customerSnapshot['customer_id'],
                'pricing_mode' => $pricingMode,
                'customer_name' => $customerSnapshot['customer_name'],
                'customer_email' => $customerSnapshot['customer_email'],
                'customer_phone' => $customerSnapshot['customer_phone'],
                'customer_address' => $customerSnapshot['customer_address'],
                'customer_tax_id' => $customerSnapshot['customer_tax_id'],
                'issue_date' => $data['issue_date'] ?? $locked->issue_date->toDateString(),
                'valid_until' => array_key_exists('valid_until', $data) ? $data['valid_until'] : $locked->valid_until?->toDateString(),
                'notes' => array_key_exists('notes', $data) ? $this->nullIfBlank($data['notes']) : $locked->notes,
                'terms' => array_key_exists('terms', $data) ? $this->nullIfBlank($data['terms']) : $locked->terms,
            ])->save();

            $rawItems = isset($data['items']) ? array_values((array) $data['items']) : [];
            if ($rawItems === []) {
                throw ValidationException::withMessages(['items' => 'A quotation must contain at least one item.']);
            }

            $locked->items()->delete();
            $this->syncItemsAndTotals($locked, $rawItems, $data, $organizationId, $pricingMode);

            return $locked->fresh(['items', 'customer', 'convertedOrder']);
        });
    }

    /**
     * Issue or reissue a quotation: freezes the organization's business profile
     * and logo copy, renders the immutable PDF, and archives it on local disk.
     */
    public function issue(Quotation $quotation, User $actor, bool $reissue = false): Quotation
    {
        $this->assertOrganization($quotation, $actor);

        return DB::transaction(function () use ($quotation, $reissue): Quotation {
            $locked = Quotation::query()
                ->whereKey($quotation->id)
                ->with(['items', 'organization'])
                ->lockForUpdate()
                ->firstOrFail();

            if (! $locked->status->isIssuable()) {
                throw new InvalidStateException("Quotations in status '{$locked->status->label()}' cannot be issued.");
            }
            if ($locked->status === QuotationStatus::ISSUED && ! $reissue) {
                return $locked;
            }
            if ($locked->items->isEmpty()) {
                throw ValidationException::withMessages(['items' => 'Cannot issue a quotation with no line items.']);
            }

            // Capture snapshot on first issue, or explicitly refresh when reissuing.
            if ($locked->business_profile_snapshot === null || $reissue) {
                $snapshot = $this->captureBusinessProfileSnapshot($locked->organization);
                $locked->business_profile_snapshot = $snapshot;
            }

            if ($reissue && $locked->status === QuotationStatus::ISSUED) {
                $locked->revision = ((int) $locked->revision) + 1;
            }

            $locked->status = QuotationStatus::ISSUED;
            $locked->issued_at = now();
            $locked->save();

            $pdf = $this->pdfs->quotationPdf($locked->fresh(['items', 'organization']));
            $archivedPath = $this->pdfs->archiveQuotation($locked, $pdf);
            $locked->forceFill(['latest_pdf_path' => $archivedPath])->save();

            return $locked->fresh(['items', 'customer', 'convertedOrder']);
        });
    }

    public function markAccepted(Quotation $quotation, User $actor): Quotation
    {
        $this->assertOrganization($quotation, $actor);

        return DB::transaction(function () use ($quotation): Quotation {
            $locked = Quotation::query()->whereKey($quotation->id)->lockForUpdate()->firstOrFail();
            if (! in_array($locked->status, [QuotationStatus::DRAFT, QuotationStatus::ISSUED], true)) {
                throw new InvalidStateException("Cannot accept a quotation in status '{$locked->status->label()}'.");
            }
            $locked->forceFill([
                'status' => QuotationStatus::ACCEPTED,
                'accepted_at' => now(),
            ])->save();

            return $locked->fresh(['items', 'customer', 'convertedOrder']);
        });
    }

    public function reject(Quotation $quotation, User $actor, ?string $reason = null): Quotation
    {
        $this->assertOrganization($quotation, $actor);

        return DB::transaction(function () use ($quotation, $reason): Quotation {
            $locked = Quotation::query()->whereKey($quotation->id)->lockForUpdate()->firstOrFail();
            if ($locked->status === QuotationStatus::CONVERTED) {
                throw new InvalidStateException('A converted quotation cannot be rejected. Cancel the linked order instead.');
            }
            if ($locked->status->isTerminal()) {
                throw new InvalidStateException("Quotation is already in terminal status '{$locked->status->label()}'.");
            }
            $locked->forceFill([
                'status' => QuotationStatus::REJECTED,
                'rejected_at' => now(),
                'status_reason' => $this->nullIfBlank($reason),
            ])->save();

            return $locked->fresh(['items', 'customer', 'convertedOrder']);
        });
    }

    public function cancel(Quotation $quotation, User $actor, ?string $reason = null): Quotation
    {
        $this->assertOrganization($quotation, $actor);

        return DB::transaction(function () use ($quotation, $reason): Quotation {
            $locked = Quotation::query()->whereKey($quotation->id)->lockForUpdate()->firstOrFail();
            if ($locked->status === QuotationStatus::CONVERTED) {
                throw new InvalidStateException('A converted quotation cannot be cancelled. Cancel the linked order instead.');
            }
            if ($locked->status->isTerminal()) {
                throw new InvalidStateException("Quotation is already in terminal status '{$locked->status->label()}'.");
            }
            $locked->forceFill([
                'status' => QuotationStatus::CANCELLED,
                'cancelled_at' => now(),
                'status_reason' => $this->nullIfBlank($reason),
            ])->save();

            return $locked->fresh(['items', 'customer', 'convertedOrder']);
        });
    }

    public function markExpired(Quotation $quotation, User $actor): Quotation
    {
        $this->assertOrganization($quotation, $actor);

        return DB::transaction(function () use ($quotation): Quotation {
            $locked = Quotation::query()->whereKey($quotation->id)->lockForUpdate()->firstOrFail();
            if ($locked->status === QuotationStatus::CONVERTED || $locked->status->isTerminal()) {
                return $locked;
            }
            $locked->forceFill([
                'status' => QuotationStatus::EXPIRED,
                'expired_at' => now(),
            ])->save();

            return $locked->fresh(['items', 'customer', 'convertedOrder']);
        });
    }

    public function duplicate(Quotation $quotation, User $actor): Quotation
    {
        $this->assertOrganization($quotation, $actor);
        $quotation->loadMissing('items');

        $items = $quotation->items->map(static fn (QuotationItem $item): array => [
            'product_id' => $item->product_id,
            'product_unit_id' => $item->product_unit_id,
            'is_custom' => (bool) $item->is_custom,
            'sku' => $item->sku,
            'description' => $item->description,
            'unit_name' => $item->unit_name,
            'unit_abbreviation' => $item->unit_abbreviation,
            'unit_conversion_factor' => $item->unit_conversion_factor,
            'quantity' => $item->quantity,
            'unit_price' => $item->unit_price,
            'price_overridden' => (bool) $item->price_overridden,
            'pricing_mode' => $item->pricing_mode,
            'discount_type' => $item->discount_type?->value,
            'discount_value' => $item->discount_value,
            'tax_rate' => $item->tax_rate,
        ])->all();

        return $this->create([
            'customer_id' => $quotation->customer_id,
            'customer_name' => $quotation->customer_name,
            'customer_email' => $quotation->customer_email,
            'customer_phone' => $quotation->customer_phone,
            'customer_address' => $quotation->customer_address,
            'customer_tax_id' => $quotation->customer_tax_id,
            'pricing_mode' => $quotation->pricing_mode,
            'currency' => $quotation->currency,
            'discount_type' => $quotation->discount_type?->value,
            'discount_value' => $quotation->discount_value,
            'notes' => $quotation->notes,
            'terms' => $quotation->terms,
            'items' => $items,
        ], $actor);
    }

    /**
     * Atomically convert an eligible quotation into an UNPAID GRAVEL Order.
     *
     * Stock is deducted exactly once by OrderService::create(adjustStock: true).
     * NO payment is ever recorded during conversion.
     */
    public function convertToOrder(Quotation $quotation, User $actor): Order
    {
        $this->assertOrganization($quotation, $actor);

        return DB::transaction(function () use ($quotation, $actor): Order {
            $locked = Quotation::query()
                ->whereKey($quotation->id)
                ->with(['items'])
                ->lockForUpdate()
                ->firstOrFail();

            if ($locked->converted_order_id !== null || $locked->status === QuotationStatus::CONVERTED) {
                throw new InvalidStateException('This quotation has already been converted to an order.');
            }
            if (! $locked->status->isConvertible()) {
                throw new InvalidStateException("Quotations in status '{$locked->status->label()}' cannot be converted to an order.");
            }
            if ($locked->isExpiredByDate(OrganizationCalendar::today($actor->organization))) {
                throw new InvalidStateException('This quotation has expired and cannot be converted. Duplicate it to create a new draft.');
            }
            if ($locked->items->isEmpty()) {
                throw ValidationException::withMessages(['items' => 'Cannot convert a quotation with no items.']);
            }

            // Validate every line maps to a valid catalogue product & unit
            $organizationId = (int) $locked->organization_id;
            $productIds = $locked->items->pluck('product_id')->filter()->unique()->values()->all();
            $products = Product::query()
                ->where('organization_id', $organizationId)
                ->whereIn('id', $productIds)
                ->get()
                ->keyBy('id');

            $orderItems = [];
            foreach ($locked->items as $index => $item) {
                if ($item->product_id === null || $item->is_custom) {
                    throw ValidationException::withMessages([
                        "items.{$index}" => "Custom line item '{$item->description}' is not linked to a GRAVEL catalogue product. Map it to an existing product before converting to an order.",
                    ]);
                }

                $product = $products->get($item->product_id);
                if ($product === null) {
                    throw ValidationException::withMessages([
                        "items.{$index}" => "Product for '{$item->description}' is no longer available in this organization's catalogue.",
                    ]);
                }

                if ($item->product_unit_id !== null) {
                    $unitExists = ProductUnit::query()
                        ->where('organization_id', $organizationId)
                        ->where('product_id', $product->id)
                        ->where('id', $item->product_unit_id)
                        ->where('is_active', true)
                        ->exists();
                    if (! $unitExists) {
                        throw ValidationException::withMessages([
                            "items.{$index}" => "Selling unit '{$item->unit_name}' for '{$item->description}' is no longer active.",
                        ]);
                    }
                }

                $orderItems[] = [
                    'product_id' => $product->id,
                    'product_unit_id' => $item->product_unit_id,
                    'quantity' => (float) $item->quantity,
                    'unit_price' => (string) $item->unit_price,
                    'pricing_mode' => $item->pricing_mode,
                    'discount_type' => $item->discount_type?->value,
                    'discount_value' => $item->discount_value !== null ? (string) $item->discount_value : null,
                    'tax_rate' => $item->tax_rate !== null ? (string) $item->tax_rate : null,
                ];
            }

            // NEVER pass 'payments' here: conversion creates an unpaid Order.
            $orderPayload = [
                'customer_id' => $locked->customer_id,
                'customer_name' => $locked->customer_name,
                'customer_email' => $locked->customer_email,
                'customer_address' => $locked->customer_address,
                'status' => OrderStatus::PENDING->value,
                'order_date' => OrganizationCalendar::today($actor->organization)->toDateString(),
                'pricing_mode' => $locked->pricing_mode,
                'currency' => $locked->currency,
                'discount_type' => $locked->discount_type?->value,
                'discount_value' => $locked->discount_value !== null ? (string) $locked->discount_value : null,
                'notes' => trim("Converted from quotation {$locked->quotation_number}.\n".($locked->notes ?? '')),
                'items' => $orderItems,
                'metadata' => [
                    'quotation_id' => $locked->id,
                    'quotation_number' => $locked->quotation_number,
                ],
            ];

            $order = $this->orders->create($orderPayload, $actor, source: 'quotation', adjustStock: true, announce: true);

            $locked->forceFill([
                'status' => QuotationStatus::CONVERTED,
                'converted_order_id' => $order->id,
                'converted_at' => now(),
                'converted_by' => $actor->id,
            ])->save();

            return $order;
        });
    }

    /**
     * Capture the organization's business profile AND a frozen copy of its logo.
     *
     * @return array<string, mixed>
     */
    public function captureBusinessProfileSnapshot(?Organization $organization): array
    {
        if ($organization === null) {
            return [];
        }

        $logoSnapshotPath = null;
        if ($organization->logo_path) {
            $sourceDisk = Storage::disk($organization->logo_disk ?? 'local');
            if ($sourceDisk->exists($organization->logo_path)) {
                $contents = $sourceDisk->get($organization->logo_path);
                if (is_string($contents) && $contents !== '') {
                    $ext = strtolower(pathinfo($organization->logo_path, PATHINFO_EXTENSION)) ?: 'png';
                    $digest = substr(hash('sha256', $contents), 0, 20);
                    $targetPath = "quotations/{$organization->id}/logos/{$digest}.{$ext}";
                    $localDisk = Storage::disk('local');
                    if (! $localDisk->exists($targetPath)) {
                        $localDisk->put($targetPath, $contents);
                    }
                    $logoSnapshotPath = $targetPath;
                }
            }
        }

        return [
            'name' => $organization->name,
            'email' => $organization->email,
            'phone' => $organization->phone,
            'address' => $organization->address,
            'city' => $organization->city,
            'state' => $organization->state,
            'zip' => $organization->zip,
            'country' => $organization->country,
            'tax_id' => $organization->tax_id,
            'currency' => $organization->currency ?? 'KES',
            'timezone' => $organization->timezone ?? 'Africa/Nairobi',
            'logo_snapshot_path' => $logoSnapshotPath,
            'captured_at' => now()->toIso8601String(),
        ];
    }

    /**
     * @param  array<int, array<string, mixed>>  $rawItems
     * @param  array<string, mixed>  $data
     */
    private function syncItemsAndTotals(
        Quotation $quotation,
        array $rawItems,
        array $data,
        int $organizationId,
        string $pricingMode,
    ): void {
        $productIds = array_values(array_unique(array_filter(array_map(
            static fn (array $row) => ! empty($row['product_id']) ? (int) $row['product_id'] : null,
            $rawItems,
        ))));

        $products = $productIds === []
            ? collect()
            : Product::query()
                ->where('organization_id', $organizationId)
                ->whereIn('id', $productIds)
                ->with(['units' => fn ($q) => $q->where('is_active', true)])
                ->get()
                ->keyBy('id');

        $subtotalSum = '0.00';
        $lineDiscountSum = '0.00';
        $lineTaxSum = '0.00';

        foreach ($rawItems as $index => $row) {
            $isCustom = ! empty($row['is_custom']) || empty($row['product_id']);
            $qty = (float) ($row['quantity'] ?? 0);
            if ($qty <= 0) {
                throw ValidationException::withMessages(["items.{$index}.quantity" => 'Quantity must be greater than zero.']);
            }
            if (abs($qty - round($qty, 2)) > 0.0000001) {
                throw ValidationException::withMessages(["items.{$index}.quantity" => 'Quantities can have no more than two decimal places.']);
            }

            $product = null;
            $unit = null;
            $conversionFactor = 1.0;
            $itemPricingMode = $this->normalizePricingMode($row['pricing_mode'] ?? $pricingMode);
            $priceOverridden = false;

            if (! $isCustom) {
                $product = $products->get((int) $row['product_id']);
                if ($product === null) {
                    throw ValidationException::withMessages(["items.{$index}.product_id" => 'Selected product was not found in this organization.']);
                }

                if (! empty($row['product_unit_id'])) {
                    $unit = $product->units->firstWhere('id', (int) $row['product_unit_id']);
                    if ($unit === null) {
                        throw ValidationException::withMessages(["items.{$index}.product_unit_id" => 'Selected unit does not belong to this product.']);
                    }
                    $conversionFactor = (float) $unit->conversion_factor;
                }

                $baseQuantity = round($qty * $conversionFactor, 3);
                $hasFraction = abs($qty - round($qty)) > 0.0000001 || abs($baseQuantity - round($baseQuantity)) > 0.0000001;
                if ($hasFraction && ! $product->allow_fractional_sales) {
                    throw ValidationException::withMessages([
                        "items.{$index}.quantity" => "Fractional quantities are not enabled for {$product->name}.",
                    ]);
                }

                $defaultUnitPrice = $this->resolveDefaultUnitPrice($product, $unit, $itemPricingMode);
                $submittedPrice = isset($row['unit_price']) && $row['unit_price'] !== '' && $row['unit_price'] !== null
                    ? number_format((float) $row['unit_price'], 2, '.', '')
                    : $defaultUnitPrice;

                $priceOverridden = $submittedPrice !== $defaultUnitPrice;
                $unitPrice = $submittedPrice;
                $sku = $product->sku;
                $description = $this->nullIfBlank($row['description'] ?? null) ?? $product->name;
                $unitName = $unit?->name ?? ($this->nullIfBlank($row['unit_name'] ?? null) ?? 'Unit');
                $unitAbbr = $unit?->abbreviation ?? $this->nullIfBlank($row['unit_abbreviation'] ?? null);
            } else {
                $description = trim((string) ($row['description'] ?? ''));
                if ($description === '') {
                    throw ValidationException::withMessages(["items.{$index}.description" => 'Custom line items require a description.']);
                }
                if (! isset($row['unit_price']) || ! is_numeric($row['unit_price']) || (float) $row['unit_price'] < 0) {
                    throw ValidationException::withMessages(["items.{$index}.unit_price" => 'Custom line items require a valid unit price.']);
                }
                $unitPrice = number_format((float) $row['unit_price'], 2, '.', '');
                $sku = $this->nullIfBlank($row['sku'] ?? null);
                $unitName = $this->nullIfBlank($row['unit_name'] ?? null) ?? 'Unit';
                $unitAbbr = $this->nullIfBlank($row['unit_abbreviation'] ?? null);
                $baseQuantity = round($qty, 3);
            }

            $gross = round($qty * (float) $unitPrice, 2);
            [$dType, $dValue, $dAmount] = $this->computeDiscount(
                $row['discount_type'] ?? null,
                $row['discount_value'] ?? null,
                $gross,
            );
            $taxable = max(0.0, round($gross - $dAmount, 2));
            $taxRate = isset($row['tax_rate']) && $row['tax_rate'] !== '' && $row['tax_rate'] !== null
                ? min(100.0, max(0.0, round((float) $row['tax_rate'], 2)))
                : null;
            $taxAmount = $taxRate !== null ? round($taxable * ($taxRate / 100.0), 2) : 0.0;
            $lineTotal = round($taxable + $taxAmount, 2);

            $this->assertWithinMoneyRange($gross, "items.{$index}.unit_price");
            $this->assertWithinMoneyRange($lineTotal, "items.{$index}.total");

            QuotationItem::create([
                'quotation_id' => $quotation->id,
                'product_id' => $product?->id,
                'product_unit_id' => $unit?->id,
                'is_custom' => $isCustom,
                'sku' => $sku,
                'description' => $description,
                'unit_name' => $unitName,
                'unit_abbreviation' => $unitAbbr,
                'unit_conversion_factor' => number_format($conversionFactor, 3, '.', ''),
                'quantity' => number_format($qty, 2, '.', ''),
                'base_quantity' => number_format($baseQuantity, 3, '.', ''),
                'unit_price' => $unitPrice,
                'price_overridden' => $priceOverridden,
                'pricing_mode' => $itemPricingMode,
                'discount_type' => $dType,
                'discount_value' => $dValue,
                'discount_amount' => number_format($dAmount, 2, '.', ''),
                'tax_rate' => $taxRate !== null ? number_format($taxRate, 2, '.', '') : null,
                'tax_amount' => number_format($taxAmount, 2, '.', ''),
                'subtotal' => number_format($gross, 2, '.', ''),
                'total' => number_format($lineTotal, 2, '.', ''),
                'position' => $index,
            ]);

            $subtotalSum = Money::add($subtotalSum, number_format($gross, 2, '.', ''));
            $lineDiscountSum = Money::add($lineDiscountSum, number_format($dAmount, 2, '.', ''));
            $lineTaxSum = Money::add($lineTaxSum, number_format($taxAmount, 2, '.', ''));
        }

        $afterLineDiscounts = max(0.0, round((float) $subtotalSum - (float) $lineDiscountSum, 2));
        [$orderDiscountType, $orderDiscountValue, $orderDiscountAmount] = $this->computeDiscount(
            $data['discount_type'] ?? null,
            $data['discount_value'] ?? null,
            $afterLineDiscounts,
        );

        $totalDiscount = round((float) $lineDiscountSum + $orderDiscountAmount, 2);
        $grandTotal = max(0.0, round((float) $subtotalSum - $totalDiscount + (float) $lineTaxSum, 2));
        $this->assertWithinMoneyRange($grandTotal, 'total');

        $quotation->forceFill([
            'subtotal' => $subtotalSum,
            'discount_type' => $orderDiscountType,
            'discount_value' => $orderDiscountValue,
            'discount_amount' => number_format($totalDiscount, 2, '.', ''),
            'tax' => $lineTaxSum,
            'total' => number_format($grandTotal, 2, '.', ''),
        ])->save();
    }

    /**
     * @param  array<string, mixed>  $data
     * @return array<string, mixed>
     */
    private function resolveCustomerSnapshot(array $data, int $organizationId, ?Quotation $existing = null): array
    {
        $customerId = array_key_exists('customer_id', $data)
            ? ($data['customer_id'] ? (int) $data['customer_id'] : null)
            : $existing?->customer_id;

        $customer = $customerId !== null
            ? Customer::query()->where('organization_id', $organizationId)->find($customerId)
            : null;

        if ($customerId !== null && $customer === null) {
            throw ValidationException::withMessages(['customer_id' => 'Selected customer does not belong to this organization.']);
        }

        return [
            'customer_id' => $customer?->id,
            'customer_name' => $this->nullIfBlank($data['customer_name'] ?? null) ?? $customer?->name ?? $existing?->customer_name,
            'customer_email' => $this->nullIfBlank($data['customer_email'] ?? null) ?? $customer?->email ?? $existing?->customer_email,
            'customer_phone' => $this->nullIfBlank($data['customer_phone'] ?? null) ?? $customer?->phone ?? $existing?->customer_phone,
            'customer_address' => $this->nullIfBlank($data['customer_address'] ?? null) ?? $customer?->billing_address ?? $existing?->customer_address,
            'customer_tax_id' => $this->nullIfBlank($data['customer_tax_id'] ?? null) ?? $customer?->tax_id ?? $existing?->customer_tax_id,
        ];
    }

    private function resolveDefaultUnitPrice(Product $product, ?ProductUnit $unit, string $pricingMode): string
    {
        if ($pricingMode === 'wholesale') {
            if ($unit !== null && $unit->wholesale_price !== null) {
                return number_format((float) $unit->wholesale_price, 2, '.', '');
            }
            if ($unit !== null && $unit->price !== null) {
                return number_format((float) $unit->price, 2, '.', '');
            }
            if ($product->wholesale_price !== null) {
                return number_format((float) $product->wholesale_price, 2, '.', '');
            }
        }

        if ($unit !== null && $unit->price !== null) {
            return number_format((float) $unit->price, 2, '.', '');
        }

        return number_format((float) $product->price, 2, '.', '');
    }

    /**
     * @return array{0: string|null, 1: string|null, 2: float}
     */
    private function computeDiscount(mixed $type, mixed $value, float $base): array
    {
        if ($value === null || $value === '' || ! is_numeric($value) || (float) $value <= 0) {
            return [null, null, 0.0];
        }
        $normalizedType = $type instanceof DiscountType ? $type : DiscountType::tryFrom((string) $type);
        if ($normalizedType === null) {
            $normalizedType = DiscountType::FIXED;
        }
        $num = (float) $value;
        $amount = $normalizedType === DiscountType::PERCENT
            ? round($base * (min(100.0, $num) / 100.0), 2)
            : round(min($base, $num), 2);

        return [$normalizedType->value, number_format($num, 2, '.', ''), $amount];
    }

    private function assertWithinMoneyRange(float $amount, string $field): void
    {
        if ($amount > (float) self::MAX_AMOUNT) {
            throw ValidationException::withMessages([$field => 'Amount exceeds maximum supported value (99,999,999.99).']);
        }
    }

    private function normalizePricingMode(mixed $mode): string
    {
        return strtolower(trim((string) $mode)) === 'wholesale' ? 'wholesale' : 'retail';
    }

    private function nullIfBlank(mixed $value): ?string
    {
        if (! is_string($value)) {
            return null;
        }
        $trimmed = trim($value);

        return $trimmed === '' ? null : $trimmed;
    }

    private function assertOrganization(Quotation $quotation, User $actor): void
    {
        abort_unless((int) $quotation->organization_id === (int) $actor->organization_id, 404);
    }
}
