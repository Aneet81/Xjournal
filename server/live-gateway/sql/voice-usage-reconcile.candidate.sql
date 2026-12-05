-- One reviewed administrative resolution; no new stored function or client access.
-- Caller must BEGIN, set three transaction-local journal_reconcile UUID settings,
-- then run this file and COMMIT. Any failed assertion must ROLLBACK.
do $$
declare c journal_private.call_controls; r journal_private.talk_voice_reservations;
 o uuid:=current_setting('journal_reconcile.owner')::uuid;
 t uuid:=current_setting('journal_reconcile.talk')::uuid;
 rid uuid:=current_setting('journal_reconcile.reservation')::uuid;
begin
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 perform pg_advisory_xact_lock(6190421);
 select * into strict c from journal_private.call_controls where user_id=o and talk_id=t for update;
 select * into strict r from journal_private.talk_voice_reservations where owner_id=o and id=rid for update;
 if c.state<>'closed' or c.final is distinct from true or c.seconds is distinct from 634::numeric or c.voice_budget_hold is distinct from true or c.voice_reservation is distinct from rid
  or c.provider_id is distinct from current_setting('journal_reconcile.provider') or c.voice_deadline is distinct from current_setting('journal_reconcile.deadline')::timestamptz
  or r.deadline is distinct from current_setting('journal_reconcile.deadline')::timestamptz or r.budget_day is distinct from current_setting('journal_reconcile.budget_day')::date
  or r.talk_id is distinct from t or r.reserved_seconds<>600 or r.used_seconds is not null then raise exception 'Reconciliation snapshot changed';end if;
 update journal_private.talk_voice_reservations set used_seconds=634 where owner_id=o and id=rid;
 update journal_private.call_controls set voice_budget_hold=false where user_id=o and talk_id=t;
end $$;
