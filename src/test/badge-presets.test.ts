import { describe, expect, it } from "vitest";
import { addBadge, cleanBadges, removeBadge, resolveBadgePresets } from "@/lib/badge-presets";
import { getDefaultTabsForRole, normalizeAllowedTabs } from "@/lib/tab-access";

describe("quick badges", () => {
  it("uses the agreed defaults until Settings changes them", () => {
    expect(resolveBadgePresets([])).toEqual({
      moisture_pct: [14, 15, 16, 17],
      deduction_pct: [0, 1, 2, 3],
      bag_size: ["40 kg", "50 kg", "75 kg"],
      quantity_step: [10, 50],
    });
  });

  it("allows a box to have no badges at all", () => {
    const presets = resolveBadgePresets([{ preset_key: "moisture_pct", items: [] }]);
    expect(presets.moisture_pct).toEqual([]);
    expect(presets.deduction_pct).toEqual([0, 1, 2, 3]);
  });

  it("never allows more than 4 badges", () => {
    expect(addBadge("moisture_pct", [14, 15, 16, 17], "18")).toEqual({
      ok: false,
      error: "Only 4 badges fit. Remove one to add another.",
    });
    expect(cleanBadges("quantity_step", [10, 25, 50, 75, 100])).toEqual([10, 25, 50, 75]);
  });

  it("adds a badge once one is removed, and refuses repeats and bad values", () => {
    const three = removeBadge([14, 15, 16, 17], 14);
    expect(addBadge("moisture_pct", three, "18")).toEqual({ ok: true, items: [15, 16, 17, 18] });
    expect(addBadge("bag_size", ["40 kg"], "40KG").ok).toBe(false);
    expect(addBadge("deduction_pct", [], "150").ok).toBe(false);
    expect(addBadge("quantity_step", [], "0").ok).toBe(false);
    expect(addBadge("bag_size", ["40 kg"], "70 kg")).toEqual({
      ok: true,
      items: ["40 kg", "70 kg"],
    });
  });
});

describe("Settings tab", () => {
  it("can be given to any user, not only Owners", () => {
    expect(normalizeAllowedTabs(["/plant", "/settings"], "production_operator")).toEqual([
      "/plant",
      "/settings",
    ]);
  });

  it("is ticked by default for Owners only", () => {
    expect(getDefaultTabsForRole("owner")).toContain("/settings");
    expect(getDefaultTabsForRole("production_operator")).not.toContain("/settings");
  });
});
