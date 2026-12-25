import { describe, expect, it } from "vitest";
import { plantBatchesInDryer } from "@/lib/dryer-assignments";
import { getDryerActivityDisplayStatus } from "@/lib/storage-activity";
import { destinationsHeading } from "@/lib/storage-moves";

const plantBatchById = new Map([
  ["pb-1", { id: "pb-1", drying_session_id: "s-1", plant_batch_number: 1, process: "boiled" }],
  ["pb-2", { id: "pb-2", drying_session_id: "clean-issue-x", plant_batch_number: 2 }],
]);
const holding = {
  dryer_id: "d-1",
  plant_batch_id: "pb-2",
  quantity: 40,
  status: "open",
  transferred_at: "2026-12-01T00:00:00Z",
};

describe("plant batches shown on a dryer card", () => {
  it("lists a load that arrived without a drying session", () => {
    const entries = plantBatchesInDryer({
      dryerId: "d-1",
      sessionEntries: [],
      holdings: [holding],
      plantBatchById,
      loaded: { process: "raw", variety: "Sona" },
    });
    expect(entries).toEqual([
      {
        sessionId: "clean-issue-x",
        plantBatchId: "pb-2",
        plantBatchNumber: 2,
        quantity: 40,
        process: "raw",
        variety: "Sona",
      },
    ]);
  });

  it("does not list a batch twice, or loads that left or belong to another dryer", () => {
    const sessionEntry = {
      sessionId: "s-1",
      plantBatchId: "pb-1",
      plantBatchNumber: 1,
      quantity: 10,
      process: "boiled",
      variety: null,
    };
    const entries = plantBatchesInDryer({
      dryerId: "d-1",
      sessionEntries: [sessionEntry],
      holdings: [
        { ...holding, plant_batch_id: "pb-1" },
        { ...holding, status: "closed" },
        { ...holding, dryer_id: "d-2" },
        { ...holding, transferred_at: null },
      ],
      plantBatchById,
    });
    expect(entries).toEqual([sessionEntry]);
  });
});

describe("a dryer that is off but holds grain", () => {
  it("shows Holding even before a drying batch exists", () => {
    expect(
      getDryerActivityDisplayStatus({
        isRunning: false,
        activityStatus: "holding",
        hasActiveUnload: false,
        hasCurrentBatch: false,
        quantity: 25,
      }).status,
    ).toBe("Holding");
  });

  it("shows Empty with nothing inside", () => {
    expect(
      getDryerActivityDisplayStatus({
        isRunning: false,
        activityStatus: "holding",
        hasActiveUnload: false,
        quantity: 0,
      }).status,
    ).toBe("Empty");
  });
});

describe("heading over unload destinations", () => {
  it("names the kind of place the grain goes to", () => {
    expect(destinationsHeading(["paddy_silo", "mill_paddy_silo"])).toBe("To Silos");
    expect(destinationsHeading(["boiler"])).toBe("To Boilers");
    expect(destinationsHeading(["cooker", "cooker"])).toBe("To Cookers");
    expect(destinationsHeading(["dryer"])).toBe("To Dryers");
  });

  it("stays neutral when the kinds differ or are unknown", () => {
    expect(destinationsHeading(["boiler", "paddy_silo"])).toBe("To Destinations");
    expect(destinationsHeading([undefined])).toBe("To Destinations");
    expect(destinationsHeading([])).toBe("To Destinations");
  });
});
