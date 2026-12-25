import { describe, expect, it } from "vitest";
import { canonicalVariety, distinctVarieties, suggestVarieties } from "@/lib/variety-suggestions";

describe("variety suggestions", () => {
  it("treats different spellings of one variety as the same variety", () => {
    expect(distinctVarieties(["BPT 5204", "bpt5204", "BPT 5204", "RNR", null, " "])).toEqual([
      "BPT 5204",
      "RNR",
    ]);
  });

  it("offers every known variety before typing and filters while typing", () => {
    const known = ["BPT 5204", "RNR", "Sona Masoori"];
    expect(suggestVarieties(known, "")).toEqual(known);
    expect(suggestVarieties(known, "bp")).toEqual(["BPT 5204"]);
    expect(suggestVarieties(known, "RNR")).toEqual([]);
  });

  it("snaps a typed variety to the spelling already saved", () => {
    const known = ["BPT 5204", "RNR"];
    expect(canonicalVariety(known, " bpt5204 ")).toBe("BPT 5204");
    expect(canonicalVariety(known, " New Kind ")).toBe("New Kind");
  });
});
