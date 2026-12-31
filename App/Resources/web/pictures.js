// Pictures in a terminal's text, and those it only names (technical-design.md §21.10).

// Which row or column of a picture a cell shows: a combining character for each number, in the
// order of the kitty graphics protocol (rowcolumn-diacritics.txt).
const marks = new Map();
for (const r of ('305 30d-30e 310 312 33d-33f 346 34a-34c 350-352 357 35b 363-36f 483-487 592-595 597-599 59c-5a1 5a8-5a9 5ab-5ac 5af 5c4 610-617 657-65b 65d-65e '
  + '6d6-6dc 6df-6e2 6e4 6e7-6e8 6eb-6ec 730 732-733 735-736 73a 73d 73f-741 743 745 747 749-74a 7eb-7f1 7f3 816-819 81b-823 825-827 829-82d 951 953-954 f82-f83 '
  + 'f86-f87 135d-135f 17dd 193a 1a17 1a75-1a7c 1b6b 1b6d-1b73 1cd0-1cd2 1cda-1cdb 1ce0 1dc0-1dc1 1dc3-1dc9 1dcb-1dcc 1dd1-1de6 1dfe 20d0-20d1 20d4-20d7 20db-20dc '
  + '20e1 20e7 20e9 20f0 2cef-2cf1 2de0-2dff a66f a67c-a67d a6f0-a6f1 a8e0-a8f1 aab0 aab2-aab3 aab7-aab8 aabe-aabf aac1 fe20-fe26 10a0f 10a38 1d185-1d189 1d1aa-1d1ad '
  + '1d242-1d244').split(' ')) {
  const [a, z = a] = r.split('-').map(s => parseInt(s, 16));
  for (let c = a; c <= z; c++) marks.set(c, marks.size);
}

export const isPlace = s => s.codePointAt(0) === 0x10EEEE;

// s: the characters of a cell, color: its text colour as a number; before: what the cell to the
// left of it showed. What is not said goes on from there.
export function place(s, color, before) {
  const [row, column, high] = [...s].slice(1).map(c => marks.get(c.codePointAt(0))), goesOn = before?.low === color && (row ?? before.row) === before.row;
  return { low: color, id: (high ?? (goesOn ? before.high : 0)) * 0x1000000 + color, high: high ?? (goesOn ? before.high : 0),
    row: row ?? (goesOn ? before.row : 0), column: column ?? (goesOn ? before.column + 1 : 0) };
}

// OSC 7599: number ; name ; columns ; rows ; width ; height.
export function note(s) {
  const m = /^(\d+);([0-9a-f]{32});(\d+);(\d+);(\d+);(\d+)$/.exec(s);
  return m && { id: +m[1], name: m[2], columns: +m[3], rows: +m[4], width: +m[5], height: +m[6] };
}

// Where the picture of that name is: use(address), at once if it is known. The Mac's come with the
// page; a server wants the page's key with each, so they are fetched, and kept (§23.7).
let fetched = null;
const had = new Map();
export function from(f) { for (const s of had.values()) if (typeof s === 'string') URL.revokeObjectURL(s); had.clear(); fetched = f; }
// What may stand in a frame of the page: its own copy.
export const blob = async name => URL.createObjectURL(await (await (fetched ? fetched(name) : fetch('/api/picture/' + name))).blob());
export function source(name, use) {
  if (!fetched) return use('/api/picture/' + name);
  let s = had.get(name);
  if (typeof s === 'string') return use(s);
  if (!s) {
    const mine = fetched;
    s = mine(name).then(async a => { if (!a.ok) throw a.status; const u = URL.createObjectURL(await a.blob()); if (mine === fetched) had.set(name, u); return u; });
    had.set(name, s);
    s.catch(() => had.delete(name));
    if (had.size > 60) { const [k, u] = had.entries().next().value; if (typeof u === 'string') { URL.revokeObjectURL(u); had.delete(k); } }
  }
  // Nothing: whoever shows it finds that out.
  s.then(use, () => use('data:,'));
}

// By how much the pictures of a line give way so that it fits: all of its rows alike.
export function shrink(cells, wide) {
  let n = 0, last = 0;
  cells.forEach((s, i) => { if (s && isPlace(s)) { n++; last = i + 1; } });
  return !n || last <= wide ? 1 : Math.max(.1, Math.min(1, (wide - (last - n)) / n));
}
// Leaves out the cells at the end of each picture that are not needed any more.
export function narrow(cells, by) {
  for (let i = 0, j; i < cells.length; i = j) {
    j = i + 1;
    if (!cells[i] || !isPlace(cells[i])) continue;
    while (j < cells.length && cells[j] && isPlace(cells[j]) && !(rowStart(cells[j]) && !rowStart(cells[j - 1]))) j++;
    for (let k = i + Math.max(1, Math.floor((j - i) * by)); k < j; k++) cells[k] = null;
  }
}
const rowStart = s => marks.get([...s][2]?.codePointAt(0)) === 0;

// MARK: Files that a text names (§22.11)

const stop = '\\s"\'<>`│┃║“”‘’()\\[\\]{}，。、；：？！（）《》「」『』';
const word = new RegExp(`[^${stop}]*[^${stop}.:/,]\\.([A-Za-z][A-Za-z0-9]{0,11})(:\\d+(?::\\d+)?)?(?![\\w/.-]*\\w)`, 'g');
const shown = new Set('png jpg jpeg gif webp heic avif bmp tif tiff icns'.split(' '));
const known = new Set(('md markdown txt text log out json jsonc jsonl yaml yml toml ini cfg conf env lock xml html htm css scss less js mjs cjs ts mts cts jsx tsx vue svelte astro py pyi ipynb rb rs go java '
  + 'kt kts swift c h cc cpp cxx hpp hh m mm cs php pl lua r jl scala sh bash zsh fish ps1 bat sql proto graphql tf cmake gradle mk diff patch csv tsv pdf svg tex bib srt vtt plist zig hs ex exs erl clj '
  + 'dart nim v sv vhd asm s rst adoc org service strings xcstrings pbxproj').split(' '));
