import sys; sys.path.insert(0, '.'); from asc import *
APP = '6759199333'
TIERS = {1: ('Basic', 500, 250), 2: ('Standard', 1000, 500), 3: ('Plus', 2000, 1000), 4: ('Max', 4000, 2000)}
DAYS = [1, 3, 7, 15, 30]
have = {p['attributes']['productId']: p['id'] for p in all_pages(f'/v1/apps/{APP}/inAppPurchasesV2?limit=200')[0]}
terr, _ = all_pages('/v1/territories?limit=200'); allT = [{'type': 'territories', 'id': t['id']} for t in terr]
for t, (name, reach, rate) in TIERS.items():
    for d in DAYS:
        sku = f'ad_t{t}_d{d}'; inr = rate * d; dw = '1 day' if d == 1 else f'{d} days'; title = f'Ad {name}' if d == 1 else f'Ad {name} {dw}'
        if sku not in have:
            c, j = api('POST', '/v2/inAppPurchases', {'data': {'type': 'inAppPurchases', 'attributes': {'name': title, 'productId': sku,
                'inAppPurchaseType': 'CONSUMABLE', 'familySharable': False, 'reviewNote': 'Ad pack: shows the user\'s promoted post to about %d people a day for %s. Bought on the Promote Post screen.' % (reach, dw)},
                'relationships': {'app': {'data': {'type': 'apps', 'id': APP}}}}})
            if c >= 300: print(sku, 'create', c, err(j)); continue
            have[sku] = j['data']['id']
        I = have[sku]; out = [sku]
        c, j = api('POST', '/v1/inAppPurchaseLocalizations', {'data': {'type': 'inAppPurchaseLocalizations', 'attributes': {'name': title, 'locale': 'en-US',
            'description': f'Reach about {reach} people over 1-30 days.' if d == 1 else f'Reach about {reach} people a day for {dw}.'}, 'relationships': {'inAppPurchaseV2': {'data': {'type': 'inAppPurchases', 'id': I}}}}})
        out.append('loc %d' % c if c >= 300 and c != 409 else 'loc ok')
        c, j = api('POST', '/v1/inAppPurchaseAvailabilities', {'data': {'type': 'inAppPurchaseAvailabilities', 'attributes': {'availableInNewTerritories': True},
            'relationships': {'inAppPurchase': {'data': {'type': 'inAppPurchases', 'id': I}}, 'availableTerritories': {'data': allT}}}})
        out.append('avail ok' if c < 300 else 'avail %d %s' % (c, err(j)[:120]))
        pts, _ = all_pages(f'/v2/inAppPurchases/{I}/pricePoints?filter[territory]=IND&limit=200')
        best = min(pts, key=lambda p: abs(float(p['attributes']['customerPrice']) - inr))
        c, j = api('POST', '/v1/inAppPurchasePriceSchedules', {'data': {'type': 'inAppPurchasePriceSchedules',
            'relationships': {'inAppPurchase': {'data': {'type': 'inAppPurchases', 'id': I}}, 'baseTerritory': {'data': {'type': 'territories', 'id': 'IND'}},
                'manualPrices': {'data': [{'type': 'inAppPurchasePrices', 'id': '${p0}'}]}}},
            'included': [{'type': 'inAppPurchasePrices', 'id': '${p0}', 'attributes': {'startDate': None},
                'relationships': {'inAppPurchasePricePoint': {'data': {'type': 'inAppPurchasePricePoints', 'id': best['id']}}}}]})
        bp = float(best['attributes']['customerPrice'])
        out.append(f'price INR {bp:g}' + ('' if abs(bp - inr) < 0.5 else f' (wanted {inr})') + ('' if c < 300 else f' FAILED {c} {err(j)[:150]}'))
        print(' | '.join(out), flush=True)
