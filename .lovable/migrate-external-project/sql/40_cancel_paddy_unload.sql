ALTER TABLE public.paddy_intakes
  ADD COLUMN IF NOT EXISTS cancelled_at timestamptz,
  ADD COLUMN IF NOT EXISTS cancelled_by uuid,
  ADD COLUMN IF NOT EXISTS cancel_reason text;

CREATE OR REPLACE FUNCTION public.cancel_paddy_unload(p_intake_id uuid, p_reason text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_intake public.paddy_intakes%ROWTYPE;
  v_batch public.paddy_batches%ROWTYPE;
  v_reason text := NULLIF(trim(COALESCE(p_reason, '')), '');
  v_ids uuid[] := ARRAY[]::uuid[];
  v_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can cancel an unload';
  END IF;
  SELECT * INTO v_intake FROM public.paddy_intakes WHERE id = p_intake_id FOR UPDATE;
  IF v_intake.id IS NULL THEN RAISE EXCEPTION 'Paddy intake not found'; END IF;
  IF v_intake.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'This unload is already cancelled'; END IF;
  IF v_intake.unload_completed_at IS NOT NULL THEN
    RAISE EXCEPTION 'This unload is already completed and cannot be cancelled';
  END IF;
  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = v_intake.batch_id;

  -- Unloading had started: free every place this truck was reserving.
  IF v_intake.unload_started_at IS NOT NULL THEN
    IF v_intake.unload_destinations IS NOT NULL AND jsonb_typeof(v_intake.unload_destinations) = 'array' THEN
      v_ids := ARRAY(
        SELECT (item->>'place_id')::uuid
        FROM jsonb_array_elements(v_intake.unload_destinations) AS item
        WHERE NULLIF(item->>'place_id', '') IS NOT NULL
      );
    END IF;
    IF v_intake.paddy_silo_id IS NOT NULL THEN v_ids := v_ids || v_intake.paddy_silo_id; END IF;
    IF v_batch.storage_choice = 'stored' AND NULLIF(trim(COALESCE(v_batch.location, '')), '') IS NOT NULL THEN
      v_ids := v_ids || ARRAY(SELECT id FROM public.storage_places WHERE name = v_batch.location);
    END IF;

    FOR v_id IN SELECT DISTINCT unnest(v_ids) LOOP
      -- Another truck still unloading into the same place keeps it marked as loading.
      CONTINUE WHEN EXISTS (
        SELECT 1
        FROM public.paddy_intakes o
        JOIN public.paddy_batches ob ON ob.id = o.batch_id
        WHERE o.id <> v_intake.id
          AND o.unload_started_at IS NOT NULL
          AND o.unload_completed_at IS NULL
          AND o.cancelled_at IS NULL
          AND (
            o.paddy_silo_id = v_id
            OR COALESCE(o.unload_destinations, '[]'::jsonb) @> jsonb_build_array(jsonb_build_object('place_id', v_id))
            OR (ob.storage_choice = 'stored' AND ob.location = (SELECT name FROM public.storage_places WHERE id = v_id))
          )
      );
      UPDATE public.storage_places
      SET activity_status = CASE WHEN COALESCE(quantity, 0) > 0 THEN 'holding' ELSE NULL END,
          loading_started_at = NULL,
          loading_started_by = NULL,
          loading_qty_qtl = NULL,
          loading_batti_id = NULL,
          loading_process = CASE WHEN COALESCE(quantity, 0) > 0 THEN loading_process ELSE NULL END,
          loading_variety = CASE WHEN COALESCE(quantity, 0) > 0 THEN loading_variety ELSE NULL END
      WHERE id = v_id
        AND lower(COALESCE(activity_status, '')) = 'loading'
        AND loading_issue_id IS NULL;
    END LOOP;

    DELETE FROM public.transfer_adjustments
    WHERE workflow_type = 'direct_to_plant' AND workflow_id = v_intake.id AND status = 'draft';
  END IF;

  UPDATE public.paddy_intakes
  SET cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = v_reason
  WHERE id = v_intake.id;

  PERFORM public.write_batch_audit(
    v_intake.batch_id, 'unload_cancelled', 'intake',
    'Issue to Unload ' || v_intake.issue_number || ' cancelled · truck ' || COALESCE(v_intake.truck_number, '—')
      || CASE WHEN v_reason IS NULL THEN '' ELSE ' · reason: ' || v_reason END,
    jsonb_build_object('intake_id', v_intake.id, 'issue_number', v_intake.issue_number,
      'reason', v_reason, 'unload_had_started', v_intake.unload_started_at IS NOT NULL)
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.cancel_paddy_unload(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_paddy_unload(uuid, text) TO authenticated, service_role;

-- A cancelled truck can no longer be started or completed, whichever screen or function tries.
CREATE OR REPLACE FUNCTION public.guard_cancelled_intake()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF OLD.cancelled_at IS NOT NULL AND (
    NEW.unload_started_at IS DISTINCT FROM OLD.unload_started_at
    OR NEW.unload_completed_at IS DISTINCT FROM OLD.unload_completed_at
    OR NEW.cancelled_at IS DISTINCT FROM OLD.cancelled_at
  ) THEN
    RAISE EXCEPTION 'This unload was cancelled and cannot be started or completed';
  END IF;
  IF NEW.cancelled_at IS NOT NULL AND OLD.cancelled_at IS NULL AND NEW.unload_completed_at IS NOT NULL THEN
    RAISE EXCEPTION 'This unload is already completed and cannot be cancelled';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_cancelled_intake ON public.paddy_intakes;
CREATE TRIGGER trg_guard_cancelled_intake
BEFORE UPDATE ON public.paddy_intakes
FOR EACH ROW EXECUTE FUNCTION public.guard_cancelled_intake();