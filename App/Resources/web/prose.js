// A Markdown file, set for reading (technical-design.md §22.11).
import { inline, cells } from './talk.js';

const el = (tag, name, ...inside) => { const e = document.createElement(tag); if (name) e.className = name; e.append(...inside); return e; };
const fence = /^(\s*)(```+|~~~+)\s*(\S*)/, head = /^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$/, rule = /^\s{0,3}([-*_])(\s*\1){2,}\s*$/, item = /^(\s*)([-*+]|\d{1,9}[.)])(\s+|$)(.*)$/;
const under = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/, isWide = c => /[\u2E80-\u9FFF\uF900-\uFAFF\uFF00-\uFF60]/.test(c);

// go(path): a link to another file; picture(path, alt): an element for one.
export function prose(text, { go, picture }) {
  // A pair of brackets with an address: talk.js takes only those of the web.
  const image = /!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?(?:\s+["'(][^)]*)?\)|<img\b[^>]*?\bsrc=["']([^"']+)["'][^>]*>/gi, link = /\[((?:[^\[\]]|\[[^\]]*\])+)\]\(\s*<?(?!https?:)([^)\s>]+)>?(?:\s+["'(][^)]*)?\)/g;
  const web = /^(?:https?:|data:)/i;
  const words = s => {
    const out = [];
    let last = 0;
    // Not inside of code.
    const code = [...s.matchAll(/(`+)(?!`).+?(?<!`)\1(?!`)/g)].map(m => [m.index, m.index + m[0].length]), free = m => !code.some(([a, z]) => m.index >= a && m.index < z);
    const all = [...s.matchAll(image), ...s.matchAll(link)].filter(free).sort((a, b) => a.index - b.index);
    for (const m of all) {
      if (m.index < last) continue;
      out.push(...plain(s.slice(last, m.index)));
      last = m.index + m[0].length;
      if (m[0][0] === '[') {
        const to = m[2], a = el('a', '', ...words(m[1]));
        if (to[0] === '#') a.onclick = () => root.querySelector(`[data-name="${CSS.escape(decodeURIComponent(to.slice(1)).toLowerCase())}"]`)?.scrollIntoView();
        else if (!/^[a-z][\w+.-]*:/i.test(to)) { a.onclick = () => go(decodeURI(to.replace(/[#?].*$/, ''))); }
        a.role = 'link';
        out.push(a);
      } else {
        const src = m[2] ?? m[3], alt = m[1] ?? '';
        // Nothing is fetched from elsewhere without being asked for.
        out.push(...(web.test(src) ? inline(`[${alt || src}](${src})`) : [picture(decodeURI(src.replace(/[#?].*$/, '')), alt)]));
      }
    }
    out.push(...plain(s.slice(last)));
    return out;
  };
  // Without the marks of HTML, but for what is written as code; `<https://…>` is an address.
  const marks = /(`+)(?!`).+?(?<!`)\1(?!`)|<(https?:\/\/[^\s<>]+|[\w.+-]+@[\w.-]+)>|<!--.*?-->|<\/[a-z][\w-]*\s*>|<[a-z][\w-]*(?:\s+[a-z_:@][\w.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*\/?>|&(nbsp|amp|lt|gt|quot);/gi;
  const bare = (all, code, to, sign) => code ? all : to ? /^http[^[\]]+$/i.test(to) ? `[${to}](${to})` : to : sign ? { nbsp: '\u00A0', amp: '&', lt: '<', gt: '>', quot: '"' }[sign.toLowerCase()] : '';
  // `\*` is a star.
  const plain = s => inline(s.replace(marks, bare)).map(x => typeof x === 'string' ? x.replace(/\\([\\`*_{}\[\]()#+\-.!|~<>])/g, '$1') : x);
  const paragraph = lines => {
    const out = [];
    lines.forEach((l, i) => {
      const s = l.trim(), old = i && lines[i - 1];
      if (i) out.push(/( {2,}|\\)$/.test(old) || /<br\s*\/?>\s*$/i.test(old) ? el('br') : isWide(old.trimEnd().at(-1) ?? '') && isWide(s[0] ?? '') ? '' : ' ');
      out.push(...words(s.replace(/\\$/, '')));
    });
    return el('p', '', ...out);
  };
  const blocks = (lines) => {
    const out = [];
    let own = [];
    const close = () => { if (own.length) { const p = paragraph(own); if (p.textContent.trim() || p.querySelector('i, img')) out.push(p); own = []; } };
    for (let i = 0; i < lines.length; i++) {
      const s = lines[i];
      let m;
      if ((m = fence.exec(s))) {
        close();
        const code = [], end = m[2], lead = m[1].length;
        while (++i < lines.length && !lines[i].trimStart().startsWith(end)) code.push(lines[i].slice(0, lead).trim() ? lines[i] : lines[i].slice(lead));
        out.push(el('pre', '', code.join('\n')));
      } else if (!s.trim()) close();
      else if ((m = head.exec(s))) { close(); const h = el('h' + m[1].length, '', ...words(m[2])); h.dataset.name = h.textContent.toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, '').trim().replace(/\s/g, '-'); out.push(h); }
      else if (own.length && /^\s{0,3}(=+|-{2,})\s*$/.test(s)) { const h = el(s.trim()[0] === '=' ? 'h1' : 'h2', '', ...paragraph(own).childNodes); own = []; out.push(h); }
      else if (rule.test(s)) { close(); out.push(el('hr')); }
      else if (s.includes('|') && under.test(lines[i + 1] ?? '') && lines[i + 1].includes('-') && lines[i + 1].includes('|')) {
        close();
        const sides = cells(lines[i + 1]).map(c => (/^:.*:$/.test(c) ? 'center' : /:$/.test(c) ? 'right' : '')), t = el('table');
        const row = (l, tag) => t.append(el('tr', '', ...cells(l).map((c, n) => { const e = el(tag, '', ...words(c)); if (sides[n]) e.style.textAlign = sides[n]; return e; })));
        row(s, 'th');
        for (i += 2; i < lines.length && lines[i].includes('|') && lines[i].trim(); i++) row(lines[i], 'td');
        i--;
        out.push(el('div', 'table', t));
      } else if (/^\s{0,3}>/.test(s)) {
        close();
        const q = [];
        for (; i < lines.length && lines[i].trim() && (/^\s{0,3}>/.test(lines[i]) || !item.test(lines[i]) && !head.test(lines[i])); i++) q.push(lines[i].replace(/^\s{0,3}>\s?/, ''));
        i--;
        out.push(el('blockquote', '', ...blocks(q)));
      } else if ((m = item.exec(s)) && (!own.length || /^[-*+]|^1[.)]/.test(m[2]))) {
        close();
        const lead = m[1].length, ordered = /\d/.test(m[2]), list = el(ordered ? 'ol' : 'ul');
        if (ordered && parseInt(m[2]) !== 1) list.start = parseInt(m[2]);
        // Each with all that is under it, further in than where it begins.
        for (; i < lines.length; ) {
          const n = item.exec(lines[i]);
          if (!n || n[1].length > lead + 1 || /\d/.test(n[2]) !== ordered || rule.test(lines[i])) break;
          const inner = n[1].length + n[2].length + Math.min(4, n[3].length || 1), part = [n[4]];
          for (i++; i < lines.length; i++) {
            const l = lines[i], from = l.length - l.trimStart().length;
            if (l.trim() && from <= lead && (item.test(l) || !lines[i - 1].trim() || head.test(l) || fence.test(l))) break;
            if (l.trim() && from > lead && from < inner && item.test(l)) { part.push(l.slice(from)); continue; }
            part.push(l.slice(0, inner).trim() ? l.trimStart() : l.slice(inner));
          }
          const li = el('li'), task = /^\[([ xX])\]\s+/.exec(part[0]);
          if (task) { part[0] = part[0].slice(task[0].length); li.className = task[1] === ' ' ? 'task' : 'task done'; }
          const inside = blocks(part);
          // Close together, unless there is more than a line of text in it.
          li.append(...inside.flatMap((e, k) => (e.tagName === 'P' && !k ? [...e.childNodes] : [e])));
          list.append(li);
        }
        i--;
        out.push(list);
      } else if (!own.length && /^( {4}|\t)/.test(s)) {
        const code = [];
        for (; i < lines.length && (/^( {4}|\t)/.test(lines[i]) || !lines[i].trim()); i++) code.push(lines[i].replace(/^( {4}|\t)/, ''));
        i--;
        out.push(el('pre', '', code.join('\n').trimEnd()));
      } else own.push(s);
    }
    close();
    return out;
  };
  const root = el('article');
  // What it says about itself at the beginning is not for reading.
  text = text.replace(/^\uFEFF/, '').replace(/^---\n[\s\S]*?\n---\n/, '').replace(/<!--[\s\S]*?-->/g, '');
  root.append(...blocks(text.split('\n')));
  return root;
}
