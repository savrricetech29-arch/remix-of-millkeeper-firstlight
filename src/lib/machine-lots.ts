// What a cooker or boiler holds, as the mismatch check sees it.

export type MachineLot = {
  variety?: unknown;
  process?: unknown;
  batchId: string | null;
  quantity?: unknown;
};

type Row = Record<string, any>;

/** A batch still in its machine: issued, being cooked, finished, or partly unloaded. */
const IN_MACHINE = ["issued", "cooking", "completed", "unloading"];

/**
 * The grain inside one cooker or boiler: the batch being cooked or waiting to be unloaded,
 * and the loads that have arrived and are waiting to start. A batch counts from the moment
 * it is issued until it is unloaded, whether or not its transfer in has been completed.
 */
export function machineLots(input: {
  machineId: unknown;
  operations: readonly Row[];
  /** Open holding entries: loads waiting in a machine. */
  holdings: readonly Row[];
  plantBatches: readonly Row[];
  /** The variety and process a batch is recorded with. */
  describe: (operation: Row) => { variety?: unknown; process?: unknown };
}): MachineLot[] {
  const id = String(input.machineId ?? "");
  if (!id) return [];
  const batches = input.operations
    .filter(
      (operation) =>
        String(operation["cooker_id"]) === id && IN_MACHINE.includes(operation["status"]),
    )
    .map((operation) => ({ ...input.describe(operation), batchId: String(operation["id"]) }));
  const waiting = input.holdings
    .filter(
      (entry) =>
        String(entry["cooker_id"]) === id &&
        entry["plant_batch_id"] &&
        (entry["status"] === undefined || entry["status"] === "open"),
    )
    .map((entry) => {
      const plantBatch = input.plantBatches.find(
        (batch) => String(batch["id"]) === String(entry["plant_batch_id"]),
      );
      return {
        variety: plantBatch?.["variety"],
        process: plantBatch?.["process"],
        batchId: String(entry["plant_batch_id"]),
        quantity: entry["quantity"],
      };
    });
  return [...batches, ...waiting];
}

/**
 * The grain inside one dryer: loads waiting to be dried, and the batch that is drying or has
 * been dried and not fully unloaded. The dried batch carries its drying, so grain that was
 * dried is never compared as fresh.
 */
export function dryerLots(input: {
  dryerId: unknown;
  /** Loads waiting in a dryer, open or still on their way in. */
  holdings: readonly Row[];
  plantBatches: readonly Row[];
  driedBatches: readonly Row[];
  /** Loads recorded only as an issue to the dryer, with their variety and process. */
  issued: readonly MachineLot[];
}): MachineLot[] {
  const id = String(input.dryerId ?? "");
  if (!id) return [];
  const waiting = input.holdings
    .filter(
      (entry) =>
        String(entry["dryer_id"]) === id &&
        entry["plant_batch_id"] &&
        (entry["status"] === "open" || entry["status"] === "pending"),
    )
    .map((entry) => {
      const plantBatch = input.plantBatches.find(
        (batch) => String(batch["id"]) === String(entry["plant_batch_id"]),
      );
      return {
        variety: plantBatch?.["variety"],
        process: plantBatch?.["process"],
        batchId: String(entry["plant_batch_id"]),
        quantity: entry["quantity"],
      };
    });
  const dried = input.driedBatches
    .filter((batch) => {
      const left =
        batch["remaining_quantity"] ??
        Number(batch["total_quantity"] || 0) - Number(batch["unloaded_quantity"] || 0);
      return String(batch["dryer_id"]) === id && Number(left) > 0.0001;
    })
    .map((batch) => ({
      variety: batch["variety"],
      process: batch["process"],
      batchId: String(batch["id"]),
      quantity: batch["remaining_quantity"],
    }));
  const known = new Set([...waiting, ...dried].map((lot) => lot.batchId));
  const issued = input.issued.filter((lot) => !lot.batchId || !known.has(String(lot.batchId)));
  return [...dried, ...waiting, ...issued];
}
