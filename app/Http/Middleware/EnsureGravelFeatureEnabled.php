<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use App\Support\GravelEdition;
use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

/**
 * Hides and blocks modules excluded from single-business GRAVEL editions
 * (both standalone offline SQLite and central network PostgreSQL).
 * Hosted Inventoros deployments are unaffected.
 */
final class EnsureGravelFeatureEnabled
{
    public function handle(Request $request, Closure $next, string $feature): Response
    {
        if (! GravelEdition::featureEnabled($feature)) {
            abort(404);
        }

        return $next($request);
    }
}
