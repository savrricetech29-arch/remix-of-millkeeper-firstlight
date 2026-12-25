DROP TRIGGER IF EXISTS trg_batch_oblig_sync ON public.paddy_batches;
CREATE TRIGGER trg_batch_oblig_sync
AFTER UPDATE OF owner_type, govt_agency_id, net_quantity_qtl ON public.paddy_batches
FOR EACH ROW EXECUTE FUNCTION public.sync_govt_obligation_for_batch();