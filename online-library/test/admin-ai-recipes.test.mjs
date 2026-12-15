import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { setImmediate as settle } from 'node:timers/promises';
import { mountAiRecipes, sampleUrl } from '../admin/ai-recipes.js';

class Element extends EventTarget {
  constructor(tag) {
    super();
    this.tag = tag;
    this.children = [];
    this.files = [];
    this.value = '';
    this.attributes = {};
  }
  append(...children) {
    for (const node of children) if (node instanceof Element) node.parent = this;
    this.children.push(...children);
  }
  replaceChildren(...children) { this.children = []; this.append(...children); }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter(node => node !== this); }
  set textContent(value) { this.replaceChildren(String(value)); }
  get textContent() { return this.children.map(node => node instanceof Element ? node.textContent : node).join(''); }
  setAttribute(key, value) { this.attributes[key] = value; }
  get valueAsNumber() { return Number(this.value); }
  showModal() { this.open = true; }
  close() { this.open = false; this.dispatchEvent(new Event('close')); }
  focus() {}
  click() { if (!this.disabled) this.dispatchEvent(new Event('click')); }
  reportValidity() { return true; }
  submit() { this.dispatchEvent(new Event('submit', { cancelable: true })); }
  querySelectorAll(query) {
    const tags = query.split(', ');
    return this.children.filter(child => child instanceof Element)
      .flatMap(child => [...(tags.includes(child.tag) ? [child] : []), ...child.querySelectorAll(query)]);
  }
  button(label) { return this.querySelectorAll('button').find(node => node.textContent === label); }
}

const category = { id: 'night', name: '夜景', revision: 2, sortOrder: 3, enabled: true };
const item = { id: 'rain', name: '雨夜电影', prompt: '提亮暗部', category: '夜景', mode: 'color', style: 0, sortOrder: 2,
  recommended: true, tags: ['夜色'], description: '', revision: 5, publishedRevision: 4, status: 'published' };
const submission = { ...item, id: 'post', revision: 1, publishedRevision: null, status: 'pending', author: '小林', consent: true };
const catalog = {
  categories: [category], items: [item], submissions: [submission],
  reports: [{ id: 'report1', submissionId: 'rain', source: 'official', revision: 4, name: '雨夜电影', reason: '效果问题' }],
};
const history = { items: [{ ...item, version: 4, revision: 4, prompt: '原先的要求', actor: '测试管理员' }] };

function fixture(t, options = {}) {
  const calls = [], root = new Element('main');
  globalThis.document = { createElement: tag => new Element(tag) };
  const module = mountAiRecipes(root, {
    api: { async request(path, init) {
      calls.push({ path, ...init });
      if (path === '/api/ai-recipes') return catalog;
      if (path.endsWith('/history')) return history;
      return {};
    } },
    ...options,
  });
  t.after(() => { module.destroy(); delete globalThis.document; });
  return { calls, root, module, dialog: () => root.querySelectorAll('dialog').at(-1) };
}

