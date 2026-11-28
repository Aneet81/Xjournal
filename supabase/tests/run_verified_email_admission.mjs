// Isolated synthetic database only. No hosted credentials, emails, or real journal content.
import fs from 'node:fs/promises';
import {pathToFileURL} from 'node:url';
import assert from 'node:assert/strict';
const {PGlite}=await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db=new PGlite();
const candidate='20261127031714_verified_email_admission.sql';
const a='11111111-1111-4111-8111-111111111111', b='22222222-2222-4222-8222-222222222222';
const scalar=async sql=>(await db.query(sql)).rows[0].v;
const user=async id=>db.exec(`reset role;set role authenticated;select set_config('request.jwt.claims','${JSON.stringify({sub:id,role:'authenticated',user_metadata:{admin:true,email_verified:true}})}',false);`);
const root=new URL('../migrations/',import.meta.url);
try {
 await db.exec(`create role anon;create role authenticated;create role service_role bypassrls;create schema auth;
 create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,deleted_at timestamptz,banned_until timestamptz,is_anonymous boolean default false);
 create function auth.uid() returns uuid language sql stable as $$select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid$$;
 create function auth.jwt() returns jsonb language sql stable as $$select nullif(current_setting('request.jwt.claims',true),'')::jsonb$$;
 grant usage on schema auth,public to anon,authenticated,service_role;`);
 // pgvector is exercised with this admission migration by run_journal_embeddings.py on real disposable PostgreSQL.
 // Keep this WASM helper focused on admission/rollback; PGlite does not bundle vector.
 for(const file of (await fs.readdir(root)).filter(x=>x.endsWith('.sql')&&!x.endsWith('_retire_legacy_voice_storage.sql')&&x!==candidate&&!x.endsWith('_journal_embedding_pipeline.sql')).sort())await db.exec(await fs.readFile(new URL(file,root),'utf8'));
 await db.exec(`insert into auth.users(id,email,email_confirmed_at) values('${a}','existing@example.invalid',now()),('${b}','new@example.invalid',null);
 insert into journal_private.owner_emails values('existing@example.invalid');`);
 await user(a);await db.exec(`insert into public.journal_entries(user_id,record_key,day_key,payload) values('${a}','2000-01-01','2000-01-01','{"journal":"Synthetic A"}');`);await db.exec('reset role');
 const definition=await scalar(`select pg_get_functiondef('journal_private.is_journal_owner()'::regprocedure) as v`);
 const policies=await scalar(`select jsonb_agg(to_jsonb(p) order by tablename,policyname)::text as v from pg_policies p where schemaname='public'`);
 const migration=await fs.readFile(new URL(candidate,root),'utf8');
 await db.exec('begin');await db.exec(migration);await db.exec('rollback');
 assert.equal(await scalar(`select pg_get_functiondef('journal_private.is_journal_owner()'::regprocedure) as v`),definition,'Transactional rollback changed original helper');
 assert.equal(await scalar(`select to_regprocedure('public.is_legacy_dashboard_user()')::text as v`),null);
 await db.exec(migration);
 assert.equal(await scalar(`select jsonb_agg(to_jsonb(p) order by tablename,policyname)::text as v from pg_policies p where schemaname='public'`),policies,'Row ownership policies changed');
 for(const fn of ['public.is_journal_owner()','public.is_legacy_dashboard_user()','journal_private.is_legacy_dashboard_user()'])assert.equal(await scalar(`select has_function_privilege('anon','${fn}','execute') as v`),false,'Anonymous execute grant');
 await user(a);assert.equal(await scalar('select public.is_journal_owner() as v'),true);assert.equal(await scalar('select public.is_legacy_dashboard_user() as v'),true);
 await user(b);assert.equal(await scalar('select public.is_journal_owner() as v'),false,'Unverified user admitted');
 await db.exec(`reset role;update auth.users set email_confirmed_at=now() where id='${b}'`);
 await user(b);assert.equal(await scalar('select public.is_journal_owner() as v'),true,'Verified unlisted user denied');
 assert.equal(await scalar('select public.is_legacy_dashboard_user() as v'),false,'Customer gained dashboard admission');
 assert.equal(await scalar('select count(*)::int as v from public.journal_entries'),0,'Other journal visible');
 await db.exec(`insert into public.journal_entries(user_id,record_key,day_key,payload) values('${b}','2000-01-01','2000-01-01','{"journal":"Synthetic B"}');`);
 assert.equal(await scalar('select count(*)::int as v from public.journal_entries'),1);
 await user(a);assert.equal(await scalar('select count(*)::int as v from public.journal_entries'),1,'A saw B journal');
 assert.equal(await scalar("select payload->>'journal' as v from public.journal_entries"),'Synthetic A');await user(b);
 assert.equal((await db.query(`update public.journal_entries set payload='{"journal":"spoof"}' where user_id='${a}'`)).affectedRows,0);
 await assert.rejects(db.exec(`insert into public.journal_entries(user_id,record_key,day_key,payload) values('${a}','2000-01-02','2000-01-02','{}')`),/row-level security/);
 await db.exec('reset role');assert.equal(await scalar(`select count(*)::int as v from journal_private.owner_emails`),1,'Enrollment edited list');
 assert.equal(await scalar(`select count(*)::int as v from public.hwmt_backend_settings where user_id='${b}' and ai_consent_at is not null`),0,'Enrollment granted AI consent');
 for(const [field,value] of [['banned_until',"now()+interval '1 day'"],['deleted_at','now()'],['is_anonymous','true'],['email',"''"]]){
  await db.exec(`reset role;update auth.users set ${field}=${value} where id='${b}'`);await user(b);
  assert.equal(await scalar('select public.is_journal_owner() as v'),false,field+' admitted');
  assert.equal(await scalar('select public.is_legacy_dashboard_user() as v'),false);
  assert.equal(await scalar('select count(*)::int as v from public.journal_entries'),0,field+' read allowed');
  await db.exec(`reset role;update auth.users set banned_until=null,deleted_at=null,is_anonymous=false,email='new@example.invalid' where id='${b}'`);
 }
 await user('33333333-3333-4333-8333-333333333333');assert.equal(await scalar('select public.is_journal_owner() as v'),false,'JWT metadata created membership');
 await db.exec('reset role');
 const fingerprint=()=>scalar('select jsonb_agg(to_jsonb(j) order by user_id,record_key)::text as v from public.journal_entries j');
 const before=await fingerprint();
 await db.exec(await fs.readFile(new URL('../operations/rollback_verified_email_admission.sql',import.meta.url),'utf8'));
 assert.equal(await fingerprint(),before,'Rollback changed journal data');
 await user(a);assert.equal(await scalar('select public.is_journal_owner() as v'),true);
 await user(b);assert.equal(await scalar('select public.is_journal_owner() as v'),false,'Rollback failed to restore restriction');
 console.log('PASS: verified unlisted admission; unverified/missing/anonymous/banned/deleted denial; two-user RLS; no dashboard/AI grant; unchanged policies/data; transaction and deployment rollback');
}finally{await db.close();}
