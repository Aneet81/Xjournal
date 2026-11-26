create table public.personal_layouts (
    user_id uuid primary key references auth.users(id) on delete cascade,
    revision uuid not null,
    version integer not null check (version > 0),
    layout jsonb not null check (jsonb_typeof(layout) = 'object' and octet_length(layout::text) <= 8192)
);
alter table public.personal_layouts enable row level security;
revoke all on public.personal_layouts from public, anon, authenticated;
grant select, insert on public.personal_layouts to authenticated;
grant update (revision, version, layout) on public.personal_layouts to authenticated;
create policy layout_read on public.personal_layouts for select to authenticated
    using (user_id = (select auth.uid()) and (select public.is_journal_owner()));
create policy layout_create on public.personal_layouts for insert to authenticated
    with check (user_id = (select auth.uid()) and (select public.is_journal_owner()));
create policy layout_replace on public.personal_layouts for update to authenticated
    using (user_id = (select auth.uid()) and (select public.is_journal_owner())) with check (user_id = (select auth.uid()) and (select public.is_journal_owner()));
