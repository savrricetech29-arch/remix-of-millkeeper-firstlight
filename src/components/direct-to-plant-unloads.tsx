import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import type { Json } from "@/integrations/supabase/types";
import { Card } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { fmtDateTime, ton } from "@/lib/format";
import { useLanguage } from "@/lib/language";

const SHOWN = 20;

/** The latest Direct to Plant trucks: where each was unloaded, its net quantity and when it started. */
export function DirectToPlantUnloads() {
  const { t } = useLanguage();
  const { data, isError } = useQuery({
    queryKey: ["direct-to-plant-unloads"],
    refetchInterval: 15000,
    queryFn: async () => {
      const [intakes, places] = await Promise.all([
        supabase
          .from("paddy_intakes")
          .select(
            "id, truck_number, gross_weight_qtl, net_quantity_qtl, paddy_silo_id, unload_destinations, unload_started_at, unload_completed_at, paddy_batches!inner(batch_number, owner_name, variety, storage_choice, location)",
          )
          .in("paddy_batches.storage_choice", ["drying", "direct_production"])
          .not("unload_started_at", "is", null)
          .is("cancelled_at", null)
          .order("unload_started_at", { ascending: false })
          .order("id", { ascending: false })
          .limit(SHOWN),
        supabase.from("storage_places").select("id, name"),
      ]);
      if (intakes.error) throw intakes.error;
      if (places.error) throw places.error;
      const names = new Map(places.data.map((place) => [place.id, place.name]));
      return intakes.data.map((intake) => {
        const picked = Array.isArray(intake.unload_destinations) ? intake.unload_destinations : [];
        const entries = picked.filter(
          (entry): entry is { [key: string]: Json | undefined } =>
            Boolean(entry) && typeof entry === "object" && !Array.isArray(entry),
        );
        const ids = entries.map((entry) => String(entry["place_id"] ?? "")).filter(Boolean);
        // Once weighed, each place records what it really received, deductions and additions included.
        const settled = entries.filter((entry) => typeof entry["received"] === "number");
        const received = settled.length
          ? settled.reduce((sum, entry) => sum + Number(entry["received"]), 0)
          : intake.net_quantity_qtl;
        if (ids.length === 0 && intake.paddy_silo_id) ids.push(intake.paddy_silo_id);
        const placeNames = ids.map((id) => names.get(id)).filter(Boolean);
        return {
          id: intake.id,
          batchNumber: intake.paddy_batches.batch_number,
          owner: intake.paddy_batches.owner_name,
          variety: intake.paddy_batches.variety,
          truck: intake.truck_number,
          places: placeNames.length ? placeNames.join(", ") : intake.paddy_batches.location || "—",
          gross: intake.gross_weight_qtl,
          received,
          startedAt: intake.unload_started_at,
          completedAt: intake.unload_completed_at,
        };
      });
    },
  });
  const rows = data ?? [];

  return (
    <Card className="p-5" data-testid="direct-to-plant-unloads">
      <h3 className="mb-3 font-semibold">{t("Unloaded Direct to Plant")}</h3>
      {isError ? (
        <p className="text-sm text-destructive">
          {t("Could not load the unloads. Refresh to try again.")}
        </p>
      ) : rows.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          {t("No truck has been unloaded Direct to Plant yet.")}
        </p>
      ) : (
        <div className="space-y-3">
          {rows.map((row) => (
            <div
              key={row.id}
              className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-3 border-b border-border pb-3 last:border-0 last:pb-0"
            >
              <div className="min-w-0 text-sm">
                <div className="flex flex-wrap items-center gap-2">
                  <span className="font-mono text-primary">{row.batchNumber}</span>
                  <Badge variant="secondary">
                    {row.completedAt ? t("Unloaded") : t("Unloading")}
                  </Badge>
                </div>
                <div className="mt-1 text-xs text-muted-foreground">
                  {[row.owner, row.variety, row.truck].filter(Boolean).join(" · ")}
                </div>
                <div className="mt-1 text-xs text-muted-foreground">
                  {t("Silo:")} <span className="text-foreground">{row.places}</span> ·{" "}
                  {t("Started:")}{" "}
                  <span className="text-foreground">{fmtDateTime(row.startedAt)}</span>
                </div>
              </div>
              <div className="shrink-0 text-right text-sm">
                <div className="text-xs text-muted-foreground">{t("Quantity received")}</div>
                {row.completedAt ? (
                  <div className="font-mono font-medium">{ton(row.received)}</div>
                ) : (
                  <>
                    <div className="font-mono font-medium">{t("After weighing")}</div>
                    <div className="text-xs text-muted-foreground">
                      {t("Gross:")} {ton(row.gross)}
                    </div>
                  </>
                )}
              </div>
            </div>
          ))}
        </div>
      )}
    </Card>
  );
}
