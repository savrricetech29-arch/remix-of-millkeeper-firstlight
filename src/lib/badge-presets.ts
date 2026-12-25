// One-tap badges shown beside or above entry fields. The lists are edited in
// Settings; a group with no saved row uses its defaults, and a saved empty list
// means "no badges".

export const BADGE_LIMIT = 4;

export const BADGE_GROUPS = [
  {
    key: "moisture_pct",
    title: "Moisture %",
    where: "New Paddy Intake",
    kind: "percent",
    defaults: [14, 15, 16, 17],
  },
  {
    key: "deduction_pct",
    title: "Deduction %",
    where: "New Paddy Intake",
    kind: "percent",
    defaults: [0, 1, 2, 3],
  },
  {
    key: "bag_size",
    title: "Bag Size",
    where: "Pending Unloads",
    kind: "text",
    defaults: ["40 kg", "50 kg", "75 kg"],
  },
  {
    key: "quantity_step",
    title: "Add quantity (ton)",
    where: "Plant — Issue and Unload",
    kind: "step",
    defaults: [10, 50],
  },
] as const;

export type BadgeGroup = (typeof BADGE_GROUPS)[number];
export type BadgeKey = BadgeGroup["key"];
export type BadgeValue = number | string;
export type BadgePresets = {
  moisture_pct: number[];
  deduction_pct: number[];
  bag_size: string[];
  quantity_step: number[];
};

const TEXT_MAX_LENGTH = 12;

export function badgeGroup(key: BadgeKey): BadgeGroup {
  const group = BADGE_GROUPS.find((entry) => entry.key === key);
  if (!group) throw new Error(`Unknown badge group: ${key}`);
  return group;
}

function textKey(value: string): string {
  return value.toLowerCase().replace(/\s+/g, "");
}

/** True when a typed bag size is the same as a badge ("40kg" = "40 kg"). */
export function sameBadgeText(a: string | null | undefined, b: string): boolean {
  return textKey(a ?? "") !== "" && textKey(a ?? "") === textKey(b);
}

function parseValue(group: BadgeGroup, raw: unknown): BadgeValue | null {
  if (group.kind === "text") {
    if (typeof raw !== "string") return null;
    const text = raw.trim().replace(/\s+/g, " ");
    return text && text.length <= TEXT_MAX_LENGTH ? text : null;
  }
  if (typeof raw === "string" && raw.trim() === "") return null;
  const value = typeof raw === "number" ? raw : typeof raw === "string" ? Number(raw) : NaN;
  if (!Number.isFinite(value)) return null;
  const rounded = Math.round(value * 100) / 100;
  if (group.kind === "percent") return rounded >= 0 && rounded <= 100 ? rounded : null;
  return rounded > 0 && rounded <= 100000 ? rounded : null;
}

function sameValue(a: BadgeValue, b: BadgeValue): boolean {
  return typeof a === "string" && typeof b === "string" ? textKey(a) === textKey(b) : a === b;
}

function arrange(group: BadgeGroup, items: BadgeValue[]): BadgeValue[] {
  return group.kind === "text" ? items : [...items].sort((a, b) => Number(a) - Number(b));
}

/** A stored list made safe to show: valid values only, no repeats, at most 4. */
export function cleanBadges(key: BadgeKey, raw: unknown): BadgeValue[] {
  const group = badgeGroup(key);
  const items: BadgeValue[] = [];
  for (const entry of Array.isArray(raw) ? raw : []) {
    const value = parseValue(group, entry);
    if (value === null || items.some((item) => sameValue(item, value))) continue;
    items.push(value);
    if (items.length === BADGE_LIMIT) break;
  }
  return arrange(group, items);
}

export function defaultBadgePresets(): BadgePresets {
  return {
    moisture_pct: [...badgeGroup("moisture_pct").defaults] as number[],
    deduction_pct: [...badgeGroup("deduction_pct").defaults] as number[],
    bag_size: [...badgeGroup("bag_size").defaults] as string[],
    quantity_step: [...badgeGroup("quantity_step").defaults] as number[],
  };
}

/** Saved rows over the defaults: a missing row keeps the defaults, an empty one shows none. */
export function resolveBadgePresets(
  rows: Array<{ preset_key: string; items: unknown }> | null | undefined,
): BadgePresets {
  const presets = defaultBadgePresets();
  for (const row of rows ?? []) {
    if (row.preset_key === "bag_size") {
      presets.bag_size = cleanBadges("bag_size", row.items) as string[];
    } else if (
      row.preset_key === "moisture_pct" ||
      row.preset_key === "deduction_pct" ||
      row.preset_key === "quantity_step"
    ) {
      presets[row.preset_key] = cleanBadges(row.preset_key, row.items) as number[];
    }
  }
  return presets;
}

export type AddBadgeResult = { ok: true; items: BadgeValue[] } | { ok: false; error: string };

/** Adds one badge typed by the user, refusing a 5th, a repeat or an invalid value. */
export function addBadge(key: BadgeKey, current: BadgeValue[], input: string): AddBadgeResult {
  const group = badgeGroup(key);
  if (current.length >= BADGE_LIMIT) {
    return { ok: false, error: "Only 4 badges fit. Remove one to add another." };
  }
  const value = parseValue(group, input);
  if (value === null) {
    return {
      ok: false,
      error:
        group.kind === "text"
          ? "Enter a short name, up to 12 characters."
          : group.kind === "percent"
            ? "Enter a number from 0 to 100."
            : "Enter a number above 0.",
    };
  }
  if (current.some((item) => sameValue(item, value))) {
    return { ok: false, error: "That badge is already there." };
  }
  return { ok: true, items: arrange(group, [...current, value]) };
}

export function removeBadge(current: BadgeValue[], value: BadgeValue): BadgeValue[] {
  return current.filter((item) => !sameValue(item, value));
}

export function badgeLabel(key: BadgeKey, value: BadgeValue): string {
  const kind = badgeGroup(key).kind;
  return kind === "step" ? `+${value}` : String(value);
}
