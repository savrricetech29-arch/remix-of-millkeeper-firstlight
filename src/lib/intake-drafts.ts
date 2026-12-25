/** Saved drafts for Paddy Intake: one shared by the mill for New Paddy Intake, one per truck for Pending Unloads. */

/** New Paddy Intake boxes are one draft shared by the whole mill, so any login on any device sees them. */
export const NEW_INTAKE_DRAFT_KEY = "new:mill";
/** Also true for the older one-draft-per-user rows, which are still read and folded into the shared one. */
export const isNewIntakeDraftKey = (key: string) => key.startsWith("new:");
export const unloadDraftKey = (intakeId: string) => `unload:${intakeId}`;

const CONTENT_FIELDS = [
  "truck_number",
  "truck_owner_name",
  "truck_owner_number",
  "owner_name",
  "owner_contact_no",
  "truck_sheet_number",
  "govt_centre_id",
  "variety",
  "gross",
  "moisture",
  "deduction_pct",
  "purchase_rate_qtl",
  "remarks",
] as const;

/** A New Paddy Intake box nobody has typed into yet. */
export function isBlankIntakeBox(box: Record<string, unknown> | null | undefined): boolean {
  if (!box) return true;
  return CONTENT_FIELDS.every((field) => String(box[field] ?? "").trim() === "");
}

export function hasIntakeDraftContent(boxes: unknown): boolean {
  return Array.isArray(boxes) && boxes.some((box) => !isBlankIntakeBox(box));
}

export type UnloadDraft<T> = { form: T; at: number };

/**
 * The form to show when a pending unload is opened: what the truck's record says, with the newer
 * of the draft kept on this device and the draft saved to the mill laid over it. `locked` holds
 * what was already fixed when unloading started (silo, batti) and always wins when filled in.
 */
export function pickUnloadForm<T extends Record<string, unknown>>(
  prefill: T,
  local?: UnloadDraft<Partial<T>> | null,
  cloud?: UnloadDraft<Partial<T>> | null,
  locked?: Partial<T>,
): UnloadDraft<T> {
  const usable = (draft?: UnloadDraft<Partial<T>> | null) =>
    draft && draft.form && typeof draft.form === "object" ? draft : null;
  const l = usable(local);
  const c = usable(cloud);
  const chosen = l && c ? (c.at > l.at ? c : l) : (l ?? c);
  const form: Record<string, unknown> = { ...prefill, ...(chosen?.form ?? {}) };
  for (const [key, value] of Object.entries(locked ?? {})) {
    if (value !== "" && value != null) form[key] = value;
  }
  return { form: form as T, at: chosen?.at ?? 0 };
}

type IntakeBox = Record<string, unknown> & { id: string };

const isBox = (box: unknown): box is IntakeBox =>
  !!box && typeof box === "object" && typeof (box as { id?: unknown }).id === "string";

/** Same content gives the same text, whatever order the database returns the fields in. */
export function boxSignature(box: Record<string, unknown>): string {
  return JSON.stringify(
    Object.keys(box)
      .sort()
      .map((key) => [key, box[key] ?? null]),
  );
}

/** Every New Paddy Intake box saved to the mill, across the shared draft and older per-user ones. */
export function newIntakeBoxesFromDrafts(
  rows: ReadonlyArray<{ draft_key: string; data: unknown }> | null | undefined,
): IntakeBox[] {
  const seen = new Set<string>();
  const out: IntakeBox[] = [];
  const ordered = [...(rows ?? [])].sort(
    (a, b) =>
      Number(b.draft_key === NEW_INTAKE_DRAFT_KEY) - Number(a.draft_key === NEW_INTAKE_DRAFT_KEY),
  );
  for (const row of ordered) {
    if (!isNewIntakeDraftKey(row.draft_key)) continue;
    const boxes = (row.data as { boxes?: unknown } | null)?.boxes;
    if (!Array.isArray(boxes)) continue;
    for (const box of boxes) {
      if (!isBox(box) || isBlankIntakeBox(box) || seen.has(box.id)) continue;
      seen.add(box.id);
      out.push(box);
    }
  }
  return out;
}

