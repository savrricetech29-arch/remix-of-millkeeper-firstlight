-- Review fixes: issuing into a dryer, cooker or boiler checks the caller, the stock, the room
-- and other movements under way; mill and cooker unloads check room on what arrives; the
-- activity log records tons, the unit every weight is stored in.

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
    SELECT place.name, COALESCE(place.quantity, 0) AS quantity, asked.quantity AS asked,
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
    v_room := v_machine.capacity - COALESCE(v_machine.quantity, 0)
      - CASE WHEN lower(trim(COALESCE(v_machine.activity_status, ''))) = 'loading'
             THEN COALESCE(v_machine.loading_qty_qtl, 0) ELSE 0 END;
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

CREATE OR REPLACE FUNCTION public.complete_mill_batch(p_mill_transfer_id uuid, p_destinations jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_kinds text[] := ARRAY['godown', 'paddy_silo', 'mill_paddy_silo', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo'];
  v_transfer public.mill_transfers;
  v_main public.mill_batch_sources;
  v_place public.storage_places;
  v_destination jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_event_at timestamptz := now();
  v_event_id uuid;
  v_places integer;
  v_types text[];
  v_excluded uuid[];
  v_net numeric;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can complete a Mill Batch';
  END IF;
  SELECT * INTO v_transfer FROM public.mill_transfers WHERE id = p_mill_transfer_id FOR UPDATE;
  IF NOT FOUND OR v_transfer.status <> 'issued' THEN
    RAISE EXCEPTION 'This Mill Batch is not going to the mill';
  END IF;
  IF jsonb_typeof(p_destinations) IS DISTINCT FROM 'array' OR jsonb_array_length(p_destinations) = 0 THEN
    RAISE EXCEPTION 'Choose where the rice is stored';
  END IF;
  SELECT count(DISTINCT destination->>'place_id'), COALESCE(SUM(COALESCE(NULLIF(destination->>'quantity', '')::numeric, 0)), 0)
  INTO v_places, v_total FROM jsonb_array_elements(p_destinations) AS destination;
  IF v_places <> jsonb_array_length(p_destinations) THEN
    RAISE EXCEPTION 'Each place can be chosen once';
  END IF;
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;
  IF v_total > v_transfer.quantity + 0.0001 THEN
    RAISE EXCEPTION 'Only % went into the mill for %', v_transfer.quantity, v_transfer.batch_number;
  END IF;

  SELECT * INTO v_main FROM public.mill_batch_sources
  WHERE mill_transfer_id = p_mill_transfer_id ORDER BY quantity DESC, created_at LIMIT 1;

  -- The places Settings allows from the Mill; rice silos until the mill chooses.
  SELECT rule.destination_types, rule.excluded_ids INTO v_types, v_excluded
  FROM public.transfer_destination_rules AS rule WHERE rule.source_type = 'mill';
  IF NOT FOUND THEN
    v_types := ARRAY['rice_silo'];
    v_excluded := '{}'::uuid[];
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id IN (SELECT NULLIF(destination->>'place_id', '')::uuid FROM jsonb_array_elements(p_destinations) AS destination)
  ORDER BY id FOR UPDATE;

  FOR v_destination IN SELECT value FROM jsonb_array_elements(p_destinations)
  LOOP
    v_qty := COALESCE(NULLIF(v_destination->>'quantity', '')::numeric, 0);
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'Enter a quantity for every place chosen';
    END IF;
    SELECT * INTO v_place FROM public.storage_places WHERE id = NULLIF(v_destination->>'place_id', '')::uuid;
    IF v_place.id IS NULL OR NOT (v_place.type = ANY (v_kinds)) THEN
      RAISE EXCEPTION 'This place cannot store rice from the mill';
    END IF;
    IF NOT (v_place.type = ANY (v_types)) OR v_place.id = ANY (COALESCE(v_excluded, '{}'::uuid[])) THEN
      RAISE EXCEPTION '% is not allowed from the Mill in Settings', v_place.name;
    END IF;
    PERFORM public.assert_storage_locations_available(ARRAY[v_place.id]);

    -- What arrives after the deductions and additions entered for this place.
    v_net := public.take_transfer_adjustments('mill', p_mill_transfer_id, v_place.id, v_qty,
      jsonb_build_object('source_place_id', v_transfer.source_silo_id, 'mill_transfer_id', p_mill_transfer_id));
    -- Room is checked on what arrives, so an addition cannot overfill the place.
    IF v_place.capacity IS NOT NULL AND COALESCE(v_place.quantity, 0) + v_net > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% does not have enough room left for % ton', v_place.name, v_net;
    END IF;

    -- Arrived from the mill; the MB name is the stored batch name and stays with the stock.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
      rice_stage
    ) VALUES (
      NULL, v_place.id, v_net, 'unloaded', v_event_at, v_event_at,
      v_transfer.process, NULLIF(v_transfer.variety, '—'), v_main.process_done, v_transfer.batch_number,
      v_main.plant_batch_id, v_main.dried_plant_batch_id, v_main.cooked_plant_batch_id,
      v_transfer.paddy_issued_for_production_id, 'unpolished'
    ) RETURNING id INTO v_event_id;

    IF v_place.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_place.id, v_transfer.batch_number, v_net)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Into a dryer, cooker or boiler it arrives as a load that machine can start.
    IF v_place.type IN ('dryer', 'cooker', 'boiler') THEN
      PERFORM public.receive_into_machine(
        v_place.id, v_net, v_transfer.source_silo_id,
        CASE WHEN v_main.cooked_plant_batch_id IS NOT NULL THEN 'cooked_plant_batch'
             WHEN v_main.dried_plant_batch_id IS NOT NULL THEN 'dried_plant_batch'
             ELSE 'paddy_batch' END,
        COALESCE(v_main.cooked_plant_batch_id, v_main.dried_plant_batch_id, v_transfer.paddy_batch_id),
        v_event_at
      );
    END IF;

    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net, loaded_at = v_event_at
    WHERE id = v_place.id;

    INSERT INTO public.mill_batch_destinations(mill_transfer_id, storage_place_id, quantity, arrival_event_id, created_at)
    VALUES (p_mill_transfer_id, v_place.id, v_net, v_event_id, v_event_at);

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by
    ) VALUES (
      v_place.id, 'loaded', 'issue_to_mill', p_mill_transfer_id, v_net, 'ton',
      v_transfer.source_silo_id, v_place.id, v_event_at,
      jsonb_build_object('source_name', 'Mill', 'batch_name', v_transfer.batch_number,
        'variety', v_transfer.variety, 'process', v_transfer.process), auth.uid()
    );
  END LOOP;

  UPDATE public.mill_transfers SET status = 'completed', completed_at = v_event_at WHERE id = p_mill_transfer_id;
  UPDATE public.storage_places SET activity_status = 'holding', unloading_qty = 0 WHERE id = v_transfer.source_silo_id;
  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES (
    v_transfer.source_silo_id, 'unloaded', 'issue_to_mill', p_mill_transfer_id, v_transfer.quantity, 'ton',
    v_transfer.source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name', 'Mill', 'batch_name', v_transfer.batch_number,
      'variety', v_transfer.variety, 'process', v_transfer.process), auth.uid()
  );
  RETURN true;
