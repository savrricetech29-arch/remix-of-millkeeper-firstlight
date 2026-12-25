import { useEffect, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Plus, X } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { useLanguage } from "@/lib/language";
import {
  adjustmentPayload,
  adjustmentsError,
  limitAddition,
  percentOfSent,
  quantityOfSent,
  reasonsFor,
  receivedQuantity,
  withReceivedQuantity,
  type AdjustmentDirection,
  type AdjustmentEntry,
} from "@/lib/transfer-adjustments";
import { useAdjustmentReasons } from "@/lib/use-adjustment-reasons";
import { registerAdjustmentSave } from "@/lib/transfer-adjustment-saves";

/** `room` is what the place can still take before this transfer arrives; additions stop there. */
export type AdjustmentDestination = {
  id: string;
  name: string;
  quantity: number;
  room?: number | null;
};
export type AdjustmentWorkflow =
  | "issue_to_production"
  | "issue_to_dryer"
  | "issue_to_cooker"
  | "dryer_unload"
  | "cooker_unload"
  | "mill"
  | "storage_transfer"
  | "direct_to_plant";

let nextKey = 0;
const newKey = () => `adjustment-${++nextKey}`;
const fmt = (value: number) => String(Number(value.toFixed(3)));
const show = (value: number) => (value > 0 ? String(Number(value.toFixed(3))) : "");

/** A number box that keeps what is being typed and shows the worked-out value otherwise. */
function NumberBox({
  id,
  value,
  onCommit,
  disabled,
  label,
}: {
  id: string;
  value: number;
  onCommit: (next: number) => void;
  disabled?: boolean;
  label: string;
}) {
  const [typing, setTyping] = useState<string | null>(null);
  return (
    <Input
      id={id}
      aria-label={label}
      type="number"
      inputMode="decimal"
      min={0}
      step="any"
      disabled={disabled}
      className="h-9"
      value={typing ?? show(value)}
      onFocus={() => setTyping(show(value))}
      onChange={(event) => {
        setTyping(event.target.value);
        onCommit(Math.max(0, Number(event.target.value) || 0));
      }}
      onBlur={() => setTyping(null)}
    />
  );
}

/**
 * The deductions and additions of a transfer, entered separately for each destination, as
 * a percentage or a quantity (each fills the other). What arrives can also be typed
 * directly; the difference is then recorded as one more deduction or addition.
 */
