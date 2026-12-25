import { useCallback, useRef, useState, type ReactNode } from "react";
import { useIsFetching, useQueryClient, type QueryClient } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { TriangleAlert } from "lucide-react";
import { toast } from "sonner";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Badge } from "@/components/ui/badge";
import {
  MISMATCH_LABELS,
  NO_TIME_RULES,
  describeLots,
  doneSequence,
  findMismatches,
  timeGapNotes,
  type TimeRules,
  type GrainLot,
  type MismatchKind,
} from "@/lib/grain-mismatch";
import { reportGrainMismatch } from "@/lib/grain-mismatch.functions";
import { processLabel } from "@/lib/processes";
import { mismatchNote } from "@/lib/owner-alerts";
import { useOwnerAlerts } from "@/lib/use-owner-alerts";
import { inputBatchIdOf } from "@/lib/route-departure";
import { batchHistoryQuery, timeRulesQuery } from "@/lib/use-done-sequences";
import { useLanguage } from "@/lib/language";

/** Grain in a container or on its way into one, as a screen knows it. */
export type MovingLot = {
  variety?: unknown;
  process?: unknown;
  /** Any batch id `batch_history` understands; without one the process done is not compared. */
  batchId?: string | null | undefined;
  /** The input batch fresh paddy was issued as; route warnings are remembered against it. */
  inputBatchId?: string | null | undefined;
  quantity?: unknown;
};

export type MovementCheck = {
  /** "Silo to Dryer", "Dryer to Silo", ... */
  movement: string;
  incoming: MovingLot[];
  destinations: Array<{
    id: string | null | undefined;
    name: string;
    inside: MovingLot[];
    /** What is compared for this destination instead of `incoming`: a godown lot compares variety only. */
    incoming?: MovingLot[];
  }>;
};

type Found = {
  id: string | null;
  name: string;
  kinds: MismatchKind[];
  inside: GrainLot[];
  incoming: GrainLot[];
  /** Which step times are over the allowed difference, when that is why process done differs. */
  timeNotes: string[];
};

/**
 * The batch whose history tells what an entry has been through: its own dried or cooked
 * batch, also when the entry only carries it on the record it was built from. Null for
 * paddy that has had nothing done to it.
 */
export function historyBatchIdOf(entry: any): string | null {
  if (entry?.historyBatchId) return String(entry.historyBatchId);
  if (entry?.sourceType === "dried_plant_batch" || entry?.sourceType === "cooked_plant_batch")
    return entry?.sourceBatchId ? String(entry.sourceBatchId) : null;
  const id = entry?.sourceItem?.dried_plant_batch_id || entry?.sourceItem?.cooked_plant_batch_id;
  return id ? String(id) : null;
}

