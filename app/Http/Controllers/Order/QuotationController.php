<?php

declare(strict_types=1);

namespace App\Http\Controllers\Order;

use App\Domains\Catalog\Models\Product;
use App\Domains\Documents\Services\DocumentPdfService;
use App\Domains\Organizations\Enums\Permission;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Support\OrganizationCalendar;
use App\Domains\Platform\Exceptions\InvalidStateException;
use App\Domains\Sales\Enums\QuotationStatus;
use App\Domains\Sales\Models\Customer;
use App\Domains\Sales\Models\Quotation;
use App\Domains\Sales\Services\QuotationService;
use App\Http\Controllers\Controller;
use Illuminate\Http\RedirectResponse;
use Illuminate\Http\Request;
use Illuminate\Http\Response as HttpResponse;
use Illuminate\Support\Facades\Storage;
use Inertia\Inertia;
use Inertia\Response;

final class QuotationController extends Controller
{
    public function __construct(
        private readonly QuotationService $quotations,
        private readonly DocumentPdfService $pdfs,
    ) {}

    public function index(Request $request): Response
    {
        $organizationId = (int) $request->user()->organization_id;
        $search = trim((string) $request->input('search', ''));
        $status = trim((string) $request->input('status', ''));

        $query = Quotation::query()
            ->where('organization_id', $organizationId)
            ->with(['convertedOrder:id,order_number,status,payment_status,total,amount_paid'])
            ->when($search !== '', function ($q) use ($search): void {
                $like = '%'.$search.'%';
                $q->where(function ($inner) use ($like): void {
                    $inner->where('quotation_number', 'like', $like)
                        ->orWhere('legacy_reference', 'like', $like)
                        ->orWhere('customer_name', 'like', $like)
                        ->orWhere('customer_phone', 'like', $like);
                });
            })
            ->when($status !== '' && QuotationStatus::tryFrom($status) !== null, function ($q) use ($status): void {
                $q->where('status', $status);
            })
            ->orderByDesc('issue_date')
            ->orderByDesc('id');

        $quotations = $query->paginate(20)->withQueryString();

        return Inertia::render('Quotations/Index', [
            'quotations' => $quotations,
            'filters' => [
                'search' => $search,
                'status' => $status,
            ],
            'statuses' => collect(QuotationStatus::cases())->map(fn (QuotationStatus $s) => [
                'value' => $s->value,
                'label' => $s->label(),
            ])->all(),
            'can' => [
                'create' => $request->user()->hasPermission(Permission::CREATE_QUOTATIONS),
                'edit' => $request->user()->hasPermission(Permission::EDIT_QUOTATIONS),
                'convert' => $request->user()->hasPermission(Permission::CONVERT_QUOTATIONS),
                'delete' => $request->user()->hasPermission(Permission::DELETE_QUOTATIONS),
            ],
        ]);
    }

    public function create(Request $request): Response
    {
        $organizationId = (int) $request->user()->organization_id;
        $issueDate = OrganizationCalendar::today($request->user()->organization);

        return Inertia::render('Quotations/Create', [
            'products' => $this->formProducts($organizationId),
            'customers' => $this->formCustomers($organizationId),
            'currency' => Organization::currencyFor($organizationId),
            'defaultValidUntil' => $issueDate->addDays(14)->toDateString(),
            'defaultIssueDate' => $issueDate->toDateString(),
        ]);
    }

    public function store(Request $request): RedirectResponse
    {
        $validated = $this->validateQuotationPayload($request);
        $quotation = $this->quotations->create($validated, $request->user());

        return redirect()
            ->route('quotations.show', $quotation)
            ->with('success', __('Quotation :number created.', ['number' => $quotation->quotation_number]));
    }

    public function show(Request $request, Quotation $quotation): Response
    {
        $this->authorizeOrg($request, $quotation);
        $quotation->load(['items', 'customer', 'convertedOrder', 'creator', 'converter']);

        return Inertia::render('Quotations/Show', [
            'quotation' => $quotation,
            'can' => [
                'edit' => $request->user()->hasPermission(Permission::EDIT_QUOTATIONS),
                'create' => $request->user()->hasPermission(Permission::CREATE_QUOTATIONS),
                'convert' => $request->user()->hasPermission(Permission::CONVERT_QUOTATIONS),
                'delete' => $request->user()->hasPermission(Permission::DELETE_QUOTATIONS),
                'viewOrders' => $request->user()->hasPermission(Permission::VIEW_ORDERS),
            ],
        ]);
    }

