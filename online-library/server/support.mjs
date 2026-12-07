import { sha256 } from './auth.mjs';
import { ServiceError } from './cloudbase.mjs';
import { validatePreview } from './validation.mjs';

const channelNames = { wechat: '微信', alipay: '支付宝' };
const channelIds = Object.keys(channelNames);
const defaultDescription = '欢迎自愿支持后续开发与维护。';
const maxImageBytes = 512 * 1024;
const maxEncodedImage = Math.ceil(maxImageBytes / 3) * 4;
const maxRequestBytes = 2 * maxEncodedImage + 8192;

function invalid(message) {
  throw new ServiceError(400, 'INVALID_SUPPORT_CONFIG', message);
}

function conflict() {
  throw new ServiceError(409, 'SUPPORT_REVISION_CONFLICT', '支持开发配置已修改，请重新加载后再保存。');
}

function cleanText(value, limit, label) {
  if (typeof value !== 'string' || /[\x00-\x1f\x7f]/u.test(value) || [...value.trim()].length > limit) {
    invalid(`${label}最多 ${limit} 字，请使用单行文字。`);
  }
  return value.trim();
}

function imageRecord(value, label) {
  if (typeof value !== 'string' || !value || value.length > maxEncodedImage) {
    invalid(`${label}二维码须为不超过 512 KiB 的 PNG 或 JPEG 图片。`);
  }
  const data = Buffer.from(value, 'base64');
  if (!data.length || data.length > maxImageBytes || data.toString('base64') !== value) {
    invalid(`${label}二维码图片不完整或超过 512 KiB。`);
  }
  let image;
  try { image = validatePreview(data); } catch { invalid(`${label}二维码须为有效的 PNG 或 JPEG 图片。`); }
  if (!['image/png', 'image/jpeg'].includes(image.mimeType)) invalid(`${label}二维码仅支持 PNG 和 JPEG。`);
  return { base64: value, mimeType: image.mimeType, sha256: image.sha256 };
}

function draftFrom(body, previous) {
  if (typeof body.enabled !== 'boolean' || typeof body.publish !== 'boolean' || !body.channels || typeof body.channels !== 'object') {
    invalid('展示设置不完整。');
  }
  if (!Number.isInteger(body.promptPercent) || body.promptPercent < 0 || body.promptPercent > 100) {
    invalid('启动提醒概率须为 0 到 100 的整数。');
  }
  const channels = {};
  for (const id of channelIds) {
    const entry = body.channels[id];
    if (typeof entry?.enabled !== 'boolean') invalid(`请选择是否启用${channelNames[id]}。`);
    const payee = cleanText(entry.payee, 40, `${channelNames[id]}收款方`);
    const image = entry.image === undefined ? previous.channels?.[id]?.image || null : imageRecord(entry.image, channelNames[id]);
    if (body.publish && body.enabled && entry.enabled && (!image || !payee)) {
      invalid(`发布前请为${channelNames[id]}上传二维码并填写收款方。`);
    }
    channels[id] = { enabled: entry.enabled, payee, image };
  }
  if (body.publish && body.enabled && !channelIds.some(id => channels[id].enabled)) invalid('请至少启用一种收款方式。');
  return { enabled: body.enabled, description: cleanText(body.description, 100, '页面说明') || defaultDescription, promptPercent: body.promptPercent, channels };
}

function adminView(row) {
  const draft = row.draft;
  return {
    revision: row.revision,
    publishedRevision: row.published_revision,
    publishedEnabled: row.public_config.enabled === true,
    enabled: draft.enabled === true,
    description: draft.description ?? defaultDescription,
    promptPercent: draft.promptPercent ?? 10,
    channels: Object.fromEntries(channelIds.map(id => {
      const entry = draft.channels?.[id];
      return [id, { enabled: entry?.enabled === true, payee: entry?.payee ?? '', imageHash: entry?.image?.sha256 ?? '' }];
    })),
  };
}

function sendImage(res, image, expected) {
  if (!image || image.sha256 !== expected) throw new ServiceError(404, 'SUPPORT_IMAGE_NOT_FOUND', '二维码暂无可用图片。');
  const data = Buffer.from(image.base64, 'base64');
  if (!['image/png', 'image/jpeg'].includes(image.mimeType) || !data.length || data.length > maxImageBytes || sha256(data) !== expected) {
    throw new ServiceError(503, 'SUPPORT_IMAGE_UNAVAILABLE', '二维码暂不可用，请稍后重试。');
  }
  res.writeHead(200, { 'Content-Type': image.mimeType, 'Content-Length': data.length, 'Content-Security-Policy': "default-src 'none'; sandbox" });
  res.end(data);
}

export function createSupportRoutes({ store, basePath }) {
  const prefix = basePath.replace(/\/$/, '');
  return {
    async publicRoute(req, res, { path, json }) {
      if (req.method !== 'GET') return false;
      if (path === '/app/support') {
        const { public_config: config } = await store.supportSettings('public_config');
        const channels = config.enabled ? channelIds.flatMap(id => {
          const entry = config.channels?.[id];
          return entry?.enabled && entry.image && entry.payee ? [{ id, payee: entry.payee, imageUrl: `${prefix}/app/support/qr/${id}/${entry.image.sha256}` }] : [];
        }) : [];
        json(res, { enabled: channels.length > 0, description: config.description ?? defaultDescription,
          promptProbability: channels.length ? config.promptPercent / 100 : 0, channels });
        return true;
      }
      const qr = path.match(/^\/app\/support\/qr\/(wechat|alipay)\/([a-f0-9]{64})$/u);
      if (!qr) return false;
      const { published } = await store.supportSettings('published');
      const entry = published.channels?.[qr[1]];
      sendImage(res, published.enabled && entry?.enabled ? entry.image : null, qr[2]);
      return true;
    },
    async adminRoute(req, res, { path, session, json, readJson }) {
      if (path === '/api/support') {
        if (req.method === 'GET') { json(res, adminView(await store.supportSettings())); return true; }
        if (req.method !== 'PUT') return false;
        const body = await readJson(req, maxRequestBytes);
        const row = await store.supportSettings();
        if (row.revision !== body.revision) conflict();
        const draft = draftFrom(body, row.draft);
        const revision = row.revision + 1;
        const saved = await store.saveSupportSettings(row.revision, {
          revision, draft, updated_by: session.username, updated_at: new Date().toISOString(),
          ...(body.publish ? { published: draft, published_revision: revision } : {}),
        });
        if (!saved) conflict();
        json(res, adminView(saved));
        return true;
      }
      const qr = path.match(/^\/api\/support\/qr\/(wechat|alipay)\/([a-f0-9]{64})$/u);
      if (req.method !== 'GET' || !qr) return false;
      const { draft } = await store.supportSettings('draft');
      sendImage(res, draft.channels?.[qr[1]]?.image, qr[2]);
      return true;
    },
  };
}
