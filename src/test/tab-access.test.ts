import { describe, expect, it } from "vitest";
import { getRequiredTabsForRoute, normalizeAllowedTabs } from "@/lib/tab-access";

describe("page access", () => {
  it("never lets a non-Owner role hold an administration page", () => {
    expect(() => normalizeAllowedTabs(["/dashboard", "/users"], "accounts")).toThrow(
      "Only Owners can access administration tabs.",
    );
    expect(normalizeAllowedTabs(["/dashboard", "/users"], "owner")).toEqual([
      "/dashboard",
      "/users",
    ]);
  });

  it("requires at least one page and rejects unknown pages", () => {
    expect(() => normalizeAllowedTabs([], "accounts")).toThrow("Select at least one tab.");
    expect(() => normalizeAllowedTabs(["/nope"], "accounts")).toThrow(
      "One or more selected tabs are invalid.",
    );
  });

  it("maps detail pages to the page that grants access to them", () => {
    expect(getRequiredTabsForRoute("/batches/123")).toEqual(["/batches"]);
    expect(getRequiredTabsForRoute("/sale/9")).toEqual(["/sales"]);
    expect(getRequiredTabsForRoute("/unknown")).toEqual([]);
  });
});
