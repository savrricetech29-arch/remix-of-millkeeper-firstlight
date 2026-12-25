-- Database functions brought over from the original project (export of 25 Dec 2026),
-- for every function that differed here. Kept as they are in this project, because they are
-- newer here: assert_transfer_allowed, cancel_mill_batch, complete_cooking,
-- guard_cooker_destination_metadata, sync_completed_dryer_unload_metadata,
-- sync_cooker_issue_destination_activity, create_clean_issue_holding. The Settings
-- allowed-destination check is kept inside start_unload_batch, start_unload_cooker and
-- start_direct_to_plant_unload.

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
  -- The unload being completed right now, when there is one.
  v_workflow uuid := NULLIF(current_setting('app.godown_arrival_workflow', true), '')::uuid;
BEGIN
  IF COALESCE(NEW.quantity_qtl, 0) <= 0.0001 THEN
    RETURN NEW;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.storage_places WHERE id = NEW.godown_id AND type IN ('godown', 'godown_silos')) THEN
    RETURN NEW;
  END IF;
  -- The details entered for this very movement come first.
  IF v_workflow IS NOT NULL THEN
    SELECT * INTO v_plan
    FROM public.godown_arrival_plans
    WHERE godown_id = NEW.godown_id AND workflow_id = v_workflow
    ORDER BY (lot_number IS NOT DISTINCT FROM NEW.lot_number) DESC,
             abs(quantity - NEW.quantity_qtl), created_at
    LIMIT 1
    FOR UPDATE;
  END IF;
  -- Details nobody has tied to a movement, unless this movement already took its own.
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
    -- The rest of a movement whose first part already took the plan in this same step.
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
$function$
;

CREATE OR REPLACE FUNCTION public.assert_storage_locations_available(p_storage_place_ids uuid[])
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_name text;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can check a movement';
  END IF;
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
$function$
;

CREATE OR REPLACE FUNCTION public.batch_history_stage_node(p_batch_id uuid, p_depth integer, OUT o_stage jsonb, OUT o_sources uuid[])
 RETURNS record
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
  v_sources uuid[] := ARRAY[]::uuid[];
  v_source uuid;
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
    -- A plant batch is a transfer, not a process: only what it was drawn from has history.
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
             -- Analysis taken before cooking is filed under the plant batch that was sent to the cooker.
             OR a.pending_load_key = ANY (
               SELECT 'plant-batch:' || s.plant_batch_id::text
               FROM public.cooker_operation_sources AS s
               WHERE s.cooker_operation_id = v_operation AND s.plant_batch_id IS NOT NULL)), '[]'::jsonb)
      );
    END IF;
  END IF;

  o_sources := COALESCE(v_sources, ARRAY[]::uuid[]);
