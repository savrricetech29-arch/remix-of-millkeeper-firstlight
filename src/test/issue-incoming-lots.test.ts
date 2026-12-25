import { describe, expect, it } from "vitest";
import { issueIncomingLots } from "@/lib/issue-split";

describe("issueIncomingLots", () => {
  it("gives each paddy batch behind the issue its own lot with its batch id", () => {
    const lots = issueIncomingLots({
      variety: "RNR, BPT",
      process: "raw",
      items: [
        { batch_id: "a", paddy_batches: { variety: "RNR" } },
        { batch_id: "b", paddy_batches: { variety: "BPT" } },
        { batch_id: "a", paddy_batches: { variety: "RNR" } },
      ],
    });
    expect(lots).toEqual([
      { variety: "RNR", process: "raw", batchId: "a" },
      { variety: "BPT", process: "raw", batchId: "b" },
    ]);
  });

  it("still compares variety and process when no batch is known", () => {
    expect(issueIncomingLots({ variety: "RNR", process: "raw", items: [] })).toEqual([
      { variety: "RNR", process: "raw", batchId: null },
    ]);
    expect(issueIncomingLots(null)).toEqual([]);
  });
});
