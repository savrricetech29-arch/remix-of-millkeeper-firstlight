-- Plant: cooker lifecycle (issue -> transfer -> start/off -> unload to silo) made consistent
-- with the dryer, and every silo load now records which batch arrived and what was done to it.

ALTER TABLE public.drying_events
  ADD COLUMN IF NOT EXISTS cooked_plant_batch_id uuid REFERENCES public.cooked_plant_batches(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS process_done text;
CREATE INDEX IF NOT EXISTS drying_events_cooked_plant_batch_id_idx ON public.drying_events (cooked_plant_batch_id);
ALTER TABLE public.cooker_holding_entries
  ADD COLUMN IF NOT EXISTS transferred_at timestamptz;

-- Each "arrived in a silo" record names its batch and what has been done to it so far.
CREATE OR REPLACE FUNCTION public.stamp_unload_ledger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_number integer;
  v_done text;
  v_process text;
  v_variety text;
BEGIN
  IF NEW.status <> 'unloaded' OR NEW.unload_silo_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.cooked_plant_batch_id IS NOT NULL THEN
    SELECT COALESCE(cooker_batch.batch_number, cooked.batch_number),
           COALESCE(cooked.process_done, operation.process_done),
           NULLIF(trim(cooked.process), ''),
           NULLIF(NULLIF(NULLIF(trim(cooked.variety), ''), 'Unknown'), 'Mixed')
    INTO v_number, v_done, v_process, v_variety
    FROM public.cooked_plant_batches AS cooked
    LEFT JOIN public.cooker_operations AS operation ON operation.id = cooked.cooker_operation_id
    LEFT JOIN public.cooker_plant_batches AS cooker_batch ON cooker_batch.cooker_operation_id = cooked.cooker_operation_id
    WHERE cooked.id = NEW.cooked_plant_batch_id;
    NEW.issued_group_key := COALESCE(NULLIF(trim(NEW.issued_group_key), ''), 'Cooking Batch ' || COALESCE(v_number::text, '—'));
    NEW.process_done := COALESCE(NULLIF(trim(NEW.process_done), ''), public.format_process_done(NEW.cooked_plant_batch_id, v_done));
  ELSIF NEW.dried_plant_batch_id IS NOT NULL THEN
    SELECT batch.batch_number, NULLIF(trim(batch.process), ''), NULLIF(trim(batch.variety), '')
    INTO v_number, v_process, v_variety
    FROM public.dried_plant_batches AS batch
    WHERE batch.id = NEW.dried_plant_batch_id;
    NEW.issued_group_key := COALESCE(NULLIF(trim(NEW.issued_group_key), ''), 'Drying Batch ' || COALESCE(v_number::text, '—'));
    NEW.process_done := COALESCE(NULLIF(trim(NEW.process_done), ''), public.format_process_done(NEW.dried_plant_batch_id));
  END IF;

  NEW.process := COALESCE(NULLIF(trim(NEW.process), ''), v_process);
  NEW.variety := COALESCE(NULLIF(trim(NEW.variety), ''), v_variety);
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_z_stamp_unload_ledger ON public.drying_events;
CREATE TRIGGER trg_z_stamp_unload_ledger
BEFORE INSERT ON public.drying_events
FOR EACH ROW EXECUTE FUNCTION public.stamp_unload_ledger();
REVOKE ALL ON FUNCTION public.stamp_unload_ledger() FROM PUBLIC, anon, authenticated;

-- These two helpers belong to the older "issue creates the operation" path only.
CREATE OR REPLACE FUNCTION public.sync_cooker_issue_source_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
BEGIN
  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = NEW.cooker_operation_id;
  IF v_operation.status <> 'issued' OR v_operation.transfer_completed_at IS NOT NULL THEN
    RETURN NEW;
  END IF;
  UPDATE public.storage_places
  SET activity_status = 'unloading'
  WHERE id = NEW.source_paddy_silo_id;
  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at,
    metadata, created_by
  ) VALUES (
    NEW.source_paddy_silo_id, 'unloading_started', 'cooker_load', NEW.cooker_operation_id,
    NEW.quantity, 'qtl', NEW.source_paddy_silo_id, v_operation.cooker_id, v_operation.issued_at,
    jsonb_build_object('process', v_operation.process, 'variety', v_operation.source_variety), auth.uid()
  );
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_cooker_allocation_lineage()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.cooker_operations AS operation
    WHERE operation.id = NEW.cooker_operation_id AND operation.lifecycle_version = 'clean_v1'
  ) THEN
    RETURN NEW;
  END IF;
  UPDATE public.cooker_operations
  SET plant_batch_id = NEW.plant_batch_id,
      paddy_batch_id = NULL,
      updated_at = now()
  WHERE id = NEW.cooker_operation_id
    AND plant_batch_id IS DISTINCT FROM NEW.plant_batch_id;
  INSERT INTO public.cooker_plant_batches(
    cooker_operation_id, batch_number, total_quantity, remaining_quantity,
    process, process_done, variety, status
  )
  SELECT
    operation.id,
    batch.plant_batch_number,
    operation.quantity,
    operation.quantity,
    COALESCE(operation.source_process, operation.process),
    COALESCE(operation.process_done, 'steam'),
    COALESCE(operation.source_variety, '—'),
    CASE WHEN operation.status IN ('issued', 'cooking', 'completed', 'unloading')
      THEN operation.status ELSE 'issued' END
  FROM public.cooker_operations operation
  JOIN public.plant_batches batch ON batch.id = NEW.plant_batch_id
  WHERE operation.id = NEW.cooker_operation_id
  ON CONFLICT (cooker_operation_id) DO UPDATE
  SET batch_number = EXCLUDED.batch_number,
      updated_at = now();
  RETURN NEW;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Transfer complete: silo -> cooker
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.complete_clean_cooker_transfer_base(p_holding_entry_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_holding record;
  v_plant_batch record;
  v_allocation record;
  v_source_quantity numeric;
  v_total_quantity numeric := 0;
  v_event_at timestamptz := now();
BEGIN
  SELECT holding.* INTO v_holding
  FROM public.cooker_holding_entries AS holding
  WHERE holding.id = p_holding_entry_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker holding entry not found or already completed';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.cooker_id AND type = 'cooker'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker not found'; END IF;

  SELECT pb.* INTO v_plant_batch FROM public.plant_batches AS pb WHERE pb.id = v_holding.plant_batch_id;

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity, allocation.source_issue_id
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
    SELECT place.quantity INTO v_source_quantity
    FROM public.storage_places AS place
    WHERE place.id = v_allocation.source_silo_id
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) - v_allocation.quantity,
        activity_status = 'holding'
    WHERE id = v_allocation.source_silo_id;
    v_total_quantity := v_total_quantity + v_allocation.quantity;

    -- Movement record the Silos and Plant screens read: paddy left this silo for the cooker.
    INSERT INTO public.drying_events(
      paddy_silo_id, qty, status, created_at, unloaded_at,
      drying_session_id, plant_batch_id, process, variety, paddy_issued_for_production_id
    ) VALUES (
      v_allocation.source_silo_id, v_allocation.quantity, 'unloaded', v_event_at, v_event_at,
      v_plant_batch.drying_session_id, v_holding.plant_batch_id, v_plant_batch.process, v_plant_batch.variety,
      (SELECT issue.id FROM public.paddy_issued_for_production AS issue WHERE issue.id = v_allocation.source_issue_id)
    );

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by, plant_batch_id
    ) VALUES
    (
      v_allocation.source_silo_id, 'unloaded', 'cooker_load', v_holding.id,
      v_allocation.quantity, 'qtl', v_allocation.source_silo_id, v_holding.cooker_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    ),
    (
      v_holding.cooker_id, 'loaded', 'cooker_load', v_holding.id,
      v_allocation.quantity, 'qtl', v_allocation.source_silo_id, v_holding.cooker_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    );
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  UPDATE public.cooker_holding_entries
  SET transferred_at = v_event_at
  WHERE id = v_holding.id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total_quantity,
      activity_status = CASE WHEN activity_status = 'cooking' THEN activity_status ELSE 'holding' END,
      loaded_at = v_event_at,
      loading_process = COALESCE(NULLIF(trim(v_plant_batch.process), ''), loading_process),
      loading_variety = COALESCE(NULLIF(trim(v_plant_batch.variety), ''), loading_variety)
  WHERE id = v_holding.cooker_id;

  RETURN true;
