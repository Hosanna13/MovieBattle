import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const html=readFileSync('index.html','utf8');
const source=html.split('<script type="module">')[1].split('(function movieBattleApp()')[0];
const T=vm.runInNewContext(source+'\ntournamentEngine');
const originals=JSON.parse(readFileSync('original.json','utf8'));
const supplemental=JSON.parse(readFileSync('api-movies.json','utf8'));
test('shared catalog has at least 2,000 playable unique title keys',()=>{
  const originalKeys=new Set(originals.map(T.titleKey));
  const ids=new Set(), titles=new Set();
  for(const movie of supplemental){
    assert.match(movie.id,/^wd:Q\d+$/);
    assert.equal(movie.source,'Wikidata');
    assert.match(movie.year,/^\d{4}$/);
    assert.ok(+movie.year>=1888&&+movie.year<=new Date().getUTCFullYear());
    assert.ok(movie.title.trim()&&!/^Q\d+$/.test(movie.title));
    const key=T.titleKey(movie);
    assert.ok(key&&!originalKeys.has(key)&&!titles.has(key),'duplicate '+movie.title);
    assert.ok(!ids.has(movie.id),'duplicate '+movie.id);
    titles.add(key);ids.add(movie.id);
  }
  assert.ok(T.uniqueCatalog(originals,supplemental,[]).length>=2000);
});
test('expanded catalog produces a full 40-film tournament without title duplicates',()=>{
  const match=T.start(originals,supplemental,4,[],Math.random,40);
  const films=match.groups.flat().map(id=>match.movies[id]);
  assert.equal(films.length,40);
  assert.equal(new Set(films.map(T.titleKey)).size,40);
  assert.ok(films.some(m=>m.source==='Wikidata'));
});
