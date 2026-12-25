GRANT INSERT ON public.mill_settings TO authenticated;

DROP POLICY IF EXISTS ms_insert_owner ON public.mill_settings;
CREATE POLICY ms_insert_owner ON public.mill_settings
  FOR INSERT TO authenticated
  WITH CHECK (public.is_owner((SELECT auth.uid())));