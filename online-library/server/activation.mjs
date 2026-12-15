import { createPrivateKey, randomBytes, randomUUID, sign } from 'node:crypto';
import { sha256 } from './auth.mjs';
import { ServiceError } from './cloudbase.mjs';

const HOUR_MS = 3600000;
const DAY_MS = 24 * HOUR_MS;
const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const INSTALLATION_ID = /^[A-Za-z0-9_-]{22,128}$/;
const CODE_ALPHABET = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';

function fail(status, code, message) {
  throw new ServiceError(status, code, message);
}

function privateKey(input) {
  if (typeof input !== 'string' || !input.trim()) return null;
  try {
    const value = input.trim();
    const key = createPrivateKey(value.startsWith('-----BEGIN') ? value : Buffer.from(value, 'base64'));
    return key.asymmetricKeyType === 'ed25519' ? key : null;
  } catch {
    // Invalid activation settings never prevent the existing App API from starting.
    return null;
  }
}

function codeDigest(value) {
  if (typeof value !== 'string' || value.length > 48 || /[^A-Za-z0-9\-\s]/.test(value)) {
    fail(400, 'ACTIVATION_CODE_INVALID', '请输入有效的卡密。');
  }
  const normalized = value.toUpperCase().replace(/[\s-]/g, '');
  if (!/^HV[2-9A-HJ-NP-Z]{20}$/.test(normalized)) fail(400, 'ACTIVATION_CODE_INVALID', '请输入有效的卡密。');
  return sha256(`huevia-activation-code-v1:${normalized}`);
}

function randomCode() {
  const raw = Array.from(randomBytes(20), byte => CODE_ALPHABET[byte & 31]).join('');
  const code = `HV-${raw.match(/.{5}/g).join('-')}`;
  return { code, hint: raw.slice(-5), digest: codeDigest(code) };
}

function integer(value, min, max) {
  return Number.isSafeInteger(value) && value >= min && value <= max;
}

function cleanText(value, maximum, required = false) {
  if (typeof value !== 'string' || /[\x00-\x1f\x7f]/.test(value)
      || [...value.trim()].length > maximum || (required && !value.trim())) {
    fail(400, 'ACTIVATION_INVALID_INPUT', '请检查填写内容后重试。');
  }
  return value.trim();
}

function pagination(url) {
  const page = url.searchParams.get('page') ?? '1';
  const size = url.searchParams.get('pageSize') ?? '25';
  if (!/^[1-9]\d{0,4}$/.test(page) || !/^[1-9]\d{0,2}$/.test(size) || Number(size) > 100) {
    fail(400, 'ACTIVATION_INVALID_INPUT', '分页参数无效。');
  }
  return { p_page: Number(page), p_size: Number(size), p_search: cleanText(url.searchParams.get('search') ?? '', 80) };
}

function validConfig(cfg) {
  if (typeof cfg?.enabled !== 'boolean' || typeof cfg.trialEnabled !== 'boolean'
      || !integer(cfg.trialDays, 1, 30) || !integer(cfg.offlineHours, 1, 24)
      || !integer(cfg.revision, 1, 2147483647) || !integer(cfg.serverTime, 1, Number.MAX_SAFE_INTEGER - DAY_MS)) {
    fail(503, 'ACTIVATION_UNAVAILABLE', '激活服务暂时不可用，请稍后重试。');
  }
  return cfg;
}

function adminConfig(cfg) {
  validConfig(cfg);
  return { enabled: cfg.enabled, trialEnabled: cfg.trialEnabled, trialDays: cfg.trialDays,
    offlineHours: cfg.offlineHours, revision: cfg.revision, updatedAt: cfg.updatedAt };
}

