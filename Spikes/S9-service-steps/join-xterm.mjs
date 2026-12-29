// join-xterm.mjs <core> <recording>…: the web page's terminal gets the picture the service's
// terminal gives at some moment, then the rest; must show what it shows having seen it all.
import { execFileSync } from "node:child_process"; import { readFileSync } from "node:fs"; import path from "node:path";
const lib = path.resolve(import.meta.dirname, "../../App/Resources/web/lib");
const { Terminal } = await import(`${lib}/xterm-headless.js`), { Unicode11Addon: Uni } = await import(`${lib}/addon-unicode11.js`);
const [core, ...files] = process.argv.slice(2);
const make = (cols, rows) => { const t = new Terminal({ cols, rows, scrollback: 50000, allowProposedApi: true }); if (Uni) { t.loadAddon(new Uni()); t.unicode.activeVersion = "11" } return t };
// Decoded here: xterm loses a character of three bytes when what it is given, or its own cut
// every 128 KB, ends after the second.
const write = (t, b) => new Promise(r => t.write(process.env.RAW ? b : (t.dec ??= new TextDecoder()).decode(b, { stream: true }), r));
const colour = (mode, c) => (mode === 0x1000000 ? 0x2000000 : mode) + "," + c; // one of the 16 written either way
const cell = c => c ? c.getChars() + "|" + colour(c.getFgColorMode(), c.getFgColor()) + "|" + colour(c.getBgColorMode(), c.getBgColor()) + "|" + c.isBold() + c.isDim() + c.isInverse() + c.isUnderline() : "";
const see = t => { const o = []; for (const b of [t.buffer.normal, t.buffer.alternate]) { for (let y = 0; y < b.length; y++) { const l = b.getLine(y); let s = "", last = 0; const cs = []; for (let x = 0; x < l.length; x++) { const c = l.getCell(x), v = cell(c); cs.push(c.getChars() === "" ? v.replace(/^/, " ") : v); if ((c.getChars() !== "" && c.getChars() !== " ") || c.getBgColorMode() || c.isInverse()) last = x + 1 } o.push(l.translateToString(true).replace(/\s+$/, "") + "\t" + cs.slice(0, last).map(v => v.replace(/^ \|/, "|")).join(" ")) } while (o.length && o.at(-1).startsWith("\t") && o.at(-1).length < 3) o.pop(); o.push("--") } const b = t.buffer.active; o.push(`cursor ${b.cursorX},${b.cursorY} ${b.type} ${JSON.stringify(t.modes)}`); return o };
for (const f of files) {
  const raw = readFileSync(f), i = raw.indexOf(10), [cols, rows] = raw.subarray(0, i).toString().split(" ").map(Number), b = raw.subarray(i + 1); const all = make(cols, rows); await write(all, b); const want = see(all); let bad = 0, first = "", x = 7;
  for (let n = 0; n < 40; n++) { x = (x * 1103515245 + 12345) & 0x7fffffff; const cut = n ? x % b.length : b.length; const t = make(cols, rows); await write(t, execFileSync(core, ["picture", f, String(cut)], { maxBuffer: 1 << 28 })); await write(t, b.subarray(cut)); const got = see(t); const k = got.findIndex((v, j) => v !== want[j]); if (k >= 0 || got.length !== want.length) { bad++; first ||= `cut at ${cut}, line ${k} of ${got.length}/${want.length}:\n     ${got[k]?.slice(0, 260)}\n  is ${want[k]?.slice(0, 260)}` } }
  console.log(path.basename(f).padEnd(15), `${cols}x${rows} 40 cuts, ${bad} differ`, first);
}
