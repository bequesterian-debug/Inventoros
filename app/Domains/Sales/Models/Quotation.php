<?php

declare(strict_types=1);

namespace App\Domains\Sales\Models;

use App\Domains\Organizations\Models\Concerns\BelongsToOrganization;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Domains\Platform\Concerns\LogsActivity;
use App\Domains\Platform\Support\SequenceNumber;
use App\Domains\Sales\Enums\DiscountType;
use App\Domains\Sales\Enums\OrderStatus;
use App\Domains\Sales\Enums\PaymentStatus;
use App\Domains\Sales\Enums\QuotationStatus;
use Illuminate\Database\Eloquent\Factories\HasFactory;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;
use Illuminate\Database\Eloquent\Relations\HasMany;
use Illuminate\Database\Eloquent\SoftDeletes;
use Illuminate\Support\Carbon;

/**
 * @property int $id
 * @property int $organization_id
 * @property int|null $customer_id
 * @property string $quotation_number
 * @property string|null $legacy_reference
 * @property QuotationStatus $status
 * @property string $pricing_mode
 * @property string $currency
 * @property string|null $customer_name
 * @property string|null $customer_email
 * @property string|null $customer_phone
 * @property string|null $customer_address
 * @property string|null $customer_tax_id
 * @property Carbon $issue_date
 * @property Carbon|null $valid_until
 * @property Carbon|null $issued_at
 * @property Carbon|null $accepted_at
 * @property Carbon|null $rejected_at
 * @property Carbon|null $expired_at
 * @property Carbon|null $cancelled_at
 * @property string|null $status_reason
 * @property string $subtotal
 * @property DiscountType|null $discount_type
 * @property string|null $discount_value
 * @property string $discount_amount
 * @property string $tax
 * @property string $total
 * @property string|null $notes
 * @property string|null $terms
 * @property array<string, mixed>|null $business_profile_snapshot
 * @property string|null $latest_pdf_path
 * @property int $revision
 * @property int|null $converted_order_id
 * @property Carbon|null $converted_at
 * @property int|null $converted_by
 * @property int|null $created_by
 */
class Quotation extends Model
{
    use BelongsToOrganization, HasFactory, LogsActivity, SoftDeletes;

    protected $fillable = [
        'organization_id',
        'customer_id',
        'quotation_number',
        'legacy_reference',
        'status',
        'pricing_mode',
        'currency',
        'customer_name',
        'customer_email',
        'customer_phone',
        'customer_address',
        'customer_tax_id',
        'issue_date',
        'valid_until',
        'issued_at',
        'accepted_at',
        'rejected_at',
        'expired_at',
        'cancelled_at',
        'status_reason',
        'subtotal',
        'discount_type',
        'discount_value',
        'discount_amount',
        'tax',
        'total',
        'notes',
        'terms',
        'business_profile_snapshot',
        'latest_pdf_path',
        'revision',
        'converted_order_id',
        'converted_at',
        'converted_by',
        'created_by',
    ];

    protected $appends = [
        'overall_progress',
        'overall_progress_label',
        'has_unmapped_custom_items',
    ];

    protected function casts(): array
    {
        return [
            'status' => QuotationStatus::class,
            'discount_type' => DiscountType::class,
            'issue_date' => 'date',
            'valid_until' => 'date',
            'issued_at' => 'datetime',
            'accepted_at' => 'datetime',
            'rejected_at' => 'datetime',
            'expired_at' => 'datetime',
            'cancelled_at' => 'datetime',
            'converted_at' => 'datetime',
            'subtotal' => 'decimal:2',
            'discount_value' => 'decimal:2',
            'discount_amount' => 'decimal:2',
            'tax' => 'decimal:2',
            'total' => 'decimal:2',
            'business_profile_snapshot' => 'array',
            'revision' => 'integer',
        ];
    }

    public static function generateQuotationNumber(int $organizationId, ?Carbon $date = null): string
    {
        $day = ($date ?? now())->format('Ymd');

        return SequenceNumber::next(self::class, 'quotation_number', "QT-{$day}-", $organizationId, 4);
    }

