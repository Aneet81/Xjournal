-- The denied identity is unverified; verified unlisted customers are covered by run_verified_email_admission.mjs.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('11111111-1111-4111-8111-111111111111','journal-owner-test@example.invalid',now()),
 ('22222222-2222-4222-8222-222222222222','journal-other-test@example.invalid',null);
insert into journal_private.owner_emails values ('journal-owner-test@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}',true);
do $$
declare a jsonb; b jsonb;
begin
 a:=public.sync_journal_records('[{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"synthetic","rating":0},"expected_revision":0}]');
 b:=public.sync_journal_records('[{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"synthetic","rating":0},"expected_revision":0}]');
 if a<>b or (select count(*) from public.journal_entries)<>1 then raise exception 'Replay created duplicates'; end if;
 perform public.sync_journal_records('[{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"updated"},"expected_revision":1}]');
 begin
  perform public.sync_journal_records('[{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"stale"},"expected_revision":1}]');
  raise exception 'Expected conflict';
 exception when serialization_failure then null; end;
 begin
  insert into public.journal_entries(user_id,record_key,day_key,payload) values('22222222-2222-4222-8222-222222222222','2000-01-02','2000-01-02','{}');
  raise exception 'Cross-owner insert allowed';
 exception when insufficient_privilege then null; end;
 begin
  perform public.sync_journal_records('[{"table":"daily_findings","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"health":"","wealth":"","mood":"","time":"","pattern":"forbidden"},"expected_revision":0}]');
  raise exception 'Extra AI section allowed';
 exception when check_violation then null; end;
 begin
  perform public.sync_journal_records('[{"table":"conversations","record_key":"synthetic-session","payload":{},"expected_revision":0},{"table":"transcript_fragments","record_key":"synthetic-event","conversation_key":"missing-session","payload":{},"expected_revision":0}]');
  raise exception 'Orphan fragment allowed';
 exception when foreign_key_violation then null; end;
 begin
  perform public.sync_journal_records('[{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"missing revision"}}]');
  raise exception 'Missing revision accepted' using errcode='22023';
 exception when raise_exception then null; end;
 if exists(select 1 from public.conversations) then raise exception 'Failed batch partially committed'; end if;
end $$;
select set_config('request.jwt.claims','{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}',true);
do $$ begin
 if exists(select 1 from public.journal_entries) then raise exception 'Nonowner can read journal'; end if;
 begin
  perform public.sync_journal_records('[]'); raise exception 'Nonowner can sync';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
 begin
  perform count(*) from public.journal_entries; raise exception 'Signed-out read allowed';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
select 'passed: replay, revision conflict, spoofed owner, nonowner read/write, signed-out denial, four pillars, foreign keys, atomic rollback; all synthetic data rolled back' as verification;
