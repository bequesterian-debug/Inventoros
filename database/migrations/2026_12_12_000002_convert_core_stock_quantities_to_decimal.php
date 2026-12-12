<?php

use Illuminate\\Database\\Migrations\\Migration;
use Illuminate\\Database\\Schema\\Blueprint;
use Illuminate\\Support\\Facades\\Schema;

return new class extends Migration
{
    /**
     * Keep fractional quantities limited to the stock and sales records that
     * need them. Variants, reservations and reorder thresholds remain whole
     * units; fractional sales are opt-in for standard, untracked products.
     */
    public function up(): void
    {
        Schema::table('products', function (Blueprint $table): void {
            $table->decimal('stock', 14, 2)->default(0)->change();
        });

        Schema::table('order_items', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 2)->change();
            $table->decimal('quantity_backordered', 14, 2)->default(0)->change();
        });

        Schema::table('stock_adjustments', function (Blueprint $table): void {
            $table->decimal('quantity_before', 14, 2)->change();
            $table->decimal('quantity_after', 14, 2)->change();
            $table->decimal('adjustment_quantity', 14, 2)->change();
        });

        Schema::table('product_location_stocks', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 2)->default(0)->change();
        });

        Schema::table('shipment_items', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 2)->change();
        });

        Schema::table('return_order_items', function (Blueprint $table): void {
            $table->decimal('quantity', 14, 2)->change();
        });
    }

    public function down(): void
    {
        // This migration is not safe to roll back after fractional quantities
        // have been recorded. Back up and reconcile those quantities first.
        Schema::table('return_order_items', fn (Blueprint $table) => $table->integer('quantity')->change());
        Schema::table('shipment_items', fn (Blueprint $table) => $table->unsignedInteger('quantity')->change());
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
        Schema::table('products', function (Blueprint $table): void {
            $table->integer('stock')->default(0)->change();
        });
    }
};
