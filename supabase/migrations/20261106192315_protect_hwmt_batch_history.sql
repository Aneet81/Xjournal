-- Additive compatibility guard: older restored clients must not erase HWMT audit receipts.
-- No table/row/backfill/deletion or RPC/auth-policy change.
create function public.protect_hwmt_batch_history() returns trigger
language plpgsql security invoker set search_path='' as $$
declare metadata jsonb:=new.payload->'hwmt'; prior jsonb; next_batches jsonb; total bigint; unique_ids bigint;
begin
 if new.payload ? 'hwmt' then
  if jsonb_typeof(metadata) is distinct from 'object' or metadata->>'version' is distinct from '1'
     or lower(metadata->>'owner') is distinct from 'account:'||new.user_id::text
     or jsonb_typeof(metadata->'batches') is distinct from 'array' then
   raise exception 'Invalid owner-scoped HWMT metadata' using errcode='23514';
  end if;
  if exists(select 1 from jsonb_array_elements(metadata->'batches') b where
      jsonb_typeof(b) is distinct from 'object' or jsonb_typeof(b->'id') is distinct from 'string' or coalesce(b->>'id','')='') then
   raise exception 'Invalid HWMT batch identity' using errcode='23514';
  end if;
  select count(*),count(distinct b->>'id'),coalesce(jsonb_object_agg(b->>'id',b),'{}'::jsonb)
   into total,unique_ids,next_batches from jsonb_array_elements(metadata->'batches') b;
  if total<>unique_ids then raise exception 'Duplicate HWMT batch identity' using errcode='23514';end if;
 end if;
 if tg_op='UPDATE' and old.payload ? 'hwmt' then
  if not(new.payload ? 'hwmt') or metadata->>'owner' is distinct from old.payload#>>'{hwmt,owner}'
     or metadata->'legacy' is distinct from old.payload#>'{hwmt,legacy}' then
   raise exception 'A compatible app must retain HWMT source and batch history' using errcode='23514';
  end if;
  for prior in select value from jsonb_array_elements(old.payload#>'{hwmt,batches}') loop
   if (next_batches->(prior->>'id')) is distinct from prior then
    raise exception 'Existing HWMT batches are immutable; append a linked reviewed replacement' using errcode='23514';
   end if;
  end loop;
 end if;
 return new;
end $$;
revoke all on function public.protect_hwmt_batch_history() from public,anon,authenticated;
create trigger retain_hwmt_batch_history before insert or update on public.daily_findings
 for each row execute function public.protect_hwmt_batch_history();
