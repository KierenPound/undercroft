-- 0042_create_energy_samples.sql
--
-- Passive monitoring for the home battery: a periodic snapshot of state of
-- charge and the live power readings, taken at fixed points in the evening
-- (16:00, 19:00, 23:25) so the "what reserve do I actually need?" question can
-- be answered from observed data rather than theory.
--
-- Why sampling and not a query: Hanchu exposes no history (the adapter returns
-- a live snapshot only), so these rows cannot be back-filled. Anything not
-- sampled is gone.
--
-- Access model: the same as energy_projects — the Cloudflare Worker writes with
-- the service-role key, which bypasses RLS. RLS is enabled with NO policies and
-- the anon / authenticated roles are revoked, so the public anon key cannot read
-- or write anything here.

create table if not exists public.energy_samples (
  id                  bigint      generated always as identity primary key,
  project_id          uuid        not null references public.energy_projects (id) on delete cascade,
  captured_at         timestamptz not null default now(),
  soc                 numeric,
  battery_power_w     numeric,
  pv_power_w          numeric,
  grid_power_w        numeric,
  load_power_w        numeric,
  charge_today_kwh    numeric,
  discharge_today_kwh numeric
);

create index if not exists energy_samples_project_time_idx
  on public.energy_samples (project_id, captured_at desc);

alter table public.energy_samples enable row level security;

-- Intentionally no policies: only the service role may touch this table.
revoke all on public.energy_samples from anon, authenticated;

-- The Worker writes with service_role, which needs an explicit grant plus the
-- identity sequence (required after the Oct 30 default-privilege change).
grant all on public.energy_samples to service_role;
grant usage, select on all sequences in schema public to service_role;

comment on table public.energy_samples is
  'Periodic battery snapshots for the evening-reserve analysis; written by the energy-dashboard Worker.';
