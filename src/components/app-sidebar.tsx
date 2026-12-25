import { Link, useNavigate, useRouterState } from "@tanstack/react-router";
import { supabase } from "@/lib/db";
import { useQueryClient } from "@tanstack/react-query";
import {
  LayoutDashboard,
  Truck,
  Package,
  ShoppingCart,
  Factory,
  Boxes,
  Send,
  IndianRupee,
  Wallet,
  Landmark,
  Receipt,
  FileBarChart,
  Building2,
  Users,
  UserCog,
  LogOut,
  Wheat,
  ChevronRight,
  BellRing,
  Warehouse,
  UserCheck,
  Settings,
} from "lucide-react";
import {
  Sidebar,
  SidebarContent,
  SidebarFooter,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  useSidebar,
} from "@/components/ui/sidebar";
import { Badge } from "@/components/ui/badge";
import type { AppRole } from "@/lib/auth";
import { ROLE_LABELS } from "@/lib/format";
import { usePendingCounts } from "@/lib/pending-counts";
import { OWNER_ONLY_TAB_PATHS, type AppTabPath } from "@/lib/tab-access";
import { useLanguage } from "@/lib/language";

type Item = { title: string; to: string; icon: any; external?: boolean };
type Group = { label: string; items: Item[] };

const groups: Group[] = [
  {
    label: "Overview",
    items: [
      { title: "Dashboard", to: "/dashboard", icon: LayoutDashboard },
      { title: "All Transactions", to: "/transactions", icon: Wallet },
      { title: "Inventory", to: "/inventory", icon: Boxes },
    ],
  },
  {
    label: "Operations",
    items: [
      { title: "Paddy Intake", to: "/intake", icon: Truck },
      { title: "Paddy Batches", to: "/batches", icon: Package },
      { title: "Production", to: "/production", icon: Factory },
      { title: "Plant", to: "/plant", icon: Building2 },
      { title: "Mill", to: "/mill", icon: Factory },
      { title: "Production Output", to: "/production-output", icon: Factory },
      { title: "Sales & Dispatch", to: "/sales", icon: Send },
    ],
  },
  {
    label: "Information",
    items: [
      { title: "Input Batches", to: "/input-batches", icon: Boxes },
      { title: "Silos", to: "/silos", icon: Warehouse },
    ],
  },
  {
    label: "Finance",
    items: [
      { title: "Pending Amounts", to: "/pending-amounts", icon: BellRing },
      { title: "Batch Payments", to: "/accountant-batches", icon: IndianRupee },
      { title: "Expenses", to: "/expenses", icon: Receipt },
      { title: "Collections", to: "/collections", icon: IndianRupee },
      { title: "Cashbook", to: "/cashbook", icon: Wallet },
      { title: "Bankbook", to: "/bankbook", icon: Landmark },
      { title: "Loans", to: "/loans", icon: IndianRupee },
    ],
  },
  {
    label: "Master & Govt",
    items: [
      { title: "Suppliers", to: "/suppliers", icon: Building2 },
      { title: "Customers", to: "/customers", icon: Users },
      { title: "Parties", to: "/parties", icon: Users },
      { title: "Government", to: "/govt-obligations", icon: Landmark },
    ],
  },
  { label: "Reports", items: [{ title: "Reports", to: "/reports", icon: FileBarChart }] },
  {
    label: "Admin",
    items: [
      { title: "Users & Roles", to: "/users", icon: UserCog },
      { title: "Attendance", to: "/attendance", icon: UserCheck },
      { title: "Storage", to: "/storage", icon: Building2 },
      { title: "Settings", to: "/settings", icon: Settings },
    ],
  },
];

