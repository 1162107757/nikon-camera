const versionMetrics = [
  ['当前使用', 'current_devices'],
  ['累计使用', 'total_devices'],
  ['今日活跃', 'today_devices'],
  ['近 7 日活跃', 'week_devices'],
  ['当前登录', 'logged_in_devices'],
  ['当前未登录', 'guest_devices'],
  ['累计启动', 'launches'],
];

/** Aggregate anonymous installation usage inside the existing App versions page. */
export function mountAppUsage(container, { request, platform, onError = () => {} }) {
  const controller = new AbortController(); let destroyed = false, serial = 0, current = platform;
  const node = (tag, className = '', text = '') => { const n = document.createElement(tag); n.className = className; n.textContent = text; return n; };
  const shell = node('section', 'app-usage'), heading = node('div', 'app-usage-heading');
  const title = node('h2', '', '版本使用统计'), refresh = node('button', 'button secondary', '刷新统计'); refresh.type = 'button';
  heading.append(title, refresh); shell.append(heading);
  shell.append(node('p', 'muted', '登录和未登录均计入，按安装实例去重。同一人使用多台设备会分别计数，卸载重装可能重新计数。'));
  const message = node('p', 'app-usage-message'); message.setAttribute('role', 'status'); shell.append(message);
  const content = node('div'); shell.append(content);
  const policy = node('form', 'app-usage-policy'), label = node('label', '', '普通更新启动提醒概率'), input = node('input'), suffix = node('span', '', '%');
  input.type = 'number'; input.min = '0'; input.max = '100'; input.step = '1'; input.required = true; input.value = '50'; input.id = 'update-prompt-probability'; label.htmlFor = input.id;
  const save = node('button', 'button secondary', '保存概率'); save.type = 'submit';
  policy.append(label, input, suffix, save, node('small', 'muted', '每次冷启动独立抽取；强制更新始终提示。“暂不更新”只关闭当次提示。'));
  shell.append(policy); container.append(shell);
  const identity = () => current === 'ios' ? { platform: 'ios', packageName: 'cc.huevia.next' } : { platform: 'android', packageName: current === 'legacy' ? 'cc.huevia' : 'cc.huevia.next' };
  function publicationBadge(status) {
    if (status === 'published') return node('span', 'status published', '已发布');
    if (status === 'withdrawn') return node('span', 'status unpublished', '已下架');
    if (status === 'draft') return node('span', 'status', '草稿');
    if (status === 'unpublished') {
      const badge = node('span', 'status', '未发布'); badge.title = '无上架记录'; return badge;
    }
    return node('span', 'status', '待核实');
  }
  function table(headers, rows, totals) {
    const wrap = node('div', 'app-usage-table-wrap'), t = node('table', 'app-usage-table'), head = node('thead'), tr = node('tr');
    for (const text of headers) { const th = node('th', '', text); th.scope = 'col'; tr.append(th); } head.append(tr); t.append(head);
    const body = node('tbody');
    if (totals) {
      const row = node('tr', 'app-usage-totals'), label = node('th', '', '总计');
      label.scope = 'row';
      row.append(label);
      for (const value of totals) row.append(node('td', '', String(value)));
      body.append(row);
    }
    for (const values of rows) {
      const row = node('tr');
      for (const value of values) {
        const cell = node('td'); cell.append(value); row.append(cell);
      }
      body.append(row);
    }
    t.append(body); wrap.append(t); return wrap;
  }
  async function load() {
    const attempt = ++serial, target = identity(); message.textContent = '正在读取使用统计…'; content.replaceChildren(); refresh.disabled = true;
    try {
      const data = await request(`/api/app-usage?platform=${target.platform}&packageName=${encodeURIComponent(target.packageName)}&days=30`, { signal: controller.signal });
      if (destroyed || attempt !== serial) return;
      input.value = String(Math.round((data.settings?.promptProbability ?? .5) * 100));
      if (!data.versions?.length) message.textContent = '尚无使用记录。接入统计的版本启动并联网后，将自动显示在这里。';
      else {
        message.textContent = '发布状态按后台上架记录显示。当前使用按最近上报版本统计，活跃日期按北京时间计算。总计按表中版本相加，同一设备使用过多个版本时，累计使用和活跃可能重复计入。';
        const headers = ['版本 / 构建', '发布状态', ...versionMetrics.map(([label]) => label), '最近使用'];
        const versions = data.versions.map(version => [
          `${version.version_name} / ${version.version_code}`, publicationBadge(version.publicationStatus),
          ...versionMetrics.map(([, key]) => version[key]),
          new Date(version.last_seen).toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai', hour12: false }),
        ]);
        const totals = versionMetrics.map(([, key]) => data.versions.reduce((sum, version) => sum + Number(version[key] ?? 0), 0));
        content.append(table(headers, versions, ['—', ...totals, '—']));
        const details = node('details', 'app-usage-daily'); details.append(node('summary', '', '最近 30 天使用记录'));
        details.append(table(['日期（北京时间）', '版本 / 构建', '发布状态', '使用设备', '登录', '未登录', '启动次数'], (data.daily || []).map(v => [
          v.day, `${v.version_name} / ${v.version_code}`, publicationBadge(v.publicationStatus), v.devices, v.logged_in_devices, v.guest_devices, v.launches,
        ])));
        content.append(details);
      }
    } catch (error) { if (destroyed || attempt !== serial || error.name === 'AbortError') return; message.textContent = '暂时无法读取统计，请重试。'; onError(error); }
    finally { if (!destroyed && attempt === serial) refresh.disabled = false; }
  }
  refresh.addEventListener('click', load, { signal: controller.signal });
  policy.addEventListener('submit', async event => {
    event.preventDefault(); if (!policy.reportValidity()) return; save.disabled = true;
    try { await request('/api/app-usage/settings', { method: 'PUT', body: { promptProbability: Number(input.value) / 100 }, signal: controller.signal }); if (!destroyed) message.textContent = '提醒概率已保存，新启动的客户端联网后生效。'; }
    catch (error) { if (!destroyed && error.name !== 'AbortError') onError(error); }
    finally { if (!destroyed) save.disabled = false; }
  }, { signal: controller.signal });
  load();
  return { refresh: load, setPlatform(value) { current = value; load(); }, destroy() { destroyed = true; serial++; controller.abort(); shell.remove(); } };
}
