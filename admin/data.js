// Operator-only RPCs return reviewed metadata. No browser table/content reads or privileged key.
export async function loadOverview(client, signal, after = null) {
  const [overview, accounts] = await Promise.all([
    client.rpc('app_operator_overview').abortSignal(signal),
    client.rpc('app_operator_accounts', { p_after: after, p_limit: 50 }).abortSignal(signal),
  ]);
  for (const result of [overview, accounts]) {
    if (result.error) { const error = new Error('Operator request failed'); error.code = result.error.code; throw error; }
  }
  const value = overview.data;
  if (!value || !['accounts','approved_accounts','journal_days','saved_talks','jobs_needing_attention'].every(key => Number.isSafeInteger(value[key]) && value[key] >= 0)
      || !Number.isFinite(Date.parse(value.checked_at)) || !Array.isArray(accounts.data)
      || accounts.data.some(row => !/^[0-9a-f-]{36}$/i.test(row.id) || (row.email !== null && typeof row.email !== 'string') || typeof row.allowed !== 'boolean' || typeof row.confirmed !== 'boolean')) throw new Error('Invalid operator response');
  return { ...value, users: accounts.data };
}
export async function setAccess(client, row, allowed, signal) {
  const result = await client.rpc('app_operator_set_access', { p_user_id: row.id, p_allowed: allowed, p_expected: row.allowed }).abortSignal(signal);
  if (result.error) { const error = new Error('Access update failed'); error.code = result.error.code; throw error; }
  if (result.data?.id !== row.id || result.data?.allowed !== allowed) throw new Error('Unconfirmed access update');
  return result.data;
}
export function timestamp(value) {
  const date = value ? new Date(value) : null;
  return date && Number.isFinite(date.getTime()) ? date.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : 'Not available';
}
