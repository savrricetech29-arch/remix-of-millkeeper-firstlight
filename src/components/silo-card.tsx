import { Card } from "@/components/ui/card";
import { BatchHistory, BatchProcessDone } from "@/components/batch-history";
import { MillBatchReportLink } from "@/components/mill-batch-report";
import { isMillBatchName } from "@/lib/mill-batches";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { SiloDisplayGraphic } from "@/components/silo-display-graphic";
import { sentenceCaseProcess, ton } from "@/lib/format";
import { useEffect, useMemo, useState } from "react";
import { doneSignature } from "@/lib/grain-mismatch";
import { doneSeconds, processDoneText, storedProcessDone } from "@/lib/process-done";
import { useDoneSequences } from "@/lib/use-done-sequences";
import { Lock } from "lucide-react";
import {
  busyReason,
  fillPercent,
  getPendingActivityQuantity,
  getStatusTone,
  isStorageLocationHolding,
  restingStatus,
  STATUS_TONE_CLASSES,
} from "@/lib/storage-activity";
import type { StorageRecentActivity } from "@/lib/storage-recent-activity";
import { useLanguage } from "@/lib/language";
import { getIntlLocale } from "@/lib/language-settings";

/** Each name once, in the order first seen, leaving out blanks; a mixed load's "A, B" counts as A and B. */
function uniqueLabels(values: Array<string | null | undefined>): string[] {
  return Array.from(
    new Set(
      values
        .flatMap((value) => String(value ?? "").split(","))
        .map((value) => value.trim())
        .filter(Boolean),
    ),
  );
}

export interface InventoryEntry {
  id: string;
  quantity: number;
  variety?: string;
  processStage?: string;
  processDone?: string;
  /** The dried or cooked batch this stock came out of, for its full drying and cooking history. */
  historyBatchId?: string | null;
  /** False while the stock is still waiting for its next step, so only finished stages are listed. */
  historyIncludeCurrent?: boolean;
  /** What a godown lot holds (Paddy, Rice, Husk, …). */
  product?: string;
  sourceLabel?: string;
  lotNumber?: string;
  loadedAt?: string | number | null;
  unloadedAt?: string | number | null;
  loading_started_at?: string | number | null;
  loading_ended_at?: string | number | null;
  unloading_started_at?: string | number | null;
  unloaded_at?: string | number | null;
  analysisRecords?: Array<Record<string, any>>;
  recent_activity_label?: string | null;
  recent_activity_at?: string | number | null;
  unloading_ended_at?: string | number | null;
}

export interface SiloCardProps {
  recent_activity_label?: string | null;
  recent_activity_at?: string | number | null;
  id: string;
  name: string;
  type: string;
  quantity: number;
  capacity: number | null;
  processes?: string[];
  varieties?: string[];
  activity?: string;
  recentActivity?: StorageRecentActivity | null;
  loadedAtProp?: string | number | null;
  inventory?: InventoryEntry[];
  isSelected?: boolean;
  selectionOrder?: number | null;
  onClick?: () => void;
  viewMode?: "boxes" | "graphics";
  siloGraphicType?: "paddy_silo" | "dryer" | "cooker" | string;
  graphicHeight?: string;
  graphicWidth?: string;
  loading_qty_qtl?: number | string | null;
  loading_process?: string | null;
  loading_variety?: string | null;
  drying_qty?: number | string | null;
  drying_status?: string | null;
  unloading_qty?: number | string | null;
  movement_variety?: string | null;
  movement_process?: string | null;
  movement_source_name?: string | null;
  movement_destination_name?: string | null;
  loading_started_at?: string | number | null;
  loaded_at?: string | number | null;
  drying_started_at?: string | number | null;
  drying_completed_at?: string | number | null;
  unloading_started_at?: string | number | null;
  unloaded_at?: string | number | null;
  activity_quantity?: number | string | null;
  total_run_time_seconds?: number | null;
  emptyMetadataLabel?: string;
  processDoneLabel?: string;
  emptyActivityLabel?: string | null;
  isSelectable?: boolean;
  /** The move that holds this place, when another transfer has locked it. */
  lockWorkflow?: string | null;
  /**
   * Drawn inside another card that already has the border, the status and the batch
   * details: only the name, the drawing and the figures are shown.
   */
  embedded?: boolean;
}

