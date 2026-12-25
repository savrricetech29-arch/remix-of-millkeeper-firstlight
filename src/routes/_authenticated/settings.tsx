import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { ArrowDown, ArrowUp, Lock, Trash2, X } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { currentUserId } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Button } from "@/components/ui/button";
import { useLanguage } from "@/lib/language";
import { useQuery } from "@tanstack/react-query";
import { useRoles, useSession } from "@/lib/auth";
import { fmtDateTime } from "@/lib/format";
import {
  MAX_TIME_TOLERANCE,
  MISMATCH_KINDS,
  MISMATCH_LABELS,
  STEP_TIME_LABELS,
  timeRulesFromSettings,
  toleranceMinutes,
  type MismatchKind,
} from "@/lib/grain-mismatch";
import { TIME_RULES_QUERY_KEY } from "@/lib/use-done-sequences";
import {
  BADGE_GROUPS,
  BADGE_LIMIT,
  addBadge,
  badgeLabel,
  removeBadge,
  type BadgeGroup,
  type BadgeValue,
} from "@/lib/badge-presets";
import { BADGE_PRESETS_QUERY_KEY, useBadgePresets } from "@/lib/use-badge-presets";
import { Switch } from "@/components/ui/switch";
import { TransferRulesCards } from "@/components/transfer-rules-card";
import { PlacePicksCards } from "@/components/place-picks-card";
import { AdjustmentReasonsCards } from "@/components/adjustment-reasons-card";
import {
  PROCESS_LIMIT,
  PROCESS_NAME_MAX,
  PROCESS_STEPS,
  ROUTE_LIMIT,
  STEP_EQUIPMENT,
  STEP_TIME_MAX,
  stepTime,
  stepTimeText,
  type ProcessStep,
  type StepTime,
  addProcess,
  PROCESS_LOCKED,
  canSwitchOff,
  deleteProcess,
  renameProcess,
  type MillProcess,
} from "@/lib/processes";
import { useProcesses, useProcessUsage } from "@/lib/use-processes";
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

export const Route = createFileRoute("/_authenticated/settings")({
  head: () => ({ meta: [{ title: "Settings — Rice Mill Ops" }] }),
  component: Settings,
});

function Settings() {
  const { t } = useLanguage();
  const presets = useBadgePresets();
  return (
    <div className="mx-auto max-w-3xl">
      <PageHeader
        title="Settings"
        description="Set the mill's processes, allowed destinations and the one-tap badges shown beside entry boxes."
      />
      <ProcessesCard />
      <MismatchAlertsCard />
      <TransferRulesCards />
      <PlacePicksCards />
      <AdjustmentReasonsCards />
      <h2 className="mb-1 mt-8 text-lg font-semibold">{t("Quick badges")}</h2>
      <p className="mb-3 text-sm text-muted-foreground">
        {t("Each box can have up to 4 badges, or none.")}
      </p>
      <div className="grid gap-4">
        {BADGE_GROUPS.map((group) => (
          <BadgeGroupCard key={group.key} group={group} items={presets[group.key]} />
        ))}
      </div>
    </div>
  );
}

const ALERT_COLUMNS = {
  variety: "alert_variety_mismatch",
  process: "alert_process_mismatch",
  process_done: "alert_process_done_mismatch",
} as const satisfies Record<MismatchKind, string>;

const ALERT_HELP: Record<MismatchKind, string> = {
  variety: "The grain coming in is a different variety from the grain inside.",
  process: "The grain coming in is for a different process from the grain inside.",
  process_done:
    "The grain coming in has been dried, boiled or cooked differently from the grain inside.",
};

/** The settings change for one step's time rule, spelled out so the columns stay typed. */
type TimePatch = {
  id: number;
  time_check_dry?: boolean;
  time_check_boil?: boolean;
  time_check_steam?: boolean;
  time_tolerance_dry_min?: number;
  time_tolerance_boil_min?: number;
  time_tolerance_steam_min?: number;
};
/**
 * Mill settings are one row (id 1). A switch changes it in place, and creates it with the
 * defaults when it is missing, as in a copied project. Reports a failure when nothing was saved.
 */
async function saveMillSettings(patch: Record<string, unknown>) {
  const { id: _id, ...changes } = patch;
  const { data, error } = await supabase
    .from("mill_settings")
    .upsert({ id: 1, ...changes } as never, { onConflict: "id" })
    .select("id");
  if (error) throw error;
  if (!data || data.length === 0) throw new Error("mill settings not saved");
}

const TIME_PATCH: Record<
  ProcessStep,
  { on: (on: boolean) => TimePatch; minutes: (minutes: number) => TimePatch }
