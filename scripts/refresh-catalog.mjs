import fs from 'node:fs/promises';
const dest='dist';
await fs.mkdir(dest,{recursive:true});
for (const file of ['index.html','accounts.mjs','player-store.mjs','friends.mjs']) await fs.copyFile(file,dest+'/'+file);
await fs.copyFile('original.json',dest+'/original.json');
const catalog=new Map();
const originals=JSON.parse(await fs.readFile('original.json','utf8'));
const key=m=>String(m.title||'').normalize('NFKD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]+/g,'');
const originalTitles=new Set(originals.map(key));
const targetUnique=2000;
const uniqueCount=()=>new Set([...originalTitles,...[...catalog.values()].map(key)]).size;
try{
 const previous=JSON.parse(await fs.readFile('api-movies.json','utf8'));
 for(const m of previous)if(m.source==='Wikidata')catalog.set(m.id,m);
}catch{}
const pageSize=180;
async function decadeMovies(decade,page){
 const query=`SELECT ?film ?title (YEAR(MIN(?date)) AS ?year) (MAX(?links) AS ?popularity) WHERE {
 VALUES ?kind {wd:Q11424 wd:Q202866}
 ?film wdt:P31 ?kind; wdt:P577 ?date; wdt:P345 ?imdb; wikibase:sitelinks ?links; rdfs:label ?title.
 FILTER(LANG(?title)="en" && ?date >= "${decade}-01-01T00:00:00Z"^^xsd:dateTime && ?date < "${decade+10}-01-01T00:00:00Z"^^xsd:dateTime && ?date <= NOW() && ?links >= 25)
 } GROUP BY ?film ?title ORDER BY DESC(?popularity) ?film LIMIT ${pageSize} OFFSET ${page*pageSize}`;
 for(const host of ['https://query-next.wikidata.org/sparql','https://query.wikidata.org/sparql']){
  try{
   const u=new URL(host);u.searchParams.set('query',query);u.searchParams.set('format','json');u.searchParams.set('timeout','20s');
   const r=await fetch(u,{headers:{Accept:'application/sparql-results+json','User-Agent':'MovieBattle/1.0 (https://github.com/Hosanna13/MovieBattle)'},signal:AbortSignal.timeout(26000)});
   if(!r.ok){console.warn('Wikidata request status '+r.status);continue;}
   const j=await r.json();
   return j.results.bindings.map(b=>({id:'wd:'+b.film.value.split('/').pop(),title:b.title.value,year:b.year.value,source:'Wikidata'})).filter(m=>!/^Q\d+$/.test(m.title));
  }catch(e){console.warn('Wikidata decade unavailable:',e.message);}
 }
 return [];
}
for(const page of [0,1])for(const decade of [2000,2010,1990,2020,1980,1970,1960,1950]){
 if(page>0&&uniqueCount()>=targetUnique)break;
 const films=await decadeMovies(decade,page);
 for(const film of films)if(!catalog.has(film.id)||Number(catalog.get(film.id).year)>Number(film.year))catalog.set(film.id,film);
 console.log(decade+'s page '+(page+1)+': '+films.length+' results; total '+catalog.size+' online; '+uniqueCount()+' unique title keys including originals');
 await new Promise(r=>setTimeout(r,500));
}
await fs.writeFile(dest+'/api-movies.json',JSON.stringify([...catalog.values()]));
console.log('Published '+catalog.size+' supplemental Wikidata records; original list preserved.');
