import { describe, expect, it } from "vitest";
import { isPlacePicked, pickedPlaces, placePickKinds, resolvePlacePicks } from "@/lib/place-picks";
import { setDestinationType, setDestinationUnit } from "@/lib/transfer-rules";

const places = [
  { id: "p1", type: "paddy_silo" },
  { id: "g1", type: "godown_silos" },
  { id: "r1", type: "rice_silo" },
  { id: "f1", type: "final_rice_silo" },
  { id: "f2", type: "final_rice_silo" },
  { id: "d1", type: "dryer" },
];

describe("the places Sales and Issue to Production may use", () => {
  it("keeps today's places until Settings saves a list", () => {
    const picks = resolvePlacePicks([]);
    expect(pickedPlaces(picks.sales, places).map((place) => place.id)).toEqual([
      "g1",
      "r1",
      "f1",
      "f2",
    ]);
    expect(pickedPlaces(picks.issue_to_production, places).map((place) => place.id)).toEqual([
      "p1",
    ]);
  });

  it("offers every kind of container for Issue to Production", () => {
    expect(placePickKinds("issue_to_production")).toEqual([
      "godown",
      "paddy_silo",
      "mill_paddy_silo",
      "godown_silos",
      "dryer",
      "cooker",
      "boiler",
      "rice_silo",
      "final_rice_silo",
    ]);
    const picks = resolvePlacePicks([
      {
        source_type: "issue_to_production",
        destination_types: ["dryer", "godown_silos"],
        excluded_ids: [],
      },
    ]);
    expect(pickedPlaces(picks.issue_to_production, places).map((place) => place.id)).toEqual([
      "g1",
      "d1",
    ]);
  });

  it("lets Sales load from every kind of place, godowns and machines included, never a batti or polisher", () => {
    expect(placePickKinds("sales")).toEqual(placePickKinds("issue_to_production"));
    const picks = resolvePlacePicks([
      {
        source_type: "sales",
        destination_types: ["dryer", "godown", "batti", "polisher"],
        excluded_ids: [],
      },
    ]);
    expect(picks.sales.types).toEqual(["godown", "dryer"]);
  });

  it("shows exactly the units left in a picked kind", () => {
    const picks = resolvePlacePicks([
      { source_type: "sales", destination_types: ["final_rice_silo"], excluded_ids: ["f2"] },
    ]);
    expect(pickedPlaces(picks.sales, places).map((place) => place.id)).toEqual(["f1"]);
    const back = setDestinationUnit(picks.sales, "f2", true);
    expect(isPlacePicked(back, { id: "f2", type: "final_rice_silo" })).toBe(true);
    const off = setDestinationType(back, "final_rice_silo", false, ["f1", "f2"]);
    expect(pickedPlaces(off, places)).toEqual([]);
  });
});
