<?php

declare(strict_types=1);

namespace App\\Domains\\Stock\\Casts;

use Illuminate\\Contracts\\Database\\Eloquent\\CastsAttributes;
use Illuminate\\Database\\Eloquent\\Model;

/**
 * Preserve integer values for ordinary stock while supporting two-decimal
 * quantities for products that explicitly allow fractional sales.
 */
final class Quantity implements CastsAttributes
{
    public static function normalize(mixed $value): int|float|null
    {
        if ($value === null || ! is_numeric($value)) {
            return $value === null ? null : null;
        }

        $number = round((float) $value, 2);

        return abs($number - round($number)) < 0.0000001
            ? (int) round($number)
            : $number;
    }

    public function get(Model $model, string $key, mixed $value, array $attributes): int|float|null
    {
        return self::normalize($value);
    }

    public function set(Model $model, string $key, mixed $value, array $attributes): mixed
    {
        return is_numeric($value) ? round((float) $value, 2) : $value;
    }
}