> = {
  dry: {
    on: (on) => ({ id: 1, time_check_dry: on }),
    minutes: (minutes) => ({ id: 1, time_tolerance_dry_min: minutes }),
  },
  boil: {
    on: (on) => ({ id: 1, time_check_boil: on }),
    minutes: (minutes) => ({ id: 1, time_tolerance_boil_min: minutes }),
  },
  steam: {
    on: (on) => ({ id: 1, time_check_steam: on }),
    minutes: (minutes) => ({ id: 1, time_tolerance_steam_min: minutes }),
  },
};

const TIME_STEPS: ProcessStep[] = ["dry", "boil", "steam"];

/** The allowed difference in minutes; saved when the field is left. */
function ToleranceInput({
  label,
  minutes,
  disabled,
  onSave,
}: {
  label: string;
  minutes: number;
  disabled: boolean;
  onSave: (minutes: number) => void;
}) {
  const [text, setText] = useState(String(minutes));
  function commit() {
    const next = toleranceMinutes(text);
    setText(String(next));
    if (next !== minutes) onSave(next);
  }
  return (
    <Input
      type="number"
      inputMode="numeric"
      min={0}
      max={MAX_TIME_TOLERANCE}
      step={1}
      aria-label={label}
      className="w-24"
      value={text}
      disabled={disabled}
      onChange={(event) => setText(event.target.value)}
      onBlur={commit}
      onKeyDown={(event) => {
        if (event.key === "Enter") event.currentTarget.blur();
      }}
    />
  );
}

