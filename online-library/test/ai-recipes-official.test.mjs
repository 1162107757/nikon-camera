import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { createAiRecipeRoutes } from '../server/ai-recipes.mjs';

const load = async date => JSON.parse(await readFile(
  new URL(`../data/ai-recipes-${date}.json`, import.meta.url), 'utf8'));

async function checkOfficialRows(batch, previous = []) {
  const names = new Set(previous.map(r => r.name)), prompts = new Set(previous.map(r => r.prompt));
  const order = new Set(previous.map(r => r.sortOrder));
  const store = {
    async aiRecipes(action, user, id, {recipe}) {
      assert.equal(action, 'adminSave');
      assert.equal(user, null);
      assert.equal(id, null);
      return {...recipe, id:'official-test', version:1};
    },
  };
  const {adminRoute} = createAiRecipeRoutes({store, prefix:'/preset-library'});
  for (const row of batch) {
    assert.ok(row.description && row.tags.length && !names.has(row.name) && !prompts.has(row.prompt));
    assert.ok(!order.has(row.sortOrder));
    order.add(row.sortOrder);
    names.add(row.name);
    prompts.add(row.prompt);
    let result;
    await adminRoute({method:'POST'}, {}, {
      path:'/api/ai-recipes/items', session:{username:'test'},
      readJson:async () => row, json: (_,reply) => { result = reply; },
    });
    for (const [field, value] of Object.entries(row)) assert.deepEqual(result[field], value, field);
  }
}

test('official recipes are accepted unchanged and cover each category and mode once', async () => {
  const batch = await load('20261213');
  const remaining = new Set(['人像','夜景','街拍','风景','胶片','日常','创意'].flatMap(
    category => ['color','image'].map(mode => category + '/' + mode)));
  for (const row of batch) assert.ok(remaining.delete(row.category + '/' + row.mode));
  assert.equal(remaining.size, 0);
  await checkOfficialRows(batch);
});

test('portrait collection is searchable in both modes and preserves the original scene', async () => {
  const batch = await load('20261214');
  await checkOfficialRows(batch, await load('20261213'));
  assert.equal(batch.length, 6);
  for (const mode of ['color','image']) {
    const group = batch.filter(r => r.mode === mode);
    assert.equal(group.length, 3);
    assert.equal(group.filter(r => r.recommended).length, 1);
    for (const row of group) {
      assert.equal(row.category, '人像');
      assert.ok(row.tags.includes('清透'));
      assert.match(row.prompt, /人物/);
      assert.match(row.prompt, /背景/);
      if (mode === 'image') {
        assert.match(row.prompt, /五官/);
        assert.match(row.prompt, /构图/);
        assert.match(row.prompt, /不增删任何物体/);
      }
    }
  }
});

test('日系清新 is a separate portrait image recipe and retains the original background', async () => {
  const batch = await load('20261214-forest');
  await checkOfficialRows(batch, [...await load('20261213'), ...await load('20261214')]);
  assert.equal(batch.length, 1);
  const [row] = batch;
  assert.equal(row.name, '日系清新');
  assert.equal(row.mode, 'image');
  assert.equal(row.category, '人像');
  assert.ok(row.tags.includes('清透'));
  for (const feature of ['浅天蓝', '薄荷绿', '斑驳光影', '柔焦', '皮肤纹理', '背景内容不变', '不增删任何物体']) {
    assert.ok(row.prompt.includes(feature), feature);
  }
});

test('December editing collection preserves both modes and four searchable sets', async () => {
  const batch = await load('20261215');
  const previous = await Promise.all(['20261213', '20261214', '20261214-forest'].map(load));
  await checkOfficialRows(batch, previous.flat());
  assert.equal(batch.length, 20);
  assert.equal(batch.filter(r => r.mode === 'color').length, 11);
  assert.equal(batch.filter(r => r.mode === 'image').length, 9);
  for (const group of ['自然人像', '日常救片', '胶片色调', '冬日创意']) {
    assert.equal(batch.filter(r => r.tags.includes(group)).length, 5);
  }
  for (const [name, action] of [
    ['桌面去杂物', '水瓶'], ['边缘去路人', '路人'], ['海边初雪', '雪'],
    ['圣诞暖灯', '灯串'], ['暗调慢门', '拖影'],
  ]) {
    const row = batch.find(r => r.name === name);
    assert.equal(row.mode, 'image');
    assert.ok(row.description.includes(action), name);
  }
});
