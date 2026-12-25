
-- ===== 02_access_and_seed.sql =====
-- Access rules, starting rows and platform hooks for the imported Mill Operations database.

-- 1. Starting rows the app expects to exist.
INSERT INTO public.inventory (product, quantity_qtl, updated_at) VALUES ('paddy', 0.000, now()) ON CONFLICT DO NOTHING;
INSERT INTO public.inventory (product, quantity_qtl, updated_at) VALUES ('rice', 0.000, now()) ON CONFLICT DO NOTHING;
INSERT INTO public.inventory (product, quantity_qtl, updated_at) VALUES ('bran', 0.000, now()) ON CONFLICT DO NOTHING;
INSERT INTO public.inventory (product, quantity_qtl, updated_at) VALUES ('broken_rice', 0.000, now()) ON CONFLICT DO NOTHING;
INSERT INTO public.inventory (product, quantity_qtl, updated_at) VALUES ('husk', 0.000, now()) ON CONFLICT DO NOTHING;
INSERT INTO public.mill_settings (id, opening_balances_set, opening_cash, opening_bank, set_at, updated_at) VALUES (1, false, 0.00, 0.00, NULL, now()) ON CONFLICT DO NOTHING;

-- 2. Tables that had no row-level protection at all.
ALTER TABLE public.holdings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.holding_movements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.godown_lots ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dryer_source_allocations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.paddy_issued_for_production_delete_actions ENABLE ROW LEVEL SECURITY;
CREATE POLICY holdings_auth_all ON public.holdings FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY holding_movements_auth_all ON public.holding_movements FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY godown_lots_auth_all ON public.godown_lots FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY dryer_source_allocations_auth_all ON public.dryer_source_allocations FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY paddy_issue_delete_actions_auth_all ON public.paddy_issued_for_production_delete_actions FOR ALL TO authenticated USING (true) WITH CHECK (true);

-- 3. Tables that were protected but had no rule letting signed-in staff use them.
CREATE POLICY parties_auth_all ON public.parties FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY loans_auth_all ON public.loans FOR ALL TO authenticated USING (true) WITH CHECK (true);
CREATE POLICY input_batch_timeline_auth_all ON public.input_batch_timeline FOR ALL TO authenticated USING (true) WITH CHECK (true);

-- 4. Rules that were open to visitors who are not signed in: signed-in staff only.
ALTER POLICY issued_paddy_create ON public.paddy_issued_for_production TO authenticated;
ALTER POLICY issued_paddy_delete ON public.paddy_issued_for_production TO authenticated;
ALTER POLICY issued_paddy_read ON public.paddy_issued_for_production TO authenticated;
ALTER POLICY issued_paddy_update ON public.paddy_issued_for_production TO authenticated;
ALTER POLICY pending_issue_activity_authenticated_access ON public.pending_issue_activity_states TO authenticated;
ALTER POLICY polishing_batch_destinations_read_all ON public.polishing_batch_destinations TO authenticated;
ALTER POLICY polishing_batch_destinations_write_all ON public.polishing_batch_destinations TO authenticated;
ALTER POLICY polishing_batch_polishers_read_all ON public.polishing_batch_polishers TO authenticated;
ALTER POLICY polishing_batch_polishers_write_all ON public.polishing_batch_polishers TO authenticated;
ALTER POLICY polishing_batches_read_all ON public.polishing_batches TO authenticated;
ALTER POLICY polishing_batches_write_all ON public.polishing_batches TO authenticated;
ALTER POLICY polishing_runs_read_all ON public.polishing_runs TO authenticated;
ALTER POLICY polishing_runs_write_all ON public.polishing_runs TO authenticated;
ALTER POLICY rice_sales_read_all ON public.rice_sales TO authenticated;
ALTER POLICY rice_sales_write_all ON public.rice_sales TO authenticated;
ALTER POLICY audit_log_select_policy ON public.transaction_audit_log TO authenticated;

-- 5. Views must apply the caller's access rules.
ALTER VIEW public.cash_movements SET (security_invoker = on);
ALTER VIEW public.dryer_transfer_events SET (security_invoker = on);

-- 6. New accounts never pick their own role: only the very first account becomes
--    the owner; every other role is granted by the owner from the Users page.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE uc INT; uname TEXT;
BEGIN
  uname := NEW.raw_user_meta_data->>'username';
  INSERT INTO public.profiles (id, username, full_name, email)
    VALUES (NEW.id, uname, NEW.raw_user_meta_data->>'full_name', NEW.email)
    ON CONFLICT DO NOTHING;
  SELECT COUNT(*) INTO uc FROM public.profiles;
  IF uc = 1 THEN
    INSERT INTO public.user_roles (user_id, role) VALUES (NEW.id, 'owner') ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END; $$;



-- 7. Who may reach the data at all: signed-in staff and the server, never anonymous visitors.
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon, PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon, PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM anon, PUBLIC;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO authenticated;
GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO authenticated, service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO authenticated, service_role;
-- Server-only tables.
REVOKE ALL ON public.push_alarm_deliveries FROM authenticated;
REVOKE INSERT, UPDATE, DELETE ON public.transaction_audit_log FROM authenticated;

-- 8. Photo and payment-proof files: signed-in staff only.
DROP POLICY IF EXISTS godown_photos_auth_read ON storage.objects;
DROP POLICY IF EXISTS godown_photos_auth_insert ON storage.objects;
DROP POLICY IF EXISTS godown_photos_auth_update ON storage.objects;
DROP POLICY IF EXISTS godown_photos_auth_delete ON storage.objects;
CREATE POLICY godown_photos_auth_read ON storage.objects FOR SELECT TO authenticated USING (bucket_id = 'godown-photos');
CREATE POLICY godown_photos_auth_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'godown-photos');
CREATE POLICY godown_photos_auth_update ON storage.objects FOR UPDATE TO authenticated USING (bucket_id = 'godown-photos');
CREATE POLICY godown_photos_auth_delete ON storage.objects FOR DELETE TO authenticated USING (bucket_id = 'godown-photos');
CREATE POLICY payment_proofs_auth_read ON storage.objects FOR SELECT TO authenticated USING (bucket_id = 'payment-proofs');
CREATE POLICY payment_proofs_auth_insert ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'payment-proofs');
CREATE POLICY payment_proofs_auth_update ON storage.objects FOR UPDATE TO authenticated USING (bucket_id = 'payment-proofs');

-- 9. Live updates of silo, dryer and cooker status.
ALTER PUBLICATION supabase_realtime ADD TABLE public.storage_places;


-- ===== 03_hardening.sql =====
-- Hardening and speed-ups for the imported Mill Operations database.

-- 1. Functions run with a fixed lookup path.
ALTER FUNCTION public.complete_silo_loading(silo_id uuid) SET search_path = public;
ALTER FUNCTION public.consume_from_holdings(loc_id uuid, req_qty numeric, dest_id uuid, op_id uuid, op_name text) SET search_path = public;
ALTER FUNCTION public.generate_polish_batch_number() SET search_path = public;
ALTER FUNCTION public.get_batch_remaining(batch_id uuid) SET search_path = public;
ALTER FUNCTION public.get_next_input_batch_name() SET search_path = public;
ALTER FUNCTION public.record_batch_analysis(p_drying_session_id text, p_stage text, p_broken numeric, p_rice numeric, p_discolour_grain numeric, p_moisture numeric) SET search_path = public;
ALTER FUNCTION public.record_silo_loading_start(silo_id uuid, issue_id uuid, qty_qtl numeric, batti_id uuid, process_text text, variety_text text) SET search_path = public;
ALTER FUNCTION public.set_storage_place_lifecycle_timestamps() SET search_path = public;
ALTER FUNCTION public.touch_updated_at() SET search_path = public;
ALTER FUNCTION public.tr_log_production_run_added() SET search_path = public;

-- 2. Trigger functions run automatically on data changes and are never called directly.
REVOKE EXECUTE ON FUNCTION public.batch_add_inv() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.batch_update_inv() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.coll_apply() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.copy_cooker_batch_source_lineage() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.create_cooker_plant_batch_for_operation() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.create_govt_obligation_for_batch() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_cooker_destination_metadata() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_direct_dryer_unload_locations() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.guard_intake_storage_locations() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.handle_new_user() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.link_cooked_batch_to_cooker_plant_batch() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.link_dryer_unload_event_to_dried_batch() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.lock_active_unload_destination() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.lock_cooker_operation_source() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.lock_cooker_unload_destination() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.persist_dryer_direct_sources() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.prepare_cooker_operation_lineage() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.prepare_cooker_source_allocation() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.prepare_dryer_source_allocation() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.proc_outstanding() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.prod_apply() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.prod_update_apply() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.record_cooker_process_cycle() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.record_dryer_process_cycle() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.record_intake_process_activity() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.record_issue_to_production_activity_event() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sales_apply() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.set_dryer_run_plant_batch_id() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.set_plant_batch_id() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.set_storage_place_lifecycle_timestamps() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sp_apply() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_active_unload_storage_lock() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_completed_dryer_unload_metadata() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_allocation_lineage() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_issue_destination_activity() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_issue_source_activity() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_operation_plant_batch() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_operation_storage_lock() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_plant_batch_quantities() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_plant_batch_status() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_source_plant_batch() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_cooker_unload_storage_lock() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_dryer_allocation_lineage() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_dryer_unload_silo_metadata() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_drying_event_storage_lock() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_process_cycle_history_end() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.touch_updated_at() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_batch() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_collection() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_expense() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_intake() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_loan() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_party() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_proc() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_prod() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_prod_update() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_audit_sale() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.tr_log_production_run_added() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.trg_reconcile_dryer_after_dried_batch_change() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.update_dried_batch_remaining_quantity() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.update_issued_used_qty() FROM authenticated;
REVOKE EXECUTE ON FUNCTION public.write_completed_dryer_transfer_activity_events() FROM authenticated;

