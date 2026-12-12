<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    /**
     * Stock is stored in each product's base unit. Three decimal places allow
     * metre, kilogram and similar fractional sales without changing the unit
     * in which existing stock balances are recorded.
     */
    public function up(): void
    {
        Schema::table('products', function (Blueprint $table): void {
            $table->decimal('stock', 14, 3)->default(0)->change();
            $table->decimal('min_stock', 14, 3)->default(0)->change();
            $table->decimal('max_stock', 14, 3)->nullable()->change();
        });

        Schema::table('product_variants', function (Blueprint $table): void {
            $table->decimal('stock', 14, 3)->default(0)->change();
            $table->decimal('min_stock', 14, 3)->default(0)->change();
        });

        Schema::table('order_items', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 3)->change();
            $table->decimal('quantity_backordered', 14, 3)->default(0)->change();
        });

        Schema::table('stock_adjustments', function (Blueprint $table): void {
            $table->decimal('quantity_before', 14, 3)->change();
            $table->decimal('quantity_after', 14, 3)->change();
            $table->decimal('adjustment_quantity', 14, 3)->change();
        });

        Schema::table('product_location_stocks', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 3)->default(0)->change();
        });

        Schema::table('variant_location_stocks', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 3)->default(0)->change();
        });

        Schema::table('stock_reservations', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 3)->change();
        });

        // Fulfilment and returns carry the same base-unit quantities as the
        // order line; keep them fractional end-to-end as well.
        Schema::table('shipment_items', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 3)->change();
        });

        Schema::table('return_order_items', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 3)->change();
        });
    }

    public function down(): void
    {
        // Reverting to integers can truncate fractional stock. This rollback
        // is intentionally explicit; take a database backup before downgrading.
        Schema::table('stock_reservations', fn (Blueprint $table) => $table->unsignedInteger('quantity')->change());
        Schema::table('return_order_items', fn (Blueprint $table) => $table->integer('quantity')->change());
        Schema::table('shipment_items', fn (Blueprint $table) => $table->unsignedInteger('quantity')->change());
        Schema::table('variant_location_stocks', fn (Blueprint $table) => $table->integer('quantity')->default(0)->change());
        Schema::table('product_location_stocks', fn (Blueprint $table) => $table->integer('quantity')->default(0)->change());
        Schema::table('stock_adjustments', function (Blueprint $table): void {
            $table->integer('quantity_before')->change();
            $table->integer('quantity_after')->change();
            $table->integer('adjustment_quantity')->change();
        });
        Schema::table('order_items', function (Blueprint $table): void {
            $table->integer('quantity')->change();
            $table->integer('quantity_backordered')->default(0)->change();
        });
        Schema::table('product_variants', function (Blueprint $table): void {
            $table->integer('stock')->default(0)->change();
            $table->integer('min_stock')->default(0)->change();
        });
        Schema::table('products', function (Blueprint $table): void {
            $table->integer('stock')->default(0)->change();
            $table->integer('min_stock')->default(0)->change();
            $table->integer('max_stock')->nullable()->change();
        });
    }
};
