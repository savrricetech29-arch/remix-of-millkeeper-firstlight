// The Batch History of a cooker or boiler, read from the machine's own batches.
//
// A load reaches a cooker or boiler either issued from a silo or unloaded into it from another
// machine; the stock rows only record the second kind, so the history is built from the batches
// the machine cooked and the loads still waiting in it.
import type { InventoryEntry } from "./inventory";
import { sentenceCaseProcess } from "./format";

type Row = Record<string, any>;

function toTime(value: unknown) {
  if (value == null || value === "") return null;
  const time = new Date(String(value)).getTime();
  return Number.isFinite(time) && time > 0 ? time : null;
}

function first(value: unknown): Row | undefined {
  return Array.isArray(value) ? value.find(Boolean) : ((value as Row | null) ?? undefined);
}

function times(values: unknown[]) {
  return values.map(toTime).filter((time): time is number => time != null);
}

/** A batch still in its machine: issued, being cooked, finished, or partly unloaded. */
const IN_MACHINE = ["issued", "cooking", "completed", "unloading"];

/** What is left of a batch in its machine; nothing once it is fully unloaded. */
function remainingInMachine(operation: Row): number {
  if (!IN_MACHINE.includes(operation["status"])) return 0;
  const cooked = first(operation["cooked_plant_batches"]);
  const batch = first(operation["cooker_plant_batches"]);
  const left = cooked?.["remaining_quantity"] ?? batch?.["remaining_quantity"];
  return Number(left ?? operation["quantity"] ?? 0);
}

/**
 * What a cooker or boiler holds right now: what is left of each batch still in it, and the
 * loads waiting to start. Each entry carries the batch its history is read from.
 */
export function buildMachineContentEntries(input: {
  machineId: unknown;
  machineType: unknown;
  operations: readonly Row[];
  holdings: readonly Row[];
}): InventoryEntry[] {
  const id = String(input.machineId ?? "");
  if (!id) return [];
  const boiler = input.machineType === "boiler";
  const name = boiler ? "Boiling Batch" : "Cooking Batch";
  const step = boiler ? "Boiling" : "Cooking";

  const batches = input.operations
    .filter((operation) => String(operation["cooker_id"]) === id)
    .map((operation) => ({ operation, quantity: remainingInMachine(operation) }))
    .filter(({ quantity }) => quantity > 0.0005)
    .map(({ operation, quantity }): InventoryEntry => {
      const batch = first(operation["cooker_plant_batches"]);
      const cooked = first(operation["cooked_plant_batches"]);
      const number = batch?.["batch_number"] ?? operation["batch_number"];
      const loadedAt = toTime(operation["transfer_completed_at"]) ?? toTime(operation["issued_at"]);
      return {
        id: `machine-content-${operation["id"]}`,
        lotNumber: "—",
        variety: String(operation["source_variety"] || batch?.["variety"] || "—"),
        quantity,
        processStage: sentenceCaseProcess(
          operation["source_process"] || operation["process"] || batch?.["process"] || "",
        ),
        sourceLabel: number == null ? name : `${name} ${number}`,
        loadedAt,
        unloadedAt: null,
        historyBatchId: String(operation["id"]),
        analysisRecords: [
          ...((batch?.["cooker_analysis_records"] as Row[] | undefined) ?? []),
          ...((cooked?.["cooker_analysis_records"] as Row[] | undefined) ?? []),
        ].map((record) => ({ ...record, analysis_step: step })),
        movementHistory: [],
      };
    });

  const waiting = input.holdings
    .filter((entry) => String(entry["cooker_id"]) === id && entry["status"] === "open")
    .map((entry): InventoryEntry => {
      const plantBatch = first(entry["plant_batches"]);
      const number = plantBatch?.["plant_batch_number"];
      return {
        id: `machine-content-waiting-${entry["id"]}`,
        lotNumber: "—",
        variety: String(plantBatch?.["variety"] || "—"),
        quantity: Number(entry["quantity"] ?? 0),
        processStage: sentenceCaseProcess(plantBatch?.["process"] || ""),
        sourceLabel: number == null ? "Plant Batch" : `Plant Batch ${number}`,
        loadedAt: toTime(entry["transferred_at"]) ?? toTime(entry["entered_at"]),
        unloadedAt: null,
        historyBatchId: entry["plant_batch_id"] ? String(entry["plant_batch_id"]) : null,
        movementHistory: [],
      };
    });

  return [...batches, ...waiting];
}

