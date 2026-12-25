
-- ===== 40_cancel_paddy_unload.sql =====
ALTER TABLE public.paddy_intakes
  ADD COLUMN IF NOT EXISTS cancelled_at timestamptz,
  ADD COLUMN IF NOT EXISTS cancelled_by uuid,
  ADD COLUMN IF NOT EXISTS cancel_reason text;

CREATE OR REPLACE FUNCTION public.cancel_paddy_unload(p_intake_id uuid, p_reason text DEFAULT NULL)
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
    IF v_intake.unload_destinations IS NOT NULL AND jsonb_typeof(v_intake.unload_destinations) = 'array' THEN
      v_ids := ARRAY(
        SELECT (item->>'place_id')::uuid
        FROM jsonb_array_elements(v_intake.unload_destinations) AS item
        WHERE NULLIF(item->>'place_id', '') IS NOT NULL
      );
    END IF;
    IF v_intake.paddy_silo_id IS NOT NULL THEN v_ids := v_ids || v_intake.paddy_silo_id; END IF;
    IF v_batch.storage_choice = 'stored' AND NULLIF(trim(COALESCE(v_batch.location, '')), '') IS NOT NULL THEN
      v_ids := v_ids || ARRAY(SELECT id FROM public.storage_places WHERE name = v_batch.location);
    END IF;

    FOR v_id IN SELECT DISTINCT unnest(v_ids) LOOP
      -- Another truck still unloading into the same place keeps it marked as loading.
      CONTINUE WHEN EXISTS (
        SELECT 1
        FROM public.paddy_intakes o
        JOIN public.paddy_batches ob ON ob.id = o.batch_id
        WHERE o.id <> v_intake.id
          AND o.unload_started_at IS NOT NULL
          AND o.unload_completed_at IS NULL
          AND o.cancelled_at IS NULL
          AND (
            o.paddy_silo_id = v_id
            OR COALESCE(o.unload_destinations, '[]'::jsonb) @> jsonb_build_array(jsonb_build_object('place_id', v_id))
            OR (ob.storage_choice = 'stored' AND ob.location = (SELECT name FROM public.storage_places WHERE id = v_id))
          )
      );
      UPDATE public.storage_places
      SET activity_status = CASE WHEN COALESCE(quantity, 0) > 0 THEN 'holding' ELSE NULL END,
          loading_started_at = NULL,
          loading_started_by = NULL,
          loading_qty_qtl = NULL,
          loading_batti_id = NULL,
          loading_process = CASE WHEN COALESCE(quantity, 0) > 0 THEN loading_process ELSE NULL END,
          loading_variety = CASE WHEN COALESCE(quantity, 0) > 0 THEN loading_variety ELSE NULL END
      WHERE id = v_id
        AND lower(COALESCE(activity_status, '')) = 'loading'
        AND loading_issue_id IS NULL;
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
$function$;

REVOKE ALL ON FUNCTION public.cancel_paddy_unload(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_paddy_unload(uuid, text) TO authenticated, service_role;

-- A cancelled truck can no longer be started or completed, whichever screen or function tries.
CREATE OR REPLACE FUNCTION public.guard_cancelled_intake()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF OLD.cancelled_at IS NOT NULL AND (
    NEW.unload_started_at IS DISTINCT FROM OLD.unload_started_at
    OR NEW.unload_completed_at IS DISTINCT FROM OLD.unload_completed_at
    OR NEW.cancelled_at IS DISTINCT FROM OLD.cancelled_at
  ) THEN
    RAISE EXCEPTION 'This unload was cancelled and cannot be started or completed';
  END IF;
  IF NEW.cancelled_at IS NOT NULL AND OLD.cancelled_at IS NULL AND NEW.unload_completed_at IS NOT NULL THEN
    RAISE EXCEPTION 'This unload is already completed and cannot be cancelled';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_cancelled_intake ON public.paddy_intakes;
CREATE TRIGGER trg_guard_cancelled_intake
BEFORE UPDATE ON public.paddy_intakes
FOR EACH ROW EXECUTE FUNCTION public.guard_cancelled_intake();

-- ===== 41_godown_batches.sql =====
-- Godowns: every arrival names its product, lot and variety, and gets a numbered batch.
-- The screen declares the arrival first (plan_godown_arrival); when the grain lands, the
-- lot record takes the planned lot, product and variety and a godown batch is written.

ALTER TABLE public.godown_lot_inventory
  ADD COLUMN IF NOT EXISTS product public.product_type,
  ADD COLUMN IF NOT EXISTS variety text;

CREATE TABLE public.godown_arrival_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  godown_id uuid NOT NULL REFERENCES public.storage_places(id) ON DELETE CASCADE,
  lot_number text NOT NULL,
  product public.product_type NOT NULL,
  variety text,
  quantity numeric NOT NULL DEFAULT 0,
  paddy_batch_id uuid REFERENCES public.paddy_batches(id) ON DELETE CASCADE,
  source text NOT NULL DEFAULT '',
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX godown_arrival_plans_godown_idx ON public.godown_arrival_plans (godown_id, created_at);
CREATE INDEX godown_arrival_plans_paddy_batch_idx ON public.godown_arrival_plans (paddy_batch_id);
GRANT SELECT ON public.godown_arrival_plans TO authenticated;
GRANT ALL ON public.godown_arrival_plans TO service_role;
ALTER TABLE public.godown_arrival_plans ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Staff can view godown arrival plans" ON public.godown_arrival_plans
  FOR SELECT TO authenticated USING ((SELECT public.is_staff((SELECT auth.uid()))));

CREATE TABLE public.godown_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_number text NOT NULL,
  product public.product_type NOT NULL,
  godown_id uuid NOT NULL REFERENCES public.storage_places(id) ON DELETE CASCADE,
  lot_number text NOT NULL,
  variety text,
  quantity numeric NOT NULL DEFAULT 0,
  source text NOT NULL DEFAULT '',
  paddy_batch_id uuid REFERENCES public.paddy_batches(id) ON DELETE CASCADE,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);
-- A number made here is never given twice; a truck's own paddy batch number may repeat per godown.
CREATE UNIQUE INDEX godown_batches_number_key ON public.godown_batches (batch_number) WHERE paddy_batch_id IS NULL;
CREATE INDEX godown_batches_product_idx ON public.godown_batches (product, created_at DESC);
CREATE INDEX godown_batches_godown_idx ON public.godown_batches (godown_id, lot_number);
CREATE INDEX godown_batches_paddy_batch_idx ON public.godown_batches (paddy_batch_id);
GRANT SELECT ON public.godown_batches TO authenticated;
GRANT ALL ON public.godown_batches TO service_role;
ALTER TABLE public.godown_batches ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Staff can view godown batches" ON public.godown_batches
  FOR SELECT TO authenticated USING ((SELECT public.is_staff((SELECT auth.uid()))));

CREATE TABLE public.godown_batch_counters (
  product public.product_type PRIMARY KEY,
  last_number bigint NOT NULL DEFAULT 0
);
GRANT ALL ON public.godown_batch_counters TO service_role;
ALTER TABLE public.godown_batch_counters ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Staff can view godown batch counters" ON public.godown_batch_counters
  FOR SELECT TO authenticated USING ((SELECT public.is_staff((SELECT auth.uid()))));

-- Paddy takes the next paddy batch number (PB-); every other product has its own series.
CREATE OR REPLACE FUNCTION public.next_godown_batch_number(p_product public.product_type)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_number bigint;
  v_prefix text;
BEGIN
  IF p_product = 'paddy' THEN
    RETURN public.next_batch_number();
  END IF;
  v_prefix := CASE p_product
    WHEN 'rice' THEN 'RB' WHEN 'broken_rice' THEN 'BRB' WHEN 'husk' THEN 'HB' WHEN 'bran' THEN 'BB' END;
  INSERT INTO public.godown_batch_counters AS counter (product, last_number) VALUES (p_product, 1)
  ON CONFLICT (product) DO UPDATE SET last_number = counter.last_number + 1
  RETURNING counter.last_number INTO v_number;
  RETURN v_prefix || '-' || to_char(now(), 'YYYY') || '-' || lpad(v_number::text, 4, '0');
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.next_godown_batch_number(public.product_type) FROM PUBLIC, anon, authenticated;

