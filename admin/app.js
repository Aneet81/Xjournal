import { config } from './config.js';
import { loadOverview, journalDate, timestamp, schedule } from './data.js';
const $ = id => document.getElementById(id);
const callbackError = new URLSearchParams(location.hash.slice(1)).has('error');
if (callbackError) history.replaceState(null, '', location.pathname);
const client = window.supabase.createClient(config.url, config.key, {
  auth: { storage: sessionStorage, storageKey: 'journal-admin-auth-v1', persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
});
let generation = 0, owner = null, controller = null, snapshot = null, checkedAt = null, email = '';
let accessTask = 0;
const states = { ended: 'Ended', interrupted: 'Interrupted', capturing: 'Capturing', running: 'Running', waiting: 'Waiting', failed: 'Failed', held: 'Held for review', complete: 'Complete' };
function clear() {
  generation++; controller?.abort(); controller = null; owner = null; snapshot = null; checkedAt = null;
  $('dashboard').hidden = true; $('login').hidden = false; $('account').textContent = '';
  $('sessions').replaceChildren(); $('jobs').replaceChildren();
  for (const id of ['sessions-count', 'journals-count', 'findings-count', 'attention-count']) $(id).textContent = '—';
  $('schedule-title').textContent = '—'; $('schedule-detail').textContent = '';
  $('refresh').disabled = false;
}
function cell(row, value) { const td = document.createElement('td'); td.textContent = value; row.append(td); return td; }
function badge(row, value) {
  const td = cell(row, ''); const span = document.createElement('span');
  span.className = 'badge' + (['failed', 'held', 'interrupted'].includes(value) ? ' warn' : ['running', 'waiting', 'capturing'].includes(value) ? ' neutral' : '');
  span.textContent = states[value] || 'Unknown'; td.append(span);
}
function empty(body, message, columns) { const row = document.createElement('tr'); const td = cell(row, message); td.colSpan = columns; td.className = 'empty'; body.append(row); }
function renderSessions() {
  const body = $('sessions'); body.replaceChildren(); if (!snapshot) return;
  const filter = $('session-filter').value;
  const rows = snapshot.sessions.filter(s => filter === 'all' || s.state === filter);
  for (const s of rows) { const row = document.createElement('tr'); cell(row, journalDate(s.day_key)); badge(row, s.state); cell(row, Number.isSafeInteger(s.revision) ? s.revision : '—'); cell(row, timestamp(s.updated_at)); body.append(row); }
  if (!rows.length) empty(body, filter === 'all' ? 'No conversations saved yet.' : 'No matching sessions in the latest 50 saves.', 4);
}
function render() {
  snapshot.counts.forEach((n, i) => $([ 'sessions-count', 'journals-count', 'findings-count', 'attention-count' ][i]).textContent = n.toLocaleString());
  renderSessions(); const body = $('jobs'); body.replaceChildren();
  for (const j of snapshot.jobs) { const row = document.createElement('tr'); cell(row, journalDate(j.day_key)); badge(row, j.state); cell(row, Number.isSafeInteger(j.attempts) ? j.attempts : '—'); cell(row, timestamp(j.created_at)); cell(row, timestamp(j.completed_at)); body.append(row); }
  if (!snapshot.jobs.length) empty(body, 'No backend jobs recorded yet.', 5);
  const [title, detail] = schedule(snapshot.settings); $('schedule-title').textContent = title; $('schedule-detail').textContent = detail;
}
async function refresh() {
  if (!owner || controller) return;
  const current = generation, currentOwner = owner, request = new AbortController(); controller = request;
  const timeout = setTimeout(() => request.abort(), 20000); $('refresh').disabled = true;
  $('sync-status').textContent = checkedAt ? `Checking · last successful check ${timestamp(checkedAt)}` : 'Loading saved data…';
  try {
    const result = await loadOverview(client, currentOwner, request.signal);
    if (current !== generation || currentOwner !== owner) return;
    snapshot = result; checkedAt = new Date().toISOString(); render(); document.body.classList.remove('stale');
    $('sync-status').textContent = `Checked ${timestamp(checkedAt)} · server-saved data`;
  } catch {
    if (current !== generation) return;
    document.body.classList.add('stale');
    $('sync-status').textContent = checkedAt ? `Refresh failed · showing data checked ${timestamp(checkedAt)}` : 'Could not load saved data. Check your connection and retry.';
  } finally { clearTimeout(timeout); if (controller === request) { controller = null; $('refresh').disabled = false; } }
}
async function authorize() {
  const ticket = ++accessTask;
  clear(); const scope = generation;
  try {
    const { data, error } = await client.auth.getUser();
    if (ticket !== accessTask || scope !== generation) return;
    if (error || !data.user) return;
    const access = await client.rpc('is_legacy_dashboard_user');
    if (ticket !== accessTask || scope !== generation) return;
    if (access.error || access.data !== true) { $('auth-message').textContent = 'This account does not have access to this personal dashboard.'; await client.auth.signOut({ scope: 'local' }); return; }
    owner = data.user.id; $('account').textContent = data.user.email || 'Your account';
    $('login').hidden = true; $('dashboard').hidden = false; $('auth-message').textContent = ''; await refresh();
  } catch { if (ticket === accessTask) $('auth-message').textContent = 'Could not verify access. Please sign in again.'; }
}
$('email-form').addEventListener('submit', async e => {
  e.preventDefault(); const button = e.submitter; button.disabled = true; email = $('email').value.trim();
  $('auth-message').textContent = 'Sending your sign-in link…';
  try {
    const { error } = await client.auth.signInWithOtp({ email, options: { shouldCreateUser: false, emailRedirectTo: config.redirectUrl } });
    if (error) throw error;
    $('auth-message').textContent = 'Check your email and open the newest sign-in link. It will bring you back to this dashboard. You can close this tab after the new one opens.';
  } catch { $('auth-message').textContent = 'Could not send a sign-in link. Use your existing Journal Voice email, check your connection, or try again later.'; }
  finally { button.disabled = false; }
});
$('signout').addEventListener('click', async () => { ++accessTask; clear(); await client.auth.signOut({ scope: 'local' }); $('auth-message').textContent = 'Signed out of this dashboard.'; });
$('refresh').addEventListener('click', refresh); $('session-filter').addEventListener('change', renderSessions);
client.auth.onAuthStateChange((event) => {
  if (event === 'SIGNED_OUT') { ++accessTask; clear(); }
  if (event === 'SIGNED_IN') { ++accessTask; clear(); setTimeout(authorize, 0); }
});
document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
setInterval(() => { if (!document.hidden) refresh(); }, 15000);
await authorize();

if (callbackError && !owner) $('auth-message').textContent = 'That sign-in link is invalid or expired. Request a new link and open only the newest email.';
