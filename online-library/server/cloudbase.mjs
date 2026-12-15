export class ServiceError extends Error {
  constructor(status, code, message) { super(message); this.status = status; this.code = code; }
}

const databaseErrors = {
  AI_REVISION_CONFLICT: [409, 'AI_REVISION_CONFLICT', '配方或分类已经更新，请刷新后重新核对。'],
  AI_SYNC_CONFLICT: [409, 'AI_SYNC_CONFLICT', '云端配方已更改，请重新同步并确认要保留的版本。'],
  AI_SHARE_EXPIRED: [404, 'AI_SHARE_EXPIRED', '分享已过期、已撤销或配方码无效，请联系分享人。'],
  AI_SHARE_LIMIT: [429, 'AI_SHARE_LIMIT', '有效分享已达 100 份，请先撤销部分分享。'],
  AI_NOT_FOUND: [404, 'AI_NOT_FOUND', '配方或样片不可用，请刷新后再试。'],
  AI_CATEGORY_CONFLICT: [409, 'AI_CATEGORY_CONFLICT', '已存在同名分类，请修改名称。'],
  AI_CATEGORY_IN_USE: [409, 'AI_CATEGORY_IN_USE', '请先迁移或下架此分类下的作品，并处理待审核投稿。'],
  AI_CATEGORY_MISSING: [400, 'AI_CATEGORY_MISSING', '分类已更改或停用，请刷新后重新选择。'],
  AI_CATALOG_FULL: [409, 'AI_CATALOG_FULL', 'AI 配方目录已达到客户端容量限制，请缩短介绍或先下架部分内容。'],
  AI_MODE_CHANGED: [409, 'AI_MODE_CHANGED', '不能更改已发布配方的修图模式，请另存新配方。'],
  INVALID_AI_RECIPE: [400, 'INVALID_AI_RECIPE', '请检查配方、样片及公开授权。'],
  ACTIVATION_CONFIG_CONFLICT: [409, 'ACTIVATION_CONFIG_CONFLICT', '激活设置已更新，请刷新后再保存。'],
  ACTIVATION_INVALID_ISSUE: [400, 'ACTIVATION_INVALID_ISSUE', '请检查卡密数量、开通时长和兑换截止时间。'],
  ACTIVATION_DISABLED: [409, 'ACTIVATION_DISABLED', '当前未开启激活。'],
  ACTIVATION_TRIAL_DISABLED: [409, 'ACTIVATION_TRIAL_DISABLED', '当前未开放试用领取。'],
  ACTIVATION_TRIAL_IDENTITY_REQUIRED: [403, 'ACTIVATION_TRIAL_IDENTITY_REQUIRED', '请使用已验证的 QQ 账号领取试用。'],
  ACTIVATION_TRIAL_USED: [409, 'ACTIVATION_TRIAL_USED', '该身份已领取过试用。'],
  ACTIVATION_ALREADY_ACTIVE: [409, 'ACTIVATION_ALREADY_ACTIVE', '当前账号已有有效权益，可直接使用。'],
  ACTIVATION_ALREADY_PERMANENT: [409, 'ACTIVATION_ALREADY_PERMANENT', '当前账号已拥有长期权益，此卡密尚未核销。'],
  ACTIVATION_CODE_INVALID: [404, 'ACTIVATION_CODE_INVALID', '该卡密无效或已作废，请向管理员核对。'],
  ACTIVATION_CODE_USED: [409, 'ACTIVATION_CODE_USED', '该卡密已兑换。'],
  ACTIVATION_CODE_EXPIRED: [409, 'ACTIVATION_CODE_EXPIRED', '该卡密已过兑换截止时间。'],
  ACTIVATION_RECORD_NOT_FOUND: [404, 'ACTIVATION_RECORD_NOT_FOUND', '找不到对应的卡密或授权记录。'],
  SUPPORT_CHANNEL_UNAVAILABLE: [409, 'SUPPORT_CHANNEL_UNAVAILABLE', '该收款方式暂不可用，请重新打开支持开发页面。'],
  FEEDBACK_REQUEST_CONFLICT: [409, 'FEEDBACK_REQUEST_CONFLICT', '这次反馈的内容已修改，请作为新的反馈提交。'],
  LOGIN_FAILED: [401, 'LOGIN_FAILED', '账号或密码不正确。'],
  LOGIN_REQUIRED: [401, 'LOGIN_REQUIRED', '登录已失效，请重新登录。'],
  PASSWORD_CONFLICT: [409, 'PASSWORD_CONFLICT', '密码已被修改，请重新登录后再试。'],
  NOT_FOUND: [404, 'NOT_FOUND', '这份预设不存在，请刷新列表。'],
  REVISION_CONFLICT: [409, 'REVISION_CONFLICT', '预设已被更新，请刷新后再保存。'],
  CATALOG_FULL: [409, 'CATALOG_FULL', '在线库最多上架 1024 份预设，请先下架部分内容。'],
  CATALOG_TOO_LARGE: [409, 'CATALOG_TOO_LARGE', '在线目录超过容量限制，请缩短简介或减少上架数量。'],
  INVALID_FILE: [400, 'INVALID_FILE', '请先上传有效的 NCP 或 NP3 文件。'],
  INVALID_PREVIEW: [400, 'INVALID_PREVIEW', '效果图未上传完成，请重新上传。'],
  INVALID_PRESET: [400, 'INVALID_PRESET', '预设信息不完整。'],
  PERSONAL_LIBRARY_FULL: [409, 'PERSONAL_LIBRARY_FULL', '个人云端预设空间已达上限，请联系管理员。'],
  USER_NOT_FOUND: [404, 'USER_NOT_FOUND', '这位用户不存在，请刷新列表。'],
  USER_CONFLICT: [409, 'USER_CONFLICT', '用户信息已更新，请刷新后再操作。'],
  USER_DISABLED: [403, 'USER_DISABLED', '账号已被停用，请联系管理员。'],
  INVALID_USER_QUERY: [400, 'INVALID_USER_QUERY', '用户查询条件不正确。'],
  INVALID_USER_STATUS: [400, 'INVALID_USER_STATUS', '请选择正常或已停用状态。'],
  USERNAME_TAKEN: [409, 'USERNAME_TAKEN', '这个用户名已被使用，请换一个。'],
  INVALID_PASSWORD_ACCOUNT: [400, 'INVALID_PASSWORD_ACCOUNT', '账号信息不完整，请检查后重试。'],
  USER_LOGIN_FAILED: [401, 'USER_LOGIN_FAILED', '用户名或密码不正确。'],
  INVALID_QQ_IDENTITY: [400, 'INVALID_QQ_IDENTITY', 'QQ 登录信息不完整，请重新授权。']
};
Object.assign(databaseErrors, {
  INVALID_AVATAR: [400, 'INVALID_AVATAR', '头像图片不完整，请重新选择。'],
  AVATAR_RESERVATION_EXPIRED: [409, 'AVATAR_RESERVATION_EXPIRED', '头像上传已过期，请重新选择。'],
  AVATAR_NOT_FOUND: [404, 'AVATAR_NOT_FOUND', '头像不存在。']
});
Object.assign(databaseErrors, {
  USER_LOGIN_REQUIRED: [401, 'USER_LOGIN_REQUIRED', '请先登录。'],
  USER_MUTED: [403, 'USER_MUTED', '账号处于禁言期间。'],
  SUBMISSION_BLOCKED: [403, 'SUBMISSION_BLOCKED', '账号处于禁止投稿期间。'],
  IDEMPOTENCY_REQUIRED: [400, 'IDEMPOTENCY_REQUIRED', '缺少请求标识。'],
  IDEMPOTENCY_CONFLICT: [409, 'IDEMPOTENCY_CONFLICT', '请求标识已用于其他内容，请重新操作。'],
  INVALID_COMMUNITY: [400, 'INVALID_COMMUNITY', '社区请求参数无效。'],
  INVALID_CHALLENGE: [400, 'INVALID_CHALLENGE', '验证请求无效。'],
  INVALID_TEXT: [400, 'INVALID_TEXT', '评论内容须为 1 至 500 字。'],
  COMMENT_UNAVAILABLE: [404, 'COMMENT_UNAVAILABLE', '评论不存在或暂时不可回复。'],
  COMMENT_QUOTA: [429, 'COMMENT_QUOTA', '今日评论次数已用完，请明天再来。'],
  COMMENT_TOO_FAST: [429, 'COMMENT_TOO_FAST', '评论过于频繁，请稍后重试。'],
  SUBMISSION_QUOTA: [429, 'SUBMISSION_QUOTA', '今日投稿次数已用完，请明天再来。'],
  UPLOAD_QUOTA: [429, 'UPLOAD_QUOTA', '今日上传次数已用完，请明天再来。'],
  PENDING_QUOTA: [409, 'PENDING_QUOTA', '待审核投稿已达到上限。'],
  DRAFT_QUOTA: [409, 'DRAFT_QUOTA', '未发布草稿已达到上限，请先处理现有投稿。'],
  DUPLICATE_SUBMISSION: [409, 'DUPLICATE_SUBMISSION', '你已投稿相同的预设文件，请编辑原投稿。'],
  REPORT_QUOTA: [429, 'REPORT_QUOTA', '今日举报次数已用完。'],
  ALREADY_PENDING: [409, 'ALREADY_PENDING', '这份投稿正在审核中。'],
  NOT_PENDING: [409, 'NOT_PENDING', '投稿已被处理，请刷新列表。']
});

