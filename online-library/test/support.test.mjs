import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { createHandler } from '../server/app.mjs';
import { randomToken, sha256 } from '../server/auth.mjs';

const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQ8KgAAAFUANnsm43hAAAAAElFTkSuQmCC';
const imageHash = sha256(Buffer.from(png, 'base64'));

test('Support configuration keeps drafts private, publishes both channels and retires disabled codes', async t => {
  const row = { revision: 0, published_revision: 0, draft: {}, published: {}, public_config: {} };
  const token = randomToken(), csrfToken = randomToken();
  const store = {
    async session(hash) { return hash === sha256(token) ? { username: 'admin', csrf_token: csrfToken } : null; },
    async supportSettings() { return structuredClone(row); },
    async saveSupportSettings(revision, values) {
      if (row.revision !== revision) return null;
      Object.assign(row, values);
      row.public_config = structuredClone(row.published);
      for (const entry of Object.values(row.public_config.channels ?? {})) if (entry.image) delete entry.image.base64;
      return structuredClone(row);
    },
  };
  const server = createServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const origin = `http://127.0.0.1:${server.address().port}`;
  const prefix = '/preset-library';
  server.on('request', createHandler({ store, storage: {}, environmentId: 'support-test', publicBaseUrl: origin, secureCookies: false }));
  const get = (route, headers) => fetch(origin + prefix + route, { headers });
  const admin = { Cookie: `nikon_session=${token}` };
  const update = (body, csrf = csrfToken) => fetch(`${origin}${prefix}/api/support`, {
    method: 'PUT', headers: { ...admin, Origin: origin, 'Content-Type': 'application/json', 'X-CSRF-Token': csrf }, body: JSON.stringify(body),
  });
  const data = {
    revision: 0, enabled: true, description: '支持后续开发', promptPercent: 15, publish: false,
    channels: { wechat: { enabled: true, payee: '微信收款方', image: png }, alipay: { enabled: true, payee: '支付宝收款方', image: png } },
  };
  assert.equal((await get('/api/support')).status, 401);
  assert.equal((await update(data, 'invalid')).status, 403);
  assert.equal((await update({ ...data, promptPercent: 101 })).status, 400);
  assert.equal((await update({ ...data, channels: { ...data.channels, wechat: { ...data.channels.wechat, image: 'abcd' } } })).status, 400);
  assert.equal((await update({ ...data, publish: true, channels: { ...data.channels, alipay: { enabled: true, payee: '' } } })).status, 400);
  const draft = await (await update(data)).json();
  assert.equal(draft.revision, 1);
  assert.equal(draft.channels.wechat.imageHash, imageHash);
  assert.ok(!JSON.stringify(draft).includes(png));
  const publicPath = `/app/support/qr/wechat/${imageHash}`;
  assert.equal((await get(publicPath)).status, 404);
  assert.equal((await get(`/api/support/qr/wechat/${imageHash}`)).status, 401);
  assert.equal((await get(`/api/support/qr/wechat/${imageHash}`, admin)).status, 200);
  const publicBefore = await (await get('/app/support')).json();
  assert.deepEqual(publicBefore.channels, []);
  assert.equal(publicBefore.promptProbability, 0);

  const publish = { ...data, revision: 1, publish: true, channels: { wechat: { enabled: true, payee: '微信收款方' }, alipay: { enabled: true, payee: '支付宝收款方' } } };
  assert.equal((await update(publish)).status, 200);
  assert.equal((await update(publish)).status, 409);
  const live = await (await get('/app/support')).json();
  assert.equal(live.promptProbability, .15);
  assert.deepEqual(live.channels.map(entry => [entry.id, entry.payee]), [['wechat', '微信收款方'], ['alipay', '支付宝收款方']]);
  assert.ok(!JSON.stringify(live).includes(png));
  const qr = await fetch(origin + live.channels[0].imageUrl);
  assert.equal(qr.headers.get('content-type'), 'image/png');
  assert.equal(qr.headers.get('cache-control'), 'no-store');
  assert.equal(Buffer.from(await qr.arrayBuffer()).toString('base64'), png);

  assert.equal((await update({ ...publish, revision: 2, channels: { ...publish.channels, wechat: { ...publish.channels.wechat, enabled: false } } })).status, 200);
  assert.equal((await get(publicPath)).status, 404);
  assert.deepEqual((await (await get('/app/support')).json()).channels.map(entry => entry.id), ['alipay']);
  assert.equal((await update({ ...publish, revision: 3, enabled: false })).status, 200);
  const disabled = await (await get('/app/support')).json();
  assert.equal(disabled.enabled, false);
  assert.deepEqual(disabled.channels, []);
});

let PGlite;
try { ({ PGlite } = await import('../../.community-pg-test/node_modules/@electric-sql/pglite/dist/index.js')); } catch {}
test('Support migration projects public metadata without image bytes and denies direct anonymous reads', { skip: !PGlite }, async t => {
  const db = new PGlite();
  t.after(() => db.close());
  await db.exec('CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role BYPASSRLS;');
  await db.exec(await readFile(new URL('../database/028-support-settings.sql', import.meta.url), 'utf8'));
  await db.exec('SET ROLE service_role');
  const published = { enabled: true, channels: { wechat: { enabled: true, image: { base64: png, sha256: imageHash } } } };
  const updated = await db.query('UPDATE nikon_support_settings SET revision=1, published_revision=1, published=$1 WHERE singleton AND revision=0 RETURNING public_config', [JSON.stringify(published)]);
  assert.equal(updated.rows[0].public_config.channels.wechat.image.sha256, imageHash);
  assert.ok(!JSON.stringify(updated.rows).includes(png));
  assert.equal((await db.query('UPDATE nikon_support_settings SET revision=2 WHERE singleton AND revision=0 RETURNING revision')).rows.length, 0);
  await db.exec('SET ROLE anon');
  await assert.rejects(() => db.query('SELECT draft FROM nikon_support_settings'), /permission denied/);
});
