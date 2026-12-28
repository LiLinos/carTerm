// A line of the Mac's terminal on a narrower screen (technical-design.md §21.4): the program and
// the Mac know nothing of it.
const LEAST = 3;
// What only fills room: blanks, and the lines of boxes and rules.
const filler = /^[ ─━═╌╍┄┅┈┉\-_=]$/;
// "⏺ ", "❯ ", "- ": what follows such a mark is what the next rows stand under.
const mark = /^[\p{S}\p{P}]$/u, box = /^[\u2500-\u257F|]$/;

// No row begins with the first, or ends with the second.
const closing = /^[,.;:!?)\]}，。、；：？！）】》」』”’…]$/, opening = /^[(\[{（【《「『“‘]$/;

// cells: the line's characters by column, '' for the second half of a wide one, null for what is
// no character at all, without the blanks at its end. Out: its rows, { indent, spans: [[from, to], …] }, in columns of the line.
export function fold(cells, wide, cursor = -1) {
  const n = cells.length, gaps = [];
  let over = cells.reduce((s, c) => s + (c !== null), 0) - wide;
  if (over > 0) {
    const runs = [];
    for (let i = 0, j; i < n; i = j) {
      j = i + 1;
      if (!filler.test(cells[i])) continue;
      while (j < n && cells[j] === cells[i]) j++;
      if (j - i > LEAST) runs.push([i, j]);
    }
    // The longest gives way first, and only as far as needed: boxes keep their right side.
    runs.sort((a, b) => b[1] - b[0] - a[1] + a[0]);
    for (const [i, j] of runs) {
      // At the start they are the line's indent.
      const keep = Math.max(i ? LEAST : Math.min(8, j), cursor >= i && cursor < j ? cursor - i + 1 : 0), cut = Math.min(over, j - i - keep);
      if (cut > 0) { gaps.push([j - cut, j]); over -= cut; }
      if (over <= 0) break;
    }
    gaps.sort((a, b) => a[0] - b[0]);
  }
  const at = [];
  for (let i = 0, g = 0; i < n; i++) {
    if (g < gaps.length && i === gaps[g][0]) { i = gaps[g++][1] - 1; continue; }
    if (cells[i] !== null) at.push(i);
  }
  const hang = over > 0 ? Math.min(8, indent(cells)) : 0, out = [];
  for (let i = 0; i < at.length || !out.length;) {
    const room = wide - (out.length ? hang : 0);
    let j = Math.min(at.length, i + room);
    if (j < at.length) {
      if (cells[at[j]] === '') j--;
      // Between words or beside a wide character, if that is near the edge; the blank stays behind.
      if (cells[at[j]] === ' ' && at[j] !== cursor) j++;
      else for (let k = j; k > j - Math.min(16, room >> 1); k--) if (parts(cells, at, k)) { j = k; break; }
    }
    const spans = [];
    for (let k = i; k < j; k++) {
      const last = spans[spans.length - 1];
      if (last && last[1] === at[k]) last[1]++; else spans.push([at[k], at[k] + 1]);
    }
    out.push({ indent: out.length ? hang : 0, spans });
    i = j;
    if (!at.length) break;
  }
  return out;
}

// May a row end before the k-th of the characters shown?
function parts(cells, at, k) {
  const next = cells[at[k]], last = cells[at[k - 1]];
  if (last === ' ') return true;
  if (next === '' || last !== '' && cells[at[k] + 1] !== '') return false;
  return !closing.test(next) && !opening.test(last === '' ? cells[at[k - 2]] : last);
}

function indent(cells) {
  let i = 0;
  while (cells[i] === ' ') i++;
  if (!mark.test(cells[i] ?? '') || box.test(cells[i])) return i;
  let j = i + 1;
  while (cells[j] === '') j++;
  if (cells[j] !== ' ') return i;
  while (cells[j] === ' ') j++;
  return j;
}