END;
$function$
;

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
  v_source uuid;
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
      -- One cooker load is known by its own id and by the ids of its cooking batches.
      v_ids := v_ids || v_operation
        || COALESCE((SELECT array_agg(c.id) FROM public.cooked_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[])
        || COALESCE((SELECT array_agg(c.id) FROM public.cooker_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[])
        -- The input batches issued straight into this load.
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
$function$
;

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
  v_child_dry bigint := 0;
  v_child_boil bigint := 0;
  v_child_steam bigint := 0;
  v_child record;
  v_source uuid;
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
$function$
;

CREATE OR REPLACE FUNCTION public.batch_process_seconds(p_batch_id uuid, p_depth integer DEFAULT 0)
 RETURNS TABLE(dry_seconds bigint, boil_seconds bigint, steam_seconds bigint)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_nodes jsonb := '{}'::jsonb;   -- batch id -> own times and sources
  v_totals jsonb := '{}'::jsonb;  -- batch id -> [dry, boil, steam] including everything before it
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

  -- Read every batch in the lineage once.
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

  -- A batch's time is its own plus the longest of what it was drawn from:
  -- sources that were merged ran side by side, so the longest one counts.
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
    -- Settles in as many rounds as the lineage is long; the cap only guards against a loop in the records.
    EXIT WHEN NOT v_changed OR v_round > cardinality(v_seen);
  END LOOP;

  RETURN QUERY SELECT
    (v_totals -> p_batch_id::text ->> 0)::bigint,
    (v_totals -> p_batch_id::text ->> 1)::bigint,
    (v_totals -> p_batch_id::text ->> 2)::bigint;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.cancel_cooker_unload(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_unload public.cooker_unload_batches;
  v_dest record;
  v_was_cooked boolean;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can cancel a cooker unload';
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
  ORDER BY started_at DESC
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker unload batch not found';
  END IF;

  -- Every place this unload touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_operation.cooker_id
     OR id IN (SELECT target_silo_id FROM public.cooker_unload_destinations WHERE cooker_unload_batch_id = v_unload.id)
  ORDER BY id
  FOR UPDATE;

  FOR v_dest IN
    SELECT target_silo_id, quantity
    FROM public.cooker_unload_destinations
    WHERE cooker_unload_batch_id = v_unload.id
  LOOP
    UPDATE public.storage_places
    SET loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_dest.quantity),
        activity_status = CASE
          -- Another load still on its way in keeps the place "Loading".
          WHEN COALESCE(loading_qty_qtl, 0) - v_dest.quantity > 0.0001 THEN activity_status
          WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading'
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          ELSE 'holding' END,
        -- An empty place that was only waiting for this load names no grain afterwards.
        loading_process = CASE
          WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_dest.quantity <= 0.0001
            THEN NULL ELSE loading_process END,
        loading_variety = CASE
          WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_dest.quantity <= 0.0001
            THEN NULL ELSE loading_variety END
    WHERE id = v_dest.target_silo_id;

    -- The godown details saved for this unload go with it.
    DELETE FROM public.godown_arrival_plans
    WHERE id = (
      SELECT plan.id
      FROM public.godown_arrival_plans AS plan
      WHERE plan.godown_id = v_dest.target_silo_id
        AND plan.workflow_id IS NULL
        AND plan.source IN ('Cooker unload', 'Boiler unload')
        AND abs(plan.quantity - v_dest.quantity) < 0.0005
      ORDER BY plan.created_at DESC
      LIMIT 1
    );
    PERFORM public.release_storage_location_lock(v_dest.target_silo_id, 'cooker_unload', v_unload.id::text);
  END LOOP;
  PERFORM public.release_storage_location_lock(v_unload.cooker_id, 'cooker_unload', v_unload.id::text);
  DELETE FROM public.godown_arrival_plans WHERE workflow_id = v_unload.id;

  -- Deductions and additions typed for this unload were never applied.
  DELETE FROM public.transfer_adjustments
  WHERE workflow_type = 'cooker_unload' AND workflow_id = v_unload.id AND status = 'draft';

  -- The "started" entries of this unload leave the movement record with it.
  DELETE FROM public.storage_activity_events
  WHERE workflow_type = 'cooker_unload'
    AND workflow_id::text = p_cooker_operation_id::text
    AND event_type IN ('loading_started', 'unloading_started')
    AND event_at = v_unload.started_at;

  UPDATE public.storage_places
  SET unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_unload.unload_quantity),
      activity_status = CASE
        WHEN COALESCE(unloading_qty, 0) - v_unload.unload_quantity > 0.0001 THEN 'unloading'
        WHEN COALESCE(loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding' END
  WHERE id = v_operation.cooker_id;

  -- Starting the unload ended any cooking; a load that was never run goes back to "issued".
  v_was_cooked := EXISTS (
      SELECT 1 FROM public.cooker_runs WHERE cooker_operation_id = p_cooker_operation_id)
    OR v_operation.cooking_completed_at IS DISTINCT FROM v_operation.unload_started_at;
  UPDATE public.cooker_operations
  SET status = CASE WHEN v_was_cooked THEN 'completed' ELSE 'issued' END,
      cooking_completed_at = CASE WHEN v_was_cooked THEN cooking_completed_at ELSE NULL END,
      unload_started_at = NULL,
      updated_at = now()
  WHERE id = p_cooker_operation_id;

  DELETE FROM public.cooker_unload_destinations WHERE cooker_unload_batch_id = v_unload.id;
  DELETE FROM public.cooker_unload_batches WHERE id = v_unload.id;
  RETURN true;
END;
$function$
;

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

  -- Every place this issue touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_machine_id
     OR id IN (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
               WHERE allocation.plant_batch_id = v_plant_batch_id)
  ORDER BY id
  FOR UPDATE;

  -- The machine stops waiting for this load; another load still on its way keeps it "Loading".
  UPDATE public.storage_places
  SET loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_quantity),
      activity_status = CASE
        WHEN lower(trim(COALESCE(activity_status, ''))) = 'loading'
          AND COALESCE(loading_qty_qtl, 0) - v_quantity <= 0.0001
          THEN CASE WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading' ELSE 'holding' END
        ELSE activity_status
      END,
      -- An empty place that was only waiting for this load names no grain afterwards.
      loading_process = CASE
        WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_quantity <= 0.0001
          THEN NULL ELSE loading_process END,
      loading_variety = CASE
        WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) - v_quantity <= 0.0001
          THEN NULL ELSE loading_variety END
  WHERE id = v_machine_id;

  -- Each source silo stops "Unloading" unless another transfer is still leaving it.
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

  -- Deductions and additions typed for this issue were never applied.
  DELETE FROM public.transfer_adjustments
  WHERE workflow_type = v_adjustment AND workflow_id = p_holding_entry_id AND status = 'draft';

  -- The "started" entries of this issue leave the movement record with it.
  DELETE FROM public.storage_activity_events
  WHERE workflow_type = v_workflow
    AND workflow_id::text = p_holding_entry_id::text
    AND event_type IN ('loading_started', 'unloading_started');

  -- Analysis taken while the load was waiting belongs to a batch that no longer exists.
  DELETE FROM public.analysis_records WHERE plant_batch_id = v_plant_batch_id;
  DELETE FROM public.cooker_analysis_records WHERE pending_load_key = 'plant-batch:' || v_plant_batch_id::text;

  DELETE FROM public.dryer_source_allocations WHERE plant_batch_id = v_plant_batch_id;
  DELETE FROM public.plant_batch_source_allocations WHERE plant_batch_id = v_plant_batch_id;
  DELETE FROM public.cooker_holding_entries WHERE id = p_holding_entry_id;
  DELETE FROM public.dryer_holding_entries WHERE id = p_holding_entry_id;
  DELETE FROM public.plant_batches WHERE id = v_plant_batch_id;
  RETURN true;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.cancel_paddy_unload(p_intake_id uuid, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_intake public.paddy_intakes%ROWTYPE;
  v_batch public.paddy_batches%ROWTYPE;
  v_reason text := NULLIF(trim(COALESCE(p_reason, '')), '');
  v_ids uuid[] := ARRAY[]::uuid[];
  v_id uuid;
  v_res record;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can cancel an unload';
  END IF;
  SELECT * INTO v_intake FROM public.paddy_intakes WHERE id = p_intake_id FOR UPDATE;
  IF v_intake.id IS NULL THEN RAISE EXCEPTION 'Paddy intake not found'; END IF;
  IF v_intake.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'This unload is already cancelled'; END IF;
  IF v_intake.unload_completed_at IS NOT NULL THEN
    RAISE EXCEPTION 'This unload is already completed and cannot be cancelled';
  END IF;
  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = v_intake.batch_id;

  -- Unloading had started: free every place this truck was reserving.
  IF v_intake.unload_started_at IS NOT NULL THEN
    -- Each place gets back only what this truck reserved there: its share of a Direct to
    -- Plant split, or its whole weight when stored directly. Other loads keep theirs.
    FOR v_res IN
      SELECT r.place_id, SUM(r.qty) AS qty
      FROM (
        SELECT (item->>'place_id')::uuid AS place_id,
               COALESCE(NULLIF(item->>'quantity', '')::numeric, 0) AS qty
        FROM jsonb_array_elements(
          CASE WHEN jsonb_typeof(v_intake.unload_destinations) = 'array'
               THEN v_intake.unload_destinations ELSE '[]'::jsonb END
        ) AS item
        WHERE NULLIF(item->>'place_id', '') IS NOT NULL
        UNION ALL
        SELECT sp.id, COALESCE(v_intake.gross_weight_qtl, 0)
        FROM public.storage_places sp
        WHERE v_batch.storage_choice = 'stored'
          AND sp.id = COALESCE(
            v_intake.paddy_silo_id,
            (SELECT named.id FROM public.storage_places named WHERE named.name = v_batch.location ORDER BY named.id LIMIT 1)
          )
      ) AS r
      GROUP BY r.place_id
      ORDER BY r.place_id
    LOOP
      PERFORM public.release_place_loading(v_res.place_id, v_res.qty);
    END LOOP;

    DELETE FROM public.transfer_adjustments
    WHERE workflow_type = 'direct_to_plant' AND workflow_id = v_intake.id AND status = 'draft';
  END IF;

  UPDATE public.paddy_intakes
  SET cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = v_reason
  WHERE id = v_intake.id;

  PERFORM public.write_batch_audit(
    v_intake.batch_id, 'unload_cancelled', 'intake',
    'Issue to Unload ' || v_intake.issue_number || ' cancelled · truck ' || COALESCE(v_intake.truck_number, '—')
      || CASE WHEN v_reason IS NULL THEN '' ELSE ' · reason: ' || v_reason END,
    jsonb_build_object('intake_id', v_intake.id, 'issue_number', v_intake.issue_number,
      'reason', v_reason, 'unload_had_started', v_intake.unload_started_at IS NOT NULL)
  );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.complete_clean_cooker_transfer_base(p_holding_entry_id uuid)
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
  v_planned numeric;
  v_sources integer;
  v_index integer := 0;
  v_arrived numeric;
  v_logged numeric := 0;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT holding.* INTO v_holding
  FROM public.cooker_holding_entries AS holding
  WHERE holding.id = p_holding_entry_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker holding entry not found or already completed';
  END IF;

  -- Every place this transfer touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.cooker_id
     OR id IN (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
               WHERE allocation.plant_batch_id = v_holding.plant_batch_id)
  ORDER BY id
  FOR UPDATE;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.cooker_id AND type IN ('cooker', 'boiler')
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker not found'; END IF;

  SELECT pb.* INTO v_plant_batch FROM public.plant_batches AS pb WHERE pb.id = v_holding.plant_batch_id;

  SELECT COALESCE(SUM(allocation.quantity), 0), COUNT(*) INTO v_planned, v_sources
  FROM public.plant_batch_source_allocations AS allocation
  WHERE allocation.plant_batch_id = v_holding.plant_batch_id;
  IF v_planned <= 0 OR v_planned <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  -- What the machine holds after the deductions and additions entered on the active batch.
  v_net := public.take_transfer_adjustments('issue_to_cooker', v_holding.id, v_holding.cooker_id, v_planned,
    jsonb_build_object('plant_batch_id', v_holding.plant_batch_id));

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity, allocation.source_issue_id
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
    SELECT COALESCE(place.quantity, (SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot
                                     WHERE lot.godown_id = place.id)) INTO v_source_quantity
    FROM public.storage_places AS place
    WHERE place.id = v_allocation.source_silo_id
      AND place.type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, v_source_quantity, 0) - v_allocation.quantity,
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
    -- The machine's own record shows what arrived, after the deductions and additions;
    -- the last source takes the rounding so the parts add up to what the machine holds.
    v_index := v_index + 1;
    v_arrived := CASE WHEN v_index = v_sources THEN v_net - v_logged
                      ELSE round(v_allocation.quantity * v_net / v_planned, 3) END;
    v_logged := v_logged + v_arrived;

    -- Movement record the Silos and Plant screens read: paddy left this silo for the cooker.
    INSERT INTO public.drying_events(
      paddy_silo_id, qty, status, created_at, unloaded_at,
      drying_session_id, plant_batch_id, process, variety, paddy_issued_for_production_id
    ) VALUES (
      v_allocation.source_silo_id, v_allocation.quantity, 'unloaded', v_event_at, v_event_at,
      v_plant_batch.drying_session_id, v_holding.plant_batch_id, v_plant_batch.process, v_plant_batch.variety,
      (SELECT issue.id FROM public.paddy_issued_for_production AS issue WHERE issue.id = v_allocation.source_issue_id)
    );

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by, plant_batch_id
    ) VALUES
    (
      v_allocation.source_silo_id, 'unloaded', 'cooker_load', v_holding.id,
      v_allocation.quantity, 'ton', v_allocation.source_silo_id, v_holding.cooker_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    ),
    (
      v_holding.cooker_id, 'loaded', 'cooker_load', v_holding.id,
      v_arrived, 'ton', v_allocation.source_silo_id, v_holding.cooker_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1',
        'issued_quantity', v_allocation.quantity),
      auth.uid(), v_holding.plant_batch_id
    );
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  UPDATE public.cooker_holding_entries
  SET transferred_at = v_event_at, quantity = v_net
  WHERE id = v_holding.id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_net,
      loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_total_quantity),
      activity_status = CASE
        WHEN activity_status = 'cooking' THEN activity_status
        WHEN activity_status = 'loading'
          AND COALESCE(loading_qty_qtl, 0) - v_total_quantity > 0.0001 THEN 'loading'
        ELSE 'holding'
      END,
      loaded_at = v_event_at,
      loading_process = COALESCE(NULLIF(trim(v_plant_batch.process), ''), loading_process),
      loading_variety = COALESCE(NULLIF(trim(v_plant_batch.variety), ''), loading_variety)
  WHERE id = v_holding.cooker_id;

  RETURN true;
