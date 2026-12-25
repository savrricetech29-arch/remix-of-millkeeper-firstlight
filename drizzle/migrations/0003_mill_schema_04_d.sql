
-- ===== settings_and_drafts.sql =====
CREATE TABLE public.badge_presets (
  preset_key text PRIMARY KEY CHECK (preset_key IN ('moisture_pct', 'deduction_pct', 'bag_size', 'quantity_step')),
  items jsonb NOT NULL DEFAULT '[]'::jsonb CHECK (jsonb_typeof(items) = 'array' AND jsonb_array_length(items) <= 4),
  updated_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.badge_presets TO authenticated;
GRANT ALL ON public.badge_presets TO service_role;

ALTER TABLE public.badge_presets ENABLE ROW LEVEL SECURITY;

CREATE POLICY badge_presets_read_staff ON public.badge_presets
  FOR SELECT TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))));

CREATE POLICY badge_presets_insert_settings_tab ON public.badge_presets
  FOR INSERT TO authenticated
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.user_tab_permissions p
    WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'
  ));

CREATE POLICY badge_presets_update_settings_tab ON public.badge_presets
  FOR UPDATE TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.user_tab_permissions p
    WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'
  ))
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.user_tab_permissions p
    WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'
  ));

CREATE POLICY badge_presets_delete_settings_tab ON public.badge_presets
  FOR DELETE TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.user_tab_permissions p
    WHERE p.user_id = (SELECT auth.uid()) AND p.tab_path = '/settings'
  ));

ALTER TABLE public.user_tab_permissions DROP CONSTRAINT user_tab_permissions_tab_path_check;
ALTER TABLE public.user_tab_permissions ADD CONSTRAINT user_tab_permissions_tab_path_check
  CHECK (tab_path = ANY (ARRAY['/dashboard', '/transactions', '/inventory', '/intake', '/batches',
    '/production', '/plant', '/mill', '/production-output', '/sales', '/input-batches', '/silos',
    '/pending-amounts', '/accountant-batches', '/expenses', '/collections', '/cashbook', '/bankbook',
    '/loans', '/suppliers', '/customers', '/parties', '/govt-obligations', '/reports', '/users',
    '/attendance', '/storage', '/settings', '@action:issue_to_production_manager']));

-- Existing Owners get the new Settings tab.
INSERT INTO public.user_tab_permissions (user_id, tab_path)
SELECT DISTINCT r.user_id, '/settings'
FROM public.user_roles r
WHERE r.role = 'owner'
  AND NOT EXISTS (
    SELECT 1 FROM public.user_tab_permissions p
    WHERE p.user_id = r.user_id AND p.tab_path = '/settings'
  );

CREATE OR REPLACE FUNCTION public.replace_user_tab_permissions(p_user_id uuid, p_tab_paths text[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
         '/users', '/attendance', '/storage', '/settings',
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
$function$;CREATE TABLE public.intake_drafts (
  draft_key text PRIMARY KEY CHECK (draft_key ~ '^(new|unload):[0-9a-f-]{36}$'),
  data jsonb NOT NULL,
  updated_by uuid DEFAULT auth.uid(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.intake_drafts TO authenticated;
GRANT ALL ON public.intake_drafts TO service_role;

ALTER TABLE public.intake_drafts ENABLE ROW LEVEL SECURITY;

CREATE POLICY intake_drafts_staff_access ON public.intake_drafts
  FOR ALL TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))))
  WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));

-- ===== 20_move_grain_between_any_containers.sql =====
-- Grain may now be moved between any two kinds of container.
ALTER TABLE public.storage_activity_events DROP CONSTRAINT storage_activity_events_workflow_type_check;
ALTER TABLE public.storage_activity_events ADD CONSTRAINT storage_activity_events_workflow_type_check
  CHECK (workflow_type = ANY (ARRAY['paddy_intake', 'issue_to_production', 'issue_to_dryer', 'drying', 'dryer_unload',
    'cooker_load', 'cooking', 'cooker_unload', 'issue_to_mill', 'rice_silo_transfer', 'final_rice_transfer', 'storage_transfer']));

