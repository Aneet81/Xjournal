-- Synthetic rollback-only database tests. No provider call or persistent user data.
begin;
insert into auth.users(id,email,email_confirmed_at) values('77777777-7777-4777-8777-777777777777','hwmt-typed@example.invalid',now());
insert into journal_private.owner_emails values('hwmt-typed@example.invalid');
insert into public.journal_entries(user_id,record_key,day_key,payload) values('77777777-7777-4777-8777-777777777777',current_date::text,current_date,
 jsonb_build_object('dayKey',current_date::text,'journal','Organized text is deliberately different.','typedSources',jsonb_build_array(jsonb_build_object('id','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','text','  My ORIGINAL typed words.  ','createdAt',extract(epoch from now())-978307200))));
insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id)
 values('77777777-7777-4777-8777-777777777777',true,true,0,'UTC',1200,current_date,1,now()-interval '1 second',gen_random_uuid());
do $$declare c jsonb; c2 jsonb; p jsonb; j public.hwmt_backend_jobs;begin
 c:=public.claim_hwmt_backend();
 if c is null or jsonb_array_length(c->'sessions')<>0 or jsonb_array_length(c->'typedJournal')<>1 then raise exception 'Typed-only day not claimed';end if;
 if c#>>'{typedJournal,0,text}'<>'  My ORIGINAL typed words.  ' then raise exception 'Typed source rewritten';end if;
 if not(c->>'due')::boolean then raise exception 'Selected clock not honored';end if;
 if not public.hwmt_deletion_job_current('77777777-7777-4777-8777-777777777777',c#>>'{job,id}',(c#>>'{job,lease}')::uuid,0) then raise exception 'Typed-only job not current';end if;
 if public.claim_hwmt_backend() is not null then raise exception 'Overlapping lease accepted';end if;
 -- A new addition does not invalidate the existing frozen source or get consumed with it.
 update public.journal_entries set payload=jsonb_set(payload,'{typedSources}',payload->'typedSources'||jsonb_build_array(jsonb_build_object('id','cccccccc-cccc-4ccc-8ccc-cccccccccccc','text','I rested after work.','createdAt',extract(epoch from now())-978307200))),revision=revision+1 where user_id='77777777-7777-4777-8777-777777777777';
 if not public.hwmt_deletion_job_current('77777777-7777-4777-8777-777777777777',c#>>'{job,id}',(c#>>'{job,lease}')::uuid,0) then raise exception 'Later append invalidated immutable prior words';end if;
 p:=jsonb_build_object('health','','wealth','','mood','','time','','connection','A supported connection.', 'hwmt',jsonb_build_object('version',1,'owner','account:77777777-7777-4777-8777-777777777777','legacy',jsonb_build_object('health','','wealth','','mood','','time',''),'batches',jsonb_build_array(jsonb_build_object('id',c#>>'{job,id}'))));
 if not public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'complete',p) then raise exception 'Typed completion failed';end if;
 if public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',c#>>'{job,id}',(c#>>'{job,lease}')::uuid,'complete',p) then raise exception 'Duplicate completion accepted';end if;
 c2:=public.claim_hwmt_backend();
 if jsonb_array_length(c2->'typedJournal')<>1 or c2#>>'{typedJournal,0,id}'<>'cccccccc-cccc-4ccc-8ccc-cccccccccccc' then raise exception 'New addition lost or previous source repeated';end if;
 begin
  update public.journal_entries set payload=jsonb_set(payload,'{typedSources,0,text}','"Changed original"') where user_id='77777777-7777-4777-8777-777777777777';
  raise exception 'Source rewrite accepted';
 exception when check_violation then null;end;
 begin
  update public.journal_entries set payload=payload-'typedSources' where user_id='77777777-7777-4777-8777-777777777777';
  raise exception 'Old client stripped original source';
 exception when check_violation then null;end;
 insert into journal_internal.day_deletions(user_id,day_key,deleted,generation,request_id) values('77777777-7777-4777-8777-777777777777',current_date,true,1,gen_random_uuid());
 if public.hwmt_deletion_job_current('77777777-7777-4777-8777-777777777777',c2#>>'{job,id}',(c2#>>'{job,lease}')::uuid,0) then raise exception 'Deletion boundary bypassed';end if;
 if public.finish_hwmt_backend('77777777-7777-4777-8777-777777777777',c2#>>'{job,id}',(c2#>>'{job,lease}')::uuid,'complete',p) then raise exception 'Deleted day completed';end if;
end $$;
set local role authenticated;
do $$begin
 begin perform public.claim_hwmt_backend(); raise exception 'Client claimed a service job';exception when insufficient_privilege then null;end;
 if exists(select 1 from public.hwmt_backend_jobs) then raise exception 'Anonymous owner leaked';end if;
end $$;
reset role;
rollback;
