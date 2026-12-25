-- Pieces of the source database that were not in the repository: two columns and the functions as exported from the source.
ALTER TABLE public.godown_arrival_plans ADD COLUMN IF NOT EXISTS workflow_id uuid;
ALTER TABLE public.godown_arrival_plans ADD COLUMN IF NOT EXISTS workflow_type text;

CREATE OR REPLACE FUNCTION public.default_process_key()
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT mp.process_key FROM public.mill_processes mp
  WHERE mp.is_active ORDER BY mp.sort_order, mp.name, mp.id LIMIT 1
$function$;

CREATE OR REPLACE FUNCTION public.release_place_loading(p_place_id uuid, p_qty numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_left numeric;
BEGIN
  SELECT GREATEST(0, COALESCE(sp.loading_qty_qtl, 0) - GREATEST(0, COALESCE(p_qty, 0))) INTO v_left
  FROM public.storage_places sp WHERE sp.id = p_place_id FOR UPDATE;
  IF NOT FOUND THEN RETURN; END IF;
  IF v_left > 0.0005 THEN
    UPDATE public.storage_places SET loading_qty_qtl = v_left WHERE id = p_place_id;
    RETURN;
  END IF;
  UPDATE public.storage_places sp
  SET loading_qty_qtl = NULL,
      activity_status = CASE
        WHEN lower(COALESCE(sp.activity_status, '')) <> 'loading' THEN sp.activity_status
        WHEN COALESCE(sp.unloading_qty, 0) > 0 THEN 'unloading'
        WHEN COALESCE(sp.quantity, 0) > 0 THEN 'holding'
        ELSE NULL
      END,
      loading_started_at = NULL, loading_started_by = NULL,
      loading_batti_id = NULL, loading_issue_id = NULL,
      loading_process = CASE WHEN COALESCE(sp.quantity, 0) > 0 THEN sp.loading_process ELSE NULL END,
      loading_variety = CASE WHEN COALESCE(sp.quantity, 0) > 0 THEN sp.loading_variety ELSE NULL END
  WHERE sp.id = p_place_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.storage_place_reserved(p_place_id uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(SUM(allocation.quantity), 0)
  FROM public.plant_batch_source_allocations AS allocation
  WHERE allocation.source_silo_id = p_place_id
    AND (EXISTS (SELECT 1 FROM public.dryer_holding_entries AS holding
                 WHERE holding.plant_batch_id = allocation.plant_batch_id
                   AND holding.status = 'open' AND holding.transferred_at IS NULL)
      OR EXISTS (SELECT 1 FROM public.cooker_holding_entries AS holding
                 WHERE holding.plant_batch_id = allocation.plant_batch_id
                   AND holding.status = 'open' AND holding.transferred_at IS NULL));
$function$;

CREATE OR REPLACE FUNCTION public.transfer_destination_allowed(p_source_type text, p_destination_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_type text;
  v_types text[];
  v_excluded uuid[];
BEGIN
  SELECT place.type INTO v_type FROM public.storage_places AS place WHERE place.id = p_destination_id;
  IF v_type IS NULL THEN
    RETURN false;
  END IF;
  SELECT rule.destination_types, rule.excluded_ids INTO v_types, v_excluded
  FROM public.transfer_destination_rules AS rule WHERE rule.source_type = p_source_type;
  IF NOT FOUND THEN
    v_types := CASE p_source_type
      WHEN 'godown' THEN '{}'::text[]
      WHEN 'godown_silos' THEN '{}'::text[]
      WHEN 'final_rice_silo' THEN '{}'::text[]
      WHEN 'paddy_silo' THEN ARRAY['dryer', 'cooker', 'boiler']
      WHEN 'mill_paddy_silo' THEN ARRAY['cooker', 'boiler']
      WHEN 'dryer' THEN ARRAY['paddy_silo', 'mill_paddy_silo', 'godown_silos', 'cooker', 'boiler']
      WHEN 'cooker' THEN ARRAY['paddy_silo', 'mill_paddy_silo', 'godown_silos', 'cooker', 'rice_silo', 'final_rice_silo']
      WHEN 'boiler' THEN ARRAY['paddy_silo', 'mill_paddy_silo', 'godown_silos', 'cooker', 'rice_silo', 'final_rice_silo']
      WHEN 'rice_silo' THEN ARRAY['rice_silo', 'final_rice_silo']
      WHEN 'mill' THEN ARRAY['rice_silo']
      WHEN 'issue_to_production' THEN ARRAY['paddy_silo']
    END;
    IF v_types IS NULL THEN
      RETURN true;
    END IF;
  END IF;
  RETURN v_type = ANY (v_types) AND NOT (p_destination_id = ANY (COALESCE(v_excluded, '{}'::uuid[])));
END;
$function$;

CREATE OR REPLACE FUNCTION public.issue_truck_to_unload(p_owner_type owner_type, p_owner_name text, p_storage_choice storage_choice, p_gross_weight numeric, p_owner_party_id uuid DEFAULT NULL::uuid, p_govt_agency_id uuid DEFAULT NULL::uuid, p_variety text DEFAULT NULL::text, p_moisture_pct numeric DEFAULT NULL::numeric, p_deduction_pct numeric DEFAULT 0, p_intake_date date DEFAULT NULL::date, p_truck_number text DEFAULT NULL::text, p_truck_owner_party_id uuid DEFAULT NULL::uuid, p_truck_sheet_number text DEFAULT NULL::text, p_purchase_rate numeric DEFAULT NULL::numeric, p_remarks text DEFAULT NULL::text, p_issue_number bigint DEFAULT NULL::bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_batch_id uuid;
  v_batch_number text;
  v_intake_id uuid;
  v_issue bigint;
  v_sheet text := NULLIF(trim(COALESCE(p_truck_sheet_number, '')), '');
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue a truck to unload';
  END IF;
  IF COALESCE(p_gross_weight, 0) <= 0 THEN
    RAISE EXCEPTION 'Gross weight must be positive';
  END IF;
  IF p_owner_type = 'government' THEN
    IF p_govt_agency_id IS NULL THEN RAISE EXCEPTION 'Select government centre'; END IF;
    IF v_sheet IS NULL THEN RAISE EXCEPTION 'Enter truck sheet number'; END IF;
  ELSIF NULLIF(trim(COALESCE(p_owner_name, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Enter owner name';
  END IF;

  v_batch_number := public.next_batch_number();
  INSERT INTO public.paddy_batches (
    batch_number, owner_type, owner_party_id, owner_name, govt_agency_id, variety,
    net_quantity_qtl, remaining_qtl, moisture_pct, deduction_pct, storage_choice, status
  ) VALUES (
    v_batch_number, p_owner_type,
    CASE WHEN p_owner_type = 'private' THEN p_owner_party_id ELSE NULL END,
    p_owner_name,
    CASE WHEN p_owner_type = 'government' THEN p_govt_agency_id ELSE NULL END,
    NULLIF(trim(COALESCE(p_variety, '')), ''),
    0, 0, p_moisture_pct, COALESCE(p_deduction_pct, 0), p_storage_choice, 'available'
  )
  RETURNING id INTO v_batch_id;

  IF p_issue_number IS NOT NULL AND p_issue_number > 0 THEN
    BEGIN
      INSERT INTO public.paddy_intakes (
        batch_id, intake_date, truck_number, truck_owner_party_id, truck_sheet_number,
        gross_weight_qtl, tare_weight_qtl, deduction_qtl, net_quantity_qtl,
        purchase_rate_qtl, moisture_pct, remarks, issue_number
      ) VALUES (
        v_batch_id, COALESCE(p_intake_date, CURRENT_DATE), NULLIF(trim(COALESCE(p_truck_number, '')), ''),
        p_truck_owner_party_id, CASE WHEN p_owner_type = 'government' THEN v_sheet ELSE NULL END,
        p_gross_weight, 0, 0, 0, p_purchase_rate, p_moisture_pct, NULLIF(p_remarks, ''), p_issue_number
      )
      RETURNING id, issue_number INTO v_intake_id, v_issue;
    EXCEPTION WHEN unique_violation THEN
      v_intake_id := NULL;
    END;
  END IF;
  IF v_intake_id IS NULL THEN
    INSERT INTO public.paddy_intakes (
      batch_id, intake_date, truck_number, truck_owner_party_id, truck_sheet_number,
      gross_weight_qtl, tare_weight_qtl, deduction_qtl, net_quantity_qtl,
      purchase_rate_qtl, moisture_pct, remarks
    ) VALUES (
      v_batch_id, COALESCE(p_intake_date, CURRENT_DATE), NULLIF(trim(COALESCE(p_truck_number, '')), ''),
      p_truck_owner_party_id, CASE WHEN p_owner_type = 'government' THEN v_sheet ELSE NULL END,
      p_gross_weight, 0, 0, 0, p_purchase_rate, p_moisture_pct, NULLIF(p_remarks, '')
    )
    RETURNING id, issue_number INTO v_intake_id, v_issue;
  END IF;

  RETURN jsonb_build_object('id', v_batch_id, 'batch_number', v_batch_number,
    'intake_id', v_intake_id, 'issue_number', v_issue);
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_stored_unload(p_intake_id uuid, p_place_id uuid, p_lot_number text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_intake public.paddy_intakes%ROWTYPE;
  v_batch public.paddy_batches%ROWTYPE;
  v_place public.storage_places%ROWTYPE;
  v_qty numeric;
  v_held numeric;
  v_coming numeric;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can start an unload';
  END IF;
  SELECT * INTO v_intake FROM public.paddy_intakes WHERE id = p_intake_id FOR UPDATE;
  IF v_intake.id IS NULL THEN RAISE EXCEPTION 'Paddy intake not found'; END IF;
  IF v_intake.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'This unload was cancelled'; END IF;
  IF v_intake.unload_completed_at IS NOT NULL THEN RAISE EXCEPTION 'This unload is already completed'; END IF;
  IF v_intake.unload_started_at IS NOT NULL THEN RAISE EXCEPTION 'Unloading has already started for this truck'; END IF;
  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = v_intake.batch_id FOR UPDATE;
  IF v_batch.id IS NULL THEN RAISE EXCEPTION 'Paddy batch not found'; END IF;
  IF v_batch.storage_choice IS DISTINCT FROM 'stored' THEN
    RAISE EXCEPTION 'This truck goes to the plant; select its places instead';
  END IF;
  IF p_place_id IS NULL THEN RAISE EXCEPTION 'Select where to unload'; END IF;
  SELECT * INTO v_place FROM public.storage_places WHERE id = p_place_id FOR UPDATE;
  IF v_place.id IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
  IF v_place.type NOT IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo') THEN
    RAISE EXCEPTION '% cannot store a truck directly', v_place.name;
  END IF;

  v_qty := GREATEST(0, COALESCE(v_intake.gross_weight_qtl, 0));
  v_held := COALESCE(v_place.quantity, (
    SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = v_place.id
  ), 0);
  v_coming := COALESCE(v_place.loading_qty_qtl, 0);
  IF v_place.capacity IS NOT NULL AND v_held + v_coming + v_qty > v_place.capacity + 0.0001 THEN
    RAISE EXCEPTION '% has room for only % ton', v_place.name,
      round(GREATEST(0, v_place.capacity - v_held - v_coming), 3);
  END IF;

  UPDATE public.storage_places
  SET activity_status = 'loading', loading_started_at = now(), loading_started_by = auth.uid(),
      loading_qty_qtl = v_coming + v_qty,
      loading_variety = COALESCE(NULLIF(trim(COALESCE(v_batch.variety, '')), ''), loading_variety)
  WHERE id = p_place_id;
  UPDATE public.paddy_intakes
  SET unload_started_at = now(), paddy_silo_id = p_place_id,
      lot_number = CASE WHEN p_lot_number IS NULL THEN lot_number ELSE NULLIF(trim(p_lot_number), '') END
  WHERE id = p_intake_id;
  UPDATE public.paddy_batches SET location = v_place.name WHERE id = v_batch.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_issue_holding(p_holding_entry_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_machine_id uuid;
  v_plant_batch_id uuid;
  v_quantity numeric;
  v_workflow text;
  v_adjustment text;
  v_source record;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can cancel an issue';
  END IF;

  SELECT holding.cooker_id, holding.plant_batch_id, holding.quantity
  INTO v_machine_id, v_plant_batch_id, v_quantity
  FROM public.cooker_holding_entries AS holding
  WHERE holding.id = p_holding_entry_id AND holding.status = 'open' AND holding.transferred_at IS NULL
  FOR UPDATE;
  IF FOUND THEN
    v_workflow := 'cooker_load';
    v_adjustment := 'issue_to_cooker';
  ELSE
    SELECT holding.dryer_id, holding.plant_batch_id, holding.quantity
    INTO v_machine_id, v_plant_batch_id, v_quantity
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = p_holding_entry_id AND holding.status = 'open' AND holding.transferred_at IS NULL
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'This issue is not waiting for Transfer Complete any more';
    END IF;
    v_workflow := 'issue_to_dryer';
    v_adjustment := 'issue_to_dryer';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_machine_id
     OR id IN (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
               WHERE allocation.plant_batch_id = v_plant_batch_id)
  ORDER BY id
  FOR UPDATE;

  UPDATE public.storage_places
  SET loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_quantity),
      activity_status = CASE
        WHEN lower(trim(COALESCE(activity_status, ''))) = 'loading'
          AND COALESCE(loading_qty_qtl, 0) - v_quantity <= 0.0001
          THEN CASE WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading' ELSE 'holding' END
        ELSE activity_status
      END,
      loading_process = CASE
        WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_quantity <= 0.0001
          THEN NULL ELSE loading_process END,
      loading_variety = CASE
        WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_quantity <= 0.0001
          THEN NULL ELSE loading_variety END
  WHERE id = v_machine_id;

  FOR v_source IN
    SELECT allocation.source_silo_id, SUM(allocation.quantity) AS quantity
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_plant_batch_id
    GROUP BY allocation.source_silo_id
    ORDER BY allocation.source_silo_id
  LOOP
    UPDATE public.storage_places
    SET unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_source.quantity),
        activity_status = CASE
          WHEN lower(trim(COALESCE(activity_status, ''))) = 'unloading'
            AND COALESCE(unloading_qty, 0) - v_source.quantity <= 0.0001
            THEN CASE WHEN COALESCE(loading_qty_qtl, 0) > 0.0001 THEN 'loading' ELSE 'holding' END
          ELSE activity_status
        END
    WHERE id = v_source.source_silo_id;
  END LOOP;

  DELETE FROM public.transfer_adjustments
  WHERE workflow_type = v_adjustment AND workflow_id = p_holding_entry_id AND status = 'draft';
  DELETE FROM public.storage_activity_events
  WHERE workflow_type = v_workflow
    AND workflow_id::text = p_holding_entry_id::text
    AND event_type IN ('loading_started', 'unloading_started');
  DELETE FROM public.analysis_records WHERE plant_batch_id = v_plant_batch_id;
  DELETE FROM public.cooker_analysis_records WHERE pending_load_key = 'plant-batch:' || v_plant_batch_id::text;
  DELETE FROM public.dryer_source_allocations WHERE plant_batch_id = v_plant_batch_id;
  DELETE FROM public.plant_batch_source_allocations WHERE plant_batch_id = v_plant_batch_id;
  DELETE FROM public.cooker_holding_entries WHERE id = p_holding_entry_id;
  DELETE FROM public.dryer_holding_entries WHERE id = p_holding_entry_id;
  DELETE FROM public.plant_batches WHERE id = v_plant_batch_id;
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.take_stock_out_of_storage(p_source_id uuid, p_lots jsonb, p_remarks text DEFAULT NULL::text)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_source public.storage_places;
  v_lot jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_reserved numeric;
  v_event_at timestamptz := now();
  v_event_id uuid;
  v_first_event_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can move stock';
  END IF;
  IF jsonb_typeof(p_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lots) = 0 THEN
    RAISE EXCEPTION 'Nothing to take out';
  END IF;
  SELECT * INTO v_source FROM public.storage_places WHERE id = p_source_id FOR UPDATE;
  IF v_source.id IS NULL OR v_source.type <> 'final_rice_silo' THEN
    RAISE EXCEPTION 'Only a final rice silo can be taken out of stock without a destination';
  END IF;
  PERFORM public.assert_storage_locations_available(ARRAY[p_source_id]);

  SELECT COALESCE(SUM(GREATEST(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0), 0)), 0)
  INTO v_total FROM jsonb_array_elements(p_lots) AS lot;
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;
  v_reserved := public.storage_place_reserved(p_source_id);
  IF v_total > COALESCE(v_source.quantity, 0) - v_reserved + 0.0001 THEN
    RAISE EXCEPTION 'Only % ton is free in %', round(GREATEST(0, COALESCE(v_source.quantity, 0) - v_reserved), 3), v_source.name;
  END IF;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(p_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
      rice_stage
    ) VALUES (
      p_source_id, NULL, v_qty, 'unloaded', v_event_at, v_event_at,
      NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'process_done', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'batch_name', '')), ''),
      (SELECT batch.id FROM public.plant_batches AS batch WHERE batch.id = NULLIF(v_lot->>'plant_batch_id', '')::uuid),
      (SELECT batch.id FROM public.dried_plant_batches AS batch WHERE batch.id = NULLIF(v_lot->>'dried_plant_batch_id', '')::uuid),
      (SELECT batch.id FROM public.cooked_plant_batches AS batch WHERE batch.id = NULLIF(v_lot->>'cooked_plant_batch_id', '')::uuid),
      (SELECT issue.id FROM public.paddy_issued_for_production AS issue
        WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid),
      CASE WHEN v_lot->>'rice_stage' IN ('finished', 'unpolished') THEN v_lot->>'rice_stage' END
    )
    RETURNING id INTO v_event_id;
    v_first_event_id := COALESCE(v_first_event_id, v_event_id);
  END LOOP;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_total),
      loading_process = CASE WHEN COALESCE(quantity, 0) - v_total <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN COALESCE(quantity, 0) - v_total <= 0.0001 THEN NULL ELSE loading_variety END,
      remarks = COALESCE(NULLIF(trim(COALESCE(p_remarks, '')), ''), remarks)
  WHERE id = p_source_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES (
    p_source_id, 'unloaded', 'storage_transfer', v_first_event_id, v_total, 'ton',
    p_source_id, NULL, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('destination_name', 'Out of stock',
      'remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid()
  );
  RETURN v_total;
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_govt_obligation_for_batch()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.owner_type = 'government' THEN
    UPDATE public.govt_obligations
    SET agency_id = NEW.govt_agency_id,
        paddy_received_qtl = COALESCE(NEW.net_quantity_qtl, 0),
        rice_due_qtl = ROUND(COALESCE(NEW.net_quantity_qtl, 0) * 0.67, 3)
    WHERE batch_id = NEW.id;
    IF NOT FOUND THEN
      INSERT INTO public.govt_obligations (agency_id, batch_id, paddy_received_qtl, rice_due_qtl)
      VALUES (NEW.govt_agency_id, NEW.id, COALESCE(NEW.net_quantity_qtl, 0),
        ROUND(COALESCE(NEW.net_quantity_qtl, 0) * 0.67, 3));
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;


CREATE OR REPLACE FUNCTION public.plan_godown_arrival(p_godown_id uuid, p_lot_number text, p_product product_type, p_variety text, p_quantity numeric DEFAULT 0, p_paddy_batch_id uuid DEFAULT NULL::uuid, p_source text DEFAULT ''::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_lot text := NULLIF(trim(COALESCE(p_lot_number, '')), '');
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only staff can plan a godown arrival';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.storage_places WHERE id = p_godown_id AND type IN ('godown', 'godown_silos')) THEN
    RAISE EXCEPTION 'This place is not a godown';
  END IF;
  IF v_lot IS NULL THEN
    RAISE EXCEPTION 'Enter the lot number for the godown';
  END IF;
  IF p_product IS NULL THEN
    RAISE EXCEPTION 'Choose the product going into the godown';
  END IF;
  DELETE FROM public.godown_arrival_plans
  WHERE workflow_id IS NULL
    AND (created_at < clock_timestamp() - interval '2 days'
     OR (created_at < now() AND godown_id = p_godown_id AND lot_number = v_lot AND product = p_product
         AND created_by IS NOT DISTINCT FROM auth.uid()
         AND paddy_batch_id IS NOT DISTINCT FROM p_paddy_batch_id
         AND abs(quantity - COALESCE(p_quantity, 0)) < 0.0005));
  INSERT INTO public.godown_arrival_plans (godown_id, lot_number, product, variety, quantity, paddy_batch_id, source, created_by)
  VALUES (p_godown_id, v_lot, p_product, NULLIF(trim(COALESCE(p_variety, '')), ''), COALESCE(p_quantity, 0),
    p_paddy_batch_id, left(COALESCE(p_source, ''), 80), auth.uid());
END;
$function$;

CREATE OR REPLACE FUNCTION public.apply_godown_arrival_plan()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_plan public.godown_arrival_plans%ROWTYPE;
  v_batch public.godown_batches%ROWTYPE;
  v_number text;
  v_workflow uuid := NULLIF(current_setting('app.godown_arrival_workflow', true), '')::uuid;
BEGIN
  IF COALESCE(NEW.quantity_qtl, 0) <= 0.0001 THEN
    RETURN NEW;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.storage_places WHERE id = NEW.godown_id AND type IN ('godown', 'godown_silos')) THEN
    RETURN NEW;
  END IF;
  IF v_workflow IS NOT NULL THEN
    SELECT * INTO v_plan
    FROM public.godown_arrival_plans
    WHERE godown_id = NEW.godown_id AND workflow_id = v_workflow
    ORDER BY (lot_number IS NOT DISTINCT FROM NEW.lot_number) DESC,
             abs(quantity - NEW.quantity_qtl), created_at
    LIMIT 1
    FOR UPDATE;
  END IF;
  IF v_plan.id IS NULL AND NOT (v_workflow IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.godown_batches WHERE godown_id = NEW.godown_id AND created_at = now()
  )) THEN
    SELECT * INTO v_plan
    FROM public.godown_arrival_plans
    WHERE godown_id = NEW.godown_id AND workflow_id IS NULL
    ORDER BY (lot_number IS NOT DISTINCT FROM NEW.lot_number) DESC,
             abs(quantity - NEW.quantity_qtl), created_at
    LIMIT 1
    FOR UPDATE;
  END IF;
  IF v_plan.id IS NULL THEN
    SELECT * INTO v_batch
    FROM public.godown_batches
    WHERE godown_id = NEW.godown_id AND created_at = now()
    ORDER BY batch_number DESC
    LIMIT 1;
    IF FOUND THEN
      NEW.lot_number := v_batch.lot_number;
      NEW.product := v_batch.product;
      NEW.variety := v_batch.variety;
      UPDATE public.godown_batches SET quantity = quantity + NEW.quantity_qtl WHERE id = v_batch.id;
    END IF;
    RETURN NEW;
  END IF;
  DELETE FROM public.godown_arrival_plans WHERE id = v_plan.id;

  NEW.lot_number := v_plan.lot_number;
  NEW.product := v_plan.product;
  NEW.variety := v_plan.variety;

  IF v_plan.product = 'paddy' AND v_plan.paddy_batch_id IS NOT NULL THEN
    SELECT batch_number INTO v_number FROM public.paddy_batches WHERE id = v_plan.paddy_batch_id;
  END IF;
  IF v_number IS NULL THEN
    v_plan.paddy_batch_id := NULL;
    v_number := public.next_godown_batch_number(v_plan.product);
  END IF;
  INSERT INTO public.godown_batches (
    batch_number, product, godown_id, lot_number, variety, quantity, source, paddy_batch_id, created_by
  ) VALUES (
    v_number, v_plan.product, NEW.godown_id, v_plan.lot_number, v_plan.variety, NEW.quantity_qtl,
    v_plan.source, v_plan.paddy_batch_id, COALESCE(auth.uid(), v_plan.created_by)
  );
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.batch_history_stage_node(p_batch_id uuid, p_depth integer, OUT o_stage jsonb, OUT o_sources uuid[])
 RETURNS record
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_sources uuid[] := ARRAY[]::uuid[];
  v_operation uuid;
  v_dried record;
  v_op record;
BEGIN
  o_sources := ARRAY[]::uuid[];
  IF p_batch_id IS NULL THEN
    RETURN;
  END IF;

  SELECT d.id, d.batch_number, d.process, d.variety, d.total_quantity, d.created_at
  INTO v_dried
  FROM public.dried_plant_batches AS d
  WHERE d.id = p_batch_id;

  IF FOUND THEN
    SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_source_batch_id, s.cooked_plant_batch_id)), ARRAY[]::uuid[])
    INTO v_sources
    FROM public.dried_plant_batch_sources AS s
    WHERE s.dried_plant_batch_id = p_batch_id;

    o_stage := jsonb_build_object(
      'stage_id', v_dried.id,
      'kind', 'dry',
      'label', 'Drying Batch ' || v_dried.batch_number,
      'depth', p_depth,
      'process', v_dried.process,
      'variety', v_dried.variety,
      'quantity', v_dried.total_quantity,
      'started_at', COALESCE(
        (SELECT min(r.started_at) FROM public.dryer_runs AS r WHERE r.dried_plant_batch_id = p_batch_id),
        v_dried.created_at),
      'runs', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'run_number', r.run_number,
          'process_done', 'dry',
          'started_at', r.started_at,
          'ended_at', r.ended_at,
          'seconds', GREATEST(0, EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at)))::bigint
        ) ORDER BY r.started_at)
        FROM public.dryer_runs AS r
        WHERE r.dried_plant_batch_id = p_batch_id AND r.started_at IS NOT NULL), '[]'::jsonb),
      'adjustments', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'id', t.id, 'direction', t.direction, 'reason', t.reason, 'quantity', t.quantity,
          'base_quantity', t.base_quantity, 'received_quantity', t.received_quantity, 'workflow', t.workflow_type,
          'source', (SELECT sp.name FROM public.storage_places AS sp WHERE sp.id = t.source_place_id),
          'destination', (SELECT sp.name FROM public.storage_places AS sp WHERE sp.id = t.destination_place_id),
          'created_at', t.applied_at
        ) ORDER BY t.applied_at, t.id)
        FROM public.transfer_adjustments AS t
        WHERE t.status = 'applied' AND (t.dried_plant_batch_id = p_batch_id
           OR t.plant_batch_id = ANY (
             SELECT s.plant_batch_id FROM public.dried_plant_batch_sources AS s
             WHERE s.dried_plant_batch_id = p_batch_id AND s.plant_batch_id IS NOT NULL)
           OR t.paddy_issued_for_production_id = ANY (
             SELECT a.source_issue_id FROM public.dried_plant_batch_sources AS s
             JOIN public.plant_batch_source_allocations AS a ON a.plant_batch_id = s.plant_batch_id
             WHERE s.dried_plant_batch_id = p_batch_id AND a.source_issue_id IS NOT NULL))), '[]'::jsonb),
      'analyses', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'id', a.id, 'stage', a.stage, 'broken', a.broken, 'rice', a.rice,
          'discolour_grain', a.discolour_grain, 'moisture', a.moisture, 'created_at', a.created_at
        ) ORDER BY a.created_at)
        FROM public.analysis_records AS a
        WHERE a.dried_plant_batch_id = p_batch_id
           OR a.plant_batch_id = ANY (
             SELECT s.plant_batch_id
             FROM public.dried_plant_batch_sources AS s
             WHERE s.dried_plant_batch_id = p_batch_id AND s.plant_batch_id IS NOT NULL)), '[]'::jsonb)
    );
  ELSIF EXISTS (SELECT 1 FROM public.plant_batches AS pb WHERE pb.id = p_batch_id) THEN
    SELECT COALESCE(array_agg(DISTINCT a.source_batch_id), ARRAY[]::uuid[])
    INTO v_sources
    FROM public.plant_batch_source_allocations AS a
    WHERE a.plant_batch_id = p_batch_id AND a.source_batch_id IS NOT NULL;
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
      SELECT o.id, o.batch_number, o.process, o.source_variety, o.quantity, o.created_at
      INTO v_op
      FROM public.cooker_operations AS o
      WHERE o.id = v_operation;

      SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_plant_batch_id)), ARRAY[]::uuid[])
      INTO v_sources
      FROM public.cooker_operation_sources AS s
      WHERE s.cooker_operation_id = v_operation
        AND COALESCE(s.plant_batch_id, s.dried_plant_batch_id) IS NOT NULL;

      o_stage := jsonb_build_object(
        'stage_id', v_op.id,
        'kind', 'cook',
        'label', CASE WHEN (SELECT sp.type FROM public.storage_places AS sp
                            JOIN public.cooker_operations AS co ON co.cooker_id = sp.id
                            WHERE co.id = v_operation) = 'boiler'
                      THEN 'Boiling Batch ' ELSE 'Cooking Batch ' END || COALESCE(
          (SELECT cpb.batch_number FROM public.cooker_plant_batches AS cpb
           WHERE cpb.cooker_operation_id = v_operation ORDER BY cpb.created_at LIMIT 1),
          v_op.batch_number)::text,
        'depth', p_depth,
        'process', v_op.process,
        'variety', v_op.source_variety,
        'quantity', v_op.quantity,
        'started_at', COALESCE(
          (SELECT min(r.started_at) FROM public.cooker_runs AS r WHERE r.cooker_operation_id = v_operation),
          v_op.created_at),
        'runs', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'run_number', r.run_number,
            'process_done', CASE WHEN r.process_done = 'boiled' THEN 'boil' ELSE 'steam' END,
            'started_at', r.started_at,
            'ended_at', r.ended_at,
            'seconds', GREATEST(0, EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at)))::bigint
          ) ORDER BY r.started_at)
          FROM public.cooker_runs AS r
          WHERE r.cooker_operation_id = v_operation AND r.started_at IS NOT NULL), '[]'::jsonb),
        'adjustments', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'id', t.id, 'direction', t.direction, 'reason', t.reason, 'quantity', t.quantity,
            'base_quantity', t.base_quantity, 'received_quantity', t.received_quantity, 'workflow', t.workflow_type,
            'source', (SELECT sp.name FROM public.storage_places AS sp WHERE sp.id = t.source_place_id),
            'destination', (SELECT sp.name FROM public.storage_places AS sp WHERE sp.id = t.destination_place_id),
            'created_at', t.applied_at
          ) ORDER BY t.applied_at, t.id)
          FROM public.transfer_adjustments AS t
          WHERE t.status = 'applied' AND (t.cooker_operation_id = v_operation
             OR t.plant_batch_id = ANY (
               SELECT s.plant_batch_id FROM public.cooker_operation_sources AS s
               WHERE s.cooker_operation_id = v_operation AND s.plant_batch_id IS NOT NULL)
             OR t.paddy_issued_for_production_id = ANY (
               SELECT a.source_issue_id FROM public.cooker_operation_sources AS s
               JOIN public.plant_batch_source_allocations AS a ON a.plant_batch_id = s.plant_batch_id
               WHERE s.cooker_operation_id = v_operation AND a.source_issue_id IS NOT NULL))), '[]'::jsonb),
        'analyses', COALESCE((
          SELECT jsonb_agg(jsonb_build_object(
            'id', a.id, 'stage', a.stage, 'broken', a.broken, 'rice', a.rice,
            'discolour_grain', a.discolour_grain, 'moisture', a.moisture, 'created_at', a.created_at
          ) ORDER BY a.created_at)
          FROM public.cooker_analysis_records AS a
          WHERE a.cooker_operation_id = v_operation
             OR a.cooked_plant_batch_id = ANY (
               SELECT c.id FROM public.cooked_plant_batches AS c WHERE c.cooker_operation_id = v_operation)
             OR a.cooker_plant_batch_id = ANY (
               SELECT c.id FROM public.cooker_plant_batches AS c WHERE c.cooker_operation_id = v_operation)
             OR a.pending_load_key = ANY (
               SELECT 'plant-batch:' || s.plant_batch_id::text
               FROM public.cooker_operation_sources AS s
               WHERE s.cooker_operation_id = v_operation AND s.plant_batch_id IS NOT NULL)), '[]'::jsonb)
      );
    END IF;
  END IF;

  o_sources := COALESCE(v_sources, ARRAY[]::uuid[]);
