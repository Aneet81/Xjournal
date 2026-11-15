// Read-only, owner-filtered projections. Never select a content-bearing payload.
export async function loadOverview(client, owner, signal) {
  const count = (table) => client.from(table).select('record_key', { count: 'exact', head: true }).eq('user_id', owner).abortSignal(signal);
  const responses = await Promise.all([
    count('session_conversations'), count('journal_entries'), count('daily_findings'),
    client.from('hwmt_backend_jobs').select('id', { count: 'exact', head: true }).eq('user_id', owner).in('state', ['failed', 'held']).abortSignal(signal),
    client.from('session_conversations').select('day_key,revision,updated_at,state:payload->>state').eq('user_id', owner).order('updated_at', { ascending: false }).limit(50).abortSignal(signal),
    client.from('hwmt_backend_jobs').select('day_key,state,attempts,created_at,completed_at').eq('user_id', owner).order('created_at', { ascending: false }).limit(50).abortSignal(signal),
    client.from('hwmt_backend_settings').select('enabled,managed,minute_of_day,time_zone,word_threshold').eq('user_id', owner).maybeSingle().abortSignal(signal),
  ]);
  for (const response of responses) if (response.error) throw new Error('read_failed');
  const counts = responses.slice(0, 4).map(r => r.count);
  if (counts.some(n => !Number.isSafeInteger(n) || n < 0)) throw new Error('count_unavailable');
  if (!Array.isArray(responses[4].data) || !Array.isArray(responses[5].data)) throw new Error('invalid_response');
  return { counts, sessions: responses[4].data, jobs: responses[5].data, settings: responses[6].data };
}
export function journalDate(value) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value || '')) return 'Unknown date';
  return new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', year: 'numeric', timeZone: 'UTC' }).format(new Date(value + 'T12:00:00Z'));
}
export function timestamp(value) {
  const date = value ? new Date(value) : null;
  return date && Number.isFinite(date.getTime()) ? date.toLocaleString(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }) : '—';
}
export function schedule(settings) {
  if (!settings) return ['Not configured', 'No backend schedule has been saved.'];
  if (!settings.enabled || !settings.managed) return ['Paused', 'Automatic backend analysis is not enabled.'];
  const n = settings.minute_of_day;
  if (!Number.isInteger(n) || n < 0 || n > 1439) return ['Unavailable', 'The saved schedule could not be read.'];
  return [String(Math.floor(n / 60)).padStart(2, '0') + ':' + String(n % 60).padStart(2, '0'), `${settings.time_zone} · ${settings.word_threshold.toLocaleString()} user-word threshold. Shorter saved sessions wait for the selected time.`];
}
