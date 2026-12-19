<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8">
    <title>{{ $documentLabel ?? 'Invoice' }} {{ $invoiceNumber }}</title>
    <style>
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }
        body {
            font-family: 'Helvetica', 'Arial', sans-serif;
            font-size: 12px;
            color: #1f2937;
            line-height: 1.5;
        }
        .invoice-container {
            padding: 36px 40px;
        }
        /* Header */
        .header {
            border-bottom: 3px solid #0f766e;
            padding-bottom: 18px;
            margin-bottom: 26px;
        }
        .header-table {
            width: 100%;
        }
        .header-table td {
            vertical-align: top;
        }
        .brand-mark {
            display: inline-block;
            background-color: #0f172a;
            color: #ffffff;
            font-size: 10px;
            font-weight: bold;
            letter-spacing: 1.2px;
            padding: 3px 8px;
            margin-bottom: 6px;
        }
        .company-name {
            font-size: 22px;
            font-weight: bold;
            color: #0f172a;
            margin-bottom: 4px;
        }
        .company-details {
            font-size: 11px;
            color: #475569;
            line-height: 1.5;
        }
        .invoice-title {
            font-size: 28px;
            font-weight: bold;
            color: #0f172a;
            text-align: right;
            letter-spacing: 1px;
        }
        .invoice-number {
            font-size: 13px;
            color: #0f766e;
            font-weight: bold;
            text-align: right;
            margin-top: 4px;
        }
        .pricing-badge {
            display: inline-block;
            margin-top: 6px;
            padding: 2px 8px;
            font-size: 10px;
            font-weight: bold;
            text-transform: uppercase;
            letter-spacing: 0.6px;
            color: #0f766e;
            background-color: #f0fdfa;
            border: 1px solid #99f6e4;
        }
        /* Info Section */
        .info-section {
            margin-bottom: 24px;
        }
        .info-table {
            width: 100%;
        }
        .info-table td {
            vertical-align: top;
            width: 50%;
        }
        .info-label {
            font-size: 10px;
            font-weight: bold;
            color: #64748b;
            text-transform: uppercase;
            letter-spacing: 1px;
            margin-bottom: 6px;
        }
        .info-value {
            font-size: 12px;
            color: #334155;
            line-height: 1.6;
        }
        .info-value strong {
            display: block;
            font-size: 13px;
            color: #0f172a;
        }
        .info-value strong.inline-label {
            display: inline;
            font-size: 12px;
        }
        /* Items Table */
        .items-section {
            margin-bottom: 26px;
        }
        .items-table {
            width: 100%;
            border-collapse: collapse;
        }
        .items-table th {
            background-color: #0f172a;
            color: #ffffff;
            padding: 9px 10px;
            text-align: left;
            font-size: 10px;
            font-weight: 600;
            text-transform: uppercase;
            letter-spacing: 0.5px;
        }
        .items-table th:last-child,
        .items-table th:nth-child(3),
        .items-table th:nth-child(4),
        .items-table th:nth-child(5) {
            text-align: right;
        }
        .items-table td {
            padding: 9px 10px;
            border-bottom: 1px solid #e2e8f0;
            font-size: 12px;
            vertical-align: top;
        }
        .items-table td:last-child,
        .items-table td:nth-child(3),
        .items-table td:nth-child(4),
        .items-table td:nth-child(5) {
            text-align: right;
        }
        .items-table tr:nth-child(even) {
            background-color: #f8fafc;
        }
        .item-name {
            font-weight: 600;
            color: #0f172a;
        }
        .item-sku {
            font-size: 10px;
            color: #64748b;
            margin-top: 2px;
        }
        .item-tag {
            display: inline-block;
            font-size: 9px;
            font-weight: bold;
            text-transform: uppercase;
            color: #0f766e;
            background-color: #f0fdfa;
            border: 1px solid #99f6e4;
            padding: 1px 4px;
            margin-left: 4px;
        }
        /* Totals */
        .totals-section {
            margin-bottom: 32px;
        }
        .totals-table {
            width: 340px;
            margin-left: auto;
            border-collapse: collapse;
        }
        .totals-table td {
            padding: 5px 10px;
            font-size: 12px;
        }
        .totals-table td:first-child {
            color: #475569;
            text-align: right;
        }
        .totals-table td:last-child {
            text-align: right;
            font-weight: 500;
            color: #1e293b;
            white-space: nowrap;
        }
        .total-row td {
            border-top: 2px solid #0f766e;
            padding-top: 9px;
            font-size: 15px;
            font-weight: bold;
        }
        .total-row td:last-child {
            color: #0f172a;
        }
        .payment-row td {
            font-size: 11px;
            color: #475569;
        }
        .balance-row td {
            border-top: 1px solid #cbd5e1;
            padding-top: 8px;
            font-weight: bold;
            color: #0f172a;
        }
        .paid-full {
            color: #0f766e;
            font-size: 11px;
            font-weight: bold;
        }
        /* Footer */
        .footer {
            border-top: 1px solid #cbd5e1;
            padding-top: 16px;
            text-align: center;
            font-size: 10px;
            color: #64748b;
        }
        .footer p {
            margin-bottom: 3px;
        }
    </style>
