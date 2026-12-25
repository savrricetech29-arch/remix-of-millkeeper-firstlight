// Selling out of storage. A load can be taken from any kind of place, machines included;
// which places Sales offers is picked in Settings (`place-picks.ts`), and whatever is kept
// in an offered place can be sold.

import type { InventoryEntry } from "./inventory";
import { MACHINE_KINDS, STORAGE_KINDS } from "./storage-moves";

/** The kinds of place a sales load can be taken from; Settings picks which are offered. */
export const SELLABLE_PLACE_KINDS: readonly string[] = [...STORAGE_KINDS, ...MACHINE_KINDS];

/** The lots in a place that can be sold, in the order given. */
export function sellableRiceLots(entries: readonly InventoryEntry[]): InventoryEntry[] {
  return entries.filter((entry) => Number(entry.quantity || 0) > 0.0001);
}

/** The name a lot is listed and filtered under in Sales. */
export function saleLotLabel(entry: InventoryEntry): string {
  const label = String(entry.sourceLabel || "").trim();
  if (
    label &&
    !["Polishing batch", "Production run", "Drying batch", "Current drying batch"].includes(label)
  )
    return label;
  const lot = String(entry.lotNumber || "").trim();
  return lot && lot !== "—" ? lot : "—";
}

export type SaleLot = {
  quantity: number;
  batch_name: string | null;
  variety: string | null;
  process: string | null;
  rice_stage: "finished" | "unpolished" | null;
  destination_id: string | null;
};

const textOrNull = (value: unknown) => {
  const text = String(value ?? "").trim();
  return text && text !== "—" ? text : null;
};

/** Takes `quantity` from the lots in the order given; null when they do not hold that much. */
export function allocateSaleLots(
  entries: readonly InventoryEntry[],
  quantity: number,
): SaleLot[] | null {
  let remaining = Number(quantity || 0);
  if (!(remaining > 0)) return null;
  const lots: SaleLot[] = [];
  for (const entry of entries) {
    if (remaining <= 0.0001) break;
    const take = Number(Math.min(remaining, Number(entry.quantity || 0)).toFixed(3));
    if (take <= 0) continue;
    lots.push({
      quantity: take,
      batch_name: textOrNull(saleLotLabel(entry)),
      variety: textOrNull(entry.variety),
      process: textOrNull(entry.processStage),
      rice_stage: entry.riceStage ?? null,
      destination_id: entry.destinationId ?? null,
    });
    remaining = Number((remaining - take).toFixed(3));
  }
  return remaining > 0.0001 ? null : lots;
}
