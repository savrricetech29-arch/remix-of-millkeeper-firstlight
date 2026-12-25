import { movePath, storageEntries, storageMoveLots } from "@/lib/storage-moves";
import { describe, expect, it } from "vitest";
import {
  DESTINATION_TYPES,
  TRANSFER_SOURCES,
  destinationsForAll,
  sourcesIntoAny,
  allowedDestinations,
  allowedSources,
  isDestinationAllowed,
  resolveTransferRules,
  setDestinationType,
  setDestinationUnit,
} from "@/lib/transfer-rules";

const places = [
  { id: "p1", type: "paddy_silo" },
  { id: "p2", type: "paddy_silo" },
  { id: "m1", type: "mill_paddy_silo" },
  { id: "d1", type: "dryer" },
  { id: "c1", type: "cooker" },
  { id: "g1", type: "godown_silos" },
];
const ids = (list: Array<{ id: string }>) => list.map((place) => place.id);

describe("allowed destinations", () => {
  it("keeps today's destinations until Settings changes them", () => {
    const rules = resolveTransferRules([]);
    expect(ids(allowedDestinations(rules, "paddy_silo", places))).toEqual(["d1", "c1"]);
    expect(ids(allowedDestinations(rules, "dryer", places))).toEqual([
      "p1",
      "p2",
      "m1",
      "c1",
      "g1",
    ]);
    expect(ids(allowedDestinations(rules, "cooker", places))).toEqual([
      "p1",
      "p2",
      "m1",
      "c1",
      "g1",
    ]);
  });

  it("allows a dryer to go to Paddy silo 1 but not Paddy silo 2", () => {
    const rules = resolveTransferRules([
      { source_type: "dryer", destination_types: ["paddy_silo"], excluded_ids: ["p2"] },
    ]);
    expect(ids(allowedDestinations(rules, "dryer", places))).toEqual(["p1"]);
    expect(isDestinationAllowed(rules, "dryer", { id: "p2", type: "paddy_silo" })).toBe(false);
  });

  it("selects every unit when a kind is picked, and lets single units be removed", () => {
    const start = { types: [] as string[], excluded: [] as string[] };
    const picked = setDestinationType(start, "paddy_silo", true, ["p1", "p2"]);
    expect(picked).toEqual({ types: ["paddy_silo"], excluded: [] });
    const without = setDestinationUnit(picked, "p2", false);
    expect(without.excluded).toEqual(["p2"]);
    expect(setDestinationUnit(without, "p2", true).excluded).toEqual([]);
    expect(setDestinationType(without, "paddy_silo", false, ["p1", "p2"])).toEqual({
      types: [],
      excluded: [],
    });
  });

  it("shows only the sources that may go into the chosen machine", () => {
    const rules = resolveTransferRules([
      { source_type: "mill_paddy_silo", destination_types: [], excluded_ids: [] },
      { source_type: "paddy_silo", destination_types: ["cooker", "dryer"], excluded_ids: ["c1"] },
    ]);
    expect(ids(allowedSources(rules, { id: "c1", type: "cooker" }, places.slice(0, 3)))).toEqual(
      [],
    );
    expect(ids(allowedSources(rules, { id: "d1", type: "dryer" }, places.slice(0, 3)))).toEqual([
      "p1",
      "p2",
    ]);
  });

  it("lets every kind of container be picked as a destination for every other", () => {
    const rules = resolveTransferRules([
      {
        source_type: "rice_silo",
        destination_types: ["dryer", "paddy_silo", "not_a_place"],
        excluded_ids: null,
      },
      { source_type: "godown_silos", destination_types: ["final_rice_silo"], excluded_ids: null },
    ]);
    expect(rules.rice_silo.types).toEqual(["paddy_silo", "dryer"]);
    expect(isDestinationAllowed(rules, "rice_silo", { id: "p1", type: "paddy_silo" })).toBe(true);
    expect(rules.godown_silos.types).toEqual(["final_rice_silo"]);
    for (const source of TRANSFER_SOURCES) {
      let rule = { types: [] as string[], excluded: [] as string[] };
      for (const type of DESTINATION_TYPES) rule = setDestinationType(rule, type, true, []);
      expect(rule.types).toHaveLength(9);
      // The Mill is not a container, so no movement record starts from it.
      if (source.key !== "mill") expect(movePath(source.key, "paddy_silo")).not.toBeNull();
    }
  });

  it("allows nothing out of godown and final rice silos until Settings says so", () => {
    const rules = resolveTransferRules([]);
    expect(allowedDestinations(rules, "godown_silos", places)).toEqual([]);
    expect(allowedDestinations(rules, "final_rice_silo", places)).toEqual([]);
  });
});

