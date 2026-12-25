-- Silos and Plant: the functions sent from the original project, with the Settings destination check kept.

CREATE OR REPLACE FUNCTION public.sync_completed_dryer_unload_metadata()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_process text;
  v_variety text;
BEGIN
  IF NEW.status <> 'completed' OR OLD.status IS NOT DISTINCT FROM NEW.status THEN
    RETURN NEW;
  END IF;

  SELECT NULLIF(trim(batch.process), ''), NULLIF(trim(batch.variety), '')
  INTO v_process, v_variety
  FROM public.dried_plant_batches AS batch
  WHERE batch.id = NEW.dried_plant_batch_id;

  IF v_process IS NULL OR v_variety IS NULL THEN
    SELECT COALESCE(v_process, MIN(NULLIF(trim(de.process), ''))),
           COALESCE(v_variety, MIN(NULLIF(trim(de.variety), '')))
    INTO v_process, v_variety
    FROM public.dried_plant_batch_sources AS source
    JOIN public.drying_events AS de ON de.plant_batch_id = source.plant_batch_id
    WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id;
  END IF;

  UPDATE public.storage_places
  SET loading_process = CASE
        WHEN COALESCE(NULLIF(trim(loading_process), ''), '') = '' THEN COALESCE(v_process, loading_process)
        ELSE loading_process
      END,
      loading_variety = CASE
        WHEN COALESCE(NULLIF(trim(loading_variety), ''), '') = '' THEN COALESCE(v_variety, loading_variety)
        ELSE loading_variety
      END
  WHERE id IN (
    SELECT target_silo_id FROM public.active_unload_destinations
    WHERE active_unload_batch_id = NEW.id
  );
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_cooker_issue_destination_activity()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE public.storage_places
  SET activity_status = CASE
        WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
        WHEN lower(trim(COALESCE(activity_status, ''))) IN ('cooking', 'unloading') THEN activity_status
        ELSE 'loading'
      END
  WHERE id = NEW.cooker_id;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at,
    metadata, created_by
  ) VALUES (
    NEW.cooker_id, 'loading_started', 'cooker_load', NEW.id,
    NEW.quantity, 'ton', NEW.source_paddy_silo_id, NEW.cooker_id, NEW.issued_at,
    jsonb_build_object('process', NEW.process, 'variety', NEW.source_variety), auth.uid()
  );

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.guard_cooker_destination_metadata()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_existing public.cooker_operations;
  v_place_name text;
