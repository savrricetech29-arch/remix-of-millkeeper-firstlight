CREATE OR REPLACE FUNCTION public.create_clean_issue_holding(p_equipment_type text, p_equipment_id uuid, p_allocations jsonb, p_process_done text DEFAULT NULL::text, p_dryer_source_allocations jsonb DEFAULT NULL::jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_issue_id uuid := gen_random_uuid();
  v_plant_batch_id uuid := gen_random_uuid();
  v_equipment_type text := lower(trim(p_equipment_type));
  -- A boiler is handled like a cooker; only the place type differs.
  v_place_type text := lower(trim(p_equipment_type));
  v_allocation jsonb;
  v_source_silo_id uuid;
  v_source_batch_id uuid;
  v_source_issue_id uuid;
  v_source_batch_type text;
  v_quantity numeric;
  v_total_quantity numeric := 0;
  v_first_process text;
  v_first_source_batch_id uuid;
  v_first_source_batch_type text;
  v_first_source_issue_id uuid;
  v_holding_id uuid;
  v_process text;
  v_variety text;
  v_event_at timestamptz := now();
  v_source record;
  v_source_ids uuid[];
  v_workflow text;
BEGIN
  IF v_equipment_type = 'boiler' THEN
    v_equipment_type := 'cooker';
  END IF;
  IF v_equipment_type NOT IN ('cooker', 'dryer') THEN
    RAISE EXCEPTION 'Unsupported holding equipment type';
  END IF;
  IF p_equipment_id IS NULL THEN
    RAISE EXCEPTION 'Holding equipment is required';
  END IF;
  IF jsonb_typeof(p_allocations) <> 'array' OR jsonb_array_length(p_allocations) = 0 THEN
    RAISE EXCEPTION 'At least one source allocation is required';
  END IF;
  IF v_equipment_type = 'cooker' AND p_process_done NOT IN ('steam', 'boiled') THEN
    RAISE EXCEPTION 'Cooker Process Done must be steam or boiled';
  END IF;

  PERFORM 1
  FROM public.storage_places
  WHERE id = p_equipment_id
    AND (type = v_place_type OR (v_equipment_type = 'cooker' AND type IN ('cooker', 'boiler')))
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Holding equipment not found';
  END IF;

  FOR v_allocation IN SELECT value FROM jsonb_array_elements(p_allocations)
  LOOP
    v_source_silo_id := NULLIF(v_allocation->>'source_paddy_silo_id', '')::uuid;
    IF v_source_silo_id IS NULL THEN
      v_source_silo_id := NULLIF(v_allocation->>'source_silo_id', '')::uuid;
    END IF;
    v_source_batch_id := COALESCE(
      NULLIF(v_allocation->>'paddy_batch_id', '')::uuid,
      NULLIF(v_allocation->>'plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'dried_plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'source_batch_id', '')::uuid
    );
    v_source_issue_id := COALESCE(
      NULLIF(v_allocation->>'paddy_issued_for_production_id', '')::uuid,
      NULLIF(v_allocation->>'source_issue_id', '')::uuid
    );
    v_source_batch_type := CASE
      WHEN NULLIF(v_allocation->>'paddy_batch_id', '') IS NOT NULL THEN 'paddy_batch'
      WHEN NULLIF(v_allocation->>'plant_batch_id', '') IS NOT NULL THEN 'plant_batch'
      WHEN NULLIF(v_allocation->>'dried_plant_batch_id', '') IS NOT NULL THEN 'dried_plant_batch'
      WHEN NULLIF(v_allocation->>'source_batch_id', '') IS NOT NULL
        THEN COALESCE(NULLIF(v_allocation->>'source_type', ''), 'source_batch')
      ELSE 'silo_allocation'
    END;
    v_quantity := COALESCE(
      NULLIF(v_allocation->>'quantity', '')::numeric,
      NULLIF(v_allocation->>'qty', '')::numeric
    );

    IF v_source_silo_id IS NULL OR COALESCE(v_quantity, 0) <= 0 THEN
      RAISE EXCEPTION 'Every source allocation requires a source silo and positive quantity';
    END IF;

    PERFORM 1
    FROM public.storage_places
    WHERE id = v_source_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Source silo not found';
    END IF;

    IF v_first_source_batch_id IS NULL THEN
      v_first_source_batch_id := v_source_batch_id;
      v_first_source_batch_type := v_source_batch_type;
      v_first_source_issue_id := v_source_issue_id;
      v_first_process := NULLIF(v_allocation->>'process', '');
    END IF;
    v_total_quantity := v_total_quantity + v_quantity;
  END LOOP;

  INSERT INTO public.plant_batches(
    id, drying_session_id, plant_batch_number, originating_issue_id,
    source_batch_type, source_batch_id, issued_quantity, lifecycle_version
  ) VALUES (
    v_plant_batch_id,
    'clean-issue-' || v_issue_id::text,
    nextval('public.plant_batch_seq'),
    v_first_source_issue_id,
    v_first_source_batch_type,
    v_first_source_batch_id,
    v_total_quantity,
    'clean_v1'
  );

  IF v_equipment_type = 'cooker' THEN
    INSERT INTO public.cooker_holding_entries(
      cooker_id, plant_batch_id, quantity, status, entered_at
    ) VALUES (
      p_equipment_id, v_plant_batch_id, v_total_quantity, 'open', now()
    )
    RETURNING id INTO v_holding_id;
  ELSE
    INSERT INTO public.dryer_holding_entries(
      dryer_id, plant_batch_id, quantity, status, entered_at
    ) VALUES (
      p_equipment_id, v_plant_batch_id, v_total_quantity, 'open', now()
    )
    RETURNING id INTO v_holding_id;
  END IF;

  FOR v_allocation IN SELECT value FROM jsonb_array_elements(p_allocations)
  LOOP
    v_source_silo_id := COALESCE(
      NULLIF(v_allocation->>'source_paddy_silo_id', '')::uuid,
      NULLIF(v_allocation->>'source_silo_id', '')::uuid
    );
    v_source_batch_id := COALESCE(
      NULLIF(v_allocation->>'paddy_batch_id', '')::uuid,
      NULLIF(v_allocation->>'plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'dried_plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'source_batch_id', '')::uuid
    );
    v_source_issue_id := COALESCE(
      NULLIF(v_allocation->>'paddy_issued_for_production_id', '')::uuid,
      NULLIF(v_allocation->>'source_issue_id', '')::uuid
    );
    v_source_batch_type := CASE
      WHEN NULLIF(v_allocation->>'paddy_batch_id', '') IS NOT NULL THEN 'paddy_batch'
      WHEN NULLIF(v_allocation->>'plant_batch_id', '') IS NOT NULL THEN 'plant_batch'
      WHEN NULLIF(v_allocation->>'dried_plant_batch_id', '') IS NOT NULL THEN 'dried_plant_batch'
      WHEN NULLIF(v_allocation->>'source_batch_id', '') IS NOT NULL
        THEN COALESCE(NULLIF(v_allocation->>'source_type', ''), 'source_batch')
      ELSE 'silo_allocation'
    END;
    v_quantity := COALESCE(
      NULLIF(v_allocation->>'quantity', '')::numeric,
      NULLIF(v_allocation->>'qty', '')::numeric
    );

    INSERT INTO public.plant_batch_source_allocations(
      plant_batch_id, source_silo_id, source_batch_type,
      source_batch_id, source_issue_id, quantity
    ) VALUES (
      v_plant_batch_id, v_source_silo_id, v_source_batch_type,
      v_source_batch_id, v_source_issue_id, v_quantity
    );
  END LOOP;

  -- From here until Transfer Complete the source silos read "Unloading" and the
  -- dryer or cooker reads "Loading"; the stock itself moves at Transfer Complete.
  v_workflow := CASE WHEN v_equipment_type = 'cooker' THEN 'cooker_load' ELSE 'issue_to_dryer' END;

  SELECT NULLIF(trim(pb.process), ''), NULLIF(trim(pb.variety), '')
  INTO v_process, v_variety
  FROM public.plant_batches AS pb
  WHERE pb.id = v_plant_batch_id;

  SELECT array_agg(DISTINCT allocation.source_silo_id)
  INTO v_source_ids
  FROM public.plant_batch_source_allocations AS allocation
  WHERE allocation.plant_batch_id = v_plant_batch_id;

  FOR v_source IN
    SELECT allocation.source_silo_id, SUM(allocation.quantity) AS quantity
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_plant_batch_id
    GROUP BY allocation.source_silo_id
  LOOP
    UPDATE public.storage_places
    SET activity_status = CASE
          WHEN COALESCE(NULLIF(lower(trim(activity_status)), ''), 'holding') = 'holding' THEN 'unloading'
          ELSE activity_status
        END,
        unloading_qty = COALESCE(unloading_qty, 0) + v_source.quantity
    WHERE id = v_source.source_silo_id;

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by, plant_batch_id
    ) VALUES (
      v_source.source_silo_id, 'unloading_started', v_workflow, v_holding_id,
      v_source.quantity, 'qtl', v_source.source_silo_id, p_equipment_id, v_event_at,
      jsonb_strip_nulls(jsonb_build_object('plant_batch_id', v_plant_batch_id, 'holding_entry_id', v_holding_id,
        'process', v_process, 'variety', v_variety, 'lifecycle_version', 'clean_v1')),
      auth.uid(), v_plant_batch_id
    );
  END LOOP;

  UPDATE public.storage_places
  SET activity_status = CASE
        WHEN dryer_operating_status = 'running' THEN activity_status
        WHEN COALESCE(NULLIF(lower(trim(activity_status)), ''), 'holding') = 'holding' THEN 'loading'
        ELSE activity_status
      END,
      loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_total_quantity
  WHERE id = p_equipment_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by, plant_batch_id
  ) VALUES (
    p_equipment_id, 'loading_started', v_workflow, v_holding_id,
    v_total_quantity, 'qtl',
    CASE WHEN array_length(v_source_ids, 1) = 1 THEN v_source_ids[1] ELSE NULL END,
    p_equipment_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('plant_batch_id', v_plant_batch_id, 'holding_entry_id', v_holding_id,
      'process', v_process, 'variety', v_variety, 'lifecycle_version', 'clean_v1')),
    auth.uid(), v_plant_batch_id
  );

  RETURN v_plant_batch_id;