-- Said before the grain moves: what is about to arrive in a godown, and into which lot.
CREATE OR REPLACE FUNCTION public.plan_godown_arrival(
  p_godown_id uuid, p_lot_number text, p_product public.product_type, p_variety text,
  p_quantity numeric DEFAULT 0, p_paddy_batch_id uuid DEFAULT NULL, p_source text DEFAULT ''
)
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
  IF NOT EXISTS (SELECT 1 FROM public.storage_places WHERE id = p_godown_id AND type = 'godown') THEN
    RAISE EXCEPTION 'This place is not a godown';
  END IF;
  IF v_lot IS NULL THEN
    RAISE EXCEPTION 'Enter the lot number for the godown';
  END IF;
  IF p_product IS NULL THEN
    RAISE EXCEPTION 'Choose the product going into the godown';
  END IF;
  -- Plans nobody completed, and an earlier plan for the very same arrival, are dropped.
  DELETE FROM public.godown_arrival_plans
  WHERE created_at < clock_timestamp() - interval '2 days'
     OR (godown_id = p_godown_id AND lot_number = v_lot AND product = p_product
         AND created_by IS NOT DISTINCT FROM auth.uid()
         AND paddy_batch_id IS NOT DISTINCT FROM p_paddy_batch_id
         AND abs(quantity - COALESCE(p_quantity, 0)) < 0.0005);
  INSERT INTO public.godown_arrival_plans (godown_id, lot_number, product, variety, quantity, paddy_batch_id, source, created_by)
  VALUES (p_godown_id, v_lot, p_product, NULLIF(trim(COALESCE(p_variety, '')), ''), COALESCE(p_quantity, 0),
    p_paddy_batch_id, left(COALESCE(p_source, ''), 80), auth.uid());
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.plan_godown_arrival(uuid, text, public.product_type, text, numeric, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.plan_godown_arrival(uuid, text, public.product_type, text, numeric, uuid, text) TO authenticated, service_role;

-- Grain landing in a godown: the plan closest in quantity decides the lot, product and
-- variety, and the arrival becomes a numbered batch. Without a plan the row is left alone.
CREATE OR REPLACE FUNCTION public.apply_godown_arrival_plan()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_plan public.godown_arrival_plans%ROWTYPE;
  v_number text;
BEGIN
  IF COALESCE(NEW.quantity_qtl, 0) <= 0.0001 THEN
    RETURN NEW;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.storage_places WHERE id = NEW.godown_id AND type = 'godown') THEN
    RETURN NEW;
  END IF;
  SELECT * INTO v_plan
  FROM public.godown_arrival_plans
  WHERE godown_id = NEW.godown_id
  ORDER BY abs(quantity - NEW.quantity_qtl), created_at
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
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
$function$;
REVOKE EXECUTE ON FUNCTION public.apply_godown_arrival_plan() FROM PUBLIC, anon, authenticated;

-- A lot that was empty or never described takes the product and variety of what just arrived.
CREATE OR REPLACE FUNCTION public.describe_godown_lot()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_batch record;
BEGIN
  IF NOT (NEW.quantity_qtl > OLD.quantity_qtl) THEN
    RETURN NULL;
  END IF;
  SELECT batch.product, batch.variety INTO v_batch
  FROM public.godown_batches AS batch
  WHERE batch.godown_id = NEW.godown_id AND batch.lot_number = NEW.lot_number AND batch.created_at = now()
  ORDER BY batch.id
  LIMIT 1;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  IF NEW.product IS NULL OR OLD.quantity_qtl <= 0.0001 THEN
    UPDATE public.godown_lot_inventory SET product = v_batch.product, variety = v_batch.variety WHERE id = NEW.id;
  ELSIF NEW.variety IS NULL AND v_batch.variety IS NOT NULL THEN
    UPDATE public.godown_lot_inventory SET variety = v_batch.variety WHERE id = NEW.id;
  END IF;
  RETURN NULL;
END;
$function$;
REVOKE EXECUTE ON FUNCTION public.describe_godown_lot() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER trg_apply_godown_arrival_plan
  BEFORE INSERT ON public.godown_lot_inventory
  FOR EACH ROW EXECUTE FUNCTION public.apply_godown_arrival_plan();
CREATE TRIGGER trg_describe_godown_lot
  AFTER UPDATE OF quantity_qtl ON public.godown_lot_inventory
  FOR EACH ROW EXECUTE FUNCTION public.describe_godown_lot();

-- A cooker or boiler unloaded into a godown now lands in a lot like every other arrival.
CREATE OR REPLACE FUNCTION public.complete_unload_cooker(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_unload public.cooker_unload_batches;
  v_dest record;
  v_event_at timestamptz := now();
  v_total numeric;
  v_remaining numeric;
  v_process_done text;
  v_variety text;
  v_net numeric;
BEGIN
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
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker unload batch not found';
  END IF;

  SELECT COALESCE(SUM(quantity), 0) INTO v_total
  FROM public.cooker_unload_destinations
  WHERE cooker_unload_batch_id = v_unload.id;

  v_process_done := public.format_process_done(v_unload.cooked_plant_batch_id, v_operation.process_done);
  v_variety := NULLIF(NULLIF(NULLIF(trim(COALESCE(v_operation.source_variety, '')), ''), 'Mixed'), 'Unknown');

  FOR v_dest IN
    SELECT *
    FROM public.cooker_unload_destinations
    WHERE cooker_unload_batch_id = v_unload.id
    FOR UPDATE
  LOOP
    -- What arrives after the deductions and additions entered on the active batch.
    v_net := public.take_transfer_adjustments('cooker_unload', v_unload.id, v_dest.target_silo_id, v_dest.quantity,
      jsonb_build_object('source_place_id', v_operation.cooker_id, 'cooker_operation_id', p_cooker_operation_id,
        'cooked_plant_batch_id', v_unload.cooked_plant_batch_id));
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net,
        activity_status = 'holding',
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_dest.quantity),
        loaded_at = v_event_at,
        loading_process = COALESCE(v_operation.process, loading_process),
        loading_variety = COALESCE(v_variety, loading_variety)
    WHERE id = v_dest.target_silo_id;

    -- A godown keeps its grain by lot: the lot, product and variety come from the arrival plan.
    IF EXISTS (SELECT 1 FROM public.storage_places AS place WHERE place.id = v_dest.target_silo_id AND place.type = 'godown') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_dest.target_silo_id, '—', v_net)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl, updated_at = now();
    END IF;

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id,
      quantity, unit, source_place_id, destination_place_id, event_at,
      metadata, created_by, processing_load_id, output_batch_id
    ) VALUES (
      v_dest.target_silo_id, 'loaded', 'cooker_unload', p_cooker_operation_id,
      v_dest.quantity, 'qtl', v_operation.cooker_id, v_dest.target_silo_id,
      v_event_at,
      jsonb_build_object(
        'process', v_operation.process,
        'variety', v_variety,
        'process_done', v_process_done,
        'cooked_plant_batch_id', v_unload.cooked_plant_batch_id
      ),
      auth.uid(), p_cooker_operation_id, v_unload.cooked_plant_batch_id
    );

    -- Into a dryer, another cooker or a boiler: it arrives as a load that machine can start.
    PERFORM public.receive_into_machine(
      v_dest.target_silo_id, v_net, v_operation.cooker_id, 'cooked_plant_batch',
      v_unload.cooked_plant_batch_id, v_event_at
    );
  END LOOP;

  UPDATE public.cooked_plant_batches
  SET unloaded_quantity = COALESCE(unloaded_quantity, 0) + v_total,
      remaining_quantity = GREATEST(0, remaining_quantity - v_total),
      status = CASE WHEN remaining_quantity - v_total <= 0 THEN 'unloaded' ELSE 'active' END,
      updated_at = v_event_at
  WHERE id = v_unload.cooked_plant_batch_id
  RETURNING remaining_quantity INTO v_remaining;

  UPDATE public.cooker_plant_batches
  SET remaining_quantity = GREATEST(0, remaining_quantity - v_total),
      status = CASE WHEN COALESCE(v_remaining, 0) <= 0 THEN 'unloaded' ELSE 'completed' END,
      updated_at = v_event_at
  WHERE cooker_operation_id = p_cooker_operation_id;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_total),
      activity_status = 'holding',
      unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_total),
      loading_process = CASE WHEN COALESCE(quantity, 0) - v_total <= 0 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN COALESCE(quantity, 0) - v_total <= 0 THEN NULL ELSE loading_variety END
  WHERE id = v_operation.cooker_id;

  -- The cooker's own card moves on from "Unloading" once the transfer is done.
  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, event_at,
    metadata, created_by, processing_load_id, output_batch_id
  ) VALUES (
    v_operation.cooker_id, 'unloaded', 'cooker_unload', p_cooker_operation_id,
    v_total, 'qtl', v_operation.cooker_id, v_event_at,
    jsonb_build_object(
      'process', v_operation.process,
      'variety', v_variety,
      'process_done', v_process_done,
      'cooked_plant_batch_id', v_unload.cooked_plant_batch_id
    ),
    auth.uid(), p_cooker_operation_id, v_unload.cooked_plant_batch_id
  );

  -- Completing the unload releases the silos, then the arrivals are written to the movement record.
  UPDATE public.cooker_unload_batches
  SET status = 'completed', completed_at = v_event_at
  WHERE id = v_unload.id;

  INSERT INTO public.drying_events(
    unload_silo_id, qty, status, created_at, unloaded_at,
    process, variety, plant_batch_id, cooked_plant_batch_id
  )
  SELECT destination.target_silo_id, destination.quantity + COALESCE((
      SELECT SUM(CASE WHEN adjustment.direction = 'add' THEN adjustment.quantity ELSE -adjustment.quantity END)
      FROM public.transfer_adjustments AS adjustment
      WHERE adjustment.workflow_type = 'cooker_unload' AND adjustment.workflow_id = v_unload.id
        AND adjustment.destination_place_id = destination.target_silo_id AND adjustment.status = 'applied'), 0),
    'unloaded', v_event_at, v_event_at,
    v_operation.process, v_variety, v_operation.plant_batch_id, v_unload.cooked_plant_batch_id
  FROM public.cooker_unload_destinations AS destination
  WHERE destination.cooker_unload_batch_id = v_unload.id AND destination.quantity > 0;

  UPDATE public.cooker_operations
  SET status = CASE WHEN COALESCE(v_remaining, 0) <= 0 THEN 'unloaded' ELSE 'completed' END,
      unload_completed_at = v_event_at,
      updated_at = v_event_at
  WHERE id = p_cooker_operation_id;

  RETURN true;
END;
$function$;

