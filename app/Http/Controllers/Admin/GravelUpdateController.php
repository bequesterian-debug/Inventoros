<?php

declare(strict_types=1);

namespace App\Http\Controllers\Admin;

use App\Http\Controllers\Controller;
use App\Services\GravelUpdate\GravelUpdateService;
use App\Support\GravelEdition;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Inertia\Inertia;
use Inertia\Response;

/**
 * GRAVEL update status screen. It can check, download, verify, and import a
 * package. It never installs an update.
 */
final class GravelUpdateController extends Controller
{
    public function __construct(private readonly GravelUpdateService $updates)
    {
        abort_unless(GravelEdition::isGravel(), 404);
    }

    public function index(): Response
    {
        return Inertia::render('Admin/GravelUpdate/Index', [
            'status' => $this->updates->status(),
        ]);
    }

    public function status(): JsonResponse
    {
        return response()->json(['success' => true, ...$this->updates->status()]);
    }

    public function check(): JsonResponse
    {
        try {
            $result = $this->updates->checkForUpdates();
        } catch (\Throwable $e) {
            return response()->json([
                'success' => false,
                'message' => $e->getMessage(),
                'status' => $this->updates->status(),
            ], 422);
        }

        return response()->json([
            'success' => $result['error'] === null,
            'check' => $result,
            'status' => $this->updates->status(),
        ]);
    }

    public function download(): JsonResponse
    {
        set_time_limit(0);

        try {
            $result = $this->updates->downloadAvailable();
        } catch (\Throwable $e) {
            return response()->json([
                'success' => false,
                'message' => $e->getMessage(),
                'status' => $this->updates->status(),
            ], 422);
        }

        return response()->json([
            'success' => true,
            'prepared' => $result['prepared'],
            'status' => $this->updates->status(),
        ]);
    }

    public function importLocal(Request $request): JsonResponse
    {
        $validated = $request->validate([
            'folder' => ['required', 'string', 'max:1024'],
        ]);

        if (! GravelEdition::isOffline()) {
            return response()->json([
                'success' => false,
                'message' => 'Local package import is only available in the Offline Edition.',
            ], 403);
        }

        try {
            $result = $this->updates->importLocalFolder($validated['folder']);
        } catch (\Throwable $e) {
            return response()->json([
                'success' => false,
                'message' => $e->getMessage(),
                'status' => $this->updates->status(),
            ], 422);
        }

        return response()->json([
            'success' => true,
            'prepared' => $result['prepared'],
            'status' => $this->updates->status(),
        ]);
    }
}
