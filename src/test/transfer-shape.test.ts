import { describe, expect, it } from "vitest";
import { canAddDestination, canAddSource, isManyToMany } from "@/lib/transfer-shape";
import { splitSourceAllocations } from "@/lib/dryer-issue";

describe("one movement of grain", () => {
  it("allows several sources into one destination", () => {
    expect(isManyToMany(3, 1)).toBe(false);
    expect(canAddSource(2, 1)).toBe(true);
  });

  it("allows one source into several destinations", () => {
    expect(isManyToMany(1, 3)).toBe(false);
    expect(canAddDestination(1, 2)).toBe(true);
  });

  it("never allows several sources into several destinations", () => {
    expect(isManyToMany(2, 2)).toBe(true);
    expect(canAddSource(1, 2)).toBe(false);
    expect(canAddDestination(2, 1)).toBe(false);
  });

  it("lets the first source and the first destination be picked in any order", () => {
    expect(canAddSource(0, 3)).toBe(true);
    expect(canAddDestination(3, 0)).toBe(true);
  });
});

describe("one source split over several destinations", () => {
  it("gives each destination its own share, oldest batch first, without using a batch twice", () => {
    const parts = splitSourceAllocations(
      [
        { batchId: "a", quantity: 40 },
        { batchId: "b", quantity: 60 },
      ],
      "silo-1",
      [50, 50],
    );
    expect(parts.map((rows) => rows.map((row) => [row.source_batch_id, row.quantity]))).toEqual([
      [
        ["a", 40],
        ["b", 10],
      ],
      [["b", 50]],
    ]);
  });
});
