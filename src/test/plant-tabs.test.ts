import { describe, expect, it } from "vitest";
import { PLANT_SECTIONS, parsePlantTab, plantSectionOf } from "@/lib/plant-tabs";

describe("Plant page sections", () => {
  it("has Dryers, Cookers and Boilers, each with Issue, its run step and Unload", () => {
    expect(PLANT_SECTIONS.map((s) => [s.label, s.steps.map((step) => step.label)])).toEqual([
      ["Dryers", ["Issue", "Dry", "Unload"]],
      ["Cookers", ["Issue", "Cooker", "Unload"]],
      ["Boilers", ["Issue", "Boiler", "Unload"]],
    ]);
  });

  it("finds the section a step sits under", () => {
    expect(plantSectionOf("view")).toBeUndefined();
    expect(plantSectionOf("unload")?.id).toBe("dryers");
    expect(plantSectionOf("cooker-unload")?.id).toBe("cookers");
    expect(plantSectionOf("boiler")?.id).toBe("boilers");
  });

  it("opens a section on its Issue step and falls back to View", () => {
    expect(parsePlantTab("boilers")).toBe("issue-to-boiler");
    expect(parsePlantTab("dry")).toBe("dry");
    expect(parsePlantTab("nonsense")).toBe("view");
    expect(parsePlantTab(undefined)).toBe("view");
  });
});