/**
 * Lines this device's boxes up with the boxes saved to the mill. `known` is what this device last
 * saw saved (box id -> signature).
 * - a saved box this device has never seen is added;
 * - a saved box this device has not touched since takes the newer saved content;
 * - a box this device is still typing in is left alone;
 * - a box that was saved and is now gone (issued or removed on another device) is dropped;
 * - a box this device removed is not brought back.
 */
export function syncIntakeBoxes<T extends { id: string } & Record<string, unknown>>(
  local: T[],
  saved: T[],
  known: ReadonlyMap<string, string>,
  first = false,
): { boxes: T[]; known: Map<string, string>; added: number } {
  const savedById = new Map(saved.map((box) => [box.id, box]));
  const localIds = new Set(local.map((box) => box.id));
  const fresh = saved.filter((box) => !localIds.has(box.id) && !known.has(box.id));
  let boxes = local
    .filter((box) => savedById.has(box.id) || !known.has(box.id))
    .map((box) => {
      const savedBox = savedById.get(box.id);
      return savedBox && known.get(box.id) === boxSignature(box) ? savedBox : box;
    });
  if (first && fresh.length > 0) boxes = boxes.filter((box) => !isBlankIntakeBox(box));
  boxes = [...boxes, ...fresh];
  return {
    boxes,
    known: new Map(saved.map((box) => [box.id, boxSignature(box)])),
    added: fresh.length,
  };
}

/**
 * The boxes to save to the mill: this device's filled-in boxes, plus boxes another device saved
 * that this one has not seen yet. Boxes this device removed or issued are left out.
 */
export function mergeIntakeBoxesForSave<T extends { id: string } & Record<string, unknown>>(
  local: T[],
  saved: T[],
  known: ReadonlyMap<string, string>,
): T[] {
  const mine = local.filter((box) => !isBlankIntakeBox(box));
  const ids = new Set(mine.map((box) => box.id));
  return [...mine, ...saved.filter((box) => !ids.has(box.id) && !known.has(box.id))];
}

/**
 * Marks each box with who first pressed Save Draft on it and when. A box that already carries the
 * mark, on this device or in the copy saved to the mill, keeps it: later saves never change it.
 */
export function stampDraftBoxes<T extends { id: string } & Record<string, unknown>>(
  boxes: T[],
  saved: ReadonlyArray<{ id: string } & Record<string, unknown>>,
  who: string,
  now: string,
): T[] {
  const savedById = new Map(saved.map((box) => [box.id, box]));
  return boxes.map((box) => {
    const first = [savedById.get(box.id), box].find((entry) => entry?.["draft_saved_at"]);
    return {
      ...box,
      draft_saved_at: first ? first["draft_saved_at"] : now,
      draft_saved_by: first ? (first["draft_saved_by"] ?? "") : who,
    };
  });
}

/** "Issue to Unload 7": the box's own running number, or just the title while it is being fetched. */
export function issueToUnloadLabel(title: string, issueNumber: unknown): string {
  const n = issueNumberForInsert(issueNumber);
  return n ? `${title} ${n}` : title;
}

/** The reserved Issue to Unload number to save with the truck, or null to let the database pick. */
export function issueNumberForInsert(issueNumber: unknown): number | null {
  const n = Number(issueNumber);
  return Number.isInteger(n) && n > 0 ? n : null;
}

/**
 * Gives every box the lowest free number from `next` upward, so numbers run on without gaps: a
 * number is only used up when its truck is issued. A box keeps its number unless that number is
 * below `next`, which means a truck has been issued with it since the box was numbered.
 */
export function assignIssueNumbers<T extends Record<string, unknown>>(
  boxes: T[],
  next: number,
): T[] {
  if (!Number.isInteger(next) || next < 1) return boxes;
  const keeps = (box: T) => {
    const n = issueNumberForInsert(box["issue_no"]);
    return n !== null && n >= next ? n : null;
  };
  const used = new Set<number>();
  for (const box of boxes) {
    const n = keeps(box);
    if (n) used.add(n);
  }
  let candidate = next;
  let changed = false;
  const seen = new Set<number>();
  const result = boxes.map((box) => {
    const kept = keeps(box);
    // Two boxes must never share a number either: the first keeps it.
    if (kept && !seen.has(kept)) {
      seen.add(kept);
      return box;
    }
    while (used.has(candidate)) candidate += 1;
    used.add(candidate);
    changed = true;
    return { ...box, issue_no: candidate };
  });
  return changed ? result : boxes;
}
