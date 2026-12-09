import sys, os, hashlib; sys.path.insert(0, '.'); from asc import *
APP = '6759199333'; R = '../review/'
def upload(kind, relName, relType, relId, path):
    data = open(path, 'rb').read()
    c, j = api('GET', f'/v1/{relType}/{relId}/appStoreReviewScreenshot')
    if c == 200 and j.get('data'):
        st = j['data']['attributes'].get('assetDeliveryState', {}).get('state')
        if st in ('COMPLETE', 'UPLOAD_COMPLETE'): return 'already'
        api('DELETE', f"/v1/{kind}/{j['data']['id']}")
    c, j = api('POST', f'/v1/{kind}', {'data': {'type': kind, 'attributes': {'fileName': os.path.basename(path), 'fileSize': len(data)},
        'relationships': {relName: {'data': {'type': relType, 'id': relId}}}}})
    if c >= 300: return f'reserve {c} {err(j)[:150]}'
    sid = j['data']['id']
    for op in j['data']['attributes']['uploadOperations']:
        part = data[op['offset']:op['offset'] + op['length']]
        cmd = ['curl', '-sS', '--fail', '-X', op['method'], '--data-binary', '@-', '-o', '/dev/null', '-w', '%{http_code}']
        for h in op.get('requestHeaders', []): cmd += ['-H', h['name'] + ': ' + h['value']]
        r = subprocess.run(cmd + [op['url']], input=part, capture_output=True)
        if r.returncode != 0: return f'upload failed {r.stdout.decode()} {r.stderr.decode()[:150]}'
    c, j = api('PATCH', f'/v1/{kind}/{sid}', {'data': {'type': kind, 'id': sid, 'attributes': {'uploaded': True, 'sourceFileChecksum': hashlib.md5(data).hexdigest()}}})
    return 'ok' if c < 300 else f'commit {c} {err(j)[:150]}'
ids = json.load(open('ids.json'))
for pid, S in ids['subs'].items():
    print(pid, upload('subscriptionAppStoreReviewScreenshots', 'subscription', 'subscriptions', S, R + pid + '.png'), flush=True)
iaps = {p['attributes']['productId']: p['id'] for p in all_pages(f'/v1/apps/{APP}/inAppPurchasesV2?limit=200')[0]}
for sku in sorted(iaps):
    print(sku, upload('inAppPurchaseAppStoreReviewScreenshots', 'inAppPurchaseV2', 'inAppPurchases', iaps[sku], R + 'ad.png'), flush=True)
time.sleep(20)
for pid, S in ids['subs'].items(): print(pid, api('GET', f'/v1/subscriptions/{S}')[1]['data']['attributes']['state'])
for sku in sorted(iaps): print(sku, api('GET', f'/v2/inAppPurchases/{iaps[sku]}')[1]['data']['attributes']['state'])
