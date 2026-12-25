// The mill's paddy processes (raw rice, steam rice, ...). The list is edited in
// Settings and saved in `mill_processes`; every screen reads names, order and
// the optional planned route from here instead of hard-coding them.
//
// A process has a `key` (the text saved on records, never changed) and a `name`
// (what staff see, free to rename). Earlier names are kept as aliases so old
// records still find their process.

export type MillProcess = {
  key: string;
  name: string;
  sortOrder: number;
  active: boolean;
  aliases: string[];
  /**
   * The steps the mill plans for this process, in order. Optional: empty means no
   * plan. It only raises a notice when a batch is sent somewhere else; it never
   * stops the batch from going there.
   */
  route: ProcessStep[];
  /**
   * The planned time for each step of `route`, in the same order; null where the
   * mill set none. Optional, and like the route it only ever raises a notice.
   */
  routeTimes: Array<StepTime | null>;
  /**
   * A drying done before the route starts is fine: it raises no notice and does not
   * count as one of the route's own steps. Only means something when the route does
   * not itself start with the dryer.
   */
  firstDryOptional: boolean;
};

/** How long a step is planned to take and how far off it may be, in minutes. */
export type StepTime = { minutes: number; tolerance: number };
export const STEP_TIME_MAX = 1440;

/** What the mill planned for a process: the steps, their times and the optional first drying. */
export type RoutePlan = {
  route: ProcessStep[];
  times: Array<StepTime | null>;
  firstDryOptional: boolean;
};
export const NO_PLAN: RoutePlan = { route: [], times: [], firstDryOptional: false };

/** One pass through a piece of equipment: the dryer, the boiler or the cooker. */
export type ProcessStep = "dry" | "boil" | "steam";
export const PROCESS_STEPS: ProcessStep[] = ["dry", "boil", "steam"];
export const ROUTE_LIMIT = 8;
export const STEP_EQUIPMENT: Record<ProcessStep, string> = {
  dry: "Dryer",
  boil: "Boiler",
  steam: "Cooker",
};

export const PROCESS_LIMIT = 12;
export const PROCESS_NAME_MAX = 30;

export const DEFAULT_PROCESSES: MillProcess[] = [
  {
    key: "raw rice",
    name: "Raw rice",
    sortOrder: 1,
    active: true,
    aliases: ["raw"],
    route: [],
    routeTimes: [],
    firstDryOptional: false,
  },
  {
    key: "steam rice",
    name: "Steam rice",
    sortOrder: 2,
    active: true,
    aliases: ["steam"],
    route: [],
    routeTimes: [],
    firstDryOptional: false,
  },
  {
    key: "boiled",
    name: "Boiled",
    sortOrder: 3,
    active: true,
    aliases: ["full boiled"],
    route: [],
    routeTimes: [],
    firstDryOptional: false,
  },
  {
    key: "half boiled",
    name: "Half boiled",
    sortOrder: 4,
    active: true,
    aliases: [],
    route: [],
    routeTimes: [],
    firstDryOptional: false,
  },
  {
    key: "double boiled",
    name: "Double boiled",
    sortOrder: 5,
    active: true,
    aliases: [],
    route: [],
    routeTimes: [],
    firstDryOptional: false,
  },
];

/** "Half-Boiled", "half_boiled" and " half  boiled " are the same text. */
export function processToken(value: unknown): string {
  return String(value ?? "")
    .trim()
    .toLowerCase()
    .replace(/[\s\-_]+/g, " ");
}

function compact(token: string): string {
  return token.replace(/ /g, "");
}

function sortProcesses(list: MillProcess[]): MillProcess[] {
  return [...list].sort((a, b) => a.sortOrder - b.sortOrder || a.name.localeCompare(b.name));
}

function buildIndex(list: MillProcess[]): Map<string, MillProcess> {
  const index = new Map<string, MillProcess>();
  const put = (text: string, process: MillProcess) => {
    const token = processToken(text);
    if (!token) return;
    if (!index.has(token)) index.set(token, process);
    if (!index.has(compact(token))) index.set(compact(token), process);
  };
  // Keys and current names win over old names.
  for (const process of list) put(process.key, process);
  for (const process of list) put(process.name, process);
  for (const process of list) for (const alias of process.aliases) put(alias, process);
  return index;
}

