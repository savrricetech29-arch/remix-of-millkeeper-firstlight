-- Fixes from the 23 Dec 2026 review: input-batch accounting, Stored Directly stock,
-- Direct to Plant received quantities, capacity and lock checks, and log wording.

CREATE OR REPLACE FUNCTION public.land_intake_in_place(
  p_place_id uuid, p_issue_id uuid, p_batch_id uuid, p_qty numeric, p_process text, p_variety text, p_lot text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_type text;
  v_machine boolean;
  v_qty numeric := GREATEST(0, COALESCE(p_qty, 0));
  v_process text := NULLIF(trim(COALESCE(p_process, '')), '');
  v_variety text := NULLIF(trim(COALESCE(p_variety, '')), '');
  v_plant_batch_id uuid;
BEGIN
  SELECT sp.type INTO v_type FROM public.storage_places sp WHERE sp.id = p_place_id FOR UPDATE;
  IF v_type IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
  v_machine := v_type IN ('dryer', 'cooker', 'boiler');

  UPDATE public.storage_places sp
  SET quantity = COALESCE(sp.quantity, (
        SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = sp.id
      ), 0) + v_qty,
      activity_status = 'holding',
      loaded_at = now(),
      loading_completed_by = auth.uid(),
      loading_qty_qtl = NULL, loading_issue_id = NULL, loading_batti_id = NULL,
      -- A machine keeps the name of what it was loaded with until it is started.
      loading_process = CASE WHEN v_machine AND v_qty > 0 THEN v_process ELSE NULL END,
      loading_variety = CASE WHEN v_machine AND v_qty > 0 THEN v_variety ELSE NULL END,
      loading_started_at = NULL, loading_started_by = NULL
  WHERE sp.id = p_place_id;

  IF v_machine THEN
    UPDATE public.storage_places AS sp
    SET activity_status = CASE
          WHEN sp.type = 'dryer' AND sp.dryer_operating_status = 'running' THEN 'drying'
          WHEN sp.type <> 'dryer' AND EXISTS (
            SELECT 1 FROM public.cooker_operations AS op WHERE op.cooker_id = sp.id AND op.status = 'cooking'
          ) THEN 'cooking'
          ELSE 'holding'
        END,
        drying_status = CASE
          WHEN sp.type = 'dryer' AND sp.dryer_operating_status IS DISTINCT FROM 'running' THEN 'holding'
          ELSE sp.drying_status
        END
    WHERE sp.id = p_place_id;
  END IF;
  IF v_qty <= 0 THEN RETURN; END IF;

  IF v_type = 'paddy_silo' THEN
    INSERT INTO public.drying_events(
      dryer_id, paddy_silo_id, unload_silo_id, qty, status, created_at, process, variety, paddy_issued_for_production_id
    ) VALUES (NULL, NULL, p_place_id, v_qty, 'issued_to_production', now(), v_process, v_variety, p_issue_id);
  ELSIF v_machine THEN
    v_plant_batch_id := gen_random_uuid();
    INSERT INTO public.plant_batches(
      id, drying_session_id, plant_batch_number, originating_issue_id,
      source_batch_type, source_batch_id, issued_quantity, lifecycle_version
    ) VALUES (
      v_plant_batch_id, 'clean-issue-' || gen_random_uuid()::text, nextval('public.plant_batch_seq'),
      p_issue_id, 'paddy_batch', p_batch_id, v_qty, 'clean_v1'
    );
    IF v_type = 'dryer' THEN
      INSERT INTO public.dryer_holding_entries(dryer_id, plant_batch_id, quantity, status, entered_at, transferred_at)
      VALUES (p_place_id, v_plant_batch_id, v_qty, 'open', now(), now());
    ELSE
      INSERT INTO public.cooker_holding_entries(cooker_id, plant_batch_id, quantity, status, entered_at, transferred_at)
      VALUES (p_place_id, v_plant_batch_id, v_qty, 'open', now(), now());
    END IF;
    INSERT INTO public.plant_batch_source_allocations(
      plant_batch_id, source_silo_id, source_batch_type, source_batch_id, source_issue_id, quantity
    ) VALUES (v_plant_batch_id, NULL, 'paddy_batch', p_batch_id, p_issue_id, v_qty);
    INSERT INTO public.drying_events(
      unload_silo_id, qty, status, created_at, unloaded_at, process, variety,
      paddy_issued_for_production_id, plant_batch_id
    ) VALUES (p_place_id, v_qty, 'unloaded', now(), now(), v_process, v_variety, p_issue_id, v_plant_batch_id);
  ELSE
    INSERT INTO public.drying_events(
      unload_silo_id, qty, status, created_at, unloaded_at, process, variety, paddy_issued_for_production_id
    ) VALUES (p_place_id, v_qty, 'unloaded', now(), now(), v_process, v_variety, p_issue_id);
    IF v_type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (p_place_id, COALESCE(NULLIF(trim(COALESCE(p_lot, '')), ''), '—'), v_qty)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl, updated_at = now();
    END IF;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_paddy_intake(p_intake_id uuid, p_tare numeric, p_deduction numeric, p_bag_size text DEFAULT NULL::text, p_number_of_bags integer DEFAULT NULL::integer, p_lot_number text DEFAULT NULL::text, p_remarks text DEFAULT NULL::text, p_process text DEFAULT 'raw rice'::text, p_batti_id uuid DEFAULT NULL::uuid, p_paddy_silo_id uuid DEFAULT NULL::uuid, p_start_location_id uuid DEFAULT NULL::uuid, p_storage_image_url text DEFAULT NULL::text)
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
BEGIN
  SELECT * INTO v_intake
  FROM public.paddy_intakes
  WHERE id = p_intake_id
  FOR UPDATE;

  IF v_intake.id IS NULL THEN
    RAISE EXCEPTION 'Paddy intake not found';
  END IF;

  SELECT * INTO v_batch
  FROM public.paddy_batches
  WHERE id = v_intake.batch_id
  FOR UPDATE;

  IF v_batch.id IS NULL THEN
    RAISE EXCEPTION 'Paddy batch not found';
  END IF;

  v_physical_qty := GREATEST(0, COALESCE(v_intake.gross_weight_qtl, 0) - COALESCE(p_tare, 0));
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

-- Every place a truck is unloaded into must be free of another movement, not only the first.
CREATE OR REPLACE FUNCTION public.guard_intake_storage_locations()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_ids uuid[] := ARRAY_REMOVE(ARRAY[NEW.paddy_silo_id, NEW.batti_id], NULL);
BEGIN
  IF NEW.unload_completed_at IS NOT NULL AND OLD.unload_completed_at IS NULL THEN
    IF NEW.unload_destinations IS NOT NULL AND jsonb_typeof(NEW.unload_destinations) = 'array' THEN
      v_ids := v_ids || ARRAY(
        SELECT (item->>'place_id')::uuid
        FROM jsonb_array_elements(NEW.unload_destinations) AS item
        WHERE NULLIF(item->>'place_id', '') IS NOT NULL
      );
    END IF;
    PERFORM public.assert_storage_locations_available(v_ids);
  END IF;
  RETURN NEW;
END;
$function$;

-- A run made from an input batch is measured against that input batch: the paddy left the
-- batch when it was issued, so it is neither checked against nor taken from the batch again.
CREATE OR REPLACE FUNCTION public.prod_apply()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b RECORD;
  v_issue RECORD;
  existing_used_qtl NUMERIC(18,3);
  requested_remaining NUMERIC(18,3);
BEGIN
  SELECT * INTO b FROM public.paddy_batches WHERE id = NEW.batch_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Batch not found: %', NEW.batch_id;
  END IF;

  IF NEW.paddy_issued_for_production_id IS NOT NULL THEN
    SELECT * INTO v_issue FROM public.paddy_issued_for_production
    WHERE id = NEW.paddy_issued_for_production_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Input batch not found: %', NEW.paddy_issued_for_production_id;
    END IF;
    SELECT COALESCE(SUM(paddy_used_qtl), 0) INTO existing_used_qtl
    FROM public.production_runs
    WHERE paddy_issued_for_production_id = NEW.paddy_issued_for_production_id AND id <> NEW.id;
    requested_remaining := COALESCE(v_issue.issued_qty, 0) - existing_used_qtl;
    IF NEW.paddy_used_qtl > requested_remaining + 0.0005 THEN
      RAISE EXCEPTION 'Used quantity (%) exceeds what is left on this input batch (%)',
        NEW.paddy_used_qtl, GREATEST(0, requested_remaining);
    END IF;
  ELSIF COALESCE(b.production_request_quantity, 0) > 0 THEN
    SELECT COALESCE(SUM(paddy_used_qtl), 0) INTO existing_used_qtl
    FROM public.production_runs
    WHERE batch_id = NEW.batch_id AND id <> NEW.id;
    requested_remaining := COALESCE(b.production_request_quantity, 0) - existing_used_qtl;
    IF NEW.paddy_used_qtl > requested_remaining THEN
      RAISE EXCEPTION 'Used quantity (%) exceeds issued remaining (%)', NEW.paddy_used_qtl, requested_remaining;
    END IF;

    UPDATE public.paddy_batches
    SET production_request_remaining = requested_remaining - NEW.paddy_used_qtl,
        status = CASE
      WHEN requested_remaining - NEW.paddy_used_qtl > 0 THEN 'in_production'::batch_status
      WHEN COALESCE(remaining_qtl, 0) > 0 THEN 'available'::batch_status
      ELSE 'consumed'::batch_status
    END
    WHERE id = NEW.batch_id;
  ELSE
    IF NEW.paddy_used_qtl > b.remaining_qtl THEN
      RAISE EXCEPTION 'Used quantity (%) exceeds batch remaining (%)', NEW.paddy_used_qtl, b.remaining_qtl;
    END IF;

    UPDATE public.paddy_batches
      SET remaining_qtl = remaining_qtl - NEW.paddy_used_qtl,
          status = CASE WHEN remaining_qtl - NEW.paddy_used_qtl <= 0 THEN 'consumed'::batch_status ELSE 'in_production'::batch_status END
      WHERE id = NEW.batch_id;
  END IF;

  IF b.storage_choice <> 'direct_production' THEN
    UPDATE public.inventory SET quantity_qtl = quantity_qtl - NEW.paddy_used_qtl, updated_at = now() WHERE product = 'paddy';
  END IF;

  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.rice_qtl, updated_at = now() WHERE product = 'rice';
  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.bran_qtl, updated_at = now() WHERE product = 'bran';
  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.broken_rice_qtl, updated_at = now() WHERE product = 'broken_rice';
  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.husk_qtl, updated_at = now() WHERE product = 'husk';

  RETURN NEW;
END;
$function$;

-- Paddy from a Stored Directly truck sits in the place it was unloaded into until the batch
-- is issued from Batches; taking an issue back returns it there.
CREATE OR REPLACE FUNCTION public.sync_stored_stock_on_issue()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_batch_id uuid;
  v_new numeric := 0;
  v_old numeric := 0;
  v_delta numeric;
  v_left numeric;
  v_take numeric;
  v_lot record;
BEGIN
  IF TG_OP <> 'DELETE' THEN
    v_batch_id := NEW.batch_id;
    IF NOT COALESCE(NEW.auto_issued, false) AND NOT COALESCE(NEW.is_deleted, false) THEN
      v_new := COALESCE(NEW.issued_qty, 0);
    END IF;
  END IF;
  IF TG_OP <> 'INSERT' THEN
    v_batch_id := COALESCE(v_batch_id, OLD.batch_id);
    IF NOT COALESCE(OLD.auto_issued, false) AND NOT COALESCE(OLD.is_deleted, false) THEN
      v_old := COALESCE(OLD.issued_qty, 0);
    END IF;
  END IF;
  v_delta := v_new - v_old;
  IF v_delta = 0 OR v_batch_id IS NULL THEN RETURN NULL; END IF;

  IF v_delta > 0 THEN
    v_left := v_delta;
    FOR v_lot IN
      SELECT * FROM public.godown_lots
      WHERE batch_id = v_batch_id AND source_event_id IS NULL AND quantity > 0
      ORDER BY created_at, id FOR UPDATE
    LOOP
      EXIT WHEN v_left <= 0;
      v_take := LEAST(v_left, v_lot.quantity);
      v_left := v_left - v_take;
      UPDATE public.godown_lots SET quantity = quantity - v_take WHERE id = v_lot.id;
      UPDATE public.godown_lot_inventory
      SET quantity_qtl = GREATEST(0, quantity_qtl - v_take), updated_at = now()
      WHERE godown_id = v_lot.storage_place_id AND lot_number = v_lot.lot_number;
      UPDATE public.storage_places
      SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_take),
          activity_status = CASE
            WHEN COALESCE(quantity, 0) - v_take <= 0 AND activity_status = 'holding' THEN NULL
            ELSE activity_status
          END
      WHERE id = v_lot.storage_place_id;
    END LOOP;
  ELSE
    SELECT * INTO v_lot FROM public.godown_lots
    WHERE batch_id = v_batch_id AND source_event_id IS NULL
    ORDER BY created_at DESC, id DESC LIMIT 1 FOR UPDATE;
    IF FOUND THEN
      v_take := -v_delta;
      UPDATE public.godown_lots SET quantity = quantity + v_take WHERE id = v_lot.id;
      UPDATE public.godown_lot_inventory
      SET quantity_qtl = quantity_qtl + v_take, updated_at = now()
      WHERE godown_id = v_lot.storage_place_id AND lot_number = v_lot.lot_number;
      UPDATE public.storage_places
      SET quantity = COALESCE(quantity, 0) + v_take,
          activity_status = COALESCE(activity_status, 'holding')
      WHERE id = v_lot.storage_place_id;
    END IF;
  END IF;
  RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION public.sync_stored_stock_on_issue() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_sync_stored_stock_on_issue ON public.paddy_issued_for_production;
