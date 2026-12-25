-- Mill Operations: full database structure, rebuilt from the original project's
-- 224 migration files (replayed in dependency order on a scratch database and exported).
SET LOCAL check_function_bodies = false;
--
-- PostgreSQL database dump
--


-- Dumped from database version 17.12
-- Dumped by pg_dump version 17.12


--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--



--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--



--
-- Name: app_role; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.app_role AS ENUM (
    'owner',
    'intake_clerk',
    'procurement_manager',
    'production_operator',
    'sales_executive',
    'accounts'
);


--
-- Name: batch_status; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.batch_status AS ENUM (
    'available',
    'drying',
    'in_production',
    'consumed'
);


--
-- Name: collection_category; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.collection_category AS ENUM (
    'rice_sale',
    'byproduct_sale',
    'advance_received',
    'refund_settlement',
    'loan_repayment',
    'other'
);


--
-- Name: dispatch_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.dispatch_type AS ENUM (
    'sale',
    'government_return'
);


--
-- Name: expense_category; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.expense_category AS ENUM (
    'labour',
    'raw_materials',
    'diesel',
    'electricity',
    'maintenance',
    'transport',
    'packaging',
    'processing',
    'utilities',
    'miscellaneous'
);


--
-- Name: loan_party_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.loan_party_type AS ENUM (
    'borrower',
    'lender'
);


--
-- Name: owner_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.owner_type AS ENUM (
    'government',
    'private'
);


--
-- Name: party_category; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.party_category AS ENUM (
    'supplier',
    'customer',
    'service_provider',
    'government',
    'own',
    'truck_owner'
);


--
-- Name: payment_mode; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.payment_mode AS ENUM (
    'cash',
    'bank',
    'upi',
    'cheque',
    'credit'
);


--
-- Name: product_type; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.product_type AS ENUM (
    'paddy',
    'rice',
    'bran',
    'broken_rice',
    'husk'
);


--
-- Name: storage_choice; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.storage_choice AS ENUM (
    'stored',
    'drying',
    'direct_production'
);


