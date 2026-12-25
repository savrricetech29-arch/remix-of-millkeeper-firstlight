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
  SELECT COUNT(*) INTO uc FROM auth.users;
  IF uc = 1 THEN
    INSERT INTO public.user_roles (user_id, role) VALUES (NEW.id, 'owner') ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END; $$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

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
