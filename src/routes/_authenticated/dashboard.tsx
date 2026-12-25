import { loadedRecord, loadedRows } from "@/lib/loaded-rows";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { useEffect, useMemo, useState } from "react";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { inr, ton, fmtDate, pct } from "@/lib/format";
import { Card } from "@/components/ui/card";
import {
  Boxes,
  Factory,
  Wallet,
  Wheat,
  TrendingUp,
  Truck,
  Send,
  IndianRupee,
  ArrowUpRight,
  ArrowDownRight,
  ShoppingCart,
} from "lucide-react";
import { OpeningBalancesWizard } from "@/components/opening-balances-wizard";
import { useSession, useRoles } from "@/lib/auth";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/dashboard")({
  head: () => ({ meta: [{ title: "Dashboard — Rice Mill Ops" }] }),
  component: Dashboard,
});

function Stat({
  label,
  value,
  sub,
  icon: Icon,
  tone = "default",
}: {
  label: string;
  value: string;
  sub?: string;
  icon: any;
  tone?: "default" | "accent" | "success";
}) {
  const { t } = useLanguage();
  const toneCls =
    tone === "accent" ? "text-accent" : tone === "success" ? "text-success" : "text-primary";
  return (
    <div className="stat-card">
      <div className="flex items-start justify-between gap-2">
        <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground">
          {t(label)}
        </div>
        <Icon className={`h-4 w-4 ${toneCls}`} />
      </div>
      <div className="mt-2 text-2xl font-bold font-mono tabular-nums">{value}</div>
      {sub && <div className="mt-1 text-xs text-muted-foreground">{sub}</div>}
    </div>
  );
}

function StatLink(props: React.ComponentProps<typeof Stat> & { to: string; params?: any }) {
  const { to, params, ...rest } = props;
  return (
    <Link to={to as any} params={params} className="block transition hover:scale-[1.01]">
      <Stat {...rest} />
    </Link>
  );
}

