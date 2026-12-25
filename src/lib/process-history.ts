// Which recorded runs of a machine belong to the load it holds now.

export type ProcessRun = {
  started_at?: string | null;
  lineage_key?: string | null;
  plant_batch_id?: string | null;
  dried_plant_batch_id?: string | null;
};

const time = (value: unknown) => (value ? new Date(String(value)).getTime() : 0);

/**
 * The runs of the load a place holds now: those of the batch that ran there last, unless a
 * new load arrived after that run started. A load that has not been run yet has no runs, so
 * the card never shows the times of the batch that was there before it.
 */
export function currentLoadRuns<T extends ProcessRun>(
  runs: readonly T[],
  loadedAt?: string | number | null,
): T[] {
  const started = runs.filter((run) => run.started_at);
  const latest = [...started].sort((a, b) => time(b.started_at) - time(a.started_at))[0];
  if (!latest) return [];
  const loaded = loadedAt ? new Date(loadedAt).getTime() : 0;
  if (loaded && time(latest.started_at) < loaded) return [];
  const batchOf = (run: T) =>
    run.lineage_key || run.plant_batch_id || run.dried_plant_batch_id || "";
  const batch = batchOf(latest);
  // A run that names no batch at all cannot be tied to the last one, so only runs since the
  // load arrived count: never every run the machine has ever had.
  if (!batch) return started.filter((run) => !loaded || time(run.started_at) >= loaded);
  return started.filter((run) => batchOf(run) === batch);
}
