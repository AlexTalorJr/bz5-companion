#!/usr/bin/env python3
"""v0.2.50+249 — зеркало lib/services/sun_times.dart.

Построчный перенос расчёта восхода и заката (NOAA, зенит 90,833°, UTC;
пересечения зенита с безопасным шагом и бисекцией до 0,5 с) на Python. Зачем: Dart в контейнере Друга не исполняется, а CI-тест
(test/sun_times_test.dart) видит только итог. Зеркало сверяется с той же
таблицей эталона test/data/sun_reference.json (Python astral) в гейте
regress (часть DV) — расхождение формул ловится до CI.

Изменили формулу в sun_times.dart — меняйте здесь так же, построчно.

Запуск:  python3 tools/mirror_sun.py [<корень>]   → 0 совпало, 1 нет
"""
import json
import math
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

ZENITH = 90.833
SEARCH_DAYS = 400


def _rad(d):
    return d * math.pi / 180.0


def _deg(r):
    return r * 180.0 / math.pi


def _julian(utc):
    return utc.timestamp() * 1000.0 / 86400000.0 + 2440587.5


def _cent(jd):
    return (jd - 2451545.0) / 36525.0


def _geom_mean_long_sun(t):
    l0 = 280.46646 + t * (36000.76983 + t * 0.0003032)
    return l0 % 360.0


def _geom_mean_anomaly_sun(t):
    return 357.52911 + t * (35999.05029 - 0.0001537 * t)


def _eccentricity(t):
    return 0.016708634 - t * (0.000042037 + 0.0000001267 * t)


def _eq_of_center(t):
    m = _rad(_geom_mean_anomaly_sun(t))
    return (math.sin(m) * (1.914602 - t * (0.004817 + 0.000014 * t)) +
            math.sin(2 * m) * (0.019993 - 0.000101 * t) +
            math.sin(3 * m) * 0.000289)


def _apparent_long(t):
    true_long = _geom_mean_long_sun(t) + _eq_of_center(t)
    omega = 125.04 - 1934.136 * t
    return true_long - 0.00569 - 0.00478 * math.sin(_rad(omega))


def _obliquity(t):
    seconds = 21.448 - t * (46.8150 + t * (0.00059 - t * 0.001813))
    e0 = 23.0 + (26.0 + seconds / 60.0) / 60.0
    omega = 125.04 - 1934.136 * t
    return e0 + 0.00256 * math.cos(_rad(omega))


def _declination(t):
    e = _rad(_obliquity(t))
    lam = _rad(_apparent_long(t))
    return _deg(math.asin(math.sin(e) * math.sin(lam)))


def _equation_of_time(t):
    epsilon = _rad(_obliquity(t))
    l0 = _rad(_geom_mean_long_sun(t))
    e = _eccentricity(t)
    m = _rad(_geom_mean_anomaly_sun(t))
    y = math.tan(epsilon / 2.0) ** 2
    eq = (y * math.sin(2.0 * l0) - 2.0 * e * math.sin(m) +
          4.0 * e * y * math.sin(m) * math.cos(2.0 * l0) -
          0.5 * y * y * math.sin(4.0 * l0) -
          1.25 * e * e * math.sin(2.0 * m))
    return _deg(eq) * 4.0


