import type { MismatchKind } from "./grain-mismatch";

/** Which warnings also alert the Owner's devices, as switched in Settings. */
export type OwnerAlerts = Record<MismatchKind, boolean> & { route: boolean };

/** Until Settings has been read, and for a mill that never changed them, every alert is on. */
export const ALL_OWNER_ALERTS: OwnerAlerts = {
  variety: true,
  process: true,
  process_done: true,
  route: true,
};

export function ownerAlertsFromSettings(
  row: Record<string, unknown> | null | undefined,
): OwnerAlerts {
  return {
    variety: row?.["alert_variety_mismatch"] !== false,
    process: row?.["alert_process_mismatch"] !== false,
    process_done: row?.["alert_process_done_mismatch"] !== false,
    route: row?.["alert_route_departure"] !== false,
  };
}

/** The Owner is alerted about a mismatch when any of its kinds has its alert switched on. */
export function mismatchAlertsOwner(kinds: MismatchKind[], alerts: OwnerAlerts): boolean {
  return kinds.some((kind) => alerts[kind]);
}

/** The line under a mismatch warning: what happens when the operator goes ahead. */
export function mismatchNote(kinds: MismatchKind[], alerts: OwnerAlerts): string {
  return mismatchAlertsOwner(kinds, alerts)
    ? "If you go ahead, this is recorded and the owner is alerted."
    : "If you go ahead, this is recorded. The Owner alert for this is switched off in Settings.";
}

/** The line under "don't warn again for this batch". */
export function routeMuteNote(alerts: OwnerAlerts): string {
  return alerts.route
    ? "Turning the warnings off for this batch alerts the Owner."
    : "Turning the warnings off for this batch is recorded. The Owner alert for this is switched off in Settings.";
}

/** The line under a godown lot that holds a different variety. */
export function lotDiffersNote(alerts: OwnerAlerts): string {
  return alerts.variety
    ? "This lot holds {inside}. You will be asked to confirm, and the owner is alerted."
    : "This lot holds {inside}. You will be asked to confirm. The Owner alert for this is switched off in Settings.";
}
