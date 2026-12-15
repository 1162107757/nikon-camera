import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { randomUUID } from 'node:crypto';
import { readFile, readdir } from 'node:fs/promises';
import test from 'node:test';
import { createHandler } from '../server/app.mjs';
import { randomToken, sha256 } from '../server/auth.mjs';
import { CloudBaseStore } from '../server/cloudbase.mjs';
import { cleanRecipeSample } from '../server/validation.mjs';

const alice = randomToken(), bob = randomToken(), cookie = randomToken(), csrf = randomToken();
const users = new Map([[sha256(alice),randomUUID()],[sha256(bob),randomUUID()]]);
const recipe = {id:'u12345', name:'街角暖光', prompt:'保留街灯的暖色', mode:'color', style:4, category:'夜景', tags:['街道']};
const favorites = {color:['rain',recipe.id],image:['snow']};
const before = Buffer.from('ffd8ffe1000a4578696600475053ffc0000b080001000101011100ffda0008010100003f0001fffe0005746167ffd9','hex');
const after = Buffer.from(before);
after[35]=2;
const post = {recipe, beforeBase64:before.toString('base64'), afterBase64:after.toString('base64'), consent:true};
const friend = {recipe, afterBase64:post.afterBase64, consent:true};
const cleanAfter = cleanRecipeSample(after);
const path = '/preset-library/ai-recipes';
const api = '/preset-library/api/ai-recipes';
const admin = 'admin';

async function fixture(t, store) {
  const server = createServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => {server.closeAllConnections();server.close();});
  const origin = 'http://127.0.0.1:' + server.address().port;
  const photos = new Map();
  store.userSession = async hash => users.has(hash) ? {user:{id:users.get(hash),status:'active'}} : null;
  store.session = async hash => hash===sha256(cookie) ? {username:admin, csrf_token:csrf} : null;
  const storage = {put: async (key,data) => photos.set(key,data), get: async key => photos.get(key)};
  server.on('request',createHandler({store,storage,publicBaseUrl:origin,secureCookies:false,
    challengeService:{protect:async()=>{}},environmentId:'local'}));
  const call = async (method, route, who, body, status=200) => {
    const response = await fetch(new URL(route,origin),{method,
      headers:{'Content-Type':'application/json',...(who===admin ? {cookie:'nikon_session='+cookie,origin,'x-csrf-token':csrf} :
        who ? {Authorization:'Bearer '+who} : {})},
      body:body==null?undefined:JSON.stringify(body)});
    const mime = response.headers.get('content-type');
    const data = mime?.includes('application/json') ? await response.json() :
      mime?.includes('image/jpeg') ? Buffer.from(await response.arrayBuffer()) : await response.text();
    assert.equal(response.status,status,method+' '+route+' returned '+response.status+' '+(data?.error?.code||''));
    return data;
  };
  const get = (route, who, status) => call('GET',route,who,null,status);
  return {call,get,photos,origin};
}

test('recipe auth, consent, validation and strict private payload allowlists',async t=>{
  const calls=[];
  const {call,get,photos}=await fixture(t,{aiRecipes:async (...args)=>{ calls.push(args);return {}; }});
  assert.deepEqual(await get(path+'/share-capabilities'),{sampleRequired:true});
  await get(path+'/sync',null,401);
  await get(path+'/shares',null,401);
  await call('POST',path+'/shares',null,friend,401);
  await get(api,alice,401);
  await call('POST',api+'/items',alice,recipe,403);
  await call('POST',path+'/submissions',alice,{...post,consent:false},400);
  await call('POST',path+'/submissions',alice,{...post,afterBase64:'abc'},400);
  await call('POST',path+'/shares',alice,{...friend,recipe:{...recipe,prompt:'sk-1234567890123'}},400);
  await call('POST',path+'/shares',alice,{...friend,recipe:{...recipe,originId:'rain',originVersion:1,originAuthor:'sk-1234567890123'}},400);
  await call('POST',path+'/submissions',alice,{...post,recipe:{...recipe,originId:'friend-HV-AAAA-BBBB-CCCC',originVersion:1}},400);
  await call('POST',path+'/shares',alice,{...friend,recipe:{...recipe,tags:['1','2','3','4']}},400);
  for(const invalid of [{consent:false},{consent:'true'},{consent:undefined},{afterBase64:undefined},
    {afterBase64:''},{afterBase64:'bm90IGEganBlZw=='},{afterBase64:friend.afterBase64+'\n'}]) {
    await call('POST',path+'/shares',alice,{...friend,...invalid},400);
  }
  await call('PUT',path+'/sync',alice,{expectedRevision:0,items:[recipe,recipe],favorites},400);
  assert.equal(calls.length,0);
  assert.equal(photos.size,0);
  await call('PUT',path+'/sync',alice,{expectedRevision:0,items:[{...recipe,photo:'never',key:'never'}],favorites,apiKey:'never',userId:'never'});
  assert.deepEqual(calls[0],['saveSync',users.get(sha256(alice)),null,{items:[recipe],favorites,expectedRevision:0}]);
  await call('POST',path+'/shares',alice,{...friend,recipe:{...recipe,apiKey:'never',file:'never',after:'never'}});
  assert.deepEqual(calls[1][3],{recipe:{...recipe,after:sha256(cleanAfter)}});
  assert.equal(photos.size,1);
  assert.deepEqual(photos.get('ai-recipes/'+sha256(cleanAfter)+'.jpg'),cleanAfter);
  await call('POST',path+'/submissions',alice,{...post,recipe:{...recipe,apiKey:'never'},author:'never'});
  assert.equal(calls[2][0],'reserve');
  assert.equal(calls[3][0],'submit');
  assert.ok(!JSON.stringify(calls).includes('never'));
  assert.equal(photos.size,2);
  for (const image of photos.values()) {
    assert.equal(image.includes('Exif'),false);
    assert.equal(image.includes('GPS'),false);
    assert.equal(image.includes('tag'),false);
    assert.deepEqual(cleanRecipeSample(image),image);
  }
});