def _elevation_margin(utc, lat, lon):
    t = _cent(_julian(utc))
    eq = _equation_of_time(t)
    dec = _rad(_declination(t))
    minutes = utc.hour * 60.0 + utc.minute + utc.second / 60.0 + \
        (utc.microsecond // 1000) / 60000.0
    tst = (minutes + eq + 4.0 * lon) % 1440.0
    ha = _rad(tst / 4.0 - 180.0)
    la = _rad(lat)
    cz = math.sin(la) * math.sin(dec) + math.cos(la) * math.cos(dec) * math.cos(ha)
    cz = max(-1.0, min(1.0, cz))
    return ZENITH - _deg(math.acos(cz))


def _safe_step(m):
    minutes = min(360.0, max(1.0, 4.0 * abs(m)))
    return timedelta(milliseconds=round(minutes * 60000.0))


def _next_crossing(frm, limit, lat, lon):
    a = frm
    ma = _elevation_margin(a, lat, lon)
    while a < limit:
        b = a + _safe_step(ma)
        if b > limit:
            b = limit
        mb = _elevation_margin(b, lat, lon)
        if (ma > 0) != (mb > 0):
            lo, hi = a, b
            while hi - lo > timedelta(milliseconds=500):
                mid = lo + timedelta(microseconds=(hi - lo) // timedelta(microseconds=1) // 2)
                if (_elevation_margin(mid, lat, lon) > 0) == (ma > 0):
                    lo = mid
                else:
                    hi = mid
            return ('sunrise' if mb > 0 else 'sunset', hi)
        a, ma = b, mb
    return None


def events_between(frm, to, lat, lon):
    out = []
    t = frm - timedelta(milliseconds=1)
    while True:
        e = _next_crossing(t, to, lat, lon)
        if e is None or not e[1] < to:
            break
        out.append(e)
        t = e[1]
    return out


def state_at(now, lat, lon):
    """(day, next_event|None, polar)."""
    day = _elevation_margin(now, lat, lon) > 0
    nxt = _next_crossing(now, now + timedelta(days=SEARCH_DAYS), lat, lon)
    polar = _next_crossing(now - timedelta(days=1), now + timedelta(days=1), lat, lon) is None
    return day, nxt, polar


def _p(s):
    return None if s is None else datetime.fromisoformat(s.replace('Z', '+00:00'))


def check(root):
    """[(описание расхождения)] против test/data/sun_reference.json."""
    ref = json.loads((root / 'test/data/sun_reference.json').read_text())
    bad = []
    for c in ref['days']:
        if c.get('grazing'):
            continue  # касание горизонта: события на грани у любых формул
        tol = 120 if abs(c['lat']) < 65 else 300
        ev = events_between(_p(c['from']), _p(c['to']), c['lat'], c['lon'])
        got = {k: [t for kk, t in ev if kk == k] for k in ('sunrise', 'sunset')}
        for k in ('sunrise', 'sunset'):
            want = _p(c[k])
            if want is None:
                if got[k]:
                    bad.append(f"{c['city']} {c['date']} {k}: want none, got {got[k][0]}")
            elif len(got[k]) != 1 or abs((got[k][0] - want).total_seconds()) > tol:
                bad.append(f"{c['city']} {c['date']} {k}: want {want}, got {got[k]}")
    for s in ref['states']:
        day, nxt, polar = state_at(_p(s['at']), s['lat'], s['lon'])
        if day != s['day']:
            bad.append(f"{s['city']} {s['at']}: day {day} != {s['day']}")
        if s.get('grazing'):
            continue  # день/ночь сверен выше; следующее — на грани
        if s['next_kind'] is None:
            if nxt is not None:
                bad.append(f"{s['city']} {s['at']}: next {nxt} != none")
        else:
            # Первое событие после полярного дня или ночи: Солнце едва
            # касается горизонта, и сутки события неустойчивы к малой
            # разнице формул — сверяется вид события и время до 36 ч.
            tol = 36 * 3600 if s.get('marginal') else \
                (120 if abs(s['lat']) < 65 else 300)
            if nxt is None or nxt[0] != s['next_kind'] or \
                    abs((nxt[1] - _p(s['next_at'])).total_seconds()) > tol:
                bad.append(f"{s['city']} {s['at']}: next {nxt} != {s['next_kind']}@{s['next_at']}")
    return bad, len(ref['days']), len(ref['states'])


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path('.')
    bad, nd, ns = check(root)
    for b in bad:
        print('  MISMATCH ' + b)
    print(f'mirror_sun: {nd} days, {ns} states, {len(bad)} mismatches')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