/** The process a saved value, a name or an old name belongs to; null when none does. */
export function findProcess(list: MillProcess[], value: unknown): MillProcess | null {
  const token = processToken(value);
  if (!token) return null;
  const index = list === current.list ? current.index : buildIndex(list);
  return index.get(token) ?? index.get(compact(token)) ?? null;
}

let current = { list: sortProcesses(DEFAULT_PROCESSES), index: buildIndex(DEFAULT_PROCESSES) };

/** Replaces the list every screen reads; called when the saved list loads or changes. */
export function setProcesses(list: MillProcess[]): void {
  const sorted = sortProcesses(list.length > 0 ? list : DEFAULT_PROCESSES);
  current = { list: sorted, index: buildIndex(sorted) };
}

export function getProcesses(): MillProcess[] {
  return current.list;
}

/** Processes offered when entering new records, in the order set in Settings. */
export function activeProcesses(list: MillProcess[] = current.list): MillProcess[] {
  const active = list.filter((process) => process.active);
  return active.length > 0 ? active : list.slice(0, 1);
}

export function processOptions(
  list: MillProcess[] = current.list,
): Array<{ value: string; label: string }> {
  return activeProcesses(list).map((process) => ({ value: process.key, label: process.name }));
}

/** The process used when a record does not say which one: the first in the list. */
export function defaultProcessKey(list: MillProcess[] = current.list): string {
  return activeProcesses(list)[0]?.key ?? "raw rice";
}

/**
 * The value to save or group by. An empty value becomes `fallback` (the default
 * process unless given); a value no process matches is kept as typed, lower-cased.
 */
export function processKey(value: unknown, fallback?: string): string {
  const token = processToken(value);
  if (!token || token === "—") return fallback ?? defaultProcessKey();
  return findProcess(current.list, token)?.key ?? token;
}

/** The name staff see for a saved value; "—" when there is none. */
export function processLabel(value: unknown): string {
  const token = processToken(value);
  if (!token || token === "—") return "—";
  const match = findProcess(current.list, token);
  if (match) return match.name;
  return token
    .split(" ")
    .map((word) => word.charAt(0).toUpperCase() + word.slice(1))
    .join(" ");
}

/** The planned steps for a saved value or name; empty when the mill set none. */
export function processRoute(value: unknown): ProcessStep[] {
  return findProcess(current.list, value)?.route ?? [];
}

/** Everything planned for a saved value or name; an empty plan when the mill set none. */
export function processPlan(value: unknown): RoutePlan {
  const process = findProcess(current.list, value);
  if (!process || process.route.length === 0) return NO_PLAN;
  return {
    route: process.route,
    times: process.routeTimes,
    firstDryOptional: process.firstDryOptional,
  };
}

/**
 * A planned time typed in Settings: whole minutes from 1 to a day, with an allowed
 * difference from 0 to a day. No minutes means no planned time for the step.
 */
export function stepTime(minutes: unknown, tolerance: unknown): StepTime | null {
  const whole = (value: unknown) =>
    value === null || value === undefined || value === "" ? NaN : Math.round(Number(value));
  const planned = whole(minutes);
  if (!Number.isFinite(planned) || planned < 1) return null;
  const allowed = whole(tolerance);
  return {
    minutes: Math.min(STEP_TIME_MAX, planned),
    tolerance: Number.isFinite(allowed) ? Math.min(STEP_TIME_MAX, Math.max(0, allowed)) : 0,
  };
}

/** Reads the saved step times, one per route step; anything unreadable is no time. */
export function routeTimesFromJson(value: unknown, steps: number): Array<StepTime | null> {
  const list = Array.isArray(value) ? value : [];
  return Array.from({ length: steps }, (_, index) => {
    const entry = list[index] as { minutes?: unknown; tolerance?: unknown } | null | undefined;
    return entry && typeof entry === "object" ? stepTime(entry.minutes, entry.tolerance) : null;
  });
}

