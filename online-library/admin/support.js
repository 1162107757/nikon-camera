import { mountSupportNotes } from './support-records.js';

const maxImageBytes = 512 * 1024;
const channelNames = { wechat: '微信', alipay: '支付宝' };
const validImageTypes = ['image/png', 'image/jpeg'];

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text) node.textContent = text;
  return node;
}

function field(title, input, detail) {
  const label = el('label', 'support-field');
  label.append(title, input);
  if (detail) label.append(el('span', 'support-muted', detail));
  return label;
}

function toggle(text, checked) {
  const label = el('label', 'support-switch');
  const input = el('input');
  input.type = 'checkbox';
  input.checked = checked;
  label.append(input, text);
  return { label, input };
}

async function encode(file) {
  const bytes = new Uint8Array(await file.arrayBuffer());
  let binary = '';
  for (let i = 0; i < bytes.length; i += 8192) binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
  return btoa(binary);
}

export function mountSupport(container, { api, onError }) {
  const controller = new AbortController();
  const { signal } = controller;
  const objectUrls = new Map();
  const page = el('section', 'support-admin');
  const heading = el('div', 'support-admin-header');
  const badge = el('span', 'status');
  const content = el('div');
  const tabs = el('div', 'support-tabs');
  tabs.setAttribute('role', 'group');
  tabs.setAttribute('aria-label', '支持开发页面');
  const configTab = el('button', 'button secondary', '收款配置');
  const recordsTab = el('button', 'button secondary', '付款备注记录');
  const notes = el('div');
  let notesLoaded = false;
  function showNotes(selected) {
    notes.hidden = !selected;
    content.hidden = badge.hidden = selected;
    configTab.setAttribute('aria-pressed', String(!selected));
    recordsTab.setAttribute('aria-pressed', String(selected));
    if (selected && !notesLoaded) {
      notesLoaded = true;
      mountSupportNotes(notes, { api, onError, signal });
    }
  }
  configTab.type = recordsTab.type = 'button';
  configTab.addEventListener('click', () => showNotes(false));
  recordsTab.addEventListener('click', () => showNotes(true));
  tabs.append(configTab, recordsTab);
  showNotes(false);
  heading.append(el('h1', '', '支持开发'), badge);
  page.append(heading, tabs, content, notes);
  container.replaceChildren(page);

  function preview(id, node, url) {
    const old = objectUrls.get(id);
    if (old && old !== url) { URL.revokeObjectURL(old); objectUrls.delete(id); }
    node.replaceChildren('未上传');
    if (!url) return;
    const img = el('img');
    img.alt = `${channelNames[id]}二维码预览`;
    img.src = url;
    img.addEventListener('error', () => node.replaceChildren('图片不可用'), { once: true });
    node.replaceChildren(img);
  }

  function render(config) {
    if (signal.aborted) return;
    badge.textContent = config.revision !== config.publishedRevision ? '待发布' : config.publishedEnabled ? '已启用' : '未启用';
    const form = el('form');
    const controls = el('fieldset');
    const general = el('section', 'support-panel');
    const row = el('div', 'support-row');
    const entry = toggle('显示入口', config.enabled);
    row.append(el('h2', '', 'App 展示'), entry.label);
    const description = el('input');
    description.maxLength = 100;
    description.value = config.description;
    const chance = el('input');
    Object.assign(chance, { type: 'number', min: '0', max: '100', step: '1', value: config.promptPercent, required: true });
    general.append(row, el('p', 'support-muted', '入口位于「设置 → 关于 Huevia」。'), field('页面说明', description),
      field('启动提醒概率（%）', chance, '0 表示仅显示入口。同一设备每 7 天最多提示一次，更新提醒优先。'));
    controls.append(general);

    const inputs = {};
    for (const [id, label] of Object.entries(channelNames)) {
      const data = config.channels[id];
      const panel = el('section', 'support-panel');
      const title = el('div', 'support-title-row');
      const enabled = toggle(`启用${label}`, data.enabled);
      title.append(el('h2', '', label), enabled.label);
      const grid = el('div', 'support-channel-grid');
      const upload = el('div', 'support-upload');
      const thumb = el('div', 'support-qr-preview');
      const file = el('input');
      file.type = 'file';
      file.accept = validImageTypes.join(',');
      const payee = el('input');
      payee.maxLength = 40;
      payee.value = data.payee;
      upload.append(thumb, field(`${label}二维码`, file, 'PNG 或 JPEG，最大 512 KiB'));
      grid.append(upload, field('收款方名称', payee));
      panel.append(title, grid);
      controls.append(panel);
      inputs[id] = { enabled: enabled.input, payee, image: null };
      const stored = /^[a-f0-9]{64}$/.test(data.imageHash) ? new URL(`../api/support/qr/${id}/${data.imageHash}`, import.meta.url).href : '';
      preview(id, thumb, stored);
      file.addEventListener('change', () => {
        const next = file.files[0];
        if (!next) return;
        if (!validImageTypes.includes(next.type) || !next.size || next.size > maxImageBytes) {
          file.value = '';
          report(`${label}二维码请选择不超过 512 KiB 的 PNG 或 JPEG 图片。`, true);
          return;
        }
        inputs[id].image = next;
        const url = URL.createObjectURL(next);
        preview(id, thumb, url);
        objectUrls.set(id, url);
        report('');
      });
    }

    const actions = el('div', 'support-admin-actions');
    const feedback = el('output', 'support-muted');
    feedback.setAttribute('role', 'status');
    const save = el('button', 'button secondary', '保存草稿');
    const publish = el('button', 'button', '发布配置');
    save.type = 'button';
    publish.type = 'button';
    actions.append(feedback, save, publish);
    form.append(controls, actions);
    content.replaceChildren(form);
    form.addEventListener('submit', event => event.preventDefault());

    function report(message, failed = false) {
      feedback.textContent = message;
      feedback.classList.toggle('support-message-error', failed);
    }

    async function commit(publishing) {
      if (!form.reportValidity() || controls.disabled) return;
      controls.disabled = save.disabled = publish.disabled = true;
      report(publishing ? '正在发布…' : '正在保存…');
      try {
        const channels = {};
        for (const [id, input] of Object.entries(inputs)) {
          channels[id] = { enabled: input.enabled.checked, payee: input.payee.value };
          if (input.image) channels[id].image = await encode(input.image);
        }
        const updated = await api.request('/api/support', { method: 'PUT', signal, body: {
          revision: config.revision, enabled: entry.input.checked, description: description.value, promptPercent: Number(chance.value), publish: publishing, channels,
        } });
        render(updated);
        const status = content.querySelector('output');
        if (!signal.aborted && status) status.textContent = publishing ? '配置已发布。' : '草稿已保存。';
      } catch (error) {
        if (!signal.aborted && !onError(error)) report(error.message, true);
      } finally {
        controls.disabled = save.disabled = publish.disabled = false;
      }
    }
    save.addEventListener('click', () => void commit(false));
    publish.addEventListener('click', () => void commit(true));
  }

  async function load() {
    content.replaceChildren(el('p', 'support-muted', '正在加载…'));
    try { render(await api.request('/api/support', { signal })); }
    catch (error) {
      if (signal.aborted || onError(error)) return;
      const reload = el('button', 'button', '重试');
      reload.type = 'button';
      reload.addEventListener('click', load);
      content.replaceChildren(el('p', 'support-message-error', error.message), reload);
    }
  }
  void load();
  return { destroy() { controller.abort(); for (const url of objectUrls.values()) URL.revokeObjectURL(url); objectUrls.clear(); } };
}
