import { useEffect, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { ChevronDown, Plus, X } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { currentUserId } from "@/lib/db";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from "@/components/ui/collapsible";
import { Input } from "@/components/ui/input";
import { useLanguage } from "@/lib/language";
import {
  ADJUSTMENT_SOURCES,
  MAX_ADJUSTMENT_REASONS,
  MAX_REASON_LENGTH,
  cleanReasons,
  reasonsError,
  reasonsFor,
  type AdjustmentDirection,
  type AdjustmentReasonRow,
  type AdjustmentReasons,
} from "@/lib/transfer-adjustments";
import { ADJUSTMENT_REASONS_QUERY_KEY, useAdjustmentReasons } from "@/lib/use-adjustment-reasons";

const DIRECTIONS: Array<{ key: AdjustmentDirection; title: string; add: string }> = [
  { key: "deduct", title: "Deduction reasons", add: "Add deduction reason" },
  { key: "add", title: "Addition reasons", add: "Add addition reason" },
];

/** Settings: the deduction and addition reasons offered when each kind of place is emptied. */
export function AdjustmentReasonsCards() {
  const { t } = useLanguage();
  const rows = useAdjustmentReasons();
  return (
    <section aria-labelledby="adjustment-reasons-heading">
      <h2 id="adjustment-reasons-heading" className="mb-1 mt-8 text-lg font-semibold">
        {t("Deduction and addition reasons")}
      </h2>
      <p className="mb-3 text-sm text-muted-foreground">
        {t(
          "Grain can be lost or gained while it moves. Choose the reasons offered on an active batch when each kind of place is emptied. Add, rename or remove them here.",
        )}
      </p>
      <div className="grid gap-3">
        {ADJUSTMENT_SOURCES.map((source) => (
          <ReasonsCard key={source.key} sourceKey={source.key} title={source.title} rows={rows} />
        ))}
      </div>
    </section>
  );
}

function ReasonsCard({
  sourceKey,
  title,
  rows,
}: {
  sourceKey: string;
  title: string;
  rows: AdjustmentReasonRow[];
}) {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const saved = reasonsFor(rows, [sourceKey]);
  const savedText = JSON.stringify(saved);
  const [draft, setDraft] = useState<AdjustmentReasons>(saved);
  const usual = !rows.some((row) => row.source_type === sourceKey);

  // Follow what is saved whenever it changes (first load, a save, a reset).
  useEffect(() => {
    setDraft(JSON.parse(savedText) as AdjustmentReasons);
  }, [savedText]);

  const error = reasonsError(draft.deduct) ?? reasonsError(draft.add);
  const changed =
    JSON.stringify({ deduct: cleanReasons(draft.deduct), add: cleanReasons(draft.add) }) !==
    savedText;

  const save = useMutation({
    mutationFn: async (next: AdjustmentReasons | null) => {
      if (next === null) {
        const { error: failed } = await supabase
          .from("adjustment_reasons")
          .delete()
          .eq("source_type", sourceKey);
        if (failed) throw failed;
        return;
      }
      const userId = await currentUserId();
      const { data: done, error: failed } = await supabase
        .from("adjustment_reasons")
        .upsert(
          DIRECTIONS.map((direction) => ({
            source_type: sourceKey,
            direction: direction.key,
            reasons: cleanReasons(next[direction.key]),
            updated_by: userId,
            updated_at: new Date().toISOString(),
          })),
        )
        .select("source_type");
      if (failed) throw failed;
      if (!done || done.length === 0) throw new Error("not saved");
    },
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ADJUSTMENT_REASONS_QUERY_KEY });
      toast.success(t("Reasons saved"));
    },
    onError: () =>
      toast.error(t("Could not save the reasons. Check that you have the Settings tab.")),
  });

  const setList = (direction: AdjustmentDirection, list: string[]) =>
    setDraft((current) => ({ ...current, [direction]: list }));
  const summary = `${saved.deduct.length} ${t("deduction")} · ${saved.add.length} ${t("addition")}`;

  return (
    <Card className="p-4" data-testid={`adjustment-reasons-${sourceKey}`}>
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
                  {t("From")} {t(title)}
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
          <div className="mt-3 grid gap-4 sm:grid-cols-2">
            {DIRECTIONS.map((direction) => {
              const list = draft[direction.key];
              return (
                <div
                  key={direction.key}
                  className="space-y-2"
                  data-testid={`reasons-${sourceKey}-${direction.key}`}
                >
                  <div className="text-sm font-medium">{t(direction.title)}</div>
                  {list.length === 0 ? (
                    <p className="text-sm text-muted-foreground">{t("No reasons")}</p>
                  ) : null}
                  {list.map((reason, index) => (
                    <div key={index} className="grid grid-cols-[minmax(0,1fr)_auto] gap-2">
                      <Input
                        aria-label={`${t(direction.title)} ${index + 1}`}
                        value={reason}
                        maxLength={MAX_REASON_LENGTH}
                        className="h-9"
                        onChange={(event) =>
                          setList(
                            direction.key,
                            list.map((item, at) => (at === index ? event.target.value : item)),
                          )
                        }
                      />
                      <Button
                        type="button"
                        variant="ghost"
                        size="icon"
                        className="size-9"
                        aria-label={`${t("Remove")} ${reason}`}
                        onClick={() =>
                          setList(
                            direction.key,
                            list.filter((_item, at) => at !== index),
                          )
                        }
                      >
                        <X aria-hidden className="size-4" />
                      </Button>
                    </div>
                  ))}
                  <Button
                    type="button"
                    variant="outline"
                    size="sm"
                    disabled={list.length >= MAX_ADJUSTMENT_REASONS}
                    onClick={() => setList(direction.key, [...list, ""])}
                  >
                    <Plus aria-hidden className="size-4" />
                    {t(direction.add)}
                  </Button>
                </div>
              );
            })}
          </div>
          {error ? <p className="mt-3 text-sm text-destructive">{t(error)}</p> : null}
          <div className="mt-3 flex justify-end">
            <Button
              type="button"
              size="sm"
              disabled={!changed || Boolean(error) || save.isPending}
              onClick={() => save.mutate(draft)}
            >
              {t("Save reasons")}
            </Button>
          </div>
        </CollapsibleContent>
      </Collapsible>
    </Card>
  );
}
