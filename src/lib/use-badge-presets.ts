import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { defaultBadgePresets, resolveBadgePresets, type BadgePresets } from "./badge-presets";

export const BADGE_PRESETS_QUERY_KEY = ["badge-presets"] as const;

const DEFAULTS = defaultBadgePresets();

/** The one-tap badges as set in Settings; the defaults until they have loaded. */
export function useBadgePresets(): BadgePresets {
  const { data } = useQuery({
    queryKey: BADGE_PRESETS_QUERY_KEY,
    staleTime: 60_000,
    queryFn: async () => {
      const { data: rows, error } = await supabase
        .from("badge_presets")
        .select("preset_key, items");
      if (error) throw error;
      return resolveBadgePresets(rows);
    },
  });
  return data ?? DEFAULTS;
}
