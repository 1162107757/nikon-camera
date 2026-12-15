const base = '/api/activation';
const dateFormat = new Intl.DateTimeFormat('zh-CN', {
  year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit',
});
const codeStates = { unused: '未兑换', redeemed: '已兑换', expired: '已过期', void: '已作废' };
const cardCode = /^HV-(?:[A-Z0-9]{5}-){3}[A-Z0-9]{5}$/;

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function button(text, action, style = 'secondary') {
  const node = el('button', `button ${style}`, text);
  node.type = action ? 'button' : 'submit';
  if (action) node.addEventListener('click', action);
  return node;
}

function field(title, input, detail) {
  const node = el('label', 'support-field');
  node.append(title, input);
  if (detail) node.append(el('small', 'support-muted', detail));
  return node;
}

function toggle(title, checked = false) {
  const node = el('label', 'support-switch');
  const input = el('input');
  Object.assign(input, { type: 'checkbox', checked });
  node.append(input, title);
  return { input, node };
}

function number(value, min, max) {
  return Object.assign(el('input'), { type: 'number', value, min, max, step: 1, required: true });
}

function resultMessage(error = false) {
  const node = el('p', error ? 'support-message-error' : 'support-muted');
  node.setAttribute('role', error ? 'alert' : 'status');
  return node;
}

function timestamp(value) {
  const date = new Date(value);
  return value && Number.isFinite(date.getTime()) ? dateFormat.format(date) : '—';
}

function maskedHint(value) {
  return typeof value === 'string' && /^[A-Z0-9]{5}$/.test(value) ? `••••${value}` : '—';
}

function metadata(rows) {
  const list = el('dl', 'activation-meta');
  for (const [name, value] of rows) list.append(el('dt', '', name), el('dd', '', value || '—'));
  return list;
}

