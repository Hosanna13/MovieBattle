import test from 'node:test'
import assert from 'node:assert/strict'
import { playerStore, SaveConflict } from './player-store.mjs'

const session = { user: { id: 'a' }, access_token: 'test' }
const profile = { kind: 'account', userId: 'a', game: { round: 3 } }

test('guests, local profiles and mismatched accounts never reach the database', async t => {
  const fetch = t.mock.method(globalThis, 'fetch', () => assert.fail())
  assert.throws(() => playerStore(null))
  assert.throws(() => playerStore({ ...session, user: { id: 'a', is_anonymous: true } }))
  const store = playerStore(session)
  for (const bad of [{ kind: 'guest' }, { kind: 'local' }, { ...profile, userId: 'b' }]) {
    await assert.rejects(store.save(bad, null))
  }
  await assert.rejects(store.save(profile, undefined))
  assert.equal(fetch.mock.callCount(), 0)
})

test('create, resume and reject stale writes from a second device', async t => {
  let row
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(options.headers.Authorization, 'Bearer test')
    const params = url.searchParams
    if (options.method === 'POST') {
      if (row) return new Response(null, {status: 409})
      assert.deepEqual(JSON.parse(options.body), {user_id:'a', state:profile})
      row = {state: profile, revision: 0}
    } else {
      assert.equal(params.get('user_id'), 'eq.a')
      if (options.method === 'PATCH') {
        if (params.get('revision') !== 'eq.' + row.revision) return Response.json([])
        row = {state: JSON.parse(options.body).state, revision: row.revision + 1}
      }
    }
    return Response.json(row ? [row] : [])
  })
  const a = playerStore(session), b = playerStore(session)
  assert.equal(await a.load(), null)
  await a.save(profile, null)
  await assert.rejects(b.save(profile, null), SaveConflict)
  const old = await b.load()
  const next = await a.save({...profile, game:{round:4}}, 0)
  assert.equal(next.revision, 1)
  await assert.rejects(b.save(profile, old.revision), SaveConflict)
  assert.deepEqual(await b.load(), next)
})

test('an expired session cannot masquerade as an empty save', async t => {
  t.mock.method(globalThis, 'fetch', async () => new Response(null, {status:401}))
  await assert.rejects(playerStore(session).load(), /401/)
})
