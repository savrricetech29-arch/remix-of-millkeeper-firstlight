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
