<?php

declare(strict_types=1);

namespace App\Http\Middleware;

use App\Support\GravelEdition;
use App\Support\GravelUpdateAccess;
use Closure;
use Illuminate\Http\Request;
use Symfony\Component\HttpFoundation\Response;

final class EnsureGravelUpdateAdministrator
{
    public function handle(Request $request, Closure $next): Response
    {
        abort_unless(GravelEdition::isGravel(), 404);
        abort_unless(
            GravelUpdateAccess::canManage($request->user()),
            403,
            'Only the owner or an administrator of the installation can manage GRAVEL updates.',
        );

        return $next($request);
    }
}
