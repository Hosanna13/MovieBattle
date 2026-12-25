// Email lookup stays server-side. Both login paths use Supabase password verification.
const base = Deno.env.get('SUPABASE_URL')!
const admin = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const anon = Deno.env.get('SUPABASE_ANON_KEY')!
const headers = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'apikey, authorization, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Cache-Control': 'no-store'
}
const fail = (status: number) => Response.json({error:'Sign in failed'}, {headers,status})

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response(null,{headers})
  if (req.method !== 'POST') return fail(405)
  try {
    const {username,password} = await req.json()
    if (typeof username !== 'string' || !/^[a-z0-9_]{3,24}$/.test(username) ||
        typeof password !== 'string' || !password || password.length > 256) return fail(400)
    const lookup = await fetch(base+'/rest/v1/rpc/moviebattle_login_email',{
      method:'POST', headers:{apikey:admin, Authorization:'Bearer '+admin,'Content-Type':'application/json'},
      body:JSON.stringify({handle:username})
    })
    if (!lookup.ok) return fail(503)
    const email = await lookup.json()
    if (!email) return fail(401)
    const login = await fetch(base+'/auth/v1/token?grant_type=password',{
      method:'POST', headers:{apikey:anon,'Content-Type':'application/json'},
      body:JSON.stringify({email,password})
    })
    if (!login.ok) return fail(login.status === 429 ? 429 : 401)
    const {access_token,refresh_token} = await login.json()
    return Response.json({access_token,refresh_token},{headers})
  } catch { return fail(400) }
})