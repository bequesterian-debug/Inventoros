<?php

declare(strict_types=1);

namespace App\Domains\Documents\Services;

use App\Domains\Currency\Services\ExchangeRateProviderRegistry;
use App\Domains\Currency\Support\Money;
use App\Domains\Purchasing\Models\PurchaseOrder;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Models\Quotation;
use App\Domains\Sales\Services\OrderInvoiceNumberService;
use Barryvdh\DomPDF\Facade\Pdf;
use Barryvdh\DomPDF\PDF as DomPdf;
use Illuminate\Support\Facades\Storage;
use RuntimeException;

/**
 * Builds the PDF documents the app hands out: purchase orders (for suppliers)
 * and order invoices (for customers). Shared by the download/preview routes
 * and by the mailables that attach the same PDF, so what a user downloads is
 * exactly what the recipient receives.
 */
class DocumentPdfService
{
    public function __construct(private readonly OrderInvoiceNumberService $invoiceNumbers) {}

    public function purchaseOrder(PurchaseOrder $purchaseOrder): DomPdf
    {
        return Pdf::loadView('pdf.purchase-order-invoice', $this->purchaseOrderViewData($purchaseOrder));
    }

    /**
     * The data the purchase order PDF renders.
     *
     * @return array<string, mixed>
     */
    public function purchaseOrderViewData(PurchaseOrder $purchaseOrder): array
    {
        $purchaseOrder->loadMissing(['items', 'organization', 'supplier']);

        return [
            'purchaseOrder' => $purchaseOrder,
            'organization' => $purchaseOrder->organization,
            'supplier' => $purchaseOrder->supplier,
            'generatedDate' => now()->format('F j, Y'),
            'exchangeRateSource' => self::exchangeRateSource($purchaseOrder),
            // Lines carry their own tax (by rate or as an amount): the lines
            // show net, tax and gross, and the totals list the tax per rate.
            'showLineTax' => $purchaseOrder->items->contains(fn ($item) => $item->tax_rate !== null || ! Money::isZero($item->tax)),
            'hasLineTaxRates' => $purchaseOrder->hasLineTaxRates(),
            'taxBreakdown' => $purchaseOrder->taxBreakdown(),
        ];
    }

    /**
     * Where the PO's exchange rate came from, for the PDF.
     */
    public static function exchangeRateSource(PurchaseOrder $purchaseOrder): string
    {
        $provider = app(ExchangeRateProviderRegistry::class)->nameFor($purchaseOrder->exchange_rate_provider);

        return match ($purchaseOrder->exchange_rate_source) {
            PurchaseOrder::RATE_SOURCE_MANUAL => 'Entered manually',
            PurchaseOrder::RATE_SOURCE_CONFIRMED => ($provider ?? 'Provider').' rate, confirmed manually',
            PurchaseOrder::RATE_SOURCE_FALLBACK => ($provider ?? 'Provider').' (fallback provider)',
            default => $provider ?? '',
        };
    }

    public function purchaseOrderFilename(PurchaseOrder $purchaseOrder): string
    {
        return $purchaseOrder->po_number.'.pdf';
    }

    /**
     * Render an order's invoice. The first time an invoice is generated for
     * an order it is assigned its invoice number, which it keeps from then on.
     *
     * The customer portal variant leaves payment references off: they are
     * staff-entered (transaction ids, cheque or bank references) and not
     * meant for the customer's self-service copy.
     *
     * $showPayments false leaves the payment rows, amount paid and balance
     * due off entirely: the staff copy for a user without view_payments.
     */
    public function orderInvoice(Order $order, bool $forCustomerPortal = false, bool $showPayments = true): DomPdf
    {
        // Issued plugin documents must not silently fall back to a different,
        // mutable invoice when their renderer is unavailable or deactivated.
        $provider = $order->metadata['invoice_document_provider'] ?? null;
        if (is_string($provider) && $provider !== '') {
            $document = apply_filters('order_invoice_document', null, $provider, $order, $forCustomerPortal);
            abort_unless(is_array($document) && isset($document['view'], $document['data']), 409,
                'The plugin used to issue this invoice must be active before it can be downloaded or emailed.');

            return Pdf::loadView($document['view'], $document['data']);
        }

        return Pdf::loadView('pdf.invoice', $this->orderInvoiceViewData($order, $forCustomerPortal, $showPayments));
    }

