import assert from 'node:assert/strict';
import { resolveObjectURL } from 'node:buffer';
import test from 'node:test';
import { setImmediate as settle } from 'node:timers/promises';
import { api as adminApi, ApiError } from '../admin/api.js';
import { mountSupport } from '../admin/support.js';
import { mountFeedback } from '../admin/support-records.js';

class Element extends EventTarget {
  constructor(tagName) { super(); this.tagName = tagName; this.children = []; this.attributes = {}; }
  set textContent(text) { this.children = [String(text)]; }
  get textContent() { return this.children.map(child => typeof child === 'string' ? child : child.textContent).join(''); }
  setAttribute(key, value) { this.attributes[key] = value; }
  removeAttribute(key) { delete this.attributes[key]; }
  append(...children) { this.children.push(...children); }
  replaceChildren(...children) { this.children = children; }
  click() { this.dispatchEvent(new Event('click')); }
  remove() { document.body.children = document.body.children.filter(child => child !== this); }
  all(tagName) {
    const nodes = this.children.filter(child => child instanceof Element);
    return nodes.flatMap(node => [...(node.tagName === tagName ? [node] : []), ...node.all(tagName)]);
  }
  button(label) { return this.all('button').find(node => node.textContent === label); }
}

function fixture(t) {
  const root = new Element('main');
  const downloads = [];
  globalThis.document = {
    body: new Element('body'),
    createElement(tag) {
      const node = new Element(tag);
      if (tag === 'a') node.addEventListener('click', () => downloads.push([node.href, node.download]));
      return node;
    },
  };
  t.after(() => { delete globalThis.document; });
  return { root, downloads };
}

test('support records load on demand, support exact queries and keep stale pages out of the results', async t => {
  const { root } = fixture(t);
  const calls = [];
  let finishFirstPage;
  const api = { request(path) {
    calls.push(path);
    if (path === '/api/support') return new Promise(() => {});
    if (path.endsWith('q=HV-ABC123ABC123')) return Promise.resolve({
      items: [{ note: 'HV-ABC123ABC123', channel: 'alipay', createdAt: '2026-12-04T09:10:00Z' }], hasMore: false,
    });
    return new Promise(resolve => { finishFirstPage = resolve; });
  } };
  const page = mountSupport(root, { api, onError: () => false });
  t.after(() => page.destroy());
  assert.deepEqual(calls, ['/api/support']);
  root.button('付款备注记录').click();
  assert.equal(calls.at(-1), '/api/support/notes?page=1&pageSize=25');
  const input = root.all('input')[0];
  input.value = '  HV-ABC123ABC123  ';
  root.all('form')[0].dispatchEvent(new Event('submit', { cancelable: true }));
  await settle();
  finishFirstPage({ items: [{ note: 'stale' }], hasMore: true });
  await settle();
  assert.match(root.textContent, /HV-ABC123ABC123支付宝/);
  assert.ok(!root.textContent.includes('stale'));
  assert.match(root.textContent, /实际到账请在微信或支付宝核对/);
  assert.equal(root.all('time')[0].dateTime, '2026-12-04T09:10:00.000Z');
  root.button('收款配置').click();
  root.button('付款备注记录').click();
  assert.equal(calls.length, 3);
});

test('feedback displays only message, contact and time; attachment reads require a click and follow session handling', async t => {
  const { root, downloads } = fixture(t);
  const id = '98b9b899-6907-4091-8792-ea3a67d03db4';
  const message = '<img src=x onerror=alert(1)>\n快门后预览消失';
  const contact = '<a href=x>contact</a>';
  const calls = [], errors = [];
  let expired = false;
  const api = { async request(path, options) {
    calls.push({ path, options });
    if (path.endsWith('/diagnostics')) {
      if (expired) throw Object.assign(new Error('请重新登录'), { status: 401 });
      return new Blob(['{"private":"sensitive"}'], { type: 'application/json' });
    }
    if (path.includes('page=2&')) return { items: [], hasMore: false };
    return { items: [{ id, message, contact, hasDiagnostics: true, createdAt: '2026-12-04T09:10:00Z',
      diagnostics: { secret: 'never render' } }, { id, message: '第二条反馈', hasDiagnostics: false }], hasMore: true };
  } };
  const page = mountFeedback(root, { api, onError: error => { errors.push(error); return error.status === 401; } });
  t.after(() => page.destroy());
  await settle();
  assert.equal(calls.length, 1);
  assert.ok(root.all('p').some(node => node.textContent === message));
  assert.ok(root.textContent.includes(contact));
  assert.ok(!root.textContent.includes('never render'));
  assert.equal(root.all('img').length + root.all('a').length, 0);
  assert.equal(root.all('button').filter(node => node.textContent === '下载诊断报告').length, 1);
  root.button('下载诊断报告').click();
  await settle();
  assert.equal(calls.at(-1).path, `/api/feedback/${id}/diagnostics`);
  assert.equal(calls.at(-1).options.download, true);
  assert.equal(downloads.length, 1);
  assert.equal(downloads[0][1], `Huevia-诊断-${id}.json`);
  expired = true;
  root.button('下载诊断报告').click();
  await settle();
  assert.equal(errors[0].status, 401);
  assert.equal(downloads.length, 1);
  root.button('下一页').click();
  await settle();
  assert.equal(calls.at(-1).path, '/api/feedback?page=2&pageSize=25');
  assert.ok(root.button('上一页'));
  assert.ok(root.button('下一页').disabled);
  page.destroy();
  assert.ok(calls.at(-1).options.signal.aborted);
});

test('feedback downloads JSON bytes through the admin request client and handles an expired session', async t => {
  const { root, downloads } = fixture(t);
  const id = '98b9b899-6907-4091-8792-ea3a67d03db4';
  const report = JSON.stringify({ message: '传输中断\n“原图” & <RAW> 📷', events: ['USB', 'Wi-Fi'] }, null, 2);
  const errors = [];
  let expired = false;
  t.mock.method(globalThis, 'fetch', async path => {
    if (path.endsWith('/api/feedback?page=1&pageSize=25')) {
      return Response.json({ items: [{ id, message: '下载失败', hasDiagnostics: true }], hasMore: false });
    }
    assert.ok(path.endsWith(`/api/feedback/${id}/diagnostics`));
    if (expired) return Response.json({ error: { code: 'LOGIN_REQUIRED', message: '请重新登录' } }, { status: 401 });
    return new Response(report, { headers: { 'Content-Type': 'application/json; charset=utf-8' } });
  });
  const page = mountFeedback(root, { api: adminApi, onError: error => { errors.push(error); return error.status === 401; } });
  t.after(() => page.destroy());
  await settle();
  const trigger = root.button('下载诊断报告');
  trigger.click();
  await settle();
  assert.deepEqual(errors, []);
  assert.equal(downloads.length, 1);
  const [[url, filename]] = downloads;
  assert.equal(filename, `Huevia-诊断-${id}.json`);
  assert.equal(await resolveObjectURL(url).text(), report);
  assert.equal(document.body.children.length, 0);

  expired = true;
  trigger.click();
  await settle();
  assert.equal(errors.length, 1);
  assert.ok(errors[0] instanceof ApiError);
  assert.equal(errors[0].status, 401);
  assert.equal(errors[0].code, 'LOGIN_REQUIRED');
  assert.equal(downloads.length, 1);
  assert.equal(trigger.disabled, false);
});
