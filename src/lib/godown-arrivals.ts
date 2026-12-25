// Grain arriving in a godown: which product it is, which lot it joins and what variety
// it is. A godown keeps grain by lot, and a lot holds one product. The screen hands the
// arrival to the database function that makes the movement, which saves it in the same
// step; when the
// grain lands the database gives it a numbered batch (`godown_batches`).

export const GODOWN_PRODUCTS = [
  { value: "paddy", label: "Paddy", prefix: "PB" },
  { value: "rice", label: "Rice", prefix: "RB" },
  { value: "broken_rice", label: "Broken Rice", prefix: "BRB" },
  { value: "husk", label: "Husk", prefix: "HB" },
  { value: "bran", label: "Bran", prefix: "BB" },
] as const;

export type GodownProduct = (typeof GODOWN_PRODUCTS)[number]["value"];

export type GodownLot = {
  godown_id: string;
  lot_number: string;
  quantity_qtl: number | string | null;
  product?: string | null;
  variety?: string | null;
};

export type GodownArrival = { product: GodownProduct; lot: string; variety: string };

/** A godown and a godown silo both keep grain by lot, so both ask for product, lot and variety. */
export function isGodown(type: unknown): boolean {
  return type === "godown" || type === "godown_silos";
}

export function productLabel(product: unknown): string {
  return GODOWN_PRODUCTS.find((item) => item.value === product)?.label ?? "Paddy";
}

export function asGodownProduct(value: unknown): GodownProduct {
  return GODOWN_PRODUCTS.find((item) => item.value === value)?.value ?? "paddy";
}

const token = (value: unknown) =>
  String(value ?? "")
    .trim()
    .toLowerCase()
    .replace(/\s+/g, " ");
const holds = (lot: GodownLot) => Number(lot.quantity_qtl ?? 0) > 0.0001;

/** Lots recorded before products were kept are paddy. */
export function lotProduct(lot: GodownLot): GodownProduct {
  return asGodownProduct(lot.product ?? "paddy");
}

/** The lots of one product that hold grain in a godown right now. */
export function lotsOfProduct(
  lots: readonly GodownLot[],
  godownId: string,
  product: GodownProduct,
): GodownLot[] {
  return lots.filter(
    (lot) =>
      String(lot.godown_id) === String(godownId) && holds(lot) && lotProduct(lot) === product,
  );
}

/** The lot with this number that holds grain in the godown, whatever its product. */
export function findLot(
  lots: readonly GodownLot[],
  godownId: string,
  lotNumber: string,
): GodownLot | undefined {
  const wanted = token(lotNumber);
  if (!wanted) return undefined;
  return lots.find(
    (lot) =>
      String(lot.godown_id) === String(godownId) && holds(lot) && token(lot.lot_number) === wanted,
  );
}

/** The lot number as it is already written in the godown, so "a1" joins lot "A1". */
export function resolveLot(
  lots: readonly GodownLot[],
  godownId: string,
  lotNumber: string,
): string {
  return findLot(lots, godownId, lotNumber)?.lot_number ?? lotNumber.trim();
}

/** What a godown lot holds right now; 0 for a lot that is not there (any more). */
export function lotQuantityNow(
  lots: readonly GodownLot[],
  godownId: string | null | undefined,
  lotNumber: string | null | undefined,
): number {
  if (!godownId || !lotNumber) return 0;
  return Math.max(0, Number(findLot(lots, String(godownId), String(lotNumber))?.quantity_qtl) || 0);
}

/**
 * Why this arrival cannot be recorded as entered, or null. A missing lot number and a lot
 * number that another product already uses in this godown are the only reasons.
 */
export function arrivalProblem(
  lots: readonly GodownLot[],
  godownId: string,
  arrival: GodownArrival,
): string | null {
  if (!arrival.lot.trim()) return "Enter the lot number";
  const lot = findLot(lots, godownId, arrival.lot);
  if (lot && lotProduct(lot) !== arrival.product)
    return `Lot ${lot.lot_number} holds ${productLabel(lotProduct(lot))}. Use another lot number for ${productLabel(arrival.product)}.`;
  return null;
}

/**
 * The variety already in the lot when it differs from the one coming in; null for a new
 * lot, a matching variety, or a variety not recorded on either side. A warning, never a block.
 */
export function lotVarietyMismatch(
  lots: readonly GodownLot[],
  godownId: string,
  arrival: GodownArrival,
): string | null {
  const lot = findLot(lots, godownId, arrival.lot);
  if (!lot || lotProduct(lot) !== arrival.product) return null;
  const inside = token(lot.variety);
  const incoming = token(arrival.variety);
  if (!inside || !incoming || inside === "—" || incoming === "—" || inside === incoming)
    return null;
  return String(lot.variety).trim();
}
