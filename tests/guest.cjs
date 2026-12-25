const {chromium}=require('playwright'),assert=require('node:assert/strict'),fs=require('node:fs');
(async()=>{
 const browser=await chromium.launch();
 try{
 const p=await browser.newPage({viewport:{width:390,height:844},reducedMotion:'reduce'})
 const errors=[]
 p.on('pageerror',e=>errors.push(e.message))
 p.setDefaultTimeout(7500)
 await p.route('**/*',r=>{
   const url=new URL(r.request().url())
   if(url.hostname.includes('supabase'))errors.push('guest requested cloud access')
   if(url.pathname==='/index.html')return r.fulfill({path:'index.html',contentType:'text/html'})
   if(url.pathname==='/original.json')return r.fulfill({path:'original.json',contentType:'application/json'})
   if(url.pathname==='/api-movies.json')return r.fulfill({json:[]})
   return r.abort()
 })
 await p.goto('https://movie.test/index.html')
 await p.click('#quick-guest')
 await p.selectOption('#group-count','4')
 await p.click('#launch-tournament')
 await p.locator('[data-pick]').first().click()
 await p.waitForSelector('#pause')
 const state=()=>p.evaluate(()=>JSON.parse(localStorage.getItem('mb-v2-profiles'))['local-guest'].game)
 const before=await state()
 assert.equal(before.votes,1)
 await p.click('#pause')
 await p.click('#start')
 await p.waitForSelector('#pause')
 await p.reload()
 await p.waitForSelector('#pause')
 const after=await state()
 assert.deepEqual(after.log,before.log)
 assert.deepEqual(after.knockoutGroupOrder,before.knockoutGroupOrder)
 await p.click('#undo')
 assert.equal((await state()).votes,0)
 assert.deepEqual(errors,[])
 console.log('PASS guest phone: four groups, vote, save & exit, resume, refresh, undo, no Supabase')
 } finally {await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1})
