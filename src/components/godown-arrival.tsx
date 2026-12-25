import { useCallback, useState, type ReactNode } from "react";
import { lotDiffersNote } from "@/lib/owner-alerts";
import { useOwnerAlerts } from "@/lib/use-owner-alerts";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Card } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { supabase } from "@/integrations/supabase/client";
import type { MovementCheck } from "@/components/grain-mismatch-guard";
import {
  GODOWN_PRODUCTS,
  arrivalProblem,
  asGodownProduct,
  findLot,
  lotVarietyMismatch,
  lotsOfProduct,
  productLabel,
  resolveLot,
  type GodownArrival,
  type GodownLot,
  type GodownProduct,
  lotQuantityNow,
} from "@/lib/godown-arrivals";
import { fmtDateTime, ton } from "@/lib/format";
import { useLanguage } from "@/lib/language";

const LOTS_KEY = ["godown-lot-details"] as const;

/** Every godown lot with its product and variety. */
export function useGodownLots(): GodownLot[] {
  const { data } = useQuery({
    queryKey: LOTS_KEY,
    queryFn: async (): Promise<GodownLot[]> => {
      const { data: rows, error } = await supabase
        .from("godown_lot_inventory")
        .select("godown_id, lot_number, quantity_qtl, product, variety")
        .order("lot_number");
      if (error) throw error;
      return rows ?? [];
    },
    refetchInterval: 20000,
  });
  return data ?? [];
}

/** One arrival into one godown, as a screen describes it. */
export type GodownArrivalEntry = {
  /** Unique on the screen; the same godown can receive from two batches at once. */
  key: string;
  godown: { id: string; name: string };
  /** The product offered first; the operator may change it unless `lockProduct`. */
  product?: GodownProduct;
  /** The variety of the grain coming in; filled in automatically and editable. */
  variety?: string | null | undefined;
  lockProduct?: boolean;
  /** What is expected to arrive, in tons. */
  quantity?: number;
};

/** One planned arrival, as the database functions that save plans read it. */
export type GodownPlanRow = {
  godown_id: string;
  lot_number: string;
  product: GodownProduct;
  variety: string;
  quantity: number;
  paddy_batch_id: string | null;
  source: string;
};

type Typed = { product?: GodownProduct; lot?: string; variety?: string };

/**
 * Product, lot number and variety for grain going into a godown. `fields` draws the
 * boxes, `problem` says what still has to be entered, `guard` turns the usual mismatch
 * check into the lot's variety check, and `plan` tells the database before the grain moves.
 */
