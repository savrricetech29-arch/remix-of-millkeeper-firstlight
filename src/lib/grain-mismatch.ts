// Grain mismatch check: what is compared when grain moves from one container into
// another, and how a batch's "process done" is worded. A mismatch is a warning the
// operator may go past; it never stops a movement.
import { PROCESS_STEPS, processKey, processLabel, type ProcessStep } from "./processes";

export type MismatchKind = "variety" | "process" | "process_done";
export const MISMATCH_KINDS: MismatchKind[] = ["variety", "process", "process_done"];
export const MISMATCH_LABELS: Record<MismatchKind, string> = {
  variety: "Variety",
  process: "Process",
  process_done: "Process done",
};

/** One run of drying, boiling or steaming, or several in a row of the same kind. */
export type DoneRun = { step: ProcessStep; seconds: number };

const STEP_DONE: Record<ProcessStep, string> = { dry: "Dried", boil: "Boiled", steam: "Cooked" };

type HistoryStage = {
  depth: number;
  started_at: string | null;
  runs: Array<{
    process_done: string;
    started_at?: string | null;
    seconds?: number | string | null;
  }>;
};

/**
 * What a batch has been through, oldest first, from its `batch_history` stages.
 * Runs of the same kind that follow each other are joined and their time added up.
 */
export function doneSequence(stages: HistoryStage[]): DoneRun[] {
  const time = (value: string | null | undefined) => (value ? new Date(value).getTime() : 0);
  const sequence: DoneRun[] = [];
  [...stages]
    .sort((a, b) => time(a.started_at) - time(b.started_at) || b.depth - a.depth)
    .forEach((stage) => {
      [...stage.runs]
        .sort((a, b) => time(a.started_at) - time(b.started_at))
        .forEach((run) => {
          if (!PROCESS_STEPS.includes(run.process_done as ProcessStep)) return;
          const step = run.process_done as ProcessStep;
          const seconds = Math.max(0, Number(run.seconds) || 0);
          const last = sequence[sequence.length - 1];
          if (last && last.step === step) last.seconds += seconds;
          else sequence.push({ step, seconds });
        });
    });
  return sequence;
}

/** "1h 30m", "45m", "2h"; under a minute reads "under 1m". */
export function shortDuration(seconds: number): string {
  const minutes = Math.floor(Math.max(0, seconds) / 60);
  if (minutes < 1) return "under 1m";
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  if (hours === 0) return `${rest}m`;
  return rest === 0 ? `${hours}h` : `${hours}h ${rest}m`;
}

/** "Dried (1h 30m) → Cooked (45m)"; "Fresh" when nothing has been done yet. */
export function doneText(sequence: DoneRun[]): string {
  if (sequence.length === 0) return "Fresh";
  return sequence
    .map((run) => `${STEP_DONE[run.step]} (${shortDuration(run.seconds)})`)
    .join(" → ");
}

/** The short form for a long history: "Dried 2x (3h), Cooked 1x (45m)". */
export function doneTotalsText(sequence: DoneRun[]): string {
  if (sequence.length === 0) return "Fresh";
  return PROCESS_STEPS.filter((step) => sequence.some((run) => run.step === step))
    .map((step) => {
      const runs = sequence.filter((run) => run.step === step);
      const seconds = runs.reduce((sum, run) => sum + run.seconds, 0);
      return `${STEP_DONE[step]} ${runs.length}x (${shortDuration(seconds)})`;
    })
    .join(", ");
}

/** Two batches have the same process done when they went through the same steps in the same order. */
export function doneSignature(sequence: DoneRun[]): string {
  return sequence.map((run) => run.step).join(">");
}

/** Whether the time spent on a step matters, and how many minutes of difference are allowed. */
export type TimeRule = { on: boolean; minutes: number };
/**
 * The mill's rules for comparing process done. `firstDryMatters` off means a drying
 * done at the very start by only one of two batches is left out of the comparison.
 */
export type TimeRules = Record<ProcessStep, TimeRule> & { firstDryMatters: boolean };

export const DEFAULT_TIME_TOLERANCE = 15;
export const MAX_TIME_TOLERANCE = 1440;
/** Time does not matter for any step: only the steps and their order are compared. */
export const NO_TIME_RULES: TimeRules = {
  dry: { on: false, minutes: DEFAULT_TIME_TOLERANCE },
  boil: { on: false, minutes: DEFAULT_TIME_TOLERANCE },
  steam: { on: false, minutes: DEFAULT_TIME_TOLERANCE },
  firstDryMatters: true,
};

export const STEP_TIME_LABELS: Record<ProcessStep, string> = {
  dry: "Drying",
  boil: "Boiling",
  steam: "Cooking",
};

