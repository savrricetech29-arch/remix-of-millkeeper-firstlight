import { varietyKey } from "@/lib/variety-suggestions";

export type LotRow = {
  intakeId: string;
  lotNumber: string | null | undefined;
  variety: string | null | undefined;
  /** Name of the godown or silo the batch sits in. */
  location: string | null | undefined;
  paddySiloId?: string | null | undefined;
  battiId?: string | null | undefined;
  remainingQtl: number | string | null | undefined;
  unloadCompleted: boolean;
};

export type LotSuggestion = {
  lot: string;
  location: string;
  paddySiloId: string;
  battiId: string;
};

/**
 * Lots that hold the given variety right now, newest first (rows arrive newest first).
 * A lot counts while its paddy is still there or its truck is still being unloaded.
 * The same lot in the same place is listed once.
 */
export function lotSuggestions(
  rows: LotRow[],
  variety: string | null | undefined,
  options: { excludeIntakeId?: string | null; limit?: number } = {},
): LotSuggestion[] {
  const wanted = varietyKey(variety);
  if (!wanted) return [];
  const limit = options.limit ?? 4;
  const seen = new Set<string>();
  const out: LotSuggestion[] = [];
  for (const row of rows) {
    if (out.length >= limit) break;
    if (options.excludeIntakeId && row.intakeId === options.excludeIntakeId) continue;
    const lot = (row.lotNumber ?? "").trim();
    if (!lot || varietyKey(row.variety) !== wanted) continue;
    const stillThere = !row.unloadCompleted || Number(row.remainingQtl ?? 0) > 0;
    if (!stillThere) continue;
    const location = (row.location ?? "").trim();
    const key = `${lot.toLowerCase()}|${location.toLowerCase()}`;
    if (seen.has(key)) continue;
    seen.add(key);
    out.push({
      lot,
      location,
      paddySiloId: row.paddySiloId ?? "",
      battiId: row.battiId ?? "",
    });
  }
  return out;
}

/** Narrow the suggestions to what has been typed; an exact match or an empty box keeps them all. */
export function filterLotSuggestions(list: LotSuggestion[], typed: string): LotSuggestion[] {
  const needle = typed.trim().toLowerCase();
  if (!needle || list.some((item) => item.lot.toLowerCase() === needle)) return list;
  return list.filter((item) => item.lot.toLowerCase().includes(needle));
}

export function lotSuggestionLabel(item: LotSuggestion): string {
  return item.location ? `${item.lot} · ${item.location}` : item.lot;
}
