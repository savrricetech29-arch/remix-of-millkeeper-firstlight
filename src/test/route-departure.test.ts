import { describe, expect, it } from "vitest";
import {
  ROUTE_ALERT_BODY_MAX,
  routeAlertBody,
  inputBatchIdOf,
  routeBatchIds,
  unloadRouteSources,
  withoutMuted,
} from "@/lib/route-departure";

const A = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";

describe("turning off route warnings for a batch", () => {
  it("leaves a batch out of the route check once its warnings were turned off", () => {
    const sources = [
      { batchId: A, process: "boiled" },
      { batchId: B, process: "boiled" },
    ];
    expect(withoutMuted(sources, [A])).toEqual([{ batchId: B, process: "boiled" }]);
    expect(withoutMuted(sources, [])).toEqual(sources);
  });

  it("remembers only real batch ids, each once", () => {
    expect(
      routeBatchIds([{ batchId: A }, { batchId: A }, { batchId: null }, { batchId: "silo-3" }]),
    ).toEqual([A]);
  });
});

describe("route warnings are turned off for one input batch, not the whole paddy lot", () => {
  const LOT = "33333333-3333-4333-8333-333333333333";
  const first = { batchId: LOT, inputBatchId: A, process: "raw rice" };
  const second = { batchId: LOT, inputBatchId: B, process: "raw rice" };

  it("remembers the input batch instead of the lot", () => {
    expect(routeBatchIds([first])).toEqual([A]);
  });

  it("still warns for another input batch from the same lot", () => {
    expect(withoutMuted([first, second], [A])).toEqual([second]);
  });

  it("does not silence an input batch because its lot was once turned off", () => {
    expect(withoutMuted([first, second], [LOT])).toEqual([first, second]);
  });

  it("reads the input batch from a silo entry of fresh paddy only", () => {
    expect(
      inputBatchIdOf({ sourceType: "paddy_batch", sourceItem: { id: A, batch_id: LOT } }),
    ).toBe(A);
    expect(inputBatchIdOf({ sourceItem: { id: "x", paddy_issued_for_production_id: B } })).toBe(B);
    expect(
      inputBatchIdOf({ sourceType: "dried_plant_batch", sourceItem: { id: A, batch_id: LOT } }),
    ).toBeNull();
    expect(inputBatchIdOf({ sourceType: "paddy_batch", sourceItem: null })).toBeNull();
  });
});

describe("the Owner's alert when route warnings are turned off", () => {
  const notice = "The planned route for Boiled goes to the Dryer next, not the Boiler.";

  it("names who did it, the machine and the warning", () => {
    const body = routeAlertBody({
      operator: "Ravi",
      next: "boil",
      notices: [notice],
      enabled: true,
    });
    expect(body).toContain("Ravi sent a batch to the Boiler off its planned route");
    expect(body).toContain("turned off further route warnings");
  });

  it("is not sent when the Owner switched the alert off", () => {
    expect(
      routeAlertBody({ operator: "Ravi", next: "boil", notices: [notice], enabled: false }),
    ).toBeNull();
  });

  it("stays short enough for a phone", () => {
    const body = routeAlertBody({
      operator: "Ravi",
      next: "dry",
      notices: [notice, notice + " x"],
      enabled: true,
    });
    expect((body ?? "").length).toBeLessThanOrEqual(ROUTE_ALERT_BODY_MAX);
  });
});

describe("an unload is checked against the planned route only where it enters a machine", () => {
  const moves = [
    { source: "raw rice batch", kinds: ["cooker", "paddy_silo"] },
    { source: "boiled batch", kinds: ["boiler"] },
    { source: "stored batch", kinds: ["paddy_silo", "godown", null] },
  ];

  it("checks a batch against the step of the machine it is unloaded into", () => {
    expect(unloadRouteSources(moves, "steam")).toEqual(["raw rice batch"]);
    expect(unloadRouteSources(moves, "boil")).toEqual(["boiled batch"]);
  });

  it("raises nothing for grain unloaded into a silo or godown", () => {
    expect(unloadRouteSources(moves, "dry")).toEqual([]);
  });
});
