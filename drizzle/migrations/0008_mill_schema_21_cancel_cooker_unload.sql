-- 1. A started cooker or boiler unload can be cancelled, like a dryer unload: nothing has
--    moved yet, so the destinations stop reading "Loading", the machine stops reading
--    "Unloading" and the load is ready to unload again.
CREATE OR REPLACE FUNCTION public.cancel_cooker_unload(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_unload public.cooker_unload_batches;
  v_dest record;
  v_was_cooked boolean;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can cancel a cooker unload';
  END IF;

  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = p_cooker_operation_id
  FOR UPDATE;
  IF NOT FOUND OR v_operation.status <> 'unloading' THEN
    RAISE EXCEPTION 'Cooker operation is not unloading';
  END IF;

  SELECT * INTO v_unload
  FROM public.cooker_unload_batches
  WHERE cooker_operation_id = p_cooker_operation_id
    AND status = 'transfer_pending'
  ORDER BY started_at DESC
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker unload batch not found';
  END IF;

  FOR v_dest IN
    SELECT target_silo_id, quantity
    FROM public.cooker_unload_destinations
    WHERE cooker_unload_batch_id = v_unload.id
  LOOP
    UPDATE public.storage_places
    SET loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_dest.quantity),
        activity_status = CASE
          -- Another load still on its way in keeps the place "Loading".
          WHEN COALESCE(loading_qty_qtl, 0) - v_dest.quantity > 0.0001 THEN activity_status
          WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading'
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          ELSE 'holding' END,
        -- An empty place that was only waiting for this load names no grain afterwards.
        loading_process = CASE
          WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_dest.quantity <= 0.0001
            THEN NULL ELSE loading_process END,
        loading_variety = CASE
          WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_dest.quantity <= 0.0001
            THEN NULL ELSE loading_variety END
    WHERE id = v_dest.target_silo_id;

    -- The godown details saved for this unload go with it.
    DELETE FROM public.godown_arrival_plans
    WHERE id = (
      SELECT plan.id
      FROM public.godown_arrival_plans AS plan
      WHERE plan.godown_id = v_dest.target_silo_id
        AND plan.source IN ('Cooker unload', 'Boiler unload')
        AND abs(plan.quantity - v_dest.quantity) < 0.0005
      ORDER BY plan.created_at DESC
      LIMIT 1
    );
    PERFORM public.release_storage_location_lock(v_dest.target_silo_id, 'cooker_unload', v_unload.id::text);
  END LOOP;
  PERFORM public.release_storage_location_lock(v_unload.cooker_id, 'cooker_unload', v_unload.id::text);

  -- Deductions and additions typed for this unload were never applied.
  DELETE FROM public.transfer_adjustments
  WHERE workflow_type = 'cooker_unload' AND workflow_id = v_unload.id AND status = 'draft';

  -- The "started" entries of this unload leave the movement record with it.
  DELETE FROM public.storage_activity_events
  WHERE workflow_type = 'cooker_unload'
    AND workflow_id::text = p_cooker_operation_id::text
    AND event_type IN ('loading_started', 'unloading_started')
    AND event_at = v_unload.started_at;

  UPDATE public.storage_places
  SET unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_unload.unload_quantity),
      activity_status = CASE
        WHEN COALESCE(unloading_qty, 0) - v_unload.unload_quantity > 0.0001 THEN 'unloading'
        WHEN COALESCE(loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding' END
  WHERE id = v_operation.cooker_id;

  -- Starting the unload ended any cooking; a load that was never run goes back to "issued".
  v_was_cooked := EXISTS (
      SELECT 1 FROM public.cooker_runs WHERE cooker_operation_id = p_cooker_operation_id)
    OR v_operation.cooking_completed_at IS DISTINCT FROM v_operation.unload_started_at;
  UPDATE public.cooker_operations
  SET status = CASE WHEN v_was_cooked THEN 'completed' ELSE 'issued' END,
      cooking_completed_at = CASE WHEN v_was_cooked THEN cooking_completed_at ELSE NULL END,
      unload_started_at = NULL,
      updated_at = now()
  WHERE id = p_cooker_operation_id;

  DELETE FROM public.cooker_unload_destinations WHERE cooker_unload_batch_id = v_unload.id;
  DELETE FROM public.cooker_unload_batches WHERE id = v_unload.id;
  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.cancel_cooker_unload(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_cooker_unload(uuid) TO authenticated, service_role;

-- 2. "Don't warn again" is remembered against the single input batch, not the whole paddy
--    lot: a batch's lineage names the input batch it was issued as, and the lot only when
--    no input batch is known.
CREATE OR REPLACE FUNCTION public.batch_lineage_ids(p_batch_id uuid, p_depth integer DEFAULT 0)
 RETURNS uuid[]
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_ids uuid[] := ARRAY[]::uuid[];
  v_sources uuid[] := ARRAY[]::uuid[];
  v_issues uuid[] := ARRAY[]::uuid[];
  v_source uuid;
  v_operation uuid;
BEGIN
  IF p_batch_id IS NULL OR p_depth > 8 THEN
    RETURN v_ids;
  END IF;
  v_ids := ARRAY[p_batch_id];

  IF EXISTS (SELECT 1 FROM public.dried_plant_batches AS d WHERE d.id = p_batch_id) THEN
    SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_source_batch_id, s.cooked_plant_batch_id)), ARRAY[]::uuid[])
    INTO v_sources
    FROM public.dried_plant_batch_sources AS s
    WHERE s.dried_plant_batch_id = p_batch_id;
  ELSIF EXISTS (SELECT 1 FROM public.plant_batches AS pb WHERE pb.id = p_batch_id) THEN
    SELECT
      COALESCE(array_agg(DISTINCT a.source_batch_id)
        FILTER (WHERE a.source_batch_id IS NOT NULL AND a.source_issue_id IS NULL), ARRAY[]::uuid[]),
      COALESCE(array_agg(DISTINCT a.source_issue_id)
        FILTER (WHERE a.source_issue_id IS NOT NULL), ARRAY[]::uuid[])
    INTO v_sources, v_issues
    FROM public.plant_batch_source_allocations AS a
    WHERE a.plant_batch_id = p_batch_id;
    v_ids := v_ids || v_issues;
  ELSE
    SELECT c.cooker_operation_id INTO v_operation
    FROM public.cooked_plant_batches AS c WHERE c.id = p_batch_id;
    IF v_operation IS NULL THEN
      SELECT c.cooker_operation_id INTO v_operation
      FROM public.cooker_plant_batches AS c WHERE c.id = p_batch_id;
    END IF;
    IF v_operation IS NULL THEN
      SELECT o.id INTO v_operation FROM public.cooker_operations AS o WHERE o.id = p_batch_id;
    END IF;
    IF v_operation IS NOT NULL THEN
      -- One cooker load is known by its own id and by the ids of its cooking batches.
      v_ids := v_ids || v_operation
        || COALESCE((SELECT array_agg(c.id) FROM public.cooked_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[])
        || COALESCE((SELECT array_agg(c.id) FROM public.cooker_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[])
        -- The input batches issued straight into this load.
        || COALESCE((SELECT array_agg(DISTINCT s.paddy_issued_for_production_id)
             FROM public.cooker_operation_sources AS s
             WHERE s.cooker_operation_id = v_operation AND s.paddy_issued_for_production_id IS NOT NULL), ARRAY[]::uuid[])
        || COALESCE((SELECT array_agg(o.paddy_issued_for_production_id)
             FROM public.cooker_operations AS o
             WHERE o.id = v_operation AND o.paddy_issued_for_production_id IS NOT NULL), ARRAY[]::uuid[]);
      SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_plant_batch_id)), ARRAY[]::uuid[])
      INTO v_sources
      FROM public.cooker_operation_sources AS s
      WHERE s.cooker_operation_id = v_operation
        AND COALESCE(s.plant_batch_id, s.dried_plant_batch_id) IS NOT NULL;
    END IF;
  END IF;

  FOREACH v_source IN ARRAY v_sources
  LOOP
    CONTINUE WHEN v_source IS NULL OR v_source = ANY (v_ids);
    v_ids := v_ids || public.batch_lineage_ids(v_source, p_depth + 1);
  END LOOP;

  RETURN ARRAY(SELECT DISTINCT x FROM unnest(v_ids) AS x WHERE x IS NOT NULL);
END;
$function$;
