-- Each run is rounded to whole seconds before the runs are added up, exactly as batch_history
-- lists them, so a total and the runs it comes from can no longer differ by a second.
CREATE OR REPLACE FUNCTION public.batch_process_seconds(p_batch_id uuid, p_depth integer DEFAULT 0)
 RETURNS TABLE(dry_seconds bigint, boil_seconds bigint, steam_seconds bigint)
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
  IF p_batch_id IS NULL OR p_depth > 8 THEN
    RETURN QUERY SELECT 0::bigint, 0::bigint, 0::bigint;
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

  FOREACH v_source IN ARRAY v_sources
  LOOP
    CONTINUE WHEN v_source IS NULL OR v_source = p_batch_id;
    SELECT t.dry_seconds, t.boil_seconds, t.steam_seconds INTO v_child
    FROM public.batch_process_seconds(v_source, p_depth + 1) AS t;
    -- Sources that were merged ran side by side, so the longest one counts.
    v_child_dry := GREATEST(v_child_dry, COALESCE(v_child.dry_seconds, 0));
    v_child_boil := GREATEST(v_child_boil, COALESCE(v_child.boil_seconds, 0));
    v_child_steam := GREATEST(v_child_steam, COALESCE(v_child.steam_seconds, 0));
  END LOOP;

  RETURN QUERY SELECT v_dry + v_child_dry, v_boil + v_child_boil, v_steam + v_child_steam;
END;
$function$;
