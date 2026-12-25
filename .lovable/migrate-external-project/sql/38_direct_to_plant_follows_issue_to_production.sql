-- Direct to Plant unloading follows Issue to Production: any allowed place, several places
-- in fill order, deductions and additions per place, and a dryer, cooker or boiler receives
-- the paddy as a load it can start.

ALTER TABLE public.paddy_intakes ADD COLUMN IF NOT EXISTS unload_destinations jsonb;
COMMENT ON COLUMN public.paddy_intakes.unload_destinations IS
  'Direct to Plant: the places chosen at Start Unloading, in fill order, as [{place_id, quantity}] with the quantity reserved in each.';

ALTER TABLE public.transfer_adjustments DROP CONSTRAINT IF EXISTS transfer_adjustments_workflow_type_check;
ALTER TABLE public.transfer_adjustments ADD CONSTRAINT transfer_adjustments_workflow_type_check
  CHECK (workflow_type = ANY (ARRAY['issue_to_production', 'issue_to_dryer', 'issue_to_cooker', 'dryer_unload',
    'cooker_unload', 'mill', 'storage_transfer', 'direct_to_plant']));

-- Start Unloading for a Direct to Plant truck: the gross weight is reserved across the chosen
-- places in the order they were picked, each filled up to its free capacity.
CREATE OR REPLACE FUNCTION public.start_direct_to_plant_unload(
  p_intake_id uuid, p_place_ids uuid[], p_batti_id uuid DEFAULT NULL, p_process text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_intake public.paddy_intakes%ROWTYPE;
  v_batch public.paddy_batches%ROWTYPE;
  v_place public.storage_places%ROWTYPE;
  v_process text := NULLIF(lower(trim(COALESCE(p_process, ''))), '');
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
    IF lower(COALESCE(v_place.activity_status, '')) IN ('loading', 'unloading') THEN
      RAISE EXCEPTION '% is being loaded or unloaded right now', v_place.name;
    END IF;
    v_free := CASE WHEN v_place.capacity IS NULL THEN v_left
      ELSE GREATEST(0, v_place.capacity - COALESCE(v_place.quantity, 0)) END;
    v_take := round(LEAST(v_left, v_free), 3);
    CONTINUE WHEN v_take <= 0;
    UPDATE public.storage_places
    SET activity_status = 'loading', loading_started_at = now(), loading_started_by = auth.uid(),
        loading_issue_id = NULL, loading_qty_qtl = v_take, loading_batti_id = p_batti_id,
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
REVOKE ALL ON FUNCTION public.start_direct_to_plant_unload(uuid, uuid[], uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_direct_to_plant_unload(uuid, uuid[], uuid, text) TO authenticated;

-- What arrives in one place when a Direct to Plant unload is completed. A paddy silo keeps
-- its issued-to-production record, a dryer, cooker or boiler gets a load it can start, and any
-- other kind gets an arrival in the movement record, exactly as a load from Issue to Production.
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
    INSERT INTO public.drying_events(dryer_id, paddy_silo_id, unload_silo_id, qty, status, created_at, paddy_issued_for_production_id)
    VALUES (NULL, NULL, p_place_id, v_qty, 'issued_to_production', now(), p_issue_id);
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
REVOKE ALL ON FUNCTION public.land_intake_in_place(uuid, uuid, uuid, numeric, text, text, text) FROM PUBLIC, anon, authenticated;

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
      PERFORM public.land_intake_in_place(
        v_dest.place_id, v_new_issue_id, v_batch.id, v_received,
        COALESCE(p_process, v_batch.process::text, 'raw rice'), v_batch.variety, p_lot_number
      );
      v_landed := v_landed || jsonb_build_array(jsonb_build_object(
        'place_id', v_dest.place_id, 'sent', v_take, 'received', v_received));
    END LOOP;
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