/** "45m", "2h", "1h 30m". */
export function minutesText(minutes: number): string {
  const whole = Math.max(0, Math.floor(minutes));
  const hours = Math.floor(whole / 60);
  const rest = whole % 60;
  if (hours === 0) return `${rest}m`;
  return rest === 0 ? `${hours}h` : `${hours}h ${rest}m`;
}

/** "45m ± 15m"; just "45m" when no difference is allowed. */
export function stepTimeText(time: StepTime): string {
  return time.tolerance > 0
    ? `${minutesText(time.minutes)} ± ${minutesText(time.tolerance)}`
    : minutesText(time.minutes);
}

/** "Cooker (45m ± 15m) → Dryer": the planned route with the times the mill set. */
export function planText(plan: RoutePlan): string {
  return plan.route
    .map((step, index) => {
      const time = plan.times[index];
      return time ? `${STEP_EQUIPMENT[step]} (${stepTimeText(time)})` : STEP_EQUIPMENT[step];
    })
    .join(" → ");
}

/**
 * How many of the steps done so far are the optional first drying: one drying at the
 * very start, when the mill allows it and the route starts somewhere else. A second
 * drying before the route is not the first one, so it is checked against the plan.
 */
export function firstDryCount(
  route: ProcessStep[],
  done: ProcessStep[],
  firstDryOptional: boolean,
): number {
  if (!firstDryOptional || route.length === 0 || route[0] === "dry") return 0;
  return done[0] === "dry" ? 1 : 0;
}

/** Reads a saved route, dropping anything that is not a known step. */
export function routeFromJson(value: unknown): ProcessStep[] {
  if (!Array.isArray(value)) return [];
  return value
    .filter((step): step is ProcessStep => PROCESS_STEPS.includes(step as ProcessStep))
    .slice(0, ROUTE_LIMIT);
}

/** Which step of the plan each step done stands for; null for one the plan has no place for. */
function matchRoute(route: ProcessStep[], done: ProcessStep[]): Array<number | null> {
  let position = 0;
  let last: ProcessStep | null = null;
  return done.map((step) => {
    if (route[position] === step) {
      position += 1;
      last = step;
      return position - 1;
    }
    if (step !== last) {
      // A step done out of turn: carry on from where the plan next has it.
      const later = route.indexOf(step, position);
      if (later >= 0) {
        position = later + 1;
        last = step;
        return later;
      }
    }
    return null;
  });
}

/** The step the plan expects after what has been done; null when the plan is finished. */
function expectedStep(route: ProcessStep[], done: ProcessStep[]): ProcessStep | null {
  const matched = matchRoute(route, done).filter((at): at is number => at !== null);
  return route[(matched[matched.length - 1] ?? -1) + 1] ?? null;
}

export type RouteNotice =
  | { kind: "not-planned" }
  | { kind: "extra"; done: number; planned: number }
  | { kind: "out-of-order"; expected: ProcessStep }
  | { kind: "finished" };

/**
 * Whether sending a batch to `next` departs from the planned route, given the steps
 * it has already had. Null when it fits the plan or there is no plan. A notice is a
 * heads-up only: the batch may always go ahead. With `firstDryOptional`, a drying
 * before the route starts fits the plan and is not counted as one of its steps.
 */
export function routeNotice(
  route: ProcessStep[],
  allDone: ProcessStep[],
  next: ProcessStep,
  firstDryOptional = false,
): RouteNotice | null {
  if (route.length === 0) return null;
  const early = firstDryCount(route, allDone, firstDryOptional);
  const startsElsewhere = firstDryOptional && route[0] !== "dry";
  if (startsElsewhere && next === "dry" && early === allDone.length) return null;
  const done = allDone.slice(early);
  const planned = route.filter((step) => step === next).length;
  if (planned === 0) return { kind: "not-planned" };
  const doneCount = done.filter((step) => step === next).length;
  if (doneCount >= planned) return { kind: "extra", done: doneCount, planned };
  const expected = expectedStep(route, done);
  if (expected === null) return { kind: "finished" };
  if (expected !== next) return { kind: "out-of-order", expected };
  return null;
}

