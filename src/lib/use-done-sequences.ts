import { useQueries } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import {
  doneSequence,
  timeRulesFromSettings,
  type DoneRun,
  type TimeRules,
} from "./grain-mismatch";

type Stages = Parameters<typeof doneSequence>[0];

/** The stages of one batch; shares its cache with the batch history shown on cards. */
export function batchHistoryQuery(batchId: string) {
  return {
    queryKey: ["batch-history", batchId],
    queryFn: async () => {
      const { data, error } = await supabase.rpc("batch_history", { p_batch_id: batchId });
      if (error) throw error;
      return (Array.isArray(data) ? data : []) as unknown[];
    },
  };
}

/** What each of these batches has been through so far; a batch still loading is left out. */
export function useDoneSequences(batchIds: string[]): Map<string, DoneRun[]> {
  const ids = Array.from(new Set(batchIds)).sort();
  const results = useQueries({
    queries: ids.map((id) => ({ ...batchHistoryQuery(id), refetchInterval: 15000 })),
  });
  const map = new Map<string, DoneRun[]>();
  ids.forEach((id, index) => {
    const data = results[index]?.data;
    if (data) map.set(id, doneSequence(data as Stages));
  });
  return map;
}

export const TIME_RULES_QUERY_KEY = ["mill-settings-time-rules"];

/** For each step, whether its time matters in the mismatch check and the minutes allowed. */
export function timeRulesQuery() {
  return {
    queryKey: TIME_RULES_QUERY_KEY,
    queryFn: async (): Promise<TimeRules> => {
      const { data, error } = await supabase
        .from("mill_settings")
        .select(
          "time_check_dry, time_check_boil, time_check_steam, time_tolerance_dry_min, time_tolerance_boil_min, time_tolerance_steam_min, first_dry_matters",
        )
        .eq("id", 1)
        .maybeSingle();
      if (error) throw error;
      return timeRulesFromSettings(data);
    },
  };
}
