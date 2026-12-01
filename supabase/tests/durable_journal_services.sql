begin;
insert into auth.users values('12121212-1212-4212-8212-121212121212','durable@example.invalid',now());
insert into auth.sessions values('23232323-2323-4323-8323-232323232323','12121212-1212-4212-8212-121212121212',null);
insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id)
 values('12121212-1212-4212-8212-121212121212',true,1439,'UTC',1200,'2026-11-28',1,now(),'34343434-3434-4434-8434-343434343434');
update journal_private.service_control set allow_new=true;
set local role service_role;
do $$declare w jsonb; q jsonb; c uuid;begin
 perform public.enqueue_journal_work('12121212-1212-4212-8212-121212121212','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434',repeat('a',64),'organization','{"input":"Synthetic original"}');
 begin
  perform public.enqueue_journal_work('12121212-1212-4212-8212-121212121212','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434',repeat('a',64),'organization','{"input":"Changed original"}');raise exception 'Changed identity admitted';
 exception when serialization_failure then null;end;
 w:=public.claim_journal_work();c:=(w->>'claim')::uuid;
 if w->>'state'<>'leased' then raise exception 'Not leased';end if;
 q:=public.dispatch_journal_work('12121212-1212-4212-8212-121212121212',repeat('a',64),c);
 if q->>'operation'<>'organization' or not public.journal_work_current('12121212-1212-4212-8212-121212121212',repeat('a',64),c) then raise exception 'Dispatch denied';end if;
 perform set_config('test.durable.claim',c::text,true);
 if public.claim_journal_work() is not null then raise exception 'Dispatched work reclaimed';end if;
end $$;
reset role;
update journal_private.service_work set lease_until=now()-interval '1 second';
set local role service_role;
do $$declare c uuid:=current_setting('test.durable.claim')::uuid;begin
 if public.claim_journal_work() is not null then raise exception 'Unknown work replayed';end if;
 if public.read_journal_work('12121212-1212-4212-8212-121212121212','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434',repeat('a',64))->>'state'<>'unknown' then raise exception 'Lost dispatch not held';end if;
 if not public.finish_journal_work('12121212-1212-4212-8212-121212121212',repeat('a',64),c,'complete','{"status":"completed","id":"synthetic"}') then raise exception 'Late exact completion denied';end if;
 if public.finish_journal_work('12121212-1212-4212-8212-121212121212',repeat('a',64),c,'unknown') then raise exception 'Completion overwritten';end if;
 if public.read_journal_work('12121212-1212-4212-8212-121212121212','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434',repeat('a',64))->>'state'<>'complete' then raise exception 'Completion not replayable';end if;
 perform public.touch_journal_service('45454545-4545-4545-8545-454545454545','supervisor','host-a');
 begin
  perform public.begin_journal_call('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434','45454545-4545-4545-8545-454545454545',repeat('b',64),true);
  raise exception 'Call started without watchdog';
 exception when raise_exception then if sqlerrm='Call started without watchdog' then raise;end if;end;
 perform public.touch_journal_service('56565656-5656-4565-8565-565656565656','watchdog','host-b');
 perform set_config('test.call.claim',(public.begin_journal_call('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434','45454545-4545-4545-8545-454545454545',repeat('b',64),true)->>'claim'),true);
 if not public.update_journal_call('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767',current_setting('test.call.claim')::uuid,'provider','live_synthetic') then raise exception 'Provider not recorded';end if;
 if not public.update_journal_call('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767',current_setting('test.call.claim')::uuid,'open') then raise exception 'Call not armed';end if;
 if public.begin_journal_call('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434','45454545-4545-4545-8545-454545454545',repeat('b',64),true) is not null then raise exception 'Paid call replay admitted';end if;
end $$;
reset role;
update journal_private.call_controls set heartbeat=now()-interval '46 seconds';
set local role service_role;
do $$declare c jsonb;begin
 c:=public.claim_orphan_journal_call('56565656-5656-4565-8565-565656565656');
 if c->>'state'<>'closing' or c->>'provider_id'<>'live_synthetic' then raise exception 'Orphan not adopted for closure';end if;
 if public.update_journal_call('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767',current_setting('test.call.claim')::uuid,'touch') then raise exception 'Stale controller revived';end if;
 if not public.update_journal_call('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767',(c->>'claim')::uuid,'closed',null,12) then raise exception 'Closure not durable';end if;
end $$;
reset role;
-- An uncertain call must retain the owner fence, including a new client Talk ID.
update journal_private.call_controls set state='unknown',final=false;
set local role service_role;
do $$begin
 if public.begin_journal_call('12121212-1212-4212-8212-121212121212','78787878-7878-4787-8787-787878787878','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434','45454545-4545-4545-8545-454545454545',repeat('c',64),true) is not null then raise exception 'Unconfirmed close freed owner admission';end if;
end $$;
reset role;
do $$begin
 begin delete from auth.users where id='12121212-1212-4212-8212-121212121212';raise exception 'Auth erasure lost unresolved provider control';exception when raise_exception then if sqlerrm='Auth erasure lost unresolved provider control' then raise;end if;end;
end $$;
do $$begin
 if public.record_journal_call_terminal('12121212-1212-4212-8212-121212121212','89898989-8989-4989-8989-898989898989','live_missing') then raise exception 'Missing terminal record accepted';end if;
end $$;
-- A known terminal fact can repair a failed first provider-ID write, using immutable setup identity.
update journal_private.call_controls set provider_id=null;
do $$declare setup_id uuid;begin
 select setup_claim into setup_id from journal_private.call_controls limit 1;
 if public.record_journal_call_terminal('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767','live_synthetic',12,gen_random_uuid()) then raise exception 'Wrong setup claim bound provider';end if;
 if not public.record_journal_call_terminal('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767','live_synthetic',12,setup_id) then raise exception 'Known closure lost after failed provider write';end if;
 if not public.record_journal_call_terminal('12121212-1212-4212-8212-121212121212','67676767-6767-4767-8767-676767676767','live_synthetic',12) then raise exception 'Terminal replay not idempotent';end if;
end $$;
update public.hwmt_backend_settings set ai_consent_id=gen_random_uuid();
set local role service_role;
do $$begin
 begin perform public.read_journal_work('12121212-1212-4212-8212-121212121212','23232323-2323-4323-8323-232323232323','34343434-3434-4434-8434-343434343434',repeat('a',64));raise exception 'Regrant exposed old result';exception when insufficient_privilege then null;end;
end $$;
reset role;
set local role authenticated;
do $$begin
 begin perform public.claim_journal_work();raise exception 'Client claimed private work';exception when insufficient_privilege then null;end;
 begin perform 1 from journal_private.service_work;raise exception 'Client read private content';exception when insufficient_privilege then null;end;
end $$;
reset role;
rollback;
select 'PASS durable work replay/unknown/source identity, supervised-call fencing/watchdog and private grants';