export class CloudBaseStore {
  constructor({ environmentId, serviceKey, apiOrigin, fetchImpl = fetch }) {
    this.environmentId = environmentId;
    this.serviceKey = serviceKey;
    this.origin = apiOrigin || `https://${environmentId}.api.tcloudbasegateway.com`;
    this.fetch = fetchImpl;
  }
  get configured() { return Boolean(this.serviceKey && this.environmentId); }

  async request(path, { method = 'GET', body, headers = {}, raw = false } = {}) {
    if (!this.configured) throw new ServiceError(503, 'NOT_CONFIGURED', '后台尚未完成云端配置，请联系管理员。');
    let response;
    try {
      response = await this.fetch(new URL(path, this.origin), {
        method,
        headers: { Authorization: `Bearer ${this.serviceKey}`, ...(raw ? {} : { 'Content-Type': 'application/json' }), ...headers },
        body: body === undefined ? undefined : (raw ? body : JSON.stringify(body)),
        signal: AbortSignal.timeout(25000), redirect: 'error'
      });
    } catch { throw new ServiceError(503, 'CLOUD_UNAVAILABLE', '云端暂时无法连接，请稍后重试。'); }
    let result;
    try { result = await response.json(); } catch { result = null; }
    if (!response.ok) {
      const known = databaseErrors[result?.message];
      if (known) throw new ServiceError(...known);
      // Never surface provider errors or credentials in browser responses/logs.
      throw new ServiceError(503, 'CLOUD_REQUEST_FAILED', '云端请求未完成，请稍后重试。');
    }
    return result;
  }
  rest(path, options) { return this.request(`/v1/rdb/rest/${path}`, options); }
  rpc(name, body) { return this.rest(`rpc/${name}`, { method: 'POST', body }); }
  async supportSettings(fields = '*') {
    const rows = await this.rest(`nikon_support_settings?singleton=eq.true&select=${fields}`);
    if (!rows[0]) throw new ServiceError(503, 'SUPPORT_NOT_CONFIGURED', '支持开发设置尚未初始化。');
    return rows[0];
  }
  async saveSupportSettings(revision, values) {
    const rows = await this.rest(`nikon_support_settings?singleton=eq.true&revision=eq.${revision}`, {
      method: 'PATCH', body: values, headers: { Prefer: 'return=representation' },
    });
    return rows[0] ?? null;
  }
  async findAdmin(username) {
    const rows = await this.rest(`nikon_admins?username=eq.${encodeURIComponent(username)}&select=username,password_hash,disabled&limit=1`);
    return rows[0] || null;
  }
  loginAllowed(username) { return this.rpc('nikon_login_allowed', { p_key: username }); }
  async clearAttempts(username) { await this.rest(`nikon_login_attempts?attempt_key=eq.${encodeURIComponent(username)}`, { method: 'DELETE' }); }
  async createSession(session) {
    await this.rest('nikon_sessions', { method: 'POST', body: session });
    await this.rest(`nikon_sessions?expires_at=lt.${encodeURIComponent(new Date().toISOString())}`, { method: 'DELETE' });
  }
  signInAdmin(session, verifiedHash) {
    return this.rpc('nikon_sign_in_admin', { p_username: session.username, p_verified_hash: verifiedHash,
      p_token_hash: session.token_hash, p_csrf_token: session.csrf_token, p_expires_at: session.expires_at });
  }
  changeAdminPassword(username, sessionHash, verifiedHash, passwordHash) {
    return this.rpc('nikon_change_admin_password', { p_username: username, p_session_hash: sessionHash,
      p_verified_hash: verifiedHash, p_password_hash: passwordHash });
  }
  async session(tokenHash) {
    const rows = await this.rest(`nikon_sessions?token_hash=eq.${tokenHash}&expires_at=gt.${encodeURIComponent(new Date().toISOString())}&select=username,csrf_token,expires_at,nikon_admins!inner(disabled)&limit=1`);
    const row = rows[0];
    return row && !row.nikon_admins?.disabled ? row : null;
  }
  async deleteSession(hash) { await this.rest(`nikon_sessions?token_hash=eq.${hash}`, { method: 'DELETE' }); }
  users({ q, status, page, pageSize }) {
    return this.rpc('nikon_users_page', { p_q: q, p_status: status, p_page: page, p_page_size: pageSize });
  }
  user(id) { return this.rpc('nikon_user_detail', { p_id: id }); }
  setUserStatus(id, status, expectedUpdatedAt) {
    return this.rpc('nikon_set_user_status', { p_id: id, p_status: status, p_expected_updated_at: expectedUpdatedAt });
  }
  signInQq(identity, tokenHash, expiresAt) {
    return this.rpc('nikon_sign_in_qq', { p_app_id: identity.appId, p_openid: identity.openid,
      p_nickname: identity.nickname, p_avatar_url: identity.avatarUrl, p_token_hash: tokenHash, p_expires_at: expiresAt });
  }
  async qqIdentityExists(identity) {
    const rows = await this.rest(`nikon_user_identities?provider=eq.qq&app_id=eq.${encodeURIComponent(identity.appId)}&provider_subject=eq.${encodeURIComponent(identity.openid.toUpperCase())}&select=user_id&limit=1`);
    return rows.length > 0;
  }
  community(action, userId = null, id = null, body = {}) {
    return this.rpc('nikon_community', { p_action: action, p_user_id: userId, p_id: id, p_body: body });
  }
  personal(action,userId,hash=null,body={}) { return this.rpc('nikon_personal_library',{p_action:action,p_user_id:userId,p_hash:hash,p_body:body}); }
  abuseAllowed(scope, sourceHash, installationHash) {
    return this.rpc('nikon_abuse_allowed', { p_scope: scope, p_source_hash: sourceHash, p_installation_hash: installationHash });
  }
  issueChallenge({ id, answerHash, sourceHash, installationHash, expiresAt }) {
    return this.rpc('nikon_issue_challenge', { p_id: id, p_answer_hash: answerHash, p_source_hash: sourceHash, p_installation_hash: installationHash, p_expires_at: expiresAt });
  }
  consumeChallenge({ id, answerHash, sourceHash, installationHash, purpose }) {
    return this.rpc('nikon_consume_challenge', { p_id: id, p_answer_hash: answerHash, p_source_hash: sourceHash, p_installation_hash: installationHash, p_purpose: purpose });
  }
  userSession(hash) { return this.rpc('nikon_user_session', { p_token_hash: hash }); }
  aiRecipes(action, userId, id, body) {
    return this.rpc('nikon_ai_recipes', { p_action: action, p_user_id: userId, p_id: id, p_body: body });
  }
  reserveAvatar(userId, id, expectedUpdatedAt, { sourceHash, installationHash }) {
    return this.rpc('nikon_avatar_reserve', { p_user_id: userId, p_id: id, p_expected_updated_at: expectedUpdatedAt,
      p_source_hash: sourceHash, p_installation_hash: installationHash });
  }
  setAvatar(userId, id, expectedUpdatedAt, avatar) {
    return this.rpc('nikon_avatar_set', { p_user_id: userId, p_id: id, p_expected_updated_at: expectedUpdatedAt, p_avatar: avatar });
  }
  resetAvatar(userId, expectedUpdatedAt) {
    return this.rpc('nikon_avatar_reset', { p_user_id: userId, p_expected_updated_at: expectedUpdatedAt });
  }
  avatarAsset(id) { return this.rpc('nikon_avatar_asset', { p_id: id }); }
  passwordAuthAllowed(key, registration) {
    return this.rpc('nikon_password_auth_allowed', { p_key: key, p_registration: registration });
  }
  async clearPasswordAttempts(key) {
    await this.rest(`nikon_login_attempts?attempt_key=eq.${encodeURIComponent('password-login:' + key)}`, { method: 'DELETE' });
  }
  async passwordCredential(username) {
    const rows = await this.rest(`nikon_password_credentials?username=eq.${encodeURIComponent(username)}&select=username,user_id,password_hash&limit=1`);
    return rows[0] || null;
  }
  registerPassword(username, passwordHash, tokenHash, expiresAt) {
    return this.rpc('nikon_register_password', { p_username: username, p_password_hash: passwordHash,
      p_token_hash: tokenHash, p_expires_at: expiresAt });
  }
  signInPassword(username, verifiedHash, tokenHash, expiresAt) {
    return this.rpc('nikon_sign_in_password', { p_username: username, p_verified_hash: verifiedHash,
      p_token_hash: tokenHash, p_expires_at: expiresAt });
  }
  async deleteUserSession(hash) { await this.rest(`nikon_user_sessions?token_hash=eq.${hash}`, { method: 'DELETE' }); }
  async presets() {
    const rows = await this.#presetRows('*', false, 5001);
    if (rows.length > 5000) throw new ServiceError(503, 'CLOUD_REQUEST_FAILED', '后台预设数量超过管理上限，请联系管理员。');
    if (rows.some(row => typeof row.updated_at !== 'string' || !Number.isFinite(Date.parse(row.updated_at))))
      throw new ServiceError(503, 'CLOUD_REQUEST_FAILED', '预设列表读取未完成，请稍后重试。');
    return rows.sort((left, right) => Date.parse(right.updated_at) - Date.parse(left.updated_at) || left.id.localeCompare(right.id));
  }
  catalogRows() { return this.#presetRows('id,status,published', true, 1025); }
  async #presetRows(select, publishedOnly, maximum) {
    const rows = [];
    let after = '';
    // Both callers keep one overflow row. Continue after a short page because
    // the provider may impose a lower per-request row cap.
    while (rows.length < maximum) {
      const limit = Math.min(512, maximum - rows.length);
      const page = await this.rest(`nikon_presets?select=${select}&order=id.asc&limit=${limit}`
        + (publishedOnly ? '&status=eq.published' : '')
        + (after ? `&id=gt.${after}` : ''));
      if (!Array.isArray(page) || page.length > limit) throw new ServiceError(503, 'CLOUD_REQUEST_FAILED', '在线目录读取未完成，请稍后重试。');
      if (!page.length) break;
      for (const row of page) {
        if (!row || typeof row.id !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(row.id)
          || row.id <= after || (publishedOnly && row.status !== 'published')) throw new ServiceError(503, 'CLOUD_REQUEST_FAILED', '在线目录读取未完成，请稍后重试。');
        rows.push(row); after = row.id;
      }
    }
    return rows;
  }
  async preset(id) {
    const rows = await this.rest(`nikon_presets?id=eq.${id}&select=*&limit=1`);
    if (!rows[0]) throw new ServiceError(404, 'NOT_FOUND', '这份预设不存在，请刷新列表。');
    return rows[0];
  }
  async asset(id) {
    if (!/^(ncp|preview)-[a-f0-9]{64}$/.test(id || '')) throw new ServiceError(400, 'INVALID_ASSET', '请先完成文件上传。');
    const rows = await this.rest(`nikon_assets?id=eq.${id}&select=payload&limit=1`);
    return rows[0]?.payload || null;
  }
  async publishedAsset(id) {
    const rows = await this.rest(`nikon_assets?id=eq.${id}&ever_published=eq.true&select=payload&limit=1`);
    return rows[0]?.payload || null;
  }
  async addAsset(asset) {
    await this.rest('nikon_assets?on_conflict=id', { method: 'POST', headers: { Prefer: 'resolution=ignore-duplicates' }, body: { id: asset.id, payload: asset } });
    return this.asset(asset.id);
  }
  savePreset(id, expectedRevision, draft) {
    return this.rpc('nikon_save_preset', { p_id: id, p_expected_revision: expectedRevision, p_draft: draft });
  }
  publish(id, expectedRevision, publish) {
    return this.rpc('nikon_publish_preset', { p_id: id, p_expected_revision: expectedRevision, p_publish: publish });
  }
  versions(id) {
    return this.rest(`nikon_preset_versions?preset_id=eq.${id}&select=*&order=revision.desc&limit=1000`);
  }
}

