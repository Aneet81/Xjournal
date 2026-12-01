begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('11111111-1111-4111-8111-111111111111','embedding-owner@example.invalid',now()),
 ('22222222-2222-4222-8222-222222222222','embedding-other@example.invalid',now());
insert into journal_private.owner_emails values('embedding-owner@example.invalid'),('embedding-other@example.invalid');
insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id)
 values('11111111-1111-4111-8111-111111111111',true,1439,'UTC',1200,'2000-01-01',1,now(),'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
update journal_internal.embedding_control set enabled=true;
-- Save via the actual authenticated journal RPC; neither provider nor embedding success is required.
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}',true);
select public.sync_journal_records('[{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"Synthetic day","learned":"A lesson","rating":3},"expected_revision":0}]');
select public.retired_voice_session_ids();
do $$begin
 begin perform public.claim_journal_embedding();raise exception 'Client worker access';exception when insufficient_privilege then null;end;
 begin perform count(*) from journal_internal.embedding_chunks;raise exception 'Client chunk access';exception when insufficient_privilege then null;end;
end$$;
reset role;
create function pg_temp.vectors(job jsonb) returns jsonb language sql as $$
 select jsonb_agg(jsonb_build_object('part',c->'part','embedding',(select jsonb_agg(0.01) from generate_series(1,1536)))) from jsonb_array_elements(job->'chunks') c
