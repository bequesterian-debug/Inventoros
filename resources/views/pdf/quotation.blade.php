<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8">
    <title>Quotation {{ $quotation->quotation_number }}</title>
    <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body { font-family: 'Helvetica', 'Arial', sans-serif; font-size: 11px; color: #1f2937; line-height: 1.45; }
        .page { padding: 34px 38px; }
        .header { border-bottom: 3px solid #0f766e; padding-bottom: 16px; margin-bottom: 22px; }
        .header-table { width: 100%; border-collapse: collapse; }
        .header-table td { vertical-align: top; }
        .brand-mark { display: inline-block; background: #0f172a; color: #ffffff; font-size: 9px; font-weight: bold; letter-spacing: 1.2px; padding: 3px 8px; }
        .company-name { font-size: 20px; font-weight: bold; color: #0f172a; margin-top: 6px; margin-bottom: 3px; }
        .company-details { font-size: 10px; color: #475569; line-height: 1.45; }
        .doc-title { font-size: 26px; font-weight: bold; color: #0f172a; text-align: right; letter-spacing: 1px; }
        .doc-number { font-size: 13px; font-weight: bold; color: #0f766e; text-align: right; margin-top: 2px; }
        .badge { display: inline-block; padding: 2px 7px; font-size: 9px; font-weight: bold; text-transform: uppercase; letter-spacing: 0.6px; border-radius: 3px; margin-top: 4px; background: #e2e8f0; color: #0f172a; }
        .meta-table { width: 100%; border-collapse: collapse; margin-bottom: 20px; }
        .meta-table td { vertical-align: top; padding: 10px 12px; border: 1px solid #e2e8f0; background: #f8fafc; }
        .section-label { font-size: 9px; font-weight: bold; text-transform: uppercase; letter-spacing: 0.8px; color: #64748b; margin-bottom: 4px; }
        .items-table { width: 100%; border-collapse: collapse; margin-bottom: 18px; }
        .items-table th { background: #0f172a; color: #ffffff; font-size: 9px; text-transform: uppercase; letter-spacing: 0.5px; padding: 7px 8px; text-align: left; }
        .items-table th.num, .items-table td.num { text-align: right; }
        .items-table td { padding: 7px 8px; border-bottom: 1px solid #e2e8f0; vertical-align: top; font-size: 10px; }
        .item-meta { font-size: 9px; color: #64748b; margin-top: 2px; }
        .totals-wrap { width: 100%; border-collapse: collapse; margin-bottom: 18px; }
        .totals-table { width: 260px; margin-left: auto; border-collapse: collapse; }
        .totals-table td { padding: 4px 8px; font-size: 11px; }
        .totals-table .label { color: #475569; }
        .totals-table .value { text-align: right; font-weight: bold; }
        .totals-table .grand td { border-top: 2px solid #0f172a; padding-top: 7px; font-size: 13px; color: #0f172a; }
        .notes-box { border: 1px solid #e2e8f0; background: #f8fafc; padding: 10px 12px; margin-bottom: 12px; }
        .footer { border-top: 1px solid #cbd5e1; padding-top: 12px; margin-top: 22px; text-align: center; font-size: 9px; color: #64748b; }
    </style>
</head>
<body>
    @php
        $currency = $quotation->currency ?: ($profile['currency'] ?? 'KES');
        $customerDisplay = filled($quotation->customer_name) ? $quotation->customer_name : 'Walk-in / Prospective Customer';
        $businessName = $profile['name'] ?? ($organization?->name ?? 'GRAVEL');
    @endphp
    <div class="page">
        <div class="header">
            <table class="header-table">
                <tr>
                    <td style="width: 60%;">
                        <div style="margin-bottom: 4px;">
                            @if(!empty($logoDataUri))
                                <img src="{{ $logoDataUri }}" alt="{{ $businessName }}" style="max-height: 44px; max-width: 140px; vertical-align: middle; margin-right: 8px;" />
                            @endif
                            <span class="brand-mark" style="vertical-align: middle;">GRAVEL</span>
                        </div>
                        <div class="company-name">{{ $businessName }}</div>
                        <div class="company-details">
                            @if(!empty($profile['address'])){{ $profile['address'] }}<br>@endif
                            @if(!empty($profile['city']) || !empty($profile['state']) || !empty($profile['zip']))
                                {{ $profile['city'] ?? '' }}@if(!empty($profile['city']) && !empty($profile['state'])), @endif{{ $profile['state'] ?? '' }} {{ $profile['zip'] ?? '' }}<br>
                            @endif
                            @if(!empty($profile['country'])){{ $profile['country'] }}<br>@endif
                            @if(!empty($profile['email'])){{ $profile['email'] }}@endif
                            @if(!empty($profile['phone'])) | {{ $profile['phone'] }}@endif
                            @if(!empty($profile['tax_id']))<br><strong>PIN / Tax ID:</strong> {{ $profile['tax_id'] }}@endif
                        </div>
                    </td>
                    <td style="width: 40%; text-align: right;">
                        <div class="doc-title">QUOTATION</div>
                        <div class="doc-number">{{ $quotation->quotation_number }}</div>
                        @if($quotation->legacy_reference)
                            <div style="font-size: 9px; color: #64748b; margin-top: 2px;">Ref: {{ $quotation->legacy_reference }}</div>
                        @endif
                        <div>
                            <span class="badge">{{ $quotation->status->label() }}</span>
                            @if($quotation->pricing_mode === 'wholesale')
                                <span class="badge">Wholesale</span>
                            @endif
                        </div>
                    </td>
                </tr>
            </table>
        </div>

        <table class="meta-table">
            <tr>
                <td style="width: 55%; border-right: none;">
                    <div class="section-label">Prepared For</div>
                    <div style="font-weight: bold; font-size: 12px;">{{ $customerDisplay }}</div>
                    @if($quotation->customer_address)<div class="company-details">{{ $quotation->customer_address }}</div>@endif
                    @if($quotation->customer_phone)<div class="company-details">Tel: {{ $quotation->customer_phone }}</div>@endif
                    @if($quotation->customer_email)<div class="company-details">{{ $quotation->customer_email }}</div>@endif
                    @if($quotation->customer_tax_id)<div class="company-details">PIN / Tax ID: {{ $quotation->customer_tax_id }}</div>@endif
                </td>
                <td style="width: 45%;">
                    <div class="section-label">Quotation Details</div>
                    <table style="width: 100%; font-size: 10px;">
                        <tr><td style="color:#64748b;">Issue Date:</td><td style="text-align:right; font-weight:bold;">{{ $quotation->issue_date?->format('F j, Y') }}</td></tr>
                        <tr><td style="color:#64748b;">Valid Until:</td><td style="text-align:right; font-weight:bold;">{{ $quotation->valid_until?->format('F j, Y') ?? '—' }}</td></tr>
                        <tr><td style="color:#64748b;">Revision:</td><td style="text-align:right; font-weight:bold;">Rev {{ $quotation->revision }}</td></tr>
                        <tr><td style="color:#64748b;">Currency:</td><td style="text-align:right; font-weight:bold;">{{ $currency }}</td></tr>
                    </table>
                </td>
            </tr>
        </table>

        <table class="items-table">
            <thead>
                <tr>
                    <th style="width: 5%;">#</th>
                    <th style="width: 43%;">Description</th>
                    <th class="num" style="width: 12%;">Qty</th>
                    <th style="width: 10%;">Unit</th>
                    <th class="num" style="width: 14%;">Unit Price</th>
                    <th class="num" style="width: 16%;">Total</th>
                </tr>
            </thead>
            <tbody>
                @foreach($quotation->items as $idx => $item)
                    <tr>
                        <td>{{ $idx + 1 }}</td>
                        <td>
                            <div style="font-weight: bold;">{{ $item->description }}</div>
                            <div class="item-meta">
                                @if($item->sku)SKU: {{ $item->sku }}@endif
                                @if($item->is_custom) · Custom item @endif
                                @if((float) $item->discount_amount > 0) · Discount: -{{ $currency }} {{ number_format((float) $item->discount_amount, 2) }}@endif
                                @if($item->tax_rate !== null && (float) $item->tax_rate > 0) · Tax: {{ number_format((float) $item->tax_rate, 2) }}%@endif
                            </div>
                        </td>
                        <td class="num">{{ rtrim(rtrim(number_format((float) $item->quantity, 2, '.', ','), '0'), '.') }}</td>
                        <td>{{ $item->unit_abbreviation ?: ($item->unit_name ?: 'Unit') }}</td>
                        <td class="num">{{ $currency }} {{ number_format((float) $item->unit_price, 2) }}</td>
                        <td class="num">{{ $currency }} {{ number_format((float) $item->total, 2) }}</td>
                    </tr>
                @endforeach
            </tbody>
        </table>

        <table class="totals-wrap">
            <tr>
                <td style="width: 55%; vertical-align: top;">
                    @if($quotation->notes)
                        <div class="notes-box">
                            <div class="section-label">Notes</div>
                            <div style="font-size: 10px; white-space: pre-line;">{{ $quotation->notes }}</div>
                        </div>
                    @endif
                </td>
                <td style="width: 45%; vertical-align: top;">
                    <table class="totals-table">
                        <tr>
                            <td class="label">Subtotal</td>
                            <td class="value">{{ $currency }} {{ number_format((float) $quotation->subtotal, 2) }}</td>
                        </tr>
                        @if((float) $quotation->discount_amount > 0)
                            <tr>
                                <td class="label">Discount</td>
                                <td class="value">-{{ $currency }} {{ number_format((float) $quotation->discount_amount, 2) }}</td>
                            </tr>
                        @endif
                        @if((float) $quotation->tax > 0)
                            <tr>
                                <td class="label">Tax</td>
                                <td class="value">{{ $currency }} {{ number_format((float) $quotation->tax, 2) }}</td>
                            </tr>
                        @endif
                        <tr class="grand">
                            <td>Total Quoted</td>
                            <td style="text-align: right;">{{ $currency }} {{ number_format((float) $quotation->total, 2) }}</td>
                        </tr>
                    </table>
                </td>
            </tr>
        </table>

        @if($quotation->terms)
            <div class="notes-box">
                <div class="section-label">Terms &amp; Validity</div>
                <div style="font-size: 10px; white-space: pre-line;">{{ $quotation->terms }}</div>
            </div>
        @endif

        <div class="footer">
            <p><strong>This is a quotation, not a tax invoice or proof of payment.</strong> Stock is not reserved or deducted until converted into a sales order.</p>
            <p>Generated by GRAVEL &middot; {{ $quotation->quotation_number }} &middot; Rev {{ $quotation->revision }}</p>
        </div>
    </div>
</body>
</html>
