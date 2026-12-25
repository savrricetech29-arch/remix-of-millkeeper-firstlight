import { loadedRows } from "@/lib/loaded-rows";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import type { StorageRecords } from "./storage-moves";

/**
 * The production and polishing records that say what a rice silo or final rice silo
 * holds. Loaded only where such a silo can be picked as a source; the Silos screen reads
 * the same records under the same keys.
 */
export function useRiceLotRecords(enabled: boolean): StorageRecords {
  const { data: productionRuns } = useQuery({
    queryKey: ["silos-production-runs"],
    enabled,
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("production_runs")
          .select(
            "id, created_at, run_date, rice_qtl, paddy_used_qtl, rice_silo_id, batch_id, paddy_batches(batch_number, owner_name, variety, paddy_intakes(lot_number)), paddy_issued_for_production!paddy_issued_for_production_id(issue_name, process, issued_at)",
          )
          .order("created_at", { ascending: false }),
        "use-rice-lots",
      ),
  });
  const { data: riceSales } = useQuery({
    queryKey: ["silos-rice-sales"],
    enabled,
    queryFn: async () =>
      loadedRows(
        await supabase.from("rice_sales").select("production_run_id, quantity"),
        "use-rice-lots",
      ),
  });
  const { data: polishingRuns } = useQuery({
    queryKey: ["silos-polishing-runs"],
    enabled,
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("polishing_runs")
          .select(
            "id, production_run_id, input_rice_qty, output_polished_rice_qty, rice_silo_id, process",
          ),
        "use-rice-lots",
      ),
  });
  const { data: finalRiceDestinations } = useQuery({
    queryKey: ["silos-final-rice-destinations"],
    enabled,
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("polishing_batch_destinations")
          .select(
            "id, final_rice_silo_id, quantity_qtl, remaining_qty_qtl, sequence_no, polishing_batch_id(id, status, batch_number, completed_at, rice_batch_id(id, variety, process))",
          ),
        "use-rice-lots",
      ),
  });
  return { productionRuns, riceSales, polishingRuns, finalRiceDestinations };
}
