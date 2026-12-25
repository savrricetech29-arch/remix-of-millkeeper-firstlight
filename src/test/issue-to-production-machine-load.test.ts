import { describe, expect, it } from "vitest";
import { placeEntries } from "@/lib/storage-moves";

// A load finished from Issue to Production into a cooker or boiler leaves an arrival in the
// movement record; every screen names what the machine holds from it.
describe("a machine loaded from Issue to Production", () => {
  it("shows the load it holds, with its variety and process", () => {
    const entries = placeEntries(
      { id: "cooker-1", type: "cooker", quantity: 15 },
      {
        dryingEvents: [
          {
            id: "arrival-1",
            unload_silo_id: "cooker-1",
            qty: 15,
            status: "unloaded",
            created_at: "2026-12-23T09:00:00Z",
            unloaded_at: "2026-12-23T09:00:00Z",
            process: "raw rice",
            variety: "Sona",
            plant_batch_id: "pb-1",
          },
        ],
      },
    );
    expect(entries).toHaveLength(1);
    expect(entries[0]?.quantity).toBe(15);
    expect(entries[0]?.variety).toBe("Sona");
  });
});
