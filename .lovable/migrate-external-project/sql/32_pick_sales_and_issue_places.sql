-- The places Sales may load from and Issue to Production may load into are picked in
-- Settings like the allowed destinations: one row each in transfer_destination_rules
-- (source_type 'sales' and 'issue_to_production'), kinds in destination_types and the
-- units taken out one by one in excluded_ids.
INSERT INTO public.transfer_destination_rules (source_type, destination_types, excluded_ids)
SELECT 'issue_to_production', settings.issue_to_production_kinds, '{}'
FROM public.mill_settings AS settings
WHERE settings.id = 1 AND settings.issue_to_production_kinds <> ARRAY['paddy_silo']
ON CONFLICT (source_type) DO NOTHING;

COMMENT ON COLUMN public.mill_settings.issue_to_production_kinds IS
  'DEPRECATED: replaced by the issue_to_production row in transfer_destination_rules';

CREATE OR REPLACE FUNCTION public.complete_silo_loading(silo_id uuid, expected_issue_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_issue_id uuid;
  v_qty_qtl numeric := 0;
  v_assigned_qtl numeric := 0;
  v_run record;
  v_type text;
  v_process text;
  v_variety text;
  v_lot text;
  v_machine boolean;
  v_batch_id uuid;
  v_plant_batch_id uuid;
BEGIN
  SELECT sp.loading_issue_id, sp.loading_qty_qtl, sp.type, sp.loading_process, sp.loading_variety
  INTO v_issue_id, v_qty_qtl, v_type, v_process, v_variety
  FROM public.storage_places sp
  WHERE sp.id = silo_id
    AND sp.activity_status = 'loading'
    AND (expected_issue_id IS NULL OR sp.loading_issue_id = expected_issue_id)
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN;
  END IF;
  v_machine := v_type IN ('dryer', 'cooker', 'boiler');

  UPDATE public.storage_places sp
  SET activity_status = 'holding',
      loaded_at = now(),
      loading_completed_by = auth.uid()
  WHERE sp.id = silo_id
    AND sp.activity_status = 'loading'
    AND (expected_issue_id IS NULL OR sp.loading_issue_id = expected_issue_id);

  IF v_qty_qtl IS NOT NULL AND v_qty_qtl > 0 THEN
    UPDATE public.storage_places sp
    SET quantity = COALESCE(sp.quantity, (
          SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = sp.id
        ), 0) + CASE WHEN v_machine THEN 0 ELSE v_qty_qtl END,
        loading_qty_qtl = NULL,
        loading_issue_id = NULL,
        loading_batti_id = NULL,
        loading_process = NULL,
        loading_variety = NULL,
        loading_started_at = NULL,
        loading_started_by = NULL
    WHERE sp.id = silo_id
      AND sp.activity_status = 'holding'
      AND (expected_issue_id IS NULL OR sp.loading_issue_id = expected_issue_id OR sp.loading_issue_id IS NULL);
  ELSE
    UPDATE public.storage_places sp
    SET loading_qty_qtl = NULL,
        loading_issue_id = NULL,
        loading_batti_id = NULL,
        loading_process = NULL,
        loading_variety = NULL,
        loading_started_at = NULL,
        loading_started_by = NULL
    WHERE sp.id = silo_id
      AND sp.activity_status = 'holding';
  END IF;

  -- A paddy silo reads its lots from the issue's production records. Any other kind of
  -- container gets an arrival in the movement record instead, like every other load into it.
  IF v_machine THEN
    -- A dryer, cooker or boiler does not store the paddy: it arrives as a load that the
    -- machine can start in Plant, like an unload from another machine.
    UPDATE public.storage_places SET activity_status = NULL WHERE id = silo_id;
    IF COALESCE(v_qty_qtl, 0) > 0 THEN
      SELECT issue.batch_id INTO v_batch_id
      FROM public.paddy_issued_for_production AS issue WHERE issue.id = v_issue_id;
      v_plant_batch_id := gen_random_uuid();
      INSERT INTO public.plant_batches(
        id, drying_session_id, plant_batch_number, originating_issue_id,
        source_batch_type, source_batch_id, issued_quantity, lifecycle_version
      ) VALUES (
        v_plant_batch_id, 'clean-issue-' || gen_random_uuid()::text, nextval('public.plant_batch_seq'),
        v_issue_id, 'paddy_batch', v_batch_id, v_qty_qtl, 'clean_v1'
      );
      IF v_type = 'dryer' THEN
        INSERT INTO public.dryer_holding_entries(dryer_id, plant_batch_id, quantity, status, entered_at, transferred_at)
        VALUES (silo_id, v_plant_batch_id, v_qty_qtl, 'open', now(), now());
      ELSE
        INSERT INTO public.cooker_holding_entries(cooker_id, plant_batch_id, quantity, status, entered_at, transferred_at)
        VALUES (silo_id, v_plant_batch_id, v_qty_qtl, 'open', now(), now());
      END IF;
      INSERT INTO public.plant_batch_source_allocations(
        plant_batch_id, source_silo_id, source_batch_type, source_batch_id, source_issue_id, quantity
      ) VALUES (
        v_plant_batch_id, NULL, 'paddy_batch', v_batch_id, v_issue_id, v_qty_qtl
      );
    END IF;
  ELSIF v_type IS DISTINCT FROM 'paddy_silo' AND COALESCE(v_qty_qtl, 0) > 0 THEN
    INSERT INTO public.drying_events(
      unload_silo_id, qty, status, created_at, unloaded_at, process, variety,
      paddy_issued_for_production_id
    ) VALUES (
      silo_id, v_qty_qtl, 'unloaded', now(), now(),
      NULLIF(trim(COALESCE(v_process, '')), ''), NULLIF(trim(COALESCE(v_variety, '')), ''),
      v_issue_id
    );
    IF v_type = 'godown_silos' THEN
      SELECT NULLIF(trim(intake.lot_number), '') INTO v_lot
      FROM public.paddy_issued_for_production AS issue
      JOIN public.paddy_intakes AS intake ON intake.batch_id = issue.batch_id
      WHERE issue.id = v_issue_id AND NULLIF(trim(intake.lot_number), '') IS NOT NULL
      LIMIT 1;
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (silo_id, COALESCE(v_lot, '—'), v_qty_qtl)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = now();
    END IF;
  END IF;

  IF v_issue_id IS NOT NULL AND v_type = 'paddy_silo' THEN
    -- What this issue already has on this silo counts first, so records meant for another
    -- container are not pulled in.
    SELECT COALESCE(SUM(pr.paddy_used_qtl), 0) INTO v_assigned_qtl
    FROM public.production_runs pr
    WHERE pr.paddy_issued_for_production_id = v_issue_id AND pr.paddy_silo_id = silo_id;
    FOR v_run IN
      SELECT pr.id, pr.paddy_used_qtl
      FROM public.production_runs pr
      WHERE pr.paddy_issued_for_production_id = v_issue_id
        AND pr.paddy_silo_id IS NULL
      ORDER BY pr.created_at
    LOOP
      EXIT WHEN v_assigned_qtl >= COALESCE(v_qty_qtl, 0);
      UPDATE public.production_runs pr
      SET paddy_silo_id = silo_id
      WHERE pr.id = v_run.id;
      v_assigned_qtl := v_assigned_qtl + COALESCE(v_run.paddy_used_qtl, 0);
    END LOOP;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_rice_sale(
  _sale_date date, _dispatch_type public.dispatch_type, _customer_id uuid, _party_id uuid,
  _agency_id uuid, _quantity_qtl numeric, _rate numeric, _total_amount numeric,
  _truck_number text, _notes text, _source_place_id uuid, _lots jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_source public.storage_places;
  v_source_qty numeric;
  v_total numeric := 0;
  v_allow_unpolished boolean;
  v_sale_id uuid;
  v_lot jsonb;
  v_qty numeric;
  v_destination_id uuid;
  v_available numeric;
  v_event_at timestamptz := now();
  v_kinds text[];
  v_excluded uuid[];
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can record a sale';
  END IF;
  IF COALESCE(_quantity_qtl, 0) <= 0 THEN
    RAISE EXCEPTION 'Quantity must be positive';
  END IF;
  IF jsonb_typeof(_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(_lots) = 0 THEN
    RAISE EXCEPTION 'Choose the rice to load';
  END IF;

  SELECT * INTO v_source FROM public.storage_places WHERE id = _source_place_id FOR UPDATE;
  IF v_source.id IS NULL
     OR v_source.type NOT IN ('paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo') THEN
    RAISE EXCEPTION 'Rice can only be sold out of a silo';
  END IF;

  -- The places Sales may load from are picked in Settings; with nothing saved it is the
  -- final rice silos, rice silos and godown silos.
  SELECT rule.destination_types, rule.excluded_ids INTO v_kinds, v_excluded
  FROM public.transfer_destination_rules AS rule
  WHERE rule.source_type = 'sales';
  IF NOT FOUND THEN
    v_kinds := ARRAY['final_rice_silo', 'rice_silo', 'godown_silos'];
    v_excluded := '{}';
  END IF;
  IF NOT (v_source.type = ANY (COALESCE(v_kinds, '{}')))
     OR v_source.id = ANY (COALESCE(v_excluded, '{}')) THEN
    RAISE EXCEPTION 'Settings does not allow sales from %', v_source.name;
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(_lots) AS lot
    WHERE COALESCE(lot->>'rice_stage', '') NOT IN ('finished', 'unpolished')
  ) THEN
    RAISE EXCEPTION 'Only rice can be sold from %', v_source.name;
  END IF;
  SELECT COALESCE(sell_unpolished_rice, false) INTO v_allow_unpolished
  FROM public.mill_settings WHERE id = 1;
  IF NOT COALESCE(v_allow_unpolished, false) AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(_lots) AS lot WHERE lot->>'rice_stage' = 'unpolished'
  ) THEN
    RAISE EXCEPTION 'Selling unpolished rice is turned off in Settings';
  END IF;

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total
  FROM jsonb_array_elements(_lots) AS lot;
  IF abs(v_total - _quantity_qtl) > 0.0005 THEN
    RAISE EXCEPTION 'Selected rice (%) does not equal the sale quantity (%)', v_total, _quantity_qtl;
  END IF;

  v_source_qty := COALESCE(v_source.quantity, (
    SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = _source_place_id
  ), 0);
  IF _quantity_qtl > v_source_qty + 0.0001 THEN
    RAISE EXCEPTION 'Only % is left in %', v_source_qty, v_source.name;
  END IF;

  INSERT INTO public.sales (
    sale_date, dispatch_type, customer_id, party_id, agency_id, product, quantity_qtl,
    rate, total_amount, truck_number, notes, source_place_id, source_place_name, created_by
  ) VALUES (
    _sale_date, _dispatch_type, _customer_id, _party_id, _agency_id, 'rice', _quantity_qtl,
    COALESCE(_rate, 0), COALESCE(_total_amount, 0), _truck_number, _notes,
    _source_place_id, v_source.name, auth.uid()
  )
  RETURNING id INTO v_sale_id;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'Each lot quantity must be positive';
    END IF;
    v_destination_id := NULLIF(v_lot->>'destination_id', '')::uuid;

    IF v_destination_id IS NOT NULL AND v_source.type = 'final_rice_silo' THEN
      SELECT remaining_qty_qtl INTO v_available
      FROM public.polishing_batch_destinations
      WHERE id = v_destination_id AND final_rice_silo_id = _source_place_id
      FOR UPDATE;
      IF NOT FOUND OR v_available + 0.0001 < v_qty THEN
        RAISE EXCEPTION 'That much of this batch is no longer in %', v_source.name;
      END IF;
      UPDATE public.polishing_batch_destinations
      SET remaining_qty_qtl = GREATEST(0, remaining_qty_qtl - v_qty)
      WHERE id = v_destination_id;
    ELSE
      INSERT INTO public.drying_events(
        paddy_silo_id, qty, status, created_at, unloaded_at, process, variety, rice_stage, sale_id
      ) VALUES (
        _source_place_id, v_qty, 'sold', v_event_at, v_event_at,
        NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
        v_lot->>'rice_stage', v_sale_id
      );
    END IF;
  END LOOP;

  IF v_source.type = 'godown_silos' THEN
    PERFORM public.take_from_godown_lots(_source_place_id, _quantity_qtl);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - _quantity_qtl),
      loading_process = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_variety END
  WHERE id = _source_place_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, event_at, metadata, created_by
  ) VALUES (
    _source_place_id, 'unloaded', 'storage_transfer', v_sale_id, _quantity_qtl, 'qtl',
    _source_place_id, v_event_at, jsonb_build_object('sale_id', v_sale_id, 'sold', true), auth.uid()
  );

  RETURN v_sale_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.record_rice_sale(date, public.dispatch_type, uuid, uuid, uuid, numeric, numeric, numeric, text, text, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_rice_sale(date, public.dispatch_type, uuid, uuid, uuid, numeric, numeric, numeric, text, text, uuid, jsonb) TO authenticated, service_role;