END;
$function$;

CREATE OR REPLACE FUNCTION public.batch_lineage_node(p_batch_id uuid, OUT o_ids uuid[], OUT o_sources uuid[])
 RETURNS record
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_ids uuid[] := ARRAY[]::uuid[];
  v_sources uuid[] := ARRAY[]::uuid[];
  v_issues uuid[] := ARRAY[]::uuid[];
  v_operation uuid;
BEGIN
  o_ids := ARRAY[]::uuid[];
  o_sources := ARRAY[]::uuid[];
  IF p_batch_id IS NULL THEN
    RETURN;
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
      v_ids := v_ids || v_operation
        || COALESCE((SELECT array_agg(c.id) FROM public.cooked_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[])
        || COALESCE((SELECT array_agg(c.id) FROM public.cooker_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[])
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

  o_ids := v_ids;
  o_sources := COALESCE(v_sources, ARRAY[]::uuid[]);
END;
$function$;

CREATE OR REPLACE FUNCTION public.batch_process_node(p_batch_id uuid, OUT o_dry bigint, OUT o_boil bigint, OUT o_steam bigint, OUT o_sources uuid[])
 RETURNS record
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_dry bigint := 0;
  v_boil bigint := 0;
  v_steam bigint := 0;
  v_sources uuid[] := ARRAY[]::uuid[];
  v_operation uuid;
BEGIN
  o_dry := 0; o_boil := 0; o_steam := 0;
  o_sources := ARRAY[]::uuid[];
  IF p_batch_id IS NULL THEN
    RETURN;
  END IF;

  IF EXISTS (SELECT 1 FROM public.dried_plant_batches AS d WHERE d.id = p_batch_id) THEN
    SELECT COALESCE(SUM(GREATEST(0, EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at)))::bigint), 0)::bigint
    INTO v_dry
    FROM public.dryer_runs AS r
    WHERE r.dried_plant_batch_id = p_batch_id AND r.started_at IS NOT NULL;

    SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_source_batch_id, s.cooked_plant_batch_id)), ARRAY[]::uuid[])
    INTO v_sources
    FROM public.dried_plant_batch_sources AS s
    WHERE s.dried_plant_batch_id = p_batch_id;
  ELSIF EXISTS (SELECT 1 FROM public.plant_batches AS pb WHERE pb.id = p_batch_id) THEN
    SELECT COALESCE(array_agg(DISTINCT a.source_batch_id), ARRAY[]::uuid[])
    INTO v_sources
    FROM public.plant_batch_source_allocations AS a
    WHERE a.plant_batch_id = p_batch_id AND a.source_batch_id IS NOT NULL;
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
      SELECT
        COALESCE(SUM(GREATEST(0, EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at)))::bigint)
          FILTER (WHERE r.process_done = 'boiled'), 0)::bigint,
        COALESCE(SUM(GREATEST(0, EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at)))::bigint)
          FILTER (WHERE r.process_done IS DISTINCT FROM 'boiled'), 0)::bigint
      INTO v_boil, v_steam
      FROM public.cooker_runs AS r
      WHERE r.cooker_operation_id = v_operation AND r.started_at IS NOT NULL;

      SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_plant_batch_id)), ARRAY[]::uuid[])
      INTO v_sources
      FROM public.cooker_operation_sources AS s
      WHERE s.cooker_operation_id = v_operation
        AND COALESCE(s.plant_batch_id, s.dried_plant_batch_id) IS NOT NULL;
    END IF;
  END IF;

  o_dry := COALESCE(v_dry, 0); o_boil := COALESCE(v_boil, 0); o_steam := COALESCE(v_steam, 0);
  o_sources := COALESCE(v_sources, ARRAY[]::uuid[]);
