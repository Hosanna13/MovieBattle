import test from 'node:test'
import assert from 'node:assert/strict'
import {
  createFriends,
  computeKyfFormat,
  pickDistinctCandidates,
  pickWinningCandidate,
  rankCandidates,
  FriendsSetupError,
  isSchemaMissingError
} from './friends.mjs'

function mockClient({ session = { user: { id: 'host-1' } }, rpcHandler } = {}) {
  const calls = []
  return {
    calls,
    auth: {
      async getSession() {
        return { data: { session }, error: null }
      }
    },
    async rpc(fn, args) {
      calls.push({ fn, args })
      if (rpcHandler) return rpcHandler(fn, args)
      return { data: {}, error: null }
    }
  }
}

test('guests and anonymous sessions are blocked from Know Your Friends RPCs', async () => {
  const signedOut = mockClient({ session: null })
  const anon = mockClient({ session: { user: { id: 'anon-1', is_anonymous: true } } })
  await assert.rejects(createFriends(signedOut).dashboard(), /Sign in/)
  await assert.rejects(createFriends(anon).dashboard(), /Sign in/)
  assert.equal(signedOut.calls.length, 0)
  assert.equal(anon.calls.length, 0)
})

test('computeKyfFormat auto-scales tournament size with 4 movies per friend up to 32 friends', () => {
  assert.deepEqual(computeKyfFormat(1), { friendCount: 1, moviesPerFriend: 4, totalFriendMovies: 4, groupCount: 4, groupSize: 10, totalMovies: 40, tierName: 'Short' })
  assert.deepEqual(computeKyfFormat(4), { friendCount: 4, moviesPerFriend: 4, totalFriendMovies: 16, groupCount: 4, groupSize: 10, totalMovies: 40, tierName: 'Short' })
  assert.deepEqual(computeKyfFormat(10), { friendCount: 10, moviesPerFriend: 4, totalFriendMovies: 40, groupCount: 4, groupSize: 10, totalMovies: 40, tierName: 'Short' })
  assert.deepEqual(computeKyfFormat(11), { friendCount: 11, moviesPerFriend: 4, totalFriendMovies: 44, groupCount: 4, groupSize: 16, totalMovies: 64, tierName: 'Classic' })
  assert.deepEqual(computeKyfFormat(16), { friendCount: 16, moviesPerFriend: 4, totalFriendMovies: 64, groupCount: 4, groupSize: 16, totalMovies: 64, tierName: 'Classic' })
  assert.deepEqual(computeKyfFormat(17), { friendCount: 17, moviesPerFriend: 4, totalFriendMovies: 68, groupCount: 8, groupSize: 16, totalMovies: 128, tierName: 'Extended' })
  assert.deepEqual(computeKyfFormat(32), { friendCount: 32, moviesPerFriend: 4, totalFriendMovies: 128, groupCount: 8, groupSize: 16, totalMovies: 128, tierName: 'Extended' })
  assert.throws(() => computeKyfFormat(0), /1 and 32/)
  assert.throws(() => computeKyfFormat(33), /1 and 32/)
})

