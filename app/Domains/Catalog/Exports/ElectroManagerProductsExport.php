<?php

declare(strict_types=1);

namespace App\Domains\Catalog\Exports;

use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Support\ProductSpreadsheetValueBinder;
use App\Domains\Stock\Casts\Quantity;
use Illuminate\Database\Eloquent\Builder;
use Maatwebsite\Excel\Concerns\FromQuery;
use Maatwebsite\Excel\Concerns\WithCustomValueBinder;
use Maatwebsite\Excel\Concerns\WithHeadings;
use Maatwebsite\Excel\Concerns\WithMapping;
use Maatwebsite\Excel\Concerns\WithStrictNullComparison;
use Maatwebsite\Excel\Concerns\WithTitle;

/** Export the exact four columns accepted by ElectroManagerProductsImport. */
final class ElectroManagerProductsExport extends ProductSpreadsheetValueBinder implements FromQuery, WithCustomValueBinder, WithHeadings, WithMapping, WithStrictNullComparison, WithTitle
{
    public function __construct(private readonly int $organizationId) {}

    public function query(): Builder
    {
        return Product::query()
            ->where('organization_id', $this->organizationId)
            ->orderBy('name')
            ->orderBy('id');
    }

    /** @return array<int, string> */
    public function headings(): array
    {
        return [
            'Item Description',
            'Buying Price (KES)',
            'Selling Price (KES)',
            'Quantity',
        ];
    }

    /** @return array<int, mixed> */
    public function map($product): array
    {
        return [
            $product->name,
            number_format((float) ($product->purchase_price ?? 0), 2, '.', ''),
            number_format((float) ($product->price ?? 0), 2, '.', ''),
            Quantity::normalize($product->stock) ?? 0,
        ];
    }

    public function title(): string
    {
        return 'GRAVEL Inventory';
    }
}
