import { describe, expect, it } from "vitest";
import {
  ALERT_BODY_MAX,
  doneSequence,
  doneText,
  findMismatches,
  mismatchAlertBody,
  NO_TIME_RULES,
  timeGapNotes,
  timeRulesFromSettings,
  shortDuration,
  type GrainLot,
} from "@/lib/grain-mismatch";

const run = (step: string, seconds: number, at: string) => ({
  process_done: step,
  seconds,
  started_at: at,
});
const dried: GrainLot["done"] = [{ step: "dry", seconds: 3600 }];
const driedCookedDried: GrainLot["done"] = [
  { step: "dry", seconds: 3600 },
  { step: "steam", seconds: 7200 },
  { step: "dry", seconds: 3600 },
];

describe("process done wording", () => {
  it("lists the steps in the order they happened, with their time", () => {
    const stages = [
      {
        depth: 0,
        started_at: "2026-01-03T00:00:00Z",
        runs: [run("dry", 3600, "2026-01-03T00:00:00Z")],
      },
      {
        depth: 1,
        started_at: "2026-01-02T00:00:00Z",
        runs: [run("steam", 7200, "2026-01-02T00:00:00Z")],
      },
      {
        depth: 2,
        started_at: "2026-01-01T00:00:00Z",
        runs: [run("dry", 3600, "2026-01-01T00:00:00Z")],
      },
    ];
    expect(doneText(doneSequence(stages))).toBe("Dried (1h) → Cooked (2h) → Dried (1h)");
  });
  it("joins runs of the same kind that follow each other", () => {
    const stages = [
      {
        depth: 0,
        started_at: "2026-01-01T00:00:00Z",
        runs: [run("dry", 1800, "2026-01-01T00:00:00Z"), run("dry", 3600, "2026-01-01T02:00:00Z")],
      },
    ];
    expect(doneText(doneSequence(stages))).toBe("Dried (1h 30m)");
  });
  it("says Fresh when nothing has been done", () => {
    expect(doneText(doneSequence([]))).toBe("Fresh");
  });
  it("writes short times", () => {
    expect(shortDuration(45 * 60)).toBe("45m");
    expect(shortDuration(2 * 3600 + 600)).toBe("2h 10m");
  });
});

describe("findMismatches", () => {
  it("finds nothing when the container is empty", () => {
    expect(findMismatches([], [{ variety: "BPT 5204", process: "steam rice", done: [] }])).toEqual(
      [],
    );
  });
  it("finds nothing when variety, process and process done all match", () => {
    expect(
      findMismatches(
        [{ variety: "BPT 5204", process: "Steam Rice", done: dried }],
        [{ variety: " bpt 5204 ", process: "steam rice", done: [{ step: "dry", seconds: 60 }] }],
      ),
    ).toEqual([]);
  });
  it("flags a different variety", () => {
    expect(
      findMismatches(
        [{ variety: "BPT 5204", process: "steam rice", done: [] }],
        [{ variety: "Sona Masoori", process: "steam rice", done: [] }],
      ),
    ).toEqual(["variety"]);
  });
  it("flags a different process", () => {
    expect(
      findMismatches(
        [{ variety: "BPT 5204", process: "steam rice", done: [] }],
        [{ variety: "BPT 5204", process: "raw rice", done: [] }],
      ),
    ).toEqual(["process"]);
  });
  it("flags a batch dried, cooked and dried again going in with a batch only dried", () => {
    expect(
      findMismatches(
        [{ variety: "BPT 5204", process: "steam rice", done: dried }],
        [{ variety: "BPT 5204", process: "steam rice", done: driedCookedDried }],
      ),
    ).toEqual(["process_done"]);
  });
  it("does not count a value that is not recorded", () => {
    expect(
      findMismatches(
        [{ variety: "—", process: "", done: null }],
        [{ variety: "Sona Masoori", process: "raw rice", done: dried }],
      ),
    ).toEqual([]);
  });
});