// 2: it says where the file is, or a line in it, or is a picture; 1: only a name; 0: none.
function kind(s, ext, line) {
  const e = ext.toLowerCase();
  if (s.includes('://') || /^[\w.+-]+@[\w-]+\./.test(s)) return 0;
  if (shown.has(e)) return 2;
  if (/\/|^[a-z]:\\|[\p{L}\p{N}_.)-]\\[\p{L}\p{N}_]/iu.test(s)) return (e.length > 1 || known.has(e)) && !/^(?:www\.)?[\w-]+\.(?:com|org|net|io|dev|ai|app|cn|edu|gov)\//i.test(s) ? 2 : 0;
  if (!known.has(e) || /^(?:node|next|vue|nuxt|react|three|express|d3|chart|moment|discord|p5)\.js$/i.test(s)) return 0;
  return line ? 2 : 1;
}
// Where they are in it: [from, to, 2 or 1].
export function files(text) {
  const out = [];
  if (text.includes('.')) for (const m of text.matchAll(word)) { const k = kind(m[0], m[1], m[2]); if (k) out.push([m.index, m.index + m[0].length, k]); }
  return out;
}
// The same in a page's own text, as links: `file.said` is what stands there.
export function link(root) {
  const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), all = [];
  while (w.nextNode()) if (w.currentNode.data.includes('.') && !w.currentNode.parentElement.closest('a')) all.push([w.currentNode, files(w.currentNode.data)]);
  for (const [t, found] of all) {
    for (const [a, z, k] of found.reverse()) {
      const rest = t.splitText(a), e = document.createElement('a');
      rest.splitText(z - a);
      e.role = 'link'; e.file = { said: rest.data }; if (k === 1) e.className = 'quiet';
      rest.replaceWith(e); e.append(rest);
    }
  }
  return root;
}

// MARK: One picture, large

// box: a <dialog> with a scrolled <div> and a button to close it.
export class Viewer {
  constructor(box) {
    this.box = box; this.room = box.querySelector('div'); this.words = box.querySelector('p');
    box.querySelector('button').onclick = () => box.close();
    this.room.onclick = e => { if (e.target.tagName !== 'IMG') box.close(); };
    box.addEventListener('close', () => { this.asked = null; this.picture?.remove(); this.picture = null; });
    // Two fingers: larger and smaller, about the point between them. One finger scrolls by itself.
    let from = null;
    const between = t => ({ d: Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY), x: (t[0].clientX + t[1].clientX) / 2, y: (t[0].clientY + t[1].clientY) / 2 });
    this.room.addEventListener('touchstart', e => { from = e.touches.length === 2 && this.picture ? { ...between(e.touches), by: this.by } : null; }, { passive: true });
    this.room.addEventListener('touchmove', e => {
      if (e.touches.length !== 2 || !from) return;
      e.preventDefault();
      const now = between(e.touches);
      this.scale(from.by * now.d / from.d, now.x, now.y);
    }, { passive: false });
    // A trackpad does the same with ⌃ and the wheel.
    this.room.addEventListener('wheel', e => { if (e.ctrlKey && this.picture) { e.preventDefault(); this.scale(this.by * Math.exp(-e.deltaY / 100), e.clientX, e.clientY); } }, { passive: false });
    new ResizeObserver(() => { if (this.picture) this.scale(this.by); }).observe(this.room);
  }
  open(words) {
    this.picture?.remove(); this.picture = null; this.by = 1;
    this.words.textContent = words;
    if (!this.box.open) this.box.showModal();
  }
  // Takes the place of one that is shown, as large as that. of: its name, or where it is; paper:
  // a page, white where nothing is on it.
  show(of, failed, paper) {
    const i = new Image();
    i.className = paper ? 'paper' : '';
    this.asked = i;
    i.onload = () => {
      if (this.asked !== i || !this.box.open) return;
      const old = this.picture;
      this.words.textContent = '';
      this.picture = i;
      if (old) { i.style.cssText = old.style.cssText; old.replaceWith(i); } else this.room.append(i);
      this.scale(this.by);
    };
    i.onerror = () => { if (this.asked === i) this.failed(failed); };
    if (/^[0-9a-f]{32}$/.test(of)) source(of, s => { i.src = s; }); else i.src = of;
  }
  failed(words) { if (!this.picture) this.words.textContent = words; }
  // 1: all of it.
  scale(by, x = this.room.clientWidth / 2, y = this.room.clientHeight / 2) {
    const i = this.picture, r = this.room, old = i.getBoundingClientRect();
    const whole = Math.min(r.clientWidth / i.naturalWidth, r.clientHeight / i.naturalHeight, 1), most = Math.max(4, 2 / whole);
    this.by = Math.max(1, Math.min(most, by));
    const w = i.naturalWidth * whole * this.by, h = i.naturalHeight * whole * this.by;
    const px = old.width ? (x - old.left) / old.width : .5, py = old.height ? (y - old.top) / old.height : .5;
    i.style.width = w + 'px'; i.style.height = h + 'px';
    const now = i.getBoundingClientRect();
    r.scrollLeft += now.left + px * w - x; r.scrollTop += now.top + py * h - y;
  }
}
