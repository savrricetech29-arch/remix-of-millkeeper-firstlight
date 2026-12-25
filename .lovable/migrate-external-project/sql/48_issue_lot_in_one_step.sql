-- Paddy Batches: issue one quantity across several batches of a lot in a single
-- step. Every batch is reduced and every issue record written together; if any
-- part fails, none of it is kept and the input batch number is not used up.
CREATE OR REPLACE FUNCTION public.issue_lot_to_production_manager(
  p_batch_ids uuid[],
  p_quantity numeric,
  p_process text DEFAULT NULL
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_batch record;
  v_total numeric := 0;
  v_left numeric;
  v_take numeric;
  v_name text;
  v_email text;
  v_issue_id uuid;
  v_now timestamptz := now();
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue paddy' USING ERRCODE = '42501';
  END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'Enter a positive issue quantity';
  END IF;
  IF p_batch_ids IS NULL OR cardinality(p_batch_ids) = 0 THEN
    RAISE EXCEPTION 'Select a lot to issue';
  END IF;

  -- Hold every batch, always in the same order, so two people issuing at once
  -- wait for each other instead of both taking the same paddy.
  PERFORM 1 FROM public.paddy_batches
  WHERE id = ANY (p_batch_ids)
  ORDER BY id
  FOR UPDATE;

  SELECT COALESCE(sum(GREATEST(COALESCE(remaining_qtl, 0), 0)), 0) INTO v_total
  FROM public.paddy_batches
  WHERE id = ANY (p_batch_ids);

  IF v_total <= 0 THEN
    RAISE EXCEPTION 'No remaining quantity for the selected lot';
  END IF;
  IF p_quantity > v_total THEN
    RAISE EXCEPTION 'Cannot issue more than % ton remaining for this lot', round(v_total, 3);
  END IF;

  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();

  -- Taken only after every check has passed, so a refused issue skips no number.
  v_name := 'INPUT BATCH ' || nextval('public.paddy_issue_batch_seq');
  v_left := p_quantity;

  FOR v_batch IN
    SELECT id, batch_number, remaining_qtl
    FROM public.paddy_batches
    WHERE id = ANY (p_batch_ids) AND COALESCE(remaining_qtl, 0) > 0
    ORDER BY remaining_qtl DESC, id
  LOOP
    EXIT WHEN v_left <= 0;
    v_take := LEAST(v_batch.remaining_qtl, v_left);

    UPDATE public.paddy_batches
    SET remaining_qtl = GREATEST(0, remaining_qtl - v_take),
        status = CASE WHEN status::text = 'available' THEN 'in_production' ELSE status END
    WHERE id = v_batch.id;

    INSERT INTO public.paddy_issued_for_production
      (batch_id, issued_qty, issued_date, issue_name, issued_by, issued_by_email, issued_at, process)
    VALUES
      (v_batch.id, v_take, v_now, v_name, auth.uid(), v_email, v_now,
       NULLIF(btrim(COALESCE(p_process, '')), ''))
    RETURNING id INTO v_issue_id;

    INSERT INTO public.input_batch_timeline
      (paddy_issued_id, action, actor_id, actor_email, summary, details)
    VALUES
      (v_issue_id, 'issued_to_production', auth.uid(), v_email,
       'Issued to production: ' || v_batch.batch_number || ' — '
         || trim(to_char(v_take, 'FM999999990.000')) || ' ton',
       jsonb_build_object(
         'issue_name', v_name,
         'issued_qty', v_take,
         'batch_id', v_batch.id,
         'batch_number', v_batch.batch_number));

    v_left := v_left - v_take;
  END LOOP;

  IF v_left > 0 THEN
    RAISE EXCEPTION 'Could not issue the full quantity; nothing was issued';
  END IF;

  RETURN v_name;
END;
$function$;

REVOKE ALL ON FUNCTION public.issue_lot_to_production_manager(uuid[], numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_lot_to_production_manager(uuid[], numeric, text) TO authenticated, service_role;
