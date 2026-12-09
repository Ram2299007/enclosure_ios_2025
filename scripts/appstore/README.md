# App Store Connect products (StoreKit)

Python scripts that created the in-app products of Enclosure (app id 6759199333) through the
App Store Connect API. The API key (.p8) stays on the Mac; `asc.py` holds only its path, key id and issuer id.

1. `subs1.py` – subscription group "Enclosure Premium" + premium_m1/m3/m6/y1 with en-US names
2. `subs2.py` – availability in every territory + prices (India base, Apple equalization, own price in 21 countries)
3. `ads.py`   – 20 consumable ad packs ad_t{1-4}_d{1,3,7,15,30}, India price = tier rate x days, Apple converts the rest
4. `shots.py` – App Review screenshots (put the PNGs in ../review/) -> products become READY_TO_SUBMIT

Run from this folder with ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID set: `python3 subs1.py` etc. (they skip what already exists, except prices which are set again).
