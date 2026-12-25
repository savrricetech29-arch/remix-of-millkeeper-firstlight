import { describe, expect, it } from "vitest";
import {
  isMillBatchName,
  limitToRoom,
  millProcessParts,
  storePlan,
  storeRoomProblem,
} from "@/lib/mill-batches";
import { allowedDestinations, resolveTransferRules } from "@/lib/transfer-rules";

const places = [
  { id: "r1", type: "rice_silo" },
  { id: "r2", type: "rice_silo" },
  { id: "g1", type: "godown" },
  { id: "p1", type: "paddy_silo" },
];

describe("Mill Batches", () => {
  it("knows stock named MB1, MB2 as a Mill Batch and nothing else", () => {
    expect(isMillBatchName("MB1")).toBe(true);
    expect(isMillBatchName(" MB12 ")).toBe(true);
    expect(isMillBatchName("MILL BATCH 1")).toBe(false);
    expect(isMillBatchName("Drying Batch 1")).toBe(false);
    expect(isMillBatchName("")).toBe(false);
  });

  it("names every process inside a batch that mixed several", () => {
    expect(millProcessParts("raw rice, steam rice")).toEqual(["raw rice", "steam rice"]);
    expect(millProcessParts("raw rice")).toEqual(["raw rice"]);
    expect(millProcessParts(null)).toEqual([]);
  });

  it("stores the rice of one batch in one place or in several", () => {
    expect(storePlan([{ placeId: "r1", quantity: "80" }], 100)).toEqual({
      destinations: [{ place_id: "r1", quantity: 80 }],
      stored: 80,
      error: null,
    });
    const split = storePlan(
      [
        { placeId: "r1", quantity: "40" },
        { placeId: "g1", quantity: "30" },
      ],
      100,
    );
    expect(split.error).toBeNull();
    expect(split.stored).toBe(70);
  });

  it("refuses a missing place, a missing quantity, a place picked twice and more rice than went in", () => {
    expect(storePlan([{ placeId: "", quantity: "10" }], 100).error).toBe(
      "Choose where the rice is stored",
    );
    expect(storePlan([{ placeId: "r1", quantity: "" }], 100).error).toBe(
      "Enter a quantity for every place chosen",
    );
    expect(
      storePlan(
        [
          { placeId: "r1", quantity: "10" },
          { placeId: "r1", quantity: "10" },
        ],
        100,
      ).error,
    ).toBe("Each place can be chosen once");
    expect(storePlan([{ placeId: "r1", quantity: "100.5" }], 100).error).toBe(
      "This is more than went into the mill",
    );
  });

  it("offers rice silos from the Mill until Settings chooses, then exactly what Settings allows", () => {
    expect(
      allowedDestinations(resolveTransferRules([]), "mill", places).map((place) => place.id),
    ).toEqual(["r1", "r2"]);
    const chosen = resolveTransferRules([
      { source_type: "mill", destination_types: ["rice_silo", "godown"], excluded_ids: ["r2"] },
    ]);
    expect(allowedDestinations(chosen, "mill", places).map((place) => place.id)).toEqual([
      "r1",
      "g1",
    ]);
  });
});

// The records the database makes for a Mill Batch, as the screens read them.
import { storageEntries } from "@/lib/storage-moves";

describe("Mill Batches in storage", () => {
  const at = (hour: number) => `2026-12-22T${String(hour).padStart(2, "0")}:00:00Z`;
  const arrival = (
    id: string,
    place: string,
    qty: number,
    name: string,
    hour: number,
    extra = {},
  ) => ({
    id,
    qty,
    status: "unloaded",
    paddy_silo_id: null,
    unload_silo_id: place,
    issued_group_key: name,
    created_at: at(hour),
    unloaded_at: at(hour),
    ...extra,
  });
  const dryingEvents = [
    // Two paddy batches unloaded into the mill paddy silo.
    arrival("a", "mps", 30, "Drying Batch 91", 1, { process: "raw rice", variety: "BPT-5204" }),
    arrival("b", "mps", 20, "Cooking Batch 92", 2, { process: "steam rice", variety: "Sona" }),
    // MB1 takes 30 + 10 out of it, MB2 the last 10.
    {
      id: "c",
      qty: 30,
      status: "unloaded",
      paddy_silo_id: "mps",
      unload_silo_id: null,
      issued_group_key: "MB1",
      created_at: at(3),
    },
    {
      id: "d",
      qty: 10,
      status: "unloaded",
      paddy_silo_id: "mps",
      unload_silo_id: null,
      issued_group_key: "MB1",
      created_at: at(3),
    },
    {
      id: "e",
      qty: 10,
      status: "unloaded",
      paddy_silo_id: "mps",
      unload_silo_id: null,
      issued_group_key: "MB2",
      created_at: at(5),
    },
    // The rice of MB1 is split over two rice silos; MB2 joins it in the first.
    arrival("f", "r1", 20, "MB1", 4, {
      process: "raw rice, steam rice",
      variety: "BPT-5204, Sona",
      rice_stage: "unpolished",
    }),
    arrival("g", "r2", 8, "MB1", 4, {
      process: "raw rice, steam rice",
      variety: "BPT-5204, Sona",
      rice_stage: "unpolished",
    }),
    arrival("h", "r1", 7, "MB2", 6, {
      process: "steam rice",
      variety: "Sona",
      rice_stage: "unpolished",
    }),
  ];

  it("shows a silo that received a second batch as holding both, each under its own name", () => {
    const held = storageEntries({ id: "r1", type: "rice_silo" }, { dryingEvents });
    expect(held.map((entry) => [entry.sourceLabel, entry.quantity])).toEqual([
      ["MB1", 20],
      ["MB2", 7],
    ]);
    expect(
      storageEntries({ id: "r2", type: "rice_silo" }, { dryingEvents }).map(
        (entry) => entry.sourceLabel,
      ),
    ).toEqual(["MB1"]);
  });

  it("empties the mill paddy silo by what was issued to the mill", () => {
    expect(storageEntries({ id: "mps", type: "mill_paddy_silo" }, { dryingEvents })).toEqual([]);
    const afterFirst = storageEntries(
      { id: "mps", type: "mill_paddy_silo" },
      { dryingEvents: dryingEvents.filter((event) => event.id !== "e") },
    );
    expect(afterFirst.map((entry) => [entry.sourceLabel, entry.quantity])).toEqual([
      ["Cooking Batch 92", 10],
    ]);
  });
});

describe("Rice stored from the mill stops at the room left", () => {
  it("cuts a typed quantity back to the room left in the place", () => {
    expect(limitToRoom("30", 12.5)).toBe("12.5");
    expect(limitToRoom("12.5", 12.5)).toBe("12.5");
    expect(limitToRoom("8", 12.5)).toBe("8");
    expect(limitToRoom("30", 0)).toBe("0");
  });

  it("leaves the quantity alone when the place has no capacity set or nothing is typed", () => {
    expect(limitToRoom("30", null)).toBe("30");
    expect(limitToRoom("", 5)).toBe("");
  });

  it("names the first place whose share is more than its room", () => {
    const rows = [
      { place_id: "r1", quantity: 10 },
      { place_id: "r2", quantity: 9 },
    ];
    expect(storeRoomProblem(rows, { r1: 10, r2: 4 })).toEqual({ place_id: "r2", room: 4 });
    expect(storeRoomProblem(rows, { r1: 10, r2: null })).toBeNull();
  });
});
