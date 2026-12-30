// Web addresses in the terminal's rows, found as on the Mac (TerminalLink, ScreenPicks):
// technical-design.md §21.9.
// `localhost:5173` is one as well, as many write it.
const address = /(?:https?:\/\/|(?<![\w.:/@-])localhost:\d)[^\s"'<>`│“”‘’\u2E80-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF\uFF00-\uFF60]+/gi;
const piece = /^[^\s"'<>`│“”‘’\u2E80-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF\uFF00-\uFF60]+/;
// Blank or a box's side, between a row's edge and its text.
const frame = c => /[\s│┃║|]/.test(c);

// What ends a sentence is not part of the address, nor a bracket that was opened before it.
function trimmed(s) {
  for (;;) {
    const c = s[s.length - 1];
    if (/[.,;:!?*]/.test(c) || c === ')' && s.split(')').length > s.split('(').length || c === ']' && s.split(']').length > s.split('[').length) s = s.slice(0, -1);
    else return s;
  }
}

const near = /^(localhost|.*\.localhost|127\.[\d.]+|0\.0\.0\.0|\[::1?\])$/;
// An address that can be opened on this device, or ''. The device's own `localhost` is another one
// than the machine's: that is asked for by `place`, and only without encryption (§22.12).
export function open(s) {
  let u;
  try { u = new URL(/^localhost:/i.test(s) ? 'http://' + s : s); } catch { return ''; }
  if (!/^https?:$/.test(u.protocol) || !u.hostname || s.length > 8000) return '';
  return near.test(u.hostname) && u.protocol === 'https:' ? '' : u.href;
}
export const isNear = url => near.test(new URL(url).hostname);
// `5173`, `10.0.0.2:8080/x` or a whole address: { to: 'localhost:5173', path }, seen from the
// machine; null: it is none, or is encrypted.
export function place(s) {
  let u;
  try { u = new URL(/^:?\d+(?=\/|$)/.test(s) ? 'http://localhost:' + s.replace(':', '') : /^[a-z][\w+.-]*:\/\//i.test(s) ? s : 'http://' + s); } catch { return null; }
  if (u.protocol !== 'http:' || !u.hostname || u.username || u.port === '0') return null;
  return { to: `${near.test(u.hostname) ? 'localhost' : u.hostname}:${u.port || 80}`, path: u.pathname + u.search + u.hash };
}

// text: what a program shows for a link of its own; url: where it leads. What the text claims, if
// that is another site.
export function disguise(text, url, cut) {
  const s = text.trim(), m = /^(?:https?:\/\/|(?=www\.))([^\s/:?#]+)/i.exec(s), bare = h => h.toLowerCase().replace(/^www\./, '');
  if (!m) return '';
  const said = bare(m[1]), real = bare(new URL(url).hostname);
  return said === real || cut && real.startsWith(said) ? '' : s;
}

export const may = text => /:\/\/|localhost:\d/i.test(text);
// rows: { text, at, goesOn }: the text, the column and the width of each of its units
// (`at[i] = [column, width]`), and whether the terminal itself cut the line after it.
// Out: for each row its links, [{ from, to, url }] in columns.
export function links(rows, columns) {
  const out = rows.map(() => []);
  if (!may(rows.map(r => r.text).join(''))) return out;
  const put = (r, a, b, url) => { const from = rows[r].at[a], to = rows[r].at[b - 1]; out[r].push({ from: from[0], to: to[0] + to[1], url }); };
  // The first text of a row, past a box's side.
  const start = r => { let i = 0; while (i < rows[r].text.length && frame(rows[r].text[i])) i++; return i; };
  for (let r = 0; r < rows.length; r++) {
    let end = r;
    while (rows[end].goesOn && end + 1 < rows.length) end++;
    const text = rows.slice(r, end + 1).map(x => x.text).join('');
    const row = i => { let n = r; while (i >= rows[n].text.length && n < end) { i -= rows[n].text.length; n++; } return [n, i]; };
    for (const m of text.matchAll(address)) {
      if (m.index && /[A-Za-z0-9]/.test(text[m.index - 1])) continue;
      let whole = m[0];
      const parts = [];
      // Cut by the program at the edge: it goes on at the start of the next row.
      if (r === end && [...text.slice(m.index + whole.length)].every(frame)) {
        let n = r, from = m.index, to = m.index + whole.length;
        while (n + 1 < rows.length) {
          const all = rows[n].text.trimEnd(), last = rows[n].at[all.length - 1], width = last[0] + last[1], textEnd = rows[n].at[to - 1][0] + 1;
          const s = start(n + 1), next = piece.exec(rows[n + 1].text.slice(s))?.[0];
          if (!next || next.includes('://')) break;
          const filled = width === columns && textEnd === columns && s === 0;
          const tooLong = width >= columns - 4 && to - from + next.length > textEnd - rows[n].at[start(n)][0];
          // A sentence that begins under a long address: a plain word, and more words after it.
          const word = /^[A-Za-z]+[.,:;!?]?$/.test(next) && rows[n + 1].text.slice(s + next.length).trim();
          if (!(filled || tooLong) || word) break;
          whole += next;
          n++; from = s; to = s + next.length;
          parts.push([n, from, to]);
          if ([...rows[n].text.slice(to)].some(c => !frame(c)) || rows[n].goesOn) break;
        }
      }
      const good = trimmed(whole), url = open(good);
      let left = good.length;
      const first = Math.min(left, m[0].length);
      left -= first;
      if (!url) continue;
      // The part in the line it was found in, row by row.
      for (let i = m.index; i < m.index + first;) {
        const [n, a] = row(i), b = Math.min(rows[n].text.length, a + m.index + first - i);
        put(n, a, b, url);
        i += b - a;
      }
      for (const [n, a, b] of parts) { if (left <= 0) break; put(n, a, Math.min(b, a + left), url); left -= b - a; }
    }
    r = end;
  }
  return out;
}
