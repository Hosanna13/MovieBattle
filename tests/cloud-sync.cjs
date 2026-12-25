const {chromium}=require('playwright'),assert=require('node:assert/strict'),fs=require('node:fs');
(async()=>{
 const browser=await chromium.launch();
 try {
 const errors=[];
 const movies=['One','Two','Three','Four'].map((title,id)=>({id:'m'+id,title,year:'2000'}))
 let row={revision:0,updated_at:new Date().toISOString(),state:{
   kind:'account',userId:'test-id',name:'movie_fan',unseen:{},game:null,screen:'battle',
   lastMode:'stars',allStars:{round:movies,next:[],index:0,size:4,log:[]}
 }};
 async function device(width){
 const p=await browser.newPage({viewport:{width,height:844}});
 p.setDefaultTimeout(3800);
 p.on('pageerror',e=>{errors.push(e);console.log(e.message)});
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
  if(u.pathname.includes('/rest/v1/')){
    const req=route.request(), rev=u.searchParams.get('revision')
    const send=json=>route.fulfill({json,headers:{'Access-Control-Allow-Origin':'*'}})
    if(req.method()==='GET')return send(rev==='gt.'+row.revision?[]:[row])
    if(rev!=='eq.'+row.revision)return send([])
    row={state:req.postDataJSON().state,revision:row.revision+1,updated_at:new Date().toISOString()}
    return send([row])
  }
  if(u.hostname==='movie.test'&&['/index.html','/accounts.mjs','/player-store.mjs'].includes(u.pathname))
    return route.fulfill({body:fs.readFileSync('.'+u.pathname),contentType:u.pathname.endsWith('html')?'text/html':'text/javascript'});
  return route.fulfill({json:[]})
 })
 await p.goto('https://movie.test/index.html');
 await p.click('#switch')
 await p.fill('#mb-identifier','movie_fan')
 await p.fill('#mb-password','test-password')
 await p.click('#account-form button')
 await p.waitForSelector('[data-star]')
 return p
 }
 const phone=await device(390), laptop=await device(1250)
 const saved=p=>p.getByText(/Synced ·/).waitFor()
 assert.equal(row.revision,0)
 await phone.click('[data-star="0"]')
 await saved(phone)
 assert.equal(row.state.allStars.index,2)
 await laptop.click('#cloud-note')
 await laptop.click('#load-cloud')
 await laptop.getByRole('heading',{name:'Three',exact:true}).waitFor()
 await phone.click('[data-star="1"]')
 await saved(phone)
 await laptop.click('[data-star="0"]')
 await laptop.getByText(/Two versions ·/).waitFor()
 assert.equal(row.state.allStars.log[1].winner,'m3')
 await laptop.click('#cloud-note')
 await laptop.waitForSelector('#backup-local')
 laptop.once('dialog',d=>d.accept())
 await laptop.click('#load-cloud')
 await laptop.getByRole('heading',{name:'Four',exact:true}).waitFor()
 await laptop.click('[data-star="1"]')
 await saved(laptop)
 assert.equal(row.state.allStarHistory[0].id,'m3')
 await phone.click('#cloud-note')
 await phone.click('#load-cloud')
 await phone.getByRole('button',{name:'Hall of Fame'}).click()
 await phone.getByRole('heading',{name:'Hall of Fame'}).waitFor()
 await phone.getByRole('heading',{name:'Ultimate Champions'}).waitFor()
 await phone.locator('#dialog-body .archive-row').filter({hasText:'Four'}).waitFor()
 assert.equal(row.revision,3)
 assert.deepEqual(errors,[])
 console.log('PASS phone and laptop All-Stars resume, conflict, champion history and refresh')
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
