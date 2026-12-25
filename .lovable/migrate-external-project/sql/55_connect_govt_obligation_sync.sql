-- Connects sync_govt_obligation_for_batch to paddy_batches (applied 25 Dec 2026).
-- The original trigger definition was never exported; name and watched columns are rebuilt from what the function does.
DROP TRIGGER IF EXISTS trg_batch_oblig_sync ON public.paddy_batches;
CREATE TRIGGER trg_batch_oblig_sync
  AFTER UPDATE OF owner_type, govt_agency_id, net_quantity_qtl ON public.paddy_batches
  FOR EACH ROW EXECUTE FUNCTION public.sync_govt_obligation_for_batch();
