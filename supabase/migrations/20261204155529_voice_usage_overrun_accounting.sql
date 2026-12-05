-- Owner-approved accounting constraint fix; no allowance, grant, or function change.
begin;
select pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
select pg_advisory_xact_lock(6190421);
do $$begin
 if not exists(select 1 from pg_constraint where conrelid='journal_private.talk_voice_reservations'::regclass and conname='talk_voice_reservations_check' and pg_get_constraintdef(oid)='CHECK (((used_seconds >= 0) AND (used_seconds <= reserved_seconds)))') then
  raise exception 'Unreviewed reservation constraint';
 end if;
end $$;
alter table journal_private.talk_voice_reservations drop constraint talk_voice_reservations_check;
alter table journal_private.talk_voice_reservations add constraint talk_voice_reservations_check check(used_seconds>=0);
commit;