describe("mismatchAlertBody", () => {
  const inside: GrainLot[] = [{ variety: "BPT 5204", process: "steam rice", done: dried }];
  const incoming: GrainLot[] = [
    { variety: "Sona Masoori", process: "steam rice", done: driedCookedDried },
  ];
  const all = { variety: true, process: true, process_done: true };

  it("sends only the kinds that are switched on", () => {
    const body = mismatchAlertBody({
      operator: "Jagan",
      destination: "Cooker 1",
      kinds: ["variety", "process_done"],
      enabled: { ...all, variety: false },
      inside,
      incoming,
    });
    expect(body).toBe(
      "Jagan moved grain into Cooker 1. Process done: [Dried (1h)] vs [Dried (1h) → Cooked (2h) → Dried (1h)]",
    );
  });
  it("sends every selected kind that happened", () => {
    const body = mismatchAlertBody({
      operator: "Jagan",
      destination: "Cooker 1",
      kinds: ["variety", "process_done"],
      enabled: all,
      inside,
      incoming,
    });
    expect(body).toContain("Variety: BPT 5204 vs Sona Masoori");
    expect(body).toContain("Process done:");
  });
  it("sends nothing when the kinds found are all switched off", () => {
    expect(
      mismatchAlertBody({
        operator: "Jagan",
        destination: "Cooker 1",
        kinds: ["variety"],
        enabled: { ...all, variety: false },
        inside,
        incoming,
      }),
    ).toBeNull();
  });
  it("never runs past the length a notification shows", () => {
    const long: GrainLot["done"] = Array.from({ length: 12 }, (_, index) => ({
      step: index % 2 === 0 ? ("dry" as const) : ("steam" as const),
      seconds: 5400,
    }));
    const body = mismatchAlertBody({
      operator: "Jagan",
      destination: "Cooker 1",
      kinds: ["process_done"],
      enabled: all,
      inside,
      incoming: [{ variety: "BPT 5204", process: "steam rice", done: long }],
    });
    expect(body).toContain("Dried 6x (9h)");
    expect((body ?? "").length).toBeLessThanOrEqual(ALERT_BODY_MAX);
  });
});

describe("time spent on a step", () => {
  const steps = (dry1: number, boil: number, dry2: number): GrainLot["done"] => [
    { step: "dry", seconds: dry1 * 60 },
    { step: "boil", seconds: boil * 60 },
    { step: "dry", seconds: dry2 * 60 },
  ];
  const incoming: GrainLot[] = [
    { variety: "BPT 5204", process: "boiled rice", done: steps(45, 60, 30) },
  ];
  const inside: GrainLot[] = [
    { variety: "BPT 5204", process: "boiled rice", done: steps(60, 90, 70) },
  ];
  const rules = (dry: boolean, boil: boolean, minutes: number) => ({
    ...NO_TIME_RULES,
    dry: { on: dry, minutes },
    boil: { on: boil, minutes },
  });

  it("does not matter until the mill switches it on", () => {
    expect(findMismatches(inside, incoming)).toEqual([]);
    expect(findMismatches(inside, incoming, NO_TIME_RULES)).toEqual([]);
  });
  it("flags a step whose time differs by more than the allowed minutes", () => {
    expect(findMismatches(inside, incoming, rules(false, true, 15))).toEqual(["process_done"]);
    expect(timeGapNotes(inside, incoming, rules(false, true, 15))).toEqual([
      "Boiling time differs by 30m (15m allowed)",
    ]);
  });
  it("shows seconds and says none allowed when the allowed difference is 0 minutes", () => {
    const boiled = (seconds: number): GrainLot[] => [
      { variety: "BPT 5204", process: "boiled rice", done: [{ step: "boil", seconds }] },
    ];
    expect(timeGapNotes(boiled(85), boiled(7), rules(false, true, 0))).toEqual([
      "Boiling time differs by 1m 18s (none allowed)",
    ]);
    expect(timeGapNotes(boiled(60), boiled(30), rules(false, true, 0))).toEqual([
      "Boiling time differs by 30s (none allowed)",
    ]);
  });
  it("warns about a difference of one second when no difference is allowed", () => {
    const cooked = (seconds: number): GrainLot[] => [
      { variety: "BPT 5204", process: "steam rice", done: [{ step: "steam", seconds }] },
    ];
    const none = { ...NO_TIME_RULES, steam: { on: true, minutes: 0 } };
    expect(findMismatches(cooked(12), cooked(11), none)).toEqual(["process_done"]);
    expect(timeGapNotes(cooked(12), cooked(11), none)).toEqual([
      "Cooking time differs by 1s (none allowed)",
    ]);
    expect(findMismatches(cooked(11), cooked(11), none)).toEqual([]);
  });
  it("stays quiet when the difference is within the allowed minutes", () => {
    expect(findMismatches(inside, incoming, rules(false, true, 30))).toEqual([]);
    expect(findMismatches(inside, incoming, rules(true, true, 40))).toEqual([]);
  });
  it("checks each step on its own switch and names the stage when a step repeats", () => {
    expect(findMismatches(inside, incoming, rules(true, false, 20))).toEqual(["process_done"]);
    expect(timeGapNotes(inside, incoming, rules(true, false, 20))).toEqual([
      "Drying (stage 2) time differs by 40m (20m allowed)",
    ]);
  });
  it("reads the rules from the mill's settings, off and 15 minutes when nothing is saved", () => {
    expect(timeRulesFromSettings(null)).toEqual(NO_TIME_RULES);
    expect(
      timeRulesFromSettings({ time_check_boil: true, time_tolerance_boil_min: 25 }).boil,
    ).toEqual({
      on: true,
      minutes: 25,
    });
  });
});

