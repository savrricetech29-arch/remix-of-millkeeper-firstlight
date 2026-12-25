import { describe, expect, it } from "vitest";
import { buildFinalRiceEntries, buildGodownEntries, type InventoryEntry } from "@/lib/inventory";
import { allocateSaleLots, sellableRiceLots } from "@/lib/rice-sales";
import {
  movePath,
  placeEntries,
  siloTransferKinds,
  storageEntries,
  storageMoveLots,
} from "@/lib/storage-moves";
import { DESTINATION_TYPES } from "@/lib/transfer-rules";

const lot = (over: Partial<InventoryEntry>): InventoryEntry => ({
  id: "x",
  lotNumber: "—",
  variety: "Sona",
  quantity: 10,
  processStage: "Raw rice",
  sourceLabel: "RB 1",
  movementHistory: [],
  ...over,
});

const polished = [
  {
    id: "d1",
    final_rice_silo_id: "final-1",
    quantity_qtl: 100,
    remaining_qty_qtl: 100,
    sequence_no: 1,
    polishing_batch_id: {
      id: "pb1",
      status: "completed",
      batch_number: "RB 1",
      completed_at: "2026-01-01T00:00:00Z",
    },
  },
];
const moveToGodown = {
  id: "m1",
  status: "unloaded",
  qty: 40,
  paddy_silo_id: "final-1",
  unload_silo_id: "godown-1",
  created_at: "2026-01-02T00:00:00Z",
  unloaded_at: "2026-01-02T00:00:00Z",
  issued_group_key: "RB 1",
  rice_stage: "finished",
};

describe("selling rice from wherever it is kept", () => {
  it("offers finished rice that was moved into a godown silo", () => {
    const godown = sellableRiceLots(buildGodownEntries("godown-1", [moveToGodown]));
    expect(godown.map((entry) => entry.quantity)).toEqual([40]);
    expect(godown[0]?.riceStage).toBe("finished");
  });

  it("no longer offers in the final rice silo what was moved out of it or sold from it", () => {
    const afterMove = buildFinalRiceEntries("final-1", polished, [moveToGodown]);
    expect(afterMove.reduce((sum, entry) => sum + entry.quantity, 0)).toBe(60);
    const sold = {
      id: "s1",
      status: "sold",
      qty: 25,
      paddy_silo_id: "final-1",
      created_at: "2026-01-03T00:00:00Z",
    };
    const afterSale = buildFinalRiceEntries("final-1", polished, [moveToGodown, sold]);
    expect(afterSale.reduce((sum, entry) => sum + entry.quantity, 0)).toBe(35);
  });

  it("keeps finished rice finished when it moves on", () => {
    const lots = storageMoveLots(buildFinalRiceEntries("final-1", polished, []), 30);
    expect(lots.map((entry) => entry.rice_stage)).toEqual(["finished"]);
  });

  it("offers whatever an allowed place holds, polished or not", () => {
    const entries = [
      lot({ id: "a", riceStage: "unpolished" }),
      lot({ id: "b", riceStage: "finished" }),
      lot({ id: "c" }),
      lot({ id: "d", quantity: 0 }),
    ];
    expect(sellableRiceLots(entries).map((entry) => entry.id)).toEqual(["a", "b", "c"]);
    expect(allocateSaleLots(entries, 30)?.map((entry) => entry.rice_stage)).toEqual([
      "unpolished",
      "finished",
      null,
    ]);
  });

  it("treats a godown like a godown silo", () => {
    expect(
      storageEntries({ id: "godown-1", type: "godown" }, { dryingEvents: [moveToGodown] }).map(
        (entry) => entry.quantity,
      ),
    ).toEqual([40]);
    expect(movePath("godown", "cooker")).toBe("cooker_issue");
    expect(movePath("dryer", "godown")).toBe("dryer_unload");
  });

  it("offers all a dryer, cooker or boiler holds, and never more", () => {
    const empty = placeEntries({ id: "c1", type: "cooker", quantity: 0 }, { dryingEvents: [] });
    expect(empty).toEqual([]);
    const cooker = placeEntries({ id: "c1", type: "cooker", quantity: 12 }, { dryingEvents: [] });
    expect(cooker.map((entry) => entry.quantity)).toEqual([12]);
    const dryerLoad = {
      id: "e1",
      status: "issued",
      dryer_id: "d1",
      qty: 50,
      created_at: "2026-01-02T00:00:00Z",
      issued_group_key: "IB 7",
    };
    const dryer = placeEntries(
      { id: "d1", type: "dryer", quantity: 30 },
      { dryingEvents: [dryerLoad] },
    );
    expect(dryer.reduce((sum, entry) => sum + entry.quantity, 0)).toBe(30);
  });

  it("takes a load from the oldest lots first and refuses more than is there", () => {
    const entries = [
      lot({ id: "a", quantity: 10, riceStage: "finished" }),
      lot({ id: "b", quantity: 5, riceStage: "finished" }),
    ];
    expect(allocateSaleLots(entries, 12)?.map((entry) => entry.quantity)).toEqual([10, 2]);
    expect(allocateSaleLots(entries, 16)).toBeNull();
  });
});

describe("unloading from the Silos tab", () => {
  it("offers destinations for cookers and boilers as it does for dryers", () => {
    expect(siloTransferKinds("cooker", DESTINATION_TYPES)).toContain("paddy_silo");
    expect(siloTransferKinds("boiler", DESTINATION_TYPES)).toContain("mill_paddy_silo");
    expect(siloTransferKinds("polisher", DESTINATION_TYPES)).toEqual([]);
  });
});
