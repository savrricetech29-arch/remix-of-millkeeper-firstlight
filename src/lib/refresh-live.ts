import type { QueryClient } from "@tanstack/react-query";

/**
 * Re-reads everything on screen right after an action, instead of waiting for the next
 * timed refresh. Lists that are not on screen are marked stale and re-read when opened.
 */
export function refreshLiveData(queryClient: QueryClient) {
  return queryClient.invalidateQueries();
}
