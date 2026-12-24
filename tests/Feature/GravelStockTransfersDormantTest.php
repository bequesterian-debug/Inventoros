<?php

declare(strict_types=1);

namespace Tests\Feature;

use App\Mcp\Servers\InventorosServer;
use App\Mcp\Tools\DecideApprovalTool;
use App\Mcp\Tools\ListPendingApprovalsTool;
use App\Mcp\Tools\TransitionStockTransferTool;
use App\Models\Inventory\ProductLocationStock;
use App\Models\Inventory\StockTransfer;
use App\Models\Inventory\StockTransferItem;
use App\Models\Purchasing\PurchaseOrder;
use App\Services\ApprovalService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Mail;
use Illuminate\Support\Facades\Route;
use Inertia\Testing\AssertableInertia as Assert;
use Laravel\Sanctum\Sanctum;
use Tests\Feature\Warehouses\WarehouseAccessFixture;
use Tests\TestCase;

/**
 * Stock Transfers is dormant in GRAVEL single-business editions. The existing
 * stock_transfers feature flag is the single switch; hosted Inventoros keeps
 * the module and all existing transfer code and data stay in place.
 */
final class GravelStockTransfersDormantTest extends TestCase
{
    use RefreshDatabase;
    use WarehouseAccessFixture;

    protected function setUp(): void
    {
        parent::setUp();
        $this->setUpWarehouseAccess();
        Mail::fake();
    }

    private function setGravel(string $edition, bool $stockTransfers): void
    {
        config([
            'gravel.offline' => $edition === 'offline',
            'gravel.edition' => $edition,
            'gravel.features.stock_transfers' => $stockTransfers,
            'gravel.features.warehouses' => false,
        ]);
    }

    private function pendingApprovalTransfer(): StockTransfer
    {
        $transfer = $this->makeTransfer($this->locationA, $this->locationB, $this->productA);
        $transfer->forceFill([
            'approval_status' => StockTransfer::APPROVAL_PENDING,
            'approval_requested_by' => $this->restricted->id,
            'approval_requested_at' => now(),
        ])->save();

        return $transfer->fresh();
    }

    private function assertTransferUntouched(StockTransfer $transfer, int $transferCount = 1, int $itemCount = 1): void
    {
        $this->assertSame($transferCount, StockTransfer::withoutGlobalScopes()->count());
        $this->assertSame($itemCount, StockTransferItem::withoutGlobalScopes()->count());
        $fresh = StockTransfer::withoutGlobalScopes()->findOrFail($transfer->id);
        $this->assertSame($transfer->status, $fresh->status);
        $this->assertSame($transfer->approval_status, $fresh->approval_status);
        $this->assertSame(100, $this->productA->fresh()->stock);
        $this->assertSame(60, (int) ProductLocationStock::where('product_id', $this->productA->id)->where('location_id', $this->locationA->id)->value('quantity'));
        $this->assertSame(40, (int) ProductLocationStock::where('product_id', $this->productA->id)->where('location_id', $this->locationB->id)->value('quantity'));
    }

    /**
     * @return array<string, mixed>
     */
    private function transferPayload(): array
    {
        return [
            'from_location_id' => $this->locationA->id,
            'to_location_id' => $this->locationB->id,
            'items' => [['product_id' => $this->productA->id, 'quantity' => 5]],
        ];
    }

    private function gql(string $query, array $variables = []): \Illuminate\Testing\TestResponse
    {
        $this->app['auth']->forgetGuards();
        Sanctum::actingAs($this->admin);

        return $this->postJson('/graphql', ['query' => $query, 'variables' => $variables]);
    }

    private function asMcp(): \Laravel\Mcp\Server\Testing\PendingTestResponse
    {
        $this->app['auth']->forgetGuards();

        return InventorosServer::actingAs($this->admin);
    }

