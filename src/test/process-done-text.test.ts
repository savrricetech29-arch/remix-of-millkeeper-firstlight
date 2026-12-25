import { describe, expect, it } from "vitest";
import { doneSeconds, processDoneText, storedProcessDone } from "@/lib/process-done";

describe("processDoneText", () => {
  it("lists only the steps that ran", () => {
    expect(processDoneText({ dry: 63, boil: 0, steam: 0 })).toBe("Dry 00:01:03");
    expect(processDoneText({ dry: 63, boil: 600, steam: 0 })).toBe("Dry 00:01:03 • Boil 00:10:00");
  });
  it("is empty when nothing has been dried or cooked", () => {
    expect(processDoneText({ dry: 0, boil: 0, steam: 0 })).toBe("");
  });
});

describe("one wording for Process Done on every screen", () => {
  it("adds up what a batch has been through, however many times each step ran", () => {
    expect(
      processDoneText(
        doneSeconds([
          { step: "dry", seconds: 64 },
          { step: "boil", seconds: 21 },
          { step: "dry", seconds: 61 },
        ]),
      ),
    ).toBe("Dry 00:02:05 • Boil 00:00:21");
  });
  it("puts process done saved with a movement in the same wording, without the zeros", () => {
    expect(storedProcessDone("Done-Steam • Dry-00:10:00 • Boil-00:00:00 • Steam-00:05:00")).toBe(
      "Dry 00:10:00 • Steam 00:05:00",
    );
    expect(storedProcessDone("Dry 00:01:03 • Boil 00:10:00")).toBe("Dry 00:01:03 • Boil 00:10:00");
  });
  it("adds up a machine card's separate runs", () => {
    expect(storedProcessDone("Dry 1 — 00:20:00 • Dry 2 — 00:10:00")).toBe("Dry 00:30:00");
  });
  it("is empty when every saved time is zero and keeps text that names no time", () => {
    expect(storedProcessDone("Done-— • Dry-00:00:00 • Boil-00:00:00 • Steam-00:00:00")).toBe("");
    expect(storedProcessDone("Boiled")).toBe("Boiled");
    expect(storedProcessDone(null)).toBe("");
  });
});
