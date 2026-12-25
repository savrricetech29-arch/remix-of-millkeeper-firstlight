// How an issue from a paddy silo to a dryer is split over the batches in the silo,
// in the shape the `start_drying_batch` database function takes. Shared by the Plant's
// Issue to Dryer screen and the Silos transfer so both record the same thing.

export type DryerSourceAllocation = {
  source_silo_id: string;
  source_type: string;
  source_batch_id: string | null;
  source_issue_id: string | null;
  quantity: number;
};

/** Takes `quantity` from the silo's batches in the order given, oldest first. */
export function dryerSourceAllocations(
  entries: readonly any[],
  siloId: string,
  quantity: number,
): DryerSourceAllocation[] {
  let remaining = Number(quantity || 0);
  const rows: DryerSourceAllocation[] = [];
  entries.forEach((entry: any) => {
    if (remaining <= 0.0001) return;
    const take = Number(
      Math.min(remaining, Number(entry.remainingQty ?? entry.quantity ?? 0)).toFixed(3),
    );
    if (take <= 0) return;
    const sourceType = entry.sourceType || "paddy_batch";
    rows.push({
      source_silo_id: siloId,
      source_type: sourceType,
      source_batch_id: entry.sourceBatchId || entry.batchId || null,
      source_issue_id: sourceType === "paddy_batch" ? (entry.sourceItem?.id ?? null) : null,
      quantity: take,
    });
    remaining -= take;
  });
  if (remaining > 0.0001) {
    // Stock in the silo beyond what the batch records cover still moves with the last batch.
    const last = rows[rows.length - 1];
    if (last) {
      last.quantity = Number((last.quantity + remaining).toFixed(3));
    } else {
      rows.push({
        source_silo_id: siloId,
        source_type: "silo_allocation",
        source_batch_id: null,
        source_issue_id: null,
        quantity: Number(remaining.toFixed(3)),
      });
    }
  }
  return rows;
}

/**
 * One silo split over several destinations: each destination's share of the silo's
 * batches, oldest first, so no batch quantity is handed out twice.
 */
export function splitSourceAllocations(
  entries: readonly any[],
  siloId: string,
  quantities: readonly number[],
): DryerSourceAllocation[][] {
  const left = entries.map((entry: any) => Number(entry.remainingQty ?? entry.quantity ?? 0));
  return quantities.map((quantity) => {
    const rows = dryerSourceAllocations(
      entries.map((entry: any, index) => ({ ...entry, remainingQty: left[index] })),
      siloId,
      quantity,
    );
    let remaining = Number(quantity || 0);
    left.forEach((available, index) => {
      const take = Math.min(available, remaining);
      left[index] = Number((available - take).toFixed(3));
      remaining -= take;
    });
    return rows;
  });
}

export function newDryingSessionId(): string {
  return `session-${Date.now()}-${Math.random().toString(36).slice(2, 9)}`;
}

type DriedBatchRow = {
  id: unknown;
  total_quantity?: unknown;
  unloaded_quantity?: unknown;
  remaining_quantity?: unknown;
};
type PendingUnloadRow = { dried_plant_batch_id?: unknown; unload_quantity?: unknown };

/**
 * Splits an unload of `quantity` over a dryer's finished drying batches in the order
 * given, leaving out what is already on its way out. Null when they do not hold enough.
 */
export function planDryerUnload(
  dried: readonly DriedBatchRow[],
  pending: readonly PendingUnloadRow[],
  quantity: number,
): Array<{ driedBatchId: string; quantity: number }> | null {
  let remaining = Number(quantity || 0);
  const plan: Array<{ driedBatchId: string; quantity: number }> = [];
  for (const batch of dried) {
    if (remaining <= 0.0001) break;
    const left =
      batch.remaining_quantity != null
        ? Number(batch.remaining_quantity)
        : Number(batch.total_quantity || 0) - Number(batch.unloaded_quantity || 0);
    const onItsWay = pending
      .filter((row) => String(row.dried_plant_batch_id) === String(batch.id))
      .reduce((sum, row) => sum + Number(row.unload_quantity || 0), 0);
    const take = Number(Math.min(remaining, left - onItsWay).toFixed(3));
    if (take <= 0) continue;
    plan.push({ driedBatchId: String(batch.id), quantity: take });
    remaining -= take;
  }
  return remaining > 0.0001 || plan.length === 0 ? null : plan;
}