    public function test_gravel_stock_transfers_flag_defaults_to_false(): void
    {
        $this->assertFalse((bool) config('gravel.features.stock_transfers'));
    }

    public function test_gravel_web_stock_transfer_routes_are_blocked_in_both_editions(): void
    {
        $transfer = $this->makeTransfer($this->locationA, $this->locationB, $this->productA);
        $payload = $this->transferPayload();

        foreach (['offline', 'network'] as $edition) {
            $this->setGravel($edition, false);

            $this->actingAs($this->admin)->get(route('stock-transfers.index'))->assertNotFound();
            $this->actingAs($this->admin)->get(route('stock-transfers.create'))->assertNotFound();
            $this->actingAs($this->admin)->getJson(route('stock-transfers.source-stock', ['location_id' => $this->locationA->id]))->assertNotFound();
            $this->actingAs($this->admin)->post(route('stock-transfers.store'), $payload)->assertNotFound();
            $this->actingAs($this->admin)->get(route('stock-transfers.show', $transfer))->assertNotFound();
            $this->actingAs($this->admin)->put(route('stock-transfers.update', $transfer), ['status' => 'in_transit'])->assertNotFound();

            foreach (['prepare', 'ship', 'complete', 'cancel'] as $action) {
                $this->actingAs($this->admin)->post(route("stock-transfers.{$action}", $transfer))->assertNotFound();
            }
        }

        $this->assertTransferUntouched($transfer);
    }

    public function test_gravel_api_stock_transfer_routes_are_blocked_in_both_editions(): void
    {
        $transfer = $this->makeTransfer($this->locationA, $this->locationB, $this->productA);
        $payload = $this->transferPayload();

        foreach (['offline', 'network'] as $edition) {
            $this->setGravel($edition, false);
            $this->app['auth']->forgetGuards();
            Sanctum::actingAs($this->admin);

            $this->getJson('/api/v1/stock-transfers')->assertNotFound();
            $this->getJson("/api/v1/stock-transfers/{$transfer->id}")->assertNotFound();
            $this->postJson('/api/v1/stock-transfers', $payload)->assertNotFound();

            foreach (['prepare', 'ship', 'complete', 'cancel'] as $action) {
                $this->postJson("/api/v1/stock-transfers/{$transfer->id}/{$action}")->assertNotFound();
            }
        }

        $this->assertTransferUntouched($transfer);
    }

    public function test_stock_transfer_web_routes_use_the_stock_transfers_flag_not_warehouses(): void
    {
        $transfer = $this->makeTransfer($this->locationA, $this->locationB, $this->productA);

        $webRoutes = [
            'stock-transfers.index', 'stock-transfers.create', 'stock-transfers.source-stock',
            'stock-transfers.store', 'stock-transfers.show', 'stock-transfers.update',
            'stock-transfers.prepare', 'stock-transfers.ship', 'stock-transfers.complete',
            'stock-transfers.cancel',
        ];

        foreach ($webRoutes as $name) {
            $route = Route::getRoutes()->getByName($name);
            $this->assertNotNull($route, "Route {$name} is registered.");
            $middleware = $route->gatherMiddleware();
            $this->assertContains('gravel.feature:stock_transfers', $middleware, "{$name} uses the stock_transfers gate.");
            $this->assertContains('permission:transfer_stock', $middleware, "{$name} keeps its permission.");
            $this->assertNotContains('gravel.feature:warehouses', $middleware, "{$name} is independent of warehouses.");
        }

        $api = Route::getRoutes()->getByName('api.stock-transfers.index');
        $this->assertNotNull($api);
        $this->assertContains('gravel.feature:stock_transfers', $api->gatherMiddleware());
        $this->assertContains('api.permission:transfer_stock', $api->gatherMiddleware());

        // Even with warehouses enabled, the stock_transfers flag keeps it hidden.
        $this->setGravel('network', false);
        config(['gravel.features.warehouses' => true]);
        $this->actingAs($this->restricted)->get(route('stock-transfers.index'))->assertNotFound();

        // Turning only stock_transfers on restores web and API access.
        config(['gravel.features.stock_transfers' => true, 'gravel.features.warehouses' => false]);
        $this->actingAs($this->restricted)->get(route('stock-transfers.index'))
            ->assertOk()
            ->assertInertia(fn (Assert $page) => $page->component('StockTransfers/Index'));

        $this->app['auth']->forgetGuards();
        Sanctum::actingAs($this->restricted);
        $this->getJson('/api/v1/stock-transfers')->assertOk();
        $this->postJson("/api/v1/stock-transfers/{$transfer->id}/prepare")
            ->assertOk()
            ->assertJsonPath('data.status', 'prepared');
    }

