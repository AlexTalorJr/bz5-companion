#!/usr/bin/env python3
"""v0.2.50+249 — эталон восхода и заката: Python astral → JSON.

Строит test/data/sun_reference.json, по которому сверяются Dart
(test/sun_times_test.dart, в CI) и зеркало (tools/mirror_sun.py, в
гейте). astral 3.2, Apache 2.0, ставится `pip install astral==3.2`;
нужен только для пересборки таблицы, не для гейтов и не для CI.

Что в таблице:
  days   — город × местная дата: окно [местная полночь, следующая) в
           UTC и восход/закат astral в этом окне (null — события нет:
           полярный день или ночь);
  states — город × момент в 10 минутах от события и в местные 23:59:59
           и 00:00:00: день или ночь (зенит без рефракции < 90,833°) и
           следующее переключение — первое событие, меняющее состояние
           (поиск вперёд до 400 суток); marginal — оно первое после
           полярного дня или ночи, сверяются вид и сутки; grazing —
           рядом сутки касания горизонта (запас < 0,35°), сверяется
           только день или ночь.
Граничные секунды (±1 с от события) проверяет сам Dart-тест на своих
событиях: допуск сверки с astral — минуты, а не секунды.

Запуск:  python3 tools/sun_reference.py [<корень>]
"""
import json
import sys
from datetime import date, datetime, time, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

from astral import Observer
from astral import sun as asun

ZENITH = 90.833

# Пояса: UTC+3 без DST (Минск), UTC−5 с DST (Нью-Йорк), UTC+11 летом
# (Сидней), UTC+0 с DST (Лондон), без DST у экватора; две полярные точки.
CITIES = [
    ('Minsk', 53.9, 27.567, 'Europe/Minsk'),
    ('London', 51.507, -0.128, 'Europe/London'),
    ('New York', 40.713, -74.006, 'America/New_York'),
    ('Sydney', -33.869, 151.209, 'Australia/Sydney'),
    ('Singapore', 1.352, 103.82, 'Asia/Singapore'),
    ('Reykjavik', 64.147, -21.94, 'Atlantic/Reykjavik'),
    ('Tromso', 69.649, 18.956, 'Europe/Oslo'),
    ('Murmansk', 68.97, 33.075, 'Europe/Moscow'),
]

# Равноденствия и солнцестояния, 29.02 високосного года, стык годов,
# переходы DST в Лондоне и Нью-Йорке (29.03, 25.10, 08.03, 01.11 2026).
DATES = [
    date(2026, 3, 20), date(2026, 6, 21), date(2026, 9, 23), date(2026, 12, 21),
    date(2028, 2, 29), date(2026, 12, 31), date(2027, 1, 1),
    date(2026, 3, 29), date(2026, 10, 25), date(2026, 3, 8), date(2026, 11, 1),
    # Границы полярного дня и ночи Тромсё и Мурманска (+249, по замечанию
    # независимой проверки): последние и первые сутки с событиями.
    date(2026, 5, 17), date(2026, 5, 19), date(2026, 5, 22),
    date(2026, 7, 22), date(2026, 7, 25), date(2026, 7, 27),
    date(2026, 11, 26), date(2026, 11, 28), date(2026, 12, 1),
    date(2027, 1, 12), date(2027, 1, 15), date(2027, 1, 17),
]


