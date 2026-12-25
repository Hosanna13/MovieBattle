import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import vm from 'node:vm'
import {accounts} from './accounts.mjs'

test('restore returns the cloud owner, then null after logout',async()=>{
 let session={access_token:'fake',user:{id:'one'}}
 const auth={getSession:async()=>({data:{session}}),signOut:async()=>{session=null;return {}}}
 const api=accounts({auth,rpc:async()=>({data:'player'})})
 const prior=global.fetch
 try{
  global.fetch=async()=>Response.json([{state:{game:{votes:32}},revision:4}])
  const owner=await api.restore()
  assert.equal(owner.profile.game.votes,32)
  assert.equal(owner.profile.userId,'one')
  assert.equal(owner.dirty,false)
  await api.logout()
  assert.equal(await api.restore(),null)
 }finally{global.fetch=prior}
})
test('a failed cloud read does not erase a saved session or load an empty profile',async()=>{
 const auth={getSession:async()=>({data:{session:{user:{id:'one'}}}})}
 const api=accounts({auth,rpc:async()=>({error:{status:503}})})
 await assert.rejects(api.restore(),/cloud save/)
})
test('tiebreak stats survive reload and reverse on undo without altering seeding',()=>{
 const html=readFileSync('index.html','utf8')
 const table=vm.runInNewContext('('+html.split('function tourTable(')[1].split('\n}')[0].replace(/^/,'function tourTable(')+'\n})',{groupLabel:()=> 'A',esc:x=>x})
 const record={w:2,l:0,t:0,played:2,points:2}
 const plan={stats:{a:{...record},b:{...record}},winners:['a'],standings:[['a','b']]}
 const state={movies:{a:{title:'Shrek'},b:{title:'Catching Fire'}},log:[{phase:'playin',g:0,kind:'pick',a:'a',b:'b',choice:'a'}]}
 const result=()=>table(JSON.parse(JSON.stringify(state)),plan,0).replaceAll(/<[^>]+>/g,' ').replaceAll(/ +/g,' ')
 assert.match(result(),/Shrek ✓ 3 0 0 3 1.00/)
 assert.match(result(),/Catching Fire 2 0 1 2 0.67/)
 assert.deepEqual(plan.stats.a,record)
 state.log.pop()
 assert.match(result(),/Shrek ✓ 2 0 0 2 1.00/)
})
