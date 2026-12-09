import sys; sys.path.insert(0, '.'); from asc import *
ids = json.load(open('ids.json'))
OWN = {'IND': ('INR', [19, 49, 89, 169]), 'USA': ('USD', [1, 2.49, 4.49, 8.49]), 'GBR': ('GBP', [1, 2.49, 4.49, 7.99]),
 'DEU': ('EUR', [1, 2.49, 4.49, 7.99]), 'FRA': ('EUR', [1, 2.49, 4.49, 7.99]), 'AUS': ('AUD', [1.49, 3.79, 6.99, 12.99]),
 'CAN': ('CAD', [1.29, 3.29, 5.99, 10.99]), 'ARE': ('AED', [3.99, 9.99, 17.99, 32.99]), 'SAU': ('SAR', [3.99, 9.99, 17.99, 32.99]),
 'JPN': ('JPY', [150, 380, 690, 1300]), 'BRA': ('BRL', [2.99, 7.49, 13.99, 25.99]), 'MEX': ('MXN', [15, 39, 69, 129]),
 'TUR': ('TRY', [24.99, 64.99, 114.99, 219.99]), 'ZAF': ('ZAR', [14.99, 37.99, 67.99, 129.99]), 'IDN': ('IDR', [9900, 24900, 44900, 84900]),
 'PHL': ('PHP', [29, 75, 135, 259]), 'VNM': ('VND', [15000, 39000, 69000, 129000]), 'PAK': ('PKR', [79, 199, 359, 679]),
 'BGD': ('BDT', [29, 75, 135, 259]), 'NPL': ('NPR', [29, 75, 139, 269]), 'NGA': ('NGN', [499, 1250, 2250, 4250]), 'EGY': ('EGP', [19.99, 49.99, 89.99, 169.99])}
terr, _ = all_pages('/v1/territories?limit=200'); cur = {t['id']: t['attributes']['currency'] for t in terr}
for idx, pid in enumerate(['premium_m1', 'premium_m3', 'premium_m6', 'premium_y1']):
    S = ids['subs'][pid]
    # availability: every territory, and new ones automatically
    c, j = api('POST', '/v1/subscriptionAvailabilities', {'data': {'type': 'subscriptionAvailabilities', 'attributes': {'availableInNewTerritories': True},
        'relationships': {'subscription': {'data': {'type': 'subscriptions', 'id': S}}, 'availableTerritories': {'data': [{'type': 'territories', 'id': t} for t in cur]}}}})
    print(pid, 'availability', c, '' if c < 300 else err(j))
    ind = [p for p in all_pages(f'/v1/subscriptions/{S}/pricePoints?filter[territory]=IND&limit=200')[0] if float(p['attributes']['customerPrice']) == OWN['IND'][1][idx]][0]
    eq, _ = all_pages(f'/v1/subscriptionPricePoints/{ind["id"]}/equalizations?limit=200&include=territory')
    chosen = {'IND': ind['id']}; shown = {}
    for p in eq: chosen[p['relationships']['territory']['data']['id']] = p['id']
    for t, (cc, lst) in OWN.items():
        if t == 'IND': continue
        if cur.get(t) != cc: shown[t] = f'kept Apple (currency {cur.get(t)})'; continue
        pts, _ = all_pages(f'/v1/subscriptions/{S}/pricePoints?filter[territory]={t}&limit=200')
        best = min(pts, key=lambda p: abs(float(p['attributes']['customerPrice']) - lst[idx]))
        chosen[t] = best['id']; shown[t] = f"{cc} {best['attributes']['customerPrice']}" + ('' if abs(float(best['attributes']['customerPrice']) - lst[idx]) < 0.005 else f' (wanted {lst[idx]})')
    rel, inc = [], []
    for n, (t, pp) in enumerate(chosen.items()):
        lid = '${p%d}' % n; rel.append({'type': 'subscriptionPrices', 'id': lid})
        inc.append({'type': 'subscriptionPrices', 'id': lid, 'attributes': {'preserveCurrentPrice': False},
            'relationships': {'subscriptionPricePoint': {'data': {'type': 'subscriptionPricePoints', 'id': pp}}, 'territory': {'data': {'type': 'territories', 'id': t}}}})
    c, j = api('PATCH', f'/v1/subscriptions/{S}', {'data': {'type': 'subscriptions', 'id': S, 'relationships': {'prices': {'data': rel}}}, 'included': inc})
    print(pid, 'prices', len(chosen), 'territories ->', c, '' if c < 300 else err(j)[:400])
    print('  ', '; '.join(f'{k} {v}' for k, v in shown.items()))
