<?php

declare(strict_types=1);

namespace App\Mcp\Tools;

use App\Domains\Sales\Enums\PaymentMethod;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Services\OrderPaymentService;
use App\Mcp\Support\UntrustedText;
use Illuminate\Contracts\JsonSchema\JsonSchema;
use Illuminate\Validation\Rule;
use Illuminate\Validation\ValidationException;
use Laravel\Mcp\Request;
use Laravel\Mcp\Response;
use Laravel\Mcp\Server\Tools\Annotations\IsDestructive;

#[IsDestructive]
class RecordPaymentTool extends McpTool
{
    protected string $name = 'record_payment';

    protected string $description = 'Record a payment received against a sales order. Partial payments are fine. Mobile money references are recorded for reconciliation but are not verified with the provider. A payment larger than the balance due is rejected unless allow_overpayment is true. Payments cannot be recorded against cancelled orders. Confirm the order, amount and method with the user first.';

    public function schema(JsonSchema $schema): array
    {
        return [
            'order_id' => $schema->integer()->required()->description('Order id.'),
            'amount' => $schema->number()->required()->description('Amount received, greater than zero.'),
            'method' => $schema->string()->enum(PaymentMethod::values())->required()->description('How it was paid.'),
            'reference' => $schema->string()->description('Transaction id or cheque number; required for mobile money.'),
            'paid_at' => $schema->string()->description('ISO date the money was received, default now.'),
            'notes' => $schema->string()->description('Notes.'),
            'allow_overpayment' => $schema->boolean()->description('Record it even if it exceeds the balance due (the order becomes overpaid). Default false.'),
            'allow_duplicate_reference' => $schema->boolean()->description('If a duplicate mobile money reference is reported, continue only after reviewing the matching payment records.'),
        ];
    }

    public function handle(Request $request): Response
    {
        // Agents copy tool output into write calls; never store the envelope.
        UntrustedText::stripArguments($request);

        $this->authorize(['record_payments']);

        $validated = $request->validate([
            'order_id' => ['required', 'integer'],
            'amount' => ['required', 'numeric', 'decimal:0,2', 'gt:0', 'max:99999999'],
            'method' => ['required', Rule::in(PaymentMethod::values())],
            'reference' => ['nullable', 'string', 'max:255', 'required_if:method,mobile_money'],
            'paid_at' => ['nullable', 'date'],
            'notes' => ['nullable', 'string', 'max:2000'],
            'allow_overpayment' => ['nullable', 'boolean'],
            'allow_duplicate_reference' => ['nullable', 'boolean'],
        ]);

        $order = $this->findInOrganization(Order::class, $validated['order_id'], 'Order');

        try {
            $payment = app(OrderPaymentService::class)->record($order, $this->user(), [
                'amount' => $validated['amount'],
                'method' => $validated['method'],
                'reference' => $validated['reference'] ?? null,
                'paid_at' => $validated['paid_at'] ?? null,
                'notes' => $validated['notes'] ?? null,
                'allow_overpayment' => (bool) ($validated['allow_overpayment'] ?? false),
                'allow_duplicate_reference' => (bool) ($validated['allow_duplicate_reference'] ?? false),
            ]);
        } catch (ValidationException $e) {
            return Response::error(collect($e->errors())->flatten()->first() ?? $e->getMessage());
        }

        $order->refresh();

        return $this->json([
            'message' => 'Payment recorded.',
            'payment' => [
                'id' => $payment->id,
                'amount' => $payment->amount,
                'method' => $payment->method->value,
                'reference' => $payment->reference,
                'paid_at' => $payment->paid_at?->toIso8601String(),
            ],
            'order' => [
                'id' => $order->id,
                'order_number' => $order->order_number,
                'total' => $order->total,
                'amount_paid' => $order->amount_paid,
                'balance_due' => $order->balanceDue(),
                'payment_status' => $order->payment_status->value,
            ],
        ]);
    }
}
