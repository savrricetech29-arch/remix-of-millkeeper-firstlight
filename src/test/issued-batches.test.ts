import { describe, expect, it } from "vitest";
import { countIssuedBatches } from "@/lib/issued-batches";

describe("countIssuedBatches", () => {
  it("counts each paddy batch once, however many issue rows it has", () => {
    expect(
      countIssuedBatches([
        { id: "i1", batch_id: "a" },
        { id: "i2", batch_id: "b" },
        { id: "i3", batch_id: "a" },
        { id: "i4", batch_id: "c" },
      ]),
    ).toBe(3);
  });

  it("is zero for an empty group", () => {
    expect(countIssuedBatches([])).toBe(0);
  });
});
