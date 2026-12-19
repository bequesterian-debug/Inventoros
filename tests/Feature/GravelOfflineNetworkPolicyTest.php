<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Console\Commands\UpdateCommand;
use App\Domains\Currency\Services\ExchangeRateException;
use App\Domains\Currency\Services\ExchangeRateService;
use App\Domains\Currency\Services\Providers\FrankfurterProvider;
use App\Domains\Fulfillment\Exceptions\ShippingException;
use App\Domains\Fulfillment\Services\CarrierManager;
use App\Domains\Fulfillment\Services\Carriers\EasyPostCarrier;
use App\Domains\Fulfillment\Services\Carriers\ManualCarrier;
use App\Domains\Notifications\Services\WebhookService;
use App\Domains\Platform\Services\FileStorageService;
use App\Domains\Organizations\Services\OrganizationMailer;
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

    public function test_standard_updater_is_blocked_offline(): void
    {
        config(['gravel.offline' => true]);

        $this->artisan('app:update --check')
            ->expectsOutput('The Inventoros updater is disabled for GRAVEL. GRAVEL updates remain unavailable until its official signed release feed and Windows apply/rollback workflow are configured.')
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

    public function test_organization_email_uses_the_local_system_mailer_offline(): void
    {
        config(['gravel.offline' => true]);

        $this->assertNull(OrganizationMailer::for(1));
    }

    public function test_webhook_dispatch_is_suppressed_before_looking_up_endpoints_offline(): void
    {
        config(['gravel.offline' => true]);

        // This must return without touching the webhook table or queue.
        WebhookService::dispatch('order.created', ['order_id' => 1], 1);

        $this->expectNotToPerformAssertions();
    }

    public function test_file_storage_is_forced_to_local_disks_offline(): void
    {
        config(['gravel.offline' => true]);

        $storage = app(FileStorageService::class);

        $this->assertSame('public', $storage->uploadsDisk('public'));
        $this->assertSame('local', $storage->uploadsDisk());
        $this->assertSame([
            'products' => 'public',
            'logos' => 'local',
            'labels' => 'local',
            'imports' => 'local',
            'exports' => 'local',
        ], $storage->purposes());

        $this->expectException(\RuntimeException::class);
        $storage->check('s3');
    }

    public function test_only_manual_shipping_is_available_offline(): void
    {
        config(['gravel.offline' => true]);

        $carriers = app(CarrierManager::class);

        $this->assertSame([ManualCarrier::KEY], $carriers->available(1));
        $this->assertInstanceOf(ManualCarrier::class, $carriers->for(ManualCarrier::KEY, 1));

        $this->expectException(ShippingException::class);
        $carriers->for(EasyPostCarrier::KEY, 1);
    }
}
