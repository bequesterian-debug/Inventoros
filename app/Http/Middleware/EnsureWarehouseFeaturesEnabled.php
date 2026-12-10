<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

/**
 * Hides multi-warehouse operations in GRAVEL's single-location profile.
 *
 * The underlying warehouse row remains available to internal stock ledgers;
 * customer-facing warehouse administration and transfers are not exposed.
 */
final class EnsureWarehouseFeaturesEnabled
{
    public function handle(Request $request, Closure $next): Response
    {
        if (config('gravel.single_location')) {
            abort(404);
        }

        return $next($request);
    }
}
