import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
let PGlite;
for (const relative of ['../../.community-pg-test/node_modules/@electric-sql/pglite/dist/index.js', '../../.tooling/phone-gallery236/pglite/node_modules/@electric-sql/pglite/dist/index.js']) {
  try { ({ PGlite } = await import(relative)); break; } catch {}
}
test('real SQL counts anonymous installs, deduplicates retries, tracks upgrades, daily status and policy', { skip: !PGlite }, async t => {
  const db = new PGlite(); t.after(() => db.close());
  await db.exec('CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role BYPASSRLS;');
  await db.exec(await readFile(new URL('../database/025-app-usage.sql', import.meta.url), 'utf8'));
  const record = async (id = 'a', version = 235, launch = '11111111-1111-4111-8111-111111111111', login = false, event = 'launch') => (await db.query(
    'SELECT nikon_app_usage_record($1,$2,$3,$4,$5,$6,$7,$8,$9) AS result',
    [id.repeat(64), launch, 'android', 'cc.huevia.next', version, '0.31.0-dev', login, event, 'd'.repeat(64)],
  )).rows[0].result;
  const summary = async () => (await db.query("SELECT nikon_app_usage_summary('android','cc.huevia.next',30) AS result")).rows[0].result;
  assert.equal((await record()).recorded, true); await record();
  let value = await summary(); assert.equal(value.versions[0].total_devices, 1); assert.equal(value.versions[0].launches, 1);
  assert.equal(value.versions[0].guest_devices, 1); assert.equal(value.daily[0].devices, 1);
  await record('a', 236, '22222222-2222-4222-8222-222222222222');
  await record('b', 236, '33333333-3333-4333-8333-333333333333', true);
  value = await summary();
  assert.equal(value.versions[0].version_code, 236); assert.equal(value.versions[0].current_devices, 2);
  assert.equal(value.versions[0].logged_in_devices, 1); assert.equal(value.versions[0].guest_devices, 1);
  assert.equal(value.versions[1].current_devices, 0); assert.equal(value.versions[1].total_devices, 1);
  await record('a', 236, '22222222-2222-4222-8222-222222222222', true, 'state');
  value = await summary(); assert.equal(value.versions[0].launches, 2); assert.equal(value.versions[0].logged_in_devices, 2);
  await db.exec("SELECT nikon_app_usage_settings_update(0,'admin')"); assert.equal((await record('c')).promptProbability, 0);
  await db.exec('SET ROLE anon'); await assert.rejects(db.query('SELECT * FROM nikon_app_usage_daily')); await db.exec('RESET ROLE');
  await db.exec('SET ROLE service_role'); assert.equal((await record('c')).recorded, true); await db.exec('RESET ROLE');
  for (let i = 0; i < 118; i++) await record('e');
  assert.equal((await record('e')).recorded, true); assert.equal((await record('e')).recorded, true); assert.equal((await record('e')).error, 'BUDGET');
});
