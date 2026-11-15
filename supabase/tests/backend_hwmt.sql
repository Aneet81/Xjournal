begin;
insert into auth.users values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','test@example.com',now()),('88888888-8888-4888-8888-888888888888','other@example.com',now());
-- Synthetic owner only. No production identity or credential.
update auth.users set email='owner@example.test' where id='aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa';
insert into journal_private.owner_emails values('owner@example.test');
insert into public.journal_entries(user_id,record_key,day_key,payload) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-09','2026-11-09','{"dayKey":"2026-11-09","journal":"Synthetic saved day."}');
insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-09','AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA','{"schemaVersion":4,"conversationID":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","revision":1,"dayKey":"2026-11-09","startedAt":815000000,"endedAt":815000010,"state":"ended","transcript":"User: I walked."}',1);
insert into public.daily_findings(user_id,record_key,day_key,payload,revision)
 values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-09','2026-11-09',
 '{"date":815000000,"createdAt":815000000,"health":"","wealth":"","mood":"","time":"","hwmt":{"version":1,"owner":"account:AAAAAAAA-1111-4111-8111-AAAAAAAAAAAA","epoch":0,"displayEpoch":0,"enrolledSessions":[],"legacy":{"health":"","wealth":"","mood":"","time":""},"batches":[],"heldJobs":[],"reviewRequired":false}}',1);
insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day,updated_at,ai_consent_version,ai_consent_at,ai_consent_id) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true,true,1320,'America/New_York',1200,'2026-11-09',now(),1,'2026-11-01 00:00:00+00',gen_random_uuid());
do $$declare c jsonb;again jsonb;begin
 c:=public.claim_hwmt_backend('2026-11-10 02:59:00+00');
 if c is null or (c->>'due')::boolean then raise exception 'Before selected time must wait';end if;
 again:=public.claim_hwmt_backend('2026-11-10 03:00:00+00');if again is not null then raise exception 'Concurrent lease accepted';end if;
 perform public.finish_hwmt_backend((c#>>'{job,user_id}')::uuid,c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'waiting');
 if exists(select 1 from public.hwmt_backend_jobs where state='waiting' and lease_until>now()+interval '1 second') then raise exception 'Ordinary waiting delays the selected clock';end if;
 -- Expire backoff only in this synthetic transaction.
 update public.hwmt_backend_jobs set lease_until='2026-11-10 03:00:00+00';
 c:=public.claim_hwmt_backend('2026-11-10 03:01:00+00');if not (c->>'due')::boolean then raise exception 'After selected time not due';end if;
 if public.finish_hwmt_backend((c#>>'{job,user_id}')::uuid,c#>>'{job,id}',gen_random_uuid(),'waiting') then raise exception 'Stale lease accepted';end if;
 perform public.finish_hwmt_backend((c#>>'{job,user_id}')::uuid,c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'held',null,'synthetic_hold');
end $$;
do $$declare c jsonb; k int;begin
 update public.hwmt_backend_jobs set state='running',attempts=5,lease_until='2026-11-10 03:00:00+00';
 if public.claim_hwmt_backend('2026-11-10 03:01:00+00') is not null then raise exception 'Crashed worker retry limit bypassed';end if;
 if not exists(select 1 from public.hwmt_backend_jobs where state='held' and error_code='retry_limit') then raise exception 'Retry limit not visible';end if;
 update public.hwmt_backend_jobs set state='waiting',attempts=1,lease_until='2026-11-10 03:00:00+00';
 for k in 1..7 loop
  c:=public.claim_hwmt_backend('2026-11-10 03:01:00+00');
  if c is null then raise exception 'Short waiting job starved after retries';end if;
  perform public.finish_hwmt_backend((c#>>'{job,user_id}')::uuid,c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'waiting');
  update public.hwmt_backend_jobs set lease_until='2026-11-10 03:00:00+00';
 end loop;
 c:=public.claim_hwmt_backend('2026-11-10 03:01:00+00');
 update public.session_conversations set revision=2,payload=jsonb_set(payload,'{revision}','2');
 if public.finish_hwmt_backend((c#>>'{job,user_id}')::uuid,c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'complete','{}') then raise exception 'Changed source accepted';end if;
 if not exists(select 1 from public.hwmt_backend_jobs where error_code='source_changed' and state='held') then raise exception 'Changed source not visible';end if;
end $$;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa"}',true);
do $$begin
 if not exists(select 1 from public.hwmt_backend_settings) then raise exception 'Owner cannot read own schedule';end if;
 if (public.set_hwmt_schedule(true,1320,'America/New_York',1200)->>'minute_of_day')::int<>1320 then raise exception 'Schedule save failed';end if;
 begin perform public.set_hwmt_schedule(true,1440,'America/New_York',1200);raise exception 'Invalid clock accepted';exception when invalid_parameter_value then null;end;
 begin perform public.set_hwmt_schedule(true,1320,'Invalid/Zone',1200);raise exception 'Invalid zone accepted';exception when invalid_parameter_value then null;end;
 begin insert into public.daily_findings(user_id,record_key,day_key,payload) values(auth.uid(),'2026-11-09','2026-11-09','{}');raise exception 'Old analyzer accepted';exception when serialization_failure then null;end;
end $$;
reset role;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"88888888-8888-4888-8888-888888888888"}',true);
do $$begin
 if exists(select 1 from public.hwmt_backend_settings) or exists(select 1 from public.hwmt_backend_jobs) then raise exception 'Owner isolation failed';end if;
 begin perform public.claim_hwmt_backend();raise exception 'Worker exposed';exception when insufficient_privilege then null;end;
 begin perform public.finish_hwmt_backend('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','x',gen_random_uuid(),'complete');raise exception 'Worker exposed';exception when insufficient_privilege then null;end;
end $$;
reset role;
rollback;
