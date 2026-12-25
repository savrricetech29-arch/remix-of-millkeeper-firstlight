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