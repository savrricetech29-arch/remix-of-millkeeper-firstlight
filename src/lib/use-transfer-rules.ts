import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { defaultTransferRules, resolveTransferRules, type TransferRules } from "./transfer-rules";

export const TRANSFER_RULES_QUERY_KEY = ["transfer-destination-rules"] as const;

const DEFAULTS = defaultTransferRules();

/** The allowed destinations as set in Settings; today's destinations until they have loaded. */
export function useTransferRules(): TransferRules {
  const { data } = useQuery({
    queryKey: TRANSFER_RULES_QUERY_KEY,
    staleTime: 30_000,
    queryFn: async () => {
      const { data: rows, error } = await supabase
        .from("transfer_destination_rules")
        .select("source_type, destination_types, excluded_ids");
      if (error) throw error;
      return resolveTransferRules(rows);
    },
  });
  return data ?? DEFAULTS;
}
