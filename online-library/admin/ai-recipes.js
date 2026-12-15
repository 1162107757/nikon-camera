// Administrator-only catalog and moderation. No private sync or friend shares are requested here.
const base = '/api/ai-recipes';
const modes = { color: '参数调色', image: '生成新图' };
const states = { draft: '草稿', published: '已上架', withdrawn: '已下架', pending: '待审核', rejected: '已退回' };
const tabs = { items: '官方配方', categories: '分类管理', submissions: '投稿审核', reports: '举报处理' };
const date = value => value ? new Date(value).toLocaleString('zh-CN', { hour12: false }) : '—';
const revision = item => ({ expectedRevision: item?.revision ?? 0 });
const hasLive = item => Boolean(item?.publishedRevision);
const changed = item => hasLive(item) && item.revision > item.publishedRevision;
const safeId = id => {
  if (!/^[a-zA-Z0-9_-]{1,96}$/.test(id)) throw new Error('配方编号无效，请刷新列表。');
  return id;
};

export function sampleUrl(value, moduleUrl = import.meta.url) {
  // Use the current gateway and session even if a catalog was migrated from another host.
  if (typeof value !== 'string') return '';
  const root = new URL('../', moduleUrl);
  if (!['https:', 'http:'].includes(root.protocol) || root.username || root.password) return '';
  const prefix = root.pathname + 'api/ai-recipes/samples/';
  if (!value.startsWith(prefix) || !/^[a-zA-Z0-9_-]{1,96}\/[1-9]\d*\/(before|after)\.jpg$/.test(value.slice(prefix.length))) return '';
  return root.origin + value;
}

function el(tag, cls, text) {
  const node = document.createElement(tag);
  if (cls) node.className = cls;
  if (text != null) node.textContent = text;
  return node;
}

function action(label, run, cls = 'button secondary') {
  const node = el('button', cls, label);
  node.type = run ? 'button' : 'submit';
  if (run) node.addEventListener('click', run);
  return node;
}

function input(type, value = '', options = {}) {
  return Object.assign(el('input'), { type, value }, options);
}

function sortOrder(item) {
  return input('number', item?.sortOrder || 0, { min: -1000000, max: 1000000, required: true });
}

function select(label, options, initial) {
  const control = el('select');
  control.setAttribute('aria-label', label);
  for (const [value, title] of options) control.append(Object.assign(el('option', '', title), { value }));
  if (initial != null) control.value = String(initial);
  return control;
}

function field(title, control, hint) {
  const box = el('label', 'recipe-field');
  box.append(title, control);
  if (hint) box.append(el('small', 'muted', hint));
  return box;
}

function check(title, checked) {
  const node = el('label', 'recipe-check');
  const control = input('checkbox', '', { checked: Boolean(checked) });
  node.append(control, title);
  return { node, control };
}

function group(...children) {
  const row = el('div', 'recipe-grid');
  row.append(...children);
  return row;
}

function notice(alert = false) {
  const text = el('p', alert ? 'field-error' : 'recipe-note');
  text.setAttribute('role', alert ? 'alert' : 'status');
  return text;
}

function validateText(values) {
  if (values.some(value => /sk-[a-z0-9_-]{12,}|bearer\s+\S{8,}|(?:api[_ -]?key|authorization)\s*[:=]\s*\S+/i.test(value))) {
    throw new Error('检测到疑似密钥，请移除后再提交。');
  }
}

function photo(url, alt) {
  const image = el('img', 'recipe-photo');
  image.alt = alt;
  image.referrerPolicy = 'same-origin';
  image.addEventListener('error', () => image.replaceWith(el('p', 'community-reason', alt + '暂时无法显示，请重新加载。')), { once: true });
  image.src = url;
  return image;
}

function snapshot(item) {
  const box = el('section', 'recipe-snapshot');
  box.append(el('h3', '', item.name),
    el('p', 'community-detail-meta', [item.author, modes[item.mode], item.category, ...(item.tags || [])].filter(Boolean).join(' · ')));
  if (item.description) box.append(el('p', 'community-description', item.description));
  box.append(el('p', 'recipe-prompt', item.prompt));
  const images = [];
  if (item.beforeUrl || item.afterUrl) {
    const pair = group();
    for (const [value, label] of [[item.beforeUrl, '原图'], [item.afterUrl, '效果图']]) {
      const figure = el('figure');
      const url = sampleUrl(value);
      if (url) {
        const image = photo(url, label);
        images.push(image);
        figure.append(image);
      } else figure.append(el('p', 'field-error', '样片不可用'));
      figure.append(el('figcaption', 'muted', label));
      pair.append(figure);
    }
    box.append(pair);
  }
  return { box, images };
}

