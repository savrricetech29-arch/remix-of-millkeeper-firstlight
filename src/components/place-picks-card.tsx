import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ChevronDown } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { currentUserId } from "@/lib/db";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from "@/components/ui/collapsible";
import { useLanguage } from "@/lib/language";
import { DestinationRow } from "@/components/transfer-rules-card";
import { DESTINATION_TYPES, PLACE_TYPE_LABELS, type TransferRule } from "@/lib/transfer-rules";
import { PLACE_PICKS, isDefaultPlacePick, placePickKinds, type PlacePick } from "@/lib/place-picks";
import { PLACE_PICKS_QUERY_KEY, usePlacePicks } from "@/lib/use-place-picks";

type Unit = { id: string; name: string; type: string };

/** Settings: the places Sales may load from and Issue to Production may load into. */
export function PlacePicksCards() {
  const { t } = useLanguage();
  const picks = usePlacePicks();
  const { data: units = [] } = useQuery({
    queryKey: ["transfer-rule-units"],
    staleTime: 30_000,
    queryFn: async (): Promise<Unit[]> => {
      const { data, error } = await supabase
        .from("storage_places")
        .select("id, name, type")
        .in("type", [...DESTINATION_TYPES])
        .order("name");
      if (error) throw error;
      return (data ?? []).map((row) => ({
        id: String(row.id),
        name: String(row.name),
        type: String(row.type),
      }));
    },
  });

  return (
    <section aria-labelledby="place-picks-heading">
      <h2 id="place-picks-heading" className="mb-1 mt-8 text-lg font-semibold">
        {t("Sales and Issue to Production places")}
      </h2>
      <p className="mb-3 text-sm text-muted-foreground">
        {t(
          "Choose which places Sales may load from and Issue to Production may load into. Switch a kind on to use all of its units; open it to keep only some. Only these show as choices on those screens.",
        )}
      </p>
      <div className="grid gap-3">
        {PLACE_PICKS.map((pick) => (
          <PickCard key={pick.key} pick={pick} rule={picks[pick.key]} units={units} />
        ))}
      </div>
    </section>
  );
}

function PickCard({ pick, rule, units }: { pick: PlacePick; rule: TransferRule; units: Unit[] }) {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const usual = isDefaultPlacePick(pick.key, rule);
  const kinds = placePickKinds(pick.key);

  const save = useMutation({
    mutationFn: async (next: TransferRule | null) => {
      if (next === null) {
        const { error } = await supabase
          .from("transfer_destination_rules")
          .delete()
          .eq("source_type", pick.key);
        if (error) throw error;
        return;
      }
      const userId = await currentUserId();
      const { data: saved, error } = await supabase
        .from("transfer_destination_rules")
        .upsert({
          source_type: pick.key,
          destination_types: next.types,
          excluded_ids: next.excluded,
          updated_by: userId,
          updated_at: new Date().toISOString(),
        })
        .select("source_type");
      if (error) throw error;
      if (!saved || saved.length === 0) throw new Error("not saved");
    },
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: PLACE_PICKS_QUERY_KEY });
      toast.success(t("Places saved"));
    },
    onError: () =>
      toast.error(t("Could not save the places. Check that you have the Settings tab.")),
  });

  const chosen = kinds.filter((type) => rule.types.includes(type));
  const summary =
    chosen.length === 0
      ? t("Nothing allowed")
      : chosen.map((type) => t(PLACE_TYPE_LABELS[type] ?? type)).join(", ");

  return (
    <Card className="p-4" data-testid={`place-pick-${pick.key}`}>
      <Collapsible open={open} onOpenChange={setOpen}>
        <div className="grid grid-cols-[minmax(0,1fr)_auto] items-start gap-2">
          <CollapsibleTrigger asChild>
            <button
              type="button"
              className="grid min-w-0 grid-cols-[auto_minmax(0,1fr)] items-start gap-2 rounded-md text-left outline-hidden focus-visible:ring-3 focus-visible:ring-ring"
            >
              <ChevronDown
                aria-hidden
                className={`mt-1 size-4 shrink-0 transition-transform ${open ? "rotate-180" : ""}`}
              />
              <span className="min-w-0">
                <span className="block font-semibold">{t(pick.title)}</span>
                <span className="block text-sm text-muted-foreground">{summary}</span>
              </span>
            </button>
          </CollapsibleTrigger>
          <Button
            type="button"
            variant="outline"
            size="sm"
            className="shrink-0"
            disabled={usual || save.isPending}
            onClick={() => save.mutate(null)}
          >
            {t("Reset")}
          </Button>
        </div>

        <CollapsibleContent>
          <p className="mt-3 text-sm text-muted-foreground">
            {t("Used in")}: {t(pick.where)}
          </p>
          <ul className="mt-2 grid gap-2">
            {kinds.map((type) => (
              <DestinationRow
                key={type}
                sourceKey={pick.key}
                type={type}
                rule={rule}
                units={units.filter((unit) => unit.type === type)}
                busy={save.isPending}
                onChange={(next) => save.mutate(next)}
              />
            ))}
          </ul>
          <p className="mt-3 text-xs text-muted-foreground">{t(pick.note)}</p>
        </CollapsibleContent>
      </Collapsible>
    </Card>
  );
}
