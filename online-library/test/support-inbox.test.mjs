import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import test from 'node:test';
import { createHandler } from '../server/app.mjs';
import { randomToken, sha256 } from '../server/auth.mjs';
import { ServiceError } from '../server/cloudbase.mjs';

async function fixture(t) {
  const admin = randomToken(), bearer = randomToken(), userId = randomUUID();
  const notes = new Map(), feedback = [], feedbackRetries = new Map();
  const flags = { allowed: true, published: true };
  const at = '2026-12-04T12:00:00Z';
  const store = {
    async session(hash) { return hash === sha256(admin) ? { username: 'admin' } : null; },
    async userSession(hash) { return hash === sha256(bearer) ? { user: { id: userId, status: 'active' } } : null; },
    async rpc(name, p) {
      if (name === 'nikon_support_write_allowed') return flags.allowed;
      if (name === 'nikon_submit_app_feedback') {
        const existing = feedbackRetries.get(p.p_request_key);
        if (existing) {
          if (existing.message !== p.p_message || existing.contact !== p.p_contact || existing.hasDiagnostics !== (p.p_diagnostics !== null)) {
            throw new ServiceError(409, 'FEEDBACK_REQUEST_CONFLICT', '请作为新的反馈提交。');
          }
          return { id: existing.id, createdAt: existing.createdAt };
        }
        const row = { id: randomUUID(), createdAt: at, userId: p.p_user_id, message: p.p_message, contact: p.p_contact,
          hasDiagnostics: p.p_diagnostics !== null, diagnostics: p.p_diagnostics };
        if (p.p_request_key !== null) feedbackRetries.set(p.p_request_key, row);
        feedback.unshift(row);
        return { id: row.id, createdAt: at };
      }
      assert.equal(name, 'nikon_support_issue_note');
      if (!flags.published) throw new ServiceError(409, 'SUPPORT_CHANNEL_UNAVAILABLE', '该收款方式暂不可用。');
      if (!notes.has(p.p_request_key)) notes.set(p.p_request_key, { note: p.p_note, channel: p.p_channel, userId: p.p_user_id, createdAt: at });
      const { note, channel, createdAt } = notes.get(p.p_request_key);
      return { note, channel, createdAt };
    },
    async rest(path) {
      const [table, query] = path.split('?'), params = new URLSearchParams(query);
      if (params.get('select') === 'diagnostics') return feedback.filter(row => params.get('id') === 'eq.' + row.id).map(row => ({ diagnostics: row.diagnostics }));
      let rows;
      if (table === 'nikon_app_feedback') {
        assert.ok(!params.get('select').split(',').includes('diagnostics'));
        rows = feedback.map(({ diagnostics, ...row }) => row);
      } else {
        assert.equal(table, 'nikon_support_notes');
        rows = [...notes.values()].filter(row => !params.has('note') || params.get('note') === 'eq.' + row.note);
      }
      return rows.slice(+params.get('offset'), +params.get('offset') + +params.get('limit'));
    },
  };
  const server = createServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const origin = 'http://127.0.0.1:' + server.address().port;
  server.on('request', createHandler({ store, storage: {}, publicBaseUrl: origin, environmentId: 'local',
    challengeSecret: 'local-test-only-community-secret', trustedProxyHops: 1, secureCookies: false }));
  const get = (path, auth = false) => fetch(origin + '/preset-library' + path, { headers: auth ? { Cookie: 'nikon_session=' + admin } : {} });
  const post = (path, body, headers = {}) => fetch(origin + '/preset-library' + path, {
    method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Forwarded-For': '192.0.2.20', ...headers }, body: JSON.stringify(body),
  });
  return { get, post, user: { Authorization: 'Bearer ' + bearer }, flags, feedback, userId };
}

