<?php

declare(strict_types=1);

namespace App\Domains\Catalog\Models;

use App\Domains\Organizations\Models\Concerns\BelongsToOrganization;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

/**
 * A product-specific unit in which the product may be purchased or sold.
 * conversion_factor is always expressed in the product's base stock unit.
 */
class ProductUnit extends Model
{
    use BelongsToOrganization;

    protected $fillable = [
        'organization_id',
        'product_id',
        'name',
        'abbreviation',
        'conversion_factor',
        'price',
        'wholesale_price',
        'is_base',
        'is_active',
        'position',
    ];

    protected $casts = [
        'conversion_factor' => 'decimal:3',
        'price' => 'decimal:2',
        'wholesale_price' => 'decimal:2',
        'is_base' => 'boolean',
        'is_active' => 'boolean',
        'position' => 'integer',
    ];

    public function product(): BelongsTo
    {
        return $this->belongsTo(Product::class);
    }
}