END;
$function$;

-- The holding stays open after the transfer: starting the cooker is what closes it.
CREATE OR REPLACE FUNCTION public.complete_clean_cooker_transfer(p_holding_entry_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.complete_clean_cooker_transfer_base(p_holding_entry_id);
  RETURN true;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Start / off
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.start_cooking_load(p_cooker_id uuid, p_process_done text DEFAULT 'steam'::text, p_target_duration_seconds integer DEFAULT NULL::integer)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_operation_id uuid;
  v_event_at timestamptz := now();
  v_holding_ids uuid[];
  v_holding_quantity numeric := 0;
  v_first_plant_batch uuid;
  v_first_silo uuid;
  v_process text;
  v_variety text;
  v_batch_number integer;
  v_run_number integer;
BEGIN
  IF p_process_done NOT IN ('steam', 'boiled') THEN
    RAISE EXCEPTION 'Cooker Process Done must be steam or boiled';
  END IF;

  SELECT operation.id INTO v_operation_id
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = p_cooker_id
    AND operation.status = 'cooking'
  ORDER BY operation.cooking_started_at DESC
  LIMIT 1
  FOR UPDATE;
  IF v_operation_id IS NOT NULL THEN
    RETURN v_operation_id;
  END IF;

  PERFORM 1 FROM public.storage_places WHERE id = p_cooker_id AND type = 'cooker' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.cooker_unload_batches AS unload
    WHERE unload.cooker_id = p_cooker_id AND unload.status = 'transfer_pending'
  ) THEN
    RAISE EXCEPTION 'Complete the pending unload from this Cooker before starting it';
  END IF;

  PERFORM 1
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT array_agg(holding.id ORDER BY holding.transferred_at, holding.entered_at, holding.id),
         COALESCE(SUM(holding.quantity), 0)
  INTO v_holding_ids, v_holding_quantity
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NOT NULL;

  -- A load that was cooked before, switched off, and is still in the cooker.
  SELECT operation.* INTO v_operation
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = p_cooker_id
    AND operation.status IN ('issued', 'completed')
    AND operation.transfer_completed_at IS NOT NULL
    AND COALESCE((
      SELECT cooked.remaining_quantity FROM public.cooked_plant_batches AS cooked
      WHERE cooked.cooker_operation_id = operation.id
      ORDER BY cooked.created_at DESC LIMIT 1
    ), operation.quantity) > 0
  ORDER BY operation.issued_at DESC
  LIMIT 1
  FOR UPDATE;
  v_operation_id := v_operation.id;

  IF v_operation_id IS NULL AND COALESCE(v_holding_quantity, 0) <= 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.cooker_holding_entries AS holding
      WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
    ) THEN
      RAISE EXCEPTION 'Complete the transfer to this Cooker before starting it';
    END IF;
    RAISE EXCEPTION 'This Cooker is empty. Issue paddy to it and complete the transfer first';
  END IF;

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    UPDATE public.cooker_holding_entries
    SET status = 'closed', closed_at = v_event_at
    WHERE id = ANY(v_holding_ids);

    SELECT holding.plant_batch_id INTO v_first_plant_batch
    FROM public.cooker_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids)
    ORDER BY holding.transferred_at, holding.entered_at, holding.id
    LIMIT 1;

    SELECT allocation.source_silo_id INTO v_first_silo
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_first_plant_batch
    ORDER BY allocation.created_at, allocation.id
    LIMIT 1;

    SELECT string_agg(DISTINCT NULLIF(trim(pb.process), ''), ', '),
           string_agg(DISTINCT NULLIF(trim(pb.variety), ''), ', ')
    INTO v_process, v_variety
    FROM public.cooker_holding_entries AS holding
    JOIN public.plant_batches AS pb ON pb.id = holding.plant_batch_id
    WHERE holding.id = ANY(v_holding_ids);
  END IF;

  IF v_operation_id IS NULL THEN
    v_operation_id := gen_random_uuid();
    v_batch_number := nextval('public.cooker_plant_batch_seq');
    INSERT INTO public.cooker_operations(
      id, cooker_id, source_paddy_silo_id, plant_batch_id, quantity, process, process_done,
      source_process, source_variety, status, issued_at, transfer_completed_at, cooking_started_at,
      batch_number, target_duration_seconds, lifecycle_version
    ) VALUES (
      v_operation_id, p_cooker_id, v_first_silo, v_first_plant_batch, v_holding_quantity,
      COALESCE(v_process, 'raw rice'), p_process_done,
      COALESCE(v_process, 'raw rice'), COALESCE(v_variety, 'Mixed'), 'cooking', v_event_at, v_event_at, v_event_at,
      v_batch_number, NULLIF(p_target_duration_seconds, 0), 'clean_v1'
    );
    INSERT INTO public.cooker_plant_batches(
      cooker_operation_id, batch_number, total_quantity, remaining_quantity,
      process, process_done, variety, status
    ) VALUES (
      v_operation_id, v_batch_number, v_holding_quantity, v_holding_quantity,
      COALESCE(v_process, 'raw rice'), p_process_done, COALESCE(v_variety, 'Mixed'), 'cooking'
    );
  ELSE
    UPDATE public.cooker_operations
    SET quantity = quantity + COALESCE(v_holding_quantity, 0),
        status = 'cooking',
        process_done = p_process_done,
        cooking_started_at = COALESCE(cooking_started_at, v_event_at),
        cooking_completed_at = NULL,
        target_duration_seconds = NULLIF(p_target_duration_seconds, 0),
        updated_at = v_event_at
    WHERE id = v_operation_id;
    UPDATE public.cooker_plant_batches
    SET total_quantity = total_quantity + COALESCE(v_holding_quantity, 0),
        remaining_quantity = remaining_quantity + COALESCE(v_holding_quantity, 0),
        process_done = p_process_done,
        status = 'cooking',
        updated_at = v_event_at
    WHERE cooker_operation_id = v_operation_id;
    UPDATE public.cooked_plant_batches
    SET total_quantity = total_quantity + COALESCE(v_holding_quantity, 0),
        remaining_quantity = remaining_quantity + COALESCE(v_holding_quantity, 0),
        process_done = p_process_done,
        updated_at = v_event_at
    WHERE cooker_operation_id = v_operation_id AND status = 'active';
  END IF;

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    INSERT INTO public.cooker_operation_sources(
      cooker_operation_id, source_paddy_silo_id, plant_batch_id, quantity
    )
    SELECT v_operation_id,
      (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
       WHERE allocation.plant_batch_id = holding.plant_batch_id
       ORDER BY allocation.created_at, allocation.id LIMIT 1),
      holding.plant_batch_id, holding.quantity
    FROM public.cooker_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids);

    INSERT INTO public.cooked_plant_batch_sources(
      cooked_plant_batch_id, source_paddy_silo_id, plant_batch_id, quantity
    )
    SELECT cooked.id,
      (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
       WHERE allocation.plant_batch_id = holding.plant_batch_id
       ORDER BY allocation.created_at, allocation.id LIMIT 1),
      holding.plant_batch_id, holding.quantity
    FROM public.cooker_holding_entries AS holding
    JOIN public.cooked_plant_batches AS cooked
      ON cooked.cooker_operation_id = v_operation_id AND cooked.status = 'active'
    WHERE holding.id = ANY(v_holding_ids)
    ON CONFLICT DO NOTHING;

    UPDATE public.analysis_records AS analysis
    SET processing_load_id = v_operation_id
    WHERE analysis.plant_batch_id IN (
        SELECT holding.plant_batch_id FROM public.cooker_holding_entries AS holding
        WHERE holding.id = ANY(v_holding_ids)
      )
      AND analysis.processing_load_id IS NULL
      AND analysis.analysis_scope <> 'combined';
  END IF;

  SELECT COALESCE(MAX(run.run_number), 0) + 1 INTO v_run_number
  FROM public.cooker_runs AS run
  WHERE run.cooker_operation_id = v_operation_id;

  INSERT INTO public.cooker_runs(
    cooker_operation_id, run_number, started_at, process_done, target_duration_seconds
  ) VALUES (
    v_operation_id, v_run_number, v_event_at, p_process_done, NULLIF(p_target_duration_seconds, 0)
  );

  UPDATE public.storage_places
  SET activity_status = 'cooking',
      loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id = p_cooker_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, processing_load_id
  )
  SELECT p_cooker_id, 'cooking_started', 'cooking', v_operation_id, operation.quantity, 'qtl',
    p_cooker_id, v_event_at,
    jsonb_build_object('process', operation.process, 'variety', operation.source_variety,
      'process_done', p_process_done, 'run_number', v_run_number),
    auth.uid(), v_operation_id
  FROM public.cooker_operations AS operation WHERE operation.id = v_operation_id;

  RETURN v_operation_id;
