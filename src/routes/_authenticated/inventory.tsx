import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useMemo } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import {
  computeInventoryFallback,
  getInventoryQuantity,
  sumTodayProduction,
  sumTodaySales,
  INVENTORY_PRODUCTS,
} from "@/lib/inventory";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { ton } from "@/lib/format";
import { Boxes } from "lucide-react";
import { useRoles, useSession } from "@/lib/auth";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/inventory")({ component: Page });

const PRODUCTS = INVENTORY_PRODUCTS;

function Page() {
  const { t } = useLanguage();
  const today = new Date().toISOString().slice(0, 10);
  const { user } = useSession();
  const { data: roles = [] } = useRoles(user);
  const hideSold =
    roles.length > 0 &&
    roles.every((role) => role === "procurement_manager" || role === "production_operator");
  const { data: inv } = useQuery({
    queryKey: ["inv"],
    queryFn: async () => loadedRows(await supabase.from("inventory").select("*"), "inventory"),
  });
  const { data: inventoryFallback } = useQuery({
    queryKey: ["inventory-fallback"],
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
        intakes: loadedRows(intakes, "inventory"),
        runs: loadedRows(runs, "inventory"),
        sales: loadedRows(sales, "inventory"),
      };
    },
  });
  const { data: prodToday } = useQuery({
    queryKey: ["prod-today", today],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("production_runs")
          .select("rice_qtl, bran_qtl, broken_rice_qtl, husk_qtl")
          .eq("run_date", today),
        "inventory",
      ),
  });
  const { data: salesToday } = useQuery({
    queryKey: ["sales-today", today],
    queryFn: async () =>
      loadedRows(
        await supabase.from("sales").select("product, quantity_qtl").eq("sale_date", today),
        "inventory",
      ),
  });

  const fallbackStock = useMemo(() => {
    if (!inventoryFallback) return undefined;
    return computeInventoryFallback(
      inventoryFallback.intakes,
      inventoryFallback.runs,
      inventoryFallback.sales,
    );
  }, [inventoryFallback]);

  const labels: Record<string, string> = {
    paddy: t("Paddy"),
    rice: t("Rice"),
    bran: t("Bran"),
    broken_rice: t("Broken Rice"),
    husk: t("Husk"),
  };

  const invByProduct = (inv ?? []).reduce(
    (acc: Record<string, any>, row: any) => {
      acc[row.product] = row;
      return acc;
    },
    {} as Record<string, any>,
  );

  return (
    <div className="max-w-6xl mx-auto">
      <PageHeader
        title={t("Inventory")}
        description={t("Live stock — updated automatically by production and sales.")}
      />
      <div className="grid sm:grid-cols-2 lg:grid-cols-3 gap-4">
        {PRODUCTS.map((product) => {
          const row = invByProduct[product];
          const quantity = getInventoryQuantity(
            product,
            row,
            fallbackStock ?? {
              paddy: 0,
              rice: 0,
              bran: 0,
              broken_rice: 0,
              husk: 0,
            },
          );

          return (
            <Link key={product} to="/stock/$product" params={{ product }} className="block">
              <Card className="p-6 hover:shadow-lg transition-shadow duration-150">
                <div className="flex items-start justify-between">
                  <div>
                    <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground">
                      {labels[product]}
                    </div>
                    <div className="mt-2 text-3xl font-bold font-mono tabular-nums">
                      {ton(quantity)}
                    </div>
                  </div>
                  <Boxes className="h-5 w-5 text-accent" />
                </div>
                <div
                  className={`mt-4 grid ${hideSold ? "grid-cols-1" : "grid-cols-2"} gap-2 text-xs`}
                >
                  <div className="rounded bg-success/10 p-2">
                    <div className="text-muted-foreground">{t("Produced Today")}</div>
                    <div className="font-mono font-semibold">
                      {ton(sumTodayProduction(product, prodToday ?? []))}
                    </div>
                  </div>
                  {!hideSold && (
                    <div className="rounded bg-destructive/10 p-2">
                      <div className="text-muted-foreground">{t("Sold Today")}</div>
                      <div className="font-mono font-semibold">
                        {ton(sumTodaySales(product, salesToday ?? []))}
                      </div>
                    </div>
                  )}
                </div>
              </Card>
            </Link>
          );
        })}
      </div>
    </div>
  );
}
