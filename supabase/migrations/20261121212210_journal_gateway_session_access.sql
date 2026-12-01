-- Isolated candidate only: requires separate schema review/tests and explicit production approval.
-- No table/row changes. Auth/PostgREST verifies the JWT signature before this no-argument RPC.
create or replace function journal_private.gateway_session_access() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid(); claims jsonb:=auth.jwt(); sid uuid; token_exp double precision; until_time timestamptz;
begin
 if uid is null or not coalesce(public.is_journal_owner(),false) then return null; end if;
 if coalesce(claims->>'session_id','') !~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
    or coalesce(claims->>'exp','') !~ '^[0-9]{1,12}$' then return null; end if;
 sid:=(claims->>'session_id')::uuid; token_exp:=(claims->>'exp')::double precision;
 select least(to_timestamp(token_exp),coalesce(s.not_after,'infinity'::timestamptz)) into until_time
 from auth.sessions s join auth.users u on u.id=s.user_id
 where s.id=sid and s.user_id=uid and u.deleted_at is null and u.email_confirmed_at is not null
   and (u.banned_until is null or u.banned_until<=now());
 if until_time is null or until_time<=now() then return null; end if;
 return jsonb_build_object('owner',uid::text,'sessionID',sid::text,'expiresAt',floor(extract(epoch from until_time)*1000)::bigint);
end $$;
revoke all on function journal_private.gateway_session_access() from public,anon,authenticated,service_role;
create or replace function public.journal_gateway_access() returns jsonb
language sql stable security definer set search_path='' as $$ select journal_private.gateway_session_access() $$;
revoke all on function public.journal_gateway_access() from public,anon,service_role;
grant execute on function public.journal_gateway_access() to authenticated;
-- Supabase Auth schema/column compatibility, grants and security-definer owner must be verified
-- against a disposable actual PostgreSQL/Auth harness before this can be a deployment migration.
