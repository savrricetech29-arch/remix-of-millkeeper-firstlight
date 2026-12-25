
-- ===== 36_transfer_adjustments.sql =====

-- Deductions and additions on every transfer: reasons per kind of place (Settings), the
-- entries made on an active batch, and the quantity that arrives after them.

CREATE TABLE public.adjustment_reasons (
  source_type text NOT NULL,
  direction text NOT NULL CHECK (direction IN ('deduct', 'add')),
  reasons text[] NOT NULL DEFAULT '{}',
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (source_type, direction)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.adjustment_reasons TO authenticated;
GRANT ALL ON public.adjustment_reasons TO service_role;
ALTER TABLE public.adjustment_reasons ENABLE ROW LEVEL SECURITY;
CREATE POLICY adjustment_reasons_read_staff ON public.adjustment_reasons FOR SELECT TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))));
CREATE POLICY adjustment_reasons_insert_settings_tab ON public.adjustment_reasons FOR INSERT TO authenticated
  WITH CHECK (EXISTS (SELECT 1 FROM public.user_tab_permissions p WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'));
CREATE POLICY adjustment_reasons_update_settings_tab ON public.adjustment_reasons FOR UPDATE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.user_tab_permissions p WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'))
  WITH CHECK (EXISTS (SELECT 1 FROM public.user_tab_permissions p WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'));
CREATE POLICY adjustment_reasons_delete_settings_tab ON public.adjustment_reasons FOR DELETE TO authenticated
  USING (EXISTS (SELECT 1 FROM public.user_tab_permissions p WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'));

CREATE TABLE public.transfer_adjustments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workflow_type text NOT NULL CHECK (workflow_type IN (
    'issue_to_production', 'issue_to_dryer', 'issue_to_cooker', 'dryer_unload', 'cooker_unload', 'mill', 'storage_transfer')),
  workflow_id uuid NOT NULL,
  destination_place_id uuid NOT NULL,
  source_place_id uuid,
  direction text NOT NULL CHECK (direction IN ('deduct', 'add')),
  reason text NOT NULL CHECK (length(trim(reason)) > 0),
  quantity numeric(12,3) NOT NULL CHECK (quantity > 0),
  base_quantity numeric(12,3),
  received_quantity numeric(12,3),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'applied')),
  plant_batch_id uuid,
  dried_plant_batch_id uuid,
  cooked_plant_batch_id uuid,
  cooker_operation_id uuid,
  mill_transfer_id uuid,
  paddy_issued_for_production_id uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  applied_at timestamptz
);
CREATE INDEX transfer_adjustments_workflow_idx ON public.transfer_adjustments (workflow_type, workflow_id, destination_place_id);
CREATE INDEX transfer_adjustments_plant_batch_idx ON public.transfer_adjustments (plant_batch_id);
CREATE INDEX transfer_adjustments_dried_batch_idx ON public.transfer_adjustments (dried_plant_batch_id);
CREATE INDEX transfer_adjustments_cooker_operation_idx ON public.transfer_adjustments (cooker_operation_id);
CREATE INDEX transfer_adjustments_mill_transfer_idx ON public.transfer_adjustments (mill_transfer_id);
CREATE INDEX transfer_adjustments_issue_idx ON public.transfer_adjustments (paddy_issued_for_production_id);
GRANT SELECT ON public.transfer_adjustments TO authenticated;
GRANT ALL ON public.transfer_adjustments TO service_role;
ALTER TABLE public.transfer_adjustments ENABLE ROW LEVEL SECURITY;
CREATE POLICY transfer_adjustments_read_staff ON public.transfer_adjustments FOR SELECT TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))));

-- The operator's entries for one active transfer, kept until the transfer is completed.
CREATE FUNCTION public.save_transfer_adjustments(p_workflow text, p_workflow_id uuid, p_rows jsonb)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v_row jsonb;
  v_count integer := 0;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can record deductions and additions';
  END IF;
  IF p_workflow_id IS NULL THEN
    RAISE EXCEPTION 'The transfer is missing';
  END IF;
  DELETE FROM public.transfer_adjustments
  WHERE workflow_type = p_workflow AND workflow_id = p_workflow_id AND status = 'draft';
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' THEN
    RETURN 0;
  END IF;
  FOR v_row IN SELECT value FROM jsonb_array_elements(p_rows)
  LOOP
    CONTINUE WHEN COALESCE(NULLIF(v_row->>'quantity', '')::numeric, 0) <= 0;
    IF NULLIF(trim(COALESCE(v_row->>'reason', '')), '') IS NULL THEN
      RAISE EXCEPTION 'Every deduction and addition needs a reason';
    END IF;
    INSERT INTO public.transfer_adjustments(
      workflow_type, workflow_id, destination_place_id, direction, reason, quantity, created_by
    ) VALUES (
      p_workflow, p_workflow_id, NULLIF(v_row->>'destination_id', '')::uuid,
      CASE WHEN v_row->>'direction' = 'add' THEN 'add' ELSE 'deduct' END,
      trim(v_row->>'reason'), round(NULLIF(v_row->>'quantity', '')::numeric, 3), auth.uid()
    );
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$function$;
REVOKE ALL ON FUNCTION public.save_transfer_adjustments(text, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_transfer_adjustments(text, uuid, jsonb) TO authenticated;

-- What arrives in one destination once its saved deductions and additions are applied.
CREATE FUNCTION public.take_transfer_adjustments(
  p_workflow text, p_workflow_id uuid, p_destination uuid, p_quantity numeric, p_links jsonb DEFAULT '{}'::jsonb
) RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $function$
DECLARE
  v_delta numeric;
  v_net numeric;
BEGIN
  IF p_workflow_id IS NULL OR p_destination IS NULL THEN
    RETURN p_quantity;
  END IF;
  SELECT COALESCE(SUM(CASE WHEN direction = 'add' THEN quantity ELSE -quantity END), 0) INTO v_delta
  FROM public.transfer_adjustments
  WHERE workflow_type = p_workflow AND workflow_id = p_workflow_id
    AND destination_place_id = p_destination AND status = 'draft';
  v_net := round(COALESCE(p_quantity, 0) + v_delta, 3);
  IF v_delta <> 0 AND v_net <= 0 THEN
    RAISE EXCEPTION 'The deductions cannot take away everything that was moved';
  END IF;
  UPDATE public.transfer_adjustments
  SET status = 'applied', applied_at = now(), base_quantity = p_quantity, received_quantity = v_net,
      source_place_id = NULLIF(p_links->>'source_place_id', '')::uuid,
      plant_batch_id = NULLIF(p_links->>'plant_batch_id', '')::uuid,
      dried_plant_batch_id = NULLIF(p_links->>'dried_plant_batch_id', '')::uuid,
      cooked_plant_batch_id = NULLIF(p_links->>'cooked_plant_batch_id', '')::uuid,
      cooker_operation_id = NULLIF(p_links->>'cooker_operation_id', '')::uuid,
      mill_transfer_id = NULLIF(p_links->>'mill_transfer_id', '')::uuid,
      paddy_issued_for_production_id = NULLIF(p_links->>'paddy_issued_for_production_id', '')::uuid
  WHERE workflow_type = p_workflow AND workflow_id = p_workflow_id
    AND destination_place_id = p_destination AND status = 'draft';
  RETURN v_net;
END;
$function$;
REVOKE ALL ON FUNCTION public.take_transfer_adjustments(text, uuid, uuid, numeric, jsonb) FROM PUBLIC, anon, authenticated;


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
BEGIN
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
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_net,
        activity_status = 'holding',
        loaded_at = v_event_at,
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_allocation.quantity),
        loading_process = COALESCE(v_batch_process, loading_process),
        loading_variety = COALESCE(v_batch_variety, loading_variety),
        drying_status = 'holding'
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
  SET activity_status = 'holding',
      drying_status = 'holding',
      unloading_qty = GREATEST(0, COALESCE(place.unloading_qty, 0) - v_total_allocated),
      loading_process = CASE WHEN COALESCE(place.quantity, 0) <= 0 THEN NULL ELSE place.loading_process END,
      loading_variety = CASE WHEN COALESCE(place.quantity, 0) <= 0 THEN NULL ELSE place.loading_variety END
  WHERE place.id = v_dryer_id;

  UPDATE public.active_unload_batches
  SET status = 'completed', completed_at = v_event_at, updated_at = v_event_at
  WHERE id = p_active_batch_id;

  RETURN true;