describe("a first drying done by only one batch", () => {
  const done = (...steps: Array<"dry" | "boil" | "steam">): GrainLot["done"] =>
    steps.map((step) => ({ step, seconds: 3600 }));
  const lot = (...steps: Array<"dry" | "boil" | "steam">): GrainLot[] => [
    { variety: "BPT 5204", process: "boiled rice", done: done(...steps) },
  ];
  const off = { ...NO_TIME_RULES, firstDryMatters: false };

  it("warns while the first drying matters, which is how the mill starts", () => {
    expect(timeRulesFromSettings(null).firstDryMatters).toBe(true);
    expect(findMismatches(lot("steam", "dry", "boil"), lot("dry", "steam", "dry", "boil"))).toEqual(
      ["process_done"],
    );
  });
  it("stays quiet once the mill switches it off", () => {
    expect(timeRulesFromSettings({ first_dry_matters: false }).firstDryMatters).toBe(false);
    expect(
      findMismatches(lot("steam", "dry", "boil"), lot("dry", "steam", "dry", "boil"), off),
    ).toEqual([]);
    expect(
      findMismatches(lot("dry", "steam", "dry", "boil"), lot("steam", "dry", "boil"), off),
    ).toEqual([]);
  });
  it("still warns about a different step after the start", () => {
    expect(findMismatches(lot("steam", "boil"), lot("dry", "steam", "dry"), off)).toEqual([
      "process_done",
    ]);
  });
  it("still warns when fresh grain meets dried grain", () => {
    expect(findMismatches(lot(), lot("dry"), off)).toEqual(["process_done"]);
  });
  it("still compares the time of the steps that remain", () => {
    const inside: GrainLot[] = [{ done: [{ step: "boil", seconds: 90 * 60 }] }];
    const incoming: GrainLot[] = [
      {
        done: [
          { step: "dry", seconds: 3600 },
          { step: "boil", seconds: 60 * 60 },
        ],
      },
    ];
    const timed = { ...off, boil: { on: true, minutes: 15 } };
    expect(findMismatches(inside, incoming, off)).toEqual([]);
    expect(findMismatches(inside, incoming, timed)).toEqual(["process_done"]);
    expect(timeGapNotes(inside, incoming, timed)).toEqual([
      "Boiling time differs by 30m (15m allowed)",
    ]);
  });
});
