import { describe, expect, it } from "vitest";
import {
  ALL_OWNER_ALERTS,
  lotDiffersNote,
  mismatchAlertsOwner,
  mismatchNote,
  ownerAlertsFromSettings,
  routeMuteNote,
} from "@/lib/owner-alerts";

describe("warnings say whether the Owner is alerted, as switched in Settings", () => {
  const varietyOff = ownerAlertsFromSettings({ alert_variety_mismatch: false });
  const routeOff = ownerAlertsFromSettings({ alert_route_departure: false });

  it("treats every alert as on until Settings says otherwise", () => {
    expect(ownerAlertsFromSettings(null)).toEqual(ALL_OWNER_ALERTS);
  });

  it("alerts the Owner when any kind of the mismatch has its alert on", () => {
    expect(mismatchAlertsOwner(["variety"], varietyOff)).toBe(false);
    expect(mismatchAlertsOwner(["variety", "process"], varietyOff)).toBe(true);
  });

  it("does not claim an alert that is switched off", () => {
    expect(mismatchNote(["variety"], ALL_OWNER_ALERTS)).toContain("owner is alerted");
    expect(mismatchNote(["variety"], varietyOff)).toContain("switched off in Settings");
    expect(lotDiffersNote(varietyOff)).toContain("switched off in Settings");
    expect(routeMuteNote(ALL_OWNER_ALERTS)).toContain("alerts the Owner");
    expect(routeMuteNote(routeOff)).toContain("switched off in Settings");
  });
});