export function TransferAdjustmentsEditor({
  sourceTypes,
  destinations,
  entries,
  onChange,
  disabled,
}: {
  /** The kinds of place being emptied; they decide which reasons are offered. */
  sourceTypes: string[];
  destinations: AdjustmentDestination[];
  entries: AdjustmentEntry[];
  onChange: (next: AdjustmentEntry[]) => void;
  disabled?: boolean;
}) {
  const { t } = useLanguage();
  const reasons = reasonsFor(useAdjustmentReasons(), sourceTypes);
  const [arriving, setArriving] = useState<Record<string, string>>({});
  // What was typed and what it was cut back to, per destination, while an addition is limited.
  const [cut, setCut] = useState<Record<string, { asked: number; kept: number }>>({});
  const noteCut = (destinationId: string, asked: number, kept: number) =>
    setCut(({ [destinationId]: _old, ...rest }) =>
      asked > kept + 0.0005 ? { ...rest, [destinationId]: { asked, kept } } : rest,
    );

  const update = (key: string, next: Partial<AdjustmentEntry>) =>
    onChange(entries.map((entry) => (entry.key === key ? { ...entry, ...next } : entry)));
  const add = (destinationId: string, direction: AdjustmentDirection) =>
    onChange([
      ...entries,
      {
        key: newKey(),
        destinationId,
        direction,
        reason: reasons[direction][0] ?? "Other",
        quantity: 0,
      },
    ]);

  if (destinations.length === 0) return null;
  return (
    <div
      className="space-y-3 rounded-md border border-border bg-background p-3 text-sm"
      data-testid="transfer-adjustments"
    >
      <div>
        <div className="font-semibold">{t("Deductions and additions")}</div>
        <p className="text-xs text-muted-foreground">
          {t(
            "For each entry choose Deduction or Addition, pick the reason, then type % or ton — the other fills in. Deductions are taken off and additions put on what arrives, in ton.",
          )}
        </p>
      </div>
      {destinations.map((destination) => {
        const mine = entries.filter((entry) => entry.destinationId === destination.id);
        const received = receivedQuantity(destination.quantity, entries, destination.id);
        const room = destination.room ?? null;
        const error = adjustmentsError(destination.quantity, entries, destination.id, room);
        // An addition is cut back to the room left in the place, so it can never overfill it.
        // The operator is told when that happens, with what was typed and what was kept.
        const fit = (entry: AdjustmentEntry, quantity: number, direction = entry.direction) => {
          const kept = limitAddition(
            entries,
            { ...entry, direction },
            quantity,
            destination.quantity,
            room,
          );
          noteCut(destination.id, direction === "add" ? Math.max(0, quantity) : 0, kept);
          return kept;
        };
        const limited = cut[destination.id];
        const arrivesId = `arrives-${destination.id}`;
        const total = (direction: AdjustmentDirection) =>
          mine
            .filter((entry) => entry.direction === direction)
            .reduce((sum, entry) => sum + entry.quantity, 0);
        const deducted = total("deduct");
        const added = total("add");
        return (
          <div
            key={destination.id}
            className="space-y-2 rounded-md border border-border p-3"
            data-testid={`adjust-${destination.id}`}
          >
            <div className="grid grid-cols-[minmax(0,1fr)_auto] items-baseline gap-2">
              <div className="min-w-0 truncate font-medium">{destination.name}</div>
              <div className="shrink-0 text-muted-foreground">
                {t("Sent")}: {Number(destination.quantity.toFixed(3))} {t("ton")}
                {room != null ? ` · ${t("Room left")}: ${fmt(room)} ${t("ton")}` : ""}
              </div>
            </div>
            {mine.map((entry) => {
              const options = reasons[entry.direction].includes(entry.reason)
                ? reasons[entry.direction]
                : [entry.reason, ...reasons[entry.direction]].filter(Boolean);
              const name = entry.direction === "add" ? t("Addition") : t("Deduction");
              return (
                <div
                  key={entry.key}
                  data-testid="adjustment-entry"
                  className="flex flex-wrap items-end gap-2 rounded-md border border-border bg-muted/40 p-2"
                >
                  <div className="w-full space-y-1 sm:w-36">
                    <Label htmlFor={`${entry.key}-type`} className="text-xs">
                      {t("Type")}
                    </Label>
                    <Select
                      value={entry.direction}
                      disabled={disabled}
                      onValueChange={(value) => {
                        const direction: AdjustmentDirection = value === "add" ? "add" : "deduct";
                        // The reasons differ per type, so a reason of the other type is replaced.
                        const reason = reasons[direction].includes(entry.reason)
                          ? entry.reason
                          : (reasons[direction][0] ?? "Other");
                        update(entry.key, {
                          direction,
                          reason,
                          quantity: fit(entry, entry.quantity, direction),
                        });
                      }}
                    >
                      <SelectTrigger
                        id={`${entry.key}-type`}
                        className="h-9"
                        aria-label={t("Type")}
                      >
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        <SelectItem value="deduct">− {t("Deduction")}</SelectItem>
                        <SelectItem value="add">+ {t("Addition")}</SelectItem>
                      </SelectContent>
                    </Select>
                  </div>
                  <div className="min-w-40 flex-1 space-y-1">
                    <Label htmlFor={`${entry.key}-reason`} className="text-xs">
                      {t("Reason")}
                    </Label>
                    <Select
                      value={entry.reason}
                      disabled={disabled}
                      onValueChange={(value) => update(entry.key, { reason: value })}
                    >
                      <SelectTrigger
                        id={`${entry.key}-reason`}
                        className="h-9"
                        aria-label={t("Reason")}
                      >
                        <SelectValue placeholder={t("Reason")} />
                      </SelectTrigger>
                      <SelectContent>
                        {options.map((reason) => (
                          <SelectItem key={reason} value={reason}>
                            {reason}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                  </div>
                  <div className="w-20 space-y-1">
                    <Label htmlFor={`${entry.key}-percent`} className="text-xs">
                      %
                    </Label>
                    <NumberBox
                      id={`${entry.key}-percent`}
                      label={`${name} %`}
                      disabled={disabled}
                      value={percentOfSent(entry.quantity, destination.quantity)}
                      onCommit={(percent) =>
                        update(entry.key, {
                          quantity: fit(entry, quantityOfSent(percent, destination.quantity)),
                        })
                      }
                    />
                  </div>
                  <div className="w-24 space-y-1">
                    <Label htmlFor={`${entry.key}-ton`} className="text-xs">
                      {t("ton")}
                    </Label>
                    <NumberBox
                      id={`${entry.key}-ton`}
                      label={`${name} ${t("ton")}`}
                      disabled={disabled}
                      value={entry.quantity}
                      onCommit={(quantity) => update(entry.key, { quantity: fit(entry, quantity) })}
                    />
                  </div>
                  <Button
                    type="button"
                    variant="ghost"
                    size="icon"
                    className="size-9 shrink-0"
                    disabled={disabled}
                    aria-label={t("Remove")}
                    onClick={() => onChange(entries.filter((item) => item.key !== entry.key))}
                  >
                    <X aria-hidden className="size-4" />
                  </Button>
                </div>
              );
            })}
            <div className="flex flex-wrap items-end justify-between gap-2">
              <Button
                type="button"
                variant="outline"
                size="sm"
                disabled={disabled}
                onClick={() => add(destination.id, "deduct")}
              >
                <Plus aria-hidden className="size-4" />
                {t("Add deduction or addition")}
              </Button>
              <div className="grid grid-cols-[auto_6.5rem] items-center gap-2">
                <Label htmlFor={arrivesId}>{t("Arrives (ton)")}</Label>
                <Input
                  id={arrivesId}
                  type="number"
                  inputMode="decimal"
                  min={0}
                  step="any"
                  disabled={disabled}
                  className="h-9"
                  value={arriving[destination.id] ?? String(received)}
                  onFocus={() =>
                    setArriving((current) => ({ ...current, [destination.id]: String(received) }))
                  }
                  onChange={(event) =>
                    setArriving((current) => ({ ...current, [destination.id]: event.target.value }))
                  }
                  onBlur={(event) => {
                    const typed = event.target.value;
                    setArriving(({ [destination.id]: _done, ...rest }) => rest);
                    if (typed.trim() === "") return;
                    // More than the place has room for cannot arrive through an addition.
                    const asked = Number(typed) || 0;
                    const arrives =
                      room != null ? Math.min(asked, Math.max(room, received)) : asked;
                    noteCut(destination.id, asked, arrives);
                    onChange(
                      withReceivedQuantity(
                        entries,
                        destination.id,
                        destination.quantity,
                        arrives,
                        reasons,
                        newKey,
                      ),
                    );
                  }}
                />
              </div>
            </div>
            {mine.length > 0 ? (
              <p className="text-xs text-muted-foreground" data-testid="adjustment-sum">
                {t("Sent")} {fmt(destination.quantity)}
                {deducted > 0 ? ` − ${fmt(deducted)}` : ""}
                {added > 0 ? ` + ${fmt(added)}` : ""} = {t("arrives")} {fmt(received)} {t("ton")}
              </p>
            ) : null}
            {limited && room != null ? (
              <p
                role="status"
                data-testid="adjustment-cut"
                className="rounded-md border border-amber-300 bg-amber-50 px-2 py-1 text-xs text-amber-900"
              >
                {t(
                  "You entered {asked} ton, but this place has room for {room} ton only, so {kept} ton was kept.",
                  { asked: fmt(limited.asked), room: fmt(room), kept: fmt(limited.kept) },
                )}
              </p>
            ) : null}
            {error ? <p className="text-destructive">{t(error)}</p> : null}
          </div>
        );
      })}
    </div>
  );
}

type SavedRow = {
  id: string;
  destination_place_id: string;
  direction: string;
  reason: string;
  quantity: number;
  status: string;
  base_quantity: number | null;
  received_quantity: number | null;
};

const savedKey = (workflow: string, workflowId: string) =>
  ["transfer-adjustments", workflow, workflowId] as const;

/** The deductions and additions recorded on a finished transfer. */
export function AdjustmentLines({
  rows,
  placeName,
}: {
  rows: Array<{
    id: string;
    direction: string;
    reason: string;
    quantity: number;
    base_quantity?: number | null;
    received_quantity?: number | null;
    destination?: string | null;
  }>;
  placeName?: (row: any) => string | null | undefined;
}) {
  const { t } = useLanguage();
  if (rows.length === 0) return null;
  return (
    <ul className="space-y-1 text-sm" data-testid="adjustment-lines">
      {rows.map((row) => {
        const place = placeName?.(row) ?? row.destination;
        return (
          <li key={row.id}>
            <span className="font-medium">
              {row.direction === "add" ? "+" : "−"} {Number(row.quantity)} {t("ton")}
            </span>{" "}
            · {row.reason}
            {place ? ` · ${place}` : ""}
            {row.base_quantity != null && row.received_quantity != null ? (
              <span className="text-muted-foreground">
                {" "}
                ({t("sent")} {Number(row.base_quantity)} → {t("arrived")}{" "}
                {Number(row.received_quantity)} {t("ton")})
              </span>
            ) : null}
          </li>
        );
      })}
    </ul>
  );
}

/**
 * Deductions and additions on an active batch. What is typed is saved a moment later and
 * stays with the batch until its transfer is completed, when each destination receives
 * what is left. On a finished transfer it lists what was recorded.
 */
export function ActiveTransferAdjustments({
  workflow,
  workflowId,
  sourceTypes,
  destinations,
  done = false,
}: {
  workflow: AdjustmentWorkflow;
  workflowId: string | null | undefined;
  sourceTypes: string[];
  destinations: AdjustmentDestination[];
  done?: boolean;
}) {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const id = workflowId ? String(workflowId) : "";
  const { data: saved } = useQuery({
    queryKey: savedKey(workflow, id),
    enabled: Boolean(id),
    queryFn: async (): Promise<SavedRow[]> => {
      const { data, error } = await supabase
        .from("transfer_adjustments")
        .select(
          "id, destination_place_id, direction, reason, quantity, status, base_quantity, received_quantity",
        )
        .eq("workflow_type", workflow)
        .eq("workflow_id", id)
        .order("created_at");
      if (error) throw error;
      return (data ?? []) as SavedRow[];
    },
  });

  const [entries, setEntries] = useState<AdjustmentEntry[] | null>(null);
  const latest = useRef<AdjustmentEntry[]>([]);
  const dirty = useRef(false);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const sentBy = useRef<Record<string, number>>({});
  sentBy.current = Object.fromEntries(
    destinations.map((destination) => [destination.id, destination.quantity]),
  );
  const roomBy = useRef<Record<string, number | null>>({});
  roomBy.current = Object.fromEntries(
    destinations.map((destination) => [destination.id, destination.room ?? null]),
  );

  // Start from what was saved for this batch, once, unless the operator already typed.
  useEffect(() => {
    if (done || entries !== null || !saved) return;
    const drafts = saved
      .filter((row) => row.status === "draft")
      .map((row) => ({
        key: newKey(),
        destinationId: String(row.destination_place_id),
        direction: (row.direction === "add" ? "add" : "deduct") as AdjustmentDirection,
        reason: row.reason,
        quantity: Number(row.quantity) || 0,
      }));
    latest.current = drafts;
    setEntries(drafts);
  }, [done, entries, saved]);

  // Saves what is on screen for the destinations still chosen; rejects when it cannot be saved.
  const saveNow = useRef<() => Promise<void>>(async () => undefined);
  saveNow.current = async () => {
    if (timer.current) clearTimeout(timer.current);
    timer.current = null;
    if (!dirty.current || !id) return;
    const current = latest.current.filter((entry) => entry.destinationId in sentBy.current);
    for (const [destinationId, sent] of Object.entries(sentBy.current)) {
      const error = adjustmentsError(sent, current, destinationId, roomBy.current[destinationId]);
      if (error) throw new Error(error);
    }
    dirty.current = false;
    const { error } = await supabase.rpc("save_transfer_adjustments", {
      p_workflow: workflow,
      p_workflow_id: id,
      p_rows: adjustmentPayload(current),
    });
    if (error) {
      dirty.current = true;
      throw error;
    }
  };

  useEffect(() => {
    if (done || !id) return;
    const unregister = registerAdjustmentSave(() => saveNow.current());
    return () => {
      unregister();
      void saveNow.current().catch(() => undefined);
    };
  }, [done, id, workflow]);

  // Choosing other destinations changes which entries count, so they are saved again.
  const destinationKey = destinations.map((destination) => destination.id).join(",");
  const firstKey = useRef(destinationKey);
  useEffect(() => {
    if (firstKey.current === destinationKey) return;
    firstKey.current = destinationKey;
    if (latest.current.length > 0) dirty.current = true;
  }, [destinationKey]);

  // A finished transfer may have been completed elsewhere: read what was applied.
  useEffect(() => {
    if (done && id) void queryClient.invalidateQueries({ queryKey: savedKey(workflow, id) });
  }, [done, id, workflow, queryClient]);

  if (!id) return null;
  if (done) {
    const applied = (saved ?? []).filter((row) => row.status === "applied");
    if (applied.length === 0) return null;
    return (
      <div className="rounded-md border border-border bg-background p-3">
        <div className="mb-1 text-sm font-semibold">{t("Deductions and additions")}</div>
        <AdjustmentLines
          rows={applied}
          placeName={(row) =>
            destinations.find((destination) => destination.id === String(row.destination_place_id))
              ?.name
          }
        />
      </div>
    );
  }

  return (
    <TransferAdjustmentsEditor
      sourceTypes={sourceTypes}
      destinations={destinations}
      entries={entries ?? []}
      disabled={entries === null}
      onChange={(next) => {
        latest.current = next;
        dirty.current = true;
        setEntries(next);
        if (timer.current) clearTimeout(timer.current);
        timer.current = setTimeout(() => void saveNow.current().catch(() => undefined), 700);
      }}
    />
  );
}
