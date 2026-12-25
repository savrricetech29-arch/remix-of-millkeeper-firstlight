-- Rice can be sold from wherever it is kept, and every sale records where it was loaded from.
ALTER TABLE public.mill_settings ADD COLUMN IF NOT EXISTS sell_unpolished_rice boolean NOT NULL DEFAULT false;

ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS source_place_id uuid REFERENCES public.storage_places(id) ON DELETE SET NULL;
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS source_place_name text;
CREATE INDEX IF NOT EXISTS idx_sales_source_place_id ON public.sales (source_place_id);

-- A lot of rice keeps whether it is finished (polished) or unpolished when it moves between silos.
ALTER TABLE public.drying_events ADD COLUMN IF NOT EXISTS rice_stage text;
ALTER TABLE public.drying_events ADD COLUMN IF NOT EXISTS sale_id uuid REFERENCES public.sales(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_drying_events_sale_id ON public.drying_events (sale_id);

CREATE OR REPLACE FUNCTION public.move_stock_between_storage(p_source_id uuid, p_destination_id uuid, p_lots jsonb, p_remarks text DEFAULT NULL::text)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_kinds text[] := ARRAY['paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo'];
  v_source public.storage_places;
  v_destination public.storage_places;
  v_source_qty numeric;
  v_lot jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_event_at timestamptz := now();
  v_event_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can move stock';
  END IF;
  IF p_source_id IS NULL OR p_destination_id IS NULL OR p_source_id = p_destination_id THEN
    RAISE EXCEPTION 'Choose two different containers';
  END IF;
  IF jsonb_typeof(p_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lots) = 0 THEN
    RAISE EXCEPTION 'Nothing to move';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id IN (p_source_id, p_destination_id)
  ORDER BY id
  FOR UPDATE;
  SELECT * INTO v_source FROM public.storage_places WHERE id = p_source_id;
  SELECT * INTO v_destination FROM public.storage_places WHERE id = p_destination_id;
  IF v_source.id IS NULL OR NOT (v_source.type = ANY (v_kinds)) THEN
    RAISE EXCEPTION 'This container cannot be moved out of directly';
  END IF;
  IF v_destination.id IS NULL OR NOT (v_destination.type = ANY (v_kinds)) THEN
    RAISE EXCEPTION 'This container cannot be moved into directly';
  END IF;
  PERFORM public.assert_storage_locations_available(ARRAY[p_source_id, p_destination_id]);

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total
  FROM jsonb_array_elements(p_lots) AS lot;
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;

  v_source_qty := COALESCE(v_source.quantity, (
    SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = p_source_id
  ), 0);
  IF v_total > v_source_qty + 0.0001 THEN
    RAISE EXCEPTION 'Only % is in % to move', v_source_qty, v_source.name;
  END IF;
  IF v_destination.capacity IS NOT NULL
     AND COALESCE(v_destination.quantity, 0) + v_total > v_destination.capacity + 0.0001 THEN
    RAISE EXCEPTION '% does not have enough room left', v_destination.name;
  END IF;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(p_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;

    -- Movement record the Silos and Plant screens read: left the source, arrived in the destination.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
      rice_stage
    ) VALUES (
      p_source_id, p_destination_id, v_qty, 'unloaded', v_event_at, v_event_at,
      NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'process_done', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'batch_name', '')), ''),
      NULLIF(v_lot->>'plant_batch_id', '')::uuid,
      NULLIF(v_lot->>'dried_plant_batch_id', '')::uuid,
      NULLIF(v_lot->>'cooked_plant_batch_id', '')::uuid,
      (SELECT issue.id FROM public.paddy_issued_for_production AS issue
        WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid),
      CASE WHEN v_lot->>'rice_stage' IN ('finished', 'unpolished') THEN v_lot->>'rice_stage' END
    )
    RETURNING id INTO v_event_id;

    IF v_destination.type = 'godown_silos' THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (p_destination_id, COALESCE(NULLIF(trim(COALESCE(v_lot->>'lot_number', '')), ''), '—'), v_qty)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;
  END LOOP;

  IF v_source.type = 'godown_silos' THEN
    PERFORM public.take_from_godown_lots(p_source_id, v_total);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - v_total),
      loading_process = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_variety END,
      remarks = COALESCE(NULLIF(trim(COALESCE(p_remarks, '')), ''), remarks)
  WHERE id = p_source_id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total,
      loaded_at = v_event_at
  WHERE id = p_destination_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES
  (p_source_id, 'unloaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid()),
  (p_destination_id, 'loaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid());

  RETURN v_total;
END;
$function$;

-- Sells rice out of a final rice silo, a rice silo or a godown silo. Each lot names how much
-- it gives; a lot still on its polishing record is taken from that record, every other lot
-- leaves a 'sold' movement so the silo's lots drop by the same amount.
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
  IF v_source.id IS NULL OR v_source.type NOT IN ('final_rice_silo', 'rice_silo', 'godown_silos') THEN
    RAISE EXCEPTION 'Rice can be sold from a final rice silo, a rice silo or a godown silo';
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
