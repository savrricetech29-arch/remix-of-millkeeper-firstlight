import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import {
  PLACE_PICKS,
  defaultPlacePicks,
  resolvePlacePicks,
  type PlacePickKey,
  type PlacePicks,
} from "./place-picks";
import type { TransferRule } from "./transfer-rules";

export const PLACE_PICKS_QUERY_KEY = ["place-picks"] as const;

const DEFAULTS = defaultPlacePicks();

/** The places Sales and Issue to Production may use, as set in Settings. */
export function usePlacePicks(): PlacePicks {
  const { data } = useQuery({
    queryKey: PLACE_PICKS_QUERY_KEY,
    staleTime: 30_000,
    queryFn: async () => {
      const { data: rows, error } = await supabase
        .from("transfer_destination_rules")
        .select("source_type, destination_types, excluded_ids")
        .in(
          "source_type",
          PLACE_PICKS.map((pick) => pick.key),
        );
      if (error) throw error;
      return resolvePlacePicks(rows);
    },
  });
  return data ?? DEFAULTS;
}

export function usePlacePick(key: PlacePickKey): TransferRule {
  return usePlacePicks()[key];
}
