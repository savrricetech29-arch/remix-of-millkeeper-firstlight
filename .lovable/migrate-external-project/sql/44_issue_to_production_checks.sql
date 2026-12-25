-- Issue to Production: the load is started in one step that checks everything first, and
-- completing it checks staff, other movements and the room left after additions.

-- May this place take this much more grain right now? Raises with the reason when not.
CREATE OR REPLACE FUNCTION public.assert_place_can_receive_load(p_place_id uuid, p_quantity numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_place public.storage_places;
  v_phase text;
BEGIN
  SELECT * INTO v_place FROM public.storage_places WHERE id = p_place_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This place does not exist';
  END IF;
  IF COALESCE(p_quantity, 0) <= 0 THEN
    RAISE EXCEPTION 'Enter a quantity for %', v_place.name;
  END IF;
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
  IF v_place.capacity IS NOT NULL
     AND COALESCE(v_place.quantity, 0) + COALESCE(p_quantity, 0) > v_place.capacity + 0.0001 THEN
    RAISE EXCEPTION '% has room for only % ton', v_place.name,
      round(GREATEST(v_place.capacity - COALESCE(v_place.quantity, 0), 0), 3);
  END IF;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.assert_place_can_receive_load(uuid, numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.assert_place_can_receive_load(uuid, numeric) TO service_role;

CREATE OR REPLACE FUNCTION public.record_silo_loading_start(silo_id uuid, issue_id uuid, qty_qtl numeric, batti_id uuid, process_text text, variety_text text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can start a load';
  END IF;
  PERFORM public.assert_place_can_receive_load(silo_id, qty_qtl);
  UPDATE public.storage_places AS sp
  SET activity_status = 'loading',
      loading_started_at = now(),
      loading_issue_id = issue_id,
      loading_qty_qtl = qty_qtl,
      loading_batti_id = batti_id,
      loading_process = process_text,
      loading_variety = variety_text,
      loading_started_by = auth.uid()
  WHERE sp.id = silo_id;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.record_silo_loading_start(uuid, uuid, numeric, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_silo_loading_start(uuid, uuid, numeric, uuid, text, text) TO authenticated, service_role;

-- Issues paddy into the chosen places in one step: every place and every input batch is
-- checked first, and the usage records and the "loading" marks are saved together or not at all.
-- p_shares: [{ "issue_id": uuid, "place_id": uuid, "quantity": ton }]
CREATE OR REPLACE FUNCTION public.start_issue_to_production(
  p_shares jsonb, p_run_date date, p_batti_id uuid, p_process text, p_variety text
)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_place record;
  v_share record;
  v_issue public.paddy_issued_for_production;
  v_type text;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue to production';
  END IF;
  IF jsonb_typeof(p_shares) IS DISTINCT FROM 'array' OR jsonb_array_length(p_shares) = 0 THEN
    RAISE EXCEPTION 'Choose where the paddy goes';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_shares) AS share
    WHERE COALESCE(NULLIF(share->>'quantity', '')::numeric, 0) <= 0
       OR NULLIF(share->>'place_id', '') IS NULL OR NULLIF(share->>'issue_id', '') IS NULL
  ) THEN
    RAISE EXCEPTION 'Every part of the issue needs a place, an input batch and a quantity';
  END IF;

  -- Every place first, in a fixed order, so nothing is saved when one cannot take its share.
  FOR v_place IN
    SELECT (share->>'place_id')::uuid AS place_id, SUM((share->>'quantity')::numeric) AS quantity
    FROM jsonb_array_elements(p_shares) AS share
    GROUP BY 1 ORDER BY 1
  LOOP
    PERFORM public.assert_place_can_receive_load(v_place.place_id, v_place.quantity);
  END LOOP;

  FOR v_share IN
    SELECT (share->>'issue_id')::uuid AS issue_id, (share->>'place_id')::uuid AS place_id,
           (share->>'quantity')::numeric AS quantity
    FROM jsonb_array_elements(p_shares) WITH ORDINALITY AS item(share, position)
    ORDER BY position
  LOOP
    SELECT * INTO v_issue FROM public.paddy_issued_for_production WHERE id = v_share.issue_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Input batch not found';
    END IF;
    IF v_share.quantity > COALESCE(v_issue.issued_qty, 0) - COALESCE(v_issue.used_qty, 0) + 0.0001 THEN
      RAISE EXCEPTION 'Only % ton is left in %',
        round(GREATEST(COALESCE(v_issue.issued_qty, 0) - COALESCE(v_issue.used_qty, 0), 0), 3),
        COALESCE(v_issue.issue_name, 'this input batch');
    END IF;
    SELECT sp.type INTO v_type FROM public.storage_places AS sp WHERE sp.id = v_share.place_id;
    INSERT INTO public.production_runs(
      run_date, batch_id, paddy_issued_for_production_id, paddy_silo_id, batti_id, process,
      paddy_used_qtl, rice_qtl, bran_qtl, broken_rice_qtl, husk_qtl, notes, created_by
    ) VALUES (
      COALESCE(p_run_date, CURRENT_DATE), v_issue.batch_id, v_issue.id,
      -- Only a paddy silo reads its lots from this record; other kinds get an arrival in the
      -- movement record when the load is completed.
      CASE WHEN v_type = 'paddy_silo' THEN v_share.place_id ELSE NULL END,
      p_batti_id,
      COALESCE(NULLIF(trim(COALESCE(v_issue.process, '')), ''), NULLIF(trim(COALESCE(p_process, '')), ''), 'raw rice'),
      v_share.quantity, 0, 0, 0, 0, NULL, auth.uid()
    );
  END LOOP;

  -- Each place is marked with the input batch that sends it the most.
  FOR v_place IN
    SELECT DISTINCT ON (totals.place_id) totals.place_id, totals.issue_id,
           SUM(totals.quantity) OVER (PARTITION BY totals.place_id) AS quantity
    FROM (
      SELECT (share->>'place_id')::uuid AS place_id, (share->>'issue_id')::uuid AS issue_id,
             SUM((share->>'quantity')::numeric) AS quantity
      FROM jsonb_array_elements(p_shares) AS share
      GROUP BY 1, 2
    ) AS totals
    ORDER BY totals.place_id, totals.quantity DESC, totals.issue_id
  LOOP
    UPDATE public.storage_places AS sp
    SET activity_status = 'loading',
        loading_started_at = now(),
        loading_issue_id = v_place.issue_id,
        loading_qty_qtl = v_place.quantity,
        loading_batti_id = p_batti_id,
        loading_process = NULLIF(trim(COALESCE(p_process, '')), ''),
        loading_variety = NULLIF(trim(COALESCE(p_variety, '')), ''),
        loading_started_by = auth.uid()
    WHERE sp.id = v_place.place_id;
  END LOOP;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.start_issue_to_production(jsonb, date, uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_issue_to_production(jsonb, date, uuid, text, text) TO authenticated, service_role;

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
  v_loaded numeric;
  v_name text;
  v_capacity numeric;
  v_quantity numeric;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can complete a load';
  END IF;
  SELECT sp.loading_issue_id, sp.loading_qty_qtl, sp.type, sp.loading_process, sp.loading_variety, sp.name, sp.capacity, sp.quantity
  INTO v_issue_id, v_qty_qtl, v_type, v_process, v_variety, v_name, v_capacity, v_quantity
  FROM public.storage_places sp
  WHERE sp.id = silo_id
    AND sp.activity_status = 'loading'
    AND (expected_issue_id IS NULL OR sp.loading_issue_id = expected_issue_id)
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN;
  END IF;
  v_machine := v_type IN ('dryer', 'cooker', 'boiler');
  -- What was sent, and what arrives after the deductions and additions entered on the loading card.
  v_loaded := v_qty_qtl;
  IF COALESCE(v_qty_qtl, 0) > 0 AND v_issue_id IS NOT NULL THEN
    v_qty_qtl := public.take_transfer_adjustments('issue_to_production', v_issue_id, silo_id, v_qty_qtl,
      jsonb_build_object('paddy_issued_for_production_id', v_issue_id));
  END IF;
  -- Nothing lands while the place is part of another unfinished movement.
  IF EXISTS (SELECT 1 FROM public.storage_location_locks AS held WHERE held.storage_place_id = silo_id) THEN
    RAISE EXCEPTION '% is part of another movement that is not finished yet', v_name;
  END IF;
  -- Room is checked on what arrives, so an addition cannot overfill the place.
  IF v_capacity IS NOT NULL AND COALESCE(v_quantity, 0) + COALESCE(v_qty_qtl, 0) > v_capacity + 0.0001 THEN
    RAISE EXCEPTION '% has room for only % ton, but % ton would arrive. Reduce the additions.',
      v_name, round(GREATEST(v_capacity - COALESCE(v_quantity, 0), 0), 3), round(v_qty_qtl, 3);
  END IF;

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
        ), 0) + v_qty_qtl,
        loading_qty_qtl = NULL,
        loading_issue_id = NULL,
        loading_batti_id = NULL,
        -- A machine keeps the name of what it was loaded with until it is started.
        loading_process = CASE WHEN v_machine THEN sp.loading_process ELSE NULL END,
        loading_variety = CASE WHEN v_machine THEN sp.loading_variety ELSE NULL END,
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
    -- A dryer, cooker or boiler holds the paddy like any other load into it: the machine
    -- shows it, and it waits there as a load the machine can start in Plant.
    UPDATE public.storage_places AS sp
    SET activity_status = CASE
          WHEN sp.type = 'dryer' AND sp.dryer_operating_status = 'running' THEN 'drying'
          WHEN sp.type <> 'dryer' AND EXISTS (
            SELECT 1 FROM public.cooker_operations AS op
            WHERE op.cooker_id = sp.id AND op.status = 'cooking'
          ) THEN 'cooking'
          ELSE 'holding'
        END,
        drying_status = CASE
          WHEN sp.type = 'dryer' AND sp.dryer_operating_status IS DISTINCT FROM 'running' THEN 'holding'
          ELSE sp.drying_status
        END
    WHERE sp.id = silo_id;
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
      -- The arrival in the movement record, so every screen can name what the machine holds.
      INSERT INTO public.drying_events(
        unload_silo_id, qty, status, created_at, unloaded_at, process, variety,
        paddy_issued_for_production_id, plant_batch_id
      ) VALUES (
        silo_id, v_qty_qtl, 'unloaded', now(), now(),
        NULLIF(trim(COALESCE(v_process, '')), ''), NULLIF(trim(COALESCE(v_variety, '')), ''),
        v_issue_id, v_plant_batch_id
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
    IF v_type IN ('godown', 'godown_silos') THEN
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
      EXIT WHEN v_assigned_qtl >= COALESCE(v_loaded, 0);
      UPDATE public.production_runs pr
      SET paddy_silo_id = silo_id
      WHERE pr.id = v_run.id;
      v_assigned_qtl := v_assigned_qtl + COALESCE(v_run.paddy_used_qtl, 0);
    END LOOP;
    -- A paddy silo counts the issue's production records, so the difference is its own movement.
    IF v_qty_qtl < v_loaded THEN
      INSERT INTO public.drying_events(paddy_silo_id, qty, status, created_at, unloaded_at, process, variety, paddy_issued_for_production_id)
      VALUES (silo_id, v_loaded - v_qty_qtl, 'unloaded', now(), now(),
        NULLIF(trim(COALESCE(v_process, '')), ''), NULLIF(trim(COALESCE(v_variety, '')), ''), v_issue_id);
    ELSIF v_qty_qtl > v_loaded THEN
      INSERT INTO public.drying_events(unload_silo_id, qty, status, created_at, unloaded_at, process, variety, paddy_issued_for_production_id)
      VALUES (silo_id, v_qty_qtl - v_loaded, 'unloaded', now(), now(),
        NULLIF(trim(COALESCE(v_process, '')), ''), NULLIF(trim(COALESCE(v_variety, '')), ''), v_issue_id);
    END IF;
  END IF;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.complete_silo_loading(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_silo_loading(uuid, uuid) TO authenticated, service_role;
