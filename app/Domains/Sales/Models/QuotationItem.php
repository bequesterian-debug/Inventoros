<?php

declare(strict_types=1);

namespace App\Domains\Sales\Models;

use App\Domains\Catalog\Models\Product;
use App\Domains\Catalog\Models\ProductUnit;
use App\Domains\Sales\Enums\DiscountType;
use Illuminate\Database\Eloquent\Factories\HasFactory;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

/**
 * @property int $id
 * @property int $quotation_id
 * @property int|null $product_id
 * @property int|null $product_unit_id
 * @property bool $is_custom
 * @property string|null $sku
 * @property string $description
 * @property string|null $unit_name
 * @property string|null $unit_abbreviation
 * @property string $unit_conversion_factor
 * @property string $quantity
 * @property string|null $base_quantity
 * @property string $unit_price
 * @property bool $price_overridden
 * @property string $pricing_mode
 * @property DiscountType|null $discount_type
 * @property string|null $discount_value
 * @property string $discount_amount
 * @property string|null $tax_rate
 * @property string $tax_amount
 * @property string $subtotal
 * @property string $total
 * @property int $position
 */
class QuotationItem extends Model
{
    use HasFactory;

    protected $fillable = [
        'quotation_id',
        'product_id',
        'product_unit_id',
        'is_custom',
        'sku',
        'description',
        'unit_name',
        'unit_abbreviation',
        'unit_conversion_factor',
        'quantity',
        'base_quantity',
        'unit_price',
        'price_overridden',
        'pricing_mode',
        'discount_type',
        'discount_value',
        'discount_amount',
        'tax_rate',
        'tax_amount',
        'subtotal',
        'total',
        'position',
    ];

    protected function casts(): array
    {
        return [
            'is_custom' => 'boolean',
            'price_overridden' => 'boolean',
            'discount_type' => DiscountType::class,
            'unit_conversion_factor' => 'decimal:3',
            'quantity' => 'decimal:2',
            'base_quantity' => 'decimal:3',
            'unit_price' => 'decimal:2',
            'discount_value' => 'decimal:2',
            'discount_amount' => 'decimal:2',
            'tax_rate' => 'decimal:2',
            'tax_amount' => 'decimal:2',
            'subtotal' => 'decimal:2',
            'total' => 'decimal:2',
            'position' => 'integer',
        ];
    }

    public function quotation(): BelongsTo
    {
        return $this->belongsTo(Quotation::class);
    }

    public function product(): BelongsTo
    {
        return $this->belongsTo(Product::class)->withTrashed();
    }

    public function productUnit(): BelongsTo
    {
        return $this->belongsTo(ProductUnit::class);
    }
}