END;
$function$;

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
  -- Cookers only steam; boilers only boil.
  SELECT CASE WHEN type = 'boiler' THEN 'boiled' ELSE 'steam' END
  INTO p_process_done
  FROM public.storage_places
  WHERE id = p_cooker_id;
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

  PERFORM 1 FROM public.storage_places WHERE id = p_cooker_id AND type IN ('cooker', 'boiler') FOR UPDATE;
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

CREATE OR REPLACE FUNCTION public.complete_cooker_issue(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_source record;
  v_source_qty numeric;
  v_cooker_qty numeric;
  v_cooker_capacity numeric;
  v_pending_source_qty numeric;
  v_pending_cooker_qty numeric;
  v_event_at timestamptz := now();
BEGIN
  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = p_cooker_operation_id
    AND status = 'issued'
    AND transfer_completed_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker issue is not pending transfer'; END IF;

  SELECT quantity, capacity INTO v_cooker_qty, v_cooker_capacity
  FROM public.storage_places
  WHERE id = v_operation.cooker_id AND type IN ('cooker', 'boiler')
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker not found'; END IF;

  SELECT COALESCE(SUM(operation.quantity), 0)
  INTO v_pending_cooker_qty
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = v_operation.cooker_id
    AND operation.status = 'issued'
    AND operation.transfer_completed_at IS NULL
    AND operation.id <> p_cooker_operation_id;
  IF v_cooker_capacity IS NOT NULL
     AND COALESCE(v_cooker_qty, 0) + v_pending_cooker_qty + v_operation.quantity > v_cooker_capacity THEN
    RAISE EXCEPTION 'Cooker does not have enough unreserved capacity';
  END IF;

  FOR v_source IN
    SELECT source_paddy_silo_id, quantity
    FROM public.cooker_operation_sources
    WHERE cooker_operation_id = p_cooker_operation_id
    ORDER BY source_paddy_silo_id
  LOOP
    SELECT quantity INTO v_source_qty
    FROM public.storage_places
    WHERE id = v_source.source_paddy_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Source Paddy Silo not found'; END IF;

    SELECT COALESCE(SUM(source.quantity), 0)
    INTO v_pending_source_qty
    FROM public.cooker_operation_sources AS source
    JOIN public.cooker_operations AS operation ON operation.id = source.cooker_operation_id
    WHERE source.source_paddy_silo_id = v_source.source_paddy_silo_id
      AND operation.status = 'issued'
      AND operation.transfer_completed_at IS NULL
      AND operation.id <> p_cooker_operation_id;
    IF COALESCE(v_source_qty, 0) < v_source.quantity
       OR COALESCE(v_source_qty, 0) - v_source.quantity < v_pending_source_qty THEN
      RAISE EXCEPTION 'Source Paddy Silo does not have enough quantity';
    END IF;

    UPDATE public.storage_places
    SET quantity = quantity - v_source.quantity, activity_status = 'holding'
    WHERE id = v_source.source_paddy_silo_id;

    INSERT INTO public.storage_activity_events (
      physical_place_id, event_type, workflow_type, workflow_id,
      quantity, unit, source_place_id, destination_place_id, event_at, metadata, created_by
    ) VALUES (
      v_source.source_paddy_silo_id, 'unloaded', 'cooker_load', p_cooker_operation_id,
      v_source.quantity, 'qtl', v_source.source_paddy_silo_id, v_operation.cooker_id,
      v_event_at, jsonb_build_object(
        'process', v_operation.process,
        'variety', v_operation.source_variety
      ), auth.uid()
    );
  END LOOP;

  UPDATE public.storage_places
  SET quantity = quantity + v_operation.quantity, activity_status = 'holding'
  WHERE id = v_operation.cooker_id;

  UPDATE public.cooker_operations
  SET transfer_completed_at = v_event_at, updated_at = v_event_at
  WHERE id = p_cooker_operation_id;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES (
    v_operation.cooker_id, 'loaded', 'cooker_load', p_cooker_operation_id,
    v_operation.quantity, 'qtl', NULL, v_operation.cooker_id, v_event_at,
    jsonb_build_object(
      'process', v_operation.process,
      'variety', v_operation.source_variety
    ), auth.uid()
  );
  RETURN true;
END;
$function$;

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
  WHERE id = v_holding.cooker_id AND type IN ('cooker', 'boiler')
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
        unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_allocation.quantity),
        -- Another transfer still leaving (or arriving at) this silo keeps its status.
        activity_status = CASE
          WHEN activity_status = 'loading' THEN 'loading'
          WHEN activity_status = 'unloading'
            AND COALESCE(unloading_qty, 0) - v_allocation.quantity > 0.0001 THEN 'unloading'
          ELSE 'holding'
        END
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
      loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_total_quantity),
      activity_status = CASE
        WHEN activity_status = 'cooking' THEN activity_status
        WHEN activity_status = 'loading'
          AND COALESCE(loading_qty_qtl, 0) - v_total_quantity > 0.0001 THEN 'loading'
        ELSE 'holding'
      END,
      loaded_at = v_event_at,
      loading_process = COALESCE(NULLIF(trim(v_plant_batch.process), ''), loading_process),
      loading_variety = COALESCE(NULLIF(trim(v_plant_batch.variety), ''), loading_variety)
  WHERE id = v_holding.cooker_id;

  RETURN true;
END;
$function$;
