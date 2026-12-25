-- One issue from a single source split over several dryers, cookers or boilers, saved
-- together: either every machine gets its load or none does. Several sources into
-- several machines is refused, because nobody could tell which grain went where.
CREATE OR REPLACE FUNCTION public.issue_to_machines(
  p_equipment_type text,
  p_issues jsonb,
  p_process_done text DEFAULT NULL
)
RETURNS uuid[]
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
DECLARE
  v_type text := lower(trim(COALESCE(p_equipment_type, '')));
  v_issue jsonb;
  v_ids uuid[] := ARRAY[]::uuid[];
  v_machines integer;
  v_sources integer;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only staff can issue grain';
  END IF;
  IF v_type = 'boiler' THEN
    v_type := 'cooker';
  END IF;
  IF v_type NOT IN ('dryer', 'cooker') THEN
    RAISE EXCEPTION 'Unsupported holding equipment type';
  END IF;
  IF p_issues IS NULL OR jsonb_typeof(p_issues) <> 'array' OR jsonb_array_length(p_issues) = 0 THEN
    RAISE EXCEPTION 'At least one destination is required';
  END IF;

  SELECT count(DISTINCT issue.value->>'equipment_id')
  INTO v_machines
  FROM jsonb_array_elements(p_issues) AS issue;
  IF v_machines <> jsonb_array_length(p_issues) THEN
    RAISE EXCEPTION 'Each destination can be picked only once';
  END IF;

  SELECT count(DISTINCT COALESCE(
    NULLIF(allocation.value->>'source_paddy_silo_id', ''),
    NULLIF(allocation.value->>'source_silo_id', '')))
  INTO v_sources
  FROM jsonb_array_elements(p_issues) AS issue,
       jsonb_array_elements(COALESCE(issue.value->'allocations', '[]'::jsonb)) AS allocation;
  IF v_machines > 1 AND v_sources > 1 THEN
    RAISE EXCEPTION 'Move several sources into one destination, or one source into several destinations, not both at once';
  END IF;

  FOR v_issue IN SELECT value FROM jsonb_array_elements(p_issues)
  LOOP
    v_ids := v_ids || public.create_clean_issue_holding(
      v_type,
      NULLIF(v_issue->>'equipment_id', '')::uuid,
      v_issue->'allocations',
      CASE WHEN v_type = 'dryer' THEN NULL ELSE p_process_done END,
      CASE WHEN v_type = 'dryer' THEN v_issue->'allocations' ELSE NULL END
    );
  END LOOP;
  RETURN v_ids;
END;
$function$;

REVOKE ALL ON FUNCTION public.issue_to_machines(text, jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_to_machines(text, jsonb, text) TO authenticated, service_role;
