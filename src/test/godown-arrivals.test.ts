import { describe, expect, it } from "vitest";
import {
  arrivalProblem,
  isGodown,
  lotQuantityNow,
  lotVarietyMismatch,
  lotsOfProduct,
  resolveLot,
  type GodownLot,
} from "@/lib/godown-arrivals";

const lots: GodownLot[] = [
  { godown_id: "g1", lot_number: "A1", quantity_qtl: 12, product: "paddy", variety: "HMT" },
  { godown_id: "g1", lot_number: "R1", quantity_qtl: 4, product: "rice", variety: "Sona" },
  { godown_id: "g1", lot_number: "Old", quantity_qtl: 3, product: null, variety: null },
  { godown_id: "g1", lot_number: "Empty", quantity_qtl: 0, product: "rice", variety: "Sona" },
  { godown_id: "g2", lot_number: "A1", quantity_qtl: 5, product: "husk", variety: null },
];

describe("godown arrivals", () => {
  it("applies to godowns and godown silos alike", () => {
    expect(isGodown("godown")).toBe(true);
    expect(isGodown("godown_silos")).toBe(true);
  });

  it("when paddy is selected only the paddy lots of that godown are considered", () => {
    expect(lotsOfProduct(lots, "g1", "paddy").map((lot) => lot.lot_number)).toEqual(["A1", "Old"]);
    expect(lotsOfProduct(lots, "g1", "rice").map((lot) => lot.lot_number)).toEqual(["R1"]);
  });

  it("asks for the lot number", () => {
    expect(arrivalProblem(lots, "g1", { product: "paddy", lot: " ", variety: "HMT" })).toBe(
      "Enter the lot number",
    );
  });

  it("a different variety in the same lot is a warning, not a problem", () => {
    const arrival = { product: "paddy" as const, lot: "a1", variety: "BPT" };
    expect(arrivalProblem(lots, "g1", arrival)).toBeNull();
    expect(lotVarietyMismatch(lots, "g1", arrival)).toBe("HMT");
  });

  it("the same variety, a new lot or an emptied lot gives no warning", () => {
    expect(
      lotVarietyMismatch(lots, "g1", { product: "paddy", lot: "A1", variety: "hmt" }),
    ).toBeNull();
    expect(
      lotVarietyMismatch(lots, "g1", { product: "paddy", lot: "New", variety: "BPT" }),
    ).toBeNull();
    expect(
      lotVarietyMismatch(lots, "g1", { product: "rice", lot: "Empty", variety: "BPT" }),
    ).toBeNull();
  });

  it("a lot number another product uses in this godown must be changed", () => {
    expect(arrivalProblem(lots, "g1", { product: "paddy", lot: "R1", variety: "HMT" })).toBe(
      "Lot R1 holds Rice. Use another lot number for Paddy.",
    );
    expect(arrivalProblem(lots, "g2", { product: "husk", lot: "A1", variety: "" })).toBeNull();
  });

  it("joins an existing lot whatever the letter case typed", () => {
    expect(resolveLot(lots, "g1", " a1 ")).toBe("A1");
    expect(resolveLot(lots, "g1", " B7 ")).toBe("B7");
  });

  it("what a lot holds now is read from the godown's lot stock", () => {
    expect(lotQuantityNow(lots, "g1", "A1")).toBe(12);
    expect(lotQuantityNow(lots, "g1", "a1 ")).toBe(12);
    expect(lotQuantityNow(lots, "g1", "Empty")).toBe(0);
    expect(lotQuantityNow(lots, "g2", "Gone")).toBe(0);
  });
});
