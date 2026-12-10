<?php

declare(strict_types=1);

namespace Tests\Feature;

use Illuminate\Console\Command;
use Tests\TestCase;

class UpdateCommandOfflineTest extends TestCase
{
    public function test_offline_gravel_install_does_not_query_upstream_for_updates(): void
    {
        config([
            'gravel.local_mode' => true,
            'gravel.update_repository' => null,
        ]);

        $this->artisan('app:update --check')
            ->expectsOutput('No signed GRAVEL update channel is configured for this offline installation.')
            ->assertExitCode(Command::FAILURE);
    }

    public function test_offline_gravel_install_does_not_perform_an_upstream_update(): void
    {
        config([
            'gravel.local_mode' => true,
            'gravel.update_repository' => null,
        ]);

        $this->artisan('app:update')
            ->expectsOutput('No signed GRAVEL update channel is configured for this offline installation.')
            ->assertExitCode(Command::FAILURE);
    }
}
