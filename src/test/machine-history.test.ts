import { describe, expect, it } from "vitest";
import { buildMachineHistoryEntries } from "@/lib/machine-history";

const at = (time: string) => new Date(`2026-12-24T${time}Z`).getTime();

describe("buildMachineHistoryEntries", () => {
  it("lists a load issued from a silo with its own times, variety and process", () => {
    const [entry] = buildMachineHistoryEntries({
      machineId: "cooker-2",
      machineType: "cooker",
      operations: [
        {
          id: "op-1",
          cooker_id: "cooker-2",
          quantity: 5,
          issued_at: "2026-12-24T09:00:00Z",
          transfer_completed_at: "2026-12-24T09:00:20Z",
          unload_started_at: "2026-12-24T10:00:00Z",
          unload_completed_at: "2026-12-24T10:00:30Z",
          source_variety: "VAR-A",
          source_process: "raw rice",
          cooker_plant_batches: [{ batch_number: 8, total_quantity: 5 }],
        },
        { id: "other", cooker_id: "cooker-1", transfer_completed_at: "2026-12-24T09:00:20Z" },
        { id: "pending", cooker_id: "cooker-2", transfer_completed_at: null },
      ],
      holdings: [],
    });
    expect(entry?.sourceLabel).toBe("Cooking Batch 8");
    expect(entry?.variety).toBe("VAR-A");
    expect(entry?.processStage).toBe("Raw rice");
    expect(entry?.quantity).toBe(5);
    expect(entry?.recordedTimes).toEqual({
      loadingStart: at("09:00:00"),
      loadingEnd: at("09:00:20"),
      unloadingStart: at("10:00:00"),
      unloadingEnd: at("10:00:30"),
    });
  });

  it("times a batch that arrived from another machine by its arrival, and lists waiting loads", () => {
    const entries = buildMachineHistoryEntries({
      machineId: "boiler-1",
      machineType: "boiler",
      operations: [
        {
          id: "op-2",
          cooker_id: "boiler-1",
          quantity: 5,
          plant_batch_id: "pb-13",
          issued_at: "2026-12-24T09:30:00Z",
          transfer_completed_at: "2026-12-24T09:30:00Z",
          cooker_operation_sources: [{ plant_batch_id: "pb-13" }],
          cooker_plant_batches: [{ batch_number: 9 }],
        },
      ],
      holdings: [
        {
          id: "h-1",
          cooker_id: "boiler-1",
          plant_batch_id: "pb-13",
          status: "closed",
          entered_at: "2026-12-24T09:10:00Z",
          transferred_at: "2026-12-24T09:10:08Z",
        },
        {
          id: "h-2",
          cooker_id: "boiler-1",
          plant_batch_id: "pb-14",
          quantity: 3,
          status: "open",
          entered_at: "2026-12-24T09:40:00Z",
          transferred_at: "2026-12-24T09:40:05Z",
          plant_batches: { plant_batch_number: 14, variety: "VAR-B", process: "steam rice" },
        },
      ],
    });
    expect(entries.map((entry) => entry.sourceLabel)).toEqual([
      "Plant Batch 14",
      "Boiling Batch 9",
    ]);
    expect(entries[1]?.recordedTimes).toEqual({
      loadingStart: at("09:10:00"),
      loadingEnd: at("09:10:08"),
      unloadingStart: null,
      unloadingEnd: null,
    });
    expect(entries[0]?.variety).toBe("VAR-B");
    expect(entries[0]?.recordedTimes?.unloadingEnd).toBeNull();
  });
});
