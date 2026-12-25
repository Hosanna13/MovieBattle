import { projectUrl, publishableKey, playerStore, SaveConflict } from './player-store.mjs'

// Keep credentials, sessions and account data out of the local player picker.
export async function createAccounts() {
  const { createClient } = await import('https://esm.sh/@supabase/supabase-js@2.121.0?bundle')
  const client = createClient(projectUrl, publishableKey, {
    auth: {persistSession:false, detectSessionInUrl:false, autoRefreshToken:true}
  })
  return accounts(client)
}

export function accounts(client) {
  const auth = client.auth
  async function check(request, message) {
    const { data, error } = await request
    if (error) throw new Error(error.status === 429 ? 'Too many attempts. Please wait and try again.' : message)
    return data
  }
  async function logout() {
    await check(auth.signOut({scope:'local'}), 'Sign-out failed. Try again.')
  }
  async function login(identifier, password) {
    const id = identifier.trim().toLowerCase()
    const invalid = 'Check your username or email and password. Confirm your email before signing in.'
    let session
    if (id.includes('@')) {
      session = (await check(auth.signInWithPassword({email:id,password}), invalid)).session
    } else {
      if (!/^[a-z0-9_]{3,24}$/.test(id)) throw new Error(invalid)
      const tokens = await check(client.functions.invoke('moviebattle-login', {
        body:{username:id,password}
      }), invalid)
      session = (await check(auth.setSession(tokens), invalid)).session
    }
    try {
      const name = await check(client.rpc('my_moviebattle_name'), 'Could not load your username.')
      if (!name) throw new Error('This account has no username.')
      const row = await playerStore(session).load()
      const profile = {...(row?.state ?? {game:null,screen:'battle',unseen:{}}),
        kind:'account',userId:session.user.id,name}
      return cloudProfile(auth,profile,row?.revision ?? null)
    } catch {
      await logout()
      throw new Error('Could not open your cloud save. Please sign in again.')
    }
  }
  return {
    login, logout,
    async register(username,email,password) {
      const name = username.trim().toLowerCase()
      if (!/^[a-z0-9_]{3,24}$/.test(name)) throw new Error('Use 3–24 letters, numbers or underscores.')
      const data = await check(auth.signUp({email:email.trim(),password,options:{data:{username:name}}}),
        'Could not register. Try another username or check email delivery.')
      if (data.session) await logout()
    },
    async requestCode(email) {
      await check(auth.resetPasswordForEmail(email.trim()),'Could not send a code. Check email delivery or try later.')
    },
    async verify(email,token) {
      await check(auth.verifyOtp({email:email.trim(),token:token.trim(),type:'recovery'}),
        'Invalid or expired code. Try again or request a new code.')
    },
    async reset(password) {
      await check(auth.updateUser({password}), 'Choose a different password or request a new code.')
      await logout()
    }
  }
}

// Serialize writes so a slow request cannot replace a more recent game.
export function cloudProfile(auth,profile,revision) {
  let saved = JSON.stringify(profile), pending, running, conflict = false
  async function flush() {
    while (pending !== saved) {
      const snapshot = pending
      const {data,error} = await auth.getSession()
      if (error || data.session?.user.id !== profile.userId) throw new Error('Session expired')
      const row = await playerStore(data.session).save(JSON.parse(snapshot), revision)
      revision = row.revision
      saved = snapshot
    }
  }
  return {
    profile,
    get dirty() { return saved !== JSON.stringify(profile) },
    get conflict() { return conflict },
    save() {
      if (conflict) return Promise.reject(new SaveConflict())
      pending = JSON.stringify(profile)
      if (!running && pending === saved) return Promise.resolve()
      return running ??= flush().catch(error => {
        if (error instanceof SaveConflict) conflict = true
        throw error
      }).finally(() => { running = null })
    }
  }
}
