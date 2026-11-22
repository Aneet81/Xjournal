-- No permit is seeded. An operator arms an explicitly approved test separately.
create table journal_private.talk_test_permits (
    id uuid primary key,
    owner_id uuid not null references auth.users(id) on delete cascade,
    expires_at timestamptz not null,
    mode text not null check (mode in ('verify', 'live')),
    auth_session_id uuid,
    talk_id uuid,
    setup_claimed_at timestamptz,
    setup_ready_at timestamptz,
    organization_claimed_at timestamptz
);
alter table journal_private.talk_test_permits enable row level security;
revoke all on table journal_private.talk_test_permits from public, anon, authenticated, service_role;

create function public.claim_talk_test_operation(
    p_attempt uuid, p_owner uuid, p_auth_session uuid, p_talk uuid, p_operation text, p_mode text
) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
    if p_auth_session is null or p_talk is null then return false; end if;
    -- Take the row lock before reading the clock, including after a competing transaction.
    perform 1 from journal_private.talk_test_permits where id = p_attempt and owner_id = p_owner and mode = p_mode for update;
    if not found then return false; end if;
    if p_operation = 'setup' then
        update journal_private.talk_test_permits
        set auth_session_id = p_auth_session, talk_id = p_talk, setup_claimed_at = statement_timestamp()
        where id = p_attempt and owner_id = p_owner and expires_at > clock_timestamp()
          and setup_claimed_at is null;
    elsif p_operation = 'ready' then
        update journal_private.talk_test_permits
        set setup_ready_at = statement_timestamp()
        where id = p_attempt and owner_id = p_owner and expires_at > clock_timestamp()
          and auth_session_id = p_auth_session and talk_id = p_talk
          and setup_claimed_at is not null and setup_ready_at is null;
    elsif p_operation = 'organize' then
        update journal_private.talk_test_permits
        set organization_claimed_at = statement_timestamp()
        where id = p_attempt and owner_id = p_owner and expires_at > clock_timestamp()
          and auth_session_id = p_auth_session and talk_id = p_talk
          and setup_ready_at is not null and organization_claimed_at is null;
    else
        return false;
    end if;
    return found;
end;
$$;
revoke all on function public.claim_talk_test_operation(uuid,uuid,uuid,uuid,text,text) from public, anon, authenticated, service_role;
grant execute on function public.claim_talk_test_operation(uuid,uuid,uuid,uuid,text,text) to service_role;
