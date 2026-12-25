// Which containers grain may be moved into from each kind of container. The lists are
// edited in Settings, where every kind of container can be picked as a destination for
// every other, and every screen that moves grain offers exactly what is picked. A kind
// with no saved row keeps the destinations below. A destination kind that is allowed
// includes every unit of that kind, also ones added later, except the units the mill
// took out one by one.

export const TRANSFER_SOURCES = [
  {
    key: "godown",
    title: "Godowns",
    where: "Silos — Unload / Transfer, and Plant — Issue to Dryer, Cooker and Boiler",
    destinations: [],
  },
  {
    key: "paddy_silo",
    title: "Paddy silos",
    where: "Silos — Unload / Transfer, and Plant — Issue to Dryer, Cooker and Boiler",
    destinations: ["dryer", "cooker", "boiler"],
  },
  {
    key: "mill_paddy_silo",
    title: "Mill paddy silos",
    where: "Silos — Unload / Transfer, and Plant — Issue to Dryer, Cooker and Boiler",
    destinations: ["cooker", "boiler"],
  },
  {
    key: "godown_silos",
    title: "Godown silos",
    where: "Silos — Unload / Transfer, and Plant — Issue to Dryer, Cooker and Boiler",
    destinations: [],
  },
  {
    key: "dryer",
    title: "Dryers",
    where: "Plant — Unload Dryer, and Silos — Unload / Transfer",
    destinations: ["paddy_silo", "mill_paddy_silo", "godown_silos", "cooker", "boiler"],
  },
  {
    key: "cooker",
    title: "Cookers",
    where: "Plant — Unload Cooker, and Silos — Unload / Transfer",
    destinations: [
      "paddy_silo",
      "mill_paddy_silo",
      "godown_silos",
      "cooker",
      "rice_silo",
      "final_rice_silo",
    ],
  },
  {
    key: "boiler",
    title: "Boilers",
    where: "Plant — Unload Boiler, and Silos — Unload / Transfer",
    destinations: [
      "paddy_silo",
      "mill_paddy_silo",
      "godown_silos",
      "cooker",
      "rice_silo",
      "final_rice_silo",
    ],
  },
  {
    key: "rice_silo",
    title: "Rice silos",
    where: "Silos — Unload / Transfer, and Plant — Issue to Dryer, Cooker and Boiler",
    destinations: ["rice_silo", "final_rice_silo"],
  },
  {
    key: "final_rice_silo",
    title: "Final rice silos",
    where: "Silos — Unload / Transfer, and Plant — Issue to Dryer, Cooker and Boiler",
    destinations: [],
  },
  {
    // Not a container: the rice coming out of the mill, stored as a Mill Batch.
    key: "mill",
    title: "Mill",
    where: "Mill — Going to mill, where the rice of a Mill Batch is stored",
    destinations: ["rice_silo"],
  },
] as const;

export type TransferSource = (typeof TRANSFER_SOURCES)[number];
export type TransferSourceKey = TransferSource["key"];

export const PLACE_TYPE_LABELS: Record<string, string> = {
  godown: "Godowns",
  paddy_silo: "Paddy silos",
  mill_paddy_silo: "Mill paddy silos",
  godown_silos: "Godown silos",
  dryer: "Dryers",
  cooker: "Cookers",
  boiler: "Boilers",
  rice_silo: "Rice silos",
  final_rice_silo: "Final rice silos",
};

/** Every kind of container, in the order Settings lists them as destinations. */
export const DESTINATION_TYPES: readonly string[] = Object.keys(PLACE_TYPE_LABELS);

export type TransferRule = { types: string[]; excluded: string[] };
export type TransferRules = Record<TransferSourceKey, TransferRule>;
export type TransferRuleRow = {
  source_type: string;
  destination_types: string[] | null;
  excluded_ids: string[] | null;
};
type Place = { id: unknown; type?: unknown };

function sourceOf(key: unknown): TransferSource | undefined {
  return TRANSFER_SOURCES.find((entry) => entry.key === key);
}

