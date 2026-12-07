import { randomBytes } from 'node:crypto';
import { sha256 } from './auth.mjs';
import { ServiceError } from './cloudbase.mjs';

const noteAlphabet = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const notesPath = '/app/support/notes';
const diagnosticsLimit = 256 * 1024;
const schemaTrace = /^wall_ms=[0-9]+ mono_ms=[0-9]+ event=[A-Z][A-Z0-9_]*(?: [a-z_]+=(?:[A-Z_]+|[0-9]+|0x[0-9a-f]+))*$/;
const operationName = /^[a-z][a-zA-Z0-9]*(?:\.[a-zA-Z][a-zA-Z0-9]*){1,4}$/;

function fail(status, code, message) { throw new ServiceError(status, code, message); }
function object(value) { return value !== null && typeof value === 'object' && !Array.isArray(value); }
function smallInteger(value) { return Number.isSafeInteger(value) && value >= 0 && value <= 2147483647; }
function time(value) {
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?Z$/.test(value)) return undefined;
  const millis = Date.parse(value);
  return Number.isFinite(millis) ? new Date(millis).toISOString() : undefined;
}

// Accept the exported schema, then construct a fresh allowlisted report. Raw device paths,
// account/session identifiers, URLs, crash messages and arbitrary event payloads never reach storage.
export function feedbackDiagnostics(input) {
  if (input == null) return null;
  if (!object(input) || input.schema !== 1 || !object(input.application)
      || !['android', 'ios'].includes(input.application.platform)) {
    fail(400, 'INVALID_DIAGNOSTICS', '诊断格式不正确，请重新生成后提交。');
  }
  let bytes;
  try { bytes = Buffer.byteLength(JSON.stringify(input)); }
  catch { fail(400, 'INVALID_DIAGNOSTICS', '诊断报告结构过于复杂，请重新生成后提交。'); }
  if (bytes > diagnosticsLimit) {
    fail(413, 'DIAGNOSTICS_TOO_LARGE', '诊断报告超过 256 KiB，请缩小后再提交。');
  }
  const app = input.application;
  const report = { schema: 1, application: { platform: app.platform } };
  if (time(input.createdAt)) report.createdAt = time(input.createdAt);
  if (typeof app.version === 'string' && /^[0-9][A-Za-z0-9.+_-]{0,48}$/.test(app.version)) report.application.version = app.version;
  if (smallInteger(app.build)) report.application.build = app.build;
  for (const [section, fields, typeCheck] of [
    ['state', ['ready', 'signedIn', 'viewSettingsWarning', 'accountStorageWarning'], value => typeof value === 'boolean'],
    ['library', ['presets', 'photos', 'rawPhotos'], smallInteger],
    ['camera', ['available', 'connected'], value => typeof value === 'boolean'],
    ['camera', ['totalHandles', 'observedObjects'], smallInteger],
    ['appStability', ['available', 'processExitHistoryAvailable'], value => typeof value === 'boolean'],
    ['appStability', ['currentAppBuild'], smallInteger],
  ]) {
    for (const key of fields) {
      const value = input[section]?.[key];
      if (typeCheck(value)) (report[section] ??= {})[key] = value;
    }
  }
  if (['full', 'limited', 'none', 'unavailable'].includes(input.gallery?.access)) report.gallery = { access: input.gallery.access };
  if (Array.isArray(input.camera?.trace)) {
    (report.camera ??= {}).trace = input.camera.trace.filter(line =>
      typeof line === 'string' && line.length <= 512 && schemaTrace.test(line)).slice(-256);
  }
  if (Array.isArray(input.operations)) {
    report.operations = input.operations.filter(row => object(row) && typeof row.operation === 'string'
      && row.operation.length <= 64 && operationName.test(row.operation) && smallInteger(row.elapsedMs)
      && ['complete', 'error', 'failed', 'timeout', 'cancelled', 'source_timeout', 'platform_error'].includes(row.status))
      .slice(-128).map(row => ({ operation: row.operation, at: time(row.at), elapsedMs: row.elapsedMs, status: row.status }));
  }
  return report;
}

function feedbackText(value, limit, required, multiLine) {
  if (value == null && !required) return '';
  const invalidControl = multiLine ? /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/ : /[\x00-\x1f\x7f]/;
  if (typeof value !== 'string' || invalidControl.test(value) || [...value.trim()].length > limit || (required && !value.trim())) {
    fail(400, 'INVALID_FEEDBACK', required ? '请填写 1 至 2000 字的问题描述。' : '联系方式须为 120 字以内的单行文字。');
  }
  return value.trim();
}

function pageQuery(url) {
  const page = url.searchParams.get('page') ?? '1', pageSize = url.searchParams.get('pageSize') ?? '25';
  if (!/^[1-9]\d{0,4}$/.test(page) || !/^[1-9]\d{0,2}$/.test(pageSize) || Number(pageSize) > 100) {
    fail(400, 'INVALID_PAGE', '分页参数无效。');
  }
  return { page: Number(page), pageSize: Number(pageSize) };
}

