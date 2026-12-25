const {chromium}=require('playwright'),assert=require('node:assert/strict'),fs=require('node:fs');
(async()=>{
 const browser=await chromium.launch(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}:{});
 try {
 const p=await browser.newPage({viewport:{width:390,height:844}});
 p.setDefaultTimeout(2400);
 const errors=[];p.on('pageerror',e=>{errors.push(e);console.log(e.message)});
 await p.route('**/*',route=>{
  const u=new URL(route.request().url());
  if(u.hostname==='esm.sh')return route.fulfill({contentType:'text/javascript',headers:{'Access-Control-Allow-Origin':'*'},body:`
  const session={user:{id:'test-id',email:'player@example.test'},access_token:'fake'}
  export function createClient(url,key,{auth:{persistSession,storageKey}}){
    function signIn(){if(persistSession)localStorage.setItem(storageKey,'mock');return {data:{session}}}
    return {auth:{
      signUp:async ()=>signIn(),
      signInWithPassword:async ({email})=>email==='player@example.test'?signIn():{error:{}},
      setSession:async t=>signIn(),
      getSession:async()=>({data:{session:localStorage.getItem(storageKey)?session:null}}),
      signOut:async()=>{localStorage.removeItem(storageKey);return {}},resetPasswordForEmail:async()=>({}),
      verifyOtp:async ({type,token})=>type==='recovery'&&token==='123456'?{}:{error:{}},
      updateUser:async()=>({})
    },rpc:async()=>({data:'movie_fan'}),functions:{invoke:async(n,{body})=>body.username==='movie_fan'?{data:session}:{error:{}}}}
  }`});
  if(u.pathname.includes('/rest/v1/'))return route.fulfill({json:route.request().method()==='GET'?[]:[{revision:1}],headers:{'Access-Control-Allow-Origin':'*'}});
  if(u.hostname==='movie.test'&&['/index.html','/accounts.mjs','/player-store.mjs'].includes(u.pathname))
    return route.fulfill({body:fs.readFileSync('.'+u.pathname,'utf8').replace('const emailReady=false;', 'const emailReady=true;'),contentType:u.pathname.endsWith('html')?'text/html':'text/javascript'});
  return route.fulfill({json:[]})
 })
 await p.goto('https://movie.test/index.html');
 const click=s=>p.locator(s).click(),button=name=>p.getByRole('button',{name,exact:true}).click(),fill=(name,value)=>p.fill('#mb-'+name,value),submit=()=>click('#account-form button'),status=async pattern=>p.locator('#account-form [role=status]').filter({hasText:pattern}).waitFor();
 await click('#switch');await button('Create account');await fill('username','Movie_Fan');await fill('email','player@example.test');await fill('password','example-test-pass');await submit();await p.waitForSelector('#start-tour');
 await p.reload();await p.waitForSelector('#start-tour');
 assert.equal(await p.textContent('#player-label'),'movie_fan');
 await click('#settings');await click('#change-password');await fill('current','example-test-pass');await fill('password','different-test-pass');await fill('repeat','different-test-pass');await submit();await status(/updated/);
 await click('#close-dialog');await click('#settings');await click('#manage-players');await submit();await p.waitForSelector('#switch');await p.reload();await click('#switch');
 await button('Forgot password?');await fill('email','player@example.test');await submit();await fill('code','000000');await submit();await status(/Invalid/);await fill('code','123456');await submit();await fill('password','example-test-pass');await fill('repeat','example-test-pass');await submit();await status(/updated/);
 for(const id of ['Movie_Fan','player@example.test']){
  await fill('identifier',id);await fill('password','example-test-pass');await submit();await p.waitForSelector('#start-tour');
  assert.equal(await p.textContent('#player-label'),'movie_fan');
  assert.doesNotMatch(await p.evaluate(()=>JSON.stringify(localStorage)),/movie_fan|example-test-pass|test-id/);
  await click('#settings');await click('#manage-players');await submit();await p.waitForSelector('#switch');await click('#switch');
 }
 await button('Guest & local players');await click('#play-guest');await p.waitForFunction(()=>localStorage.getItem('mb-v2-active')==='"local-guest"')
 for(const width of [320,390,768,1366]){
  await p.setViewportSize({width,height:740});
  await click('#setup-help');await click('.practice button:first-child');
  assert.match(await p.textContent('#guide [role=status]'),/Shrek/);
  await click('.guide-head button');await click('[value=custom]');
  await p.selectOption('#group-count','4');await p.selectOption('#group-size','18');
  assert.match(await p.textContent('#setup-preview'),/72 movies/);
  assert.ok(await p.evaluate(()=>[document.documentElement,document.querySelector('#dialog')].every(e=>e.scrollWidth<=e.clientWidth+1)));
 }
 assert.deepEqual(errors,[]);console.log('PASS registration, code rejection, recovery, both logins, isolation, sign-out, guest')
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
