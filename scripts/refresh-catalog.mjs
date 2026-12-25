import fs from 'node:fs/promises';
const token = process.env.TMDB_TOKEN;
const original = JSON.parse(await fs.readFile('original.json','utf8'));
const dest = 'dist';
await fs.mkdir(dest,{recursive:true});
await fs.copyFile('index.html',dest+'/index.html');
await fs.writeFile(dest+'/original.json',JSON.stringify(original));
await fs.writeFile(dest+'/api-movies.json','[]');
if (!token) {
  console.log('TMDB_TOKEN is absent; deploying the original catalog only.');
  process.exit(0);
}
const api = 'https://api.themoviedb.org/3';
const norm = s => String(s||'').normalize('NFKD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]+/g,' ').trim();
const year = m => (m.release_date||'').slice(0,4);
const poster = m => m.poster_path ? 'https://image.tmdb.org/t/p/w500'+m.poster_path : '';
const isReleased = m => !m.adult && m.title && m.release_date && m.release_date <= new Date().toISOString().slice(0,10);
async function request(path,params={}) {
  const url = new URL(api+path);
  for (const [k,v] of Object.entries({language:'en-US',include_adult:'false',...params})) url.searchParams.set(k,v);
  for(let i=0;i<4;i++){
    try {
      const r=await fetch(url,{headers:{Authorization:'Bearer '+token,Accept:'application/json'},signal:AbortSignal.timeout(20000)});
      if(r.ok)return await r.json();
      if(r.status===401||r.status===403) throw new Error('TMDB token rejected ('+r.status+')');
      if(r.status!==429&&r.status<500)throw new Error('TMDB request failed ('+r.status+')');
      if(i===3)throw new Error('TMDB unavailable ('+r.status+')');
      await new Promise(resolve=>setTimeout(resolve,Math.max(1000*(i+1),Number(r.headers.get('retry-after')||0)*1000)));
    }catch(e){
      if(i===3||/token rejected|request failed/.test(e.message))throw e;
      await new Promise(resolve=>setTimeout(resolve,1000*(i+1)));
    }
  }
}
const catalog = new Map();
function add(m){if(isReleased(m))catalog.set(m.id,{id:'tmdb:'+m.id,title:m.title,year:year(m),poster:poster(m),source:'TMDB',genre_ids:m.genre_ids||[]});}
async function pool(tasks,worker,concurrency=5){
  let i=0;
  await Promise.all(Array.from({length:concurrency},async()=>{while(i<tasks.length){const item=tasks[i++];await worker(item);await new Promise(r=>setTimeout(r,150));}}));
}
// Validate credentials before starting the catalog refresh.
await request('/configuration');
const tasks=[];
for(const path of ['/movie/popular','/movie/top_rated'])for(let page=1;page<=25;page++)tasks.push([path,{page}]);
for(const decade of [1950,1960,1970,1980,1990,2000,2010,2020]){
 for(let page=1;page<=6;page++)tasks.push(['/discover/movie',{page,sort_by:'vote_count.desc','primary_release_date.gte':decade+'-01-01','primary_release_date.lte':(decade+9)+'-12-31','vote_count.gte':150}]);
}
for(const genre of [16,35,10751,10749,28,18,27,878])for(let page=1;page<=4;page++)tasks.push(['/discover/movie',{page,sort_by:'vote_count.desc',with_genres:genre,'vote_count.gte':150}]);
await pool(tasks, async ([path,params])=>{const result=await request(path,params);for(const m of result.results||[])add(m);});
if(catalog.size<100)throw new Error('TMDB returned too few supplemental films.');
// Match existing titles exactly, and avoid guessing when similarly named films
// have comparable popularity. Preserve the original ID and title regardless.
const enriched = original.map(m=>({...m}));
await pool(enriched, async m=>{
 const known=[...catalog.values()].filter(c=>norm(c.title)===norm(m.title)&&(!m.year||c.year===m.year));
 if(known.length===1&&known[0].poster&&m.year){m.poster=known[0].poster;return;}
 const data=await request('/search/movie',{query:m.title,...(m.year?{primary_release_year:m.year}:{})});
 const matches=(data.results||[]).filter(x=>isReleased(x)&&norm(x.title)===norm(m.title)&&(!m.year||year(x)===m.year)).sort((a,b)=>(b.vote_count||0)-(a.vote_count||0));
 const best=matches[0];
 if(!best)return;
 if(!m.year && matches.length>1 && (best.vote_count||0)<4*(matches[1].vote_count||0))return;
 m.poster=poster(best);m.year=m.year||year(best);
 add(best);
});
await fs.writeFile(dest+'/original.json',JSON.stringify(enriched));
await fs.writeFile(dest+'/api-movies.json',JSON.stringify([...catalog.values()]));
console.log('Build ready: '+enriched.length+' original entries, '+catalog.size+' TMDB records, '+enriched.filter(m=>m.poster).length+' matched original posters.');
