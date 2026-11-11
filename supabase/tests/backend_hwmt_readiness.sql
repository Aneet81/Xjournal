begin;
do $$begin
 if not has_table_privilege('service_role','public.session_contributions','SELECT')
   or has_table_privilege('service_role','public.session_contributions','INSERT,UPDATE,DELETE') then
  raise exception 'Worker receipt privileges exceed read-only readiness requirement';
 end if;
end $$;

insert into auth.users values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','test@example.com',now()),('88888888-8888-4888-8888-888888888888','other@example.com',now());
-- Synthetic owner only. No production identity or credential.
update auth.users set email='owner@example.test' where id='aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa';
insert into journal_private.owner_emails values('owner@example.test');
insert into public.journal_entries(user_id,record_key,day_key,payload) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-09','2026-11-09','{"dayKey":"2026-11-09","journal":"Synthetic saved day."}');
insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2026-11-09','AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA','{"schemaVersion":4,"conversationID":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","revision":1,"dayKey":"2026-11-09","startedAt":815000000,"endedAt":815000010,"state":"interrupted","transcript":"User: I walked."}',1);
insert into public.daily_findings(user_id,record_key,day_key,payload,revision)
 values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-09','2026-11-09',
 '{"date":815000000,"createdAt":815000000,"health":"","wealth":"","mood":"","time":"","hwmt":{"version":1,"owner":"account:AAAAAAAA-1111-4111-8111-AAAAAAAAAAAA","epoch":0,"displayEpoch":0,"enrolledSessions":[],"legacy":{"health":"","wealth":"","mood":"","time":""},"batches":[],"heldJobs":[],"reviewRequired":false}}',1);
insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day,updated_at,ai_consent_version,ai_consent_at,ai_consent_id) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true,true,1320,'America/New_York',1200,'2026-11-09',now(),1,'2026-11-01 00:00:00+00',gen_random_uuid());

-- Pending interrupted source must not be leased, and does not block another day.

insert into public.journal_entries(user_id,record_key,day_key,payload) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-10','2026-11-10','{"journal":"Later day"}');
insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2026-11-10','BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB','{"schemaVersion":4,"conversationID":"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB","revision":1,"dayKey":"2026-11-10","startedAt":815100000,"endedAt":815100010,"state":"ended","transcript":"User: Later words."}',1);
do $$declare c jsonb;begin
 c:=public.claim_hwmt_backend('2026-11-11 04:00+00');
 if c#>>'{job,day_key}' is distinct from '2026-11-10' then raise exception 'Unsettled recovery blocked later day';end if;
 perform public.finish_hwmt_backend((c#>>'{job,user_id}')::uuid,c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'held',null,'synthetic');
 if public.claim_hwmt_backend('2026-11-11 04:00+00') is not null then raise exception 'Unsettled recovery claimed';end if;
end $$;
-- A different owner's matching session ID/receipt cannot finalize this owner's source.
insert into public.journal_entries(user_id,record_key,day_key,payload) values('88888888-8888-4888-8888-888888888888','2026-11-09','2026-11-09','{}');
insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
select '88888888-8888-4888-8888-888888888888',record_key,day_key,conversation_key,payload,revision from public.session_conversations where day_key='2026-11-09';
insert into public.session_contributions(user_id,record_key,day_key,conversation_key,source_revision,payload)
values('88888888-8888-4888-8888-888888888888','AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA','2026-11-09','AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',1,'{"conversationID":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","dayKey":"2026-11-09","createdAt":815000010,"sections":"","userWords":"","sourceRevision":1}');
do $$begin
 if public.claim_hwmt_backend('2026-11-11 04:00+00') is not null then raise exception 'Other owner receipt released source';end if;
end $$;
-- An older worker lease cannot commit before recovery acknowledgement either.
insert into public.hwmt_backend_jobs(user_id,day_key,id,state,lease,lease_until,finding_revision)
values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','2026-11-09',repeat('f',64),'running','dddddddd-dddd-4ddd-8ddd-dddddddddddd',now()+interval '3 minutes',1);
update public.hwmt_backend_jobs set ai_consent_id=(select ai_consent_id from public.hwmt_backend_settings where user_id=hwmt_backend_jobs.user_id) where ai_consent_id is null;
insert into public.hwmt_backend_sources values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',repeat('f',64),'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',1);
do $$begin
 if public.finish_hwmt_backend('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',repeat('f',64),'dddddddd-dddd-4ddd-8ddd-dddddddddddd','complete','{}') then raise exception 'Old lease committed unfinished recovery';end if;
 if not exists(select 1 from public.hwmt_backend_jobs where error_code='recovery_pending' and state='waiting') then raise exception 'Recovery wait not recoverable';end if;
end $$;
-- Recovery appends while no receipt exists. Neither closed revision is final yet.
update public.session_conversations set revision=2,payload=jsonb_set(jsonb_set(payload,'{revision}','2'),'{transcript}','"User: I walked.\nI felt calm."') where user_id='aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa' and day_key='2026-11-09';
do $$begin
 if public.claim_hwmt_backend('2026-11-11 04:00+00') is not null then raise exception 'Unacknowledged recovered revision accepted';end if;
end $$;
insert into public.session_contributions(user_id,record_key,day_key,conversation_key,source_revision,payload)
values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA','2026-11-09','AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA',2,'{"conversationID":"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA","dayKey":"2026-11-09","createdAt":815000010,"sections":"","userWords":"","sourceRevision":2}');
do $$declare c jsonb;begin
 c:=public.claim_hwmt_backend('2026-11-11 04:00+00');
 if c#>>'{job,day_key}' is distinct from '2026-11-09' or c#>>'{sessions,0,revision}'<>'2' then raise exception 'Final recovered revision unavailable';end if;
 if public.claim_hwmt_backend('2026-11-11 04:00+00') is not null then raise exception 'Concurrent recovery claim duplicated';end if;
 perform public.finish_hwmt_backend((c#>>'{job,user_id}')::uuid,c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'held',null,'synthetic');
end $$;
rollback;
