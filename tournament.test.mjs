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
for(const count of [3,4,8,16]){
  test(count+' groups finish after a saved draw, tie, skip and undo',()=>{
    let game=engine.start(movies,[],count,[],random(count),count*15)
    const order=Array.from(game.knockoutGroupOrder)
    assert.equal(new Set(game.groups.flat()).size,count*15)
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
