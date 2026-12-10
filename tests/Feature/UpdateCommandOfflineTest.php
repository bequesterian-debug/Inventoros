<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\User;
use App\Http\Controllers\Admin\UpdateController;
use App\Services\UpdateService;
use Illuminate\Console\Command;
use Illuminate\Http\Request;
use Inertia\Response;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

class UpdateCommandOfflineTest extends TestCase
{
    use RefreshDatabase;

    public function test_offline_update_page_does_not_request_a_github_release(): void
    {
        config([
            'gravel.local_mode' => true,
            'gravel.update_repository' => null,
        ]);

        $organization = Organization::factory()->create();
        $admin = User::factory()->create([
            'organization_id' => $organization->id,
            'role' => 'admin',
        ]);

        $updateService = $this->mock(UpdateService::class);
        $updateService->shouldReceive('getCurrentVersion')->once()->andReturn('0.1.0');
        $updateService->shouldReceive('listBackups')->once()->andReturn([]);
        $updateService->shouldNotReceive('getLatestRelease');
        $updateService->shouldNotReceive('isUpdateAvailable');

        $request = Request::create('/admin/update');
        $request->setUserResolver(fn () => $admin);

        $response = (new UpdateController($updateService))->index($request);

        $this->assertInstanceOf(Response::class, $response);
    }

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