--
-- Name: acquire_storage_location_lock(uuid, text, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.acquire_storage_location_lock(p_storage_place_id uuid, p_workflow_type text, p_workflow_id text, p_state text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF p_storage_place_id IS NULL THEN RETURN; END IF;
  INSERT INTO public.storage_location_locks(storage_place_id, workflow_type, workflow_id, state)
  VALUES (p_storage_place_id, p_workflow_type, p_workflow_id, p_state)
  ON CONFLICT (storage_place_id) DO UPDATE
  SET state = EXCLUDED.state
  WHERE storage_location_locks.workflow_type = EXCLUDED.workflow_type
    AND storage_location_locks.workflow_id = EXCLUDED.workflow_id;
  IF NOT EXISTS (
    SELECT 1 FROM public.storage_location_locks
    WHERE storage_place_id = p_storage_place_id
      AND workflow_type = p_workflow_type
      AND workflow_id = p_workflow_id
  ) THEN
    RAISE EXCEPTION 'Storage location % is already involved in an active movement', p_storage_place_id;
  END IF;
END;
$$;


--
-- Name: assert_storage_locations_available(uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.assert_storage_locations_available(p_storage_place_ids uuid[]) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_locked_id uuid;
BEGIN
  SELECT storage_place_id INTO v_locked_id
  FROM public.storage_location_locks
  WHERE storage_place_id = ANY(p_storage_place_ids)
  LIMIT 1;
  IF v_locked_id IS NOT NULL THEN
    RAISE EXCEPTION 'Storage location % is already involved in an active movement', v_locked_id;
  END IF;
  RETURN true;
END;
$$;


--
-- Name: batch_add_inv(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.batch_add_inv() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.storage_choice <> 'direct_production' THEN
    UPDATE public.inventory SET quantity_qtl = quantity_qtl + NEW.net_quantity_qtl, updated_at = now() WHERE product = 'paddy';
  END IF;
  RETURN NEW;
END; $$;


--
-- Name: batch_update_inv(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.batch_update_inv() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  -- If the batch is stored or drying, inventory should reflect changes to its final net quantity.
  IF NEW.storage_choice <> 'direct_production' THEN
    UPDATE public.inventory
      SET quantity_qtl = quantity_qtl + (NEW.net_quantity_qtl - COALESCE(OLD.net_quantity_qtl, 0)),
          updated_at = now()
      WHERE product = 'paddy';
  ELSE
    -- If a batch moves into direct production, remove any previously added paddy stock.
    IF OLD.storage_choice IS NOT NULL AND OLD.storage_choice <> 'direct_production' THEN
      UPDATE public.inventory
        SET quantity_qtl = quantity_qtl - COALESCE(OLD.net_quantity_qtl, 0),
            updated_at = now()
        WHERE product = 'paddy';
    END IF;
  END IF;
  RETURN NEW;
END; $$;


--
-- Name: calculate_combined_cooker_analysis(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.calculate_combined_cooker_analysis(p_cooker_operation_id uuid, p_stage text DEFAULT 'before'::text) RETURNS TABLE(stage text, broken numeric, rice numeric, discolour_grain numeric, moisture numeric, total_quantity numeric, source_count integer)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  WITH latest_source_analysis AS (
    SELECT DISTINCT ON (source.id)
      source.quantity,
      analysis.broken,
      analysis.rice,
      analysis.discolour_grain,
      analysis.moisture
    FROM public.cooker_operation_sources AS source
    JOIN public.plant_batches AS plant_batch
      ON plant_batch.id = source.plant_batch_id
    JOIN public.cooker_plant_batches AS cooker_batch
      ON cooker_batch.cooker_operation_id = source.cooker_operation_id
     AND cooker_batch.batch_number = plant_batch.plant_batch_number
    JOIN public.cooker_analysis_records AS analysis
      ON analysis.cooker_plant_batch_id = cooker_batch.id
     AND analysis.stage = p_stage
     AND analysis.analysis_scope = 'individual'
    WHERE source.cooker_operation_id = p_cooker_operation_id
    ORDER BY source.id, analysis.created_at DESC
  ),
  weighted AS (
    SELECT
      COALESCE(SUM(quantity), 0) AS total_quantity,
      COUNT(*)::integer AS source_count,
      SUM(broken * quantity) / NULLIF(SUM(quantity) FILTER (WHERE broken IS NOT NULL), 0) AS broken,
      SUM(rice * quantity) / NULLIF(SUM(quantity) FILTER (WHERE rice IS NOT NULL), 0) AS rice,
      SUM(discolour_grain * quantity) / NULLIF(SUM(quantity) FILTER (WHERE discolour_grain IS NOT NULL), 0) AS discolour_grain,
      SUM(moisture * quantity) / NULLIF(SUM(quantity) FILTER (WHERE moisture IS NOT NULL), 0) AS moisture
    FROM latest_source_analysis
    WHERE quantity > 0
  )
  SELECT
    p_stage,
    ROUND(broken, 1),
    ROUND(rice, 1),
    ROUND(discolour_grain, 1),
    ROUND(moisture, 1),
    total_quantity,
    source_count
  FROM weighted
  WHERE source_count > 0;
$$;


--
-- Name: calculate_combined_dryer_analysis(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.calculate_combined_dryer_analysis(p_dried_plant_batch_id uuid, p_stage text DEFAULT 'before'::text) RETURNS TABLE(stage text, broken numeric, rice numeric, discolour_grain numeric, moisture numeric, total_quantity numeric, source_count integer)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  WITH latest_source_analysis AS (
    SELECT DISTINCT ON (source.plant_batch_id)
      source.source_quantity,
      analysis.broken,
      analysis.rice,
      analysis.discolour_grain,
      analysis.moisture
    FROM public.dried_plant_batch_sources AS source
    JOIN public.analysis_records AS analysis
      ON analysis.plant_batch_id = source.plant_batch_id
     AND analysis.stage = p_stage
     AND analysis.analysis_scope = 'individual'
    WHERE source.dried_plant_batch_id = p_dried_plant_batch_id
    ORDER BY source.plant_batch_id, analysis.created_at DESC
  ),
  weighted AS (
    SELECT
      COALESCE(SUM(source_quantity), 0) AS total_quantity,
      COUNT(*)::integer AS source_count,
      SUM(broken * source_quantity) / NULLIF(SUM(source_quantity) FILTER (WHERE broken IS NOT NULL), 0) AS broken,
      SUM(rice * source_quantity) / NULLIF(SUM(source_quantity) FILTER (WHERE rice IS NOT NULL), 0) AS rice,
      SUM(discolour_grain * source_quantity) / NULLIF(SUM(source_quantity) FILTER (WHERE discolour_grain IS NOT NULL), 0) AS discolour_grain,
      SUM(moisture * source_quantity) / NULLIF(SUM(source_quantity) FILTER (WHERE moisture IS NOT NULL), 0) AS moisture
    FROM latest_source_analysis
    WHERE source_quantity > 0
  )
  SELECT
    p_stage,
    ROUND(broken, 1),
    ROUND(rice, 1),
    ROUND(discolour_grain, 1),
    ROUND(moisture, 1),
    total_quantity,
    source_count
  FROM weighted
  WHERE source_count > 0;
$$;


--
-- Name: cancel_pending_issue_to_dryer(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.cancel_pending_issue_to_dryer(p_drying_session_id text) RETURNS json
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_restored_count integer := 0;
  v_deleted_events integer := 0;
  v_state record;
  v_result json;
BEGIN
  -- Step 1: Restore activity states from pending tracking table
  FOR v_state IN
    SELECT storage_place_id, previous_activity_status, previous_drying_status
    FROM public.pending_issue_activity_states
    WHERE drying_session_id = p_drying_session_id
  LOOP
    UPDATE public.storage_places
    SET activity_status = v_state.previous_activity_status,
        drying_status = v_state.previous_drying_status
    WHERE id = v_state.storage_place_id;
    
    v_restored_count := v_restored_count + 1;
  END LOOP;

  -- Step 2: Delete drying_events for this session
  DELETE FROM public.drying_events
  WHERE drying_session_id = p_drying_session_id;
  
  GET DIAGNOSTICS v_deleted_events = ROW_COUNT;

  -- Step 3: Delete pending activity state tracking entries
  DELETE FROM public.pending_issue_activity_states
  WHERE drying_session_id = p_drying_session_id;

  -- Return success result
  v_result := json_build_object(
    'success', true,
    'drying_session_id', p_drying_session_id,
    'activity_states_restored', v_restored_count,
    'events_deleted', v_deleted_events
  );

  RETURN v_result;

EXCEPTION WHEN OTHERS THEN
  -- If any step fails, the entire transaction is rolled back (atomicity)
  v_result := json_build_object(
    'success', false,
    'error', SQLERRM,
    'error_code', SQLSTATE
  );
  RETURN v_result;
END;
$$;


--
-- Name: coll_apply(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.coll_apply() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN UPDATE public.customers SET outstanding = outstanding - NEW.amount WHERE id = NEW.customer_id; RETURN NEW; END; $$;


--
-- Name: complete_clean_cooker_transfer(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_clean_cooker_transfer(p_holding_entry_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  PERFORM public.complete_clean_cooker_transfer_base(p_holding_entry_id);

  UPDATE public.cooker_holding_entries
  SET status = 'closed', closed_at = now()
  WHERE id = p_holding_entry_id
    AND status = 'open';

  RETURN true;
END;
$$;


--
-- Name: complete_clean_cooker_transfer_base(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_clean_cooker_transfer_base(p_holding_entry_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_holding record;
  v_allocation record;
  v_source_quantity numeric;
  v_total_quantity numeric := 0;
BEGIN
  SELECT holding.* INTO v_holding
  FROM public.cooker_holding_entries AS holding
  WHERE holding.id = p_holding_entry_id
    AND holding.status = 'open'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker holding entry not found or already completed';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.cooker_id AND type = 'cooker'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker not found'; END IF;

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
    SELECT place.quantity INTO v_source_quantity
    FROM public.storage_places AS place
    WHERE place.id = v_allocation.source_silo_id
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = quantity - v_allocation.quantity,
        activity_status = 'holding'
    WHERE id = v_allocation.source_silo_id;
    v_total_quantity := v_total_quantity + v_allocation.quantity;
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total_quantity,
      activity_status = 'holding'
  WHERE id = v_holding.cooker_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at, metadata, created_by
  )
  SELECT v_holding.cooker_id, 'loaded', 'cooker_load', v_holding.id,
    v_total_quantity, 'qtl', allocation.source_silo_id, v_holding.cooker_id,
    now(), jsonb_build_object(
      'plant_batch_id', v_holding.plant_batch_id,
      'holding_entry_id', v_holding.id,
      'lifecycle_version', 'clean_v1'
    ), auth.uid()
  FROM public.plant_batch_source_allocations AS allocation
  WHERE allocation.plant_batch_id = v_holding.plant_batch_id;

  RETURN true;
END;
$$;


--
-- Name: complete_clean_dryer_transfer(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_clean_dryer_transfer(p_holding_entry_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_holding record;
  v_allocation record;
  v_source_quantity numeric;
  v_total_quantity numeric := 0;
BEGIN
  SELECT holding.* INTO v_holding
  FROM public.dryer_holding_entries AS holding
  WHERE holding.id = p_holding_entry_id
    AND holding.status = 'open'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dryer holding entry not found or already completed';
  END IF;

  PERFORM 1 FROM public.storage_places
  WHERE id = v_holding.dryer_id AND type = 'dryer'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Dryer not found'; END IF;

  FOR v_allocation IN
    SELECT allocation.source_silo_id, allocation.quantity
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_holding.plant_batch_id
    ORDER BY allocation.created_at, allocation.id
  LOOP
    SELECT place.quantity INTO v_source_quantity
    FROM public.storage_places AS place
    WHERE place.id = v_allocation.source_silo_id
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = quantity - v_allocation.quantity,
        activity_status = 'holding'
    WHERE id = v_allocation.source_silo_id;
    v_total_quantity := v_total_quantity + v_allocation.quantity;
  END LOOP;

  IF v_total_quantity <= 0 OR v_total_quantity <> v_holding.quantity THEN
    RAISE EXCEPTION 'Holding quantity does not match source allocations';
  END IF;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total_quantity,
      activity_status = 'holding',
      drying_status = 'holding'
  WHERE id = v_holding.dryer_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at, metadata, created_by
  )
  SELECT v_holding.dryer_id, 'loaded', 'issue_to_dryer', v_holding.id,
    v_total_quantity, 'qtl', allocation.source_silo_id, v_holding.dryer_id,
    now(), jsonb_build_object(
      'plant_batch_id', v_holding.plant_batch_id,
      'holding_entry_id', v_holding.id,
      'lifecycle_version', 'clean_v1'
    ), auth.uid()
  FROM public.plant_batch_source_allocations AS allocation
  WHERE allocation.plant_batch_id = v_holding.plant_batch_id;

  RETURN true;
END;
$$;


--
-- Name: complete_cooker_issue(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_cooker_issue(p_cooker_operation_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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
  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = p_cooker_operation_id
    AND status = 'issued'
    AND transfer_completed_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker issue is not pending transfer'; END IF;

  SELECT quantity, capacity INTO v_cooker_qty, v_cooker_capacity
  FROM public.storage_places
  WHERE id = v_operation.cooker_id AND type = 'cooker'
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
      v_source.quantity, 'qtl', v_source.source_paddy_silo_id, v_operation.cooker_id,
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
    v_operation.quantity, 'qtl', NULL, v_operation.cooker_id, v_event_at,
    jsonb_build_object(
      'process', v_operation.process,
      'variety', v_operation.source_variety
    ), auth.uid()
  );
  RETURN true;
END;
$$;


--
-- Name: complete_cooking(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_cooking(p_cooker_operation_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation public.cooker_operations;
  v_event_at timestamptz := now();
  v_batch_number integer;
  v_batch_id uuid;
BEGIN
  SELECT * INTO v_operation FROM public.cooker_operations WHERE id = p_cooker_operation_id FOR UPDATE;
  IF NOT FOUND OR v_operation.status <> 'cooking' THEN RAISE EXCEPTION 'Cooker operation is not cooking'; END IF;
  UPDATE public.cooker_runs SET ended_at = v_event_at WHERE cooker_operation_id = p_cooker_operation_id AND ended_at IS NULL;
  SELECT id INTO v_batch_id
  FROM public.cooked_plant_batches
  WHERE cooker_operation_id = p_cooker_operation_id;
  IF v_batch_id IS NULL THEN
    SELECT nextval('public.cooked_plant_batch_seq') INTO v_batch_number;
    INSERT INTO public.cooked_plant_batches(
      cooker_operation_id, paddy_batch_id, dried_plant_batch_id, batch_number, total_quantity,
      remaining_quantity, process, variety
    ) VALUES (
      p_cooker_operation_id, v_operation.paddy_batch_id, v_operation.dried_plant_batch_id, v_batch_number,
      v_operation.quantity, v_operation.quantity,
      v_operation.process, COALESCE(v_operation.source_variety, 'Unknown')
    ) RETURNING id INTO v_batch_id;
  END IF;

  UPDATE public.cooker_operations SET status = 'completed', cooking_completed_at = v_event_at, updated_at = v_event_at WHERE id = p_cooker_operation_id;
  UPDATE public.storage_places SET activity_status = 'holding' WHERE id = v_operation.cooker_id;
  RETURN true;
END;
$$;


--
-- Name: complete_drying_batch(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_drying_batch(p_session_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_silo_qty numeric;
  v_current_silo_qty numeric;
  v_event record;
  v_event_at timestamptz := now();
BEGIN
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
        activity_status = 'holding',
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
        activity_status = 'holding',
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
        'qtl',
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
        'qtl',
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
$$;


--
-- Name: complete_mill_transfer(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_mill_transfer(p_mill_transfer_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_transfer public.mill_transfers;
  v_event_at timestamptz := now();
BEGIN
  SELECT * INTO v_transfer FROM public.mill_transfers WHERE id = p_mill_transfer_id FOR UPDATE;
  IF NOT FOUND OR v_transfer.status <> 'issued' THEN RAISE EXCEPTION 'Mill transfer is not going to the Mill'; END IF;
  UPDATE public.mill_transfers SET status = 'completed', completed_at = v_event_at WHERE id = p_mill_transfer_id;
  UPDATE public.storage_places SET activity_status = 'holding', unloading_qty = 0 WHERE id = v_transfer.source_silo_id;
  INSERT INTO public.storage_activity_events(physical_place_id,event_type,workflow_type,workflow_id,quantity,unit,source_place_id,destination_place_id,event_at,metadata,created_by)
  VALUES(v_transfer.source_silo_id, 'unloaded', 'issue_to_mill', p_mill_transfer_id, v_transfer.quantity, 'qtl', v_transfer.source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name','Mill','variety',v_transfer.variety,'process',v_transfer.process), auth.uid());
  RETURN true;
END;
$$;


--
-- Name: complete_paddy_intake(uuid, numeric, numeric, text, integer, text, text, text, uuid, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_paddy_intake(p_intake_id uuid, p_tare numeric, p_deduction numeric, p_bag_size text DEFAULT NULL::text, p_number_of_bags integer DEFAULT NULL::integer, p_lot_number text DEFAULT NULL::text, p_remarks text DEFAULT NULL::text, p_process text DEFAULT 'raw rice'::text, p_batti_id uuid DEFAULT NULL::uuid, p_paddy_silo_id uuid DEFAULT NULL::uuid, p_start_location_id uuid DEFAULT NULL::uuid, p_storage_image_url text DEFAULT NULL::text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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
  v_selected_silo_id := CASE
    WHEN v_is_stored_direct THEN p_paddy_silo_id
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

  IF NOT v_is_stored_direct AND v_selected_silo_id IS NOT NULL THEN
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
    SELECT email INTO v_current_email FROM auth.users WHERE id = auth.uid();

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

    IF p_paddy_silo_id IS NOT NULL AND NOT v_is_stored_direct THEN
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

  RETURN jsonb_build_object(
    'intake_id', v_intake.id,
    'batch_id', v_batch.id,
    'selected_silo_id', v_selected_silo_id,
    'physical_quantity', v_physical_qty,
    'payable_quantity', v_payable_qty,
    'issued_id', v_new_issue_id
  );
END;
$$;


--
-- Name: complete_silo_loading(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_silo_loading(silo_id uuid) RETURNS void
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_issue_id uuid;
  v_still_loading int;
  v_qty_qtl numeric := 0;
  v_assigned_qtl numeric := 0;
  v_run RECORD;
BEGIN
  -- mark silo as holding and record completion time/operator; capture issue and qty
  UPDATE storage_places
  SET activity_status = 'holding',
      loaded_at = now(),
      loading_completed_by = auth.uid()
  WHERE id = silo_id
  RETURNING loading_issue_id, loading_qty_qtl INTO v_issue_id, v_qty_qtl;

  -- If we have a queued loading quantity, apply it to the silo's stored quantity (convert qtl -> ton)
  IF v_qty_qtl IS NOT NULL AND v_qty_qtl > 0 THEN
    UPDATE storage_places
    SET quantity = COALESCE(quantity, 0) + v_qty_qtl,
        -- clear loading metadata now that load is complete
        loading_qty_qtl = NULL,
        loading_issue_id = NULL,
        loading_batti_id = NULL,
        loading_process = NULL,
        loading_variety = NULL,
        loading_started_at = NULL,
        loading_started_by = NULL
    WHERE id = silo_id;
  ELSE
    -- clear loading metadata even if no qty recorded
    UPDATE storage_places
    SET loading_qty_qtl = NULL,
        loading_issue_id = NULL,
        loading_batti_id = NULL,
        loading_process = NULL,
        loading_variety = NULL,
        loading_started_at = NULL,
        loading_started_by = NULL
    WHERE id = silo_id;
  END IF;

  IF v_issue_id IS NOT NULL THEN
    -- assign production_runs for this issue to the completed silo until we've covered the loading qty
    FOR v_run IN SELECT id, paddy_used_qtl FROM production_runs WHERE paddy_issued_for_production_id = v_issue_id AND paddy_silo_id IS NULL ORDER BY created_at LOOP
      EXIT WHEN v_assigned_qtl >= COALESCE(v_qty_qtl, 0);
      UPDATE production_runs SET paddy_silo_id = silo_id WHERE id = v_run.id;
      v_assigned_qtl := v_assigned_qtl + COALESCE(v_run.paddy_used_qtl, 0);
    END LOOP;

    -- NOTE: We do NOT update paddy_issued_for_production.activity_status here because
    -- that column does not exist on that table. The issue's status should be derived
    -- from its associated silos' loading states.
  END IF;
END;
$$;


--
-- Name: complete_silo_loading(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_silo_loading(silo_id uuid, expected_issue_id uuid DEFAULT NULL::uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_issue_id uuid;
  v_qty_qtl numeric := 0;
  v_assigned_qtl numeric := 0;
  v_run record;
BEGIN
  SELECT sp.loading_issue_id, sp.loading_qty_qtl
  INTO v_issue_id, v_qty_qtl
  FROM public.storage_places sp
  WHERE sp.id = silo_id
    AND sp.activity_status = 'loading'
    AND (expected_issue_id IS NULL OR sp.loading_issue_id = expected_issue_id)
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN;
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
    SET quantity = COALESCE(sp.quantity, 0) + v_qty_qtl,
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

  IF v_issue_id IS NOT NULL THEN
    FOR v_run IN
      SELECT pr.id, pr.paddy_used_qtl
      FROM public.production_runs pr
      WHERE pr.paddy_issued_for_production_id = v_issue_id
        AND pr.paddy_silo_id IS NULL
      ORDER BY pr.created_at
    LOOP
      EXIT WHEN v_assigned_qtl >= COALESCE(v_qty_qtl, 0);
      UPDATE public.production_runs pr
      SET paddy_silo_id = silo_id
      WHERE pr.id = v_run.id;
      v_assigned_qtl := v_assigned_qtl + COALESCE(v_run.paddy_used_qtl, 0);
    END LOOP;
  END IF;
END;
$$;


--
-- Name: complete_unload_batch(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_unload_batch(p_active_batch_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_active_batch record;
  v_dried_batch_id uuid;
  v_dryer_id uuid;
  v_unload_quantity numeric(12,3);
  v_total_allocated numeric(12,3) := 0;
  v_new_unloaded numeric(12,3);
  v_new_remaining numeric(12,3);
  v_allocation record;
  v_target_silo record;
  v_source_issue_id uuid;
  v_batch_process text;
  v_batch_variety text;
  v_event_at timestamptz := now();
BEGIN
  SELECT * INTO v_active_batch
  FROM public.active_unload_batches
  WHERE id = p_active_batch_id AND status = 'transfer_pending'
  FOR UPDATE;

  IF v_active_batch.id IS NULL THEN
    RAISE EXCEPTION 'Active unload batch not found or already completed';
  END IF;

  v_dried_batch_id := v_active_batch.dried_plant_batch_id;
  v_dryer_id := v_active_batch.dryer_id;
  v_unload_quantity := v_active_batch.unload_quantity;

  SELECT COALESCE(SUM(quantity), 0)
  INTO v_total_allocated
  FROM public.active_unload_destinations
  WHERE active_unload_batch_id = p_active_batch_id;

  IF ABS(v_total_allocated - v_unload_quantity) > 0.0001 THEN
    RAISE EXCEPTION 'Allocation total (%) does not match unload quantity (%)', v_total_allocated, v_unload_quantity;
  END IF;

  SELECT de.paddy_issued_for_production_id, de.process, de.variety
  INTO v_source_issue_id, v_batch_process, v_batch_variety
  FROM public.dried_plant_batch_sources dpbs
  JOIN public.plant_batches pb ON pb.id = dpbs.plant_batch_id
  JOIN public.drying_events de ON de.plant_batch_id = pb.id
  WHERE dpbs.dried_plant_batch_id = v_dried_batch_id
    AND de.paddy_issued_for_production_id IS NOT NULL
  ORDER BY de.created_at
  LIMIT 1;

  FOR v_allocation IN
    SELECT aud.id, aud.target_silo_id, aud.quantity, aud.lot_number
    FROM public.active_unload_destinations aud
    WHERE aud.active_unload_batch_id = p_active_batch_id
    ORDER BY aud.created_at
  LOOP
    UPDATE public.storage_places
    SET quantity = quantity + v_allocation.quantity,
        activity_status = 'holding',
        loaded_at = v_event_at,
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_allocation.quantity),
        loading_process = COALESCE(v_batch_process, loading_process),
        loading_variety = COALESCE(v_batch_variety, loading_variety),
        drying_status = 'holding'
    WHERE id = v_allocation.target_silo_id;

    SELECT * INTO v_target_silo
    FROM public.storage_places
    WHERE id = v_allocation.target_silo_id;

    IF v_target_silo.type = 'godown_silos' THEN
      UPDATE public.godown_lot_inventory
      SET quantity_qtl = quantity_qtl + v_allocation.quantity, updated_at = v_event_at
      WHERE godown_id = v_allocation.target_silo_id
        AND lot_number = COALESCE(v_allocation.lot_number, '—');

      IF NOT FOUND THEN
        INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
        VALUES (v_allocation.target_silo_id, COALESCE(v_allocation.lot_number, '—'), v_allocation.quantity)
        ON CONFLICT (godown_id, lot_number) DO UPDATE
        SET quantity_qtl = godown_lot_inventory.quantity_qtl + v_allocation.quantity,
            updated_at = v_event_at;
      END IF;
    END IF;

    INSERT INTO public.drying_events (
      dryer_id, paddy_silo_id, unload_silo_id, qty, status,
      created_at, unloaded_at, paddy_issued_for_production_id, process, variety
    )
    VALUES (
      v_dryer_id, NULL, v_allocation.target_silo_id, v_allocation.quantity, 'unloaded',
      v_event_at, v_event_at, v_source_issue_id, v_batch_process, v_batch_variety
    );
  END LOOP;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, quantity - v_total_allocated),
      activity_status = 'holding',
      drying_status = 'holding',
      unloading_qty = 0,
      loaded_at = v_event_at
  WHERE id = v_dryer_id;

  v_new_unloaded := (SELECT COALESCE(unloaded_quantity, 0) FROM public.dried_plant_batches WHERE id = v_dried_batch_id) + v_total_allocated;
  v_new_remaining := GREATEST(0, (SELECT COALESCE(total_quantity, 0) FROM public.dried_plant_batches WHERE id = v_dried_batch_id) - v_new_unloaded);

  UPDATE public.dried_plant_batches
  SET unloaded_quantity = v_new_unloaded,
      remaining_quantity = v_new_remaining,
      status = CASE WHEN v_new_remaining <= 0 THEN 'completed' ELSE 'active' END,
      transfer_pending_at = NULL,
      transfer_completed_at = v_event_at,
      completed_at = CASE WHEN v_new_remaining <= 0 THEN v_event_at ELSE completed_at END,
      updated_at = v_event_at
  WHERE id = v_dried_batch_id;

  UPDATE public.active_unload_batches
  SET status = 'completed', completed_at = v_event_at, updated_at = v_event_at
  WHERE id = p_active_batch_id;

  RETURN true;
END;
$$;


--
-- Name: complete_unload_cooker(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.complete_unload_cooker(p_cooker_operation_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation public.cooker_operations;
  v_unload public.cooker_unload_batches;
  v_dest record;
  v_event_at timestamptz := now();
  v_total numeric;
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

  SELECT COALESCE(SUM(quantity), 0)
  INTO v_total
  FROM public.cooker_unload_destinations
  WHERE cooker_unload_batch_id = v_unload.id;

  FOR v_dest IN
    SELECT *
    FROM public.cooker_unload_destinations
    WHERE cooker_unload_batch_id = v_unload.id
    FOR UPDATE
  LOOP
    UPDATE public.storage_places
    SET quantity = quantity + v_dest.quantity,
        activity_status = 'holding',
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_dest.quantity),
        loaded_at = v_event_at,
        loading_process = COALESCE(v_operation.process, loading_process),
        loading_variety = COALESCE(v_operation.source_variety, loading_variety)
    WHERE id = v_dest.target_silo_id;

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id,
      quantity, unit, source_place_id, destination_place_id, event_at,
      metadata, created_by
    ) VALUES (
      v_dest.target_silo_id, 'loaded', 'cooker_unload', p_cooker_operation_id,
      v_dest.quantity, 'qtl', v_operation.cooker_id, v_dest.target_silo_id,
      v_event_at,
      jsonb_build_object(
        'process', v_operation.process,
        'variety', v_operation.source_variety,
        'process_done', v_operation.process_done
      ),
      auth.uid()
    );
  END LOOP;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, quantity - v_total),
      activity_status = 'holding',
      unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_total)
  WHERE id = v_operation.cooker_id;

  UPDATE public.cooked_plant_batches
  SET unloaded_quantity = unloaded_quantity + v_total,
      remaining_quantity = remaining_quantity - v_total,
      status = CASE WHEN remaining_quantity - v_total = 0 THEN 'unloaded' ELSE 'active' END,
      updated_at = v_event_at
  WHERE id = v_unload.cooked_plant_batch_id;

  UPDATE public.cooker_unload_batches
  SET status = 'completed', completed_at = v_event_at
  WHERE id = v_unload.id;

  UPDATE public.cooker_operations
  SET status = CASE
        WHEN (SELECT remaining_quantity FROM public.cooked_plant_batches
              WHERE id = v_unload.cooked_plant_batch_id) = 0 THEN 'unloaded'
        ELSE 'completed'
      END,
      unload_completed_at = v_event_at,
      updated_at = v_event_at
  WHERE id = p_cooker_operation_id;

  RETURN true;
END;
$$;


--
-- Name: consolidate_cooker_operations(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.consolidate_cooker_operations(p_cooker_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_keeper_id uuid;
  v_operation_ids uuid[];
  v_total_quantity numeric;
  v_batch_number integer;
BEGIN
  SELECT operation.id
  INTO v_keeper_id
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = p_cooker_id
    AND operation.status = 'issued'
    AND operation.transfer_completed_at IS NOT NULL
  ORDER BY operation.issued_at, operation.created_at, operation.id
  LIMIT 1
  FOR UPDATE;

  IF v_keeper_id IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT array_agg(operation.id ORDER BY operation.issued_at, operation.created_at, operation.id),
         COALESCE(sum(operation.quantity), 0)
  INTO v_operation_ids, v_total_quantity
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = p_cooker_id
    AND operation.status = 'issued'
    AND operation.transfer_completed_at IS NOT NULL;

  IF cardinality(v_operation_ids) <= 1 THEN
    RETURN v_keeper_id;
  END IF;

  SELECT min(batch.batch_number)
  INTO v_batch_number
  FROM public.cooker_plant_batches AS batch
  WHERE batch.cooker_operation_id = ANY(v_operation_ids);

  UPDATE public.cooker_operation_sources
  SET cooker_operation_id = v_keeper_id
  WHERE cooker_operation_id = ANY(v_operation_ids)
    AND cooker_operation_id <> v_keeper_id;

  UPDATE public.cooker_analysis_records AS record
  SET cooker_plant_batch_id = keeper_batch.id
  FROM public.cooker_plant_batches AS keeper_batch
  WHERE keeper_batch.cooker_operation_id = v_keeper_id
    AND record.cooker_plant_batch_id = ANY (
      SELECT batch.id
      FROM public.cooker_plant_batches AS batch
      WHERE batch.cooker_operation_id = ANY(v_operation_ids)
        AND batch.cooker_operation_id <> v_keeper_id
    );

  UPDATE public.cooker_operations
  SET quantity = v_total_quantity,
      updated_at = now()
  WHERE id = v_keeper_id;

  UPDATE public.cooker_plant_batches
  SET batch_number = COALESCE(v_batch_number, batch_number),
      total_quantity = v_total_quantity,
      remaining_quantity = v_total_quantity,
      updated_at = now()
  WHERE cooker_operation_id = v_keeper_id;

  DELETE FROM public.cooker_operations
  WHERE id = ANY(v_operation_ids)
    AND id <> v_keeper_id;

  RETURN v_keeper_id;
END;
$$;


--
-- Name: consume_from_holdings(uuid, numeric, uuid, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.consume_from_holdings(loc_id uuid, req_qty numeric, dest_id uuid DEFAULT NULL::uuid, op_id uuid DEFAULT NULL::uuid, op_name text DEFAULT NULL::text) RETURNS TABLE(movement_id uuid, holding_id uuid, moved_qty numeric, movement_time timestamp with time zone, operator_id uuid, operator_name text)
    LANGUAGE plpgsql
    AS $$
DECLARE
  remaining numeric := COALESCE(req_qty, 0);
  h RECORD;
  take_qty numeric;
  mv_id uuid;
BEGIN
  IF remaining <= 0 THEN
    RETURN;
  END IF;

  FOR h IN
    SELECT * FROM holdings
    WHERE current_location_id = loc_id AND remaining_quantity > 0
    ORDER BY load_time ASC, created_at ASC
    FOR UPDATE SKIP LOCKED
  LOOP
    take_qty := LEAST(h.remaining_quantity, remaining);

    INSERT INTO holding_movements(holding_id, movement_type, qty, movement_time, source_location_id, destination_location_id, operator_id, operator_name, created_at)
    VALUES (h.id, 'unload', take_qty, now(), loc_id, dest_id, op_id, op_name, now())
    RETURNING id INTO mv_id;

    UPDATE holdings
    SET remaining_quantity = GREATEST(0, remaining_quantity - take_qty),
        quantity_unloaded_total = COALESCE(quantity_unloaded_total, 0) + take_qty,
        current_location_id = CASE WHEN dest_id IS NOT NULL AND (COALESCE(remaining_quantity,0) - take_qty) = 0 THEN dest_id ELSE current_location_id END
    WHERE id = h.id;

    movement_id := mv_id;
    holding_id := h.id;
    moved_qty := take_qty;
    movement_time := now();
    operator_id := op_id;
    operator_name := op_name;
    RETURN NEXT;

    remaining := remaining - take_qty;
    IF remaining <= 0 THEN
      EXIT;
    END IF;
  END LOOP;

  IF remaining > 0 THEN
    RAISE EXCEPTION 'Insufficient FIFO quantity available to consume: requested % remaining %', req_qty, remaining;
  END IF;
END;
$$;


--
-- Name: copy_cooker_batch_source_lineage(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.copy_cooker_batch_source_lineage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  INSERT INTO public.cooked_plant_batch_sources (
    cooked_plant_batch_id,
    source_paddy_silo_id,
    paddy_batch_id,
    plant_batch_id,
    dried_plant_batch_id,
    quantity
  )
  SELECT
    NEW.id,
    source.source_paddy_silo_id,
    source.paddy_batch_id,
    source.plant_batch_id,
    source.dried_plant_batch_id,
    source.quantity
  FROM public.cooker_operation_sources AS source
  WHERE source.cooker_operation_id = NEW.cooker_operation_id
  ON CONFLICT DO NOTHING;

  RETURN NEW;
END;
$$;


--
-- Name: create_clean_issue_holding(text, uuid, jsonb, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_clean_issue_holding(p_equipment_type text, p_equipment_id uuid, p_allocations jsonb, p_process_done text DEFAULT NULL::text, p_dryer_source_allocations jsonb DEFAULT NULL::jsonb) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_issue_id uuid := gen_random_uuid();
  v_plant_batch_id uuid := gen_random_uuid();
  v_equipment_type text := lower(trim(p_equipment_type));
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
BEGIN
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

  PERFORM 1
  FROM public.storage_places
  WHERE id = p_equipment_id
    AND type = v_equipment_type
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Holding equipment not found';
  END IF;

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
      AND type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Source silo not found';
    END IF;

    IF v_first_source_batch_id IS NULL THEN
      v_first_source_batch_id := v_source_batch_id;
      v_first_source_batch_type := v_source_batch_type;
      v_first_source_issue_id := v_source_issue_id;
      v_first_process := NULLIF(v_allocation->>'process', '');
    END IF;
    v_total_quantity := v_total_quantity + v_quantity;
  END LOOP;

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
    );
  ELSE
    INSERT INTO public.dryer_holding_entries(
      dryer_id, plant_batch_id, quantity, status, entered_at
    ) VALUES (
      p_equipment_id, v_plant_batch_id, v_total_quantity, 'open', now()
    );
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

  RETURN v_plant_batch_id;
END;
$$;


--
-- Name: create_cooker_plant_batch_for_operation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_cooker_plant_batch_for_operation() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_plant_batch_id uuid := NEW.plant_batch_id;
  v_batch_number integer;
BEGIN
  IF NEW.id IS NULL THEN RETURN NEW; END IF;

  IF v_plant_batch_id IS NULL AND NEW.paddy_batch_id IS NOT NULL THEN
    v_plant_batch_id := public.resolve_plant_batch_for_source('paddy_batch', NEW.paddy_batch_id);
  END IF;

  IF v_plant_batch_id IS NULL AND NEW.dried_plant_batch_id IS NOT NULL THEN
    v_plant_batch_id := public.resolve_plant_batch_for_source(
      'dried_plant_batch', NEW.dried_plant_batch_id
    );
  END IF;

  IF v_plant_batch_id IS NULL THEN
    RAISE EXCEPTION 'Cooker operation has no resolvable Plant Batch';
  END IF;

  SELECT plant_batch_number INTO v_batch_number
  FROM public.plant_batches
  WHERE id = v_plant_batch_id;
  IF v_batch_number IS NULL THEN
    RAISE EXCEPTION 'Cooker operation Plant Batch was not found';
  END IF;

  UPDATE public.cooker_operations
  SET plant_batch_id = v_plant_batch_id,
      updated_at = now()
  WHERE id = NEW.id
    AND plant_batch_id IS DISTINCT FROM v_plant_batch_id;

  INSERT INTO public.cooker_plant_batches(
    cooker_operation_id, batch_number, total_quantity, remaining_quantity,
    process, process_done, variety, status
  ) VALUES (
    NEW.id,
    v_batch_number,
    NEW.quantity,
    NEW.quantity,
    COALESCE(NEW.source_process, NEW.process),
    COALESCE(NEW.process_done, 'steam'),
    COALESCE(NEW.source_variety, '—'),
    CASE WHEN NEW.status IN ('issued', 'cooking', 'completed', 'unloading') THEN NEW.status ELSE 'issued' END
  )
  ON CONFLICT (cooker_operation_id) DO UPDATE
  SET batch_number = EXCLUDED.batch_number,
      process = EXCLUDED.process,
      process_done = EXCLUDED.process_done,
      variety = EXCLUDED.variety,
      updated_at = now();

  RETURN NEW;
END;
$$;


--
-- Name: create_dried_plant_batch(uuid, uuid, uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_dried_plant_batch(p_dryer_id uuid, p_dryer_run_id uuid, p_plant_batch_ids uuid[]) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_batch_id uuid;
  v_batch_number integer;
  v_total_qty numeric(12,3) := 0;
  v_plant_batch_id uuid;
  v_source_qty numeric(12,3);
BEGIN
  SELECT COALESCE(SUM(de.qty), 0)
  INTO v_total_qty
  FROM public.drying_events de
  JOIN public.plant_batches pb ON de.drying_session_id = pb.drying_session_id
  WHERE de.dryer_id = p_dryer_id
    AND pb.id = ANY(p_plant_batch_ids)
    AND de.status IN ('issued', 'unloaded')
    AND de.qty > 0
    AND (de.unload_silo_id IS NULL OR de.unload_silo_id::text = '')
    AND NOT EXISTS (
      SELECT 1
      FROM public.dried_plant_batch_sources previous_source
      JOIN public.dried_plant_batches previous_batch
        ON previous_batch.id = previous_source.dried_plant_batch_id
      WHERE previous_source.plant_batch_id = pb.id
        AND previous_batch.dryer_id = p_dryer_id
        AND COALESCE(previous_batch.remaining_quantity, previous_batch.total_quantity - COALESCE(previous_batch.unloaded_quantity, 0)) <= 0
    );

  v_batch_number := nextval('public.dried_plant_batch_seq');

  INSERT INTO public.dried_plant_batches (
    dryer_id,
    dryer_run_id,
    batch_number,
    total_quantity,
    status,
    started_at
  ) VALUES (
    p_dryer_id,
    p_dryer_run_id,
    v_batch_number,
    v_total_qty,
    'active',
    now()
  )
  RETURNING id INTO v_batch_id;

  FOREACH v_plant_batch_id IN ARRAY p_plant_batch_ids
  LOOP
    SELECT COALESCE(SUM(de.qty), 0)
    INTO v_source_qty
    FROM public.drying_events de
    JOIN public.plant_batches pb ON de.drying_session_id = pb.drying_session_id
    WHERE de.dryer_id = p_dryer_id
      AND pb.id = v_plant_batch_id
      AND de.status IN ('issued', 'unloaded')
      AND de.qty > 0
      AND (de.unload_silo_id IS NULL OR de.unload_silo_id::text = '')
      AND NOT EXISTS (
        SELECT 1
        FROM public.dried_plant_batch_sources previous_source
        JOIN public.dried_plant_batches previous_batch
          ON previous_batch.id = previous_source.dried_plant_batch_id
        WHERE previous_source.plant_batch_id = pb.id
          AND previous_batch.dryer_id = p_dryer_id
          AND COALESCE(previous_batch.remaining_quantity, previous_batch.total_quantity - COALESCE(previous_batch.unloaded_quantity, 0)) <= 0
      );

    IF v_source_qty > 0 THEN
      INSERT INTO public.dried_plant_batch_sources (
        dried_plant_batch_id,
        plant_batch_id,
        source_quantity
      ) VALUES (v_batch_id, v_plant_batch_id, v_source_qty);
    END IF;
  END LOOP;

  RETURN v_batch_id;
END;
$$;


--
-- Name: create_govt_obligation_for_batch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.create_govt_obligation_for_batch() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.owner_type = 'government' THEN
    INSERT INTO public.govt_obligations (agency_id, batch_id, paddy_received_qtl, rice_due_qtl)
    VALUES (NEW.govt_agency_id, NEW.id, NEW.net_quantity_qtl, ROUND(NEW.net_quantity_qtl * 0.67, 3));
  END IF;
  RETURN NEW;
END; $$;


--
-- Name: email_for_username(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.email_for_username(_username text) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT email FROM public.profiles WHERE lower(username) = lower(_username) LIMIT 1
$$;


--
-- Name: ensure_allocation_plant_batch(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ensure_allocation_plant_batch(p_allocation_key text, p_drying_session_id text, p_paddy_batch_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_id uuid;
  v_session text := NULLIF(trim(p_drying_session_id), '');
BEGIN
  SELECT id INTO v_id
  FROM public.plant_batches
  WHERE allocation_identity_key = p_allocation_key;
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_allocation_key, 0));

  SELECT id INTO v_id
  FROM public.plant_batches
  WHERE allocation_identity_key = p_allocation_key;
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;

  INSERT INTO public.plant_batches(
    drying_session_id, paddy_batch_id, plant_batch_number, allocation_identity_key
  ) VALUES (
    COALESCE(v_session, 'allocation-' || p_allocation_key),
    p_paddy_batch_id,
    nextval('public.plant_batch_seq'),
    p_allocation_key
  )
  RETURNING id INTO v_id;
  RETURN v_id;
EXCEPTION WHEN unique_violation THEN
  SELECT id INTO v_id
  FROM public.plant_batches
  WHERE allocation_identity_key = p_allocation_key;
  IF v_id IS NULL THEN RAISE; END IF;
  RETURN v_id;
END;
$$;


--
-- Name: ensure_global_plant_batch(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ensure_global_plant_batch(p_drying_session_id text DEFAULT NULL::text, p_paddy_batch_id uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_session text := NULLIF(trim(p_drying_session_id), '');
BEGIN
  IF v_session IS NOT NULL THEN
    RETURN public.ensure_plant_batch_for_allocation(
      'dryer-session:' || v_session,
      v_session,
      p_paddy_batch_id
    );
  END IF;

  IF p_paddy_batch_id IS NULL THEN
    RETURN NULL;
  END IF;

  -- This compatibility path is for callers that already have a Plant Batch
  -- source. New raw Cooker entry uses the allocation-scoped RPC below.
  RETURN public.ensure_plant_batch_for_allocation(
    'raw-input:' || p_paddy_batch_id::text,
    NULL,
    p_paddy_batch_id
  );
END;
$$;


--
-- Name: ensure_plant_batch_for_allocation(text, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ensure_plant_batch_for_allocation(p_allocation_identity_key text, p_drying_session_id text DEFAULT NULL::text, p_paddy_batch_id uuid DEFAULT NULL::uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_key text := NULLIF(trim(p_allocation_identity_key), '');
  v_session text := NULLIF(trim(p_drying_session_id), '');
  v_id uuid;
BEGIN
  IF v_key IS NULL THEN
    RAISE EXCEPTION 'A first-entry allocation identity is required';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(v_key, 0));

  SELECT id INTO v_id
  FROM public.plant_batches
  WHERE allocation_identity_key = v_key
  LIMIT 1;
  IF v_id IS NOT NULL THEN
    RETURN v_id;
  END IF;

  -- Preserve a Plant Batch already created for this Dryer session before the
  -- allocation identity column was introduced.
  IF v_session IS NOT NULL THEN
    SELECT id INTO v_id
    FROM public.plant_batches
    WHERE drying_session_id = v_session
    LIMIT 1;
    IF v_id IS NOT NULL THEN
      UPDATE public.plant_batches
      SET allocation_identity_key = COALESCE(allocation_identity_key, v_key),
          paddy_batch_id = COALESCE(paddy_batch_id, p_paddy_batch_id),
          updated_at = now()
      WHERE id = v_id;
      RETURN v_id;
    END IF;
  END IF;

  INSERT INTO public.plant_batches(
    drying_session_id, paddy_batch_id, plant_batch_number, allocation_identity_key
  ) VALUES (
    COALESCE(v_session, 'allocation-' || v_key),
    p_paddy_batch_id,
    nextval('public.plant_batch_seq'),
    v_key
  )
  RETURNING id INTO v_id;

  RETURN v_id;
EXCEPTION WHEN unique_violation THEN
  SELECT id INTO v_id
  FROM public.plant_batches
  WHERE allocation_identity_key = v_key
  LIMIT 1;
  IF v_id IS NULL THEN
    RAISE;
  END IF;
  RETURN v_id;
END;
$$;


--
-- Name: ensure_plant_batch_for_input(uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ensure_plant_batch_for_input(p_paddy_batch_id uuid, p_drying_session_id text DEFAULT NULL::text) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT public.ensure_global_plant_batch(p_drying_session_id, p_paddy_batch_id);
$$;


--
-- Name: ensure_plant_batch_for_session(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.ensure_plant_batch_for_session(p_drying_session_id text) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT public.ensure_global_plant_batch(p_drying_session_id, NULL::uuid);
$$;


--
-- Name: export_master_reset_backup(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.export_master_reset_backup() RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_table record;
  v_columns text;
  v_statements text;
  v_backup text := '-- Mill Operations backup generated at ' || now() || E'\n\n';
BEGIN
  IF NOT public.is_owner(auth.uid()) THEN
    RAISE EXCEPTION 'Only the owner can download a master reset backup';
  END IF;

  v_backup := v_backup || 'BEGIN;' || E'\n\n';

  FOR v_table IN
    SELECT c.relname AS table_name
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind = 'r'
      AND c.relname NOT LIKE 'spatial_%'
      AND c.relname NOT IN ('schema_migrations')
    ORDER BY c.relname
  LOOP
    SELECT string_agg(format('%I', a.attname), ', ' ORDER BY a.attnum)
    INTO v_columns
    FROM pg_attribute a
    WHERE a.attrelid = format('public.%I', v_table.table_name)::regclass
      AND a.attnum > 0
      AND NOT a.attisdropped;

    EXECUTE format(
      'SELECT string_agg(''INSERT INTO public.%I (%s) VALUES ('' || values_sql || '')'', E''\n'' ORDER BY row_number)
       FROM (
         SELECT row_number() OVER () AS row_number,
                (SELECT string_agg(
                   CASE WHEN pair.value IS NULL THEN ''NULL'' ELSE quote_literal(pair.value) END,
                   '', '' ORDER BY attrs.attnum
                 )
                 FROM jsonb_each_text(to_jsonb(row_data)) pair
                 JOIN pg_attribute attrs
                   ON attrs.attrelid = %L::regclass
                  AND attrs.attname = pair.key
                ) AS values_sql
         FROM public.%I row_data
       ) rows_sql',
      v_table.table_name, v_columns,
      format('public.%I', v_table.table_name), v_table.table_name
    ) INTO v_statements;

    IF v_statements IS NOT NULL THEN
      v_backup := v_backup || '-- ' || v_table.table_name || E'\n' || v_statements || E'\n\n';
    END IF;
  END LOOP;

  v_backup := v_backup || 'COMMIT;' || E'\n';
  RETURN v_backup;
END;
$$;


--
-- Name: generate_polish_batch_number(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.generate_polish_batch_number() RETURNS text
    LANGUAGE sql
    AS $$
SELECT 'POLISH-' || to_char(now(),'YYYY') || '-' || lpad(nextval('public.polish_batch_seq')::text, 4, '0');
$$;


--
-- Name: get_batch_remaining(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_batch_remaining(batch_id uuid) RETURNS numeric
    LANGUAGE sql
    AS $$
  SELECT COALESCE(total_issued_qty, 0) - COALESCE(total_used_qty, 0)
  FROM public.paddy_batches
  WHERE id = batch_id;
$$;


--
-- Name: get_dried_batch_processes_and_varieties(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_dried_batch_processes_and_varieties(p_dried_batch_id uuid) RETURNS TABLE(processes text[], varieties text[])
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_processes text[];
  v_varieties text[];
BEGIN
  SELECT
    array_agg(DISTINCT de.process) FILTER (WHERE de.process IS NOT NULL AND de.process != ''),
    array_agg(DISTINCT de.variety) FILTER (WHERE de.variety IS NOT NULL AND de.variety != '')
  INTO v_processes, v_varieties
  FROM public.dried_plant_batch_sources dpbs
  JOIN public.plant_batches pb ON dpbs.plant_batch_id = pb.id
  JOIN public.drying_events de ON de.plant_batch_id = pb.id
  WHERE dpbs.dried_plant_batch_id = p_dried_batch_id
  ORDER BY de.created_at DESC;

  processes := COALESCE(v_processes, ARRAY[]::text[]);
  varieties := COALESCE(v_varieties, ARRAY[]::text[]);
  RETURN NEXT;
END;
$$;


--
-- Name: get_dried_batch_sources(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_dried_batch_sources(p_dried_batch_id uuid) RETURNS TABLE(plant_batch_id uuid, plant_batch_number integer, source_quantity numeric, process text, variety text)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  RETURN QUERY
  SELECT
    pb.id,
    pb.plant_batch_number,
    dpbs.source_quantity,
    (SELECT process FROM public.drying_events
     WHERE plant_batch_id = pb.id
     ORDER BY created_at DESC
     LIMIT 1) AS process,
    (SELECT variety FROM public.drying_events
     WHERE plant_batch_id = pb.id
     ORDER BY created_at DESC
     LIMIT 1) AS variety
  FROM public.dried_plant_batch_sources dpbs
  JOIN public.plant_batches pb ON dpbs.plant_batch_id = pb.id
  WHERE dpbs.dried_plant_batch_id = p_dried_batch_id
  ORDER BY pb.plant_batch_number;
END;
$$;


--
-- Name: get_latest_storage_activity(uuid[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_latest_storage_activity(place_ids uuid[]) RETURNS TABLE(physical_place_id uuid, event_type text, workflow_type text, workflow_id uuid, quantity numeric, unit text, source_place_id uuid, destination_place_id uuid, event_at timestamp with time zone, metadata jsonb, created_at timestamp with time zone)
    LANGUAGE sql STABLE
    SET search_path TO 'public'
    AS $$
  WITH latest AS (
    SELECT DISTINCT ON (e.physical_place_id)
      e.*
    FROM public.storage_activity_events AS e
    WHERE e.physical_place_id = ANY(place_ids)
    ORDER BY e.physical_place_id, e.event_at DESC, e.created_at DESC, e.id DESC
  ),
  process_done_history AS (
    SELECT DISTINCT ON (e.physical_place_id)
      e.physical_place_id,
      NULLIF(e.metadata ->> 'process_done', '') AS process_done
    FROM public.storage_activity_events AS e
    WHERE e.physical_place_id = ANY(place_ids)
      AND NULLIF(e.metadata ->> 'process_done', '') IS NOT NULL
    ORDER BY e.physical_place_id, e.event_at DESC, e.created_at DESC, e.id DESC
  )
  SELECT
    latest.physical_place_id,
    latest.event_type,
    latest.workflow_type,
    latest.workflow_id,
    latest.quantity,
    latest.unit,
    latest.source_place_id,
    latest.destination_place_id,
    latest.event_at,
    CASE
      WHEN NULLIF(latest.metadata ->> 'process_done', '') IS NOT NULL
        THEN latest.metadata
      WHEN process_done_history.process_done IS NOT NULL
        THEN COALESCE(latest.metadata, '{}'::jsonb)
          || jsonb_build_object('process_done', process_done_history.process_done)
      ELSE latest.metadata
    END AS metadata,
    latest.created_at
  FROM latest
  LEFT JOIN process_done_history
    ON process_done_history.physical_place_id = latest.physical_place_id;
$$;


--
-- Name: get_next_input_batch_name(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_next_input_batch_name() RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  next_number INT;
BEGIN
  next_number := nextval('public.paddy_issue_batch_seq');
  RETURN 'INPUT BATCH ' || next_number;
END;
$$;


--
-- Name: guard_cooker_destination_metadata(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_cooker_destination_metadata() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_existing public.cooker_operations;
BEGIN
  IF COALESCE((SELECT quantity FROM public.storage_places WHERE id = NEW.cooker_id), 0) <= 0 THEN
    RETURN NEW;
  END IF;

  SELECT * INTO v_existing
  FROM public.cooker_operations
  WHERE cooker_id = NEW.cooker_id
    AND status IN ('issued', 'cooking', 'completed', 'unloading')
    AND transfer_completed_at IS NULL
  ORDER BY issued_at DESC
  LIMIT 1;

  IF FOUND AND v_existing.source_variety IS NOT NULL
     AND NEW.source_variety IS NOT NULL
     AND v_existing.source_variety IS DISTINCT FROM NEW.source_variety THEN
    RAISE EXCEPTION 'Cooker already contains a different variety';
  END IF;
  IF FOUND AND v_existing.source_process IS NOT NULL
     AND NEW.source_process IS NOT NULL
     AND v_existing.source_process IS DISTINCT FROM NEW.source_process THEN
    RAISE EXCEPTION 'Cooker already contains a different source process';
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: guard_direct_dryer_unload_locations(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_direct_dryer_unload_locations() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.status = 'unloaded' AND NEW.unload_silo_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.active_unload_batches AS batch
      JOIN public.active_unload_destinations AS destination
        ON destination.active_unload_batch_id = batch.id
      WHERE batch.status = 'transfer_pending'
        AND batch.dryer_id = NEW.dryer_id
        AND destination.target_silo_id = NEW.unload_silo_id
    ) THEN
      PERFORM public.assert_storage_locations_available(
        ARRAY_REMOVE(ARRAY[NEW.dryer_id, NEW.unload_silo_id], NULL)
      );
    END IF;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: guard_intake_storage_locations(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.guard_intake_storage_locations() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.unload_completed_at IS NOT NULL AND OLD.unload_completed_at IS NULL THEN
    PERFORM public.assert_storage_locations_available(
      ARRAY_REMOVE(ARRAY[NEW.paddy_silo_id, NEW.batti_id], NULL)
    );
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: handle_new_user(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.handle_new_user() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE uc INT; req TEXT; uname TEXT;
BEGIN
  uname := NEW.raw_user_meta_data->>'username';
  INSERT INTO public.profiles (id, username, full_name, email)
    VALUES (NEW.id, uname, NEW.raw_user_meta_data->>'full_name', NEW.email)
    ON CONFLICT DO NOTHING;
  SELECT COUNT(*) INTO uc FROM auth.users;
  IF uc = 1 THEN
    INSERT INTO public.user_roles (user_id, role) VALUES (NEW.id, 'owner') ON CONFLICT DO NOTHING;
    RETURN NEW;
  END IF;
  req := NEW.raw_user_meta_data->>'requested_role';
  IF req IN ('intake_clerk','procurement_manager','production_operator','sales_executive','accounts') THEN
    INSERT INTO public.user_roles (user_id, role) VALUES (NEW.id, req::app_role) ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END; $$;


--
-- Name: has_role(uuid, public.app_role); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.has_role(_user_id uuid, _role public.app_role) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _user_id AND role = _role)
$$;


--
-- Name: is_owner(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.is_owner(_user_id uuid) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _user_id AND role = 'owner')
$$;


--
-- Name: issue_to_cooker(uuid, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_to_cooker(p_cooker_id uuid, p_allocations jsonb, p_process text) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT public.create_clean_issue_holding('cooker', p_cooker_id, p_allocations, p_process, NULL::jsonb);
$$;


--
-- Name: issue_to_cooker_create_operation(uuid, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_to_cooker_create_operation(p_cooker_id uuid, p_allocations jsonb, p_process text) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT public.create_clean_issue_holding('cooker', p_cooker_id, p_allocations, p_process, NULL::jsonb);
$$;


--
-- Name: issue_to_cooker_load(uuid, jsonb, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_to_cooker_load(p_cooker_id uuid, p_allocations jsonb, p_process text) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT public.create_clean_issue_holding('cooker', p_cooker_id, p_allocations, p_process, NULL::jsonb);
$$;


--
-- Name: issue_to_mill(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.issue_to_mill(p_source_silo_id uuid, p_source_event_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_event public.drying_events;
  v_issue public.paddy_issued_for_production;
  v_batch public.paddy_batches;
  v_transfer_id uuid;
  v_new_issue_id uuid;
  v_silo_qty numeric;
  v_issue_name text;
  v_event_at timestamptz := now();
BEGIN
  SELECT * INTO v_event FROM public.drying_events WHERE id = p_source_event_id AND status = 'unloaded' FOR UPDATE;
  IF NOT FOUND OR v_event.unload_silo_id <> p_source_silo_id THEN RAISE EXCEPTION 'Selected Mill source batch is not eligible'; END IF;
  SELECT quantity INTO v_silo_qty FROM public.storage_places WHERE id = p_source_silo_id AND type = 'mill_paddy_silo' FOR UPDATE;
  IF NOT FOUND OR COALESCE(v_silo_qty, 0) < v_event.qty THEN RAISE EXCEPTION 'Mill Paddy Silo does not have enough quantity'; END IF;
  SELECT * INTO v_issue FROM public.paddy_issued_for_production WHERE id = v_event.paddy_issued_for_production_id;
  SELECT * INTO v_batch FROM public.paddy_batches WHERE id = v_issue.batch_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Selected source batch is missing paddy batch data'; END IF;
  v_issue_name := 'MILL BATCH ' || to_char(v_event_at, 'YYYYMMDDHH24MISSMS') || '-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 6);
  INSERT INTO public.paddy_issued_for_production(batch_id, issued_qty, issued_date, issue_name, issued_at, process)
  VALUES(v_batch.id, v_event.qty, v_event_at, v_issue_name, v_event_at, COALESCE(v_event.process, v_issue.process, 'raw rice')) RETURNING id INTO v_new_issue_id;
  INSERT INTO public.mill_transfers(source_silo_id, source_event_id, paddy_batch_id, paddy_issued_for_production_id, batch_number, quantity, variety, process, issued_at)
  VALUES(p_source_silo_id, p_source_event_id, v_batch.id, v_new_issue_id, v_issue_name, v_event.qty, COALESCE(v_event.variety, v_batch.variety), COALESCE(v_event.process, v_issue.process, 'raw rice'), v_event_at)
  RETURNING id INTO v_transfer_id;
  UPDATE public.drying_events SET status = 'issued_to_production' WHERE id = p_source_event_id;
  UPDATE public.storage_places SET quantity = quantity - v_event.qty, activity_status = 'unloading', unloading_qty = v_event.qty WHERE id = p_source_silo_id;
  INSERT INTO public.storage_activity_events(physical_place_id,event_type,workflow_type,workflow_id,quantity,unit,source_place_id,destination_place_id,event_at,metadata,created_by)
  VALUES(p_source_silo_id, 'unloading_started', 'issue_to_mill', v_transfer_id, v_event.qty, 'qtl', p_source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name','To Mill','variety',COALESCE(v_event.variety, v_batch.variety),'process',COALESCE(v_event.process, v_issue.process, 'raw rice')), auth.uid());
  RETURN v_transfer_id;
END;
$$;


--
-- Name: link_cooked_batch_to_cooker_plant_batch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.link_cooked_batch_to_cooker_plant_batch() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.cooked_plant_batches
  SET cooker_plant_batch_id = parent.id
  FROM public.cooker_plant_batches AS parent
  WHERE parent.cooker_operation_id = NEW.cooker_operation_id
    AND public.cooked_plant_batches.id = NEW.id
    AND public.cooked_plant_batches.cooker_plant_batch_id IS NULL;

  UPDATE public.cooker_plant_batches
  SET status = 'completed', updated_at = now()
  WHERE cooker_operation_id = NEW.cooker_operation_id;
  RETURN NEW;
END;
$$;


--
-- Name: link_dryer_unload_event_to_dried_batch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.link_dryer_unload_event_to_dried_batch() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.status = 'unloaded'
     AND NEW.unload_silo_id IS NOT NULL
     AND NEW.dried_plant_batch_id IS NULL THEN
    SELECT batch.dried_plant_batch_id
    INTO NEW.dried_plant_batch_id
    FROM public.active_unload_batches AS batch
    JOIN public.active_unload_destinations AS destination
      ON destination.active_unload_batch_id = batch.id
    WHERE batch.status = 'transfer_pending'
      AND batch.dryer_id = NEW.dryer_id
      AND destination.target_silo_id = NEW.unload_silo_id
    ORDER BY batch.started_at DESC
    LIMIT 1;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: lock_active_unload_destination(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_active_unload_destination() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_batch record;
BEGIN
  SELECT status INTO v_batch FROM public.active_unload_batches WHERE id = NEW.active_unload_batch_id;
  IF v_batch.status = 'transfer_pending' THEN
    PERFORM public.acquire_storage_location_lock(NEW.target_silo_id, 'dryer_unload', NEW.active_unload_batch_id::text, 'transfer_pending');
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: lock_cooker_operation_source(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_cooker_operation_source() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation record;
BEGIN
  SELECT status, transfer_completed_at INTO v_operation
  FROM public.cooker_operations WHERE id = NEW.cooker_operation_id;
  IF v_operation.status = 'issued' AND v_operation.transfer_completed_at IS NULL THEN
    PERFORM public.acquire_storage_location_lock(NEW.source_paddy_silo_id, 'cooker_load', NEW.cooker_operation_id::text, 'transfer_pending');
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: lock_cooker_unload_destination(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.lock_cooker_unload_destination() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_batch record;
BEGIN
  SELECT status INTO v_batch
  FROM public.cooker_unload_batches
  WHERE id = NEW.cooker_unload_batch_id;
  IF v_batch.status = 'transfer_pending' THEN
    PERFORM public.acquire_storage_location_lock(NEW.target_silo_id, 'cooker_unload', NEW.cooker_unload_batch_id::text, 'transfer_pending');
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: master_reset(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.master_reset() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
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
$$;


--
-- Name: master_reset_legacy(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.master_reset_legacy() RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NOT public.is_owner(auth.uid()) THEN
    RAISE EXCEPTION 'Only the owner can perform a master reset';
  END IF;

  IF to_regclass('public.batch_audit_log') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.batch_audit_log RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.collections') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.collections RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.expenses') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.expenses RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.govt_obligations') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.govt_obligations RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.paddy_intakes') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.paddy_intakes RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.procurements') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.procurements RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.production_runs') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.production_runs RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.polishing_runs') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.polishing_runs RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.polishing_batches') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.polishing_batches RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.polishing_batch_polishers') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.polishing_batch_polishers RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.polishing_batch_destinations') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.polishing_batch_destinations RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.sales') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.sales RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.rice_sales') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.rice_sales RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.supplier_payments') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.supplier_payments RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.paddy_batches') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.paddy_batches RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.rice_batches') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.rice_batches RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.paddy_production_issues') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.paddy_production_issues RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.paddy_issued_for_production') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.paddy_issued_for_production RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.paddy_issued_for_production_delete_actions') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.paddy_issued_for_production_delete_actions RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.input_batch_timeline_events') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.input_batch_timeline_events RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.input_batch_timeline') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.input_batch_timeline RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.drying_events') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.drying_events RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.analysis_records') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.analysis_records RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.plant_batches') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.plant_batches RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.dried_plant_batch_sources') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.dried_plant_batch_sources RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.dryer_runs') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.dryer_runs RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.dried_plant_batches') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.dried_plant_batches RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.active_unload_destinations') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.active_unload_destinations RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.active_unload_batches') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.active_unload_batches RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.godown_lot_inventory') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.godown_lot_inventory RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.holding_movements') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.holding_movements RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.holdings') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.holdings RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.loans') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.loans RESTART IDENTITY CASCADE';
  END IF;

  IF to_regclass('public.interest_calculations') IS NOT NULL THEN
    EXECUTE 'TRUNCATE TABLE public.interest_calculations RESTART IDENTITY CASCADE';
  END IF;

  UPDATE public.inventory
  SET quantity_qtl = 0,
      updated_at = now()
  WHERE product IS NOT NULL;

  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'storage_places'
      AND column_name = 'remarks'
  ) THEN
    EXECUTE 'UPDATE public.storage_places SET quantity = 0, remarks = NULL, activity_status = ''holding'', loading_qty_qtl = 0, loading_started_at = NULL, loaded_at = NULL, loading_issue_id = NULL, loading_batti_id = NULL, loading_process = NULL, loading_variety = NULL, loading_started_by = NULL, loading_completed_by = NULL, drying_status = ''holding'', drying_started_at = NULL, drying_completed_at = NULL, drying_qty = NULL, drying_session_id = NULL, drying_started_by = NULL, drying_completed_by = NULL, unloading_qty = 0, dryer_operating_status = ''off'' WHERE TRUE';
  ELSE
    EXECUTE 'UPDATE public.storage_places SET quantity = 0, activity_status = ''holding'', loading_qty_qtl = 0, loading_started_at = NULL, loaded_at = NULL, loading_issue_id = NULL, loading_batti_id = NULL, loading_process = NULL, loading_variety = NULL, loading_started_by = NULL, loading_completed_by = NULL, drying_status = ''holding'', drying_started_at = NULL, drying_completed_at = NULL, drying_qty = NULL, drying_session_id = NULL, drying_started_by = NULL, drying_completed_by = NULL, unloading_qty = 0, dryer_operating_status = ''off'' WHERE TRUE';
  END IF;

  UPDATE public.mill_settings
  SET opening_balances_set = false,
      opening_cash = 0,
      opening_bank = 0,
      set_at = NULL,
      updated_at = now()
  WHERE id = 1;

  IF to_regclass('public.batch_seq') IS NOT NULL THEN
    EXECUTE 'ALTER SEQUENCE public.batch_seq RESTART WITH 1';
  END IF;

  IF to_regclass('public.paddy_issue_batch_seq') IS NOT NULL THEN
    EXECUTE 'ALTER SEQUENCE public.paddy_issue_batch_seq RESTART WITH 1';
  END IF;

  IF to_regclass('public.polish_batch_seq') IS NOT NULL THEN
    EXECUTE 'ALTER SEQUENCE public.polish_batch_seq RESTART WITH 1';
  END IF;

  IF to_regclass('public.plant_batch_seq') IS NOT NULL THEN
    EXECUTE 'ALTER SEQUENCE public.plant_batch_seq RESTART WITH 1';
  END IF;

  IF to_regclass('public.dried_plant_batch_seq') IS NOT NULL THEN
    EXECUTE 'ALTER SEQUENCE public.dried_plant_batch_seq RESTART WITH 1';
  END IF;
END $$;


--
-- Name: next_batch_number(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.next_batch_number() RETURNS text
    LANGUAGE sql
    SET search_path TO 'public'
    AS $$
  SELECT 'PB-' || to_char(now(),'YYYY') || '-' || lpad(nextval('public.batch_seq')::text, 4, '0')
$$;


--
-- Name: next_dryer_run_number(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.next_dryer_run_number(p_dryer_id uuid, p_dried_plant_batch_id uuid) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
    v_next_number integer;
BEGIN
    SELECT COALESCE(MAX(dr.run_number), 0) + 1
    INTO v_next_number
    FROM public.dryer_runs dr
    WHERE dr.dryer_id = p_dryer_id
      AND dr.dried_plant_batch_id = p_dried_plant_batch_id;

    RETURN v_next_number;
END;
$$;


--
-- Name: persist_dryer_direct_sources(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.persist_dryer_direct_sources() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_session_id text;
BEGIN
  SELECT drying_session_id INTO v_session_id
  FROM public.drying_events
  WHERE dryer_id = NEW.dryer_id
    AND drying_session_id IN (
      SELECT drying_session_id
      FROM public.dryer_source_allocations
    )
  ORDER BY created_at DESC
  LIMIT 1;

  IF v_session_id IS NULL THEN RETURN NEW; END IF;

  DELETE FROM public.dried_plant_batch_sources
  WHERE dried_plant_batch_id = NEW.id;

  INSERT INTO public.dried_plant_batch_sources(
    dried_plant_batch_id, plant_batch_id, dried_source_batch_id,
    cooked_plant_batch_id, source_quantity
  )
  SELECT
    NEW.id,
    CASE WHEN source_type = 'plant_batch' THEN source_batch_id END,
    CASE WHEN source_type = 'dried_plant_batch' THEN source_batch_id END,
    CASE WHEN source_type = 'cooked_plant_batch' THEN source_batch_id END,
    quantity
  FROM public.dryer_source_allocations
  WHERE drying_session_id = v_session_id;

  UPDATE public.dried_plant_batches
  SET total_quantity = COALESCE((
        SELECT SUM(source_quantity)
        FROM public.dried_plant_batch_sources
        WHERE dried_plant_batch_id = NEW.id
      ), total_quantity),
      remaining_quantity = COALESCE((
        SELECT SUM(source_quantity)
        FROM public.dried_plant_batch_sources
        WHERE dried_plant_batch_id = NEW.id
      ), remaining_quantity)
  WHERE id = NEW.id;

  RETURN NEW;
END;
$$;


--
-- Name: prepare_cooker_operation_lineage(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prepare_cooker_operation_lineage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  -- Raw Cooker operations receive their Plant Batch only after the source
  -- allocation row is inserted, because that row is the portion identity.
  IF NEW.dried_plant_batch_id IS NULL
     AND NEW.paddy_issued_for_production_id IS NOT NULL THEN
    NEW.plant_batch_id := NULL;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: prepare_cooker_source_allocation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prepare_cooker_source_allocation() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_plant_batch_id uuid;
BEGIN
  -- A production issue identifies a raw first-entry allocation. Do not let
  -- an operation-level Plant Batch supplied by an older RPC collapse rows.
  IF NEW.paddy_issued_for_production_id IS NOT NULL
     AND NEW.dried_plant_batch_id IS NULL THEN
    SELECT issue.batch_id INTO v_plant_batch_id
    FROM public.paddy_issued_for_production issue
    WHERE issue.id = NEW.paddy_issued_for_production_id;

    v_plant_batch_id := public.ensure_allocation_plant_batch(
      'cooker-allocation:' || NEW.id::text,
      NULL,
      v_plant_batch_id
    );
    NEW.paddy_batch_id := NULL;
  ELSIF NEW.plant_batch_id IS NOT NULL THEN
    v_plant_batch_id := NEW.plant_batch_id;
  ELSIF NEW.paddy_batch_id IS NOT NULL THEN
    v_plant_batch_id := public.ensure_allocation_plant_batch(
      'cooker-allocation:' || NEW.id::text,
      NULL,
      NEW.paddy_batch_id
    );
    NEW.paddy_batch_id := NULL;
  ELSIF NEW.dried_plant_batch_id IS NOT NULL THEN
    v_plant_batch_id := public.resolve_plant_batch_for_source(
      'dried_plant_batch',
      NEW.dried_plant_batch_id
    );
  END IF;

  IF v_plant_batch_id IS NULL THEN
    RAISE EXCEPTION 'Cooker source allocation has no resolvable Plant Batch';
  END IF;

  NEW.plant_batch_id := v_plant_batch_id;
  RETURN NEW;
END;
$$;


--
-- Name: prepare_dryer_source_allocation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prepare_dryer_source_allocation() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_plant_batch_id uuid;
BEGIN
  IF NEW.source_type = 'plant_batch' THEN
    SELECT pb.id INTO v_plant_batch_id
    FROM public.plant_batches pb
    WHERE pb.id = NEW.source_batch_id;

    IF v_plant_batch_id IS NULL THEN
      PERFORM 1
      FROM public.paddy_batches
      WHERE id = NEW.source_batch_id;
      IF FOUND THEN
        v_plant_batch_id := public.ensure_allocation_plant_batch(
          'dryer-allocation:' || NEW.id::text,
          NEW.drying_session_id,
          NEW.source_batch_id
        );
        NEW.source_batch_id := v_plant_batch_id;
      END IF;
    END IF;
  ELSIF NEW.source_type = 'paddy_batch' THEN
    v_plant_batch_id := public.ensure_allocation_plant_batch(
      'dryer-allocation:' || NEW.id::text,
      NEW.drying_session_id,
      NEW.source_batch_id
    );
    NEW.source_type := 'plant_batch';
    NEW.source_batch_id := v_plant_batch_id;
  ELSE
    v_plant_batch_id := public.resolve_plant_batch_for_source(
      NEW.source_type,
      NEW.source_batch_id
    );
  END IF;

  IF v_plant_batch_id IS NULL THEN
    RAISE EXCEPTION 'Dryer source allocation has no resolvable Plant Batch';
  END IF;

  NEW.plant_batch_id := v_plant_batch_id;
  RETURN NEW;
END;
$$;


--
-- Name: proc_outstanding(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.proc_outstanding() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.payment_mode = 'credit' THEN
    UPDATE public.suppliers SET outstanding = outstanding + NEW.total_amount WHERE id = NEW.supplier_id;
  END IF;
  RETURN NEW;
END; $$;


--
-- Name: prod_apply(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prod_apply() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  b RECORD;
  existing_used_qtl NUMERIC(18,3);
  requested_remaining NUMERIC(18,3);
  post_run_remaining NUMERIC(18,3);
BEGIN
  SELECT * INTO b FROM public.paddy_batches WHERE id = NEW.batch_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Batch not found: %', NEW.batch_id;
  END IF;

  SELECT COALESCE(SUM(paddy_used_qtl), 0) INTO existing_used_qtl
  FROM public.production_runs
  WHERE batch_id = NEW.batch_id;

  IF COALESCE(b.production_request_quantity, 0) > 0 THEN
    requested_remaining := COALESCE(b.production_request_quantity, 0) - existing_used_qtl;
    IF NEW.paddy_used_qtl > requested_remaining THEN
      RAISE EXCEPTION 'Used quantity (%) exceeds issued remaining (%)', NEW.paddy_used_qtl, requested_remaining;
    END IF;

    UPDATE public.paddy_batches
    SET production_request_remaining = COALESCE(b.production_request_quantity, 0) - existing_used_qtl,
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
$$;


--
-- Name: prod_update_apply(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prod_update_apply() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.rice_qtl <> OLD.rice_qtl THEN
    UPDATE public.inventory SET quantity_qtl = quantity_qtl + (NEW.rice_qtl - OLD.rice_qtl), updated_at = now() WHERE product = 'rice';
  END IF;
  IF NEW.bran_qtl <> OLD.bran_qtl THEN
    UPDATE public.inventory SET quantity_qtl = quantity_qtl + (NEW.bran_qtl - OLD.bran_qtl), updated_at = now() WHERE product = 'bran';
  END IF;
  IF NEW.broken_rice_qtl <> OLD.broken_rice_qtl THEN
    UPDATE public.inventory SET quantity_qtl = quantity_qtl + (NEW.broken_rice_qtl - OLD.broken_rice_qtl), updated_at = now() WHERE product = 'broken_rice';
  END IF;
  IF NEW.husk_qtl <> OLD.husk_qtl THEN
    UPDATE public.inventory SET quantity_qtl = quantity_qtl + (NEW.husk_qtl - OLD.husk_qtl), updated_at = now() WHERE product = 'husk';
  END IF;
  IF (NEW.rice_qtl + NEW.bran_qtl + NEW.broken_rice_qtl + NEW.husk_qtl) > 0
     AND (OLD.rice_qtl + OLD.bran_qtl + OLD.broken_rice_qtl + OLD.husk_qtl) = 0 THEN
    UPDATE public.paddy_batches SET status = 'consumed', updated_at = now()
      WHERE id = NEW.batch_id AND status = 'in_production';
  END IF;
  RETURN NEW;
END $$;


--
-- Name: reconcile_dryer_storage_quantity(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reconcile_dryer_storage_quantity(p_dryer_id uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.storage_places
  SET quantity = COALESCE((
        SELECT SUM(
          GREATEST(
            0,
            COALESCE(dpb.remaining_quantity, dpb.total_quantity - COALESCE(dpb.unloaded_quantity, 0))
          )
        )
        FROM public.dried_plant_batches dpb
        WHERE dpb.dryer_id = p_dryer_id
      ), 0)
  WHERE id = p_dryer_id;
END;
$$;


--
-- Name: record_batch_analysis(text, text, numeric, numeric, numeric, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_batch_analysis(p_drying_session_id text, p_stage text, p_broken numeric, p_rice numeric, p_discolour_grain numeric, p_moisture numeric DEFAULT NULL::numeric) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_broken IS NOT NULL AND (p_broken < 0 OR p_broken > 100) THEN
    RAISE EXCEPTION 'Broken must be between 0 and 100%%';
  END IF;

  IF p_rice IS NOT NULL AND (p_rice < 0 OR p_rice > 100) THEN
    RAISE EXCEPTION 'Rice must be between 0 and 100%%';
  END IF;

  IF p_discolour_grain IS NOT NULL AND (p_discolour_grain < 0 OR p_discolour_grain > 100) THEN
    RAISE EXCEPTION 'Discolour Grain must be between 0 and 100%%';
  END IF;

  IF p_moisture IS NOT NULL AND (p_moisture < 0 OR p_moisture > 100) THEN
    RAISE EXCEPTION 'Moisture must be between 0 and 100%%';
  END IF;

  INSERT INTO public.analysis_records (
    drying_session_id,
    stage,
    broken,
    rice,
    discolour_grain,
    moisture,
    created_by,
    updated_by
  ) VALUES (
    p_drying_session_id,
    p_stage,
    p_broken,
    p_rice,
    p_discolour_grain,
    p_moisture,
    auth.uid(),
    auth.uid()
  ) RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;


--
-- Name: record_combined_cooker_analysis(uuid, uuid, text, numeric, numeric, numeric, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_combined_cooker_analysis(p_cooker_plant_batch_id uuid, p_cooked_plant_batch_id uuid, p_stage text, p_broken numeric, p_rice numeric, p_discolour_grain numeric, p_moisture numeric) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_cooker_plant_batch_id IS NULL AND p_cooked_plant_batch_id IS NULL THEN
    RAISE EXCEPTION 'A cooker or cooked batch is required for combined analysis';
  END IF;
  IF p_cooker_plant_batch_id IS NOT NULL AND p_cooked_plant_batch_id IS NOT NULL THEN
    RAISE EXCEPTION 'Only one cooker batch parent is allowed for combined analysis';
  END IF;
  IF p_broken IS NOT NULL AND (p_broken < 0 OR p_broken > 100)
     OR p_rice IS NOT NULL AND (p_rice < 0 OR p_rice > 100)
     OR p_discolour_grain IS NOT NULL AND (p_discolour_grain < 0 OR p_discolour_grain > 100)
     OR p_moisture IS NOT NULL AND (p_moisture < 0 OR p_moisture > 100) THEN
    RAISE EXCEPTION 'Cooker analysis values must be between 0 and 100';
  END IF;

  INSERT INTO public.cooker_analysis_records(
    cooker_plant_batch_id, cooked_plant_batch_id, stage, broken, rice,
    discolour_grain, moisture, remaining, analysis_scope, created_by
  ) VALUES (
    p_cooker_plant_batch_id, p_cooked_plant_batch_id, p_stage, p_broken, p_rice,
    p_discolour_grain, p_moisture, NULL, 'combined', auth.uid()
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;


--
-- Name: record_cooker_analysis(uuid, text, numeric, numeric, numeric, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_cooker_analysis(p_cooked_plant_batch_id uuid, p_stage text, p_broken numeric, p_rice numeric, p_discolour_grain numeric, p_moisture numeric) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_broken IS NOT NULL AND (p_broken < 0 OR p_broken > 100)
     OR p_rice IS NOT NULL AND (p_rice < 0 OR p_rice > 100)
     OR p_discolour_grain IS NOT NULL AND (p_discolour_grain < 0 OR p_discolour_grain > 100)
     OR p_moisture IS NOT NULL AND (p_moisture < 0 OR p_moisture > 100) THEN
    RAISE EXCEPTION 'Cooker analysis values must be between 0 and 100';
  END IF;
  INSERT INTO public.cooker_analysis_records(
    cooked_plant_batch_id, stage, broken, rice, discolour_grain, moisture, remaining, created_by
  ) VALUES (
    p_cooked_plant_batch_id, p_stage, p_broken, p_rice, p_discolour_grain, p_moisture, NULL, auth.uid()
  ) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;


--
-- Name: record_cooker_plant_analysis(uuid, text, numeric, numeric, numeric, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_cooker_plant_analysis(p_cooker_plant_batch_id uuid, p_stage text, p_broken numeric, p_rice numeric, p_discolour_grain numeric, p_moisture numeric) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_broken IS NOT NULL AND (p_broken < 0 OR p_broken > 100)
     OR p_rice IS NOT NULL AND (p_rice < 0 OR p_rice > 100)
     OR p_discolour_grain IS NOT NULL AND (p_discolour_grain < 0 OR p_discolour_grain > 100)
     OR p_moisture IS NOT NULL AND (p_moisture < 0 OR p_moisture > 100) THEN
    RAISE EXCEPTION 'Cooker analysis values must be between 0 and 100';
  END IF;
  INSERT INTO public.cooker_analysis_records(
    cooker_plant_batch_id, stage, broken, rice, discolour_grain, moisture, remaining, created_by
  ) VALUES (
    p_cooker_plant_batch_id, p_stage, p_broken, p_rice, p_discolour_grain, p_moisture, NULL, auth.uid()
  ) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;


--
-- Name: record_cooker_process_cycle(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_cooker_process_cycle() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_source_batch uuid;
  v_lineage_key text;
  v_cycle_number integer;
BEGIN
  SELECT COALESCE(
    operation.plant_batch_id,
    operation.paddy_batch_id,
    operation.dried_plant_batch_id,
    source.plant_batch_id,
    source.paddy_batch_id,
    source.dried_plant_batch_id,
    issue.batch_id
  )
  INTO v_source_batch
  FROM public.cooker_operations operation
  LEFT JOIN LATERAL (
    SELECT
      allocation.plant_batch_id,
      allocation.paddy_batch_id,
      allocation.dried_plant_batch_id,
      allocation.paddy_issued_for_production_id
    FROM public.cooker_operation_sources allocation
    WHERE allocation.cooker_operation_id = operation.id
    ORDER BY allocation.id
    LIMIT 1
  ) source ON true
  LEFT JOIN public.paddy_issued_for_production issue
    ON issue.id = source.paddy_issued_for_production_id
  WHERE operation.id = NEW.cooker_operation_id;

  IF v_source_batch IS NULL THEN
    RAISE EXCEPTION 'Cannot record Cooker cycle for operation %: no source batch is linked',
      NEW.cooker_operation_id;
  END IF;

  v_lineage_key := public.resolve_process_lineage_key(v_source_batch);

  SELECT COALESCE(MAX(history.cycle_number), 0)
  INTO v_cycle_number
  FROM public.process_cycle_history history
  WHERE history.cooker_run_id IN (
    SELECT run.id
    FROM public.cooker_runs run
    WHERE run.cooker_operation_id = NEW.cooker_operation_id
  );

  IF v_cycle_number = 0 THEN
    SELECT COALESCE(MAX(history.cycle_number), 0) + 1
    INTO v_cycle_number
    FROM public.process_cycle_history history
    WHERE history.lineage_key = v_lineage_key
      AND history.process_type = 'cooker';
  END IF;

  UPDATE public.cooker_runs
  SET lineage_key = v_lineage_key,
      process_cycle_number = v_cycle_number
  WHERE id = NEW.id;

  INSERT INTO public.process_cycle_history(
    lineage_key, cycle_number, process_type, process_name,
    cooker_run_id, physical_place_id, started_at, ended_at
  ) VALUES (
    v_lineage_key, v_cycle_number, 'cooker',
    CASE WHEN NEW.process_done = 'boiled' THEN 'Boil' ELSE 'Steam' END,
    NEW.id,
    (SELECT operation.cooker_id
     FROM public.cooker_operations operation
     WHERE operation.id = NEW.cooker_operation_id),
    NEW.started_at, NEW.ended_at
  )
  ON CONFLICT (cooker_run_id) DO NOTHING;

  RETURN NEW;
END;
$$;


--
-- Name: record_dryer_process_cycle(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_dryer_process_cycle() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_lineage_key text;
  v_cycle_number integer;
BEGIN
  v_lineage_key := public.resolve_process_lineage_key(NEW.plant_batch_id);
  SELECT COALESCE(MAX(history.cycle_number), 0)
  INTO v_cycle_number
  FROM public.process_cycle_history history
  WHERE history.lineage_key = v_lineage_key
    AND history.process_type = 'dryer'
    AND history.dryer_run_id IN (
      SELECT run.id
      FROM public.dryer_runs run
      WHERE run.dried_plant_batch_id = NEW.dried_plant_batch_id
    );

  IF v_cycle_number = 0 THEN
    SELECT COALESCE(MAX(history.cycle_number), 0) + 1
    INTO v_cycle_number
    FROM public.process_cycle_history history
    WHERE history.lineage_key = v_lineage_key
      AND history.process_type = 'dryer';
  END IF;

  UPDATE public.dryer_runs
  SET lineage_key = v_lineage_key,
      process_cycle_number = v_cycle_number
  WHERE id = NEW.id;
  INSERT INTO public.process_cycle_history(
    lineage_key, cycle_number, process_type, process_name,
    dryer_run_id, physical_place_id, started_at, ended_at
  ) VALUES (
    v_lineage_key, v_cycle_number, 'dryer', 'Dry',
    NEW.id, NEW.dryer_id, NEW.started_at, NEW.ended_at
  )
  ON CONFLICT (dryer_run_id) DO NOTHING;
  RETURN NEW;
END;
$$;


--
-- Name: record_final_rice_sale(date, public.dispatch_type, uuid, uuid, uuid, public.product_type, numeric, numeric, numeric, text, text, uuid, uuid[], numeric[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_final_rice_sale(_sale_date date, _dispatch_type public.dispatch_type, _customer_id uuid, _party_id uuid, _agency_id uuid, _product public.product_type, _quantity_qtl numeric, _rate numeric, _total_amount numeric, _truck_number text, _notes text, _final_rice_silo_id uuid, _destination_ids uuid[], _destination_qtys numeric[]) RETURNS TABLE(sale_id uuid)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  i int;
  v_silo_qty numeric;
  v_available_qty numeric;
  v_total_qty numeric := 0;
BEGIN
  IF _product <> 'rice' THEN
    RAISE EXCEPTION 'record_final_rice_sale only supports product = %', 'rice';
  END IF;

  IF _final_rice_silo_id IS NULL THEN
    RAISE EXCEPTION 'final rice silo id is required';
  END IF;

  IF array_length(_destination_ids, 1) IS NULL OR array_length(_destination_ids, 1) <> array_length(_destination_qtys, 1) THEN
    RAISE EXCEPTION 'destination ids and quantities must be provided and have equal length';
  END IF;

  SELECT quantity INTO v_silo_qty
  FROM public.storage_places
  WHERE id = _final_rice_silo_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Final rice silo not found';
  END IF;

  FOR i IN array_lower(_destination_ids, 1)..array_upper(_destination_ids, 1) LOOP
    IF _destination_qtys[i] <= 0 THEN
      RAISE EXCEPTION 'Destination quantity must be positive';
    END IF;

    SELECT remaining_qty_qtl INTO v_available_qty
    FROM public.polishing_batch_destinations
    WHERE id = _destination_ids[i]
      AND final_rice_silo_id = _final_rice_silo_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Invalid final rice destination id % for silo %', _destination_ids[i], _final_rice_silo_id;
    END IF;

    IF v_available_qty < _destination_qtys[i] THEN
      RAISE EXCEPTION 'Final rice destination % has insufficient available quantity', _destination_ids[i];
    END IF;

    v_total_qty := v_total_qty + _destination_qtys[i];
  END LOOP;

  IF v_total_qty <> _quantity_qtl THEN
    RAISE EXCEPTION 'Selected destination quantities (%) do not equal sale quantity (%)', v_total_qty, _quantity_qtl;
  END IF;

  IF v_silo_qty < _quantity_qtl THEN
    RAISE EXCEPTION 'Final rice silo has insufficient quantity';
  END IF;

  INSERT INTO public.sales (
    sale_date,
    dispatch_type,
    customer_id,
    party_id,
    agency_id,
    product,
    quantity_qtl,
    rate,
    total_amount,
    truck_number,
    notes
  ) VALUES (
    _sale_date,
    _dispatch_type,
    _customer_id,
    _party_id,
    _agency_id,
    _product,
    _quantity_qtl,
    _rate,
    _total_amount,
    _truck_number,
    _notes
  )
  RETURNING id INTO sale_id;

  FOR i IN array_lower(_destination_ids, 1)..array_upper(_destination_ids, 1) LOOP
    UPDATE public.polishing_batch_destinations
    SET remaining_qty_qtl = remaining_qty_qtl - _destination_qtys[i]
    WHERE id = _destination_ids[i];
  END LOOP;

  UPDATE public.storage_places
  SET quantity = quantity - _quantity_qtl
  WHERE id = _final_rice_silo_id;

  RETURN NEXT;
END;
$$;


--
-- Name: record_input_batch_event(uuid, text, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_input_batch_event(paddy_issued_id uuid, action text, summary text, details jsonb DEFAULT NULL::jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  current_user_id UUID;
  current_user_email TEXT;
BEGIN
  SELECT id, email INTO current_user_id, current_user_email FROM auth.users WHERE id = auth.uid();
  
  INSERT INTO public.input_batch_timeline(paddy_issued_id, action, actor_id, actor_email, summary, details)
  VALUES(paddy_issued_id, action, current_user_id, current_user_email, summary, details);
END;
$$;


--
-- Name: record_intake_process_activity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_intake_process_activity() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_intake record;
BEGIN
  IF NEW.process IS NOT DISTINCT FROM OLD.process THEN
    RETURN NEW;
  END IF;

  SELECT id, paddy_silo_id, gross_weight_qtl, unload_started_at
  INTO v_intake
  FROM public.paddy_intakes
  WHERE batch_id = NEW.id
    AND unload_started_at IS NOT NULL
    AND paddy_silo_id IS NOT NULL
  ORDER BY unload_started_at DESC
  LIMIT 1;

  IF v_intake.id IS NULL THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.storage_activity_events (
    physical_place_id,
    event_type,
    workflow_type,
    workflow_id,
    quantity,
    unit,
    destination_place_id,
    event_at,
    metadata,
    created_by
  )
  VALUES (
    v_intake.paddy_silo_id,
    'loading_started',
    'paddy_intake',
    v_intake.id,
    v_intake.gross_weight_qtl,
    'qtl',
    v_intake.paddy_silo_id,
    COALESCE(v_intake.unload_started_at, now()),
    jsonb_build_object(
      'batch_id', NEW.id,
      'batch_number', NEW.batch_number,
      'variety', NEW.variety,
      'process', NEW.process
    ),
    auth.uid()
  )
  ON CONFLICT DO NOTHING;

  RETURN NEW;
END;
$$;


--
-- Name: record_issue_to_production_activity_event(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_issue_to_production_activity_event() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.paddy_silo_id IS NULL THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.storage_activity_events (
    physical_place_id,
    event_type,
    workflow_type,
    workflow_id,
    quantity,
    unit,
    event_at,
    metadata,
    created_by
  )
  VALUES (
    NEW.paddy_silo_id,
    'issued_to_production',
    'issue_to_production',
    NEW.id,
    NEW.paddy_used_qtl,
    'qtl',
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
$$;


--
-- Name: record_mill_analysis(uuid, text, numeric, numeric, numeric, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_mill_analysis(p_mill_transfer_id uuid, p_stage text, p_broken numeric, p_rice numeric, p_discolour_grain numeric, p_moisture numeric) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE v_id uuid;
BEGIN
  IF p_stage NOT IN ('before', 'during', 'after') THEN RAISE EXCEPTION 'Invalid Mill analysis stage'; END IF;
  INSERT INTO public.mill_analysis_records(mill_transfer_id, stage, broken, rice, discolour_grain, moisture, created_by)
  VALUES(p_mill_transfer_id, p_stage, p_broken, p_rice, p_discolour_grain, p_moisture, auth.uid()) RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;


--
-- Name: record_silo_loading_start(uuid, uuid, numeric, uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.record_silo_loading_start(silo_id uuid, issue_id uuid, qty_qtl numeric, batti_id uuid, process_text text, variety_text text) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
  UPDATE storage_places
  SET activity_status = 'loading',
      loading_started_at = now(),
      loading_issue_id = issue_id,
      loading_qty_qtl = qty_qtl,
      loading_batti_id = batti_id,
      loading_process = process_text,
      loading_variety = variety_text,
      loading_started_by = auth.uid()
  WHERE id = silo_id;

  -- NOTE: We do NOT mark the issue as loading here because paddy_issued_for_production
  -- does not have an activity_status column. The issue's status is inferred from its
  -- associated silos' loading state.
END;
$$;


--
-- Name: release_storage_location_lock(uuid, text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.release_storage_location_lock(p_storage_place_id uuid, p_workflow_type text, p_workflow_id text) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  DELETE FROM public.storage_location_locks
  WHERE storage_place_id = p_storage_place_id
    AND workflow_type = p_workflow_type
    AND workflow_id = p_workflow_id;
END;
$$;


--
-- Name: replace_user_tab_permissions(uuid, text[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.replace_user_tab_permissions(p_user_id uuid, p_tab_paths text[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
  IF NOT public.is_owner(auth.uid()) THEN
    RAISE EXCEPTION 'Only Owners can manage tab access.';
  END IF;

  IF p_user_id IS NULL OR p_tab_paths IS NULL OR cardinality(p_tab_paths) = 0 THEN
    RAISE EXCEPTION 'Select at least one tab.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM unnest(p_tab_paths) AS requested(path)
    WHERE requested.path <> '@action:issue_to_production_manager'
  ) THEN
    RAISE EXCEPTION 'Select at least one tab.';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_user_id) THEN
    RAISE EXCEPTION 'User not found.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(p_tab_paths) AS requested(path)
    WHERE requested.path IS NULL
       OR requested.path NOT IN (
         '/dashboard', '/transactions', '/inventory', '/intake', '/batches',
         '/production', '/plant', '/mill', '/production-output', '/sales',
         '/input-batches', '/silos', '/pending-amounts', '/accountant-batches',
         '/expenses', '/collections', '/cashbook', '/bankbook', '/loans',
         '/suppliers', '/customers', '/parties', '/govt-obligations', '/reports',
         '/users', '/attendance', '/storage',
         '@action:issue_to_production_manager'
       )
  ) THEN
    RAISE EXCEPTION 'One or more selected tabs are invalid.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(p_tab_paths) AS requested(path)
    WHERE requested.path IN ('/users', '/attendance', '/storage')
  ) AND NOT EXISTS (
    SELECT 1
    FROM public.user_roles
    WHERE user_id = p_user_id AND role = 'owner'
  ) THEN
    RAISE EXCEPTION 'Only Owners can access administration tabs.';
  END IF;

  DELETE FROM public.user_tab_permissions
  WHERE user_id = p_user_id;

  INSERT INTO public.user_tab_permissions (user_id, tab_path)
  SELECT p_user_id, requested.path
  FROM (SELECT DISTINCT unnest(p_tab_paths) AS path) AS requested;
END;
$$;


--
-- Name: resolve_dryer_plant_batch(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.resolve_dryer_plant_batch(p_dryer_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_plant_batch_id uuid;
  v_drying_session_id text;
BEGIN
  SELECT pb.id INTO v_plant_batch_id
  FROM public.storage_places sp
  JOIN public.plant_batches pb
    ON pb.drying_session_id = sp.drying_session_id
  WHERE sp.id = p_dryer_id
  LIMIT 1;

  IF v_plant_batch_id IS NOT NULL THEN
    RETURN v_plant_batch_id;
  END IF;

  SELECT de.plant_batch_id INTO v_plant_batch_id
  FROM public.drying_events de
  WHERE de.dryer_id = p_dryer_id
    AND de.drying_session_id IS NOT NULL
    AND trim(de.drying_session_id) <> ''
  ORDER BY de.created_at DESC
  LIMIT 1;

  IF v_plant_batch_id IS NOT NULL THEN
    RETURN v_plant_batch_id;
  END IF;

  -- Fallback for stale assignment metadata: if a batch is still physically assigned to the dryer,
  -- the most recent dryer_runs record carries the real plant_batch_id even when
  -- storage_places.drying_session_id has been cleared.
  SELECT dr.plant_batch_id INTO v_plant_batch_id
  FROM public.dryer_runs dr
  WHERE dr.dryer_id = p_dryer_id
    AND dr.plant_batch_id IS NOT NULL
    AND (
      dr.ended_at IS NULL
      OR EXISTS (
        SELECT 1
        FROM public.storage_places sp
        WHERE sp.id = p_dryer_id
          AND sp.quantity IS NOT NULL
          AND sp.quantity > 0
      )
    )
  ORDER BY dr.started_at DESC, dr.created_at DESC
  LIMIT 1;

  IF v_plant_batch_id IS NOT NULL THEN
    RETURN v_plant_batch_id;
  END IF;

  SELECT sp.drying_session_id INTO v_drying_session_id
  FROM public.storage_places sp
  WHERE sp.id = p_dryer_id;

  IF v_drying_session_id IS NULL OR trim(v_drying_session_id) = '' THEN
    RETURN NULL;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.drying_events de
    WHERE de.dryer_id = p_dryer_id
      AND de.drying_session_id IS NOT NULL
      AND trim(de.drying_session_id) <> ''
  ) THEN
    RETURN public.ensure_plant_batch_for_session(v_drying_session_id);
  END IF;

  RETURN NULL;
END;
$$;


--
-- Name: resolve_plant_batch_for_source(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.resolve_plant_batch_for_source(p_source_type text, p_source_id uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_source_type text := p_source_type;
  v_source_id uuid := p_source_id;
  v_next_type text;
  v_next_id uuid;
  v_plant_batch_id uuid;
  v_depth integer := 0;
BEGIN
  WHILE v_source_id IS NOT NULL AND v_depth < 12 LOOP
    IF v_source_type = 'plant_batch' THEN
      SELECT id INTO v_plant_batch_id
      FROM public.plant_batches
      WHERE id = v_source_id;
      RETURN v_plant_batch_id;
    ELSIF v_source_type = 'paddy_batch' THEN
      RETURN public.ensure_plant_batch_for_input(v_source_id, NULL);
    ELSIF v_source_type = 'dried_plant_batch' THEN
      SELECT
        CASE
          WHEN source.plant_batch_id IS NOT NULL THEN 'plant_batch'
          WHEN source.dried_source_batch_id IS NOT NULL THEN 'dried_plant_batch'
          WHEN source.cooked_plant_batch_id IS NOT NULL THEN 'cooked_plant_batch'
        END,
        COALESCE(source.plant_batch_id, source.dried_source_batch_id, source.cooked_plant_batch_id)
      INTO v_next_type, v_next_id
      FROM public.dried_plant_batch_sources AS source
      WHERE source.dried_plant_batch_id = v_source_id
      ORDER BY source.created_at
      LIMIT 1;
    ELSIF v_source_type = 'cooked_plant_batch' THEN
      SELECT
        CASE
          WHEN source.plant_batch_id IS NOT NULL THEN 'plant_batch'
          WHEN source.dried_plant_batch_id IS NOT NULL THEN 'dried_plant_batch'
          WHEN source.paddy_batch_id IS NOT NULL THEN 'paddy_batch'
        END,
        COALESCE(source.plant_batch_id, source.dried_plant_batch_id, source.paddy_batch_id)
      INTO v_next_type, v_next_id
      FROM public.cooked_plant_batch_sources AS source
      WHERE source.cooked_plant_batch_id = v_source_id
      ORDER BY source.created_at
      LIMIT 1;
    ELSE
      RETURN NULL;
    END IF;

    v_source_type := v_next_type;
    v_source_id := v_next_id;
    v_depth := v_depth + 1;
  END LOOP;

  RETURN NULL;
END;
$$;


--
-- Name: resolve_process_lineage_key(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.resolve_process_lineage_key(p_batch_id uuid) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT COALESCE(
    (SELECT 'plant:' || pb.id::text FROM public.plant_batches pb WHERE pb.id = p_batch_id),
    (SELECT 'plant:' || source.plant_batch_id::text
     FROM public.dried_plant_batch_sources source
     WHERE source.dried_plant_batch_id = p_batch_id
     ORDER BY source.created_at
     LIMIT 1),
    'batch:' || p_batch_id::text
  );
$$;


--
-- Name: sales_apply(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sales_apply() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE iq NUMERIC;
BEGIN
  SELECT quantity_qtl INTO iq FROM public.inventory WHERE product = NEW.product FOR UPDATE;
  IF NEW.quantity_qtl > iq THEN
    RAISE EXCEPTION 'Insufficient % stock: have %, need %', NEW.product, iq, NEW.quantity_qtl;
  END IF;
  UPDATE public.inventory SET quantity_qtl = quantity_qtl - NEW.quantity_qtl, updated_at = now() WHERE product = NEW.product;
  IF NEW.dispatch_type = 'sale' AND NEW.customer_id IS NOT NULL THEN
    UPDATE public.customers SET outstanding = outstanding + NEW.total_amount WHERE id = NEW.customer_id;
  ELSIF NEW.dispatch_type = 'government_return' AND NEW.agency_id IS NOT NULL AND NEW.product = 'rice' THEN
    UPDATE public.govt_obligations SET rice_returned_qtl = rice_returned_qtl + NEW.quantity_qtl
      WHERE id = (SELECT id FROM public.govt_obligations WHERE agency_id = NEW.agency_id AND (rice_due_qtl - rice_returned_qtl) > 0 ORDER BY created_at LIMIT 1);
  END IF;
  RETURN NEW;
END; $$;


--
-- Name: set_dryer_run_plant_batch_id(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_dryer_run_plant_batch_id() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_drying_session_id text;
BEGIN
  IF NEW.plant_batch_id IS NOT NULL THEN
    RETURN NEW;
  END IF;

  SELECT sp.drying_session_id INTO v_drying_session_id
  FROM public.storage_places sp
  WHERE sp.id = NEW.dryer_id;

  IF v_drying_session_id IS NOT NULL THEN
    NEW.plant_batch_id := public.ensure_plant_batch_for_session(v_drying_session_id);
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: set_plant_batch_id(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_plant_batch_id() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.drying_session_id IS NOT NULL AND NEW.plant_batch_id IS NULL THEN
    NEW.plant_batch_id := public.ensure_plant_batch_for_session(NEW.drying_session_id);
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: set_storage_place_lifecycle_timestamps(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_storage_place_lifecycle_timestamps() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF NEW.activity_status = 'loading'
     AND OLD.activity_status IS DISTINCT FROM 'loading'
     AND NEW.loading_started_at IS NULL THEN
    NEW.loading_started_at := now();
  END IF;

  IF NEW.activity_status = 'unloading'
     AND OLD.activity_status IS DISTINCT FROM 'unloading'
     AND NEW.unloading_started_at IS NULL THEN
    NEW.unloading_started_at := now();
  END IF;

  IF OLD.activity_status = 'loading'
     AND NEW.activity_status IS DISTINCT FROM 'loading'
     AND NEW.loading_ended_at IS NULL THEN
    NEW.loading_ended_at := now();
  END IF;

  IF OLD.activity_status = 'unloading'
     AND NEW.activity_status IS DISTINCT FROM 'unloading'
     AND NEW.unloading_ended_at IS NULL THEN
    NEW.unloading_ended_at := now();
  END IF;

  RETURN NEW;
END;
$$;


--
-- Name: sp_apply(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sp_apply() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN UPDATE public.suppliers SET outstanding = outstanding - NEW.amount WHERE id = NEW.supplier_id; RETURN NEW; END; $$;


--
-- Name: start_cooking(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_cooking(p_cooker_operation_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation public.cooker_operations;
  v_batch_id uuid;
  v_event_at timestamptz := now();
  v_run_number integer;
BEGIN
  SELECT * INTO v_operation FROM public.cooker_operations WHERE id = p_cooker_operation_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cooker operation not found'; END IF;
  IF v_operation.status = 'cooking' THEN RETURN true; END IF;
  IF v_operation.status <> 'issued' OR v_operation.transfer_completed_at IS NULL THEN
    RAISE EXCEPTION 'Cooker operation is not transferred and ready to start';
  END IF;

  SELECT id INTO v_batch_id
  FROM public.cooked_plant_batches
  WHERE cooker_operation_id = p_cooker_operation_id;
  IF v_batch_id IS NULL THEN
    INSERT INTO public.cooked_plant_batches(
      cooker_operation_id, paddy_batch_id, batch_number, total_quantity,
      remaining_quantity, process, variety
    ) VALUES (
      p_cooker_operation_id, v_operation.paddy_batch_id, nextval('public.cooked_plant_batch_seq'),
      v_operation.quantity, v_operation.quantity,
      v_operation.process, COALESCE(v_operation.source_variety, 'Unknown')
    ) RETURNING id INTO v_batch_id;

    INSERT INTO public.cooked_plant_batch_sources(
      cooked_plant_batch_id, source_paddy_silo_id, paddy_batch_id, plant_batch_id,
      dried_plant_batch_id, quantity
    ) SELECT v_batch_id, source_paddy_silo_id, paddy_batch_id, plant_batch_id,
      dried_plant_batch_id, quantity
    FROM public.cooker_operation_sources
    WHERE cooker_operation_id = p_cooker_operation_id;
  END IF;

  SELECT COALESCE(MAX(run_number), 0) + 1 INTO v_run_number
  FROM public.cooker_runs WHERE cooker_operation_id = p_cooker_operation_id;
  INSERT INTO public.cooker_runs(cooker_operation_id, run_number, started_at)
  VALUES (p_cooker_operation_id, v_run_number, v_event_at);
  UPDATE public.cooker_operations
  SET status = 'cooking', cooking_started_at = COALESCE(cooking_started_at, v_event_at), updated_at = v_event_at
  WHERE id = p_cooker_operation_id;
  UPDATE public.storage_places SET activity_status = 'cooking' WHERE id = v_operation.cooker_id;
  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES (
    v_operation.cooker_id, 'cooking_started', 'cooking', p_cooker_operation_id,
    v_operation.quantity, 'qtl', v_operation.source_paddy_silo_id, v_operation.cooker_id,
    v_event_at, jsonb_build_object('variety', v_operation.source_variety,
      'process', v_operation.process), auth.uid()
  );
  RETURN true;
END;
$$;


--
-- Name: start_cooking(uuid, text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_cooking(p_cooker_operation_id uuid, p_process_done text DEFAULT NULL::text, p_target_duration_seconds integer DEFAULT NULL::integer) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_cooker_id uuid;
BEGIN
  SELECT operation.cooker_id INTO v_cooker_id
  FROM public.cooker_operations AS operation
  WHERE operation.id = p_cooker_operation_id;
  IF v_cooker_id IS NULL THEN
    RAISE EXCEPTION 'Legacy operation identity is not a valid clean Start target';
  END IF;
  RETURN public.start_cooking_load(
    v_cooker_id,
    COALESCE(p_process_done, 'steam'),
    p_target_duration_seconds
  );
END;
$$;


--
-- Name: start_cooking_load(uuid, text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_cooking_load(p_cooker_id uuid, p_process_done text DEFAULT 'steam'::text, p_target_duration_seconds integer DEFAULT NULL::integer) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation_id uuid;
  v_cooker_batch_id uuid;
  v_event_at timestamptz := now();
  v_first record;
  v_total_quantity numeric;
  v_batch_number integer;
BEGIN
  IF p_process_done NOT IN ('steam', 'boiled') THEN
    RAISE EXCEPTION 'Cooker Process Done must be steam or boiled';
  END IF;

  SELECT operation.id INTO v_operation_id
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = p_cooker_id
    AND operation.status = 'cooking'
  ORDER BY operation.cooking_started_at DESC
  LIMIT 1
  FOR UPDATE;
  IF v_operation_id IS NOT NULL THEN
    RETURN v_operation_id;
  END IF;

  PERFORM 1
  FROM public.storage_places
  WHERE id = p_cooker_id AND type = 'cooker'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker not found';
  END IF;

  PERFORM 1
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT holding.* INTO v_first
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
  ORDER BY holding.entered_at, holding.id
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No open Plant Batch holdings for this Cooker';
  END IF;

  SELECT COALESCE(SUM(holding.quantity), 0)
  INTO v_total_quantity
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open';

  v_operation_id := gen_random_uuid();
  v_batch_number := nextval('public.cooker_plant_batch_seq');

  INSERT INTO public.cooker_operations(
    id, cooker_id, source_paddy_silo_id, quantity, process, process_done,
    source_process, source_variety, status, issued_at, cooking_started_at,
    batch_number, target_duration_seconds, lifecycle_version
  ) VALUES (
    v_operation_id, p_cooker_id, v_first.source_silo_id, v_total_quantity,
    COALESCE(v_first.process, 'raw rice'), p_process_done,
    COALESCE(v_first.process, 'raw rice'), 'Mixed', 'cooking', v_event_at, v_event_at,
    v_batch_number, p_target_duration_seconds, 'clean_v1'
  );

  INSERT INTO public.cooker_plant_batches(
    cooker_operation_id, batch_number, total_quantity, remaining_quantity,
    process, process_done, variety, status
  ) VALUES (
    v_operation_id, v_batch_number, v_total_quantity, v_total_quantity,
    COALESCE(v_first.process, 'raw rice'), p_process_done, 'Mixed', 'cooking'
  ) RETURNING id INTO v_cooker_batch_id;

  INSERT INTO public.cooker_operation_sources(
    cooker_operation_id, source_paddy_silo_id, plant_batch_id, quantity
  )
  SELECT v_operation_id, holding.source_silo_id, holding.plant_batch_id, holding.quantity
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open';

  INSERT INTO public.cooker_runs(
    cooker_operation_id, run_number, started_at, process_done, target_duration_seconds
  ) VALUES (
    v_operation_id, 1, v_event_at, p_process_done, p_target_duration_seconds
  );

  UPDATE public.analysis_records AS analysis
  SET processing_load_id = v_operation_id
  WHERE analysis.plant_batch_id IN (
    SELECT holding.plant_batch_id
    FROM public.cooker_holding_entries AS holding
    WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
  )
    AND EXISTS (
      SELECT 1
      FROM public.plant_batches AS plant_batch
      WHERE plant_batch.id = analysis.plant_batch_id
        AND plant_batch.lifecycle_version = 'clean_v1'
    )
    AND analysis.processing_load_id IS NULL
    AND analysis.analysis_scope <> 'combined';

  UPDATE public.cooker_holding_entries
  SET status = 'closed', closed_at = v_event_at
  WHERE cooker_id = p_cooker_id AND status = 'open';

  UPDATE public.storage_places
  SET activity_status = 'cooking'
  WHERE id = p_cooker_id;

  RETURN v_operation_id;
END;
$$;


--
-- Name: start_dryer_load(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_dryer_load(p_dryer_id uuid, p_target_duration_seconds integer DEFAULT NULL::integer) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_run_id uuid;
  v_event_at timestamptz := now();
  v_total_quantity numeric;
  v_batch_number integer;
  v_run_number integer;
BEGIN
  SELECT run.id INTO v_run_id
  FROM public.dryer_runs AS run
  WHERE run.dryer_id = p_dryer_id AND run.ended_at IS NULL
  ORDER BY run.started_at DESC
  LIMIT 1
  FOR UPDATE;
  IF v_run_id IS NOT NULL THEN
    RETURN v_run_id;
  END IF;

  PERFORM 1
  FROM public.storage_places
  WHERE id = p_dryer_id AND type = 'dryer'
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dryer not found';
  END IF;

  PERFORM 1
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT COALESCE(SUM(holding.quantity), 0)
  INTO v_total_quantity
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open';
  IF v_total_quantity <= 0 THEN
    RAISE EXCEPTION 'No open Plant Batch holdings for this Dryer';
  END IF;

  v_run_id := gen_random_uuid();
  v_batch_number := nextval('public.dried_plant_batch_seq');
  SELECT COALESCE(MAX(run_number), 0) + 1 INTO v_run_number
  FROM public.dryer_runs
  WHERE dryer_id = p_dryer_id;

  INSERT INTO public.dryer_runs(
    id, dryer_id, started_at, run_number, batch_number,
    target_duration_seconds, lifecycle_version
  ) VALUES (
    v_run_id, p_dryer_id, v_event_at, v_run_number, v_batch_number,
    p_target_duration_seconds, 'clean_v1'
  );

  INSERT INTO public.dried_plant_batch_sources(
    dryer_run_id, plant_batch_id, source_quantity
  )
  SELECT v_run_id, holding.plant_batch_id, holding.quantity
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open';

  UPDATE public.analysis_records AS analysis
  SET processing_load_id = v_run_id
  WHERE analysis.plant_batch_id IN (
    SELECT holding.plant_batch_id
    FROM public.dryer_holding_entries AS holding
    WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
  )
    AND EXISTS (
      SELECT 1
      FROM public.plant_batches AS plant_batch
      WHERE plant_batch.id = analysis.plant_batch_id
        AND plant_batch.lifecycle_version = 'clean_v1'
    )
    AND analysis.processing_load_id IS NULL
    AND analysis.analysis_scope <> 'combined';

  UPDATE public.dryer_holding_entries
  SET status = 'closed', closed_at = v_event_at
  WHERE dryer_id = p_dryer_id AND status = 'open';

  UPDATE public.storage_places
  SET activity_status = 'drying', dryer_operating_status = 'running'
  WHERE id = p_dryer_id;

  RETURN v_run_id;
END;
$$;


--
-- Name: start_dryer_run(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_dryer_run(p_dryer_id uuid) RETURNS TABLE(dried_plant_batch_id uuid, plant_batch_id uuid, dryer_id uuid, started_at timestamp with time zone, ended_at timestamp with time zone, run_number integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_active_run record;
  v_plant_batch_id uuid;
  v_run_number integer;
  v_dried_batch_id uuid;
  v_current_plant_batches uuid[];
BEGIN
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
$$;


--
-- Name: start_dryer_run(uuid, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_dryer_run(p_dryer_id uuid, p_target_duration_seconds integer DEFAULT NULL::integer) RETURNS uuid
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  SELECT public.start_dryer_load(p_dryer_id, p_target_duration_seconds);
$$;


--
-- Name: start_drying_batch(text, uuid[], numeric[], integer[], uuid[], numeric[], integer[], uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_drying_batch(p_session_id text, p_silo_ids uuid[], p_silo_quantities numeric[], p_silo_orders integer[], p_dryer_ids uuid[], p_dryer_quantities numeric[], p_dryer_orders integer[], p_paddy_issued_for_production_id uuid DEFAULT NULL::uuid, p_source_allocations jsonb DEFAULT NULL::jsonb) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_allocations jsonb := COALESCE(p_source_allocations, '[]'::jsonb);
  v_dryer_id uuid;
  v_source_allocations jsonb := '[]'::jsonb;
  v_index integer;
BEGIN
  IF COALESCE(array_length(p_dryer_ids, 1), 0) <> 1
     OR COALESCE(array_length(p_dryer_quantities, 1), 0) <> 1 THEN
    RAISE EXCEPTION 'One Issue must target exactly one Dryer';
  END IF;
  IF COALESCE(array_length(p_silo_ids, 1), 0) <> COALESCE(array_length(p_silo_quantities, 1), 0) THEN
    RAISE EXCEPTION 'Silo IDs and quantities must have matching lengths';
  END IF;

  v_dryer_id := p_dryer_ids[1];
  IF jsonb_array_length(v_allocations) = 0 THEN
    FOR v_index IN 1..COALESCE(array_length(p_silo_ids, 1), 0)
    LOOP
      v_source_allocations := v_source_allocations || jsonb_build_array(jsonb_build_object(
        'source_silo_id', p_silo_ids[v_index],
        'quantity', p_silo_quantities[v_index],
        'source_type', 'silo_allocation',
        'source_issue_id', p_paddy_issued_for_production_id
      ));
    END LOOP;
  ELSE
    v_source_allocations := v_allocations;
  END IF;

  RETURN public.create_clean_issue_holding(
    'dryer', v_dryer_id, v_source_allocations, NULL, v_source_allocations
  );
END;
$$;


--
-- Name: start_drying_run(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_drying_run(p_session_id text) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_dryer_id uuid;
BEGIN
  SELECT place.id INTO v_dryer_id
  FROM public.storage_places AS place
  WHERE place.type = 'dryer' AND place.drying_session_id = p_session_id
  ORDER BY place.id
  LIMIT 1;
  IF v_dryer_id IS NULL THEN
    RAISE EXCEPTION 'Legacy session identity is not a valid clean Dryer Start target';
  END IF;
  RETURN public.start_dryer_load(v_dryer_id, NULL);
END;
$$;


--
-- Name: start_legacy_dryer_run(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_legacy_dryer_run(p_dryer_id uuid) RETURNS TABLE(dried_plant_batch_id uuid, plant_batch_id uuid, dryer_id uuid, started_at timestamp with time zone, ended_at timestamp with time zone, run_number integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_active_run record;
  v_plant_batch_id uuid;
  v_run_number integer;
  v_dried_batch_id uuid;
BEGIN
  SELECT dr.* INTO v_active_run
  FROM public.dryer_runs dr
  WHERE dr.dryer_id = p_dryer_id AND dr.ended_at IS NULL
  ORDER BY dr.started_at DESC
  LIMIT 1;

  IF v_active_run.id IS NOT NULL THEN
    RETURN QUERY SELECT v_active_run.dried_plant_batch_id, v_active_run.plant_batch_id,
      v_active_run.dryer_id, v_active_run.started_at, v_active_run.ended_at,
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
      SELECT 1 FROM public.dried_plant_batch_sources source
      WHERE source.dried_plant_batch_id = dpb.id AND source.plant_batch_id = v_plant_batch_id
    )
  ORDER BY dr.started_at DESC, dpb.started_at DESC
  LIMIT 1;

  IF v_dried_batch_id IS NULL THEN
    v_dried_batch_id := public.create_dried_plant_batch(p_dryer_id, NULL, ARRAY[v_plant_batch_id]);
  END IF;

  UPDATE public.storage_places
  SET dryer_operating_status = 'running', activity_status = 'drying'
  WHERE id = p_dryer_id;

  v_run_number := public.next_dryer_run_number(p_dryer_id, v_plant_batch_id);

  RETURN QUERY
  INSERT INTO public.dryer_runs(dryer_id, plant_batch_id, started_at, ended_at, run_number, dried_plant_batch_id)
  VALUES (p_dryer_id, v_plant_batch_id, now(), NULL, v_run_number, v_dried_batch_id)
  RETURNING dryer_runs.dried_plant_batch_id, dryer_runs.plant_batch_id,
    dryer_runs.dryer_id, dryer_runs.started_at, dryer_runs.ended_at, dryer_runs.run_number;
END;
$$;


--
-- Name: start_unload_batch(uuid, numeric, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_unload_batch(p_dried_batch_id uuid, p_unload_quantity numeric, p_allocations jsonb) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_active_batch_id text;
  v_dryer_id uuid;
  v_allocation record;
  v_sum_allocations numeric(12,3) := 0;
  v_processes text[];
  v_varieties text[];
  v_batch_process text;
  v_batch_variety text;
BEGIN
  SELECT dryer_id INTO v_dryer_id
  FROM public.dried_plant_batches
  WHERE id = p_dried_batch_id;

  SELECT
    array_agg(DISTINCT de.process) FILTER (WHERE de.process IS NOT NULL AND trim(de.process) <> ''),
    array_agg(DISTINCT de.variety) FILTER (WHERE de.variety IS NOT NULL AND trim(de.variety) <> '')
  INTO v_processes, v_varieties
  FROM public.dried_plant_batch_sources dpbs
  JOIN public.plant_batches pb ON pb.id = dpbs.plant_batch_id
  JOIN public.drying_events de ON de.plant_batch_id = pb.id
  WHERE dpbs.dried_plant_batch_id = p_dried_batch_id;

  IF COALESCE(array_length(v_processes, 1), 0) > 0 THEN
    v_batch_process := v_processes[1];
  END IF;

  IF COALESCE(array_length(v_varieties, 1), 0) > 0 THEN
    v_batch_variety := v_varieties[1];
  END IF;

  IF v_dryer_id IS NULL THEN
    RAISE EXCEPTION 'Dried plant batch not found';
  END IF;

  IF COALESCE(p_unload_quantity, 0) <= 0 THEN
    RAISE EXCEPTION 'Unload quantity must be greater than zero';
  END IF;

  SELECT COALESCE(SUM((alloc->>'quantity')::numeric), 0)
  INTO v_sum_allocations
  FROM jsonb_array_elements(COALESCE(p_allocations, '[]'::jsonb)) AS alloc;

  IF ABS(v_sum_allocations - p_unload_quantity) > 0.0001 THEN
    RAISE EXCEPTION 'Allocated quantity (%) does not match unload quantity (%)', v_sum_allocations, p_unload_quantity;
  END IF;

  INSERT INTO public.active_unload_batches (
    dried_plant_batch_id,
    dryer_id,
    status,
    unload_quantity,
    started_at
  )
  VALUES (
    p_dried_batch_id,
    v_dryer_id,
    'transfer_pending',
    p_unload_quantity,
    now()
  )
  RETURNING id::text INTO v_active_batch_id;

  FOR v_allocation IN
    SELECT
      (alloc->>'target_silo_id')::uuid AS target_silo_id,
      (alloc->>'quantity')::numeric AS quantity,
      alloc->>'lot_number' AS lot_number
    FROM jsonb_array_elements(COALESCE(p_allocations, '[]'::jsonb)) AS alloc
  LOOP
    INSERT INTO public.active_unload_destinations (
      active_unload_batch_id,
      target_silo_id,
      quantity,
      lot_number
    )
    VALUES (
      v_active_batch_id::uuid,
      v_allocation.target_silo_id,
      v_allocation.quantity,
      v_allocation.lot_number
    );

    UPDATE public.storage_places
    SET activity_status = 'loading',
        loading_qty_qtl = COALESCE(loading_qty_qtl, 0) + v_allocation.quantity,
        loading_process = COALESCE(v_batch_process, loading_process),
        loading_variety = COALESCE(v_batch_variety, loading_variety),
        loaded_at = now()
    WHERE id = v_allocation.target_silo_id;
  END LOOP;

  UPDATE public.dried_plant_batches
  SET transfer_pending_at = now(), updated_at = now()
  WHERE id = p_dried_batch_id;

  UPDATE public.storage_places
  SET drying_status = 'unloading',
      activity_status = 'unloading',
      unloading_qty = COALESCE(unloading_qty, 0) + p_unload_quantity,
      drying_started_at = COALESCE(drying_started_at, now())
  WHERE id = v_dryer_id;

  RETURN v_active_batch_id;
END;
$$;


--
-- Name: start_unload_cooker(uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.start_unload_cooker(p_cooker_operation_id uuid, p_allocations jsonb) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation public.cooker_operations;
  v_batch public.cooked_plant_batches;
  v_item record;
  v_unload_id uuid;
  v_total numeric := 0;
  v_event_at timestamptz := now();
  v_batch_number integer;
BEGIN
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
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown_silos', 'cooker', 'rice_silo', 'final_rice_silo')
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
      'qtl',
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
    'qtl',
    v_operation.cooker_id,
    NULL,
    v_event_at,
    auth.uid()
  );

  RETURN true;
END;
$$;


--
-- Name: stop_cooking(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stop_cooking(p_cooker_operation_id uuid) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation public.cooker_operations;
  v_event_at timestamptz := now();
BEGIN
  SELECT * INTO v_operation FROM public.cooker_operations WHERE id = p_cooker_operation_id FOR UPDATE;
  IF NOT FOUND OR v_operation.status <> 'cooking' THEN RAISE EXCEPTION 'Cooker operation is not cooking'; END IF;
  UPDATE public.cooker_runs SET ended_at = v_event_at WHERE cooker_operation_id = p_cooker_operation_id AND ended_at IS NULL;
  UPDATE public.cooker_operations SET status = 'issued', updated_at = v_event_at WHERE id = p_cooker_operation_id;
  UPDATE public.storage_places SET activity_status = 'holding' WHERE id = v_operation.cooker_id;
  INSERT INTO public.storage_activity_events(physical_place_id,event_type,workflow_type,workflow_id,quantity,unit,source_place_id,destination_place_id,event_at,metadata,created_by)
  VALUES(v_operation.cooker_id,'operation_cancelled','cooking',p_cooker_operation_id,v_operation.quantity,'qtl',v_operation.source_paddy_silo_id,v_operation.cooker_id,v_event_at,jsonb_build_object('reason','cooking_stopped'),auth.uid());
  RETURN true;
END;
$$;


--
-- Name: stop_dryer_run(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stop_dryer_run(p_dryer_id uuid) RETURNS TABLE(dried_plant_batch_id uuid, plant_batch_id uuid, dryer_id uuid, started_at timestamp with time zone, ended_at timestamp with time zone, run_number integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_run record;
  v_dried_batch_id uuid;
  v_ended_at timestamptz;
BEGIN
  SELECT * INTO v_run
  FROM public.dryer_runs dr
  WHERE dr.dryer_id = p_dryer_id AND dr.ended_at IS NULL
  ORDER BY dr.started_at DESC LIMIT 1;

  IF v_run.id IS NULL THEN
    UPDATE public.storage_places sp SET dryer_operating_status = 'off' WHERE sp.id = p_dryer_id;
    RETURN QUERY SELECT NULL::uuid, NULL::uuid, p_dryer_id, NULL::timestamptz, NULL::timestamptz, NULL::integer;
    RETURN;
  END IF;

  v_dried_batch_id := v_run.dried_plant_batch_id;

  -- FIXED: Cannot use table alias in SET clause (dr.ended_at) - use column name directly
  UPDATE public.dryer_runs 
  SET ended_at = now()
  WHERE id = v_run.id
  RETURNING ended_at INTO v_ended_at;

  IF v_dried_batch_id IS NOT NULL THEN
    UPDATE public.dried_plant_batches dpb
    SET completed_at = now(), status = 'completed', updated_at = now()
    WHERE dpb.id = v_dried_batch_id;
  END IF;

  UPDATE public.storage_places sp SET dryer_operating_status = 'off' WHERE sp.id = p_dryer_id;

  RETURN QUERY SELECT v_run.dried_plant_batch_id, v_run.plant_batch_id, v_run.dryer_id, 
                     v_run.started_at, v_ended_at, v_run.run_number;
END;
$$;


--
-- Name: sync_active_unload_storage_lock(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_active_unload_storage_lock() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_destination record;
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status = 'transfer_pending' THEN
    PERFORM public.acquire_storage_location_lock(NEW.dryer_id, 'dryer_unload', NEW.id::text, 'transfer_pending');
    FOR v_destination IN
      SELECT target_silo_id FROM public.active_unload_destinations
      WHERE active_unload_batch_id = NEW.id
    LOOP
      PERFORM public.acquire_storage_location_lock(v_destination.target_silo_id, 'dryer_unload', NEW.id::text, 'transfer_pending');
    END LOOP;
  ELSIF TG_OP = 'UPDATE' AND OLD.status = 'transfer_pending' AND NEW.status = 'completed' THEN
    PERFORM public.release_storage_location_lock(NEW.dryer_id, 'dryer_unload', NEW.id::text);
    FOR v_destination IN
      SELECT target_silo_id FROM public.active_unload_destinations
      WHERE active_unload_batch_id = NEW.id
    LOOP
      PERFORM public.release_storage_location_lock(v_destination.target_silo_id, 'dryer_unload', NEW.id::text);
    END LOOP;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: sync_completed_dryer_unload_metadata(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_completed_dryer_unload_metadata() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_process text;
  v_variety text;
  v_process_count integer;
  v_variety_count integer;
  v_destination record;
BEGIN
  IF NEW.status <> 'completed' OR OLD.status IS NOT DISTINCT FROM NEW.status THEN
    RETURN NEW;
  END IF;

  SELECT COUNT(DISTINCT NULLIF(de.process, '')),
         COUNT(DISTINCT NULLIF(de.variety, ''))
  INTO v_process_count, v_variety_count
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batches AS plant ON plant.id = source.plant_batch_id
  JOIN public.drying_events AS de ON de.plant_batch_id = plant.id
  WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id;

  IF v_process_count = 1 THEN
    SELECT MIN(NULLIF(de.process, ''))
    INTO v_process
    FROM public.dried_plant_batch_sources AS source
    JOIN public.plant_batches AS plant ON plant.id = source.plant_batch_id
    JOIN public.drying_events AS de ON de.plant_batch_id = plant.id
    WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id;
  END IF;

  IF v_variety_count = 1 THEN
    SELECT MIN(NULLIF(de.variety, ''))
    INTO v_variety
    FROM public.dried_plant_batch_sources AS source
    JOIN public.plant_batches AS plant ON plant.id = source.plant_batch_id
    JOIN public.drying_events AS de ON de.plant_batch_id = plant.id
    WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id;
  END IF;

  FOR v_destination IN
    SELECT target_silo_id
    FROM public.active_unload_destinations
    WHERE active_unload_batch_id = NEW.id
  LOOP
    UPDATE public.storage_places
    SET loading_process = COALESCE(v_process, loading_process),
        loading_variety = COALESCE(v_variety, loading_variety)
    WHERE id = v_destination.target_silo_id;
  END LOOP;

  RETURN NEW;
END;
$$;


--
-- Name: sync_cooker_allocation_lineage(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_allocation_lineage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.cooker_operations
  SET plant_batch_id = NEW.plant_batch_id,
      paddy_batch_id = NULL,
      updated_at = now()
  WHERE id = NEW.cooker_operation_id
    AND plant_batch_id IS DISTINCT FROM NEW.plant_batch_id;

  INSERT INTO public.cooker_plant_batches(
    cooker_operation_id, batch_number, total_quantity, remaining_quantity,
    process, process_done, variety, status
  )
  SELECT
    operation.id,
    batch.plant_batch_number,
    operation.quantity,
    operation.quantity,
    COALESCE(operation.source_process, operation.process),
    COALESCE(operation.process_done, 'steam'),
    COALESCE(operation.source_variety, '—'),
    CASE WHEN operation.status IN ('issued', 'cooking', 'completed', 'unloading')
      THEN operation.status ELSE 'issued' END
  FROM public.cooker_operations operation
  JOIN public.plant_batches batch ON batch.id = NEW.plant_batch_id
  WHERE operation.id = NEW.cooker_operation_id
  ON CONFLICT (cooker_operation_id) DO UPDATE
  SET batch_number = EXCLUDED.batch_number,
      updated_at = now();
  RETURN NEW;
END;
$$;


--
-- Name: sync_cooker_issue_destination_activity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_issue_destination_activity() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.storage_places
  SET activity_status = 'loading'
  WHERE id = NEW.cooker_id;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at,
    metadata, created_by
  ) VALUES (
    NEW.cooker_id, 'loading_started', 'cooker_load', NEW.id,
    NEW.quantity, 'qtl', NEW.source_paddy_silo_id, NEW.cooker_id, NEW.issued_at,
    jsonb_build_object('process', NEW.process, 'variety', NEW.source_variety), auth.uid()
  );

  RETURN NEW;
END;
$$;


--
-- Name: sync_cooker_issue_source_activity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_issue_source_activity() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_operation public.cooker_operations;
BEGIN
  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = NEW.cooker_operation_id;

  UPDATE public.storage_places
  SET activity_status = 'unloading'
  WHERE id = NEW.source_paddy_silo_id;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id,
    quantity, unit, source_place_id, destination_place_id, event_at,
    metadata, created_by
  ) VALUES (
    NEW.source_paddy_silo_id, 'unloading_started', 'cooker_load', NEW.cooker_operation_id,
    NEW.quantity, 'qtl', NEW.source_paddy_silo_id, v_operation.cooker_id, v_operation.issued_at,
    jsonb_build_object('process', v_operation.process, 'variety', v_operation.source_variety), auth.uid()
  );

  RETURN NEW;
END;
$$;


--
-- Name: sync_cooker_operation_plant_batch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_operation_plant_batch() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    DECLARE
    v_plant_batch_id uuid := NEW.plant_batch_id;
    v_batch_number integer;
    v_source_type text;
    v_source_id uuid;
    BEGIN
    IF v_plant_batch_id IS NULL AND NEW.paddy_batch_id IS NOT NULL THEN
        v_plant_batch_id := public.ensure_global_plant_batch(NULL, NEW.paddy_batch_id);
    END IF;

    IF v_plant_batch_id IS NULL AND NEW.dried_plant_batch_id IS NOT NULL THEN
        v_plant_batch_id := public.resolve_plant_batch_for_source(
        'dried_plant_batch', NEW.dried_plant_batch_id
        );
    END IF;

    IF v_plant_batch_id IS NULL THEN
        SELECT
        CASE
            WHEN source.plant_batch_id IS NOT NULL THEN 'plant_batch'
            WHEN source.dried_plant_batch_id IS NOT NULL THEN 'dried_plant_batch'
            WHEN source.paddy_batch_id IS NOT NULL THEN 'paddy_batch'
        END,
        COALESCE(source.plant_batch_id, source.dried_plant_batch_id, source.paddy_batch_id)
        INTO v_source_type, v_source_id
        FROM public.cooker_operation_sources source
        WHERE source.cooker_operation_id = NEW.id
        ORDER BY source.created_at
        LIMIT 1;

        IF v_source_type = 'paddy_batch' THEN
        v_plant_batch_id := public.ensure_global_plant_batch(NULL, v_source_id);
        ELSIF v_source_type IS NOT NULL THEN
        v_plant_batch_id := public.resolve_plant_batch_for_source(v_source_type, v_source_id);
        END IF;
    END IF;

    IF v_plant_batch_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT plant_batch_number INTO v_batch_number
    FROM public.plant_batches
    WHERE id = v_plant_batch_id;

    IF v_batch_number IS NULL THEN
        RAISE EXCEPTION 'Resolved Cooker Plant Batch does not exist';
    END IF;

    UPDATE public.cooker_operations
    SET plant_batch_id = v_plant_batch_id,
        updated_at = now()
    WHERE id = NEW.id
        AND plant_batch_id IS DISTINCT FROM v_plant_batch_id;

    UPDATE public.cooker_plant_batches
    SET batch_number = v_batch_number,
        updated_at = now()
    WHERE cooker_operation_id = NEW.id
        AND batch_number IS DISTINCT FROM v_batch_number;

    RETURN NEW;
    END;
    $$;


--
-- Name: sync_cooker_operation_storage_lock(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_operation_storage_lock() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_source record;
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status = 'issued' AND NEW.transfer_completed_at IS NULL THEN
    PERFORM public.acquire_storage_location_lock(NEW.cooker_id, 'cooker_load', NEW.id::text, 'transfer_pending');
    FOR v_source IN
      SELECT source_paddy_silo_id FROM public.cooker_operation_sources
      WHERE cooker_operation_id = NEW.id
    LOOP
      PERFORM public.acquire_storage_location_lock(v_source.source_paddy_silo_id, 'cooker_load', NEW.id::text, 'transfer_pending');
    END LOOP;
  ELSIF TG_OP = 'UPDATE' AND OLD.transfer_completed_at IS NULL AND NEW.transfer_completed_at IS NOT NULL THEN
    PERFORM public.release_storage_location_lock(NEW.cooker_id, 'cooker_load', NEW.id::text);
    FOR v_source IN
      SELECT source_paddy_silo_id FROM public.cooker_operation_sources
      WHERE cooker_operation_id = NEW.id
    LOOP
      PERFORM public.release_storage_location_lock(v_source.source_paddy_silo_id, 'cooker_load', NEW.id::text);
    END LOOP;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: sync_cooker_plant_batch_quantities(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_plant_batch_quantities() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.cooker_plant_batches
  SET remaining_quantity = NEW.remaining_quantity,
      status = CASE WHEN NEW.status = 'unloaded' THEN 'unloaded' ELSE status END,
      updated_at = now()
  WHERE id = NEW.cooker_plant_batch_id;
  RETURN NEW;
END;
$$;


--
-- Name: sync_cooker_plant_batch_status(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_plant_batch_status() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.cooker_plant_batches
  SET status = CASE
      WHEN NEW.status IN ('issued', 'cooking', 'completed', 'unloaded') THEN NEW.status
      ELSE status
    END,
    updated_at = now()
  WHERE cooker_operation_id = NEW.id;
  RETURN NEW;
END;
$$;


--
-- Name: sync_cooker_source_plant_batch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_source_plant_batch() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
    DECLARE
    v_plant_batch_id uuid;
    BEGIN
    IF NEW.plant_batch_id IS NOT NULL THEN
        v_plant_batch_id := NEW.plant_batch_id;
    ELSIF NEW.paddy_batch_id IS NOT NULL THEN
        v_plant_batch_id := public.ensure_global_plant_batch(NULL, NEW.paddy_batch_id);
    ELSIF NEW.dried_plant_batch_id IS NOT NULL THEN
        v_plant_batch_id := public.resolve_plant_batch_for_source(
        'dried_plant_batch', NEW.dried_plant_batch_id
        );
    END IF;

    IF v_plant_batch_id IS NOT NULL THEN
        UPDATE public.cooker_operations
        SET plant_batch_id = v_plant_batch_id,
            updated_at = now()
        WHERE id = NEW.cooker_operation_id
        AND plant_batch_id IS DISTINCT FROM v_plant_batch_id;
    END IF;

    RETURN NEW;
    END;
    $$;


--
-- Name: sync_cooker_unload_storage_lock(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_cooker_unload_storage_lock() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_destination record;
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status = 'transfer_pending' THEN
    PERFORM public.acquire_storage_location_lock(NEW.cooker_id, 'cooker_unload', NEW.id::text, 'transfer_pending');
    FOR v_destination IN
      SELECT target_silo_id FROM public.cooker_unload_destinations
      WHERE cooker_unload_batch_id = NEW.id
    LOOP
      PERFORM public.acquire_storage_location_lock(v_destination.target_silo_id, 'cooker_unload', NEW.id::text, 'transfer_pending');
    END LOOP;
  ELSIF TG_OP = 'UPDATE' AND OLD.status = 'transfer_pending' AND NEW.status = 'completed' THEN
    PERFORM public.release_storage_location_lock(NEW.cooker_id, 'cooker_unload', NEW.id::text);
    FOR v_destination IN
      SELECT target_silo_id FROM public.cooker_unload_destinations
      WHERE cooker_unload_batch_id = NEW.id
    LOOP
      PERFORM public.release_storage_location_lock(v_destination.target_silo_id, 'cooker_unload', NEW.id::text);
    END LOOP;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: sync_dryer_allocation_lineage(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_dryer_allocation_lineage() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.drying_events
  SET plant_batch_id = NEW.plant_batch_id
  WHERE drying_session_id = NEW.drying_session_id
    AND paddy_silo_id = NEW.source_silo_id
    AND status = 'issued'
    AND plant_batch_id IS DISTINCT FROM NEW.plant_batch_id;
  RETURN NEW;
END;
$$;


--
-- Name: sync_dryer_unload_silo_metadata(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_dryer_unload_silo_metadata() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF NEW.status = 'unloaded' AND NEW.unload_silo_id IS NOT NULL THEN
    UPDATE public.storage_places
    SET loading_process = NULLIF(NEW.process, ''),
        loading_variety = NULLIF(NEW.variety, '')
    WHERE id = NEW.unload_silo_id;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: sync_drying_event_storage_lock(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_drying_event_storage_lock() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'INSERT' AND NEW.status = 'issued' THEN
    PERFORM public.acquire_storage_location_lock(NEW.paddy_silo_id, 'issue_to_dryer', COALESCE(NULLIF(NEW.drying_session_id, ''), NEW.id::text), 'transfer_pending');
    PERFORM public.acquire_storage_location_lock(NEW.dryer_id, 'issue_to_dryer', COALESCE(NULLIF(NEW.drying_session_id, ''), NEW.id::text), 'transfer_pending');
  ELSIF TG_OP = 'UPDATE' AND OLD.status = 'issued' AND NEW.status = 'unloaded' THEN
    PERFORM public.release_storage_location_lock(OLD.paddy_silo_id, 'issue_to_dryer', COALESCE(NULLIF(OLD.drying_session_id, ''), OLD.id::text));
    PERFORM public.release_storage_location_lock(OLD.dryer_id, 'issue_to_dryer', COALESCE(NULLIF(OLD.drying_session_id, ''), OLD.id::text));
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: sync_process_cycle_history_end(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_process_cycle_history_end() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.process_cycle_history
  SET ended_at = NEW.ended_at
  WHERE (process_type = 'dryer' AND dryer_run_id = NEW.id)
     OR (process_type = 'cooker' AND cooker_run_id = NEW.id);
  RETURN NEW;
END;
$$;


--
-- Name: touch_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.touch_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;


--
-- Name: tr_audit_batch(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_batch() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    PERFORM public.write_batch_audit(NEW.id, 'created', 'batch',
      'Batch '||NEW.batch_number||' created · '||NEW.net_quantity_qtl||' ton '||NEW.owner_type, to_jsonb(NEW));
  ELSIF TG_OP = 'UPDATE' THEN
    PERFORM public.write_batch_audit(NEW.id, 'updated', 'batch',
      'Batch updated (status '||OLD.status||' → '||NEW.status||', remaining '||OLD.remaining_qtl||' → '||NEW.remaining_qtl||')',
      jsonb_build_object('old', to_jsonb(OLD), 'new', to_jsonb(NEW)));
  ELSIF TG_OP = 'DELETE' THEN
    PERFORM public.write_batch_audit(OLD.id, 'deleted', 'batch', 'Batch '||OLD.batch_number||' deleted', to_jsonb(OLD));
    RETURN OLD;
  END IF;
  RETURN NEW;
END $$;


--
-- Name: tr_audit_collection(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_collection() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    PERFORM public.write_transaction_audit(
      'collection',
      NEW.id,
      'updated',
      'collection',
      'Collection updated',
      row_to_json(OLD)::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'INSERT' THEN
    PERFORM public.write_transaction_audit(
      'collection',
      NEW.id,
      'created',
      'collection',
      'Collection created',
      NULL::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'DELETE' THEN
    PERFORM public.write_transaction_audit(
      'collection',
      OLD.id,
      'deleted',
      'collection',
      'Collection deleted',
      row_to_json(OLD)::jsonb,
      NULL::jsonb
    );
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;


--
-- Name: tr_audit_expense(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_expense() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    PERFORM public.write_transaction_audit(
      'expense',
      NEW.id,
      'updated',
      'expense',
      'Expense updated: ' || COALESCE(NEW.notes, ''),
      row_to_json(OLD)::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'INSERT' THEN
    PERFORM public.write_transaction_audit(
      'expense',
      NEW.id,
      'created',
      'expense',
      'Expense created: ' || COALESCE(NEW.notes, ''),
      NULL::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'DELETE' THEN
    PERFORM public.write_transaction_audit(
      'expense',
      OLD.id,
      'deleted',
      'expense',
      'Expense deleted',
      row_to_json(OLD)::jsonb,
      NULL::jsonb
    );
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;


--
-- Name: tr_audit_intake(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_intake() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  PERFORM public.write_batch_audit(NEW.batch_id, 'intake_recorded', 'intake',
    'Truck '||COALESCE(NEW.truck_number,'—')||' · gross '||NEW.gross_weight_qtl||' ton · net '||NEW.net_quantity_qtl||' ton',
    to_jsonb(NEW));
  RETURN NEW;
END $$;


--
-- Name: tr_audit_loan(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_loan() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    PERFORM public.write_transaction_audit(
      'loan',
      NEW.id,
      'updated',
      'loan',
      'Loan updated',
      row_to_json(OLD)::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'INSERT' THEN
    PERFORM public.write_transaction_audit(
      'loan',
      NEW.id,
      'created',
      'loan',
      'Loan created',
      NULL::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'DELETE' THEN
    PERFORM public.write_transaction_audit(
      'loan',
      OLD.id,
      'deleted',
      'loan',
      'Loan deleted',
      row_to_json(OLD)::jsonb,
      NULL::jsonb
    );
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;


--
-- Name: tr_audit_party(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_party() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    NEW.updated_by := auth.uid();
    NEW.updated_at := now();
    PERFORM public.write_transaction_audit(
      'party',
      NEW.id,
      'updated',
      'party',
      'Party updated: ' || NEW.name
    );
  ELSIF TG_OP = 'INSERT' THEN
    NEW.updated_by := auth.uid();
    PERFORM public.write_transaction_audit(
      'party',
      NEW.id,
      'created',
      'party',
      'Party created: ' || NEW.name
    );
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: tr_audit_proc(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_proc() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE sname text;
BEGIN
  SELECT name INTO sname FROM public.suppliers WHERE id = NEW.supplier_id;
  PERFORM public.write_batch_audit(NEW.batch_id, 'procurement_linked', 'procurement',
  'Linked to supplier '||COALESCE(sname,'—')||' · rate ₹'||NEW.purchase_rate||'/ton · '||NEW.payment_mode,
  to_jsonb(NEW));
  RETURN NEW;
END $$;


--
-- Name: tr_audit_prod(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_prod() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  PERFORM public.write_batch_audit(NEW.batch_id, 'production_run', 'production_run',
    'Milled '||NEW.paddy_used_qtl||' ton → rice '||NEW.rice_qtl||' ton ('||COALESCE(round(NEW.recovery_pct::numeric,1)::text,'—')||'% recovery)',
    to_jsonb(NEW));
  RETURN NEW;
END $$;


--
-- Name: tr_audit_prod_update(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_prod_update() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF (NEW.rice_qtl + NEW.bran_qtl + NEW.broken_rice_qtl + NEW.husk_qtl) >
     (OLD.rice_qtl + OLD.bran_qtl + OLD.broken_rice_qtl + OLD.husk_qtl) THEN
    PERFORM public.write_batch_audit(
      NEW.batch_id, 'output_recorded', 'production_run',
      'Output recorded · rice '||NEW.rice_qtl||' ton · bran '||NEW.bran_qtl||
        ' ton · broken '||NEW.broken_rice_qtl||' ton · husk '||NEW.husk_qtl||
        ' ton ('||COALESCE(round(NEW.recovery_pct::numeric,1)::text,'—')||'% recovery)',
      jsonb_build_object('old', to_jsonb(OLD), 'new', to_jsonb(NEW))
    );
  END IF;
  RETURN NEW;
END $$;


--
-- Name: tr_audit_sale(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_audit_sale() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    PERFORM public.write_transaction_audit(
      'sale',
      NEW.id,
      'updated',
      'sale',
      'Sale updated',
      row_to_json(OLD)::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'INSERT' THEN
    PERFORM public.write_transaction_audit(
      'sale',
      NEW.id,
      'created',
      'sale',
      'Sale created',
      NULL::jsonb,
      row_to_json(NEW)::jsonb
    );
  ELSIF TG_OP = 'DELETE' THEN
    PERFORM public.write_transaction_audit(
      'sale',
      OLD.id,
      'deleted',
      'sale',
      'Sale deleted',
      row_to_json(OLD)::jsonb,
      NULL::jsonb
    );
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;


--
-- Name: tr_log_production_run_added(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.tr_log_production_run_added() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  PERFORM public.record_input_batch_event(
    NEW.paddy_issued_for_production_id,
    'production_run_added',
    'Production run recorded: ' || NEW.paddy_used_qtl || ' ton paddy milled, ' || COALESCE(NEW.rice_qtl, 0) || ' ton rice produced'
  );
  RETURN NEW;
END;
$$;


--
-- Name: trg_reconcile_dryer_after_dried_batch_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_reconcile_dryer_after_dried_batch_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  PERFORM public.reconcile_dryer_storage_quantity(NEW.dryer_id);
  RETURN NEW;
END;
$$;


--
-- Name: unload_from_dried_batch(uuid, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.unload_from_dried_batch(p_dried_batch_id uuid, p_unload_quantity numeric) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_batch record;
  v_new_unloaded numeric(12,3);
  v_remaining_qty numeric(12,3);
BEGIN
  SELECT * INTO v_batch
  FROM public.dried_plant_batches
  WHERE id = p_dried_batch_id;

  IF v_batch.id IS NULL THEN
    RAISE EXCEPTION 'Dried plant batch not found';
  END IF;

  v_new_unloaded := COALESCE(v_batch.unloaded_quantity, 0) + p_unload_quantity;

  IF v_new_unloaded > v_batch.total_quantity THEN
    RAISE EXCEPTION 'Cannot unload more than total quantity (total: %, unloaded: %, attempted: %)',
      v_batch.total_quantity, v_batch.unloaded_quantity, v_new_unloaded;
  END IF;

  v_remaining_qty := v_batch.total_quantity - v_new_unloaded;

  UPDATE public.dried_plant_batches
  SET unloaded_quantity = v_new_unloaded,
      remaining_quantity = v_remaining_qty,
      status = CASE WHEN v_remaining_qty <= 0 THEN 'completed' ELSE 'active' END,
      completed_at = CASE WHEN v_remaining_qty <= 0 THEN now() ELSE NULL END,
      updated_at = now()
  WHERE id = p_dried_batch_id;

  RETURN TRUE;
END;
$$;


--
-- Name: update_dried_batch_remaining_quantity(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_dried_batch_remaining_quantity() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  NEW.remaining_quantity := NEW.total_quantity - COALESCE(NEW.unloaded_quantity, 0);
  RETURN NEW;
END;
$$;


--
-- Name: update_issued_used_qty(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.update_issued_used_qty() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE public.paddy_issued_for_production
  SET used_qty = (
    SELECT COALESCE(SUM(paddy_used_qtl), 0)
    FROM public.production_runs
    WHERE paddy_issued_for_production_id = NEW.paddy_issued_for_production_id
  )
  WHERE id = NEW.paddy_issued_for_production_id;
  
  RETURN NEW;
END;
$$;


--
-- Name: write_batch_audit(uuid, text, text, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.write_batch_audit(_batch_id uuid, _action text, _entity text, _summary text, _details jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE uid uuid := auth.uid(); em text; rs text;
BEGIN
  SELECT email INTO em FROM public.profiles WHERE id = uid;
  SELECT string_agg(role::text, ',') INTO rs FROM public.user_roles WHERE user_id = uid;
  INSERT INTO public.batch_audit_log(batch_id, actor_id, actor_email, actor_roles, action, entity, summary, details)
  VALUES (_batch_id, uid, em, rs, _action, _entity, _summary, _details);
END $$;


--
-- Name: write_completed_dryer_transfer_activity_events(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.write_completed_dryer_transfer_activity_events() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_event_at timestamptz := COALESCE(NEW.completed_at, now());
  v_process text;
  v_variety text;
  v_process_count integer;
  v_variety_count integer;
  v_dry_seconds bigint;
  v_process_done text;
BEGIN
  IF OLD.status IS DISTINCT FROM 'transfer_pending'
     OR NEW.status IS DISTINCT FROM 'completed' THEN
    RETURN NEW;
  END IF;

  SELECT COUNT(DISTINCT NULLIF(event.process, '')),
         COUNT(DISTINCT NULLIF(event.variety, ''))
  INTO v_process_count, v_variety_count
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batches AS plant ON plant.id = source.plant_batch_id
  JOIN public.drying_events AS event ON event.plant_batch_id = plant.id
  WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id;

  IF v_process_count = 1 THEN
    SELECT event.process INTO v_process
    FROM public.dried_plant_batch_sources AS source
    JOIN public.plant_batches AS plant ON plant.id = source.plant_batch_id
    JOIN public.drying_events AS event ON event.plant_batch_id = plant.id
    WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id
      AND NULLIF(event.process, '') IS NOT NULL
    ORDER BY event.created_at
    LIMIT 1;
  END IF;

  IF v_variety_count = 1 THEN
    SELECT event.variety INTO v_variety
    FROM public.dried_plant_batch_sources AS source
    JOIN public.plant_batches AS plant ON plant.id = source.plant_batch_id
    JOIN public.drying_events AS event ON event.plant_batch_id = plant.id
    WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id
      AND NULLIF(event.variety, '') IS NOT NULL
    ORDER BY event.created_at
    LIMIT 1;
  END IF;

  SELECT COALESCE(
    SUM(EXTRACT(EPOCH FROM (COALESCE(run.ended_at, v_event_at) - run.started_at))),
    0
  )::bigint
  INTO v_dry_seconds
  FROM public.dryer_runs AS run
  WHERE run.dried_plant_batch_id = NEW.dried_plant_batch_id
    AND run.started_at IS NOT NULL;

  v_process_done := 'Dry-' || LPAD((v_dry_seconds / 3600)::text, 2, '0') || ':'
    || LPAD(((v_dry_seconds % 3600) / 60)::text, 2, '0') || ':'
    || LPAD((v_dry_seconds % 60)::text, 2, '0')
    || ' • Boil-00:00:00 • Steam-00:00:00';

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  )
  SELECT
    destination.target_silo_id, 'loaded', 'dryer_unload', NEW.id::uuid,
    destination.quantity, 'qtl', NEW.dryer_id, destination.target_silo_id,
    v_event_at,
    jsonb_build_object(
      'process', v_process,
      'variety', v_variety,
      'process_done', v_process_done,
      'dried_plant_batch_id', NEW.dried_plant_batch_id
    ),
    auth.uid()
  FROM public.active_unload_destinations AS destination
  WHERE destination.active_unload_batch_id = NEW.id
    AND destination.quantity > 0;

  RETURN NEW;
END;
$$;