export function AppSidebar({
  roles,
  allowedTabs,
}: {
  roles: AppRole[];
  allowedTabs: AppTabPath[];
}) {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const { state, isMobile, setOpenMobile } = useSidebar();
  const collapsed = state === "collapsed";
  const pathname = useRouterState({ select: (r) => r.location.pathname });
  const isOwner = roles.includes("owner");
  const allowedTabSet = new Set<string>(allowedTabs);
  const showPending = allowedTabSet.has("/pending-amounts");
  const pending = usePendingCounts();
  const pendingTotal = showPending ? (pending.data?.total ?? 0) : 0;

  const navigate = useNavigate();

  async function signOut() {
    localStorage.removeItem("mill.activeRole");
    await queryClient.cancelQueries();
    queryClient.clear();
    await supabase.auth.signOut();
    await navigate({ to: "/auth", replace: true });
  }

  return (
    <Sidebar collapsible="icon">
      <SidebarHeader className="border-b border-sidebar-border">
        <div className="flex items-center gap-2 px-2 py-1.5">
          <div className="grid h-8 w-8 shrink-0 place-items-center rounded-md bg-accent text-accent-foreground">
            <Wheat className="h-4 w-4" />
          </div>
          {!collapsed && (
            <div className="min-w-0">
              <div className="text-sm font-semibold truncate">{t("Rice Mill Ops")}</div>
              <div className="text-[10px] font-mono uppercase tracking-wider text-sidebar-foreground/60 truncate">
                {roles.map((role) => t(ROLE_LABELS[role])).join(", ") || "—"}
              </div>
            </div>
          )}
        </div>
      </SidebarHeader>
      <SidebarContent>
        {groups.map((g) => {
          const visible = g.items.filter((it) => {
            if (!allowedTabSet.has(it.to)) return false;
            if (OWNER_ONLY_TAB_PATHS.includes(it.to as AppTabPath)) return isOwner;
            return true;
          });
          if (visible.length === 0) return null;
          return (
            <SidebarGroup key={g.label}>
              <SidebarGroupLabel>{t(g.label)}</SidebarGroupLabel>
              <SidebarGroupContent>
                <SidebarMenu>
                  {visible.map((it) => {
                    const active = pathname === it.to || pathname.startsWith(it.to + "/");
                    const commonProps = {
                      className: "flex items-center gap-2",
                      onClick: () => {
                        if (isMobile) {
                          setOpenMobile(false);
                        }
                      },
                    };
                    return (
                      <SidebarMenuItem key={it.to}>
                        <SidebarMenuButton asChild isActive={active}>
                          {it.external ? (
                            <a
                              href={it.to}
                              target="_blank"
                              rel="noopener noreferrer"
                              {...commonProps}
                            >
                              <it.icon className="h-4 w-4 shrink-0" />
                              <span className="truncate">{t(it.title)}</span>
                              {active && !collapsed && it.to !== "/pending-amounts" && (
                                <ChevronRight className="ml-auto h-3 w-3 opacity-50" />
                              )}
                            </a>
                          ) : (
                            <Link to={it.to as any} {...commonProps}>
                              <it.icon className="h-4 w-4 shrink-0" />
                              <span className="truncate">{t(it.title)}</span>
                              {it.to === "/pending-amounts" && pendingTotal > 0 && !collapsed && (
                                <Badge variant="destructive" className="ml-auto h-5 px-1.5">
                                  {pendingTotal}
                                </Badge>
                              )}
                              {active && !collapsed && it.to !== "/pending-amounts" && (
                                <ChevronRight className="ml-auto h-3 w-3 opacity-50" />
                              )}
                            </Link>
                          )}
                        </SidebarMenuButton>
                      </SidebarMenuItem>
                    );
                  })}
                </SidebarMenu>
              </SidebarGroupContent>
            </SidebarGroup>
          );
        })}
      </SidebarContent>
      <SidebarFooter className="border-t border-sidebar-border">
        <SidebarMenu>
          <SidebarMenuItem>
            <SidebarMenuButton onClick={signOut}>
              <LogOut className="h-4 w-4" />
              <span>{t("Sign out")}</span>
            </SidebarMenuButton>
          </SidebarMenuItem>
        </SidebarMenu>
      </SidebarFooter>
    </Sidebar>
  );
}
