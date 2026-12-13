import test from 'node:test';
import assert from 'node:assert/strict';
import {layoutTree, fitTransform, zoomAt} from '../../outputs/contacts-design-review/growth-tree-layout.mjs';
import {smallTree, largeTree, indexTree, milestoneIDs} from '../../outputs/contacts-design-review/growth-tree-data.mjs';

test('six starting tasks keep their identity inside a larger, repeatedly branching tree', () => {
  const small = indexTree(smallTree), large = indexTree(largeTree);
  for (const id of milestoneIDs) assert.equal(small.nodes.get(id).title, large.nodes.get(id).title);
  const graph = layoutTree(largeTree, new Set(large.nodes.keys()));
  assert.ok(graph.depth >= 7);
  assert.equal(graph.entries.length, large.nodes.size);
  const map = new Map(graph.entries.map(n => [n.id, n]));
  for (const n of graph.entries) if (n.parentID) assert.ok(n.y < map.get(n.parentID).y, 'children grow upward');
  for (let depth = 0; depth < graph.depth; depth++) {
    const row = graph.entries.filter(n => n.depth === depth).sort((a,b) => a.x - b.x);
    for (let i=1; i<row.length; i++) assert.ok(row[i].x-row[i-1].x >= 184, 'labels must not overlap');
  }
});
test('collapsing a branch hides only its descendants and preserves real parent links', () => {
  const index = indexTree(largeTree), expanded = new Set(index.nodes.keys());
  expanded.delete('hard-ten');
  const graph = layoutTree(largeTree, expanded), visible = new Set(graph.entries.map(n=>n.id));
  assert.ok(visible.has('hard-ten')); assert.ok(!visible.has('right-hand')); assert.ok(visible.has('two-hands'));
  assert.equal(graph.entries.find(n=>n.id==='la-la-land').parentID, 'piano');
});
test('layout supports much deeper trees without a fixed six-level limit', () => {
  let root = {id:'leaf',children:[]};
  for(let i=0;i<32;i++)root={id:'depth-'+i,children:[root,{id:'side-'+i,children:[]}]};
  const graph = layoutTree(root,new Set(indexTree(root).nodes.keys()));
  assert.equal(graph.depth,33);
  for(const [width,height] of [[1280,650],[390,680]]) {
    const cam=fitTransform(graph,width,height);
    assert.ok(cam.x >= 0 && cam.y >= 0);
    assert.ok(cam.x + graph.width*cam.scale <= width);
    assert.ok(cam.y + graph.height*cam.scale <= height);
  }
});
test('zoom preserves the world position beneath the cursor or pinch midpoint', () => {
  const before={x:37,y:-22,scale:.65},point={x:271,y:138};
  const after=zoomAt(before,1.8,point);
  assert.ok(Math.abs((point.x-before.x)/before.scale-(point.x-after.x)/after.scale)<1e-9);
  assert.ok(Math.abs((point.y-before.y)/before.scale-(point.y-after.y)/after.scale)<1e-9);
});
