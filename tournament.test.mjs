import test from 'node:test'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import vm from 'node:vm'

const html=readFileSync('index.html','utf8')
const source=html.split('<script type="module">')[1].split('(function movieBattleApp()')[0]
const engine=vm.runInNewContext(source+'\ntournamentEngine')
const movies=JSON.parse(readFileSync('original.json'))
function random(seed){
  return ()=>((seed=(Math.imul(seed,1664525)+1013904223)>>>0)/4294967296)
}
for(const [count,perGroup] of [[4,10],[4,15],[8,15],[16,15]]){
  test(count+' groups ('+perGroup+'/group) finish after a saved draw, tie, skip and undo',()=>{
    let game=engine.start(movies,[],count,[],random(count+perGroup),count*perGroup)
    const order=Array.from(game.knockoutGroupOrder)
    assert.equal(new Set(game.groups.flat()).size,count*perGroup)
    assert.deepEqual([...order].sort((a,b)=>a-b),Array.from({length:count},(_,i)=>i))
    assert.ok(engine.record(game,'tie'))
    assert.ok(engine.undo(game))
    assert.equal(game.votes,0)
    assert.ok(engine.record(game,'tie'))
    const excluded=engine.plan(game).match.a
    assert.ok(engine.record(game,'unseen',excluded))
    let playoffs=0
    for(let i=0;i<5000;i++){
      const plan=engine.plan(game)
      if(plan.phase==='complete'){
        assert.ok(game.movies[plan.champion])
        assert.notEqual(plan.champion,excluded)
        assert.equal(playoffs,count-1)
        assert.ok(plan.bracket.every(r=>r.matches.every(m=>m.a&&m.b)),'no playoff movie should get a free bye')
        assert.ok(plan.runnerUpMatches.length>=1,'runner-up second-chance playoff should run')
        for(let g=0;g<count;g++){
          const wId=plan.winners[g],secondId=plan.standings[g][1]
          if(wId&&secondId){
            const wSt=plan.stats[wId],sSt=plan.stats[secondId]
            const wRate=wSt.played?wSt.points/wSt.played:0,sRate=sSt.played?sSt.points/sSt.played:0
            assert.ok(wSt.points>sSt.points||wRate>sRate,'group winner should finish strictly ahead in points or pts/match after tiebreakers')
          }
        }
        return
      }
      if(plan.phase==='knockout'){
        if(!playoffs){
          game=JSON.parse(JSON.stringify(game))
          assert.deepEqual(game.knockoutGroupOrder,order)
          assert.equal(JSON.stringify(engine.plan(game).match),JSON.stringify(plan.match))
        }
        playoffs++
      }
      assert.ok(plan.phase==='reveal'?engine.record(game,'advance'):engine.record(game,'pick',plan.match.a||plan.match.b))
    }
    assert.fail('Tournament did not finish')
  })
}
test('new draws vary the opponents of Group A',()=>{
 const opponents=new Set()
 for(let i=0;i<50;i++){
   const draw=engine.start(movies,[],4,[],random(i),60).knockoutGroupOrder
   opponents.add(draw[draw.indexOf(0)^1])
 }
 assert.deepEqual([...opponents].sort(),[1,2,3])
})
test('second-chance runner-up playoff lets an earlier loser to the champion take 2nd place',()=>{
 const game=engine.start(movies,[],4,[],random(42),60)
 let sawRunnerUp=false,firstRunnerUpA=null,finalLoser=null
 for(let i=0;i<5000;i++){
   const plan=engine.plan(game)
   if(plan.phase==='complete'){
     assert.ok(sawRunnerUp,'expected a runner-up playoff match')
     assert.equal(plan.runnerUp,firstRunnerUpA)
     assert.notEqual(plan.runnerUp,finalLoser)
     assert.ok(!plan.semifinalists.includes(plan.runnerUp),'runner-up should not be duplicated in semifinalists')
     assert.ok(engine.undo(game))
     assert.equal(engine.plan(game).phase,'runnerup')
     assert.ok(engine.record(game,'pick',finalLoser))
     assert.equal(engine.plan(game).runnerUp,finalLoser)
     return
   }
   if(plan.phase==='knockout'&&plan.label==='Grand final'){
     // Always pick side A as Champion so side B is the Grand final loser.
     finalLoser=plan.match.b
     assert.ok(engine.record(game,'pick',plan.match.a))
     continue
   }
   if(plan.phase==='runnerup'){
     sawRunnerUp=true
     firstRunnerUpA=plan.match.a
     assert.equal(plan.match.b,finalLoser)
     // Pick the earlier-round loser (side A) over the Final loser (side B).
     assert.ok(engine.record(game,'pick',plan.match.a))
     continue
   }
   assert.ok(plan.phase==='reveal'?engine.record(game,'advance'):engine.record(game,'pick',plan.match.a||plan.match.b))
 }
 assert.fail('Runner-up playoff test did not complete')
})
test('Know Your Friends draw includes all 5 featured movies and spreads them across groups',()=>{
 const featured=movies.slice(0,5)
 const game=engine.start(movies,[],4,[],random(99),40,featured)
 assert.equal(game.groups.length,4)
 assert.equal(game.groups.flat().length,40)
 const allIds=new Set(game.groups.flat())
 for(const m of featured)assert.ok(allIds.has(m.id),'missing featured movie '+m.title)
 const groupCounts=game.groups.map(g=>g.filter(id=>featured.some(f=>f.id===id)).length)
 assert.ok(groupCounts.every(c=>c>=1&&c<=2),'expected 5 featured movies spread evenly across 4 groups, got '+groupCounts)
})
test('new tournament caps returning movies at 10% and pulls from every previous tournament',()=>{
 const tour1=movies.slice(0,40)
 const tour2=movies.slice(40,80)
 const tour3=movies.slice(80,120)
 const prevIds=new Set([...tour1,...tour2,...tour3].map(m=>m.id))
 const next=engine.start(movies,[],4,[],random(123),40,[],[tour1,tour2,tour3])
 const drawn=next.groups.flat()
 assert.equal(drawn.length,40)
 const returning=drawn.filter(id=>prevIds.has(id))
 assert.equal(returning.length,4,'expected exactly 10% (4 of 40) returning movies')
 const from1=returning.filter(id=>tour1.some(m=>m.id===id)).length
 const from2=returning.filter(id=>tour2.some(m=>m.id===id)).length
 const from3=returning.filter(id=>tour3.some(m=>m.id===id)).length
 assert.ok(from1>=1&&from2>=1&&from3>=1,'expected returning movies pulled from every previous tournament, got '+[from1,from2,from3])
})
