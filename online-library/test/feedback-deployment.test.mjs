import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { verifyFeedbackLive } from '../scripts/verify-feedback-live.mjs';

async function fixture(overrides = {}) {
  const assets = {};
  for (const name of ['index.html', 'app.js', 'api.js', 'support-records.js', 'support.css']) {
    assets[name] = await readFile(new URL('../admin/' + name, import.meta.url), 'utf8');
  }
  return async (url, options = {}) => {
    const path = new URL(url).pathname;
    if (path.startsWith('/preset-library/admin/')) {
      const name = path.split('/').at(-1) || 'index.html';
      const value = overrides[name] ? overrides[name](assets[name]) : assets[name];
      return new Response(value, { status: value == null ? 404 : 200 });
    }
    if (path === '/preset-library/api/feedback') return new Response('{}', { status: overrides.publicFeedback ? 200 : 401 });
    assert.equal(path, '/preset-library/app/feedback');
    assert.equal(options.method, 'POST');
    assert.deepEqual(JSON.parse(options.body), { message: '' });
    return Response.json({ error: { code: 'INVALID_FEEDBACK' } }, { status: 400 });
  };
}

test('deployment accepts the actual admin entry graph and checks protected API and invalid App submission', async () => {
  const report = await verifyFeedbackLive('https://example.test', { fetchImpl: await fixture() });
  assert.ok(report.checks.includes('feedbackDownloadClient'));
  assert.equal(report.checks.length, 7);
  assert.equal(Object.keys(report.assets).length, 5);
  assert.equal(report.feedbackCreated, false);
});

test('deployment rejects a stale request client or a missing attachment download option', async () => {
  for (const [file, transform, expected] of [
    ['api.js', source => source.replace('download = false, ', ''), /ignores download option/],
    ['api.js', source => source.replace('return response.blob()', 'return response.json()'), /must return a Blob/],
    ['support-records.js', source => source.replace('download: true', 'download: false'), /download flag is missing/],
  ]) {
    const fetchImpl = await fixture({ [file]: transform });
    await assert.rejects(verifyFeedbackLive('https://example.test', { fetchImpl }), expected);
  }
});

test('deployment rejects a published feedback module whose navigation was omitted', async () => {
  await assert.rejects(verifyFeedbackLive('https://example.test', { fetchImpl: await fixture({
    'index.html': html => html.replace(/<a[^>]*data-page="feedback"[^>]*>[\s\S]*?<\/a>/, ''),
  }) }), /Feedback navigation is missing/);
});

test('deployment rejects an omitted entry route even when navigation and list module are present', async () => {
  await assert.rejects(verifyFeedbackLive('https://example.test', { fetchImpl: await fixture({
    'app.js': app => app.replace('feedback: mountFeedback', ''),
  }) }), /Feedback route is not mounted/);
});

test('deployment rejects an unprotected list and a missing diagnostics module', async () => {
  await assert.rejects(verifyFeedbackLive('https://example.test', { fetchImpl: await fixture({ publicFeedback: true }) }), /must require/);
  await assert.rejects(verifyFeedbackLive('https://example.test', { fetchImpl: await fixture({ 'support-records.js': () => null }) }), /Admin asset missing/);
});
