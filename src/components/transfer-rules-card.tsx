import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ChevronDown } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { currentUserId } from "@/lib/db";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from "@/components/ui/collapsible";
import { Switch } from "@/components/ui/switch";
import { useLanguage } from "@/lib/language";
import {
  DESTINATION_TYPES,
  PLACE_TYPE_LABELS,
  TRANSFER_SOURCES,
  isDefaultTransferRule,
  setDestinationType,
  setDestinationUnit,
  type TransferRule,
  type TransferSource,
} from "@/lib/transfer-rules";
import { TRANSFER_RULES_QUERY_KEY, useTransferRules } from "@/lib/use-transfer-rules";

type Unit = { id: string; name: string; type: string };

/** Settings: where grain may be moved to from each kind of container. */
export function TransferRulesCards() {
  const { t } = useLanguage();
  const rules = useTransferRules();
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
    <section aria-labelledby="transfer-rules-heading">
      <h2 id="transfer-rules-heading" className="mb-1 mt-8 text-lg font-semibold">
        {t("Allowed destinations")}
      </h2>
      <p className="mb-3 text-sm text-muted-foreground">
        {t(
          "Open a kind of container and choose where its grain may be moved to. Every kind of container can be picked; open one to keep only some of its units. Only these show as choices in Silos and Plant, in Issue, Unload and Unload / Transfer alike.",
        )}
      </p>
      <div className="grid gap-3">
        {TRANSFER_SOURCES.map((source) => (
          <SourceCard key={source.key} source={source} rule={rules[source.key]} units={units} />
        ))}
      </div>
    </section>
  );
}

function SourceCard({
  source,
  rule,
  units,
}: {
  source: TransferSource;
  rule: TransferRule;
  units: Unit[];
}) {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const usual = isDefaultTransferRule(source.key, rule);

  const save = useMutation({
    mutationFn: async (next: TransferRule | null) => {
      if (next === null) {
        const { error } = await supabase
          .from("transfer_destination_rules")
          .delete()
          .eq("source_type", source.key);
        if (error) throw error;
        return;
      }
      const userId = await currentUserId();
      const { data: saved, error } = await supabase
        .from("transfer_destination_rules")
        .upsert({
          source_type: source.key,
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
      await queryClient.invalidateQueries({ queryKey: TRANSFER_RULES_QUERY_KEY });
      toast.success(t("Destinations saved"));
    },
    onError: () =>
      toast.error(t("Could not save the destinations. Check that you have the Settings tab.")),
  });

  const chosen = DESTINATION_TYPES.filter((type) => rule.types.includes(type));
  const summary =
    chosen.length === 0
      ? t("Nothing allowed")
      : chosen.map((type) => t(PLACE_TYPE_LABELS[type] ?? type)).join(", ");

  return (
    <Card className="p-4" data-testid={`transfer-source-${source.key}`}>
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
                <span className="block font-semibold">
                  {t("From")} {t(source.title)}
                </span>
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
            {t("Used in")}: {t(source.where)}
          </p>
          <ul className="mt-2 grid gap-2">
            {DESTINATION_TYPES.map((type) => (
              <DestinationRow
                key={type}
                sourceKey={source.key}
                type={type}
                rule={rule}
                units={units.filter((unit) => unit.type === type)}
                busy={save.isPending}
                onChange={(next) => save.mutate(next)}
              />
            ))}
          </ul>
        </CollapsibleContent>
      </Collapsible>
    </Card>
  );
}

export function DestinationRow({
  sourceKey,
  type,
  rule,
  units,
  busy,
  onChange,
}: {
  sourceKey: string;
  type: string;
  rule: TransferRule;
  units: Unit[];
  busy: boolean;
  onChange: (next: TransferRule) => void;
}) {
  const { t } = useLanguage();
  const [open, setOpen] = useState(false);
  const on = rule.types.includes(type);
  const label = t(PLACE_TYPE_LABELS[type] ?? type);
  const switchId = `transfer-${sourceKey}-${type}`;
  const included = units.filter((unit) => !rule.excluded.includes(unit.id)).length;

  return (
    <li className="rounded-md border border-border p-3">
      <Collapsible open={on && open} onOpenChange={setOpen}>
        <div className="grid grid-cols-[minmax(0,1fr)_auto_auto] items-center gap-3">
          <div className="min-w-0">
            <label htmlFor={switchId} className="font-medium">
              {label}
            </label>
          </div>
          {on ? (
            <CollapsibleTrigger asChild>
              <Button
                type="button"
                variant="ghost"
                size="sm"
                className="shrink-0"
                aria-label={`${label}: ${t("choose units")}`}
              >
                {included}/{units.length}
                <ChevronDown
                  aria-hidden
                  className={`size-4 transition-transform ${open ? "rotate-180" : ""}`}
                />
              </Button>
            </CollapsibleTrigger>
          ) : (
            <span />
          )}
          <Switch
            id={switchId}
            checked={on}
            disabled={busy}
            onCheckedChange={(checked) =>
              onChange(
                setDestinationType(
                  rule,
                  type,
                  checked,
                  units.map((unit) => unit.id),
                ),
              )
            }
          />
        </div>
        <CollapsibleContent>
          {units.length > 0 ? (
            <div className="mt-2 flex flex-wrap gap-2" role="group" aria-label={label}>
              {units.map((unit) => {
                const kept = !rule.excluded.includes(unit.id);
                return (
                  <Button
                    key={unit.id}
                    type="button"
                    size="sm"
                    variant={kept ? "secondary" : "outline"}
                    aria-pressed={kept}
                    disabled={busy}
                    className={kept ? "" : "text-muted-foreground line-through"}
                    onClick={() => onChange(setDestinationUnit(rule, unit.id, !kept))}
                  >
                    {unit.name}
                  </Button>
                );
              })}
            </div>
          ) : (
            <p className="mt-1 text-sm text-muted-foreground">{t("None set up yet.")}</p>
          )}
        </CollapsibleContent>
      </Collapsible>
    </li>
  );
}