-- A master reset also clears godown lots, godown batches and their numbering.
CREATE OR REPLACE FUNCTION public.master_reset()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_table record;
BEGIN
  IF NOT public.is_owner(auth.uid()) THEN
    RAISE EXCEPTION 'Only the owner can perform a master reset';
  END IF;

  -- Clear transactional data where the table exists. CASCADE handles dependent rows.
  FOR v_table IN
    SELECT table_name
    FROM (VALUES
      ('godown_batches'),
      ('godown_arrival_plans'),
      ('godown_batch_counters'),
      ('godown_lot_inventory'),
      ('godown_lots'),
      ('batch_audit_log'),
      ('collections'),
      ('expenses'),
      ('govt_obligations'),
      ('paddy_intakes'),
      ('procurements'),
      ('production_runs'),
      ('polishing_runs'),
      ('polishing_batches'),
      ('polishing_batch_polishers'),
      ('polishing_batch_destinations'),
      ('sales'),
      ('rice_sales'),
      ('supplier_payments'),
      ('storage_activity_events'),
      ('holding_movements'),
      ('holdings'),
      ('storage_location_locks'),
      ('cooker_analysis_records'),
      ('cooker_unload_destinations'),
      ('cooker_unload_batches'),
      ('cooker_runs'),
      ('cooked_plant_batches'),
      ('cooker_operation_sources'),
      ('cooker_operations'),
      ('dryer_source_allocations'),
      ('dryer_holding_entries'),
      ('cooker_holding_entries'),
      ('plant_batch_source_allocations'),
      ('cooked_plant_batch_sources'),
      ('dried_plant_batch_sources'),
      ('dried_plant_batches'),
      ('dryer_runs'),
      ('drying_events'),
      ('plant_batches')
    ) AS tables(table_name)
    WHERE to_regclass(format('public.%I', table_name)) IS NOT NULL
  LOOP
    EXECUTE format('TRUNCATE TABLE public.%I RESTART IDENTITY CASCADE', v_table.table_name);
  END LOOP;

  IF to_regclass('public.storage_places') IS NOT NULL THEN
    UPDATE public.storage_places
    SET quantity = 0,
        activity_status = 'holding',
        drying_status = 'holding',
        drying_session_id = NULL,
        drying_started_at = NULL,
        drying_completed_at = NULL,
        drying_qty = 0,
        drying_started_by = NULL,
        drying_completed_by = NULL,
        unloading_qty = 0,
        dryer_operating_status = 'off',
        loading_started_at = NULL,
        loaded_at = NULL,
        loading_issue_id = NULL,
        loading_qty_qtl = 0,
        loading_batti_id = NULL,
        loading_process = NULL,
        loading_variety = NULL,
        loading_started_by = NULL,
        loading_completed_by = NULL,
        remarks = NULL
    WHERE TRUE;
  END IF;

  IF to_regclass('public.customers') IS NOT NULL THEN
    UPDATE public.customers
    SET outstanding = 0,
        updated_at = now()
    WHERE TRUE;
  END IF;

  IF to_regclass('public.suppliers') IS NOT NULL THEN
    UPDATE public.suppliers
    SET outstanding = 0,
        updated_at = now()
    WHERE TRUE;
  END IF;

  ALTER SEQUENCE IF EXISTS paddy_intakes_id_seq RESTART WITH 1;
  ALTER SEQUENCE IF EXISTS production_runs_id_seq RESTART WITH 1;
  ALTER SEQUENCE IF EXISTS dried_plant_batch_seq RESTART WITH 1;
  ALTER SEQUENCE IF EXISTS cooked_plant_batch_seq RESTART WITH 1;
  ALTER SEQUENCE IF EXISTS cooker_plant_batch_seq RESTART WITH 1;
  ALTER SEQUENCE IF EXISTS plant_batch_seq RESTART WITH 1;
END;
$function$;


-- ===== 42_godown_batch_spans_lots.sql =====
-- One movement can land in a godown as several records (one per source lot). They all
-- belong to the arrival that was planned: the first takes the plan, the rest join its batch.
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
BEGIN
  IF COALESCE(NEW.quantity_qtl, 0) <= 0.0001 THEN
    RETURN NEW;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.storage_places WHERE id = NEW.godown_id AND type = 'godown') THEN
    RETURN NEW;
  END IF;
  SELECT * INTO v_plan
  FROM public.godown_arrival_plans
  WHERE godown_id = NEW.godown_id
  ORDER BY abs(quantity - NEW.quantity_qtl), created_at
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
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
$function$;


-- ===== 43_issue_and_unload_checks.sql =====
-- Review fixes: issuing into a dryer, cooker or boiler checks the caller, the stock, the room
-- and other movements under way; mill and cooker unloads check room on what arrives; the
-- activity log records tons, the unit every weight is stored in.