END;
$function$

;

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
$function$

;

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
    IF v_place.capacity IS NOT NULL AND COALESCE(v_place.quantity, 0) + v_qty > v_place.capacity + 0.0001 THEN
      RAISE EXCEPTION '% does not have enough room left', v_place.name;
    END IF;

    -- What arrives after the deductions and additions entered for this place.
    v_net := public.take_transfer_adjustments('mill', p_mill_transfer_id, v_place.id, v_qty,
      jsonb_build_object('source_place_id', v_transfer.source_silo_id, 'mill_transfer_id', p_mill_transfer_id));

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
      v_place.id, 'loaded', 'issue_to_mill', p_mill_transfer_id, v_net, 'qtl',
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
    v_transfer.source_silo_id, 'unloaded', 'issue_to_mill', p_mill_transfer_id, v_transfer.quantity, 'qtl',
    v_transfer.source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name', 'Mill', 'batch_name', v_transfer.batch_number,
      'variety', v_transfer.variety, 'process', v_transfer.process), auth.uid()
  );
  RETURN true;
END;
$function$

;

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
BEGIN
  SELECT sp.loading_issue_id, sp.loading_qty_qtl, sp.type, sp.loading_process, sp.loading_variety
  INTO v_issue_id, v_qty_qtl, v_type, v_process, v_variety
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
        ), 0) + CASE WHEN v_machine THEN 0 ELSE v_qty_qtl END,
        loading_qty_qtl = NULL,
        loading_issue_id = NULL,
        loading_batti_id = NULL,
        loading_process = NULL,
        loading_variety = NULL,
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
    -- A dryer, cooker or boiler does not store the paddy: it arrives as a load that the
    -- machine can start in Plant, like an unload from another machine.
    UPDATE public.storage_places SET activity_status = NULL WHERE id = silo_id;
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
  v_order integer := 0;
BEGIN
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
      v_allocation.quantity, 'qtl', v_allocation.source_silo_id, v_holding.dryer_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    ),
    (
      v_holding.dryer_id, 'loaded', 'issue_to_dryer', v_holding.id,
      v_allocation.quantity, 'qtl', v_allocation.source_silo_id, v_holding.dryer_id, v_event_at,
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
BEGIN
  SELECT holding.* INTO v_holding
  FROM public.cooker_holding_entries AS holding
  WHERE holding.id = p_holding_entry_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker holding entry not found or already completed';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.cooker_id AND type IN ('cooker', 'boiler')
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker not found'; END IF;

  SELECT pb.* INTO v_plant_batch FROM public.plant_batches AS pb WHERE pb.id = v_holding.plant_batch_id;

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity, allocation.source_issue_id
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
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
      v_allocation.quantity, 'qtl', v_allocation.source_silo_id, v_holding.cooker_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    ),
    (
      v_holding.cooker_id, 'loaded', 'cooker_load', v_holding.id,
      v_allocation.quantity, 'qtl', v_allocation.source_silo_id, v_holding.cooker_id, v_event_at,
      jsonb_build_object('plant_batch_id', v_holding.plant_batch_id, 'holding_entry_id', v_holding.id,
        'process', v_plant_batch.process, 'variety', v_plant_batch.variety, 'lifecycle_version', 'clean_v1'),
      auth.uid(), v_holding.plant_batch_id
    );
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  -- What the machine holds after the deductions and additions entered on the active batch.
  v_net := public.take_transfer_adjustments('issue_to_cooker', v_holding.id, v_holding.cooker_id, v_total_quantity,
    jsonb_build_object('plant_batch_id', v_holding.plant_batch_id));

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