-- 3. Indexes on linking columns, so lookups and deletes stay fast as data grows.
CREATE INDEX IF NOT EXISTS idx_analysis_records_created_by ON public.analysis_records (created_by);
CREATE INDEX IF NOT EXISTS idx_analysis_records_updated_by ON public.analysis_records (updated_by);
CREATE INDEX IF NOT EXISTS idx_collections_created_by ON public.collections (created_by);
CREATE INDEX IF NOT EXISTS idx_collections_customer_id ON public.collections (customer_id);
CREATE INDEX IF NOT EXISTS idx_cooked_plant_batch_sources_dried_plant_batch_id ON public.cooked_plant_batch_sources (dried_plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooked_plant_batch_sources_paddy_batch_id ON public.cooked_plant_batch_sources (paddy_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooked_plant_batch_sources_plant_batch_id ON public.cooked_plant_batch_sources (plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooked_plant_batch_sources_source_paddy_silo_id ON public.cooked_plant_batch_sources (source_paddy_silo_id);
CREATE INDEX IF NOT EXISTS idx_cooked_plant_batches_cooker_plant_batch_id ON public.cooked_plant_batches (cooker_plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooked_plant_batches_paddy_batch_id ON public.cooked_plant_batches (paddy_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooker_analysis_records_created_by ON public.cooker_analysis_records (created_by);
CREATE INDEX IF NOT EXISTS idx_cooker_holding_entries_plant_batch_id ON public.cooker_holding_entries (plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooker_operation_sources_paddy_issued_for_production_id ON public.cooker_operation_sources (paddy_issued_for_production_id);
CREATE INDEX IF NOT EXISTS idx_cooker_operations_paddy_issued_for_production_id ON public.cooker_operations (paddy_issued_for_production_id);
CREATE INDEX IF NOT EXISTS idx_cooker_operations_plant_batch_id ON public.cooker_operations (plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooker_unload_batches_cooked_plant_batch_id ON public.cooker_unload_batches (cooked_plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_cooker_unload_batches_cooker_id ON public.cooker_unload_batches (cooker_id);
CREATE INDEX IF NOT EXISTS idx_cooker_unload_destinations_target_silo_id ON public.cooker_unload_destinations (target_silo_id);
CREATE INDEX IF NOT EXISTS idx_dryer_holding_entries_plant_batch_id ON public.dryer_holding_entries (plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_drying_events_dryer_id ON public.drying_events (dryer_id);
CREATE INDEX IF NOT EXISTS idx_drying_events_paddy_issued_for_production_id ON public.drying_events (paddy_issued_for_production_id);
CREATE INDEX IF NOT EXISTS idx_drying_events_paddy_silo_id ON public.drying_events (paddy_silo_id);
CREATE INDEX IF NOT EXISTS idx_drying_events_unload_silo_id ON public.drying_events (unload_silo_id);
CREATE INDEX IF NOT EXISTS idx_expenses_created_by ON public.expenses (created_by);
CREATE INDEX IF NOT EXISTS idx_godown_lots_batch_id ON public.godown_lots (batch_id);
CREATE INDEX IF NOT EXISTS idx_godown_lots_source_event_id ON public.godown_lots (source_event_id);
CREATE INDEX IF NOT EXISTS idx_godown_lots_storage_place_id ON public.godown_lots (storage_place_id);
CREATE INDEX IF NOT EXISTS idx_govt_obligations_agency_id ON public.govt_obligations (agency_id);
CREATE INDEX IF NOT EXISTS idx_govt_obligations_batch_id ON public.govt_obligations (batch_id);
CREATE INDEX IF NOT EXISTS idx_input_batch_timeline_actor_id ON public.input_batch_timeline (actor_id);
CREATE INDEX IF NOT EXISTS idx_interest_calculations_created_by ON public.interest_calculations (created_by);
CREATE INDEX IF NOT EXISTS idx_loans_created_by ON public.loans (created_by);
CREATE INDEX IF NOT EXISTS idx_loans_party_id ON public.loans (party_id);
CREATE INDEX IF NOT EXISTS idx_mill_analysis_records_created_by ON public.mill_analysis_records (created_by);
CREATE INDEX IF NOT EXISTS idx_mill_transfers_paddy_batch_id ON public.mill_transfers (paddy_batch_id);
CREATE INDEX IF NOT EXISTS idx_mill_transfers_paddy_issued_for_production_id ON public.mill_transfers (paddy_issued_for_production_id);
CREATE INDEX IF NOT EXISTS idx_mill_transfers_source_event_id ON public.mill_transfers (source_event_id);
CREATE INDEX IF NOT EXISTS idx_paddy_batches_govt_agency_id ON public.paddy_batches (govt_agency_id);
CREATE INDEX IF NOT EXISTS idx_paddy_intakes_batch_id ON public.paddy_intakes (batch_id);
CREATE INDEX IF NOT EXISTS idx_paddy_intakes_created_by ON public.paddy_intakes (created_by);
CREATE INDEX IF NOT EXISTS idx_paddy_intakes_truck_owner_party_id ON public.paddy_intakes (truck_owner_party_id);
CREATE INDEX IF NOT EXISTS idx_paddy_issued_for_production_delete_actions_deleted_by ON public.paddy_issued_for_production_delete_actions (deleted_by);
CREATE INDEX IF NOT EXISTS idx_paddy_issued_for_production_delete_actions_paddy_issued_for ON public.paddy_issued_for_production_delete_actions (paddy_issued_for_production_id);
CREATE INDEX IF NOT EXISTS idx_paddy_issued_for_production_deleted_by ON public.paddy_issued_for_production (deleted_by);
CREATE INDEX IF NOT EXISTS idx_paddy_issued_for_production_issued_by ON public.paddy_issued_for_production (issued_by);
CREATE INDEX IF NOT EXISTS idx_paddy_production_issues_created_by ON public.paddy_production_issues (created_by);
CREATE INDEX IF NOT EXISTS idx_parties_updated_by ON public.parties (updated_by);
CREATE INDEX IF NOT EXISTS idx_plant_batch_source_allocations_source_issue_id ON public.plant_batch_source_allocations (source_issue_id);
CREATE INDEX IF NOT EXISTS idx_plant_batches_paddy_batch_id ON public.plant_batches (paddy_batch_id);
CREATE INDEX IF NOT EXISTS idx_polishing_batches_completed_by ON public.polishing_batches (completed_by);
CREATE INDEX IF NOT EXISTS idx_procurements_batch_id ON public.procurements (batch_id);
CREATE INDEX IF NOT EXISTS idx_procurements_created_by ON public.procurements (created_by);
CREATE INDEX IF NOT EXISTS idx_procurements_supplier_id ON public.procurements (supplier_id);
CREATE INDEX IF NOT EXISTS idx_production_runs_batch_id ON public.production_runs (batch_id);
CREATE INDEX IF NOT EXISTS idx_production_runs_batti_id ON public.production_runs (batti_id);
CREATE INDEX IF NOT EXISTS idx_production_runs_created_by ON public.production_runs (created_by);
CREATE INDEX IF NOT EXISTS idx_production_runs_paddy_issued_for_production_id ON public.production_runs (paddy_issued_for_production_id);
CREATE INDEX IF NOT EXISTS idx_production_runs_paddy_silo_id ON public.production_runs (paddy_silo_id);
CREATE INDEX IF NOT EXISTS idx_production_runs_rice_silo_id ON public.production_runs (rice_silo_id);
CREATE INDEX IF NOT EXISTS idx_rice_batches_current_silo_id ON public.rice_batches (current_silo_id);
CREATE INDEX IF NOT EXISTS idx_rice_batches_source_mill_batch_id ON public.rice_batches (source_mill_batch_id);
CREATE INDEX IF NOT EXISTS idx_rice_batches_source_production_run_id ON public.rice_batches (source_production_run_id);
CREATE INDEX IF NOT EXISTS idx_rice_batches_source_rice_batch_id ON public.rice_batches (source_rice_batch_id);
CREATE INDEX IF NOT EXISTS idx_sales_agency_id ON public.sales (agency_id);
CREATE INDEX IF NOT EXISTS idx_sales_created_by ON public.sales (created_by);
CREATE INDEX IF NOT EXISTS idx_sales_customer_id ON public.sales (customer_id);
CREATE INDEX IF NOT EXISTS idx_storage_activity_events_plant_batch_id ON public.storage_activity_events (plant_batch_id);
CREATE INDEX IF NOT EXISTS idx_supplier_payments_created_by ON public.supplier_payments (created_by);
CREATE INDEX IF NOT EXISTS idx_supplier_payments_supplier_id ON public.supplier_payments (supplier_id);


-- ===== rebuilt/01_before_plant.sql =====
-- Pieces the app uses that the repository's SQL files do not define, rebuilt from the
-- app's code and its type list. Applied before the plant files, which call them.

-- Staff: an account the Owner gave a role.
CREATE OR REPLACE FUNCTION public.is_staff(_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT EXISTS (SELECT 1 FROM public.user_roles AS r WHERE r.user_id = _user_id)
$$;
REVOKE ALL ON FUNCTION public.is_staff(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_staff(uuid) TO authenticated, service_role;

-- The sign-in page asks whether the mill already has an Owner; it answers yes or no only.
CREATE OR REPLACE FUNCTION public.owner_exists()
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT EXISTS (SELECT 1 FROM public.user_roles AS r WHERE r.role = 'owner')
$$;
REVOKE ALL ON FUNCTION public.owner_exists() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.owner_exists() TO anon, authenticated, service_role;

-- "Half-Boiled", "half_boiled" and " half  boiled " are the same text.
CREATE OR REPLACE FUNCTION public.mill_process_token(p_value text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path TO 'public'
AS $$
  SELECT regexp_replace(lower(btrim(COALESCE(p_value, ''))), '[\s\-_]+', ' ', 'g')
$$;
REVOKE ALL ON FUNCTION public.mill_process_token(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mill_process_token(text) TO authenticated, service_role;

ALTER TABLE public.dryer_holding_entries ADD COLUMN IF NOT EXISTS transferred_at timestamptz;

-- Alert and time-check switches in Settings.
ALTER TABLE public.mill_settings
  ADD COLUMN IF NOT EXISTS alert_variety_mismatch boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS alert_process_mismatch boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS alert_process_done_mismatch boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS alert_route_departure boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS first_dry_matters boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS time_check_dry boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS time_check_boil boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS time_check_steam boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS time_tolerance_dry_min integer NOT NULL DEFAULT 15,
  ADD COLUMN IF NOT EXISTS time_tolerance_boil_min integer NOT NULL DEFAULT 15,
  ADD COLUMN IF NOT EXISTS time_tolerance_steam_min integer NOT NULL DEFAULT 15;

-- The mill's paddy processes, edited in Settings.
CREATE TABLE public.mill_processes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  process_key text NOT NULL UNIQUE,
  name text NOT NULL,
  sort_order integer NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,
  needs_cooking boolean NOT NULL DEFAULT false,
  aliases text[] NOT NULL DEFAULT '{}',
  route jsonb NOT NULL DEFAULT '[]'::jsonb,
  route_times jsonb NOT NULL DEFAULT '[]'::jsonb,
  first_dry_optional boolean NOT NULL DEFAULT false,
  updated_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.mill_processes TO authenticated;
GRANT ALL ON public.mill_processes TO service_role;
ALTER TABLE public.mill_processes ENABLE ROW LEVEL SECURITY;
CREATE POLICY mill_processes_staff_all ON public.mill_processes FOR ALL TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))))
  WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));

-- Which containers grain may move into from each kind of container.
CREATE TABLE public.transfer_destination_rules (
  source_type text PRIMARY KEY,
  destination_types text[] NOT NULL DEFAULT '{}',
  excluded_ids uuid[] NOT NULL DEFAULT '{}',
  updated_by uuid DEFAULT auth.uid(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.transfer_destination_rules TO authenticated;
GRANT ALL ON public.transfer_destination_rules TO service_role;
ALTER TABLE public.transfer_destination_rules ENABLE ROW LEVEL SECURITY;
CREATE POLICY transfer_destination_rules_staff_all ON public.transfer_destination_rules FOR ALL TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))))
  WITH CHECK ((SELECT public.is_staff((SELECT auth.uid()))));

-- A movement someone went ahead with despite a mismatch warning.
CREATE TABLE public.grain_mismatch_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_by uuid NOT NULL,
  created_by_name text NOT NULL DEFAULT '',
  movement text NOT NULL,
  destination_place_id uuid REFERENCES public.storage_places(id) ON DELETE SET NULL,
  destination_name text NOT NULL,
  kinds text[] NOT NULL DEFAULT '{}',
  inside text[] NOT NULL DEFAULT '{}',
  incoming text[] NOT NULL DEFAULT '{}',
  notified boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX grain_mismatch_events_created_at_idx ON public.grain_mismatch_events (created_at DESC);
CREATE INDEX grain_mismatch_events_destination_place_id_idx ON public.grain_mismatch_events (destination_place_id);
GRANT SELECT, INSERT ON public.grain_mismatch_events TO authenticated;
GRANT ALL ON public.grain_mismatch_events TO service_role;
ALTER TABLE public.grain_mismatch_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY grain_mismatch_events_staff_read ON public.grain_mismatch_events FOR SELECT TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))));
CREATE POLICY grain_mismatch_events_staff_add ON public.grain_mismatch_events FOR INSERT TO authenticated
  WITH CHECK (created_by = (SELECT auth.uid()) AND (SELECT public.is_staff((SELECT auth.uid()))));

-- A batch sent off its planned route, with its route warnings turned off.
CREATE TABLE public.route_departure_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  created_by uuid NOT NULL,
  created_by_name text NOT NULL DEFAULT '',
  batch_ids uuid[] NOT NULL DEFAULT '{}',
  next_step text NOT NULL,
  notices text[] NOT NULL DEFAULT '{}',
  muted boolean NOT NULL DEFAULT true,
  notified boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX route_departure_events_created_at_idx ON public.route_departure_events (created_at DESC);
CREATE INDEX route_departure_events_batch_ids_idx ON public.route_departure_events USING gin (batch_ids);
GRANT SELECT, INSERT ON public.route_departure_events TO authenticated;
GRANT ALL ON public.route_departure_events TO service_role;
ALTER TABLE public.route_departure_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY route_departure_events_staff_read ON public.route_departure_events FOR SELECT TO authenticated
  USING ((SELECT public.is_staff((SELECT auth.uid()))));
CREATE POLICY route_departure_events_staff_add ON public.route_departure_events FOR INSERT TO authenticated
  WITH CHECK (created_by = (SELECT auth.uid()) AND (SELECT public.is_staff((SELECT auth.uid()))));

-- Rows set aside by the server; nobody reaches it from the app.
CREATE TABLE public.uploaded_rows_archive (
  archive_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source_table text NOT NULL,
  row_data jsonb NOT NULL,
  archived_at timestamptz NOT NULL DEFAULT now()
);
GRANT ALL ON public.uploaded_rows_archive TO service_role;
ALTER TABLE public.uploaded_rows_archive ENABLE ROW LEVEL SECURITY;


-- ===== plant_all.sql =====
ALTER TABLE public.dryer_holding_entries ADD COLUMN IF NOT EXISTS transferred_at timestamptz;
-- ===== plant/01_dryer_lifecycle.sql
-- Plant: one consistent dryer lifecycle (issue -> transfer -> start/stop -> unload to silo)
-- that carries process, variety and process times with the paddy.

ALTER TABLE public.plant_batches
  ADD COLUMN IF NOT EXISTS process text,
  ADD COLUMN IF NOT EXISTS variety text;
ALTER TABLE public.dried_plant_batches
  ADD COLUMN IF NOT EXISTS process text,
  ADD COLUMN IF NOT EXISTS variety text;

-- ---------------------------------------------------------------------------
-- Shared helpers
-- ---------------------------------------------------------------------------

-- Process and variety of whatever batch a source allocation points at.
CREATE OR REPLACE FUNCTION public.resolve_source_batch_metadata(p_batch_id uuid, p_issue_id uuid DEFAULT NULL)
RETURNS TABLE(process text, variety text)
LANGUAGE plpgsql
STABLE
SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_process text;
  v_variety text;
BEGIN
  IF p_batch_id IS NOT NULL THEN
    SELECT NULLIF(lower(trim(b.process)), ''), NULLIF(trim(b.variety), '')
    INTO v_process, v_variety
    FROM public.paddy_batches AS b WHERE b.id = p_batch_id;
    IF FOUND THEN
      IF v_process IS NULL THEN
        SELECT NULLIF(lower(trim(i.process)), '') INTO v_process
        FROM public.paddy_issued_for_production AS i
        WHERE (i.id = p_issue_id OR i.batch_id = p_batch_id)
          AND COALESCE(i.is_deleted, false) = false
          AND NULLIF(trim(i.process), '') IS NOT NULL
        ORDER BY (i.id IS NOT DISTINCT FROM p_issue_id) DESC, i.issued_at DESC NULLS LAST
        LIMIT 1;
      END IF;
      RETURN QUERY SELECT v_process, v_variety;
      RETURN;
    END IF;

    SELECT NULLIF(lower(trim(pb.process)), ''), NULLIF(trim(pb.variety), '')
    INTO v_process, v_variety
    FROM public.plant_batches AS pb WHERE pb.id = p_batch_id;
    IF FOUND THEN RETURN QUERY SELECT v_process, v_variety; RETURN; END IF;

    SELECT NULLIF(lower(trim(d.process)), ''), NULLIF(trim(d.variety), '')
    INTO v_process, v_variety
    FROM public.dried_plant_batches AS d WHERE d.id = p_batch_id;
    IF FOUND THEN RETURN QUERY SELECT v_process, v_variety; RETURN; END IF;

    SELECT NULLIF(lower(trim(c.process)), ''), NULLIF(NULLIF(NULLIF(trim(c.variety), ''), 'Unknown'), 'Mixed')
    INTO v_process, v_variety
    FROM public.cooked_plant_batches AS c WHERE c.id = p_batch_id;
    IF FOUND THEN RETURN QUERY SELECT v_process, v_variety; RETURN; END IF;

    SELECT NULLIF(lower(trim(c.process)), ''), NULLIF(NULLIF(NULLIF(trim(c.variety), ''), 'Unknown'), 'Mixed')
    INTO v_process, v_variety
    FROM public.cooker_plant_batches AS c WHERE c.id = p_batch_id;
    IF FOUND THEN RETURN QUERY SELECT v_process, v_variety; RETURN; END IF;
  END IF;

  IF p_issue_id IS NOT NULL THEN
    SELECT NULLIF(lower(trim(i.process)), ''), NULLIF(trim(b.variety), '')
    INTO v_process, v_variety
    FROM public.paddy_issued_for_production AS i
    LEFT JOIN public.paddy_batches AS b ON b.id = i.batch_id
    WHERE i.id = p_issue_id;
  END IF;
  RETURN QUERY SELECT v_process, v_variety;
END;
$function$;

-- Keep each plant batch labelled with the process and variety of what went into it.
CREATE OR REPLACE FUNCTION public.sync_plant_batch_metadata()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_process text;
  v_variety text;
BEGIN
  SELECT string_agg(DISTINCT src.process, ', '), string_agg(DISTINCT src.variety, ', ')
  INTO v_process, v_variety
  FROM (
    SELECT
      COALESCE(meta.process, NULLIF(lower(trim(silo.loading_process)), '')) AS process,
      COALESCE(meta.variety, NULLIF(trim(silo.loading_variety), '')) AS variety
    FROM public.plant_batch_source_allocations AS allocation
    LEFT JOIN public.storage_places AS silo ON silo.id = allocation.source_silo_id
    LEFT JOIN LATERAL public.resolve_source_batch_metadata(
      allocation.source_batch_id, allocation.source_issue_id
    ) AS meta ON true
    WHERE allocation.plant_batch_id = NEW.plant_batch_id
  ) AS src;

  UPDATE public.plant_batches
  SET process = COALESCE(v_process, process),
      variety = COALESCE(v_variety, variety),
      updated_at = now()
  WHERE id = NEW.plant_batch_id;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_sync_plant_batch_metadata ON public.plant_batch_source_allocations;
CREATE TRIGGER trg_sync_plant_batch_metadata
AFTER INSERT ON public.plant_batch_source_allocations
FOR EACH ROW EXECUTE FUNCTION public.sync_plant_batch_metadata();

-- Total drying, boiling and steaming time a batch has been through, following where it came from.
CREATE OR REPLACE FUNCTION public.batch_process_seconds(p_batch_id uuid, p_depth integer DEFAULT 0)
RETURNS TABLE(dry_seconds bigint, boil_seconds bigint, steam_seconds bigint)
LANGUAGE plpgsql
STABLE
SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_dry bigint := 0;
  v_boil bigint := 0;
  v_steam bigint := 0;
  v_child_dry bigint := 0;
  v_child_boil bigint := 0;
  v_child_steam bigint := 0;
  v_child record;
  v_source uuid;
  v_sources uuid[] := ARRAY[]::uuid[];
  v_operation uuid;
BEGIN
  IF p_batch_id IS NULL OR p_depth > 8 THEN
    RETURN QUERY SELECT 0::bigint, 0::bigint, 0::bigint;
    RETURN;
  END IF;

  IF EXISTS (SELECT 1 FROM public.dried_plant_batches AS d WHERE d.id = p_batch_id) THEN
    SELECT COALESCE(SUM(EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at))), 0)::bigint
    INTO v_dry
    FROM public.dryer_runs AS r
    WHERE r.dried_plant_batch_id = p_batch_id AND r.started_at IS NOT NULL;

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
      SELECT
        COALESCE(SUM(EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at)))
          FILTER (WHERE r.process_done = 'boiled'), 0)::bigint,
        COALESCE(SUM(EXTRACT(EPOCH FROM (COALESCE(r.ended_at, now()) - r.started_at)))
          FILTER (WHERE r.process_done IS DISTINCT FROM 'boiled'), 0)::bigint
      INTO v_boil, v_steam
      FROM public.cooker_runs AS r
      WHERE r.cooker_operation_id = v_operation AND r.started_at IS NOT NULL;

      SELECT COALESCE(array_agg(DISTINCT COALESCE(s.plant_batch_id, s.dried_plant_batch_id)), ARRAY[]::uuid[])
      INTO v_sources
      FROM public.cooker_operation_sources AS s
      WHERE s.cooker_operation_id = v_operation
        AND COALESCE(s.plant_batch_id, s.dried_plant_batch_id) IS NOT NULL;
    END IF;
  END IF;

  FOREACH v_source IN ARRAY v_sources
  LOOP
    CONTINUE WHEN v_source IS NULL OR v_source = p_batch_id;
    SELECT t.dry_seconds, t.boil_seconds, t.steam_seconds INTO v_child
    FROM public.batch_process_seconds(v_source, p_depth + 1) AS t;
    -- Sources that were merged ran side by side, so the longest one counts.
    v_child_dry := GREATEST(v_child_dry, COALESCE(v_child.dry_seconds, 0));
    v_child_boil := GREATEST(v_child_boil, COALESCE(v_child.boil_seconds, 0));
    v_child_steam := GREATEST(v_child_steam, COALESCE(v_child.steam_seconds, 0));
  END LOOP;

  RETURN QUERY SELECT v_dry + v_child_dry, v_boil + v_child_boil, v_steam + v_child_steam;
