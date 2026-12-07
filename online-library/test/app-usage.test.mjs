import test from 'node:test';
import assert from 'node:assert/strict';
import { createAppUsageRoutes } from '../server/app-usage.mjs';

const installationId = 'a7100010-1111-4111-8111-111111111111';
const launchId = 'b7100010-1111-4111-8111-111111111111';
const payload = { installationId, launchId, platform: 'android', packageName: 'cc.huevia.next', versionCode: 236, versionName: '0.31.0-dev', loggedIn: false, event: 'launch' };
function fixture() {
  const calls = [], outputs = [];
  const routes = createAppUsageRoutes({ store: {
    serviceKey: 'test-private-service-key',
    async rpc(name, body) { calls.push({ name, body }); return name === 'nikon_app_usage_summary' ? { versions: [], daily: [], settings: { promptProbability: .5 } } : { recorded: true, promptProbability: .5 }; },
    async findAdmin(username) { return { username, disabled: username === 'disabled' }; },
  } });
  const req = { method: 'POST', headers: {}, socket: { remoteAddress: '127.0.0.1' } };
  const res = { setHeader() {} };
  const context = (body = payload) => ({ path: '/app/usage', url: new URL('https://example.test/app/usage'), readJson: async () => body, json: (_, data) => outputs.push(data) });
  return { calls, outputs, routes, req, res, context };
}
test('anonymous and signed-in launches both reach the record RPC without raw identity', async () => {
  const f = fixture();
  await f.routes.publicRoute(f.req, f.res, f.context());
  await f.routes.publicRoute(f.req, f.res, f.context({ ...payload, loggedIn: true }));
  assert.equal(f.calls.length, 2); assert.equal(f.calls[0].body.p_logged_in, false); assert.equal(f.calls[1].body.p_logged_in, true);
  assert.match(f.calls[0].body.p_installation, /^[a-f0-9]{64}$/);
  assert.equal(f.calls[0].body.p_installation, f.calls[1].body.p_installation);
  assert.ok(!JSON.stringify(f.calls).includes(installationId));
  assert.deepEqual(f.outputs[0], { recorded: true, promptProbability: .5 });
});
test('package identities stay separate and unknown packages/invalid usage are rejected', async () => {
  const f = fixture();
  await f.routes.publicRoute(f.req, f.res, f.context());
  await f.routes.publicRoute(f.req, f.res, f.context({ ...payload, packageName: 'cc.huevia' }));
  assert.notEqual(f.calls[0].body.p_installation, f.calls[1].body.p_installation);
  for (const change of [{ packageName: 'evil.app' }, { loggedIn: 'false' }, { versionCode: 0 }, { installationId: 'hardware-serial' }, { launchId: '' }, { versionName: '<script>' }]) {
    await assert.rejects(f.routes.publicRoute(f.req, f.res, f.context({ ...payload, ...change })));
  }
});
test('version records and reminder settings require a valid administrator; probability is bounded', async () => {
  const f = fixture();
  const ctx = { ...f.context(), path: '/api/app-usage', url: new URL('https://example.test/api/app-usage'), session: null };
  await assert.rejects(f.routes.adminRoute({ ...f.req, method: 'GET' }, f.res, ctx));
  await assert.rejects(f.routes.adminRoute({ ...f.req, method: 'GET' }, f.res, { ...ctx, session: { username: 'disabled' } }));
  await f.routes.adminRoute({ ...f.req, method: 'GET' }, f.res, { ...ctx, session: { username: 'admin' } });
  assert.equal(f.calls.at(-1).name, 'nikon_app_usage_summary');
  for (const probability of [0, .5, 1]) {
    await f.routes.adminRoute({ ...f.req, method: 'PUT' }, f.res, { ...ctx, path: '/api/app-usage/settings', session: { username: 'admin' }, readJson: async () => ({ promptProbability: probability }) });
    assert.equal(f.calls.at(-1).body.p_probability, probability);
  }
  for (const probability of [-1, 1.01, '50', null]) {
    await assert.rejects(f.routes.adminRoute({ ...f.req, method: 'PUT' }, f.res, { ...ctx, path: '/api/app-usage/settings', session: { username: 'admin' }, readJson: async () => ({ promptProbability: probability }) }));
  }
});
