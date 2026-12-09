import sys; sys.path.insert(0, '.'); from asc import *
APP = '6759199333'
PLANS = [('premium_m1', 'ONE_MONTH', 'Enclosure Premium 1 Month'), ('premium_m3', 'THREE_MONTHS', 'Enclosure Premium 3 Months'),
         ('premium_m6', 'SIX_MONTHS', 'Enclosure Premium 6 Months'), ('premium_y1', 'ONE_YEAR', 'Enclosure Premium 1 Year')]
c, j = api('GET', f'/v1/apps/{APP}/subscriptionGroups?include=subscriptions')
grp = next((g for g in j['data'] if g['attributes']['referenceName'] == 'Enclosure Premium'), None)
if not grp:
    c, j = api('POST', '/v1/subscriptionGroups', {'data': {'type': 'subscriptionGroups', 'attributes': {'referenceName': 'Enclosure Premium'},
        'relationships': {'app': {'data': {'type': 'apps', 'id': APP}}}}})
    print('group', c, err(j) if c >= 300 else 'ok'); grp = j['data']
G = grp['id']
c, j = api('GET', f'/v1/subscriptionGroups/{G}/subscriptionGroupLocalizations')
if not j.get('data'):
    c, j = api('POST', '/v1/subscriptionGroupLocalizations', {'data': {'type': 'subscriptionGroupLocalizations', 'attributes': {'name': 'Enclosure Premium', 'locale': 'en-US'},
        'relationships': {'subscriptionGroup': {'data': {'type': 'subscriptionGroups', 'id': G}}}}})
    print('group loc', c, err(j) if c >= 300 else 'ok')
c, j = api('GET', f'/v1/subscriptionGroups/{G}/subscriptions?limit=50')
have = {s['attributes']['productId']: s['id'] for s in j['data']}
for level, (pid, period, title) in enumerate(PLANS, 1):
    if pid not in have:
        # group level 1 = highest service level; the 1-year plan is the "best" so order y1 first
        c, j = api('POST', '/v1/subscriptions', {'data': {'type': 'subscriptions', 'attributes': {'name': title, 'productId': pid,
            'subscriptionPeriod': period, 'familySharable': False, 'reviewNote': 'Unlocks Sleep Lock and Themes. Open the menu (top right) > Pay.'},
            'relationships': {'group': {'data': {'type': 'subscriptionGroups', 'id': G}}}}})
        print(pid, 'create', c, err(j) if c >= 300 else 'ok')
        if c >= 300: continue
        have[pid] = j['data']['id']
    S = have[pid]
    c, j = api('GET', f'/v1/subscriptions/{S}/subscriptionLocalizations')
    if not j.get('data'):
        c, j = api('POST', '/v1/subscriptionLocalizations', {'data': {'type': 'subscriptionLocalizations', 'attributes': {'name': title, 'locale': 'en-US',
            'description': 'Unlocks Sleep Lock and Themes in Enclosure.'}, 'relationships': {'subscription': {'data': {'type': 'subscriptions', 'id': S}}}}})
        print(pid, 'loc', c, err(j) if c >= 300 else 'ok')
json.dump({'group': G, 'subs': have}, open('ids.json', 'w'))
S = have['premium_m1']
pts, _ = all_pages(f'/v1/subscriptions/{S}/pricePoints?filter[territory]=IND&limit=200')
print('IND points', len(pts), [p['attributes']['customerPrice'] for p in pts][:60])
terr, _ = all_pages('/v1/territories?limit=200'); print('territories', len(terr))
