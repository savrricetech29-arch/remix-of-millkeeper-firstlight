import { useCallback } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useServerFn } from "@tanstack/react-start";
import { processRoute, type ProcessStep } from "./processes";
import { routeNoticesFor, type RouteSource } from "./route-check";
import { muteRouteWarnings } from "./route-departure.functions";
import { useProcesses } from "./use-processes";

/**
 * The heads-up sentences for sending these batches to `next`. Empty while it loads,
 * when no process has a planned route, when the step fits the plan and when the
 * warnings were turned off for the batch. It is only ever shown beside the action;
 * it never disables it. `canMute` says whether the notices belong to batches that can
 * be remembered, and `mute()` turns their route warnings off from now on and alerts
 * the Owner; it never throws, so it cannot hold the movement back.
 */
export function useRouteNotices(
  sources: RouteSource[],
  next: ProcessStep,
): { messages: string[]; canMute: boolean; mute: () => void } {
  const { processes } = useProcesses();
  const queryClient = useQueryClient();
  const report = useServerFn(muteRouteWarnings);
  const planned = sources.filter((source) => processRoute(source.process).length > 0);
  const sourceKey = planned
    .map(
      (source) =>
        `${source.batchId ?? ""}|${source.inputBatchId ?? ""}|${String(source.process ?? "")}`,
    )
    .sort()
    .join(",");
  const routeKey = processes
    .map(
      (process) =>
        `${process.key}:${process.route.join(">")}:${JSON.stringify(process.routeTimes)}:${process.firstDryOptional}`,
    )
    .join(",");
  const { data } = useQuery({
    queryKey: ["route-notices", next, sourceKey, routeKey],
    enabled: planned.length > 0,
    queryFn: () => routeNoticesFor(planned, next),
    refetchInterval: 15000,
  });
  const messages = planned.length > 0 ? (data?.messages ?? []) : [];
  const batchIds = planned.length > 0 ? (data?.batchIds ?? []) : [];
  const batchKey = batchIds.join(",");
  const messageKey = messages.join("\n");

  const mute = useCallback(() => {
    const ids = batchKey ? batchKey.split(",") : [];
    const notices = messageKey ? messageKey.split("\n").map((text) => text.slice(0, 300)) : [];
    if (ids.length === 0 || notices.length === 0) return;
    report({ data: { batchIds: ids.slice(0, 20), next, notices: notices.slice(0, 20) } })
      .then(() =>
        Promise.all([
          queryClient.invalidateQueries({ queryKey: ["route-notices"] }),
          queryClient.invalidateQueries({ queryKey: ["route-departure-events"] }),
        ]),
      )
      .catch((error: unknown) => console.error("Route warnings could not be turned off:", error));
  }, [batchKey, messageKey, next, queryClient, report]);

  return { messages, canMute: messages.length > 0 && batchIds.length > 0, mute };
}
