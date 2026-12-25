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
