-- Sign-in accounts are not kept in the database's own account list in this project;
-- the batch timeline reads the person's email from their profile instead.
DO $$
DECLARE def text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO def FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'record_input_batch_event';
  EXECUTE replace(def, 'FROM auth.users', 'FROM public.profiles');
END $$;
