import { useRef, useState, type ReactNode } from "react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { RouteNotice } from "@/components/route-notice";
import { useLanguage } from "@/lib/language";
import type { RouteSource } from "@/lib/route-check";
import { unloadRouteSources, type UnloadRouteMove } from "@/lib/route-departure";
import { useRouteNotices } from "@/lib/use-route-notices";
import { routeMuteNote } from "@/lib/owner-alerts";
import { useOwnerAlerts } from "@/lib/use-owner-alerts";

type Choice = "go" | "mute" | null;

/**
 * The planned-route heads-up for an unload that sends grain straight into another machine.
 * `messages` are shown beside the START UNLOAD button, and `run(start)` asks once more
 * before starting when there are any. It never refuses the unload: the operator can always
 * go ahead. `start` is handed `done`, to call once the unload has really started, so that
 * turning the warnings off is only recorded for an unload that happened.
 */
export function useUnloadRouteGuard(moves: UnloadRouteMove<RouteSource>[]) {
  const { t } = useLanguage();
  const ownerAlerts = useOwnerAlerts();
  const dry = useRouteNotices(unloadRouteSources(moves, "dry"), "dry");
  const boil = useRouteNotices(unloadRouteSources(moves, "boil"), "boil");
  const steam = useRouteNotices(unloadRouteSources(moves, "steam"), "steam");
  const checks = [dry, boil, steam];
  const messages = [...new Set(checks.flatMap((check) => check.messages))];
  const canMute = checks.some((check) => check.canMute);
  const [ask, setAsk] = useState<{ resolve: (choice: Choice) => void } | null>(null);

  // Taken the moment START UNLOAD is tapped: a second tap waits for the first to finish.
  const busy = useRef(false);

  const run = async (start: (done: () => void) => unknown) => {
    if (busy.current) return;
    busy.current = true;
    try {
      let mute = false;
      if (messages.length > 0) {
        const choice = await new Promise<Choice>((resolve) => setAsk({ resolve }));
        setAsk(null);
        if (!choice) return;
        mute = choice === "mute";
      }
      return await start(() => {
        if (mute) for (const check of checks) if (check.canMute) check.mute();
      });
    } finally {
      busy.current = false;
    }
  };

  const notice: ReactNode = messages.length > 0 ? <RouteNotice messages={messages} /> : null;

  const dialog: ReactNode = (
    <Dialog open={ask !== null} onOpenChange={(open) => !open && ask?.resolve(null)}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>{t("Start this unload?")}</DialogTitle>
        </DialogHeader>
        <RouteNotice messages={messages} />
        <DialogFooter>
          <Button variant="outline" onClick={() => ask?.resolve(null)}>
            {t("Cancel")}
          </Button>
          <Button className="thumb-bar" onClick={() => ask?.resolve("go")}>
            {t("Unload anyway")}
          </Button>
          {canMute && (
            <Button variant="secondary" onClick={() => ask?.resolve("mute")}>
              {t("Unload & don't warn again for this batch")}
            </Button>
          )}
        </DialogFooter>
        {canMute && (
          <p className="text-xs text-muted-foreground">{t(routeMuteNote(ownerAlerts))}</p>
        )}
      </DialogContent>
    </Dialog>
  );

  return { messages, notice, dialog, run };
}