END;
$function$;

CREATE OR REPLACE FUNCTION public.format_process_done(p_batch_id uuid, p_done text DEFAULT NULL)
RETURNS text
LANGUAGE sql
STABLE
SET search_path TO 'public'
AS $function$
  SELECT
    CASE WHEN NULLIF(trim(COALESCE(p_done, '')), '') IS NOT NULL
      THEN 'Done-' || initcap(trim(p_done)) || ' • ' ELSE '' END
    || 'Dry-' || to_char((t.dry_seconds || ' seconds')::interval, 'HH24:MI:SS')
    || ' • Boil-' || to_char((t.boil_seconds || ' seconds')::interval, 'HH24:MI:SS')
    || ' • Steam-' || to_char((t.steam_seconds || ' seconds')::interval, 'HH24:MI:SS')
  FROM public.batch_process_seconds(p_batch_id) AS t;
$function$;

CREATE OR REPLACE FUNCTION public.dryer_holding_metadata(p_dryer_id uuid, p_include_holding_id uuid DEFAULT NULL::uuid)
RETURNS TABLE(process text, variety text)
LANGUAGE sql
STABLE
SET search_path TO 'public'
AS $function$
  SELECT string_agg(DISTINCT NULLIF(trim(pb.process), ''), ', '),
         string_agg(DISTINCT NULLIF(trim(pb.variety), ''), ', ')
  FROM public.dryer_holding_entries AS holding
  JOIN public.plant_batches AS pb ON pb.id = holding.plant_batch_id
  WHERE holding.dryer_id = p_dryer_id
    AND holding.status = 'open'
    AND (holding.transferred_at IS NOT NULL OR holding.id = p_include_holding_id);