/** Which kinds of grain mismatch alert the Owner, and the latest mismatches that were let through. */
function MismatchAlertsCard() {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const { user } = useSession();
  const { data: roles } = useRoles(user);
  const isOwner = (roles ?? []).includes("owner");

  const { data: settings } = useQuery({
    queryKey: ["mill-settings-mismatch-alerts"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("mill_settings")
        .select(
          "alert_variety_mismatch, alert_process_mismatch, alert_process_done_mismatch, time_check_dry, time_check_boil, time_check_steam, time_tolerance_dry_min, time_tolerance_boil_min, time_tolerance_steam_min, first_dry_matters, alert_route_departure",
        )
        .eq("id", 1)
        .maybeSingle();
      if (error) throw error;
      return data;
    },
  });
  const timeRules = timeRulesFromSettings(settings);
  const { data: events = [] } = useQuery({
    queryKey: ["grain-mismatch-events"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("grain_mismatch_events")
        .select(
          "id, created_at, created_by_name, movement, destination_name, kinds, inside, incoming",
        )
        .order("created_at", { ascending: false })
        .limit(10);
      if (error) throw error;
      return data ?? [];
    },
  });

  const save = useMutation({
    mutationFn: async ({ kind, on }: { kind: MismatchKind; on: boolean }) => {
      await saveMillSettings(
        kind === "variety"
          ? { id: 1, alert_variety_mismatch: on }
          : kind === "process"
            ? { id: 1, alert_process_mismatch: on }
            : { id: 1, alert_process_done_mismatch: on },
      );
    },
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["mill-settings-mismatch-alerts"] }),
    onError: () => toast.error(t("The alert setting could not be saved.")),
  });
  const saveTime = useMutation({
    mutationFn: async (
      change: { step: ProcessStep; on: boolean } | { step: ProcessStep; minutes: number },
    ) => {
      const patch =
        "on" in change
          ? TIME_PATCH[change.step].on(change.on)
          : TIME_PATCH[change.step].minutes(change.minutes);
      await saveMillSettings(patch);
    },
    onSuccess: async () => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["mill-settings-mismatch-alerts"] }),
        queryClient.invalidateQueries({ queryKey: TIME_RULES_QUERY_KEY }),
      ]);
      toast.success(t("Time setting saved"));
    },
    onError: () => toast.error(t("The time setting could not be saved.")),
  });

  const { data: routeEvents = [] } = useQuery({
    queryKey: ["route-departure-events"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("route_departure_events")
        .select("id, created_at, created_by_name, next_step, notices")
        .eq("muted", true)
        .order("created_at", { ascending: false })
        .limit(10);
      if (error) throw error;
      return data ?? [];
    },
  });
  const saveRouteAlert = useMutation({
    mutationFn: async (on: boolean) => {
      await saveMillSettings({ id: 1, alert_route_departure: on });
    },
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: ["mill-settings-mismatch-alerts"] });
      toast.success(t("Route alert setting saved"));
    },
    onError: () => toast.error(t("The route alert setting could not be saved.")),
  });

  const saveFirstDry = useMutation({
    mutationFn: async (on: boolean) => {
      await saveMillSettings({ id: 1, first_dry_matters: on });
    },
    onSuccess: async () => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["mill-settings-mismatch-alerts"] }),
        queryClient.invalidateQueries({ queryKey: TIME_RULES_QUERY_KEY }),
      ]);
      toast.success(t("First drying setting saved"));
    },
    onError: () => toast.error(t("The first drying setting could not be saved.")),
  });

  return (
    <Card className="mt-4 p-4">
      <h2 className="text-lg font-semibold">{t("Grain mismatch alerts")}</h2>
      <p className="mt-1 text-sm text-muted-foreground">
        {t(
          "A warning always shows when grain is moved into a container that holds different grain. Choose which kinds also alert the Owner's devices when the operator goes ahead.",
        )}
      </p>
      <div className="mt-3 grid gap-3">
        {MISMATCH_KINDS.map((kind) => (
          <label key={kind} className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-3">
            <span className="min-w-0">
              <span className="block text-sm font-medium">
                {t("Alert on")} {t(MISMATCH_LABELS[kind]).toLowerCase()} {t("mismatch")}
              </span>
              <span className="block text-xs text-muted-foreground">{t(ALERT_HELP[kind])}</span>
            </span>
            <Switch
              checked={settings?.[ALERT_COLUMNS[kind]] ?? true}
              disabled={!isOwner || save.isPending}
              onCheckedChange={(on) => save.mutate({ kind, on })}
            />
          </label>
        ))}
      </div>
      <h3 className="mt-5 text-sm font-semibold">{t("Does the time spent matter?")}</h3>
      <p className="mt-1 text-xs text-muted-foreground">
        {t(
          "Two batches that went through the same steps count as the same process done. Switch a step on to also compare its time, and set how many minutes of difference are allowed. The time is the total of all its runs.",
        )}
      </p>
      <div className="mt-3 grid gap-3">
        {TIME_STEPS.map((step) => {
          const rule = timeRules[step];
          const name = t(STEP_TIME_LABELS[step]);
          return (
            <div key={step} className="grid gap-2 rounded-md border border-border p-3">
              <label className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-3">
                <span className="min-w-0 text-sm font-medium">
                  {name} {t("time matters")}
                </span>
                <Switch
                  aria-label={`${name} ${t("time matters")}`}
                  checked={rule.on}
                  disabled={!isOwner || saveTime.isPending}
                  onCheckedChange={(on) => saveTime.mutate({ step, on })}
                />
              </label>
              {rule.on && (
                <div className="grid grid-cols-[minmax(0,1fr)_auto] items-center gap-3">
                  <span className="min-w-0 text-xs text-muted-foreground">
                    {t("Allowed difference in minutes. A bigger difference shows the warning.")}
                  </span>
                  <ToleranceInput
                    key={rule.minutes}
                    label={`${name} ${t("allowed difference in minutes")}`}
                    minutes={rule.minutes}
                    disabled={!isOwner}
                    onSave={(minutes) => saveTime.mutate({ step, minutes })}
                  />
                </div>
              )}
            </div>
          );
        })}
      </div>
      <h3 className="mt-5 text-sm font-semibold">{t("Does a first drying matter?")}</h3>
      <label className="mt-3 grid grid-cols-[minmax(0,1fr)_auto] items-center gap-3 rounded-md border border-border p-3">
        <span className="min-w-0">
          <span className="block text-sm font-medium">{t("First drying matters")}</span>
          <span className="block text-xs text-muted-foreground">
            {t(
              "Switch off to ignore a drying done at the very start by only one of the two batches: Cooked → Dried → Boiled then counts the same as Dried → Cooked → Dried → Boiled. Any other difference still shows the warning.",
            )}
          </span>
        </span>
        <Switch
          aria-label={t("First drying matters")}
          checked={timeRules.firstDryMatters}
          disabled={!isOwner || saveFirstDry.isPending}
          onCheckedChange={(on) => saveFirstDry.mutate(on)}
        />
      </label>
      <h3 className="mt-5 text-sm font-semibold">{t("Planned route warnings")}</h3>
      <label className="mt-3 grid grid-cols-[minmax(0,1fr)_auto] items-center gap-3 rounded-md border border-border p-3">
        <span className="min-w-0">
          <span className="block text-sm font-medium">
            {t("Alert when route warnings are turned off")}
          </span>
          <span className="block text-xs text-muted-foreground">
            {t(
              'When someone goes past a planned route warning with "Issue & don\'t warn again for this batch", that batch shows no more route warnings and the Owner is alerted.',
            )}
          </span>
        </span>
        <Switch
          aria-label={t("Alert when route warnings are turned off")}
          checked={settings?.alert_route_departure ?? true}
          disabled={!isOwner || saveRouteAlert.isPending}
          onCheckedChange={(on) => saveRouteAlert.mutate(on)}
        />
      </label>
      {!isOwner && (
        <p className="mt-3 text-xs text-muted-foreground">
          {t("Only the Owner can change these alerts.")}
        </p>
      )}
      <h3 className="mt-5 text-sm font-semibold">{t("Latest route warnings turned off")}</h3>
      {routeEvents.length === 0 ? (
        <p className="mt-1 text-sm text-muted-foreground">{t("None recorded yet.")}</p>
      ) : (
        <ul className="mt-2 grid gap-2 text-sm">
          {routeEvents.map((event) => (
            <li key={event.id} className="rounded-md border border-border p-2">
              <div className="text-xs text-muted-foreground">
                {event.created_by_name || t("Staff")} · {fmtDateTime(event.created_at)}
              </div>
              <div className="mt-1 text-xs">{event.notices.join(" ")}</div>
            </li>
          ))}
        </ul>
      )}
      <h3 className="mt-5 text-sm font-semibold">{t("Latest mismatches let through")}</h3>
      {events.length === 0 ? (
        <p className="mt-1 text-sm text-muted-foreground">{t("None recorded yet.")}</p>
      ) : (
        <ul className="mt-2 grid gap-2 text-sm">
          {events.map((event) => (
            <li key={event.id} className="rounded-md border border-border p-2">
              <div className="font-medium">
                {event.destination_name} · {event.movement}
              </div>
              <div className="text-xs text-muted-foreground">
                {event.created_by_name || t("Staff")} · {fmtDateTime(event.created_at)} ·{" "}
                {event.kinds
                  .map((kind) => MISMATCH_LABELS[kind as MismatchKind] ?? kind)
                  .join(", ")}
              </div>
              <div className="mt-1 text-xs">
                <span className="text-muted-foreground">{t("Already inside")}:</span>{" "}
                {event.inside.join("; ")}
              </div>
              <div className="text-xs">
                <span className="text-muted-foreground">{t("Coming in")}:</span>{" "}
                {event.incoming.join("; ")}
              </div>
            </li>
          ))}
        </ul>
      )}
    </Card>
  );
}

