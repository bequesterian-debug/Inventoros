<?php

declare(strict_types=1);

namespace App\Domains\Catalog\Imports;

use App\Domains\Approvals\Services\ApprovalService;
use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductCategory;
use App\Domains\Organizations\Enums\Permission;
use App\Domains\Organizations\Models\User;
use App\Domains\Stock\Models\StockAdjustment;
use App\Domains\Stock\Services\WarehouseAccessService;
use App\Support\SpreadsheetSafety;
use Illuminate\Auth\Access\AuthorizationException;
use Illuminate\Support\Facades\DB;
use Illuminate\Validation\ValidationException;
use PhpOffice\PhpSpreadsheet\IOFactory;
use PhpOffice\PhpSpreadsheet\RichText\RichText;

/** ElectroManager's four-column workbook format, isolated from the generic importer. */
final class ElectroManagerWorkbook
{
    public const HEADERS = [
        'Item Description',
        'Buying Price (KES)',
        'Selling Price (KES)',
        'Quantity',
    ];

    /**
     * Parse every worksheet without writing to the database.
     *
     * @return array{rows: array<int, array<string, mixed>>, errors: array<int, array<string, mixed>>, worksheets: array<int, array<string, mixed>>, valid: bool}
     */
    public function preview(string $path): array
    {
        $spreadsheet = IOFactory::load($path);
        $rows = [];
        $errors = [];
        $worksheets = [];

        foreach ($spreadsheet->getWorksheetIterator() as $sheet) {
            $headerMap = null;
            $headerRows = 0;
            $category = null;
            $blankRows = 0;
            $categoryRows = 0;
            $productRows = 0;
            $highestRow = $sheet->getHighestDataRow();
            $highestColumn = \PhpOffice\PhpSpreadsheet\Cell\Coordinate::columnIndexFromString($sheet->getHighestDataColumn());

            for ($rowNumber = 1; $rowNumber <= $highestRow; $rowNumber++) {
                $cells = [];
                for ($column = 1; $column <= $highestColumn; $column++) {
                    $value = $sheet->getCell([$column, $rowNumber])->getValue();
                    if ($value instanceof RichText) {
                        $value = $value->getPlainText();
                    }
                    $cells[$column] = is_string($value) ? trim($value) : $value;
                }

                $nonEmpty = array_filter($cells, static fn (mixed $value): bool => ! self::blank($value));
                if ($nonEmpty === []) {
                    $blankRows++;
                    continue;
                }

                $candidate = [];
                foreach (self::HEADERS as $header) {
                    $column = array_search($header, $cells, true);
                    if ($column === false) {
                        $candidate = [];
                        break;
                    }
                    $candidate[$header] = $column;
                }
                if (count($candidate) === count(self::HEADERS)) {
                    $headerMap = $candidate;
                    $headerRows++;
                    continue;
                }

                // Section labels in the reference are standalone text rows;
                // keep them as product categories and never treat them as products.
                if (count($nonEmpty) === 1 && is_string(reset($nonEmpty))) {
                    $category = trim((string) reset($nonEmpty));
                    $categoryRows++;
                    continue;
                }

                if ($headerMap === null) {
                    continue; // titles and notes above the first section header
                }

                $description = $cells[$headerMap[self::HEADERS[0]]] ?? null;
                $buying = $cells[$headerMap[self::HEADERS[1]]] ?? null;
                $selling = $cells[$headerMap[self::HEADERS[2]]] ?? null;
                $quantity = $cells[$headerMap[self::HEADERS[3]]] ?? null;

                if (self::blank($description) && self::blank($buying) && self::blank($selling) && self::blank($quantity)) {
                    $blankRows++;
                    continue;
                }

                $rowErrors = [];
                if (! is_string($description) || trim($description) === '') {
                    $rowErrors[] = 'Item Description is required for a product row.';
                } elseif (self::blank($buying) && self::blank($selling) && self::blank($quantity)) {
                    // A category label can occupy the description column only.
                    $category = trim($description);
                    $categoryRows++;
                    continue;
                }

                $buyingPrice = self::decimal($buying, 'Buying Price (KES)', $rowErrors);
                $sellingPrice = self::decimal($selling, 'Selling Price (KES)', $rowErrors);
                $stock = self::decimal($quantity, 'Quantity', $rowErrors);

                if ($rowErrors !== []) {
                    $errors[] = [
                        'worksheet' => $sheet->getTitle(),
                        'row' => $rowNumber,
                        'errors' => $rowErrors,
                    ];
                    continue;
                }

                $name = SpreadsheetSafety::sanitiseImport(trim($description));
                $rows[] = [
                    'worksheet' => $sheet->getTitle(),
                    'row' => $rowNumber,
                    'category' => $category,
                    'name' => $name,
                    'sku' => $this->generatedSku($sheet->getTitle(), $rowNumber, $name),
                    'purchase_price' => $buyingPrice,
                    'price' => $sellingPrice,
                    'quantity' => $stock,
                ];
                $productRows++;
            }

            if ($headerRows === 0) {
                $errors[] = [
                    'worksheet' => $sheet->getTitle(),
                    'row' => null,
                    'errors' => ['Required four-column ElectroManager header was not found.'],
                ];
            }

            $worksheets[] = [
                'name' => $sheet->getTitle(),
                'header_sections' => $headerRows,
                'category_rows' => $categoryRows,
                'blank_rows' => $blankRows,
                'product_rows' => $productRows,
            ];
        }

        $spreadsheet->disconnectWorksheets();

        return [
            'rows' => $rows,
            'errors' => $errors,
            'worksheets' => $worksheets,
            'valid' => $errors === [] && $rows !== [],
        ];
    }