CREATE TRIGGER trg_sync_stored_stock_on_issue
AFTER INSERT OR DELETE OR UPDATE OF issued_qty, is_deleted ON public.paddy_issued_for_production
FOR EACH ROW EXECUTE FUNCTION public.sync_stored_stock_on_issue();

-- Weights are kept in tons everywhere.
CREATE OR REPLACE FUNCTION public.record_issue_to_production_activity_event()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.paddy_silo_id IS NULL THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit, event_at, metadata, created_by
  )
  VALUES (
    NEW.paddy_silo_id, 'issued_to_production', 'issue_to_production', NEW.id, NEW.paddy_used_qtl, 'ton',
    NEW.created_at,
    jsonb_build_object(
      'production_run_id', NEW.id,
      'paddy_issued_for_production_id', NEW.paddy_issued_for_production_id
    ),
    auth.uid()
  )
  ON CONFLICT DO NOTHING;

  RETURN NEW;
END;
$function$;
UPDATE public.storage_activity_events SET unit = 'ton'
WHERE unit = 'qtl' AND workflow_type = 'issue_to_production';

-- A run that only loads paddy into a place has milled nothing yet, and says so.
CREATE OR REPLACE FUNCTION public.tr_log_production_run_added()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_place text;
BEGIN
  IF COALESCE(NEW.rice_qtl, 0) + COALESCE(NEW.bran_qtl, 0) + COALESCE(NEW.broken_rice_qtl, 0) + COALESCE(NEW.husk_qtl, 0) > 0 THEN
    PERFORM public.record_input_batch_event(
      NEW.paddy_issued_for_production_id,
      'production_run_added',
      'Production run recorded: ' || NEW.paddy_used_qtl || ' ton paddy milled, ' || COALESCE(NEW.rice_qtl, 0) || ' ton rice produced'
    );
  ELSE
    SELECT name INTO v_place FROM public.storage_places WHERE id = NEW.paddy_silo_id;
    PERFORM public.record_input_batch_event(
      NEW.paddy_issued_for_production_id,
      'production_run_added',
      'Issued to production: ' || NEW.paddy_used_qtl || ' ton paddy'
        || CASE WHEN v_place IS NOT NULL THEN ' into ' || v_place ELSE '' END
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.tr_audit_prod()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF COALESCE(NEW.rice_qtl, 0) + COALESCE(NEW.bran_qtl, 0) + COALESCE(NEW.broken_rice_qtl, 0) + COALESCE(NEW.husk_qtl, 0) > 0 THEN
    PERFORM public.write_batch_audit(NEW.batch_id, 'production_run', 'production_run',
      'Milled '||NEW.paddy_used_qtl||' ton → rice '||NEW.rice_qtl||' ton ('||COALESCE(round(NEW.recovery_pct::numeric,1)::text,'—')||'% recovery)',
      to_jsonb(NEW));
  ELSE
    PERFORM public.write_batch_audit(NEW.batch_id, 'production_run', 'production_run',
      'Issued '||NEW.paddy_used_qtl||' ton paddy to production', to_jsonb(NEW));
  END IF;
  RETURN NEW;
END $function$;
