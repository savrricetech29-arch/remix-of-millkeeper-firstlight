CREATE TABLE public.intake_drafts (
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