END;
$function$
;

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
  v_planned numeric;
  v_sources integer;
  v_index integer := 0;
  v_arrived numeric;
  v_logged numeric := 0;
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

  -- Every place this transfer touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.dryer_id
     OR id IN (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
               WHERE allocation.plant_batch_id = v_holding.plant_batch_id)
  ORDER BY id
  FOR UPDATE;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.dryer_id AND type = 'dryer'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Dryer not found'; END IF;

  SELECT pb.* INTO v_plant_batch FROM public.plant_batches AS pb WHERE pb.id = v_holding.plant_batch_id;

  SELECT COALESCE(SUM(allocation.quantity), 0), COUNT(*) INTO v_planned, v_sources
  FROM public.plant_batch_source_allocations AS allocation
  WHERE allocation.plant_batch_id = v_holding.plant_batch_id;
  IF v_planned <= 0 OR v_planned <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  -- What the machine holds after the deductions and additions entered on the active batch.
  v_net := public.take_transfer_adjustments('issue_to_dryer', v_holding.id, v_holding.dryer_id, v_planned,
    jsonb_build_object('plant_batch_id', v_holding.plant_batch_id));

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity, allocation.source_issue_id
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
    v_order := v_order + 1;
    SELECT COALESCE(place.quantity, (SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot
                                     WHERE lot.godown_id = place.id)) INTO v_source_quantity
    FROM public.storage_places AS place
    WHERE place.id = v_allocation.source_silo_id
      AND place.type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, v_source_quantity, 0) - v_allocation.quantity,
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
    -- The machine's own record shows what arrived, after the deductions and additions;
    -- the last source takes the rounding so the parts add up to what the machine holds.
    v_index := v_index + 1;
    v_arrived := CASE WHEN v_index = v_sources THEN v_net - v_logged
                      ELSE round(v_allocation.quantity * v_net / v_planned, 3) END;
    v_logged := v_logged + v_arrived;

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
      v_arrived, 'ton', v_allocation.source_silo_id, v_holding.dryer_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1',
        'issued_quantity', v_allocation.quantity),
      auth.uid(), v_holding.plant_batch_id
    );
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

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
$function$
;

