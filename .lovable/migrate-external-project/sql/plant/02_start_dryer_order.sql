-- The run row must exist before its sources point at it.
CREATE OR REPLACE FUNCTION public.start_dryer_load(p_dryer_id uuid, p_target_duration_seconds integer DEFAULT NULL::integer)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_run_id uuid;
  v_event_at timestamptz := now();
  v_holding_ids uuid[];
  v_holding_quantity numeric := 0;
  v_batch public.dried_plant_batches;
  v_batch_id uuid;
  v_batch_number integer;
  v_run_number integer;
  v_plant_batch_id uuid;
  v_process text;
  v_variety text;
BEGIN
  SELECT run.id INTO v_run_id
  FROM public.dryer_runs AS run
  WHERE run.dryer_id = p_dryer_id AND run.ended_at IS NULL
  ORDER BY run.started_at DESC
  LIMIT 1
  FOR UPDATE;
  IF v_run_id IS NOT NULL THEN
    RETURN v_run_id;
  END IF;

  PERFORM 1 FROM public.storage_places WHERE id = p_dryer_id AND type = 'dryer' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dryer not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.active_unload_batches AS unload
    WHERE unload.dryer_id = p_dryer_id AND unload.status = 'transfer_pending'
  ) THEN
    RAISE EXCEPTION 'Complete the pending unload from this Dryer before starting it';
  END IF;

  PERFORM 1
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT array_agg(holding.id ORDER BY holding.transferred_at, holding.entered_at, holding.id),
         COALESCE(SUM(holding.quantity), 0)
  INTO v_holding_ids, v_holding_quantity
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NOT NULL;

  -- What is already in the dryer from an earlier run and not yet unloaded.
  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch
  WHERE batch.dryer_id = p_dryer_id
    AND COALESCE(batch.remaining_quantity, batch.total_quantity - COALESCE(batch.unloaded_quantity, 0)) > 0
  ORDER BY batch.started_at DESC, batch.created_at DESC
  LIMIT 1
  FOR UPDATE;
  v_batch_id := v_batch.id;

  IF v_batch_id IS NULL AND COALESCE(v_holding_quantity, 0) <= 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.dryer_holding_entries AS holding
      WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
    ) THEN
      RAISE EXCEPTION 'Complete the transfer to this Dryer before starting it';
    END IF;
    RAISE EXCEPTION 'This Dryer is empty. Issue paddy to it and complete the transfer first';
  END IF;

  -- Close the holdings first so the dryer quantity is not counted twice.
  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    UPDATE public.dryer_holding_entries
    SET status = 'closed', closed_at = v_event_at
    WHERE id = ANY(v_holding_ids);
  END IF;

  IF v_batch_id IS NULL THEN
    v_batch_number := nextval('public.dried_plant_batch_seq');
    INSERT INTO public.dried_plant_batches(
      dryer_id, batch_number, total_quantity, unloaded_quantity, status,
      started_at, lifecycle_version
    ) VALUES (
      p_dryer_id, v_batch_number, v_holding_quantity, 0, 'active', v_event_at, 'clean_v1'
    )
    RETURNING id INTO v_batch_id;
  ELSE
    v_batch_number := v_batch.batch_number;
    IF COALESCE(v_holding_quantity, 0) > 0 THEN
      UPDATE public.dried_plant_batches
      SET total_quantity = total_quantity + v_holding_quantity,
          status = 'active', completed_at = NULL, updated_at = v_event_at
      WHERE id = v_batch_id;
    END IF;
  END IF;

  v_run_id := gen_random_uuid();

  -- The run is filed under the first plant batch that went into this dried batch.
  SELECT source.plant_batch_id INTO v_plant_batch_id
  FROM public.dried_plant_batch_sources AS source
  WHERE source.dried_plant_batch_id = v_batch_id AND source.plant_batch_id IS NOT NULL
  ORDER BY source.created_at, source.id
  LIMIT 1;
  IF v_plant_batch_id IS NULL THEN
    SELECT holding.plant_batch_id INTO v_plant_batch_id
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    ORDER BY holding.transferred_at, holding.entered_at, holding.id
    LIMIT 1;
  END IF;

  SELECT COALESCE(MAX(run.run_number), 0) + 1 INTO v_run_number
  FROM public.dryer_runs AS run
  WHERE run.dried_plant_batch_id = v_batch_id;

  INSERT INTO public.dryer_runs(
    id, dryer_id, plant_batch_id, dried_plant_batch_id, started_at, run_number, batch_number,
    target_duration_seconds, lifecycle_version
  ) VALUES (
    v_run_id, p_dryer_id, v_plant_batch_id, v_batch_id, v_event_at, v_run_number, v_batch_number,
    NULLIF(p_target_duration_seconds, 0), 'clean_v1'
  );

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    INSERT INTO public.dried_plant_batch_sources(
      dried_plant_batch_id, dryer_run_id, plant_batch_id, source_quantity
    )
    SELECT v_batch_id, v_run_id, holding.plant_batch_id, holding.quantity
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids);
  END IF;

  SELECT string_agg(DISTINCT NULLIF(trim(pb.process), ''), ', '),
         string_agg(DISTINCT NULLIF(trim(pb.variety), ''), ', ')
  INTO v_process, v_variety
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batches AS pb ON pb.id = source.plant_batch_id
  WHERE source.dried_plant_batch_id = v_batch_id;

  UPDATE public.dried_plant_batches
  SET dryer_run_id = COALESCE(dryer_run_id, v_run_id),
      source_load_id = COALESCE(source_load_id, v_run_id),
      process = COALESCE(v_process, process),
      variety = COALESCE(v_variety, variety),
      updated_at = v_event_at
  WHERE id = v_batch_id;

  UPDATE public.analysis_records AS analysis
  SET processing_load_id = v_run_id
  WHERE analysis.plant_batch_id IN (
      SELECT holding.plant_batch_id FROM public.dryer_holding_entries AS holding
      WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    )
    AND analysis.processing_load_id IS NULL
    AND analysis.analysis_scope <> 'combined';

  PERFORM public.reconcile_dryer_storage_quantity(p_dryer_id);

  UPDATE public.storage_places
  SET activity_status = 'drying',
      dryer_operating_status = 'running',
      drying_status = 'holding',
      drying_started_at = v_event_at,
      drying_completed_at = NULL,
      loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id = p_dryer_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, plant_batch_id, processing_load_id, output_batch_id
  )
  SELECT p_dryer_id, 'drying_started', 'drying', v_run_id, place.quantity, 'qtl',
    p_dryer_id, v_event_at,
    jsonb_build_object('process', v_process, 'variety', v_variety,
      'dried_plant_batch_id', v_batch_id, 'batch_number', v_batch_number, 'run_number', v_run_number),
    auth.uid(), v_plant_batch_id, v_run_id, v_batch_id
  FROM public.storage_places AS place WHERE place.id = p_dryer_id;

  RETURN v_run_id;
END;
$function$;