$function$;

-- A dryer holds what is left of its dried batches plus anything transferred in and not yet started.
CREATE OR REPLACE FUNCTION public.reconcile_dryer_storage_quantity(p_dryer_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE public.storage_places
  SET quantity = COALESCE((
        SELECT SUM(GREATEST(0, COALESCE(dpb.remaining_quantity, dpb.total_quantity - COALESCE(dpb.unloaded_quantity, 0))))
        FROM public.dried_plant_batches dpb
        WHERE dpb.dryer_id = p_dryer_id
      ), 0) + COALESCE((
        SELECT SUM(holding.quantity)
        FROM public.dryer_holding_entries AS holding
        WHERE holding.dryer_id = p_dryer_id
          AND holding.status = 'open'
          AND holding.transferred_at IS NOT NULL
      ), 0)
  WHERE id = p_dryer_id;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Transfer complete: silo -> dryer
-- ---------------------------------------------------------------------------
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
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) - v_allocation.quantity,
        activity_status = 'holding'
    WHERE id = v_allocation.source_silo_id;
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
      activity_status = CASE WHEN place.dryer_operating_status = 'running' THEN place.activity_status ELSE 'holding' END,
      drying_status = 'holding',
      loaded_at = v_event_at,
      loading_process = COALESCE(meta.process, place.loading_process),
      loading_variety = COALESCE(meta.variety, place.loading_variety)
  FROM (SELECT m.process, m.variety FROM public.dryer_holding_metadata(v_holding.dryer_id, v_holding.id) AS m) AS meta
  WHERE place.id = v_holding.dryer_id;

  RETURN true;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Start / stop
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.start_dryer_load(p_dryer_id uuid, p_target_duration_seconds integer DEFAULT NULL::integer)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_run_id uuid;
  v_event_at timestamptz := now();
  v_holding_ids uuid[];
  v_holding_quantity numeric := 0;
  v_batch public.dried_plant_batches;
  v_batch_id uuid;
  v_batch_number integer;
  v_run_number integer;
  v_plant_batch_id uuid;
  v_process text;
  v_variety text;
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

  PERFORM 1 FROM public.storage_places WHERE id = p_dryer_id AND type = 'dryer' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dryer not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.active_unload_batches AS unload
    WHERE unload.dryer_id = p_dryer_id AND unload.status = 'transfer_pending'
  ) THEN
    RAISE EXCEPTION 'Complete the pending unload from this Dryer before starting it';
  END IF;

  PERFORM 1
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT array_agg(holding.id ORDER BY holding.transferred_at, holding.entered_at, holding.id),
         COALESCE(SUM(holding.quantity), 0)
  INTO v_holding_ids, v_holding_quantity
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NOT NULL;

  -- What is already in the dryer from an earlier run and not yet unloaded.
  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch
  WHERE batch.dryer_id = p_dryer_id
    AND COALESCE(batch.remaining_quantity, batch.total_quantity - COALESCE(batch.unloaded_quantity, 0)) > 0
  ORDER BY batch.started_at DESC, batch.created_at DESC
  LIMIT 1
  FOR UPDATE;
  v_batch_id := v_batch.id;

  IF v_batch_id IS NULL AND COALESCE(v_holding_quantity, 0) <= 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.dryer_holding_entries AS holding
      WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
    ) THEN
      RAISE EXCEPTION 'Complete the transfer to this Dryer before starting it';
    END IF;
    RAISE EXCEPTION 'This Dryer is empty. Issue paddy to it and complete the transfer first';
  END IF;

  -- Close the holdings first so the dryer quantity is not counted twice.
  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    UPDATE public.dryer_holding_entries
    SET status = 'closed', closed_at = v_event_at
    WHERE id = ANY(v_holding_ids);
  END IF;

  IF v_batch_id IS NULL THEN
    v_batch_number := nextval('public.dried_plant_batch_seq');
    INSERT INTO public.dried_plant_batches(
      dryer_id, batch_number, total_quantity, unloaded_quantity, status,
      started_at, lifecycle_version
    ) VALUES (
      p_dryer_id, v_batch_number, v_holding_quantity, 0, 'active', v_event_at, 'clean_v1'
    )
    RETURNING id INTO v_batch_id;
  ELSE
    v_batch_number := v_batch.batch_number;
    IF COALESCE(v_holding_quantity, 0) > 0 THEN
      UPDATE public.dried_plant_batches
      SET total_quantity = total_quantity + v_holding_quantity,
          status = 'active', completed_at = NULL, updated_at = v_event_at
      WHERE id = v_batch_id;
    END IF;
  END IF;

  v_run_id := gen_random_uuid();

  -- The run is filed under the first plant batch that went into this dried batch.
  SELECT source.plant_batch_id INTO v_plant_batch_id
  FROM public.dried_plant_batch_sources AS source
  WHERE source.dried_plant_batch_id = v_batch_id AND source.plant_batch_id IS NOT NULL
  ORDER BY source.created_at, source.id
  LIMIT 1;
  IF v_plant_batch_id IS NULL THEN
    SELECT holding.plant_batch_id INTO v_plant_batch_id
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    ORDER BY holding.transferred_at, holding.entered_at, holding.id
    LIMIT 1;
  END IF;

  SELECT COALESCE(MAX(run.run_number), 0) + 1 INTO v_run_number
  FROM public.dryer_runs AS run
  WHERE run.dried_plant_batch_id = v_batch_id;

  INSERT INTO public.dryer_runs(
    id, dryer_id, plant_batch_id, dried_plant_batch_id, started_at, run_number, batch_number,
    target_duration_seconds, lifecycle_version
  ) VALUES (
    v_run_id, p_dryer_id, v_plant_batch_id, v_batch_id, v_event_at, v_run_number, v_batch_number,
    NULLIF(p_target_duration_seconds, 0), 'clean_v1'
  );

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    INSERT INTO public.dried_plant_batch_sources(
      dried_plant_batch_id, dryer_run_id, plant_batch_id, source_quantity
    )
    SELECT v_batch_id, v_run_id, holding.plant_batch_id, holding.quantity
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids);
  END IF;

  SELECT string_agg(DISTINCT NULLIF(trim(pb.process), ''), ', '),
         string_agg(DISTINCT NULLIF(trim(pb.variety), ''), ', ')
  INTO v_process, v_variety
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batches AS pb ON pb.id = source.plant_batch_id
  WHERE source.dried_plant_batch_id = v_batch_id;

  UPDATE public.dried_plant_batches
  SET dryer_run_id = COALESCE(dryer_run_id, v_run_id),
      source_load_id = COALESCE(source_load_id, v_run_id),
      process = COALESCE(v_process, process),
      variety = COALESCE(v_variety, variety),
      updated_at = v_event_at
  WHERE id = v_batch_id;

  UPDATE public.analysis_records AS analysis
  SET processing_load_id = v_run_id
  WHERE analysis.plant_batch_id IN (
      SELECT holding.plant_batch_id FROM public.dryer_holding_entries AS holding
      WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    )
    AND analysis.processing_load_id IS NULL
    AND analysis.analysis_scope <> 'combined';

  PERFORM public.reconcile_dryer_storage_quantity(p_dryer_id);

  UPDATE public.storage_places
  SET activity_status = 'drying',
      dryer_operating_status = 'running',
      drying_status = 'holding',
      drying_started_at = v_event_at,
      drying_completed_at = NULL,
      loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id = p_dryer_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, plant_batch_id, processing_load_id, output_batch_id
  )
  SELECT p_dryer_id, 'drying_started', 'drying', v_run_id, place.quantity, 'qtl',
    p_dryer_id, v_event_at,
    jsonb_build_object('process', v_process, 'variety', v_variety,
      'dried_plant_batch_id', v_batch_id, 'batch_number', v_batch_number, 'run_number', v_run_number),
    auth.uid(), v_plant_batch_id, v_run_id, v_batch_id
  FROM public.storage_places AS place WHERE place.id = p_dryer_id;

  RETURN v_run_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.stop_dryer_run(p_dryer_id uuid)