-- Takes stock out of a godown's lots, oldest first.
CREATE OR REPLACE FUNCTION public.take_from_godown_lots(p_godown_id uuid, p_quantity numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_lot record;
  v_left numeric := COALESCE(p_quantity, 0);
  v_take numeric;
BEGIN
  FOR v_lot IN
    SELECT lot.id, lot.quantity_qtl
    FROM public.godown_lot_inventory AS lot
    WHERE lot.godown_id = p_godown_id AND lot.quantity_qtl > 0
    ORDER BY lot.updated_at, lot.created_at, lot.id
    FOR UPDATE
  LOOP
    EXIT WHEN v_left <= 0.0001;
    v_take := LEAST(v_left, v_lot.quantity_qtl);
    UPDATE public.godown_lot_inventory
    SET quantity_qtl = quantity_qtl - v_take, updated_at = now()
    WHERE id = v_lot.id;
    v_left := v_left - v_take;
  END LOOP;
END;
$function$;
REVOKE ALL ON FUNCTION public.take_from_godown_lots(uuid, numeric) FROM PUBLIC, anon, authenticated;

-- Grain unloaded from one machine straight into another arrives as a load that machine can start,
-- the same record an issue from a silo leaves once its transfer is complete.
CREATE OR REPLACE FUNCTION public.receive_into_machine(
  p_machine_id uuid, p_quantity numeric, p_source_place_id uuid,
  p_source_batch_type text, p_source_batch_id uuid, p_event_at timestamptz DEFAULT now()
)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_type text;
  v_plant_batch_id uuid := gen_random_uuid();
BEGIN
  SELECT place.type INTO v_type FROM public.storage_places AS place WHERE place.id = p_machine_id;
  IF v_type IS NULL OR v_type NOT IN ('dryer', 'cooker', 'boiler') OR COALESCE(p_quantity, 0) <= 0 THEN
    RETURN NULL;
  END IF;

  INSERT INTO public.plant_batches(
    id, drying_session_id, plant_batch_number, originating_issue_id,
    source_batch_type, source_batch_id, issued_quantity, lifecycle_version
  ) VALUES (
    v_plant_batch_id, 'clean-issue-' || gen_random_uuid()::text, nextval('public.plant_batch_seq'), NULL,
    p_source_batch_type, p_source_batch_id, p_quantity, 'clean_v1'
  );

  IF v_type = 'dryer' THEN
    INSERT INTO public.dryer_holding_entries(dryer_id, plant_batch_id, quantity, status, entered_at, transferred_at)
    VALUES (p_machine_id, v_plant_batch_id, p_quantity, 'open', p_event_at, p_event_at);
  ELSE
    INSERT INTO public.cooker_holding_entries(cooker_id, plant_batch_id, quantity, status, entered_at, transferred_at)
    VALUES (p_machine_id, v_plant_batch_id, p_quantity, 'open', p_event_at, p_event_at);
  END IF;

  INSERT INTO public.plant_batch_source_allocations(
    plant_batch_id, source_silo_id, source_batch_type, source_batch_id, source_issue_id, quantity
  ) VALUES (
    v_plant_batch_id, p_source_place_id, p_source_batch_type, p_source_batch_id, NULL, p_quantity
  );
  RETURN v_plant_batch_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.receive_into_machine(uuid, numeric, uuid, text, uuid, timestamptz) FROM PUBLIC, anon, authenticated;

-- A direct move between two storage silos of any kind. Each lot keeps its batch, variety,
-- process and process done, so the destination shows exactly what arrived.
CREATE OR REPLACE FUNCTION public.move_stock_between_storage(
  p_source_id uuid, p_destination_id uuid, p_lots jsonb, p_remarks text DEFAULT NULL
)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_kinds text[] := ARRAY['paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo'];
  v_source public.storage_places;
  v_destination public.storage_places;
  v_source_qty numeric;
  v_lot jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_event_at timestamptz := now();
  v_event_id uuid;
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
  IF v_destination.capacity IS NOT NULL
     AND COALESCE(v_destination.quantity, 0) + v_total > v_destination.capacity + 0.0001 THEN
    RAISE EXCEPTION '% does not have enough room left', v_destination.name;
  END IF;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(p_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;

    -- Movement record the Silos and Plant screens read: left the source, arrived in the destination.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id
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
        WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid)
    )
    RETURNING id INTO v_event_id;

    IF v_destination.type = 'godown_silos' THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (p_destination_id, COALESCE(NULLIF(trim(COALESCE(v_lot->>'lot_number', '')), ''), '—'), v_qty)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;
  END LOOP;

  IF v_source.type = 'godown_silos' THEN
    PERFORM public.take_from_godown_lots(p_source_id, v_total);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - v_total),
      loading_process = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_variety END,
      remarks = COALESCE(NULLIF(trim(COALESCE(p_remarks, '')), ''), remarks)
  WHERE id = p_source_id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total,
      loaded_at = v_event_at
  WHERE id = p_destination_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES
  (p_source_id, 'unloaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid()),
  (p_destination_id, 'loaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid());

  RETURN v_total;
END;
$function$;
REVOKE ALL ON FUNCTION public.move_stock_between_storage(uuid, uuid, jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.move_stock_between_storage(uuid, uuid, jsonb, text) TO authenticated;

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
BEGIN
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

  PERFORM 1
  FROM public.storage_places
  WHERE id = p_equipment_id
    AND (type = v_place_type OR (v_equipment_type = 'cooker' AND type IN ('cooker', 'boiler')))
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
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo')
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
      v_source.quantity, 'qtl', v_source.source_silo_id, p_equipment_id, v_event_at,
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
    v_total_quantity, 'qtl',
    CASE WHEN array_length(v_source_ids, 1) = 1 THEN v_source_ids[1] ELSE NULL END,
    p_equipment_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('plant_batch_id', v_plant_batch_id, 'holding_entry_id', v_holding_id,
      'process', v_process, 'variety', v_variety, 'lifecycle_version', 'clean_v1')),
    auth.uid(), v_plant_batch_id
  );

  RETURN v_plant_batch_id;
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
      AND place.type IN ('paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo')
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
               WHERE place.id = v_allocation.source_silo_id AND place.type = 'godown_silos') THEN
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

  UPDATE public.dryer_holding_entries
  SET transferred_at = v_event_at
  WHERE id = v_holding.id;

  UPDATE public.storage_places AS place
  SET quantity = COALESCE(place.quantity, 0) + v_total_quantity,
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
      AND place.type IN ('paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo')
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
               WHERE place.id = v_allocation.source_silo_id AND place.type = 'godown_silos') THEN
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

  UPDATE public.cooker_holding_entries
  SET transferred_at = v_event_at
  WHERE id = v_holding.id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total_quantity,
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
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_allocation.quantity,
        activity_status = 'holding',
        loaded_at = v_event_at,
        loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_allocation.quantity),
        loading_process = COALESCE(v_batch_process, loading_process),
        loading_variety = COALESCE(v_batch_variety, loading_variety),
        drying_status = 'holding'
    WHERE id = v_allocation.target_silo_id
    RETURNING * INTO v_target_silo;

    IF v_target_silo.type = 'godown_silos' THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_allocation.target_silo_id, COALESCE(v_allocation.lot_number, '—'), v_allocation.quantity)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Movement record the Silos and Plant screens read: dried paddy arrived in this silo.
    INSERT INTO public.drying_events (
      dryer_id, paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      paddy_issued_for_production_id, process, variety, plant_batch_id, dried_plant_batch_id
    ) VALUES (
      v_dryer_id, NULL, v_allocation.target_silo_id, v_allocation.quantity, 'unloaded',
      v_event_at, v_event_at, v_source_issue_id, v_batch_process, v_batch_variety,
      v_plant_batch_id, v_batch.id
    );

    -- Into another dryer, a cooker or a boiler: it arrives as a load that machine can start.
    PERFORM public.receive_into_machine(
      v_allocation.target_silo_id, v_allocation.quantity, v_dryer_id, 'dried_plant_batch', v_batch.id, v_event_at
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
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_dest.quantity,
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
      v_dest.target_silo_id, v_dest.quantity, v_operation.cooker_id, 'cooked_plant_batch',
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
  SELECT destination.target_silo_id, destination.quantity, 'unloaded', v_event_at, v_event_at,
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
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo')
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
$function$;


-- ===== 30_sell_rice_from_any_storage.sql =====
-- Rice can be sold from wherever it is kept, and every sale records where it was loaded from.
ALTER TABLE public.mill_settings ADD COLUMN IF NOT EXISTS sell_unpolished_rice boolean NOT NULL DEFAULT false;

ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS source_place_id uuid REFERENCES public.storage_places(id) ON DELETE SET NULL;
ALTER TABLE public.sales ADD COLUMN IF NOT EXISTS source_place_name text;
CREATE INDEX IF NOT EXISTS idx_sales_source_place_id ON public.sales (source_place_id);

-- A lot of rice keeps whether it is finished (polished) or unpolished when it moves between silos.
ALTER TABLE public.drying_events ADD COLUMN IF NOT EXISTS rice_stage text;
ALTER TABLE public.drying_events ADD COLUMN IF NOT EXISTS sale_id uuid REFERENCES public.sales(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_drying_events_sale_id ON public.drying_events (sale_id);

CREATE OR REPLACE FUNCTION public.move_stock_between_storage(p_source_id uuid, p_destination_id uuid, p_lots jsonb, p_remarks text DEFAULT NULL::text)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_kinds text[] := ARRAY['paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo'];
  v_source public.storage_places;
  v_destination public.storage_places;
  v_source_qty numeric;
  v_lot jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_event_at timestamptz := now();
  v_event_id uuid;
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
  IF v_destination.capacity IS NOT NULL
     AND COALESCE(v_destination.quantity, 0) + v_total > v_destination.capacity + 0.0001 THEN
    RAISE EXCEPTION '% does not have enough room left', v_destination.name;
  END IF;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(p_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;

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

    IF v_destination.type = 'godown_silos' THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (p_destination_id, COALESCE(NULLIF(trim(COALESCE(v_lot->>'lot_number', '')), ''), '—'), v_qty)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;
  END LOOP;

  IF v_source.type = 'godown_silos' THEN
    PERFORM public.take_from_godown_lots(p_source_id, v_total);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - v_total),
      loading_process = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - v_total <= 0.0001 THEN NULL ELSE loading_variety END,
      remarks = COALESCE(NULLIF(trim(COALESCE(p_remarks, '')), ''), remarks)
  WHERE id = p_source_id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total,
      loaded_at = v_event_at
  WHERE id = p_destination_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES
  (p_source_id, 'unloaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid()),
  (p_destination_id, 'loaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid());

  RETURN v_total;
END;
$function$;

-- Sells rice out of a final rice silo, a rice silo or a godown silo. Each lot names how much
-- it gives; a lot still on its polishing record is taken from that record, every other lot
-- leaves a 'sold' movement so the silo's lots drop by the same amount.
CREATE OR REPLACE FUNCTION public.record_rice_sale(
  _sale_date date, _dispatch_type public.dispatch_type, _customer_id uuid, _party_id uuid,
  _agency_id uuid, _quantity_qtl numeric, _rate numeric, _total_amount numeric,
  _truck_number text, _notes text, _source_place_id uuid, _lots jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_source public.storage_places;
  v_source_qty numeric;
  v_total numeric := 0;
  v_allow_unpolished boolean;
  v_sale_id uuid;
  v_lot jsonb;
  v_qty numeric;
  v_destination_id uuid;
  v_available numeric;
  v_event_at timestamptz := now();
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can record a sale';
  END IF;
  IF COALESCE(_quantity_qtl, 0) <= 0 THEN
    RAISE EXCEPTION 'Quantity must be positive';
  END IF;
  IF jsonb_typeof(_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(_lots) = 0 THEN
    RAISE EXCEPTION 'Choose the rice to load';
  END IF;

  SELECT * INTO v_source FROM public.storage_places WHERE id = _source_place_id FOR UPDATE;
  IF v_source.id IS NULL OR v_source.type NOT IN ('final_rice_silo', 'rice_silo', 'godown_silos') THEN
    RAISE EXCEPTION 'Rice can be sold from a final rice silo, a rice silo or a godown silo';
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(_lots) AS lot
    WHERE COALESCE(lot->>'rice_stage', '') NOT IN ('finished', 'unpolished')
  ) THEN
    RAISE EXCEPTION 'Only rice can be sold from %', v_source.name;
  END IF;
  SELECT COALESCE(sell_unpolished_rice, false) INTO v_allow_unpolished
  FROM public.mill_settings WHERE id = 1;
  IF NOT COALESCE(v_allow_unpolished, false) AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(_lots) AS lot WHERE lot->>'rice_stage' = 'unpolished'
  ) THEN
    RAISE EXCEPTION 'Selling unpolished rice is turned off in Settings';
  END IF;

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total
  FROM jsonb_array_elements(_lots) AS lot;
  IF abs(v_total - _quantity_qtl) > 0.0005 THEN
    RAISE EXCEPTION 'Selected rice (%) does not equal the sale quantity (%)', v_total, _quantity_qtl;
  END IF;

  v_source_qty := COALESCE(v_source.quantity, (
    SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = _source_place_id
  ), 0);
  IF _quantity_qtl > v_source_qty + 0.0001 THEN
    RAISE EXCEPTION 'Only % is left in %', v_source_qty, v_source.name;
  END IF;

  INSERT INTO public.sales (
    sale_date, dispatch_type, customer_id, party_id, agency_id, product, quantity_qtl,
    rate, total_amount, truck_number, notes, source_place_id, source_place_name, created_by
  ) VALUES (
    _sale_date, _dispatch_type, _customer_id, _party_id, _agency_id, 'rice', _quantity_qtl,
    COALESCE(_rate, 0), COALESCE(_total_amount, 0), _truck_number, _notes,
    _source_place_id, v_source.name, auth.uid()
  )
  RETURNING id INTO v_sale_id;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'Each lot quantity must be positive';
    END IF;
    v_destination_id := NULLIF(v_lot->>'destination_id', '')::uuid;

    IF v_destination_id IS NOT NULL AND v_source.type = 'final_rice_silo' THEN
      SELECT remaining_qty_qtl INTO v_available
      FROM public.polishing_batch_destinations
      WHERE id = v_destination_id AND final_rice_silo_id = _source_place_id
      FOR UPDATE;
      IF NOT FOUND OR v_available + 0.0001 < v_qty THEN
        RAISE EXCEPTION 'That much of this batch is no longer in %', v_source.name;
      END IF;
      UPDATE public.polishing_batch_destinations
      SET remaining_qty_qtl = GREATEST(0, remaining_qty_qtl - v_qty)
      WHERE id = v_destination_id;
    ELSE
      INSERT INTO public.drying_events(
        paddy_silo_id, qty, status, created_at, unloaded_at, process, variety, rice_stage, sale_id
      ) VALUES (
        _source_place_id, v_qty, 'sold', v_event_at, v_event_at,
        NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
        v_lot->>'rice_stage', v_sale_id
      );
    END IF;
  END LOOP;

  IF v_source.type = 'godown_silos' THEN
    PERFORM public.take_from_godown_lots(_source_place_id, _quantity_qtl);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - _quantity_qtl),
      loading_process = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_variety END
  WHERE id = _source_place_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, event_at, metadata, created_by
  ) VALUES (
    _source_place_id, 'unloaded', 'storage_transfer', v_sale_id, _quantity_qtl, 'qtl',
    _source_place_id, v_event_at, jsonb_build_object('sale_id', v_sale_id, 'sold', true), auth.uid()
  );

  RETURN v_sale_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.record_rice_sale(date, public.dispatch_type, uuid, uuid, uuid, numeric, numeric, numeric, text, text, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_rice_sale(date, public.dispatch_type, uuid, uuid, uuid, numeric, numeric, numeric, text, text, uuid, jsonb) TO authenticated, service_role;


-- ===== 31_issue_to_production_kinds.sql =====
-- Issue to Production can load into the kinds of container picked in Settings.
ALTER TABLE public.mill_settings
  ADD COLUMN IF NOT EXISTS issue_to_production_kinds text[] NOT NULL DEFAULT ARRAY['paddy_silo'];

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
  IF v_type IS DISTINCT FROM 'paddy_silo' AND COALESCE(v_qty_qtl, 0) > 0 THEN
    INSERT INTO public.drying_events(
      unload_silo_id, qty, status, created_at, unloaded_at, process, variety,
      paddy_issued_for_production_id
    ) VALUES (
      silo_id, v_qty_qtl, 'unloaded', now(), now(),
      NULLIF(trim(COALESCE(v_process, '')), ''), NULLIF(trim(COALESCE(v_variety, '')), ''),
      v_issue_id
    );
    IF v_type = 'godown_silos' THEN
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
      EXIT WHEN v_assigned_qtl >= COALESCE(v_qty_qtl, 0);
      UPDATE public.production_runs pr
      SET paddy_silo_id = silo_id
      WHERE pr.id = v_run.id;
      v_assigned_qtl := v_assigned_qtl + COALESCE(v_run.paddy_used_qtl, 0);
    END LOOP;
  END IF;
END;
$function$;


-- ===== 32_pick_sales_and_issue_places.sql =====
-- The places Sales may load from and Issue to Production may load into are picked in
-- Settings like the allowed destinations: one row each in transfer_destination_rules
-- (source_type 'sales' and 'issue_to_production'), kinds in destination_types and the
-- units taken out one by one in excluded_ids.
INSERT INTO public.transfer_destination_rules (source_type, destination_types, excluded_ids)
SELECT 'issue_to_production', settings.issue_to_production_kinds, '{}'
FROM public.mill_settings AS settings
WHERE settings.id = 1 AND settings.issue_to_production_kinds <> ARRAY['paddy_silo']
ON CONFLICT (source_type) DO NOTHING;

COMMENT ON COLUMN public.mill_settings.issue_to_production_kinds IS
  'DEPRECATED: replaced by the issue_to_production row in transfer_destination_rules';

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
    IF v_type = 'godown_silos' THEN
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
      EXIT WHEN v_assigned_qtl >= COALESCE(v_qty_qtl, 0);
      UPDATE public.production_runs pr
      SET paddy_silo_id = silo_id
      WHERE pr.id = v_run.id;
      v_assigned_qtl := v_assigned_qtl + COALESCE(v_run.paddy_used_qtl, 0);
    END LOOP;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_rice_sale(
  _sale_date date, _dispatch_type public.dispatch_type, _customer_id uuid, _party_id uuid,
  _agency_id uuid, _quantity_qtl numeric, _rate numeric, _total_amount numeric,
  _truck_number text, _notes text, _source_place_id uuid, _lots jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_source public.storage_places;
  v_source_qty numeric;
  v_total numeric := 0;
  v_allow_unpolished boolean;
  v_sale_id uuid;
  v_lot jsonb;
  v_qty numeric;
  v_destination_id uuid;
  v_available numeric;
  v_event_at timestamptz := now();
  v_kinds text[];
  v_excluded uuid[];
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can record a sale';
  END IF;
  IF COALESCE(_quantity_qtl, 0) <= 0 THEN
    RAISE EXCEPTION 'Quantity must be positive';
  END IF;
  IF jsonb_typeof(_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(_lots) = 0 THEN
    RAISE EXCEPTION 'Choose the rice to load';
  END IF;

  SELECT * INTO v_source FROM public.storage_places WHERE id = _source_place_id FOR UPDATE;
  IF v_source.id IS NULL
     OR v_source.type NOT IN ('paddy_silo', 'mill_paddy_silo', 'godown_silos', 'rice_silo', 'final_rice_silo') THEN
    RAISE EXCEPTION 'Rice can only be sold out of a silo';
  END IF;

  -- The places Sales may load from are picked in Settings; with nothing saved it is the
  -- final rice silos, rice silos and godown silos.
  SELECT rule.destination_types, rule.excluded_ids INTO v_kinds, v_excluded
  FROM public.transfer_destination_rules AS rule
  WHERE rule.source_type = 'sales';
  IF NOT FOUND THEN
    v_kinds := ARRAY['final_rice_silo', 'rice_silo', 'godown_silos'];
    v_excluded := '{}';
  END IF;
  IF NOT (v_source.type = ANY (COALESCE(v_kinds, '{}')))
     OR v_source.id = ANY (COALESCE(v_excluded, '{}')) THEN
    RAISE EXCEPTION 'Settings does not allow sales from %', v_source.name;
  END IF;

  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(_lots) AS lot
    WHERE COALESCE(lot->>'rice_stage', '') NOT IN ('finished', 'unpolished')
  ) THEN
    RAISE EXCEPTION 'Only rice can be sold from %', v_source.name;
  END IF;
  SELECT COALESCE(sell_unpolished_rice, false) INTO v_allow_unpolished
  FROM public.mill_settings WHERE id = 1;
  IF NOT COALESCE(v_allow_unpolished, false) AND EXISTS (
    SELECT 1 FROM jsonb_array_elements(_lots) AS lot WHERE lot->>'rice_stage' = 'unpolished'
  ) THEN
    RAISE EXCEPTION 'Selling unpolished rice is turned off in Settings';
  END IF;

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total
  FROM jsonb_array_elements(_lots) AS lot;
  IF abs(v_total - _quantity_qtl) > 0.0005 THEN
    RAISE EXCEPTION 'Selected rice (%) does not equal the sale quantity (%)', v_total, _quantity_qtl;
  END IF;

  v_source_qty := COALESCE(v_source.quantity, (
    SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = _source_place_id
  ), 0);
  IF _quantity_qtl > v_source_qty + 0.0001 THEN
    RAISE EXCEPTION 'Only % is left in %', v_source_qty, v_source.name;
  END IF;

  INSERT INTO public.sales (
    sale_date, dispatch_type, customer_id, party_id, agency_id, product, quantity_qtl,
    rate, total_amount, truck_number, notes, source_place_id, source_place_name, created_by
  ) VALUES (
    _sale_date, _dispatch_type, _customer_id, _party_id, _agency_id, 'rice', _quantity_qtl,
    COALESCE(_rate, 0), COALESCE(_total_amount, 0), _truck_number, _notes,
    _source_place_id, v_source.name, auth.uid()
  )
  RETURNING id INTO v_sale_id;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'Each lot quantity must be positive';
    END IF;
    v_destination_id := NULLIF(v_lot->>'destination_id', '')::uuid;

    IF v_destination_id IS NOT NULL AND v_source.type = 'final_rice_silo' THEN
      SELECT remaining_qty_qtl INTO v_available
      FROM public.polishing_batch_destinations
      WHERE id = v_destination_id AND final_rice_silo_id = _source_place_id
      FOR UPDATE;
      IF NOT FOUND OR v_available + 0.0001 < v_qty THEN
        RAISE EXCEPTION 'That much of this batch is no longer in %', v_source.name;
      END IF;
      UPDATE public.polishing_batch_destinations
      SET remaining_qty_qtl = GREATEST(0, remaining_qty_qtl - v_qty)
      WHERE id = v_destination_id;
    ELSE
      INSERT INTO public.drying_events(
        paddy_silo_id, qty, status, created_at, unloaded_at, process, variety, rice_stage, sale_id
      ) VALUES (
        _source_place_id, v_qty, 'sold', v_event_at, v_event_at,
        NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
        v_lot->>'rice_stage', v_sale_id
      );
    END IF;
  END LOOP;

  IF v_source.type = 'godown_silos' THEN
    PERFORM public.take_from_godown_lots(_source_place_id, _quantity_qtl);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - _quantity_qtl),
      loading_process = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_variety END
  WHERE id = _source_place_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, event_at, metadata, created_by
  ) VALUES (
    _source_place_id, 'unloaded', 'storage_transfer', v_sale_id, _quantity_qtl, 'qtl',
    _source_place_id, v_event_at, jsonb_build_object('sale_id', v_sale_id, 'sold', true), auth.uid()
  );

  RETURN v_sale_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.record_rice_sale(date, public.dispatch_type, uuid, uuid, uuid, numeric, numeric, numeric, text, text, uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_rice_sale(date, public.dispatch_type, uuid, uuid, uuid, numeric, numeric, numeric, text, text, uuid, jsonb) TO authenticated, service_role;


-- ===== 33_godowns_and_sales_from_any_place.sql =====
-- A plain Godown is a storage place like a godown silo: grain can move into and out of it,
-- and be sold from it. Sales may load from any kind of place Settings allows, machines
-- included, and whatever is kept there can be sold (the unpolished rice switch is retired).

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

  UPDATE public.dryer_holding_entries
  SET transferred_at = v_event_at
  WHERE id = v_holding.id;

  UPDATE public.storage_places AS place
  SET quantity = COALESCE(place.quantity, 0) + v_total_quantity,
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

  UPDATE public.cooker_holding_entries
  SET transferred_at = v_event_at
  WHERE id = v_holding.id;

  UPDATE public.storage_places
  SET quantity = COALESCE(quantity, 0) + v_total_quantity,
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
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_allocation.quantity,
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
      VALUES (v_allocation.target_silo_id, COALESCE(v_allocation.lot_number, '—'), v_allocation.quantity)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Movement record the Silos and Plant screens read: dried paddy arrived in this silo.
    INSERT INTO public.drying_events (
      dryer_id, paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      paddy_issued_for_production_id, process, variety, plant_batch_id, dried_plant_batch_id
    ) VALUES (
      v_dryer_id, NULL, v_allocation.target_silo_id, v_allocation.quantity, 'unloaded',
      v_event_at, v_event_at, v_source_issue_id, v_batch_process, v_batch_variety,
      v_plant_batch_id, v_batch.id
    );

    -- Into another dryer, a cooker or a boiler: it arrives as a load that machine can start.
    PERFORM public.receive_into_machine(
      v_allocation.target_silo_id, v_allocation.quantity, v_dryer_id, 'dried_plant_batch', v_batch.id, v_event_at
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
$function$;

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
BEGIN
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

  PERFORM 1
  FROM public.storage_places
  WHERE id = p_equipment_id
    AND (type = v_place_type OR (v_equipment_type = 'cooker' AND type IN ('cooker', 'boiler')))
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
      AND type IN ('paddy_silo', 'mill_paddy_silo', 'godown', 'godown_silos', 'rice_silo', 'final_rice_silo')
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
      v_source.quantity, 'qtl', v_source.source_silo_id, p_equipment_id, v_event_at,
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
    v_total_quantity, 'qtl',
    CASE WHEN array_length(v_source_ids, 1) = 1 THEN v_source_ids[1] ELSE NULL END,
    p_equipment_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('plant_batch_id', v_plant_batch_id, 'holding_entry_id', v_holding_id,
      'process', v_process, 'variety', v_variety, 'lifecycle_version', 'clean_v1')),
    auth.uid(), v_plant_batch_id
  );

  RETURN v_plant_batch_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.move_stock_between_storage(p_source_id uuid, p_destination_id uuid, p_lots jsonb, p_remarks text DEFAULT NULL::text)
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
  IF v_destination.capacity IS NOT NULL
     AND COALESCE(v_destination.quantity, 0) + v_total > v_destination.capacity + 0.0001 THEN
    RAISE EXCEPTION '% does not have enough room left', v_destination.name;
  END IF;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(p_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;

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

    IF v_destination.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (p_destination_id, COALESCE(NULLIF(trim(COALESCE(v_lot->>'lot_number', '')), ''), '—'), v_qty)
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
  SET quantity = COALESCE(quantity, 0) + v_total,
      loaded_at = v_event_at
  WHERE id = p_destination_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES
  (p_source_id, 'unloaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid()),
  (p_destination_id, 'loaded', 'storage_transfer', v_event_id, v_total, 'qtl',
    p_source_id, p_destination_id, v_event_at,
    jsonb_strip_nulls(jsonb_build_object('remarks', NULLIF(trim(COALESCE(p_remarks, '')), ''))), auth.uid());

  RETURN v_total;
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
$function$;

CREATE OR REPLACE FUNCTION public.complete_silo_loading(silo_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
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
$function$;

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
      EXIT WHEN v_assigned_qtl >= COALESCE(v_qty_qtl, 0);
      UPDATE public.production_runs pr
      SET paddy_silo_id = silo_id
      WHERE pr.id = v_run.id;
      v_assigned_qtl := v_assigned_qtl + COALESCE(v_run.paddy_used_qtl, 0);
    END LOOP;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_rice_sale(_sale_date date, _dispatch_type dispatch_type, _customer_id uuid, _party_id uuid, _agency_id uuid, _quantity_qtl numeric, _rate numeric, _total_amount numeric, _truck_number text, _notes text, _source_place_id uuid, _lots jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_source public.storage_places;
  v_source_qty numeric;
  v_total numeric := 0;
  v_sale_id uuid;
  v_lot jsonb;
  v_qty numeric;
  v_destination_id uuid;
  v_available numeric;
  v_event_at timestamptz := now();
  v_kinds text[];
  v_excluded uuid[];
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can record a sale';
  END IF;
  IF COALESCE(_quantity_qtl, 0) <= 0 THEN
    RAISE EXCEPTION 'Quantity must be positive';
  END IF;
  IF jsonb_typeof(_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(_lots) = 0 THEN
    RAISE EXCEPTION 'Choose the rice to load';
  END IF;

  SELECT * INTO v_source FROM public.storage_places WHERE id = _source_place_id FOR UPDATE;
  IF v_source.id IS NULL
     OR v_source.type NOT IN ('godown', 'paddy_silo', 'mill_paddy_silo', 'godown_silos', 'dryer', 'cooker', 'boiler', 'rice_silo', 'final_rice_silo') THEN
    RAISE EXCEPTION 'A sale cannot be loaded from this place';
  END IF;

  -- The places Sales may load from are picked in Settings; with nothing saved it is the
  -- final rice silos, rice silos and godown silos.
  SELECT rule.destination_types, rule.excluded_ids INTO v_kinds, v_excluded
  FROM public.transfer_destination_rules AS rule
  WHERE rule.source_type = 'sales';
  IF NOT FOUND THEN
    v_kinds := ARRAY['final_rice_silo', 'rice_silo', 'godown_silos'];
    v_excluded := '{}';
  END IF;
  IF NOT (v_source.type = ANY (COALESCE(v_kinds, '{}')))
     OR v_source.id = ANY (COALESCE(v_excluded, '{}')) THEN
    RAISE EXCEPTION 'Settings does not allow sales from %', v_source.name;
  END IF;

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total
  FROM jsonb_array_elements(_lots) AS lot;
  IF abs(v_total - _quantity_qtl) > 0.0005 THEN
    RAISE EXCEPTION 'Selected rice (%) does not equal the sale quantity (%)', v_total, _quantity_qtl;
  END IF;

  v_source_qty := COALESCE(v_source.quantity, (
    SELECT SUM(lot.quantity_qtl) FROM public.godown_lot_inventory AS lot WHERE lot.godown_id = _source_place_id
  ), 0);
  IF _quantity_qtl > v_source_qty + 0.0001 THEN
    RAISE EXCEPTION 'Only % is left in %', v_source_qty, v_source.name;
  END IF;

  INSERT INTO public.sales (
    sale_date, dispatch_type, customer_id, party_id, agency_id, product, quantity_qtl,
    rate, total_amount, truck_number, notes, source_place_id, source_place_name, created_by
  ) VALUES (
    _sale_date, _dispatch_type, _customer_id, _party_id, _agency_id, 'rice', _quantity_qtl,
    COALESCE(_rate, 0), COALESCE(_total_amount, 0), _truck_number, _notes,
    _source_place_id, v_source.name, auth.uid()
  )
  RETURNING id INTO v_sale_id;

  FOR v_lot IN SELECT value FROM jsonb_array_elements(_lots)
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    IF v_qty <= 0 THEN
      RAISE EXCEPTION 'Each lot quantity must be positive';
    END IF;
    v_destination_id := NULLIF(v_lot->>'destination_id', '')::uuid;

    IF v_destination_id IS NOT NULL AND v_source.type = 'final_rice_silo' THEN
      SELECT remaining_qty_qtl INTO v_available
      FROM public.polishing_batch_destinations
      WHERE id = v_destination_id AND final_rice_silo_id = _source_place_id
      FOR UPDATE;
      IF NOT FOUND OR v_available + 0.0001 < v_qty THEN
        RAISE EXCEPTION 'That much of this batch is no longer in %', v_source.name;
      END IF;
      UPDATE public.polishing_batch_destinations
      SET remaining_qty_qtl = GREATEST(0, remaining_qty_qtl - v_qty)
      WHERE id = v_destination_id;
    ELSE
      INSERT INTO public.drying_events(
        paddy_silo_id, qty, status, created_at, unloaded_at, process, variety, rice_stage, sale_id
      ) VALUES (
        _source_place_id, v_qty, 'sold', v_event_at, v_event_at,
        NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
        NULLIF(trim(COALESCE(v_lot->>'rice_stage', '')), ''), v_sale_id
      );
    END IF;
  END LOOP;

  IF v_source.type IN ('godown', 'godown_silos') THEN
    PERFORM public.take_from_godown_lots(_source_place_id, _quantity_qtl);
  END IF;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, v_source_qty - _quantity_qtl),
      loading_process = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_process END,
      loading_variety = CASE WHEN v_source_qty - _quantity_qtl <= 0.0001 THEN NULL ELSE loading_variety END
  WHERE id = _source_place_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, event_at, metadata, created_by
  ) VALUES (
    _source_place_id, 'unloaded', 'storage_transfer', v_sale_id, _quantity_qtl, 'qtl',
    _source_place_id, v_event_at, jsonb_build_object('sale_id', v_sale_id, 'sold', true), auth.uid()
  );

  RETURN v_sale_id;
END;
$function$;

COMMENT ON COLUMN public.mill_settings.sell_unpolished_rice IS 'DEPRECATED: whatever is kept in a place Settings allows can be sold';


-- ===== 34_issue_split_across_machines.sql =====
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


-- ===== 35_mill_batches.sql =====
-- One issue from a Mill paddy silo to the mill is one Mill Batch (MB1, MB2, ...), whatever
-- paddy batches and processes went into it. Where the milled rice is stored is chosen when
-- it comes out of the mill, in one place or several. The MB name travels with the stock as
-- its stored batch name (drying_events.issued_group_key), so a place can hold several MBs.

CREATE SEQUENCE IF NOT EXISTS public.mill_batch_seq;

ALTER TABLE public.mill_transfers ADD COLUMN IF NOT EXISTS mb_number integer;
CREATE UNIQUE INDEX IF NOT EXISTS mill_transfers_mb_number_key
  ON public.mill_transfers (mb_number) WHERE mb_number IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS mill_transfers_batch_number_key
  ON public.mill_transfers (batch_number);

-- Every lot of paddy that went into a Mill Batch, for its reports.
CREATE TABLE public.mill_batch_sources (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  mill_transfer_id uuid NOT NULL REFERENCES public.mill_transfers(id) ON DELETE CASCADE,
  quantity numeric NOT NULL CHECK (quantity > 0),
  batch_name text,
  variety text,
  process text,
  process_done text,
  lot_number text,
  paddy_batch_id uuid REFERENCES public.paddy_batches(id) ON DELETE SET NULL,
  paddy_issued_for_production_id uuid REFERENCES public.paddy_issued_for_production(id) ON DELETE SET NULL,
  plant_batch_id uuid REFERENCES public.plant_batches(id) ON DELETE SET NULL,
  dried_plant_batch_id uuid REFERENCES public.dried_plant_batches(id) ON DELETE SET NULL,
  cooked_plant_batch_id uuid REFERENCES public.cooked_plant_batches(id) ON DELETE SET NULL,
  source_event_id uuid REFERENCES public.drying_events(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX mill_batch_sources_mill_transfer_id_idx ON public.mill_batch_sources (mill_transfer_id);
CREATE INDEX mill_batch_sources_paddy_batch_id_idx ON public.mill_batch_sources (paddy_batch_id);
CREATE INDEX mill_batch_sources_issue_id_idx ON public.mill_batch_sources (paddy_issued_for_production_id);
CREATE INDEX mill_batch_sources_plant_batch_id_idx ON public.mill_batch_sources (plant_batch_id);
CREATE INDEX mill_batch_sources_dried_id_idx ON public.mill_batch_sources (dried_plant_batch_id);
CREATE INDEX mill_batch_sources_cooked_id_idx ON public.mill_batch_sources (cooked_plant_batch_id);
CREATE INDEX mill_batch_sources_source_event_id_idx ON public.mill_batch_sources (source_event_id);
GRANT SELECT ON public.mill_batch_sources TO authenticated;
GRANT ALL ON public.mill_batch_sources TO service_role;
ALTER TABLE public.mill_batch_sources ENABLE ROW LEVEL SECURITY;
CREATE POLICY mill_batch_sources_staff_read ON public.mill_batch_sources
  FOR SELECT TO authenticated USING ((SELECT public.is_staff((SELECT auth.uid()))));

-- Where the rice of a Mill Batch was stored when it came out of the mill.
CREATE TABLE public.mill_batch_destinations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  mill_transfer_id uuid NOT NULL REFERENCES public.mill_transfers(id) ON DELETE CASCADE,
  storage_place_id uuid NOT NULL REFERENCES public.storage_places(id) ON DELETE RESTRICT,
  quantity numeric NOT NULL CHECK (quantity > 0),
  arrival_event_id uuid REFERENCES public.drying_events(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX mill_batch_destinations_mill_transfer_id_idx ON public.mill_batch_destinations (mill_transfer_id);
CREATE INDEX mill_batch_destinations_storage_place_id_idx ON public.mill_batch_destinations (storage_place_id);
CREATE INDEX mill_batch_destinations_arrival_event_id_idx ON public.mill_batch_destinations (arrival_event_id);
GRANT SELECT ON public.mill_batch_destinations TO authenticated;
GRANT ALL ON public.mill_batch_destinations TO service_role;
ALTER TABLE public.mill_batch_destinations ENABLE ROW LEVEL SECURITY;
CREATE POLICY mill_batch_destinations_staff_read ON public.mill_batch_destinations
  FOR SELECT TO authenticated USING ((SELECT public.is_staff((SELECT auth.uid()))));

-- Issue to mill: the lots taken out of one Mill paddy silo become one Mill Batch.
CREATE OR REPLACE FUNCTION public.issue_mill_batch(p_source_silo_id uuid, p_lots jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_silo public.storage_places;
  v_lot jsonb;
  v_qty numeric;
  v_total numeric := 0;
  v_number integer;
  v_name text;
  v_transfer_id uuid := gen_random_uuid();
  v_event_at timestamptz := now();
  v_event_id uuid;
  v_first_event_id uuid;
  v_issue_id uuid;
  v_paddy_batch_id uuid;
  v_main_issue_id uuid;
  v_main_paddy_batch_id uuid;
  v_plant_batch_id uuid;
  v_cooked_batch_id uuid;
  v_process text;
  v_variety text;
  v_sources jsonb := '[]'::jsonb;
BEGIN
  IF NOT public.is_staff(auth.uid()) THEN
    RAISE EXCEPTION 'Only mill staff can issue to the mill';
  END IF;
  IF jsonb_typeof(p_lots) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lots) = 0 THEN
    RAISE EXCEPTION 'Nothing to issue to the mill';
  END IF;
  SELECT * INTO v_silo FROM public.storage_places WHERE id = p_source_silo_id FOR UPDATE;
  IF v_silo.id IS NULL OR v_silo.type <> 'mill_paddy_silo' THEN
    RAISE EXCEPTION 'Issue to the mill from a Mill paddy silo';
  END IF;
  PERFORM public.assert_storage_locations_available(ARRAY[p_source_silo_id]);

  SELECT COALESCE(SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)), 0)
  INTO v_total FROM jsonb_array_elements(p_lots) AS lot;
  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;
  IF v_total > COALESCE(v_silo.quantity, 0) + 0.0001 THEN
    RAISE EXCEPTION 'Only % is in % to issue', COALESCE(v_silo.quantity, 0), v_silo.name;
  END IF;

  v_number := nextval('public.mill_batch_seq');
  v_name := 'MB' || v_number;

  FOR v_lot IN
    SELECT lot FROM jsonb_array_elements(p_lots) AS lot
    ORDER BY COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0) DESC
  LOOP
    v_qty := COALESCE(NULLIF(v_lot->>'quantity', '')::numeric, 0);
    CONTINUE WHEN v_qty <= 0;
    v_plant_batch_id := (SELECT batch.id FROM public.plant_batches AS batch
      WHERE batch.id = NULLIF(v_lot->>'plant_batch_id', '')::uuid);
    v_cooked_batch_id := (SELECT batch.id FROM public.cooked_plant_batches AS batch
      WHERE batch.id = NULLIF(v_lot->>'cooked_plant_batch_id', '')::uuid);
    -- The paddy batch a lot came from: its own issue, else what its plant or cooking batch records.
    v_issue_id := (SELECT issue.id FROM public.paddy_issued_for_production AS issue
      WHERE issue.id = NULLIF(v_lot->>'paddy_issued_for_production_id', '')::uuid);
    IF v_issue_id IS NULL AND v_plant_batch_id IS NOT NULL THEN
      SELECT allocation.source_issue_id INTO v_issue_id
      FROM public.plant_batch_source_allocations AS allocation
      WHERE allocation.plant_batch_id = v_plant_batch_id AND allocation.source_issue_id IS NOT NULL
      ORDER BY allocation.quantity DESC LIMIT 1;
      v_issue_id := COALESCE(v_issue_id, (SELECT issue.id FROM public.plant_batches AS batch
        JOIN public.paddy_issued_for_production AS issue ON issue.id = batch.originating_issue_id
        WHERE batch.id = v_plant_batch_id));
    END IF;
    v_paddy_batch_id := COALESCE(
      (SELECT issue.batch_id FROM public.paddy_issued_for_production AS issue WHERE issue.id = v_issue_id),
      (SELECT paddy.id FROM public.plant_batches AS batch
        JOIN public.paddy_batches AS paddy ON paddy.id = batch.paddy_batch_id WHERE batch.id = v_plant_batch_id),
      (SELECT paddy.id FROM public.cooked_plant_batches AS batch
        JOIN public.paddy_batches AS paddy ON paddy.id = batch.paddy_batch_id WHERE batch.id = v_cooked_batch_id),
      (SELECT paddy.id FROM public.cooked_plant_batch_sources AS source
        JOIN public.paddy_batches AS paddy ON paddy.id = source.paddy_batch_id
        WHERE source.cooked_plant_batch_id = v_cooked_batch_id ORDER BY source.quantity DESC LIMIT 1)
    );
    IF v_main_paddy_batch_id IS NULL AND v_paddy_batch_id IS NOT NULL THEN
      v_main_paddy_batch_id := v_paddy_batch_id;
      v_main_issue_id := COALESCE(v_issue_id, (SELECT issue.id FROM public.paddy_issued_for_production AS issue
        WHERE issue.batch_id = v_paddy_batch_id ORDER BY issue.created_at DESC LIMIT 1));
    END IF;

    -- Left the silo for the mill.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id
    ) VALUES (
      p_source_silo_id, NULL, v_qty, 'unloaded', v_event_at, v_event_at,
      NULLIF(trim(COALESCE(v_lot->>'process', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'variety', '')), ''),
      NULLIF(trim(COALESCE(v_lot->>'process_done', '')), ''),
      v_name,
      v_plant_batch_id,
      (SELECT batch.id FROM public.dried_plant_batches AS batch WHERE batch.id = NULLIF(v_lot->>'dried_plant_batch_id', '')::uuid),
      v_cooked_batch_id,
      v_issue_id
    ) RETURNING id INTO v_event_id;
    v_first_event_id := COALESCE(v_first_event_id, v_event_id);
    v_sources := v_sources || jsonb_build_object(
      'event_id', v_event_id,
      'paddy_batch_id', v_paddy_batch_id,
      'batch_name', trim(COALESCE(v_lot->>'batch_name', '')),
      'lot_number', trim(COALESCE(v_lot->>'lot_number', ''))
    );
  END LOOP;

  IF v_main_issue_id IS NULL OR v_main_paddy_batch_id IS NULL THEN
    RAISE EXCEPTION 'Cannot issue to the mill because the paddy batch this grain came from is not recorded';
  END IF;

  -- A batch of several processes or varieties names them all, the largest first.
  SELECT string_agg(part.value, ', ' ORDER BY part.quantity DESC, part.value) INTO v_process
  FROM (
    SELECT public.mill_process_token(lot->>'process') AS value,
           SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)) AS quantity
    FROM jsonb_array_elements(p_lots) AS lot
    WHERE public.mill_process_token(lot->>'process') <> ''
    GROUP BY 1
  ) AS part;
  SELECT string_agg(part.value, ', ' ORDER BY part.quantity DESC, part.value) INTO v_variety
  FROM (
    SELECT trim(lot->>'variety') AS value,
           SUM(COALESCE(NULLIF(lot->>'quantity', '')::numeric, 0)) AS quantity
    FROM jsonb_array_elements(p_lots) AS lot
    WHERE trim(COALESCE(lot->>'variety', '')) <> ''
    GROUP BY 1
  ) AS part;

  INSERT INTO public.mill_transfers(
    id, mb_number, source_silo_id, source_event_id, paddy_batch_id, paddy_issued_for_production_id,
    batch_number, quantity, variety, process, issued_at
  ) VALUES (
    v_transfer_id, v_number, p_source_silo_id, v_first_event_id, v_main_paddy_batch_id, v_main_issue_id,
    v_name, v_total,
    COALESCE(v_variety, '—'),
    COALESCE(v_process, 'raw rice'),
    v_event_at
  );

  INSERT INTO public.mill_batch_sources(
    mill_transfer_id, quantity, batch_name, variety, process, process_done, lot_number,
    paddy_batch_id, paddy_issued_for_production_id, plant_batch_id, dried_plant_batch_id,
    cooked_plant_batch_id, source_event_id, created_at
  )
  SELECT v_transfer_id, event.qty, NULLIF(source->>'batch_name', ''), event.variety, event.process,
         event.process_done, NULLIF(source->>'lot_number', ''),
         NULLIF(source->>'paddy_batch_id', '')::uuid,
         event.paddy_issued_for_production_id, event.plant_batch_id, event.dried_plant_batch_id,
         event.cooked_plant_batch_id, event.id, v_event_at
  FROM jsonb_array_elements(v_sources) AS source
  JOIN public.drying_events AS event ON event.id = (source->>'event_id')::uuid;

  UPDATE public.storage_places
  SET quantity = GREATEST(0, COALESCE(quantity, 0) - v_total),
      activity_status = 'unloading',
      unloading_qty = v_total
  WHERE id = p_source_silo_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by
  ) VALUES (
    p_source_silo_id, 'unloading_started', 'issue_to_mill', v_transfer_id, v_total, 'qtl',
    p_source_silo_id, NULL, v_event_at,
    jsonb_build_object('destination_name', 'To Mill', 'batch_name', v_name), auth.uid()
  );
  RETURN v_transfer_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.issue_mill_batch(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_mill_batch(uuid, jsonb) TO authenticated, service_role;

-- Out of the mill: the rice of one Mill Batch is stored in the places chosen now.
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

    -- Arrived from the mill; the MB name is the stored batch name and stays with the stock.
    INSERT INTO public.drying_events(
      paddy_silo_id, unload_silo_id, qty, status, created_at, unloaded_at,
      process, variety, process_done, issued_group_key,
      plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id,
      rice_stage
    ) VALUES (
      NULL, v_place.id, v_qty, 'unloaded', v_event_at, v_event_at,
      v_transfer.process, NULLIF(v_transfer.variety, '—'), v_main.process_done, v_transfer.batch_number,
      v_main.plant_batch_id, v_main.dried_plant_batch_id, v_main.cooked_plant_batch_id,
      v_transfer.paddy_issued_for_production_id, 'unpolished'
    ) RETURNING id INTO v_event_id;

    IF v_place.type IN ('godown', 'godown_silos') THEN
      INSERT INTO public.godown_lot_inventory (godown_id, lot_number, quantity_qtl)
      VALUES (v_place.id, v_transfer.batch_number, v_qty)
      ON CONFLICT (godown_id, lot_number) DO UPDATE
      SET quantity_qtl = godown_lot_inventory.quantity_qtl + EXCLUDED.quantity_qtl,
          updated_at = v_event_at;
    END IF;

    -- Into a dryer, cooker or boiler it arrives as a load that machine can start.
    IF v_place.type IN ('dryer', 'cooker', 'boiler') THEN
      PERFORM public.receive_into_machine(
        v_place.id, v_qty, v_transfer.source_silo_id,
        CASE WHEN v_main.cooked_plant_batch_id IS NOT NULL THEN 'cooked_plant_batch'
             WHEN v_main.dried_plant_batch_id IS NOT NULL THEN 'dried_plant_batch'
             ELSE 'paddy_batch' END,
        COALESCE(v_main.cooked_plant_batch_id, v_main.dried_plant_batch_id, v_transfer.paddy_batch_id),
        v_event_at
      );
    END IF;

    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) + v_qty, loaded_at = v_event_at
    WHERE id = v_place.id;

    INSERT INTO public.mill_batch_destinations(mill_transfer_id, storage_place_id, quantity, arrival_event_id, created_at)
    VALUES (p_mill_transfer_id, v_place.id, v_qty, v_event_id, v_event_at);

    INSERT INTO public.storage_activity_events(
      physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
      source_place_id, destination_place_id, event_at, metadata, created_by
    ) VALUES (
      v_place.id, 'loaded', 'issue_to_mill', p_mill_transfer_id, v_qty, 'qtl',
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
$function$;
REVOKE ALL ON FUNCTION public.complete_mill_batch(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_mill_batch(uuid, jsonb) TO authenticated, service_role;

COMMENT ON FUNCTION public.issue_to_mill(uuid, uuid) IS 'DEPRECATED: replaced by issue_mill_batch';
COMMENT ON FUNCTION public.complete_mill_transfer(uuid) IS 'DEPRECATED: replaced by complete_mill_batch';

-- A process stored on a Mill Batch source counts as in use.
CREATE OR REPLACE FUNCTION public.mill_process_usage()
 RETURNS TABLE(process_key text, record_count bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  WITH stored AS (
    SELECT process AS v FROM public.paddy_batches
    UNION ALL SELECT process FROM public.paddy_issued_for_production
    UNION ALL SELECT process FROM public.plant_batches
    UNION ALL SELECT process FROM public.dried_plant_batches
    UNION ALL SELECT process FROM public.cooked_plant_batches
    UNION ALL SELECT process FROM public.cooker_plant_batches
    UNION ALL SELECT process FROM public.cooker_operations
    UNION ALL SELECT source_process FROM public.cooker_operations
    UNION ALL SELECT process FROM public.drying_events
    UNION ALL SELECT process FROM public.mill_transfers
    UNION ALL SELECT process FROM public.mill_batch_sources
    UNION ALL SELECT process FROM public.polishing_runs
    UNION ALL SELECT process FROM public.production_runs
    UNION ALL SELECT process FROM public.rice_batches
    UNION ALL SELECT loading_process FROM public.storage_places
  ),
  tokens AS (
    SELECT public.mill_process_token(part) AS token
    FROM stored, LATERAL regexp_split_to_table(stored.v, ',') AS part
    WHERE stored.v IS NOT NULL AND trim(part) <> ''
  ),
  counted AS (
    SELECT token, replace(token, ' ', '') AS compact, count(*) AS n FROM tokens GROUP BY token
  )
  SELECT p.process_key,
         COALESCE((
           SELECT sum(c.n) FROM counted AS c
           WHERE c.compact IN (
             SELECT replace(public.mill_process_token(x), ' ', '')
             FROM unnest(ARRAY[p.process_key, p.name] || p.aliases) AS x)
         ), 0)::bigint
  FROM public.mill_processes AS p;
$function$;

