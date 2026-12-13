import test from 'node:test';
import assert from 'node:assert/strict';
import {themes,branchColor,branchPath} from '../../outputs/contacts-design-review/growth-tree-themes.mjs';

function luminance(hex){return hex.slice(1).match(/../g).map(v=>parseInt(v,16)/255).map(v=>v<=.04045?v/12.92:((v+.055)/1.055)**2.4).reduce((sum,v,i)=>sum+v*[.2126,.7152,.0722][i],0)}
function ratio(a,b){const x=luminance(a),y=luminance(b);return(Math.max(x,y)+.05)/(Math.min(x,y)+.05)}
test('candidate text and selected-node text remain readable on their actual surfaces',()=>{
  for(const [name,t] of Object.entries(themes))for(const bg of [t.canvas,t.surface,t.selected])for(const fg of [t.ink,t.muted])assert.ok(ratio(fg,bg)>=4.5,`${name}: ${fg} on ${bg} = ${ratio(fg,bg)}`);
});
test('visual variants keep the same connection endpoints and do not rewrite branch identity',()=>{
  const p={x:210,y:400},child={x:70,y:80};
  for(const t of Object.values(themes)){const d=branchPath(p,child,t.curve);assert.ok(d.startsWith('M 210 400 '));assert.ok(d.endsWith('70 145'));assert.equal(branchColor('#5785b2',t),t.blue)}
  assert.equal(branchColor('#5785b2',undefined),'#5785b2');
});
