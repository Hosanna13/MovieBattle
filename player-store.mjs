// Public browser configuration. Supabase enforces ownership through RLS.
export const projectUrl = 'https://ffqqhkoubiptzwijwppz.supabase.co'
export const publishableKey = 'sb_publishable_zZDsBTDtHiDqtOV4ve6RFg_kzOgWXdk'

export class SaveConflict extends Error {
  constructor() {
    super('Another device changed this save. Reload before saving again.')
  }
}

// Pass a current Supabase Auth session on each call, including after token refresh.
// Only a single account profile belongs in state. Never send browser storage.
export function playerStore(session) {
  const id = session?.user?.id
  if (!id || !session.access_token || session.user.is_anonymous) {
    throw new Error('Sign in to use cloud saves.')
  }

  async function request(method, state, revision) {
    const url = new URL('/rest/v1/player_state', projectUrl)
    url.searchParams.set('select', 'state,revision,updated_at')
    if (method !== 'POST') url.searchParams.set('user_id', 'eq.' + id)
    if (method === 'GET' && revision != null) url.searchParams.set('revision', 'gt.' + revision)
    if (method === 'PATCH') url.searchParams.set('revision', 'eq.' + revision)
    const headers = { apikey: publishableKey, Authorization: 'Bearer ' + session.access_token }
    if (state) {
      headers['Content-Type'] = 'application/json'
      headers.Prefer = 'return=representation'
    }
    const response = await fetch(url, {
      method, headers, signal: AbortSignal.timeout(20000), cache: 'no-store',
      body: state ? JSON.stringify(method === 'POST' ? { user_id: id, state } : { state }) : undefined
    })
    if (response.status === 409) throw new SaveConflict()
    if (!response.ok) throw new Error('Cloud save request failed (' + response.status + ')')
    const rows = await response.json()
    if (!Array.isArray(rows) || rows.length > 1) throw new Error('Unexpected save response')
    if (!rows.length && state) throw new SaveConflict()
    return rows[0] ?? null
  }

  return {
    load: (after = null) => request('GET', undefined, after),
    // Explicit null means the initial load found no row. Never blindly upsert.
    async save(profile, revision) {
      if (profile?.kind !== 'account' || profile.userId !== id) {
        throw new Error('Only the signed-in player can save this profile.')
      }
      if (revision === null) return request('POST', profile)
      if (!Number.isSafeInteger(revision) || revision < 0) throw new Error('Missing save revision')
      return request('PATCH', profile, revision)
    }
  }
}

