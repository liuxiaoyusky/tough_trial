import test from 'node:test';
import assert from 'node:assert/strict';
import {progress} from '../../outputs/contacts-design-review/growth-tree-data.mjs';
test('empty directions do not invent executable terminal tasks',()=>{
 assert.deepEqual(progress({kind:'goal',children:[]}),{done:0,total:0});
 assert.deepEqual(progress({kind:'goal',children:[{kind:'goal',children:[]}]}),{done:0,total:0});
});
test('completing a parent does not complete its terminal tasks',()=>{
 assert.deepEqual(progress({kind:'task',done:true,children:[{kind:'task',done:false},{kind:'task',done:true},{kind:'goal'}]}),{done:1,total:2});
});
