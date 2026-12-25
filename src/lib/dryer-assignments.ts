export type DryerPlantBatchEntry = {
  sessionId: string;
  plantBatchId: string | null;
  plantBatchNumber: number | string | null | undefined;
  quantity: number;
  process: string | null;
  variety: string | null;
};

type HoldingRow = {
  dryer_id?: unknown;
  plant_batch_id?: unknown;
  quantity?: unknown;
  status?: unknown;
  transferred_at?: unknown;
};

type PlantBatchRow = {
  id?: unknown;
  drying_session_id?: unknown;
  plant_batch_number?: number | string | null;
  process?: string | null;
  variety?: string | null;
};

/**
 * The plant batches waiting in a dryer. A load that came through Issue to Dryer is found by its
 * drying session; one that arrived straight from intake or another machine has no session events
 * and is found by its open holding entry, so the card never says "No plant batches" over grain.
 */
export function plantBatchesInDryer(input: {
  dryerId: string;
  sessionEntries: DryerPlantBatchEntry[];
  holdings: HoldingRow[];
  plantBatchById: Map<string, PlantBatchRow>;
  /** What the dryer was loaded with, used when the plant batch does not name it. */
  loaded?: { process?: string | null; variety?: string | null };
}): DryerPlantBatchEntry[] {
  const listed = new Set(
    input.sessionEntries.flatMap((entry) =>
      [entry.plantBatchId, entry.sessionId].filter(Boolean).map(String),
    ),
  );
  const direct = new Map<string, DryerPlantBatchEntry>();

  input.holdings.forEach((holding) => {
    const plantBatchId = holding.plant_batch_id ? String(holding.plant_batch_id) : "";
    const quantity = Number(holding.quantity ?? 0);
    if (
      String(holding.dryer_id ?? "") !== input.dryerId ||
      holding.status !== "open" ||
      !holding.transferred_at ||
      !plantBatchId ||
      !(quantity > 0)
    ) {
      return;
    }
    const plantBatch = input.plantBatchById.get(plantBatchId);
    const sessionId = String(plantBatch?.drying_session_id ?? "").trim() || plantBatchId;
    if (!plantBatch || listed.has(plantBatchId) || listed.has(sessionId)) return;

    const existing = direct.get(plantBatchId);
    if (existing) {
      existing.quantity += quantity;
      return;
    }
    direct.set(plantBatchId, {
      sessionId,
      plantBatchId,
      plantBatchNumber: plantBatch.plant_batch_number,
      quantity,
      process: plantBatch.process || input.loaded?.process || null,
      variety: plantBatch.variety || input.loaded?.variety || null,
    });
  });

  return [...input.sessionEntries, ...direct.values()].sort(
    (a, b) => Number(a.plantBatchNumber ?? 0) - Number(b.plantBatchNumber ?? 0),
  );
}
