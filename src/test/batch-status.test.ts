import { describe, expect, it } from "vitest";
import { getBatchStatusMeta } from "@/lib/batch-status";

const done = {
  unload_started_at: "2026-12-19T16:15:20Z",
  unload_completed_at: "2026-12-19T16:17:27Z",
};

describe("paddy batch status", () => {
  it("does not say Unloading once the unload is finished, even when partly issued to production", () => {
    const meta = getBatchStatusMeta({
      status: "in_production",
      storage_choice: "stored",
      remaining_qtl: 500,
      net_quantity_qtl: 1000,
      paddy_intakes: [done],
    });
    expect(meta.label).toBe("Partly Issued");
  });

  it("says Unloading only while a truck is being unloaded", () => {
    expect(
      getBatchStatusMeta({
        status: "available",
        remaining_qtl: 1000,
        net_quantity_qtl: 1000,
        paddy_intakes: [{ unload_started_at: "2026-12-19T16:15:20Z", unload_completed_at: null }],
      }).label,
    ).toBe("Unloading");
  });

  it("says Unloading Pending before the unload starts", () => {
    expect(
      getBatchStatusMeta({
        status: "available",
        remaining_qtl: 1000,
        net_quantity_qtl: 1000,
        paddy_intakes: [{ unload_started_at: null, unload_completed_at: null }],
      }).label,
    ).toBe("Unloading Pending");
  });

  it("says Unloading Completed for an unloaded batch that has not been issued", () => {
    expect(
      getBatchStatusMeta({
        status: "available",
        remaining_qtl: 1000,
        net_quantity_qtl: 1000,
        paddy_intakes: [done],
      }).label,
    ).toBe("Unloading Completed");
  });

  it("says Completed once the whole batch is issued", () => {
    expect(
      getBatchStatusMeta({
        status: "in_production",
        remaining_qtl: 0,
        net_quantity_qtl: 1000,
        paddy_intakes: [done],
      }).label,
    ).toBe("Completed");
  });

  it("shows Cancelled when the batch's only truck was cancelled, started or not", () => {
    expect(
      getBatchStatusMeta({
        status: "available",
        paddy_intakes: [
          {
            unload_started_at: null,
            unload_completed_at: null,
            cancelled_at: "2026-12-23T12:00:00Z",
          },
        ],
      }).label,
    ).toBe("Cancelled");
    expect(
      getBatchStatusMeta({
        status: "drying",
        storage_choice: "drying",
        paddy_intakes: [
          {
            unload_started_at: "2026-12-23T11:00:00Z",
            unload_completed_at: null,
            cancelled_at: "2026-12-23T12:00:00Z",
          },
        ],
      }).label,
    ).toBe("Cancelled");
  });

  it("does not call a Direct to Plant truck Drying: it follows the unload, then says Sent to Plant", () => {
    const direct = { status: "drying", storage_choice: "drying" };
    expect(
      getBatchStatusMeta({
        ...direct,
        paddy_intakes: [{ unload_started_at: null, unload_completed_at: null }],
      }).label,
    ).toBe("Unloading Pending");
    expect(
      getBatchStatusMeta({
        ...direct,
        paddy_intakes: [{ unload_started_at: "2026-12-25T08:00:00Z", unload_completed_at: null }],
      }).label,
    ).toBe("Unloading");
    expect(
      getBatchStatusMeta({
        status: "in_production",
        storage_choice: "drying",
        remaining_qtl: 0,
        net_quantity_qtl: 1000,
        paddy_intakes: [done],
      }).label,
    ).toBe("Sent to Plant");
  });
});
