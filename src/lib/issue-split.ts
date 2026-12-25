// How one issue of paddy is shared out: each input batch record gives only what is still
// left on it, and each picked place takes only its planned share, in fill order.

export type IssueSource = { id: unknown; issued_qty?: unknown; used_qty?: unknown };
export type IssuePlace = { id: unknown; qtyQtl: number };
export type IssueShare<T extends IssueSource> = { issued: T; placeId: string; quantity: number };

const TINY = 0.0005;
const round = (value: number) => Number(value.toFixed(3));

export function splitIssue<T extends IssueSource>(
  sources: readonly T[],
  plan: readonly IssuePlace[],
  quantity: number,
): { shares: IssueShare<T>[]; left: number } {
  let left = Math.max(0, Number(quantity) || 0);
  const places = plan.map((place) => ({
    id: String(place.id),
    room: Math.max(0, Number(place.qtyQtl) || 0),
  }));
  const shares: IssueShare<T>[] = [];
  let index = 0;
  for (const issued of sources) {
    let available = Number(issued.issued_qty || 0) - Number(issued.used_qty || 0);
    while (left > TINY && available > TINY && index < places.length) {
      const place = places[index];
      if (!place || place.room <= TINY) {
        index += 1;
        continue;
      }
      const take = round(Math.min(left, available, place.room));
      if (take <= 0) break;
      shares.push({ issued, placeId: place.id, quantity: take });
      left -= take;
      available -= take;
      place.room -= take;
    }
  }
  return { shares, left: left <= TINY ? 0 : round(left) };
}

export type IssuedGroup = {
  variety?: unknown;
  process?: unknown;
  items?: ReadonlyArray<{
    batch_id?: unknown;
    paddy_batches?: { id?: unknown; variety?: unknown } | null;
  }> | null;
};
export type IssuedLot = { variety: unknown; process: unknown; batchId: string | null };

/**
 * The paddy an issue brings in, one lot per paddy batch behind it, so the mismatch check can
 * read what each batch has been through. The batch lives on the group's records, not on the group.
 */
export function issueIncomingLots(group: IssuedGroup | null | undefined): IssuedLot[] {
  if (!group) return [];
  const lots = new Map<string, IssuedLot>();
  for (const item of group.items ?? []) {
    const id = String(item?.batch_id || item?.paddy_batches?.id || "");
    if (!id || lots.has(id)) continue;
    lots.set(id, {
      variety: item?.paddy_batches?.variety || group.variety,
      process: group.process,
      batchId: id,
    });
  }
  if (lots.size > 0) return Array.from(lots.values());
  return [{ variety: group.variety, process: group.process, batchId: null }];
}
