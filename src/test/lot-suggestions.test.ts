import { describe, expect, it } from "vitest";
import {
  filterLotSuggestions,
  lotSuggestionLabel,
  lotSuggestions,
  type LotRow,
} from "@/lib/lot-suggestions";

const row = (over: Partial<LotRow>): LotRow => ({
  intakeId: "i",
  lotNumber: "1",
  variety: "Sona",
  location: "Godown 1",
  remainingQtl: 100,
  unloadCompleted: true,
  ...over,
});

describe("lot suggestions for a variety", () => {
  it("lists every lot where the variety is located, once each, with its godown", () => {
    const rows = [
      row({ intakeId: "a", lotNumber: "2", location: "Godown 2" }),
      row({ intakeId: "b", lotNumber: "1", location: "Godown 1" }),
      row({ intakeId: "c", lotNumber: "1", location: "Godown 1" }),
      row({ intakeId: "d", lotNumber: "7", variety: "RNR" }),
    ];
    expect(lotSuggestions(rows, "sona").map(lotSuggestionLabel)).toEqual([
      "2 · Godown 2",
      "1 · Godown 1",
    ]);
  });

  it("leaves out emptied lots, lots without a number and the truck being unloaded", () => {
    const rows = [
      row({ intakeId: "self", lotNumber: "9" }),
      row({ intakeId: "a", lotNumber: "3", remainingQtl: 0 }),
      row({ intakeId: "b", lotNumber: " " }),
      row({ intakeId: "c", lotNumber: "4", remainingQtl: 0, unloadCompleted: false }),
    ];
    expect(lotSuggestions(rows, "Sona", { excludeIntakeId: "self" }).map((s) => s.lot)).toEqual([
      "4",
    ]);
  });

  it("returns nothing without a variety", () => {
    expect(lotSuggestions([row({})], "")).toEqual([]);
  });

  it("narrows to what is typed", () => {
    const list = lotSuggestions(
      [row({ intakeId: "a", lotNumber: "12" }), row({ intakeId: "b", lotNumber: "5" })],
      "Sona",
    );
    expect(filterLotSuggestions(list, "1").map((s) => s.lot)).toEqual(["12"]);
    expect(filterLotSuggestions(list, "5").map((s) => s.lot)).toEqual(["12", "5"]);
    expect(filterLotSuggestions(list, "").length).toBe(2);
  });
});