CREATE OR REPLACE FUNCTION public.create_clean_issue_holding(p_equipment_type text, p_equipment_id uuid, p_allocations jsonb, p_process_done text DEFAULT NULL::text, p_dryer_source_allocations jsonb DEFAULT NULL::jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_issue_id uuid := gen_random_uuid();
  v_plant_batch_id uuid := gen_random_uuid();
  v_equipment_type text := lower(trim(p_equipment_type));
  -- A boiler is handled like a cooker; only the place type differs.
  v_place_type text := lower(trim(p_equipment_type));
  v_allocation jsonb;
  v_source_silo_id uuid;
  v_source_batch_id uuid;
  v_source_issue_id uuid;
  v_source_batch_type text;
  v_quantity numeric;
  v_total_quantity numeric := 0;
  v_first_process text;
  v_first_source_batch_id uuid;
  v_first_source_batch_type text;
  v_first_source_issue_id uuid;
  v_holding_id uuid;
  v_process text;
  v_variety text;
  v_event_at timestamptz := now();
  v_source record;
  v_source_ids uuid[];
  v_workflow text;
  v_machine public.storage_places;
  v_room numeric;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue grain';
  END IF;
  IF v_equipment_type = 'boiler' THEN
    v_equipment_type := 'cooker';
  END IF;
  IF v_equipment_type NOT IN ('cooker', 'dryer') THEN
    RAISE EXCEPTION 'Unsupported holding equipment type';
  END IF;
  IF p_equipment_id IS NULL THEN
    RAISE EXCEPTION 'Holding equipment is required';
  END IF;
  IF jsonb_typeof(p_allocations) <> 'array' OR jsonb_array_length(p_allocations) = 0 THEN
    RAISE EXCEPTION 'At least one source allocation is required';
  END IF;
  IF v_equipment_type = 'cooker' AND p_process_done NOT IN ('steam', 'boiled') THEN
    RAISE EXCEPTION 'Cooker Process Done must be steam or boiled';
  END IF;

  SELECT * INTO v_machine
  FROM public.storage_places
  WHERE id = p_equipment_id
    AND (type = v_place_type OR (v_equipment_type = 'cooker' AND type IN ('cooker', 'boiler')))
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Holding equipment not found';
  END IF;
  -- A place that is part of another movement still under way cannot take part in this one.
  PERFORM public.assert_storage_locations_available(ARRAY[p_equipment_id]);

  FOR v_allocation IN SELECT value FROM jsonb_array_elements(p_allocations)
  LOOP
    v_source_silo_id := NULLIF(v_allocation->>'source_paddy_silo_id', '')::uuid;
    IF v_source_silo_id IS NULL THEN
      v_source_silo_id := NULLIF(v_allocation->>'source_silo_id', '')::uuid;
    END IF;
    v_source_batch_id := COALESCE(
      NULLIF(v_allocation->>'paddy_batch_id', '')::uuid,
      NULLIF(v_allocation->>'plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'dried_plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'source_batch_id', '')::uuid
    );
    v_source_issue_id := COALESCE(
      NULLIF(v_allocation->>'paddy_issued_for_production_id', '')::uuid,
      NULLIF(v_allocation->>'source_issue_id', '')::uuid
    );
    v_source_batch_type := CASE
      WHEN NULLIF(v_allocation->>'paddy_batch_id', '') IS NOT NULL THEN 'paddy_batch'
      WHEN NULLIF(v_allocation->>'plant_batch_id', '') IS NOT NULL THEN 'plant_batch'
      WHEN NULLIF(v_allocation->>'dried_plant_batch_id', '') IS NOT NULL THEN 'dried_plant_batch'
      WHEN NULLIF(v_allocation->>'source_batch_id', '') IS NOT NULL
        THEN COALESCE(NULLIF(v_allocation->>'source_type', ''), 'source_batch')
      ELSE 'silo_allocation'
    END;
    v_quantity := COALESCE(
      NULLIF(v_allocation->>'quantity', '')::numeric,
      NULLIF(v_allocation->>'qty', '')::numeric
    );

    IF v_source_silo_id IS NULL OR COALESCE(v_quantity, 0) <= 0 THEN
      RAISE EXCEPTION 'Every source allocation requires a source silo and positive quantity';
    END IF;

    PERFORM 1
    FROM public.storage_places
    WHERE id = v_source_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo')
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Source silo not found';
    END IF;
    PERFORM public.assert_storage_locations_available(ARRAY[v_source_silo_id]);

    IF v_first_source_batch_id IS NULL THEN
      v_first_source_batch_id := v_source_batch_id;
      v_first_source_batch_type := v_source_batch_type;
      v_first_source_issue_id := v_source_issue_id;
      v_first_process := NULLIF(v_allocation->>'process', '');
    END IF;
    v_total_quantity := v_total_quantity + v_quantity;
  END LOOP;

  -- Each source must hold what is asked of it, after what earlier issues still waiting
  -- for Transfer Complete will take from it.
  FOR v_source IN
    SELECT place.name, COALESCE(place.quantity, 0) AS quantity, asked.quantity AS asked,
      COALESCE((
        SELECT SUM(allocation.quantity)
        FROM public.plant_batch_source_allocations AS allocation
        WHERE allocation.source_silo_id = asked.source_silo_id
          AND (EXISTS (SELECT 1 FROM public.dryer_holding_entries AS holding
                       WHERE holding.plant_batch_id = allocation.plant_batch_id
                         AND holding.status = 'open' AND holding.transferred_at IS NULL)
            OR EXISTS (SELECT 1 FROM public.cooker_holding_entries AS holding
                       WHERE holding.plant_batch_id = allocation.plant_batch_id
                         AND holding.status = 'open' AND holding.transferred_at IS NULL))
      ), 0) AS reserved
    FROM (
      SELECT COALESCE(NULLIF(item.value->>'source_paddy_silo_id', '')::uuid,
                      NULLIF(item.value->>'source_silo_id', '')::uuid) AS source_silo_id,
             SUM(COALESCE(NULLIF(item.value->>'quantity', '')::numeric,
                          NULLIF(item.value->>'qty', '')::numeric)) AS quantity
      FROM jsonb_array_elements(p_allocations) AS item
      GROUP BY 1
    ) AS asked
    JOIN public.storage_places AS place ON place.id = asked.source_silo_id
  LOOP
    IF v_source.asked > v_source.quantity - v_source.reserved + 0.0001 THEN
      RAISE EXCEPTION 'Only % ton is free to issue from %',
        round(GREATEST(0, v_source.quantity - v_source.reserved), 3), v_source.name;
    END IF;
  END LOOP;

  -- The machine must have room, counting what is already on its way in.
  IF v_machine.capacity IS NOT NULL THEN
    v_room := v_machine.capacity - COALESCE(v_machine.quantity, 0)
      - CASE WHEN lower(trim(COALESCE(v_machine.activity_status, ''))) = 'loading'
             THEN COALESCE(v_machine.loading_qty_qtl, 0) ELSE 0 END;
    IF v_total_quantity > v_room + 0.0001 THEN
      RAISE EXCEPTION '% has room for only % ton', v_machine.name, round(GREATEST(0, v_room), 3);
    END IF;
  END IF;

  INSERT INTO public.plant_batches(
    id, drying_session_id, plant_batch_number, originating_issue_id,
    source_batch_type, source_batch_id, issued_quantity, lifecycle_version
  ) VALUES (
    v_plant_batch_id,
    'clean-issue-' || v_issue_id::text,
    nextval('public.plant_batch_seq'),
    v_first_source_issue_id,
    v_first_source_batch_type,
    v_first_source_batch_id,
    v_total_quantity,
    'clean_v1'
  );

  IF v_equipment_type = 'cooker' THEN
    INSERT INTO public.cooker_holding_entries(
      cooker_id, plant_batch_id, quantity, status, entered_at
    ) VALUES (
      p_equipment_id, v_plant_batch_id, v_total_quantity, 'open', now()
    )
    RETURNING id INTO v_holding_id;
  ELSE
    INSERT INTO public.dryer_holding_entries(
      dryer_id, plant_batch_id, quantity, status, entered_at
    ) VALUES (
      p_equipment_id, v_plant_batch_id, v_total_quantity, 'open', now()
    )
    RETURNING id INTO v_holding_id;
  END IF;

  FOR v_allocation IN SELECT value FROM jsonb_array_elements(p_allocations)
  LOOP
    v_source_silo_id := COALESCE(
      NULLIF(v_allocation->>'source_paddy_silo_id', '')::uuid,
      NULLIF(v_allocation->>'source_silo_id', '')::uuid
    );
    v_source_batch_id := COALESCE(
      NULLIF(v_allocation->>'paddy_batch_id', '')::uuid,
      NULLIF(v_allocation->>'plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'dried_plant_batch_id', '')::uuid,
      NULLIF(v_allocation->>'source_batch_id', '')::uuid
    );
    v_source_issue_id := COALESCE(
      NULLIF(v_allocation->>'paddy_issued_for_production_id', '')::uuid,
      NULLIF(v_allocation->>'source_issue_id', '')::uuid
    );
    v_source_batch_type := CASE
      WHEN NULLIF(v_allocation->>'paddy_batch_id', '') IS NOT NULL THEN 'paddy_batch'
      WHEN NULLIF(v_allocation->>'plant_batch_id', '') IS NOT NULL THEN 'plant_batch'
      WHEN NULLIF(v_allocation->>'dried_plant_batch_id', '') IS NOT NULL THEN 'dried_plant_batch'
      WHEN NULLIF(v_allocation->>'source_batch_id', '') IS NOT NULL
        THEN COALESCE(NULLIF(v_allocation->>'source_type', ''), 'source_batch')
      ELSE 'silo_allocation'
    END;
    v_quantity := COALESCE(
      NULLIF(v_allocation->>'quantity', '')::numeric,
      NULLIF(v_allocation->>'qty', '')::numeric
    );

    INSERT INTO public.plant_batch_source_allocations(
      plant_batch_id, source_silo_id, source_batch_type,
      source_batch_id, source_issue_id, quantity
    ) VALUES (
      v_plant_batch_id, v_source_silo_id, v_source_batch_type,
      v_source_batch_id, v_source_issue_id, v_quantity
    );
  END LOOP;

  -- From here until Transfer Complete the source silos read "Unloading" and the
  -- dryer or cooker reads "Loading"; the stock itself moves at Transfer Complete.
  v_workflow := CASE WHEN v_equipment_type = 'cooker' THEN 'cooker_load' ELSE 'issue_to_dryer' END;

  SELECT NULLIF(trim(pb.process), ''), NULLIF(trim(pb.variety), '')
  INTO v_process, v_variety
  FROM public.plant_batches AS pb
  WHERE pb.id = v_plant_batch_id;

  SELECT array_agg(DISTINCT allocation.source_silo_id)
  INTO v_source_ids
  FROM public.plant_batch_source_allocations AS allocation
  WHERE allocation.plant_batch_id = v_plant_batch_id;

  FOR v_source IN
    SELECT allocation.source_silo_id, SUM(allocation.quantity) AS quantity
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_plant_batch_id
    GROUP BY allocation.source_silo_id
  LOOP
    UPDATE public.storage_places
    SET activity_status = CASE
          WHEN COALESCE(NULLIF(lower(trim(activity_status)), ''), 'holding') = 'holding' THEN 'unloading'
          ELSE activity_status
        END,
        unloading_qty = COALESCE(unloading_qty, 0) + v_source.quantity
    WHERE id = v_source.source_silo_id;

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by, plant_batch_id
    ) VALUES (
      v_source.source_silo_id, 'unloading_started', v_workflow, v_holding_id,
      v_source.quantity, 'ton', v_source.source_silo_id, p_equipment_id, v_event_at,
      jsonb_strip_nulls(jsonb_build_object('plant_batch_id', v_plant_batch_id, 'holding_entry_id', v_holding_id,
        'process', v_process, 'variety', v_variety, 'lifecycle_version', 'clean_v1')),
      auth.uid(), v_plant_batch_id
    );
  END LOOP;

  UPDATE public.storage_places
  SET activity_status = CASE
        WHEN dryer_operating_status = 'running' THEN activity_status
        WHEN COALESCE(NULLIF(lower(trim(activity_status)), ''), 'holding') = 'holding' THEN 'loading'
        ELSE activity_status
      END,
      loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_total_quantity
  WHERE id = p_equipment_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by, plant_batch_id
  ) VALUES (
    p_equipment_id, 'loading_started', v_workflow, v_holding_id,
    v_total_quantity, 'ton',
    CASE WHEN array_length(v_source_ids, 1) = 1 THEN v_source_ids[1] ELSE NULL END,
    p_equipment_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('plant_batch_id', v_plant_batch_id, 'holding_entry_id', v_holding_id,
      'process', v_process, 'variety', v_variety, 'lifecycle_version', 'clean_v1')),
    auth.uid(), v_plant_batch_id
  );

  RETURN v_plant_batch_id;
