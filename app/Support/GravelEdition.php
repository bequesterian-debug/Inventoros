<?php

declare(strict_types=1);

namespace App\Support;

/**
 * Identifies whether the current runtime is one of the GRAVEL single-business
 * editions (standalone offline SQLite or central network PostgreSQL).
 */
final class GravelEdition
{
    public static function current(): ?string
    {
        $edition = config('gravel.edition');
        if (in_array($edition, ['offline', 'network'], true)) {
            return $edition;
        }

        return config('gravel.offline') ? 'offline' : null;
    }

    public static function isGravel(): bool
    {
        return self::current() !== null;
    }

    public static function isOffline(): bool
    {
        return self::current() === 'offline';
    }

    public static function isNetwork(): bool
    {
        return self::current() === 'network';
    }

    public static function featureEnabled(string $feature): bool
    {
        if (! self::isGravel()) {
            return true;
        }

        // Offline single-location installs have no warehouse records to plan
        // against, so variant replenishment stays hidden there.
        if ($feature === 'variant_replenishment' && self::isOffline()) {
            return false;
        }

        return (bool) config("gravel.features.{$feature}", true);
    }
}