export function createSupportInbox({ store, abuse, bearerToken, allowedOrigins }) {
  async function sender(req, scope) {
    if (req.headers.origin && !allowedOrigins.has(req.headers.origin)) fail(403, 'ORIGIN_REJECTED', '请从 App 提交。');
    const { sourceHash } = abuse.context(req);
    if (!await store.rpc('nikon_support_write_allowed', { p_scope: scope, p_source_hash: sourceHash })) {
      fail(429, 'SUPPORT_TOO_FREQUENT', '提交较频繁，请稍后再试。');
    }
    if (req.headers.authorization === undefined) return { userId: null, sourceHash };
    const token = bearerToken(req);
    const session = token ? await store.userSession(sha256(token)) : null;
    if (!session?.user?.id || session.user.status !== 'active') fail(401, 'USER_LOGIN_REQUIRED', '登录已失效，请重新登录。');
    return { userId: session.user.id, sourceHash };
  }

  return {
    async publicRoute(req, res, { path, json, readJson }) {
      if (req.method !== 'POST' || (path !== notesPath && path !== '/app/feedback')) return false;
      if (path === notesPath) {
        const { requestId, channel } = await readJson(req, 1024);
        if (typeof requestId !== 'string' || !uuid.test(requestId) || !['wechat', 'alipay'].includes(channel)) {
          fail(400, 'INVALID_SUPPORT_NOTE', '请选择收款方式并重新生成付款备注。');
        }
        const { userId } = await sender(req, 'note');
        const requestKey = sha256([userId || 'anonymous', channel, requestId.toLowerCase()].join(':'));
        for (let attempt = 0; attempt < 3; attempt++) {
          const note = 'HV-' + Array.from(randomBytes(12), byte => noteAlphabet[byte & 31]).join('');
          const row = await store.rpc('nikon_support_issue_note', { p_request_key: requestKey, p_channel: channel, p_user_id: userId, p_note: note });
          if (row) { json(res, row); return true; }
        }
        fail(503, 'NOTE_UNAVAILABLE', '付款备注暂时无法生成，请重试。');
      }
      const body = await readJson(req, diagnosticsLimit + 32 * 1024);
      const message = feedbackText(body.message, 2000, true, true);
      const contact = feedbackText(body.contact, 120, false, false);
      const diagnostics = feedbackDiagnostics(body.diagnostics);
      if (body.requestId != null && (typeof body.requestId !== 'string' || !uuid.test(body.requestId))) {
        fail(400, 'INVALID_FEEDBACK_REQUEST_ID', '反馈请求标识无效，请重新提交。');
      }
      const { userId, sourceHash } = await sender(req, 'feedback');
      const requestKey = body.requestId == null ? null
        : sha256([userId || sourceHash, body.requestId.toLowerCase()].join(':'));
      const receipt = await store.rpc('nikon_submit_app_feedback', {
        p_request_key: requestKey, p_user_id: userId, p_message: message, p_contact: contact, p_diagnostics: diagnostics,
      });
      json(res, receipt, 201);
      return true;
    },
    async adminRoute(req, res, { path, url, json }) {
      if (req.method !== 'GET') return false;
      if (path === '/api/support/notes' || path === '/api/feedback') {
        const { page, pageSize } = pageQuery(url);
        const params = new URLSearchParams({ order: 'created_at.desc', limit: String(pageSize + 1), offset: String((page - 1) * pageSize) });
        let table;
        if (path === '/api/support/notes') {
          table = 'nikon_support_notes';
          params.set('select', 'note,channel,userId:user_id,createdAt:created_at');
          params.set('order', 'created_at.desc,note.desc');
          const q = (url.searchParams.get('q') || '').trim().toUpperCase();
          if (q && !/^HV-[2-9A-HJ-NP-Z]{12}$/.test(q)) { json(res, { items: [], page, pageSize, hasMore: false }); return true; }
          if (q) params.set('note', 'eq.' + q);
        } else {
          table = 'nikon_app_feedback';
          params.set('select', 'id,message,contact,userId:user_id,createdAt:created_at,hasDiagnostics:has_diagnostics');
          params.set('order', 'created_at.desc,id.desc');
        }
        const rows = await store.rest(table + '?' + params);
        json(res, { items: rows.slice(0, pageSize), page, pageSize, hasMore: rows.length > pageSize });
        return true;
      }
      const attachment = /^\/api\/feedback\/([^/]+)\/diagnostics$/.exec(path);
      if (!attachment) return false;
      const id = attachment[1];
      if (!uuid.test(id)) fail(404, 'DIAGNOSTICS_NOT_FOUND', '这条反馈没有诊断附件。');
      const [row] = await store.rest('nikon_app_feedback?select=diagnostics&id=eq.' + id + '&limit=1');
      if (!row?.diagnostics) fail(404, 'DIAGNOSTICS_NOT_FOUND', '这条反馈没有诊断附件。');
      res.setHeader('Content-Disposition', 'attachment; filename="huevia-feedback-' + id + '.json"');
      json(res, row.diagnostics);
      return true;
    },
  };
}