test('admin navigation and community review reuse the protected module', async () => {
  const load = file => readFile(new URL('../admin/' + file, import.meta.url), 'utf8');
  assert.match(await load('index.html'), /data-page="ai-recipes" data-admin-only hidden/);
  assert.match(await load('app.js'), /'ai-recipes': mountAiRecipes/);
  assert.match(await load('community.js'), /mountAiRecipes\(body,/);
});

test('review photos only use the configured same-origin administrator route', () => {
  const site = 'https://admin.example.test';
  const file = site + '/prefix/admin/ai-recipes.js';
  const value = '/prefix/api/ai-recipes/samples/sample_01/3/before.jpg';
  assert.equal(sampleUrl(value, file), site + value);
  for (const bad of ['//evil.test/' + value, site + value, value + '?x', value.replace('/3/', '/../'),
    value.replace('/3/', '/0/'), value.replace('prefix/', ''), value.replace('before', 'other')]) {
    assert.equal(sampleUrl(bad, file), '');
  }
});

test('editing a published recipe preserves mode and revision and never silently publishes', async t => {
  const { root, calls, dialog } = fixture(t);
  await settle();
  root.button('编辑').click();
  assert.equal(dialog().querySelectorAll('select')[0].disabled, true);
  const form = dialog().querySelectorAll('form')[0];
  const prompt = form.querySelectorAll('textarea')[0];
  prompt.value = 'API Key = private';
  form.submit();
  await settle();
  assert.match(dialog().textContent, /疑似密钥/);
  assert.equal(calls.length, 1);
  prompt.value = '提亮阴影';
  form.submit();
  form.submit();
  await settle();
  assert.equal(calls.filter(call => call.method === 'POST').length, 1);
  assert.equal(calls[1].path, '/api/ai-recipes/items');
  assert.deepEqual(calls[1].body, { id: 'rain', expectedRevision: 5, mode: 'color', style: 0,
    name: '雨夜电影', prompt: '提亮阴影', category: '夜景', sortOrder: 2, recommended: true, tags: ['夜色'], description: '' });
});

test('comparison loads the live revision before publishing, history rebuilds a draft', async t => {
  const { root, calls, dialog } = fixture(t);
  await settle();
  root.button('预览并发布').click();
  assert.equal(dialog().button('确认发布').disabled, true);
  await settle();
  assert.match(dialog().textContent, /原先的要求/);
  assert.equal(dialog().button('确认发布').disabled, false);
  dialog().querySelectorAll('form')[0].submit();
  await settle();
  assert.equal(calls[2].path, '/api/ai-recipes/items/rain/publish');
  assert.deepEqual(calls[2].body, { expectedRevision: 5 });
  root.button('历史版本').click();
  await settle();
  dialog().button('恢复为新草稿').click();
  dialog().querySelectorAll('form')[0].submit();
  await settle();
  assert.equal(calls.at(-2).path, '/api/ai-recipes/items/rain/rollback');
  assert.deepEqual(calls.at(-2).body, { expectedRevision: 5, version: 4 });
});

test('editing a category sends its revision, name, ordering and enabled flag', async t => {
  const { root, calls, dialog } = fixture(t);
  await settle();
  root.button('分类管理').click();
  await settle();
  root.button('编辑分类').click();
  dialog().querySelectorAll('input')[0].value = '夜色';
  dialog().querySelectorAll('form')[0].submit();
  await settle();
  assert.equal(calls[2].path, '/api/ai-recipes/categories');
  assert.deepEqual(calls[2].body, { id: 'night', expectedRevision: 2, name: '夜色', sortOrder: 3, enabled: true });
});

test('pending submission with missing photos cannot be approved; rejection requires a reason', async t => {
  const { root, calls, dialog } = fixture(t, { embedded: 'submissions' });
  await settle();
  root.button('查看并审核').click();
  assert.equal(dialog().button('审核通过并上架').disabled, true);
  dialog().button('退回修改').click();
  const form = dialog().querySelectorAll('form')[0];
  form.submit();
  await settle();
  assert.ok(!calls.some(call => call.method));
  form.querySelectorAll('textarea')[0].value = '请重新选择样片';
  form.submit();
  await settle();
  assert.equal(calls.at(-2).path, '/api/ai-recipes/submissions/post/reject');
  assert.deepEqual(calls.at(-2).body, { expectedRevision: 1, reason: '请重新选择样片' });
});

test('report handling displays exactly the reported official revision and resolves separately', async t => {
  const { root, calls, dialog } = fixture(t, { embedded: 'reports' });
  await settle();
  root.button('处理举报').click();
  await settle();
  assert.equal(calls[1].path, '/api/ai-recipes/items/rain/history');
  assert.match(dialog().textContent, /原先的要求/);
  dialog().querySelectorAll('textarea')[0].value = '已核实';
  dialog().querySelectorAll('form')[0].submit();
  await settle();
  assert.equal(calls.at(-2).path, '/api/ai-recipes/reports/report1/resolve');
  assert.deepEqual(calls.at(-2).body, { reason: '已核实' });
  assert.equal(calls.filter(call => call.method === 'POST').length, 1);
});

test('leaving recipe management aborts outstanding requests, ignores stale responses and closes dialogs', async t => {
  const { root, calls, module } = fixture(t);
  module.destroy();
  await settle();
  assert.equal(calls[0].signal.aborted, true);
  assert.equal(root.textContent, '');
});