$$;
do $$declare j jsonb;old_lease uuid;h text;n integer;reconstructed text;begin
 if (select count(*) from journal_internal.embedding_jobs)<>1 then raise exception 'Save did not enqueue';end if;
 j:=public.claim_journal_embedding();if j is null then raise exception 'No claim';end if;
 if public.claim_journal_embedding() is not null then raise exception 'Concurrent lease duplicated';end if;
 if not public.finish_journal_embedding((j->>'user_id')::uuid,(j->>'day_key')::date,(j->>'lease')::uuid,pg_temp.vectors(j)) then raise exception 'Publish failed';end if;
 if public.claim_journal_embedding() is not null then raise exception 'Completed job duplicated';end if;
 select source_hash into h from journal_internal.embedding_jobs;
 update public.journal_entries set payload=payload||'{"updatedAt":55}',revision=revision+1;
 if (select state from journal_internal.embedding_jobs)<>'complete' or (select source_hash from journal_internal.embedding_jobs)<>h then raise exception 'Metadata caused embedding';end if;
 -- Edit and then edit again while provider work is in flight.
 update public.journal_entries set payload=payload||'{"journal":"Changed"}',revision=revision+1;
 j:=public.claim_journal_embedding();old_lease:=(j->>'lease')::uuid;
 update public.journal_entries set payload=payload||'{"journal":"Latest"}',revision=revision+1;
 if public.finish_journal_embedding('11111111-1111-4111-8111-111111111111','2000-01-01',old_lease,pg_temp.vectors(j)) then raise exception 'Stale source published';end if;
 j:=public.claim_journal_embedding();
 update public.hwmt_backend_settings set enabled=false,ai_consent_id=null,ai_consent_version=null,ai_consent_at=null;
 if public.journal_embedding_current('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid) then raise exception 'Revoked provider admission';end if;
 if public.finish_journal_embedding('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid,pg_temp.vectors(j)) then raise exception 'Revoked publication';end if;
 update public.hwmt_backend_settings set enabled=true,ai_consent_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',ai_consent_version=1,ai_consent_at=now();
 if public.journal_embedding_current('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid) then raise exception 'Old grant resurrected';end if;
 update journal_internal.embedding_jobs set lease_until=now()-interval '1 second';
 j:=public.claim_journal_embedding();if j is null then raise exception 'Expired lease not recovered';end if;
 perform public.fail_journal_embedding('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid,'sensitive error text');
 if (select error_code from journal_internal.embedding_jobs)<>'worker_failure' or (select next_attempt_at from journal_internal.embedding_jobs)<=now() then raise exception 'Retry redaction/backoff';end if;
 update journal_internal.embedding_jobs set attempts=8,next_attempt_at=now();
 perform public.claim_journal_embedding();
 if (select state from journal_internal.embedding_jobs)<>'failed' then raise exception 'Unbounded retries';end if;
 perform public.retry_journal_embedding('11111111-1111-4111-8111-111111111111','2000-01-01');
 j:=public.claim_journal_embedding();
 insert into journal_internal.day_deletions(user_id,day_key,deleted,generation,request_id)
 values('11111111-1111-4111-8111-111111111111','2000-01-01',true,1,gen_random_uuid());
 if public.finish_journal_embedding('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid,pg_temp.vectors(j)) then raise exception 'Deleted day published';end if;
 delete from journal_internal.day_deletions;
 insert into journal_internal.account_deletions(user_id,request_id) values('11111111-1111-4111-8111-111111111111',gen_random_uuid());
 if public.journal_embedding_current('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid) then raise exception 'Account deletion ignored';end if;
 delete from journal_internal.account_deletions;
 -- Long multilingual input checkpoints across two leases, preserving every original character.
 update public.journal_entries set payload=jsonb_build_object('journal',repeat('你🙂 word ',1800)),revision=revision+1;
 j:=public.claim_journal_embedding();
 select string_agg(content,'' order by part) into reconstructed from journal_internal.embedding_chunks;
 if reconstructed<>(select journal_internal.embedding_text(payload) from public.journal_entries) then raise exception 'Chunk gaps';end if;
 if (select max(octet_length(content)) from journal_internal.embedding_chunks)>4000 then raise exception 'Chunk token bound';end if;
 if jsonb_array_length(j->'chunks')<>8 then raise exception 'Batch bound';end if;
 -- Invalid provider shapes must roll back the entire checkpoint.
 begin
  perform public.finish_journal_embedding('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid,'[{"part":0,"embedding":[1]}]');
  raise exception 'Invalid response accepted';
 exception when raise_exception then if sqlerrm='Invalid response accepted' then raise;end if;end;
 if exists(select 1 from journal_internal.embedding_chunks where embedding is not null) then raise exception 'Partial invalid commit';end if;
 n:=0;
 while j is not null loop
  n:=n+1;
  if n>10 then raise exception 'No progress';end if;
  if not public.finish_journal_embedding('11111111-1111-4111-8111-111111111111','2000-01-01',(j->>'lease')::uuid,pg_temp.vectors(j)) then raise exception 'Chunk checkpoint failed';end if;
  j:=public.claim_journal_embedding();
 end loop;
 if n<2 or (select state from journal_internal.embedding_jobs)<>'complete' then raise exception 'Long journal incomplete';end if;
 -- Clearing all sections removes old derived vectors without any provider request.
 update public.journal_entries set payload='{}',revision=revision+1;
 if (select state from journal_internal.embedding_jobs)<>'empty' or exists(select 1 from journal_internal.embedding_chunks) then raise exception 'Empty source retained vectors';end if;
 delete from public.journal_entries;
 if exists(select 1 from journal_internal.embedding_jobs) then raise exception 'Parent deletion did not cascade';end if;
end$$;
-- Fail-open enqueue; server scan repairs work using the existing journal, without saving again.
create function pg_temp.break_enqueue() returns trigger language plpgsql as $$begin raise exception 'Injected queue failure';end$$;
create trigger injected_enqueue_failure before insert on journal_internal.embedding_jobs for each row execute function pg_temp.break_enqueue();
insert into public.journal_entries(user_id,record_key,day_key,payload) values('11111111-1111-4111-8111-111111111111','2000-02-01','2000-02-01','{"journal":"Queue outage"}');
drop trigger injected_enqueue_failure on journal_internal.embedding_jobs;
-- Durable server marker, rather than updated_at/cutoff, repairs even an older transaction clock.
do $$begin
 if public.reconcile_journal_embeddings()<>1 then raise exception 'Missed event not repaired';end if;
 if public.reconcile_journal_embeddings()<>0 then raise exception 'Reconcile duplicated';end if;
end$$;
-- An unchanged pre-cutoff journal is never enrolled by a recovery scan.
insert into public.journal_entries(user_id,record_key,day_key,payload,updated_at)
 values('22222222-2222-4222-8222-222222222222','1999-01-01','1999-01-01','{"journal":"Historical"}',now()-interval '2 days');
delete from journal_internal.embedding_jobs where user_id='22222222-2222-4222-8222-222222222222';
update public.journal_entries set embedding_requested_at=null where user_id='22222222-2222-4222-8222-222222222222';
do $$begin
 perform public.reconcile_journal_embeddings();
 if exists(select 1 from journal_internal.embedding_jobs where user_id='22222222-2222-4222-8222-222222222222') then raise exception 'Historical catch-up ran';end if;
end$$;
-- Missing/paused control must fail closed even with eligible work.
do $$begin
 delete from journal_internal.embedding_control;
 if public.claim_journal_embedding() is not null then raise exception 'Missing control admitted work';end if;
 insert into journal_internal.embedding_control(singleton,enabled) values(true,false);
 if public.claim_journal_embedding() is not null then raise exception 'Paused control admitted work';end if;
 update journal_internal.embedding_control set enabled=true;
end$$;
-- >100 tombstoned jobs must not starve a later eligible save.
insert into public.journal_entries(user_id,record_key,day_key,payload)
 select '11111111-1111-4111-8111-111111111111',d::date::text,d::date,'{"journal":"Blocked synthetic"}'::jsonb
 from generate_series('2001-01-01'::date,'2001-04-20'::date,'1 day') d;
insert into journal_internal.day_deletions(user_id,day_key,deleted,generation,request_id)
 select user_id,day_key,true,1,gen_random_uuid() from public.journal_entries where day_key<'2002-01-01';
insert into public.journal_entries(user_id,record_key,day_key,payload)
 values('11111111-1111-4111-8111-111111111111','2002-01-01','2002-01-01','{"journal":"Eligible later"}');
set local role service_role;
do $$declare j jsonb;begin
 j:=public.claim_journal_embedding();
 if j->>'day_key'<>'2002-01-01' or j is null then raise exception 'Blocked jobs starved eligible journal';end if;
 if not public.finish_journal_embedding((j->>'user_id')::uuid,(j->>'day_key')::date,(j->>'lease')::uuid,pg_temp.vectors(j)) then raise exception 'Service publication failed';end if;
 if public.reconcile_journal_embeddings()<>0 then raise exception 'Service reconcile duplicated';end if;
end$$;
reset role;
set local role anon;
do $$begin
 begin perform public.reconcile_journal_embeddings();raise exception 'Anonymous worker access';exception when insufficient_privilege then null;end;
end$$;
reset role;
rollback;
select 'PASS journal embedding save/retry/version/consent/deletion/chunk/privacy/cutoff contracts';
