import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { fmtDateTime, formatDurationHHMMSS, ton, sentenceCaseProcess } from "@/lib/format";
import {
  STEP_EQUIPMENT,
  doneRuns,
  minutesText,
  planText,
  processPlan,
  routeReview,
  stepTimeText,
} from "@/lib/processes";
import { useProcesses } from "@/lib/use-processes";
import { doneSequence } from "@/lib/grain-mismatch";
import { doneSeconds, processDoneText } from "@/lib/process-done";
import { useDoneSequences } from "@/lib/use-done-sequences";
import { useLanguage } from "@/lib/language";

type HistoryRun = {
  run_number: number | null;
  process_done: "dry" | "boil" | "steam";
  started_at: string | null;
  ended_at: string | null;
  seconds: number;
};

type HistoryAnalysis = {
  id: string;
  stage: string | null;
  broken: number | null;
  rice: number | null;
  discolour_grain: number | null;
  moisture: number | null;
  created_at: string | null;
};

type HistoryStage = {
  stage_id: string;
  kind: "dry" | "cook";
  label: string;
  depth: number;
  process: string | null;
  variety: string | null;
  quantity: number | null;
  started_at: string | null;
  runs: HistoryRun[];
  analyses: HistoryAnalysis[];
  adjustments?: HistoryAdjustment[];
};

type HistoryAdjustment = {
  id: string;
  direction: "deduct" | "add";
  reason: string;
  quantity: number;
  base_quantity: number | null;
  received_quantity: number | null;
  source: string | null;
  destination: string | null;
};

const RUN_LABELS: Record<HistoryRun["process_done"], string> = {
  dry: "Dry",
  boil: "Boil",
  steam: "Steam",
};

/** A measured share with its sign, or a dash when it was left blank. */
function pct(value: number | string | null | undefined) {
  return value == null || value === "" ? "—" : `${value}%`;
}

function analysisStageLabel(stage: string | null, kind: HistoryStage["kind"], stageLabel = "") {
  // A stage done in a boiler is labelled "Boiling Batch N" by the database.
  const step = kind === "dry" ? "Drying" : stageLabel.startsWith("Boiling") ? "Boiling" : "Cooking";
  if (stage === "before") return `Before ${step}`;
  if (stage === "during") return `During ${step}`;
  if (stage === "after") return `After ${step}`;
  return stage ? sentenceCaseProcess(stage) : "—";
}

function stageTotals(stage: HistoryStage, t: (text: string) => string) {
  const totals = new Map<HistoryRun["process_done"], number>();
  stage.runs.forEach((run) => {
    totals.set(run.process_done, (totals.get(run.process_done) ?? 0) + Number(run.seconds || 0));
  });
  return Array.from(totals.entries())
    .map(([name, seconds]) => `${t(RUN_LABELS[name])} ${formatDurationHHMMSS(seconds)}`)
    .join(" • ");
}

/** What a batch has been through so far, in the wording every screen shares. */
export function BatchProcessDone({ batchId }: { batchId: string | null | undefined }) {
  const done = useDoneSequences(batchId ? [String(batchId)] : []).get(String(batchId ?? ""));
  return <>{(done ? processDoneText(doneSeconds(done)) : "") || "—"}</>;
}

/**
 * Everything a batch has been through before now: each earlier drying and cooking stage
 * with its runs, times and analysis. Works for a plant batch, a dried batch, a cooking
 * batch or a cooker load, however many times the paddy has been dried and cooked.
 */