/** A whole number of minutes from 0 to a day; anything else falls back to the default. */
export function toleranceMinutes(value: unknown): number {
  const minutes = Math.round(Number(value));
  if (value === null || value === undefined || value === "" || !Number.isFinite(minutes))
    return DEFAULT_TIME_TOLERANCE;
  return Math.min(MAX_TIME_TOLERANCE, Math.max(0, minutes));
}

/** The time rules from the mill's settings row; a missing row means time does not matter. */
export function timeRulesFromSettings(row: Record<string, unknown> | null | undefined): TimeRules {
  const rule = (step: ProcessStep): TimeRule => ({
    on: row?.[`time_check_${step}`] === true,
    minutes: toleranceMinutes(row?.[`time_tolerance_${step}_min`]),
  });
  return {
    dry: rule("dry"),
    boil: rule("boil"),
    steam: rule("steam"),
    firstDryMatters: row?.["first_dry_matters"] !== false,
  };
}

/**
 * The two histories as they are compared. When the first drying does not matter and
 * only one batch starts with a drying, that drying is left out, unless the other
 * batch has had nothing done to it: fresh grain and dried grain stay different.
 */
export function comparableDone(
  a: DoneRun[],
  b: DoneRun[],
  rules: TimeRules,
): [DoneRun[], DoneRun[]] {
  if (rules.firstDryMatters) return [a, b];
  const startsDry = (sequence: DoneRun[]) => sequence[0]?.step === "dry";
  if (startsDry(a) && !startsDry(b) && b.length > 0) return [a.slice(1), b];
  if (startsDry(b) && !startsDry(a) && a.length > 0) return [a, b.slice(1)];
  return [a, b];
}

export type TimeGap = {
  step: ProcessStep;
  stage: number;
  stages: number;
  seconds: number;
  allowed: number;
};

/**
 * For two batches that went through the same steps in the same order: the steps whose
 * time differs by more than the mill allows. Steps whose time does not matter are skipped.
 */
export function timeGaps(first: DoneRun[], second: DoneRun[], rules: TimeRules): TimeGap[] {
  const [a, b] = comparableDone(first, second, rules);
  if (doneSignature(a) !== doneSignature(b)) return [];
  const gaps: TimeGap[] = [];
  const seen: Record<ProcessStep, number> = { dry: 0, boil: 0, steam: 0 };
  a.forEach((run, index) => {
    seen[run.step] += 1;
    const rule = rules[run.step];
    if (!rule.on) return;
    const seconds = Math.abs(run.seconds - (b[index]?.seconds ?? 0));
    if (seconds > rule.minutes * 60)
      gaps.push({
        step: run.step,
        stage: seen[run.step],
        stages: a.filter((other) => other.step === run.step).length,
        seconds,
        allowed: rule.minutes * 60,
      });
  });
  return gaps;
}

function doneDiffers(first: DoneRun[], second: DoneRun[], rules: TimeRules): boolean {
  const [a, b] = comparableDone(first, second, rules);
  return doneSignature(a) !== doneSignature(b) || timeGaps(first, second, rules).length > 0;
}

/** A batch of grain as the check sees it. `done` is null when its history is not known. */
export type GrainLot = {
  variety?: unknown;
  process?: unknown;
  done: DoneRun[] | null;
};

function varietyToken(value: unknown): string {
  const text = String(value ?? "")
    .trim()
    .toLowerCase()
    .replace(/\s+/g, " ");
  return text === "—" || text === "-" ? "" : text;
}

function processValue(value: unknown): string {
  const text = String(value ?? "").trim();
  return text === "—" || text === "-" ? "" : text;
}

function distinct(values: string[]): string[] {
  return Array.from(new Set(values));
}

function differs(inside: string[], incoming: string[]): boolean {
  return inside.some((value) => incoming.some((other) => other !== value));
}

/**
 * The ways the grain coming in differs from the grain already inside. Empty when the
 * container is empty or everything matches. A value that is not recorded on one side
 * is never counted as a mismatch. Process done differs when the steps or their order
 * differ, or when a step whose time matters differs by more than the allowed minutes.
 */
export function findMismatches(
  inside: GrainLot[],
  incoming: GrainLot[],
  rules: TimeRules = NO_TIME_RULES,
): MismatchKind[] {
  if (inside.length === 0 || incoming.length === 0) return [];
  const kinds: MismatchKind[] = [];
  const varieties = (lots: GrainLot[]) =>
    distinct(lots.map((lot) => varietyToken(lot.variety)).filter(Boolean));
  const processes = (lots: GrainLot[]) =>
    distinct(
      lots
        .map((lot) => processValue(lot.process))
        .filter(Boolean)
        .map((value) => processKey(value)),
    );
  const done = (lots: GrainLot[]) => lots.flatMap((lot) => (lot.done === null ? [] : [lot.done]));
  if (differs(varieties(inside), varieties(incoming))) kinds.push("variety");
  if (differs(processes(inside), processes(incoming))) kinds.push("process");
  if (done(inside).some((a) => done(incoming).some((b) => doneDiffers(a, b, rules))))
    kinds.push("process_done");
  return kinds;
}

