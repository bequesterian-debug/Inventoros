<?php

declare(strict_types=1);

namespace App\Console\Commands;

use App\Domains\Catalog\Models\Product;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Sales\Enums\QuotationStatus;
use App\Domains\Sales\Models\Quotation;
use App\Domains\Sales\Models\QuotationItem;
use Illuminate\Console\Command;
use Illuminate\Support\Carbon;
use Illuminate\Support\Facades\DB;
use Throwable;

/**
 * Optional, preview-first historical quotation importer for ElectroQuote JSON exports.
 *
 * Guarantees:
 *  - Defaults to dry-run preview unless --commit is explicitly passed.
 *  - NEVER creates GRAVEL orders, deducts stock, or records payments.
 *  - Preserves original quotation numbers as legacy_reference (or safely unique number).
 *  - Uses deterministic exact SKU/name matching only; unmatched items stay custom/historical.
 */
final class ImportElectroQuoteCommand extends Command
{
    protected $signature = 'gravel:import-electroquote
        {source : Path to ElectroQuote JSON export file}
        {--organization= : Target GRAVEL organization ID or slug}
        {--user= : Acting user ID or email}
        {--commit : Actually import inside a database transaction (default is dry-run preview)}';

    protected $description = 'Preview or import historical ElectroQuote quotations without creating orders or deducting stock';