DROP FUNCTION public.move_stock_between_storage(uuid, uuid, jsonb, text);
CREATE OR REPLACE FUNCTION public.move_stock_between_storage(p_source_id uuid, p_destination_id uuid, p_lots jsonb, p_remarks text DEFAULT NULL::text, p_adjustments jsonb DEFAULT NULL::jsonb)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_kinds text[] := ARRAY['paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo'];
  v_source public.storage_places;
  v_destination public.storage_places;
  v_source_qty numeric;
  v_lot jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_event_at timestamptz := now();
  v_event_id uuid;
  v_delta numeric := 0;
  v_net numeric;
  v_arrived numeric;
  v_first jsonb;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can move stock';
  END IF;
  IF p_source_id IS NULL OR p_destination_id IS NULL OR p_source_id = p_destination_id THEN
    RAISE EXCEPTION 'Choose two different containers';
  END IF;
  IF jsonb_typeof(p_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lots) = 0 THEN
    RAISE EXCEPTION 'Nothing to move';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id IN (p_source_id, p_destination_id)
  ORDER BY id
  FOR UPDATE;
  SELECT * INTO v_source FROM public.storage_places WHERE id = p_source_id;
  SELECT * INTO v_destination FROM public.storage_places WHERE id = p_destination_id;
  IF v_source.id IS NULL OR NOT (v_source.type = ANY (v_kinds)) THEN
    RAISE EXCEPTION 'This container cannot be moved out of directly';
  END IF;
  IF v_destination.id IS NULL OR NOT (v_destination.type = ANY (v_kinds)) THEN
    RAISE EXCEPTION 'This container cannot be moved into directly';
  END IF;
  PERFORM public.assert_storage_locations_available(ARRAY[p_source_id, p_destination_id]);

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total
  FROM jsonb_array_elements(p_lots) AS lot;
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;

  v_source_qty := COALESCE(v_source.quantity, (
    SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = p_source_id
  ), 0);
  IF v_total > v_source_qty + 0.0001 THEN
    RAISE EXCEPTION 'Only % is in % to move', v_source_qty, v_source.name;
  END IF;
  -- Deductions and additions entered for this move: the source gives up what was sent, the
  -- destination receives what is left after them.
  IF jsonb_typeof(p_adjustments) = 'array' THEN
    SELECT COALESCE(SUM(CASE WHEN entry->>'direction' = 'add' THEN 1 ELSE -1 END
      * GREATEST(COALESCE(NULLIF(entry->>'quantity', '')::numeric, 0), 0)), 0)
    INTO v_delta FROM jsonb_array_elements(p_adjustments) AS entry;
  END IF;
  v_net := round(v_total + v_delta, 3);
  IF v_net <= 0 THEN
    RAISE EXCEPTION 'The deductions cannot take away everything that was moved';
  END IF;
  IF v_destination.capacity IS NOT NULL
     AND COALESCE(v_destination.quantity, 0) + v_net > v_destination.capacity + 0.0001 THEN
    RAISE EXCEPTION '% does not have enough room left', v_destination.name;
  END IF;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(p_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;

    v_first := COALESCE(v_first, v_lot);
    v_arrived := v_qty;
    IF v_delta = 0 THEN
      -- Movement record the Silos and Plant screens read: left the source, arrived in the destination.
      INSERT INTO public.drying_events(
        paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
        process, variety, process_done, issued_group_key,
        plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
        rice_stage
      ) VALUES (
        p_source_id, p_destination_id, v_qty, 'unloaded', v_event_at, v_event_at,
        NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'process_done', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'batch_name', '')), ''),
        NULLIF(v_lot->>'plant_batch_id', '')::uuid,
        NULLIF(v_lot->>'dried_plant_batch_id', '')::uuid,
        NULLIF(v_lot->>'cooked_plant_batch_id', '')::uuid,
        (SELECT issue.id FROM public.paddy_issued_for_production AS issue
          WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid),
        CASE WHEN v_lot->>'rice_stage' IN ('finished', 'unpolished') THEN v_lot->>'rice_stage' END
      )
      RETURNING id INTO v_event_id;

    ELSE
      -- With a deduction or addition the two sides differ: one record for what left, one for what arrived.
      v_arrived := round(v_qty * v_net / v_total, 3);
      INSERT INTO public.drying_events(
        paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
        process, variety, process_done, issued_group_key,
        plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
        rice_stage
      ) VALUES (
        p_source_id, NULL, v_qty, 'unloaded', v_event_at, v_event_at,
        NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'process_done', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'batch_name', '')), ''),
        NULLIF(v_lot->>'plant_batch_id', '')::uuid,
        NULLIF(v_lot->>'dried_plant_batch_id', '')::uuid,
        NULLIF(v_lot->>'cooked_plant_batch_id', '')::uuid,
        (SELECT issue.id FROM public.paddy_issued_for_production AS issue
          WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid),
        CASE WHEN v_lot->>'rice_stage' IN ('finished', 'unpolished') THEN v_lot->>'rice_stage' END
      );
      INSERT INTO public.drying_events(
        paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
        process, variety, process_done, issued_group_key,
        plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
        rice_stage
      ) VALUES (
        NULL, p_destination_id, v_arrived, 'unloaded', v_event_at, v_event_at,
        NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'process_done', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'batch_name', '')), ''),
        NULLIF(v_lot->>'plant_batch_id', '')::uuid,
        NULLIF(v_lot->>'dried_plant_batch_id', '')::uuid,
        NULLIF(v_lot->>'cooked_plant_batch_id', '')::uuid,
        (SELECT issue.id FROM public.paddy_issued_for_production AS issue
          WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid),
        CASE WHEN v_lot->>'rice_stage' IN ('finished', 'unpolished') THEN v_lot->>'rice_stage' END
      )
      RETURNING id INTO v_event_id;
    END IF;

    IF v_destination.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (p_destination_id, COALESCE(NULLIF(trim(COALESCE(v_lot->>'lot_number', '')), ''), '—'), v_arrived)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;
  END LOOP;

  IF v_source.type IN ('godown', 'godown_silos') THEN
    PERFORM public.take_from_godown_lots(p_source_id, v_total);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - v_total),
      loading_process = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_variety END,
      remarks = COALESCE(NULLIF(trim(COALESCE(p_remarks, '')), ''), remarks)
  WHERE id = p_source_id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_net,
      loaded_at = v_event_at
  WHERE id = p_destination_id;

  IF v_delta <> 0 OR (jsonb_typeof(p_adjustments) = 'array' AND jsonb_array_length(p_adjustments) > 0) THEN
    INSERT INTO public.transfer_adjustments(
      workflow_type, workflow_id, destination_place_id, source_place_id, direction, reason, quantity,
      base_quantity, received_quantity, status, applied_at, created_by,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id
    )
    SELECT 'storage_transfer', v_event_id, p_destination_id, p_source_id,
      CASE WHEN entry->>'direction' = 'add' THEN 'add' ELSE 'deduct' END,
      COALESCE(NULLIF(trim(COALESCE(entry->>'reason', '')), ''), 'Other'),
      round(NULLIF(entry->>'quantity', '')::numeric, 3), v_total, v_net, 'applied', v_event_at, auth.uid(),
      NULLIF(v_first->>'plant_batch_id', '')::uuid, NULLIF(v_first->>'dried_plant_batch_id', '')::uuid,
      NULLIF(v_first->>'cooked_plant_batch_id', '')::uuid, NULLIF(v_first->>'paddy_issued_for_production_id', '')::uuid
    FROM jsonb_array_elements(p_adjustments) AS entry
    WHERE COALESCE(NULLIF(entry->>'quantity', '')::numeric, 0) > 0;
  END IF;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES
  (p_source_id, 'unloaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid()),
  (p_destination_id, 'loaded', 'storage_transfer', v_event_id, v_net, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid());

  RETURN v_total;
END;
$function$

;
REVOKE ALL ON FUNCTION public.move_stock_between_storage(uuid, uuid, jsonb, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.move_stock_between_storage(uuid, uuid, jsonb, text, jsonb) TO authenticated;

CREATE OR REPLACE FUNCTION public.batch_history_stages(p_batch_id uuid, p_depth integer DEFAULT 0)
 RETURNS SETOF jsonb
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
  IF p_batch_id IS NULL OR p_depth > 8 THEN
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

    RETURN NEXT jsonb_build_object(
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

      RETURN NEXT jsonb_build_object(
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

  FOREACH v_source IN ARRAY v_sources
  LOOP
    CONTINUE WHEN v_source IS NULL OR v_source = p_batch_id;
    RETURN QUERY SELECT s FROM public.batch_history_stages(v_source, p_depth + 1) AS s;
  END LOOP;
END;
$function$

;


-- ===== rebuilt/02_after_transfers.sql =====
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


-- ===== rebuilt/03_issue_to_unload_number.sql =====
CREATE SEQUENCE IF NOT EXISTS public.issue_to_unload_seq;
GRANT USAGE, SELECT ON SEQUENCE public.issue_to_unload_seq TO authenticated, service_role;

ALTER TABLE public.paddy_intakes
  ADD COLUMN IF NOT EXISTS issue_number bigint NOT NULL DEFAULT nextval('public.issue_to_unload_seq');

CREATE UNIQUE INDEX IF NOT EXISTS paddy_intakes_issue_number_key ON public.paddy_intakes (issue_number);

-- Reserves the next Issue to Unload number for a New Paddy Intake box; a number is never handed out twice.
CREATE OR REPLACE FUNCTION public.next_issue_to_unload_number()
RETURNS bigint
LANGUAGE sql
SET search_path TO 'public'
AS $$
  SELECT nextval('public.issue_to_unload_seq')
$$;
REVOKE ALL ON FUNCTION public.next_issue_to_unload_number() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.next_issue_to_unload_number() TO authenticated, service_role;
-- Tells a New Paddy Intake box which Issue to Unload number comes next, without using it up.
CREATE OR REPLACE FUNCTION public.peek_issue_to_unload_number()
RETURNS bigint
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT CASE WHEN is_called THEN last_value + 1 ELSE last_value END FROM public.issue_to_unload_seq
$$;
REVOKE ALL ON FUNCTION public.peek_issue_to_unload_number() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.peek_issue_to_unload_number() TO authenticated, service_role;

-- A truck saved with the number its box showed moves the counter past that number.
CREATE OR REPLACE FUNCTION public.advance_issue_to_unload_seq()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_last bigint;
  v_called boolean;
BEGIN
  SELECT last_value, is_called INTO v_last, v_called FROM public.issue_to_unload_seq;
  IF NEW.issue_number IS NOT NULL AND (NOT v_called OR NEW.issue_number > v_last) THEN
    PERFORM setval('public.issue_to_unload_seq', NEW.issue_number, true);
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.advance_issue_to_unload_seq() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS paddy_intakes_advance_issue_number ON public.paddy_intakes;
CREATE TRIGGER paddy_intakes_advance_issue_number
  AFTER INSERT ON public.paddy_intakes
  FOR EACH ROW EXECUTE FUNCTION public.advance_issue_to_unload_seq();

COMMENT ON FUNCTION public.next_issue_to_unload_number() IS 'DEPRECATED: replaced by peek_issue_to_unload_number; numbers are used up only when a truck is issued';

-- Numbers handed to boxes that were never issued are given back.
SELECT setval('public.issue_to_unload_seq', GREATEST((SELECT COALESCE(MAX(issue_number), 0) FROM public.paddy_intakes), 1), (SELECT COUNT(*) > 0 FROM public.paddy_intakes));

-- ===== ../../security/staff_only_access.sql =====
-- Shared mill records are for staff (accounts the Owner gave a role), not for every signed-in account.
ALTER POLICY active_unload_batches_auth_read ON public.active_unload_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY active_unload_batches_auth_write ON public.active_unload_batches USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY active_unload_destinations_auth_read ON public.active_unload_destinations USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY active_unload_destinations_auth_write ON public.active_unload_destinations USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY analysis_records_insert_auth ON public.analysis_records WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY analysis_records_select_auth ON public.analysis_records USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY analysis_records_update_auth ON public.analysis_records USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY batch_audit_log_read_all ON public.batch_audit_log USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY batch_audit_log_write_all ON public.batch_audit_log USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY collections_read_all ON public.collections USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY collections_write_all ON public.collections USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooked_plant_batch_sources_auth_read ON public.cooked_plant_batch_sources USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooked_batches_auth_read ON public.cooked_plant_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_analysis_auth_insert ON public.cooker_analysis_records WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_analysis_auth_read ON public.cooker_analysis_records USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_holding_entries_auth_all ON public.cooker_holding_entries USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_operation_destinations_auth_read ON public.cooker_operation_destinations USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_operation_sources_auth_read ON public.cooker_operation_sources USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_operations_auth_read ON public.cooker_operations USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_plant_batches_auth_read ON public.cooker_plant_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_runs_auth_read ON public.cooker_runs USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_unload_batches_auth_read ON public.cooker_unload_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY cooker_unload_destinations_auth_read ON public.cooker_unload_destinations USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY customers_read_all ON public.customers USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY customers_write_all ON public.customers USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dried_plant_batch_sources_auth_read ON public.dried_plant_batch_sources USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dried_plant_batch_sources_auth_write ON public.dried_plant_batch_sources USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dried_plant_batches_auth_read ON public.dried_plant_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dried_plant_batches_auth_write ON public.dried_plant_batches USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dryer_holding_entries_auth_all ON public.dryer_holding_entries USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dryer_runs_auth_read ON public.dryer_runs USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dryer_runs_auth_write ON public.dryer_runs USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY dryer_source_allocations_auth_all ON public.dryer_source_allocations USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY drying_events_auth_read ON public.drying_events USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY drying_events_auth_write ON public.drying_events USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY expenses_read_all ON public.expenses USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY expenses_write_all ON public.expenses USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY "Allow authenticated users to manage godown lot inventory" ON public.godown_lot_inventory USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY "Allow authenticated users to view godown lot inventory" ON public.godown_lot_inventory USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY godown_lots_auth_all ON public.godown_lots USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY govt_agencies_read_all ON public.govt_agencies USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY govt_agencies_write_all ON public.govt_agencies USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY govt_obligations_read_all ON public.govt_obligations USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY govt_obligations_write_all ON public.govt_obligations USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY holding_movements_auth_all ON public.holding_movements USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY holdings_auth_all ON public.holdings USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY input_batch_timeline_auth_all ON public.input_batch_timeline USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY interest_calculations_auth_all ON public.interest_calculations USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY inventory_read_all ON public.inventory USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY inventory_write_all ON public.inventory USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY loans_auth_all ON public.loans USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY mill_analysis_auth_read ON public.mill_analysis_records USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY ms_read_all ON public.mill_settings USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY mill_transfers_auth_read ON public.mill_transfers USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY paddy_batches_read_all ON public.paddy_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY paddy_batches_write_all ON public.paddy_batches USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY paddy_intakes_read_all ON public.paddy_intakes USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY paddy_intakes_write_all ON public.paddy_intakes USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY issued_paddy_create ON public.paddy_issued_for_production WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY issued_paddy_delete ON public.paddy_issued_for_production USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY issued_paddy_read ON public.paddy_issued_for_production USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY issued_paddy_update ON public.paddy_issued_for_production USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY paddy_issue_delete_actions_auth_all ON public.paddy_issued_for_production_delete_actions USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY ppi_read_write ON public.paddy_production_issues USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY parties_auth_all ON public.parties USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY pending_issue_activity_authenticated_access ON public.pending_issue_activity_states USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY plant_batch_source_allocations_auth_all ON public.plant_batch_source_allocations USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY plant_batches_delete_auth ON public.plant_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY plant_batches_insert_auth ON public.plant_batches WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY plant_batches_select_auth ON public.plant_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY plant_batches_update_auth ON public.plant_batches USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_batch_destinations_read_all ON public.polishing_batch_destinations USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_batch_destinations_write_all ON public.polishing_batch_destinations USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_batch_polishers_read_all ON public.polishing_batch_polishers USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_batch_polishers_write_all ON public.polishing_batch_polishers USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_batches_read_all ON public.polishing_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_batches_write_all ON public.polishing_batches USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_runs_read_all ON public.polishing_runs USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY polishing_runs_write_all ON public.polishing_runs USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY process_cycle_history_auth_read ON public.process_cycle_history USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY procurements_read_all ON public.procurements USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY procurements_write_all ON public.procurements USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY production_runs_read_all ON public.production_runs USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY production_runs_write_all ON public.production_runs USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY p_sel ON public.profiles USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY "Allow authenticated delete on rice_batches" ON public.rice_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY "Allow authenticated insert on rice_batches" ON public.rice_batches WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY "Allow authenticated select on rice_batches" ON public.rice_batches USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY "Allow authenticated update on rice_batches" ON public.rice_batches USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY rice_sales_read_all ON public.rice_sales USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY rice_sales_write_all ON public.rice_sales USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY sales_read_all ON public.sales USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY sales_write_all ON public.sales USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY storage_activity_events_auth_read ON public.storage_activity_events USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY storage_location_locks_auth_read ON public.storage_location_locks USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY storage_places_read_all ON public.storage_places USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY storage_places_write_all ON public.storage_places USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY supplier_payments_read_all ON public.supplier_payments USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY supplier_payments_write_all ON public.supplier_payments USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY suppliers_read_all ON public.suppliers USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY suppliers_write_all ON public.suppliers USING ((SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY audit_log_select_policy ON public.transaction_audit_log USING ((SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY ur_sel ON public.user_roles USING ((SELECT public.is_staff((SELECT auth.uid()))));

-- The server role is not subject to these rules, so its always-true rules did nothing.
DROP POLICY IF EXISTS p_ins_service ON public.profiles;
DROP POLICY IF EXISTS ur_ins_service ON public.user_roles;

-- Analysis can be deleted only by the staff member who recorded it.
ALTER POLICY analysis_records_delete_auth ON public.analysis_records
  USING (created_by = (SELECT auth.uid()) AND (SELECT public.is_staff((SELECT auth.uid()))));

-- Godown photos and payment proofs: staff only.
ALTER POLICY godown_photos_auth_read ON storage.objects USING (bucket_id = 'godown-photos' AND (SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY godown_photos_auth_insert ON storage.objects WITH CHECK (bucket_id = 'godown-photos' AND (SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY godown_photos_auth_update ON storage.objects USING (bucket_id = 'godown-photos' AND (SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK (bucket_id = 'godown-photos' AND (SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY godown_photos_auth_delete ON storage.objects USING (bucket_id = 'godown-photos' AND (SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY payment_proofs_auth_read ON storage.objects USING (bucket_id = 'payment-proofs' AND (SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY payment_proofs_auth_insert ON storage.objects WITH CHECK (bucket_id = 'payment-proofs' AND (SELECT public.is_staff((SELECT auth.uid()))));
ALTER POLICY payment_proofs_auth_update ON storage.objects USING (bucket_id = 'payment-proofs' AND (SELECT public.is_staff((SELECT auth.uid())))) WITH CHECK (bucket_id = 'payment-proofs' AND (SELECT public.is_staff((SELECT auth.uid()))));

-- Erasing all data and exporting the full backup are run by the server only, after it has confirmed the Owner.
REVOKE EXECUTE ON FUNCTION public.master_reset() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.export_master_reset_backup() FROM PUBLIC, anon, authenticated;


-- ===== 37_issue_to_production_loads_machines.sql =====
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
BEGIN
  SELECT sp.loading_issue_id, sp.loading_qty_qtl, sp.type, sp.loading_process, sp.loading_variety
  INTO v_issue_id, v_qty_qtl, v_type, v_process, v_variety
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


-- ===== 38_direct_to_plant_follows_issue_to_production.sql =====
-- Direct to Plant unloading follows Issue to Production: any allowed place, several places
-- in fill order, deductions and additions per place, and a dryer, cooker or boiler receives
-- the paddy as a load it can start.

ALTER TABLE public.paddy_intakes ADD COLUMN IF NOT EXISTS unload_destinations jsonb;
COMMENT ON COLUMN public.paddy_intakes.unload_destinations IS
  'Direct to Plant: the places chosen at Start Unloading, in fill order, as [{place_id, quantity}] with the quantity reserved in each.';

ALTER TABLE public.transfer_adjustments DROP CONSTRAINT IF EXISTS transfer_adjustments_workflow_type_check;
ALTER TABLE public.transfer_adjustments ADD CONSTRAINT transfer_adjustments_workflow_type_check
  CHECK (workflow_type = ANY (ARRAY['issue_to_production', 'issue_to_dryer', 'issue_to_cooker', 'dryer_unload',
    'cooker_unload', 'mill', 'storage_transfer', 'direct_to_plant']));

-- Start Unloading for a Direct to Plant truck: the gross weight is reserved across the chosen
-- places in the order they were picked, each filled up to its free capacity.
CREATE OR REPLACE FUNCTION public.start_direct_to_plant_unload(
  p_intake_id uuid, p_place_ids uuid[], p_batti_id uuid DEFAULT NULL, p_process text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_intake public.paddy_intakes%ROWTYPE;
  v_batch public.paddy_batches%ROWTYPE;
  v_place public.storage_places%ROWTYPE;
  v_process text := NULLIF(lower(trim(COALESCE(p_process, ''))), '');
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
    IF lower(COALESCE(v_place.activity_status, '')) IN ('loading', 'unloading') THEN
      RAISE EXCEPTION '% is being loaded or unloaded right now', v_place.name;
    END IF;
    v_free := CASE WHEN v_place.capacity IS NULL THEN v_left
      ELSE GREATEST(0, v_place.capacity - COALESCE(v_place.quantity, 0)) END;
    v_take := round(LEAST(v_left, v_free), 3);
    CONTINUE WHEN v_take <= 0;
    UPDATE public.storage_places
    SET activity_status = 'loading', loading_started_at = now(), loading_started_by = auth.uid(),
        loading_issue_id = NULL, loading_qty_qtl = v_take, loading_batti_id = p_batti_id,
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
REVOKE ALL ON FUNCTION public.start_direct_to_plant_unload(uuid, uuid[], uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_direct_to_plant_unload(uuid, uuid[], uuid, text) TO authenticated;

-- What arrives in one place when a Direct to Plant unload is completed. A paddy silo keeps
-- its issued-to-production record, a dryer, cooker or boiler gets a load it can start, and any
-- other kind gets an arrival in the movement record, exactly as a load from Issue to Production.
CREATE OR REPLACE FUNCTION public.land_intake_in_place(
  p_place_id uuid, p_issue_id uuid, p_batch_id uuid, p_qty numeric, p_process text, p_variety text, p_lot text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_type text;
  v_machine boolean;
  v_qty numeric := GREATEST(0, COALESCE(p_qty, 0));
  v_process text := NULLIF(trim(COALESCE(p_process, '')), '');
  v_variety text := NULLIF(trim(COALESCE(p_variety, '')), '');
  v_plant_batch_id uuid;
BEGIN
  SELECT sp.type INTO v_type FROM public.storage_places sp WHERE sp.id = p_place_id FOR UPDATE;
  IF v_type IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
  v_machine := v_type IN ('dryer', 'cooker', 'boiler');

  UPDATE public.storage_places sp
  SET quantity = COALESCE(sp.quantity, (
        SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = sp.id
      ), 0) + v_qty,
      activity_status = 'holding',
      loaded_at = now(),
      loading_completed_by = auth.uid(),
      loading_qty_qtl = NULL, loading_issue_id = NULL, loading_batti_id = NULL,
      -- A machine keeps the name of what it was loaded with until it is started.
      loading_process = CASE WHEN v_machine AND v_qty > 0 THEN v_process ELSE NULL END,
      loading_variety = CASE WHEN v_machine AND v_qty > 0 THEN v_variety ELSE NULL END,
      loading_started_at = NULL, loading_started_by = NULL
  WHERE sp.id = p_place_id;

  IF v_machine THEN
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
    INSERT INTO public.drying_events(dryer_id, paddy_silo_id, unload_silo_id, qty, status, created_at, paddy_issued_for_production_id)
    VALUES (NULL, NULL, p_place_id, v_qty, 'issued_to_production', now(), p_issue_id);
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
$function$;
REVOKE ALL ON FUNCTION public.land_intake_in_place(uuid, uuid, uuid, numeric, text, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.complete_paddy_intake(p_intake_id uuid, p_tare numeric, p_deduction numeric, p_bag_size text DEFAULT NULL::text, p_number_of_bags integer DEFAULT NULL::integer, p_lot_number text DEFAULT NULL::text, p_remarks text DEFAULT NULL::text, p_process text DEFAULT 'raw rice'::text, p_batti_id uuid DEFAULT NULL::uuid, p_paddy_silo_id uuid DEFAULT NULL::uuid, p_start_location_id uuid DEFAULT NULL::uuid, p_storage_image_url text DEFAULT NULL::text)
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
BEGIN
  SELECT * INTO v_intake
  FROM public.paddy_intakes
  WHERE id = p_intake_id
  FOR UPDATE;

  IF v_intake.id IS NULL THEN
    RAISE EXCEPTION 'Paddy intake not found';
  END IF;

  SELECT * INTO v_batch
  FROM public.paddy_batches
  WHERE id = v_intake.batch_id
  FOR UPDATE;

  IF v_batch.id IS NULL THEN
    RAISE EXCEPTION 'Paddy batch not found';
  END IF;

  v_physical_qty := GREATEST(0, COALESCE(v_intake.gross_weight_qtl, 0) - COALESCE(p_tare, 0));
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
      PERFORM public.land_intake_in_place(
        v_dest.place_id, v_new_issue_id, v_batch.id, v_received,
        COALESCE(p_process, v_batch.process::text, 'raw rice'), v_batch.variety, p_lot_number
      );
      v_landed := v_landed || jsonb_build_array(jsonb_build_object(
        'place_id', v_dest.place_id, 'sent', v_take, 'received', v_received));
    END LOOP;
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


-- ===== 39_review_fixes.sql =====
-- Fixes from the 23 Dec 2026 review: input-batch accounting, Stored Directly stock,
-- Direct to Plant received quantities, capacity and lock checks, and log wording.

CREATE OR REPLACE FUNCTION public.land_intake_in_place(
  p_place_id uuid, p_issue_id uuid, p_batch_id uuid, p_qty numeric, p_process text, p_variety text, p_lot text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_type text;
  v_machine boolean;
  v_qty numeric := GREATEST(0, COALESCE(p_qty, 0));
  v_process text := NULLIF(trim(COALESCE(p_process, '')), '');
  v_variety text := NULLIF(trim(COALESCE(p_variety, '')), '');
  v_plant_batch_id uuid;
BEGIN
  SELECT sp.type INTO v_type FROM public.storage_places sp WHERE sp.id = p_place_id FOR UPDATE;
  IF v_type IS NULL THEN RAISE EXCEPTION 'Selected storage location was not found'; END IF;
  v_machine := v_type IN ('dryer', 'cooker', 'boiler');

  UPDATE public.storage_places sp
  SET quantity = COALESCE(sp.quantity, (
        SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = sp.id
      ), 0) + v_qty,
      activity_status = 'holding',
      loaded_at = now(),
      loading_completed_by = auth.uid(),
      loading_qty_qtl = NULL, loading_issue_id = NULL, loading_batti_id = NULL,
      -- A machine keeps the name of what it was loaded with until it is started.
      loading_process = CASE WHEN v_machine AND v_qty > 0 THEN v_process ELSE NULL END,
      loading_variety = CASE WHEN v_machine AND v_qty > 0 THEN v_variety ELSE NULL END,
      loading_started_at = NULL, loading_started_by = NULL
  WHERE sp.id = p_place_id;

  IF v_machine THEN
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
$function$;

CREATE OR REPLACE FUNCTION public.complete_paddy_intake(p_intake_id uuid, p_tare numeric, p_deduction numeric, p_bag_size text DEFAULT NULL::text, p_number_of_bags integer DEFAULT NULL::integer, p_lot_number text DEFAULT NULL::text, p_remarks text DEFAULT NULL::text, p_process text DEFAULT 'raw rice'::text, p_batti_id uuid DEFAULT NULL::uuid, p_paddy_silo_id uuid DEFAULT NULL::uuid, p_start_location_id uuid DEFAULT NULL::uuid, p_storage_image_url text DEFAULT NULL::text)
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
BEGIN
  SELECT * INTO v_intake
  FROM public.paddy_intakes
  WHERE id = p_intake_id
  FOR UPDATE;

  IF v_intake.id IS NULL THEN
    RAISE EXCEPTION 'Paddy intake not found';
  END IF;

  SELECT * INTO v_batch
  FROM public.paddy_batches
  WHERE id = v_intake.batch_id
  FOR UPDATE;

  IF v_batch.id IS NULL THEN
    RAISE EXCEPTION 'Paddy batch not found';
  END IF;

  v_physical_qty := GREATEST(0, COALESCE(v_intake.gross_weight_qtl, 0) - COALESCE(p_tare, 0));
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

-- Every place a truck is unloaded into must be free of another movement, not only the first.
CREATE OR REPLACE FUNCTION public.guard_intake_storage_locations()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_ids uuid[] := ARRAY_REMOVE(ARRAY[NEW.paddy_silo_id, NEW.batti_id], NULL);
BEGIN
  IF NEW.unload_completed_at IS NOT NULL AND OLD.unload_completed_at IS NULL THEN
    IF NEW.unload_destinations IS NOT NULL AND jsonb_typeof(NEW.unload_destinations) = 'array' THEN
      v_ids := v_ids || ARRAY(
        SELECT (item->>'place_id')::uuid
        FROM jsonb_array_elements(NEW.unload_destinations) AS item
        WHERE NULLIF(item->>'place_id', '') IS NOT NULL
      );
    END IF;
    PERFORM public.assert_storage_locations_available(v_ids);
  END IF;
  RETURN NEW;
END;
$function$;

-- A run made from an input batch is measured against that input batch: the paddy left the
-- batch when it was issued, so it is neither checked against nor taken from the batch again.
CREATE OR REPLACE FUNCTION public.prod_apply()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  b RECORD;
  v_issue RECORD;
  existing_used_qtl NUMERIC(18,3);
  requested_remaining NUMERIC(18,3);
BEGIN
  SELECT * INTO b FROM public.paddy_batches WHERE id = NEW.batch_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Batch not found: %', NEW.batch_id;
  END IF;

  IF NEW.paddy_issued_for_production_id IS NOT NULL THEN
    SELECT * INTO v_issue FROM public.paddy_issued_for_production
    WHERE id = NEW.paddy_issued_for_production_id FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Input batch not found: %', NEW.paddy_issued_for_production_id;
    END IF;
    SELECT COALESCE(SUM(paddy_used_qtl), 0) INTO existing_used_qtl
    FROM public.production_runs
    WHERE paddy_issued_for_production_id = NEW.paddy_issued_for_production_id AND id <> NEW.id;
    requested_remaining := COALESCE(v_issue.issued_qty, 0) - existing_used_qtl;
    IF NEW.paddy_used_qtl > requested_remaining + 0.0005 THEN
      RAISE EXCEPTION 'Used quantity (%) exceeds what is left on this input batch (%)',
        NEW.paddy_used_qtl, GREATEST(0, requested_remaining);
    END IF;
  ELSIF COALESCE(b.production_request_quantity, 0) > 0 THEN
    SELECT COALESCE(SUM(paddy_used_qtl), 0) INTO existing_used_qtl
    FROM public.production_runs
    WHERE batch_id = NEW.batch_id AND id <> NEW.id;
    requested_remaining := COALESCE(b.production_request_quantity, 0) - existing_used_qtl;
    IF NEW.paddy_used_qtl > requested_remaining THEN
      RAISE EXCEPTION 'Used quantity (%) exceeds issued remaining (%)', NEW.paddy_used_qtl, requested_remaining;
    END IF;

    UPDATE public.paddy_batches
    SET production_request_remaining = requested_remaining - NEW.paddy_used_qtl,
        status = CASE
      WHEN requested_remaining - NEW.paddy_used_qtl > 0 THEN 'in_production'::batch_status
      WHEN COALESCE(remaining_qtl, 0) > 0 THEN 'available'::batch_status
      ELSE 'consumed'::batch_status
    END
    WHERE id = NEW.batch_id;
  ELSE
    IF NEW.paddy_used_qtl > b.remaining_qtl THEN
      RAISE EXCEPTION 'Used quantity (%) exceeds batch remaining (%)', NEW.paddy_used_qtl, b.remaining_qtl;
    END IF;

    UPDATE public.paddy_batches
      SET remaining_qtl = remaining_qtl - NEW.paddy_used_qtl,
          status = CASE WHEN remaining_qtl - NEW.paddy_used_qtl <= 0 THEN 'consumed'::batch_status ELSE 'in_production'::batch_status END
      WHERE id = NEW.batch_id;
  END IF;

  IF b.storage_choice <> 'direct_production' THEN
    UPDATE public.inventory SET quantity_qtl = quantity_qtl - NEW.paddy_used_qtl, updated_at = now() WHERE product = 'paddy';
  END IF;

  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.rice_qtl, updated_at = now() WHERE product = 'rice';
  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.bran_qtl, updated_at = now() WHERE product = 'bran';
  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.broken_rice_qtl, updated_at = now() WHERE product = 'broken_rice';
  UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.husk_qtl, updated_at = now() WHERE product = 'husk';

  RETURN NEW;
END;
$function$;

-- Paddy from a Stored Directly truck sits in the place it was unloaded into until the batch
-- is issued from Batches; taking an issue back returns it there.
CREATE OR REPLACE FUNCTION public.sync_stored_stock_on_issue()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_batch_id uuid;
  v_new numeric := 0;
  v_old numeric := 0;
  v_delta numeric;
  v_left numeric;
  v_take numeric;
  v_lot record;
BEGIN
  IF TG_OP <> 'DELETE' THEN
    v_batch_id := NEW.batch_id;
    IF NOT COALESCE(NEW.auto_issued, false) AND NOT COALESCE(NEW.is_deleted, false) THEN
      v_new := COALESCE(NEW.issued_qty, 0);
    END IF;
  END IF;
  IF TG_OP <> 'INSERT' THEN
    v_batch_id := COALESCE(v_batch_id, OLD.batch_id);
    IF NOT COALESCE(OLD.auto_issued, false) AND NOT COALESCE(OLD.is_deleted, false) THEN
      v_old := COALESCE(OLD.issued_qty, 0);
    END IF;
  END IF;
  v_delta := v_new - v_old;
  IF v_delta = 0 OR v_batch_id IS NULL THEN RETURN NULL; END IF;

  IF v_delta > 0 THEN
    v_left := v_delta;
    FOR v_lot IN
      SELECT * FROM public.godown_lots
      WHERE batch_id = v_batch_id AND source_event_id IS NULL AND quantity > 0
      ORDER BY created_at, id FOR UPDATE
    LOOP
      EXIT WHEN v_left <= 0;
      v_take := LEAST(v_left, v_lot.quantity);
      v_left := v_left - v_take;
      UPDATE public.godown_lots SET quantity = quantity - v_take WHERE id = v_lot.id;
      UPDATE public.godown_lot_inventory
      SET quantity_qtl = GREATEST(0, quantity_qtl - v_take), updated_at = now()
      WHERE godown_id = v_lot.storage_place_id AND lot_number = v_lot.lot_number;
      UPDATE public.storage_places
      SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_take),
          activity_status = CASE
            WHEN COALESCE(quantity, 0) - v_take <= 0 AND activity_status = 'holding' THEN NULL
            ELSE activity_status
          END
      WHERE id = v_lot.storage_place_id;
    END LOOP;
  ELSE
    SELECT * INTO v_lot FROM public.godown_lots
    WHERE batch_id = v_batch_id AND source_event_id IS NULL
    ORDER BY created_at DESC, id DESC LIMIT 1 FOR UPDATE;
    IF FOUND THEN
      v_take := -v_delta;
      UPDATE public.godown_lots SET quantity = quantity + v_take WHERE id = v_lot.id;
      UPDATE public.godown_lot_inventory
      SET quantity_qtl = quantity_qtl + v_take, updated_at = now()
      WHERE godown_id = v_lot.storage_place_id AND lot_number = v_lot.lot_number;
      UPDATE public.storage_places
      SET quantity = COALESCE(quantity, 0) + v_take,
          activity_status = COALESCE(activity_status, 'holding')
      WHERE id = v_lot.storage_place_id;
    END IF;
  END IF;
  RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION public.sync_stored_stock_on_issue() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_sync_stored_stock_on_issue ON public.paddy_issued_for_production;
CREATE TRIGGER trg_sync_stored_stock_on_issue
AFTER INSERT OR DELETE OR UPDATE OF issued_qty, is_deleted ON public.paddy_issued_for_production
FOR EACH ROW EXECUTE FUNCTION public.sync_stored_stock_on_issue();

-- Weights are kept in tons everywhere.
CREATE OR REPLACE FUNCTION public.record_issue_to_production_activity_event()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF NEW.paddy_silo_id IS NULL THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit, event_at, metadata, created_by
  )
  VALUES (
    NEW.paddy_silo_id, 'issued_to_production', 'issue_to_production', NEW.id, NEW.paddy_used_qtl, 'ton',
    NEW.created_at,
    jsonb_build_object(
      'production_run_id', NEW.id,
      'paddy_issued_for_production_id', NEW.paddy_issued_for_production_id
    ),
    auth.uid()
  )
  ON CONFLICT DO NOTHING;

  RETURN NEW;
END;
$function$;
UPDATE public.storage_activity_events SET unit = 'ton'
WHERE unit = 'qtl' AND workflow_type = 'issue_to_production';

-- A run that only loads paddy into a place has milled nothing yet, and says so.
CREATE OR REPLACE FUNCTION public.tr_log_production_run_added()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
DECLARE
  v_place text;
BEGIN
  IF COALESCE(NEW.rice_qtl, 0) + COALESCE(NEW.bran_qtl, 0) + COALESCE(NEW.broken_rice_qtl, 0) + COALESCE(NEW.husk_qtl, 0) > 0 THEN
    PERFORM public.record_input_batch_event(
      NEW.paddy_issued_for_production_id,
      'production_run_added',
      'Production run recorded: ' || NEW.paddy_used_qtl || ' ton paddy milled, ' || COALESCE(NEW.rice_qtl, 0) || ' ton rice produced'
    );
  ELSE
    SELECT name INTO v_place FROM public.storage_places WHERE id = NEW.paddy_silo_id;
    PERFORM public.record_input_batch_event(
      NEW.paddy_issued_for_production_id,
      'production_run_added',
      'Issued to production: ' || NEW.paddy_used_qtl || ' ton paddy'
        || CASE WHEN v_place IS NOT NULL THEN ' into ' || v_place ELSE '' END
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.tr_audit_prod()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  IF COALESCE(NEW.rice_qtl, 0) + COALESCE(NEW.bran_qtl, 0) + COALESCE(NEW.broken_rice_qtl, 0) + COALESCE(NEW.husk_qtl, 0) > 0 THEN
    PERFORM public.write_batch_audit(NEW.batch_id, 'production_run', 'production_run',
      'Milled '||NEW.paddy_used_qtl||' ton → rice '||NEW.rice_qtl||' ton ('||COALESCE(round(NEW.recovery_pct::numeric,1)::text,'—')||'% recovery)',
      to_jsonb(NEW));
  ELSE
    PERFORM public.write_batch_audit(NEW.batch_id, 'production_run', 'production_run',
      'Issued '||NEW.paddy_used_qtl||' ton paddy to production', to_jsonb(NEW));
  END IF;
  RETURN NEW;
END $function$;

