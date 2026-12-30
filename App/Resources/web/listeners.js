// The ports that programs listen on, read from what the script on that machine said, as carTerm on
// the Mac reads it (`RemoteListeners`, which a test holds this to): technical-design.md §22.12.
// Nothing here knows of a page.

// `127.0.0.1:8384`, `[::]:22`, `10.1.2.3%tailscale0:61944`; cut: what stands before the number.
function apart(s, cut = ':') {
  const n = s.lastIndexOf(cut), port = s.slice(n + 1);
  return n < 0 || !/^\d+$/.test(port) ? null : { address: s.slice(0, n).replace(/%.*$/, '').replace(/^\[(.*)\]$/, '$1'), port: +port, process: null };
}

// `LISTEN 0 4096 127.0.0.1:8384 0.0.0.0:* users:(("syncthing",pid=583,fd=17))`
const ofSS = lines => lines.map(l => {
  const f = l.split(/[ \t]+/).filter(Boolean), r = f.length >= 4 && f[0] === 'LISTEN' ? apart(f[3]) : null;
  if (r) r.process = /\(\("([^"]*)"/.exec(l)?.[1] ?? null;
  return r;
});

// A Mac: `tcp4 0 0 127.0.0.1.8384 *.* LISTEN 0 0 131072 131072 syncthing:583 00180 …`; a name with
// spaces comes in several words, and older systems have no name.
const ofNetstat = lines => lines.map(l => {
  const f = l.split(/ +/).filter(Boolean), state = f.indexOf('LISTEN'), r = f.length >= 6 && f[0].startsWith('tcp') && state >= 0 ? apart(f[3], '.') : null;
  if (!r) return null;
  if (r.address === '*') r.address = f[0].startsWith('tcp4') ? '0.0.0.0' : '::';
  const from = f.findIndex((w, i) => i > state && !/^\d+$/.test(w)), last = from < 0 ? -1 : f.findIndex((w, i) => i >= from && /:\d+$/.test(w));
  if (last >= 0) r.process = f.slice(from, last + 1).join(' ').replace(/:\d+$/, '');
  return r;
});

// `p583`, `csyncthing`, then `f17` and `n127.0.0.1:8384` for each.
function ofLsof(lines) {
  let process = null;
  return lines.map(l => {
    if (l[0] === 'c') process = l.slice(1);
    const r = l[0] === 'n' ? apart(l.slice(1)) : null;
    return r && { ...r, address: r.address === '*' ? '0.0.0.0' : r.address, process };
  });
}

// `0: 0100007F:20C0 00000000:0000 0A …`: 0A is LISTEN; each word of an address is little-endian.
const ofProc = lines => lines.map(l => {
  const f = l.split(/ +/).filter(Boolean), [h, port] = f[3] === '0A' ? f[1].split(':') : [];
  if (!port) return null;
  const b = h.match(/.{8}/g)?.flatMap(w => w.match(/../g).reverse().map(x => parseInt(x, 16))) ?? [];
  const address = b.length === 4 ? b.join('.') : b.slice(0, 15).some(x => x) || b[15] > 1 ? b.flatMap((x, i) => (i % 2 ? [] : [(x << 8 | b[i + 1]).toString(16)])).join(':') : b[15] ? '::1' : '::';
  return { address, port: parseInt(port, 16), process: null };
});

const ways = { '#proc': ofProc, '#netstat': ofNetstat, '#lsof': ofLsof };
// [{ address, port, process }], each once, by port and address.
export function listeners(out) {
  const lines = out.split('\n').filter(Boolean), way = ways[lines[0]], seen = new Set();
  return (way ? way(lines.slice(1)) : ofSS(lines)).filter(l => l && !seen.has(`${l.address} ${l.port}`) && seen.add(`${l.address} ${l.port}`))
    .sort((a, b) => a.port - b.port || (a.address < b.address ? -1 : 1));
}

// What is no page, by the program: first what every machine runs (`PortRow.systemServices`).
const others = new Set(['sshd', 'sshd-session', 'systemd', 'systemd-resolve', 'systemd-resolved', 'rpcbind', 'cupsd', 'launchd', 'chronyd', 'dnsmasq', 'avahi-daemon', 'rpc.statd', 'rpc.mountd', 'tailscaled', 'ControlCenter', 'rapportd',
  'AirPlay Receiver', 'IPNExtension', 'postgres', 'mysqld', 'mariadbd', 'redis-server', 'valkey-server', 'mongod', 'mongos', 'memcached', 'mosquitto', 'epmd', 'smbd', 'nmbd', 'nfsd', 'master', 'exim4', 'dovecot', 'named', 'unbound', 'vsftpd', 'proftpd', 'x11vnc', 'Xvnc', 'xrdp', 'kdc', 'krb5kdc',
  'svchost', 'lsass', 'wininit', 'services', 'spoolsv']);
// And where the machine does not say whose it is: what usually is there.
const usual = { 21: 'ftp', 22: 'ssh', 23: 'telnet', 25: 'smtp', 53: 'dns', 88: 'kerberos', 110: 'pop3', 111: 'rpcbind', 135: 'rpc', 139: 'smb', 143: 'imap', 389: 'ldap', 443: 'https', 445: 'smb', 465: 'smtp', 548: 'afp', 587: 'smtp', 636: 'ldap', 853: 'dns', 873: 'rsync', 993: 'imap', 995: 'pop3', 1433: 'sqlserver', 1521: 'oracle', 1883: 'mqtt', 2049: 'nfs', 3306: 'mysql', 3389: 'rdp', 5355: 'llmnr', 5357: 'wsd', 5432: 'postgres', 5672: 'amqp', 5900: 'vnc', 6379: 'redis', 9092: 'kafka', 11211: 'memcached', 27017: 'mongodb' };
// carTerm's own.
const ours = new Set(['carterm-service', 'carterm-keeper', 'CarTerm']);
const local = ['0.0.0.0', '::', '*', '127.0.0.1', '::1'];

// What the list has, seen from that machine: [{ to: 'localhost:5173', port, name, isPage }]. First
// the programs that say who they are, last what is no page. served: the numbers at which Tailscale
// itself listens there for carTerm, at addresses of its own; on Linux nobody but root sees whose.
export function places(out, served = []) {
  const all = new Map();
  for (const l of listeners(out)) {
    // One of a single network card, without which it is no address.
    if (/^fe80:/i.test(l.address)) continue;
    if (served.includes(l.port) && (l.process ? ['tailscaled', 'IPNExtension'].includes(l.process) : !local.includes(l.address))) continue;
    const to = `${local.includes(l.address) ? 'localhost' : l.address.includes(':') ? `[${l.address}]` : l.address}:${l.port}`, known = all.get(to);
    if (known) known.name ||= l.process; else all.set(to, { to, port: l.port, name: l.process });
  }
  const rank = p => (p.isPage ? (p.name ? 0 : 1) : 2);
  return [...all.values()].filter(p => !ours.has(p.name))
    .map(p => ({ ...p, name: p.name || usual[p.port] || '', isPage: p.name ? !others.has(p.name) && p.port !== 443 : !usual[p.port] }))
    .sort((a, b) => rank(a) - rank(b) || a.port - b.port);
}
