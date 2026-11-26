// Entirely isolated PostgreSQL. No network, hosted credentials or real records.
import fs from 'node:fs/promises';
import {pathToFileURL} from 'node:url';
if(!process.env.PGLITE_MODULE)throw Error('Supply an existing test-only PGLITE_MODULE');
const {PGlite}=await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db=new PGlite();
try {
 await db.exec(`create role anon;create role authenticated;create role service_role bypassrls;
 create schema auth;create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);
 create function auth.uid() returns uuid language sql stable as $$select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid$$;
 create function auth.jwt() returns jsonb language sql stable as $$select nullif(current_setting('request.jwt.claims',true),'')::jsonb$$;
 grant usage on schema auth,public to anon,authenticated,service_role;`);
 const root=new URL('../migrations/',import.meta.url);
 for(const file of (await fs.readdir(root)).filter(x=>x.endsWith('.sql')&&!x.endsWith('_retire_legacy_voice_storage.sql')).sort()) {
  await db.exec(await fs.readFile(new URL(file,root),'utf8'));
 }
 // The newer deployed privacy baseline is a prerequisite, not part of this feature's deployment.
 // Only its empty synthetic parent shapes and source-lock contract are needed here.
 await db.exec(`create schema journal_internal;
 create table journal_internal.account_deletions(user_id uuid primary key);
 create table journal_internal.day_deletions(user_id uuid,day_key date,deleted boolean,generation bigint,request_id uuid not null,primary key(user_id,day_key));
 alter table public.hwmt_backend_jobs add column deletion_generation bigint not null default 0;
 create function journal_internal.hwmt_lock_sources(p_owner uuid,p_day date) returns void language plpgsql security invoker set search_path='' as $$begin perform 1 from public.session_conversations where user_id=p_owner and day_key=p_day for share;end$$;
 create function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) returns boolean language sql as $$select false$$;
 revoke all on function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) from public,anon,authenticated;
 grant execute on function public.hwmt_deletion_job_current(uuid,text,uuid,bigint) to service_role;
 grant usage on schema journal_internal to service_role;grant select on journal_internal.account_deletions,journal_internal.day_deletions to service_role;`);
 await db.exec(await fs.readFile(new URL('fixtures/hwmt_privacy_baseline.sql',import.meta.url),'utf8'));
 const candidate=await fs.readFile(new URL('../operations/hwmt_original_sources.sql',import.meta.url),'utf8');
 await db.exec(candidate);
 await db.exec(await fs.readFile(new URL('hwmt_original_sources.sql',import.meta.url),'utf8'));
 if(process.env.HWMT_TEST_CONTINUATIONS==='1') {
  await db.exec(await fs.readFile(new URL('../operations/hwmt_fairness_capacity.sql',import.meta.url),'utf8'));
  await db.exec(await fs.readFile(new URL('hwmt_fairness_capacity.sql',import.meta.url),'utf8'));
 }
 const users=await db.query('select count(*)::int as n from auth.users');
 if(users.rows[0].n!==0)throw Error('Synthetic fixture survived rollback');
 console.log('PASS: typed-only claim, exact source, clock eligibility, lease exclusion, append/retry, source immutability, owner/service isolation, deletion guard, rollback');
}finally{await db.close();}