export function buildMachineHistoryEntries(input: {
  machineId: unknown;
  machineType: unknown;
  /** Batches whose transfer into the machine is complete. */
  operations: readonly Row[];
  /** Loads that arrived from another place, waiting (`open`) or already started (`closed`). */
  holdings: readonly Row[];
}): InventoryEntry[] {
  const id = String(input.machineId ?? "");
  if (!id) return [];
  const boiler = input.machineType === "boiler";
  const holdings = input.holdings.filter((entry) => String(entry["cooker_id"]) === id);

  const batches = input.operations
    .filter(
      (operation) => String(operation["cooker_id"]) === id && operation["transfer_completed_at"],
    )
    .map((operation): InventoryEntry => {
      const batch = first(operation["cooker_plant_batches"]);
      const sources: Row[] = Array.isArray(operation["cooker_operation_sources"])
        ? operation["cooker_operation_sources"]
        : [];
      const plantBatchIds = new Set(
        [operation["plant_batch_id"], ...sources.map((source) => source["plant_batch_id"])]
          .filter(Boolean)
          .map(String),
      );
      // A batch made of loads that arrived from another machine was loaded when they arrived.
      const arrivals = holdings.filter(
        (entry) => entry["status"] !== "open" && plantBatchIds.has(String(entry["plant_batch_id"])),
      );
      const arrivalStarts = times(arrivals.map((entry) => entry["entered_at"]));
      const arrivalEnds = times(
        arrivals.map((entry) => entry["transferred_at"] ?? entry["entered_at"]),
      );
      const loadingEnd = arrivalEnds.length
        ? Math.max(...arrivalEnds)
        : toTime(operation["transfer_completed_at"]);
      const loadingStart = arrivalStarts.length
        ? Math.min(...arrivalStarts)
        : (toTime(operation["issued_at"]) ?? loadingEnd);
      const unloadingEnd = toTime(operation["unload_completed_at"]);
      const unloadingStart = toTime(operation["unload_started_at"]) ?? unloadingEnd;
      const quantity = Number(batch?.["total_quantity"] ?? operation["quantity"] ?? 0);
      // Part of a batch can stay behind after an unload; only what left counts as unloaded.
      const unloaded = Math.max(0, quantity - remainingInMachine(operation));
      const number = batch?.["batch_number"] ?? operation["batch_number"];
      const name = boiler ? "Boiling Batch" : "Cooking Batch";
      const machine = boiler ? "boiler" : "cooker";
      return {
        id: `machine-history-${operation["id"]}`,
        lotNumber: "—",
        variety: String(operation["source_variety"] || batch?.["variety"] || "—"),
        quantity,
        processStage: sentenceCaseProcess(
          operation["source_process"] || operation["process"] || batch?.["process"] || "",
        ),
        sourceLabel: number == null ? name : `${name} ${number}`,
        loadedAt: loadingEnd,
        unloadedAt: unloadingEnd,
        recordedTimes: { loadingStart, loadingEnd, unloadingStart, unloadingEnd },
        movementHistory: [
          {
            id: `machine-history-${operation["id"]}-loaded`,
            label: `Loaded into ${machine}`,
            qty: quantity,
            createdAt: loadingEnd,
          },
          ...(unloadingEnd == null
            ? []
            : [
                {
                  id: `machine-history-${operation["id"]}-unloaded`,
                  label: `Unloaded from ${machine}`,
                  qty: unloaded,
                  createdAt: unloadingEnd,
                },
              ]),
        ],
      };
    });

  const waiting = holdings
    .filter((entry) => entry["status"] === "open")
    .map((entry): InventoryEntry => {
      const plantBatch = first(entry["plant_batches"]);
      const loadingEnd = toTime(entry["transferred_at"]);
      const loadingStart = toTime(entry["entered_at"]) ?? loadingEnd;
      const number = plantBatch?.["plant_batch_number"];
      return {
        id: `machine-history-waiting-${entry["id"]}`,
        lotNumber: "—",
        variety: String(plantBatch?.["variety"] || "—"),
        quantity: Number(entry["quantity"] ?? 0),
        processStage: sentenceCaseProcess(plantBatch?.["process"] || ""),
        sourceLabel: number == null ? "Plant Batch" : `Plant Batch ${number}`,
        loadedAt: loadingEnd ?? loadingStart,
        unloadedAt: null,
        recordedTimes: { loadingStart, loadingEnd, unloadingStart: null, unloadingEnd: null },
        movementHistory: [],
      };
    });

  return [...batches, ...waiting].sort((a, b) => Number(b.loadedAt ?? 0) - Number(a.loadedAt ?? 0));
}