/** "1h 30m", "45m", "2m 5s", "30s": a time difference, with the seconds kept under an hour. */
export function exactDuration(seconds: number): string {
  const total = Math.round(Math.max(0, seconds));
  if (total >= 3600) return shortDuration(total);
  const minutes = Math.floor(total / 60);
  const rest = total % 60;
  if (minutes === 0) return `${rest}s`;
  return rest === 0 ? `${minutes}m` : `${minutes}m ${rest}s`;
}

/**
 * "Drying time differs by 40m (15m allowed)" for each step that is over the allowed
 * difference; "(none allowed)" when no difference is allowed.
 */
export function timeGapNotes(inside: GrainLot[], incoming: GrainLot[], rules: TimeRules): string[] {
  const notes: string[] = [];
  inside.forEach((a) =>
    incoming.forEach((b) => {
      if (a.done === null || b.done === null) return;
      timeGaps(a.done, b.done, rules).forEach((gap) => {
        const stage = gap.stages > 1 ? ` (stage ${gap.stage})` : "";
        notes.push(
          `${STEP_TIME_LABELS[gap.step]}${stage} time differs by ${exactDuration(gap.seconds)} (${gap.allowed > 0 ? exactDuration(gap.allowed) : "none"} allowed)`,
        );
      });
    }),
  );
  return distinct(notes);
}

/** "BPT 5204 · Steam rice · Dried (1h) → Cooked (2h)" for each different lot, without repeats. */
export function describeLots(lots: GrainLot[]): string[] {
  return distinct(
    lots.map((lot) =>
      [
        varietyToken(lot.variety) ? String(lot.variety).trim() : "Variety not recorded",
        processValue(lot.process) ? processLabel(lot.process) : "Process not recorded",
        lot.done === null ? "Process done not known" : doneText(lot.done),
      ].join(" · "),
    ),
  );
}

function sideValues(lots: GrainLot[], kind: MismatchKind, short: boolean): string {
  const values =
    kind === "variety"
      ? distinct(
          lots.filter((lot) => varietyToken(lot.variety)).map((lot) => String(lot.variety).trim()),
        )
      : kind === "process"
        ? distinct(
            lots.filter((lot) => processValue(lot.process)).map((lot) => processLabel(lot.process)),
          )
        : distinct(
            lots
              .filter((lot) => lot.done !== null)
              .map((lot) => (short ? doneTotalsText(lot.done ?? []) : doneText(lot.done ?? []))),
          );
  return values.join(" + ") || "—";
}

/** "Variety: BPT 5204 vs Sona Masoori | Process done: [Dried (1h) → Cooked (2h)] vs [Fresh]". */
export function mismatchSummary(
  kinds: MismatchKind[],
  inside: GrainLot[],
  incoming: GrainLot[],
  short = false,
): string {
  return kinds
    .map((kind) => {
      const wrap = (text: string) => (kind === "process_done" ? `[${text}]` : text);
      return `${MISMATCH_LABELS[kind]}: ${wrap(sideValues(inside, kind, short))} vs ${wrap(sideValues(incoming, kind, short))}`;
    })
    .join(" | ");
}

export const ALERT_BODY_MAX = 180;

/**
 * The alert sent to the owner for the kinds that are switched on. Null when none of
 * the kinds found is switched on. A long history is shortened to totals so the
 * message is never cut off.
 */
export function mismatchAlertBody(input: {
  operator: string;
  destination: string;
  kinds: MismatchKind[];
  enabled: Record<MismatchKind, boolean>;
  inside: GrainLot[];
  incoming: GrainLot[];
}): string | null {
  const kinds = input.kinds.filter((kind) => input.enabled[kind]);
  if (kinds.length === 0) return null;
  const head = `${input.operator || "Someone"} moved grain into ${input.destination}. `;
  const full = head + mismatchSummary(kinds, input.inside, input.incoming);
  if (full.length <= ALERT_BODY_MAX) return full;
  const short = head + mismatchSummary(kinds, input.inside, input.incoming, true);
  return short.length <= ALERT_BODY_MAX ? short : `${short.slice(0, ALERT_BODY_MAX - 1)}…`;
}
