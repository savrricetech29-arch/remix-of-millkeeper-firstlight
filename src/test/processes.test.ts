import { afterEach, describe, expect, it } from "vitest";
import {
  addProcess,
  canSwitchOff,
  deleteProcess,
  defaultProcessKey,
  processKey,
  processLabel,
  routeNotice,
  routeProgress,
  routeReview,
  routeTimeNotes,
  routeTimesFromJson,
  stepTime,
  planText,
  type RoutePlan,
  processOptions,
  renameProcess,
  setProcesses,
} from "@/lib/processes";
import { sentenceCaseProcess } from "@/lib/format";
import { STARTING_PROCESSES as DEFAULT_PROCESSES } from "./starting-processes";

afterEach(() => setProcesses(DEFAULT_PROCESSES));

describe("no saved processes", () => {
  it("names no process of its own when the mill has none", () => {
    setProcesses([]);
    expect(defaultProcessKey()).toBe("");
    expect(processKey("")).toBe("");
    expect(processOptions()).toEqual([]);
    expect(processLabel("")).toBe("—");
  });
});

describe("mill processes", () => {
  it("keeps existing records working with the starting list", () => {
    expect(processKey("Steam-Rice")).toBe("steam rice");
    expect(processKey("halfboiled")).toBe("half boiled");
    expect(processKey("")).toBe("raw rice");
    expect(sentenceCaseProcess("raw")).toBe("Raw rice");
    expect(processLabel("")).toBe("—");
  });

  it("shows a custom name everywhere while old records keep their saved value", () => {
    const renamed = renameProcess(DEFAULT_PROCESSES, "steam rice", "Sella");
    if (!renamed.ok) throw new Error(renamed.error);
    setProcesses(DEFAULT_PROCESSES.map((p) => (p.key === "steam rice" ? renamed.process : p)));
    expect(sentenceCaseProcess("steam rice")).toBe("Sella");
    expect(processKey("Sella")).toBe("steam rice");
    expect(processKey("Steam rice")).toBe("steam rice");
    expect(processOptions().find((o) => o.value === "steam rice")?.label).toBe("Sella");
  });

  it("adds a custom process with no planned route", () => {
    const added = addProcess(DEFAULT_PROCESSES, "  Usna  ");
    if (!added.ok) throw new Error(added.error);
    expect(added.process.key).toBe("usna");
    setProcesses([...DEFAULT_PROCESSES, added.process]);
    expect(added.process.route).toEqual([]);
    expect(processOptions().at(-1)).toEqual({ value: "usna", label: "Usna" });
  });

  it("refuses a name that is empty or already used", () => {
    expect(addProcess(DEFAULT_PROCESSES, " ").ok).toBe(false);
    expect(addProcess(DEFAULT_PROCESSES, "raw-rice").ok).toBe(false);
    expect(renameProcess(DEFAULT_PROCESSES, "boiled", "Raw rice").ok).toBe(false);
  });

  it("hides a switched-off process from pickers but still names old records", () => {
    setProcesses(
      DEFAULT_PROCESSES.map((p) => (p.key === "raw rice" ? { ...p, active: false } : p)),
    );
    expect(processOptions().some((o) => o.value === "raw rice")).toBe(false);
    expect(defaultProcessKey()).toBe("steam rice");
    expect(processLabel("raw rice")).toBe("Raw rice");
  });

  it("fixes the name of a process once a record carries it, and frees it when none does", () => {
    expect(renameProcess(DEFAULT_PROCESSES, "boiled", "Usna", 1).ok).toBe(false);
    expect(renameProcess(DEFAULT_PROCESSES, "boiled", "Usna", 0).ok).toBe(true);
  });

  it("deletes a process only when nothing is recorded against it", () => {
    expect(deleteProcess(DEFAULT_PROCESSES, "boiled", 3).ok).toBe(false);
    expect(deleteProcess(DEFAULT_PROCESSES, "boiled", 0).ok).toBe(true);
    expect(deleteProcess(DEFAULT_PROCESSES.slice(0, 1), "raw rice", 0).ok).toBe(false);
  });

  it("always keeps one process in use", () => {
    const one = DEFAULT_PROCESSES.map((p) => ({ ...p, active: p.key === "boiled" }));
    expect(canSwitchOff(one, "boiled")).toBe(false);
    expect(canSwitchOff(DEFAULT_PROCESSES, "boiled")).toBe(true);
  });

  it("never raises a notice when a process has no planned route", () => {
    expect(routeNotice([], ["steam", "steam"], "steam")).toBeNull();
  });

  it("raises a notice, not a block, when a batch goes to the cooker again", () => {
    const route = ["dry", "boil", "steam", "dry"] as const;
    expect(routeNotice([...route], ["dry", "boil"], "steam")).toBeNull();
    expect(routeNotice([...route], ["dry", "boil", "steam"], "steam")).toEqual({
      kind: "extra",
      done: 1,
      planned: 1,
    });
    expect(routeNotice([...route], ["dry"], "steam")).toEqual({
      kind: "out-of-order",
      expected: "boil",
    });
  });

  it("marks only the steps outside the plan when comparing planned with done", () => {
    expect(
      routeProgress(["dry", "boil", "steam", "dry"], ["dry", "boil", "steam", "steam", "dry"]),
    ).toEqual([
      { step: "dry", extra: false },
      { step: "boil", extra: false },
      { step: "steam", extra: false },
      { step: "steam", extra: true },
      { step: "dry", extra: false },
    ]);
  });

  it("lets a drying before the route go by when the process says the first drying is optional", () => {
    const route = ["steam", "dry"] as const;
    // Without the switch, drying first is out of order and uses up the planned drying.
    expect(routeNotice([...route], [], "dry")).toEqual({ kind: "out-of-order", expected: "steam" });
    expect(routeNotice([...route], ["dry", "steam"], "dry")).toEqual({
      kind: "extra",
      done: 1,
      planned: 1,
    });
    // With it, the first drying raises nothing and the route still runs in full.
    expect(routeNotice([...route], [], "dry", true)).toBeNull();
    expect(routeNotice([...route], ["dry"], "dry", true)).toBeNull();
    expect(routeNotice([...route], ["dry"], "steam", true)).toBeNull();
    expect(routeNotice([...route], ["dry", "steam"], "dry", true)).toBeNull();
    expect(routeNotice([...route], ["dry", "steam", "dry"], "dry", true)).toEqual({
      kind: "extra",
      done: 1,
      planned: 1,
    });
  });

  it("still raises a notice for other steps out of turn when the first drying is optional", () => {
    expect(routeNotice(["boil", "steam", "dry"], ["dry"], "steam", true)).toEqual({
      kind: "out-of-order",
      expected: "boil",
    });
    // A route that itself starts with the dryer is not changed by the switch.
    expect(routeNotice(["dry", "steam"], ["dry"], "dry", true)).toEqual({
      kind: "extra",
      done: 1,
      planned: 1,
    });
  });

  it("keeps a planned time only when minutes are given", () => {
    expect(stepTime("45", "15")).toEqual({ minutes: 45, tolerance: 15 });
    expect(stepTime("45", "")).toEqual({ minutes: 45, tolerance: 0 });
    expect(stepTime("", "15")).toBeNull();
    expect(stepTime("0", "15")).toBeNull();
    expect(routeTimesFromJson([{ minutes: 45, tolerance: 15 }, "x"], 3)).toEqual([
      { minutes: 45, tolerance: 15 },
      null,
      null,
    ]);
  });

  const timed: RoutePlan = {
    route: ["steam", "dry"],
    times: [{ minutes: 45, tolerance: 15 }, null],
    firstDryOptional: true,
  };

  it("shows the planned times with the route", () => {
    expect(planText(timed)).toBe("Cooker (45m ± 15m) → Dryer");
  });

  it("raises a time notice only past the allowed difference, and never for a step with no time", () => {
    const run = (step: "dry" | "steam", minutes: number, finished = true) => ({
      step,
      seconds: minutes * 60,
      finished,
    });
    expect(routeTimeNotes("Steam rice", timed, [run("steam", 60), run("dry", 500)])).toEqual([]);
    expect(routeTimeNotes("Steam rice", timed, [run("steam", 30)])).toEqual([]);
    expect(routeTimeNotes("Steam rice", timed, [run("steam", 20)])).toEqual([
      "Steam rice was in the Cooker for 20m. The plan is 45m ± 15m.",
    ]);
    expect(routeTimeNotes("Steam rice", timed, [run("steam", 61)])).toHaveLength(1);
    // Still running: nothing to compare yet.
    expect(routeTimeNotes("Steam rice", timed, [run("steam", 5, false)])).toEqual([]);
    // No times set: the route alone decides.
    expect(
      routeTimeNotes("Steam rice", { ...timed, times: [null, null] }, [run("steam", 5)]),
    ).toEqual([]);
  });

  it("does not time the optional first drying against the route's own drying", () => {
    const plan: RoutePlan = {
      route: ["steam", "dry"],
      times: [null, { minutes: 120, tolerance: 30 }],
      firstDryOptional: true,
    };
    const review = routeReview(plan, [
      { step: "dry", seconds: 600, finished: true },
      { step: "steam", seconds: 2700, finished: true },
      { step: "dry", seconds: 7200, finished: true },
    ]);
    expect(review.map((item) => [item.firstDry, item.extra, item.offTime])).toEqual([
      [true, false, false],
      [false, false, false],
      [false, false, false],
    ]);
  });
});