END;
$function$;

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
  v_net numeric;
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

    -- What arrives after the deductions and additions entered for this place.
    v_net := public.take_transfer_adjustments('mill', p_mill_transfer_id, v_place.id, v_qty,
      jsonb_build_object('source_place_id', v_transfer.source_silo_id, 'mill_transfer_id', p_mill_transfer_id));
    -- Room is checked on what arrives, so an addition cannot overfill the place.
    IF v_place.capacity IS NOT NULL AND COALESCE(v_place.quantity, 0) + v_net > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% does not have enough room left for % ton', v_place.name, v_net;
    END IF;

    -- Arrived from the mill; the MB name is the stored batch name and stays with the stock.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
      rice_stage
    ) VALUES (
      NULL, v_place.id, v_net, 'unloaded', v_event_at, v_event_at,
      v_transfer.process, NULLIF(v_transfer.variety, '—'), v_main.process_done, v_transfer.batch_number,
      v_main.plant_batch_id, v_main.dried_plant_batch_id, v_main.cooked_plant_batch_id,
      v_transfer.paddy_issued_for_production_id, 'unpolished'
    ) RETURNING id INTO v_event_id;

    IF v_place.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_place.id, v_transfer.batch_number, v_net)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Into a dryer, cooker or boiler it arrives as a load that machine can start.
    IF v_place.type IN ('dryer', 'cooker', 'boiler') THEN
      PERFORM public.receive_into_machine(
        v_place.id, v_net, v_transfer.source_silo_id,
        CASE WHEN v_main.cooked_plant_batch_id IS NOT NULL THEN 'cooked_plant_batch'
             WHEN v_main.dried_plant_batch_id IS NOT NULL THEN 'dried_plant_batch'
             ELSE 'paddy_batch' END,
        COALESCE(v_main.cooked_plant_batch_id, v_main.dried_plant_batch_id, v_transfer.paddy_batch_id),
        v_event_at
      );
    END IF;

    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net, loaded_at = v_event_at
    WHERE id = v_place.id;

    INSERT INTO public.mill_batch_destinations(mill_transfer_id, storage_place_id, quantity, arrival_event_id, created_at)
    VALUES (p_mill_transfer_id, v_place.id, v_net, v_event_id, v_event_at);

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by
    ) VALUES (
      v_place.id, 'loaded', 'issue_to_mill', p_mill_transfer_id, v_net, 'ton',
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
    v_transfer.source_silo_id, 'unloaded', 'issue_to_mill', p_mill_transfer_id, v_transfer.quantity, 'ton',
    v_transfer.source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name', 'Mill', 'batch_name', v_transfer.batch_number,
      'variety', v_transfer.variety, 'process', v_transfer.process), auth.uid()
  );
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_unload_cooker(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_unload public.cooker_unload_batches;
  v_dest record;
  v_event_at timestamptz := now();
  v_total numeric;
  v_remaining numeric;
  v_process_done text;
  v_variety text;
  v_net numeric;
  v_place public.storage_places;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can complete a cooker unload';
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
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker unload batch not found';
  END IF;

  SELECT COALESCE(SUM(quantity), 0) INTO v_total
  FROM public.cooker_unload_destinations
  WHERE cooker_unload_batch_id = v_unload.id;

  v_process_done := public.format_process_done(v_unload.cooked_plant_batch_id, v_operation.process_done);
  v_variety := NULLIF(NULLIF(NULLIF(trim(COALESCE(v_operation.source_variety, '')), ''), 'Mixed'), 'Unknown');

  FOR v_dest IN
    SELECT *
    FROM public.cooker_unload_destinations
    WHERE cooker_unload_batch_id = v_unload.id
    FOR UPDATE
  LOOP
    -- What arrives after the deductions and additions entered on the active batch.
    v_net := public.take_transfer_adjustments('cooker_unload', v_unload.id, v_dest.target_silo_id, v_dest.quantity,
      jsonb_build_object('source_place_id', v_operation.cooker_id, 'cooker_operation_id', p_cooker_operation_id,
        'cooked_plant_batch_id', v_unload.cooked_plant_batch_id));
    -- Room is checked on what arrives, after the deductions and additions.
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_dest.target_silo_id FOR UPDATE;
    IF v_place.capacity IS NOT NULL AND COALESCE(v_place.quantity, 0) + v_net > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% does not have enough room left for % ton', v_place.name, v_net;
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net,
        -- Another load still on its way in keeps the place "Loading".
        activity_status = CASE
          WHEN COALESCE(loading_qty_qtl, 0) - v_dest.quantity > 0.0001 THEN activity_status
          ELSE 'holding'
        END,
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_dest.quantity),
        loaded_at = v_event_at,
        loading_process = COALESCE(v_operation.process, loading_process),
        loading_variety = COALESCE(v_variety, loading_variety)
    WHERE id = v_dest.target_silo_id;

    -- A godown keeps its grain by lot: the lot, product and variety come from the arrival plan.
    IF EXISTS (SELECT 1 FROM public.storage_places AS place WHERE place.id = v_dest.target_silo_id AND place.type = 'godown') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_dest.target_silo_id, '—', v_net)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl, updated_at = now();
    END IF;

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id,
      quantity, unit, source_place_id, destination_place_id, event_at,
      metadata, created_by, processing_load_id, output_batch_id
    ) VALUES (
      v_dest.target_silo_id, 'loaded', 'cooker_unload', p_cooker_operation_id,
      v_net, 'ton', v_operation.cooker_id, v_dest.target_silo_id,
      v_event_at,
      jsonb_build_object(
        'process', v_operation.process,
        'variety', v_variety,
        'process_done', v_process_done,
        'cooked_plant_batch_id', v_unload.cooked_plant_batch_id
      ),
      auth.uid(), p_cooker_operation_id, v_unload.cooked_plant_batch_id
    );

    -- Into a dryer, another cooker or a boiler: it arrives as a load that machine can start.
    PERFORM public.receive_into_machine(
      v_dest.target_silo_id, v_net, v_operation.cooker_id, 'cooked_plant_batch',
      v_unload.cooked_plant_batch_id, v_event_at
    );
  END LOOP;

  UPDATE public.cooked_plant_batches
  SET unloaded_quantity = COALESCE(unloaded_quantity, 0) + v_total,
      remaining_quantity = GREATEST(0, remaining_quantity - v_total),
      status = CASE WHEN remaining_quantity - v_total <= 0 THEN 'unloaded' ELSE 'active' END,
      updated_at = v_event_at
  WHERE id = v_unload.cooked_plant_batch_id
  RETURNING remaining_quantity INTO v_remaining;

  UPDATE public.cooker_plant_batches
  SET remaining_quantity = GREATEST(0, remaining_quantity - v_total),
      status = CASE WHEN COALESCE(v_remaining, 0) <= 0 THEN 'unloaded' ELSE 'completed' END,
      updated_at = v_event_at
  WHERE cooker_operation_id = p_cooker_operation_id;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_total),
      activity_status = 'holding',
      unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_total),
      loading_process = CASE WHEN COALESCE(quantity, 0) - v_total <= 0 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN COALESCE(quantity, 0) - v_total <= 0 THEN NULL ELSE loading_variety END
  WHERE id = v_operation.cooker_id;

  -- The cooker's own card moves on from "Unloading" once the transfer is done.
  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, event_at,
    metadata, created_by, processing_load_id, output_batch_id
  ) VALUES (
    v_operation.cooker_id, 'unloaded', 'cooker_unload', p_cooker_operation_id,
    v_total, 'ton', v_operation.cooker_id, v_event_at,
    jsonb_build_object(
      'process', v_operation.process,
      'variety', v_variety,
      'process_done', v_process_done,
      'cooked_plant_batch_id', v_unload.cooked_plant_batch_id
    ),
    auth.uid(), p_cooker_operation_id, v_unload.cooked_plant_batch_id
  );

  -- Completing the unload releases the silos, then the arrivals are written to the movement record.
  UPDATE public.cooker_unload_batches
  SET status = 'completed', completed_at = v_event_at
  WHERE id = v_unload.id;

  INSERT INTO public.drying_events(
    unload_silo_id, qty, status, created_at, unloaded_at,
    process, variety, process_done, plant_batch_id, cooked_plant_batch_id
  )
  SELECT destination.target_silo_id, destination.quantity + COALESCE((
      SELECT SUM(CASE WHEN adjustment.direction = 'add' THEN adjustment.quantity ELSE -adjustment.quantity END)
      FROM public.transfer_adjustments AS adjustment
      WHERE adjustment.workflow_type = 'cooker_unload' AND adjustment.workflow_id = v_unload.id
        AND adjustment.destination_place_id = destination.target_silo_id AND adjustment.status = 'applied'), 0),
    'unloaded', v_event_at, v_event_at,
    v_operation.process, v_variety, v_process_done, v_operation.plant_batch_id, v_unload.cooked_plant_batch_id
  FROM public.cooker_unload_destinations AS destination
  WHERE destination.cooker_unload_batch_id = v_unload.id AND destination.quantity > 0;

  UPDATE public.cooker_operations
  SET status = CASE WHEN COALESCE(v_remaining, 0) <= 0 THEN 'unloaded' ELSE 'completed' END,
      unload_completed_at = v_event_at,
      updated_at = v_event_at
  WHERE id = p_cooker_operation_id;

  RETURN true;
END;
$function$;

-- Every other function that still logged 'qtl' as the unit of a weight stored in tons.
DO $do$
DECLARE
  v_function record;
BEGIN
  FOR v_function IN
    SELECT p.oid
    FROM pg_proc AS p
    JOIN pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prokind = 'f' AND p.prosrc LIKE '%''qtl''%'
  LOOP
    EXECUTE replace(pg_get_functiondef(v_function.oid), '''qtl''', '''ton''');
  END LOOP;
END;
$do$;


-- ===== 44_issue_to_production_checks.sql =====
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


-- ===== 45_drop_unguarded_silo_loading.sql =====
-- The one-argument version had no staff, lock or capacity check and nothing calls it.
-- complete_silo_loading(silo_id, expected_issue_id DEFAULT NULL) is the guarded one and
-- now also answers a call that names only the silo.
DROP FUNCTION IF EXISTS public.complete_silo_loading(uuid);

-- ===== 46_intake_unload_checks.sql =====
-- Paddy Intake: unload start and completion checks.
-- 1. start_direct_to_plant_unload refuses a busy place (any activity, a running dryer, a
--    cooking cooker or boiler), a place held by another movement, and counts grain already
--    on its way in when working out the room left.
-- 2. complete_paddy_intake checks staff, refuses a second completion, and saves the purchase
--    rate and the godown arrival plans inside the same transaction.
-- 3. assert_storage_locations_available names the place instead of printing its id.

