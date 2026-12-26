import {PGlite} from '@electric-sql/pglite'
import {readFileSync} from 'node:fs'
import assert from 'node:assert/strict'
const db=new PGlite()
try{
 await db.exec('create role anon; create role authenticated')
 await db.exec(readFileSync('supabase/migrations/007_anonymous_gameplay_stats.sql','utf8'))
 await db.exec('set role anon')
 const event=(id,kind,films,returning,comparisons,actions,unseen,replacements,eligible,groups,undersized)=>
  db.query('select public.record_anonymous_gameplay($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)',[id,kind,films,returning,comparisons,actions,unseen,replacements,eligible,groups,undersized])
 const a='00000000-0000-4000-8000-000000000001',b='00000000-0000-4000-8000-000000000002'
 await event(a,'start',40,4,0,0,0,0,0,0,0)
 await event(a,'start',40,4,0,0,0,0,0,0,0)
 await event(b,'complete',0,0,53,2,3,3,40,4,0)
 await assert.rejects(event('00000000-0000-4000-8000-000000000003','start',400,0,0,0,0,0,0,0,0))
 await assert.rejects(db.query('select * from public.gameplay_daily_stats'))
 await assert.rejects(db.query('select * from public.gameplay_event_receipts'))
 await db.exec('reset role')
 const {rows:[r]}=await db.query('select * from public.gameplay_daily_stats')
 assert.equal(Number(r.started),1);assert.equal(Number(r.completed),1)
 assert.equal(Number(r.initial_returning),4);assert.equal(Number(r.comparisons),53)
 assert.equal(Number(r.unseen_films),3);assert.equal(Number(r.replacements),3)
 console.log('PASS aggregate counters, receipt deduplication, validation, and restricted reads')
}finally{await db.close()}
