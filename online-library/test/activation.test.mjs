import assert from 'node:assert/strict';
import { generateKeyPairSync, randomUUID, verify } from 'node:crypto';
import { createServer } from 'node:http';
import test from 'node:test';
import { createHandler } from '../server/app.mjs';
import { randomToken, sha256 } from '../server/auth.mjs';

const installationId = 'local-installation-testing-abcdef';
const time = Date.parse('2026-12-08T02:00:00Z');

function checkedToken(publicKey, token) {
  const [payload, signature, extra] = token.split('.');
  assert.equal(extra, undefined);
  assert.ok(verify(null, Buffer.from(payload, 'ascii'), publicKey, Buffer.from(signature, 'base64url')));
  return JSON.parse(Buffer.from(payload, 'base64url').toString('utf8'));
}

async function fixture(t, withSigner = true) {
  const pair = generateKeyPairSync('ed25519');
  const calls = [];
  const token = randomToken(), admin = randomToken(), csrf = randomToken();
  const id = randomUUID();
  const user = { id, nickname: '离线兼容验证', status: 'active', provider: 'qq' };
  const currentRelease = { id: randomUUID(), platform: 'android', status: 'published', version_code: 313,
    channel: 'stable', notes: '已发布客户端更新清单夹具', revision: 8,
    metadata: { versionCode: 313, versionName: '0.31.66', minSdk: 24, abis: ['arm64-v8a'] } };
  const flags = { canRequest: true, granted: false };
  const config = { enabled: false, trialEnabled: true, trialDays: 3, offlineHours: 24, revision: 1,
    updatedAt: new Date(time).toISOString(), serverTime: time };
  const status = () => ({ config, accountId: id, trialAllowed: !flags.granted, trialUsed: flags.granted,
    trialIdentityVerified: true, entitlement: flags.granted ? { kind: 'trial', expiresAt: time + 30 * 3600000 } : null });
  const store = {
    configured: true,
    async catalogRows() { return []; },
    async rest(path) {
      assert.match(path, /^nikon_mobile_releases\?/);
      return [currentRelease];
    },
    async userSession(hash) {
      return hash === sha256(token) ? { user, expiresAt: new Date(time + 6 * 3600000).toISOString() } : null;
    },
    async session(hash) { return hash === sha256(admin) ? { username: 'admin', csrf_token: csrf } : null; },
    async rpc(name, params) {
      calls.push([name, params]);
      if (name === 'nikon_activation_attempt') return flags.canRequest;
      if (name === 'nikon_mobile_release_budget') return { allowed: true };
      if (name === 'nikon_activation_get_config') return config;
      if (name === 'nikon_activation_set_config') {
        Object.assign(config, { enabled: params.p_enabled, trialEnabled: params.p_trial_enabled,
          trialDays: params.p_trial_days, offlineHours: params.p_offline_hours, revision: config.revision + 1 });
        return config;
      }
      if (name === 'nikon_activation_issue') return { batchId: params.p_batch };
      if (name === 'nikon_activation_get_status') return status();
      if (name === 'nikon_activation_trial') { flags.granted = true; return { ...status(), replayed: false }; }
      if (name === 'nikon_activation_preview') return { accountId: id, codeHint: 'ABCDE', durationDays: 30,
        redeemBy: time + 86400000, replayed: false };
      if (name === 'nikon_activation_redeem') return { ...status(), replayed: true };
      if (name.endsWith('_page')) return { items: [], page: params.p_page, pageSize: params.p_size, hasMore: false };
      if (name.endsWith('_revoke') || name.endsWith('_void')) return { ok: true };
      throw new Error('unexpected RPC');
    }
  };
  const server = createServer();
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const origin = 'http://127.0.0.1:' + server.address().port;
  server.on('request', createHandler({ store, storage: {}, environmentId: 'activation-test', publicBaseUrl: origin,
    challengeSecret: 'activation-fixture-rate-limit-secret',
    secureCookies: false, activationSigningPrivateKey: withSigner ? pair.privateKey.export({ format: 'pem', type: 'pkcs8' }) : undefined }));
  async function request(path, { method = 'GET', as = 'guest', json, headers: extra = {} } = {}) {
    const headers = { ...as === 'user' ? { Authorization: 'Bearer ' + token } : as === 'admin'
      ? { Cookie: 'nikon_session=' + admin, Origin: origin, 'X-CSRF-Token': csrf } : {}, ...extra };
    if (json !== undefined) headers['Content-Type'] = 'application/json';
    const response = await fetch(`${origin}/preset-library${path}`, { method, headers, body: json === undefined ? undefined : JSON.stringify(json) });
    return { status: response.status, data: await response.json(), headers: response.headers };
  }
  return { request, verify: token => checkedToken(pair.publicKey, token), id, flags, calls, config };
}

