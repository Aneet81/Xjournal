// Isolated PostgreSQL (PGlite) only. Never connects to a hosted project or loads private app data.
// Supply PGLITE_MODULE=/absolute/path/to/pglite/dist/index.js or install the pinned test-only package separately.
import fs from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
const modulePath=process.env.PGLITE_MODULE;
const {PGlite}=await import(modulePath ? pathToFileURL(modulePath).href : '@electric-sql/pglite');
const db=new PGlite();
try {
 await db.exec(`create role anon; create role authenticated;
  create schema auth;
  create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);
  create function auth.uid() returns uuid language sql stable as $$ select (nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid $$;
  grant usage on schema auth,public to authenticated,anon;`);
 const root=new URL('../migrations/',import.meta.url);
 for(const file of (await fs.readdir(root)).filter(x=>x.endsWith('.sql')).sort()) {
  await db.exec(await fs.readFile(new URL(file,root),'utf8')); console.log('migration OK:',file);
 }
 for(const file of ['owner_isolation.sql','daily_conversations.sql','staged_turn_checkpoints.sql']) {
  const result=await db.exec(await fs.readFile(new URL(file,import.meta.url),'utf8'));
  console.log(file,JSON.stringify(result.at(-1).rows));
 }
 console.log('PASS: all fixtures rolled back; isolated database only.');
} catch(error) {
 console.error('FAIL:',error.message,error.detail??'',error.where??''); process.exitCode=1;
} finally { await db.close(); }
