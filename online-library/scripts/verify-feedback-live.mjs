// Read-only deployment acceptance: invalid feedback fails before any database write.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdir, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

export async function verifyFeedbackLive(origin = 'https://admin.huevia.cc', { fetchImpl = fetch } = {}) {
  const address = new URL(origin);
  assert.ok(address.protocol === 'https:' || address.origin.startsWith('http://127.0.0.1:'), 'Use HTTPS or a loopback fixture');
  assert.equal(address.href, address.origin + '/', 'Origin must not contain credentials, a path, query or fragment');
  const prefix = address.origin + '/preset-library', admin = prefix + '/admin/';
  const assets = {}, checks = [];
  async function asset(relative) {
    const url = new URL(relative, admin);
    assert.equal(url.origin, address.origin, 'Admin assets must remain on the same origin');
    assert.ok(url.pathname.startsWith('/preset-library/admin/'), 'Unexpected admin asset path');
    const response = await fetchImpl(url, { redirect: 'error', signal: AbortSignal.timeout(15000) });
    assert.equal(response.status, 200, `Admin asset missing: ${url.pathname}`);
    const bytes = Buffer.from(await response.arrayBuffer());
    assert.ok(bytes.length <= 256 * 1024, 'Unexpected admin asset size');
    assets[url.pathname] = { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') };
    return bytes.toString('utf8');
  }
  const html = await asset('./');
  assert.match(html, /<a\b(?=[^>]*\bhref=["']#feedback["'])(?=[^>]*\bdata-page=["']feedback["'])[^>]*>/, 'Feedback navigation is missing');
  checks.push('feedbackNavigation');
  const entry = /<script\b(?=[^>]*\btype=["']module["'])[^>]*\bsrc=["']([^"']+)["']/.exec(html);
  assert.ok(entry, 'Admin module entry is missing');
  const app = await asset(entry[1]);
  const imported = /import\s*\{[^}]*\bmountFeedback\b[^}]*\}\s*from\s*["']([^"']+)["']/.exec(app);
  assert.ok(imported, 'Feedback module is not imported by the deployed entry');
  assert.match(app, /\bpageNames\s*=\s*\{[^}]*\bfeedback\s*:/, 'Feedback route name is missing');
  assert.match(app, /\bpageModules\s*=\s*\{[^}]*\bfeedback\s*:\s*mountFeedback\b/, 'Feedback route is not mounted');
  checks.push('feedbackEntryAndRoute');
  const records = await asset(imported[1]);
  assert.match(records, /export\s+function\s+mountFeedback\b/, 'Feedback module export is missing');
  assert.ok(records.includes('/api/feedback'), 'Feedback list is not connected');
  assert.ok(records.includes('/diagnostics'), 'Feedback attachment action is not connected');
  checks.push('feedbackListAndDiagnostics');
  // A stale request client accepts the option but still decodes JSON into a
  // plain object, which cannot be passed to URL.createObjectURL.
  const apiImport = /import\s*\{[^}]*\bapi\b[^}]*\}\s*from\s*["']([^"']+)["']/.exec(app);
  assert.ok(apiImport, 'Admin request client is not imported');
  const client = await asset(apiImport[1]);
  assert.match(records, /\/diagnostics`\s*,\s*\{[^}]*\bdownload\s*:\s*true\b/, 'Feedback download flag is missing');
  assert.match(client, /function\s+request\s*\([^)]*\bdownload\b/, 'Admin request client ignores download option');
  const blob = client.search(/if\s*\(\s*download\s*&&\s*response\.ok\s*\)\s*return\s+response\.blob\(\)/);
  assert.ok(blob >= 0 && blob < client.indexOf('response.json()'), 'Successful downloads must return a Blob before JSON decoding');
  checks.push('feedbackDownloadClient');
  const styles = await asset('./support.css');
  assert.ok(styles.includes('.support-feedback-body'), 'Feedback content styles are missing');
  checks.push('feedbackStyles');
  const list = await fetchImpl(prefix + '/api/feedback?page=1&pageSize=1', { redirect: 'error', signal: AbortSignal.timeout(15000) });
  assert.equal(list.status, 401, 'Feedback list must require an administrator session');
  checks.push('adminAuthenticationRequired');
  const invalid = await fetchImpl(prefix + '/app/feedback', {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: '{"message":""}',
    redirect: 'error', signal: AbortSignal.timeout(15000),
  });
  assert.equal(invalid.status, 400, 'App feedback route is missing or accepts empty feedback');
  assert.equal((await invalid.json()).error?.code, 'INVALID_FEEDBACK', 'Unexpected feedback validation response');
  checks.push('appFeedbackRoute');
  return { passed: true, origin: address.origin, checkedAt: new Date().toISOString(), checks, assets, feedbackCreated: false };
}

if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  const { values } = parseArgs({ options: { origin: { type: 'string' }, report: { type: 'string' } } });
  try {
    const report = await verifyFeedbackLive(values.origin);
    if (values.report) {
      const target = resolve(values.report);
      await mkdir(dirname(target), { recursive: true });
      await writeFile(target, JSON.stringify(report, null, 2) + '\n');
    }
    console.log(JSON.stringify(report));
  } catch (error) {
    console.error('Feedback deployment check failed: ' + error.message);
    process.exitCode = 1;
  }
}