function Dashboard() {
  const { t } = useLanguage();
  const today = new Date().toISOString().slice(0, 10);
  const { user, loading } = useSession();
  const { data: roles = [] } = useRoles(user);
  const isOwner = roles.includes("owner");
  const isProcurement = roles.includes("procurement_manager");
  const isProduction = roles.includes("production_operator");
  const isSales = roles.includes("sales_executive");
  const isAccounts = roles.includes("accounts");
  const restricted = !isOwner && !isAccounts && (isProcurement || isProduction || isSales);
  const requiresAuth = !loading && !!user;

  const [wizardOpen, setWizardOpen] = useState(false);
  const { data: settings } = useQuery({
    queryKey: ["mill-settings"],
    enabled: requiresAuth,
    queryFn: async () =>
      loadedRecord(
        await supabase
          .from("mill_settings" as any)
          .select("*")
          .eq("id", 1)
          .maybeSingle(),
        "dashboard",
      ),
  });
  useEffect(() => {
    if (isOwner && settings && (settings as any).opening_balances_set === false)
      setWizardOpen(true);
  }, [isOwner, settings]);

  const showFinance = !restricted;
  const showRecentTxns = !restricted;
  const showRecentPurchases = isProcurement || isOwner;
  const showRecentBatches = !isSales && !restricted;
  // Recent paddy batches: hide for sales (explicitly requested). Show for procurement/production and owner.
  const showBatchesCard = !isSales || isOwner || isAccounts || isProcurement || isProduction;
  // Recent sales card: show for sales and owner; hide for procurement/production was not explicitly requested, keep it.
  const showSalesCard = !restricted || isSales;
  const hideSoldInInventory =
    !isOwner && !isAccounts && !isSales && (isProcurement || isProduction);

  const { data: inv } = useQuery({
    queryKey: ["inventory"],
    enabled: requiresAuth,
    queryFn: async () => loadedRows(await supabase.from("inventory").select("*"), "dashboard"),
  });
  const { data: inventoryFallback } = useQuery({
    queryKey: ["stock-fallback"],
    enabled: requiresAuth,
    queryFn: async () => {
      const [intakes, runs, sales] = await Promise.all([
        supabase.from("paddy_intakes").select("net_quantity_qtl, paddy_batches(storage_choice)"),
        supabase
          .from("production_runs")
          .select(
            "paddy_used_qtl, rice_qtl, bran_qtl, broken_rice_qtl, husk_qtl, paddy_batches(storage_choice)",
          ),
        supabase.from("sales").select("product, quantity_qtl"),
      ]);
      return {
        intakes: loadedRows(intakes, "dashboard"),
        runs: loadedRows(runs, "dashboard"),
        sales: loadedRows(sales, "dashboard"),
      };
    },
  });
  const fallbackStock = useMemo(() => {
    if (!inventoryFallback) return undefined;
    const stockTotals: Record<string, number> = {
      paddy: 0,
      rice: 0,
      bran: 0,
      broken_rice: 0,
      husk: 0,
    };
    inventoryFallback.intakes.forEach((row: any) => {
      if (row.paddy_batches?.storage_choice !== "direct_production") {
        stockTotals.paddy += Number(row.net_quantity_qtl ?? 0);
      }
    });
    inventoryFallback.runs.forEach((row: any) => {
      if (row.paddy_batches?.storage_choice !== "direct_production") {
        stockTotals.paddy -= Number(row.paddy_used_qtl ?? 0);
      }
      stockTotals.rice += Number(row.rice_qtl ?? 0);
      stockTotals.bran += Number(row.bran_qtl ?? 0);
      stockTotals.broken_rice += Number(row.broken_rice_qtl ?? 0);
      stockTotals.husk += Number(row.husk_qtl ?? 0);
    });
    inventoryFallback.sales.forEach((row: any) => {
      const product = String(row.product);
      if (Object.prototype.hasOwnProperty.call(stockTotals, product)) {
        stockTotals[product] -= Number(row.quantity_qtl ?? 0);
      }
    });
    return stockTotals;
  }, [inventoryFallback]);
  const stock = (p: string) => {
    const inventoryRow = (inv ?? []).find((i: any) => i.product === p);
    if (inventoryRow && Number(inventoryRow.quantity_qtl ?? 0) !== 0)
      return Number(inventoryRow.quantity_qtl ?? 0);
    return fallbackStock?.[p] ?? Number(inventoryRow?.quantity_qtl ?? 0);
  };
  const { data: prodToday } = useQuery({
    queryKey: ["prod-today", today],
    enabled: requiresAuth,
    queryFn: async () =>
      loadedRows(
        await supabase.from("production_runs").select("*").eq("run_date", today),
        "dashboard",
      ),
  });
  const { data: cash } = useQuery({
    queryKey: ["cash-movements"],
    enabled: showFinance && requiresAuth,
    queryFn: async () => loadedRows(await supabase.from("cash_movements").select("*"), "dashboard"),
  });
  const { data: payables } = useQuery({
    queryKey: ["payables"],
    enabled: showFinance && requiresAuth,
    queryFn: async () =>
      loadedRows(await supabase.from("suppliers").select("outstanding"), "dashboard"),
  });
  const { data: receivables } = useQuery({
    queryKey: ["receivables"],
    enabled: showFinance && requiresAuth,
    queryFn: async () =>
      loadedRows(await supabase.from("customers").select("outstanding"), "dashboard"),
  });
  const { data: recentBatches } = useQuery({
    queryKey: ["recent-batches"],
    enabled: showBatchesCard && requiresAuth,
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("paddy_batches")
          .select("*")
          .order("created_at", { ascending: false })
          .limit(5),
        "dashboard",
      ),
  });
  const { data: recentSales } = useQuery({
    queryKey: ["recent-sales"],
    enabled: showSalesCard && requiresAuth,
    queryFn: async () =>
      loadedRows(
        await supabase.from("sales").select("*").order("created_at", { ascending: false }).limit(5),
        "dashboard",
      ),
  });
  const { data: recentPurchases } = useQuery({
    queryKey: ["recent-purchases"],
    enabled: showRecentPurchases && requiresAuth,
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("procurements")
          .select("*, suppliers(name), paddy_batches(batch_number)")
          .order("created_at", { ascending: false })
          .limit(5),
        "dashboard",
      ),
  });
  const { data: recentTxns } = useQuery({
    queryKey: ["recent-txns"],
    enabled: showRecentTxns && requiresAuth,
    queryFn: async () => {
      const [c, p, e, loans] = await Promise.all([
        supabase
          .from("collections")
          .select("id, receipt_date, amount, payment_mode, customers(name)")
          .order("created_at", { ascending: false })
          .limit(8),
        supabase
          .from("supplier_payments")
          .select("id, payment_date, amount, payment_mode, suppliers(name)")
          .order("created_at", { ascending: false })
          .limit(8),
        supabase
          .from("expenses")
          .select("id, expense_date, amount, payment_mode, category, parties(name)")
          .order("created_at", { ascending: false })
          .limit(8),
        supabase
          .from("loans")
          .select(
            "id, loan_date, amount, payment_mode, party_type, party_id, party_name, parties(name)",
          )
          .order("created_at", { ascending: false })
          .limit(8),
      ]);
      const out: any[] = [];
      loadedRows(c, "dashboard").forEach((r: any) =>
        out.push({
          id: "c" + r.id,
          date: r.receipt_date,
          kind: "in",
          source: "Collection",
          party: r.customers?.name ?? "—",
          mode: r.payment_mode,
          amount: +r.amount,
        }),
      );
      loadedRows(p, "dashboard").forEach((r: any) =>
        out.push({
          id: "p" + r.id,
          date: r.payment_date,
          kind: "out",
          source: "Payment",
          party: r.suppliers?.name ?? "—",
          mode: r.payment_mode,
          amount: +r.amount,
        }),
      );
      loadedRows(e, "dashboard").forEach((r: any) =>
        out.push({
          id: "e" + r.id,
          date: r.expense_date,
          kind: "out",
          source: "Expense",
          party: r.parties?.name ?? String(r.category).replace(/_/g, " "),
          mode: r.payment_mode,
          amount: +r.amount,
        }),
      );
      loadedRows(loans, "dashboard").forEach((r: any) =>
        out.push({
          id: "l" + r.id,
          date: r.loan_date,
          kind: r.party_type === "borrower" ? "in" : "out",
          source: r.party_type === "borrower" ? "Loan Borrowed" : "Loan Lent",
          party: r.parties?.name ?? r.party_name,
          mode: r.payment_mode,
          amount: +r.amount,
        }),
      );
      out.sort((a, b) => (a.date < b.date ? 1 : -1));
      return out.slice(0, 8);
    },
  });

  const sumProd = (k: string) =>
    (prodToday ?? []).reduce((s: number, r: any) => s + Number(r[k] ?? 0), 0);
  const paddyToday = sumProd("paddy_used_qtl");
  const riceToday = sumProd("rice_qtl");
  const recovery = paddyToday > 0 ? (riceToday / paddyToday) * 100 : 0;

  const cashIn = (cash ?? [])
    .filter((c: any) => c.direction === "in" && c.payment_mode === "cash")
    .reduce((s: number, c: any) => s + Number(c.amount), 0);
  const cashOut = (cash ?? [])
    .filter((c: any) => c.direction === "out" && c.payment_mode === "cash")
    .reduce((s: number, c: any) => s + Number(c.amount), 0);
  const bankIn = (cash ?? [])
    .filter((c: any) => c.direction === "in" && c.payment_mode !== "cash")
    .reduce((s: number, c: any) => s + Number(c.amount), 0);
  const bankOut = (cash ?? [])
    .filter((c: any) => c.direction === "out" && c.payment_mode !== "cash")
    .reduce((s: number, c: any) => s + Number(c.amount), 0);

  const openingCash = Number(settings?.opening_cash ?? 0);
  const openingBank = Number(settings?.opening_bank ?? 0);
  const cashBalance = openingCash + cashIn - cashOut;
  const bankBalance = openingBank + bankIn - bankOut;

  const totalPayable = (payables ?? []).reduce(
    (s: number, x: any) => s + Math.max(0, Number(x.outstanding)),
    0,
  );
  const supplierCredit = (payables ?? []).reduce(
    (s: number, x: any) => s + Math.max(0, -Number(x.outstanding)),
    0,
  );
  const totalReceivable = (receivables ?? []).reduce(
    (s: number, x: any) => s + Math.max(0, Number(x.outstanding)),
    0,
  );
  const customerCredit = (receivables ?? []).reduce(
    (s: number, x: any) => s + Math.max(0, -Number(x.outstanding)),
    0,
  );

  return (
    <div className="max-w-7xl mx-auto">
      {isOwner && <OpeningBalancesWizard open={wizardOpen} onOpenChange={setWizardOpen} />}
      <PageHeader title={t("Mill Dashboard")} description={t("Live operations snapshot")} />

      <h2 className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-3">
        {t("Inventory")}
      </h2>
      <div className="grid grid-cols-2 md:grid-cols-3 lg:grid-cols-5 gap-3 mb-8">
        <StatLink
          to="/stock/$product"
          params={{ product: "paddy" }}
          label="Paddy"
          value={ton(stock("paddy"))}
          icon={Wheat}
        />
        <StatLink
          to="/stock/$product"
          params={{ product: "rice" }}
          label="Rice"
          value={ton(stock("rice"))}
          icon={Boxes}
          tone="accent"
        />
        <StatLink
          to="/stock/$product"
          params={{ product: "bran" }}
          label="Bran"
          value={ton(stock("bran"))}
          icon={Boxes}
        />
        <StatLink
          to="/stock/$product"
          params={{ product: "broken_rice" }}
          label="Broken Rice"
          value={ton(stock("broken_rice"))}
          icon={Boxes}
        />
        <StatLink
          to="/stock/$product"
          params={{ product: "husk" }}
          label="Husk"
          value={ton(stock("husk"))}
          icon={Boxes}
        />
      </div>

      <h2 className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-3">
        {t("Today's Production")}
      </h2>
      <div className="grid grid-cols-2 md:grid-cols-3 gap-3 mb-8">
        <Stat label="Paddy Processed" value={ton(paddyToday)} icon={Factory} />
        <Stat label="Rice Produced" value={ton(riceToday)} icon={Wheat} tone="accent" />
        <Stat label="Recovery" value={pct(recovery)} icon={TrendingUp} tone="success" />
      </div>

      {showFinance && (
        <>
          <h2 className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-3">
            {t("Finance")}
          </h2>
          <div className="grid grid-cols-2 md:grid-cols-4 gap-3 mb-8">
            <Stat
              label="Cash Balance"
              value={inr(cashBalance)}
              icon={Wallet}
              sub={t("Opn {opening} + In {in} - Out {out}", {
                opening: inr(openingCash),
                in: inr(cashIn),
                out: inr(cashOut),
              })}
            />
            <Stat
              label="Bank Balance"
              value={inr(bankBalance)}
              icon={Wallet}
              sub={t("Opn {opening} + In {in} - Out {out}", {
                opening: inr(openingBank),
                in: inr(bankIn),
                out: inr(bankOut),
              })}
            />
            <Stat
              label={t(customerCredit > 0 ? "Customer Credit" : "Receivables")}
              value={inr(customerCredit > 0 ? customerCredit : totalReceivable)}
              icon={IndianRupee}
              tone="accent"
            />
            <Stat
              label={t(supplierCredit > 0 ? "Supplier Credit" : "Payables")}
              value={inr(supplierCredit > 0 ? supplierCredit : totalPayable)}
              icon={IndianRupee}
            />
          </div>
        </>
      )}

      {showRecentTxns && (
        <Card className="p-5 mb-4">
          <div className="flex items-center justify-between mb-3">
            <h3 className="font-semibold">{t("Recent Transactions")}</h3>
            <Link to="/transactions" className="text-xs text-primary hover:underline">
              {t("View all →")}
            </Link>
          </div>
          <div className="space-y-1.5">
            {(recentTxns ?? []).map((txn: any) => (
              <div
                key={txn.id}
                className="flex items-center justify-between text-sm py-1.5 border-b border-border last:border-0"
              >
                <div className="flex items-center gap-2 min-w-0">
                  {txn.kind === "in" ? (
                    <ArrowDownRight className="h-4 w-4 text-success shrink-0" />
                  ) : (
                    <ArrowUpRight className="h-4 w-4 text-destructive shrink-0" />
                  )}
                  <div className="min-w-0">
                    <div className="font-medium capitalize truncate">{txn.party}</div>
                    <div className="text-xs text-muted-foreground">
                      {t(txn.source)} · <span className="uppercase font-mono">{txn.mode}</span> ·{" "}
                      {fmtDate(txn.date)}
                    </div>
                  </div>
                </div>
                <div
                  className={`font-mono tabular-nums shrink-0 ${txn.kind === "in" ? "text-success" : "text-destructive"}`}
                >
                  {txn.kind === "in" ? "+" : "−"}
                  {inr(txn.amount)}
                </div>
              </div>
            ))}
            {(!recentTxns || recentTxns.length === 0) && (
              <p className="text-sm text-muted-foreground">{t("No transactions yet.")}</p>
            )}
          </div>
        </Card>
      )}

      {(showBatchesCard || showSalesCard) && (
        <div className="grid lg:grid-cols-2 gap-4 mb-4">
          {showBatchesCard && (
            <Card className="p-5">
              <h3 className="font-semibold mb-3">{t("Recent Paddy Batches")}</h3>
              <div className="space-y-2">
                {(recentBatches ?? []).map((b: any) => (
                  <Link
                    key={b.id}
                    to="/batches/$batchId"
                    params={{ batchId: b.id }}
                    className="flex items-center justify-between text-sm py-1.5 border-b border-border last:border-0 hover:bg-muted/40 rounded px-1 -mx-1"
                  >
                    <div className="min-w-0">
                      <div className="font-mono text-xs text-primary">{b.batch_number}</div>
                      <div className="truncate text-muted-foreground">
                        {b.owner_name} · {b.variety || "—"}
                      </div>
                    </div>
                    <div className="text-right shrink-0">
                      <div className="font-mono tabular-nums">{ton(b.remaining_qtl)}</div>
                      <div className="text-xs text-muted-foreground">{fmtDate(b.created_at)}</div>
                    </div>
                  </Link>
                ))}
                {(!recentBatches || recentBatches.length === 0) && (
                  <p className="text-sm text-muted-foreground">{t("No batches yet.")}</p>
                )}
              </div>
            </Card>
          )}
          {showSalesCard && (
            <Card className="p-5">
              <h3 className="font-semibold mb-3">{t("Recent Sales")}</h3>
              <div className="space-y-2">
                {(recentSales ?? []).map((s: any) => (
                  <Link
                    key={s.id}
                    to="/sale/$saleId"
                    params={{ saleId: s.id }}
                    className="flex items-center justify-between text-sm py-1.5 border-b border-border last:border-0 hover:bg-muted/40 rounded px-1 -mx-1"
                  >
                    <div className="min-w-0">
                      <div className="font-medium capitalize truncate">
                        {s.product.replace("_", " ")} · {s.dispatch_type.replace("_", " ")}
                      </div>
                      <div className="text-xs text-muted-foreground">
                        {fmtDate(s.sale_date)}
                        {s.source_place_name
                          ? ` · ${t("Loaded from")}: ${s.source_place_name}`
                          : ""}
                      </div>
                    </div>
                    <div className="text-right shrink-0">
                      <div className="font-mono tabular-nums">{ton(s.quantity_qtl)}</div>
                      <div className="text-xs text-muted-foreground">{inr(s.total_amount)}</div>
                    </div>
                  </Link>
                ))}
                {(!recentSales || recentSales.length === 0) && (
                  <p className="text-sm text-muted-foreground">{t("No sales yet.")}</p>
                )}
              </div>
            </Card>
          )}
        </div>
      )}
    </div>
  );
}
