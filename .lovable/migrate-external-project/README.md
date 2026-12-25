# Rebuilding the database from a clone

Every database change made in this project is saved here as SQL. The live database was built by running these files in this order, each one whole:

1. `sql/01a_schema.sql`
2. `applied/02_b.sql`, `03_c.sql`, `04_d.sql`, `05_e.sql`, `06_f.sql`, `07_timeline_email.sql`
3. `applied/20_variety_names_once.sql`, `21_cancel_cooker_unload_and_input_batch_mute.sql`, `22_process_done_totals_match_history.sql`
4. `applied/30_final_and_accounts.sql`
5. `source-drizzle/0000_silos_plant_sync.sql`, `source-drizzle/0001_issue_to_production_loads.sql`
6. `sql/52_missing_functions_from_source.sql` (functions and `godown_arrival_plans.workflow_id` / `workflow_type` exported from the original database)
7. `sql/55_connect_govt_obligation_sync.sql` (trigger `trg_batch_oblig_sync`)
8. `sql/53_allowed_destinations_and_cancel_mill_batch.sql`
9. `sql/54_silos_plant_functions_from_source.sql` (same file as `drizzle/migrations/0000_silos_plant_functions_from_source.sql`)
10. `sql/56_functions_from_source_export.sql` (same file as `drizzle/migrations/0001_functions_from_source_export.sql`; it replaces the trigger from `sql/55`)
11. `sql/57_starting_processes.sql` (adds the five starting processes when the list is empty; the screens have no built-in list)

The other files under `sql/` are the original project's SQL kept for reference; they are already contained in the files above and are not run again.

Not stored in the code, set up once per project:

- Private storage buckets `godown-photos` and `payment-proofs`.
- Self sign-up switched off.
- Secret `VAPID_KEY_SEED` (any random 64-character value; used for push notifications).
- Records, accounts and uploaded files: none were copied; the first visit creates the Owner account.