function BadgeGroupCard({ group, items }: { group: BadgeGroup; items: BadgeValue[] }) {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const [draft, setDraft] = useState("");
  const [error, setError] = useState<string | null>(null);
  const full = items.length >= BADGE_LIMIT;
  const isDefault =
    items.length === group.defaults.length &&
    group.defaults.every((value, index) => items[index] === value);

  const save = useMutation({
    mutationFn: async (next: BadgeValue[] | null) => {
      if (next === null) {
        const { error: failure } = await supabase
          .from("badge_presets")
          .delete()
          .eq("preset_key", group.key);
        if (failure) throw failure;
        return;
      }
      const userId = await currentUserId();
      const { data: saved, error: failure } = await supabase
        .from("badge_presets")
        .upsert({
          preset_key: group.key,
          items: next,
          updated_by: userId,
          updated_at: new Date().toISOString(),
        })
        .select("preset_key");
      if (failure) throw failure;
      if (!saved || saved.length === 0) throw new Error("not saved");
    },
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: BADGE_PRESETS_QUERY_KEY });
      toast.success(t("Badges saved"));
    },
    onError: () =>
      toast.error(t("Could not save the badges. Check that you have the Settings tab.")),
  });

  function add() {
    const result = addBadge(group.key, items, draft);
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setError(null);
    setDraft("");
    save.mutate(result.items);
  }

  return (
    <Card className="p-4">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0">
          <h3 className="font-semibold">{t(group.title)}</h3>
          <p className="text-sm text-muted-foreground">
            {t("Shown in")}: {t(group.where)}
          </p>
        </div>
        <span className="shrink-0 text-sm tabular-nums text-muted-foreground">
          {items.length} / {BADGE_LIMIT}
        </span>
      </div>

      <ul className="mt-3 flex flex-wrap gap-2" aria-label={t(group.title)}>
        {items.map((value) => {
          const label = badgeLabel(group.key, value);
          return (
            <li
              key={String(value)}
              className="flex items-center rounded-full border border-border bg-muted pl-3 text-sm font-semibold"
            >
              {label}
              <button
                type="button"
                aria-label={`${t("Remove")} ${label}`}
                disabled={save.isPending}
                onClick={() => save.mutate(removeBadge(items, value))}
                className="ml-1 grid h-10 w-10 place-items-center rounded-full text-muted-foreground hover:bg-background hover:text-destructive disabled:opacity-50"
              >
                <X className="h-4 w-4" />
              </button>
            </li>
          );
        })}
        {items.length === 0 && (
          <li className="text-sm text-muted-foreground">
            {t("No badges — the box is filled by typing only.")}
          </li>
        )}
      </ul>

      <form
        className="mt-3 grid grid-cols-[minmax(0,1fr)_auto] gap-2"
        onSubmit={(event) => {
          event.preventDefault();
          add();
        }}
      >
        <Input
          aria-label={`${t("New badge")}: ${t(group.title)}`}
          type={group.kind === "text" ? "text" : "number"}
          step="0.01"
          value={draft}
          disabled={full || save.isPending}
          placeholder={full ? t("Remove one to add another") : t("New badge")}
          onChange={(event) => {
            setDraft(event.target.value);
            setError(null);
          }}
        />
        <Button
          type="submit"
          className="thumb-bar"
          disabled={full || save.isPending || !draft.trim()}
        >
          {t("Add")}
        </Button>
      </form>
      {error && (
        <p className="mt-2 text-sm text-destructive" role="alert">
          {t(error)}
        </p>
      )}

      <Button
        type="button"
        variant="ghost"
        size="sm"
        className="mt-2 px-2"
        disabled={isDefault || save.isPending}
        onClick={() => {
          setError(null);
          save.mutate(null);
        }}
      >
        {t("Reset to defaults")} (
        {group.defaults.map((value) => badgeLabel(group.key, value)).join(", ")})
      </Button>
    </Card>
  );
}

