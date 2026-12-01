begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('77777777-7777-4777-8777-777777777777','unified-recovery@example.invalid',now()),
 ('88888888-8888-4888-8888-888888888888','unified-other@example.invalid',now());
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"77777777-7777-4777-8777-777777777777","role":"authenticated"}',true);
do $$
declare cfg jsonb; consent uuid;
begin
 cfg:=public.prepare_journal_recovery(1439,'UTC',1200,1);
 consent:=(cfg->>'ai_consent_id')::uuid;
 if (cfg->>'managed')::boolean or (cfg->>'enabled')::boolean or not (cfg->>'local_recovery_pending')::boolean or consent is null then raise exception 'Recovery not paused with consent';end if;
 if (public.prepare_journal_recovery(1439,'UTC',1200,1)->>'ai_consent_id')::uuid<>consent then raise exception 'Retry replaced consent';end if;
 begin
  perform public.set_hwmt_schedule_consent(true,1439,'UTC',1200,1);
  raise exception 'Ordinary scheduling bypassed recovery';
 exception when raise_exception then if sqlerrm='Ordinary scheduling bypassed recovery' then raise;end if;end;
 begin
  perform public.complete_journal_recovery(gen_random_uuid());
  raise exception 'Stale consent completed recovery';
 exception when insufficient_privilege then null;end;
 cfg:=public.complete_journal_recovery(consent);
 if not (cfg->>'managed')::boolean or not (cfg->>'enabled')::boolean or (cfg->>'local_recovery_pending')::boolean then raise exception 'Recovery did not complete';end if;
 if public.complete_journal_recovery(consent)<>cfg then raise exception 'Completion replay changed result';end if;
 -- The old source remains immutable and readable; no existing record is rewritten by handover.
 perform public.checkpoint_session_conversation(jsonb_build_object('schemaVersion',4,'conversationID','99999999-9999-4999-8999-999999999999','revision',1,'dayKey','2026-11-28','startedAt',100,'endedAt',110,'state','ended','transcript','User: Synthetic retained text.'),0);
end $$;
select set_config('request.jwt.claims','{"sub":"88888888-8888-4888-8888-888888888888","role":"authenticated"}',true);
do $$begin
 if exists(select 1 from public.hwmt_backend_settings) then raise exception 'Other account saw recovery settings';end if;
 begin
  perform public.complete_journal_recovery('33333333-3333-4333-8333-333333333333');
  raise exception 'Other account completed recovery';
 exception when no_data_found then null;end;
 perform public.prepare_journal_recovery(1439,'UTC',1200,1);
 -- Withdrawal must remain possible during the paused migration, with all stored work kept.
 perform public.set_hwmt_schedule_consent(false,1439,'UTC',1200,null);
 perform public.set_hwmt_schedule_consent(false,1439,'UTC',1200,null);
 if exists(select 1 from public.hwmt_backend_settings where ai_consent_id is not null or local_recovery_pending) then raise exception 'Withdrawal retained authority';end if;
end $$;
reset role;
set local role service_role;
do $$
declare first jsonb; second jsonb; a uuid; b uuid; completed jsonb:='{"status":"completed","id":"synthetic"}'::jsonb;
begin
 first:=public.reserve_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1);a:=(first->>'claim')::uuid;
 if public.reserve_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1)->>'status'<>'pending' then raise exception 'Unknown outcome was retried';end if;
 if public.fail_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1,gen_random_uuid()) then raise exception 'Wrong claim marked retryable';end if;
 if not public.fail_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1,a) then raise exception 'Known failure not retryable';end if;
 second:=public.reserve_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1);b:=(second->>'claim')::uuid;
 if b is null or b=a then raise exception 'Retry did not rotate claim';end if;
 if public.complete_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1,a,completed) then raise exception 'Old result overwrote retry';end if;
 if not public.complete_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1,b,completed) then raise exception 'Retry result lost';end if;
 if public.fail_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1,b) then raise exception 'Completed result was released';end if;
 if public.reserve_talk_organization('77777777-7777-4777-8777-777777777777','99999999-9999-4999-8999-999999999999',1)->'result'<>completed then raise exception 'Completed result not replayed';end if;
end $$;
reset role;
rollback;
select 'PASS unified consent handover, account isolation, withdrawal and retry claims';

