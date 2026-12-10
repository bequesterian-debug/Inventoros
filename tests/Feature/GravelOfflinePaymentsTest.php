<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Sales\Enums\PaymentMethod;
use App\Domains\Sales\Models\Order;
use App\Domains\Sales\Services\OrderPaymentService;
use App\Domains\Organizations\Models\User;
use Illuminate\Validation\ValidationException;
use Tests\TestCase;

final class GravelOfflinePaymentsTest extends TestCase
{
    public function test_m_pesa_is_available_as_a_manual_payment_method(): void
    {
        $this->assertSame('mpesa', PaymentMethod::MPESA->value);
        $this->assertSame('M-Pesa', PaymentMethod::MPESA->label());
        $this->assertContains('mpesa', PaymentMethod::values());
    }

    public function test_refunds_are_blocked_by_the_shared_payment_service_offline(): void
    {
        config(['gravel.offline' => true]);

        try {
            app(OrderPaymentService::class)->refund(new Order, new User, [
                'amount' => '10.00',
                'method' => PaymentMethod::CASH->value,
            ]);
            $this->fail('Refunds should be disabled in the initial GRAVEL release.');
        } catch (ValidationException $exception) {
            $this->assertStringContainsString('Refunds are not enabled', $exception->errors()['type'][0]);
        }
    }
}