END;
$function$;

-- OFF COOKER: the load stays in the cooker, ready to be cooked again or unloaded.
CREATE OR REPLACE FUNCTION public.stop_cooking(p_cooker_operation_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_event_at timestamptz := now();
  v_seconds integer;
BEGIN
  SELECT * INTO v_operation FROM public.cooker_operations WHERE id = p_cooker_operation_id FOR UPDATE;
  IF NOT FOUND OR v_operation.status <> 'cooking' THEN RAISE EXCEPTION 'Cooker operation is not cooking'; END IF;

  UPDATE public.cooker_runs SET ended_at = v_event_at
  WHERE cooker_operation_id = p_cooker_operation_id AND ended_at IS NULL;

  SELECT COALESCE(SUM(EXTRACT(EPOCH FROM (run.ended_at - run.started_at))), 0)::integer INTO v_seconds
  FROM public.cooker_runs AS run
  WHERE run.cooker_operation_id = p_cooker_operation_id AND run.ended_at IS NOT NULL;

  UPDATE public.cooker_operations
  SET status = 'issued',
      cooking_completed_at = v_event_at,
      actual_duration_seconds = v_seconds,
      updated_at = v_event_at
  WHERE id = p_cooker_operation_id;
  UPDATE public.cooker_plant_batches
  SET status = 'completed', updated_at = v_event_at
  WHERE cooker_operation_id = p_cooker_operation_id;
  UPDATE public.storage_places SET activity_status = 'holding' WHERE id = v_operation.cooker_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by, processing_load_id
  ) VALUES (
    v_operation.cooker_id, 'cooking_completed', 'cooking', p_cooker_operation_id,
    v_operation.quantity, 'qtl', v_operation.source_paddy_silo_id, v_operation.cooker_id, v_event_at,
    jsonb_build_object('process', v_operation.process, 'variety', v_operation.source_variety,
      'duration_seconds', v_seconds,
      'process_done', public.format_process_done(p_cooker_operation_id, v_operation.process_done)),
    auth.uid(), p_cooker_operation_id
  );
  RETURN true;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Unload cooker -> silo
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.complete_unload_cooker(p_cooker_operation_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_unload public.cooker_unload_batches;
  v_dest record;
  v_event_at timestamptz := now();
  v_total numeric;
  v_remaining numeric;
  v_process_done text;
  v_variety text;
BEGIN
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
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker unload batch not found';
  END IF;

  SELECT COALESCE(SUM(quantity), 0) INTO v_total
  FROM public.cooker_unload_destinations
  WHERE cooker_unload_batch_id = v_unload.id;

  v_process_done := public.format_process_done(v_unload.cooked_plant_batch_id, v_operation.process_done);
  v_variety := NULLIF(NULLIF(NULLIF(trim(COALESCE(v_operation.source_variety, '')), ''), 'Mixed'), 'Unknown');

  FOR v_dest IN
    SELECT *
    FROM public.cooker_unload_destinations
    WHERE cooker_unload_batch_id = v_unload.id
    FOR UPDATE
  LOOP
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_dest.quantity,
        activity_status = 'holding',
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_dest.quantity),
        loaded_at = v_event_at,
        loading_process = COALESCE(v_operation.process, loading_process),
        loading_variety = COALESCE(v_variety, loading_variety)
    WHERE id = v_dest.target_silo_id;

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id,
      quantity, unit, source_place_id, destination_place_id, event_at,
      metadata, created_by, processing_load_id, output_batch_id
    ) VALUES (
      v_dest.target_silo_id, 'loaded', 'cooker_unload', p_cooker_operation_id,
      v_dest.quantity, 'qtl', v_operation.cooker_id, v_dest.target_silo_id,
      v_event_at,
      jsonb_build_object(
        'process', v_operation.process,
        'variety', v_variety,
        'process_done', v_process_done,
        'cooked_plant_batch_id', v_unload.cooked_plant_batch_id
      ),
      auth.uid(), p_cooker_operation_id, v_unload.cooked_plant_batch_id
    );
  END LOOP;

  UPDATE public.cooked_plant_batches
  SET unloaded_quantity = COALESCE(unloaded_quantity, 0) + v_total,
      remaining_quantity = GREATEST(0, remaining_quantity - v_total),
      status = CASE WHEN remaining_quantity - v_total <= 0 THEN 'unloaded' ELSE 'active' END,
      updated_at = v_event_at
  WHERE id = v_unload.cooked_plant_batch_id
  RETURNING remaining_quantity INTO v_remaining;

  UPDATE public.cooker_plant_batches
  SET remaining_quantity = GREATEST(0, remaining_quantity - v_total),
      status = CASE WHEN COALESCE(v_remaining, 0) <= 0 THEN 'unloaded' ELSE 'completed' END,
      updated_at = v_event_at
  WHERE cooker_operation_id = p_cooker_operation_id;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_total),
      activity_status = 'holding',
      unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_total),
      loading_process = CASE WHEN COALESCE(quantity, 0) - v_total <= 0 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN COALESCE(quantity, 0) - v_total <= 0 THEN NULL ELSE loading_variety END
  WHERE id = v_operation.cooker_id;

  -- Completing the unload releases the silos, then the arrivals are written to the movement record.
  UPDATE public.cooker_unload_batches
  SET status = 'completed', completed_at = v_event_at
  WHERE id = v_unload.id;

  INSERT INTO public.drying_events(
    unload_silo_id, qty, status, created_at, unloaded_at,
    process, variety, plant_batch_id, cooked_plant_batch_id
  )
  SELECT destination.target_silo_id, destination.quantity, 'unloaded', v_event_at, v_event_at,
    v_operation.process, v_variety, v_operation.plant_batch_id, v_unload.cooked_plant_batch_id
  FROM public.cooker_unload_destinations AS destination
  WHERE destination.cooker_unload_batch_id = v_unload.id AND destination.quantity > 0;

  UPDATE public.cooker_operations
  SET status = CASE WHEN COALESCE(v_remaining, 0) <= 0 THEN 'unloaded' ELSE 'completed' END,
      unload_completed_at = v_event_at,
      updated_at = v_event_at
  WHERE id = p_cooker_operation_id;

  RETURN true;
END;
$function$;
