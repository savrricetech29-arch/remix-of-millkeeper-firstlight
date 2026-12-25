import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { getProcesses, processesFromRows, setProcesses, type MillProcess } from "./processes";

export const PROCESSES_QUERY_KEY = ["mill-processes"] as const;

/**
 * The processes set in Settings. Calling this on a screen also makes it redraw
 * when the list changes, so names shown through `sentenceCaseProcess` stay current.
 */
export function useProcesses(): { processes: MillProcess[]; loaded: boolean } {
  const { data, isPending } = useQuery({
    queryKey: PROCESSES_QUERY_KEY,
    staleTime: 60_000,
    queryFn: async () => {
      const { data: rows, error } = await supabase
        .from("mill_processes")
        .select(
          "process_key, name, sort_order, is_active, aliases, route, route_times, first_dry_optional",
        )
        .order("sort_order");
      if (error) throw error;
      const list = processesFromRows(rows);
      setProcesses(list);
      return list;
    },
  });
  return { processes: data ?? getProcesses(), loaded: !isPending };
}

export const PROCESS_USAGE_QUERY_KEY = ["mill-process-usage"] as const;

/**
 * How many records carry each process, by process key. `null` until it has loaded:
 * treat a process as having records until the count is known.
 */
export function useProcessUsage(): Record<string, number> | null {
  const { data } = useQuery({
    queryKey: PROCESS_USAGE_QUERY_KEY,
    staleTime: 0,
    queryFn: async () => {
      const { data: rows, error } = await supabase.rpc("mill_process_usage");
      if (error) throw error;
      const usage: Record<string, number> = {};
      for (const row of rows ?? []) usage[row.process_key] = Number(row.record_count);
      return usage;
    },
  });
  return data ?? null;
}
