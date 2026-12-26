import {PGlite} from '@electric-sql/pglite'
import fs from 'node:fs'
import assert from 'node:assert/strict'
import vm from 'node:vm'
const db=new PGlite()
await db.exec(`create role anon; create role authenticated; create role service_role;
create schema auth;
create table auth.users(id uuid primary key,email text,raw_user_meta_data jsonb);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
create function auth.jwt() returns jsonb language sql stable as $$ select '{}'::jsonb $$;`)
const id=i=>('00000000-0000-4000-8000-'+String(i).padStart(12,'0'))
const users=Array.from({length:8},(_,i)=>id(i+1))
const host=users[0],friends=users.slice(1),legacy=id(101),current=id(102)
const movie=(x)=>({id:x,title:'Film '+x,year:'2000',source:'Catalog'})
const query=(q,ps=[])=>db.query(q,ps)
const auth=async u=>{await db.exec("reset role");await query("select set_config('request.jwt.claim.sub',$1,false)",[u]);await db.exec("set role authenticated")}
const admin=()=>db.exec('reset role')
const files=fs.readdirSync('supabase/migrations').filter(file=>/^00[1-6]_/.test(file)).sort()
for(const file of files.slice(0,-1))await db.exec(fs.readFileSync('supabase/migrations/'+file,'utf8'))
for(let i=0;i<users.length;i++)await query("insert into auth.users values ($1,$2,$3)",[users[i],'user'+i+'@example.test',JSON.stringify({username:'user'+i})])
await query("insert into public.kyf_sessions(id,host_id,group_count,group_size,candidates,status,champion_movie_id,champion_title,overall_champion_title,scored_at) values($1,$2,4,10,$3,'completed','a','Film a','Film a',now())",[legacy,host,JSON.stringify(['a','b','c','d'].map(movie))])
await query("insert into public.kyf_invites(session_id,friend_id,candidates,predicted_movie_id,awarded_point,scored_at) values($1,$2,$3,'a',true,now())",[legacy,friends[0],JSON.stringify(['a','b','c','d'].map(movie))])
await query("insert into public.kyf_stats(user_id,points,current_streak,best_streak) values($1,1,1,1)",[friends[0]])
await db.exec(fs.readFileSync('supabase/migrations/'+files.at(-1),'utf8'))
console.log('PASS all six migrations and legacy data')
const html=fs.readFileSync('index.html','utf8')
const source=html.split('<script type="module">')[1].split('(function movieBattleApp()')[0]
const engine=vm.runInNewContext(source+'\ntournamentEngine')
const catalog=JSON.parse(fs.readFileSync('original.json'))
const game=engine.start(catalog,[],4,[],()=>0.36,40)
let plan
for(let i=0;i<5000;i++){
 plan=engine.plan(game)
 if(plan.phase==='complete')break
 assert.ok(engine.record(game,plan.phase==='reveal'?'advance':'pick',plan.match?.a))
}
assert.equal(plan.phase,'complete')
const champion=plan.champion
const finalists=[...new Set(plan.bracket.at(-2).matches.flatMap(m=>[m.a,m.b]))]
assert.equal(finalists.length,4)
const rest=Object.keys(game.movies).filter(x=>!finalists.includes(x))
const [a,b,c,d]=[champion,...finalists.filter(x=>x!==champion)]
const hands=[[...rest.slice(0,4)],[b,...rest.slice(0,3)],[a,b,...rest.slice(0,2)],[b,c,d,rest[0]],[a,b,c,d],[a,b,c,d],[a,...rest.slice(0,3)]]
const guesses=[hands[0][0],b,b,b,b,a,a]
const awards=[0,1,2,3,4,5,2]
const addSession=async sid=>{
 await query("insert into public.kyf_sessions(id,host_id,group_count,group_size,candidates,status) values($1,$2,4,10,$3,'in_progress')",[sid,host,JSON.stringify([...new Set(hands.flat())].map(x=>game.movies[x]))])
 for(let i=0;i<friends.length;i++) await query("insert into public.kyf_invites(session_id,friend_id,candidates,predicted_movie_id) values($1,$2,$3,$4)",[sid,friends[i],JSON.stringify(hands[i].map(x=>game.movies[x])),guesses[i]])
}
await addSession(current)
await query("insert into public.player_state(user_id,state) values($1,$2)",[host,JSON.stringify({game:{...game,kyfSessionId:current,completedChampionId:champion}})])
await auth(friends[1])
await assert.rejects(query("select public.complete_kyf_tournament_v2($1)",[current]),/Only the host/)
await auth(host)
const pre=(await query("select public.get_kyf_dashboard() data")).rows[0].data.hostedSessions.find(s=>s.id===current)
assert.deepEqual(pre.finalFourIds,[])
assert.ok(pre.invites.every(i=>i.predictedMovieId===null&&i.awardedPoints===0))
await assert.rejects(query("select public.complete_kyf_tournament($1,$2,$3)",[current,champion,'Fake']),/Reload MovieBattle/)
const done=(await query("select public.complete_kyf_tournament_v2($1) data",[current])).rows[0].data
assert.equal(done.alreadyScored,false)
assert.deepEqual([...done.finalFourIds].sort(),[...finalists].sort())
const once=(await query("select public.complete_kyf_tournament_v2($1) data",[current])).rows[0].data
assert.equal(once.alreadyScored,true)
const dashboard=(await query("select public.get_kyf_dashboard() data")).rows[0].data
assert.equal(dashboard.newScoringVersion,2)
assert.equal(dashboard.hostedSessions.find(s=>s.id===legacy).invites[0].awardedPoints,1)
const session=dashboard.hostedSessions.find(s=>s.id===current)
for(let i=0;i<friends.length;i++){
 const inv=session.invites.find(x=>x.friendId===friends[i])
 assert.equal(inv.awardedPoints,awards[i])
 assert.equal(inv.championBonus,guesses[i]===champion)
 assert.equal(inv.finalFourCount,awards[i]-(guesses[i]===champion?1:0))
}
await admin()
for(let i=0;i<friends.length;i++){
 const {rows}=await query("select points,current_streak,best_streak from public.kyf_stats where user_id=$1",[friends[i]])
 assert.equal(rows[0]?.points??0,awards[i]+(i===0?1:0))
 assert.equal(rows[0]?.current_streak??0,awards[i]>0?1:0)
}
await auth(friends[5])
const personal=(await query("select public.get_kyf_dashboard() data")).rows[0].data.invitedSessions.find(s=>s.id===current)
assert.equal(personal.championMovieId,champion)
assert.equal(personal.invites.find(i=>i.friendId===friends[5]).awardedPoints,5)
await assert.rejects(query("select public.submit_kyf_prediction($1,$2)",[current,b]),/before this tournament starts/)
console.log('PASS actual tournament bracket, 0–5 awards, champion bonus, privacy, duplicate completion, historical points, friend dashboard, locked predictions')
await db.close()
