import { describe, expect, it } from "vitest";
import { splitIssue } from "@/lib/issue-split";

describe("splitIssue", () => {
  it("never gives a second silo more than is left on the input batch", () => {
    const sources = [
      { id: "a", issued_qty: 10, used_qty: 0 },
      { id: "b", issued_qty: 20, used_qty: 0 },
    ];
    const plan = [
      { id: "silo-1", qtyQtl: 6 },
      { id: "silo-2", qtyQtl: 14 },
    ];
    const { shares, left } = splitIssue(sources, plan, 20);
    expect(shares.map((share) => [share.issued.id, share.placeId, share.quantity])).toEqual([
      ["a", "silo-1", 6],
      ["a", "silo-2", 4],
      ["b", "silo-2", 10],
    ]);
    expect(left).toBe(0);
    const fromA = shares
      .filter((share) => share.issued.id === "a")
      .reduce((sum, share) => sum + share.quantity, 0);
    expect(fromA).toBe(10);
  });

  it("counts what was already used and reports what could not be placed", () => {
    const { shares, left } = splitIssue(
      [{ id: "a", issued_qty: 33, used_qty: 30 }],
      [
        { id: "silo-1", qtyQtl: 2 },
        { id: "silo-2", qtyQtl: 5 },
      ],
      5,
    );
    expect(shares.map((share) => [share.placeId, share.quantity])).toEqual([
      ["silo-1", 2],
      ["silo-2", 1],
    ]);
    expect(left).toBe(2);
  });
});
