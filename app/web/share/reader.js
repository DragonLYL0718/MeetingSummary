import { decryptSummary, parseFragment } from './crypto.mjs';

const english = {
  readOnly: 'Read only', loading: 'Opening summary…', password: 'Password',
  protected: 'Password required', prompt: 'Enter the password you received with the meeting link.',
  open: 'Open summary', retry: 'Try again', wrong: 'Check your password and the full link.',
  unavailable: 'Summary unavailable', expired: 'This link has expired, was revoked or no longer exists.',
  network: 'The sharing service is temporarily unavailable. Please try again later.',
  invalid: 'Check that you copied the entire link, including the part after #.',
  unsupported: 'Open this link in a modern browser using HTTPS.',
  title: 'Meeting summary', updated: 'Updated', expires: 'Expires',
  points: 'Key points', decisions: 'Decisions', actions: 'To-dos', openQuestions: 'Open questions',
  done: 'Completed', pending: 'Open',
};
const chinese = {
  readOnly: '只读', loading: '正在打开总结…', password: '访问密码',
  protected: '请输入访问密码', prompt: '使用分享者提供的密码查看会议总结。',
  open: '查看总结', retry: '重试', wrong: '请检查访问密码和链接是否正确。',
  unavailable: '无法打开总结', expired: '链接已过期、已撤销或不存在。',
  network: '分享服务暂时不可用，请稍后重试。',
  invalid: '请检查链接是否完整，包括 # 后的内容。',
  unsupported: '请使用支持 HTTPS 的新版浏览器打开此链接。',
  title: '会议总结', updated: '更新于', expires: '有效期至',
  points: '要点', decisions: '决议', actions: '待办事项', openQuestions: '待确认的问题',
  done: '已完成', pending: '未完成',
};

const tr = lang => /^zh\b/i.test(lang) ? chinese : english;
const ui = tr(navigator.language);
const select = selector => document.querySelector(selector);
const api = select('meta[name="share-api"]').content;
const link = parseFragment(location.hash);
const form = select('form');
const input = select('#password');
const submit = select('#open');
const retry = select('#retry');
const article = select('article');
document.documentElement.lang = ui === chinese ? 'zh-Hans' : 'en';
retry.textContent = ui.retry;
select('#prompt').textContent = ui.password;
submit.textContent = ui.open;

function status(title, message = '', canRetry = false) {
  select('#status').textContent = title;
  select('#message').textContent = message;
  retry.hidden = !canRetry;
  input.value = '';
  form.hidden = true;
}

function askPassword(wrong) {
  status(ui.protected, ui.prompt);
  form.hidden = false;
  select('#error').textContent = wrong ? ui.wrong : '';
  input.focus();
}

// Summary text, labels and metadata are untrusted. Never interpret HTML.
function add(parent, tag, text, className) {
  const node = document.createElement(tag);
  if (typeof text === 'string') node.textContent = text;
  if (className) node.className = className;
  parent.append(node);
  return node;
}

function inline(node, text) {
  node.dir = 'auto';
  let offset = 0;
  // Same supported spans as MarkdownBody. Unrecognised syntax, links and
  // images remain plain text and cannot issue requests from the reader.
  for (const match of text.matchAll(/`[^`]+`|\*\*[^*]+\*\*|__[^_]+__|~~[^~]+~~|\*[^*]+\*/g)) {
    node.append(text.slice(offset, match.index));
    const span = match[0];
    const tag = span.startsWith('`') ? 'code' : span.startsWith('~~') ? 's'
      : span.startsWith('**') || span.startsWith('__') ? 'strong' : 'em';
    const n = tag === 'code' || tag === 'em' ? 1 : 2;
    add(node, tag, span.slice(n, -n));
    offset = match.index + span.length;
  }
  node.append(text.slice(offset));
}

function taskRow(item, row, strings, formatted = false) {
  const mark = add(item, 'span', row.done ? '✓' : '', row.done ? 'check done' : 'check');
  mark.setAttribute('role', 'img');
  mark.setAttribute('aria-label', row.done ? strings.done : strings.pending);
  const task = add(item, 'div');
  const body = add(task, row.done ? 's' : 'span', formatted ? '' : row.text);
  body.dir = 'auto';
  if (formatted) inline(body, row.text);
  const details = [row.owner, row.due].filter(Boolean);
  if (details.length) add(task, 'small', details.join(' · '));
}