RETURNS TABLE(dried_plant_batch_id uuid, plant_batch_id uuid, dryer_id uuid, started_at timestamp with time zone, ended_at timestamp with time zone, run_number integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_run record;
  v_ended_at timestamptz := now();
BEGIN
  SELECT dr.* INTO v_run
  FROM public.dryer_runs AS dr
  WHERE dr.dryer_id = p_dryer_id AND dr.ended_at IS NULL
  ORDER BY dr.started_at DESC
  LIMIT 1
  FOR UPDATE;

  IF v_run.id IS NULL THEN
    UPDATE public.storage_places AS sp
    SET dryer_operating_status = 'off',
        activity_status = CASE WHEN sp.activity_status = 'drying' THEN 'holding' ELSE sp.activity_status END
    WHERE sp.id = p_dryer_id;
    RETURN QUERY SELECT NULL::uuid, NULL::uuid, p_dryer_id, NULL::timestamptz, NULL::timestamptz, NULL::integer;
    RETURN;
  END IF;

  UPDATE public.dryer_runs AS dr
  SET ended_at = v_ended_at,
      actual_duration_seconds = GREATEST(0, EXTRACT(EPOCH FROM (v_ended_at - dr.started_at))::integer)
  WHERE dr.id = v_run.id;

  -- The dried batch stays in the dryer, ready to be dried again or unloaded.
  UPDATE public.dried_plant_batches AS dpb
  SET updated_at = v_ended_at
  WHERE dpb.id = v_run.dried_plant_batch_id;

  UPDATE public.storage_places AS sp
  SET dryer_operating_status = 'off',
      activity_status = 'holding',
      drying_status = 'holding',
      drying_completed_at = v_ended_at
  WHERE sp.id = p_dryer_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, plant_batch_id, processing_load_id, output_batch_id
  )
  SELECT p_dryer_id, 'drying_completed', 'drying', v_run.id, place.quantity, 'qtl',
    p_dryer_id, v_ended_at,
    jsonb_build_object(
      'dried_plant_batch_id', v_run.dried_plant_batch_id,
      'run_number', v_run.run_number,
      'duration_seconds', GREATEST(0, EXTRACT(EPOCH FROM (v_ended_at - v_run.started_at))::integer),
      'process_done', public.format_process_done(v_run.dried_plant_batch_id)
    ),
    auth.uid(), v_run.plant_batch_id, v_run.id, v_run.dried_plant_batch_id
  FROM public.storage_places AS place WHERE place.id = p_dryer_id;

  RETURN QUERY SELECT v_run.dried_plant_batch_id, v_run.plant_batch_id, v_run.dryer_id,
                      v_run.started_at, v_ended_at, v_run.run_number;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Unload to silo
-- ---------------------------------------------------------------------------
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
BEGIN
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

-- Undo an unload that was started by mistake, before the transfer was completed.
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
    SELECT target_silo_id, quantity
    FROM public.active_unload_destinations
    WHERE active_unload_batch_id = p_active_batch_id
  LOOP
    UPDATE public.storage_places
    SET loading_qty_qtl = GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_destination.quantity),
        activity_status = CASE
          WHEN GREATEST(0, COALESCE(loading_qty_qtl, 0) - v_destination.quantity) <= 0 THEN 'holding'
          ELSE activity_status END
    WHERE id = v_destination.target_silo_id;
    PERFORM public.release_storage_location_lock(v_destination.target_silo_id, 'dryer_unload', p_active_batch_id::text);
  END LOOP;
  PERFORM public.release_storage_location_lock(v_active_batch.dryer_id, 'dryer_unload', p_active_batch_id::text);

  UPDATE public.storage_places
  SET unloading_qty = GREATEST(0, COALESCE(unloading_qty, 0) - v_active_batch.unload_quantity),
      activity_status = 'holding',
      drying_status = 'holding'
  WHERE id = v_active_batch.dryer_id;

  UPDATE public.dried_plant_batches
  SET transfer_pending_at = NULL, updated_at = now()
  WHERE id = v_active_batch.dried_plant_batch_id;

  DELETE FROM public.active_unload_destinations WHERE active_unload_batch_id = p_active_batch_id;
  DELETE FROM public.active_unload_batches WHERE id = p_active_batch_id;
  RETURN true;
END;
$function$;

