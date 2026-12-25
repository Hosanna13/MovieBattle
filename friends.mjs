// Know Your Friends (V2) client for authenticated MovieBattle accounts.
// All mutations and scoring go through server-side Supabase RPCs.

export class FriendsSetupError extends Error {
  constructor() {
    super('Know Your Friends requires applying the Supabase Know Your Friends SQL migrations to your project.');
    this.code = 'KYF_SCHEMA_MISSING';
  }
}

export function isSchemaMissingError(error) {
  if (!error) return false;
  if (error instanceof FriendsSetupError || error.code === 'KYF_SCHEMA_MISSING') return true;
  const code = String(error.code || '');
  const msg = String(error.message || '');
  return code === 'PGRST202' || code === '42883' || code === '42P01' ||
    /could not find the function|does not exist|schema cache/i.test(msg);
}

export function sanitizeCandidate(movie) {
  const id = String(movie?.id || '').trim();
  const title = String(movie?.title || '').trim();
  const year = /^\d{4}$/.test(String(movie?.year || '')) ? String(movie.year) : '';
  const source = String(movie?.source || 'Catalog').trim().slice(0, 80);
  if (!id || !title) throw new Error('Every movie must have an ID and title.');
  return { id, title, year, source };
}

export function normalizeTitle(title) {
  return String(title || '')
    .toLowerCase()
    .replace(/\s*\((?:\d{4}(?:\s+[^)]*film)?|[^)]*film)\)\s*$/i, '')
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, '');
}

// Automatic tournament sizing based on invited friend count (1..32):
// Every friend always gets 4 movies from the host's seen catalog (32 x 4 = 128 max).
// 1..10 friends  -> 4 each -> Short (40 movies, 4 groups of 10)
// 11..16 friends -> 4 each -> Classic (64 movies, 4 groups of 16)
// 17..32 friends -> 4 each -> Extended (128 movies, 8 groups of 16)
export function computeKyfFormat(friendCount) {
  const n = Math.floor(Number(friendCount) || 0);
  if (n < 1 || n > 32) throw new Error('Invite between 1 and 32 friends.');
  const moviesPerFriend = 4;
  const totalFriendMovies = n * moviesPerFriend;
  if (n <= 10) {
    return { friendCount: n, moviesPerFriend, totalFriendMovies, groupCount: 4, groupSize: 10, totalMovies: 40, tierName: 'Short' };
  }
  if (n <= 16) {
    return { friendCount: n, moviesPerFriend, totalFriendMovies, groupCount: 4, groupSize: 16, totalMovies: 64, tierName: 'Classic' };
  }
  return { friendCount: n, moviesPerFriend, totalFriendMovies, groupCount: 8, groupSize: 16, totalMovies: 128, tierName: 'Extended' };
}

export function pickDistinctCandidates(catalog, { count = 4, excludeIds = [], excludeTitles = [], rng = Math.random } = {}) {
  const bannedIds = new Set(excludeIds);
  const bannedTitles = new Set(excludeTitles.map(normalizeTitle).filter(Boolean));
  const pool = catalog.filter(m => {
    const id = String(m?.id || '').trim();
    const title = String(m?.title || '').trim();
    const key = normalizeTitle(title);
    if (!id || !title || !key) return false;
    if (bannedIds.has(id) || bannedTitles.has(key)) return false;
    return true;
  });

  // Fisher-Yates shuffle
  const shuffled = pool.slice();
  for (let i = shuffled.length - 1; i > 0; i--) {
    const j = Math.floor(rng() * (i + 1));
    [shuffled[i], shuffled[j]] = [shuffled[j], shuffled[i]];
  }

  const chosen = [];
  const usedIds = new Set(bannedIds);
  const usedTitles = new Set(bannedTitles);
  for (const movie of shuffled) {
    const key = normalizeTitle(movie.title);
    if (usedIds.has(movie.id) || usedTitles.has(key)) continue;
    usedIds.add(movie.id);
    usedTitles.add(key);
    chosen.push(sanitizeCandidate(movie));
    if (chosen.length >= count) break;
  }
  return chosen;
}

