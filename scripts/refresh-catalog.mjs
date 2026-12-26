import fs from 'node:fs/promises';

const TARGET = 2000;
const BATCH = 180;
const dest = 'dist';
const headers = {
  Accept: 'application/sparql-results+json',
  'User-Agent': 'MovieBattle/1.0 (https://github.com/Hosanna13/MovieBattle)'
};
const read = async (file, fallback = []) => {
  try { return JSON.parse(await fs.readFile(file, 'utf8')); }
  catch (error) { if (error.code === 'ENOENT') return fallback; throw error; }
};
const titleKey = m => {
  const raw = String(m?.title || '').replace(/\s*\((?:\d{4}(?:\s+[^)]*film)?|[^)]*film)\)\s*$/i, '').replace(/&/g, ' and ').normalize('NFKD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, '');
  const aliases = {homealone2lostinnewyork:'homealone2',highschoolmusical3senioryear:'highschoolmusical3',spykids2theislandoflostdreams:'spykids2',spykids3dgameover:'spykids3dgameover',neighbors2sororityrising:'neighbors2',jurassicpark3:'jurassicparkiii',oceans11:'oceanseleven',oceans12:'oceanstwelve',oceans13:'oceansthirteen'};
  return aliases[raw] || raw;
};
const original = await read('original.json');
const originalKeys = new Set(original.map(titleKey).filter(Boolean));
// Snapshot of popular movie QIDs, not third-party titles or release dates.
// All published metadata is obtained directly from Wikidata below.
const candidates = [...new Set(await read('scripts/catalog-candidates.json'))].filter(id => /^Q\d+$/.test(id));
const order = new Map(candidates.map((id, i) => [id, i]));
const previous = await read('api-movies.json');
const old = new Map(previous.filter(m => /^wd:Q\d+$/.test(m.id) && m.source === 'Wikidata').map(m => [m.id.slice(3), m]));
const ids = [...new Set([...candidates, ...old.keys()])];
const validYear = y => /^\d{4}$/.test(y) && Number(y) >= 1888 && Number(y) <= new Date().getUTCFullYear();

async function fetchBatch(batch) {
  // Binding a small set of known IDs avoids scanning the entire Wikidata graph.
  // MIN is across all release dates (not just a requested decade), and future
  // releases do not qualify.
  const query = `SELECT ?film ?title ?links (YEAR(MIN(?date)) AS ?year) WHERE {
    VALUES ?film { ${batch.map(id => 'wd:' + id).join(' ')} }
    VALUES ?kind { wd:Q11424 wd:Q202866 }
    ?film wdt:P31 ?kind; wdt:P577 ?date; wikibase:sitelinks ?links; rdfs:label ?title .
    FILTER(LANG(?title)="en" && ?date <= NOW())
    FILTER EXISTS { ?film wdt:P345 ?imdb }
  } GROUP BY ?film ?title ?links`;
  for (const host of ['https://query.wikidata.org/sparql', 'https://query-next.wikidata.org/sparql']) {
    try {
      const url = new URL(host);
      url.searchParams.set('query', query);
      url.searchParams.set('format', 'json');
      const response = await fetch(url, {headers, signal: AbortSignal.timeout(45000)});
      if (!response.ok) throw new Error('HTTP ' + response.status);
      const data = await response.json();
      if (!Array.isArray(data.results?.bindings)) throw new Error('Invalid Wikidata response');
      return data.results.bindings.map(b => ({
        id: 'wd:' + b.film.value.split('/').pop(),
        title: b.title.value.trim(), year: b.year.value,
        source: 'Wikidata', links: Number(b.links.value)
      })).filter(m => /^wd:Q\d+$/.test(m.id) && m.title && !/^Q\d+$/.test(m.title) && validYear(m.year));
    } catch (error) {
      console.warn('Wikidata batch failed:', error.message);
    }
  }
  return null;
}

const found = new Map();
const failed = [];
const batches = [];
for (let i = 0; i < ids.length; i += BATCH) batches.push(ids.slice(i, i + BATCH));
let next = 0;
async function work() {
  while (next < batches.length) {
    const i = next++, batch = batches[i];
    const rows = await fetchBatch(batch);
    if (rows === null) {
      failed.push(...batch);
      console.warn('Batch ' + (i + 1) + ' unavailable; preserving previously verified records');
    } else {
      for (const m of rows) found.set(m.id.slice(3), m);
      console.log('Batch ' + (i + 1) + '/' + batches.length + ': ' + rows.length + ' verified films');
    }
    await new Promise(r => setTimeout(r, 750));
  }
}
// Keep request concurrency low.
await Promise.all([work(), work(), work()]);
for (const id of failed) if (old.has(id)) found.set(id, {...old.get(id), links: 1000});
// Keep an already-verified catalog stable; for new records use Wikipedia
// language coverage first, then aggregated recent
// pageviews rank. Keep original titles and discard same-title duplicate remakes.
const sorted = [...found.values()].filter(m => m.links >= 8).sort((a,b) =>
  Number(old.has(b.id.slice(3)))-Number(old.has(a.id.slice(3))) || b.links-a.links || (order.get(a.id.slice(3)) ?? Infinity)-(order.get(b.id.slice(3)) ?? Infinity) || a.id.localeCompare(b.id));
const keys = new Set(originalKeys);
const published = [];
for (const {links, ...m} of sorted) {
  const key = titleKey(m);
  if (!key || keys.has(key)) continue;
  published.push(m);
  keys.add(key);
  if (keys.size >= TARGET) break;
}
if (keys.size < TARGET) throw new Error('Only ' + keys.size + ' unique film titles verified; refusing to publish an incomplete refresh.');
await fs.mkdir(dest, {recursive:true});
for (const file of ['index.html','accounts.mjs','player-store.mjs','friends.mjs','original.json']) await fs.copyFile(file, dest+'/'+file);
await fs.writeFile(dest+'/api-movies.json', JSON.stringify(published)+'\n');
console.log('Published ' + published.length + ' verified supplemental films; ' + keys.size + ' unique normalized title keys including originals.');