/** The notice as a sentence for the person about to issue the batch. */
export function routeNoticeText(
  processName: string,
  notice: RouteNotice,
  next: ProcessStep,
): string {
  const equipment = STEP_EQUIPMENT[next];
  if (notice.kind === "not-planned")
    return `The planned route for ${processName} has no ${equipment} step.`;
  if (notice.kind === "extra")
    return `${processName} has already had ${notice.done} of ${notice.planned} planned ${equipment} ${notice.planned === 1 ? "run" : "runs"}. This would be an extra one.`;
  if (notice.kind === "out-of-order")
    return `The planned route for ${processName} goes to the ${STEP_EQUIPMENT[notice.expected]} next, not the ${equipment}.`;
  return `${processName} has already finished its planned route.`;
}

/** Each step a batch has had, marked when it was not in the plan at that point. */
export function routeProgress(
  route: ProcessStep[],
  done: ProcessStep[],
): Array<{ step: ProcessStep; extra: boolean }> {
  return done.map((step, index) => ({
    step,
    extra: routeNotice(route, done.slice(0, index), step) !== null,
  }));
}

/** One step done, with how long it ran; `finished` is false while it is still running. */
export type DoneStepRun = { step: ProcessStep; seconds: number; finished: boolean };

export type RouteReviewItem = {
  step: ProcessStep;
  seconds: number;
  /** The optional drying before the route starts. */
  firstDry: boolean;
  /** Not in the plan at that point. */
  extra: boolean;
  /** The planned time for this step, when the mill set one and the step is in the plan. */
  planned: StepTime | null;
  /** Finished outside the planned time by more than the allowed difference. */
  offTime: boolean;
};

/** Each step a batch has had against the plan: in the plan or not, and on time or not. */
export function routeReview(plan: RoutePlan, runs: DoneStepRun[]): RouteReviewItem[] {
  const steps = runs.map((run) => run.step);
  const early = firstDryCount(plan.route, steps, plan.firstDryOptional);
  const matched = matchRoute(plan.route, steps.slice(early));
  return runs.map((run, index) => {
    const firstDry = index < early;
    const extra =
      !firstDry &&
      routeNotice(plan.route, steps.slice(0, index), run.step, plan.firstDryOptional) !== null;
    const at = firstDry || extra ? null : (matched[index - early] ?? null);
    const planned = at === null ? null : (plan.times[at] ?? null);
    const offTime =
      planned !== null &&
      run.finished &&
      Math.abs(run.seconds - planned.minutes * 60) > planned.tolerance * 60;
    return { step: run.step, seconds: run.seconds, firstDry, extra, planned, offTime };
  });
}

/** One sentence for each finished step that ran outside its planned time. */
export function routeTimeNotes(
  processName: string,
  plan: RoutePlan,
  runs: DoneStepRun[],
): string[] {
  return routeReview(plan, runs)
    .filter((item) => item.offTime && item.planned)
    .map(
      (item) =>
        `${processName} was in the ${STEP_EQUIPMENT[item.step]} for ${minutesText(item.seconds / 60)}. The plan is ${stepTimeText(item.planned as StepTime)}.`,
    );
}

type DoneStage = {
  kind: string;
  label: string;
  depth: number;
  started_at: string | null;
  runs: Array<{ process_done: string; seconds?: number | string | null; ended_at?: string | null }>;
};

/**
 * The steps a batch has had, oldest first, from its `batch_history` stages. Every
 * run counts as one step; a stage that has not been run yet counts once.
 */
export function doneSteps(stages: DoneStage[]): ProcessStep[] {
  return doneRuns(stages).map((run) => run.step);
}

/** The same steps as `doneSteps`, each with how long it ran and whether it has finished. */
export function doneRuns(stages: DoneStage[]): DoneStepRun[] {
  const time = (stage: DoneStage) => (stage.started_at ? new Date(stage.started_at).getTime() : 0);
  return [...stages]
    .sort((a, b) => time(a) - time(b) || b.depth - a.depth)
    .flatMap((stage) => {
      const fallback: ProcessStep =
        stage.kind === "dry" ? "dry" : stage.label.startsWith("Boiling") ? "boil" : "steam";
      const runs = stage.runs
        .filter((run) => PROCESS_STEPS.includes(run.process_done as ProcessStep))
        .map((run) => ({
          step: run.process_done as ProcessStep,
          seconds: Math.max(0, Number(run.seconds) || 0),
          finished: Boolean(run.ended_at),
        }));
      return runs.length > 0 ? runs : [{ step: fallback, seconds: 0, finished: false }];
    });
}

