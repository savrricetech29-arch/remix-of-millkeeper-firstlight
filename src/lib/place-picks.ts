// The places two screens may use, picked in Settings the same way as the allowed
// destinations: Sales (where a truck may be loaded from) and Issue to Production (where
// paddy may be loaded into). Each is one row in `transfer_destination_rules`, with the
// kinds in `destination_types` and the units taken out one by one in `excluded_ids`.
// A list with no saved row keeps the defaults below.

import { DESTINATION_TYPES, type TransferRule, type TransferRuleRow } from "./transfer-rules";
import { MACHINE_KINDS, STORAGE_KINDS } from "./storage-moves";

export const PLACE_PICKS = [
  {
    key: "sales",
    title: "Sales — Loaded from",
    where: "Sales — the places a load can be taken from",
    kinds: [...STORAGE_KINDS, ...MACHINE_KINDS] as string[],
    defaults: ["godown_silos", "rice_silo", "final_rice_silo"],
    note: "Sales offers whatever is kept in these places, also straight from a dryer, cooker or boiler.",
  },
  {
    key: "issue_to_production",
    title: "Issue to Production — Load into",
    where: "Plant — Issue to Production",
    kinds: [...STORAGE_KINDS, ...MACHINE_KINDS] as string[],
    defaults: ["paddy_silo"],
    note: "Paddy loaded into a dryer, cooker or boiler waits there as a load that machine can start.",
  },
] as const;

export type PlacePick = (typeof PLACE_PICKS)[number];
export type PlacePickKey = PlacePick["key"];
export type PlacePicks = Record<PlacePickKey, TransferRule>;
type Place = { id: unknown; type?: unknown };

function pickOf(key: unknown): PlacePick | undefined {
  return PLACE_PICKS.find((entry) => entry.key === key);
}

/** The kinds a list offers, in the order Settings shows them. */
export function placePickKinds(key: PlacePickKey): string[] {
  const kinds = pickOf(key)?.kinds ?? [];
  return DESTINATION_TYPES.filter((type) => kinds.includes(type));
}

export function defaultPlacePick(key: PlacePickKey): TransferRule {
  return { types: [...(pickOf(key)?.defaults ?? [])], excluded: [] };
}

export function defaultPlacePicks(): PlacePicks {
  return Object.fromEntries(
    PLACE_PICKS.map((entry) => [entry.key, defaultPlacePick(entry.key)]),
  ) as PlacePicks;
}

/** The saved lists over the defaults; a kind the list cannot use is dropped. */
export function resolvePlacePicks(rows: readonly TransferRuleRow[] | null | undefined): PlacePicks {
  const picks = defaultPlacePicks();
  for (const row of rows ?? []) {
    const pick = pickOf(row.source_type);
    if (!pick) continue;
    picks[pick.key] = {
      types: placePickKinds(pick.key).filter((type) =>
        (row.destination_types ?? []).includes(type),
      ),
      excluded: Array.from(new Set((row.excluded_ids ?? []).map(String))),
    };
  }
  return picks;
}

/** True when the place is of a picked kind and was not taken out on its own. */
export function isPlacePicked(rule: TransferRule, place: Place | null | undefined): boolean {
  if (!place) return false;
  return rule.types.includes(String(place.type ?? "")) && !rule.excluded.includes(String(place.id));
}

export function pickedPlaces<T extends Place>(
  rule: TransferRule,
  places: readonly T[] | null | undefined,
): T[] {
  return (places ?? []).filter((place) => isPlacePicked(rule, place));
}

export function isDefaultPlacePick(key: PlacePickKey, rule: TransferRule): boolean {
  const defaults = defaultPlacePick(key).types;
  return (
    rule.excluded.length === 0 &&
    rule.types.length === defaults.length &&
    defaults.every((type) => rule.types.includes(type))
  );
}