CREATE OR REPLACE FUNCTION public.complete_cooker_issue(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_source record;
  v_source_qty numeric;
  v_cooker_qty numeric;
  v_cooker_capacity numeric;
  v_pending_source_qty numeric;
  v_pending_cooker_qty numeric;
  v_event_at timestamptz := now();
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = p_cooker_operation_id
    AND status = 'issued'
    AND transfer_completed_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker issue is not pending transfer'; END IF;

  SELECT quantity, capacity INTO v_cooker_qty, v_cooker_capacity
  FROM public.storage_places
  WHERE id = v_operation.cooker_id AND type IN ('cooker', 'boiler')
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker not found'; END IF;

  SELECT COALESCE(SUM(operation.quantity), 0)
  INTO v_pending_cooker_qty
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = v_operation.cooker_id
    AND operation.status = 'issued'
    AND operation.transfer_completed_at IS NULL
    AND operation.id <> p_cooker_operation_id;
  IF v_cooker_capacity IS NOT NULL
     AND COALESCE(v_cooker_qty, 0) + v_pending_cooker_qty + v_operation.quantity > v_cooker_capacity THEN
    RAISE EXCEPTION 'Cooker does not have enough unreserved capacity';
  END IF;

  FOR v_source IN
    SELECT source_paddy_silo_id, quantity
    FROM public.cooker_operation_sources
    WHERE cooker_operation_id = p_cooker_operation_id
    ORDER BY source_paddy_silo_id
  LOOP
    SELECT quantity INTO v_source_qty
    FROM public.storage_places
    WHERE id = v_source.source_paddy_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Source Paddy Silo not found'; END IF;

    SELECT COALESCE(SUM(source.quantity), 0)
    INTO v_pending_source_qty
    FROM public.cooker_operation_sources AS source
    JOIN public.cooker_operations AS operation ON operation.id = source.cooker_operation_id
    WHERE source.source_paddy_silo_id = v_source.source_paddy_silo_id
      AND operation.status = 'issued'
      AND operation.transfer_completed_at IS NULL
      AND operation.id <> p_cooker_operation_id;
    IF COALESCE(v_source_qty, 0) < v_source.quantity
       OR COALESCE(v_source_qty, 0) - v_source.quantity < v_pending_source_qty THEN
      RAISE EXCEPTION 'Source Paddy Silo does not have enough quantity';
    END IF;

    UPDATE public.storage_places
    SET quantity = quantity - v_source.quantity, activity_status = 'holding'
    WHERE id = v_source.source_paddy_silo_id;

    INSERT INTO public.storage_activity_events (
      physical_place_id, event_type, workflow_type, workflow_id,
      quantity, unit, source_place_id, destination_place_id, event_at, metadata, created_by
    ) VALUES (
      v_source.source_paddy_silo_id, 'unloaded', 'cooker_load', p_cooker_operation_id,
      v_source.quantity, 'ton', v_source.source_paddy_silo_id, v_operation.cooker_id,
      v_event_at, jsonb_build_object(
        'process', v_operation.process,
        'variety', v_operation.source_variety
      ), auth.uid()
    );
  END LOOP;

  UPDATE public.storage_places
  SET quantity = quantity + v_operation.quantity, activity_status = 'holding'
  WHERE id = v_operation.cooker_id;

  UPDATE public.cooker_operations
  SET transfer_completed_at = v_event_at, updated_at = v_event_at
  WHERE id = p_cooker_operation_id;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES (
    v_operation.cooker_id, 'loaded', 'cooker_load', p_cooker_operation_id,
    v_operation.quantity, 'ton', NULL, v_operation.cooker_id, v_event_at,
    jsonb_build_object(
      'process', v_operation.process,
      'variety', v_operation.source_variety
    ), auth.uid()
  );
  RETURN true;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.complete_mill_transfer(p_mill_transfer_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_transfer public.mill_transfers;
  v_event_at timestamptz := now();
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT * INTO v_transfer FROM public.mill_transfers WHERE id = p_mill_transfer_id FOR UPDATE;
  IF NOT FOUND OR v_transfer.status <> 'issued' THEN RAISE EXCEPTION 'Mill transfer is not going to the Mill'; END IF;
  UPDATE public.mill_transfers SET status = 'completed', completed_at = v_event_at WHERE id = p_mill_transfer_id;
  UPDATE public.storage_places
  SET activity_status = CASE
        WHEN COALESCE(unloading_qty, 0) - v_transfer.quantity > 0.0001 THEN 'unloading'
        WHEN COALESCE(loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding' END,
      unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_transfer.quantity)
  WHERE id = v_transfer.source_silo_id;
  INSERT INTO public.storage_activity_events(physical_place_id,event_type,workflow_type,workflow_id,quantity,unit,source_place_id,destination_place_id,event_at,metadata,created_by)
  VALUES(v_transfer.source_silo_id, 'unloaded', 'issue_to_mill', p_mill_transfer_id, v_transfer.quantity, 'ton', v_transfer.source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name','Mill','variety',v_transfer.variety,'process',v_transfer.process), auth.uid());
  RETURN true;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.complete_paddy_intake(p_intake_id uuid, p_tare numeric, p_deduction numeric, p_bag_size text DEFAULT NULL::text, p_number_of_bags integer DEFAULT NULL::integer, p_lot_number text DEFAULT NULL::text, p_remarks text DEFAULT NULL::text, p_process text DEFAULT NULL::text, p_batti_id uuid DEFAULT NULL::uuid, p_paddy_silo_id uuid DEFAULT NULL::uuid, p_start_location_id uuid DEFAULT NULL::uuid, p_storage_image_url text DEFAULT NULL::text, p_purchase_rate numeric DEFAULT NULL::numeric, p_set_purchase_rate boolean DEFAULT false, p_godown_plans jsonb DEFAULT NULL::jsonb)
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
  v_place public.storage_places%ROWTYPE;
  v_reserved_id uuid;
  v_own numeric := 0;
  v_other numeric := 0;
  v_started timestamptz := clock_timestamp();
  v_process text;
  v_place_type text;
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
  IF v_intake.cancelled_at IS NOT NULL THEN
    RAISE EXCEPTION 'This unload was cancelled and cannot be completed';
  END IF;

  SELECT * INTO v_batch
  FROM public.paddy_batches
  WHERE id = v_intake.batch_id
  FOR UPDATE;

  IF v_batch.id IS NULL THEN
    RAISE EXCEPTION 'Paddy batch not found';
  END IF;

  v_physical_qty := GREATEST(0, COALESCE(v_intake.gross_weight_qtl, 0) - COALESCE(p_tare, 0));
  -- The process given, else the batch's own, else the first process in the mill's list.
  v_process := COALESCE(
    NULLIF(trim(COALESCE(p_process, '')), ''),
    NULLIF(trim(COALESCE(v_batch.process::text, '')), ''),
    public.default_process_key()
  );
  -- Details left over from an earlier try at this same unload are not reused.
  DELETE FROM public.godown_arrival_plans WHERE workflow_id = p_intake_id;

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
    -- The details belong to this truck only: another arrival into the same godown never takes them.
    UPDATE public.godown_arrival_plans
    SET workflow_type = 'intake_unload', workflow_id = p_intake_id
    WHERE workflow_id IS NULL
      AND created_by IS NOT DISTINCT FROM auth.uid()
      AND created_at >= v_started
      AND paddy_batch_id = v_batch.id;
  END IF;
  PERFORM set_config('app.godown_arrival_workflow', p_intake_id::text, true);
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
      paddy_silo_id = CASE WHEN v_is_stored_direct THEN COALESCE(p_paddy_silo_id, p_start_location_id, paddy_silo_id) ELSE v_selected_silo_id END
  WHERE id = p_intake_id;

  IF NOT v_is_stored_direct AND NOT v_many AND v_selected_silo_id IS NOT NULL THEN
    SELECT COALESCE(sp.quantity, 0), sp.capacity, COALESCE(sp.loading_qty_qtl, 0), sp.name
    INTO v_current_qty, v_capacity, v_other, v_place_name
    FROM public.storage_places sp
    WHERE sp.id = v_selected_silo_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Selected paddy silo was not found';
    END IF;

    -- This truck reserved nothing here, so everything on its way in belongs to other loads.
    IF v_capacity IS NOT NULL AND v_current_qty + v_other + v_physical_qty > v_capacity + 0.0005 THEN
      RAISE EXCEPTION '% has room for only % ton', v_place_name,
        round(GREATEST(0, v_capacity - v_current_qty - v_other), 3);
    END IF;

    UPDATE public.storage_places sp
    SET quantity = v_current_qty + v_physical_qty,
        loaded_at = now(),
        activity_status = CASE WHEN v_other > 0.0005 THEN sp.activity_status ELSE 'holding' END
    WHERE sp.id = v_selected_silo_id;
    v_other := 0;
  END IF;

  -- A Stored Directly truck: the place it was unloaded into stops loading and now holds the
  -- weighed quantity, kept by lot. Issuing the batch from Batches takes it out again
  -- (sync_stored_stock_on_issue).
  IF v_is_stored_direct THEN
    v_store_id := COALESCE(p_paddy_silo_id, p_start_location_id, v_intake.paddy_silo_id);
    -- The place reserved at Start Unloading; older trucks only kept its name on the batch.
    v_reserved_id := CASE WHEN v_intake.unload_started_at IS NULL THEN NULL ELSE COALESCE(
      v_intake.paddy_silo_id,
      (SELECT sp.id FROM public.storage_places sp WHERE sp.name = v_batch.location ORDER BY sp.id LIMIT 1)
    ) END;
    PERFORM 1 FROM public.storage_places sp
    WHERE sp.id IN (v_store_id, v_reserved_id) ORDER BY sp.id FOR UPDATE;
    -- Unloaded somewhere else than reserved: the reserved place gets its room back.
    IF v_reserved_id IS NOT NULL AND v_reserved_id IS DISTINCT FROM v_store_id THEN
      PERFORM public.release_place_loading(v_reserved_id, v_intake.gross_weight_qtl);
    END IF;
    IF v_store_id IS NOT NULL THEN
      SELECT * INTO v_place FROM public.storage_places sp WHERE sp.id = v_store_id FOR UPDATE;
      v_store_type := v_place.type;
    END IF;
    IF v_store_type IS NOT NULL THEN
      v_own := CASE WHEN v_reserved_id = v_store_id THEN COALESCE(v_intake.gross_weight_qtl, 0) ELSE 0 END;
      -- Other loads still on their way in keep their room.
      v_other := GREATEST(0, COALESCE(v_place.loading_qty_qtl, 0) - v_own);
      v_current_qty := COALESCE(v_place.quantity, (
        SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = v_place.id
      ), 0);
      IF v_place.capacity IS NOT NULL AND v_current_qty + v_other + v_physical_qty > v_place.capacity + 0.0005 THEN
        RAISE EXCEPTION '% has room for only % ton', v_place.name,
          round(GREATEST(0, v_place.capacity - v_current_qty - v_other), 3);
      END IF;
      UPDATE public.storage_places sp
      SET quantity = v_current_qty + v_physical_qty,
          loaded_at = now(),
          loading_completed_by = auth.uid()
      WHERE sp.id = v_store_id;
      PERFORM public.release_place_loading(v_store_id, v_own);
      UPDATE public.storage_places sp SET activity_status = 'holding'
      WHERE sp.id = v_store_id AND COALESCE(sp.activity_status, '') = '' AND COALESCE(sp.quantity, 0) > 0;
      IF v_physical_qty > 0 THEN
        v_lot := COALESCE(NULLIF(trim(COALESCE(p_lot_number, '')), ''), '—');
        INSERT INTO public.godown_lots (lot_number, storage_place_id, batch_id, quantity)
        VALUES (v_lot, v_store_id, v_batch.id, v_physical_qty);
        IF v_store_type IN ('godown', 'godown_silos') THEN
          IF NOT EXISTS (
            SELECT 1 FROM public.godown_arrival_plans gp
            WHERE gp.godown_id = v_store_id AND gp.workflow_id = p_intake_id
          ) THEN
            RAISE EXCEPTION 'Enter the lot number for %', v_place.name;
          END IF;
          INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
          VALUES (v_store_id, v_lot, v_physical_qty)
          ON CONFLICT (godown_id, lot_number) DO UPDATE
          SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl, updated_at = now();
        END IF;
      END IF;
    END IF;
  END IF;

  IF v_batch.storage_choice IN ('drying', 'direct_production') THEN
    IF v_process IS NULL THEN
      RAISE EXCEPTION 'Select the actual process before completing the unload';
    END IF;
    SELECT email INTO v_current_email FROM public.profiles WHERE id = auth.uid();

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
      v_process,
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
    -- Every place of the truck is locked in one fixed order before any of them is filled.
    PERFORM 1 FROM public.storage_places sp
    WHERE sp.id IN (
      SELECT NULLIF(item.value->>'place_id', '')::uuid FROM jsonb_array_elements(v_dests) AS item(value)
    )
    ORDER BY sp.id FOR UPDATE;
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
      SELECT sp.name, sp.capacity, COALESCE(sp.quantity, 0),
             GREATEST(0, COALESCE(sp.loading_qty_qtl, 0) - v_dest.reserved), sp.type
      INTO v_place_name, v_capacity, v_current_qty, v_other, v_place_type
      FROM public.storage_places sp WHERE sp.id = v_dest.place_id FOR UPDATE;
      IF v_capacity IS NOT NULL AND v_current_qty + v_other + v_received > v_capacity + 0.0005 THEN
        RAISE EXCEPTION '% cannot take % ton: only % ton of space is left there. Reduce the addition.',
          COALESCE(v_place_name, 'The selected place'), round(v_received, 3),
          round(GREATEST(0, v_capacity - v_current_qty - v_other), 3);
      END IF;
      IF v_place_type IN ('godown', 'godown_silos') AND v_received > 0 AND NOT EXISTS (
        SELECT 1 FROM public.godown_arrival_plans gp
        WHERE gp.godown_id = v_dest.place_id AND gp.workflow_id = p_intake_id
      ) THEN
        RAISE EXCEPTION 'Enter the lot number for %', COALESCE(v_place_name, 'the godown');
      END IF;
      v_extra := v_extra + (v_received - v_take);
      PERFORM public.land_intake_in_place(
        v_dest.place_id, v_new_issue_id, v_batch.id, v_received,
        v_process, v_batch.variety, p_lot_number,
        v_dest.reserved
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

  DELETE FROM public.godown_arrival_plans WHERE workflow_id = p_intake_id;
  PERFORM set_config('app.godown_arrival_workflow', '', true);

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
$function$
;

CREATE OR REPLACE FUNCTION public.get_next_input_batch_name()
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  next_number INT;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can take the next batch name';
  END IF;
  next_number := nextval('public.paddy_issue_batch_seq');
  RETURN 'INPUT BATCH ' || next_number;
END;
$function$
;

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
  -- A truck that has not been unloaded yet is not drying or in production.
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

  -- The number shown on the box is kept; when another truck took it, the next one is given.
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
$function$
;

CREATE OR REPLACE FUNCTION public.land_intake_in_place(p_place_id uuid, p_issue_id uuid, p_batch_id uuid, p_qty numeric, p_process text, p_variety text, p_lot text, p_reserved numeric DEFAULT NULL::numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_type text;
  v_machine boolean;
  v_qty numeric := GREATEST(0, COALESCE(p_qty, 0));
  v_process text := NULLIF(trim(COALESCE(p_process, '')), '');
  v_variety text := NULLIF(trim(COALESCE(p_variety, '')), '');
  v_plant_batch_id uuid;
  -- What other loads still have on their way into this place once this truck has landed.
  v_other numeric := 0;
BEGIN
  SELECT sp.type,
         CASE WHEN p_reserved IS NULL THEN 0 ELSE GREATEST(0, COALESCE(sp.loading_qty_qtl, 0) - GREATEST(0, p_reserved)) END
  INTO v_type, v_other
  FROM public.storage_places sp WHERE sp.id = p_place_id FOR UPDATE;
  IF v_other <= 0.0005 THEN v_other := 0; END IF;
  IF v_type IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
  v_machine := v_type IN ('dryer', 'cooker', 'boiler');

  UPDATE public.storage_places sp
  SET quantity = COALESCE(sp.quantity, (
        SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = sp.id
      ), 0) + v_qty,
      activity_status = CASE WHEN v_other > 0 THEN 'loading' ELSE 'holding' END,
      loaded_at = now(),
      loading_completed_by = auth.uid(),
      loading_qty_qtl = CASE WHEN v_other > 0 THEN v_other ELSE NULL END,
      loading_issue_id = CASE WHEN v_other > 0 THEN sp.loading_issue_id ELSE NULL END,
      loading_batti_id = CASE WHEN v_other > 0 THEN sp.loading_batti_id ELSE NULL END,
      -- A machine keeps the name of what it was loaded with until it is started.
      loading_process = CASE WHEN v_other > 0 THEN sp.loading_process WHEN v_machine AND v_qty > 0 THEN v_process ELSE NULL END,
      loading_variety = CASE WHEN v_other > 0 THEN sp.loading_variety WHEN v_machine AND v_qty > 0 THEN v_variety ELSE NULL END,
      loading_started_at = CASE WHEN v_other > 0 THEN sp.loading_started_at ELSE NULL END,
      loading_started_by = CASE WHEN v_other > 0 THEN sp.loading_started_by ELSE NULL END
  WHERE sp.id = p_place_id;

  IF v_machine AND v_other = 0 THEN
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
$function$
;

CREATE OR REPLACE FUNCTION public.next_batch_number()
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_number text;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can take a batch number';
  END IF;
  LOOP
    v_number := 'PB-' || to_char(now(), 'YYYY') || '-' || lpad(nextval('public.batch_seq')::text, 4, '0');
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.paddy_batches pb WHERE pb.batch_number = v_number);
  END LOOP;
  RETURN v_number;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.peek_issue_to_unload_number()
 RETURNS bigint
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT CASE WHEN is_called THEN last_value + 1 ELSE last_value END FROM public.issue_to_unload_seq
  WHERE public.is_staff(auth.uid())
$function$
;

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
  -- Plans nobody completed, and an earlier plan for the very same arrival, are dropped.
  -- Details that belong to an unload still on its way are never touched here.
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
$function$
;

CREATE OR REPLACE FUNCTION public.record_rice_sale(_sale_date date, _dispatch_type dispatch_type, _customer_id uuid, _party_id uuid, _agency_id uuid, _quantity_qtl numeric, _rate numeric, _total_amount numeric, _truck_number text, _notes text, _source_place_id uuid, _lots jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_source public.storage_places;
  v_source_qty numeric;
  v_total numeric := 0;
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
     OR v_source.type NOT IN ('godown', 'paddy_silo', 'mill_paddy_silo', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo') THEN
    RAISE EXCEPTION 'A sale cannot be loaded from this place';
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
  IF _quantity_qtl > v_source_qty - public.storage_place_reserved(_source_place_id) + 0.0001 THEN
    RAISE EXCEPTION 'Only % ton is free in %; the rest is waiting for Transfer Complete',
      round(GREATEST(0, v_source_qty - public.storage_place_reserved(_source_place_id)), 3), v_source.name;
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
        NULLIF(trim(COALESCE(v_lot->>'rice_stage', '')), ''), v_sale_id
      );
    END IF;
  END LOOP;

  IF v_source.type IN ('godown', 'godown_silos') THEN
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
    _source_place_id, 'unloaded', 'storage_transfer', v_sale_id, _quantity_qtl, 'ton',
    _source_place_id, v_event_at, jsonb_build_object('sale_id', v_sale_id, 'sold', true), auth.uid()
  );

  RETURN v_sale_id;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.start_direct_to_plant_unload(p_intake_id uuid, p_place_ids uuid[], p_batti_id uuid DEFAULT NULL::uuid, p_process text DEFAULT NULL::text, p_lot_number text DEFAULT NULL::text)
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
  IF v_intake.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'This unload was cancelled'; END IF;
  IF v_intake.unload_completed_at IS NOT NULL THEN RAISE EXCEPTION 'This unload is already completed'; END IF;
  IF v_intake.unload_started_at IS NOT NULL THEN RAISE EXCEPTION 'Unloading has already started for this truck'; END IF;
  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = v_intake.batch_id FOR UPDATE;
  IF v_batch.id IS NULL THEN RAISE EXCEPTION 'Paddy batch not found'; END IF;
  IF v_batch.storage_choice = 'stored' THEN RAISE EXCEPTION 'This truck is stored directly, not sent to the plant'; END IF;
  IF v_process IS NULL THEN RAISE EXCEPTION 'Select the actual process before starting unload'; END IF;
  IF COALESCE(array_length(p_place_ids, 1), 0) = 0 THEN RAISE EXCEPTION 'Select where to unload'; END IF;

  -- Every picked place is locked in one fixed order before any of them is read.
  PERFORM 1 FROM public.storage_places WHERE id = ANY(p_place_ids) ORDER BY id FOR UPDATE;

  v_left := COALESCE(v_intake.gross_weight_qtl, 0);
  FOREACH v_id IN ARRAY p_place_ids LOOP
    EXIT WHEN v_left <= 0.0001;
    CONTINUE WHEN v_dests @> jsonb_build_array(jsonb_build_object('place_id', v_id));
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_id FOR UPDATE;
    IF v_place.id IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
    IF v_place.type NOT IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo') THEN
      RAISE EXCEPTION '% cannot hold grain', v_place.name;
    END IF;
    -- A Direct to Plant truck unloads into the places Issue to Production may load into.
IF NOT public.transfer_destination_allowed('issue_to_production', v_id) THEN
  RAISE EXCEPTION 'Settings does not allow a Direct to Plant truck into %', v_place.name;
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
  SET unload_started_at = now(), batti_id = p_batti_id, paddy_silo_id = v_first, unload_destinations = v_dests,
      lot_number = CASE WHEN p_lot_number IS NULL THEN lot_number ELSE NULLIF(trim(p_lot_number), '') END
  WHERE id = p_intake_id;
  UPDATE public.paddy_batches
  SET process = v_process, location = array_to_string(v_names, ', ')
  WHERE id = v_batch.id;
  RETURN v_dests;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.start_dryer_load(p_dryer_id uuid, p_target_duration_seconds integer DEFAULT NULL::integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_run_id uuid;
  v_event_at timestamptz := now();
  v_holding_ids uuid[];
  v_holding_quantity numeric := 0;
  v_batch public.dried_plant_batches;
  v_batch_id uuid;
  v_batch_number integer;
  v_run_number integer;
  v_plant_batch_id uuid;
  v_process text;
  v_variety text;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT run.id INTO v_run_id
  FROM public.dryer_runs AS run
  WHERE run.dryer_id = p_dryer_id AND run.ended_at IS NULL
  ORDER BY run.started_at DESC
  LIMIT 1
  FOR UPDATE;
  IF v_run_id IS NOT NULL THEN
    RETURN v_run_id;
  END IF;

  PERFORM 1 FROM public.storage_places WHERE id = p_dryer_id AND type = 'dryer' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dryer not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.active_unload_batches AS unload
    WHERE unload.dryer_id = p_dryer_id AND unload.status = 'transfer_pending'
  ) THEN
    RAISE EXCEPTION 'Complete the pending unload from this Dryer before starting it';
  END IF;

  PERFORM 1
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT array_agg(holding.id ORDER BY holding.transferred_at, holding.entered_at, holding.id),
         COALESCE(SUM(holding.quantity), 0)
  INTO v_holding_ids, v_holding_quantity
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NOT NULL;

  -- What is already in the dryer from an earlier run and not yet unloaded.
  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch
  WHERE batch.dryer_id = p_dryer_id
    AND COALESCE(batch.remaining_quantity, batch.total_quantity - COALESCE(batch.unloaded_quantity, 0)) > 0
  ORDER BY batch.started_at DESC, batch.created_at DESC
  LIMIT 1
  FOR UPDATE;
  v_batch_id := v_batch.id;

  IF v_batch_id IS NULL AND COALESCE(v_holding_quantity, 0) <= 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.dryer_holding_entries AS holding
      WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
    ) THEN
      RAISE EXCEPTION 'Complete the transfer to this Dryer before starting it';
    END IF;
    RAISE EXCEPTION 'This Dryer is empty. Issue paddy to it and complete the transfer first';
  END IF;

  -- Close the holdings first so the dryer quantity is not counted twice.
  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    UPDATE public.dryer_holding_entries
    SET status = 'closed', closed_at = v_event_at
    WHERE id = ANY(v_holding_ids);
  END IF;

  IF v_batch_id IS NULL THEN
    v_batch_number := nextval('public.dried_plant_batch_seq');
    INSERT INTO public.dried_plant_batches(
      dryer_id, batch_number, total_quantity, unloaded_quantity, status,
      started_at, lifecycle_version
    ) VALUES (
      p_dryer_id, v_batch_number, v_holding_quantity, 0, 'active', v_event_at, 'clean_v1'
    )
    RETURNING id INTO v_batch_id;
  ELSE
    v_batch_number := v_batch.batch_number;
    IF COALESCE(v_holding_quantity, 0) > 0 THEN
      UPDATE public.dried_plant_batches
      SET total_quantity = total_quantity + v_holding_quantity,
          status = 'active', completed_at = NULL, updated_at = v_event_at
      WHERE id = v_batch_id;
    END IF;
  END IF;

  v_run_id := gen_random_uuid();

  -- The run is filed under the first plant batch that went into this dried batch.
  SELECT source.plant_batch_id INTO v_plant_batch_id
  FROM public.dried_plant_batch_sources AS source
  WHERE source.dried_plant_batch_id = v_batch_id AND source.plant_batch_id IS NOT NULL
  ORDER BY source.created_at, source.id
  LIMIT 1;
  IF v_plant_batch_id IS NULL THEN
    SELECT holding.plant_batch_id INTO v_plant_batch_id
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    ORDER BY holding.transferred_at, holding.entered_at, holding.id
    LIMIT 1;
  END IF;

  SELECT COALESCE(MAX(run.run_number), 0) + 1 INTO v_run_number
  FROM public.dryer_runs AS run
  WHERE run.dried_plant_batch_id = v_batch_id;

  INSERT INTO public.dryer_runs(
    id, dryer_id, plant_batch_id, dried_plant_batch_id, started_at, run_number, batch_number,
    target_duration_seconds, lifecycle_version
  ) VALUES (
    v_run_id, p_dryer_id, v_plant_batch_id, v_batch_id, v_event_at, v_run_number, v_batch_number,
    NULLIF(p_target_duration_seconds, 0), 'clean_v1'
  );

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    INSERT INTO public.dried_plant_batch_sources(
      dried_plant_batch_id, dryer_run_id, plant_batch_id, source_quantity
    )
    SELECT v_batch_id, v_run_id, holding.plant_batch_id, holding.quantity
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids);
  END IF;

  SELECT public.join_distinct_labels(array_agg(pb.process)),
         public.join_distinct_labels(array_agg(pb.variety))
  INTO v_process, v_variety
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batches AS pb ON pb.id = source.plant_batch_id
  WHERE source.dried_plant_batch_id = v_batch_id;

  UPDATE public.dried_plant_batches
  SET dryer_run_id = COALESCE(dryer_run_id, v_run_id),
      source_load_id = COALESCE(source_load_id, v_run_id),
      process = COALESCE(v_process, process),
      variety = COALESCE(v_variety, variety),
      updated_at = v_event_at
  WHERE id = v_batch_id;

  UPDATE public.analysis_records AS analysis
  SET processing_load_id = v_run_id
  WHERE analysis.plant_batch_id IN (
      SELECT holding.plant_batch_id FROM public.dryer_holding_entries AS holding
      WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    )
    AND analysis.processing_load_id IS NULL
    AND analysis.analysis_scope <> 'combined';

  PERFORM public.reconcile_dryer_storage_quantity(p_dryer_id);

  UPDATE public.storage_places
  SET activity_status = 'drying',
      dryer_operating_status = 'running',
      drying_status = 'holding',
      drying_started_at = v_event_at,
      drying_completed_at = NULL,
      loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id = p_dryer_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, plant_batch_id, processing_load_id, output_batch_id
  )
  SELECT p_dryer_id, 'drying_started', 'drying', v_run_id, place.quantity, 'ton',
    p_dryer_id, v_event_at,
    jsonb_build_object('process', v_process, 'variety', v_variety,
      'dried_plant_batch_id', v_batch_id, 'batch_number', v_batch_number, 'run_number', v_run_number),
    auth.uid(), v_plant_batch_id, v_run_id, v_batch_id
  FROM public.storage_places AS place WHERE place.id = p_dryer_id;

  RETURN v_run_id;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.start_dryer_run(p_dryer_id uuid)
 RETURNS TABLE(dried_plant_batch_id uuid, plant_batch_id uuid, dryer_id uuid, started_at timestamp with time zone, ended_at timestamp with time zone, run_number integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_active_run record;
  v_plant_batch_id uuid;
  v_run_number integer;
  v_dried_batch_id uuid;
  v_current_plant_batches uuid[];
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT dr.* INTO v_active_run
  FROM public.dryer_runs dr
  WHERE dr.dryer_id = p_dryer_id
    AND dr.ended_at IS NULL
  ORDER BY dr.started_at DESC
  LIMIT 1;

  IF v_active_run.id IS NOT NULL THEN
    RETURN QUERY
    SELECT
      v_active_run.dried_plant_batch_id,
      v_active_run.plant_batch_id,
      v_active_run.dryer_id,
      v_active_run.started_at,
      v_active_run.ended_at,
      v_active_run.run_number;
    RETURN;
  END IF;

  v_plant_batch_id := public.resolve_dryer_plant_batch(p_dryer_id);
  IF v_plant_batch_id IS NULL THEN
    RAISE EXCEPTION 'No Plant Batch assigned to this dryer';
  END IF;

  SELECT dpb.id INTO v_dried_batch_id
  FROM public.dried_plant_batches dpb
  JOIN public.dryer_runs dr ON dr.dried_plant_batch_id = dpb.id
  WHERE dr.dryer_id = p_dryer_id
    AND COALESCE(dpb.remaining_quantity, dpb.total_quantity - COALESCE(dpb.unloaded_quantity, 0)) > 0
    AND COALESCE(dpb.status, 'active') <> 'completed'
    AND EXISTS (
      SELECT 1
      FROM public.dried_plant_batch_sources source
      WHERE source.dried_plant_batch_id = dpb.id
        AND source.plant_batch_id = v_plant_batch_id
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.dried_plant_batch_sources source
      WHERE source.dried_plant_batch_id = dpb.id
        AND source.plant_batch_id IS DISTINCT FROM v_plant_batch_id
    )
  ORDER BY dr.started_at DESC, dpb.started_at DESC
  LIMIT 1;

  IF v_dried_batch_id IS NULL THEN
    -- A new START belongs only to the Plant Batch resolved for this assignment.
    v_current_plant_batches := ARRAY[v_plant_batch_id];
    v_dried_batch_id := public.create_dried_plant_batch(
      p_dryer_id,
      NULL,
      v_current_plant_batches
    );
  END IF;

  UPDATE public.storage_places
  SET dryer_operating_status = 'running'
  WHERE id = p_dryer_id;

  v_run_number := public.next_dryer_run_number(p_dryer_id, v_plant_batch_id);

  RETURN QUERY
  INSERT INTO public.dryer_runs (
    dryer_id,
    plant_batch_id,
    started_at,
    ended_at,
    run_number,
    dried_plant_batch_id
  )
  VALUES (
    p_dryer_id,
    v_plant_batch_id,
    now(),
    NULL,
    v_run_number,
    v_dried_batch_id
  )
  RETURNING
    public.dryer_runs.dried_plant_batch_id,
    public.dryer_runs.plant_batch_id,
    public.dryer_runs.dryer_id,
    public.dryer_runs.started_at,
    public.dryer_runs.ended_at,
    public.dryer_runs.run_number;
END;
$function$
;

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

  -- Every place this unload touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_batch.dryer_id
     OR id IN (SELECT NULLIF(alloc->>'target_silo_id', '')::uuid
               FROM jsonb_array_elements(COALESCE(p_allocations, '[]'::jsonb)) AS alloc)
  ORDER BY id
  FOR UPDATE;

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

    PERFORM public.assert_transfer_allowed(v_batch.dryer_id, v_allocation.target_silo_id);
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
    SET activity_status = CASE
          -- A machine that is running keeps showing that; the load on its way is counted below.
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          WHEN lower(trim(COALESCE(activity_status, ''))) = 'cooking' THEN activity_status
          ELSE 'loading' END,
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_allocation.quantity,
        loading_process = CASE WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) <= 0.0001
          THEN COALESCE(v_batch_process, loading_process) ELSE loading_process END,
        loading_variety = CASE WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) <= 0.0001
          THEN COALESCE(v_batch_variety, loading_variety) ELSE loading_variety END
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
$function$
;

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
  v_place public.storage_places;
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

  IF v_total <= 0 OR v_total > v_batch.remaining_quantity + 0.0001 THEN
    RAISE EXCEPTION 'Cooker unload quantity is invalid';
  END IF;

  -- Every place this unload touches is locked in one fixed order.
  PERFORM 1 FROM public.storage_places
  WHERE id = v_operation.cooker_id
     OR id IN (SELECT NULLIF(item->>'destination_silo_id', '')::uuid FROM jsonb_array_elements(p_allocations) AS item)
  ORDER BY id
  FOR UPDATE;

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
    IF v_item.destination_silo_id IS NULL OR COALESCE(v_item.quantity, 0) <= 0 THEN
      RAISE EXCEPTION 'Every unload destination needs a place and a quantity';
    END IF;
    SELECT * INTO v_place
    FROM public.storage_places
    WHERE id = v_item.destination_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo')
      AND id <> v_operation.cooker_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Invalid Cooker unload destination';
    END IF;

    PERFORM public.assert_transfer_allowed(v_operation.cooker_id, v_item.destination_silo_id);
    -- Room is checked before anything starts, counting loads already on their way in,
    -- so an unload can never start into a place that cannot take it.
    IF v_place.capacity IS NOT NULL
       AND COALESCE(v_place.quantity, 0) + COALESCE(v_place.loading_qty_qtl, 0) + v_item.quantity > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% has room for only % ton', v_place.name,
        round(GREATEST(v_place.capacity - COALESCE(v_place.quantity, 0) - COALESCE(v_place.loading_qty_qtl, 0), 0), 3);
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
    SET activity_status = CASE
          -- A machine that is running keeps showing that; the load on its way is counted below.
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          WHEN lower(trim(COALESCE(activity_status, ''))) = 'cooking' THEN activity_status
          ELSE 'loading' END,
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_item.quantity,
        -- Only an empty place with nothing else on its way takes the name of this grain now;
        -- a place that already holds grain is renamed when the unload is completed.
        loading_process = CASE WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) <= 0.0001
          THEN COALESCE(v_operation.process, loading_process) ELSE loading_process END,
        loading_variety = CASE WHEN COALESCE(quantity, 0) <= 0.0001 AND COALESCE(loading_qty_qtl, 0) <= 0.0001
          THEN COALESCE(v_operation.source_variety, loading_variety) ELSE loading_variety END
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
$function$
;

