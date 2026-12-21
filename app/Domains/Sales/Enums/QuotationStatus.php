<?php

declare(strict_types=1);

namespace App\Domains\Sales\Enums;

enum QuotationStatus: string
{
    case DRAFT = 'draft';
    case ISSUED = 'issued';
    case ACCEPTED = 'accepted';
    case REJECTED = 'rejected';
    case EXPIRED = 'expired';
    case CANCELLED = 'cancelled';
    case CONVERTED = 'converted';

    public function label(): string
    {
        return match ($this) {
            self::DRAFT => 'Draft',
            self::ISSUED => 'Issued',
            self::ACCEPTED => 'Accepted',
            self::REJECTED => 'Rejected',
            self::EXPIRED => 'Expired',
            self::CANCELLED => 'Cancelled',
            self::CONVERTED => 'Converted to order',
        };
    }

    public function isEditable(): bool
    {
        return $this === self::DRAFT;
    }

    public function isConvertible(): bool
    {
        return in_array($this, [self::DRAFT, self::ISSUED, self::ACCEPTED], true);
    }

    public function isIssuable(): bool
    {
        return in_array($this, [self::DRAFT, self::ISSUED], true);
    }

    public function isTerminal(): bool
    {
        return in_array($this, [self::REJECTED, self::EXPIRED, self::CANCELLED, self::CONVERTED], true);
    }
}
