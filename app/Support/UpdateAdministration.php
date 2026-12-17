<?php

declare(strict_types=1);

namespace App\Support;

use App\Domains\Organizations\Models\User;
use App\Domains\Platform\Support\PluginAdministration;

/**
 * Updates and backups affect the entire installation. Use the same owner
 * organization as plugin administration, while retaining the updater's
 * existing base-admin and manage_organization requirements.
 */
final class UpdateAdministration
{
    public static function canManage(?User $user): bool
    {
        // The legacy update page and service install Inventoros packages. Keep
        // it hidden for both GRAVEL editions until the GRAVEL updater is ready.
        if (config('gravel.offline') || in_array(config('gravel.edition'), ['offline', 'network'], true)) {
            return false;
        }

        return $user !== null
            && $user->is_admin
            && $user->hasPermission('manage_organization')
            && PluginAdministration::isAdministratorOrganization($user);
    }
}
