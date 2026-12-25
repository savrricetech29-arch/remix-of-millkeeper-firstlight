import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { ALL_OWNER_ALERTS, ownerAlertsFromSettings, type OwnerAlerts } from "./owner-alerts";

// Starts with the key Settings refreshes after saving an alert switch.
export const OWNER_ALERTS_QUERY_KEY = ["mill-settings-mismatch-alerts", "owner-alerts"];

/** Which warnings alert the Owner, so each warning can say what really happens. */
export function useOwnerAlerts(): OwnerAlerts {
  const { data } = useQuery({
    queryKey: OWNER_ALERTS_QUERY_KEY,
    queryFn: async () => {
      const { data: row, error } = await supabase
        .from("mill_settings")
        .select(
          "alert_variety_mismatch, alert_process_mismatch, alert_process_done_mismatch, alert_route_departure",
        )
        .eq("id", 1)
        .maybeSingle();
      if (error) throw error;
      return ownerAlertsFromSettings(row);
    },
    // Never "still loading": the mismatch check waits for lists that are, and this is only wording.
    initialData: ALL_OWNER_ALERTS,
    initialDataUpdatedAt: 0,
    staleTime: 30_000,
  });
  return data;
}
