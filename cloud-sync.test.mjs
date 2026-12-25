import test from 'node:test'
import assert from 'node:assert/strict'
import { cloudProfile } from './accounts.mjs'
import { SaveConflict } from './player-store.mjs'

const auth = {getSession: async () => ({data:{session:{user:{id:'player'},access_token:'example'}}})}
function fixture(t) {
  const server = { writes:0, row:null }
  server.open = () => cloudProfile(auth, structuredClone(server.row?.state ?? {
    kind:'account', name:'viewer', userId:'player', game:null
  }),server.row?.revision ?? null)
  t.mock.method(globalThis,'fetch',async (url, options) => {
    const match = url.searchParams.get('revision')
    if (server.offline) throw new TypeError('offline')
    if (options.method === 'GET') {
      if (!server.row || match === 'gt.'+server.row.revision) return Response.json([])
      return Response.json([server.row])
    }
    if (server.block) await server.block
    if (options.method === 'POST' && server.row) return Response.json({}, {status:409})
    if (options.method === 'PATCH' && match !== 'eq.'+server.row?.revision) return Response.json([])
    const state = JSON.parse(options.body).state
    server.row = {state, revision:(server.row?.revision ?? -1)+1, updated_at:new Date().toISOString()}
    server.writes++
    if (server.loseReply) throw new TypeError('lost reply')
    return Response.json([server.row])
  })
  return server
}

test('second device resumes a saved bracket, archives and All-Stars without writing over them',async t=>{
  const server=fixture(t), phone=server.open(), laptop=server.open()
  Object.assign(phone.profile,{game:{order:['C','A','D','B'],votes:8},archive:[{winner:'a'}],
    allStars:{round:['a','b'],index:0},allStarHistory:[{id:'d'}]})
  await phone.save()
  await laptop.check()
  assert.ok(laptop.newer)
  assert.equal(laptop.profile.game,null)
  const resumed=laptop.accept()
  assert.deepEqual(resumed.profile,phone.profile)
  await resumed.check()
  await resumed.save()
  assert.equal(server.writes,1)
  assert.equal(resumed.newer,null)
})
test('competing edits require explicit resolution and never overwrite newer results',async t=>{
  const server=fixture(t), a=server.open(), b=server.open()
  a.profile.game={votes:1}
  await a.save()
  b.profile.game={votes:2}
  await assert.rejects(b.save(),SaveConflict)
  assert.equal(b.conflict,true)
  assert.throws(()=>b.accept(),SaveConflict)
  const next=b.accept(true)
  next.profile.game.votes=3
  await next.save()
  a.profile.game.votes=4
  await assert.rejects(a.save(),SaveConflict)
  assert.equal(server.row.state.game.votes,3)
  assert.equal(a.profile.game.votes,4)
})
test('an offline change is retried and a lost response is acknowledged only once',async t=>{
  const server=fixture(t), device=server.open()
  device.profile.game={votes:2}
  server.offline=true
  await assert.rejects(device.save(),/offline/)
  assert.ok(device.dirty)
  server.offline=false
  server.loseReply=true
  await assert.rejects(device.save(),/lost reply/)
  server.loseReply=false
  await device.save()
  assert.equal(server.writes,1)
  assert.equal(device.dirty,false)
  assert.equal(device.conflict,false)
})
test('undo while a save is in flight restores the previous game on both devices',async t=>{
  const server=fixture(t), device=server.open()
  let release
  server.block=new Promise(resolve=>{release=resolve})
  device.profile.game={votes:1}
  const first=device.save()
  await new Promise(resolve=>setImmediate(resolve))
  device.profile.game=null
  const second=device.save()
  release()
  await Promise.all([first,second])
  assert.equal(server.writes,2)
  assert.equal(server.row.state.game,null)
  assert.equal(device.dirty,false)
})
