<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

/**
 * Hides and blocks modules excluded from the single-business GRAVEL edition.
 * Hosted Inventoros deployments are unaffected.
 */
final class EnsureGravelFeatureEnabled
{
    public function handle(Request $request, Closure $next, string $feature): Response
    {
        if (config('gravel.offline') && ! config("gravel.features.{$feature}", true)) {
            abort(404);
        }

        return $next($request);
    }
}
