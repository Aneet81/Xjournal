-- Synthetic keyword-baseline query under existing owner RLS. No schema changes.
begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('11111111-1111-4111-8111-111111111111','topic-owner@example.invalid',now()),
 ('22222222-2222-4222-8222-222222222222','topic-other@example.invalid',now());
insert into journal_private.owner_emails values ('topic-owner@example.invalid'),('topic-other@example.invalid');
insert into public.journal_entries(user_id,record_key,day_key,payload)
 select '11111111-1111-4111-8111-111111111111',to_char(date '2000-01-01'+n,'YYYY-MM-DD'),date '2000-01-01'+n,
 jsonb_build_object('journal','GUITAR. Guitar.','learned','practice') from generate_series(0,4) n;
insert into public.journal_entries(user_id,record_key,day_key,payload) values
 ('11111111-1111-4111-8111-111111111111','2999-01-01','2999-01-01','{"journal":"guitar practice future"}'),
 ('11111111-1111-4111-8111-111111111111','2000-02-01','2000-02-01','{"journal":"guitar only"}'),
 ('22222222-2222-4222-8222-222222222222','2000-03-01','2000-03-01','{"journal":"guitar practice private other owner"}');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}',true);
do $$
declare keys text[];
begin
 -- SQL meaning of SDK and(or(...guitar...),or(...practice...)); metadata only, hard three-row sentinel.
 select array_agg(record_key order by day_key desc) into keys from (
  select record_key,day_key from public.journal_entries
  where user_id='11111111-1111-4111-8111-111111111111' and day_key < date '2026-11-06'
   and ((payload->>'journal') ilike '%guitar%' or (payload->>'learned') ilike '%guitar%' or (payload->>'forTomorrow') ilike '%guitar%' or (payload->>'didRight') ilike '%guitar%' or (payload->>'didWrong') ilike '%guitar%')
   and ((payload->>'journal') ilike '%practice%' or (payload->>'learned') ilike '%practice%' or (payload->>'forTomorrow') ilike '%practice%' or (payload->>'didRight') ilike '%practice%' or (payload->>'didWrong') ilike '%practice%')
  order by day_key desc limit 3
 ) candidates;
 if keys is distinct from array['2000-01-05','2000-01-04','2000-01-03'] then raise exception 'Keyword AND/OR, case matching, ordering or hard bound failed'; end if;
 if exists(select 1 from public.journal_entries where payload->>'journal' ilike '%piano%') then raise exception 'No-match query returned evidence'; end if;
 if exists(select 1 from public.journal_entries where user_id='22222222-2222-4222-8222-222222222222' and payload->>'journal' ilike '%guitar%') then raise exception 'Cross-owner candidate metadata leaked'; end if;
end $$;
select set_config('request.jwt.claims','{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}',true);
do $$ begin
 if (select count(*) from public.journal_entries where payload->>'journal' ilike '%guitar%') <> 1 then raise exception 'Other allowed owner search isolation failed'; end if;
end $$;
reset role;
set local role anon;
do $$ begin
 begin
  perform record_key from public.journal_entries where payload->>'journal' ilike '%guitar%' limit 3;
  raise exception 'Anonymous metadata search allowed';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
select 'passed: literal keyword AND/OR, cross-field case-insensitive match, newest-first metadata bound, no matches, owner/nonowner/anonymous isolation; synthetic rows rolled back' as verification;