test('pickDistinctCandidates returns distinct movies and excludes unseen or duplicate titles', () => {
  const catalog = [
    { id: '1', title: 'Shrek', year: '2001' },
    { id: '2', title: 'Shrek (2001 film)', year: '2001' },
    { id: '3', title: 'The Dark Knight', year: '2008' },
    { id: '4', title: 'Inception', year: '2010' },
    { id: '5', title: 'Coco', year: '2017' },
    { id: '6', title: 'Parasite', year: '2019' },
    { id: '7', title: 'Interstellar', year: '2014' }
  ]
  let seed = 7
  const rng = () => ((seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296)
  const picked = pickDistinctCandidates(catalog, { count: 4, excludeIds: ['7'], rng })
  assert.equal(picked.length, 4)
  assert.equal(new Set(picked.map(m => m.id)).size, 4)
  assert.ok(!picked.some(m => m.id === '7'))
  assert.ok(picked.filter(m => m.title.startsWith('Shrek')).length <= 1)
})

test('createSession assigns 4-movie hands per friend, allows cross-friend overlap, and blocks within-hand duplicates or host-excluded films', async () => {
  const client = mockClient({
    rpcHandler: () => ({ data: { sessionId: 'sess-1', groupCount: 4, groupSize: 10, moviesPerFriend: 4 }, error: null })
  })
  const api = createFriends(client)
  const hand1 = [1, 2, 3, 4].map(i => ({ id: 'm:' + i, title: 'Movie ' + i, year: '2020' }))
  const overlappingHand2 = [hand1[0], ...[5, 6, 7].map(i => ({ id: 'm:' + i, title: 'Movie ' + i, year: '2020' }))]

  await assert.rejects(api.createSession({ friendIds: [], friendHands: {} }), /at least one friend/)
  await assert.rejects(api.createSession({ friendIds: ['f1'], friendHands: { f1: hand1.slice(0, 3) } }), /4 distinct movies/)
  await assert.rejects(
    api.createSession({ friendIds: ['f1'], friendHands: { f1: [hand1[0], hand1[0], hand1[1], hand1[2]] } }),
    /distinct movies with no duplicates/
  )
  await assert.rejects(
    api.createSession({ friendIds: ['f1'], friendHands: { f1: hand1 }, hostExcludedIds: ['m:2'] }),
    /Unseen host movies/
  )

  const created = await api.createSession({
    friendIds: ['f1', 'f1', 'f2'],
    friendHands: { f1: hand1, f2: overlappingHand2 },
    hostExcludedIds: ['m:99'],
    hostSeenIds: ['m:1', 'm:5']
  })
  assert.equal(created.sessionId, 'sess-1')
  assert.equal(client.calls.length, 1)
  assert.equal(client.calls[0].fn, 'create_kyf_session')
  assert.deepEqual(client.calls[0].args.p_friend_ids, ['f1', 'f2'])
  assert.equal(client.calls[0].args.p_friend_hands.f1.length, 4)
  assert.equal(client.calls[0].args.p_friend_hands.f2.length, 4)
  assert.equal(client.calls[0].args.p_friend_hands.f2[0].id, 'm:1')
  assert.deepEqual(client.calls[0].args.p_host_excluded_ids, ['m:99'])
  assert.deepEqual(client.calls[0].args.p_host_seen_ids, ['m:1', 'm:5'])
})

test('missing Supabase migration maps cleanly to FriendsSetupError', async () => {
  const client = mockClient({
    rpcHandler: () => ({ data: null, error: { code: 'PGRST202', message: 'Could not find the function public.get_kyf_dashboard' } })
  })
  const api = createFriends(client)
  await assert.rejects(api.dashboard(), err => err instanceof FriendsSetupError && isSchemaMissingError(err))
})

test('username search and friend requests validate handle syntax before calling server', async () => {
  const client = mockClient({
    rpcHandler: () => ({ data: [{ userId: 'u2', username: 'maya_films', relation: 'none' }], error: null })
  })
  const api = createFriends(client)
  assert.deepEqual(await api.searchUsers('a'), [])
  assert.deepEqual(await api.searchUsers('bad name!'), [])
  assert.equal(client.calls.length, 0)

  const found = await api.searchUsers('@Maya')
  assert.equal(found.length, 1)
  assert.equal(client.calls[0].args.query_text, 'maya')

  await assert.rejects(api.sendRequest('x'), /3–24/)
  await api.sendRequest('@Maya_Films')
  assert.equal(client.calls[1].fn, 'send_friend_request')
  assert.equal(client.calls[1].args.target_username, 'maya_films')
})

test('rankCandidates orders friend films by tournament finish and passes ranked IDs on completeTournament', async () => {
  const four = [
    { id: 'f1', title: 'Into the Woods', year: '2014' },
    { id: 'f2', title: 'Drumline', year: '2002' },
    { id: 'f3', title: 'Step Up', year: '2006' },
    { id: 'f4', title: 'Boy Girl Thing', year: '2006' }
  ]
  const plan = {
    champion: 'wildcard:shrek',
    runnerUp: 'wildcard:batman',
    thirdPlace: null,
    semifinalists: ['f3'],
    skipped: ['f4'],
    bracket: [{ matches: [{ a: 'f3', b: 'wildcard:other', winner: 'f3' }] }],
    standings: [['f3', 'f2'], ['f1']],
    stats: {
      f1: { w: 1, l: 1, t: 0, points: 1, played: 2 },
      f2: { w: 2, l: 1, t: 0, points: 2, played: 3 },
      f3: { w: 3, l: 0, t: 0, points: 3, played: 3 },
      f4: { w: 0, l: 0, t: 0, points: 0, played: 0 }
    }
  }
  const ranked = rankCandidates(four, { movies: {} }, plan)
  assert.deepEqual(ranked.map(m => m.id), ['f3', 'f2', 'f1', 'f4'])
  assert.equal(pickWinningCandidate(four, { movies: {} }, plan).id, 'f3')

  const client = mockClient({ rpcHandler: () => ({ data: { alreadyScored: false }, error: null }) })
  const api = createFriends(client)
  await api.completeTournament('sess-1', ranked[0], 'Shrek', ranked.map(m => m.id))
  assert.equal(client.calls[0].fn, 'complete_kyf_tournament')
  assert.equal(client.calls[0].args.p_champion_movie_id, 'f3')
  assert.equal(client.calls[0].args.p_overall_champion_title, 'Shrek')
  assert.deepEqual(client.calls[0].args.p_ranked_movie_ids, ['f3', 'f2', 'f1', 'f4'])
})

test('swapCandidate validates replacement movies and invokes swap_kyf_candidate RPC', async () => {
  const client = mockClient({ rpcHandler: () => ({ data: { candidates: [] }, error: null }) })
  const api = createFriends(client)

  await assert.rejects(
    api.swapCandidate('sess-1', 'm1', { id: 'm1', title: 'Same Film', year: '2008' }),
    /different movie/
  )
  await assert.rejects(
    api.swapCandidate('sess-1', 'm1', { id: '', title: '' }),
    /ID and title/
  )
  assert.equal(client.calls.length, 0)

  await api.swapCandidate('sess-1', 'm1', { id: 'm9', title: 'Inception', year: '2010' })
  assert.equal(client.calls[0].fn, 'swap_kyf_candidate')
  assert.deepEqual(client.calls[0].args, {
    p_session_id: 'sess-1',
    p_old_movie_id: 'm1',
    p_new_movie: { id: 'm9', title: 'Inception', year: '2010', source: 'Catalog' }
  })
})

test('updateSessionFriends validates new hands and caps at 32 friends, and deleteSession invokes delete_kyf_session', async () => {
  const client = mockClient({
    rpcHandler: (fn) => ({ data: fn === 'delete_kyf_session' ? true : { sessionId: 'sess-1', totalMovies: 40 }, error: null })
  })
  const api = createFriends(client)
  const hand = [1, 2, 3, 4].map(i => ({ id: 'm:' + i, title: 'Film ' + i, year: '2019' }))

  await assert.rejects(
    api.updateSessionFriends({ sessionId: 'sess-1', friendIds: [] }),
    /Keep at least one invited friend/
  )
  await assert.rejects(
    api.updateSessionFriends({ sessionId: 'sess-1', friendIds: Array.from({ length: 33 }, (_, i) => 'f' + i) }),
    /up to 32 friends/
  )
  await assert.rejects(
    api.updateSessionFriends({ sessionId: 'sess-1', friendIds: ['f1', 'f2'], newFriendHands: { f2: hand.slice(0, 3) } }),
    /4 distinct movies/
  )

  await api.updateSessionFriends({
    sessionId: 'sess-1',
    friendIds: ['f1', 'f2'],
    newFriendHands: { f2: hand, ignored: hand },
    hostExcludedIds: ['m:99']
  })
  assert.equal(client.calls[0].fn, 'update_kyf_session_friends')
  assert.deepEqual(client.calls[0].args.p_friend_ids, ['f1', 'f2'])
  assert.deepEqual(Object.keys(client.calls[0].args.p_new_friend_hands), ['f2'])

  const deleted = await api.deleteSession('sess-1')
  assert.equal(deleted, true)
  assert.equal(client.calls[1].fn, 'delete_kyf_session')
  assert.deepEqual(client.calls[1].args, { p_session_id: 'sess-1' })
})

test('Final Four scoring submits only a session ID and detects the migration version', async () => {
  const client = mockClient({ rpcHandler: fn => ({
    data: fn === 'get_kyf_dashboard' ? { newScoringVersion: 2 } : { alreadyScored: false },
    error: null
  }) })
  const api = createFriends(client)
  assert.equal((await api.dashboard()).newScoringVersion, 2)
  await assert.rejects(api.completeFinalFourTournament(''), /Missing game session/)
  await api.completeFinalFourTournament('sess-new')
  assert.deepEqual(client.calls.at(-1), {
    fn: 'complete_kyf_tournament_v2', args: { p_session_id: 'sess-new' }
  })
  const older = createFriends(mockClient())
  assert.equal((await older.dashboard()).newScoringVersion, 1)
})