REVOKE ALL ON FUNCTION public.cancel_unload_batch(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cancel_unload_batch(uuid) TO authenticated, service_role;

-- When an unload finishes, the destination silo takes the batch's process, variety and times.
CREATE OR REPLACE FUNCTION public.sync_completed_dryer_unload_metadata()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_process text;
  v_variety text;
BEGIN
  IF NEW.status <> 'completed' OR OLD.status IS NOT DISTINCT FROM NEW.status THEN
    RETURN NEW;
  END IF;

  SELECT NULLIF(trim(batch.process), ''), NULLIF(trim(batch.variety), '')
  INTO v_process, v_variety
  FROM public.dried_plant_batches AS batch
  WHERE batch.id = NEW.dried_plant_batch_id;

  IF v_process IS NULL OR v_variety IS NULL THEN
    SELECT COALESCE(v_process, MIN(NULLIF(trim(de.process), ''))),
           COALESCE(v_variety, MIN(NULLIF(trim(de.variety), '')))
    INTO v_process, v_variety
    FROM public.dried_plant_batch_sources AS source
    JOIN public.drying_events AS de ON de.plant_batch_id = source.plant_batch_id
    WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id;
  END IF;

  UPDATE public.storage_places
  SET loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id IN (
    SELECT target_silo_id FROM public.active_unload_destinations
    WHERE active_unload_batch_id = NEW.id
  );
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.write_completed_dryer_transfer_activity_events()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_event_at timestamptz := COALESCE(NEW.completed_at, now());
  v_batch public.dried_plant_batches;
  v_process text;
  v_variety text;
  v_process_done text;
BEGIN
  IF OLD.status IS DISTINCT FROM 'transfer_pending'
     OR NEW.status IS DISTINCT FROM 'completed' THEN
    RETURN NEW;
  END IF;

  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch WHERE batch.id = NEW.dried_plant_batch_id;
  v_process := NULLIF(trim(COALESCE(v_batch.process, '')), '');
  v_variety := NULLIF(trim(COALESCE(v_batch.variety, '')), '');

  IF v_process IS NULL OR v_variety IS NULL THEN
    SELECT COALESCE(v_process, MIN(NULLIF(trim(event.process), ''))),
           COALESCE(v_variety, MIN(NULLIF(trim(event.variety), '')))
    INTO v_process, v_variety
    FROM public.dried_plant_batch_sources AS source
    JOIN public.drying_events AS event ON event.plant_batch_id = source.plant_batch_id
    WHERE source.dried_plant_batch_id = NEW.dried_plant_batch_id;
  END IF;

  v_process_done := public.format_process_done(NEW.dried_plant_batch_id);

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by, output_batch_id
  )
  SELECT
    destination.target_silo_id, 'loaded', 'dryer_unload', NEW.id::uuid,
    destination.quantity, 'qtl', NEW.dryer_id, destination.target_silo_id,
    v_event_at,
    jsonb_build_object(
      'process', v_process,
      'variety', v_variety,
      'process_done', v_process_done,
      'lot_number', destination.lot_number,
      'batch_number', v_batch.batch_number,
      'dried_plant_batch_id', NEW.dried_plant_batch_id
    ),
    auth.uid(), NEW.dried_plant_batch_id
  FROM public.active_unload_destinations AS destination
  WHERE destination.active_unload_batch_id = NEW.id
    AND destination.quantity > 0;

  INSERT INTO public.storage_activity_events (
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, event_at, metadata, created_by, output_batch_id
  ) VALUES (
    NEW.dryer_id, 'unloaded', 'dryer_unload', NEW.id::uuid, NEW.unload_quantity, 'qtl',
    NEW.dryer_id, v_event_at,
    jsonb_build_object('process', v_process, 'variety', v_variety, 'process_done', v_process_done,
      'batch_number', v_batch.batch_number, 'dried_plant_batch_id', NEW.dried_plant_batch_id),
    auth.uid(), NEW.dried_plant_batch_id
  );

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.resolve_source_batch_metadata(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.batch_process_seconds(uuid, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.format_process_done(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.sync_plant_batch_metadata() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_source_batch_metadata(uuid, uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.batch_process_seconds(uuid, integer) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.format_process_done(uuid, text) TO authenticated, service_role;

-- ===== plant/02_start_dryer_order.sql
-- The run row must exist before its sources point at it.
CREATE OR REPLACE FUNCTION public.start_dryer_load(p_dryer_id uuid, p_target_duration_seconds integer DEFAULT NULL::integer)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_run_id uuid;
  v_event_at timestamptz := now();
  v_holding_ids uuid[];
  v_holding_quantity numeric := 0;
  v_batch public.dried_plant_batches;
  v_batch_id uuid;
  v_batch_number integer;
  v_run_number integer;
  v_plant_batch_id uuid;
  v_process text;
  v_variety text;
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

  PERFORM 1 FROM public.storage_places WHERE id = p_dryer_id AND type = 'dryer' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dryer not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.active_unload_batches AS unload
    WHERE unload.dryer_id = p_dryer_id AND unload.status = 'transfer_pending'
  ) THEN
    RAISE EXCEPTION 'Complete the pending unload from this Dryer before starting it';
  END IF;

  PERFORM 1
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT array_agg(holding.id ORDER BY holding.transferred_at, holding.entered_at, holding.id),
         COALESCE(SUM(holding.quantity), 0)
  INTO v_holding_ids, v_holding_quantity
  FROM public.dryer_holding_entries AS holding
  WHERE holding.dryer_id = p_dryer_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NOT NULL;

  -- What is already in the dryer from an earlier run and not yet unloaded.
  SELECT batch.* INTO v_batch
  FROM public.dried_plant_batches AS batch
  WHERE batch.dryer_id = p_dryer_id
    AND COALESCE(batch.remaining_quantity, batch.total_quantity - COALESCE(batch.unloaded_quantity, 0)) > 0
  ORDER BY batch.started_at DESC, batch.created_at DESC
  LIMIT 1
  FOR UPDATE;
  v_batch_id := v_batch.id;

  IF v_batch_id IS NULL AND COALESCE(v_holding_quantity, 0) <= 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.dryer_holding_entries AS holding
      WHERE holding.dryer_id = p_dryer_id AND holding.status = 'open'
    ) THEN
      RAISE EXCEPTION 'Complete the transfer to this Dryer before starting it';
    END IF;
    RAISE EXCEPTION 'This Dryer is empty. Issue paddy to it and complete the transfer first';
  END IF;

  -- Close the holdings first so the dryer quantity is not counted twice.
  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    UPDATE public.dryer_holding_entries
    SET status = 'closed', closed_at = v_event_at
    WHERE id = ANY(v_holding_ids);
  END IF;

  IF v_batch_id IS NULL THEN
    v_batch_number := nextval('public.dried_plant_batch_seq');
    INSERT INTO public.dried_plant_batches(
      dryer_id, batch_number, total_quantity, unloaded_quantity, status,
      started_at, lifecycle_version
    ) VALUES (
      p_dryer_id, v_batch_number, v_holding_quantity, 0, 'active', v_event_at, 'clean_v1'
    )
    RETURNING id INTO v_batch_id;
  ELSE
    v_batch_number := v_batch.batch_number;
    IF COALESCE(v_holding_quantity, 0) > 0 THEN
      UPDATE public.dried_plant_batches
      SET total_quantity = total_quantity + v_holding_quantity,
          status = 'active', completed_at = NULL, updated_at = v_event_at
      WHERE id = v_batch_id;
    END IF;
  END IF;

  v_run_id := gen_random_uuid();

  -- The run is filed under the first plant batch that went into this dried batch.
  SELECT source.plant_batch_id INTO v_plant_batch_id
  FROM public.dried_plant_batch_sources AS source
  WHERE source.dried_plant_batch_id = v_batch_id AND source.plant_batch_id IS NOT NULL
  ORDER BY source.created_at, source.id
  LIMIT 1;
  IF v_plant_batch_id IS NULL THEN
    SELECT holding.plant_batch_id INTO v_plant_batch_id
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    ORDER BY holding.transferred_at, holding.entered_at, holding.id
    LIMIT 1;
  END IF;

  SELECT COALESCE(MAX(run.run_number), 0) + 1 INTO v_run_number
  FROM public.dryer_runs AS run
  WHERE run.dried_plant_batch_id = v_batch_id;

  INSERT INTO public.dryer_runs(
    id, dryer_id, plant_batch_id, dried_plant_batch_id, started_at, run_number, batch_number,
    target_duration_seconds, lifecycle_version
  ) VALUES (
    v_run_id, p_dryer_id, v_plant_batch_id, v_batch_id, v_event_at, v_run_number, v_batch_number,
    NULLIF(p_target_duration_seconds, 0), 'clean_v1'
  );

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    INSERT INTO public.dried_plant_batch_sources(
      dried_plant_batch_id, dryer_run_id, plant_batch_id, source_quantity
    )
    SELECT v_batch_id, v_run_id, holding.plant_batch_id, holding.quantity
    FROM public.dryer_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids);
  END IF;

  SELECT string_agg(DISTINCT NULLIF(trim(pb.process), ''), ', '),
         string_agg(DISTINCT NULLIF(trim(pb.variety), ''), ', ')
  INTO v_process, v_variety
  FROM public.dried_plant_batch_sources AS source
  JOIN public.plant_batches AS pb ON pb.id = source.plant_batch_id
  WHERE source.dried_plant_batch_id = v_batch_id;

  UPDATE public.dried_plant_batches
  SET dryer_run_id = COALESCE(dryer_run_id, v_run_id),
      source_load_id = COALESCE(source_load_id, v_run_id),
      process = COALESCE(v_process, process),
      variety = COALESCE(v_variety, variety),
      updated_at = v_event_at
  WHERE id = v_batch_id;

  UPDATE public.analysis_records AS analysis
  SET processing_load_id = v_run_id
  WHERE analysis.plant_batch_id IN (
      SELECT holding.plant_batch_id FROM public.dryer_holding_entries AS holding
      WHERE holding.id = ANY(COALESCE(v_holding_ids, ARRAY[]::uuid[]))
    )
    AND analysis.processing_load_id IS NULL
    AND analysis.analysis_scope <> 'combined';

  PERFORM public.reconcile_dryer_storage_quantity(p_dryer_id);

  UPDATE public.storage_places
  SET activity_status = 'drying',
      dryer_operating_status = 'running',
      drying_status = 'holding',
      drying_started_at = v_event_at,
      drying_completed_at = NULL,
      loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id = p_dryer_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, plant_batch_id, processing_load_id, output_batch_id
  )
  SELECT p_dryer_id, 'drying_started', 'drying', v_run_id, place.quantity, 'qtl',
    p_dryer_id, v_event_at,
    jsonb_build_object('process', v_process, 'variety', v_variety,
      'dried_plant_batch_id', v_batch_id, 'batch_number', v_batch_number, 'run_number', v_run_number),
    auth.uid(), v_plant_batch_id, v_run_id, v_batch_id
  FROM public.storage_places AS place WHERE place.id = p_dryer_id;

  RETURN v_run_id;
END;
$function$;


-- ===== plant/03_cooker_lifecycle.sql
-- Plant: cooker lifecycle (issue -> transfer -> start/off -> unload to silo) made consistent
-- with the dryer, and every silo load now records which batch arrived and what was done to it.

ALTER TABLE public.drying_events
  ADD COLUMN IF NOT EXISTS cooked_plant_batch_id uuid REFERENCES public.cooked_plant_batches(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS process_done text;
CREATE INDEX IF NOT EXISTS drying_events_cooked_plant_batch_id_idx ON public.drying_events (cooked_plant_batch_id);
ALTER TABLE public.cooker_holding_entries
  ADD COLUMN IF NOT EXISTS transferred_at timestamptz;

-- Each "arrived in a silo" record names its batch and what has been done to it so far.
CREATE OR REPLACE FUNCTION public.stamp_unload_ledger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_number integer;
  v_done text;
  v_process text;
  v_variety text;
BEGIN
  IF NEW.status <> 'unloaded' OR NEW.unload_silo_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.cooked_plant_batch_id IS NOT NULL THEN
    SELECT COALESCE(cooker_batch.batch_number, cooked.batch_number),
           COALESCE(cooked.process_done, operation.process_done),
           NULLIF(trim(cooked.process), ''),
           NULLIF(NULLIF(NULLIF(trim(cooked.variety), ''), 'Unknown'), 'Mixed')
    INTO v_number, v_done, v_process, v_variety
    FROM public.cooked_plant_batches AS cooked
    LEFT JOIN public.cooker_operations AS operation ON operation.id = cooked.cooker_operation_id
    LEFT JOIN public.cooker_plant_batches AS cooker_batch ON cooker_batch.cooker_operation_id = cooked.cooker_operation_id
    WHERE cooked.id = NEW.cooked_plant_batch_id;
    NEW.issued_group_key := COALESCE(NULLIF(trim(NEW.issued_group_key), ''), 'Cooking Batch ' || COALESCE(v_number::text, '—'));
    NEW.process_done := COALESCE(NULLIF(trim(NEW.process_done), ''), public.format_process_done(NEW.cooked_plant_batch_id, v_done));
  ELSIF NEW.dried_plant_batch_id IS NOT NULL THEN
    SELECT batch.batch_number, NULLIF(trim(batch.process), ''), NULLIF(trim(batch.variety), '')
    INTO v_number, v_process, v_variety
    FROM public.dried_plant_batches AS batch
    WHERE batch.id = NEW.dried_plant_batch_id;
    NEW.issued_group_key := COALESCE(NULLIF(trim(NEW.issued_group_key), ''), 'Drying Batch ' || COALESCE(v_number::text, '—'));
    NEW.process_done := COALESCE(NULLIF(trim(NEW.process_done), ''), public.format_process_done(NEW.dried_plant_batch_id));
  END IF;

  NEW.process := COALESCE(NULLIF(trim(NEW.process), ''), v_process);
  NEW.variety := COALESCE(NULLIF(trim(NEW.variety), ''), v_variety);
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_z_stamp_unload_ledger ON public.drying_events;
CREATE TRIGGER trg_z_stamp_unload_ledger
BEFORE INSERT ON public.drying_events
FOR EACH ROW EXECUTE FUNCTION public.stamp_unload_ledger();
REVOKE ALL ON FUNCTION public.stamp_unload_ledger() FROM PUBLIC, anon, authenticated;

-- These two helpers belong to the older "issue creates the operation" path only.
CREATE OR REPLACE FUNCTION public.sync_cooker_issue_source_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
BEGIN
  SELECT * INTO v_operation
  FROM public.cooker_operations
  WHERE id = NEW.cooker_operation_id;
  IF v_operation.status <> 'issued' OR v_operation.transfer_completed_at IS NOT NULL THEN
    RETURN NEW;
  END IF;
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
$function$;

CREATE OR REPLACE FUNCTION public.sync_cooker_allocation_lineage()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.cooker_operations AS operation
    WHERE operation.id = NEW.cooker_operation_id AND operation.lifecycle_version = 'clean_v1'
  ) THEN
    RETURN NEW;
  END IF;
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
$function$;

-- ---------------------------------------------------------------------------
-- Transfer complete: silo -> cooker
-- ---------------------------------------------------------------------------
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
  WHERE id = v_holding.cooker_id AND type = 'cooker'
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
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
    FOR UPDATE;
    IF NOT FOUND OR COALESCE(v_source_quantity, 0) < v_allocation.quantity THEN
      RAISE EXCEPTION 'Source silo does not have enough quantity';
    END IF;
    UPDATE public.storage_places
    SET quantity = COALESCE(quantity, 0) - v_allocation.quantity,
        activity_status = 'holding'
    WHERE id = v_allocation.source_silo_id;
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
      activity_status = CASE WHEN activity_status = 'cooking' THEN activity_status ELSE 'holding' END,
      loaded_at = v_event_at,
      loading_process = COALESCE(NULLIF(trim(v_plant_batch.process), ''), loading_process),
      loading_variety = COALESCE(NULLIF(trim(v_plant_batch.variety), ''), loading_variety)
  WHERE id = v_holding.cooker_id;

  RETURN true;
