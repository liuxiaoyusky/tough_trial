import test from 'node:test';
import assert from 'node:assert/strict';
import {layoutCrown,crownBranch} from '../../outputs/contacts-design-review/growth-crown-layout.mjs';
import {largeTree,smallTree,indexTree,milestoneIDs} from '../../outputs/contacts-design-review/growth-tree-data.mjs';
import {fitTransform} from '../../outputs/contacts-design-review/growth-tree-layout.mjs';
test('crown retains recursive identities, upward edges, and fits all labels',()=>{
  const data=indexTree(largeTree), g=layoutCrown(largeTree,new Set(data.nodes.keys())),map=new Map(g.entries.map(e=>[e.id,e]));
  assert.equal(g.entries.length,30);assert.equal(g.depth,7);
  for(const id of milestoneIDs)assert.ok(map.has(id));
  for(const e of g.entries){
    assert.equal(e.parentID||undefined,data.parents.get(e.id));
    if(e.parentID){const p=map.get(e.parentID);assert.ok(e.y<p.y,`${e.id} must grow upward`);assert.ok(!crownBranch(p,e).includes('NaN'));}
    assert.ok(e.labelX>=0&&e.labelY>=0&&e.labelX+e.labelWidth<=g.width&&e.labelY+e.labelHeight<=g.height);
  }
  const t=fitTransform(g,390,600,30);assert.ok(g.width*t.scale<=330);assert.ok(g.height*t.scale<=540);
});
test('folding hides descendants without changing surviving branch directions',()=>{
  const expanded=new Set(indexTree(largeTree).nodes.keys()),before=layoutCrown(largeTree,expanded);
  expanded.delete('hard-ten');const after=layoutCrown(largeTree,expanded),beforeMap=new Map(before.entries.map(e=>[e.id,e])),afterMap=new Map(after.entries.map(e=>[e.id,e]));
  assert.ok(!afterMap.has('right-hand'));assert.ok(afterMap.has('hard-ten'));
  for(const e of after.entries){assert.equal(e.angle,beforeMap.get(e.id).angle);if(e.parentID){const p=afterMap.get(e.parentID),b=beforeMap.get(e.id),bp=beforeMap.get(e.parentID);assert.ok(Math.abs(e.x-p.x-(b.x-bp.x))<.001);assert.ok(Math.abs(e.y-p.y-(b.y-bp.y))<.001);}}
});
test('crown labels do not intersect and depth is not capped',()=>{
  for(const root of [smallTree,largeTree]){
    const g=layoutCrown(root,new Set(indexTree(root).nodes.keys()));
    for(let i=0;i<g.entries.length;i++)for(let j=i+1;j<g.entries.length;j++){
      const a=g.entries[i],b=g.entries[j];assert.ok(a.labelX+a.labelWidth<=b.labelX||b.labelX+b.labelWidth<=a.labelX||a.labelY+a.labelHeight<=b.labelY||b.labelY+b.labelHeight<=a.labelY,`${a.id} intersects ${b.id}`);
    }
  }
  let root={id:'32',title:'末级任务'};for(let i=31;i>=0;i--)root={id:String(i),title:'更深的分支',children:[root]};
  assert.equal(layoutCrown(root,new Set(indexTree(root).nodes.keys())).depth,33);
});