BEGIN
  IF COALESCE((SELECT quantity FROM public.storage_places WHERE id = NEW.cooker_id), 0) <= 0 THEN
    RETURN NEW;
  END IF;

  SELECT name INTO v_place_name FROM public.storage_places WHERE id = NEW.cooker_id;

  SELECT * INTO v_existing
  FROM public.cooker_operations
  WHERE cooker_id = NEW.cooker_id
    AND status IN ('issued', 'cooking', 'completed', 'unloading')
    AND transfer_completed_at IS NULL
  ORDER BY issued_at DESC
  LIMIT 1;

  IF FOUND AND v_existing.source_variety IS NOT NULL
     AND NEW.source_variety IS NOT NULL
     AND v_existing.source_variety IS DISTINCT FROM NEW.source_variety THEN
    RAISE EXCEPTION '% already contains a different variety', COALESCE(v_place_name, 'This machine');
  END IF;
  IF FOUND AND v_existing.source_process IS NOT NULL
     AND NEW.source_process IS NOT NULL
     AND v_existing.source_process IS DISTINCT FROM NEW.source_process THEN
    RAISE EXCEPTION '% already contains a different source process', COALESCE(v_place_name, 'This machine');
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_cooking(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_event_at timestamptz := now();
  v_batch_number integer;
  v_batch_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT * INTO v_operation FROM public.cooker_operations WHERE id = p_cooker_operation_id FOR UPDATE;
  IF NOT FOUND OR v_operation.status <> 'cooking' THEN RAISE EXCEPTION 'Cooker operation is not cooking'; END IF;
  UPDATE public.cooker_runs SET ended_at = v_event_at WHERE cooker_operation_id = p_cooker_operation_id AND ended_at IS NULL;
  SELECT id INTO v_batch_id
  FROM public.cooked_plant_batches
  WHERE cooker_operation_id = p_cooker_operation_id;
  IF v_batch_id IS NULL THEN
    SELECT nextval('public.cooked_plant_batch_seq') INTO v_batch_number;
    INSERT INTO public.cooked_plant_batches(
      cooker_operation_id, paddy_batch_id, dried_plant_batch_id, batch_number, total_quantity,
      remaining_quantity, process, process_done, variety
    ) VALUES (
      p_cooker_operation_id, v_operation.paddy_batch_id, v_operation.dried_plant_batch_id, v_batch_number,
      v_operation.quantity, v_operation.quantity,
      v_operation.process, v_operation.process_done, COALESCE(v_operation.source_variety, 'Unknown')
    ) RETURNING id INTO v_batch_id;
  END IF;

  UPDATE public.cooker_operations SET status = 'completed', cooking_completed_at = v_event_at, updated_at = v_event_at WHERE id = p_cooker_operation_id;
  UPDATE public.storage_places
  SET activity_status = CASE
        WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading'
        WHEN COALESCE(loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding'
      END
  WHERE id = v_operation.cooker_id;
  RETURN true;
END;
$function$;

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
  v_machine public.storage_places;
  v_room numeric;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue grain';
  END IF;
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

  -- Every place this issue touches is locked in one fixed order, so two issues over the
  -- same places can never wait on each other.
  PERFORM 1 FROM public.storage_places
  WHERE id = p_equipment_id
     OR id IN (SELECT COALESCE(NULLIF(item.value->>'source_paddy_silo_id', '')::uuid,
                               NULLIF(item.value->>'source_silo_id', '')::uuid)
               FROM jsonb_array_elements(p_allocations) AS item)
  ORDER BY id
  FOR UPDATE;

  SELECT * INTO v_machine
  FROM public.storage_places
  WHERE id = p_equipment_id
    AND (type = v_place_type OR (v_equipment_type = 'cooker' AND type IN ('cooker', 'boiler')))
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Holding equipment not found';
  END IF;
  -- A place that is part of another movement still under way cannot take part in this one.
  PERFORM public.assert_storage_locations_available(ARRAY[p_equipment_id]);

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
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo')
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Source silo not found';
    END IF;
    PERFORM public.assert_storage_locations_available(ARRAY[v_source_silo_id]);
    PERFORM public.assert_transfer_allowed(v_source_silo_id, p_equipment_id);

    IF v_first_source_batch_id IS NULL THEN
      v_first_source_batch_id := v_source_batch_id;
      v_first_source_batch_type := v_source_batch_type;
      v_first_source_issue_id := v_source_issue_id;
      v_first_process := NULLIF(v_allocation->>'process', '');
    END IF;
    v_total_quantity := v_total_quantity + v_quantity;
  END LOOP;

  -- Each source must hold what is asked of it, after what earlier issues still waiting
  -- for Transfer Complete will take from it.
  FOR v_source IN
    SELECT place.name,
      COALESCE(place.quantity, (SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot
                                WHERE lot.godown_id = place.id), 0) AS quantity,
      asked.quantity AS asked,
      COALESCE((
        SELECT SUM(allocation.quantity)
        FROM public.plant_batch_source_allocations AS allocation
        WHERE allocation.source_silo_id = asked.source_silo_id
          AND (EXISTS (SELECT 1 FROM public.dryer_holding_entries AS holding
                       WHERE holding.plant_batch_id = allocation.plant_batch_id
                         AND holding.status = 'open' AND holding.transferred_at IS NULL)
            OR EXISTS (SELECT 1 FROM public.cooker_holding_entries AS holding
                       WHERE holding.plant_batch_id = allocation.plant_batch_id
                         AND holding.status = 'open' AND holding.transferred_at IS NULL))
      ), 0) AS reserved
    FROM (
      SELECT COALESCE(NULLIF(item.value->>'source_paddy_silo_id', '')::uuid,
                      NULLIF(item.value->>'source_silo_id', '')::uuid) AS source_silo_id,
             SUM(COALESCE(NULLIF(item.value->>'quantity', '')::numeric,
                          NULLIF(item.value->>'qty', '')::numeric)) AS quantity
      FROM jsonb_array_elements(p_allocations) AS item
      GROUP BY 1
    ) AS asked
    JOIN public.storage_places AS place ON place.id = asked.source_silo_id
  LOOP
    IF v_source.asked > v_source.quantity - v_source.reserved + 0.0001 THEN
      RAISE EXCEPTION 'Only % ton is free to issue from %',
        round(GREATEST(0, v_source.quantity - v_source.reserved), 3), v_source.name;
    END IF;
  END LOOP;

  -- The machine must have room, counting what is already on its way in.
  IF v_machine.capacity IS NOT NULL THEN
    v_room := v_machine.capacity - COALESCE(v_machine.quantity, 0) - COALESCE(v_machine.loading_qty_qtl, 0);
    IF v_total_quantity > v_room + 0.0001 THEN
      RAISE EXCEPTION '% has room for only % ton', v_machine.name, round(GREATEST(0, v_room), 3);
    END IF;
  END IF;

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
      v_source.quantity, 'ton', v_source.source_silo_id, p_equipment_id, v_event_at,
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
    v_total_quantity, 'ton',
    CASE WHEN array_length(v_source_ids, 1) = 1 THEN v_source_ids[1] ELSE NULL END,
    p_equipment_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('plant_batch_id', v_plant_batch_id, 'holding_entry_id', v_holding_id,
      'process', v_process, 'variety', v_variety, 'lifecycle_version', 'clean_v1')),
    auth.uid(), v_plant_batch_id
  );

  RETURN v_plant_batch_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_unload_cooker(p_cooker_operation_id uuid, p_allocations jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_batch public.cooked_plant_batches;
  v_item record;
  v_unload_id uuid;
  v_total numeric := 0;
  v_event_at timestamptz := now();
  v_batch_number integer;
  v_place public.storage_places;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = p_cooker_operation_id
  FOR UPDATE;

  IF NOT FOUND OR v_operation.status NOT IN ('issued', 'cooking', 'completed') THEN
    RAISE EXCEPTION 'Cooker operation is not ready to unload';
  END IF;

  SELECT * INTO v_batch
  FROM public.cooked_plant_batches
  WHERE cooker_operation_id = p_cooker_operation_id
    AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN
    SELECT nextval('public.cooked_plant_batch_seq') INTO v_batch_number;
    INSERT INTO public.cooked_plant_batches(
      cooker_operation_id,
      paddy_batch_id,
      dried_plant_batch_id,
      batch_number,
      total_quantity,
      remaining_quantity,
      process,
      process_done,
      variety
    ) VALUES (
      p_cooker_operation_id,
      v_operation.paddy_batch_id,
      v_operation.dried_plant_batch_id,
      v_batch_number,
      v_operation.quantity,
      v_operation.quantity,
      v_operation.process,
      v_operation.process_done,
      COALESCE(v_operation.source_variety, 'Unknown')
    )
    RETURNING * INTO v_batch;
  END IF;

  SELECT COALESCE(SUM((item->>'quantity')::numeric), 0)
  INTO v_total
  FROM jsonb_array_elements(p_allocations) item;

  IF v_total <= 0 OR v_total > v_batch.remaining_quantity + 0.0001 THEN
    RAISE EXCEPTION 'Cooker unload quantity is invalid';
  END IF;

  -- Every place this unload touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_operation.cooker_id
     OR id IN (SELECT NULLIF(item->>'destination_silo_id', '')::uuid FROM jsonb_array_elements(p_allocations) AS item)
  ORDER BY id
  FOR UPDATE;

  IF v_operation.status = 'cooking' THEN
    UPDATE public.cooker_runs
    SET ended_at = v_event_at
    WHERE cooker_operation_id = p_cooker_operation_id
      AND ended_at IS NULL;
  END IF;

  INSERT INTO public.cooker_unload_batches(
    cooked_plant_batch_id,
    cooker_operation_id,
    cooker_id,
    unload_quantity,
    started_at
  ) VALUES (
    v_batch.id,
    p_cooker_operation_id,
    v_operation.cooker_id,
    v_total,
    v_event_at
  )
  RETURNING id INTO v_unload_id;

  FOR v_item IN
    SELECT
      (item->>'destination_silo_id')::uuid AS destination_silo_id,
      (item->>'quantity')::numeric AS quantity
    FROM jsonb_array_elements(p_allocations) item
  LOOP
    IF v_item.destination_silo_id IS NULL OR COALESCE(v_item.quantity, 0) <= 0 THEN
      RAISE EXCEPTION 'Every unload destination needs a place and a quantity';
    END IF;
    SELECT * INTO v_place
    FROM public.storage_places
    WHERE id = v_item.destination_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo')
      AND id <> v_operation.cooker_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Invalid Cooker unload destination';
    END IF;
    PERFORM public.assert_transfer_allowed(v_operation.cooker_id, v_item.destination_silo_id);

    -- Room is checked before anything starts, counting loads already on their way in,
    -- so an unload can never start into a place that cannot take it.
    IF v_place.capacity IS NOT NULL
       AND COALESCE(v_place.quantity, 0) + COALESCE(v_place.loading_qty_qtl, 0) + v_item.quantity > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% has room for only % ton', v_place.name,
        round(GREATEST(v_place.capacity - COALESCE(v_place.quantity, 0) - COALESCE(v_place.loading_qty_qtl, 0), 0), 3);
    END IF;

    INSERT INTO public.cooker_unload_destinations(
      cooker_unload_batch_id,
      target_silo_id,
      quantity
    ) VALUES (
      v_unload_id,
      v_item.destination_silo_id,
      v_item.quantity
    );

    UPDATE public.storage_places
    SET activity_status = CASE
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          WHEN lower(trim(COALESCE(activity_status, ''))) = 'cooking' THEN activity_status
          ELSE 'loading' END,
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_item.quantity,
        loading_process = CASE WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) <= 0.0001
          THEN COALESCE(v_operation.process, loading_process) ELSE loading_process END,
        loading_variety = CASE WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) <= 0.0001
          THEN COALESCE(v_operation.source_variety, loading_variety) ELSE loading_variety END
    WHERE id = v_item.destination_silo_id;

    INSERT INTO public.storage_activity_events(
      physical_place_id,
      event_type,
      workflow_type,
      workflow_id,
      quantity,
      unit,
      source_place_id,
      destination_place_id,
      event_at,
      metadata,
      created_by
    ) VALUES (
      v_item.destination_silo_id,
      'loading_started',
      'cooker_unload',
      p_cooker_operation_id,
      v_item.quantity,
      'ton',
      v_operation.cooker_id,
      v_item.destination_silo_id,
      v_event_at,
      jsonb_build_object(
        'process', v_operation.process,
        'variety', v_operation.source_variety,
        'process_done', v_operation.process_done
      ),
      auth.uid()
    );
  END LOOP;

  UPDATE public.cooker_operations
  SET status = 'unloading',
      cooking_completed_at = COALESCE(cooking_completed_at, v_event_at),
      unload_started_at = v_event_at,
      updated_at = v_event_at
  WHERE id = p_cooker_operation_id;

  UPDATE public.storage_places
    SET activity_status = 'unloading',
      unloading_qty = COALESCE(unloading_qty, 0) + v_total
  WHERE id = v_operation.cooker_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id,
    event_type,
    workflow_type,
    workflow_id,
    quantity,
    unit,
    source_place_id,
    destination_place_id,
    event_at,
    created_by
  ) VALUES (
    v_operation.cooker_id,
    'unloading_started',
    'cooker_unload',
    p_cooker_operation_id,
    v_total,
    'ton',
    v_operation.cooker_id,
    NULL,
    v_event_at,
    auth.uid()
  );

  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_cooker_unload(p_cooker_operation_id uuid, p_allocations jsonb, p_godown_plans jsonb DEFAULT NULL::jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_plan jsonb;
  v_started timestamptz := clock_timestamp();
  v_unload_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  PERFORM public.start_unload_cooker(p_cooker_operation_id, p_allocations);
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'paddy')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, 0),
        NULLIF(v_plan->>'paddy_batch_id', '')::uuid,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Cooker unload')
      );
    END LOOP;
    -- The godown details are tied to this unload, so no other arrival can take them.
    SELECT unload.id INTO v_unload_id
    FROM public.cooker_unload_batches AS unload
    WHERE unload.cooker_operation_id = p_cooker_operation_id AND unload.status = 'transfer_pending'
    ORDER BY unload.started_at DESC
    LIMIT 1;
    UPDATE public.godown_arrival_plans AS plan
    SET workflow_type = 'cooker_unload', workflow_id = v_unload_id
    WHERE plan.workflow_id IS NULL
      AND v_unload_id IS NOT NULL
      AND plan.created_by IS NOT DISTINCT FROM auth.uid()
      AND plan.created_at >= v_started
      AND plan.godown_id IN (SELECT dest.target_silo_id FROM public.cooker_unload_destinations AS dest
                             WHERE dest.cooker_unload_batch_id = v_unload_id);
  END IF;
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_dryer_unloads(p_batches jsonb, p_godown_plans jsonb DEFAULT NULL::jsonb)
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_item jsonb;
  v_plan jsonb;
  v_ids text[] := ARRAY[]::text[];
  v_started timestamptz := clock_timestamp();
  v_row record;
  v_dest_id uuid;
  v_batch_id uuid;
  v_used uuid[] := ARRAY[]::uuid[];
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  IF jsonb_typeof(p_batches) IS DISTINCT FROM 'array' OR jsonb_array_length(p_batches) = 0 THEN
    RAISE EXCEPTION 'Choose a dryer batch to unload';
  END IF;
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_batches) LOOP
    v_ids := v_ids || public.start_unload_batch(
      (v_item->>'dried_batch_id')::uuid,
      NULLIF(v_item->>'unload_quantity', '')::numeric,
      v_item->'allocations'
    );
  END LOOP;
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'paddy')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, 0),
        NULLIF(v_plan->>'paddy_batch_id', '')::uuid,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Dryer unload')
      );
    END LOOP;
    -- Each set of godown details is tied to the unload it was entered for, one destination each.
    FOR v_row IN
      SELECT plan.id, plan.godown_id, plan.lot_number, plan.quantity
      FROM public.godown_arrival_plans AS plan
      WHERE plan.workflow_id IS NULL
        AND plan.created_by IS NOT DISTINCT FROM auth.uid()
        AND plan.created_at >= v_started
      ORDER BY plan.created_at, plan.id
    LOOP
      v_dest_id := NULL;
      SELECT dest.id, dest.active_unload_batch_id INTO v_dest_id, v_batch_id
      FROM public.active_unload_destinations AS dest
      WHERE dest.active_unload_batch_id::text = ANY(v_ids)
        AND dest.target_silo_id = v_row.godown_id
        AND NOT (dest.id = ANY(v_used))
      ORDER BY (dest.lot_number IS NOT DISTINCT FROM v_row.lot_number) DESC,
               abs(dest.quantity - v_row.quantity), dest.created_at, dest.id
      LIMIT 1;
      IF v_dest_id IS NOT NULL THEN
        v_used := v_used || v_dest_id;
        UPDATE public.godown_arrival_plans
        SET workflow_type = 'dryer_unload', workflow_id = v_batch_id
        WHERE id = v_row.id;
      END IF;
    END LOOP;
  END IF;
  RETURN v_ids;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_unload_batch(p_active_batch_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_active_batch record;
  v_destination record;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Not allowed';
  END IF;

  SELECT * INTO v_active_batch
  FROM public.active_unload_batches
  WHERE id = p_active_batch_id AND status = 'transfer_pending'
  FOR UPDATE;
  IF v_active_batch.id IS NULL THEN
    RAISE EXCEPTION 'Active unload batch not found or already completed';
  END IF;

  -- Every place this unload touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_active_batch.dryer_id
     OR id IN (SELECT target_silo_id FROM public.active_unload_destinations WHERE active_unload_batch_id = p_active_batch_id)
  ORDER BY id
  FOR UPDATE;

  FOR v_destination IN
    SELECT target_silo_id, quantity, lot_number
    FROM public.active_unload_destinations
    WHERE active_unload_batch_id = p_active_batch_id
  LOOP
    UPDATE public.storage_places
    SET loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_destination.quantity),
        activity_status = CASE
          WHEN COALESCE(loading_qty_qtl, 0) - v_destination.quantity > 0.0001 THEN activity_status
          WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading'
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          ELSE 'holding' END,
        -- An empty place that was only waiting for this load names no grain afterwards.
        loading_process = CASE
          WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_destination.quantity <= 0.0001
            THEN NULL ELSE loading_process END,
        loading_variety = CASE
          WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_destination.quantity <= 0.0001
            THEN NULL ELSE loading_variety END
    WHERE id = v_destination.target_silo_id;
    -- The godown details saved for this unload go with it.
    DELETE FROM public.godown_arrival_plans AS plan
    WHERE plan.godown_id = v_destination.target_silo_id
      AND plan.workflow_id IS NULL
      AND plan.source = 'Dryer unload'
      AND plan.lot_number IS NOT DISTINCT FROM v_destination.lot_number
      AND abs(plan.quantity - v_destination.quantity) < 0.0005;
    PERFORM public.release_storage_location_lock(v_destination.target_silo_id, 'dryer_unload', p_active_batch_id::text);
  END LOOP;
  PERFORM public.release_storage_location_lock(v_active_batch.dryer_id, 'dryer_unload', p_active_batch_id::text);
  DELETE FROM public.godown_arrival_plans WHERE workflow_id = p_active_batch_id;

  UPDATE public.storage_places
  SET unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_active_batch.unload_quantity),
      activity_status = CASE
        WHEN COALESCE(unloading_qty, 0) - v_active_batch.unload_quantity > 0.0001 THEN 'unloading'
        WHEN COALESCE(loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding'
      END,
      drying_status = CASE
        WHEN COALESCE(unloading_qty, 0) - v_active_batch.unload_quantity > 0.0001 THEN 'unloading'
        ELSE 'holding'
      END
  WHERE id = v_active_batch.dryer_id;

  -- Deductions and additions typed for this unload were never applied.
  DELETE FROM public.transfer_adjustments
  WHERE workflow_type = 'dryer_unload' AND workflow_id = p_active_batch_id AND status = 'draft';

  UPDATE public.dried_plant_batches
  SET transfer_pending_at = NULL, updated_at = now()
  WHERE id = v_active_batch.dried_plant_batch_id;

  DELETE FROM public.active_unload_destinations WHERE active_unload_batch_id = p_active_batch_id;
  DELETE FROM public.active_unload_batches WHERE id = p_active_batch_id;
  RETURN true;
END;
$function$;
