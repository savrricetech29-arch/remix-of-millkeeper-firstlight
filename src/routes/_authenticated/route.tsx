import { loadedRows } from "@/lib/loaded-rows";
import {
  createFileRoute,
  Outlet,
  redirect,
  useNavigate,
  useRouterState,
} from "@tanstack/react-router";
import { useEffect, useRef, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { toast } from "sonner";
import { SidebarProvider, SidebarTrigger, SidebarInset } from "@/components/ui/sidebar";
import { AppSidebar } from "@/components/app-sidebar";
import { supabase } from "@/lib/db";
import { useSession, useRoles, useTabPermissions } from "@/lib/auth";
import {
  APP_TAB_PATHS,
  getRequiredTabsForRoute,
  OWNER_ONLY_TAB_PATHS,
  type AppTabPath,
} from "@/lib/tab-access";
import { enablePushNotifications } from "@/lib/push-notifications";
import { useLanguage } from "@/lib/language";
import { LanguageSwitcher } from "@/components/language-switcher";
import { useProcesses } from "@/lib/use-processes";

export const Route = createFileRoute("/_authenticated")({
  ssr: false,
  beforeLoad: async () => {
    const { data, error } = await supabase.auth.getUser();
    if (error || !data.user) throw redirect({ to: "/auth" });
    return { user: data.user };
  },
  component: AuthedLayout,
});

function AuthedLayout() {
  const { t } = useLanguage();
  const { user, loading: sessionLoading } = useSession();
  const navigate = useNavigate();
  const pathname = useRouterState({ select: (router) => router.location.pathname });
  const rolesQuery = useRoles(user);
  const roles = rolesQuery.data ?? [];
  const tabsQuery = useTabPermissions(user, rolesQuery.data);
  const allowedAccess = tabsQuery.data ?? [];
  const allowedTabs = allowedAccess.filter((permission): permission is AppTabPath =>
    APP_TAB_PATHS.includes(permission as AppTabPath),
  );
  const isOwner = roles.includes("owner");
  const requiredTabs = getRequiredTabsForRoute(pathname);
  const routeAllowed =
    requiredTabs.length > 0 &&
    requiredTabs.some(
      (path) => allowedTabs.includes(path) && (isOwner || !OWNER_ONLY_TAB_PATHS.includes(path)),
    );
  const usableTabs = allowedTabs.filter((path) => isOwner || !OWNER_ONLY_TAB_PATHS.includes(path));
  const fallbackPath = usableTabs[0];
  const [pushEnabled, setPushEnabled] = useState(false);
  // Screens name and group paddy by the processes set in Settings, so wait for the list.
  const { loaded: processesLoaded } = useProcesses();

  useEffect(() => {
    if (
      user &&
      !sessionLoading &&
      !rolesQuery.isLoading &&
      !tabsQuery.isLoading &&
      !rolesQuery.isError &&
      !tabsQuery.isError &&
      usableTabs.length > 0 &&
      !routeAllowed &&
      fallbackPath
    ) {
      void navigate({ to: fallbackPath as any, replace: true });
    }
  }, [
    fallbackPath,
    navigate,
    rolesQuery.isError,
    rolesQuery.isLoading,
    routeAllowed,
    sessionLoading,
    tabsQuery.isError,
    tabsQuery.isLoading,
    usableTabs.length,
    user,
  ]);

  if (rolesQuery.isError || tabsQuery.isError) {
    return (
      <p className="p-6 text-sm text-destructive">
        {t("Unable to verify your role or tab access. Refresh or contact the Owner.")}
      </p>
    );
  }
  if (sessionLoading || !user || rolesQuery.isLoading || tabsQuery.isLoading || !processesLoaded) {
    return <p className="p-6 text-sm text-muted-foreground">{t("Verifying your access…")}</p>;
  }
  if (usableTabs.length === 0) {
    return (
      <p className="p-6 text-sm text-destructive">
        {t("No tabs are assigned to your account. Contact the Owner.")}
      </p>
    );
  }
  if (!routeAllowed) {
    return (
      <p className="p-6 text-sm text-muted-foreground">{t("Redirecting to an allowed tab…")}</p>
    );
  }

  return (
    <SidebarProvider>
      <GlobalProcessAlarm />
      <div className="flex min-h-screen w-full bg-background">
        <AppSidebar roles={roles} allowedTabs={allowedTabs} />
        <SidebarInset className="flex-1 min-w-0">
          <header className="sticky top-0 z-10 flex h-14 items-center gap-3 border-b border-border bg-background/80 backdrop-blur px-4">
            <SidebarTrigger />
            <div className="flex-1" />
            <button
              type="button"
              className="text-xs font-medium text-muted-foreground hover:text-foreground"
              onClick={async () => {
                try {
                  await enablePushNotifications();
                  setPushEnabled(true);
                  toast.success(t("Alarm notifications enabled"));
                } catch (error: any) {
                  toast.error(error?.message || t("Could not enable alarm notifications"));
                }
              }}
              disabled={pushEnabled}
            >
              {pushEnabled ? t("ALARMS ENABLED") : t("ENABLE ALARM NOTIFICATIONS")}
            </button>
            <LanguageSwitcher />
            <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground truncate">
              {user?.email}
            </div>
          </header>
          <div className="flex-1 p-4 sm:p-6 lg:p-8">
            <Outlet />
          </div>
        </SidebarInset>
      </div>
    </SidebarProvider>
  );
}

function GlobalProcessAlarm() {
  const audioContext = useRef<AudioContext | null>(null);
  const alarms = useRef(
    new Map<string, { context: AudioContext; oscillators: OscillatorNode[]; intervalId: number }>(),
  );
  const notified = useRef(new Set<string>());
  const { data: dryerRuns = [] } = useQuery({
    queryKey: ["global-dryer-runs"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("dryer_runs")
          .select("id, dryer_id, started_at, ended_at, target_duration_seconds"),
        "route",
      ),
    refetchInterval: 15000,
  });
  const { data: cookerOperations = [] } = useQuery({
    queryKey: ["global-cooker-runs"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("cooker_operations")
          .select("id, cooker_runs(id, started_at, ended_at, target_duration_seconds)")
          .eq("status", "cooking"),
        "route",
      ),
    refetchInterval: 15000,
  });

  useEffect(() => {
    const unlockAudio = () => {
      if (!window.AudioContext) return;
      audioContext.current ??= new window.AudioContext();
      void audioContext.current.resume();
    };
    window.addEventListener("pointerdown", unlockAudio, { passive: true });
    window.addEventListener("keydown", unlockAudio);
    return () => {
      window.removeEventListener("pointerdown", unlockAudio);
      window.removeEventListener("keydown", unlockAudio);
    };
  }, []);

  useEffect(() => {
    const activeRuns = [
      ...(dryerRuns as any[])
        .filter((run) => !run.ended_at)
        .map((run) => ({
          id: `dryer-${run.id}`,
          startedAt: run.started_at,
          targetSeconds: run.target_duration_seconds,
        })),
      ...(cookerOperations as any[]).flatMap((operation) =>
        (operation.cooker_runs ?? [])
          .filter((run: any) => !run.ended_at)
          .map((run: any) => ({
            id: `cooker-${run.id}`,
            startedAt: run.started_at,
            targetSeconds: run.target_duration_seconds,
          })),
      ),
    ];

    const stop = (id: string) => {
      const alarm = alarms.current.get(id);
      if (!alarm) return;
      window.clearInterval(alarm.intervalId);
      alarm.oscillators.forEach((oscillator) => {
        try {
          oscillator.stop();
        } catch {
          // The oscillator may already have finished.
        }
      });
      alarms.current.delete(id);
    };

    const ring = (id: string) => {
      if (!window.AudioContext || alarms.current.has(id)) return;
      audioContext.current ??= new window.AudioContext();
      const context = audioContext.current;
      const gain = context.createGain();
      gain.gain.value = 0.18;
      gain.connect(context.destination);
      const alarm = { context, oscillators: [] as OscillatorNode[], intervalId: 0 };
      alarms.current.set(id, alarm);
      const play = () => {
        [880, 660, 880].forEach((frequency, index) => {
          const oscillator = context.createOscillator();
          oscillator.type = "square";
          oscillator.frequency.value = frequency;
          oscillator.connect(gain);
          const startAt = context.currentTime + index * 0.4;
          oscillator.start(startAt);
          oscillator.stop(startAt + 0.35);
          alarm.oscillators.push(oscillator);
        });
      };
      void context.resume();
      play();
      alarm.intervalId = window.setInterval(play, 1200);
    };

    const checkTargets = () => {
      const activeIds = new Set(activeRuns.map((run) => run.id));
      for (const id of alarms.current.keys()) {
        if (!activeIds.has(id)) stop(id);
      }
      activeRuns.forEach((run) => {
        const elapsed = (Date.now() - new Date(run.startedAt).getTime()) / 1000;
        const target = Number(run.targetSeconds);
        if (
          Number.isFinite(target) &&
          target > 0 &&
          elapsed >= target &&
          !notified.current.has(run.id)
        ) {
          notified.current.add(run.id);
          ring(run.id);
        }
      });
    };

    checkTargets();
    const timerId = window.setInterval(checkTargets, 1000);
    return () => window.clearInterval(timerId);
  }, [cookerOperations, dryerRuns]);

  useEffect(
    () => () => {
      for (const alarm of alarms.current.values()) {
        window.clearInterval(alarm.intervalId);
        alarm.oscillators.forEach((oscillator) => {
          try {
            oscillator.stop();
          } catch {
            // The oscillator may already have finished.
          }
        });
      }
      alarms.current.clear();
      void audioContext.current?.close();
      audioContext.current = null;
    },
    [],
  );

  return null;
}