export function rankCandidates(candidates, tournamentState, plan) {
  const list = Array.isArray(candidates) ? candidates.filter(c => c?.id && c?.title) : [];
  if (!list.length) return [];
  const skipped = new Set(plan?.skipped || []);
  const stats = plan?.stats || {};
  const standings = Array.isArray(plan?.standings) ? plan.standings : [];
  const bracket = Array.isArray(plan?.bracket) ? plan.bracket : [];
  const semifinalists = new Set(plan?.semifinalists || []);

  const koWins = new Map();
  const koEntrants = new Set();
  for (const round of bracket) {
    for (const m of (round?.matches || [])) {
      if (m?.a) koEntrants.add(m.a);
      if (m?.b) koEntrants.add(m.b);
      if (m?.winner && m.a && m.b) {
        koWins.set(m.winner, (koWins.get(m.winner) || 0) + 1);
      }
    }
  }

  const groupPos = new Map();
  for (const g of standings) {
    g.forEach((id, idx) => {
      if (!groupPos.has(id)) groupPos.set(id, idx);
    });
  }

  const scored = list.map((cand, index) => {
    const id = cand.id;
    let tier = 1;
    if (skipped.has(id)) tier = 0;
    else if (plan?.champion === id) tier = 6;
    else if (plan?.runnerUp === id) tier = 5;
    else if (plan?.thirdPlace === id) tier = 4;
    else if (semifinalists.has(id)) tier = 3;
    else if (koEntrants.has(id)) tier = 2;

    const st = stats[id] || { w: 0, l: 0, t: 0, points: 0, played: 0, rate: 0 };
    const played = Number(st.played ?? ((st.w || 0) + (st.l || 0) + (st.t || 0)));
    const rate = typeof st.rate === 'number'
      ? st.rate
      : (played > 0 ? ((st.w || 0) + (st.t || 0) * 0.5) / played : 0);
    const pos = groupPos.has(id) ? groupPos.get(id) : 999;
    const movie = tournamentState?.movies?.[id] || cand;

    return {
      movie: sanitizeCandidate({
        id: movie.id || cand.id,
        title: movie.title || cand.title,
        year: movie.year || cand.year || '',
        source: movie.source || cand.source || 'Catalog'
      }),
      tier,
      koW: koWins.get(id) || 0,
      rate,
      w: Number(st.w || 0),
      l: Number(st.l || 0),
      points: Number(st.points || 0),
      pos,
      index
    };
  });

  scored.sort((a, b) =>
    b.tier - a.tier ||
    b.koW - a.koW ||
    (b.rate - a.rate) ||
    (b.points - a.points) ||
    (b.w - a.w) ||
    (a.l - b.l) ||
    (a.pos - b.pos) ||
    (a.index - b.index)
  );

  return scored.map(item => item.movie);
}

export function pickWinningCandidate(candidates, tournamentState, plan) {
  return rankCandidates(candidates, tournamentState, plan)[0] || null;
}

