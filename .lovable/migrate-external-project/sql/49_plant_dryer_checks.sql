-- Plant: staff checks, room-left checks and live status kept on Dryer issue and unload;
-- godown details saved in the same step as the unload that needs them.

CREATE OR REPLACE FUNCTION public.start_unload_batch(p_dried_batch_id uuid, p_unload_quantity numeric, p_allocations jsonb)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_active_batch_id uuid;
  v_batch public.dried_plant_batches;
  v_allocation record;
  v_sum_allocations numeric(12,3) := 0;
  v_pending numeric(12,3) := 0;
  v_remaining numeric(12,3);
  v_batch_process text;
  v_batch_variety text;
  v_event_at timestamptz := now();
  v_place public.storage_places;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch
  WHERE batch.id = p_dried_batch_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dried plant batch not found';
  END IF;

  IF COALESCE(p_unload_quantity, 0) <= 0 THEN
    RAISE EXCEPTION 'Unload quantity must be greater than zero';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.dryer_runs AS run
    WHERE run.dryer_id = v_batch.dryer_id AND run.ended_at IS NULL
  ) THEN
    RAISE EXCEPTION 'Stop the Dryer before unloading it';
  END IF;

  SELECT COALESCE(SUM((alloc->>'quantity')::numeric), 0)
  INTO v_sum_allocations
  FROM jsonb_array_elements(COALESCE(p_allocations, '[]'::jsonb)) AS alloc;
  IF ABS(v_sum_allocations - p_unload_quantity) > 0.0001 THEN
    RAISE EXCEPTION 'Allocated quantity (%) does not match unload quantity (%)', v_sum_allocations, p_unload_quantity;
  END IF;

  SELECT COALESCE(SUM(unload.unload_quantity), 0) INTO v_pending
  FROM public.active_unload_batches AS unload
  WHERE unload.dried_plant_batch_id = p_dried_batch_id AND unload.status = 'transfer_pending';

  v_remaining := COALESCE(v_batch.remaining_quantity, v_batch.total_quantity - COALESCE(v_batch.unloaded_quantity, 0)) - v_pending;
  IF p_unload_quantity > v_remaining + 0.0001 THEN
    RAISE EXCEPTION 'Only % is left in this batch to unload', GREATEST(v_remaining, 0);
  END IF;

  v_batch_process := NULLIF(trim(COALESCE(v_batch.process, '')), '');
  v_batch_variety := NULLIF(trim(COALESCE(v_batch.variety, '')), '');
  IF v_batch_process IS NULL OR v_batch_variety IS NULL THEN
    SELECT COALESCE(v_batch_process, MIN(NULLIF(trim(de.process), ''))),
           COALESCE(v_batch_variety, MIN(NULLIF(trim(de.variety), '')))
    INTO v_batch_process, v_batch_variety
    FROM public.dried_plant_batch_sources dpbs
    JOIN public.drying_events de ON de.plant_batch_id = dpbs.plant_batch_id
    WHERE dpbs.dried_plant_batch_id = p_dried_batch_id;
  END IF;

  INSERT INTO public.active_unload_batches (
    dried_plant_batch_id, dryer_id, status, unload_quantity, started_at
  ) VALUES (
    p_dried_batch_id, v_batch.dryer_id, 'transfer_pending', p_unload_quantity, v_event_at
  )
  RETURNING id INTO v_active_batch_id;

  FOR v_allocation IN
    SELECT
      (alloc->>'target_silo_id')::uuid AS target_silo_id,
      (alloc->>'quantity')::numeric AS quantity,
      NULLIF(trim(COALESCE(alloc->>'lot_number', '')), '') AS lot_number
    FROM jsonb_array_elements(COALESCE(p_allocations, '[]'::jsonb)) AS alloc
  LOOP
    IF v_allocation.target_silo_id IS NULL OR COALESCE(v_allocation.quantity, 0) <= 0 THEN
      RAISE EXCEPTION 'Every unload destination needs a silo and a quantity';
    END IF;
    IF v_allocation.target_silo_id = v_batch.dryer_id THEN
      RAISE EXCEPTION 'A Dryer cannot be unloaded into itself';
    END IF;

    -- Room left counts what is already on its way there, the same as the screen shows.
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_allocation.target_silo_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Unload destination not found';
    END IF;
    IF v_place.capacity IS NOT NULL
       AND COALESCE(v_place.quantity, 0) + COALESCE(v_place.loading_qty_qtl, 0) + v_allocation.quantity > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% has room for only % ton', v_place.name,
        round(GREATEST(v_place.capacity - COALESCE(v_place.quantity, 0) - COALESCE(v_place.loading_qty_qtl, 0), 0), 3);
    END IF;

    INSERT INTO public.active_unload_destinations (
      active_unload_batch_id, target_silo_id, quantity, lot_number
    ) VALUES (
      v_active_batch_id, v_allocation.target_silo_id, v_allocation.quantity, v_allocation.lot_number
    );

    UPDATE public.storage_places
    SET activity_status = 'loading',
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_allocation.quantity,
        loading_process = CASE WHEN COALESCE(quantity, 0) <= 0 THEN COALESCE(v_batch_process, loading_process) ELSE loading_process END,
        loading_variety = CASE WHEN COALESCE(quantity, 0) <= 0 THEN COALESCE(v_batch_variety, loading_variety) ELSE loading_variety END
    WHERE id = v_allocation.target_silo_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Unload destination not found';
    END IF;
  END LOOP;

  UPDATE public.dried_plant_batches
  SET transfer_pending_at = v_event_at, updated_at = v_event_at
  WHERE id = p_dried_batch_id;

  UPDATE public.storage_places
  SET drying_status = 'unloading',
      activity_status = 'unloading',
      unloading_qty = COALESCE(unloading_qty, 0) + p_unload_quantity
  WHERE id = v_batch.dryer_id;

  RETURN v_active_batch_id::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_unload_batch(p_active_batch_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_active_batch record;
  v_batch public.dried_plant_batches;
  v_dryer_id uuid;
  v_unload_quantity numeric(12,3);
  v_total_allocated numeric(12,3) := 0;
  v_new_unloaded numeric(12,3);
  v_new_remaining numeric(12,3);
  v_allocation record;
  v_target_silo record;
  v_source_issue_id uuid;
  v_plant_batch_id uuid;
  v_batch_process text;
  v_batch_variety text;
  v_event_at timestamptz := now();
  v_net numeric(12,3);
  v_place public.storage_places;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT * INTO v_active_batch
  FROM public.active_unload_batches
  WHERE id = p_active_batch_id AND status = 'transfer_pending'
  FOR UPDATE;
  IF v_active_batch.id IS NULL THEN
    RAISE EXCEPTION 'Active unload batch not found or already completed';
  END IF;

  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch
  WHERE batch.id = v_active_batch.dried_plant_batch_id
  FOR UPDATE;

  v_dryer_id := v_active_batch.dryer_id;
  v_unload_quantity := v_active_batch.unload_quantity;

  SELECT COALESCE(SUM(quantity), 0) INTO v_total_allocated
  FROM public.active_unload_destinations
  WHERE active_unload_batch_id = p_active_batch_id;
  IF ABS(v_total_allocated - v_unload_quantity) > 0.0001 THEN
    RAISE EXCEPTION 'Allocation total (%) does not match unload quantity (%)', v_total_allocated, v_unload_quantity;
  END IF;

  v_new_unloaded := COALESCE(v_batch.unloaded_quantity, 0) + v_total_allocated;
  IF v_new_unloaded > COALESCE(v_batch.total_quantity, 0) + 0.0001 THEN
    RAISE EXCEPTION 'Cannot unload more than the batch holds';
  END IF;
  v_new_remaining := GREATEST(0, COALESCE(v_batch.total_quantity, 0) - v_new_unloaded);

  SELECT source.plant_batch_id INTO v_plant_batch_id
  FROM public.dried_plant_batch_sources AS source
  WHERE source.dried_plant_batch_id = v_batch.id AND source.plant_batch_id IS NOT NULL
  ORDER BY source.created_at, source.id
  LIMIT 1;

  SELECT issue.id INTO v_source_issue_id
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batch_source_allocations AS allocation ON allocation.plant_batch_id = source.plant_batch_id
  JOIN public.paddy_issued_for_production AS issue ON issue.id = allocation.source_issue_id
  WHERE source.dried_plant_batch_id = v_batch.id
  ORDER BY allocation.created_at
  LIMIT 1;

  v_batch_process := NULLIF(trim(COALESCE(v_batch.process, '')), '');
  v_batch_variety := NULLIF(trim(COALESCE(v_batch.variety, '')), '');
  IF v_batch_process IS NULL OR v_batch_variety IS NULL OR v_source_issue_id IS NULL THEN
    SELECT COALESCE(v_source_issue_id, de.paddy_issued_for_production_id),
           COALESCE(v_batch_process, NULLIF(trim(de.process), '')),
           COALESCE(v_batch_variety, NULLIF(trim(de.variety), ''))
    INTO v_source_issue_id, v_batch_process, v_batch_variety
    FROM public.dried_plant_batch_sources dpbs
    JOIN public.drying_events de ON de.plant_batch_id = dpbs.plant_batch_id
    WHERE dpbs.dried_plant_batch_id = v_batch.id
    ORDER BY (de.paddy_issued_for_production_id IS NULL), de.created_at
    LIMIT 1;
  END IF;

  FOR v_allocation IN
    SELECT aud.id, aud.target_silo_id, aud.quantity, aud.lot_number
    FROM public.active_unload_destinations aud
    WHERE aud.active_unload_batch_id = p_active_batch_id
    ORDER BY aud.created_at, aud.id
  LOOP
    -- What arrives after the deductions and additions entered on the active batch.
    v_net := public.take_transfer_adjustments('dryer_unload', p_active_batch_id, v_allocation.target_silo_id, v_allocation.quantity,
      jsonb_build_object('source_place_id', v_dryer_id, 'dried_plant_batch_id', v_batch.id));
    -- Last check of the room left, after the deductions and additions.
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_allocation.target_silo_id FOR UPDATE;
    IF v_place.capacity IS NOT NULL
       AND COALESCE(v_place.quantity, 0) + v_net > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% has room for only % ton. Lower the quantity or cancel this unload.', v_place.name,
        round(GREATEST(v_place.capacity - COALESCE(v_place.quantity, 0), 0), 3);
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net,
        -- Another load still on its way in, grain still leaving, or a running dryer keeps its status.
        activity_status = CASE
          WHEN COALESCE(loading_qty_qtl, 0) - v_allocation.quantity > 0.0001 THEN 'loading'
          WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading'
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          ELSE 'holding'
        END,
        loaded_at = v_event_at,
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_allocation.quantity),
        loading_process = COALESCE(v_batch_process, loading_process),
        loading_variety = COALESCE(v_batch_variety, loading_variety),
        drying_status = CASE
          WHEN COALESCE(unloading_qty, 0) > 0.0001
            OR (type = 'dryer' AND dryer_operating_status = 'running') THEN drying_status
          ELSE 'holding'
        END
    WHERE id = v_allocation.target_silo_id
    RETURNING * INTO v_target_silo;

    IF v_target_silo.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_allocation.target_silo_id, COALESCE(v_allocation.lot_number, '—'), v_net)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Movement record the Silos and Plant screens read: dried paddy arrived in this silo.
    INSERT INTO public.drying_events (
      dryer_id, paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      paddy_issued_for_production_id, process, variety, plant_batch_id, dried_plant_batch_id
    ) VALUES (
      v_dryer_id, NULL, v_allocation.target_silo_id, v_net, 'unloaded',
      v_event_at, v_event_at, v_source_issue_id, v_batch_process, v_batch_variety,
      v_plant_batch_id, v_batch.id
    );

    -- Into another dryer, a cooker or a boiler: it arrives as a load that machine can start.
    PERFORM public.receive_into_machine(
      v_allocation.target_silo_id, v_net, v_dryer_id, 'dried_plant_batch', v_batch.id, v_event_at
    );
  END LOOP;

  UPDATE public.dried_plant_batches
  SET unloaded_quantity = v_new_unloaded,
      remaining_quantity = v_new_remaining,
      status = CASE WHEN v_new_remaining <= 0 THEN 'completed' ELSE 'active' END,
      transfer_pending_at = NULL,
      transfer_completed_at = v_event_at,
      completed_at = CASE WHEN v_new_remaining <= 0 THEN v_event_at ELSE completed_at END,
      updated_at = v_event_at
  WHERE id = v_batch.id;

  PERFORM public.reconcile_dryer_storage_quantity(v_dryer_id);

  UPDATE public.storage_places AS place
  SET -- Another unload still leaving this dryer, or a load on its way in, keeps its status.
      activity_status = CASE
        WHEN COALESCE(place.unloading_qty, 0) - v_total_allocated > 0.0001 THEN 'unloading'
        WHEN COALESCE(place.loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding'
      END,
      drying_status = CASE
        WHEN COALESCE(place.unloading_qty, 0) - v_total_allocated > 0.0001 THEN 'unloading'
        ELSE 'holding'
      END,
      unloading_qty = GREATEST(0, COALESCE(place.unloading_qty, 0) - v_total_allocated),
      loading_process = CASE WHEN COALESCE(place.quantity, 0) <= 0 THEN NULL ELSE place.loading_process END,
      loading_variety = CASE WHEN COALESCE(place.quantity, 0) <= 0 THEN NULL ELSE place.loading_variety END
  WHERE place.id = v_dryer_id;

  UPDATE public.active_unload_batches
  SET status = 'completed', completed_at = v_event_at, updated_at = v_event_at
  WHERE id = p_active_batch_id;

  RETURN true;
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
          ELSE 'holding' END
    WHERE id = v_destination.target_silo_id;
    -- The godown details saved for this unload go with it.
    DELETE FROM public.godown_arrival_plans AS plan
    WHERE plan.godown_id = v_destination.target_silo_id
      AND plan.source = 'Dryer unload'
      AND plan.lot_number IS NOT DISTINCT FROM v_destination.lot_number
      AND abs(plan.quantity - v_destination.quantity) < 0.0005;
    PERFORM public.release_storage_location_lock(v_destination.target_silo_id, 'dryer_unload', p_active_batch_id::text);
  END LOOP;
  PERFORM public.release_storage_location_lock(v_active_batch.dryer_id, 'dryer_unload', p_active_batch_id::text);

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

  UPDATE public.dried_plant_batches
  SET transfer_pending_at = NULL, updated_at = now()
  WHERE id = v_active_batch.dried_plant_batch_id;

  DELETE FROM public.active_unload_destinations WHERE active_unload_batch_id = p_active_batch_id;
  DELETE FROM public.active_unload_batches WHERE id = p_active_batch_id;
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_drying_batch(p_session_id text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_silo_qty numeric;
  v_current_silo_qty numeric;
  v_event record;
  v_event_at timestamptz := now();
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.drying_events de
    LEFT JOIN public.storage_places source_place
      ON source_place.id = de.paddy_silo_id
    LEFT JOIN public.storage_places destination_place
      ON destination_place.id = de.dryer_id
    WHERE de.drying_session_id = p_session_id
      AND de.status = 'issued'
      AND (
        source_place.id IS NULL
        OR source_place.drying_session_id IS DISTINCT FROM p_session_id
        OR source_place.activity_status IS DISTINCT FROM 'unloading'
        OR destination_place.id IS NULL
        OR destination_place.drying_session_id IS DISTINCT FROM p_session_id
        OR destination_place.activity_status IS DISTINCT FROM 'loading'
      )
  ) THEN
    RAISE EXCEPTION 'Drying session % is no longer the current activity for all locations', p_session_id;
  END IF;

  FOR v_event IN
    SELECT DISTINCT de.paddy_silo_id, de.dryer_id, de.qty, de.plant_batch_id
    FROM public.drying_events de
    WHERE de.drying_session_id = p_session_id
      AND de.status = 'issued'
  LOOP
    SELECT sp.quantity
    INTO v_current_silo_qty
    FROM public.storage_places sp
    WHERE sp.id = v_event.paddy_silo_id;

    v_silo_qty := v_event.qty;
    IF v_current_silo_qty < v_silo_qty THEN
      RAISE EXCEPTION 'Paddy silo % does not have enough quantity. Required: %, Available: %',
        v_event.paddy_silo_id, v_silo_qty, v_current_silo_qty;
    END IF;

    UPDATE public.storage_places sp
    SET quantity = sp.quantity - v_silo_qty,
        activity_status = CASE WHEN COALESCE(sp.loading_qty_qtl, 0) > 0.0001 THEN 'loading' ELSE 'holding' END,
        drying_status = 'holding',
        drying_completed_at = v_event_at,
        drying_completed_by = auth.uid(),
        drying_qty = NULL,
        drying_session_id = NULL,
        drying_started_at = NULL,
        drying_started_by = NULL
    WHERE sp.id = v_event.paddy_silo_id
      AND sp.drying_session_id = p_session_id
      AND sp.activity_status = 'unloading';

    UPDATE public.storage_places sp
    SET quantity = sp.quantity + v_silo_qty,
        activity_status = CASE WHEN COALESCE(sp.unloading_qty, 0) > 0.0001 THEN 'unloading' ELSE 'holding' END,
        drying_status = 'holding',
        drying_completed_at = v_event_at,
        drying_completed_by = auth.uid(),
        drying_qty = NULL
    WHERE sp.id = v_event.dryer_id
      AND sp.drying_session_id = p_session_id
      AND sp.activity_status = 'loading';

    INSERT INTO public.storage_activity_events (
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
    ) VALUES
      (
        v_event.paddy_silo_id,
        'unloaded',
        'issue_to_dryer',
        v_event.plant_batch_id,
        v_silo_qty,
        'ton',
        v_event.paddy_silo_id,
        v_event.dryer_id,
        v_event_at,
        auth.uid()
      ),
      (
        v_event.dryer_id,
        'loaded',
        'issue_to_dryer',
        v_event.plant_batch_id,
        v_silo_qty,
        'ton',
        v_event.paddy_silo_id,
        v_event.dryer_id,
        v_event_at,
        auth.uid()
      );

    UPDATE public.drying_events de
    SET status = 'unloaded',
        unloaded_at = v_event_at
    WHERE de.drying_session_id = p_session_id
      AND de.paddy_silo_id = v_event.paddy_silo_id
      AND de.dryer_id = v_event.dryer_id
      AND de.status = 'issued';
  END LOOP;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_clean_dryer_transfer(p_holding_entry_id uuid)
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
  v_net numeric;
  v_order integer := 0;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT holding.* INTO v_holding
  FROM public.dryer_holding_entries AS holding
  WHERE holding.id = p_holding_entry_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dryer holding entry not found or already completed';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.dryer_id AND type = 'dryer'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Dryer not found'; END IF;

  SELECT pb.* INTO v_plant_batch FROM public.plant_batches AS pb WHERE pb.id = v_holding.plant_batch_id;

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity, allocation.source_issue_id
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
    v_order := v_order + 1;
    SELECT place.quantity INTO v_source_quantity
    FROM public.storage_places AS place
    WHERE place.id = v_allocation.source_silo_id
      AND place.type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo')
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
    IF EXISTS (SELECT 1 FROM public.storage_places AS place
               WHERE place.id = v_allocation.source_silo_id AND place.type IN ('godown', 'godown_silos')) THEN
      PERFORM public.take_from_godown_lots(v_allocation.source_silo_id, v_allocation.quantity);
    END IF;
    v_total_quantity := v_total_quantity + v_allocation.quantity;

    -- Movement record the Silos and Plant screens read: paddy left this silo for the dryer.
    INSERT INTO public.drying_events(
      dryer_id, paddy_silo_id, qty, status, created_at, unloaded_at,
      drying_session_id, plant_batch_id, process, variety,
      paddy_issued_for_production_id, silo_selection_order, dryer_selection_order
    ) VALUES (
      v_holding.dryer_id, v_allocation.source_silo_id, v_allocation.quantity, 'unloaded',
      v_event_at, v_event_at, v_plant_batch.drying_session_id, v_holding.plant_batch_id,
      v_plant_batch.process, v_plant_batch.variety,
      (SELECT issue.id FROM public.paddy_issued_for_production AS issue WHERE issue.id = v_allocation.source_issue_id),
      v_order, 1
    );

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by, plant_batch_id
    ) VALUES
    (
      v_allocation.source_silo_id, 'unloaded', 'issue_to_dryer', v_holding.id,
      v_allocation.quantity, 'ton', v_allocation.source_silo_id, v_holding.dryer_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    ),
    (
      v_holding.dryer_id, 'loaded', 'issue_to_dryer', v_holding.id,
      v_allocation.quantity, 'ton', v_allocation.source_silo_id, v_holding.dryer_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    );
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  -- What the machine holds after the deductions and additions entered on the active batch.
  v_net := public.take_transfer_adjustments('issue_to_dryer', v_holding.id, v_holding.dryer_id, v_total_quantity,
    jsonb_build_object('plant_batch_id', v_holding.plant_batch_id));

  UPDATE public.dryer_holding_entries
  SET transferred_at = v_event_at, quantity = v_net
  WHERE id = v_holding.id;

  UPDATE public.storage_places AS place
  SET quantity = COALESCE(place.quantity, 0) + v_net,
      loading_qty_qtl = GREATEST(0, COALESCE(place.loading_qty_qtl, 0) - v_total_quantity),
      activity_status = CASE
        WHEN place.dryer_operating_status = 'running' THEN place.activity_status
        WHEN place.activity_status = 'loading'
          AND COALESCE(place.loading_qty_qtl, 0) - v_total_quantity > 0.0001 THEN 'loading'
        ELSE 'holding'
      END,
      drying_status = 'holding',
      loaded_at = v_event_at,
      loading_process = COALESCE(meta.process, place.loading_process),
      loading_variety = COALESCE(meta.variety, place.loading_variety)
  FROM (SELECT m.process, m.variety FROM public.dryer_holding_metadata(v_holding.dryer_id, v_holding.id) AS m) AS meta
  WHERE place.id = v_holding.dryer_id;

  RETURN true;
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

  IF v_total <= 0 OR v_total > v_batch.remaining_quantity THEN
    RAISE EXCEPTION 'Cooker unload quantity is invalid';
  END IF;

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
    PERFORM 1
    FROM public.storage_places
    WHERE id = v_item.destination_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo')
      AND id <> v_operation.cooker_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Invalid Cooker unload destination';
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
    SET activity_status = 'loading',
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_item.quantity,
        loading_process = COALESCE(v_operation.process, loading_process),
        loading_variety = COALESCE(v_operation.source_variety, loading_variety),
        loaded_at = v_event_at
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


-- Start one or more Dryer unloads together with the godown details they need: all of it
-- is saved, or none of it.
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
  END IF;
  RETURN v_ids;
END;
$function$;

-- Start a Cooker or Boiler unload together with the godown details it needs.
CREATE OR REPLACE FUNCTION public.start_cooker_unload(p_cooker_operation_id uuid, p_allocations jsonb, p_godown_plans jsonb DEFAULT NULL::jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_plan jsonb;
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
  END IF;
  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.start_dryer_unloads(jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_dryer_unloads(jsonb, jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.start_cooker_unload(uuid, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_cooker_unload(uuid, jsonb, jsonb) TO authenticated, service_role;
