import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";

export function usePendingCounts() {
  return useQuery({
    queryKey: ["pending-amounts-count"],
    queryFn: async () => {
      const [batches, sales] = await Promise.all([
        supabase
          .from("paddy_batches")
          .select("id, procurements(id, total_amount)")
          .eq("owner_type", "private"),
        supabase
          .from("sales")
          .select("id")
          .eq("dispatch_type", "sale")
          .or("total_amount.is.null,total_amount.eq.0"),
      ]);
      const batchPending = (batches.data ?? []).filter((b: any) => {
        const p = b.procurements?.[0];
        return !p || !p.total_amount || +p.total_amount === 0;
      }).length;
      const salesPending = sales.data?.length ?? 0;
      return { batches: batchPending, sales: salesPending, total: batchPending + salesPending };
    },
    refetchInterval: 30000,
  });
}
