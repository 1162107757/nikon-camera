import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { setImmediate as settle } from 'node:timers/promises';
import { mountActivation } from '../admin/activation.js';

class Element extends EventTarget {
  constructor(tag) { super(); this.tag = tag; this.children = []; this.attributes = {}; this.value = ''; this.classList = { toggle() {} }; }
  set textContent(text) { this.children = [String(text)]; }
  get textContent() { return this.children.map(child => child instanceof Element ? child.textContent : child).join(''); }
  get valueAsNumber() { return Number(this.value); }
  setAttribute(key, value) { this.attributes[key] = value; }
  removeAttribute(key) { delete this.attributes[key]; }
  append(...children) {
    for (const child of children) if (child instanceof Element) child.parent = this;
    this.children.push(...children);
  }
  replaceChildren(...children) {
    for (const child of this.children) if (child instanceof Element) child.parent = null;
    this.children = [];
    this.append(...children);
  }
  contains(target) { return this === target || this.children.some(child => child instanceof Element && child.contains(target)); }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter(child => child !== this); }
  click() { if (!this.disabled) this.dispatchEvent(new Event('click')); }
  submit() { this.dispatchEvent(new Event('submit', { cancelable: true })); }
  reportValidity() { return true; }
  showModal() { this.open = true; }
  close() { this.open = false; this.dispatchEvent(new Event('close')); }
  focus() {}
  all(tag) {
    return this.children.filter(child => child instanceof Element)
      .flatMap(child => [...(child.tag === tag ? [child] : []), ...child.all(tag)]);
  }
  button(label) { return this.all('button').find(button => button.textContent === label); }
}

function fixture(t, handler, options = {}) {
  const root = new Element('main');
  const calls = [];
  globalThis.document = { createElement: tag => new Element(tag), body: new Element('body') };
  const module = mountActivation(root, {
    api: { async request(path, init) { calls.push({ path, init }); return handler(path, init); } },
    onError: () => false,
    ...options,
  });
  t.after(() => { module.destroy(); delete globalThis.document; });
  return { root, calls };
}

const config = { enabled: false, trialEnabled: true, trialDays: 3, offlineHours: 24, revision: 1 };

test('activation and feedback retain admin-only navigation and mounted routes', async () => {
  const html = await readFile(new URL('../admin/index.html', import.meta.url), 'utf8');
  const app = await readFile(new URL('../admin/app.js', import.meta.url), 'utf8');
  assert.match(html, /data-page="activation" data-admin-only hidden/);
  assert.match(html, /data-page="feedback" data-admin-only hidden/);
  assert.match(app, /activation: mountActivation/);
  assert.match(app, /feedback: mountFeedback/);
});

test('activation settings require confirmation and send the existing revision', async t => {
  let approve = false;
  const confirmations = [];
  const { root, calls } = fixture(t, (path, init) => init.method === 'PUT'
    ? { ...config, enabled: true, revision: 2 } : config, {
    confirm: async (title, detail) => { confirmations.push([title, detail]); return approve; },
  });
  await settle();
  assert.match(root.textContent, /总开关已关闭/);
  const toggle = root.all('input').find(input => input.type === 'checkbox');
  assert.equal(toggle.checked, false);
  toggle.checked = true;
  const form = root.all('form')[0];
  form.submit();
  await settle();
  assert.equal(calls.length, 1);
  assert.match(confirmations[0][1], /当前已发布版本可继续正常使用/);
  approve = true;
  form.submit();
  await settle();
  assert.equal(calls[1].path, '/api/activation/config');
  assert.equal(calls[1].init.method, 'PUT');
  assert.deepEqual(calls[1].init.body, { enabled: true, trialEnabled: true, trialDays: 3, offlineHours: 24, expectedRevision: 1 });
  assert.match(root.textContent, /总开关已开启/);
});

test('issuance shows plaintext once and recorded codes support masked lookup and reasoned void', async t => {
  const code = 'HV-ABCDE-FGHIJ-KLMNO-PQRST';
  const { root, calls } = fixture(t, (path, init) => {
    if (path.endsWith('/config')) return config;
    if (path.endsWith('/issue')) return { batchId: 'batch-01', codes: [code] };
    if (path.endsWith('/void')) return { ok: true };
    return { items: [{ id: 'one', batchId: 'batch-01', hint: 'PQRST', durationDays: null, state: 'unused', ignoredCode: code }], hasMore: false };
  });
  await settle();
  root.button('签发卡密').click();
  const form = root.all('form')[0];
  const permanent = root.all('input').find(input => input.type === 'checkbox');
  permanent.checked = true;
  permanent.dispatchEvent(new Event('change'));
  form.submit();
  await settle();
  assert.equal(calls[1].init.body.durationDays, null);
  assert.ok(Date.parse(calls[1].init.body.redeemBy) > Date.now());
  const reveal = root.all('dialog')[0];
  assert.equal(reveal.all('textarea')[0].value, code);
  reveal.button('关闭').click();
  assert.equal(root.all('dialog').length, 0);

  root.button('卡密记录').click();
  await settle();
  const search = root.all('input').find(input => input.type === 'search');
  search.value = '  PQRST ';
  root.all('form')[0].submit();
  await settle();
  assert.equal(new URL(calls.at(-1).path, 'https://example.test').searchParams.get('search'), 'PQRST');
  assert.match(root.textContent, /••••PQRST/);
  assert.ok(!root.textContent.includes(code));

  root.button('作废').click();
  const modal = root.all('dialog')[0];
  modal.all('form')[0].submit();
  await settle();
  assert.ok(calls.every(call => !call.path.endsWith('/void')));
  modal.all('textarea')[0].value = '重复签发';
  modal.all('form')[0].submit();
  await settle();
  assert.deepEqual(calls.find(call => call.path.endsWith('/void')).init.body, { id: 'one', reason: '重复签发' });
});

test('user details can open account-scoped grants and select the trial source', async t => {
  const { root, calls } = fixture(t, path => path.endsWith('/config') ? config : {
    items: [{ id: 'trial-01', accountId: 'user-001', nickname: '测试账号', kind: 'trial', expiresAt: '2099-01-01T00:00:00Z' }],
    hasMore: false,
  }, { account: 'user-001' });
  await settle();
  const first = new URL(calls[0].path, 'https://example.test');
  assert.equal(first.pathname, '/api/activation/grants');
  assert.equal(first.searchParams.get('search'), 'user-001');
  const filter = root.all('select')[0];
  filter.value = 'trial';
  filter.dispatchEvent(new Event('change'));
  await settle();
  assert.equal(new URL(calls.at(-1).path, 'https://example.test').searchParams.get('kind'), 'trial');
  assert.match(root.textContent, /测试账号/);
  assert.ok(root.button('撤回权益'));
});
