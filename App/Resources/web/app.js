// carTerm on a phone (technical-design.md §21): the Mac's tabs, and what one of them shows.
import { Screen } from './screen.js';
import { Typing } from './typing.js';
import { Viewer } from './pictures.js';
import { Keyboard } from './keyboard.js';
import { Talk } from './talk.js';
import { Hand, Pinch } from './hand.js';

const words = {
  zh: {
    colon: '：',
    tabs: n => `carTerm · ${n} 个标签页`, waiting: '在等你', others: '其他标签页', all: '标签页', here: '设备上开的', macs: 'Mac 上的', readOnly: '只读', ms: n => `${n} ms`,
    reconnecting: '正在重新连接…', offline: '连不上 Mac。carTerm 开着吗？手机和 Mac 的 Tailscale 都连上了吗？', noTabs: 'Mac 上没有打开的标签页',
    pick: '从左边选一个标签页', gone: '这个标签页已经关闭', loading: '正在取画面…', fetching: '正在取更早的内容…', begins: '对话从这里开始', compacted: '对话在这里压缩过',
    loadingPicture: '正在取图片…', noPicture: '取不到这张图片',
    width: '长行', fold: '在这里折行', likeMac: '和 Mac 一样', size: '字号',
    hosts: '主机', list: '标签页列表', terminal: '终端', add: '新建标签页', rename: '改名…', renameTitle: '标签页的名字', automatic: '留空则自动取名', again: '重新连接', copy: '复制标签页', close: '关闭标签页',
    closing: t => `关闭“${t}”？`, ends: '里面正在运行的程序会结束。', leads: '打开这个网址？', really: (said, to) => `文字写的是：${said}\n实际通向：${to}`, openIt: '打开', cancel: '取消', done: '完成', closeIt: '关闭',
    write: '输入，写好再发送', send: '发送并回车', only: '只打进去，不回车', paste: '粘贴', keyboard: '键盘', hideKeyboard: '收起键盘',
    keys: { escape: '退出', tab: 'Tab', ctrl: 'Control', shift: 'Shift', arrows: '方向键', enter: '回车', detach: '断开 tmux 会话' },
    pair: '配对这台设备', how: '在 Mac 上打开 carTerm 的 设置 ▸ 网页访问，点“配对新设备”，把那里显示的 6 位数字输入到这里。',
    wrong: '数字不对，再看一下', none: '这组数字已经失效，请在 Mac 上再点一次“配对新设备”', failed: '没有连上 Mac，请再试一次',
    home: '想要没有地址栏的整屏画面：先点分享按钮，选“添加到主屏幕”，再从主屏幕的图标打开并配对。图标和浏览器要各配对一次。',
  },
  en: {
    colon: ': ',
    tabs: n => `carTerm · ${n} tab${n === 1 ? '' : 's'}`, waiting: 'Waiting for you', others: 'Other tabs', all: 'Tabs', here: 'Opened on a device', macs: 'On the Mac', readOnly: 'view only', ms: n => `${n} ms`,
    reconnecting: 'Reconnecting…', offline: 'The Mac cannot be reached. Is carTerm open, and Tailscale on at both ends?', noTabs: 'No tabs are open on the Mac',
    pick: 'Choose a tab on the left', gone: 'This tab has been closed', loading: 'Getting the screen…', fetching: 'Getting what came before…', begins: 'The conversation begins here', compacted: 'The conversation was compacted here',
    loadingPicture: 'Getting the picture…', noPicture: 'This picture cannot be shown',
    width: 'Long lines', fold: 'Fold them here', likeMac: 'Same as on the Mac', size: 'Text size',
    hosts: 'Hosts', list: 'List of tabs', terminal: 'Terminal', add: 'New tab', rename: 'Rename…', renameTitle: 'Name of the tab', automatic: 'Empty: named automatically', again: 'Reconnect', copy: 'Duplicate tab', close: 'Close tab',
    closing: t => `Close “${t}”?`, ends: 'The program running in it will end.', leads: 'Open this address?', really: (said, to) => `The text says: ${said}\nIt leads to: ${to}`, openIt: 'Open', cancel: 'Cancel', done: 'Done', closeIt: 'Close',
    write: 'Write here, then send', send: 'Send, with Return', only: 'Type it, without Return', paste: 'Paste', keyboard: 'Keyboard', hideKeyboard: 'Hide keyboard',
    keys: { escape: 'Escape', tab: 'Tab', ctrl: 'Control', shift: 'Shift', arrows: 'Arrow keys', enter: 'Return', detach: 'Detach tmux Session' },
    pair: 'Pair this device', how: 'On the Mac, open carTerm’s Settings ▸ Web Access, click “Pair New Device”, and enter the 6 digits shown there.',
    wrong: 'Those are not the digits', none: 'These digits are no longer valid: click “Pair New Device” on the Mac again', failed: 'The Mac could not be reached; try again',
    home: 'For a full screen without the address bar: tap Share, choose “Add to Home Screen”, then open and pair from the icon. The icon and the browser are paired separately.',
  },
};
let W = words[navigator.language.startsWith('zh') ? 'zh' : 'en'];