CREATE OR REPLACE FUNCTION public.stop_dryer_run(p_dryer_id uuid)
 RETURNS TABLE(dried_plant_batch_id uuid, plant_batch_id uuid, dryer_id uuid, started_at timestamp with time zone, ended_at timestamp with time zone, run_number integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_run record;
  v_ended_at timestamptz := now();
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT dr.* INTO v_run
  FROM public.dryer_runs AS dr
  WHERE dr.dryer_id = p_dryer_id AND dr.ended_at IS NULL
  ORDER BY dr.started_at DESC
  LIMIT 1
  FOR UPDATE;

  IF v_run.id IS NULL THEN
    UPDATE public.storage_places AS sp
    SET dryer_operating_status = 'off',
        activity_status = CASE WHEN sp.activity_status = 'drying' THEN 'holding' ELSE sp.activity_status END
    WHERE sp.id = p_dryer_id;
    RETURN QUERY SELECT NULL::uuid, NULL::uuid, p_dryer_id, NULL::timestamptz, NULL::timestamptz, NULL::integer;
    RETURN;
  END IF;

  UPDATE public.dryer_runs AS dr
  SET ended_at = v_ended_at,
      actual_duration_seconds = GREATEST(0, EXTRACT(EPOCH FROM (v_ended_at - dr.started_at))::integer)
  WHERE dr.id = v_run.id;

  -- The dried batch stays in the dryer, ready to be dried again or unloaded.
  UPDATE public.dried_plant_batches AS dpb
  SET updated_at = v_ended_at
  WHERE dpb.id = v_run.dried_plant_batch_id;

  UPDATE public.storage_places AS sp
  SET dryer_operating_status = 'off',
      activity_status = 'holding',
      drying_status = 'holding',
      drying_completed_at = v_ended_at
  WHERE sp.id = p_dryer_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, plant_batch_id, processing_load_id, output_batch_id
  )
  SELECT p_dryer_id, 'drying_completed', 'drying', v_run.id, place.quantity, 'ton',
    p_dryer_id, v_ended_at,
    jsonb_build_object(
      'dried_plant_batch_id', v_run.dried_plant_batch_id,
      'run_number', v_run.run_number,
      'duration_seconds', GREATEST(0, EXTRACT(EPOCH FROM (v_ended_at - v_run.started_at))::integer),
      'process_done', public.format_process_done(v_run.dried_plant_batch_id)
    ),
    auth.uid(), v_run.plant_batch_id, v_run.id, v_run.dried_plant_batch_id
  FROM public.storage_places AS place WHERE place.id = p_dryer_id;

  RETURN QUERY SELECT v_run.dried_plant_batch_id, v_run.plant_batch_id, v_run.dryer_id,
                      v_run.started_at, v_ended_at, v_run.run_number;
