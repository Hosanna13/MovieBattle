const {chromium}=require('playwright'),assert=require('node:assert/strict'),fs=require('node:fs');
(async()=>{
 const browser=await chromium.launch();
 try {
 const p=await browser.newPage({viewport:{width:390,height:844}});
 p.setDefaultTimeout(2400);
 const errors=[];p.on('pageerror',e=>{errors.push(e);console.log(e.message)});
 await p.route('**/*',route=>{
  const u=new URL(route.request().url());
  if(u.hostname==='esm.sh')return route.fulfill({contentType:'text/javascript',headers:{'Access-Control-Allow-Origin':'*'},body:`
  const session={user:{id:'test-id'},access_token:'fake'}
  export function createClient(){
    return {auth:{
      signUp:async ({options})=>({data:{session:null}}),
      signInWithPassword:async ({email})=>email==='player@example.test'?{data:{session}}:{error:{}},
      setSession:async t=>({data:{session}}),
      getSession:async()=>({data:{session}}),
      signOut:async()=>({}),resetPasswordForEmail:async()=>({}),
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
 await click('#switch');await button('Create account');await fill('username','Movie_Fan');await fill('email','player@example.test');await fill('password','example-test-pass');await submit();await status(/confirm/);
 await button('Forgot password?');await fill('email','player@example.test');await submit();await fill('code','000000');await submit();await status(/Invalid/);await fill('code','123456');await submit();await fill('password','example-test-pass');await fill('repeat','example-test-pass');await submit();await status(/updated/);
 for(const id of ['Movie_Fan','player@example.test']){
  await fill('identifier',id);await fill('password','example-test-pass');await submit();await p.waitForSelector('#start-tour');
  assert.equal(await p.textContent('#player-label'),'movie_fan');
  assert.doesNotMatch(await p.evaluate(()=>JSON.stringify(localStorage)),/movie_fan|example-test-pass|test-id/);
  await click('#settings');await click('#manage-players');await submit();await p.waitForSelector('#switch');await click('#switch');
 }
 await button('Guest & local players');await click('#play-guest');await p.waitForFunction(()=>localStorage.getItem('mb-v2-active')==='"local-guest"')
 assert.deepEqual(errors,[]);console.log('PASS registration, code rejection, recovery, both logins, isolation, sign-out, guest')
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