export type ProcessEditResult = { ok: true; process: MillProcess } | { ok: false; error: string };

function cleanName(input: string): string {
  return input.trim().replace(/\s+/g, " ");
}

/** A new process typed in Settings; refuses an empty, too long or already used name. */
export function addProcess(list: MillProcess[], input: string): ProcessEditResult {
  const name = cleanName(input);
  if (!name) return { ok: false, error: "Type a name for the process." };
  if (name.length > PROCESS_NAME_MAX)
    return { ok: false, error: "Use a shorter name (30 letters at most)." };
  if (list.length >= PROCESS_LIMIT)
    return { ok: false, error: "Only 12 processes fit. Rename one you no longer use." };
  if (findProcess(list, name))
    return { ok: false, error: "A process with this name already exists." };
  const sortOrder = list.reduce((max, process) => Math.max(max, process.sortOrder), 0) + 1;
  return {
    ok: true,
    process: {
      key: processToken(name),
      name,
      sortOrder,
      active: true,
      aliases: [],
      route: [],
      routeTimes: [],
      firstDryOptional: false,
    },
  };
}

export const PROCESS_LOCKED =
  "This process has records against it, so it cannot be renamed or deleted.";

/**
 * Renames a process; its saved value stays, and the old name still finds it.
 * `records` is how many records carry the process: once there is one, the name is fixed.
 */
export function renameProcess(
  list: MillProcess[],
  key: string,
  input: string,
  records = 0,
): ProcessEditResult {
  const process = list.find((entry) => entry.key === key);
  if (!process) return { ok: false, error: "This process no longer exists." };
  if (records > 0) return { ok: false, error: PROCESS_LOCKED };
  const name = cleanName(input);
  if (!name) return { ok: false, error: "Type a name for the process." };
  if (name.length > PROCESS_NAME_MAX)
    return { ok: false, error: "Use a shorter name (30 letters at most)." };
  const clash = findProcess(list, name);
  if (clash && clash.key !== key)
    return { ok: false, error: "A process with this name already exists." };
  const oldToken = processToken(process.name);
  const aliases =
    oldToken === processToken(name) ||
    oldToken === process.key ||
    process.aliases.includes(oldToken)
      ? process.aliases
      : [...process.aliases, oldToken];
  return { ok: true, process: { ...process, name, aliases } };
}

/**
 * Whether a process may be deleted: only when nothing is recorded against it, and
 * never the last one. A process with records is switched off instead.
 */
export function deleteProcess(
  list: MillProcess[],
  key: string,
  records: number,
): ProcessEditResult {
  const process = list.find((entry) => entry.key === key);
  if (!process) return { ok: false, error: "This process no longer exists." };
  if (records > 0) return { ok: false, error: PROCESS_LOCKED };
  if (list.length <= 1) return { ok: false, error: "Keep at least one process." };
  if (process.active && !canSwitchOff(list, key))
    return { ok: false, error: "Switch another process on before deleting this one." };
  return { ok: true, process };
}

/** True when this process may be switched off: one process must stay in use. */
export function canSwitchOff(list: MillProcess[], key: string): boolean {
  return list.some((process) => process.active && process.key !== key);
}

type ProcessRow = {
  process_key: string;
  name: string;
  sort_order: number;
  is_active: boolean;
  aliases: string[] | null;
  route?: unknown;
  route_times?: unknown;
  first_dry_optional?: boolean | null;
};

export function processesFromRows(rows: ProcessRow[] | null | undefined): MillProcess[] {
  const list = (rows ?? []).map((row) => {
    const route = routeFromJson(row.route);
    return {
      key: row.process_key,
      name: row.name,
      sortOrder: row.sort_order,
      active: row.is_active,
      aliases: row.aliases ?? [],
      route,
      routeTimes: routeTimesFromJson(row.route_times, route.length),
      firstDryOptional: row.first_dry_optional === true,
    };
  });
  return sortProcesses(list.length > 0 ? list : DEFAULT_PROCESSES);
}
