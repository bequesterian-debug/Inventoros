<?php

declare(strict_types=1);

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

return new class extends Migration
{
    public function up(): void
    {
        if (! Schema::hasColumn('organizations', 'tax_id')) {
            Schema::table('organizations', function (Blueprint $table): void {
                $table->string('tax_id', 80)->nullable()->after('country');
            });
        }

        Schema::create('quotations', function (Blueprint $table): void {
            $table->id();
            $table->foreignId('organization_id')->constrained('organizations')->cascadeOnDelete();
            $table->foreignId('customer_id')->nullable()->constrained('customers')->nullOnDelete();
            $table->string('quotation_number', 64);
            $table->string('legacy_reference', 120)->nullable();
            $table->string('status', 32)->default('draft');
            $table->string('pricing_mode', 20)->default('retail');
            $table->string('currency', 10)->default('KES');

            // Customer snapshot preserved independently of later edits/deletes
            $table->string('customer_name', 255)->nullable();
            $table->string('customer_email', 255)->nullable();
            $table->string('customer_phone', 80)->nullable();
            $table->text('customer_address')->nullable();
            $table->string('customer_tax_id', 80)->nullable();

            $table->date('issue_date');
            $table->date('valid_until')->nullable();
            $table->timestamp('issued_at')->nullable();
            $table->timestamp('accepted_at')->nullable();
            $table->timestamp('rejected_at')->nullable();
            $table->timestamp('expired_at')->nullable();
            $table->timestamp('cancelled_at')->nullable();
            $table->text('status_reason')->nullable();

            // Money columns aligned with orders (decimal 10,2; MAX 99999999.99)
            $table->decimal('subtotal', 10, 2)->default('0.00');
            $table->string('discount_type', 20)->nullable();
            $table->decimal('discount_value', 10, 2)->nullable();
            $table->decimal('discount_amount', 10, 2)->default('0.00');
            $table->decimal('tax', 10, 2)->default('0.00');
            $table->decimal('total', 10, 2)->default('0.00');

            $table->text('notes')->nullable();
            $table->text('terms')->nullable();

            // Immutable snapshot captured when issued (business profile + frozen logo copy path)
            $table->json('business_profile_snapshot')->nullable();
            $table->string('latest_pdf_path', 512)->nullable();
            $table->integer('revision')->default(1);

            // Conversion link to GRAVEL sales order (prevents duplicate conversion)
            $table->foreignId('converted_order_id')->nullable()->constrained('orders')->nullOnDelete();
            $table->timestamp('converted_at')->nullable();
            $table->foreignId('converted_by')->nullable()->constrained('users')->nullOnDelete();

            $table->foreignId('created_by')->nullable()->constrained('users')->nullOnDelete();
            $table->timestamps();
            $table->softDeletes();

            $table->unique(['organization_id', 'quotation_number'], 'quotations_org_number_unique');
            $table->index(['organization_id', 'status'], 'quotations_org_status_idx');
            $table->index(['organization_id', 'issue_date'], 'quotations_org_issue_date_idx');
            $table->index(['organization_id', 'legacy_reference'], 'quotations_org_legacy_ref_idx');
        });

        Schema::create('quotation_items', function (Blueprint $table): void {
            $table->id();
            $table->foreignId('quotation_id')->constrained('quotations')->cascadeOnDelete();
            $table->foreignId('product_id')->nullable()->constrained('products')->nullOnDelete();
            $table->foreignId('product_unit_id')->nullable()->constrained('product_units')->nullOnDelete();
            $table->boolean('is_custom')->default(false);

            // Historical line-item snapshot fields (never rewritten by catalog edits)
            $table->string('sku', 100)->nullable();
            $table->string('description', 500);
            $table->string('unit_name', 80)->nullable();
            $table->string('unit_abbreviation', 24)->nullable();
            $table->decimal('unit_conversion_factor', 14, 3)->default('1.000');
            $table->decimal('quantity', 14, 2);
            $table->decimal('base_quantity', 14, 3)->nullable();
            $table->decimal('unit_price', 10, 2);
            $table->boolean('price_overridden')->default(false);
            $table->string('pricing_mode', 20)->default('retail');

            $table->string('discount_type', 20)->nullable();
            $table->decimal('discount_value', 10, 2)->nullable();
            $table->decimal('discount_amount', 10, 2)->default('0.00');
            $table->decimal('tax_rate', 5, 2)->nullable();
            $table->decimal('tax_amount', 10, 2)->default('0.00');
            $table->decimal('subtotal', 10, 2)->default('0.00');
            $table->decimal('total', 10, 2)->default('0.00');
            $table->unsignedInteger('position')->default(0);
            $table->timestamps();

            $table->index(['quotation_id', 'position'], 'quotation_items_quote_pos_idx');
        });
    }

    public function down(): void
    {
        Schema::dropIfExists('quotation_items');
        Schema::dropIfExists('quotations');

        // Keep organizations.tax_id and its data. The column may have existed
        // before this migration, and dropping a nullable column is less
        // important than preventing accidental data loss on rollback.
    }
};
