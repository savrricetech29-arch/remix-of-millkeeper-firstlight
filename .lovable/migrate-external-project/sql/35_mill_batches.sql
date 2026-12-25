-- One issue from a Mill paddy silo to the mill is one Mill Batch (MB1, MB2, ...), whatever
-- paddy batches and processes went into it. Where the milled rice is stored is chosen when
-- it comes out of the mill, in one place or several. The MB name travels with the stock as
-- its stored batch name (drying_events.issued_group_key), so a place can hold several MBs.

CREATE SEQUENCE IF NOT EXISTS public.mill_batch_seq;

ALTER TABLE public.mill_transfers ADD COLUMN IF NOT EXISTS mb_number integer;
CREATE UNIQUE INDEX IF NOT EXISTS mill_transfers_mb_number_key
  ON public.mill_transfers (mb_number) WHERE mb_number IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS mill_transfers_batch_number_key
  ON public.mill_transfers (batch_number);

-- Every lot of paddy that went into a Mill Batch, for its reports.
CREATE TABLE public.mill_batch_sources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  mill_transfer_id uuid NOT NULL REFERENCES public.mill_transfers(id) ON DELETE CASCADE,
  quantity numeric NOT NULL CHECK (quantity > 0),
  batch_name text,
  variety text,
  process text,
  process_done text,
  lot_number text,
  paddy_batch_id uuid REFERENCES public.paddy_batches(id) ON DELETE SET NULL,
  paddy_issued_for_production_id uuid REFERENCES public.paddy_issued_for_production(id) ON DELETE SET NULL,
  plant_batch_id uuid REFERENCES public.plant_batches(id) ON DELETE SET NULL,
  dried_plant_batch_id uuid REFERENCES public.dried_plant_batches(id) ON DELETE SET NULL,
  cooked_plant_batch_id uuid REFERENCES public.cooked_plant_batches(id) ON DELETE SET NULL,
  source_event_id uuid REFERENCES public.drying_events(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX mill_batch_sources_mill_transfer_id_idx ON public.mill_batch_sources (mill_transfer_id);
CREATE INDEX mill_batch_sources_paddy_batch_id_idx ON public.mill_batch_sources (paddy_batch_id);
CREATE INDEX mill_batch_sources_issue_id_idx ON public.mill_batch_sources (paddy_issued_for_production_id);
CREATE INDEX mill_batch_sources_plant_batch_id_idx ON public.mill_batch_sources (plant_batch_id);
CREATE INDEX mill_batch_sources_dried_id_idx ON public.mill_batch_sources (dried_plant_batch_id);
CREATE INDEX mill_batch_sources_cooked_id_idx ON public.mill_batch_sources (cooked_plant_batch_id);
CREATE INDEX mill_batch_sources_source_event_id_idx ON public.mill_batch_sources (source_event_id);
GRANT SELECT ON public.mill_batch_sources TO authenticated;
GRANT ALL ON public.mill_batch_sources TO service_role;
ALTER TABLE public.mill_batch_sources ENABLE ROW LEVEL SECURITY;
CREATE POLICY mill_batch_sources_staff_read ON public.mill_batch_sources
  FOR SELECT TO authenticated USING ((SELECT public.is_staff((SELECT auth.uid()))));

-- Where the rice of a Mill Batch was stored when it came out of the mill.
CREATE TABLE public.mill_batch_destinations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  mill_transfer_id uuid NOT NULL REFERENCES public.mill_transfers(id) ON DELETE CASCADE,
  storage_place_id uuid NOT NULL REFERENCES public.storage_places(id) ON DELETE RESTRICT,
  quantity numeric NOT NULL CHECK (quantity > 0),
  arrival_event_id uuid REFERENCES public.drying_events(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX mill_batch_destinations_mill_transfer_id_idx ON public.mill_batch_destinations (mill_transfer_id);
CREATE INDEX mill_batch_destinations_storage_place_id_idx ON public.mill_batch_destinations (storage_place_id);
CREATE INDEX mill_batch_destinations_arrival_event_id_idx ON public.mill_batch_destinations (arrival_event_id);
GRANT SELECT ON public.mill_batch_destinations TO authenticated;
GRANT ALL ON public.mill_batch_destinations TO service_role;
ALTER TABLE public.mill_batch_destinations ENABLE ROW LEVEL SECURITY;
CREATE POLICY mill_batch_destinations_staff_read ON public.mill_batch_destinations
  FOR SELECT TO authenticated USING ((SELECT public.is_staff((SELECT auth.uid()))));

-- Issue to mill: the lots taken out of one Mill paddy silo become one Mill Batch.
CREATE OR REPLACE FUNCTION public.issue_mill_batch(p_source_silo_id uuid, p_lots jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_silo public.storage_places;
  v_lot jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_number integer;
  v_name text;
  v_transfer_id uuid := gen_random_uuid();
  v_event_at timestamptz := now();
  v_event_id uuid;
  v_first_event_id uuid;
  v_issue_id uuid;
  v_paddy_batch_id uuid;
  v_main_issue_id uuid;
  v_main_paddy_batch_id uuid;
  v_plant_batch_id uuid;
  v_cooked_batch_id uuid;
  v_process text;
  v_variety text;
  v_sources jsonb := '[]'::jsonb;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue to the mill';
  END IF;
  IF jsonb_typeof(p_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lots) = 0 THEN
    RAISE EXCEPTION 'Nothing to issue to the mill';
  END IF;
  SELECT * INTO v_silo FROM public.storage_places WHERE id = p_source_silo_id FOR UPDATE;
  IF v_silo.id IS NULL OR v_silo.type <> 'mill_paddy_silo' THEN
    RAISE EXCEPTION 'Issue to the mill from a Mill paddy silo';
  END IF;
  PERFORM public.assert_storage_locations_available(ARRAY[p_source_silo_id]);

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total FROM jsonb_array_elements(p_lots) AS lot;
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;
  IF v_total > COALESCE(v_silo.quantity, 0) + 0.0001 THEN
    RAISE EXCEPTION 'Only % is in % to issue', COALESCE(v_silo.quantity, 0), v_silo.name;
  END IF;

  v_number := nextval('public.mill_batch_seq');
  v_name := 'MB' || v_number;

  FOR v_lot IN
    SELECT lot FROM jsonb_array_elements(p_lots) AS lot
    ORDER BY COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0) DESC
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;
    v_plant_batch_id := (SELECT batch.id FROM public.plant_batches AS batch
      WHERE batch.id = NULLIF(v_lot->>'plant_batch_id', '')::uuid);
    v_cooked_batch_id := (SELECT batch.id FROM public.cooked_plant_batches AS batch
      WHERE batch.id = NULLIF(v_lot->>'cooked_plant_batch_id', '')::uuid);
    -- The paddy batch a lot came from: its own issue, else what its plant or cooking batch records.
    v_issue_id := (SELECT issue.id FROM public.paddy_issued_for_production AS issue
      WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid);
    IF v_issue_id IS NULL AND v_plant_batch_id IS NOT NULL THEN
      SELECT allocation.source_issue_id INTO v_issue_id
      FROM public.plant_batch_source_allocations AS allocation
      WHERE allocation.plant_batch_id = v_plant_batch_id AND allocation.source_issue_id IS NOT NULL
      ORDER BY allocation.quantity DESC LIMIT 1;
      v_issue_id := COALESCE(v_issue_id, (SELECT issue.id FROM public.plant_batches AS batch
        JOIN public.paddy_issued_for_production AS issue ON issue.id = batch.originating_issue_id
        WHERE batch.id = v_plant_batch_id));
    END IF;
    v_paddy_batch_id := COALESCE(
      (SELECT issue.batch_id FROM public.paddy_issued_for_production AS issue WHERE issue.id = v_issue_id),
      (SELECT paddy.id FROM public.plant_batches AS batch
        JOIN public.paddy_batches AS paddy ON paddy.id = batch.paddy_batch_id WHERE batch.id = v_plant_batch_id),
      (SELECT paddy.id FROM public.cooked_plant_batches AS batch
        JOIN public.paddy_batches AS paddy ON paddy.id = batch.paddy_batch_id WHERE batch.id = v_cooked_batch_id),
      (SELECT paddy.id FROM public.cooked_plant_batch_sources AS source
        JOIN public.paddy_batches AS paddy ON paddy.id = source.paddy_batch_id
        WHERE source.cooked_plant_batch_id = v_cooked_batch_id ORDER BY source.quantity DESC LIMIT 1)
    );
    IF v_main_paddy_batch_id IS NULL AND v_paddy_batch_id IS NOT NULL THEN
      v_main_paddy_batch_id := v_paddy_batch_id;
      v_main_issue_id := COALESCE(v_issue_id, (SELECT issue.id FROM public.paddy_issued_for_production AS issue
        WHERE issue.batch_id = v_paddy_batch_id ORDER BY issue.created_at DESC LIMIT 1));
    END IF;

    -- Left the silo for the mill.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id
    ) VALUES (
      p_source_silo_id, NULL, v_qty, 'unloaded', v_event_at, v_event_at,
      NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'process_done', '')), ''),
      v_name,
      v_plant_batch_id,
      (SELECT batch.id FROM public.dried_plant_batches AS batch WHERE batch.id = NULLIF(v_lot->>'dried_plant_batch_id', '')::uuid),
      v_cooked_batch_id,
      v_issue_id
    ) RETURNING id INTO v_event_id;
    v_first_event_id := COALESCE(v_first_event_id, v_event_id);
    v_sources := v_sources || jsonb_build_object(
      'event_id', v_event_id,
      'paddy_batch_id', v_paddy_batch_id,
      'batch_name', trim(COALESCE(v_lot->>'batch_name', '')),
      'lot_number', trim(COALESCE(v_lot->>'lot_number', ''))
    );
  END LOOP;

  IF v_main_issue_id IS NULL OR v_main_paddy_batch_id IS NULL THEN
    RAISE EXCEPTION 'Cannot issue to the mill because the paddy batch this grain came from is not recorded';
  END IF;

  -- A batch of several processes or varieties names them all, the largest first.
  SELECT string_agg(part.value, ', ' ORDER BY part.quantity DESC, part.value) INTO v_process
  FROM (
    SELECT public.mill_process_token(lot->>'process') AS value,
           SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)) AS quantity
    FROM jsonb_array_elements(p_lots) AS lot
    WHERE public.mill_process_token(lot->>'process') <> ''
    GROUP BY 1
  ) AS part;
  SELECT string_agg(part.value, ', ' ORDER BY part.quantity DESC, part.value) INTO v_variety
  FROM (
    SELECT trim(lot->>'variety') AS value,
           SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)) AS quantity
    FROM jsonb_array_elements(p_lots) AS lot
    WHERE trim(COALESCE(lot->>'variety', '')) <> ''
    GROUP BY 1
  ) AS part;

  INSERT INTO public.mill_transfers(
    id, mb_number, source_silo_id, source_event_id, paddy_batch_id, paddy_issued_for_production_id,
    batch_number, quantity, variety, process, issued_at
  ) VALUES (
    v_transfer_id, v_number, p_source_silo_id, v_first_event_id, v_main_paddy_batch_id, v_main_issue_id,
    v_name, v_total,
    COALESCE(v_variety, '—'),
    COALESCE(v_process, 'raw rice'),
    v_event_at
  );

  INSERT INTO public.mill_batch_sources(
    mill_transfer_id, quantity, batch_name, variety, process, process_done, lot_number,
    paddy_batch_id, paddy_issued_for_production_id, plant_batch_id, dried_plant_batch_id,
    cooked_plant_batch_id, source_event_id, created_at
  )
  SELECT v_transfer_id, event.qty, NULLIF(source->>'batch_name', ''), event.variety, event.process,
         event.process_done, NULLIF(source->>'lot_number', ''),
         NULLIF(source->>'paddy_batch_id', '')::uuid,
         event.paddy_issued_for_production_id, event.plant_batch_id, event.dried_plant_batch_id,
         event.cooked_plant_batch_id, event.id, v_event_at
  FROM jsonb_array_elements(v_sources) AS source
  JOIN public.drying_events AS event ON event.id = (source->>'event_id')::uuid;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_total),
      activity_status = 'unloading',
      unloading_qty = v_total
  WHERE id = p_source_silo_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES (
    p_source_silo_id, 'unloading_started', 'issue_to_mill', v_transfer_id, v_total, 'qtl',
    p_source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name', 'To Mill', 'batch_name', v_name), auth.uid()
  );
  RETURN v_transfer_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.issue_mill_batch(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_mill_batch(uuid, jsonb) TO authenticated, service_role;

-- Out of the mill: the rice of one Mill Batch is stored in the places chosen now.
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
    IF v_place.capacity IS NOT NULL AND COALESCE(v_place.quantity, 0) + v_qty > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% does not have enough room left', v_place.name;
    END IF;

    -- Arrived from the mill; the MB name is the stored batch name and stays with the stock.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
      rice_stage
    ) VALUES (
      NULL, v_place.id, v_qty, 'unloaded', v_event_at, v_event_at,
      v_transfer.process, NULLIF(v_transfer.variety, '—'), v_main.process_done, v_transfer.batch_number,
      v_main.plant_batch_id, v_main.dried_plant_batch_id, v_main.cooked_plant_batch_id,
      v_transfer.paddy_issued_for_production_id, 'unpolished'
    ) RETURNING id INTO v_event_id;

    IF v_place.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_place.id, v_transfer.batch_number, v_qty)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Into a dryer, cooker or boiler it arrives as a load that machine can start.
    IF v_place.type IN ('dryer', 'cooker', 'boiler') THEN
      PERFORM public.receive_into_machine(
        v_place.id, v_qty, v_transfer.source_silo_id,
        CASE WHEN v_main.cooked_plant_batch_id IS NOT NULL THEN 'cooked_plant_batch'
             WHEN v_main.dried_plant_batch_id IS NOT NULL THEN 'dried_plant_batch'
             ELSE 'paddy_batch' END,
        COALESCE(v_main.cooked_plant_batch_id, v_main.dried_plant_batch_id, v_transfer.paddy_batch_id),
        v_event_at
      );
    END IF;

    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_qty, loaded_at = v_event_at
    WHERE id = v_place.id;

    INSERT INTO public.mill_batch_destinations(mill_transfer_id, storage_place_id, quantity, arrival_event_id, created_at)
    VALUES (p_mill_transfer_id, v_place.id, v_qty, v_event_id, v_event_at);

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by
    ) VALUES (
      v_place.id, 'loaded', 'issue_to_mill', p_mill_transfer_id, v_qty, 'qtl',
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
    v_transfer.source_silo_id, 'unloaded', 'issue_to_mill', p_mill_transfer_id, v_transfer.quantity, 'qtl',
    v_transfer.source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name', 'Mill', 'batch_name', v_transfer.batch_number,
      'variety', v_transfer.variety, 'process', v_transfer.process), auth.uid()
  );
  RETURN true;
