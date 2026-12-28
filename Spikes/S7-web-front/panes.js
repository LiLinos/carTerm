// Experiment S7 ②: several of the Mac's terminals in one page, over one connection.
import { Screen } from '/screen.js';
const panes = new Map(), say = m => ws.send(JSON.stringify(m)), sleep = ms => new Promise(r => setTimeout(r, ms));
// `base`: a number is not used again soon, bytes of the old stream may still be on their way.
let ws, base = 0, tabs = [], colors, typed = 0, frames = [], received = 0;
const cursor = p => { const b = p.screen.term?.buffer.active; return b ? [b.baseY + b.cursorY + p.screen.trimmed, b.cursorX].join() : ''; };
(function tick(last) { requestAnimationFrame(t => { frames.push(t - last); tick(t); }); })(performance.now());

async function bytes(b) {
  const p = panes.get(b[1]); let d = b.subarray(2); received += b.length;
  if (!p) return;
  const done = () => say({ t: 'ack', stream: b[1], bytes: b.length - 2 });
  if (b[0] === 0) return p.screen.write(d, done);
  if (b[0] === 2) d = new Uint8Array(await new Response(new Blob([d]).stream().pipeThrough(new DecompressionStream('deflate-raw'))).arrayBuffer());
  const m = p.next; p.pictures++;
  p.screen.wide = 0; p.screen.setSize(12);
  p.screen.show(d, m.cols, m.rows, m.more, 2000, () => { done(); p.shown = true; });
}

window.lab = {
  connect: () => new Promise((yes, no) => {
    ws = new WebSocket(location.origin.replace(/^http/, 'ws') + '/ws'); ws.binaryType = 'arraybuffer'; ws.onerror = no;
    // Each terminal's messages in their order, none waiting for another's.
    ws.onmessage = m => {
      if (typeof m.data !== 'string') { const b = new Uint8Array(m.data), p = panes.get(b[1]); if (p) p.order = p.order.then(() => bytes(b)); return; }
      const j = JSON.parse(m.data);
      if (j.t === 'tabs') { tabs = j.tabs; colors = j.colors.terminal; yes(tabs.length); }
      if (j.t === 'screen') { const p = panes.get(j.stream); if (p) p.order = p.order.then(() => { p.next = j; }); }
      if (j.t === 'pong') lab.pong?.(j.n);
    };
  }),
  async open(which) {
    const across = Math.ceil(Math.sqrt(which.length)), grid = document.getElementById('grid');
    grid.style.gridTemplateColumns = `repeat(${across}, 1fr)`; grid.replaceChildren();
    say({ t: 'close' }); panes.clear(); base = (base + 20) % 240;
    which.forEach((tab, i) => {
      const pane = document.createElement('div'), scroll = document.createElement('div'), sheet = document.createElement('div');
      pane.className = 'pane'; scroll.className = 'scroll'; sheet.className = 'sheet'; scroll.append(sheet); pane.append(scroll); grid.append(pane);
      const p = { screen: new Screen(scroll, sheet), order: Promise.resolve(), shown: false, pictures: 0, tab }; p.screen.setColors(colors); panes.set(base + i + 1, p);
      say({ t: 'open', stream: base + i + 1, tab: tabs[tab].id, lines: 2000, beside: true });
    });
    const t = performance.now(); while ([...panes.values()].some(p => !p.shown)) { if (performance.now() - t > 15000) throw new Error('never shown'); await sleep(5); } return Math.round(performance.now() - t);
  },
  // From the key to its letter drawn, in ms.
  async type(nth, count, pause) {
    const stream = base + nth, p = panes.get(stream), out = []; let lost = 0;
    for (let i = 0; i < count; i++) {
      const was = cursor(p), t = performance.now();
      const seen = new Promise(yes => { p.screen.onDraw = () => { if (cursor(p) !== was) yes(performance.now()); }; });
      say({ t: 'text', stream, n: ++typed, text: 'abcdefghij'[i % 10], enter: false });
      const at = await Promise.race([seen, sleep(8000).then(() => null)]);
      p.screen.onDraw = null; if (at == null) lost++; else out.push(at - t);
      await sleep(pause);
      if (i % 10 === 9) { say({ t: 'key', stream, key: 'ctrl+u' }); await sleep(250); }
    }
    return { out, lost };
  },
  get extensions() { return ws.extensions; },
  begin() { frames = []; received = 0; for (const p of panes.values()) p.pictures = 0; },
  end: () => ({ worst: Math.max(...frames), slow: frames.filter(f => f > 34).length, frames: frames.length, received, pictures: [...panes.values()].map(p => p.pictures) }),
  text: nth => { const b = panes.get(base + nth).screen.term.buffer.active, o = []; for (let i = 0; i < b.length; i++) { const l = b.getLine(i), s = l.translateToString(!b.getLine(i + 1)?.isWrapped); if (l.isWrapped && o.length) o[o.length - 1] += s; else o.push(s); } return o; },
};
