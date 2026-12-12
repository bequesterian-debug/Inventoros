<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    /**
     * Earlier development builds widened every stock table. Keep variants,
     * reservations and thresholds whole-numbered; only standard product stock,
     * order lines, stock ledger, bins, shipments and returns need decimals.
     */
    public function up(): void
    {
        Schema::table('products', function (Blueprint $table): void {
            $table->integer('min_stock')->default(0)->change();
            $table->integer('max_stock')->nullable()->change();
            $table->integer('reorder_point')->nullable()->change();
            $table->integer('reorder_quantity')->nullable()->change();
        });

        Schema::table('product_variants', function (Blueprint $table): void {
            $table->integer('stock')->default(0)->change();
            $table->integer('min_stock')->default(0)->change();
        });

        Schema::table('variant_location_stocks', function (Blueprint $table): void {
            $table->integer('quantity')->default(0)->change();
        });

        Schema::table('stock_reservations', function (Blueprint $table): void {
            $table->unsignedInteger('quantity')->change();
        });
    }

    public function down(): void
    {
        // These fields remain whole-numbered by design; no widening rollback.
    }
};