END;
$function$;
REVOKE ALL ON FUNCTION public.complete_mill_batch(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_mill_batch(uuid, jsonb) TO authenticated, service_role;

COMMENT ON FUNCTION public.issue_to_mill(uuid, uuid) IS 'DEPRECATED: replaced by issue_mill_batch';
COMMENT ON FUNCTION public.complete_mill_transfer(uuid) IS 'DEPRECATED: replaced by complete_mill_batch';

-- A process stored on a Mill Batch source counts as in use.
CREATE OR REPLACE FUNCTION public.mill_process_usage()
 RETURNS TABLE(process_key text, record_count bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  WITH stored AS (
    SELECT process AS v FROM public.paddy_batches
    UNION ALL SELECT process FROM public.paddy_issued_for_production
    UNION ALL SELECT process FROM public.plant_batches
    UNION ALL SELECT process FROM public.dried_plant_batches
    UNION ALL SELECT process FROM public.cooked_plant_batches
    UNION ALL SELECT process FROM public.cooker_plant_batches
    UNION ALL SELECT process FROM public.cooker_operations
    UNION ALL SELECT source_process FROM public.cooker_operations
    UNION ALL SELECT process FROM public.drying_events
    UNION ALL SELECT process FROM public.mill_transfers
    UNION ALL SELECT process FROM public.mill_batch_sources
    UNION ALL SELECT process FROM public.polishing_runs
    UNION ALL SELECT process FROM public.production_runs
    UNION ALL SELECT process FROM public.rice_batches
    UNION ALL SELECT loading_process FROM public.storage_places
  ),
  tokens AS (
    SELECT public.mill_process_token(part) AS token
    FROM stored, LATERAL regexp_split_to_table(stored.v, ',') AS part
    WHERE stored.v IS NOT NULL AND trim(part) <> ''
  ),
  counted AS (
    SELECT token, replace(token, ' ', '') AS compact, count(*) AS n FROM tokens GROUP BY token
  )
  SELECT p.process_key,
         COALESCE((
           SELECT sum(c.n) FROM counted AS c
           WHERE c.compact IN (
             SELECT replace(public.mill_process_token(x), ' ', '')
             FROM unnest(ARRAY[p.process_key, p.name] || p.aliases) AS x)
         ), 0)::bigint
  FROM public.mill_processes AS p;
$function$;