END;
$function$;

CREATE OR REPLACE FUNCTION public.batch_history_stages(p_batch_id uuid, p_depth integer DEFAULT 0)
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_frontier uuid[];
  v_next uuid[];
  v_seen uuid[];
  v_depth integer := COALESCE(p_depth, 0);
  v_id uuid;
  v_source uuid;
  v_node record;
BEGIN
  IF p_batch_id IS NULL THEN
    RETURN;
  END IF;
  v_frontier := ARRAY[p_batch_id];
  v_seen := ARRAY[p_batch_id];

  WHILE COALESCE(cardinality(v_frontier), 0) > 0
  LOOP
    v_next := ARRAY[]::uuid[];
    FOREACH v_id IN ARRAY v_frontier
    LOOP
      SELECT n.o_stage, n.o_sources INTO v_node
      FROM public.batch_history_stage_node(v_id, v_depth) AS n;
      IF v_node.o_stage IS NOT NULL THEN
        RETURN NEXT v_node.o_stage;
      END IF;
      FOREACH v_source IN ARRAY COALESCE(v_node.o_sources, ARRAY[]::uuid[])
      LOOP
        CONTINUE WHEN v_source IS NULL OR v_source = ANY (v_seen);
        v_seen := v_seen || v_source;
        v_next := v_next || v_source;
      END LOOP;
    END LOOP;
    v_frontier := v_next;
    v_depth := v_depth + 1;
  END LOOP;