export function BatchHistory({
  batchId,
  includeCurrent = false,
  showTotals = true,
  title,
  className = "",
}: {
  batchId: string | null | undefined;
  /** Also list the stage the batch itself belongs to, for stock that has left that stage. */
  includeCurrent?: boolean;
  showTotals?: boolean;
  title?: string;
  className?: string;
}) {
  useProcesses();
  const { t } = useLanguage();
  const { data: stages = [], isError } = useQuery({
    queryKey: ["batch-history", batchId],
    enabled: Boolean(batchId),
    queryFn: async () => {
      const { data, error } = await supabase.rpc("batch_history", {
        p_batch_id: batchId as string,
      });
      if (error) throw error;
      return (Array.isArray(data) ? data : []) as unknown as HistoryStage[];
    },
    refetchInterval: 15000,
  });
  const shown = stages.filter((stage) => includeCurrent || stage.depth > 0);
  // Read from the same stages as the list below, so the two can never disagree.
  const doneSoFar = showTotals
    ? processDoneText(doneSeconds(doneSequence(stages as Parameters<typeof doneSequence>[0])))
    : "";
  // Planned versus done, only for a process the mill gave a planned route.
  const plan = processPlan(stages.find((stage) => stage.process)?.process);
  const route = plan.route;
  const progress = route.length > 0 ? routeReview(plan, doneRuns(stages)) : [];
  // A history that could not be read says so; it must not look like a batch with no history.
  const loadFailed = isError && (
    <div className="text-destructive" role="alert">
      {t("Batch history could not be loaded.")}
    </div>
  );
  if (shown.length === 0 && !doneSoFar && progress.length === 0) {
    if (!isError) return null;
    return (
      <div
        className={`rounded-md border border-slate-200 bg-white/80 p-2 text-[11px] ${className}`}
      >
        {loadFailed}
      </div>
    );
  }

  return (
    <div className={`rounded-md border border-slate-200 bg-white/80 p-2 text-[11px] ${className}`}>
      <div className="font-semibold uppercase tracking-wide text-slate-700">
        {title ?? t(includeCurrent ? "Batch History" : "Earlier Stages")}
      </div>
      {loadFailed}
      {doneSoFar && (
        <div className="mt-1">
          <span className="text-muted-foreground">{t("Process done so far")}:</span> {doneSoFar}
        </div>
      )}
      {route.length > 0 && (
        <div className="mt-1">
          <div>
            <span className="text-muted-foreground">{t("Planned route")}:</span> {planText(plan)}
            {plan.firstDryOptional && route[0] !== "dry" && (
              <span className="text-muted-foreground"> · {t("a drying first is optional")}</span>
            )}
          </div>
          <div>
            <span className="text-muted-foreground">{t("Done so far")}:</span>{" "}
            {progress.length === 0
              ? t("Nothing yet")
              : progress.map((item, index) => (
                  <span key={index}>
                    {index > 0 ? " → " : ""}
                    {STEP_EQUIPMENT[item.step]}
                    {item.firstDry && (
                      <span className="text-muted-foreground"> ({t("optional first drying")})</span>
                    )}
                    {item.extra && (
                      <span className="font-semibold text-amber-700"> ({t("not in plan")})</span>
                    )}
                    {item.offTime && item.planned && (
                      <span className="font-semibold text-amber-700">
                        {" "}
                        ({minutesText(item.seconds / 60)}, {t("plan")} {stepTimeText(item.planned)})
                      </span>
                    )}
                  </span>
                ))}
          </div>
        </div>
      )}
      {shown.length === 0 ? (
        <div className="mt-1 text-muted-foreground">
          {t("No earlier drying or cooking recorded.")}
        </div>
      ) : (
        <div className="mt-2 space-y-2">
          {shown.map((stage) => (
            <div key={stage.stage_id} className="rounded border border-slate-200 bg-slate-50 p-2">
              <div className="flex flex-wrap items-center justify-between gap-x-2">
                <span className="font-semibold">{stage.label}</span>
                <span className="text-muted-foreground">
                  {stageTotals(stage, t) || t("Not run yet")}
                </span>
              </div>
              <div className="text-muted-foreground">
                {sentenceCaseProcess(stage.process) || "—"} · {stage.variety || "—"}
                {stage.quantity != null ? ` · ${ton(stage.quantity)}` : ""}
              </div>
              {stage.runs.map((run, index) => (
                <div key={`${stage.stage_id}-run-${index}`}>
                  {t(RUN_LABELS[run.process_done])} {run.run_number ?? index + 1}:{" "}
                  {run.started_at ? fmtDateTime(run.started_at) : "—"} →{" "}
                  {run.ended_at ? fmtDateTime(run.ended_at) : t("running")} (
                  {formatDurationHHMMSS(Number(run.seconds || 0))})
                </div>
              ))}
              {(stage.adjustments ?? []).length > 0 && (
                <div
                  className="mt-1 border-t border-slate-200 pt-1"
                  data-testid="history-adjustments"
                >
                  {(stage.adjustments ?? []).map((item) => (
                    <div key={item.id}>
                      <span className="font-medium">
                        {t(item.direction === "add" ? "Addition" : "Deduction")}:
                      </span>{" "}
                      {item.direction === "add" ? "+" : "−"}
                      {ton(item.quantity)} · {item.reason}
                      {item.source || item.destination
                        ? ` · ${item.source ?? "—"} → ${item.destination ?? "—"}`
                        : ""}
                    </div>
                  ))}
                </div>
              )}
              {stage.analyses.length > 0 && (
                <div className="mt-1 border-t border-slate-200 pt-1">
                  {stage.analyses.map((record) => (
                    <div key={record.id}>
                      <span className="font-medium">
                        {t(analysisStageLabel(record.stage, stage.kind, stage.label))}:
                      </span>{" "}
                      {t("Broken")} {pct(record.broken)} · {t("Rice")} {pct(record.rice)} ·{" "}
                      {t("Discolour")} {pct(record.discolour_grain)} · {t("Moisture")}{" "}
                      {pct(record.moisture)}
                    </div>
                  ))}
                </div>
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
