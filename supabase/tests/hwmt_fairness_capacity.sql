-- Synthetic rollback-only contracts: fairness, frozen cohorts and guarded continuation.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('77777777-7777-4777-8777-777777777777','capacity-a@example.invalid',now()),
 ('88888888-8888-4888-8888-888888888888','capacity-b@example.invalid',now());
insert into journal_private.owner_emails values('capacity-a@example.invalid'),('capacity-b@example.invalid');
insert into public.journal_entries(user_id,record_key,day_key,payload)
select id,current_date::text,current_date,jsonb_build_object('dayKey',current_date::text,'typedSources',jsonb_build_array(jsonb_build_object('id',gen_random_uuid(),'text','A short original report.','createdAt',extract(epoch from now())-978307200))) from auth.users;
insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day,updated_at,ai_consent_version,ai_consent_at,ai_consent_id)
select id,true,true,case when email='capacity-a@example.invalid' then 1439 else 0 end,
 case when email='capacity-a@example.invalid' and extract(hour from now() at time zone 'UTC')>=12 then 'Etc/GMT+12' else 'UTC' end,
 1200,current_date,now()-case when email='capacity-a@example.invalid' then interval '2 minutes' else interval '1 minute' end,
 1,now()-interval '1 second',gen_random_uuid() from auth.users;