END;
$function$;

CREATE OR REPLACE FUNCTION public.batch_history(p_batch_id uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  SELECT COALESCE(jsonb_agg(stage ORDER BY (stage->>'depth')::int, stage->>'started_at', stage->>'stage_id'), '[]'::jsonb)
  FROM (
    SELECT DISTINCT ON (s->>'stage_id') s AS stage
    FROM public.batch_history_stages(p_batch_id, 0) AS s
    ORDER BY s->>'stage_id', (s->>'depth')::int
  ) AS stages
$function$;

CREATE OR REPLACE FUNCTION public.batch_lineage_ids(p_batch_id uuid, p_depth integer DEFAULT 0)
 RETURNS uuid[]
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_ids uuid[] := ARRAY[]::uuid[];
  v_frontier uuid[];
  v_next uuid[];
  v_seen uuid[];
  v_id uuid;
  v_source uuid;
  v_node record;
BEGIN
  IF p_batch_id IS NULL THEN
    RETURN v_ids;
  END IF;
  v_frontier := ARRAY[p_batch_id];
  v_seen := ARRAY[p_batch_id];

  WHILE COALESCE(cardinality(v_frontier), 0) > 0
  LOOP
    v_next := ARRAY[]::uuid[];
    FOREACH v_id IN ARRAY v_frontier
    LOOP
      SELECT n.o_ids, n.o_sources INTO v_node FROM public.batch_lineage_node(v_id) AS n;
      v_ids := v_ids || COALESCE(v_node.o_ids, ARRAY[]::uuid[]);
      FOREACH v_source IN ARRAY COALESCE(v_node.o_sources, ARRAY[]::uuid[])
      LOOP
        CONTINUE WHEN v_source IS NULL OR v_source = ANY (v_seen) OR v_source = ANY (v_ids);
        v_seen := v_seen || v_source;
        v_next := v_next || v_source;
      END LOOP;
    END LOOP;
    v_frontier := v_next;
  END LOOP;

  RETURN ARRAY(SELECT DISTINCT x FROM unnest(v_ids) AS x WHERE x IS NOT NULL);
END;
$function$;

CREATE OR REPLACE FUNCTION public.batch_process_seconds(p_batch_id uuid, p_depth integer DEFAULT 0)
 RETURNS TABLE(dry_seconds bigint, boil_seconds bigint, steam_seconds bigint)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_nodes jsonb := '{}'::jsonb;
  v_totals jsonb := '{}'::jsonb;
  v_frontier uuid[];
  v_next uuid[];
  v_seen uuid[];
  v_id uuid;
  v_source uuid;
  v_node record;
  v_entry record;
  v_child record;
  v_new jsonb;
  v_changed boolean;
  v_round integer := 0;
BEGIN
  IF p_batch_id IS NULL THEN
    RETURN QUERY SELECT 0::bigint, 0::bigint, 0::bigint;
    RETURN;
  END IF;
  v_frontier := ARRAY[p_batch_id];
  v_seen := ARRAY[p_batch_id];

  WHILE COALESCE(cardinality(v_frontier), 0) > 0
  LOOP
    v_next := ARRAY[]::uuid[];
    FOREACH v_id IN ARRAY v_frontier
    LOOP
      SELECT n.o_dry, n.o_boil, n.o_steam, n.o_sources INTO v_node
      FROM public.batch_process_node(v_id) AS n;
      v_nodes := v_nodes || jsonb_build_object(v_id::text, jsonb_build_object(
        'own', jsonb_build_array(v_node.o_dry, v_node.o_boil, v_node.o_steam),
        'src', to_jsonb(COALESCE(v_node.o_sources, ARRAY[]::uuid[]))));
      v_totals := v_totals || jsonb_build_object(v_id::text,
        jsonb_build_array(v_node.o_dry, v_node.o_boil, v_node.o_steam));
      FOREACH v_source IN ARRAY COALESCE(v_node.o_sources, ARRAY[]::uuid[])
      LOOP
        CONTINUE WHEN v_source IS NULL OR v_source = ANY (v_seen);
        v_seen := v_seen || v_source;
        v_next := v_next || v_source;
      END LOOP;
    END LOOP;
    v_frontier := v_next;
  END LOOP;

  LOOP
    v_round := v_round + 1;
    v_changed := false;
    FOR v_entry IN SELECT e.key AS id, e.value AS node FROM jsonb_each(v_nodes) AS e
    LOOP
      SELECT
        COALESCE(max((v_totals -> src.id ->> 0)::bigint), 0) AS dry,
        COALESCE(max((v_totals -> src.id ->> 1)::bigint), 0) AS boil,
        COALESCE(max((v_totals -> src.id ->> 2)::bigint), 0) AS steam
      INTO v_child
      FROM jsonb_array_elements_text(v_entry.node -> 'src') AS src(id)
      WHERE src.id <> v_entry.id AND v_totals ? src.id;

      v_new := jsonb_build_array(
        (v_entry.node -> 'own' ->> 0)::bigint + v_child.dry,
        (v_entry.node -> 'own' ->> 1)::bigint + v_child.boil,
        (v_entry.node -> 'own' ->> 2)::bigint + v_child.steam);
      IF v_new IS DISTINCT FROM (v_totals -> v_entry.id) THEN
        v_totals := jsonb_set(v_totals, ARRAY[v_entry.id], v_new);
        v_changed := true;
      END IF;
    END LOOP;
    EXIT WHEN NOT v_changed OR v_round > cardinality(v_seen);
  END LOOP;

  RETURN QUERY SELECT
    (v_totals -> p_batch_id::text ->> 0)::bigint,
    (v_totals -> p_batch_id::text ->> 1)::bigint,
    (v_totals -> p_batch_id::text ->> 2)::bigint;
END;
$function$;