export function createActivationRoutes({ store, signer, allowedOrigins, abuse, bearerToken }) {
  const key = privateKey(signer);
  const rpc = (name, args = {}) => store.rpc(`nikon_activation_${name}`, args);

  function requireSigner() {
    if (!key) fail(503, 'ACTIVATION_NOT_CONFIGURED', '激活服务尚未配置签名，请联系管理员。');
  }

  function signed(payload) {
    requireSigner();
    const body = Buffer.from(JSON.stringify(payload), 'utf8').toString('base64url');
    return `${body}.${sign(null, Buffer.from(body, 'ascii'), key).toString('base64url')}`;
  }

  function policy(data) {
    const cfg = validConfig(data);
    return signed({ type: 'huevia.activation.policy', enabled: cfg.enabled, revision: cfg.revision,
      issuedAt: cfg.serverTime, expiresAt: cfg.serverTime + HOUR_MS * cfg.offlineHours });
  }

  async function attempts(scope, identity, maximum, seconds) {
    const ok = await rpc('attempt', { p_key: sha256(`activation:${scope}:${identity}`), p_limit: maximum, p_seconds: seconds });
    if (!ok) {
      const error = new ServiceError(429, 'ACTIVATION_THROTTLED', '操作较频繁，请稍后重试。');
      error.retryAfterSeconds = seconds;
      throw error;
    }
  }

  function result(row, session, installationId) {
    const cfg = validConfig(row?.config);
    if (row.accountId !== session.user.id) fail(503, 'ACTIVATION_UNAVAILABLE', '激活服务暂时不可用，请稍后重试。');
    const entitlement = row.entitlement ?? null;
    const sessionExpires = Date.parse(session.expiresAt);
    let grant = null;
    if (cfg.enabled && entitlement && ['trial', 'card'].includes(entitlement.kind)
        && (entitlement.expiresAt === null || integer(entitlement.expiresAt, 1, Number.MAX_SAFE_INTEGER))) {
      const expiresAt = Math.min(cfg.serverTime + HOUR_MS * cfg.offlineHours, sessionExpires, entitlement.expiresAt ?? Infinity);
      if (expiresAt > cfg.serverTime) grant = signed({ type: 'huevia.activation.grant', accountId: row.accountId,
        installationId, revision: cfg.revision, kind: entitlement.kind, issuedAt: cfg.serverTime, expiresAt });
    }
    return { policy: policy(cfg), grant, accountId: row.accountId, entitlement,
      trialAllowed: row.trialAllowed === true, trialUsed: row.trialUsed === true,
      trialIdentityVerified: row.trialIdentityVerified === true, trialDays: cfg.trialDays,
      trialEnabled: cfg.trialEnabled, history: Array.isArray(row.history) ? row.history : [],
      ...(typeof row.replayed === 'boolean' ? { replayed: row.replayed } : {}),
      ...(row.redemption ? { redemption: row.redemption } : {}) };
  }

  return {
    async publicRoute(req, res, { path, json, readJson }) {
      if (!path.startsWith('/activation/')) return false;
      const action = path.slice('/activation/'.length);
      if (!['policy', 'status', 'trial', 'preview', 'redeem'].includes(action)) {
        fail(404, 'ACTIVATION_ROUTE_NOT_FOUND', '激活操作不存在。');
      }
      const method = action === 'policy' ? 'GET' : 'POST';
      if (req.method !== method) {
        res.setHeader('Allow', method);
        fail(405, 'METHOD_NOT_ALLOWED', '此操作不受支持。');
      }
      if (req.headers.origin && !allowedOrigins.has(req.headers.origin)) {
        fail(403, 'ORIGIN_REJECTED', '请从 App 发起激活操作。');
      }
      requireSigner();
      const { sourceHash } = abuse.context(req);
      await attempts(`${action}:source`, sourceHash, action === 'policy' ? 600 : 120, 60);
      if (action === 'policy') {
        json(res, { policy: policy(await rpc('get_config')) });
        return true;
      }
      const bearer = bearerToken(req);
      const session = bearer ? await store.userSession(sha256(bearer)) : null;
      if (!UUID.test(session?.user?.id || '') || session.user.status !== 'active') {
        fail(401, 'USER_LOGIN_REQUIRED', '登录已失效，请重新登录。');
      }
      const body = await readJson(req, 2048);
      const { installationId } = body;
      if (typeof installationId !== 'string' || !INSTALLATION_ID.test(installationId)) {
        fail(400, 'ACTIVATION_INVALID_INSTALLATION', '请在当前安装的 Huevia 中重新打开激活页。');
      }
      const accountId = session.user.id;
      await attempts(`${action}:user`, accountId, action === 'status' ? 45 : 12, action === 'status' ? 60 : 300);
      if (action === 'status' || action === 'trial') {
        const row = await rpc(action === 'status' ? 'get_status' : 'trial', { p_user: accountId });
        json(res, result(row, session, installationId));
        return true;
      }
      const digest = codeDigest(body.code);
      if (action === 'preview') {
        if (!validConfig(await rpc('get_config')).enabled) fail(409, 'ACTIVATION_DISABLED', '当前未开启激活。');
        json(res, await rpc('preview', { p_user: accountId, p_digest: digest }));
        return true;
      }
      if (body.expectedAccountId !== accountId) {
        fail(409, 'ACTIVATION_ACCOUNT_CHANGED', '登录账号已变更，请重新核对卡密。');
      }
      json(res, result(await rpc('redeem', { p_user: accountId, p_digest: digest }), session, installationId));
      return true;
    },

    async adminRoute(req, res, { path, url, session, json, readJson }) {
      if (!path.startsWith('/api/activation/')) return false;
      const action = path.slice('/api/activation/'.length);
      const actor = session.username;
      if (action === 'config' && req.method === 'GET') {
        json(res, adminConfig(await rpc('get_config')));
        return true;
      }
      if (action === 'config' && req.method === 'PUT') {
        const { enabled, trialEnabled, trialDays, offlineHours, expectedRevision } = await readJson(req, 2048);
        if (typeof enabled !== 'boolean' || typeof trialEnabled !== 'boolean'
            || !integer(trialDays, 1, 30) || !integer(offlineHours, 1, 24) || !integer(expectedRevision, 1, 2147483647)) {
          fail(400, 'ACTIVATION_INVALID_INPUT', '请输入有效的试用与离线期限。');
        }
        if (enabled) requireSigner();
        json(res, adminConfig(await rpc('set_config', { p_enabled: enabled, p_trial_enabled: trialEnabled,
          p_trial_days: trialDays, p_offline_hours: offlineHours, p_expected_revision: expectedRevision, p_actor: actor })));
        return true;
      }
      if (action === 'issue' && req.method === 'POST') {
        const { quantity, durationDays, redeemBy, note = '' } = await readJson(req, 2048);
        const deadline = typeof redeemBy === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,3})?Z$/.test(redeemBy) ? Date.parse(redeemBy) : NaN;
        const serverTime = validConfig(await rpc('get_config')).serverTime;
        if (!integer(quantity, 1, 500) || (durationDays !== null && !integer(durationDays, 1, 3650))
            || !integer(deadline, serverTime + 1, serverTime + DAY_MS * 3653)) {
          fail(400, 'ACTIVATION_INVALID_ISSUE', '请检查卡密数量、开通时长和兑换截止时间。');
        }
        const batchId = randomUUID();
        const codes = Array.from({ length: quantity }, randomCode);
        await rpc('issue', { p_batch: batchId, p_codes: { items: codes.map(({ digest, hint }) => ({ digest, hint })) },
          p_duration: durationDays, p_redeem_by: new Date(deadline).toISOString(), p_note: cleanText(note, 160), p_actor: actor });
        json(res, { batchId, codes: codes.map(({ code }) => code) }, 201);
        return true;
      }
      if ((action === 'codes' || action === 'grants') && req.method === 'GET') {
        const params = pagination(url);
        if (action === 'grants') {
          const kind = url.searchParams.get('kind') ?? '';
          if (!['', 'trial', 'card'].includes(kind)) fail(400, 'ACTIVATION_INVALID_INPUT', '授权类型不正确。');
          params.p_kind = kind;
        }
        json(res, await rpc(`${action}_page`, params));
        return true;
      }
      if ((action === 'void' || action === 'revoke') && req.method === 'POST') {
        const { id, reason } = await readJson(req, 2048);
        if (typeof id !== 'string' || !UUID.test(id)) fail(400, 'ACTIVATION_INVALID_INPUT', '记录标识不正确。');
        json(res, await rpc(action, { p_id: id, p_reason: cleanText(reason, 160, true), p_actor: actor }));
        return true;
      }
      fail(404, 'ACTIVATION_ROUTE_NOT_FOUND', '激活管理操作不存在。');
    },
  };
}
