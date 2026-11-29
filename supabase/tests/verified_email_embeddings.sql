-- Rollback-only combined signup/embedding contract on disposable PostgreSQL.
-- No emails, actual journal content, hosted connection or provider call.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('ea590001-1111-4111-8111-111111111111','signup-embedding-a@example.invalid',now()),
 ('ea590002-2222-4222-8222-222222222222','signup-embedding-b@example.invalid',now()),
 ('ea590003-3333-4333-8333-333333333333','signup-unconfirmed@example.invalid',null);
update journal_internal.embedding_control set enabled=true;
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"ea590001-1111-4111-8111-111111111111","role":"authenticated"}',true);
do $$begin
 if not public.is_journal_owner() or public.is_legacy_dashboard_user() then raise exception 'Unlisted customer admission/dashboard separation failed';end if;
 if exists(select 1 from public.journal_entries) then raise exception 'New customer inherited journals';end if;
 if exists(select 1 from public.hwmt_backend_settings) then raise exception 'Signup inherited AI grant';end if;
 begin perform count(*) from journal_internal.embedding_chunks;raise exception 'Customer accessed private chunks';exception when insufficient_privilege then null;end;
end$$;
select public.sync_journal_records(jsonb_build_array(jsonb_build_object('table','journal_entries','record_key',current_date::text,'day_key',current_date::text,'payload',jsonb_build_object('journal','Synthetic signup day.'),'expected_revision',0)));
reset role;
do $$begin
 if public.claim_journal_embedding() is not null then raise exception 'Signup alone authorized embedding';end if;
 if not exists(select 1 from journal_internal.embedding_jobs where user_id='ea590001-1111-4111-8111-111111111111') then raise exception 'New journal was not queued';end if;
end$$;
set local role authenticated;
select public.set_hwmt_schedule_consent(true,1439,'UTC',1200,1);
select set_config('request.jwt.claims','{"sub":"ea590002-2222-4222-8222-222222222222","role":"authenticated"}',true);
do $$begin
 if not public.is_journal_owner() or public.is_legacy_dashboard_user() then raise exception 'Second customer admission failed';end if;
 if exists(select 1 from public.journal_entries) then raise exception 'Second customer read first journal';end if;
 begin perform public.claim_journal_embedding();raise exception 'Customer claimed backend work';exception when insufficient_privilege then null;end;
end$$;
select public.sync_journal_records(jsonb_build_array(jsonb_build_object('table','journal_entries','record_key',current_date::text,'day_key',current_date::text,'payload',jsonb_build_object('journal','Different synthetic account.'),'expected_revision',0)));
select set_config('request.jwt.claims','{"sub":"ea590003-3333-4333-8333-333333333333","role":"authenticated","user_metadata":{"email_verified":true}}',true);
do $$begin
 if public.is_journal_owner() or exists(select 1 from public.journal_entries) then raise exception 'Unconfirmed identity admitted';end if;
end$$;
reset role;
set local role service_role;
do $$declare j jsonb;answer jsonb;begin
 j:=public.claim_journal_embedding();
 if j is null or j->>'user_id'<>'ea590001-1111-4111-8111-111111111111' then raise exception 'Consented unlisted user not processed';end if;
 if public.claim_journal_embedding() is not null then raise exception 'Duplicate lease or unconsented user processed';end if;
 select jsonb_agg(jsonb_build_object('part',c->'part','embedding',(select jsonb_agg(0.01) from generate_series(1,1536)))) into answer from jsonb_array_elements(j->'chunks') c;
 if not public.finish_journal_embedding((j->>'user_id')::uuid,(j->>'day_key')::date,(j->>'lease')::uuid,answer) then raise exception 'Signup journal embedding failed';end if;
end$$;
reset role;
do $$begin
 if exists(select 1 from journal_private.owner_emails where email like 'signup-%@example.invalid') then raise exception 'Signup edited dashboard list';end if;
 if (select state from journal_internal.embedding_jobs where user_id='ea590001-1111-4111-8111-111111111111')<>'complete' then raise exception 'Derived result missing';end if;
 if (select count(*) from public.journal_entries)<>2 then raise exception 'Journal data changed';end if;
end$$;
rollback;
select 'PASS verified signup + embeddings: unlisted admission, empty journal, consent gating, two-user isolation, private chunks, service publication';