const $ = id => document.getElementById(id);
const el = (tag, name, text) => { const e = document.createElement(tag); if (name) e.className = name; if (text != null) e.textContent = text; return e; };
const svg = (box, name, ...shapes) => {
  const make = (tag, a) => { const e = document.createElementNS('http://www.w3.org/2000/svg', tag); for (const k in a) e.setAttribute(k, a[k]); return e; };
  const s = make('svg', { viewBox: box, class: name });
  s.append(...shapes.map(([tag, a]) => make(tag, a)));
  return s;
};

const wide = matchMedia('(min-width: 700px) and (min-height: 500px)');
const short = Math.min(screen.width, screen.height), phone = short < 600;
// A tablet held upright: too narrow for the list and a terminal beside each other.
const upright = matchMedia('(min-width: 700px) and (max-width: 999px) and (min-height: 500px)');
const kept = {
  get(k, or) { try { return JSON.parse(localStorage.getItem(k)) ?? or; } catch { return or; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch { /* a private window */ } },
};

const screen_ = new Screen($('scroll'), $('sheet'));
const state = {
  tabs: [], hosts: [], mac: '', tab: null, latency: null, online: false,
  // Lines longer than this screen: folded, or all as on the Mac, in small letters (§21.4).
  view: kept.get('view', 'fold'), size: kept.get('size', phone ? 12 : short < 800 ? 16 : 15),  // A point is smaller on an iPad mini.
  // The list on a tablet: beside the terminal, as it was left; upright over it, only to choose.
  beside: kept.get('list', true), over: false,
  // The tabs in this device's own order, by their ids (§21.9); the one whose menu is open.
  order: kept.get('order', []), held: null,
  // Of single tabs: what was chosen for a full-screen program; the size of text it was given by
  // two fingers.
  views: new Map(), zooms: new Map(),
};
const HISTORY = 2000;

// MARK: The connection

let ws = null, tries = 0, retry = 0, pinger = 0, stream = 0, picture = null, order = Promise.resolve(), lines = HISTORY, grid = null;
const say = m => { if (ws?.readyState !== 1) return false; ws.send(JSON.stringify(m)); return true; };
const typing = new Typing({
  // For the tab on the screen; the view goes to where it is typed.
  say: m => { screen_.follow(); return say({ stream, ...m }); },
  words: () => W, wide, lost: () => ws?.close(), moved: () => screen_.later(), risen: () => keyboard.gone(),
});
const keyboard = new Keyboard({
  screen: screen_, kept: kept, key: k => typing.say({ t: 'key', key: k }), text: t => typing.direct(t),
  may: () => { const t = tab(); return !!t && !t.readOnly && !t.over && !$('app').hidden && !document.querySelector('dialog[open]'); },
});
screen_.onDraw = () => { keyboard.place(); lay(); };
const talk = new Talk(screen_, m => !!state.tab && say({ tab: state.tab, ...m }), () => W);
screen_.onRest = () => talk.look();
const tab = () => state.tabs.find(t => t.id === state.tab);
const hand = new Hand(screen_, { on: () => !!tab()?.loose && !tab().readOnly, turns: () => $('past').hidden, wheel: (n, c) => say({ t: 'wheel', stream, lines: n, col: c.column, row: c.row }) });
new Pinch(screen_, {
  range: () => grid && !screen_.wide ? [Math.max(4, Math.min(fitting(grid.cols), across(grid.cols))), 28] : null,
  done: size => { const fit = fitting(grid.cols); if (Math.abs(size - fit) < .3) { state.zooms.delete(state.tab); if (size !== fit) place(); } else state.zooms.set(state.tab, size); },
});
// Safari enlarges the whole page otherwise, whatever the style sheet says.
document.addEventListener('gesturestart', e => e.preventDefault());
setInterval(() => { if (state.tab && state.online && !document.hidden) talk.look(); }, 500);

function connect() {
  clearTimeout(retry);
  if (document.hidden || (ws && ws.readyState < 2)) return;
  const s = ws = new WebSocket(location.origin.replace(/^http/, 'ws') + '/ws');
  s.binaryType = 'arraybuffer';
  // A phone that has just woken may wait long for an old network.
  const patience = setTimeout(() => s.readyState === 0 && s.close(), 6000);
  s.onopen = () => {
    clearTimeout(patience);
    tries = 0; state.online = true; lastHeard = performance.now();
    ping(); clearInterval(pinger); pinger = setInterval(ping, 5000);
    if (screen_.stick) lines = HISTORY;
    if (state.tab) open();
    show();
  };
  s.onmessage = m => {
    if (s !== ws) return;
    lastHeard = performance.now();
    if (typeof m.data === 'string') heard(JSON.parse(m.data), s); else order = order.then(() => bytes(new Uint8Array(m.data), s)).catch(e => console.error(e));
  };
  s.onclose = async () => {
    clearTimeout(patience);
    if (s !== ws) return;
    ws = null; state.online = false; state.latency = null; clearInterval(pinger);
    typing.cut();
    if (document.hidden) return;
    // Not let in any more? Refused and unreachable look the same from here.
    const known = await session();
    if (known && !known.paired) return askToPair();
    show();
    clearTimeout(retry);
    retry = setTimeout(connect, Math.min(8000, 300 * 2 ** tries++));
    if (tries > 3 && !state.tabs.length) offline();
  };
}

let sent = 0, number = 0, lastHeard = 0;
function ping() {
  // Nothing heard since the last but one: this connection is dead, whatever the browser thinks.
  if (sent && performance.now() - lastHeard > 11000) { ws?.close(); return; }
  sent = performance.now(); say({ t: 'ping', n: ++number });
}

async function session() {
  try {
    const a = await fetch('/api/session', { cache: 'no-store', signal: AbortSignal.timeout?.(6000) });
    return a.ok ? await a.json() : null;
  } catch { return null; }
}

function heard(m, s) {
  switch (m.t) {
    case 'tabs':
      state.tabs = m.tabs; state.hosts = m.hosts; state.mac = m.mac;
      paintPage(m.colors);
      if (!own) screen_.setColors(m.colors.terminal);
      $('app').hidden = false; $('pair').hidden = true;
      show();
      lay();
      if (state.held && !state.tabs.some(t => t.id === state.held)) showMenu(false);
      break;
    case 'screen': order = order.then(() => { if (s === ws) picture = m; }); break;
    case 'gone': if (m.stream === stream) leave(state.tab === shut ? undefined : W.gone); break;
    case 'opened': choose(m.tab); break;
    case 'picture': if (m.n === asked && $('picture').open) m.name ? viewer.show('/api/picture/' + m.name, W.noPicture) : viewer.failed(W.noPicture); break;
    case 'past': talk.heard(m); break;
    case 'typed': typing.answered(m.n, m.ok); break;
    case 'pong': if (m.n === number) { state.latency = Math.round(performance.now() - sent); showLatency(); } break;
  }
}

let own = false, shut = null;
async function bytes(b, s) {
  if (s !== ws || b[1] !== stream) return;
  let data = b.subarray(2);
  const done = () => { if (s === ws) say({ t: 'ack', stream: b[1], bytes: b.length - 2 }); };
  if (b[0] === 0) return screen_.write(data, done);
  if (b[0] === 2) data = new Uint8Array(await new Response(new Blob([data]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).arrayBuffer());
  const p = picture;
  if (!p || s !== ws || b[1] !== stream) return;
  own = !!p.colors;
  if (p.colors) screen_.setColors(p.colors);
  grid = { cols: p.cols, rows: p.rows };
  place();
  screen_.earlier.textContent = W.fetching;
  screen_.show(data, p.cols, p.rows, p.more, lines, () => { $('none').textContent = ''; $('view').classList.remove('old'); done(); });
}

// What this screen has room for, with the keyboard down and nothing written: a tab opened on a
// device is as large as that (§22.5).
const bare = {};
let full = {};
function room() {
  const app = $('app'), was = app.className, width = innerWidth, up = app.classList.contains('up');
  app.classList.add('showing'); app.classList.remove('only', 'over');
  const under = $('under').offsetHeight;
  if (!up) full = { width, height: app.clientHeight };
  if (!up && $('strip').hidden && !$('text').value && ($('compose').hidden || wide.matches)) bare[width] = under;
  const high = (up && full.width !== width ? document.documentElement.clientHeight : full.height) - $('bar').offsetHeight - (bare[width] ?? under);
  const r = { cols: screen_.columnsAt(state.size), rows: Math.floor((high - 4) / Screen.row(state.size)) };
  app.className = was;
  screen_.measure(screen_.fontSize);
  return { cols: Math.min(500, Math.max(20, r.cols)), rows: Math.min(300, Math.max(5, r.rows)) };
}
let told = '';
function tell() {
  if (!tab()?.loose) return;
  const r = room(), s = JSON.stringify(r);
  if (s !== told && say({ t: 'size', stream, ...r })) told = s;
}

// Whether long lines are folded in the tab. One that sets its screen by rows and columns is
// shown as on the Mac unless something else was chosen for it; the choice for all others holds
// for all of them.
const single = t => !!t.whole && screen_.full;
function folds() {
  const t = tab();
  return !t || !!t.loose || (single(t) ? state.views.get(t.id) ?? 'mac' : state.view) === 'fold';
}
function place() {
  const f = folds();
  screen_.wide = f ? screen_.columnsAt(state.size) : 0;
  screen_.fromTop = !!tab()?.whole;
  screen_.setSize(f ? state.size : state.zooms.get(state.tab) ?? fitting(grid.cols));
  talk.size(state.size);
}
// The program is another one now.
function lay() { if (state.tab && grid && screen_.term && folds() !== screen_.wide > 0) place(); }

// The Mac's lines, in letters small enough for this width; what is too small to read is scrolled
// sideways instead.
const across = cols => { const room = $('scroll').clientWidth - 2 * Screen.margin, w = screen_.measure(20).w / 20; screen_.measure(screen_.fontSize); return Math.floor(room / cols / w * 4) / 4; };
const fitting = cols => Math.max(phone ? 7 : 11, Math.min(16, across(cols)));

// MARK: A tab

function open() {
  if (!state.tab) return;
  stream = (stream + 1) & 255; picture = null;
  const r = room();
  told = JSON.stringify(r);
  say({ t: 'open', stream, tab: state.tab, lines, ...r });
}

function choose(id) {
  state.over = false;
  showMenu(false);
  if (state.tab === id) return showList();
  if (!wide.matches && !$('app').classList.contains('showing')) history.pushState({ tab: id }, '');
  state.tab = id; lines = HISTORY; own = false; grid = null;
  screen_.clear(); talk.clear();
  $('none').textContent = W.loading;
  $('app').classList.add('showing');
  show();
  open();
  keyboard.take();
}

function leave(why) {
  say({ t: 'close' });
  stream = (stream + 1) & 255;
  state.tab = null; own = false;
  screen_.clear(); talk.clear();
  showMenu(false);
  $('none').textContent = why ?? W.pick;
  $('app').classList.remove('showing');
  if (wide.matches) return show();
  if (history.state?.tab) history.back();
  show();
}

addEventListener('popstate', () => { if (state.tab && !wide.matches && !history.state?.tab) leave(); });
$('back').onclick = () => (history.state?.tab ? history.back() : leave());

// Without a tab there is nothing but the list.
function showList(on) {
  if (on != null && upright.matches) state.over = on;
  else if (on != null) { state.beside = on; kept.set('list', on); }
  const away = !!state.tab && !(upright.matches ? state.over : state.beside);
  $('app').classList.toggle('away', away);
  $('side').ariaExpanded = !away;
  $('side').classList.toggle('waits', state.tabs.some(t => t.state === 'blocked' && t.id !== state.tab));
}
$('side').onclick = () => showList($('app').classList.contains('away'));
$('shade').onclick = () => showList(false);
upright.addEventListener('change', () => { state.over = false; showList(); });
// At once in the new width, not after the wait below.
$('list').addEventListener('transitionend', e => { if (e.target === $('list') && state.tab && grid) place(); });

// From the left edge to the right: back, on a tablet the list. iOS does so itself in Safari, and then ends the touch;
// not in a page opened from the home screen.
let edge = null;
$('view').addEventListener('touchstart', e => { const t = e.touches[0]; edge = e.touches.length === 1 && t.clientX < 24 && (!wide.matches || $('app').classList.contains('away')) ? t : null; }, { passive: true });
$('view').addEventListener('touchcancel', () => { edge = null; });
$('view').addEventListener('touchend', e => { const t = e.changedTouches[0], from = edge; edge = null; if (from && t.clientX - from.clientX > 70 && Math.abs(t.clientY - from.clientY) < 60) wide.matches ? showList(true) : $('back').click(); });
screen_.onEarlier = () => { lines = Math.min(50000, lines * 5); open(); };

// Turned, or a keyboard has come.
let turning = 0;
new ResizeObserver(() => {
  clearTimeout(turning);
  turning = setTimeout(() => {
    if (state.tab && grid) { place(); tell(); }
  }, 200);
}).observe($('scroll'));

document.addEventListener('visibilitychange', () => {
  if (document.hidden) {
    // iOS cuts the line soon after anyway.
    say({ t: 'close' });
    clearInterval(pinger);
    const s = ws; ws = null; state.online = false; s?.close();
    typing.cut();
  } else { tries = 0; $('view').classList.toggle('old', !!state.tab); show(); connect(); }
});
addEventListener('online', () => { tries = 0; connect(); });

// MARK: What is shown

function paintPage(c) {
  const s = document.documentElement.style, ui = c.ui;
  for (const k in ui) s.setProperty('--' + k, ui[k]);
  document.querySelector('meta[name=theme-color]').content = ui.panel;
  s.colorScheme = c.dark ? 'dark' : 'light';
}

function show() {
  const tabs = sorted(), waiting = tabs.filter(t => t.state === 'blocked'), others = tabs.filter(t => t.state !== 'blocked'), here = others.filter(t => t.loose), macs = others.filter(t => !t.loose);
  $('mac').textContent = state.mac || 'carTerm';
  showLatency();
  const parts = [];
  const group = (title, l) => { if (l.length) { const g = el('div', l.length > 1 ? 'group' : 'group one'); g.append(el('h3', '', title), ...l.map((t, i) => row(t, i === l.length - 1))); parts.push(g); } };
  group(W.waiting, waiting);
  group(W.here, here);
  group(here.length ? W.macs : waiting.length ? W.others : W.all, macs);
  if (!state.tabs.length && state.mac) parts.push(el('h3', '', W.noTabs));
  if (state.hosts.length) parts.push(el('h3', '', W.hosts), ...state.hosts.map((h, i) => host(h, i === state.hosts.length - 1)));
  const sign = JSON.stringify([tabs, state.hosts, state.tab, state.held, W === words.zh]);
  // Not under a finger: the row that is held or pulled would be gone.
  if (sign !== shown && !press) { shown = sign; const y = $('tabs').scrollTop; $('tabs').replaceChildren(...parts); $('tabs').scrollTop = y; }
  const t = tab();
  if (t) $('title').textContent = t.title;
  showList();
  typing.look(t, state.online);
  $('bar').style.visibility = state.tab ? '' : 'hidden';
  if (!state.tab && !$('none').textContent) $('none').textContent = W.pick;
}
let shown = '';

function showLatency() {
  const now = state.latency != null ? ' · ' + W.ms(state.latency) : '';
  $('count').replaceChildren(state.online || !state.mac ? W.tabs(state.tabs.length) + now : warning(W.reconnecting));
  const t = tab();
  if (!t) return;
  $('place').replaceChildren(...(state.online ? [t.broken ? warning(t.broken) : t.place, (t.readOnly ? ' · ' + W.readOnly : '') + now] : [warning(W.reconnecting)]));
}
const warning = s => el('b', '', s);

const shapes = {
  circle: ['circle', { cx: 6, cy: 6, r: 4.8 }], square: ['rect', { x: 1.6, y: 1.6, width: 8.8, height: 8.8, rx: 1.2 }],
  diamond: ['path', { d: 'M6 .6 11.4 6 6 11.4 .6 6z' }], triangle: ['path', { d: 'M6 1 11.4 10.6H.6z' }],
};
function sign(t) {
  if (!t.shape) { const s = svg('0 0 15 12', '', ['rect', { x: 2.4, y: 1, width: 10.2, height: 7.4, rx: 1.2 }], ['path', { d: 'M.6 10.6h13.8' }]); s.style.width = '15px'; s.style.strokeWidth = 1.2; return s; }
  const s = svg('0 0 12 12', '', shapes[t.shape]);
  s.style.width = '12px'; s.style.fill = t.color; s.style.stroke = 'none';
  return s;
}

function row(t, last) {
  const b = el('div', 'tab' + (last ? ' last' : '') + (t.id === state.tab ? ' current' : '') + (t.id === state.held ? ' held' : '')), go = el('button', 'go'), grip = el('span', 'grip');
  b.dataset.id = t.id;
  grip.append(svg('0 0 16 12', '', ['path', { d: 'M1 1.5h14M1 6h14M1 10.5h14' }]));
  const mark = el('span', 'sign'); mark.append(sign(t));
  const what = el('div', 'what'), sub = el('div', 'sub'), side = el('div', 'side');
  if (t.state === 'blocked') sub.append(warning(t.words + (t.detail ? W.colon : '')), t.detail ?? '');
  else sub.textContent = t.broken ? `${t.place} · ${t.broken}` : t.words && t.state !== 'working' ? `${t.place} · ${t.words}` : t.place;
  what.append(el('div', 'name', t.title), sub);
  if (t.progress >= 0) side.append(t.progress + '%', ring(t.progress));
  else if (t.progress === -1 || t.state === 'working') side.append(ring(null));
  if (t.readOnly) side.append(W.readOnly);
  const color = { blocked: '--warn', error: '--bad', done: '--good', attention: '--mark' }[t.state];
  if (color) { const d = el('span', 'dot'); d.style.background = `var(${color})`; side.append(d); }
  const inside = el('div', 'in'); inside.append(what, side);
  go.append(mark, inside);
  b.append(grip, go);
  b.onclick = e => { if (!grip.contains(e.target)) choose(t.id); };
  return b;
}

// MARK: The list under a finger (§21.9)

// As this device has put them; those it does not know yet come last, in the Mac's order.
function sorted() {
  const at = new Map(state.order.map((id, i) => [id, i]));
  return state.tabs.slice().sort((a, b) => (at.get(a.id) ?? 1e6) - (at.get(b.id) ?? 1e6));
}

// press: a finger is on the list. dull: the tap that is ending is not one on a tab.
let press = null, dull = false;
const list = $('tabs');
list.addEventListener('pointerdown', e => {
  const r = e.target.closest('.tab');
  dull = false;
  if (!e.isPrimary || e.button || press?.pulls) return;
  clearTimeout(press?.wait);
  press = { x: e.clientX, y: e.clientY };
  if (!r?.dataset.id) return;
  if (e.target.closest('.grip')) return pull(e, r);
  if (e.pointerType !== 'mouse') press.wait = setTimeout(() => { dull = true; options(r); }, 450);
});
list.addEventListener('pointermove', e => { if (press?.wait && Math.hypot(e.clientX - press.x, e.clientY - press.y) > 9) clearTimeout(press.wait); });
// The tap itself comes only now.
const lift = () => { const p = press; if (!p || p.pulls) return; clearTimeout(p.wait); setTimeout(() => { if (press === p) { press = null; show(); } }, 60); };
addEventListener('pointerup', lift); addEventListener('pointercancel', lift);
list.addEventListener('click', e => { if (dull) { dull = false; e.stopPropagation(); e.preventDefault(); } }, true);
list.addEventListener('contextmenu', e => {
  const r = e.target.closest('.tab');
  if (!r?.dataset.id) return;
  e.preventDefault();
  if (state.held) return;
  clearTimeout(press?.wait);
  options(r);
});

// A tab by its three lines, up and down among those of its group.
function pull(e, r) {
  const all = [...r.parentNode.querySelectorAll('.tab')], from = all.indexOf(r), high = r.offsetHeight, start = list.scrollTop, grip = e.target.closest('.grip'), edge = 56;
  let y = e.clientY, to = from, frame = 0;
  press.pulls = true;
  e.preventDefault();
  grip.setPointerCapture(e.pointerId);
  r.classList.add('pulled'); list.classList.add('pulling');
  const set = () => {
    const by = Math.max(-from * high - 14, Math.min((all.length - 1 - from) * high + 14, y - e.clientY + list.scrollTop - start));
    to = Math.max(0, Math.min(all.length - 1, from + Math.round(by / high)));
    r.style.transform = `translateY(${by}px)`;
    all.forEach((o, i) => { if (o !== r) o.style.transform = i > from && i <= to ? `translateY(${-high}px)` : i < from && i >= to ? `translateY(${high}px)` : ''; });
  };
  // At the edge of the list the rest of it comes along.
  const go = () => {
    const box = list.getBoundingClientRect(), up = box.top + edge - y, down = y - box.bottom + edge, was = list.scrollTop;
    if (up > 0 || down > 0) list.scrollTop += up > 0 ? -Math.min(12, up / 4) : Math.min(12, down / 4);
    if (list.scrollTop !== was) set();
    frame = requestAnimationFrame(go);
  };
  const move = m => { y = m.clientY; set(); };
  const end = u => {
    cancelAnimationFrame(frame);
    grip.removeEventListener('pointermove', move); grip.removeEventListener('pointerup', end); grip.removeEventListener('pointercancel', end);
    if (u.type === 'pointercancel') { to = from; all.forEach(o => { o.style.transform = ''; }); }
    r.classList.replace('pulled', 'put');
    r.style.transform = to === from ? '' : `translateY(${(to - from) * high}px)`;
    setTimeout(() => {
      if (to !== from) {
        const ids = all.map(o => o.dataset.id), order = sorted().map(t => t.id), places = ids.map(id => order.indexOf(id)).filter(i => i >= 0).sort((a, b) => a - b);
        ids.splice(to, 0, ...ids.splice(from, 1));
        ids.filter(id => order.includes(id)).forEach((id, i) => { order[places[i]] = id; });
        state.order = order; kept.set('order', order);
      }
      press = null; shown = ''; list.classList.remove('pulling');
      show();
    }, 160);
  };
  grip.addEventListener('pointermove', move); grip.addEventListener('pointerup', end); grip.addEventListener('pointercancel', end);
  frame = requestAnimationFrame(go);
}
// A tap opens a tab there.
function host(h, last) {
  const b = el('button', 'tab host' + (last ? ' last' : '')), mark = el('span', 'sign'), inside = el('div', 'in');
  mark.append(sign(h));
  inside.append(el('div', 'name', h.name), el('div', 'side', h.readOnly ? W.readOnly : h.detail));
  b.append(mark, inside);
  b.disabled = !!h.readOnly;
  b.onclick = () => say({ t: 'new', host: h.name, ...room() });
  return b;
}
$('add').onclick = () => say({ t: 'new', ...room() });
$('again').onclick = () => say({ t: 'reconnect', tab: state.tab });
function ring(n) {
  return svg('0 0 15 15', 'ring' + (n == null ? ' busy' : ''), ['circle', { cx: 7.5, cy: 7.5, r: 5.6, class: 'track' }],
    ['circle', { cx: 7.5, cy: 7.5, r: 5.6, class: 'done', pathLength: 100, 'stroke-dasharray': `${Math.max(1, n ?? 28)} 100`, transform: 'rotate(-90 7.5 7.5)' }]);
}

// MARK: The menu

const item = (text, act, checked) => { const b = el('button', checked ? 'on' : '', text); b.onclick = () => { showMenu(false); act(); }; return b; };
// What can be done with a tab, wherever it is asked for.
function deeds(t) {
  const l = [item(W.rename, () => rename(t))];
  if (t.readOnly) return [l, []];
  l.push(item(W.copy, () => say({ t: 'new', like: t.id, ...room() })));
  if (t.over) l.push(item(W.again, () => say({ t: 'reconnect', tab: t.id })));
  if (t.tmux) l.push(item(W.keys.detach, () => say({ t: 'detach', tab: t.id })));
  const shut = item(W.close, () => close(t));
  shut.classList.add('bad');
  return [l, [shut]];
}

// Of a tab in the list, by its row.
function options(r) {
  const t = state.tabs.find(t => t.id === r.dataset.id), m = $('menu');
  if (!t) return;
  showMenu(false);
  state.held = t.id; r.classList.add('held');
  m.replaceChildren(...deeds(t).flat());
  m.classList.add('plain');
  $('veil').hidden = m.hidden = false;
  const box = r.getBoundingClientRect(), all = $('app').getBoundingClientRect(), h = m.offsetHeight, under = box.bottom - all.top + 4;
  m.style.left = r.querySelector('.in').getBoundingClientRect().left - all.left - 14 + 'px'; m.style.right = 'auto';
  m.style.top = (under + h < all.height - 8 ? under : Math.max(8, box.top - all.top - h - 4)) + 'px';
}
// Only a touch that begins there ends it: not the end of the one that opened the menu.
let away = false;
$('veil').addEventListener('pointerdown', () => { away = true; });
$('veil').addEventListener('click', () => { if (away) showMenu(false); });
$('veil').addEventListener('contextmenu', e => { e.preventDefault(); showMenu(false); });

function showMenu(on) {
  const m = $('menu'), t = tab();
  $('veil').hidden = m.hidden = !on || !t;
  away = false;
  if (state.held) { state.held = null; show(); }
  if (m.hidden) return;
  m.removeAttribute('style'); m.classList.remove('plain');
  const [first, last] = deeds(t), folded = folds(), set = v => { if (single(t)) state.views.set(t.id, v); else { state.view = v; kept.set('view', v); } if (grid) place(); };
  m.replaceChildren(...first);
  if (!t.loose) m.append(el('h3', '', W.width), item(W.fold, () => set('fold'), folded), item(W.likeMac, () => set('mac'), !folded));
  if (folded) {
    const r = el('div', 'size'), step = d => { state.size = Math.max(8, Math.min(28, state.size + d)); kept.set('size', state.size); n.textContent = state.size; if (grid) place(); clearTimeout(resizing); resizing = setTimeout(tell, 350); };
    const less = el('button', '', '−'), n = el('b', '', state.size), more = el('button', '', '+');
    less.onclick = () => step(-1); more.onclick = () => step(1);
    r.append(el('span', '', W.size), less, n, more);
    m.append(r);
  }
  m.append(...last);
}

let resizing = 0;
async function rename(t) {
  const name = await ask({ title: W.renameTitle, value: t.title, hint: W.automatic, ok: W.done });
  // Left as it was: it goes on being named automatically.
  if (name !== null && name !== t.title) say({ t: 'rename', tab: t.id, name: name.trim() });
}
async function close(t) {
  if (t.busy && await ask({ title: W.closing(t.title), text: W.ends, ok: W.closeIt, bad: true }) === null) return;
  shut = t.id;
  say({ t: 'shut', tab: t.id });
}

// What was written, '' without a field; null: cancelled.
// act: in the tap itself, for what a browser allows only then.
function ask({ title, text, value, hint, ok, bad, act }) {
  const d = $('ask'), field = d.querySelector('input'), [no, yes] = d.querySelectorAll('button');
  d.querySelector('h3').textContent = title;
  d.querySelector('p').textContent = text ?? '';
  field.hidden = value == null; field.value = value ?? ''; field.placeholder = hint ?? '';
  no.textContent = W.cancel; yes.textContent = ok; yes.className = bad ? 'bad' : '';
  no.onclick = () => d.close('');
  yes.onclick = act ?? null;
  d.returnValue = '';
  d.showModal();
  if (value != null) { field.focus(); field.select(); }
  return new Promise(done => { d.onclose = () => done(d.returnValue === 'yes' ? field.value : null); });
}
$('sheet').addEventListener('click', e => {
  const small = e.target.src, a = small ? screen_.named(e.target) : e.target.closest?.('a'), n = ++asked;
  if (small) { viewer.open(W.loadingPicture); viewer.show(small, W.noPicture); }
  if (a?.file && say({ t: 'picture', n, tab: state.tab, at: screen_.around(...a.file.at, a.file.link) }) && !small) viewer.open(W.loadingPicture);
  if (!small) leads(a, e);
  if (small || a || !getSelection().isCollapsed || tab()?.readOnly) return;
  const r = e.target.closest?.('.row'), c = hand.clicks && screen_.cellAt(e.clientX, e.clientY);
  if (r?.answer) typing.direct(r.answer);
  else if (c) say({ t: 'click', stream, col: c.column, row: c.row });
});
talk.box.addEventListener('click', e => leads(e.target.closest('a'), e));
function leads(a, e) {
  if (!a?.said) return;
  e.preventDefault();
  ask({ title: W.leads, text: W.really(a.said, a.to), ok: W.openIt, act: () => window.open(a.to, '_blank', 'noopener,noreferrer') });
}
const viewer = new Viewer($('picture'));
let asked = 0;
document.addEventListener('keydown', e => { if (e.key === 'Escape' && !$('menu').hidden) { e.preventDefault(); e.stopPropagation(); showMenu(false); } }, true);
$('more').onclick = () => showMenu($('menu').hidden);

// MARK: Pairing

function askToPair() {
  $('app').hidden = true; $('pair').hidden = false; $('pair').querySelector('form').hidden = false;
  $('pair').querySelector('h1').textContent = W.pair;
  $('how').textContent = W.how; $('wrong').textContent = '';
  const installed = navigator.standalone || matchMedia('(display-mode: standalone)').matches;
  $('home').textContent = installed ? '' : W.home;
}
function offline() {
  $('app').hidden = true; $('pair').hidden = false;
  $('pair').querySelector('h1').textContent = 'carTerm';
  $('pair').querySelector('form').hidden = true;
  $('how').textContent = W.offline; $('home').textContent = ''; $('wrong').textContent = '';
}

const deviceName = () => /iPad/.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1) ? 'iPad'
  : /iPhone/.test(navigator.userAgent) ? 'iPhone' : /Android/.test(navigator.userAgent) ? 'Android' : /Macintosh/.test(navigator.userAgent) ? 'Mac' : 'Browser';

let pairing = false;
async function pair() {
  const code = $('code').value.replace(/\D/g, '');
  if (code.length !== 6 || pairing) return;
  pairing = true;
  try {
    const a = await fetch('/api/pair', { method: 'POST', body: JSON.stringify({ code, name: deviceName() }) });
    if (a.ok) { $('code').blur(); $('pair').hidden = true; connect(); return; }
    $('wrong').textContent = (await a.json().catch(() => ({}))).error === 'wrong' ? W.wrong : W.none;
  } catch { $('wrong').textContent = W.failed; } finally { pairing = false; $('code').value = ''; }
}
$('code').addEventListener('input', () => { $('wrong').textContent = ''; pair(); });
$('pair').querySelector('form').addEventListener('submit', e => { e.preventDefault(); pair(); });

// MARK: Start

async function start() {
  const s = await session();
  if (!s) { offline(); clearTimeout(retry); retry = setTimeout(start, 3000); return; }
  $('pair').querySelector('form').hidden = false;
  W = words[s.lang === 'zh' ? 'zh' : 'en'];
  document.documentElement.lang = s.lang === 'zh' ? 'zh-CN' : 'en';
  typing.name(); $('picture').querySelector('button').ariaLabel = W.closeIt; $('add').ariaLabel = W.add; $('direct').ariaLabel = W.terminal; $('side').ariaLabel = W.list; $('again').textContent = W.again;
  // The width of a cell is that of the font.
  await Promise.all([document.fonts.load('12px Term'), document.fonts.load('700 12px Term')]).catch(() => {});
  if (!s.paired) return askToPair();
  $('pair').hidden = true;
  connect();
}
addEventListener('pageshow', e => { if (e.persisted) connect(); });
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(() => {});
start();
