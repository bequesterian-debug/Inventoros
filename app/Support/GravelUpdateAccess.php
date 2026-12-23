<?php

declare(strict_types=1);

namespace App\Support;

use App\Domains\Organizations\Models\User;
use App\Domains\Platform\Support\PluginAdministration;

/**
 * Update management rights for GRAVEL editions.
 *
 * Network Edition: owner/administrator of the installation organization.
 * Offline Edition: the local administrator of the single business.
 * The Inventoros/cPanel updater stays blocked by UpdateAdministration.
 */
final class GravelUpdateAccess
{
    public static function canManage(?User $user): bool
    {
        if (! GravelEdition::isGravel() || $user === null) {
            return false;
        }

        return $user->is_admin
            && $user->hasPermission('manage_organization')
            && PluginAdministration::isAdministratorOrganization($user);
    }
}
