import { formatDurationHHMMSS } from "./format";
import type { DoneRun } from "./grain-mismatch";

/** Seconds of drying, boiling and steaming a batch has had so far. */
export type DoneSeconds = { dry: number; boil: number; steam: number };

const STEPS = ["dry", "boil", "steam"] as const;
const LABELS: Record<(typeof STEPS)[number], string> = { dry: "Dry", boil: "Boil", steam: "Steam" };

/**
 * The one wording of "Process Done" on every screen: "Dry 00:45:00 • Boil 00:10:00".
 * Only the steps that actually ran are listed; empty when none did.
 */
export function processDoneText(seconds: DoneSeconds): string {
  return STEPS.filter((step) => Number(seconds[step]) > 0)
    .map((step) => `${LABELS[step]} ${formatDurationHHMMSS(seconds[step])}`)
    .join(" • ");
}

/** The time spent on each step, added up from what a batch has been through. */
export function doneSeconds(runs: readonly DoneRun[]): DoneSeconds {
  const totals: DoneSeconds = { dry: 0, boil: 0, steam: 0 };
  runs.forEach((run) => {
    totals[run.step] += Math.max(0, Number(run.seconds) || 0);
  });
  return totals;
}

/**
 * Process done as it was saved with a movement ("Done-Steam • Dry-00:10:00 • Boil-00:00:00 •
 * Steam-00:05:00") or listed on a machine card, put in the shared wording. Text that names no times is returned as it is.
 */
export function storedProcessDone(text: unknown): string {
  const raw = String(text ?? "").trim();
  if (!raw) return "";
  const totals: DoneSeconds = { dry: 0, boil: 0, steam: 0 };
  let found = false;
  // Also reads a machine card's own per-run list ("Dry 1 — 00:20:00 • Dry 2 — 00:10:00").
  const pattern =
    /\b(dry|dri|boil|steam|cook)[a-z]*(?:\s+\d+)?\s*[-—:]?\s*(\d{1,4}):(\d{2}):(\d{2})/gi;
  for (const match of raw.matchAll(pattern)) {
    found = true;
    const word = String(match[1]).toLowerCase();
    const step = word === "boil" ? "boil" : word === "steam" || word === "cook" ? "steam" : "dry";
    totals[step] += Number(match[2]) * 3600 + Number(match[3]) * 60 + Number(match[4]);
  }
  return found ? processDoneText(totals) : raw;
}
