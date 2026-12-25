-- Paddy Intake: unload start and completion checks.
-- 1. start_direct_to_plant_unload refuses a busy place (any activity, a running dryer, a
--    cooking cooker or boiler), a place held by another movement, and counts grain already
--    on its way in when working out the room left.
-- 2. complete_paddy_intake checks staff, refuses a second completion, and saves the purchase
--    rate and the godown arrival plans inside the same transaction.
-- 3. assert_storage_locations_available names the place instead of printing its id.

CREATE OR REPLACE FUNCTION public.assert_storage_locations_available(p_storage_place_ids uuid[])
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_name text;
BEGIN
  SELECT COALESCE(sp.name, held.storage_place_id::text) INTO v_name
  FROM public.storage_location_locks AS held
  LEFT JOIN public.storage_places AS sp ON sp.id = held.storage_place_id
  WHERE held.storage_place_id = ANY(p_storage_place_ids)
  LIMIT 1;
  IF v_name IS NOT NULL THEN
    RAISE EXCEPTION '% is already involved in an active movement', v_name;
  END IF;
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_direct_to_plant_unload(p_intake_id uuid, p_place_ids uuid[], p_batti_id uuid DEFAULT NULL::uuid, p_process text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_intake public.paddy_intakes%ROWTYPE;
  v_batch public.paddy_batches%ROWTYPE;
  v_place public.storage_places%ROWTYPE;
  v_process text := NULLIF(lower(trim(COALESCE(p_process, ''))), '');
  v_phase text;
  v_left numeric;
  v_free numeric;
  v_take numeric;
  v_dests jsonb := '[]'::jsonb;
  v_names text[] := ARRAY[]::text[];
  v_first uuid;
  v_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can start an unload';
  END IF;
  SELECT * INTO v_intake FROM public.paddy_intakes WHERE id = p_intake_id FOR UPDATE;
  IF v_intake.id IS NULL THEN RAISE EXCEPTION 'Paddy intake not found'; END IF;
  IF v_intake.unload_completed_at IS NOT NULL THEN RAISE EXCEPTION 'This unload is already completed'; END IF;
  IF v_intake.unload_started_at IS NOT NULL THEN RAISE EXCEPTION 'Unloading has already started for this truck'; END IF;
  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = v_intake.batch_id FOR UPDATE;
  IF v_batch.id IS NULL THEN RAISE EXCEPTION 'Paddy batch not found'; END IF;
  IF v_batch.storage_choice = 'stored' THEN RAISE EXCEPTION 'This truck is stored directly, not sent to the plant'; END IF;
  IF v_process IS NULL THEN RAISE EXCEPTION 'Select the actual process before starting unload'; END IF;
  IF COALESCE(array_length(p_place_ids, 1), 0) = 0 THEN RAISE EXCEPTION 'Select where to unload'; END IF;

  v_left := COALESCE(v_intake.gross_weight_qtl, 0);
  FOREACH v_id IN ARRAY p_place_ids LOOP
    EXIT WHEN v_left <= 0.0001;
    CONTINUE WHEN v_dests @> jsonb_build_array(jsonb_build_object('place_id', v_id));
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_id FOR UPDATE;
    IF v_place.id IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
    -- The same reading of "busy" as the cards: the activity, else the drying status.
    v_phase := lower(trim(COALESCE(NULLIF(trim(COALESCE(v_place.activity_status, '')), ''), v_place.drying_status, '')));
    IF v_phase NOT IN ('', 'holding', 'empty', 'available') THEN
      RAISE EXCEPTION '% is busy (%). Wait until it is free.', v_place.name, replace(v_phase, '_', ' ');
    END IF;
    IF v_place.type = 'dryer' AND v_place.dryer_operating_status = 'running' THEN
      RAISE EXCEPTION '% is busy (drying). Wait until it is free.', v_place.name;
    END IF;
    IF v_place.type IN ('cooker', 'boiler') AND EXISTS (
      SELECT 1 FROM public.cooker_operations AS op WHERE op.cooker_id = v_place.id AND op.status = 'cooking'
    ) THEN
      RAISE EXCEPTION '% is busy (running). Wait until it is free.', v_place.name;
    END IF;
    IF EXISTS (SELECT 1 FROM public.storage_location_locks AS held WHERE held.storage_place_id = v_place.id) THEN
      RAISE EXCEPTION '% is part of another movement that is not finished yet', v_place.name;
    END IF;
    -- Grain already on its way in takes its room too.
    v_free := CASE WHEN v_place.capacity IS NULL THEN v_left
      ELSE GREATEST(0, v_place.capacity - COALESCE(v_place.quantity, 0) - COALESCE(v_place.loading_qty_qtl, 0)) END;
    v_take := round(LEAST(v_left, v_free), 3);
    CONTINUE WHEN v_take <= 0;
    UPDATE public.storage_places
    SET activity_status = 'loading', loading_started_at = now(), loading_started_by = auth.uid(),
        loading_issue_id = NULL, loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_take, loading_batti_id = p_batti_id,
        loading_process = v_process, loading_variety = NULLIF(trim(COALESCE(v_batch.variety, '')), '')
    WHERE id = v_id;
    v_dests := v_dests || jsonb_build_array(jsonb_build_object('place_id', v_id, 'quantity', v_take));
    v_names := v_names || v_place.name;
    v_first := COALESCE(v_first, v_id);
    v_left := v_left - v_take;
  END LOOP;
  IF v_left > 0.0001 THEN
    RAISE EXCEPTION 'The selected places cannot hold this truck: % ton has nowhere to go. Select more places.', round(v_left, 3);
  END IF;

  UPDATE public.paddy_intakes
  SET unload_started_at = now(), batti_id = p_batti_id, paddy_silo_id = v_first, unload_destinations = v_dests
  WHERE id = p_intake_id;
  UPDATE public.paddy_batches
  SET process = v_process, location = array_to_string(v_names, ', ')
  WHERE id = v_batch.id;
  RETURN v_dests;
END;
$function$;

DROP FUNCTION IF EXISTS public.complete_paddy_intake(uuid, numeric, numeric, text, integer, text, text, text, uuid, uuid, uuid, text);

CREATE OR REPLACE FUNCTION public.complete_paddy_intake(p_intake_id uuid, p_tare numeric, p_deduction numeric, p_bag_size text DEFAULT NULL::text, p_number_of_bags integer DEFAULT NULL::integer, p_lot_number text DEFAULT NULL::text, p_remarks text DEFAULT NULL::text, p_process text DEFAULT 'raw rice'::text, p_batti_id uuid DEFAULT NULL::uuid, p_paddy_silo_id uuid DEFAULT NULL::uuid, p_start_location_id uuid DEFAULT NULL::uuid, p_storage_image_url text DEFAULT NULL::text, p_purchase_rate numeric DEFAULT NULL::numeric, p_set_purchase_rate boolean DEFAULT false, p_godown_plans jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_intake public.paddy_intakes%ROWTYPE;
  v_batch public.paddy_batches%ROWTYPE;
  v_is_stored_direct boolean;
  v_selected_silo_id uuid;
  v_physical_qty numeric;
  v_payable_qty numeric;
  v_current_qty numeric;
  v_capacity numeric;
  v_new_issue_id uuid;
  v_batch_issue_name text;
  v_current_email text;
  -- The places chosen at Start Unloading; when present they replace the single silo below.
  v_dests jsonb;
  v_many boolean;
  v_dest record;
  v_count integer;
  v_left numeric;
  v_take numeric;
  v_received numeric;
  v_landed jsonb := '[]'::jsonb;
  v_extra numeric := 0;
  v_place_name text;
  v_store_id uuid;
  v_store_type text;
  v_lot text;
  v_plan jsonb;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can complete an unload';
  END IF;

  SELECT * INTO v_intake
  FROM public.paddy_intakes
  WHERE id = p_intake_id
  FOR UPDATE;

  IF v_intake.id IS NULL THEN
    RAISE EXCEPTION 'Paddy intake not found';
  END IF;
  IF v_intake.unload_completed_at IS NOT NULL THEN
    RAISE EXCEPTION 'This unload is already completed';
  END IF;

  SELECT * INTO v_batch
  FROM public.paddy_batches
  WHERE id = v_intake.batch_id
  FOR UPDATE;

  IF v_batch.id IS NULL THEN
    RAISE EXCEPTION 'Paddy batch not found';
  END IF;

  v_physical_qty := GREATEST(0, COALESCE(v_intake.gross_weight_qtl, 0) - COALESCE(p_tare, 0));

  -- What goes into each godown (lot, product, variety) is saved in this same step, so a
  -- completion that fails leaves no plan behind.
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'paddy')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, v_physical_qty),
        v_batch.id,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Truck intake')
      );
    END LOOP;
  END IF;
  v_payable_qty := GREATEST(0, v_physical_qty - COALESCE(p_deduction, 0));
  v_is_stored_direct := v_batch.storage_choice = 'stored';
  v_dests := v_intake.unload_destinations;
  v_many := NOT v_is_stored_direct AND v_dests IS NOT NULL
    AND jsonb_typeof(v_dests) = 'array' AND jsonb_array_length(v_dests) > 0;
  v_selected_silo_id := CASE
    WHEN v_is_stored_direct THEN p_paddy_silo_id
    WHEN v_many THEN v_intake.paddy_silo_id
    ELSE COALESCE(p_paddy_silo_id, p_start_location_id)
  END;

  UPDATE public.paddy_batches
  SET net_quantity_qtl = v_physical_qty,
      remaining_qtl = v_physical_qty,
      status = CASE
        WHEN v_batch.storage_choice IN ('drying', 'direct_production') THEN 'in_production'::batch_status
        ELSE 'available'::batch_status
      END,
      storage_image_url = p_storage_image_url,
      bag_size = p_bag_size
  WHERE id = v_batch.id;

  UPDATE public.paddy_intakes
  SET tare_weight_qtl = COALESCE(p_tare, 0),
      deduction_qtl = COALESCE(p_deduction, 0),
      net_quantity_qtl = v_physical_qty,
      bag_size = p_bag_size,
      number_of_bags = p_number_of_bags,
      lot_number = NULLIF(trim(COALESCE(p_lot_number, '')), ''),
      remarks = p_remarks,
      -- The rate is saved with the completion, never ahead of it.
      purchase_rate_qtl = CASE WHEN p_set_purchase_rate THEN p_purchase_rate ELSE purchase_rate_qtl END,
      unload_completed_at = now(),
      batti_id = p_batti_id,
      paddy_silo_id = CASE WHEN v_is_stored_direct THEN p_paddy_silo_id ELSE v_selected_silo_id END
  WHERE id = p_intake_id;

  IF NOT v_is_stored_direct AND NOT v_many AND v_selected_silo_id IS NOT NULL THEN
    SELECT quantity, capacity INTO v_current_qty, v_capacity
    FROM public.storage_places
    WHERE id = v_selected_silo_id
    FOR UPDATE;

    IF v_current_qty IS NULL THEN
      RAISE EXCEPTION 'Selected paddy silo was not found';
    END IF;

    IF v_capacity IS NOT NULL AND v_current_qty + v_physical_qty > v_capacity THEN
      RAISE EXCEPTION 'Selected paddy silo does not have enough remaining capacity to accept this unload';
    END IF;

    UPDATE public.storage_places
    SET quantity = v_current_qty + v_physical_qty,
        activity_status = 'holding',
        loaded_at = now(),
        loading_qty_qtl = NULL,
        loading_started_at = NULL,
        loading_batti_id = NULL
    WHERE id = v_selected_silo_id;
  END IF;

  -- A Stored Directly truck: the place it was unloaded into stops loading and now holds the
  -- weighed quantity, kept by lot. Issuing the batch from Batches takes it out again
  -- (sync_stored_stock_on_issue).
  IF v_is_stored_direct THEN
    v_store_id := COALESCE(p_paddy_silo_id, p_start_location_id, v_intake.paddy_silo_id);
    IF v_store_id IS NOT NULL THEN
      SELECT sp.type INTO v_store_type FROM public.storage_places sp WHERE sp.id = v_store_id FOR UPDATE;
    END IF;
    IF v_store_type IS NOT NULL THEN
      UPDATE public.storage_places sp
      SET quantity = COALESCE(sp.quantity, (
            SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = sp.id
          ), 0) + v_physical_qty,
          activity_status = 'holding',
          loaded_at = now(),
          loading_completed_by = auth.uid(),
          loading_qty_qtl = NULL, loading_issue_id = NULL, loading_batti_id = NULL,
          loading_started_at = NULL, loading_started_by = NULL
      WHERE sp.id = v_store_id;
      UPDATE public.storage_places sp SET activity_status = NULL
      WHERE sp.id = v_store_id AND COALESCE(sp.quantity, 0) <= 0;
      IF v_physical_qty > 0 THEN
        v_lot := COALESCE(NULLIF(trim(COALESCE(p_lot_number, '')), ''), '—');
        INSERT INTO public.godown_lots (lot_number, storage_place_id, batch_id, quantity)
        VALUES (v_lot, v_store_id, v_batch.id, v_physical_qty);
        IF v_store_type IN ('godown', 'godown_silos') THEN
          INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
          VALUES (v_store_id, v_lot, v_physical_qty)
          ON CONFLICT (godown_id, lot_number) DO UPDATE
          SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl, updated_at = now();
        END IF;
      END IF;
    END IF;
  END IF;

  IF v_batch.storage_choice IN ('drying', 'direct_production') THEN
    SELECT email INTO v_current_email FROM auth.users WHERE id = auth.uid();

    SELECT public.get_next_input_batch_name() INTO v_batch_issue_name;
    IF v_batch_issue_name IS NULL OR trim(v_batch_issue_name) = '' THEN
      v_batch_issue_name := 'INPUT BATCH 1';
    END IF;

    UPDATE public.paddy_batches
    SET remaining_qtl = GREATEST(0, v_physical_qty - v_physical_qty),
        status = 'in_production'::batch_status
    WHERE id = v_batch.id;

    INSERT INTO public.paddy_issued_for_production (
      batch_id,
      issued_qty,
      issued_date,
      issue_name,
      issued_by_email,
      issued_at,
      process,
      auto_issued
    )
    VALUES (
      v_batch.id,
      v_physical_qty,
      now(),
      v_batch_issue_name,
      v_current_email,
      now(),
      COALESCE(p_process, 'raw rice'),
      true
    )
    RETURNING id INTO v_new_issue_id;

    IF p_paddy_silo_id IS NOT NULL AND NOT v_is_stored_direct AND NOT v_many THEN
      INSERT INTO public.drying_events (
        dryer_id,
        paddy_silo_id,
        unload_silo_id,
        qty,
        status,
        created_at,
        paddy_issued_for_production_id
      )
      VALUES (
        NULL,
        NULL,
        p_paddy_silo_id,
        v_physical_qty,
        'issued_to_production',
        now(),
        v_new_issue_id
      );
    END IF;

    PERFORM public.record_input_batch_event(
      v_new_issue_id,
      'issued_to_production',
      'Issued to production: ' || COALESCE(v_batch.batch_number::text, 'batch') || ' — ' || v_physical_qty,
      jsonb_build_object(
        'issue_name', v_batch_issue_name,
        'issued_qty', v_physical_qty,
        'batch_id', v_batch.id,
        'batch_number', v_batch.batch_number
      )
    );
  END IF;

  -- The weighed quantity fills the chosen places in the order they were picked; the last one
  -- takes whatever is left. Each place then receives it less its deductions, plus its additions.
  IF v_many THEN
    v_left := v_physical_qty;
    v_count := jsonb_array_length(v_dests);
    FOR v_dest IN
      SELECT (item.value->>'place_id')::uuid AS place_id,
             COALESCE((item.value->>'quantity')::numeric, 0) AS reserved,
             item.ordinality AS position
      FROM jsonb_array_elements(v_dests) WITH ORDINALITY AS item(value, ordinality)
      ORDER BY item.ordinality
    LOOP
      v_take := CASE WHEN v_dest.position = v_count THEN v_left ELSE LEAST(v_left, v_dest.reserved) END;
      v_take := GREATEST(0, round(v_take, 3));
      v_left := v_left - v_take;
      v_received := v_take;
      IF v_take > 0 THEN
        v_received := public.take_transfer_adjustments('direct_to_plant', p_intake_id, v_dest.place_id, v_take,
          jsonb_build_object('paddy_issued_for_production_id', v_new_issue_id));
      END IF;
      -- An addition must still fit: the place was only reserved for what the truck carried.
      SELECT sp.name, sp.capacity, COALESCE(sp.quantity, 0) INTO v_place_name, v_capacity, v_current_qty
      FROM public.storage_places sp WHERE sp.id = v_dest.place_id FOR UPDATE;
      IF v_capacity IS NOT NULL AND v_current_qty + v_received > v_capacity + 0.0005 THEN
        RAISE EXCEPTION '% cannot take % ton: only % ton of space is left there. Reduce the addition.',
          COALESCE(v_place_name, 'The selected place'), round(v_received, 3),
          round(GREATEST(0, v_capacity - v_current_qty), 3);
      END IF;
      v_extra := v_extra + (v_received - v_take);
      PERFORM public.land_intake_in_place(
        v_dest.place_id, v_new_issue_id, v_batch.id, v_received,
        COALESCE(p_process, v_batch.process::text, 'raw rice'), v_batch.variety, p_lot_number
      );
      v_landed := v_landed || jsonb_build_array(jsonb_build_object(
        'place_id', v_dest.place_id, 'quantity', v_received, 'reserved', v_dest.reserved,
        'sent', v_take, 'received', v_received));
    END LOOP;
    -- From here on the truck's places show what each one really received, not the gross reserved.
    UPDATE public.paddy_intakes SET unload_destinations = v_landed WHERE id = p_intake_id;
    IF v_extra <> 0 AND v_batch.storage_choice <> 'direct_production' THEN
      UPDATE public.inventory SET quantity_qtl = quantity_qtl + v_extra, updated_at = now() WHERE product = 'paddy';
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'intake_id', v_intake.id,
    'batch_id', v_batch.id,
    'selected_silo_id', v_selected_silo_id,
    'physical_quantity', v_physical_qty,
    'payable_quantity', v_payable_qty,
    'issued_id', v_new_issue_id,
    'destinations', v_landed
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.complete_paddy_intake(uuid, numeric, numeric, text, integer, text, text, text, uuid, uuid, uuid, text, numeric, boolean, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_paddy_intake(uuid, numeric, numeric, text, integer, text, text, text, uuid, uuid, uuid, text, numeric, boolean, jsonb) TO authenticated, service_role;