END;
$function$
;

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
    -- A kind of container Settings has no list for is never narrowed.
    IF v_types IS NULL THEN
      RETURN true;
    END IF;
  END IF;
  RETURN v_type = ANY (v_types) AND NOT (p_destination_id = ANY (COALESCE(v_excluded, '{}'::uuid[])));
END;
$function$
;

-- Old versions the screens no longer call.
DROP FUNCTION IF EXISTS public.land_intake_in_place(uuid, uuid, uuid, numeric, text, text, text);
DROP FUNCTION IF EXISTS public.start_direct_to_plant_unload(uuid, uuid[], uuid, text);
DROP FUNCTION IF EXISTS public.start_cooking(uuid);
DROP FUNCTION IF EXISTS public.cancel_pending_issue_to_dryer(text);

-- The new signatures keep the access the old ones had.
REVOKE ALL ON FUNCTION public.land_intake_in_place(uuid, uuid, uuid, numeric, text, text, text, numeric) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.land_intake_in_place(uuid, uuid, uuid, numeric, text, text, text, numeric) TO service_role;
REVOKE ALL ON FUNCTION public.start_direct_to_plant_unload(uuid, uuid[], uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_direct_to_plant_unload(uuid, uuid[], uuid, text, text) TO authenticated, service_role;

-- The government obligation is recalculated only when one of its inputs really changed.
DROP TRIGGER IF EXISTS trg_batch_oblig_sync ON public.paddy_batches;
CREATE TRIGGER trg_batch_oblig_sync AFTER UPDATE OF net_quantity_qtl, owner_type, govt_agency_id ON public.paddy_batches FOR EACH ROW WHEN (((old.net_quantity_qtl IS DISTINCT FROM new.net_quantity_qtl) OR (old.owner_type IS DISTINCT FROM new.owner_type) OR (old.govt_agency_id IS DISTINCT FROM new.govt_agency_id))) EXECUTE FUNCTION public.sync_govt_obligation_for_batch();