export function SiloCard({
  id,
  name,
  type,
  quantity,
  capacity,
  processes = [],
  varieties = [],
  activity = "",
  recentActivity = null,
  inventory = [],
  loadedAtProp = null,
  isSelected = false,
  selectionOrder = null,
  onClick,
  viewMode = "graphics",
  siloGraphicType = "paddy_silo",
  graphicHeight = "h-[155px]",
  graphicWidth = "w-[92px]",
  loading_qty_qtl,
  loading_process,
  loading_variety,
  drying_qty,
  drying_status,
  unloading_qty,
  movement_variety = null,
  movement_process = null,
  movement_destination_name = null,
  loading_started_at,
  loaded_at,
  drying_started_at,
  drying_completed_at,
  unloading_started_at,
  unloaded_at,
  activity_quantity = null,
  total_run_time_seconds = null,
  emptyMetadataLabel = "",
  processDoneLabel = "",
  emptyActivityLabel = null,
  isSelectable = true,
  lockWorkflow = null,
  embedded = false,
  recent_activity_label = null,
  recent_activity_at = null,
}: SiloCardProps) {
  const { t } = useLanguage();
  // A place that is busy or held by another move cannot be chosen; its card says why.
  const blockedBy = busyReason({ activity, dryingStatus: drying_status, lockWorkflow });
  const canSelect =
    isSelectable && !lockWorkflow && isStorageLocationHolding(activity, drying_status);
  const clickable = canSelect && Boolean(onClick);
  const blockedNote =
    blockedBy && isSelectable && (onClick || lockWorkflow)
      ? `${t("Busy")}: ${t(blockedBy)} — ${t("it can be chosen once this is finished. VIEW BATCH still shows what is inside.")}`
      : undefined;
  const [liveRuntimeSeconds, setLiveRuntimeSeconds] = useState(total_run_time_seconds);
  const [flipped, setFlipped] = useState(false);
  const filled = Number(quantity || 0);
  const capacityNum = capacity != null ? Number(capacity) : null;
  const pendingQty = getPendingActivityQuantity({
    quantity,
    capacity,
    activity_status: activity,
    loading_qty_qtl,
    drying_status,
    drying_qty,
    unloading_qty,
  });
  const available = capacityNum != null ? Math.max(0, capacityNum - filled - pendingQty) : null;
  const fillPercentage = fillPercent(filled, capacityNum);
  const latestEntry =
    inventory.slice().sort((a, b) => {
      const aTime = a.loadedAt ? new Date(a.loadedAt).getTime() : 0;
      const bTime = b.loadedAt ? new Date(b.loadedAt).getTime() : 0;
      return bTime - aTime;
    })[0] ?? null;
  const clean = (value: unknown) => {
    const text = String(value ?? "").trim();
    return text && !["—", "None", "null", "undefined"].includes(text) ? text : "";
  };
  const inventoryVarieties = Array.from(
    new Set(inventory.map((entry) => entry.variety).filter((value) => value && value !== "—")),
  );
  const inventoryProcesses = Array.from(
    new Set(inventory.map((entry) => entry.processStage).filter((value) => value && value !== "—")),
  );
  const movementMetadata = recentActivity?.metadata ?? {};
  const movementMetadataVariety = clean(movementMetadata.variety) || clean(loading_variety);
  const movementMetadataProcess = clean(movementMetadata.process) || clean(loading_process);
  const isMovement =
    ["loading", "unloading"].includes(String(activity).toLowerCase()) ||
    ["loading_started", "loaded", "unloading_started", "unloaded"].includes(
      recentActivity?.eventType ?? "",
    );
  const isEmptySilo = filled <= 0;
  // An empty place only describes a batch while one is on its way in or out, not the last one it held.
  const isActiveMovement =
    ["loading", "unloading"].includes(String(activity).toLowerCase()) ||
    ["loading_started", "unloading_started"].includes(recentActivity?.eventType ?? "");
  // A silo holding mixed batches names every process and variety inside it, not just the first.
  const displayVarieties = isEmptySilo ? [] : uniqueLabels(inventoryVarieties);
  const displayProcesses = isEmptySilo
    ? []
    : uniqueLabels(inventoryProcesses.map((process) => sentenceCaseProcess(process)));
  const metadataVarieties = isEmptySilo
    ? isActiveMovement && movementMetadataVariety
      ? [movementMetadataVariety]
      : []
    : inventoryVarieties.length
      ? displayVarieties
      : isMovement && movementMetadataVariety
        ? [movementMetadataVariety]
        : varieties;
  const metadataProcesses = isEmptySilo
    ? isActiveMovement && movementMetadataProcess
      ? [sentenceCaseProcess(movementMetadataProcess)]
      : []
    : inventoryProcesses.length
      ? displayProcesses
      : isMovement && movementMetadataProcess
        ? [sentenceCaseProcess(movementMetadataProcess)]
        : uniqueLabels(processes.map((process) => sentenceCaseProcess(process)));
  const latestLoadedAt = inventory.reduce<number | null>((latest, entry) => {
    if (!entry.loadedAt) return latest;
    const timestamp =
      typeof entry.loadedAt === "number" ? entry.loadedAt : new Date(entry.loadedAt).getTime();
    if (Number.isNaN(timestamp)) return latest;
    if (latest == null || timestamp > latest) return timestamp;
    return latest;
  }, null);

  const toValidTimestamp = (value: string | number | null | undefined): number | null => {
    if (value == null || value === "") return null;
    const timestamp = typeof value === "number" ? value : new Date(value).getTime();
    return Number.isNaN(timestamp) ? null : timestamp;
  };

  const externalLoadedFromProp = toValidTimestamp(loadedAtProp);
  const effectiveLatestLoadedAt = externalLoadedFromProp ?? latestLoadedAt;

  function formatTonValue(n: number | null): string {
    if (n == null) return "—";
    return n.toLocaleString(getIntlLocale(), { maximumFractionDigits: 2 });
  }

  function formatTonFromQtl(n: number | null): string {
    if (n == null) return "—";
    return Number(n || 0).toLocaleString(getIntlLocale(), { maximumFractionDigits: 2 });
  }

  function formatLoadedAt(value: string | number | null | undefined): string {
    if (!value) return "—";
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return String(value);
    return date.toLocaleString(getIntlLocale(), {
      timeZone: "Asia/Kolkata",
      day: "2-digit",
      month: "2-digit",
      year: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
    });
  }

  function formatDuration(seconds: number | null | undefined): string {
    const totalSeconds = Math.max(0, Math.floor(Number(seconds) || 0));
    const hours = Math.floor(totalSeconds / 3600);
    const minutes = Math.floor((totalSeconds % 3600) / 60);
    const remainingSeconds = totalSeconds % 60;
    return [hours, minutes, remainingSeconds]
      .map((value) => String(value).padStart(2, "0"))
      .join(":");
  }

  // Stock that was dried or cooked earlier carries its own process times with it.
  const resolvedProcessDoneLabel =
    processDoneLabel ||
    [...inventory]
      .sort((a, b) => new Date(b.loadedAt || 0).getTime() - new Date(a.loadedAt || 0).getTime())
      .find((entry) => entry.processDone)?.processDone ||
    "";
  const processDoneRows = [storedProcessDone(resolvedProcessDoneLabel)].filter(Boolean);
  const doneWords = (done: Parameters<typeof doneSeconds>[0]) =>
    processDoneText(doneSeconds(done)) || t("Fresh");

  // What each batch inside has been through, in order: "Dried (1h) → Cooked (2h)".
  const heldEntries = inventory.filter((entry) => Number(entry.quantity || 0) > 0);
  const doneByBatch = useDoneSequences(
    heldEntries.flatMap((entry) => (entry.historyBatchId ? [String(entry.historyBatchId)] : [])),
  );
  const heldDone = heldEntries.map((entry, index) => ({
    id: entry.id,
    label: entry.sourceLabel || entry.lotNumber || `${t("Batch")} ${index + 1}`,
    // Stock with no drying or cooking behind it is fresh; a history still loading is not known yet.
    done: entry.historyBatchId ? doneByBatch.get(String(entry.historyBatchId)) : [],
  }));
  const doneKnown = heldDone.every((entry) => entry.done !== undefined);
  const mixedDone =
    doneKnown && new Set(heldDone.map((entry) => doneSignature(entry.done ?? []))).size > 1;
  const singleRoute =
    doneKnown &&
    !mixedDone &&
    // A machine's card is given the times of the load it is running; a storage place reads
    // its batches' own history, the same record every other screen shows.
    (!processDoneLabel || !["dryer", "cooker", "boiler"].includes(siloGraphicType)) &&
    heldDone.some((entry) => (entry.done ?? []).length > 0)
      ? doneWords(
          [...heldDone].sort((a, b) => (b.done ?? []).length - (a.done ?? []).length)[0]?.done ??
            [],
        )
      : "";
  const mixedBadge =
    mixedDone || metadataVarieties.length > 1 || metadataProcesses.length > 1 ? (
      <Badge
        variant="outline"
        className="mt-0.5 border-warning bg-warning/15 px-1.5 py-0 text-[10px] font-semibold text-foreground"
      >
        {t("Mixed batches")}
      </Badge>
    ) : null;
  // Only a card that could otherwise be chosen explains why it cannot be.
  const busyBadge =
    blockedBy && isSelectable && (onClick || lockWorkflow) ? (
      <Badge
        variant="outline"
        data-testid="silo-card-busy"
        className="mt-0.5 gap-1 border-foreground/30 bg-background px-1.5 py-0 text-[10px] font-semibold text-foreground"
      >
        <Lock aria-hidden className="size-3" />
        {t("Busy")}: {t(blockedBy)}
      </Badge>
    ) : null;
  const processDoneFront = mixedDone ? (
    <>
      <div className="font-semibold">
        {t("Mixed")} ({heldDone.length} {t("batches")})
      </div>
      {heldDone.map((entry) => (
        <div key={entry.id}>
          {entry.label}: {doneWords(entry.done ?? [])}
        </div>
      ))}
    </>
  ) : singleRoute ? (
    <div>{singleRoute}</div>
  ) : processDoneRows.length === 0 && doneKnown && heldEntries.length > 0 ? (
    // Batches with nothing done yet say so, the same word their details show.
    <div>{t("Fresh")}</div>
  ) : (
    processDoneRows.map((row) => <div key={row}>{row}</div>)
  );

  const activityLine = useMemo(() => {
    const currentActivity = clean(activity).toLowerCase();
    const currentDryingStatus = clean(drying_status).toLowerCase();
    const phase = currentActivity || currentDryingStatus;
    const isLoading = phase === "loading";
    const isUnloading = phase === "unloading";
    const isDrying = phase === "drying";
    const isBoiling = phase === "boiling";
    const isCooking = phase === "cooking";
    const isCurrentMovementEvent =
      recentActivity?.eventType === "loading_started" ||
      recentActivity?.eventType === "unloading_started";
    const metadata = recentActivity?.metadata ?? {};
    const inventoryMetadata = inventory.reduce(
      (resolved, entry) => {
        const entryVariety = clean(entry.variety);
        const entryProcess = clean(entry.processStage);
        if (!entryVariety || !entryProcess) return { variety: "", process: "" };
        if (!resolved.variety && !resolved.process) {
          return { variety: entryVariety, process: entryProcess };
        }
        return resolved.variety === entryVariety && resolved.process === entryProcess
          ? resolved
          : { variety: "", process: "" };
      },
      { variety: "", process: "" },
    );
    const variety = clean(movement_variety) || inventoryMetadata.variety;
    const processValue = clean(movement_process) || inventoryMetadata.process;
    const process = processValue ? sentenceCaseProcess(processValue) : "";
    const quantityValue = isLoading
      ? (loading_qty_qtl ?? (isCurrentMovementEvent ? recentActivity?.quantity : null))
      : isUnloading
        ? (unloading_qty ??
          drying_qty ??
          (isCurrentMovementEvent ? recentActivity?.quantity : null))
        : null;
    const quantity = Number(quantityValue);
    const quantityText =
      Number.isFinite(quantity) && quantity > 0
        ? quantity.toLocaleString(getIntlLocale(), { maximumFractionDigits: 2 })
        : "";
    const details = [quantityText, variety, process].filter(Boolean);

    if (isLoading) {
      const source = isCurrentMovementEvent
        ? clean(recentActivity?.sourceName) || clean(metadata.source_name)
        : "";
      const destination = isCurrentMovementEvent
        ? clean(recentActivity?.destinationName) || clean(metadata.destination_name)
        : "";
      return [
        "Loading",
        source && `From: ${source}`,
        destination && `To: ${destination}`,
        ...details,
      ]
        .filter(Boolean)
        .join(" • ");
    }
    if (isUnloading) {
      const source = isCurrentMovementEvent
        ? clean(recentActivity?.sourceName) || clean(metadata.source_name)
        : "";
      const destination = isCurrentMovementEvent
        ? clean(recentActivity?.destinationName) ||
          clean(metadata.destination_name) ||
          clean(movement_destination_name)
        : "";
      return [
        "Unloading",
        source && `From: ${source}`,
        destination && `To: ${destination}`,
        ...details,
      ]
        .filter(Boolean)
        .join(" • ");
    }
    if (isDrying) return `Drying • Total Dry Time: ${formatDuration(liveRuntimeSeconds)}`;
    if (isBoiling) return `Boiling • Total Boil Time: ${formatDuration(liveRuntimeSeconds)}`;
    if (isCooking) return `Cooking • Total Cook Time: ${formatDuration(liveRuntimeSeconds)}`;
    // At rest: a place with nothing inside is Empty, not Holding.
    return t(restingStatus(filled));
  }, [
    filled,
    activity,
    drying_qty,
    drying_status,
    inventory,
    liveRuntimeSeconds,
    loading_qty_qtl,
    movement_process,
    movement_destination_name,
    movement_variety,
    recentActivity,
    unloading_qty,
  ]);

  const recentActivityLine = useMemo(() => {
    if (!recentActivity) return null;

    const metadata = recentActivity.metadata ?? {};
    const getMetadataText = (...keys: string[]) => {
      for (const key of keys) {
        const value = String(metadata[key] ?? "").trim();
        if (value && !["—", "null", "undefined"].includes(value)) return value;
      }
      return "";
    };
    const quantity =
      recentActivity.quantity == null || recentActivity.quantity <= 0
        ? ""
        : `${recentActivity.quantity.toLocaleString(getIntlLocale(), { maximumFractionDigits: 2 })} ${recentActivity.unit || "ton"}`;
    const isLoading = [
      "loading_started",
      "loaded",
      "cooking_started",
      "cooking_completed",
    ].includes(recentActivity.eventType);
    const isUnloading = ["unloading_started", "unloaded"].includes(recentActivity.eventType);
    const movement =
      recentActivity.eventType === "loading_started"
        ? "Loading"
        : recentActivity.eventType === "unloading_started"
          ? "Unloading"
          : recentActivity.eventType === "loaded"
            ? "Loaded"
            : recentActivity.eventType === "cooking_started" ||
                recentActivity.eventType === "cooking_completed"
              ? "Loaded"
              : recentActivity.eventType === "unloaded"
                ? "Unloaded"
                : "";
    const source = clean(recentActivity.sourceName) || getMetadataText("source_name", "from");
    const destination =
      clean(recentActivity.destinationName) || getMetadataText("destination_name", "to");
    const variety = getMetadataText("variety", "source_variety");
    const processValue = getMetadataText("process", "source_process");
    const process = processValue ? sentenceCaseProcess(processValue) : "";
    const details = [
      movement,
      source && `From: ${source}`,
      destination && `To: ${destination}`,
      quantity,
      variety,
      process,
    ].filter(Boolean);

    return [
      "Recent",
      ...(details.length > 0 ? details : [recentActivity.label]),
      formatLoadedAt(recentActivity.timestamp),
    ]
      .filter(Boolean)
      .join(" • ");
  }, [recentActivity]);

  useEffect(() => {
    setLiveRuntimeSeconds(total_run_time_seconds);
    if (
      !["drying", "cooking", "boiling"].includes(String(activity).toLowerCase()) ||
      total_run_time_seconds == null
    )
      return;

    const timerId = window.setInterval(() => {
      setLiveRuntimeSeconds((current) => (current == null ? current : current + 1));
    }, 1000);
    return () => window.clearInterval(timerId);
  }, [activity, total_run_time_seconds]);

  function getSiloStatus(quantity: number, capacity: number | null): string {
    if (capacity === null) return "Unknown";
    if (quantity === 0) return "Empty";
    const fillPercentage = Math.round((quantity / capacity) * 100);
    if (fillPercentage < 25) return "Low";
    if (fillPercentage < 75) return "Medium";
    return "Full";
  }

  const showSelectionBadge = isSelected && selectionOrder != null;
  const toneClass =
    STATUS_TONE_CLASSES[
      getStatusTone({ activity, dryingStatus: drying_status, quantity, placeType: siloGraphicType })
    ];

  // The batch details sit on top of the card front, so the card keeps its size
  // when VIEW BATCH is tapped; longer details scroll inside it.
  const backFace = flipped ? (
    <Card
      className="absolute inset-0 z-20 cursor-default overflow-y-auto border border-primary bg-white p-3 opacity-100"
      onClick={(event) => event.stopPropagation()}
    >
      <div className="sticky -top-3 z-10 -mx-3 -mt-3 flex items-start justify-between gap-2 border-b border-border bg-white px-3 pb-2 pt-3">
        <div>
          <div className="text-sm font-semibold leading-tight">{name}</div>
          <div className="text-[10px] text-muted-foreground">
            {t("Current input batch details")}
          </div>
        </div>
        <Button
          type="button"
          size="sm"
          variant="outline"
          className="thumb-bar h-7 px-2 text-[10px]"
          onClick={() => setFlipped(false)}
        >
          {t("BACK")}
        </Button>
      </div>
      <div className="mt-3 space-y-2 text-[11px]">
        {inventory.length > 0 ? (
          inventory.map((entry) => (
            <div key={entry.id} className="rounded border border-border bg-slate-50 p-2">
              <div className="font-semibold">
                {entry.sourceLabel || entry.lotNumber || t("Batch")}
              </div>
              <div>
                {t("Quantity")}: {formatTonValue(Number(entry.quantity || 0))}
              </div>
              {entry.product ? (
                <div>
                  {t("Product")}: {t(entry.product)}
                </div>
              ) : null}
              <div>
                {t("Process")}: {sentenceCaseProcess(entry.processStage) || "—"}
              </div>
              <div>
                {t("Process Done")}:{" "}
                {entry.historyBatchId && doneByBatch.get(String(entry.historyBatchId))
                  ? doneWords(doneByBatch.get(String(entry.historyBatchId)) ?? [])
                  : storedProcessDone(entry.processDone) ||
                    (entry.historyBatchId ? (
                      <BatchProcessDone batchId={entry.historyBatchId} />
                    ) : (
                      // Stock with no drying or cooking behind it is fresh, as on the front.
                      t("Fresh")
                    ))}
              </div>
              <div>
                {t("Variety")}: {entry.variety || "—"}
              </div>
              {isMillBatchName(entry.sourceLabel) ? (
                // A Mill Batch holds several paddy batches: their reports open from a link.
                <MillBatchReportLink name={entry.sourceLabel} className="mt-1 text-[11px]" />
              ) : entry.historyBatchId ? (
                <BatchHistory
                  batchId={entry.historyBatchId}
                  includeCurrent={entry.historyIncludeCurrent !== false}
                  showTotals={false}
                  className="mt-2"
                />
              ) : entry.analysisRecords?.length ? (
                <div className="mt-2 border-t border-border pt-2">
                  <div className="font-semibold">{t("Analysis")}</div>
                  {entry.analysisRecords.map((record, index) => (
                    <div key={`${entry.id}-analysis-${index}`} className="text-muted-foreground">
                      {(
                        {
                          before: "Before Drying",
                          during: "During Drying",
                          after: "After Drying",
                        } as Record<string, string>
                      )[String(record.stage)] ||
                        record.stage ||
                        "—"}
                      : Broken {record.broken ?? "—"}% · Rice {record.rice ?? "—"}% · Discolour{" "}
                      {record.discolour_grain ?? "—"}% · Moisture {record.moisture ?? "—"}%
                    </div>
                  ))}
                </div>
              ) : null}
            </div>
          ))
        ) : (
          <div className="text-muted-foreground">{t("No current input batch.")}</div>
        )}
      </div>
    </Card>
  ) : null;

  if (viewMode === "boxes") {
    return (
      <Card
        className={`relative p-3 transition ${
          clickable ? "cursor-pointer hover:shadow-lg" : blockedNote ? "cursor-not-allowed" : ""
        } ${!canSelect && !flipped ? "opacity-70" : ""} ${
          isSelected ? "border-2 border-primary bg-primary/10" : toneClass
        }`}
        onClick={canSelect ? onClick : undefined}
        aria-disabled={!canSelect}
        title={blockedNote}
      >
        {showSelectionBadge ? (
          <div className="absolute right-2 top-2 z-10">
            <Badge className="h-6 min-w-6 rounded-full bg-primary px-1.5 text-[11px] font-semibold text-primary-foreground shadow-sm">
              {selectionOrder}
            </Badge>
          </div>
        ) : null}
        <div className="flex items-center justify-between gap-2">
          <div>
            <div className="text-sm font-semibold leading-tight">{name}</div>
            <div className="text-[10px] text-muted-foreground">{type}</div>
            {mixedBadge}
            {busyBadge}
          </div>
          <div className="text-[10px] text-muted-foreground">
            {capacityNum != null ? `${fillPercentage}%` : "—"}
          </div>
        </div>
        <div className="mt-3 grid grid-cols-2 gap-x-3 gap-y-2 text-[11px]">
          <div>
            <div className="text-[10px] font-semibold text-muted-foreground">{t("Capacity")}</div>
            <div className="leading-snug">
              {capacityNum != null ? (
                formatTonValue(capacityNum)
              ) : (
                <span
                  title={t(
                    "Capacity not set — edit this silo in Storage → Silos to configure capacity",
                  )}
                  className="underline decoration-dotted cursor-help"
                >
                  {t("Set capacity")}
                </span>
              )}
            </div>
          </div>
          <div>
            <div className="text-[10px] font-semibold text-muted-foreground">{t("Process")}</div>
            <div className="leading-snug">
              {metadataProcesses.length > 0 ? metadataProcesses.join(", ") : emptyMetadataLabel}
            </div>
          </div>
          <div>
            <div className="text-[10px] font-semibold text-muted-foreground">{t("Filled")}</div>
            <div className="leading-snug">{formatTonValue(filled)}</div>
          </div>
          <div>
            <div className="text-[10px] font-semibold text-muted-foreground">{t("Variety")}</div>
            <div className="leading-snug">
              {metadataVarieties.length > 0 ? metadataVarieties.join(", ") : emptyMetadataLabel}
            </div>
          </div>
          <div>
            <div className="text-[10px] font-semibold text-muted-foreground">{t("Space left")}</div>
            <div className="leading-snug">{formatTonValue(available)}</div>
          </div>
          <div>
            <div className="text-[10px] font-semibold text-muted-foreground">
              {t("Process Done")}
            </div>
            <div className="leading-snug">{processDoneFront}</div>
          </div>
        </div>
        <div className="mt-3 border-t border-border pt-2 text-center text-[11px] font-semibold text-foreground">
          {activityLine}
        </div>
        {recentActivityLine ? (
          <div className="mt-1 text-center text-[10px] font-normal text-muted-foreground">
            {recentActivityLine}
          </div>
        ) : null}
        <Button
          type="button"
          size="sm"
          variant="outline"
          className="thumb-bar mt-2 w-full h-7 text-[10px]"
          onClick={(event) => {
            event.stopPropagation();
            setFlipped(true);
          }}
        >
          {t("VIEW BATCH")}
        </Button>
        {backFace}
      </Card>
    );
  }

  return (
    <Card
      className={
        embedded
          ? "relative border-0 bg-transparent p-0 shadow-none"
          : `relative p-2 transition ${
              clickable ? "cursor-pointer hover:shadow-lg" : blockedNote ? "cursor-not-allowed" : ""
            } ${!canSelect && !flipped ? "opacity-70" : ""} ${
              isSelected ? "border-2 border-primary bg-primary/10" : toneClass
            }`
      }
      onClick={!embedded && canSelect ? onClick : undefined}
      aria-disabled={embedded ? undefined : !canSelect}
      title={embedded ? undefined : blockedNote}
    >
      {showSelectionBadge ? (
        <div className="absolute right-2 top-2 z-10">
          <Badge className="h-6 min-w-6 rounded-full bg-primary px-1.5 text-[11px] font-semibold text-primary-foreground shadow-sm">
            {selectionOrder}
          </Badge>
        </div>
      ) : null}
      <div className="flex items-start justify-between gap-1">
        <div>
          <div className="text-xs font-semibold leading-tight">{name}</div>
          <div className="text-[10px] text-muted-foreground">{type}</div>
          {mixedBadge}
          {busyBadge}
        </div>
        <div className="text-[10px] text-muted-foreground">
          {capacityNum != null ? `${fillPercentage}%` : "—"}
        </div>
      </div>

      <div className="mt-0.5 grid grid-cols-[minmax(0,auto)_minmax(0,1fr)] gap-1">
        <div className="flex items-center justify-center">
          <SiloDisplayGraphic
            id={`silo-card-${id}`}
            type={siloGraphicType}
            fill={fillPercentage}
            className={`${graphicHeight} ${graphicWidth}`}
          />
        </div>
        <div className="flex flex-col gap-0">
          <div className="grid grid-cols-2 gap-x-2 gap-y-1.5 text-[11px]">
            <div className="grid gap-0.5">
              <div className="text-[10px] font-bold text-muted-foreground">{t("Capacity")}</div>
              <div className="leading-snug font-normal">
                {capacityNum != null ? (
                  formatTonValue(capacityNum)
                ) : (
                  <span
                    title={t(
                      "Capacity not set — edit this silo in Storage → Silos to configure capacity",
                    )}
                    className="underline decoration-dotted cursor-help"
                  >
                    {t("Set capacity")}
                  </span>
                )}
              </div>
            </div>
            <div className="grid gap-0.5">
              <div className="text-[10px] font-bold text-muted-foreground">{t("Process")}</div>
              <div className="leading-snug font-normal">
                {metadataProcesses.length > 0 ? metadataProcesses.join(", ") : emptyMetadataLabel}
              </div>
            </div>
            <div className="grid gap-0.5">
              <div className="text-[10px] font-bold text-muted-foreground">{t("Filled")}</div>
              <div className="leading-snug font-normal">{formatTonValue(filled)}</div>
            </div>
            <div className="grid gap-0.5">
              <div className="text-[10px] font-bold text-muted-foreground">{t("Variety")}</div>
              <div className="leading-snug font-normal">
                {metadataVarieties.length > 0 ? metadataVarieties.join(", ") : emptyMetadataLabel}
              </div>
            </div>
            <div className="grid gap-0.5">
              <div className="text-[10px] font-bold text-muted-foreground">{t("Space left")}</div>
              <div className="leading-snug font-normal">{formatTonValue(available)}</div>
            </div>
            <div className="grid gap-0.5">
              <div className="text-[10px] font-bold text-muted-foreground">{t("Process Done")}</div>
              <div className="leading-snug font-normal">{processDoneFront}</div>
            </div>
          </div>
          {embedded ? null : (
            <>
              <div className="mt-2 border-t border-border pt-2 text-center text-[11px] font-semibold text-foreground">
                {activityLine}
              </div>
              {recentActivityLine ? (
                <div className="mt-1 text-center text-[10px] font-normal text-muted-foreground">
                  {recentActivityLine}
                </div>
              ) : null}
              <Button
                type="button"
                size="sm"
                variant="outline"
                className="thumb-bar mt-2 w-full h-7 text-[10px]"
                onClick={(event) => {
                  event.stopPropagation();
                  setFlipped(true);
                }}
              >
                {t("VIEW BATCH")}
              </Button>
            </>
          )}
        </div>
      </div>
      {embedded ? null : backFace}
    </Card>
  );
}
