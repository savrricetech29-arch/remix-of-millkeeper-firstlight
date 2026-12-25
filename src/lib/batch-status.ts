/**
 * The one rule for the status badge of a paddy batch, shared by the Paddy
 * Batches list and the batch page. Unloading is read from the batch's intakes
 * (started / completed), never from whether the batch was issued to production.
 */
export type BatchStatusMeta = { label: string; tone: string };

type IntakeLike = {
  unload_started_at?: string | null;
  unload_completed_at?: string | null;
  cancelled_at?: string | null;
};

export type BatchStatusInput = {
  status?: string | null;
  storage_choice?: string | null;
  remaining_qtl?: number | string | null;
  net_quantity_qtl?: number | string | null;
  paddy_intakes?: IntakeLike[] | IntakeLike | null;
};

const TONE = {
  drying: "bg-warning/20 text-warning-foreground",
  unloading: "bg-accent/20 text-accent-foreground",
  pending: "bg-destructive/15 text-destructive",
  unloaded: "bg-emerald-100 text-emerald-800 border border-emerald-200",
  issued: "bg-sky-100 text-sky-800 border border-sky-200",
  done: "bg-muted text-muted-foreground",
  cancelled: "bg-rose-100 text-rose-800 border border-rose-200",
};

export function getBatchStatusMeta(batch: BatchStatusInput | null | undefined): BatchStatusMeta {
  const status = String(batch?.status || "").toLowerCase();
  const storageChoice = String(batch?.storage_choice || "").toLowerCase();
  const remaining = Number(batch?.remaining_qtl ?? 0);
  const total = Number(batch?.net_quantity_qtl ?? 0);
  const raw = batch?.paddy_intakes;
  const all: IntakeLike[] = Array.isArray(raw) ? raw : raw ? [raw] : [];
  // A batch whose every truck was cancelled never arrived.
  if (all.length > 0 && all.every((i) => !!i?.cancelled_at)) {
    return { label: "Cancelled", tone: TONE.cancelled };
  }
  const intakes = all.filter((i) => !i?.cancelled_at);

  // A truck that started unloading and has not finished.
  if (intakes.some((i) => !!i?.unload_started_at && !i?.unload_completed_at)) {
    return { label: "Unloading", tone: TONE.unloading };
  }
  const unloadCompleted = intakes.some((i) => !!i?.unload_completed_at);
  const awaitingUnload =
    (intakes.length > 0 && !unloadCompleted) ||
    (intakes.length === 0 && (status === "pending" || status === "unloading_pending"));
  if (awaitingUnload) {
    return { label: "Unloading Pending", tone: TONE.pending };
  }

  // Direct to Plant only says where the truck was sent, and only once it is unloaded: the
  // paddy may be dried, steamed or boiled there, which the Plant screens show.
  if (storageChoice === "drying" && unloadCompleted) {
    return { label: "Sent to Plant", tone: TONE.issued };
  }
  if (status === "drying") {
    return { label: "Drying", tone: TONE.drying };
  }

  if (status === "consumed" || status === "used" || (total > 0 && remaining <= 0)) {
    return { label: "Completed", tone: TONE.done };
  }
  if (status === "in_production" || (total > 0 && remaining < total)) {
    return { label: "Partly Issued", tone: TONE.issued };
  }
  if (unloadCompleted) {
    return { label: "Unloading Completed", tone: TONE.unloaded };
  }
  return { label: "In Stock", tone: TONE.unloaded };
}