export class CloudBaseStorage {
  constructor(store, bucket = 'nikon-presets') { this.store = store; this.bucket = bucket; }
  publicUrl(path) {
    return `${this.store.origin}/v1/storages/object/public/${encodeURIComponent(this.bucket)}/${path.split('/').map(encodeURIComponent).join('/')}`;
  }
  async put(path, data, mimeType) {
    await this.store.request(`/v1/storages/object/${encodeURIComponent(this.bucket)}/${path}`, {
      method: 'POST', raw: true, body: data,
      headers: { 'Content-Type': mimeType, 'Cache-Control': 'no-store', 'x-upsert': 'true' }
    });
    return this.publicUrl(path);
  }
  /** PG Storage signs a private object; no service credential enters the URL.
   * Keep downloads on the configured storage API origin and exact APK object.
   * See https://docs.cloudbase.net/openapi/storage.v1.postgres.openapi.yaml . */
  async signDownload(path, expiresIn = 60, downloadName) {
    const unavailable = () => new ServiceError(503, 'FILE_DOWNLOAD_UNAVAILABLE', '安装包下载暂时不可用，请稍后重试。');
    if (!/^app-releases\/[a-f0-9]{64}\.(?:apk|bin)$/.test(path) || !Number.isInteger(expiresIn) || expiresIn < 1 || expiresIn > 60
      || (downloadName !== undefined && !/^Huevia-[1-9][0-9]{0,9}-(?:beta|stable)\.apk$/.test(downloadName))) throw unavailable();
    let origin;
    try {
      origin = new URL(this.store.origin);
      if (origin.protocol !== 'https:' || origin.username || origin.password || origin.search || origin.hash || origin.pathname !== '/') throw unavailable();
    } catch { throw unavailable(); }
    const objectPath = `/v1/storages/object/sign/${encodeURIComponent(this.bucket)}/${path}`;
    const result = await this.store.request(objectPath, { method:'POST', body:{expiresIn} });
    // PG implementations may return an absolute URL or a path relative to the
    // storage API prefix. Reject public objects, other hosts/buckets and uploads.
    for (let value of [result?.fullSignedURL, result?.signedURL]) {
      try {
        if (typeof value !== 'string' || value.length > 8192 || /[\x00-\x20\\]/.test(value)) continue;
        if (value.startsWith('/object/sign/')) value = '/v1/storages' + value;
        const url = new URL(value, origin);
        if (url.origin !== origin.origin || url.username || url.password || url.hash || url.pathname !== objectPath) continue;
        const parameters = [...url.searchParams];
        if (parameters.length !== 1 || parameters[0][0] !== 'token') continue;
        const token = parameters[0][1];
        if (token === this.store.serviceKey || token.length > 4096 || !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token)) continue;
        // This checks the lifetime of the provider-issued token, not its
        // signature; the storage service remains the signature authority.
        const claims = JSON.parse(Buffer.from(token.split('.')[1], 'base64url').toString('utf8'));
        const now = Math.floor(Date.now() / 1000);
        if (!Number.isSafeInteger(claims.exp) || claims.exp <= now || claims.exp > now + expiresIn + 5) continue;
        // PG Storage documents this one download disposition parameter. Its
        // value comes from immutable release identity, never from the client.
        if (downloadName !== undefined) url.searchParams.set('download', downloadName);
        return url.href;
      } catch { /* Do not surface a provider URL, token or parsing detail. */ }
    }
    throw unavailable();
  }
  async get(path, maximum) {
    let response;
    try {
      response = await this.store.fetch(new URL(`/v1/storages/object/authenticated/${encodeURIComponent(this.bucket)}/${path}`, this.store.origin), {
        headers: { Authorization: `Bearer ${this.store.serviceKey}` }, signal: AbortSignal.timeout(25000), redirect: 'error'
      });
      if (!response.ok) throw new Error();
      const chunks = []; let size = 0;
      for await (const chunk of response.body) {
        size += chunk.length;
        if (size > maximum) throw new Error();
        chunks.push(chunk);
      }
      return Buffer.concat(chunks, size);
    } catch { throw new ServiceError(503, 'FILE_UNAVAILABLE', '文件暂时无法读取，请稍后重试。'); }
  }
}