type ProcessChange = {
  name?: string;
  aliases?: string[];
  is_active?: boolean;
  sort_order?: number;
  route?: ProcessStep[];
  route_times?: Array<StepTime | null>;
  first_dry_optional?: boolean;
};

/**
 * The planned time and allowed difference for one step of a route, both optional and
 * saved together when the row is left or Enter is pressed. An empty time means the step has no planned time.
 */
function StepTimeRow({
  label,
  name,
  time,
  disabled,
  onSave,
}: {
  label: string;
  name: string;
  time: StepTime | null;
  disabled: boolean;
  onSave: (time: StepTime | null) => void;
}) {
  const { t } = useLanguage();
  const [minutes, setMinutes] = useState(time ? String(time.minutes) : "");
  const [tolerance, setTolerance] = useState(time ? String(time.tolerance) : "");
  const savedMinutes = time?.minutes ?? null;
  const savedTolerance = time?.tolerance ?? null;
  // Follow the saved time when it changes, such as after a step is removed.
  useEffect(() => {
    setMinutes(savedMinutes === null ? "" : String(savedMinutes));
    setTolerance(savedTolerance === null ? "" : String(savedTolerance));
  }, [savedMinutes, savedTolerance]);
  function commit() {
    const next = stepTime(minutes, tolerance);
    setMinutes(next ? String(next.minutes) : "");
    setTolerance(next ? String(next.tolerance) : "");
    if (
      (next?.minutes ?? null) !== (time?.minutes ?? null) ||
      (next?.tolerance ?? null) !== (time?.tolerance ?? null)
    )
      onSave(next);
  }
  const field = {
    type: "number" as const,
    inputMode: "numeric" as const,
    step: 1,
    max: STEP_TIME_MAX,
    className: "w-24",
    onKeyDown: (event: React.KeyboardEvent<HTMLInputElement>) => {
      if (event.key === "Enter") commit();
    },
  };
  return (
    <li
      className="flex flex-wrap items-center gap-x-2 gap-y-1"
      // Saved when both fields are left, so the time and its difference go together.
      onBlur={(event) => {
        if (!event.currentTarget.contains(event.relatedTarget)) commit();
      }}
    >
      <span className="w-28 shrink-0 font-medium">{label}</span>
      <Input
        {...field}
        min={1}
        aria-label={`${t("Planned minutes")}: ${name}`}
        placeholder={t("No time")}
        value={minutes}
        disabled={disabled}
        onChange={(event) => setMinutes(event.target.value)}
      />
      <span className="text-muted-foreground">{t("min, give or take")}</span>
      <Input
        {...field}
        min={0}
        aria-label={`${t("Allowed difference in minutes")}: ${name}`}
        placeholder="0"
        value={tolerance}
        disabled={disabled || !minutes.trim()}
        onChange={(event) => setTolerance(event.target.value)}
      />
      <span className="text-muted-foreground">{t("min")}</span>
    </li>
  );
}