    public function edit(Request $request, Quotation $quotation): Response|RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        if (! $quotation->status->isEditable()) {
            return redirect()
                ->route('quotations.show', $quotation)
                ->with('error', __('Only draft quotations can be edited.'));
        }

        $organizationId = (int) $request->user()->organization_id;
        $quotation->load(['items']);

        return Inertia::render('Quotations/Edit', [
            'quotation' => $quotation,
            'products' => $this->formProducts($organizationId),
            'customers' => $this->formCustomers($organizationId),
            'currency' => $quotation->currency ?: Organization::currencyFor($organizationId),
        ]);
    }

    public function update(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        $validated = $this->validateQuotationPayload($request);

        try {
            $updated = $this->quotations->updateDraft($quotation, $validated, $request->user());
        } catch (InvalidStateException $e) {
            return back()->with('error', $e->getMessage());
        }

        return redirect()
            ->route('quotations.show', $updated)
            ->with('success', __('Quotation :number updated.', ['number' => $updated->quotation_number]));
    }

    public function issue(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        $reissue = $quotation->status === QuotationStatus::ISSUED;

        try {
            $issued = $this->quotations->issue($quotation, $request->user(), $reissue);
        } catch (InvalidStateException $e) {
            return back()->with('error', $e->getMessage());
        }

        return redirect()
            ->route('quotations.show', $issued)
            ->with('success', $reissue
                ? __('Quotation :number reissued (Rev :revision).', ['number' => $issued->quotation_number, 'revision' => $issued->revision])
                : __('Quotation :number issued and archived.', ['number' => $issued->quotation_number]));
    }

    public function accept(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        try {
            $this->quotations->markAccepted($quotation, $request->user());
        } catch (InvalidStateException $e) {
            return back()->with('error', $e->getMessage());
        }

        return back()->with('success', __('Quotation marked as accepted.'));
    }

    public function reject(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        $reason = $request->input('reason');
        try {
            $this->quotations->reject($quotation, $request->user(), is_string($reason) ? $reason : null);
        } catch (InvalidStateException $e) {
            return back()->with('error', $e->getMessage());
        }

        return back()->with('success', __('Quotation marked as rejected.'));
    }

    public function cancel(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        $reason = $request->input('reason');
        try {
            $this->quotations->cancel($quotation, $request->user(), is_string($reason) ? $reason : null);
        } catch (InvalidStateException $e) {
            return back()->with('error', $e->getMessage());
        }

        return back()->with('success', __('Quotation cancelled.'));
    }

    public function duplicate(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        $copy = $this->quotations->duplicate($quotation, $request->user());

        return redirect()
            ->route('quotations.edit', $copy)
            ->with('success', __('Duplicated into new draft :number.', ['number' => $copy->quotation_number]));
    }

    public function convert(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);

        try {
            $order = $this->quotations->convertToOrder($quotation, $request->user());
        } catch (InvalidStateException $e) {
            return back()->with('error', $e->getMessage());
        }

        return redirect()
            ->route('orders.show', $order)
            ->with('success', __('Quotation :number converted to unpaid order :order.', ['number' => $quotation->quotation_number, 'order' => $order->order_number]));
    }

    public function destroy(Request $request, Quotation $quotation): RedirectResponse
    {
        $this->authorizeOrg($request, $quotation);
        if ($quotation->status === QuotationStatus::CONVERTED || $quotation->converted_order_id !== null) {
            return back()->with('error', __('Converted quotations cannot be deleted because they are linked to a sales order.'));
        }

        $quotation->delete();

        return redirect()
            ->route('quotations.index')
            ->with('success', __('Quotation :number deleted.', ['number' => $quotation->quotation_number]));
    }

    public function downloadPdf(Request $request, Quotation $quotation): HttpResponse
    {
        return $this->serveQuotationPdf($request, $quotation, download: true);
    }

    public function previewPdf(Request $request, Quotation $quotation): HttpResponse
    {
        return $this->serveQuotationPdf($request, $quotation, download: false);
    }

    private function serveQuotationPdf(Request $request, Quotation $quotation, bool $download): HttpResponse
    {
        $this->authorizeOrg($request, $quotation);
        $filename = $this->pdfs->quotationFilename($quotation);
        $disposition = $download ? 'attachment' : 'inline';

        // Serve the immutable archived PDF when the quotation has been issued.
        if ($quotation->latest_pdf_path && Storage::disk('local')->exists($quotation->latest_pdf_path)) {
            $bytes = (string) Storage::disk('local')->get($quotation->latest_pdf_path);

            return response($bytes, 200, [
                'Content-Type' => 'application/pdf',
                'Content-Disposition' => "{$disposition}; filename=\"{$filename}\"",
                'X-Content-Type-Options' => 'nosniff',
            ]);
        }

        $pdf = $this->pdfs->quotationPdf($quotation);

        return response($pdf->output(), 200, [
            'Content-Type' => 'application/pdf',
            'Content-Disposition' => "{$disposition}; filename=\"{$filename}\"",
            'X-Content-Type-Options' => 'nosniff',
        ]);
    }

    /**
     * @return array<string, mixed>
     */
    private function validateQuotationPayload(Request $request): array
    {
        return $request->validate([
            'customer_id' => 'nullable|integer',
            'customer_name' => 'nullable|string|max:255',
            'customer_email' => 'nullable|email|max:255',
            'customer_phone' => 'nullable|string|max:80',
            'customer_address' => 'nullable|string|max:1000',
            'customer_tax_id' => 'nullable|string|max:80',
            'pricing_mode' => 'nullable|in:retail,wholesale',
            'issue_date' => 'nullable|date',
            'valid_until' => 'nullable|date',
            'discount_type' => 'nullable|in:fixed,percent',
            'discount_value' => 'nullable|numeric|min:0',
            'notes' => 'nullable|string|max:5000',
            'terms' => 'nullable|string|max:5000',
            'items' => 'required|array|min:1',
            'items.*.product_id' => 'nullable|integer',
            'items.*.product_unit_id' => 'nullable|integer',
            'items.*.is_custom' => 'nullable|boolean',
            'items.*.sku' => 'nullable|string|max:100',
            'items.*.description' => 'nullable|string|max:500',
            'items.*.unit_name' => 'nullable|string|max:80',
            'items.*.unit_abbreviation' => 'nullable|string|max:24',
            'items.*.quantity' => 'required|numeric|gt:0',
            'items.*.unit_price' => 'nullable|numeric|min:0',
            'items.*.pricing_mode' => 'nullable|in:retail,wholesale',
            'items.*.discount_type' => 'nullable|in:fixed,percent',
            'items.*.discount_value' => 'nullable|numeric|min:0',
            'items.*.tax_rate' => 'nullable|numeric|min:0|max:100',
        ]);
    }

    /**
     * @return array<int, array<string, mixed>>
     */
    private function formProducts(int $organizationId): array
    {
        return Product::query()
            ->where('organization_id', $organizationId)
            ->where('is_active', true)
            ->with(['units' => fn ($q) => $q->where('is_active', true)->orderBy('position')])
            ->orderBy('name')
            ->get(['id', 'sku', 'name', 'price', 'wholesale_price', 'stock', 'allow_fractional_sales', 'currency'])
            ->map(static fn (Product $p): array => [
                'id' => $p->id,
                'sku' => $p->sku,
                'name' => $p->name,
                'price' => (string) $p->price,
                'wholesale_price' => $p->wholesale_price !== null ? (string) $p->wholesale_price : null,
                'stock' => (string) $p->stock,
                'allow_fractional_sales' => (bool) $p->allow_fractional_sales,
                'currency' => $p->currency,
                'units' => $p->units->map(static fn ($u): array => [
                    'id' => $u->id,
                    'name' => $u->name,
                    'abbreviation' => $u->abbreviation,
                    'conversion_factor' => (string) $u->conversion_factor,
                    'price' => $u->price !== null ? (string) $u->price : null,
                    'wholesale_price' => $u->wholesale_price !== null ? (string) $u->wholesale_price : null,
                ])->values()->all(),
            ])->all();
    }

    /**
     * @return array<int, array<string, mixed>>
     */
    private function formCustomers(int $organizationId): array
    {
        return Customer::query()
            ->where('organization_id', $organizationId)
            ->where('is_active', true)
            ->orderBy('name')
            ->get(['id', 'name', 'email', 'phone', 'billing_address', 'tax_id'])
            ->toArray();
    }

    private function authorizeOrg(Request $request, Quotation $quotation): void
    {
        abort_unless((int) $quotation->organization_id === (int) $request->user()->organization_id, 404);
    }
}