    /**
     * Persist a previously previewed, fully valid workbook atomically.
     *
     * @param array{rows: array<int, array<string, mixed>>, errors: array<int, array<string, mixed>>, valid: bool} $preview
     * @return array{created: int, updated: int}
     */
    public function import(array $preview, User $actor): array
    {
        if (! ($preview['valid'] ?? false) || ($preview['errors'] ?? []) !== []) {
            throw ValidationException::withMessages(['file' => 'Resolve every invalid row in the preview before importing.']);
        }

        $created = 0;
        $updated = 0;
        $nameOccurrences = [];
        foreach ($preview['rows'] as $row) {
            $nameKey = mb_strtolower(trim((string) $row['name']));
            $nameOccurrences[$nameKey] = ($nameOccurrences[$nameKey] ?? 0) + 1;
        }

        DB::transaction(function () use ($preview, $actor, $nameOccurrences, &$created, &$updated): void {
            $organizationId = (int) $actor->organization_id;
            abort_unless($organizationId > 0, 403);

            // Preload existing products and categories once under row locks so
            // large workbooks (1,000+ rows) avoid O(N^2) per-row NOT IN / LOWER
            // full-table scans on both SQLite and PostgreSQL.
            $existingProducts = Product::withTrashed()
                ->where('organization_id', $organizationId)
                ->orderBy('id')
                ->lockForUpdate()
                ->get();

            $productsBySku = [];
            $productsByName = [];
            foreach ($existingProducts as $existingProduct) {
                if ($existingProduct->sku !== null && $existingProduct->sku !== '') {
                    $productsBySku[(string) $existingProduct->sku] = $existingProduct;
                }
                $key = mb_strtolower(trim((string) $existingProduct->name));
                $productsByName[$key][] = $existingProduct;
            }

            $categoriesByName = [];
            foreach (ProductCategory::query()->where('organization_id', $organizationId)->get() as $existingCategory) {
                $categoriesByName[mb_strtolower(trim((string) $existingCategory->name))] = $existingCategory;
            }

            $warehouseAccess = app(WarehouseAccessService::class);
            $approvalService = app(ApprovalService::class);
            $matchedProductIds = [];
            $nameQueues = [];

            foreach ($preview['rows'] as $row) {
                $nameKey = mb_strtolower(trim((string) $row['name']));
                $product = $productsBySku[(string) $row['sku']] ?? null;

                // The four-column export intentionally omits SKU and category.
                // Match unique names directly; for repeated descriptions (e.g.
                // same item name in different sections), pair deterministically
                // 1-to-1 when counts agree so export -> re-import never duplicates.
                if ($product === null) {
                    if ($nameOccurrences[$nameKey] === 1) {
                        $unmatched = [];
                        foreach ($productsByName[$nameKey] ?? [] as $candidate) {
                            if (! isset($matchedProductIds[(int) $candidate->id])) {
                                $unmatched[] = $candidate;
                                if (count($unmatched) > 1) {
                                    throw ValidationException::withMessages([
                                        'file' => "{$row['worksheet']} row {$row['row']}: item description matches multiple existing products; resolve the duplicate names before importing.",
                                    ]);
                                }
                            }
                        }
                        $product = $unmatched[0] ?? null;
                    } else {
                        if (! array_key_exists($nameKey, $nameQueues)) {
                            $existing = $productsByName[$nameKey] ?? [];
                            if ($existing !== [] && count($existing) !== $nameOccurrences[$nameKey]) {
                                throw ValidationException::withMessages([
                                    'file' => "{$row['worksheet']} row {$row['row']}: '{$row['name']}' appears {$nameOccurrences[$nameKey]} time(s) in this workbook but ".count($existing)." time(s) in inventory; resolve the mismatch before importing.",
                                ]);
                            }
                            $nameQueues[$nameKey] = $existing;
                        }

                        if ($nameQueues[$nameKey] !== []) {
                            $product = array_shift($nameQueues[$nameKey]);
                        }
                    }
                }

                if ($product !== null) {
                    $matchedProductIds[(int) $product->id] = true;
                }

                if ($product !== null) {
                    $this->requirePermission($actor, Permission::EDIT_PRODUCTS, 'Updating products requires edit_products.');
                    if ($product->trashed()) {
                        $product->restore();
                    }
                } else {
                    $this->requirePermission($actor, Permission::CREATE_PRODUCTS, 'Creating products requires create_products.');
                }

                $categoryId = $product?->category_id;
                if (filled($row['category'])) {
                    $catKey = mb_strtolower(trim((string) $row['category']));
                    $category = $categoriesByName[$catKey] ?? null;
                    if ($category === null) {
                        $category = ProductCategory::create([
                            'organization_id' => $organizationId,
                            'name' => $row['category'],
                            'is_active' => true,
                        ]);
                        $categoriesByName[$catKey] = $category;
                    }
                    $categoryId = $category->id;
                }

                $currentStock = $product === null ? 0.0 : (float) $product->stock;
                $delta = round((float) $row['quantity'] - $currentStock, 2);
                if (abs($delta) >= 0.005) {
                    $this->requirePermission($actor, Permission::MANAGE_STOCK, 'Changing stock requires manage_stock.');
                    if ($product !== null) {
                        $warehouseAccess->authorizeLocation($actor, $product->location_id === null ? null : (int) $product->location_id);
                    } elseif ($delta > 0) {
                        // ElectroManager has no location field, so opening
                        // stock is unassigned; warehouse-restricted users
                        // cannot place stock outside their assigned bins.
                        $warehouseAccess->authorizeLocation($actor, null);
                    }
                    if ($product !== null && $approvalService->stockAdjustmentNeedsApproval($product, null, $delta)) {
                        throw ValidationException::withMessages([
                            'file' => "{$row['worksheet']} row {$row['row']}: the stock adjustment requires approval and was not imported.",
                        ]);
                    }
                }

                $data = [
                    'name' => $row['name'],
                    'sku' => $product?->sku ?: $row['sku'],
                    'purchase_price' => $row['purchase_price'],
                    'price' => $row['price'],
                    'category_id' => $categoryId,
                    'allow_fractional_sales' => (bool) ($product?->allow_fractional_sales)
                        || abs((float) $row['quantity'] - round((float) $row['quantity'])) > 0.0000001,
                ];

                if ($product === null) {
                    $product = Product::create([
                        ...$data,
                        'organization_id' => $organizationId,
                        'stock' => 0,
                    ]);
                    $productsBySku[(string) $product->sku] = $product;
                    $productsByName[$nameKey][] = $product;
                    $matchedProductIds[(int) $product->id] = true;
                } else {
                    $product->update($data);
                }

                if (abs($delta) >= 0.005) {
                    StockAdjustment::adjust(
                        product: $product,
                        quantity: $delta,
                        type: $product->wasRecentlyCreated ? 'opening_stock' : 'recount',
                        reason: 'ElectroManager import',
                        notes: "Imported from {$row['worksheet']} row {$row['row']}.",
                        allowNegative: true,
                        actor: $actor,
                    );
                }

                $product->wasRecentlyCreated ? $created++ : $updated++;
            }
        }, 3);

        return ['created' => $created, 'updated' => $updated];
    }

    private function requirePermission(User $user, Permission $permission, string $message): void
    {
        if (! $user->hasPermission($permission)) {
            throw new AuthorizationException($message);
        }
    }

    private function generatedSku(string $worksheet, int $row, string $name): string
    {
        return 'EM-'.strtoupper(substr(hash('sha256', mb_strtolower($worksheet).'|'.$row.'|'.mb_strtolower($name)), 0, 24));
    }

    private static function blank(mixed $value): bool
    {
        return $value === null || (is_string($value) && trim($value) === '');
    }

    /** @param array<int, string> $errors */
    private static function decimal(mixed $value, string $field, array &$errors): ?string
    {
        if (! is_numeric($value) || ! is_finite((float) $value)) {
            $errors[] = "{$field} must be a numeric value.";

            return null;
        }

        $number = (float) $value;
        if ($number < 0) {
            $errors[] = "{$field} cannot be negative.";

            return null;
        }
        if (abs($number - round($number, 2)) > 0.0000001) {
            $errors[] = "{$field} cannot have more than two decimal places.";

            return null;
        }

        return number_format($number, 2, '.', '');
    }
}
