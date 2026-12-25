/**
 * When a batch was loaded into a place and unloaded from it, for the Batch History cards.
 *
 * A movement is recorded when it lands; when it was begun is kept in the place's activity
 * (`storage_activity_events`). A movement recorded in one step has the same start and end.
 */
export type PlaceActivity = {
  event_type: string;
  event_at: string;
  workflow_id?: string | null;
  quantity?: number | string | null;
};

export type BatchTimes = {
  loadingStart: number | null;
  loadingEnd: number | null;
  unloadingStart: number | null;
  unloadingEnd: number | null;
};

type TimedEntry = {
  loadedAt?: string | number | null;
  movementHistory?: Array<{ label?: string | null; createdAt?: string | number | null }>;
};

// The movement and its activity record are written together; allow for rounding to the millisecond.
const SAME_MOMENT_MS = 1000;

function toTime(value: string | number | null | undefined) {
  if (value == null || value === "") return null;
  const time = typeof value === "number" ? value : new Date(value).getTime();
  return Number.isFinite(time) && time > 0 ? time : null;
}

/** When the movement that landed at `landedAt` was begun, or `landedAt` when it was one step. */
function startedAt(
  landedAt: number,
  landedType: string,
  startedType: string,
  activity: PlaceActivity[],
) {
  const landed = activity.find(
    (event) =>
      event.event_type === landedType &&
      Math.abs((toTime(event.event_at) ?? 0) - landedAt) < SAME_MOMENT_MS,
  );
  if (!landed?.workflow_id) return landedAt;
  const started = activity
    .filter((event) => event.event_type === startedType && event.workflow_id === landed.workflow_id)
    .map((event) => toTime(event.event_at))
    .filter((time): time is number => time != null && time <= landedAt + SAME_MOMENT_MS)
    .sort((a, b) => b - a)[0];
  return started ?? landedAt;
}

/**
 * When each load of a dryer, cooker or boiler left it, from the machine's own activity: every
 * unload takes from the oldest load still inside. The stock rows of a machine do not say which
 * machine the grain left, so its activity is the record to read.
 */
function machineUnloads(activity: PlaceActivity[]) {
  const timed = activity
    .map((event) => ({ ...event, at: toTime(event.event_at), qty: Number(event.quantity || 0) }))
    .filter((event): event is typeof event & { at: number } => event.at != null)
    .sort((a, b) => a.at - b.at);
  const loads = timed
    .filter((event) => event.event_type === "loaded")
    .map((event) => ({
      at: event.at,
      left: event.qty,
      start: null as number | null,
      end: null as number | null,
    }));
  timed
    .filter((event) => event.event_type === "unloaded")
    .forEach((unload) => {
      const start = startedAt(unload.at, "unloaded", "unloading_started", activity);
      let remaining = unload.qty;
      for (const load of loads) {
        if (remaining <= 0) break;
        if (load.left <= 0 || load.at > unload.at) continue;
        const taken = Math.min(load.left, remaining);
        load.left -= taken;
        remaining -= taken;
        load.start ??= start;
        load.end = unload.at;
      }
    });
  return loads;
}

export function batchTimes(
  entry: TimedEntry,
  activity: PlaceActivity[] = [],
  options: { machine?: boolean } = {},
): BatchTimes {
  const loadingEnd = toTime(entry.loadedAt);
  if (options.machine) {
    const load =
      loadingEnd == null
        ? undefined
        : machineUnloads(activity).find((item) => Math.abs(item.at - loadingEnd) < SAME_MOMENT_MS);
    return {
      loadingStart:
        loadingEnd == null ? null : startedAt(loadingEnd, "loaded", "loading_started", activity),
      loadingEnd,
      unloadingStart: load?.start ?? null,
      unloadingEnd: load?.end ?? null,
    };
  }
  const unloads = (entry.movementHistory ?? [])
    .filter((movement) => /^(drained|unloaded) from/i.test(String(movement.label ?? "")))
    .map((movement) => toTime(movement.createdAt))
    // A batch that arrived by being unloaded from a machine carries that arrival too.
    .filter((time): time is number => time != null && (loadingEnd == null || time > loadingEnd))
    .sort((a, b) => a - b);
  const firstUnload = unloads[0] ?? null;
  return {
    loadingStart:
      loadingEnd == null ? null : startedAt(loadingEnd, "loaded", "loading_started", activity),
    loadingEnd,
    unloadingStart:
      firstUnload == null
        ? null
        : startedAt(firstUnload, "unloaded", "unloading_started", activity),
    unloadingEnd: unloads[unloads.length - 1] ?? null,
  };
}
