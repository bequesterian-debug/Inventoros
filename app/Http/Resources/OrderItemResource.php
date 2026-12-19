<?php

declare(strict_types=1);

namespace App\Http\Resources;

use App\Domains\Sales\Models\OrderItem;
use Illuminate\Http\Request;
use Illuminate\Http\Resources\Json\JsonResource;

/**
 * @mixin OrderItem
 */
class OrderItemResource extends JsonResource
{
    /**
     * Transform the order item resource into an array.
     *
     * @return array<string, mixed>
     */
    public function toArray(Request $request): array
    {
        return [
            'id' => $this->id,
            'order_id' => $this->order_id,
            'product_id' => $this->product_id,
            'product_name' => $this->product_name,
            'product_variant_id' => $this->product_variant_id,
            'product_unit_id' => $this->product_unit_id,
            'unit_name' => $this->unit_name,
            'unit_abbreviation' => $this->unit_abbreviation,
            'unit_conversion_factor' => $this->unit_conversion_factor !== null ? (string) $this->unit_conversion_factor : '1.000',
            // The variant's title ("Large") when the line sold a variant and
            // the relation was loaded.
            'variant_title' => $this->when(
                $this->resource->relationLoaded('variant'),
                fn () => $this->variant?->title,
            ),
            'sku' => $this->sku,
            'quantity' => $this->quantity,
            // How this line splits: what left stock vs what is still awaited.
            'quantity_backordered' => \App\Domains\Stock\Casts\Quantity::normalize($this->quantity_backordered) ?? 0,
            'quantity_fulfilled' => \App\Domains\Stock\Casts\Quantity::normalize($this->quantity_fulfilled) ?? 0,
            'base_quantity' => $this->base_quantity !== null ? (\App\Domains\Stock\Casts\Quantity::normalize($this->base_quantity) ?? 0) : null,
            // Y-m-d when the line's product is a preorder (release date still
            // ahead), else null. Only when the product relation was loaded.
            'preorder_release_date' => $this->when(
                $this->resource->relationLoaded('product'),
                fn () => $this->product?->isPreorder() ? $this->product->release_date->toDateString() : null,
            ),
            'unit_price' => $this->unit_price,
            'pricing_mode' => $this->pricing_mode,
            'subtotal' => $this->subtotal,
            'discount_type' => $this->discount_type,
            'discount_value' => $this->discount_value,
            'discount_amount' => $this->discount_amount,
            // Subtotal less the line discount, before tax.
            'net_amount' => $this->resource->netAmount(),
            // Percent the line was taxed at; null when its tax is an amount
            // as entered (imports, API lines sent without a rate).
            'tax_rate' => $this->tax_rate,
            'tax' => $this->tax,
            'total' => $this->total,
            'metadata' => $this->metadata,
            'product' => new ProductResource($this->whenLoaded('product')),
            'created_at' => $this->created_at?->toIso8601String(),
            'updated_at' => $this->updated_at?->toIso8601String(),
        ];
    }
}
