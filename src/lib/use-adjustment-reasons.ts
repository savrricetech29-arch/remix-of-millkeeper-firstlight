import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import type { AdjustmentReasonRow } from "./transfer-adjustments";

export const ADJUSTMENT_REASONS_QUERY_KEY = ["adjustment-reasons"] as const;

/** The deduction and addition reasons saved in Settings, one row per kind of place and direction. */
export function useAdjustmentReasons(): AdjustmentReasonRow[] {
  const { data } = useQuery({
    queryKey: ADJUSTMENT_REASONS_QUERY_KEY,
    staleTime: 60_000,
    queryFn: async (): Promise<AdjustmentReasonRow[]> => {
      const { data: rows, error } = await supabase
        .from("adjustment_reasons")
        .select("source_type, direction, reasons");
      if (error) throw error;
      return rows ?? [];
    },
  });
  return data ?? [];
}