END;
$function$;

-- The holding stays open after the transfer: starting the cooker is what closes it.
CREATE OR REPLACE FUNCTION public.complete_clean_cooker_transfer(p_holding_entry_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  PERFORM public.complete_clean_cooker_transfer_base(p_holding_entry_id);
  RETURN true;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Start / off
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.start_cooking_load(p_cooker_id uuid, p_process_done text DEFAULT 'steam'::text, p_target_duration_seconds integer DEFAULT NULL::integer)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_operation_id uuid;
  v_event_at timestamptz := now();
  v_holding_ids uuid[];
  v_holding_quantity numeric := 0;
  v_first_plant_batch uuid;
  v_first_silo uuid;
  v_process text;
  v_variety text;
  v_batch_number integer;
  v_run_number integer;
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

  PERFORM 1 FROM public.storage_places WHERE id = p_cooker_id AND type = 'cooker' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.cooker_unload_batches AS unload
    WHERE unload.cooker_id = p_cooker_id AND unload.status = 'transfer_pending'
  ) THEN
    RAISE EXCEPTION 'Complete the pending unload from this Cooker before starting it';
  END IF;

  PERFORM 1
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT array_agg(holding.id ORDER BY holding.transferred_at, holding.entered_at, holding.id),
         COALESCE(SUM(holding.quantity), 0)
  INTO v_holding_ids, v_holding_quantity
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NOT NULL;

  -- A load that was cooked before, switched off, and is still in the cooker.
  SELECT operation.* INTO v_operation
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = p_cooker_id
    AND operation.status IN ('issued', 'completed')
    AND operation.transfer_completed_at IS NOT NULL
    AND COALESCE((
      SELECT cooked.remaining_quantity FROM public.cooked_plant_batches AS cooked
      WHERE cooked.cooker_operation_id = operation.id
      ORDER BY cooked.created_at DESC LIMIT 1
    ), operation.quantity) > 0
  ORDER BY operation.issued_at DESC
  LIMIT 1
  FOR UPDATE;
  v_operation_id := v_operation.id;

  IF v_operation_id IS NULL AND COALESCE(v_holding_quantity, 0) <= 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.cooker_holding_entries AS holding
      WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
    ) THEN
      RAISE EXCEPTION 'Complete the transfer to this Cooker before starting it';
    END IF;
    RAISE EXCEPTION 'This Cooker is empty. Issue paddy to it and complete the transfer first';
  END IF;

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    UPDATE public.cooker_holding_entries
    SET status = 'closed', closed_at = v_event_at
    WHERE id = ANY(v_holding_ids);

    SELECT holding.plant_batch_id INTO v_first_plant_batch
    FROM public.cooker_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids)
    ORDER BY holding.transferred_at, holding.entered_at, holding.id
    LIMIT 1;

    SELECT allocation.source_silo_id INTO v_first_silo
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_first_plant_batch
    ORDER BY allocation.created_at, allocation.id
    LIMIT 1;

    SELECT string_agg(DISTINCT NULLIF(trim(pb.process), ''), ', '),
           string_agg(DISTINCT NULLIF(trim(pb.variety), ''), ', ')
    INTO v_process, v_variety
    FROM public.cooker_holding_entries AS holding
    JOIN public.plant_batches AS pb ON pb.id = holding.plant_batch_id
    WHERE holding.id = ANY(v_holding_ids);
  END IF;

  IF v_operation_id IS NULL THEN
    v_operation_id := gen_random_uuid();
    v_batch_number := nextval('public.cooker_plant_batch_seq');
    INSERT INTO public.cooker_operations(
      id, cooker_id, source_paddy_silo_id, plant_batch_id, quantity, process, process_done,
      source_process, source_variety, status, issued_at, transfer_completed_at, cooking_started_at,
      batch_number, target_duration_seconds, lifecycle_version
    ) VALUES (
      v_operation_id, p_cooker_id, v_first_silo, v_first_plant_batch, v_holding_quantity,
      COALESCE(v_process, 'raw rice'), p_process_done,
      COALESCE(v_process, 'raw rice'), COALESCE(v_variety, 'Mixed'), 'cooking', v_event_at, v_event_at, v_event_at,
      v_batch_number, NULLIF(p_target_duration_seconds, 0), 'clean_v1'
    );
    INSERT INTO public.cooker_plant_batches(
      cooker_operation_id, batch_number, total_quantity, remaining_quantity,
      process, process_done, variety, status
    ) VALUES (
      v_operation_id, v_batch_number, v_holding_quantity, v_holding_quantity,
      COALESCE(v_process, 'raw rice'), p_process_done, COALESCE(v_variety, 'Mixed'), 'cooking'
    );
  ELSE
    UPDATE public.cooker_operations
    SET quantity = quantity + COALESCE(v_holding_quantity, 0),
        status = 'cooking',
        process_done = p_process_done,
        cooking_started_at = COALESCE(cooking_started_at, v_event_at),
        cooking_completed_at = NULL,
        target_duration_seconds = NULLIF(p_target_duration_seconds, 0),
        updated_at = v_event_at
    WHERE id = v_operation_id;
    UPDATE public.cooker_plant_batches
    SET total_quantity = total_quantity + COALESCE(v_holding_quantity, 0),
        remaining_quantity = remaining_quantity + COALESCE(v_holding_quantity, 0),
        process_done = p_process_done,
        status = 'cooking',
        updated_at = v_event_at
    WHERE cooker_operation_id = v_operation_id;
    UPDATE public.cooked_plant_batches
    SET total_quantity = total_quantity + COALESCE(v_holding_quantity, 0),
        remaining_quantity = remaining_quantity + COALESCE(v_holding_quantity, 0),
        process_done = p_process_done,
        updated_at = v_event_at
    WHERE cooker_operation_id = v_operation_id AND status = 'active';
  END IF;

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    INSERT INTO public.cooker_operation_sources(
      cooker_operation_id, source_paddy_silo_id, plant_batch_id, quantity
    )
    SELECT v_operation_id,
      (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
       WHERE allocation.plant_batch_id = holding.plant_batch_id
       ORDER BY allocation.created_at, allocation.id LIMIT 1),
      holding.plant_batch_id, holding.quantity
    FROM public.cooker_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids);

    INSERT INTO public.cooked_plant_batch_sources(
      cooked_plant_batch_id, source_paddy_silo_id, plant_batch_id, quantity
    )
    SELECT cooked.id,
      (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
       WHERE allocation.plant_batch_id = holding.plant_batch_id
       ORDER BY allocation.created_at, allocation.id LIMIT 1),
      holding.plant_batch_id, holding.quantity
    FROM public.cooker_holding_entries AS holding
    JOIN public.cooked_plant_batches AS cooked
      ON cooked.cooker_operation_id = v_operation_id AND cooked.status = 'active'
    WHERE holding.id = ANY(v_holding_ids)
    ON CONFLICT DO NOTHING;

    UPDATE public.analysis_records AS analysis
    SET processing_load_id = v_operation_id
    WHERE analysis.plant_batch_id IN (
        SELECT holding.plant_batch_id FROM public.cooker_holding_entries AS holding
        WHERE holding.id = ANY(v_holding_ids)
      )
      AND analysis.processing_load_id IS NULL
      AND analysis.analysis_scope <> 'combined';
  END IF;

  SELECT COALESCE(MAX(run.run_number), 0) + 1 INTO v_run_number
  FROM public.cooker_runs AS run
  WHERE run.cooker_operation_id = v_operation_id;

  INSERT INTO public.cooker_runs(
    cooker_operation_id, run_number, started_at, process_done, target_duration_seconds
  ) VALUES (
    v_operation_id, v_run_number, v_event_at, p_process_done, NULLIF(p_target_duration_seconds, 0)
  );

  UPDATE public.storage_places
  SET activity_status = 'cooking',
      loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id = p_cooker_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, processing_load_id
  )
  SELECT p_cooker_id, 'cooking_started', 'cooking', v_operation_id, operation.quantity, 'qtl',
    p_cooker_id, v_event_at,
    jsonb_build_object('process', operation.process, 'variety', operation.source_variety,
      'process_done', p_process_done, 'run_number', v_run_number),
    auth.uid(), v_operation_id
  FROM public.cooker_operations AS operation WHERE operation.id = v_operation_id;

  RETURN v_operation_id;
END;
$function$;

-- OFF COOKER: the load stays in the cooker, ready to be cooked again or unloaded.
CREATE OR REPLACE FUNCTION public.stop_cooking(p_cooker_operation_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_event_at timestamptz := now();
  v_seconds integer;
BEGIN
  SELECT * INTO v_operation FROM public.cooker_operations WHERE id = p_cooker_operation_id FOR UPDATE;
  IF NOT FOUND OR v_operation.status <> 'cooking' THEN RAISE EXCEPTION 'Cooker operation is not cooking'; END IF;

  UPDATE public.cooker_runs SET ended_at = v_event_at
  WHERE cooker_operation_id = p_cooker_operation_id AND ended_at IS NULL;

  SELECT COALESCE(SUM(EXTRACT(EPOCH FROM (run.ended_at - run.started_at))), 0)::integer INTO v_seconds
  FROM public.cooker_runs AS run
  WHERE run.cooker_operation_id = p_cooker_operation_id AND run.ended_at IS NOT NULL;

  UPDATE public.cooker_operations
  SET status = 'issued',
      cooking_completed_at = v_event_at,
      actual_duration_seconds = v_seconds,
      updated_at = v_event_at
  WHERE id = p_cooker_operation_id;
  UPDATE public.cooker_plant_batches
  SET status = 'completed', updated_at = v_event_at
  WHERE cooker_operation_id = p_cooker_operation_id;
  UPDATE public.storage_places SET activity_status = 'holding' WHERE id = v_operation.cooker_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    source_place_id, destination_place_id, event_at, metadata, created_by, processing_load_id
  ) VALUES (
    v_operation.cooker_id, 'cooking_completed', 'cooking', p_cooker_operation_id,
    v_operation.quantity, 'qtl', v_operation.source_paddy_silo_id, v_operation.cooker_id, v_event_at,
    jsonb_build_object('process', v_operation.process, 'variety', v_operation.source_variety,
      'duration_seconds', v_seconds,
      'process_done', public.format_process_done(p_cooker_operation_id, v_operation.process_done)),
    auth.uid(), p_cooker_operation_id
  );
  RETURN true;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Unload cooker -> silo
