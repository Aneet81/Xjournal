// Run with PGLITE_MODULE pointing to an installed pinned @electric-sql/pglite ESM entry.
// Disposable in-memory SQL checks only; no hosted connection or user content.
import fs from 'node:fs/promises';
import assert from 'node:assert/strict';
const { PGlite } = await import(process.env.PGLITE_MODULE || '@electric-sql/pglite');
const db = new PGlite();
const op='11111111-1111-4111-8111-111111111111', member='22222222-2222-4222-8222-222222222222', other='33333333-3333-4333-8333-333333333333';
const sid='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
await db.exec(`create role anon; create role authenticated; create role service_role; create schema auth; create schema journal_private;
create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,created_at timestamptz default now(),deleted_at timestamptz,banned_until timestamptz);
create table auth.sessions(id uuid primary key,user_id uuid,not_after timestamptz);
create function auth.jwt() returns jsonb language sql as $$ select current_setting('request.jwt.claims',true)::jsonb $$;
create function auth.uid() returns uuid language sql as $$ select (auth.jwt()->>'sub')::uuid $$;
grant usage on schema auth to authenticated; grant execute on function auth.uid(),auth.jwt() to authenticated;
create table journal_private.owner_emails(email text primary key);
create table public.journal_entries(user_id uuid,payload jsonb); alter table public.journal_entries enable row level security;
create policy own_rows on public.journal_entries for select to authenticated using(user_id=auth.uid()); grant select on public.journal_entries to authenticated;
create table public.session_conversations(updated_at timestamptz,payload jsonb);
create table public.hwmt_backend_jobs(state text);
create table public.hwmt_backend_settings(user_id uuid,enabled boolean,updated_at timestamptz default now(),ai_consent_version int,ai_consent_at timestamptz,ai_consent_id uuid);
grant select on public.hwmt_backend_settings to service_role;
insert into public.hwmt_backend_settings values('${other}',true,now(),1,now(),'${sid}');
insert into auth.users(id,email,email_confirmed_at) values('${op}','operator@example.invalid',now()),('${member}','member@example.invalid',now()),('${other}','other@example.invalid',now());
insert into auth.sessions values('${sid}','${op}',now()+interval '1 day');
insert into journal_private.owner_emails values('member@example.invalid');
insert into public.journal_entries values('${member}','{"journal":"synthetic-private"}');
insert into public.session_conversations values(now(),'{"transcript":"synthetic-private"}');
insert into public.hwmt_backend_jobs values('held');`);
await db.exec(await fs.readFile(new URL('../operator_access_candidate.sql',import.meta.url),'utf8'));
await db.exec(`insert into journal_private.app_operators(user_id) values('${op}');`);
async function identity(id=op,session=sid,role='authenticated') { await db.exec(`reset role; select set_config('request.jwt.claims','${JSON.stringify({sub:id,session_id:session,role})}',false); set role ${role};`); }
async function query(sql) { return (await db.query(sql)).rows[0]?.value; }
async function denied(sql, code='42501') { await assert.rejects(()=>db.query(sql),error=>error.code===code); }
await identity(member); await denied('select public.app_operator_overview()');
await denied('select * from journal_private.app_operators');
await identity(op,sid,'anon'); await denied('select public.app_operator_overview()');
await identity(); const overview=await query('select public.app_operator_overview() as value');
assert.equal(overview.accounts,3); assert.equal(overview.approved_accounts,1); assert.equal(overview.saved_talks,1); assert.equal(overview.jobs_needing_attention,1); assert.equal(overview.billing,null);
assert(!JSON.stringify(overview).includes('synthetic-private'));
assert.equal((await db.query('select * from public.journal_entries')).rows.length,0,'operator must not gain journal rows');
const users=await query('select public.app_operator_accounts(null,2) as value');assert.equal(users.length,2);assert.deepEqual(Object.keys(users[0]).sort(),['allowed','confirmed','created_at','email','id']);
assert.equal((await query(`select public.app_operator_accounts('${member}',50) as value`)).length,1);
await denied('select public.app_operator_accounts(null,101)','22023');
await denied(`select public.app_operator_set_access('${other}',true,true)`,'40001');
assert.equal((await query(`select public.app_operator_set_access('${other}',true,false) as value`)).allowed,true);
assert.equal((await query(`select public.app_operator_set_access('${other}',true,false) as value`)).allowed,true,'retry');
assert.equal((await query(`select public.app_operator_set_access('${other}',false,true) as value`)).allowed,false);
await identity(op,'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');await denied('select public.app_operator_overview()');
await db.exec('reset role'); await db.exec(`update auth.users set banned_until=now()+interval '1 day' where id='${op}'`);
await identity();await denied('select public.app_operator_overview()');
await db.exec('reset role');await db.exec(`update auth.users set banned_until=null where id='${op}'; update auth.sessions set not_after=now()-interval '1 second';`);
await identity();await denied('select public.app_operator_overview()');
await db.exec('reset role');await db.exec(`delete from auth.sessions`);await identity();await denied('select public.app_operator_overview()');
await db.exec('reset role');
assert.equal((await db.query(`select enabled from public.hwmt_backend_settings where user_id='${other}'`)).rows[0].enabled,false);
await db.exec(`update public.hwmt_backend_settings set enabled=true; set role service_role`);
assert.equal((await db.query(`select public.hwmt_ai_sharing_allowed('${other}','${sid}') as allowed`)).rows[0].allowed,false,'stale schedule cannot bypass blocked membership');
await db.exec('reset role');assert.equal((await db.query('select count(*)::int as n from public.journal_entries')).rows[0].n,1);
await db.close();console.log('PASS operator SQL: roles, live session, bans, metadata-only scope, pagination, CAS/retry and retained journal');
