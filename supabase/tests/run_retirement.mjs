// Synthetic isolated database only. Does not load credentials or private source exports.
import fs from 'node:fs/promises';
import {pathToFileURL} from 'node:url';
const {PGlite}=await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db=new PGlite();
const root=new URL('../migrations/',import.meta.url);
const name='20261109022427_retire_legacy_voice_storage.sql';
const require=(ok,msg)=>{if(!ok)throw new Error(msg)};
try {
 await db.exec(`create role anon;create role authenticated; create role service_role bypassrls;create schema auth;
 create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);
 create function auth.uid() returns uuid language sql stable as $$ select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid $$;
 grant usage on schema auth,public to authenticated,anon;`);
 for(const f of (await fs.readdir(root)).filter(f=>f.endsWith('.sql')&&f!==name).sort())await db.exec(await fs.readFile(new URL(f,root),'utf8'));
 for(const f of ['session_contributions.sql','full_transcript_sessions.sql']) {
  // Existing synthetic regression suites also seed canonical pre-retirement states.
  await db.exec((await fs.readFile(new URL(f,import.meta.url),'utf8')).replace('rollback;','commit;'));
 }
 await db.exec(`insert into public.conversations(user_id,record_key,day_key,payload)
 values('55555555-5555-4555-8555-555555555555','BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB','2000-01-01','{"id":"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB","startedAt":1,"nextSequence":1}');
 insert into public.transcript_fragments(user_id,record_key,conversation_key,payload)
 values('55555555-5555-4555-8555-555555555555','synthetic-piece','BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB','{"text":"Synthetic words."}');`);
 const fingerprint=async(t)=>JSON.stringify((await db.query(`select to_jsonb(t) as r from ${t} t order by user_id,record_key`)).rows);
 const protectedTables=['public.journal_entries','public.daily_findings','public.profile_decisions'];
 const before=await Promise.all(protectedTables.map(fingerprint));
 const old=await fingerprint('public.transcript_fragments');
 const migration=await fs.readFile(new URL(name,root),'utf8');
 await db.exec('begin');await db.exec(migration);await db.exec('rollback');
 require(old===await fingerprint('public.transcript_fragments'),'Rollback lost raw sources');
 require((await db.query("select to_regclass('journal_internal.retired_voice_sessions') as t")).rows[0].t===null,'Rollback left tombstones');
 await db.exec('begin');await db.exec(migration);await db.exec('commit');
 require(JSON.stringify(before)===JSON.stringify(await Promise.all(protectedTables.map(fingerprint))),'Journal/findings/profile changed');
 for(const t of ['conversations','transcript_fragments','daily_conversations','journal_contributions','import_batches'])require((await db.query(`select to_regclass('public.${t}') as t`)).rows[0].t===null,'Old table survives: '+t);
 require((await db.query("select count(*)::int n from public.session_conversations where payload->>'schemaVersion'<>'4'")).rows[0].n===0,'Old format survives');
 require((await db.query('select count(*)::int n from public.session_contributions')).rows[0].n===1,'Wrong remaining receipts');
 await db.exec(`begin;set local role authenticated;
 select set_config('request.jwt.claims','{"sub":"77777777-7777-4777-8777-777777777777"}',true);
 do $$ declare p jsonb; a jsonb;begin
 select payload into p from public.session_conversations limit 1;
 a:=public.checkpoint_session_conversation(p,0);
 if a->>'revision'<>p->>'revision' then raise exception 'Replay receipt changed';end if;
 if exists(select 1 from journal_internal.retired_voice_sessions) then raise exception 'Other owner tombstones leaked';end if;
 perform public.sync_journal_records('[{"table":"journal_entries","record_key":"2026-11-10","day_key":"2026-11-10","expected_revision":0,"payload":{"dayKey":"2026-11-10","journal":"Still works."}}]');
 begin perform public.sync_journal_records('[{"table":"transcript_fragments","record_key":"revive","expected_revision":0,"payload":{}}]');raise exception 'Legacy writer accepted';exception when raise_exception then if sqlerrm='Legacy writer accepted' then raise;end if;end;
 end $$;rollback;`);
 await db.exec(`begin;set local role authenticated;
 select set_config('request.jwt.claims','{"sub":"55555555-5555-4555-8555-555555555555"}',true);
 do $$ declare p jsonb;begin
 p:='{"schemaVersion":4,"conversationID":"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB","revision":1,"dayKey":"2000-01-01","startedAt":1,"endedAt":2,"state":"ended","transcript":"User: Synthetic words."}';
 begin perform public.checkpoint_session_conversation(p,0);raise exception 'Resurrection accepted';exception when check_violation then null;end;
 begin insert into public.session_conversations(user_id,record_key,day_key,conversation_key,payload,revision) values(auth.uid(),'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','2000-01-01','BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB',p,1);raise exception 'Direct resurrection accepted';exception when check_violation then null;end;
 end $$;rollback;`);
 console.log('PASS: transactional rollback, protected journals/findings/profile, old table removal, current receipt/replay/write, owner isolation, RPC and direct resurrection rejection');
}finally{await db.close()}