// Decode locally, then encode pixels only. Never upload a file name, EXIF or location.
async function jpeg(file) {
  if (file.type !== 'image/jpeg' || !file.size || file.size > 12 * 1024 * 1024) throw new Error('请选择不超过 12 MiB 的 JPEG 样片。');
  let bitmap;
  try { bitmap = await createImageBitmap(file); }
  catch { throw new Error('无法读取样片，请重新选择 JPEG 图片。'); }
  try {
    const canvas = el('canvas');
    let scale = Math.min(1, 1600 / Math.max(bitmap.width, bitmap.height));
    for (let attempt = 0; attempt < 4; attempt++, scale *= 0.75) {
      canvas.width = Math.max(1, Math.round(bitmap.width * scale));
      canvas.height = Math.max(1, Math.round(bitmap.height * scale));
      canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
      const bytes = canvas.toDataURL('image/jpeg', 0.86).split(',')[1];
      if (bytes && bytes.length * 0.75 <= 1024 * 1024) return bytes;
    }
    throw new Error('样片过大，请选择较小的 JPG 图片。');
  } finally { bitmap.close(); }
}

export function mountAiRecipes(container, { api, onError = () => false, embedded } = {}) {
  const controller = new AbortController();
  const { signal } = controller;
  const page = el('section', 'recipe-admin');
  const bar = el('nav', 'community-tabs');
  const body = el('div');
  const summary = notice(), error = notice(true);
  const dialogs = new Set();
  let active = embedded || 'items', ticket = 0, catalog = null;
  let status = active === 'submissions' ? 'pending' : '', category = '', mode = '', search = '', pageNo = 1;
  const request = (path, options) => api.request(base + path, { ...options, signal });
  const report = (err, node = error) => {
    if (!signal.aborted && !onError(err)) node.textContent = err.message || '操作未完成，请重试。';
  };

  if (!embedded) {
    const heading = el('div', 'page-heading');
    const intro = el('div');
    intro.append(el('h1', '', 'AI 配方'), el('p', '', '管理官方配方、分类和用户主动提交的作品。个人同步内容不在这里展示。'));
    heading.append(intro, action('刷新', () => load()));
    bar.setAttribute('aria-label', 'AI 配方管理');
    for (const [key, title] of Object.entries(tabs)) {
      const button = action(title, () => {
        active = key;
        status = key === 'submissions' ? 'pending' : '';
        category = mode = search = '';
        pageNo = 1;
        load();
      }, 'community-tab');
      bar.append(button);
    }
    page.append(heading, bar);
  }
  page.append(error, summary, body);
  container.replaceChildren(page);

  async function load(message = '') {
    const nonce = ++ticket;
    error.textContent = '';
    summary.textContent = message;
    for (const [index, tab] of [...bar.children].entries()) {
      tab.setAttribute('aria-current', Object.keys(tabs)[index] === active ? 'page' : 'false');
    }
    body.replaceChildren(el('p', 'muted', '正在读取…'));
    try {
      const result = await request('');
      if (nonce !== ticket || signal.aborted) return;
      if (Object.keys(tabs).some(key => !Array.isArray(result?.[key]))) throw new Error('配方目录格式错误，请检查后台版本。');
      catalog = result;
      render();
    } catch (err) {
      if (nonce !== ticket || signal.aborted) return;
      body.replaceChildren(action('重新读取', () => load()));
      report(err);
    }
  }

  function dialog(title) {
    const box = el('dialog', 'community-dialog recipe-dialog');
    const heading = el('div', 'community-dialog-heading');
    const close = action('关闭', () => box.close(), 'button quiet');
    heading.append(el('h2', '', title), close);
    box.setAttribute('aria-label', title);
    box.append(heading);
    page.append(box);
    dialogs.add(box);
    box.addEventListener('close', () => { dialogs.delete(box); box.remove(); }, { once: true });
    box.showModal();
    return box;
  }

  // All writes are explicit submissions with the revision that the administrator saw.
  function submit(box, form, label, run, message, danger = false) {
    const feedback = notice(true);
    const save = action(label, null, danger ? 'button danger' : 'button');
    form.append(feedback, save);
    box.append(form);
    let pending = false;
    box.addEventListener('cancel', event => { if (pending) event.preventDefault(); });
    form.addEventListener('submit', async event => {
      event.preventDefault();
      if (pending || signal.aborted || !form.reportValidity()) return;
      pending = true;
      const controls = [...box.querySelectorAll('button, input, textarea, select')].filter(control => !control.disabled);
      for (const control of controls) control.disabled = true;
      feedback.textContent = '';
      try {
        await run();
        if (signal.aborted) return;
        for (const current of [...dialogs]) current.close();
        load(message);
      } catch (err) {
        report(err, feedback);
      } finally {
        pending = false;
        for (const control of controls) control.disabled = false;
      }
    });
    return save;
  }

  function render() {
    const toolbar = el('div', 'toolbar recipe-tools');
    const list = el('div', 'community-list');
    const count = el('p', 'summary');
    count.setAttribute('aria-live', 'polite');
    const filter = (label, values, value, apply) => {
      const control = select(label, [['', label], ...values], value);
      control.addEventListener('change', () => { apply(control.value); pageNo = 1; draw(); });
      toolbar.append(control);
    };
    const query = input('search', search, { placeholder: '搜索名称、作者、标签或要求' });
    query.setAttribute('aria-label', '搜索配方');
    query.addEventListener('input', () => { search = query.value; pageNo = 1; draw(); });
    if (active !== 'categories') toolbar.append(query);
    if (active === 'items' || active === 'submissions') {
      if (category && !catalog.categories.some(row => row.name === category)) category = '';
      filter('全部模式', Object.entries(modes), mode, value => mode = value);
      filter('全部分类', catalog.categories.map(row => [row.name, row.name]), category, value => category = value);
      const options = active === 'items' ? ['draft', 'published', 'withdrawn'] : ['pending', 'published', 'rejected', 'withdrawn'];
      filter('全部状态', options.map(key => [key, states[key]]), status, value => status = value);
    }
    if (active === 'items') toolbar.append(action('新增配方', () => editItem(), 'button'));
    if (active === 'categories') toolbar.append(action('新增分类', () => editCategory(), 'button'));
    body.replaceChildren(toolbar, count, list);
    function draw() {
      const q = search.trim().toLowerCase();
      const rows = catalog[active].filter(row =>
        (!q || [row.name, row.author, row.prompt, row.category, row.description, row.reason, ...(row.tags || [])].join(' ').toLowerCase().includes(q)) &&
        (!mode || row.mode === mode) && (!category || row.category === category) && (!status || row.status === status));
      if (active === 'items' || active === 'categories') rows.sort((a, b) => a.sortOrder - b.sortOrder || a.name.localeCompare(b.name, 'zh-CN'));
      pageNo = Math.min(pageNo, Math.max(1, Math.ceil(rows.length / 20)));
      count.textContent = (tabs[active] + ' · ' + rows.length + ' 条') + (active === 'items' || active === 'categories' ? ' · 排序数值越小，展示越靠前' : '');
      list.replaceChildren(...rows.slice((pageNo - 1) * 20, pageNo * 20).map(renderRow));
      if (!rows.length) {
        const empty = el('div', 'empty-state');
        empty.append(el('h2', '', '暂无相关内容'), el('p', '', '可刷新列表或更改筛选条件。'));
        list.append(empty);
      }
      if (rows.length > 20) {
        const pagination = el('nav', 'pagination');
        const prev = action('上一页', () => { pageNo--; draw(); });
        const next = action('下一页', () => { pageNo++; draw(); });
        prev.disabled = pageNo === 1;
        next.disabled = pageNo * 20 >= rows.length;
        pagination.append(prev, el('span', 'muted', pageNo + ' / ' + Math.ceil(rows.length / 20)), next);
        list.append(pagination);
      }
    }
    draw();
  }

  function renderRow(row) {
    const item = el('article', 'community-row');
    const main = el('div', 'community-row-main');
    const actions = el('div', 'recipe-actions');
    const title = el('h2', '', row.name || '未命名配方');
    main.append(title);
    if (active === 'categories') {
      const associated = catalog.items.filter(value => value.category === row.name).length;
      main.append(el('p', 'community-detail-meta', (row.enabled ? '启用' : '已停用') + ' · 排序 ' + row.sortOrder + ' · ' + associated + ' 份官方配方'));
      actions.append(action('编辑分类', () => editCategory(row)));
    } else if (active === 'reports') {
      main.append(el('p', 'community-comment', row.reason), el('p', 'community-detail-meta', date(row.createdAt)));
      actions.append(action('处理举报', () => reviewReport(row)));
    } else {
      const cover = sampleUrl(row.afterUrl);
      if (cover) {
        const thumb = photo(cover, row.name + '效果图');
        thumb.className = 'community-thumb';
        thumb.loading = 'lazy';
        item.append(thumb);
      }
      const meta = active === 'items' ? ['排序 ' + row.sortOrder, row.recommended ? '推荐' : ''] : [row.author];
      const state = el('span', 'status ' + (hasLive(row) ? 'published' : ''), states[row.status] || row.status);
      const tags = el('div', 'community-tags');
      tags.append(state);
      if (changed(row)) tags.append(el('span', 'muted', '当前公开第 ' + row.publishedRevision + ' 版'));
      main.append(el('p', 'community-description recipe-clamp', row.prompt),
        el('p', 'community-meta', [modes[row.mode], row.category, ...meta, '修订 ' + row.revision, date(row.updatedAt)].filter(Boolean).join(' · ')), tags);
      if (active === 'items') {
        actions.append(action('编辑', () => editItem(row)), action('复制', () => editItem(row, true)),
          action('历史版本', () => history(row)));
        if (!hasLive(row) || changed(row)) actions.append(action('预览并发布', () => preview(row), 'button'));
        if (hasLive(row)) actions.append(action('下架', () => withdraw(row), 'button quiet'));
      } else actions.append(action('查看并审核', () => preview(row)));
    }
    item.append(main, actions);
    return item;
  }

  function editCategory(item) {
    const box = dialog(item ? '编辑分类' : '新增分类');
    const form = el('form');
    const name = input('text', item?.name || '', { maxLength: 24, required: true });
    const order = sortOrder(item);
    const enabled = check('启用分类', item?.enabled ?? true);
    form.append(group(field('分类名称', name), field('排序', order)), enabled.node,
      el('p', 'recipe-hint', '改名后分类标识保持不变。停用前请先迁移关联的公开配方或将其下架。'));
    submit(box, form, '保存分类', async () => {
      if (!name.value.trim()) throw new Error('请输入分类名称。');
      validateText([name.value]);
      await request('/categories', { method: 'POST', body: {
        ...(item ? { id: item.id } : {}), ...revision(item), name: name.value.trim(),
        sortOrder: order.valueAsNumber, enabled: enabled.control.checked,
      } });
    }, '分类已保存。');
    name.focus();
  }

  function editItem(source, copy = false) {
    const item = copy ? null : source;
    const box = dialog(item ? '编辑官方配方' : copy ? '复制为新配方' : '新增官方配方');
    const form = el('form');
    const name = input('text', copy ? source.name.slice(0, 21) + ' 副本' : source?.name || '', { required: true, maxLength: 24 });
    const type = select('修图模式', Object.entries(modes), source?.mode || 'color');
    type.disabled = Boolean(hasLive(item) || item?.status === 'withdrawn');
    const categories = catalog.categories.filter(row => row.enabled).map(row => [row.name, row.name]);
    const current = source?.category || '';
    const kind = select('主分类', [['', '请选择分类'], ...categories], categories.some(([value]) => value === current) ? current : '');
    kind.required = true;
    const tags = input('text', (source?.tags || []).join('、'), { placeholder: '用顿号或逗号分隔，最多三个' });
    const description = input('text', source?.description || '', { maxLength: 500 });
    const prompt = Object.assign(el('textarea'), { rows: 4, required: true, maxLength: 500, value: source?.prompt || '' });
    const style = select('缩略图风格', [], '');
    const order = sortOrder(source);
    const recommended = check('推荐给用户', item?.recommended);
    const hint = el('p', 'recipe-hint');
    const updateMode = () => {
      const labels = type.value === 'image'
        ? ['冬夜飘雪', '霓虹街头', '黑白电影', '日落暖光', '薄雾清晨', '蓝调时刻', '复古漏光', '灯影散景']
        : ['雨夜电影', '暖调胶片', '清透人像', '黑金夜色', '冷调街拍', '日系柔光', '浓郁风光', '低饱和'];
      style.replaceChildren(...labels.map((text, index) => Object.assign(el('option', '', text), { value: String(index) })));
      style.value = String(source?.style ?? 0);
      hint.textContent = type.value === 'image'
        ? '适合换光、加雪等画面变化，生成结果另存副本。'
        : '仅调整高光、阴影、色温和自然饱和度。请勿承诺换背景、改变构图等效果。';
    };
    type.addEventListener('change', updateMode);
    updateMode();
    form.append(field('配方名称', name),
      group(field('修图模式', type, type.disabled ? '如需更改模式，请复制为新配方。' : ''), field('主分类', kind)),
      hint, field('修图要求', prompt, '最多 500 字。请勿填写 API Key、账号或其他个人信息。'),
      field('简介（选填）', description), field('标签（选填）', tags),
      group(field('缩略图风格', style, '仅用于客户端预览。'), field('排序', order)), recommended.node);
    const before = input('file', '', { accept: 'image/jpeg' });
    const after = input('file', '', { accept: 'image/jpeg' });
    const remove = check('移除已有样片', false);
    const rights = check('我有权公开所选的两张样片', false);
    const previews = group();
    if (item?.beforeUrl && item?.afterUrl) {
      const urls = [sampleUrl(item.beforeUrl), sampleUrl(item.afterUrl)];
      if (urls.every(Boolean)) previews.append(photo(urls[0], '已有原图'), photo(urls[1], '已有效果图'));
    }
    const sample = el('details', 'community-versions');
    sample.append(el('summary', '', item?.afterUrl ? '查看或更换样片' : '添加对比样片（选填）'),
      el('p', 'recipe-hint', '原图与效果图须成对上传。仅限 JPEG，每张最多 12 MiB。保存前会压缩并去除元数据，照片内的人脸和文字仍可见。'),
      previews, group(field('原图', before), field('效果图', after)), rights.node);
    if (item?.afterUrl) sample.append(remove.node);
    if (copy && source?.afterUrl) sample.append(el('p', 'recipe-hint', '副本不自动包含原作样片。'));
    form.append(sample);
    const urls = new Map();
    const clearUrl = control => {
      if (urls.has(control)) URL.revokeObjectURL(urls.get(control));
      urls.delete(control);
    };
    for (const control of [before, after]) control.addEventListener('change', () => {
      rights.control.checked = false;
      remove.control.checked = false;
      clearUrl(control);
      if (control.files[0]?.type === 'image/jpeg') urls.set(control, URL.createObjectURL(control.files[0]));
      previews.replaceChildren(...[before, after].map((entry, i) => {
        const alt = i ? '效果图' : '原图';
        return urls.has(entry) ? photo(urls.get(entry), alt) : el('p', 'muted', '请选择' + alt);
      }));
    });
    box.addEventListener('close', () => { clearUrl(before); clearUrl(after); }, { once: true });
    const save = submit(box, form, '保存草稿', async () => {
      const labels = [...new Set(tags.value.split(/[,，、]/).map(value => value.trim()).filter(Boolean))];
      if (!name.value.trim() || !prompt.value.trim() || !kind.value) throw new Error('请填写名称、主分类和修图要求。');
      if (labels.length > 3 || labels.some(value => value.length > 24)) throw new Error('最多填写三个标签，每个标签不超过 24 字。');
      validateText([name.value, prompt.value, description.value, ...labels]);
      const values = {
        ...(item ? { id: item.id } : {}), ...revision(item),
        name: name.value.trim(), prompt: prompt.value.trim(), mode: type.value, style: Number(style.value),
        description: description.value.trim(), category: kind.value, tags: labels,
        sortOrder: order.valueAsNumber, recommended: recommended.control.checked,
      };
      if (before.files.length || after.files.length) {
        if (remove.control.checked) throw new Error('请取消移除样片，或清空新选的图片。');
        if (!before.files.length || !after.files.length) throw new Error('请同时选择原图和效果图。');
        if (!rights.control.checked) throw new Error('请确认有权公开所选样片。');
        values.beforeBase64 = await jpeg(before.files[0]);
        values.afterBase64 = await jpeg(after.files[0]);
      } else if (remove.control.checked) {
        values.beforeBase64 = values.afterBase64 = '';
      }
      await request('/items', { method: 'POST', body: values });
      status = category = mode = search = '';
      pageNo = 1;
    }, '草稿已保存。请核对预览后再发布，线上内容尚未改变。');
    if (!categories.length) {
      save.disabled = true;
      form.append(el('p', 'field-error', '请先到「分类管理」启用一个分类。'));
    }
    name.focus();
  }

  function itemPath(item, section = active) {
    return '/' + section + '/' + safeId(item.id);
  }

  async function history(item) {
    const box = dialog('历史版本');
    const body = notice();
    body.textContent = '读取历史版本…';
    box.append(body);
    try {
      const result = await request(itemPath(item) + '/history');
      if (!dialogs.has(box)) return;
      body.textContent = result.items.length ? '恢复只生成新草稿，审核后再发布。' : '还没有历史记录。';
      for (const entry of result.items) {
        const details = el('details', 'community-versions');
        details.append(el('summary', '', '修订 ' + entry.revision + (entry.revision === item.publishedRevision ? ' · 当前公开' : '') +
          ' · ' + (entry.actor || '系统') + ' · ' + date(entry.updatedAt)), snapshot(entry).box);
        if (entry.revision !== item.revision) {
          details.append(action('恢复为新草稿', () => {
            const confirm = dialog('恢复修订 ' + entry.revision + '？');
            const form = el('form');
            form.append(el('p', 'recipe-hint', '新草稿会替换当前草稿。线上版本继续展示，历史记录保留。'));
            submit(confirm, form, '确认恢复', () => request(itemPath(item) + '/rollback', {
              method: 'POST', body: { ...revision(item), version: entry.version },
            }), '已根据旧版本建立新草稿。');
          }));
        }
        box.append(details);
      }
    } catch (err) { report(err, body); }
  }

  async function preview(item) {
    const review = active === 'submissions';
    const box = dialog(review ? '审核投稿' : '预览发布内容');
    const current = snapshot(item);
    const path = itemPath(item);
    const content = el('div');
    const warning = notice(true);
    box.append(el('p', 'community-detail-meta', '本次修订 ' + item.revision + ' · ' + date(item.updatedAt)), current.box);
    if (review) {
      box.append(el('p', 'recipe-hint', item.consent === true ? '作者已确认授权公开全文和两张样片。' : '缺少公开授权。'));
      if (item.reason) box.append(el('p', 'community-reason', '上次处理说明 · ' + item.reason));
    } else {
      box.append(el('p', 'recipe-hint', '排序 ' + item.sortOrder + (item.recommended ? ' · 推荐' : '') + ' · 发布后用户可在 AI 配方中使用。'));
    }
    box.append(content, warning);
    const controls = el('div', 'recipe-actions');
    const ready = current.images.length === 2 && current.images.every(image => image.complete && image.naturalWidth);
    const approve = review && item.status === 'pending';
    const canPublish = approve || (!review && (!hasLive(item) || changed(item)));
    const verifyPhotos = review || Boolean(item.beforeUrl || item.afterUrl);
    let matched = !changed(item);
    const permit = () => (!review || item.consent === true) && matched &&
      (!verifyPhotos || current.images.length === 2 && current.images.every(image => image.complete && image.naturalWidth));
    let publish;
    if (canPublish) {
      const form = el('form');
      const label = review ? '审核通过并上架' : '确认发布';
      publish = submit(box, form, label, async () => {
        if (!permit()) throw new Error('请先核对授权、样片和当前线上版本。');
        await request(path + (review ? '/approve' : '/publish'), { method: 'POST', body: revision(item) });
      }, '已发布审核过的修订 ' + item.revision + '。');
      publish.disabled = !permit();
      if (verifyPhotos && !ready) {
        const note = el('p', 'recipe-hint', '样片均加载成功后可发布。');
        content.append(note);
        for (const image of current.images) image.addEventListener('load', () => {
          if (current.images.length === 2 && current.images.every(value => value.naturalWidth)) note.remove();
          publish.disabled = !permit();
        });
      }
    }
    if (approve) controls.append(action('退回修改', () => moderate(item, 'reject')));
    if (review && hasLive(item)) controls.append(action('下架投稿', () => moderate(item, 'withdraw'), 'button danger'));
    box.append(controls);
    if (review || changed(item)) {
      const history = el('div');
      history.append(el('p', 'recipe-hint', '正在读取历史修订…'));
      content.append(history);
      try {
        const result = await request(path + '/history');
        if (!dialogs.has(box)) return;
        const live = result.items.find(entry => entry.revision === item.publishedRevision);
        history.replaceChildren();
        if (changed(item)) {
          if (!live) throw new Error('未找到当前公开版，无法比较，请刷新。');
          history.append(el('h4', '', '当前公开版 · 修订 ' + live.revision), snapshot(live).box);
          matched = true;
          if (publish) publish.disabled = !permit();
        }
        if (review) {
          for (const entry of result.items.filter(row => row.revision !== item.revision && row !== live)) {
            const details = el('details', 'community-versions');
            details.append(el('summary', '', '历史修订 ' + entry.revision + ' · ' + date(entry.updatedAt)), snapshot(entry).box);
            history.append(details);
          }
        }
      } catch (err) {
        history.replaceChildren();
        report(err, warning);
      }
    }
  }

  function withdraw(item) {
    const box = dialog('下架官方配方？');
    const form = el('form');
    form.append(el('p', 'recipe-hint', '「' + item.name + '」会从在线目录移除。用户已另存的副本不受影响。'));
    submit(box, form, '确认下架', () => request(itemPath(item, 'items') + '/withdraw', {
      method: 'POST', body: revision(item),
    }), '已下架官方配方。', true);
  }

  function moderate(item, decision) {
    const reject = decision === 'reject';
    const box = dialog(reject ? '退回修改' : '下架投稿');
    const form = el('form');
    const reason = Object.assign(el('textarea'), { required: true, maxLength: 500, rows: 4 });
    form.append(el('p', 'recipe-hint', '「' + item.name + '」· 修订 ' + item.revision),
      field('处理说明', reason, reject && hasLive(item) ? '退回本次修订不影响原先公开的版本。' : '请向作者说明处理原因。'));
    submit(box, form, reject ? '确认退回' : '确认下架', () => {
      if (!reason.value.trim()) throw new Error('请填写处理说明。');
      return request(itemPath(item, 'submissions') + '/' + decision, {
        method: 'POST', body: { ...revision(item), reason: reason.value.trim() },
      });
    }, reject ? '投稿已退回。' : '已下架投稿。', true);
    reason.focus();
  }

  function reviewReport(item) {
    const box = dialog('处理举报');
    const form = el('form');
    const section = item.source === 'official' ? 'items' : 'submissions';
    const submission = catalog[section].find(row => row.id === item.submissionId);
    form.append(el('h3', '', item.name || '配方举报'), el('p', 'recipe-prompt', item.reason));
    const reason = Object.assign(el('textarea'), { required: true, maxLength: 500, rows: 3 });
    const live = el('div');
    form.append(live);
    if (submission) {
      live.textContent = '正在核对被举报的版本…';
      request(itemPath(submission, section) + '/history').then(result => {
        if (!dialogs.has(box)) return;
        const reported = result.items.find(entry => entry.revision === item.revision);
        const current = result.items.find(entry => entry.revision === submission.publishedRevision);
        if (!reported) throw new Error('被举报的版本不可用，请刷新。');
        live.replaceChildren(el('p', 'recipe-hint', '被举报版 · 修订 ' + reported.revision), snapshot(reported).box);
        if (!current) {
          live.append(el('p', 'recipe-hint', '相关作品已不在公开列表中。'));
          return;
        }
        if (current !== reported) live.append(el('p', 'recipe-hint', '当前公开版 · 修订 ' + current.revision), snapshot(current).box);
        live.append(action('下架当前公开版', () => section === 'items' ? withdraw(submission) : moderate(submission, 'withdraw'), 'button danger'));
      }).catch(err => report(err, live));
    } else live.append(el('p', 'recipe-hint', '相关作品已不在公开列表中。'));
    form.append(field('处理说明', reason, '标记已处理仅关闭举报。如需下架，请先下架投稿，再记录处理结果。'));
    submit(box, form, '标记已处理', () => {
      if (!reason.value.trim()) throw new Error('请输入处理说明。');
      return request(itemPath(item) + '/resolve', { method: 'POST', body: { reason: reason.value.trim() } });
    }, '举报已处理。');
  }

  load();
  return {
    refresh: () => load(),
    destroy() {
      controller.abort();
      for (const box of [...dialogs]) box.close();
      page.remove();
    },
  };
}
