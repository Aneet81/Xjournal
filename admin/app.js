import { config } from './config.js';
import { loadOverview, setAccess, timestamp } from './data.js';
const $ = id => document.getElementById(id);
const client = window.supabase.createClient(config.url, config.key, {
  auth: { storage: sessionStorage, storageKey: 'self-talk-operator-v1', persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
});
const callbackError = new URLSearchParams(location.hash.slice(1)).has('error');
if (callbackError) history.replaceState(null, '', location.pathname);
let generation = 0, operator = null, request = null, mutation = null, snapshot = null;
let after = null, pages = [], pending = null, accessTask = 0;
const metricIDs = ['accounts-count','approved-count','talks-count','attention-count'];
function clear() {
  generation++; request?.abort(); mutation?.abort(); request = mutation = null;
  operator = snapshot = pending = after = null; pages = [];
  $('confirm').disabled = false;
  $('dashboard').hidden = true; $('login').hidden = false; $('account').textContent = '';
  $('users').replaceChildren(); $('confirm-access').hidden = true;
  for (const id of metricIDs) $(id).textContent = '—';
  $('sync-status').textContent = ''; $('last-save').textContent = 'Not available';
  $('access-status').textContent = ''; $('refresh').disabled = false;
}
function cell(row, text) { const node = document.createElement('td'); node.textContent = text; row.append(node); }
function render() {
  const value = snapshot;
  [value.accounts,value.approved_accounts,value.saved_talks,value.jobs_needing_attention].forEach((n,i) => $(metricIDs[i]).textContent = n.toLocaleString());
  $('last-save').textContent = timestamp(value.latest_save_at);
  const body = $('users'); body.replaceChildren();
  for (const user of value.users) {
    const row = document.createElement('tr');
    cell(row, user.email ?? 'No email'); cell(row, user.confirmed ? 'Confirmed' : 'Email not confirmed');
    cell(row, user.allowed ? 'Allowed' : 'Blocked'); cell(row, timestamp(user.created_at));
    const td = document.createElement('td'), button = document.createElement('button');
    button.className = 'secondary'; button.textContent = user.allowed ? 'Block access' : 'Allow access';
    button.disabled = !user.confirmed || !user.email || mutation !== null;
    button.addEventListener('click', () => {
      pending = user; $('confirm-message').textContent = `${user.allowed ? 'Block' : 'Allow'} app access for ${user.email}? Saved journal data will stay intact.`;
      $('confirm-access').hidden = false; $('confirm').focus();
    });
    td.append(button); row.append(td); body.append(row);
  }
  if (!value.users.length) { const row = document.createElement('tr'); cell(row, 'No accounts on this page.'); body.append(row); }
  $('previous').disabled = !pages.length || mutation !== null;
  $('next').disabled = value.users.length < 50 || mutation !== null;
}
function deny() { ++accessTask; clear(); $('auth-message').textContent = 'App administrator access is required. A journal account does not grant administrator access.'; }
async function refresh() {
  if (!operator || request || mutation) return;
  const current = generation, currentOperator = operator, controller = new AbortController(); request = controller;
  const timeout = setTimeout(() => controller.abort(), 20000); $('refresh').disabled = true;
  $('sync-status').textContent = snapshot ? 'Checking · showing the previous check' : 'Checking app metadata…';
  try {
    const value = await loadOverview(client, controller.signal, after);
    if (current !== generation || currentOperator !== operator) return;
    snapshot = value; render();
    $('sync-status').textContent = `Database responded · checked ${timestamp(value.checked_at)}`;
    document.body.classList.remove('stale');
  } catch (error) {
    if (current !== generation) return;
    if (['42501','PGRST301','PGRST302'].includes(error.code)) { deny(); return; }
    document.body.classList.add('stale');
    $('sync-status').textContent = snapshot ? `Check failed · showing metadata from ${timestamp(snapshot.checked_at)}` : 'Could not check app metadata. The operator service may not be enabled yet. Retry.';
  } finally { clearTimeout(timeout); if (request === controller) { request = null; $('refresh').disabled = false; } }
}
async function authorize() {
  const ticket = ++accessTask; clear();
  try {
    const { data, error } = await client.auth.getUser();
    if (ticket !== accessTask || error || !data.user) return;
    operator = data.user.id; $('account').textContent = data.user.email || 'Administrator';
    // The server performs the actual distinct operator authorization on every RPC.
    $('login').hidden = true; $('dashboard').hidden = false; await refresh();
  } catch { if (ticket === accessTask) { clear(); $('auth-message').textContent = 'Could not verify your session. Sign in again.'; } }
}
$('email-form').addEventListener('submit', async event => {
  event.preventDefault(); const button = event.submitter; button.disabled = true;
  try {
    const { error } = await client.auth.signInWithOtp({ email: $('email').value.trim(), options: { shouldCreateUser: false, emailRedirectTo: config.redirectUrl } });
    if (error) throw error;
    $('auth-message').textContent = 'Open the newest sign-in link in your email.';
  } catch { $('auth-message').textContent = 'Could not send a sign-in link. Use an existing administrator account and retry.'; }
  finally { button.disabled = false; }
});
$('confirm').addEventListener('click', async () => {
  if (!pending || mutation || !operator) return;
  const user = pending, current = generation, controller = new AbortController(); mutation = controller;
  const timeout = setTimeout(() => controller.abort(), 20000);
  $('confirm').disabled = true; render();
  try {
    await setAccess(client, user, !user.allowed, controller.signal);
    if (current !== generation) return;
    $('access-status').textContent = 'Access updated. Existing work already sent to a service may still finish.';
  } catch (error) {
    if (current !== generation) return;
    if (['42501','PGRST301','PGRST302'].includes(error.code)) { deny(); return; }
    $('access-status').textContent = 'Access update was not confirmed. Refresh before retrying.';
  } finally {
    clearTimeout(timeout);
    if (mutation === controller) { mutation = null; pending = null; $('confirm-access').hidden = true; $('confirm').disabled = false; await refresh(); }
  }
});
$('cancel').addEventListener('click', () => { if (!mutation) { pending = null; $('confirm-access').hidden = true; } });
$('signout').addEventListener('click', async () => { ++accessTask; clear(); await client.auth.signOut({ scope: 'local' }); });
$('refresh').addEventListener('click', refresh);
$('next').addEventListener('click', () => { if (!request && !mutation && snapshot?.users.length === 50) { pages.push(after); after = snapshot.users.at(-1).id; pending = null; $('confirm-access').hidden = true; refresh(); } });
$('previous').addEventListener('click', () => { if (!request && !mutation && pages.length) { after = pages.pop(); pending = null; $('confirm-access').hidden = true; refresh(); } });
client.auth.onAuthStateChange(event => { if (event === 'SIGNED_OUT') { ++accessTask; clear(); } if (event === 'SIGNED_IN') { ++accessTask; clear(); setTimeout(authorize, 0); } });
document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
setInterval(() => { if (!document.hidden) refresh(); }, 15000);
await authorize();
if (callbackError && !operator) $('auth-message').textContent = 'This sign-in link is invalid or expired. Request a new link.';
