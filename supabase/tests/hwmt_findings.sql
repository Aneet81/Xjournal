-- Additive HWMT JSON metadata through the existing owner/CAS contract. Rollback only.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('55555555-5555-4555-8555-555555555555','hwmt-owner@example.invalid',now()),
 ('66666666-6666-4666-8666-666666666666','hwmt-other@example.invalid',now());
insert into journal_private.owner_emails values ('hwmt-owner@example.invalid'),('hwmt-other@example.invalid');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"55555555-5555-4555-8555-555555555555","role":"authenticated"}',true);
do $$ declare r jsonb; first_ack jsonb; first_payload jsonb; begin
 r:=jsonb_build_object('table','daily_findings','record_key','2001-02-03','day_key','2001-02-03','expected_revision',0,
 'payload',jsonb_build_object('health','','wealth','Work continued late.','mood','','time','',
 'hwmt',jsonb_build_object('owner','account:55555555-5555-4555-8555-555555555555','version',1,
 'batches',jsonb_build_array(jsonb_build_object('id','stable-analysis-batch-1','sourceRanges',jsonb_build_array(jsonb_build_object('sessionID','77777777-7777-4777-8777-777777777777','revision',2,'turnID','turn-user-1','startUTF8',0,'endUTF8',60)))))));
 perform public.sync_journal_records(jsonb_build_array(jsonb_build_object('table','journal_entries','record_key','2001-02-03','day_key','2001-02-03','expected_revision',0,'payload',jsonb_build_object('dayKey','2001-02-03','journal',''))));
 r:=jsonb_set(r,'{payload,hwmt,legacy}','{"health":"synthetic legacy evidence"}');
 first_ack:=public.sync_journal_records(jsonb_build_array(r));
 if first_ack<>public.sync_journal_records(jsonb_build_array(r)) then raise exception 'Lost HWMT acknowledgment replay changed'; end if;
 first_payload:=r->'payload';
 r:=jsonb_set(r,'{expected_revision}','1');
 r:=jsonb_set(r,'{payload,hwmt,batches}',(r#>'{payload,hwmt,batches}')||jsonb_build_array(jsonb_build_object('id','stable-analysis-batch-2')));
 r:=jsonb_set(r,'{payload,mood}','"Later clarified as fatigue."');
 perform public.sync_journal_records(jsonb_build_array(r));
 if (select jsonb_array_length(payload#>'{hwmt,batches}') from public.daily_findings where record_key='2001-02-03')<>2 then raise exception 'Earlier batch erased'; end if;
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(r,'{payload}',first_payload)));
  raise exception 'Stale day overwrote accumulated batches';
 exception when serialization_failure then null;end;
 if (select revision from public.daily_findings where record_key='2001-02-03')<>2 then raise exception 'Revision changed after failed stale replay';end if;
 -- A fresh-revision legacy writer is not protected by CAS alone: require retained immutable history.
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(jsonb_set(r,'{expected_revision}','2'),'{payload}',(r->'payload')-'hwmt')));
  raise exception 'Fresh legacy writer erased HWMT metadata';exception when check_violation then null;end;
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(jsonb_set(r,'{expected_revision}','2'),'{payload,hwmt,batches,0,id}','"altered-old-batch"')));
  raise exception 'Fresh writer replaced an old batch';exception when check_violation then null;end;
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(jsonb_set(r,'{expected_revision}','2'),'{payload,hwmt,owner}','"account:66666666-6666-4666-8666-666666666666"')));
  raise exception 'Embedded owner substitution accepted';exception when check_violation then null;end;
 r:=jsonb_set(r,'{expected_revision}','2');
 r:=jsonb_set(r,'{payload,hwmt,batches}',(r#>'{payload,hwmt,batches}')||jsonb_build_array(jsonb_build_object('id','reviewed-replacement-3')));
 perform public.sync_journal_records(jsonb_build_array(r));
 if (select jsonb_array_length(payload#>'{hwmt,batches}') from public.daily_findings where record_key='2001-02-03')<>3 then raise exception 'Reviewed append lost history';end if;
 -- Additional hosted guard boundaries, all contained in this rollback transaction.
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(jsonb_set(r,'{expected_revision}','3'),'{payload,hwmt,legacy}','{}')));
  raise exception 'Prior legacy evidence was erased';exception when check_violation then null;end;
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(jsonb_set(r,'{expected_revision}','3'),'{payload,hwmt,batches}',(r#>'{payload,hwmt,batches}')||jsonb_build_array(jsonb_build_object('id','stable-analysis-batch-1')))));
  raise exception 'Duplicate batch identity accepted';exception when check_violation then null;end;
 begin
  perform public.sync_journal_records(jsonb_build_array(jsonb_set(jsonb_set(r,'{expected_revision}','3'),'{payload,hwmt,version}','2')));
  raise exception 'Unsupported metadata version accepted';exception when check_violation then null;end;
 if (select payload from public.daily_findings where record_key='2001-02-03') is distinct from r->'payload' then raise exception 'Owner exact readback mismatch';end if;
 if (select revision from public.daily_findings where record_key='2001-02-03')<>3 then raise exception 'Rejected guards altered revision';end if;
 perform set_config('request.jwt.claims','{"sub":"66666666-6666-4666-8666-666666666666","role":"authenticated"}',true);
 if exists(select 1 from public.daily_findings where user_id='55555555-5555-4555-8555-555555555555') then raise exception 'Other authorized owner can read';end if;
 update public.daily_findings set payload='{}' where user_id='55555555-5555-4555-8555-555555555555';
 if found then raise exception 'Other authorized owner can update';end if;
end $$;
reset role;
set local role anon;
do $$ begin
 begin perform count(*) from public.daily_findings;raise exception 'Anonymous read allowed';exception when insufficient_privilege then null;end;
end $$;
reset role;
rollback;
select 'passed: HWMT metadata preserved, daily append, replay, stale conflict retains prior batches, fresh legacy overwrite/old-batch mutation/owner substitution rejected, reviewed append, two authorized owners isolated, anon denial; rolled back' as verification;
