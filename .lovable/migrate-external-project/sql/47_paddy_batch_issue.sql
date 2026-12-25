-- Paddy Batches: issue from one batch in a single step, and show the next
-- input batch name without using it up.

-- The name the next issue will get. get_next_input_batch_name() takes the
-- number; this one only reads it, so opening the popup never skips a number.
CREATE OR REPLACE FUNCTION public.peek_next_input_batch_name()
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  SELECT 'INPUT BATCH ' || (CASE WHEN s.is_called THEN s.last_value + 1 ELSE s.last_value END)
  FROM public.paddy_issue_batch_seq AS s
  WHERE public.is_staff(auth.uid())
$function$;

REVOKE ALL ON FUNCTION public.peek_next_input_batch_name() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.peek_next_input_batch_name() TO authenticated, service_role;

-- Batch Detail: take the quantity off the batch and write the issue record
-- together, so a failure leaves neither behind.
CREATE OR REPLACE FUNCTION public.issue_batch_to_production_manager(
  p_batch_id uuid,
  p_quantity numeric,
  p_notes text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_batch public.paddy_batches%ROWTYPE;
  v_issue_id uuid;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue paddy' USING ERRCODE = '42501';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'Enter a positive quantity';
  END IF;

  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = p_batch_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Batch not found';
  END IF;
  IF p_quantity > COALESCE(v_batch.remaining_qtl, 0) THEN
    RAISE EXCEPTION 'Cannot issue more than % ton', COALESCE(v_batch.remaining_qtl, 0);
  END IF;

  UPDATE public.paddy_batches
  SET remaining_qtl = COALESCE(remaining_qtl, 0) - p_quantity,
      total_issued_qty = COALESCE(total_issued_qty, 0) + p_quantity,
      production_request_date = COALESCE(production_request_date, now()),
      status = CASE WHEN status::text = 'available' THEN 'in_production' ELSE status END
  WHERE id = p_batch_id;

  INSERT INTO public.paddy_production_issues (batch_id, quantity_qtl, notes, created_by)
  VALUES (p_batch_id, p_quantity, NULLIF(btrim(COALESCE(p_notes, '')), ''), auth.uid())
  RETURNING id INTO v_issue_id;

  RETURN v_issue_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.issue_batch_to_production_manager(uuid, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_batch_to_production_manager(uuid, numeric, text) TO authenticated, service_role;