CREATE OR REPLACE FUNCTION public.assert_storage_locations_available(p_storage_place_ids uuid[])
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_name text;
BEGIN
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
$function$;

CREATE OR REPLACE FUNCTION public.start_direct_to_plant_unload(p_intake_id uuid, p_place_ids uuid[], p_batti_id uuid DEFAULT NULL::uuid, p_process text DEFAULT NULL::text)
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
  IF v_intake.unload_completed_at IS NOT NULL THEN RAISE EXCEPTION 'This unload is already completed'; END IF;
  IF v_intake.unload_started_at IS NOT NULL THEN RAISE EXCEPTION 'Unloading has already started for this truck'; END IF;
  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = v_intake.batch_id FOR UPDATE;
  IF v_batch.id IS NULL THEN RAISE EXCEPTION 'Paddy batch not found'; END IF;
  IF v_batch.storage_choice = 'stored' THEN RAISE EXCEPTION 'This truck is stored directly, not sent to the plant'; END IF;
  IF v_process IS NULL THEN RAISE EXCEPTION 'Select the actual process before starting unload'; END IF;
  IF COALESCE(array_length(p_place_ids, 1), 0) = 0 THEN RAISE EXCEPTION 'Select where to unload'; END IF;

  v_left := COALESCE(v_intake.gross_weight_qtl, 0);
  FOREACH v_id IN ARRAY p_place_ids LOOP
    EXIT WHEN v_left <= 0.0001;
    CONTINUE WHEN v_dests @> jsonb_build_array(jsonb_build_object('place_id', v_id));
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_id FOR UPDATE;
    IF v_place.id IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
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
  SET unload_started_at = now(), batti_id = p_batti_id, paddy_silo_id = v_first, unload_destinations = v_dests
  WHERE id = p_intake_id;
  UPDATE public.paddy_batches
  SET process = v_process, location = array_to_string(v_names, ', ')
  WHERE id = v_batch.id;
  RETURN v_dests;
END;
$function$;

DROP FUNCTION IF EXISTS public.complete_paddy_intake(uuid, numeric, numeric, text, integer, text, text, text, uuid, uuid, uuid, text);

