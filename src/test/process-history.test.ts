import { describe, expect, it } from "vitest";
import { currentLoadRuns } from "@/lib/process-history";

const run = (lineage: string, at: string) => ({ lineage_key: lineage, started_at: at });

describe("runs shown on a machine card", () => {
  const runs = [
    run("plant:old", "2026-12-24T02:49:19Z"),
    run("plant:now", "2026-12-24T03:12:11Z"),
    run("plant:now", "2026-12-24T03:14:00Z"),
  ];

  it("keeps only the runs of the batch that ran last", () => {
    expect(currentLoadRuns(runs, "2026-12-24T03:10:36Z")).toEqual(runs.slice(1));
    expect(currentLoadRuns(runs)).toEqual(runs.slice(1));
  });

  it("shows no runs for a load that arrived after the last run and has not been run yet", () => {
    expect(currentLoadRuns(runs, "2026-12-24T03:17:21Z")).toEqual([]);
  });

  it("shows nothing when the place has never run", () => {
    expect(currentLoadRuns([], "2026-12-24T03:17:21Z")).toEqual([]);
  });

  it("never adds an earlier batch's runs when runs carry no lineage", () => {
    const bare = [
      { started_at: "2026-12-24T11:45:11Z", plant_batch_id: "a" },
      { started_at: "2026-12-24T11:47:42Z", plant_batch_id: "b" },
    ];
    expect(currentLoadRuns(bare, "2026-12-24T11:47:34Z")).toEqual([bare[1]]);
    const unnamed = [
      { started_at: "2026-12-24T11:45:11Z" },
      { started_at: "2026-12-24T11:47:42Z" },
    ];
    expect(currentLoadRuns(unnamed, "2026-12-24T11:47:34Z")).toEqual([unnamed[1]]);
  });
});
