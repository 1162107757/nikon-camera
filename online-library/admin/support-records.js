const channelNames = { wechat: '微信', alipay: '支付宝' };
const dateFormat = new Intl.DateTimeFormat('zh-CN', {
  year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit',
});

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function button(label, click) {
  const node = element('button', 'button secondary', label);
  node.type = 'button';
  node.addEventListener('click', click);
  return node;
}

function timestamp(value) {
  const node = element('time');
  const date = new Date(value);
  if (value && Number.isFinite(date.getTime())) {
    node.dateTime = date.toISOString();
    node.textContent = dateFormat.format(date);
  } else node.textContent = '时间未知';
  return node;
}

function recordList(container, { api, onError, signal }, path, row, emptyText) {
  let requestId = 0;
  async function load(page = 1, query = '') {
    const id = ++requestId;
    const current = () => !signal.aborted && id === requestId;
    const params = new URLSearchParams({ page: String(page), pageSize: '25' });
    if (query) params.set('q', query);
    container.setAttribute('aria-busy', 'true');
    container.replaceChildren(element('p', 'support-muted', '正在加载…'));
    try {
      const result = await api.request(`${path}?${params}`, { signal });
      if (!current()) return;
      const list = element('ul', 'support-record-list');
      for (const item of result.items) list.append(row(item));
      container.replaceChildren(result.items.length ? list : element('p', 'support-muted', emptyText(query)));
      if (page > 1 || result.hasMore) {
        const nav = element('nav', 'pagination');
        nav.setAttribute('aria-label', '记录分页');
        const previous = button('上一页', () => load(page - 1, query));
        previous.disabled = page <= 1;
        const next = button('下一页', () => load(page + 1, query));
        next.disabled = !result.hasMore;
        nav.append(previous, element('span', 'support-muted', `第 ${page} 页`), next);
        container.append(nav);
      }
    } catch (error) {
      if (!current() || onError(error)) return;
      const message = element('p', 'support-message-error', error.message);
      message.setAttribute('role', 'alert');
      container.replaceChildren(message, button('重试', () => load(page, query)));
    } finally {
      if (current()) container.removeAttribute('aria-busy');
    }
  }
  void load();
  return load;
}

export function mountSupportNotes(container, context) {
  const panel = element('section', 'support-panel');
  const search = element('form', 'support-note-search');
  const input = element('input');
  input.type = 'search';
  input.placeholder = '输入完整付款备注';
  input.setAttribute('aria-label', '完整付款备注');
  const submit = element('button', 'button secondary', '查询');
  submit.type = 'submit';
  search.append(input, submit);
  const records = element('div');
  panel.append(element('h2', '', '付款备注记录'),
    element('p', 'support-muted', '记录 App 生成付款备注的时间和渠道。实际到账请在微信或支付宝核对。'),
    search, records);
  container.replaceChildren(panel);
  const load = recordList(records, context, '/api/support/notes', item => {
    const entry = element('li', 'support-record');
    const meta = element('div', 'support-record-meta');
    meta.append(element('span', '', channelNames[item.channel] || '渠道未知'), timestamp(item.createdAt));
    entry.append(element('strong', 'support-note-code', item.note), meta);
    return entry;
  }, query => query ? '没有匹配的付款备注。' : '还没有生成付款备注。');
  search.addEventListener('submit', event => { event.preventDefault(); void load(1, input.value.trim()); });
  input.addEventListener('search', () => { if (!input.value) void load(); });
}

export function mountFeedback(container, { api, onError }) {
  const controller = new AbortController();
  const { signal } = controller;
  const panel = element('section', 'support-admin');
  const header = element('div', 'support-admin-header');
  const records = element('div', 'support-panel');
  header.append(element('h1', '', '问题反馈'), button('刷新', () => load()));
  panel.append(header, records);
  container.replaceChildren(panel);

  async function download(id, trigger, errorText) {
    trigger.disabled = true;
    errorText.textContent = '';
    try {
      const data = await api.request(`/api/feedback/${encodeURIComponent(id)}/diagnostics`, { signal, download: true });
      if (signal.aborted) return;
      const link = element('a');
      const url = URL.createObjectURL(data);
      try {
        link.download = `Huevia-诊断-${id}.json`;
        link.href = url;
        document.body.append(link);
        link.click();
      } finally {
        link.remove();
        setTimeout(() => URL.revokeObjectURL(url), 1000);
      }
    } catch (error) {
      if (!signal.aborted && !onError(error)) errorText.textContent = error.message;
    } finally {
      trigger.disabled = false;
    }
  }

  const load = recordList(records, { api, onError, signal }, '/api/feedback', item => {
    const entry = element('li', 'support-record');
    const meta = element('div', 'support-record-meta');
    meta.append(timestamp(item.createdAt));
    if (item.contact) meta.append(element('span', '', `联系方式　${item.contact}`));
    entry.append(element('p', 'support-feedback-body', item.message), meta);
    if (item.hasDiagnostics && /^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(item.id)) {
      const action = element('div', 'support-record-action');
      const errorText = element('span', 'support-message-error');
      errorText.setAttribute('role', 'alert');
      const trigger = button('下载诊断报告', () => download(item.id, trigger, errorText));
      action.append(trigger, errorText);
      entry.append(action);
    }
    return entry;
  }, () => '暂无问题反馈。');
  return { destroy() { controller.abort(); } };
}
