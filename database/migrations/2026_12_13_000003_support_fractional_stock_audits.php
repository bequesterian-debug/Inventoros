<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        Schema::table('stock_audit_items', function (Blueprint $table): void {
            $table->decimal('system_quantity', 14, 2)->default(0)->change();
            $table->decimal('counted_quantity', 14, 2)->nullable()->change();
            $table->decimal('discrepancy', 14, 2)->default(0)->change();
        });

        if (Schema::hasTable('stock_audit_counts')) {
            Schema::table('stock_audit_counts', function (Blueprint $table): void {
                $table->decimal('system_quantity', 14, 2)->default(0)->change();
                $table->decimal('counted_quantity', 14, 2)->change();
                $table->decimal('discrepancy', 14, 2)->change();
            });
        }
    }

    public function down(): void
    {
        if (Schema::hasTable('stock_audit_counts')) {
            Schema::table('stock_audit_counts', function (Blueprint $table): void {
                $table->integer('counted_quantity')->nullable()->change();
                $table->integer('system_quantity')->default(0)->change();
                $table->integer('discrepancy')->nullable()->change();
            });
        }

        Schema::table('stock_audit_items', function (Blueprint $table): void {
            $table->integer('discrepancy')->default(0)->change();
            $table->integer('counted_quantity')->nullable()->change();
            $table->integer('system_quantity')->default(0)->change();
        });
    }
};
