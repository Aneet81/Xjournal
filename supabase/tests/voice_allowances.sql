begin;
-- Synthetic users only, each with a current real owner/session/consent relationship.
insert into auth.users select md5('voice-owner-'||n)::uuid,'voice-'||n||'@example.invalid',now() from generate_series(1,32) n;
insert into auth.sessions select md5('voice-login-'||n)::uuid,md5('voice-owner-'||n)::uuid,null from generate_series(1,32) n;
insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id)
 select md5('voice-owner-'||n)::uuid,true,1439,'UTC',1200,current_date,1,now(),md5('voice-consent-'||n)::uuid from generate_series(1,32) n;
update journal_private.service_control set allow_new=true;
select public.touch_journal_service(md5('primary')::uuid,'supervisor','region-a');
select public.touch_journal_service(md5('watchdog')::uuid,'watchdog','region-b');
set local role service_role;
do $$declare c jsonb; budget integer;begin
 c:=public.begin_journal_call(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,md5('voice-login-1')::uuid,md5('voice-consent-1')::uuid,md5('primary')::uuid,repeat('d',64),true);
 if c->>'voice_reservation' is null or (c->>'voice_deadline')::timestamptz>clock_timestamp()+interval '600 seconds' then raise exception 'Missing bounded quota reservation';end if;
 if not public.update_journal_call(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,(c->>'claim')::uuid,'provider','voice_synthetic_one') then raise exception 'Known provider missing';end if;
 perform set_config('test.voice.claim',c->>'claim',true);
end $$;
reset role;
-- Expiry is enforced independently of the phone heartbeat and of the Node timer.
update journal_private.call_controls set voice_deadline=clock_timestamp()-interval '1 second';
-- Fix the synthetic spent-grant fixture at600 even if the test runs just before UTC midnight.
update journal_private.talk_voice_reservations set reserved_seconds=600;
set local role service_role;
do $$begin
 if (public.journal_call_state(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,current_setting('test.voice.claim')::uuid)->>'valid')::boolean then raise exception 'Expired quota valid';end if;
 if public.update_journal_call(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,current_setting('test.voice.claim')::uuid,'touch') then raise exception 'Expired quota renewed';end if;
 if not public.record_journal_call_terminal(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,'voice_synthetic_one',null) then raise exception 'No-usage closure missing';end if;
 begin
  perform public.begin_journal_call(md5('voice-owner-1')::uuid,md5('voice-talk-2')::uuid,md5('voice-login-1')::uuid,md5('voice-consent-1')::uuid,md5('primary')::uuid,repeat('e',64),true);
  raise exception 'Exhausted owner admitted';
 exception when raise_exception then if sqlerrm<>'Daily voice allowance unavailable' then raise;end if;end;
 if not public.record_journal_call_terminal(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,'voice_synthetic_one',10) then raise exception 'Late authoritative usage missing';end if;
 if public.record_journal_call_terminal(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,'voice_synthetic_one',5) then raise exception 'Final charge decreased';end if;
end $$;
reset role;
do $$begin
 if not exists(select 1 from journal_private.talk_voice_reservations where owner_id=md5('voice-owner-1')::uuid and used_seconds=10) then raise exception 'Unused allowance not recovered';end if;
end $$;
-- Corrected final usage above the granted amount must not leave an earlier settlement usable.
savepoint anomaly;
set local role service_role;
select public.record_journal_call_terminal(md5('voice-owner-1')::uuid,md5('voice-talk-1')::uuid,'voice_synthetic_one',700);
do $$begin
 if public.reserve_talk_voice(md5('voice-owner-32')::uuid,md5('anomaly-block')::uuid)->>'status'<>'denied' then raise exception 'Corrected overgrant allowed new global work';end if;
end $$;
reset role;
do $$begin
 if not exists(select 1 from journal_private.call_controls where voice_budget_hold) or not exists(select 1 from journal_private.talk_voice_reservations where owner_id=md5('voice-owner-1')::uuid and used_seconds is null) then raise exception 'Anomaly did not retain durable hold';end if;
end $$;
rollback to anomaly;
-- Fill the same global pool with prior real-structure settled reservations, no provider call.
insert into journal_private.talk_voice_reservations(owner_id,talk_id,budget_day,reserved_seconds,used_seconds,deadline)
 select md5('voice-owner-'||n)::uuid,md5('past-voice-'||n)::uuid,(clock_timestamp() at time zone 'UTC')::date,600,600,clock_timestamp() from generate_series(2,31) n;
set local role service_role;
do $$begin
 begin
  perform public.begin_journal_call(md5('voice-owner-32')::uuid,md5('voice-talk-32')::uuid,md5('voice-login-32')::uuid,md5('voice-consent-32')::uuid,md5('primary')::uuid,repeat('f',64),true);
  raise exception 'Global exhausted pool admitted';
 exception when raise_exception then if sqlerrm<>'Daily voice allowance unavailable' then raise;end if;end;
 if (public.journal_service_readiness()->>'dailyVoiceSecondsPerUser')::integer<>600 or (public.journal_service_readiness()->>'dailyVoiceSecondsShared')::integer<>18000 then raise exception 'Policy metadata mismatch';end if;
end $$;
reset role;
rollback;
select 'PASS shared voice reservation, deadline, conservative unknown charge, final usage and global denial';