test('notes remain unique and retryable per sender/channel, admin can reconcile exact codes', async t => {
  const { post, get, user, userId, flags } = await fixture(t);
  const path = '/app/support/notes', data = { requestId: randomUUID(), channel: 'wechat' };
  const note = await (await post(path, data)).json();
  assert.match(note.note, /^HV-[2-9A-HJ-NP-Z]{12}$/);
  assert.deepEqual(Object.keys(note).sort(), ['channel', 'createdAt', 'note']);
  assert.deepEqual(await (await post(path, data)).json(), note);
  const account = await (await post(path, data, user)).json();
  assert.notEqual(account.note, note.note);
  assert.notEqual((await (await post(path, { ...data, channel: 'alipay' })).json()).note, note.note);
  assert.equal((await post(path, { channel: 'wechat', requestId: 'aaa' })).status, 400);
  assert.equal((await post(path, data, { Authorization: 'Bearer ' + randomToken() })).status, 401);
  assert.equal((await get('/api/support/notes')).status, 401);
  const list = await (await get('/api/support/notes?pageSize=1', true)).json();
  assert.ok(list.hasMore);
  const found = await (await get('/api/support/notes?q=' + account.note.toLowerCase(), true)).json();
  assert.equal(found.items.length, 1);
  assert.equal(found.items[0].userId, userId);
  assert.equal((await get('/api/support/notes?pageSize=101', true)).status, 400);
  flags.published = false;
  assert.equal((await post(path, data)).status, 409);
  flags.allowed = false;
  assert.equal((await post(path, data)).status, 429);
});

