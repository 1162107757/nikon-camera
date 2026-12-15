import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';

// A disposable local database, separate from every workspace and production instance.
const name = 'huevia-activation-test-' + randomUUID();
const image = process.env.HUEVIA_ACTIVATION_POSTGRES_IMAGE || 'docker.m.daocloud.io/library/postgres:16-alpine';
function docker(args, input = '') {
  return new Promise((resolve, reject) => {
    const child = spawn('docker', args, { stdio: ['pipe','pipe','pipe'] });
    let stdout = '', stderr = '';
    child.on('error', reject);
    child.stdin.on('error', () => {});
    child.stdout.setEncoding('utf8').on('data', part => stdout += part);
    child.stderr.setEncoding('utf8').on('data', part => stderr += part);
    child.on('close', code => code === 0 ? resolve(stdout.trim()) : reject(new Error(stderr.trim())));
    child.stdin.end(input);
  });
}
const sql = statement => docker(['exec', '-i', name, 'psql', '-h', '127.0.0.1', '-U', 'postgres', '-qAt', '-v', 'ON_ERROR_STOP=1'], statement);
const rpc = async statement => JSON.parse(await sql(`SET ROLE service_role;\nSELECT to_jsonb(${statement});`));
const text = value => "'" + String(value).replaceAll("'", "''") + "'";
const uuid = value => text(value) + '::uuid';
const consumerA = randomUUID(), consumerB = randomUUID(), consumerWithoutQq = randomUUID();
const date = new Date(Date.now() + 7 * 86400000).toISOString();

async function issue(digest, days, deadline = text(date) + '::timestamptz') {
  const batch = randomUUID();
  const data = text(JSON.stringify({ items: [{ digest, hint: 'ABCDE' }] })) + '::jsonb';
  await rpc(`nikon_activation_issue(${uuid(batch)},${data},${days},${deadline},'部署前验证','reviewer')`);
  return batch;
}