    /**
     * Render a GRAVEL-branded sales receipt PDF for an order.
     */
    public function orderReceipt(Order $order, bool $forCustomerPortal = false, bool $showPayments = true): DomPdf
    {
        return Pdf::loadView(
            'pdf.invoice',
            $this->orderInvoiceViewData($order, $forCustomerPortal, $showPayments, 'receipt'),
        );
    }

    /**
     * Persist the latest issued invoice or receipt privately on the local disk.
     * In the GRAVEL Windows profile this resolves beneath the external data
     * folder's Storage directory, which Backup-Gravel.ps1 already includes.
     *
     * @return string Relative path on the local disk.
     */
    public function archiveOrderInvoice(Order $order, DomPdf $pdf, string $folder = 'invoices'): string
    {
        $invoiceNumber = $this->invoiceNumbers->ensureAssigned($order);
        $contents = $pdf->output();
        if (! str_starts_with($contents, '%PDF')) {
            throw new RuntimeException('Generated document is not a valid PDF.');
        }

        // Content-addressed filenames preserve earlier snapshots if a
        // later payment changes the PDF while keeping duplicate downloads tidy.
        $digest = substr(hash('sha256', $contents), 0, 20);
        $directory = in_array($folder, ['invoices', 'receipts'], true) ? $folder : 'invoices';
        $path = sprintf('%s/%d/%s/%s.pdf', $directory, (int) $order->organization_id, $invoiceNumber, $digest);
        $disk = Storage::disk('local');

        if (! $disk->exists($path) && ! $disk->put($path, $contents)) {
            throw new RuntimeException("Unable to archive PDF document: {$path}");
        }

        if (! $disk->exists($path) || $disk->size($path) <= 0) {
            throw new RuntimeException("Archived PDF document verification failed: {$path}");
        }

        return $path;
    }

    /**
     * The data the invoice/receipt view renders: the order with its lines, the
     * payments and refunds that still stand (voided ones are left off the
     * customer's document), and the discount and balance figures.
     *
     * @return array<string, mixed>
     */
    public function orderInvoiceViewData(Order $order, bool $forCustomerPortal = false, bool $showPayments = true, string $documentType = 'invoice'): array
    {
        $this->invoiceNumbers->ensureAssigned($order);

        $order->loadMissing(['items', 'organization']);
        $isReceipt = $documentType === 'receipt';
        $isGravel = (bool) config('gravel.offline') || in_array(config('gravel.edition'), ['offline', 'network'], true);
        $timezone = $order->organization?->timezone ?: config('app.timezone', 'UTC');
        $generatedAt = now($timezone);

        return [
            'order' => $order,
            'organization' => $order->organization,
            'invoiceNumber' => $order->invoice_number,
            'documentType' => $isReceipt ? 'receipt' : 'invoice',
            'documentTitle' => $isReceipt ? 'RECEIPT' : 'INVOICE',
            'documentLabel' => $isReceipt ? 'Receipt' : 'Invoice',
            'isGravel' => $isGravel,
            'isWholesaleOrder' => ($order->pricing_mode ?? 'retail') === 'wholesale',
            'generatedDate' => $generatedAt->format('F j, Y'),
            'generatedDateTime' => $generatedAt->format('F j, Y H:i'),
            'lineDiscountTotal' => $order->lineDiscountTotal(),
            'orderDiscountAmount' => $order->orderDiscountAmount(),
            // Lines carry their own tax (by rate or as an amount): the lines
            // show net, tax and gross, and the totals list the tax per rate.
            'showLineTax' => $order->items->contains(fn ($item) => $item->tax_rate !== null || ! Money::isZero($item->tax)),
            'hasLineTaxRates' => $order->hasLineTaxRates(),
            'taxBreakdown' => $order->taxBreakdown(),
            'payments' => $showPayments
                ? $order->payments()->withoutGlobalScopes()->active()->orderBy('paid_at')->orderBy('id')->get()
                : collect(),
            'balanceDue' => $order->balanceDue(),
            'showPaymentReferences' => $showPayments && ! $forCustomerPortal,
            'showPaymentPosition' => $showPayments,
        ];
    }

    public function orderInvoiceFilename(Order $order): string
    {
        $this->invoiceNumbers->ensureAssigned($order);

        return $order->invoice_number.'.pdf';
    }

