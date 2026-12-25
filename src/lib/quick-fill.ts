/** Quantities are kept to 3 decimals, never negative. */
export function roundQuantity(value: number): number {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.round(value * 1000) / 1000);
}

/**
 * What a destination should receive so the totals match: whatever the source
 * sends that the other destinations have not taken, capped at the room left.
 */
export function matchSourceQuantity(input: {
  sourceTotal: number;
  otherDestinationsTotal?: number;
  room?: number | null;
}): number {
  const wanted = Math.max(0, input.sourceTotal - (input.otherDestinationsTotal ?? 0));
  return roundQuantity(input.room == null ? wanted : Math.min(wanted, Math.max(0, input.room)));
}

/** A quick-add step (+10, +50), capped at what is available. */
export function addQuantity(current: number, step: number, max?: number | null): number {
  const next = (Number.isFinite(current) ? current : 0) + step;
  return roundQuantity(max == null ? next : Math.min(next, Math.max(0, max)));
}