-- Completed local source adoption must permit subsequent Talk and typed work in the deployed worker.
begin;
insert into auth.users(id,email,email_confirmed_at) values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','unified-adoption@example.invalid',now());
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","role":"authenticated"}',true);
do $$
declare owner_id uuid:=auth.uid(); d date:=(now() at time zone 'UTC')::date; sid text:='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; cfg jsonb; manifest jsonb; before_payload jsonb; target text;
begin
 cfg:=public.prepare_journal_recovery(0,'UTC',1200,1);
 insert into public.journal_entries(user_id,record_key,day_key,payload) values(owner_id,d::text,d,jsonb_build_object('dayKey',d::text,'journal','Synthetic retained original.'));
 perform public.checkpoint_session_conversation(jsonb_build_object('schemaVersion',4,'conversationID',sid,'revision',1,'dayKey',d::text,'startedAt',100,'endedAt',110,'state','ended','transcript','User: Synthetic retained original.'),0);
 before_payload:=jsonb_build_object('date',100,'createdAt',100,'health','','wealth','','mood','','time','','hwmt',jsonb_build_object('version',1,'owner','account:'||owner_id::text,'epoch',0,'displayEpoch',0,'enrolledSessions',jsonb_build_array(sid),'legacy',jsonb_build_object('health','','wealth','','mood','','time',''),'batches',jsonb_build_array(jsonb_build_object('id',repeat('a',64),'sourceRanges',jsonb_build_array(jsonb_build_object('sessionID',sid,'revision',1)))),'heldJobs','[]'::jsonb,'reviewRequired',false));
 insert into public.daily_findings(user_id,record_key,day_key,payload,revision) values(owner_id,d::text,d,before_payload,1);
 manifest:=jsonb_build_array(jsonb_build_object('session_id',sid,'source_revision',1,'day_key',d::text));
 begin
  perform public.complete_journal_recovery((cfg->>'ai_consent_id')::uuid,jsonb_build_array(jsonb_build_object('session_id',sid,'day_key',d::text)));
  raise exception 'Missing revision adopted';
 exception when raise_exception then if sqlerrm='Missing revision adopted' then raise;end if;end;
 begin
  perform public.complete_journal_recovery((cfg->>'ai_consent_id')::uuid,jsonb_build_array(jsonb_build_object('session_id',sid,'source_revision',null,'day_key',d::text)));
  raise exception 'Null revision adopted';
 exception when raise_exception then if sqlerrm='Null revision adopted' then raise;end if;end;
 begin
  perform public.complete_journal_recovery((cfg->>'ai_consent_id')::uuid,jsonb_build_array(jsonb_build_object('session_id',sid,'source_revision',1,'day_key',(d+1)::text)));
  raise exception 'Wrong day adopted';
 exception when no_data_found then null;end;
 begin
  perform public.complete_journal_recovery((cfg->>'ai_consent_id')::uuid,'[]');
  raise exception 'Missing source adopted';
 exception when raise_exception then if sqlerrm='Missing source adopted' then raise;end if;end;
 if exists(select 1 from public.hwmt_backend_jobs where user_id=owner_id) then raise exception 'Rejected manifest left jobs';end if;
 foreach target in array array['continuationTarget','replacementTarget'] loop
  update public.daily_findings set payload=jsonb_set(before_payload,array['hwmt',target],'[]') where user_id=owner_id and day_key=d;
  begin
   perform public.complete_journal_recovery((cfg->>'ai_consent_id')::uuid,manifest);
   raise exception 'Unfinished target adopted';
  exception when raise_exception then if sqlerrm='Unfinished target adopted' then raise;end if;end;
 end loop;
 update public.daily_findings set payload=before_payload where user_id=owner_id and day_key=d;
 cfg:=public.complete_journal_recovery((cfg->>'ai_consent_id')::uuid,manifest);
 if (select count(*) from public.hwmt_backend_sources where user_id=owner_id and session_key=sid)<>1 then raise exception 'Retained source not adopted';end if;
 if (select payload from public.daily_findings where user_id=owner_id and day_key=d)<>before_payload then raise exception 'Adoption rewrote findings';end if;
 perform public.checkpoint_session_conversation(jsonb_build_object('schemaVersion',4,'conversationID','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','revision',1,'dayKey',d::text,'startedAt',120,'endedAt',130,'state','ended','transcript','User: A later synthetic conversation.'),0);
 update public.journal_entries set payload=payload||jsonb_build_object('typedSources',jsonb_build_array(jsonb_build_object('id','cccccccc-cccc-4ccc-8ccc-cccccccccccc','text','A later original typed addition.','createdAt',120))) where user_id=owner_id and day_key=d;
end $$;
reset role;
set local role service_role;
do $$declare c jsonb;begin
 c:=public.claim_hwmt_backend(now()+interval '2 days');
 if c is null or c#>>'{job,state}'<>'running' then raise exception 'New work held after adoption';end if;
 if jsonb_array_length(c->'sessions')<>1 or c#>>'{sessions,0,key}'<>'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' then raise exception 'Consumed local source was reanalyzed';end if;
 if jsonb_array_length(c->'typedJournal')<>1 then raise exception 'New typed work lost after adoption';end if;
end $$;
reset role;
rollback;
select 'PASS retained source adoption and subsequent deployed-worker Talk/typed admission';

-- A pending deletion cannot create/regrant analysis consent.
begin;
insert into auth.users(id,email,email_confirmed_at) values('dddddddd-dddd-4ddd-8ddd-dddddddddddd','deleting@example.invalid',now());
insert into journal_internal.account_deletions(user_id,request_id) values('dddddddd-dddd-4ddd-8ddd-dddddddddddd',gen_random_uuid());
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"dddddddd-dddd-4ddd-8ddd-dddddddddddd","role":"authenticated"}',true);
do $$begin
 begin
  perform public.prepare_journal_recovery(1439,'UTC',1200,1);
  raise exception 'Deletion allowed preparation';
 exception when raise_exception then if sqlerrm='Deletion allowed preparation' then raise;end if;end;
 if exists(select 1 from public.hwmt_backend_settings) then raise exception 'Deletion created settings';end if;
end $$;
reset role;
rollback;
select 'PASS pending deletion denies recovery preparation';
