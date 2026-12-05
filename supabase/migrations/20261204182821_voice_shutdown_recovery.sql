-- LOCAL CANDIDATE ONLY. Requires separate owner approval before hosted application.
-- Replaces one existing claim function; no tables, grants, limits or usage changes.
begin;
create or replace function public.claim_orphan_journal_call(p_controller uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 if not exists(select 1 from journal_private.service_instances where id=p_controller and kind='watchdog' and heartbeat>now()-interval '30 seconds') then return null;end if;
 select calls.* into c from journal_private.call_controls calls
 join journal_private.service_instances previous on previous.id=calls.controller
 join journal_private.service_instances claimant on claimant.id=p_controller
 where calls.state not in ('closed','rejected')
 and (calls.heartbeat<now()-interval '45 seconds'
      or (previous.kind='supervisor' and calls.voice_deadline<=clock_timestamp()))
 and (calls.controller=p_controller or previous.host_group<>claimant.host_group
      or (previous.kind='watchdog' and previous.heartbeat<=now()-interval '30 seconds'))
 order by calls.voice_deadline nulls last,calls.heartbeat
 for update of calls skip locked limit 1;
 if not found then return null;end if;
 update journal_private.call_controls set controller=p_controller,claim=gen_random_uuid(),heartbeat=now(),state=case when provider_id is null then 'unknown' else 'closing' end where user_id=c.user_id and talk_id=c.talk_id returning * into c;
 return to_jsonb(c);
end $$;
commit;