    public function organization(): BelongsTo
    {
        return $this->belongsTo(Organization::class);
    }

    public function customer(): BelongsTo
    {
        return $this->belongsTo(Customer::class)->withTrashed();
    }

    public function convertedOrder(): BelongsTo
    {
        return $this->belongsTo(Order::class, 'converted_order_id')->withTrashed();
    }

    public function creator(): BelongsTo
    {
        return $this->belongsTo(User::class, 'created_by');
    }

    public function converter(): BelongsTo
    {
        return $this->belongsTo(User::class, 'converted_by');
    }

    public function items(): HasMany
    {
        return $this->hasMany(QuotationItem::class)->orderBy('position')->orderBy('id');
    }

    public function getHasUnmappedCustomItemsAttribute(): bool
    {
        if ($this->relationLoaded('items')) {
            return $this->items->contains(fn (QuotationItem $item): bool => $item->product_id === null);
        }

        return $this->items()->whereNull('product_id')->exists();
    }

    /**
     * Separate overall progress derived strictly from quotation lifecycle,
     * linked GRAVEL order status, and actual GRAVEL payment status.
     *
     * Never marks an order completed merely because it is paid, and never
     * marks it paid merely because it was converted from a quotation.
     */
    public function getOverallProgressAttribute(): string
    {
        $status = $this->status instanceof QuotationStatus ? $this->status : QuotationStatus::tryFrom((string) $this->status);

        if ($status === QuotationStatus::REJECTED) {
            return 'quotation_rejected';
        }
        if ($status === QuotationStatus::EXPIRED) {
            return 'quotation_expired';
        }
        if ($status === QuotationStatus::CANCELLED) {
            return 'quotation_cancelled';
        }

        if ($status !== QuotationStatus::CONVERTED || ! $this->converted_order_id) {
            return 'pending';
        }

        $order = $this->relationLoaded('convertedOrder') ? $this->convertedOrder : $this->convertedOrder()->first();
        if ($order === null) {
            return 'ordered_unpaid';
        }

        $orderStatus = $order->status instanceof OrderStatus ? $order->status->value : (string) $order->status;
        if ($orderStatus === OrderStatus::CANCELLED->value) {
            return 'order_cancelled';
        }

        $paymentStatus = $order->payment_status instanceof PaymentStatus
            ? $order->payment_status
            : PaymentStatus::tryFrom((string) $order->payment_status);

        $isPaid = $paymentStatus === PaymentStatus::PAID;
        $isPartial = $paymentStatus === PaymentStatus::PARTIAL;
        $isFulfilled = in_array($orderStatus, [OrderStatus::SHIPPED->value, OrderStatus::DELIVERED->value], true);

        if ($isPaid && $isFulfilled) {
            return 'completed_paid';
        }
        if ($isPaid) {
            return 'paid_awaiting_fulfilment';
        }
        if ($isPartial) {
            return 'partially_paid';
        }

        return 'ordered_unpaid';
    }

    public function getOverallProgressLabelAttribute(): string
    {
        return match ($this->overall_progress) {
            'quotation_rejected' => 'Quotation rejected',
            'quotation_expired' => 'Quotation expired',
            'quotation_cancelled' => 'Quotation cancelled',
            'order_cancelled' => 'Order cancelled',
            'completed_paid' => 'Completed – Paid',
            'paid_awaiting_fulfilment' => 'Paid – Awaiting fulfilment',
            'partially_paid' => 'Partially paid',
            'ordered_unpaid' => 'Ordered – Unpaid',
            default => 'Pending / Not yet ordered',
        };
    }

    public function isExpiredByDate(?\Carbon\CarbonInterface $today = null): bool
    {
        if ($this->valid_until === null) {
            return false;
        }
        $check = ($today ?? now())->startOfDay();

        return $this->valid_until->copy()->endOfDay()->lt($check);
    }
}