test('feedback works without login and only admins can download a minimized diagnostic', async t => {
  const { post, get, user, userId, feedback } = await fixture(t);
  const path = '/app/feedback', data = { message: '注册失败\n请求协助', contact: ' test@example.com ' };
  const diagnostics = {
    schema: 1, application: { version: '0.31.1', build: 242, platform: 'android', systemVersion: '/private/path' },
    account: { token: 'secret-token' }, library: { photos: 2, filenames: ['secret.jpg'] },
    state: { ready: true, signedIn: false, credentials: 'sensitive' },
    appStability: { available: true, lastJavaCrash: { message: 'sensitive' } },
    camera: { trace: ['wall_ms=12 mono_ms=10 event=PTP_OP_BEGIN op=0x9010', 'camera=secret'] },
    operations: [{ operation: 'account.register', at: '2026-12-04T12:00:00.123456Z', status: 'failed', elapsedMs: 832, token: 'sensitive' }],
  };
  const submission = await post(path, { ...data, diagnostics, userId: randomUUID() });
  assert.equal(submission.status, 201);
  const receipt = await submission.json();
  assert.deepEqual(Object.keys(receipt).sort(), ['createdAt', 'id']);
  assert.equal(feedback[0].userId, null);
  assert.ok(!/sensitive|secret|private|filenames/.test(JSON.stringify(feedback[0].diagnostics)));
  const download = '/api/feedback/' + receipt.id + '/diagnostics';
  assert.equal((await get(download)).status, 401);
  assert.equal((await get('/api/feedback')).status, 401);
  const doc = await get(download, true);
  assert.match(doc.headers.get('content-disposition'), /^attachment; filename="huevia-feedback-/);
  assert.equal(doc.headers.get('cache-control'), 'no-store');
  const report = await doc.json();
  assert.deepEqual(report.camera.trace, [diagnostics.camera.trace[0]]);
  assert.equal(report.operations[0].operation, 'account.register');
  const noFile = await (await post(path, { message: '没有诊断' }, user)).json();
  assert.equal((await get('/api/feedback/' + noFile.id + '/diagnostics', true)).status, 404);
  const list = await (await get('/api/feedback', true)).json();
  assert.equal(list.items.length, 2);
  assert.equal(list.items[0].userId, userId);
  assert.equal(list.items[1].hasDiagnostics, true);
  assert.equal(list.items[1].contact, 'test@example.com');
  assert.ok(!JSON.stringify(list).includes('PTP_OP_BEGIN'));
  assert.equal((await post(path, { message: ' ', diagnostics })).status, 400);
  assert.equal((await post(path, { ...data, diagnostics: { schema: 2 } })).status, 400);
  assert.equal((await post(path, { ...data, diagnostics: { ...diagnostics, oversized: 'x'.repeat(256 * 1024) } })).status, 413);
  assert.equal((await post(path, { ...data, contact: 'a\nb' })).status, 400);
  assert.equal((await post(path, data, { Origin: 'https://foreign.invalid' })).status, 403);
});

test('feedback UUID retries share one receipt for a user or anonymous source, while older clients can submit independently', async t => {
  const { post, user, feedback } = await fixture(t);
  const requestId = randomUUID(), path = '/app/feedback', anotherSource = { 'X-Forwarded-For': '198.51.100.1' };
  const content = { message: '重试上一份反馈', requestId };
  const [first, second] = await Promise.all([post(path, content), post(path, { ...content, requestId: requestId.toUpperCase() })]);
  const anonymous = await first.json();
  assert.deepEqual(anonymous, await second.json());
  assert.equal(feedback.length, 1);
  assert.notEqual((await (await post(path, content, anotherSource)).json()).id, anonymous.id);
  const account = await (await post(path, content, user)).json();
  assert.notEqual(account.id, anonymous.id);
  assert.deepEqual(await (await post(path, content, { ...user, ...anotherSource })).json(), account);
  assert.equal((await post(path, { ...content, contact: '修改后的联系方式' })).status, 409);
  assert.equal((await post(path, { ...content, requestId: 'invalid' })).status, 400);
  const legacy = { message: content.message };
  assert.notEqual((await (await post(path, legacy)).json()).id, (await (await post(path, legacy)).json()).id);
});

let PGlite;
try { ({ PGlite } = await import('../../.community-pg-test/node_modules/@electric-sql/pglite/dist/index.js')); } catch {}
test('SQL enforces private inbox, enabled channels, unique note/idempotency and source budgets', { skip: !PGlite }, async t => {
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec('CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role BYPASSRLS;');
  const migration = name => readFile(new URL('../database/' + name + '.sql', import.meta.url), 'utf8');
  for (const name of ['001-library', '002-users', '003-password-accounts', '004-preset-categories', '005-community', '028-support-settings', '029-support-inbox', '029-support-inbox']) {
    await db.exec(await migration(name));
  }
  await db.exec('SET ROLE service_role');
  const issue = async (key = 'a', note = 'HV-23456789ABCD') => (await db.query("SELECT nikon_support_issue_note($1,'wechat',NULL,$2) AS result", [key.repeat(64), note])).rows[0].result;
  await assert.rejects(issue(), /SUPPORT_CHANNEL_UNAVAILABLE/);
  await db.query('UPDATE nikon_support_settings SET published=$1', [JSON.stringify({ enabled: true, channels: { wechat: {
    enabled: true, payee: 'Test', image: { sha256: 'a'.repeat(64), base64: 'a' },
  } } })]);
  const original = await issue();
  assert.equal(original.note, 'HV-23456789ABCD');
  assert.deepEqual(await issue('a', 'HV-ZZZZ2222YYYY'), original);
  assert.equal(await issue('b'), null);
  assert.equal((await issue('b', 'HV-23456789ABCE')).note, 'HV-23456789ABCE');
  assert.equal((await db.query('SELECT count(*)::int AS n FROM nikon_support_notes')).rows[0].n, 2);
  const inserted = await db.query("INSERT INTO nikon_app_feedback(message,diagnostics) VALUES('test',$1) RETURNING has_diagnostics", ['{"schema":1}']);
  assert.equal(inserted.rows[0].has_diagnostics, true);
  const submit = async (key, message = 'retry', diag = null) =>
    (await db.query("SELECT nikon_submit_app_feedback($1,NULL,$2,'',$3) receipt", [key, message, diag && JSON.stringify(diag)])).rows[0].receipt;
  const key = 'a'.repeat(64);
  const receipt = await submit(key, 'retry', { schema: 1, createdAt: 'first' });
  assert.deepEqual(await submit(key, 'retry', { schema: 1, createdAt: 'second' }), receipt);
  const saved = await db.query("SELECT diagnostics FROM nikon_app_feedback WHERE request_key=$1", [key]);
  assert.deepEqual(saved.rows, [{ diagnostics: { schema: 1, createdAt: 'first' } }]);
  await assert.rejects(submit(key), /FEEDBACK_REQUEST_CONFLICT/);
  await assert.rejects(submit(key, 'different', {}), /FEEDBACK_REQUEST_CONFLICT/);
  assert.notEqual((await submit(null)).id, (await submit(null)).id);
  for (let i = 0; i < 16; i++) {
    const allowed = (await db.query("SELECT nikon_support_write_allowed('feedback',$1) ok", ['a'.repeat(64)])).rows[0].ok;
    assert.equal(allowed, i < 15);
  }
  for (const role of ['anon', 'authenticated']) {
    await db.exec('SET ROLE ' + role);
    await assert.rejects(db.query('SELECT * FROM nikon_app_feedback'), /permission denied/);
    await assert.rejects(db.query('SELECT * FROM nikon_support_notes'), /permission denied/);
    await assert.rejects(issue(), /permission denied/);
    await assert.rejects(submit(key), /permission denied/);
  }
});
