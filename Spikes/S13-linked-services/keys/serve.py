#!/usr/bin/env python3
"""S13, item 1: the service's side. Signs challenges and checks a device's answers with the
system's `ssh-keygen -Y`, as the service would. serve.py <folder for keys and results> [port]"""
import base64, http.server, json, os, subprocess, sys, tempfile, time
D, PORT = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 41740
HERE = os.path.dirname(os.path.abspath(__file__)); KEYGEN = os.environ.get('KEYGEN', 'ssh-keygen'); NS = 'carterm-link'
os.makedirs(D, exist_ok=True); KEY = os.path.join(D, 'host')
if not os.path.exists(KEY): subprocess.run([KEYGEN, '-q', '-t', 'ecdsa', '-b', '256', '-N', '', '-C', 'service', '-f', KEY], check=True)
PUB = ' '.join(open(KEY + '.pub').read().split()[:2]); asked = {}

def sign(message):
    return subprocess.run([KEYGEN, '-Y', 'sign', '-q', '-f', KEY, '-n', NS], input=message, capture_output=True, check=True).stdout.decode()

def verify(key, sig, message, namespace=NS):
    with tempfile.TemporaryDirectory(dir=D) as t:
        open(f'{t}/allowed', 'w').write(f'device namespaces="{namespace}" {key}\n'); open(f'{t}/sig', 'w').write(sig)
        return subprocess.run([KEYGEN, '-Y', 'verify', '-q', '-f', f'{t}/allowed', '-I', 'device', '-n', namespace, '-s', f'{t}/sig'], input=message, capture_output=True).returncode == 0

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, body, kind='application/json'):
        body = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(200); self.send_header('Content-Type', kind); self.send_header('Content-Length', str(len(body))); self.send_header('Cache-Control', 'no-store'); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        path, _, query = self.path.partition('?'); q = dict(p.split('=', 1) for p in query.split('&') if '=' in p)
        if path in ('/page.html', '/sshsig.js'):
            return self.reply(open(os.path.join(HERE, path[1:]), 'rb').read(), 'text/html; charset=utf-8' if path.endswith('html') else 'text/javascript')
        if path == '/asks':
            t = time.time(); asks = [os.urandom(32) for _ in range(int(q.get('n', 100)))]; asked[q.get('run', '')] = asks
            out = [{'ask': base64.b64encode(a).decode(), 'sig': sign(a)} for a in asks]
            print(f"  signed {len(asks)} in {(time.time() - t) / len(asks) * 1000:.1f} ms each", flush=True)
            return self.reply({'service': PUB, 'asks': out})
        self.send_response(404); self.end_headers()
    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if self.path == '/say':
            print(json.dumps(b, ensure_ascii=False), flush=True); open(os.path.join(D, 'said.jsonl'), 'a').write(json.dumps(b) + '\n')
            return self.reply({})
        if self.path == '/answers':
            asks, t = asked[b['run']], time.time()
            good = sum(verify(b['key'], s, a) for s, a in zip(b['answers'], asks))
            ms = (time.time() - t) / len(asks) * 1000
            # What must fail: another message, another namespace, another key.
            bad = [verify(b['key'], b['answers'][0], asks[1]), verify(b['key'], b['answers'][0], asks[0], 'carterm-list'), verify(PUB, b['answers'][0], asks[0])]
            known = os.path.join(D, 'device-' + b['run'].split('-')[0])
            again = os.path.exists(known) and open(known).read() == b['key']; open(known, 'w').write(b['key'])
            return self.reply({'deviceGood': f"{good}/{len(asks)}", 'serviceVerifyMs': round(ms, 1), 'serviceRefused': [not x for x in bad], 'sameKeyAsBefore': again})
        self.send_response(404); self.end_headers()

print('service key', PUB[:60], flush=True)
http.server.ThreadingHTTPServer(('127.0.0.1', PORT), H).serve_forever()
