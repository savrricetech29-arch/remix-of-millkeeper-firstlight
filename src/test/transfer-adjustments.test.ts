import { describe, expect, it } from "vitest";
import {
  adjustmentPayload,
  adjustmentsError,
  cleanReasons,
  limitAddition,
  percentOfSent,
  quantityOfSent,
  reasonsError,
  reasonsFor,
  receivedQuantity,
  withReceivedQuantity,
  type AdjustmentEntry,
} from "@/lib/transfer-adjustments";

const entry = (over: Partial<AdjustmentEntry>): AdjustmentEntry => ({
  key: "k",
  destinationId: "silo-1",
  direction: "deduct",
  reason: "Pipe leakage",
  quantity: 1,
  ...over,
});

describe("deductions and additions on a transfer", () => {
  it("fills the quantity from a percentage and the percentage from a quantity", () => {
    expect(quantityOfSent(2, 50)).toBe(1);
    expect(percentOfSent(1, 50)).toBe(2);
    expect(percentOfSent(1, 0)).toBe(0);
  });

  it("a destination receives what was sent, less its deductions, plus its additions", () => {
    const entries = [
      entry({ quantity: 2 }),
      entry({ direction: "add", reason: "Left on floor", quantity: 0.5 }),
      entry({ destinationId: "silo-2", quantity: 3 }),
    ];
    expect(receivedQuantity(40, entries, "silo-1")).toBe(38.5);
    // Each destination is worked out separately.
    expect(receivedQuantity(60, entries, "silo-2")).toBe(57);
    expect(receivedQuantity(10, entries, "silo-3")).toBe(10);
  });

  it("typing what arrived records the difference as a deduction or an addition", () => {
    const reasons = { deduct: ["Dryness"], add: [] };
    const less = withReceivedQuantity([], "silo-1", 40, 39.2, reasons, () => "new");
    expect(less).toEqual([entry({ key: "new", reason: "Dryness", quantity: 0.8 })]);
    const more = withReceivedQuantity(less, "silo-1", 40, 40.5, reasons, () => "new2");
    expect(more[1]).toEqual(
      entry({ key: "new2", direction: "add", reason: "Other", quantity: 1.3 }),
    );
    expect(receivedQuantity(40, more, "silo-1")).toBe(40.5);
    expect(withReceivedQuantity(more, "silo-1", 40, 40.5, reasons, () => "x")).toHaveLength(2);
  });

  it("refuses deductions that take away everything, and entries without a reason", () => {
    expect(adjustmentsError(5, [entry({ quantity: 5 })], "silo-1")).toBe(
      "The deductions cannot take away everything that was moved",
    );
    expect(adjustmentsError(5, [entry({ reason: " " })], "silo-1")).toBe(
      "Choose a reason for every deduction and addition",
    );
    expect(adjustmentsError(5, [entry({ quantity: 1 })], "silo-1")).toBeNull();
  });

  it("sends only filled entries to the database", () => {
    expect(
      adjustmentPayload([
        entry({ quantity: 0 }),
        entry({ quantity: 1.23456, reason: " Dryness " }),
      ]),
    ).toEqual([
      { destination_id: "silo-1", direction: "deduct", reason: "Dryness", quantity: 1.235 },
    ]);
  });
});

describe("reasons per kind of place", () => {
  it("a kind with nothing saved keeps the defaults", () => {
    expect(reasonsFor([], ["dryer"])).toEqual({
      deduct: ["Pipe leakage", "Dryness"],
      add: ["Left on floor"],
    });
  });

  it("uses what Settings saved for the kind, including an empty list", () => {
    const rows = [
      { source_type: "dryer", direction: "deduct", reasons: ["Dust"] },
      { source_type: "dryer", direction: "add", reasons: [] },
      { source_type: "batti", direction: "deduct", reasons: ["Spillage", "dust"] },
    ];
    expect(reasonsFor(rows, ["dryer"])).toEqual({ deduct: ["Dust"], add: [] });
    // Several kinds emptied together offer each reason once.
    expect(reasonsFor(rows, ["dryer", "batti"]).deduct).toEqual(["Dust", "Spillage"]);
  });

  it("cleans and checks a list before it is saved", () => {
    expect(cleanReasons([" Dust ", "dust", "", "Pipe  leakage"])).toEqual(["Dust", "Pipe leakage"]);
    expect(reasonsError(["Dust", "dust"])).toBe("Each reason can appear only once");
    expect(reasonsError(["x".repeat(41)])).toBe("A reason can be up to 40 characters");
    expect(reasonsError(["Dust", ""])).toBeNull();
  });
});

describe("additions stop at the room left in the destination", () => {
  it("cuts an addition back so what arrives fits the room left", () => {
    // 10 ton sent into a place with 11 ton of room: at most 1 ton can be added.
    const add = entry({ key: "a", direction: "add", quantity: 0 });
    expect(limitAddition([add], add, 3, 10, 11)).toBe(1);
    // A 2 ton deduction on the same place leaves room for 3 ton of additions.
    const deduct = entry({ key: "d", quantity: 2 });
    expect(limitAddition([add, deduct], add, 5, 10, 11)).toBe(3);
  });

  it("does not limit deductions, or places with no capacity set", () => {
    const deduct = entry({ key: "d", quantity: 0 });
    expect(limitAddition([deduct], deduct, 4, 10, 11)).toBe(4);
    const add = entry({ key: "a", direction: "add", quantity: 0 });
    expect(limitAddition([add], add, 4, 10, null)).toBe(4);
  });

  it("refuses to save an addition that would overfill the place", () => {
    const add = entry({ direction: "add", quantity: 3 });
    expect(adjustmentsError(10, [add], "silo-1", 11)).toBe(
      "The additions make more arrive than this place has room for",
    );
    expect(
      adjustmentsError(10, [entry({ direction: "add", quantity: 1 })], "silo-1", 11),
    ).toBeNull();
    expect(adjustmentsError(10, [add], "silo-1")).toBeNull();
  });
});