describe("mill paddy silos into dryers", () => {
  const silos = places.slice(0, 3);
  const dryers = [
    { id: "d1", type: "dryer" },
    { id: "d2", type: "dryer" },
  ];

  it("keeps mill paddy silos out of Issue to Dryer until Settings switches Dryers on", () => {
    expect(ids(sourcesIntoAny(resolveTransferRules([]), silos, dryers))).toEqual(["p1", "p2"]);
  });

  it("lists mill paddy silos once Dryers is switched on for them", () => {
    const rules = resolveTransferRules([
      {
        source_type: "mill_paddy_silo",
        destination_types: ["cooker", "dryer"],
        excluded_ids: ["d2"],
      },
    ]);
    expect(ids(sourcesIntoAny(rules, silos, dryers))).toEqual(["p1", "p2", "m1"]);
    // Only the dryers every selected silo may go into are offered.
    expect(ids(destinationsForAll(rules, [silos[0]!, silos[2]!], dryers))).toEqual(["d1"]);
    expect(ids(destinationsForAll(rules, [silos[0]!], dryers))).toEqual(["d1", "d2"]);
  });
});

describe("moving grain between any two containers", () => {
  it("knows which record moves grain for every pair of kinds", () => {
    expect(movePath("godown_silos", "paddy_silo")).toBe("storage");
    expect(movePath("final_rice_silo", "rice_silo")).toBe("storage");
    expect(movePath("rice_silo", "dryer")).toBe("dryer_issue");
    expect(movePath("godown_silos", "boiler")).toBe("cooker_issue");
    expect(movePath("dryer", "dryer")).toBe("dryer_unload");
    expect(movePath("boiler", "dryer")).toBe("cooker_unload");
    expect(movePath("paddy_silo", "not_a_place")).toBeNull();
  });

  const events = [
    {
      id: "e1",
      status: "unloaded",
      qty: 40,
      unload_silo_id: "g1",
      paddy_silo_id: null,
      created_at: "2026-01-01T00:00:00Z",
      unloaded_at: "2026-01-01T00:00:00Z",
      variety: "Sona",
      process: "steam rice",
      process_done: "Dry-01:00:00",
      issued_group_key: "Drying Batch 1",
      dried_plant_batch_id: "11111111-1111-4111-8111-111111111111",
    },
    {
      id: "e2",
      status: "unloaded",
      qty: 30,
      unload_silo_id: "g1",
      paddy_silo_id: null,
      created_at: "2026-01-02T00:00:00Z",
      unloaded_at: "2026-01-02T00:00:00Z",
      variety: "BPT",
      process: "raw rice",
      issued_group_key: "Drying Batch 2",
      dried_plant_batch_id: "22222222-2222-4222-8222-222222222222",
    },
  ];

  it("takes the oldest lot first and keeps what each lot carries", () => {
    const lots = storageMoveLots(
      storageEntries({ id: "g1", type: "godown_silos" }, { dryingEvents: events }),
      50,
    );
    expect(lots.map((lot) => lot.quantity)).toEqual([40, 10]);
    expect(lots[0]).toMatchObject({
      batch_name: "Drying Batch 1",
      variety: "Sona",
      process: "steam rice",
      process_done: "Dry-01:00:00",
      dried_plant_batch_id: "11111111-1111-4111-8111-111111111111",
    });
    expect(lots[1]).toMatchObject({ batch_name: "Drying Batch 2", variety: "BPT" });
  });

  it("shows what a move took out of one silo and brought into another", () => {
    const moved = [
      ...events,
      {
        id: "m1",
        status: "unloaded",
        qty: 40,
        paddy_silo_id: "g1",
        unload_silo_id: "r1",
        created_at: "2026-01-03T00:00:00Z",
        unloaded_at: "2026-01-03T00:00:00Z",
        variety: "Sona",
        process: "steam rice",
        process_done: "Dry-01:00:00",
        issued_group_key: "Drying Batch 1",
      },
    ];
    const left = storageEntries({ id: "g1", type: "godown_silos" }, { dryingEvents: moved });
    expect(left.map((entry) => [entry.sourceLabel, entry.quantity])).toEqual([
      ["Drying Batch 2", 30],
    ]);
    const arrived = storageEntries({ id: "r1", type: "rice_silo" }, { dryingEvents: moved });
    expect(arrived).toHaveLength(1);
    expect(arrived[0]).toMatchObject({
      quantity: 40,
      variety: "Sona",
      processDone: "Dry-01:00:00",
    });
  });

  it("takes a move out of a rice silo from its oldest production lot", () => {
    const runs = [
      { id: "run1", rice_silo_id: "r1", rice_qtl: 20, created_at: "2026-01-01T00:00:00Z" },
      { id: "run2", rice_silo_id: "r1", rice_qtl: 15, created_at: "2026-01-02T00:00:00Z" },
    ];
    const out = [
      {
        id: "m2",
        status: "unloaded",
        qty: 25,
        paddy_silo_id: "r1",
        unload_silo_id: "f1",
        created_at: "2026-01-05T00:00:00Z",
      },
    ];
    const left = storageEntries(
      { id: "r1", type: "rice_silo" },
      { productionRuns: runs, dryingEvents: out },
    );
    expect(left.map((entry) => [entry.id, entry.quantity])).toEqual([["run2", 10]]);
  });
});