test('friend JPEG limit applies before stripping metadata; legacy links remain text only',async t=>{
  const legacy = 'HV-ABCD-0001-0002';
  let snapshot;
  const {call,get,photos}=await fixture(t,{aiRecipes:async(action,user,code,payload)=>{
    if(action==='share') {
      snapshot=payload.recipe;
      return {code,name:recipe.name,expiresAt:'2030-01-01',snapshot};
    }
    assert.equal(action,'receive');
    const {after,...legacyRecipe}=snapshot;
    return {code,recipe:code===legacy?legacyRecipe:snapshot};
  }});
  const sized = n => Buffer.concat([after.subarray(0,38),Buffer.alloc(n-after.length,1),after.subarray(38)]).toString('base64');
  const limit = 1024*1024;
  await call('POST',path+'/shares',alice,{...friend,afterBase64:sized(limit+1)},400);
  await call('POST',path+'/shares',alice,{...friend,afterBase64:sized(limit+50000)},413);
  assert.equal(photos.size,0);
  const created=await call('POST',path+'/shares',alice,{...friend,afterBase64:sized(limit)});
  assert.equal(created.hasSample,true);
  assert.ok(!JSON.stringify(created).includes(snapshot.after));
  const claim=path+'/shares/'+created.code;
  const current=await get(claim);
  const old=await get(path+'/shares/'+legacy);
  assert.deepEqual(old,{recipe,snapshotId:current.snapshotId});
  assert.doesNotMatch(await get(path+'/s/'+legacy),/<img/);
  assert.deepEqual(Buffer.from(current.afterBase64,'base64'),cleanRecipeSample(Buffer.from(sized(limit),'base64')));
  photos.set('ai-recipes/'+snapshot.after+'.jpg',before);
  await get(claim,null,503);
  await get(created.url,null,503);
});

