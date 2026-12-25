import { describe, expect, it } from "vitest";
import { destinationContents, loadAnalysisRecords } from "@/lib/cooker-analysis";

const PB = "d084cfbf";
const before = {
  id: "a",
  stage: "before",
  analysis_scope: "individual",
  created_at: "2026-12-24T09:24:06Z",
};
const during = {
  id: "b",
  stage: "during",
  analysis_scope: "individual",
  created_at: "2026-12-24T09:24:41Z",
};
const after = {
  id: "c",
  stage: "after",
  analysis_scope: "combined",
  created_at: "2026-12-24T09:24:51Z",
};
const operation = {
  id: "op2",
  plant_batch_id: PB,
  issued_at: "2026-12-24T09:24:26Z",
  cooker_operation_sources: [{ plant_batch_id: PB }],
  cooker_plant_batches: [{ id: "cpb", cooker_analysis_records: [during, after] }],
};

describe("analysis shown for a boiler or cooker load", () => {
  it("lists Before, During and After for a load analysed at every stage", () => {
    const records = loadAnalysisRecords({
      operation,
      pendingByPlantBatchId: new Map([[PB, [before]]]),
    });
    expect(records.map((record) => record["stage"])).toEqual(["before", "during", "after"]);
  });

  it("leaves out a Before taken for an earlier load of the same plant batch", () => {
    const old = { id: "z", stage: "before", created_at: "2026-12-24T08:00:00Z" };
    const records = loadAnalysisRecords({
      operation,
      pendingByPlantBatchId: new Map([[PB, [old, before]]]),
      operations: [{ id: "op1", plant_batch_id: PB, issued_at: "2026-12-24T08:30:00Z" }, operation],
    });
    expect(records.map((record) => record["id"])).toEqual(["a", "b", "c"]);
  });

  it("lists a record once when it is reachable through the load and the finished batch", () => {
    const records = loadAnalysisRecords({
      operation,
      finishedBatch: { cooker_analysis_records: [after] },
    });
    expect(records.map((record) => record["id"])).toEqual(["b", "c"]);
  });
});

describe("what a destination holds now", () => {
  it("is nothing for an empty place that still carries its last load's details", () => {
    expect(
      destinationContents(
        { quantity: 0, loading_process: "raw rice", loading_variety: "SKYDIVE-VAR-A" },
        { process: "raw rice", variety: "SKYDIVE-VAR-A" },
      ),
    ).toEqual({ process: "", variety: "" });
  });

  it("is the saved process and variety for a place holding grain", () => {
    expect(
      destinationContents({ quantity: 5, loading_process: "raw rice", loading_variety: "VAR-A" }),
    ).toEqual({ process: "raw rice", variety: "VAR-A" });
  });
});
