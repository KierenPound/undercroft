-- 0039_create_energy_projects.sql
--
-- Storage for the multi-tenant energy dashboard: one row per customer project,
-- selected by a project token. Provider credentials are encrypted *before*
-- they ever reach the database (AES-GCM in the Cloudflare Worker), so the
-- `providers` column only ever holds ciphertext.
--
-- Access model: the Cloudflare Worker talks to PostgREST with the service-role
-- key, which bypasses RLS. RLS is therefore enabled with NO policies, and the
-- anon / authenticated roles are revoked, so the public anon key (shipped in
-- the client bundle) cannot read or write anything here.

create table if not exists public.energy_projects (
  id            uuid primary key default gen_random_uuid(),
  token         text        not null unique,
  customer_name text,
  installer_id  uuid        references auth.users (id) on delete set null,
  -- { energy: { adapter, creds: { v, iv, ct } }, ev: {...}, battery: {...} }
  providers     jsonb       not null default '{}'::jsonb,
  -- Non-secret display/threshold settings for the dashboard.
  settings      jsonb       not null default '{}'::jsonb,
  created_at    timestamptz not null default now(),
  last_used_at  timestamptz,
  revoked_at    timestamptz
);

create index if not exists energy_projects_token_idx
  on public.energy_projects (token);

alter table public.energy_projects enable row level security;

-- Intentionally no policies: only the service role may touch this table.
revoke all on public.energy_projects from anon, authenticated;

comment on table public.energy_projects is
  'Multi-tenant energy dashboard projects; provider credentials are AES-GCM ciphertext.';
