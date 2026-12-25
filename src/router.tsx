import { MutationCache, QueryClient } from "@tanstack/react-query";
import { refreshLiveData } from "@/lib/refresh-live";
import { createRouter } from "@tanstack/react-router";
import { routeTree } from "./routeTree.gen";

export const getRouter = () => {
  // One client per request: a module-level QueryClient leaks cached data between SSR requests.
  // Several people work on the same records from different devices, so every screen re-reads its
  // data every few seconds and whenever the window is opened again.
  // After any saved action the screen re-reads at once, so cards and lists never show the
  // state from before the action until the next timed refresh.
  const queryClient: QueryClient = new QueryClient({
    mutationCache: new MutationCache({
      onSuccess: () => {
        void refreshLiveData(queryClient);
      },
    }),
    defaultOptions: {
      queries: { refetchInterval: 10_000, refetchOnWindowFocus: true, refetchOnReconnect: true },
    },
  });

  const router = createRouter({
    routeTree,
    context: { queryClient },
    scrollRestoration: true,
    // Lets Query own freshness; set caching defaults on the QueryClient, not the router.
    defaultPreloadStaleTime: 0,
  });

  return router;
};
