-- Current behavior characterization only. All mutations are synthetic and rolled back.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('abababab-abab-4bab-8bab-abababababab','deletion-owner@example.invalid',now()),
 ('cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','deletion-other@example.invalid',now());
insert into journal_private.owner_emails values ('deletion-owner@example.invalid');
insert into journal_internal.retired_voice_sessions(user_id,session_id)
 values('abababab-abab-4bab-8bab-abababababab','eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"abababab-abab-4bab-8bab-abababababab","role":"authenticated"}',true);
do $$ begin
 perform public.sync_journal_records('[{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"Synthetic deletion boundary"},"expected_revision":0}]');
 begin delete from public.journal_entries where record_key='2000-01-01'; raise exception 'Unexpected owner DELETE grant';
 exception when insufficient_privilege then null; end;
 begin
  perform public.checkpoint_session_conversation('{"schemaVersion":4,"conversationID":"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee","revision":1,"dayKey":"2000-01-01","startedAt":1,"endedAt":2,"state":"ended","transcript":"User: Synthetic retired speech."}',0);
  raise exception 'Retired session resurrected';
 exception when check_violation then null; end;
end $$;
reset role;
insert into public.daily_findings(user_id,record_key,day_key,payload)
 values('abababab-abab-4bab-8bab-abababababab','2000-01-01','2000-01-01','{"health":"","wealth":"","mood":"","time":""}');
do $$ begin
 begin delete from public.journal_entries where user_id='abababab-abab-4bab-8bab-abababababab'; raise exception 'Parent deletion orphaned findings';
 exception when foreign_key_violation then null; end;
end $$;
-- Model an administrator deleting a synthetic row with its dependent finding; no tombstone exists for journal days.
delete from public.daily_findings where user_id='abababab-abab-4bab-8bab-abababababab';
delete from public.journal_entries where user_id='abababab-abab-4bab-8bab-abababababab';
set local role authenticated;
do $$ declare r jsonb := '{"table":"journal_entries","record_key":"2000-01-01","day_key":"2000-01-01","payload":{"journal":"Synthetic deletion boundary"},"expected_revision":1}'; begin
 begin perform public.sync_journal_records(jsonb_build_array(r)); raise exception 'Stale receipt should conflict after cloud removal';
 exception when serialization_failure then null; end;
 -- A lost/fresh receipt has revision zero: absence alone is a valid create, not a durable deletion.
 r:=jsonb_set(r,'{expected_revision}','0');
 perform public.sync_journal_records(jsonb_build_array(r));
 perform public.sync_journal_records(jsonb_build_array(r));
 if (select count(*) from public.journal_entries)<>1 then raise exception 'Retry duplicate'; end if;
end $$;
select set_config('request.jwt.claims','{"sub":"cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd","role":"authenticated"}',true);
do $$ begin
 if exists(select 1 from public.journal_entries) then raise exception 'Other account read resurrected row'; end if;
 -- A confirmed customer may call its own API, but must not inherit another user's retired IDs.
 if public.retired_voice_session_ids()<>'[]'::jsonb then raise exception 'Other account read retired session IDs';end if;
end $$;
reset role;
update auth.users set email_confirmed_at=null where id='cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd';
set local role authenticated;
do $$begin
 begin perform public.retired_voice_session_ids();raise exception 'Unconfirmed account accessed retirement API';exception when insufficient_privilege then null;end;
end$$;
reset role;
rollback;
select 'PASS: owner DELETE denied; parent FK protects findings; stale receipt conflicts; zero-revision create can recreate absent journal; retries unique; retirement and owner isolation preserved' as verification;