export function mountActivation(container, { api, onError, confirm, account = '' }) {
  const controller = new AbortController();
  const { signal } = controller;
  const page = el('section', 'support-admin activation-admin');
  const heading = el('div', 'support-admin-header');
  const badge = el('span', 'status', '状态待确认');
  heading.append(el('h1', '', '卡密与权益'), badge);
  const tabs = el('div', 'support-tabs');
  tabs.setAttribute('role', 'group');
  tabs.setAttribute('aria-label', '卡密与权益页面');
  const content = el('div');
  page.append(heading, tabs, content);
  container.replaceChildren(page);

  let activeTab, dialog, switchStatus = null, nextAccount = account;
  const labels = { settings: '激活设置', issue: '签发卡密', codes: '卡密记录', grants: '权益记录' };
  const tabButtons = Object.entries(labels).map(([id, label]) => {
    const trigger = button(label, () => showTab(id));
    tabs.append(trigger);
    return [id, trigger];
  });

  const request = (name, options = {}) => api.request(`${base}/${name}`, { ...options, signal });
  const visible = node => !signal.aborted && content.contains(node);
  const report = (error, node) => {
    if (!signal.aborted && !onError(error)) node.textContent = error.message || '操作未完成，请重试。';
  };

  function updateBadge(value) {
    switchStatus = value.enabled === true;
    badge.textContent = switchStatus ? '总开关已开启' : '总开关已关闭';
    badge.classList.toggle('published', switchStatus);
  }

  function openDialog(title) {
    dialog = el('dialog', 'confirm activation-dialog');
    const current = dialog;
    const titleNode = el('h2', '', title);
    titleNode.id = 'activation-dialog-title';
    current.setAttribute('aria-labelledby', titleNode.id);
    current.append(titleNode);
    current.addEventListener('close', () => {
      current.replaceChildren();
      current.remove();
      if (dialog === current) dialog = null;
    });
    page.append(current);
    return current;
  }

  async function renderSettings() {
    const panel = el('section', 'support-panel');
    const feedback = resultMessage(true);
    panel.append(el('h2', '', '激活设置'), el('p', 'support-muted', '正在读取设置…'));
    content.replaceChildren(panel);
    try {
      const config = await request('config');
      if (!visible(panel)) return;
      updateBadge(config);

      const form = el('form', 'activation-form');
      const controls = el('fieldset');
      const enabled = toggle('开启全功能激活', config.enabled);
      const trial = toggle('允许领取试用', config.trialEnabled);
      const trialDays = number(config.trialDays, 1, 30);
      const offlineHours = number(config.offlineHours, 1, 24);
      const fields = el('div', 'activation-fields');
      fields.append(field('试用时长（天）', trialDays), field('离线凭证上限（小时）', offlineHours));
      controls.append(enabled.node, el('p', 'support-muted', '开启后，支持卡密协议的 App 需先登录，再凭试用或卡密使用全部业务功能。当前已发布版本可继续正常使用。'), trial.node, fields);
      const actions = el('div', 'support-admin-actions');
      const status = resultMessage();
      const submit = button('保存设置', null, '');
      const refresh = button('刷新设置', renderSettings);
      actions.append(status, refresh, submit);
      form.append(controls, feedback, actions);
      panel.replaceChildren(el('h2', '', '激活设置'), form);

      let revision = config.revision;
      let savedEnabled = config.enabled;
      form.addEventListener('submit', async event => {
        event.preventDefault();
        if (controls.disabled || !form.reportValidity()) return;
        controls.disabled = refresh.disabled = submit.disabled = true;
        feedback.textContent = status.textContent = '';
        const next = { enabled: enabled.input.checked, trialEnabled: trial.input.checked,
          trialDays: trialDays.valueAsNumber, offlineHours: offlineHours.valueAsNumber, expectedRevision: revision };
        try {
          if (next.enabled !== savedEnabled) {
            const approved = await confirm(next.enabled ? '开启全功能激活？' : '关闭全功能激活？',
              next.enabled
                ? '支持卡密协议的 App 将要求登录并持有有效试用或卡密。当前已发布版本可继续正常使用。'
                : '支持卡密协议的 App 同步后恢复原有使用流程。已发放的卡密和权益记录保留。',
              { label: next.enabled ? '确认开启' : '确认关闭' });
            if (!approved || !visible(panel)) return;
          }
          const saved = await request('config', { method: 'PUT', body: next });
          if (!visible(panel)) return;
          revision = saved.revision;
          savedEnabled = saved.enabled;
          updateBadge(saved);
          status.textContent = '设置已保存';
        } catch (error) {
          if (visible(panel)) report(error, feedback);
        } finally { controls.disabled = refresh.disabled = submit.disabled = false; }
      });
    } catch (error) {
      if (!visible(panel)) return;
      panel.replaceChildren(el('h2', '', '激活设置'), feedback, button('重试', renderSettings));
      report(error, feedback);
    }
  }

  function showCodes({ batchId, codes }) {
    const modal = openDialog('签发成功');
    const note = el('p', 'support-muted', `已签发 ${codes.length} 张卡密。请复制或下载后交付给用户。明文仅在此处显示一次。`);
    const input = el('textarea', 'activation-code-box');
    input.readOnly = true;
    input.value = codes.join('\n');
    input.rows = Math.min(codes.length + 1, 10);
    input.setAttribute('aria-label', '本次签发的卡密');
    const status = resultMessage();
    const actions = el('div', 'confirm-actions');
    actions.append(button('复制全部', async () => {
      try {
        await navigator.clipboard.writeText(input.value);
        status.textContent = '已复制卡密';
      } catch { input.select(); status.textContent = '请选择手动复制或下载卡密。'; }
    }), button('下载 TXT', () => {
      const url = URL.createObjectURL(new Blob([`${input.value}\n`], { type: 'text/plain;charset=utf-8' }));
      const link = el('a');
      link.download = `Huevia-卡密-${batchId}.txt`;
      link.href = url;
      document.body.append(link);
      link.click();
      link.remove();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    }), button('关闭', () => modal.close(), ''));
    modal.addEventListener('close', () => { input.value = ''; }, { once: true });
    modal.append(note, input, status, actions);
    modal.showModal();
  }

  function renderIssue() {
    const panel = el('section', 'support-panel');
    const form = el('form', 'activation-form');
    const controls = el('fieldset');
    const fields = el('div', 'activation-fields');
    const quantity = number(1, 1, 500);
    const duration = number(30, 1, 3650);
    const permanent = toggle('永久有效');
    permanent.input.addEventListener('change', () => { duration.disabled = permanent.input.checked; });
    const redeemBy = Object.assign(el('input'), { type: 'datetime-local', required: true });
    const nextMonth = new Date(Date.now() + 30 * 86400000);
    redeemBy.value = new Date(nextMonth.getTime() - nextMonth.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
    const note = Object.assign(el('input'), { maxLength: 160 });
    fields.append(field('签发数量', quantity), field('开通时长（天）', duration), field('兑换截止时间', redeemBy, '按本机时区填写。'));
    controls.append(fields, permanent.node, field('用途备注', note));

    const feedback = resultMessage(true);
    const submit = button('签发卡密', null, '');
    const actions = el('div', 'support-admin-actions');
    actions.append(submit);
    form.append(controls, feedback, actions);
    panel.append(el('h2', '', '签发卡密'), el('p', 'support-muted', '将签发的卡密交给索取的用户。用户在 App 登录并激活后，权益绑定到该账号。'), form);
    content.replaceChildren(panel);
    form.addEventListener('submit', async event => {
      event.preventDefault();
      if (controls.disabled || !form.reportValidity()) return;
      const deadline = new Date(redeemBy.value);
      if (!(deadline.getTime() > Date.now())) {
        feedback.textContent = '请选择未来的兑换截止时间。';
        redeemBy.focus();
        return;
      }
      const count = quantity.valueAsNumber;
      const body = { quantity: count, durationDays: permanent.input.checked ? null : duration.valueAsNumber,
        redeemBy: deadline.toISOString(), note: note.value.trim() };
      controls.disabled = submit.disabled = true;
      for (const [, trigger] of tabButtons) trigger.disabled = true;
      feedback.textContent = '';
      try {
        const result = await request('issue', { method: 'POST', body });
        if (signal.aborted) return;
        if (!Array.isArray(result.codes) || result.codes.length !== count ||
            !result.codes.every(code => typeof code === 'string' && cardCode.test(code)) ||
            typeof result.batchId !== 'string' || !/^[a-zA-Z0-9-]{1,80}$/.test(result.batchId)) {
          throw new Error('签发结果格式异常。请在卡密记录中核对本次批次。');
        }
        showCodes(result);
      } catch (error) { if (visible(panel)) report(error, feedback); }
      finally {
        controls.disabled = submit.disabled = false;
        for (const [, trigger] of tabButtons) trigger.disabled = false;
      }
    });
  }

  function promptAction(action, item, done) {
    const revoking = action === 'revoke';
    const name = revoking ? '撤回权益' : '作废卡密';
    const modal = openDialog(name);
    const explanation = revoking
      ? '此操作撤回该条授权。该账号的其他有效授权及用户数据会保留。'
      : '这张卡密作废后便无法兑换。';
    const reason = Object.assign(el('textarea'), { required: true, maxLength: 160, rows: 3 });
    const feedback = resultMessage(true);
    const form = el('form', 'activation-form');
    const controls = el('div', 'confirm-actions');
    const cancel = button('取消', () => modal.close());
    const submit = button(`确认${name}`, null, 'danger');
    controls.append(cancel, submit);
    form.append(el('p', 'support-muted', explanation), field('操作原因', reason), feedback, controls);
    form.addEventListener('submit', async event => {
      event.preventDefault();
      if (submit.disabled) return;
      const detail = reason.value.trim();
      if (!detail) { feedback.textContent = '请输入操作原因。'; reason.focus(); return; }
      cancel.disabled = submit.disabled = true;
      feedback.textContent = '';
      try {
        await request(action, { method: 'POST', body: { id: item.id, reason: detail } });
        if (!signal.aborted) { modal.close(); done(); }
      } catch (error) { report(error, feedback); }
      finally { cancel.disabled = submit.disabled = false; }
    });
    modal.addEventListener('cancel', event => { if (submit.disabled) event.preventDefault(); });
    modal.append(form);
    modal.showModal();
    reason.focus();
  }

  function recordRow(kind, item, reload) {
    const row = el('li', 'support-record');
    const header = el('div', 'activation-record-head');
    if (kind === 'codes') {
      header.append(el('strong', 'support-note-code', maskedHint(item.hint)), el('span', 'status', codeStates[item.state] || '状态未知'));
      row.append(header, metadata([
        ['批次', item.batchId], ['签发者', item.issuedBy], ['签发时间', timestamp(item.issuedAt)],
        ['开通时长', item.durationDays == null ? '永久' : `${item.durationDays} 天`], ['兑换截止', timestamp(item.redeemBy)],
        ['兑换账号', item.redeemedBy], ['兑换时间', timestamp(item.redeemedAt)], ['作废时间', timestamp(item.voidedAt)], ['备注', item.note],
      ]));
      if (item.state === 'unused') row.append(button('作废', () => promptAction('void', item, reload), 'quiet'));
    } else {
      const expired = item.expiresAt && new Date(item.expiresAt).getTime() <= Date.now();
      const state = item.revokedAt ? '已撤回' : expired ? '已到期' : '有效';
      header.append(el('strong', '', item.nickname || item.accountId), el('span', `status${state === '有效' ? ' published' : ''}`, state));
      row.append(header, metadata([
        ['账号', item.accountId], ['来源', item.kind === 'trial' ? '试用' : '卡密'], ['卡密', maskedHint(item.hint)],
        ['生效时间', timestamp(item.startsAt)], ['到期时间', item.expiresAt ? timestamp(item.expiresAt) : '永久'],
        ['撤回时间', timestamp(item.revokedAt)], ['原因', item.reason],
      ]));
      if (!item.revokedAt && !expired) row.append(button('撤回权益', () => promptAction('revoke', item, reload), 'quiet'));
    }
    return row;
  }

  function renderRecords(kind, query = '') {
    const panel = el('section', 'support-panel');
    const searchForm = el('form', 'support-note-search');
    const input = Object.assign(el('input'), { type: 'search', value: query, maxLength: 80 });
    const hint = kind === 'codes' ? '搜索卡密尾号、批次或兑换账号' : '搜索用户 ID、昵称或卡密尾号';
    input.placeholder = hint;
    input.setAttribute('aria-label', hint);
    searchForm.append(input);
    const filter = el('select');
    filter.setAttribute('aria-label', '权益来源');
    for (const [value, label] of [['', '全部来源'], ['trial', '试用'], ['card', '卡密']]) {
      filter.append(Object.assign(el('option', '', label), { value }));
    }
    if (kind === 'grants') searchForm.append(filter);
    searchForm.append(button('查询'));
    const records = el('div');
    panel.append(el('h2', '', labels[kind]), searchForm, records);
    content.replaceChildren(panel);
    let requestId = 0;

    async function load(pageNumber, search, source) {
      const id = ++requestId;
      const current = () => visible(panel) && id === requestId;
      records.setAttribute('aria-busy', 'true');
      records.replaceChildren(el('p', 'support-muted', '正在读取记录…'));
      const params = new URLSearchParams({ page: String(pageNumber), pageSize: '20', search });
      if (kind === 'grants' && source) params.set('kind', source);
      const reload = () => load(pageNumber, search, source);
      try {
        const data = await request(`${kind}?${params}`);
        if (!current()) return;
        const pageList = el('ul', 'support-record-list');
        for (const item of data.items) pageList.append(recordRow(kind, item, reload));
        records.replaceChildren(data.items.length ? pageList : el('p', 'support-muted', '暂无符合条件的记录。'));
        if (pageNumber > 1 || data.hasMore) {
          const nav = el('nav', 'pagination');
          nav.setAttribute('aria-label', '记录分页');
          const previous = button('上一页', () => load(pageNumber - 1, search, source));
          const next = button('下一页', () => load(pageNumber + 1, search, source));
          previous.disabled = pageNumber <= 1;
          next.disabled = !data.hasMore;
          nav.append(previous, el('span', 'support-muted', `第 ${pageNumber} 页`), next);
          records.append(nav);
        }
      } catch (error) {
        if (!current()) return;
        const feedback = resultMessage(true);
        records.replaceChildren(feedback, button('重试', reload));
        report(error, feedback);
      } finally { if (current()) records.removeAttribute('aria-busy'); }
    }

    const search = () => load(1, input.value.trim(), filter.value);
    searchForm.addEventListener('submit', event => { event.preventDefault(); void search(); });
    filter.addEventListener('change', search);
    void search();
  }

  function showTab(id) {
    if (id === activeTab || signal.aborted) return;
    activeTab = id;
    for (const [name, trigger] of tabButtons) trigger.setAttribute('aria-pressed', String(id === name));
    if (id === 'settings') void renderSettings();
    else if (id === 'issue') renderIssue();
    else {
      renderRecords(id, id === 'grants' ? nextAccount : '');
      nextAccount = '';
    }
  }

  showTab(account ? 'grants' : 'settings');
  if (account) void request('config').then(config => {
    if (!signal.aborted && switchStatus == null) updateBadge(config);
  }).catch(error => { if (!signal.aborted) onError(error); });

  return { destroy() {
    controller.abort();
    const current = dialog;
    if (current) { current.close(); current.replaceChildren(); current.remove(); dialog = null; }
  } };
}
