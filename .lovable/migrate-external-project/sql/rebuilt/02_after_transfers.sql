-- Pieces the app uses that the repository's SQL files do not define, rebuilt from the
-- app's code and its type list. Applied after the transfer files they build on.

-- Every stage a batch has been through, nearest first, as one list.
CREATE OR REPLACE FUNCTION public.batch_history(p_batch_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path TO 'public'
AS $$
  SELECT COALESCE(jsonb_agg(stage ORDER BY (stage->>'depth')::int, stage->>'started_at', stage->>'stage_id'), '[]'::jsonb)
  FROM (
    SELECT DISTINCT ON (s->>'stage_id') s AS stage
    FROM public.batch_history_stages(p_batch_id, 0) AS s
    ORDER BY s->>'stage_id', (s->>'depth')::int
  ) AS stages
$$;
REVOKE ALL ON FUNCTION public.batch_history(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.batch_history(uuid) TO authenticated, service_role;

-- Drying, boiling and steaming time so far for several batches at once.
CREATE OR REPLACE FUNCTION public.batch_process_summary(p_batch_ids uuid[])
RETURNS TABLE(batch_id uuid, dry_seconds bigint, boil_seconds bigint, steam_seconds bigint)
LANGUAGE sql
STABLE
SET search_path TO 'public'
AS $$
  SELECT ids.id, t.dry_seconds, t.boil_seconds, t.steam_seconds
  FROM (SELECT DISTINCT unnest(COALESCE(p_batch_ids, '{}'::uuid[])) AS id) AS ids,
       LATERAL public.batch_process_seconds(ids.id, 0) AS t
  WHERE ids.id IS NOT NULL
$$;
REVOKE ALL ON FUNCTION public.batch_process_summary(uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.batch_process_summary(uuid[]) TO authenticated, service_role;

-- A batch and every batch it was made from. Follows the same sources as batch_history_stages.
CREATE OR REPLACE FUNCTION public.batch_lineage_ids(p_batch_id uuid, p_depth integer DEFAULT 0)
RETURNS uuid[]
LANGUAGE plpgsql
STABLE
SET search_path TO 'public'
AS $function$
DECLARE
  v_ids uuid[] := ARRAY[]::uuid[];
  v_sources uuid[] := ARRAY[]::uuid[];
  v_source uuid;
  v_operation uuid;
BEGIN
  IF p_batch_id IS NULL OR p_depth > 8 THEN
    RETURN v_ids;
  END IF;
  v_ids := ARRAY[p_batch_id];

  IF EXISTS (SELECT 1 FROM public.dried_plant_batches AS d WHERE d.id = p_batch_id) THEN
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
      -- One cooker load is known by its own id and by the ids of its cooking batches.
      v_ids := v_ids || v_operation
        || COALESCE((SELECT array_agg(c.id) FROM public.cooked_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[])
        || COALESCE((SELECT array_agg(c.id) FROM public.cooker_plant_batches AS c WHERE c.cooker_operation_id = v_operation), ARRAY[]::uuid[]);
      SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_plant_batch_id)), ARRAY[]::uuid[])
      INTO v_sources
      FROM public.cooker_operation_sources AS s
      WHERE s.cooker_operation_id = v_operation
        AND COALESCE(s.plant_batch_id, s.dried_plant_batch_id) IS NOT NULL;
    END IF;
  END IF;

  FOREACH v_source IN ARRAY v_sources
  LOOP
    CONTINUE WHEN v_source IS NULL OR v_source = ANY (v_ids);
    v_ids := v_ids || public.batch_lineage_ids(v_source, p_depth + 1);
  END LOOP;

  RETURN ARRAY(SELECT DISTINCT x FROM unnest(v_ids) AS x WHERE x IS NOT NULL);
END;
$function$;
REVOKE ALL ON FUNCTION public.batch_lineage_ids(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.batch_lineage_ids(uuid, integer) TO authenticated, service_role;

-- Which of these batches had their route warnings turned off, at this stage or an earlier one.
CREATE OR REPLACE FUNCTION public.route_muted_batches(p_batch_ids uuid[])
RETURNS uuid[]
LANGUAGE sql
STABLE
SET search_path TO 'public'
AS $$
  SELECT COALESCE(array_agg(ids.id), ARRAY[]::uuid[])
  FROM (SELECT DISTINCT unnest(COALESCE(p_batch_ids, '{}'::uuid[])) AS id) AS ids
  WHERE ids.id IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.route_departure_events AS e
      WHERE e.muted AND e.batch_ids && public.batch_lineage_ids(ids.id, 0))
$$;
REVOKE ALL ON FUNCTION public.route_muted_batches(uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.route_muted_batches(uuid[]) TO authenticated, service_role;

-- A process that records already carry keeps its key and cannot be deleted.
CREATE OR REPLACE FUNCTION public.mill_processes_guard_in_use()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_count bigint;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.process_key IS NOT DISTINCT FROM OLD.process_key THEN
    RETURN NEW;
  END IF;
  SELECT u.record_count INTO v_count FROM public.mill_process_usage() AS u WHERE u.process_key = OLD.process_key;
  IF COALESCE(v_count, 0) > 0 THEN
    RAISE EXCEPTION 'This process is used on % records and cannot be removed', v_count;
  END IF;
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.mill_processes_guard_in_use() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS mill_processes_guard_in_use ON public.mill_processes;
CREATE TRIGGER mill_processes_guard_in_use
  BEFORE UPDATE OR DELETE ON public.mill_processes
  FOR EACH ROW EXECUTE FUNCTION public.mill_processes_guard_in_use();
