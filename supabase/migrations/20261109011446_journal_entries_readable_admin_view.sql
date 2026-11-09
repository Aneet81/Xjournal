create view public.journal_entries_readable
with (security_invoker = true) as
select day_key as "Date",
payload->>'wakeUp' as "Wake up",
payload->>'studyHours' as "Study hr",
payload->>'workHours' as "Work hr",
payload->>'didRight' as "Things I did right",
payload->>'learned' as "Learned",
payload->>'forTomorrow' as "For tomorrow",
payload->>'journal' as "Journal",
payload->>'didWrong' as "Things I did wrong",
payload->>'bedtime' as "Sleep",
coalesce(payload->>'ratingNumber',payload->>'rating') as "Rating"
from public.journal_entries;
revoke all on public.journal_entries_readable from public, anon, authenticated;
comment on view public.journal_entries_readable is 'Admin-only journal display. No copied data. Application writes use journal_entries and revision-checked RPCs.';
