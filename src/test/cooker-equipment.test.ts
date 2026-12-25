import { describe, expect, it } from "vitest";
import { equipmentProcessDone, equipmentWords, isCookerLikeType } from "@/lib/cooker-equipment";

describe("cookers steam, boilers boil", () => {
  it("records a cooker run as steam and a boiler run as boiled", () => {
    expect(equipmentProcessDone("cooker")).toBe("steam");
    expect(equipmentProcessDone("boiler")).toBe("boiled");
  });

  it("treats boilers like cookers on shared screens", () => {
    expect(isCookerLikeType("boiler")).toBe(true);
    expect(isCookerLikeType("cooker")).toBe(true);
    expect(isCookerLikeType("dryer")).toBe(false);
  });

  it("words the boiler screens with Boiler instead of Cooker", () => {
    expect(equipmentWords("boiler", "Issue to Cooker")).toBe("Issue to Boiler");
    expect(equipmentWords("boiler", "START COOKER")).toBe("START BOILER");
    expect(equipmentWords("boiler", "Before Cooking")).toBe("Before Boiling");
    expect(equipmentWords("cooker", "Issue to Cooker")).toBe("Issue to Cooker");
  });
});
