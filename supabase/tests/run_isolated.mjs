// Isolated PostgreSQL (PGlite) only. Never connects to a hosted project or loads private app data.
// Supply PGLITE_MODULE=/absolute/path/to/pglite/dist/index.js or install the pinned test-only package separately.
import fs from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
const modulePath=process.env.PGLITE_MODULE;
const {PGlite}=await import(modulePath ? pathToFileURL(modulePath).href : '@electric-sql/pglite');
const db=new PGlite();
try {
 await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
  create schema auth;
  create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);
  create function auth.uid() returns uuid language sql stable as $$ select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid $$;
  grant usage on schema auth,public to authenticated,anon;`);
 const root=new URL('../migrations/',import.meta.url);
 for(const file of (await fs.readdir(root)).filter(x=>x.endsWith('.sql')&&!x.endsWith('_retire_legacy_voice_storage.sql')).sort()) {
  if(['20261106120749_harden_daily_turn_integrity.sql','20261106120805_reconcile_daily_conversation_sources.sql','20261106143137_session_conversation_checkpoints.sql'].includes(file) || file.endsWith('_profile_decision_backup.sql')) {
   const snapshot=async()=>JSON.stringify((await db.query("select proname,md5(pg_get_functiondef(oid)) as hash,proacl::text from pg_proc where pronamespace='public'::regnamespace order by proname")).rows);
   const original=await snapshot();
   await db.exec('begin');
   await db.exec(await fs.readFile(new URL(file,root),'utf8'));
   await db.exec('rollback');
   if(original!==await snapshot()) throw new Error('Rollback failed to restore pre-repair functions/ACLs');
   if(file.endsWith('_session_conversation_checkpoints.sql') && (await db.query("select to_regclass('public.session_conversations') as present")).rows[0].present!==null) throw new Error('Rolled-back session table remains');
   if(file.endsWith('_profile_decision_backup.sql') && (await db.query("select to_regclass('public.profile_decisions') as present")).rows[0].present!==null) throw new Error('Rolled-back profile table remains');
   console.log('pre-repair -> draft -> rollback restores original definitions/ACLs');
  }
  if(file.endsWith('_restrict_session_table_privileges.sql')) await db.exec('grant all on public.session_conversations to public,anon,authenticated'); // Reproduce hosted default grants.
  if((file.endsWith('_session_contribution_receipts.sql') || file.endsWith('_profile_decision_backup.sql'))) await db.exec('alter default privileges in schema public grant all on tables to public,anon,authenticated');
  await db.exec(await fs.readFile(new URL(file,root),'utf8')); console.log('migration OK:',file);
  if((file.endsWith('_session_contribution_receipts.sql') || file.endsWith('_profile_decision_backup.sql'))) await db.exec('alter default privileges in schema public revoke all on tables from public,anon,authenticated');
  if(file.endsWith('_unique_session_receipt_identity.sql')) {
   // Prove a deployment encountering pre-existing aliases refuses without choosing/deleting evidence.
   await db.exec('begin; alter table public.session_contributions drop constraint session_contributions_owner_session_unique');
   let setup=await fs.readFile(new URL('session_contributions.sql',import.meta.url),'utf8');
   setup=setup.replace('begin;', '')
    .replace(/ -- A different UUID spelling[\s\S]*? begin\n  perform public.sync_journal_records\(jsonb_build_array\(jsonb_set/, ' begin\n  perform public.sync_journal_records(jsonb_build_array(jsonb_set')
    .replace('rollback;', '');
   await db.exec(setup);
   await db.exec(`insert into public.session_contributions(user_id,record_key,day_key,conversation_key,payload)
    select user_id,lower(record_key),day_key,lower(conversation_key),payload||jsonb_build_object('conversationID',lower(conversation_key))
    from public.session_contributions`);
   const before=JSON.stringify((await db.query('select row_to_json(r) from public.session_contributions r order by record_key')).rows);
   await db.exec('savepoint migration_attempt');
   try {
    await db.exec(await fs.readFile(new URL(file,root),'utf8'));
    throw new Error('Migration unexpectedly accepted existing receipt aliases');
   } catch(error) { if(error.code!=='23505') throw error; }
   await db.exec('rollback to migration_attempt');
   if(before!==JSON.stringify((await db.query('select row_to_json(r) from public.session_contributions r order by record_key')).rows)) throw new Error('Refused migration changed existing receipts');
   await db.exec('rollback');
   console.log('receipt migration refuses existing aliases without modifying either source; rollback restores constraint');
  }
 }
 const repairs=await Promise.all(['20261106120749_harden_daily_turn_integrity.sql','20261106120805_reconcile_daily_conversation_sources.sql'].map(file=>fs.readFile(new URL(file,root),'utf8')));
 for(const repair of repairs) await db.exec(repair);
 console.log('repair full-file replay OK');
 const before=JSON.stringify((await db.query("select proname,md5(pg_get_functiondef(oid)) as hash,proacl::text from pg_proc where pronamespace='public'::regnamespace order by proname")).rows);
 await db.exec('begin');
 for(const repair of repairs) await db.exec(repair);
 await db.exec('rollback');
 const after=JSON.stringify((await db.query("select proname,md5(pg_get_functiondef(oid)) as hash,proacl::text from pg_proc where pronamespace='public'::regnamespace order by proname")).rows);
 if(before!==after) throw new Error('Migration transaction rollback changed function definitions or ACLs');
 console.log('repair transaction rollback preserves function definitions/ACLs');
 for(const file of ['owner_isolation.sql','daily_conversations.sql','staged_turn_checkpoints.sql','reconcile_daily_turn_sources.sql','topic_memory.sql','session_conversations.sql','session_contributions.sql','hwmt_findings.sql','profile_decisions.sql','full_transcript_sessions.sql']) {
  const result=await db.exec(await fs.readFile(new URL(file,import.meta.url),'utf8'));
  const shared=result.flatMap(r=>r.rows??[]).find(r=>r.sql_reader_contract)?.sql_reader_contract;
  if(shared) {
   const fixture=JSON.stringify(shared,null,2)+'\n';
   if(process.env.SQL_READER_FIXTURE_OUT) await fs.writeFile(process.env.SQL_READER_FIXTURE_OUT,fixture);
   const tracked=new URL('../../MirrorJournalTests/Fixtures/DailyConversationSQLContract.json',import.meta.url);
   let expected; try { expected=await fs.readFile(tracked,'utf8'); } catch(error) { if(error.code!=='ENOENT') throw error; }
   if(expected!==undefined && JSON.stringify(JSON.parse(expected))!==JSON.stringify(JSON.parse(fixture))) throw new Error('Stored SQL contract differs from shared native fixture; regenerate and review explicitly');
   console.log('SQL/native contract fixtures:',shared.cases.length,expected===undefined?'generated (native fixture not yet present)':'match tracked native fixture');
  }
  console.log(file,JSON.stringify(result.at(-1).rows));
 }
 console.log('PASS: historical pre-retirement contracts; all fixtures rolled back. Run run_retirement.mjs for the final schema.');
} catch(error) {
 console.error('FAIL:',error.message,error.detail??'',error.where??''); process.exitCode=1;
} finally { await db.close(); }
