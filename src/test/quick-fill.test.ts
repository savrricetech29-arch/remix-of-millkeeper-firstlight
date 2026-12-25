import { describe, expect, it } from "vitest";
import { addQuantity, matchSourceQuantity } from "@/lib/quick-fill";
import { getStatusTone } from "@/lib/storage-activity";

describe("Match Source", () => {
  it("fills one machine with exactly what the silos send", () => {
    expect(matchSourceQuantity({ sourceTotal: 70, room: 100 })).toBe(70);
  });
  it("gives a second machine only what the first has not taken", () => {
    expect(matchSourceQuantity({ sourceTotal: 70, otherDestinationsTotal: 50, room: 100 })).toBe(
      20,
    );
  });
  it("never fills past the room left in the machine", () => {
    expect(matchSourceQuantity({ sourceTotal: 70, room: 40 })).toBe(40);
  });
  it("keeps 3 decimals so the totals match exactly", () => {
    expect(matchSourceQuantity({ sourceTotal: 70.1234 })).toBe(70.123);
  });
});

describe("+10 / +50 chips", () => {
  it("adds the step", () => {
    expect(addQuantity(20, 10)).toBe(30);
    expect(addQuantity(0, 50)).toBe(50);
  });
  it("stops at what the silo holds", () => {
    expect(addQuantity(60, 50, 70)).toBe(70);
  });
});

describe("card status colour", () => {
  it("is amber while drying, cooking or boiling", () => {
    for (const activity of ["Drying", "Cooking", "Boiling"]) {
      expect(getStatusTone({ activity, quantity: 70, placeType: "dryer" })).toBe("running");
    }
  });
  it("is blue while loading or unloading", () => {
    expect(getStatusTone({ activity: "Loading", quantity: 0, placeType: "dryer" })).toBe(
      "transferring",
    );
    expect(getStatusTone({ activity: "unloading", quantity: 70, placeType: "paddy_silo" })).toBe(
      "transferring",
    );
  });
  it("is green for an empty machine ready for paddy and for a silo with stock", () => {
    expect(getStatusTone({ activity: "Holding", quantity: 0, placeType: "boiler" })).toBe("ready");
    expect(getStatusTone({ activity: "Holding", quantity: 70, placeType: "paddy_silo" })).toBe(
      "ready",
    );
  });
  it("is grey for an empty silo", () => {
    expect(getStatusTone({ activity: "Holding", quantity: 0, placeType: "paddy_silo" })).toBe(
      "idle",
    );
  });
});