do $$declare a jsonb;b jsonb;begin
 a:=public.claim_hwmt_backend();
 if a#>>'{job,user_id}'<>'77777777-7777-4777-8777-777777777777' or (a->>'due')::boolean then raise exception 'Fairness precondition';end if;
 if not public.finish_hwmt_backend((a#>>'{job,user_id}')::uuid,a#>>'{job,id}',(a#>>'{job,lease}')::uuid,'waiting') then raise exception 'Waiting result rejected';end if;
 b:=public.claim_hwmt_backend();
 if b#>>'{job,user_id}'<>'88888888-8888-4888-8888-888888888888' or not(b->>'due')::boolean then raise exception 'Waiting user starved due user';end if;
 if (b#>>'{job,last_claimed_at}') is null then raise exception 'Claim order not durable';end if;
end$$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values('77777777-7777-4777-8777-777777777777','capacity-progress@example.invalid',now());
insert into journal_private.owner_emails values('capacity-progress@example.invalid');
insert into public.journal_entries(user_id,record_key,day_key,payload) values('77777777-7777-4777-8777-777777777777',current_date::text,current_date,
 jsonb_build_object('dayKey',current_date::text,'typedSources',jsonb_build_array(jsonb_build_object('id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','text','Original long typed source.','createdAt',extract(epoch from now())-978307200))));
insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id)
values('77777777-7777-4777-8777-777777777777',true,true,0,'UTC',1200,current_date,1,now()-interval '1 second',gen_random_uuid());
do $$declare c jsonb;r jsonb;p jsonb;body jsonb;b1 jsonb;b2 jsonb;id text;old_lease uuid;begin
 c:=public.claim_hwmt_backend();id:=c#>>'{job,id}';old_lease:=(c#>>'{job,lease}')::uuid;
 b1:=jsonb_build_object('id',repeat('1',64),'chainID',id,'findings','[]'::jsonb);
 body:=jsonb_build_object('health','','wealth','','mood','','time','','hwmt',jsonb_build_object('version',1,'owner','account:77777777-7777-4777-8777-777777777777','batches',jsonb_build_array(b1)));
 p:=jsonb_build_object('version',1,'planHash',repeat('a',64),'nextPart',1,'totalParts',3,'payload',body);
 if not public.checkpoint_hwmt_backend('77777777-7777-4777-8777-777777777777',id,old_lease,0,p) then raise exception 'Initial checkpoint failed';end if;
 if exists(select 1 from public.daily_findings) then raise exception 'Partial results published prematurely';end if;
 if public.checkpoint_hwmt_backend('77777777-7777-4777-8777-777777777777',id,old_lease,0,p) then raise exception 'Stale checkpoint replay accepted';end if;
 -- New original material must wait, not replace the frozen job or get consumed with it.
 update public.journal_entries set payload=jsonb_set(payload,'{typedSources}',payload->'typedSources'||jsonb_build_array(jsonb_build_object('id','cccccccc-cccc-4ccc-8ccc-cccccccccccc','text','A later addition.','createdAt',extract(epoch from now())-978307200))),revision=revision+1;
 r:=public.claim_hwmt_backend();
 if r#>>'{job,id}'<>id or r#>>'{job,progress,nextPart}'<>'1' or jsonb_array_length(r->'typedJournal')<>1 then raise exception 'Frozen continuation replaced or newer source consumed';end if;
 if public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',id,old_lease,'complete',body) then raise exception 'Old lease finalized';end if;
 -- Cannot finish before every piece, even with a superficially valid final ID.
 begin
  perform public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',id,(r#>>'{job,lease}')::uuid,'complete',jsonb_set(body,'{hwmt,batches}',jsonb_build_array(b1,jsonb_build_object('id',id))));
  raise exception 'Incomplete continuation finished';
 exception when raise_exception then if sqlerrm='Incomplete continuation finished' then raise;end if;end;
 b2:=jsonb_build_object('id',repeat('2',64),'chainID',id,'findings','[]'::jsonb);
 body:=jsonb_set(body,'{hwmt,batches}',jsonb_build_array(b1,b2));
 p:=jsonb_set(jsonb_set(p,'{nextPart}','2'),'{payload}',body);
 begin
  perform public.checkpoint_hwmt_backend('77777777-7777-4777-8777-777777777777',id,(r#>>'{job,lease}')::uuid,1,jsonb_set(p,'{payload,hwmt,batches,0,id}',to_jsonb(repeat('f',64))));
  raise exception 'Checkpoint replaced previous piece';
 exception when raise_exception then if sqlerrm='Checkpoint replaced previous piece' then raise;end if;end;
 if not public.checkpoint_hwmt_backend('77777777-7777-4777-8777-777777777777',id,(r#>>'{job,lease}')::uuid,1,p) then raise exception 'Second checkpoint failed';end if;
 r:=public.claim_hwmt_backend();
 begin
  perform public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',id,(r#>>'{job,lease}')::uuid,'complete',jsonb_set(body,'{hwmt,batches}',jsonb_build_array(jsonb_build_object('id',id))));
  raise exception 'Earlier piece erased';
 exception when raise_exception then if sqlerrm='Earlier piece erased' then raise;end if;end;
 body:=jsonb_set(body,'{hwmt,batches}',jsonb_build_array(b1,b2,jsonb_build_object('id',id,'chainID',id)));
 if not public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',id,(r#>>'{job,lease}')::uuid,'complete',body) then raise exception 'Final result failed';end if;
 if exists(select 1 from public.hwmt_backend_jobs where user_id='77777777-7777-4777-8777-777777777777' and progress is not null) then raise exception 'Redundant progress retained';end if;
 if (select jsonb_array_length(payload#>'{hwmt,batches}') from public.daily_findings)<>3 then raise exception 'Missing completed piece';end if;
 r:=public.claim_hwmt_backend();
 if jsonb_array_length(r->'typedJournal')<>1 or r#>>'{typedJournal,0,id}'<>'cccccccc-cccc-4ccc-8ccc-cccccccccccc' then raise exception 'Later addition lost or source duplicated';end if;
 -- Withdrawal after a dispatch cannot checkpoint or finalize the next job.
 id:=r#>>'{job,id}';
 body:=jsonb_set(r->'finding','{hwmt,batches}',(r#>'{finding,hwmt,batches}')||jsonb_build_array(jsonb_build_object('id',repeat('3',64),'chainID',id)));
 p:=jsonb_build_object('version',1,'planHash',repeat('b',64),'nextPart',1,'totalParts',2,'payload',body);
 update public.hwmt_backend_settings set enabled=false,ai_consent_version=null,ai_consent_at=null,ai_consent_id=null;
 if public.checkpoint_hwmt_backend('77777777-7777-4777-8777-777777777777',id,(r#>>'{job,lease}')::uuid,0,p) then raise exception 'Withdrawn consent checkpoint accepted';end if;
 if public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',id,(r#>>'{job,lease}')::uuid,'complete',body) then raise exception 'Withdrawn consent finalization accepted';end if;
 if (select jsonb_array_length(payload#>'{hwmt,batches}') from public.daily_findings)<>3 then raise exception 'Withdrawal erased previous findings';end if;

end$$;
set local role authenticated;
do $$begin
 begin perform public.checkpoint_hwmt_backend(gen_random_uuid(),repeat('a',64),gen_random_uuid(),0,'{}');raise exception 'Client checkpoint allowed';exception when insufficient_privilege then null;end;
end$$;
reset role;
rollback;