    public function test_reactivation_restores_graphql_mcp_and_approvals_too(): void
    {
        $this->setGravel('network', true);

        $transfer = $this->makeTransfer($this->locationA, $this->locationB, $this->productA);
        $pending = $this->pendingApprovalTransfer();

        $this->gql('{ stockTransfers { id } }')
            ->assertJsonCount(2, 'data.stockTransfers');

        $this->asMcp()->tool(TransitionStockTransferTool::class, ['id' => $transfer->id, 'action' => 'cancel'])
            ->assertOk()
            ->assertSee('cancelled');

        $approvals = app(ApprovalService::class);
        $this->assertTrue($approvals->pendingFor($this->admin)->contains(
            fn (array $item): bool => $item['type'] === 'stock_transfer' && $item['id'] === $pending->id
        ));

        $this->actingAs($this->admin)
            ->post(route('approvals.approve', ['type' => 'stock_transfer', 'id' => $pending->id]))
            ->assertSessionHas('success');
        $this->assertSame('approved', $pending->fresh()->approval_status);
    }

    public function test_hosted_inventoros_keeps_stock_transfers_enabled(): void
    {
        $this->makeTransfer($this->locationA, $this->locationB, $this->productA);

        config([
            'gravel.offline' => false,
            'gravel.edition' => null,
            'gravel.features.stock_transfers' => false,
            'gravel.features.warehouses' => false,
        ]);

        $this->actingAs($this->restricted)->get(route('stock-transfers.index'))->assertOk();

        $this->app['auth']->forgetGuards();
        Sanctum::actingAs($this->restricted);
        $this->getJson('/api/v1/stock-transfers')->assertOk();
    }

    public function test_graphql_and_mcp_stock_transfer_actions_are_blocked_in_gravel(): void
    {
        $this->setGravel('network', false);
        $transfer = $this->makeTransfer($this->locationA, $this->locationB, $this->productA);

        $this->gql('{ stockTransfers { id } }')
            ->assertJsonPath('data.stockTransfers', null)
            ->assertJsonPath('errors.0.message', 'Stock transfers are not enabled.');

        $this->gql("{ stockTransfer(id: {$transfer->id}) { id } }")
            ->assertJsonPath('data.stockTransfer', null)
            ->assertJsonPath('errors.0.message', 'Stock transfers are not enabled.');

        $create = $this->gql(
            'mutation($items: [StockTransferItemInput!]!) { createStockTransfer(from_location_id: '.$this->locationA->id.', to_location_id: '.$this->locationB->id.', items: $items) { id } }',
            ['items' => [['product_id' => $this->productA->id, 'quantity' => 1]]]
        );
        $create->assertJsonPath('data.createStockTransfer', null)
            ->assertJsonPath('errors.0.message', 'Stock transfers are not enabled.');

        $this->gql("mutation { completeStockTransfer(id: {$transfer->id}) { id } }")
            ->assertJsonPath('data.completeStockTransfer', null)
            ->assertJsonPath('errors.0.message', 'Stock transfers are not enabled.');

        $this->gql("mutation { transitionStockTransfer(id: {$transfer->id}, action: \"prepare\") { id } }")
            ->assertJsonPath('data.transitionStockTransfer', null)
            ->assertJsonPath('errors.0.message', 'Stock transfers are not enabled.');

        $this->asMcp()->tool(TransitionStockTransferTool::class, ['id' => $transfer->id, 'action' => 'prepare'])
            ->assertHasErrors(['Stock transfers are not enabled.']);

        $this->assertTransferUntouched($transfer);
    }