END;
$function$;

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
  v_net numeric;
  v_place public.storage_places;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can complete a cooker unload';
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
    -- What arrives after the deductions and additions entered on the active batch.
    v_net := public.take_transfer_adjustments('cooker_unload', v_unload.id, v_dest.target_silo_id, v_dest.quantity,
      jsonb_build_object('source_place_id', v_operation.cooker_id, 'cooker_operation_id', p_cooker_operation_id,
        'cooked_plant_batch_id', v_unload.cooked_plant_batch_id));
    -- Room is checked on what arrives, after the deductions and additions.
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_dest.target_silo_id FOR UPDATE;
    IF v_place.capacity IS NOT NULL AND COALESCE(v_place.quantity, 0) + v_net > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% does not have enough room left for % ton', v_place.name, v_net;
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net,
        -- Another load still on its way in keeps the place "Loading".
        activity_status = CASE
          WHEN COALESCE(loading_qty_qtl, 0) - v_dest.quantity > 0.0001 THEN activity_status
          ELSE 'holding'
        END,
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_dest.quantity),
        loaded_at = v_event_at,
        loading_process = COALESCE(v_operation.process, loading_process),
        loading_variety = COALESCE(v_variety, loading_variety)
    WHERE id = v_dest.target_silo_id;

    -- A godown keeps its grain by lot: the lot, product and variety come from the arrival plan.
    IF EXISTS (SELECT 1 FROM public.storage_places AS place WHERE place.id = v_dest.target_silo_id AND place.type = 'godown') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_dest.target_silo_id, '—', v_net)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl, updated_at = now();
    END IF;

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id,
      quantity, unit, source_place_id, destination_place_id, event_at,
      metadata, created_by, processing_load_id, output_batch_id
    ) VALUES (
      v_dest.target_silo_id, 'loaded', 'cooker_unload', p_cooker_operation_id,
      v_net, 'ton', v_operation.cooker_id, v_dest.target_silo_id,
      v_event_at,
      jsonb_build_object(
        'process', v_operation.process,
        'variety', v_variety,
        'process_done', v_process_done,
        'cooked_plant_batch_id', v_unload.cooked_plant_batch_id
      ),
      auth.uid(), p_cooker_operation_id, v_unload.cooked_plant_batch_id
    );

    -- Into a dryer, another cooker or a boiler: it arrives as a load that machine can start.
    PERFORM public.receive_into_machine(
      v_dest.target_silo_id, v_net, v_operation.cooker_id, 'cooked_plant_batch',
      v_unload.cooked_plant_batch_id, v_event_at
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

  -- The cooker's own card moves on from "Unloading" once the transfer is done.
  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, event_at,
    metadata, created_by, processing_load_id, output_batch_id
  ) VALUES (
    v_operation.cooker_id, 'unloaded', 'cooker_unload', p_cooker_operation_id,
    v_total, 'ton', v_operation.cooker_id, v_event_at,
    jsonb_build_object(
      'process', v_operation.process,
      'variety', v_variety,
      'process_done', v_process_done,
      'cooked_plant_batch_id', v_unload.cooked_plant_batch_id
    ),
    auth.uid(), p_cooker_operation_id, v_unload.cooked_plant_batch_id
  );

  -- Completing the unload releases the silos, then the arrivals are written to the movement record.
  UPDATE public.cooker_unload_batches
  SET status = 'completed', completed_at = v_event_at
  WHERE id = v_unload.id;

  INSERT INTO public.drying_events(
    unload_silo_id, qty, status, created_at, unloaded_at,
    process, variety, process_done, plant_batch_id, cooked_plant_batch_id
  )
  SELECT destination.target_silo_id, destination.quantity + COALESCE((
      SELECT SUM(CASE WHEN adjustment.direction = 'add' THEN adjustment.quantity ELSE -adjustment.quantity END)
      FROM public.transfer_adjustments AS adjustment
      WHERE adjustment.workflow_type = 'cooker_unload' AND adjustment.workflow_id = v_unload.id
        AND adjustment.destination_place_id = destination.target_silo_id AND adjustment.status = 'applied'), 0),
    'unloaded', v_event_at, v_event_at,
    v_operation.process, v_variety, v_process_done, v_operation.plant_batch_id, v_unload.cooked_plant_batch_id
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

-- Every other function that still logged 'qtl' as the unit of a weight stored in tons.
DO $do$
DECLARE
  v_function record;
BEGIN
  FOR v_function IN
    SELECT p.oid
    FROM pg_proc AS p
    JOIN pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prokind = 'f' AND p.prosrc LIKE '%''qtl''%'
  LOOP
    EXECUTE replace(pg_get_functiondef(v_function.oid), '''qtl''', '''ton''');
  END LOOP;
END;
$do$;