    public function handle(): int
    {
        $source = (string) $this->argument('source');
        if (! is_file($source)) {
            $this->error("Source file not found: {$source}");
            return self::FAILURE;
        }

        $decoded = json_decode((string) file_get_contents($source), true);
        if (! is_array($decoded)) {
            $this->error('Source file is not valid JSON.');
            return self::FAILURE;
        }

        $records = $decoded['quotations'] ?? (array_is_list($decoded) ? $decoded : []);
        if (! is_array($records)) {
            $this->error('Invalid ElectroQuote payload structure: expected array of quotations.');
            return self::FAILURE;
        }

        $org = $this->resolveOrganization($this->option('organization'));
        $user = $this->resolveUser($this->option('user'), $org);
        if ($org === null || $user === null) {
            $this->error('Valid --organization and --user are required.');
            return self::FAILURE;
        }

        $products = Product::query()
            ->where('organization_id', $org->id)
            ->get(['id', 'sku', 'name']);

        $productsBySku = [];
        $productsByName = [];
        foreach ($products as $product) {
            if ($product->sku) {
                $productsBySku[mb_strtolower(trim((string) $product->sku))] = $product;
            }
            $key = mb_strtolower(trim((string) $product->name));
            $productsByName[$key][] = $product;
        }

        $existingRefs = Quotation::withTrashed()
            ->where('organization_id', $org->id)
            ->whereNotNull('legacy_reference')
            ->pluck('legacy_reference')
            ->map(static fn ($v): string => mb_strtolower(trim((string) $v)))
            ->flip()
            ->all();

        $summary = [
            'total' => count($records),
            'to_import' => 0,
            'skipped_duplicate' => 0,
            'invalid' => 0,
            'matched_items' => 0,
            'custom_items' => 0,
        ];
        $prepared = [];
        $errors = [];

        foreach ($records as $idx => $row) {
            if (! is_array($row)) {
                $summary['invalid']++;
                $errors[] = "Record #{$idx}: must be an object.";
                continue;
            }

            $legacyRef = trim((string) ($row['quotation_number'] ?? $row['reference'] ?? ''));
            $items = $row['items'] ?? [];
            if (! is_array($items) || $items === []) {
                $summary['invalid']++;
                $errors[] = "Record #{$idx} ({$legacyRef}): missing line items.";
                continue;
            }

            if ($legacyRef !== '' && isset($existingRefs[mb_strtolower($legacyRef)])) {
                $summary['skipped_duplicate']++;
                continue;
            }

            $preparedItems = [];
            foreach ($items as $itemIdx => $item) {
                $desc = trim((string) ($item['description'] ?? $item['name'] ?? ''));
                $qty = (float) ($item['quantity'] ?? 0);
                $price = (float) ($item['unit_price'] ?? $item['price'] ?? -1);
                if ($desc === '' || $qty <= 0 || $price < 0) {
                    $summary['invalid']++;
                    $errors[] = "Record #{$idx} ({$legacyRef}) item #{$itemIdx}: invalid description, quantity, or price.";
                    continue 2;
                }

                $matched = null;
                $sku = trim((string) ($item['sku'] ?? ''));
                if ($sku !== '' && isset($productsBySku[mb_strtolower($sku)])) {
                    $matched = $productsBySku[mb_strtolower($sku)];
                } else {
                    $nameMatches = $productsByName[mb_strtolower($desc)] ?? [];
                    if (count($nameMatches) === 1) {
                        $matched = $nameMatches[0];
                    }
                }

                if ($matched !== null) {
                    $summary['matched_items']++;
                } else {
                    $summary['custom_items']++;
                }

                $preparedItems[] = [
                    'product_id' => $matched?->id,
                    'is_custom' => $matched === null,
                    'sku' => $sku !== '' ? $sku : $matched?->sku,
                    'description' => $desc,
                    'unit_name' => trim((string) ($item['unit'] ?? 'Unit')) ?: 'Unit',
                    'quantity' => $qty,
                    'unit_price' => $price,
                    'discount_amount' => max(0.0, (float) ($item['discount'] ?? 0)),
                    'tax_rate' => isset($item['tax_rate']) && is_numeric($item['tax_rate']) ? (float) $item['tax_rate'] : null,
                ];
            }

            $prepared[] = [
                'legacy_reference' => $legacyRef !== '' ? $legacyRef : null,
                'issue_date' => isset($row['issue_date']) ? Carbon::parse((string) $row['issue_date'])->toDateString() : now()->toDateString(),
                'valid_until' => isset($row['valid_until']) ? Carbon::parse((string) $row['valid_until'])->toDateString() : null,
                'customer_name' => $row['customer_name'] ?? null,
                'customer_email' => $row['customer_email'] ?? null,
                'customer_phone' => $row['customer_phone'] ?? null,
                'customer_address' => $row['customer_address'] ?? null,
                'notes' => $row['notes'] ?? null,
                'terms' => $row['terms'] ?? null,
                'status' => QuotationStatus::tryFrom((string) ($row['status'] ?? 'issued')) ?? QuotationStatus::ISSUED,
                'items' => $preparedItems,
            ];
            $summary['to_import']++;
        }

        $this->line(json_encode(['summary' => $summary, 'errors' => $errors], JSON_PRETTY_PRINT));

        if (! $this->option('commit')) {
            $this->info('Dry-run preview complete. Re-run with --commit to import.');
            return $errors === [] ? self::SUCCESS : self::FAILURE;
        }

        if ($errors !== []) {
            $this->error('Import aborted because validation errors exist. No records were imported.');
            return self::FAILURE;
        }

        try {
            DB::transaction(function () use ($prepared, $org, $user): void {
                foreach ($prepared as $data) {
                    $number = Quotation::generateQuotationNumber((int) $org->id, Carbon::parse($data['issue_date']));
                    $subtotal = 0.0;
                    $discountSum = 0.0;
                    $taxSum = 0.0;

                    foreach ($data['items'] as $it) {
                        $gross = round($it['quantity'] * $it['unit_price'], 2);
                        $disc = min($gross, round($it['discount_amount'], 2));
                        $taxable = max(0.0, $gross - $disc);
                        $tax = $it['tax_rate'] !== null ? round($taxable * ($it['tax_rate'] / 100.0), 2) : 0.0;
                        $subtotal += $gross;
                        $discountSum += $disc;
                        $taxSum += $tax;
                    }

                    $quotation = Quotation::create([
                        'organization_id' => $org->id,
                        'quotation_number' => $number,
                        'legacy_reference' => $data['legacy_reference'],
                        'status' => $data['status'] === QuotationStatus::CONVERTED ? QuotationStatus::ACCEPTED : $data['status'],
                        'pricing_mode' => 'retail',
                        'currency' => $org->currency ?? 'KES',
                        'customer_name' => $data['customer_name'],
                        'customer_email' => $data['customer_email'],
                        'customer_phone' => $data['customer_phone'],
                        'customer_address' => $data['customer_address'],
                        'issue_date' => $data['issue_date'],
                        'valid_until' => $data['valid_until'],
                        'subtotal' => number_format($subtotal, 2, '.', ''),
                        'discount_amount' => number_format($discountSum, 2, '.', ''),
                        'tax' => number_format($taxSum, 2, '.', ''),
                        'total' => number_format(max(0.0, $subtotal - $discountSum + $taxSum), 2, '.', ''),
                        'notes' => $data['notes'],
                        'terms' => $data['terms'],
                        'created_by' => $user->id,
                    ]);

                    foreach ($data['items'] as $pos => $it) {
                        $gross = round($it['quantity'] * $it['unit_price'], 2);
                        $disc = min($gross, round($it['discount_amount'], 2));
                        $taxable = max(0.0, $gross - $disc);
                        $tax = $it['tax_rate'] !== null ? round($taxable * ($it['tax_rate'] / 100.0), 2) : 0.0;

                        QuotationItem::create([
                            'quotation_id' => $quotation->id,
                            'product_id' => $it['product_id'],
                            'is_custom' => $it['is_custom'],
                            'sku' => $it['sku'],
                            'description' => $it['description'],
                            'unit_name' => $it['unit_name'],
                            'unit_conversion_factor' => '1.000',
                            'quantity' => number_format($it['quantity'], 2, '.', ''),
                            'base_quantity' => number_format($it['quantity'], 3, '.', ''),
                            'unit_price' => number_format($it['unit_price'], 2, '.', ''),
                            'discount_amount' => number_format($disc, 2, '.', ''),
                            'tax_rate' => $it['tax_rate'] !== null ? number_format($it['tax_rate'], 2, '.', '') : null,
                            'tax_amount' => number_format($tax, 2, '.', ''),
                            'subtotal' => number_format($gross, 2, '.', ''),
                            'total' => number_format($taxable + $tax, 2, '.', ''),
                            'position' => $pos,
                        ]);
                    }
                }
            });
        } catch (Throwable $e) {
            $this->error("Import rolled back: {$e->getMessage()}");
            return self::FAILURE;
        }

        $this->info("Imported {$summary['to_import']} historical quotation(s). Zero orders created, zero stock deducted, zero payments recorded.");

        return self::SUCCESS;
    }

    private function resolveOrganization(mixed $value): ?Organization
    {
        if (! $value) {
            return Organization::query()->first();
        }
        return is_numeric($value)
            ? Organization::query()->find((int) $value)
            : Organization::query()->where('slug', (string) $value)->first();
    }

    private function resolveUser(mixed $value, ?Organization $org): ?User
    {
        if (! $value) {
            return $org ? User::query()->where('organization_id', $org->id)->first() : null;
        }
        return is_numeric($value)
            ? User::query()->find((int) $value)
            : User::query()->where('email', (string) $value)->first();
    }
}
