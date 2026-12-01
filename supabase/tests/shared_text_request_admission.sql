begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('abababab-abab-4bab-8bab-abababababab','unlisted-shared@example.invalid',now()),
 ('bcbcbcbc-bcbc-4cbc-8cbc-bcbcbcbcbcbc','another-shared@example.invalid',now());
insert into auth.sessions values ('cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','abababab-abab-4bab-8bab-abababababab',null);
insert into public.hwmt_backend_settings(user_id,enabled,minute_of_day,time_zone,word_threshold,first_day,ai_consent_version,ai_consent_at,ai_consent_id)
 values('abababab-abab-4bab-8bab-abababababab',true,1439,'UTC',1200,'2026-11-28',1,now(),'dededede-dede-4ede-8ede-dededededede');
set local role service_role;
do $$declare token uuid;begin
 token:=public.acquire_journal_ai_request('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','dededede-dede-4ede-8ede-dededededede');
 if token is null then raise exception 'Unlisted verified account denied';end if;
 if not public.journal_ai_request_current('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','dededede-dede-4ede-8ede-dededededede',token) then raise exception 'Current request denied';end if;
 if public.acquire_journal_ai_request('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','dededede-dede-4ede-8ede-dededededede') is not null then raise exception 'Concurrent request admitted';end if;
 perform public.release_journal_ai_request('abababab-abab-4bab-8bab-abababababab',gen_random_uuid());
 if not public.journal_ai_request_current('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','dededede-dede-4ede-8ede-dededededede',token) then raise exception 'Stale release removed current request';end if;
 if public.acquire_journal_ai_request('bcbcbcbc-bcbc-4cbc-8cbc-bcbcbcbcbcbc','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','dededede-dede-4ede-8ede-dededededede') is not null then raise exception 'Cross-account session accepted';end if;
 perform public.release_journal_ai_request('abababab-abab-4bab-8bab-abababababab',token);
end $$;
reset role;
update public.hwmt_backend_settings set ai_consent_id=gen_random_uuid() where user_id='abababab-abab-4bab-8bab-abababababab';
set local role service_role;
do $$begin
 if public.acquire_journal_ai_request('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','dededede-dede-4ede-8ede-dededededede') is not null then raise exception 'Old consent admitted';end if;
end $$;
reset role;
do $$declare token uuid; consent uuid;begin
 select ai_consent_id into consent from public.hwmt_backend_settings where user_id='abababab-abab-4bab-8bab-abababababab';
 token:=public.acquire_journal_ai_request('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd',consent);
 if token is null then raise exception 'Replacement consent could not acquire';end if;
 update auth.sessions set not_after=now()-interval '1 second' where id='cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd';
 if public.journal_ai_request_current('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd',consent,token) then raise exception 'Expired session stayed current';end if;
 update auth.sessions set not_after=null where id='cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd';
 update public.hwmt_backend_settings set ai_consent_id=gen_random_uuid() where user_id='abababab-abab-4bab-8bab-abababababab';
 if public.journal_ai_request_current('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd',consent,token) then raise exception 'Replaced consent stayed current';end if;
 perform public.release_journal_ai_request('abababab-abab-4bab-8bab-abababababab',token);
end $$;
insert into journal_internal.account_deletions(user_id,request_id) values('abababab-abab-4bab-8bab-abababababab',gen_random_uuid());
set local role service_role;
do $$begin
 if public.acquire_journal_ai_request('abababab-abab-4bab-8bab-abababababab','cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd',(select ai_consent_id from public.hwmt_backend_settings where user_id='abababab-abab-4bab-8bab-abababababab')) is not null then raise exception 'Deleting account admitted';end if;
end $$;
reset role;
set local role authenticated;
do $$begin
 begin perform public.acquire_journal_ai_request(gen_random_uuid(),gen_random_uuid(),gen_random_uuid());raise exception 'Client lease access';exception when insufficient_privilege then null;end;
end $$;
reset role;
rollback;
select 'PASS shared text unlisted-account/session/consent/concurrency/deletion/access contracts';