export function createFriends(client) {
  if (!client?.auth || typeof client.rpc !== 'function') {
    throw new Error('An authenticated Supabase client is required.');
  }

  async function requireUser() {
    const { data, error } = await client.auth.getSession();
    const user = data?.session?.user;
    if (error || !user?.id || user.is_anonymous) {
      throw new Error('Sign in to use Know Your Friends.');
    }
    return user;
  }

  async function callRpc(fn, args, fallbackMessage) {
    await requireUser();
    const { data, error } = args ? await client.rpc(fn, args) : await client.rpc(fn);
    if (error) {
      if (isSchemaMissingError(error)) throw new FriendsSetupError();
      if (error.status === 429) throw new Error('Too many requests. Please wait a moment and try again.');
      throw new Error(error.message || fallbackMessage);
    }
    return data;
  }

  return {
    async dashboard() {
      const data = await callRpc('get_kyf_dashboard', null, 'Could not load Know Your Friends.');
      return {
        newScoringVersion: data?.newScoringVersion === 2 ? 2 : 1,
        me: data?.me ?? { userId: '', username: '', points: 0, bestStreak: 0 },
        friends: Array.isArray(data?.friends) ? data.friends : [],
        incomingRequests: Array.isArray(data?.incomingRequests) ? data.incomingRequests : [],
        outgoingRequests: Array.isArray(data?.outgoingRequests) ? data.outgoingRequests : [],
        hostedSessions: Array.isArray(data?.hostedSessions) ? data.hostedSessions : [],
        invitedSessions: Array.isArray(data?.invitedSessions) ? data.invitedSessions : [],
        knowsYouBest: Array.isArray(data?.knowsYouBest) ? data.knowsYouBest : []
      };
    },

    async searchUsers(queryText) {
      const clean = String(queryText || '').trim().replace(/^@+/, '').toLowerCase();
      if (clean.length < 2) return [];
      if (!/^[a-z0-9_]{2,24}$/.test(clean)) return [];
      const data = await callRpc('search_moviebattle_users', { query_text: clean }, 'Search failed.');
      return Array.isArray(data) ? data : [];
    },

    async sendRequest(username) {
      const handle = String(username || '').trim().replace(/^@+/, '').toLowerCase();
      if (!/^[a-z0-9_]{3,24}$/.test(handle)) {
        throw new Error('Usernames use 3–24 letters, numbers or underscores.');
      }
      return callRpc('send_friend_request', { target_username: handle }, 'Could not send friend request.');
    },

    async respondRequest(requestId, accept) {
      if (!requestId) throw new Error('Missing friend request.');
      return callRpc('respond_friend_request', { request_id: requestId, accept: !!accept }, 'Could not update friend request.');
    },

    async removeFriend(friendUserId) {
      if (!friendUserId) throw new Error('Missing friend.');
      return callRpc('remove_friend', { friend_user_id: friendUserId }, 'Could not remove friend.');
    },

    async createSession({ friendIds, friendHands, hostExcludedIds = [], hostSeenIds = [] }) {
      const uniqueFriends = [...new Set((friendIds || []).filter(Boolean))];
      if (!uniqueFriends.length) throw new Error('Invite at least one friend.');
      if (uniqueFriends.length > 32) throw new Error('You can invite up to 32 friends.');
      const { moviesPerFriend } = computeKyfFormat(uniqueFriends.length);
      if (!friendHands || typeof friendHands !== 'object') {
        throw new Error('Missing movie hands for invited friends.');
      }

      const cleanHands = {};
      const excludedSet = new Set((hostExcludedIds || []).map(String));

      for (const fid of uniqueFriends) {
        const raw = Array.isArray(friendHands[fid]) ? friendHands[fid] : [];
        if (raw.length !== moviesPerFriend) {
          throw new Error(`Each friend needs ${moviesPerFriend} distinct movies.`);
        }
        const hand = raw.map(sanitizeCandidate);
        const handIds = new Set();
        const handTitles = new Set();
        for (const m of hand) {
          const tk = normalizeTitle(m.title);
          if (excludedSet.has(m.id)) throw new Error('Unseen host movies cannot be included.');
          if (handIds.has(m.id) || (tk && handTitles.has(tk))) {
            throw new Error('Each friend’s hand must contain distinct movies with no duplicates.');
          }
          handIds.add(m.id);
          if (tk) handTitles.add(tk);
        }
        cleanHands[fid] = hand;
      }

      return callRpc('create_kyf_session', {
        p_friend_ids: uniqueFriends,
        p_friend_hands: cleanHands,
        p_host_excluded_ids: [...excludedSet],
        p_host_seen_ids: [...new Set((hostSeenIds || []).map(String).filter(Boolean))]
      }, 'Could not create Know Your Friends game.');
    },

    async swapCandidate(sessionId, oldMovieId, newMovie) {
      if (!sessionId || !oldMovieId) throw new Error('Missing movie to swap.');
      const clean = sanitizeCandidate(newMovie);
      if (clean.id === String(oldMovieId)) throw new Error('Pick a different movie to swap in.');
      return callRpc('swap_kyf_candidate', {
        p_session_id: sessionId,
        p_old_movie_id: String(oldMovieId),
        p_new_movie: clean
      }, 'Could not swap movie.');
    },

    async submitPrediction(sessionId, movieId) {
      if (!sessionId || !movieId) throw new Error('Choose one of your movies.');
      return callRpc('submit_kyf_prediction', {
        p_session_id: sessionId,
        p_movie_id: String(movieId)
      }, 'Could not save pick.');
    },

    async startTournament(sessionId) {
      if (!sessionId) throw new Error('Missing game session.');
      return callRpc('start_kyf_tournament', { p_session_id: sessionId }, 'Could not start tournament.');
    },

    async completeFinalFourTournament(sessionId) {
      if (!sessionId) throw new Error('Missing game session.');
      return callRpc('complete_kyf_tournament_v2', { p_session_id: sessionId }, 'Could not reveal Final Four points.');
    },

    async completeTournament(sessionId, champion, overallChampionTitle = '', rankedMovieIds = []) {
      if (!sessionId) throw new Error('Missing game session.');
      const champ = sanitizeCandidate(champion);
      const cleanRanked = [...new Set((rankedMovieIds || []).map(String).filter(Boolean))];
      return callRpc('complete_kyf_tournament', {
        p_session_id: sessionId,
        p_champion_movie_id: champ.id,
        p_champion_title: champ.title,
        p_champion_year: champ.year,
        p_overall_champion_title: String(overallChampionTitle || '').trim(),
        p_ranked_movie_ids: cleanRanked
      }, 'Could not reveal results.');
    },

    async updateSessionFriends({ sessionId, friendIds, newFriendHands = {}, hostExcludedIds = [] }) {
      if (!sessionId) throw new Error('Missing game session.');
      const uniqueFriends = [...new Set((friendIds || []).filter(Boolean))];
      if (!uniqueFriends.length) throw new Error('Keep at least one invited friend, or delete the tournament.');
      if (uniqueFriends.length > 32) throw new Error('You can invite up to 32 friends.');
      const { moviesPerFriend } = computeKyfFormat(uniqueFriends.length);
      const excludedSet = new Set((hostExcludedIds || []).map(String));
      const cleanNewHands = {};

      for (const [fid, raw] of Object.entries(newFriendHands || {})) {
        if (!uniqueFriends.includes(fid)) continue;
        if (!Array.isArray(raw) || raw.length !== moviesPerFriend) {
          throw new Error(`Each newly invited friend needs ${moviesPerFriend} distinct movies.`);
        }
        const hand = raw.map(sanitizeCandidate);
        const handIds = new Set();
        const handTitles = new Set();
        for (const m of hand) {
          const tk = normalizeTitle(m.title);
          if (excludedSet.has(m.id)) throw new Error('Unseen host movies cannot be included.');
          if (handIds.has(m.id) || (tk && handTitles.has(tk))) {
            throw new Error('Each friend’s hand must contain distinct movies with no duplicates.');
          }
          handIds.add(m.id);
          if (tk) handTitles.add(tk);
        }
        cleanNewHands[fid] = hand;
      }

      return callRpc('update_kyf_session_friends', {
        p_session_id: sessionId,
        p_friend_ids: uniqueFriends,
        p_new_friend_hands: cleanNewHands
      }, 'Could not update invited friends.');
    },

    async deleteSession(sessionId) {
      if (!sessionId) throw new Error('Missing game session.');
      return callRpc('delete_kyf_session', { p_session_id: sessionId }, 'Could not delete tournament.');
    },

    async abandonTournament(sessionId) {
      if (!sessionId) return false;
      return callRpc('abandon_kyf_tournament', { p_session_id: sessionId }, 'Could not end friend game.');
    }
  };
}
