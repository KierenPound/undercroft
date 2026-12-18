-- Scotland campsites — table, row-level security and photo storage.
--
-- Run this in the SQL editor of a NEW Supabase project. Do not run it against
-- the UnderCroft database. The anon key ships inside the web page, so anything
-- using it is effectively public: this table must not sit next to real data.
--
-- There is deliberately no sign-in. That means these policies are wide open to
-- anyone holding the anon key, and the thing that actually keeps the data
-- yours is putting the Cloudflare Pages site behind Cloudflare Access (see
-- README.md). Treat Access as the lock, not this file.

create extension if not exists pgcrypto;

create table if not exists public.campsites (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (length(trim(name)) > 0),
  lat        double precision not null check (lat between -90 and 90),
  lng        double precision not null check (lng between -180 and 180),
  google_url text,
  notes      text,
  photo_path text,
  added_by   text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists campsites_created_at_idx
  on public.campsites (created_at desc);

-- updated_at is server-set so the client never has to be trusted with it.
create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists campsites_touch_updated_at on public.campsites;
create trigger campsites_touch_updated_at
  before update on public.campsites
  for each row execute function public.touch_updated_at();

alter table public.campsites enable row level security;

drop policy if exists "campsites readable" on public.campsites;
create policy "campsites readable"
  on public.campsites for select
  to anon, authenticated
  using (true);

drop policy if exists "campsites insertable" on public.campsites;
create policy "campsites insertable"
  on public.campsites for insert
  to anon, authenticated
  with check (true);

-- Editing and deleting are open to both of you on purpose. This is a shared
-- scratchpad: one of you puts in the initial set, the other moves it around,
-- and either can delete what the other added. That is also why nothing is
-- attributed — with no sign-in there is no honest "who", so the app does not
-- pretend to know.

drop policy if exists "campsites editable" on public.campsites;
create policy "campsites editable"
  on public.campsites for update
  to anon, authenticated
  using (true) with check (true);

drop policy if exists "campsites deletable" on public.campsites;
create policy "campsites deletable"
  on public.campsites for delete
  to anon, authenticated
  using (true);

-- A policy decides which ROWS a role may touch; a grant decides whether the role
-- may touch the TABLE at all. Both are needed, and the grants are not implied on
-- every project: without them every request comes back 401 "permission denied for
-- table campsites", which reads like a fault in the policies above when it is
-- nothing of the sort. Postgres checks the grant first and never reaches them.
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on table public.campsites to anon, authenticated;

-- --------------------------------------------------------------------------
-- Photos
-- --------------------------------------------------------------------------
-- Public bucket: reads then need no policy and no signed URL, which keeps the
-- hover thumbnails simple. Object paths carry a random uuid, so they are not
-- guessable, but a leaked path is readable by anyone.
--
-- The 5 MB limit is a backstop. The browser compresses to ~600px WebP before
-- upload, so real files land well under 100 KB.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'campsite-photos',
  'campsite-photos',
  true,
  5242880,
  array['image/webp', 'image/jpeg', 'image/png']
)
on conflict (id) do update
  set public             = excluded.public,
      file_size_limit    = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "campsite photos readable" on storage.objects;
create policy "campsite photos readable"
  on storage.objects for select
  to anon, authenticated
  using (bucket_id = 'campsite-photos');

drop policy if exists "campsite photos uploadable" on storage.objects;
create policy "campsite photos uploadable"
  on storage.objects for insert
  to anon, authenticated
  with check (bucket_id = 'campsite-photos');

-- Needed now that a pin can be edited or deleted: the old object is cleaned up
-- after the row has been changed, and a photo can be replaced in place.
drop policy if exists "campsite photos replaceable" on storage.objects;
create policy "campsite photos replaceable"
  on storage.objects for update
  to anon, authenticated
  using (bucket_id = 'campsite-photos')
  with check (bucket_id = 'campsite-photos');

drop policy if exists "campsite photos removable" on storage.objects;
create policy "campsite photos removable"
  on storage.objects for delete
  to anon, authenticated
  using (bucket_id = 'campsite-photos');