-- ---------------------------------------------------------------------------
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

-- ===== plant/05_batch_history_before_cooking.sql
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
        'label', 'Cooking Batch ' || COALESCE(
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
$function$;

-- ===== plant/06_cooker_unload_marks_cooker_unloaded.sql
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

-- ===== plant/07_transfer_loading_status.sql
-- A transfer shows as Loading / Unloading from Issue until Transfer Complete.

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
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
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
  WHERE id = v_holding.cooker_id AND type = 'cooker'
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
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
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

-- ===== plant/08_boiler.sql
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

CREATE OR REPLACE FUNCTION public.start_cooking_load(p_cooker_id uuid, p_process_done text DEFAULT 'steam'::text, p_target_duration_seconds integer DEFAULT NULL::integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_operation public.cooker_operations;
  v_operation_id uuid;
  v_event_at timestamptz := now();
  v_holding_ids uuid[];
  v_holding_quantity numeric := 0;
  v_first_plant_batch uuid;
  v_first_silo uuid;
  v_process text;
  v_variety text;
  v_batch_number integer;
  v_run_number integer;
BEGIN
  -- Cookers only steam; boilers only boil.
  SELECT CASE WHEN type = 'boiler' THEN 'boiled' ELSE 'steam' END
  INTO p_process_done
  FROM public.storage_places
  WHERE id = p_cooker_id;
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

  PERFORM 1 FROM public.storage_places WHERE id = p_cooker_id AND type IN ('cooker', 'boiler') FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Cooker not found';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.cooker_unload_batches AS unload
    WHERE unload.cooker_id = p_cooker_id AND unload.status = 'transfer_pending'
  ) THEN
    RAISE EXCEPTION 'Complete the pending unload from this Cooker before starting it';
  END IF;

  PERFORM 1
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
  FOR UPDATE;

  SELECT array_agg(holding.id ORDER BY holding.transferred_at, holding.entered_at, holding.id),
         COALESCE(SUM(holding.quantity), 0)
  INTO v_holding_ids, v_holding_quantity
  FROM public.cooker_holding_entries AS holding
  WHERE holding.cooker_id = p_cooker_id
    AND holding.status = 'open'
    AND holding.transferred_at IS NOT NULL;

  -- A load that was cooked before, switched off, and is still in the cooker.
  SELECT operation.* INTO v_operation
  FROM public.cooker_operations AS operation
  WHERE operation.cooker_id = p_cooker_id
    AND operation.status IN ('issued', 'completed')
    AND operation.transfer_completed_at IS NOT NULL
    AND COALESCE((
      SELECT cooked.remaining_quantity FROM public.cooked_plant_batches AS cooked
      WHERE cooked.cooker_operation_id = operation.id
      ORDER BY cooked.created_at DESC LIMIT 1
    ), operation.quantity) > 0
  ORDER BY operation.issued_at DESC
  LIMIT 1
  FOR UPDATE;
  v_operation_id := v_operation.id;

  IF v_operation_id IS NULL AND COALESCE(v_holding_quantity, 0) <= 0 THEN
    IF EXISTS (
      SELECT 1 FROM public.cooker_holding_entries AS holding
      WHERE holding.cooker_id = p_cooker_id AND holding.status = 'open'
    ) THEN
      RAISE EXCEPTION 'Complete the transfer to this Cooker before starting it';
    END IF;
    RAISE EXCEPTION 'This Cooker is empty. Issue paddy to it and complete the transfer first';
  END IF;

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    UPDATE public.cooker_holding_entries
    SET status = 'closed', closed_at = v_event_at
    WHERE id = ANY(v_holding_ids);

    SELECT holding.plant_batch_id INTO v_first_plant_batch
    FROM public.cooker_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids)
    ORDER BY holding.transferred_at, holding.entered_at, holding.id
    LIMIT 1;

    SELECT allocation.source_silo_id INTO v_first_silo
    FROM public.plant_batch_source_allocations AS allocation
    WHERE allocation.plant_batch_id = v_first_plant_batch
    ORDER BY allocation.created_at, allocation.id
    LIMIT 1;

    SELECT string_agg(DISTINCT NULLIF(trim(pb.process), ''), ', '),
           string_agg(DISTINCT NULLIF(trim(pb.variety), ''), ', ')
    INTO v_process, v_variety
    FROM public.cooker_holding_entries AS holding
    JOIN public.plant_batches AS pb ON pb.id = holding.plant_batch_id
    WHERE holding.id = ANY(v_holding_ids);
  END IF;

  IF v_operation_id IS NULL THEN
    v_operation_id := gen_random_uuid();
    v_batch_number := nextval('public.cooker_plant_batch_seq');
    INSERT INTO public.cooker_operations(
      id, cooker_id, source_paddy_silo_id, plant_batch_id, quantity, process, process_done,
      source_process, source_variety, status, issued_at, transfer_completed_at, cooking_started_at,
      batch_number, target_duration_seconds, lifecycle_version
    ) VALUES (
      v_operation_id, p_cooker_id, v_first_silo, v_first_plant_batch, v_holding_quantity,
      COALESCE(v_process, 'raw rice'), p_process_done,
      COALESCE(v_process, 'raw rice'), COALESCE(v_variety, 'Mixed'), 'cooking', v_event_at, v_event_at, v_event_at,
      v_batch_number, NULLIF(p_target_duration_seconds, 0), 'clean_v1'
    );
    INSERT INTO public.cooker_plant_batches(
      cooker_operation_id, batch_number, total_quantity, remaining_quantity,
      process, process_done, variety, status
    ) VALUES (
      v_operation_id, v_batch_number, v_holding_quantity, v_holding_quantity,
      COALESCE(v_process, 'raw rice'), p_process_done, COALESCE(v_variety, 'Mixed'), 'cooking'
    );
  ELSE
    UPDATE public.cooker_operations
    SET quantity = quantity + COALESCE(v_holding_quantity, 0),
        status = 'cooking',
        process_done = p_process_done,
        cooking_started_at = COALESCE(cooking_started_at, v_event_at),
        cooking_completed_at = NULL,
        target_duration_seconds = NULLIF(p_target_duration_seconds, 0),
        updated_at = v_event_at
    WHERE id = v_operation_id;
    UPDATE public.cooker_plant_batches
    SET total_quantity = total_quantity + COALESCE(v_holding_quantity, 0),
        remaining_quantity = remaining_quantity + COALESCE(v_holding_quantity, 0),
        process_done = p_process_done,
        status = 'cooking',
        updated_at = v_event_at
    WHERE cooker_operation_id = v_operation_id;
    UPDATE public.cooked_plant_batches
    SET total_quantity = total_quantity + COALESCE(v_holding_quantity, 0),
        remaining_quantity = remaining_quantity + COALESCE(v_holding_quantity, 0),
        process_done = p_process_done,
        updated_at = v_event_at
    WHERE cooker_operation_id = v_operation_id AND status = 'active';
  END IF;

  IF COALESCE(v_holding_quantity, 0) > 0 THEN
    INSERT INTO public.cooker_operation_sources(
      cooker_operation_id, source_paddy_silo_id, plant_batch_id, quantity
    )
    SELECT v_operation_id,
      (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
       WHERE allocation.plant_batch_id = holding.plant_batch_id
       ORDER BY allocation.created_at, allocation.id LIMIT 1),
      holding.plant_batch_id, holding.quantity
    FROM public.cooker_holding_entries AS holding
    WHERE holding.id = ANY(v_holding_ids);

    INSERT INTO public.cooked_plant_batch_sources(
      cooked_plant_batch_id, source_paddy_silo_id, plant_batch_id, quantity
    )
    SELECT cooked.id,
      (SELECT allocation.source_silo_id FROM public.plant_batch_source_allocations AS allocation
       WHERE allocation.plant_batch_id = holding.plant_batch_id
       ORDER BY allocation.created_at, allocation.id LIMIT 1),
      holding.plant_batch_id, holding.quantity
    FROM public.cooker_holding_entries AS holding
    JOIN public.cooked_plant_batches AS cooked
      ON cooked.cooker_operation_id = v_operation_id AND cooked.status = 'active'
    WHERE holding.id = ANY(v_holding_ids)
    ON CONFLICT DO NOTHING;

    UPDATE public.analysis_records AS analysis
    SET processing_load_id = v_operation_id
    WHERE analysis.plant_batch_id IN (
        SELECT holding.plant_batch_id FROM public.cooker_holding_entries AS holding
        WHERE holding.id = ANY(v_holding_ids)
      )
      AND analysis.processing_load_id IS NULL
      AND analysis.analysis_scope <> 'combined';
  END IF;

  SELECT COALESCE(MAX(run.run_number), 0) + 1 INTO v_run_number
  FROM public.cooker_runs AS run
  WHERE run.cooker_operation_id = v_operation_id;

  INSERT INTO public.cooker_runs(
    cooker_operation_id, run_number, started_at, process_done, target_duration_seconds
  ) VALUES (
    v_operation_id, v_run_number, v_event_at, p_process_done, NULLIF(p_target_duration_seconds, 0)
  );

  UPDATE public.storage_places
  SET activity_status = 'cooking',
      loading_process = COALESCE(v_process, loading_process),
      loading_variety = COALESCE(v_variety, loading_variety)
  WHERE id = p_cooker_id;

  INSERT INTO public.storage_activity_events(
    physical_place_id, event_type, workflow_type, workflow_id, quantity, unit,
    destination_place_id, event_at, metadata, created_by, processing_load_id
  )
  SELECT p_cooker_id, 'cooking_started', 'cooking', v_operation_id, operation.quantity, 'qtl',
    p_cooker_id, v_event_at,
    jsonb_build_object('process', operation.process, 'variety', operation.source_variety,
      'process_done', p_process_done, 'run_number', v_run_number),
    auth.uid(), v_operation_id
  FROM public.cooker_operations AS operation WHERE operation.id = v_operation_id;

  RETURN v_operation_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_cooker_issue(p_cooker_operation_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  WHERE id = v_operation.cooker_id AND type IN ('cooker', 'boiler')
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
      AND place.type IN ('paddy_silo', 'mill_paddy_silo')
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

-- ===== plant/09_boiler_history_label.sql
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
$function$;


