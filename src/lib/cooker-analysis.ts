/**
 * Analysis shown for one cooker or boiler load, and what a destination holds right now.
 * Shared by the unload preview and the batch cards so both list the same records.
 */

type AnyRecord = Record<string, any>;

function first(value: any) {
  return Array.isArray(value) ? (value[0] ?? null) : (value ?? null);
}

/** When a load began: the app reads `issued_at`, older rows only carry `created_at`. */
function loadStart(operation: AnyRecord | null | undefined) {
  const at = operation?.["issued_at"] ?? operation?.["created_at"];
  return at ? time(at) : Infinity;
}

function time(value: unknown) {
  return new Date((value as string | undefined) ?? 0).getTime();
}

/** Plant batches a load was made from. */
export function loadPlantBatchIds(operation: AnyRecord | null | undefined): string[] {
  if (!operation) return [];
  const sources: AnyRecord[] = Array.isArray(operation["cooker_operation_sources"])
    ? operation["cooker_operation_sources"]
    : [];
  const ids = [operation["plant_batch_id"], ...sources.map((source) => source["plant_batch_id"])]
    .filter((id) => id != null && id !== "")
    .map(String);
  return Array.from(new Set(ids));
}

/**
 * Every analysis saved for a load, oldest first: the ones taken while the grain waited in the
 * machine (saved against its plant batch, before the load existed), the ones saved against the
 * load or its batch, and the whole-batch ones.
 *
 * A plant batch can pass through a machine more than once, so a waiting-stage record belongs
 * to this load only when it was taken after any earlier load of the same batch and no later
 * than this load began.
 */
export function loadAnalysisRecords({
  operation,
  finishedBatch,
  pendingByPlantBatchId,
  operations = [],
}: {
  operation: AnyRecord | null | undefined;
  finishedBatch?: AnyRecord | null | undefined;
  pendingByPlantBatchId?: Map<string, AnyRecord[]>;
  operations?: AnyRecord[];
}): AnyRecord[] {
  const plantBatchIds = loadPlantBatchIds(operation);
  const startedAt = loadStart(operation);
  const pending = plantBatchIds.flatMap((plantBatchId) => {
    const earlierLoad = operations
      .filter((other) => String(other["id"]) !== String(operation?.["id"]))
      .filter((other) => loadPlantBatchIds(other).includes(plantBatchId))
      .map((other) => loadStart(other))
      .filter((at) => at < startedAt)
      .reduce((latest, at) => Math.max(latest, at), -Infinity);
    return (pendingByPlantBatchId?.get(plantBatchId) ?? []).filter((record) => {
      const at = time(record["created_at"]);
      return at > earlierLoad && at <= startedAt;
    });
  });
  const records: AnyRecord[] = [
    ...pending,
    ...(operation?.["cooker_analysis_records"] ?? []),
    ...(first(operation?.["cooker_plant_batches"])?.["cooker_analysis_records"] ?? []),
    ...(first(operation?.["cooked_plant_batches"])?.["cooker_analysis_records"] ?? []),
    ...(finishedBatch?.["cooker_analysis_records"] ?? []),
  ];
  return Array.from(new Map(records.map((record) => [String(record["id"]), record])).values()).sort(
    (a, b) => time(a["created_at"]) - time(b["created_at"]),
  );
}

/**
 * The process and variety a destination holds now. An empty place holds nothing, whatever
 * its last load left written on it.
 */
export function destinationContents(
  destination: AnyRecord | null | undefined,
  lastActivity?: AnyRecord | null,
): { process: string; variety: string } {
  if (!destination || Number(destination["quantity"] || 0) <= 0) {
    return { process: "", variety: "" };
  }
  return {
    process: String(destination["loading_process"] || lastActivity?.["process"] || ""),
    variety: String(destination["loading_variety"] || lastActivity?.["variety"] || ""),
  };
}