function renderBlocks(doc, blocks, strings) {
  const body = add(doc, 'div', '', 'markdown');
  let list;
  for (const block of blocks) {
    if (typeof block.text !== 'string') throw new Error('Invalid summary');
    if (block.kind !== 'task') list = null;
    switch (block.kind) {
      case 'heading':
        if (![1, 2, 3, 4, 5, 6].includes(block.level)) throw new Error('Invalid heading');
        inline(add(body, 'h' + block.level), block.text);
        break;
      case 'task':
        list ??= add(body, 'ul', '', 'actions');
        taskRow(add(list, 'li'), block, strings, true);
        break;
      case 'code': add(body, 'pre', block.text); break;
      case 'rule': add(body, 'hr'); break;
      case 'quote': inline(add(body, 'blockquote'), block.text); break;
      case 'list': {
        const line = add(body, 'div', '', 'bullet');
        add(line, 'span', block.marker);
        inline(add(line, 'span'), block.text);
        break;
      }
      default: inline(add(body, 'p'), block.text);
    }
  }
}

function renderSections(doc, data, strings) {
  const { title, tldr, labels } = data;
  add(doc, 'h1', title || strings.title).dir = 'auto';
  if (tldr) add(doc, 'p', tldr, 'overview').dir = 'auto';
  for (const field of ['points', 'decisions', 'actions', 'openQuestions']) {
    const rows = data[field];
    if (!Array.isArray(rows) || !rows.length) continue;
    const section = add(doc, 'section');
    add(section, 'h2', labels?.[field] || strings[field]).dir = 'auto';
    const list = add(section, 'ul', '', field);
    for (const row of rows) {
      const item = add(list, 'li');
      if (field === 'actions') {
        taskRow(item, row, strings);
      } else {
        add(item, 'span', field === 'openQuestions' ? row : row.text).dir = 'auto';
        if (row.ref) add(item, 'span', row.ref, 'ref');
      }
    }
  }
}

function render(data, envelope) {
  const { lang, title, blocks, labels } = data;
  if (typeof title !== 'string' || typeof lang !== 'string') throw new Error('Invalid summary');
  const strings = tr(lang);
  const locale = strings === chinese ? 'zh-Hans' : 'en';
  const format = new Intl.DateTimeFormat(locale, { dateStyle: 'medium', timeStyle: 'short' });
  const doc = document.createDocumentFragment();
  const meta = add(doc, 'div', '', 'meta');
  add(meta, 'span', strings.updated + ' ' + format.format(envelope.updatedAt));
  if (envelope.expiresAt) add(meta, 'span', (labels?.expires || strings.expires) + ' ' + format.format(envelope.expiresAt));

  if (Array.isArray(blocks)) renderBlocks(doc, blocks, strings);
  else renderSections(doc, data, strings);
  article.lang = /^[a-z]{2,3}(-[a-z0-9]{2,8})*$/i.test(lang) ? lang : locale;
  article.dir = /^(ar|he|fa|ur)\b/i.test(lang) ? 'rtl' : 'ltr';
  article.replaceChildren(doc);
  select('#readonly').textContent = strings.readOnly;
  select('#readonly').hidden = false;
  select('#gate').hidden = true;
  form.hidden = true;
  article.hidden = false;
  window.scrollTo(0, 0);
}

async function open(password) {
  if (!link) return status(ui.unavailable, ui.invalid);
  if (!globalThis.crypto?.subtle) return status(ui.unavailable, ui.unsupported);

  // Check revocation and expiry again at unlock, even if the tab has been idle.
  let envelope;
  try {
    const response = await fetch(api + link.id, {
      cache: 'no-store', credentials: 'omit', redirect: 'error',
      referrerPolicy: 'no-referrer', signal: AbortSignal.timeout(20000),
    });
    if ([404, 410].includes(response.status)) return status(ui.unavailable, ui.expired);
    if (!response.ok) throw new Error('Unavailable');
    envelope = await response.json();
  } catch {
    return status(ui.unavailable, ui.network, true);
  }

  if (envelope.salt && !password) return askPassword(false);
  let data;
  try {
    data = await decryptSummary(link, envelope, password);
  } catch {
    return envelope.salt ? askPassword(true) : status(ui.unavailable, ui.invalid);
  }
  try {
    render(data, envelope);
  } catch {
    status(ui.unavailable, ui.invalid);
  }
}

form.addEventListener('submit', async event => {
  event.preventDefault();
  if (submit.disabled) return;
  submit.disabled = true;
  submit.textContent = ui.loading;
  const password = input.value;
  input.value = '';
  await open(password);
  submit.textContent = ui.open;
  submit.disabled = false;
});
retry.addEventListener('click', () => {
  status(ui.loading);
  open();
});
window.addEventListener('hashchange', () => location.reload());
window.addEventListener('pageshow', event => {
  if (event.persisted) location.reload();
});
status(ui.loading);
open();
