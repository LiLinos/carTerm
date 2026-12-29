// node both-text.mjs <core> <recording>…: the same output, never cut, in both terminals, row by row.
import { execFileSync } from "node:child_process"; import { readFileSync } from "node:fs"; import path from "node:path";
const lib = path.resolve(import.meta.dirname, "../../App/Resources/web/lib");
const { Terminal } = await import(`${lib}/xterm-headless.js`), { Unicode11Addon } = await import(`${lib}/addon-unicode11.js`);
const [core, ...files] = process.argv.slice(2), lines = s => s.split("\n").map(l => l.trimEnd()).join("\n").trimEnd().split("\n");
let differ = 0;
for (const f of files) {
  const raw = readFileSync(f), nl = raw.indexOf(10), [cols, rows] = raw.subarray(0, nl).toString().split(" ").map(Number);
  const t = new Terminal({ cols, rows, scrollback: 50000, allowProposedApi: true }); t.loadAddon(new Unicode11Addon()); t.unicode.activeVersion = "11";
  await new Promise(r => t.write(raw.subarray(nl + 1).toString(), r));
  const b = t.buffer.active; let s = "";
  for (let i = 0; i < b.length; i++) s += (i ? "\n" : "") + b.getLine(i).translateToString(true);
  const x = lines(s), c = lines(execFileSync(core, ["text", f], { maxBuffer: 1 << 28 }).toString()), at = x.findIndex((l, i) => l !== c[i]);
  if (at < 0 && x.length === c.length) continue;
  differ++; if (differ <= 4) console.log(path.basename(f), `${cols}x${rows}`, x.length, "/", c.length, "lines; line", at, "\n  xterm", JSON.stringify(x[at])?.slice(0, 110), "\n  core ", JSON.stringify(c[at])?.slice(0, 110));
}
console.log(differ, "of", files.length, "differ without any cut");
