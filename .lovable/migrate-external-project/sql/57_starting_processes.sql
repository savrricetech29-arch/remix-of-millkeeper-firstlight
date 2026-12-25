-- The list of processes a mill starts with. The screens no longer carry a built-in
-- list, so an empty mill_processes table gets these five rows once. A mill that
-- already has a list of its own is left untouched.
INSERT INTO public.mill_processes (process_key, name, sort_order, is_active, aliases)
SELECT v.process_key, v.name, v.sort_order, true, v.aliases
FROM (VALUES
  ('raw rice',      'Raw rice',      1, ARRAY['raw']::text[]),
  ('steam rice',    'Steam rice',    2, ARRAY['steam']::text[]),
  ('boiled',        'Boiled',        3, ARRAY['full boiled']::text[]),
  ('half boiled',   'Half boiled',   4, ARRAY[]::text[]),
  ('double boiled', 'Double boiled', 5, ARRAY[]::text[])
) AS v(process_key, name, sort_order, aliases)
WHERE NOT EXISTS (SELECT 1 FROM public.mill_processes);
