import type { ProcessStep } from "./processes";

/** The longest alert text a phone shows without cutting it off. */
export const ROUTE_ALERT_BODY_MAX = 180;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const STEP_MACHINE: Record<ProcessStep, string> = { dry: "Dryer", boil: "Boiler", steam: "Cooker" };

export type RouteSourceLike = {
  batchId: string | null | undefined;
  /** The input batch fresh paddy was issued as, when the grain is still that one issue. */
  inputBatchId?: string | null | undefined;
};

/**
 * The input batch a silo entry of fresh paddy was issued as. Grain that has been dried or
 * cooked is known by its own batch instead, so it has none.
 */
export function inputBatchIdOf(entry: any): string | null {
  const item = entry?.sourceItem;
  if ((entry?.sourceType || "paddy_batch") !== "paddy_batch" || !item) return null;
  const id = item.paddy_issued_for_production_id || (item.batch_id && item.id ? item.id : null);
  return id && UUID.test(String(id)) ? String(id) : null;
}

/**
 * The id route warnings are remembered against: the single input batch for fresh paddy, so
 * other loads from the same paddy lot still get their warning, and the batch itself otherwise.
 */
export function routeMuteId(source: RouteSourceLike): string {
  const input = String(source.inputBatchId ?? "");
  return UUID.test(input) ? input : String(source.batchId ?? "");
}

/** The batch ids that can be remembered: real ids only, each once. */
export function routeBatchIds(sources: RouteSourceLike[]): string[] {
  return [...new Set(sources.map(routeMuteId).filter((id) => UUID.test(id)))];
}

/**
 * The batches still to be checked against their planned route: those whose route
 * warnings were turned off are left out, so they raise no notice again.
 */
export function withoutMuted<T extends RouteSourceLike>(sources: T[], mutedIds: string[]): T[] {
  const muted = new Set(mutedIds.map((id) => id.toLowerCase()));
  return sources.filter((source) => !muted.has(routeMuteId(source).toLowerCase()));
}

/**
 * The Owner's alert when someone turns off route warnings for a batch, or null when
 * the Owner has switched that alert off in Settings.
 */
export function routeAlertBody(input: {
  operator: string;
  next: ProcessStep;
  notices: string[];
  enabled: boolean;
}): string | null {
  if (!input.enabled) return null;
  const head = `${input.operator || "Someone"} sent a batch to the ${STEP_MACHINE[input.next]} off its planned route and turned off further route warnings for it.`;
  const full = [head, ...input.notices].join(" ");
  if (full.length <= ROUTE_ALERT_BODY_MAX) return full;
  return head.length <= ROUTE_ALERT_BODY_MAX ? head : `${head.slice(0, ROUTE_ALERT_BODY_MAX - 1)}…`;
}

const MACHINE_STEP: Record<string, ProcessStep> = { dryer: "dry", boiler: "boil", cooker: "steam" };

/** One batch being unloaded and the kinds of place it is going into ("cooker", "paddy_silo", ...). */
export type UnloadRouteMove<T> = { source: T; kinds: Array<string | null | undefined> };

/**
 * The batches an unload sends straight into the machine that does `step`. Grain unloaded
 * into a silo or godown takes no step, so it is checked when it is next issued instead.
 */
export function unloadRouteSources<T>(moves: UnloadRouteMove<T>[], step: ProcessStep): T[] {
  return moves
    .filter((move) => move.kinds.some((kind) => MACHINE_STEP[String(kind ?? "")] === step))
    .map((move) => move.source);
}
