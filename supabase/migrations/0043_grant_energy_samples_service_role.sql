-- 0043_grant_energy_samples_service_role.sql
--
-- Repair: 0042 had already been applied to the remote database before its
-- service_role grants were added, so the table exists there without them and
-- POST /api/sample fails with "permission denied for table energy_samples".
-- A migration is immutable once applied, so the grant is re-stated here.
--
-- Both grants are idempotent, and a fresh environment running 0042 then 0043
-- ends up in the same state.

grant all on public.energy_samples to service_role;
grant usage, select on all sequences in schema public to service_role;
