// Deductions and additions on a transfer. Grain can be lost on the way (pipe leakage,
// dryness) or gained (swept up from the floor), so each destination of an active transfer
// takes entries with a reason. The source gives up what was sent; the destination receives
// what is left after them. The reasons offered depend on the kind of place being emptied
// and are edited in Settings.

export type AdjustmentDirection = "deduct" | "add";

export type AdjustmentEntry = {
  /** Stable key for the row on screen. */
  key: string;
  destinationId: string;
  direction: AdjustmentDirection;
  reason: string;
  /** Quantity in tons. */
  quantity: number;
};

export type AdjustmentReasonRow = {
  source_type: string;
  direction: string;
  reasons: string[] | null;
};
export type AdjustmentReasons = Record<AdjustmentDirection, string[]>;

/** Every kind of place whose unloading can have its own reasons. */
export const ADJUSTMENT_SOURCES = [
  { key: "godown", title: "Godowns" },
  { key: "batti", title: "Battis" },
  { key: "paddy_silo", title: "Paddy silos" },
  { key: "mill_paddy_silo", title: "Mill paddy silos" },
  { key: "godown_silos", title: "Godown silos" },
  { key: "dryer", title: "Dryers" },
  { key: "cooker", title: "Cookers" },
  { key: "boiler", title: "Boilers" },
  { key: "mill", title: "Mill" },
  { key: "rice_silo", title: "Rice silos" },
  { key: "final_rice_silo", title: "Final rice silos" },
] as const;

export const DEFAULT_ADJUSTMENT_REASONS: AdjustmentReasons = {
  deduct: ["Pipe leakage", "Dryness"],
  add: ["Left on floor"],
};

export const MAX_ADJUSTMENT_REASONS = 12;
export const MAX_REASON_LENGTH = 40;

const round3 = (value: number) => Math.round((Number(value) || 0) * 1000) / 1000;
const round2 = (value: number) => Math.round((Number(value) || 0) * 100) / 100;

/** Trimmed reasons without blanks or repeats (ignoring case), in the order given. */
export function cleanReasons(reasons: readonly string[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const raw of reasons) {
    const reason = String(raw ?? "")
      .trim()
      .replace(/\s+/g, " ");
    const key = reason.toLowerCase();
    if (!reason || seen.has(key)) continue;
    seen.add(key);
    out.push(reason);
  }
  return out;
}

/** Why a list of reasons cannot be saved, or null when it can. */
export function reasonsError(reasons: readonly string[]): string | null {
  const filled = reasons.map((reason) => String(reason ?? "").trim()).filter(Boolean);
  if (filled.some((reason) => reason.length > MAX_REASON_LENGTH))
    return "A reason can be up to 40 characters";
  if (cleanReasons(filled).length !== filled.length) return "Each reason can appear only once";
  if (filled.length > MAX_ADJUSTMENT_REASONS) return "Up to 12 reasons can be kept for each list";
  return null;
}

/**
 * The reasons offered when the given kinds of place are emptied. A kind with nothing saved
 * keeps the defaults; a saved empty list means no reasons for that kind.
 */
export function reasonsFor(
  rows: readonly AdjustmentReasonRow[] | null | undefined,
  sourceTypes: readonly string[],
): AdjustmentReasons {
  const pick = (direction: AdjustmentDirection) => {
    const all: string[] = [];
    for (const type of sourceTypes.length ? sourceTypes : [""]) {
      const saved = (rows ?? []).find(
        (row) => row.source_type === type && row.direction === direction,
      );
      all.push(...(saved ? (saved.reasons ?? []) : DEFAULT_ADJUSTMENT_REASONS[direction]));
    }
    return cleanReasons(all);
  };
  return { deduct: pick("deduct"), add: pick("add") };
}

/** Percentage of the sent quantity that a quantity makes up. */
export function percentOfSent(quantity: number, sent: number): number {
  return sent > 0 ? round2((quantity / sent) * 100) : 0;
}

/** Quantity that a percentage of the sent quantity makes up. */
export function quantityOfSent(percent: number, sent: number): number {
  return round3((sent * percent) / 100);
}

/** What one destination receives: what was sent, less its deductions, plus its additions. */
export function receivedQuantity(
  sent: number,
  entries: readonly AdjustmentEntry[],
  destinationId: string,
): number {
  const delta = entries
    .filter((entry) => entry.destinationId === destinationId)
    .reduce(
      (sum, entry) =>
        sum + (entry.direction === "add" ? 1 : -1) * Math.max(0, Number(entry.quantity) || 0),
      0,
    );
  return round3(sent + delta);
}

/**
 * The entries after the operator types what actually arrived: the difference from what the
 * entries already explain becomes one more deduction or addition, with the first reason of
 * that kind (or "Other") until the operator picks another.
 */
export function withReceivedQuantity(
  entries: readonly AdjustmentEntry[],
  destinationId: string,
  sent: number,
  received: number,
  reasons: AdjustmentReasons,
  newKey: () => string,
): AdjustmentEntry[] {
  const difference = round3(Math.max(0, received) - receivedQuantity(sent, entries, destinationId));
  if (Math.abs(difference) < 0.0005) return [...entries];
  const direction: AdjustmentDirection = difference < 0 ? "deduct" : "add";
  return [
    ...entries,
    {
      key: newKey(),
      destinationId,
      direction,
      reason: reasons[direction][0] ?? "Other",
      quantity: Math.abs(difference),
    },
  ];
}

/**
 * Why the entries cannot be saved for one destination, or null when they can. With the room
 * left in the destination given, an addition may not make what arrives larger than that room.
 */
export function adjustmentsError(
  sent: number,
  entries: readonly AdjustmentEntry[],
  destinationId: string,
  room?: number | null,
): string | null {
  const mine = entries.filter(
    (entry) => entry.destinationId === destinationId && entry.quantity > 0,
  );
  if (mine.some((entry) => !entry.reason.trim()))
    return "Choose a reason for every deduction and addition";
  if (mine.length > 0 && receivedQuantity(sent, entries, destinationId) <= 0)
    return "The deductions cannot take away everything that was moved";
  if (
    room != null &&
    mine.some((entry) => entry.direction === "add") &&
    receivedQuantity(sent, entries, destinationId) > room + 0.0005
  )
    return "The additions make more arrive than this place has room for";
  return null;
}

/**
 * The quantity one entry may take: an addition is cut back so that what arrives, with the
 * other entries of its destination, still fits in the room left. Deductions are not limited.
 */
export function limitAddition(
  entries: readonly AdjustmentEntry[],
  entry: Pick<AdjustmentEntry, "key" | "destinationId" | "direction">,
  quantity: number,
  sent: number,
  room?: number | null,
): number {
  const asked = Math.max(0, Number(quantity) || 0);
  if (room == null || entry.direction !== "add") return asked;
  const others = receivedQuantity(
    sent,
    entries.filter((item) => item.key !== entry.key),
    entry.destinationId,
  );
  return round3(Math.min(asked, Math.max(0, room - others)));
}

/** The entries as the database functions take them; empty ones are left out. */
export function adjustmentPayload(entries: readonly AdjustmentEntry[]) {
  return entries
    .filter((entry) => entry.quantity > 0 && entry.reason.trim())
    .map((entry) => ({
      destination_id: entry.destinationId,
      direction: entry.direction,
      reason: entry.reason.trim(),
      quantity: round3(entry.quantity),
    }));
}