let launched = false;
try {
  await docker(['run', '--rm', '--detach', '--name', name, '--env', 'POSTGRES_HOST_AUTH_METHOD=trust', image]);
  launched = true;
  for (let attempt = 0; ; attempt++) {
    try { await sql('SELECT 1;'); break; }
    catch (error) {
      if (attempt === 29) throw error;
      await new Promise(resolve => setTimeout(resolve, 400));
    }
  }
  await sql('CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role BYPASSRLS;');
  for (const migration of ['001-library.sql', '002-users.sql', '030-activation.sql', '030-activation.sql']) {
    await sql(await readFile(new URL('../database/' + migration, import.meta.url), 'utf8'));
  }
  await sql(`INSERT INTO nikon_users(id,nickname) VALUES (${uuid(consumerA)},'用户甲'),(${uuid(consumerB)},'用户乙'),(${uuid(consumerWithoutQq)},'密码账号');
    INSERT INTO nikon_user_identities(provider,app_id,provider_subject,user_id) VALUES
    ('qq','12345',repeat('A',32),${uuid(consumerA)}),('qq','12345',repeat('B',32),${uuid(consumerB)});`);
  const initial = await rpc('nikon_activation_get_config()');
  assert.deepEqual([initial.enabled,initial.trialEnabled,initial.trialDays,initial.offlineHours,initial.revision], [false,true,3,24,1]);
  await assert.rejects(sql('SET ROLE anon; SELECT nikon_activation_get_config();'), /permission denied/);
  await assert.rejects(sql('SET ROLE authenticated; SELECT digest FROM nikon_activation_codes;'), /permission denied/);
  await assert.rejects(rpc(`nikon_activation_trial(${uuid(consumerA)})`), /ACTIVATION_DISABLED/);
  await rpc('nikon_activation_set_config(true,true,3,24,1,\'reviewer\')');
  await assert.rejects(rpc('nikon_activation_set_config(false,true,3,24,1,\'reviewer\')'), /ACTIVATION_CONFIG_CONFLICT/);

  const trial = await rpc(`nikon_activation_trial(${uuid(consumerA)})`);
  assert.equal(trial.entitlement.kind, 'trial');
  assert.equal(trial.trialUsed, true);
  assert.equal(trial.trialAllowed, false);
  const trialRepeat = await rpc(`nikon_activation_trial(${uuid(consumerA)})`);
  assert.equal(trialRepeat.replayed, true);
  assert.equal(trialRepeat.entitlement.expiresAt, trial.entitlement.expiresAt);
  await assert.rejects(rpc(`nikon_activation_trial(${uuid(consumerWithoutQq)})`), /ACTIVATION_TRIAL_IDENTITY_REQUIRED/);

  const code = '1'.repeat(64);
  const batch = await issue(code, 7);
  const race = await Promise.allSettled([consumerA,consumerB].map(id => rpc(`nikon_activation_redeem(${uuid(id)},${text(code)})`)));
  assert.equal(race.filter(r => r.status === 'fulfilled').length, 1);
  const winner = race.find(r => r.status === 'fulfilled').value;
  assert.equal(winner.entitlement.kind, 'card');
  assert.match(race.find(r => r.status === 'rejected').reason.message, /ACTIVATION_CODE_USED/);
  const same = await rpc(`nikon_activation_redeem(${uuid(winner.accountId)},${text(code)})`);
  assert.equal(same.replayed, true);
  assert.equal(same.entitlement.expiresAt, winner.entitlement.expiresAt);
  assert.deepEqual(same.redemption, winner.redemption);
  assert.ok(same.history.some(row => row.id === winner.redemption.id));
  const nonWinner = await rpc(`nikon_activation_get_status(${uuid(winner.accountId === consumerA ? consumerB : consumerA)})`);
  assert.ok(!nonWinner.history.some(row => row.id === winner.redemption.id));
  const codes = await rpc(`nikon_activation_codes_page(${text(batch)},1,10)`);
  assert.equal(codes.items.length, 1);
  const oldGrant = (await rpc(`nikon_activation_grants_page(${text(winner.accountId)},'card',1,10)`)).items[0];
  assert.equal(codes.items[0].state, 'redeemed');
  assert.ok(!JSON.stringify(codes).includes(code));
  assert.equal(await sql(`SELECT count(*) FROM nikon_activation_grants WHERE code_id=${uuid(codes.items[0].id)};`), '1');

  const renewal = '2'.repeat(64);
  await issue(renewal, 11);
  const renewed = await rpc(`nikon_activation_redeem(${uuid(winner.accountId)},${text(renewal)})`);
  assert.equal(renewed.entitlement.expiresAt - winner.entitlement.expiresAt, 11 * 86400000);
  await assert.rejects(rpc(`nikon_activation_void(${uuid(codes.items[0].id)},'核销后作废','reviewer')`), /ACTIVATION_CODE_USED/);
  await rpc(`nikon_activation_revoke(${uuid(oldGrant.id)},'撤回一笔授权','reviewer')`);
  const reduced = await rpc(`nikon_activation_get_status(${uuid(winner.accountId)})`);
  assert.equal(reduced.entitlement.kind, 'card');
  assert.ok(reduced.entitlement.expiresAt < renewed.entitlement.expiresAt);
  const remaining = (await rpc(`nikon_activation_grants_page(${text(winner.accountId)},'card',1,10)`)).items.find(g => !g.revokedAt);
  assert.equal(Date.parse(remaining.expiresAt) - Date.parse(remaining.startsAt), 11 * 86400000);

  const voidCode = '3'.repeat(64);
  const unclaimedBatch = await issue(voidCode, 7);
  const codeRow = (await rpc(`nikon_activation_codes_page(${text(unclaimedBatch)},1,10)`)).items[0];
  await rpc(`nikon_activation_void(${uuid(codeRow.id)},'用户未使用','reviewer')`);
  await assert.rejects(rpc(`nikon_activation_preview(${uuid(consumerA)},${text(voidCode)})`), /ACTIVATION_CODE_INVALID/);
  await assert.rejects(issue('4'.repeat(64), 3, "clock_timestamp()-interval '1 hour'"), /ACTIVATION_INVALID_ISSUE/);

  const forever = '5'.repeat(64);
  await issue(forever, 'NULL');
  const permanent = await rpc(`nikon_activation_redeem(${uuid(consumerWithoutQq)},${text(forever)})`);
  assert.equal(permanent.entitlement.expiresAt, null);
  const surplus = '6'.repeat(64);
  await issue(surplus, 3);
  await assert.rejects(rpc(`nikon_activation_redeem(${uuid(consumerWithoutQq)},${text(surplus)})`), /ACTIVATION_ALREADY_PERMANENT/);
  assert.equal((await rpc(`nikon_activation_preview(${uuid(consumerWithoutQq)},${text(surplus)})`)).replayed, false);

  const attempt = `nikon_activation_attempt('${'7'.repeat(64)}',2,30)`;
  assert.equal(await rpc(attempt), true);
  assert.equal(await rpc(attempt), true);
  assert.equal(await rpc(attempt), false);
  assert.ok(Number(await sql('SELECT count(*) FROM nikon_activation_audit;')) >= 8);
  console.log('PASS: PostgreSQL 16 default OFF, role isolation, secure config revisions, trial and card idempotency, parallel redemption, renewal, revoke, void and attempt limits.');
} finally {
  if (launched) await docker(['stop', name]);
}