export function isTransferSource(key: unknown): key is TransferSourceKey {
  return sourceOf(key) !== undefined;
}

export function defaultTransferRule(key: TransferSourceKey): TransferRule {
  return { types: [...(sourceOf(key)?.destinations ?? [])], excluded: [] };
}

export function defaultTransferRules(): TransferRules {
  return Object.fromEntries(
    TRANSFER_SOURCES.map((entry) => [entry.key, defaultTransferRule(entry.key)]),
  ) as TransferRules;
}

/** The saved lists over the defaults; anything that is not a kind of container is dropped. */
export function resolveTransferRules(
  rows: readonly TransferRuleRow[] | null | undefined,
): TransferRules {
  const rules = defaultTransferRules();
  for (const row of rows ?? []) {
    const source = sourceOf(row.source_type);
    if (!source) continue;
    rules[source.key] = {
      types: DESTINATION_TYPES.filter((type) => (row.destination_types ?? []).includes(type)),
      excluded: Array.from(new Set((row.excluded_ids ?? []).map(String))),
    };
  }
  return rules;
}

/** True when grain may go from a container of `sourceType` into `destination`. */
export function isDestinationAllowed(
  rules: TransferRules,
  sourceType: unknown,
  destination: Place | null | undefined,
): boolean {
  if (!destination) return false;
  // A kind of container Settings has no list for is never narrowed.
  if (!isTransferSource(sourceType)) return true;
  const rule = rules[sourceType];
  return (
    rule.types.includes(String(destination.type ?? "")) &&
    !rule.excluded.includes(String(destination.id))
  );
}

export function allowedDestinations<T extends Place>(
  rules: TransferRules,
  sourceType: unknown,
  places: readonly T[] | null | undefined,
): T[] {
  return (places ?? []).filter((place) => isDestinationAllowed(rules, sourceType, place));
}

/** The containers grain may come from when it goes into `destination`. */
export function allowedSources<T extends Place>(
  rules: TransferRules,
  destination: Place | null | undefined,
  places: readonly T[] | null | undefined,
): T[] {
  return (places ?? []).filter((place) => isDestinationAllowed(rules, place.type, destination));
}

/** The containers that may go into at least one of `destinations`. */
export function sourcesIntoAny<T extends Place>(
  rules: TransferRules,
  sources: readonly T[] | null | undefined,
  destinations: readonly Place[] | null | undefined,
): T[] {
  return (sources ?? []).filter((source) =>
    (destinations ?? []).some((destination) =>
      isDestinationAllowed(rules, source.type, destination),
    ),
  );
}

/** The destinations every one of `sources` may go into. */
export function destinationsForAll<T extends Place>(
  rules: TransferRules,
  sources: readonly Place[] | null | undefined,
  destinations: readonly T[] | null | undefined,
): T[] {
  return (destinations ?? []).filter((destination) =>
    (sources ?? []).every((source) => isDestinationAllowed(rules, source.type, destination)),
  );
}

/** Switching a kind on allows every unit of it; switching it off also forgets its removed units. */
export function setDestinationType(
  rule: TransferRule,
  type: string,
  on: boolean,
  unitIds: readonly string[],
): TransferRule {
  const types = rule.types.filter((entry) => entry !== type);
  return {
    types: on ? [...types, type] : types,
    excluded: rule.excluded.filter((id) => !unitIds.includes(id)),
  };
}

/** Takes one unit out of an allowed kind, or puts it back. */
export function setDestinationUnit(rule: TransferRule, unitId: string, on: boolean): TransferRule {
  const excluded = rule.excluded.filter((id) => id !== unitId);
  return { types: rule.types, excluded: on ? excluded : [...excluded, unitId] };
}

export function isDefaultTransferRule(key: TransferSourceKey, rule: TransferRule): boolean {
  const defaults = defaultTransferRule(key).types;
  return (
    rule.excluded.length === 0 &&
    rule.types.length === defaults.length &&
    defaults.every((type) => rule.types.includes(type))
  );
}
