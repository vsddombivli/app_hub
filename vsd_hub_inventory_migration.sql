-- VSD Hub incremental migration for existing installations
-- Run this file only after confirming tiles and admins are in schema vsd_hub.
-- This does not recreate the existing catalog tables or change their data.

do $$
begin
  if to_regclass('vsd_hub.tiles') is null or to_regclass('vsd_hub.admins') is null then
    raise exception 'Expected vsd_hub.tiles and vsd_hub.admins. Check the schema used by your existing VSD Hub installation before running this migration.';
  end if;
end $$;

-- Admin check helper, used by RLS policies without recursive policy lookups.
create or replace function vsd_hub.is_hub_admin()
returns boolean
language sql stable security definer
set search_path = vsd_hub, public, pg_temp
as $$
  select exists (select 1 from vsd_hub.admins where id = auth.uid());
$$;
revoke all on function vsd_hub.is_hub_admin() from public;
grant execute on function vsd_hub.is_hub_admin() to authenticated;

-- Replace the earlier self-referencing admin policies with safe helper checks.
drop policy if exists "admin write tiles" on vsd_hub.tiles;
create policy "admin write tiles" on vsd_hub.tiles
  for all using (vsd_hub.is_hub_admin())
  with check (vsd_hub.is_hub_admin());
drop policy if exists "admin read admins" on vsd_hub.admins;
create policy "admin read admins" on vsd_hub.admins
  for select using (vsd_hub.is_hub_admin());

-- Private per-application Supabase project inventory.
create table if not exists vsd_hub.app_configs (
  id uuid primary key default gen_random_uuid(),
  tile_id uuid not null unique references vsd_hub.tiles(id) on delete cascade,
  project_name text,
  account_email text,
  supabase_url text,
  anon_key text,
  publishable_key text,
  schema_name text,
  schema_tables text[] not null default '{}',
  database_available_bytes bigint,
  database_total_bytes bigint,
  media_available_bytes bigint,
  media_total_bytes bigint,
  storage_updated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table vsd_hub.app_configs enable row level security;
drop policy if exists "admin manage app configs" on vsd_hub.app_configs;
create policy "admin manage app configs" on vsd_hub.app_configs
  for all using (vsd_hub.is_hub_admin())
  with check (vsd_hub.is_hub_admin());

-- Return table names only to approved admins. No dynamic SQL is used.
create or replace function vsd_hub.list_schema_tables(p_schema_name text)
returns table(table_name text)
language plpgsql stable security definer
set search_path = vsd_hub, public, pg_temp
as $$
begin
  if not vsd_hub.is_hub_admin() then
    raise exception 'Administrator access required';
  end if;
  if p_schema_name is null or length(trim(p_schema_name)) = 0
     or p_schema_name in ('information_schema', 'pg_catalog') then
    raise exception 'Invalid schema name';
  end if;
  return query
    select t.table_name::text
    from information_schema.tables t
    where t.table_schema = p_schema_name
      and t.table_type = 'BASE TABLE'
    order by t.table_name;
end;
$$;
revoke all on function vsd_hub.list_schema_tables(text) from public;
grant execute on function vsd_hub.list_schema_tables(text) to authenticated;