CREATE OR REPLACE FUNCTION public.complete_paddy_intake(p_intake_id uuid, p_tare numeric, p_deduction numeric, p_bag_size text DEFAULT NULL::text, p_number_of_bags integer DEFAULT NULL::integer, p_lot_number text DEFAULT NULL::text, p_remarks text DEFAULT NULL::text, p_process text DEFAULT 'raw rice'::text, p_batti_id uuid DEFAULT NULL::uuid, p_paddy_silo_id uuid DEFAULT NULL::uuid, p_start_location_id uuid DEFAULT NULL::uuid, p_storage_image_url text DEFAULT NULL::text, p_purchase_rate numeric DEFAULT NULL::numeric, p_set_purchase_rate boolean DEFAULT false, p_godown_plans jsonb DEFAULT NULL::jsonb)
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

  SELECT * INTO v_batch
  FROM public.paddy_batches
  WHERE id = v_intake.batch_id
  FOR UPDATE;

  IF v_batch.id IS NULL THEN
    RAISE EXCEPTION 'Paddy batch not found';
  END IF;

  v_physical_qty := GREATEST(0, COALESCE(v_intake.gross_weight_qtl, 0) - COALESCE(p_tare, 0));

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
  END IF;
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
      paddy_silo_id = CASE WHEN v_is_stored_direct THEN p_paddy_silo_id ELSE v_selected_silo_id END
  WHERE id = p_intake_id;

  IF NOT v_is_stored_direct AND NOT v_many AND v_selected_silo_id IS NOT NULL THEN
    SELECT quantity, capacity INTO v_current_qty, v_capacity
    FROM public.storage_places
    WHERE id = v_selected_silo_id
    FOR UPDATE;

    IF v_current_qty IS NULL THEN
      RAISE EXCEPTION 'Selected paddy silo was not found';
    END IF;

    IF v_capacity IS NOT NULL AND v_current_qty + v_physical_qty > v_capacity THEN
      RAISE EXCEPTION 'Selected paddy silo does not have enough remaining capacity to accept this unload';
    END IF;

    UPDATE public.storage_places
    SET quantity = v_current_qty + v_physical_qty,
        activity_status = 'holding',
        loaded_at = now(),
        loading_qty_qtl = NULL,
        loading_started_at = NULL,
        loading_batti_id = NULL
    WHERE id = v_selected_silo_id;
  END IF;

  -- A Stored Directly truck: the place it was unloaded into stops loading and now holds the
  -- weighed quantity, kept by lot. Issuing the batch from Batches takes it out again
  -- (sync_stored_stock_on_issue).
  IF v_is_stored_direct THEN
    v_store_id := COALESCE(p_paddy_silo_id, p_start_location_id, v_intake.paddy_silo_id);
    IF v_store_id IS NOT NULL THEN
      SELECT sp.type INTO v_store_type FROM public.storage_places sp WHERE sp.id = v_store_id FOR UPDATE;
    END IF;
    IF v_store_type IS NOT NULL THEN
      UPDATE public.storage_places sp
      SET quantity = COALESCE(sp.quantity, (
            SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = sp.id
          ), 0) + v_physical_qty,
          activity_status = 'holding',
          loaded_at = now(),
          loading_completed_by = auth.uid(),
          loading_qty_qtl = NULL, loading_issue_id = NULL, loading_batti_id = NULL,
          loading_started_at = NULL, loading_started_by = NULL
      WHERE sp.id = v_store_id;
      UPDATE public.storage_places sp SET activity_status = NULL
      WHERE sp.id = v_store_id AND COALESCE(sp.quantity, 0) <= 0;
      IF v_physical_qty > 0 THEN
        v_lot := COALESCE(NULLIF(trim(COALESCE(p_lot_number, '')), ''), '—');
        INSERT INTO public.godown_lots (lot_number, storage_place_id, batch_id, quantity)
        VALUES (v_lot, v_store_id, v_batch.id, v_physical_qty);
        IF v_store_type IN ('godown', 'godown_silos') THEN
          INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
          VALUES (v_store_id, v_lot, v_physical_qty)
          ON CONFLICT (godown_id, lot_number) DO UPDATE
          SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl, updated_at = now();
        END IF;
      END IF;
    END IF;
  END IF;

  IF v_batch.storage_choice IN ('drying', 'direct_production') THEN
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
      COALESCE(p_process, 'raw rice'),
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
      SELECT sp.name, sp.capacity, COALESCE(sp.quantity, 0) INTO v_place_name, v_capacity, v_current_qty
      FROM public.storage_places sp WHERE sp.id = v_dest.place_id FOR UPDATE;
      IF v_capacity IS NOT NULL AND v_current_qty + v_received > v_capacity + 0.0005 THEN
        RAISE EXCEPTION '% cannot take % ton: only % ton of space is left there. Reduce the addition.',
          COALESCE(v_place_name, 'The selected place'), round(v_received, 3),
          round(GREATEST(0, v_capacity - v_current_qty), 3);
      END IF;
      v_extra := v_extra + (v_received - v_take);
      PERFORM public.land_intake_in_place(
        v_dest.place_id, v_new_issue_id, v_batch.id, v_received,
        COALESCE(p_process, v_batch.process::text, 'raw rice'), v_batch.variety, p_lot_number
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
$function$;

REVOKE ALL ON FUNCTION public.complete_paddy_intake(uuid, numeric, numeric, text, integer, text, text, text, uuid, uuid, uuid, text, numeric, boolean, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_paddy_intake(uuid, numeric, numeric, text, integer, text, text, text, uuid, uuid, uuid, text, numeric, boolean, jsonb) TO authenticated, service_role;


-- ===== 47_paddy_batch_issue.sql =====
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


-- ===== 48_issue_lot_in_one_step.sql =====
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

  SELECT email INTO v_email FROM public.profiles WHERE id = auth.uid();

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


-- ===== 47_issue_to_production_godown_plans.sql =====
-- Issue to Production saves its godown plans in the same step as the issue.
DROP FUNCTION IF EXISTS public.start_issue_to_production(jsonb, date, uuid, text, text);

CREATE OR REPLACE FUNCTION public.start_issue_to_production(p_shares jsonb, p_run_date date, p_batti_id uuid, p_process text, p_variety text, p_godown_plans jsonb DEFAULT NULL::jsonb)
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
  v_plan jsonb;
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

  -- What goes into each godown (lot, product, variety) is saved in this same step, so an
  -- issue that is refused leaves no plan behind.
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'paddy')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, 0),
        NULLIF(v_plan->>'paddy_batch_id', '')::uuid,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Issue to Production')
      );
    END LOOP;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.start_issue_to_production(jsonb, date, uuid, text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_issue_to_production(jsonb, date, uuid, text, text, jsonb) TO authenticated, service_role;


-- ===== 49_plant_dryer_checks.sql =====
-- Plant: staff checks, room-left checks and live status kept on Dryer issue and unload;
-- godown details saved in the same step as the unload that needs them.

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
    SET activity_status = 'loading',
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_allocation.quantity,
        loading_process = CASE WHEN COALESCE(quantity, 0) <= 0 THEN COALESCE(v_batch_process, loading_process) ELSE loading_process END,
        loading_variety = CASE WHEN COALESCE(quantity, 0) <= 0 THEN COALESCE(v_batch_variety, loading_variety) ELSE loading_variety END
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
$function$;

CREATE OR REPLACE FUNCTION public.complete_unload_batch(p_active_batch_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_active_batch record;
  v_batch public.dried_plant_batches;
  v_dryer_id uuid;
  v_unload_quantity numeric(12,3);
  v_total_allocated numeric(12,3) := 0;
  v_new_unloaded numeric(12,3);
  v_new_remaining numeric(12,3);
  v_allocation record;
  v_target_silo record;
  v_source_issue_id uuid;
  v_plant_batch_id uuid;
  v_batch_process text;
  v_batch_variety text;
  v_event_at timestamptz := now();
  v_net numeric(12,3);
  v_place public.storage_places;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  SELECT * INTO v_active_batch
  FROM public.active_unload_batches
  WHERE id = p_active_batch_id AND status = 'transfer_pending'
  FOR UPDATE;
  IF v_active_batch.id IS NULL THEN
    RAISE EXCEPTION 'Active unload batch not found or already completed';
  END IF;

  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch
  WHERE batch.id = v_active_batch.dried_plant_batch_id
  FOR UPDATE;

  v_dryer_id := v_active_batch.dryer_id;
  v_unload_quantity := v_active_batch.unload_quantity;

  SELECT COALESCE(SUM(quantity), 0) INTO v_total_allocated
  FROM public.active_unload_destinations
  WHERE active_unload_batch_id = p_active_batch_id;
  IF ABS(v_total_allocated - v_unload_quantity) > 0.0001 THEN
    RAISE EXCEPTION 'Allocation total (%) does not match unload quantity (%)', v_total_allocated, v_unload_quantity;
  END IF;

  v_new_unloaded := COALESCE(v_batch.unloaded_quantity, 0) + v_total_allocated;
  IF v_new_unloaded > COALESCE(v_batch.total_quantity, 0) + 0.0001 THEN
    RAISE EXCEPTION 'Cannot unload more than the batch holds';
  END IF;
  v_new_remaining := GREATEST(0, COALESCE(v_batch.total_quantity, 0) - v_new_unloaded);

  SELECT source.plant_batch_id INTO v_plant_batch_id
  FROM public.dried_plant_batch_sources AS source
  WHERE source.dried_plant_batch_id = v_batch.id AND source.plant_batch_id IS NOT NULL
  ORDER BY source.created_at, source.id
  LIMIT 1;

  SELECT issue.id INTO v_source_issue_id
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batch_source_allocations AS allocation ON allocation.plant_batch_id = source.plant_batch_id
  JOIN public.paddy_issued_for_production AS issue ON issue.id = allocation.source_issue_id
  WHERE source.dried_plant_batch_id = v_batch.id
  ORDER BY allocation.created_at
  LIMIT 1;

  v_batch_process := NULLIF(trim(COALESCE(v_batch.process, '')), '');
  v_batch_variety := NULLIF(trim(COALESCE(v_batch.variety, '')), '');
  IF v_batch_process IS NULL OR v_batch_variety IS NULL OR v_source_issue_id IS NULL THEN
    SELECT COALESCE(v_source_issue_id, de.paddy_issued_for_production_id),
           COALESCE(v_batch_process, NULLIF(trim(de.process), '')),
           COALESCE(v_batch_variety, NULLIF(trim(de.variety), ''))
    INTO v_source_issue_id, v_batch_process, v_batch_variety
    FROM public.dried_plant_batch_sources dpbs
    JOIN public.drying_events de ON de.plant_batch_id = dpbs.plant_batch_id
    WHERE dpbs.dried_plant_batch_id = v_batch.id
    ORDER BY (de.paddy_issued_for_production_id IS NULL), de.created_at
    LIMIT 1;
  END IF;

  FOR v_allocation IN
    SELECT aud.id, aud.target_silo_id, aud.quantity, aud.lot_number
    FROM public.active_unload_destinations aud
    WHERE aud.active_unload_batch_id = p_active_batch_id
    ORDER BY aud.created_at, aud.id
  LOOP
    -- What arrives after the deductions and additions entered on the active batch.
    v_net := public.take_transfer_adjustments('dryer_unload', p_active_batch_id, v_allocation.target_silo_id, v_allocation.quantity,
      jsonb_build_object('source_place_id', v_dryer_id, 'dried_plant_batch_id', v_batch.id));
    -- Last check of the room left, after the deductions and additions.
    SELECT * INTO v_place FROM public.storage_places WHERE id = v_allocation.target_silo_id FOR UPDATE;
    IF v_place.capacity IS NOT NULL
       AND COALESCE(v_place.quantity, 0) + v_net > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% has room for only % ton. Lower the quantity or cancel this unload.', v_place.name,
        round(GREATEST(v_place.capacity - COALESCE(v_place.quantity, 0), 0), 3);
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net,
        -- Another load still on its way in, grain still leaving, or a running dryer keeps its status.
        activity_status = CASE
          WHEN COALESCE(loading_qty_qtl, 0) - v_allocation.quantity > 0.0001 THEN 'loading'
          WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading'
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          ELSE 'holding'
        END,
        loaded_at = v_event_at,
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_allocation.quantity),
        loading_process = COALESCE(v_batch_process, loading_process),
        loading_variety = COALESCE(v_batch_variety, loading_variety),
        drying_status = CASE
          WHEN COALESCE(unloading_qty, 0) > 0.0001
            OR (type = 'dryer' AND dryer_operating_status = 'running') THEN drying_status
          ELSE 'holding'
        END
    WHERE id = v_allocation.target_silo_id
    RETURNING * INTO v_target_silo;

    IF v_target_silo.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_allocation.target_silo_id, COALESCE(v_allocation.lot_number, '—'), v_net)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Movement record the Silos and Plant screens read: dried paddy arrived in this silo.
    INSERT INTO public.drying_events (
      dryer_id, paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      paddy_issued_for_production_id, process, variety, plant_batch_id, dried_plant_batch_id
    ) VALUES (
      v_dryer_id, NULL, v_allocation.target_silo_id, v_net, 'unloaded',
      v_event_at, v_event_at, v_source_issue_id, v_batch_process, v_batch_variety,
      v_plant_batch_id, v_batch.id
    );

    -- Into another dryer, a cooker or a boiler: it arrives as a load that machine can start.
    PERFORM public.receive_into_machine(
      v_allocation.target_silo_id, v_net, v_dryer_id, 'dried_plant_batch', v_batch.id, v_event_at
    );
  END LOOP;

  UPDATE public.dried_plant_batches
  SET unloaded_quantity = v_new_unloaded,
      remaining_quantity = v_new_remaining,
      status = CASE WHEN v_new_remaining <= 0 THEN 'completed' ELSE 'active' END,
      transfer_pending_at = NULL,
      transfer_completed_at = v_event_at,
      completed_at = CASE WHEN v_new_remaining <= 0 THEN v_event_at ELSE completed_at END,
      updated_at = v_event_at
  WHERE id = v_batch.id;

  PERFORM public.reconcile_dryer_storage_quantity(v_dryer_id);

  UPDATE public.storage_places AS place
  SET -- Another unload still leaving this dryer, or a load on its way in, keeps its status.
      activity_status = CASE
        WHEN COALESCE(place.unloading_qty, 0) - v_total_allocated > 0.0001 THEN 'unloading'
        WHEN COALESCE(place.loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding'
      END,
      drying_status = CASE
        WHEN COALESCE(place.unloading_qty, 0) - v_total_allocated > 0.0001 THEN 'unloading'
        ELSE 'holding'
      END,
      unloading_qty = GREATEST(0, COALESCE(place.unloading_qty, 0) - v_total_allocated),
      loading_process = CASE WHEN COALESCE(place.quantity, 0) <= 0 THEN NULL ELSE place.loading_process END,
      loading_variety = CASE WHEN COALESCE(place.quantity, 0) <= 0 THEN NULL ELSE place.loading_variety END
  WHERE place.id = v_dryer_id;

  UPDATE public.active_unload_batches
  SET status = 'completed', completed_at = v_event_at, updated_at = v_event_at
  WHERE id = p_active_batch_id;

  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.cancel_unload_batch(p_active_batch_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_active_batch record;
  v_destination record;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Not allowed';
  END IF;

  SELECT * INTO v_active_batch
  FROM public.active_unload_batches
  WHERE id = p_active_batch_id AND status = 'transfer_pending'
  FOR UPDATE;
  IF v_active_batch.id IS NULL THEN
    RAISE EXCEPTION 'Active unload batch not found or already completed';
  END IF;

  FOR v_destination IN
    SELECT target_silo_id, quantity, lot_number
    FROM public.active_unload_destinations
    WHERE active_unload_batch_id = p_active_batch_id
  LOOP
    UPDATE public.storage_places
    SET loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_destination.quantity),
        activity_status = CASE
          WHEN COALESCE(loading_qty_qtl, 0) - v_destination.quantity > 0.0001 THEN activity_status
          WHEN COALESCE(unloading_qty, 0) > 0.0001 THEN 'unloading'
          WHEN type = 'dryer' AND dryer_operating_status = 'running' THEN activity_status
          ELSE 'holding' END
    WHERE id = v_destination.target_silo_id;
    -- The godown details saved for this unload go with it.
    DELETE FROM public.godown_arrival_plans AS plan
    WHERE plan.godown_id = v_destination.target_silo_id
      AND plan.source = 'Dryer unload'
      AND plan.lot_number IS NOT DISTINCT FROM v_destination.lot_number
      AND abs(plan.quantity - v_destination.quantity) < 0.0005;
    PERFORM public.release_storage_location_lock(v_destination.target_silo_id, 'dryer_unload', p_active_batch_id::text);
  END LOOP;
  PERFORM public.release_storage_location_lock(v_active_batch.dryer_id, 'dryer_unload', p_active_batch_id::text);

  UPDATE public.storage_places
  SET unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_active_batch.unload_quantity),
      activity_status = CASE
        WHEN COALESCE(unloading_qty, 0) - v_active_batch.unload_quantity > 0.0001 THEN 'unloading'
        WHEN COALESCE(loading_qty_qtl, 0) > 0.0001 THEN 'loading'
        ELSE 'holding'
      END,
      drying_status = CASE
        WHEN COALESCE(unloading_qty, 0) - v_active_batch.unload_quantity > 0.0001 THEN 'unloading'
        ELSE 'holding'
      END
  WHERE id = v_active_batch.dryer_id;

  UPDATE public.dried_plant_batches
  SET transfer_pending_at = NULL, updated_at = now()
  WHERE id = v_active_batch.dried_plant_batch_id;

  DELETE FROM public.active_unload_destinations WHERE active_unload_batch_id = p_active_batch_id;
  DELETE FROM public.active_unload_batches WHERE id = p_active_batch_id;
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_drying_batch(p_session_id text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_silo_qty numeric;
  v_current_silo_qty numeric;
  v_event record;
  v_event_at timestamptz := now();
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.drying_events de
    LEFT JOIN public.storage_places source_place
      ON source_place.id = de.paddy_silo_id
    LEFT JOIN public.storage_places destination_place
      ON destination_place.id = de.dryer_id
    WHERE de.drying_session_id = p_session_id
      AND de.status = 'issued'
      AND (
        source_place.id IS NULL
        OR source_place.drying_session_id IS DISTINCT FROM p_session_id
        OR source_place.activity_status IS DISTINCT FROM 'unloading'
        OR destination_place.id IS NULL
        OR destination_place.drying_session_id IS DISTINCT FROM p_session_id
        OR destination_place.activity_status IS DISTINCT FROM 'loading'
      )
  ) THEN
    RAISE EXCEPTION 'Drying session % is no longer the current activity for all locations', p_session_id;
  END IF;

  FOR v_event IN
    SELECT DISTINCT de.paddy_silo_id, de.dryer_id, de.qty, de.plant_batch_id
    FROM public.drying_events de
    WHERE de.drying_session_id = p_session_id
      AND de.status = 'issued'
  LOOP
    SELECT sp.quantity
    INTO v_current_silo_qty
    FROM public.storage_places sp
    WHERE sp.id = v_event.paddy_silo_id;

    v_silo_qty := v_event.qty;
    IF v_current_silo_qty < v_silo_qty THEN
      RAISE EXCEPTION 'Paddy silo % does not have enough quantity. Required: %, Available: %',
        v_event.paddy_silo_id, v_silo_qty, v_current_silo_qty;
    END IF;

    UPDATE public.storage_places sp
    SET quantity = sp.quantity - v_silo_qty,
        activity_status = CASE WHEN COALESCE(sp.loading_qty_qtl, 0) > 0.0001 THEN 'loading' ELSE 'holding' END,
        drying_status = 'holding',
        drying_completed_at = v_event_at,
        drying_completed_by = auth.uid(),
        drying_qty = NULL,
        drying_session_id = NULL,
        drying_started_at = NULL,
        drying_started_by = NULL
    WHERE sp.id = v_event.paddy_silo_id
      AND sp.drying_session_id = p_session_id
      AND sp.activity_status = 'unloading';

    UPDATE public.storage_places sp
    SET quantity = sp.quantity + v_silo_qty,
        activity_status = CASE WHEN COALESCE(sp.unloading_qty, 0) > 0.0001 THEN 'unloading' ELSE 'holding' END,
        drying_status = 'holding',
        drying_completed_at = v_event_at,
        drying_completed_by = auth.uid(),
        drying_qty = NULL
    WHERE sp.id = v_event.dryer_id
      AND sp.drying_session_id = p_session_id
      AND sp.activity_status = 'loading';

    INSERT INTO public.storage_activity_events (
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
    ) VALUES
      (
        v_event.paddy_silo_id,
        'unloaded',
        'issue_to_dryer',
        v_event.plant_batch_id,
        v_silo_qty,
        'ton',
        v_event.paddy_silo_id,
        v_event.dryer_id,
        v_event_at,
        auth.uid()
      ),
      (
        v_event.dryer_id,
        'loaded',
        'issue_to_dryer',
        v_event.plant_batch_id,
        v_silo_qty,
        'ton',
        v_event.paddy_silo_id,
        v_event.dryer_id,
        v_event_at,
        auth.uid()
      );

    UPDATE public.drying_events de
    SET status = 'unloaded',
        unloaded_at = v_event_at
    WHERE de.drying_session_id = p_session_id
      AND de.paddy_silo_id = v_event.paddy_silo_id
      AND de.dryer_id = v_event.dryer_id
      AND de.status = 'issued';
  END LOOP;
