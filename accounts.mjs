import { projectUrl, publishableKey, playerStore, SaveConflict } from './player-store.mjs'
export async function createAccounts(persistSession=true) {
 const {createClient}=await import('https://esm.sh/@supabase/supabase-js@2.121.0?bundle');
 return accounts(createClient(projectUrl,publishableKey,{auth:{persistSession,storageKey:persistSession?'mb-auth-v29':'mb-recovery',detectSessionInUrl:false,autoRefreshToken:true}}));
}
export function accounts(client){
 const auth=client.auth;
 async function check(request,message){const {data,error}=await request;if(error)throw new Error(error.status===429?'Too many attempts. Please wait and try again.':message);return data;}
 async function logout(){await check(auth.signOut({scope:'local'}),'Sign-out failed. Try again.');}
 async function login(identifier,password){
 const id=identifier.trim().toLowerCase(),invalid='Check your username or email and password.';let session;
 if(id.includes('@'))session=(await check(auth.signInWithPassword({email:id,password}),invalid)).session;
 else {if(!/^[a-z0-9_]{3,24}$/.test(id))throw new Error(invalid);const tokens=await check(client.functions.invoke('moviebattle-login',{body:{username:id,password}}),invalid);session=(await check(auth.setSession(tokens),invalid)).session;}
 return openProfile(session);
 }
 async function restore(){
  const {session}=await check(auth.getSession(),'Could not restore session.');
  return session?openProfile(session):null;
 }
 async function openProfile(session){
 try{const name=await check(client.rpc('my_moviebattle_name'),'Could not load your username.');if(!name)throw new Error('Missing username');const row=await playerStore(session).load();const {_writeId,...profile}={...(row?.state??{game:null,screen:'battle',unseen:{}}),kind:'account',userId:session.user.id,name};return cloudProfile(auth,profile,row?.revision??null);}catch{throw new Error('Could not open your cloud save. Please sign in again.');}
 }
 return {login,logout,restore,async register(username,email,password){const name=username.trim().toLowerCase();if(!/^[a-z0-9_]{3,24}$/.test(name))throw new Error('Use 3–24 letters, numbers or underscores.');const data=await check(auth.signUp({email:email.trim(),password,options:{data:{username:name}}}),'Could not register. Try another username or email.');return data.session?openProfile(data.session):null;},
 async changePassword(current,password){const {session}=await check(auth.getSession(),'Sign in again.');if(!session?.user?.email)throw new Error('Sign in again.');const verified=await check(auth.signInWithPassword({email:session.user.email,password:current}),'Current password is incorrect.');if(verified.session?.user.id!==session.user.id)throw new Error('Account mismatch.');await check(auth.updateUser({password}),'Could not change password. Choose a different password.');},
 async requestCode(email){await check(auth.resetPasswordForEmail(email.trim()),'Could not send a code. Check email delivery or try later.');},async verify(email,token){await check(auth.verifyOtp({email:email.trim(),token:token.trim(),type:'recovery'}),'Invalid or expired code. Try again or request a new code.');},async reset(password){await check(auth.updateUser({password}),'Choose a different password or request a new code.');await logout();}};
}
export function cloudProfile(auth,profile,revision){
 let saved=JSON.stringify(profile),pending=saved,running,checking,remote=null,uncertain=null;
 const identity={kind:'account',userId:profile.userId,name:profile.name};
 async function store(){const {data,error}=await auth.getSession();if(error||data.session?.user.id!==identity.userId)throw new Error('Session expired');return playerStore(data.session);}
 function inspect(row){if(!row||row.revision<=(revision??-1))return;if(uncertain&&row.state._writeId===uncertain.id){saved=uncertain.snapshot;revision=row.revision;uncertain=null;}else if(!remote||row.revision>remote.revision)remote=row;}
 async function flush(){const db=await store();if(uncertain){inspect(await db.load(revision));if(!remote&&uncertain)uncertain=null;}while(pending!==saved){if(remote)throw new SaveConflict();const snapshot=pending,id=crypto.randomUUID();uncertain={snapshot,id};try{const result=await db.save({...JSON.parse(snapshot),_writeId:id},revision);revision=result.revision;saved=snapshot;uncertain=null;}catch(error){if(!(error instanceof SaveConflict))throw error;inspect(await db.load(revision));if(remote||uncertain)throw error;}}}
 return {profile,get hasCloudSave(){return revision!==null;},get dirty(){return !!running||!!uncertain||saved!==JSON.stringify(profile);},get conflict(){return !!remote&&this.dirty;},get newer(){return remote?.updated_at||(remote?'pending':null);},save(){pending=JSON.stringify(profile);if(running)return running;if(pending===saved&&!uncertain)return Promise.resolve();if(remote)return Promise.reject(new SaveConflict());return running=flush().finally(()=>{running=null;});},check(){if(running)return running;if(checking)return checking;const start=revision;checking=(async()=>{const row=await(await store()).load(start);if(revision===start&&!running)inspect(row);})().finally(()=>{checking=null;});return checking;},accept(discard=false){if(!remote||running||(this.dirty&&!discard))throw new SaveConflict();const {_writeId,...state}=remote.state;return cloudProfile(auth,{...state,...identity},remote.revision);}};
}
