<?php

declare(strict_types=1);

namespace App\Domains\Organizations\Support;

use App\Domains\Organizations\Enums\Permission;
use App\Domains\Organizations\Models\Organization;
use App\Domains\Organizations\Models\Role;

/**
 * Canonical GRAVEL role presets for single-business deployments.
 *
 * Employees handle daily POS and customer operations without receiving
 * owner-level privileges (user/role management, settings, audit logs,
 * destructive deletes, bulk exports, or profit/financial reports).
 */
final class GravelRoles
{
    public const OWNER_SLUG = 'gravel-owner';

    public const EMPLOYEE_SLUG = 'gravel-employee';

    /**
     * @return array<int, string>
     */
    public static function ownerPermissions(): array
    {
        return array_values(array_map(
            static fn (Permission $permission): string => $permission->value,
            [
                // Users & Roles
                Permission::VIEW_USERS,
                Permission::CREATE_USERS,
                Permission::EDIT_USERS,
                Permission::DELETE_USERS,
                Permission::MANAGE_MEMBERS,
                Permission::VIEW_ROLES,
                Permission::CREATE_ROLES,
                Permission::EDIT_ROLES,
                Permission::DELETE_ROLES,
                // Inventory & Stock
                Permission::VIEW_PRODUCTS,
                Permission::CREATE_PRODUCTS,
                Permission::EDIT_PRODUCTS,
                Permission::DELETE_PRODUCTS,
                Permission::MANAGE_STOCK,
                Permission::MANAGE_CATEGORIES,
                Permission::VIEW_STOCK_AUDITS,
                Permission::CREATE_STOCK_AUDITS,
                Permission::MANAGE_STOCK_AUDITS,
                Permission::APPROVE_STOCK_ADJUSTMENTS,
                // Customers & Suppliers
                Permission::VIEW_CUSTOMERS,
                Permission::CREATE_CUSTOMERS,
                Permission::EDIT_CUSTOMERS,
                Permission::DELETE_CUSTOMERS,
                Permission::VIEW_SUPPLIERS,
                Permission::CREATE_SUPPLIERS,
                Permission::EDIT_SUPPLIERS,
                Permission::DELETE_SUPPLIERS,
                // Purchasing
                Permission::VIEW_PURCHASE_ORDERS,
                Permission::CREATE_PURCHASE_ORDERS,
                Permission::EDIT_PURCHASE_ORDERS,
                Permission::DELETE_PURCHASE_ORDERS,
                Permission::RECEIVE_PURCHASE_ORDERS,
                Permission::APPROVE_PURCHASE_ORDERS,
                // Sales & Payments
                Permission::VIEW_ORDERS,
                Permission::CREATE_ORDERS,
                Permission::EDIT_ORDERS,
                Permission::DELETE_ORDERS,
                Permission::APPROVE_ORDERS,
                Permission::VIEW_QUOTATIONS,
                Permission::CREATE_QUOTATIONS,
                Permission::EDIT_QUOTATIONS,
                Permission::DELETE_QUOTATIONS,
                Permission::CONVERT_QUOTATIONS,
                Permission::VIEW_PAYMENTS,
                Permission::RECORD_PAYMENTS,
                // Settings & Oversight
                Permission::VIEW_SETTINGS,
                Permission::EDIT_SETTINGS,
                Permission::MANAGE_ORGANIZATION,
                Permission::VIEW_REPORTS,
                Permission::EXPORT_DATA,
                Permission::IMPORT_DATA,
                Permission::VIEW_ACTIVITY_LOG,
            ],
        ));
    }

    /**
     * @return array<int, string>
     */
    public static function employeePermissions(): array
    {
        return array_values(array_map(
            static fn (Permission $permission): string => $permission->value,
            [
                Permission::VIEW_PRODUCTS,
                Permission::VIEW_CUSTOMERS,
                Permission::CREATE_CUSTOMERS,
                Permission::EDIT_CUSTOMERS,
                Permission::VIEW_ORDERS,
                Permission::CREATE_ORDERS,
                Permission::EDIT_ORDERS,
                Permission::VIEW_QUOTATIONS,
                Permission::CREATE_QUOTATIONS,
                Permission::EDIT_QUOTATIONS,
                Permission::CONVERT_QUOTATIONS,
                Permission::VIEW_PAYMENTS,
                Permission::RECORD_PAYMENTS,
            ],
        ));
    }

    /**
     * Ensure GRAVEL Owner and Employee roles exist for the given organization.
     *
     * @return array{owner: Role, employee: Role}
     */
    public static function ensureForOrganization(Organization $organization): array
    {
        $ownerSlug = self::OWNER_SLUG.'-'.$organization->id;
        $employeeSlug = self::EMPLOYEE_SLUG.'-'.$organization->id;

        $owner = Role::query()->updateOrCreate(
            ['slug' => $ownerSlug],
            [
                'name' => 'Shop Owner',
                'description' => 'Full business oversight, reporting, user management, settings, and audit access.',
                'organization_id' => $organization->id,
                'permissions' => self::ownerPermissions(),
                'is_system' => false,
            ],
        );

        $employee = Role::query()->updateOrCreate(
            ['slug' => $employeeSlug],
            [
                'name' => 'Shop Employee',
                'description' => 'Daily POS sales, customer lookup, and payment recording without owner privileges.',
                'organization_id' => $organization->id,
                'permissions' => self::employeePermissions(),
                'is_system' => false,
            ],
        );

        return ['owner' => $owner, 'employee' => $employee];
    }
}
