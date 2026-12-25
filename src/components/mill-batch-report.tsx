import { storedProcessDone } from "@/lib/process-done";
import { useState } from "react";
import { ActiveTransferAdjustments } from "@/components/transfer-adjustments";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { BatchHistory } from "@/components/batch-history";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { fmtDateTime } from "@/lib/format";
import { useLanguage } from "@/lib/language";
import { isMillBatchName, millProcessParts } from "@/lib/mill-batches";
import { processLabel } from "@/lib/processes";
import { useProcesses } from "@/lib/use-processes";
import { PLACE_KIND_LABELS } from "@/lib/storage-moves";

const ANALYSIS_STAGES: Record<string, string> = {
  before: "Before milling",
  during: "During milling",
  after: "After milling",
};

/** "Raw Rice + Steam Rice" for a Mill Batch that mixed processes. */
export function millProcessText(process: unknown): string {
  const parts = millProcessParts(process).map((part) => processLabel(part));
  return parts.length > 0 ? parts.join(" + ") : "—";
}

/**
 * The link on stock that is a Mill Batch (MB1, MB2, ...): opens the report of every paddy
 * batch that went into it, each with its drying, boiling and steaming times and analysis.
 * Renders nothing for stock that is not a Mill Batch.
 */
export function MillBatchReportLink({
  name,
  className = "",
}: {
  name: unknown;
  className?: string;
}) {
  const { t } = useLanguage();
  const [open, setOpen] = useState(false);
  if (!isMillBatchName(name)) return null;
  const batchName = String(name).trim().toUpperCase();
  return (
    // A window opened from a card must not also select or flip the card under it.
    <span data-no-card-flip="true" onClick={(event) => event.stopPropagation()}>
      <Button
        type="button"
        variant="link"
        className={`h-auto whitespace-normal p-0 text-left text-xs ${className}`}
        onClick={() => setOpen(true)}
      >
        {t("View related paddy batches report")}
      </Button>
      <Dialog open={open} onOpenChange={setOpen}>
        <DialogContent className="max-h-[90vh] max-w-3xl overflow-y-auto">
          <DialogHeader>
            <DialogTitle>
              {batchName} — {t("related paddy batches report")}
            </DialogTitle>
            <DialogDescription>
              {t("Every paddy batch that went into this Mill Batch, with what was done to it.")}
            </DialogDescription>
          </DialogHeader>
          {open ? <MillBatchReport name={batchName} /> : null}
        </DialogContent>
      </Dialog>
    </span>
  );
}

