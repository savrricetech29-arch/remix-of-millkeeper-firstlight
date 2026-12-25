// Mill Batches. One issue from a Mill paddy silo to the mill is one batch (MB1, MB2, ...),
// whatever paddy batches and processes went into it. Where its rice is stored is chosen
// when it comes out of the mill, in one place or several, from the places Settings allows
// "From Mill". The name stays with the stock, so a place can hold several Mill Batches.

/** The key of the Mill's own list in Settings — Allowed destinations. */
export const MILL_SOURCE = "mill";

/** True for the name of a Mill Batch, as stock in storage carries it. */
export function isMillBatchName(value: unknown): boolean {
  return /^MB\d+$/i.test(String(value ?? "").trim());
}

/** The processes inside a Mill Batch; one that mixed several names them all. */
export function millProcessParts(process: unknown): string[] {
  return String(process ?? "")
    .split(",")
    .map((part) => part.trim())
    .filter(Boolean);
}

export type StoreRow = { placeId: string; quantity: string };
export type StoreDestination = { place_id: string; quantity: number };
export type StorePlan = { destinations: StoreDestination[]; stored: number; error: string | null };

/**
 * What the operator picked for the rice of one Mill Batch: one place or several, each
 * once, each with a quantity, and together never more than went into the mill.
 */
export function storePlan(rows: readonly StoreRow[], issued: number): StorePlan {
  const destinations = rows.map((row) => ({
    place_id: row.placeId,
    quantity: Number(Number(row.quantity || 0).toFixed(3)),
  }));
  const stored = Number(destinations.reduce((sum, row) => sum + (row.quantity || 0), 0).toFixed(3));
  const error =
    destinations.length === 0 || destinations.some((row) => !row.place_id)
      ? "Choose where the rice is stored"
      : destinations.some((row) => !(row.quantity > 0))
        ? "Enter a quantity for every place chosen"
        : new Set(destinations.map((row) => row.place_id)).size !== destinations.length
          ? "Each place can be chosen once"
          : stored > Number(issued || 0) + 0.0001
            ? "This is more than went into the mill"
            : null;
  return { destinations, stored, error };
}

/** The most rice a place can take, as typed: a quantity above the room left is cut back to it. */
export function limitToRoom(quantity: string, room: number | null | undefined): string {
  if (room == null || quantity.trim() === "") return quantity;
  const typed = Number(quantity);
  if (!Number.isFinite(typed) || typed <= room + 0.0001) return quantity;
  return String(Number(Math.max(0, room).toFixed(3)));
}

/** The first chosen place whose share is more than the room it has left, or null when all fit. */
export function storeRoomProblem(
  destinations: readonly StoreDestination[],
  rooms: Readonly<Record<string, number | null | undefined>>,
): { place_id: string; room: number } | null {
  for (const row of destinations) {
    const room = rooms[row.place_id];
    if (room != null && row.quantity > room + 0.0001)
      return { place_id: row.place_id, room: Number(room.toFixed(3)) };
  }
  return null;
}
