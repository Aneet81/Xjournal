begin;
-- Additive, service-only read. No table data, consent, grants on journals or admission changes.
create function journal_private.read_live_journal_day(
 p_owner uuid,p_talk uuid,p_claim uuid,p_session uuid,p_consent uuid,p_provider text,p_date text
) returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
 c journal_private.call_controls;
 authority jsonb;
 day date;
 entry public.journal_entries;
 fields jsonb;
 result jsonb;
 key text;
begin
 -- Never let PostgreSQL's permissive date parser normalize model arguments.
 if p_date is null or p_date !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
  return jsonb_build_object('status','invalid_arguments');
 end if;
 begin
  day:=p_date::date;
  if to_char(day,'YYYY-MM-DD')<>p_date or extract(year from day)<1 then raise invalid_datetime_format;end if;
 exception when invalid_datetime_format or datetime_field_overflow then
  return jsonb_build_object('status','invalid_arguments');
 end;
 perform pg_advisory_xact_lock_shared(hashtextextended('xjournal_privacy_writes',0));
 select * into c from journal_private.call_controls
  where user_id=p_owner and talk_id=p_talk and claim=p_claim;
 if not found or c.session_id is distinct from p_session or c.consent_id is distinct from p_consent
  or c.provider_id is distinct from p_provider or p_provider is null then
  return jsonb_build_object('status','access_denied');
 end if;
 authority:=public.journal_call_state(p_owner,p_talk,p_claim);
 if c.state<>'open' or authority->>'state'<>'open' or (authority->>'valid')::boolean is distinct from true then
  return jsonb_build_object('status','access_denied');
 end if;
 select * into entry from public.journal_entries where user_id=c.user_id and day_key=day;
 if not found then return jsonb_build_object('status','not_found');end if;
 if entry.payload ? 'dayKey' and entry.payload->>'dayKey' is distinct from p_date then
  return jsonb_build_object('status','unavailable');
 end if;
 fields:=jsonb_build_object('dayKey',p_date);
 foreach key in array array['journal','wakeUp','bedtime','studyHours','workHours','didRight','didWrong','learned','forTomorrow'] loop
  if coalesce(jsonb_typeof(entry.payload->key),'null') not in ('string','null') then
   return jsonb_build_object('status','unavailable');
  end if;
  fields:=fields||jsonb_build_object(key,entry.payload->key);
 end loop;
 foreach key in array array['rating','ratingNumber'] loop
  if coalesce(jsonb_typeof(entry.payload->key),'null') not in ('number','null') then
   return jsonb_build_object('status','unavailable');
  end if;
  fields:=fields||jsonb_build_object(key,entry.payload->key);
 end loop;
 if jsonb_typeof(fields->'rating')='number' and
  ((fields->>'rating')::numeric not between 0 and 5 or trunc((fields->>'rating')::numeric)<>(fields->>'rating')::numeric) then
  return jsonb_build_object('status','unavailable');
 end if;
 result:=jsonb_build_object('status','found','fields',fields,'revision',entry.revision::text,
  'cloudUpdatedAt',entry.updated_at);
 if octet_length(convert_to(result::text,'UTF8'))>24000 then return jsonb_build_object('status','too_large');end if;
 return result;
end $$;
revoke all on function journal_private.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text) from public,anon,authenticated;
grant usage on schema journal_private to service_role;
grant execute on function journal_private.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text) to service_role;

-- Invoker wrapper keeps privileged implementation private; no caller JWT/owner inference here.
create function public.read_live_journal_day(
 p_owner uuid,p_talk uuid,p_claim uuid,p_session uuid,p_consent uuid,p_provider text,p_date text
) returns jsonb language sql volatile security invoker set search_path='' as $$
 select journal_private.read_live_journal_day(p_owner,p_talk,p_claim,p_session,p_consent,p_provider,p_date);
$$;
revoke all on function public.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text) to service_role;
comment on function public.read_live_journal_day(uuid,uuid,uuid,uuid,uuid,text,text) is
 'Service-only saved daily fields for an active, authenticated and consent-bound Live call; no writes.';
commit;
