-- A Silos storage move together with the godown details it needs: all saved, or none.
CREATE OR REPLACE FUNCTION public.move_stock_with_godown_plans(
  p_source_id uuid, p_destination_id uuid, p_lots jsonb,
  p_remarks text DEFAULT NULL::text, p_adjustments jsonb DEFAULT NULL::jsonb, p_godown_plans jsonb DEFAULT NULL::jsonb)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_plan jsonb;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  -- The plan is saved first because the grain lands in this same step and reads it.
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'paddy')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, 0),
        NULLIF(v_plan->>'paddy_batch_id', '')::uuid,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Storage move')
      );
    END LOOP;
  END IF;
  RETURN public.move_stock_between_storage(p_source_id, p_destination_id, p_lots, p_remarks, p_adjustments);
END;
$function$;

REVOKE ALL ON FUNCTION public.move_stock_with_godown_plans(uuid, uuid, jsonb, text, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.move_stock_with_godown_plans(uuid, uuid, jsonb, text, jsonb, jsonb) TO authenticated, service_role;-- Storing a Mill Batch together with the godown details it needs: all saved, or none.
CREATE OR REPLACE FUNCTION public.complete_mill_batch_with_godown_plans(
  p_mill_transfer_id uuid, p_destinations jsonb, p_godown_plans jsonb DEFAULT NULL::jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_plan jsonb;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  -- The plan is saved first because the grain lands in this same step and reads it.
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'rice')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, 0),
        NULLIF(v_plan->>'paddy_batch_id', '')::uuid,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Mill')
      );
    END LOOP;
  END IF;
  RETURN public.complete_mill_batch(p_mill_transfer_id, p_destinations);
END;
$function$;

REVOKE ALL ON FUNCTION public.complete_mill_batch_with_godown_plans(uuid, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_mill_batch_with_godown_plans(uuid, jsonb, jsonb) TO authenticated, service_role;