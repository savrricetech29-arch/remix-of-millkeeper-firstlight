import { describe, expect, it } from "vitest";
import { dryerSourceAllocations, planDryerUnload } from "@/lib/dryer-issue";

describe("issue from a paddy silo to a dryer", () => {
  it("takes from the oldest batch first and keeps each batch separate", () => {
    const rows = dryerSourceAllocations(
      [
        { batchId: "a", quantity: 40, sourceItem: { id: "issue-a" } },
        { batchId: "b", quantity: 60, sourceType: "dried_plant_batch", sourceBatchId: "dried-b" },
      ],
      "silo-1",
      70,
    );
    expect(rows).toEqual([
      {
        source_silo_id: "silo-1",
        source_type: "paddy_batch",
        source_batch_id: "a",
        source_issue_id: "issue-a",
        quantity: 40,
      },
      {
        source_silo_id: "silo-1",
        source_type: "dried_plant_batch",
        source_batch_id: "dried-b",
        source_issue_id: null,
        quantity: 30,
      },
    ]);
  });

  it("moves stock the batch records do not cover with the last batch", () => {
    expect(dryerSourceAllocations([{ batchId: "a", quantity: 40 }], "s", 50)[0]?.quantity).toBe(50);
    expect(dryerSourceAllocations([], "s", 5)).toEqual([
      {
        source_silo_id: "s",
        source_type: "silo_allocation",
        source_batch_id: null,
        source_issue_id: null,
        quantity: 5,
      },
    ]);
  });
});

describe("unloading a dryer from the Silos screen", () => {
  it("takes from the oldest finished batch first and skips what is already on its way out", () => {
    const dried = [
      { id: "a", remaining_quantity: 30 },
      { id: "b", total_quantity: 50, unloaded_quantity: 10, remaining_quantity: null },
    ];
    expect(
      planDryerUnload(dried, [{ dried_plant_batch_id: "a", unload_quantity: 20 }], 25),
    ).toEqual([
      { driedBatchId: "a", quantity: 10 },
      { driedBatchId: "b", quantity: 15 },
    ]);
  });

  it("does not start an unload for more than the dryer has finished", () => {
    expect(planDryerUnload([{ id: "a", remaining_quantity: 30 }], [], 31)).toBeNull();
    expect(planDryerUnload([], [], 5)).toBeNull();
  });
});
