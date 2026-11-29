-- The denied identity is unverified; verified unlisted customers are covered by run_verified_email_admission.mjs.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('11111111-1111-4111-8111-111111111111','profile-owner-test@example.invalid',now()),
 ('22222222-2222-4222-8222-222222222222','profile-other-test@example.invalid',null);
insert into journal_private.owner_emails values ('profile-owner-test@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}',true);
do $$
declare payload jsonb := '{"version":1,"owner":"account:11111111-1111-4111-8111-111111111111","useInTalk":false,"automaticEnabled":false,"items":[],"reviewedPairs":[],"automaticOverrides":{}}';
 r jsonb; a jsonb; b jsonb;
begin
 r:=jsonb_build_object('table','profile_decisions','record_key','profile','payload',payload,'expected_revision',0);
 a:=public.sync_journal_records(jsonb_build_array(r));
 b:=public.sync_journal_records(jsonb_build_array(r));
 if a<>b or (select count(*) from public.profile_decisions)<>1 then raise exception 'Lost acknowledgement duplicated profile'; end if;
 payload:=jsonb_set(payload,'{useInTalk}','true');
 r:=r||jsonb_build_object('payload',payload,'expected_revision',1);
 a:=public.sync_journal_records(jsonb_build_array(r));
 if a->0->>'revision'<>'2' then raise exception 'Profile revision did not advance'; end if;
 b:=public.sync_journal_records(jsonb_build_array(r));
 if a<>b then raise exception 'Update replay changed revision'; end if;
 begin
  perform public.sync_journal_records(jsonb_build_array(r||jsonb_build_object('payload',jsonb_set(payload,'{automaticEnabled}','true'))));
  raise exception 'Competing stale profile overwrote choices';
 exception when serialization_failure then null; end;
 begin
  update public.profile_decisions p set payload=jsonb_set(p.payload,'{automaticEnabled}','true') where record_key='profile';
  raise exception 'Direct update bypassed revision check';
 exception when serialization_failure then null; end;
 begin
  perform public.sync_journal_records(jsonb_build_array(r||jsonb_build_object('expected_revision',2,'payload',payload||'{"timing":{}}')));
  raise exception 'Derived cache accepted';
 exception when check_violation then null; end;
 begin
  perform public.sync_journal_records(jsonb_build_array(r||jsonb_build_object('expected_revision',2,'payload',jsonb_set(payload,'{owner}','"account:22222222-2222-4222-8222-222222222222"'))));
  raise exception 'Wrong payload owner accepted';
 exception when check_violation then null; end;
 begin
  insert into public.profile_decisions(user_id,record_key,payload) values('22222222-2222-4222-8222-222222222222','profile',payload);
  raise exception 'Cross-owner profile insert allowed';
 exception when insufficient_privilege then null; end;
 begin
  delete from public.profile_decisions;
  raise exception 'Direct profile deletion allowed';
 exception when insufficient_privilege then null; end;
 if (select revision from public.profile_decisions)<>2 or (select p.payload->'automaticEnabled' from public.profile_decisions p)<>'false'::jsonb then raise exception 'Rejected writes changed choices'; end if;
end $$;
select set_config('request.jwt.claims','{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}',true);
do $$ begin
 if exists(select 1 from public.profile_decisions) then raise exception 'Other owner read decisions'; end if;
 begin
  perform public.sync_journal_records('[{"table":"profile_decisions","record_key":"profile","payload":{},"expected_revision":0}]');
  raise exception 'Nonowner profile write allowed';
 exception when insufficient_privilege then null; end;
end $$;
set local role anon;
do $$ begin
 begin perform 1 from public.profile_decisions;raise exception 'Anonymous profile read';exception when insufficient_privilege then null;end;
 begin perform public.sync_journal_records('[]');raise exception 'Anonymous sync';exception when insufficient_privilege then null;end;
end $$;
reset role;
select 'passed: profile create/update/replay, stale/direct-write conflict, payload scope/cache rejection, owner/anon/delete isolation; rolled back' as result;
rollback;