/** The lots on a storage card, as the screens build them for its batch list. */
export function lotsFromInventory(entries: readonly any[] | null | undefined): MovingLot[] {
  return (entries ?? []).map((entry) => ({
    variety: entry?.variety,
    process: entry?.processStage ?? entry?.process,
    batchId: historyBatchIdOf(entry) || entry?.sourceBatchId || entry?.batchId || null,
    inputBatchId: inputBatchIdOf(entry),
    quantity: entry?.quantity,
  }));
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function withHistory(queryClient: QueryClient, lots: MovingLot[]): Promise<GrainLot[]> {
  const present = lots.filter((lot) => lot.quantity === undefined || Number(lot.quantity) > 0.0001);
  return Promise.all(
    present.slice(0, 20).map(async (lot) => {
      let done: GrainLot["done"] = null;
      const id = lot.batchId ? String(lot.batchId) : "";
      if (UUID.test(id)) {
        try {
          const stages = await queryClient.fetchQuery({
            ...batchHistoryQuery(id),
            staleTime: 5000,
          });
          done = doneSequence(stages as Parameters<typeof doneSequence>[0]);
        } catch {
          done = null;
        }
      }
      return { variety: lot.variety, process: lot.process, done };
    }),
  );
}

async function timeRules(queryClient: QueryClient): Promise<TimeRules> {
  try {
    return await queryClient.fetchQuery({ ...timeRulesQuery(), staleTime: 15000 });
  } catch {
    // Settings that cannot be read fall back to comparing the steps only.
    return NO_TIME_RULES;
  }
}

async function inspect(queryClient: QueryClient, check: MovementCheck): Promise<Found[]> {
  const rules = await timeRules(queryClient);
  const incoming = await withHistory(queryClient, check.incoming);
  const found: Found[] = [];
  for (const destination of check.destinations) {
    const inside = await withHistory(queryClient, destination.inside);
    const arriving = destination.incoming
      ? await withHistory(queryClient, destination.incoming)
      : incoming;
    const kinds = findMismatches(inside, arriving, rules);
    if (kinds.length > 0)
      found.push({
        id: destination.id ? String(destination.id) : null,
        name: destination.name,
        kinds,
        inside,
        incoming: arriving,
        timeNotes: timeGapNotes(inside, arriving, rules),
      });
  }
  return found;
}

function wireLots(lots: GrainLot[]) {
  return lots.map((lot) => ({
    variety: String(lot.variety ?? "")
      .trim()
      .slice(0, 80),
    process: (processLabel(lot.process) === "—" ? "" : processLabel(lot.process)).slice(0, 80),
    done: lot.done,
  }));
}

/**
 * The mismatch warning for any movement of grain into a container. `run` checks the
 * grain coming in against what the container already holds; when they differ in
 * variety, process or process done it asks first, and after the movement has gone
 * through it records the mismatch and alerts the owner. It never refuses a movement:
 * a check that cannot be made lets the movement go ahead.
 */
export function useMismatchGuard() {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const report = useServerFn(reportGrainMismatch);
  const ownerAlerts = useOwnerAlerts();
  const [ask, setAsk] = useState<{ found: Found[]; resolve: (go: boolean) => void } | null>(null);
  // Lists that are still loading for the first time. What a container holds is worked out
  // from those lists, so a check made before they arrive would compare against the wrong
  // grain (an emptied silo's old paddy, or nothing at all).
  const stillLoading = useIsFetching({ predicate: (query) => query.state.status === "pending" });
  const stillLoadingRef = useRef(stillLoading);
  stillLoadingRef.current = stillLoading;

  const busyRef = useRef(false);

  const run = useCallback(
    async (check: MovementCheck, action: () => unknown) => {
      if (stillLoadingRef.current > 0) {
        toast.message(t("Still loading the stock. Try again in a moment."));
        return;
      }
      // One movement at a time: a second tap while the first is still being checked, asked
      // about or saved is ignored, so nothing is sent twice.
      if (busyRef.current) return;
      busyRef.current = true;
      try {
        let found: Found[] = [];
        try {
          found = await inspect(queryClient, check);
        } catch {
          found = [];
        }
        if (found.length > 0) {
          const go = await new Promise<boolean>((resolve) => setAsk({ found, resolve }));
          setAsk(null);
          if (!go) return;
        }
        try {
          // An action that fails throws or returns false, and shows its own error.
          if ((await action()) === false) return;
        } catch {
          return;
        }
        for (const item of found) {
          report({
            data: {
              movement: check.movement,
              destinationId: item.id && UUID.test(item.id) ? item.id : null,
              destinationName: item.name.slice(0, 80) || "Container",
              kinds: item.kinds,
              inside: wireLots(item.inside),
              incoming: wireLots(item.incoming),
            },
          })
            .then(() => queryClient.invalidateQueries({ queryKey: ["grain-mismatch-events"] }))
            .catch((error: unknown) => console.error("Mismatch could not be recorded:", error));
        }
      } finally {
        busyRef.current = false;
      }
    },
    [queryClient, report, t],
  );

  const dialog: ReactNode = (
    <AlertDialog open={ask !== null} onOpenChange={(open) => !open && ask?.resolve(false)}>
      <AlertDialogContent className="max-h-[90vh] overflow-y-auto">
        <AlertDialogHeader>
          <AlertDialogTitle className="flex items-center gap-2">
            <TriangleAlert className="h-5 w-5 shrink-0 text-warning" aria-hidden />
            {t("Container mismatch warning")}
          </AlertDialogTitle>
          <AlertDialogDescription>
            {t("The grain coming in is not the same as what is already inside.")}
          </AlertDialogDescription>
        </AlertDialogHeader>
        <div className="grid gap-3 text-sm">
          {(ask?.found ?? []).map((item) => (
            <div
              key={`${item.id}-${item.name}`}
              className="rounded-md border border-warning bg-warning/15 p-3"
            >
              <div className="flex flex-wrap items-center gap-1.5">
                <span className="font-semibold">{item.name}</span>
                {item.kinds.map((kind) => (
                  <Badge key={kind} variant="outline" className="border-warning bg-background">
                    {t(MISMATCH_LABELS[kind])}
                  </Badge>
                ))}
              </div>
              <div className="mt-2 text-xs font-semibold text-muted-foreground">
                {t("Already inside")}
              </div>
              <ul className="grid gap-0.5">
                {describeLots(item.inside).map((line) => (
                  <li key={line}>{line}</li>
                ))}
              </ul>
              <div className="mt-2 text-xs font-semibold text-muted-foreground">
                {t("Coming in")}
              </div>
              <ul className="grid gap-0.5">
                {describeLots(item.incoming).map((line) => (
                  <li key={line}>{line}</li>
                ))}
              </ul>
              {item.timeNotes.length > 0 && (
                <ul className="mt-2 grid gap-0.5 font-medium">
                  {item.timeNotes.map((note) => (
                    <li key={note}>{note}</li>
                  ))}
                </ul>
              )}
            </div>
          ))}
          <div className="text-muted-foreground">
            {t(
              mismatchNote(
                (ask?.found ?? []).flatMap((item) => item.kinds),
                ownerAlerts,
              ),
            )}
          </div>
        </div>
        <AlertDialogFooter>
          <AlertDialogCancel onClick={() => ask?.resolve(false)}>{t("Cancel")}</AlertDialogCancel>
          <AlertDialogAction className="thumb-bar" onClick={() => ask?.resolve(true)}>
            {t("Proceed anyway")}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );

  return { run, dialog };
}
