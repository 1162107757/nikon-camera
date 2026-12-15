import { randomBytes } from 'node:crypto';
import { sha256 } from './auth.mjs';
import { ServiceError } from './cloudbase.mjs';
import { cleanRecipeSample } from './validation.mjs';

const MAX_POST = 3 * 1024 * 1024;
const MAX_SAMPLE = 1024 * 1024;
const MAX_BASE64 = 4 * Math.ceil(MAX_SAMPLE / 3);
const MAX_SHARE_POST = MAX_BASE64 + 20 * 1024;
const KEY = /^[a-zA-Z0-9_-]{1,96}$/;
const SHARE = /^HV-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$/;
const UUID = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const SECRET = /sk-[\w-]{12,}|bearer\s+\S{8,}|hv-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}|(?:api[_ -]?key|access[_ -]?token|authorization)\s*["']?\s*[:=]\s*["']?\S{6,}/iu;
function fail(message = '配方内容无效，请检查名称、模式、分类和修图要求。') {
  throw new ServiceError(400, 'INVALID_AI_RECIPE', message);
}
function missing() { throw new ServiceError(404, 'AI_NOT_FOUND', '配方或样片不可用，请刷新后再试。'); }
function identifier(raw) {
  if (typeof raw !== 'string' || !KEY.test(raw) || SECRET.test(raw)) fail();
  return raw;
}
function integer(value, min = 0, max = 2147483646) {
  if (!Number.isSafeInteger(value) || value < min || value > max) fail();
  return value;
}
function plain(raw, max, optional = false) {
  if (typeof raw !== 'string' || /[\x00-\x08\x0b-\x1f\x7f-\x9f\ud800-\udfff]/u.test(raw)) fail();
  const value = raw.normalize('NFC').trim();
  if ((!optional && !value) || [...value].length > max || value.length > 500) fail();
  if (SECRET.test(value)) fail('配方中可能含有服务密钥，请移除后再试。');
  if (/<[^>]+>|(?:https?:\/\/|javascript:|data:|file:\/\/)/iu.test(value)) fail('请使用纯文字，不要填写链接、代码或服务地址。');
  return value;
}

// Construct new values from an allowlist. Never pass an application settings object, credentials,
// user identifiers, local image paths or arbitrary provider fields into storage or public responses.
function recipe(raw, kind) {
  if (!raw || typeof raw !== 'object' || !['color', 'image'].includes(raw.mode)) fail();
  const tags = raw.tags ?? [];
  if (!Array.isArray(tags) || tags.length > 3) fail('每份配方最多填写三个标签。');
  const value = {
    name: plain(raw.name, 24), mode: raw.mode, prompt: plain(raw.prompt, 500),
    style: integer(raw.style ?? 0, 0, 7),
    category: plain(raw.category ?? '', 24, kind === 'sync' || kind === 'share'),
    tags: [...new Set(tags.map(tag => plain(tag, 24)))]
  };
  if (kind === 'official') {
    value.recommended = raw.recommended === true;
    value.sortOrder = integer(raw.sortOrder ?? 0, -1000000, 1000000);
  } else {
    value.id = identifier(raw.id);
    if (['sync','submit'].includes(kind) && !value.id.startsWith('u')) fail();
    if (raw.originId) {
      value.originId = identifier(raw.originId);
      value.originVersion = integer(raw.originVersion, 1);
      value.originAuthor = plain(raw.originAuthor ?? '', 160, true);
    }
  }
  if (kind === 'official' || kind === 'submit') value.description = plain(raw.description ?? '', 500, true);
  return value;
}

function syncPayload(body) {
  if (!Array.isArray(body.items) || body.items.length > 512 || !body.favorites) fail('最多可同步 512 份个人配方。');
  const items = body.items.map(item => recipe(item, 'sync'));
  if (new Set(items.map(item => item.id)).size !== items.length) fail('配方标识重复，请重新同步。');
  const favorites = {};
  for (const mode of ['color', 'image']) {
    const ids = body.favorites[mode];
    if (!Array.isArray(ids) || ids.length > 1536) fail('请检查常用配方的内容和数量。');
    favorites[mode] = [...new Set(ids.map(identifier))];
  }
  return { items, favorites, expectedRevision: integer(body.expectedRevision) };
}

function decode(raw) {
  if (typeof raw !== 'string' || !raw.length || raw.length > MAX_BASE64) fail('请选择 1 MiB 以内的 JPEG 样片。');
  const bytes = Buffer.from(raw, 'base64');
  if (bytes.toString('base64') !== raw) fail('样片数据不完整，请重新选择。');
  return cleanRecipeSample(bytes);
}

function samplePath(digest) {
  if (typeof digest !== 'string' || !/^[a-f0-9]{64}$/.test(digest)) missing();
  return 'ai-recipes/' + digest + '.jpg';
}

function writeLandingPage(res, code, value, afterBase64) {
  const escape = text => String(text).replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
  const nonce = randomBytes(16).toString('base64');
  const html = '<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
    + '<meta name="robots" content="noindex,nofollow,noarchive"><title>Huevia · 分享的 AI 配方</title>'
    + '<style nonce="' + nonce + '">body{margin:0;background:#17221e;color:#f4f5f7;font:16px/1.6 system-ui,sans-serif}'
    + 'main{max-width:640px;margin:auto;padding:16px 22px 40px;overflow-wrap:anywhere}img{display:block;max-width:100%;max-height:65vh;margin:auto;border-radius:12px}'
    + 'strong{color:#ffe335;letter-spacing:.08em}hr{border:0;border-top:1px solid #43544d}</style>'
    + '<main><h1>' + escape(value.name) + '</h1><p>' + (value.mode === 'image' ? '生成新图' : '参数调色')
    + (value.category ? ' · ' + escape(value.category) : '') + '</p>'
    + (afterBase64 ? '<img alt="配方效果样例" src="data:image/jpeg;base64,' + afterBase64 + '">' : '')
    + '<p>' + escape(value.prompt) + '</p>'
    + (value.originAuthor ? '<p>原作 · ' + escape(value.originAuthor) + '</p>' : '')
    + '<hr><h2>在 Huevia 中领取</h2><p>复制配方码，打开「调节 → AI 修图 → 全部配方」，输入配方码。</p><strong>'
    + escape(code) + '</strong><p>持码人可以查看、保存和转发此配方。试用时使用自己的模型和额度。</p></main></html>';
  res.writeHead(200, {
    'Content-Type': 'text/html; charset=utf-8',
    'Content-Security-Policy': `default-src 'none'; img-src data:; style-src 'nonce-${nonce}'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'`
  });
  res.end(html);
}

export function createAiRecipeRoutes({ store, storage, prefix, publicBase, allowedOrigins, bearerToken, abuse }) {
  const base = '/ai-recipes';
  const rpc = (action, user = null, id = null, data = {}) => store.aiRecipes(action, user, id, data);
  const link = ({ code, name, expiresAt }) => ({ code, name, expiresAt, url: publicBase.origin + prefix + base + '/s/' + code });
  function view(item, admin = false) {
    const { before, after, consent, ...fields } = item;
    const root = (admin ? prefix + '/api' : publicBase.origin + prefix) + base + '/samples/' + item.id + '/' + item.version + '/';
    return { ...fields, ...(admin ? { consent: !!consent } : {}),
      beforeUrl: before ? root + 'before.jpg' : '', afterUrl: after ? root + 'after.jpg' : '' };
  }

  async function requireUser(req, route) {
    if (req.headers.origin && !allowedOrigins.has(req.headers.origin)) throw new ServiceError(403, 'ORIGIN_REJECTED', '请从 App 发起操作。');
    const token = bearerToken(req), session = token && await store.userSession(sha256(token));
    if (session?.user?.status !== 'active') throw new ServiceError(401, 'USER_LOGIN_REQUIRED', '请登录后使用此功能。');
    const upload = req.method === 'POST' && (route === '/submissions' || route === '/shares');
    if (upload && route === '/submissions') plain(session.user.nickname ?? '', 160, true);
    if (req.method !== 'GET') await abuse.protect(req, req.headers['x-installation-id'], upload ? 'community-upload' : 'community-write');
    return session.user.id;
  }

  async function samples(body, reserve) {
    if (!reserve) {
      if (body.beforeBase64 === undefined && body.afterBase64 === undefined) return {};
      if (body.beforeBase64 === '' && body.afterBase64 === '') return { before: null, after: null };
    }
    const first = decode(body.beforeBase64), second = decode(body.afterBase64);
    if (reserve) await reserve();
    const before = sha256(first), after = sha256(second);
    await storage.put(samplePath(before), first, 'image/jpeg');
    if (after !== before) await storage.put(samplePath(after), second, 'image/jpeg');
    return { before, after };
  }

  async function readSample(digest) {
    const data = await storage.get(samplePath(digest), MAX_SAMPLE);
    if (!Buffer.isBuffer(data) || data.length > MAX_SAMPLE || sha256(data) !== digest)
      throw new ServiceError(503, 'FILE_CHANGED', '样片校验失败。');
    return data;
  }

  async function sendSample(res, match, actor) {
    const [, id, version, side] = match;
    const { digest } = await rpc(actor ? 'adminSample' : 'sample', null, identifier(id),
      { version: integer(Number(version), 1), side, ...(actor ? { actor } : {}) });
    const data = await readSample(digest);
    res.writeHead(200, { 'Content-Type': 'image/jpeg', 'Content-Length': data.length, 'Cache-Control': 'no-store' });
    res.end(data);
  }

  const sampleUrl = /^\/samples\/([^/]+)\/([1-9]\d{0,9})\/(before|after)\.jpg$/;
  async function publicRoute(req, res, { path, url, readJson, json }) {
    if (!path.startsWith(base + '/')) return false;
    const route = path.slice(base.length), method = req.method;
    const send = result => { json(res, result); return true; };
    if (route === '/share-capabilities' && method === 'GET') return send({ sampleRequired: true });
    if (route === '/catalog' && method === 'GET') {
      const data = await rpc('catalog');
      return send({ categories: data.categories, items: data.items.map(row => view(row)) });
    }
    const image = route.match(sampleUrl);
    if (image && method === 'GET') { await sendSample(res, image); return true; }
    const share = route.match(/^\/(shares|s)\/([^/]+)$/);
    if (share && method === 'GET') {
      const code = share[2].toUpperCase();
      if (!SHARE.test(code)) missing();
      await abuse.protect(req, req.headers['x-installation-id'], 'community-write');
      res.setHeader('X-Robots-Tag', 'noindex, nofollow, noarchive');
      // Authorize every read, including the web preview. No reusable public image URL.
      const { recipe: { after, ...value } } = await rpc('receive', null, code);
      const afterBase64 = after === undefined ? undefined : (await readSample(after)).toString('base64');
      // A saved copy can later be submitted publicly. Never use the secret code as its identity.
      if (share[1] === 'shares') return send({ recipe: value, snapshotId: 'friend-' + sha256(JSON.stringify(value)), afterBase64 });
      writeLandingPage(res, code, value, afterBase64);
      return true;
    }
    const user = await requireUser(req, route);
    if (route === '/sync') {
      if (method === 'GET') return send(await rpc('sync', user));
      if (method === 'PUT') return send(await rpc('saveSync', user, null, syncPayload(await readJson(req, 2 * 1024 * 1024))));
      if (method === 'DELETE') {
        const expectedRevision = url.searchParams.has('expectedRevision')
          ? integer(Number(url.searchParams.get('expectedRevision'))) : integer((await readJson(req)).expectedRevision);
        return send(await rpc('clearSync', user, null, { expectedRevision }));
      }
    }
    if (route === '/shares') {
      if (method === 'GET') return send({ items: (await rpc('shares', user)).items.map(link) });
      if (method === 'POST') {
        const body = await readJson(req, MAX_SHARE_POST);
        if (body.consent !== true) fail('请确认有权与持码人分享配方和效果样片。');
        const value = recipe(body.recipe, 'share');
        const data = decode(body.afterBase64);
        const after = sha256(data);
        await storage.put(samplePath(after), data, 'image/jpeg');
        const code = 'HV-' + randomBytes(6).toString('hex').toUpperCase().match(/.{4}/g).join('-');
        const share = await rpc('share', user, code, { recipe: { ...value, after } });
        return send({ ...link(share), hasSample: true });
      }
    }
    if (share?.[1] === 'shares' && method === 'DELETE' && SHARE.test(share[2])) return send(await rpc('revoke', user, share[2]));
    if (route === '/submissions' && method === 'GET') return send(await rpc('submissions', user));
    if (route === '/submissions' && method === 'POST') {
      const body = await readJson(req, MAX_POST);
      if (body.consent !== true) fail('请确认有权公开配方和两张样片。');
      const id = body.submissionId ? identifier(body.submissionId) : null;
      const payload = { recipe: recipe(body.recipe, 'submit'), consent: true,
        ...(body.expectedRevision != null ? { expectedRevision: integer(body.expectedRevision, 1) } : {}) };
      const hashes = await samples(body, () => rpc('reserve', user, id, payload));
      const { before, after, ...result } = await rpc('submit', user, id, { ...payload, ...hashes });
      return send(result);
    }
    const submission = route.match(/^\/submissions\/([^/]+)$/);
    if (submission && method === 'DELETE') {
      const expectedRevision = url.searchParams.has('expectedRevision') ? integer(Number(url.searchParams.get('expectedRevision')), 1) : null;
      const { before, after, ...result } = await rpc('withdraw', user, identifier(submission[1]), { expectedRevision });
      return send(result);
    }
    const action = route.match(/^\/([^/]+)\/(report|favorite)$/);
    if (action && method === 'POST') {
      const body = await readJson(req);
      if (action[2] === 'favorite' && typeof body.favorite !== 'boolean') fail();
      return send(await rpc(action[2], user, identifier(action[1]),
        action[2] === 'report' ? { reason: plain(body.reason, 500) } : { favorite: body.favorite }));
    }
    missing();
  }

  // The parent handler has already checked admin cookie, mutation origin and CSRF token.
  async function adminRoute(req, res, { path, session, readJson, json }) {
    const root = '/api' + base;
    if (path !== root && !path.startsWith(root + '/')) return false;
    const route = path.slice(root.length), method = req.method, actor = session.username;
    const call = (action, id = null, payload = {}) => rpc('admin' + action, null, id, { ...payload, actor });
    const send = result => { json(res, result); return true; };
    const adminView = row => view(row, true);
    if (!route && method === 'GET') {
      const data = await call('List');
      return send({ ...data, items: data.items.map(adminView), submissions: data.submissions.map(adminView) });
    }
    const image = route.match(sampleUrl);
    if (image && method === 'GET') { await sendSample(res, image, actor); return true; }
    const resource = route.match(/^\/(items|submissions)\/([^/]+)\/([a-z]+)$/);
    if (resource) {
      const [, group, rawId, action] = resource;
      const id = identifier(rawId), source = group === 'items' ? 'official' : 'community';
      if (method === 'GET' && action === 'history') {
        const result = await call('History', id, { source });
        return send({ items: result.items.map(adminView) });
      }
      const operations = group === 'items' ? { publish: 'Publish', withdraw: 'Withdraw', rollback: 'Rollback' }
        : { approve: 'Approve', reject: 'Reject', withdraw: 'Withdraw' };
      if (method === 'POST' && Object.hasOwn(operations, action)) {
        const body = await readJson(req);
        const reason = plain(body.reason ?? '', 500, source === 'official' || action === 'approve');
        const payload = { source, reason, expectedRevision: integer(body.expectedRevision, 1) };
        if (action === 'rollback') payload.version = integer(body.version, 1);
        return send(adminView(await call(operations[action], id, payload)));
      }
    }
    const report = route.match(/^\/reports\/([^/]+)\/resolve$/);
    if (method === 'POST' && report && UUID.test(report[1])) {
      const body = await readJson(req);
      return send(await call('Resolve', report[1], { reason: plain(body.reason ?? '', 500, true) }));
    }
    if (method === 'POST' && ['/items', '/categories'].includes(route)) {
      const body = await readJson(req, route === '/items' ? MAX_POST : 4096);
      const id = body.id ? identifier(body.id) : null;
      const expectedRevision = id ? integer(body.expectedRevision, 1) : integer(body.expectedRevision ?? 0, 0, 0);
      if (route === '/categories') {
        if (typeof body.enabled !== 'boolean') fail();
        return send(await call('Category', id, { expectedRevision, name: plain(body.name, 24),
          sortOrder: integer(body.sortOrder ?? 0, -1000000, 1000000), enabled: body.enabled }));
      }
      const value = recipe(body, 'official');
      return send(adminView(await call('Save', id, { expectedRevision, recipe: value, ...await samples(body) })));
    }
    missing();
  }
  return { publicRoute, adminRoute };
}