def _iso(dt):
    return None if dt is None else dt.astimezone(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def _event(obs, d, kind):
    """Событие astral в UTC-сутках d или None."""
    fn = asun.sunrise if kind == 'sunrise' else asun.sunset
    try:
        e = fn(obs, d, tzinfo=timezone.utc)
    except ValueError:
        return None
    return e


def _events_between(obs, frm, to):
    out = []
    d = (frm - timedelta(days=1)).date()
    while d <= (to + timedelta(days=1)).date():
        for k in ('sunrise', 'sunset'):
            e = _event(obs, d, k)
            if e is not None and frm <= e < to:
                out.append((k, e))
        d += timedelta(days=1)
    # astral отдаёт событие ближайших суток; одно и то же событие может
    # прийти от соседних дат — без повторов.
    seen, uniq = set(), []
    for k, e in sorted(out, key=lambda x: x[1]):
        key = (k, round(e.timestamp() / 60))
        if key not in seen:
            seen.add(key)
            uniq.append((k, e))
    return uniq


def _day(obs, at):
    return asun.zenith(obs, at, with_refraction=False) < ZENITH


def _next(obs, at, day):
    """Первое событие после at, которое меняет состояние: днём закат,
    ночью восход. (вид, момент, пограничное) или None. Пограничное —
    в соседних сутках такого события нет (выход из полярного дня или
    ночи): там сверяются вид и сутки, не минуты."""
    want = 'sunset' if day else 'sunrise'
    d = (at - timedelta(days=1)).date()
    for _ in range(402):
        e = _event(obs, d, want)
        if e is not None and e > at:
            marginal = (_event(obs, d - timedelta(days=1), want) is None or
                        _event(obs, d + timedelta(days=1), want) is None)
            return want, e, marginal
        d += timedelta(days=1)
    return None


GRAZE_DEG = 0.35


def _grazing(obs, d):
    """Солнце в полдень или полночь суток d в пределах GRAZE_DEG от зенита
    90,833°: событие на грани, и разные формулы честно расходятся — была ли
    последняя минута над горизонтом. Такие сутки сверяются только по
    «день или ночь»."""
    for fn in (asun.noon, asun.midnight):
        try:
            t = fn(obs, d, tzinfo=timezone.utc)
        except ValueError:
            continue
        if abs(ZENITH - asun.zenith(obs, t, with_refraction=False)) < GRAZE_DEG:
            return True
    return False


def build():
    days, states = [], []
    for name, lat, lon, tzn in CITIES:
        tz = ZoneInfo(tzn)
        obs = Observer(latitude=lat, longitude=lon, elevation=0)
        for d in DATES:
            frm = datetime.combine(d, time(0), tz).astimezone(timezone.utc)
            to = datetime.combine(d + timedelta(days=1), time(0), tz).astimezone(timezone.utc)
            ev = _events_between(obs, frm, to)
            rise = [e for k, e in ev if k == 'sunrise']
            sset = [e for k, e in ev if k == 'sunset']
            graze = any(_grazing(obs, d + timedelta(days=k)) for k in (-1, 0, 1))
            days.append({
                'city': name, 'lat': lat, 'lon': lon, 'tz': tzn,
                'date': d.isoformat(), 'from': _iso(frm), 'to': _iso(to),
                'sunrise': _iso(rise[0]) if rise else None,
                'sunset': _iso(sset[0]) if sset else None,
                'grazing': graze,
            })
            probes = [frm, to - timedelta(seconds=1)]
            for _, e in ev:
                probes += [e - timedelta(minutes=10), e + timedelta(minutes=10)]
            if not ev:
                probes.append(datetime.combine(d, time(12), tz).astimezone(timezone.utc))
            for at in probes:
                dy = _day(obs, at)
                nx = _next(obs, at, dy)
                states.append({
                    'city': name, 'lat': lat, 'lon': lon, 'at': _iso(at),
                    'day': dy,
                    'next_kind': nx[0] if nx else None,
                    'next_at': _iso(nx[1]) if nx else None,
                    'marginal': bool(nx and nx[2]),
                    # Касание горизонта рядом (±3 сут) или на пути к
                    # следующему событию: сверяется только день/ночь.
                    'grazing': graze or bool(nx and any(
                        _grazing(obs, nx[1].date() + timedelta(days=k))
                        for k in (-1, 0, 1))),
                })
    return {
        '_comment': 'v0.2.50+249. Built by tools/sun_reference.py with astral 3.2 '
                    '(Apache 2.0), zenith 90.833, elevation 0. Tolerance: 2 min '
                    'for |lat| < 65, 5 min above.',
        'days': days, 'states': states,
    }


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path('.')
    out = root / 'test/data/sun_reference.json'
    out.parent.mkdir(parents=True, exist_ok=True)
    data = build()
    out.write_text(json.dumps(data, indent=1, ensure_ascii=False) + '\n')
    print(f'{out}: {len(data["days"])} days, {len(data["states"])} states')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
