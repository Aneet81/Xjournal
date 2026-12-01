-- The denied account is unconfirmed: confirmed customers no longer need manual list approval.
begin;
insert into auth.users values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','owner@example.test',now()),('88888888-8888-4888-8888-888888888888','other@example.test',null);
insert into journal_private.owner_emails values('owner@example.test');
select set_config('request.jwt.claims','{"sub":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa"}',true);
set local role authenticated;
-- The obsolete route must not create AI permission, even when it enables the schedule.
select public.set_hwmt_schedule(true,1320,'America/New_York',1200);
do $$begin
 if exists(select 1 from public.hwmt_backend_settings where ai_consent_version is not null) then raise exception 'Old client granted permission';end if;
 begin update public.hwmt_backend_settings set ai_consent_at=now(),ai_consent_id=gen_random_uuid();raise exception 'Partial permission accepted';exception when check_violation then null;end;
 begin perform public.set_hwmt_schedule_consent(true,1320,'America/New_York',1200,null);raise exception 'Missing consent accepted';exception when insufficient_privilege then null;end;
 begin perform public.set_hwmt_schedule_consent(true,1320,'America/New_York',1200,0);raise exception 'Stale consent accepted';exception when insufficient_privilege then null;end;
end $$;
select public.set_hwmt_schedule_consent(true,1320,'America/New_York',1200,1);
reset role;
do $$declare stamp uuid; begin
 select ai_consent_id into stamp from public.hwmt_backend_settings;
 if not public.hwmt_ai_sharing_allowed('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',stamp) then raise exception 'Current permission rejected';end if;
 perform public.set_hwmt_schedule_consent(true,1320,'America/New_York',1200,1);
 if not public.hwmt_ai_sharing_allowed('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',stamp) then raise exception 'Replay changed grant identity';end if;
 perform public.set_hwmt_schedule_consent(false,1320,'America/New_York',1200,null);
 perform public.set_hwmt_schedule_consent(true,1320,'America/New_York',1200,1);
 if public.hwmt_ai_sharing_allowed('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',stamp) then raise exception 'Reallow revived old job';end if;
 if public.hwmt_ai_sharing_allowed('88888888-8888-4888-8888-888888888888',stamp) or public.hwmt_ai_sharing_allowed('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',null) then raise exception 'Wrong owner/revision accepted';end if;
 if has_function_privilege('anon','public.set_hwmt_schedule_consent(boolean,integer,text,integer,integer)','EXECUTE') or has_function_privilege('authenticated','public.hwmt_ai_sharing_allowed(uuid,uuid)','EXECUTE') then raise exception 'Permission API exposed';end if;
end $$;
set local role authenticated;
select public.set_hwmt_schedule_consent(false,-1,'Invalid/Zone',0,null);
select public.set_hwmt_schedule(true,1320,'America/New_York',1200);
reset role;
do $$begin
 if exists(select 1 from public.hwmt_backend_settings where ai_consent_version is not null or ai_consent_at is not null) then raise exception 'Old client revived withdrawn permission';end if;
end $$;
select set_config('request.jwt.claims','{"sub":"88888888-8888-4888-8888-888888888888"}',true);
set local role authenticated;
do $$begin
 if exists(select 1 from public.hwmt_backend_settings) then raise exception 'Other account sees permission';end if;
 begin perform public.set_hwmt_schedule_consent(true,1320,'America/New_York',1200,1);raise exception 'Unverified account granted permission';exception when insufficient_privilege then null;end;
end $$;
rollback;

-- Consent-free old schedules cannot occupy the runner ahead of eligible owners.
begin;
insert into auth.users values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','owner@example.test',now()),('88888888-8888-4888-8888-888888888888','other@example.test',now());
insert into public.hwmt_backend_settings(user_id,enabled,managed,minute_of_day,time_zone,word_threshold,first_day,updated_at,ai_consent_version,ai_consent_at,ai_consent_id)
values('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true,true,0,'UTC',1200,'2026-11-09','2026-11-01',null,null,null),
('88888888-8888-4888-8888-888888888888',true,true,0,'UTC',1200,'2026-11-09','2026-11-02',1,'2026-11-01',gen_random_uuid());
insert into public.journal_entries(user_id,record_key,day_key,payload) values('88888888-8888-4888-8888-888888888888','2026-11-09','2026-11-09','{"journal":"Synthetic eligible source"}');
insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision)
values('88888888-8888-4888-8888-888888888888','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2026-11-09','BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB','{"schemaVersion":4,"conversationID":"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB","revision":1,"dayKey":"2026-11-09","startedAt":815000000,"endedAt":815000010,"state":"ended","transcript":"User: Synthetic words."}',1);
do $$declare claim jsonb;begin
 claim:=public.claim_hwmt_backend('2026-11-10');
 if claim is null or claim->'job'->>'user_id'<>'88888888-8888-4888-8888-888888888888' then raise exception 'Consent-free schedule starved eligible owner';end if;
 update public.hwmt_backend_settings set ai_consent_id=gen_random_uuid() where user_id='88888888-8888-4888-8888-888888888888';
 if public.finish_hwmt_backend('88888888-8888-4888-8888-888888888888',claim->'job'->>'id',(claim->'job'->>'lease')::uuid,'complete','{}') then raise exception 'Prior consent job committed after reallow';end if;
 if exists(select 1 from public.daily_findings where user_id='88888888-8888-4888-8888-888888888888') then raise exception 'Revoked result saved';end if;
end $$;
rollback;