    public function test_stock_transfer_approvals_are_hidden_and_blocked_when_dormant(): void
    {
        $this->setGravel('network', false);
        $transfer = $this->pendingApprovalTransfer();
        $approvals = app(ApprovalService::class);

        $this->assertCount(0, $approvals->pendingFor($this->admin));
        $this->assertSame(0, $approvals->pendingCountFor($this->admin));
        $this->assertCount(0, $approvals->requestedBy($this->restricted));

        $this->actingAs($this->admin)->get(route('approvals.index'))
            ->assertOk()
            ->assertInertia(fn (Assert $page) => $page->has('pending', 0)->where('pendingApprovalsCount', 0));

        $this->actingAs($this->admin)
            ->post(route('approvals.approve', ['type' => 'stock_transfer', 'id' => $transfer->id]))
            ->assertNotFound();
        $this->actingAs($this->admin)
            ->post(route('approvals.reject', ['type' => 'stock_transfer', 'id' => $transfer->id]), ['notes' => 'No'])
            ->assertNotFound();

        $this->app['auth']->forgetGuards();
        Sanctum::actingAs($this->admin);
        $this->getJson('/api/v1/approvals')->assertOk()->assertJsonCount(0, 'data');
        $this->postJson("/api/v1/approvals/stock_transfer/{$transfer->id}/approve")->assertNotFound();
        $this->postJson("/api/v1/approvals/stock_transfer/{$transfer->id}/reject", ['notes' => 'No'])->assertNotFound();

        $this->gql("mutation { decideApproval(type: \"stock_transfer\", id: {$transfer->id}, decision: \"approve\") { status } }")
            ->assertJsonPath('data.decideApproval', null);
        $this->assertSame('pending', $transfer->fresh()->approval_status);
        $this->gql("mutation { decideApproval(type: \"stock_transfer\", id: {$transfer->id}, decision: \"reject\", notes: \"No\") { status } }")
            ->assertJsonPath('data.decideApproval', null);

        $this->asMcp()->tool(DecideApprovalTool::class, [
            'type' => 'stock_transfer', 'id' => $transfer->id, 'decision' => 'approve',
        ])->assertHasErrors();
        $this->asMcp()->tool(DecideApprovalTool::class, [
            'type' => 'stock_transfer', 'id' => $transfer->id, 'decision' => 'reject', 'notes' => 'No',
        ])->assertHasErrors();
        $this->asMcp()->tool(ListPendingApprovalsTool::class, [])
            ->assertOk()
            ->assertSee('"count":0');

        // Other approval types are unaffected by the dormant stock-transfer gate.
        [$po] = $this->makeSentPurchaseOrder($this->productA);
        $po->forceFill([
            'status' => PurchaseOrder::STATUS_DRAFT,
            'approval_status' => PurchaseOrder::APPROVAL_PENDING,
            'approval_requested_by' => $this->restricted->id,
        ])->save();

        $this->assertTrue($approvals->pendingFor($this->admin->fresh())->contains(
            fn (array $item): bool => $item['type'] === 'purchase_order' && $item['id'] === $po->id
        ));

        $this->actingAs($this->admin)
            ->post(route('approvals.approve', ['type' => 'purchase_order', 'id' => $po->id]))
            ->assertSessionHas('success');
        $this->assertSame(PurchaseOrder::APPROVAL_APPROVED, $po->fresh()->approval_status);

        $this->assertTransferUntouched($transfer);
    }
}
