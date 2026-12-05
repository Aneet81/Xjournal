-- LOCAL ROLLBACK CANDIDATE ONLY. Requires separate hosted approval.
-- Restore only the prior function; never alter counters, limits or usage.
begin;
create or replace function public.claim_orphan_journal_call(p_controller uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare c journal_private.call_controls;
begin
 if not exists(select 1 from journal_private.service_instances where id=p_controller and kind='watchdog' and heartbeat>now()-interval '30 seconds') then return null;end if;
 select * into c from journal_private.call_controls where state not in ('closed','rejected') and heartbeat<now()-interval '45 seconds'
 and (controller=p_controller or (select host_group from journal_private.service_instances where id=controller)<>(select host_group from journal_private.service_instances where id=p_controller)) order by heartbeat for update skip locked limit 1;
 if not found then return null;end if;
 update journal_private.call_controls set controller=p_controller,claim=gen_random_uuid(),heartbeat=now(),state=case when provider_id is null then 'unknown' else 'closing' end where user_id=c.user_id and talk_id=c.talk_id returning * into c;
 return to_jsonb(c);
end $$;
commit;
