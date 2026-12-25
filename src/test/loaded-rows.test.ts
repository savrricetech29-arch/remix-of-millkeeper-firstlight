import { beforeEach, describe, expect, it, vi } from "vitest";

const toastError = vi.hoisted(() => vi.fn());
vi.mock("sonner", () => ({ toast: { error: toastError } }));

import { failIfNotLoaded, loadedRecord, loadedRows } from "@/lib/loaded-rows";

describe("a failed read is not an empty list", () => {
  beforeEach(() => {
    toastError.mockClear();
    vi.spyOn(console, "error").mockImplementation(() => undefined);
  });

  it("returns the rows of a read that worked, and an empty list when there are none", () => {
    expect(loadedRows({ data: [{ id: 1 }], error: null }, "mill")).toEqual([{ id: 1 }]);
    expect(loadedRows({ data: null, error: null }, "mill")).toEqual([]);
    expect(toastError).not.toHaveBeenCalled();
  });

  it("throws and tells the user when a list could not be loaded", () => {
    const failure = new Error("network down");
    expect(() => loadedRows({ data: null, error: failure }, "sales")).toThrow(failure);
    expect(toastError).toHaveBeenCalledWith(
      "Some records could not be loaded. The lists shown may be incomplete.",
      { id: "sales-load-failed" },
    );
  });

  it("does the same for a single record and for a read that is not a list", () => {
    const failure = new Error("denied");
    expect(loadedRecord({ data: { id: 7 }, error: null }, "loans")).toEqual({ id: 7 });
    expect(loadedRecord({ data: null, error: null }, "loans")).toBeNull();
    expect(() => loadedRecord({ data: null, error: failure }, "loans")).toThrow(failure);
    expect(() => failIfNotLoaded(failure, "dashboard")).toThrow(failure);
    expect(() => failIfNotLoaded(null, "dashboard")).not.toThrow();
    expect(toastError).toHaveBeenCalledTimes(2);
  });
});