function ProcessesCard() {
  const { t } = useLanguage();
  const queryClient = useQueryClient();
  const { processes } = useProcesses();
  const usage = useProcessUsage();
  const [draft, setDraft] = useState("");
  const [error, setError] = useState<string | null>(null);
  const full = processes.length >= PROCESS_LIMIT;

  const save = useMutation({
    mutationFn: async (
      action:
        | { kind: "add"; process: MillProcess }
        | { kind: "change"; changes: Array<{ key: string; change: ProcessChange }> }
        | { kind: "delete"; key: string },
    ) => {
      // Until the mill has saved a list of its own, the screen shows the built-in one.
      // Save that list first, so the change has something to apply to and the other
      // processes stay.
      const { data: stored, error: readFailure } = await supabase
        .from("mill_processes")
        .select("process_key");
      if (readFailure) throw readFailure;
      if ((stored ?? []).length === 0) {
        const { error: seedFailure } = await supabase.from("mill_processes").insert(
          processes.map((process) => ({
            process_key: process.key,
            name: process.name,
            sort_order: process.sortOrder,
            is_active: process.active,
            aliases: process.aliases,
            route: process.route,
            route_times: process.routeTimes,
            first_dry_optional: process.firstDryOptional,
          })),
        );
        if (seedFailure) throw seedFailure;
      }
      if (action.kind === "delete") {
        const { data: removed, error: failure } = await supabase
          .from("mill_processes")
          .delete()
          .eq("process_key", action.key)
          .select("process_key");
        if (failure) throw failure;
        if (!removed || removed.length === 0) throw new Error("not saved");
        return;
      }
      const userId = await currentUserId();
      const updated_by = userId;
      if (action.kind === "add") {
        const { data: saved, error: failure } = await supabase
          .from("mill_processes")
          .insert({
            process_key: action.process.key,
            name: action.process.name,
            sort_order: action.process.sortOrder,
            updated_by,
          })
          .select("process_key");
        if (failure) throw failure;
        if (!saved || saved.length === 0) throw new Error("not saved");
        return;
      }
      for (const { key, change } of action.changes) {
        const { data: saved, error: failure } = await supabase
          .from("mill_processes")
          .update({ ...change, updated_by, updated_at: new Date().toISOString() })
          .eq("process_key", key)
          .select("process_key");
        if (failure) throw failure;
        if (!saved || saved.length === 0) throw new Error("not saved");
      }
    },
    onSuccess: async () => {
      // Every screen names and groups paddy by process, so refresh them all.
      await queryClient.invalidateQueries();
      toast.success(t("Processes saved"));
    },
    onError: async (failure: { code?: string }) => {
      // The database refuses a rename or delete once a record carries the process.
      if (failure?.code === "23514" || failure?.code === "23503") {
        await queryClient.invalidateQueries();
        toast.error(t(PROCESS_LOCKED));
        return;
      }
      toast.error(t("Could not save the processes. Check that you have the Settings tab."));
    },
  });

  function add() {
    const result = addProcess(processes, draft);
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setError(null);
    setDraft("");
    save.mutate({ kind: "add", process: result.process });
  }

  function move(index: number, by: -1 | 1) {
    const a = processes[index];
    const b = processes[index + by];
    if (!a || !b) return;
    save.mutate({
      kind: "change",
      changes: [
        { key: a.key, change: { sort_order: b.sortOrder } },
        { key: b.key, change: { sort_order: a.sortOrder } },
      ],
    });
  }

  return (
    <section aria-labelledby="processes-heading">
      <h2 id="processes-heading" className="mb-1 text-lg font-semibold">
        {t("Processes")}
      </h2>
      <p className="mb-3 text-sm text-muted-foreground">
        {t(
          "The kinds of rice your mill makes. These names and this order are used in every process list and tab. Once anything is recorded against a process its name is fixed and it cannot be deleted; switching it off hides it from new entries while its records stay visible everywhere. A planned route, its times and the first drying are all optional: they only show a notice and never stop a batch.",
        )}
      </p>
      <Card className="p-4">
        <ul className="grid gap-3">
          {processes.map((process, index) => (
            <ProcessRow
              key={process.key}
              process={process}
              processes={processes}
              records={usage ? (usage[process.key] ?? 0) : null}
              onDelete={() => save.mutate({ kind: "delete", key: process.key })}
              busy={save.isPending}
              canMoveUp={index > 0}
              canMoveDown={index < processes.length - 1}
              onMove={(by) => move(index, by)}
              onChange={(change) =>
                save.mutate({ kind: "change", changes: [{ key: process.key, change }] })
              }
            />
          ))}
        </ul>

        <form
          className="mt-4 grid gap-2 border-t border-border pt-4"
          onSubmit={(event) => {
            event.preventDefault();
            add();
          }}
        >
          <div className="grid grid-cols-[minmax(0,1fr)_auto] gap-2">
            <Input
              aria-label={t("New process name")}
              value={draft}
              maxLength={PROCESS_NAME_MAX}
              disabled={full || save.isPending}
              placeholder={full ? t("Only 12 processes fit") : t("New process name")}
              onChange={(event) => {
                setDraft(event.target.value);
                setError(null);
              }}
            />
            <Button
              type="submit"
              className="thumb-bar"
              disabled={full || save.isPending || !draft.trim()}
            >
              {t("Add")}
            </Button>
          </div>
          {error && (
            <p className="text-sm text-destructive" role="alert">
              {t(error)}
            </p>
          )}
        </form>
      </Card>
    </section>
  );
}

