# App Store Connect API helper. Key stays local; nothing secret is printed.
import json, time, base64, subprocess, urllib.request, urllib.error, sys, os
# ASC_KEY_PATH = the .p8 file, ASC_KEY_ID, ASC_ISSUER_ID (App Store Connect > Users and Access > Integrations)
KEY = os.environ['ASC_KEY_PATH']; KID = os.environ['ASC_KEY_ID']; ISS = os.environ['ASC_ISSUER_ID']
def b64u(b): return base64.urlsafe_b64encode(b).rstrip(b'=').decode()
def der2raw(d):
    o = 2 + (1 if d[1] & 0x80 else 0); out = b''
    for _ in range(2):
        l = d[o+1]; n = d[o+2:o+2+l]; o += 2 + l; out += n.lstrip(b'\0').rjust(32, b'\0')
    return out
_tok = [None, 0]
def token():
    if _tok[0] and time.time() < _tok[1] - 60: return _tok[0]
    now = int(time.time())
    si = b64u(json.dumps({'alg': 'ES256', 'kid': KID, 'typ': 'JWT'}).encode()) + '.' + b64u(json.dumps({'iss': ISS, 'iat': now, 'exp': now + 1100, 'aud': 'appstoreconnect-v1'}).encode())
    sig = subprocess.run(['openssl', 'dgst', '-sha256', '-sign', KEY], input=si.encode(), capture_output=True, check=True).stdout
    _tok[0] = si + '.' + b64u(der2raw(sig)); _tok[1] = now + 1100; return _tok[0]
def api(method, path, body=None):
    url = path if path.startswith('http') else 'https://api.appstoreconnect.apple.com' + path
    req = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body is not None else None,
        headers={'Authorization': 'Bearer ' + token(), 'Content-Type': 'application/json'})
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                t = r.read(); return r.status, (json.loads(t) if t else {})
        except urllib.error.HTTPError as e:
            t = e.read()
            if e.code == 429: time.sleep(10 * (attempt + 1)); continue
            try: return e.code, json.loads(t)
            except Exception: return e.code, {'raw': t[:300].decode(errors='replace')}
    return 429, {}
def err(j): return '; '.join((x.get('detail') or x.get('title') or '') for x in j.get('errors', [])) or str(j)[:300]
def all_pages(path):
    out = []; c, j = api('GET', path)
    while True:
        if c != 200: raise SystemExit(f'GET {path}: {c} {err(j)}')
        out += j['data']; nxt = j.get('links', {}).get('next')
        if not nxt: return out, j
        c, j = api('GET', nxt)
