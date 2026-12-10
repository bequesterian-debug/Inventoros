<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Console\Commands\UpdateCommand;
use App\Domains\Currency\Services\ExchangeRateException;
use App\Domains\Currency\Services\ExchangeRateService;
use App\Domains\Currency\Services\Providers\FrankfurterProvider;
use App\Domains\Platform\Services\Marketplace\MarketplaceClient;
use App\Domains\Platform\Services\Marketplace\MarketplaceException;
use Carbon\CarbonImmutable;
use Tests\TestCase;

final class GravelOfflineNetworkPolicyTest extends TestCase
{
    public function test_marketplace_client_refuses_network_access_in_offline_profile(): void
    {
        config(['gravel.offline' => true]);

        try {
            app(MarketplaceClient::class)->origin();
            $this->fail('Marketplace access should be disabled in offline mode.');
        } catch (MarketplaceException $exception) {
            $this->assertStringContainsString('offline edition', $exception->getMessage());
        }
    }

    public function test_online_update_check_is_blocked_but_offline_commands_remain_available(): void
    {
        config(['gravel.offline' => true]);

        $this->artisan('app:update --check')
            ->expectsOutput('The standard updater is disabled in the GRAVEL offline edition. Use the GRAVEL Windows backup and verified offline-package procedures instead.')
            ->assertExitCode(UpdateCommand::FAILURE);
    }

    public function test_external_exchange_rate_fetch_is_blocked_in_offline_profile(): void
    {
        config(['gravel.offline' => true]);

        try {
            app(ExchangeRateService::class)->fetchAndStore(
                new FrankfurterProvider,
                'USD',
                ['KES'],
                null,
                [],
                null,
                CarbonImmutable::now(),
            );
            $this->fail('External exchange-rate fetches should be disabled in offline mode.');
        } catch (ExchangeRateException $exception) {
            $this->assertSame(ExchangeRateException::UNAVAILABLE, $exception->reason);
        }
    }
}
