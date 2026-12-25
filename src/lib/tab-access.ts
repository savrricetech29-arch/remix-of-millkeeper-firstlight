import type { AppRole } from "./format";

export const APP_TAB_OPTIONS = [
  { path: "/dashboard", label: "Dashboard", group: "Overview" },
  {
    path: "/transactions",
    label: "All Transactions",
    group: "Overview",
    roles: ["accounts", "production_operator"],
  },
  { path: "/inventory", label: "Inventory", group: "Overview" },
  { path: "/intake", label: "Paddy Intake", group: "Operations", roles: ["procurement_manager"] },
  { path: "/batches", label: "Paddy Batches", group: "Operations" },
  { path: "/production", label: "Production", group: "Operations", roles: ["production_operator"] },
  { path: "/plant", label: "Plant", group: "Operations" },
  { path: "/mill", label: "Mill", group: "Operations" },
  {
    path: "/production-output",
    label: "Production Output",
    group: "Operations",
    roles: ["sales_executive"],
  },
  { path: "/sales", label: "Sales & Dispatch", group: "Operations", roles: ["sales_executive"] },
  { path: "/input-batches", label: "Input Batches", group: "Information" },
  { path: "/silos", label: "Silos", group: "Information" },
  { path: "/pending-amounts", label: "Pending Amounts", group: "Finance", roles: ["accounts"] },
  { path: "/accountant-batches", label: "Batch Payments", group: "Finance", roles: ["accounts"] },
  { path: "/expenses", label: "Expenses", group: "Finance", roles: ["accounts"] },
  { path: "/collections", label: "Collections", group: "Finance", roles: ["accounts"] },
  { path: "/cashbook", label: "Cashbook", group: "Finance", roles: ["accounts"] },
  { path: "/bankbook", label: "Bankbook", group: "Finance", roles: ["accounts"] },
  { path: "/loans", label: "Loans", group: "Finance", roles: ["accounts"] },
  {
    path: "/suppliers",
    label: "Suppliers",
    group: "Master & Govt",
    roles: ["procurement_manager", "accounts"],
  },
  {
    path: "/customers",
    label: "Customers",
    group: "Master & Govt",
    roles: ["sales_executive", "accounts"],
  },
  { path: "/parties", label: "Parties", group: "Master & Govt" },
  { path: "/govt-obligations", label: "Government", group: "Master & Govt" },
  { path: "/reports", label: "Reports", group: "Reports" },
  { path: "/users", label: "Users & Roles", group: "Admin", ownerOnly: true },
  { path: "/attendance", label: "Attendance", group: "Admin", ownerOnly: true },
  { path: "/storage", label: "Storage", group: "Admin", ownerOnly: true },
  // Ticked by default for Owners only, but the Owner can give it to anyone.
  { path: "/settings", label: "Settings", group: "Admin", roles: ["owner"] },
] as const;

export type AppTabPath = (typeof APP_TAB_OPTIONS)[number]["path"];

export const APP_TAB_PATHS: AppTabPath[] = APP_TAB_OPTIONS.map(({ path }) => path);
export const ISSUE_TO_PRODUCTION_PERMISSION = "@action:issue_to_production_manager" as const;
export type AppAccessPermission = AppTabPath | typeof ISSUE_TO_PRODUCTION_PERMISSION;

export const OWNER_ONLY_TAB_PATHS = APP_TAB_OPTIONS.filter(
  (option) => "ownerOnly" in option && option.ownerOnly,
).map(({ path }) => path);

export function getDefaultTabsForRole(role: AppRole): AppAccessPermission[] {
  if (role === "owner") return [...APP_TAB_PATHS, ISSUE_TO_PRODUCTION_PERMISSION];

  return APP_TAB_OPTIONS.filter(
    (option) =>
      !("ownerOnly" in option && option.ownerOnly) &&
      (!("roles" in option) ||
        !option.roles ||
        option.roles.some((allowedRole) => allowedRole === role)),
  ).map(({ path }) => path);
}

export function getDefaultTabsForRoles(roles: AppRole[]): AppAccessPermission[] {
  if (roles.includes("owner")) return [...APP_TAB_PATHS, ISSUE_TO_PRODUCTION_PERMISSION];
  return [...new Set(roles.flatMap(getDefaultTabsForRole))];
}

export function isAppAccessPermission(value: string): value is AppAccessPermission {
  return value === ISSUE_TO_PRODUCTION_PERMISSION || APP_TAB_PATHS.includes(value as AppTabPath);
}

export function hasAtLeastOneAppTab(value: AppAccessPermission[]): boolean {
  return value.some((permission) => APP_TAB_PATHS.includes(permission as AppTabPath));
}

export function normalizeAllowedTabs(value: unknown, role: AppRole): AppAccessPermission[] {
  const requested = value === undefined ? getDefaultTabsForRole(role) : value;
  if (!Array.isArray(requested) || requested.length === 0) {
    throw new Error("Select at least one tab.");
  }

  const selected = [...new Set(requested)];
  if (selected.some((path) => typeof path !== "string" || !isAppAccessPermission(path))) {
    throw new Error("One or more selected tabs are invalid.");
  }
  if (!hasAtLeastOneAppTab(selected as AppAccessPermission[])) {
    throw new Error("Select at least one tab.");
  }
  if (
    role !== "owner" &&
    selected.some(
      (path) => typeof path === "string" && OWNER_ONLY_TAB_PATHS.includes(path as AppTabPath),
    )
  ) {
    throw new Error("Only Owners can access administration tabs.");
  }

  return selected as AppAccessPermission[];
}

export function getRequiredTabsForRoute(pathname: string): AppTabPath[] {
  const exactOrParent = APP_TAB_PATHS.find(
    (path) => pathname === path || pathname.startsWith(`${path}/`),
  );
  if (exactOrParent) return [exactOrParent];
  if (
    pathname === "/procurement" ||
    pathname.startsWith("/procurement/") ||
    pathname.startsWith("/purchase/")
  )
    return ["/intake"];
  if (pathname.startsWith("/sale/")) return ["/sales"];
  if (pathname.startsWith("/stock/")) return ["/inventory"];
  if (pathname === "/supplier-payments" || pathname.startsWith("/supplier-payments/")) {
    return ["/suppliers", "/accountant-batches"];
  }
  return [];
}
