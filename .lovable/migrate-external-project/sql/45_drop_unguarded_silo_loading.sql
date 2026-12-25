-- The one-argument version had no staff, lock or capacity check and nothing calls it.
-- complete_silo_loading(silo_id, expected_issue_id DEFAULT NULL) is the guarded one and
-- now also answers a call that names only the silo.
DROP FUNCTION IF EXISTS public.complete_silo_loading(uuid);