function MillBatchReport({ name }: { name: string }) {
  const { t } = useLanguage();
  useProcesses();
  const {
    data: batch,
    isPending,
    isError,
  } = useQuery({
    queryKey: ["mill-batch-report", name],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("mill_transfers")
        .select(
          "id, batch_number, quantity, variety, process, status, issued_at, completed_at, storage_places(name), mill_batch_sources(id, quantity, batch_name, variety, process, process_done, lot_number, plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_batches(batch_number, owner_name)), mill_batch_destinations(storage_place_id, id, quantity, storage_places(name, type)), mill_analysis_records(id, stage, broken, rice, discolour_grain, moisture, created_at)",
        )
        .eq("batch_number", name)
        .maybeSingle();
      if (error) throw error;
      return data;
    },
  });

  if (isPending) return <p className="text-sm text-muted-foreground">{t("Loading…")}</p>;
  if (isError)
    return <p className="text-sm text-destructive">{t("The report could not be loaded.")}</p>;
  if (!batch)
    return (
      <p className="text-sm text-muted-foreground">
        {t("No record of this Mill Batch was found.")}
      </p>
    );

  const sources = [...(batch.mill_batch_sources ?? [])].sort(
    (a, b) => Number(b.quantity) - Number(a.quantity),
  );
  const destinations = batch.mill_batch_destinations ?? [];
  const analyses = [...(batch.mill_analysis_records ?? [])].sort(
    (a, b) => new Date(a.created_at ?? 0).getTime() - new Date(b.created_at ?? 0).getTime(),
  );

  return (
    <div className="space-y-4 text-sm">
      <dl className="grid gap-3 rounded-md border border-border bg-muted/50 p-3 sm:grid-cols-4">
        <div>
          <dt className="text-xs text-muted-foreground">{t("Into the mill")}</dt>
          <dd className="font-medium">
            {Number(batch.quantity)} {t("ton")}
          </dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">{t("Variety")}</dt>
          <dd className="font-medium">{batch.variety || "—"}</dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">{t("Process")}</dt>
          <dd className="font-medium">{millProcessText(batch.process)}</dd>
        </div>
        <div>
          <dt className="text-xs text-muted-foreground">{t("Issued")}</dt>
          <dd className="font-medium">
            {fmtDateTime(batch.issued_at)}
            {batch.storage_places?.name ? ` · ${batch.storage_places.name}` : ""}
          </dd>
        </div>
      </dl>

      <div>
        <div className="font-semibold">{t("Rice stored in")}</div>
        {destinations.length > 0 ? (
          <ul className="mt-1 list-disc pl-5">
            {destinations.map((destination) => (
              <li key={destination.id}>
                {destination.storage_places?.name ?? "—"}
                {destination.storage_places?.type
                  ? ` (${t(PLACE_KIND_LABELS[destination.storage_places.type] ?? destination.storage_places.type)})`
                  : ""}{" "}
                · {Number(destination.quantity)} {t("ton")}
              </li>
            ))}
          </ul>
        ) : (
          <p className="mt-1 text-muted-foreground">{t("Still going through the mill.")}</p>
        )}
      </div>

      <ActiveTransferAdjustments
        workflow="mill"
        workflowId={batch.id}
        sourceTypes={["mill"]}
        done
        destinations={destinations.map((destination) => ({
          id: String(destination.storage_place_id ?? ""),
          name: destination.storage_places?.name ?? "—",
          quantity: Number(destination.quantity),
        }))}
      />

      {analyses.length > 0 ? (
        <div>
          <div className="font-semibold">{t("Mill analysis")}</div>
          <ul className="mt-1 space-y-1 text-muted-foreground">
            {analyses.map((record) => (
              <li key={record.id}>
                {t(ANALYSIS_STAGES[String(record.stage)] ?? String(record.stage ?? "—"))}:{" "}
                {t("Broken")} {record.broken ?? "—"}% · {t("Rice")} {record.rice ?? "—"}% ·{" "}
                {t("Discolour")} {record.discolour_grain ?? "—"}% · {t("Moisture")}{" "}
                {record.moisture ?? "—"}%
              </li>
            ))}
          </ul>
        </div>
      ) : null}

      <div className="space-y-3">
        <div className="font-semibold">
          {t("Paddy batches inside")} ({sources.length})
        </div>
        {sources.map((source) => {
          const historyId =
            source.cooked_plant_batch_id ?? source.dried_plant_batch_id ?? source.plant_batch_id;
          return (
            <section
              key={source.id}
              className="rounded-md border border-border p-3"
              data-testid="mill-batch-source"
            >
              <div className="flex flex-wrap items-baseline justify-between gap-2">
                <h3 className="font-semibold">
                  {source.paddy_batches?.batch_number ?? t("Paddy batch")}
                  {source.batch_name ? ` · ${source.batch_name}` : ""}
                </h3>
                <span className="font-medium">
                  {Number(source.quantity)} {t("ton")}
                </span>
              </div>
              <dl className="mt-2 grid gap-2 text-xs sm:grid-cols-4">
                <div>
                  <dt className="text-muted-foreground">{t("Variety")}</dt>
                  <dd>{source.variety || "—"}</dd>
                </div>
                <div>
                  <dt className="text-muted-foreground">{t("Process")}</dt>
                  <dd>{processLabel(source.process)}</dd>
                </div>
                <div>
                  <dt className="text-muted-foreground">{t("Process Done")}</dt>
                  <dd>{storedProcessDone(source.process_done) || "—"}</dd>
                </div>
                <div>
                  <dt className="text-muted-foreground">{t("Owner / Lot")}</dt>
                  <dd>
                    {[source.paddy_batches?.owner_name, source.lot_number]
                      .filter(Boolean)
                      .join(" · ") || "—"}
                  </dd>
                </div>
              </dl>
              {historyId ? (
                <BatchHistory batchId={historyId} includeCurrent className="mt-3" />
              ) : source.process_done ? null : (
                <p className="mt-2 text-xs text-muted-foreground">
                  {t("This paddy was not dried, boiled or steamed before milling.")}
                </p>
              )}
            </section>
          );
        })}
      </div>
    </div>
  );
}
