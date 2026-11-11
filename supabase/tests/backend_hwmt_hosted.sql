-- Rollback-only hosted acceptance. No model call. Every mutation is synthetic/owner-scoped.
begin;
do $$begin
 if exists(select 1 from public.hwmt_backend_settings) or exists(select 1 from public.hwmt_backend_jobs) then raise exception 'Hosted gate requires inactive owner schedules';end if;
end $$;
insert into auth.users(id,email,email_confirmed_at) values('77777777-7777-4777-8777-777777777777','hwmt-hosted-synthetic@example.invalid',now());
insert into journal_private.owner_emails values('hwmt-hosted-synthetic@example.invalid');
insert into public.journal_entries(user_id,record_key,day_key,payload) values('77777777-7777-4777-8777-777777777777','2026-11-09','2026-11-09','{"dayKey":"2026-11-09","journal":"Synthetic runner acceptance."}');
insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
 values('77777777-7777-4777-8777-777777777777','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-09','AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',
 '{"schemaVersion":4,"conversationID":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","revision":1,"dayKey":"2026-11-09","startedAt":815000000,"endedAt":815000010,"state":"ended","transcript":"User: I walked."}',1);
insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day,updated_at,ai_consent_version,ai_consent_at,ai_consent_id) values('77777777-7777-4777-8777-777777777777',true,true,1320,'America/New_York',1200,'2026-11-09',now(),1,'2026-11-01 00:00:00+00',gen_random_uuid());
do $$declare c jsonb;p jsonb;begin
 c:=public.claim_hwmt_backend('2026-11-10 03:01:00+00');
 if not (c->>'due')::boolean then raise exception 'Selected time not eligible';end if;
 if public.claim_hwmt_backend('2026-11-10 03:01:00+00') is not null then raise exception 'Concurrent lease accepted';end if;
 perform public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'waiting');
 if exists(select 1 from public.hwmt_backend_jobs where user_id='77777777-7777-4777-8777-777777777777' and lease_until>now()+interval '1 second') then raise exception 'Clock wait inherits failure backoff';end if;
 c:=public.claim_hwmt_backend('2026-11-10 03:01:00+00');
 p:=jsonb_build_object('date',815000000,'createdAt',815000020,'health','','wealth','','mood','','time','',
 'hwmt',jsonb_build_object('version',1,'owner','account:77777777-7777-4777-8777-777777777777','epoch',0,'displayEpoch',0,'enrolledSessions','[]'::jsonb,
 'legacy',jsonb_build_object('health','','wealth','','mood','','time',''),'heldJobs','[]'::jsonb,'reviewRequired',false,
 'batches',jsonb_build_array(jsonb_build_object('id',c#>>'{job,id}','day','2026-11-09','owner','account:77777777-7777-4777-8777-777777777777','epoch',0,'createdAt',815000020,'sourceRanges','[]'::jsonb,'userWords',2,'findings','[]'::jsonb,'model','gpt-6-luna','previousBatchIDs','[]'::jsonb,'contextComplete',true))));
 if not public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'complete',p) then raise exception 'Commit rejected';end if;
 if public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'complete',p) then raise exception 'Replay applied twice';end if;
 if public.claim_hwmt_backend('2026-11-10 03:01:00+00') is not null then raise exception 'Completed source counted twice';end if;
end $$;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"77777777-7777-4777-8777-777777777777"}',true);
do $$begin
 if not exists(select 1 from public.hwmt_backend_jobs) then raise exception 'Owner read failed';end if;
 begin perform public.claim_hwmt_backend();raise exception 'Worker exposed';exception when insufficient_privilege then null;end;
 begin update public.daily_findings set payload=payload where user_id=auth.uid();raise exception 'Old writer accepted';exception when serialization_failure then null;end;
end $$;
select set_config('request.jwt.claims','{"sub":"88888888-8888-4888-8888-888888888888"}',true);
do $$begin if exists(select 1 from public.hwmt_backend_jobs) then raise exception 'Nonowner leak';end if;end $$;
reset role;
rollback;
select jsonb_build_object('synthetic_user_remains',exists(select 1 from auth.users where id='77777777-7777-4777-8777-777777777777'),'settings',(select count(*) from public.hwmt_backend_settings),'jobs',(select count(*) from public.hwmt_backend_jobs)) as verification;