export function useGodownArrivals() {
  const { t } = useLanguage();
  const ownerAlerts = useOwnerAlerts();
  const queryClient = useQueryClient();
  const lots = useGodownLots();
  const [typed, setTyped] = useState<Record<string, Typed>>({});

  const arrival = useCallback(
    (entry: GodownArrivalEntry): GodownArrival => {
      const own = typed[entry.key] ?? {};
      const product = entry.lockProduct
        ? asGodownProduct(entry.product)
        : (own.product ?? asGodownProduct(entry.product));
      const variety = own.variety ?? String(entry.variety ?? "").trim();
      return {
        product,
        lot: resolveLot(lots, entry.godown.id, own.lot ?? ""),
        variety: variety === "—" ? "" : variety,
      };
    },
    [lots, typed],
  );

  const patch = (key: string, next: Typed) =>
    setTyped((current) => ({ ...current, [key]: { ...(current[key] ?? {}), ...next } }));

  const fields = (entry: GodownArrivalEntry): ReactNode => {
    const value = arrival(entry);
    const typedLot = typed[entry.key]?.lot ?? "";
    const known = lotsOfProduct(lots, entry.godown.id, value.product);
    const existing = findLot(lots, entry.godown.id, typedLot);
    const problem = typedLot.trim() ? arrivalProblem(lots, entry.godown.id, value) : null;
    const differs = lotVarietyMismatch(lots, entry.godown.id, value);
    return (
      <div className="grid gap-2 rounded-xl border border-border bg-muted/40 p-3">
        <div className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
          {t("Going into")} {entry.godown.name}
        </div>
        <div className="grid gap-2 sm:grid-cols-3">
          <div className="grid gap-1">
            <Label className="text-xs">{t("Product")}</Label>
            <Select
              value={value.product}
              disabled={entry.lockProduct === true}
              onValueChange={(next) => patch(entry.key, { product: asGodownProduct(next) })}
            >
              <SelectTrigger>
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {GODOWN_PRODUCTS.map((item) => (
                  <SelectItem key={item.value} value={item.value}>
                    {t(item.label)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <div className="grid gap-1">
            <Label className="text-xs">{t("Lot Number")}</Label>
            <Input
              value={typedLot}
              placeholder={t("Enter lot number")}
              onChange={(event) => patch(entry.key, { lot: event.target.value })}
            />
          </div>
          <div className="grid gap-1">
            <Label className="text-xs">{t("Variety")}</Label>
            <Input
              value={value.variety}
              placeholder={t("Variety")}
              onChange={(event) => patch(entry.key, { variety: event.target.value })}
            />
          </div>
        </div>
        {known.length > 0 && (
          <div className="flex flex-wrap items-center gap-1.5 text-xs">
            <span className="text-muted-foreground">
              {t(productLabel(value.product))} {t("lots here:")}
            </span>
            {known.slice(0, 8).map((lot) => (
              <button
                key={lot.lot_number}
                type="button"
                className={`rounded-full border px-2 py-0.5 ${
                  existing?.lot_number === lot.lot_number
                    ? "border-primary bg-primary text-primary-foreground"
                    : "border-border bg-background"
                }`}
                onClick={() => patch(entry.key, { lot: lot.lot_number })}
              >
                {lot.lot_number}
                {lot.variety ? ` · ${lot.variety}` : ""} · {ton(lot.quantity_qtl)}
              </button>
            ))}
          </div>
        )}
        {problem ? (
          <div className="text-xs font-medium text-destructive">{t(problem)}</div>
        ) : differs ? (
          <div className="text-xs font-medium text-warning-foreground">
            {t(lotDiffersNote(ownerAlerts), {
              inside: differs,
            })}
          </div>
        ) : typedLot.trim() && !existing ? (
          <div className="text-xs text-muted-foreground">{t("New lot in this godown.")}</div>
        ) : null}
      </div>
    );
  };

  /** The first thing still wrong with these arrivals, or null. */
  const problem = (entries: readonly GodownArrivalEntry[]): string | null => {
    for (const entry of entries) {
      const found = arrivalProblem(lots, entry.godown.id, arrival(entry));
      if (found) return `${entry.godown.name}: ${t(found)}`;
    }
    return null;
  };

  /**
   * A godown does not follow the usual matching rule: its destination in the check is
   * replaced by the lot the grain joins, compared on variety alone.
   */
  const guard = (check: MovementCheck, entries: readonly GodownArrivalEntry[]): MovementCheck => {
    if (entries.length === 0) return check;
    const ids = new Set(entries.map((entry) => String(entry.godown.id)));
    return {
      ...check,
      destinations: [
        ...check.destinations.filter((destination) => !ids.has(String(destination.id))),
        ...entries.map((entry) => {
          const value = arrival(entry);
          const inside = lotVarietyMismatch(lots, entry.godown.id, value);
          return {
            id: entry.godown.id,
            name: `${entry.godown.name} · ${t("Lot")} ${value.lot}`,
            inside: inside ? [{ variety: inside }] : [],
            incoming: [{ variety: value.variety }],
          };
        }),
      ],
    };
  };

  /**
   * The same arrivals as rows for a database function that saves them together with the
   * movement, so a movement that is refused leaves no plan behind.
   */
  const plans = (
    entries: readonly GodownArrivalEntry[],
    source: string,
    paddyBatchId?: string | null,
  ): GodownPlanRow[] =>
    entries.map((entry) => {
      const value = arrival(entry);
      return {
        godown_id: entry.godown.id,
        lot_number: value.lot,
        product: value.product,
        variety: value.variety,
        quantity: Number(entry.quantity ?? 0),
        paddy_batch_id: paddyBatchId && value.product === "paddy" ? paddyBatchId : null,
        source,
      };
    });

  /** Reload the lots and batches after a movement saved its own plans. */
  const refresh = useCallback(() => {
    void queryClient.invalidateQueries({ queryKey: LOTS_KEY });
    void queryClient.invalidateQueries({ queryKey: ["godown-batches"] });
  }, [queryClient]);

  const clear = useCallback(() => setTyped({}), []);

  return { lots, arrival, fields, problem, guard, plans, refresh, clear };
}

/** The numbered batches a product has in the godowns, newest first. */
export function GodownBatchesCard({ product }: { product: string }) {
  const { t } = useLanguage();
  const kind = asGodownProduct(product);
  const { data: rows = [], isError } = useQuery({
    queryKey: ["godown-batches", kind],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("godown_batches")
        .select(
          "id, batch_number, godown_id, lot_number, variety, quantity, source, created_at, storage_places(name)",
        )
        .eq("product", kind)
        .order("created_at", { ascending: false })
        .order("id")
        .limit(50);
      if (error) throw error;
      return data ?? [];
    },
  });
  // What arrived is a record of the day it came in; what the lot holds now is read from the
  // godown's own lot stock, so grain issued since then is not shown as still lying there.
  const lots = useGodownLots();
  const leftNow = (row: { godown_id?: string | null; lot_number?: string | null }) =>
    ton(lotQuantityNow(lots, row.godown_id, row.lot_number));
  if (isError && rows.length === 0)
    return (
      <Card className="mt-6 p-4 text-sm text-destructive" role="alert">
        {t("Godown batches could not be loaded.")}
      </Card>
    );
  if (rows.length === 0) return null;
  return (
    <Card className="mt-6 p-4">
      {isError && (
        <div className="mb-3 text-sm text-destructive" role="alert">
          {t("Godown batches could not be loaded.")}
        </div>
      )}
      <div className="mb-3 flex flex-wrap items-center gap-2">
        <div className="text-base font-semibold">
          {t(productLabel(kind))} {t("batches in godowns")}
        </div>
        <Badge variant="outline">{rows.length}</Badge>
      </div>
      <div className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("Batch")}</TableHead>
              <TableHead>{t("Lot")}</TableHead>
              <TableHead>{t("Variety")}</TableHead>
              <TableHead>{t("Godown")}</TableHead>
              <TableHead className="text-right">{t("Arrived")}</TableHead>
              <TableHead className="text-right">{t("In the lot now")}</TableHead>
              <TableHead>{t("From")}</TableHead>
              <TableHead>{t("Stored at")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((row) => (
              <TableRow key={row.id}>
                <TableCell className="font-medium">{row.batch_number}</TableCell>
                <TableCell>{row.lot_number}</TableCell>
                <TableCell>{row.variety || "—"}</TableCell>
                <TableCell>{row.storage_places?.name || "—"}</TableCell>
                <TableCell className="text-right">{ton(row.quantity)}</TableCell>
                <TableCell className="text-right">{leftNow(row)}</TableCell>
                <TableCell>{row.source || "—"}</TableCell>
                <TableCell>{fmtDateTime(row.created_at)}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </div>
    </Card>
  );
}
