// Characters that join at the edges of their cells: the ends of a prompt's segments, blocks, and
// lines. No font does so at every size, on every screen. They are drawn, as the Mac's terminal
// draws them (technical-design.md §21.4).
const of = new Map(), at = (first, ...list) => list.forEach((s, i) => of.set(first + i, s));

// What is left free of the cell: above, right, below, left, in eighths. Those that fill it from
// side to side are drawn as one where several follow each other.
const box = (...free) => ({ in: free.map(n => n * 12.5 + '%').join(' '), runs: !free[1] && !free[3] });
// Pieces: what of them, where, and how large. They lie over each other, not beside, and end with
// the cell: half a cell is not always a whole number of pixels.
const whole = 'linear-gradient(currentColor 0 0) ', before = 'linear-gradient(90deg, currentColor 50%, #0000 0) ', after = 'linear-gradient(90deg, #0000 50%, currentColor 0) ';
const fill = (...parts) => ({ in: '0', fill: parts.map(p => (p[0] === 'l' ? p : whole + p) + ' no-repeat').join() });
const top = '0 0 / 100% 50%', bottom = '0 100% / 100% 50%', west = before + '0 0 / 100% 100%', east = after + '0 0 / 100% 100%', nw = before + top, ne = after + top, sw = before + bottom, se = after + bottom;
const half = p => ({ ...fill(p), runs: p === top || p === bottom });
at(0x2580, half(top), ...[7, 6, 5, 4, 3, 2, 1, 0].map(n => n === 4 ? half(bottom) : box(n, 0, 0, 0)), ...[1, 2, 3, 4, 5, 6, 7].map(n => n === 4 ? half(west) : box(0, n, 0, 0)), half(east),
  ...[.25, .5, .75].map(n => ({ ...box(0, 0, 0, 0), dim: n })), box(0, 0, 7, 0), box(0, 0, 0, 7), fill(sw), fill(se), fill(nw),
  fill(west, bottom), fill(nw, se), fill(top, west), fill(top, east), fill(ne), fill(ne, sw), fill(east, bottom));

// Lines: up, right, down, left, each to the middle.
const tall = '50% 0 / 1px 100%', long = '0 50% / 100% 1px', arm = (way, p) => `linear-gradient(${way}, currentColor calc(50% + .5px), #0000 0) ${p}`;
const u = arm('180deg', tall), r = arm('270deg', long), d = arm('0deg', tall), l = arm('90deg', long);
for (const [c, ...p] of [['│', tall], ['┌', r, d], ['┐', l, d], ['└', u, r], ['┘', u, l], ['├', tall, r], ['┤', tall, l], ['┬', long, d], ['┴', long, u], ['┼', tall, long]]) of.set(c.codePointAt(0), fill(...p));
of.set(0x2500, { ...fill(long), runs: true });
const mid = 'calc(50% - .5px)';
at(0x256D, { in: `${mid} 0 0 ${mid}`, round: '99px 0 0 0', line: '1px 0 0 1px' }, { in: `${mid} ${mid} 0 0`, round: '0 99px 0 0', line: '1px 1px 0 0' },
  { in: `0 ${mid} ${mid} 0`, round: '0 0 99px 0', line: '0 1px 1px 0' }, { in: `0 0 ${mid} ${mid}`, round: '0 0 0 99px', line: '0 0 1px 1px' });

// Any other: its corners, in percent, and which side it fills: there it goes a little further, so
// that nothing of what is behind is seen between it and its neighbour.
const cut = (over, ...points) => ({ in: over, cut: `polygon(${points.map(p => p.map(n => typeof n === 'number' ? n + '%' : n).join(' ')).join()})` });
const left = '0 0 0 -.5px', right = '0 -.5px 0 0', w = '1.3px', from = 'calc(100% - 1.3px)', thin = '.7px', other = 'calc(100% - .7px)';
const falls = cut('0', [0, 0], [thin, 0], [100, other], [100, 100], [other, 100], [0, thin]), rises = cut('0', [100, 0], [100, thin], [thin, 100], [0, 100], [0, other], [other, 0]);
at(0xE0B0, cut(left, [0, 0], [100, 50], [0, 100]), cut('0', [0, 0], [w, 0], [100, 50], [w, 100], [0, 100], [from, 50]),
  cut(right, [100, 0], [0, 50], [100, 100]), cut('0', [100, 0], [from, 0], [0, 50], [from, 100], [100, 100], [w, 50]),
  { in: left, round: '0 99px 99px 0' }, { in: '0', round: '0 99px 99px 0', line: '1px 1px 1px 0' }, { in: right, round: '99px 0 0 99px' }, { in: '0', round: '99px 0 0 99px', line: '1px 0 1px 1px' },
  cut(left, [0, 0], [100, 100], [0, 100]), falls, cut(right, [100, 0], [100, 100], [0, 100]), rises, cut(left, [0, 0], [100, 0], [0, 100]), rises, cut(right, [0, 0], [100, 0], [100, 100]), falls);
of.set(0xE0D2, cut(left, [0, 0], [100, 0], [50, 47], [0, 47], [0, 53], [50, 53], [100, 100], [0, 100])); of.set(0xE0D4, cut(right, [100, 0], [0, 0], [50, 47], [100, 47], [100, 53], [50, 53], [0, 100], [100, 100]));

export const shapes = of;
// e: as wide and as high as the cells; its text stays in it, to be copied.
export function draw(e, s) {
  e.classList.add('drawn');
  for (const k of ['in', 'fill', 'cut', 'round', 'dim', 'line']) if (s[k] !== undefined) e.style.setProperty(`--${k}-`, s[k]);
  if (s.line) e.classList.add('open');
}
