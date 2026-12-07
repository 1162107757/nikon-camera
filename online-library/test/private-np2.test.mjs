import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { validatePrivatePresetFile } from '../server/private-preset-validation.mjs';
import { validatePresetFile } from '../server/validation.mjs';
import { createPersonalRoutes } from '../server/personal.mjs';

const bytes = readFileSync(new URL('../../cross-platform/core/test-fixtures/np2/HV240_NP2_STD.NP2', import.meta.url));
const hash = createHash('sha256').update(bytes).digest('hex');
test('authentic NP2 private storage detects bytes and keeps original hash without widening public uploads', () => {
  assert.deepEqual(validatePrivatePresetFile(bytes), {sha256: hash, byteLength: 260, ncpVersion: '0210', fileFormat: 'NP2', extension: 'np2'});
  assert.throws(() => validatePresetFile(bytes));
  for (const length of [4, 8, 15, 100, bytes.length - 1])
    assert.throws(() => validatePrivatePresetFile(bytes.subarray(0, length)));
  assert.throws(() => validatePrivatePresetFile(Buffer.concat([bytes, Buffer.from([1])])));
  const bad = Buffer.from(bytes); bad.writeUInt32BE(0x7fffffff, 8);
  assert.throws(() => validatePrivatePresetFile(bad));
  const duplicate = Buffer.concat([bytes.subarray(0, -4), bytes.subarray(4, 16), Buffer.alloc(4)]);
  assert.throws(() => validatePrivatePresetFile(duplicate));
});
test('private NP2 sync stores bytes for the authenticated owner and rejects filename disguise', async () => {
  const owner = '11111111-1111-4111-8111-111111111111', calls = [], objects = new Map();
  const route = createPersonalRoutes({publicBaseUrl: 'https://fixture.invalid',
    store: {userSession: async () => ({user: {id: owner, status: 'active'}}), personal: async (...args) => {calls.push(args); return {revision: 1};}},
    storage: {put: async (key, value) => objects.set(key, Buffer.from(value))}});
  async function put(name) {
    await route.publicRoute({method: 'PUT', headers: {authorization: `Bearer ${'a'.repeat(43)}`}, rawHeaders: ['Authorization', `Bearer ${'a'.repeat(43)}`]}, {setHeader() {}},
      {path: `/personal/presets/${hash}`, url: new URL(`https://fixture.invalid/personal/presets/${hash}`), json() {},
        readJson: async () => ({expectedRevision: 0, displayName: 'NP2', originalFileName: name, category: '', description: '', fileFormat: 'NCP', fileBase64: bytes.toString('base64')})});
  }
  await put('晴空.NP2');
  assert.deepEqual(objects.get(`personal/${owner}/${hash}.preset`), bytes);
  const metadata = calls.find(row => row[0] === 'put')[3].metadata;
  assert.equal(metadata.fileFormat, 'NP2'); assert.equal(metadata.ncpVersion, '0210');
  const count = calls.length;
  await assert.rejects(put('disguised.NP3')); assert.equal(calls.length, count);
});
test('older clients skip NP2 without losing later pages; capable clients receive NP2', async () => {
  const data=Array.from({length:250},(_,i)=>({sha256:(i+1).toString(16).padStart(64,'0'),fileFormat:i<120?'NP2':i%2?'NCP':'NP3',revision:1}));
  const owner='11111111-1111-4111-8111-111111111111',cursors=[];
  const route=createPersonalRoutes({publicBaseUrl:'https://fixture.invalid',storage:{},store:{
    userSession:async()=>({user:{id:owner,status:'active'}}),
    personal:async(action,id,hash,{after})=>{assert.equal(action,'list');assert.equal(id,owner);cursors.push(after);return{items:data.filter(row=>row.sha256>after).slice(0,100)};}
  }});
  async function list(query=''){
    let result;const url=new URL(`https://fixture.invalid/personal/presets${query}`);
    await route.publicRoute({method:'GET',headers:{authorization:`Bearer ${'a'.repeat(43)}`},rawHeaders:['Authorization',`Bearer ${'a'.repeat(43)}`]}, {setHeader(){}},
      {path:url.pathname,url,json:(_,value)=>result=value,readJson:async()=>({})});
    return result.items;
  }
  const first=await list();assert.equal(first.length,100);assert.deepEqual(first,data.slice(120,220));assert.equal(cursors.length,3);
  assert.deepEqual(await list(`?after=${first.at(-1).sha256}`),data.slice(220));
  assert.deepEqual(await list('?np2=1'),data.slice(0,100));
});