</head>
<body>
    @php
        $currency = $order->currency ?? config('gravel.default_currency', 'KES');
        $customerDisplay = filled($order->customer_name) ? $order->customer_name : 'Walk-in customer';
        $docTitle = $documentTitle ?? 'INVOICE';
        $docLabel = $documentLabel ?? 'Invoice';
        $pricingMode = $order->pricing_mode ?? 'retail';
    @endphp
    <div class="invoice-container">
        <!-- Header -->
        <div class="header">
            <table class="header-table">
                <tr>
                    <td style="width: 60%;">
                        @if($isGravel ?? false)
                            @php
                                $gravelIconPath = public_path('images/brand/gravel-icon.png');
                                $gravelIconUri = is_file($gravelIconPath) ? 'data:image/png;base64,'.base64_encode((string) file_get_contents($gravelIconPath)) : null;
                            @endphp
                            <div style="margin-bottom: 6px;">
                                @if($gravelIconUri)
                                    <img src="{{ $gravelIconUri }}" alt="GRAVEL" style="height: 28px; width: 28px; vertical-align: middle; margin-right: 6px;" />
                                @endif
                                <span class="brand-mark" style="vertical-align: middle; margin-bottom: 0;">GRAVEL</span>
                            </div>
                        @endif
                        <div class="company-name">{{ $organization->name }}</div>
                        <div class="company-details">
                            @if($organization->address){{ $organization->address }}<br>@endif
                            @if($organization->city || $organization->state || $organization->zip)
                                {{ $organization->city }}@if($organization->city && $organization->state), @endif{{ $organization->state }} {{ $organization->zip }}<br>
                            @endif
                            @if($organization->country){{ $organization->country }}<br>@endif
                            @if($organization->email){{ $organization->email }}@endif
                            @if($organization->phone) | {{ $organization->phone }}@endif
                        </div>
                    </td>
                    <td style="width: 40%; text-align: right;">
                        <div class="invoice-title">{{ $docTitle }}</div>
                        <div class="invoice-number">{{ $invoiceNumber }}</div>
                        @if($pricingMode === 'wholesale')
                            <div><span class="pricing-badge">Wholesale Sale</span></div>
                        @endif
                    </td>
                </tr>
            </table>
        </div>

        <!-- Bill To / Details -->
        <div class="info-section">
            <table class="info-table">
                <tr>
                    <td>
                        <div class="info-label">{{ ($documentType ?? 'invoice') === 'receipt' ? 'Customer' : 'Bill To' }}</div>
                        <div class="info-value">
                            <strong>{{ $customerDisplay }}</strong>
                            @if($order->customer_email){{ $order->customer_email }}<br>@endif
                            @if($order->customer_address){{ $order->customer_address }}@endif
                        </div>
                    </td>
                    <td>
                        <div class="info-label">{{ $docLabel }} Details</div>
                        <div class="info-value">
                            <strong class="inline-label">{{ $docLabel }} Date:</strong> {{ $generatedDateTime ?? $generatedDate }}<br>
                            <strong class="inline-label">Order Date:</strong> {{ $order->order_date ? $order->order_date->format('F j, Y') : '-' }}<br>
                            <strong class="inline-label">Order #:</strong> {{ $order->order_number }}<br>
                            <strong class="inline-label">Currency:</strong> {{ $currency }}<br>
                            <strong class="inline-label">Pricing:</strong> {{ ucfirst($pricingMode) }}
                        </div>
                    </td>
                </tr>
            </table>
        </div>

        <!-- Line Items -->
        <div class="items-section">
            <table class="items-table">
                <thead>
                    @if($showLineTax ?? false)
                    <tr>
                        <th style="width: 32%;">Item</th>
                        <th style="width: 12%;">Qty</th>
                        <th style="width: 14%;">Unit Price</th>
                        <th style="width: 14%;">Net</th>
                        <th style="width: 14%;">Tax</th>
                        <th style="width: 14%;">Gross</th>
                    </tr>
                    @else
                    <tr>
                        <th style="width: 44%;">Item</th>
                        <th style="width: 16%;">Qty</th>
                        <th style="width: 20%;">Unit Price</th>
                        <th style="width: 20%;">Amount</th>
                    </tr>
                    @endif
                </thead>
                <tbody>
                    @foreach($order->items as $item)
                    @php
                        $qtyValue = \App\Domains\Stock\Casts\Quantity::normalize($item->quantity) ?? $item->quantity;
                        $unitLabel = $item->unit_abbreviation ?: $item->unit_name;
                        $factor = (float) ($item->unit_conversion_factor ?? 1);
                        $baseQty = $item->base_quantity !== null ? (\App\Domains\Stock\Casts\Quantity::normalize($item->base_quantity) ?? $item->base_quantity) : null;
                        $lineMode = $item->pricing_mode ?? $pricingMode;
                    @endphp
                    <tr>
                        <td>
                            <div class="item-name">
                                {{ $item->product_name }}
                                @if($lineMode === 'wholesale')
                                    <span class="item-tag">Wholesale</span>
                                @endif
                            </div>
                            @if($item->sku)<div class="item-sku">SKU: {{ $item->sku }}</div>@endif
                            @if($unitLabel && abs($factor - 1.0) > 0.0001 && $baseQty !== null)
                                <div class="item-sku">{{ $qtyValue }} {{ $unitLabel }} ({{ $baseQty }} base units)</div>
                            @endif
                            @if((float) $item->discount_amount > 0)
                                <div class="item-sku">Discount{{ $item->discount_type?->value === 'percent' ? ' ('.rtrim(rtrim((string) $item->discount_value, '0'), '.').'%)' : '' }}: -{{ $currency }} {{ number_format((float) $item->discount_amount, 2) }}</div>
                            @endif
                        </td>
                        <td>{{ $qtyValue }}@if($unitLabel) {{ $unitLabel }}@endif</td>
                        <td>{{ $currency }} {{ number_format((float) $item->unit_price, 2) }}</td>
                        @if($showLineTax ?? false)
                        <td>{{ $currency }} {{ number_format((float) $item->netAmount(), 2) }}</td>
                        <td>
                            {{ $currency }} {{ number_format((float) $item->tax, 2) }}
                            @if($item->tax_rate !== null)<div class="item-sku">{{ rtrim(rtrim((string) $item->tax_rate, '0'), '.') }}%</div>@endif
                        </td>
                        <td>{{ $currency }} {{ number_format((float) $item->total, 2) }}</td>
                        @else
                        <td>{{ $currency }} {{ number_format((float) $item->subtotal, 2) }}</td>
                        @endif
                    </tr>
                    @endforeach
                </tbody>
            </table>
        </div>

        <!-- Totals -->
        <div class="totals-section">
            <table class="totals-table">
                <tr>
                    <td>Subtotal</td>
                    <td>{{ $currency }} {{ number_format((float) $order->subtotal, 2) }}</td>
                </tr>
                @if((float) $lineDiscountTotal > 0)
                <tr>
                    <td>Line discounts</td>
                    <td>-{{ $currency }} {{ number_format((float) $lineDiscountTotal, 2) }}</td>
                </tr>
                @endif
                @if((float) $orderDiscountAmount > 0)
                <tr>
                    <td>Order discount{{ $order->discount_type?->value === 'percent' ? ' ('.rtrim(rtrim((string) $order->discount_value, '0'), '.').'%)' : '' }}</td>
                    <td>-{{ $currency }} {{ number_format((float) $orderDiscountAmount, 2) }}</td>
                </tr>
                @endif
                @if($hasLineTaxRates ?? false)
                @foreach($taxBreakdown as $entry)
                <tr>
                    <td>@if($entry['rate'] !== null)Tax {{ rtrim(rtrim((string) $entry['rate'], '0'), '.') }}% on {{ $currency }} {{ number_format((float) $entry['taxable'], 2) }}@else Other tax @endif</td>
                    <td>{{ $currency }} {{ number_format((float) $entry['tax'], 2) }}</td>
                </tr>
                @endforeach
                @elseif((float) $order->tax > 0)
                <tr>
                    <td>Tax</td>
                    <td>{{ $currency }} {{ number_format((float) $order->tax, 2) }}</td>
                </tr>
                @endif
                @if((float) $order->shipping > 0)
                <tr>
                    <td>Shipping</td>
                    <td>{{ $currency }} {{ number_format((float) $order->shipping, 2) }}</td>
                </tr>
                @endif
                <tr class="total-row">
                    <td>Total</td>
                    <td>{{ $currency }} {{ number_format((float) $order->total, 2) }}</td>
                </tr>
                @foreach($payments as $payment)
                <tr class="payment-row">
                    <td>
                        {{ $payment->isRefund() ? 'Refund' : 'Payment' }}, {{ $payment->method->label() }}, {{ $payment->paid_at->format('M j, Y H:i') }}@if($payment->reference && ($showPaymentReferences ?? true)) ({{ $payment->reference }})@endif
                    </td>
                    <td>{{ $payment->isRefund() ? '+' : '-' }}{{ $currency }} {{ number_format((float) $payment->amount, 2) }}</td>
                </tr>
                @endforeach
                @if($payments->isNotEmpty())
                <tr>
                    <td>Amount paid</td>
                    <td>{{ $currency }} {{ number_format((float) $order->amount_paid, 2) }}</td>
                </tr>
                @endif
                {{-- An order from before payment tracking says nothing about payment. --}}
                @if(($showPaymentPosition ?? true) && $order->isPaymentTracked())
                <tr class="balance-row">
                    <td>Balance due</td>
                    <td>
                        {{ $currency }} {{ number_format((float) $balanceDue, 2) }}
                        @if((float) $balanceDue <= 0.0001 && $payments->isNotEmpty())
                            <div class="paid-full">Paid in full</div>
                        @endif
                    </td>
                </tr>
                @endif
            </table>
        </div>

        <!-- Footer -->
        <div class="footer">
            <p>Generated on {{ $generatedDateTime ?? $generatedDate }}@if($isGravel ?? false) &mdash; GRAVEL Point of Sale &amp; Inventory @endif</p>
            <p>{{ $organization->name }}@if($organization->email) &mdash; {{ $organization->email }} @endif</p>
            <p>Thank you for your business!</p>
        </div>
    </div>
</body>
</html>