// Optional real PostgreSQL WASM test. Production packages have no npm dependencies.
// Reuses this project's isolated community test installation, or set AI_RECIPE_PGLITE_URL.
const pgliteUrl=process.env.AI_RECIPE_PGLITE_URL || new URL('../../.community-pg-test/node_modules/@electric-sql/pglite/dist/index.js',import.meta.url).href;
const pg=await import(pgliteUrl).catch(e=>{ if (e.code!=='ERR_MODULE_NOT_FOUND'||process.env.AI_RECIPE_PGLITE_URL) throw e; });
test('HTTP to PostgreSQL end to end: private sync, two shares, versioned catalog, moderation and assets',
  {skip:!pg && 'Set AI_RECIPE_PGLITE_URL to a PGlite ES module'}, async t=>{
  const db=new pg.PGlite();
  t.after(()=>db.close());
  await db.exec('CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role BYPASSRLS;');
  const migrate = async file => db.exec(await readFile(new URL('../database/'+file,import.meta.url),'utf8'));
  const migrations=(await readdir(new URL('../database/',import.meta.url))).filter(f=>f.endsWith('.sql')&&f<='031-ai-recipes.sql');
  for(const file of [...migrations.sort(),'031-ai-recipes.sql']) await migrate(file);
  for (const id of users.values()) await db.query("INSERT INTO nikon_users(id,nickname,created_at) VALUES($1,'旅人',now()-interval '8 days')",[id]);
  await assert.rejects(db.exec("SET ROLE anon; SELECT nikon_ai_recipes('catalog');"),/permission denied/);
  await assert.rejects(db.exec('SET ROLE authenticated; SELECT * FROM nikon_ai_sync;'),/permission denied/);
  await db.exec('SET ROLE service_role;');
  const store=new CloudBaseStore({environmentId:'local',serviceKey:'test',fetchImpl:async(url,opts)=>{
    assert.equal(url.pathname,'/v1/rdb/rest/rpc/nikon_ai_recipes');
    const {p_action,p_user_id,p_id,p_body}=JSON.parse(opts.body);
    try {
      const {rows}=await db.query('SELECT nikon_ai_recipes($1,$2,$3,$4) as result',[p_action,p_user_id,p_id,JSON.stringify(p_body)]);
      return Response.json(rows[0].result);
    } catch(e) {
      if (!/^[A-Z_]+$/.test(e.message)) t.diagnostic(p_action+' '+e.message+' '+e.where);
      return Response.json({message:e.message},{status:400});
    }
  }});
  const {get,call,origin}=await fixture(t,store);
  const write=(suffix,value,status)=>call('POST',api+suffix,admin,value,status);
  const catalog=async()=>(await get(path+'/catalog')).items;
  const storeSync={items:[recipe],favorites,expectedRevision:0};
  const initial=await catalog();
  assert.equal(initial.length,16);
  assert.equal(initial.find(r=>r.id==='rain').category,'夜景');
  assert.equal((await get(path+'/sync',alice)).revision,0);
  assert.equal((await call('PUT',path+'/sync',alice,storeSync)).revision,1);
  await call('PUT',path+'/sync',alice,storeSync,409);
  assert.deepEqual((await get(path+'/sync',alice)).items,[recipe]);
  assert.deepEqual((await get(path+'/sync',bob)).items,[]);
  const share=await call('POST',path+'/shares',alice,friend);
  const claim=path+'/shares/'+share.code;
  assert.match(share.code,/^HV-(?:[0-9A-F]{4}-){2}[0-9A-F]{4}$/);
  assert.equal(share.hasSample,true);
  const page=await fetch(share.url);
  assert.equal(page.headers.get('cache-control'),'no-store');
  assert.equal(page.headers.get('referrer-policy'),'no-referrer');
  assert.match(page.headers.get('content-security-policy'),/default-src 'none'; img-src data:/);
  const html=await page.text();
  assert.match(html,/街角暖光/);
  assert.ok(html.includes('src="data:image/jpeg;base64,'+cleanAfter.toString('base64')+'"'));
  assert.ok(!html.includes(sha256(cleanAfter)));
  const response=await fetch(origin+claim);
  assert.equal(response.headers.get('cache-control'),'no-store');
  const received=await response.json();
  assert.deepEqual(received.recipe,recipe);
  assert.equal(received.afterBase64,cleanAfter.toString('base64'));
  assert.match(received.snapshotId,/^friend-[a-f0-9]{64}$/);
  assert.equal(received.snapshotId,(await get(claim)).snapshotId);
  assert.ok(!JSON.stringify(received).includes(share.code));
  assert.ok(!JSON.stringify(received).includes(sha256(cleanAfter)));
  assert.equal((await get(path+'/shares',bob)).items.length,0);
  assert.equal((await get(path+'/shares',alice)).items.length,1);
  await call('DELETE',claim,bob,null,404);
  assert.doesNotMatch(JSON.stringify(await get(api,admin)),/街角暖光/);
  const cleared=await call('DELETE',path+'/sync',alice,{expectedRevision:1});
  assert.equal(cleared.cleared,true);
  assert.equal(cleared.revision,2);
  await call('PUT',path+'/sync',alice,{...storeSync,expectedRevision:1},409);

  const category=await write('/categories',{name:'皑雪',enabled:true,sortOrder:55});
  const draft=await write('/items',{...recipe,id:null,name:'雪山',category:'皑雪',expectedRevision:0});
  assert.equal((await catalog()).length,16);
  const attributed={...recipe,originId:draft.id,originVersion:1,originAuthor:'假署名'};
  await call('POST',path+'/shares',alice,{...friend,recipe:attributed},404);
  const live=await write('/items/'+draft.id+'/publish',{expectedRevision:1});
  assert.equal(live.status,'published');
  const derived=await call('POST',path+'/shares',alice,{...friend,recipe:attributed});
  assert.equal((await get(path+'/shares/'+derived.code)).recipe.originAuthor,'Huevia 官方');
  await db.query("UPDATE nikon_ai_shares SET expires_at=now()-interval '1 second' WHERE code=$1",[derived.code]);
  await get(path+'/shares/'+derived.code,null,404);
  await get(derived.url,null,404);
  await write('/categories',{...category,enabled:false,expectedRevision:1},409);
  await write('/categories',{...category,name:'银雪',expectedRevision:1});
  assert.equal((await catalog()).find(r=>r.id===draft.id).category,'银雪');
  const changed={...draft,category:'银雪',expectedRevision:1,name:'远山'};
  await write('/items',{...changed,mode:'image'},409);
  await write('/items',changed);
  assert.equal((await catalog()).find(r=>r.id===draft.id).name,'雪山');
  await write('/items/'+draft.id+'/publish',{expectedRevision:1},409);
  await write('/items/'+draft.id+'/publish',{expectedRevision:2});
  assert.equal((await catalog()).find(r=>r.id===draft.id).name,'远山');
  const restored=await write('/items/'+draft.id+'/rollback',{version:1,expectedRevision:2});
  assert.equal(restored.revision,3);
  assert.equal(restored.name,'雪山');
  assert.equal((await get(api+'/items/'+draft.id+'/history',admin)).items.length,3);
  await write('/items/'+draft.id+'/withdraw',{expectedRevision:3});
  assert.equal((await catalog()).length,16);
  await write('/items',{...changed,mode:'image',expectedRevision:3},409);
  const withPhotos=await write('/items',{...changed,expectedRevision:3,beforeBase64:post.beforeBase64,afterBase64:post.afterBase64});
  assert.match(withPhotos.beforeUrl,/^\/preset-library\/api\/ai-recipes\/samples\/[0-9a-f-]+\/4\/before\.jpg$/);
  assert.deepEqual(await get(withPhotos.beforeUrl,admin),cleanRecipeSample(before));
  await get(withPhotos.beforeUrl.replace('/api/','/'),null,404);
  const retained=await write('/items',{...changed,expectedRevision:4});
  assert.deepEqual(await get(retained.afterUrl,admin),cleanRecipeSample(after));
  const removed=await write('/items',{...changed,expectedRevision:5,beforeBase64:'',afterBase64:''});
  assert.equal(removed.afterUrl,'');
  assert.equal(removed.beforeUrl,'');
  assert.deepEqual(await get(retained.afterUrl,admin),cleanRecipeSample(after));

  const mine=await call('POST',path+'/submissions',alice,post);
  const id=mine.id, review='/submissions/'+id, publicView=async()=>(await catalog()).find(r=>r.id===id);
  assert.equal(mine.status,'pending');
  assert.equal((await get(path+'/submissions',alice)).items[0].recipeId,recipe.id);
  assert.equal((await get(path+'/submissions',bob)).items.length,0);
  assert.equal(await publicView(),undefined);
  const pending=(await get(api,admin)).submissions[0];
  await get(pending.beforeUrl,alice,401);
  assert.deepEqual(await get(pending.beforeUrl,admin),cleanRecipeSample(before));
  await get(pending.beforeUrl.replace('/api/','/'),null,404);
  await write(review+'/approve',{expectedRevision:2},409);
  await write(review+'/approve',{expectedRevision:1});
  const visible=await publicView();
  assert.equal(visible.author,'旅人');
  assert.equal(visible.source,'community');
  assert.equal(visible.reason,undefined);
  assert.deepEqual(await get(visible.afterUrl),cleanRecipeSample(after));
  await call('POST',path+'/'+id+'/favorite',bob,{favorite:true});
  await call('POST',path+'/'+id+'/favorite',bob,{favorite:true});
  assert.equal((await publicView()).favoriteCount,1);
  await call('POST',path+'/'+id+'/report',bob,{reason:'请复查授权'});
  const report=(await get(api,admin)).reports[0];
  assert.equal(report.submissionId,id);
  await write('/reports/'+report.id+'/resolve',{reason:'已复核'});
  assert.equal((await get(api,admin)).reports.length,0);
  await call('DELETE',path+review,bob,null,404);
  const update={...post,submissionId:id,recipe:{...recipe,name:'已更新'}};
  await call('POST',path+'/submissions',alice,{...update,recipe:{...recipe,id:'u9999'}},409);
  await call('POST',path+'/submissions',alice,update);
  assert.equal((await publicView()).name,recipe.name);
  await write(review+'/reject',{expectedRevision:2,reason:'请换样片'});
  await call('DELETE',path+review+'?expectedRevision=1',alice,null,409);
  assert.equal((await publicView()).name,recipe.name);
  assert.equal((await get(path+'/submissions',alice)).items[0].reason,'请换样片');
  assert.equal((await get(api+review+'/history',admin)).items.length,2);
  await call('DELETE',path+review,alice);
  assert.equal(await publicView(),undefined);
  await get(visible.afterUrl,null,404);
  assert.deepEqual((await get(claim)).recipe,recipe);
  await call('POST',path+'/submissions',alice,update);
  await write(review+'/approve',{expectedRevision:3});
  await call('DELETE',claim,alice);
  await get(claim,null,404);
  await get(share.url,null,404);
  assert.equal((await publicView()).name,'已更新');
  await write(review+'/withdraw',{expectedRevision:3,reason:'申请撤下'});
  assert.equal(await publicView(),undefined);
  await call('POST',path+'/submissions',alice,update,429);
});