test('activation stays opt-in across the real HTTP router while the switch is enabled', async t => {
  const f = await fixture(t);
  const oldEndpoints = ['/health', '/catalog.json', '/auth/me',
    '/releases/latest?packageName=cc.huevia.next&channel=stable&versionCode=313&sdk=33&abi=arm64-v8a'];
  const snapshot = () => Promise.all(oldEndpoints.map(path => f.request(path, { as: path === '/auth/me' ? 'user' : 'guest' })));
  const baseline = await snapshot();
  assert.deepEqual(baseline.map(x => x.status), [200, 200, 200, 200]);
  assert.equal(baseline[3].data.reason, 'current');
  const policy = await f.request('/activation/policy');
  assert.equal(f.verify(policy.data.policy).enabled, false);
  assert.equal(policy.headers.get('cache-control'), 'no-store');
  const { status } = await f.request('/api/activation/config', { method: 'PUT', as: 'admin', json: {
    enabled: true, trialEnabled: true, trialDays: 3, offlineHours: 24, expectedRevision: 1
  } });
  assert.equal(status, 200);
  assert.equal(f.verify((await f.request('/activation/policy')).data.policy).enabled, true);
  const activated = await snapshot();
  assert.deepEqual(activated.map(x => [x.status, x.data]), baseline.map(x => [x.status, x.data]));
});

test('policies and grants are Ed25519 signed, short-lived, and bound to the session and installation', async t => {
  const f = await fixture(t);
  f.config.enabled = true;
  const call = (route, json = { installationId }, as = 'user') => f.request(`/activation/${route}`, { method: 'POST', as, json });
  assert.equal((await call('status', { installationId }, 'guest')).status, 401);
  assert.equal((await call('status', { installationId: 'unsafe!' })).status, 400);
  const start = await call('status');
  assert.equal(start.data.grant, null);
  assert.equal(start.data.trialDays, 3);
  assert.equal(start.data.trialAllowed, true);
  const claim = await call('trial');
  assert.equal(claim.status, 200);
  assert.deepEqual(f.verify(claim.data.grant), {
    type: 'huevia.activation.grant', accountId: f.id, installationId,
    revision: 1, kind: 'trial', issuedAt: time, expiresAt: time + 6 * 3600000
  });
  assert.equal(f.verify(claim.data.policy).expiresAt, time + 24 * 3600000);
  assert.equal(claim.data.trialUsed, true);
  assert.throws(() => f.verify(claim.data.grant + '.invalid'));
});

test('admin issuance is protected and only digests reach storage, redeem confirms the signed-in account', async t => {
  const f = await fixture(t);
  f.config.enabled = true;
  const json = { quantity: 2, durationDays: 30, redeemBy: new Date(time + 86400000).toISOString(), note: '' };
  const adminCall = (method, action, body, headers) => f.request(`/api/activation/${action}`, { method, as: 'admin', json: body, headers });
  assert.equal((await f.request('/api/activation/config')).status, 401);
  assert.equal((await adminCall('POST', 'issue', json, { 'X-CSRF-Token': 'invalid' })).status, 403);
  assert.equal((await adminCall('POST', 'issue', { ...json, quantity: 501 })).status, 400);
  const issued = await adminCall('POST', 'issue', json);
  assert.equal(issued.status, 201);
  const [code, other] = issued.data.codes;
  assert.match(code, /^HV-(?:[2-9A-HJ-NP-Z]{5}-){3}[2-9A-HJ-NP-Z]{5}$/);
  assert.notEqual(code, other);
  const issue = f.calls.find(([name]) => name === 'nikon_activation_issue')[1];
  assert.equal(issue.p_codes.items.length, 2);
  assert.match(issue.p_codes.items[0].digest, /^[a-f0-9]{64}$/);
  assert.ok(!JSON.stringify(issue).includes(code));
  const userCall = (action, body) => f.request(`/activation/${action}`, { method: 'POST', as: 'user', json: { installationId, ...body } });
  assert.equal((await userCall('preview', { code: 'wrong' })).status, 400);
  assert.equal((await userCall('preview', { code })).data.accountId, f.id);
  assert.equal((await userCall('redeem', { code, expectedAccountId: randomUUID() })).status, 409);
  assert.ok(!f.calls.some(([name]) => name === 'nikon_activation_redeem'));
  assert.equal((await userCall('redeem', { code, expectedAccountId: f.id })).data.replayed, true);
  assert.equal((await adminCall('GET', 'grants?kind=trial&page=2&pageSize=4')).data.page, 2);
  f.flags.canRequest = false;
  assert.equal((await userCall('preview', { code })).status, 429);
});

test('missing signer leaves legacy endpoints operational and prevents enabling activation', async t => {
  const f = await fixture(t, false);
  assert.equal((await f.request('/health')).status, 200);
  assert.equal((await f.request('/catalog.json')).status, 200);
  assert.equal((await f.request('/activation/policy')).status, 503);
  const pending = await f.request('/api/activation/config', { method: 'PUT', as: 'admin', json: {
    enabled: true, trialEnabled: true, trialDays: 3, offlineHours: 24, expectedRevision: 1
  } });
  assert.equal(pending.status, 503);
  assert.equal(f.calls.length, 0);
});