    public function orderReceiptFilename(Order $order): string
    {
        $this->invoiceNumbers->ensureAssigned($order);

        return 'RECEIPT-'.$order->invoice_number.'.pdf';
    }

    /**
     * Render a GRAVEL-branded A4 quotation PDF.
     *
     * Issued quotations strictly render from their frozen business_profile_snapshot
     * and frozen logo copy so later organization/catalogue edits never alter history.
     */
    public function quotationPdf(Quotation $quotation): DomPdf
    {
        $quotation->loadMissing(['items', 'organization']);

        $profile = is_array($quotation->business_profile_snapshot) && $quotation->business_profile_snapshot !== []
            ? $quotation->business_profile_snapshot
            : [
                'name' => $quotation->organization?->name,
                'email' => $quotation->organization?->email,
                'phone' => $quotation->organization?->phone,
                'address' => $quotation->organization?->address,
                'city' => $quotation->organization?->city,
                'state' => $quotation->organization?->state,
                'zip' => $quotation->organization?->zip,
                'country' => $quotation->organization?->country,
                'tax_id' => $quotation->organization?->tax_id,
                'currency' => $quotation->currency ?: ($quotation->organization?->currency ?? 'KES'),
            ];

        $logoDataUri = $this->resolveQuotationLogoDataUri($quotation, $profile);

        return Pdf::loadView('pdf.quotation', [
            'quotation' => $quotation,
            'organization' => $quotation->organization,
            'profile' => $profile,
            'logoDataUri' => $logoDataUri,
        ])->setPaper('a4', 'portrait');
    }

    public function archiveQuotation(Quotation $quotation, DomPdf $pdf): string
    {
        $contents = $pdf->output();
        if (! str_starts_with($contents, '%PDF')) {
            throw new RuntimeException('Generated quotation document is not a valid PDF.');
        }

        $digest = substr(hash('sha256', $contents), 0, 20);
        $path = sprintf('quotations/%d/%s/%s.pdf', (int) $quotation->organization_id, $quotation->quotation_number, $digest);
        $disk = Storage::disk('local');

        if (! $disk->exists($path) && ! $disk->put($path, $contents)) {
            throw new RuntimeException("Unable to archive quotation PDF: {$path}");
        }
        if (! $disk->exists($path) || $disk->size($path) <= 0) {
            throw new RuntimeException("Archived quotation PDF verification failed: {$path}");
        }

        return $path;
    }

    public function quotationFilename(Quotation $quotation): string
    {
        return 'QUOTATION-'.$quotation->quotation_number.'.pdf';
    }

    /**
     * @param  array<string, mixed>  $profile
     */
    private function resolveQuotationLogoDataUri(Quotation $quotation, array $profile): ?string
    {
        $snapshotPath = $profile['logo_snapshot_path'] ?? null;
        if (is_string($snapshotPath) && $snapshotPath !== '') {
            $localDisk = Storage::disk('local');
            if ($localDisk->exists($snapshotPath)) {
                $bytes = $localDisk->get($snapshotPath);
                $ext = strtolower(pathinfo($snapshotPath, PATHINFO_EXTENSION)) ?: 'png';
                $mime = match ($ext) {
                    'jpg', 'jpeg' => 'image/jpeg',
                    'webp' => 'image/webp',
                    default => 'image/png',
                };

                return 'data:'.$mime.';base64,'.base64_encode((string) $bytes);
            }
        }

        $org = $quotation->organization;
        if ($org && $org->logo_path && empty($quotation->business_profile_snapshot)) {
            $disk = Storage::disk($org->logo_disk ?? 'local');
            if ($disk->exists($org->logo_path)) {
                $bytes = $disk->get($org->logo_path);
                $ext = strtolower(pathinfo($org->logo_path, PATHINFO_EXTENSION)) ?: 'png';
                $mime = match ($ext) {
                    'jpg', 'jpeg' => 'image/jpeg',
                    'webp' => 'image/webp',
                    default => 'image/png',
                };

                return 'data:'.$mime.';base64,'.base64_encode((string) $bytes);
            }
        }

        $fallbackPath = public_path('images/brand/gravel-icon.png');
        if (is_file($fallbackPath)) {
            return 'data:image/png;base64,'.base64_encode((string) file_get_contents($fallbackPath));
        }

        return null;
    }
}