END;
$function$;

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

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.dryer_id AND type = 'dryer'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Dryer not found'; END IF;

  SELECT pb.* INTO v_plant_batch FROM public.plant_batches AS pb WHERE pb.id = v_holding.plant_batch_id;

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity, allocation.source_issue_id
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
    v_order := v_order + 1;
    SELECT place.quantity INTO v_source_quantity
    FROM public.storage_places AS place
    WHERE place.id = v_allocation.source_silo_id
      AND place.type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) - v_allocation.quantity,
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
      v_allocation.quantity, 'ton', v_allocation.source_silo_id, v_holding.dryer_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    );
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  -- What the machine holds after the deductions and additions entered on the active batch.
  v_net := public.take_transfer_adjustments('issue_to_dryer', v_holding.id, v_holding.dryer_id, v_total_quantity,
    jsonb_build_object('plant_batch_id', v_holding.plant_batch_id));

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
$function$;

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

  IF v_total <= 0 OR v_total > v_batch.remaining_quantity THEN
    RAISE EXCEPTION 'Cooker unload quantity is invalid';
  END IF;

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
    PERFORM 1
    FROM public.storage_places
    WHERE id = v_item.destination_silo_id
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo')
      AND id <> v_operation.cooker_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Invalid Cooker unload destination';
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
    SET activity_status = 'loading',
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_item.quantity,
        loading_process = COALESCE(v_operation.process, loading_process),
        loading_variety = COALESCE(v_operation.source_variety, loading_variety),
        loaded_at = v_event_at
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
$function$;


-- Start one or more Dryer unloads together with the godown details they need: all of it
-- is saved, or none of it.
CREATE OR REPLACE FUNCTION public.start_dryer_unloads(p_batches jsonb, p_godown_plans jsonb DEFAULT NULL::jsonb)
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_item jsonb;
  v_plan jsonb;
  v_ids text[] := ARRAY[]::text[];
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can do this';
  END IF;
  IF jsonb_typeof(p_batches) IS DISTINCT FROM 'array' OR jsonb_array_length(p_batches) = 0 THEN
    RAISE EXCEPTION 'Choose a dryer batch to unload';
  END IF;
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_batches) LOOP
    v_ids := v_ids || public.start_unload_batch(
      (v_item->>'dried_batch_id')::uuid,
      NULLIF(v_item->>'unload_quantity', '')::numeric,
      v_item->'allocations'
    );
  END LOOP;
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'paddy')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, 0),
        NULLIF(v_plan->>'paddy_batch_id', '')::uuid,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Dryer unload')
      );
    END LOOP;
  END IF;
  RETURN v_ids;
END;
$function$;

-- Start a Cooker or Boiler unload together with the godown details it needs.
CREATE OR REPLACE FUNCTION public.start_cooker_unload(p_cooker_operation_id uuid, p_allocations jsonb, p_godown_plans jsonb DEFAULT NULL::jsonb)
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
  PERFORM public.start_unload_cooker(p_cooker_operation_id, p_allocations);
  IF p_godown_plans IS NOT NULL AND jsonb_typeof(p_godown_plans) = 'array' THEN
    FOR v_plan IN SELECT value FROM jsonb_array_elements(p_godown_plans) LOOP
      PERFORM public.plan_godown_arrival(
        (v_plan->>'godown_id')::uuid,
        v_plan->>'lot_number',
        COALESCE(NULLIF(v_plan->>'product', ''), 'paddy')::public.product_type,
        v_plan->>'variety',
        COALESCE(NULLIF(v_plan->>'quantity', '')::numeric, 0),
        NULLIF(v_plan->>'paddy_batch_id', '')::uuid,
        COALESCE(NULLIF(v_plan->>'source', ''), 'Cooker unload')
      );
    END LOOP;
  END IF;
  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.start_dryer_unloads(jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_dryer_unloads(jsonb, jsonb) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.start_cooker_unload(uuid, jsonb, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_cooker_unload(uuid, jsonb, jsonb) TO authenticated, service_role;


-- ===== 50_godown_plans_with_move_and_mill.sql =====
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

-- ===== 51_mill_settings_owner_can_create.sql =====
GRANT INSERT ON public.mill_settings TO authenticated;

DROP POLICY IF EXISTS ms_insert_owner ON public.mill_settings;
CREATE POLICY ms_insert_owner ON public.mill_settings
  FOR INSERT TO authenticated
  WITH CHECK (public.is_owner((SELECT auth.uid())));