function ProcessRow({
  process,
  processes,
  records,
  onDelete,
  busy,
  canMoveUp,
  canMoveDown,
  onMove,
  onChange,
}: {
  process: MillProcess;
  processes: MillProcess[];
  /** Records carrying this process; null while the count is loading. */
  records: number | null;
  onDelete: () => void;
  busy: boolean;
  canMoveUp: boolean;
  canMoveDown: boolean;
  onMove: (by: -1 | 1) => void;
  onChange: (change: ProcessChange) => void;
}) {
  const { t } = useLanguage();
  const [name, setName] = useState(process.name);
  const [error, setError] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const locked = records === null || records > 0;
  const changed = !locked && name.trim() !== process.name;
  const removable = records !== null && deleteProcess(processes, process.key, records);

  function rename() {
    const result = renameProcess(processes, process.key, name, records ?? 1);
    if (!result.ok) {
      setError(result.error);
      return;
    }
    setError(null);
    setName(result.process.name);
    onChange({ name: result.process.name, aliases: result.process.aliases });
  }

  return (
    <li className="rounded-lg border border-border p-3">
      <form
        className="grid grid-cols-[minmax(0,1fr)_auto] gap-2"
        onSubmit={(event) => {
          event.preventDefault();
          if (changed) rename();
        }}
      >
        <Input
          aria-label={`${t("Process name")}: ${process.name}`}
          value={locked ? process.name : name}
          maxLength={PROCESS_NAME_MAX}
          disabled={busy}
          readOnly={locked}
          className={process.active ? "font-semibold" : "font-semibold text-muted-foreground"}
          onChange={(event) => {
            setName(event.target.value);
            setError(null);
          }}
        />
        <div className="flex shrink-0 items-center gap-1">
          {changed && (
            <Button type="submit" size="sm" disabled={busy || !name.trim()}>
              {t("Save")}
            </Button>
          )}
          <Button
            type="button"
            variant="ghost"
            size="icon"
            aria-label={`${t("Move up")}: ${process.name}`}
            disabled={busy || !canMoveUp}
            onClick={() => onMove(-1)}
          >
            <ArrowUp className="h-4 w-4" />
          </Button>
          <Button
            type="button"
            variant="ghost"
            size="icon"
            aria-label={`${t("Move down")}: ${process.name}`}
            disabled={busy || !canMoveDown}
            onClick={() => onMove(1)}
          >
            <ArrowDown className="h-4 w-4" />
          </Button>
        </div>
      </form>
      {error && (
        <p className="mt-2 text-sm text-destructive" role="alert">
          {t(error)}
        </p>
      )}
      {records !== null && records > 0 && (
        <p className="mt-2 flex items-start gap-1.5 text-sm text-muted-foreground">
          <Lock className="mt-0.5 h-3.5 w-3.5 shrink-0" aria-hidden="true" />
          <span>
            {records} {t(records === 1 ? "record uses this process." : "records use this process.")}{" "}
            {t("Its name is fixed and it cannot be deleted. Switch it off to stop new entries.")}
          </span>
        </p>
      )}
      {records === 0 && (
        <p className="mt-2 text-sm text-muted-foreground">
          {t("Nothing is recorded against this process yet, so it can be renamed or deleted.")}
        </p>
      )}
      <div className="mt-3 flex flex-wrap items-center justify-between gap-x-6 gap-y-2 text-sm">
        <label className="flex items-center gap-2">
          <Switch
            aria-label={`${t("In use")}: ${process.name}`}
            checked={process.active}
            disabled={busy || (process.active && !canSwitchOff(processes, process.key))}
            onCheckedChange={(checked) => onChange({ is_active: checked })}
          />
          {t("In use")}
        </label>
        {removable && removable.ok && (
          <Button
            type="button"
            variant="ghost"
            size="sm"
            className="text-destructive hover:text-destructive"
            aria-label={`${t("Delete")}: ${process.name}`}
            disabled={busy}
            onClick={() => setConfirmDelete(true)}
          >
            <Trash2 className="mr-1 h-4 w-4" />
            {t("Delete")}
          </Button>
        )}
        {removable && !removable.ok && records === 0 && (
          <span className="text-muted-foreground">{t(removable.error)}</span>
        )}
      </div>
      <AlertDialog open={confirmDelete} onOpenChange={setConfirmDelete}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>
              {t("Delete")} {process.name}?
            </AlertDialogTitle>
            <AlertDialogDescription>
              {t("Nothing is recorded against this process. It will be removed from every list.")}
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>{t("Cancel")}</AlertDialogCancel>
            <AlertDialogAction
              onClick={() => {
                setConfirmDelete(false);
                onDelete();
              }}
            >
              {t("Delete")}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
      <div className="mt-3 border-t border-border pt-3 text-sm">
        <div className="font-medium">
          {t("Planned route")}{" "}
          <span className="font-normal text-muted-foreground">({t("optional")})</span>
        </div>
        <p className="text-muted-foreground">
          {process.route.length === 0
            ? t("No route set. Batches of this process go anywhere without a notice.")
            : t("Going off this route shows a notice. The batch can still go ahead.")}
        </p>
        {process.route.length > 0 && (
          <ol
            className="mt-2 flex flex-wrap items-center gap-1.5"
            aria-label={`${t("Planned route")}: ${process.name}`}
          >
            {process.route.map((step, index) => (
              <li
                key={`${step}-${index}`}
                className="flex items-center gap-1 rounded-full border border-border bg-muted py-0.5 pl-2.5 pr-1"
              >
                <span>
                  {index + 1}. {t(STEP_EQUIPMENT[step])}
                  {process.routeTimes[index]
                    ? ` (${stepTimeText(process.routeTimes[index] as StepTime)})`
                    : ""}
                </span>
                <button
                  type="button"
                  className="rounded-full p-0.5 text-muted-foreground hover:text-foreground disabled:opacity-50"
                  aria-label={`${t("Remove step")} ${index + 1}: ${process.name}`}
                  disabled={busy}
                  onClick={() =>
                    onChange({
                      route: process.route.filter((_, at) => at !== index),
                      route_times: process.routeTimes.filter((_, at) => at !== index),
                    })
                  }
                >
                  <X className="h-3.5 w-3.5" />
                </button>
              </li>
            ))}
          </ol>
        )}
        <div className="mt-2 flex flex-wrap items-center gap-2">
          {PROCESS_STEPS.map((step) => (
            <Button
              key={step}
              type="button"
              variant="outline"
              size="sm"
              aria-label={`${t("Add step")} ${t(STEP_EQUIPMENT[step])}: ${process.name}`}
              disabled={busy || process.route.length >= ROUTE_LIMIT}
              onClick={() =>
                onChange({
                  route: [...process.route, step],
                  route_times: [...process.routeTimes, null],
                })
              }
            >
              + {t(STEP_EQUIPMENT[step])}
            </Button>
          ))}
          {process.route.length > 0 && (
            <Button
              type="button"
              variant="ghost"
              size="sm"
              aria-label={`${t("Clear route")}: ${process.name}`}
              disabled={busy}
              onClick={() => onChange({ route: [], route_times: [] })}
            >
              {t("Clear route")}
            </Button>
          )}
        </div>
        {process.route.length > 0 && (
          <>
            <div className="mt-4 font-medium">
              {t("Time for each step")}{" "}
              <span className="font-normal text-muted-foreground">({t("optional")})</span>
            </div>
            <p className="text-muted-foreground">
              {t(
                "Leave the time empty for a step that has none. A step that ran shorter or longer than its time by more than the allowed difference shows a notice.",
              )}
            </p>
            <ol
              className="mt-2 grid gap-2"
              aria-label={`${t("Time for each step")}: ${process.name}`}
            >
              {process.route.map((step, index) => {
                const time = process.routeTimes[index] ?? null;
                return (
                  <StepTimeRow
                    key={`${step}-${index}`}
                    label={`${index + 1}. ${t(STEP_EQUIPMENT[step])}`}
                    name={`${t("step")} ${index + 1}, ${process.name}`}
                    time={time}
                    disabled={busy}
                    onSave={(next) =>
                      onChange({
                        route_times: process.route.map((_, at) =>
                          at === index ? next : (process.routeTimes[at] ?? null),
                        ),
                      })
                    }
                  />
                );
              })}
            </ol>
            <label className="mt-4 flex items-start gap-2">
              <Switch
                className="mt-0.5"
                aria-label={`${t("A drying before the route is optional")}: ${process.name}`}
                checked={process.firstDryOptional && process.route[0] !== "dry"}
                disabled={busy || process.route[0] === "dry"}
                onCheckedChange={(checked) => onChange({ first_dry_optional: checked })}
              />
              <span>
                <span className="font-medium">{t("A drying before the route is optional")}</span>
                <span className="block text-muted-foreground">
                  {process.route[0] === "dry"
                    ? t("This route already starts with the Dryer.")
                    : t(
                        "When on, drying the paddy before the route starts shows no notice and is not counted as one of the route's steps.",
                      )}
                </span>
              </span>
            </label>
          </>
        )}
      </div>
    </li>
  );
}
