// The mill's rule for one movement of grain: several sources may go into one
// destination, or one source may be split over several destinations, never several
// into several, because nobody could then tell which grain went where.

export const TRANSFER_SHAPE_NOTE =
  "Pick several sources into one destination, or one source into several destinations, not both at once.";

/** Several sources into several destinations: the one shape that is never allowed. */
export function isManyToMany(sources: number, destinations: number): boolean {
  return sources > 1 && destinations > 1;
}

/** Whether one more source may be picked next to the `sources` already picked. */
export function canAddSource(sources: number, destinations: number): boolean {
  return !isManyToMany(sources + 1, destinations);
}

/** Whether one more destination may be picked next to the `destinations` already picked. */
export function canAddDestination(sources: number, destinations: number): boolean {
  return !isManyToMany(sources, destinations + 1);
}
