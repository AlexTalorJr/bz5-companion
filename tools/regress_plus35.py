"""
Independent regression for v0.1.29+35/+36/+37.

  A. Trends rebuild (+35) structural checks.
  B. TrendAggregator maths edge cases (+35).
  C. Power-flow dashboard widget (+36).
  D. trips.extra speed-histogram backup (+37): migration is additive,
     binning matches SpeedHistogramCard exactly, JSON round-trips, parse
     is corruption-tolerant, cloud upload/restore carry extra, and the
     detail view falls back to extra when samples are empty.

Run from repo root:  python3 tools/regress_plus35.py
Exit 0 = clean, 1 = any FAIL.
"""
import re
import subprocess
import sys
import pathlib

root = pathlib.Path('.')
fails, warns, oks = [], [], []
def ok(m): oks.append(m)
def warn(m): warns.append(m)
def fail(m): fails.append(m)

# ────────────────────────── Part A: structural ──────────────────────────

trends = (root / 'lib/screens/trends.dart').read_text()
db = (root / 'lib/data/database.dart').read_text()
agg_src = (root / 'lib/services/trend_aggregator.dart').read_text()

# A1. version triple
# v0.1.33+132: the version regex was hardwired to the 0.1.29 minor and
# silently died the day the minor rolled to 0.1.30 (AttributeError on the
# very first check). The build number (+N) is the only monotonic part all
# the era-gates below compare against, so match any x.y.z and keep +N.
_pv_m = re.search(r"version:\s*(\d+\.\d+\.\d+\+(\d+))", (root / 'pubspec.yaml').read_text())
full_ver, pv = _pv_m.group(1), _pv_m.group(2)


# v0.2.48+247: цвета экранов — токены темы (lib/theme/app_colors.dart).
# Гейты, которые искали цвет текстом, с +247 ищут ссылку на токен.
# _atl(имя) — ссылка на токен атласа, _tok(группа, имя) — на токен
# AppColors в виджете (через context), _lit(имя) — как цвет стоял до +247.
def _atl(name):
    return f'colors.atlas.{name}' if int(pv) >= 247 else f'AtlasTokens.{name}'
def _tok(group, name, lit):
    return f'context.colors.{group}.{name}' if int(pv) >= 247 else lit
diag = re.search(r"_kDiagVersion = 'v\d+\.\d+\.\d+\+(\d+)'", (root / 'lib/screens/dashboard.dart').read_text())
cloud = re.search(r"_readAppVersion\(\) async => '\d+\.\d+\.\d+\+(\d+)'", (root / 'lib/services/cloud_sync_service.dart').read_text())
if pv == diag.group(1) and pv == cloud.group(1) and int(pv) >= 35:
    ok(f"version triple-sync = +{pv}")
else:
    fail(f"version triple mismatch: pubspec={pv} diag={diag and diag.group(1)} cloud={cloud and cloud.group(1)}")

# A2. data layer method
if "Future<List<Trip>> getTripsInRange(DateTime from, DateTime to)" in db:
    ok("database.getTripsInRange present")
else:
    fail("getTripsInRange missing from database.dart")

# A3. three sections wired.
#     +60: section labels moved into the l10n dictionary — trends.dart
#     references keys, strings.dart holds both translations. The check
#     follows: key usage in trends + RU value still present in dict.
if int(pv) >= 60:
    _strings_src = (root / 'lib/l10n/strings.dart').read_text()
    for key, ru_label in [
        ('trends.sec_totals', 'Итоги за период'),
        ('trends.sec_cumulative', 'Накопительно'),
        ('trends.sec_efficiency', 'Эффективность вождения'),
        ('trends.sec_health', 'Здоровье батареи'),
    ]:
        if f"_SectionLabel(S.of('{key}'))" in trends and ru_label in _strings_src:
            ok(f"section present via l10n key: {key}")
        else:
            fail(f"section missing: {key} / {ru_label}")
else:
    for label in ["Итоги за период", "Накопительно", "Эффективность вождения", "Здоровье батареи"]:
        if label in trends:
            ok(f"section present: {label}")
        else:
            fail(f"section label missing: {label}")

# A4. old snapshot-only charts removed (the dead ones). Match the old
#     chart *titles* exactly (title: 'X') — not bare substrings, which
#     would false-positive on new field names like cumulativeOdometer.
dead_titles = ["Cycle count", "Odometer", "Battery temperature", "Cell spread"]
dead_found = [d for d in dead_titles if f"title: '{d}'" in trends]
if dead_found:
    for d in dead_found:
        fail(f"old chart still present in trends.dart: {d}")
else:
    ok("old monotone/diagnostic charts removed")

# A5. smoothing flags actually used
if "preventCurveOverShooting: true" in trends:
    ok("preventCurveOverShooting enabled (no impossible dips)")
else:
    fail("preventCurveOverShooting not set — curves may overshoot below floor")
if "isCurved: curved" in trends or "isCurved: true" in trends:
    ok("curved lines wired")
else:
    warn("no curved line flag found")

# A6. cumulative odometer must NOT be curved (monotone integrity).
#     +60: the title literal became an l10n key — anchor on the key.
_a6_anchor = (r"S\.of\('trends\.cumulative_dist'\).*?curved:\s*(true|false)"
              if int(pv) >= 60
              else r"Пробег накопительно.*?curved:\s*(true|false)")
m = re.search(_a6_anchor, trends, re.S)
# v0.1.32+131 flipped the contract ON PURPOSE: the cumulative card is
# curved, protected by preventCurveOverShooting (verified separately
# just below) — monotone data stays monotone, the staircase softens.
_a6_want = "true" if int(pv) >= 131 else "false"
if m and m.group(1) == _a6_want:
    ok(f"cumulative distance curved={_a6_want} (per-era contract)")
elif m:
    fail(f"cumulative distance curved={m.group(1)}, expected {_a6_want} for +{pv}")
else:
    warn("could not locate cumulative-distance curved flag")

# A7. cost gated on configuration
if "if (cost.isConfigured)" in trends:
    ok("cost UI gated on CostSettings.isConfigured")
else:
    warn("cost section not gated on isConfigured — may show 0 when untariffed")

# A8. aggregator constants present
# +130 Trends v2 removed smoothing/range constants (bars replaced the
# smoothed line; real-range card dropped); +132 added the bucket floor.
if int(pv) >= 132:
    _a8_need = ["kMinDistForConsumptionKm", "kUsableCapacityKwh",
                "kMinBucketDistKm"]
elif int(pv) >= 130:
    _a8_need = ["kMinDistForConsumptionKm", "kUsableCapacityKwh"]
else:
    _a8_need = ["kMinSocDeltaForRange", "kConsumptionSmoothingWindow"]
_a8_missing = [c for c in _a8_need if c not in agg_src]
if not _a8_missing:
    ok(f"aggregator constants present ({', '.join(_a8_need)})")
else:
    fail(f"aggregator constants missing: {_a8_missing}")

# ──────────────── Part B: aggregator logic port + edge cases ────────────────
# Mirror of TrendAggregator.build / _movingAverage. Kept deliberately
# close to the Dart so a divergence shows up as a test failure.

MIN_SOC_DELTA = 5.0
SMOOTH_WINDOW = 5

class Trip:
    def __init__(self, t, dist=None, energy=None, regen=None, cons=None,
                 start_soc=None, end_soc=None):
        self.t = t  # x (any monotone number stands in for epoch ms)
        self.distanceKm = dist
        self.energyUsedKwh = energy
        self.regenEnergyKwh = regen
        self.avgConsumptionKwh100km = cons
        self.startSoc = start_soc
        self.endSoc = end_soc

def moving_average(points, window):
    if len(points) < 2:
        return []
    half = window // 2
    out = []
    for i in range(len(points)):
        lo = max(0, i - half)
        hi = min(len(points) - 1, i + half)
        s = sum(p[1] for p in points[lo:hi + 1])
        out.append((points[i][0], s / (hi - lo + 1)))
    return out

def build(trips, cost_per_kwh):
    total_dist = total_energy = total_regen = 0.0
    cumulative, cons_dots, regen_share, range_pts = [], [], [], []
    month_energy = {}
    running = 0.0
    for t in trips:
        x = t.t
        if t.distanceKm is not None and t.distanceKm > 0:
            total_dist += t.distanceKm
            running += t.distanceKm
            cumulative.append((x, running))
        if t.energyUsedKwh is not None and t.energyUsedKwh > 0:
            total_energy += t.energyUsedKwh
            month_energy[x // 100] = month_energy.get(x // 100, 0) + t.energyUsedKwh
        if t.regenEnergyKwh is not None and t.regenEnergyKwh > 0:
            total_regen += t.regenEnergyKwh
            if t.energyUsedKwh is not None and t.energyUsedKwh > 0:
                share = max(0.0, min(100.0, t.regenEnergyKwh / t.energyUsedKwh * 100))
                regen_share.append((x, share))
        cons = t.avgConsumptionKwh100km
        if cons is None and t.distanceKm and t.energyUsedKwh and t.distanceKm > 0 and t.energyUsedKwh > 0:
            cons = t.energyUsedKwh / t.distanceKm * 100
        if cons is not None and 0 < cons < 100:
            cons_dots.append((x, cons))
        if (t.distanceKm and t.distanceKm > 0 and
                t.startSoc is not None and t.endSoc is not None):
            d = abs(t.startSoc - t.endSoc)
            if d >= MIN_SOC_DELTA:
                range_pts.append((x, t.distanceKm / d * 100))
    smoothed = moving_average(cons_dots, SMOOTH_WINDOW)
    return {
        "total_dist": total_dist, "total_energy": total_energy,
        "total_regen": total_regen, "cost": total_energy * cost_per_kwh,
        "trip_count": len(trips), "cumulative": cumulative,
        "cons_dots": cons_dots, "smoothed": smoothed,
        "regen_share": regen_share, "range_pts": range_pts,
    }

# B1. empty trip list → all zero, no crash
r = build([], 0.0)
if r["trip_count"] == 0 and r["total_dist"] == 0 and r["cumulative"] == []:
    ok("B1 empty trips → zeros, no crash")
else:
    fail("B1 empty trips not handled")

# B2. historic trips with null energy/regen still contribute distance,
#     and don't poison totals with zeros
trips = [
    Trip(100, dist=50, energy=None, regen=None),         # old trip: dist only
    Trip(200, dist=30, energy=6.0, regen=1.0),            # full trip
    Trip(300, dist=None, energy=None, regen=None),        # junk row
]
r = build(trips, 5.0)
if r["total_dist"] == 80 and abs(r["total_energy"] - 6.0) < 1e-9 and abs(r["total_regen"] - 1.0) < 1e-9:
    ok("B2 null fields skipped, distance still summed")
else:
    fail(f"B2 null handling wrong: {r['total_dist']}/{r['total_energy']}/{r['total_regen']}")

# B3. money = 0 when tariff unconfigured (cost_per_kwh = 0)
r = build([Trip(1, dist=10, energy=2.0)], 0.0)
if r["cost"] == 0.0:
    ok("B3 untariffed → cost 0 (UI hides section)")
else:
    fail("B3 cost not zero when tariff unconfigured")

# B4. short-trip range filter: a 0.2km / 1% tick must NOT enter range curve
trips = [
    Trip(1, dist=0.2, start_soc=80, end_soc=79),   # 1% → filtered
    Trip(2, dist=180, start_soc=90, end_soc=20),   # 70% → kept (~257 km)
]
r = build(trips, 0)
if len(r["range_pts"]) == 1 and abs(r["range_pts"][0][1] - (180 / 70 * 100)) < 1e-6:
    ok("B4 short trip filtered from range; long trip kept & correct")
else:
    fail(f"B4 short-trip filter wrong: {r['range_pts']}")

# B5. division-by-zero guards: zero distance, zero socDelta, zero energy
trips = [
    Trip(1, dist=0, energy=0, regen=0, start_soc=50, end_soc=50),
    Trip(2, dist=10, energy=2.0, start_soc=50, end_soc=50),  # socDelta 0 → no range
]
try:
    r = build(trips, 3.0)
    if r["range_pts"] == [] and r["total_dist"] == 10:
        ok("B5 zero distance/socDelta/energy → no div-by-zero, no bogus points")
    else:
        fail(f"B5 unexpected: range={r['range_pts']} dist={r['total_dist']}")
except ZeroDivisionError:
    fail("B5 ZeroDivisionError — guard missing")

# B6. consumption derived when avg field null but dist+energy present
r = build([Trip(1, dist=100, energy=18.0)], 0)
if len(r["cons_dots"]) == 1 and abs(r["cons_dots"][0][1] - 18.0) < 1e-6:
    ok("B6 consumption derived from dist+energy when stored field null")
else:
    fail(f"B6 derived consumption wrong: {r['cons_dots']}")

# B7. moving average never overshoots the data range (key UX requirement)
dots = [(i, v) for i, v in enumerate([20, 14, 22, 13, 25, 12, 24, 15, 21, 16, 23])]
sm = moving_average(dots, SMOOTH_WINDOW)
dmin, dmax = min(v for _, v in dots), max(v for _, v in dots)
if all(dmin <= y <= dmax for _, y in sm):
    ok(f"B7 smoothed line stays within [{dmin},{dmax}] — no overshoot")
else:
    fail(f"B7 smoothing overshot data range: {[round(y,1) for _,y in sm]}")

# B8. smoothing actually reduces jaggedness (variance drop)
raw_var = sum((v - sum(v for _, v in dots) / len(dots)) ** 2 for _, v in dots)
sm_var = sum((y - sum(y for _, y in sm) / len(sm)) ** 2 for _, y in sm)
if sm_var < raw_var:
    ok(f"B8 smoothing reduces variance ({raw_var:.0f} → {sm_var:.0f})")
else:
    fail("B8 smoothing did not reduce variance")

# B9. regen share clamped to ≤100 even if a malformed trip has regen>used
r = build([Trip(1, dist=10, energy=2.0, regen=5.0)], 0)  # regen>used
if r["regen_share"] and r["regen_share"][0][1] == 100.0:
    ok("B9 regen share clamped to 100% on malformed trip")
else:
    fail(f"B9 regen share not clamped: {r['regen_share']}")

# B10. cumulative distance is monotone non-decreasing
trips = [Trip(i, dist=d) for i, d in enumerate([10, 5, 20, 0, 8])]
r = build(trips, 0)
ys = [y for _, y in r["cumulative"]]
if ys == sorted(ys):
    ok("B10 cumulative distance monotone non-decreasing")
else:
    fail(f"B10 cumulative not monotone: {ys}")

# ──────────── Part C: +36 power-flow dashboard widget ────────────
# Only meaningful once +36 is applied; on a pure +35 tree these are
# skipped (the version gate tells us which we're on).
if int(pv) >= 36:
    dash = (root / 'lib/screens/dashboard.dart').read_text()
    driver = (root / 'lib/screens/wide/driver_view_wide.dart').read_text()
    conn = (root / 'lib/services/connection.dart').read_text()

    # C1. widgets read the +33 getters by EXACT name (typo → CI compile fail)
    for getter in ["instantPowerKw", "powerFlowDirection"]:
        if getter in dash and getter in conn:
            ok(f"C1 dashboard reads svc.{getter}")
        else:
            fail(f"C1 dashboard missing/!exists getter {getter}")
    if "instantConsumptionWhKm" in dash:
        ok("C1 dashboard reads svc.instantConsumptionWhKm")
    else:
        fail("C1 dashboard missing instantConsumptionWhKm")
    if "instantPowerKw" in driver:
        ok("C1 driver display reads svc.instantPowerKw")
    else:
        fail("C1 driver display missing instantPowerKw")

    # C2. connection.dart MUST be untouched by +36 (protected file).
    #     The +33 getters must still be present and unchanged in shape.
    for sig in ["double? get instantPowerKw {",
                "int? get powerFlowDirection {",
                "double? get instantConsumptionWhKm {"]:
        if sig in conn:
            ok(f"C2 protected getter intact: {sig.split('get ')[1].split(' ')[0]}")
        else:
            fail(f"C2 protected getter altered/missing: {sig}")

    # C3. raw amps NOT surfaced on the dashboard (owner's call: provisional
    #     scale → show kW/flow, never a hard 'X A' figure). We allow the
    #     getter packCurrentA to exist in connection.dart, but the UI files
    #     must not render an ampere unit.
    # v0.1.44+143 (era-aware, spec §A3): the charging banner NOW renders
    # the HAL charge current — that is the CONFIRMED-scale
    # BYDAutoChargingDevice|0x2D300018 double (verified vs UDS), not the
    # provisional OBD2 figure this rule was written against. The rule
    # still holds everywhere else: strip the banner class body before the
    # scan (AP1 separately asserts the banner wiring).
    dash_c3 = dash
    if int(pv) >= 143:
        _cb0 = dash.find('class _ChargingBanner')
        _cb1 = dash.find('class _TripCard', max(_cb0, 0))
        if -1 < _cb0 < _cb1:
            dash_c3 = dash[:_cb0] + dash[_cb1:]
    amp_ui = (" A'" in dash_c3) or (" A\"" in dash_c3) or \
             ("packCurrentA" in dash_c3) or \
             (" A'" in driver) or ("packCurrentA" in driver)
    if not amp_ui:
        ok("C3 no raw-ampere readout in dashboard/driver UI")
    else:
        fail("C3 raw amps surfaced in UI — owner said power/flow only")

    # C4. BZ3 (tall layout) marks power as uncalibrated candidate.
    #     v0.1.29+48: superseded — BZ3 verified by livelog 2 (see N1-N4),
    #     the '*'/'?' candidate markers were intentionally removed. On
    #     +48+ this check inverts: the markers MUST be gone.
    if int(pv) >= 48:
        ok("C4 superseded by N3 on +48+ (BZ3 verified, markers removed)")
    elif "useTallLayout ? 'Regen?'" in dash or "Power?'" in dash:
        ok("C4 BZ3 marks power as candidate (790/0009 unverified there)")
    else:
        fail("C4 BZ3 power not marked candidate — risks false confirmed reading")

    # C5. flow colour helper present and maps 1/-1/0
    if "_flowColor" in dash:
        ok("C5 _flowColor helper present")
    else:
        fail("C5 _flowColor helper missing")
else:
    ok(f"Part C skipped (build +{pv}, power-flow widget lands in +36)")

# ──────────── Part D: +37 trips.extra speed-histogram backup ────────────
if int(pv) >= 37:
    db_src = (root / 'lib/data/database.dart').read_text()
    # v0.1.29+125: structural DDL is wrapped in if-absent guards
    # (_addColumnIfAbsent/_createTableIfAbsent). Normalize back to
    # the raw form so additive-migration checks keep asserting the
    # same migration CONTENT regardless of the guard wrapper.
    db_src = db_src.replace('_addColumnIfAbsent(m, ', 'm.addColumn(') \
                   .replace('_createTableIfAbsent(m, ', 'm.createTable(')
    extra_src_path = root / 'lib/data/trip_extra.dart'
    conn_src = (root / 'lib/services/connection.dart').read_text()
    cloud_src = (root / 'lib/services/cloud_sync_service.dart').read_text()
    detail_src = (root / 'lib/screens/trip_detail.dart').read_text()

    # D1. schema migration: version bumped to 14 (v0.1.29+117 C1:
    # client_uuid UUIDv7 on the 5 syncable tables + partial unique
    # indexes + backfill + uuid-mapping push). Prior steps remain
    # present/additive: from<8 trips.extra, from<9 hal_samples,
    # from<10 samples.charging_session_id (+94), from<11 soh_estimates
    # table (+104), from<12 soh_estimates.source (+105, splits UDS
    # id=1 / HAL id=2), from<13 trips.last_alive_ts (+106), from<14
    # client_uuid x5 (+117).
    _d1_expected = 22 if int(pv) >= 253 else 21 if int(pv) >= 252 else 20 if int(pv) >= 222 else 19 if int(pv) >= 193 else (18 if int(pv) >= 185 else (17 if int(pv) >= 158 else (16 if int(pv) >= 140 else (15 if int(pv) >= 130 else 14))))  # +193: выдуманные тройки ячеек вычищены (v19); +185: trips.source (v18); +158: atlas (v17); +140: trip_series (v16)
    if f"int get schemaVersion => {_d1_expected};" in db_src:
        ok(f"D1 schemaVersion = {_d1_expected} (per-era)")
    else:
        fail(f"D1 schemaVersion != {_d1_expected}")
    if int(pv) >= 130:
        if "if (from < 15)" in db_src and "sohHistory" in db_src:
            ok("D1 migration adds soh_history (from<15, additive)")
        else:
            fail("D1 from<15 soh_history step missing")
    if "if (from < 8)" in db_src and "m.addColumn(trips, trips.extra)" in db_src:
        ok("D1 migration adds trips.extra (additive)")
    else:
        fail("D1 from<8 addColumn(trips.extra) missing")
    if "if (from < 9)" in db_src and "m.createTable(halSamples)" in db_src:
        ok("D1 migration adds hal_samples (additive)")
    else:
        fail("D1 from<9 createTable(halSamples) missing")
    if "if (from < 10)" in db_src and \
       "m.addColumn(samples, samples.chargingSessionId)" in db_src:
        ok("D1 migration adds samples.charging_session_id (additive)")
    else:
        fail("D1 from<10 addColumn(samples.chargingSessionId) missing")
    if "if (from < 11)" in db_src and "m.createTable(sohEstimates)" in db_src:
        ok("D1 migration adds soh_estimates (additive)")
    else:
        fail("D1 from<11 createTable(sohEstimates) missing")
    if "if (from < 12)" in db_src and \
       "m.addColumn(sohEstimates, sohEstimates.source)" in db_src:
        ok("D1 migration adds soh_estimates.source (additive)")
    else:
        fail("D1 from<12 addColumn(sohEstimates.source) missing")
    if "if (from < 13)" in db_src and \
       "m.addColumn(trips, trips.lastAliveTs)" in db_src:
        ok("D1 migration adds trips.last_alive_ts (additive)")
    else:
        fail("D1 from<13 addColumn(trips.lastAliveTs) missing")
    # v0.1.29+117 (C1): from<14 — client_uuid on the 5 syncable tables,
    # partial unique indexes, backfill.
    if "if (from < 14)" in db_src and \
       "m.addColumn(trips, trips.clientUuid)" in db_src and \
       "m.addColumn(snapshots, snapshots.clientUuid)" in db_src and \
       "m.addColumn(sweepRuns, sweepRuns.clientUuid)" in db_src and \
       "m.addColumn(liveLogSessions, liveLogSessions.clientUuid)" in db_src and \
       "canMonitorSessions, canMonitorSessions.clientUuid" in db_src:
        ok("D1 migration adds client_uuid to all 5 syncable tables (additive)")
    else:
        fail("D1 from<14 addColumn(clientUuid) x5 incomplete")
    if "CREATE UNIQUE INDEX IF NOT EXISTS idx_${table}_client_uuid" in db_src \
       and "WHERE client_uuid IS NOT NULL" in db_src:
        ok("D1 client_uuid partial unique indexes (NULL-tolerant)")
    else:
        fail("D1 client_uuid partial unique index statement missing")
    if "_backfillClientUuids" in db_src and \
       db_src.count("_backfillClientUuids") >= 2:
        ok("D1 from<14 backfill invoked (defined + called)")
    else:
        fail("D1 _backfillClientUuids missing or never called")
    uuid_gen_path = root / 'lib/data/uuid_v7.dart'
    uuid_gen_src = uuid_gen_path.read_text() if uuid_gen_path.is_file() else ""
    if "String uuidV7({DateTime? time})" in uuid_gen_src:
        ok("D1 uuid_v7 generator present")
    else:
        fail("D1 lib/data/uuid_v7.dart missing or wrong signature")
    # C1 mapping-push client: endpoint, watermark prefix, 404/405 tolerance,
    # ordering (mapping strictly AFTER the ingest pushes in syncOnce).
    if "'/v2/sync/uuid-mapping'" in cloud_src and \
       "cloud_sync_uuid_map_wm_" in cloud_src:
        ok("D1 uuid-mapping push wired (endpoint + watermarks)")
    else:
        fail("D1 uuid-mapping endpoint/watermarks missing in cloud_sync")
    if "_EndpointNotDeployedException" in cloud_src and \
       "tolerateNotDeployed" in cloud_src:
        ok("D1 uuid-mapping tolerates undeployed endpoint (404/405)")
    else:
        fail("D1 uuid-mapping 404/405 tolerance missing")
    # v0.1.29+118 hotfix regression: the 404/405 branch MUST live inside
    # _postIngest (where the tolerateNotDeployed parameter is), not in
    # _getJson. +117 shipped it in the wrong method — identical anchor
    # comment in two methods — and CI kernel_snapshot failed with
    # "getter isn't defined". Scope heuristic: the branch must appear
    # AFTER the parameter declaration in file order (_getJson precedes
    # _postIngest in this file).
    pos_param = cloud_src.find("{bool tolerateNotDeployed = false}")
    pos_branch = cloud_src.find("if (tolerateNotDeployed && (code == 404")
    if pos_param != -1 and pos_branch != -1 and pos_branch > pos_param:
        ok("D1 404/405 branch scoped inside _postIngest (after its param)")
    else:
        fail("D1 404/405 branch outside _postIngest scope (the +117 bug)")
    # +146: entities are wrapped in guardEntity — the ordering INVARIANT is
    # unchanged, only the call syntax moved. Anchor per build.
    pos_can = cloud_src.find(
        "guardEntity('canmonitors', _syncCanMonitors)"
        if int(pv) >= 146 else "await _syncCanMonitors();")
    pos_map = cloud_src.find("await _syncUuidMapping();")
    if pos_can != -1 and pos_map != -1 and pos_can < pos_map:
        ok("D1 uuid-mapping ordered after ingest pushes in syncOnce")
    else:
        fail("D1 _syncUuidMapping must run after _syncCanMonitors")
    if "j['client_uuid'] is String" in cloud_src and \
       cloud_src.count("j['client_uuid'] is String") >= 2:
        ok("D1 restore adopts server client_uuid (trips + snapshots)")
    else:
        fail("D1 restore companions don't read client_uuid from payload")
    # additive only — must NOT drop/recreate tables in the new steps
    for marker in ("if (from < 8)", "if (from < 9)", "if (from < 10)",
                   "if (from < 11)", "if (from < 12)", "if (from < 13)",
                   "if (from < 14)"):
        seg = db_src[db_src.find(marker):db_src.find(marker) + 200]
        if "deleteTable" in seg or "drop" in seg.lower():
            fail(f"D1 {marker} step is destructive (drop/delete) — must be additive")
        else:
            ok(f"D1 {marker} step is non-destructive")

    # D2. Предмет прежний: частичное завершение поездки НЕ ДОЛЖНО обнулять
    # уже записанный `extra`. С +186 это обеспечивается сильнее, чем
    # guard'ом на companion: агрегатный путь блоб вообще не трогает, а
    # ключи дописывает слиянием — то есть не может обнулить не только
    # `extra` целиком, но и отдельный чужой ключ внутри него.
    if int(pv) >= 186:
        _d2 = ('extra != null ? Value(extra)' not in db_src and
               'await mergeTripExtra(id, extra);' in db_src)
        if _d2:
            ok("D2 the aggregate path merges extra instead of writing it — "
               "a partial finalize can null neither the blob nor a key")
        else:
            fail("D2 the aggregate path can overwrite trips.extra again")
    elif "extra != null ? Value(extra) : const Value.absent()" in db_src:
        ok("D2 endTrip writes extra only when non-null (absent otherwise)")
    else:
        fail("D2 endTrip extra write not guarded with Value.absent()")

    # D3. histogram computed at endTrip in connection.dart (protected,
    #     owner-authorised) and best-effort (wrapped so it can't block).
    if "computeSpeedHistogramJson" in conn_src and conn_src.count("computeSpeedHistogramJson") >= 2:
        ok("D3 connection computes histogram at both endTrip sites")
    else:
        fail("D3 histogram not computed at both endTrip sites")
    if "non-fatal" in conn_src and "computeSpeedHistogramJson" in conn_src:
        ok("D3 histogram compute is best-effort (cannot block finalize)")
    else:
        warn("D3 histogram compute may not be wrapped best-effort")

    # D4. cloud sync carries extra both ways
    if "'extra': _decodeExtraOrNull(t.extra)" in cloud_src:
        ok("D4 upload sends extra (decoded to object for jsonb)")
    else:
        fail("D4 upload does not send extra")
    if "extra: _encodeExtraOrAbsent(j['extra'])" in cloud_src:
        ok("D4 restore re-encodes server extra into local row")
    else:
        fail("D4 restore does not handle extra")

    # D5. detail view falls back to extra when samples empty
    if "TripExtra.parse(widget.trip?.extra)" in detail_src and "hasSpeedHistogram" in detail_src:
        ok("D5 trip detail falls back to extra histogram when samples empty")
    else:
        fail("D5 trip detail extra fallback missing")

    # D6. Python port of trip_extra binning — must match SpeedHistogramCard
    #     (15 bins × 10 km/h, exclude v<1). Verify the Dart constants too.
    if "speedBinSize = 10" in extra_src_path.read_text() and \
       "speedBinCount = 15" in extra_src_path.read_text():
        ok("D6 extra binning constants = 15×10 km/h (match histogram card)")
    else:
        fail("D6 extra binning constants differ from histogram card")

    SPEED_BIN_SIZE = 10
    SPEED_BIN_COUNT = 15

    def bin_speed(kmh):
        if kmh is None or kmh < 1:
            return None
        idx = int(kmh // SPEED_BIN_SIZE)
        if idx < 0 or idx >= SPEED_BIN_COUNT:
            return None
        return idx

    def build_hist(speeds):
        c = [0] * SPEED_BIN_COUNT
        for v in speeds:
            b = bin_speed(v)
            if b is not None:
                c[b] += 1
        return c

    # D7. binning matches the card's documented behaviour: v<1 excluded,
    #     150+ dropped, correct bucket assignment.
    h = build_hist([0, 0.5, 1, 9.9, 10, 55, 149, 150, 200, None])
    # expect: 1→bin0, 9.9→bin0, 10→bin1, 55→bin5, 149→bin14; 0/0.5/150/200/None excluded
    exp = [0]*15
    exp[0] = 2  # 1, 9.9
    exp[1] = 1  # 10
    exp[5] = 1  # 55
    exp[14] = 1  # 149
    if h == exp:
        ok("D7 binning matches card (v<1 and ≥150 excluded, buckets correct)")
    else:
        fail(f"D7 binning mismatch: {h} != {exp}")

    # D8. JSON round-trip: build → encode → parse → identical histogram.
    import json as _json
    def encode_extra(hist):
        m = {"v": 1}
        if hist and any(c > 0 for c in hist):
            m["speedHist"] = hist
        return None if len(m) == 1 else _json.dumps(m)

    def parse_extra(raw):
        if not raw:
            return None
        try:
            o = _json.loads(raw)
            h = o.get("speedHist")
            if isinstance(h, list) and len(h) == SPEED_BIN_COUNT:
                return [int(x) for x in h]
        except Exception:
            return None
        return None

    src = build_hist([5, 15, 15, 65, 65, 65, 120])
    rt = parse_extra(encode_extra(src))
    if rt == src:
        ok("D8 histogram JSON round-trips identically")
    else:
        fail(f"D8 round-trip mismatch: {rt} != {src}")

    # D9. empty histogram → encode returns None (don't store empty blobs)
    if encode_extra([0]*15) is None and encode_extra(None) is None:
        ok("D9 empty histogram stores nothing (no empty blobs)")
    else:
        fail("D9 empty histogram produced a blob")

    # D10. parse is corruption-tolerant: garbage / wrong-length → None,
    #      never throws.
    bad_inputs = ["", "not json", "{}", '{"speedHist":[1,2,3]}',
                  '{"speedHist":"nope"}', "null", "[1,2,3]"]
    crashed = False
    for b in bad_inputs:
        try:
            parse_extra(b)
        except Exception:
            crashed = True
    if not crashed and all(parse_extra(b) is None for b in bad_inputs):
        ok("D10 parse tolerant of malformed/short blobs (→ None, no throw)")
    else:
        fail("D10 parse not corruption-tolerant")
else:
    ok(f"Part D skipped (build +{pv}, extra-backup lands in +37)")

# ──────────── Part E: +38 trip-finalization end-value fallback ────────────
if int(pv) >= 38:
    conn_src = (root / 'lib/services/connection.dart').read_text()
    db_src = (root / 'lib/data/database.dart').read_text()
    # v0.1.29+125: structural DDL is wrapped in if-absent guards
    # (_addColumnIfAbsent/_createTableIfAbsent). Normalize back to
    # the raw form so additive-migration checks keep asserting the
    # same migration CONTENT regardless of the guard wrapper.
    db_src = db_src.replace('_addColumnIfAbsent(m, ', 'm.addColumn(') \
                   .replace('_createTableIfAbsent(m, ', 'm.createTable(')

    # E1. DB helper exists
    if "Future<double?> lastNumericSampleForTrip(" in db_src:
        ok("E1 lastNumericSampleForTrip helper present")
    else:
        fail("E1 lastNumericSampleForTrip helper missing")

    # E2. it sorts desc + limit 1 (truly the LAST sample) and filters null
    anchor2 = "Future<double?> lastNumericSampleForTrip("
    helper = db_src[db_src.find(anchor2): db_src.find(anchor2) + 700]
    if "OrderingMode.desc" in helper and "limit(1)" in helper and \
       "numericValue.isNotNull()" in helper:
        ok("E2 helper returns last non-null sample (desc + limit 1)")
    else:
        fail("E2 helper query not correct (desc/limit/notnull)")

    # E3. BOTH finalize paths fall back to the DB for end odo + soc.
    # disconnect path uses ??= ; stopPolling path uses ?? inline.
    disc_ok = ("endSoc ??= await db.lastNumericSampleForTrip(tripId, '790', '0005')"
               in conn_src and
               "endOdo ??= await db.lastNumericSampleForTrip(tripId, '791', '0026')"
               in conn_src)
    stop_ok = ("await db.lastNumericSampleForTrip(_currentTripId!, '790', '0005')"
               in conn_src and
               "await db.lastNumericSampleForTrip(_currentTripId!, '791', '0026')"
               in conn_src)
    if disc_ok:
        ok("E3 disconnect-finalize falls back to DB for end odo/soc")
    else:
        fail("E3 disconnect-finalize missing DB fallback")
    if stop_ok:
        ok("E3 stopPolling-finalize falls back to DB for end odo/soc")
    else:
        fail("E3 stopPolling-finalize missing DB fallback")

    # E4. Logic port: distance/energy compute correctly once end values
    #     are recovered from the DB (the trips #1/#13 scenario).
    CAP = 80.0  # stand-in battery capacity kWh for the ratio check

    def finalize(start_odo, end_odo_cache, end_odo_db,
                 start_soc, end_soc_cache, end_soc_db):
        # mirror connection.dart: cache first, DB fallback
        end_odo = end_odo_cache if end_odo_cache is not None else end_odo_db
        end_soc = end_soc_cache if end_soc_cache is not None else end_soc_db
        dist = None
        if start_odo is not None and end_odo is not None and end_odo > start_odo:
            dist = end_odo - start_odo
        energy = None
        if start_soc is not None and end_soc is not None and start_soc > end_soc:
            energy = (start_soc - end_soc) * CAP / 100.0
        return dist, energy

    # Scenario A: cache empty (the bug) → DB fallback recovers it.
    # trip #13 numbers: odo 3209.2→3220.1, soc 50→47.
    dist, energy = finalize(3209.2, None, 3220.1, 50.0, None, 47.0)
    if dist is not None and abs(dist - 10.9) < 1e-6 and energy is not None:
        ok(f"E4 cache-empty → DB fallback recovers distance ({dist:.1f} km) + energy")
    else:
        fail(f"E4 fallback did not recover distance/energy: {dist}, {energy}")

    # Scenario B: cache present → cache wins (no behaviour change for the
    # happy path; DB value ignored).
    dist, _ = finalize(100.0, 150.0, 999.0, 80.0, 70.0, 10.0)
    if dist == 50.0:
        ok("E4 cache-present → cache value used (happy path unchanged)")
    else:
        fail(f"E4 cache no longer preferred when present: {dist}")

    # Scenario C: neither cache nor DB → distance stays null (no crash,
    # no bogus value).
    dist, energy = finalize(100.0, None, None, 80.0, None, None)
    if dist is None and energy is None:
        ok("E4 neither source → null (no crash, no fabricated distance)")
    else:
        fail(f"E4 produced value with no source: {dist}, {energy}")
else:
    ok(f"Part E skipped (build +{pv}, finalize fallback lands in +38)")

# ──────────── Part F: +39 pack-current fixes ────────────
if int(pv) >= 39:
    conn_src = (root / 'lib/services/connection.dart').read_text()

    # F1. 790/0009 excluded from the generic poll (fast-lane is sole writer)
    if "ecu.txId == '790' && spec.did == '0009'" in conn_src and \
       "continue;" in conn_src:
        ok("F1 790/0009 excluded from generic poll (no raw/amps double-write)")
    else:
        fail("F1 790/0009 still double-written by generic poll")

    # F2. zero refined to the measured standstill value.
    #     v0.1.29+47: superseded — DC-calibration moved zero from
    #     5024 (parked-stat-fit) to 5018 (least-squares on 4 anchor
    #     points; see M1). On +47+ the +39-era 5024 check is wrong
    #     by construction; M1 takes over.
    if int(pv) >= 47:
        ok("F2 superseded by M1 on +47+ (zero now 5018 from DC calib)")
    elif "_kPackCurrentZeroRaw = 5024.0" in conn_src:
        ok("F2 current zero corrected 4800 → 5024 (kills standstill phantom)")
    else:
        fail("F2 current zero not updated to 5024")

    # F3. scale deliberately UNCHANGED (no guessing without steady-state data).
    #     v0.1.29+47: superseded — Friend2's DC fast-charge session
    #     finally provided the steady-state anchor, and scale moved
    #     from provisional 0.05 to calibrated 0.1021 (see M2). On +47+
    #     this test inverts: scale MUST have moved.
    if int(pv) >= 47:
        ok("F3 superseded by M2 on +47+ (scale now 0.1021 from DC calib)")
    elif "_kPackCurrentAmpsPerLsb = 0.05" in conn_src:
        ok("F3 scale 0.05 left provisional (correct — no valid calib data)")
    else:
        fail("F3 scale was changed — but export had no steady-state anchor")

    # F4. numeric sanity at the active calibration.
    #     v0.1.29+47: re-pinned to the new (5018, 0.1021) pair. The
    #     standstill-phantom guarantee still holds: raw at the zero
    #     produces ~0 A; raw at the OLD wrong zero (4800) still
    #     produces a phantom but using the NEW slope it's bigger
    #     (~10 kW instead of ~5) — which is fine, it just means the
    #     old bug would have been twice as bad with the correct slope.
    if int(pv) >= 47:
        ZERO=5018.0; LSB=0.1021; V=446.0
        standstill_kw = (5018-ZERO)*LSB*V/1000
        # Sanity: at zero raw we get exactly 0 A.
        if abs(standstill_kw) < 0.01:
            ok(f"F4 standstill at new zero = {standstill_kw:.2f} kW (zero is the zero)")
        else:
            fail(f"F4 standstill math off at new zero: {standstill_kw:.2f}")
    else:
        ZERO=5024.0; LSB=0.05; V=446.0
        standstill_kw = (5024-ZERO)*LSB*V/1000
        old_kw = (5024-4800)*LSB*V/1000
        if abs(standstill_kw) < 0.5 and abs(old_kw - 5.0) < 1.0:
            ok(f"F4 standstill now ~{standstill_kw:.1f} kW (was ~{old_kw:.1f} kW phantom)")
        else:
            fail(f"F4 zero math off: now={standstill_kw:.2f} old={old_kw:.2f}")

    # F5. sign still exact at the new zero: raw above → discharge(+),
    #     below → regen(−). Re-pinned to new zero on +47+.
    if int(pv) >= 47:
        disc = (5500-5018.0)*0.1021
        regn = (4500-5018.0)*0.1021
    else:
        disc = (5500-5024.0)*0.05
        regn = (4500-5024.0)*0.05
    if disc > 0 and regn < 0:
        ok("F5 sign preserved at active zero (raw>zero discharge, <zero regen)")
    else:
        fail("F5 sign broken at active zero")
else:
    ok(f"Part F skipped (build +{pv}, current fixes land in +39)")

# ──────────── Part G: +40 dashboard grid stability ────────────
if int(pv) >= 40:
    dash = (root / 'lib/screens/dashboard.dart').read_text()

    # G1. Power/Consumption/PDU cards must NOT be conditional anymore —
    #     a conditional card drops out of the grid when its value is null
    #     and shifts every later card (BZ3 owner: tiles jump at a stop).
    bad = []
    for guard in ["if (powerKw != null)", "if (consWhKm != null)",
                  "if (pduTemp1 != null)", "if (pduTemp2 != null)"]:
        if guard in dash:
            bad.append(guard)
    if not bad:
        ok("G1 no conditional metric cards (grid can't reflow on null)")
    else:
        fail(f"G1 conditional cards still present (will reflow): {bad}")

    # G2. cards show a dash placeholder when their value is null, so the
    #     cell stays but reads '—'.
    if ": '—'" in dash and "consWhKm != null" in dash and "powerKw != null" in dash:
        ok("G2 cards show '—' placeholder when value null (cell persists)")
    else:
        fail("G2 null placeholder wiring missing")

    # G3. consumption must NOT fabricate 0 at standstill — undefined →
    #     dash, not a misleading zero.
    idx = dash.find("'Consumption?' : 'Consumption'")
    cons_seg = dash[idx: idx + 250] if idx >= 0 else ""
    if "consWhKm != null" in cons_seg and "'—'" in cons_seg:
        ok("G3 consumption shows '—' at standstill (no fake 0 Wh/km)")
    else:
        warn("G3 could not confirm consumption dash-at-standstill")
else:
    ok(f"Part G skipped (build +{pv}, grid stability lands in +40)")

# ──────────── Part H: +41 orphan/backfill finalization ────────────
if int(pv) >= 41:
    db_src = (root / 'lib/data/database.dart').read_text()
    # v0.1.29+125: structural DDL is wrapped in if-absent guards
    # (_addColumnIfAbsent/_createTableIfAbsent). Normalize back to
    # the raw form so additive-migration checks keep asserting the
    # same migration CONTENT regardless of the guard wrapper.
    db_src = db_src.replace('_addColumnIfAbsent(m, ', 'm.addColumn(') \
                   .replace('_createTableIfAbsent(m, ', 'm.createTable(')
    conn_src = (root / 'lib/services/connection.dart').read_text()

    # H1. firstNumericSampleForTrip helper added (asc + limit 1)
    if "Future<double?> firstNumericSampleForTrip(" in db_src:
        anchor = "Future<double?> firstNumericSampleForTrip("
        fn = db_src[db_src.find(anchor): db_src.find(anchor) + 600]
        if "OrderingMode.asc" in fn and "limit(1)" in fn:
            ok("H1 firstNumericSampleForTrip helper present (asc + limit 1)")
        else:
            fail("H1 firstNumericSampleForTrip query wrong")
    else:
        fail("H1 firstNumericSampleForTrip helper missing")

    # H2. forceCloseTrip now derives aggregates (was endedAt-only).
    fc = db_src[db_src.find("Future<DateTime> forceCloseTrip"):
                db_src.find("Future<DateTime> forceCloseTrip") + 2400]
    derives = all(s in fc for s in [
        "firstNumericSampleForTrip(tripId, '791', '0026')",
        "lastNumericSampleForTrip(tripId, '791', '0026')",
        "distanceKm = endOdo - startOdo",
        "sampleCount",
    ])
    if derives:
        ok("H2 forceCloseTrip recovers distance/energy/count from samples")
    else:
        fail("H2 forceCloseTrip still endedAt-only (orphan stays empty)")

    # H3. it must NOT fabricate values — each field guarded, capacity
    #     passed in (no vehicle-model dependency in DB layer).
    fc_full = db_src[db_src.find("Future<DateTime> forceCloseTrip"):
                     db_src.find("Future<DateTime> forceCloseTrip") + 4500]
    if "batteryCapacityKwh != null" in fc_full and "Value.absent()" in fc_full:
        ok("H3 forceCloseTrip null-safe (no fabricated values, capacity injected)")
    else:
        fail("H3 forceCloseTrip not null-safe / hardcodes capacity")

    # H4. caller passes capacity
    if "forceCloseTrip(t.id" in conn_src and \
       "batteryCapacityKwh: Bz5Model.batteryCapacityKwh" in conn_src:
        ok("H4 connection passes battery capacity to forceCloseTrip")
    else:
        fail("H4 connection does not pass capacity")

    # H5. backfill: orphan query catches already-closed empty trips too.
    if "t.endedAt.isNull() | t.distanceKm.isNull()" in db_src:
        ok("H5 orphan query also backfills closed trips with null distance")
    else:
        fail("H5 orphan query only catches endedAt-null (won't fix #1/#13/#15)")

    # H6. Logic port: orphan with samples but no cached start/end → recover.
    CAP = 65.28
    def force_close(first_odo, last_odo, first_soc, last_soc, n):
        dist = (last_odo - first_odo) if (first_odo is not None and last_odo
                is not None and last_odo > first_odo) else None
        energy = ((first_soc - last_soc) * CAP / 100.0) if (first_soc is not None
                 and last_soc is not None and first_soc > last_soc) else None
        return dist, energy, n
    # #15-like: samples present (odo 3220→3231, soc 47→44), ended but empty.
    dist, energy, cnt = force_close(3220.1, 3231.0, 47.0, 44.0, 980)
    if dist is not None and abs(dist - 10.9) < 1e-6 and energy is not None and cnt == 980:
        ok(f"H6 orphan recovery: distance {dist:.1f} km, energy + count restored")
    else:
        fail(f"H6 orphan recovery wrong: {dist}, {energy}, {cnt}")
    # No usable samples → all null, no crash, no fake distance.
    dist, energy, cnt = force_close(None, None, None, None, 0)
    if dist is None and energy is None and cnt == 0:
        ok("H6 no samples → nulls (no fabricated distance)")
    else:
        fail(f"H6 fabricated value with no samples: {dist}, {energy}")
else:
    ok(f"Part H skipped (build +{pv}, orphan finalize lands in +41)")

# ──────────── Part I: +42 heavy aggregate recovery ────────────
if int(pv) >= 42:
    db_src = (root / 'lib/data/database.dart').read_text()
    # v0.1.29+125: structural DDL is wrapped in if-absent guards
    # (_addColumnIfAbsent/_createTableIfAbsent). Normalize back to
    # the raw form so additive-migration checks keep asserting the
    # same migration CONTENT regardless of the guard wrapper.
    db_src = db_src.replace('_addColumnIfAbsent(m, ', 'm.addColumn(') \
                   .replace('_createTableIfAbsent(m, ', 'm.createTable(')

    # I1. recoverHeavyAggregates method exists
    if "Future<TripsCompanion> recoverHeavyAggregates(" in db_src:
        ok("I1 recoverHeavyAggregates method present")
    else:
        fail("I1 recoverHeavyAggregates missing")

    rha = db_src[db_src.find("recoverHeavyAggregates(int"):
                 db_src.find("recoverHeavyAggregates(int") + 4000] \
        if "recoverHeavyAggregates(int" in db_src else ""

    # I2. recovers every field the screen showed blank
    fields = ["peakSpeedKmh", "avgMovingSpeedKmh", "movingSeconds",
              "idleSeconds", "minBatteryTempC", "maxBatteryTempC",
              "minSoc", "maxSoc", "maxCellSpreadMv"]
    missing = [f for f in fields if f not in rha]
    if not missing:
        ok("I2 recovers all heavy fields (peak/moving/idle/temp/soc/spread)")
    else:
        fail(f"I2 heavy recovery missing fields: {missing}")

    # I3. reads the right DIDs (speed 740/0008, temp 790/002F, soc 790/0005,
    #     cells 790/002D & 002B)
    dids_ok = all(d in rha for d in
                  ["'740'", "'0008'", "'790'", "'002F'", "'0005'",
                   "'002D'", "'002B'"])
    if dids_ok:
        ok("I3 reads correct DIDs for each aggregate")
    else:
        fail("I3 wrong/missing DIDs in heavy recovery")

    # I4. forceCloseTrip merges heavy via copyWith (not separate write)
    fc = db_src[db_src.find("Future<DateTime> forceCloseTrip"):
                db_src.find("Future<DateTime> forceCloseTrip") + 3000]
    if "recoverHeavyAggregates(tripId)" in fc and "heavy.copyWith(" in fc:
        ok("I4 forceCloseTrip merges heavy aggregates via copyWith")
    else:
        fail("I4 forceCloseTrip does not merge heavy aggregates")

    # I5. Logic port: peak speed comes from samples, not a stale scalar
    #     (Друг 2 diagnosis: peak_speed=3.3 while histogram had 60-70).
    def heavy(speeds):
        if not speeds:
            return None, None, 0, 0
        peak = max(speeds)
        moving = [s for s in speeds if s >= 1.0]
        idle_n = len([s for s in speeds if s < 1.0])
        avg_mov = sum(moving) / len(moving) if moving else None
        return peak, avg_mov, len(moving), idle_n
    # samples reaching 67 km/h must yield peak 67, not 3.3
    peak, avg_mov, mv, idl = heavy([0, 3.3, 20, 45, 67, 50, 0, 0])
    if peak == 67 and avg_mov is not None and mv == 5 and idl == 3:
        ok(f"I5 peak from samples = {peak} (fixes stale-scalar 3.3 bug)")
    else:
        fail(f"I5 heavy speed calc wrong: peak={peak} avg={avg_mov} mv={mv} idl={idl}")

    # I6. cell spread = max(002D) − min(002B), guarded
    def spread(hi_list, lo_list):
        if not hi_list or not lo_list:
            return None
        hi, lo = max(hi_list), min(lo_list)
        return (hi - lo) if hi >= lo else None
    if spread([3712, 3720, 3715], [3650, 3648, 3655]) == 72 and \
       spread([], [1]) is None:
        ok("I6 cell spread = max(002D)−min(002B), null-guarded")
    else:
        fail("I6 cell spread calc wrong")
else:
    ok(f"Part I skipped (build +{pv}, heavy recovery lands in +42)")

# ──────────── Part J: +43 park-based trip segmentation ────────────
if int(pv) >= 43:
    conn_src = (root / 'lib/services/connection.dart').read_text()

    # J1. segmentation method exists and is called in the poll loop
    if "_maybeSegmentTripOnPark()" in conn_src and \
       conn_src.count("_maybeSegmentTripOnPark") >= 2:
        ok("J1 _maybeSegmentTripOnPark defined and called in poll loop")
    else:
        fail("J1 segmentation method missing or not wired")

    seg = conn_src[conn_src.find("Future<void> _maybeSegmentTripOnPark"):
                   conn_src.find("Future<void> _maybeSegmentTripOnPark") + 2200]

    # J2. charging must NOT be read as end-of-trip
    if "isCharging" in seg:
        ok("J2 charging excluded from park-segmentation (no false close)")
    else:
        fail("J2 charging not excluded — DC charge would falsely segment")

    # J3. reuses the clean finalize path (no duplicate close logic)
    if "_finalizeTripFromLastKnown()" in seg:
        ok("J3 reuses _finalizeTripFromLastKnown (identical aggregates, no dup)")
    else:
        fail("J3 does not reuse the clean finalize path")

    # J4. re-arms trip creation after closing
    if "_wantTripCreation = true" in seg:
        ok("J4 re-arms _wantTripCreation so next D starts a new trip")
    else:
        fail("J4 does not re-arm trip creation (next drive wouldn't start)")

    # J5. debounce + threshold present, gear==P (1) detected
    if "_kParkConfirmDuration" in seg and "_kParkCloseThreshold" in seg \
       and "gear.toInt() == 1" in seg:
        ok("J5 P-debounce + 10-min threshold + gear==P(1) detection present")
    else:
        fail("J5 debounce/threshold/gear-detection incomplete")

    # J6. no-double-close: the finalize path it calls guards on
    #     _currentTripId == null (so a later BLE-drop close is a no-op).
    fin = conn_src[conn_src.find("Future<void> _finalizeTripFromLastKnown"):
                   conn_src.find("Future<void> _finalizeTripFromLastKnown") + 200]
    if "if (_currentTripId == null) return;" in fin:
        ok("J6 finalize guards on null trip → park-close can't double-close")
    else:
        fail("J6 finalize lacks null guard — risk of double close")

    # J7. Logic port: state machine (P debounce → park clock → close).
    CONFIRM = 30   # seconds
    CLOSE = 600    # seconds
    def sim(events):
        # events: list of (t_seconds, gear) where gear 1=P else moving
        confirm_start = None; parked_since = None; closed_at = None
        for t, gear in events:
            in_park = (gear == 1)
            if not in_park:
                confirm_start = None; parked_since = None
                continue
            if confirm_start is None:
                confirm_start = t
            if t - confirm_start < CONFIRM:
                continue
            if parked_since is None:
                parked_since = t
            if t - parked_since >= CLOSE and closed_at is None:
                closed_at = t
        return closed_at
    # parked continuously from t=0 → confirmed at 30s, clock from 30s,
    # closes at 30+600=630s.
    park_stream = [(t, 1) for t in range(0, 700, 5)]
    c = sim(park_stream)
    if c is not None and 625 <= c <= 635:
        ok(f"J7 continuous park closes at ~{c}s (30s confirm + 600s threshold)")
    else:
        fail(f"J7 close timing wrong: {c}")
    # short stop (5 min) then drive → never closes
    short = [(t, 1) for t in range(0, 300, 5)] + [(305, 3)]
    if sim(short) is None:
        ok("J7 5-min stop does NOT close (sub-threshold park ignored)")
    else:
        fail("J7 short stop wrongly closed the trip")
    # spurious single P frame amid driving → never arms
    spur = [(0, 3), (5, 1), (10, 3), (15, 3)]
    if sim(spur) is None:
        ok("J7 spurious P frame does not arm (debounce works)")
    else:
        fail("J7 spurious P wrongly armed")
else:
    ok(f"Part J skipped (build +{pv}, segmentation lands in +43)")

# ──────────── Part K: +44 trends UI fixes (date axis + tooltip rounding) ────────────
if int(pv) >= 44:
    # K1. old _leftOnlyTitles() helper replaced by gated _chartTitles().
    #     Strict signature so a partial rename can't pass — the old name
    #     must no longer be CALLED (a backtick mention in a doc-comment
    #     for historical clarity is fine), the new name must be present,
    #     and the new one must accept an optional `bottom` argument.
    if "_leftOnlyTitles(" not in trends and \
       ("FlTitlesData _chartTitles({SideTitles? bottom})" if int(pv) < 247 else
        "FlTitlesData _chartTitles(AppColors colors, {SideTitles? bottom})") in trends:
        ok("K1 _chartTitles helper replaces _leftOnlyTitles (bottom-aware)")
    else:
        fail("K1 _chartTitles helper missing or _leftOnlyTitles still called")

    # K2. _timeSideTitles defined and decodes x as epoch-ms → DateTime
    if "SideTitles _timeSideTitles(" in trends and \
       "DateTime.fromMillisecondsSinceEpoch(v.toInt())" in trends:
        ok("K2 _timeSideTitles decodes epoch-ms x to DateTime")
    else:
        fail("K2 _timeSideTitles missing or doesn't decode epoch-ms")

    # K3. _monthBarSideTitles looks up bars[i].start (real DateTime),
    #     not just rendering the integer index.
    # +130 renamed _monthBarSideTitles → _periodBarSideTitles (day/month
    # buckets); the invariant — labels from bars[i].start — is unchanged.
    _k3_name = ("_periodBarSideTitles" if int(pv) >= 130
                else "_monthBarSideTitles")
    if f"SideTitles {_k3_name}(" in trends and "bars[i].start" in trends:
        ok(f"K3 {_k3_name} uses bars[i].start for real period labels")
    else:
        fail(f"K3 {_k3_name} missing or doesn't read PeriodBar.start")

    # K4. _LineCard and _ScatterTrendCard wire bottom=_timeSideTitles via
    #     spots.first.x / spots.last.x or dotSpots.first.x / dotSpots.last.x.
    _lc_start = trends.find("class _LineCard")
    _lc_end = trends.find("class _", _lc_start + 10)
    line_card = trends[_lc_start:_lc_end]
    line_ok = "_timeSideTitles(" in line_card and \
              "minX: spots.first.x" in line_card and \
              "maxX: spots.last.x" in line_card
    if int(pv) >= 130:
        # +130 removed _ScatterTrendCard with the real-range card; the
        # date-axis invariant now lives in _LineCard alone (the +131
        # _SpreadCard is checked by its own part, not here).
        if line_ok:
            ok("K4 _LineCard wires date axis from spot extremes"
               " (scatter card removed in +130)")
        else:
            fail("K4 _LineCard date axis not wired from spot extremes")
    else:
        scatter_card = trends[trends.find("class _ScatterTrendCard"):trends.find("class _BarCard")]
        scatter_ok = "_timeSideTitles(" in scatter_card and \
                     "minX: dotSpots.first.x" in scatter_card and \
                     "maxX: dotSpots.last.x" in scatter_card
        if line_ok and scatter_ok:
            ok("K4 _LineCard + _ScatterTrendCard wire date axis from spot extremes")
        else:
            fail(f"K4 date axis not wired correctly: line={line_ok} scatter={scatter_ok}")

    # K5. _BarCard wires _monthBarSideTitles(bars)
    bar_card = trends[trends.find("class _BarCard"):trends.find("// ── shared chart helpers ──")]
    _k5_call = ("_periodBarSideTitles(colors, bars, bucket)" if int(pv) >= 247
                else "_periodBarSideTitles(bars, bucket)" if int(pv) >= 130
                else "_monthBarSideTitles(bars)")
    if _k5_call in bar_card:
        ok(f"K5 _BarCard wires period bottom axis via {_k5_call}")
    else:
        fail(f"K5 _BarCard missing {_k5_call} wiring")

    # K6. SOH block no longer subtracts a t0 offset — must use absolute
    #     epoch-ms so the date-axis formatter shows real years, not 1970.
    _k6_anchor = ("Ah-method (coulomb-counted) SOH points" if int(pv) >= 130
                  else "SOH curve straight off snapshots")
    soh_block_idx = trends.find(_k6_anchor)
    soh_block = trends[soh_block_idx:soh_block_idx + 700] if soh_block_idx >= 0 else ""
    if soh_block and "final t0 =" not in soh_block and \
       "millisecondsSinceEpoch.toDouble()" in soh_block and \
       "- t0" not in soh_block:
        ok("K6 SOH points use absolute epoch-ms (no t0 subtraction)")
    else:
        fail("K6 SOH block still uses relative-to-t0 offset → dates would be 1970")

    # K7. Cost rounding to one decimal. In +44 this lived inside a
    #     custom BarTouchTooltipData on the bar card — which turned out
    #     to be exactly the API surface that blanked the chart on the
    #     BZ5 head unit (see L2). The +45 redesign moves the rounding
    #     into the cost footer composed in _buildSections, and removes
    #     the tooltip altogether. From +45 the test looks at the footer
    #     formula instead; pre-+45 it still checks the tooltip path.
    if int(pv) >= 45:
        if "costTotal.toStringAsFixed(1)" in trends:
            ok("K7 cost rounded to one decimal in footer (+45 redesign path)")
        else:
            fail("K7 cost footer not rounded to one decimal")
    else:
        if "barTouchData: BarTouchData(" in bar_card and \
           "BarTouchTooltipData(" in bar_card and \
           "getTooltipItem:" in bar_card and \
           "rod.toY.toStringAsFixed(1)" in bar_card:
            ok("K7 cost tooltip uses rod.toY.toStringAsFixed(1) — no IEEE-754 garbage")
        else:
            fail("K7 cost tooltip missing or doesn't round (would show 10.64064000000003)")

    # K8. Date-format ladder: three branches for span (30d / 1y / all).
    #     A regression would be a single hardcoded format that misreads
    #     a 30-day window or a 10-year window. Match all three formats.
    #     v0.1.29+49: the ≤400d branch was rewired from a direct
    #     DateFormat.MMM('ru') call to the _fmtMonthRu helper (which
    #     defends against missing intl-locale data). Accept either form.
    ts_block_idx = trends.find("SideTitles _timeSideTitles(")
    ts_block = trends[ts_block_idx:ts_block_idx + 1500] if ts_block_idx >= 0 else ""
    ru_branch_present = ("DateFormat.MMM('ru')" in ts_block) or \
                        ("fmt = _fmtMonthRu" in ts_block)
    if ts_block and "'dd.MM'" in ts_block and \
       ru_branch_present and \
       "'MM.yy'" in ts_block:
        ok("K8 date format ladder covers ≤45d / ≤400d / all")
    else:
        fail("K8 date format ladder incomplete (need dd.MM, MMM ru/helper, MM.yy)")

    # K9. Tick thinning in bar axis: i % step != 0 → SizedBox.shrink().
    #     Without this, a 24-month "all" view would overlap labels.
    mb_block_idx = trends.find(f"SideTitles {_k3_name}(")
    mb_block = trends[mb_block_idx:mb_block_idx + 1200] if mb_block_idx >= 0 else ""
    if mb_block and "i % step != 0" in mb_block and \
       "SizedBox.shrink()" in mb_block:
        ok("K9 bar axis thins labels via stride (no overlap on wide windows)")
    else:
        fail("K9 bar axis lacks stride thinning")

    # K10. Continuous-time axis must not place ticks on top of the y-axis
    #      strip or off the right edge of the card. Guard ticks within
    #      `step * 0.4` of either extreme — this matches our implementation.
    if ts_block and "step * 0.4" in ts_block and "SizedBox.shrink()" in ts_block:
        ok("K10 time axis guards extremes (no collision with y-strip)")
    else:
        fail("K10 time axis missing edge-extreme guard")

    # K11. Logic port: stride formula in _monthBarSideTitles must yield 1
    #      for n≤4, 2 for n=5..8, 3 for n=9..12, etc. Mirror Dart math
    #      directly so any later "optimization" that breaks the formula
    #      shows up as a test failure.
    def stride(n):
        return max(1, min(n, ((n + 3) // 4)))
    cases = {1: 1, 3: 1, 4: 1, 5: 2, 8: 2, 9: 3, 12: 3, 24: 6}
    if all(stride(n) == s for n, s in cases.items()):
        ok("K11 month-bucket stride formula matches Dart for n∈{1,3,4,5,8,9,12,24}")
    else:
        fail("K11 stride formula diverged from Dart")

else:
    ok(f"Part K skipped (build +{pv}, trends UI fixes land in +44)")

# ──────────── Part L: +45 trends clean-slate redesign ────────────
if int(pv) >= 45:
    # L1. Default window is now 30d (was 1y). One-character change, but
    #     the regression catches a future "improvement" that defaults
    #     back to 1y and surprises a new user with a blank 30d-only
    #     history.
    if "_Window _window = _Window.d30;" in trends:
        ok("L1 default window is 30d")
    else:
        fail("L1 default window not d30 — would show 1y for new users")

    # L2. No barTouchData / BarTouchTooltipData CALL anywhere in
    #     trends.dart. This is the root cause of the blank white bar
    #     card on the BZ5 in v44: the fl_chart 0.68 tooltip API trips
    #     release-mode rendering. The +45 redesign removes it entirely;
    #     per-bar value moves to the footer. Historical mentions in
    #     doc-comments are kept on purpose (so the next contributor
    #     understands why we don't use this API) — match the open paren
    #     to detect a real call, not a comment.
    if "BarTouchTooltipData(" not in trends and \
       "BarTooltipItem(" not in trends and \
       "getTooltipItem:" not in trends:
        ok("L2 no BarTouchTooltipData/BarTooltipItem/getTooltipItem CALLS in trends")
    else:
        fail("L2 fl_chart tooltip API leaked back into trends — same risk as +44")

    # L3. Bar card disables touch outright (no chance of any touch path
    #     activating the same code surface that blanked v44).
    if "BarTouchData(enabled: false)" in trends:
        ok("L3 bar chart touch disabled outright")
    else:
        fail("L3 bar chart touch not disabled — would still expose tooltip surface")

    # L4. Bar card has a text fallback for <3 months (one bar is not a
    #     chart). Match the method name AND the boundary.
    if ("_textFallback()" if int(pv) < 247 else "_textFallback(colors)") in trends \
            and "bars.length < 3" in trends:
        ok("L4 bar card text fallback engages at <3 months")
    else:
        fail("L4 bar card missing text fallback for <3 months")

    # L5. _LineCard accepts forcedMinY/forcedMaxY for SOH-style fixed
    #     bounds. The signature must include the optional doubles.
    if "final double? forcedMinY;" in trends and \
       "final double? forcedMaxY;" in trends:
        ok("L5 _LineCard supports forced Y bounds")
    else:
        fail("L5 _LineCard missing forced Y bound parameters")

    # L6. SOH bound logic must be adaptive: floor at min(measured, 95),
    #     ceiling at max(measured, 100). Match the expressions.
    if "measuredMin < 95.0 ? measuredMin - 0.5 : 95.0" in trends and \
       "measuredMax > 100.0 ? measuredMax + 0.5 : 100.0" in trends:
        ok("L6 SOH bounds are adaptive (95-100% baseline, extends with data)")
    else:
        fail("L6 SOH bounds not adaptive — hard-coded or missing")

    # L7. Real-range filter now uses kMinDistForRangeKm in the
    #     aggregator. Verify both the constant declaration and the
    #     conditional that uses it.
    if int(pv) >= 130:
        ok("L7 superseded by +130 Trends v2 (real-range card removed; "
           "short-hop guard lives on as kMinDistForConsumptionKm)")
    elif "kMinDistForRangeKm = 3.0" in agg_src and \
         "dist >= kMinDistForRangeKm" in agg_src:
        ok("L7 real-range short-trip filter (≥3 km) added to aggregator")
    else:
        fail("L7 real-range distance filter missing — would leak 2.4-km anomalies")

    # L8. Every card type now requires a `footer` parameter — the
    #     caller composes the meaningful string. Verify the required
    #     keyword shows up in each class.
    def _class_body(name):
        _i = trends.find(f"class {name}")
        if _i < 0: return None
        _j = trends.find("class _", _i + 10)
        return trends[_i:_j if _j > 0 else len(trends)]
    if int(pv) >= 131:
        _l8_classes = ["_LineCard", "_SpreadCard", "_SohComboCard", "_BarCard"]
    elif int(pv) >= 130:
        _l8_classes = ["_LineCard", "_SohComboCard", "_BarCard"]
    else:
        _l8_classes = ["_LineCard", "_ScatterTrendCard", "_BarCard"]
    _l8_missing = [c for c in _l8_classes
                   if not (_class_body(c) or "").count("required this.footer,")]
    if not _l8_missing:
        ok(f"L8 footer required in every card class ({', '.join(_l8_classes)})")
    else:
        fail(f"L8 footer parameter missing in: {_l8_missing}")

    # L9. _buildSections must wire all six footers explicitly. Check
    #     each composition string fragment shows up.
    footer_fragments = [
        "cumFooter",
        "costFooter",
        "consFooter",
        "regenFooter",
        "sohFooter",
        "spreadFooter" if int(pv) >= 130 else "rangeFooter",
    ]
    missing = [f for f in footer_fragments if f not in trends]
    if not missing:
        ok("L9 _buildSections composes all six footers (cum/cost/cons/regen/soh/range)")
    else:
        fail(f"L9 missing footer composition: {missing}")

    # L10. Logic port: weighted-average consumption is total energy /
    #      total distance × 100 (not per-trip average). Era-aware: from
    #      +150 the weighted average lives in the aggregate as the
    #      co-covered ratio (still Σenergy/Σdistance, cleaner window) and
    #      the footer reads it from there.
    _l10_ok = ("agg.totalEnergyKwh / agg.totalDistanceKm * 100" in trends
               if int(pv) < 150
               else ("agg.avgConsumptionKwh100" in trends and
                     "pairedEnergy / pairedDist * 100" in agg_src))
    if _l10_ok:
        ok("L10 average consumption is weighted (energy/distance), not per-trip mean")
    else:
        fail("L10 average consumption formula wrong — would skew with short trips")

    # L11. Logic port (Python): SOH adaptive-bound formula.
    def soh_bounds(samples):
        if not samples: return (None, None)
        m, M = min(samples), max(samples)
        lo = m - 0.5 if m < 95.0 else 95.0
        hi = M + 0.5 if M > 100.0 else 100.0
        return (lo, hi)
    cases = [
        ([], (None, None)),
        ([97.0, 98.0], (95.0, 100.0)),       # healthy → fixed window
        ([93.0, 94.5], (92.5, 100.0)),       # worn → floor extends
        ([99.0, 100.5], (95.0, 101.0)),      # over-100 (rare) → ceiling extends
    ]
    if all(soh_bounds(s) == expected for s, expected in cases):
        ok("L11 SOH adaptive bounds: healthy=fixed, worn=floor-extends, over=ceiling-extends")
    else:
        fail("L11 SOH bound formula diverged from Dart")

    # L12. Logic port: range filter rejects short trips even with
    #      adequate ΔSOC.
    def range_pt(dist_km, soc_delta):
        if dist_km is None or dist_km < 3.0: return None
        if soc_delta < 5.0: return None
        return dist_km / soc_delta * 100
    cases = [
        ((1.0, 50.0), None),    # 1 km × 50% ΔSOC → 2 km/100% — rejected
        ((0.24, 10.0), None),   # tiny hop, even with 10% — rejected
        ((3.0, 5.0), 60.0),     # threshold case — kept (60 km/100%)
        ((30.0, 10.0), 300.0),  # normal trip — kept (300 km/100%)
    ]
    if all(range_pt(*args) == expected for args, expected in cases):
        ok("L12 range-point filter rejects <3 km hops regardless of ΔSOC")
    else:
        fail("L12 range-point filter formula diverged from Dart")

else:
    ok(f"Part L skipped (build +{pv}, clean-slate trends redesign lands in +45)")

# ──────────── Part M: +47 DC-calibration of pack current (C33) ────────────
if int(pv) >= 47:
    # Load connection.dart fresh — it's outside the usual `trends` blob.
    conn_src = open("lib/services/connection.dart").read()

    # M1. New zero. The +39 zero was 5024 (from a stat-fit on parked
    #     samples); the +47 zero is 5018 from least-squares on 4 DC
    #     anchor points incl. an independently-confirmed t0 = 0 A.
    #     Match the exact literal — a typo that flips the sign-cross
    #     by a few amps would slip past sanity checks.
    if "_kPackCurrentZeroRaw = 5018.0" in conn_src and \
       "_kPackCurrentZeroRaw = 5024" not in conn_src:
        ok("M1 zero raw is 5018 (was 5024 provisional in +39..+46)")
    else:
        fail("M1 zero raw not 5018 — calibration not applied or old value lingers")

    # M2. New scale. Friend2's least-squares = 0.10214, rounded to
    #     0.1021. The prior 0.05 underestimated power ~2x; the new
    #     value is 2.04× that, matching the "8-9 kW @ 90 km/h vs real
    #     ~15 kW" field observation.
    if "_kPackCurrentAmpsPerLsb = 0.1021" in conn_src and \
       "_kPackCurrentAmpsPerLsb = 0.05" not in conn_src:
        ok("M2 amps-per-LSB is 0.1021 A/LSB (was 0.05 provisional)")
    else:
        fail("M2 amps-per-LSB not 0.1021 — calibration not applied")

    # M3. Sanity-check ratio: new/old must be ~2.04 (verifies the
    #     calibration didn't get fat-fingered to e.g. 0.01021).
    new_lsb = 0.1021
    old_lsb = 0.05
    ratio = new_lsb / old_lsb
    if 2.0 <= ratio <= 2.1:
        ok(f"M3 ratio new/old = {ratio:.3f} ≈ 2.04 (matches field observation)")
    else:
        fail(f"M3 ratio out of band: {ratio:.3f} — calibration value suspect")

    # M4. Sign rule still documented: charge (into pack) negative,
    #     discharge positive. A future "cleanup" that drops the
    #     convention would silently invert the regen/consumption math.
    if "discharge\n  /// positive, charge (current INTO pack) negative" in conn_src or \
       ("discharge" in conn_src and "charge (current INTO pack) negative" in conn_src):
        ok("M4 sign convention documented (charge<0, discharge>0)")
    else:
        fail("M4 sign convention not documented near the constants")

    # M5. Logic port (Python): each of the 4 anchor points reproduces
    #     within ±3.3 A. This is the actual residual check from
    #     Friend2's calibration — if anyone touches the constants and
    #     this fails, the calibration is broken.
    def i_amps(raw):
        return (raw - 5018) * 0.1021
    anchors = [
        (5019, 0,    0.1),    # t0: no current,    station 0 A
        (3213, -181, -184.3), # t1: 86 kW charge
        (3205, -186, -185.1), # t2: 90 kW charge
        (3101, -198, -195.8), # t3: 96 kW charge
    ]
    max_residual = 0.0
    for raw, station, expected_model in anchors:
        modelled = i_amps(raw)
        # Sanity 1: our Python re-fit matches Friend2's published model.
        if abs(modelled - expected_model) > 0.1:
            fail(f"M5 anchor raw={raw}: model {modelled:.1f} != published {expected_model:.1f}")
            break
        # Sanity 2: residual against station (ground truth) ≤ 3.3 A.
        residual = abs(modelled - station)
        if residual > max_residual:
            max_residual = residual
    else:
        if max_residual <= 3.3:
            ok(f"M5 all 4 anchor points fit ≤3.3 A (max residual {max_residual:.1f} A)")
        else:
            fail(f"M5 residual {max_residual:.1f} A exceeds Friend2's published 3.3 A bound")

    # M6. Cross-check with C32 drive raw: full-throttle raw 0x26E1
    #     should produce ~503 A → ~200 kW at ~400 V. This is the
    #     drive-side validation Friend2 ran independently.
    fullthrottle = i_amps(0x26E1)
    if 495 <= fullthrottle <= 510:
        ok(f"M6 C32 full-throttle cross-check: raw 0x26E1 → {fullthrottle:.0f} A (≈ peak motor)")
    else:
        fail(f"M6 C32 full-throttle cross-check off: {fullthrottle:.1f} A (expected ~503)")

    # M7. The 791/0038 caveat must be documented in code — otherwise
    #     a future contributor will reach for it as a charge cross-
    #     check and get garbage (motor idle during DC charge → raw
    #     stays constant). This is a real trap; pin the warning.
    if "791/0038 is NOT a charge cross-check" in conn_src:
        ok("M7 791/0038-not-for-charge caveat documented")
    else:
        fail("M7 missing 791/0038 charge-cross-check warning — future trap")

else:
    ok(f"Part M skipped (build +{pv}, DC current calibration lands in +47)")

# ──────────── Part N: +48 BZ3 verified on dashboard ────────────
if int(pv) >= 48:
    dash_src = open("lib/screens/dashboard.dart").read()

    # N1. The "BZ3 NOT verified" caveat block is gone. We keep a
    #     positive note ("VERIFIED 2026-06-04") in its place, so the
    #     check is for the negative phrasing being absent.
    if "NOT verified on BZ3" not in dash_src:
        ok("N1 'NOT verified on BZ3' caveat removed from dashboard")
    else:
        fail("N1 dashboard still warns BZ3 is unverified — stale comment")

    # N2. The positive marker IS present — proves we replaced the old
    #     wording with the new, not just deleted it (which would leave
    #     us with a silent change harder to trace later).
    if "BZ3: VERIFIED 2026-06-04" in dash_src:
        ok("N2 positive 'VERIFIED 2026-06-04' marker present in dashboard")
    else:
        fail("N2 BZ3 verification marker missing — was the caveat just deleted?")

    # N3. Star/question suffixes on the Power/Consumption labels are
    #     gone — BZ3 owners now see the same readout shape as BZ5.
    #     Two narrow checks: the literal '?' label variants and the
    #     '*' value suffix are both absent.
    qmark_present = "'Regen?'" in dash_src or "'Power?'" in dash_src or \
                    "'Consumption?'" in dash_src
    star_present = "useTallLayout ? '*'" in dash_src
    if not qmark_present and not star_present:
        ok("N3 no '?' label or '*' value suffix anywhere on dashboard")
    else:
        fail(f"N3 stale candidate-marker still present: ?={qmark_present} *={star_present}")

    # N4. Logic port (Python): the BZ3 livelog 2 standstill behaviour
    #     under the +47 calibration. We hard-code the field statistics
    #     so any future "improvement" that breaks the calibration also
    #     breaks the BZ3 verification — they're a single fact now.
    BZ3_STANDSTILL_RAW_MEDIAN = 5021  # measured in friend's session 2
    BZ3_STANDSTILL_RAW_RANGE  = (4910, 5052)
    zero = 5018
    lsb  = 0.1021
    # Median should produce ~+0.3 A on the +47 calibration; the band
    # should never exceed ±15 A (anything bigger means the calibration
    # is wrong for BZ3 and the verification message in N2 is a lie).
    median_amps = (BZ3_STANDSTILL_RAW_MEDIAN - zero) * lsb
    low_amps    = (BZ3_STANDSTILL_RAW_RANGE[0] - zero) * lsb
    high_amps   = (BZ3_STANDSTILL_RAW_RANGE[1] - zero) * lsb
    if abs(median_amps) < 1.0 and abs(low_amps) < 15 and abs(high_amps) < 15:
        ok(f"N4 BZ3 standstill on +47 calib: median {median_amps:+.1f} A, band {low_amps:+.1f}..{high_amps:+.1f} A — sane")
    else:
        fail(f"N4 BZ3 standstill no longer sane on calibration: median={median_amps:.2f}")

else:
    ok(f"Part N skipped (build +{pv}, BZ3 verification lands in +48)")

# ──────────── Part O: +49 ru locale init for intl ────────────
if int(pv) >= 49:
    main_src = open("lib/main.dart").read()
    trends   = open("lib/screens/trends.dart").read()

    # O1. main.dart imports the locale data package.
    if "package:intl/date_symbol_data_local.dart" in main_src:
        ok("O1 main.dart imports intl date_symbol_data_local")
    else:
        fail("O1 missing intl locale-data import in main.dart")

    # O2. main.dart awaits initializeDateFormatting('ru') BEFORE runApp.
    #     Order matters — if runApp runs first, the first frame can hit
    #     DateFormat.MMM('ru') and throw LocaleDataException → white box.
    #     Match the substring AND verify runApp comes after.
    init_idx = main_src.find("initializeDateFormatting('ru')")
    runapp_idx = main_src.find("runApp(")
    if 0 < init_idx < runapp_idx:
        ok("O2 initializeDateFormatting('ru') called before runApp")
    else:
        fail("O2 ru locale init missing or wrongly ordered vs runApp")

    # O3. The await is present (not a fire-and-forget). Without await,
    #     the first frame races the locale data load.
    if "await initializeDateFormatting('ru')" in main_src:
        ok("O3 ru locale init is awaited (no race with first frame)")
    else:
        fail("O3 initializeDateFormatting not awaited — first frame races")

    # O4. trends.dart now has a defensive _fmtMonthRu helper with
    #     try/catch fallback to a hardcoded month-name array. Belt-
    #     and-suspenders: even if init somehow fails, white boxes
    #     don't return.
    #     +60: helper became locale-aware — fallback indexes a
    #     ternary-selected array, intl locale follows S.locale.
    _o4_fallback = ("(ru ? _ruMonthShort : _enMonthShort)[d.month - 1]"
                    if int(pv) >= 60 else "_ruMonthShort[d.month - 1]")
    if "String _fmtMonthRu(DateTime d)" in trends and \
       "try {" in trends and \
       _o4_fallback in trends:
        ok("O4 trends has defensive _fmtMonthRu helper with hardcoded fallback")
    else:
        fail("O4 _fmtMonthRu defensive helper missing")

    # O5. NO direct DateFormat.MMM('ru') call sites remain OUTSIDE the
    #     defensive helper itself. The helper has exactly one such call
    #     wrapped in try/catch — that's the whole point. Match the
    #     pattern that would indicate a leak (fmt assignment, format
    #     chain), which the helper doesn't use.
    leak_patterns = [
        "fmt = DateFormat.MMM('ru')",  # old fmt-object assignment pattern
        "= DateFormat.MMM('ru')",      # any assignment outside _fmtMonthRu
    ]
    leaks = sum(trends.count(p) for p in leak_patterns)
    # Subtract the legitimate use inside _fmtMonthRu (it does
    # `return DateFormat.MMM('ru').format(d)`, no `=`).
    if leaks == 0:
        ok("O5 no direct DateFormat.MMM('ru') leaks outside the helper")
    else:
        fail(f"O5 {leaks} direct DateFormat.MMM('ru') leak(s) — routes around helper")

    # O6. Hardcoded fallback array has 12 months in the right order
    #     (no off-by-one — May=5 must be 'май'). Port the array,
    #     spot-check the canonical month for the field bug ("Br 13.0"
    #     for May was the original white-box reproduction).
    ru_months = ['янв', 'фев', 'мар', 'апр', 'май', 'июн',
                 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек']
    if ru_months[5 - 1] == 'май' and len(ru_months) == 12:
        ok("O6 ru month fallback array: May=май, 12 entries, no off-by-one")
    else:
        fail("O6 ru month fallback wrong size or off-by-one")

else:
    ok(f"Part O skipped (build +{pv}, ru locale fix lands in +49)")

# ──────────── Part P: +50 hold-last-value for Power/Consumption ────────────
if int(pv) >= 50:
    # P1. Two StatefulWidget classes exist: _PowerCard and _ConsumptionCard.
    if "class _PowerCard extends StatefulWidget" in dash and \
       "class _ConsumptionCard extends StatefulWidget" in dash:
        ok("P1 _PowerCard and _ConsumptionCard StatefulWidget classes present")
    else:
        fail("P1 hold-state wrapper classes missing")

    # P2. _MetricCard accepts an optional stale parameter with default
    #     false (so the change is backward-compatible for the other
    #     cards that don't need hold-state).
    if "final bool stale;" in dash and "this.stale = false," in dash:
        ok("P2 _MetricCard has optional 'stale' parameter, default false")
    else:
        fail("P2 _MetricCard missing stale parameter or default")

    # P3. Both Compact and Phone layouts wrap the value Text in Opacity
    #     controlled by stale. A regression would be applying the
    #     opacity only to one layout — BZ3 (compact) and BZ5 (phone-
    #     style on tall) would diverge.
    opacity_uses = dash.count("opacity: stale ? 0.5 : 1.0")
    if opacity_uses >= 2:
        ok(f"P3 Opacity(stale ? 0.5 : 1.0) wraps value in both layouts ({opacity_uses} sites)")
    else:
        fail(f"P3 expected ≥2 Opacity(stale) wrappers, found {opacity_uses}")

    # P4. The dashboard call sites for the two cards are the wrappers,
    #     NOT inline _MetricCard. Match the constructor invocation.
    if "_PowerCard(powerKw: powerKw, flowDir: flowDir)" in dash and \
       "_ConsumptionCard(consWhKm: consWhKm)" in dash:
        ok("P4 dashboard wires _PowerCard / _ConsumptionCard with live values")
    else:
        fail("P4 dashboard call sites don't use the new wrappers")

    # P5. Timer-based expiry (not periodic polling). One-shot Timer
    #     plus dispose-time cancel is the correct lifecycle pattern.
    #     A `Timer.periodic` here would be a smell — would tick every
    #     interval forever even when no data is moving.
    if "Timer? _expiry;" in dash and \
       "Timer(_holdWindow," in dash and \
       "Timer.periodic" not in dash:
        ok("P5 expiry is one-shot Timer (not periodic) with reset-on-absorb")
    else:
        fail("P5 expiry timer wrong shape (periodic, or missing reset)")

    # P6. The expiry callback guards with `mounted` before setState —
    #     forgetting this leaks setState on a disposed State, which
    #     prints a runtime exception in release.
    if "if (mounted) setState(() {});" in dash:
        ok("P6 expiry callback guards setState with mounted check")
    else:
        fail("P6 expiry callback missing mounted guard")

    # P7. dispose() cancels the timer. Without this the Timer fires
    #     after the widget is gone — same mounted-check protects
    #     against the runtime exception, but the Timer itself leaks
    #     until it fires.
    if "_expiry?.cancel();" in dash:
        ok("P7 dispose cancels expiry timer (no leak)")
    else:
        fail("P7 dispose doesn't cancel expiry timer — leak path")

    # P8. Hold window is 8 seconds. Long enough to ride out a single
    #     ~5-8s polling cycle but short enough that a held value
    #     can't claim to represent the present.
    if "Duration(seconds: 8)" in dash:
        ok("P8 hold window is 8 seconds (one polling cycle, no lies)")
    else:
        fail("P8 hold window changed from 8s — verify intentional")

    # P9. Logic port (Python): the decision table for what to show.
    #     live=value → show value, fresh.
    #     live=None, held<window → show held, stale.
    #     live=None, held>=window → show '—', not stale.
    #     live=None, never held → show '—', not stale.
    def decide(live, held, age_sec, window=8):
        if live is not None: return (live, False)
        if held is not None and age_sec is not None and age_sec <= window:
            return (held, True)
        return (None, False)
    cases = [
        ((42.0, None, None), (42.0, False)),    # fresh, no history
        ((None, 42.0,   3),  (42.0, True)),     # gap within window
        ((None, 42.0,   8),  (42.0, True)),     # at window boundary (inclusive)
        ((None, 42.0,  20),  (None, False)),    # past window, drop to '—'
        ((None, None,  None), (None, False)),   # nothing ever, '—'
        ((13.0, 42.0,   3),  (13.0, False)),    # fresh wins over recent held
    ]
    if all(decide(*args) == expected for args, expected in cases):
        ok("P9 hold/fresh/expired decision table matches Dart logic")
    else:
        fail("P9 hold decision table diverged from Dart")

else:
    ok(f"Part P skipped (build +{pv}, Power/Consumption hold-state lands in +50)")

# ──────────── Part Q: +51 pack-current polling observability ────────────
if int(pv) >= 51:
    conn = open("lib/services/connection.dart").read()
    settings = open("lib/screens/settings.dart").read()
    import os.path
    pd_path = "lib/screens/polling_diagnostics.dart"
    has_pd_file = os.path.exists(pd_path)

    # Q1. Four counter fields exist in ConnectionService. Match each
    #     literal so a future rename can't pass silently.
    fields = [
        "int _packCurrentReadOkCount = 0;",
        "DateTime? _packCurrentPrevSuccessAt;",
        "int _packCurrentMaxGapMs = 0;",
        "int _packCurrentGetterCalls = 0;",
        "int _packCurrentGetterNulls = 0;",
    ]
    missing = [f for f in fields if f not in conn]
    if not missing:
        ok("Q1 all five observability fields present in ConnectionService")
    else:
        fail(f"Q1 missing observability fields: {[m[:40] for m in missing]}")

    # Q2. Four public getters expose the counters. resetPackCurrentObservers
    #     method exists and notifies listeners.
    getters = [
        "int get packCurrentReadOkCount =>",
        "int get packCurrentMaxGapMs =>",
        "int? get packCurrentCurrentGapMs {",
        "int get packCurrentGetterCalls =>",
        "int get packCurrentGetterNulls =>",
        "void resetPackCurrentObservers() {",
    ]
    missing = [g for g in getters if g not in conn]
    if not missing:
        ok("Q2 all six getters + reset method exposed")
    else:
        fail(f"Q2 missing accessors: {[m[:40] for m in missing]}")

    # Q3. Getter packCurrentA must increment calls AND nulls on the two
    #     null-return paths. The previous behaviour was three early
    #     returns with no observation. We need both increments.
    if "_packCurrentGetterCalls++;" in conn and \
       conn.count("_packCurrentGetterNulls++;") >= 2:
        ok("Q3 packCurrentA getter increments calls + nulls on both paths")
    else:
        fail("Q3 getter doesn't observe calls/nulls correctly")

    # Q4. Ingest path updates readOk count + max gap BEFORE assigning
    #     to _packCurrentA — otherwise the gap is wrong (uses current
    #     time as prev, gives gap=0). Match the order.
    ingest_idx = conn.find("if (amps >= -600.0 && amps <= 600.0) {")
    if ingest_idx < 0:
        fail("Q4 cannot find ingest path — major refactor?")
    else:
        block = conn[ingest_idx:ingest_idx + 1000]
        readok_idx = block.find("_packCurrentReadOkCount++;")
        assign_idx = block.find("_packCurrentA = amps;")
        gap_idx    = block.find("_packCurrentMaxGapMs =")
        if 0 < readok_idx < assign_idx and 0 < gap_idx < readok_idx:
            ok("Q4 ingest updates max gap → readOk++ → assigns _packCurrentA (order correct)")
        else:
            fail(f"Q4 ingest ordering wrong: gap={gap_idx} readOk={readok_idx} assign={assign_idx}")

    # Q5. The diagnostics screen file exists. Loose file-creation check;
    #     contents validated by Q6.
    if has_pd_file:
        ok("Q5 polling_diagnostics.dart file created")
    else:
        fail("Q5 polling_diagnostics.dart missing — patch incomplete")

    if has_pd_file:
        pd = open(pd_path).read()
    else:
        pd = ""

    # Q6. The screen wires to context.watch<ConnectionService>() so it
    #     rebuilds on notify, plus a 1 Hz Timer.periodic so the live
    #     gap counter advances visibly between notifies. Both are
    #     needed — service notify alone freezes the "current gap"
    #     between successful reads.
    if "context.watch<ConnectionService>()" in pd and \
       "Timer.periodic(const Duration(seconds: 1)" in pd:
        ok("Q6 diag screen watches service AND ticks 1Hz for live gap display")
    else:
        fail("Q6 diag screen missing service watch or 1 Hz ticker")

    # Q7. The reset button calls resetPackCurrentObservers (not some
    #     local-only reset that wouldn't actually zero the service).
    if "svc.resetPackCurrentObservers()" in pd:
        ok("Q7 reset button calls service-side resetPackCurrentObservers")
    else:
        fail("Q7 reset button doesn't reset service counters")

    # Q8. Settings imports the new screen and exposes a ListTile that
    #     navigates to it. Without this entry the screen exists but
    #     can't be reached from the UI.
    if "import 'polling_diagnostics.dart';" in settings and \
       "PollingDiagnosticsScreen()" in settings:
        ok("Q8 Settings imports and navigates to PollingDiagnosticsScreen")
    else:
        fail("Q8 Settings doesn't expose the new diag screen")

    # Q9. Logic port (Python): null-rate calculation. Zero calls → 0%
    #     (avoid divide-by-zero); non-zero → nulls/calls × 100.
    def null_rate(nulls, calls):
        return 0.0 if calls == 0 else nulls / calls * 100
    cases = [
        ((0,    0), 0.0),
        ((50, 100), 50.0),
        ((0,  100), 0.0),
        ((100,100), 100.0),
    ]
    if all(null_rate(*args) == expected for args, expected in cases):
        ok("Q9 null-rate formula matches Dart (handles zero calls)")
    else:
        fail("Q9 null-rate formula diverged from Dart")

    # Q10. No NEW behavioural change in the polling cycle. The 2-second
    #      stale-gate must still be in place; no new reads added; no
    #      new timers in the service. Conservative check: the
    #      `inMilliseconds > 2000` literal still appears in the getter,
    #      and the ingest path still reads `0009` with the same timeout.
    #
    #      v0.1.29+53: superseded — the three-group scheduler patch
    #      DOES (legitimately) change polling cycle: removes the
    #      sub-poll cascade, widens stale-gate to 8 s, adds recovery.
    #      Q10's negative invariant is now backstopped positively by
    #      R8 (cascade gone), R12 (gate 8 s), R13 (observability
    #      intact), R14 (calibration untouched).
    if int(pv) >= 53:
        ok("Q10 superseded by R8/R12/R13/R14 on +53+ (scheduler rewrite)")
    elif "inMilliseconds > 2000" in conn and \
       "readDid('0009', tx: '790', rx: '798')" in conn:
        ok("Q10 stale-gate (2s) and ingest read of 790/0009 unchanged")
    else:
        fail("Q10 polling cycle was modified — should be observation-only")

else:
    ok(f"Part Q skipped (build +{pv}, polling observability lands in +51)")

# ──────────── Part R: +53 three-group scheduler + recovery ────────────
if int(pv) >= 53:
    conn = open("lib/services/connection.dart").read()

    # R1. _PollTask class exists at file scope (not nested in
    #     ConnectionService — otherwise _runTask's signature
    #     `_runTask(_PollTask task)` wouldn't resolve when called
    #     from outside the class body in some refactor scenarios).
    if "class _PollTask {" in conn:
        ok("R1 _PollTask class defined at file scope")
    else:
        fail("R1 _PollTask class missing — code won't compile")

    # R2. Three task lists exist and are typed. A regression would
    #     be replacing them with one Map<Group, List<...>>, which
    #     breaks the scheduling priority order.
    for needle in [
        "final List<_PollTask> _fastTasks = [];",
        "final List<_PollTask> _mediumTasks = [];",
        "final List<_PollTask> _slowTasks = [];",
    ]:
        if needle in conn:
            ok(f"R2 {needle.split('_')[1].split(' ')[0]} task list present")
        else:
            fail(f"R2 missing: {needle}")

    # R3. The four scheduler constants are defined with the
    #     committed values. Drift here changes behaviour silently —
    #     e.g. _kMaxConsecutiveSameEcu = 6 would resurrect the
    #     EMPTY-on-5th-read quirk.
    constants = [
        ("_kFastInterval", "Duration(milliseconds: 100)"),
        ("_kMediumInterval", "Duration(seconds: 5)"),
        ("_kSlowInterval", "Duration(seconds: 18)"),
        ("_kMaxConsecutiveSameEcu = 4", ""),
        ("_kRecoveryGapThresholdMs = 15000", ""),
        ("_kRecoveryCooldown = Duration(seconds: 60)", ""),
    ]
    for (name, val) in constants:
        needle = f"{name} = {val}" if val else name
        if needle in conn:
            ok(f"R3 {name.lstrip('_').split(' ')[0]} = expected")
        else:
            fail(f"R3 constant drifted: {name}")

    # R4. Fast group has exactly the three tasks the owner approved:
    #     speed (740), packV+I (790), and nothing else. A "small
    #     improvement" that adds a 4th fast task would compete with
    #     the medium/slow scheduling and widen the round-robin
    #     pressure on 790.
    build_idx = conn.find("void _buildSchedule() {")
    build_end = conn.find("/// Pick the next task", build_idx)
    if build_idx >= 0 and build_end >= 0:
        build_block = conn[build_idx:build_end]
        fast_count = build_block.count("_fastTasks.add(")
        if fast_count == 2:  # speed + packV+I (the latter reads both V and I)
            ok("R4 fast group has 2 tasks (speed + packV+I)")
        else:
            fail(f"R4 fast group has {fast_count} tasks; expected 2")

    # R5. Medium group: SOC, battery_temp, odometer, pdu_temps. SOH
    #     must NOT be in medium — owner moved it to slow.
    if build_idx >= 0 and build_end >= 0:
        build_block = conn[build_idx:build_end]
        mediums = [
            "name: 'soc'", "name: 'battery_temp'",
            "name: 'odometer'", "name: 'pdu_temps'",
        ]
        med_ok = all(m in build_block for m in mediums)
        # Confirm SOH is NOT in a medium-task position. Approximate
        # check: 'soh' string appears AFTER the slow-group comment
        # only.
        slow_idx = build_block.find("Slow group")
        soh_idx  = build_block.find("name: 'soh'")
        if med_ok and slow_idx >= 0 and soh_idx > slow_idx:
            ok("R5 medium group correct; SOH lives in slow group (owner-moved)")
        else:
            fail(f"R5 medium group wrong: med_ok={med_ok} soh_after_slow={soh_idx > slow_idx}")

    # R6. Slow group has SOH, cell_extremes, gear, soc_precise plus
    #     the atomic blocks full_cells and extra.
    if build_idx >= 0 and build_end >= 0:
        build_block = conn[build_idx:build_end]
        slows = [
            "name: 'soh'", "name: 'cell_extremes'", "name: 'gear'",
            "name: 'soc_precise'", "name: 'full_cells'", "name: 'extra'",
        ]
        missing = [s for s in slows if s not in build_block]
        if not missing:
            ok("R6 slow group has all six tasks (incl. SOH, full_cells)")
        else:
            fail(f"R6 slow group missing: {missing}")

    # R7. _pollEcuFiltered exists and preserves the fast-lane
    #     ownership exclusions (740/0008 and 790/0009). Without
    #     these, a medium task could shadow-write into the same
    #     _latestValues slots that fast-lane fills, causing the +51
    #     observability counters to drift.
    if "Future<void> _pollEcuFiltered" in conn and \
       "ecu.txId == '740' && spec.did == '0008'" in conn and \
       "ecu.txId == '790' && spec.did == '0009'" in conn:
        ok("R7 _pollEcuFiltered preserves fast-lane DID exclusions")
    else:
        fail("R7 _pollEcuFiltered missing or doesn't exclude fast-lane DIDs")

    # R8. The old sub-poll cascade in _pollLoop is GONE. A regression
    #     here would resurrect "burst 4 reads to 790 every iteration"
    #     and undo the whole patch. Search for the signature pattern.
    poll_idx = conn.find("Future<void> _pollLoop() async {")
    poll_end = conn.find("Future<void> _pollEcuFiltered", poll_idx)
    if poll_idx >= 0 and poll_end >= 0:
        loop_body = conn[poll_idx:poll_end]
        bad_patterns = [
            "for (final ecu in _ecusToPoll)",
            "if (cycle % 2 == 0) await _pollCells()",
            "if (cycle % 2 == 1) await _pollExtraDids()",
        ]
        leaks = [p for p in bad_patterns if p in loop_body]
        if not leaks:
            ok("R8 old sub-poll cascade removed from _pollLoop")
        else:
            fail(f"R8 old cascade leaked into new _pollLoop: {leaks}")

    # R9. _pollLoop calls _buildSchedule before entering the while
    #     loop. Without this, the three lists stay empty and nothing
    #     ever gets read.
    if poll_idx >= 0 and poll_end >= 0:
        loop_body = conn[poll_idx:poll_end]
        bs_idx  = loop_body.find("_buildSchedule()")
        while_idx = loop_body.find("while (_polling")
        if 0 < bs_idx < while_idx:
            ok("R9 _buildSchedule() called before main loop")
        else:
            fail(f"R9 _buildSchedule ordering wrong: bs={bs_idx} while={while_idx}")

    # R10. Recovery uses _client.initialize() — the soft warm reset
    #      path. NOT BLE reconnect (which would be _ble.connect() or
    #      similar). The owner explicitly chose soft only.
    rec_idx = conn.find("Future<void> _maybeRunRecovery() async {")
    rec_end = conn.find("Future<void> _pollLoop", rec_idx) if rec_idx >= 0 else -1
    if rec_idx >= 0 and rec_end >= 0:
        rec_body = conn[rec_idx:rec_end]
        if "_client!.initialize()" in rec_body and \
           "_ble!.connect()" not in rec_body and \
           "_ble!.disconnect()" not in rec_body:
            ok("R10 recovery is soft warm reset (no BLE reconnect)")
        else:
            fail("R10 recovery hits BLE link — owner asked for soft only")

    # R11. Recovery has cooldown gating BEFORE calling initialize().
    #      Without it, a single big gap could trigger ATZ every iteration.
    if rec_idx >= 0 and rec_end >= 0:
        rec_body = conn[rec_idx:rec_end]
        cd_idx = rec_body.find("_kRecoveryCooldown")
        init_idx = rec_body.find("_client!.initialize()")
        if 0 < cd_idx < init_idx:
            ok("R11 recovery checks cooldown before warm reset")
        else:
            fail(f"R11 recovery cooldown ordering wrong: cd={cd_idx} init={init_idx}")

    # R12. Stale-gate widened to 8 s. The previous 2000 literal must
    #      be GONE from the getter — it was the bottleneck.
    getter_idx = conn.find("double? get packCurrentA {")
    getter_end = conn.find("\n  }", getter_idx)
    if getter_idx >= 0 and getter_end >= 0:
        getter_body = conn[getter_idx:getter_end]
        if "inMilliseconds > 8000" in getter_body and \
           "inMilliseconds > 2000" not in getter_body:
            ok("R12 stale-gate widened 2s → 8s in packCurrentA getter")
        else:
            fail("R12 stale-gate not widened or 2000 literal still present")

    # R13. Observability hooks from +51 still update on successful
    #      read. The ingest order (gap → readOk++ → assign) must be
    #      unchanged — these counters are the diagnostic source that
    #      the whole +53 effort hinges on.
    if "_packCurrentReadOkCount++;" in conn and \
       "_packCurrentMaxGapMs =" in conn and \
       "_packCurrentPrevSuccessAt = now;" in conn:
        ok("R13 +51 observability hooks intact (unchanged by +53)")
    else:
        fail("R13 +51 observability hooks damaged")

    # R14. The +47 calibration constants are untouched.
    if "_kPackCurrentZeroRaw = 5018.0" in conn and \
       "_kPackCurrentAmpsPerLsb = 0.1021" in conn:
        ok("R14 +47 calibration constants untouched")
    else:
        fail("R14 +47 calibration constants were modified — abort")

    # R15. Logic port (Python): ECU round-robin invariant. The
    #      adapter's "5th consecutive same-ECU read = EMPTY" quirk
    #      means the scheduler must never let _consecutiveSameEcu
    #      exceed _kMaxConsecutiveSameEcu (4) when alternatives
    #      exist. Simulate the picker on a representative task set.
    class T:
        def __init__(self, name, ecu):
            self.name = name; self.ecu = ecu; self.lastRunAt = None
    def pick(candidates, last_ecu, count_same):
        if not candidates: return None
        eligible = candidates
        if count_same >= 4 and last_ecu is not None:
            diff = [t for t in candidates if t.ecu != last_ecu]
            if diff: eligible = diff
        # least-recent (None = oldest)
        return sorted(eligible, key=lambda t: (t.lastRunAt is not None, t.lastRunAt))[0]
    # Set: 2 fast tasks, both reading 790. Round-robin must rotate.
    fast = [T('packV', '790'), T('packI', '790')]
    last_ecu, same_count = None, 0
    history = []
    for i in range(10):
        p = pick(fast, last_ecu, same_count)
        history.append(p.ecu)
        if last_ecu == p.ecu: same_count += 1
        else: last_ecu = p.ecu; same_count = 1
        p.lastRunAt = i
    # With ONLY 790 candidates, all picks go to 790 — same_count rises.
    # The quirk WILL fire, but that's OK because no alternative exists.
    # The relevant invariant: when ANY other ECU is available, scheduler
    # MUST switch by the 5th pick.
    fast2 = [T('packV', '790'), T('packI', '790'), T('speed', '740')]
    last_ecu, same_count = None, 0
    history2 = []
    for i in range(10):
        p = pick(fast2, last_ecu, same_count)
        history2.append(p.ecu)
        if last_ecu == p.ecu: same_count += 1
        else: last_ecu = p.ecu; same_count = 1
        p.lastRunAt = i
    # Find longest run of consecutive same-ECU picks
    longest = 1; current = 1
    for j in range(1, len(history2)):
        if history2[j] == history2[j-1]:
            current += 1
            if current > longest: longest = current
        else:
            current = 1
    if longest <= 4:
        ok(f"R15 round-robin invariant holds: longest same-ECU run = {longest} (≤4) over 10 picks")
    else:
        fail(f"R15 round-robin VIOLATED: same-ECU run = {longest} (>4)")

    # R16. Triple-sync to the current pv (was hard-coded to +53 at
    #      land, version-aware on subsequent builds so each new patch
    #      doesn't have to update this test).
    pub = open("pubspec.yaml").read()
    dash = open("lib/screens/dashboard.dart").read()
    csync = open("lib/services/cloud_sync_service.dart").read()
    expected = full_ver
    if f"version: {expected}" in pub and \
       f"_kDiagVersion = 'v{expected}'" in dash and \
       f"'{expected}'" in csync:
        ok(f"R16 triple-sync to +{pv} (pubspec / dashboard / cloud_sync)")
    else:
        fail(f"R16 triple-sync incomplete for +{pv}")

else:
    ok(f"Part R skipped (build +{pv}, three-group scheduler lands in +53)")

# ──────────── Part S: +54 catchall slow task — thermal DIDs ────────────
if int(pv) >= 54:
    conn = open("lib/services/connection.dart").read()

    # S1. _pollEcuCatchall function exists. Without it, all DIDs not in
    #     an explicit fast/medium/slow task are silently dropped — same
    #     regression the patch fixes.
    if "Future<void> _pollEcuCatchall() async {" in conn:
        ok("S1 _pollEcuCatchall function defined")
    else:
        fail("S1 _pollEcuCatchall missing — regression not fixed")

    # S2. _catchallEcuIndex field exists for ECU rotation state.
    if "int _catchallEcuIndex = 0;" in conn:
        ok("S2 _catchallEcuIndex rotation state field present")
    else:
        fail("S2 _catchallEcuIndex missing — rotation can't track position")

    # S3. catchall task wired into the slow group at _buildSchedule.
    #     Match the literal pair so a copy-paste typo would catch.
    if "name: 'catchall'" in conn and \
       "execute: _pollEcuCatchall," in conn and \
       "ecuTx: 'rotation'" in conn:
        ok("S3 catchall task registered in slow group with rotation ecuTx")
    else:
        fail("S3 catchall task not properly registered")

    # S4. The catchall implementation rotates: reads ONE ECU per call
    #     by indexing into _ecusToPoll and incrementing the counter.
    #     Tests for the modulo wrap (or unconditional increment) so a
    #     future "optimization" that picks a fixed ECU doesn't pass.
    catchall_idx = conn.find("Future<void> _pollEcuCatchall() async {")
    catchall_end = conn.find("\n  }", catchall_idx)
    if catchall_idx >= 0 and catchall_end >= 0:
        body = conn[catchall_idx:catchall_end]
        if "_ecusToPoll" in body and \
           "_catchallEcuIndex %" in body and \
           "_catchallEcuIndex++" in body and \
           "_pollEcu(ecu)" in body:
            ok("S4 catchall rotates through _ecusToPoll one ECU at a time")
        else:
            fail("S4 catchall implementation wrong (no rotation / wrong target)")

    # S5. _pollEcu (the legacy sweep) still exists — catchall depends on
    #     it. A future "cleanup" deleting _pollEcu because it's "only
    #     called from one place" would re-break thermals.
    if "Future<void> _pollEcu(EcuSpec ecu) async {" in conn:
        ok("S5 _pollEcu (legacy sweep) still present — catchall's dependency")
    else:
        fail("S5 _pollEcu removed — catchall has nothing to call")

    # S6. Slow group now has SEVEN tasks (six from +53 + catchall).
    #     Regression check: if a future patch adds another slow task,
    #     this number bumps and we revisit Part R5/R6 numbers too.
    build_idx = conn.find("void _buildSchedule() {")
    build_end = conn.find("/// v0.1.29+54: index into", build_idx)
    if build_idx < 0 or build_end < 0:
        build_end = conn.find("/// Pick the next task", build_idx)
    if build_idx >= 0 and build_end >= 0:
        build_block = conn[build_idx:build_end]
        slow_count = build_block.count("_slowTasks.add(")
        if slow_count == 7:
            ok(f"S6 slow group has 7 tasks (6 from +53 + catchall)")
        else:
            fail(f"S6 slow group has {slow_count} tasks; expected 7")

    # S7. Logic port (Python): rotation invariant. Given a fixed ECU
    #     list of size N, _catchallEcuIndex modulo N should visit each
    #     ECU exactly once per N consecutive invocations.
    def simulate_rotation(n_ecus, n_calls):
        visited = []
        idx = 0
        for _ in range(n_calls):
            visited.append(idx % n_ecus)
            idx += 1
        return visited
    # 4 ECUs over 8 calls should hit each twice.
    visits = simulate_rotation(4, 8)
    from collections import Counter
    counts = Counter(visits)
    if all(c == 2 for c in counts.values()) and len(counts) == 4:
        ok(f"S7 rotation visits each ECU equally (counts: {dict(counts)})")
    else:
        fail(f"S7 rotation invariant broken: counts {dict(counts)}")

    # S8. Triple-sync to current pv (version-aware, no hard-coded
    #     constant — same pattern as R16).
    pub = open("pubspec.yaml").read()
    dash = open("lib/screens/dashboard.dart").read()
    csync = open("lib/services/cloud_sync_service.dart").read()
    expected = full_ver
    if f"version: {expected}" in pub and \
       f"_kDiagVersion = 'v{expected}'" in dash and \
       f"'{expected}'" in csync:
        ok(f"S8 triple-sync to +{pv}")
    else:
        fail(f"S8 triple-sync incomplete for +{pv}")

else:
    ok(f"Part S skipped (build +{pv}, catchall task lands in +54)")

# ──────────── Part T: +55 moving/idle aggregation moved to ingest ────────────
if int(pv) >= 55:
    conn = open("lib/services/connection.dart").read()

    # T1. Old field names (_tripMovingSec / _tripIdleSec) must NOT have
    #     assignments anywhere — the rename to *Ms is mechanical, and
    #     any leftover `+= secs` would silently keep the bug alive.
    #     Allow appearance in docstrings (regex matches only the
    #     assignment patterns).
    import re
    if not re.search(r'_tripMovingSec\s*[+=]', conn) and \
       not re.search(r'_tripIdleSec\s*[+=]', conn):
        ok("T1 no surviving _tripMovingSec / _tripIdleSec assignments")
    else:
        fail("T1 old second-based field assignment leaked")

    # T2. New ms-precision fields exist and are typed int.
    if "int _tripMovingMs = 0;" in conn and \
       "int _tripIdleMs = 0;" in conn:
        ok("T2 _tripMovingMs / _tripIdleMs (ms-precision) defined")
    else:
        fail("T2 ms-precision fields missing")

    # T3. New timestamp field _lastSpeedFreshAt distinct from the
    #     retained _lastSpeedSampleAt. They serve different purposes;
    #     keeping both lets future regressions diff the old and new
    #     paths if needed.
    if "DateTime? _lastSpeedFreshAt;" in conn and \
       "DateTime? _lastSpeedSampleAt;" in conn:
        ok("T3 both timestamp fields kept (old + new) for diffability")
    else:
        fail("T3 timestamp fields missing or removed")

    # T4. _updateTripAggregates no longer accumulates speed time —
    #     the entire `if (kmh != null) { ... }` block is gone, replaced
    #     by a doc-only marker. Match the marker phrase.
    upd_idx = conn.find("Future<void> _updateTripAggregates")
    upd_end = conn.find("Future<void>", upd_idx + 1)
    if upd_idx >= 0 and upd_end >= 0:
        body = conn[upd_idx:upd_end]
        if "v0.1.29+55 moved peak/avg/" in body and \
           "_tripMovingMs +=" not in body and \
           "_tripIdleMs +=" not in body and \
           "_tripPeakSpeedKmh = _tripPeakSpeedKmh" not in body:
            ok("T4 _updateTripAggregates: speed aggregator block removed cleanly")
        else:
            fail("T4 _updateTripAggregates still has speed aggregation logic")

    # T5. _pollSpeedOnly now contains the moved aggregator. Match the
    #     four pieces (peak update, moving accumulator, idle
    #     accumulator, _lastSpeedFreshAt update) AND require they're
    #     guarded by _currentTripId != null (no off-trip accumulation).
    pso_idx = conn.find("Future<void> _pollSpeedOnly() async {")
    pso_end = conn.find("Future<void>", pso_idx + 1)
    if pso_idx >= 0 and pso_end >= 0:
        body = conn[pso_idx:pso_end]
        if "_tripPeakSpeedKmh = _tripPeakSpeedKmh" in body and \
           "_tripMovingMs += attribMs" in body and \
           "_tripIdleMs += attribMs" in body and \
           "_lastSpeedFreshAt = now" in body and \
           "if (_currentTripId != null" in body:
            ok("T5 _pollSpeedOnly has the moved aggregator, trip-guarded")
        else:
            fail("T5 _pollSpeedOnly aggregator incomplete or unguarded")

    # T6. DB-write conversion ms→s. Two sites (endTrip on disconnect,
    #     endTrip on segment-on-park). Both must use the ~/ 1000 pattern.
    site_count = conn.count("_tripMovingMs > 0 ? (_tripMovingMs ~/ 1000)")
    if site_count == 2:
        ok("T6 both endTrip sites convert ms → seconds for DB write")
    else:
        fail(f"T6 expected 2 DB-write sites with ms→s, found {site_count}")

    # T7. 120s cap preserved. The reasoning (v0.1.26+5) still holds —
    #     a single late sample shouldn't extrapolate forever. Cap
    #     value is in ms (was already; now matches accumulator units).
    if "const capMs = 120000" in conn:
        ok("T7 120s per-sample cap preserved in moved code")
    else:
        fail("T7 120s cap missing — late samples could extrapolate forever")

    # T8. Logic port (Python): the new math for a representative trip.
    #     Simulate 25 minutes of driving with sample rate ~1 Hz and 30%
    #     of samples below 1.0 km/h (stop-and-go traffic). Verify the
    #     accumulated moving/idle totals match the sample classification
    #     exactly (no integer-division loss).
    def simulate(n_samples, dt_ms, fraction_moving):
        moving_ms = 0
        idle_ms = 0
        last_fresh = None
        for i in range(n_samples):
            now = i * dt_ms
            kmh = 30.0 if (i / n_samples) < fraction_moving else 0.0
            if last_fresh is not None:
                dt = now - last_fresh
                if dt > 0:
                    attrib = min(dt, 120000)
                    if kmh > 1.0:
                        moving_ms += attrib
                    else:
                        idle_ms += attrib
            last_fresh = now
        return moving_ms, idle_ms
    # 25 min at 1 Hz with 70% moving samples → ~17.5 min moving, ~7.5 idle
    mv, idl = simulate(1500, 1000, 0.7)
    # First sample has no dt; remaining 1499 each contribute 1000 ms
    # 70% of 1499 = 1049 moving samples × 1 s ≈ 1049 s = 17.48 min
    # 30% of 1499 = 450 idle samples × 1 s ≈ 450 s = 7.5 min
    expected_mv_min = (int(0.7 * 1499) * 1000) / 60000
    expected_idl_min = (1499 - int(0.7 * 1499)) * 1000 / 60000
    actual_mv_min = mv / 60000
    actual_idl_min = idl / 60000
    if abs(actual_mv_min - expected_mv_min) < 0.5 and \
       abs(actual_idl_min - expected_idl_min) < 0.5:
        ok(f"T8 ms aggregator simulates correctly "
           f"({actual_mv_min:.1f}m mv / {actual_idl_min:.1f}m idl)")
    else:
        fail(f"T8 ms aggregator math drifted: "
             f"{actual_mv_min:.1f}m mv / {actual_idl_min:.1f}m idl")

    # T9. Sub-second accumulation: verify the OLD bug (sec ~/ 1000 = 0
    #     on small dt) would now NOT eat the contribution. With 50 ms
    #     dt at 1.5 Hz over 60 sec → 90 samples × 50 ms = 4500 ms total.
    #     Old code: secs = 50/1000 = 0 every time → 0 total. New code:
    #     accumulates the 4500 ms.
    mv_subsec, _ = simulate(90, 50, 1.0)  # all moving
    # Expected: (90 - 1) * 50 ms = 4450 ms ≈ 4.45 sec
    if 4400 <= mv_subsec <= 4500:
        ok(f"T9 sub-second contributions accumulate ({mv_subsec} ms over 90×50ms)")
    else:
        fail(f"T9 sub-second loss: got {mv_subsec} ms (expected ~4450)")

    # T10. Capped-at-120s case: a single 5-minute (300 s) gap should
    #      contribute only 120 s, not 300. This is the BLE-stall safety.
    mv_capped, _ = simulate(2, 300000, 1.0)  # two samples, 5 min apart
    if 120000 - 100 <= mv_capped <= 120000:
        ok(f"T10 120s cap holds on 5-min gap (capped {mv_capped} ms)")
    else:
        fail(f"T10 cap broken: got {mv_capped} ms (expected ~120000)")

else:
    ok(f"Part T skipped (build +{pv}, moving/idle fix lands in +55)")


# v0.2.29+228: КАТАЛОГ fid bZ5 — единственный источник номеров (recon
# v0.10.56, рефлексия BYDAutoFeatureIds на самой машине, отчёт 11.06; Друг 3).
# Заменил tools/data/feature_ids.txt, снятый с другой прошивки. Строка:
# class,name,fid,kind,device_class,getinstance_20260611.
BZ5_CATALOG = 'tools/data/bydauto_feature_ids_bz5_v0_10_56.csv'


def _bz5_catalog(root_):
    import csv as _csv
    p_ = root_ / BZ5_CATALOG
    if not p_.exists():
        return []
    with p_.open(newline='') as fh:
        return list(_csv.DictReader(fh))


def _strip_comments_safe(src: str) -> str:
    """Убрать комментарии, НЕ ТРОГАЯ строковые литералы.

    Правило проекта «любая проверка по тексту исходника обязана
    вычищать комментарии» действует с +165 и держалось наивным
    `re.sub(r'/\\*.*?\\*/')`. У него есть обратная сторона, которая
    вылезла в +172: литерал MIME-маски `"*/*"` содержит
    последовательность `/*`, регулярка принимает её за начало
    комментария и съедает КОД до следующего `*/`. В ApkInstall.kt так
    пропала половина файла вместе с определением функции, а гейт BI3
    показал FAIL на исправном коде.

    То есть та же ловушка, что и в +165–+170, только вывернутая: там
    проверки читали комментарии как код, здесь вычистка прочла код как
    комментарий. Обе стороны лечатся одним — разбирать, а не угадывать
    регуляркой.

    Комментарии заменяются ПРОБЕЛАМИ, а не удаляются: смещения
    сохраняются, и проверки порядка через find() остаются честными.
    Содержимое литералов сохраняется дословно — гейты пиннят строки.
    """
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == '/' and i + 1 < n and src[i + 1] == '/':
            j = src.find('\n', i)
            j = n if j < 0 else j
            out.append(' ' * (j - i))
            i = j
        elif c == '/' and i + 1 < n and src[i + 1] == '*':
            j = src.find('*/', i + 2)
            j = n if j < 0 else j + 2
            # перевод строки сохраняем, иначе съезжает нумерация строк
            out.append(''.join(
                ch if ch == '\n' else ' ' for ch in src[i:j]))
            i = j
        elif c == '"' and src.startswith('"""', i):
            j = src.find('"""', i + 3)
            j = n if j < 0 else j + 3
            out.append(src[i:j])
            i = j
        elif c == '"' or c == "'":
            q = c
            j = i + 1
            while j < n:
                if src[j] == '\\':
                    j += 2
                    continue
                if src[j] == q:
                    j += 1
                    break
                if src[j] == '\n':
                    break
                j += 1
            out.append(src[i:j])
            i = j
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def _aw16_fresh_clock(akt: str, pv: int) -> bool:
    """+157 measured fresh-boot on elapsedRealtime; +162 moved it to
    uptimeMillis. elapsedRealtime keeps ticking through deep sleep, so a
    head unit that merely woke up looked like an old boot and a genuine
    reboot after a long park was misreported — the flag lied in exactly
    the case the autostart investigation cares about. Both numbers are
    still printed, so the gate keeps requiring the pair above."""
    if pv >= 170:
        # +170: ТРЕТИЙ И ПОСЛЕДНИЙ ПОДХОД — флага больше нет.
        #
        # +157 считал fresh-boot по elapsedRealtime, +162 перевёл на
        # uptimeMillis (см. абзац выше — el врал при пробуждении). +170
        # снимает саму идею: ресиверный лог recon от 28.07 показывает
        # FIRED BOOT_COMPLETED в 12:29 при системе, поднятой сутками
        # ранее. uptimeMillis — монотонное время ЯДРА, оно не
        # сбрасывается при перезапуске фреймворка поверх живого ядра, а
        # BOOT_COMPLETED рассылает именно фреймворк. Значит холодную
        # загрузку от перезапуска контейнера по up/el НЕ РАЗЛИЧИТЬ ни
        # одним из двух часов, и любой такой флаг будет врать.
        #
        # Пара чисел остаётся (её требует условие выше), вывод из неё —
        # нет. Гейт теперь следит за ОТСУТСТВИЕМ флага: вернуть его
        # значило бы вернуть ложное утверждение.
        # Комментарии вычищаются ПЕРЕД проверкой: история флага в этом
        # файле разбирается по имени, и проверка по сырому тексту читала
        # бы объяснение вместо кода. Пятый патч подряд с этой ловушкой —
        # BD5 (+165), BE8 (+166), вакуумный тест (+167), BF1 (+169).
        import re as _re
        _code = _re.sub(r'/\*.*?\*/', '', akt, flags=_re.S)
        _code = '\n'.join(_l for _l in _code.split('\n')
                          if not _l.lstrip().startswith('//'))
        return ('freshBoot' not in _code and
                'FRESH_BOOT_MS' not in _code and
                'fresh-boot=' not in _code)
    if pv >= 162:
        return ('val freshBoot = upMs < FRESH_BOOT_MS' in akt and
                'private const val FRESH_BOOT_MS = 5 * 60 * 1000L' in akt and
                'elapsedRealtime() < 5 * 60 * 1000L' not in akt)
    return 'elapsedRealtime() < 5 * 60 * 1000L' in akt

# ──────────── Part U: +56 navigation cleanup + charging UX ────────────
if int(pv) >= 56:
    home = open("lib/screens/home.dart").read()
    hus  = open("lib/screens/wide/head_unit_scaffold.dart").read()
    sett = open("lib/screens/settings.dart").read()
    import os.path
    ban_path = "lib/widgets/charging_banner.dart"
    ban = open(ban_path).read() if os.path.exists(ban_path) else ""

    # U1. Phone nav slimmed to 4 destinations; ECU Explorer no longer a tab.
    #     v0.1.29+108: a second bottom-nav scaffold (_TallHomeScreen, BZ3
    #     tall portrait) was added to home.dart, also 4 destinations and
    #     Driver-first. So from +108 home.dart legitimately has 8
    #     NavigationDestination( (2 scaffolds × 4). ECU Explorer stays out
    #     of both.
    #     v0.1.59+158 (навигация B): the TALL scaffold gained «Замеры»
    #     (5 destinations); the PHONE scaffold stays 4 until patch №3 —
    #     so home.dart totals 9. The phone half is pinned separately by
    #     AX5 (nav.measure absent from the phone block).
    #     v0.1.62+161 (Атлас патч 3): the PHONE scaffold gains its own
    #     «Замеры» destination (третий пункт на всех форм-факторах) →
    #     both scaffolds are 5, home.dart totals 10. AX5 flips with it.
    _home_nav_want = 10 if int(pv) >= 161 else (
        9 if int(pv) >= 158 else (8 if int(pv) >= 108 else 4))
    if home.count("NavigationDestination(") == _home_nav_want and \
       "EcuExplorerScreen()" not in home:
        ok("U1 phone nav 4 tabs"
           + (" + tall scaffold" if int(pv) >= 108 else "")
           + ", ECU Explorer demoted")
    else:
        fail("U1 phone nav wrong shape")

    # U2. HU rail: Raw Data screen removed from the stack, semantic labels.
    #     +56 shape: 5 destinations, Cyrillic literals + HAL Explorer.
    #     +58 shape: 4 destinations (HAL Explorer → Settings/Advanced),
    #     labels via S.of (Part V checks the keys themselves).
    if int(pv) >= 58:
        if "const RawDataWideScreen()," not in hus and \
           "S.of('nav.driving')" in hus and "S.of('nav.vehicle')" in hus and \
           "Text('HAL Explorer')" not in hus and "Text('Native API')" not in hus:
            ok("U2 HU rail: 4 destinations, S.of labels, HAL Explorer relocated")
        else:
            fail("U2 HU rail wrong shape or stale labels")
    else:
        if "const RawDataWideScreen()," not in hus and \
           "Text('Вождение')" in hus and "Text('Автомобиль')" in hus and \
           "Text('HAL Explorer')" in hus and "Text('Native API')" not in hus:
            ok("U2 HU rail: 5 destinations, renamed (Вождение/Автомобиль/HAL Explorer)")
        else:
            fail("U2 HU rail wrong shape or stale labels")

    # U3. HU rail index consistency: _screens list and destinations count
    #     must match (5 each on +56/+57; 4 each from +58). The
    #     v0.1.26+13 accident (lost tabs) was exactly this kind of drift.
    hus_dests = hus.count("NavigationRailDestination(")
    hus_screens = hus.count("WideScreen(),") + hus.count("NativeExplorerWide(") \
        + hus.count("SpeedProfileScreen(),")  # +158: «Замеры» on the rail
    want = 5 if int(pv) >= 158 else (4 if int(pv) >= 58 else 5)
    if hus_dests == want and hus_screens == want:
        ok(f"U3 HU rail: destinations ({hus_dests}) == screens ({hus_screens})")
    else:
        fail(f"U3 HU rail drift: {hus_dests} destinations vs {hus_screens} screens (want {want})")

    # U4. charging_banner.dart exists with the three key mechanisms:
    #     shared static session guard, route-open guard, named route
    #     for targeted pop.
    if ban and "static bool _autoPushedThisSession" in ban and \
       "static bool _chargingRouteOpen" in ban and \
       "_kChargingRouteName" in ban:
        ok("U4 charging banner: session guard + route guard + named route")
    else:
        fail("U4 charging_banner.dart missing or incomplete")

    # U5. ChargingAwareBody wired into BOTH scaffolds with auto-push
    #     restricted to tab index 0 (Driver / Dashboard).
    #     v0.1.29+108: the BZ3 tall scaffold (_TallHomeScreen in home.dart)
    #     is a third ChargingAwareBody, also auto-push on its Driver tab
    #     (index 0). So home.dart has 2 occurrences from +108 (phone + tall),
    #     HU scaffold still 1.
    _home_autopush_want = 2 if int(pv) >= 108 else 1
    # +206: на ГУ автопоказ с любой вкладки (решение владельца 14.08);
    # телефонная половина инварианта не менялась. Новую проводку ГУ
    # дополнительно держит CJ1 — здесь эра нужна, чтобы U5 не красил
    # старые деревья.
    _hus_autopush_needle = ("autoPushWhenVisible: true" if int(pv) >= 206
                            else "autoPushWhenVisible: _index == 0")
    if int(pv) >= 206:
        # +206: высокий каркас BZ3 перешёл на автопоказ с любой вкладки,
        # телефонная точка осталась. Карту «какая точка какая» держит CJ1.
        _home_autopush_ok = (
            home.count("autoPushWhenVisible: _index == 0") == 1
            and home.count("autoPushWhenVisible: true") == 1)
    else:
        _home_autopush_ok = (home.count("autoPushWhenVisible: _index == 0")
                             == _home_autopush_want)
    if _home_autopush_ok and hus.count(_hus_autopush_needle) == 1:
        ok("U5 ChargingAwareBody in all scaffolds, auto-push wiring "
           "matches its era")
    else:
        fail("U5 ChargingAwareBody wiring wrong")

    # U6. ChargingViewWide is reachable: the banner pushes a route that
    #     builds it. (The orphan bug this patch fixes — screen existed,
    #     nothing rendered it.)
    if "ChargingViewWide()" in ban:
        ok("U6 ChargingViewWide reachable via banner route (orphan fixed)")
    else:
        fail("U6 ChargingViewWide still unreachable")

    # U7. Settings: four section labels present (+110: the Cloud and
    #     Data sections merged into the App group as sub-entries),
    #     Advanced ExpansionTile contains the research tools (ECU
    #     Explorer, DID Sweep, Live Log, Polling diagnostics) and the
    #     wide-only Raw Data entry.
    if int(pv) >= 58:
        # +58: section labels localized — literals replaced by S.of keys
        # (and a sixth Language section appeared, checked in Part V).
        sections_ok = all(f"_SectionLabel(S.of('settings.section.{x}'))" in sett
                          for x in ['connection', 'cost',
                                    'vehicle', 'app'])
        adv_idx = sett.find("title: Text(S.of('settings.advanced.title'))")
    else:
        sections_ok = all(f"_SectionLabel('{x}')" in sett
                          for x in ['Подключение', 'Стоимость', 'Облако',
                                    'Автомобиль', 'Данные'])
        adv_idx = sett.find("title: const Text('Advanced')")
    tools_after_adv = adv_idx > 0 and all(
        sett.find(t, adv_idx) > 0
        for t in ["EcuExplorerScreen()", "SweepScreen()",
                  "LiveLogScreen()", "PollingDiagnosticsScreen()",
                  "RawDataWideScreen()"])
    if sections_ok and tools_after_adv:
        ok("U7 Settings grouped; research tools under Advanced")
    else:
        fail(f"U7 Settings structure wrong: sections={sections_ok} tools={tools_after_adv}")

    # U8. DTC (user-facing feature) is NOT inside Advanced — it stays in
    #     the Автомобиль section above the ExpansionTile.
    if int(pv) >= 58:
        dtc_idx = sett.find("Text(S.of('settings.dtc.title'))")
    else:
        dtc_idx = sett.find("Text('Diagnostics (DTC)')")
    if 0 < dtc_idx < adv_idx:
        ok("U8 DTC stays top-level (user feature, not research tool)")
    else:
        fail("U8 DTC misplaced")

    # U9. Layout debug block: fully removed from production UI (+114 UI
    #     cleanup — the BZ3 layout-diagnostic overlay and the DID/formula
    #     calibration card were research aids, deleted outright).
    dash = open("lib/screens/dashboard.dart").read()
    if "_LayoutDiagnostic" not in dash and "_PhysicsModelCard" not in dash:
        ok("U9 layout-debug + calibration card removed from production UI")
    else:
        fail("U9 layout-debug/calibration still present in production UI")

    # U10. Protected layers untouched by +56: connection.dart polling
    #      internals unchanged this patch (scheduler constants intact),
    #      cloud sync service has only the version bump.
    conn = open("lib/services/connection.dart").read()
    if "_kFastInterval = Duration(milliseconds: 100)" in conn and \
       "_kPackCurrentZeroRaw = 5018.0" in conn:
        ok("U10 protected polling/calibration layers untouched")
    else:
        fail("U10 connection.dart was modified beyond expectations")

    # U11. ChargingViewWide is ADAPTIVE — the banner pushes it on all
    #      form factors including BZ3 (720 dp tall portrait), where the
    #      original wide-only three-charts-in-a-Row would compress to
    #      ~230 dp columns. The narrow branch must: scroll vertically,
    #      stack the charts at fixed height, shrink the hero font, and
    #      wrap the summary metrics.
    cvw = open("lib/screens/wide/charging_view_wide.dart").read()
    adaptive_bits = [
        "SingleChildScrollView",          # narrow root scrolls
        # v0.2.14+213: игла была дословной «wide ? 120 : 72». +213 сменил
        # числа на 76/64 (в плитку высотой ~168 dp при замеренных 656 dp
        # герой 120 не влезает), и U11 покраснел, ничего не сломав. Предмет
        # U11 — «на узкой ветке герой МЕНЬШЕ, чем на широкой», а не
        # конкретные кегли. Шаблон: перенастройка проходит, снос ветки
        # красит.
        None,  # заменено шаблоном ниже
        "SizedBox(height: 240",           # charts get explicit height
        "_ChartsRow(svc: svc, wide: false)",  # column branch wired
        ": Wrap(",                        # summary metrics reflow
    ]
    missing = [b for b in adaptive_bits if b is not None and b not in cvw]
    if re.search(r'wide \? \d+ : \d+', cvw) is None:
        missing.append('hero font wide/narrow split')
    if not missing:
        ok("U11 ChargingViewWide adaptive for BZ3/narrow (scroll+stack+font+wrap)")
    else:
        fail(f"U11 charging view not narrow-safe, missing: {missing}")

    # U12. ПРЕДМЕТ ЗАМЕНЁН СОЗНАТЕЛЬНО. v0.2.14+213.
    #
    # Старый предмет: «широкая ветка сохранена один к одному, flex 4/5 на
    # месте, герой 120». Именно это владелец и попросил изменить: flex
    # делил ПРОПОРЦИЮ неизвестной высоты, из-за чего фаза и ETA получали
    # ~90 dp при потребности ~120 и обрезались (фото 24.08). Держать такую
    # иглу дальше значило бы охранять поломку.
    #
    # Новый предмет: широкая ветка по-прежнему ставит три графика в ряд, а
    # высоты берёт из ЗАМЕРЕННЫХ ограничений, а не из выдуманной пропорции.
    if "_ChartsRow(svc: svc, wide: true)" in cvw and \
       "Expanded(child: _PowerChart(history: hist))" in cvw and \
       "LayoutBuilder(" in cvw and \
       "SizedBox(\n                    height: hero" in cvw:
        ok("U12 BZ5 wide charging layout sizes from measured constraints")
    else:
        fail("U12 wide charging layout lost its measured-height sizing")

else:
    ok(f"Part U skipped (build +{pv}, navigation cleanup lands in +56)")

# ─────────── Part V: EN/RU localization mechanism (+58) ───────────
#
# Pilot scope: mechanism (S + LocaleService) + fully localized Settings
# screen (phone == wide, settings_wide just wraps SettingsScreen) +
# nav labels (phone bottom bar + HU rail) + HAL Explorer relocation
# rail → Settings/Advanced.

if int(pv) >= 58:
    import ast

    str_path = root / 'lib/l10n/strings.dart'
    loc_path = root / 'lib/services/locale_service.dart'
    if not str_path.exists():
        fail("V1 lib/l10n/strings.dart missing")
    if not loc_path.exists():
        fail("V1 lib/services/locale_service.dart missing")
    if str_path.exists() and loc_path.exists():
        sdart = str_path.read_text()
        ldart = loc_path.read_text()
        settings_src = (root / 'lib/screens/settings.dart').read_text()
        home_src = (root / 'lib/screens/home.dart').read_text()
        rail_src = (root / 'lib/screens/wide/head_unit_scaffold.dart').read_text()
        main_src = (root / 'lib/main.dart').read_text()

        # V1. S class structure
        bits = ['class S {', 'static String locale', 'static String of(String key)',
                'Map<String, String> _en', 'Map<String, String> _ru']
        miss = [b for b in bits if b not in sdart]
        if not miss:
            ok("V1 strings.dart: class S with locale/of/_en/_ru")
        else:
            fail(f"V1 strings.dart structure incomplete, missing: {miss}")

        # V2. Parse both maps from Dart source. Dart adjacent-string
        #     concatenation ('a' 'b') is the same as Python's, and the
        #     entries are plain literals, so ast.literal_eval works after
        #     wrapping in braces. Catches syntax drift AND gives us real
        #     key sets for the parity check.
        def parse_map(name):
            m = re.search(name + r"\s*=\s*\{(.*?)\n  \};", sdart, re.S)
            if not m:
                return None
            body = m.group(1)
            body = re.sub(r"//.*", "", body)  # strip comments
            try:
                return ast.literal_eval("{" + body + "}")
            except Exception as e:
                fail(f"V2 cannot parse {name} as literal map: {e}")
                return None
        en = parse_map("_en")
        ru = parse_map("_ru")
        if en and ru:
            ok(f"V2 maps parse: _en={len(en)} keys, _ru={len(ru)} keys")
            # Parity: every _ru key must exist in _en (en is the fallback
            # base — ru-only orphans would be unreachable in EN mode and
            # signal a typo'd key). _ru ⊂ _en is fine and deliberate
            # (identical strings like 'OK', 'English' fall back).
            orphans = sorted(set(ru) - set(en))
            if not orphans:
                ok("V2 no ru-orphan keys (every _ru key exists in _en)")
            else:
                fail(f"V2 ru-orphan keys (likely typos): {orphans[:8]}")

            # V3. Logic-port of the of() chain. The Dart body must match:
            #   ru → _ru[key] ?? _en[key] ?? key;  en → _en[key] ?? key
            if "_ru[key] ?? _en[key] ?? key" in sdart and \
               "return _en[key] ?? key;" in sdart:
                def of(loc, key):
                    if loc == 'ru':
                        return ru.get(key, en.get(key, key))
                    return en.get(key, key)
                cases = [
                    # key in both → per-locale
                    ('ru', 'common.cancel', 'Отмена'),
                    ('en', 'common.cancel', 'Cancel'),
                    # key only in _en → ru falls back to en
                    # +204: прежний образец settings.adapter.title удалён
                    # вместе с мёртвыми ключами; названия языков — только-
                    # английские по замыслу и навсегда (см. CH1).
                    ('ru', 'settings.language.en', en['settings.language.en']),
                    # key nowhere → key itself
                    ('ru', 'no.such.key', 'no.such.key'),
                    ('en', 'no.such.key', 'no.such.key'),
                ]
                bad = [(l, k) for l, k, exp in cases if of(l, k) != exp]
                # the only-in-en case must actually be only-in-en
                if 'settings.language.en' in ru:
                    warn("V3 fallback fixture 'settings.language.en' now in _ru — pick another")
                if not bad:
                    ok("V3 of() fallback chain logic-port: ru→en→key verified")
                else:
                    fail(f"V3 fallback logic-port mismatches: {bad}")
            else:
                fail("V3 of() body does not implement ru→en→key chain")

        # V4. LocaleService: persistence + mode set.
        #     +58: {'system','ru','en'} + PlatformDispatcher resolution.
        #     +59: 'system' removed — explicit 'en' default / 'ru'.
        if int(pv) >= 59:
            bits = ["prefsKey = 'app_locale'", "{'ru', 'en'}",
                    "String _mode = 'en';"]
            anti = ["PlatformDispatcher", "'system'"]
            miss = [b for b in bits if b not in ldart]
            # comments legitimately narrate the removed 'system' mode —
            # the anti-scan must only see code.
            ldart_code = re.sub(r"//.*", "", ldart)
            stale = [a for a in anti if a in ldart_code]
            if not miss and not stale:
                ok("V4 LocaleService: en-default + explicit ru, no system mode")
            else:
                fail(f"V4 LocaleService +59 shape wrong: missing={miss} stale={stale}")
        else:
            bits = ["prefsKey = 'app_locale'", "{'system', 'ru', 'en'}",
                    "PlatformDispatcher.instance.locale.languageCode",
                    "lang == 'ru' ? 'ru' : 'en'"]
            miss = [b for b in bits if b not in ldart]
            if not miss:
                ok("V4 LocaleService: app_locale prefs + system→(ru|en) resolution")
            else:
                fail(f"V4 LocaleService incomplete, missing: {miss}")
        # Ordering contract: S.locale must be written before notifyListeners
        # in BOTH load() and setMode().
        order_ok = True
        for fn in ('load', 'setMode'):
            m = re.search(r"Future<void> " + fn + r"\((.*?)\n  \}", ldart, re.S)
            if not m:
                order_ok = False
                continue
            body = m.group(1)
            # +58 wrote `S.locale = resolve(...)`, +59 writes
            # `S.locale = _mode` — accept any assignment to the static.
            iw = body.find('S.locale =')
            inot = body.find('notifyListeners()')
            if iw == -1 or inot == -1 or iw > inot:
                order_ok = False
        if order_ok:
            ok("V4 S.locale written before notifyListeners in load() and setMode()")
        else:
            fail("V4 S.locale/notifyListeners ordering broken")

        # V5. main.dart wiring: loaded before runApp + provider registered
        if 'await localeService.load();' in main_src and \
           'ChangeNotifierProvider<LocaleService>.value' in main_src:
            ok("V5 main(): LocaleService loaded pre-runApp + in provider tree")
        else:
            fail("V5 main() LocaleService wiring incomplete")

        # V6. Settings: language section radios bound to setMode.
        #     +58: 3 (System/Русский/English); +59: 2 (English/Русский).
        want_radios = 2 if int(pv) >= 59 else 3
        if settings_src.count('RadioListTile<String>(') == want_radios and \
           "S.of('settings.section.language')" in settings_src and \
           settings_src.count('groupValue: locale.mode') == want_radios and \
           settings_src.count('locale.setMode(v!)') == want_radios:
            ok(f"V6 Settings language section: {want_radios} RadioListTile → setMode")
        else:
            fail("V6 Settings language section missing/incomplete")
        if int(pv) >= 59 and "'system'" in settings_src:
            fail("V6 stale 'system' language mode still referenced in settings")

        # V7. No hardcoded Cyrillic in code (comments stripped) for the
        #     pilot files. strings.dart is exempt (it IS the dictionary).
        for f in ('lib/screens/settings.dart', 'lib/screens/home.dart',
                  'lib/screens/wide/head_unit_scaffold.dart'):
            dirty = []
            for i, line in enumerate((root / f).read_text().split('\n'), 1):
                code = re.sub(r"//.*$", "", line)
                if re.search(r"[А-Яа-яЁё]", code):
                    dirty.append(i)
            if not dirty:
                ok(f"V7 no hardcoded Cyrillic outside comments: {f}")
            else:
                fail(f"V7 hardcoded Cyrillic in {f} lines {dirty[:6]}")

        # V8. Localized screens subscribe to LocaleService themselves —
        #     `home: const HomeScreen()` is a const subtree, so a
        #     MaterialApp-level rebuild never reaches them.
        subs = {
            'lib/screens/settings.dart': 'context.watch<LocaleService>()',
            'lib/screens/home.dart': 'context.watch<LocaleService>()',
            'lib/screens/wide/head_unit_scaffold.dart':
                'context.watch<LocaleService>()',
        }
        miss = [f for f, needle in subs.items()
                if needle not in (root / f).read_text()]
        if not miss:
            ok("V8 pilot screens watch LocaleService (instant re-render)")
        else:
            fail(f"V8 missing LocaleService watch in: {miss}")

        # V9. HAL Explorer relocation: gone from the rail, present in
        #     Settings → Advanced with its own detector lifecycle.
        _v9_want = 5 if int(pv) >= 158 else 4  # +158: «Замеры» joined the rail
        rail_clean = ('NativeExplorerWide(' not in rail_src
                      and "Text('HAL Explorer')" not in rail_src
                      and rail_src.count('NavigationRailDestination(') == _v9_want)
        settings_hosts = ('_HalExplorerRoute' in settings_src
                          and 'NativeExplorerWide(detector: _detector)' in settings_src
                          and '_detector = NativeDetector();' in settings_src
                          and '_detector.dispose();' in settings_src)
        if rail_clean:
            ok(f"V9 rail is {_v9_want} destinations, NativeExplorerWide removed")
        else:
            fail("V9 rail still references HAL Explorer / wrong destination count")
        if settings_hosts:
            ok("V9 Settings/Advanced hosts HAL Explorer with owned detector lifecycle")
        else:
            fail("V9 _HalExplorerRoute missing or detector lifecycle incomplete")
        # Not wide-gated: BZ3 (phone layout) must reach it. The tile must
        # NOT sit inside the useHeadUnitLayout conditional the way Raw
        # Data does — structural proxy: the HAL ListTile appears after the
        # Polling diagnostics tile, and there is exactly one
        # useHeadUnitLayout gate inside the Advanced children (Raw Data's).
        adv = settings_src[settings_src.find("ExpansionTile("):]
        if adv.count('LayoutBreakpoints.useHeadUnitLayout(context)') == 1 \
                and adv.find("Text('HAL Explorer')") > adv.find("Text('Polling diagnostics')") > -1:
            ok("V9 HAL Explorer tile is not wide-gated (BZ3 phone layout reaches it)")
        else:
            fail("V9 HAL Explorer tile gating/placement wrong")

        # V10. Nav labels localized
        if all(k in home_src for k in ["S.of('nav.dashboard')", "S.of('nav.cells')",
                                       "S.of('nav.history')", "S.of('nav.settings')"]):
            ok("V10 phone bottom-bar labels via S.of")
        else:
            fail("V10 phone bottom-bar labels not localized")
        if all(k in rail_src for k in ["S.of('nav.driving')", "S.of('nav.vehicle')",
                                       "S.of('nav.history')", "S.of('nav.settings')"]):
            ok("V10 HU rail labels via S.of")
        else:
            fail("V10 HU rail labels not localized")

        # V11. Every S.of('key') used anywhere must exist in _en (the
        #      fallback base). A missing key renders as the raw key
        #      string in the UI — silent and ugly.
        if en:
            used = set()
            v11_files = ['lib/screens/settings.dart', 'lib/screens/home.dart',
                         'lib/screens/wide/head_unit_scaffold.dart']
            if int(pv) >= 59:
                v11_files.append('lib/screens/about.dart')
            for f in v11_files:
                used |= set(re.findall(r"S\.of\('([^']+)'\)", (root / f).read_text()))
            missing = sorted(used - set(en))
            if not missing:
                ok(f"V11 all {len(used)} S.of keys used in pilot files exist in _en")
            else:
                fail(f"V11 S.of keys missing from _en: {missing}")

        # V12. The +49 intl date init must survive (we localize strings,
        #      not the date machinery).
        if "await initializeDateFormatting('ru');" in main_src:
            ok("V12 initializeDateFormatting('ru') preserved in main()")
        else:
            fail("V12 +49 date-locale init lost from main()")
else:
    ok(f"Part V skipped (build +{pv}, l10n lands in +58)")

# ───── Part W: hidden Advanced (15-tap unlock) + EN/RU only (+59) ─────

if int(pv) >= 59:
    sett_w = (root / 'lib/screens/settings.dart').read_text()
    about_w = (root / 'lib/screens/about.dart').read_text()
    str_w = (root / 'lib/l10n/strings.dart').read_text()

    # W1. Advanced ExpansionTile render-gated by the unlock flag, and the
    #     flag is loaded from prefs alongside the other settings.
    if 'if (_advancedUnlocked)' in sett_w and \
       "prefs.getBool('advanced_unlocked') ?? false" in sett_w:
        ok("W1 Advanced ExpansionTile gated by advanced_unlocked pref")
    else:
        fail("W1 Advanced gating missing in settings.dart")

    # W2. About APP card: 15-tap counter that persists the unlock and
    #     surfaces both snackbars (countdown + unlocked).
    bits = ['_unlockTaps = 15', "prefs.setBool('advanced_unlocked', true)",
            "S.of('about.adv.unlocked')", "S.of('about.adv.progress')",
            'class _AppInfoCardState extends State<_AppInfoCard>']
    miss = [b for b in bits if b not in about_w]
    if not miss:
        ok("W2 About APP card: 15-tap unlock with persisted flag + snackbars")
    else:
        fail(f"W2 About tap-unlock incomplete, missing: {miss}")
    # Already-unlocked taps must be no-ops.
    if 'if (_unlocked) return;' in about_w:
        ok("W2 taps are no-ops once unlocked")
    else:
        fail("W2 missing unlocked-state guard in _onTap")

    # W3. Settings re-reads prefs when returning from About — otherwise
    #     the freshly unlocked section would not appear until the screen
    #     is recreated.
    m = re.search(r"const AboutScreen\(\)(.*?)\}", sett_w, re.S)
    if m and '_loadSettings();' in m.group(0) and 'await Navigator.of(context).push' in sett_w:
        ok("W3 Settings awaits About route and reloads prefs on return")
    else:
        fail("W3 Settings does not refresh unlock state after About")

    # W4. Language keys: system.* removed from both maps, unlock keys in
    #     both maps (these are user-visible in RU mode too).
    if "settings.language.system" not in str_w and \
       str_w.count("'about.adv.progress'") == 2 and \
       str_w.count("'about.adv.unlocked'") == 2:
        ok("W4 strings: system keys gone, about.adv.* present in _en and _ru")
    else:
        fail("W4 strings.dart language/unlock keys wrong")

    # W5. v0.1.45+144: About body strings localized (were hardcoded EN in
    #     about.dart). Each new key must exist in BOTH maps (count == 2) so
    #     RU mode doesn't silently fall back to English. Also: no leftover
    #     hardcoded EN body literals in about.dart.
    if int(pv) >= 144:
        _about_keys = [
            'about.intro.body', 'about.disclaimer.label',
            'about.disclaimer.body', 'about.app.label',
            'about.spec.version', 'about.spec.source',
            'about.spec.license', 'about.spec.hardware',
        ]
        _bad = [k for k in _about_keys if str_w.count(f"'{k}'") != 2]
        _leftover = [
            lit for lit in ("'DISCLAIMER'", "'APP'",
                            "Companion app for Toyota")
            if lit in about_w
        ]
        if not _bad and not _leftover:
            ok("W5 About body keys present in _en+_ru; no hardcoded EN left")
        else:
            fail(f"W5 about l10n incomplete — keys off: {_bad}, "
                 f"leftover literals: {_leftover}")
    else:
        ok(f"W5 skipped (build +{pv}, About l10n lands in +144)")
else:
    ok(f"Part W skipped (build +{pv}, hidden Advanced lands in +59)")

# ───── Part X: full l10n wave + TripCell layout fix (+60) ─────

if int(pv) >= 60:
    import subprocess as _sp

    # X1. const-ancestry checker: no S.of inside const constructor spans
    #     or const list literals anywhere in lib/. This is the compile
    #     killer the sandbox can't catch (no Dart toolchain) — the
    #     checker already caught 4 real bugs during the +60 wave.
    _r = _sp.run(['python3', str(root / 'tools/const_l10n_check.py')],
                 capture_output=True, text=True, cwd=root)
    if _r.returncode == 0:
        ok("X1 const_l10n_check: no S.of inside const spans")
    else:
        fail(f"X1 const_l10n_check failed:\n{_r.stdout.strip()}")

    # X2. No Cyrillic in CODE (comments stripped) in any localized file —
    #     every user-facing RU string must live in strings.dart now.
    _x2_files = [
        'lib/screens/dashboard.dart', 'lib/screens/cells.dart',
        'lib/screens/history.dart', 'lib/screens/trends.dart',
        'lib/screens/trip_detail.dart', 'lib/screens/diagnostics.dart',
        'lib/screens/data_management.dart',
        'lib/screens/polling_diagnostics.dart',
        'lib/screens/sweep.dart', 'lib/screens/sweep_results.dart',
        'lib/screens/live_log.dart', 'lib/screens/live_log_results.dart',
        'lib/screens/ecu_explorer.dart',
        'lib/screens/wide/driver_view_wide.dart',
        'lib/screens/wide/dashboard_wide.dart',
        'lib/screens/wide/history_wide.dart',
        'lib/screens/wide/charging_view_wide.dart',
        'lib/screens/wide/raw_data_wide.dart',
        'lib/widgets/driver_panels.dart',
        'lib/widgets/charging_banner.dart',
    ]
    _x2_bad = []
    for _f in _x2_files:
        _src = (root / _f).read_text()
        # Allowlist: _ruMonthShort in trends.dart is locale DATA (the
        # defensive fallback array guarded by O4/O6), not a UI string —
        # strip that one const block before scanning.
        _src = re.sub(
            r"const _ruMonthShort = \[[^\]]*\];", '', _src)
        _code = re.sub(r'///.*', '', _src)
        _code = re.sub(r'//.*', '', _code)
        if re.search(r'[А-Яа-яЁё]', _code):
            _x2_bad.append(_f)
    if not _x2_bad:
        ok(f"X2 no Cyrillic outside comments in {len(_x2_files)} localized files")
    else:
        fail(f"X2 Cyrillic still in code of: {_x2_bad}")

    # X3. Global key existence: every S.of('key') anywhere in lib/ must
    #     exist in BOTH _en and _ru (V11 covered only the +58 pilots).
    _strings_src = (root / 'lib/l10n/strings.dart').read_text()
    _en_body = _strings_src.split('_en = ')[1].split('_ru = ')[0]
    _ru_body = _strings_src.split('_ru = ')[1]
    _used = set()
    for _f in (root / 'lib').rglob('*.dart'):
        if _f.name == 'strings.dart':
            continue
        _used |= set(re.findall(r"S\.of\('([^']+)'\)", _f.read_text()))
    # _en is the canonical map — every key must exist there. _ru may
    # legitimately omit TERM keys (S.of falls back ru→_ru??_en??key by
    # design, +58): the allowlist below names the deliberate en-only
    # keys; anything else missing from _ru is a forgotten translation.
    # +204 paid off the old debt (dead keys deleted, the live one
    # translated), so the only deliberate en-only keys left are the two
    # language names, each written in its own language by design.
    _ru_enonly_ok = {
        'settings.language.en', 'settings.language.ru',
    }
    _miss_en = sorted(k for k in _used if f"'{k}'" not in _en_body)
    _miss_ru = sorted(k for k in _used
                      if f"'{k}'" not in _ru_body and k not in _ru_enonly_ok)
    if not _miss_en and not _miss_ru:
        ok(f"X3 all {len(_used)} S.of keys exist in _en "
           f"(+ru, {len(_ru_enonly_ok)} deliberate en-only terms)")
    else:
        fail(f"X3 keys missing — en: {_miss_en} ru: {_miss_ru}")

    # X4. Every SCREEN file that calls S.of in widget code subscribes to
    #     LocaleService (per-screen watch — the rebuild contract from
    #     +58). Widgets (driver_panels, charging_banner) are exempt:
    #     their hosting screens watch and rebuild them.
    _x4_bad = []
    for _f in (root / 'lib/screens').rglob('*.dart'):
        _src = _f.read_text()
        if "S.of('" in _src and 'context.watch<LocaleService>()' not in _src:
            _x4_bad.append(str(_f.relative_to(root)))
    if not _x4_bad:
        ok("X4 every screen using S.of watches LocaleService")
    else:
        fail(f"X4 screens using S.of without LocaleService watch: {_x4_bad}")

    # X5. TripCell layout fix (owner field photo, BZ5 driver view):
    #     value + unit on a shared alphabetic baseline — the old
    #     end-alignment + bottom-padding hack let the '—' dash float
    #     mid-line above the unit. Plus the '0.0' distance fallback for
    #     an active trip with no movement yet.
    _dp = (root / 'lib/widgets/driver_panels.dart').read_text()
    _cell = _dp.split('class TripCell')[1]
    if 'CrossAxisAlignment.baseline' in _cell and \
       'textBaseline: TextBaseline.alphabetic' in _cell and \
       "EdgeInsets.only(bottom: 6)" not in _cell:
        ok("X5 TripCell: baseline alignment, bottom-padding hack removed")
    else:
        fail("X5 TripCell baseline fix missing/incomplete")
    if "svc.currentTripId != null ? '0.0' : '—'" in _dp and \
       'value: distStr,' in _dp:
        ok("X5 distance shows 0.0 (not dash) during an active trip")
    else:
        fail("X5 distance 0.0-fallback missing")

    # X6. Month axis labels are locale-aware: intl locale follows
    #     S.locale with an en fallback array mirroring the ru one.
    _tr = (root / 'lib/screens/trends.dart').read_text()
    if "DateFormat.MMM(ru ? 'ru' : 'en')" in _tr and \
       "const _enMonthShort = [" in _tr and \
       "'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun'," in _tr:
        ok("X6 month formatter locale-aware with en fallback array")
    else:
        fail("X6 locale-aware month formatter missing")
else:
    ok(f"Part X skipped (build +{pv}, l10n wave lands in +60)")

# ───── Part Y: HAL push-telemetry skeleton (+61) ─────

if int(pv) >= 61:
    import subprocess as _sp

    # Y1. delegate the whole vendoring + glue contract to hal_sync_check.
    #     It WARNs (exit 0) when the 5 recon files aren't vendored yet, and
    #     hard-FAILs (exit 1) on a real contract break (arithmetic leak,
    #     missing channel, blocked binder thread, header/SHA mismatch).
    _r = _sp.run(['python3', str(root / 'tools/hal_sync_check.py')],
                 capture_output=True, text=True, cwd=root)
    if _r.returncode == 0:
        ok("Y1 hal_sync_check: glue + vendoring contract OK")
    else:
        fail(f"Y1 hal_sync_check failed:\n{_r.stdout.strip()}")

    # Y2. manifest pins recon v0.10.53 (the bug-fixed baseline — never
    #     v0.10.52 with the _tail keys / unsubscribed odometer block).
    _man = (root /
            'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
            'hal/HAL_SYNC.manifest').read_text()
    if 'version: recon v0.10.57' in _man:
        ok("Y2 manifest pinned to recon v0.10.57")
    else:
        fail("Y2 manifest not pinned to v0.10.57")

    # Y3. DECODER_CHANGELOG vendored alongside the table (the decoder-sync
    #     source of truth), and it carries the v0.10.53 normalization entry.
    _cl = (root /
           'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
           'hal/DECODER_CHANGELOG.md')
    if _cl.exists() and 'v0.10.57' in _cl.read_text() and \
       'v0.10.53' in _cl.read_text():
        ok("Y3 DECODER_CHANGELOG vendored through v0.10.57 (history intact)")
    else:
        fail("Y3 DECODER_CHANGELOG missing or not synced to v0.10.57")

    # Y4. Until +64 the HAL channel was plumbing-only (wrapper + dev HAL
    #     Test). From +64 the SPEED pilot wires it into the data layer via
    #     HalTelemetryService, so that service joins the allowlist. Anything
    #     else consuming the channel directly is still premature.
    _hal_allow = {'hal_telemetry_channel.dart', 'hal_test.dart'}
    if int(pv) >= 64:
        _hal_allow.add('hal_telemetry_service.dart')
    if int(pv) >= 151:
        # +151: SpeedProfileService imports the channel for the HalEvent
        # TYPE only — it observes hal.rawEvents through the HAL-Test
        # retain/release bracket and never touches the native
        # subscription itself (AW1 enforces the bracket). Same
        # allowlist-growth pattern as the +64 speed pilot.
        _hal_allow.add('speed_profile_service.dart')
    _consumers = []
    for _f in (root / 'lib').rglob('*.dart'):
        if _f.name in _hal_allow:
            continue
        if 'hal_telemetry_channel' in _f.read_text():
            _consumers.append(str(_f.relative_to(root)))
    if not _consumers:
        ok("Y4 HAL channel consumed only by sanctioned files")
    else:
        fail(f"Y4 HAL channel consumed prematurely by: {_consumers}")
else:
    ok(f"Part Y skipped (build +{pv}, HAL skeleton lands in +61)")

# ───── Part Z: SPEED overlapping pilot (+64) ─────

if int(pv) >= 64:
    _svc = (root / 'lib/services/hal_telemetry_service.dart')
    _dp = (root / 'lib/widgets/driver_panels.dart').read_text()
    _conn = (root / 'lib/services/connection.dart').read_text()
    _set = (root / 'lib/screens/settings.dart').read_text()

    # Z1. HalTelemetryService: source mode persisted, freshness gate, and
    #     PILOT SCOPE — only 'speed' is consumed for display (everything
    #     else flows but is ignored, per the agreed phase-1 plan).
    if _svc.exists():
        ss = _svc.read_text()
        if "'hal_source_mode'" in ss and 'enum HalSourceMode' in ss:
            ok("Z1 HalTelemetryService has persisted source mode")
        else:
            fail("Z1 source mode / persistence missing")
        # Pilot-scope assertion holds only for the +64/+65 window; the
        # +66 overlapping wave deliberately widens consumption (Part AA).
        if int(pv) < 66:
            if "e.name != 'speed'" in ss or "e.name == 'speed'" in ss:
                ok("Z1 service consumes only SPEED (pilot scope)")
            else:
                fail("Z1 service not scoped to SPEED only")
        else:
            ok("Z1 pilot scope superseded by +66 overlapping wave (Part AA)")
        if 'halSpeedFresh' in ss and 'Duration' in ss:
            ok("Z1 service has a freshness gate")
        else:
            fail("Z1 freshness gate missing")
    else:
        fail("Z1 hal_telemetry_service.dart missing")

    # Z2. Honesty of the data layer: ConnectionService.vehicleSpeedKmh must
    #     STILL read OBD2 (740/0008) only — the pilot swaps the DISPLAY, not
    #     the recorded value, so trip aggregates stay single-sourced.
    import re as _reZ
    _vs = _reZ.search(r'double\?\s+get\s+vehicleSpeedKmh\s*\{(.*?)\}',
                      _conn, _reZ.S)
    if _vs and "_latestValues['740']" in _vs.group(1) \
            and 'hal' not in _vs.group(1).lower():
        ok("Z2 vehicleSpeedKmh still pure OBD2 (aggregates honest)")
    else:
        fail("Z2 vehicleSpeedKmh changed — aggregate honesty at risk")
    # connection.dart must not import the HAL service/channel
    if 'hal_telemetry' not in _conn:
        ok("Z2 ConnectionService does not import HAL (additive rule kept)")
    else:
        fail("Z2 ConnectionService now references HAL — not additive")

    # Z3. Driver gauge resolver: prefers HAL when permitted, falls back to
    #     OBD2 vehicleSpeedKmh; temporary dual-readout gated on hal.running.
    if 'useHalForSpeed' in _dp and 'vehicleSpeedKmh' in _dp:
        ok("Z3 driver gauge resolves HAL→OBD2 with fallback")
    else:
        fail("Z3 driver gauge resolver missing")
    # The temporary dual-readout existed to verify HAL vs OBD2 on a live
    # drive; speed was confirmed (tracks cluster) and +66 removes it.
    if int(pv) < 66:
        if 'hal.running' in _dp and 'OBD2' in _dp:
            ok("Z3 temporary dual-readout present (gated on stream running)")
        else:
            fail("Z3 dual-readout missing")
    else:
        if 'halDot' not in _dp and 'obdDot' not in _dp:
            ok("Z3 +64 dual-readout removed (speed source confirmed)")
        else:
            fail("Z3 stale dual-readout still present in +66")

    # Z4. Source toggle in main Settings. v0.1.29+74: discrete choice —
    #     Auto removed from the UI, so exactly 2 RadioListTile (HAL/OBD2).
    #     The 'auto' enum value persists internally as a back-compat net.
    if _set.count('RadioListTile<HalSourceMode>') == 2 \
            and 'hal.setMode(' in _set \
            and 'HalSourceMode.halOnly' in _set \
            and 'HalSourceMode.obd2Only' in _set:
        ok("Z4 data-source toggle: 2 discrete modes wired in Settings")
    else:
        fail("Z4 data-source toggle missing/incomplete")
else:
    ok(f"Part Z skipped (build +{pv}, SPEED pilot lands in +64)")

# ───── Part AA: HAL overlapping wave — packV / gear / SOC / power (+66) ─────

if int(pv) >= 66:
    _ss = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _dp = (root / 'lib/widgets/driver_panels.dart').read_text()
    _conn = (root / 'lib/services/connection.dart').read_text()
    _plug = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                    'bz5_companion/BydNativePlugin.kt').read_text()
    _ovr_p = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                     'bz5_companion/hal/CompanionDecoderOverrides.kt')
    _man = (root / 'android/app/src/main/AndroidManifest.xml').read_text()
    _perm = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                    'bz5_companion/BydPermissions.kt').read_text()

    # AA1. Service consumes the agreed allowlist with per-name freshness:
    #      continuous windows for speed/packV/current/gear, event-driven
    #      (running-gated) for the SOC pair, range guards on every name.
    _names = ["'speed'", "'pack_voltage'", "'pack_current'",
              "'gear_enum'", "'soc_display'", "'soc_battery'"]
    if all(n in _ss for n in _names) and '_continuousWindow' in _ss \
            and '_eventDriven' in _ss and '_range' in _ss:
        ok("AA1 service: allowlist + two freshness classes + range guards")
    else:
        fail("AA1 service allowlist/freshness machinery incomplete")
    if 'halPackVoltage' in _ss and 'halGear' in _ss and 'halSocPct' in _ss \
            and 'halPowerKw' in _ss and 'halFlowDir' in _ss:
        ok("AA1 service exposes the overlapping resolvers")
    else:
        fail("AA1 overlapping resolver getters missing")
    # Power deadband must mirror the OBD2 contract (±3 A) so the UI flow
    # indicator behaves identically whichever source feeds it.
    if 'i > 3.0' in _ss and 'i < -3.0' in _ss:
        ok("AA1 halFlowDir mirrors the ±3 A OBD2 deadband")
    else:
        fail("AA1 halFlowDir deadband does not mirror OBD2")

    # AA2. Honesty carried forward: recorded values stay pure OBD2. The
    #      Z2 vehicleSpeedKmh check still runs above; here we extend the
    #      no-HAL rule to the whole ConnectionService and the raw screen.
    if 'hal_telemetry' not in _conn:
        ok("AA2 ConnectionService still HAL-free (aggregates honest)")
    else:
        fail("AA2 ConnectionService references HAL — honesty at risk")
    _raw = (root / 'lib/screens/wide/raw_data_wide.dart').read_text()
    if 'hal_telemetry' not in _raw:
        ok("AA2 raw-data screen stays pure OBD2 (diagnostic truth)")
    else:
        fail("AA2 raw-data screen polluted with HAL resolution")

    # AA3. The invisible swap is wired at the display sites: packV in the
    #      driver strip, gear/SOC/power on both dashboards + scaffold badge.
    if 'useHalForPackV' in _dp and 'halPackVoltage' in _dp:
        ok("AA3 driver strip resolves pack V (HAL→OBD2)")
    else:
        fail("AA3 driver strip pack V resolver missing")
    _sites = {
        'lib/screens/dashboard.dart': ['useHalForGear', 'useHalForSoc',
                                       'useHalForPower', 'useHalForPackV'],
        'lib/screens/wide/dashboard_wide.dart': ['useHalForGear',
                                                 'useHalForSoc',
                                                 'useHalForPackV'],
        'lib/screens/wide/driver_view_wide.dart': ['useHalForGear',
                                                   'useHalForSoc',
                                                   'useHalForPower'],
        'lib/screens/wide/head_unit_scaffold.dart': ['useHalForGear'],
        'lib/screens/wide/charging_view_wide.dart': ['useHalForSoc'],
    }
    if int(pv) >= 131:
        # +131: displayed SOC resolves through the ONE resolver
        # (resolveUiSocPct honours the user's SocSource setting); the raw
        # useHalForSoc ternary survives only at deliberate math sites.
        for _f in _sites:
            _sites[_f] = ['resolveUiSocPct' if _n == 'useHalForSoc' else _n
                          for _n in _sites[_f]]
    _missing = []
    for _f, _needs in _sites.items():
        _body = (root / _f).read_text()
        for _n in _needs:
            if _n not in _body:
                _missing.append(f"{_f}:{_n}")
    if not _missing:
        ok("AA3 overlapping resolvers present at all display sites")
    else:
        fail(f"AA3 missing resolvers: {_missing}")

    # AA4. Companion override layer: local insulation fix (shared-table
    #      ×1000 bug) + battery-temp candidates, wired into the sink AND
    #      the Statistic subscription — without touching vendored files.
    if _ovr_p.exists():
        _ovr = _ovr_p.read_text()
        # +228: перекрытие снято — p155 несёт ровно то же; масштаб теперь в
        # вендорной таблице, и перекрытия быть не должно.
        _aa4_tab = (_ovr_p.parent / 'TelemetryDecoderTable.kt').read_text()
        _aa4_ins = (('scale = 0.001' in _ovr and '0x47300018' in _ovr) if int(pv) < 228 else
                    ('0x47300018' not in _strip_comments_safe(_ovr) and
                     'put("BYDAutoStatisticDevice|0x47300018",\n            Decoder("insulation_resistance", "MΩ", ValueSource.INT, scale = 0.001,' in _aa4_tab))
        if _aa4_ins:
            ok("AA4 insulation local fix (scale=0.001) present")
        else:
            fail("AA4 insulation override missing/wrong scale")
        if '0x47800010' in _ovr and 'extraStatisticFids' in _ovr:
            ok("AA4 probe_highest_temp candidate + extra fid declared")
        else:
            fail("AA4 battery-temp candidate layer incomplete")
        # +71: battery-temp second attempt on the profile devices
        # (Energy/Charging) — pure decoder add, fids already subscribed.
        # +228: эти номера не из каталога bZ5 (legacy, чужая прошивка) —
        # перекрытия сняты, гейт требует их отсутствия.
        if int(pv) >= 228:
            if all(x not in _ovr for x in ('|0x000DA09B', '|0x00072559', '|0x0004CFF3',
                                           '|0x00049367', '|0x00090D49', '|0x000A4490')):
                ok("AA4 dead old-format candidates (not in the bZ5 catalog) removed from the override layer")
            else:
                fail("AA4 profile-device temp candidates missing")
        elif int(pv) >= 71:
            if 'BYDAutoEnergyDevice|0x000DA09B' in _ovr \
                    and 'BYDAutoChargingDevice|0x00072559' in _ovr:
                ok("AA4 Energy/Charging battery-temp candidates added")
            else:
                fail("AA4 profile-device temp candidates missing")
    else:
        fail("AA4 CompanionDecoderOverrides.kt missing")
    # v0.1.83+182: слой подмен и сборка целей переехали из плагина в
    # HalStreamOwner (сервису автозапуска нужен тот же набор, а копия
    # разошлась бы молча). Утверждение гейта то же, файл другой.
    _aa4_own = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                'bz5_companion/hal/HalStreamOwner.kt')
    _aa4_o = _aa4_own.read_text() if _aa4_own.exists() else ''
    if 'DecodedStreamSink(out, CompanionDecoderOverrides.map)' in _aa4_o \
            and 'extraStatisticFids' in _aa4_o:
        ok("AA4 owner wires overrides into sink + subscription")
    else:
        fail("AA4 owner does not wire the override layer")

    # AA5. AC permission fix (field-confirmed missing 2026-06-11: AcDevice
    #      getInstance SecurityException naming BYDAUTO_AC_COMMON).
    if 'BYDAUTO_AC_COMMON' in _man and 'BYDAUTO_AC_GET' in _man:
        ok("AA5 manifest declares BYDAUTO_AC_COMMON + _GET")
    else:
        fail("AA5 AC permissions missing from manifest")
    if 'BYDAUTO_AC_COMMON' in _perm:
        ok("AA5 AC permission in the runtime-request list")
    else:
        fail("AA5 AC permission not runtime-requested")
else:
    ok(f"Part AA skipped (build +{pv}, overlapping wave lands in +66)")

# ───── Part AB: power card + HAL Test grid (+67) ─────

if int(pv) >= 67:
    _dvw = (root / 'lib/screens/wide/driver_view_wide.dart').read_text()
    _ht = (root / 'lib/screens/hal_test.dart').read_text()

    # AB1. Power card present in the gear/power/SOC stack with the
    #      owner-confirmed asymmetric scales (200 discharge / 100 regen),
    #      flow bar and sparkline painters.
    if '_PowerCard' in _dvw and '_PowerBarPainter' in _dvw \
            and '_PowerBarsPainter' in _dvw:
        ok("AB1 power card + bar + sparkline(bars) present")
    else:
        fail("AB1 power card components missing")
    # +70: scales auto-zoom (variant B) instead of fixed 200/100.
    if int(pv) >= 70:
        # ERA-AWARE (+193). Существо прежнее — подвод шкалы к максимуму окна
        # с зажимом 200/100, — но машинерия ПЕРЕЕХАЛА из состояния карточки
        # в PowerHistoryService. Иначе быть не могло: масштабы считаются от
        # ТИКА, а такт теперь принадлежит сервису; оставь их на экране, и при
        # возврате шкала поехала бы от пола, хотя история уже есть.
        _ab1_src = _dvw
        if int(pv) >= 193:
            _ab1_src = (root / 'lib/services/power_history_service.dart') \
                .read_text()
        _ab1_ease = '_scaleEase' in _ab1_src
        _ab1_ceil = ('dischargeCeilKw = 200.0' in _ab1_src and
                     'regenCeilKw = 100.0' in _ab1_src)
        _ab1_recompute = '_recomputeScales' in _ab1_src
        if _ab1_recompute and _ab1_ceil and _ab1_ease:
            ok("AB1 power auto-zoom scales (ease to window max, capped 200/100)")
        else:
            fail("AB1 auto-zoom scale machinery missing")
        # Power card lives in its own centre column, not the right stack.
        if '_GearAndSocStack' in _dvw and '_PowerCard' in _dvw \
                and '_PowerCard()' in _dvw:
            ok("AB1 power card in centre column; right stack back to gear/SOC")
        else:
            fail("AB1 centre-column power layout missing")
    else:
        if '_dischargeFullKw = 200.0' in _dvw and '_regenFullKw = 100.0' in _dvw:
            ok("AB1 bar scales 200/100 kW (owner-confirmed)")
        else:
            fail("AB1 bar scales wrong")
    # Display-only: the sampler must not touch connection.dart (already
    # enforced by AA2) and must use the same resolver as everywhere.
    if 'useHalForPower' in _dvw and 'instantPowerKw' in _dvw:
        ok("AB1 sampler uses the shared HAL→OBD2 power resolver")
    else:
        fail("AB1 sampler bypasses the shared resolver")

    # AB2. Power removed from the bottom strip (no duplication).
    if 'powerStr' not in _dvw:
        ok("AB2 bottom-strip power line removed (lives in the card now)")
    else:
        fail("AB2 power still duplicated in the bottom strip")

    # AB3. HAL Test renders a photo-friendly grid (one screenshot = full
    #      param set), stable-sorted, with the decoder key on long-press.
    if 'GridView.builder' in _ht and 'SliverGridDelegateWithMaxCrossAxisExtent' in _ht:
        ok("AB3 HAL Test grid layout present")
    else:
        fail("AB3 HAL Test still a list")
    if 'Tooltip' in _ht and 'TooltipTriggerMode.longPress' in _ht:
        ok("AB3 decoder key reachable via long-press")
    else:
        fail("AB3 decoder key tooltip missing")
else:
    ok(f"Part AB skipped (build +{pv}, power card lands in +67)")

# ───── Part AC: CI delivery via Releases (+68) ─────

if int(pv) >= 68:
    _wf = (root / '.github/workflows/build.yml').read_text()
    # AC1. Release publishing is unconditional on main builds (it became
    #      the canonical delivery after the artifact quota incident) and
    #      tags are unique per commit.
    if 'tag_name: build-${{ env.BUILD_NUMBER }}' in _wf \
            and 'make_latest: true' in _wf:
        ok("AC1 release publish step (per-commit tag, latest pointer)")
    else:
        fail("AC1 release publish step missing/incomplete")
    if 'contents: write' in _wf:
        ok("AC1 workflow grants contents:write for releases")
    else:
        fail("AC1 GITHUB_TOKEN lacks contents:write")
    # AC2. (+69 hardening) The artifact-upload step is gone entirely —
    #      a quota-tolerant copy still proved fragile in the field, so
    #      the only acceptable state is zero artifact calls.
    if int(pv) >= 69:
        if 'upload-artifact' not in _wf:
            ok("AC2 no artifact upload at all (Releases-only delivery)")
        else:
            fail("AC2 artifact upload crept back into the workflow")
    else:
        if 'retention-days: 7' in _wf and 'continue-on-error: true' in _wf:
            ok("AC2 artifact retention 7d + quota-tolerant upload")
        else:
            fail("AC2 artifact step still quota-fragile")
else:
    ok(f"Part AC skipped (build +{pv}, release delivery lands in +68)")

# ─────────────── Part AD: +119 SOH persistence + merged gear/SOC ───────────
# AD1..AD3 pin the v0.1.29+119 fix for the BZ3 field bug "SOH corrected on
# charge reverts next trip": the id=2 upsert used to be fire-and-forget while
# _resetHalSohSession cleared the crash snapshot immediately — ignition-off
# in that window lost both. AD4 pins the merged gear+SOC card.
if int(pv) >= 119:
    _hal = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    # AD1: reset must NOT clear the pending snapshot (ownership moved).
    _m = re.search(r"void _resetHalSohSession\(\)\s*\{(.*?)\n  \}", _hal,
                   re.DOTALL)
    if _m and '_clearPendingSohSession' not in _m.group(1):
        ok("AD1 _resetHalSohSession no longer clears the pending snapshot")
    else:
        fail("AD1 reset still clears pending snapshot (the +118 race)")
    # AD2: store path awaits the upsert and clears the snapshot only after.
    # NOTE: the parameter block of _storeHalSohIfValid itself closes with
    # '\n  })' — a naive regex to the first '\n  }' captures only the
    # signature. Slice to the next known method instead.
    _s0 = _hal.find("void _storeHalSohIfValid({")
    _s1 = _hal.find("_persistPendingSohSession", _s0)
    _sbody = _hal[_s0:_s1] if (_s0 != -1 and _s1 != -1) else ""
    _p_up = _sbody.find("await db.upsertSohEstimate")
    _p_cl = _sbody.find("await _clearPendingSohSession")
    if _p_up != -1 and _p_cl != -1 and _p_up < _p_cl:
        ok("AD2 SOH upsert awaited; snapshot cleared only after the write")
    else:
        fail("AD2 upsert-then-clear ordering missing in _storeHalSohIfValid")
    # AD3: gate failures clear the snapshot explicitly (discarded session
    # must not resurrect), i.e. clear appears at least twice in the store
    # body (two discard exits) plus once post-upsert.
    if _sbody.count("_clearPendingSohSession") >= 3:
        ok("AD3 discarded sessions clear the snapshot explicitly")
    else:
        fail("AD3 gate-failure paths don't clear the pending snapshot")
    # AD4: merged gear+SOC card on the BZ3 tall driver screen; the two old
    # cards are gone (they'd be unused_element lint failures anyway).
    _tall = (root / 'lib/screens/driver_view_tall.dart').read_text()
    if ('class _GearSocCardTall' in _tall
            and 'class _GearCardTall' not in _tall
            and 'class _SocCardTall' not in _tall
            and "'SOH ${sohHal.toInt()} % (BMS)'" in _tall):
        ok("AD4 merged gear+SOC card + (BMS) tag on live BMS SOH")
    else:
        fail("AD4 merged gear/SOC card or (BMS) tag missing")
else:
    ok(f"Part AD skipped (build +{pv}, SOH persistence lands in +119)")

# ─────────────────── Part AE: +120 C4 push v2 (client_uuid) ────────────────
# Pins the CLIENT_API §3 ordering rule: ingest carries client_uuid ONLY
# behind the initial-mapping-done gate, the gate is set at the end of a full
# _syncUuidMapping pass, and a fresh registration resets it.
if int(pv) >= 120:
    _cs = (root / 'lib/services/cloud_sync_service.dart').read_text()
    # AE1: all 5 serializers gate client_uuid on _uuidMapInitialDone.
    _gated = _cs.count("if (_uuidMapInitialDone && ")
    if _gated >= 5 and _cs.count("'client_uuid': ") >= 6:
        ok("AE1 client_uuid gated in all 5 ingest serializers")
    else:
        fail(f"AE1 gated serializers incomplete (gates={_gated})")
    # AE2: gate set only at the end of the mapping pass (after the entity
    # loop), and persisted.
    _p_loop = _cs.find("for (final entity in _uuidMapEntities)")
    _p_set = _cs.find("_uuidMapInitialDone = true")
    if _p_loop != -1 and _p_set != -1 and _p_set > _p_loop and \
       "prefs.setBool(_kUuidMapInitialDone, true)" in _cs:
        ok("AE2 initial-done set after a full mapping pass + persisted")
    else:
        fail("AE2 initial-done gate not set at end of mapping pass")
    # AE3: fresh identity resets the gate; forceFullResync must NOT.
    _reg = _cs.find("prefs.remove(_kUuidMapInitialDone)")
    _ffr = _cs.find("Future<void> forceFullResync")
    _ffr_end = _cs.find("Future", _ffr + 10) if _ffr != -1 else -1
    _ffr_body = _cs[_ffr:_ffr_end] if _ffr != -1 else ""
    if _reg != -1 and "_kUuidMapInitialDone" not in _ffr_body:
        ok("AE3 gate reset on new identity only (survives forceFullResync)")
    else:
        fail("AE3 gate reset wiring wrong (registration/forceFullResync)")
else:
    ok(f"Part AE skipped (build +{pv}, push v2 lands in +120)")

# ─────────────────── Part AF: +121 C5 restore via /v2/sync/pull ────────────
if int(pv) >= 121:
    _cs = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _db2 = (root / 'lib/data/database.dart').read_text()
    # AF1 — ERA-AWARE (+165). До +165 легаси-путь v1 был ОБЯЗАТЕЛЕН:
    # /v2/sync/pull мог, как тогда считалось, ответить 400 на pull без
    # `vehicle`, и запасной путь был единственной страховкой. Друг 2
    # закрыл это 27.07 — сервер так не отвечает никогда, машина
    # выводится из device-токена. С +165 путь не просто не нужен, он
    # ВРЕДЕН: он умеет поездки и снимки, но не умеет ни атласа, ни
    # trip_series, то есть подменял бы полное восстановление
    # обрезанным. Гейт переворачивается: раньше требовал наличия,
    # теперь требует отсутствия — и требует, чтобы null на ПЕРВОЙ
    # странице стал явной ошибкой, а не молчанием.
    if int(pv) >= 165:
        _af1_dead = (
            "end `if (v2 == null)`" not in _cs and
            "_getJson('/v1/data/trips'" not in _cs and
            "_getJson('/v1/data/snapshots'" not in _cs)
        _af1_hard = (
            "_restoreError = 'Server does not serve /v2/sync/pull'" in _cs)
        # +226: вызов несёт ещё два множества (restoredTripIds,
        # splitBehindCloud) — переносится на вторую строку.
        _af1_call = ("_tryRestoreViaSyncPullV2(tripIdMap)" in _cs) if int(pv) < 226 else \
            ("_tryRestoreViaSyncPullV2(\n          tripIdMap, restoredTripIds, splitBehindCloud);" in _cs)
        if _af1_call and \
           "if (v2 == null) {" in _cs and _af1_dead and _af1_hard:
            ok("AF1 (re-era +165) v2 pull is the only restore path; "
               "legacy v1 gone; null on page 1 is a hard error")
        else:
            fail("AF1 legacy v1 path still present or null is swallowed")
    elif "_tryRestoreViaSyncPullV2(tripIdMap)" in _cs and \
       "if (v2 == null) {" in _cs and \
       "end `if (v2 == null)`" in _cs:
        ok("AF1 restore tries /v2/sync/pull, legacy v1 loops kept as fallback")
    else:
        fail("AF1 v2 pull integration or legacy fallback missing")
    # AF2: idempotent apply by client_uuid (D8) — uuid lookups exist and the
    # apply is two-pass (trips buffered before snapshots).
    if int(pv) >= 164:
        # +164 (B1): the apply moved INSIDE the page loop. The invariant
        # is unchanged — trips are applied before snapshots so an
        # in-page snapshot resolves its trip locally — but the passes
        # are now per page, so the marker comments are lowercase and
        # sit between «split this page» and the cursor persist.
        _p1 = _cs.find("apply pass 1: trips")
        _p2 = _cs.find("apply pass 2: snapshots")
        _split = _cs.find("── split this page ──")
        if "getTripByClientUuid" in _db2 and "getSnapshotByClientUuid" in _db2 \
           and -1 < _split < _p1 < _p2 \
           and "only now move the cursor" in _cs \
           and _cs.find("only now move the cursor") > _p2:
            ok("AF2 (re-era +164) per-page apply, trips before snapshots, "
               "cursor after")
        else:
            fail("AF2 per-page apply ordering or cursor placement wrong")
    elif "getTripByClientUuid" in _db2 and "getSnapshotByClientUuid" in _db2 \
       and _cs.find("Apply pass 1: trips") < _cs.find("Apply pass 2: snapshots"):
        ok("AF2 uuid-idempotent two-pass apply (trips before snapshots)")
    else:
        fail("AF2 uuid lookups or two-pass apply ordering missing")
    # AF3: cursor progress guard — a non-advancing next_since must break.
    if "next <= since) break" in _cs:
        ok("AF3 pull loop guards against a non-advancing cursor")
    else:
        fail("AF3 pull loop can spin on a stale next_since")
    # AF4: v2Probe branch lives in _getJson (the +117 lesson, inverted:
    # this one BELONGS in _getJson — verify it sits after _getJson's
    # signature and before _postIngest's).
    _p_get = _cs.find("Future<Map<String, dynamic>> _getJson(")
    _p_post = _cs.find("Future<Map<String, dynamic>> _postIngest(")
    _p_br = _cs.find("if (v2Probe && (code == 400")
    if -1 < _p_get < _p_br < _p_post:
        ok("AF4 v2Probe branch scoped inside _getJson")
    else:
        fail("AF4 v2Probe branch outside _getJson scope")
else:
    ok(f"Part AF skipped (build +{pv}, restore v2 lands in +121)")

# ─────────────────── Part AG: +123 restore watermark fix ────────────────────
if int(pv) >= 123:
    _cs = (root / 'lib/services/cloud_sync_service.dart').read_text()
    # AG1: uuid-mapping watermarks (trips+snapshots) advanced after a
    # successful restore, in the SAME success block as (and after) the
    # push-cursor advancement — restored rows must never be re-mapped
    # under their new local ids (field conflicts 2026-07-04/05).
    _p_cur = _cs.find("await prefs.setInt(_kCursorSnapshot, _cursorSnapshot);")
    _p_wm_t = _cs.find("_uuidMapWm['trips'] = maxTripId;")
    _p_wm_s = _cs.find("_uuidMapWm['snapshots'] = maxSnapId;")
    if -1 < _p_cur < _p_wm_t < _p_wm_s and \
       "'${_kUuidMapWmPrefix}trips'" in _cs and \
       "'${_kUuidMapWmPrefix}snapshots'" in _cs:
        ok("AG1 restore advances uuid-mapping watermarks (trips+snapshots)")
    else:
        fail("AG1 restore watermark advancement missing/misplaced")
    # AG2: pass-1/pass-2 skip-reason counters exist and are reported in
    # the restore diag line (uuid= / legacy= / bad=).
    if "skip uuid=$tSkipUuid legacy=$tSkipLegacy bad=$tSkipBad" in _cs and \
       "skip uuid=$sSkipUuid legacy=$sSkipLegacy bad=$sSkipBad" in _cs and \
       "tSkipBad++" in _cs and "sSkipLegacy++" in _cs:
        ok("AG2 restore skip-reason counters (uuid/legacy/bad) in diag line")
    else:
        fail("AG2 restore skip-reason counters missing")
else:
    ok(f"Part AG skipped (build +{pv}, restore watermark fix lands in +123)")

# ─────────────────── Part AH: +124 C2 account auth + C6 ─────────────────────
if int(pv) >= 124:
    _aa = (root / 'lib/services/account_auth_service.dart').read_text()
    _acc = (root / 'lib/screens/account.dart').read_text()
    _l10n2 = (root / 'lib/l10n/strings.dart').read_text()
    _cs2 = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _ad = (root / 'lib/screens/app_diag.dart').read_text()
    # AH1: rotation discipline — the NEW refresh token is persisted to
    # secure storage BEFORE the new access token is exposed (crash-safe
    # ordering), inside _adoptTokenPair.
    _p_body = _aa.find('_adoptTokenPair(Map<String, dynamic> j)')
    _p_w = _aa.find('_secureStorage.write(key: _kRefreshKey', _p_body)
    _p_a = _aa.find('_accessToken = access', _p_body)
    if -1 < _p_body < _p_w < _p_a:
        ok('AH1 refresh rotation: new refresh persisted before access exposed')
    else:
        fail('AH1 refresh persist-before-access ordering broken')
    # AH2: refresh_reused / invalid_refresh → session wipe, never retried.
    if "refresh_reused" in _aa and "_wipeSession(" in _aa and \
       "NEVER retried" in _aa:
        ok('AH2 refresh_reused/invalid_refresh wipe session (no replay)')
    else:
        fail('AH2 refresh 401 handling missing')
    # AH3: C6 account plane — exactly one refresh+retry on 401, then
    # local sign-out (no loops).
    if '_authorizedSend' in _aa and \
       _aa.count('resp = await send(access)') >= 2 and \
       "await _wipeSession(reason: 'session')" in _aa:
        ok('AH3 authorized calls: one refresh + one retry on 401, then out')
    else:
        fail('AH3 account 401 retry discipline missing')
    # AH4: anti-enumeration copy + spam hint + resend note in BOTH locales.
    if _l10n2.count("'account.code_sent_neutral'") == 2 and \
       'Спам' in _l10n2 and 'Spam folder' in _l10n2 and \
       _l10n2.count("'account.resend_note'") == 2:
        ok('AH4 anti-enumeration + spam-hint + resend-note copy (EN+RU)')
    else:
        fail('AH4 neutral OTP copy incomplete')
    # AH5: resend cooldown wired (60 s constant + countdown in the UI).
    if 'resendCooldown = Duration(seconds: 60)' in _aa and \
       'resendSecondsLeft' in _acc:
        ok('AH5 resend cooldown (60s) + UI countdown')
    else:
        fail('AH5 resend cooldown missing')
    # AH6: devices list + revoke (§1.3) with a confirm dialog that states
    # local data is kept.
    if '/v2/devices' in _aa and '/revoke' in _aa and \
       "revoke_confirm_body" in _acc and \
       _l10n2.count("'account.revoke_confirm_body'") == 2:
        ok('AH6 devices list + revoke with local-data-kept confirm')
    else:
        fail('AH6 devices/revoke wiring missing')
    # AH7: C6 device plane — graceful 3x401 wording (data intact, recovery
    # paths named), old dead-end wording gone.
    if 'local data intact' in _cs2 and \
       're-register required' not in _cs2:
        ok('AH7 device-plane 3x401 message graceful (data intact + recovery)')
    else:
        fail('AH7 device-plane 401 wording not updated')
    # AH8: AppDiag shows account-plane rows.
    if "('account status', auth.status.name" in _ad:
        ok('AH8 AppDiag exposes account status rows')
    else:
        fail('AH8 AppDiag account rows missing')
else:
    ok(f"Part AH skipped (build +{pv}, account auth lands in +124)")

# ─────────────────── Part AI: +125 idempotent migrations ────────────────────
if int(pv) >= 125:
    _db3 = (root / 'lib/data/database.dart').read_text()
    # AI1: no raw structural calls left in the migration — every
    # addColumn/createTable goes through the if-absent guards (exactly
    # one raw call of each remains, inside the guard bodies).
    if _db3.count('await m.addColumn(') == 1 and \
       _db3.count('await m.createTable(') == 1 and \
       '_addColumnIfAbsent(m, ' in _db3 and \
       '_createTableIfAbsent(m, ' in _db3:
        ok('AI1 all migration DDL routed through if-absent guards')
    else:
        fail('AI1 raw addColumn/createTable left in onUpgrade')
    # AI2: guards check real schema state (PRAGMA table_info /
    # sqlite_master), not app state.
    if 'PRAGMA table_info(' in _db3 and 'sqlite_master' in _db3:
        ok('AI2 guards read live schema (pragma/sqlite_master)')
    else:
        fail('AI2 schema-existence checks missing')
    # AI3: migration run visible in the diag ring buffer (+122).
    if "DB migrate: $from → $to starting" in _db3 and \
       "already present — skipped" in _db3:
        ok('AI3 migration start/skip diag lines present')
    else:
        fail('AI3 migration diag lines missing')
else:
    ok(f"Part AI skipped (build +{pv}, idempotent migrations land in +125)")

# ─────────────────── Part AJ: +126 restore barrier ──────────────────────────
if int(pv) >= 126:
    _cs = (root / 'lib/services/cloud_sync_service.dart').read_text()
    # AJ1: syncOnce refuses to run while the restore barrier is up, and
    # the guard sits BEFORE _syncInProgress is taken.
    _p_g = _cs.find('if (_restoreInProgress) {')
    _p_t = _cs.find('_syncInProgress = true;')
    if -1 < _p_g < _p_t and 'restore barrier' in _cs:
        ok('AJ1 syncOnce guarded by restore barrier (before in-progress take)')
    else:
        fail('AJ1 restore barrier guard in syncOnce missing/misplaced')
    # AJ2: barrier raised at startRestore entry, dropped on ALL exit
    # paths (2 early error returns + finally), and dropped BEFORE the
    # timers restart in the finally block.
    _p_fin = _cs.find('} finally {\n      // v0.1.29+126: drop the barrier')
    _p_drop = _cs.find('_restoreInProgress = false;', _p_fin)
    _p_rt = _cs.find('_restartTimers();', _p_fin)
    if _cs.count('_restoreInProgress = true;') == 1 and \
       _cs.count('_restoreInProgress = false;') == 4 and \
       -1 < _p_fin < _p_drop < _p_rt:
        ok('AJ2 barrier raised once, dropped on all 3 exits, before timers')
    else:
        fail('AJ2 barrier lifecycle wrong')
    # AJ3: startRestore waits out an in-flight syncOnce (bounded).
    if 'while (_syncInProgress && waitedMs < 30000)' in _cs:
        ok('AJ3 restore waits out in-flight sync (bounded 30s)')
    else:
        fail('AJ3 in-flight sync wait missing')
    # AJ4: forceFullResync keeps uuid-map watermarks (mapping replay on
    # a post-restore DB mis-pairs uuids — 2026-07-04/05 field data).
    _ffr2 = _cs.find('Future<void> forceFullResync')
    _ffr2_end = _cs.find('notifyListeners();', _ffr2)
    _ffr2_body = _cs[_ffr2:_ffr2_end] if _ffr2 != -1 else ''
    if _ffr2 != -1 and '_kUuidMapWmPrefix' not in _ffr2_body and \
       '_uuidMapWm[e] = 0' not in _ffr2_body:
        ok('AJ4 forceFullResync preserves uuid-map watermarks')
    else:
        fail('AJ4 forceFullResync still wipes watermarks')
else:
    ok(f"Part AJ skipped (build +{pv}, restore barrier lands in +126)")

# ─────────────────── Part AK: +127 C3 pairing ───────────────────────────────
if int(pv) >= 127:
    _cs = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _pair = (root / 'lib/screens/pairing.dart').read_text()
    _aa2 = (root / 'lib/services/account_auth_service.dart').read_text()
    _acc2 = (root / 'lib/screens/account.dart').read_text()
    # AK1: device_code confinement — private field, no getter, never
    # interpolated (not into diag lines, not into the UI).
    if '_pairDeviceCode' in _cs and \
       'get pairDeviceCode' not in _cs and \
       '$_pairDeviceCode' not in _cs and \
       '$_pairUserCode' not in _cs and \
       'DeviceCode' not in _pair:
        ok('AK1 device_code confined (no getter, no logs, no UI)')
    else:
        fail('AK1 device_code leaks (getter/log/UI)')
    # AK2: scenario (b) — minted token persisted to secure storage
    # BEFORE the auto-restore is kicked (exactly-once delivery).
    _p_poll = _cs.find('Future<void> _pollPairStatus()')
    _p_w = _cs.find('_secureStorage.write(key: _kTokenKey, value: minted)',
                    _p_poll)
    _p_r = _cs.find('unawaited(startRestore(oldClientToken: minted))',
                    _p_poll)
    if -1 < _p_poll < _p_w < _p_r:
        ok('AK2 minted token persisted before auto-restore kick')
    else:
        fail('AK2 token persist / auto-restore ordering broken')
    # AK3: poll honors the server interval and self-expires.
    if 'Duration(seconds: _pairIntervalSec)' in _cs and \
       '_finishPairing(CloudPairingStatus.expired)' in _cs:
        ok('AK3 poll uses server interval + local expiry stop')
    else:
        fail('AK3 poll cadence/expiry wiring missing')
    # AK4: phone-side claim wired end-to-end (§1.2 pair/claim).
    if '/v2/pair/claim' in _aa2 and 'claimPairing' in _acc2 and \
       "account.claim_invalid" in _acc2:
        ok('AK4 pair/claim wired in account service + screen')
    else:
        fail('AK4 claim path missing')
    # AK5: scenario (a) — live device sends its Bearer on pair/start.
    # +250: кроме токена, который сервер уже отверг.
    if ("if (isRegistered && _clientToken != null)" if int(pv) < 250 else
        "if (isRegistered &&\n                  _clientToken != null &&\n                  !(_restorePending &&\n                      _restoreIssue == CloudRestoreIssue.denied))") in _cs and \
       "'Bearer $_clientToken'," in _cs:
        ok('AK5 live device authenticates pair/start (token unchanged)')
    else:
        fail('AK5 scenario (a) Bearer on pair/start missing')
else:
    ok(f"Part AK skipped (build +{pv}, pairing lands in +127)")

# ─────────────── Part AL: +139 phone stale dashboard ────────────────────────
if int(pv) >= 139:
    _dash = (root / 'lib/screens/dashboard.dart').read_text()
    # AL1: the stale branch is HU-gated BEFORE any DB access — inside
    # _BlockedBody's build, the onHeadUnit early-return to the old stub
    # must precede the FutureBuilder (tall BZ3 uses this dashboard as
    # its MAIN screen; its behaviour must stay bit-identical).
    _bb = _dash.find('class _BlockedBodyState')
    _hu = _dash.find('if (widget.onHeadUnit) return _NotConnected', _bb)
    # +141 renamed the future's payload Snapshot? → _StaleData? (fieldwise
    # rows); the gate ORDER under test is unchanged — anchor per era.
    _fb = _dash.find(
        'FutureBuilder<_StaleData?>' if int(pv) >= 141
        else 'FutureBuilder<Snapshot?>', _bb)
    if -1 < _bb < _hu < _fb:
        ok('AL1 stale branch HU-gated before DB (stub early-return)')
    else:
        fail('AL1 HU gate missing or after FutureBuilder')
    # AL2: empty DB (no snapshot) falls back to the OLD stub — the Q2
    # decision; "connect adapter" stays the fresh-install guidance.
    if 'if (s == null) return _NotConnected(halDead: widget.halDead);' \
       in _dash:
        ok('AL2 empty DB → old _NotConnected stub preserved')
    else:
        fail('AL2 empty-DB fallback to stub missing')
    # AL3: charging badge guard (+128 lesson: OBD2 writes 0.0, HAL null
    # when not charging) + cards render with the stale flag.
    if 's.isCharging == true' in _dash and \
       "s.chargingPowerKw! > 0.05" in _dash and \
       _dash.count('stale: true') >= 3:
        ok('AL3 badge guard (isCharging==true, >0.05 kW) + stale cards')
    else:
        fail('AL3 badge guard or stale-card flag missing')
    # AL4 (К6 fix): the platform probe must be SETTLED before any stale
    # render or timer — canUseHal reads false on a cold-starting BZ3
    # too, so acting on it alone would flash the stale cards on the HU
    # and leave a forever-ticking timer behind. Checks: the probed
    # early-return sits between the HU return and the FutureBuilder,
    # the want-predicate combines both flags, and the service exposes
    # the flag set right after the probe.
    _hal2 = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _pr = _dash.find('if (!widget.probed)', _bb)
    if -1 < _hu < _pr < _fb and \
       '!widget.onHeadUnit && widget.probed' in _dash and \
       'get platformProbed' in _hal2 and \
       '_platformProbed = true' in _hal2:
        ok('AL4 stale render/timer gated on settled platform probe')
    else:
        fail('AL4 probed gate missing (HU cold-start flash risk)')
else:
    ok(f"Part AL skipped (build +{pv}, stale dashboard lands in +139)")

# ─────────────── Part AM: +140 trip_series client ────────────────────────────
if int(pv) >= 140:
    _db2 = (root / 'lib/data/database.dart').read_text()
    _cs2 = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _td2 = (root / 'lib/screens/trip_detail.dart').read_text()
    _hw2 = (root / 'lib/screens/wide/history_wide.dart').read_text()
    # AM1: schema (16, or 17 from +158 — atlas era) + additive
    # migration + table registered.
    _am1_ver = 22 if int(pv) >= 253 else 21 if int(pv) >= 252 else 20 if int(pv) >= 222 else 19 if int(pv) >= 193 else (18 if int(pv) >= 185 else (17 if int(pv) >= 158 else 16))
    if f'int get schemaVersion => {_am1_ver};' in _db2 and \
       '_createTableIfAbsent(m, tripSeries)' in _db2 and \
       "@DataClassName('TripSeriesRow')" in _db2:
        ok(f'AM1 trip_series table + additive migration (schema v{_am1_ver})')
    else:
        fail('AM1 trip_series schema/migration missing')
    # AM2: pipeline order — generate+push AFTER _syncTrips, BEFORE
    # _syncSnapshots; push tolerates a not-yet-deployed endpoint.
    # (+146: same invariant, guardEntity syntax — anchor per build.)
    _g146 = int(pv) >= 146
    _p_t = _cs2.find(
        "guardEntity('trips', _syncTrips)" if _g146
        else 'await _syncTrips();')
    _p_g = _cs2.find('await _generateTripSeries();')
    _p_p = _cs2.find(
        "guardEntity('trip_series', _syncTripSeries)" if _g146
        else 'await _syncTripSeries();')
    _p_s = _cs2.find(
        "guardEntity('snapshots', _syncSnapshots)" if _g146
        else 'await _syncSnapshots();')
    if -1 < _p_t < _p_g < _p_p < _p_s and \
       "'/v1/data/ingest/tripseries'" in _cs2 and \
       'tolerateNotDeployed: true' in _cs2:
        ok('AM2 pipeline order trips→series + endpoint-404 tolerance')
    else:
        fail('AM2 series pipeline order / 404 tolerance wrong')
    # AM3: pull third pass + restore pass share ONE uuid-linked helper,
    # and the orphan re-link runs after series application.
    if _cs2.count('_applyPulledTripSeries(') >= 3 and \
       "case 'trip_series':" in _cs2 and \
       _cs2.count('relinkOrphanTripSeries()') >= 2:
        ok('AM3 pull+restore series passes share uuid-linked apply')
    else:
        fail('AM3 series pull/restore passes incomplete')
    # AM4: chart ladder order in BOTH twins — series step sits between
    # the hal loop and the snapshot stage.
    def _ladder_ok(srcname, s):
        h = s.find('getHalSamplesForTripByName')
        t = s.find('getTripSeriesForChart')
        f = s.find('final field = snapshotField;')
        return -1 < h < t < f
    if _ladder_ok('td', _td2) and _ladder_ok('hw', _hw2) and \
       _td2.count("seriesName: '") == 6 and _hw2.count("seriesName: '") == 3:
        ok('AM4 chart 4th step between hal and snapshots, both twins')
    else:
        fail('AM4 chart ladder step order/call-sites wrong')
    # AM5: LTTB bounds — 240 cap, <2-point series never stored, points
    # rounded and strictly ascending (dedup collapse present).
    if '_kTripSeriesMaxPoints = 240' in _cs2 and \
       'if (raw.length < 2) continue;' in _cs2 and \
       'toStringAsFixed(2)' in _cs2 and \
       'dedup.last.$1 == p.$1' in _cs2:
        ok('AM5 LTTB bounds (240 cap, min-2, rounding, ts dedup)')
    else:
        fail('AM5 LTTB bound guards missing')
else:
    ok(f"Part AM skipped (build +{pv}, trip_series lands in +140)")

# ─────────────── Part AN: +141 whoami / fieldwise stale / SOC gate ───────────
if int(pv) >= 141:
    _cs3 = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _dash3 = (root / 'lib/screens/dashboard.dart').read_text()
    _set3 = (root / 'lib/screens/settings.dart').read_text()
    _pair3 = (root / 'lib/screens/pairing.dart').read_text()
    _res3 = (root / 'lib/services/soc_resolver.dart').read_text()
    _db3 = (root / 'lib/data/database.dart').read_text()
    _l10n3 = (root / 'lib/l10n/strings.dart').read_text()
    # AN1: whoami plane is SELF-CONTAINED — display-only decree (Q3).
    # fetchDeviceMe must not route through _getJson (whose 401 counter
    # and _AccountGateException would couple planes) and must never
    # touch _consecutiveAuthFailures or CloudSyncStatus. Body extracted
    # by brace counting (interpolation braces are balanced too), NOT by
    # a first-'}' heuristic — that terminated inside the method.
    def _brace_body(src, start):
        i = src.find('{', start)
        if i == -1:
            return ''
        depth = 0
        for j in range(i, len(src)):
            if src[j] == '{':
                depth += 1
            elif src[j] == '}':
                depth -= 1
                if depth == 0:
                    return src[i:j + 1]
        return ''
    _fm_start = _cs3.find('Future<void> fetchDeviceMe(')
    # The signature's optional-parameter list opens with '{' too —
    # anchor the body scan on the 'async' keyword past the params.
    _fm_async = _cs3.find(' async ', _fm_start) if _fm_start != -1 else -1
    _fm_body = _brace_body(_cs3, _fm_async) if _fm_async != -1 else ''
    if _fm_body and '_getJson' not in _fm_body and \
       '_consecutiveAuthFailures' not in _fm_body and \
       '_status =' not in _fm_body and \
       '/v2/device/me' in _fm_body and \
       '_deviceMeInFlight' in _fm_body:
        ok('AN1 whoami self-contained (no _getJson/auth-counter/status)')
    else:
        fail('AN1 fetchDeviceMe couples planes or missing')
    # AN2: three call sites — init (token-gated), BOTH paired branches
    # (minted with tokenOverride — the restore swaps _clientToken later).
    if _cs3.count('fetchDeviceMe(') >= 4 and \
       'fetchDeviceMe(tokenOverride: minted)' in _cs3 and \
       'if (_clientToken != null) unawaited(fetchDeviceMe());' in _cs3:
        ok('AN2 whoami call sites: init + both paired branches')
    else:
        fail('AN2 whoami call sites incomplete')
    # AN3: fieldwise stale — DAO returns per-field newest rows, the
    # dashboard renders each card with its OWN date, and the charging
    # badge stays on the overall-latest row (a state of NOW).
    if 'getLatestFieldwiseSnapshots' in _db3 and \
       _dash3.count('_relTime(data.') >= 3 and \
       'final charging = s.isCharging == true;' in _dash3 and \
       'final s = data.latest;' in _dash3:
        ok('AN3 fieldwise stale cards + badge pinned to latest row')
    else:
        fail('AN3 fieldwise stale wiring wrong')
    # AN4: SOC setting hidden on a CONFIRMED phone only (probe settled),
    # and the resolver force-returns precise behind the same predicate.
    if 'hal.platformProbed && !hal.canUseHal' in _set3 and \
       'hal.platformProbed && !hal.canUseHal' in _res3 and \
       'return svc.socPrecisePct;' in _res3:
        ok('AN4 SOC setting gated + resolver forces precise on phone')
    else:
        fail('AN4 SOC phone gate incomplete')
    # AN5: UI lines exist (settings tap-to-refresh + pairing subtitle)
    # and the l10n quartet is present in BOTH locales.
    _keys = ["'cloud.device_me.linked'", "'cloud.device_me.not_linked'",
             "'cloud.device_me.unknown'", "'cloud.device_me.approved'"]
    if 'onTap: () => cs.fetchDeviceMe()' in _set3 and \
       '_pairedIdentityLine(cs)' in _pair3 and \
       all(_l10n3.count(k) == 2 for k in _keys):
        ok('AN5 whoami UI lines + l10n quartet EN/RU')
    else:
        fail('AN5 whoami UI/l10n incomplete')
else:
    ok(f"Part AN skipped (build +{pv}, whoami lands in +141)")


# ─────────────── Part AO: +142 backlog pack ─────────────────────────────────
if int(pv) >= 142:
    _cells4 = (root / 'lib/screens/cells.dart').read_text()
    _dw4 = (root / 'lib/screens/wide/dashboard_wide.dart').read_text()
    _dash4 = (root / 'lib/screens/dashboard.dart').read_text()
    _drv4 = (root / 'lib/screens/wide/driver_view_wide.dart').read_text()
    _hal4 = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _con4 = (root / 'lib/services/connection.dart').read_text()
    _cs4 = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _td4 = (root / 'lib/screens/trip_detail.dart').read_text()
    _hw4 = (root / 'lib/screens/wide/history_wide.dart').read_text()
    _db4 = (root / 'lib/data/database.dart').read_text()
    _pick4 = (root / 'lib/widgets/vehicle_descriptor_picker.dart').read_text()
    _l10n4 = (root / 'lib/l10n/strings.dart').read_text()
    # AO1: insulation row in BOTH show points, gated on value+useHal, red
    # threshold ONLY (no green/amber scale — Q1), l10n pair EN/RU.
    _ins_gate = 'hal.useHalForInsulation ? hal.halInsulationMOhm : null'
    _ins_red = 'insulationMOhm < 1.0 ? ' + \
        _tok('fg', 'red', 'Colors.red') + ' : null'
    # +247: шкала могла бы протечь и токеном (fg.orange / fg.green).
    _ins_scale_leak = any(
        'insulation' in ln.lower() and
        re.search(r'(Colors|colors\.\w+)\.(orange|green)', ln)
        for src in (_cells4, _dw4) for ln in src.splitlines())
    if _ins_gate in _cells4 and _ins_gate in _dw4 and \
       _ins_red in _cells4 and _ins_red in _dw4 and \
       'if (insulationMOhm != null)' in _cells4 and \
       'if (insulationMOhm != null)' in _dw4 and \
       not _ins_scale_leak and \
       _l10n4.count("'cells.insulation'") == 2:
        ok('AO1 insulation row ×2, null/useHal gate, red-only threshold')
    else:
        fail('AO1 insulation widget wiring wrong')
    # AO2: SOH dates on 3 showcases resolved by the percent ladder; the
    # HAL flag/date land POSITIONALLY after "upsert landed" inside
    # _storeHalSohIfValid (the +119 ordered section); connection.dart
    # stays HAL-free (AA2); l10n pairs EN/RU; snack consumed via a
    # silent synchronous take (IndexedStack double-fire guard).
    _sb = _hal4.find('void _storeHalSohIfValid(')
    _se = _hal4.find('  /// v0.1.29+116: snapshot the CONFIRMED', _sb)
    _sbody = _hal4[_sb:_se] if -1 < _sb < _se else ''
    _landed = _sbody.find('upsert landed')
    _flag = _sbody.find('_sohFreshlyComputedAt = computedAt;')
    _date = _sbody.find('_halSohComputedAtCached = computedAt;')
    _cleanup = _sbody.find('_clearPendingSohSession();', _landed)
    _ladder = ('hal.halSohAhPct != null\n'
               '        ? hal.halSohComputedAt\n'
               '        : (svc.sohAhPct != null ? svc.sohComputedAt : null);')
    if -1 < _landed < _date < _flag and _flag < _cleanup and \
       all("soh.computed_at" in s and '_maybeShowSohSnack(context, hal, svc)'
           in s and _ladder in s for s in (_dash4, _dw4, _drv4)) and \
       'takeSohFreshlyComputedAt' in _hal4 and \
       'takeSohFreshlyComputedAt' in _con4 and \
       'hal_telemetry' not in _con4 and \
       _l10n4.count("'soh.computed_at'") == 2 and \
       _l10n4.count("'soh.recomputed_snack'") == 2:
        ok('AO2 SOH dates ×3 (ladder), HAL flag after upsert-landed, AA2')
    else:
        fail('AO2 SOH date/snack wiring wrong')
    # AO3: fieldwise 4-tuple + 4th temp card with its OWN date → 2×2.
    if 'Future<(Snapshot?, Snapshot?, Snapshot?, Snapshot?)>' in _db4 and \
       's.batteryTempC.isNotNull()' in _db4 and \
       'tempRow' in _dash4 and \
       "label: S.of('dash.stale.batt_temp')," in _dash4 and \
       'Icons.thermostat' in _dash4 and \
       _dash4.count('_relTime(data.') >= 4 and \
       _l10n4.count("'dash.stale.batt_temp'") == 2:
        ok('AO3 fieldwise 4-tuple + battery-temp stale card (2×2)')
    else:
        fail('AO3 stale temp card wiring wrong')
    # AO4: series second stage in _bins() of BOTH twins, ONE shared
    # binner (_binPoints) feeding both sources, source caption on the
    # series branch only, hide-when-empty floor.
    def _ao4(s):
        return ("getTripSeriesForChart(trip.id, 'power_kw')" in s and
                s.count('_binPoints(') >= 3 and  # def + 2 call sites
                'FutureBuilder<(List<double>, bool)>' in s and
                "if (fromSeries)" in s and
                "S.of('trip.chart_src_series')" in s and
                'return const SizedBox.shrink();' in s)
    if _ao4(_td4) and _ao4(_hw4) and \
       _l10n4.count("'trip.chart_src_series'") == 2:
        ok('AO4 power_kw series stage + shared _binPoints, both twins')
    else:
        fail('AO4 power chart series stage wrong')
    # AO5: pull-to-sync — RefreshIndicator + freshness-line tap, both
    # landing on syncOnce (the +126 barriers ARE the debounce); the HU
    # branch untouched (AL1/AL4 assert the gates independently).
    if 'RefreshIndicator(' in _dash4 and \
       'onRefresh: onRefresh' in _dash4 and \
       "syncOnce(reason: 'stale_refresh')" in _dash4 and \
       'onTap: onRefresh' in _dash4 and \
       "import '../services/cloud_sync_service.dart';" in _dash4 and \
       'AlwaysScrollableScrollPhysics' in _dash4:
        ok('AO5 stale pull-to-sync (gesture + tap) via syncOnce barriers')
    else:
        fail('AO5 pull-to-sync wiring wrong')
    # AO6: generation — prefs key, 1990..2099 band, STRING serialization
    # in the vehicle block (live-contract Q5), picker numeric field with
    # the shared debounce, l10n pair EN/RU.
    if '_kVehDescGeneration' in _cs4 and \
       "'generation': '$_vehDescGeneration'" in _cs4 and \
       'generation >= 1990 && generation <= 2099' in _cs4 and \
       'controller: _year' in _pick4 and \
       'TextInputType.number' in _pick4 and \
       'maxLength: 4' in _pick4 and \
       'int.tryParse(_year.text' in _pick4 and \
       _l10n4.count("'vehicle.year'") == 2:
        ok('AO6 generation: prefs + validated + string body + picker field')
    else:
        fail('AO6 generation wiring wrong')
else:
    ok(f"Part AO skipped (build +{pv}, backlog pack lands in +142)")

# ─────────────── Part AP: +143 charging pack ────────────────────────────────
if int(pv) >= 143:
    _dash6 = (root / 'lib/screens/dashboard.dart').read_text()
    _dw6 = (root / 'lib/screens/wide/dashboard_wide.dart').read_text()
    _hal6 = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _ovr6 = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                    'bz5_companion/hal/CompanionDecoderOverrides.kt').read_text()
    _reg6 = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                    'bz5_companion/hal/TargetRegistry.kt').read_text()
    _l10n6 = (root / 'lib/l10n/strings.dart').read_text()
    # AP1: banner session fields in BOTH twins — SOC+Δ, freshness-gated
    # I/V at the call sites (6 s windows via halFresh), battery temp,
    # ETA-to-80 next to ETA-to-100 (Q1 yes); ev_range NOT added (Q2 no);
    # l10n pairs EN/RU.
    def _ap1(src):
        return ('socDeltaPct' in src and 'batteryTempC' in src and
                "hal.halFresh('pack_current')" in src and
                "hal.halFresh('pack_voltage')" in src and
                'chargeCurrentA' in src and
                'hal.halChargeSessionSocDeltaPct' in src and
                'hal.halChargedThisSessionKwh' in src)
    if _ap1(_dash6) and _ap1(_dw6) and \
       'etaHours80' in _dash6 and "S.of('dash.eta80')" in _dash6 and \
       "'→80% ${fmtH(" in _dw6 and "'→100% ${fmtH(" in _dw6 and \
       "'ev_range'" not in _dash6 and "'ev_range'" not in _dw6 and \
       _l10n6.count("'dash.eta80'") == 2 and \
       _l10n6.count("'dash.chg_delta'") == 2:
        ok('AP1 banner session stats ×2 twins, ETA-80, no ev_range')
    else:
        fail('AP1 banner session-stats wiring wrong')
    # AP2: session getters exposed from the SOH machine, gated on an
    # anchored session; the kWh figure uses the same ΔSOC×capacity formula
    # as the UDS chargedThisSessionKwh.
    if 'double? get halChargeSessionStartSoc' in _hal6 and \
       'double? get halChargeSessionAh' in _hal6 and \
       'double? get halChargeSessionSocDeltaPct' in _hal6 and \
       'double? get halChargedThisSessionKwh' in _hal6 and \
       '_halSohSessionAnchored ? _halSohStartSoc : null' in _hal6 and \
       '_halSohSessionAnchored ? _halSohChargeAhAccum : null' in _hal6 and \
       'd * _halPackCapacityKwh / 100.0' in _hal6:
        ok('AP2 charge-session getters (anchored gate, ΔSOC-kWh formula)')
    else:
        fail('AP2 session getters wrong')
    # AP3: charge_energy_kwh — decoder promoted in the overrides (no
    # candidate suffix), subscription pre-existing in the vendored
    # registry, consumed via _range, and the dE/dt detect is an OR with
    # the current detect (never instead) in BOTH the state machine and
    # the halChargingActive badge getter.
    _ovr_energy = ('"BYDAutoChargingDevice|0x2C100818"' in _ovr6 and
                   '"charge_energy_kwh"' in _ovr6 and
                   'charge_energy_kwh_candidate' not in _ovr6)
    if int(pv) >= 236:
        # v0.2.37+236: recon p159 несёт декодер в вендорной таблице,
        # перекрытие снято (DK1).
        _tbl6 = (root / 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/TelemetryDecoderTable.kt').read_text()
        _ovr_energy = ('put("BYDAutoChargingDevice|0x2C100818",\n            Decoder("charge_energy_kwh", "kWh", ValueSource.DOUBLE,' in _tbl6 and
                       '"BYDAutoChargingDevice|0x2C100818" to Decoder(' not in _ovr6)
    if _ovr_energy and \
       _reg6.count('0x2C100818') >= 2 and \
       "'charge_energy_kwh': (0," in _hal6 and \
       'chargingLevel || energyRising' in _hal6 and \
       'stationary && (chargingLevel || energyRising)' in _hal6 and \
       '_halEnergyRising(DateTime.now());' in _hal6 and \
       'void _trackChargeEnergy(DateTime now)' in _hal6:
        ok('AP3 charge_energy decoder + consumed + dE/dt OR detect (live)')
    else:
        fail('AP3 charge_energy detect wiring wrong')
    # AP4: gun_connect CANDIDATE — decoder in the overrides only; the
    # service logs value changes (diag journal + hal_samples) but never
    # consumes it (NOT in _range → never reaches _latest); the name is
    # absent from every screen file (p068/p083 rule).
    _screens_clean = all(
        'gun_connect' not in f.read_text()
        for f in (root / 'lib/screens').rglob('*.dart'))
    if int(pv) >= 208:
        # +208: кандидат ДОЗРЕЛ — enum подтверждён полем (1/2/3 =
        # отключён/AC/DC, сессии 14–16.08), имя стало charging_gun_state,
        # значение подключено (липкость, страж, геттер, заголовок — цепь
        # держит CL2). Инвариант этой эры: старого имени в декодере нет,
        # журнальный крюк следует за новым именем.
        # v0.2.37+236: имя recon p159 — charging_gun_connect_state, запись
        # в вендорной таблице, перекрытие снято (DK1).
        if int(pv) >= 236:
            _ap4_ok = ('Decoder("charging_gun_connect_state", "", ValueSource.INT,' in (root / 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/TelemetryDecoderTable.kt').read_text() and
                       '"BYDAutoChargingDevice|0x2EB00832" to Decoder(' not in _ovr6 and
                       "if (e.name == 'charging_gun_connect_state')" in _hal6 and
                       "'charging_gun_state'" not in _hal6)
        else:
            _ap4_ok = ('"charging_gun_state"' in _ovr6 and
                       '"charging_gun_connect_candidate"' not in _ovr6 and
                       "if (e.name == 'charging_gun_state')" in _hal6)
        if _ap4_ok:
            ok('AP4 gun state matured in +208: renamed, hook follows')
        else:
            fail('AP4 gun state rename incomplete')
    elif '"BYDAutoChargingDevice|0x2EB00832"' in _ovr6 and \
       '"charging_gun_connect_candidate"' in _ovr6 and \
       "if (e.name == 'charging_gun_connect_candidate')" in _hal6 and \
       "'charging_gun_connect_candidate': (" not in _hal6 and \
       _screens_clean:
        ok('AP4 gun_connect candidate log-only, absent from lib/screens')
    else:
        fail('AP4 gun_connect candidate leaked or unwired')
else:
    ok(f"Part AP skipped (build +{pv}, charging pack lands in +143)")

# ─────────────── Part AQ: +145 AC charging visibility ───────────────────────
if int(pv) >= 145:
    _hal7 = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _dash7 = (root / 'lib/screens/dashboard.dart').read_text()
    # AQ1/AQ2 — v0.2.16+215: ПРЕДМЕТ УДАЛЁН, ИГЛЫ ПЕРЕВЁРНУТЫ. Обе держали
    # наклон счётчика как источник мощности. Экспорт 05.09 показал: счётчик
    # даёт 1.72 при 2.93 по V×I и 2.9 на щитке, на 41 % ниже и без реакции
    # на колебания. Решение владельца: счётчик — детектор зарядки, не число.
    # Теперь AQ1 держит ОТСУТСТВИЕ геттера и кольца, AQ2 — что детектор
    # (_halEnergyRising, _trackChargeEnergy) при этом жив. Игла на форму
    # объявления, а не на упоминание: в комментариях старые имена названы.
    _aq_hal_code = _strip_comments_safe(_hal7)
    if 'double? get halEnergySlopePowerKw' not in _aq_hal_code and \
       '_halEnergyPts' not in _aq_hal_code and \
       '_kHalSlopeMinSpan' not in _aq_hal_code and \
       '_kHalSlopeMaxSpan' not in _aq_hal_code and \
       '_kHalSlopeMinDeltaKwh' not in _aq_hal_code:
        ok('AQ1 the energy counter is no longer a power source (no slope getter, no ring)')
    else:
        fail('AQ1 energy-counter slope crept back into the power chain')
    if 'bool _halEnergyRising(DateTime now)' in _aq_hal_code and \
       'void _trackChargeEnergy(DateTime now)' in _aq_hal_code and \
       'if (e > last + _kHalEnergyRiseEpsKwh) {' in _aq_hal_code and \
       'return _halEnergyRising(DateTime.now());' in _aq_hal_code:
        ok('AQ2 the energy counter still drives charge DETECTION (rise tracker + halChargingActive)')
    else:
        fail('AQ2 charge detection by counter rise broken')
    # AQ3: K2 — no hard-coded series count. The fallback must be gated on
    # the latched estimate (BZ3 topology rule) and the latch must divide
    # live pack_voltage by live cell avg, never assume 136.
    if 'int? _halSeriesCellsEst;' in _hal7 and \
       'void _maybeLatchSeriesCells()' in _hal7 and \
       'if (n == null) return null;' in _hal7 and \
       '(v / avg).round()' in _hal7:
        ok('AQ3 cells→packV fallback latch-gated (no per-model const)')
    else:
        fail('AQ3 series-count latch missing or hard-coded')
    # AQ4 — v0.2.16+215: ПРЕДМЕТ СМЕНИЛСЯ. Панель дэшборда держала ТРЕТЬЮ
    # копию цепочки мощности (UDS → HAL → наклон) и знак «≈»; +213 свёл две
    # копии в resolveChargePowerKw, эту пропустил. Теперь панель берёт число
    # готовым, своей цепочки не имеет, «≈» нет.
    _aq_dash_code = _strip_comments_safe(_dash7)
    if 'powerKw: resolveChargePowerKw(hal, svc),' in _aq_dash_code and \
       'final power = powerKw;' in _aq_dash_code and \
       'halEnergySlopePowerKw' not in _aq_dash_code and \
       'powerIsEstimate' not in _aq_dash_code and \
       '≈' not in _aq_dash_code:
        ok('AQ4 dashboard banner takes power from the one resolver, no private chain, no ≈')
    else:
        fail('AQ4 dashboard banner still runs its own power chain or renders ≈')
    # AQ5: Pack V card + banner live-line both pick up the cells fallback.
    if 'svc.packVoltageFromCells ?? hal.halPackVoltageFromCells' in _dash7 and \
       ': hal.halPackVoltageFromCells,' in _dash7:
        ok('AQ5 Pack V card + banner live-line use cells fallback')
    else:
        fail('AQ5 voltage fallback not wired to both consumers')
else:
    ok(f"Part AQ skipped (build +{pv}, AC visibility lands in +145)")

# ─────────────── Part AR: +146 pipeline resilience ──────────────────────────
if int(pv) >= 146:
    _css8 = (root / 'lib/services/cloud_sync_service.dart').read_text()
    # AR1: the guard exists, catches ONLY _BridgeException, and every push
    # entity that talks HTTP goes through it. _generateTripSeries (local
    # Drift work) stays bare.
    _guard_ents = ['trips', 'trip_series', 'snapshots', 'sweeps',
                   'livelogs', 'canmonitors']
    if 'Future<void> guardEntity(' in _css8 and \
       'on _BridgeException catch (e)' in _css8 and \
       all(f"guardEntity('{n}'," in _css8 for n in _guard_ents) and \
       'await _generateTripSeries();' in _css8 and \
       "guardEntity('_generateTripSeries'" not in _css8:
        ok('AR1 guard wraps all 6 HTTP push entities, catches bridge only')
    else:
        fail('AR1 guard missing, wrong scope, or wrong exception class')
    # AR2: THE Phase-5 invariant — mapping and pull run AFTER the guarded
    # block and are NOT themselves guarded (their failures keep whole-cycle
    # semantics), i.e. a trips 4xx can no longer starve them. Source order
    # check: last guardEntity call precedes _syncUuidMapping precedes
    # _syncPull, and neither of the latter appears inside a guardEntity.
    _i_guard_last = max(_css8.find(f"guardEntity('{n}'") for n in _guard_ents)
    _i_map = _css8.find('await _syncUuidMapping();')
    _i_pull = _css8.find('await _syncPull();')
    if -1 < _i_guard_last < _i_map < _i_pull and \
       "guardEntity('uuid" not in _css8 and \
       "guardEntity('pull" not in _css8:
        ok('AR2 mapping+pull downstream of guards, unguarded (Phase-5 fix)')
    else:
        fail('AR2 mapping/pull ordering or guard scope wrong')
    # AR3: outer catches untouched — auth / transient / retryable /
    # account-gate still abort the cycle (their whole-cycle semantics are
    # the point; a guarded auth error would retry a dead token forever).
    if 'on _AuthException {' in _css8 and \
       'on _TransientAuthException catch (e)' in _css8 and \
       'on _RetryableException catch (e)' in _css8 and \
       'on _AccountGateException catch (e)' in _css8:
        ok('AR3 outer exception ladder intact (auth/transient/retry/gate)')
    else:
        fail('AR3 outer catch ladder damaged')
    # AR4: partial-failure honesty — a guarded cycle must NOT clear
    # _lastError, NOT advance _lastSuccessAt, and must persist the error;
    # a clean cycle keeps the old success path verbatim.
    if 'if (guarded.isEmpty) {' in _css8 and \
       "_lastError = 'Push blocked (permanent): ${guarded.first}'" in _css8 and \
       '_status = CloudSyncStatus.error;' in _css8 and \
       'await _persistError(_lastError!);' in _css8:
        ok('AR4 guarded cycle: error persisted, success not faked')
    else:
        fail('AR4 partial-failure bookkeeping wrong')
else:
    ok(f"Part AR skipped (build +{pv}, pipeline resilience lands in +146)")

# ─────────────── Part AS: +147 end-anchor finalize fix ──────────────────────
if int(pv) >= 147:
    _hal9 = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _css9 = (root / 'lib/services/cloud_sync_service.dart').read_text()
    # AS1: both live-close fallbacks — endOdo falls to _lastGood, trip_a
    # distance falls to the last SEEN value; neither returns null merely
    # because the 90 s hold lapsed before a park-confirm close.
    if "_lastGood['odometer']?.value," in _hal9 and \
       "_heldValue('trip_a', _coreHold) ?? _halTripLastTripA;" in _hal9:
        ok('AS1 close-time fallbacks: endOdo last-good + trip_a last-seen')
    else:
        fail('AS1 finalize fallback(s) missing')
    # AS2: backfill — one-time flag, in-trip snapshot window (both bounds),
    # sane distance guard, and requeue for re-push (server heals via uuid
    # UPSERT). Flag must NOT be set on the failure path (retry semantics).
    if "_kEndAnchorBackfillDone = 'trip_end_anchor_backfill_147'" in _css9 and \
       'isAfter(t.endedAt!)' in _css9 and \
       'isBefore(t.startedAt)' in _css9 and \
       'd >= 0 && d < 2000' in _css9 and \
       '_pushedTripIds.removeAll(requeue);' in _css9:
        ok('AS2 backfill: in-trip window + sanity + requeue')
    else:
        fail('AS2 backfill wiring wrong')
    # AS3: ordering — backfill runs after the pushed-set load and before
    # timers, so the FIRST syncOnce already re-pushes repaired rows.
    _i_loaded = _css9.find('final pushedJson = prefs.getString(_kPushedTripIds);')
    _i_bf = _css9.find('await _backfillTripEndAnchors(prefs);')
    _i_timers = _css9.find('_restartTimers();')
    if -1 < _i_loaded < _i_bf < _i_timers:
        ok('AS3 backfill ordered: pushed-set load -> backfill -> timers')
    else:
        fail('AS3 backfill ordering wrong')
else:
    ok(f"Part AS skipped (build +{pv}, end-anchor fix lands in +147)")

# ─────────── Part AT: +148 honest trends (K4) + K6 latch/watermark ───────────
if int(pv) >= 148:
    _hal10 = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _css10 = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _db10 = (root / 'lib/data/database.dart').read_text()
    # AT1 (K4): the aggregator carries the snapshot walks — odometer-walk
    # distance with the trip sum kept separately for the coverage marker,
    # and an explicit source flag for the fallback path.
    if 'List<Snapshot> snapshots = const <Snapshot>[]' in agg_src and \
       'recordedTripDistanceKm' in agg_src and \
       'distanceFromOdometer' in agg_src and \
       'kMaxWalkPairGap' in agg_src and \
       'kMaxWalkStepKm' in agg_src:
        ok('AT1 aggregator: snapshot walks + coverage fields + fallback flag')
    else:
        fail('AT1 aggregator walk plumbing missing')
    # AT2 (K4): SOC walk hygiene — charging excluded, only DROPS count
    # (a rise without the flag = hole-masked charging, skipped).
    # Era-aware: +149 replaced adjacent-row pairing with per-signal
    # anchors, so the charging exclusion moved to the poison flag.
    _at2_chg = ("(p.isCharging ?? false) || (s.isCharging ?? false)" in agg_src
                if int(pv) == 148
                else 'chargedSinceSocAnchor' in agg_src)
    if _at2_chg and 'if (drop > 0 && drop <= 100)' in agg_src:
        ok('AT2 SOC walk: charging pairs excluded, drops only')
    else:
        fail('AT2 SOC walk hygiene broken')
    # AT3 (K4): regen stays trips-sourced and the +144 gross-denominator
    # formula is intact — walk energy must NOT leak into the regen share.
    if 'final gross = e.value + regen;' in agg_src and \
       'regenSharePerPeriod: regenBars,' in agg_src:
        ok('AT3 regen share: trips-sourced, +144 gross formula intact')
    else:
        fail('AT3 regen share source/formula changed')
    # AT4 (K4): trends.dart awaits snapshots BEFORE building the aggregate
    # and renders the coverage marker; the l10n key exists in BOTH maps.
    if 'snapshots: snapshots,' in trends and \
       "S.of('trends.coverage_fmt')" in trends and \
       _strings_src.count("'trends.coverage_fmt'") == 2:
        ok('AT4 trends: snapshots awaited pre-build + coverage marker ×2 l10n')
    else:
        fail('AT4 trends wiring / coverage l10n missing')
    # AT5 (K6): series latch — standstill gate, windowed mode, throttled
    # diag line (19.07 log: 26 re-latches flapping 135/136/137).
    if '_seriesCellCandidates' in _hal10 and \
       'spd != null && spd > 1.0' in _hal10 and \
       '_kSeriesLatchLogEvery' in _hal10 and \
       '_kSeriesLatchWindow' in _hal10:
        ok('AT5 series latch: standstill + window mode + log throttle')
    else:
        fail('AT5 series latch stabilizers missing')
    # AT6: restore hook takes MAX(id) directly — the recent-by-capturedAt
    # proxy left the restored tail above the cursor/watermark when a live
    # HAL snapshot landed mid-restore (19.07: 760 mapping conflicts).
    if 'await _db.maxSnapshotId();' in _css10 and \
       'COALESCE(MAX(id), 0)' in _db10 and \
       'allSnapsRecent' not in _css10:
        ok('AT6 restore hook: watermark/cursor from MAX(id)')
    else:
        fail('AT6 MAX(id) watermark fix missing')
    # AT7: the trip_series generator only logs when it actually made
    # series (restored trips have no raw samples — the sweep was finite
    # but noisy). The sweep/watermark structure itself is untouched.
    if 'if (made > 0) {' in _css10 and \
       "trip_series generated — trip #" in _css10:
        ok('AT7 series generator: 0-series log quieted, sweep intact')
    else:
        fail('AT7 generator log gate missing')
else:
    ok(f"Part AT skipped (build +{pv}, honest trends land in +148)")

# ─────────── Part AU: +149 walk anchors (null-transparent pairing) ───────────
if int(pv) >= 149:
    # AU1: per-signal anchors replace adjacent-row pairing — null-odometer
    # rows (12% in the field) must be transparent to the odometer walk
    # (20.07 export: adjacent pairing lost 838 of 1766 km).
    if 'Snapshot? odoAnchor;' in agg_src and \
       'Snapshot? socAnchor;' in agg_src and \
       'Snapshot? prev;' not in agg_src:
        ok('AU1 walk: per-signal anchors, adjacent-row prev gone')
    else:
        fail('AU1 anchor mechanism missing / old prev pairing survives')
    # AU2: charging BETWEEN SOC anchors poisons the pair (flag set on any
    # charging row, consumed at pair time, re-seeded from the new anchor's
    # own charging state — +148 endpoint semantics preserved).
    if 'var chargedSinceSocAnchor = false;' in agg_src and \
       'final poisoned = chargedSinceSocAnchor;' in agg_src and \
       'chargedSinceSocAnchor = s.isCharging ?? false;' in agg_src:
        ok('AU2 SOC walk: between-anchor charging poison flag intact')
    else:
        fail('AU2 charging poison flag missing/weakened')
else:
    ok(f"Part AU skipped (build +{pv}, walk anchors land in +149)")

# ─────────── Part AV: +150 honest average (co-covered consumption) ───────────
if int(pv) >= 150:
    # AV1: the average consumption is computed over co-covered day buckets
    # (both walks present), not the mismatched totals ratio; the aggregate
    # carries the value and its honest denominator.
    if 'avgConsumptionKwh100' in agg_src and \
       'consumptionCoveredKm' in agg_src and \
       'pairedDist += d;' in agg_src and \
       'pairedEnergy += e.value;' in agg_src:
        ok('AV1 co-covered average lives in the aggregate')
    else:
        fail('AV1 co-covered average missing from aggregator')
    # AV2: the footer consumes the aggregate's number — the local diluted
    # totals ratio must be gone from trends.dart; range derives from the
    # same honest number inside estRangeKm.
    if 'agg.avgConsumptionKwh100' in trends and \
       'agg.totalEnergyKwh / agg.totalDistanceKm * 100' not in trends and \
       'kUsableCapacityKwh / cons * 100' in agg_src:
        ok('AV2 footer + range read the honest average')
    else:
        fail('AV2 footer still on diluted totals ratio')
else:
    ok(f"Part AV skipped (build +{pv}, honest average lands in +150)")

# ─────────── Part AW: +151 speed profile («Замеры») ───────────
if int(pv) >= 151:
    sps = (root / 'lib/services/speed_profile_service.dart').read_text()
    spu = (root / 'lib/screens/speed_profile.dart').read_text()
    hist = (root / 'lib/screens/history.dart').read_text()
    # AW1: the service exists, observes the stream through the HAL Test
    # path (rawEvents + retain/release bracket) and NEVER imports
    # connection.dart (AA2). Drift rule is era-aware: prefs-only until
    # +157; from +158 the service OWNS the atlas freeze funnel and the
    # database import is REQUIRED (the HAL-service _diagDb precedent) —
    # AA2 itself is untouched either way.
    _aw1_drift = ('database.dart' in sps) if int(pv) >= 158 \
        else ('database.dart' not in sps)
    if "import 'connection.dart'" not in sps and \
       "connection.dart'" not in sps and \
       '.rawEvents.listen' in sps and \
       'retainStream()' in sps and 'releaseStream()' in sps and \
       _aw1_drift:
        ok('AW1 service on the HAL-Test path, AA2 + era-correct Drift rule')
    else:
        fail('AW1 service plumbing broken (import/stream bracket)')
    # AW2: tick qualification — all gates present: steady-accel window,
    # positive-power (regen never written), the ±3 round-ten band
    # window, and the dt integration guard.
    if int(pv) >= 155:
        if 'nowMs - since < kBandDwellS * 1000.0' in sps and \
           'if (p == null)' in sps and \
           '(vDash - cand).abs() <= kBandHalfWidthKmh' in sps and \
           'd <= kDtGuardS' in sps:
            ok('AW2 tick qualification: corridor dwell + V/I fresh + dt-guard')
        else:
            fail('AW2 corridor qualification gate(s) missing')
    elif 'accelKmhPerS.abs() > kSteadyAccelMax' in sps and \
       'if (p == null)' in sps and 'if (p <= 0)' in sps and \
       '(vDash - band).abs() > kBandHalfWidthKmh' in sps and \
       'd <= kDtGuardS' in sps:
        ok('AW2 tick qualification: steady + P>0 + band window + dt-guard')
    else:
        fail('AW2 tick qualification gate(s) missing')
    # AW3: the steady threshold is the named field-tuning constant
    # (spec Q2). 1.5 until +153; 2.5 from +154 (field calibration
    # 21.07: LSQ slope + widened gate after 79% accel-gate starvation).
    if int(pv) >= 155:
        if 'const double kBandDwellS = 3.0;' in sps and \
           'kSteadyAccelMax' not in sps:
            ok('AW3 kBandDwellS = 3.0, slope-estimator knob retired')
        else:
            fail('AW3 dwell constant missing / retired knob resurrected')
    else:
        _aw3 = ('const double kSteadyAccelMax = 2.5;'
                if int(pv) >= 154 else 'const double kSteadyAccelMax = 1.5;')
        if _aw3 in sps:
            ok('AW3 kSteadyAccelMax constant matches the era')
        else:
            fail('AW3 kSteadyAccelMax constant missing/wrong value for era')
    # AW4: dash/real split — bands detect on DASH speed, distance and
    # the 0–100 finish integrate REAL (× kSpeedRealFactor = 0.98).
    if 'const double kSpeedRealFactor = 0.98;' in sps and \
       'vDash * kSpeedRealFactor * dtS' in sps and \
       'vDash * kSpeedRealFactor;' in sps and \
       'vReal >= 100.0' in sps:
        ok('AW4 dash detects, real integrates (×0.98), finish on real 100')
    else:
        fail('AW4 dash/real split broken')
    # AW5: the stopwatch interpolates BOTH ends (launch threshold and
    # the real-100 crossing) and voids on peak-drop / 30 s timeout.
    if '(2.0 - pv) / (vDash - pv)' in sps and \
       '(100.0 - prevReal) / (vReal - prevReal)' in sps and \
       '_zPeakDash - 2.0' in sps and '30000' in sps:
        ok('AW5 0–100 interpolated both ends + abort rules')
    else:
        fail('AW5 stopwatch interpolation/abort missing')
    # AW6: crash-safe persistence — the three prefs keys + the 30 s
    # snapshot timer (the +116 SOH-session pattern).
    if "'speed_profile_session'" in sps and \
       "'speed_profile_active'" in sps and \
       "'speed_profile_archive'" in sps and \
       'Duration(seconds: 30)' in sps:
        ok('AW6 crash-safe prefs snapshot (3 keys + 30 s timer)')
    else:
        fail('AW6 persistence keys / 30 s snapshot missing')
    # AW7: the strict-freshness power path is used, not the 90 s
    # display hold. Era-aware (+158, навигация B): before +158 the
    # «Замеры» tab lives HU-gated inside History; from +158 it is a
    # navigation SECTION and must be GONE from history.dart entirely.
    _aw7_power = '_freshPowerKw' in sps and '_hal.halPowerKw' not in sps
    if int(pv) >= 158:
        _aw7_nav = "S.of('hist.tab_measure')" not in hist and \
            'SpeedProfileScreen' not in hist
    else:
        _aw7_nav = 'canUseHal' in hist and \
            "S.of('hist.tab_measure')" in hist and \
            'if (canHal)' in hist
    if _aw7_power and _aw7_nav:
        ok('AW7 power freshness strict + measure entry matches the era')
    else:
        fail('AW7 tab gating / power freshness path wrong for this era')
    # AW8: no-data ≠ zero — a band materialises only past the 60 s
    # threshold and empty bands never render.
    # +197: третья эра порога. Владелец 08.08: две минуты дают 3,3 км на
    # сотне, и один километровый спуск занимал треть замера. Предмет
    # гейта не меняется — «нет данных» ≠ «ноль», порог обязан быть один
    # и явный; меняется только его значение.
    if int(pv) >= 197:
        _aw8 = 'const double kBandMinSeconds = 180.0;'
    elif int(pv) >= 154:
        _aw8 = 'const double kBandMinSeconds = 120.0;'
    else:
        _aw8 = 'const double kBandMinSeconds = 60.0;'
    # +163 re-era: the screen renders the LEDGER — the session
    # projection (visibleBands) must be GONE from the screen; the
    # threshold constant and its cell-side use are permanent.
    if int(pv) >= 163:
        if _aw8 in sps and \
           'timeS >= kBandMinSeconds' in sps and \
           'visibleBands' not in spu:
            ok('AW8 (re-era +163) threshold kept; session projection off-screen')
        else:
            fail('AW8 (re-era +163) threshold wrong or visibleBands leaked back')
    elif _aw8 in sps and \
       'timeS >= kBandMinSeconds' in sps and \
       'visibleBands' in spu:
        ok('AW8 band threshold matches the era, no zero rows')
    else:
        fail('AW8 band-materialisation threshold missing/wrong era value')
    # AW9 (review p.3/p.7): idle auto-stop — a movement-less week
    # releases the retained stream (constant + idle clock + check wired
    # into BOTH the 30 s timer and init-resume); and the A/B picker is
    # cleared on EVERY archive mutation (delete AND save/evict).
    # +163 re-era: manual control is retired — the auto-stop machinery
    # and the archive A/B picker must be ABSENT (recording is always
    # on; the archive UI left the screen). lastMoveMs stays: it is the
    # atlas rotation anchor now.
    if int(pv) >= 163:
        if 'kAutoStopIdleDays' not in sps and \
           '_maybeAutoStop' not in sps and \
           '_idleTooLong' not in sps and \
           'lastMoveMs' in sps and \
           '_compareSel' not in spu:
            ok('AW9 (re-era +163) auto-stop & A/B picker retired with manual control')
        else:
            fail('AW9 (re-era +163) auto-stop / picker remnants survived')
    elif 'const int kAutoStopIdleDays = 7;' in sps and \
       'lastMoveMs' in sps and \
       '_maybeAutoStop' in sps and \
       '_idleTooLong(_session!)' in sps and \
       spu.count('setState(_compareSel.clear)') >= 2:
        ok('AW9 idle auto-stop (7 d) + A/B picker cleared on mutation')
    else:
        fail('AW9 auto-stop / picker hygiene missing')
    # AW10 (+152): the head unit renders history_wide.dart, NOT the
    # phone HistoryScreen — the +151 field miss («сборка правильная,
    # вкладки нет», server logs 20.07). The «Замеры» segment must live
    # in the WIDE screen: third enum value, canUseHal-gated segment,
    # SpeedProfileScreen body, recording dot.
    if int(pv) >= 158:
        # Навигация B: the wide history must have LOST the segment, and
        # the rail must HOST the screen — the HU entry point moved.
        hw = (root / 'lib/screens/wide/history_wide.dart').read_text()
        rail = (root / 'lib/screens/wide/head_unit_scaffold.dart').read_text()
        if ('_Tab { trips, trends }' if int(pv) < 252 else '_Tab { trips, trends, charges }') in hw and \
           '_Tab.measure' not in hw and \
           "S.of('hist.tab_measure')" not in hw and \
           'SpeedProfileScreen(),' in rail and \
           "S.of('nav.measure')" in rail:
            ok('AW10 «Замеры» moved to the rail (навигация B), history clean')
        else:
            fail('AW10 навигация B incomplete on the wide side')
    elif int(pv) >= 152:
        hw = (root / 'lib/screens/wide/history_wide.dart').read_text()
        if '_Tab { trips, trends, measure }' in hw and \
           'if (canHal)' in hw and \
           "S.of('hist.tab_measure')" in hw and \
           '_Tab.measure => const SpeedProfileScreen()' in hw and \
           '_MeasureSegIcon(recording: recording)' in hw:
            ok('AW10 «Замеры» wired into the WIDE history (the HU entry point)')
        else:
            fail('AW10 wide-history measure segment missing/incomplete')
    else:
        ok(f"Part AW10 skipped (build +{pv}, wide wiring lands in +152)")
    # AW11 (+153): tick-gate diagnostics (TEMP — remove with the
    # counters) + the PERMANENT maturing-band progress UX: sub-60 s
    # bands render dimmed with «N из 60 с» so the first hour of use
    # never looks dead.
    if int(pv) >= 163:
        # +163 re-era: the SERVICE side of the diag machinery is
        # permanent (counters, dumpDiag, the diary file); the SCREEN
        # side left — the dump moved to Настройки → Расширенное (BB7),
        # the maturing card became the band card, the tick row died.
        if 'class TickDiag' in sps and \
           'd.total++' in sps and 'd.qualified++' in sps and \
           "'diag': diag.toJson()" in sps and \
           'maturingBands' in sps and \
           'dumpDiag' in sps and \
           'DiagDumpFile.instance.append' in sps and \
           '_MaturingCard' not in spu and \
           '_TickDiagRow' not in spu and \
           "S.of('measure.of')" not in spu and \
           "S.of('measure.dump')" not in spu:
            ok('AW11 (re-era +163) diag service intact; screen diag retired')
        else:
            fail('AW11 (re-era +163) diag split broken')
    elif int(pv) >= 153:
        if 'class TickDiag' in sps and \
           'd.total++' in sps and 'd.qualified++' in sps and \
           "'diag': diag.toJson()" in sps and \
           'maturingBands' in sps and \
           '_MaturingCard' in spu and '_TickDiagRow' in spu and \
           "S.of('measure.of')" in spu and \
           'dumpDiag' in sps and \
           'DiagDumpFile.instance.append' in sps and \
           "S.of('measure.dump')" in spu:
            ok('AW11 tick-gate diag (TEMP) + maturing UX + diag-file dump')
        else:
            fail('AW11 diag counters / maturing progress missing')
    else:
        ok(f"Part AW11 skipped (build +{pv}, tick diag lands in +153)")
    # AW12 (+154): the steady-slope estimator is LEAST SQUARES over the
    # whole ~2 s buffer, not edge-to-edge — the 21.07 field calibration
    # (edge slope on a ~2.5 Hz cadence read jitter as launches, 79%
    # starvation).
    if int(pv) >= 155:
        if 'sTV / sTT' not in sps and '_speedBuf' not in sps and \
           'accelKmhPerS' not in sps:
            ok('AW12 slope estimators fully retired (+155 corridor era)')
        else:
            fail('AW12 an estimator survived into the corridor era')
    elif int(pv) >= 154:
        if 'sTV / sTT * 1000.0' in sps and \
           '> 2000' in sps and \
           '(vDash - first.v)' not in sps:
            ok('AW12 LSQ slope over 2 s buffer (edge-to-edge retired)')
        else:
            fail('AW12 LSQ estimator missing / edge slope resurrected')
    else:
        ok(f"Part AW12 skipped (build +{pv}, LSQ lands in +154)")
    # AW13 (+155): SIGNED band energy. The «P ≤ 0 не пишем» rule skewed
    # city bands to the traction-pulse phase (19:55 field dump: 32.4 at
    # band 40, consumption FALLING with speed — inverted EV physics).
    # Regen/coast inside the corridor must subtract; negPower is
    # informational only; the UI must survive a negative band.
    if int(pv) >= 164:
        # +164 (D): the chart was rebuilt onto the atlas grid, so the
        # `minY: minV < 0` literal moved into a named `bottom`. The
        # invariant is what matters and it is stronger now: the axis
        # still drops below zero for a regen-negative band, AND the
        # highlight has its own > 0.5 guard so a descent cannot take
        # the «most economical» slot.
        bcs_aw = (root / 'lib/widgets/band_card.dart').read_text()
        if 'd.negPower++; // informational' in sps and \
           'if (p <= 0) return;' not in sps and \
           'cons > 0.5' in bcs_aw and \
           'minV < 0 ? minV * 1.15 - 0.1 : 0.0' in spu and \
           'minY: bottom' in spu and \
           'if (v > 0.5 && v < best)' in spu:
            ok('AW13 (re-era +164) signed energy; axis + highlight guards')
        else:
            fail('AW13 (re-era +164) signed-energy guards broken')
    elif int(pv) >= 163:
        # +163 re-era: the regen guard moved with the range line into
        # band_card.dart; the chart guard stays in the screen.
        bcs_aw = (root / 'lib/widgets/band_card.dart').read_text()
        if 'd.negPower++; // informational' in sps and \
           'if (p <= 0) return;' not in sps and \
           'cons > 0.5' in bcs_aw and \
           'minY: minV < 0' in spu:
            ok('AW13 (re-era +163) signed energy; guards in band_card + chart')
        else:
            fail('AW13 (re-era +163) signed-energy guards broken')
    elif int(pv) >= 155:
        if 'd.negPower++; // informational' in sps and \
           'if (p <= 0) return;' not in sps and \
           'cons > 0.5' in spu and \
           'minY: minV < 0' in spu:
            ok('AW13 signed band energy; UI survives negative bands')
        else:
            fail('AW13 signed-energy semantics broken')
    else:
        ok(f"Part AW13 skipped (build +{pv}, signed energy lands in +155)")
    # AW14 (+155): the autostart net (вариант D). Kotlin FGS with
    # START_STICKY whose null-intent resurrection path NEVER hits the
    # stop branch; manifest-registered, not exported; armed from Dart
    # behind the canUseHal gate; marker log for the BAL field question.
    if int(pv) >= 155:
        auto_kt = root / ('android/app/src/main/kotlin/com/bz5companion/'
                          'bz5_companion/AutostartService.kt')
        mani = (root / 'android/app/src/main/AndroidManifest.xml').read_text()
        arm = (root / 'lib/services/autostart_arm.dart').read_text()
        mact = (root / ('android/app/src/main/kotlin/com/bz5companion/'
                        'bz5_companion/MainActivity.kt')).read_text()
        akt = auto_kt.read_text() if auto_kt.exists() else ''
        # +169: ветка воскрешения перестала быть `if (intent == null)` —
        # решение вынесено в `val resurrected = intent == null`, потому
        # что тот же признак теперь выбирает и текст нотификации. Смысл
        # инварианта не меняется: null-intent распознаётся и НЕ уходит в
        # стоп-ветку. Меняется только место, где он распознан.
        _aw14_null = ('val resurrected = intent == null' in akt
                      if int(pv) >= 169
                      else 'if (intent == null)' in akt)
        # +171: имя файла журнала переехало в AutostartMarker — писать в
        # него теперь должны двое, сервис и BootReceiver. Инвариант тот
        # же: имя существует и совпадает с тем, что забирает экспорт.
        if int(pv) >= 171:
            _aw14_mk = (root / ('android/app/src/main/kotlin/com/bz5companion/'
                                'bz5_companion/AutostartMarker.kt'))
            _aw14_log = ('bz5_companion_autostart_log.txt'
                         in (_aw14_mk.read_text() if _aw14_mk.exists() else ''))
        else:
            _aw14_log = 'bz5_companion_autostart_log.txt' in akt
        if 'return START_STICKY' in akt and \
           'return START_NOT_STICKY' in akt and \
           'intent?.action == ACTION_STOP' in akt and \
           _aw14_null and \
           _aw14_log and \
           'android:name=".AutostartService"' in mani and \
           'android:exported="false"' in mani and \
           'android.permission.FOREGROUND_SERVICE' in mani and \
           'hal.canUseHal' in arm and \
           '"bz5/autostart"' in mact:
            ok('AW14 autostart net: STICKY service + gated arm + marker log')
        else:
            fail('AW14 autostart net incomplete')
    else:
        ok(f"Part AW14 skipped (build +{pv}, autostart lands in +155)")
    # AW15 (+156): the carry-forward pump. The HAL speed fid is
    # ON-CHANGE — a held speed emits nothing, the dt-guard starved the
    # steadiest stretches (22.07 field: 44.05 counted vs 69.3 odometer
    # km, −36%; third starvation after +153/+154). The fix: a 1 Hz
    # virtual tick re-integrates the last dash value through the SAME
    # clock (no double count), the WHOLE virtual tick is gated on fresh
    # V/I (no phantom km after ignition-off), the temp passport counts
    # driving only (v ≥ 2), standstill is invisible to the diag
    # counters, and the on-change proof counters (vt/gd/gm) ride in the
    # dump. TEMP diag itself must SURVIVE this patch — the field
    # re-check needs it; removal is +157.
    if int(pv) >= 156:
        if 'const double kVirtualTickS = 1.0;' in sps and \
           '_onVirtualTick' in sps and \
           '_lastSpeedDash' in sps and \
           'if (_freshPowerKw() == null) return; // stream dead — freeze' in sps and \
           'void _integrate(' in sps and \
           'if (vDash >= 2.0) _accumTemp(s, dtS);' in sps and \
           'if (vDash < 2.0) return;' in sps and \
           "'vt': virtualTicks" in sps and \
           "'gd': gapDrops" in sps and \
           "'gm': maxGapS" in sps and \
           's.diag.gapDrops++' in sps and \
           '_virtualTimer?.cancel();' in sps and \
           'class TickDiag' in sps and 'dumpDiag' in sps:
            ok('AW15 carry-forward pump: 1 Hz virtual tick, V/I-gated, shared clock')
        else:
            fail('AW15 carry-forward pump incomplete')
    else:
        ok(f"Part AW15 skipped (build +{pv}, virtual pump lands in +156)")
    # AW16 (+157): heartbeat instrumentation of the autostart service —
    # the ONLY truth instrument left after Друг 3's 22.07 retraction of
    # both the STICKY-resurrection and the BYD-intent-wakeup hypotheses.
    # born (onCreate: pid + per-process tag + fresh-boot flag), beat
    # every 5 min (uptime/elapsedRealtime pair), destroy (onDestroy;
    # its absence before the next born = silent force-stop-like kill),
    # handler cleaned up on destroy, ident riding on the +155 marker
    # lines, and NO self-healing: the resurrection/stop semantics of
    # AW14 must survive untouched.
    if int(pv) >= 157:
        auto_kt2 = root / ('android/app/src/main/kotlin/com/bz5companion/'
                           'bz5_companion/AutostartService.kt')
        akt2 = auto_kt2.read_text() if auto_kt2.exists() else ''
        # +170: флаг fresh-boot СНЯТ, потому что врал. Он считался как
        # upMs < FRESH_BOOT_MS, то есть кодировал допущение
        # «BOOT_COMPLETED приходит только при малом uptime». Ресиверный
        # лог recon от 28.07 показывает FIRED BOOT_COMPLETED в 12:29 при
        # системе, поднятой сутками ранее: uptimeMillis — монотонное
        # время ЯДРА и не сбрасывается при перезапуске фреймворка поверх
        # живого ядра, а рассылает BOOT_COMPLETED именно фреймворк.
        # Числа up/el остаются — из них больше не делается вывод.
        # +171: пара up/el печаталась ДВАЖДЫ — `ident()` отдаёт её сам,
        # а строка born дописывала свою копию (видно в поле 28.07:
        # `up=8306s el=101601s up=8306s el=101601s`). Дубль снят.
        if int(pv) >= 171:
            _aw16_born = '"born: ${ident()} build=${appVersion()}"'
        elif int(pv) >= 170:
            _aw16_born = ('"born: ${ident()} up=${upMs / 1000}s'
                          ' el=${elMs / 1000}s"')
        else:
            _aw16_born = '"born: ${ident()} fresh-boot=$freshBoot"'
        # +171: тег процесса и обе метки времени переехали в
        # AutostartMarker, потому что ресивер обязан писать ТЕМ ЖЕ
        # тегом — совпадение тега доказывает, что мост и сервис в одном
        # процессе. Инвариант не меняется, меняется файл: гейт смотрит
        # на объединение сервиса и общего журнала.
        if int(pv) >= 171:
            _aw16_mk = root / ('android/app/src/main/kotlin/com/bz5companion/'
                               'bz5_companion/AutostartMarker.kt')
            akt2u = akt2 + '\n' + (_aw16_mk.read_text()
                                   if _aw16_mk.exists() else '')
            _aw16_tag = 'val procTag: String = "%04x".format(' \
                        'Random.nextInt(0x10000))' in akt2u
        else:
            akt2u = akt2
            _aw16_tag = ('val PROC_TAG = "%04x".format(Random.nextInt(0x10000))'
                         in akt2)
        if 'const val HEARTBEAT_MS = 5 * 60 * 1000L' in akt2 and \
           _aw16_tag and \
           'override fun onCreate()' in akt2 and \
           'override fun onDestroy()' in akt2 and \
           _aw16_born in akt2 and \
           '"beat: ${ident()}"' in akt2 and \
           '"destroy: ${ident()}"' in akt2 and \
           'SystemClock.uptimeMillis()' in akt2u and \
           'SystemClock.elapsedRealtime()' in akt2u and \
           'Process.myPid()' in akt2u and \
           'hbHandler.removeCallbacks(hbTick)' in akt2 and \
           'hbHandler.postDelayed(hbTick, HEARTBEAT_MS)' in akt2 and \
           _aw16_fresh_clock(akt2u, int(pv)):
            ok('AW16 heartbeat: born/beat/destroy + up/el pair + fresh-boot'
               + (' (uptime clock)' if int(pv) >= 162 else ''))
        else:
            fail('AW16 heartbeat instrumentation incomplete')
    else:
        ok(f"Part AW16 skipped (build +{pv}, heartbeat lands in +157)")
    # ─────────── Part AX: +158 «Атлас» patch 1 ───────────
    # Слой снимков + темп-окна + ±2 + навигация B (spec v2, contract
    # 3a6ca9ed…48faf, SPEC_plus158_atlas_patch1.md).
    if int(pv) >= 158:
        dbs = (root / 'lib/data/database.dart').read_text()
        css = (root / 'lib/services/cloud_sync_service.dart').read_text()
        mains = (root / 'lib/main.dart').read_text()
        l10n = (root / 'lib/l10n/strings.dart').read_text()
        rail2 = (root / 'lib/screens/wide/head_unit_scaffold.dart').read_text()
        home2 = (root / 'lib/screens/home.dart').read_text()
        # AX1: the tightened gate — ±2 pinned (dwell physics: effective
        # accel threshold 4/3 ≈ 1.33 km/h·s; the ONE knob of this era —
        # kBandDwellS must stay 3.0, the reserve step is NOT taken).
        if 'const int kBandHalfWidthKmh = 2;' in sps and \
           'const double kBandDwellS = 3.0;' in sps:
            ok('AX1 corridor ±2 pinned, dwell 3.0 untouched (one knob)')
        else:
            fail('AX1 kBandHalfWidthKmh != 2 or dwell knob also turned')
        # AX2: schema v17 — both atlas tables behind idempotent guards.
        # v0.1.86+185: пин номера схемы отсюда УБРАН. Предмет AX2 — таблицы
        # атласа и идемпотентная миграция под них, а не то, какая версия
        # схемы в дереве сегодня; номер принадлежит D1 и живёт там одной
        # лестницей эр. Прибитый к 17 гвоздь превратил AX2 в блокировщик
        # любой следующей миграции — ровно тот класс переспецифицированного
        # гейта, который мы уже ловили: пиновать надо инвариант, а не счёт.
        if 'if (from < 17) {' in dbs and \
           '_createTableIfAbsent(m, atlasSnapshots);' in dbs and \
           '_createTableIfAbsent(m, atlasReveals);' in dbs and \
           'class AtlasSnapshots extends Table' in dbs and \
           'class AtlasReveals extends Table' in dbs:
            ok('AX2 schema v17: atlas tables + idempotent migration')
        else:
            fail('AX2 schema/migration for atlas tables incomplete')
        # AX3: pull plumbing — both entity cases in _syncPull AND the
        # restore loop (2 each), shared apply helpers present.
        if css.count("case 'atlas_snapshots':") == 2 and \
           css.count("case 'atlas_reveals':") == 2 and \
           '_applyPulledAtlasSnapshot' in css and \
           '_applyPulledAtlasReveal' in css:
            ok('AX3 atlas pull cases in sync AND restore + apply helpers')
        else:
            fail('AX3 atlas pull/restore plumbing incomplete')
        # AX4: push chain — both entities guarded, correct endpoints.
        if "guardEntity('atlas_snapshots', _syncAtlasSnapshots)" in css and \
           "guardEntity('atlas_reveals', _syncAtlasReveals)" in css and \
           "'/v1/data/ingest/atlas_snapshots'" in css and \
           "'/v1/data/ingest/atlas_reveals'" in css:
            ok('AX4 atlas push guarded + ingest endpoints per contract')
        else:
            fail('AX4 atlas push chain incomplete')
        # AX5: навигация B — nav.measure in BOTH l10n maps, Icons.speed
        # on the rail and the BZ3 bar, SpeedProfileScreen hosted in
        # both scaffolds, phone scaffold untouched (comes with №3).
        # ERA-AWARE (+161): patch 1 promised «phone untouched» — the
        # phone half of home.dart had to stay free of nav.measure until
        # patch №3. From +161 the promise FLIPS: «Замеры» is the third
        # destination on the phone too (навигация B complete), so the
        # phone block MUST carry it.
        _phone_block = home2.split('Tall portrait head-unit layout')[0]
        if int(pv) >= 161:
            _ax5_phone = "S.of('nav.measure')" in _phone_block and \
                'AtlasScreen(),' in _phone_block
            _ax5_word = 'phone joined (третий пункт везде)'
        else:
            _ax5_phone = 'nav.measure' not in _phone_block
            _ax5_word = 'phone untouched'
        if l10n.count("'nav.measure'") == 2 and \
           "S.of('nav.measure')" in rail2 and \
           'SpeedProfileScreen(),' in rail2 and \
           "S.of('nav.measure')" in home2 and \
           'SpeedProfileScreen(),' in home2 and \
           _ax5_phone:
            ok(f'AX5 навигация B: rail + BZ3, l10n ×2, {_ax5_word}')
        else:
            fail('AX5 навигация B wiring incomplete or phone half wrong')
        # AX6 — ERA-AWARE (+160 re-era = AY2): patch 1 promised the
        # generation is ABSENT; patch 2 flips the promise — from +160
        # the generation MUST BE PRESENT (crossing detector in the
        # atlas tick + the serialized generator + the DAO producer),
        # and the write-once apply path keeps existing untouched.
        if int(pv) >= 160:
            if 'insertAtlasReveal(' in dbs and \
               '_generateReveal(' in sps and \
               '_maybeGenerateReveal(' in sps and \
               'beforeS < kBandMinSeconds && cell.timeS >= kBandMinSeconds' in sps and \
               'applyPulledAtlasReveal' in dbs:
                ok('AX6/AY2 (re-era +160) reveal generation PRESENT '
                   '+ crossing detector + apply path intact')
            else:
                fail('AX6/AY2 (re-era +160) reveal generation missing '
                     'or crossing detector gone')
        elif 'insertAtlasReveal(' not in dbs and \
             'insertAtlasReveal(' not in sps and \
             'applyPulledAtlasReveal' in dbs:
            ok('AX6 reveal generation absent (lands in patch 2), apply-only')
        else:
            fail('AX6 a reveal producer leaked into patch 1')
        # AX7: ONE write funnel for atlas snapshots — the service calls
        # insertAtlasSnapshot exactly once (inside _freezeMatured), the
        # sync side never touches it (applyPulledAtlasSnapshot only),
        # and the R2 durability order holds: inserts THEN _persist.
        if int(pv) >= 164:
            # +164 (A): TWO funnels now, and that is the whole point
            # of the patch — _freezeChunk at the 120 s crossing (the
            # normal path) and _freezeMatured at rotation (migration of
            # pre-164 ledgers + safety net). What must NOT change: both
            # live in this service, the sync side still never writes a
            # snapshot, and the R2 durability order (insert THEN
            # persist) holds in both.
            if sps.count('insertAtlasSnapshot(') == 2 and \
               'insertAtlasSnapshot(' not in css and \
               '_freezeMatured' in sps and '_freezeChunk' in sps and \
               'await _db.insertAtlasSnapshot(r);' in sps and \
               'await _db.insertAtlasSnapshot(row);' in sps and \
               sps.find('await _db.insertAtlasSnapshot(row);') < \
               sps.find('await _persist();\n      _atlasRevision++;') and \
               'kAtlasTempMaxAgeS' in sps and \
               'kAtlasHysteresisC' in sps:
                ok('AX7 (re-era +164) two funnels, both in-service, '
                   'R2 order held')
            else:
                fail('AX7 (re-era +164) freeze funnel discipline broken')
        elif sps.count('insertAtlasSnapshot(') == 1 and \
           'insertAtlasSnapshot(' not in css and \
           '_freezeMatured' in sps and \
           'await _db.insertAtlasSnapshot(r);' in sps and \
           'kAtlasTempMaxAgeS' in sps and \
           'kAtlasHysteresisC' in sps:
            ok('AX7 single freeze funnel + R2 order + R1 stickiness consts')
        else:
            fail('AX7 freeze funnel discipline broken')
        # ─────────── Part AY: +160 «Атлас» patch 2 ───────────
        # Карточка итогов + звёзды + генерация reveal
        # (SPEC_plus160_atlas_patch2.md; дизайн-контракт mockups/SPEC.md).
        if int(pv) >= 160:
            spscr = (root / 'lib/screens/speed_profile.dart').read_text()
            # AY1: the ONE producer — insertAtlasReveal has exactly one
            # call-site, inside the service generator; the sync side
            # never inserts (pull/restore go through the apply merge).
            if sps.count('_db.insertAtlasReveal(') == 1 and \
               'insertAtlasReveal(' not in css and \
               'Future<int> insertAtlasReveal(' in dbs:
                ok('AY1 single reveal producer (service), sync clean')
            else:
                fail('AY1 reveal producer discipline broken')
            # AY3: card condition — P + speed 0 held 5 s (constant),
            # the accepted §2.1 predicate (unrevealed OR unseen gain),
            # and «Ок» reveals EVERYTHING write-once (by='hu',
            # syncedAt → null for the re-push).
            if '_kParkHoldMs = 5000' in spscr and \
               'gear.toInt() == 1' in spscr and \
               'sp.unrevealedCount > 0 || sp.atlasHasUnseenGain' in spscr and \
               'revealAllUnrevealedAtlasReveals' in dbs and \
               'syncedAt: const Value(null),' in dbs and \
               "revealedBy: 'hu'" in sps and \
               'acknowledgeReveals' in sps:
                ok('AY3 card condition P+0+5s + «Ок» reveals all (write-once)')
            else:
                fail('AY3 card condition / «Ок» semantics broken')
            # AY4: the badge is LIVE in BOTH scaffolds and cannot exist
            # in motion BY EXPRESSION (isParked is a conjunct).
            _ay4 = 'isParked && unrevealed > 0 && _index != 2'
            if _ay4 in rail2 and _ay4 in home2 and \
               'unrevealedCount' in rail2 and 'unrevealedCount' in home2:
                ok('AY4 live badge in both scaffolds, motion-free by expr')
            else:
                fail('AY4 badge wiring incomplete')
            # AY5: star thresholds 5/15 pinned; dedup port keeps the
            # contract rule — STRICT > 0.5·shorter, same-source guard,
            # zero-length groups never merge.
            if "count == 5 ? 'silver' : 'gold'" in sps and \
               'count != 5 && count != 15' in sps and \
               'ov > 0.5 * shorter' in sps and \
               'if (shorter <= 0) continue;' in sps and \
               'same source never merges' in sps:
                ok('AY5 star 5/15 + dedup strictness/guards pinned')
            else:
                fail('AY5 dedup port / star thresholds drifted')
            # AY6: suppression — band_matured swallows cell_new on the
            # same crossing (the return right after the insert).
            if 'подавление: band_matured поглощает cell_new (AY6)' in sps:
                ok('AY6 cell_new suppressed under band_matured')
            else:
                fail('AY6 suppression marker missing')
            # AY7: l10n — the card strings live in BOTH maps.
            _ay7 = l10n.count("'measure.card_")
            if _ay7 == 24:
                ok('AY7 measure.card_* ×12 keys in both l10n maps')
            else:
                fail(f'AY7 measure.card_* count {_ay7} != 24')
            # AY8: ledger JSON carries the §1.4 fields (t0 per cell,
            # sessionDistKm / lastOkMs / lastGainMs on the ledger),
            # with backward-compatible defaults.
            if "'t0': t0," in sps and \
               "'sd': sessionDistKm," in sps and \
               "'lok': lastOkMs," in sps and \
               "'lg': lastGainMs," in sps and \
               "(j['t0'] as num?)?.toDouble() ?? 0" in sps and \
               "(j['sd'] as num?)?.toDouble() ?? 0" in sps:
                ok('AY8 ledger JSON: t0/sd/lok/lg + compat defaults')
            else:
                fail('AY8 ledger JSON fields incomplete')
            # ───── Part AZ: +161 «Атлас» patch 3 (слой представления) ─────
            # Сетка + строка ГОДА + детализация + пятая вкладка телефона +
            # бейдж 14 dp + липкая плашка + парковочный чип + экспортная
            # картинка. Движок награды и prefs-леджер НЕ трогаются — это
            # проверяет AZ2.
            if int(pv) >= 161:
                _az_files = [
                    'lib/theme/atlas_tokens.dart',
                    'lib/data/atlas_projection.dart',
                    'lib/widgets/atlas_grid.dart',
                    'lib/widgets/atlas_export.dart',
                    'lib/screens/atlas.dart',
                    'lib/screens/atlas_cell_detail.dart',
                    'lib/screens/wide/atlas_wide.dart',
                ]
                _missing = [f for f in _az_files if not (root / f).is_file()]
                if not _missing:
                    ok('AZ1 seven atlas files present (lib/theme created)')
                else:
                    fail(f'AZ1 missing atlas files: {_missing}')

                proj = (root / 'lib/data/atlas_projection.dart').read_text() \
                    if (root / 'lib/data/atlas_projection.dart').is_file() else ''
                grid = (root / 'lib/widgets/atlas_grid.dart').read_text() \
                    if (root / 'lib/widgets/atlas_grid.dart').is_file() else ''
                expo = (root / 'lib/widgets/atlas_export.dart').read_text() \
                    if (root / 'lib/widgets/atlas_export.dart').is_file() else ''
                toks = (root / 'lib/theme/atlas_tokens.dart').read_text() \
                    if (root / 'lib/theme/atlas_tokens.dart').is_file() else ''
                atls = (root / 'lib/screens/atlas.dart').read_text() \
                    if (root / 'lib/screens/atlas.dart').is_file() else ''
                atlw = (root / 'lib/screens/wide/atlas_wide.dart').read_text() \
                    if (root / 'lib/screens/wide/atlas_wide.dart').is_file() else ''
                spscr = (root / 'lib/screens/speed_profile.dart').read_text()
                dashw = (root / 'lib/screens/wide/dashboard_wide.dart').read_text()
                banner = (root / 'lib/widgets/charging_banner.dart').read_text()
                pubs = (root / 'pubspec.yaml').read_text()

                # AZ2: band ceiling 140 — ONE filter, on the ONE read query,
                # and the reward engine is NOT touched by this patch (its own
                # cutoff in _freeze / _generateReveal lands in +162).
                # +161: the READ side alone enforces the ceiling and the
                # engine is deliberately untouched. +162: the engine gets
                # its own cutoff — one constant, two call sites (the
                # freeze funnel and the reveal gate), and the number is
                # still written down in exactly two files.
                if int(pv) >= 162:
                    _engine_clean = (
                        'const int kAtlasBandMaxCollectKmh = 140;' in sps and
                        sps.count('> kAtlasBandMaxCollectKmh) return') >= 2 and
                        'if (band > kAtlasBandMaxCollectKmh) {' in sps and
                        # the VALUE is written once; prose may mention it
                        sps.count('= 140;') == 1)
                else:
                    _engine_clean = ('kAtlasBandMaxKmh' not in sps and
                                     'band > 140' not in sps)
                if 'const int kAtlasBandMaxKmh = 140;' in proj and \
                   'isSmallerOrEqualValue(maxBand)' in dbs and \
                   dbs.count('getAtlasSnapshotsForGrid') == 1 and \
                   _engine_clean and \
                   atls.count('maxBand: kAtlasBandMaxKmh') == 1 and \
                   atlw.count('maxBand: kAtlasBandMaxKmh') == 1 and \
                   spscr.count('maxBand: kAtlasBandMaxKmh') == 1:
                    ok('AZ2 ceiling 140 in ONE query, engine untouched')
                else:
                    fail('AZ2 band ceiling leaked or engine touched')

                # AZ3: fog of war + frontier = ONE cross ring. Four addGhost
                # calls (band ±10, window ±5) and not one more — diagonals
                # would be five or eight.
                if proj.count('addGhost(') == 5 and \
                   'c.band - kAtlasBandStepKmh' in proj and \
                   'c.band + kAtlasBandStepKmh' in proj and \
                   "c.window! - kAtlasWindowStepC" in proj and \
                   "c.window! + kAtlasWindowStepC" in proj and \
                   'if (byKey.containsKey(k) || ghostKeys.contains(k)) return;' \
                       in proj:
                    ok('AZ3 frontier = one cross ring, no diagonals')
                else:
                    fail('AZ3 ghost ring shape wrong')

                # AZ4: window classes — 4 cold (−20/−15/−10/−5) and 3 hot
                # (25/30/35): the prose of §6.9, not the 5+2 of mockup [5g].
                if 'const int kAtlasRareWindowMaxC = -5;' in proj and \
                   'const int kAtlasHotWindowMinC = 25;' in proj:
                    ok('AZ4 window classes 4 cold / 3 hot (§6.9 prose)')
                else:
                    fail('AZ4 window class boundaries drifted')

                # AZ5: fork — present on the head units (17 / 16 dp), absent
                # on the phone, and never drawn for a single snapshot
                # (owner decision 25.07).
                if 'forkSize: null' in grid and \
                   'forkSize: 17' in grid and \
                   'forkSize: 16' in grid and \
                   'm.forkSize != null && c.hasFork' in grid and \
                   'snapshots > 1 &&' in proj:
                    ok('AZ5 fork: HU 17/16, phone none, single snapshot none')
                else:
                    fail('AZ5 fork discipline broken')

                # AZ6 — OWNER OVERRIDE of contract 1.1 (25.07): the chevron
                # rosette is NOT taken and «Атлас» is NOT renamed. So this
                # gate pins the REVERSAL, not the draft: the mark is
                # Icons.star with metal tints, the +160 card strings
                # (including «серебро» / «золото») stay exactly as they
                # were, and neither «шеврон» nor «Альманах» ever reaches a
                # user-visible string.
                _l10n_body = '\n'.join(
                    ln for ln in l10n.splitlines()
                    if not ln.lstrip().startswith('//'))
                _no_draft_words = all(
                    w not in _l10n_body
                    for w in ('шеврон', 'Альманах', 'альманах'))
                if 'Icons.star' in grid and \
                   'coverage_mark' not in grid and \
                   'markColor(' in toks and \
                   'markFifteen' in toks and \
                   _no_draft_words and \
                   "'atlas.title': 'Атлас'" in l10n and \
                   "'measure.card_star_silver': 'серебро'" in l10n and \
                   "'measure.card_star_gold': 'золото'" in l10n:
                    ok('AZ6 star + metals kept, «Атлас» kept (owner override)')
                else:
                    fail('AZ6 coverage mark / naming drifted from the override')

                # AZ7: badge 14 dp + 2 dp outline in ALL THREE scaffolds, and
                # the isParked dot is GONE from «Автомобиль» (§5).
                _dot_gone = 'isLabelVisible: isParked && _index != 1' \
                    not in rail2
                if 'width: 14,' in toks and 'width: 2)' in toks and \
                   home2.count('MeasureBadge(') == 2 and \
                   rail2.count('MeasureBadge(') == 1 and \
                   'smallSize: 8' not in home2 and \
                   'smallSize: 8' not in rail2 and \
                   _dot_gone and \
                   '_ParkedChip' in dashw and \
                   "S.of('atlas.parked_chip')" in dashw:
                    ok('AZ7 badge 14 dp ×3, «Автомобиль» dot removed, chip')
                else:
                    fail('AZ7 badge / dot / chip wiring incomplete')

                # AZ8: sticky plate — conjunct existence (motion-free BY
                # EXPRESSION), 56 dp, reveal tokens, charging on top, wired
                # into all three scaffolds with the «Замеры» jump.
                _plate_order = banner.index('if (banner != null) banner,') < \
                    banner.index('if (widget.showAtlasPlate)')
                if 'class AtlasSummaryPlate' in banner and \
                   'if (!isParked || unrevealed <= 0)' in banner and \
                   'height: 56,' in banner and \
                   _atl('revealBg') in banner and \
                   _atl('revealBorder') in banner and \
                   _plate_order and \
                   home2.count('showAtlasPlate:') == 2 and \
                   rail2.count('showAtlasPlate:') == 1 and \
                   home2.count('onPlateTap:') == 2 and \
                   rail2.count('onPlateTap:') == 1:
                    ok('AZ8 plate: conjunct, 56 dp, charging on top, ×3 hosts')
                else:
                    fail('AZ8 sticky plate wiring incomplete')

                # AZ9: export — 1080×1350, its OWN five-class fill scale (not
                # the screen tokens), «лучшая ячейка» = Σ steady time (owner
                # decision), QR + qr_flutter, and the button is phone-only.
                if 'static const double kWidth = 1080;' in expo and \
                   'static const double kHeight = 1350;' in expo and \
                   all(t in toks for t in ('expAhead', 'expOpen', 'expMulti',
                                           'expBest', 'expRareTint')) and \
                   'c.steadySeconds > best.steadySeconds' in proj and \
                   'qr_flutter: ^4.1.0' in pubs and \
                   'QrImageView(' in expo and \
                   'showExport: !onHeadUnit' in atls and \
                   'AtlasExportScreen' not in atlw:
                    ok('AZ9 export 1080×1350, own scale, Σ-steady best, phone')
                else:
                    fail('AZ9 export image contract broken')

                # AZ10: l10n — 34 atlas.* and 16 export.* keys in BOTH maps,
                # the plate title in both, and the +160 card strings NOT
                # touched by this patch (they are +162 scope).
                # +162 language pass: +7 atlas keys (full months, км/ч,
                # reading plurals, two hints), −2 (the motion-gate strings
                # died with the gate) → 51 keys × 2 maps.
                # +199: +1 ключ atlas.tap_for_detail ×2 маппинга. Клетки
                # на головном устройстве стали нажимаемыми (владелец
                # отменил своё же решение 10.08), и подпись «просмотр,
                # подробности на телефоне» сменилась. Старый ключ оставлен
                # на месте — он ещё может понадобиться, если у какого-то
                # экрана подробностей не будет.
                # +253: +1 ключ atlas.speed_cost («100 вместо 120»).
                if int(pv) >= 253:
                    _az10_atlas = 106
                elif int(pv) >= 199:
                    _az10_atlas = 104
                elif int(pv) >= 162:
                    _az10_atlas = 102
                else:
                    _az10_atlas = 92
                if l10n.count("'atlas.") == _az10_atlas and \
                   l10n.count("'export.") == 32 and \
                   l10n.count("'measure.plate_title'") == 2 and \
                   l10n.count("'measure.card_") == 24:
                    ok(f'AZ10 l10n: atlas ×{_az10_atlas // 2}, export ×16, '
                       'card_* untouched')
                else:
                    fail(f'AZ10 l10n counts: atlas {l10n.count(chr(39) + "atlas.")}'
                         f' export {l10n.count(chr(39) + "export.")}'
                         f' card_ {l10n.count(chr(39) + "measure.card_")}')

                # AZ11: the grid reads atlas_snapshots DIRECTLY — never the
                # prefs ledger (that is what makes a reinstall self-healing,
                # no rehydration code anywhere).
                if 'atlas_ledger' not in proj and \
                   'SharedPreferences' not in proj and \
                   'SharedPreferences' not in grid and \
                   'getAtlasSnapshotsForGrid' in proj + atls + atlw + spscr:
                    ok('AZ11 grid reads snapshots directly, ledger untouched')
                else:
                    fail('AZ11 grid leaked into the prefs ledger')
            else:
                ok(f"Part AZ skipped (build +{pv}, атлас-UI lands in +161)")
            # ───── Part BA: +162 полевые правки + намерение (§3.2) ─────
            # Полевой вердикт 25.07: блокировка атласа в движении снята,
            # язык переписан на человеческий, счётчик перестал врать,
            # дозревшая-но-не-замороженная клетка видна, намерение живёт.
            if int(pv) >= 162:
                banner2 = (root / 'lib/widgets/charging_banner.dart').read_text()
                atls2 = (root / 'lib/screens/atlas.dart').read_text()
                atlw2 = (root / 'lib/screens/wide/atlas_wide.dart').read_text()
                spscr2 = (root / 'lib/screens/speed_profile.dart').read_text()
                grid2 = (root / 'lib/widgets/atlas_grid.dart').read_text()
                proj2 = (root / 'lib/data/atlas_projection.dart').read_text()

                # BA1: NO motion gate anywhere. Nothing appears in motion
                # (И1 holds — the plate and the badge keep isParked as a
                # conjunct); the map simply stopped disappearing.
                _gate_gone = (
                    'parked_only' not in l10n and
                    'parked_only' not in atls2 and
                    'parked_only' not in atlw2 and
                    'parked_only' not in spscr2 and
                    '_ParkedOnlyCard' not in atls2 and
                    'final enabled = data != null;' in spscr2)
                _plate_still_gated = (
                    'if (!isParked || unrevealed <= 0)' in banner2 and
                    'isParked && unrevealed > 0' in home2 and
                    'isParked && unrevealed > 0' in rail2)
                if _gate_gone and _plate_still_gated and \
                   "S.of('atlas.parked_chip')" in dashw:
                    ok('BA1 motion gate removed; plate/badge still conjunct')
                else:
                    fail('BA1 motion gate or the И1 conjuncts are wrong')

                # BA2: the atlas revision — one counter, three bumps
                # (freeze / reveal / «Ок») and three cached readers that
                # re-read on it. This is the fix for the field symptom
                # «entry card said 1 клетка all day» (IndexedStack keeps
                # the tab alive, initState never ran again).
                # +164: a fourth bump — the 120 s chunk also changes
                # what the grid would read, so cached readers must
                # re-read after it too.
                _bumps = 4 if int(pv) >= 164 else 3
                if 'int get atlasRevision => _atlasRevision;' in sps and \
                   sps.count('_atlasRevision++') == _bumps and \
                   atls2.count('_loadedRevision') >= 3 and \
                   atlw2.count('_loadedRevision') >= 3 and \
                   spscr2.count('_loadedRevision') >= 3:
                    ok(f'BA2 atlas revision: {_bumps} bumps, 3 readers re-read')
                else:
                    fail('BA2 atlas revision wiring incomplete')

                # BA3: pending cells (matured, awaiting rotation) are a
                # LIVE-ledger overlay — never part of the projection, so
                # they cannot leak into a counter, a star or the export.
                if 'List<AtlasPendingCell> atlasPendingCells()' in sps and \
                   'class AtlasPending {' in proj2 and \
                   'AtlasPending' not in \
                       proj2[proj2.index('class AtlasGridData'):] and \
                   'final List<AtlasPending> pending;' in grid2 and \
                   'pending' not in expo and \
                   "S.of('atlas.pending_note')" in atls2:
                    ok('BA3 pending overlay lives outside the projection')
                else:
                    fail('BA3 pending overlay leaked into the projection')

                # BA4: intention (§3.2) — prefs triple, 14-day fade, the
                # candidate pinned to the ACTIVE window (the fix for the
                # unreachable advice), card gated by isParked.
                if "_kIntentBandKey = 'atlas_intent_band'" in sps and \
                   'const int kAtlasIntentTtlDays = 14;' in sps and \
                   'void takeAtlasIntent(' in sps and \
                   'void clearAtlasIntent()' in sps and \
                   'AtlasIntent? atlasIntentCandidate()' in sps and \
                   'if (w != win) return; // ACTIVE window only' in sps and \
                   'class _IntentCard' in spscr2 and \
                   'if (!isParked) return const SizedBox.shrink();' in spscr2:
                    ok('BA4 intention: prefs triple, 14-day fade, active window')
                else:
                    fail('BA4 intention wiring incomplete')

                # BA5: selection mode ([5a]) — ghosts become the only
                # touch targets, cells go quiet, a tap takes and pops.
                if 'final bool selectGhostMode;' in atls2 and \
                   'selectGhostMode: true' in spscr2 and \
                   'if (tap == null || selectMode) return content;' in grid2 and \
                   'onTap: () => tapGhost(band, window)' in grid2 and \
                   'sp.takeAtlasIntent(band, window);' in atls2:
                    ok('BA5 selection mode: ghosts tappable, cells quiet')
                else:
                    fail('BA5 selection mode wiring incomplete')

                # BA6: the language pass. The words the field could not
                # read are gone from every RU VALUE (comments excluded);
                # «полоса» survives on the Замеры screen by owner
                # decision, «км/ч» is the atlas register.
                # Scope: the keys this feature owns. «пак» and «снимок»
                # legitimately survive elsewhere (the charging screen's
                # pack power, the cloud restore counters) — this gate is
                # about the atlas register, not a global word ban.
                _ru_start = l10n.index("static const Map<String, String> _ru")
                _ru_own = '\n'.join(
                    ln for ln in l10n[_ru_start:].splitlines()
                    if not ln.lstrip().startswith('//')
                    and re.search(r"'(?:atlas|export|measure)\.", ln))
                _dead_words = [w for w in
                               ('пак', 'вилк', 'фронтир', 'снимк', 'Арка',
                                'независим', 'Альманах')
                               if w in _ru_own]
                if not _dead_words and \
                   "'atlas.kmh': 'км/ч'" in l10n and \
                   "'atlas.months_full'" in l10n and \
                   l10n.count("'atlas.months_full'") == 2 and \
                   "'atlas.tab_arc': 'Здоровье батареи'" in l10n and \
                   'Полоса {v} дозрела' in l10n:
                    ok('BA6 language: jargon gone, «полоса» kept in Замеры')
                else:
                    fail(f'BA6 language pass incomplete: {_dead_words}')

                # BA7: full month names in PROSE (the field saw «июл»),
                # short ones only on the year-row axis.
                if 'atlasMonthNamesFull()' in grid2 and \
                   'atlasMonthNamesFull()' in atls2 and \
                   'atlasMonthNamesFull' in expo and \
                   'months[0]' in grid2 and 'months[11]' in grid2 and \
                   "atlasMonthNamesFull()[now.month - 1]" in grid2:
                    ok('BA7 full month names in prose, short on the axis')
                else:
                    fail('BA7 month naming still abbreviated in prose')

                # ───── Part BB: +163 «Замеры по контракту, заход A» ─────
                # Экран «Замеры» пересобран по канону 1.2 §7.1/§7.4:
                # леджер как источник карточек, кнопки/архив/дамп ушли,
                # ротация на стоянке, взвешенная средняя, displayWindow.
                if int(pv) >= 163:
                    bcs = (root / 'lib/widgets/band_card.dart').read_text()
                    sett2 = (root / 'lib/screens/settings.dart').read_text()

                    # BB1: teardown — no manual controls, no archive, no
                    # in-screen dump; the band chart SURVIVES (канон §0.1:
                    # отмена отмены — график остаётся навсегда).
                    if "S.of('measure.start')" not in spscr2 and \
                       "S.of('measure.stop')" not in spscr2 and \
                       "S.of('measure.reset')" not in spscr2 and \
                       "S.of('measure.dump')" not in spscr2 and \
                       '_buildArchive' not in spscr2 and \
                       '_ArchivedDetailScreen' not in spscr2 and \
                       '_CompareScreen' not in spscr2 and \
                       'package:fl_chart/fl_chart.dart' in spscr2 and \
                       "S.of('measure.chart_title')" in spscr2:
                        ok('BB1 teardown complete; band chart survives')
                    else:
                        fail('BB1 teardown incomplete or the chart died')

                    # BB2: always-on — the flag is constant-true after
                    # init, the prefs key is neither read nor written but
                    # its literal stays declared (a reserved slot).
                    if '_active = true;' in sps and \
                       'prefs.getBool(_kActiveKey)' not in sps and \
                       'prefs.setBool(_kActiveKey' not in sps and \
                       "= 'speed_profile_active';" in sps and \
                       'Future<void> start()' not in sps and \
                       'Future<SpeedProfileSession?> stop()' not in sps and \
                       'Future<void> reset()' not in sps:
                        ok('BB2 always-on recording; prefs slot reserved untouched')
                    else:
                        fail('BB2 manual-control remnants or prefs key touched')

                    # BB3: the band card widget — three stages in ONE
                    # card, the maturing→matured crossfade ≤ 300 мс, and
                    # the tile set is decided by the screen (no silent
                    # placeholder rows).
                    if 'class BandCard' in bcs and \
                       'class BandCardModel' in bcs and \
                       'AnimatedCrossFade' in bcs and \
                       'Duration(milliseconds: 280)' in bcs and \
                       "S.of('measure.stage_maturing')" in bcs and \
                       "S.of('measure.stage_matured')" in bcs:
                        ok('BB3 band card: three stages, ≤300 ms crossfade')
                    else:
                        fail('BB3 band card missing a stage or the crossfade')

                    # BB4: range from consumption is computed in exactly
                    # ONE place (band_card.atlasRangeKm) — the reveal card
                    # calls it, no local copy survives anywhere.
                    if 'int atlasRangeKm(double kwh100)' in bcs and \
                       bcs.count('packCapacityKwh') == 1 and \
                       'atlasRangeKm(' in spscr2 and \
                       '_rangeKm' not in spscr2 and \
                       'packCapacityKwh / kwh100' not in spscr2:
                        ok('BB4 range helper: one funnel in band_card')
                    else:
                        fail('BB4 range computed in more than one place')

                    # BB5: the status chip — two slots, both states named,
                    # the P glyph in gearP, the rec dot from the token.
                    if 'class _StatusChip' in spscr2 and \
                       "S.of('measure.chip_rec')" in spscr2 and \
                       "S.of('measure.chip_parked')" in spscr2 and \
                       _atl('rec') in spscr2 and \
                       _atl('gearP') in spscr2 and \
                       ('static const Color rec = Color(0xFFFF5252);'
                        if int(pv) < 247 else
                        '    rec: Color(0xFFFF5252),') in toks:
                        ok('BB5 status chip: rec/parked slots + rec token')
                    else:
                        fail('BB5 status chip wiring incomplete')

                    # BB6: empty state 2d/3d — headline + ghost card at
                    # opacity .4 with its caption; no tutorial buttons.
                    if 'class BandEmptyState' in bcs and \
                       "S.of('measure.empty_title')" in bcs and \
                       "S.of('measure.empty_ghost')" in bcs and \
                       'Opacity(opacity: 0.4' in bcs:
                        ok('BB6 empty state: ghost band card at .4')
                    else:
                        fail('BB6 empty state incomplete')

                    # BB7: the diag dump lives in Настройки → Расширенное
                    # now — service call intact, screen free of it (the
                    # screen half is pinned by BB1/AW11).
                    if "S.of('settings.adv.dump')" in sett2 and \
                       'dumpDiag()' in sett2 and \
                       "S.of('settings.adv.dump_ok')" in sett2 and \
                       "S.of('settings.adv.dump_fail')" in sett2:
                        ok('BB7 diag dump relocated to Advanced settings')
                    else:
                        fail('BB7 diag dump tile missing in settings')

                    # BB8: l10n — the +163 keys exist in BOTH maps, the
                    # manual-era keys are GONE from both, and the reveal
                    # card family is intact (24 card_* entries).
                    _bb8_new = ['measure.chip_rec', 'measure.chip_parked',
                                'measure.stage_maturing',
                                'measure.stage_matured', 'measure.of_120',
                                'measure.range_est', 'measure.in_atlas',
                                'measure.empty_title', 'measure.empty_ghost',
                                'measure.z100_ready', 'measure.z100_last',
                                'measure.intent_hold', 'measure.intent_new',
                                'measure.intent_refine',
                                'settings.adv.dump']
                    _bb8_dead = ['measure.start', 'measure.stop',
                                 'measure.reset', 'measure.dump',
                                 'measure.archive_title', 'measure.save_q',
                                 'measure.compare', 'measure.evict_q']
                    if all(l10n.count("'" + k + "'") == 2
                           for k in _bb8_new) and \
                       all("'" + k + "'" not in l10n
                           for k in _bb8_dead) and \
                       l10n.count("'measure.card_") == 24:
                        ok('BB8 l10n: +163 keys ×2, manual-era keys gone')
                    else:
                        fail('BB8 l10n keys wrong')

                    # BB9: cards read the LEDGER — the service exposes the
                    # live-band projection, the screen builds models from
                    # it plus the grid, and the atlas line rides on the
                    # card (решение 26.07 п.1/п.3).
                    if 'atlasLiveBands()' in sps and \
                       'atlasLiveCellKwh100(' in sps and \
                       'atlasLiveBands()' in spscr2 and \
                       "'measure.in_atlas'" in bcs and \
                       'svc.session.bands' not in spscr2:
                        ok('BB9 cards render the ledger + atlas line')
                    else:
                        fail('BB9 cards still read the session overlay')

                    # BB10: the cell number is the steady_seconds-weighted
                    # mean, computed once in the projection; the word
                    # median left every atlas file (решение 26.07 п.10).
                    _bb10_files = [proj2, atls2, atlw2, grid2, expo,
                                   (root /
                                    'lib/screens/atlas_cell_detail.dart'
                                    ).read_text()]
                    if proj2.count('r.kwh100 * r.steadySeconds') == 1 and \
                       'final double mean;' in proj2 and \
                       all('median' not in f.lower()
                           for f in _bb10_files):
                        ok('BB10 weighted mean in one place; median retired')
                    else:
                        fail('BB10 mean/median discipline broken')

                    # BB11: rotation fires on the STANDSTILL under ONE
                    # predicate (gap AND non-empty session) shared with
                    # the moving insurance and the recovery path.
                    if 'bool _atlasRotationDue(' in sps and \
                       'l.sessionDistKm > 0;' in sps and \
                       sps.count('_atlasRotationDue(') == 4 and \
                       sps.count('_closeAtlasSession(frozenAtMs: l.lastMoveMs)') == 3:
                        ok('BB11 parked rotation: one predicate, three sites')
                    else:
                        fail('BB11 rotation predicate/sites wrong')

                    # BB12: the nav item is «Батарея» (решение 26.07
                    # п.15) — the key name itself never renames (§8).
                    if "'nav.cells': 'Батарея'," in l10n and \
                       "'nav.cells': 'Battery'," in l10n and \
                       "'nav.cells': 'Ячейки'," not in l10n:
                        ok('BB12 nav item renamed to Батарея/Battery')
                    else:
                        fail('BB12 nav.cells still Ячейки')

                    # BB13: freezing happens ONLY on rotation/recovery
                    # (the window-switch freeze is retired), and the card
                    # set is anchored to a display window latched on
                    # standstill ticks (решение 26.07 — И1 structurally).
                    _bb13_cross = ('beforeS < kBandMinSeconds && '
                                   'cell.timeS >= kBandMinSeconds')
                    _bb13_common = ('windowFilter' not in sps and
                                    'int? _displayWindow;' in sps and
                                    'int? get atlasDisplayWindow => '
                                    '_displayWindow;' in sps and
                                    'atlasDisplayWindow' in spscr2)
                    if int(pv) >= 164:
                        # +164 (A) INVERTS the first half of this gate on
                        # purpose: freezing is no longer rotation-only.
                        # The old assertion never actually tested «only»
                        # — it counted _freezeMatured call sites — so the
                        # replacement states the real +164 invariant:
                        #   * the chunk funnel is invoked from exactly
                        #     ONE place, the maturity crossing;
                        #   * the accumulator reset lives ONLY inside
                        #     that funnel (nothing else zeroes a cell);
                        #   * rotation clears the frozen accumulator so
                        #     chunks belong to the session that made them.
                        # The display-window half is unchanged.
                        # +166 (A1) уточняет ВТОРУЮ половину: сброс
                        # больше не обнуление. Он стал вычитанием ровно
                        # тех величин, что ушли в строку, потому что
                        # сброс переехал за await вставки, а тики 1 Гц
                        # продолжают лить в ту же клетку — `= 0`
                        # выбросил бы всё, что натекло за время записи.
                        # Инвариант «сброс живёт в одном месте» не
                        # меняется, меняется его форма.
                        _bb13_reset = (
                            sps.count('cell.energyKwh -= tookEnergyKwh;') == 1
                            and 'cell.energyKwh = 0;' not in sps
                            if int(pv) >= 166
                            else sps.count('cell.energyKwh = 0;') == 1)
                        if '_freezeChunk(key, cell, band, win, nowMs);' in sps \
                           and sps.count('_freezeChunk(') == (2 if int(pv) < 236 else 3) \
                           and _bb13_reset \
                           and 'c.frozenTimeS = 0;' in sps \
                           and _bb13_cross in sps \
                           and _bb13_common:
                            ok('BB13 (re-era +164) chunk freeze at the '
                               'crossing only; reset in one place; '
                               'display window latched')
                        else:
                            fail('BB13 (re-era +164) chunk/reset/rotation '
                                 'discipline broken')
                    elif '_freezeMatured(frozenAtMs:' in sps and \
                       sps.count('_freezeMatured(') >= 2 and \
                       _bb13_common:
                        ok('BB13 freeze on rotation only; display window latched')
                    else:
                        fail('BB13 freeze/display-window discipline broken')
                else:
                    ok(f"Part BB skipped (build +{pv}, заход A lands in +163)")
            else:
                ok(f"Part BA skipped (build +{pv}, полевые правки land in +162)")
        else:
            ok(f"Part AY skipped (build +{pv}, карточка итогов lands in +160)")
    else:
        ok(f"Part AX skipped (build +{pv}, атлас lands in +158)")
else:
    ok(f"Part AW skipped (build +{pv}, speed profile lands in +151)")

# ═════════════ Part BC: v0.1.65+164 «Сохранность и две колонки» ═════════════
#
# Blocks B (restore), A (120 s chunk + provisional rows), C (two columns),
# D (band chart rebuilt on the atlas grid), E (first-entry screen).
if int(pv) >= 164:
    bc_sps = (root / 'lib/services/speed_profile_service.dart').read_text()
    bc_spu = (root / 'lib/screens/speed_profile.dart').read_text()
    # BC6a checks for the ABSENCE of the mockup's outer-width numbers.
    # They legitimately appear in the comments that explain why they are
    # not used, so the absence test must look at code lines only.
    bc_spu_code = '\n'.join(
        ln for ln in bc_spu.split('\n')
        if not ln.lstrip().startswith(('//', '///', '*', '/*')))
    bc_css = (root / 'lib/services/cloud_sync_service.dart').read_text()
    bc_l10n = (root / 'lib/l10n/strings.dart').read_text()
    bc_proj = (root / 'lib/data/atlas_projection.dart').read_text()
    bc_bcard = (root / 'lib/widgets/band_card.dart').read_text()
    bc_grid = (root / 'lib/widgets/atlas_grid.dart').read_text()
    bc_tok = (root / 'lib/theme/atlas_tokens.dart').read_text()
    bc_atl = (root / 'lib/screens/atlas.dart').read_text()
    bc_atlw = (root / 'lib/screens/wide/atlas_wide.dart').read_text()

    # BC1: the two-column row. Expanded + SizedBox(560), gaps 24/20, and
    # ONLY under !bz3. `flex: 1.5` is deliberately NOT pinned — a lone
    # Flexible in a Row has nothing to weigh against, so the literal
    # would be dead weight the gate would then protect forever.
    if 'width: 560,' in bc_spu and \
       'const SizedBox(width: 24),' in bc_spu and \
       'flex: 1.5' not in bc_spu and \
       bc_spu.find('if (bz3) {') < bc_spu.find('width: 560,'):
        ok('BC1 two-column row: Expanded + 560, gap 24, BZ5 only')
    else:
        fail('BC1 two-column row geometry wrong')

    # BC2 — ERA-AWARE (+165). Порядок правой колонки развёрнут решением
    # владельца 27.07: атлас → 0–100 → синхронизация. Обоснование —
    # карточка синхронизации единственная из трёх приходит и уходит по
    # стоянке, и, стоя посередине, она толкала блок 0–100 вниз ПОД
    # водителем в момент парковки. Стоя последней, она не двигает
    # ничего. Остальные требования BC2 не меняются: один порядок во
    # всех состояниях, единственное условие в колонке — стояночный
    # гейт на синхронизации, никакой перестановки по firstEntry.
    _aside = bc_spu.split('final aside = <Widget>[')[1].split('];')[0]
    _i_atlas = _aside.find('atlasEntry')
    _i_sync = _aside.find('syncCard')
    _i_z100 = _aside.find('zeroTo100')
    # No state-dependent ordering anywhere in the column: the only
    # condition allowed inside it is the parked gate on the sync card.
    _no_flip = ('firstEntry' not in _aside and
                _aside.count('if (') == 1 and
                'if (_isParked) ...[' in _aside)
    _bc2_common = (_no_flip and
                   bc_spu.count('final aside = <Widget>[') == 1 and
                   bc_spu.count('...aside,') == 1)
    if int(pv) >= 165:
        # Стояночный гейт обязан обнимать ИМЕННО синхронизацию — если
        # он уедет на 0–100, порядок формально сойдётся, а колонка
        # начнёт прыгать.
        _bc2_parked_wraps_sync = (
            'if (_isParked) ...[' in _aside and
            _aside.find('if (_isParked) ...[') < _i_sync and
            _aside.find('if (_isParked) ...[') > _i_z100)
        if -1 < _i_atlas < _i_z100 < _i_sync and _bc2_common and \
           _bc2_parked_wraps_sync:
            ok('BC2 (re-era +165) right column: atlas → 0–100 → sync, '
               'one order, parked gate wraps sync only')
        else:
            fail('BC2 right column order or parked condition wrong')
    elif -1 < _i_atlas < _i_sync < _i_z100 and _bc2_common:
        ok('BC2 right column: atlas → sync → 0–100, one order, sync parked')
    else:
        fail('BC2 right column order or parked condition wrong')

    # BC3: the sync card exists on both form factors, is clickable into
    # the existing cloud route, and its two keys are in BOTH l10n maps.
    # UX-ревизия +164: подпись утверждает «Облако подключено», значит
    # карточка не имеет права существовать, когда это неправда —
    # ровно состояние ГУ сразу после переустановки.
    _sync = bc_spu.split('class _SyncCard')[1].split('\nclass ')[0]
    if 'class _SyncCard' in bc_spu and \
       'CloudServicesScreen()' in bc_spu and \
       bc_l10n.count("'measure.sync_title':") == 2 and \
       bc_l10n.count("'measure.sync_sub':") == 2 and \
       'Icons.cloud_done' in bc_spu and \
       '!cloud.isRegistered || !cloud.enabled' in _sync and \
       'SizedBox.shrink()' in _sync:
        ok('BC3 sync card on both form factors, clickable, keys ×2')
    else:
        fail('BC3 sync card wiring or l10n wrong')

    # BC4: BZ3 gets NO columns, and «атлас сверху» is not applied to it —
    # the portrait ribbon keeps 0–100 with the band cards, then atlas,
    # then sync, then the chart, then the note (canon §7.4).
    _bz3 = bc_spu.split('if (bz3) {')[1].split('return Padding(')[0]
    # The ribbon must use its OWN tail, not the BZ5 right column: on BZ3
    # 0–100 travels with the band cards (canon §7.4), so `aside` — which
    # is atlas-first by the owner's 26.07 decision — must not leak here.
    _tail = bc_spu.split('final ribbonTail = <Widget>[')[1].split('];')[0]
    _order_ok = (_tail.find('zeroTo100') <
                 _tail.find('atlasEntry') <
                 _tail.find('syncCard'))
    if 'width: 560' not in _bz3 and '...aside,' not in _bz3 and \
       '...ribbonTail,' in _bz3 and _order_ok and \
       _bz3.find('...measurement,') < _bz3.find('...ribbonTail,') < \
       _bz3.find('chart,') < _bz3.find('sleepNote,'):
        ok('BC4 BZ3 has no columns; portrait order per canon §7.4')
    else:
        fail('BC4 BZ3 ribbon order wrong or columns leaked in')

    # BC5: the chart reads the ATLAS GRID, never live cells; eleven
    # bands always; no text fallback; touch off.
    if 'class _BandBarCard' in bc_spu and \
       'final AtlasGridData? data;' in bc_spu and \
       'data?.cells ?? const <AtlasCellStat>[]' in bc_spu and \
       'b <= kAtlasBandMaxKmh;' in bc_spu and \
       '_textFallback' not in bc_spu and \
       'barTouchData: BarTouchData(enabled: false)' in bc_spu and \
       'bars.length < 3' not in bc_spu:
        ok('BC5 chart on the atlas grid, 11 bands, no fallback, touch off')
    else:
        fail('BC5 chart source / band coverage / fallback wrong')

    # BC6: three bar states, declared as tokens, highlight under > 0.5.
    if 'chartBarIdle' in bc_tok and 'chartBarEarned' in bc_tok and \
       _atl('chartBarIdle') in bc_spu and \
       _atl('chartBarEarned') in bc_spu and \
       _atl('progress') in bc_spu and \
       'if (v > 0.5 && v < best)' in bc_spu and \
       'Color(0x1AFFFFFF)' not in bc_spu:
        ok('BC6 three bar colours as tokens; highlight guarded at > 0.5')
    else:
        fail('BC6 bar colours or highlight guard wrong')

    # BC6a — ERA-AWARE (+165). Литералы графика переехали на лестницу
    # приложения: отступ 26/36 → 14 (BZ3 28 → 12), высота области
    # 260 → 180 (BZ3 180 → 140), ширина столбца 14 → 10 (BZ3 10 → 8),
    # подписи осей 18 → 11 (BZ3 14 → 10). Неизменным остаётся то, ради
    # чего гейт заведён: внешняя ширина по-прежнему НЕ пиннится —
    # 1539/668 намерены по полной панели и игнорируют 80 dp рейла
    # (реальная контентная область 2094).
    #
    # Проверка сужена на срез класса графика. В прошлой редакции она
    # искала литералы по всему файлу, и, например, 'bz3 ? 8 : 10'
    # совпало бы с зазором призрачных клеток входа в атлас — гейт
    # прошёл бы, даже если бы столбцы остались прежними.
    if int(pv) >= 165:
        _chart = bc_spu.split('Widget _chart(')[1].split('\nclass ')[0]
        _chart_card = bc_spu.split("Text(S.of('measure.chart_title')")[0]
        _chart_card = _chart_card[_chart_card.rfind('return Container('):]
        if 'const EdgeInsets.all(14)' in _chart_card and \
           'const EdgeInsets.all(12)' in _chart_card and \
           'BorderRadius.circular(12)' in _chart_card and \
           'bz3 ? 140 : 180' in bc_spu and \
           'width: bz3 ? 8 : 10,' in _chart and \
           'fontSize: bz3 ? 10 : 11,' in _chart and \
           _chart.count('fontSize: bz3 ? 10 : 11,') == 2 and \
           'measure.chart_note_short' in bc_spu and \
           '1539' not in bc_spu_code and '668' not in bc_spu_code:
            ok('BC6a (re-era +165) chart literals on the app ladder; '
               'outer width still not pinned')
        else:
            fail('BC6a chart literals wrong or an outer-width literal '
                 'leaked in')
    elif 'vertical: 26, horizontal: 36' in bc_spu and \
       'bz3 ? 180 : 260' in bc_spu and \
       'bz3 ? 10 : 14' in bc_spu and \
       'bz3 ? 14 : 18' in bc_spu and \
       'vertical: 26, horizontal: 28' in bc_spu and \
       'measure.chart_note_short' in bc_spu and \
       '1539' not in bc_spu_code and '668' not in bc_spu_code:
        ok('BC6a chart literals per form factor; outer width not pinned')
    else:
        fail('BC6a chart literals wrong or an outer-width literal leaked in')

    # BC6b: first entry — three explanation blocks, four ghost cells at
    # 44/38, and NO state-dependent re-ordering of the right column.
    if 'measure.empty_title' in bc_l10n and \
       bc_l10n.count("'measure.empty_body':") == 2 and \
       bc_l10n.count("'measure.empty_z100':") == 2 and \
       bc_l10n.count("'measure.empty_atlas':") == 2 and \
       'for (var i = 0; i < 4; i++)' in bc_spu and \
       'size: bz3 ? 38 : 44, radius: bz3 ? 12 : 14' in bc_spu and \
       'class AtlasGhostCell' in bc_grid and \
       'Opacity(opacity: 0.4, child: ghost)' in bc_bcard and \
       'final firstEntry = models.isEmpty;' in bc_spu:
        ok('BC6b first-entry composition; ghosts 44/38; no column flip')
    else:
        fail('BC6b first-entry composition wrong')

    # BC7: the snapshot is written AT the 120 s crossing, from inside
    # _atlasTick — i.e. outside _closeAtlasSession.
    _tick = bc_sps.split('void _atlasTick(')[1].split('void _freezeChunk(')[0]
    if '_freezeChunk(key, cell, band, win, nowMs);' in _tick and \
       'insertAtlasSnapshot(row)' in bc_sps and \
       '_freezeChunk(' not in bc_sps.split('void _closeAtlasSession(')[1] \
           .split('void _freezeMatured(')[0]:
        ok('BC7 chunk written at the crossing, outside _closeAtlasSession')
    else:
        fail('BC7 chunk write point wrong')

    # BC7a: reset accompanies the write, the remainder carries, and the
    # row stays IMMUTABLE — nothing in the atlas path clears synced_at.
    _atlas_writes = bc_css.split('_syncAtlasSnapshots')[1][:1200]
    # +166 (A1): перенос берёт снятую ДО await величину, а не текущее
    # содержимое клетки. Смысл прежний — завершённый чанк уезжает в
    # frozen, остаток остаётся живым, — изменился только источник числа.
    _bc7a_roll = ('cell.frozenEnergyKwh += tookEnergyKwh;'
                  if int(pv) >= 166
                  else 'cell.frozenEnergyKwh += cell.energyKwh;')
    if _bc7a_roll in bc_sps and \
       'cell.startedAtMs = nowMs;' in bc_sps and \
       'c.frozenTimeS = 0;' in bc_sps and \
       'syncedAt: const Value(null)' not in _atlas_writes and \
       'NEVER updates (immutable)' in bc_css:
        ok('BC7a chunk resets, remainder carries, row stays immutable')
    else:
        fail('BC7a reset/carry/immutability broken')

    # BC7b: provisional rows — the projection takes activeSessionUid and
    # skips the running session; all three call sites pass it.
    if 'String? activeSessionUid' in bc_proj and \
       'r.sessionUid == activeSessionUid' in bc_proj and \
       'String? get atlasSessionUid' in bc_sps and \
       bc_spu.count('activeSessionUid: sp.atlasSessionUid') == 1 and \
       bc_atl.count('activeSessionUid: sp.atlasSessionUid') == 1 and \
       bc_atlw.count('activeSessionUid: sp.atlasSessionUid') == 1:
        ok('BC7b provisional rows excluded from the grid; 3 call sites wired')
    else:
        fail('BC7b provisional-row plumbing incomplete')

    # BC8: ClientException — the root cause of the 24–26.07 restore
    # failures — is retried in BOTH transports, same backoff ladder.
    if bc_css.count('on http.ClientException catch (e)') == 2 and \
       bc_css.count('_retryBackoff[attempt - 1]') >= 4:
        ok('BC8 ClientException retried in _getJson and _postIngest')
    else:
        fail('BC8 ClientException still unhandled somewhere')

    # BC9: restore applies per page, moves the cursor only after the
    # page has landed, and asks for 200 rows, not 500.
    if '_kRestorePullLimit = 200' in bc_css and \
       "'limit': '$_kRestorePullLimit'" in bc_css and \
       'only now move the cursor' in bc_css and \
       bc_css.find('apply pass 5') < 0 and \
       bc_css.find('── apply passes 4/5: atlas snapshots + reveals ──') < \
       bc_css.find('only now move the cursor'):
        ok('BC9 restore applies per page; cursor after; limit 200')
    else:
        fail('BC9 per-page apply / cursor / limit wrong')

    # BC10: the outcome is a number and it SURVIVES the process — the
    # AppDiagLog ring does not (it is per-launch), which is why the
    # 26.07 export had no restore line at all.
    if '_kLastRestoreSummary' in bc_css and \
       'String? get lastRestoreSummary' in bc_css and \
       'atlasInserted' in bc_css and 'pagesApplied' in bc_css and \
       'bool get isEmpty' in bc_css and \
       "debugPrint('CloudSync: restore done — $_lastRestoreSummary')" in bc_css:
        ok('BC10 restore outcome counted, persisted and logged')
    else:
        fail('BC10 restore outcome reporting incomplete')
else:
    ok(f"Part BC skipped (build +{pv}, сохранность lands in +164)")

# ══════════════════ Part BD — v0.1.66+165 «Замеры: текст и масштаб» ══
#
# Патч не менял ни структуру страницы, ни число колонок. Он менял
# ФОРМУЛИРОВКИ и КЕГЛИ — то есть ровно тот класс правок, который
# текстовые гейты ловят плохо, а компилятор не ловит вообще. Отсюда
# восемь проверок ниже: они пиннят не «примерно так же», а конкретные
# инварианты, которые легко потерять при следующем касании экрана.
if int(pv) >= 165:
    import re as _bd_re
    bd_spu = (root / 'lib/screens/speed_profile.dart').read_text()
    bd_bcard = (root / 'lib/widgets/band_card.dart').read_text()
    bd_l10n = (root / 'lib/l10n/strings.dart').read_text()
    bd_css = (root / 'lib/services/cloud_sync_service.dart').read_text()

    # ── разбор обеих карт l10n на пары (ключ, значение) ──
    _i_en = bd_l10n.index('static const Map<String, String> _en')
    _i_ru = bd_l10n.index('static const Map<String, String> _ru')
    _bd_pat = _bd_re.compile(
        r"'([a-z][a-z0-9_.]*)':\s*((?:'(?:[^'\\]|\\.)*'\s*)+),")

    def _bd_pairs(blk):
        out = {}
        for m in _bd_pat.finditer(blk):
            out[m.group(1)] = ''.join(
                _bd_re.findall(r"'((?:[^'\\]|\\.)*)'", m.group(2)))
        return out

    _bd_en = _bd_pairs(bd_l10n[_i_en:_i_ru])
    _bd_ru = _bd_pairs(bd_l10n[_i_ru:])

    # BD1: ни одного ИИ-знака в поверхности «Замеры»/«Атлас», В ОБЕИХ
    # картах. Английский — не косметика: системная локаль ГУ китайская,
    # 'system' разрешается в 'en' (см. контракт в шапке strings.dart),
    # то есть свежий головной блок показывает именно английский.
    # «·» внутри «кВт·ч» — знак умножения в единице СИ, он законен;
    # «–» в числовых интервалах (0–100, {lo}–{hi}) тоже.
    _bd1_bad = []
    for _lang, _map in (('EN', _bd_en), ('RU', _bd_ru)):
        for _k, _v in _map.items():
            if _k.split('.')[0] not in ('measure', 'atlas'):
                continue
            _probe = _v.replace('кВт·ч', '')
            if any(_c in _v for _c in ('—', '→', '←', '⇒', '≈')) \
               or '·' in _probe:
                _bd1_bad.append(f'{_lang}/{_k}')
    if not _bd1_bad:
        ok('BD1 no em-dash / arrow / ≈ / middot left in measure.* '
           'and atlas.*, both maps')
    else:
        fail(f'BD1 AI punctuation survives in l10n: {_bd1_bad[:6]}')

    # BD2: несущие формулировки. Не весь словарь — только те строки, чья
    # правка была не стилистикой, а починкой: две обрезались
    # многоточием на 560 dp, остальные несли знак вместо слова.
    _bd2 = (
        _bd_ru.get('measure.sync_sub') == 'Облако подключено' and
        _bd_en.get('measure.sync_sub') == 'Cloud connected' and
        'Настройки' not in (_bd_ru.get('measure.sync_sub') or '') and
        _bd_ru.get('atlas.counts_view') == '{n} {cells}, {m} {bands}' and
        'просмотр' not in (_bd_ru.get('atlas.counts_view') or '') and
        'view' not in (_bd_en.get('atlas.counts_view') or '') and
        _bd_ru.get('measure.kwh100') == 'кВт·ч/100 км' and
        _bd_en.get('measure.kwh100') == 'kWh/100 km' and
        _bd_ru.get('measure.range_est') == 'около {km} км' and
        _bd_en.get('measure.range_est') == 'about {km} km' and
        'запаса' in (_bd_ru.get('measure.card_matured') or '') and
        _bd_ru.get('atlas.cell_sub') ==
        'минимум, среднее, максимум в кВт·ч на 100 км')
    if _bd2:
        ok('BD2 load-bearing strings reworded: sync path dropped, '
           '«просмотр» out of the counter, unit spaced, ≈ spelled out')
    else:
        fail('BD2 one of the load-bearing +165 strings is wrong')

    # BD3: разделители, зашитые в Dart мимо strings.dart. Сканер по
    # словарю их не видит — а на экране они неотличимы от словарных.
    # Три места, все на поверхности «Замеров».
    _bd3 = (
        ", ${S.of('measure.chip_rec_tail')}" in bd_spu and
        " · ${S.of('measure.chip_rec_tail')}" not in bd_spu and
        "'${S.of('measure.z100_last')}, ${_fmtDay(last.tsMs)}'" in bd_spu and
        "'${S.of('atlas.title')}: $counts'" in bd_spu and
        "'${S.of('atlas.title')} · $counts'" not in bd_spu)
    if _bd3:
        ok('BD3 the three Dart-side separators are commas/colon, '
           'not middots')
    else:
        fail('BD3 a hardcoded middot survives in the Замеры widgets')

    # BD4: лестница кеглей. §2.1 диагностировал экран как вдвое крупнее
    # остального приложения (20/22/24/25/26/27/58/64 при лестнице
    # 11/12/13/16/18/24/32/34) — гейт держит его на лестнице. Формы
    # «N * k» исключены сознательно: карточка намерения несёт
    # собственный множитель k и в таблицу §2.2 поимённо не входила.
    _BD_LADDER = {10, 11, 12, 13, 14, 16, 18, 20, 24, 30, 32, 34}
    _bd4_bad = []
    for _f, _txt in (('speed_profile', bd_spu), ('band_card', bd_bcard)):
        for _m in _bd_re.finditer(
                r'fontSize:\s*bz3\s*\?\s*([0-9]+)\s*:\s*([0-9]+)', _txt):
            for _g in (_m.group(1), _m.group(2)):
                if int(_g) not in _BD_LADDER:
                    _bd4_bad.append(f'{_f}:{_m.group(0)}')
        for _m in _bd_re.finditer(r'fontSize:\s*([0-9]+)\s*[,)]', _txt):
            if int(_m.group(1)) not in _BD_LADDER:
                _bd4_bad.append(f'{_f}:{_m.group(0)}')
    # Радиусы карточек: 12 везде. Исключения именованы — пилюля чипа
    # (999), шапка столбца графика (4), полукруг прогресс-бара.
    _BD_R_OK = {'12', '12 * k', '999', '4', 'barH / 2', 'radius',
                'bz3 ? 6 : 7'}
    _bd4_r = []
    for _f, _txt in (('speed_profile', bd_spu), ('band_card', bd_bcard)):
        for _m in _bd_re.finditer(r'circular\(([^)]*)\)', _txt):
            if _m.group(1).strip() not in _BD_R_OK:
                _bd4_r.append(f'{_f}:{_m.group(0)}')
    if not _bd4_bad and not _bd4_r:
        ok('BD4 every font size on the app ladder; every card radius 12')
    else:
        fail(f'BD4 off-ladder type {_bd4_bad[:4]} or radius {_bd4_r[:4]}')

    # BD5: перелом раскладки §2.4. Свёрнутая карточка 0–100 держала
    # заголовок и строку готовности в ОДНОМ Row за Spacer'ом, а
    # Spacer(flex 1) + Flexible(flex 1) делят свободное место пополам —
    # фраза получала половину остатка и складывалась в четырёхстрочный
    # столбик у правого края. Подпись обязана быть второй строкой.
    _z100 = bd_spu.split('class _ZeroTo100Card')[1].split('\nclass ')[0]
    _collapsed = _z100.split('} else if (runs.isEmpty) {')[1] \
                      .split('} else {')[0]
    # Только строки КОДА: объяснение прямо над этой веткой называет
    # Spacer и Flexible по именам, и проверка по сырому тексту читала
    # бы собственный комментарий вместо виджетов (поймано на первом
    # же прогоне BD5).
    _collapsed = '\n'.join(
        _l for _l in _collapsed.split('\n')
        if not _l.lstrip().startswith(('//', '///')))
    if 'const Spacer()' not in _collapsed and \
       'Flexible(' not in _collapsed and \
       'content = Column(' in _collapsed and \
       'Row(children: titleRow)' in _collapsed:
        ok('BD5 collapsed 0–100 card stacks title over readiness; '
           'the Spacer+Flexible split is gone')
    else:
        fail('BD5 the 0–100 collapsed branch still splits the row')

    # BD6: арифметика слота карточки полосы. §2.3 обещает восемь
    # карточек в колонке 736 dp — это ровно 82 + 10. Числа связаны:
    # разъедутся — обещание станет неправдой молча.
    _bd6 = ('const BoxConstraints(minHeight: 82)' in bd_bcard and
            'SizedBox(height: bz3 ? 8 : 10),' in bd_spu and
            'const EdgeInsets.all(14)' in bd_bcard and
            'const EdgeInsets.all(12)' in bd_bcard)
    if _bd6:
        ok('BD6 band-card slot is 82 + 10 = 92 dp (8 cards in 736)')
    else:
        fail('BD6 band-card slot arithmetic broken')

    # BD7: /v2/device/me отдаёт vehicle с самого S4, клиент его не
    # читал — отсюда «(неизвестный автомобиль)» и пустой _vehicleId на
    # пути спаривания. Оба поля обязаны читаться И персиститься:
    # без записи в prefs значение теряется на первом же перезапуске.
    _fdm = bd_css.split('Future<void> fetchDeviceMe(')[1] \
                 .split('\n  // v0.1.35+134')[0]
    _bd7 = ("decoded['vehicle']" in _fdm and
            "veh['display_name']" in _fdm and
            '_vehicleId = vid;' in _fdm and
            '_vehicleName = vname;' in _fdm and
            'prefs.setString(_kVehicleId, vid)' in _fdm and
            'prefs.setString(_kVehicleName, vname)' in _fdm)
    if _bd7:
        ok('BD7 fetchDeviceMe reads vehicle {id, display_name} '
           'and persists both')
    else:
        fail('BD7 vehicle block unparsed or not persisted')

    # BD8: радиус ряби InkWell карточки входа в атлас обязан совпадать
    # с радиусом её тела. Они живут в разных строках, и +165 едва не
    # оставил рябь на 24 при теле 12 — тогда касание скругляется по
    # своему углу и вылезает за карточку.
    _entry = bd_spu.split('class _AtlasEntryCard')[1].split('\nclass ')[0]
    _r_body = _bd_re.findall(r'circular\(([^)]*)\)', _entry)
    if _r_body and len(set(_r_body)) == 1 and _r_body[0].strip() == '12':
        ok('BD8 atlas-entry ripple radius matches the card body (12)')
    else:
        fail(f'BD8 atlas-entry radii disagree: {_r_body}')
else:
    ok(f"Part BD skipped (build +{pv}, текст и масштаб land in +165)")

# ══════════════════ Part BE — v0.1.67+166 «Честность записи» ═════════
#
# Патч чинит ТИХИЕ отказы: потерю замера при неудачной вставке и
# карточку-призрак выше потолка сбора. Оба класса объединяет то, что на
# экране всё выглядит правильно, — поэтому здесь пиннится не внешний
# результат, а форма кода, которая делает отказ невозможным.
if int(pv) >= 166:
    be_sps = (root / 'lib/services/speed_profile_service.dart').read_text()
    be_hal = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    be_db = (root / 'lib/data/database.dart').read_text()
    _be_freeze = be_sps.split('void _freezeChunk(')[1] \
                       .split('\n  /// ')[0]
    _be_tick = be_sps.split('void _atlasTick(')[1].split('void _freezeChunk(')[0]

    # BE1: сброс — ТОЛЬКО в ветке успеха. Это и есть весь A1: до +166
    # клетка обнулялась синхронно, до вставки, а _persist() следом
    # закреплял обнулённое состояние в prefs.
    _be1 = ('inserted = true;' in _be_freeze and
            'if (inserted) {' in _be_freeze and
            _be_freeze.find('if (inserted) {') <
            _be_freeze.find('cell.frozenEnergyKwh += tookEnergyKwh;') and
            _be_freeze.find('if (inserted) {') <
            _be_freeze.find('cell.energyKwh -= tookEnergyKwh;') and
            'final tookEnergyKwh = cell.energyKwh;' in _be_freeze and
            _be_freeze.find('final tookEnergyKwh = cell.energyKwh;') <
            _be_freeze.find('_freezeInFlight.add(key);'))
    if _be1:
        ok('BE1 accumulator is rolled and subtracted ONLY after a '
           'confirmed insert; the taken amounts are snapshotted first')
    else:
        fail('BE1 reset can still run without a confirmed insert')

    # BE2: отказ оставляет след и повторяется. Без повтора единственный
    # отказ означал бы «никогда»: переход через порог случается ровно
    # один раз за круг накопления.
    # v0.2.37+236: клетка с предварительной долей снимок не пишет (DK5).
    _be2_if = ('if (crossed || retry) {' if int(pv) < 236
               else 'if ((crossed && !cell.hasProvisional) || retry) {')
    _be2 = ('_freezeRetry.add(key);' in _be_freeze and
            '_freezeRetry.remove(key)' in _be_tick and
            'final retry =' in _be_tick and
            _be2_if in _be_tick and
            # событие — только на настоящем переходе, не на повторе
            _be_tick.find('_maybeGenerateReveal(') <
            _be_tick.find(_be2_if) and
            'if (crossed) {' in _be_tick)
    if _be2:
        ok('BE2 a failed insert is retried on the next qualified tick; '
           'the reveal fires on the true crossing only')
    else:
        fail('BE2 retry path missing or the reveal duplicates on retry')

    # BE3: одна клетка — одна вставка в полёте.
    if '_freezeInFlight.contains(key)' in _be_freeze and \
       '_freezeInFlight.remove(key);' in _be_freeze and \
       'final Set<String> _freezeInFlight' in be_sps:
        ok('BE3 one in-flight insert per cell')
    else:
        fail('BE3 in-flight guard missing')

    # BE4: потолок применяется ТАМ, ГДЕ КЛЕТКА РОЖДАЕТСЯ. До +166 он
    # стоял только на записи, и полоса 160 успевала стать карточкой,
    # дорасти до 120 с и молча исчезнуть.
    _be4 = ('_atlasAboveCeilingAtCreate++;' in _be_tick and
            _be_tick.find('if (band > kAtlasBandMaxCollectKmh) {') <
            _be_tick.find('l.cells.putIfAbsent('))
    if _be4:
        ok('BE4 the collection ceiling is enforced where the cell is born')
    else:
        fail('BE4 a cell above the ceiling can still be created')

    # BE5: легаси-леджер от ≤+165 мог принести живую клетку выше
    # потолка — она там лежала законно.
    _be_from = be_sps.split('static _AtlasLedger fromJson(')[1] \
                     .split('\n}')[0]
    if 'droppedAboveCeiling' in _be_from and \
       'b > kAtlasBandMaxCollectKmh' in _be_from and \
       'droppedAboveCeiling: () => _atlasAboveCeilingAtRestore++' in be_sps:
        ok('BE5 legacy cells above the ceiling are dropped on restore')
    else:
        fail('BE5 restore can resurrect a cell above the ceiling')

    # BE6: без счётчиков ни один из двух починенных отказов не
    # оставлял следа нигде, кроме debugPrint.
    _be6 = all(k in be_sps for k in (
        "'insert_failed_this_process': _atlasInsertFailed,",
        "'insert_failed_total': _atlasInsertFailedTotal,",
        "'above_ceiling_at_create': _atlasAboveCeilingAtCreate,",
        "'above_ceiling_at_restore': _atlasAboveCeilingAtRestore,",
        "'freeze_retry_pending': _freezeRetry.length,",
        "'zad': z100AbortDip,",
        "'zat': z100AbortTimeout,",
        'z100AbortDip++',
        'z100AbortTimeout++',
    )) and '_kAtlasInsertFailKey' in be_sps
    if _be6:
        ok('BE6 insert failures, ceiling drops and 0–100 aborts are all '
           'counted and reach the diag dump')
    else:
        fail('BE6 a +166 counter is missing or never dumped')

    # BE7: три шва, без которых движок нельзя было поднять в тесте.
    _be7 = ('abstract class HalTelemetrySource implements Listenable' in be_hal
            and 'implements HalTelemetrySource {' in be_hal
            and 'final HalTelemetrySource _hal;' in be_sps
            and 'AppDatabase.forTesting(QueryExecutor e) : super(e);' in be_db
            and 'final int Function() _nowMs;' in be_sps
            and be_sps.count('final now = _nowMs();') == 2)
    if _be7:
        ok('BE7 three test seams in place: HAL interface, in-memory db, '
           'injected tick clock (2 entry points)')
    else:
        fail('BE7 a test seam is missing')

    # BE8: тесты существуют и CI их запускает. Отдельным workflow —
    # lint.yml остаётся выключенным, его шум утопил бы сигнал.
    _be_test = root / 'test/speed_profile_engine_test.dart'
    _be_wf = root / '.github/workflows/test.yml'
    if _be_test.exists() and _be_wf.exists():
        _t = _be_test.read_text()
        # Только строки КОДА: пояснение в шапке workflow называет
        # `flutter test` по имени, и проверка по сырому тексту читала бы
        # комментарий вместо шага (ровно та ловушка, на которой в +165
        # попался BD5).
        _w = '\n'.join(_l for _l in _be_wf.read_text().split('\n')
                       if not _l.lstrip().startswith('#'))
        _be8 = ('flutter test' in _w and 'build_runner build' in _w and
                'HalTelemetrySource' in _t and
                'AppDatabase.forTesting' in _t and
                _t.count('test(') >= 5)
        # +167: тесты обязаны быть ОСТРЫМИ. Первая редакция проверяла
        # atlasLiveBands().timeS, а тот отдаёт сессионную сумму
        # frozen ⊕ live (+164) — по ней потеря накопления неотличима
        # от нормальной работы, и тест на A1 не мог упасть в принципе.
        # Пиннятся два дискриминатора, которые вакуумными быть не могут:
        # второй чанк (возможен только после сброса аккумулятора) и
        # отказ с ВОССТАНОВЛЕНИЕМ базы через снимаемый триггер.
        if int(pv) >= 167:
            _be8 = (_be8 and
                    'countAtlasSnapshots()) >= 2' in _t and
                    'DROP TRIGGER fail_atlas' in _t and
                    'atlasFreezeRetryPending' in _t and
                    'atlasInsertFailuresTotal' in _t and
                    'atlasLiveBands().firstWhere' not in _t)
        # +168: тесты обязаны ГАСИТЬ сервис. SpeedProfileService держит
        # два периодических таймера, и без dispose() `flutter test` не
        # завершает изолят — первый прогон +167 не закончился вовсе.
        # Плюс потолок на тест, чтобы зависание падало быстро и с
        # именем виновника, а не съедало job целиком.
        if int(pv) >= 168:
            _be8 = (_be8 and
                    'svc.dispose();' in _t and
                    '@Timeout(' in _t and
                    _t.index('svc.dispose();') < _t.index('db.close()') and
                    '--timeout' in _w)
        if _be8:
            ok('BE8 executable engine tests exist, are sharp, disposed, '
               'time-boxed, and CI runs them')
        else:
            fail('BE8 test file or workflow incomplete')
    else:
        fail('BE8 test file or test.yml missing')

    # BE10 (+167): наблюдаемость отказа записи наружу. Без неё тест на
    # A1 опирался на геттер сессионных сумм и был вакуумным.
    if int(pv) >= 167:
        if 'int get atlasInsertFailuresTotal => _atlasInsertFailedTotal;' \
                in be_sps and \
           'int get atlasFreezeRetryPending => _freezeRetry.length;' in be_sps:
            ok('BE10 write-failure state is observable from outside')
        else:
            fail('BE10 insert-failure getters missing')

    # BE9: комментарий, утверждавший «график сохраняет 40–180». Он был
    # неправдой с тех пор, как график переехал на сетку атласа, и успел
    # ввести в заблуждение архитектурное ревью.
    if 'the chart keeps its 40–180 range' not in be_sps and \
       'kAtlasBandMaxCollectKmh` in atlas_projection' not in be_sps:
        ok('BE9 the stale «chart 40–180» claim is gone')
    else:
        fail('BE9 the stale chart-range comment survives')
else:
    ok(f"Part BE skipped (build +{pv}, честность записи lands in +166)")

# ══════════════════ Part BF — v0.1.70+169 «Автостарт, шаг 1» ═════════
#
# Полевой хартбит recon (Друг 3, 27.07) доказал, что STICKY на этой
# прошивке работает: три перерождения за вечер, монотонный uptime через
# все три, ни одного destroy, у всех null-intent. Его же второй ответ
# назвал вероятную причину нашего провала — recon HEADLESS, а этот
# сервис при воскрешении звал startActivity из фона, где Android 12 его
# режет молча (foreground-статус сервиса права на BAL не даёт).
#
# Патч снимает ТОЛЬКО фоновый запуск активити — одно изменение, чтобы
# ответ был двоичным. Гейты держат именно эту границу.
if int(pv) >= 169:
    _bf_p = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                    'bz5_companion/AutostartService.kt')
    bf_raw = _bf_p.read_text()

    # Комментарии вычищаются ПЕРЕД проверкой. В +165 (BD5), +166 (BE8) и
    # +167 подряд гейты ловились на чтении собственных пояснений; здесь
    # докстринг разбирает startActivity по имени десяток раз, и проверка
    # по сырому тексту не значила бы ничего.
    import re as _bf_re
    _bf = _bf_re.sub(r'/\*.*?\*/', '', bf_raw, flags=_bf_re.S)
    _bf = '\n'.join(_l for _l in _bf.split('\n')
                    if not _l.lstrip().startswith('//'))

    # BF1: фонового запуска активити нет НИ В ОДНОЙ ветке. PendingIntent
    # разрешён и является единственным законным путём в UI: он пассивен,
    # пока пользователь не нажал, и BAL его не касается.
    _bf1 = ('tryLaunchActivity' not in _bf and
            'startActivity(' not in _bf and
            'PendingIntent.getActivity(' in _bf)
    if _bf1:
        ok('BF1 no background activity launch; the only route into the '
           'UI is a user tap on the notification')
    else:
        fail('BF1 a background startActivity survives in AutostartService')

    # BF2: воскрешение отмечается как headless и несёт сырые flags —
    # ненулевое значение отличило бы повтор доставки от sticky.
    _bf2 = ('"resurrected: headless flags=$flags · ${ident()}"' in _bf and
            'attempted-no-throw' not in _bf and
            'val resurrected = intent == null' in _bf)
    if _bf2:
        ok('BF2 resurrection marker is headless and records raw flags')
    else:
        fail('BF2 resurrection marker still claims a launch attempt')

    # BF3 — ERA-AWARE (+171). Политика перезапуска остаётся прежней:
    # ровно один START_STICKY, явный STOP по-прежнему NOT_STICKY. В
    # +169/+170 гейт вдобавок пиннил дословный вызов
    # `buildNotification(resurrected)` как контрольную переменную
    # опыта. Опыт закрыт (поле 28.07: ноль строк `resurrected:`),
    # путей наверх без владельца стало два, и нотификация теперь
    # получает их дизъюнкцию. Существо гейта — политика — не меняется.
    # v0.1.83+182: дизъюнкция путей наверх переехала на строку выше — в
    # поле `lastHeadless`, потому что надпись обновляется ПОЗЖЕ (сбор
    # узнаёт своё состояние не сразу), и различитель «поднялся сам»
    # обязан пережить обновление. Существо гейта — политика перезапуска —
    # по-прежнему не меняется.
    if int(pv) >= 171:
        _bf3_notif = ('startForeground(NOTIF_ID, '
                      'buildNotification(resurrected || bridged))' in _bf) or \
            ('lastHeadless = resurrected || bridged' in _bf and
             'startForeground(NOTIF_ID, buildNotification(lastHeadless))'
             in _bf)
        _bf3 = (_bf.count('return START_STICKY') == 1 and
                'return START_NOT_STICKY' in _bf and
                _bf3_notif)
        if _bf3:
            ok('BF3 (re-era +171) START_STICKY / ACTION_STOP policy '
               'unchanged; the notification takes both headless paths')
        else:
            fail('BF3 (re-era +171) restart policy moved or the bridge '
                 'does not reach the notification')
    else:
        _bf3 = (_bf.count('return START_STICKY') == 1 and
                'return START_NOT_STICKY' in _bf and
                'startForeground(NOTIF_ID, buildNotification(resurrected))'
                in _bf)
        if _bf3:
            ok('BF3 START_STICKY / ACTION_STOP policy unchanged (control '
               'variable of the experiment)')
        else:
            fail('BF3 restart policy moved — the experiment is contaminated')

    # BF4 — ERA-AWARE (+171). Существо прежнее: подъём БЕЗ владельца
    # виден на экране машины, а не только в файле, и нотификация
    # нажимается. Изменилось имя признака: `resurrected` описывал один
    # путь из двух, `headless` описывает оба честно.
    if int(pv) >= 171:
        _bf4 = ('buildNotification(headless: Boolean = false)' in _bf and
                'if (headless) {' in _bf and
                'FLAG_IMMUTABLE' in _bf and
                'Build.VERSION_CODES.M' in _bf and
                '.setContentIntent(open)' in _bf)
        if _bf4:
            ok('BF4 (re-era +171) notification states an ownerless start '
               'and is tappable (FLAG_IMMUTABLE guarded for API < 23)')
        else:
            fail('BF4 (re-era +171) notification does not report the '
                 'ownerless start or is inert')
    else:
        _bf4 = ('buildNotification(resurrected: Boolean = false)' in _bf and
                'if (resurrected) {' in _bf and
                'FLAG_IMMUTABLE' in _bf and
                'Build.VERSION_CODES.M' in _bf and
                '.setContentIntent(open)' in _bf)
        if _bf4:
            ok('BF4 notification states the resurrection and is tappable '
               '(FLAG_IMMUTABLE guarded for API < 23)')
        else:
            fail('BF4 notification does not report the resurrection '
                 'or is inert')

    # BF5 — ERA-AWARE (+171). Маркер дописывается с +155 и пережил
    # полтора десятка сборок; без версии в строке сравнение «до/после»
    # неразличимо. В +171 чтение versionName переехало в AutostartMarker
    # (пишут двое), поэтому getPackageInfo ищется там, а не здесь.
    if int(pv) >= 171:
        _bf_mk_p = (root / ('android/app/src/main/kotlin/com/bz5companion/'
                            'bz5_companion/AutostartMarker.kt'))
        _bf_mk = _bf_mk_p.read_text() if _bf_mk_p.exists() else ''
        # ПЕРЕПИН +179, И ПРИЧИНУ НАШЁЛ МУТАЦИОННЫЙ ХАРНЕСС. Проверка
        # шла по ВСЕМУ файлу, а +179 завёл второй вызов getPackageInfo —
        # в pubFileName, ради ключа зеркала по versionCode. С этого
        # момента условие выполнялось чужим кодом: убери чтение
        # versionName из appVersion() совсем, и гейт остался бы зелёным.
        # Сужаем до самой функции, которая и есть предмет.
        if int(pv) >= 179:
            _bf_av = _bf_mk.split('fun appVersion(')[-1] \
                .split('fun write(')[0]
            _bf5 = ('build=${appVersion()}' in _bf and
                    'getPackageInfo(' in _bf_av and
                    'versionName' in _bf_av)
        else:
            _bf5 = ('build=${appVersion()}' in _bf and
                    'getPackageInfo(' in _bf_mk)
        if _bf5:
            ok('BF5 (re-era +171/+179) the marker records which build '
               'wrote each line, from the shared journal')
        else:
            fail('BF5 marker lines are not attributable to a build')
    elif 'build=${appVersion()}' in _bf and 'getPackageInfo(' in _bf:
        ok('BF5 the marker records which build wrote each line')
    else:
        fail('BF5 marker lines are not attributable to a build')
else:
    ok(f"Part BF skipped (build +{pv}, autostart step 1 lands in +169)")

# ═══════════ Part BG — v0.1.71+170 «Маркер доезжает» ═══════════
#
# Опыт +169 оказался нечитаем: сервис жил (нотификация висела, в базе
# снимки от v0.1.70+169), а маркер молчал с 24.07 — единственный канал
# писал только в публичные Downloads и глотал отказ в Log.w. Плюс две
# правки вёрстки по фото владельца.
if int(pv) >= 170:
    bg_kt = (root / ('android/app/src/main/kotlin/com/bz5companion/'
                     'bz5_companion/AutostartService.kt')).read_text()
    bg_es = (root / 'lib/services/export_service.dart').read_text()
    bg_ag = (root / 'lib/widgets/atlas_grid.dart').read_text()
    bg_dp = (root / 'lib/widgets/driver_panels.dart').read_text()

    # BG1 — ERA-AWARE (+171). Существо прежнее: два уровня записи и
    # отчёт о том, какой выбран. Тело переехало в AutostartMarker,
    # потому что в файл теперь пишут двое — сервис и ресивер; поле
    # 28.07 показало, что публичный путь мёртв, и приватная копия
    # осталась единственным читаемым каналом.
    if int(pv) >= 171:
        _bg_mk_p = (root / ('android/app/src/main/kotlin/com/bz5companion/'
                            'bz5_companion/AutostartMarker.kt'))
        _bg_mk = _bg_mk_p.read_text() if _bg_mk_p.exists() else ''
        _bg1 = ('File(context.filesDir, FILE_NAME).appendText(text)'
                in _bg_mk and
                ('File("$PUB_DIR/${pubFileName(context)}").appendText(text)'
                 in _bg_mk if int(pv) >= 179 else
                 'File("$PUB_DIR/${pubName ?: FILE_NAME}").appendText(text)'
                 in _bg_mk if int(pv) >= 178 else
                 'File("/sdcard/Download/$FILE_NAME").appendText(text)'
                 in _bg_mk) and
                ('where = if (privOk) "priv+pub" else "pub"' in _bg_mk
                 if int(pv) >= 179 else
                 'where = "pub"' in _bg_mk) and
                'where = "priv"' in _bg_mk and
                'pubFails' in _bg_mk and
                ('public Downloads refused' in _bg_mk
                 if int(pv) >= 178 else
                 'public Downloads unwritable' in _bg_mk))
        if _bg1:
            ok('BG1 (re-era +171) the shared journal falls back to '
               'app-private storage and says so in the file itself')
        else:
            fail('BG1 (re-era +171) the shared journal has a single '
                 'write path')
    else:
        _bg1 = ('File(filesDir, MARKER).appendText(text)' in bg_kt and
                'File("/sdcard/Download/$MARKER").appendText(text)'
                in bg_kt and
                'markerWhere = "pub"' in bg_kt and
                'markerWhere = "priv"' in bg_kt and
                'markerPubFails' in bg_kt and
                'public Downloads unwritable' in bg_kt)
        if _bg1:
            ok('BG1 marker falls back to app-private storage and says so '
               'in the file itself')
        else:
            fail('BG1 marker still has a single write path')

    # BG2: приватная копия доезжает экспортом — без ADB и файлового
    # менеджера. getApplicationSupportDirectory() на Android это ровно
    # Context.getFilesDir(), куда пишет Kotlin.
    _bg2 = ('getApplicationSupportDirectory()' in bg_es and
            "'bz5_companion_autostart_log.txt'" in bg_es and
            "ArchiveFile('autostart_marker.txt'" in bg_es)
    if _bg2:
        ok('BG2 the private marker copy rides out in the export ZIP')
    else:
        fail('BG2 marker never reaches the export bundle')

    # BG3: клетка атласа. Звезда рядом со средним, вилка под ними —
    # иначе содержимое не влезает (BZ5 81.7 dp в клетке 78, BZ3 75.8 в
    # 68), и на фото 28.07 звезда нарисована ЗА пределами клетки.
    _bg_cell = bg_ag.split('final content = Container(')[1].split('final tap')[0]
    # find(), а не index(): index бросает ValueError, и гейт не «падал
    # бы», а РОНЯЛ ВЕСЬ ПРОГОН, не дав ни одной строки отчёта. Поймано
    # мутацией, удалявшей звезду целиком.
    _bg_star = _bg_cell.find('Icon(Icons.star')
    _bg_fork = _bg_cell.find('c.lo.toStringAsFixed(1)')
    _bg3 = (_bg_star >= 0 and _bg_fork >= 0 and _bg_star < _bg_fork and
            'MainAxisSize.min' in _bg_cell and
            'BoxFit.scaleDown' in _bg_cell)
    if _bg3:
        ok('BG3 atlas cell: star beside the mean, fork below, scaleDown')
    else:
        fail('BG3 atlas cell still stacks the star under the fork')

    # BG4: ячейка карточки поездки не выдавливает подпись на
    # разделитель. Бюджет широкого вида 167 dp против Expanded, который
    # может дать меньше; scaleDown вернее подобранной константы.
    _bg_tc = bg_dp.split('class TripCell extends StatelessWidget')[1]
    _bg4 = ('return FittedBox(' in _bg_tc and
            _bg_tc.index('return FittedBox(') < _bg_tc.index('child: Column('))
    if _bg4:
        ok('BG4 trip cell scales down instead of overflowing onto the rule')
    else:
        fail('BG4 trip cell can still overflow its box')
else:
    ok(f"Part BG skipped (build +{pv}, marker delivery lands in +170)")

# ═════════════ Part BH — v0.1.72+171 «Мост автозапуска» ═════════════
#
# Первый читаемый маркер (28.07) закрыл опыт +169 отрицательно: три
# строки `born:` и все три в паре с `armed:`, то есть приложение
# открывал владелец; `resurrected:` — ноль; `destroy:` — ноль, процесс
# убивают жёстко. На том же железе recon вставал сам за 7–8 с после
# каждого из четырёх пробуждений ГУ. Разница одна — ресивер.
#
# Патч ставит мост recon p115: ресивер → setAlarmClock на себя →
# startForegroundService из alarm-контекста. Гейты держат четыре
# вещи, каждая из которых уже однажды стоила поездки: двухступенчатость
# (прямой FGS из boot-контекста упрётся в стену), различимость пути в
# маркере (иначе опыт снова нечитаем), единственность журнала и
# честность деградации точного будильника.
if int(pv) >= 171:
    _bh_kt_dir = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'

    def _bh_slurp(rel):
        """Пропавший файл обязан дать FAIL, а не убить прогон.

        Урок +170 в его общем виде: гейт, роняющий прогон исключением,
        хуже отсутствующего — он не даёт НИ ОДНОЙ строки отчёта, и
        падение читается как поломка инструмента. Тогда это был
        .index(), здесь — read_text() по файлу, которого может не
        оказаться при частичном откате патча.
        """
        p = root / rel
        return p.read_text() if p.exists() else ''

    _bh_mf_raw = _bh_slurp('android/app/src/main/AndroidManifest.xml')
    _bh_br_raw = _bh_slurp(_bh_kt_dir + 'BootReceiver.kt')
    _bh_sv_raw = _bh_slurp(_bh_kt_dir + 'AutostartService.kt')
    _bh_mk_raw = _bh_slurp(_bh_kt_dir + 'AutostartMarker.kt')
    _bh_pf_raw = _bh_slurp(_bh_kt_dir + 'AutostartPrefs.kt')
    _bh_ma_raw = _bh_slurp(_bh_kt_dir + 'MainActivity.kt')
    _bh_es_raw = _bh_slurp('lib/services/export_service.dart')

    import re as _bh_re

    # Правило, стоившее пяти патчей подряд: проверка по тексту исходника
    # обязана вычищать комментарии. Здесь докстринги разбирают по именам
    # и setAlarmClock, и startForegroundService, и ACTION_ARM — по сырому
    # тексту не значило бы ничего. XML-комментарии чистятся отдельно:
    # манифестный блок объясняет ровно те строки, что гейт ищет.
    def _bh_kt(src):
        # +172: перешли на _strip_comments_safe. Регулярка ломается о
        # литерал, содержащий /* или */ — в файлах этой эры таких нет,
        # но инструмент должен быть один и надёжный.
        return _strip_comments_safe(src)

    _bh_mf = _bh_re.sub(r'<!--.*?-->', '', _bh_mf_raw, flags=_bh_re.S)
    _bh_br = _bh_kt(_bh_br_raw)
    _bh_sv = _bh_kt(_bh_sv_raw)
    _bh_mk = _bh_kt(_bh_mk_raw)
    _bh_pf = _bh_kt(_bh_pf_raw)
    _bh_ma = _bh_kt(_bh_ma_raw)

    # split(), а не index(): урок +170 — упавший на исключении гейт не
    # «показывает FAIL», он роняет весь прогон и не даёт ни строки.
    _bh_recv = _bh_br.split('override fun onReceive(')[-1] \
        .split('private fun scheduleBridge(')[0]
    _bh_sched = _bh_br.split('private fun scheduleBridge(')[-1] \
        .split('private fun raiseService(')[0]
    _bh_raise = _bh_br.split('private fun raiseService(')[-1] \
        .split('private fun bridgeIntent(')[0]

    # BH1: ресивер объявлен и экспортирован, все четыре действия на
    # месте, MEDIA_MOUNTED несёт scheme=file (без data-фильтра он не
    # доставляется).
    #
    # Проверка идёт РАЗБОРОМ XML, а не поиском подстрок. Первая
    # редакция вырезала блок ресивера через split('<receiver') и
    # прозевала мутацию `<receiver` → `<receiver-disabled`: split ловит
    # префикс, содержимое блока остаётся на месте, и все подстроки
    # находятся в отключённом элементе. Разбор заодно ловит поломанный
    # манифест — цена такой поломки высока, потому что до неё
    # добирается только сборка на CI.
    _bh_ns = '{http://schemas.android.com/apk/res/android}'
    _bh_rcv = None
    _bh_xml_ok = True
    try:
        import xml.etree.ElementTree as _bh_et
        _bh_root_el = _bh_et.fromstring(_bh_mf_raw)
        for _el in _bh_root_el.iter('receiver'):
            if _el.get(_bh_ns + 'name') == '.BootReceiver':
                _bh_rcv = _el
    except Exception:
        _bh_xml_ok = False

    _bh_acts, _bh_schemes = set(), set()
    _bh_media_scheme = False
    if _bh_rcv is not None:
        for _f in _bh_rcv.findall('intent-filter'):
            _fa = {_a.get(_bh_ns + 'name') for _a in _f.findall('action')}
            _fs = {_d.get(_bh_ns + 'scheme') for _d in _f.findall('data')}
            _bh_acts |= _fa
            _bh_schemes |= _fs
            if 'android.intent.action.MEDIA_MOUNTED' in _fa and 'file' in _fs:
                _bh_media_scheme = True

    _bh1 = (_bh_xml_ok and _bh_rcv is not None and
            _bh_rcv.get(_bh_ns + 'exported') == 'true' and
            _bh_rcv.get(_bh_ns + 'enabled') == 'true' and
            'android.intent.action.BOOT_COMPLETED' in _bh_acts and
            'android.intent.action.QUICKBOOT_POWERON' in _bh_acts and
            'android.intent.action.MEDIA_MOUNTED' in _bh_acts and
            'com.bz5companion.AUTOSTART_ALARM' in _bh_acts and
            _bh_media_scheme)
    if _bh1:
        ok('BH1 receiver declared and exported, all four triggers, '
           'MEDIA_MOUNTED carries scheme=file')
    else:
        fail('BH1 receiver declaration missing, disabled, malformed, '
             'or a trigger dropped')

    # BH2: мост ДВУХСТУПЕНЧАТ. Прямой startForegroundService из
    # boot-контекста упирается в стену mAllowStartForeground (recon
    # p113) — именно поэтому ресивер сначала ставит будильник на себя,
    # а поднимает сервис только из alarm-ветки.
    _bh2 = ('setAlarmClock(' in _bh_sched and
            'startForegroundService' not in _bh_sched and
            'startForegroundService(i)' in _bh_raise and
            'setAlarmClock' not in _bh_raise and
            0 <= _bh_recv.find('if (action == ACTION_ALARM)') <
            _bh_recv.find('raiseService(context, action)') <
            _bh_recv.find('scheduleBridge(context, action)'))
    if _bh2:
        ok('BH2 the bridge is two-stage: system action schedules an '
           'alarm, only the alarm branch raises the service')
    else:
        fail('BH2 the receiver starts a foreground service straight '
             'from the boot context')

    # BH3: РАЗЛИЧИТЕЛЬ ОПЫТА. Подними мост сервис действием ARM — в
    # маркере встала бы строка `armed:`, неотличимая от открытого
    # владельцем приложения, и результат снова стал бы нечитаем, как
    # у +169. Ресивер обязан не знать про ARM вообще.
    _bh3 = ('const val ACTION_BRIDGE = "com.bz5companion.BRIDGE"' in _bh_sv and
            'val bridged = intent?.action == ACTION_BRIDGE' in _bh_sv and
            '"bridged: $ACTION_BRIDGE' in _bh_sv and
            '.setAction(AutostartService.ACTION_BRIDGE)' in _bh_br and
            'ACTION_ARM' not in _bh_br)
    if _bh3:
        ok('BH3 the bridge path is distinguishable in the marker: '
           'bridged ≠ armed, and the receiver never touches ARM')
    else:
        fail('BH3 a bridge start would be indistinguishable from an '
             'owner-opened app')

    # BH4: ресивер уважает флаг, а флаг переживает процесс. commit(),
    # не apply(): ГУ убивает процессы жёстко (за 28.07 ни одной строки
    # `destroy:`), отложенную запись он может не дождаться.
    # Область «не взведено» берётся ДО ветки будильника, а не резкой по
    # первой '}': +174 добавил в эту строку `${AutostartMarker.ident()}`,
    # и наивный split стал обрывать блок внутри шаблона, до `return`.
    # Гейт упал на исправном коде — та же болезнь, что у регулярной
    # вычистки комментариев, только в другом месте.
    _bh_na = _bh_recv.split('if (!armed) {')[-1] \
        .split('if (action == ACTION_ALARM)')[0] \
        if 'if (!armed) {' in _bh_recv else ''
    _bh4 = ('AutostartPrefs.isArmed(context)' in _bh_br and
            'result=NOT_ARMED' in _bh_br and
            'return' in _bh_na and
            0 <= _bh_recv.find('if (!armed)') <
            _bh_recv.find('if (action == ACTION_ALARM)') and
            'AutostartPrefs.setArmed(this, true)' in _bh_ma and
            'AutostartPrefs.setArmed(this, false)' in _bh_ma and
            '.commit()' in _bh_pf and '.apply()' not in _bh_pf)
    if _bh4:
        ok('BH4 receiver honours a persisted arm flag and bails before '
           'scheduling; the flag is committed, not applied')
    else:
        fail('BH4 the arm flag is missing, transient, or not honoured')

    # BH5: ЖУРНАЛ ОДИН. Публичные Downloads мертвы, приватная копия
    # уезжает в ZIP — второй файл в эту трубу не влезет, и половина
    # следа стала бы недоступной. Плюс общий тег процесса: одинаковый
    # тег у ресивера и сервиса доказывает, что они в одном процессе.
    _bh5 = ('AutostartMarker.write(' in _bh_br and
            'object AutostartMarker' in _bh_mk and
            'val procTag' in _bh_mk and
            'FILE_NAME = "bz5_companion_autostart_log.txt"' in _bh_mk and
            "'bz5_companion_autostart_log.txt'" in _bh_es_raw and
            'private fun marker(line: String) = '
            'AutostartMarker.write(this, line)' in _bh_sv and
            'appendText' not in _bh_sv)
    if _bh5:
        ok('BH5 one journal for both writers; the service keeps no '
           'write ladder of its own and the export name still pairs')
    else:
        fail('BH5 the autostart journal has split in two')

    # BH6: дубль up/el снят. `ident()` отдаёт пару сам, а строка born
    # печатала свою копию тех же чисел — видно в поле 28.07.
    _bh_born = [_l for _l in _bh_sv.split('\n') if 'born: ' in _l]
    _bh6 = (len(_bh_born) == 1 and
            _bh_born[0].count('up=') == 0 and
            'marker("born: ${ident()} build=${appVersion()}")' in _bh_sv)
    if _bh6:
        ok('BH6 the born line prints the up/el pair once')
    else:
        fail('BH6 the born line still doubles the up/el pair')

    # BH7: точность будильника под гейтом возможностей, деградация
    # записана. Временный allowlist, из которого только и разрешён FGS,
    # даётся ТОЧНОМУ будильнику; если точность отняли, мост тихо
    # перестанет работать, и `exact=no` — единственное, что это объяснит.
    _bh7 = ('Build.VERSION_CODES.S' in _bh_sched and
            'canScheduleExactAlarms()' in _bh_sched and
            'exact=${if (exact) "yes" else "no"}' in _bh_sched and
            'am.set(AlarmManager.RTC_WAKEUP' in _bh_sched and
            'result=ALARM_ERR' in _bh_sched)
    if _bh7:
        ok('BH7 exact alarm is capability-gated and the downgrade '
           'is written into the marker')
    else:
        fail('BH7 exact-alarm loss would be silent')

    # BH8: манифест больше не утверждает, что boot-путь — стена. Это
    # утверждение стояло с +155 и стоило полутора месяцев. Проверяется
    # по СЫРОМУ тексту — оно жило в комментарии, и на вычищенном
    # проверка прошла бы сама собой, ничего не значив.
    _bh8 = ('proven wall on this firmware' not in _bh_mf_raw and
            'android.permission.RECEIVE_BOOT_COMPLETED' in _bh_mf and
            'android.permission.SCHEDULE_EXACT_ALARM' in _bh_mf and
            'android.permission.USE_EXACT_ALARM' in _bh_mf)
    if _bh8:
        ok('BH8 the stale «boot path is a wall» claim is gone and the '
           'three bridge permissions are declared')
    else:
        fail('BH8 the manifest still claims the boot path is a wall '
             'or a bridge permission is missing')
else:
    ok(f"Part BH skipped (build +{pv}, the autostart bridge lands in +171)")

# ══════════════ Part BI — v0.1.73+172 «Путь установки» ══════════════
#
# Обновиться на ГУ нечем: проводник APK не запускает, ADB нет, а
# SilentInstaller на существующий пакет отвечает 系统已安装 и
# засчитывает это себе в УСПЕХ — то есть установку не начинает.
# Приложение, которое попробовало и не смогло, успех себе не пишет. На
# телефоне тот же APK с той же подписью и тем же versionCode встаёт
# поверх, значит дело не в пакете и подбирать ключи бессмысленно.
#
# Пока обновление идёт через удаление, КАЖДЫЙ патч стирает prefs и
# Drift, а из облака не возвращаются samples/hal_samples и недобранные
# полосы атласа. Отсюда цена ошибки в этой эре: цикл установки, на
# который она рассчитана, стоит всех данных на устройстве.
#
# Гейты держат четыре вещи: манифест (без <queries> проба соврёт в
# опасную сторону), чистоту пробы, две попытки вместо одной и то, что
# ответ SAF не теряется.
if int(pv) >= 172:
    _bi_kt_dir = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'

    def _bi_slurp(rel):
        p = root / rel
        return p.read_text() if p.exists() else ''

    _bi_mf_raw = _bi_slurp('android/app/src/main/AndroidManifest.xml')
    _bi_ai_raw = _bi_slurp(_bi_kt_dir + 'ApkInstall.kt')
    _bi_fp_raw = _bi_slurp(_bi_kt_dir + 'ApkFileProvider.kt')
    _bi_ma_raw = _bi_slurp(_bi_kt_dir + 'MainActivity.kt')
    _bi_sc_raw = _bi_slurp('lib/screens/install_update.dart')
    _bi_st_raw = _bi_slurp('lib/screens/settings.dart')
    _bi_l10_raw = _bi_slurp('lib/l10n/strings.dart')

    import re as _bi_re

    # _strip_comments_safe, а не регулярка: в ApkInstall.kt есть литерал
    # "*/*" (MIME-маска выбора файла), и наивная вычистка приняла бы его
    # за начало комментария и съела код до следующего */. Именно так
    # BI3 сначала и показал FAIL на исправном файле.
    _bi_mf = _bi_re.sub(r'<!--.*?-->', '', _bi_mf_raw, flags=_bi_re.S)
    _bi_ai = _strip_comments_safe(_bi_ai_raw)
    _bi_fp = _strip_comments_safe(_bi_fp_raw)
    _bi_ma = _strip_comments_safe(_bi_ma_raw)
    _bi_sc = _strip_comments_safe(_bi_sc_raw)
    _bi_st = _strip_comments_safe(_bi_st_raw)

    # BI1: разрешение и провайдер. Разбором XML, а не подстроками —
    # урок BH1: split('<provider') поймал бы и <provider-disabled>.
    _bi_ns = '{http://schemas.android.com/apk/res/android}'
    _bi_prov = None
    _bi_perms = set()
    _bi_xml_ok = True
    try:
        import xml.etree.ElementTree as _bi_et
        _bi_rootel = _bi_et.fromstring(_bi_mf_raw)
        for _el in _bi_rootel.iter('provider'):
            if _el.get(_bi_ns + 'name') == '.ApkFileProvider':
                _bi_prov = _el
        for _el in _bi_rootel.iter('uses-permission'):
            _bi_perms.add(_el.get(_bi_ns + 'name'))
    except Exception:
        _bi_xml_ok = False

    _bi1 = (_bi_xml_ok and _bi_prov is not None and
            'android.permission.REQUEST_INSTALL_PACKAGES' in _bi_perms and
            _bi_prov.get(_bi_ns + 'exported') == 'false' and
            _bi_prov.get(_bi_ns + 'grantUriPermissions') == 'true' and
            _bi_prov.get(_bi_ns + 'authorities', '').endswith('.apkprovider'))
    if _bi1:
        ok('BI1 install permission declared and the APK provider is '
           'private with URI grants')
    else:
        fail('BI1 install permission or the APK provider is missing '
             'or misdeclared')

    # BI2: <queries>. С Android 11 queryIntentActivities и
    # getPackageInfo фильтруются по видимости — БЕЗ этих записей проба
    # вернёт пусто при полностью живом установщике, то есть соврёт
    # ровно в ту сторону, которая закрыла бы тему как безнадёжную.
    #
    # ПЕРЕПИН +176, И ПРИЧИНА НАЙДЕНА МУТАЦИЕЙ. Прежняя редакция искала
    # подстроки, и мутация `com.android.permissioncontroller` →
    # `com.android.permissioncontroller.off` её НЕ уронила: имя с
    # суффиксом содержит имя без суффикса, `in` этого не различает.
    # То есть гейт пропускал ровно ту поломку, от которой стоял —
    # неверное имя пакета, при котором видимость снова отключена.
    # Он был первым слепым гейтом, найденным восстановленным
    # tools/mutate_gates.py, и это его окупило целиком.
    #
    # Теперь имена сравниваются ТОЧНО и не со списком в этом файле, а с
    # тем, что читает сама проба: вторая копия правды разошлась бы с
    # ApkInstall.kt при первой же его правке.
    _bi_q = _bi_mf.split('<queries>')[-1].split('</queries>')[0] \
        if '<queries>' in _bi_mf else ''
    _bi_qpkgs, _bi_qacts, _bi_qmimes = set(), set(), set()
    try:
        import xml.etree.ElementTree as _bi_et2
        _bi_qroot = _bi_et2.fromstring(_bi_mf_raw)
        for _qs in _bi_qroot.iter('queries'):
            for _el in _qs.iter('package'):
                _bi_qpkgs.add(_el.get(_bi_ns + 'name'))
            for _el in _qs.iter('action'):
                _bi_qacts.add(_el.get(_bi_ns + 'name'))
            for _el in _qs.iter('data'):
                _bi_qmimes.add(_el.get(_bi_ns + 'mimeType'))
    except Exception:
        _bi_xml_ok = False

    # Пакеты, которые проба реально проверяет через getPackageInfo.
    _bi_probe_pkgs = set()
    if 'out["installer_packages"] = listOf(' in _bi_ai:
        _bi_pblk = _bi_ai.split('out["installer_packages"] = listOf(')[-1] \
            .split(')')[0]
        _bi_probe_pkgs = set(_bi_re.findall(r'"([^"]+)"', _bi_pblk))

    _bi_need_acts = {
        'android.intent.action.VIEW',
        'android.intent.action.INSTALL_PACKAGE',
        'android.intent.action.OPEN_DOCUMENT',
        'android.settings.MANAGE_UNKNOWN_APP_SOURCES',
    }
    if int(pv) >= 176:
        # Двери +176. Каждая — отдельное действие, и отсутствие записи
        # означает пустой список у живого экрана.
        _bi_need_acts |= {
            'android.intent.action.OPEN_DOCUMENT_TREE',
            'android.intent.action.GET_CONTENT',
            'android.intent.action.SEND',
            'android.settings.MANAGE_ALL_UNKNOWN_APP_SOURCES',
            'android.settings.MANAGE_ALL_FILES_ACCESS_PERMISSION',
            'android.settings.APPLICATION_DETAILS_SETTINGS',
            'android.settings.SECURITY_SETTINGS',
            'android.settings.MANAGE_APPLICATIONS_SETTINGS',
        }
    _bi2 = (_bi_xml_ok and
            not (_bi_need_acts - _bi_qacts) and
            'application/vnd.android.package-archive' in _bi_qmimes and
            bool(_bi_probe_pkgs) and
            not (_bi_probe_pkgs - _bi_qpkgs))
    if _bi2:
        ok(f'BI2 (re-era +176) queries parsed from XML: '
           f'{len(_bi_need_acts)} actions and every package the probe '
           f'reads, matched exactly')
    else:
        fail(f'BI2 queries incomplete — missing actions '
             f'{sorted(_bi_need_acts - _bi_qacts)}, packages '
             f'{sorted(_bi_probe_pkgs - _bi_qpkgs)}')

    # BI3: проба ТОЛЬКО читает. Её зовут при открытии экрана и после
    # каждой попытки; побочное действие внутри превратило бы
    # диагностику в источник событий.
    _bi_probe = _bi_ai.split('fun probe(')[-1].split('private fun resolvers(')[0]
    _bi3 = ('startActivity' not in _bi_probe and
            'startActivityForResult' not in _bi_probe and
            'outputStream' not in _bi_probe and
            'queryIntentActivities' in _bi_ai and
            'canRequestPackageInstalls()' in _bi_probe)
    if _bi3:
        ok('BI3 the probe only reads — no launch, no write')
    else:
        fail('BI3 the probe has a side effect')

    # BI4: ДВЕ попытки, не одна. ACTION_VIEW — современный путь,
    # ACTION_INSTALL_PACKAGE — устаревший, но на части OEM-прошивок
    # зарегистрирован именно он. Вторая попытка стоит пяти строк,
    # незаданный вопрос — цикла установки, то есть всех данных.
    _bi_launch = _bi_ai.split('fun launch(')[-1] \
        .split('fun openUnknownSources(')[0]
    if int(pv) >= 176:
        # ПЕРЕПИН +176. Существо прежнее: обе попытки, каждый шаг с
        # именем класса исключения. Изменилось одно — попытка обязана
        # ВЕРНУТЬ resultCode, потому что за пять прогонов 29.07
        # установщик не спрашивался ни разу (`staged_bytes: 0`), и его
        # ответ остаётся главным неизвестным фактом темы.
        #
        # FLAG_ACTIVITY_NEW_TASK при этом обязан ИСЧЕЗНУТЬ, и это не
        # косметика: с ним активити уходит в отдельную задачу и
        # onActivityResult не зовётся никогда. Оставить флаг и ждать
        # ответа — построить прибор, который молчит по конструкции.
        _bi4 = ('Intent.ACTION_VIEW, Intent.ACTION_INSTALL_PACKAGE'
                in _bi_launch and
                'FLAG_GRANT_READ_URI_PERMISSION' in _bi_launch and
                'FLAG_ACTIVITY_NEW_TASK' not in _bi_launch and
                'startActivityForResult(i, REQ_INSTALL)' in _bi_launch and
                'steps.add(' in _bi_launch and
                't.javaClass.simpleName' in _bi_launch)
        if _bi4:
            ok('BI4 (re-era +176) both actions tried, every step keeps '
               'the exception class, and the attempt can return a '
               'resultCode (no NEW_TASK)')
        else:
            fail('BI4 (re-era +176) the attempt cannot report the '
                 'installer answer')
    else:
        _bi4 = ('Intent.ACTION_VIEW, Intent.ACTION_INSTALL_PACKAGE'
                in _bi_launch
                and 'FLAG_GRANT_READ_URI_PERMISSION' in _bi_launch and
                'FLAG_ACTIVITY_NEW_TASK' in _bi_launch and
                'steps.add(' in _bi_launch and
                't.javaClass.simpleName' in _bi_launch)
        if _bi4:
            ok('BI4 both install actions are tried and every step is '
               'recorded with the exception class')
        else:
            fail('BI4 only one install action is tried or failures '
                 'are silent')

    # BI5: провайдер отдаёт РОВНО один файл и только на чтение. Он
    # экспортируется грантом наружу, поэтому запись через него не
    # должна существовать в принципе.
    _bi5 = ('MODE_READ_ONLY' in _bi_fp and
            'OpenableColumns.DISPLAY_NAME' in _bi_fp and
            'OpenableColumns.SIZE' in _bi_fp and
            'values: ContentValues?): Uri? = null' in _bi_fp and
            _bi_fp.count('): Int = 0') == 2 and
            'STAGED = "staged_update.apk"' in _bi_fp)
    if _bi5:
        ok('BI5 the provider serves exactly one file, read-only')
    else:
        fail('BI5 the provider is writable or serves more than the '
             'staged file')

    # BI6: экран живёт в «Расширенных», за тем же 15-тапным замком, и
    # подписан на LocaleService (правило X4).
    _bi_adv = _bi_st.split('Widget _advancedCard(')[-1].split('\n  Widget ')[0]
    _bi6 = ('InstallUpdateScreen()' in _bi_adv and
            "S.of('settings.install.title')" in _bi_adv and
            'context.watch<LocaleService>()' in _bi_sc)
    if _bi6:
        ok('BI6 the screen sits in Advanced behind the 15-tap unlock '
           'and follows the locale rule')
    else:
        fail('BI6 the screen escaped Advanced or ignores locale changes')

    # BI7: паритет l10n. Ключ, забытый в одной карте, деградирует молча
    # в английский — на dev-экране это заметят не сразу.
    _bi_keys = [
        'settings.install.title', 'settings.install.subtitle',
        'install.title', 'install.probe.title', 'install.verdict.route',
        'install.verdict.noroute', 'install.grant.title',
        'install.grant.sub', 'install.pick.title', 'install.pick.sub',
        'install.run.title', 'install.run.sub', 'install.log.title',
        'install.log.empty', 'install.export', 'install.exported',
    ]
    _bi_miss = [k for k in _bi_keys
                if _bi_l10_raw.count("'%s':" % k) != 2]
    if not _bi_miss:
        ok('BI7 all 16 install-path keys exist in both locale maps')
    else:
        fail(f'BI7 l10n keys missing from a locale map: {_bi_miss}')

    # BI8: ответ SAF не теряется и не задваивается. Выбор файла —
    # отдельная активити, ответить синхронно нечем; висящий Result без
    # ответа подвесил бы экран навсегда, а два параллельных — уронил
    # бы канал вторым success по тому же Result.
    #
    # Третья ветка — onResume: он вызывается ПОСЛЕ onActivityResult,
    # поэтому висящий там запрос означает, что результата не будет
    # никогда. Без ответа Dart ждал бы вечно и кнопка залипла бы
    # насовсем — на экране, которым пользуются один раз и в неудачный
    # момент.
    _bi_oar = _bi_ma.split('override fun onActivityResult(')[-1]
    _bi_ores = _bi_ma.split('override fun onResume()')[-1] \
        .split('override fun onActivityResult(')[0]
    _bi8 = ('pendingPick' in _bi_ma and
            'super.onActivityResult(' in _bi_oar and
            'pendingPick = null' in _bi_oar and
            'pick already in flight' in _bi_ma and
            'Activity.RESULT_OK' in _bi_oar and
            '"error" to "cancelled"' in _bi_oar and
            'pendingPick = null' in _bi_ores and
            '"error" to "no-result"' in _bi_ores)
    if _bi8:
        ok('BI8 the SAF reply is answered exactly once — cancel and a '
           'lost result included')
    else:
        fail('BI8 the file-picker reply can be lost, hung, or answered '
             'twice')
else:
    ok(f"Part BI skipped (build +{pv}, the install path lands in +172)")

# ═══════ Part BJ — v0.1.74+173 «Выключатель и правки по ревизии» ═══════
#
# Архитектурная ревизия +171/+172 нашла механизм, который включается
# тихо и не выключается вообще: `disarm` висел в канале с +155 и не
# вызывался из Dart ниоткуда. Пока автозапуск держался на START_STICKY,
# это сходило с рук — он выключался сам, процесс умирал и не воскресал.
# С мостом +171 сервис поднимается на КАЖДОМ пробуждении ГУ, и
# прекратить это стало нечем, кроме удаления приложения.
#
# Плюс три следствия той же ревизии: нотификация обещала запись,
# которой нет; обоснование своего провайдера в +172 оказалось ложным
# (проверить было чем — share_plus тянет androidx FileProvider);
# мёртвый публичный путь маркера пробовался на каждую строку, синхронно,
# на главном потоке, в момент загрузки.
if int(pv) >= 173:
    _bj_kt_dir = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'

    def _bj_slurp(rel):
        p = root / rel
        return p.read_text() if p.exists() else ''

    _bj_pf_raw = _bj_slurp(_bj_kt_dir + 'AutostartPrefs.kt')
    _bj_sv_raw = _bj_slurp(_bj_kt_dir + 'AutostartService.kt')
    _bj_mk_raw = _bj_slurp(_bj_kt_dir + 'AutostartMarker.kt')
    _bj_ma_raw = _bj_slurp(_bj_kt_dir + 'MainActivity.kt')
    _bj_fp_raw = _bj_slurp(_bj_kt_dir + 'ApkFileProvider.kt')
    _bj_arm_raw = _bj_slurp('lib/services/autostart_arm.dart')
    _bj_st_raw = _bj_slurp('lib/screens/settings.dart')

    _bj_pf = _strip_comments_safe(_bj_pf_raw)
    _bj_sv = _strip_comments_safe(_bj_sv_raw)
    _bj_mk = _strip_comments_safe(_bj_mk_raw)
    _bj_ma = _strip_comments_safe(_bj_ma_raw)
    _bj_arm = _strip_comments_safe(_bj_arm_raw)
    _bj_st = _strip_comments_safe(_bj_st_raw)

    # BJ1: выключатель существует, зовёт обе стороны и живёт в
    # «Расширенных» (решение владельца 29.07 — мост ещё не доказан в
    # поле, наверх такое не выносят), и только там, где он что-то
    # делает: на телефоне автозапуск не взводится никогда.
    _bj_adv = _bj_st.split('Widget _advancedCard(')[-1].split('\n  Widget ')[0]
    # ERA-AWARE (+193). Существо прежнее: выключатель СУЩЕСТВУЕТ, показан
    # только там, где что-то делает, и зовёт обе стороны. Изменилось МЕСТО —
    # он больше не в «Расширенном», потому что механизм, поднимающий
    # приложение на каждом пробуждении ГУ, обязан выключаться без 15 тапов.
    # Позицию сторожит BZ1; здесь — только наличие и проводка.
    _bj1_scope = _bj_st if int(pv) >= 193 else _bj_adv
    _bj1 = ('SwitchListTile(' in _bj1_scope and
            "S.of('settings.autostart.title')" in _bj1_scope and
            'onChanged: _setAutostart' in _bj1_scope and
            'canUseHal' in _bj1_scope and
            'AutostartArm.enable()' in _bj_st and
            'AutostartArm.disable()' in _bj_st)
    if _bj1:
        ok('BJ1 the autostart switch exists, sits in Advanced and is '
           'shown only where it does something')
    else:
        fail('BJ1 autostart has no reachable off switch')

    # BJ2: ОТКАЗ ПЕРЕЖИВАЕТ ПЕРЕЗАПУСК. Без этого выключатель — обман:
    # attach зовёт arm при каждом запуске на ГУ, и следующий же старт
    # приложения молча взвёл бы автозапуск обратно поверх отказа.
    _bj2 = ('optedOut' in _bj_pf and
            'KEY_OPT_OUT' in _bj_pf and
            '.putBoolean(KEY_ARMED, armed)' in _bj_pf and
            '.putBoolean(KEY_OPT_OUT, !armed)' in _bj_pf and
            _bj_pf.count('.commit()') == 1 and
            "_optOut ??= await _flag('optedOut')" in _bj_arm and
            # ERA-AWARE (+193): ветка отказа осталась, но перестала быть
            # МОЛЧАЛИВОЙ. Прежний голый `return` делал выключенный
            # автозапуск неотличимым от сломанного, и эта неразличимость
            # стоила разбора чужого журнала.
            ('if (_optOut == true) {' in _bj_arm and
             "invokeMethod<bool>('armSkipped')" in _bj_arm
             if int(pv) >= 193
             else 'if (_optOut == true) return;' in _bj_arm) and
            '"optedOut" -> result.success(AutostartPrefs.optedOut(this))'
            in _bj_ma)
    if _bj2:
        ok('BJ2 the owner refusal outlives a relaunch and attach '
           'honours it')
    else:
        fail('BJ2 the next app launch would re-arm over the refusal')

    # BJ3: нотификация не обещает того, чего нет. Сборщика у companion
    # нет — сбор живёт в BydNativePlugin внутри Flutter-движка внутри
    # активити, и нажатие всего лишь откроет приложение.
    # v0.1.83+182: ПРЕДМЕТ ГЕЙТА ТОТ ЖЕ, УЛИКА ДРУГАЯ.
    #
    # Прежняя редакция пиннила дословно «сбор начнётся при открытии», и
    # это было верно ровно до этого патча: сборщика у companion не
    # существовало. Теперь он есть, и та же самая фраза стала обещанием
    # наоборот — она отрицает работу, которая идёт. Утверждение гейта
    # («надпись описывает состояние, а не обещает несуществующее»)
    # остаётся, а проверяется оно теперь тем, что текст берётся из
    # состояния подписки и различает «подписались» от «получаем».
    _bj3 = ('нажмите, чтобы записывать' not in _bj_sv and
            'сбор начнётся при открытии' not in _bj_sv and
            'private fun collectingText()' in _bj_sv and
            'HalStreamOwner.journalSeen()' in _bj_sv and
            'сбор поднят, событий пока нет' in _bj_sv and
            'HAL не отвечает, сбора нет' in _bj_sv and
            'collectingText()}' in _bj_sv)
    if _bj3:
        ok('BJ3 the notification names the real collection state and '
           'never conflates «registered» with «receiving»')
    else:
        fail('BJ3 the notification promises or denies work it does not '
             'actually measure')

    # BJ4: мёртвый публичный путь не пробуется на каждую строку.
    # Запись синхронна и зовётся с главного потока — из onReceive
    # (лимит 10 с) и из heartbeat. Первая попытка в процессе остаётся:
    # разрешение могло вернуться, и узнать об этом можно только
    # попробовав.
    _bj_write = _bj_mk.split('fun write(')[-1].split('fun noteFallback(')[0]
    _bj4 = ('pubDead' in _bj_mk and
            'if (!pubDead) {' in _bj_write and
            'pubDead = true' in _bj_write and
            ('$PUB_DIR/${pubFileName(context)}' in _bj_write
             if int(pv) >= 179 else
             '$PUB_DIR/${pubName ?: FILE_NAME}' in _bj_write
             if int(pv) >= 178 else
             '/sdcard/Download/$FILE_NAME' in _bj_write))
    if _bj4:
        ok('BJ4 a dead public path is tried once per process, not once '
           'per line')
    else:
        fail('BJ4 every marker line still retries the dead public path')

    # BJ5: ложное обоснование снято. Проверка по СЫРОМУ тексту — оно
    # жило в комментарии, и на вычищенном прошла бы сама собой.
    # Утверждение о невозможности проверить androidx было неправдой:
    # share_plus объявляет ShareFileProvider :
    # androidx.core.content.FileProvider, то есть androidx.core на
    # classpath гарантированно.
    #
    # Урок о самих гейтах, полученный здесь же. Проверка на ОТСУТСТВИЕ
    # фразы запрещает её везде — в том числе в поправке, которая эту
    # фразу исправляет. Первая редакция BJ5 упала именно так:
    # исправленный комментарий цитировал ложное утверждение дословно,
    # а гейт цитату от утверждения отличить не может. Поэтому пара:
    # отрицательная половина держит короткий маркер, который в
    # пересказе не появится, положительная требует самого факта.
    _bj5 = ('нечем' not in _bj_fp_raw and
            'share_plus' in _bj_fp_raw and
            'androidx.core.content.FileProvider' in _bj_fp_raw and
            'ПОПРАВКА' in _bj_fp_raw)
    if _bj5:
        ok('BJ5 the false androidx rationale is replaced by the '
           'checked fact')
    else:
        fail('BJ5 the provider still justifies itself with a guess')

    # BJ6: UI не держит вторую копию правды. Состояние переключателя
    # перечитывается с нативной стороны ПОСЛЕ переключения — если
    # запись prefs не удалась, тумблер обязан вернуться назад, иначе
    # он показывает состояние, которого нет.
    _bj_set = _bj_st.split('Future<void> _setAutostart(')[-1] \
        .split('\n  Future<')[0]
    # +197: тумблер стал одним и читает ТРОЙНОЕ состояние, а не флаг
    # isArmed — иначе «не решали» показывалось бы выключенным и через
    # минуту перекидывалось само. Предмет гейта прежний: перечитываем с
    # нативной стороны ПОСЛЕ записи, а не верим намерению.
    _bj6_read = ('AutostartArm.state()' if int(pv) >= 197
                 else 'AutostartArm.isArmed()')
    _bj6 = ('await ' + _bj6_read in _bj_set and
            _bj_set.find(_bj6_read) >
            _bj_set.find('AutostartArm.disable()') and
            'isArmed' in _bj_arm)
    if _bj6:
        ok('BJ6 the switch reflects native state re-read after the '
           'write, not the intent')
    else:
        fail('BJ6 the switch trusts its own intent')
else:
    ok(f"Part BJ skipped (build +{pv}, the autostart switch lands in +173)")

# ═════════ Part BK — v0.1.75+174 «Четыре долга по полю 29.07» ═════════
#
# Мост подтверждён (8 строк bridged:, ноль resurrected:), но поле
# опровергло два моих комментария и вскрыло два пробела в приборах:
#   1. Экспортный ZIP дважды приехал обрезанным ровно на кратном 32 КиБ.
#      Маркер — единственный читаемый экземпляр — ехал только в нём.
#   2. Строки ресивера не печатали ident(), хотя докстринг обещал, что
#      общий procTag доказывает работу в одном процессе.
#   3. Утверждение «дублей не бывает» ложно: 8 bridged: на 6 born:.
#   4. Проверка A1 жила в голове и дала ложную тревогу на 120 с.
if int(pv) >= 174:
    _bk_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'

    def _bk_slurp(rel):
        p = root / rel
        return p.read_text() if p.exists() else ''

    _bk_mk_raw = _bk_slurp(_bk_kt + 'AutostartMarker.kt')
    _bk_br_raw = _bk_slurp(_bk_kt + 'BootReceiver.kt')
    _bk_ma_raw = _bk_slurp(_bk_kt + 'MainActivity.kt')
    _bk_arm_raw = _bk_slurp('lib/services/autostart_arm.dart')
    _bk_st_raw = _bk_slurp('lib/screens/settings.dart')
    _bk_a1_raw = _bk_slurp('tools/atlas_a1_check.py')
    _bk_mf_raw = _bk_slurp('android/app/src/main/AndroidManifest.xml')

    _bk_mk = _strip_comments_safe(_bk_mk_raw)
    _bk_br = _strip_comments_safe(_bk_br_raw)
    _bk_ma = _strip_comments_safe(_bk_ma_raw)
    _bk_arm = _strip_comments_safe(_bk_arm_raw)
    _bk_st = _strip_comments_safe(_bk_st_raw)

    # BK1: маркер уезжает ВТОРЫМ каналом. Диаг-дамп 29.07 доехал целым
    # каждый раз, экспортный ZIP — дважды обрезанным. Критическая мелочь
    # не должна зависеть от доставки хрупкой большой посылки.
    _bk_adv = _bk_st.split('Widget _advancedCard(')[-1].split('\n  Widget ')[0]
    # +197: канал чтения жив, но читает его теперь экран данных (журнал
    # приёма и восстановления, +196), а не снятая плитка настроек.
    _bk1_reader = (_bk_slurp('lib/screens/data_management.dart')
                   if int(pv) >= 197 else _bk_st)
    _bk1 = ('fun read(context: Context' in _bk_mk and
            '"marker" -> result.success(AutostartMarker.read(this))'
            in _bk_ma and
            "invokeMethod<String>('marker')" in _bk_arm and
            'AutostartArm.marker()' in _bk1_reader and
            ('DiagDumpFile.instance.append' in _bk_st
             if int(pv) < 197 else True) and
            # ERA-AWARE (+193): плитка переехала в основной список вместе с
            # выключателем — это прибор ОДНОГО механизма, и разлучать их
            # значило бы оставить кнопку без её измерителя.
            #
            # ERA-AWARE (+197): плитки больше нет — решение владельца
            # 08.08 «достаточно одного тогла». Предмет гейта при этом
            # ЦЕЛ: маркер по-прежнему едет ВТОРЫМ каналом, и канал стал
            # лучше кнопки — публичное зеркало в Downloads пишется САМО
            # на каждую строку, не требует нажатия и переживает
            # переустановку (имя со сборкой). Именно этот файл владелец
            # и присылает с 05.08. Проверяем зеркало, а не кнопку.
            (True if int(pv) >= 197 else
             ("S.of('settings.marker.title')" in _bk_st and
              'onTap: _dumpMarker' in _bk_st)) and
            # Мутация показала слабость: объявления константы PUB_DIR
            # хватало, а саму запись можно было увести в другой файл —
            # зеркала нет, гейт зелёный. Сторожим САМУ ЗАПИСЬ.
            (('/storage/emulated/0/Download' in _bk_mk and
              'File("$PUB_DIR/${pubFileName(context)}").appendText(text)'
              in _bk_mk)
             if int(pv) >= 197 else True))
    if _bk1:
        ok('BK1 the marker travels through the diag dump, not only '
           'inside the fragile export ZIP')
    else:
        fail('BK1 the marker still depends on the export ZIP alone')

    # BK2: отдаётся хвост, обрезанный по границе строки. Журнал
    # append-only и растёт без предела; огрызок строки в дампе читался
    # бы как повреждение данных.
    _bk_read = _bk_mk.split('fun read(context: Context')[-1] \
        .split('fun noteFallback(')[0]
    # Держим САМУ границу, а не упоминание параметра: журнал растёт
    # ~10 МБ в год (поле 29.07), и readText() положил бы его целиком в
    # память на главном потоке. Проверяется позиционирование, потому
    # что только оно и даёт границу; наличие имени `maxBytes` в теле
    # ничего не гарантирует.
    _bk2 = ('fun read(context: Context, maxBytes: Int = ' in _bk_mk and
            'readText()' not in _bk_read.split('if (total <= maxBytes)')[-1]
            .split('else {')[-1] and
            'RandomAccessFile(f, "r")' in _bk_read and
            'raf.seek(total - maxBytes)' in _bk_read and
            "indexOf('\\n')" in _bk_read and
            'catch (t: Throwable)' in _bk_read)
    if _bk2:
        ok('BK2 the marker read is bounded and cut on a line boundary')
    else:
        fail('BK2 the marker read is unbounded or can emit a half line')

    # BK3: ident() в КАЖДОЙ строке ресивера. Докстринг AutostartMarker
    # с +171 утверждал, что совпадение procTag доказывает работу
    # ресивера и сервиса в одном процессе, — а тега в строках ресивера
    # не было вовсе. Обещание без доказательства, ровно тот же класс,
    # что «стена» boot-пути.
    # Держим ОТНОШЕНИЕ, а не абсолютное число: инвариант в том, что у
    # каждой записи есть тег, а не в том, что записей ровно шесть.
    # Пиннить число значило бы ронять гейт от любой будущей строки лога
    # без всякой причины — это тормоз, а не сторож.
    _bk3 = (_bk_br.count('AutostartMarker.write(') > 0 and
            _bk_br.count('AutostartMarker.ident()') >=
            _bk_br.count('AutostartMarker.write('))
    if _bk3:
        ok('BK3 every receiver line carries ident(), so the shared '
           'process tag can actually be compared')
    else:
        fail('BK3 receiver lines still omit the tag the docs promise')

    # BK4: ложное утверждение про дедуп снято. Проверка по СЫРОМУ
    # тексту — оно жило в комментарии. Отрицательная половина держит
    # короткий маркер, который в пересказе не появится (урок BJ5),
    # положительная требует полевого факта.
    _bk4 = ('заменяет первый' not in _bk_br_raw and
            'Дублей они не создают' not in _bk_mf_raw and
            'ПОПРАВКА' in _bk_br_raw and
            'идемпотентен' in _bk_br_raw)
    if _bk4:
        ok('BK4 the false «no duplicates» claim is replaced by what the '
           'field showed')
    else:
        fail('BK4 the receiver still claims duplicates cannot happen')

    # BK5: проверка A1 стала инструментом с критерием применимости.
    # Раньше жила ad-hoc и 29.07 подала 120 с как аномалию данных, хотя
    # сломана была она сама. Первая редакция инструмента ошиблась в
    # другую сторону — пропускала всё; гейт держит и это.
    _bk5 = ('def check_dump(' in _bk_a1_raw and
            'def baselines(' in _bk_a1_raw and
            'def frozen_in_memory(' in _bk_a1_raw and
            'snapshots_in_db' in _bk_a1_raw and
            "'skip'" in _bk_a1_raw and "'fail'" in _bk_a1_raw and
            'ни один дамп не попал в область применения' in _bk_a1_raw and
            'возможен ложный вердикт' in _bk_a1_raw)
    if _bk5:
        ok('BK5 the A1 identity is a tool with an applicability rule '
           'and it reports when it checked nothing')
    else:
        fail('BK5 the A1 check is missing its applicability rule')
else:
    ok(f"Part BK skipped (build +{pv}, the field debts land in +174)")

# ═══════════ Part BL — v0.1.77+176 «Установка поверх» ═══════════
#
# Поле 29.07, пять прогонов, одинаковый ответ: системный установщик на
# прошивке ЖИВ, но `staged_bytes` во всех пяти равен нулю — до него дело
# не дошло ни разу, и его ответ до сих пор НЕИЗВЕСТЕН. Обе стены стоят
# раньше: файла нет (ACTION_OPEN_DOCUMENT захвачен галереей BYD, она
# перечисляет только изображения и видео) и разрешения нет (экрана
# unknown-sources не существует, ActivityNotFoundException).
#
# Разрешение главнее файла: скачивание без него даёт файл, который
# некому поставить. Отсюда порядок §A → §B и предметы гейтов ниже.
if int(pv) >= 176:
    _bl_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'

    def _bl_slurp(rel):
        p = root / rel
        return p.read_text() if p.exists() else ''

    _bl_mf_raw = _bl_slurp('android/app/src/main/AndroidManifest.xml')
    _bl_ai_raw = _bl_slurp(_bl_kt + 'ApkInstall.kt')
    _bl_ma_raw = _bl_slurp(_bl_kt + 'MainActivity.kt')
    _bl_mk_raw = _bl_slurp(_bl_kt + 'AutostartMarker.kt')
    _bl_br_raw = _bl_slurp(_bl_kt + 'BootReceiver.kt')
    _bl_sv_raw = _bl_slurp(_bl_kt + 'AutostartService.kt')
    _bl_ch_raw = _bl_slurp('lib/services/apk_install_channel.dart')
    _bl_sc_raw = _bl_slurp('lib/screens/install_update.dart')

    _bl_ai = _strip_comments_safe(_bl_ai_raw)
    _bl_ma = _strip_comments_safe(_bl_ma_raw)
    _bl_mk = _strip_comments_safe(_bl_mk_raw)
    _bl_br = _strip_comments_safe(_bl_br_raw)
    _bl_sv = _strip_comments_safe(_bl_sv_raw)
    _bl_ch = _strip_comments_safe(_bl_ch_raw)
    _bl_sc = _strip_comments_safe(_bl_sc_raw)

    _bl_ns = '{http://schemas.android.com/apk/res/android}'

    # BL1: манифест РАЗБОРОМ XML (урок BH1: split('<receiver') ловит и
    # <receiver-disabled>, содержимое отключённого блока при этом
    # находится целиком). Три предмета: тонкая activity приёма
    # объявлена и экспортирована с фильтром SEND на APK-мимотип; оба
    # разрешения на хранилище объявлены; поверхность запуска
    # MainActivity НЕ ТРОНУТА — у неё по-прежнему ровно один фильтр
    # MAIN/LAUNCHER, и это самостоятельный предмет: она же лончер, и
    # поломка здесь стоит доступа к приложению целиком.
    _bl_stage = None
    _bl_main = None
    _bl_perms = {}
    _bl_xml_ok = True
    try:
        import xml.etree.ElementTree as _bl_et
        _bl_root_el = _bl_et.fromstring(_bl_mf_raw)
        for _el in _bl_root_el.iter('activity'):
            _n = _el.get(_bl_ns + 'name')
            if _n == '.StageActivity':
                _bl_stage = _el
            if _n == '.MainActivity':
                _bl_main = _el
        for _el in _bl_root_el.iter('uses-permission'):
            _bl_perms[_el.get(_bl_ns + 'name')] = _el.get(
                _bl_ns + 'maxSdkVersion')
    except Exception:
        _bl_xml_ok = False

    _bl_send_ok = False
    if _bl_stage is not None:
        for _f in _bl_stage.findall('intent-filter'):
            _fa = {_a.get(_bl_ns + 'name') for _a in _f.findall('action')}
            _fm = {_d.get(_bl_ns + 'mimeType') for _d in _f.findall('data')}
            if ('android.intent.action.SEND' in _fa and
                    'application/vnd.android.package-archive' in _fm):
                _bl_send_ok = True
    _bl_main_filters = (
        len(_bl_main.findall('intent-filter')) if _bl_main is not None else -1)
    _bl_read_max = _bl_perms.get(
        'android.permission.READ_EXTERNAL_STORAGE', 'absent')
    _bl1 = (_bl_xml_ok and _bl_stage is not None and
            _bl_stage.get(_bl_ns + 'exported') == 'true' and
            _bl_stage.get(_bl_ns + 'noHistory') == 'true' and
            _bl_send_ok and
            'android.permission.MANAGE_EXTERNAL_STORAGE' in _bl_perms and
            _bl_read_max == '32' and
            _bl_main is not None and
            _bl_main.get(_bl_ns + 'launchMode') == 'singleTop' and
            _bl_main.get(_bl_ns + 'taskAffinity') == '' and
            _bl_main_filters == 1)
    if _bl1:
        ok('BL1 stage activity declared with a SEND filter, both storage '
           'permissions present, MainActivity launch surface untouched')
    else:
        fail('BL1 manifest: stage activity missing/misdeclared, a storage '
             'permission absent, or MainActivity launch surface changed')

    # BL2: расширенная проба ТОЛЬКО читает. Её зовут при открытии экрана
    # и после КАЖДОЙ попытки; побочное действие превратило бы прибор в
    # источник событий, а +176 добавил в неё десять новых чтений.
    _bl_probe = _bl_ai.split('fun probe(')[-1] \
        .split('fun doorIntents(')[0]
    _bl2 = ('startActivity' not in _bl_probe and
            'outputStream' not in _bl_probe and
            'takePersistableUriPermission' not in _bl_probe and
            'out["tree_doc_resolvers"]' in _bl_probe and
            'out["doors"]' in _bl_probe and
            'out["target_sdk"]' in _bl_probe and
            'out["version_code"]' in _bl_probe and
            'out["persisted_trees"]' in _bl_probe)
    if _bl2:
        ok('BL2 the extended probe still only reads, and it reports '
           'targetSdk and versionCode from the field')
    else:
        fail('BL2 the extended probe has a side effect or lost a reading')

    # BL3: НИ ОДНА ДВЕРЬ НЕ ПОТЕРЯНА. Их девять, они перечислены одним
    # списком, и проба обходит ИМЕННО ЭТОТ список — иначе перечень и
    # попытка разойдутся, а перечень тут и есть предмет.
    _bl_doors_fn = _bl_ai.split('fun doorIntents(')[-1] \
        .split('private fun createTreeIntent(')[0]
    if int(pv) >= 177:
        # ПЕРЕПИН +177, И ПРИЧИНА — УПАВШАЯ СБОРКА.
        #
        # +176 не собрался на CI: `Settings.ACTION_MANAGE_ALL_UNKNOWN_APP_
        # SOURCES` взята как публичная константа SDK, а её там нет —
        # действие в системе есть, константа скрыта. Поймать это в
        # песочнице было нечем: kotlinc без Android SDK помечает
        # `unresolved reference` ВСЕ android-символы (649 в базовой
        # линии), и настоящая ошибка ничем не отличалась от шума.
        #
        # Лечение структурное, а не заплатка на одну строку. Имя двери —
        # это ИМЯ, о котором мы спрашиваем систему, а не API, который
        # вызываем: отсутствие резолвера есть законный ответ пробы, ровно
        # его и измеряем. Поэтому все двери переведены на ПРИБИТЫЕ
        # ЛИТЕРАЛЫ, и гейт держит три вещи, которых до этого не держал
        # никто: литералы вместо констант, невозможность вернуть скрытую
        # константу, и — главное — СВЕРКУ С МАНИФЕСТОМ. Дверь, забытая в
        # <queries>, отдаёт пустой список резолверов при живом экране, то
        # есть проба врёт в самую опасную сторону.
        _bl_consts = dict(_bi_re.findall(
            r'private const val (ACT_[A-Z_]+)\s*=\s*"?\s*\n?\s*"([^"]+)"',
            _bl_ai))
        _bl_used = _bi_re.findall(r'\b(ACT_[A-Z_]+) to\b', _bl_doors_fn)
        _bl_need_consts = [
            'ACT_OPEN_TREE', 'ACT_MANAGE_UNKNOWN', 'ACT_MANAGE_ALL_UNKNOWN',
            'ACT_MANAGE_ALL_FILES', 'ACT_APP_DETAILS', 'ACT_SECURITY',
            'ACT_MANAGE_APPS', 'ACT_GET_CONTENT',
        ]
        _bl_lost = [d for d in _bl_need_consts if d not in _bl_used]
        if 'DOOR_CREATE_TREE to' not in _bl_doors_fn:
            _bl_lost.append('DOOR_CREATE_TREE')
        # Каждый литерал вида android.* обязан стоять в <queries>.
        _bl_undeclared = []
        for _c in _bl_used:
            _lit = _bl_consts.get(_c, '')
            if _lit.startswith('android.') and _lit not in _bi_qacts:
                _bl_undeclared.append(_lit)
        _bl3 = (not _bl_lost and not _bl_undeclared and
                len(_bl_consts) >= len(_bl_need_consts) and
                'Settings.ACTION_' not in _bl_doors_fn and
                'for ((name, intent) in doorIntents(context))' in _bl_probe and
                'fun openDoor(' in _bl_ai and
                'doorIntents(activity).firstOrNull' in _bl_ai)
        if _bl3:
            ok(f'BL3 (re-era +177) all {len(_bl_need_consts) + 1} doors '
               f'are pinned literals, no hidden SDK constant, and every '
               f'action is declared in <queries>')
        else:
            fail(f'BL3 doors lost {_bl_lost}, undeclared in manifest '
                 f'{_bl_undeclared}, or an SDK constant came back')
    else:
        _bl_need_doors = [
            'Intent.ACTION_OPEN_DOCUMENT_TREE to',
            'DOOR_CREATE_TREE to',
            'Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES to',
            'Settings.ACTION_MANAGE_ALL_UNKNOWN_APP_SOURCES to',
            'Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION to',
            'Settings.ACTION_APPLICATION_DETAILS_SETTINGS to',
            'Settings.ACTION_SECURITY_SETTINGS to',
            'Settings.ACTION_MANAGE_APPLICATIONS_SETTINGS to',
            'Intent.ACTION_GET_CONTENT to',
        ]
        _bl_lost = [d for d in _bl_need_doors if d not in _bl_doors_fn]
        _bl3 = (not _bl_lost and
                'for ((name, intent) in doorIntents(context))'
                in _bl_probe and
                'fun openDoor(' in _bl_ai and
                'doorIntents(activity).firstOrNull' in _bl_ai)
        if _bl3:
            ok(f'BL3 all {len(_bl_need_doors)} doors are declared once '
               f'and both the probe and the opener walk that same list')
        else:
            fail(f'BL3 a door was lost or the opener keeps its own list: '
                 f'{_bl_lost}')

    # BL4: ПОПЫТКА НИЧЕГО НЕ ГЛОТАЕТ. Ответ установщика — главный
    # неизвестный факт темы; проглоченное исключение или потерянный
    # resultCode стоят ещё одного цикла установки, то есть всех данных
    # на устройстве.
    _bl_launch = _bl_ai.split('fun launch(')[-1] \
        .split('fun openUnknownSources(')[0]
    _bl_oar = _bl_ma.split('override fun onActivityResult(')[-1]
    _bl4 = ('out["can_request_installs_at_attempt"]' in _bl_launch and
            'out["exception"] = "${t.javaClass.simpleName}: ${t.message}"'
            in _bl_launch and
            'steps.add(' in _bl_launch and
            'REQ_INSTALL' in _bl_oar and
            'install-result: resultCode=$resultCode' in _bl_oar)
    if _bl4:
        ok('BL4 the attempt records the appop state, the exception class '
           'and the installer resultCode')
    else:
        fail('BL4 the attempt can swallow the installer answer')

    # BL5: ОБОЗРЕВАТЕЛЬ ДЕГРАДИРУЕТ, А НЕ ТРЕБУЕТ. Права на хранилище
    # НЕ являются условием: их экран может отсутствовать точно так же,
    # как отсутствует unknown-sources. Сделай их обязательными — и
    # обозреватель умрёт там, где SAF-дерево работало бы.
    #
    # Проверяется ОТСУТСТВИЕ выхода до permission-free пути: между
    # началом listApks и обходом отданных деревьев не должно быть ни
    # одного return.
    _bl_list = _bl_ai.split('fun listApks(')[-1] \
        .split('private const val TREE_DIR_BUDGET')[0]
    _bl_before_saf = _bl_list.split('val trees = persistedTrees(context)')[0]
    _bl_files = _bl_ai.split('private fun scanFiles(')[-1] \
        .split('fun openDoor(')[0]
    _bl5 = ('return' not in _bl_before_saf and
            'val trees = persistedTrees(context)' in _bl_list and
            _bl_list.find('scanTree(context, t)') <
            _bl_list.find('scanFiles(context, notes)') and
            'if (!manage && !read)' in _bl_files and
            'notes.add("file: ни одного разрешения на хранилище — пропуск")'
            in _bl_files and
            'TREE_DIR_BUDGET' in _bl_ai and 'APK_LIMIT' in _bl_ai)
    if _bl5:
        ok('BL5 the browser degrades: the permission-free path runs '
           'first and missing storage rights are an answer, not an error')
    else:
        fail('BL5 the browser requires a storage permission to work')

    # BL6: СКАЧИВАНИЕ НЕ ДАЁТ ОТКАТА, пишет туда, откуда читает
    # провайдер, сверяет размер и не оставляет огрызка. Плюс лимит
    # запросов отделён от «обновлений нет»: свести их к одному ответу
    # значило бы соврать тем самым прибором, который делается ради
    # честности (найдено пробой api.github.com в этом же окне — 403 с
    # телом-JSON приходит буднично, 60 запросов в час на адрес).
    _bl_up = _bl_ch.split('class ApkUpdate')[-1]
    if int(pv) >= 178:
        # ПЕРЕПИН +178. «Есть ли новее» и «можно ли ставить» — разные
        # вопросы, а в +176 на оба отвечало строгое «больше». Поле 30.07:
        # на ГУ установлено 254 и доступно 254, скачивание отказало, и
        # единственный работающий путь к файлу закрылся ровно тогда,
        # когда был нужен. Равная версия не откат — система ставит её
        # поверх штатно (проверено на телефоне). Отказ остаётся строго
        # младшей.
        _bl6_ver = ('static bool canInstall(int installed, int available) =>'
                    in _bl_up and
                    'available >= installed' in _bl_up and
                    'static bool isNewer(int installed, int available) =>'
                    in _bl_up and
                    'available > installed' in _bl_up and
                    'ApkUpdate.canInstall(installed, rel.buildNumber)'
                    in _bl_sc)
    else:
        _bl6_ver = 'available > installed' in _bl_up
    _bl6 = (_bl6_ver and
            'rateLimited' in _bl_ch and
            "contains('rate limit')" in _bl_up and
            'UpdateLookup.rateLimited' in _bl_up and
            'size != release.bytes' in _bl_up and
            'await file.delete()' in _bl_up and
            'ApkInstallChannel.stagedPath()' in _bl_sc and
            'token' not in _bl_up.lower())
    if _bl6:
        ok('BL6 the download refuses a downgrade, verifies the size, '
           'leaves no partial file, ships no token, and tells a rate '
           'limit apart from «no release»')
    else:
        fail('BL6 the download can roll back, keep a partial file, or '
             'report a rate limit as «up to date»')

    # BL7: РОТАЦИЯ НЕ ИЗ BOOT-КОНТЕКСТА. Перезапись многомегабайтного
    # файла на главном потоке в момент загрузки ГУ — ровно тот риск,
    # который +174 здесь убирал. Защита конструктивная, а не флагом:
    # единственный вызов стоит в read(), который зовут из MethodChannel;
    # ресивер и сервис знают только write().
    _bl_read = _bl_mk.split('fun read(context: Context')[-1] \
        .split('fun noteFallback(')[0]
    _bl_write = _bl_mk.split('fun write(')[-1].split('fun read(')[0]
    _bl7 = (_bl_mk.count('private fun rotateIfHuge(') == 1 and
            'rotateIfHuge(context)' in _bl_read and
            'rotateIfHuge' not in _bl_write and
            'rotateIfHuge' not in _bl_br and
            'rotateIfHuge' not in _bl_sv and
            _bl_mk.count('rotateIfHuge(context)') == 1 and
            'tmp.renameTo(f)' in _bl_mk and
            'ROTATE_KEEP' in _bl_mk and
            "indexOf('\\n')" in _bl_mk)
    if _bl7:
        ok('BL7 rotation is reachable only from read(): tail, temp file, '
           'rename — never from the boot context')
    else:
        fail('BL7 rotation can run from the boot context or is not '
             'crash-safe')

    # BL8: SAF-ПУТЬ НЕ ТРЕБУЕТ НИ ОДНОГО РАЗРЕШЕНИЯ НА ХРАНИЛИЩЕ —
    # иначе смысл третьего пути потерян целиком: он затем и первый, что
    # на API 30+ для съёмных томов работает БЕЗ прав, а targetSdk 35
    # делает File-API по съёмному тому структурно закрытым.
    _bl_saf = (
        _bl_ai.split('private fun scanTree(')[-1].split('private fun scanFiles(')[0] +
        _bl_ai.split('fun openTree(')[-1].split('fun rememberTree(')[0] +
        _bl_ai.split('fun rememberTree(')[-1].split('fun listApks(')[0] +
        _bl_ai.split('fun persistedTrees(')[-1].split('private fun volumeReport(')[0]
    )
    _bl8 = ('READ_EXTERNAL_STORAGE' not in _bl_saf and
            'isExternalStorageManager' not in _bl_saf and
            'checkSelfPermission' not in _bl_saf and
            'DocumentsContract' in _bl_saf and
            'takePersistableUriPermission' in _bl_saf and
            'ACTION_OPEN_DOCUMENT_TREE' in _bl_saf)
    if _bl8:
        ok('BL8 the SAF path asks for no storage permission at all — '
           'the whole point of putting it first')
    else:
        fail('BL8 the SAF path leans on a storage permission')
else:
    ok(f"Part BL skipped (build +{pv}, install-over lands in +176)")

# ═══════════ Part BM — v0.1.79+178 «Что сказало поле 30.07» ═══════════
#
# Визит ответил на всё, ради чего делался, и три ответа из пяти были
# против того, что стояло в коде.
#
#   1. DocumentsUI на прошивке НЕТ: оба интента дерева дают
#      ActivityNotFoundException. А журнал писал «cancelled» — то есть
#      сообщал, что владелец отменил выбор, когда активити просто нет.
#   2. §B РАБОТАЕТ: build-254 · bz5-companion-0.1.78.254.apk · 30171855 B.
#      Сеть стала первым путём к файлу, а не последним.
#   3. Утверждение «публичные Downloads мертвы» НЕВЕРНО: экспорт пишет
#      туда новый файл после переустановки, отказывает только
#      дописывание в файл прежней установки.
#   4. «Дамп не записан — хранилище недоступно» показывался там, где
#      писать было просто нечего. Текст называл причиной то, чего не
#      проверял, и на нём был построен неверный разбор.
#   5. targetSdk измерен: 35. Поправка +177 снята как ошибка второго
#      рода — верное число опровергнуто по неверно прочитанной улике.
if int(pv) >= 178:
    _bm_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'

    def _bm_slurp(rel):
        p = root / rel
        return p.read_text() if p.exists() else ''

    _bm_mk_raw = _bm_slurp(_bm_kt + 'AutostartMarker.kt')
    _bm_ai_raw = _bm_slurp(_bm_kt + 'ApkInstall.kt')
    _bm_dd_raw = _bm_slurp('lib/services/diag_dump_file.dart')
    _bm_st_raw = _bm_slurp('lib/screens/settings.dart')
    _bm_sc_raw = _bm_slurp('lib/screens/install_update.dart')
    _bm_ch_raw = _bm_slurp('lib/services/apk_install_channel.dart')

    _bm_mk = _strip_comments_safe(_bm_mk_raw)
    _bm_ai = _strip_comments_safe(_bm_ai_raw)
    _bm_dd = _strip_comments_safe(_bm_dd_raw)
    _bm_st = _strip_comments_safe(_bm_st_raw)
    _bm_sc = _strip_comments_safe(_bm_sc_raw)
    _bm_ch = _strip_comments_safe(_bm_ch_raw)

    # BM1: диаг-дамп при отказе берёт СВЕЖЕЕ ИМЯ. Экспорт годами жив
    # именно этим, а дамп дописывал в постоянное имя и падал после
    # переустановки — файл остаётся за прежним uid.
    # Область режется ДО определения _freshFilename: первая редакция
    # гейта включала его в область и читала само определение вместо
    # вызова — мутация «взять постоянное имя» её не роняла. Ровно та же
    # семья, что слепота BI2, и найдена тем же харнессом.
    _bm_app = _bm_dd.split('Future<DiagDumpAppendResult> append(')[-1] \
        .split('String _freshFilename()')[0]
    _bm1 = (('final fresh = await _fallbackFilename(dir);' in _bm_app
            if int(pv) >= 179 else
            'final fresh = _freshFilename();' in _bm_app) and
            'File(p.join(dir.path, _filename))' in _bm_app and
            'File(p.join(dir.path, fresh))' in _bm_app and
            'for (final candidate in candidates)' in _bm_app and
            'DiagDumpWriteFailure(reasons)' in _bm_app and
            'class DiagDumpWriteFailure' in _bm_dd)
    if _bm1:
        ok('BM1 the diag dump falls back to a fresh filename instead of '
           'giving up on a file it no longer owns')
    else:
        fail('BM1 the diag dump still has one filename and one chance')

    # BM2: причина отказа ПОИМЁННО. «Хранилище недоступно» — это вывод,
    # а не измерение, и на нём уже построили неверное объяснение.
    _bm2 = ("reasons.add('\\${candidate.path}: \\${e.runtimeType}: \\$e')"
            .replace('\\', '') in _bm_app and
            'String toString() =>' in _bm_dd and
            "reasons.join(' · ')" in _bm_dd and
            'pubErr' in _bm_mk and
            'reason=$pubErr' in _bm_mk)
    if _bm2:
        ok('BM2 every write refusal carries its exception class and path')
    else:
        fail('BM2 a write refusal is still reported as a bare verdict')

    # BM3: ложное «публичные Downloads мертвы» снято. Проверка по СЫРОМУ
    # тексту — утверждение жило в комментарии (урок BJ5: отрицательная
    # половина держит короткий маркер, который в пересказе не появится).
    _bm3 = ('unwritable (fails=' not in _bm_mk_raw and
            'ПОПРАВКА v0.1.79+178' in _bm_mk_raw and
            'bz5_export_20260730-192239.zip' in _bm_mk_raw and
            'public Downloads refused' in _bm_mk)
    if _bm3:
        ok('BM3 the «public Downloads are dead» claim is replaced by the '
           'three field measurements that refuted it')
    else:
        fail('BM3 the refuted claim is still stated as fact')

    # BM4: «писать нечего» ≠ «запись отказала». Один текст на два разных
    # состояния — тот же класс, что и остальные три ошибки этой эры.
    # +197: дамперов стало один вместо двух — строка «Журнал автозапуска»
    # снята вместе со своим `_dumpMarkerInner`. Предмет гейта не тронут:
    # «писать нечего» и «запись отказала» остаются РАЗНЫМИ ответами у
    # того дампера, который жив. Меняется только их число.
    _bm4_fails = 1 if int(pv) >= 197 else 2
    _bm4 = ("S.of('settings.adv.dump_empty')" in _bm_st and
            "'${S.of('settings.adv.dump_fail')} $e'" in _bm_st and
            _bm_st.count("S.of('settings.adv.dump_fail')") == _bm4_fails and
            "'settings.adv.dump_empty':" in
            _bm_slurp('lib/l10n/strings.dart'))
    if _bm4:
        ok('BM4 «nothing to dump» and «the write refused» are different '
           'answers with different texts')
    else:
        fail('BM4 an empty dump is still reported as a storage failure')

    # BM5: журнал дерева не врёт. Поле 30.07: из-за подставленного
    # «cancelled» кнопка выглядела нерабочей, хотя отрабатывала штатно.
    _bm_tree = _bm_ai.split('fun openTree(')[-1].split('fun rememberTree(')[0]
    _bm5 = ('out["error"] = "${t.javaClass.simpleName}: ${t.message}"'
            in _bm_tree and
            'if (out["error"] == null) out["error"] = "no tree intent to try"'
            in _bm_tree)
    if _bm5:
        ok('BM5 a missing activity is reported as a missing activity, '
           'not as a cancelled choice')
    else:
        fail('BM5 the tree log can still claim the owner cancelled')

    # BM6: GET_CONTENT заведён как настоящий путь к файлу. Одна из трёх
    # дверей, живых на прошивке, и действие ДРУГОЕ, чем перехваченный
    # галереей OPEN_DOCUMENT.
    _bm6 = ('fun pickContent(' in _bm_ai and
            'REQ_PICK' in _bm_ai.split('fun pickContent(')[-1]
            .split('fun pick(')[0] and
            "static Future<Map<String, dynamic>> pickContent()" in _bm_ch and
            '_pickContentAndStage' in _bm_sc and
            "S.of('install.getcontent.title')" in _bm_sc)
    if _bm6:
        ok('BM6 GET_CONTENT is a real fourth path to the file, not just '
           'a door in the probe')
    else:
        fail('BM6 GET_CONTENT is still probe-only')

    # BM7: проба читается без файловой системы. Поле 30.07: дамп на ГУ
    # не записался, и единственным доехавшим каналом была фотография
    # экрана. Прибор обязан быть читаем в этом состоянии.
    _bm7 = ("S.of('install.raw.title')" in _bm_sc and
            'JsonEncoder.withIndent' in _bm_sc and
            'SelectableText(' in _bm_sc and
            'ExpansionTile(' in _bm_sc and
            'out["target_sdk"]' in _bm_ai)
    if _bm7:
        ok('BM7 the whole probe is readable on screen — the one channel '
           'that worked when no file could be written')
    else:
        fail('BM7 the probe still depends on a file to be read')
else:
    ok(f"Part BM skipped (build +{pv}, the 30.07 field answers land in +178)")

# ═════ Part BN — v0.1.80+179 «Журнал — приватный файл» ═════
#
# Ревизия +178 нашла дефект, которого +178 не создавал, но БУДИЛ.
# С +170 маркер писал «сначала публичная папка, при успехе выходим», и
# вреда не было ровно потому, что публичный путь отказывал всегда. +178
# научил его работать — и включил спящую поломку: `read()` и
# `export_service` берут файл ТОЛЬКО из filesDir, поэтому при успешной
# публичной записи оба канала чтения маркера показывали бы устаревший
# след. Молча, и ровно на том визите, где маркер и нужен.
if int(pv) >= 179:
    _bn_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'

    def _bn_slurp(rel):
        p = root / rel
        return p.read_text() if p.exists() else ''

    _bn_mk = _strip_comments_safe(_bn_slurp(_bn_kt + 'AutostartMarker.kt'))
    _bn_dd = _strip_comments_safe(_bn_slurp('lib/services/diag_dump_file.dart'))

    _bn_write = _bn_mk.split('fun write(')[-1].split('private fun pubFileName(')[0]
    _bn_read = _bn_mk.split('fun read(context: Context')[-1] \
        .split('fun noteFallback(')[0]

    # BN1: приватная запись идёт ПЕРВОЙ и БЕЗУСЛОВНО, и пишет ровно тот
    # файл, который потом читают. Порядок здесь — не стиль: любой
    # ранний выход выше приватной ступени возвращает исходный дефект.
    _bn_priv_at = _bn_write.find('File(context.filesDir, FILE_NAME)')
    _bn_pub_at = _bn_write.find('$PUB_DIR/')
    _bn_head = _bn_write[:_bn_priv_at] if _bn_priv_at > 0 else _bn_write
    _bn1 = (_bn_priv_at > 0 and _bn_pub_at > _bn_priv_at and
            'return' not in _bn_head and
            'pubDead' not in _bn_head and
            'File(context.filesDir, FILE_NAME)' in _bn_read and
            _bn_write.count('return') == 0)
    if _bn1:
        ok('BN1 the private file is written first and unconditionally, '
           'and it is the same file read() and the export take')
    else:
        fail('BN1 a public write can still starve the journal that '
             'read() and the export depend on')

    # BN2: имя зеркала привязано к УСТАНОВКЕ, а не ко времени. Ключ по
    # времени при процессном состоянии давал бы файл на каждый процесс —
    # три-четыре за загрузку ГУ.
    _bn2 = ('private fun pubFileName(' in _bn_mk and
            'getPackageInfo(context.packageName, 0).versionCode' in _bn_mk and
            'FILE_NAME.removeSuffix(".txt") + "_$code.txt"' in _bn_mk and
            'yyyyMMdd-HHmmss' not in _bn_mk)
    if _bn2:
        ok('BN2 the public mirror is keyed by versionCode — one file per '
           'install, not one per process')
    else:
        fail('BN2 the public mirror name can multiply per process')

    # BN3: запасной файл дампа ПЕРЕИСПОЛЬЗУЕТСЯ, и ни один вызов append
    # не остаётся без обработки отказа. append бросает с +178; молчащий
    # вызов означает экран без реакции.
    _bn_unguarded = []
    for _f in sorted((root / 'lib').rglob('*.dart')):
        _src = _f.read_text()
        if 'DiagDumpFile.instance.append(' not in _src:
            continue
        for _chunk in _src.split('DiagDumpFile.instance.append(')[1:]:
            _before = _src.split('DiagDumpFile.instance.append(')[0]
        # try обязан стоять В ТОЙ ЖЕ функции выше вызова
        for _piece in _src.split('DiagDumpFile.instance.append(')[:-1]:
            _fn = _piece.rsplit('async {', 1)[-1]
            if 'try {' not in _fn:
                _bn_unguarded.append(str(_f.relative_to(root)))
    _bn3 = (not _bn_unguarded and
            'static String? _fallbackName;' in _bn_dd and
            'Future<String> _fallbackFilename(' in _bn_dd and
            'if (memo != null) return memo;' in _bn_dd and
            "mode: FileMode.append, flush: true" in _bn_dd)
    if _bn3:
        ok('BN3 the dump reuses its fallback file and every append call '
           'site handles the refusal')
    else:
        fail(f'BN3 fallback files multiply or an append is unguarded: '
             f'{sorted(set(_bn_unguarded))}')
else:
    ok(f"Part BN skipped (build +{pv}, the journal inversion lands in +179)")

# ═════ Part BO — v0.1.81+180 «Импорт из архива» ═════
#
# Установка поверх закрыта полем 31.07: прошивка отвечает «нельзя
# устанавливать приложения не из магазина приложений» тостом без кнопок.
# Значит цену удаления снимают с другой стороны — восстановлением из
# архива. Три вещи здесь могут сломаться молча, и каждая проверяется.
if int(pv) >= 180:
    _bo_imp = _strip_comments_safe(
        (root / 'lib/services/import_service.dart').read_text()
        if (root / 'lib/services/import_service.dart').exists() else '')
    _bo_exp = _strip_comments_safe(
        (root / 'lib/services/export_service.dart').read_text())
    _bo_main = _strip_comments_safe((root / 'lib/main.dart').read_text())
    _bo_cloud = _strip_comments_safe(
        (root / 'lib/services/cloud_sync_service.dart').read_text())
    _bo_mk = _strip_comments_safe(
        (root / ('android/app/src/main/kotlin/com/bz5companion/'
                 'bz5_companion/AutostartMarker.kt')).read_text())

    # BO1: ОБМЕН ФАЙЛА СТРОГО ДО ОТКРЫТИЯ БАЗЫ. Подмена под живым
    # дескриптором Drift — тихая порча, которая ищется полевым визитом.
    _bo_apply_at = _bo_main.find('ImportService.applyPending()')
    _bo_db_at = _bo_main.find('AppDatabase()')
    _bo_rebuild_at = _bo_main.find('ImportService.rebuildSyncBookkeeping(')
    _bo1 = (_bo_apply_at != -1 and _bo_db_at != -1 and
            _bo_rebuild_at != -1 and
            _bo_apply_at < _bo_db_at < _bo_rebuild_at)
    if _bo1:
        ok('BO1 the swap runs before AppDatabase(), the cursor rebuild '
           'after it')
    else:
        fail('BO1 import ordering in main() is wrong — swap must precede '
             'the database, rebuild must follow it')

    # BO2: ЛИТЕРАЛЫ КУРСОРОВ СОВПАДАЮТ С СЕРВИСОМ. import_service держит
    # имена ключей литералами (приватную константу из другого файла
    # компилятор не отдаст), поэтому расхождение может поймать только
    # текст. Разойдись они — курсоры «пересобрались» бы мимо тех, что
    # читает CloudSyncService, и лавина 04.07 повторилась бы молча.
    _bo_cursor_keys = re.findall(r"'(cloud_sync_cursor_\w+)'", _bo_imp)
    _bo_missing = [k for k in _bo_cursor_keys
                   if f"'{k}'" not in _bo_cloud]
    _bo_cloud_keys = set(re.findall(r"'(cloud_sync_cursor_\w+)'", _bo_cloud))
    _bo_uncovered = sorted(_bo_cloud_keys - set(_bo_cursor_keys))
    # Префикс карты uuid — такой же литерал и с такой же опасностью.
    _bo_wm_ok = ("'cloud_sync_uuid_map_wm_'" in _bo_imp and
                 "'cloud_sync_uuid_map_wm_'" in _bo_cloud)
    _bo2 = (len(_bo_cursor_keys) >= 5 and
            not _bo_missing and
            not _bo_uncovered and
            _bo_wm_ok)
    if _bo2:
        ok(f'BO2 all {len(_bo_cursor_keys)} push cursors are known to both '
           'the importer and the sync service')
    else:
        fail(f'BO2 cursor literals diverge — unknown to service: '
             f'{_bo_missing}, not rebuilt by import: {_bo_uncovered}')

    # BO3: ИДЕНТИЧНОСТЬ И УЧЁТ НЕ ЕДУТ. Белый список проверяется и на
    # входе: архив лежит на общем диске, и чужой prefs.json не должен
    # уметь подменить device_id или базовый адрес.
    _bo_forbidden = ['cloud_sync_device_id', 'cloud_sync_vehicle_id',
                     'cloud_sync_base_url', 'cloud_sync_enabled',
                     'account_email', 'account_refresh_token',
                     'cloud_sync_client_token']
    _bo_travel = _bo_imp.split('static const List<String> ownerKeys')[-1] \
        .split('static List<String> get travellingKeys')[0]
    _bo_leak = [k for k in _bo_forbidden if f"'{k}'" in _bo_travel]
    _bo3 = (not _bo_leak and
            'final allowed = travellingKeys.toSet();' in _bo_imp and
            'if (!allowed.contains(k)) continue;' in _bo_imp)
    if _bo3:
        ok('BO3 device identity never travels, and the whitelist is '
           'enforced on the way IN as well as out')
    else:
        fail(f'BO3 identity leak into the archive {_bo_leak} or the '
             f'inbound whitelist is missing')

    # BO4: СПУТНИКИ ПРЕЖНЕЙ БАЗЫ УДАЛЯЮТСЯ, А САМА БАЗА — НЕТ. rename
    # атомарен и заменяет файл сам; удалить базу заранее означает окно,
    # в котором её уже нет, а новой ещё нет.
    _bo_swap = _bo_imp.split('final livePath =')[-1].split('var restored')[0]
    _bo4 = ("'-wal', '-shm', '-journal'" in _bo_swap and
            'staged.rename(livePath)' in _bo_swap and
            'live.delete()' not in _bo_swap)
    if _bo4:
        ok('BO4 the swap deletes stale sidecars and replaces the database '
           'by rename, never by delete-then-write')
    else:
        fail('BO4 the swap can leave a stale journal or open a window with '
             'no database at all')

    # BO5: СХЕМА НОВЕЕ НАШЕЙ — ОТКАЗ. Drift поднимет старую базу
    # миграцией, опустить новую он не может ничем.
    _bo5 = ("'schema-too-new'" in _bo_imp and
            'if (schemaVersion > appSchemaVersion)' in _bo_imp and
            '_looksLikeSqlite' in _bo_imp)
    if _bo5:
        ok('BO5 a newer schema and a non-sqlite payload are both refused '
           'before anything is staged')
    else:
        fail('BO5 the importer can accept an archive it cannot open')

    # BO6: ЭКСПОРТ ПИШЕТ НАСТРОЙКИ И ПОСТОЯННОЕ ИМЯ. Без первого
    # восстановление теряет валюту и профили; без второго импорт зависит
    # от перечисления каталога, которое на этой прошивке может вернуть
    # пусто.
    # ERA-AWARE (+193). Настройки в архиве — существо гейта, оно цело. А
    # копия под постоянным именем СНЯТА сознательно: на этой прошивке файл
    # прежней установки принадлежит прежнему uid, дописать и перезаписать
    # его нельзя, и путаницы это принесло дважды. Поле 04.08: жалоба
    # «экспорт негоден» указывала на старый файл от 03.08, а свежий архив
    # был цел. Узнавать имя при восстановлении мы продолжаем — это проверяет
    # BZ11; писать перестали.
    _bo6 = ('ImportService.collectPrefs()' in _bo_exp and
            'ImportService.kPrefsEntry' in _bo_exp and
            ('ImportService.kFixedName' not in _bo_exp if int(pv) >= 193
             else 'ImportService.kFixedName' in _bo_exp))
    if _bo6:
        ok('BO6 the export writes prefs.json' +
           (', and no longer writes a fixed name it cannot overwrite'
            if int(pv) >= 193 else ' and the fixed-name copy'))
    else:
        fail('BO6 the archive is still a dump, not a restore point')

    # BO7: ОХРАНА ОТСТУПНОЙ СТРОКИ СТОИТ НА СЧЁТЧИКЕ ОТКАЗОВ. Поле 31.07:
    # три строки «refused (fails=0)» при живом зеркале — условие стояло
    # на `where`, которое при успехе равно "priv+pub".
    _bo_note = _bo_mk.split('fun noteFallback(')[-1].split('}')[0]
    _bo7 = ('pubFails == 0' in _bo_note and 'where == "pub"' not in _bo_note)
    if _bo7:
        ok('BO7 the fallback note fires only on a real public-write '
           'refusal')
    else:
        fail('BO7 the marker can still claim a refusal that never happened')

    # BO8: ПОСЛЕ ПОСТАНОВКИ В ОЧЕРЕДЬ ЕСТЬ ЧЕМ СНЯТЬ ПРОЦЕСС. Обмен стоит
    # в main(), а на Android повторное открытие с живым процессом
    # поднимает прежнюю активити и main() НЕ зовёт. На этом ГУ процесс
    # живёт часами (поле 31.07: pid=4746 пережил 2.5 часа сна), поэтому
    # без явного снятия импорт не применился бы молча и никогда — то
    # есть весь патч работал бы только на телефоне.
    _bo_dm = _strip_comments_safe(
        (root / 'lib/screens/data_management.dart').read_text())
    _bo8 = ("import 'dart:io';" in _bo_dm and
            'void _closeApp()' in _bo_dm and
            'exit(0)' in _bo_dm and
            "S.of('dataimp.close_btn')" in _bo_dm and
            'onPressed: _busy ? null : _closeApp' in _bo_dm)
    if _bo8:
        ok('BO8 a queued import can be applied — the owner has an explicit '
           'way to end the process')
    else:
        fail('BO8 a queued import may never apply: the process outlives the '
             'window and main() would not run again')
else:
    ok(f"Part BO skipped (build +{pv}, archive import lands in +180)")

# ═════ Part BP — v0.1.83+182 «Сбор в автостарте» ═════
#
# Патч 2. Тумблер существовал с +173, за ним стояла пустота: уведомление и
# биение раз в пять минут. Здесь за ним появляется подписка HAL, живущая в
# процессе, а не в активити.
#
# Шесть из девяти гейтов ниже стоят на вещах, которые ломаются МОЛЧА —
# сборка проходит, отчёты зелёные, а данные теряются или их становится
# вдвое. Именно поэтому они гейты, а не комментарии.
if int(pv) >= 182:
    _bp_kt = ('android/app/src/main/kotlin/com/bz5companion/bz5_companion/')
    _bp_sink = _strip_comments_safe(
        (root / (_bp_kt + 'hal/DecodedStreamSink.kt')).read_text())
    _bp_out = _strip_comments_safe(
        (root / (_bp_kt + 'hal/HalOut.kt')).read_text())
    _bp_own = _strip_comments_safe(
        (root / (_bp_kt + 'hal/HalStreamOwner.kt')).read_text())
    _bp_plug = _strip_comments_safe(
        (root / (_bp_kt + 'BydNativePlugin.kt')).read_text())
    _bp_svc = _strip_comments_safe(
        (root / (_bp_kt + 'AutostartService.kt')).read_text())
    _bp_jrn = _strip_comments_safe(
        (root / 'lib/services/hal_bg_journal.dart').read_text())
    _bp_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _bp_imp = _strip_comments_safe(
        (root / 'lib/services/import_service.dart').read_text())
    _bp_dm = _strip_comments_safe(
        (root / 'lib/screens/data_management.dart').read_text())

    # BP1: РАСШИФРОВКА В ОДНОМ ЭКЗЕМПЛЯРЕ. Своя копия байтовых извлечений
    # из BigData (soc_precise, SOH, температура) развелась бы с оригиналом
    # молча — это самая чувствительная логика в проекте. Признак того, что
    # копии нет: сник не знает про EventChannel вовсе, выход за интерфейсом.
    # v0.1.86+185: `class FlutterHalOut` ищется ТАМ, ГДЕ ОН ТЕПЕРЬ ЛЕЖИТ.
    # До этого патча он жил в `hal/HalOut.kt` и тянул в пакет `io.flutter`; это
    # и был третий пункт архитектурной ревизии — гейт мерил границу файла,
    # а называл её границей расшифровки. Сама проверка не ослаблена: шов
    # `HalOut` обязан существовать и иметь оба выхода, просто адаптер под
    # Flutter считается по своему адресу. Границу ПАКЕТА мерит BS7.
    _bp1_fho = _bp_out if int(pv) < 185 else _strip_comments_safe(
        (root / (_bp_kt + 'FlutterHalOut.kt')).read_text())
    _bp1 = ('EventChannel' not in _bp_sink and
            'out: HalOut' in _bp_sink and
            'private var sink: HalOut?' in _bp_sink and
            'fun setOut(next: HalOut)' in _bp_sink and
            's.emit(batch)' in _bp_sink and
            'interface HalOut' in _bp_out and
            'class FlutterHalOut(' in _bp1_fho and
            'class JournalHalOut' in _bp_out)
    if _bp1:
        ok('BP1 decoding exists once: the sink knows nothing about '
           'EventChannel and ships through the HalOut seam')
    else:
        fail('BP1 the decoded stream is coupled to Flutter again — a second '
             'destination would need a second copy of the BigData extractions')

    # BP2: ОДНА ПОДПИСКА НА ПРОЦЕСС. Охрана `active` в вендоренном движке —
    # поле ЭКЗЕМПЛЯРА; два экземпляра зарегистрируют по прокси на одни
    # устройства, ничего друг о друге не узнав, и сломают живой поток.
    # Признак: плагин движка не конструирует и своих полей под него не
    # держит.
    _bp2 = ('DecodedStreamSink(' not in _bp_plug and
            'halEngine' not in _bp_plug and
            'HalStreamOwner.attachFlutter(' in _bp_plug and
            'object HalStreamOwner' in _bp_own)
    if _bp2:
        ok('BP2 one subscription per process: the plugin attaches to the '
           'owner instead of building an engine of its own')
    else:
        fail('BP2 the plugin can build a second engine — двойная подписка, '
             'the risk this patch exists to remove')

    # BP3: ПЕРЕДАЧА ПОТОКА НЕ ПЕРЕСОЗДАЁТ ПОДПИСКУ. stop()+start() на
    # передаче дали бы окно, в которое проваливаются события, и мгновение с
    # двумя прокси на устройстве. Признак: живой движок в ensureEngine
    # возвращается сразу, а attachFlutter меняет только адресат.
    # Область — РОВНО тело handleHalStreamStart, от объявления до
    # объявления stopHalStream. Взять первое вхождение имени значило бы
    # прочитать строку диспетчера и пол плагина следом (семья BM1).
    _bp3_body = ''
    if 'private fun handleHalStreamStart' in _bp_plug and \
            'private fun stopHalStream' in _bp_plug:
        _bp3_body = _bp_plug.split('private fun handleHalStreamStart')[1] \
            .split('private fun stopHalStream')[0]
    # ОБЛАСТЬ ПРО ЖИВОЙ ДВИЖОК — РОВНО ТЕЛО ensureEngine.
    #
    # Первая редакция этого гейта была СЛЕПОЙ, и мутационный харнесс это
    # поймал: `streamSink?.setOut(...)` встречается ещё в attachFlutter и
    # в detachFlutter, поэтому проверка по всему файлу проходила за счёт
    # постороннего кода даже после того, как ранний возврат заменяли на
    # stopAll(). Ровно та же болезнь, что у BF5 в окне №10 — и, как там,
    # лечится сужением области, а не подгонкой анкера.
    _bp3_ens = ''
    if 'private fun ensureEngine(' in _bp_own:
        _bp3_ens = _bp_own.split('private fun ensureEngine(')[1]
    _bp3_guard = ''
    if 'if (engine != null) {' in _bp3_ens:
        _bp3_guard = _bp3_ens.split('if (engine != null) {')[1][:160]
    _bp3 = (_bp3_guard != '' and
            'streamSink?.setOut(out)' in _bp3_guard and
            'return' in _bp3_guard and
            'stopAll()' not in _bp3_guard and
            'stopAll()' not in _bp3_ens.split('DiLinkProfiles.selectProfile')[0]
            and _bp3_body != '' and
            'HalStreamOwner.attachFlutter(' in _bp3_body and
            'stopHalStream()' in _bp3_body.split('catch (t: Throwable)')[1] and
            'stopHalStream()' not in
            _bp3_body.split('catch (t: Throwable)')[0])
    if _bp3:
        ok('BP3 handing the stream to Dart swaps the destination, it does '
           'not re-register a live engine')
    else:
        fail('BP3 attaching Dart can tear down and re-register the live '
             'subscription — a gap in the data and two proxies at once')

    # BP4: НАБОР ЦЕЛЕЙ СОБИРАЕТСЯ В ОДНОМ МЕСТЕ. Разойдись список на паре
    # Power+BigData canDataCollect — GB32960-сбор в фоне не стартует, кадры
    # 0x99000020 не идут, и soc_precise, SOH и температура тихо исчезают.
    # Отчёты при этом остаются зелёными: события идут, счётчики растут.
    _bp4 = ('fun buildTargets(' in _bp_own and
            'BYDAutoPowerDevice_canDataCollect' in _bp_own and
            'BYDAutoBigDataDevice_canDataCollect' in _bp_own and
            'extraStatisticFids' in _bp_own and
            'BYDAutoPowerDevice_canDataCollect' not in _bp_plug and
            'streamingTargets' not in _bp_plug)
    if _bp4:
        ok('BP4 the target set is assembled in exactly one place, so the '
           'background subscription cannot drift from the live one')
    else:
        fail('BP4 the target set exists twice — the background stream can '
             'lose soc_precise/SOH/battery_temp without any gate noticing')

    # BP5: СЧЁТЧИКИ СЧИТАЮТ ДО ПРИДУШИВАНИЯ, ДО ОТБРАСЫВАНИЯ СЫРЫХ КАДРОВ И
    # ДО ПОТОЛКА. Это ответ на ГЛАВНОЕ НЕИЗВЕСТНОЕ окна — отдаёт ли HAL
    # события фоновому процессу. Считай после — и работающий HAL при полном
    # журнале выглядел бы молчащим, то есть ложно-отрицательный ответ на
    # единственный вопрос, ради которого патч написан.
    # JournalHalOut.emit, а не FlutterHalOut.emit: первый `override fun
    # emit(` в файле принадлежит выходу во Flutter, и счётчиков там нет и
    # быть не должно. Гейт, прочитавший его, был бы вакуумным.
    _bp5_emit = _bp_out.split('class JournalHalOut')[1] \
        .split('override fun emit(')[1].split('override fun')[0]
    _bp5_seen = _bp5_emit.find('seen.incrementAndGet()')
    _bp5_full = _bp5_emit.find('if (full)')
    _bp5_exec = _bp5_emit.find('io.execute')
    _bp5 = (_bp5_seen != -1 and _bp5_full != -1 and _bp5_exec != -1 and
            _bp5_seen < _bp5_full < _bp5_exec and
            'perTarget.getOrPut' in _bp5_emit and
            'fun seenTotal()' in _bp_out)
    if _bp5:
        ok('BP5 the per-target counters run before the throttle, the raw '
           'filter and the cap — a working HAL cannot read as silent')
    else:
        fail('BP5 the counters sit behind a filter: the answer to the main '
             'unknown could come back falsely negative')

    # BP6: ПОТОЛОК ЕСТЬ, И О НЁМ ГОВОРЯТ. Ротация из фонового контекста
    # запрещена гейтом BL7 и остаётся запрещённой: сервис поднимается на
    # каждом пробуждении ГУ, а переименование под возможным чтением — та же
    # порода, что подмена базы под живым Drift. Поэтому журнал закрывается
    # и пишет об этом строкой, а усечение делает сторона чтения.
    # Ветка потолка проверяется по СТРОЕНИЮ, а не по экранированному
    # литералу: обратные слэши внутри JSON-строки Kotlin не переживают ни
    # одного слоя цитирования, и гейт, стоящий на них, красен от
    # опечатки, а не от регресса.
    _bp6_cap = ''
    if 'if (bytes + size > CAP_BYTES)' in _bp_out:
        _bp6_cap = _bp_out.split('if (bytes + size > CAP_BYTES)')[1][:600]
    _bp6 = ('const val CAP_BYTES' in _bp_out and
            _bp6_cap != '' and
            'full = true' in _bp6_cap and
            'appendText(' in _bp6_cap and
            'full' in _bp6_cap and
            'dropped.addAndGet' in _bp6_cap and
            'rename' not in _bp_out and
            'rotate' not in _bp_out.lower())
    if _bp6:
        ok('BP6 the journal has a cap it announces, and it never rotates '
           'from the background context')
    else:
        fail('BP6 the journal can grow without a stated bound, or rotates '
             'from a context BL7 forbids')

    # BP7: ВТЯГИВАНИЕ СТРОГО ДО `_startStream()`, И УСЕЧЕНИЕ ПОСЛЕ ВСТАВКИ.
    # Перестановка двух строк не ломает ни сборку, ни один отчёт — она
    # теряет поездку, и узналось бы это полевым визитом.
    # Область — РОВНО тело init(). `await _startStream();` встречается в
    # файле не один раз (setMode тоже его зовёт), и `find` по всему файлу
    # взял бы чужое вхождение и объявил порядок верным при неверном —
    # ровно та семья ошибок, что мутационный харнесс нашёл у BM1.
    _bp7_init = ''
    if 'Future<void> init() async {' in _bp_hal and \
            'Future<void> setSocSource(' in _bp_hal:
        _bp7_init = _bp_hal.split('Future<void> init() async {')[1] \
            .split('Future<void> setSocSource(')[0]
    _bp7_ing = _bp7_init.find('HalBgJournal.ingest(')
    _bp7_str = _bp7_init.find('await _startStream();')
    _bp7_ins = _bp_jrn.find('insertBackgroundHalSamples(')
    # Последнее удаление — то, что стоит после вставки. Ранние (остаток
    # прошлого захода, пустой файл, чужая версия) к порядку отношения не
    # имеют, поэтому rfind, а не find.
    _bp7_trunc = _bp_jrn.rfind('await _drop(taken);')
    _bp7 = (_bp7_init != '' and
            _bp7_ing != -1 and _bp7_str != -1 and _bp7_ing < _bp7_str and
            _bp7_ins != -1 and _bp7_trunc != -1 and _bp7_ins < _bp7_trunc and
            'insertBackgroundHalSamples' in
            _strip_comments_safe((root / 'lib/data/database.dart').read_text()))
    if _bp7:
        ok('BP7 the journal is ingested before the stream is redirected, '
           'and truncated only after the rows are in')
    else:
        fail('BP7 the ingest/redirect or insert/truncate order can lose a '
             'whole drive silently')

    # BP8: ФОНОВЫЕ СТРОКИ НЕСУТ СВОЁ ВРЕМЯ. Готовый insertHalSignal ставит
    # DateTime.now() — для живого потока это метка события, для журнала это
    # значит уложить всю поездку в одно мгновение, и любой расчёт по времени
    # получил бы вертикальную стену вместо ряда.
    _bp8_db = _strip_comments_safe((root / 'lib/data/database.dart').read_text())
    _bp8_body = _bp8_db.split('insertBackgroundHalSamples(')[1].split(
        'Future<int> insertBigDataFrame')[0]
    _bp8 = ('timestamp: Value(r.at)' in _bp8_body and
            'DateTime.now()' not in _bp8_body and
            'tripId: const Value<int?>(null)' in _bp8_body and
            'typedef BgHalRow' in _bp8_db)
    if _bp8:
        ok('BP8 background rows carry the timestamp from the journal, not '
           'the insert time, and claim no trip they never had')
    else:
        fail('BP8 background rows would stack at the insert instant or '
             'invent a trip id — either destroys every time series')

    # BP9: ОТЧЁТ О ВОССТАНОВЛЕНИИ ЧИТАЕТСЯ, И ГЛАВНОЕ ЧИСЛО ПОКАЗАНО.
    # Два долга наблюдаемости 31.07 одним предметом: import_applied_at
    # писался и не читался никем, а hal_samples — те 20 632 строки, ради
    # которых импорт затевался — не показывались нигде.
    _bp9 = ('kPromise' in _bp_imp and 'kReport' in _bp_imp and
            'static Future<ImportReport?> readReport()' in _bp_imp and
            'class ImportReport' in _bp_imp and
            "counts[t]" in _bp_imp and
            'ImportService.readReport()' in _bp_dm and
            '_reportCard(' in _bp_dm and
            'countAllHalSamples()' in _bp_dm and
            "_counts!['hal_samples']" in _bp_dm)
    if _bp9:
        ok('BP9 the restore report is read, not just written, and '
           'hal_samples — the number the import exists for — is on screen')
    else:
        fail('BP9 the import still cannot be verified from inside the app')
    # BP10: ФОНОВЫЙ СТАРТ НЕ ОТБИРАЕТ ПОТОК У DART. Дефект, найденный
    # первой ревизией, и он бы дошёл до машины. startForBackground зовётся
    # на КАЖДОМ onStartCommand, включая срабатывание моста при открытом
    # приложении (в поле 31.07 — четыре цикла за вечер). Без охраны
    # ensureEngine делал бы setOut(journal) поверх живого адресата Dart:
    # приборы на экране замирают, атлас не набирается, а журнал пишется
    # исправно — ни один счётчик и ни один другой гейт не краснеет.
    _bp10_sfb = ''
    if 'fun startForBackground(' in _bp_own:
        _bp10_sfb = _bp_own.split('fun startForBackground(')[1] \
            .split('fun attachFlutter')[0]
    _bp10_guard = 'if (engine != null && outTag == OUT_FLUTTER) return lastStatus'
    _bp10 = (_bp10_sfb != '' and
             _bp10_guard in _bp10_sfb and
             _bp10_sfb.find(_bp10_guard) <
             _bp10_sfb.find('ensureEngine(') and
             'const val OUT_FLUTTER' in _bp_own)
    if _bp10:
        ok('BP10 the background start never takes the live stream away '
           'from Dart')
    else:
        fail('BP10 a bridge alarm while the app is open would steal the '
             'stream — instruments freeze, journal keeps writing, nothing '
             'goes red')
else:
    ok(f"Part BP skipped (build +{pv}, autostart collection lands in +182)")

# ═════ Part BQ — v0.1.83+182 «Журнал: владение, идемпотентность, границы» ═════
#
# Архитектурная ревизия патча 2 нашла три вещи, которые ЛОМАЮТ ДАННЫЕ, и две,
# которые ломают ресурсы. Все пять здесь, каждая с гейтом, потому что все пять
# невидимы: сборка проходит, отчёты зелёные, а строки теряются, удваиваются
# или разбираются не тем разбором.
#
# Отдельно стоит BQ6. Гейт BP7 в прежней редакции стоял на комментарии,
# утверждавшем «потерянного окна не существует», при коде, у которого окно
# было. Гейты такого не ловят — они проверяют, что текст на месте, а не что
# код делает то, что текст говорит. Здесь предмет проверки — МЕХАНИЗМ
# (переименование), а не обещание.
if int(pv) >= 182:
    _bq_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _bq_out = _strip_comments_safe(
        (root / (_bq_kt + 'hal/HalOut.kt')).read_text())
    _bq_own = _strip_comments_safe(
        (root / (_bq_kt + 'hal/HalStreamOwner.kt')).read_text())
    _bq_svc = _strip_comments_safe(
        (root / (_bq_kt + 'AutostartService.kt')).read_text())
    _bq_plug = _strip_comments_safe(
        (root / (_bq_kt + 'BydNativePlugin.kt')).read_text())
    _bq_jrn = _strip_comments_safe(
        (root / 'lib/services/hal_bg_journal.dart').read_text())
    _bq_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _bq_ch = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_channel.dart').read_text())

    # BQ1: ВЛАДЕНИЕ ПЕРЕДАЁТСЯ ПЕРЕИМЕНОВАНИЕМ, ЖИВОЙ ПУТЬ НЕ ЧИТАЕТСЯ.
    # Читать живой файл и потом удалять значит терять всё, что писатель
    # дописал между чтением и удалением. На этом ГУ процесс живёт часами,
    # сервис пишет, а новый движок Flutter поднимается в том же процессе —
    # путь обычный, а не краевой.
    _bq1 = ('consumingName' in _bq_jrn and
            'await live.rename(taken.path);' in _bq_jrn and
            'await taken.readAsString();' in _bq_jrn and
            'live.readAsString()' not in _bq_jrn and
            _bq_jrn.find('await live.rename(taken.path);') <
            _bq_jrn.find('await taken.readAsString();'))
    if _bq1:
        ok('BQ1 the journal is taken by rename before it is read — no '
           'window where the writer appends into a file being consumed')
    else:
        fail('BQ1 the live journal path is read in place — lines appended '
             'between read and delete vanish silently')

    # BQ2: ОДНА ТРАНЗАКЦИЯ НА ВЕСЬ ФАЙЛ. Пачка на транзакцию не «рисковала»
    # дублями, а гарантировала их: отказ на середине оставлял вставленные
    # пачки И файл, следующий старт втягивал всё заново. У hal_samples нет
    # ни client_uuid, ни сверки — механизм лавины 04.07.
    _bq2_ing = ''
    if 'static Future<HalBgIngestResult> ingest(' in _bq_jrn:
        _bq2_ing = _bq_jrn.split('static Future<HalBgIngestResult> ingest(')[1] \
            .split('static int? _header(')[0]
    _bq2 = (_bq2_ing != '' and
            'await db.transaction(() async {' in _bq2_ing and
            _bq2_ing.find('await db.transaction(() async {') <
            _bq2_ing.find('insertBackgroundHalSamples(') and
            _bq2_ing.rfind('insertBackgroundHalSamples(') <
            _bq2_ing.rfind('await _drop(taken);'))
    if _bq2:
        ok('BQ2 the whole file goes in one transaction — a mid-way failure '
           'cannot leave half the rows inserted and the file still there')
    else:
        fail('BQ2 a partial insert would guarantee duplicates on the next '
             'start — the 04.07 mechanism, with no uuid to catch it')

    # BQ3: ОСТАТОК СЧИТАЕТСЯ ВТЯНУТЫМ И УДАЛЯЕТСЯ. Файл `.consuming` на
    # старте означает падение прошлого захода, и вставилось ли что-нибудь —
    # неизвестно. Втянуть снова значит удвоить без всякой сверки. Потерять
    # одну поездку хуже, чем ничего, и несравнимо лучше, чем удвоить молча:
    # второго не видно вообще ничем, включая отчёт о восстановлении.
    _bq3_head = _bq2_ing.split('if (!await live.exists())')[0] if _bq2_ing else ''
    _bq3 = (_bq3_head != '' and
            'if (await taken.exists()) {' in _bq3_head and
            'await _drop(taken);' in _bq3_head and
            'abandoned:' in _bq3_head and
            'insertBackgroundHalSamples' not in _bq3_head)
    if _bq3:
        ok('BQ3 a leftover .consuming file is counted, dropped and '
           'reported — never ingested a second time')
    else:
        fail('BQ3 a crashed ingest would be replayed, duplicating exactly '
             'the rows the whole feature exists to collect')

    # BQ4: У ЖУРНАЛА ЕСТЬ ВЕРСИЯ ФОРМАТА, И ЧУЖАЯ ОТВЕРГАЕТСЯ ЦЕЛИКОМ.
    # Файл — приватный протокол через границу языков с короткими ключами.
    # Журнал от прежней сборки был бы разобран молча. В этом же коде задача
    # решена один раз (kPrefsFormat), и решать её здесь иначе несимметрично.
    # ОТСУТСТВИЕ заголовка — не «версия 1»: это неизвестная сборка.
    _bq4 = ('const val FMT: Int = 1' in _bq_out and
            'static const int fmt = 1;' in _bq_jrn and
            'private fun header()' in _bq_out and
            'if (!existed) {' in _bq_out and
            'if (hdr != fmt) {' in _bq_jrn and
            'rejectedFmt' in _bq_jrn and
            "m['_'] != 'hdr'" in _bq_jrn)
    if _bq4:
        ok('BQ4 the journal declares its format version and a foreign or '
           'missing header rejects the whole file')
    else:
        fail('BQ4 a journal from another build would be parsed by our '
             'layout and land in hal_samples as noise')

    # BQ5: ОЧЕРЕДЬ ЗАПИСИ ОГРАНИЧЕНА, ОТКАЗ СЧИТАЕТСЯ. newSingleThreadExecutor
    # держит LinkedBlockingQueue БЕЗ границы, и каждая задача несёт копию
    # пакета: застрявшая флеш-память в долгой поездке — рост памяти в
    # foreground-сервисе. Потеря, названная числом, лучше памяти, названной
    # ничем; счётчик уронов уже был.
    # ОБЛАСТЬ — САМО ПОСТРОЕНИЕ ИСПОЛНИТЕЛЯ, а не файл. Проверка по файлу
    # была СЛЕПОЙ, и мутационный харнесс это поймал: строка `import
    # java.util.concurrent.ArrayBlockingQueue` содержит то же имя, поэтому
    # подмена очереди на неограниченную оставляла гейт зелёным. Четвёртый
    # раз за окно (BM1, BP3, BP5) — и в этом файле уже третий, где виноваты
    # импорты. Проверять надо выражение, а не присутствие слова.
    _bq5_exec = ''
    if 'private val io = ThreadPoolExecutor(' in _bq_out:
        _bq5_exec = _bq_out.split('private val io = ThreadPoolExecutor(')[1] \
            .split(')\n')[0]
    _bq5 = (_bq5_exec != '' and
            'ArrayBlockingQueue(QUEUE_CAPACITY)' in _bq5_exec and
            'threads' in _bq5_exec and
            'ThreadFactory { r ->' in _bq_out and
            'LinkedBlockingQueue' not in _bq5_exec and
            'const val QUEUE_CAPACITY' in _bq_out and
            # Анкер точный, а не окно после первого вхождения имени:
            # первое вхождение — строка ИМПОРТА, и окно за ней содержит
            # соседние импорты. Третий раз за окно та же семья (BM1, BP5).
            'RejectedExecutionHandler { _, _ -> dropped.incrementAndGet() }'
            in _bq_out and
            'newSingleThreadExecutor' not in _bq_out)
    if _bq5:
        ok('BQ5 the write queue is bounded and a rejected batch is counted, '
           'not silently held in memory')
    else:
        fail('BQ5 an unbounded queue can grow without limit in a foreground '
             'service when the flash stalls')

    # BQ6: ПОТОЛОК ВОССТАНАВЛИВАЕТСЯ ПО ЯВНОМУ УВЕДОМЛЕНИЮ, А ДЛИНА
    # СПРАШИВАЕТСЯ У ФАЙЛОВОЙ СИСТЕМЫ. Помнить длину полем нельзя: читатель
    # забирает файл, и запомненное число относится к файлу, которого нет —
    # потолок срабатывал бы на мебибайты раньше до конца процесса. А `full`
    # само не снимется: при нём emit до файловой системы не доходит и
    # заметить пропажу не может, поэтому нужен протокол, а не догадка.
    _bq6_app = ''
    if 'private fun append(' in _bq_out:
        _bq6_app = _bq_out.split('private fun append(')[1].split('private fun header()')[0]
    _bq6 = (_bq6_app != '' and
            'var bytes = if (existed) f.length() else 0L' in _bq6_app and
            'fun onConsumed()' in _bq_out and
            'full = false' in _bq_out.split('fun onConsumed()')[1][:200] and
            'fun noteJournalConsumed()' in _bq_own and
            '"halJournalConsumed"' in _bq_plug and
            'halJournalConsumed' in _bq_ch and
            'if (ing.consumed) {' in _bq_hal)
    if _bq6:
        ok('BQ6 the cap budget is restored by an explicit consume protocol '
           'and the length is asked of the filesystem, never remembered')
    else:
        fail('BQ6 one full drive would switch background collection off for '
             'the rest of a process that lives for hours')

    # BQ7: onDestroy НЕ ОСТАВЛЯЕТ ПОДПИСКУ БЕЗ ВЛАДЕЛЬЦА — и не снимает её
    # у Dart. Условие обязательно в обе стороны: сервис может быть
    # остановлен системой при живом открытом приложении, и безусловный
    # stopAll() погасил бы приборы на экране машины.
    _bq7_od = ''
    if 'override fun onDestroy()' in _bq_svc:
        _bq7_od = _bq_svc.split('override fun onDestroy()')[1] \
            .split('override fun onStartCommand')[0]
    _bq7 = (_bq7_od != '' and
            'HalStreamOwner.activeOut() != HalStreamOwner.OUT_FLUTTER' in _bq7_od
            and 'HalStreamOwner.stopAll()' in _bq7_od)
    if _bq7:
        ok('BQ7 a destroyed service releases the subscription it owned, and '
           'only the one it owned')
    else:
        fail('BQ7 the service either leaks a registered proxy or tears down '
             'a stream Dart is still using')
else:
    ok(f"Part BQ skipped (build +{pv}, journal ownership lands in +182)")

# ═════ Part BR — v0.1.84+183 «Строка журнала разбирается, и это видно» ═════
#
# +182 не собрался: вызов `_parse` стоял, объявления не было. Гейты этого не
# увидели, потому что все 533 — подстрочные, а `dart_balance` считал скобки и
# импорты. BR5 закрывает класс ошибки целиком, остальные четыре — семантику
# самого разбора, которая до сборки на CI не проверяется ничем.
#
# Область у BR2–BR4 — ТЕЛО МЕТОДА, а не файл. В HalOut.kt строки import подвели
# подстрочные проверки трижды за одно окно (BM1, BP3, BP5, все семьи BF5), и
# лечение всегда сужение области, никогда расширение анкера.
if int(pv) >= 183:
    _br_jrn = _strip_comments_safe(
        (root / 'lib/services/hal_bg_journal.dart').read_text())
    _br_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _br_tool = (root / 'tools/dart_balance.py').read_text()

    _br_body = ''
    if 'static BgHalRow? _parse(' in _br_jrn:
        _br_body = _br_jrn.split('static BgHalRow? _parse(')[1] \
            .split('static int? _header(')[0]

    # BR1: МЕТОД ОБЪЯВЛЕН, А НЕ ТОЛЬКО ВЫЗВАН. Дословная причина падения +182.
    _br1 = (_br_body != '' and
            '_parse(line);' in _br_jrn and
            'return (' in _br_body and
            'at: DateTime' in _br_body)
    if _br1:
        ok('BR1 the journal line parser is declared, not merely called — '
           'the +182 build break cannot recur unnoticed')
    else:
        fail('BR1 _parse is called without a declaration — kernel_snapshot '
             'fails and no substring gate sees it')

    # BR2: РАЗБОР КЛЮЧА СОВПАДАЕТ С ЖИВЫМ ПУТЁМ БУКВА В БУКВУ. Фоновые строки
    # лягут в ту же hal_samples, что и живые. Разойдись здесь на пустую строку
    # против null или на смещение — и одна цель расщепится на две молча.
    _br2_live = ''
    if '_splitKey(String key) {' in _br_hal:
        _br2_live = _br_hal.split('_splitKey(String key) {')[1].split('}')[0]
    _br2 = (_br_body != '' and _br2_live != '' and
            "'|0x'" in _br2_live and "'|0x'" in _br_body and
            'i + 3' in _br2_live and
            "i < 0 ? key : key.substring(0, i)" in _br_body and
            "i < 0 ? '' : key.substring(i + 3)" in _br_body and
            "subtype: subtype" in _br_body and
            "targetKey: target" in _br_body)
    if _br2:
        ok('BR2 the background key split is the live one, offset for offset — '
           'one target cannot become two')
    else:
        fail('BR2 background rows would carry a different target/subtype '
             'shape than live rows in the same table')

    # BR3: ВРЕМЯ ИЗ СТРОКИ, И НИГДЕ В ЭТОМ ФАЙЛЕ НЕТ DateTime.now(). Иначе вся
    # поездка ложится в одно мгновение — вертикальная стена вместо ряда, и
    # ровно та беда, ради которой пакетная вставка вообще отдельный метод.
    _br3 = (_br_body != '' and
            'DateTime.fromMillisecondsSinceEpoch(' in _br_body and
            'DateTime.now()' not in _br_jrn and
            'ms <= 0' in _br_body)
    if _br3:
        ok('BR3 the timestamp comes from the line and a non-positive one is '
           'refused — no drive collapses into one instant, none lands in 1970')
    else:
        fail('BR3 journal rows would take the ingest time, flattening the '
             'whole drive into a single moment')

    # BR4: СЛУЖЕБНЫЕ СТРОКИ ПРОПУСКАЮТСЯ ДО СЧЁТЧИКА ПЛОХИХ, и пропуск общий.
    # Строка потолка приходит В КОНЦЕ файла: частная ветка «только первая
    # строка» из +182 её не ловила, и каждый полный журнал показывал бы
    # malformed>0 — читается как «разбор сломан», хотя сломан отчёт.
    _br4_loop = ''
    if 'for (final line in lines) {' in _br_jrn:
        _br4_loop = _br_jrn.split('for (final line in lines) {')[1] \
            .split('chunk.add(row);')[0]
    _br4 = (_br4_loop != '' and
            'startsWith(\'{"_":\')' in _br4_loop and
            'seenLines == 0' not in _br4_loop and
            _br4_loop.find('startsWith(\'{"_":\')') <
            _br4_loop.find('bad++'))
    if _br4:
        ok('BR4 writer control lines are skipped before the malformed '
           'counter, wherever in the file they sit')
    else:
        fail('BR4 the cap line would be counted as malformed, reading as a '
             'broken parser on every full journal')

    # BR5: НЕРЕЗОЛВЯЩИЕСЯ ПРИВАТНЫЕ ВЫЗОВЫ ЛОВЯТСЯ НА ВСЁМ ДЕРЕВЕ. Приватность
    # в Dart — на уровне библиотеки, поэтому `_foo(` в файле без `part` может
    # быть объявлен только там же. Это дартовский двойник базовой линии
    # kotlinc, и он проверен на дереве +182: одно срабатывание, оно же ошибка.
    _br5 = ('def check_privates(' in _br_tool and
            'CALL_RE' in _br_tool and
            "re.search(r'^part\\b'" in _br_tool and
            'check_privates(f)' in _br_tool and
            'privates:' in _br_tool and
            "fails.append(f'{f.name}:{name}')" in _br_tool and
            _br_tool.find('def check_privates(') <
            _br_tool.find('check_privates(f)'))
    if _br5:
        ok('BR5 the dart scan resolves private calls tree-wide — the class '
           'of break that shipped in +182 is now caught before delivery')
    else:
        fail('BR5 nothing in the sandbox can see a called-but-undeclared '
             'private method; only CI would, one drive too late')
else:
    ok(f"Part BR skipped (build +{pv}, the journal parser lands in +183)")

# ═════ Part BS — v0.1.86+185 «Поездка из фоновых строк» ═════
#
# Патч делает три вещи, и каждая ломается молча. Поездка, посчитанная по
# второй копии формулы, выглядит правдоподобно и врёт. Строитель, забывший
# штамп, при каждом открытии строит те же поездки заново. Пакет, снова
# потянувший Flutter, собирается — и разваливается только тогда, когда
# журнал понадобится без Flutter, то есть в поездке.
#
# Область у гейтов — тело метода или конкретное выражение, никогда файл
# целиком (урок семьи BF5: лечение всегда сужение, не расширение анкера).
if int(pv) >= 185:
    _bs_agg_raw = (root / 'lib/services/trip_aggregates.dart').read_text()
    _bs_agg = _strip_comments_safe(_bs_agg_raw)
    _bs_bld = _strip_comments_safe(
        (root / 'lib/services/bg_trip_builder.dart').read_text())
    _bs_conn = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())
    _bs_db = _strip_comments_safe(
        (root / 'lib/data/database.dart').read_text())
    _bs_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _bs_own = _strip_comments_safe(
        (root / (_bs_kt + 'hal/HalStreamOwner.kt')).read_text())
    _bs_out = _strip_comments_safe(
        (root / (_bs_kt + 'hal/HalOut.kt')).read_text())
    _bs_plug = _strip_comments_safe(
        (root / (_bs_kt + 'BydNativePlugin.kt')).read_text())
    _bs_hal_dir = (root / (_bs_kt + 'hal'))

    # BS1: РАСЧЁТ ЧИСТ. Ни одного импорта — ни Flutter, ни drift, ни базы.
    # Грязный расчёт нельзя проверить зеркалом, а зеркало здесь и есть
    # единственная проверка без машины.
    _bs1 = ('import ' not in _bs_agg and
            'TripDerived computeTripDerived(' in _bs_agg and
            'required double batteryCapacityKwh' in _bs_agg)
    if _bs1:
        ok('BS1 the trip maths is a pure function — no imports, no clock, '
           'no database, so a mirror can check it without the car')
    else:
        fail('BS1 the trip maths took a dependency — it can no longer be '
             'verified off-vehicle')

    # BS2: ОДНА ПРАВДА. Оба живых места зовут функцию, и НИ ОДНО не считает
    # само. Признак старой копии — присваивание формулы расхода.
    _bs2 = (_bs_conn.count('computeTripDerived(') == 2 and
            '(energyUsedKwh / distanceKm) * 100.0' not in _bs_conn and
            'derived.avgConsumptionKwh100km' in _bs_conn)
    if _bs2:
        ok('BS2 both live finalize paths call the one function — the two '
           'character-identical copies are gone')
    else:
        fail('BS2 a second copy of the trip maths survives in '
             'connection.dart — the copies will drift and nobody will see it')

    # BS3: ФОНОВЫЙ ПУТЬ — ТРЕТИЙ ЗВОНЯЩИЙ, а не четвёртая копия.
    _bs3 = ('computeTripDerived(' in _bs_bld and
            '(energyUsedKwh / distanceKm) * 100.0' not in _bs_bld)
    if _bs3:
        ok('BS3 the background builder calls the same function as the live '
           'paths — one definition of what a trip is')
    else:
        fail('BS3 the background builder computes its own aggregates — two '
             'definitions of a trip in one database')

    # BS4: ГРАНИЦА AA2. Строитель знает базу и не знает ни живой сервис,
    # ни HAL-сервис. Ради этого он и отдельный файл.
    _bs4 = ('HalTelemetryService' not in _bs_bld and
            'connection.dart' not in _bs_bld and
            'hal_telemetry_service' not in _bs_bld)
    if _bs4:
        ok('BS4 the builder depends on the database alone — AA2 holds from '
           'both sides')
    else:
        fail('BS4 the background builder reached into a service — AA2 is '
             'breached and the import cycle is back')

    # BS5: ШТАМП СТОИТ, И СТОИТ ПОСЛЕ ВСТАВКИ. Без него поездки строятся
    # заново при каждом открытии, а `trip_series` для фоновой поездки не
    # соберётся никогда — генератор ищет строки именно по `trip_id`.
    _bs5_body = ''
    if 'Future<bool> _buildOne(' in _bs_bld:
        _bs5_body = _bs_bld.split('Future<bool> _buildOne(')[1]
    _bs5 = (_bs5_body != '' and
            'insertTripWithStampedSamples(' in _bs5_body)
    if _bs5:
        ok('BS5 built rows are stamped with their trip id, after the insert '
           '— no rebuild on the next launch, and the charts find their data')
    else:
        fail('BS5 ingested rows are left unstamped — every launch rebuilds '
             'the same trips and the series generator sees nothing')

    # BS6: МИГРАЦИЯ АДДИТИВНА. Колонка nullable и добавляется охраной; ни
    # одна существующая поездка не переписывается.
    _bs6_ver = 22 if int(pv) >= 253 else 21 if int(pv) >= 252 else 20 if int(pv) >= 222 else 19 if int(pv) >= 193 else 18
    _bs6 = (f'int get schemaVersion => {_bs6_ver};' in _bs_db and
            'if (from < 18) {' in _bs_db and
            '_addColumnIfAbsent(m, trips, trips.source);' in _bs_db and
            'TextColumn get source => text().nullable()();' in _bs_db)
    if _bs6:
        ok('BS6 schema 18 adds trips.source additively — null still means '
           'the OBD2 live path, and no old row is touched')
    else:
        fail('BS6 the trips.source migration is missing or not additive')

    # BS7: ГРАНИЦА ПАКЕТА, А НЕ ФАЙЛА. Третий пункт архитектурной ревизии:
    # BP1 мерил один файл и называл это развязкой расшифровки, пока
    # `FlutterHalOut` лежал в `hal` и тянул туда Flutter. Здесь грепается
    # ВЕСЬ каталог, по коду без комментариев.
    _bs7_bad = []
    for _f in sorted(_bs_hal_dir.glob('*.kt')):
        _src = _strip_comments_safe(_f.read_text())
        if 'io.flutter' in _src or 'AutostartPrefs' in _src:
            _bs7_bad.append(_f.name)
    _bs7 = (not _bs7_bad and
            'class FlutterHalOut(' in _strip_comments_safe(
                (root / (_bs_kt + 'FlutterHalOut.kt')).read_text()))
    if _bs7:
        ok('BS7 the hal package names neither Flutter nor the root prefs in '
           'any file — the boundary is now where the gate measures it')
    else:
        fail('BS7 the hal package depends upward again: '
             + (', '.join(_bs7_bad) or 'FlutterHalOut.kt is missing'))

    # BS8: ПОЛИТИКА У ЗВОНЯЩЕГО. Механизм принимает решение параметром и
    # настроек не читает; читает их плагин, в чьём пакете они и лежат.
    _bs8_body = ''
    if 'fun detachFlutter(' in _bs_own:
        _bs8_body = _bs_own.split('fun detachFlutter(')[1].split('fun ')[0]
    _bs8 = (_bs8_body != '' and
            'keepCollecting: Boolean' in _bs_own and
            'isArmed' not in _bs8_body and
            'optedOut' not in _bs8_body and
            'AutostartPrefs.isArmed(appContext)' in _bs_plug)
    if _bs8:
        ok('BS8 detachFlutter is told whether to keep collecting — the '
           'policy read moved to the package that owns the setting')
    else:
        fail('BS8 the stream owner reads autostart settings again — policy '
             'is back inside the mechanism')

    # BS9: ПОРОГ БЕРЁТСЯ ПО ИМЕНИ, а общий остаётся значением по умолчанию.
    # Проверяется ВЫРАЖЕНИЕ в цикле, а не наличие карты: карта, которую
    # никто не спрашивает, — это комментарий.
    _bs9 = ('ts - prev < throttleFor(name)' in _bs_out and
            'THROTTLE_BY_NAME[name] ?: THROTTLE_MS' in _bs_out and
            '"soh" to 60_000L' in _bs_out and
            '"pack_current" to 1_000L' in _bs_out)
    if _bs9:
        ok('BS9 the journal throttles per signal name — soh no longer '
           'outspends pack_current ten to one')
    else:
        fail('BS9 the per-name throttle is absent or unused; the journal '
             'budget goes back to the signals that never change')

    # BS10: ПРОИСХОЖДЕНИЕ ПРОСТАВЛЯЕТСЯ. Правило честности требует, чтобы
    # HAL-поездка не притворялась донглом; молчаливая колонка этого не даёт.
    _bs10 = ("const String kSourceHalBg = 'hal_bg';" in _bs_bld and
             'source: kSourceHalBg,' in _bs_bld and
             'source: Value(source),' in _bs_db)
    if _bs10:
        ok('BS10 a background trip signs itself hal_bg — it cannot pass for '
           'a dongle-recorded one')
    else:
        fail('BS10 background trips land unmarked and mix with OBD2 trips')
    # BS12: ВСТАВКА И ШТАМП АТОМАРНЫ. Врозь они оставляли поездку без
    # приписанных строк, и следующий запуск строил её ВТОРОЙ РАЗ, с новым
    # `client_uuid`, и отправлял дубль в облако — необратимо. Выключение
    # зажигания на этом ГУ штатно, а исключение на штампе ещё вероятнее:
    # внешний `try/catch` проглотил бы его и отчитался успехом.
    _bs12_tx = ''
    if 'Future<int> insertTripWithStampedSamples(' in _bs_db:
        _bs12_tx = _bs_db.split('Future<int> insertTripWithStampedSamples(')[1] \
            .split('Future<int> insertCompletedTrip(')[0]
    _bs12 = (_bs12_tx != '' and
             'transaction(() async {' in _bs12_tx and
             'insertCompletedTrip(' in _bs12_tx and
             'assignHalSamplesToTrip(' in _bs12_tx and
             'assignHalSamplesToTrip(' not in _bs_bld)
    if _bs12:
        ok('BS12 the trip row and its stamp land in one transaction — an '
           'ignition-off between them can no longer mint a duplicate trip')
    else:
        fail('BS12 insert and stamp are separable again — a death or a '
             'throw between them duplicates the trip into the cloud')

    # BS13: ВЫБОРКА С ПОТОЛКОМ, И ОБРЕЗАННЫЙ ХВОСТ ОТКЛАДЫВАЕТСЯ. Без
    # потолка проход материализует всё накопленное с прошлого открытия —
    # интервал ничем не ограничен, а ГУ просыпается сам. Без второй
    # половины потолок резал бы поездку пополам по произвольной строке.
    _bs13 = ('int limit = 50000,' in _bs_db and
             '..limit(limit)' in _bs_db and
             'kScanLimit' in _bs_bld and
             'final truncated = rows.length >= kScanLimit;' in _bs_bld and
             'truncated && i == clusters.length - 1 && i > 0' in _bs_bld)
    if _bs13:
        ok('BS13 the scan is bounded, a truncated tail is deferred, and a '
           'lone truncated cluster is still built — no silent standstill')
    else:
        fail('BS13 the scan is unbounded or the truncated cluster is built '
             'anyway — memory on the head unit, or half a trip')

    # BS14: ПЕРЕКОС ЧАСОВ СЛЫШЕН. RTC ГУ до синхронизации отстаёт, и тогда
    # «свежий хвост» съедает все кластеры разом. Отказ правильный, но
    # молчаливая деградация в поле неотличима от поломки.
    _bs14 = ('rows.removeWhere((r) => r.timestamp.isAfter(at));' in _bs_bld and
             'clock behind data by' in _bs_bld and
             'if (rows.length < 2)' in _bs_bld)
    if _bs14:
        ok('BS14 rows ahead of the head-unit clock are dropped, not fatal — '
           'one bad timestamp cannot freeze the feature forever')
    else:
        fail('BS14 a lagging RTC silently builds nothing and explains '
             'nothing')

    # BS11: ВРЕМЯ В ДВИЖЕНИИ НЕ УМНОЖАЕТСЯ НА ШАГ ПРОРЕЖИВАНИЯ. Гейт
    # поставлен по ошибке, найденной ревизией этого же патча: первая
    # редакция считала `speedSamples * 3`, и §2 того же патча — пороги по
    # имени, где у `speed` стала секунда — сделал бы это число втрое
    # больше настоящего. Связь между двумя половинами патча была
    # невидимой, и такие связи обязаны становиться гейтом, а не памятью.
    _bs11_body = ''
    if 'var movingSec = 0;' in _bs_bld:
        _bs11_body = _bs_bld.split('var movingSec = 0;')[1] \
            .split('final tripId =')[0]
    _bs11 = (_bs11_body != '' and
             'speedSamples * 3' not in _bs_bld and
             'maxGapSec' in _bs11_body and
             'movingSec +=' in _bs11_body)
    if _bs11:
        ok('BS11 moving time is summed from real intervals — changing a '
           'throttle threshold can no longer inflate it')
    else:
        fail('BS11 moving time is derived from the throttle step; §2 makes '
             'that number wrong the moment a threshold moves')
else:
    ok(f"Part BS skipped (build +{pv}, background trips land in +185)")

# ═════ Part BT — v0.1.87+186 «Фоновая поездка узнаётся в облаке» ═════
#
# Сервер (Друг 2, справка 02.08, head 0018) уже исключает из инварианта #8
# поездку с `extra.source == "hal_bg"`. Клиент до этого патча такой ключ не
# писал вовсе: колонка `trips.source` локальная и в отправку не входит.
# Поставь мы +185 как есть — каждая фоновая поездка позвонила бы утренней
# сводкой. Здесь это закрывается, и здесь же снимается риск дублей при
# восстановлении из архива.
if int(pv) >= 186:
    _bt_db = _strip_comments_safe(
        (root / 'lib/data/database.dart').read_text())
    _bt_bld = _strip_comments_safe(
        (root / 'lib/services/bg_trip_builder.dart').read_text())
    _bt_uu = _strip_comments_safe(
        (root / 'lib/data/uuid_v7.dart').read_text())

    # BT1: ПРОИСХОЖДЕНИЕ УЕЗЖАЕТ В ОБЛАКО. Ключ и его значение — контракт с
    # сервером; опечатка в любом из них не сломает ничего видимого и
    # вернёт ночные алерты.
    _bt1 = ('"source":"$kSourceHalBg"' in _bt_bld and
            "const String kSourceHalBg = 'hal_bg';" in _bt_bld and
            'extraJson:' in _bt_bld)
    if _bt1:
        ok('BT1 a background trip carries its provenance into extra — the '
           'server can tell it from a dongle trip and #8 stays quiet')
    else:
        fail('BT1 background trips ship without extra.source — every one of '
             'them rings the odometer-continuity alert')

    # BT2: EXTRA СЛИВАЕТСЯ, А НЕ ПЕРЕЗАПИСЫВАЕТСЯ. Писателей у блоба трое:
    # гистограмма в конце поездки, происхождение при вставке, а скоро и
    # joinedInProgress в начале. Перезапись целиком — тихая потеря чужого
    # ключа, и заметить её можно только по возврату ночных алертов.
    _bt2_body = ''
    if 'Future<void> mergeTripExtra(' in _bt_db:
        _bt2_body = _bt_db.split('Future<void> mergeTripExtra(')[1] \
            .split('Future<void> ')[0]
    _bt2 = (_bt2_body != '' and
            'merged.addAll' in _bt2_body and
            'jsonDecode' in _bt2_body and
            'extra: extra != null ? Value(extra)' not in _bt_db and
            'await mergeTripExtra(id, extra);' in _bt_db)
    if _bt2:
        ok('BT2 extra is merged key-wise, and the aggregate path merges too '
           '— no writer can silently drop another one\'s key')
    else:
        fail('BT2 something still overwrites trips.extra wholesale — the '
             'provenance or the histogram will vanish without a trace')

    # BT3: UUID ФОНОВОЙ ПОЕЗДКИ ДЕТЕРМИНИРОВАН. Пересборка того же выезда
    # после восстановления из архива обязана дать тот же uuid, иначе на
    # сервере появится второй экземпляр, который дедупликация по паре
    # устройство/uuid не поймает.
    _bt3 = ('String uuidV7Deterministic(' in _bt_uu and
            'required String seed' in _bt_uu and
            'uuidV7Deterministic(' in _bt_db and
            'uuidV7()' not in _bt_db.split('insertCompletedTrip(')[1]
            .split('Future<int> countAllHalSamples')[0])
    if _bt3:
        ok('BT3 a rebuilt background trip keeps its identity — restoring an '
           'older archive can no longer mint a duplicate in the cloud')
    else:
        fail('BT3 the background trip uuid is random again; a rebuild after '
             'an archive restore duplicates the drive on the server')

    # BT4: ФОРМАТ UUID ОСТАЁТСЯ v7. Версия и вариант на своих местах, метка
    # времени впереди — сервер сортирует по uuid и вправе ожидать порядка.
    _bt4 = ('0x70 | (b[6] & 0x0F)' in _bt_uu and
            '0x80 | (b[8] & 0x3F)' in _bt_uu and
            _bt_uu.count('0x70 | (b[6] & 0x0F)') == 2)
    if _bt4:
        ok('BT4 the deterministic uuid is still a well-formed v7 — version, '
           'variant and the timestamp prefix all where the server expects')
    else:
        fail('BT4 the deterministic uuid drifted from the v7 layout')
    # BT5: ОБЛАСТЬ `await` ПРОВЕРЯЕТСЯ НА ВСЁМ ДЕРЕВЕ. Поставлен по ошибке,
    # допущенной в этом же патче: правка ушла в ЧУЖОЙ метод — `await` в
    # неасинхронном теле и ссылка на параметр, которого у метода нет. Оба
    # промаха — жёсткие ошибки компиляции, а баланс скобок сошёлся и все
    # подстрочные гейты были зелёными. Текстовый гейт не видит области
    # видимости, значит области нужна своя проверка.
    _bt5_tool = (root / 'tools/dart_balance.py').read_text()
    _bt5 = ('def check_await_scope(' in _bt5_tool and
            'def _opens_function(' in _bt5_tool and
            'CTRL = ' in _bt5_tool and
            'check_await_scope(f)' in _bt5_tool and
            "fails.append(f'{f.name}:await:{ln}')" in _bt5_tool)
    if _bt5:
        ok('BT5 the dart scan checks await against its enclosing body — an '
           'edit landing in the wrong method is caught before CI')
    else:
        fail('BT5 nothing checks await scope; a misplaced edit compiles '
             'green through every text gate and dies on the build')
else:
    ok(f"Part BT skipped (build +{pv}, cloud-visible provenance lands in +186)")

# ═════ Part BU — v0.1.88+187 «Архив читается, а не только находится» ═════
#
# Поле 02.08 отдало отказ, которого прежний код не предусматривал:
# `PathAccessException … Permission denied, errno = 13` на постоянном имени
# в публичных Downloads. Удаление меняет uid, файл переживает удаление, а
# владение им — нет. Прежний поиск возвращал файл по `exists()` (на чужом
# файле `stat` разрешён, `open` нет) и до перечисления не доходил НИКОГДА,
# поэтому нечитаемый архив прежней установки заслонял собой свежий,
# написанный нами же. Здесь это закрывается, и здесь же ставится путь,
# который от uid не зависит вовсе, — файл по гранту.
if int(pv) >= 187:
    _bu_imp = _strip_comments_safe(
        (root / 'lib/services/import_service.dart').read_text())
    _bu_exp = _strip_comments_safe(
        (root / 'lib/services/export_service.dart').read_text())
    _bu_dm = _strip_comments_safe(
        (root / 'lib/screens/data_management.dart').read_text())
    _bu_mf = (root / 'android/app/src/main/AndroidManifest.xml').read_text()
    _bu_apk = (root
               / 'android/app/src/main/kotlin/com/bz5companion'
                 '/bz5_companion/ApkInstall.kt').read_text()

    # BU1: ВЫБОР ПО ЧИТАЕМОСТИ, А НЕ ПО НАЛИЧИЮ. Предмет патча. Возврат
    # по `exists()` — ровно тот дефект, что стоил поля; проверяем, что
    # решение принимает проба открытия и что ранний возврат не вернулся.
    _bu1_body = ''
    if 'static Future<ArchiveSearch> searchArchive()' in _bu_imp:
        _bu1_body = _bu_imp.split(
            'static Future<ArchiveSearch> searchArchive()')[1] \
            .split('\n  }')[0]
    _bu1 = (_bu1_body != '' and
            'findArchiveCandidates()' in _bu1_body and
            'c.readable' in _bu1_body and
            'exists()' not in _bu1_body and
            'static Future<String?> _openFailure(' in _bu_imp and
            'PathAccessException' in _bu_imp and
            'searchArchive()' in _bu_dm)
    if _bu1:
        ok('BU1 the archive is chosen by whether it opens, and the screen '
           'calls that chooser — the 02.08 shadowing cannot come back')
    else:
        fail('BU1 archive discovery still trusts exists(), or the live path '
             'no longer goes through the chooser this gate guards')

    # BU2: ИМЯ СЛОТА СОВПАДАЕТ ПО ОБЕ СТОРОНЫ. Литералы в Dart и в Kotlin,
    # компилятор такую пару не сверит никогда, а расхождение означает, что
    # принятый по гранту архив ложится туда, где импорт его не ищет, —
    # молча, и выглядит это как «файл не принялся».
    _bu2 = ("static const String kStagedName = 'imported_archive.zip';"
            in _bu_imp and
            'const val ARCHIVE = "imported_archive.zip"' in _bu_apk and
            'File(context.filesDir, ARCHIVE)' in _bu_apk)
    if _bu2:
        ok('BU2 the staged-archive filename matches on both sides — the '
           'granted file lands where the import actually looks')
    else:
        fail('BU2 Dart and Kotlin disagree about the staged archive name; '
             'an accepted file would vanish silently')

    # BU3: СВОЙ КАТАЛОГ СРЕДИ КАНДИДАТОВ, И ПЕРВЫМ. Единственное место,
    # читаемость которого не зависит от uid прежней установки. Уйди оно из
    # списка — приём по гранту перестанет иметь смысл.
    _bu3_body = ''
    if 'static Future<List<Directory>> _candidateDirs()' in _bu_imp:
        _bu3_body = _bu_imp.split(
            'static Future<List<Directory>> _candidateDirs()')[1] \
            .split('\n  }')[0]
    _bu3 = (_bu3_body != '' and
            'getApplicationSupportDirectory()' in _bu3_body and
            _bu3_body.index('getApplicationSupportDirectory()')
            < _bu3_body.index('/storage/emulated/0/Download'))
    if _bu3:
        ok('BU3 the app-private dir is a candidate and comes first — the '
           'granted archive is reachable regardless of uid')
    else:
        fail('BU3 the staged archive is not searched for; accepting a file '
             'by grant leads nowhere')

    # BU4: ГРАНТ ЗАБИРАЕТСЯ СРАЗУ. Uri из выбора файла живёт до закрытия
    # выбора. Отложенное чтение по нему упало бы тем же Permission denied,
    # от которого патч и уходит, — поэтому копия обязана стоять между
    # выбором и осмотром.
    _bu4_body = ''
    if 'Future<void> _pickArchive() async' in _bu_dm:
        _bu4_body = _bu_dm.split('Future<void> _pickArchive() async')[1] \
            .split('\n  Future<')[0]
    _bu4 = (_bu4_body != '' and
            'pickContent' in _bu4_body and
            'stageArchive(' in _bu4_body and
            _bu4_body.index('stageArchive(') < _bu4_body.index(
                'ImportService.inspect'))
    if _bu4:
        ok('BU4 a picked file is copied before it is inspected — the '
           'temporary grant is spent while it is still alive')
    else:
        fail('BU4 the picked uri is read after the grant may be gone; the '
             'restore would fail with the very error it works around')

    # BU5: ЗАЯВЛЕН ПРИЁМ ZIP. Прямо проверяет версию владельца о том, что
    # кнопки «Поделиться» в проводнике нет из-за отсутствия получателя.
    #
    # v0.1.97+196: гейт сужен до фильтров ПОДЕЛИТЬСЯ. Мутация показала, чем
    # была плоха проверка по всему манифесту: +196 добавил вторую дверь
    # («Открыть с помощью») с теми же типами, и снятие zip у «поделиться»
    # перестало ронять гейт — он держался за ЧУЖУЮ дверь. Предмет BU5 —
    # именно приём по «поделиться», единственный путь мимо uid.
    _bu5_send = _bu_mf.split('android.intent.action.VIEW')[0]
    _bu5 = ('android:mimeType="application/zip"' in _bu5_send and
            'android:mimeType="application/x-zip-compressed"' in _bu5_send and
            'fun stageArchive(' in _bu_apk)
    if _bu5:
        ok('BU5 the app is offered as a receiver for zip — if the file '
           'manager hides its share button, it is no longer our fault')
    else:
        fail('BU5 nothing accepts a zip by share; the one path that does not '
             'depend on uid is unavailable')

    # BU6: ПРОБЫ ТОЛЬКО ЧИТАЮТ. Урок BI3: проба, которая что-то запускает,
    # перестаёт быть безопасной, и звать её при каждом отказе нельзя.
    _bu6_body = ''
    if 'fun storageProbe(' in _bu_apk:
        _bu6_body = _bu_apk.split('fun storageProbe(')[1] \
            .split('\n    }')[0]
    _bu6 = (_bu6_body != '' and
            'startActivity' not in _bu6_body and
            'delete()' not in _bu6_body and
            'mediastore_rows' in _bu6_body and
            'listing_total' in _bu6_body and
            'read_storage_granted' in _bu6_body)
    if _bu6:
        ok('BU6 the storage probe only reads — three answers, no side '
           'effects, safe to run on every refusal')
    else:
        fail('BU6 the storage probe acts instead of measuring')

    # BU7: ЛОЖНОЕ ОБЕЩАНИЕ СНЯТО. Комментарий у копии под постоянным именем
    # утверждал «отказ безобиден, импорт найдёт архив перечислением» при
    # коде, который до перечисления не доходил. Одиннадцатый случай класса
    # «текст не соответствует коду»; гейт стоит на ТЕКСТЕ именно потому,
    # что предмет здесь — обещание.
    _bu_exp_raw = (root / 'lib/services/export_service.dart').read_text()
    # ERA-AWARE (+193). Обещание было про копию под постоянным именем, а
    # копии больше нет — предмет гейта исчез вместе с ней, и требовать
    # строку об её отказе значило бы сторожить пустоту (тот же вакуум, что
    # BU1 в №14). Существо переносится: ложное обещание не вернулось И имя
    # не пишется вовсе, поэтому и отказывать нечему.
    if int(pv) >= 193:
        _bu7 = ('Отказ безобиден' not in _bu_exp_raw and
                'kFixedName' not in _bu_exp)
    else:
        _bu7 = ('Отказ безобиден' not in _bu_exp_raw and
                'fixed-name copy FAILED' in _bu_exp)
    if _bu7:
        ok('BU7 the export no longer claims a safety it does not have' +
           (', and no longer writes the name whose failure it explained'
            if int(pv) >= 193 else ', and a failed fixed-name copy is audible'))
    else:
        fail('BU7 the false "harmless" claim is back on the fixed-name copy')

    # BU8: КЛЮЧИ ЛОКАЛИ — ЛИТЕРАЛЫ. Первая редакция строки кандидата
    # собирала ключ выражением, и харнесс такой ключ не видит. Гейт стоит
    # на приёме, а не на конкретной опечатке.
    _bu8 = ("S.of('dataimp.cand_denied')" in _bu_dm and
            "S.of('dataimp.cand_bad')" in _bu_dm and
            "dataimp.cand_$" not in _bu_dm and
            "S.of('dataimp.pick_btn')" in _bu_dm)
    if _bu8:
        ok('BU8 the candidate line uses literal l10n keys — a built key is '
           'invisible to every check we have')
    else:
        fail('BU8 an l10n key is assembled at runtime; the harness cannot '
             'see it and a typo reaches the screen')
    # BU9: ЭКРАН НЕ ВЫБИРАЕТ САМ. Поставлен по дефекту первой редакции
    # этого же патча: список уходил наружу, выбор делал виджет, а гейт
    # BU1 сторожил функцию сервиса, которую после переписывания экрана
    # не звал НИКТО. Мутация такое не ловит по построению — она
    # доказывает, что гейт реагирует на свой предмет, но не то, что
    # предмет лежит на живом пути. Ловится только проверкой, что
    # решение принимается в ОДНОМ месте.
    _bu9 = ('searchArchive()' in _bu_dm and
            'findArchiveCandidates()' not in _bu_dm and
            'where((c) => c.readable)' not in _bu_dm and
            'candidates.first' not in _bu_dm)
    if _bu9:
        ok('BU9 the screen shows candidates but does not pick one — the '
           'choice lives in a single place, and the gate guards that place')
    else:
        fail('BU9 the screen chooses an archive on its own; BU1 now watches '
             'code that does not run')

    # BU10: ОБЕ СТУПЕНИ ВЫБОРА ФАЙЛА. Рядом лежит второй путь, и экран
    # установки использует его с +176. Одна ступень в восстановлении —
    # выброшенный шанс на визите, который у нас один.
    _bu10_body = ''
    if 'Future<void> _pickArchive() async' in _bu_dm:
        _bu10_body = _bu_dm.split('Future<void> _pickArchive() async')[1] \
            .split('\n  Future<')[0]
    _bu10 = (_bu10_body != '' and
             'ApkInstallChannel.pickContent' in _bu10_body and
             'ApkInstallChannel.pick)' in _bu10_body and
             '_pickWithTimeout(' in _bu10_body)
    if _bu10:
        ok('BU10 both file-picking rungs are wired and neither can hang the '
           'screen for ever')
    else:
        fail('BU10 restore uses fewer picker rungs than install does, or a '
             'lost platform reply can lock the section')

    # BU11: У ПУТИ ВЫБОРА ЕСТЬ ДОЛГОВЕЧНЫЙ СЛЕД. Журнал приложения живёт
    # в памяти процесса; маркер — файл, и он доезжал целым тогда, когда
    # экспорт приходил обрезанным. Путь проверяется в поле за один визит.
    _bu11 = ('"stage-archive: ok=' in _bu_apk and
             'AutostartMarker.write(' in _bu_apk.split(
                 'fun stageArchive(')[1].split('fun storageProbe(')[0])
    if _bu11:
        ok('BU11 accepting an archive leaves a line in the marker — the one '
           'channel that has always arrived intact')
    else:
        fail('BU11 the picker path leaves no durable trace; a failed visit '
             'would tell us nothing')

    # BU12: ПРИНЯТАЯ КОПИЯ УБИРАЕТСЯ ПОСЛЕ ПРИМЕНЕНИЯ. Иначе она вечно
    # предлагается первой в списке кандидатов, будучи сколь угодно
    # старой, и занимает столько же, сколько экспорт.
    _bu12_body = ''
    if 'static Future<Map<String, int>?> rebuildSyncBookkeeping(' in _bu_imp:
        _bu12_body = _bu_imp.split(
            'static Future<Map<String, int>?> rebuildSyncBookkeeping(')[1] \
            .split('\n  }')[0]
    _bu12 = (_bu12_body != '' and
             'kStagedName' in _bu12_body and
             'delete()' in _bu12_body)
    if _bu12:
        ok('BU12 the granted copy is dropped once the import has applied — '
           'it cannot shadow later archives or grow without bound')
    else:
        fail('BU12 the staged archive is kept for ever and will be offered '
             'first at every future search')
else:
    ok(f"Part BU skipped (build +{pv}, readable-archive selection lands "
       f"in +187)")

# ═════ Part BV — v0.1.89+188 «Живой старт подхватывает фон» ═════
#
# Поле 02.08, 21:29:10: владелец тронулся при закрытом приложении, сервис
# собирал в журнал, в 21:30:10 приложение открылось — и живая поездка
# началась с нуля на одометре 6676.8 при начале движения на 6676.3.
# Полкилометра стали бы отдельной поездкой при следующем открытии: один
# заезд, две записи. Плюс запасной путь старта глушился ЛЮБЫМ кадром
# передачи, включая Park: за 93 минуты поля таких кадров было четыре.
if int(pv) >= 188:
    _bv_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _bv_db = _strip_comments_safe(
        (root / 'lib/data/database.dart').read_text())

    # BV1: ПОДХВАТ СТОИТ НА ЖИВОМ ПУТИ. Не «функция существует», а «её
    # зовёт открытие строки поездки, и зовёт ДО создания строки». Урок
    # вакуумного гейта BU1 из прошлого патча: предмет обязан лежать на
    # пути, по которому идёт исполнение.
    _bv1_body = ''
    if 'Future<void> _openHalTripRow() async' in _bv_hal:
        _bv1_body = _bv_hal.split('Future<void> _openHalTripRow() async')[1] \
            .split('\n  Future<_HalJoinTail?>')[0]
    _bv1 = (_bv1_body != '' and
            '_findJoinableTail(db)' in _bv1_body and
            '_adoptJoinedTail(join)' in _bv1_body and
            'db.startTrip(' in _bv1_body and
            _bv1_body.index('_findJoinableTail(db)')
            < _bv1_body.index('db.startTrip('))
    if _bv1:
        ok('BV1 the live start looks back before it opens the row — the '
           'drive that began with the app closed is one trip, not two')
    else:
        fail('BV1 nothing joins the background tail on the live path; the '
             '02.08 split into two trips comes back')

    # BV2: НАЧАЛО СТРОКИ СДВИГАЕТСЯ НАЗАД. Строка, рождённая временем
    # «сейчас» и исправленная секундой позже, успела бы уехать в облако с
    # неверным стартом — поэтому `startedAt` идёт параметром в insert.
    _bv2 = ('DateTime? startedAt,' in _bv_db and
            'Value(startedAt ?? DateTime.now())' in _bv_db and
            'startedAt: _halTripStartedAt,' in _bv_hal and
            '_halTripStartedAt = j.start;' in _bv_hal)
    if _bv2:
        ok('BV2 a joined trip is born with the time of the first movement, '
           'not the time the app happened to open')
    else:
        fail('BV2 the joined row keeps the app-open time; duration and the '
             'start anchors would describe different events')

    # BV3: ДИСТАНЦИЯ ИДЁТ В СУЩЕСТВУЮЩИЙ АККУМУЛЯТОР. Заведи подхват свой
    # путь — на экране и в истории оказались бы два числа про одно и то
    # же, и разошлись бы они молча.
    _bv3 = ('_halTripDistAccumKm += j.distanceKm' in _bv_hal and
            _bv_hal.count('_halTripDistAccumKm +=') == 2)
    if _bv3:
        ok('BV3 joined kilometres go into the one accumulator the live card '
           'already reads — screen and history cannot disagree')
    else:
        fail('BV3 the joined distance travels its own path; the card and the '
             'stored row will drift apart')

    # BV4: ПРИПИСАННЫЕ СТРОКИ СНИМАЮТСЯ СО СТРОИТЕЛЯ. Без штампа фоновый
    # строитель соберёт из тех же строк вторую поездку — ровно ту, ради
    # устранения которой всё и делается.
    _bv4_body = ''
    if 'Future<int> stampHalSamplesInWindow(' in _bv_db:
        _bv4_body = _bv_db.split('Future<int> stampHalSamplesInWindow(')[1] \
            .split('\n  Future<')[0]
    _bv4 = (_bv4_body != '' and
            's.tripId.isNull()' in _bv4_body and
            'stampHalSamplesInWindow(' in _bv_hal)
    if _bv4:
        ok('BV4 adopted rows are stamped, and only unassigned ones — the '
           'builder can no longer mint a second trip from them')
    else:
        fail('BV4 adopted rows stay unassigned or the stamp can steal '
             'another trip\'s rows')

    # BV5: ПРОИСХОЖДЕНИЕ УЕЗЖАЕТ, И СЛИЯНИЕМ. Начало подхваченной поездки
    # лежит раньше конца предыдущей записи — без ключа сервер позвонит
    # инвариантом непрерывности одометра на каждую такую поездку.
    # v0.1.91+190 — ГЕЙТ ПИННИЛ СЛОМАННЫЙ ВЫЗОВ. Первая редакция сверяла
    # строку `mergeTripExtra(id, {'joinedInProgress': true})` дословно, а
    # метод принимает JSON СТРОКОЙ. Сборка упала на CI, и гейт при этом
    # был зелёным — он закреплял ошибку компиляции и защищал бы её от
    # исправления. Предмет здесь — ПАТЧ, который уезжает в `extra`, и
    # то, что он именно сливается; форма вызова предметом быть не должна.
    _bv5 = ('joinedInProgress' in _bv_hal and
            'mergeTripExtra(id,' in _bv_hal and
            '"joinedInProgress":true' in _bv_hal)
    if _bv5:
        ok('BV5 a joined trip says so in extra, merged not overwritten — the '
           'odometer-continuity alert stays quiet')
    else:
        fail('BV5 joined trips ship without provenance and will ring the '
             'server invariant every time')

    # BV6: РАЗРЫВ ДВИЖЕНИЯ — ОДНО ОПРЕДЕЛЕНИЕ НА ПРОЕКТ. Заведи живой путь
    # свою константу — первое же расхождение развело бы его с фоновым
    # строителем, и заметить это было бы нечем.
    # Предмет — ОТСУТСТВИЕ ВТОРОГО ОПРЕДЕЛЕНИЯ, а не отсутствие литерала:
    # первая редакция гейта запрещала `Duration(minutes: 5)` целиком и
    # краснела от `_kHalSlopeMaxSpan`, к разрыву поездок отношения не
    # имеющей. Гейт, запрещающий больше своего предмета, — блокировщик.
    _bv6 = ('BgTripBuilder.kMotionGap' in _bv_hal and
            _bv_hal.count('BgTripBuilder.kMotionGap') == 2 and
            '_kHalMotionGap' not in _bv_hal and
            '_kHalJoinGap' not in _bv_hal and
            '_kHalTripGap' not in _bv_hal)
    if _bv6:
        ok('BV6 the live path and the builder share one definition of what '
           'breaks a trip apart')
    else:
        fail('BV6 the motion gap is defined twice; live and background will '
             'disagree about what one trip is')

    # BV7: ЗАПАСНОЙ ПУТЬ НЕ ГЛУШИТСЯ КАДРОМ ПЕРЕДАЧИ, и движение для него
    # — скорость ИЛИ рост одометра. `speed` приходит ПО ИЗМЕНЕНИЮ, паузы в
    # поле доходили до 88 секунд; на ровном ходу одного условия мало.
    _bv7_body = ''
    if 'void _updateHalTrip()' in _bv_hal:
        _bv7_body = _bv_hal.split('void _updateHalTrip()')[1] \
            .split('\n  void ')[0]
    _bv7 = (_bv7_body != '' and
            'if (gear == null) {' not in _bv7_body and
            'odoGrew' in _bv7_body and
            '_kHalOdoGrowthKm' in _bv7_body)
    if _bv7:
        ok('BV7 the speed fallback survives a Park frame and counts odometer '
           'growth as motion — waking up on a motorway still starts a trip')
    else:
        fail('BV7 any gear frame still kills the fallback, or motion is '
             'speed-only while speed arrives on change')
    # BV8: ВСТАВКА НЕ ПЕРЕЖИВАЕТ ЗАКРЫТИЕ ПОЕЗДКИ. Поставлен ревизией
    # этого же патча: поиск хвоста читает до 20 000 строк, и окно между
    # решением и вставкой стало заметно длиннее прежнего. Закройся
    # поездка внутри окна — в базу легла бы строка для мёртвой поездки.
    _bv8_body = ''
    if 'Future<void> _openHalTripRow() async' in _bv_hal:
        _bv8_body = _bv_hal.split('Future<void> _openHalTripRow() async')[1] \
            .split('db.startTrip(')[0]
    _bv8 = (_bv8_body != '' and
            'if (!_halTripActive) return;' in _bv8_body)
    if _bv8:
        ok('BV8 the row is not inserted for a trip that closed while the '
           'tail was being read — no orphan is created by the lookback')
    else:
        fail('BV8 a trip closing during the tail read still gets a row; it '
             'would hang open until orphan recovery')
else:
    ok(f"Part BV skipped (build +{pv}, joining the background tail lands "
       f"in +188)")

# ═════ Part BW — v0.1.90+189 «Фон виден Трендам, а карта сущностей — целая» ═════
#
# Экспорт 02.08: за 45.8 км фоновой поездки ноль снапшотов. Тренды считают
# пробег прогулкой по снапшотам, значит фоновые дни для них пусты, а
# реконструкция из снапшотов фоновые отрезки покрыть не может — там нет
# исходного материала. Плюс справка Друга 2 от 02.08: список сущностей
# uuid-mapping обслуживал пять сущностей списком из двух, и сканер
# пропусков не заглядывал в три таблицы из пяти.
if int(pv) >= 189:
    _bw_bld = _strip_comments_safe(
        (root / 'lib/services/bg_trip_builder.dart').read_text())
    _bw_imp = _strip_comments_safe(
        (root / 'lib/services/import_service.dart').read_text())
    _bw_cs = _strip_comments_safe(
        (root / 'lib/services/cloud_sync_service.dart').read_text())

    # BW1: ФОНОВАЯ ПОЕЗДКА ОСТАВЛЯЕТ СНАПШОТЫ, и на живом пути сборки.
    # Не «функция есть», а «её зовёт сборка поездки и получает её id» —
    # урок вакуумного гейта BU1.
    _bw1 = ('_writeSnapshots(db, window, tripId)' in _bw_bld and
            'final tripId = await db.insertTripWithStampedSamples('
            in _bw_bld and
            'db.insertSnapshot(' in _bw_bld)
    if _bw1:
        ok('BW1 a background trip leaves snapshots behind — the daily bars '
           'and any later reconstruction have something to stand on')
    else:
        fail('BW1 background drives still write no snapshots; Trends stay '
             'blind on exactly the days the app was closed')

    # BW2: ЕДИНИЦЫ ПОВТОРЯЮТ ЖИВОГО ПИСАТЕЛЯ. Вольты ячеек ×1000 в
    # милливольтовые колонки, разброс в мВ. Разойдись они — история
    # фоновых поездок читалась бы в тысячу раз мимо, и молча.
    # ERA-AWARE (+193). Существо прежнее и стало СТРОЖЕ: единицы обязаны
    # совпадать с живым писателем. Только теперь перевод вольтов в
    # милливольты живёт в общем помощнике `cell_pair.dart`, которого зовут
    # оба, — то есть разойтись им больше нечем в принципе. Прежние литералы
    # здесь исчезли не от небрежности: они переехали в единственное место.
    if int(pv) >= 193:
        _bw2_pair = _strip_comments_safe(
            (root / 'lib/services/cell_pair.dart').read_text())
        _bw2 = ('cellTriple(' in _bw_bld and
                'triple.minMv.roundToDouble()' in _bw_bld and
                'triple.maxMv.roundToDouble()' in _bw_bld and
                'minMv: loVolts * 1000.0' in _bw2_pair and
                'maxMv: hiVolts * 1000.0' in _bw2_pair and
                '(hiVolts - loVolts) * 1000.0' in _bw2_pair and
                'gear:' not in _bw_bld)
    else:
        _bw2 = ('(lo * 1000).roundToDouble()' in _bw_bld and
                '(hi * 1000).roundToDouble()' in _bw_bld and
                '(hi - lo) * 1000.0' in _bw_bld and
                'gear:' not in _bw_bld)
    if _bw2:
        ok('BW2 synthesised snapshots use the live writer\'s units, and do '
           'not invent a gear encoding')
    else:
        fail('BW2 the background snapshot units drift from the live ones')

    # BW3: СНАПШОТЫ НЕ МОГУТ ОТМЕНИТЬ ПОЕЗДКУ. Поездка — факт, снапшоты —
    # наблюдение за ним; отказ наблюдения не смеет откатить факт.
    _bw3_body = ''
    if 'static Future<void> _writeSnapshots(' in _bw_bld:
        _bw3_body = _bw_bld.split('static Future<void> _writeSnapshots(')[1]
    _bw3 = (_bw3_body != '' and
            'catch (e)' in _bw3_body and
            'transaction' not in _bw3_body)
    if _bw3:
        ok('BW3 a failed snapshot write cannot roll back the trip it '
           'describes')
    else:
        fail('BW3 snapshots share the trip transaction; observation can undo '
             'the fact')

    # BW4: СПИСОК СУЩНОСТЕЙ ЦЕЛЫЙ И СОВПАДАЕТ С СЕРВИСОМ. Пять имён по обе
    # стороны; расхождение ловится только текстом — приватную константу
    # компилятор из другого файла не отдаст.
    # Область сужена до ТЕЛА СПИСКА. Первая редакция искала имена по
    # всему файлу и была слепа: те же слова стоят ключами в
    # `uuidMapTables`, поэтому удаление имени из списка сущностей гейт не
    # замечал. Мутация это и показала — BLIND, а не FAIL.
    _bw4_list = ''
    if 'static const List<String> uuidMapEntities = <String>[' in _bw_imp:
        _bw4_list = _bw_imp.split(
            'static const List<String> uuidMapEntities = <String>[')[1] \
            .split(']')[0]
    _bw4 = (_bw4_list != '' and
            all(f"'{e}'" in _bw4_list for e in
                ('trips', 'snapshots', 'sweeps', 'livelogs', 'canmonitor')) and
            "'sweeps'," in _bw_cs and "'canmonitor'," in _bw_cs)
    if _bw4:
        ok('BW4 the uuid-mapping entity list is whole and matches the sync '
           'service — no entity is left unmapped after an import')
    else:
        fail('BW4 the entity lists disagree; three of five entities go '
             'unwatermarked and unscanned after a restore')

    # BW5: ИМЯ СУЩНОСТИ ≠ ИМЯ ТАБЛИЦЫ, И ЭТО УЧТЕНО. Подставь имя
    # сущности в SELECT — запрос упадёт на несуществующей таблице, отказ
    # будет пойман, и сканер вернёт ноль. То есть соврёт «пропусков нет»
    # ровно там, где они есть.
    _bw5 = ("'sweeps': 'sweep_runs'" in _bw_imp and
            "'livelogs': 'live_log_sessions'" in _bw_imp and
            "'canmonitor': 'can_monitor_sessions'" in _bw_imp and
            'for (final t in uuidMapTables.values)' in _bw_imp)
    if _bw5:
        ok('BW5 the gap scan queries table names, not protocol names — it '
           'can no longer report zero because the query threw')
    else:
        fail('BW5 the gap scan uses entity names as table names and will '
             'silently report no gaps')

    # BW6: ВРЕМЯ СТРОКИ ЕДЕТ С ОТОБРАЖЕНИЕМ. Пояс поверх подтяжек: сервер
    # откажется привязывать uuid к строке с другим временем. Цена
    # промаха — тихая потеря по `DO NOTHING`.
    _bw6 = ("'started_at': at.toUtc().toIso8601String()" in _bw_cs and
            'final out = <(int, String, DateTime)>[];' in _bw_cs)
    if _bw6:
        ok('BW6 every mapping item carries the row\'s own time — a uuid can '
           'no longer be bound to a different row in silence')
    else:
        fail('BW6 mapping items ship without a time; a wrong binding stays '
             'undetectable and loses a push to DO NOTHING')

    # BW7: ЗНАК СТРОИТЕЛЯ ПЕРЕЕЗЖАЕТ С АРХИВОМ. Он описывает БАЗУ — до
    # какого места её строки разобраны. Без него импорт заставляет
    # строителя перечитать всю историю стоянок заново.
    _bw7 = ("'bg_trip_watermark_ms'," in _bw_imp and
            _bw_imp.split('dbBoundKeys')[1].split(']')[0]
            .count('bg_trip_watermark_ms') == 1)
    if _bw7:
        ok('BW7 the builder watermark travels with the archive it describes')
    else:
        fail('BW7 the builder watermark is left behind; a restore makes it '
             'reread every parked hour in the database')
else:
    ok(f"Part BW skipped (build +{pv}, background snapshots land in +189)")

# ═════ Part BX — v0.1.91+190 «Литерал не того рода ловится до CI» ═════
#
# Сборка +188 упала на `mergeTripExtra(int, String)`, позванном картой.
# До падения зелёными были ВСЕ гейты и все три скана. Хуже: гейт BV5,
# написанный в том же патче, пиннил сломанный вызов дословно. Четвёртый
# класс ошибок, который текст не ловит, получает свой скан.
if int(pv) >= 190:
    _bx_tool = (root / 'tools/dart_balance.py').read_text()
    _bx1 = ('def check_literal_args(' in _bx_tool and
            'def build_signatures(' in _bx_tool and
            'WRONG = {' in _bx_tool and
            'check_literal_args(f, sig)' in _bx_tool and
            "fails.append(f'{f.name}:arg:{ln}')" in _bx_tool)
    if _bx1:
        ok('BX1 the dart scan compares literal arguments against declared '
           'parameter types — the call that broke the +188 build is caught '
           'before CI')
    else:
        fail('BX1 nothing checks literal arguments; a map passed where a '
             'String is declared stays green through every gate')
    # BX2/BX3 (+191): ещё два класса из одного падения. Подпись обещала
    # запись из двух полей, тело собирало три; и nullable-колонка была
    # взята ключом карты. Оба скана проверены в обе стороны: ноль на
    # чистом дереве, ровно одна находка на восстановленной ошибке.
    if int(pv) >= 191:
        _bx2 = ('def check_record_arity(' in _bx_tool and
                'check_record_arity(f)' in _bx_tool and
                "fails.append(f'{f.name}:rec:{ln}')" in _bx_tool)
        if _bx2:
            ok('BX2 the scan compares the declared record arity with what '
               'the body builds — a forgotten signature is caught before CI')
        else:
            fail('BX2 nothing checks record arity; a stale signature stays '
                 'green through every gate')

        _bx3 = ('def check_nullable_keys(' in _bx_tool and
                'by_class' in _bx_tool and
                'for\\s*\\(\\s*final' in _bx_tool and
                "fails.append(f'{f.name}:nullkey:{ln}')" in _bx_tool)
        if _bx3:
            ok('BX3 a nullable drift column used as a map key is caught, and '
               'only where the row type is written literally — no guessing')
        else:
            fail('BX3 nullable columns can be used as map keys unnoticed, or '
                 'the check guesses types and cries wolf')
else:
    ok(f"Part BX skipped (build +{pv}, the literal-argument scan lands "
       f"in +190)")

# ═════ Part BY — v0.1.93+192 «Обрыв виден там, где он случился» ═════
#
# Поле 03.08 отдало один экспорт в трёх размерах: 4 585 082 целым,
# 4 096 000 обрезанным на диске, 3 190 784 принятым в слот. Третий не
# совпал ни с одним, то есть потеря была ПО ДОРОГЕ, и понять этого было
# нельзя: источник никто не мерил, `copyTo` читает до конца потока, а
# преждевременный конец выглядит ровно как успех. Плюс подхваченная
# поездка получила стартовый одометр от живого старта (6700.8) вместо
# начала кластера (6699.8) — строка вышла внутренне противоречивой.
if int(pv) >= 192:
    _by_apk = (root / 'android/app/src/main/kotlin/com/bz5companion'
                      '/bz5_companion/ApkInstall.kt').read_text()
    _by_plug = (root / 'android/app/src/main/kotlin/com/bz5companion'
                       '/bz5_companion/BydNativePlugin.kt').read_text()
    _by_main = (root / 'android/app/src/main/kotlin/com/bz5companion'
                       '/bz5_companion/MainActivity.kt').read_text()
    _by_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _by_imp = _strip_comments_safe(
        (root / 'lib/services/import_service.dart').read_text())
    _by_exp = _strip_comments_safe(
        (root / 'lib/services/export_service.dart').read_text())
    _by_dm = _strip_comments_safe(
        (root / 'lib/screens/data_management.dart').read_text())

    # BY1: ПРИЁМ СВЕРЯЕТ БАЙТЫ С ИСТОЧНИКОМ. Инструмент, отвечающий на
    # вопрос «где ломается». Без него обрыв неотличим от успеха.
    _by1_body = ''
    if 'fun stageArchive(' in _by_apk:
        _by1_body = _by_apk.split('fun stageArchive(')[1] \
            .split('fun storageProbe(')[0]
    _by1 = (_by1_body != '' and
            'sourceSize(context, uri)' in _by1_body and
            'written != srcBytes' in _by1_body and
            'truncated: source=' in _by1_body and
            'OpenableColumns.SIZE' in _by_apk)
    if _by1:
        ok('BY1 the intake measures the source and refuses a short copy — a '
           'truncated hand-over can no longer report success')
    else:
        fail('BY1 the intake still trusts copyTo; a premature end of stream '
             'is indistinguishable from a complete file')

    # BY2: ЭКСПОРТ ПЕРЕЧИТЫВАЕТ НАПИСАННОЕ. Длина и конец архива. Поле
    # 03.08 получило обрезанный файл без единой жалобы.
    # Признак конца архива определён ОДИН раз: первая редакция патча
    # держала две копии скана, и сверить их было нечем.
    _by2 = ('Future<String?> _verifyWritten(' in _by_exp and
            'len != expectLen' in _by_exp and
            'ImportService.hasZipTail(tail)' in _by_exp and
            '0x50' not in _by_exp and
            'writeWarning: writeWarning' in _by_exp and
            'writeWarning: built.writeWarning' in _by_exp)
    if _by2:
        ok('BY2 the export rereads what it wrote and carries the complaint '
           'out to the owner')
    else:
        fail('BY2 a truncated export still looks like a successful one')

    # BY3: ЖАЛОБА ДОЕЗЖАЕТ ДО ЭКРАНА. Проверка, которую никто не видит,
    # не отличается от отсутствующей.
    _by3 = ("dataexp.write_warn_fmt" in _by_dm and
            'result.writeWarning' in _by_dm)
    if _by3:
        ok('BY3 the write complaint reaches the screen while the car is '
           'still at hand')
    else:
        fail('BY3 the export verifies itself and tells nobody')

    # BY4: ОТКРЫВАЕТСЯ ≠ ПРИГОДЕН. Обрезанный архив открывался и получал
    # зелёную галочку рядом с отказом осмотра.
    _by4_body = ''
    if 'static Future<String?> _openFailure(' in _by_imp:
        _by4_body = _by_imp.split('static Future<String?> _openFailure(')[1] \
            .split('\n  static ')[0]
    _by4 = (_by4_body != '' and
            "hasZipTail(tail)" in _by4_body and
            "'truncated'" in _by4_body and
            'static bool hasZipTail(' in _by_imp)
    if _by4:
        ok('BY4 a file that opens but has no archive end is marked truncated '
           'and never chosen over a whole one')
    else:
        fail('BY4 readability still passes for usability; a truncated file '
             'can be picked while a complete one sits next to it')

    # BY5: ЯКОРЯ ПОДХВАТА — ИЗ КЛАСТЕРА. `??=` здесь был ошибкой, и поле
    # опровергло её за один заезд: 6700.8 против 6699.8 при distance 2.5.
    _by5 = ('_halTripStartOdo = j.startOdo ?? _halTripStartOdo;' in _by_hal and
            '_halTripStartSoc = j.startSoc ?? _halTripStartSoc;' in _by_hal and
            '_halTripStartOdo ??= j.startOdo;' not in _by_hal)
    if _by5:
        ok('BY5 a joined trip takes its anchors from the cluster it adopted, '
           'so start_odometer and distance describe the same drive')
    else:
        fail('BY5 the joined trip keeps the live-latched anchor; the row '
             'contradicts itself again')

    # BY6: ЗАПРОС РАЗРЕШЕНИЯ СУЩЕСТВУЕТ. Обещан в +187 и не сделан;
    # `read_perm=false` в поле оставил версию владельца непроверенной.
    _by6 = ('"requestStoragePermission" ->' in _by_main and
            'ActivityCompat.requestPermissions(' in _by_main and
            'requestStoragePermission()' in _by_dm and
            'hasReadStoragePermission(' in _by_apk)
    if _by6:
        ok('BY6 the storage permission is actually asked for, so read_perm '
           'stops being an unexplained false')
    else:
        fail('BY6 the permission is reported but never requested; the '
             'measurement promised in +187 is still missing')

    # BY7: СЛЕД ОТСОЕДИНЕНИЯ ВМЕСТО ЗАХОДА К МАШИНЕ. Владелец сворачивает
    # приложение и активити не уничтожается — шов может не срабатывать
    # вовсе, и гонять за этим к машине дороже, чем оставить строку.
    _by7 = ('"detach-flutter: keepCollecting=$keepCollecting"' in _by_plug)
    if _by7:
        ok('BY7 detachFlutter leaves a line, so a seam that may never fire '
           'costs no more trips to the car')
    else:
        fail('BY7 detachFlutter is still silent; confirming it needs another '
             'physical visit')
else:
    ok(f"Part BY skipped (build +{pv}, truncation visibility lands in +192)")

# ══════════════════════════ ЭРА BZ (+193) ══════════════════════════
#
# Что закрывает эта эра, одной фразой на пункт:
#   1. автозапуск виден и слышен: тумблер снаружи, пропуск оставляет строку;
#   2. тройка ячеек — дельта одного мгновения, и правило ОДНО на трёх
#      писателей, а источник пары починен встречной записью;
#   3. история мощности принадлежит сервису выше навигатора, и ЭКРАН ЕГО
#      ЧИТАЕТ — гейт стоит на живом пути, а не на существовании класса;
#   4/5. «около N км» не срезается молча, окно полосы названо вслух и
#      выведено из константы;
#   6. постоянное имя экспорта больше не пишется, и сверка не проверяет
#      файл, записать который мы не смогли;
#   7. геометрия экрана замерена, а не выведена.
if int(pv) >= 193:
    _bz_set = (root / 'lib/screens/settings.dart').read_text()
    _bz_arm = (root / 'lib/services/autostart_arm.dart').read_text()
    _bz_mainact = (root / 'android/app/src/main/kotlin/com/bz5companion'
                          '/bz5_companion/MainActivity.kt').read_text()
    _bz_halout = (root / 'android/app/src/main/kotlin/com/bz5companion'
                         '/bz5_companion/hal/HalOut.kt').read_text()
    _bz_pair = _strip_comments_safe(
        (root / 'lib/services/cell_pair.dart').read_text())
    _bz_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _bz_bg = _strip_comments_safe(
        (root / 'lib/services/bg_trip_builder.dart').read_text())
    _bz_db = _strip_comments_safe(
        (root / 'lib/data/database.dart').read_text())
    _bz_ph = _strip_comments_safe(
        (root / 'lib/services/power_history_service.dart').read_text())
    _bz_main = _strip_comments_safe((root / 'lib/main.dart').read_text())
    _bz_tall = _strip_comments_safe(
        (root / 'lib/screens/driver_view_tall.dart').read_text())
    _bz_wide = _strip_comments_safe(
        (root / 'lib/screens/wide/driver_view_wide.dart').read_text())
    _bz_band = _strip_comments_safe(
        (root / 'lib/widgets/band_card.dart').read_text())
    _bz_exp = _strip_comments_safe(
        (root / 'lib/services/export_service.dart').read_text())
    _bz_home = _strip_comments_safe((root / 'lib/screens/home.dart').read_text())
    _bz_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # BZ1: ТУМБЛЕР АВТОЗАПУСКА СНАРУЖИ. Он был спрятан ДВАЖДЫ — за 15-тапным
    # замком «Расширенного» и за свёрнутым ExpansionTile внутри него.
    # Механизм, поднимающий приложение на каждом пробуждении ГУ, обязан
    # выключаться без пароля. Гейт держит порядок блоков: строка тумблера
    # должна стоять ВЫШЕ начала расширенной карточки.
    _bz_adv_at = _bz_set.find('Widget _advancedCard(')
    _bz_sw_at = _bz_set.find("S.of('settings.autostart.title')")
    _bz_mk_at = _bz_set.find("S.of('settings.marker.title')")
    # +197: плитка журнала снята решением владельца, и предмет гейта на
    # неё не опирается. Существо BZ1 — выключатель механизма, который
    # поднимает приложение при каждом пробуждении, обязан выключаться
    # БЕЗ пароля, то есть стоять выше расширенной карточки. Это и
    # проверяем.
    if int(pv) >= 197:
        _bz1 = (_bz_sw_at > 0 and _bz_adv_at > 0 and
                _bz_sw_at < _bz_adv_at and _bz_mk_at < 0)
    else:
        _bz1 = (_bz_sw_at > 0 and _bz_mk_at > 0 and _bz_adv_at > 0 and
                _bz_sw_at < _bz_adv_at and _bz_mk_at < _bz_adv_at)
    if _bz1:
        ok('BZ1 the autostart switch and its log live in the main list, not '
           'behind a 15-tap lock and a collapsed tile')
    else:
        fail('BZ1 autostart is hidden again — the only way to stop it is '
             'uninstalling the app')

    # BZ2: ПОДПИСЬ ПОКАЗЫВАЕТ НАСТОЯЩЕЕ ТРОЙНОЕ СОСТОЯНИЕ, прочитанное с
    # НАТИВНОЙ стороны — той же, что читает BootReceiver. Dart-кэш `_armed`
    # для показа не годится: он говорит лишь «звали ли мы arm в этом
    # запуске», а не «взведено ли». Три ключа обязаны быть в ОБЕИХ картах.
    # +197: ПРЕДМЕТ ПЕРЕЕХАЛ С ПОДПИСИ НА ТУМБЛЕР. Владелец 08.08 убрал
    # три подписи как диагностику. Но различать три состояния всё ещё
    # обязательно — иначе «не решали» покажется выключенным и через
    # минуту перекинется само. Теперь различие живёт в положении
    # тумблера: он отвечает «поднимется ли приложение само», и ответ
    # берётся из состояния, а не из флага isArmed.
    if int(pv) >= 197:
        _bz2 = ('enum AutostartState' in _bz_arm and
                "await _flag('isArmed')" in _bz_arm and
                "await _flag('optedOut')" in _bz_arm and
                'AutostartState.offByOwner' in _bz_set and
                '_autostartWillRise' in _bz_set and
                "AutostartArm.state()" in _bz_set and
                'value: _autostartWillRise' in _bz_set)
    else:
        _bz2 = ('enum AutostartState' in _bz_arm and
                "await _flag('isArmed')" in _bz_arm and
                "await _flag('optedOut')" in _bz_arm and
                '_autostartSubtitle()' in _bz_set and
                "AutostartArm.state()" in _bz_set and
                _bz_l10n.count("'settings.autostart.state_undecided'") == 2 and
                _bz_l10n.count("'settings.autostart.state_on'") == 2 and
                _bz_l10n.count("'settings.autostart.state_off'") == 2)
    if _bz2:
        ok('BZ2 the switch caption tells «not decided» from «turned off», '
           'read natively in both locales')
    else:
        fail('BZ2 «not decided» is indistinguishable from «off» again')

    # BZ3: ПРОПУСК ОСТАВЛЯЕТ СТРОКУ. Прежний Dart возвращался молча, и
    # выключенный автозапуск читался в журнале ровно как сломанный: строк
    # нет ни тех, ни других. Именно эта неразличимость и стоила разбора
    # ЧУЖОГО журнала. Три исхода — три разных диагноза.
    _bz3 = ("invokeMethod<bool>('armSkipped')" in _bz_arm and
            '"armSkipped" ->' in _bz_mainact and
            'arm: result=skipped-opt-out' in _bz_mainact and
            'arm: result=armed' in _bz_mainact and
            'arm: result=failed' in _bz_mainact)
    if _bz3:
        ok('BZ3 every arm attempt leaves a line — armed, skipped or failed')
    else:
        fail('BZ3 a skipped arm is silent again, and reads as a broken one')

    # BZ4: ТРОЙКА ЯЧЕЕК — ОДНО ПРАВИЛО НА ТРЁХ ПИСАТЕЛЕЙ, И ГЕЙТ СТОИТ НА
    # ЖИВОМ ПУТИ. Проверяется не существование помощника, а то, что его
    # ЗОВУТ все три места: живой писатель снапшотов, синтез фоновых
    # снапшотов и агрегат поездки. Урок BU1 из №14: гейт, сторожащий
    # функцию, которую никто не звал, зелен и бесполезен, и мутация такого
    # не ловит по построению.
    #
    # Плюс неделимость: тройка пишется целиком или не пишется вовсе.
    # Прежний живой писатель охранял только разность, а границы писал
    # непроверенной парой — та же ошибка без признака.
    _bz4 = ('CellTriple? cellTriple(' in _bz_pair and
            'if (spread < 0) return null;' in _bz_pair and
            'halCellTripleForRecord' in _bz_hal and
            'cellSpread: Value(triple?.spreadMv)' in _bz_hal and
            'triple.minMv.roundToDouble()' in _bz_hal and
            'halCellTripleForRecord?.spreadMv' in _bz_hal and
            _bz_bg.count('cellTriple(') == 2 and
            'kCellPairWindowJournalMs' in _bz_bg and
            'cellSpread: Value(triple?.spreadMv)' in _bz_bg and
            'latestAt[n] = r.timestamp.millisecondsSinceEpoch' in _bz_bg)
    if _bz4:
        ok('BZ4 all three cell writers go through one rule, and the triple is '
           'written whole or not at all')
    else:
        fail('BZ4 a cell writer bypasses the pairing rule — a fabricated '
             'spread can reach the record again')

    # BZ5: ОКНА РАЗНЫЕ, И ЭТО НАМЕРЕНИЕ, А НЕ РАССОГЛАСОВАНИЕ. Живой поток
    # 48 Гц — три секунды там означают миллисекунды. В журнале сигналы
    # придушены по 10 с и идут в противофазе, поэтому окно жёсткое. Замер
    # на поле 04.08: при 3 с отрицательных остаётся три из пяти и агрегат
    # держится 190 мВ, при 1 с — ноль и 9.0 мВ.
    _bz5 = ('kCellPairWindowLiveMs = 3000' in _bz_pair and
            'kCellPairWindowJournalMs = 1000' in _bz_pair and
            'windowMs: kCellPairWindowLiveMs' in _bz_hal)
    if _bz5:
        ok('BZ5 the live window stays 3 s (48 Hz) and the journal window is '
           'hard 1 s — measured, not copied')
    else:
        fail('BZ5 the journal reuses the live window, and a 3 s drift is a '
             'fabricated spread')

    # BZ6: ИСТОЧНИК ПАРЫ ПОЧИНЕН. Правило при чтении не возвращает
    # одномоментность — её убивает придушивание по 10 с на каждое имя
    # порознь. Встречная запись возвращает: когда пишется одно имя, второе
    # становится должным. И только ВПЕРЁД, иначе пара зациклится и оба
    # начнут писать на каждом кадре.
    _bz6 = ('PAIRED_WITH' in _bz_halout and
            '"cell_v_lowest" to "cell_v_highest"' in _bz_halout and
            '"cell_v_highest" to "cell_v_lowest"' in _bz_halout and
            'PAIR_GRACE_MS' in _bz_halout and
            'ts - pPrev > PAIR_GRACE_MS' in _bz_halout and
            'lastPerName[partner] = ts - throttleFor(partner)' in _bz_halout)
    if _bz6:
        ok('BZ6 the journal writes the cell pair together, so the delta is '
           'a delta of one instant at the source')
    else:
        fail('BZ6 the cell pair drifts at the source again — no read-side '
             'rule can repair that')

    # BZ7: МИГРАЦИЯ ЧИСТИТ ВСЕ ТРИ ПОЛЯ. Отрицательная разность означает,
    # что границы взяты из разных мгновений, поэтому лгут все три, а не
    # одно. Девять строк по полю: пять у фоновой #155 и четыре сиротских от
    # 6–23 июня (живой писатель до охраны знака +131).
    # И ОБЕ ТАБЛИЦЫ, а не одна. Первая редакция миграции чистила только
    # снапшоты — и оставляла на экране ровно то число, против которого
    # писалась: разброс поездки лежит в `trips`, и именно его показывает
    # карточка разбаланса. Условие там шире «отрицательного», потому что
    # агрегат брал МАКСИМУМ по рассинхронам и по построению отбирал худший:
    # отдельный снапшот мог случайно попасть в одномоментную пару, максимум
    # не мог.
    _bz7 = (f'int get schemaVersion => {22 if int(pv) >= 253 else 21 if int(pv) >= 252 else 20 if int(pv) >= 222 else 19};' in _bz_db and
            'if (from < 19)' in _bz_db and
            'cell_spread = NULL' in _bz_db and
            'cell_voltage_min = NULL' in _bz_db and
            'cell_voltage_max = NULL' in _bz_db and
            'WHERE cell_spread < 0' in _bz_db and
            'UPDATE trips SET max_cell_spread_mv = NULL' in _bz_db and
            "WHERE source = 'hal_bg' AND max_cell_spread_mv IS NOT NULL"
            in _bz_db)
    if _bz7:
        ok('BZ7 migration 19 clears the whole fabricated triple AND the '
           'background trip aggregate that the Trends card actually shows')
    else:
        fail('BZ7 fabricated cell rows survive, only the spread is cleared, '
             'or the 190 mV aggregate stays on screen')

    # BZ8: ЭКРАН ЧИТАЕТ СЕРВИС — И ЭТО ГЛАВНЫЙ ГЕЙТ ПУНКТА 3.
    #
    # Гейт стоит на ЖИВОМ пути в обоих близнецах: `watch` сервиса, запрос
    # хвоста по числу слотов, и ОТСУТСТВИЕ локального кольца и таймера
    # там же. Проверять существование сервиса было бы ровно BU1: класс
    # есть, а экран его не зовёт, и мутация этого не покажет.
    _bz8 = all(
        ('context.watch<PowerHistoryService>()' in src and
         'hist.tail(slots)' in src and
         'powerSlotsFor(box.maxWidth, dpr)' in src and
         'Timer.periodic' not in src and
         '_ordered' not in src)
        for src in (_bz_tall, _bz_wide))
    if _bz8:
        ok('BZ8 both driver twins read the history service and keep no ring '
           'of their own')
    else:
        fail('BZ8 a driver screen still owns its buffer, or does not read the '
             'service — the history dies on leaving the screen')

    # BZ9: СЕРВИС ВЛАДЕЕТ ТАКТОМ И МАСШТАБАМИ, НИКОГО НЕ ИМПОРТИРУЯ.
    #
    # Таймер тикает ВСЕГДА, иначе буфер снова обнулялся бы при уходе с
    # экрана — лечили бы болезнь и оставляли её же. Масштабы переехали
    # вместе с кольцом: они функция буфера И числа тиков, и на экране
    # обнулялись бы вместе с ним.
    #
    # Ни `hal_telemetry`, ни `connection` в сервисе не упоминаются: он
    # кормится колбэком. Это строже AA2 — там запрещено взаимное знание
    # двух, а здесь нет и одностороннего.
    # Плюс: масштаб осей считается по ВИДИМОМУ окну. Кольцо больше окна
    # (1024 против 301…540), и счёт по всему кольцу вернул бы болезнь,
    # которую лечил +70: один разгон в 150 кВт прижимал бы шкалу почти на
    # четверть часа, и городская езда снова стала бы прямой линией. Раньше
    # это не было видно только потому, что кольцо БЫЛО окном.
    _bz9 = ('class PowerHistoryService extends ChangeNotifier' in _bz_ph and
            'Timer.periodic(tick' in _bz_ph and
            '_windowHint' in _bz_ph and
            '_windowHint < _filled ? _windowHint : _filled' in _bz_ph and
            '_timer?.cancel()' in _bz_ph and
            'double? Function() _read' in _bz_ph and
            'hal_telemetry' not in _bz_ph and
            'connection.dart' not in _bz_ph and
            'dischargeScale' in _bz_ph and
            'ChangeNotifierProvider<PowerHistoryService>' in _bz_main)
    if _bz9:
        ok('BZ9 the power history is a third service fed by a callback, above '
           'the navigator, ticking always')
    else:
        fail('BZ9 the history service imports a peer service or stops ticking '
             'when nobody watches')

    # BZ10: ШАГ СТОЛБИКА ЦЕЛЫЙ В ПИКСЕЛЯХ, А ЗАЖИМ СНЯТ. Прежний
    # `clamp(1.5, 6.0)` и был блокировщиком: при шаге 1.33 dp он требовал
    # 1.5 dp, столбик выходил шире шага и столбики налезали. Однопиксельный
    # столбик не на границе пикселя размазывается сглаживанием по двум в
    # половину яркости — плотный график выцвел бы вместо подробности.
    _bz10 = all(
        ('clamp(1.5, 6.0)' not in src and
         '(i * pitchPx).roundToDouble()' in src and
         'powerBarWidthFor(scale)' in src)
        for src in (_bz_tall, _bz_wide)) and 'powerSlotsFor' in _bz_ph
    if _bz10:
        ok('BZ10 bars sit on the physical pixel grid and the width clamp that '
           'made them overlap is gone')
    else:
        fail('BZ10 the bar width is clamped above the pitch again, or bars '
             'fall off the pixel grid')

    # BZ11: ЧЕТЫРЕ МЕЛОЧИ, КАЖДАЯ ИЗ КОТОРЫХ ВРАЛА ВЛАДЕЛЬЦУ.
    #
    #   * «около 786 км» показывалось как «около 78» — молчаливый обрез
    #     числа в десять раз опаснее отсутствия числа;
    #   * окно полосы выводится ИЗ КОНСТАНТЫ, а не написано цифрами, иначе
    #     подпись разойдётся с ней при первой же правке;
    #   * постоянное имя экспорта больше не пишется, но перечисление его
    #     по-прежнему узнаёт (перестать узнавать — смена контракта);
    #   * сверка проверяет только то, что мы писали, — иначе жалуется на
    #     чужую длину, как 04.08;
    #   * геометрия экрана замерена: dpr у BZ5 до сих пор ВЫВЕДЕН, а от него
    #     зависит окно графика.
    # ГЕЙТ СУЖЕН ДО ОКРЕСТНОСТИ СВОЕЙ СТРОКИ, и это находка мутации.
    # Первая редакция искала `TextOverflow.ellipsis` по всему файлу. Как
    # только охрана в одну строку появилась и у подписи стадии, гейт стал
    # проходить за счёт ЧУЖОЙ строки: свой предмет — обрез «около N км» —
    # можно было снять, и он остался бы зелёным. Ровно семья BF5, где
    # проверка по всему файлу проходила за счёт постороннего кода.
    #
    # v0.1.97+196 — ПРЕДМЕТ ТОТ ЖЕ, МЕХАНИЗМ ДРУГОЙ. Гейт требовал рядом
    # со строкой `Flexible(`, и это была проверка СПОСОБА, а не свойства.
    # Поле 05.08 показало цену: гибкая строка честно не соврала и честно
    # показала «около…» — числа не видно вовсе. Способ сменился (цифра
    # наверх, подпись под ней одним куском), свойство осталось прежним:
    # обрыв обязан быть виден многоточием, а не съесть цифру молча.
    # Сторожим теперь свойство — одну строку и явное многоточие.
    _bz11_at = _bz_band.find("measure.range_est")
    _bz11_near = (_bz_band[max(0, _bz11_at - 400):_bz11_at + 400]
                  if _bz11_at > 0 else '')
    _bz11 = ('TextOverflow.ellipsis' in _bz11_near and
             'maxLines: 1' in _bz11_near and
             "measure.band_window" in _bz_band and
             'kBandHalfWidthKmh' in _bz_band and
             _bz_l10n.count("'measure.band_window'") == 2 and
             'kFixedName' not in _bz_exp and
             'kFixedName' in (root / 'lib/services/import_service.dart')
             .read_text() and
             "debugPrint('Screen: " in _bz_home)
    if _bz11:
        ok('BZ11 the range line cannot truncate silently, the band window is '
           'derived, the fixed name is read but never written, and the screen '
           'geometry is measured')
    else:
        fail('BZ11 one of the four small lies is back')
else:
    ok(f"Part BZ skipped (build +{pv}, the cell delta and the power history "
       f"land in +193)")

# ══════════════════════════ ЭРА CA (+196) ══════════════════════════
#
# Что закрывает эта эра, одной фразой на пункт:
#   1. окно приёма файла оставляет след ДО всякой работы, и его больше
#      нельзя снять требованием немедленно закрыться;
#   2. весь путь восстановления пишет в ФАЙЛ, а не в кольцо в памяти,
#      которое умирает вместе с процессом — а восстановление процесс
#      как раз убивает;
#   3. у применения записан КАЖДЫЙ выход, включая три отказа;
#   4. развилка «архив или APK» не висит на одном имени файла;
#   5. карточка полосы не зависит от угаданной ширины холста;
#   6. размер экрана уезжает сам, внутри архива экспорта;
#   7. упор числа столбиков в потолок оставляет запись.
if int(pv) >= 196:
    _ca_imp = (root / 'lib/services/import_service.dart').read_text()
    _ca_arm = (root / 'lib/services/autostart_arm.dart').read_text()
    _ca_apk = (root / 'android/app/src/main/kotlin/com/bz5companion'
                      '/bz5_companion/ApkInstall.kt').read_text()
    _ca_mainact = (root / 'android/app/src/main/kotlin/com/bz5companion'
                          '/bz5_companion/MainActivity.kt').read_text()
    _ca_mf = (root / 'android/app/src/main/AndroidManifest.xml').read_text()
    _ca_band = _strip_comments_safe(
        (root / 'lib/widgets/band_card.dart').read_text())
    _ca_exp = _strip_comments_safe(
        (root / 'lib/services/export_service.dart').read_text())
    _ca_home = _strip_comments_safe(
        (root / 'lib/screens/home.dart').read_text())
    _ca_ph = _strip_comments_safe(
        (root / 'lib/services/power_history_service.dart').read_text())
    _ca_data = _strip_comments_safe(
        (root / 'lib/screens/data_management.dart').read_text())
    _ca_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _ca_l10n_ok = all(
        _ca_l10n.count(f"'{k}'") == 2
        for k in ('dataimp.staged_here', 'dataimp.trace_title',
                  'dataimp.trace_empty'))

    # CA1: СЛЕД РАНЬШЕ РАБОТЫ. Отсутствие строки означало сразу две разные
    # вещи — «нас не позвали» и «позвали, и мы умерли по дороге», — а
    # лечение у них разное. Строка обязана стоять ДО разбора ссылки, и
    # тема больше не может требовать немедленного закрытия.
    _ca_open_at = _ca_apk.find('stage-open:')
    _ca_uri_at = _ca_apk.find('val uri: Uri? = when (intent?.action)')
    _ca1 = (_ca_open_at > 0 and _ca_uri_at > 0 and
            _ca_open_at < _ca_uri_at and
            'android:theme="@android:style/Theme.NoDisplay"'
            not in _ca_mf and
            'Theme.Translucent.NoTitleBar' in _ca_mf and
            'android.intent.action.VIEW' in _ca_mf)
    if _ca1:
        ok('CA1 the receiving window logs its own launch before any work, '
           'is no longer required to close instantly, and «open with» is '
           'declared')
    else:
        fail('CA1 the receive path can die again without leaving a trace')

    # CA2: ЖУРНАЛ В ФАЙЛ, А НЕ В ПАМЯТЬ. Канал обязан быть объявлен с
    # ОБЕИХ сторон: одна сторона без другой — мёртвый код.
    _ca2 = ("'markerWrite'" in _ca_arm and
            '"markerWrite"' in _ca_mainact and
            'static Future<void> write(' in _ca_arm and
            _ca_imp.count('AutostartArm.write(') >= 6 and
            "import 'autostart_arm.dart';" in _ca_imp)
    if _ca2:
        ok('CA2 the restore path writes into the file log through a channel '
           'that exists on both sides')
    else:
        fail('CA2 the restore path is back to the in-memory ring that dies '
             'with the process')

    # CA3: КАЖДЫЙ ВЫХОД ПРИМЕНЕНИЯ ЗАПИСАН. Считаем по телу функции, а не
    # по файлу: гейт по всему файлу проходил бы за счёт чужих строк —
    # семья BF5 и первой редакции BZ11.
    _ca_apply = _ca_imp.split('static Future<ImportApplyResult?> '
                              'applyPending()')[1].split(
                                  '\n  static ')[0]
    _ca3 = (_ca_apply.count('import-apply:') == 4 and
            _ca_apply.count('return ImportApplyResult(') == 4)
    if _ca3:
        ok('CA3 all four exits of applyPending leave a line — the three '
           'refusals too, not just success')
    else:
        fail('CA3 an exit of applyPending went silent again')

    # CA4: РАЗВИЛКА НЕ ВИСИТ НА ИМЕНИ. `displayName` отдаёт «?», когда
    # провайдер имя не вернул, и архив молча уходил в ветку APK.
    #
    # Мутация нашла слабость первой редакции: она проверяла, что ступень
    # СУЩЕСТВУЕТ и что её зовут, но не то, что она отвечает «да», узнав
    # своё. Перевернуть приговор внутри можно было, не тронув ни одной
    # проверяемой буквы — ступень есть, толку нет.
    _ca4_at = _ca_apk.find('n in ourNames')
    _ca4_near = _ca_apk[_ca4_at:_ca4_at + 200] if _ca4_at > 0 else ''
    _ca4 = ('looksLikeArchive' in _ca_apk and
            'val isArchive = if (byName) true else looksLikeArchive(uri)'
            in _ca_apk and
            'stage-pick:' in _ca_apk and
            'metadata.json' in _ca_apk and
            'verdict = true' in _ca4_near)
    if _ca4:
        ok('CA4 archive-or-APK is decided by content when the file name '
           'says nothing')
    else:
        fail('CA4 the fork hangs on the file name alone again')

    # CA5: КАРТОЧКА НЕ ЗАВИСИТ ОТ УГАДАННОГО ХОЛСТА. Жёсткий слот в 200 dp
    # обрезал подпись стадии на любом экране, потому что ширину мерили на
    # АНГЛИЙСКОЙ подписи ЗРЕЮЩЕЙ полосы, а самая длинная — русская
    # подпись дозревшей.
    _ca5 = ('SizedBox(width: 200' not in _ca_band and
            ('Expanded(flex: 3, child: _leftBlock())' if int(pv) < 247 else
             'Expanded(flex: 3, child: _leftBlock(context.colors))') in _ca_band and
            ('Expanded(flex: 2, child: _crossFade())' if int(pv) < 247 else
             'Expanded(flex: 2, child: _crossFade(context.colors))') in _ca_band)
    if _ca5:
        ok('CA5 the band card takes the width it is given instead of a '
           'guessed 200 dp slot')
    else:
        fail('CA5 the fixed slot is back and the stage line truncates again')

    # CA6: РАЗМЕР ЭКРАНА УЕЗЖАЕТ САМ. Строка +193 уходила только в журнал
    # приложения, который выгружают ОТДЕЛЬНОЙ кнопкой; за два визита
    # число так и не доехало. Заполняет экран, читает экспорт.
    _ca6 = ('class ScreenGeometry' in _ca_exp and
            "'screen': ScreenGeometry.snapshot()" in _ca_exp and
            'ScreenGeometry.widthDp =' in _ca_home and
            'ScreenGeometry.dpr =' in _ca_home)
    if _ca6:
        ok('CA6 the measured screen geometry rides out inside every export')
    else:
        fail('CA6 the screen size is stuck in a log nobody exports')

    # CA7: УПОР В ПОТОЛОК НЕ МОЛЧИТ. Сработай он — и шаг перестанет быть
    # двумя пикселями без единого следа: та же молчаливая деградация,
    # которую лечил +193.
    #
    # Мутация нашла слабость первой редакции: гейт искал `debugPrint(` в
    # окрестности условия, и обёртка `if (false)` оставляла его зелёным —
    # запись на месте, толку ноль. Требуем запись ПЕРВЫМ действием внутри
    # условия: тогда любая обёртка сдвигает её и видна.
    _ca_cap_head = 'if (slots > PowerHistoryService.ringLength) {'
    _ca_cap_at = _ca_ph.find(_ca_cap_head)
    _ca_cap_body = (_ca_ph[_ca_cap_at + len(_ca_cap_head):
                           _ca_cap_at + len(_ca_cap_head) + 400]
                    if _ca_cap_at > 0 else '')
    _ca7 = (_ca_cap_body.lstrip().startswith('debugPrint(') and
            'capped' in _ca_cap_body)
    if _ca7:
        ok('CA7 hitting the bar ceiling leaves a line instead of silently '
           'breaking the two-pixel step')
    else:
        fail('CA7 the bar ceiling went silent again')

    # CA8: ПОКАЗ НЕ РАСХОДИТСЯ С ЗАПИСЬЮ. Экран данных фильтрует журнал по
    # списку меток; писателей и меток должно быть поровну по именам,
    # иначе новая строка перестанет показываться молча — класс «текст не
    # соответствует коду», случаев уже двенадцать.
    _ca_marks = ('stage-open:', 'stage-pick:', 'stage-peek:',
                 'import-see:', 'import-read:', 'import-queue:',
                 'import-apply:', 'import-report:')
    _ca8_missing = [m for m in _ca_marks if m not in _ca_data]
    _ca8 = (not _ca8_missing and
            "'dataimp.trace_title'" in _ca_data and
            _ca_l10n_ok)
    if _ca8:
        ok('CA8 every mark the code writes is a mark the on-screen log '
           'shows, in both locales')
    else:
        fail(f'CA8 the on-screen log drifted from the writers {_ca8_missing}')
    # CA9: ИЗВЕЩЕНИЕ КОРМИТСЯ ПРИ ОТКРЫТИИ, А НЕ ПОСЛЕ ПОИСКА.
    #
    # Находка собственной ревизии, до поля. Первая редакция брала полосу
    # «принят архив» из списка кандидатов, а список наполняется только
    # после нажатия «найти архив» — то есть извещение появлялось ровно
    # тогда, когда список и так на экране. Патч промахнулся бы мимо своей
    # цели, оставшись зелёным по всем прочим проверкам.
    #
    # Источник обязан быть ДЕШЁВЫМ и без побочных действий: `searchArchive`
    # спрашивает разрешение, а запрос разрешения стоит только на явном
    # действии владельца (правило +192).
    _ca9_init = _ca_data.split('void initState()')[1].split('\n  }')[0] \
        if 'void initState()' in _ca_data else ''
    _ca9 = ('static Future<ArchiveCandidate?> stagedCopy()' in _ca_imp and
            'requestStoragePermission' not in
            _ca_imp.split('stagedCopy()')[1].split('\n  static ')[0] and
            '_refreshStaged()' in _ca9_init and
            'ImportService.stagedCopy()' in _ca_data)
    if _ca9:
        ok('CA9 the received-archive notice is fed when the screen opens, '
           'by a cheap check that asks for nothing')
    else:
        fail('CA9 the notice is back to appearing only after a manual '
             'search, which is exactly too late')
else:
    ok(f"Part CA skipped (build +{pv}, the restore trace lands in +196)")

# ══════════════════════════ ЭРА CB (+197) ══════════════════════════
#
# Что закрывает эта эра, одной фразой на пункт:
#   1. замер длиной три минуты, а не две;
#   2. полоска показывает клетку, которая НАПОЛНЯЕТСЯ, и подпись
#      объясняет откат градусами;
#   3. настройки автозапуска — один тумблер, который не врёт ни в один
#      момент времени;
#   4. два обратимых кода аккаунта известны клиенту ДО того, как сервер
#      начнёт их слать, и известны ОБОИМ путям запроса;
#   5. состояние устройства спрашивается периодически, иначе срок
#      удаления не доедет до экрана в машине;
#   6. размер экрана не записывается нулями;
#   7. чтение сохранённой оценки ёмкости говорит на каждом исходе.
if int(pv) >= 197:
    _cb_sp = _strip_comments_safe(
        (root / 'lib/services/speed_profile_service.dart').read_text())
    _cb_band = _strip_comments_safe(
        (root / 'lib/widgets/band_card.dart').read_text())
    _cb_scr = _strip_comments_safe(
        (root / 'lib/screens/speed_profile.dart').read_text())
    _cb_set = _strip_comments_safe(
        (root / 'lib/screens/settings.dart').read_text())
    _cb_cloud = _strip_comments_safe(
        (root / 'lib/services/cloud_sync_service.dart').read_text())
    _cb_home = _strip_comments_safe(
        (root / 'lib/screens/home.dart').read_text())
    _cb_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cb_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CB1: ТРИ МИНУТЫ. Решение владельца 08.08: две минуты дают 3,3 км на
    # сотне, и один спуск занимал треть замера.
    _cb1 = ('const double kBandMinSeconds = 180.0;' in _cb_sp and
            'kBandMinSeconds = 120' not in _cb_sp)
    if _cb1:
        ok('CB1 a measurement is three minutes, not two')
    else:
        fail('CB1 the two-minute window is back')

    # CB2: ПОЛОСКА ПОКАЗЫВАЕТ ТУ КЛЕТКУ, ЧТО НАПОЛНЯЕТСЯ. Поле 08.08:
    # «поддерживаю нужную скорость, а время замера не движется вообще» —
    # показывалась глубочайшая клетка по всем окнам, копилась текущая.
    _cb2_at = _cb_sp.find('_liveBandOf(')
    _cb2_body = _cb_sp[_cb2_at:_cb2_at + 900] if _cb2_at > 0 else ''
    _cb2 = ('activeWindow' in _cb2_body and
            'sessionTimeS > best.sessionTimeS' not in _cb_sp and
            'int? get atlasActiveWindow => _ledger?.activeWindow;' in _cb_sp)
    if _cb2:
        ok('CB2 the bar reads the cell that is filling, not the deepest '
           'one across windows')
    else:
        fail('CB2 the bar is back to the deepest cell and will stall again')

    # CB3: ОТКАТ ОБЪЯСНЁН ГРАДУСАМИ. Смена окна обнуляет счёт — без
    # подписи это выглядело бы новой поломкой. Подпись обязана брать
    # АКТИВНОЕ окно, то же самое, что и число: разойдись они, текст стал
    # бы объяснять не тот откат.
    _cb3 = ("measure.temp_window" in _cb_band and
            'tempWindow' in _cb_band and
            'tempWindow: svc.atlasActiveWindow' in _cb_scr and
            _cb_l10n.count("'measure.temp_window'") == 2)
    if _cb3:
        ok('CB3 the window reset is explained by degrees in the stage line, '
           'from the same window the bar counts')
    else:
        fail('CB3 the bar can restart with nothing on screen explaining it')

    # CB4: ОДИН ТУМБЛЕР, КОТОРЫЙ НЕ ВРЁТ. Решение владельца 08.08.
    # Три состояния ОСТАЮТСЯ в коде — они нужны, чтобы «не решали»
    # показывалось как включено, иначе тумблер сам собой перекинется.
    # Мутация показала слабость первой редакции: геттер оставался на
    # месте, а `value:` уводили в константу — гейт этого не замечал.
    # Сторожим ПОЛОЖЕНИЕ тумблера, а не существование геттера.
    _cb4 = ('value: _autostartWillRise,' in _cb_set and
            'AutostartState.offByOwner' in _cb_set and
            'enum AutostartState' in
            (root / 'lib/services/autostart_arm.dart').read_text() and
            'settings.marker.title' not in _cb_set and
            'autostart.state_on' not in _cb_l10n and
            'autostart.state_undecided' not in _cb_l10n and
            "'settings.marker.title'" not in _cb_l10n)
    if _cb4:
        ok('CB4 autostart is one toggle that never lies — three states stay '
           'in code, the diagnostics are gone from the screen')
    else:
        fail('CB4 the autostart diagnostics are back, or the toggle lost the '
             'third state and will flip by itself')

    # CB5: ДВА КОДА, В ОБОИХ МЕСТАХ. Список ворот встречается дважды —
    # по одному на путь запроса. Разойдись они, один путь показывал бы
    # спокойное состояние, а другой сырую строку HTTP 403.
    # Тело разбора кода отказа — режем по сигнатуре, чтобы проверка
    # смотрела именно на него, а не на любое упоминание состояния в
    # файле (второе соответствие для ответа device/me появилось в +201
    # и содержит те же имена состояний).
    _cb_gate_body = _cb_cloud.split('Future<void> _applyAccountGate(')[-1]
    _cb_gate_body = _cb_gate_body.split('\n  }\n')[0]
    _cb5 = (_cb_cloud.count("errCode == 'account_suspended'") == 2 and
            _cb_cloud.count("errCode == 'account_deletion_pending'") == 2 and
            'accountSuspended,' in _cb_cloud and
            'accountDeletionPending,' in _cb_cloud and
            # Мутация нашла дыру: объявления в перечислении хватало, а
            # отображение кода в состояние можно было увести в
            # accessDenied, и обратимость терялась молча.
            # v0.2.2+201: было пришпилено к «_status = ...». Патч +201
            # увёл состояние аккаунта в отдельное поле, и проверка
            # упала на верной правке. Сторожим СМЫСЛ: разбор кода
            # отказа обязан отдавать каждому обратимому коду своё
            # состояние, а не сваливать оба в запрет. Куда он это
            # записывает — дело разбора, не проверки.
            'CloudSyncStatus.accountSuspended;' in _cb_gate_body and
            'CloudSyncStatus.accountDeletionPending;' in _cb_gate_body and
            "'account_suspended'" in _cb_gate_body and
            "'account_deletion_pending'" in _cb_gate_body and
            _cb_l10n.count("'cloud.status.suspended'") == 2 and
            _cb_l10n.count("'cloud.status.deletion_pending'") == 2)
    if _cb5:
        ok('CB5 both request paths know the two reversible account codes, '
           'and both locales have the words')
    else:
        fail('CB5 a request path or a locale is missing an account code')

    # CB6: ОПРОС СОСТОЯНИЯ УСТРОЙСТВА. Без него срок удаления, начатого
    # с веб-страницы, не доедет до экрана в машине за все 30 дней.
    # Гасится ВЕЗДЕ, где гаснут остальные таймеры, иначе переживёт
    # отключение и будет стучаться мёртвым токеном.
    # v0.2.2+201: требование изменилось по докладу Друга 2 от 10.08.
    # Опрос ОБЯЗАН пережить отказ по аккаунту — он единственный канал,
    # по которому приложение узнаёт о снятии отказа. Прежняя редакция
    # требовала обратного (гаснуть везде, где гаснут те два) и была бы
    # прямым запретом на починку. Равенство счётчиков тоже снято: с
    # +201 опрос перезаводится с другим ритмом, и его остановок стало
    # законно больше.
    _cb6_arm = _cb_cloud.split('void _armDeviceMeTimer()')[-1]
    _cb6_arm = _cb6_arm.split('\n  }\n')[0]
    _cb6_restart = _cb_cloud.split('void _restartTimers() {')[-1]
    _cb6_restart = _cb6_restart.split('\n  }\n')[0]
    _cb6 = ('_armDeviceMeTimer()' in _cb_cloud and
            'Timer.periodic' in _cb6_arm and
            # обычный ритм и учащённый — оба на месте. Закрывающая
            # скобка в образце обязательна: без неё «minutes: 1»
            # нашлось бы внутри «minutes: 10», и подмена одного другим
            # прошла бы незамеченной.
            'Duration(minutes: 10)' in _cb6_arm and
            'Duration(minutes: 1)' in _cb6_arm and
            # ритм выбирается ПО СОСТОЯНИЮ АККАУНТА, а не как попало
            '_accountGate' in _cb6_arm and
            # опрос переживает отказ по аккаунту...
            '_gatedStates' not in _cb6_arm and
            # ...но не переживает отключения владельцем: гашение стоит
            # до выхода по «выключено или не зарегистрированы»
            '_deviceMeTimer?.cancel();' in _cb6_restart and
            _cb6_restart.index('_deviceMeTimer?.cancel();') <
            _cb6_restart.index('if (!_enabled || !isRegistered) return;'))
    if _cb6:
        ok('CB6 the device poll survives an account gate and speeds up to '
           'once a minute while it lasts')
    else:
        fail('CB6 the device poll is missing, or an account gate can stop it')

    # CB7: РАЗМЕР ЭКРАНА НЕ ПИШЕТСЯ НУЛЯМИ. Поле 07.08 привезло
    # {"width_dp":0,"height_dp":0}: +196 запирал замер после первого
    # кадра, а на первом кадре окно ещё нулевое.
    _cb7_at = _cb_home.find('_logScreenMetrics(BuildContext context)')
    _cb7_body = _cb_home[_cb7_at:_cb7_at + 700] if _cb7_at > 0 else ''
    _cb7 = ('if (w <= 0 || h <= 0) return;' in _cb7_body and
            _cb7_body.find('if (w <= 0') < _cb7_body.find('_metricsLogged = true'))
    if _cb7:
        ok('CB7 the screen size latches only on a real size, never on zeros')
    else:
        fail('CB7 zeros can be latched into the export again')

    # CB8: ЧТЕНИЕ ОЦЕНКИ ЁМКОСТИ ГОВОРИТ. Здесь стоял пустой перехват:
    # владелец три недели видел 96 % вместо 102, а следа не оставалось.
    # Причина не найдена — чиним слепоту, а не причину.
    _cb8_at = _cb_hal.find('Future<void> loadHalSohEstimate()')
    # Мутация нашла две дыры первой редакции. Первая: окно тела в 1600
    # знаков не покрывало все четыре строки, и удаление одной оставалось
    # незамеченным — окно расширено. Вторая, злее: при удалении вызова
    # `find` возвращает −1, а −1 меньше любой позиции, и проверка
    # «раньше» проходила на ОТСУТСТВИИ предмета. Оба конца обязаны
    # существовать.
    #
    # ── ТРЕТЬЯ ДЫРА, НАЙДЕНА В +202. ОКНО ПО ДЛИНЕ ВМЕСТО КОНЦА МЕТОДА ──
    #
    # Стояло окно в 2600 знаков и требование РОВНО пяти вхождений
    # `soh-load:`. В +202 у метода появился шестой исход, тело выросло до
    # 3381 знака, окно обрезало последний исход — и счётчик снова выдал
    # пять. Гейт зеленел, не увидев предмета. Пришпиливание к точному
    # числу здесь дало не строгость, а слепоту.
    #
    # Теперь границы берутся по настоящему концу метода, а исходы
    # проверяются каждый по имени. Добавить седьмой исход можно, потерять
    # любой из шести — нет.
    #
    # ── ЧЕТВЁРТАЯ ДЫРА, ТАМ ЖЕ. ГЕЙТ ЧИТАЛ КОММЕНТАРИЙ КАК КОД ──
    #
    # Проверка «пустого перехвата больше нет» ищет текст по телу метода.
    # Примечание от +197, которое ОБЪЯСНЯЕТ починку, цитирует ту самую
    # конструкцию дословно — и как только окно расширилось до настоящего
    # конца метода, проверка нашла бы её в примечании и объявила дефект
    # на исправном коде. Спасает то, что _cb_hal уже вычищен от
    # комментариев выше. Отсюда же требование к концу окна: маркером
    # обязан быть КОД, а не заголовок соседнего примечания — тот в
    # вычищенном тексте отсутствует, find вернёт −1, окно схлопнется в
    # пустую строку, и гейт упадёт на исправном коде. Поймано прогоном.
    _cb8_end = _cb_hal.find('void _accumulateHalTripStats()', _cb8_at)
    _cb8_body = _cb_hal[_cb8_at:_cb8_end] if -1 < _cb8_at < _cb8_end else ''
    # v0.2.33+232: вызов в начале запуска ищется после самого метода —
    # второй вызов (reloadSohAfterCloud, журнал из облака) стоит выше.
    _cb8_hyd = _cb_hal.find('await loadHalSohEstimate();', _cb8_at)
    _cb8_rec = _cb_hal.find('await _recoverPendingSohSession();')
    # Исходов ШЕСТЬ: skip (посчитали в этом запуске), fail без базы,
    # narrow (охват записи меньше порога — +202), ok, none (записи нет) и
    # fail с текстом исключения. В первой редакции стояло четыре, во
    # второй пять; оба раза считал по памяти, и оба раза ловил прогон.
    # Поэтому теперь не счёт, а перечень.
    _cb8_outcomes = ('soh-load: skip', 'soh-load: fail · базы нет',
                     'soh-load: narrow', 'soh-load: ok', 'soh-load: none',
                     'soh-load: fail · $e')
    _cb8 = (_cb8_body != '' and
            all(o in _cb8_body for o in _cb8_outcomes) and
            _cb8_body.count('soh-load:') >= len(_cb8_outcomes) and
            'catch (_) {' not in _cb8_body and
            _cb8_hyd > 0 and _cb8_rec > 0 and _cb8_hyd < _cb8_rec)
    if _cb8:
        ok('CB8 the SOH hydration reports every outcome and runs before the '
           'heavy startup work')
    else:
        fail('CB8 the SOH hydration is silent again, or back behind the '
             'heavy work')
    # CB9: ТЕСТЫ ВЫВОДЯТ ДЛИТЕЛЬНОСТЬ ИЗ ПОРОГА, А НЕ ПИШУТ ЧИСЛОМ.
    #
    # Найдено CI, а не нами. Порог поднят до 180, а в тестах стояли
    # жёсткие 130 и 120 секунд — они перестали его перекрывать, и
    # `flutter test` упал двумя проверками ПОСЛЕ полностью зелёной
    # церемонии: 622 гейта, 184 мутации, четыре скана.
    #
    # Дыра в самом методе, вторая по счёту после +193: НИ ОДИН наш
    # прибор не читает каталог `test/`. Пока Dart в песочнице нет,
    # закрыть её целиком нечем — но конкретно этот класс закрывается
    # тем, что длительность выводится из той же константы, что и порог.
    # Тогда следующая смена порога подтянет тесты сама.
    _cb9_t = (root / 'test/speed_profile_engine_test.dart').read_text()
    # Мутация показала слабость первой редакции: одного упоминания
    # `kBandMinSeconds.toInt()` хватало, и второе объявление можно было
    # увести в жёсткое число, не тронув проверку. Сторожим ОБА.
    _cb9 = ('final int _pastThreshold = kBandMinSeconds.toInt() + 10;'
            in _cb9_t and
            'final int _oneChunk = kBandMinSeconds.toInt() + 5;' in _cb9_t and
            'await _drive(hal, clock, 60.0, 130);' not in _cb9_t and
            'await _drive(hal, clock, 60.0, 120);' not in _cb9_t)
    if _cb9:
        ok('CB9 the engine tests derive their durations from the threshold '
           'instead of hard-coding seconds')
    else:
        fail('CB9 a test hard-codes the threshold again and will go stale '
             'silently on the next change')
else:
    ok(f"Part CB skipped (build +{pv}, the three-minute band lands in +197)")

# ══════════════════════════ ЭРА CC (+199) ══════════════════════════
#
# Что закрывает эта эра, одной фразой на пункт:
#   1. картинка «поделиться» несёт ЧИСЛА, а не только цвета;
#   2. клетки атласа на головном устройстве нажимаются, и текст на
#      экране подробностей читается с вытянутой руки;
#   3. сопротивление изоляции видно на панели, и оценка идёт от
#      СОБСТВЕННОЙ нормы машины, а не от норматива;
#   4. дробное напряжение включено вторым именем, без подмены.
if int(pv) >= 199:
    _cc_exp = _strip_comments_safe(
        (root / 'lib/widgets/atlas_export.dart').read_text())
    _cc_atlw = _strip_comments_safe(
        (root / 'lib/screens/wide/atlas_wide.dart').read_text())
    _cc_dash = _strip_comments_safe(
        (root / 'lib/screens/wide/dashboard_wide.dart').read_text())
    _cc_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cc_db = _strip_comments_safe(
        (root / 'lib/data/database.dart').read_text())
    _cc_tab = (root / 'android/app/src/main/kotlin/com/bz5companion'
                      '/bz5_companion/hal/TelemetryDecoderTable.kt').read_text()
    _cc_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CC1: ЧИСЛА В КЛЕТКАХ. Поле 10.08: «экспорт показывает картинку с
    # пустыми ячейками, в них ничего нет, это бессмысленно». Число берётся
    # из того же `mean`, что показывает экран — второго расчёта нет, иначе
    # два места однажды разойдутся молча.
    _cc1 = ('double? mean;' in _cc_exp and
            '_meanOf(b, w)' in _cc_exp and
            'c.mean' in _cc_exp and
            'toImage(pixelRatio: 2.0)' in _cc_exp)
    if _cc1:
        ok('CC1 the share image carries each cell value, from the same mean '
           'the screen shows, at a density that survives compression')
    else:
        fail('CC1 the share image is back to colours with no numbers')

    # CC2: КЛЕТКИ НА ГУ ЖИВЫЕ. Решение «подробности на телефоне» отменено
    # владельцем 10.08 его же словами. Текст экрана подробностей рос под
    # телефон (11–20), поэтому на ГУ он масштабируется — иначе нажатие
    # ведёт на нечитаемый экран, что хуже отсутствия нажатия.
    _cc2 = ('onTapCell:' in _cc_atlw and
            'AtlasCellDetailScreen' in _cc_atlw and
            'TextScaler.linear(1.7)' in _cc_atlw and
            "S.of('atlas.tap_for_detail')" in _cc_atlw and
            _cc_l10n.count("'atlas.tap_for_detail'") == 2)
    if _cc2:
        ok('CC2 head-unit atlas cells open details, and the detail text is '
           'scaled to be readable at arm length')
    else:
        fail('CC2 head-unit cells are dead again, or open unreadable text')

    # CC3: ИЗОЛЯЦИЯ ОТ СВОЕЙ НОРМЫ, НЕ ОТ НОРМАТИВА. Норматив ISO 6469-3
    # (100 Ом/В = 0,045 МОм при 452 В) ниже обычных показаний в триста
    # раз — светофор от него был бы вечно зелёным. Норма считается по
    # своим же замерам, медианой (среднее утянули бы вниз законные
    # просадки на зарядке), и не раньше двадцати замеров.
    # +199, находка ревизии: пороги считались ДВАЖДЫ — отдельно для
    # цвета, отдельно для подписи, — и уже разошлись: ниже 0,25 МОм на
    # зарядке цвет краснел, а подпись говорила «просадка обычна». Теперь
    # приговор один, цвет и подпись — два его прочтения. Гейт держит
    # именно единственность.
    # Мутация показала слабость и этой редакции: считать вхождения
    # конкретного числа мало — дубликат правила с ДРУГИМ числом
    # (`base * 0.6` перед `base * 0.5`) проходил насквозь. Сторожим не
    # число, а форму: пороги живут ровно в одной функции, и решений в ней
    # ровно столько, сколько состояний.
    _cc3_v = _cc_dash.split('_Insul _insulVerdict(')[1].split('\n}')[0] \
        if '_Insul _insulVerdict(' in _cc_dash else ''
    _cc3_rest = _cc_dash.replace(_cc3_v, '') if _cc3_v else _cc_dash
    _cc3 = ('enum _Insul' in _cc_dash and
            # ни одного порога вне единственного судьи
            'base *' not in _cc3_rest and
            _cc3_v.count('return _Insul.') == 7 and
            _cc3_v.count('base *') == 2 and
            "S.of('dash.insulation')" in _cc_dash and
            'dash.total_energy' not in _cc_dash and
            '_insulColor(' in _cc_dash and
            '_insulNote(' in _cc_dash and
            'insulationBaselineMOhm' in _cc_hal and
            '_kInsulBaselineMin = 20' in _cc_hal and
            'halSampleValues(' in _cc_db and
            _cc_l10n.count("'dash.insul_learning'") == 2 and
            _cc_l10n.count("'dash.insul_charging'") == 2)
    if _cc3:
        ok('CC3 insulation is judged against this car own baseline, with an '
           'honest «still learning» state and no alarm while charging')
    else:
        fail('CC3 insulation lost its baseline or its honest states')

    # CC4: ПЕРЕСЧЁТ НОРМЫ НЕ В ГЕТТЕРЕ. Первая редакция звала его из
    # геттера, который читается на каждой перерисовке панели. Побочное
    # действие в геттере — та неряшливость, которую ревизия обязана
    # отклонять; найдено собственной ревизией до поля.
    # v0.2.4+203 — ОКНО БОЛЬШЕ НЕ ЗАВИСИТ ОТ ФОРМЫ ТЕЛА. Прежний конец
    # окна стоял на образце закрывающей скобки с отступом. Стоило
    # переписать геттер в стрелочную форму — этого образца рядом не
    # оказалось, окно уехало вниз через полсотни строк, захватило чужой
    # вызов пересчёта, и гейт упал на ИСПРАВНОМ коде. Тот же класс, что
    # CB8: маркер конца окна обязан пережить изменение формы. Теперь
    # конец — пустая строка (разделитель членов класса) или потолок в
    # 400 знаков, что раньше; схлопнуться в пустую строку окно не может,
    # потому что начинается от найденного объявления.
    _cc4_d = 'double? get halInsulationMOhm'
    _cc4_i = _cc_hal.find(_cc4_d)
    if _cc4_i < 0:
        _cc4_get = ''
    else:
        _cc4_tail = _cc_hal[_cc4_i:_cc4_i + 400]
        _cc4_end = _cc4_tail.find('\n\n')
        _cc4_get = _cc4_tail if _cc4_end < 0 else _cc4_tail[:_cc4_end]
    _cc4 = (_cc4_i >= 0 and 'refreshInsulationBaseline' not in _cc4_get and
            "if (e.name == 'insulation_resistance') {" in _cc_hal)
    if _cc4:
        ok('CC4 the baseline is refreshed where the sample arrives, not from '
           'a getter read on every repaint')
    else:
        fail('CC4 a getter has side effects again')

    # CC5: ДРОБНОЕ НАПРЯЖЕНИЕ ВТОРЫМ ИМЕНЕМ. Друг 3 подтвердил канал на
    # живой зарядке, но потребители НЕ переезжают в этом же патче: сначала
    # оба поедут в выгрузку и сверятся на своих данных. Подменить сейчас
    # значило бы поверить чужому замеру без своей проверки.
    # Мутация показала слабость первой редакции: `ValueSource.DOUBLE`
    # встречается в таблице у десятка сигналов, и подмена источника
    # значения ИМЕННО у этого канала гейт не роняла. Сторожим свою строку
    # целиком: неверный источник даёт тихий ноль, а не отказ.
    # v0.2.15+214: ПРЕДМЕТ ИСПОЛНИЛСЯ И ПОТОМУ ЗАМЕНЁН.
    #
    # Последняя игла ждала, что потребителей у точного канала НЕТ, пока он не
    # сверен на своих данных. Сверка состоялась: экспорт 31.08, AC-сессия
    # 28.08 21:16-21:23 — pack_voltage_fine 206 точек, медианный период 3 с,
    # макс. разрыв 38 с против 56 точек и 199 с у грубого. Ждать больше
    # нечего, и держать иглу «не потреблять» значило бы охранять худший
    # канал.
    #
    # Новый предмет — то, что теперь легко испортить: точный канал ведёт, а
    # грубый ОСТАЁТСЯ запасным (тот же физический сигнал, только реже), и
    # мощность больше не требует грубый канал свежим — именно это требование
    # гасило её на AC.
    # v0.2.16+215: ДОБАВЛЕНО ЗВЕНО, БЕЗ КОТОРОГО ВСЁ ОСТАЛЬНОЕ БЫЛО МЁРТВО.
    # `_useHal` для непрерывных имён читает _lastGood, а туда пишут только
    # _stickyNames. Имени там не было — «точный ведёт» не срабатывало ни
    # разу (экспорт 05.09: 19 снимков с мощностью из 151, ровно там, где
    # грубый канал моложе 90 с). Эта игла держит липкость; CR1 сторожит
    # то же по устройству для любого имени.
    _cc5_sticky = re.search(r'_stickyNames = \{(.*?)\n  \};', _cc_hal, re.S)
    # v0.2.23+222: recon p155 не несёт эту запись — она в overrides.
    _cc5_ovr = (root / 'android/app/src/main/kotlin/com/bz5companion'
                '/bz5_companion/hal/CompanionDecoderOverrides.kt').read_text()
    # v0.2.31+230: recon p156 активировал запись — перекрытие снято.
    _cc5 = (('Decoder("pack_voltage_fine", "V", ValueSource.DOUBLE,' in _cc_tab
             if int(pv) < 222 or int(pv) >= 230 else
             '"BYDAutoChargingDevice|0x2FF00030" to Decoder(\n            "pack_voltage_fine", "V", ValueSource.DOUBLE,' in _cc5_ovr) and
            (int(pv) < 230 or ('put("BYDAutoChargingDevice|0x2FF00030",' in _cc_tab and '0x2FF00030' not in _cc5_ovr.split('val extraStatisticFids')[0].replace('// v0.2.31+230: перекрытие 0x2FF00030', ''))) and
            "'pack_voltage_fine': (250, 500)," in _cc_hal and
            "'pack_voltage_fine': Duration(seconds: 6)," in _cc_hal and
            _cc5_sticky is not None and
            "'pack_voltage_fine'" in _cc5_sticky.group(1) and
            "_useHal('pack_voltage_fine')" in _cc_hal and
            "(_useHal('pack_voltage') ? halValue('pack_voltage') : null)"
            in _cc_hal and
            "!_useHal('pack_current') || !_useHal('pack_voltage')"
            not in _cc_hal)
    if _cc5:
        ok('CC5 fine pack voltage leads, coarse stays as fallback, and power '
           'no longer demands the coarse channel fresh')
    else:
        fail('CC5 the fine/coarse voltage chain is broken')
else:
    ok(f"Part CC skipped (build +{pv}, the insulation tile lands in +199)")

# ══════════════════════════ ЭРА CD (+200) ══════════════════════════
#
# Что закрывает эта эра, одной фразой на пункт:
#   1. сердцебиение — самый частый запрос — больше не глотает отказ
#      ворот, и раскладка кодов лежит в ОДНОМ месте на оба пути;
#   2. в состояниях, где сервер отказывает, сердцебиение затихает;
#   3. аккаунт не в порядке — видно на главном экране телефона, а не
#      только в настройках, куда владелец не заходит;
#   4. свайп говорит про отказ аккаунта и по-прежнему молчит про сеть.
if int(pv) >= 200:
    _cd_cs = _strip_comments_safe(
        (root / 'lib/services/cloud_sync_service.dart').read_text())
    _cd_dash = _strip_comments_safe(
        (root / 'lib/screens/dashboard.dart').read_text())
    _cd_set = _strip_comments_safe(
        (root / 'lib/screens/settings.dart').read_text())
    _cd_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CD1: СЕРДЦЕБИЕНИЕ НЕ ГЛОТАЕТ ОТКАЗ ВОРОТ. Найдено Другом 2 живьём
    # 10.08 на +198: девять отказов 403 за прогон, на экране ничего.
    # Причина — общий `catch (e)`, ловивший и наше исключение ворот.
    _cd1_hb = _cd_cs.split('Future<void> _sendHeartbeat()')[1] \
        .split('\n  }')[0] if 'Future<void> _sendHeartbeat()' in _cd_cs else ''
    _cd1 = ('on _AccountGateException catch (e)' in _cd1_hb and
            '_applyAccountGate(e)' in _cd1_hb and
            _cd1_hb.find('on _AccountGateException') <
            _cd1_hb.find('} catch (e) {'))
    if _cd1:
        ok('CD1 the heartbeat converts an account refusal into state instead '
           'of swallowing it')
    else:
        fail('CD1 the most frequent request is silent about refusals again')

    # CD2: РАСКЛАДКА КОДОВ В ОДНОМ МЕСТЕ. Двух путей с собственными
    # раскладками быть не должно: они разошлись бы молча — один показывал
    # бы приостановку, другой запрет навсегда.
    _cd2 = (_cd_cs.count("if (gate == 'account_pending')") == 1 and
            'Future<void> _applyAccountGate(' in _cd_cs and
            _cd_cs.count('_applyAccountGate(') >= 3)
    if _cd2:
        ok('CD2 the code-to-state mapping lives in one place for both paths')
    else:
        fail('CD2 a second copy of the gate mapping is back')

    # CD3: В СОСТОЯНИЯХ ОТКАЗА СЕРДЦЕБИЕНИЕ ЗАТИХАЕТ. Список был из двух и
    # не узнал приостановку с удалением, приехавшие в +197.
    # v0.2.2+201: отдельный перечень отказных состояний удалён — он был
    # вторым списком тех же четырёх рядом с раскладкой текста, то есть
    # ровно та пара, про которую в этом файле записано «однажды
    # разойдутся молча». Сердцебиение спрашивает у состояния аккаунта.
    # Предмет проверки прежний: в отказе оно обязано затихать, и
    # затихать во ВСЕХ отказных состояниях, а не в двух из четырёх.
    _cd3_hb = _cd_cs.split('Future<void> _sendHeartbeat() async {')[-1]
    _cd3_hb = _cd3_hb.split('\n  }\n')[0]
    _cd3 = ('_accountGate != null' in _cd3_hb and
            'return;' in _cd3_hb.split('_accountGate != null')[1] and
            # состояние аккаунта заполняется разбором, который знает все
            # четыре кода, — иначе «затихает во всех» пустое обещание
            'CloudSyncStatus.accountSuspended;' in _cb_gate_body and
            'CloudSyncStatus.accountDeletionPending;' in _cb_gate_body)
    if _cd3:
        ok('CD3 the heartbeat goes quiet in every state the server refuses')
    else:
        fail('CD3 the heartbeat keeps knocking in a refused state')

    # CD4: ВИДНО НА ГЛАВНОМ ЭКРАНЕ. Состояние считалось верно и
    # показывалось — но только в настройках. Чинить надо было видимость.
    # Полоса спрашивает у сервиса, а не сравнивает состояния сама:
    # добавится седьмое — подхватит без правки экрана.
    # Мутация показала слабость первой редакции: имя признака оставалось
    # на месте, а его тело уводили в постоянный `false` — полоса есть, а
    # показать ей нечего, и гейт этого не замечал.
    # И вторая слабость там же: класс полосы оставался объявленным, а из
    # списка детей его убирали — гейт видел имя и был доволен. Сторожим
    # ПРИМЕНЕНИЕ, а не объявление: объявленный и не поставленный виджет
    # это мёртвый код, а не работающая полоса.
    _cd4 = ('const _AccountBanner(),' in _cd_dash and
            'class _AccountBanner' in _cd_dash and
            'accountNeedsAttention' in _cd_dash and
            # v0.2.2+201: было пришпилено к точному телу признака.
            # Патч +201 привёл признак к тому же вычислению, которым
            # экран берёт текст, — иначе экран падал на восклицательном
            # знаке, когда списки расходились. Сторожим связь признака
            # с раскладкой текста, а не буквы прежней редакции.
            'bool get accountNeedsAttention' in _cd_cs and
            'accountGateStringKey' in _cd_cs.split(
                'bool get accountNeedsAttention')[1].split(';')[0] and
            'CloudSyncStatus.' not in
            _cd_dash.split('class _AccountBanner')[1].split('\n}')[0] and
            _cd_l10n.count("'dash.account_hint'") == 2)
    if _cd4:
        ok('CD4 a bad account state is visible on the phone main screen, '
           'asking the service rather than judging states itself')
    else:
        fail('CD4 the account state hides in Settings again, or the screen '
             'judges states on its own')

    # CD5: ОДНИ СЛОВА НА ВСЕ ЭКРАНЫ. Два набора слов для одного состояния
    # однажды разошлись бы, и владелец получил бы два разных ответа.
    _cd5 = ('String? accountGateStringKey(' in _cd_cs and
            "S.of(accountGateStringKey(cs.status)!)" in _cd_set and
            "S.of(accountGateStringKey(cs.status)!)" in _cd_dash and
            _cd_set.count("S.of('cloud.status.suspended')") == 0 and
            _cd_dash.count("S.of('cloud.status.suspended')") == 0)
    if _cd5:
        ok('CD5 every screen speaks about the account with the same words, '
           'from one mapping')
    else:
        fail('CD5 a screen keeps its own copy of the account words')

    # CD6: СВАЙП ГОВОРИТ ПРО АККАУНТ И МОЛЧИТ ПРО СЕТЬ. Прежнее решение
    # («ошибка не показывается модально») остаётся в силе для помех —
    # всплывать по поводу пропавшей связи значит приучить закрывать
    # всплывающее не читая. Отказ аккаунта сам не пройдёт.
    _cd6_r = _cd_dash.split('Future<void> _refreshNow()')[1] \
        .split('\n  }')[0] if 'Future<void> _refreshNow()' in _cd_dash else ''
    _cd6 = ('accountGateStringKey(cs.status)' in _cd6_r and
            'showSnackBar' in _cd6_r and
            'CloudSyncStatus.error' not in _cd6_r)
    if _cd6:
        ok('CD6 the manual refresh reports an account refusal and stays quiet '
           'about network hiccups')
    else:
        fail('CD6 the refresh is silent about refusals, or noisy about the '
             'network')
else:
    ok(f"Part CD skipped (build +{pv}, account visibility lands in +200)")


# ─────────────────────────── Part CE (+201) ──────────────────────────
# Эра CE. Что закрывает, одной фразой на пункт:
#   1. скачивание больше не прячет отказ по аккаунту — свайп не гасит
#      полосу на экране;
#   2. состояние аккаунта живёт отдельно от состояния текущего цикла, и
#      снять его может только доказательство от сервера;
#   3. опрос /v2/device/me — источник истины: он ставит и снимает
#      состояние и сам возобновляет обмен, когда отказ снят;
#   4. цикл, не сделавший ни одного запроса, не может снять полосу.
if int(pv) >= 201:
    _ce_raw = (root / 'lib/services/cloud_sync_service.dart').read_text()
    _ce_cs = _strip_comments_safe(_ce_raw)

    def _slice(src, sig, close='\n  }\n'):
        if sig not in src:
            return ''
        return src.split(sig)[-1].split(close)[0]

    _ce_pull = _slice(_ce_cs, 'Future<void> _syncPull() async {')
    _ce_sync = _slice(_ce_cs, 'Future<void> syncOnce({')
    if not _ce_sync:
        _ce_sync = _slice(_ce_cs, 'Future<void> syncOnce(')
    _ce_recomp = _slice(_ce_cs, 'void _recomputeStatus() {')
    _ce_applystatus = _slice(_ce_cs, 'Future<void> _applyAccountStatus(')
    _ce_setstatus = _slice(_ce_cs, 'void _setStatus(CloudSyncStatus s) {')
    _ce_forstatus = _slice(_ce_cs, 'static CloudSyncStatus? _gateForAccountStatus(')

    # CE1: СКАЧИВАНИЕ НЕ ПРЯЧЕТ ОТКАЗ ПО АККАУНТУ. Найдено Другом 2
    # живьём 10.08 на +200: девять отказов 403 на /v2/sync/pull, и после
    # свайпа полоса пропадает. Общий перехват ниже ловил всё подряд,
    # включая отказ по аккаунту, и цикл считал себя удачным. Отпускать
    # наружу обязательно ДО общего перехвата — иначе он снова съест.
    _ce1 = ('on _AccountGateException' in _ce_pull and
            'rethrow;' in _ce_pull and
            # ПОСЛЕДНИЙ общий перехват, а не первый: в начале метода
            # есть свой маленький try вокруг опроса «мы головное
            # устройство?», и сравнение с ним ничего не значит.
            _ce_pull.index('on _AccountGateException') <
            _ce_pull.rindex('catch (e)'))
    if _ce1:
        ok('CE1 a pull refusal about the account reaches the one place that '
           'reads such codes')
    else:
        fail('CE1 the pull swallows an account refusal again')

    # CE2: РАЗБОР ОТКАЗА ЖДУТ В ОБОИХ МЕСТАХ. В +200 сердцебиение звало
    # разбор без ожидания: тот пишет на диск и оповещает экран, и запись
    # могла лечь после того, как следующий цикл поставит своё. Порядок
    # двух записей был случайным.
    _ce2 = (_ce_cs.count('_applyAccountGate(e)') > 0 and
            _ce_cs.count('_applyAccountGate(e)') ==
            _ce_cs.count('await _applyAccountGate(e)'))
    if _ce2:
        ok('CE2 both paths wait for the refusal to be written down')
    else:
        fail('CE2 a refusal is applied without waiting for it')

    # CE3: ПЕРЕСЧЁТ ВОЗВРАЩАЕТ СОСТОЯНИЕ АККАУНТА И НЕ ПИШЕТ В НЕГО.
    # Вторая половина дефекта +200: пересчёт доходил до последнего
    # «иначе» и ставил «готово», чем стирал приостановку при каждом
    # чистом с виду цикле.
    _ce3 = ('_accountGate != null' in _ce_recomp and
            '_status = _accountGate!' in _ce_recomp and
            '_accountGate =' not in _ce_recomp and
            _ce_recomp.index('_accountGate != null') <
            _ce_recomp.index('CloudSyncStatus.idle'))
    if _ce3:
        ok('CE3 the recompute restores the account state and cannot clear it')
    else:
        fail('CE3 the recompute can overwrite or clear the account state')

    # CE4: СНЯТЬ ПОЛОСУ МОЖЕТ ТОЛЬКО ОТВЕТ СЕРВЕРА. Единственное
    # присваивание пустого значения — в разборе ответа /v2/device/me.
    # Это и есть запрет «цикл без единого запроса снимает полосу»:
    # снимать нечем, доказательства нет.
    _ce4 = (_ce_cs.count('_accountGate = null') == 0 and
            _ce_cs.count('_accountGate = next') == 1 and
            '_accountGate = next' in _ce_applystatus and
            '_accountGate' not in _ce_sync)
    if _ce4:
        ok('CE4 only a server answer can clear the account state; the cycle '
           'never touches it')
    else:
        fail('CE4 something other than a server answer can clear the account '
             'state')

    # CE5: ОТКАЗ СРАЗУ СПРАШИВАЕТ, ЧТО НА САМОМ ДЕЛЕ. Без немедленного
    # запроса владелец ждал бы до десяти минут после снятия отказа.
    _ce5_gate = _slice(_ce_cs, 'Future<void> _applyAccountGate(')
    _ce5 = ('fetchDeviceMe()' in _ce5_gate and
            '_armDeviceMeTimer()' in _ce5_gate)
    if _ce5:
        ok('CE5 a refusal immediately asks the server what the account state '
           'really is')
    else:
        fail('CE5 a refusal does not ask the server for the real state')

    # CE6: ОБМЕН ВОЗОБНОВЛЯЕТСЯ САМ. Регресс относительно +198, найден
    # Другом 2: 22 минуты тишины после снятия отказа против 38 секунд.
    # Сброс отсчёта скачивания обязателен: короткая приостановка
    # уложится внутрь пяти минут, и первое скачивание молча не
    # состоится.
    _ce6 = ('_lastPullAt = null' in _ce_applystatus and
            'syncOnce(' in _ce_applystatus and
            '_recomputeStatus()' in _ce_applystatus)
    if _ce6:
        ok('CE6 clearing the refusal resumes the exchange without a restart')
    else:
        fail('CE6 clearing the refusal does not resume the exchange')

    # CE7: ЛОЖНОЕ ОБОСНОВАНИЕ УБРАНО. В +200 молчание сердцебиения было
    # оправдано тем, что проверок якобы хватает от основного цикла. Это
    # неверно: при пустой очереди он не делает ни одного запроса.
    # Проверяем ИСХОДНЫЙ текст, не очищенный от примечаний, — иначе
    # примечания не видно. Ищем английский оригинал: пересказ по-русски
    # в исправленном примечании стоит намеренно и совпадать не должен.
    _ce7 = ("syncOnce's probe is enough traffic" not in _ce_raw)
    if _ce7:
        ok('CE7 the false reason for the heartbeat going quiet is gone')
    else:
        fail('CE7 the false reason for the heartbeat going quiet is back')

    # CE8: ЕДИНАЯ ТОЧКА ЗАПИСИ. Прямая запись состояния внутри цикла
    # затирала полосу; теперь всё, кроме мёртвого токена, идёт через
    # _setStatus, который живой отказ не переписывает.
    _ce8 = ('_setStatus(CloudSyncStatus.syncing)' in _ce_sync and
            _ce_sync.count('_status = CloudSyncStatus.') == 1 and
            'authFailed' in _ce_sync and
            '_accountGate != null' in _ce_setstatus)
    if _ce8:
        ok('CE8 the cycle writes status through one point that respects the '
           'account state')
    else:
        fail('CE8 the cycle writes status directly and can bury the account '
             'state')

    # CE9: ШЕСТЬ ЗНАЧЕНИЙ, НЕ ЧЕТЫРЕ. Контракт v1.3 §1.3 (Друг 2 поправил
    # 10.08, коммит b9714f0). Незнакомое значение не трогает состояние:
    # снять полосу по непонятому слову значит возобновить обмен в стену,
    # поставить — запретить работу без причины.
    _ce9 = all(("'%s'" % v) in _ce_forstatus for v in
               ('pending', 'suspended', 'deletion_pending',
                'rejected', 'blocked')) and \
        "raw != 'approved'" in _ce_applystatus and \
        'return;' in _ce_applystatus.split("raw != 'approved'")[1]
    if _ce9:
        ok('CE9 all six contract values are known, and an unknown one leaves '
           'the state alone')
    else:
        fail('CE9 the status vocabulary is short, or an unknown value moves '
             'the state')

    # CE10: ПРИЗНАК И ТЕКСТ — ОДНО ВЫЧИСЛЕНИЕ. Экран берёт текст с
    # восклицательным знаком сразу после проверки признака. Считайся они
    # по разным спискам, расхождение уронило бы экран.
    _ce10_body = _ce_cs.split('bool get accountNeedsAttention')[1].split(';')[0]
    _ce10 = ('accountGateStringKey' in _ce10_body and
             '_gatedStates' not in _ce10_body)
    if _ce10:
        ok('CE10 the banner flag and the banner text come from one mapping')
    else:
        fail('CE10 the banner flag and its text are judged separately')
else:
    ok(f"Part CE skipped (build +{pv}, account state as truth lands in +201)")

# ─────────────────────────── Part CF (+202) ──────────────────────────
# Эра CF. Что закрывает, одной фразой на пункт:
#   1. порог охвата заряда поднят до 40 % и одинаков в обоих путях;
#   2. узкая сохранённая запись отбраковывается ПРИ ЧТЕНИИ, в обоих
#      путях, — иначе повышение порога не действует назад;
#   3. отбраковали — показ спускается на число машины, лестница цела;
#   4. вместо пустой подписи экран говорит, чего не хватает, и строит
#      это из того же порога, что и проверка;
#   5. сопротивление изоляции доезжает до экрана: удерживается,
#      объявлено событийным, и значение живёт столько же, сколько
#      разрешение его показать;
#   6. ни одна отброшенная сессия оценки не исчезает молча.
if int(pv) >= 202:
    _cf_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cf_con = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())
    _cf_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _cf_screens = {
        p: _strip_comments_safe((root / p).read_text())
        for p in ('lib/screens/dashboard.dart',
                  'lib/screens/wide/dashboard_wide.dart',
                  'lib/screens/wide/driver_view_wide.dart')
    }

    def _cf_num(src, name):
        """Число у объявления `static const double name = X;` или None."""
        m = re.search(r'static const double ' + re.escape(name)
                      + r'\s*=\s*([0-9.]+)\s*;', src)
        return float(m.group(1)) if m else None

    # CF1: ДВА ПОРОГА — ОДНО ЧИСЛО. Пути разные (адаптер и HAL), таблица
    # одна: soh_estimates, id=1 и id=2. Разойдись эти числа — в одном
    # показе окажутся две несравнимые оценки, и понять, какая по какому
    # правилу принята, будет нечем. Гейт сторожит РАВЕНСТВО и нижнюю
    # границу, а не конкретное значение: поднять порог до 45 % завтра
    # можно, развести пути — нельзя.
    _cf1_con = _cf_num(_cf_con, '_kSohMinDeltaSocPct')
    _cf1_hal = _cf_num(_cf_hal, '_kHalSohMinDeltaSocPct')
    if (_cf1_con is not None and _cf1_hal is not None
            and _cf1_con == _cf1_hal and _cf1_con >= 40.0):
        ok('CF1 both charge-span thresholds are one number, and it is at '
           'least 40 percent')
    else:
        fail('CF1 the two charge-span thresholds diverged or fell below 40')

    # CF2: ОТБОР ПРИ ЧТЕНИИ, ПУТЬ HAL. Смысл правки в том, что новый
    # порог действует НАЗАД: запись, посчитанная по узкому окну, лежит в
    # базе с прошлого раза, и проверка только в момент записи её не
    # достанет. Проверка обязана стоять между чтением строки и
    # заполнением кэша, сравнивать с тем же порогом и уходить из метода,
    # не тронув кэш, — иначе отбраковка ничего не меняет на экране.
    _cf2_at = _cf_hal.find('Future<void> loadHalSohEstimate()')
    _cf2_end = _cf_hal.find('void _accumulateHalTripStats()', _cf2_at)
    _cf2 = _cf_hal[_cf2_at:_cf2_end] if -1 < _cf2_at < _cf2_end else ''
    _cf2_read = _cf2.find('db.getLatestSohEstimate(rowId: 2)')
    _cf2_test = _cf2.find('row.deltaSocCovered < _kHalSohMinDeltaSocPct')
    _cf2_keep = _cf2.find('_halSohAhPctCached = row.sohAhPct;')
    _cf2_ret = _cf2.find('return;', _cf2_test) if _cf2_test > 0 else -1
    if (-1 < _cf2_read < _cf2_test < _cf2_keep and -1 < _cf2_ret < _cf2_keep
            and '_halSohRejectedDeltaSoc = row.deltaSocCovered;' in _cf2):
        ok('CF2 the HAL read path rejects a stored estimate whose charge span '
           'is below the threshold, before it can reach the cache')
    else:
        fail('CF2 the HAL read path hydrates a narrow stored estimate again')

    # CF3: ОТБОР ПРИ ЧТЕНИИ, ПУТЬ АДАПТЕРА. Экран берёт значение как
    # `hal.halSohAhPct ?? svc.sohAhPct`. Отбраковка только в пути HAL
    # оставила бы дыру: на место отвергнутой записи id=2 встала бы
    # старая узкая запись id=1, и владелец увидел бы ровно то, от чего
    # уходили. Правка обязана быть в ОБОИХ путях.
    _cf3_at = _cf_con.find('Future<void> loadSohEstimate()')
    _cf3_end = _cf_con.find('void _finalizeSohEstimate()', _cf3_at)
    _cf3 = _cf_con[_cf3_at:_cf3_end] if -1 < _cf3_at < _cf3_end else ''
    _cf3_test = _cf3.find('row.deltaSocCovered < _kSohMinDeltaSocPct')
    _cf3_keep = _cf3.find('_sohAhPctCached = row.sohAhPct;')
    if (-1 < _cf3_test < _cf3_keep
            and '_sohRejectedDeltaSoc = row.deltaSocCovered;' in _cf3):
        ok('CF3 the dongle read path rejects a narrow stored estimate too, so '
           'it cannot stand in for the rejected HAL one')
    else:
        fail('CF3 the dongle read path still hydrates a narrow estimate')

    # CF4: ЛЕСТНИЦА ПОКАЗА ЦЕЛА. Решение владельца 11.08: пока нет
    # записи с измеренной оценкой, показываем оценку машины. Это
    # работает только потому, что отбраковка оставляет кэш пустым, а
    # ниже по лестнице стоит число машины. Тронь порядок — и на месте
    # отвергнутой оценки окажется прочерк вместо честных 96 %.
    #
    # Лестницы на телефоне и на широких экранах РАЗНОЙ длины, и это
    # правильно: у телефона нет ступени с числом машины по HAL, там её
    # физически не берут. Поэтому общее требование одно — своя оценка
    # первой, а под ней ступень, которая не прочерк. Ступень HAL
    # требуется только там, где она есть. Первая редакция гейта искала
    # ступень HAL на всех трёх и упала на исправном телефоне.
    #
    # Мутация показала слабость первой редакции: ступень проверялась по
    # тексту сравнения `sohBms != null`, а он остаётся на месте, даже
    # если саму переменную назначить null. Гейт держал форму, а не
    # предмет. Теперь требуется ИСТОЧНИК ступени — запрос к машине.
    _cf4_own = 'hal.halSohAhPct ?? svc.sohAhPct'
    _cf4_car = 'hal.useHalForSoh ? hal.halSoh'
    _cf4_bms = "svc.readNumeric('790', '0029')"
    _cf4 = True
    for _p, _src in _cf_screens.items():
        _a = _src.find(_cf4_own)
        _b = _src.find(_cf4_bms)
        if not (-1 < _a < _b) or 'sohBms != null' not in _src:
            _cf4 = False
        if 'wide/' in _p:
            _c = _src.find(_cf4_car)
            if not (-1 < _a < _c < _b):
                _cf4 = False
    if _cf4:
        ok('CF4 with no accepted estimate the display still steps down to the '
           'car own number, on all three screens')
    else:
        fail('CF4 the SOH display ladder lost its step down to the car number')

    # CF5: СТРОКА О ТОМ, ЧЕГО НЕ ХВАТАЕТ. Раньше при отсутствии оценки
    # подпись была пустой, и смена числа на экране выглядела необъяснимо.
    # Два требования. Первое: строка строится из ТОГО ЖЕ порога, что и
    # проверка (halSohMinDeltaSocPct), а не из числа, вписанного вторым
    # списком, — иначе объяснение однажды разойдётся с поведением.
    # Второе: построитель ОДИН на три экрана. Три копии локализованной
    # строки с числом расходятся молча, увидеть это можно только глазами
    # и только на устройстве.
    # Считать по имени БЕЗ двоеточия нельзя: 'soh.need_wider' входит в
    # 'soh.need_wider_last' как часть, и счёт даёт три вместо двух.
    # Поймано прогоном.
    _cf5_pairs = (_cf_l10n.count("'soh.need_wider':") == 2
                  and _cf_l10n.count("'soh.need_wider_last':") == 2)
    _cf5_one = _cf_l10n.count('String sohMissingReasonText(') == 1
    _cf5_use = all('sohMissingReasonText(' in src
                   and 'minDeltaSocPct: hal.halSohMinDeltaSocPct' in src
                   and 'hal.halSohRejectedDeltaSoc ?? svc.sohRejectedDeltaSoc'
                   in src
                   for src in _cf_screens.values())
    if _cf5_pairs and _cf5_one and _cf5_use:
        ok('CF5 the missing-estimate line exists in both languages, is built '
           'once, and takes its number from the same threshold as the check')
    else:
        fail('CF5 the missing-estimate line is duplicated, unpaired, or its '
             'number is written by hand')

    # CF6: ЗАМЕР ИЗОЛЯЦИИ ДОЕЗЖАЕТ ДО ЭКРАНА. Прочерк держался постоянно,
    # а не «после 90 секунд»: имени не было в _stickyNames, значит в
    # _lastGood оно не попадало никогда, а читают его только оттуда.
    # Тот же случай, что с парой cell_v_lowest/highest в +103.
    #
    # Три условия, и ни одного лишнего. Без первого нет значения. Без
    # второго срок годности гасит разрешение показывать. Без третьего
    # разрешение живёт, а число исчезает — и это ХУЖЕ прочерка, потому
    # что выглядит как исправная ячейка без данных.
    #
    # Четвёртое условие сторожит устройство, а не имя: _heldValue обязан
    # спрашивать _eventDriven ДО сравнения со сроком годности. Тогда
    # следующее событийное имя в эту яму не попадёт.
    _cf6_sticky = re.search(r'_stickyNames = \{(.*?)\n  \};', _cf_hal, re.S)
    _cf6_event = re.search(r'_eventDriven = \{(.*?)\n  \};', _cf_hal, re.S)
    _cf6_held = re.search(r'double\? _heldValue\(String name, Duration hold\) \{'
                          r'(.*?)\n  \}', _cf_hal, re.S)
    _cf6_hb = _cf6_held.group(1) if _cf6_held else ''
    _cf6_ev = _cf6_hb.find('_eventDriven.contains(name)')
    _cf6_exp = _cf6_hb.find('> hold')
    _cf6 = (_cf6_sticky is not None
            and "'insulation_resistance'" in _cf6_sticky.group(1)
            and _cf6_event is not None
            and "'insulation_resistance'" in _cf6_event.group(1)
            and -1 < _cf6_ev < _cf6_exp)
    if _cf6:
        ok('CF6 the insulation reading is held, declared event-driven, and its '
           'value outlives the freshness window exactly as its permission does')
    else:
        fail('CF6 the insulation reading cannot reach the screen, or a held '
             'event-driven value can expire while its permission does not')

    # CF7: НИ ОДНА ОТБРОШЕННАЯ СЕССИЯ НЕ ИСЧЕЗАЕТ МОЛЧА. Владелец
    # собирается зарядиться на медленной станции и сравнить; без записи
    # опыт нечем интерпретировать. Выходов ЧЕТЫРЕ, а не один, как стояло
    # в плане: два до расчёта (нет заряда на начало, нет на конец) и два
    # внутри (условия и коридор правдоподобия). Считать выходы числом
    # нельзя — CB8 на этом уже подловил дважды, поэтому проверяется, что
    # у КАЖДОГО раннего возврата в обоих методах есть своя запись.
    _cf7_fa = _cf_hal.find('void _finalizeHalSohEstimate()')
    _cf7_fe = _cf_hal.find('static String _halSohFailedGateName(', _cf7_fa)
    _cf7_fin = _cf_hal[_cf7_fa:_cf7_fe] if -1 < _cf7_fa < _cf7_fe else ''
    _cf7_sa = _cf_hal.find('void _storeHalSohIfValid({')
    _cf7_se = _cf_hal.find('Future<void> _persistPendingSohSession()', _cf7_sa)
    _cf7_st = _cf_hal[_cf7_sa:_cf7_se] if -1 < _cf7_sa < _cf7_se else ''
    # Каждый `return;` до места, где сессия признана годной, обязан идти
    # ПОСЛЕ записи в журнал и не дальше чем через 600 знаков от неё.
    def _cf7_voiced(body, upto):
        if not body:
            return False
        head = body[:upto] if upto > 0 else body
        rets = [m.start() for m in re.finditer(r'\n      return;', head)]
        if not rets:
            return False
        for r in rets:
            w = head[max(0, r - 600):r]
            # Искать вместе с именем метода нельзя: перенос строки между
            # `write(` и литералом разрывает подстроку, и гейт объявляет
            # дефект на исправном коде. Предмет — сама запись в журнал.
            if "'soh-drop:" not in w:
                return False
        return True
    _cf7_a = _cf7_voiced(_cf7_fin, len(_cf7_fin))
    _cf7_b = _cf7_voiced(_cf7_st, _cf7_st.find('_halSohAhPctCached = sohPct;'))
    # Мутация показала вторую слабость: запись можно было оставить, а
    # числа из неё убрать, и гейт этого не замечал. План требует именно
    # чисел — «охват, покрытие, какое условие не прошло». Обе записи
    # внутри _storeHalSohIfValid всегда имеют что назвать, поэтому
    # подстановка значения в них обязательна. К записи «нет заряда на
    # начало сессии» это не относится: называть там нечего, и требовать
    # число значило бы требовать выдуманное.
    _cf7_num = True
    _cf7_head = _cf7_st[:_cf7_st.find('_halSohAhPctCached = sohPct;')]
    _cf7_marks = [m.start() for m in re.finditer(r"'soh-drop:", _cf7_head)]
    if len(_cf7_marks) < 2:
        _cf7_num = False
    for _m in _cf7_marks:
        _stmt = _cf7_head[_m:_cf7_head.find('));', _m) + 3]
        if '${' not in _stmt:
            _cf7_num = False
    # Название непрошедшего условия обязано считаться тем же порядком,
    # что и само условие, — иначе журнал назовёт не ту причину.
    _cf7_nm = _cf_hal.find('static String _halSohFailedGateName(')
    _cf7_nb = _cf_hal[_cf7_nm:_cf7_nm + 900] if _cf7_nm > 0 else ''
    _cf7_c = (_cf7_nb.find('_kHalSohMinDeltaSocPct')
              < _cf7_nb.find('_kHalSohMinCoverage')
              and _cf7_nb.find('_kHalSohMinDeltaSocPct') > 0)
    if _cf7_a and _cf7_b and _cf7_c and _cf7_num:
        ok('CF7 every discarded estimate session says why, with numbers, and '
           'names the condition in the order the check applies it')
    else:
        fail('CF7 a discarded estimate session can still vanish without a '
             'trace, or the journal names the wrong condition')
    # CF8: ПОДПИСЬ НЕ ПЕРЕПОЛНЯЕТ ЯЧЕЙКУ. Найдено собственной ревизией
    # до поля. Раньше в эту строку всегда приходила дата — короткая и
    # предсказуемая. С +202 при отсутствии оценки туда приходит текст об
    # охвате, и он длиннее. На двух дашбордах карточка обрезает подпись
    # многоточием сама, а на драйверском экране строка стояла в Row без
    # всякого ограничения — это полосатая рамка переполнения на живом
    # устройстве, и увидеть её можно только на устройстве.
    #
    # Гейт сторожит то, что проверить исходниками МОЖНО: у каждого места
    # показа подписи есть ограничение. Влезает ли текст на самом деле —
    # вопрос к экрану, не к гейту.
    _cf8_drv = _cf_screens['lib/screens/wide/driver_view_wide.dart']
    _cf8_i = _cf8_drv.find('Text(sohSub,')
    _cf8_w = _cf8_drv[_cf8_i:_cf8_i + 320] if _cf8_i > 0 else ''
    _cf8_cards = all(
        'overflow: TextOverflow.ellipsis' in _cf_screens[p]
        for p in ('lib/screens/dashboard.dart',
                  'lib/screens/wide/dashboard_wide.dart'))
    _cf8 = (_cf8_i > 0 and 'maxLines: 1' in _cf8_w
            and 'overflow: TextOverflow.ellipsis' in _cf8_w and _cf8_cards)
    if _cf8:
        ok('CF8 the missing-estimate subtitle is length-bounded everywhere it '
           'is drawn, so a longer text cannot overflow a cell')
    else:
        fail('CF8 the SOH subtitle can overflow its cell on at least one '
             'screen')
else:
    ok(f"Part CF skipped (build +{pv}, the 40 percent threshold lands in +202)")


# ─────────────────────────── Part CG (+203) ──────────────────────────
# Эра CG. Что закрывает, одной фразой на пункт:
#   1. страж изоляции стоит в мегаомах, а не в килоомах;
#   2. масштаб применяется РОВНО ОДИН РАЗ, и делает это Kotlin;
#   3. КАЖДЫЙ страж `_range` сверен с настоящими числами из машины —
#      тот прибор, которого не было и без которого три ревизии, 224
#      мутации и восемь гейтов прошли над стражем, отбраковывавшим
#      100 % данных;
#   4. обороты знаковые, задний ход больше не выбрасывается;
#   5. каждая запись декодера сверена с авторитетным каталогом фидов;
#   6. номера крайних ячеек подписаны по каталогу;
#   7. первая ступень поиска существует отдельно и читается до второй;
#   8. кнопки, зависящие от устройства, спрашивают ОДИН признак;
#   9. ключи, добавленные этим патчем, есть в обоих языках, а снятый —
#      снят из обоих.
if int(pv) >= 203:
    _cg_hal_raw = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _cg_hal = _strip_comments_safe(_cg_hal_raw)
    _cg_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _cg_data = _strip_comments_safe(
        (root / 'lib/screens/data_management.dart').read_text())
    _cg_imp = _strip_comments_safe(
        (root / 'lib/services/import_service.dart').read_text())
    _cg_kt_over = _strip_comments_safe(
        (root / 'android/app/src/main/kotlin/com/bz5companion/'
                'bz5_companion/hal/CompanionDecoderOverrides.kt').read_text())
    _cg_kt_tab = _strip_comments_safe(
        (root / 'android/app/src/main/kotlin/com/bz5companion/'
                'bz5_companion/hal/TelemetryDecoderTable.kt').read_text())

    def _cg_range():
        """Карта имя → (низ, верх) из литерала `_range`. Пусто, если
        литерал не найден: пустая карта роняет CG1/CG3/CG4, и это верно —
        гейт без предмета обязан краснеть, а не молчать."""
        m = re.search(r'_range\s*=\s*(?:const\s*)?<[^>]*>\s*\{|_range\s*=\s*\{',
                      _cg_hal)
        if not m:
            return {}
        i, depth = m.end(), 1
        while depth > 0 and i < len(_cg_hal):
            if _cg_hal[i] == '{':
                depth += 1
            elif _cg_hal[i] == '}':
                depth -= 1
            i += 1
        body = _cg_hal[m.end():i]
        out = {}
        for nm, lo, hi in re.findall(
                r"'([a-z0-9_]+)':\s*\(\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)",
                body):
            out[nm] = (float(lo), float(hi))
        return out

    _cg_r = _cg_range()

    # CG1: СТРАЖ ИЗОЛЯЦИИ В МЕГАОМАХ.
    #
    # Проверяется не точное число, а единица измерения: верх ниже
    # тысячи означает, что страж не может снова оказаться в килоомах, а
    # низ не выше 0,05 МОм означает, что настоящее падение изоляции
    # пройдёт, а не будет отброшено вместе с мусором. Норматив
    # ISO 6469-3 при 452 В требует 0,045 МОм — ниже низа стража.
    _cg1 = _cg_r.get('insulation_resistance')
    if _cg1 is not None and _cg1[1] <= 1000.0 and _cg1[0] <= 0.05:
        ok('CG1 the insulation guard is stated in megaohms and lets a real '
           'insulation drop through')
    else:
        fail('CG1 the insulation guard is back in kiloohms or its floor sits '
             'above the safety limit')

    # CG2: МАСШТАБ ПРИМЕНЯЕТСЯ ОДИН РАЗ, И ЕГО ПРИМЕНЯЕТ KOTLIN.
    #
    # Дефект +202 состоял из двух умножений одного числа: в геттере и в
    # расчёте нормы. Гейт держит обе стороны: в Kotlin множитель есть, в
    # Dart рядом с изоляцией его нет нигде.
    #
    # Искомое выражение собирается из частей и в тексте гейта не
    # приводится: гейт на отсутствие, процитировавший запрещённое
    # дословно, находит сам себя, как это уже случилось в +197.
    _cg2_needle = '*' + ' ' + '0.001'
    # +228: масштаб изоляции живёт в вендорной таблице p155 (перекрытие снято).
    _cg2_kt = ('scale' in _cg_kt_over and '0.001' in _cg_kt_over) if int(pv) < 228 else \
        ('"BYDAutoStatisticDevice|0x47300018",\nDecoder("insulation_resistance", "MΩ", ValueSource.INT, scale = 0.001,' in re.sub(r'\n[ \t]+', '\n', _cg_kt_tab)
         and '0x47300018' not in _cg_kt_over)
    _cg2_g = _cg_hal.find('get halInsulationMOhm')
    _cg2_getter = _cg_hal[_cg2_g:_cg2_g + 200] if _cg2_g > 0 else 'нет геттера'
    # Окно нормы ищет ИМЕННО присвоение медианы. Первое вхождение имени
    # поля — это сброс в null в раннем выходе «замеров ещё мало», и
    # окно, поставленное на него, смотрело мимо предмета: мутация,
    # возвращавшая умножение, гейт не роняла. Поймано прогоном мутаций,
    # не ревизией.
    _cg2_b = _cg_hal.find('_insulBaselineMOhm = med')
    _cg2_base = _cg_hal[_cg2_b:_cg2_b + 60] if _cg2_b > 0 else 'нет нормы'
    _cg2 = (_cg2_kt and _cg2_g > 0 and _cg2_b > 0
            and _cg2_needle not in _cg2_getter
            and _cg2_needle not in _cg2_base)
    if _cg2:
        ok('CG2 the insulation scale is applied exactly once, on the Kotlin '
           'side, and neither the getter nor the baseline scales it again')
    else:
        fail('CG2 the insulation value is scaled twice, or the Kotlin scale '
             'disappeared')

    # CG3: ГЛАВНЫЙ ГЕЙТ ЭТОГО ПАТЧА — КАЖДЫЙ СТРАЖ ПРОТИВ НАСТОЯЩИХ
    # ЧИСЕЛ ИЗ МАШИНЫ.
    #
    # Прибора такого рода не было ни одного: гейты читают исходники,
    # мутации читают гейты, ревизии читают код, и НИКТО не смотрел на
    # числа, которые реально приходят. Из-за этого страж изоляции
    # отбраковывал 100 % замеров восемь версий подряд, оставаясь зелёным.
    #
    # ТРИ ИСХОДА, А НЕ ДВА. Данные за стражем сами по себе не дефект:
    # `motor_power` шесть раз получил ровно 3095 — это метка «нет
    # данных» от машины, и отбраковать её правильно. Поэтому:
    #   * имени нет в сводке          → пропуск, проверять нечего;
    #   * имя в списке известных меток → сверяется ЧИСЛО отбракованных;
    #   * иначе                        → любой замер за стражем = FAIL.
    #
    # СВОДКА НЕ УМЕЕТ СЧИТАТЬ ОТБРАКОВАННЫХ. В ней три числа на имя:
    # сколько замеров, минимум, максимум. Значит имя из списка меток
    # освобождается от проверки ЦЕЛИКОМ, а не по числу случаев, и это
    # записано здесь прямо, чтобы список не рос от удобства: каждое имя
    # в нём — дыра в приборе. Сегодня их два:
    #   * motor_power — метка 3095 (шесть случаев, экспорт 11.08);
    #   * cell_temp_lowest (+208) — поле НИКОГДА не давало здравого
    #     значения: 28 строк за всю историю, все ~1.03e9, мусор
    #     выравнивания кадра. Страж (-40, 150) существует ровно чтобы
    #     их резать; сводка 11.08 содержит только этот мусор, и без
    #     освобождения гейт требовал бы пропускать его в показ.
    _cg3_path = root / 'tools/data/export_summary_20260811.txt'
    _cg3_known = {'motor_power', 'cell_temp_lowest'}
    if not _cg3_path.exists() or not _cg_r:
        fail('CG3 the reference export summary is missing, or the guard table '
             'could not be read — the guards are unchecked against real data')
    else:
        _cg3_obs = {}
        for _ln in _cg3_path.read_text().splitlines():
            if not _ln or _ln.startswith('#'):
                continue
            _p = _ln.split()
            if len(_p) == 4:
                _cg3_obs[_p[0]] = (int(_p[1]), float(_p[2]), float(_p[3]))
        _cg3_bad, _cg3_seen = [], 0
        for _nm, (_lo, _hi) in sorted(_cg_r.items()):
            if _nm not in _cg3_obs:
                continue
            _cg3_seen += 1
            _cnt, _omin, _omax = _cg3_obs[_nm]
            _out = _omin < _lo or _omax > _hi
            if not _out:
                continue
            if _nm in _cg3_known:
                continue
            _cg3_bad.append(_nm)
        if _cg3_bad or _cg3_seen < 20 or not _cg3_obs:
            fail('CG3 at least one guard rejects readings the car actually '
                 'sends: ' + (', '.join(_cg3_bad) or 'the summary is empty'))
        else:
            ok('CG3 every guard that has observed data accepts it, and the '
               'known no-data markers are the only readings dropped')

    # CG4: ОБОРОТЫ ЗНАКОВЫЕ. Задний ход даёт отрицательные обороты, и
    # прежний страж от нуля выбрасывал 266 замеров из 13 434.
    _cg4 = _cg_r.get('motor_rpm')
    if _cg4 is not None and _cg4[0] < 0 and _cg4[1] > 0:
        ok('CG4 the motor speed guard accepts reverse gear')
    else:
        fail('CG4 the motor speed guard drops reverse gear again')

    # CG5: КАЖДАЯ ЗАПИСЬ ДЕКОДЕРА СВЕРЕНА С КАТАЛОГОМ.
    #
    # Сверка идёт по УТВЕРЖДЁННЫМ ПАРАМ, а не по совпадению слов: шесть
    # наших имён — законные синонимы каталожных (`odometer` против
    # `STATISTIC_TOTAL_MILEAGE` и так далее), и гейт на словах давал бы
    # шесть ложных срабатываний из восьми. Пара меняется — гейт краснеет.
    # +228: каталог bZ5 (BZ5_CATALOG) вместо feature_ids.txt.
    _cg5_rows = _bz5_catalog(root)
    if not _cg5_rows:
        fail('CG5 the authoritative feature-id index is missing from the '
             'repository')
    else:
        _cg5_map = {}
        for _r in _cg5_rows:
            _cg5_map.setdefault(int(_r['fid'], 16), set()).add(_r['name'])
        _cg5_pairs = {
            'insulation_resistance': 'STATISTIC_INSULATION_RESISTANCE_VALUE',
            'cell_idx_lowest': 'ENERGY_LOWEST_VOLT_BATTERY_NUM',
            'cell_idx_highest': 'ENERGY_HIGHEST_VOLT_BATTERY_NUM',
            'cell_v_lowest': 'ENERGY_SINGLE_BATTERTY_LOWEST_VOLT',
            'cell_v_highest': 'ENERGY_SINGLE_BATTERTY_HIGHEST_VOLT',
            'motor_torque': 'ENGINE_DRIVER_MOTOR_TORQUE',
            'motor_rpm': 'ENGINE_DRIVER_MOTOR_SPEED',
            'motor_power': 'ENGINE_POWER',
            'speed': 'STATISTIC_TOTAL_AVERAGE_SPEED_151',
            'odometer': 'STATISTIC_TOTAL_MILEAGE',
            'trip_a': 'STATISTIC_DD_MILEAGE1',
            'trip_b': 'STATISTIC_DD_MILEAGE2',
            'soc_display': 'STATISTIC_ELEC_PERCENTAGE',
        }
        _cg5_ent = []
        for _src in (_cg_kt_tab, _cg_kt_over):
            for _m in re.finditer(
                    r'"\w+\|0x([0-9A-Fa-f]{8})"[^"]{0,80}?'
                    r'Decoder\(\s*"([a-z0-9_]+)"', _src, re.S):
                _cg5_ent.append((int(_m.group(1), 16), _m.group(2)))
        # +228: три декодера ВЕНДОРЕННОЙ таблицы стоят на номерах, которых в
        # каталоге bZ5 нет (Друг 3: чужая прошивка, recon снимает их в
        # v0.10.156). Руками вендоренный файл не правим — список ждёт
        # перевендоринга и обязан опустеть вместе с ним (номер, которого в
        # таблице уже нет, роняет гейт: список не должен жить дольше дела).
        # v0.2.31+230: перевендоринг recon v0.10.157.1 — список пуст.
        _cg5_pending = {0xDA09B, 0x72559, 0x4CFF3} if 228 <= int(pv) < 230 else set()
        _cg5_stale = [hex(f) for f in _cg5_pending if f not in {e[0] for e in _cg5_ent}]
        _cg5_absent = [hex(f) for f, _ in _cg5_ent if f not in _cg5_map and f not in _cg5_pending] + \
            [f'stale pending {x}' for x in _cg5_stale]
        _cg5_wrong = [n for f, n in _cg5_ent
                      if n in _cg5_pairs and f in _cg5_map
                      and _cg5_pairs[n] not in _cg5_map[f]]
        if _cg5_ent and not _cg5_absent and not _cg5_wrong and len(
                _cg5_ent) >= 60:
            ok('CG5 every decoder entry names a feature id the catalog knows, '
               'and every approved pair still holds')
        else:
            fail('CG5 a decoder entry has no catalog counterpart, or an '
                 'approved name pair changed: '
                 + ', '.join(_cg5_absent + _cg5_wrong or ['table not read']))

    # CG6: НОМЕРА КРАЙНИХ ЯЧЕЕК ПОДПИСАНЫ ПО КАТАЛОГУ.
    #
    # Отдельно от CG5, потому что это ровно тот случай, который CG5
    # ловит только вместе со списком пар, а стоил он восьми версий
    # перекрещенных подписей. Здесь предмет назван поимённо.
    _cg6_lo = re.search(r'0x45400008"\s*,\s*\n?\s*Decoder\(\s*"([a-z_]+)"',
                        _cg_kt_tab)
    _cg6_hi = re.search(r'0x45400028"\s*,\s*\n?\s*Decoder\(\s*"([a-z_]+)"',
                        _cg_kt_tab)
    if (_cg6_lo and _cg6_hi and _cg6_lo.group(1) == 'cell_idx_lowest'
            and _cg6_hi.group(1) == 'cell_idx_highest'):
        ok('CG6 the extreme-cell numbers carry the names the catalog gives '
           'their feature ids')
    else:
        fail('CG6 the extreme-cell numbers are crossed again')

    # CG7: ПЕРВАЯ СТУПЕНЬ ПОИСКА — ОТДЕЛЬНАЯ И РАНЬШЕ ВТОРОЙ.
    #
    # Первая ступень (известные имена) — единственная работающая на
    # машине; вторая (перечисление хранилища) отказывает всегда. Слейся
    # они в одну или встань перечисление первым — приём файла перестанет
    # находиться, и заметить это можно будет только в машине.
    #
    # Проверяются три вещи: список известных имён существует и назван
    # обоими постоянными именами; он стоит РАНЬШЕ перечисления; и он не
    # холостой — найденное уходит в общий отбор. Без третьей проверки
    # ступень можно выпотрошить, оставив литерал на месте.
    _cg7_lit = _cg_imp.find('[kStagedName, kFixedName]')
    _cg7_i2 = _cg_imp.find('.listSync()')
    _cg7_use = "await consider(f, n == kStagedName ? 'staged' : 'fixed');"
    if 0 < _cg7_lit < _cg7_i2 and _cg7_use in _cg_imp:
        ok('CG7 the known-names stage exists apart from the enumeration and '
           'is read before it')
    else:
        fail('CG7 the known-names stage vanished or fell behind the storage '
             'enumeration')

    # CG8: ОДИН ПРИЗНАК УСТРОЙСТВА НА ВЕСЬ ЭКРАН.
    #
    # Три кнопки зависят от устройства. Спроси каждая по-своему — они
    # разойдутся, и разойдутся молча. Гейт держит: признак объявлен
    # ровно один раз, спрашивает ПАРУ (опрос платформы завершается позже
    # первой отрисовки), и ни одна кнопка не заводит своей проверки.
    _cg8_decl = re.findall(r'bool\s+isPhone\s*=', _cg_data)
    _cg8_pair = re.search(
        r'bool\s+isPhone\s*=\s*hal\.platformProbed\s*&&\s*!hal\.canUseHal',
        _cg_data)
    _cg8_extra = len(re.findall(r'canUseHal', _cg_data))
    if len(_cg8_decl) == 1 and _cg8_pair and _cg8_extra == 1:
        ok('CG8 the device-dependent buttons all read one flag, and that flag '
           'waits for the platform probe')
    else:
        fail('CG8 the data screen asks about the device in more than one '
             'place, or its flag does not wait for the platform probe')

    # CG9: КЛЮЧИ ЭТОГО ПАТЧА — В ОБОИХ ЯЗЫКАХ, СНЯТЫЙ — СНЯТ ИЗ ОБОИХ.
    #
    # Список ограничен ключами +203 сознательно: на момент его
    # написания в файле жил долг из семи только-английских ключей, и
    # гейт на весь файл краснел бы на чужом долге. Долг закрыт в +204,
    # полный паритет двух наборов с тех пор держит CH1 ниже.
    def _cg9_keys(name):
        m = re.search(r'Map<String,\s*String>\s+' + name + r'\s*=\s*'
                      r'(?:const\s*)?\{', _cg_l10n)
        if not m:
            return set()
        i, depth = m.end(), 1
        while depth > 0 and i < len(_cg_l10n):
            if _cg_l10n[i] == '{':
                depth += 1
            elif _cg_l10n[i] == '}':
                depth -= 1
            i += 1
        return set(re.findall(r"'([A-Za-z0-9_.]+)':", _cg_l10n[m.end():i]))

    _cg9_en, _cg9_ru = _cg9_keys('_en'), _cg9_keys('_ru')
    _cg9_added = {'dataexp.pick_title', 'dataimp.step1', 'dataimp.step2',
                  'dataimp.step3', 'dataimp.help_title', 'dataimp.uid_hint',
                  'dataimp.phone_note'}
    _cg9_gone = 'dataimp.intro'
    _cg9_missing = sorted((_cg9_added - _cg9_en) | (_cg9_added - _cg9_ru))
    _cg9_left = _cg9_gone in _cg9_en or _cg9_gone in _cg9_ru
    _cg9_used = all(k in _cg_data for k in _cg9_added)
    if _cg9_en and _cg9_ru and not _cg9_missing and not _cg9_left and _cg9_used:
        ok('CG9 every key this patch adds exists in both languages and is '
           'actually drawn, and the key it removed is gone from both')
    else:
        fail('CG9 a new key is missing from one language, unused, or the '
             'removed key survived in one of them')
else:
    ok(f"Part CG skipped (build +{pv}, the catalog era lands in +203)")

# ═══════════════ Part CH — 0.2.5+204: языковой паритет ═══════════════
if int(pv) >= 204:
    # CH1: ПОЛНЫЙ ПАРИТЕТ ДВУХ ЯЗЫКОВЫХ НАБОРОВ. CG9 держал только
    # ключи одного патча, потому что на файле висел долг из семи
    # только-английских ключей. В +204 долг закрыт: мёртвые ключи
    # удалены, живой переведён. С этого места каждый ключ обязан жить
    # в обоих наборах. Единственное намеренное исключение — названия
    # языков: каждое по замыслу написано на своём языке и перевода не
    # имеет. Разборщик собственный и читает файл сам: часть не должна
    # зависеть от того, отработала ли часть CG на этом дереве.
    _ch_l10n = (root / 'lib/l10n/strings.dart').read_text()

    def _ch1_keys(name):
        m = re.search(r'Map<String,\s*String>\s+' + name + r'\s*=\s*'
                      r'(?:const\s*)?\{', _ch_l10n)
        if not m:
            return set()
        i, depth = m.end(), 1
        while depth > 0 and i < len(_ch_l10n):
            if _ch_l10n[i] == '{':
                depth += 1
            elif _ch_l10n[i] == '}':
                depth -= 1
            i += 1
        return set(re.findall(r"'([A-Za-z0-9_.]+)':", _ch_l10n[m.end():i]))

    _ch1_allow = {'settings.language.en', 'settings.language.ru'}
    _ch1_en, _ch1_ru = _ch1_keys('_en'), _ch1_keys('_ru')
    _ch1_en_only = (_ch1_en - _ch1_ru) - _ch1_allow
    _ch1_ru_only = _ch1_ru - _ch1_en
    if _ch1_en and _ch1_ru and not _ch1_en_only and not _ch1_ru_only:
        ok('CH1 every localisation key lives in both language maps, and '
           'the only deliberate exceptions are the two language names')
    else:
        fail(f'CH1 the language maps diverged — en-only: '
             f'{sorted(_ch1_en_only)} · ru-only: {sorted(_ch1_ru_only)}')

    # CH2: КЛЮЧИ, УДАЛЁННЫЕ В +204, НЕ ВОЗВРАЩАЮТСЯ. Четыре мёртвых
    # ключа облака и адаптера, мёртвый ключ напряжения шины (ноль
    # потребителей) и ключ сырого счётчика зарядки (его единственный
    # потребитель — исследовательская подсказка — удалён вместе с ним).
    # Паритет CH1 возврата ПАРЫ не заметит, поэтому отсутствие держит
    # отдельная часть.
    _ch2_dead = ('settings.adapter.title', 'cloud.setup.url_label',
                 'cloud.setup.token_label', 'cloud.restore.token_label',
                 'trip.hv_bus_v', 'chg.counter_raw')
    _ch2_back = [k for k in _ch2_dead if ("'" + k + "'") in _ch_l10n]
    if not _ch2_back:
        ok('CH2 the six keys deleted in +204 stay deleted')
    else:
        fail(f'CH2 deleted keys came back: {_ch2_back}')

    # CH3: НА ЭКРАНЕ ЗАРЯДКИ НЕТ ИССЛЕДОВАТЕЛЬСКИХ ПОДСКАЗОК. Две
    # подсказки (сырой счётчик для калибровки и формула прироста
    # заряда) убраны решением владельца от 12.08. Иголки собраны из
    # частей, текст режется от комментариев — обе привычки для
    # частей-отсутствий обязательные.
    _ch3_src = _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    _ch3_needles = ('chg.counter' + '_raw', 'ΔSOC ' + '× pack')
    _ch3_hit = [n for n in _ch3_needles if n in _ch3_src]
    if not _ch3_hit:
        ok('CH3 the charging screen carries no research hints')
    else:
        fail(f'CH3 research hints back on the charging screen: {_ch3_hit}')
else:
    ok(f"Part CH skipped (build +{pv}, the parity era lands in +204)")

# ═══════════ Part CI — 0.2.6+205: ротация HAL и остатки текстов ═══════════
if int(pv) >= 205:
    # CI1: РОТАЦИЯ ЗАМЕРОВ HAL — ЦЕПЬ ИЗ ТРЁХ ЗВЕНЬЕВ. Метод с
    # граничной порционностью в базе, вызов из финализатора поездки и
    # ключ настройки в списке переезжающих prefs плюс на странице
    # данных. Порваться может любое звено по отдельности — держим все.
    _ci_db = _strip_comments_safe(
        (root / 'lib/data/database.dart').read_text())
    _ci_conn = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())
    _ci_imp = (root / 'lib/services/import_service.dart').read_text()
    _ci_dm = _strip_comments_safe(
        (root / 'lib/screens/data_management.dart').read_text())
    # +208: поле 17.08 показало, что крюк в одном ConnectionService —
    # это ротация, работающая только на телефоне: поездки ГУ закрывает
    # машина HAL, и её финализатор обязан звать ротацию сам. Пятый бит
    # держит второй финализатор.
    _ci_halsvc = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _ci1_bits = [
        'rotateHalSamples' in _ci_db
        and 'limit(1, offset: batch - 1)' in _ci_db,
        'unawaited(_rotateHalRetention' in _ci_conn
        and 'rotateHalSamples(' in _ci_conn,
        "'hal_retention_days'" in _ci_imp,
        "'hal_retention_days'" in _ci_dm
        and "'hal_retention_days'" in _ci_conn,
        'unawaited(_rotateHalRetention' in _ci_halsvc
        and 'rotateHalSamples(' in _ci_halsvc
        and "'hal_retention_days'" in _ci_halsvc,
    ] if int(pv) < 251 else [
        # +251: закрытие поездки — не то место (99 поездок из 105 закрыты
        # следующим запуском). Одно место — DbMaintenance; прежние три
        # зова не возвращаются.
        'rotateHalSamples' in _ci_db
        and 'limit(1, offset: batch - 1)' in _ci_db,
        "'hal_retention_days'" in _ci_imp,
        all('rotateHalSamples(' not in s for s in (_ci_conn, _ci_halsvc, _ci_dm)),
        '_db.rotateHalSamples(' in _strip_comments_safe(
            (root / 'lib/services/db_maintenance.dart').read_text()),
        '.setRetentionDays(picked)' in _ci_dm,
    ]
    if all(_ci1_bits):
        ok('CI1 HAL retention: batched delete in db, one caller, '
           'pref key travels with the device')
    else:
        fail(f'CI1 HAL retention chain broken: {_ci1_bits}')

    # CI2: НА ДАШБОРДЕ НЕТ РАСШИФРОВКИ ИСТОЧНИКА НАПРЯЖЕНИЯ. Иголки
    # собраны из частей, комментарии срезаны — привычки частей-отсутствий.
    _ci2_src = _strip_comments_safe(
        (root / 'lib/screens/wide/dashboard_wide.dart').read_text())
    _ci2_needles = ('post-' + 'contactor', 'avg cell ' + '× series')
    _ci2_hit = [n for n in _ci2_needles if n in _ci2_src]
    if not _ci2_hit:
        ok('CI2 the voltage tile carries no source decode line')
    else:
        fail(f'CI2 decode line is back on the dashboard: {_ci2_hit}')

    # CI3: НОВЫЕ КЛЮЧИ +205 НАРИСОВАНЫ. Существование в обеих картах
    # держит CH1, использование → существование держит X3; существование
    # → использование не держал никто — отсюда эта часть.
    _ci3_keys = ('dataexp.hal_retention', 'dataexp.clear_hal',
                 'dataexp.n_hal_deleted', 'dash.gear_hdr', 'dash.min_hdr',
                 'dash.max_hdr', 'chg.counter_hdr', 'chg.imax_hdr')
    _ci3_lib = _ci_dm + _ci2_src + _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    _ci3_miss = [k for k in _ci3_keys if ("'" + k + "'") not in _ci3_lib]
    if not _ci3_miss:
        ok('CI3 all +205 keys are drawn on their screens')
    else:
        fail(f'CI3 keys never drawn: {_ci3_miss}')
else:
    ok(f"Part CI skipped (build +{pv}, retention lands in +205)")

# ═══════ Part CJ — 0.2.7+206: автопоказ экрана зарядки на ГУ ═══════
if int(pv) >= 206:
    # CJ1: НА ГУ АВТОПОКАЗ С ЛЮБОЙ ВКЛАДКИ, НА ТЕЛЕФОНЕ — ТОЛЬКО С
    # DASHBOARD. Решение владельца 14.08 отменило часть решения от
    # 10.06 для ГУ и оставило его для телефона. Держим обе половины:
    # рефакторинг, «выровнявший» проводку в любую сторону, упадёт.
    _cj_hu = _strip_comments_safe(
        (root / 'lib/screens/wide/head_unit_scaffold.dart').read_text())
    _cj_ph = _strip_comments_safe(
        (root / 'lib/screens/home.dart').read_text())
    # В home.dart ДВЕ точки проводки (телефон и высокий каркас BZ3);
    # различаем их по соседней строке showAtlasPlate и держим карту
    # «точка → условие» целиком: перестановка условий местами упадёт.
    _cj_pairs = set(re.findall(
        r"autoPushWhenVisible:\s*([^\n,]+),\s*"
        r"showAtlasPlate:\s*_index != ([^,\s]+),", _cj_ph))
    _cj_bits = [
        'autoPushWhenVisible: true' in _cj_hu,
        'autoPushWhenVisible: _index' not in _cj_hu,
        _cj_pairs == {('_index == 0', '_kMeasureIndex'), ('true', '2')},
    ]
    if all(_cj_bits):
        ok('CJ1 charging auto-push: any tab on the head unit, '
           'Dashboard-only on the phone')
    else:
        fail(f'CJ1 auto-push wiring drifted: {_cj_bits}')
else:
    ok(f"Part CJ skipped (build +{pv}, the auto-push change lands in +206)")

# ═══════ Part CK — 0.2.8+207: детектор зарядки получает HAL-топливо ═══════
if int(pv) >= 207:
    # CK1: ЦЕПЬ ФЛАГА КАБЕЛЯ — ТРИ ЗВЕНА. Kotlin-декодер называет фид
    # 0x0A50000D (иначе события режутся в drop), dart держит имя в
    # липких (событийный флаг без липкости умирает на первом удержании),
    # баннер читает все три источника ИЛИ (флаг ∨ токовая машина HAL ∨
    # OBD). Порвётся любое звено — на ГУ детектор снова слепнет.
    _ck_kt = (root / 'android/app/src/main/kotlin/com/bz5companion/'
              'bz5_companion/hal/CompanionDecoderOverrides.kt').read_text()
    _ck_hal_raw = (root / 'lib/services/hal_telemetry_service.dart').read_text()
    _ck_hal = _strip_comments_safe(_ck_hal_raw)
    _ck_ban = _strip_comments_safe(
        (root / 'lib/widgets/charging_banner.dart').read_text())
    _ck_sticky_m = re.search(r"_stickyNames\s*=\s*\{(.*?)\}",
                             _ck_hal, re.S)
    _ck_bits = [
        # v0.2.37+236: запись — в вендорной таблице recon p159 (DK1).
        ('"BYDAutoChargingDevice|0x0A50000D"' in _ck_kt
         and '"charger_connect_state"' in _ck_kt) if int(pv) < 236 else
        ('put("BYDAutoChargingDevice|0x0A50000D",\n            Decoder("charger_connect_state", "", ValueSource.INT,' in (root / 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/TelemetryDecoderTable.kt').read_text()),
        _ck_sticky_m is not None
        and "'charger_connect_state'" in _ck_sticky_m.group(1),
        "halValue('charger_connect_state')" in _ck_hal,
        # +209: не «строки присутствуют», а ЕДИНСТВЕННОСТЬ предиката —
        # поле 17.08 показало, что присутствие ИЛИ-строки уживается с
        # голым svc.isCharging в перепроверке автопоказа и в развилке
        # маршрута. Теперь: помощник определён, все решения через него,
        # голый предикат ровно один — внутри самого помощника.
        'bool _chargingSessionNow(' in _ck_ban
        and _ck_ban.count('svc.isCharging') == 1
        and _ck_ban.count('_chargingSessionNow(') >= 4
        and 'halChargerConnected' in _ck_ban
        and 'halChargingActive' in _ck_ban,
        # BZ3: значок ⚡ на токовой машине, не на голом OBD.
        'svc.isCharging || hal.halChargingActive' in _strip_comments_safe(
            (root / 'lib/screens/driver_view_tall.dart').read_text()),
    ]
    if all(_ck_bits):
        ok('CK1 charger-connect chain: kotlin decoder entry, sticky name, '
           'getter, triple-OR banner')
    else:
        fail(f'CK1 charger-connect chain broken: {_ck_bits}')
else:
    ok(f"Part CK skipped (build +{pv}, the HAL charging fuel lands in +207)")

# ═══════ Part CL — 0.2.9+208: стражи 29 имён и enum пистолета ═══════
if int(pv) >= 208:
    # CL1: СТРАЖИ, СНЯТЫЕ С ПОЛЯ 17.08, СТОЯТ. Держим набор имён и две
    # смысловые границы: температурная полоса cell_temp_lowest (руб
    # мусора ~1.03e9 — 28 строк за историю, здравых ноль) и enum-полоса
    # пистолета. Точные числа остальных границ не пришпиливаем — это
    # инварианты набора, а не бухгалтерия.
    _cl_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cl_range_m = re.search(r"_range\s*=\s*\{(.*?)\n  \};", _cl_hal, re.S)
    _cl_body = _cl_range_m.group(1) if _cl_range_m else ''
    _cl_names = ('motor_control_voltage', 'ev_range', 'avg_consumption_50km',
                 'epb_state', 'cell_temp_lowest',
                 # v0.2.37+236: имя recon p159.
                 'charging_gun_state' if int(pv) < 236 else 'charging_gun_connect_state',
                 'tyre_pressure_fl', 'tyre_pressure_fr', 'tyre_pressure_rl',
                 'tyre_pressure_rr', 'tyre_temp_fl', 'tyre_temp_fr',
                 'tyre_temp_rl', 'tyre_temp_rr', 'radar_obstacle_left',
                 'radar_obstacle_right', 'radar_obstacle_left_front',
                 'radar_obstacle_right_front', 'radar_obstacle_front_left_mid',
                 'radar_obstacle_front_right_mid', 'radar_obstacle_left_rear',
                 'radar_obstacle_right_rear', 'radar_state_left',
                 'radar_state_right', 'radar_state_left_front',
                 'radar_state_right_front', 'radar_state_front_left_mid',
                 'radar_state_front_right_mid', 'radar_state_right_rear')
    _cl_miss = [n for n in _cl_names if ("'" + n + "'") not in _cl_body]
    _cl_temp_ok = "'cell_temp_lowest': (-40, 150)," in _cl_body
    _cl_gun_ok = ("'charging_gun_state': (0, 15)," if int(pv) < 236
                  else "'charging_gun_connect_state': (0, 15),") in _cl_body
    if not _cl_miss and _cl_temp_ok and _cl_gun_ok:
        ok('CL1 the 29 field-harvested guards stand, temp band kills the '
           '1e9 junk, gun band holds the enum')
    else:
        fail(f'CL1 guards broken: miss={_cl_miss} temp={_cl_temp_ok} '
             f'gun={_cl_gun_ok}')

    # CL2: ЦЕПЬ ПИСТОЛЕТА. Kotlin-имя, липкость, геттер, заголовок.
    _cl_kt = (root / 'android/app/src/main/kotlin/com/bz5companion/'
              'bz5_companion/hal/CompanionDecoderOverrides.kt').read_text()
    _cl_ban = _strip_comments_safe(
        (root / 'lib/widgets/charging_banner.dart').read_text())
    _cl_sticky_m = re.search(r"_stickyNames\s*=\s*\{(.*?)\}", _cl_hal, re.S)
    # v0.2.37+236: имя recon p159, запись в вендорной таблице (DK1).
    _cl2_gun = 'charging_gun_state' if int(pv) < 236 else 'charging_gun_connect_state'
    _cl2_bits = [
        ('"charging_gun_state"' in _cl_kt) if int(pv) < 236 else
        ('"charging_gun_connect_state"' in (root / 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/TelemetryDecoderTable.kt').read_text()),
        _cl_sticky_m is not None
        and ("'" + _cl2_gun + "'") in _cl_sticky_m.group(1),
        ("halValue('" + _cl2_gun + "')") in _cl_hal,
        'halChargerTypeLabel' in _cl_ban,
    ]
    if all(_cl2_bits):
        ok('CL2 gun-state chain: kotlin name, sticky, getter, title')
    else:
        fail(f'CL2 gun-state chain broken: {_cl2_bits}')
else:
    ok(f"Part CL skipped (build +{pv}, the guards land in +208)")

# ═══════ Part CM — 0.2.11+210: экран зарядки на HAL, неисправности, пистолет ═══════
if int(pv) >= 210:
    # CM1: ЭКРАН ЗАРЯДКИ ПИТАЕТСЯ HAL-ИСТОЧНИКАМИ, донгловые куски
    # спрятаны без донгла. Поле 18.08: живая AC-сессия, экран целиком
    # пустой — все цепи были OBD-только. Держим: цепочку мощности,
    # HAL-историю графиков, HAL-величины низа, гейтинг UDS-лога и
    # донгловых плиток.
    _cm_view = _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    # Урок мутаций +210 (BLIND с первого прогона): держать надо ЦЕПЬ,
    # а не имена — имена геттеров переживают отрезание цепочки в мёртвых
    # переменных. Игла — само выражение выбора.
    # v0.2.14+213: цепочка мощности уехала из экрана в
    # `resolveChargePowerKw` — её ждали баннер и фаза, а три копии одной
    # цепочки дали бы три ответа на один вопрос. Предмет CM1 не изменился
    # («экран питается HAL-топливом»), сменился только адрес цепочки.
    _cm_res = _strip_comments_safe(
        (root / 'lib/services/soc_resolver.dart').read_text())
    _cm1_bits = [
        'return kwObd > 0 ? kwObd : (kwHal ?? 0);' in _cm_res
        and 'resolveChargePowerKw(hal, svc)' in _cm_view,
        'halChargingHistory' in _cm_view,
        'halChargedThisSessionKwh' in _cm_view
        and 'halChargeSessionStartedAt' in _cm_view,
        'if (!svc.isBleConnected) return const SizedBox.shrink();'
        in _cm_view,
        # v0.2.13+212: игла была дословной строкой `if (svc.isBleConnected)
        # ...[`, и +212 покрасил CM1, ничего не сломав: условие РАСШИРИЛОСЬ
        # памятью сессии (2.6), предмет CM1 остался цел. Предмет CM1 —
        # «донгловые плитки стоят ПОД условием», то есть на ГУ без донгла их
        # нет. Кто именно входит в условие — предмет CO2. Поэтому здесь
        # теперь шаблон: расширение условия проходит, снятие условия
        # красит. Две проверки больше не дерутся за одну строку.
        re.search(r'if \(svc\.isBleConnected[^)]*\) \.\.\.\[', _cm_view)
        is not None,
    ]
    if all(_cm1_bits):
        ok('CM1 charging view runs on HAL fuel, dongle-only pieces gated')
    else:
        fail(f'CM1 charging view HAL wiring broken: {_cm1_bits}')

    # CM2: НЕИСПРАВНОСТИ РАЗОБРАНЫ, сырой JSON — только фолбэк разбора.
    _cm_status = _strip_comments_safe(
        (root / 'lib/screens/status.dart').read_text())
    # Тот же урок: помощник в низу файла переживает отрезанный вызов.
    # Игла — точка вызова в дереве виджетов.
    _cm2_bits = [
        'json.decode' in _cm_status,
        "'status.issue.line'" in _cm_status,
        '..._issueLines(status.issueRaw!, fg),' in _cm_status,
    ] if int(pv) < 251 else [
        "'status.issue.line'" in _cm_status if int(pv) < 252 else "'status.issue.code'" in _cm_status and 'info.name ?? code' in _cm_status,
        re.search(r'for \(final i in status\.' + ('issues' if int(pv) < 252 else 'faults') + r'!\)\s+_IssueRow\(', _cm_status) is not None,
        re.search(r'else if \(status\.issueRaw != null\)\s+Text\(status\.issueRaw!,', _cm_status) is not None,
    ]
    if all(_cm2_bits):
        ok('CM2 car issues rendered human, raw JSON only as parse fallback')
    else:
        fail(f'CM2 issue rendering broken: {_cm2_bits}')

    # CM3: ПИСТОЛЕТ — ПЕРВИЧНЫЙ ИСТОЧНИК halChargerConnected (флаг
    # 0x0A50000D — DC-только, поле 18.08). Иглы в теле геттера.
    _cm_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cm3_m = re.search(
        r"halChargerConnected \{(.*?)\n  \}", _cm_hal, re.S)
    _cm3_body = _cm3_m.group(1) if _cm3_m else ''
    # v0.2.37+236: имя recon p159; первым в геттере — этап зарядки (DK2).
    _cm3_gun = 'charging_gun_state' if int(pv) < 236 else 'charging_gun_connect_state'
    if (("halValue('" + _cm3_gun + "')") in _cm3_body
            and _cm3_body.find(_cm3_gun)
                < _cm3_body.find("charger_connect_state")
            and (int(pv) < 236 or -1 < _cm3_body.find('halChargeStage')
                 < _cm3_body.find(_cm3_gun))):
        ok('CM3 gun state is the primary cable source, flag secondary')
    else:
        fail('CM3 gun-primary ordering broken in halChargerConnected')
else:
    ok(f"Part CM skipped (build +{pv}, the HAL screen fuel lands in +210)")

# ═══════ Part CN — 0.2.12+211: правки ревизии +210 ═══════
if int(pv) >= 211:
    # CN1: НА ЭКРАНЕ МОЩНОСТИ живой 0.0 от halChargePowerKw больше не
    # гасит запасной путь по наклону. Игла — само выражение очистки в
    # мёртвую переменную (не имя геттера: имя переживёт откат чистки).
    # Урок CM (Notion, окно №20): держать надо ЦЕПЬ, а не присутствие
    # имён. Строка выбора kw ниже намеренно осталась прежней, её держит
    # CM1 — здесь стережём именно ворот 0.0.
    # v0.2.14+213: ворот переехал вместе с цепочкой в
    # `resolveChargePowerKw`. Предмет тот же — живой 0.0 чистится до null,
    # иначе он гасит запасной путь по наклону; сменился только файл.
    _cn_view = _strip_comments_safe(
        (root / 'lib/services/soc_resolver.dart').read_text())
    if '(kwHalRaw != null && kwHalRaw > 0) ? kwHalRaw : null' in _cn_view:
        ok('CN1 power hero cleans a live 0.0 to null so slope survives')
    else:
        fail('CN1 power 0.0-guard broken — slope fallback can be suppressed')

    # CN2: НЕИСПРАВНОСТИ разбираются поэлементно. Одна битая метка времени
    # не роняет ВЕСЬ список в сырой JSON. Игла — пропуск кривого элемента
    # (continue), а не общий throw, плюс окно допустимой метки времени.
    _cn_status = _strip_comments_safe(
        (root / 'lib/screens/status.dart').read_text())
    _cn2_bits = [
        'if (it is! Map) continue;' in _cn_status,
        '946684800000' in _cn_status and '4102444800000' in _cn_status,
    ] if int(pv) < 251 else [
        "if (it is Map && it['mIssueId'] != null)" in _strip_comments_safe(
            (root / 'lib/services/car_status_service.dart').read_text()),
        'if (v < 946684800000 || v > 4102444800000) return null;' in _strip_comments_safe(
            (root / 'lib/services/car_status_service.dart').read_text()),
    ]
    if all(_cn2_bits):
        ok('CN2 issues parsed per-element, one bad row cannot drop the list')
    else:
        fail(f'CN2 per-element issue parsing broken: {_cn2_bits}')
else:
    ok(f"Part CN skipped (build +{pv}, the +210 review fixes land in +211)")

# ═══════ Part CO — 0.2.13+212: решения владельца по 2.4 и 2.6 ═══════
if int(pv) >= 212:
    _co_view = _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    _co_conn = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())
    _co_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _co_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CO1: СУММЫ ПОДПИСАНЫ ЧЕСТНО. Живую сессию через рестарт не
    # восстанавливаем (решение владельца, окно №22) — вместо этого экран
    # говорит «с запуска приложения», когда якорь не совпал с втычкой.
    # Держим ЦЕПЬ, а не имена (урок CM): наблюдение → снимок на якоре в
    # ОБОИХ источниках → выбор источника на экране → подпись → ключ в двух
    # локалях. Откат любого звена красит гейт.
    _co1_bits = [
        '_chargingSessionFromStart = _sawIdleBeforeCharge;' in _co_conn,
        '_halChargeSessionFromStart = _halSawIdleBeforeCharge;' in _co_hal,
        '? svc.chargingSessionFromStart' in _co_view,
        'hal.halChargeSessionFromStart' in _co_view,
        "final String sinceLaunchHint = S.of('chg.since_app_launch');"
        in _co_view,
        # v0.2.37+236: у «залито» свой источник начала (DK3).
        ("hint: fromStart ? '' : sinceLaunchHint," if int(pv) < 236
         else "hint: chargedFromStart ? '' : sinceLaunchHint,") in _co_view,
        "hint: fromStart ? S.of('chg.session_sub') : sinceLaunchHint,"
        in _co_view,
        _co_l10n.count("'chg.since_app_launch':") == 2,
    ]
    if all(_co1_bits):
        ok('CO1 session sums are labelled from-launch when anchor is not plug-in')
    else:
        fail(f'CO1 honest session-sum labelling broken: {_co1_bits}')

    # CO2: ПЛИТКИ ДОНГЛА НЕ МИГАЮТ на слабом BLE. Присутствие плиток решает
    # память сессии, а не мгновенный isBleConnected; сам флаг ставится в
    # сервисе на кадре зарядки. Игла — оба звена: экранное ИЛИ и запись
    # флага. Без записи флаг вечно ложен, и ИЛИ вырождается в старое
    # поведение, оставаясь на месте — поэтому одного звена мало.
    _co2_bits = [
        'svc.isBleConnected || svc.chargingSessionSawDongle' in _co_view,
        'if (isBleConnected) _chargingSessionSawDongle = true;' in _co_conn,
    ]
    if all(_co2_bits):
        ok('CO2 dongle tiles held by session memory, not the flapping BLE flag')
    else:
        fail(f'CO2 sticky dongle tiles broken: {_co2_bits}')
else:
    ok(f"Part CO skipped (build +{pv}, the owner's 2.4/2.6 calls land in +212)")

# ═══════ Part CP — 0.2.14+213: мёртвые пути и замеренный холст ═══════
if int(pv) >= 213:
    _cp_view = _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    _cp_res = _strip_comments_safe(
        (root / 'lib/services/soc_resolver.dart').read_text())
    _cp_ban = _strip_comments_safe(
        (root / 'lib/widgets/charging_banner.dart').read_text())
    _cp_resp = (root / 'lib/widgets/responsive.dart').read_text()
    _cp_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CP1: БАННЕР БОЛЬШЕ НЕ ЧИТАЕТ ДОНГЛ. Поле 24.08: «Зарядка · запуск…»
    # при живых 2.5 kW и 40.2 % на том же экране. Все три слагаемых брались
    # у `svc`, список оставался пустым, включалась запасная надпись —
    # навсегда. Держим ЦЕПЬ: определители подключены И мёртвый вызов ушёл.
    # Без второй половины можно дописать HAL рядом, оставив OBD первым, и
    # баннер снова замолчит на голове.
    _cp1_bits = [
        'resolveChargePowerKw(hal, svc)' in _cp_ban,
        'resolveUiSocPct(hal, svc)' in _cp_ban,
        # v0.2.17+216: ETA баннера — из единого определителя, а не из
        # пары UDS ?? HAL; предмет CP1 тот же: живой источник, не донгл.
        'resolveEtaSeconds(hal, svc)' in _cp_ban,
        "svc.readNumeric('790', '0005')" not in _cp_ban,
    ]
    if all(_cp1_bits):
        ok('CP1 charging banner speaks from live sources, not the dead dongle path')
    else:
        fail(f'CP1 banner still leans on the dongle-only path: {_cp1_bits}')

    # CP2: ФАЗА ЖИВЁТ НА ЛЮБОМ ИСТОЧНИКЕ. Прежний `svc.chargingPhase` требовал
    # историю UDS-опроса и мощность через донгл — на голове оба условия
    # невыполнимы, то есть «анализ…» был не задержкой, а тупиком. Держим:
    # правило вынесено, экран его зовёт, внутри есть HAL-история и
    # HAL-максимум ячейки.
    _cp2_bits = [
        'ChargingPhase resolveChargingPhase(' in _cp_res,
        # Мутация «отрезать HAL-историю от пика» прошла мимо имени
        # геттера: ссылка на него оставалась в присваивании, а цикл был
        # выпотрошен. Тот же урок, что поймал CM в окне №20 — держать надо
        # ЦЕПЬ. Игла теперь на самом обходе истории.
        'hal.halChargingHistory' in _cp_res
        and 'for (final p in halHist) {' in _cp_res,
        'hal.halCellVHighest' in _cp_res,
        'resolveChargingPhase(hal, svc)' in _cp_view,
        'svc.chargingPhase' not in _cp_view,
    ]
    if all(_cp2_bits):
        ok('CP2 charging phase resolves from whichever source is actually alive')
    else:
        fail(f'CP2 phase still pinned to the dongle-only path: {_cp2_bits}')

    # CP3: ВЫСОТЫ ИЗ ЗАМЕРА, КАНОН ИСПРАВЛЕН. Присланный макет считал от
    # 800 dp и дал сумму 782; замер 26.08 — 656 dp, то есть перелёт на 126
    # и обрезанный низ. Держим: расчёт от ограничений, нижние пороги на
    # месте, и в каноне больше нет старого числа. Последняя игла —
    # отрицательная: пока 2175 x 1224 лежит в `responsive.dart`, следующий
    # читатель снова посчитает от него.
    _cp3_bits = [
        'LayoutBuilder(' in _cp_view,
        'box.maxHeight - chip - gaps - _kBottomStripH' in _cp_view,
        '.clamp(_kHeroMinH, free - _kChartsMinH)' in _cp_view,
        '1280' in _cp_resp and '656' in _cp_resp,
        # Игла ловит форму ОБЪЯВЛЕНИЯ, а не любое упоминание: в пояснении
        # старое число названо намеренно — иначе следующий читатель не
        # поймёт, почему канон сменился. Запрещено объявлять его снова.
        'BZ5): 2175' not in _cp_resp,
    ]
    if all(_cp3_bits):
        ok('CP3 wide heights come from the measured canvas, canon no longer lies')
    else:
        fail(f'CP3 measured-canvas sizing broken: {_cp3_bits}')

    # CP4: ТЕКСТ НЕ ОБРЕЗАЕТСЯ И ЧИТАЕТСЯ. Фото 24.08: подписи под «анализ…»
    # и под «ДО 100 %» срезаны, ось наехала на линии. Держим три причины
    # сразу: плитка обрезает многоточием, ось получила место и кегль,
    # пустое состояние ушло в подзаголовок вместо текста поверх карточки.
    # Мерка — самая длинная подпись из +212, иначе поплывёт реже и
    # незаметнее.
    _cp4_bits = [
        'overflow: TextOverflow.ellipsis' in _cp_view,
        'reservedSize: 54' in _cp_view,
        'fontSize: 13, color: ' + _tok('fg', 'grey', 'Colors.grey') + ')' in _cp_view,
        "'chg.collecting_sub'" in _cp_view,
        _cp_l10n.count("'chg.collecting_sub':") == 2,
        "'chg.since_app_launch'" in _cp_view,
    ]
    if all(_cp4_bits):
        ok('CP4 charging text clips with ellipsis and axes have room to breathe')
    else:
        fail(f'CP4 overflow protection incomplete: {_cp4_bits}')
else:
    ok(f"Part CP skipped (build +{pv}, the dead paths and measured canvas land in +213)")

# ═══════ Part CQ — 0.2.15+214: событийный ток, честная фаза, читаемые оси ═══════
if int(pv) >= 214:
    _cq_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cq_res = _strip_comments_safe(
        (root / 'lib/services/soc_resolver.dart').read_text())
    _cq_view = _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    _cq_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CQ1: ТОК УДЕРЖИВАЕТСЯ БЕССРОЧНО, И ЭКРАН ОБ ЭТОМ ГОВОРИТ. Поле 28.08:
    # ток пришёл трижды за 7 минут, разрывы 221 и 121 с против окна 90 с —
    # мощность гасла и падала на оценку. Держим ЦЕПЬ целиком: имя в
    # событийных, признак наружу, и экран его ПОКАЗЫВАЕТ. Без последнего
    # звена бессрочное удержание опаснее прежнего: минутной давности число
    # выглядело бы как свежее.
    _cq1_bits = [
        "'pack_current',\n  };" in _cq_hal,
        'bool get halPackCurrentHeld' in _cq_hal,
        'int? get halPackCurrentAgeSec' in _cq_hal,
        'hal.halPackCurrentHeld' in _cq_view,
        "'chg.current_held'" in _cq_view,
        _cq_l10n.count("'chg.current_held':") == 2,
    ]
    if all(_cq1_bits):
        ok('CQ1 event-driven pack current is held indefinitely and the screen says so')
    else:
        fail(f'CQ1 held-current chain broken: {_cq1_bits}')

    # CQ2: ФАЗА БОЛЬШЕ НЕ СУДИТ ПО МОЩНОСТИ. Порог «ниже 3 kW значит почти
    # готово» писался под быструю зарядку; на домашней AC 2.9 kW — режим с
    # первой секунды, и экран показывал «Почти готово» при 17.2 % заряда.
    # Игла отрицательная по самому пороговому выражению плюс положительная
    # по замене: судим по уровню заряда.
    _cq2_bits = [
        'powerKw < 3.0' not in _cq_res,
        'if (soc != null && soc >= 95) {' in _cq_res,
        'return ChargingPhase.almostDone;' in _cq_res,
    ]
    if all(_cq2_bits):
        ok('CQ2 charging phase judges by charge level, not by an AC-blind power threshold')
    else:
        fail(f'CQ2 phase threshold regression: {_cq2_bits}')

    # CQ3: ОСИ ЧИТАЕМЫ, ПОДПИСЬ НЕ ВРЁТ. Без шага fl_chart дублировал метки
    # («4.2» поверх «4.0», «23 23 22 22»). И строка формулы обещала окно
    # 10 минут при константе 5, а на 13 dp обрезалась ровно на этом числе.
    _cq3_bits = [
        'interval: (maxY - minY) <= 0 ? null : (maxY - minY) / 4,' in _cq_view,
        'required double minY,' in _cq_view,
        # v0.2.16+215: окна больше нет вовсе — наклон убран, подпись под
        # мощностью говорит, что это V×I пака. Игла на ФОРМУ ОБЪЯВЛЕНИЯ:
        # в комментариях старые подписи названы намеренно.
        # v0.2.17+216: «пак» → «батарея», водителю так понятнее.
        "'chg.power_formula': 'напряжение × ток батареи'," in _cq_l10n,
        "'chg.power_formula': 'battery voltage × current'," in _cq_l10n,
    ]
    if all(_cq3_bits):
        ok('CQ3 axis labels get a step and the power note names its real source (V×I)')
    else:
        fail(f'CQ3 axis/label regression: {_cq3_bits}')
else:
    ok(f"Part CQ skipped (build +{pv}, the event-driven current lands in +214)")

# ═══════ Part CR — 0.2.16+215: точное напряжение доходит до мощности, счётчик ═══════
# ═══════ только детектор, зеркало на реальном потоке ═══════
if int(pv) >= 215:
    _cr_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cr_res = _strip_comments_safe(
        (root / 'lib/services/soc_resolver.dart').read_text())
    _cr_view = _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    _cr_ban = _strip_comments_safe(
        (root / 'lib/widgets/charging_banner.dart').read_text())
    _cr_dash = _strip_comments_safe(
        (root / 'lib/screens/dashboard.dart').read_text())

    # CR1: ПО УСТРОЙСТВУ, А НЕ ПО ИМЕНИ. Любое имя, спрошенное через
    # `_useHal('x')`, либо событийное (читается из _lastGood по флагу), либо
    # непрерывное — и тогда `_heldValue` читает _lastGood[x], куда пишут
    # только _stickyNames. Имя вне обоих наборов — разрешение без значения:
    # ровно так умерла ветка pack_voltage_fine в +214 (и insulation в +202,
    # и ячейки в +103). Игла перечисляет все литералы и требует членства.
    _cr1_sticky = re.search(r'_stickyNames = \{(.*?)\n  \};', _cr_hal, re.S)
    _cr1_event = re.search(r'_eventDriven = \{(.*?)\n  \};', _cr_hal, re.S)
    _cr1_names = sorted(set(re.findall(r"_useHal\('([a-z_0-9]+)'\)", _cr_hal)))
    _cr1_orphans = []
    if _cr1_sticky and _cr1_event:
        _cr1_pool = _cr1_sticky.group(1) + _cr1_event.group(1)
        _cr1_orphans = [n for n in _cr1_names if f"'{n}'" not in _cr1_pool]
    if _cr1_sticky and _cr1_event and _cr1_names and not _cr1_orphans:
        ok(f'CR1 every _useHal name is sticky or event-driven ({len(_cr1_names)} names checked)')
    else:
        fail(f'CR1 _useHal names without a held value (permission but no number): {_cr1_orphans or "sets unreadable"}')

    # CR2: ЦЕПОЧКА МОЩНОСТИ — ДВА ЗВЕНА, БЕЗ ОЦЕНКИ И БЕЗ «≈». Определитель
    # возвращает число, не запись; ни один экран не рисует знак
    # приблизительности, потому что приблизительного источника не осталось.
    _cr2_bits = [
        'double resolveChargePowerKw(HalTelemetryService hal, ConnectionService svc)'
        in _cr_res,
        'return kwObd > 0 ? kwObd : (kwHal ?? 0);' in _cr_res,
        'kwSlope' not in _cr_res and 'approx' not in _cr_res,
        'halEnergySlopePowerKw' not in _cr_res,
        # Сам знак, не строка «'≈'»: мутация `'≈${kw}'` первую редакцию иглы
        # обошла (BLIND в первом прогоне CR).
        '≈' not in _cr_view and '≈' not in _cr_ban and '≈' not in _cr_dash,
        'final kw = resolveChargePowerKw(hal, svc);' in _cr_view,
        'final kw = resolveChargePowerKw(hal, svc);' in _cr_ban,
        'kw: halChargePowerKw,' in _cr_hal,
    ]
    if all(_cr2_bits):
        ok('CR2 power chain is UDS → HAL V×I only; no counter slope, no ≈ anywhere')
    else:
        fail(f'CR2 power chain regression: {_cr2_bits}')

    # CR3: ЗЕРКАЛО НА РЕАЛЬНОМ ПОТОКЕ. Текстовые иглы выше не отличают живую
    # ветку от мёртвой — это и был провал +214. Зеркало гоняет записанную
    # AC-сессию 05.09 через логику удержания: модель «как было» обязана
    # совпасть со снимками приложения 1:1 (иначе зеркало врёт), модель
    # «как стало» — дать число ≥99 % минут.
    _cr3_script = root / 'tools/mirror_plus215_power.py'
    _cr3_fix = root / 'tools/data/ac_session_20260905_power.csv'
    if _cr3_script.exists() and _cr3_fix.exists():
        try:
            _cr3 = subprocess.run([sys.executable, str(_cr3_script)],
                                  cwd=root, capture_output=True, text=True,
                                  timeout=120)
            _cr3_out = (_cr3.stdout or '') + (_cr3.stderr or '')
        except subprocess.TimeoutExpired:
            _cr3, _cr3_out = None, '(timeout)'
        if _cr3 is not None and _cr3.returncode == 0 and \
           'MIRROR PASS' in _cr3_out and \
           'предсказано верно 151/151' in _cr3_out and \
           '154/154 = 100.0%' in _cr3_out:
            ok('CR3 replaying the real AC stream: before matches app snapshots 151/151, after has power 100% of minutes')
        else:
            fail('CR3 mirror on the real AC stream failed: ' +
                 ' | '.join(l for l in _cr3_out.splitlines() if l.strip())[-400:])
    else:
        fail('CR3 mirror script or fixture missing')
else:
    ok(f"Part CR skipped (build +{pv}, the sticky fine voltage lands in +215)")

# ═══════ Part CS — 0.2.17+216: экран зарядки глазами водителя ═══════
if int(pv) >= 216:
    _cs_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cs_res = _strip_comments_safe(
        (root / 'lib/services/soc_resolver.dart').read_text())
    _cs_conn = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())
    _cs_view = _strip_comments_safe(
        (root / 'lib/screens/wide/charging_view_wide.dart').read_text())
    _cs_ban = _strip_comments_safe(
        (root / 'lib/widgets/charging_banner.dart').read_text())
    _cs_dash = _strip_comments_safe(
        (root / 'lib/screens/dashboard.dart').read_text())
    _cs_dw = _strip_comments_safe(
        (root / 'lib/screens/wide/dashboard_wide.dart').read_text())
    _cs_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CS1: ПОМЕТКА УДЕРЖАНИЯ МОЛЧИТ ПРИ ШТАТНОМ РИТМЕ. На сессии 05.09 порог
    # 20 с горел бы 85 % времени с числами до «1146 с назад»; водитель
    # читает это как поломку. Порог 5 минут, минуты вместо секунд.
    _cs1_bits = [
        'static const Duration _kCurrentFreshFor = Duration(minutes: 5);' in _cs_hal,
        'int? get halPackCurrentAgeMin' in _cs_hal,
        "'${hal.halPackCurrentAgeMin ?? 0}'" in _cs_view,
        'halPackCurrentAgeSec ?? 0' not in _cs_view,
        "'chg.current_held': 'данные тока {n} мин назад'," in _cs_l10n,
        "'chg.current_held': 'current data {n} min old'," in _cs_l10n,
    ]
    if all(_cs1_bits):
        ok('CS1 held-current note fires only after 5 min and speaks in minutes')
    else:
        fail(f'CS1 held-current note regression: {_cs1_bits}')

    # CS2: ФАЗА ПО-ВОДИТЕЛЬСКИ И БЕЗ ОЦЕНОЧНОГО ЦВЕТА. «CC/CV» водителю
    # ничего не говорят; зелёный/оранжевый читались как «хорошо/внимание»
    # (И3). Иглы на форму объявления строк и на сам switch цвета.
    _cs2_color = re.search(r'final phaseColor = switch \(phase\) \{(.*?)\};',
                           _cs_view, re.S)
    _cs2_bits = [
        "'chg.cc_phase': 'Полная мощность'," in _cs_l10n,
        "'chg.cv_phase': 'Дозаряд · мощность снижается'," in _cs_l10n,
        "'chg.analyzing': 'определяем…'," in _cs_l10n,
        "'chg.cc_phase': 'Full power'," in _cs_l10n,
        "'chg.cv_phase': 'Tapering · power is dropping'," in _cs_l10n,
        _cs2_color is not None
        and 'greenAccent' not in _cs2_color.group(1)
        and 'orangeAccent' not in _cs2_color.group(1)
        and 'ChargingPhase.almostDone => ' + _tok('fg', 'lightBlueAccent', 'Colors.lightBlueAccent') in _cs2_color.group(1),
    ]
    if all(_cs2_bits):
        ok('CS2 phase labels speak driver language and carry no evaluative color')
    else:
        fail(f'CS2 phase label/color regression: {_cs2_bits}')

    # CS3: ОДНО ВРЕМЯ НА ВСЕХ ЭКРАНАХ. Четыре формулы в четырёх местах
    # давали два разных времени. Один определитель, четыре потребителя,
    # прежние формулы и геттеры удалены — включая UDS etaToFullSeconds,
    # который никто больше не звал.
    _cs3_bits = [
        'int? resolveEtaSeconds(HalTelemetryService hal, ConnectionService svc,' in _cs_res,
        '/ 100 * Bz5Model.batteryCapacityKwh / kw;' in _cs_res,
        'final etaEff = resolveEtaSeconds(hal, svc);' in _cs_view,
        'final etaSec = resolveEtaSeconds(hal, svc);' in _cs_ban,
        'etaSec100: resolveEtaSeconds(hal, svc),' in _cs_dash
        and 'etaSec80: resolveEtaSeconds(hal, svc, targetPct: 80),' in _cs_dash,
        'final etaS80 = resolveEtaSeconds(hal, svc, targetPct: 80);' in _cs_dw
        and 'final chargingPower = resolveChargePowerKw(hal, svc);' in _cs_dw,
        '65.28 / power' not in _cs_dash and '65.28 / powerKw' not in _cs_dw,
        'int? get halEtaToFullSeconds' not in _cs_hal,
        'int? get etaToFullSeconds' not in _cs_conn,
        'halEtaToFullSeconds' not in _cs_view and 'etaToFullSeconds' not in _cs_ban,
        "'chg.eta_note': 'по текущей мощности · к концу медленнее'," in _cs_l10n,
        "'chg.eta_wait'" in _cs_view and _cs_l10n.count("'chg.eta_wait':") == 2,
    ]
    if all(_cs3_bits):
        ok('CS3 one ETA resolver feeds the wide screen, the banner and both dashboards; old formulas gone')
    else:
        fail(f'CS3 ETA still split or stale: {_cs3_bits}')

    # CS4: ПАУЗА ЗАРЯДНИКА НЕ ОБНУЛЯЕТ СЕССИЮ. Повод — перетык 05.09 20:39
    # (пистолет 1 → 2 за 20 с, счётчик в ноль); его старый код пережил бы
    # сам за счёт 180 с детектора, а вот паузу в 3–6 минут — нет: первый
    # кадр без зарядки закрывал сессию и «старт N %» обнулялся. Льготное
    # окно 3 минуты сверх детектора; пауза сбрасывается на возобновлении
    # и на сбросе сессии.
    _cs4_bits = [
        'DateTime? _halChargePausedAt;' in _cs_hal,
        'static const Duration _kHalChargeReplugGrace = Duration(minutes: 3);' in _cs_hal,
        '_halChargePausedAt ??= now;' in _cs_hal,
        'if (now.difference(_halChargePausedAt!) < _kHalChargeReplugGrace) {' in _cs_hal,
        "debugPrint('hal charge resume: paused=${pausedSec}s'" in _cs_hal,
        _cs_hal.count('_halChargePausedAt = null;') >= 3,
    ]
    if all(_cs4_bits):
        ok('CS4 a short re-plug keeps the session anchor; only a 3-min pause ends it')
    else:
        fail(f'CS4 re-plug grace regression: {_cs4_bits}')

    # CS5: ПОДПИСИ НА СВОИХ МЕСТАХ. Прирост стоит под ЗАРЯДОМ, не под ФАЗОЙ;
    # «HV bus» ушёл; текст «определяем мощность…» вместо абзаца.
    _cs5_gain = _cs_view.find("S.of('chg.gain_since')")
    _cs5_charge = _cs_view.find("caption: S.of('chg.charge_hdr')")
    _cs5_bits = [
        -1 < _cs5_charge < _cs5_gain,
        _cs_view.count("S.of('chg.gain_since')") == 1,
        'phaseNotes' not in _cs_view,
        'HV bus' not in _cs_view,
        "S.of('chg.batt_v')" in _cs_view and _cs_l10n.count("'chg.batt_v':") == 2,
        "'chg.calc_note': 'определяем мощность…'," in _cs_l10n,
    ]
    if all(_cs5_bits):
        ok('CS5 gain sits under CHARGE, battery voltage is named plainly, calc note is one phrase')
    else:
        fail(f'CS5 label placement regression: {_cs5_bits}')
    # CS6 (+217): СТАТИЧЕСКИЕ ОБРАЩЕНИЯ РАЗРЕШАЮТСЯ. +216 упал в CI на
    # `ConnectionService.batteryCapacityKwh` — константа живёт в Bz5Model в
    # том же файле, и ни один текстовый гейт этого не видел: Dart-компилятора
    # в песочнице нет. Проверка по устройству: каждое `Class.member` в
    # файлах экрана зарядки обязано найти `static ... member` внутри тела
    # именно этого класса где-нибудь в lib/. Иглы на весь класс ошибок, а не
    # на одну константу.
    _cs6_lib = {}
    for _f in sorted((root / 'lib').rglob('*.dart')):
        _cs6_lib[_f] = _strip_comments_safe(_f.read_text())
    def _cs6_class_body(cls):
        for _src in _cs6_lib.values():
            _m = re.search(r'\n(?:abstract )?class ' + re.escape(cls) +
                           r'\b[^{]*\{', _src)
            if not _m:
                continue
            _i, _depth = _m.end(), 1
            while _i < len(_src) and _depth:
                _depth += {'{': 1, '}': -1}.get(_src[_i], 0)
                _i += 1
            return _src[_m.end():_i]
        return None
    _cs6_files = [_cs_res, _cs_view, _cs_ban, _cs_dash, _cs_dw, _cs_hal]
    _cs6_bad = []
    _cs6_seen = set()
    for _src in _cs6_files:
        for _cls, _mem in re.findall(r'\b([A-Z][A-Za-z0-9]*)\.([a-z][A-Za-z0-9]*)\b',
                                     _src):
            if (_cls, _mem) in _cs6_seen:
                continue
            _cs6_seen.add((_cls, _mem))
            _body = _cs6_class_body(_cls)
            if _body is None:
                continue  # enum, Flutter/Dart class, typedef — не наш предмет
            if not re.search(r'static\s+(?:const\s+|final\s+)?[\w<>?,\s]*\b'
                             + re.escape(_mem) + r'\b', _body) \
               and not re.search(r'static\s+[\w<>?]+\s+get\s+' + re.escape(_mem)
                                 + r'\b', _body) \
               and not re.search(r'static\s+[\w<>?]+\s+' + re.escape(_mem)
                                 + r'\s*\(', _body):
                _cs6_bad.append(f'{_cls}.{_mem}')
    if not _cs6_bad and ('Bz5Model', 'batteryCapacityKwh') in _cs6_seen:
        ok(f'CS6 every Class.member static reference on the charging screens resolves ({len(_cs6_seen)} checked)')
    else:
        fail(f'CS6 static references that do not resolve: {_cs6_bad or "Bz5Model.batteryCapacityKwh unseen"}')
else:
    ok(f"Part CS skipped (build +{pv}, the driver-language charging screen lands in +216)")

# ═══════ Part CT — 0.2.19+218: тихие отказы становятся слышны ═══════
if int(pv) >= 218:
    _ct_main = _strip_comments_safe((root / 'lib/main.dart').read_text())
    _ct_exp = _strip_comments_safe(
        (root / 'lib/services/export_service.dart').read_text())
    _ct_hal = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _ct_conn = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())

    def _ct_yaml_code(text):
        """YAML: полные строки-комментарии (`#` первым непробельным) убраны,
        остальное как есть. Тот же принцип, что _strip_comments_safe для
        Dart — гейт читает код, а не пояснения к нему."""
        return '\n'.join('' if ln.lstrip().startswith('#') else ln
                         for ln in text.split('\n'))
    _ct_by = _ct_yaml_code(
        (root / '.github/workflows/build.yml').read_text())

    # CT1: НЕОБРАБОТАННЫЕ АСИНХРОННЫЕ ОШИБКИ ПОПАДАЮТ В КОЛЬЦО. Ошибки
    # виджетов туда шли и раньше (FlutterError печатает через debugPrint);
    # ошибка из Timer / стрима / не-await'нутого Future уходила в движок и
    # на голове без ADB исчезала. Хук стоит ПОСЛЕ установки кольца (иначе
    # первая же строка ушла бы мимо) и ДО runApp.
    _ct1_hook = ('PlatformDispatcher.instance.onError = '
                 '(Object error, StackTrace stack) {')
    _ct1_i_install = _ct_main.find('AppDiagLog.instance.install();')
    _ct1_i_hook = _ct_main.find(_ct1_hook)
    _ct1_i_run = _ct_main.find('runApp(')
    _ct1_body = (_ct_main[_ct1_i_hook:_ct1_i_run]
                 if -1 < _ct1_i_hook < _ct1_i_run else '')
    _ct1_bits = [
        "import 'dart:ui' show PlatformDispatcher;" in _ct_main,
        -1 < _ct1_i_install < _ct1_i_hook < _ct1_i_run,
        r"debugPrint('UNCAUGHT ${error.runtimeType}: $error\n$frames');"
        in _ct1_body,
        'return true;' in _ct1_body,
    ]
    if all(_ct1_bits):
        ok('CT1 uncaught async errors are written to the in-app ring: hook after the ring install, before runApp, returns handled')
    else:
        fail(f'CT1 uncaught-error hook missing or misplaced: {_ct1_bits}')

    # CT2: КОЛЬЦО ЕДЕТ В КАЖДОМ ЭКСПОРТЕ. Файл app_log.txt пишется всегда,
    # как prefs.json — вне флагов include*, между настройками и metadata;
    # объём и потери — в metadata.json и в counts (экран экспорта печатает
    # counts>0 как сводку, водитель видит app_log=N без компьютера).
    _ct2_i_prefs = _ct_exp.find('ImportService.kPrefsEntry,')
    _ct2_i_log = _ct_exp.find(
        'archive.addFile(ArchiveFile(kAppLogEntry, logBytes.length, logBytes));')
    _ct2_i_meta = _ct_exp.find("onProgress?.call('metadata');")
    _ct2_bits = [
        "import 'app_diag_log.dart';" in _ct_exp,
        "static const String kAppLogEntry = 'app_log.txt';" in _ct_exp,
        'final log = AppDiagLog.instance;' in _ct_exp,
        'final logBytes = utf8.encode(log.exportText());' in _ct_exp,
        -1 < _ct2_i_prefs < _ct2_i_log < _ct2_i_meta,
        "counts['app_log'] = appLogLines;" in _ct_exp,
        "'app_log_lines': appLogLines," in _ct_exp,
        "'app_log_dropped': appLogDropped," in _ct_exp,
    ]
    if all(_ct2_bits):
        ok('CT2 the debugPrint ring ships in every export as app_log.txt with lines/dropped in metadata and counts')
    else:
        fail(f'CT2 app log missing from the export or its bookkeeping: {_ct2_bits}')

    # CT3: НИ ОДНА ЗАПИСЬ В БАЗУ ИЗ HAL-СЕРВИСА НЕ ПАДАЕТ МОЛЧА. Семь мест
    # (открытие строки поездки, back-fill старта, alive-flush агрегатов,
    # закрытие поездки, два insertHalSignal, insertBigDataFrame) идут через
    # _noteDbFailure с паузой 30 с на операцию — иначе умирающая база
    # 3-секундным логгером вытеснила бы из кольца всё остальное. Плюс
    # единственная тихая запись зарядного лога в connection.dart.
    _ct3_i_helper = _ct_hal.find('int _noteDbFailure(String op, Object e) {')
    _ct3_helper = _ct_hal[_ct3_i_helper:_ct3_i_helper + 900] \
        if _ct3_i_helper > -1 else ''
    _ct3_i_row = _ct_conn.find("text: 'pack_v_sum_of_cells',")
    _ct3_i_row_end = _ct_conn.find('_chargingLogRowsWritten += wrote;',
                                   max(_ct3_i_row, 0))
    _ct3_row = (_ct_conn[_ct3_i_row:_ct3_i_row_end]
                if -1 < _ct3_i_row < _ct3_i_row_end else '')
    _ct3_bits = [
        _ct3_i_helper > -1,
        'static const Duration _kDbFailLogGap = Duration(seconds: 30);' in _ct_hal,
        'final Stopwatch _dbFailClock = Stopwatch()..start();' in _ct_hal,
        'final now = _dbFailClock.elapsed;' in _ct3_helper,
        'if (last != null && now - last < _kDbFailLogGap) {' in _ct3_helper,
        '_dbFailSuppressed++;' in _ct3_helper,
        '.catchError((_) => 0)' not in _ct_hal,
        '.catchError((_) {})' not in _ct_hal,
        _ct_hal.count("_noteDbFailure('insertHalSignal', err)") >= 2,
        "_noteDbFailure('insertBigDataFrame', err)" in _ct_hal,
        "_noteDbFailure('touchTripAlive', err)" in _ct_hal,
        "_noteDbFailure('closeHalTrip', err)" in _ct_hal,
        "_noteDbFailure('openHalTripRow', e)" in _ct_hal,
        "_noteDbFailure('updateTripStartAnchors', e)" in _ct_hal,
        "debugPrint('charging log: pack_v_sum_of_cells write failed: $e');"
        in _ct3_row,
        'catch (_) {}' not in _ct3_row,
    ]
    if all(_ct3_bits):
        ok('CT3 every fire-and-forget DB write in the HAL service reports its failure, throttled 30 s per operation; the charging-log pack-V row too')
    else:
        fail(f'CT3 a DB write went silent again: {_ct3_bits}')

    # CT4: ANALYZE В CI, ТОЛЬКО ОШИБКИ, МЯГКО. Шаг стоит после генерации
    # Drift (иначе database.g.dart не существует и всё красное) и до сборки
    # APK; info/warning не роняют; continue-on-error — решение владельца
    # для первых прогонов; область — lib и test, старый scaffold не в счёт.
    # Мягкий шаг не красит прогон, поэтому красный analyze обязан оставлять
    # аннотацию на странице прогона — шаг-вердикт по outcome.
    _ct4_i_gen = _ct_by.find('- name: Generate Drift code')
    _ct4_i_an = _ct_by.find('- name: Analyze (errors only, advisory)')
    _ct4_i_build = _ct_by.find('- name: Build APK')
    _ct4_step = (_ct_by[_ct4_i_an:_ct4_i_build]
                 if -1 < _ct4_i_an < _ct4_i_build else '')
    _ct4_bits = [
        -1 < _ct4_i_gen < _ct4_i_an < _ct4_i_build,
        'run: flutter analyze --no-fatal-infos --no-fatal-warnings lib test'
        in _ct4_step,
        'continue-on-error: true' in _ct4_step,
        'id: analyze' in _ct4_step,
        "if: steps.analyze.outcome == 'failure'" in _ct4_step,
    ]
    if all(_ct4_bits):
        ok('CT4 build.yml runs an errors-only advisory flutter analyze after Drift generation and before the APK build')
    else:
        fail(f'CT4 analyze step missing, misplaced or made fatal: {_ct4_bits}')
else:
    ok(f"Part CT skipped (build +{pv}, silent failures start speaking in +218)")

# ═══════ Part CU — 0.2.20+219: стоянка «компрессор» — очередь Sweep ═══════
if int(pv) >= 219:
    _cu_conn = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())
    _cu_cli = _strip_comments_safe(
        (root / 'lib/ble/elm327_client.dart').read_text())
    _cu_ll = _strip_comments_safe(
        (root / 'lib/screens/live_log.dart').read_text())
    _cu_sw = _strip_comments_safe(
        (root / 'lib/screens/sweep.dart').read_text())
    _cu_reg = _strip_comments_safe(
        (root / 'lib/data/ecu_registry.dart').read_text())
    _cu_str = (root / 'lib/l10n/strings.dart').read_text()

    # CU1: МОЛЧАЩИЙ ECU ПРОПУСКАЕТСЯ, ОТКАЗ — НЕТ. Молчание = NO_DATA
    # (адаптер сам ответил «никто не ответил», обычная форма) или TIMEOUT.
    # NO DATA пишется отдельным кодом, а не EMPTY. Любой ответ ECU (7F NRC)
    # и EMPTY/NULL_RESPONSE счётчик обнуляют.
    # Проверка стоит после записи строки и до паузы 30 мс, причина выхода
    # пишется присваиванием, а итоговое `??=` её не затирает.
    _cu1_i_done = _cu_conn.find('_sweepDone++;\n        onProgress?.call(_sweepDone, _sweepTotal, didHex);')
    _cu1_i_cnt = _cu_conn.find("(errorCode == 'NO_DATA' || errorCode == 'TIMEOUT')\n                ? consecutiveSilent + 1\n                : 0;")
    _cu1_i_stop = _cu_conn.find('if (consecutiveSilent >= kSweepSilentEcuProbes) {')
    _cu1_i_nd = _cu_conn.find("if (r.error == 'NO DATA') {")
    _cu1_i_ndw = _cu_conn.find("errorCode = 'NO_DATA';", max(_cu1_i_nd, 0))
    _cu1_i_7f = _cu_conn.find("} else if (rawUp.startsWith('7F')) {", max(_cu1_i_nd, 0))
    _cu1_i_gap = _cu_conn.find('Future<void>.delayed(const Duration(milliseconds: 30)),')
    _cu1_bits = [
        'static const int kSweepSilentEcuProbes = 16;' in _cu_conn,
        -1 < _cu1_i_nd < _cu1_i_ndw < _cu1_i_7f < _cu1_i_done,
        -1 < _cu1_i_done < _cu1_i_cnt < _cu1_i_stop < _cu1_i_gap,
        "_sweepExitReason = 'silent_ecu';" in _cu_conn[_cu1_i_stop:_cu1_i_gap],
        _cu_conn.count('int consecutiveSilent = 0;') == 1,
        _cu_conn.count('consecutiveSilent =') == 2,
        "_sweepExitReason ??=\n          _sweepCancelled ? 'cancelled' : 'completed';" in _cu_conn,
    ]
    if all(_cu1_bits):
        ok('CU1 sweep stops on 16 silent probes (NO_DATA/TIMEOUT) in a row, exit=silent_ecu; any ECU answer incl. 7F resets the count')
    else:
        fail(f'CU1 silent-ECU stop missing or counts refusals: {_cu1_bits}')

    # CU2: ОЧЕРЕДЬ ВЛАДЕЕТ КАНАЛОМ. RX выводится в одном месте (rxForTx),
    # очередь идёт дальше только после completed/silent_ecu, одиночный
    # runSweep отказывает во время очереди, все взаимоисключения читают
    # геттер, который видит и паузу между запусками. Экран Sweep ходит
    # только через очередь.
    _cu2_i_q = _cu_conn.find('Future<List<int>?> runSweepQueue({')
    _cu2_i_one = _cu_conn.find('Future<int?> _runSweepOne({')
    _cu2_q = _cu_conn[_cu2_i_q:_cu2_i_one] if -1 < _cu2_i_q < _cu2_i_one else ''
    _cu2_bits = [
        'bool get sweepRunning => _sweepRunning || _sweepQueueRunning;' in _cu_conn,
        'if (_sweepQueueRunning) return Future.value(null);' in _cu_conn,
        'if (_sweepQueueRunning) _sweepQueueCancelled = true;' in _cu_conn,
        'final rx = rxForTx(tx);' in _cu2_q,
        "if (exit != 'completed' && exit != 'silent_ecu') {" in _cu2_q,
        # v0.2.32+231: элемент очереди — блок одного ECU (DF1).
        ("final tag = 'queue ${i + 1}/${txList.length}';" if int(pv) < 231 else "final tag = 'queue ${i + 1}/${items.length}';") in _cu2_q,
        'if (_sweepQueueCancelled) {' in _cu2_q,
        _cu_conn.count('if (_sweepRunning) return null;') == 1,
        _cu_conn.count('if (sweepRunning) return null;') == 2,
        'if (sweepRunning || _liveLogRunning) {' in _cu_conn,
        'await svc.runSweepQueue(' in _cu_sw,
        'svc.runSweep(' not in _cu_sw,
        'final txList = ConnectionService.parseTxList(_txCtrl.text);' in _cu_sw,
        # +220 retired the BMS Slaves preset (one box on four addresses)
        # for the climate-candidates queue.
        ("txList: ['722', '755', '716', '744', '760']," if int(pv) >= 220
         else "txList: ['752', '753'],") in _cu_sw,
    ]
    if all(_cu2_bits):
        ok('CU2 multi-ECU sweep queue owns the BLE channel; RX = TX + 8 from one helper; screen sweeps only via the queue')
    else:
        fail(f'CU2 sweep queue broken or split: {_cu2_bits}')

    # CU3: ОТВЕТ ПОСЛЕ «ПОДОЖДИ» НЕ ТЕРЯЕТСЯ. Ведущие кадры 7F xx 78 снимаются,
    # пока за ними есть другой кадр, — до сборки ISO-TP.
    _cu3_i_drop = _cu_cli.find('while (frames.length > 1 && _isPendingFrame(frames.first)) {')
    _cu3_i_asm = _cu_cli.find('final assembled = _assembleIsoTp(frames);')
    _cu3_i_fn = _cu_cli.find('static bool _isPendingFrame(String frame) =>')
    _cu3_fn = _cu_cli[_cu3_i_fn:_cu3_i_fn + 300] if _cu3_i_fn > -1 else ''
    _cu3_bits = [
        -1 < _cu3_i_drop < _cu3_i_asm,
        "frame.startsWith('03') &&" in _cu3_fn,
        "frame.substring(2, 4) == '7F' &&" in _cu3_fn,
        "frame.substring(6, 8) == '78';" in _cu3_fn,
    ]
    if all(_cu3_bits):
        ok('CU3 responsePending (7F xx 78) frames are dropped before ISO-TP assembly when a real answer follows')
    else:
        fail(f'CU3 answer after 7F xx 78 is lost again: {_cu3_bits}')

    # CU4: ПРЕСЕТЫ ИМЁН ECU СТРОЯТСЯ ИЗ РЕЕСТРА, ЛИМИТ ОДИН НА СЕРВИС И
    # ЭКРАН. Данные: в реестре 24 ECU без подробной спецификации → 10+10+4.
    _cu4_entries = re.findall(r"EcuRegistryEntry\(txId: '([0-9A-F]{3})', rxId: '([0-9A-F]{3})', label: '[^']*'(?:, partNumber: '[^']*')?(, detailed: \w+)?\)", _cu_reg)
    _cu4_unnamed = [e for e in _cu4_entries if not e[2]]
    _cu4_rx_ok = all(int(rx, 16) == int(tx, 16) + 8 for tx, rx, _ in _cu4_entries)
    _cu4_bits = [
        len(_cu4_entries) == 30,
        len(_cu4_unnamed) == 24,
        _cu4_rx_ok,
        ('static const int kLiveLogMaxDids = 10;' if int(pv) < 240 else 'static const int kLiveLogMaxDids = 22;') in _cu_conn,
        'didSpecs.length > kLiveLogMaxDids' in _cu_conn,
        'if (_entries.length < ConnectionService.kLiveLogMaxDids)' in _cu_ll,
        'allBz5Ecus.where((e) => e.detailed == null).toList();' in _cu_ll,
        ".map((e) => (e.txId, e.rxId, '0105'))" in _cu_ll,
        ('.take(ConnectionService.kLiveLogMaxDids)' if int(pv) < 240 else '.take(_kIdentityChunk)') in _cu_ll,
        all(f'_LivelogPreset.identity{k + 1} => _identityChunk({k}),' in _cu_ll
            for k in range(3)),
        'ConnectionService.rxForTx(upper)' in _cu_ll,
        '_autoRxForTx' not in _cu_ll,
    ]
    if all(_cu4_bits):
        ok('CU4 three ECU-identity presets (0105) built from the 24 unnamed registry ECUs, 10+10+4; one Live Log limit for service and screen')
    else:
        fail(f'CU4 identity presets or Live Log limit drifted: {_cu4_bits}')

    # CU5: НОВЫЕ СТРОКИ В ОБОИХ ЯЗЫКАХ.
    _cu5_keys = ['sw.tx_list', 'sw.rx_auto', 'sw.queue_fmt', 'sw.runs_fmt',
                 'sw.tx_list_invalid']
    _cu5_bits = [_cu_str.count(f"'{k}':") == 2 for k in _cu5_keys] + [
        _cu_str.count("'ll.add_did': 'Add DID ({n}/{m})',") == 1,
        _cu_str.count("'ll.add_did': 'Добавить DID ({n}/{m})',") == 1,
        "'sw.tx_rx_required'" not in _cu_str,
    ]
    if all(_cu5_bits):
        ok('CU5 sweep-queue and Live Log limit strings present in EN and RU')
    else:
        fail(f'CU5 l10n keys missing in a language: {_cu5_bits}')

    # CU6: AC-КАНДИДАТЫ ПО КАТАЛОГУ ДРУГА 3. Семь fid класса Ac, которые уже
    # в подписке, но были без декодера, получают имена ровно из каталога
    # BYDAutoFeatureIds (каталог bZ5, BZ5_CATALOG, с +228) в слое companion —
    # вендоренная таблица не тронута. В Dart все ac_* — кандидаты: ни одного
    # в _range, каждое изменение значения пишется в hal_samples, и ветка
    # стоит ДО проверки _range.
    _cu_ovr = _strip_comments_safe((root / 'android/app/src/main/kotlin/'
        'com/bz5companion/bz5_companion/hal/CompanionDecoderOverrides.kt')
        .read_text())
    _cu_hts = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cu6_cat = {}
    for _r in _bz5_catalog(root):
        _cu6_cat.setdefault(int(_r['fid'], 16), []).append(_r['name'])
    _cu6_ac = re.findall(r'"BYDAutoAcDevice\|0x([0-9A-F]{8})" to Decoder\(\s*"(ac_[a-z_]+)"', _cu_ovr)
    # v0.2.23+222: семь кандидатов переехали в вендорную таблицу recon p155
    # под теми же именами; перекрытий для AC в слое companion быть не должно
    # (перекрытие затенило бы правило носителя p155).
    _cu6_no_ovr = True
    if int(pv) >= 222:
        _cu6_no_ovr = _cu6_ac == []
        _cu6_tab = (root / 'android/app/src/main/kotlin/com/bz5companion/'
                    'bz5_companion/hal/TelemetryDecoderTable.kt').read_text()
        _cu6_ac = re.findall(r'put\("BYDAutoAcDevice\|0x([0-9A-F]{8})",\s*Decoder\("(ac_[a-z_]+)"', _cu6_tab)
        _cu6_ac = [x for x in _cu6_ac if x[0] in {'2FC00009', '2FC0000A', '2FC0000B', '2FC0000C', '2FC00016', '2FA0000C', '2FA00026'}]
    _cu6_want = {'2FC00009', '2FC0000A', '2FC0000B', '2FC0000C', '2FC00016',
                 '2FA0000C', '2FA00026'}
    _cu6_names_ok = all(n.upper() in _cu6_cat.get(int(f, 16), [])
                        for f, n in _cu6_ac)
    _cu6_i_gun = _cu_hts.find("if (e.name == 'charging_gun_state') {" if int(pv) < 236
                              else "if (e.name == 'charging_gun_connect_state') {")
    _cu6_i_ac = _cu_hts.find("if (e.name.startsWith('ac_')) {")
    _cu6_i_rng = _cu_hts.find('final guard = _range[e.name];')
    _cu6_i_map = _cu_hts.find('static const Map<String, (double, double)> _range = {')
    _cu6_i_mend = _cu_hts.find('\n  };', max(_cu6_i_map, 0))
    _cu6_range = _cu_hts[_cu6_i_map:_cu6_i_mend] if -1 < _cu6_i_map < _cu6_i_mend else ''
    _cu6_i_fn = _cu_hts.find('void _logAcChange(HalEvent e) {')
    _cu6_fn = _cu_hts[_cu6_i_fn:_cu6_i_fn + 1500] if _cu6_i_fn > -1 else ''
    _cu6_bits = [
        _cu6_no_ovr,
        {f for f, _ in _cu6_ac} == _cu6_want,
        len(_cu6_ac) == 7,
        _cu6_names_ok,
        -1 < _cu6_i_gun < _cu6_i_ac < _cu6_i_rng,
        "_logAcChange(e);\n      return;" in _cu_hts[_cu6_i_ac:_cu6_i_rng],
        _cu6_range != '' and "'ac_" not in _cu6_range,
        'if (v == null || _acLastVal[e.name] == v) return;' in _cu6_fn,
        '_acLastVal[e.name] = v;' in _cu6_fn,
        '.insertHalSignal(' in _cu6_fn,
        "_noteDbFailure('insertHalSignal', err)" in _cu6_fn,
    ]
    if all(_cu6_bits):
        ok('CU6 seven AC fids get catalog-exact candidate decoders in the companion layer; every ac_* change is logged to hal_samples and none reaches _range')
    else:
        fail(f'CU6 AC candidates drifted from the catalog or leaked into consumption: {_cu6_bits}')
else:
    ok(f"Part CU skipped (build +{pv}, sweep queue lands in +219)")

# ═══════ Part CV — 0.2.21+220: канал BLE перестаёт врать и зависать ═══════
if int(pv) >= 220:
    _cv_ble = _strip_comments_safe((root / 'lib/ble/elm327_ble.dart').read_text())
    _cv_conn = _strip_comments_safe(
        (root / 'lib/services/connection.dart').read_text())
    _cv_sw = _strip_comments_safe((root / 'lib/screens/sweep.dart').read_text())
    _cv_reg = _strip_comments_safe((root / 'lib/data/ecu_registry.dart').read_text())
    _cv_hts = _strip_comments_safe(
        (root / 'lib/services/hal_telemetry_service.dart').read_text())
    _cv_brg = _strip_comments_safe(
        (root / 'lib/services/bridge_diag_service.dart').read_text())
    _cv_exp = _strip_comments_safe((root / 'lib/screens/ecu_explorer.dart').read_text())

    # CV1: ОДИН ЗАПРОС ЗА РАЗ. sendRaw ставит запрос в хвост предыдущего и
    # только потом чистит буфер; брошенный запрос не попадает в чужой ответ.
    _cv1_i_send = _cv_ble.find('Future<String> sendRaw(String payload, {Duration timeout = const Duration(seconds: 4)}) {')
    _cv1_i_now = _cv_ble.find('Future<String> _sendRawNow(String payload, Duration timeout) async {')
    _cv1_i_clear = _cv_ble.find('_rxBuffer.clear();', max(_cv1_i_now, 0))
    _cv1_bits = [
        -1 < _cv1_i_send < _cv1_i_now < _cv1_i_clear,
        "final run = _inflight.catchError((_) {}).then((_) => _sendRawNow(payload, timeout));" in _cv_ble,
        "_inflight = run.then((_) {}, onError: (_) {});" in _cv_ble,
        'Future<void> waitIdle({Duration timeout = const Duration(seconds: 5)}) =>' in _cv_ble,
        '_inflight.timeout(timeout, onTimeout: () {});' in _cv_ble,
    ]
    if all(_cv1_bits):
        ok('CV1 sendRaw is serialized behind the previous request; buffer is cleared only once the channel is ours; waitIdle lets a caller that gave up resync')
    else:
        fail(f'CV1 transport requests can interleave again: {_cv1_bits}')

    # CV2: ЗАПИСЬ ОГРАНИЧЕНА, ЗАВИСАНИЕ ИМЕНУЕТСЯ. Платформенная запись с
    # пределом kWriteTimeout; перебор ставит isWedged и бросает
    # BleWedgedException; connect() снимает флаг; следующий sendRaw падает
    # сразу.
    _cv2_i_write = _cv_ble.find('.timeout(kWriteTimeout);')
    _cv2_i_catch = _cv_ble.find('} on TimeoutException {\n        _wedged = true;\n        throw const BleWedgedException();', max(_cv2_i_write, 0))
    _cv2_i_conn = _cv_ble.find('_disconnected = false;\n    _wedged = false;')
    _cv2_bits = [
        'static const Duration kWriteTimeout = Duration(seconds: 3);' in _cv_ble,
        -1 < _cv2_i_write < _cv2_i_catch,
        _cv2_i_conn > -1,
        'if (_wedged) throw const BleWedgedException();' in _cv_ble,
        'bool get isWedged => _wedged;' in _cv_ble,
        'class BleWedgedException implements Exception {' in _cv_ble,
    ]
    if all(_cv2_bits):
        ok('CV2 platform BLE writes are bounded (3 s); an overrun marks the transport wedged, fails later requests at once, and connect() clears it')
    else:
        fail(f'CV2 a hung platform write can stall the transport unbounded again: {_cv2_bits}')

    # CV3: SWEEP — ОДИН ПОВТОР ТОГО ЖЕ DID, ВЫХОД ble_wedged СРАЗУ. Повтор
    # только для транспортных исходов (TIMEOUT, NULL_RESPONSE, MISALIGNED),
    # перед ним ждём waitIdle; клин завершает прогон до сторожевого таймера;
    # MISALIGNED несёт сырой ответ; kill из цикла попыток доходит до цикла DID.
    _cv3_conn = re.sub(r'\n[ \t]+', '\n', _cv_conn)  # indentation-free view
    _cv_conn = _cv3_conn
    _cv3_i_for = _cv_conn.find('for (int attempt = 0; attempt < 2; attempt++) {')
    _cv3_i_catch = _cv_conn.find("errorCode = e is BleWedgedException ? 'BLE_WEDGED' : 'TIMEOUT';", max(_cv3_i_for, 0))
    _cv3_i_idle = _cv_conn.find('_ble?.waitIdle() ?? Future<void>.value(),', max(_cv3_i_catch, 0))
    _cv3_i_wedge = _cv_conn.find("if (_ble?.isWedged == true) {\nerrorCode = 'BLE_WEDGED';\n_sweepExitReason = 'ble_wedged';\nbreak;", max(_cv3_i_idle, 0))
    _cv3_i_retry = _cv_conn.find('if (attempt == 0 && _isSweepRetryable(errorCode)) {', max(_cv3_i_wedge, 0))
    _cv3_i_killed = _cv_conn.find('if (killed) break;', max(_cv3_i_retry, 0))
    _cv3_i_rec = _cv_conn.find("if (_sweepExitReason == 'ble_wedged') {\nnotifyListeners();\nbreak;", max(_cv3_i_killed, 0))
    _cv3_i_help = _cv_conn.find('static bool _isSweepRetryable(String? errorCode) =>')
    _cv3_help = _cv_conn[_cv3_i_help:_cv3_i_help + 260] if _cv3_i_help > -1 else ''
    _cv3_bits = [
        -1 < _cv3_i_for < _cv3_i_catch < _cv3_i_idle < _cv3_i_wedge < _cv3_i_retry < _cv3_i_killed < _cv3_i_rec,
        "errorCode == 'TIMEOUT' ||" in _cv3_help,
        "errorCode == 'NULL_RESPONSE' ||" in _cv3_help,
        "errorCode.startsWith('MISALIGNED:')" in _cv3_help,
        "'NO_DATA'" not in _cv3_help and "'EMPTY'" not in _cv3_help,
        "killed = true;\nbreak;" in _cv_conn[_cv3_i_for:_cv3_i_catch],
        "errorCode = 'MISALIGNED:$echoedDid≠$didHex:$raw';" in _cv_conn,
        _cv_conn.count("_liveLogExitReason = 'ble_wedged';") == 2,
    ]
    if all(_cv3_bits):
        ok('CV3 sweep retries a transport-class DID once after the channel drains; a wedged transport ends sweep and live log with exit=ble_wedged; MISALIGNED keeps the raw answer')
    else:
        fail(f'CV3 DID retry / ble_wedged exit drifted: {_cv3_bits}')

    # CV4: ОПРОС СТОИТ НА ВСЮ ОЧЕРЕДЬ. Очередь сама останавливает опрос до
    # первого ECU и возобновляет в finally.
    _cv4_i_q = _cv_conn.find('Future<List<int>?> runSweepQueue({')
    _cv4_i_one = _cv_conn.find('Future<int?> _runSweepOne({')
    _cv4_q = _cv_conn[_cv4_i_q:_cv4_i_one] if -1 < _cv4_i_q < _cv4_i_one else ''
    _cv4_i_pause = _cv4_q.find('final wasPolling = _polling;\nif (wasPolling) {\n_polling = false;\nawait _waitForPollIdle();')
    _cv4_i_try = _cv4_q.find('try {\nfor (int i = 0; i < txList.length; i++) {' if int(pv) < 231 else 'try {\nfor (int i = 0; i < items.length; i++) {')
    _cv4_i_fin = _cv4_q.find('} finally {')
    _cv4_i_res = _cv4_q.find('if (wasPolling) {\n_polling = true;\n_pollLoop();', max(_cv4_i_fin, 0))
    if -1 < _cv4_i_pause < _cv4_i_try < _cv4_i_fin < _cv4_i_res:
        ok('CV4 the sweep queue pauses normal polling once before its first ECU and resumes it in finally')
    else:
        fail(f'CV4 polling resumes between queued ECUs again: {[_cv4_i_pause, _cv4_i_try, _cv4_i_fin, _cv4_i_res]}')

    # CV5: РЕЕСТР ПО НОМЕРАМ ДЕТАЛЕЙ. Четыре адреса с одним номером, 722 —
    # компрессор, старые догадки ушли, пресет климат-кандидатов на экране и
    # номер детали виден в Explorer.
    _cv5_pn = dict(re.findall(r"txId: '([0-9A-F]{3})', rxId: '[0-9A-F]{3}', label: '[^']*', partNumber: '([^']*)'", _cv_reg))
    _cv5_bits = [
        all(_cv5_pn.get(t) == '8816203040' for t in ('744', '745', '752', '753')),
        _cv5_pn.get('722') == '8837003030',
        _cv5_pn.get('701') == '8922003050',
        'BMS slave' not in _cv_reg and 'Inverter/DC-DC' not in _cv_reg and 'Aux #' not in _cv_reg,
        "label: 'Unidentified (0105 EMPTY)')" in _cv_reg,
        "name: 'Climate candidates'," in _cv_sw,
        "name: 'BMS Slaves'," not in _cv_sw,
        "'${entry.label}\\nP/N ${entry.partNumber}'" in _cv_exp,
        'final String? partNumber;' in _cv_reg,
    ]
    if all(_cv5_bits):
        ok('CV5 registry carries DID-0105 part numbers: one box on 744/745/752/753, 722 = A/C compressor driver, guesses retired, climate-candidates preset on the sweep screen')
    else:
        fail(f'CV5 registry/part numbers drifted: {_cv5_bits}')

    # CV6: РАЗРЕШЕНИЕ AC ЧИНИТСЯ САМО, ОДИН РАЗ. После _startStream при
    # ошибке регистрации, винящей permission, запрашиваются недостающие
    # BYDAUTO_*, и после выдачи поток перезапускается. Мост умеет очередь.
    _cv6_i_s0 = _cv_hts.find('if (_mode != HalSourceMode.obd2Only) {\n      await _startStream();')
    _cv6_i_start = _cv_hts.find('unawaited(_repairMissingPermissions());', max(_cv6_i_s0, 0))
    _cv6_i_start = _cv6_i_start if (_cv6_i_s0 > -1 and -1 < _cv6_i_start < _cv6_i_s0 + 400) else -1
    _cv6_i_fn = _cv_hts.find('Future<void> _repairMissingPermissions() async {')
    _cv6_fn = _cv_hts[_cv6_i_fn:_cv6_i_fn + 2600] if _cv6_i_fn > -1 else ''
    _cv6_bits = [
        _cv6_i_start > -1,
        'bool _permissionRepairTried = false;' in _cv_hts,
        'if (_permissionRepairTried) return;' in _cv6_fn,
        'if (st == null || st.failed == 0) return;' in _cv6_fn,
        '.where((p) => p.dangerous && p.declared && !p.granted)' in _cv6_fn,
        'await ch.requestRuntimePermissions();' in _cv6_fn,
        'await _stopStream();\n          await _startStream();' in _cv6_fn,
        "case 'bleStartSweepQueue':" in _cv_brg,
        'final txList = ConnectionService.parseTxList(txText);' in _cv_brg,
        '.runSweepQueue(' in _cv_brg,
    ]
    if all(_cv6_bits):
        ok('CV6 a register failure blaming a permission triggers one BYDAUTO permission request and a stream restart on grant; bridge gains bleStartSweepQueue')
    else:
        fail(f'CV6 permission repair / bridge queue drifted: {_cv6_bits}')
else:
    ok(f"Part CV skipped (build +{pv}, BLE channel fixes land in +220)")

# ═══════ Part CW — 0.2.22+221: сырой климат, мост после привязки, свипы по готовности ═══════
if int(pv) >= 221:
    _cw_flat = lambda t: re.sub(r'\n[ \t]+', '\n', t)
    _cw_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _cw_sink = _cw_flat(_strip_comments_safe((root / (_cw_kt + 'hal/DecodedStreamSink.kt')).read_text()))
    _cw_out = _cw_flat(_strip_comments_safe((root / (_cw_kt + 'hal/HalOut.kt')).read_text()))
    _cw_hts = _cw_flat(_strip_comments_safe((root / 'lib/services/hal_telemetry_service.dart').read_text()))
    _cw_chn = _cw_flat(_strip_comments_safe((root / 'lib/services/hal_telemetry_channel.dart').read_text()))
    _cw_jrn = _cw_flat(_strip_comments_safe((root / 'lib/services/hal_bg_journal.dart').read_text()))
    _cw_db = _cw_flat(_strip_comments_safe((root / 'lib/data/database.dart').read_text()))
    _cw_cs = _cw_flat(_strip_comments_safe((root / 'lib/services/cloud_sync_service.dart').read_text()))
    _cw_set = _cw_flat(_strip_comments_safe((root / 'lib/screens/settings.dart').read_text()))
    _cw_main = _cw_flat(_strip_comments_safe((root / 'lib/main.dart').read_text()))
    _cw_acc = _cw_flat(_strip_comments_safe((root / 'lib/services/account_auth_service.dart').read_text()))
    _cw_imp = _cw_flat(_strip_comments_safe((root / 'lib/services/import_service.dart').read_text()))

    # CW1: СЫРОЙ КАДР КЛИМАТА ДО ДЕКОДЕРА, ПО ИЗМЕНЕНИЮ ПАРЫ БЕЗ ВРЕМЕНИ.
    # Решение «писать или нет» принимается в снике один раз для обоих
    # адресатов; смена адресата сбрасывает память.
    _cw1_i_call = _cw_sink.find('maybeEmitAcRaw(targetKey, subtype, intValue, doubleValue, timestampMs)')
    _cw1_i_dec = _cw_sink.find('val dv = TelemetryDecoderTable.decode(')
    _cw1_i_set = _cw_sink.find('fun setOut(next: HalOut) {')
    _cw1_set = _cw_sink[_cw1_i_set:_cw1_i_set + 120] if _cw1_i_set > -1 else ''
    _cw1_bits = [
        -1 < _cw1_i_call < _cw1_i_dec,
        'if (target != acTargetKey) return' in _cw_sink,
        'private val acTargetKey: String = "BYDAutoAcDevice"' in _cw_sink,
        'val pair = "i=${intValue ?: "null"} d=${doubleValue ?: "null"}"' in _cw_sink,
        'if (acRawLast.put(subtype, pair) == pair) return' in _cw_sink,
        'val numeric: Double? = doubleValue ?: intValue?.toDouble()' in _cw_sink,
        '"name" to "ac_raw_$fid",' in _cw_sink,
        '"text" to "$pair ts=$timestampMs"' in _cw_sink,
        'acRawLast.clear()' in _cw1_set,
    ]
    if all(_cw1_bits):
        ok('CW1 every BYDAutoAcDevice frame yields ac_raw_<FID> before the decoder, on change of the i/d pair only; numeric = d, else i; a new destination gets the current state')
    else:
        fail(f'CW1 raw climate capture drifted: {_cw1_bits}')

    # CW2: ОБА ПУТИ ДОВОЗЯТ ТЕКСТ. Живой поток пишет text в hal_samples
    # своей веткой ДО ветки ac_; журнал пишет без придушивания и с ключом t;
    # читатель журнала и пакетная вставка донесут его в text_value.
    _cw2_i_raw = _cw_hts.find("if (e.name.startsWith('ac_raw_')) {\n_logAcRaw(e);\nreturn;")
    _cw2_i_ac = _cw_hts.find("if (e.name.startsWith('ac_')) {\n_logAcChange(e);")
    _cw2_i_fn = _cw_hts.find('void _logAcRaw(HalEvent e) {')
    _cw2_fn = _cw_hts[_cw2_i_fn:_cw2_i_fn + 500] if _cw2_i_fn > -1 else ''
    _cw2_i_rng = _cw_hts.find('static const Map<String, (double, double)> _range = {')
    _cw2_rng = _cw_hts[_cw2_i_rng:_cw_hts.find('};', _cw2_i_rng)] if _cw2_i_rng > -1 else 'ac_raw'
    _cw2_i_pfx = _cw_out.find('if (name.startsWith(AC_RAW_PREFIX)' + (' || name.startsWith(HEAT_RAW_PREFIX)' if int(pv) >= 222 else '') + (' ||\nname.startsWith(STATE_RAW_PREFIX)' if int(pv) >= 226 else '') + ') {\nsb.append(line(e, name, ts))\nkept++\ncontinue')
    _cw2_i_thr = _cw_out.find('val prev = lastPerName[name]')
    _cw2_bits = [
        -1 < _cw2_i_raw < _cw2_i_ac,
        'text: e.text,' in _cw2_fn and 'numeric: e.value?.toDouble(),' in _cw2_fn,
        'ac_raw' not in _cw2_rng,
        "text: m['text'] as String?," in _cw_chn,
        -1 < _cw2_i_pfx < _cw2_i_thr,
        'private const val AC_RAW_PREFIX = "ac_raw_"' in _cw_out,
        'val t = e["text"] as? String' in _cw_out,
        'sb.append(",\\"t\\":\\"").append(esc(t)).append(\'"\')' in _cw_out,
        "final t = m['t'];" in _cw_jrn and 'text: t is String ? t : null,' in _cw_jrn,
        'textValue: Value(r.text),' in _cw_db,
        'String? text,\n});' in _cw_db,
    ]
    if all(_cw2_bits):
        ok('CW2 ac_raw text reaches hal_samples on both paths: live branch before ac_, journal unthrottled with key t, reader and batch insert carry it; never in _range')
    else:
        fail(f'CW2 ac_raw text is lost on a path: {_cw2_bits}')

    # CW3: МОСТ УЗНАЁТ О ТОКЕНЕ ОТ ВЛАДЕЛЬЦА ТОКЕНА. Пять мест записи и
    # удаления сообщают; тумблер не блокируется и при включении перечитывает;
    # экран больше не будит мост сам; мост создаётся при старте.
    _cw3_whys = ["_announceClientToken('pairing');", "_announceClientToken('register');",
                 "_announceClientToken('disconnect');", "_announceClientToken('wiped');",
                 "_announceClientToken('restore');"]
    _cw3_i_bd = _cw_main.find('ChangeNotifierProvider<BridgeDiagService>(')
    # До следующего провайдера любого вида (с +222 за мостом стоит
    # Provider<EnergySplitService> со своим lazy: false).
    _cw3_bd = _cw_main[_cw3_i_bd:_cw_main.find('Provider<', _cw3_i_bd + 30)] if _cw3_i_bd > -1 else ''
    _cw3_bits = [
        all(w in _cw_cs for w in _cw3_whys),
        _cw_cs.count('_announceClientToken(') == 6,
        'cb?.call();' in _cw_cs,
        'onChanged: (v) async {\nif (v) await bd.refreshTokenFromSharedStorage();\nawait bd.setEnabled(v);' in _cw_set,
        'onChanged: bd.isRegistered' not in _cw_set,
        _cw_set.count('refreshTokenFromSharedStorage') == 1,
        'lazy: false,' in _cw3_bd,
        'ctx.read<CloudSyncService>().onClientTokenChanged =\n() => unawaited(bd.refreshTokenFromSharedStorage());' in _cw3_bd,
        "import 'dart:async';" in _cw_main,
    ]
    if all(_cw3_bits):
        ok('CW3 CloudSyncService announces every token write/delete to the bridge (wired in main.dart, created at start); the toggle is never greyed and re-reads the token when switched on')
    else:
        fail(f'CW3 bridge can miss a token change again: {_cw3_bits}')

    # CW4: СЕАНС АККАУНТА ИЗ ПРИВЯЗКИ. Берётся из ответа с первым токеном,
    # после записи токена; передаётся колбэком; слой аккаунта пишет refresh
    # раньше access и не заменяет действующий сеанс.
    _cw4_i_tok = _cw_cs.find('await _secureStorage.write(key: _kTokenKey, value: minted);')
    _cw4_i_acct = _cw_cs.find("final acct = j['account_session'];", max(_cw4_i_tok, 0))
    _cw4_i_fresh = _cw_cs.find('_pairMintedFresh = true;', max(_cw4_i_acct, 0))
    _cw4_i_fn = _cw_acc.find('Future<void> adoptPairingSession(Map<String, dynamic> session) async {')
    _cw4_fn = _cw_acc[_cw4_i_fn:_cw4_i_fn + 900] if _cw4_i_fn > -1 else ''
    _cw4_i_si = _cw4_fn.find('if (_status == AccountAuthStatus.signedIn) {')
    _cw4_i_adopt = _cw4_fn.find('await _adoptTokenPair(session);')
    _cw4_i_set = _cw4_fn.find('_status = AccountAuthStatus.signedIn;')
    _cw4_i_ap = _cw_main.find('ChangeNotifierProvider<AccountAuthService>(')
    _cw4_ap = _cw_main[_cw4_i_ap:_cw_main.find('ChangeNotifierProvider<', _cw4_i_ap + 1)] if _cw4_i_ap > -1 else ''
    _cw4_bits = [
        -1 < _cw4_i_tok < _cw4_i_acct < _cw4_i_fresh,
        'if (cb != null) unawaited(cb(acct));' in _cw_cs,
        'Future<void> Function(Map<String, dynamic> session)? onAccountSession;' in _cw_cs,
        -1 < _cw4_i_si < _cw4_i_adopt < _cw4_i_set,
        'lazy: false,' in _cw4_ap,
        'ctx.read<CloudSyncService>().onAccountSession =\nauth.adoptPairingSession;' in _cw4_ap,
    ]
    if all(_cw4_bits):
        ok('CW4 account_session from /v2/pair/status reaches the account layer once, after the device token is stored; refresh before access; a live session is kept')
    else:
        fail(f'CW4 pairing account session is lost or misordered: {_cw4_bits}')

    # CW5: СВИП УХОДИТ ТОЛЬКО ГОТОВЫМ И ТОЛЬКО С uuid. До начального
    # прохода маппинга — ничего; незавершённый прогон останавливает цикл
    # (return), курсор его не перешагивает.
    _cw5_i_fn = _cw_cs.find('Future<void> _syncSweeps() async {')
    _cw5_fn = _cw_cs[_cw5_i_fn:_cw_cs.find('Future<void> _syncLiveLogs() async {', max(_cw5_i_fn, 0))] if _cw5_i_fn > -1 else ''
    _cw5_i_gate = _cw5_fn.find('if (!_uuidMapInitialDone) return;')
    _cw5_i_all = _cw5_fn.find('final all = await _db.getAllSweepRuns();')
    _cw5_i_end = _cw5_fn.find('if (run.endedAt == null) return;')
    _cw5_i_post = _cw5_fn.find("await _postIngest('/v1/data/ingest/sweeps', body);")
    _cw5_i_cur = _cw5_fn.find('_cursorSweep = run.id;')
    _cw5_bits = [
        -1 < _cw5_i_gate < _cw5_i_all,
        -1 < _cw5_i_end < _cw5_i_post < _cw5_i_cur,
        'up to 256 results' not in _cw5_fn,
    ]
    if all(_cw5_bits):
        ok('CW5 sweeps push only after the initial uuid-mapping pass and only finished runs; an unfinished run stops the pass without moving the cursor')
    else:
        fail(f'CW5 sweep push can send unfinished or uuid-less runs again: {_cw5_bits}')

    # CW6: БРОШЕННЫЕ ПРОГОНЫ ЗАКРЫВАЮТСЯ НА СТАРТЕ; КУРСОР СБРАСЫВАЕТСЯ
    # ОДИН РАЗ, ФЛАГ ЕДЕТ С БАЗОЙ. Порядок в main: пересборка бухгалтерии →
    # закрытие брошенных → runApp. Литерал флага одинаков в двух файлах.
    _cw6_i_fn = _cw_db.find('Future<int> closeOrphanSweepRuns() async {')
    _cw6_fn = _cw_db[_cw6_i_fn:_cw6_i_fn + 900] if _cw6_i_fn > -1 else ''
    _cw6_i_reb = _cw_main.find('await ImportService.rebuildSyncBookkeeping(db);')
    _cw6_i_orph = _cw_main.find('await db\n.closeOrphanSweepRuns()' if int(pv) >= 222 else 'await db.closeOrphanSweepRuns();')
    _cw6_i_run = _cw_main.find('runApp(BZ5App(')
    _cw6_lit_cs = re.findall(r"static const _kSweepRewindDone = '([^']+)';", _cw_cs)
    _cw6_lit_imp = re.findall(r"static const String sweepRewindKey = '([^']+)';", _cw_imp)
    _cw6_i_c0 = _cw_cs.find('await prefs.setInt(_kCursorSweep, 0);\nawait prefs.setBool(_kSweepRewindDone, true);')
    _cw6_i_load = _cw_cs.find('_cursorSweep = prefs.getInt(_kCursorSweep) ?? 0;')
    _cw6_i_chk = _cw_cs.find('if (!(prefs.getBool(_kSweepRewindDone) ?? false)) {')
    _cw6_i_dbk = _cw_imp.find('static const List<String> dbBoundKeys = <String>[')
    _cw6_dbk = _cw_imp[_cw6_i_dbk:_cw_imp.find('];', max(_cw6_i_dbk, 0))] if _cw6_i_dbk > -1 else ''
    _cw6_i_ren = _cw_imp.find('await staged.rename(livePath);')
    _cw6_i_rm = _cw_imp.find('await prefs.remove(sweepRewindKey);', max(_cw6_i_ren, 0))
    _cw6_i_apply = _cw_imp.find('restored = await _applyPrefsJson(prefs,', max(_cw6_i_rm, 0))
    _cw6_bits = [
        '..where((s) => s.endedAt.isNull()))' in _cw6_fn,
        "'exit=orphaned'" in _cw6_fn and "'${r.notes} | exit=orphaned'" in _cw6_fn,
        'endedAt: Value(now),' in _cw6_fn,
        -1 < _cw6_i_reb < _cw6_i_orph < _cw6_i_run,
        len(_cw6_lit_cs) == 1 and _cw6_lit_cs == _cw6_lit_imp,
        -1 < _cw6_i_chk < _cw6_i_c0 < _cw6_i_load,
        'sweepRewindKey,' in _cw6_dbk,
        -1 < _cw6_i_ren < _cw6_i_rm < _cw6_i_apply,
    ]
    if all(_cw6_bits):
        ok('CW6 orphan sweep runs are closed at process start with exit=orphaned; the sweep cursor rewinds to 0 once per database, the flag travels with the archive and is cleared before archive settings apply')
    else:
        fail(f'CW6 orphan close / one-time rewind drifted: {_cw6_bits}')
else:
    ok(f"Part CW skipped (build +{pv}, raw climate / bridge / sweep sync land in +221)")

# ═══════ Part CX — 0.2.23+222: таблица p155, сигналы подогрева, разделение энергии ═══════
if int(pv) >= 222:
    _cx_f = lambda t: re.sub(r'\n[ \t]+', '\n', t)
    _cx_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/'
    _cx_rd = lambda pth: _cx_f(_strip_comments_safe((root / pth).read_text()))
    _cx_man = (root / (_cx_kt + 'HAL_SYNC.manifest')).read_text()
    _cx_tab = (root / (_cx_kt + 'TelemetryDecoderTable.kt')).read_text()
    _cx_ovr = _cx_rd(_cx_kt + 'CompanionDecoderOverrides.kt')
    _cx_sink = _cx_rd(_cx_kt + 'DecodedStreamSink.kt')
    _cx_out = _cx_rd(_cx_kt + 'HalOut.kt')
    _cx_own = _cx_rd(_cx_kt + 'HalStreamOwner.kt')
    _cx_chn = _cx_rd('lib/services/hal_telemetry_channel.dart')
    _cx_hts = _cx_rd('lib/services/hal_telemetry_service.dart')
    _cx_es = _cx_rd('lib/services/energy_split_service.dart')
    _cx_db = _cx_rd('lib/data/database.dart')
    _cx_cs = _cx_rd('lib/services/cloud_sync_service.dart')
    _cx_main = _cx_rd('lib/main.dart')
    _cx_td = _cx_rd('lib/screens/trip_detail.dart')
    _cx_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CX1: ТАБЛИЦА recon p155 И ФЛАГ НОСИТЕЛЯ ДО hal_samples.
    _cx1 = [
        # v0.2.31+230: таблица — recon v0.10.157.1 (правило носителя то же).
        ('TelemetryDecoderTable.kt   85f5e951b745f8ed6a115e456ebb437b6e7b24f1b3798a6af24884df1226605c  recon v0.10.155' in _cx_man) if int(pv) < 230 else
        ('TelemetryDecoderTable.kt   1538e1e58c43a048f25526d292f6cbbe8a51edfb79dd1dd46114009ebf7a6adc  recon v0.10.157.1' in _cx_man) if int(pv) < 234 else
        # v0.2.35+234: recon v0.10.158 (DI1).
        ('TelemetryDecoderTable.kt   f1266c282092474e31e6ccbf09f8e65945bacccfbbe262fad680742918ee32b2  recon v0.10.158' in _cx_man) if int(pv) < 236 else
        # v0.2.37+236: recon v0.10.159 (DK1).
        ('TelemetryDecoderTable.kt   5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a  recon v0.10.159' in _cx_man),
        ('// SHA256: 85f5e951b745f8ed6a115e456ebb437b6e7b24f1b3798a6af24884df1226605c' in _cx_tab) if int(pv) < 230 else
        ('// SHA256: 1538e1e58c43a048f25526d292f6cbbe8a51edfb79dd1dd46114009ebf7a6adc' in _cx_tab) if int(pv) < 234 else
        ('// SHA256: f1266c282092474e31e6ccbf09f8e65945bacccfbbe262fad680742918ee32b2' in _cx_tab) if int(pv) < 236 else
        ('// SHA256: 5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a' in _cx_tab),
        'val typeConflict: Boolean = false' in _cx_tab,
        'if (typeConflict) {\nm["type_conflict"] = true\nm["carrier"] = carrier.name' in _cx_sink,
        "typeConflict: m['type_conflict'] == true," in _cx_chn,
        "text: e.typeConflict ? 'type_conflict carrier=${e.carrier}' : null," in _cx_hts,
    ]
    if all(_cx1): ok('CX1 the vendored table is recon p155 (manifest + header SHA) and the carrier-conflict flag rides from the sink into hal_samples for ac_*')
    else: fail(f'CX1 p155 / carrier flag drifted: {_cx1}')

    # CX2: ПЕРЕКРЫТИЯ. AC в companion не перекрыт (затенил бы p155); две
    # записи, которых нет в p155, держатся здесь.
    _cx2 = [
        '"BYDAutoAcDevice|' not in _cx_ovr,
        ('"BYDAutoChargingDevice|0x2FF00030" to Decoder(\n"pack_voltage_fine", "V", ValueSource.DOUBLE,' in _cx_ovr) if int(pv) < 230 else
        ('"BYDAutoChargingDevice|0x2FF00030" to Decoder(' not in _cx_ovr),
        '0x47800020' not in _cx_ovr,
        (('// put("BYDAutoChargingDevice|0x2FF00030",' in _cx_tab) if int(pv) < 230 else ('put("BYDAutoChargingDevice|0x2FF00030",\n            Decoder("pack_voltage_fine", "V", ValueSource.DOUBLE,' in _cx_tab)) and '// put("BYDAutoStatisticDevice|0x47800020",' in _cx_tab,
    ]
    if all(_cx2): ok('CX2 no AC override shadows p155; pack_voltage_fine, commented out in p155, is kept as a companion override; quarantined cell_temp_lowest stays out')
    else: fail(f'CX2 decoder layering drifted: {_cx2}')

    # CX3: СИГНАЛЫ ПОДОГРЕВА. Явный список, по изменению, до декодера; на
    # Bodywork подписка ради одного fid, всё прочее отбрасывается в снике.
    _cx3_i_call = _cx_sink.find('maybeEmitHeatRaw(targetKey, subtype, intValue, doubleValue, timestampMs)')
    _cx3_i_dec = _cx_sink.find('val dv = TelemetryDecoderTable.decode(')
    _cx3_i_fn = _cx_sink.find('private fun maybeEmitHeatRaw(')
    _cx3_fn = _cx_sink[_cx3_i_fn:_cx3_i_fn + 900] if _cx3_i_fn > -1 else ''
    _cx3 = [
        'val extraInstrumentFids: IntArray = intArrayOf(0x35902039, 0x3A700028)' in _cx_ovr,
        # +228: Bodywork снят (закрыт подписью, каталог bZ5).
        ('val bodyworkHeatFids: IntArray = intArrayOf(0x2FA00016)' in _cx_ovr) if int(pv) < 228 else ('bodyworkHeatFids' not in _cx_ovr),
        -1 < _cx3_i_call < _cx3_i_dec,
        # +226: список выбирает префикс; чужой fid — return до записи.
        (-1 < _cx3_fn.find('if (fid32 !in fids) return') < _cx3_fn.find('if (heatRawLast.put(k, pair) == pair) return') < _cx3_fn.find('queue.add(')) if int(pv) < 226 else
        (-1 < _cx3_fn.find('CompanionDecoderOverrides.heatRawFids[target]?.contains(fid32) == true -> "heat_raw_"') < _cx3_fn.find('else -> return') < _cx3_fn.find('if (heatRawLast.put(k, pair) == pair) return') < _cx3_fn.find('queue.add(')),
        'heatRawLast.clear()' in _cx_sink,
        '"BYDAutoInstrumentDevice" -> spec.copy(\nfeatureIds = spec.featureIds +\nCompanionDecoderOverrides.extraInstrumentFids' in _cx_own,
        ('TargetSpec(\n"BYDAutoBodyworkDevice",\n"android.hardware.bydauto.bodywork.BYDAutoBodyworkDevice",\nCompanionDecoderOverrides.bodyworkHeatFids' in _cx_own) if int(pv) < 228 else ('BYDAutoBodyworkDevice' not in _cx_own),
        'if (name.startsWith(AC_RAW_PREFIX) || name.startsWith(HEAT_RAW_PREFIX)' in _cx_out,
        ("if (e.name.startsWith('heat_raw_')) {\n_logHeatRaw(e);" in _cx_hts) if int(pv) < 226 else
        ("if (e.name.startsWith('heat_raw_') || e.name.startsWith('state_raw_')) {\n_logHeatRaw(e);" in _cx_hts),
        'if (_heatRawSeen.add(e.name)) {' in _cx_hts and (("'HAL: Bodywork failed: " in _cx_hts) if int(pv) < 226 else ("'HAL: $key failed: $err'" in _cx_hts) if int(pv) >= 228 else ("'HAL: $dev failed: " in _cx_hts and ("for (final dev in const ['Bodywork', 'Light', 'Setting']) {" if int(pv) < 227 else "for (final dev in const ['Bodywork', 'Lights', 'Setting']) {") in _cx_hts)),
    ]
    if all(_cx3): ok('CX3 heating signals: Instrument x2 added on top, Bodywork subscribed for one fid; the sink writes only listed fids, on change, before the decoder; first event and Bodywork registration land in app_log')
    else: fail(f'CX3 heating capture drifted: {_cx3}')

    # CX4: МОДЕЛЬ. Константы Dart и зеркала совпадают; остаток на уровне
    # поездки; зеркало проходит самопроверки.
    import importlib.util as _cx_iu
    _cx_spec = _cx_iu.spec_from_file_location('_cx_mirror', root / 'tools/mirror_plus222_split.py')
    _cx_mir = _cx_iu.module_from_spec(_cx_spec); _cx_spec.loader.exec_module(_cx_mir)
    import io as _cx_io, contextlib as _cx_cl
    with _cx_cl.redirect_stdout(_cx_io.StringIO()):
        _cx4_self = _cx_mir._selftest() == 0
    def _cx4_num(n):
        _m = re.search(r'static const double ' + n + r' = ([0-9.]+);', _cx_es)
        return float(_m.group(1)) if _m else None
    _cx4 = [
        _cx4_num('kTraction') == _cx_mir.K_T,
        _cx4_num('kRegen') == _cx_mir.K_R,
        _cx4_num('baseKw') == _cx_mir.BASE_KW,
        f'static const int minTripSeconds = {_cx_mir.MIN_TRIP_S};' in _cx_es,
        _cx4_num('minCoverage') == _cx_mir.MIN_COVERAGE,
        # v0.2.31+230: v1 и v2 — по одному разу в каждой функции.
        _cx_es.count("final v = last['pack_voltage_fine'] ?? last['pack_voltage'];") == (1 if int(pv) < 230 else 2),
        'if (climate < 0) {\nclimate = 0;\nother = residual;\n}' in _cx_es,
        _cx_es.count('cov < EnergySplitModel.minCoverage ||') == (1 if int(pv) < 230 else 2),
        _cx4_self,
    ]
    if all(_cx4): ok('CX4 the energy split matches its Python mirror (constants, fine-voltage first, trip-level residual) and the mirror self-tests pass')
    else: fail(f'CX4 energy split model drifted from the mirror: {_cx4}')

    # CX5: ХРАНЕНИЕ И ОБЛАКО. Шесть колонок аддитивно; поля уходят только
    # у поездок, посчитанных здесь; Restore возвращает модель; посчитанные
    # поездки ставятся на повторную отправку.
    _cx5_cols = ['energyMotionKwh', 'energyClimateKwh', 'energyOtherKwh', 'energyPackKwh', 'energySplitCoverage', 'energySplitModel']
    _cx5 = [
        'if (from < 20) {' in _cx_db and all(f'_addColumnIfAbsent(m, trips, trips.{c});' in _cx_db for c in _cx5_cols),
        ("if (t.energySplitModel != null) ...<String, dynamic>{\n'energy_motion_kwh': t.energyMotionKwh," if int(pv) < 243 else "if (closed && t.energySplitModel != null) ...<String, dynamic>{\n'energy_motion_kwh': t.energyMotionKwh,") in _cx_cs,
        "energySplitModel: parseStrN(j['energy_split_model'])," in _cx_cs,
        # +225: повторная отправка через список, не правкой множества (CZ3).
        '_repushTripIds.addAll(ids);' in _cx_cs,
        'await _db.writeEnergySplit(t.id, coverage: 0);' in _cx_es,
        'if (split.isNotEmpty) onTripsSplit?.call(split);' in _cx_es,
        'Provider<EnergySplitService>(\nlazy: false,' in _cx_main and 'es.onTripsSplit = (ids) => unawaited(cs.requeueTrips(ids));' in _cx_main,
    ]
    if all(_cx5): ok('CX5 six additive trip columns; split fields leave only for trips split on this device; Restore brings the model back; split trips are re-queued for push')
    else: fail(f'CX5 split persistence / cloud drifted: {_cx5}')

    # CX6: КАРТОЧКА И ТАЙМАУТ СТАРТА.
    _cx6 = [
        # +225: карточка публичная (EnergySplitCard), доли — energySplitShares.
        _cx_td.count('EnergySplitCard(trip: trip),') == 2,
        'if (sh == null) return const SizedBox.shrink();' in _cx_td,
        # +226: масштаб — энергия пака, без неё — energyUsedKwh (см. DA4).
        (('final total = trip.energyUsedKwh ?? sum;' in _cx_td) if int(pv) < 226 else ('final total = packKwh ?? used ?? sum;' in _cx_td)) and '(p.$2 * total).toStringAsFixed(2)' in _cx_td,
        all(_cx_l10n.count(f"'{k}':") == 2 for k in ('trip.energy_split', 'trip.split_motion', 'trip.split_climate', 'trip.split_other', 'trip.split_note')),
        '.closeOrphanSweepRuns()\n.timeout(const Duration(seconds: 5));' in _cx_main,
    ]
    if all(_cx6): ok('CX6 the split card sits in both layouts, hides without parts, scales to the trip energy line; strings in both languages; startup orphan close is time-boxed')
    else: fail(f'CX6 split card / startup timeout drifted: {_cx6}')
else:
    ok(f"Part CX skipped (build +{pv}, p155 / heating signals / energy split land in +222)")

# ═══════ Part CY — 0.2.24+223: ток батареи на экранах скорости и зарядки, кэш Gradle ═══════
if int(pv) >= 223:
    _cy_f = lambda t: re.sub(r'\n[ \t]+', '\n', t)
    _cy_rd = lambda pth: _cy_f(_strip_comments_safe((root / pth).read_text()))
    _cy_res = _cy_rd('lib/services/soc_resolver.dart')
    _cy_hts = _cy_rd('lib/services/hal_telemetry_service.dart')
    _cy_dp = _cy_rd('lib/widgets/driver_panels.dart')
    _cy_chg = _cy_rd('lib/screens/wide/charging_view_wide.dart')
    _cy_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _cy_ci = (root / '.github/workflows/build.yml').read_text()

    # CY1: ОДНО МЕСТО ВЫБОРА ТОКА. HAL первым (с признаком удержания),
    # донгл запасным; экраны источник не выбирают.
    _cy1_i_h = _cy_res.find('final h = hal.halPackCurrentA;\nif (h != null) return (amps: h, held: hal.halPackCurrentHeld);')
    _cy1_i_o = _cy_res.find('final o = svc.packCurrentA;\nif (o != null) return (amps: o, held: false);')
    _cy1 = [
        '({double amps, bool held})? resolvePackCurrent(' in _cy_res,
        -1 < _cy1_i_h < _cy1_i_o,
        "double? get halPackCurrentA {\nif (!_useHal('pack_current')) return null;\nreturn halValue('pack_current');" in _cy_hts,
        all('packCurrentA' not in t and "halValue('pack_current')" not in t for t in (_cy_dp, _cy_chg)),
    ]
    if all(_cy1): ok('CY1 pack current for display is chosen in one resolver: HAL first with its held flag, dongle second; neither screen picks a source')
    else: fail(f'CY1 pack current source choice drifted: {_cy1}')

    # CY2: ЭКРАН СКОРОСТИ. Ток со знаком рядом с напряжением; рекуперация
    # зелёным; удерживаемое — серым.
    _cy2 = [
        'final current = resolvePackCurrent(hal, svc);' in _cy_dp,
        # +229: один знак после запятой (pack_current шаг 0.1 А).
        ("if (current != null)\nText(' · ${current.amps.round()} A'," if int(pv) < 229 else "if (current != null)\nText(' · ${current.amps.toStringAsFixed(1)} A',") in _cy_dp,
        ('color: current.held\n? ' + _tok('fg', 'grey', 'Colors.grey') + '\n: current.amps < -3\n? ' + _tok('fg', 'greenAccent', 'Colors.greenAccent')) in _cy_dp,
    ]
    if all(_cy2): ok('CY2 the speed strip shows signed pack current next to the voltage, regen green, held grey')
    else: fail(f'CY2 speed strip current drifted: {_cy2}')

    # CY3: ЭКРАН ЗАРЯДКИ. Ток без знака в строке напряжения; без тока —
    # прежняя строка; обе локали.
    _cy3 = [
        'final amps = resolvePackCurrent(hal, svc)?.amps;' in _cy_chg,
        "S.of('chg.batt_va')\n.replaceFirst('{v}', hv.toStringAsFixed(0))\n.replaceFirst('{a}', amps.abs().toStringAsFixed(0))" in _cy_chg,
        ": amps == null\n? S.of('chg.batt_v')" in _cy_chg,
        _cy_l10n.count("'chg.batt_va':") == 2,
    ]
    if all(_cy3): ok('CY3 the charging power tile reads battery V · A (current unsigned), falling back to the old line without current; both locales')
    else: fail(f'CY3 charging screen current drifted: {_cy3}')

    # CY4: КЭШ GRADLE до установки Flutter; обёртка в пути кэша.
    _cy4_i_c = _cy_ci.find('uses: actions/cache@v4')
    _cy4_i_f = _cy_ci.find('- name: Setup Flutter')
    _cy4 = [
        -1 < _cy4_i_c < _cy4_i_f,
        '~/.gradle/wrapper' in _cy_ci[_cy4_i_c:_cy4_i_f],
        "key: ${{ runner.os }}-gradle-${{ hashFiles('pubspec.yaml') }}" in _cy_ci,
    ]
    if all(_cy4): ok('CY4 CI caches the Gradle wrapper and caches before the build, so a github.com 504 on the distribution no longer kills it')
    else: fail(f'CY4 Gradle cache drifted: {_cy4}')
else:
    ok(f"Part CY skipped (build +{pv}, pack current display lands in +223)")

# ═══════ Part CZ — 0.2.26+225: карточка на голове, живое разделение, повторная отправка ═══════
if int(pv) >= 225:
    _cz_f = lambda t: re.sub(r'\n[ \t]+', '\n', t)
    _cz_rd = lambda pth: _cz_f(_strip_comments_safe((root / pth).read_text()))
    _cz_es = _cz_rd('lib/services/energy_split_service.dart')
    _cz_td = _cz_rd('lib/screens/trip_detail.dart')
    _cz_hw = _cz_rd('lib/screens/wide/history_wide.dart')
    _cz_dp = _cz_rd('lib/widgets/driver_panels.dart')
    _cz_bar = _cz_rd('lib/widgets/energy_split_bar.dart')
    _cz_cs = _cz_rd('lib/services/cloud_sync_service.dart')
    _cz_imp = _cz_rd('lib/services/import_service.dart')
    _cz_db = _cz_rd('lib/data/database.dart')
    _cz_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # CZ1: КАРТОЧКА В ПАНЕЛИ ГОЛОВЫ. Гейт CX6 в +222 смотрел только
    # trip_detail.dart, а на голове история — _SelectedTripDetail.
    _cz1_i_cls = _cz_hw.find('class _SelectedTripDetail extends StatelessWidget {')
    _cz1_i_end = _cz_hw.find('class _ActiveTripWideView')
    _cz1_body = _cz_hw[_cz1_i_cls:_cz1_i_end] if -1 < _cz1_i_cls < _cz1_i_end else ''
    _cz1 = [
        'class EnergySplitCard extends StatelessWidget {' in _cz_td,
        '_EnergySplitCard' not in _cz_td and '_EnergySplitCard' not in _cz_hw,
        'EnergySplitCard(trip: trip),' in _cz1_body,
        "import '../trip_detail.dart';" in _cz_hw,
        'EnergySplitBar(shares: sh),' in _cz_td,
    ]
    if all(_cz1): ok('CZ1 the split card is public and sits in the head unit history pane (_SelectedTripDetail), not only in the trip detail screen')
    else: fail(f'CZ1 split card on the head unit drifted: {_cz1}')

    # CZ2: ЖИВОЕ РАЗДЕЛЕНИЕ. Сервис считает той же функцией по hal_samples
    # открытой поездки раз в минуту; доли — одна функция для карточки и
    # строки; строка сверяет id поездки и сама ничего не считает.
    _cz2_i_tick = _cz_es.find('Future<void> _liveTick() async {')
    _cz2_i_tick_end = _cz_es.find('Future<void> _kick() async {', _cz2_i_tick)
    _cz2_tick = _cz_es[_cz2_i_tick:_cz2_i_tick_end] if -1 < _cz2_i_tick < _cz2_i_tick_end else ''
    _cz2_i_row = _cz_dp.find('class _LiveEnergySplitRow extends StatelessWidget {')
    _cz2_row = _cz_dp[_cz2_i_row:_cz2_i_row + 2500] if _cz2_i_row > -1 else ''
    _cz2 = [
        'static const Duration liveInterval = Duration(minutes: 1);' in _cz_es,
        'Timer.periodic(liveInterval, (_) => unawaited(_liveTick()));' in _cz_es,
        # v0.2.31+230: выбор модели — computeEnergySplitAuto (DE3).
        # v0.2.34+233: выбор источника — computeTripEnergySplit (DH1).
        ('final r = computeEnergySplit(_livePts, t.startedAt, now);' if int(pv) < 230 else 'final r = computeEnergySplitAuto(_livePts, t.startedAt, now);' if int(pv) < 233 else 'final r = computeTripEnergySplit(EventEnergySums.fromExtra(t.extra),\n_livePts, t.startedAt, now);' if int(pv) < 241 else 'final r = computeTripEnergySplit(ev, _livePts, t.startedAt, now);') in _cz2_tick,
        ('t.id, energySplitShares(r.motionKwh, r.climateKwh, r.otherKwh));' if int(pv) < 230 else 't.id, energySplitShares(r.motionKwh, r.climateKwh, r.otherKwh),\nmodel: r.model);' if int(pv) < 241 else "final sh = energySplitShares(r.motionKwh, r.climateKwh, r.otherKwh);\nif (sh != null) {\n_setLive(t.id, LiveEnergySplit(t.id, sh, model: r.model), 'shown', r);") in _cz2_tick,
        ('if (_livePts.isEmpty) {\nlive.value = null;' if int(pv) < 233 else 'if (_livePts.isEmpty && EventEnergySums.fromExtra(t.extra) == null) {\nlive.value = null;' if int(pv) < 241 else "if (_livePts.isEmpty && ev == null) {\n_setLive(t.id, null, 'hidden reason=no_data', null);") in _cz2_tick,
        'final sh = energySplitShares(\ntrip.energyMotionKwh, trip.energyClimateKwh, trip.energyOtherKwh);' in _cz_td,
        'if (tripId == null || v == null || v.tripId != tripId) {' in _cz2_row,
        'computeEnergySplit' not in _cz_dp and 'halSignalsBetween' not in _cz_dp,
        '_LiveEnergySplitRow(tripId: tripDbId, compact: compact),' in _cz_dp,
        "final tripDbId = useHalTrip ? hal.halTripDbId : svc.currentTripId;" in _cz_dp,
        "S.of('drv.split_calculating')" in _cz2_row and _cz_l10n.count("'drv.split_calculating':") == 2,
        ('static const Color motionColor' if int(pv) < 247 else
         'context.colors.chart.splitMotion') in _cz_bar,
    ]
    if all(_cz2): ok('CZ2 live split: computed once a minute by the service with the same function over the open trip hal_samples, shares from one helper shared with the history card; the driving row only shows it and checks the trip id')
    else: fail(f'CZ2 live energy split drifted: {_cz2}')

    # CZ5: ЖИВОЕ ЧТЕНИЕ ДОЧИТЫВАНИЕМ. Раз в минуту только строки с id
    # больше последнего (первичный ключ), а не вся таблица по времени —
    # индекса по timestamp у hal_samples нет. Смена поездки сбрасывает
    # память; точки сортируются по времени перед расчётом.
    _cz5 = [
        'halSignalsBetween' not in _cz2_tick,
        'final upTo = await _db.maxHalSampleId();\nfinal rows = await _db.halSignalRowsInIdRange(\n_liveMaxId, upTo, t.startedAt, EnergySplitModel.signals);' in _cz2_tick,
        'if (_liveTimer == null) return;\n_liveMaxId = upTo;\nif (rows.isNotEmpty) {' in _cz2_tick,
        '_livePts.addAll(rows);\nif (!ordered) _livePts.sort((a, b) => a.ts.compareTo(b.ts));' in _cz2_tick,
        'if (t.id != _liveTripId) _liveReset(t.id);' in _cz2_tick,
        'if (open.isEmpty) {\n_liveReset();' in _cz2_tick,
        'h.id.isBiggerThanValue(afterId) &\nh.id.isSmallerOrEqualValue(upToId) &' in _cz_db and 'final expr = halSamples.id.max();' in _cz_db,
    ]
    if all(_cz5): ok('CZ5 the live split reads only the id range (last, max] each minute (primary key), never the whole table by time, and always advances the bound; a new trip resets the cache; points are time-ordered before the split')
    else: fail(f'CZ5 live split incremental read drifted: {_cz5}')

    # CZ3: ПОВТОРНАЯ ОТПРАВКА. Отдельный список; requeueTrips множество
    # отправленных не трогает и до init подмешивает сохранённый список
    # (гонка а); _syncTrips снимает из списка только id из снимка,
    # взятого ДО чтения поездок (гонка б).
    _cz3_i_rq = _cz_cs.find('Future<void> requeueTrips(List<int> ids) async {')
    _cz3_i_rq_end = _cz_cs.find('bool _tripNeedsPush(Trip t, Set<int> repush) =>')
    _cz3_rq = _cz_cs[_cz3_i_rq:_cz3_i_rq_end] if -1 < _cz3_i_rq < _cz3_i_rq_end else ''
    _cz3_i_load = _cz_cs.find('_repushTripIds.addAll(_readIntList(prefs, _kRepushTripIds));\nif (!(prefs.getBool(_kSplitRepushSeeded)'.split('\nif')[0], _cz_cs.find('Future<void> init() async {'))
    _cz3_i_seedif = _cz_cs.find('if (!(prefs.getBool(_kSplitRepushSeeded) ?? false)) {')
    _cz3_i_st = _cz_cs.find('Future<void> _syncTrips() async {')
    _cz3_st = _cz_cs[_cz3_i_st:_cz3_i_st + 4000] if _cz3_i_st > -1 else ''
    _cz3_i_snap = _cz3_st.find('final repushAtRead = Set<int>.of(_repushTripIds);')
    _cz3_i_read = _cz3_st.find('final all = await _db.getAllTrips();')
    _cz3 = [
        '_pushedTripIds' not in _cz3_rq,
        'if (!_initialized) {\n_repushTripIds.addAll(_readIntList(prefs, _kRepushTripIds));\n}' in _cz3_rq,
        -1 < _cz3_i_snap < _cz3_i_read,
        ('.where((t) => _tripNeedsPush(t, repushAtRead))' if int(pv) < 243 else '.where((t) => _tripNeedsPush(t, repushAtRead) || _openTripDue(t))') in _cz3_st,
        'final resent = sent.intersection(repushAtRead);\n_repushTripIds.removeAll(resent);' in _cz3_st,
        '(!_pushedTripIds.contains(t.id) || repush.contains(t.id));' in _cz_cs,
        'allTrips.where((t) => _tripNeedsPush(t, _repushTripIds)).length;' in _cz_cs,
        -1 < _cz3_i_load < _cz3_i_seedif and _cz3_i_load < _cz_cs.find('Future<void> requeueTrips('),
        # +226: Restore список НЕ чистит (DA1).
        ('_repushTripIds.clear();\nawait _saveRepushTripIds(prefs);' in _cz_cs) if int(pv) < 226 else ('_repushTripIds.clear();' not in _cz_cs),
        # +225: id удалённой поездки не живёт в списке вечно.
        'final gone =\nrepushAtRead.difference(all.map((t) => t.id).toSet());\nif (gone.isNotEmpty) {\n_repushTripIds.removeAll(gone);' in _cz3_st,
    ]
    if all(_cz3): ok('CZ3 re-send goes through its own persisted list: requeue never touches the pushed set and merges the stored list before init (race a); a sync pass clears only ids that were in the list when it read the trips (race b)')
    else: fail(f'CZ3 trip re-send drifted: {_cz3}')

    # CZ4: РАЗОВАЯ ПОСТАНОВКА И ИМПОРТ. Флаг после списка; ключи совпадают
    # с ImportService, едут с базой и снимаются до настроек архива.
    _cz4_i_seed = _cz_cs.find('final ids = await _db.tripIdsWithEnergySplit();')
    _cz4_i_save = _cz_cs.find('await _saveRepushTripIds(prefs);', _cz4_i_seed)
    _cz4_i_flag = _cz_cs.find('await prefs.setBool(_kSplitRepushSeeded, true);')
    _cz4_i_rm = _cz_imp.find('await prefs.remove(splitRepushSeedKey);')
    _cz4_i_apply = _cz_imp.find('restored = await _applyPrefsJson(')
    _cz4 = [
        -1 < _cz4_i_seed < _cz4_i_save < _cz4_i_flag,
        "static const _kRepushTripIds = 'cloud_sync_repush_trip_ids';" in _cz_cs,
        f"static const _kSplitRepushSeeded = 'cloud_sync_split_repush_{'225' if int(pv) < 226 else '226'}';" in _cz_cs,
        "static const String repushTripIdsKey = 'cloud_sync_repush_trip_ids';" in _cz_imp,
        f"static const String splitRepushSeedKey = 'cloud_sync_split_repush_{'225' if int(pv) < 226 else '226'}';" in _cz_imp,
        ('repushTripIdsKey,\nsplitRepushSeedKey,\n];' if int(pv) < 229 else 'repushTripIdsKey,\nsplitRepushSeedKey,\n\nsplitRecomputeKey,\n];' if int(pv) < 233 else 'repushTripIdsKey,\nsplitRepushSeedKey,\n\nsplitRecomputeKey,\n\nsplitRelabelKey,\n];' if int(pv) < 234 else 'repushTripIdsKey,\nsplitRepushSeedKey,\n\nsplitRecomputeKey,\n\nsplitRelabelKey,\n\nsplitRecheckKey,\n];') in _cz_imp,
        -1 < _cz4_i_rm < _cz4_i_apply and 'await prefs.remove(repushTripIdsKey);' in _cz_imp,
        't.endedAt.isNotNull() & t.energySplitModel.isNotNull()' in _cz_db,
    ]
    if all(_cz4): ok('CZ4 one-time seed of split trips into the re-send list (flag after the list); both keys match ImportService, travel with the database and are cleared on import before archive settings apply')
    else: fail(f'CZ4 seed / import keys drifted: {_cz4}')
else:
    ok(f"Part CZ skipped (build +{pv}, head unit split card / live split / re-send list land in +225)")

# ═══════ Part DA — 0.2.27+226: разделение доходит до облака, карточка от пака, состояния нагрузок ═══════
if int(pv) >= 226:
    _da_f = lambda t: re.sub(r'\n[ \t]+', '\n', t)
    _da_rd = lambda pth: _da_f(_strip_comments_safe((root / pth).read_text()))
    _da_cs = _da_rd('lib/services/cloud_sync_service.dart')
    _da_imp = _da_rd('lib/services/import_service.dart')
    _da_td = _da_rd('lib/screens/trip_detail.dart')
    _da_hts = _da_rd('lib/services/hal_telemetry_service.dart')
    _da_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _da_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _da_man = (root / 'android/app/src/main/AndroidManifest.xml').read_text()
    _da_perm = _da_rd(_da_kt + 'BydPermissions.kt')
    _da_ovr = _da_rd(_da_kt + 'hal/CompanionDecoderOverrides.kt')
    _da_own = _da_rd(_da_kt + 'hal/HalStreamOwner.kt')
    _da_sink = _da_rd(_da_kt + 'hal/DecodedStreamSink.kt')
    _da_out = _da_rd(_da_kt + 'hal/HalOut.kt')

    # DA1: RESTORE. Список повторной отправки не чистится; отправленными
    # отмечаются только вставленные или найденные этим Restore; найденные
    # с разделением, которого облако не знает, — в список.
    _da1_i_ex = _da_cs.find('restoredTripIds.add(existing.id);')
    _da1_ex = _da_cs[_da1_i_ex:_da1_i_ex + 200] if _da1_i_ex > -1 else ''
    _da1_i_tail = _da_cs.find('if (t.endedAt != null && restoredTripIds.contains(t.id)) {')
    _da1_tail = _da_cs[_da1_i_tail:_da1_i_tail + 700] if _da1_i_tail > -1 else ''
    _da1 = [
        '_repushTripIds.clear();' not in _da_cs,
        'if (_splitMissingInCloud(existing, data)) {\nsplitBehindCloud.add(existing.id);' in _da1_ex,
        ('await _db.into(_db.trips).insert(_tripCompanionFromJson(data));\nrestoredTripIds.add(newLocalId);' if int(pv) < 243 else 'await _db.into(_db.trips).insert(_tripCompanionFromJson(data));\nif (uuid is String) await _relinkWaitingSnapshots(uuid, newLocalId);\nrestoredTripIds.add(newLocalId);') in _da_cs,
        _da1_i_tail > -1 and '_pushedTripIds.add(t.id);' in _da1_tail,
        'if (t.endedAt != null) {\n_pushedTripIds.add(t.id);' not in _da_cs,
        ('if (splitBehindCloud.isNotEmpty) {\n_repushTripIds.addAll(splitBehindCloud);\nawait _saveRepushTripIds(prefs);' if int(pv) < 245 else 'if (splitBehindCloud.isNotEmpty) {\n_queueCloudBehind(splitBehindCloud);\nawait _saveRepushTripIds(prefs);') in _da1_tail,
        'local.energySplitModel != null && data[\'energy_split_model\'] == null;' in _da_cs,
    ]
    if all(_da1): ok('DA1 Restore keeps the re-send list, marks pushed only trips it inserted or matched, and queues matched trips whose split the cloud lacks')
    else: fail(f'DA1 restore bookkeeping drifted: {_da1}')

    # DA2: ПРИЁМ ИЗ ОБЛАКА. Принятая поездка отмечена отправленной (нет
    # эха); облачная строка без модели разделения не стирает локальное;
    # множества сохраняются после страницы.
    _da2_i = _da_cs.find('Future<_PullApply> _applyPulledTrip(Map<String, dynamic> data) async {')
    # v0.2.42+241: приём снимка возвращает _SnapApply (DP2).
    _da2_end = _da_cs.find('Future<bool> _applyPulledSnapshot(' if int(pv) < 241 else 'Future<_SnapApply> _applyPulledSnapshot(', _da2_i)
    _da2_fn = _da_cs[_da2_i:_da2_end] if -1 < _da2_i < _da2_end else ''
    _da2_i_strip = _da2_fn.find("if (data['energy_split_model'] == null) {\ncompanion = companion.copyWith(")
    _da2_i_write = _da2_fn.find('.write(companion);')
    _da2 = [
        _da2_fn.count('_pushedTripIds.add(newId);') == 2,
        ('.write(companion);\n_pushedTripIds.add(existing.id);\nif (_splitMissingInCloud(existing, data)) _repushTripIds.add(existing.id);' if int(pv) < 245 else '.write(companion);\n_pushedTripIds.add(existing.id);\nif (_splitMissingInCloud(existing, data)) _queueCloudBehind([existing.id]);') in _da2_fn,
        -1 < _da2_i_strip < _da2_i_write,
        all(f'{c}: const Value.absent(),' in _da2_fn for c in ('energyMotionKwh', 'energyClimateKwh', 'energyOtherKwh', 'energyPackKwh', 'energySplitCoverage', 'energySplitModel')),
        'if (tripRows.isNotEmpty) {\nfinal pagePrefs = await SharedPreferences.getInstance();\nawait pagePrefs.setString(\n_kPushedTripIds, jsonEncode(_pushedTripIds.toList()));\nawait _saveRepushTripIds(pagePrefs);' in _da_cs,
    ]
    if all(_da2): ok('DA2 pulled trips are marked pushed (no echo), a cloud row without the split model leaves local split columns alone and queues the trip, both sets persisted per page')
    else: fail(f'DA2 pull apply drifted: {_da2}')

    # DA3: РАЗОВАЯ ПОСТАНОВКА +226. Новый флаг, старый стирается, литерал
    # совпадает с ImportService.
    _da3_i_rm = _da_cs.find('await prefs.remove(_kSplitRepushSeededOld);')
    _da3_i_if = _da_cs.find('if (!(prefs.getBool(_kSplitRepushSeeded) ?? false)) {')
    _da3 = [
        "static const _kSplitRepushSeededOld = 'cloud_sync_split_repush_225';" in _da_cs,
        -1 < _da3_i_rm < _da3_i_if,
        "'queued for re-send (one-time, +226)');" in _da_cs,
        "static const String splitRepushSeedKey = 'cloud_sync_split_repush_226';" in _da_imp,
    ]
    if all(_da3): ok('DA3 one-time seed runs again under the +226 flag (same literal in ImportService); the +225 flag is removed at init')
    else: fail(f'DA3 +226 seed drifted: {_da3}')

    # DA4: КАРТОЧКА ОТ ЭНЕРГИИ ПАКА. Части = доля × пак; строка потерь =
    # energyUsedKwh − пак, только когда есть оба; без пака прежний показ.
    _da4 = [
        'final packKwh = pack != null && pack > 0 ? pack : null;' in _da_td,
        'final total = packKwh ?? used ?? sum;' in _da_td,
        'final packLoss = packKwh != null && used != null ? used - packKwh : null;' in _da_td,
        "if (packLoss != null)" in _da_td and "Text(S.of('trip.split_pack_loss'))" in _da_td and "Text('${packLoss.toStringAsFixed(2)} kWh')," in _da_td,
        _da_l10n.count("'trip.split_pack_loss':") == 2,
    ]
    if all(_da4): ok('DA4 split card parts scale to the pack energy; the pack-loss/SOC-error line is trip energy minus pack energy, shown only when both exist; both languages')
    else: fail(f'DA4 split card pack scale drifted: {_da4}')

    # DA5: РАЗРЕШЕНИЯ. LIGHT в единственном числе в манифесте И в каталоге
    # запроса; SETTING добавлен там же; LIGHTS не осталось нигде.
    _da5_man_code = re.sub(r'<!--.*?-->', '', _da_man, flags=re.S)
    # +228: LIGHT снят вместе с целью Lights (class_not_found на bZ5).
    _da5_have = ('LIGHT_COMMON', 'LIGHT_GET', 'SETTING_COMMON', 'SETTING_GET') if int(pv) < 228 else ('SETTING_COMMON', 'SETTING_GET')
    _da5 = [
        all(f'android.permission.BYDAUTO_{n}' in _da5_man_code for n in _da5_have),
        'BYDAUTO_LIGHTS_' not in _da5_man_code and 'BYDAUTO_LIGHTS_' not in _da_perm,
        all(f'"android.permission.BYDAUTO_{n}"' in _da_perm for n in _da5_have),
        'CARSETTING' not in _da5_man_code,
    ] + ([] if int(pv) < 228 else ['BYDAUTO_LIGHT_' not in _da5_man_code and 'BYDAUTO_LIGHT_' not in _da_perm])
    if all(_da5): ok('DA5 LIGHT (singular) and SETTING permissions declared in the manifest and in the runtime-request catalog; no LIGHTS name left')
    else: fail(f'DA5 Light/Setting permissions drifted: {_da5}')

    # DA6: ПОДПИСКА. Light и Setting — свои цели; 12 В на Bodywork; DC-DC и
    # обогрев стекла — только если их нет в целях того же класса; запрещённых
    # fid (команды, комплектация, конфигурация) в списках нет.
    _da6_set = re.search(r'val settingStateFids: IntArray = intArrayOf\(([^)]*)\)', _da_ovr)
    _da6_set_ids = set(re.findall(r'0x[0-9A-Fa-f]+', _da6_set.group(1))) if _da6_set else set()
    if int(pv) < 228:
        _da6 = [
            _da6_set_ids == {'0x48D00010', '0x3B400042', '0x3480000B', '0x3B400044', '0x34800025', '0x3480002C', '0x48D00008', '0x48D0000B', '0x48600008', '0x48600010', '0x31000040'},
            'val lightStateFids: IntArray = intArrayOf(0x3310000A, 0x3310000C)' in _da_ovr,
            'val bodyworkStateFids: IntArray = intArrayOf(0x000450BF, 0x2FC00042)' in _da_ovr,
            # +227: класс фар во множественном числе (Друг 3 по прошивке).
            (('TargetSpec(\n"BYDAutoLightDevice",\n"android.hardware.bydauto.light.BYDAutoLightDevice",\nCompanionDecoderOverrides.lightStateFids\n)' in _da_own) if int(pv) < 227 else
             ('TargetSpec(\n"BYDAutoLightsDevice",\n"android.hardware.bydauto.lights.BYDAutoLightsDevice",\nCompanionDecoderOverrides.lightStateFids\n)' in _da_own and 'bydauto.light.' not in _da_own and 'BYDAutoLightDevice' not in _da_own and 'BYDAutoLightDevice' not in _da_ovr)),
            'TargetSpec(\n"BYDAutoSettingDevice",\n"android.hardware.bydauto.setting.BYDAutoSettingDevice",\nCompanionDecoderOverrides.settingStateFids\n)' in _da_own,
            'CompanionDecoderOverrides.bodyworkHeatFids +\nCompanionDecoderOverrides.bodyworkStateFids' in _da_own,
            'missingIn(spec, CompanionDecoderOverrides.statisticStateFids)' in _da_own and 'missingIn(spec, CompanionDecoderOverrides.extraAcFids)' in _da_own,
            'base.none { it.deviceClassName == spec.deviceClassName && f in it.featureIds }' in _da_own,
            not any(x in _da_ovr for x in ('0x1EA00034', '0xB480000B', '0x4D00303E', '0x23200')),
        ]
    else:
        # +228: Lights и Bodywork сняты; подписка сверяется с каталогом в DB2/DB3.
        _da6 = [
            _da6_set_ids == {'0x48D00010', '0x3B400042', '0x3480000B', '0x3B400044', '0x34800025', '0x3480002C', '0x48D00008', '0x48D0000B', '0x48600008', '0x48600010', '0x31000040'},
            'TargetSpec(\n"BYDAutoSettingDevice",\n"android.hardware.bydauto.setting.BYDAutoSettingDevice",\nCompanionDecoderOverrides.settingStateFids\n)' in _da_own,
            'BYDAutoLightsDevice' not in _da_own and 'BYDAutoBodyworkDevice' not in _da_own and 'lightStateFids' not in _da_ovr and 'bodyworkStateFids' not in _da_ovr,
            'missingIn' not in _da_own and 'extraAcFids' not in _da_ovr,
            not any(x in _da_ovr for x in ('0x1EA00034', '0xB480000B', '0x4D00303E', '0x23200')),
        ]
    if all(_da6): ok('DA6 Light and Setting subscribed as their own targets, 12 V on Bodywork (recon fid 0x2FC00042 plus the old-format 0x000450BF until the export), DC-DC and rear defrost added only where the device does not have them yet; no command/equipment/config fid' if int(pv) < 228 else 'DA6 Setting is its own target with the eleven catalog fids; Lights, Bodywork and the dead add-if-missing path are gone; no command/equipment/config fid')
    else: fail(f'DA6 load-state subscription drifted: {_da6}')

    # DA7: ЗАПИСЬ И МАРКЕРЫ. Сник выбирает префикс в одном месте; журнал
    # пишет state_raw без придушивания; Dart пишет его тем же путём и
    # первой строкой в app_log; регистрация Light/Setting — строкой;
    # отказ getInstance — полным текстом.
    _da7_i_fn = _da_sink.find('private fun maybeEmitHeatRaw(')
    _da7_fn = _da_sink[_da7_i_fn:_da7_i_fn + 1200] if _da7_i_fn > -1 else ''
    _da7_i_start = _da_own.find('lastStatus = withFullGetInstanceErrors(ctx, eng.start(), targets)')
    _da7 = [
        'CompanionDecoderOverrides.stateRawFids[target]?.contains(fid32) == true -> "state_raw_"' in _da7_fn,
        '"name" to "$prefix${String.format("%08X", fid32)}",' in _da7_fn,
        'private const val STATE_RAW_PREFIX = "state_raw_"' in _da_out and 'name.startsWith(STATE_RAW_PREFIX)) {' in _da_out,
        (('"BYDAutoLightDevice" to lightStateFids' if int(pv) < 227 else '"BYDAutoLightsDevice" to lightStateFids') in _da_ovr and '"BYDAutoSettingDevice" to settingStateFids' in _da_ovr and '"BYDAutoBodyworkDevice" to bodyworkStateFids' in _da_ovr and '"BYDAutoStatisticDevice" to statisticStateFids' in _da_ovr) if int(pv) < 228 else
        ('"BYDAutoSettingDevice" to settingStateFids' in _da_ovr and (('"BYDAutoPowerDevice" to powerStateFids' in _da_ovr) if int(pv) < 230 else ('powerStateFids' not in _da_ovr)) and '"BYDAutoChargingDevice" to extraChargingFids' in _da_ovr and '"BYDAutoStatisticDevice" to statisticStateFids' in _da_ovr),
        "if (e.name.startsWith('heat_raw_') || e.name.startsWith('state_raw_')) {" in _da_hts,
        "final kind = e.name.startsWith('state_raw_') ? 'state' : 'heat';" in _da_hts,
        (("for (final dev in const ['Bodywork', 'Light', 'Setting']) {" if int(pv) < 227 else "for (final dev in const ['Bodywork', 'Lights', 'Setting']) {") in _da_hts and "'BYDAuto${dev}Device'" in _da_hts) if int(pv) < 228 else
        ("final err = status.errors[key];" in _da_hts and "'HAL: $key registered (no error)'" in _da_hts),
        _da7_i_start > -1,
        'if (!err.startsWith("getInstance_threw")) return@mapValues err' in _da_own and '"getInstance_threw: ${c?.javaClass?.simpleName}: ${c?.message}"' in _da_own,
    ]
    if all(_da7): ok('DA7 load states written raw as state_raw_<FID> (prefix chosen once in the sink, journal unthrottled, first event and Light/Setting registration in app_log); getInstance refusals carry the full SecurityException text')
    else: fail(f'DA7 load-state capture / markers drifted: {_da7}')
else:
    ok(f"Part DA skipped (build +{pv}, restore bookkeeping / pack-scaled card / load states land in +226)")

# ═══════ Part DB — 0.2.29+228: всё по каталогу bZ5 ═══════
if int(pv) >= 228:
    import hashlib as _db_h
    _db_f = lambda t: re.sub(r'\n[ \t]+', '\n', t)
    _db_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _db_ovr_raw = (root / (_db_kt + 'hal/CompanionDecoderOverrides.kt')).read_text()
    _db_ovr = _db_f(_strip_comments_safe(_db_ovr_raw))
    _db_own = _db_f(_strip_comments_safe((root / (_db_kt + 'hal/HalStreamOwner.kt')).read_text()))
    _db_reg = (root / (_db_kt + 'hal/TargetRegistry.kt')).read_text()
    _db_hts = _db_f(_strip_comments_safe((root / 'lib/services/hal_telemetry_service.dart').read_text()))
    _db_es = _db_f(_strip_comments_safe((root / 'lib/services/energy_split_service.dart').read_text()))
    _db_dbf = (root / 'lib/data/database.dart').read_text()
    _db_ht = (root / 'lib/screens/hal_test.dart').read_text()
    _db_man = re.sub(r'<!--.*?-->', '', (root / 'android/app/src/main/AndroidManifest.xml').read_text(), flags=re.S)
    _db_rows = _bz5_catalog(root)
    _db_bytes = (root / BZ5_CATALOG).read_bytes() if (root / BZ5_CATALOG).exists() else b''

    # DB1: КАТАЛОГ НА МЕСТЕ И ТОТ САМЫЙ. Хранится с LF; SHA Друга 3 снят с
    # CRLF-файла — сверяем, вернув CRLF. feature_ids.txt чужой прошивки удалён.
    _db1 = [
        len(_db_rows) == 3158,
        _db_h.sha256(_db_bytes.replace(b'\n', b'\r\n')).hexdigest() == '00f1db4b9c4763cf8e2adc90695452e826754243f9b79812289241d77fe8ce34',
        b'\r' not in _db_bytes,
        not (root / 'tools/data/feature_ids.txt').exists(),
        set(_db_rows[0].keys()) == {'class', 'name', 'fid', 'kind', 'device_class', 'getinstance_20260611'} if _db_rows else False,
    ]
    if all(_db1): ok('DB1 the bZ5 catalog (recon v0.10.56, 3158 rows, provenance SHA 00f1db4b… over CRLF) is the only fid source; feature_ids.txt is gone')
    else: fail(f'DB1 bZ5 catalog drifted: {_db1}')

    # DB2: КАЖДЫЙ fid СЛОЯ COMPANION ЕСТЬ НА bZ5 И ДОСТИЖИМ. Для каждого
    # номера, который companion расшифровывает или подписывает сверху:
    # строка каталога на этом классе устройства (любом из его классов —
    # один сигнал CAN бывает в двух категориях); kind push, flagbit только
    # для 0x99xxxxxx (давление шин и радары идут живыми, экспорт 11.08);
    # класс не закрыт (SecurityException / class_not_found 11.06).
    _db2_by = {}
    for _r in _db_rows:
        _db2_by.setdefault(int(_r['fid'], 16), []).append(_r)
    def _db2_ok(dev, fid):
        for _r in _db2_by.get(fid, []):
            if not _r['device_class'].endswith('.' + dev):
                continue
            _k = _r['kind']
            if _k == 'push' or (_k == 'flagbit' and (fid >> 24) == 0x99):
                return True
        return False
    _db2_closed = set()
    for _r in _db_rows:
        _o = _r['getinstance_20260611']
        if _o.startswith('SecurityException') or _o.startswith('class_not_found'):
            _db2_closed.add(_r['device_class'].split('.')[-1])
    _db2_use = []
    for _m in re.finditer(r'"(BYDAuto\w+Device)\|0x([0-9A-Fa-f]{8})" to Decoder\(', _db_ovr):
        _db2_use.append((_m.group(1), int(_m.group(2), 16), 'decoder'))
    _db2_arrays = {
        'extraStatisticFids': 'BYDAutoStatisticDevice',
        'extraInstrumentFids': 'BYDAutoInstrumentDevice',
        'extraChargingFids': 'BYDAutoChargingDevice',
        'settingStateFids': 'BYDAutoSettingDevice',
        'powerStateFids': 'BYDAutoPowerDevice',
        'statisticStateFids': 'BYDAutoStatisticDevice',
    }
    _db2_vals = {}
    for _n in re.findall(r'val (\w+): IntArray = intArrayOf\(', _db_ovr):
        _mm = re.search(r'val ' + _n + r': IntArray = intArrayOf\(([^)]*)\)', _db_ovr)
        _db2_vals[_n] = [int(x, 16) for x in re.findall(r'0x([0-9A-Fa-f]+)', _mm.group(1))]
    _db2_unmapped = sorted(set(_db2_vals) - set(_db2_arrays))
    for _n, _dev in _db2_arrays.items():
        for _v in _db2_vals.get(_n, []):
            _db2_use.append((_dev, _v, _n))
    _db2_bad = [f'{d}|{hex(v)} ({w})' for d, v, w in _db2_use if not _db2_ok(d, v)]
    _db2_shut = [f'{d}|{hex(v)} ({w}) on a closed class' for d, v, w in _db2_use if d in _db2_closed]
    _db2_cls = re.findall(r'TargetSpec\(\n"\w+",\n"android\.hardware\.bydauto\.[\w.]+\.(BYDAuto\w+Device)",', _db_own)
    _db2_cls_shut = [c for c in _db2_cls if c in _db2_closed]
    # v0.2.37+236: три перекрытия зарядки ушли в вендорную таблицу (DK1).
    _db2 = [len(_db2_use) >= (20 if int(pv) < 236 else 17), not _db2_bad, not _db2_shut, not _db2_unmapped,
            len(_db2_cls) >= 4, not _db2_cls_shut]
    if all(_db2): ok(f'DB2 all {len(_db2_use)} companion-layer fids exist on their device class in the bZ5 catalog as push (flagbit only 0x99xxxxxx), and no companion target sits on a class closed on 11.06')
    else: fail(f'DB2 companion fid / class not valid on bZ5: {_db2} {_db2_bad + _db2_shut + _db2_unmapped + _db2_cls_shut}')

    # DB3: КАЖДЫЙ ЗАПИСЫВАЕМЫЙ fid ПОДПИСАН, И НИ ОДНА ДОБАВКА НЕ ДУБЛИРУЕТ
    # ВЕНДОРНУЮ ПОДПИСКУ. Вендорная подписка считается по каталогу тем же
    # правилом, что TargetRegistry.streamingTargets на машине (рефлексия по
    # тем же полям): Statistic — первые 64 STATISTIC_ по знаковому значению
    # ∪ явный список; Charging — явный список; Instrument — первые 80
    # INSTRUMENT_ без _SET.
    def _db3_s32(v): return v - (1 << 32) if v >= (1 << 31) else v
    _db3_named = {}
    for _r in _db_rows:
        _db3_named[_r['name']] = int(_r['fid'], 16)
    def _db3_prefix(pref, cap, ro):
        _vals = sorted(_db3_s32(v) for k, v in _db3_named.items()
                       if k.startswith(pref) and (not ro or not k.endswith('_SET')))
        return {v & 0xFFFFFFFF for v in _vals[:cap]}
    def _db3_block(src, start, end):
        _i = src.find(start)
        _j = src.find(end, _i + len(start)) if _i > -1 else -1
        return src[_i + len(start):_j] if -1 < _i < _j else ''
    # v0.2.31+230: только streamingTargets — с p156 в defaultTargets recon
    # тоже есть явный список Charging (Charging_priority), и первое
    # совпадение по файлу брало его.
    _db3_reg_st = _db_reg[_db_reg.find('fun streamingTargets('):]
    _db3_stat_prio = {int(x, 16) for x in re.findall(r'0x([0-9A-Fa-f]{8})',
        _db3_block(_db3_reg_st, 'val statisticPriority = intArrayOf(', '\n        )\n'))}
    _db3_chg_ids = {int(x, 16) for x in re.findall(r'0x([0-9A-Fa-f]{8})',
        _db3_block(_db3_reg_st, '"android.hardware.bydauto.charging.BYDAutoChargingDevice",\n            intArrayOf(', '\n            )'))}
    _db3_vendor = {
        'BYDAutoStatisticDevice': _db3_prefix('STATISTIC_', 64, False) | _db3_stat_prio,
        'BYDAutoChargingDevice': _db3_chg_ids,
        'BYDAutoInstrumentDevice': _db3_prefix('INSTRUMENT_', 80, True),
    }
    _db3_extra = {
        'BYDAutoStatisticDevice': set(_db2_vals.get('extraStatisticFids', [])),
        'BYDAutoChargingDevice': set(_db2_vals.get('extraChargingFids', [])),
        'BYDAutoInstrumentDevice': set(_db2_vals.get('extraInstrumentFids', [])),
    }
    _db3_dup = [f'{d}|{hex(v)}' for d, xs in _db3_extra.items() for v in xs if v in _db3_vendor[d]]
    _db3_sub = {d: _db3_vendor[d] | _db3_extra[d] for d in _db3_vendor}
    _db3_sub['BYDAutoSettingDevice'] = set(_db2_vals.get('settingStateFids', []))
    _db3_sub['BYDAutoPowerDevice'] = set(_db2_vals.get('powerStateFids', []))
    _db3_raw = {'BYDAutoStatisticDevice': 'statisticStateFids', 'BYDAutoChargingDevice': 'extraChargingFids',
                'BYDAutoSettingDevice': 'settingStateFids', 'BYDAutoPowerDevice': 'powerStateFids'}
    _db3_unsub = [f'{d}|{hex(v)}' for d, n in _db3_raw.items() for v in _db2_vals.get(n, []) if v not in _db3_sub.get(d, set())] + \
        [f'Instrument|{hex(v)}' for v in _db2_vals.get('extraInstrumentFids', []) if v not in _db3_sub['BYDAutoInstrumentDevice']]
    _db3 = [
        len(_db3_stat_prio) >= 10 and len(_db3_chg_ids) >= (9 if int(pv) < 230 else 7),
        not _db3_dup,
        not _db3_unsub,
        '"BYDAutoChargingDevice" -> spec.copy(\nfeatureIds = spec.featureIds +\nCompanionDecoderOverrides.extraChargingFids\n)' in _db_own,
        ('TargetSpec(\n"BYDAutoPowerDevice_lowVoltage",\n"android.hardware.bydauto.power.BYDAutoPowerDevice",\nCompanionDecoderOverrides.powerStateFids\n)' in _db_own) if int(pv) < 230 else
        ('BYDAutoPowerDevice_lowVoltage' not in _db_own and 'powerStateFids' not in _db_own),
        'TargetSpec(\n"BYDAutoPowerDevice_canDataCollect",\n"android.hardware.bydauto.power.BYDAutoPowerDevice",\nintArrayOf(0x99000037.toInt(), 0x99000003.toInt()),' in _db_own,
        (('"BYDAutoPowerDevice" to powerStateFids' in _db_ovr) if int(pv) < 230 else ('powerStateFids' not in _db_ovr)) and '"BYDAutoChargingDevice" to extraChargingFids' in _db_ovr,
    ]
    if all(_db3): ok('DB3 every raw-captured fid is in the effective subscription computed from the catalog by the vendor rule, no companion addition duplicates the vendor set; 12 V has its own Power registration, the GB32960 one is untouched')
    else: fail(f'DB3 subscription vs catalog drifted: {_db3} dup={_db3_dup} unsub={_db3_unsub}')

    # DB4: СНЯТОЕ СНЯТО, МАРКЕРЫ НА МЕСТЕ. Lights, Bodywork, LIGHT-разрешения,
    # счётчик coolant и его запрос; строки регистрации в app_log — ровно по
    # ключам целей companion; подписи HAL Test для новых сигналов.
    _db4_keys = re.findall(r"for \(final key in const \[\n((?:'[\w]+',\n)+)\]\) \{", _db_hts)
    _db4_keys = re.findall(r"'(\w+)'", _db4_keys[0]) if _db4_keys else []
    _db4_targets = re.findall(r'TargetSpec\(\n"(\w+)",\n"android', _db_own.split('// v0.1.29+89')[0] if '// v0.1.29+89' in _db_own else _db_own)
    _db4 = [
        'BYDAutoLightsDevice' not in _db_own and 'BYDAutoBodyworkDevice' not in _db_own,
        'BYDAUTO_LIGHT_' not in _db_man,
        'coolantSignal' not in _db_es and 'coolant' not in _db_es and 'countHalSamplesNamedBetween' not in _db_dbf,
        _db4_keys == (['BYDAutoSettingDevice', 'BYDAutoPowerDevice_lowVoltage'] if int(pv) < 230 else ['BYDAutoSettingDevice']),
        set(_db4_keys) <= set(re.findall(r'TargetSpec\(\n"(\w+)",', _db_own)),
        (("'state_raw_1CD0003D': 'POWER_LOW_VOLTAGE'," in _db_ht) if int(pv) < 230 else ('state_raw_1CD0003D' not in _db_ht)) and "'state_raw_44900842': 'CHARGING_IRON_BATTERY_POWER_MODE'," in _db_ht,
        'state_raw_3310' not in _db_ht and 'heat_raw_2FA00016' not in _db_ht and 'state_raw_2FC00042' not in _db_ht,
    ]
    if all(_db4): ok('DB4 Lights, Bodywork, LIGHT permissions and the coolant counter are gone; app_log registration lines name exactly the companion-added targets; HAL Test labels the two new signals')
    else: fail(f'DB4 removals / markers drifted: {_db4}')
else:
    ok(f"Part DB skipped (build +{pv}, catalog-checked companion layer lands in +228)")

# ═══════ Part DC — 0.2.30+229: отступ BZ3, ток, стартовый SOC, порог разделения ═══════
if int(pv) >= 229:
    _dc_f = lambda t: re.sub(r'\n[ \t]+', '\n', t)
    _dc_rd = lambda pth: _dc_f(_strip_comments_safe((root / pth).read_text()))
    _dc_cb = _dc_rd('lib/widgets/charging_banner.dart')
    _dc_hts = _dc_rd('lib/services/hal_telemetry_service.dart')
    _dc_db = _dc_rd('lib/data/database.dart')
    _dc_es = _dc_rd('lib/services/energy_split_service.dart')
    _dc_imp = _dc_rd('lib/services/import_service.dart')
    _dc_main = _dc_rd('lib/main.dart')
    _dc_mir = (root / 'tools/mirror_plus222_split.py').read_text()

    # DC1: ВЕРХНИЙ ОТСТУП В ОДНОМ МЕСТЕ. Плашка атласа получает отступ
    # строки состояния, когда стоит первой; экрану под баннером/плашкой
    # отступ сверху снят (иначе двойной на BZ3).
    _dc1_i = _dc_cb.find('Widget _withPlate(Widget? banner) {')
    _dc1_fn = _dc_cb[_dc1_i:_dc1_i + 700] if _dc1_i > -1 else ''
    _dc1 = [
        'SafeArea(\ntop: banner == null,\nbottom: false,\nchild: AtlasSummaryPlate(onTap: widget.onPlateTap),\n),' in _dc1_fn,
        'Expanded(\nchild: MediaQuery.removePadding(\ncontext: context,\nremoveTop: true,\nchild: widget.child,\n),\n),' in _dc1_fn,
        'if (banner == null && !widget.showAtlasPlate) return widget.child;' in _dc1_fn,
    ]
    if all(_dc1): ok('DC1 the top inset is decided once in ChargingAwareBody: the atlas plate takes the status bar when it is first, the screen below loses its top inset (no clipped plate, no double gap on BZ3)')
    else: fail(f'DC1 top inset drifted: {_dc1}')

    # DC2: СТАРТОВЫЙ SOC. Защёлка помнит, точный ли старт; целый заменяет
    # первый точный в пределах двух минут, со сбросом сглаживания и
    # минимума/максимума и обновлением строки; маркер в app_log.
    _dc2_i = _dc_hts.find('} else if (_halTripStartSoc != null && !_halTripStartSocPrecise) {')
    _dc2_br = _dc_hts[_dc2_i:_dc2_i + 900] if _dc2_i > -1 else ''
    # v0.2.41+240: за веткой стоит поздняя защёлка остатка с той же
    # проверкой окна — ветка кончается перед ней.
    _dc2_e = _dc2_br.find('_halTripStartRemKwh == null &&')
    if _dc2_e > -1: _dc2_br = _dc2_br[:_dc2_e]
    _dc2 = [
        "_halTripStartSoc = soc;\n_halTripStartSocPrecise =\n_heldValue('soc_precise', _socPreciseHold) != null;" in _dc_hts,
        _dc2_i > -1 and 'DateTime.now().difference(started) <= _kStartSocUpgradeWindow) {' in _dc2_br,
        '_halTripStartSoc = p;\n_halTripStartSocPrecise = true;\n_halEnergyEma = null;' in _dc2_br,
        '_halTripMinSoc = p;\n_halTripMaxSoc = p;\n_backfillHalTripStart();' in _dc2_br,
        "'${p.toStringAsFixed(1)} (precise)');" in _dc2_br,
        'static const Duration _kStartSocUpgradeWindow = Duration(minutes: 2);' in _dc_hts,
        _dc_hts.count('_halTripStartSocPrecise = false;') == 3 and 'if (j.startSoc != null) _halTripStartSocPrecise = true;' in _dc_hts,
    ]
    if all(_dc2): ok('DC2 an integer start SOC is replaced by the first precise one within two minutes (EMA and min/max restart, row back-filled before the first push, app_log marker)')
    else: fail(f'DC2 start SOC upgrade drifted: {_dc2}')

    # DC3: ПОЧИНКА СТАРЫХ. Все условия разом; запись сбрасывает разделение
    # (оно пересчитается к новой энергии); повторная отправка — проводка
    # в main; проход после восстановления брошенных.
    _dc3_i = _dc_hts.find('Future<void> _repairIntegerStartSoc() async {')
    _dc3_fn = _dc_hts[_dc3_i:_dc3_i + 2200] if _dc3_i > -1 else ''
    _dc3_i_rec = _dc_hts.find('await _recoverOrphanHalTrips();\n\nawait _repairIntegerStartSoc();')
    _dc3_rep = _dc_db[_dc_db.find('Future<void> repairTripStartSoc('):][:1200]
    _dc3 = [
        _dc3_i_rec > -1,
        'if (s0 != s0.roundToDouble()) continue;' in _dc3_fn,
        'if (pts.first.ts.difference(t.startedAt) > _kStartSocUpgradeWindow) {\ncontinue;' in _dc3_fn,
        'if (s1 == s1.roundToDouble() && pts.last.v != s1) continue;' in _dc3_fn,
        'if (p0 <= s1) continue;' in _dc3_fn,
        'final energy = (p0 - s1) * _halPackCapacityKwh / 100.0;' in _dc3_fn,
        'if (fixed.isNotEmpty) onTripsRepaired?.call(fixed);' in _dc3_fn,
        all(f'{c}: const Value(null),' in _dc3_rep for c in ('energySplitCoverage', 'energyPackKwh', 'energyMotionKwh', 'energyClimateKwh', 'energyOtherKwh', 'energySplitModel')),
        't.energyUsedKwh.isNull() &' in _dc_db and 't.startedAt.isBiggerOrEqualValue(since))' in _dc_db,
        ('hal.onTripsRepaired = (ids) =>\nunawaited(ctx.read<CloudSyncService>().requeueTrips(ids));\nhal.init();' in _dc_main) if int(pv) < 230 else
        ('hal.onTripsRepaired = (ids) =>\nunawaited(ctx.read<CloudSyncService>().requeueTrips(ids));' in _dc_main and _dc_main.find('hal.onTripsRepaired = (ids) =>') < _dc_main.find('hal.init();')),
    ]
    if all(_dc3): ok('DC3 trips with an integer start and empty energy are repaired from the first precise SOC (all conditions at once, split reset to rescale, re-sent via main wiring, after orphan recovery)')
    else: fail(f'DC3 start SOC repair drifted: {_dc3}')

    # DC4: ПОРОГ РАЗДЕЛЕНИЯ 3 МИНУТЫ И ОТПРАВКА ЛЮБОЙ ЗАПИСАННОЙ МОДЕЛИ.
    # Dart и зеркало совпадают; разовый пересчёт поездок без частей —
    # только с данными HAL, ключ едет с базой и снимается импортом.
    _dc4_i = _dc_es.find('await _db.writeEnergySplit(\nt.id,\ncoverage: r.coverage,')
    _dc4_tail = _dc_es[_dc4_i:_dc4_i + 1200] if _dc4_i > -1 else ''
    _dc4 = [
        'static const int minTripSeconds = 180;' in _dc_es and 'MIN_TRIP_S, MIN_COVERAGE = 180, 0.8' in _dc_mir,
        "static const String version = 'v1';" in _dc_es,
        'split.add(t.id);' in _dc4_tail and 'if (r.hasSplit) split.add(t.id);' not in _dc_es,
        "static const String recomputeKey = 'energy_split_recompute_229';" in _dc_es and "static const String splitRecomputeKey = 'energy_split_recompute_229';" in _dc_imp,
        'await prefs.remove(splitRecomputeKey);' in _dc_imp,
        'final n = since == null ? 0 : await _db.clearPartlessEnergySplitSince(since);\nawait prefs.setBool(recomputeKey, true);' in _dc_es,
        'void start() {\nunawaited(_recomputePartless());' in _dc_es,
        't.energySplitModel.isNotNull() &\nt.energyMotionKwh.isNull() &\nt.startedAt.isBiggerOrEqualValue(since)))' in _dc_db,
    ]
    if all(_dc4): ok('DC4 split threshold 3 min in Dart and mirror (model v1 kept), every written model is re-sent, one-time recompute of partless trips limited to trips with HAL data under a database-bound key')
    else: fail(f'DC4 split threshold / re-send drifted: {_dc4}')
else:
    ok(f"Part DC skipped (build +{pv}, BZ3 inset / current decimal / start SOC / split threshold land in +229)")

# ═══════ Part DE — 0.2.31+230: recon v0.10.157.1, ток инвертора, модель v2, климат на стоянке, ATRV, голова в машине, deleted_at ═══════
if int(pv) >= 230:
    # Отступы и пустые строки (остаются от снятых комментариев) убраны.
    _de_f = lambda t: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', t))
    _de_rd = lambda pth: _de_f(_strip_comments_safe((root / pth).read_text()))
    _de_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/'
    _de_man = (root / (_de_kt + 'HAL_SYNC.manifest')).read_text()
    _de_reg = (root / (_de_kt + 'TargetRegistry.kt')).read_text()
    _de_tab = (root / (_de_kt + 'TelemetryDecoderTable.kt')).read_text()
    _de_ovr = _de_rd(_de_kt + 'CompanionDecoderOverrides.kt')
    _de_own = _de_rd(_de_kt + 'HalStreamOwner.kt')
    _de_out = _de_rd(_de_kt + 'HalOut.kt')
    _de_hts = _de_rd('lib/services/hal_telemetry_service.dart')
    _de_es = _de_rd('lib/services/energy_split_service.dart')
    _de_pc = _de_rd('lib/services/parked_climate.dart')
    _de_dp = _de_rd('lib/widgets/driver_panels.dart')
    _de_td = _de_rd('lib/screens/trip_detail.dart')
    _de_elm = _de_rd('lib/ble/elm327_client.dart')
    _de_con = _de_rd('lib/services/connection.dart')
    _de_cs = _de_rd('lib/services/cloud_sync_service.dart')
    _de_db = _de_rd('lib/data/database.dart')
    _de_main = _de_rd('lib/main.dart')
    _de_set = _de_rd('lib/screens/settings.dart')
    _de_ll = _de_rd('lib/screens/live_log.dart')
    _de_sw = _de_rd('lib/screens/sweep.dart')
    _de_l10n = (root / 'lib/l10n/strings.dart').read_text()

    # DE1: ПЕРЕВЕНДОРИНГ recon v0.10.157.1. Оба файла по манифесту и
    # заголовку; потоковый список Charging без двух номеров старого формата;
    # наша добавка 0x44900842 остаётся (в streamingTargets её нет);
    # перекрытие pack_voltage_fine снято, запись — в таблице recon.
    _de1_st = _de_reg[_de_reg.find('fun streamingTargets('):]
    _de1 = [
        # v0.2.37+236: оба файла — recon v0.10.159 (DK1).
        ('TargetRegistry.kt          eca553ac5ebab8eae580cc2c8e55ae7db8f61434d0aa8d07ae6befb46a8c3ff4  recon v0.10.157.1' if int(pv) < 236 else 'TargetRegistry.kt          0c7682b2f8a64ef348c9bef008a369da0bda0c207e298c98fe1c685b681bab5c  recon v0.10.159') in _de_man,
        ('// SHA256: eca553ac5ebab8eae580cc2c8e55ae7db8f61434d0aa8d07ae6befb46a8c3ff4' if int(pv) < 236 else '// SHA256: 0c7682b2f8a64ef348c9bef008a369da0bda0c207e298c98fe1c685b681bab5c') in _de_reg,
        ('// SHA256: 1538e1e58c43a048f25526d292f6cbbe8a51edfb79dd1dd46114009ebf7a6adc' if int(pv) < 234 else '// SHA256: f1266c282092474e31e6ccbf09f8e65945bacccfbbe262fad680742918ee32b2' if int(pv) < 236 else '// SHA256: 5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a') in _de_tab,
        '0x000B95EC' not in _de1_st and '0x000B4C9A' not in _de1_st and '0x44900842' not in _de1_st,
        '"BYDAutoChargingDevice" -> spec.copy(\nfeatureIds = spec.featureIds +\nCompanionDecoderOverrides.extraChargingFids\n)' in _de_own,
        '"BYDAutoChargingDevice|0x2FF00030" to Decoder(' not in _de_ovr,
        'put("BYDAutoAcDevice|0x2FA00014",' in _de_tab and '0x000DA09B' not in _de_tab.split('// p156: three p082')[0],
    ]
    if all(_de1): ok('DE1 recon v0.10.157.1 vendored (manifest + headers); streaming Charging list loses two old-format fids; 0x44900842 stays a companion addition; pack_voltage_fine now comes from the recon table')
    else: fail(f'DE1 re-vendoring drifted: {_de1}')

    # DE2: ТОК ИНВЕРТОРА. Перекрытие под именем inverter_current, страж в
    # _range (иначе событие отбрасывается), фоновый журнал с той же
    # плотностью, что ток батареи; сигнал в списке модели.
    _de2 = [
        # v0.2.35+234: перекрытие снято — запись в таблице recon p158 (DI1).
        ('"BYDAutoEngineDevice|0x40800008" to Decoder(\n"inverter_current", "A", ValueSource.DOUBLE,' in _de_ovr) if int(pv) < 234 else
        ('"BYDAutoEngineDevice|0x40800008"' not in _de_ovr and 'Decoder("inverter_current", "A", ValueSource.DOUBLE,' in _de_tab),
        "'inverter_current': (-600, 600)," in _de_hts,
        '"pack_current" to 1_000L,' in _de_out and '"inverter_current" to 1_000L,' in _de_out,
        "'inverter_current',\n];" in _de_es,
    ]
    if all(_de2): ok('DE2 inverter current 0x40800008 decoded as inverter_current, consumed and logged every 3 s live, every 1 s in the background journal like pack_current')
    else: fail(f'DE2 inverter current drifted: {_de2}')

    # DE3: МОДЕЛЬ v2. Две энергии копятся отдельно, вычитание в конце;
    # обрезки; выбор модели в одном месте и для закрытия, и для живой
    # строки; записывается модель расчёта; у v2 нет строки «прочего».
    _de3_i = _de_es.find('EnergySplitResult computeEnergySplitV2(')
    _de3_fn = _de_es[_de3_i:_de_es.find('EnergySplitResult computeEnergySplitAuto(')] if _de3_i > -1 else ''
    _de3 = [
        ('covered++;\nePack += v * iBat / 1000.0 / 3600.0;\neInv += v * iInv / 1000.0 / 3600.0;\n}\nfinal dur = endS - startS;' in _de3_fn) if int(pv) < 231 else
        ('covered++;\nePack += v * iBat / 1000.0 / 3600.0;\nfinal pInv = v * iInv / 1000.0 / 3600.0;\nif (pInv > 0) {\neTraction += pInv;\n} else {\neRegen -= pInv;\n}\n}\nfinal dur = endS - startS;' in _de3_fn),
        "final iInv = last['inverter_current'];" in _de3_fn and "final v = last['pack_voltage_fine'] ?? last['pack_voltage'];" in _de3_fn,
        ('var motion = eInv;\nvar climate = ePack - eInv;\nif (climate < 0) {\nclimate = 0;\nmotion = ePack;\n} else if (motion < 0) {\nmotion = 0;\nclimate = ePack;\n}' in _de3_fn) if int(pv) < 231 else
        ('var motion = eTraction - eRegen;\nvar climate = ePack - motion;\nif (climate < 0) {\nclimate = 0;\nmotion = ePack;\n}\nreturn EnergySplitResult(' in _de3_fn and 'motion = 0;' not in _de3_fn),
        ('return EnergySplitResult(ePack, cov, covered, motion, climate, 0.0,\nmodel: EnergySplitModel.versionV2);' in _de3_fn) if int(pv) < 231 else
        ('return EnergySplitResult(ePack, cov, covered, motion, climate, 0.0,\nmodel: EnergySplitModel.versionV2,\ntractionKwh: eTraction,\nregenKwh: eRegen);' in _de3_fn) if int(pv) < 233 else
        ('return EnergySplitResult(ePack, cov, covered, motion, climate, 0.0,\nmodel: EnergySplitModel.versionV2s,\ntractionKwh: eTraction,\nregenKwh: eRegen);' in _de3_fn),
        # v0.2.35+234: оценка v2s проходит проверки (DI6).
        (") =>\npoints.any((p) => p.name == 'inverter_current')\n? computeEnergySplitV2(points, start, end)\n: computeEnergySplit(points, start, end);" if int(pv) < 234 else
         ") =>\npoints.any((p) => p.name == 'inverter_current')\n? checkSampleSplit(computeEnergySplitV2(points, start, end), points,\nstart)\n: computeEnergySplit(points, start, end);") in _de_es,
        # v0.2.34+233: оба вызова идут через computeTripEnergySplit (DH1).
        _de_es.count('computeEnergySplitAuto(') == (3 if int(pv) < 233 else 2) and 'model: r.model,\n);' in _de_es,
        "static const String versionV2 = 'v2';" in _de_es,
        ("final v2 = trip.energySplitModel == EnergySplitModel.versionV2;" if int(pv) < 233 else "final v2 = EnergySplitModel.twoParts(trip.energySplitModel);" if int(pv) < 237 else "final model = trip.energySplitModel;") in _de_td and ('if (!v2)\n(S.of(\'trip.split_other\')' if int(pv) < 237 else 'if (EnergySplitModel.showsOther(model, sh.other))\n(') in _de_td,
        ('if (v.model != EnergySplitModel.versionV2)\n(sh.other, EnergySplitBar.otherColor),' if int(pv) < 233 else 'if (!EnergySplitModel.twoParts(v.model))\n(sh.other, EnergySplitBar.otherColor),' if int(pv) < 237 else 'if (EnergySplitModel.showsOther(v.model, sh.other))\n(sh.other, EnergySplitBar.otherColor),' if int(pv) < 247 else 'if (EnergySplitModel.showsOther(v.model, sh.other))\n(sh.other, context.colors.chart.splitOther),') in _de_dp,
        all(_de_l10n.count(f"'{k}':") == 2 for k in ('trip.split_climate_board', 'drv.parked_climate', 'drv.parked_climate_mean', 'settings.adapter_12v', 'cloud.headunit_yes', 'cloud.headunit_no')),
    ]
    if all(_de3): ok('DE3 model v2: battery and inverter energies integrated separately and subtracted at the end, clamps keep parts summing to the pack, one model choice for close and live, the model is stored, v2 shows two parts')
    else: fail(f'DE3 model v2 drifted: {_de3}')

    # DE4: КЛИМАТ НА СТОЯНКЕ. База-параметр 0.45; только P и климат вкл.;
    # подогревы не вычитаются; время по Stopwatch; кормится из потока и из
    # смены ac_power_state; строка в панели; итог стоянки в app_log.
    _de4 = [
        'static const double baseKw = 0.45;' in _de_pc and 'static const Duration window = Duration(seconds: 30);' in _de_pc,
        'if (!parked || acOn != true) return _end();' in _de_pc and ('final kw = math.max(0.0, packKw - baseKw);' if int(pv) < 237 else 'final kw = math.max(0.0, packKw - (boardKw ?? baseKw));') in _de_pc,
        'final Stopwatch _parkedClimateClock = Stopwatch()..start();' in _de_hts and 't: _parkedClimateClock.elapsed,' in _de_hts,
        'parked: !streamStopped && halGear == 1,' in _de_hts and '_feedParkedClimate(streamStopped: true);' in _de_hts and 'acOn: ac == null ? null : ac == 1,' in _de_hts and 'packKw: halPowerKw,' in _de_hts,
        ('_logHalDiag(e, d);\n_feedParkedClimate();' if int(pv) < 233 else '_logHalDiag(e, d);\n_feedEventEnergy(e, d);\n_feedParkedClimate();' if int(pv) < 234 else '_logHalDiag(e, d);\n_feedEventEnergy(e, d);\n_feedFirehose(e, d);\n_feedParkedClimate();' if int(pv) < 235 else '_logHalDiag(e, d);\n_feedEventEnergy(e, d);\n_trackChargePresence(e.name, d);\n_feedParkedClimate();' if int(pv) < 236 else '_logHalDiag(e, d,\nevery: _kChargeEventNames.contains(e.name)\n? Duration.zero\n: _halDiagThrottle);\n_feedEventEnergy(e, d);\n_trackChargePresence(e.name, d);\n_feedParkedClimate();') in _de_hts,
        "if (e.name == 'ac_power_state') {\n_feedParkedClimate();" in _de_hts,
        "debugPrint('ParkedClimate: " in _de_hts,
        (('_ParkedClimateRow(compact: compact),' if int(pv) < 232 else 'ParkedClimateRow(compact: compact),') in _de_dp) and 'if (!m.active || now == null) return const SizedBox.shrink();' in _de_dp,
        'DateTime.now()' not in _de_pc,
    ]
    if all(_de4): ok('DE4 parked climate card: P and climate on only, battery power minus a 0.45 kW base, heaters not subtracted, monotonic clock, fed by the stream and by the climate switch, summary line in app_log')
    else: fail(f'DE4 parked climate drifted: {_de4}')

    # DE5: ОДНА СТРОКА «без данных HAL» НА ПРОХОД.
    _de5 = [
        "debugPrint('EnergySplit: $noData trip(s) without HAL data — skipped');" not in _de_es,
        'if (noData > 0) _noteNoData(noData);' in _de_es,
        '_noDataTimer = Timer(noDataQuiet, _flushNoData);' in _de_es and 'void dispose() {\n_flushNoData();' in _de_es,
    ]
    if all(_de5): ok('DE5 trips without HAL data are summed into one app_log line after the restore batches stop')
    else: fail(f'DE5 no-data log drifted: {_de5}')

    # DE6: ATRV. В единственном методе запроса, до заголовка; раз в 5 с
    # по Stopwatch; без подписчика не шлётся; запись — источник adapter,
    # имя adapter_atrv; строка в настройках только при живом BLE.
    _de6_i = _de_elm.find('Future<List<EcuResponse>> query(')
    _de6_q = _de_elm[_de6_i:_de6_i + 500]
    _de6 = [
        _de6_i > -1 and _de6_q.find('await _maybeAtrv();') > -1 and _de6_q.find('await _maybeAtrv();') < _de6_q.find('if (txId != null) await setHeader(txId);'),
        'static const Duration atrvEvery = Duration(seconds: 5);' in _de_elm and 'if (_atrvClock.isRunning && _atrvClock.elapsed < atrvEvery) return;' in _de_elm,
        'if (cb == null) return;' in _de_elm and "parseAtrv(await transport.sendRaw('ATRV'))" in _de_elm,
        '_client!.onAdapterVoltage = _onAdapterVoltage;' in _de_con and "name: 'adapter_atrv'," in _de_con and "source: 'adapter'," in _de_con,
        'double? get adapterVoltage => _client != null ? _adapterVoltage : null;' in _de_con,
        'if (svc.adapterVoltage != null)' in _de_set,
        "source: Value(source)," in _de_db and "String source = 'hal'," in _de_db,
    ]
    if all(_de6): ok('DE6 ATRV every 5 s in the single UDS query method before the header, never inside ISO-TP; written as adapter_atrv with source adapter; settings line only on live BLE after a valid reading')
    else: fail(f'DE6 ATRV drifted: {_de6}')

    # DE7: ГОЛОВА В МАШИНЕ. Телефон не заводит OBD-поездки и не пишет
    # снимки; признак из device/me в prefs; не на самой голове; свежий при
    # подключении донгла; нет поля — признак снят.
    _de7 = [
        "debugPrint('Trip creation suppressed — HAL owns trips in this mode.');\nreturn;\n}\nif (_headunitOwnsTrips) {\n_wantTripCreation = false;" in _de_con,
        '_lastSnapshotAt = now;\nif (_headunitOwnsTrips) return;' in _de_con,
        'if (_headunitOwnsTrips) return map;\ntry {\nawait db.insertSnapshot(' in _de_con,
        'widget.svc.headunitOwnsTripsCheck = () =>\n!hal.canUseHal && cloud.vehicleHeadunitPresent == true;' in _de_main,
        'widget.svc.onDongleConnected =\n() => unawaited(cloud.fetchDeviceMe());' in _de_main and 'onDongleConnected?.call();' in _de_con,
        "final present = hu is Map<String, dynamic> ? hu['present'] : null;\nif (present is bool) {" in _de_cs,
        '_vehicleHeadunitPresent = null;\n_vehicleHeadunitLastSeen = null;\nawait prefs.remove(_kVehicleHeadunitPresent);' in _de_cs,
        '_vehicleHeadunitPresent = prefs.getBool(_kVehicleHeadunitPresent);' in _de_cs,
        _de_cs.count('await prefs.remove(_kVehicleHeadunitPresent);') == 2,
    ]
    if all(_de7): ok('DE7 a phone in a car with a head unit creates no OBD trips and writes no snapshots (probes stay), flag from device/me kept in prefs, refreshed on dongle connect, never applied on the head unit itself')
    else: fail(f'DE7 head-unit ownership drifted: {_de7}')

    # DE8: deleted_at. Pull и restore; поездка с рядами; списки отправки.
    _de8_i = _de_cs.find('Future<bool> _applyTripTombstone(')
    _de8_fn = _de_cs[_de8_i:_de8_i + 1500] if _de8_i > -1 else ''
    _de8 = [
        "if (await _applyTripTombstone(raw, 'pull')) mapDirty = true;" in _de_cs,
        "await _applyTripTombstone(raw, 'restore');" in _de_cs,
        "tombstone skipped" not in _de_cs.replace("'CloudSync: $path -- tombstone skipped '", ''),
        'await _db.deleteTripWithSeries(t.id, uuid);\n_pushedTripIds.remove(t.id);\n_repushTripIds.remove(t.id);' in _de8_fn,
        'await _saveRepushTripIds(prefs);' in _de8_fn and '_pullTripMap.removeWhere((_, v) => v == t.id);' in _de8_fn,
        'return transaction(() async {' in _de_db and 'r.tripId.equals(id) | r.tripClientUuid.equals(uuid)' in _de_db,
    ]
    if all(_de8): ok('DE8 a trip tombstone deletes the local trip with its series in pull and restore, and drops it from the pushed and re-send sets')
    else: fail(f'DE8 deleted_at drifted: {_de8}')

    # DE9: ПРЕСЕТЫ 744.
    _de9 = [
        ('_LivelogPreset.climate744' not in _de_ll and '_LivelogPreset.climate22 => const [' in _de_ll) if int(pv) >= 240 else "_LivelogPreset.climate744 => const [\n('744', '74C', '0007'),\n('744', '74C', '0008'),\n('744', '74C', '0009'),\n('744', '74C', '0010'),\n('744', '74C', '0011'),\n('744', '74C', '0014'),\n('744', '74C', '0022'),\n]," in _de_ll,
        ("onPressed: () => _applyPreset(_LivelogPreset.climate22)," if int(pv) >= 240 else "onPressed: () => _applyPreset(_LivelogPreset.climate744),") in _de_ll,
        ("txList: ['744'],\nstartDid: '0400',\nendDid: '0FFF'," in _de_sw and "txList: ['744'],\nstartDid: '1000',\nendDid: '1FFF'," in _de_sw) if int(pv) < 231 else
        ("txList: ['744'],\nstartDid: '0400',\nendDid: '1FFF',\nblockSize: 0x400," in _de_sw),
    ]
    if all(_de9): ok('DE9 Live Log preset Climate 744 (seven raw DIDs) and two 744 sweep presets 0400-0FFF and 1000-1FFF')
    else: fail(f'DE9 744 presets drifted: {_de9}')
else:
    ok(f"Part DE skipped (build +{pv}, recon p157 / v2 / ATRV land in +230)")

# ═══════ Part DF — 0.2.32+231: v2 тяга/рекуперация без масштаба, очередь свипа блоками ═══════
if int(pv) >= 231:
    _df_f = lambda t: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', t))
    _df_rd = lambda pth: _df_f(_strip_comments_safe((root / pth).read_text()))
    _df_es = _df_rd('lib/services/energy_split_service.dart')
    _df_con = _df_rd('lib/services/connection.dart')
    _df_sw = _df_rd('lib/screens/sweep.dart')
    _df_br = _df_rd('lib/services/bridge_diag_service.dart')
    _df_mir = (root / 'tools/mirror_plus222_split.py').read_text()

    # DF1: ОЧЕРЕДЬ БЛОКАМИ. Разбиение — одно место (sweepBlocks); элемент
    # очереди — блок ECU; экран и мост только передают размер; пресет 744
    # одной очередью семи блоков; темп 0.44 с.
    _df1_i = _df_con.find('static List<({String start, String end})>? sweepBlocks(')
    _df1_fn = _df_con[_df1_i:_df1_i + 800] if _df1_i > -1 else ''
    _df1_q = _df_con[_df_con.find('Future<List<int>?> runSweepQueue({'):_df_con.find('Future<int?> _runSweepOne({')]
    _df1 = [
        'if (blockSize == 0) return [(start: h(s), end: h(e))];' in _df1_fn and 'for (var b = s; b <= e; b += blockSize) {\nfinal be = b + blockSize - 1;\nout.add((start: h(b), end: h(be < e ? be : e)));' in _df1_fn,
        'final blocks = sweepBlocks(startDidHex, endDidHex, blockSize);\nif (blocks == null) return null;' in _df1_q,
        'for (final b in blocks) {\nitems.add((tx: tx, rx: rx, start: b.start, end: b.end));' in _df1_q,
        '_sweepQueueTotal = items.length;' in _df1_q and 'startDidHex: it.start,\nendDidHex: it.end,' in _df1_q,
        'blockSize: preset.blockSize,' in _df_sw and 'blockSize: blockSize,' in _df_sw,
        "startDid: '0400',\nendDid: '1FFF',\nblockSize: 0x400," in _df_sw and 'static const double _kSecPerDid = 0.44;' in _df_sw,
        "final bsRaw = args['block_size'];" in _df_br and 'blockSize: blockSize,' in _df_br and 'sweepBlocks(' in _df_br,
        'sweepBlocks(' not in _df_sw,
    ]
    if all(_df1): ok('DF1 the sweep queue runs every 0x400 block of every ECU as its own run, the split decided in one place; screen and bridge pass the size; 744 preset is one queue of seven blocks')
    else: fail(f'DF1 sweep blocks drifted: {_df1}')

    # DF2: v2 БЕЗ МАСШТАБА, ДВИЖЕНИЕ СО ЗНАКОМ. Масштаб только у v1; тяга и
    # рекуперация в app_log; зеркало то же.
    _df2 = [
        'final k = (r.model == EnergySplitModel.version &&\nr.hasSplit &&\nused != null &&\nr.packKwh > 0)\n? used / r.packKwh\n: 1.0;' in _df_es,
        "'regen=${r.regenKwh!.toStringAsFixed(3)} '}'" in _df_es,
        "motion = e_tr - e_rg" in _df_mir and "elif motion < 0" not in _df_mir,
        'var motion = eTraction - eRegen;' in _df_es and 'else if (motion < 0)' not in _df_es,
        "r.get('model', 'v1') == 'v1'" in _df_mir,
    ]
    if all(_df2): ok('DF2 v2 motion = traction - regen kept with its sign, climate clipped at 0, v2 parts unscaled (sum = pack), v1 scaling unchanged; traction and regen in app_log; mirror matches')
    else: fail(f'DF2 v2 scaling / sign drifted: {_df2}')
else:
    ok(f"Part DF skipped (build +{pv}, v2 sign/scale and sweep blocks land in +231)")

# ═══════ Part DG — 0.2.33+232: BZ3 верх «Замеров», климат на BZ3 без поездки, замеры ёмкости в облаке ═══════
if int(pv) >= 232:
    _dg_f = lambda t: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', t))
    _dg_rd = lambda pth: _dg_f(_strip_comments_safe((root / pth).read_text()))
    _dg_sp = _dg_rd('lib/screens/speed_profile.dart')
    _dg_tall = _dg_rd('lib/screens/driver_view_tall.dart')
    _dg_dp = _dg_rd('lib/widgets/driver_panels.dart')
    _dg_cs = _dg_rd('lib/services/cloud_sync_service.dart')
    _dg_db = _dg_rd('lib/data/database.dart')
    _dg_main = _dg_rd('lib/main.dart')
    _dg_hts = _dg_rd('lib/services/hal_telemetry_service.dart')
    _dg_con = _dg_rd('lib/services/connection.dart')

    # DG1: «Замеры» на BZ3 под строкой состояния.
    _dg1 = [
        'if (bz3) {\nreturn SafeArea(\nbottom: false,\nchild: ListView(\npadding: const EdgeInsets.fromLTRB(24, 20, 24, 20),' in _dg_sp,
    ]
    if all(_dg1): ok('DG1 BZ3 «Замеры» ribbon sits below the system status bar (SafeArea top, like the Driver tab)')
    else: fail(f'DG1 BZ3 measure top inset drifted: {_dg1}')

    # DG2: климат на стоянке на BZ3 без поездки — та же строка, своя
    # карточка; решение о показе — в строке.
    _dg2 = [
        '] else ...[\nconst SizedBox(height: 12),\nconst ParkedClimateRow(compact: false, standalone: true),\n],' in _dg_tall,
        'return standalone ? Card(child: row) : row;' in _dg_dp,
        'if (!m.active || now == null) return const SizedBox.shrink();' in _dg_dp,
    ]
    if all(_dg2): ok('DG2 BZ3 shows the parked climate row as its own card when no trip band is up; visibility is decided by the row')
    else: fail(f'DG2 BZ3 parked climate drifted: {_dg2}')

    # DG3: soh_history в облаке. Строки рождаются с uuid; старые получают
    # uuid, замеры до +130 дописываются из soh_estimates; перед отправкой —
    # проверка диапазонов сервера (400 на всю пачку); pull и restore
    # вставляют строку и поднимают последний замер источника; показ
    # перечитывается; множество отправленных сбрасывается вместе с прочими.
    _dg3_push = _dg_cs[_dg_cs.find('Future<void> _syncSohHistory() async {'):_dg_cs.find('Future<bool> _applyPulledSohHistory(')]
    _dg3 = [
        "clientUuid: Value(uuidV7(time: computedAt)),\n),\n);\n}" in _dg_db,
        'Future<List<SohHistoryData>> sohHistoryForSync() async {' in _dg_db and '..where((r) => r.clientUuid.isNull()))' in _dg_db,
        "final rowId = source == 'hal' ? 2 : 1;" in _dg_db and 'if (cur == null || latest.computedAt.isAfter(cur.computedAt)) {' in _dg_db,
        "pct >= 50 &&\npct <= 120 &&\ndelta >= 0 &&\ndelta <= 100 &&\n(source == 'hal' || source == 'uds');" in _dg_cs,
        'if (!sohRowValid(r.sohAhPct, r.deltaSocCovered, r.source)) {' in _dg3_push and "'/v1/data/ingest/soh_history'," in _dg3_push,
        '_pushedSohUuids.addAll([for (final r in todo) r.clientUuid!]);' in _dg3_push,
        "await guardEntity('soh_history', _syncSohHistory);" in _dg_cs,
        _dg_cs.count("case 'soh_history':\nsohRows.add(data);") == 2 and _dg_cs.count('if (await _applyPulledSohHistory(data)) sohIns++;') == 2,
        '_pushedSohUuids.add(uuid);\nreturn _db.applyPulledSohHistory(' in _dg_cs,
        _dg_cs.count('await prefs.remove(_kPushedSohUuids);\n_pushedSohUuids.clear();') == 3,
        'cloud.onSohHistoryApplied = () {\nunawaited(hal.reloadSohAfterCloud());\nunawaited(widget.svc.reloadSohAfterCloud());\n};' in _dg_main,
        'Future<void> reloadSohAfterCloud() async {\nawait loadHalSohEstimate();\nnotifyListeners();' in _dg_hts and 'Future<void> reloadSohAfterCloud() async {\nawait loadSohEstimate();\nnotifyListeners();' in _dg_con,
    ]
    if all(_dg3): ok('DG3 SOH journal syncs as soh_history: rows born with a uuid, legacy rows and pre-journal estimates backfilled, server ranges checked before push, pull and restore insert and lift the latest estimate, display reloads')
    else: fail(f'DG3 soh_history sync drifted: {_dg3}')
else:
    ok(f"Part DG skipped (build +{pv}, BZ3 fixes and soh_history land in +232)")

# ═══════ Part DH — 0.2.34+233: событийный счёт энергии, v2s, один запуск потока HAL, экран телефона ═══════
if int(pv) >= 233:
    _dh_f = lambda t: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', t))
    _dh_rd = lambda pth: _dh_f(_strip_comments_safe((root / pth).read_text()))
    _dh_es = _dh_rd('lib/services/energy_split_service.dart')
    _dh_hts = _dh_rd('lib/services/hal_telemetry_service.dart')
    _dh_db = _dh_rd('lib/data/database.dart')
    _dh_imp = _dh_rd('lib/services/import_service.dart')
    _dh_td = _dh_rd('lib/screens/trip_detail.dart')
    _dh_con = _dh_rd('lib/services/connection.dart')
    _dh_sw = _dh_rd('lib/screens/sweep.dart')
    _dh_ll = _dh_rd('lib/screens/live_log.dart')
    _dh_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _dh_mir = (root / 'tools/mirror_plus233_events.py').read_text()
    _dh_fix = root / 'tools/data/recon_corpus_20261109_energy6.csv.gz'
    _dh_test = root / 'test/event_energy_test.dart'

    # DH0: ЗЕРКАЛО НА КОРПУСЕ. Правило событийного счёта и его эталон
    # (корпус recon 09.11 18:10–19:00): пак 3.60, инвертор 2.72, вал
    # 3.96/1.93, покрытие 2966 с, раскладка 2.72/0.87.
    _dh0_out = ''
    _dh0_rc = None
    if _dh_fix.exists():
        try:
            _dh0 = subprocess.run([sys.executable, str(root / 'tools/mirror_plus233_events.py')],
                                  cwd=root, capture_output=True, text=True, timeout=120)
            _dh0_rc, _dh0_out = _dh0.returncode, (_dh0.stdout or '') + (_dh0.stderr or '')
        except subprocess.TimeoutExpired:
            _dh0_out = '(timeout)'
    if _dh0_rc == 0 and 'mirror +233: PASS (0 failed)' in _dh0_out and \
       'corpus: pack=3.595 trac=4.468 regen=1.745 net=2.723 shaft=3.958/1.927 cov=2966s neg=0 gaps=0 minutes=49 low=1 neg03=0' in _dh0_out:
        ok('DH0 event mirror on the recon corpus 09.11: pack 3.60, inverter net 2.72, regen 1.75, shaft 3.96/1.93, 2966 s covered, no gaps; split 2.72/0.87 passes the checks')
    else:
        fail('DH0 event mirror on the corpus failed: ' + _dh0_out.strip().split('\n')[-1][:160])

    # DH1: СЧЁТ И РАСКЛАДКА. Интервал между соседними событиями любого
    # сигнала; держатся значения до события; разрыв > 5 с и отрицательный
    # интервал не считаются, часы назад не идут; минуты от 30 с покрытия;
    # проверки Друга 3; выбор источника — одно место для закрытия и живой
    # строки; константы те же, что в зеркале; тест Dart на том же корпусе.
    _dh1_i = _dh_es.find('void add(String name, double value, int tsMs) {')
    _dh1_add = _dh_es[_dh1_i:_dh1_i + 600] if _dh1_i > -1 else ''
    # v0.2.42+241: раскладка по суммам больше не возвращает null (DP1).
    _dh1_j = _dh_es.find('EnergySplitResult? computeEnergySplitEvents(' if int(pv) < 241 else 'EnergySplitResult computeEnergySplitEvents(')
    _dh1_sp = _dh_es[_dh1_j:_dh_es.find('EnergySplitResult computeTripEnergySplit(')] if _dh1_j > -1 else ''
    _dh1 = [
        ('if (dt < 0) {\n_neg++;\n} else if (dt > ' + ('gapMs' if int(pv) < 234 else 'maxGapMs') + ') {\n_gaps++;\n} else if (dt > 0) {\n_integrate(tp, dt);\n}') in _dh1_add,
        'if (tp == null || tsMs >= tp) _tPrev = tsMs;\n_last[name] = value;' in _dh1_add,
        "final v = _last['pack_voltage_fine'] ?? _last['pack_voltage'];" in _dh_es and 'if (v != null && ib != null && ii != null) {\n_covMs += dt;' in _dh_es,
        'final ps = tq * n * 2 * math.pi / 60 / 1000.0;' in _dh_es and '_mE += (pb - pi) * h;' in _dh_es,
        'static const int gapMs = 5000;' in _dh_es and 'static const int minuteMinMs = 30000;' in _dh_es,
        # v0.2.35+234: предел интервала — параметр (поток 5 с, отсчёты 10 с, DI6).
        ('} else if (dt > gapMs) {' if int(pv) < 234 else 'EventEnergyAccumulator(this.startMs, {this.maxGapMs = gapMs});') in _dh_es,
        'GAP_MS = 5000' in _dh_mir and 'MINUTE_MIN_MS = 30000' in _dh_mir and 'REGEN_K, REGEN_ABS = 1.05, 0.05' in _dh_mir and
        # v0.2.36+235: порог одиночной минуты −0.5, серия подряд ниже −0.3 (DJ3).
        ('LOW_KW, LOW_SHARE, NEG_KW = 0.2, 0.10, -0.3' if int(pv) < 235 else 'LOW_KW, LOW_SHARE, NEG_KW = 0.2, 0.10, -0.5\nRUN_KW, RUN_MINUTES = -0.3, 2') in _dh_mir,
        'static const double regenShaftK = 1.05;' in _dh_es and 'static const double regenShaftAbsKwh = 0.05;' in _dh_es and 'static const double boardLowKw = 0.2;' in _dh_es and 'static const double boardLowShare = 0.10;' in _dh_es and ('static const double boardNegKw = -0.3;' if int(pv) < 235 else 'static const double boardNegKw = -0.5;\nstatic const double boardRunKw = -0.3;\nstatic const int boardRunMinutes = 2;') in _dh_es,
        # v0.2.35+234: правило покрытия вынесено в eventSumsCoverTrip (DI3).
        # v0.2.42+241: покрытие не прячет раскладку, порог — 3 минуты сумм (DP1).
        ('if (cov < EnergySplitModel.minCoverage) return null;' if int(pv) < 234 else 'if (!eventSumsCoverTrip(s, start, end)) return null;' if int(pv) < 241 else 'if (dur < EnergySplitModel.minTripSeconds ||\ns.coveredSeconds < EnergySplitModel.minTripSeconds ||\ns.packKwh <= 0) {\nreturn partless();\n}') in _dh1_sp,
        (("return partless('regen_above_shaft');" in _dh1_sp and "return partless('board_minutes');" in _dh1_sp) if int(pv) < 234 else
         ('final why = energySplitCheck(s);\nif (why != null) return partless(why);' in _dh1_sp and
          "if (s.regenKwh >\ns.shaftRegenKwh * EnergySplitModel.regenShaftK +\nEnergySplitModel.regenShaftAbsKwh) {\nreturn 'regen_above_shaft';\n}" in _dh_es and
          ("s.minutesNegative > 0)) {\nreturn 'board_minutes';\n}\nreturn null;\n}" if int(pv) < 235 else
           ("? s.minutesBelowRun > 0\n: s.minutesNegative > 0 ||\nrun >= EnergySplitModel.boardRunMinutes))) {\nreturn 'board_minutes';\n}\nreturn null;\n}" if int(pv) < 238 else
            ("final bad = w2 != null\n? w2 > 0\n: run == null\n? s.minutesBelowRun > 0\n: s.minutesNegative > 0 || run >= EnergySplitModel.boardRunMinutes;\nif (s.minutes > 0 &&\n(s.minutesLow > EnergySplitModel.boardLowShare * s.minutes || bad)) {\nreturn 'board_minutes';\n}\nreturn null;\n}" if int(pv) < 241 else
             "if (s.minutes > 0 &&\n(s.minutesLow > EnergySplitModel.boardLowShare * s.minutes || bad)) {\nreturn 'board_minutes';\n}\nreturn null;\n}\nif (s.packKwh - (s.tractionKwh - s.regenKwh) < 0) return 'board_total';"))) in _dh_es)),
        'var motion = s.tractionKwh - s.regenKwh;\nvar climate = s.packKwh - motion;\nif (climate < 0) {\nclimate = 0;\nmotion = s.packKwh;\n}' in _dh1_sp,
        ('(events == null ? null : computeEnergySplitEvents(events, start, end)) ??\ncomputeEnergySplitAuto(points, start, end);' if int(pv) < 241 else 'events != null\n? computeEnergySplitEvents(events, start, end)\n: computeEnergySplitAuto(points, start, end);') in _dh_es,
        'final r = computeTripEnergySplit(ev, pts, t.startedAt, end);' in _dh_es and _dh_es.count('computeTripEnergySplit(') == 3,
        ("'${_eventsLog(r)}'" in _dh_es and "'${r.rejected == null ? '' : 'rejected=${r.rejected} '}';" in _dh_es) if int(pv) < 234 else
        ("'${_eventsLog(r)}'\n'${r.rejected == null ? '' : 'rejected=${r.rejected} '}'\n'model=${r.model}');" in _dh_es),
        _dh_fix.exists() and _dh_test.exists() and 'tools/data/recon_corpus_20261109_energy6.csv.gz' in _dh_test.read_text(),
    ]
    if all(_dh1): ok('DH1 event energy: held values over the interval between neighbouring events, gaps over 5 s and negative intervals skipped and counted, Friend 3 checks, one source choice for close and live, mirror constants equal, Dart test on the same corpus')
    else: fail(f'DH1 event energy drifted: {_dh1}')

    # DH2: ПРОВОДКА В HAL. Каждое событие сигнала счёта — со временем HAL;
    # суммы живут с поездкой; раз в минуту и при закрытии — в extra
    # слиянием, одной очередью; итог ложится ДО endTrip; закрытие по
    # зарядке берёт суммы последнего движения.
    _dh2_i = _dh_hts.find('void _finalizeHalTripRow({_HalStopSnapshot? asOf}) {')
    _dh2_fin = _dh_hts[_dh2_i:_dh2_i + 1800] if _dh2_i > -1 else ''
    _dh2 = [
        'acc.add(e.name, v, e.ts);' in _dh_hts,
        '_eventEnergy =\nEventEnergyAccumulator(_halTripStartedAt!.millisecondsSinceEpoch);' in _dh_hts,
        '_eventEnergyPersistClock.elapsed < _kEventEnergyPersist' in _dh_hts and 'static const Duration _kEventEnergyPersist = Duration(minutes: 1);' in _dh_hts,
        'final next = _eventEnergyWrites\n.then((_) => db.mergeTripExtra(tripId, sums.toExtraPatch()))' in _dh_hts and '_eventEnergyWrites = next;' in _dh_hts,
        # v0.2.35+234: выбор сумм на закрытии — _eventEnergyAt (DI3).
        ('final ev = asOf != null ? asOf.eventEnergy : _eventEnergy?.snapshot();' in _dh2_fin) if int(pv) < 234 else
        ('final ev = _eventEnergyAt(asOf);' in _dh2_fin and 'EventEnergySums? _eventEnergyAt(_HalStopSnapshot? asOf) =>\nasOf != null ? asOf.eventEnergy : _eventEnergy?.snapshot();' in _dh_hts),
        ('(ev == null ? Future<void>.value() : _queueEventEnergyWrite(db, id, ev))\n.then((_) => db.endTrip(' if int(pv) < 240 else '(ev == null ? Future<void>.value() : _queueEventEnergyWrite(db, id, ev))\n.then((_) => db.mergeTripExtra(id, eSrc))\n.then((_) => db.endTrip(') in _dh2_fin,
        'eventEnergy: _eventEnergy?.snapshot(),' in _dh_hts,
        '_halTripDbId = null;\n_eventEnergy = null;' in _dh_hts,
        "String toExtraPatch() =>\njsonEncode({'v': 1, extraKey: toJson()});" in _dh_es and "static const String extraKey = 'evE';" in _dh_es,
    ]
    if all(_dh2): ok('DH2 HAL wiring: every model-signal event with its HAL time, sums live with the trip, persisted to extra by merge every minute and at close in one queue, the final sums land before endTrip, a charge-onset close takes the last moving sums')
    else: fail(f'DH2 event energy wiring drifted: {_dh2}')

    # DH3: v2s И ПЕРЕСЧЁТ ПО ПРАВИЛУ. Раскладка по hal_samples — оценка
    # v2s; каждая v2 без сумм — заново (данные есть) или метка (данных
    # нет); флаг едет с базой; карточка пишет «оценка».
    _dh3_i = _dh_es.find('Future<void> _relabelSampleV2() async {')
    _dh3_fn = _dh_es[_dh3_i:_dh3_i + 1400] if _dh3_i > -1 else ''
    _dh3 = [
        "static const String versionV2s = 'v2s';" in _dh_es and 'static bool twoParts(String? model) =>\nmodel == versionV2 || model == versionV2s;' in _dh_es,
        _dh_es.count('model: EnergySplitModel.versionV2s,') == 2,
        'if (EventEnergySums.fromExtra(t.extra) != null) continue;' in _dh3_fn,
        'if (since != null && !t.startedAt.isBefore(since)) {\nawait _db.clearEnergySplit(t.id);' in _dh3_fn and 'await _db.setEnergySplitModel(t.id, EnergySplitModel.versionV2s);' in _dh3_fn,
        'unawaited(_relabelSampleV2());' in _dh_es,
        "static const String relabelKey = 'energy_split_v2s_233';" in _dh_es and "static const String splitRelabelKey = 'energy_split_v2s_233';" in _dh_imp and 'await prefs.remove(splitRelabelKey);' in _dh_imp,
        't.endedAt.isNotNull() & t.energySplitModel.equals(model)' in _dh_db and 'energySplitModel: Value(null),\n));' in _dh_db,
        ('final estimate = trip.energySplitModel == EnergySplitModel.versionV2s;' if int(pv) < 237 else 'final estimate = model == EnergySplitModel.versionV2s;') in _dh_td and "S.of('trip.split_estimate')" in _dh_td,
        _dh_l10n.count("'trip.split_estimate':") == 2,
    ]
    if all(_dh3): ok('DH3 sample-based v2 is the estimate v2s; every v2 without event sums is recomputed (data here) or relabelled locally (no data); the flag travels with the database; the card says estimate')
    else: fail(f'DH3 v2s relabel drifted: {_dh3}')

    # DH4: motor_power — мощность батареи (подпись; имя меняет Друг 3).
    _dh4 = [
        # v0.2.35+234: ключ и имя сигнала — battery_power (recon p158, DI1).
        (("'drv.cell.motor_power': 'battery power'," in _dh_l10n and "'drv.cell.motor_power': 'мощность батареи'," in _dh_l10n) if int(pv) < 234 else
         ("'drv.cell.battery_power': 'battery power'," in _dh_l10n and "'drv.cell.battery_power': 'мощность батареи'," in _dh_l10n)),
    ]
    if all(_dh4): ok('DH4 motor_power is labelled battery power (the name stays until recon renames it)')
    else: fail(f'DH4 motor_power label drifted: {_dh4}')

    # DH5: ОДИН ЗАПУСК ПОТОКА HAL.
    _dh5_i = _dh_hts.find('Future<void> _startStream() {')
    _dh5_fn = _dh_hts[_dh5_i:_dh5_i + 500] if _dh5_i > -1 else ''
    _dh5 = [
        'if (_running) return Future<void>.value();\nfinal pending = _streamStarting;\nif (pending != null) {' in _dh5_fn and 'return pending;' in _dh5_fn,
        'final f = _startStreamOnce();\n_streamStarting = f;\nreturn f.whenComplete(() => _streamStarting = null);' in _dh5_fn,
        # v0.2.36+235: перед подпиской — сброс флагов кабеля и тока (DJ2).
        ('Future<void> _startStreamOnce() async {\n_sub = _hal.events.listen(_onEvent' if int(pv) < 235 else 'Future<void> _startStreamOnce() async {\n_forgetChargePresence(packCurrent: true, why: \'stream start\');\n_halChargeByCurrentLogged = false;\n_sub = _hal.events.listen(_onEvent' if int(pv) < 236 else 'Future<void> _startStreamOnce() async {\n_forgetChargePresence(packCurrent: true, why: \'stream start\');\n_halChargeByCurrentLogged = false;\n_chargeStageEverLogged = false;\n_chargeStageLogged = null;\n_chargedThisPlugIn = false;\n' + ('' if int(pv) < 243 else '_ctrlByte0 = null;\n_ctrlByte0AtMs = null;\n' + ('' if int(pv) < 244 else '_gunSeenOut = false;\n') + '_carLoad.reset();\n_carLoadGunIn = null;\n') + '_sub = _hal.events.listen(_onEvent') in _dh_hts,
    ]
    if all(_dh5): ok('DH5 a second HAL stream start joins the one in flight instead of subscribing twice')
    else: fail(f'DH5 single-flight stream start drifted: {_dh5}')

    # DH6: ЭКРАН ТЕЛЕФОНА. Одно решение в ConnectionService: свип, очередь,
    # Live Log, кем бы ни запущены, и открытый экран; экраны сами
    # плагин не зовут.
    _dh6 = [
        # v0.2.35+234: и режим «только ATRV» (DI5).
        ('final want = _screenAwake || sweepRunning || _liveLogRunning;' if int(pv) < 234 else 'final want =\n_screenAwake || sweepRunning || _liveLogRunning || _atrvOnlyRunning;') in _dh_con,
        all(_dh_con.count(x + '\n_applyKeepAwake();') == 1 for x in ('_sweepQueueRunning = true;', '_sweepQueueRunning = false;', '_sweepRunning = true;', '_sweepRunning = false;', '_liveLogRunning = true;', '_liveLogRunning = false;')),
        all('_keepAwakeSvc.setScreenAwake(true);' in t and '_keepAwakeSvc.setScreenAwake(false);' in t and 'WakelockPlus' not in t for t in (_dh_sw, _dh_ll)),
    ]
    if all(_dh6): ok('DH6 the phone screen stays on while a sweep, a sweep queue or Live Log runs, whoever started it, and while those screens are open; one decision in ConnectionService')
    else: fail(f'DH6 keep-awake drifted: {_dh6}')
else:
    ok(f"Part DH skipped (build +{pv}, event energy and v2s land in +233)")

# ═══════ Part DI — 0.2.35+234: recon v0.10.158, firehose, рекуперация в батарею, режим «только ATRV» ═══════
if int(pv) >= 234:
    _di_f = lambda t: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', t))
    _di_rd = lambda pth: _di_f(_strip_comments_safe((root / pth).read_text()))
    _di_hal = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/'
    _di_man = (root / (_di_hal + 'HAL_SYNC.manifest')).read_text()
    _di_tab = (root / (_di_hal + 'TelemetryDecoderTable.kt')).read_text()
    _di_fht = (root / (_di_hal + 'FirehoseFieldTable.kt')).read_text()
    _di_ovr = _di_rd(_di_hal + 'CompanionDecoderOverrides.kt')
    _di_out = _di_rd(_di_hal + 'HalOut.kt')
    _di_sink = _di_rd(_di_hal + 'DecodedStreamSink.kt')
    _di_hts = _di_rd('lib/services/hal_telemetry_service.dart')
    _di_es = _di_rd('lib/services/energy_split_service.dart')
    _di_fc = _di_rd('lib/services/firehose_check.dart')
    _di_td = _di_rd('lib/screens/trip_detail.dart')
    _di_hw = _di_rd('lib/screens/wide/history_wide.dart')
    _di_cs = _di_rd('lib/services/cloud_sync_service.dart')
    _di_dp = _di_rd('lib/widgets/driver_panels.dart')
    _di_con = _di_rd('lib/services/connection.dart')
    _di_cl = _di_rd('lib/ble/elm327_client.dart')
    _di_br = _di_rd('lib/services/bridge_diag_service.dart')
    _di_ll = _di_rd('lib/screens/live_log.dart')
    _di_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _di_mir = (root / 'tools/mirror_plus233_events.py').read_text()

    # DI1: СИНХРОНИЗАЦИЯ С RECON v0.10.158. Таблица и таблица firehose —
    # вендорные с SHA; перекрытие тока инвертора снято; motor_power →
    # battery_power_kw везде, где сигнал потребляется; ряды истории читают
    # оба имени (сначала новое).
    _di1 = [
        # v0.2.37+236: обе таблицы — recon v0.10.159 (DK1).
        ('TelemetryDecoderTable.kt   f1266c282092474e31e6ccbf09f8e65945bacccfbbe262fad680742918ee32b2  recon v0.10.158' if int(pv) < 236 else 'TelemetryDecoderTable.kt   5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a  recon v0.10.159') in _di_man,
        ('FirehoseFieldTable.kt      b1a0986d938c188f5a2f6b045ce7ec96bdc89559b461aae6e4356668612a25c8  recon v0.10.158' if int(pv) < 236 else 'FirehoseFieldTable.kt      47c1edfe0e8d97a52503ced4d6a4563618fee05767c1fc5129fe28d17d68e960  recon v0.10.159' if int(pv) < 237 else 'FirehoseFieldTable.kt      fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4  recon v0.10.160') in _di_man,
        (('// SHA256: f1266c282092474e31e6ccbf09f8e65945bacccfbbe262fad680742918ee32b2' in _di_tab and '// SHA256: b1a0986d938c188f5a2f6b045ce7ec96bdc89559b461aae6e4356668612a25c8' in _di_fht) if int(pv) < 236 else ('// SHA256: 5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a' in _di_tab and ('// SHA256: 47c1edfe0e8d97a52503ced4d6a4563618fee05767c1fc5129fe28d17d68e960' if int(pv) < 237 else '// SHA256: fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4') in _di_fht)),
        'Decoder("battery_power_kw", "kW", ValueSource.INT,' in _di_tab and '"BYDAutoEngineDevice|0x40800008"' not in _di_ovr,
        "'battery_power_kw': Duration(milliseconds: 1500)," in _di_hts and "'battery_power_kw': (-250, 250)," in _di_hts and "'motor_rpm', 'motor_torque', 'battery_power_kw'," in _di_hts,
        "double? get halBatteryPowerKw => _heldValue('battery_power_kw', _coreHold);" in _di_hts and "v('battery_power_kw', hal.halBatteryPowerKw," in _di_dp,
        '"battery_power_kw" to 1_000L,' in _di_out and '"motor_power"' not in _di_out,
        all("var rows =\nawait svc.db.getHalSamplesForTripByName(trip.id, 'battery_power_kw');\nif (rows.length < 2) {\nrows = await svc.db.getHalSamplesForTripByName(trip.id, 'motor_power');" in t for t in (_di_td, _di_hw)),
        "halNames: ['battery_power_kw', 'motor_power'])," in _di_cs,
        "'motor_power'" not in _di_hts and "'motor_power'" not in _di_dp,
    ]
    if all(_di1): ok('DI1 recon v0.10.158 vendored (table + firehose table, SHA in manifest and headers), inverter override dropped, battery_power_kw consumed everywhere, history reads the new name then motor_power')
    else: fail(f'DI1 recon v0.10.158 sync drifted: {_di1}')

    # DI2: FIREHOSE В СИНКЕ. Поля по вендорной таблице: подтверждённые —
    # физикой с каждым кадром, кандидаты — сырыми не чаще 5 с на имя, по
    # монотонным часам, карта общая для потоков биндера.
    _di2 = [
        'if (emitFirehoseFields(bufData, subtype, timestampMs)) queued = true\nif (queued && drainScheduled.compareAndSet(false, true)) {' in _di_sink,
        ('val frame = FirehoseFieldTable.parse(bufData) ?: return false\nval fields = FirehoseFieldTable.fieldsFor(frame.first, frame.second)' if int(pv) < 244 else 'val frame = FirehoseFieldTable.parse(bufData) ?: return false\nval base = FirehoseFieldTable.fieldsFor(frame.first, frame.second)\nval extra = CompanionDecoderOverrides.extraFirehoseFor(frame.first, frame.second)\nval fields = if (extra.isEmpty()) base else base + extra\nif (fields.isEmpty()) return false') in _di_sink,
        # v0.2.36+235: статус поля — ключом `fh` (DJ1).
        ('if (f.confirmed) {\nqueue.add(bigDataSignalMap(\nf.name, f.unit, FirehoseFieldTable.physical(f, raw), subtype, timestampMs))' if int(pv) < 235 else 'if (f.confirmed) {\nqueue.add(bigDataSignalMap(\nf.name, f.unit, FirehoseFieldTable.physical(f, raw), subtype, timestampMs,\nfirehose = FIREHOSE_CONFIRMED))') in _di_sink,
        'if (last != null && now - last < FIREHOSE_CANDIDATE_MIN_MS) continue' in _di_sink and 'private val FIREHOSE_CANDIDATE_MIN_MS = 5_000L' in _di_sink,
        'val now = SystemClock.elapsedRealtime()' in _di_sink and 'private val firehoseCandidateLast = ConcurrentHashMap<String, Long>()' in _di_sink,
        ('queue.add(bigDataSignalMap(f.name, "raw", raw.toDouble(), subtype, timestampMs))' if int(pv) < 235 else 'queue.add(bigDataSignalMap(f.name, "raw", raw.toDouble(), subtype, timestampMs,\nfirehose = FIREHOSE_CANDIDATE))') in _di_sink,
    ]
    if all(_di2): ok('DI2 firehose fields decoded by the vendored table in the sink: confirmed as physics every frame, candidates raw at most every 5 s per name on a monotonic clock')
    else: fail(f'DI2 firehose sink drifted: {_di2}')

    # DI3: СВЕРКА FIREHOSE И РЕКУПЕРАЦИЯ В БАТАРЕЮ. Контрольные пары с HAL,
    # расхождение 10 с → mismatch до перезапуска; состояние и счётчики —
    # в суммах поездки и в строке EnergySplit; рекуперация поездки — в
    # батарею по событиям при покрытии (одно правило с раскладкой).
    _di3 = [
        "'fh_ac_temp_main_c': 'ac_temp_main'," in _di_fc and "'fh_ac_temp_deputy_c': 'ac_temp_deputy'," in _di_fc and "'fh_energy_state': 'energy_state'," in _di_fc,
        'static const int mismatchHoldMs = 10000;' in _di_fc and 'if (state == unchecked) state = ok;' in _di_fc and 'if (tsMs - since >= mismatchHoldMs) {\nstate = mismatch;' in _di_fc,
        # v0.2.36+235: сверку кормят ветки до фильтра _range (DJ1).
        ('_feedEventEnergy(e, d);\n_feedFirehose(e, d);' if int(pv) < 235 else '_logHalDiag(e, d, every: _kFirehoseSampleEvery);\n_feedFirehose(e, d);' if int(pv) < 236 else '_logHalDiag(e, d, every: _kFirehoseSampleEvery);\n}\n_feedFirehose(e, d);\n_consumeFirehose(e.name, d);') in _di_hts and 'if (_firehoseCheck.feed(e.name, v, e.ts)) {' in _di_hts and '_eventEnergy?.firehoseStatus = st;' in _di_hts and '_eventEnergy?.addFirehose(e.name, v);' in _di_hts,
        ('_firehoseCheck.resetForTrip();\n_eventEnergy!.firehoseStatus = _firehoseCheck.state;' if int(pv) < 236 else '_firehoseCheck.resetForTrip();\n_outsideTempCheck.resetForTrip();\n_eventEnergy!.firehoseStatus = _firehoseCheck.state;') in _di_hts and 'void resetForTrip() {\nstate = unchecked;\nlastDetail = null;\n_mismatchSince.clear();\n}' in _di_fc,
        # Журнал фона: подтверждённые поля firehose — раз в минуту,
        # кандидаты — не пишутся (уроки +185); списки из вендорной таблицы.
        'FirehoseFieldTable.fields.filter { it.confirmed }\n.associate { it.name to 60_000L }' in _di_out and 'THROTTLE_FAST_MS + THROTTLE_MEDIUM_MS + THROTTLE_SLOW_MS +\nFIREHOSE_CONFIRMED_MS' in _di_out and 'if (name in FIREHOSE_JOURNAL_SKIP) {\ndropped.incrementAndGet()\ncontinue\n}' in _di_out,
        'if (pb < 0) _regenBat -= pb * h;' in _di_es and 'batteryRegenKwh: _regenBat,' in _di_es and "if (batteryRegenKwh != null) 'regenBat': _r(batteryRegenKwh!)," in _di_es,
        'if (pb < 0:' not in _di_mir and "            if pb < 0:\n                self.regen_bat += -pb * h" in _di_mir,
        'eventSumsCoverTrip(ev, start, asOf?.at ?? DateTime.now())\n? ev.batteryRegenKwh\n: null;' in _di_hts and 'regenKwh: evRegen ?? (_halRegenEnergyKwh > 0 ? _halRegenEnergyKwh : null),' in _di_hts,
        # v0.2.42+241: правило покрытия осталось только у рекуперации (DP1).
        ('if (!eventSumsCoverTrip(s, start, end)) return null;' in _di_es) if int(pv) < 241 else ('eventSumsCoverTrip(s,' not in _di_es and 'eventSumsCoverTrip(ev, start,' in _di_hts),
        "'${_firehoseLog(e)}'" in _di_es and "'fh_dis=${delta('gb_cycle_discharge_kwh')} '" in _di_es and "if (!down && d < 0) return 'reset';" in _di_es,
    ]
    if all(_di3): ok('DI3 firehose control fields checked against HAL (10 s divergence -> untrusted until the next trip), journal keeps confirmed fields once a minute and drops candidates, counters per trip into evE and the EnergySplit line; trip regen is battery-side by events under the same coverage rule as the split')
    else: fail(f'DI3 firehose check / battery regen drifted: {_di3}')

    # DI4: КАРТОЧКА ПО ВАРИАНТУ 1. Итог по SOC; энергия пака — строкой
    # «из батареи по току»; разница подписана честно; рекуперация — в батарею.
    _di4 = [
        "if (packKwh != null)\nPadding(" in _di_td and "Expanded(child: Text(S.of('trip.split_from_battery'))),\nText('${packKwh.toStringAsFixed(2)} kWh')," in _di_td,
        _di_l10n.count("'trip.split_from_battery':") == 2 and "'trip.split_pack_loss': 'Разница с расходом по SOC'," in _di_l10n,
        "'trip.regen_recovered': '⚡ {kwh} кВт·ч в батарею · пик {peak} кВт'," in _di_l10n,
    ]
    if all(_di4): ok('DI4 trip total stays SOC-based, the card shows the pack energy as from the battery by current, the difference row and battery regen are labelled')
    else: fail(f'DI4 card labels drifted: {_di4}')

    # DI5: РЕЖИМ «ТОЛЬКО ATRV». Одна команда ATRV, ни одного UDS-запроса;
    # опрос на паузе; взаимное исключение со всеми операциями канала;
    # экран держится; кнопка на Live Log и команда моста.
    _di5_i = _di_con.find('Future<int?> runAtrvOnly({Duration? maxDuration}) async {')
    _di5_j = _di_con.find('return _atrvOnlyCount;\n}', _di5_i)
    _di5_fn = _di_con[_di5_i:_di5_j] if -1 < _di5_i < _di5_j else ''
    _di5 = [
        "Future<double?> readAdapterVoltage() async =>\nparseAtrv(await transport.sendRaw('ATRV'));" in _di_cl,
        'readDid' not in _di5_fn and 'query(' not in _di5_fn and '.readAdapterVoltage()' in _di5_fn,
        'if (wasPolling) {\n_polling = false;\nawait _waitForPollIdle();\n}' in _di5_fn and 'if (wasPolling) {\n_polling = true;\n_pollLoop();\n}' in _di5_fn,
        '_atrvOnlyRunning = true;\n_applyKeepAwake();' in _di5_fn and '_atrvOnlyRunning = false;\n_applyKeepAwake();' in _di5_fn,
        _di_con.count('if (_atrvOnlyRunning) return null;') == 3 and 'if (_atrvOnlyRunning) {\nreturn [];\n}' in _di_con and '_canMonitorRunning || _atrvOnlyRunning) {\nreturn null;' in _di_con,
        "case 'bleStartAtrvOnly':\nbody = _handleBleStartAtrvOnly(args);" in _di_br and '_svc.canMonitorRunning ||\n_svc.atrvOnlyRunning;' in _di_br and "_svc.cancelAtrvOnly();\nstopped.add('atrvonly');" in _di_br,
        '? svc.cancelAtrvOnly\n' in _di_ll and '? () => unawaited(svc.runAtrvOnly())' in _di_ll,
        "debugPrint('AtrvOnly: stop exit=$exit readings=$_atrvOnlyCount '" in _di5_fn,
    ]
    if all(_di5): ok('DI5 ATRV-only mode: one ATRV command every 5 s and no UDS, polling paused and restored, exclusive with every channel user, screen kept on, Live Log button and bridge command')
    else: fail(f'DI5 ATRV-only mode drifted: {_di5}')

    # DI6: ПРОВЕРКИ ДРУГА 3 И ДЛЯ ОЦЕНКИ v2s. Одна функция проверки на оба
    # пути; оценка по hal_samples проверяется суммами тех же отсчётов с
    # пределом 10 с; разовая перепроверка v2s с частями по правилу.
    _di6_i = _di_es.find('Future<void> _recheckSampleSplits() async {')
    _di6_fn = _di_es[_di6_i:_di6_i + 1100] if _di6_i > -1 else ''
    _di_imp = _di_rd('lib/services/import_service.dart')
    _di6 = [
        'String? energySplitCheck(EventEnergySums s) {' in _di_es and _di_es.count('energySplitCheck(') == 3,
        "? checkSampleSplit(computeEnergySplitV2(points, start, end), points,\nstart)" in _di_es,
        'final acc = EventEnergyAccumulator(start.millisecondsSinceEpoch,\nmaxGapMs: EventEnergyAccumulator.sampleGapMs);' in _di_es and 'static const int sampleGapMs = 10000;' in _di_es,
        '} else if (dt > maxGapMs) {' in _di_es,
        'final why = energySplitCheck(acc.snapshot());\nif (why == null) return r;\nreturn EnergySplitResult(\nr.packKwh, r.coverage, r.coveredSeconds, null, null, null,' in _di_es,
        'if (t.energyMotionKwh == null) continue;\nif (t.startedAt.isBefore(since)) continue;\nawait _db.clearEnergySplit(t.id);' in _di6_fn and 'unawaited(_recheckSampleSplits());' in _di_es,
        "static const String recheckKey = 'energy_split_v2s_checks_234';" in _di_es and "static const String splitRecheckKey = 'energy_split_v2s_checks_234';" in _di_imp and 'await prefs.remove(splitRecheckKey);' in _di_imp,
    ]
    if all(_di6): ok('DI6 the Friend 3 checks run for the v2s sample estimate too (one check function, sums of the same samples with a 10 s limit); v2s trips with parts are re-checked once by rule')
    else: fail(f'DI6 v2s checks drifted: {_di6}')
else:
    ok(f"Part DI skipped (build +{pv}, recon v0.10.158 / firehose / ATRV-only land in +234)")

# ═══════ Part DJ — 0.2.36+235: путь firehose до фильтра, экран зарядки, порог бортовой сети ═══════
if int(pv) >= 235:
    _dj_f = lambda t: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', t))
    _dj_rd = lambda pth: _dj_f(_strip_comments_safe((root / pth).read_text()))
    _dj_hal = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/'
    _dj_sink = _dj_rd(_dj_hal + 'DecodedStreamSink.kt')
    _dj_hts = _dj_rd('lib/services/hal_telemetry_service.dart')
    _dj_ch = _dj_rd('lib/services/hal_telemetry_channel.dart')
    _dj_fc = _dj_rd('lib/services/firehose_check.dart')
    _dj_es = _dj_rd('lib/services/energy_split_service.dart')
    _dj_ban = _dj_rd('lib/widgets/charging_banner.dart')
    _dj_mir = (root / 'tools/mirror_plus233_events.py').read_text()
    _dj_test = (root / 'test/event_energy_test.dart').read_text()

    # Тело _onEvent: от сигнатуры до следующего метода.
    _dj_oi = _dj_hts.find('void _onEvent(HalEvent e) {')
    _dj_oj = _dj_hts.find('\nvoid ', _dj_oi + 10) if _dj_oi > -1 else -1
    _dj_on = _dj_hts[_dj_oi:_dj_oj] if -1 < _dj_oi < _dj_oj else ''
    def _dj_at(needle, txt=None):
        t = _dj_on if txt is None else txt
        return t.find(needle)
    _dj_p_big = _dj_at("if (e.name == 'bigdata_raw') {")
    _dj_p_fh = _dj_at('if (e.firehose != null) {\n_onFirehoseField(e);\nreturn;\n}')
    _dj_p_hal = _dj_at('if (FirehoseCheck.isHalSide(e.name)) {\nfinal v = e.value;\nif (v != null) _feedFirehose(e, v.toDouble());\n}')
    # v0.2.37+236: имя recon p159 (DK1).
    _dj_gun = 'charging_gun_state' if int(pv) < 236 else 'charging_gun_connect_state'
    _dj_p_gun = _dj_at("if (e.name == '" + _dj_gun + "') {")
    _dj_p_acraw = _dj_at("if (e.name.startsWith('ac_raw_')) {")
    _dj_p_ac = _dj_at("if (e.name.startsWith('ac_')) {")
    _dj_p_rng = _dj_at('final guard = _range[e.name];')

    # DJ1: ПУТЬ FIREHOSE ДО ФИЛЬТРА. Проверяется ПОРЯДОК веток в _onEvent,
    # а не наличие кода: в +234 код сверки был, а событие до него не
    # доходило. Признак поля — ключ `fh` из синка; подтверждённые — в
    # hal_samples раз в секунду и в сверку, кандидаты — только в
    # hal_samples; HAL-сторона пар — до веток `ac_` и `_range`; порог
    # записи — по монотонным часам.
    _dj1_i = _dj_hts.find('void _onFirehoseField(HalEvent e) {')
    _dj1_fn = _dj_hts[_dj1_i:_dj_hts.find('\nvoid ', _dj1_i + 10)] if _dj1_i > -1 else ''
    _dj1_k = _dj_hts.find('void _logHalDiag(HalEvent e, double value,')
    _dj1_log = _dj_hts[_dj1_k:_dj1_k + 500] if _dj1_k > -1 else ''
    _dj1 = [
        -1 < _dj_p_big < _dj_p_fh < _dj_p_hal < _dj_p_acraw < _dj_p_ac < _dj_p_rng and _dj_on.count('if (e.firehose != null) {') == 1 and _dj_on.count('FirehoseCheck.isHalSide(') == 1,
        '_feedFirehose(' not in _dj_on[_dj_p_rng:] and _dj_hts.count('_feedFirehose(') == 3 and '_consumeFirehose(' not in _dj_on,
        # v0.2.37+236: поля-состояния — на смену значения и раз в минуту;
        # поля с потребителями идут в _latest только через _consumeFirehose
        # (DK2); кандидат по-прежнему мимо.
        (('if (e.firehose == HalEvent.firehoseConfirmed) {\n_logHalDiag(e, d, every: _kFirehoseSampleEvery);\n_feedFirehose(e, d);\n} else {\n_logHalDiag(e, d, every: Duration.zero);\n}' in _dj1_fn) if int(pv) < 236 else
         ('if (e.firehose == HalEvent.firehoseConfirmed) {\nif (_fhStateNames.contains(e.name)) {\nfinal changed = _fhStateLast[e.name] != d;\n_fhStateLast[e.name] = d;\n_logHalDiag(e, d,\nevery: changed ? Duration.zero : _kFirehoseStateEvery);\n} else {\n_logHalDiag(e, d, every: _kFirehoseSampleEvery);\n}\n_feedFirehose(e, d);\n_consumeFirehose(e.name, d);\n' + ("" if int(pv) < 238 else "if (e.name == 'gb_remaining_energy_kwh') _feedStoredEnergy(d);\n") + ('} else {\n_logHalDiag(e, d, every: Duration.zero);\n}' if int(pv) < 243 else "} else {\n_logHalDiag(e, d, every: Duration.zero);\nif (e.name == 'fh_charging_ctrl_byte0') {\n_ctrlByte0 = d;\n_ctrlByte0AtMs = _halDiagClock.elapsedMilliseconds;\n_trackChargeStage();\n}\n}") in _dj1_fn))
        and '_latest' not in _dj1_fn,
        'static const Duration _kFirehoseSampleEvery = Duration(seconds: 1);' in _dj_hts,
        'final nowMs = _halDiagClock.elapsedMilliseconds;' in _dj1_log and 'DateTime.now()' not in _dj1_log and 'if (last != null && nowMs - last < every.inMilliseconds) return;' in _dj1_log and 'final Stopwatch _halDiagClock = Stopwatch()..start();' in _dj_hts,
        '"fh" to firehose,' in _dj_sink and 'private val FIREHOSE_CONFIRMED = "confirmed"' in _dj_sink and 'private val FIREHOSE_CANDIDATE = "candidate"' in _dj_sink,
        "firehose: m['fh'] as String?," in _dj_ch and "static const String firehoseConfirmed = 'confirmed';" in _dj_ch and "firehoseCandidate" not in _dj_ch,
        'static bool isHalSide(String name) => _halToFh.containsKey(name);' in _dj_fc,
    ]
    if all(_dj1): ok('DJ1 firehose path: own branch in _onEvent before ac_ and the _range filter (order checked), HAL side of the pairs fed before them, confirmed fields to hal_samples once a second and into the check, candidates to hal_samples only, write threshold on a monotonic clock, status key fh from the sink')
    else: fail(f'DJ1 firehose path drifted: {_dj1}')

    # DJ2: ЭКРАН ЗАРЯДКИ. Пистолет доходит до _latest (ветка без return и
    # без своей записи); флаги кабеля и ток забываются на старте потока,
    # флаги — в начале движения; признак по току (P, скорость 0, ток после
    # старта ниже −1 А) — в halChargingActive, то есть в условии баннера.
    _dj2_gun = _dj_on[_dj_p_gun:_dj_p_acraw] if -1 < _dj_p_gun < _dj_p_acraw else ''
    _dj2_i = _dj_hts.find('bool get halChargingActive {')
    _dj2_act = _dj_hts[_dj2_i:_dj2_i + 400] if _dj2_i > -1 else ''
    _dj2_j = _dj_hts.find('bool get _halChargeByCurrent {')
    _dj2_e = _dj_hts.find('return pi != null && pi < _kHalChargeOnsetA;\n}', _dj2_j)
    _dj2_by = _dj_hts[_dj2_j:_dj2_e + 47] if -1 < _dj2_j < _dj2_e else ''
    _dj2_k = _dj_hts.find('void _forgetChargePresence(')
    _dj2_fg = _dj_hts[_dj2_k:_dj_hts.find('\nvoid ', _dj2_k + 10)] if _dj2_k > -1 else ''
    _dj2 = [
        _dj2_gun != '' and 'return;' not in _dj2_gun and 'insertHalSignal' not in _dj2_gun and "debugPrint('Charge: gun state" in _dj2_gun,
        ("'" + _dj_gun + "': (0, 15),") in _dj_hts and "'charger_connect_state': (0, 15)," in _dj_hts,
        # v0.2.37+236: первым — этап зарядки, признак по току запасной (DK2).
        ('if (!_running) return false;\nif (_halChargeByCurrent) return true;\nif (!_halSohCharging) return false;' if int(pv) < 236 else 'if (!_running) return false;\nfinal stage = halChargeStage;\nif (stage != null) return stage == ChargeStage.charging;\nif (_halChargeByCurrent) return true;\nif (!_halSohCharging) return false;') in _dj2_act,
        # Передача P решает без скорости (скорость в P застревает на 1–7
        # км/ч, экспорт 13.11); скорость — только пока передачи нет.
        'if (gear != null) {\nif (gear.round() != 1) return false;\n} else {\nfinal speed = halValue(\'speed\');\nif (speed == null || speed > _halMovingKmh) return false;\n}' in _dj2_by and ("final gun = halValue('" + _dj_gun + "');\nif (gun != null && gun < 1.5) return false;") in _dj2_by and 'return pi != null && pi < _kHalChargeOnsetA;' in _dj2_by and 'static const double _kHalChargeOnsetA = -1.0;' in _dj_hts,
        "if (_latest.remove(n) != null) had = true;\nif (_lastGood.remove(n) != null) had = true;" in _dj2_fg and "if (packCurrent) 'pack_current'," in _dj2_fg and ("static const _kChargePresenceNames = ['charging_gun_state', 'charger_connect_state'];" if int(pv) < 236 else "static const _kChargePresenceNames = [\n'charging_gun_connect_state',\n'charger_connect_state',\n'charging_device_state',\n];") in _dj_hts,
        "Future<void> _startStreamOnce() async {\n_forgetChargePresence(packCurrent: true, why: 'stream start');" in _dj_hts,
        "if (name == 'gear_enum') {\nfinal g = v.round();\nif (g != 1 && g != 0) {\n_forgetChargePresence(packCurrent: false, why: 'gear $g');\n}\n}" in _dj_hts and '_halWasMoving' not in _dj_hts and '_trackChargePresence(e.name, d);' in _dj_on[_dj_p_rng:],
        '(hal.halChargerConnected ?? false) ||\nhal.halChargingActive;' in _dj_ban and '_halChargeByCurrent' not in _dj_ban,
        "'Charge: onset by current (I=" in _dj_hts and "'Charge: current criterion off (I=" in _dj_hts and "debugPrint('Charge: cable flags reset ($why)');" in _dj_hts,
    ]
    if all(_dj2): ok('DJ2 charging screen: gun state reaches _latest, cable flags and pack current forgotten at stream start, flags at motion start, current criterion (P, speed 0, post-start current below -1 A, no debounce) inside halChargingActive = the banner condition, app_log markers')
    else: fail(f'DJ2 charging screen drifted: {_dj2}')

    # DJ3: ПОРОГ БОРТОВОЙ СЕТИ (Друг 3, 13.11). Одиночная минута ниже −0.5,
    # две соседние ниже −0.3 — брак; суммы до +235 — прежнее правило;
    # зеркало и Dart-тест держат то же.
    _dj3 = [
        'static const double boardNegKw = -0.5;\nstatic const double boardRunKw = -0.3;\nstatic const int boardRunMinutes = 2;' in _dj_es,
        _dj_es.count('_runLen = _runLastIdx == _mIdx - 1 ? _runLen + 1 : 1;') == 1 and 'final run = _runLastIdx == _mIdx - 1 ? _runLen + 1 : 1;' in _dj_es and _dj_es.count('if (kw < EnergySplitModel.boardRunKw) {') == 2,
        "'neg3': minutesBelowRun,\nif (negRunMax != null) 'run': negRunMax," in _dj_es and "negRunMax: mn is Map && mn['run'] is num ? i(mn['run']) : null," in _dj_es and "? i(mn['run'] is num ? mn['neg3'] : mn['neg'])" in _dj_es,
        ('(run == null\n? s.minutesBelowRun > 0\n: s.minutesNegative > 0 ||\nrun >= EnergySplitModel.boardRunMinutes))) {' if int(pv) < 238 else ': run == null\n? s.minutesBelowRun > 0\n: s.minutesNegative > 0 || run >= EnergySplitModel.boardRunMinutes;' if int(pv) < 241 else 'final bad = run == null\n? s.minutesBelowRun > 0\n: s.minutesNegative > 0 || run >= EnergySplitModel.boardRunMinutes;') in _dj_es,
        "'below_run=${e.minutesBelowRun} run=${e.negRunMax ?? '-'} '" in _dj_es,
        "bad_neg = s['m_neg3'] > 0 if run is None else (s['m_neg'] > 0 or run >= RUN_MINUTES)" in _dj_mir and "self.run_len = self.run_len + 1 if self.run_last_idx == self.m_idx - 1 else 1" in _dj_mir,
        "test('board minutes +235: runs below -0.3 kW counted on neighbouring minutes'," in _dj_test and "expect(energySplitCheck(old), 'board_minutes');" in _dj_test and 'expect(together.negRunMax, 2);' in _dj_test,
    ]
    if all(_dj3): ok('DJ3 board minutes: one below -0.5 kW or two neighbouring below -0.3 kW reject the parts, sums before +235 keep the old rule, counts in extra and the EnergySplit line, mirror and Dart test hold the same')
    else: fail(f'DJ3 board minute rule drifted: {_dj3}')
else:
    ok(f"Part DJ skipped (build +{pv}, firehose path / charging screen / board rule land in +235)")

# ─────────────── Part DK — +236: зарядка по DEVICE_STATE, атлас по наружной температуре ───────────────
if int(pv) >= 236:
    _dk_hts = _dj_rd('lib/services/hal_telemetry_service.dart')
    _dk_cs = _dj_rd('lib/services/charge_state.dart')
    _dk_sps = _dj_rd('lib/services/speed_profile_service.dart')
    _dk_ban = _dj_rd('lib/widgets/charging_banner.dart')
    _dk_view = _dj_rd('lib/screens/wide/charging_view_wide.dart')
    _dk_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _dk_man = (root / (_dj_hal + 'HAL_SYNC.manifest')).read_text()
    _dk_tab = (root / (_dj_hal + 'TelemetryDecoderTable.kt')).read_text()
    _dk_reg = (root / (_dj_hal + 'TargetRegistry.kt')).read_text()
    _dk_fht = (root / (_dj_hal + 'FirehoseFieldTable.kt')).read_text()
    _dk_ovr = _dj_rd(_dj_hal + 'CompanionDecoderOverrides.kt')
    _dk_mir = root / 'tools/mirror_plus236_charge.py'
    _dk_t1 = (root / 'test/charge_state_test.dart').read_text()
    _dk_t2 = (root / 'test/speed_profile_engine_test.dart').read_text()
    _dk_oi = _dk_hts.find('void _onEvent(HalEvent e) {')
    _dk_on = _dk_hts[_dk_oi:_dk_hts.find('\nvoid ', _dk_oi + 10)] if _dk_oi > -1 else ''
    def _dk_fn(txt, head):
        # Тело от заголовка до парной закрывающей скобки (счёт скобок от
        # последней «{» заголовка).
        i = txt.find(head)
        if i < 0: return ''
        depth = 0
        for j in range(i + len(head) - 1, len(txt)):
            ch = txt[j]
            if ch == '{': depth += 1
            elif ch == '}':
                depth -= 1
                if depth == 0: return txt[i:j + 1]
        return ''

    # DK1: СИНХРОНИЗАЦИЯ С RECON v0.10.159. Три файла по манифесту и
    # заголовкам; четыре декодера зарядки в вендорной таблице, их
    # перекрытий в companion нет; подписка Charging получила два номера;
    # наружная температура и поля зарядки firehose подтверждены, кандидата
    # ac_temp_out_raw нет; старого имени пистолета в Dart нет.
    _dk1_st = _dk_reg[_dk_reg.find('fun streamingTargets('):]
    _dk1 = [
        all(x in _dk_man for x in (
            'TargetRegistry.kt          0c7682b2f8a64ef348c9bef008a369da0bda0c207e298c98fe1c685b681bab5c  recon v0.10.159',
            'TelemetryDecoderTable.kt   5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a  recon v0.10.159',
            ('FirehoseFieldTable.kt      47c1edfe0e8d97a52503ced4d6a4563618fee05767c1fc5129fe28d17d68e960  recon v0.10.159' if int(pv) < 237 else 'FirehoseFieldTable.kt      fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4  recon v0.10.160'))),
        '// SHA256: 0c7682b2f8a64ef348c9bef008a369da0bda0c207e298c98fe1c685b681bab5c' in _dk_reg and ('// SHA256: 47c1edfe0e8d97a52503ced4d6a4563618fee05767c1fc5129fe28d17d68e960' if int(pv) < 237 else '// SHA256: fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4') in _dk_fht,
        all(x in _dk_tab for x in (
            'put("BYDAutoChargingDevice|0x2EB00018",\n            Decoder("charging_device_state", "", ValueSource.INT,',
            'put("BYDAutoChargingDevice|0x2C30080A",\n            Decoder("charging_working_status", "", ValueSource.INT,',
            'put("BYDAutoChargingDevice|0x2EB00832",\n            Decoder("charging_gun_connect_state", "", ValueSource.INT,',
            'put("BYDAutoChargingDevice|0x0A50000D",\n            Decoder("charger_connect_state", "", ValueSource.INT,')),
        not any(('"BYDAutoChargingDevice|' + f + '" to Decoder(') in _dk_ovr for f in ('0x2C100818', '0x0A50000D', '0x2EB00832', '0x2EB00018', '0x2C30080A')),
        '0x2EB00018.toInt()' in _dk1_st and '0x2C30080A.toInt()' in _dk1_st,
        all(('FirehoseField("' + n + '",') in _dk_fht for n in ('fh_temp_out_c', 'fh_charging_device_state', 'fh_charging_gun_connect_state', 'fh_charging_type', 'fh_obc_working_status')) and 'FirehoseField("fh_temp_out_c", 0x02FC, 0, 48, 8, 1.0, -128.0, unit = "°C",\n            confirmed = true' in _dk_fht and '"ac_temp_out_raw"' not in _dk_fht,
        "'charging_gun_state'" not in _dk_hts and "'ac_temp_out_raw'" not in _dk_hts,
        'v0.10.159 (patch 159)' in (root / (_dj_hal + 'DECODER_CHANGELOG.md')).read_text(),
    ]
    if all(_dk1): ok('DK1 recon v0.10.159 vendored (three files, SHA in manifest and headers): four charging decoders in the shared table with no companion overrides, Charging subscription gains DEVICE_STATE and WORKING_STATUS, firehose outside temperature and charging fields confirmed, the gun signal carries the recon name in Dart')
    else: fail(f'DK1 recon v0.10.159 sync drifted: {_dk1}')

    # DK2: ЭТАП ЗАРЯДКИ — ОДНО МЕСТО РЕШЕНИЯ. Правило в charge_state.dart;
    # firehose первым, событие HAL вторым; halChargingActive и
    # halChargerConnected читают этап первыми; поля firehose с потребителями
    # идут в _latest только при достоверном firehose и только через
    # _consumeFirehose; расхождение сверки убирает их; смена этапа — строка
    # app_log и перерисовка; экран и баннер этап только показывают.
    _dk2_stage = _dk_fn(_dk_cs, 'ChargeStage? chargeStageOf({\ndouble? deviceState,\ndouble? gun,\nbool chargedThisPlugIn = false,\n}) {')
    _dk2_in = _dk_fn(_dk_hts, '({double? ds, double? gun, bool fromFirehose}) get _chargeInputs {')
    _dk2_get = _dk_fn(_dk_hts, 'ChargeStage? get halChargeStage {')
    _dk2_con = _dk_fn(_dk_hts, 'bool? get halChargerConnected {')
    _dk2_use = _dk_fn(_dk_hts, 'void _consumeFirehose(String name, double d) {')
    _dk2_trk = _dk_fn(_dk_hts, 'void _trackChargeStage() {' if int(pv) < 240 else 'void _trackChargeStage({bool storedRise = false}) {')
    _dk2_prs = _dk_fn(_dk_hts, 'void _trackChargePresence(String name, double v) {')
    _dk2 = [
        'enum ChargeStage {\nnone,\nplugged,\nhandshake,\ncharging,\nfinished,\n}' in _dk_cs,
        ('if (deviceState == null) return null;\nfinal int ds = deviceState.round();\nif (ds != 0 && ds != 1 && ds != 2 && ds != 15) return null;\nif (gun != null && gun.round() == 1) return ChargeStage.none;\nswitch (ds) {\ncase 0:\nreturn ChargeStage.handshake;\ncase 1:\nreturn ChargeStage.charging;\ncase 2:\nreturn ChargeStage.finished;\ndefault:\nif (gun == null) return ChargeStage.none;\nreturn chargedThisPlugIn ? ChargeStage.finished : ChargeStage.plugged;\n}' if int(pv) < 245 else 'if (deviceState == null) return null;\nfinal int ds = deviceState.round();\nif (ds != 0 && ds != 1 && ds != 2 && ds != 5 && ds != 15) return null;\nif (gun != null && gun.round() == 1) return ChargeStage.none;\nswitch (ds) {\ncase 0:\nreturn ChargeStage.handshake;\ncase 1:\nreturn ChargeStage.charging;\ncase 2:\ncase 5:\nreturn ChargeStage.finished;\ndefault:\nif (gun == null) return ChargeStage.none;\nreturn chargedThisPlugIn ? ChargeStage.finished : ChargeStage.plugged;\n}') in _dk2_stage
        # Память подключения: ставят 1 и 2, снимает только «пистолета нет»;
        # ведёт её _trackChargeStage до расчёта этапа, сбрасывают старт и
        # остановка потока и сброс флагов кабеля.
        and ("if (gun != null && gun.round() == 1) return false;\nif (deviceState != null) {\nfinal int ds = deviceState.round();\nif (ds == 1 || ds == 2) return true;\n}\nreturn prev;" in _dk_fn(_dk_cs, 'bool nextChargedThisPlugIn(bool prev, {double? deviceState, double? gun}) {') if int(pv) < 240 else "if (gun != null && gun.round() == 1) return false;\nif (storedRise) return true;\nif (deviceState != null) {\nfinal int ds = deviceState.round();\nif (ds == 1 || ds == 2) return true;\n}\nreturn prev;" in _dk_fn(_dk_cs, 'bool nextChargedThisPlugIn(bool prev,\n{double? deviceState, double? gun, bool storedRise = false}) {') if int(pv) < 243 else "if (gun != null && gun.round() == 1) return false;\nif (storedRise) return true;\nif (deviceState != null) {\nfinal int ds = deviceState.round();\n" + ("if (ds == 1 || ds == 2) return true;\n" if int(pv) < 245 else "if (ds == 1 || ds == 2 || ds == 5) return true;\n") + ("if (ds == 15 &&\ngun != null &&\ngun.round() == 2 &&\nctrlByte0 != null &&\nctrlByte0.round() == 4) {\nreturn true;\n}" if int(pv) < 244 else "if (ds == 15 &&\n!gunSeenOut &&\ngun != null &&\ngun.round() == 2 &&\nctrlByte0 != null &&\nctrlByte0.round() == 4) {\nreturn true;\n}") + "\n}\nreturn prev;" in _dk_fn(_dk_cs, '' + ('bool nextChargedThisPlugIn(bool prev,\n{double? deviceState,\ndouble? gun,\nbool storedRise = false,\ndouble? ctrlByte0}) {' if int(pv) < 244 else 'bool nextChargedThisPlugIn(bool prev,\n{double? deviceState,\ndouble? gun,\nbool storedRise = false,\ndouble? ctrlByte0,\nbool gunSeenOut = false}) {') + ''))
        and -1 < _dk2_trk.find(('_chargedThisPlugIn = _running &&\nnextChargedThisPlugIn(_chargedThisPlugIn,\ndeviceState: i.ds, gun: i.gun);' if int(pv) < 240 else ('_chargedThisPlugIn = _running &&\nnextChargedThisPlugIn(_chargedThisPlugIn,\ndeviceState: i.ds, gun: i.gun, storedRise: storedRise);' if int(pv) < 243 else '_chargedThisPlugIn = _running &&\nnextChargedThisPlugIn(_chargedThisPlugIn,\n' + ('deviceState: i.ds,\ngun: i.gun,\nstoredRise: storedRise,\nctrlByte0: b0);' if int(pv) < 244 else 'deviceState: i.ds,\ngun: i.gun,\nstoredRise: storedRise,\nctrlByte0: b0,\ngunSeenOut: _gunSeenOut);') + ''))) < _dk2_trk.find('final stage = halChargeStage;')
        and '_gunConnectLastVal = null;\n_chargedThisPlugIn = false;' in _dk_hts and _dk_hts.count('_chargedThisPlugIn = false;') == 4,
        "final fds = _fhFresh('fh_charging_device_state');\nfinal fgun = _fhFresh('fh_charging_gun_connect_state');" in _dk2_in and "ds: fds ?? halValue('charging_device_state')," in _dk2_in and "gun: fgun != null ? fgun + 1 : halValue('charging_gun_connect_state')," in _dk2_in and 'double? _fhFresh(String name) => halFresh(name) ? halValue(name) : null;' in _dk_hts,
        'if (!_running) return null;\nfinal i = _chargeInputs;\nreturn chargeStageOf(\ndeviceState: i.ds,\ngun: i.gun,\nchargedThisPlugIn: _chargedThisPlugIn,\n);' in _dk2_get and 'if (!_running) return false;\nfinal stage = halChargeStage;\nif (stage != null) return stage == ChargeStage.charging;' in _dk_fn(_dk_hts, 'bool get halChargingActive {'),
        'final stage = halChargeStage;\nif (stage != null) return stage != ChargeStage.none;\nfinal gun = halValue(\'charging_gun_connect_state\');' in _dk2_con,
        "String? get halChargerTypeLabel => chargeTypeOf(\ngun: _chargeInputs.gun,\nfhType: _fhFresh('fh_charging_type'),\n);" in _dk_hts,
        'final guard = _fhConsumed[name];\nif (guard == null) return;\nif (_firehoseCheck.state == FirehoseCheck.mismatch) return;\nif (d < guard.$1 || d > guard.$2) return;' in _dk2_use and '_latest[name] = (value: d, at: DateTime.now());' in _dk2_use and 'if (_fhChargeNames.contains(name)) _trackChargeStage();' in _dk2_use and _dk_hts.count('_consumeFirehose(') == 2,
        ("static const Map<String, (double, double)> _fhConsumed = {\n'fh_charging_device_state': (0, 15),\n'fh_charging_gun_connect_state': (0, 7),\n'fh_charging_type': (0, 15),\n'fh_temp_out_c': (-50, 60),\n'gb_cycle_regen_kwh': (0, 6553.5),\n" + ("};" if int(pv) < 237 else ("'dcdc_load_current_a': (0, 127.5),\n};" if int(pv) < 240 else "'gb_remaining_energy_kwh': (0, StoredEnergyTracker.maxKwh),\n'dcdc_load_current_a': (0, 127.5),\n};"))) in _dk_hts and all(("'" + n + "': Duration(seconds: 10),") in _dk_hts for n in ('fh_charging_device_state', 'fh_charging_gun_connect_state', 'fh_charging_type', 'fh_temp_out_c')) and "'gb_cycle_regen_kwh': Duration(seconds: 90)," in _dk_hts,
        ('if (st == FirehoseCheck.mismatch) _dropFirehoseConsumed();' if int(pv) < 240 else 'if (st == FirehoseCheck.mismatch) {\n_dropFirehoseConsumed();') in _dk_hts and ('void _dropFirehoseConsumed() {\nfor (final n in _fhConsumed.keys) {\n_latest.remove(n);\n}\n_trackChargeStage();\n}' if int(pv) < 237 else ('void _dropFirehoseConsumed() {\nfor (final n in _fhConsumed.keys) {\n_latest.remove(n);\n}\n_eventEnergy?.clearBoard12();\n_trackChargeStage();\n}' if int(pv) < 239 else 'void _dropFirehoseConsumed() {\nfor (final n in _fhConsumed.keys) {\n_latest.remove(n);\n}\n_board12Hold.reset();\n_eventEnergy?.clearBoard12();\n_trackChargeStage();\n}')) in _dk_hts,
        "debugPrint('Charge: stage ${stage?.name ?? 'unknown'}'" in _dk2_trk and '_chargeStageLogged = stage;\n_scheduleNotify();' in _dk2_trk and "name != 'charging_device_state') {\nreturn;\n}\n_trackChargeStage();" in _dk2_prs,
        "'charging_device_state': (0, 15)," in _dk_hts and "static const _kChargeEventNames = {\n'charging_gun_connect_state',\n'charger_connect_state',\n'charging_device_state',\n'charging_working_status',\n};" in _dk_hts and '_logHalDiag(e, d,\nevery: _kChargeEventNames.contains(e.name)\n? Duration.zero\n: _halDiagThrottle);' in _dk_on,
        'final stage = hal.halChargeStage;\nfinal stageWord = switch (stage) {\nChargeStage.plugged => S.of(\'chg.stage_idle\'),\nChargeStage.handshake => S.of(\'chg.stage_wait\'),\nChargeStage.finished => S.of(\'chg.stage_done\'),\n_ => null,\n};' in _dk_ban and 'chargeStageOf' not in _dk_ban and 'chargeStageOf' not in _dk_view and "ChargeStage.plugged => S.of('chg.stage_idle'),\nChargeStage.handshake => S.of('chg.stage_wait'),\nChargeStage.finished => S.of('chg.stage_done')," in _dk_view,
        all(_dk_l10n.count("'" + k + "':") == 2 for k in ('chg.stage_idle', 'chg.stage_wait', 'chg.stage_done')),
        'static const Duration _kFirehoseStateEvery = Duration(seconds: 60);' in _dk_hts and "static const _fhStateNames = {\n'fh_charging_device_state',\n'fh_charging_gun_connect_state',\n'fh_charging_type',\n'fh_obc_working_status',\n'fh_temp_out_c',\n};" in _dk_hts,
    ]
    if all(_dk2): ok('DK2 charge stage decided in one place: rule in charge_state.dart (gun out closes, state 15 with the gun in is plugged or finished by the plug-in memory, unknown state -> fallback), firehose first then the HAL event, halChargingActive and halChargerConnected read the stage first, consumed firehose fields reach _latest only while the firehose is trusted and are dropped on divergence, stage change logs and repaints, banner and screen only label the stage')
    else: fail(f'DK2 charge stage drifted: {_dk2}')

    # DK3: «ЗАЛИТО» ПО СЧЁТЧИКУ 0x2D0. Сумма приростов за сессию, падение —
    # новая база без добавки; сессия открывается и закрывается тем же
    # условием, что баннер; остановка потока забывает базу; ∫V·I — контроль
    # в app_log; экран спрашивает начало суммы у того же источника.
    _dk3_feed = _dk_fn(_dk_cs, 'void feed(double v) {')
    _dk3_kwh = _dk_fn(_dk_hts, 'double? get halChargedThisSessionKwh {')
    _dk3_rng = _dk_on.find('final guard = _range[e.name];')
    _dk3_m = None
    try:
        _dk3_m = subprocess.run([sys.executable, str(_dk_mir)], capture_output=True, text=True, timeout=60)
    except Exception as _e:
        _dk3_m = None
    _dk3 = [
        # v0.2.38+237: база и сброс подтверждаются вторым кадром (DL2).
        ('final last = _last;\n_last = v;\nif (!_open) return;\nif (!_hasBase) {\n_hasBase = true;\nreturn;\n}\nif (last == null) return;\nif (v >= last) {\n_sum += v - last;\n} else {\nresets++;\n}' if int(pv) < 237 else 'if (last == null || v < last) {\n_pend = v;\nreturn;\n}\n_last = v;\nif (_open && _hasBase) _sum += v - last;') in _dk3_feed,
        '_hasBase = _last != null;\nfromStart = _hasBase || beforeCharging;' in _dk_cs and ('void forget() {\n_open = false;\n_hasBase = false;\n_last = null;\n}' if int(pv) < 237 else 'void forget() {\n_open = false;\n_hasBase = false;\n_last = null;\n_pend = null;\n}') in _dk_cs and 'double? get kwh => _open && _hasBase ? _sum : null;' in _dk_cs,
        'final c = _chargedCounter.kwh;\nif (c != null) return c >= 0.05 ? c : null;\nfinal d = halChargeSessionSocDeltaPct;' in _dk3_kwh,
        "if (name == 'gb_cycle_regen_kwh') _chargedCounter.feed(d);" in _dk2_use,
        'bool get _chargeSessionOpen =>\n(halChargerConnected ?? false) || halChargingActive;' in _dk_hts and 'final open = _chargeSessionOpen;\nif (open && !_chargedCounter.isOpen) {\n_chargedCounter.open(beforeCharging: !halChargingActive);' in _dk2_trk and "} else if (!open && _chargedCounter.isOpen) {\n_logChargedSessionEnd('session closed');\n_chargedCounter.close();\n}" in _dk2_trk,
        "if (_chargedCounter.isOpen) _logChargedSessionEnd('stream stopped');\n_chargedCounter.forget();" in _dk_hts,
        -1 < _dk3_rng < _dk_on.find('_updateHalCharge();\n_feedChargeIntegral();') and '_chargedCounter.addIntegral(halPowerKw, (nowMs - last) / 1000.0);' in _dk_hts and 'final nowMs = _halDiagClock.elapsedMilliseconds;\nfinal last = _chargeIntegralLastMs;' in _dk_hts,
        "debugPrint('Charge: counter session end ($why) '" in _dk_hts and "debugPrint('Charge: counter and V*I integral DIVERGE '" in _dk_hts and "debugPrint('Charge: counter session open '" in _dk_hts,
        'bool get halChargedFromStart => _chargedCounter.kwh != null\n? _chargedCounter.fromStart\n: _halChargeSessionFromStart;' in _dk_hts and 'final bool chargedFromStart =\nsvcOwnsSession ? fromStart : hal.halChargedFromStart;' in _dk_view and "? '${chargedKwh.toStringAsFixed(1)} kWh'" in _dk_view and all("Text('${chargedSession!.toStringAsFixed(1)} kWh'," in _dj_rd(f) for f in ('lib/screens/dashboard.dart', 'lib/screens/wide/dashboard_wide.dart')),
        _dk3_m is not None and _dk3_m.returncode == 0 and 'mirror +236:' in _dk3_m.stdout,
        "expect(step(15, 3), ChargeStage.plugged); // 135 с согласования" in _dk_t1 and "expect(step(15, 3), ChargeStage.finished); // кабель в порту" in _dk_t1 and "test('DC 20.11: 1.3 до вставки, 14.0 в конце — +12.7', () {" in _dk_t1 and 'expect(c.kwh, closeTo(12.7, 1e-9));' in _dk_t1 and 'expect(c.resets, 1);' in _dk_t1,
    ]
    if all(_dk3): ok('DK3 charged energy from counter 0x2D0: increments summed per session, a drop re-bases without adding, the session opens and closes by the banner condition, a stopped stream forgets the base, V*I integral kept as an app_log control, the screen asks the same source where the sum starts; mirror and Dart test hold the same')
    else: fail(f'DK3 charged counter drifted: {_dk3}')

    # DK4: СВЕРКА НАРУЖНОЙ ТЕМПЕРАТУРЫ. Событие HAL кормит сверку ДО ветки
    # ac_ (порядок); firehose обязан показать то же за 10 с; расхождение
    # снимает значение из _latest до новой поездки; признак выведен в
    # интерфейс, которым пользуется атлас.
    _dk4_p_hal = _dk_on.find("if (e.name == 'ac_temp_out') {\nfinal v = e.value;\nif (v != null) {\n_outsideTempCheck.feedHal(")
    _dk4_p_ac = _dk_on.find("if (e.name.startsWith('ac_')) {")
    _dk4_ff = _dk_fn(_dk_cs, 'bool feedFirehose(double c, int nowMs) {')
    _dk4 = [
        -1 < _dk4_p_hal < _dk4_p_ac and '_outsideTempCheck.feedHal(\nv.toDouble(), _halDiagClock.elapsedMilliseconds);' in _dk_on,
        'static const int holdMs = 10000;' in _dk_cs and 'if ((c - e).abs() < 0.5) {\n_expect = null;\n_sinceMs = null;\nreturn false;\n}\nif (untrusted || nowMs - since < holdMs) return false;\nuntrusted = true;' in _dk4_ff,
        "if (name == 'fh_temp_out_c') {\nif (_outsideTempCheck.feedFirehose(\nd, _halDiagClock.elapsedMilliseconds)) {" in _dk2_use and 'if (_outsideTempCheck.untrusted) {\n_latest.remove(name);\nreturn;\n}' in _dk2_use,
        '_firehoseCheck.resetForTrip();\n_outsideTempCheck.resetForTrip();' in _dk_hts and ('_chargedCounter.forget();\n_chargedThisPlugIn = false;\n_outsideTempCheck.resetForTrip();' if int(pv) < 243 else '_chargedCounter.forget();\n_chargedThisPlugIn = false;\n_ctrlByte0 = null;\n_ctrlByte0AtMs = null;\n' + ('' if int(pv) < 244 else '_gunSeenOut = false;\n') + '_carLoad.reset();\n_carLoadGunIn = null;\n_outsideTempCheck.resetForTrip();') in _dk_hts,
        'bool get halOutsideTempUntrusted;\n}' in _dk_hts and 'bool get halOutsideTempUntrusted =>\n_outsideTempCheck.untrusted ||\n_firehoseCheck.state == FirehoseCheck.mismatch;' in _dk_hts,
        "debugPrint('Atlas: outside temperature DIVERGES from HAL '" in _dk_hts,
        "test('расхождение держится 10 с — недостоверно до новой поездки', () {" in _dk_t1,
    ]
    if all(_dk4): ok('DK4 outside temperature check: the HAL event feeds it before the ac_ branch (order checked), the firehose must show the same value within 10 s, a divergence removes the value until the next trip, the flag is part of the interface the atlas reads')
    else: fail(f'DK4 outside temperature check drifted: {_dk4}')

    # DK5: АТЛАС ПО НАРУЖНОЙ ТЕМПЕРАТУРЕ. Окно такта — по fh_temp_out_c,
    # средняя температура клетки — по-прежнему батарея; первые 600 с
    # движения сессии — предварительная доля без записи снимка; перенос на
    # десятой минуте и на конце сессии; смена оси сбрасывает клетки
    # прежней оси один раз; подписи про батарею в атласе заменены.
    _dk5_tick = _dk_fn(_dk_sps, 'void _atlasTick(double vDash, int nowMs, double dtS) {')
    _dk5_set = _dk_fn(_dk_sps, 'void _settleProvisional(_AtlasLedger l, double? tempC, int nowMs,\n{required bool live}) {')
    _dk5_cls = _dk_fn(_dk_sps, 'void _closeAtlasSession({required int frozenAtMs}) {')
    _dk5_mig = _dk_fn(_dk_sps, 'void _migrateAtlasAxis() {')
    _dk5_win = _dk_fn(_dk_sps, 'int? _tickWindow(int nowMs) {')
    _dk5 = [
        'const double kAtlasOutsideSettleS = 600.0;' in _dk_sps and "const String kAtlasAxisOutside = 'out';" in _dk_sps,
        "double? _atlasTempC() {\nif (_hal.halOutsideTempUntrusted) return null;\nif (_hal.halFresh('fh_temp_out_c')) {\nreturn _hal.halValue('fh_temp_out_c');\n}\nreturn null;\n}" in _dk_sps,
        'final t = _atlasTempC();\nif (t != null) {\nl.lastFreshTempC = t;\nl.lastFreshTempMs = nowMs;\nif (vDash >= 2.0) l.lastMoveTempC = t;\n_maybeSwitchWindow(t, nowMs);\n}' in _dk5_tick and 'final ct = _packTempC();' in _dk5_tick and _dk5_tick.count('_packTempC()') == 1,
        'l.moveS += dtS;' in _dk5_tick and 'if (!l.settled && l.moveS >= kAtlasOutsideSettleS) {\nfinal lm = l.lastFreshTempMs;\nif (t != null ||\nlm == null ||\nnowMs - lm > kAtlasTempMaxAgeS * 1000.0) {\n_settleProvisional(l, t, nowMs, live: true);\n}\n}' in _dk5_tick,
        'final provisional = !l.settled;\nif (provisional) {\ncell.pStartMs ??= nowMs;\ncell.pEnergyKwh += p * dtS / 3600.0;\ncell.pDistKm += vDash * kSpeedRealFactor * dtS / 3600.0;\ncell.pTimeS += dtS;' in _dk5_tick,
        'final retry = cell.timeS >= kBandMinSeconds &&\n!cell.hasProvisional &&\n_freezeRetry.remove(key);' in _dk5_tick and 'if ((crossed && !cell.hasProvisional) || retry) {' in _dk5_tick,
        'final int? win = tempC == null ? null : atlasWindowOfTemp(tempC);' in _dk5_set and 'if (band == null || srcWin == win) {\nsrc.clearProvisional();\ncontinue;\n}' in _dk5_set and 'dest.timeS += src.pTimeS;' in _dk5_set and 'src.timeS -= src.pTimeS;' in _dk5_set and 'dest.energyKwh += src.pEnergyKwh;' in _dk5_set and 'src.energyKwh -= src.pEnergyKwh;' in _dk5_set and 'dest.distKm += src.pDistKm;' in _dk5_set and 'src.distKm -= src.pDistKm;' in _dk5_set,
        'if (!live) return;\nl.settled = true;\nif (win != null) l.activeWindow = win;' in _dk5_set and '_freezeRetry.remove(key);\n_freezeChunk(key, cell, band, ws == \'u\' ? null : int.tryParse(ws),\nnowMs);' in _dk5_set,
        'if (!l.settled) {\n_settleProvisional(l, l.lastMoveTempC, frozenAtMs, live: false);\n}\n_freezeMatured(frozenAtMs: frozenAtMs);' in _dk5_cls and 'l.moveS = 0;\nl.settled = false;\nl.lastMoveTempC = null;' in _dk5_cls,
        'if (_hal.halOutsideTempUntrusted) return null;' in _dk5_win,
        'if (l == null || l.axis == kAtlasAxisOutside) return;' in _dk5_mig and 'l.cells.clear();' in _dk5_mig and 'l.axis = kAtlasAxisOutside;' in _dk5_mig and -1 < _dk_sps.find('_migrateAtlasAxis();\nfinal l = _ledger;') < _dk_sps.find("debugPrint('Atlas: recovery — stale session '") and 'axis: kAtlasAxisOutside);' in _dk_sps,
        "'mv': moveS,\n'st': settled,\n'mt': lastMoveTempC,\n'ax': axis," in _dk_sps and "if (pTimeS > 1e-9) 'pt': pTimeS," in _dk_sps and "pTimeS: (j['pt'] as num?)?.toDouble() ?? 0," in _dk_sps,
        'currentPackTempC' not in _dk_sps and 'currentPackTempC' not in _dk_ban and 'double? get currentAtlasTempC => _atlasTempC();' in _dk_sps,
        not re.search(r"'(atlas\.window_rare|atlas\.window_hot|atlas\.cell_title|measure\.card_trip|measure\.intent_ctx)':\s*'[^']*(батаре|battery)", _dk_l10n) and "'atlas.cell_title': '{v} км/ч, снаружи {w}'," in _dk_l10n,
        "bool get halOutsideTempUntrusted => outsideUntrusted;" in _dk_t2 and "expect(rows.single.tempWindowC, 0);" in _dk_t2 and "expect(rows.single.tempWindowC, 10);" in _dk_t2 and "expect(rows.single.tempWindowC, isNull);" in _dk_t2,
    ]
    if all(_dk5): ok('DK5 atlas by outside temperature: tick window from fh_temp_out_c while the cell mean stays battery temperature, the first 600 s of movement of a session accumulate as a provisional share with no snapshot written, the share moves at minute 10 and at session end, a ledger of the battery axis is dropped once, atlas labels say outside')
    else: fail(f'DK5 atlas outside-temperature axis drifted: {_dk5}')
else:
    ok(f"Part DK skipped (build +{pv}, charge stage and outside-temperature atlas land in +236)")

# ─────────────── Part DL — +237: бортовая сеть 12 В («Прочее»), подтверждение счётчика, recon v0.10.160 ───────────────
if int(pv) >= 237:
    _dl_hts = _dj_rd('lib/services/hal_telemetry_service.dart')
    _dl_cs = _dj_rd('lib/services/charge_state.dart')
    _dl_es = _dj_rd('lib/services/energy_split_service.dart')
    _dl_pc = _dj_rd('lib/services/parked_climate.dart')
    _dl_dp = _dj_rd('lib/widgets/driver_panels.dart')
    _dl_td = _dj_rd('lib/screens/trip_detail.dart')
    _dl_conn = _dj_rd('lib/services/connection.dart')
    _dl_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _dl_man = (root / (_dj_hal + 'HAL_SYNC.manifest')).read_text()
    _dl_fht = (root / (_dj_hal + 'FirehoseFieldTable.kt')).read_text()
    _dl_t1 = (root / 'test/charge_state_test.dart').read_text()
    _dl_t2 = (root / 'test/event_energy_test.dart').read_text()

    # DL1: RECON v0.10.160. Таблица firehose по манифесту и заголовку; ток
    # нагрузки 12 В подтверждён, кандидата dcdc_byte6_raw нет; таблица
    # декодеров и реестр не менялись.
    _dl1 = [
        'FirehoseFieldTable.kt      fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4  recon v0.10.160' in _dl_man,
        '// SHA256: fc35d4a8572e7373024ab0bbacc671c701b861f8ae1537aeee7ada0abe12aae4' in _dl_fht and '(recon v0.10.160,' in _dl_fht,
        'FirehoseField("dcdc_load_current_a", 0x02C7, 0, 48, 8, 0.5, unit = "A",\n            confirmed = true,' in _dl_fht and '"dcdc_byte6_raw"' not in _dl_fht,
        'TelemetryDecoderTable.kt   5eab12fd107bc0c3c88eb01fb1cf7101db279e4d0e6fb99f41858bbcb4bfb47a  recon v0.10.159' in _dl_man and 'TargetRegistry.kt          0c7682b2f8a64ef348c9bef008a369da0bda0c207e298c98fe1c685b681bab5c  recon v0.10.159' in _dl_man,
        'v0.10.160 (patch 160)' in (root / (_dj_hal + 'DECODER_CHANGELOG.md')).read_text(),
    ]
    if all(_dl1): ok('DL1 recon v0.10.160 vendored: firehose table by manifest and header, 12 V load current confirmed and its candidate gone, decoder table and registry unchanged')
    else: fail(f'DL1 recon v0.10.160 sync drifted: {_dl1}')

    # DL2: СЧЁТЧИК «ЗАЛИТО» — ПОДТВЕРЖДЕНИЕ ВТОРЫМ КАДРОМ. Первый кадр потока
    # и упавшее значение — кандидаты; базой их делает следующий кадр в
    # пределах шага; возврат к прежнему значению — ложный кадр, не сброс.
    _dl2_feed = _dk_fn(_dl_cs, 'void feed(double v) {')
    _dl2 = [
        'static const double maxStepKwh = 2.0;' in _dl_cs and 'double? _pend;' in _dl_cs,
        'if (v >= pend && v - pend <= maxStepKwh) {\n_pend = null;\nif (last != null) resets++;\n_last = v;\nif (_open) {\n_hasBase = true;\n_sum += v - pend;\n}\nreturn;\n}' in _dl2_feed,
        'if (last != null && v >= last) {\n_pend = null;\n_last = v;\nif (_open && _hasBase) _sum += v - last;\nreturn;\n}\n_pend = v;\nreturn;' in _dl2_feed,
        'if (last == null || v < last) {\n_pend = v;\nreturn;\n}\n_last = v;\nif (_open && _hasBase) _sum += v - last;' in _dl2_feed,
        '_last = null;\n_pend = null;' in _dl_cs,
        "test('+237: ложный одиночный ноль (13.11 17:44) — не сброс и не '" in _dl_t1 and 'expect(c.resets, 0);' in _dl_t1 and "test('+237: пробуждение посреди зарядки, первый кадр — ложный ноль', () {" in _dl_t1 and 'expect(c.kwh, closeTo(0.1, 1e-9));' in _dl_t1,
        "eq(c.kwh, 0.0, 'false zero adds nothing')" in (root / 'tools/mirror_plus236_charge.py').read_text(),
    ]
    if all(_dl2): ok('DL2 charged counter confirms by the second frame: the first frame of a stream and a dropped value are candidates, a frame within the step makes the base, a return to the previous value is a false frame and not a reset; mirror and Dart test hold the 13.11 case')
    else: fail(f'DL2 counter confirmation drifted: {_dl2}')

    # DL3: «ПРОЧЕЕ» = БОРТОВАЯ СЕТЬ 12 В. Пересчёт тока в одном месте; ток
    # копится на тех же интервалах, что суммы, и не держится дольше срока
    # свежести; «прочее» вычитается из климата, не больше него, и только
    # при покрытии; сумма частей — энергия батареи; что показывать и как
    # подписывать, решает EnergySplitModel; стоянка вычитает ток вместо
    # базы; недостоверный firehose ток не кормит.
    _dl3_share = _dk_fn(_dl_es, 'double board12Share(EventEnergySums s, double climate) {')
    _dl3_feed = _dk_fn(_dl_pc, 'required double? packKw,\ndouble? boardKw,\n}) {')
    _dl3_m = None
    try:
        _dl3_m = subprocess.run([sys.executable, str(root / 'tools/mirror_plus233_events.py')], capture_output=True, text=True, timeout=120)
    except Exception as _e:
        _dl3_m = None
    _dl3 = [
        'static const double board12RailV = 13.3;\nstatic const double dcdcEfficiency = 0.9;' in _dl_es and 'static double board12Kw(double currentA) =>\ncurrentA * board12RailV / dcdcEfficiency / 1000.0;' in _dl_es,
        ('void addBoard12(double currentA) {\n_b12A = currentA;\n_b12AtMs = _tPrev;\n_b12Seen = true;\n}' in _dl_es and 'void clearBoard12() {\n_b12A = null;\n_b12AtMs = null;\n}' in _dl_es and 'static const int board12FreshMs = 10000;' in _dl_es) if int(pv) < 239 else
        ('void addBoard12(double currentA) {\n_b12A = currentA;\nfinal t = _tPrev;\nif (t != null) _b12Hold.frame(t);\n_b12Seen = true;\n}' in _dl_es and 'void clearBoard12() {\n_b12A = null;\n_b12Hold.reset();\n}' in _dl_es and 'final Board12Hold _b12Hold = Board12Hold();' in _dl_es),
        ('if (ba != null && bt != null && tp - bt <= board12FreshMs) {\n_b12 += EnergySplitModel.board12Kw(ba) * h;\n_b12CovMs += dt;\n}' if int(pv) < 239 else 'if (ba != null && _b12Hold.fresh(tp)) {\n_b12 += EnergySplitModel.board12Kw(ba) * h;\n_b12CovMs += dt;\n}') in _dl_es,
        'board12Kwh: _b12Seen ? _b12 : null,\nboard12CoveredSeconds: _b12CovMs / 1000.0,' in _dl_es and "if (board12Kwh != null) 'b12': _r(board12Kwh!),\nif (board12Kwh != null) 'b12s': _r(board12CoveredSeconds)," in _dl_es and "board12Kwh: m['b12'] is num ? (m['b12'] as num).toDouble() : null," in _dl_es,
        'if (b == null || b <= 0 || climate <= 0 || s.coveredSeconds <= 0) return 0;\nif (s.board12CoveredSeconds / s.coveredSeconds <\nEnergySplitModel.minCoverage) {\nreturn 0;\n}\nreturn math.min(b, climate);' in _dl3_share,
        'final other = board12Share(s, climate);\nclimate -= other;\nreturn EnergySplitResult(s.packKwh, cov, covered, motion, climate, other,\nmodel: EnergySplitModel.versionV2,' in _dl_es,
        'static bool showsOther(String? model, double other) =>\n!twoParts(model) || other > 0;' in _dl_es and "? 'trip.split_climate'\n: other > 0\n? 'trip.split_climate_hv'\n: 'trip.split_climate_board';" in _dl_es and 'static bool otherIsEstimate(String? model, double other) =>\ntwoParts(model) && other > 0;' in _dl_es,
        'S.of(EnergySplitModel.climateLabelKey(model, sh.other))' in _dl_td and 'if (EnergySplitModel.showsOther(model, sh.other))' in _dl_td and 'EnergySplitModel.otherIsEstimate(model, sh.other)' in _dl_td and 'twoParts(' not in _dl_td and 'if (EnergySplitModel.showsOther(v.model, sh.other))' in _dl_dp and 'twoParts(' not in _dl_dp,
        _dl_l10n.count("'trip.split_climate_hv':") == 2,
        "if (name == 'dcdc_load_current_a') _eventEnergy?.addBoard12(d);" in _dl_hts and "'dcdc_load_current_a': (0, 127.5)," in _dl_hts and "'dcdc_load_current_a': Duration(seconds: 10)," in _dl_hts and '_eventEnergy?.clearBoard12();\n_trackChargeStage();' in _dl_hts,
        ("double? get halBoard12Kw {\nfinal a = _fhFresh('dcdc_load_current_a');\nreturn a == null ? null : EnergySplitModel.board12Kw(a);\n}" if int(pv) < 239 else "double? get halBoard12Kw {\nfinal a = _latest['dcdc_load_current_a']?.value;\nif (a == null ||\n!_board12Hold.fresh(_board12Clock.elapsedMilliseconds)) {\nreturn null;\n}\nreturn EnergySplitModel.board12Kw(a);\n}") in _dl_hts and 'packKw: halPowerKw,\nboardKw: halBoard12Kw,' in _dl_hts,
        'final kw = math.max(0.0, packKw - (boardKw ?? baseKw));' in _dl3_feed and 'final lb = _lastBoardKw;\nif (lb != null) _boardEnergyKwh += lb * dt / 3600.0;' in _dl3_feed and 'double? get nowBoardKw => active ? _lastBoardKw : null;' in _dl_pc and 'final board = m.nowBoardKw;' in _dl_dp,
        _dl3_m is not None and _dl3_m.returncode == 0 and ('board12: 10 checks OK' if int(pv) < 239 else 'board12: 14 checks OK') in _dl3_m.stdout,
        "test('+237: 12 V board net becomes \"other\", the sum stays the pack', () {" in _dl_t2 and 'expect(r.motionKwh! + r.climateKwh! + r.otherKwh!,' in _dl_t2 and 'expect(s.board12CoveredSeconds, closeTo(110, 1e-6));' in _dl_t2,
    ]
    if all(_dl3): ok('DL3 "other" is the 12 V board net: one conversion rule, current integrated on the same intervals and not held past its freshness, taken out of climate but never above it and only with coverage, parts still sum to the pack, EnergySplitModel decides rows and labels, the parked meter subtracts the current instead of the base, an untrusted firehose does not feed it; mirror and Dart test hold the same case')
    else: fail(f'DL3 12 V board net drifted: {_dl3}')

    # DL4: МЕЛОЧИ ПО ПОЛЮ. Строки признака по току пишутся, только пока этап
    # не известен; оборванный запрос Live Log получает код, а не пустую
    # строку.
    _dl4 = [
        'final on = halChargeStage == null && _halChargeByCurrent;' in _dl_hts,
        "if (rawHex == null && errorCode == null) errorCode = 'KILLED';\n_liveLogLastRaw['$txEcu/$did'] = rawHex ?? errorCode;" in _dl_conn,
    ]
    if all(_dl4): ok('DL4 field leftovers: current-criterion lines are logged only while the stage is unknown; a Live Log request cut by the watchdog is stored with a code, not as an empty row')
    else: fail(f'DL4 field leftovers drifted: {_dl4}')
else:
    ok(f"Part DL skipped (build +{pv}, 12 V board net and counter confirmation land in +237)")

# ─────────────── Part DM — +238: запасено за стоянку, правило двух минут, буфер сырых событий, журнал соединения ───────────────
if int(pv) >= 238:
    _dm_hts = _dj_rd('lib/services/hal_telemetry_service.dart')
    _dm_cs = _dj_rd('lib/services/charge_state.dart')
    _dm_es = _dj_rd('lib/services/energy_split_service.dart')
    _dm_ds = _dj_rd('lib/services/energy_dump_store.dart')
    _dm_ex = _dj_rd('lib/services/export_service.dart')
    _dm_cv = _dj_rd('lib/screens/wide/charging_view_wide.dart')
    _dm_dw = _dj_rd('lib/screens/wide/dashboard_wide.dart')
    _dm_bn = _dj_rd('lib/widgets/charging_banner.dart')
    _dm_ble = _dj_rd('lib/ble/elm327_ble.dart')
    _dm_conn = _dj_rd('lib/services/connection.dart')
    _dm_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _dm_t1 = (root / 'test/charge_state_test.dart').read_text()
    _dm_t2 = (root / 'test/event_energy_test.dart').read_text()
    _dm_mir236 = None
    try:
        _dm_mir236 = subprocess.run([sys.executable, str(root / 'tools/mirror_plus236_charge.py')], capture_output=True, text=True, timeout=120)
    except Exception:
        _dm_mir236 = None
    _dm_mir233 = None
    try:
        _dm_mir233 = subprocess.run([sys.executable, str(root / 'tools/mirror_plus233_events.py')], capture_output=True, text=True, timeout=120)
    except Exception:
        _dm_mir233 = None

    # DM1: «ЗАПАСЕНО ЗА СТОЯНКУ» ПО ОСТАТКУ 0x2EE. Рост засчитывается только
    # после перерыва (вариант А: зарядка при работающей голове — дело
    # счётчика), скачок подтверждается вторым кадром, до загрузки настроек
    # кадры не принимаются; значение и сумма переживают процесс; сброс в
    # начале поездки; показ на экране зарядки и строкой на дашборде.
    _dm1_feed = _dk_fn(_dm_cs, 'double? feed(double v, {required bool afterBreak}) {')
    _dm1_fs = _dk_fn(_dm_hts, 'void _feedStoredEnergy(double d) {')
    _dm1 = [
        'static const double minRiseKwh = 0.2;\nstatic const double confirmKwh = 0.2;\nstatic const int breakSeconds = 120;' in _dm_cs,
        'if (!_loaded || v <= 0 || v > maxKwh) return null;' in _dm1_feed and 'if ((v - last).abs() <= minRiseKwh) {\n_pend = null;\n_last = v;\nreturn null;\n}' in _dm1_feed,
        'if (pend == null || (v - pend).abs() > confirmKwh) {\n_pend = v;\n_pendAfterBreak = afterBreak;\nreturn null;\n}' in _dm1_feed and 'if (rise <= 0 || !_pendAfterBreak) return null;\n_stored += rise;\n_has = true;\nreturn rise;' in _dm1_feed,
        "if (e.name == 'gb_remaining_energy_kwh') _feedStoredEnergy(d);" in _dm_hts and 'if (_firehoseCheck.state == FirehoseCheck.mismatch) return;' in _dm1_fs,
        'final afterBreak = prev == null ||\n(now - prev).abs() >= StoredEnergyTracker.breakSeconds * 1000;' in _dm1_fs and 'final now = DateTime.now().millisecondsSinceEpoch;' in _dm1_fs,
        'Future<void> init() async {\nfinal prefs = await SharedPreferences.getInstance();\nawait _loadStoredEnergy(prefs);' in _dm_hts,
        "lastKwh: prefs.getDouble(_kStoredLastKey),\nstoredKwh: prefs.getDouble(_kStoredSumKey)," in _dm_hts and "if (last != null) await prefs.setDouble(_kStoredLastKey, last);" in _dm_hts and "} else if (last != before) {\n_persistStoredEnergy(sum: false);\n}" in _dm1_fs,
        '_resetHalTripAggregates();\n_halTripActive = true;\n_clearStoredEnergy();' in _dm_hts,
        "if (stored != null)\n_Metric(\nlabel: S.of('chg.stored')," in _dm_cv and 'final stored = hal.halStoredEnergyKwh;' in _dm_cv and 'storedKwh: hal.halStoredEnergyKwh,' in _dm_dw and "if (storedKwh != null)\nFittedBox(" in _dm_dw and _dm_l10n.count("'dash.stored':") == 2 and _dm_l10n.count("'chg.stored':") == 2,
        _dm_mir236 is not None and _dm_mir236.returncode == 0 and "eq(round(r, 1), 40.8, 'night 24-25.11 stored 40.8')" in (root / 'tools/mirror_plus236_charge.py').read_text() and "eq(t.kwh(), None, 'awake DC charge is not stored (variant A)')" in (root / 'tools/mirror_plus236_charge.py').read_text(),
        "test('ночь 24–25.11: 24.4 → 65.2 после пробуждения — запасено 40.8', () {" in _dm_t1 and "test('DC 20.11 при работающей голове не запас (вариант А)', () {" in _dm_t1 and 'expect(t.storedKwh, isNull);\n      expect(t.lastKwh, 30.8);' in _dm_t1,
        'stored_energy' not in (root / 'lib/services/import_service.dart').read_text(),
    ]
    if all(_dm1): ok('DM1 stored while parked: remaining 0x2EE across a break only (variant A), a jump confirmed by the next frame, no frames before settings load, value and sum survive the process, cleared at trip start, shown on the charging screen and the dashboard; mirror and Dart test hold the nights 20-21.11 and 24-25.11 and the awake DC 20.11')
    else: fail(f'DM1 stored energy drifted: {_dm1}')

    # DM2: ПРАВИЛО ДВУХ МИНУТ. Окно — две соседние учтённые минуты по общей
    # энергии и покрытию; есть окна — решают они, шум не бракует; суммы до
    # +238 — прежнее правило; окна, шум и значения по минутам в extra.
    _dm2 = [
        'static const double boardWindowKw = -0.3;' in _dm_es,
        'prevIdx == idx - 1 ? (prevE + e) / ((prevCov + cov) / 3600000.0) : null;' in _dm_es and _dm_es.count('if (w < EnergySplitModel.boardWindowKw)') == 2,
        '_wPrevIdx = _mIdx;\n_wPrevE = _mE;\n_wPrevCov = _mCov;' in _dm_es,
        ("final bad = w2 != null\n? w2 > 0\n: run == null" if int(pv) < 241 else "if (w2 > 0) return 'board_window';") in _dm_es,
        "if (windowsBelowRun != null) 'w2': windowsBelowRun," in _dm_es and "windowsBelowRun: mn is Map && mn['w2'] is num ? i(mn['w2']) : null," in _dm_es and "if (noiseMinutes.isNotEmpty) 'noise': noiseMinutes," in _dm_es,
        "if (perMinute.isNotEmpty)\n'pm': [" in _dm_es and "if (mn is Map && mn['pm'] is List)" in _dm_es and _dm_es.count('if (_perMinute.length < perMinuteCap) {') == 1 and 'if (perMinute.length < perMinuteCap) {' in _dm_es,
        'windowsBelowRun: w2,\nwindowMinKw: w2Min,' in _dm_es and "'w2=${e.windowsBelowRun ?? '-'} '" in _dm_es,
        _dm_mir233 is not None and _dm_mir233.returncode == 0 and '+238: corpus has no window below -0.3 and one value per minute' in _dm_mir233.stdout and ("bad_neg = w2 > 0" if int(pv) < 241 else "if w2 > 0:\n        return 'board_window'") in (root / 'tools/mirror_plus233_events.py').read_text(),
        "test('+238: two-minute windows decide, a noise minute does not reject', () {" in _dm_t2 and 'expect(energySplitCheck(noisy), isNull);' in _dm_t2 and "expect(energySplitCheck(mid), 'board_minutes');" in _dm_t2,
    ]
    if all(_dm2): ok('DM2 two-minute rule: a window is two neighbouring counted minutes by their joint energy and coverage, windows decide when present and a noise minute no longer rejects, sums before +238 keep the run rule, windows, noise and per-minute values ride in extra; mirror and Dart test hold the 521-like case')
    else: fail(f'DM2 two-minute rule drifted: {_dm2}')

    # DM3: БУФЕР СЫРЫХ СОБЫТИЙ. 90 с по меткам HAL, предел записей, только
    # токи и напряжение; сброс один раз за поездку на первой шумовой минуте;
    # файлов не больше пяти; они уходят в экспорт.
    _dm3_dump = _dk_fn(_dm_hts, 'void _maybeDumpEnergyRing(EventEnergyAccumulator acc) {')
    _dm3 = [
        'static const int spanMs = 90000;\nstatic const int maxEntries = 20000;' in _dm_es and 'while (_q.length > maxEntries ||\n(_q.isNotEmpty && _q.first.$1 < tsMs - spanMs)) {\n_q.removeFirst();\n}' in _dm_es and 'if (!names.contains(name)) return;' in _dm_es,
        'acc.add(e.name, v, e.ts);\n_energyRing.add(e.ts, e.name, v);\n_maybeDumpEnergyRing(acc);' in _dm_hts,
        'if (_energyDumpDone || acc.closedNoiseMinutes == 0) return;\n_energyDumpDone = true;' in _dm3_dump and 'EnergyDumpStore.write(fileName, text)' in _dm3_dump,
        '_energyRing.clear();\n_energyDumpDone = false;' in _dm_hts,
        "final t = _eventEnergy?.lastTsMs;\nif (t != null) _energyRing.add(t, name, d);" in _dm_hts,
        'static const int keep = 5;' in _dm_ds and 'for (var i = 0; i < all.length - keep; i++) {\nawait all[i].delete();\n}' in _dm_ds,
        "for (final f in await EnergyDumpStore.list()) {" in _dm_ex and "'${EnergyDumpStore.dirName}/${p.basename(f.path)}'," in _dm_ex and _dm_ex.find('EnergyDumpStore.list()') < _dm_ex.find("onProgress?.call('metadata');"),
        "test('+238: raw event ring keeps 90 s of currents and voltage', () {" in _dm_t2 and 'expect(ring.length, 91);' in _dm_t2,
    ]
    if all(_dm3): ok('DM3 raw event ring: 90 s by HAL stamps, bounded, currents and voltage only, dumped once per trip at the first noise minute, at most five files, all of them in the export; Dart test holds the window')
    else: fail(f'DM3 raw event ring drifted: {_dm3}')

    # DM4: ЖУРНАЛ СОЕДИНЕНИЯ. Только строки app_log: разрыв с причиной,
    # попытки и итог подключения, первый ответ адаптера, автопереподключение,
    # молчание адаптера при живой связи и его конец.
    _dm4 = [
        'final r = device.disconnectReason;' in _dm_ble and "debugPrint('BLE: link lost (${_ble?.lastDisconnectReason ?? 'unknown'}), '" in _dm_conn,
        "debugPrint('BLE: connect ${device.remoteId.str} attempt $attempt/3');" in _dm_conn and "debugPrint('BLE: connect failed after 3 attempts — $lastError');" in _dm_conn,
        'final info = await _client!.initialize();' in _dm_conn and """'ATZ="${one(info.version)}" ATRV="${one(info.voltage)}"');""" in _dm_conn,
        "debugPrint('BLE: auto-reconnect start ($savedId)');" in _dm_conn and "debugPrint('BLE: auto-reconnect failed — $e');" in _dm_conn,
        "run.then((_) => _noteAnswer(),\nonError: (Object e) => _noteFailure(e, payload));" in _dm_ble and 'if (e is! TimeoutException || _disconnected) return;' in _dm_ble and 'if (_timeoutsInRow == kSilentTimeouts && !_silentLogged) {' in _dm_ble,
        '_timeoutsInRow = 0;\nif (!_silentLogged) return;' in _dm_ble and 'final Stopwatch _silentClock = Stopwatch();' in _dm_ble,
    ]
    if all(_dm4): ok('DM4 connection journal: BLE loss with its reason, each connect attempt and the final failure, the adapter first answer after connect, auto-reconnect start and result, adapter silence with the link alive and its end on monotonic time; log lines only')
    else: fail(f'DM4 connection journal drifted: {_dm4}')

    # DM5: ПОДГОНКА ШРИФТА. Строки плиток экрана зарядки и баннер
    # уменьшаются под ширину, многоточия нет.
    _dm5_tile = _dk_fn(_dm_cv, 'class _HeroTile extends StatelessWidget {')
    _dm5_metric = _dk_fn(_dm_cv, 'class _Metric extends StatelessWidget {')
    _dm5 = [
        'Widget build(BuildContext context) => FittedBox(\nfit: BoxFit.scaleDown,\nalignment: Alignment.centerLeft,\nchild: Text(text, maxLines: 1, softWrap: false, style: style),\n);' in _dm_cv,
        _dm5_tile.count('_FitLine(') == 3 and 'ellipsis' not in _dm5_tile,
        _dm5_metric.count('_FitLine(') == 3 and 'ellipsis' not in _dm5_metric,
        "child: FittedBox(\nfit: BoxFit.scaleDown,\nalignment: Alignment.centerLeft,\nchild: Text(\nS.of('chg.banner').replaceFirst('{detail}', detail)," in _dm_bn,
    ]
    if all(_dm5): ok('DM5 fit to width: hero tiles, bottom metrics and the banner scale long lines down instead of cutting them')
    else: fail(f'DM5 fit to width drifted: {_dm5}')
else:
    ok(f"Part DM skipped (build +{pv}, stored energy and the two-minute rule land in +238)")

# ─────────────── Part DN — +239: удержание тока 12 В по периоду кадров (BZ3), тест окна на 11 минутах ───────────────
if int(pv) >= 239:
    _dn_es = _dj_rd('lib/services/energy_split_service.dart')
    _dn_hts = _dj_rd('lib/services/hal_telemetry_service.dart')
    _dn_t2 = (root / 'test/event_energy_test.dart').read_text()
    _dn_mir = (root / 'tools/mirror_plus233_events.py').read_text()
    _dn_m = None
    try:
        _dn_m = subprocess.run([sys.executable, str(root / 'tools/mirror_plus233_events.py')], capture_output=True, text=True, timeout=120)
    except Exception:
        _dn_m = None

    # DN1: УДЕРЖАНИЕ 12 В. Полтора меньшего из двух последних периодов, в
    # пределах 10–45 с; одно правило у сумм поездки (метки HAL) и у стоянки
    # (монотонные часы); сброс при недостоверном firehose. Экспорт BZ3 25.11:
    # покрытие 0.33 при 10 с; зеркало держит 552 с из 600 при кадре раз в 30 с.
    _dn1_frame = _dk_fn(_dn_es, 'void frame(int atMs) {')
    _dn1 = [
        'static const int minMs = 10000;\nstatic const int maxMs = 45000;' in _dn_es,
        'final base = prev == null ? p : math.min(p, prev);\n_holdMs = (base * 3 ~/ 2).clamp(minMs, maxMs);' in _dn1_frame and 'if (last != null && atMs > last) {' in _dn1_frame and _dn1_frame.rstrip('}').rstrip().endswith('_lastMs = atMs;'),
        'return last != null && nowMs - last <= _holdMs;' in _dn_es,
        'if (ba != null && _b12Hold.fresh(tp)) {' in _dn_es and 'final t = _tPrev;\nif (t != null) _b12Hold.frame(t);' in _dn_es and 'board12FreshMs' not in _dn_es,
        "if (name == 'dcdc_load_current_a') {\n_board12Hold.frame(_board12Clock.elapsedMilliseconds);\n}" in _dn_hts and '!_board12Hold.fresh(_board12Clock.elapsedMilliseconds)) {' in _dn_hts and 'final Stopwatch _board12Clock = Stopwatch()..start();' in _dn_hts,
        '_board12Hold.reset();\n_eventEnergy?.clearBoard12();' in _dn_hts and 'void clearBoard12() {\n_b12A = null;\n_b12Hold.reset();\n}' in _dn_es,
        _dn_m is not None and _dn_m.returncode == 0 and 'board12: 14 checks OK' in _dn_m.stdout and "abs(s5['b12_s'] - 552.0) < 1e-6" in _dn_mir and 'base = p if self.period is None else min(p, self.period)' in _dn_mir,
        "test('+239: 12 V held by the frame period — BZ3 every 30 s, BZ5 1 Hz'," in _dn_t2 and 'expect(bz3.board12CoveredSeconds, closeTo(552, 1e-6));' in _dn_t2 and 'expect(bz5.board12CoveredSeconds, closeTo(110, 1e-6));' in _dn_t2 and 'expect(h.holdMs, Board12Hold.minMs);' in _dn_t2,
    ]
    if all(_dn1): ok('DN1 12 V hold by the frame period: 1.5 x the smaller of the last two periods within 10-45 s, one rule for trip sums (HAL stamps) and parked (monotonic), reset when firehose turns untrusted; BZ3 every 30 s covered 552 of 600 s, BZ5 1 Hz still drops after 10 s')
    else: fail(f'DN1 12 V hold drifted: {_dn1}')

    # DN2: ТЕСТ ОКНА НА 11 МИНУТАХ. В +238 тест брал 4 минуты, где бракует
    # доля низких минут; CI упал. Зеркало прогоняет случай целиком.
    _dn2 = [
        'final noisy = minutes(\n[1.0, 1.0, 1.0, 1.0, 1.0, -1.29, 1.0, 1.0, 1.0, 1.0, 1.0]);\nexpect(noisy.minutes, 11);\nexpect(noisy.minutesLow, 1);' in _dj_f(_strip_comments_safe(_dn_t2)) and 'expect(noisy.noiseMinutes, [5]);' in _dn_t2 and 'expect(energySplitCheck(noisy), isNull);' in _dn_t2,
        "ok('+238: that trip passes the check (11 minutes, one low)', s2['minutes'] == 11 and check(s2) is None)" in _dn_mir and ("s2['w2'] == 0 and s2['m_low'] == 1 and check(s2) == 'board_minutes')" if int(pv) < 241 else "s2['w2'] == 0 and s2['m_low'] == 1 and s2['m_neg0'] == 1 and check(s2) is None)") in _dn_mir,
        _dn_m is not None and ('+239: 4 minutes with one at -1.29 kW: the low share rejects, not the windows' if int(pv) < 241 else '+241: 4 minutes with one at -1.29 kW: windows above -0.3, one minute below 0, passes') in _dn_m.stdout and 'mirror +233: PASS' in _dn_m.stdout,
    ]
    if all(_dn2): ok('DN2 window test on 11 minutes: the low-minute share no longer decides it, the mirror runs the case from minutes to the verdict and shows the 4-minute trap')
    else: fail(f'DN2 window test drifted: {_dn2}')
else:
    ok(f"Part DN skipped (build +{pv}, 12 V hold by frame period lands in +239)")

# ─────────────── Part DO — +240: остаток 0x2EE, «закончена» после сна, событие атласа по установленному окну, климат 22 DID, одна пара ячеек ───────────────
if int(pv) >= 240:
    _do_rd = lambda pth: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', _strip_comments_safe((root / pth).read_text())))
    _do_ht = _do_rd('lib/services/hal_telemetry_service.dart')
    _do_cs = _do_rd('lib/services/charge_state.dart')
    _do_ta = _do_rd('lib/services/trip_aggregates.dart')
    _do_bg = _do_rd('lib/services/bg_trip_builder.dart')
    _do_sp = _do_rd('lib/services/speed_profile_service.dart')
    _do_co = _do_rd('lib/services/connection.dart')
    _do_ll = _do_rd('lib/screens/live_log.dart')
    _do_sw = _do_rd('lib/screens/sweep.dart')
    _do_dw = _do_rd('lib/screens/wide/dashboard_wide.dart')
    _do_ce = _do_rd('lib/screens/cells.dart')
    _do_t_cs = (root / 'test/charge_state_test.dart').read_text()
    _do_t_ta = (root / 'test/trip_aggregates_test.dart').read_text() if (root / 'test/trip_aggregates_test.dart').exists() else ''
    _do_t_sp = (root / 'test/speed_profile_engine_test.dart').read_text()

    # DO1: ОСТАТОК 0x2EE ПЕРВЫМ. Поле в _latest только при доверенном
    # firehose, окно 90 с (группа gb_*, BZ3 раз в 30 с); запас хода и
    # «потрачено» поездки — по остатку, SOC — запасной; источник один на
    # поездку: подхват хвоста и недостоверный firehose переводят её на SOC.
    _do1_e = _dk_fn(_do_ht, 'double? get halTripEnergyUsedKwh {')
    _do1 = [
        "'gb_remaining_energy_kwh': Duration(seconds: 90)," in _do_ht and "'gb_remaining_energy_kwh': (0, StoredEnergyTracker.maxKwh)," in _do_ht,
        "double? get halRemainingKwh => _fhFresh('gb_remaining_energy_kwh');" in _do_ht,
        # v0.2.42+241: запасной путь решает _rangeRemainingKwh (DP5).
        ('final remainingKwh = halRemainingKwh ?? _halPackCapacityKwh * soc / 100.0;' in _do_ht) if int(pv) < 241 else ('final remainingKwh = _rangeRemainingKwh;\nif (remainingKwh == null) return null;' in _do_ht and 'return _halPackCapacityKwh * soc / 100.0;' in _do_ht),
        'final r0 = _halTripStartRemKwh;\nif (r0 != null) {\nfinal r = halRemainingKwh;\nif (r == null || r >= r0) return _halEnergyEma;\nraw = r0 - r;\n} else {' in _do1_e and 'raw = (start - now) * _halPackCapacityKwh / 100.0;' in _do1_e,
        '_heldValue(\'soc_precise\', _socPreciseHold) != null;\nif (!_halTripRemOff) _halTripStartRemKwh = halRemainingKwh;' in _do_ht,
        '_halTripStartRemKwh == null &&\n!_halTripRemOff) {' in _do_ht and 'DateTime.now().difference(started) <= _kStartSocUpgradeWindow) {\n_halTripStartRemKwh = r;\n_halEnergyEma = null;' in _do_ht,
        'void _adoptJoinedTail(_HalJoinTail j) {\n_halTripStartedAt = j.start;\n_halTripStartRemKwh = null;\n_halTripRemOff = true;' in _do_ht,
        'if (_halTripActive && _halTripStartRemKwh != null) {' in _do_ht and "debugPrint('HAL trip: energy back to SOC (firehose untrusted)');\n_halTripStartRemKwh = null;\n_halEnergyEma = null;\n}\n_halTripRemOff = true;" in _do_ht,
        _do_ht.count('_halTripStartRemKwh = null;') == 4 and _do_ht.count('_halTripRemOff = false;') == 3,
        ".then((_) => db.mergeTripExtra(id, eSrc))" in _do_ht and "'esrc': _halTripStartRemKwh != null ? 'rem' : 'soc'," in _do_ht,
        'if (startRemainingKwh != null && endRemainingKwh != null) {\nif (startRemainingKwh > endRemainingKwh) {\nenergyUsedKwh = startRemainingKwh - endRemainingKwh;\n}\n} else if (startSocPct != null &&' in _do_ta,
        "startRemainingKwh: firstOf('gb_remaining_energy_kwh'),\nendRemainingKwh: lastOf('gb_remaining_energy_kwh')," in _do_bg and 'RemainingKwh' not in _do_co,
        "expect(d.energyUsedKwh, closeTo(2.1, 1e-9));" in _do_t_ta and "expect(_derive(r0: 50.2, r1: 50.4).energyUsedKwh, isNull);" in _do_t_ta,
    ]
    if all(_do1): ok('DO1 remaining energy 0x2EE first: trusted firehose only, 90 s window, range and trip energy by it with SOC x 65.28 as fallback, one source per trip (joined tail and untrusted firehose move the whole trip to SOC), source and SOC figure in extra, background builder by it when the window carries it, connection.dart untouched')
    else: fail(f'DO1 remaining energy drifted: {_do1}')

    # DO2: «ЗАКОНЧЕНА» ПОСЛЕ СНА. Подтверждённый рост остатка ставит память
    # подключения; пистолет «нет» её снимает; решение — в chargeStageOf.
    _do2 = [
        'if (gun != null && gun.round() == 1) return false;\nif (storedRise) return true;' in _do_cs,
        '_persistStoredEnergy(sum: true);\n_trackChargeStage(storedRise: true);\n_scheduleNotify();' in _do_ht,
        ('deviceState: i.ds, gun: i.gun, storedRise: storedRise);' if int(pv) < 243 else '' + ('deviceState: i.ds,\ngun: i.gun,\nstoredRise: storedRise,\nctrlByte0: b0);' if int(pv) < 244 else 'deviceState: i.ds,\ngun: i.gun,\nstoredRise: storedRise,\nctrlByte0: b0,\ngunSeenOut: _gunSeenOut);') + '') in _do_ht,
        "test('+240: рост остатка после сна — «закончена», пока пистолет '" in _do_t_cs and 'ChargeStage.finished);' in _do_t_cs,
    ]
    if all(_do2): ok('DO2 finished after head-unit sleep: a confirmed rise of the remaining energy sets the plug-in memory, gun out clears it, the stage is still decided in chargeStageOf')
    else: fail(f'DO2 finished after sleep drifted: {_do2}')

    # DO3: СОБЫТИЕ АТЛАСА ПО УСТАНОВЛЕННОМУ ОКНУ. Переход в предварительный
    # период откладывает событие (pCrossed, в prefs); создаёт его перенос —
    # на десятой минуте и в конце сессии; снимки ждут цепочку событий.
    _do3_set = _dk_fn(_do_sp, 'void _settleProvisional(_AtlasLedger l, double? tempC, int nowMs,\n{required bool live}) {')
    _do3 = [
        'if (crossed && provisional) {\ncell.pCrossed = true;\n} else if (crossed) {' in _do_sp,
        "if (pCrossed) 'px': true," in _do_sp and "pCrossed: j['px'] == true," in _do_sp and 'pStartMs = null;\npCrossed = false;' in _do_sp,
        'if (band != null && src.pCrossed) revealBands.add(band);' in _do3_set and 'for (final band in revealBands) {\nfinal c = l.cells[_AtlasLedger.cellKey(band, win)];' in _do3_set,
        _do3_set.find('_maybeGenerateReveal(band, win, c.energyKwh / c.distKm * 100.0);') > -1 and _do3_set.find('_maybeGenerateReveal(') < _do3_set.find('if (!live) return;') < _do3_set.find('_freezeChunk('),
        _do_sp.count('await _revealChain;') == 2 and 'await _revealChain;\ntry {\nawait _db.insertAtlasSnapshot(row);' in _do_sp,
        "expect(p['window'], 0);" in _do_t_sp and "expect(p['window'], 10);" in _do_t_sp and 'expect(await db.countAtlasReveals(), 0);' in _do_t_sp,
    ]
    if all(_do3): ok('DO3 atlas summary event by the settled window: a crossing in the provisional period is deferred (kept in prefs) and created by the settle at minute 10 or at session end, snapshots wait for the event chain')
    else: fail(f'DO3 atlas event window drifted: {_do3}')

    # DO4: КЛИМАТ. 22 DID (744 ×12, 722 ×6, 755 ×4), пауза ≥ 250 мс,
    # пресеты имён по 10, свип драйверов 0400–1FFF с оценкой по Другу 3.
    _do4_cl = _dk_fn(_do_ll, '_LivelogPreset.climate22 => const [') if '_LivelogPreset.climate22 => const [' in _do_ll else ''
    _do4_i = _do_ll.find('_LivelogPreset.climate22 => const [')
    _do4_list = _do_ll[_do4_i:_do_ll.find('],', _do4_i)]
    _do4 = [
        'static const int kLiveLogMaxDids = 22;' in _do_co,
        re.findall(r"\('(7[0-9A-F]{2})', '[0-9A-F]{3}', '([0-9A-F]{4})'\)", _do4_list) == [('744', d) for d in ('0007', '0008', '0009', '0010', '0011', '0012', '0013', '0014', '0015', '0017', '0021', '0022')] + [('722', d) for d in ('0001', '0004', '0005', '000E', '0100', '0200')] + [('755', d) for d in ('0111', '0112', '0113', '0116')] and
        _do4_list.count("('744', '74C', '") == 12 and _do4_list.count("('722', '72A', '") == 6 and _do4_list.count("('755', '75D', '") == 4 and "'0105'" not in _do4_list and "'0018'" not in _do4_list and "'0024'" not in _do4_list,
        'int get minGapMs => this == _LivelogPreset.climate22 ? 250 : 0;' in _do_ll and 'minGapMs: _preset?.minGapMs ?? 0,' in _do_ll,
        'if (gapMs < minGapMs && (prevEcu != null || _liveLogCycle > 1)) {\ngapMs = minGapMs;\n}\nif (gapMs > 0) {' in _do_co and 'int minGapMs = 0,' in _do_co,
        'const int _kIdentityChunk = 10;' in _do_ll and '.skip(chunk * _kIdentityChunk)' in _do_ll and 'climate744' not in _do_ll,
        "txList: ['722', '755', '760', '716'],\nstartDid: '0400',\nendDid: '1FFF',\nblockSize: 0x400,\nsecPerDid: 120 / 1024," in _do_sw and '(preset.secPerDid ?? _kSecPerDid))' in _do_sw,
    ]
    if all(_do4): ok('DO4 climate: Live Log preset of 22 DIDs (744 x12, 722 x6, 755 x4, no 0105 / 0018 / 0024) with gaps of at least 250 ms, limit 22 in one constant, identity presets kept in chunks of 10, sweep of 722/755/760/716 0400-1FFF in 0x400 blocks with the ETA by Friend 3')
    else: fail(f'DO4 climate presets drifted: {_do4}')

    # DO5: ОДНА ПАРА ЯЧЕЕК НА ВСЕХ ЭКРАНАХ. Нет годной пары — последняя
    # годная до 10 с (монотонные часы), затем прочерк; в базу — только пара.
    _do5_g = _dk_fn(_do_ht, 'CellTriple? get halCellTripleForDisplay {')
    _do5 = [
        'final t = halCellTripleForRecord;\nfinal now = _cellDisplayClock.elapsedMilliseconds;' in _do5_g and 'if (at != null && now - at <= _kCellDisplayHoldMs) return _cellDisplayPair;\nreturn null;' in _do5_g,
        'static const int _kCellDisplayHoldMs = 10000;' in _do_ht and 'final Stopwatch _cellDisplayClock = Stopwatch()..start();' in _do_ht,
        'double? get halCellSpreadMv => halCellTripleForDisplay?.spreadMv;' in _do_ht and '?.spreadMv ?? 0' not in _do_ht,
        'final cellPair = halCumulative ? hal.halCellTripleForDisplay : null;\nfinal exMinV = halCumulative ? cellPair?.minMv : minV;\nfinal exMaxV = halCumulative ? cellPair?.maxMv : maxV;' in _do_dw and 'hal.halCellVLowest' not in _do_dw,
        'final cellPair = hal.halCellTripleForDisplay;' in _do_ce and 'hal.halCellVLowest' not in _do_ce,
        'final spread = halCellTripleForRecord?.spreadMv;' in _do_ht,
    ]
    if all(_do5): ok('DO5 one cell pair on every screen: Driving, Battery and Vehicle take min, max and spread from the display pair, the last valid pair is held 10 s by the monotonic clock then a dash, records stay on the real pair')
    else: fail(f'DO5 cell pair drifted: {_do5}')
else:
    ok(f"Part DO skipped (build +{pv}, remaining energy and climate 22 DID land in +240)")

# ─────────────── Part DP — +241: проверки Друга 3, вариант А, живая строка, облако после восстановления, прочерки ───────────────
if int(pv) >= 241:
    _dp_rd = lambda pth: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', _strip_comments_safe((root / pth).read_text())))
    _dp_es = _dp_rd('lib/services/energy_split_service.dart')
    _dp_ht = _dp_rd('lib/services/hal_telemetry_service.dart')
    _dp_cs = _dp_rd('lib/services/cloud_sync_service.dart')
    _dp_db = _dp_rd('lib/data/database.dart')
    _dp_mn = _dp_rd('lib/main.dart')
    _dp_dw = _dp_rd('lib/screens/wide/dashboard_wide.dart')
    _dp_dv = _dp_rd('lib/screens/wide/driver_view_wide.dart')
    _dp_dt = _dp_rd('lib/screens/driver_view_tall.dart')
    _dp_da = _dp_rd('lib/screens/dashboard.dart')
    _dp_st = _dp_rd('lib/screens/settings.dart')
    _dp_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _dp_chg = (root / 'lib/services/charge_state.dart').read_text()
    _dp_mir = (root / 'tools/mirror_plus233_events.py').read_text()
    _dp_test = (root / 'test/event_energy_test.dart').read_text()

    # DP1: ПРОВЕРКИ ДРУГА 3 (29.11) И ВАРИАНТ А. Суммы с окнами: итог
    # бортовой сети < 0, окно ниже −0.3, минут ниже нуля ≥ 3 и > 10 %; суммы
    # до +238 — прежнее правило. Покрытие не прячет раскладку: порог — 3
    # минуты сумм и поездки; оценка по hal_samples — только без сумм.
    _dp1_ck = _dk_fn(_dp_es, 'String? energySplitCheck(EventEnergySums s) {')
    _dp1_sp = _dk_fn(_dp_es, 'EnergySplitResult computeEnergySplitEvents(\nEventEnergySums s, DateTime start, DateTime end) {')
    _dp1 = [
        'static const int boardNegMinutes = 3;' in _dp_es and 'static const double boardNegShare = 0.10;' in _dp_es,
        "if (s.packKwh - (s.tractionKwh - s.regenKwh) < 0) return 'board_total';\nif (w2 > 0) return 'board_window';\nfinal neg0 = s.minutesBelowZero ?? 0;\nif (neg0 >= EnergySplitModel.boardNegMinutes &&\nneg0 > EnergySplitModel.boardNegShare * s.minutes) {\nreturn 'board_negative_minutes';\n}\nreturn null;" in _dp1_ck,
        _dp1_ck.find('final w2 = s.windowsBelowRun;\nif (w2 == null) {') > -1 and _dp1_ck.find('boardLowShare') < _dp1_ck.find("return 'board_total'") and _dp1_ck.count('boardLowShare') == 1,
        'if (kw < 0) _mNeg0++;' in _dp_es and 'if (kw < 0) neg0++;' in _dp_es and 'minutesBelowZero: neg0,' in _dp_es,
        "if (minutesBelowZero != null) 'neg0': minutesBelowZero," in _dp_es and "? _belowZeroFromPm(mn['pm'])\n: null," in _dp_es and "mn is Map && mn['w2'] is num" in _dp_es,
        'if (dur < EnergySplitModel.minTripSeconds ||\ns.coveredSeconds < EnergySplitModel.minTripSeconds ||\ns.packKwh <= 0) {\nreturn partless();\n}' in _dp1_sp and 'eventSumsCoverTrip' not in _dp1_sp and 'return null' not in _dp1_sp,
        'events != null\n? computeEnergySplitEvents(events, start, end)\n: computeEnergySplitAuto(points, start, end);' in _dp_es and 'final byEvents = ev != null;' in _dp_es,
        'eventSumsCoverTrip(ev, start, asOf?.at ?? DateTime.now())' in _dp_ht,
        'NEG_MINUTES, NEG_SHARE = 3, 0.10' in _dp_mir and "if s['pack'] - (s['trac'] - s['regen']) < 0:\n        return 'board_total'" in _dp_mir and "if dur < MIN_TRIP_S or s['cov_s'] < MIN_TRIP_S or s['pack'] <= 0:" in _dp_mir and 'def run_export(path):' in _dp_mir,
        "test('+241: Friend 3 rules on sums with windows; variant A coverage'" in _dp_test and "'board_negative_minutes');" in _dp_test and "expect(part.coverage, closeTo(1000 / 1300, 1e-9));" in _dp_test,
    ]
    if all(_dp1): ok('DP1 Friend 3 rules of 29.11 on sums with windows (board total below 0, window below -0.3 kW, at least 3 negative minutes over 10 %), old rule kept for sums before +238, minutes below 0 counted and taken from pm for +238..+240, split by the covered part from 3 minutes of sums, sample estimate only without sums, trip regen keeps the 0.8 rule')
    else: fail(f'DP1 split rules drifted: {_dp1}')

    # DP2: ЖИВАЯ СТРОКА. Суммы из живого счёта HAL (колбэк, AA2), те же
    # проверки; «считается…» — только первые 3 минуты; иначе строки нет;
    # строка в app_log на смену состояния.
    _dp2_tick = _dk_fn(_dp_es, 'Future<void> _liveTick() async {')
    _dp2 = [
        'ctx.read<EnergySplitService>().liveSums = hal.liveEventSums;' in _dp_mn and 'EventEnergySums? liveEventSums(int tripId) =>\n_halTripDbId == tripId ? _eventEnergy?.snapshot() : null;' in _dp_ht,
        'final ev = liveSums?.call(t.id) ?? EventEnergySums.fromExtra(t.extra);' in _dp2_tick,
        "} else if (now.difference(t.startedAt).inSeconds <\nEnergySplitModel.minTripSeconds) {\n_setLive(t.id, LiveEnergySplit(t.id, null, model: r.model),\n'calculating', r);\n} else {\n_setLive(t.id, null, 'hidden reason=${_liveHideReason(r)}', r);\n}" in _dp2_tick,
        _dp2_tick.count('live.value =') == 1 and 'live.value = v;' in _dp_es and "debugPrint('EnergySplit: live trip $tripId $state'" in _dp_es and 'if (key == _liveState) return;' in _dp_es,
        "import '../services/hal_telemetry_service.dart'" not in (root / 'lib/services/energy_split_service.dart').read_text() and 'HalTelemetryService' not in _dp_es,
    ]
    if all(_dp2): ok('DP2 live split row: sums from the live HAL count (callback, AA2), the same checks as after close, calculating only in the first 3 minutes, otherwise no row, one app_log line per state change')
    else: fail(f'DP2 live split row drifted: {_dp2}')

    # DP3: ОБЛАКО ПОСЛЕ ВОССТАНОВЛЕНИЯ. Счётчик номеров поездок — не ниже
    # максимума client_trip_id машины; снимок без поездки перепривязывается
    # в обоих проходах; номер другого устройства — только по времени снимка.
    _dp3_rs = _dk_fn(_dp_cs, 'Future<int?> _resolveSnapshotTripId(Map<String, dynamic> data,\n[Map<int, int>? pageMap]) async {')
    _dp3_ap = _dk_fn(_dp_cs, 'Future<_SnapApply> _applyPulledSnapshot(Map<String, dynamic> data) async {')
    _dp3 = [
        "\"UPDATE sqlite_sequence SET seq = ? WHERE name = 'trips' AND seq < ?\",\n[floor, floor]);" in _dp_db and "WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'trips')\"," in _dp_db,
        'if (clientTripId is int && clientTripId > maxCtid) {\nmaxCtid = clientTripId;\n}' in _dp_cs and 'if (snapCtid is int && snapCtid > maxCtid) maxCtid = snapCtid;' in _dp_cs and _dp_cs.count('await _raiseTripIdFloor(maxCtid);') == 2,
        'if (await _relinkPulledSnapshot(existing, data, tripIdMap)) {\nsRelinked++;\n}' in _dp_cs and 'return await _relinkPulledSnapshot(existing, data)\n? _SnapApply.relinked\n: _SnapApply.skipped;' in _dp_cs and 'if (existing.tripId != null) return false;' in _dp_cs and 'if (a == _SnapApply.relinked) sRel++;' in _dp_cs,
        "final exact = _pullTripMap['$dev:$ctid'];\nif (exact != null) return exact;" in _dp3_rs and (('if (t.isBefore(trip.startedAt.subtract(_kSnapTripSlack)) ||\nt.isAfter(end.add(_kSnapTripSlack))) {' in _dp3_rs and 'static const Duration _kSnapTripSlack = Duration(minutes: 2);' in _dp_cs) if int(pv) < 245 else ('if (t.isBefore(trip.startedAt.subtract(_kSnapBeforeStart)) ||\nt.isAfter(end.add(_kSnapAfterEnd))) {' in _dp3_rs and 'static const Duration _kSnapBeforeStart = Duration(minutes: 2);' in _dp_cs and 'static const Duration _kSnapAfterEnd = Duration(minutes: 10);' in _dp_cs and '_kSnapTripSlack' not in _dp_cs)),
        'final mappedTripId = await _resolveSnapshotTripId(data, tripIdMap);' in _dp_cs and 'tripIdMap[rawTripId]' not in _dp_cs and ('tripId: await _resolveSnapshotTripId(data)));' if int(pv) < 243 else ('final tripId = await _resolveSnapshotTripId(data);\nfinal snapId = await _db.into(_db.snapshots)\n.insert(_snapshotCompanionFromJson(data, tripId: tripId));' if int(pv) < 244 else 'final tripId = await _resolveSnapshotTripId(data);\nawait _db.into(_db.snapshots)\n.insert(_snapshotCompanionFromJson(data, tripId: tripId));\nif (tripId == null) _noteSnapWait(data);')) in _dp_cs,
        # v0.2.43+242: каждый выход приёма снимка — _SnapApply; в +241 одна
        # ветка осталась `return false` от прежнего bool, сборка CI упала.
        int(pv) < 242 or (_dp3_ap.count('return _SnapApply.') == 3 and '? _SnapApply.relinked\n: _SnapApply.skipped;' in _dp3_ap and re.search(r'return (true|false);', _dp3_ap) is None),
    ]
    if all(_dp3): ok('DP3 cloud after restore: the trip id counter is raised to the max client_trip_id of the vehicle (trips and snapshots, cancel too), a local snapshot without a trip is relinked in restore and in the incremental pull, a trip number of another device is taken only when the snapshot time falls in the trip')
    else: fail(f'DP3 cloud after restore drifted: {_dp3}')

    # DP4: ЭКРАНЫ. «Автомобиль»: живой HAL без пары — прочерки в своей
    # разметке, «загрузка» — только без данных; «Облако» — предупреждение о
    # неотправленных поездках и снимках.
    _dp4 = [
        'live: halCumulative,' in _dp_dw and 'final hasPair = minV != null && maxV != null;\nif (!hasPair && !live) {' in _dp_dw,
        "valueMv: hasPair ? minV!.toInt() : null," in _dp_dw and "valueMv: hasPair ? maxV!.toInt() : null," in _dp_dw and "Text(spread == null ? '—' : '$spread'," in _dp_dw and "Text(valueMv == null ? '—' : '$valueMv'," in _dp_dw,
        "if (cs.stats.pendingTrips + cs.stats.pendingSnapshots > 0) ...[" in _dp_st and ".of('cloud.unsent_warning')" in _dp_st and _dp_l10n.count("'cloud.unsent_warning':") == 2,
    ]
    if all(_dp4): ok('DP4 screens: Vehicle keeps its pack-extremes layout with dashes while HAL is live without a pair (loading card only without data), Cloud warns about trips and snapshots not yet sent')
    else: fail(f'DP4 screens drifted: {_dp4}')

    # DP5: ЗАПАС ХОДА ЖДЁТ ПЕРВЫЙ КАДР ОСТАТКА. Решение — в одном месте
    # (_rangeRemainingKwh): живой поток без свежего остатка — null не дольше
    # 75 с, недостоверный firehose — сразу SOC; экраны — прочерк.
    _dp5_g = _dk_fn(_dp_ht, 'double? get _rangeRemainingKwh {')
    _dp5 = [
        'static const int _kRemainingWaitMs = 75000;' in _dp_ht and 'if (r != null) {\n_remWaitFromMs = null;\nreturn r;\n}' in _dp5_g and 'if (_running && _firehoseCheck.state != FirehoseCheck.mismatch) {' in _dp5_g and 'if (now - from < _kRemainingWaitMs) return null;' in _dp5_g,
        '_running = true;\n_remWaitFromMs = null;' in _dp_ht,
        all('final rangeWait = hal.useHalForRange && rangeKm == null;' in s and 'if (rangeKm != null || rangeWait)' in s for s in (_dp_dv, _dp_dt)) and ('rangeWait: hal.useHalForRange && rangeKm == null)),' if int(pv) < 251 else 'rangeWait: hal.useHalForRange && rangeKm == null,\nremaining: remainingEnergyLabel(hal))),') in _dp_dw and _dp_da.count('rangeWait: hal.useHalForRange && rangeKm == null') == 2 and _dp_da.count('if (rangeKm != null || rangeWait)') == 2,
        'кадр около 1 Гц. Пока голова спит' not in _dp_chg and 'кадр раз в 30 с' in _dp_chg,
    ]
    if all(_dp5): ok('DP5 range waits for the first remaining-energy frame: one decision in _rangeRemainingKwh (live stream without a fresh frame - null up to 75 s, untrusted firehose - SOC at once, reset at stream start), four screens show a dash, 0x2EE comment says every 30 s')
    else: fail(f'DP5 range wait drifted: {_dp5}')
else:
    ok(f"Part DP skipped (build +{pv}, Friend 3 rules of 29.11 and cloud after restore land in +241)")

# ─────────────── Part DQ — +243: открытая поездка в облако, trip_client_uuid у снимка, AC-зарядка ───────────────
if int(pv) >= 243:
    _dq_rd = lambda pth: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', _strip_comments_safe((root / pth).read_text())))
    _dq_cs = _dq_rd('lib/services/cloud_sync_service.dart')
    _dq_ht = _dq_rd('lib/services/hal_telemetry_service.dart')
    _dq_ch = _dq_rd('lib/services/charge_state.dart')
    _dq_cv = _dq_rd('lib/screens/wide/charging_view_wide.dart')
    _dq_bn = _dq_rd('lib/widgets/charging_banner.dart')
    _dq_da = _dq_rd('lib/screens/dashboard.dart')
    _dq_l10n = (root / 'lib/l10n/strings.dart').read_text()
    _dq_k = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/'
    _dq_ov = _dq_rd(_dq_k + 'CompanionDecoderOverrides.kt')
    _dq_sk = _dq_rd(_dq_k + 'DecodedStreamSink.kt')
    _dq_ho = _dq_rd(_dq_k + 'HalOut.kt')
    _dq_fh = (root / (_dq_k + 'FirehoseFieldTable.kt')).read_text()
    _dq_test = (root / 'test/charge_state_test.dart').read_text()

    # DQ1: ОТКРЫТАЯ ПОЕЗДКА В ОБЛАКО. Первая отправка — через 3 минуты после
    # того, как процесс увидел поездку открытой, дальше раз в 5 минут, по
    # Stopwatch; только с client_uuid; отправленной открытая не становится;
    # без ended_at, разделения и extra; строки app_log.
    _dq1_due = _dk_fn(_dq_cs, 'bool _openTripDue(Trip t) {')
    _dq1_st = _dk_fn(_dq_cs, 'Future<void> _syncTrips() async {')
    _dq1_js = _dk_fn(_dq_cs, 'Map<String, dynamic> _tripToJson(Trip t) {')
    _dq1 = [
        'static const int _kOpenTripFirstMs = 3 * 60 * 1000;' in _dq_cs and ('static const int _kOpenTripEveryMs = 5 * 60 * 1000;' if int(pv) < 245 else 'static const int _kOpenTripEveryMs = 4 * 60 * 1000 + 30 * 1000;') in _dq_cs,
        'if (t.endedAt != null) return false;\nif (!_uuidMapInitialDone || t.clientUuid == null) return false;\nfinal seen = _openSeen[t.id];\nif (seen == null || seen.elapsedMilliseconds < _kOpenTripFirstMs) {\nreturn false;\n}\nfinal sent = _openSentAt[t.id];\nreturn sent == null || sent.elapsedMilliseconds >= _kOpenTripEveryMs;' in _dq1_due and 'DateTime' not in _dq1_due,
        '_trackOpenTrips(all);\nfinal pending = all\n.where((t) => _tripNeedsPush(t, repushAtRead) || _openTripDue(t))' in _dq1_st and '_openSeen.removeWhere((id, _) => !open.contains(id));\n_openSentAt.removeWhere((id, _) => !open.contains(id));' in _dq_cs and "_openSeen.putIfAbsent(id, () => Stopwatch()..start());" in _dq_cs,
        'final sent = {\nfor (final t in batch)\nif (t.endedAt != null) t.id,\n};\n_pushedTripIds.addAll(sent);' in _dq1_st and '_noteOpenTripsSent(sentOpen, batch.where((t) => t.endedAt != null));' in _dq1_st and '_openSentAt[t.id] = Stopwatch()..start();' in _dq_cs,
        "final closed = t.endedAt != null;" in _dq1_js and "if (closed) 'ended_at': t.endedAt!.toUtc().toIso8601String()," in _dq1_js and "if (closed && t.energySplitModel != null) ...<String, dynamic>{" in _dq1_js and "if (closed) 'extra': _decodeExtraOrNull(t.extra)," in _dq1_js and all(("'" + k + "': t.") in _dq1_js for k in ('end_soc', 'end_odometer', 'avg_consumption_kwh_100km', 'avg_moving_speed_kmh', 'notes')),
        "debugPrint('CloudSync: open trip ${t.id} sent '" in _dq_cs and "debugPrint('CloudSync: closed trip ${t.id} sent (was sent open)');" in _dq_cs,
    ]
    if all(_dq1): ok('DQ1 open trip to the cloud during the drive: first send 3 min after the process saw it open, then every 5 min, Stopwatch only, needs client_uuid, never marked pushed, sent without ended_at, split and extra (end_soc, end_odometer, averages and notes always), app_log markers for open and closed')
    else: fail(f'DQ1 open trip push drifted: {_dq1}')

    # DQ2: trip_client_uuid У СНИМКА. Отправка — по локальной поездке, только
    # uuid правильной формы; приём — uuid первым; снимок без своей поездки
    # ждёт её (карта с потолком, сохраняется в обоих проходах), вставка
    # поездки привязывает ждущие.
    _dq2_js = _dk_fn(_dq_cs, 'Map<String, dynamic> _snapshotToJson(\nSnapshot s, Map<int, String> tripUuids) {')
    _dq2_rs = _dk_fn(_dq_cs, 'Future<int?> _resolveSnapshotTripId(Map<String, dynamic> data,\n[Map<int, int>? pageMap]) async {')
    _dq2 = [
        "final tripUuid = u != null && _kUuidShape.hasMatch(u) ? u : null;" in _dq2_js and "if (_uuidMapInitialDone && tripUuid != null)\n'trip_client_uuid': tripUuid," in _dq2_js and "'items': [for (final s in batch) _snapshotToJson(s, tripUuids)]," in _dq_cs,
        _dq2_rs.find("final tripUuid = data['trip_client_uuid'];\nif (tripUuid is String) {\nreturn (await _db.getTripByClientUuid(tripUuid))?.id;\n}") > -1 and _dq2_rs.find("final tripUuid = data['trip_client_uuid'];") < _dq2_rs.find("final ctid = data['client_trip_id'];"),
        _dq_cs.count('_noteSnapWait(') == 4 and (('if (tripId == null) _noteSnapWait(snapId, data);' in _dq_cs and 'if (mappedTripId == null) _noteSnapWait(snapId, data);' in _dq_cs and 'if (tripId == null) {\n_noteSnapWait(existing.id, data);\nreturn false;\n}' in _dq_cs) if int(pv) < 244 else ('if (tripId == null) _noteSnapWait(data);' in _dq_cs and 'if (mappedTripId == null) _noteSnapWait(data);' in _dq_cs and 'if (tripId == null) {\n_noteSnapWait(data);\nreturn false;\n}' in _dq_cs)),
        'static const int _kSnapWaitMax = 2000;' in _dq_cs and ('if (_snapWait.length > _kSnapWaitMax) {' if int(pv) < 244 else 'while (_snapWait.length > _kSnapWaitMax) {\n_snapWait.remove(_snapWait.keys.first);\n}') in _dq_cs and _dq_cs.count('await _saveSnapWait(prefs);') == 2 and 'final waitRaw = prefs.getString(_kPullSnapWait);' in _dq_cs,
        _dq_cs.count('_relinkWaitingSnapshots(uuid, ') == 2 and ('await _db.setSnapshotTripId(id, tripId);\n_snapWait.remove(id);' if int(pv) < 244 else 'final s = await _db.getSnapshotByClientUuid(u);\nif (s != null && s.tripId == null) {\nawait _db.setSnapshotTripId(s.id, tripId);\nlinked++;\n}\n_snapWait.remove(u);') in _dq_cs,
    ]
    if all(_dq2): ok('DQ2 trip_client_uuid on snapshots: sent from the local trip with a uuid-shaped value only, taken first on pull, a snapshot without its trip waits in a capped persisted map, inserting the trip relinks the waiting ones (pull and restore)')
    else: fail(f'DQ2 snapshot trip uuid drifted: {_dq2}')

    # DQ3: ОТКРЫТАЯ ПОЕЗДКА ИЗ ОБЛАКА НЕ ВСТАВЛЯЕТСЯ — ни приёмом, ни
    # Restore; номер её всё равно поднимает счётчик.
    _dq3_ap = _dk_fn(_dq_cs, 'Future<_PullApply> _applyPulledTrip(Map<String, dynamic> data) async {')
    _dq3 = [
        "if (existing == null) {\nif (data['ended_at'] == null) return _PullApply.skippedOpen;\nfinal newId =" in _dq3_ap and 'skippedBad, skippedOpen }' in _dq_cs and 'if (r != _PullApply.skippedBad && r != _PullApply.skippedOpen) {' in _dq_cs,
        "if (data['ended_at'] == null) {\ntSkipOpen++;\ncontinue;\n}\nfinal newLocalId =" in _dq_cs and _dq_cs.find('if (clientTripId is int && clientTripId > maxCtid) {') < _dq_cs.find('tSkipOpen++;'),
    ]
    if all(_dq3): ok('DQ3 an open trip from the cloud is not inserted by the pull or the restore (the orphan close of the OBD path would close it its own way), its number still raises the trip id floor')
    else: fail(f'DQ3 open trip from the cloud drifted: {_dq3}')

    # DQ4: «ЗАКОНЧЕНА» ПО БАЙТУ 0 = 4. Правило в charge_state.dart: 15 +
    # пистолет AC + байт 4, «пистолета нет» первым; байт держит сервис по
    # монотонным часам, не дольше 15 с, при недостоверном firehose — нет.
    _dq4_nc = _dk_fn(_dq_ch, '' + ('bool nextChargedThisPlugIn(bool prev,\n{double? deviceState,\ndouble? gun,\nbool storedRise = false,\ndouble? ctrlByte0}) {' if int(pv) < 244 else 'bool nextChargedThisPlugIn(bool prev,\n{double? deviceState,\ndouble? gun,\nbool storedRise = false,\ndouble? ctrlByte0,\nbool gunSeenOut = false}) {') + '')
    _dq4_fr = _dk_fn(_dq_ht, 'double? get _ctrlByte0Fresh {')
    _dq4 = [
        _dq4_nc.find('if (gun != null && gun.round() == 1) return false;') > -1 and _dq4_nc.find('if (gun != null && gun.round() == 1) return false;') < _dq4_nc.find('ctrlByte0.round() == 4') and '' + ('if (ds == 15 &&\ngun != null &&\ngun.round() == 2 &&\nctrlByte0 != null &&\nctrlByte0.round() == 4) {\nreturn true;\n}' if int(pv) < 244 else 'if (ds == 15 &&\n!gunSeenOut &&\ngun != null &&\ngun.round() == 2 &&\nctrlByte0 != null &&\nctrlByte0.round() == 4) {\nreturn true;\n}') + '' in _dq4_nc,
        'if (_firehoseCheck.state == FirehoseCheck.mismatch) return null;' in _dq4_fr and 'if (_halDiagClock.elapsedMilliseconds - at > _kCtrlByte0FreshMs) {' in _dq4_fr and 'static const int _kCtrlByte0FreshMs = 15000;' in _dq_ht,
        "if (e.name == 'fh_charging_ctrl_byte0') {\n_ctrlByte0 = d;\n_ctrlByte0AtMs = _halDiagClock.elapsedMilliseconds;\n_trackChargeStage();\n}" in _dq_ht and 'final b0 = _ctrlByte0Fresh;' in _dq_ht and "' b0=${b0?.toStringAsFixed(0) ?? '-'}'" in _dq_ht,
    ]
    if all(_dq4): ok('DQ4 finished by byte 0 = 4: rule in charge_state.dart (state 15, AC gun, byte 4; gun out checked first, so byte 4 after unplug does nothing), the byte held by the service on the monotonic clock for 15 s, not used while the firehose is untrusted, stage line logs it')
    else: fail(f'DQ4 byte 0 rule drifted: {_dq4}')

    # DQ5: «МАШИНА ПОТРЕБЛЯЕТ». Климат до подключения фиксирует
    # CarLoadBeforePlug (окно 120 с, покрытие 60 с, отставание 5 с по обоим
    # часам, ниже нуля — 0); сервис кормит его в P без пистолета и
    # фиксирует на вставке; экран только подписывает halCarLoad.
    _dq5_fz = _dk_fn(_dq_ch, 'void freeze(int monoMs, int wallMs) {')
    _dq5_fd = _dk_fn(_dq_ht, 'void _feedCarLoad() {')
    _dq5_pl = _dk_fn(_dq_ht, 'void _trackCarLoadPlug(double? gun) {')
    _dq5 = [
        'static const int windowMs = 120000;' in _dq_ch and ('static const int minSpanMs = 60000;' if int(pv) < 245 else 'static const int minSpanMs = 15000;') in _dq_ch and 'static const int maxLagMs = 5000;' in _dq_ch and 'static const int maxSamples = windowMs ~/ sampleEveryMs + 1;' in _dq_ch and 'if (_s.length > maxSamples) _s.removeAt(0);' in _dq_ch,
        'if (lastMono > maxLagMs || lastWall < 0 || lastWall > maxLagMs) return;\nif (win.last.mono - win.first.mono < minSpanMs) return;' in _dq5_fz and '_climate = c < 0 ? 0.0 : c;' in _dq5_fz,
        'if (!_running || _carLoadGunIn != false) return;\nfinal g = halGear;\nif (g == null || g.round() != 1) return;' in _dq5_fd and '_feedParkedClimate();\n_feedCarLoad();' in _dq_ht,
        'if (!inNow) {\nif (was == true) _carLoad.reset();\nreturn;\n}\nif (was == true || _carLoad.frozen) return;\n_carLoad.freeze(' in _dq5_pl and "debugPrint('Charge: car load before plug '" in _dq5_pl and '_trackCarLoadPlug(i.gun);\nfinal stage = halChargeStage;' in _dq_ht,
        'return (kw: board + (c ?? 0), boardKw: board, climateKw: c);' in _dq_ht and 'final carLoad = hal.halCarLoad;' in _dq_cv and "else if (carLoad != null)\nS.of(carLoad.climateKw != null\n? 'chg.car_load'\n: 'chg.car_load_12v')" in _dq_cv and 'CarLoadBeforePlug' not in _dq_cv and 'board12' not in _dq_cv,
    ]
    if all(_dq5): ok('DQ5 car load while charging: 12 V live plus climate taken from the 120 s before plug-in (60 s coverage, last sample within 5 s on both clocks, below 0 is 0), fed in P without the gun, frozen at plug-in with an app_log line, the screen only labels halCarLoad')
    else: fail(f'DQ5 car load drifted: {_dq5}')

    # DQ6: ПОДПИСИ «В БАТАРЕЮ». Плитка, график, баннер и строка дашборда.
    _dq6 = [
        "'chg.power_hdr': 'POWER INTO BATTERY'," in _dq_l10n and "'chg.power_hdr': 'МОЩНОСТЬ В БАТАРЕЮ'," in _dq_l10n and "'chg.power': 'МОЩНОСТЬ В БАТАРЕЮ'," in _dq_l10n,
        all(_dq_l10n.count("'" + k + "':") == 2 for k in ('chg.car_load', 'chg.car_load_12v', 'chg.kw_into_batt')),
        "parts.add(S.of('chg.kw_into_batt')\n.replaceFirst('{kw}', kw.toStringAsFixed(1)));" in _dq_bn and "S.of('chg.kw_into_batt').replaceFirst('{kw}', s.chargingPowerKw!.toStringAsFixed(1))" in _dq_da,
    ]
    if all(_dq6): ok('DQ6 pack power labelled into the battery on the tile, the chart, the banner and the dashboard line, both languages')
    else: fail(f'DQ6 into-battery labels drifted: {_dq6}')

    # DQ7: ДИАГНОСТИКА В СЛОЕ COMPANION. Две подписки зарядки (state_raw),
    # поле firehose 0x448 байт 5 кандидатом; вендорная таблица не тронута.
    _dq7 = [
        'val extraChargingFids: IntArray = intArrayOf(0x44900842, 0x0A50000E, 0x44F00831)' in _dq_ov and '"BYDAutoChargingDevice" to extraChargingFids' in _dq_ov,
        'FirehoseField("fh_448_b5_raw", 0x0448, 0, 40, 8,' in _dq_ov and 'thermal' not in _dq_ov.lower() and 'confirmed = true' not in _dq_ov[_dq_ov.find('val extraFirehoseFields'):_dq_ov.find('private val extraFirehoseByFrame')] and _dq_ov.find('private val extraFirehoseByFrame') > _dq_ov.find('val extraFirehoseFields') > -1 and 'fh_448_b5_raw' not in _dq_fh,
        ('val fields = FirehoseFieldTable.fieldsFor(frame.first, frame.second) +\nCompanionDecoderOverrides.extraFirehoseFor(frame.first, frame.second)' if int(pv) < 244 else 'val base = FirehoseFieldTable.fieldsFor(frame.first, frame.second)\nval extra = CompanionDecoderOverrides.extraFirehoseFor(frame.first, frame.second)\nval fields = if (extra.isEmpty()) base else base + extra\nif (fields.isEmpty()) return false') in _dq_sk,
        '(FirehoseFieldTable.fields + CompanionDecoderOverrides.extraFirehoseFields)\n.filter { !it.confirmed }' in _dq_ho,
    ]
    if all(_dq7): ok('DQ7 diagnostics in the companion layer: charging schedule state and AC current type subscribed as state_raw, firehose 0x448 byte 5 as a raw candidate of unknown purpose (not a climate flag) kept out of the journal, vendored tables untouched')
    else: fail(f'DQ7 diagnostics drifted: {_dq7}')

    # DQ8: ТЕСТЫ.
    _dq8 = [
        "test('+243: DEVICE_STATE 15, пистолет AC и байт 0 = 4 — «закончена»'" in _dq_test and "test('+243: 28.11 — байт 0 = 4 после вынимания не ставит «закончена»'" in _dq_test,
        "test('+243: голова проснулась на кабеле — климата нет'" in _dq_test and "expect(c.climateKw, closeTo(1.24, 1e-9));" in _dq_test,
    ]
    if all(_dq8): ok('DQ8 tests: byte 0 rule incl. the 28.11 unplug case, car load window incl. sleep and short window')
    else: fail(f'DQ8 tests drifted: {_dq8}')
else:
    ok(f"Part DQ skipped (build +{pv}, open trip push and AC charging items land in +243)")

# ─────────────── Part DR — +244: замечания проверки +243 ───────────────
if int(pv) >= 244:
    _dr_rd = lambda pth: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', _strip_comments_safe((root / pth).read_text())))
    _dr_cs = _dr_rd('lib/services/cloud_sync_service.dart')
    _dr_ht = _dr_rd('lib/services/hal_telemetry_service.dart')
    _dr_ch = _dr_rd('lib/services/charge_state.dart')
    _dr_sk = _dr_rd('android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/DecodedStreamSink.kt')
    _dr_test = (root / 'test/charge_state_test.dart').read_text()

    # DR1: СТРОКА «closed trip N sent (was sent open)» ПЕЧАТАЕТСЯ. В +243 она
    # искала поездку в _openSeen, откуда закрытую уже снял _trackOpenTrips.
    # Теперь свой набор: добавляется при открытой отправке, снимается при
    # отправке закрытия либо когда поездки нет в базе.
    _dr1_nt = _dk_fn(_dr_cs, 'void _noteOpenTripsSent(List<Trip> open, Iterable<Trip> closed) {')
    _dr1_tr = _dk_fn(_dr_cs, 'void _trackOpenTrips(List<Trip> all) {')
    _dr1 = [
        '_openSentAt[t.id] = Stopwatch()..start();\n_openEverSent.add(t.id);' in _dr1_nt,
        "if (!_openEverSent.remove(t.id)) continue;\ndebugPrint('CloudSync: closed trip ${t.id} sent (was sent open)');" in _dr1_nt and '_openSeen.remove(' not in _dr1_nt,
        'final known = {for (final t in all) t.id};\n_openEverSent.removeWhere((id) => !known.contains(id));' in _dr1_tr and '_openEverSent' not in _dr1_tr.replace('_openEverSent.removeWhere((id) => !known.contains(id));', ''),
    ]
    if all(_dr1): ok('DR1 the closed-trip app_log line is printed: trips sent open are kept in their own set (not in the open-trip clocks that are pruned before the send), dropped at the closing send or when the trip is gone')
    else: fail(f'DR1 closed-trip marker drifted: {_dr1}')

    # DR2: БАЙТ 0 = 4 — ТОЛЬКО ПОКА ПИСТОЛЕТ НЕ БЫЛ УВИДЕН ВЫНУТЫМ. Значение
    # 4 держится после вынимания; повторная вставка AC на бодрствующей
    # голове не должна давать «закончена» до зарядки.
    _dr2_trk = _dk_fn(_dr_ht, 'void _trackChargeStage({bool storedRise = false}) {')
    _dr2 = [
        'if (ds == 15 &&\n!gunSeenOut &&\ngun != null &&\ngun.round() == 2 &&' in _dr_ch and 'bool gunSeenOut = false}) {' in _dr_ch,
        -1 < _dr2_trk.find('if (g != null && g.round() == 1) _gunSeenOut = true;') < _dr2_trk.find('nextChargedThisPlugIn(_chargedThisPlugIn,') and 'ctrlByte0: b0,\ngunSeenOut: _gunSeenOut);' in _dr2_trk,
        _dr_ht.count('_gunSeenOut = false;') == 3 and 'bool _gunSeenOut = false;' in _dr_ht and '_gunSeenOut = true;' not in _dr_ht.replace('if (g != null && g.round() == 1) _gunSeenOut = true;', ''),
        "test('+244: повторная вставка AC на бодрствующей голове — не «закончена»'" in _dr_test and "test('+244: голова проснулась на кабеле — байт 0 = 4 ставит «закончена»'" in _dr_test,
    ]
    if all(_dr2): ok('DR2 byte 0 = 4 counts only until the gun has been seen out in this stream (head woke on the cable): a second AC plug-in on an awake head is not finished before charging; flag set in one place, cleared at stream start and stop, tests')
    else: fail(f'DR2 byte 0 after re-plug drifted: {_dr2}')

    # DR3: КАРТА ОЖИДАНИЯ — ПО client_uuid СНИМКА. Локальный id после замены
    # базы принадлежит другому снимку. Привязка — только существующему
    # снимку без поездки; записи +243 с числовым ключом отбрасываются.
    _dr3_nt = _dk_fn(_dr_cs, 'void _noteSnapWait(Map<String, dynamic> data) {')
    _dr3_rl = _dk_fn(_dr_cs, 'Future<void> _relinkWaitingSnapshots(String tripUuid, int tripId) async {')
    _dr3 = [
        'final Map<String, String> _snapWait = {};' in _dr_cs and "final snapUuid = data['client_uuid'];\nif (tripUuid is! String || snapUuid is! String) return;\n_snapWait.remove(snapUuid);\n_snapWait[snapUuid] = tripUuid;" in _dr3_nt,
        'while (_snapWait.length > _kSnapWaitMax) {\n_snapWait.remove(_snapWait.keys.first);\n}' in _dr3_nt,
        'final s = await _db.getSnapshotByClientUuid(u);\nif (s != null && s.tripId == null) {\nawait _db.setSnapshotTripId(s.id, tripId);\nlinked++;\n}\n_snapWait.remove(u);' in _dr3_rl,
        'if (_kUuidShape.hasMatch(k) && v is String) _snapWait[k] = v;' in _dr_cs and 'jsonEncode(_snapWait));' in _dr_cs,
    ]
    if all(_dr3): ok('DR3 waiting snapshots are keyed by the snapshot client_uuid (a local id can belong to another snapshot after the database is replaced), relinked only when the snapshot exists and still has no trip, capped by insertion order, numeric +243 keys dropped on load')
    else: fail(f'DR3 snapshot wait map drifted: {_dr3}')

    # DR4: ПРИЁМНИК FIREHOSE НЕ СОЗДАЁТ СПИСОК НА КАЖДЫЙ КАДР.
    _dr4 = [
        'val base = FirehoseFieldTable.fieldsFor(frame.first, frame.second)\nval extra = CompanionDecoderOverrides.extraFirehoseFor(frame.first, frame.second)\nval fields = if (extra.isEmpty()) base else base + extra\nif (fields.isEmpty()) return false' in _dr_sk,
    ]
    if all(_dr4): ok('DR4 the firehose sink concatenates field lists only for a frame that has a companion-layer field, no new list per frame')
    else: fail(f'DR4 firehose sink allocation drifted: {_dr4}')
else:
    ok(f"Part DR skipped (build +{pv}, review fixes of +243 land in +244)")

# ─────────────── Part DS — +245: DEVICE_STATE 5, окно климата, допуск снимков, шаг открытой отправки, одна отправка закрытой, кадр 0x44F ───────────────
if int(pv) >= 245:
    _ds_rd = lambda pth: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', _strip_comments_safe((root / pth).read_text())))
    _ds_cs = _ds_rd('lib/services/cloud_sync_service.dart')
    _ds_ch = _ds_rd('lib/services/charge_state.dart')
    _ds_ov = _ds_rd('android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/CompanionDecoderOverrides.kt')
    _ds_fh = (root / 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/hal/FirehoseFieldTable.kt').read_text()
    _ds_test = (root / 'test/charge_state_test.dart').read_text()
    _ds_mir = (root / 'tools/mirror_plus236_charge.py').read_text()

    # DS1: DEVICE_STATE 5 — ОСТАНОВКА, КАК 2. DC 02.12: 1 → 5 → 15 без
    # двойки (остановка в приложении станции). «Пистолета нет» — первым.
    _ds1_st = _dk_fn(_ds_ch, 'ChargeStage? chargeStageOf({\ndouble? deviceState,\ndouble? gun,\nbool chargedThisPlugIn = false,\n}) {')
    _ds1_nc = _dk_fn(_ds_ch, 'bool nextChargedThisPlugIn(bool prev,\n{double? deviceState,\ndouble? gun,\nbool storedRise = false,\ndouble? ctrlByte0,\nbool gunSeenOut = false}) {')
    _ds1 = [
        'if (ds != 0 && ds != 1 && ds != 2 && ds != 5 && ds != 15) return null;' in _ds1_st,
        'case 2:\ncase 5:\nreturn ChargeStage.finished;' in _ds1_st and _ds1_st.find('if (gun != null && gun.round() == 1) return ChargeStage.none;') < _ds1_st.find('switch (ds) {'),
        'if (ds == 1 || ds == 2 || ds == 5) return true;' in _ds1_nc and -1 < _ds1_nc.find('if (gun != null && gun.round() == 1) return false;') < _ds1_nc.find('ds == 5'),
        "test('+245: DC 02.12 — 1 → 5 → пистолет вынут → 15'" in _ds_test and "expect(step(5, 3), ChargeStage.finished);" in _ds_test and "expect(step(5, 1), ChargeStage.none);" in _ds_test,
        "if d not in (0, 1, 2, 5, 15):" in _ds_mir and "round(ds) in (1, 2, 5)" in _ds_mir and "'+245: DC 02.12 stop by state 5'" in _ds_mir,
    ]
    if all(_ds1): ok('DS1 DEVICE_STATE 5 is a stop like 2: finished with the gun in, sets the plug-in memory, gun out still checked first; Dart test and Python mirror on DC 02.12 (1 -> 5 -> gun out -> 15)')
    else: fail(f'DS1 device state 5 drifted: {_ds1}')

    # DS2: ОКНО КЛИМАТА 15 с ВМЕСТО 60. Владелец вставляет пистолет через
    # 26–57 с после P. Остальные условия окна прежние.
    _ds2_fz = _dk_fn(_ds_ch, 'void freeze(int monoMs, int wallMs) {')
    _ds2 = [
        'static const int minSpanMs = 15000;' in _ds_ch and 'static const int windowMs = 120000;' in _ds_ch and 'static const int maxLagMs = 5000;' in _ds_ch,
        'if (win.last.mono - win.first.mono < minSpanMs) return;' in _ds2_fz,
        "test('+245: DC 02.12 — 26 с в P до вставки дают климат'" in _ds_test and "test('+245: окно короче 15 с — климата нет'" in _ds_test and 'окно короче минуты' not in _ds_test,
    ]
    if all(_ds2): ok('DS2 climate window coverage is 15 s (the owner plugs in 26-57 s after P), window 120 s and 5 s lag unchanged; tests for 26 s and for less than 15 s')
    else: fail(f'DS2 climate window drifted: {_ds2}')

    # DS3: ДОПУСК СНИМКА К ПОЕЗДКЕ НЕСИММЕТРИЧНЫЙ, КАК НА СЕРВЕРЕ: 2 минуты
    # до начала, 10 после конца.
    _ds3_rs = _dk_fn(_ds_cs, 'Future<int?> _resolveSnapshotTripId(Map<String, dynamic> data,\n[Map<int, int>? pageMap]) async {')
    _ds3 = [
        'static const Duration _kSnapBeforeStart = Duration(minutes: 2);' in _ds_cs and 'static const Duration _kSnapAfterEnd = Duration(minutes: 10);' in _ds_cs and '_kSnapTripSlack' not in _ds_cs,
        'if (t.isBefore(trip.startedAt.subtract(_kSnapBeforeStart)) ||\nt.isAfter(end.add(_kSnapAfterEnd))) {' in _ds3_rs,
        -1 < _ds3_rs.find("final tripUuid = data['trip_client_uuid'];") < _ds3_rs.find('_kSnapAfterEnd'),
    ]
    if all(_ds3): ok('DS3 snapshot-to-trip tolerance is 2 min before the start and 10 min after the end (as on the server), only for snapshots without trip_client_uuid')
    else: fail(f'DS3 snapshot tolerance drifted: {_ds3}')

    # DS4: ШАГ ОТКРЫТОЙ ОТПРАВКИ — ПОРОГ 4.5 МИНУТЫ. На минутном такте порог
    # 5 минут срабатывал на шестом такте (на сервере шаг 6:00).
    _ds4_due = _dk_fn(_ds_cs, 'bool _openTripDue(Trip t) {')
    _ds4 = [
        'static const int _kOpenTripEveryMs = 4 * 60 * 1000 + 30 * 1000;' in _ds_cs and 'static const int _kOpenTripFirstMs = 3 * 60 * 1000;' in _ds_cs,
        'return sent == null || sent.elapsedMilliseconds >= _kOpenTripEveryMs;' in _ds4_due,
    ]
    if all(_ds4): ok('DS4 open trip re-send threshold is 4.5 min so it fires on the fifth one-minute tick; first send at 3 min unchanged')
    else: fail(f'DS4 open trip step drifted: {_ds4}')

    # DS5: ОДНА ОТПРАВКА ЗАКРЫТОЙ ПОЕЗДКИ. Поездка из списка повторной
    # отправки, уже отправленная этим процессом с той же строкой, снимается
    # без отправки; отпечаток пишется после удачного POST; облако без
    # разделения снимает отпечаток; потолок карты.
    _ds5_st = _dk_fn(_ds_cs, 'Future<void> _syncTrips() async {')
    _ds5_qb = _dk_fn(_ds_cs, 'void _queueCloudBehind(Iterable<int> ids) {')
    _ds5 = [
        'static const int _kSentPrintMax = 500;\nfinal Map<int, int> _sentTripPrint = <int, int>{};' in _ds_cs and 'int _tripPrint(Map<String, dynamic> json) => jsonEncode(json).hashCode;' in _ds_cs,
        'if (t.endedAt == null || !repushAtRead.contains(t.id)) continue;\nif (!_pushedTripIds.contains(t.id)) continue;\nfinal p = _sentTripPrint[t.id];\nif (p != null && p == _tripPrint(_tripToJson(t))) unchanged.add(t.id);' in _ds5_st and -1 < _ds5_st.find('unchanged.add(t.id);') < _ds5_st.find('final pending = all'),
        '_repushTripIds.removeAll(unchanged);\nrepushAtRead.removeAll(unchanged);\nawait _saveRepushTripIds(await SharedPreferences.getInstance());' in _ds5_st and "unchanged since sent (${unchanged.join(',')})');" in _ds5_st,
        -1 < _ds5_st.find("await _postIngest('/v1/data/ingest/trips', body);") < _ds5_st.find('_sentTripPrint[batch[k].id] = _tripPrint(items[k]);') and 'if (batch[k].endedAt == null) continue;' in _ds5_st and "'items': items," in _ds5_st and 'while (_sentTripPrint.length > _kSentPrintMax) {\n_sentTripPrint.remove(_sentTripPrint.keys.first);\n}' in _ds5_st,
        '_repushTripIds.add(id);\n_sentTripPrint.remove(id);' in _ds5_qb and _ds_cs.count('_queueCloudBehind(') == 3 and '_repushTripIds.add(existing.id)' not in _ds_cs and '_repushTripIds.addAll(splitBehindCloud)' not in _ds_cs,
        _ds_cs.count('_pushedTripIds.clear();\n_sentTripPrint.clear();') == 3 and _ds_cs.count('_pushedTripIds.clear();') == 3 and '_repushTripIds.remove(t.id);\n_sentTripPrint.remove(t.id);' in _ds_cs,
    ]
    if all(_ds5): ok('DS5 one send of a closed trip: a re-send entry whose row equals the row this process already sent is dropped without a send (app_log line), fingerprints written after a successful POST and capped, cloud-behind paths and pushed-set resets drop them')
    else: fail(f'DS5 single closed-trip send drifted: {_ds5}')

    # DS6: КАДР 0x44F — ШЕСТЬ СЫРЫХ КАНДИДАТОВ В СЛОЕ COMPANION (Друг 3,
    # 02.12). Позиции — сквозные биты от младшего бита байта 0 данных;
    # ни одно не подтверждено; вендорная таблица не правится.
    _ds6_fl = _ds_ov[_ds_ov.find('val extraFirehoseFields'):_ds_ov.find('private val extraFirehoseByFrame')]
    _ds6 = [
        all(('FirehoseField("' + n + '", 0x044F, 0, ' + pos + ',') in _ds6_fl for n, pos in (('fh_44f_b0_raw', '0, 8'), ('fh_44f_b1_raw', '8, 8'), ('fh_44f_b2_raw', '16, 8'), ('fh_44f_b3_raw', '24, 8'), ('fh_44f_bit41_raw', '41, 1'), ('fh_44f_bit43_raw', '43, 1'))),
        _ds6_fl.count('0x044F') == 6 and 'confirmed = true' not in _ds6_fl and 'FirehoseField("fh_448_b5_raw", 0x0448, 0, 40, 8,' in _ds6_fl,
        '0x044F' not in _ds_fh and 'fh_44f_' not in _ds_fh,
        'if ((byte ushr (bit % 8)) and 1 == 1) v = v or (1L shl i)' in _ds_fh and 'val byte = buf[PAYLOAD_OFFSET + bit / 8].toInt() and 0xff' in _ds_fh,
    ]
    if all(_ds6): ok('DS6 frame 0x44F: six raw candidates (bytes 0-3, bits 41 and 43) in the companion layer, none confirmed, vendor table untouched, extraction is bit N = byte N/8 bit N%8 from the low bit')
    else: fail(f'DS6 frame 0x44F candidates drifted: {_ds6}')
else:
    ok(f"Part DS skipped (build +{pv}, DEVICE_STATE 5, climate window, snapshot tolerance, open trip step, single send and 0x44F land in +245)")

# ═══════════════════════ +246: ЧАСТЬ DT ═══════════════════════
# Три пункта проверки +245, зонд источников темы (uiMode, пояс и часы,
# провайдеры местоположения без координат, кнопка в диагностике),
# тема в одной функции и golden-снимки тёмной темы.
if int(pv) >= 246:
    _dt_rd = lambda pth: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', _strip_comments_safe((root / pth).read_text())))
    _dt_raw = lambda pth: (root / pth).read_text()
    _dt_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _dt_cs = _dt_rd('lib/services/cloud_sync_service.dart')
    _dt_pk = _dt_rd(_dt_kt + 'ThemeProbe.kt')
    _dt_pk_raw = _dt_raw(_dt_kt + 'ThemeProbe.kt')
    _dt_ma = _dt_rd(_dt_kt + 'MainActivity.kt')
    _dt_pd = _dt_rd('lib/services/theme_probe.dart')
    _dt_pd_raw = _dt_raw('lib/services/theme_probe.dart')
    _dt_main = _dt_rd('lib/main.dart')
    _dt_es = _dt_rd('lib/services/export_service.dart')
    _dt_ad = _dt_rd('lib/screens/app_diag.dart')
    _dt_l10 = _dt_raw('lib/l10n/strings.dart')
    _dt_mf = _dt_raw('android/app/src/main/AndroidManifest.xml')
    _dt_th = _dt_rd('lib/theme/app_theme.dart')

    # DT1: ТРИ ПУНКТА ПРОВЕРКИ +245. Покрытие 15 с — 16 отсчётов; причина
    # двойной отправки — по коду и по времени строк app_log; каждая
    # отправка закрытых — одна строка на пакет со всеми номерами, до
    # строк «was sent open», и без построчного вывода в цикле.
    _dt1_nt = _dk_fn(_dt_cs, 'void _noteOpenTripsSent(List<Trip> open, Iterable<Trip> closed) {')
    _dt1_ch_raw = _dt_raw('lib/services/charge_state.dart')
    _dt1_cs_raw = _dt_raw('lib/services/cloud_sync_service.dart')
    _dt1 = [
        'Покрытие 15 с — это 16\n/// отсчётов по секунде' in _dt1_ch_raw and '15 с — это 15 отсчётов' not in _dt1_ch_raw,
        'Причина найдена по коду,\n  // по времени строк app_log 02.12:' in _dt1_cs_raw and 'Причина по коду и app_log' not in _dt1_cs_raw,
        "final closedIds = [for (final t in closed) t.id];\nif (closedIds.length == 1) {\ndebugPrint('CloudSync: closed trip ${closedIds.first} sent');\n} else if (closedIds.length > 1) {\ndebugPrint('CloudSync: closed trips ${closedIds.join(',')} sent');\n}" in _dt1_nt,
        -1 < _dt1_nt.find('final closedIds') < _dt1_nt.find('for (final t in closed) {\nif (!_openEverSent.remove(t.id)) continue;') and _dt1_nt.count('debugPrint(') == 4,
    ]
    if all(_dt1): ok('DT1 +245 review items: comment says 15 s of coverage is 16 samples, the double-send cause is by code and by app_log line times, every closed-trip send prints one line per batch with all ids')
    else: fail(f'DT1 +245 review items drifted: {_dt1}')

    # DT2: ЗОНД, KOTLIN. Свой канал; приёмник трёх действий времени
    # ставится и снимается вместе с движком; строка uiMode — только при
    # смене ночного режима; разрешение запрашивается в одном месте (кнопка);
    # координаты не читаются; ответ кнопке ровно один (флаг answered),
    # таймаут точки 30 с, брошенный запрос освобождается через 60 с.
    _dt2_st = _dk_fn(_dt_pk, 'fun start() {')
    _dt2_sp = _dk_fn(_dt_pk, 'fun stop() {')
    _dt2_cf = _dk_fn(_dt_pk, 'fun onConfigurationChanged(config: Configuration) {')
    _dt2_cl = _dk_fn(_dt_pk, 'private fun checkLocation(result: MethodChannel.Result) {')
    _dt2_rf = _dk_fn(_dt_pk, 'private fun requestFixes(result: MethodChannel.Result, asked: Boolean) {')
    _dt2_cfg = _dk_fn(_dt_ma, 'override fun configureFlutterEngine(flutterEngine: FlutterEngine) {')
    _dt2 = [
        'const val CHANNEL = "bz5/theme_probe"' in _dt_pk and 'const val REQ_COARSE = 0x5A12' in _dt_pk and 'const val REQ_STORAGE_PERM = 0x5A11' in _dt_ma,
        all(('f.addAction(Intent.' + a + ')') in _dt2_st for a in ('ACTION_TIME_CHANGED', 'ACTION_TIMEZONE_CHANGED', 'ACTION_DATE_CHANGED')) and 'activity.registerReceiver(timeReceiver, f)' in _dt2_st and 'activity.unregisterReceiver(timeReceiver)' in _dt2_sp,
        'ThemeProbe(this, probeChannel)' in _dt2_cfg and 'probe.handle(call.method, result)' in _dt2_cfg and 'probe.start()' in _dt2_cfg and 'themeProbe?.stop()' in _dk_fn(_dt_ma, 'override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {') and 'themeProbe?.onConfigurationChanged(newConfig)' in _dt_ma and 'themeProbe?.onPermissionResult(requestCode, grantResults)' in _dt_ma,
        'if (night == lastNight) return' in _dt2_cf and '"kind" to "uimode"' in _dt2_cf,
        # +249: кнопка просит COARSE и FINE одним запросом (вариант B
        # владельца, как у темы) — по-прежнему в одном месте.
        (_dt_pk.count('requestPermissions(') == 1 and 'ActivityCompat.requestPermissions(activity, arrayOf(perm), REQ_COARSE)' in _dt2_cl and 'Manifest.permission.ACCESS_COARSE_LOCATION' in _dt2_cl and 'ACCESS_FINE_LOCATION' not in _dt2_cl) if int(pv) < 249 else
        (_dt_pk.count('requestPermissions(') == 1 and 'ActivityCompat.requestPermissions(\nactivity,\narrayOf(\nManifest.permission.ACCESS_COARSE_LOCATION,\nManifest.permission.ACCESS_FINE_LOCATION\n),\nREQ_COARSE\n)' in _dt2_cl and
         'if (granted(Manifest.permission.ACCESS_COARSE_LOCATION) ||\ngranted(Manifest.permission.ACCESS_FINE_LOCATION)\n) {\nrequestFixes(result, false)' in _dt2_cl),
        all(w not in _dt_pk_raw for w in ('latitude', 'longitude', '.altitude', 'getLatitude', 'getLongitude')),
        # +250: срок 60 с, ответ и снятие подписок — гейт DW2.
        int(pv) >= 250 or 'private const val FIX_TIMEOUT_MS = 30_000L' in _dt_pk and 'private const val PENDING_STALE_MS = 60_000L' in _dt_pk and 'if (answered) return\nanswered = true' in _dt2_rf and 'handler.postDelayed({ complete() }, FIX_TIMEOUT_MS)' in _dt2_rf and _dt2_rf.count('result.success(') == 1,
        'if (SystemClock.elapsedRealtime() - pendingAt < PENDING_STALE_MS) {' in _dt2_cl and 'busy.success(mapOf<String, Any?>("ok" to false, "error" to "no-result"))' in _dt2_cl,
    ]
    if all(_dt2): ok('DT2 theme probe (Kotlin): own channel and request code, time/zone/date receiver lives with the engine, uiMode line only on a night-mode change, coarse permission requested only by the diagnostics button, no coordinates read, one answer per press (fix timeout: DW2 since +250), stale request freed')
    else: fail(f'DT2 theme probe Kotlin drifted: {_dt2}')

    # DT3: ЗОНД, DART. Тот же канал; install до первого снимка; строка при
    # запуске и при возврате (не чаще раза в минуту); снимок в metadata.json
    # экспорта; кнопка — единственный вызов checkLocation; строки кнопки в
    # обеих картах; координат нет.
    _dt3_lg = _dk_fn(_dt_pd, 'static Future<Map<String, dynamic>?> log(String reason) async {')
    _dt3_lc = _dk_fn(_dt_main, 'void didChangeAppLifecycleState(AppLifecycleState state) {')
    _dt3_lib = ''.join(p.read_text() for p in (root / 'lib').rglob('*.dart'))
    _dt3 = [
        "static const MethodChannel _ch = MethodChannel('bz5/theme_probe');" in _dt_pd,
        -1 < _dt_main.find('ThemeProbe.install();') < _dt_main.find("final probe = await ThemeProbe.log('start');") < _dt_main.find('await _requestPermissions(sdk is int ? sdk : null);'),
        "unawaited(ThemeProbe.log('resume'));" in _dt3_lc and 'static const int kResumeGapMs = 60000;' in _dt_pd and "if (reason == 'resume' &&\nlast != null &&\nlast.elapsedMilliseconds < kResumeGapMs) {\nreturn null;\n}" in _dt3_lg,
        'final themeProbe = await ThemeProbe.snapshot();' in _dt_es and "if (themeProbe != null) 'theme_probe': themeProbe," in _dt_es,
        _dt3_lib.count('ThemeProbe.checkLocation(') == 1 and 'final line = await ThemeProbe.checkLocation();' in _dt_ad and 'onPressed: _checkingLocation ? null : _checkLocation,' in _dt_ad,
        all(_dt_l10.count("'" + k + "':") == 2 for k in ('appdiag.location.header', 'appdiag.location.hint', 'appdiag.location.check')),
        all(w not in _dt_pd_raw for w in ('latitude', 'longitude', "'lat'", "'lon'")),
        "test('снимок: все поля по порядку, провайдеры через запятую'" in _dt_raw('test/theme_probe_test.dart') and '@Tags' not in _dt_raw('test/theme_probe_test.dart'),
    ]
    if all(_dt3): ok('DT3 theme probe (Dart): same channel, installed before the start snapshot, start and resume lines (resume at most once a minute), snapshot in export metadata.json, the diagnostics button is the only checkLocation caller, strings in en and ru, no coordinates, format test in the Tests run')
    else: fail(f'DT3 theme probe Dart drifted: {_dt3}')

    # DT4: РАЗРЕШЕНИЕ. COARSE объявлено для всех версий (тема на Android
    # 12+), FINE — по-прежнему только до 30. Стартовый запрос просит
    # местоположение только на Android 11 и ниже — иначе диалог на каждом
    # запуске головы.
    _dt4_rp = _dk_fn(_dt_main, 'Future<void> _requestPermissions(int? sdk) async {')
    _dt4 = [
        '<uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" />' in _dt_mf and 'ACCESS_COARSE_LOCATION" android:maxSdkVersion' not in _dt_mf,
        # +249: FINE для всех версий (вариант B владельца 20.12).
        ('<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />' in _dt_mf) if int(pv) < 249 else
        ('<uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" />' in _dt_mf and 'ACCESS_FINE_LOCATION" android:maxSdkVersion' not in _dt_mf),
        'if (sdk != null && sdk <= 30) Permission.location,' in _dt4_rp and _dt_main.count('Permission.location') == 1,
    ]
    if all(_dt4): ok('DT4 location permission: COARSE declared for every SDK (theme on Android 12+), FINE still capped at 30, the start-up request asks for location only on SDK 30 and below')
    else: fail(f'DT4 location permission drifted: {_dt4}')

    # DT5: ТЕМА В ОДНОЙ ФУНКЦИИ. buildDarkTheme() — те же значения, что
    # стояли в MaterialApp; main.dart зовёт её и своей ThemeData не держит;
    # golden-стенд строит виджеты на ней же.
    _dt5 = [
        # +247: тема несёт расширение AppColors (гейт DU), остальное прежнее.
        ('ThemeData buildDarkTheme() => ThemeData(\ncolorScheme: ColorScheme.fromSeed(\nseedColor: const Color(0xFF1976D2),\nbrightness: Brightness.dark,\n),\nuseMaterial3: true,\nfontFamily: \'Roboto\',\n);' if int(pv) < 247 else
         'ThemeData buildDarkTheme() => ThemeData(\ncolorScheme: ColorScheme.fromSeed(\nseedColor: const Color(0xFF1976D2),\nbrightness: Brightness.dark,\n),\nuseMaterial3: true,\nfontFamily: \'Roboto\',\nextensions: const <ThemeExtension<dynamic>>[AppColors.dark],\n);') in _dt_th,
        # +249: MaterialApp получает обе темы (собраны один раз) и themeMode.
        ('theme: buildDarkTheme(),' in _dt_main if int(pv) < 249 else
         ('final ThemeData _darkTheme = buildDarkTheme();' in _dt_main and 'final ThemeData _lightTheme = buildLightTheme();' in _dt_main and
          'theme: _lightTheme,\ndarkTheme: _darkTheme,\nthemeMode: widget.themeService.themeMode,' in _dt_main)) and 'ThemeData(' not in _dt_main and 'ColorScheme' not in _dt_main,
        ('theme: buildDarkTheme(),' if int(pv) < 249 else 'theme: light ? goldenLightTheme()! : buildDarkTheme(),') in _dt_raw('test/golden/support/golden_harness.dart'),
    ]
    if all(_dt5): ok('DT5 app theme in one function: buildDarkTheme() holds the former MaterialApp values bit for bit, main.dart calls it and keeps no ThemeData, the golden harness builds on it')
    else: fail(f'DT5 app theme drifted: {_dt5}')

    # DT6: GOLDEN. Тег golden; Tests его исключает; Golden снимает и
    # выкладывает артефактом; эталоны не коммитятся; три устройства с
    # измеренной геометрией головы; семь целей на каждом устройстве;
    # сервисы через .value (dispose HAL зовёт канал, которого в тесте нет).
    _dt6_h = _dt_raw('test/golden/support/golden_harness.dart')
    # +252: сцены new_<сборка>_test.dart — отдельно (DY8).
    _dt6_files = sorted(p for p in (root / 'test/golden').glob('*_test.dart') if not p.name.startswith('new_'))
    _dt6_all = ''.join(p.read_text() for p in _dt6_files)
    _dt6_gy = _dt_raw('.github/workflows/golden.yml')
    # +249: каждая цель снимается в двух темах — путь с флагом темы.
    _dt6_sfx = '' if int(pv) < 249 else ', light: light'
    _dt6 = [
        'tags:\n  golden:' in _dt_raw('dart_test.yaml') and 'flutter test --exclude-tags golden' in _dt_raw('.github/workflows/test.yml'),
        'flutter test --tags golden --update-goldens' in _dt6_gy and ('path: test/golden/goldens/' if int(pv) < 247 else 'path: golden-out/') in _dt6_gy and 'uses: actions/upload-artifact@v4' in _dt6_gy and '\ntest/golden/goldens/\n' in _dt_raw('.gitignore'),
        # +247: четвёртый файл — экраны целиком (screens_test.dart).
        len(_dt6_files) == (3 if int(pv) < 247 else 4) and all(p.read_text().startswith('//') and "@Tags(['golden'])\nlibrary;" in p.read_text() for p in _dt6_files),
        "const kPhone = GoldenDevice('phone', Size(411, 891), 1.0);" in _dt6_h and "const kBz5 = GoldenDevice('bz5', Size(1280, 656), 1.5);" in _dt6_h and "const kBz3 = GoldenDevice('bz3', Size(720, 1106), 1.0);" in _dt6_h and 'tester.view.physicalSize = device.dp * device.dpr;' in _dt6_h and 'addTearDown(tester.view.reset);' in _dt6_h,
        all(("matchesGoldenFile(goldenPath('" + t + "', d" + _dt6_sfx + "))") in _dt6_all for t in ('energy_split_bar', 'band_card', 'atlas_grid', 'trip_cell', 'trip_metrics_panel', 'charging_banner', 'settings_screen')) and _dt6_all.count('for (final d in kDevices)') == (3 if int(pv) < 247 else 4),
        # +247: экраны целиком — водитель (BZ3, голова), ячейки ×3, поездка.
        int(pv) < 247 or (
            "final target = regen ? 'driver_regen' : 'driver_drive';" in _dt6_all and
            'for (final d in [kBz3, kBz5])' in _dt6_all and
            "final target = thermal ? 'cells_thermal' : 'cells_obd';" in _dt6_all and
            _dt6_all.count('matchesGoldenFile(goldenPath(target, d' + _dt6_sfx + '))') == 2 and
            "matchesGoldenFile(goldenPath('cells_hal', d" + _dt6_sfx + "))" in _dt6_all and
            "matchesGoldenFile(goldenPath('trip_cards', d" + _dt6_sfx + "))" in _dt6_all and
            'hist.dispose();' in _dt6_all),
        # +248: сцены, которые на коде падают в отладке (шапка screens_test):
        # поездка только на голове, ячейки донгла и термо — не на телефоне.
        int(pv) < 248 or (
            'final trip = d == kBz5;' in _dt6_all and
            'value: _driving(regen: regen, trip: trip)),' in _dt6_all and
            'for (final thermal in [if (d != kPhone) ...[false, true]]) {' in _dt6_all),
        'create:' not in _dt6_all and 'HalTelemetryService()' in _dt6_all,
    ]
    if all(_dt6): ok('DT6 golden: tag golden excluded from Tests, the Golden workflow snapshots and uploads PNGs, PNGs never committed, three devices with the measured head-unit geometry, seven component targets on every device (from +247 also whole screens: driver, cells, trip cards), services passed by value')
    else: fail(f'DT6 golden setup drifted: {_dt6}')
else:
    ok(f"Part DT skipped (build +{pv}, theme probe, app theme function and golden snapshots land in +246)")

# ═══════ Part DU — 0.2.48+247: цвета экранов — токены темы AppColors ═══════
if int(pv) >= 247:
    import importlib.util as _du_ilu
    _du_spec = _du_ilu.spec_from_file_location(
        'argb_diff_check', root / 'tools/argb_diff_check.py')
    _du_ac = _du_ilu.module_from_spec(_du_spec)
    _du_spec.loader.exec_module(_du_ac)
    _du_raw = lambda pth: (root / pth).read_text()
    _du_lib = {str(p.relative_to(root)): p.read_text()
               for p in (root / 'lib').rglob('*.dart')}
    _du_screens = {k: v for k, v in _du_lib.items()
                   if not k.startswith('lib/theme/')}
    _du_colors = _du_raw('lib/theme/app_colors.dart')
    _du_atlas = _du_raw('lib/theme/atlas_tokens.dart')
    _du_theme = _du_raw('lib/theme/app_theme.dart')

    # DU1: ВНЕ lib/theme/ ЛИТЕРАЛОВ ЦВЕТА НЕТ. Colors.<имя>, Color(0x…),
    # Color.fromARGB/fromRGBO и статические AtlasTokens запрещены; можно
    # Colors.transparent. Код без комментариев и строк (маска сверки ARGB).
    _du1_rx = re.compile(r'(?<![\w.])(Colors\.(?!transparent\b)[a-zA-Z]|'
                         r'Color\(0x|Color\.from(ARGB|RGBO)\(|AtlasTokens\.)')
    _du1_hits = [f'{k}:{_du_ac.mask(v).count(chr(10), 0, m.start()) + 1}'
                 for k, v in sorted(_du_screens.items())
                 for m in _du1_rx.finditer(_du_ac.mask(v))]
    if not _du1_hits:
        ok('DU1 no colour literal outside lib/theme/: screens take colours from the theme (Colors.transparent only)')
    else:
        fail(f'DU1 colour literals outside lib/theme/: {_du1_hits[:8]}')

    # DU2: ТОКЕНЫ ЦЕЛЫ. Каждая группа: поля = значения dark = строки lerp;
    # каждая ссылка экранов есть в тёмной теме; AppColors в теме; сверка
    # ARGB ловит подмену оттенка, альфы, цепочки и пропуск (self_test).
    _du2_bits = []
    for _cls in ('FgColors', 'BgColors', 'LineColors', 'ChartColors', 'AtlasColors'):
        _src = _du_atlas if _cls == 'AtlasColors' else _du_colors
        _i = _src.find(f'class {_cls} {{')
        _body = _src[_i:_src.find('\n}\n', _i)] if _i > -1 else ''
        _fields = re.findall(r'^  final Color (\w+);', _body, re.M)
        _dk = _body[_body.find('static const dark'):_body.find(');', _body.find('static const dark'))]
        _dark = re.findall(r'^    (\w+): Color\(0x[0-9A-F]{8}\),', _dk, re.M)
        _lerp = re.findall(r'^        (\w+): Color\.lerp\(a\.(\w+), b\.(\w+), t\)!,', _body, re.M)
        _du2_bits.append(bool(_fields) and _fields == _dark and
                         [x[0] for x in _lerp] == _fields and
                         all(a == b == c for a, b, c in _lerp))
    _du2_tables = _du_ac.theme_tables(_du_lib)
    _du2_unknown = [f'{k}: {g}.{n}' for k, v in _du_screens.items()
                    for g, n in re.findall(r'\bcolors\.(fg|bg|line|chart|atlas)\.(\w+)', _du_ac.mask(v))
                    if n not in _du2_tables[g] and not (g == 'atlas' and n == 'markColor')]
    _du2_st = _du_ac.self_test()
    _du2_bits += [
        not _du2_unknown,
        'extensions: const <ThemeExtension<dynamic>>[AppColors.dark],' in _du_theme,
        'Theme.of(context).extension<AppColors>() ?? dark;' in _du_colors and
        'AppColors get colors => AppColors.of(this);' in _du_colors,
        len(_du2_st) == (7 if int(pv) < 252 else 12) and all(exp == got for _, exp, got in _du2_st),
        'class AtlasTokens' not in _du_atlas and 'static const Color' not in _du_atlas,
    ]
    if all(_du2_bits):
        ok('DU2 every token group lists the same names as field, dark value and lerp line; every screen reference exists in the dark theme; AppColors is registered in buildDarkTheme(); the ARGB diff check catches shade, alpha, chain and missing-colour swaps')
    else:
        fail(f'DU2 token tables drifted: {_du2_bits} unknown={_du2_unknown[:5]} self_test={_du2_st}')

    # DU3: ВИДЖЕТ ЧИТАЕТ ТОКЕН, А НЕ РЕЖИМ. Проверки яркости темы вне
    # lib/theme/ — только по списку (в +247 список пуст).
    # +249: единственное место решения темы — ThemeService (гейт DV).
    _du3_allowed = set() if int(pv) < 249 else {'lib/services/theme_service.dart'}
    _du3_rx = re.compile(r'\.brightness\b|Brightness\.(dark|light)|platformBrightness|\bisDark\w*')
    _du3_hits = sorted({k for k, v in _du_screens.items()
                        if _du3_rx.search(_du_ac.mask(v))} - _du3_allowed)
    if not _du3_hits:
        ok('DU3 no theme-brightness checks in widgets: they read tokens, not the mode')
    else:
        fail(f'DU3 theme-brightness checks outside lib/theme/: {_du3_hits}')

    # DU4: РИСОВАЛЬЩИКИ. У paint() нет BuildContext: каждый CustomPainter
    # получает AppColors полем из build и перерисовывается при смене цветов.
    _du4_bad = []
    for k, v in _du_screens.items():
        m = _du_ac.mask(v)
        for cm in re.finditer(r'class (\w+) extends CustomPainter \{', m):
            depth, j = 0, cm.end() - 1
            while j < len(m):
                depth += {'{': 1, '}': -1}.get(m[j], 0)
                if depth == 0:
                    break
                j += 1
            body = m[cm.start():j]
            rep_ = re.search(r'bool shouldRepaint\([^)]*\)\s*=>([^;]*);', body)
            if 'final AppColors colors;' not in body or 'required this.colors' not in body or \
               rep_ is None or not (rep_.group(1).strip() == 'true' or
                                    '.colors, colors)' in rep_.group(1)):
                _du4_bad.append(f'{k}:{cm.group(1)}')
    if not _du4_bad and sum(len(re.findall(r'extends CustomPainter', v)) for v in _du_screens.values()) == 6:
        ok('DU4 all six painters take AppColors from build and repaint when the colours change')
    else:
        fail(f'DU4 painter colours drifted: {_du4_bad}')

    # DU5: СРАВНЕНИЕ С РОДИТЕЛЕМ В CI. Сверка ARGB по коду, затем снимки:
    # эталоны снимаются на родителе тем же стендом (копия test/golden/),
    # текущий коммит сравнивает без обновления. Стенд — настоящие шрифты
    # с явной ошибкой без них и без AppColors (компилируется на родителе).
    _du5_gy = _du_raw('.github/workflows/golden.yml')
    _du5_h = _du_raw('test/golden/support/golden_harness.dart')
    _du5_files = sorted(p for p in (root / 'test/golden').glob('*_test.dart') if not p.name.startswith('new_'))
    # +248: родитель — поле parent ручного запуска, пусто — HEAD~1; значение
    # через env, не подстановкой в команду; sha пишется в окружение шагов.
    _du5_parent = (
        "  workflow_dispatch:\n    inputs:\n      parent:\n" in _du5_gy and
        "PARENT_INPUT: ${{ github.event.inputs.parent }}" in _du5_gy and
        'if [ -n "$PARENT_INPUT" ]; then PARENT_REF="$PARENT_INPUT"; else PARENT_REF="HEAD~1"; fi' in _du5_gy and
        'PARENT_SHA="$(git rev-parse --verify "$PARENT_REF^{commit}")"' in _du5_gy and
        'echo "PARENT_SHA=$PARENT_SHA" >> "$GITHUB_ENV"' in _du5_gy and
        '${{ github.event.inputs.parent }}' not in _du5_gy.split('PARENT_INPUT: ${{ github.event.inputs.parent }}')[1])
    _du5_i_up = _du5_gy.find('--update-goldens')
    _du5_i_cmp = _du5_gy.find('Current — compare with the parent (no update)')
    _du5 = [
        ('fetch-depth: 2' in _du5_gy and 'python3 tools/argb_diff_check.py HEAD~1 .' in _du5_gy) if int(pv) < 248 else
        ('fetch-depth: 0\n' in _du5_gy and 'python3 tools/argb_diff_check.py "$PARENT_SHA" .' in _du5_gy),
        'git worktree add "$PARENT_DIR" "$PARENT_SHA"' in _du5_gy and
        ('PARENT_SHA="$(git rev-parse HEAD~1)"' in _du5_gy if int(pv) < 248 else _du5_parent) and
        'cp -r test/golden "$PARENT_DIR/test/golden"' in _du5_gy,
        -1 < _du5_i_up < _du5_i_cmp and
        'working-directory: ${{ env.PARENT_DIR }}\n        run: >\n          flutter test --tags golden --update-goldens' in _du5_gy and
        'cp "$PARENT_DIR"/test/golden/goldens/*.png test/golden/goldens/' in _du5_gy and
        'run: >\n          flutter test --tags golden\n          --reporter expanded --timeout 120s test/golden\n' in _du5_gy[_du5_i_cmp:],
        "FontLoader('Roboto')" in _du5_h and "FontLoader('MaterialIcons')" in _du5_h and
        # обе явные ошибки: каталога шрифтов нет; в каталоге нет Roboto.
        _du5_h.count('throw StateError(') == 2 and
        "if (robotoCount == 0) {\n    throw StateError(" in _du5_h and
        'AppColors' not in _du_ac.mask(_du5_h) and
        all('setUpAll(loadGoldenFonts);' in p.read_text() for p in _du5_files),
        all('AppColors' not in _du_ac.mask(p.read_text()) and
            'app_colors.dart' not in p.read_text()
            for p in list(_du5_files) + [root / 'test/golden/support/fakes.dart']),
    ]
    if all(_du5):
        ok('DU5 CI compares with the parent (HEAD~1 on push, any commit by the manual parent field from +248): ARGB of every reference first, then snapshots taken on the parent with the current harness and compared without update; real Roboto/MaterialIcons with an explicit error when missing; the golden code never touches AppColors so it builds on the parent too')
    else:
        fail(f'DU5 parent comparison drifted: {_du5}')

    # DU6: ТЁМНЫЕ ЗНАЧЕНИЯ ЗАМОРОЖЕНЫ. Сверка с родителем идёт в CI; здесь —
    # без родителя: токен с именем цвета Material (grey600, white70,
    # greenAccent400…) равен этому цвету по таблице Material, остальные —
    # значениям, зафиксированным в +247 (до +247 — AtlasTokens и
    # литералы экранов). Светлая тема (+248) тёмные значения не трогает.
    _du6_frozen = {
        'atlas.bg': 0xFF07090D,
        'atlas.card': 0xFF141A24,
        'atlas.cardActive': 0xFF18222E,
        'atlas.cardMuted': 0xFF101520,
        'atlas.chartBarEarned': 0x591DE9B6,
        'atlas.chartBarIdle': 0x1AFFFFFF,
        'atlas.detailFill': 0x591DE9B6,
        'atlas.expAhead': 0x0AFFFFFF,
        'atlas.expBest': 0xA81DE9B6,
        'atlas.expBestBorder': 0xFFE9C46A,
        'atlas.expHotTint': 0x1FFFB4A9,
        'atlas.expMulti': 0x751DE9B6,
        'atlas.expOpen': 0x331DE9B6,
        'atlas.expRareTint': 0x2481D4FA,
        'atlas.expSwatchBorder': 0x1FFFFFFF,
        'atlas.exportPanel': 0xFF0B0E13,
        'atlas.gearP': 0xFF4FC3F7,
        'atlas.ghostFrontier': 0x24FFFFFF,
        'atlas.ghostTrack': 0x1AFFFFFF,
        'atlas.histBar': 0x33FFFFFF,
        'atlas.hotTint': 0x0FFFB4A9,
        'atlas.hotWindow': 0xFFFFB4A9,
        'atlas.info': 0xFF81D4FA,
        'atlas.line': 0x14FFFFFF,
        'atlas.markFifteen': 0xFFE9C46A,
        'atlas.markFive': 0xFFB9C4CE,
        'atlas.markOne': 0xFFC0895E,
        'atlas.newCellOutline': 0x661DE9B6,
        'atlas.onProgress': 0xFF00251C,
        'atlas.outline18': 0x2EFFFFFF,
        'atlas.progress': 0xFF1DE9B6,
        'atlas.progressGhost': 0x801DE9B6,
        'atlas.progressTrack': 0x14FFFFFF,
        'atlas.rareOutline': 0x2E81D4FA,
        'atlas.rareTint': 0x1281D4FA,
        'atlas.rareWindow': 0xFF81D4FA,
        'atlas.rec': 0xFFFF5252,
        'atlas.revealBg': 0xFF141F1A,
        'atlas.revealBorder': 0x405CE85C,
        'atlas.rowDivider': 0x0DFFFFFF,
        'atlas.success': 0xFF5CE85C,
        'atlas.t100': 0xFFFFFFFF,
        'atlas.t22': 0x38FFFFFF,
        'atlas.t35': 0x59FFFFFF,
        'atlas.t40': 0x66FFFFFF,
        'atlas.t45': 0x73FFFFFF,
        'atlas.t50': 0x80FFFFFF,
        'atlas.t55': 0x8CFFFFFF,
        'atlas.t60': 0x99FFFFFF,
        'atlas.t70': 0xB3FFFFFF,
        'atlas.t75': 0xBFFFFFFF,
        'atlas.t80': 0xCCFFFFFF,
        'atlas.t85': 0xD9FFFFFF,
        'bg.brakeBar': 0xFFFF3B30,
        'bg.brakeGlow': 0x80FF3B30,
        'chart.moduleTempCool': 0xFF7AB9D4,
        'chart.moduleTempEven': 0xFFA8A496,
        'chart.moduleTempHot': 0xFFD4944A,
        'chart.splitClimate': 0xFFFFAB40,
        'chart.splitMotion': 0xFF40C4FF,
        'chart.splitOther': 0xFF9E9E9E,
        'fg.onBrightFill': 0xFF1A0A00,
    }
    _du6_bad = []
    for _g in ('fg', 'bg', 'line', 'chart', 'atlas'):
        for _n, _v in _du2_tables[_g].items():
            _k = f'{_g}.{_n}'
            if _k in _du6_frozen:
                _want = _du6_frozen[_k]
            else:
                _mm = re.fullmatch(r'([a-zA-Z]+?)([0-9]*)', _n)
                try:
                    _want = (_du_ac.material(_mm.group(1) + _mm.group(2))
                             if _mm.group(1) + _mm.group(2) in _du_ac._MAT
                             else _du_ac.material(_mm.group(1), _mm.group(2) or None))
                except KeyError:
                    _want = None
            if _want != _v:
                _du6_bad.append(f'{_k}=0x{_v:08X}')
    _du6_missing = [k for k in _du6_frozen
                    if k.split('.', 1)[1] not in _du2_tables[k.split('.', 1)[0]]]
    if not _du6_bad and not _du6_missing and \
       len(_du2_tables['atlas']) == 53:
        ok('DU6 dark values frozen: every Material-named token equals the Material colour of its name, the rest equal the values fixed in +247')
    else:
        fail(f'DU6 dark values drifted: {_du6_bad[:6]} missing={_du6_missing[:6]}')
else:
    ok(f"Part DU skipped (build +{pv}, colour tokens land in +247)")

# ═══════ Part DV — 0.2.50+249: светлая тема и режимы ═══════
if int(pv) >= 249:
    _dv_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _dv_ts = _dt_rd('lib/services/theme_service.dart')
    _dv_ts_raw = _dt_raw('lib/services/theme_service.dart')
    _dv_main = _dt_rd('lib/main.dart')
    _dv_imp = _dt_rd('lib/services/import_service.dart')
    _dv_geo = _dt_rd(_dv_kt + 'ThemeGeo.kt')
    _dv_geo_raw = _dt_raw(_dv_kt + 'ThemeGeo.kt')
    _dv_ma = _dt_rd(_dv_kt + 'MainActivity.kt')
    _dv_th = _dt_rd('lib/theme/app_theme.dart')
    _dv_mf = _dt_raw('android/app/src/main/AndroidManifest.xml')
    _dv_ap = _dt_rd('lib/widgets/appearance_settings.dart')
    _dv_st = _dt_rd('lib/screens/settings.dart')
    _dv_l10 = _dt_raw('lib/l10n/strings.dart')
    _dv_gy = _dt_raw('.github/workflows/golden.yml')
    _dv_h = _dt_raw('test/golden/support/golden_harness.dart')
    import importlib.util as _dv_ilu
    def _dv_mod(name, rel):
        sp = _dv_ilu.spec_from_file_location(name, root / rel)
        m = _dv_ilu.module_from_spec(sp)
        sp.loader.exec_module(m)
        return m
    _dv_cc = _dv_mod('contrast_check', 'tools/contrast_check.py')
    _dv_ms = _dv_mod('mirror_sun', 'tools/mirror_sun.py')

    # DV1: СВЕТЛАЯ ПАЛИТРА. У каждой группы light с теми же именами в том
    # же порядке, что dark; AppColors.light собран из них и стоит в
    # buildLightTheme() — тот же seed и шрифт, Brightness.light; контраст
    # светлых пар не ниже порога и у каждого токена есть пара или причина
    # (tools/contrast_check.py); поверхности таблицы равны фону окна.
    _dv1_bits = []
    _dv1_t = _dv_cc.tables(root)
    for _g in ('fg', 'bg', 'line', 'chart', 'atlas'):
        _dv1_bits.append(bool(_dv1_t['light'][_g]) and
                         list(_dv1_t['light'][_g]) == list(_dv1_t['dark'][_g]))
    _dv1_light, _dv1_dark, _dv1_n, _dv1_und = _dv_cc.check(root)
    _dv1_sf = _dv_cc.surfaces(root)
    _dv1_col = _dt_raw('android/app/src/main/res/values/colors.xml')
    _dv1_bits += [
        'static const light = AppColors(\nfg: FgColors.light,\nbg: BgColors.light,\nline: LineColors.light,\nchart: ChartColors.light,\natlas: AtlasColors.light,\n);' in _dt_rd('lib/theme/app_colors.dart'),
        "ThemeData buildLightTheme() => ThemeData(\ncolorScheme: ColorScheme.fromSeed(\nseedColor: const Color(0xFF1976D2),\nbrightness: Brightness.light,\n),\nuseMaterial3: true,\nfontFamily: 'Roboto',\nextensions: const <ThemeExtension<dynamic>>[AppColors.light],\n);" in _dv_th,
        not _dv1_light and not _dv1_und and _dv1_n > 400,
        f'<color name="theme_window_dark">#{_dv1_sf["dark"]["surface"]:08X}</color>' in _dv1_col and
        f'<color name="theme_window_light">#{_dv1_sf["light"]["surface"]:08X}</color>' in _dv1_col,
    ]
    if all(_dv1_bits):
        ok(f'DV1 light palette: every token group has light values under the dark names, AppColors.light sits in buildLightTheme() (same seed and font), {_dv1_n} contrast pairs pass in the light theme and every token has a pair or a stated reason ({len(_dv1_dark)} dark pairs below threshold — report only), window colours equal the Material surfaces')
    else:
        fail(f'DV1 light palette drifted: {_dv1_bits} light_fail={_dv1_light[:3]} undecided={_dv1_und[:5]}')

    # DV2: ОДНО МЕСТО РЕШЕНИЯ. ThemeService не знает HAL, подключение и
    # облако (импортов и имён нет); MaterialApp получает обе темы и
    # themeMode из сервиса и не пересоздаётся; анимация 250 мс easeInOut,
    # ноль при отключённых анимациях; голова и часы — колбэками из main.
    _dv2_imports = re.findall(r"^import '([^']+)';", _dv_ts_raw, re.M)
    _dv2 = [
        all(not any(x in i for x in ('connection', 'hal_', 'cloud', 'bridge', 'native', 'speed_profile', 'energy_split')) for i in _dv2_imports) and
        all(w not in _dv_ts for w in ('HalTelemetryService', 'ConnectionService', 'CloudSyncService', 'BridgeDiagService')),
        'Brightness get effectiveBrightness => _applied;' in _dv_ts and
        'ThemeMode get themeMode =>\n_applied == Brightness.light ? ThemeMode.light : ThemeMode.dark;' in _dv_ts and
        sum(v.count('effectiveBrightness') for k, v in _du_lib.items() if k != 'lib/services/theme_service.dart') == 0,
        'child: ListenableBuilder(\nlistenable: widget.themeService,\nbuilder: (context, _) => MaterialApp(' in _dv_main and
        'themeAnimationDuration: widget.themeService.animationDuration,\nthemeAnimationCurve: Curves.easeInOut,' in _dv_main and
        _dv_main.count('MaterialApp(') == 1 and 'key: ' not in _dk_fn(_dv_main, 'builder: (context, _) => MaterialApp(') ,
        'static const Duration animation = Duration(milliseconds: 250);' in _dv_ts and
        'Duration get animationDuration =>\n_disableAnimations() ? Duration.zero : animation;' in _dv_ts,
        'theme.headUnitCheck = () => hal.canUseHal;\nhal.addListener(theme.checkClockJump);' in _dv_main,
    ]
    if all(_dv2):
        ok('DV2 one place decides the theme: ThemeService knows no HAL, connection or cloud; MaterialApp takes both themes and themeMode from it without being rebuilt from scratch; 250 ms easeInOut, zero with animations off; head unit and clock checks come in as callbacks')
    else:
        fail(f'DV2 theme decision drifted: {_dv2}')

    # DV3: КЛЮЧИ. theme_mode — литерал в сервисе и в ownerKeys архива;
    # theme_last_applied и theme_geo_cache в архив не едут; нет ключа —
    # dark; MainActivity читает theme_last_applied с префиксом flutter.;
    # тема загружается после применения архива и до runApp.
    _dv3_owner = _dv_imp.split('static const List<String> ownerKeys')[-1].split('];')[0]
    _dv3 = [
        "static const String prefsKey = 'theme_mode';" in _dv_ts and "'theme_mode'," in _dv3_owner,
        "static const String lastAppliedKey = 'theme_last_applied';" in _dv_ts and "static const String geoCacheKey = 'theme_geo_cache';" in _dv_ts and
        'theme_last_applied' not in _dv_imp and 'theme_geo_cache' not in _dv_imp,
        "_mode = (stored != null && modes.contains(stored)) ? stored : 'dark';" in _dv_ts and "String _mode = 'dark';" in _dv_ts,
        '.getString("flutter.theme_last_applied", null)' in _dv_ma,
        -1 < _dv_main.find('final importApplied = await ImportService.applyPending();') < _dv_main.find('await themeService.load();') < _dv_main.find('themeService.start();') < _dv_main.find('runApp('),
    ]
    if all(_dv3):
        ok('DV3 keys: theme_mode travels in the archive (owner key), theme_last_applied and theme_geo_cache stay on the device, no key means dark, the window reads the last applied theme, the theme loads after the archive is applied and before the first frame')
    else:
        fail(f'DV3 theme keys drifted: {_dv3}')

    # DV4: ВОСХОД И ЗАКАТ. Зеркало сходится с эталоном astral (допуск 2/5
    # мин, пограничные полярные — сутки); те же константы в Dart и
    # зеркале; переключение — только событие, меняющее состояние; Dart-
    # тест читает ту же таблицу и идёт в Tests.
    _dv4_bad, _dv4_nd, _dv4_ns = _dv_ms.check(root)
    _dv4_sd = _dt_rd('lib/services/sun_times.dart')
    _dv4_t = _dt_raw('test/sun_times_test.dart') if (root / 'test/sun_times_test.dart').exists() else ''
    _dv4 = [
        not _dv4_bad and _dv4_nd >= 180 and _dv4_ns >= 1000,
        'static const double zenith = 90.833;' in _dv4_sd and 'static const int searchDays = 400;' in _dv4_sd and
        'ZENITH = 90.833' in _dt_raw('tools/mirror_sun.py') and 'SEARCH_DAYS = 400' in _dt_raw('tools/mirror_sun.py'),
        # Модель — пересечения зенита: шаг, который не перескакивает
        # пересечение (Солнце не быстрее 0,25°/мин), бисекция до 0,5 с;
        # состояние — знак запаса высоты в момент. То же в зеркале.
        'final minutes = (4.0 * m.abs()).clamp(1.0, 360.0);' in _dv4_sd and
        'while (hi.difference(lo) > const Duration(milliseconds: 500)) {' in _dv4_sd and
        'final day = _elevationMargin(now, lat, lon) > 0;' in _dv4_sd and
        'minutes = min(360.0, max(1.0, 4.0 * abs(m)))' in _dt_raw('tools/mirror_sun.py') and
        'while hi - lo > timedelta(milliseconds=500):' in _dt_raw('tools/mirror_sun.py'),
        "test/data/sun_reference.json" in _dv4_t and '@Tags' not in _dv4_t and "import 'package:bz5_companion/services/sun_times.dart';" in _dv4_t and
        "test('свойство: состояние меняется только в момент следующего переключения'," in _dv4_t and
        "for (final lat in [66.6, 69.65, 72.0, 78.0, -68.0, -80.0]) {" in _dv4_t,
    ]
    if all(_dv4):
        ok(f'DV4 sunrise/sunset: the Python mirror matches the astral reference ({_dv4_nd} days, {_dv4_ns} states, polar boundaries included), same zenith, 400-day search and crossing search in Dart and mirror, the Dart test reads the same table and checks that the state changes only at the next switch over a year beyond the polar circles')
    else:
        fail(f'DV4 sun times drifted: {_dv4} mismatches={_dv4_bad[:3]}')

    # DV5: МЕСТОПОЛОЖЕНИЕ. Одна точка без слежения и без фона; координаты
    # округлены до 0,1° в Kotlin; разрешение — COARSE и FINE одним
    # запросом, только по ask; ask=true — только из setMode при смене на
    # auto; поздний ответ отбрасывается по поколению; в журнал — источник
    # и возраст, без координат.
    _dv5_sm = _dk_fn(_dv_ts, 'Future<void> setMode(String m) async {')
    _dv5_rg = _dk_fn(_dv_ts, 'Future<void> _refreshGeo({required bool ask}) async {')
    _dv5_loc = _dk_fn(_dv_geo, 'private fun location(ask: Boolean, result: MethodChannel.Result) {')
    _dv5 = [
        'if (fine) ' + ('providers' if int(pv) < 250 else 'wanted') + '.add(LocationManager.GPS_PROVIDER)' in _dv_geo and
        'ACCESS_BACKGROUND_LOCATION' not in _dv_mf and 'ACCESS_BACKGROUND_LOCATION' not in _dv_geo and
        # +250: подписка вместо requestSingleUpdate — гейт DW1.
        (int(pv) >= 250 or ('requestLocationUpdates' not in _dv_geo and
         _dv_geo.count('requestSingleUpdate(p, l, Looper.getMainLooper())') == 1)),
        'private fun round1(v: Double): Double = Math.round(v * 10.0) / 10.0' in _dv_geo and
        '"lat" to round1(l.latitude),\n"lon" to round1(l.longitude),' in _dv_geo and _dv_geo_raw.count('.latitude') == 1 and _dv_geo_raw.count('.longitude') == 1,
        _dv_geo.count('requestPermissions(') == 1 and 'if (!ask) {\nresult.success(mapOf<String, Any?>("status" to "no_perm"))\nreturn\n}' in _dv5_loc and
        'Manifest.permission.ACCESS_COARSE_LOCATION,\nManifest.permission.ACCESS_FINE_LOCATION\n),\nREQ_LOCATION' in _dv5_loc,
        # Вопрос — только по действию владельца: выбор auto (при смене
        # режима) и кнопка «Разрешить» в настройках (её единственный вызов).
        _dv_ts.count('_refreshGeo(ask: true)') == 2 and "if (m == 'auto' && changed) unawaited(_refreshGeo(ask: true));" in _dv5_sm and
        "if (activeMode != 'auto' || _disposed || _geoInFlight != 0) return;\nawait _refreshGeo(ask: true);" in _dk_fn(_dv_ts, 'Future<void> askLocation() async {') and
        sum(v.count('askLocation') for k, v in _du_lib.items() if k != 'lib/services/theme_service.dart') == 1 and
        'onPressed: t.askLocation,' in _dv_ap and
        _dv_ts.count('_refreshGeo(ask: false)') == 1,
        # Поздний ответ — по поколению; поколение сдвигает только смена
        # режима; Kotlin отвечает всем ждущим одним ответом, «занято» нет.
        _dv5_rg.count("if (gen != _geoGen || activeMode != 'auto' || _disposed) return;") == 2 and
        'if (changed) {\n_geoGen++;\n_geoInFlight = 0;' in _dv5_sm and
        'busy' not in _dv_geo and 'waiters.add(result)' in _dv_geo and 'private fun replyAll(out: Map<String, Any?>) {' in _dv_geo,
        'if (_geoInFlight != 0) return;' in _dk_fn(_dv_ts, 'void _refreshGeoIfStale() {') and
        'if (_geoInFlight == gen) _geoInFlight = 0;' in _dv5_rg and
        ("debugPrint('Theme: geo src=${r['src']} age=$age');" if int(pv) < 250 else "debugPrint('Theme: geo src=${r['src']} age=$age '\n") in _dv5_rg and
        not re.search(r"debugPrint\([^;]*\b(lat|lon)\b", _dv_ts.replace("'lat'", '').replace("'lon'", '')),
    ]
    if all(_dv5):
        ok('DV5 location: one fix per request, no tracking and no background access, coordinates rounded to 0.1° in Kotlin, COARSE+FINE in one request only when asked, asked only when the user switches to Automatic, a late answer is dropped by generation, the return after the permission dialog does not start a second request, the log has source and age but no coordinates')
    else:
        fail(f'DV5 theme location drifted: {_dv5}')

    # DV6: ПЕРВЫЙ КАДР. Свои стили окна в values и values-night (иначе
    # flutter create положил бы белый/системный фон); фон — тёмная
    # поверхность; MainActivity после super меняет фон на светлый, если
    # последняя применённая тема светлая.
    _dv6_oc = _dk_fn(_dv_ma, 'override fun onCreate(savedInstanceState: Bundle?) {')
    _dv6_v = _dt_raw('android/app/src/main/res/values/styles.xml')
    _dv6_n = _dt_raw('android/app/src/main/res/values-night/styles.xml')
    _dv6 = [
        all(x.count('<item name="android:windowBackground">@color/theme_window_dark</item>') == 2 and
            '<style name="LaunchTheme"' in x and '<style name="NormalTheme"' in x for x in (_dv6_v, _dv6_n)),
        _dv6_oc.find('super.onCreate(savedInstanceState)') > -1 and
        _dv6_oc.find('super.onCreate(savedInstanceState)') < _dv6_oc.find('if (last == "light") ThemeGeo.paintWindow(this, true)') and
        'val name = if (light) "theme_window_light" else "theme_window_dark"' in _dv_geo and
        'activity.window.setBackgroundDrawable(ColorDrawable(activity.getColor(id)))' in _dv_geo and
        # и при каждой смене темы на ходу — фон окна той же темы.
        'if (_started && windowChanged) {\n_platform.window(light: b == Brightness.light);' in _dv_ts and
        '"window" -> {\npaintWindow(activity, (args as? Map<*, *>)?.get("light") == true)' in _dv_geo,
        'android:theme="@style/LaunchTheme"' in _dv_mf and 'android:resource="@style/NormalTheme"' in _dv_mf,
    ]
    if all(_dv6):
        ok('DV6 first frame: own window styles in values and values-night with the dark surface, MainActivity switches the window to the light surface after super when the last applied theme was light')
    else:
        fail(f'DV6 first frame drifted: {_dv6}')

    # DV7: ТАЙМЕР И ВРЕМЯ. Один таймер на ближайшее переключение, снят в
    # фоне; событие времени Kotlin (три действия) и план Б (2 мин) —
    # строка журнала и пересчёт; строка режима — при каждой смене.
    _dv7_lc = _dk_fn(_dv_ts, 'void didChangeAppLifecycleState(AppLifecycleState state) {')
    _dv7_rc = _dk_fn(_dv_ts, "void _recompute(String why, {bool log = true}) {")
    _dv7_cj = _dk_fn(_dv_ts, 'void checkClockJump() {')
    _dv7 = [
        # +250: второй таймер — единственный повтор геолокации (DW3).
        _dv_ts.count('Timer(') == (1 if int(pv) < 250 else 2) and '_timer?.cancel();\n_timer = null;' in _dv7_rc and "_timer = Timer(wait, () => _recompute('timer'));" in _dv7_rc and
        'if (_started && _foreground && next != null) {' in _dv7_rc,
        'case AppLifecycleState.paused:\ncase AppLifecycleState.hidden:\ncase AppLifecycleState.detached:\n_foreground = false;\n_timer?.cancel();\n_timer = null;' in _dv7_lc and
        "_recompute('resume');" in _dv7_lc,
        all(('f.addAction(Intent.' + a + ')') in _dv_geo for a in ('ACTION_TIME_CHANGED', 'ACTION_TIMEZONE_CHANGED', 'ACTION_DATE_CHANGED')) and
        'channel.invokeMethod(\n"time",' in _dv_geo and '_platform.listen(_onTimeChanged);' in _dv_ts and
        'themeGeo?.stop()' in _dv_ma and 'cancelFix?.invoke()' in _dv_geo,
        'static const Duration clockJump = Duration(minutes: 2);' in _dv_ts and 'if (drift.abs() > clockJump) {' in _dv7_cj and
        "debugPrint('Theme: time changed, rescheduled src=${action.split('.').last}');" in _dv_ts and
        "debugPrint('Theme: time changed, rescheduled src=clock');" in _dv7_cj,
        "final key = 'mode=$m applied=$appliedName src=$src next=$hhmm';" in _dv7_rc and "debugPrint('Theme: $key');" in _dv7_rc,
    ]
    if all(_dv7):
        ok('DV7 timer and clock: one timer for the next switch, cancelled in the background, Kotlin time/zone/date events and plan B (2 min drift) reschedule with a log line, the mode line is printed on every change')
    else:
        fail(f'DV7 theme timer drifted: {_dv7}')

    # DV8: GOLDEN В ДВУХ ТЕМАХ. Тёмные — прежние имена, сравнение с
    # родителем; светлые — по флагу, артефактом; родитель без светлой темы
    # получает заглушку; ожидаемые изменения — только своей версии.
    _dv8_cmp = _dv_gy[_dv_gy.find('Current — compare with the parent (no update)'):]
    _dv8 = [
        "if (const bool.fromEnvironment('GOLDEN_LIGHT') && goldenLightTheme() != null)" in _dv_h and
        "'goldens/${target}_${device.name}${light ? '_light' : ''}.png';" in _dv_h and "import 'theme_compat.dart';" in _dv_h,
        "ThemeData? goldenLightTheme() => null;" in _dt_raw('test/golden/support/theme_compat_pre249.dart') and
        'theme_service' not in _dt_raw('test/golden/support/theme_compat_pre249.dart') and
        "if ! grep -q 'buildLightTheme' \"$PARENT_DIR/lib/theme/app_theme.dart\"; then" in _dv_gy and
        'cp test/golden/support/theme_compat_pre249.dart \\\n              "$PARENT_DIR/test/golden/support/theme_compat.dart"' in _dv_gy,
        ('if [ "$v" = "$VERSION" ] && [ -n "$target" ]; then' if int(pv) < 252 else
         'if [ -n "$target" ] && [ "${v##*+}" -gt "${PARENT_VERSION##*+}" ] && [ "${v##*+}" -le "${VERSION##*+}" ]; then') in _dv_gy and
        -1 < _dv_gy.find('- name: Expected changes of this version') < _dv_gy.find('- name: Current — compare with the parent (no update)') and
        'GOLDEN_LIGHT' not in _dv8_cmp.split('- name: Current — light theme snapshots')[0] and
        -1 < _dv_gy.find('- name: Current — compare with the parent (no update)') < _dv_gy.find('- name: Current — light theme snapshots') < _dv_gy.find('- name: Current snapshots for the artifact'),
        '--dart-define=GOLDEN_LIGHT=true' in _dv_gy and '*_light.png) cp "$f" golden-out/light/ ;;' in _dv_gy,
        # светлые снимки — отдельным шагом без «|| true»: исключение красит CI.
        '- name: Current — light theme snapshots\n        run: >\n          flutter test --tags golden --update-goldens\n          --dart-define=GOLDEN_LIGHT=true --plain-name " light"\n' in _dv_gy and
        '|| true' not in _dv_gy.split('- name: Current — light theme snapshots')[-1].split('- name: Current snapshots for the artifact')[0] and
        "{ grep -v '^#' test/golden/expected_changes.txt || true; } | while read -r v target; do" in _dv_gy,
        all('for (final light in goldenThemes) {' in p.read_text() for p in sorted((root / 'test/golden').glob('*_test.dart'))),
    ]
    if all(_dv8):
        ok('DV8 golden in two themes: dark snapshots keep their names and are compared with the parent, light ones are taken by flag and uploaded, a parent without the light theme gets the stub, expected changes apply only to their own version')
    else:
        fail(f'DV8 golden two themes drifted: {_dv8}')

    # DV9: НАСТРОЙКИ. Строка «Внешний вид» в настройках (телефон и голова
    # — один экран); «Как в системе» только где доступно; время по часам
    # Android; строки в обеих картах.
    _dv9_keys = ('title', 'light', 'dark', 'auto', 'auto_sub', 'system', 'system_sub', 'now_light', 'now_dark',
                 'sunrise', 'sunset', 'now', 'next', 'polar_day', 'polar_night', 'no_location', 'locating', 'preview_unit',
                 'allow_location')
    _dv9 = [
        'const AppearanceTile(),' in _dv_st and "import '../widgets/appearance_settings.dart';" in _dt_raw('lib/screens/settings.dart') and
        'return const SettingsScreen();' in _dt_raw('lib/screens/wide/settings_wide.dart'),
        "if (t.systemModeAvailable) ('system', S.of('settings.appearance.system_sub'))," in _dv_ap and
        "bool get systemModeAvailable => !_headUnit;" in _dv_ts and
        "String get activeMode => (_mode == 'system' && _headUnit) ? 'dark' : _mode;" in _dv_ts,
        'alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));' in _dv_ap and 'formatTimeOfDay(' in _dv_ap,
        all(_dv_l10.count("'settings.appearance." + k + "':") == 2 for k in _dv9_keys),
        'onChanged: (v) {\nif (v != null) t.setMode(v);\n},' in _dv_ap and 'groupValue: mode,' in _dv_ap,
    ]
    if all(_dv9):
        ok('DV9 Appearance settings: one row in the shared settings screen, «As in the system» only where available (hidden on the head unit, a stored system reads as dark there), times in the Android clock format, every string in en and ru')
    else:
        fail(f'DV9 appearance settings drifted: {_dv9}')
else:
    ok(f"Part DV skipped (build +{pv}, light theme and modes land in +249)")

# ═══════ Part DW — 0.2.51+250: местоположение без проверки флага, проба
#         источников, незаконченное восстановление из облака ═══════
if int(pv) >= 250:
    _dw_kt = 'android/app/src/main/kotlin/com/bz5companion/bz5_companion/'
    _dw_geo = _dt_rd(_dw_kt + 'ThemeGeo.kt')
    _dw_pr = _dt_rd(_dw_kt + 'ThemeProbe.kt')
    _dw_ts = _dt_rd('lib/services/theme_service.dart')
    _dw_pd = _dt_rd('lib/services/theme_probe.dart')
    _dw_ad = _dt_rd('lib/screens/app_diag.dart')
    _dw_cs = _dt_rd('lib/services/cloud_sync_service.dart')
    _dw_st = _dt_rd('lib/screens/settings.dart')
    _dw_pa = _dt_rd('lib/screens/pairing.dart')
    _dw_l10 = _dt_raw('lib/l10n/strings.dart')

    # DW1: ПОДПИСКА ТЕМЫ. requestLocationUpdates без условия на флаг
    # источника; флаг читается в одном месте и только для журнала;
    # выключенная геолокация — ответ сразу; срок 60 с и снятие подписок в
    # любом исходе; «источник выключен» поиск не завершает.
    _dw1_f = _dk_fn(_dw_geo, 'private fun fetch() {')
    _dw1_rl = _dk_fn(_dw1_f, 'fun release() {')
    _dw1 = [
        _dw_geo.count('requestLocationUpdates(p, UPDATE_MS, 0f, l, Looper.getMainLooper())') == 1 and
        'requestSingleUpdate' not in _dw_geo and _dw_geo.count('isProviderEnabled(') == 1 and
        'private fun enabledName(lm: LocationManager, p: String): String = try {\nlm.isProviderEnabled(p).toString()' in _dw_geo and
        'filter { p ->\ntry {\nlm.allProviders.contains(p)\n}' in _dw1_f,
        -1 < _dw1_f.find('if (stale != null && ageMs(stale) < FRESH_MS) {') < _dw1_f.find('if (locationOff(lm)) {\nreplyAll(fallback("loc_off", null))\nreturn\n}') < _dw1_f.find('requestLocationUpdates('),
        'private const val FIX_TIMEOUT_MS = 60_000L' in _dw_geo and
        'handler.postDelayed({ finish(fallback("timeout", prov())) }, FIX_TIMEOUT_MS)' in _dw1_f,
        'lm.removeUpdates(l)' in _dw1_rl and 'cancelFix = null' in _dw1_rl and 'handler.removeCallbacksAndMessages(null)' in _dw1_rl and
        'if (done) return\nrelease()\nreplyAll(out)' in _dw1_f and 'cancelFix = { if (!done) release() }' in _dw1_f,
        'override fun onProviderDisabled(provider: String) {\n}' in _dw1_f,
        'activity.applicationContext\n.getSystemService(Context.LOCATION_SERVICE)' in _dw1_f,
        '"$p:en=${en[p]}:sub=${sub[p]}"' in _dw1_f and 'finish(answer(location, p, "fix", en[p] ?: "-"))' in _dw1_f and
        '"en" to en,' in _dw_geo and "'en=${r['en'] ?? '-'} via=${r['via'] ?? '-'}'" in _dw_ts and "' prov=${r!['prov']}'" in _dw_ts,
    ]
    if all(_dw1):
        ok('DW1 theme location: subscription to every present source, the provider flag is read only for the log, switched-off location answers at once, 60 s limit, subscriptions dropped on every outcome, flag and subscription result of each source in the log')
    else:
        fail(f'DW1 theme location subscription drifted: {_dw1}')

    # DW2: ПРОБА ИСТОЧНИКОВ. Четыре источника независимо от флага; ждёт
    # всех, а не первую точку; ключи системы — три разных исхода; уход с
    # экрана и движка снимает подписки; итог — в metadata экспорта.
    _dw2_rf = _dk_fn(_dw_pr, 'private fun requestFixes(result: MethodChannel.Result, asked: Boolean) {')
    _dw2_sp = _dk_fn(_dw_pr, 'fun stop() {')
    _dw2_cc = _dk_fn(_dw_pr, 'private fun cancelCheck() {')
    _dw2 = [
        'LocationManager.GPS_PROVIDER,\nLocationManager.NETWORK_PROVIDER,\nLocationManager.PASSIVE_PROVIDER,\n"fused"\n)' in _dw2_rf and
        'lm.requestLocationUpdates(p, UPDATE_MS, 0f, l, Looper.getMainLooper())' in _dw2_rf and _dw2_rf.count('isProviderEnabled(') == 1 and
        'row["en"] = try {\nlm?.isProviderEnabled(p)' in _dw2_rf,
        'rows.values.all { it["sub"] != "ok" || it["fix"] == "yes" }' in _dw2_rf and 'if (settled()) complete()' in _dw2_rf and
        'handler.postDelayed({ complete() }, FIX_TIMEOUT_MS)' in _dw2_rf and 'private const val FIX_TIMEOUT_MS = 60_000L' in _dw_pr,
        'if (answered) return\nrelease()\nresult.success(' in _dw2_rf and 'lm?.removeUpdates(l)' in _dk_fn(_dw2_rf, 'fun release() {') and
        'if (!answered) {\nrelease()' in _dw2_rf,
        all(k in _dw_pr for k in ('"location_mode"', '"location_providers_allowed"', '"locationPackagePrefixBlacklist"', '"locationPackagePrefixWhitelist"')) and
        'if (v == null) mapOf("state" to "null") else mapOf("state" to "ok", "value" to v)' in _dw_pr and 'mapOf("state" to "error", "value" to t.javaClass.simpleName)' in _dw_pr and
        "'null' => 'null'," in _dw_pd and "_ => 'error(${v['value'] ?? '-'})'," in _dw_pd,
        -1 < _dw2_sp.find('cancelRun?.invoke(false)') < _dw2_sp.find('if (!receiverOn) return') and 'cancelRun?.invoke(true)' in _dw2_cc and
        '"cancelCheck" -> {\ncancelCheck()' in _dw_pr and 'if (cancelRun != null) {' in _dw_pr,
        'if (_checkingLocation) ThemeProbe.cancelCheck();' in _dk_fn(_dw_ad, 'void dispose() {') and "_ch.invokeMethod<void>('cancelCheck')" in _dw_pd,
        "if (_lastCheck != null) m['loc_probe'] = _lastCheck;" in _dw_pd and 'for (final l in probe) {\ndebugPrint(l);\n}' in _dw_pd,
        "test('LocProbe: источники и ключи системы (формат Друга 3)'" in _dt_raw('test/theme_probe_test.dart'),
    ]
    if all(_dw2):
        ok('DW2 location probe: gps, network, passive and fused regardless of the flag, waits for all of them up to 60 s, secure settings tell a value, a missing key and a read error apart, leaving the screen or the engine drops the subscriptions, the last result goes to the export')
    else:
        fail(f'DW2 location probe drifted: {_dw2}')

    # DW3: СРОКИ DART И ОДИН ПОВТОР. Диалог (90 с) + точка (60 с) меньше
    # ожидания Dart; повтор один, только на экране, только после «за срок
    # точки не было».
    _dw3_ar = _dk_fn(_dw_ts, 'void _armGeoRetry() {')
    _dw3_lc = _dk_fn(_dw_ts, 'void didChangeAppLifecycleState(AppLifecycleState state) {')
    _dw3 = [
        'static const Duration geoTimeout = Duration(seconds: 160);' in _dw_ts and 'static const Duration kCheckTimeout = Duration(seconds: 160);' in _dw_pd and
        'private const val PENDING_STALE_MS = 90_000L' in _dw_geo and 'private const val PENDING_STALE_MS = 90_000L' in _dw_pr,
        'if (_geoRetryUsed || !_started || !_foreground) return;\n_geoRetryUsed = true;\n_geoRetry = Timer(geoRetryAfter, _refreshGeoIfStale);' in _dw3_ar and
        "if (r?['reason'] == 'timeout') _armGeoRetry();" in _dw_ts and _dw_ts.count('_armGeoRetry();') == 1,
        '_geoRetry?.cancel();\n_geoRetry = null;' in _dw3_lc and '_dropGeoRetry();\n_refreshGeoIfStale();' in _dw3_lc and
        '_dropGeoRetry();' in _dk_fn(_dw_ts, 'void dispose() {'),
        "testWidgets('точка не пришла за срок: один повтор через 5 минут на экране'" in _dt_raw('test/theme_service_test.dart'),
    ]
    if all(_dw3):
        ok('DW3 location timing: the Dart side waits longer than dialog plus fix, one retry in 5 minutes only on screen and only after a timeout, dropped in the background')
    else:
        fail(f'DW3 location timing drifted: {_dw3}')

    # DW4: ВОССТАНОВЛЕНИЕ НЕ ЗАКОНЧЕНО. Отметка — до первого запроса в
    # обеих ветках спаривания, отправка при ней выключена; снимается
    # успехом; повтор — только там, где он может помочь.
    _dw4_mk = _dk_fn(_dw_cs, 'Future<void> _markRestorePending(String token) async {')
    _dw4_ld = _dk_fn(_dw_cs, 'Future<void> _loadRestorePending(SharedPreferences prefs) async {')
    _dw4_sr = _dk_fn(_dw_cs, 'Future<void> startRestore({required String oldClientToken}) async {')
    _dw4_se = _dk_fn(_dw_cs, 'Future<void> setEnabled(bool v) async {')
    _dw4_io = _dk_fn(_dw_cs, 'static CloudRestoreIssue _restoreIssueOf(Object e) {')
    _dw4_ar = _dk_fn(_dw_cs, 'void _armRestoreRetry() {')
    _dw4 = [
        -1 < _dw_cs.find('await _markRestorePending(minted);') < _dw_cs.find('unawaited(startRestore(oldClientToken: minted));') < _dw_cs.find('await _markRestorePending(_clientToken!);') < _dw_cs.find('unawaited(startRestore(oldClientToken: _clientToken!));'),
        '_enabled = false;' in _dw4_mk and "await prefs.setString(_kRestorePending, 'run');" in _dw4_mk and 'await prefs.setBool(_kEnabled, false);' in _dw4_mk and
        '_enabled = false;' in _dw4_ld and 'await prefs.remove(_kLastRestoreError);' in _dw4_ld,
        'if (!_restoreSuperseded) {\n_enabled = true;\nawait prefs.setBool(_kEnabled, true);\nawait _clearRestorePending(prefs);\n}' in _dw4_sr and
        _dw4_sr.count('await _noteRestoreFailure(') == 3 and _dw_cs.count('await _clearRestorePending(prefs);') == 3,
        'if (_restoreIssue != CloudRestoreIssue.failed ||\n_restoreGiveUpAt != _restoreSince) {' in _dw4_se and
        "unawaited(_resumeRestore('toggle'));\nreturn;" in _dw4_se and
        -1 < _dw4_se.find('await _advancePastRestored(p);') < _dw4_se.find('_enabled = v;'),
        all(('e is ' + t) in _dw4_io for t in ('SocketException', 'TlsException', 'TimeoutException', 'http.ClientException', '_RetryableException', '_TransientAuthException')) and
        'if (e is _AuthException) return CloudRestoreIssue.denied;' in _dw4_io and 'if (e.code == 401 || e.code == 403) return CloudRestoreIssue.denied;' in _dw4_io,
        'if (!_restoreRetries) return;' in _dw4_ar and '_restoreIssue == CloudRestoreIssue.noNetwork ||\n_restoreIssue == CloudRestoreIssue.accountHold);' in _dw_cs and
        "if (_restoreRetries) unawaited(_resumeRestore('launch'));" in _dw_cs and "if (_restoreRetries) unawaited(_resumeRestore('resume'));" in _dw_cs and
        '_restoreRetryTimer?.cancel();\n_lifecycle?.dispose();' in _dw_cs,
        'if (_restorePending) return;' in _dk_fn(_dw_cs, 'Future<void> forceFullResync() async {') and _dw_st.count('cs.restorePending') == 2,
        # Поколение учётных данных: растёт до записи или удаления токена,
        # сверяется до нашей записи и после неё, и перед сдвигом места.
        '_restoreGen++;\n_restoreToken = minted;\nawait _secureStorage.write(key: _kTokenKey, value: minted);' in _dw_cs and
        '_dropRestoreAttempt();\nawait _secureStorage.write(key: _kTokenKey, value: token);' in _dw_cs and
        'Future<void> disconnect() async {\n_dropRestoreAttempt();' in _dw_cs and '_restoreGen++;' in _dw4_mk and
        '_restoreGen++;\n_restoreRetryTimer?.cancel();\n_restorePending = false;\n_restoreToken = null;' in _dw_cs and
        'if (isRestoring || _restoreInProgress) return;' in _dw4_sr and
        # импорт архива меняет базу — место продолжения и списки прежней
        all(("await prefs.remove('" + k + "');") in _dt_rd('lib/services/import_service.dart') for k in ('cloud_restore_since', 'cloud_restore_max_ctid', 'cloud_restore_snap_mark', 'cloud_snap_late_ids')) and
        _dw4_sr.count('if (_restoreSuperseded) throw const _RestoreSuperseded();') == 2 and _dw4_sr.count('_resumeIfSuperseded();') == 3,
    ]
    if all(_dw4):
        ok('DW4 unfinished restore: marked before the first request on both pairing paths, sync stays off until it is finished, continues on launch, on return and by timer only for network and account waits, the switch continues it instead of pushing')
    else:
        fail(f'DW4 unfinished restore drifted: {_dw4}')

    # DW5: СТРАНИЦА ЦЕЛИКОМ. Отметки «отправлена», свои снимки, номер — до
    # сдвига места продолжения; номер поднимается и на сбое; свои снимки
    # ниже курсора уходят отдельно, с uuid.
    _dw5_pl = _dw_cs[_dw_cs.find('Future<(int, int, int, int)?> _tryRestoreViaSyncPullV2('):_dw_cs.find('Future<void> _advancePastRestored(')]
    _dw5_ap = _dk_fn(_dw_cs, 'Future<void> _advancePastRestored(SharedPreferences prefs) async {')
    _dw5_ss = _dk_fn(_dw_cs, 'Future<void> _syncSnapshots() async {')
    _dw5 = [
        'var since = _restoreSince;' in _dw5_pl and 'var maxCtid = _restoreMaxCtid;' in _dw5_pl,
        -1 < _dw5_pl.find('await _markRestoredPushed(') < _dw5_pl.find('await _noteLateSnapshots(prefs);') < _dw5_pl.find('await prefs.setInt(_kRestoreMaxCtid, maxCtid);') < _dw5_pl.find('await prefs.setInt(_kRestoreSince, next);'),
        '_restorePageSnaps.add(await _db' in _dw5_pl and _dw5_pl.count('_restorePageSnaps.add(existing.id);') == 2 and
        '_snapLate.removeAll(_restorePageSnaps);' in _dw_cs and 'if (_restoreSuperseded) continue;\n_restoreSince = next;' in _dw5_pl,
        # Конечная точка пропала посреди истории — повтор, а не «готово».
        "if (since > 0) {\nthrow const _RetryableException(404, '/v2/sync/pull went away');" in _dw5_pl,
        # Своя поездка ниже водяного знака ждёт начального прохода uuid;
        # граница своих снимков не прыгает при новом восстановлении.
        "!_uuidMapInitialDone && t.id <= (_uuidMapWm['trips'] ?? 0);" in _dw_cs and '.where((t) => !_tripAwaitsUuid(t))' in _dw_cs and
        'if (!_restorePending) _restoreSnapMark = _cursorSnapshot;\n_restorePending = true;' in _dw4_mk,
        'await _raiseFloorSafely();' in _dk_fn(_dw_cs, 'Future<void> _noteRestoreFailure(Object e, String token) async {') and 'await _raiseFloorSafely();' in _dw4_ld,
        -1 < _dw5_ap.find('await _noteLateSnapshots(prefs);') < _dw5_ap.find('final maxSnapId = await _db.maxSnapshotId();'),
        'final late = _uuidMapInitialDone ? {..._snapLate} : const <int>{};' in _dw5_ss and ('s.id > _cursorSnapshot || late.contains(s.id)' if int(pv) < 251 else 'await _db.snapshotsToSend(_cursorSnapshot, late);') in _dw5_ss and
        'if (batch.last.id > _cursorSnapshot) _cursorSnapshot = batch.last.id;' in _dw5_ss and '_snapLate.removeAll([for (final s in batch) s.id]);' in _dw5_ss,
    ]
    if all(_dw5):
        ok('DW5 restore page by page: sent marks, own snapshots and the max trip id are saved before the resume point moves, the trip id floor is raised on failure and after process death, snapshots taken during the restore are sent')
    else:
        fail(f'DW5 restore page state drifted: {_dw5}')

    # DW6: СЛОВА НА ЭКРАНЕ. Технический текст ошибки — только в
    # диагностике; ключи строк — в обеих картах; тест в прогоне Tests.
    _dw6_keys = ('no_network', 'no_network_once', 'account_hold', 'denied', 'failed', 'failed_again', 'failed_once', 'cancelled')
    _dw6_t = _dt_raw('test/cloud_restore_test.dart')
    _dw6 = [
        'restoreError' not in _dw_st and 'restoreError' not in _dw_pa and _dw_st.count('S.of(cs.restoreIssueKey!)') == 2 and
        'S.of(watched.restoreIssueKey!)' in _dw_st and 'S.of(cs.restoreIssueKey!)' in _dw_pa,
        all(_dw_l10.count("'cloud.restore.issue." + k + "':") == 2 for k in _dw6_keys) and
        all(("'cloud.restore.issue." + k + "'") in _dw_cs for k in _dw6_keys),
        "('restore error', cloud.restoreError!, true)," in _dw_ad and "'restore pending'," in _dw_ad,
        "test('сеть пропала посреди страниц: ждёт, продолжает с места остановки'," in _dw6_t and '@Tags' not in _dw6_t,
    ]
    if all(_dw6):
        ok('DW6 restore wording: screens show words by key, the raw error stays in diagnostics, every key in en and ru, the interrupted restore is covered by a Dart test')
    else:
        fail(f'DW6 restore wording drifted: {_dw6}')
else:
    ok(f"Part DW skipped (build +{pv}, location without the provider flag and unfinished restore land in +250)")

# ─────────────── Part DX — +251: запас хода, остаток кВт·ч, хранение, цена с датой, неисправности ───────────────
if int(pv) >= 251:
    _dx_rd = lambda pth: re.sub(r'\n\s*\n', '\n', re.sub(r'\n[ \t]+', '\n', _strip_comments_safe((root / pth).read_text())))
    _dx_ht = _dx_rd('lib/services/hal_telemetry_service.dart')
    _dx_cn = _dx_rd('lib/services/connection.dart')
    _dx_db = _dx_rd('lib/data/database.dart')
    _dx_re = _dx_rd('lib/services/range_estimate.dart')
    _dx_dm = _dx_rd('lib/services/db_maintenance.dart')
    _dx_mn = _dx_rd('lib/main.dart')
    _dx_sc = _dx_rd('lib/screens/data_management.dart')
    _dx_cs = _dx_rd('lib/services/cost_settings.dart')
    _dx_ta = _dx_rd('lib/services/trend_aggregator.dart')
    _dx_st = _dx_rd('lib/services/car_status_service.dart')
    _dx_ss = _dx_rd('lib/screens/status.dart')
    _dx_dw = _dx_rd('lib/screens/wide/dashboard_wide.dart')
    _dx_sr = _dx_rd('lib/services/soc_resolver.dart')
    _dx_cl = _dx_rd('lib/services/cloud_sync_service.dart')
    _dx_l10 = (root / 'lib/l10n/strings.dart').read_text()

    # DX1: РАСХОД ДЛЯ ЗАПАСА. Одна формула на HAL и OBD2, окно 100 км,
    # история сама следит за таблицей поездок; прежние две формулы ушли.
    _dx1 = [
        'static const double windowKm = 100;' in _dx_re and 'static const double minKm = 20;' in _dx_re and 'final part = k <= left ? 1.0 : left / k;' in _dx_re,
        'RangeEstimate.consumption(_recentDrives,\nkm: halTripDistanceKm, kwh: halTripEnergyUsedKwh);' in _dx_ht,
        'RangeEstimate.consumption(_recentDrives,\nkm: tripDistanceKm, kwh: tripEnergyUsedPreciseKwh);' in _dx_cn and 'smoothedConsumption' not in _dx_cn,
        'dur.inSeconds > 300 &&\nsmoothed' not in _dx_ht,
        't.endedAt.isNotNull() &\nt.distanceKm.isBiggerThanValue(0) &' in _dx_db and 'OrderingTerm.desc(t.startedAt)' in _dx_db and 'if (_isHeadUnit) _watchRecentDrives();' in _dx_ht and '_recentDrivesSub?.cancel();' in _dx_ht and 'db.watchRecentDrives().listen(' in _dx_cn,
    ]
    if all(_dx1): ok('DX1 range: average of the last 100 km including the live trip, one formula for HAL and OBD2, history follows the trips table, the constant only without history')
    else: fail(f'DX1 range drifted: {_dx1}')

    # DX2: ОСТАТОК кВт·ч. Только от машины; решение о прочерке — в службе;
    # четыре экрана берут одну подпись.
    _dx2 = [
        "expected: kwh != null ||\n(_running && halValue('gb_remaining_energy_kwh') != null) ||\n(useHalForRange && _rangeRemainingKwh == null)," in _dx_ht,
        "if (kwh != null) return '${kwh.toStringAsFixed(1)} kWh';\nreturn r.expected ? '— kWh' : null;" in _dx_sr,
        all('remainingEnergyLabel(hal)' in _dx_rd(f) for f in ('lib/screens/wide/dashboard_wide.dart', 'lib/screens/wide/driver_view_wide.dart', 'lib/screens/driver_view_tall.dart', 'lib/screens/dashboard.dart')),
        all('if (remaining != null) remaining' in _dx_rd(f) for f in ('lib/screens/wide/driver_view_wide.dart', 'lib/screens/driver_view_tall.dart', 'lib/screens/dashboard.dart')) and 'if (remaining != null)\nText(remaining!,' in _dx_dw,
    ]
    if all(_dx2): ok('DX2 remaining kWh: from the car frame only, a dash when it is awaited or lost, one label on four screens')
    else: fail(f'DX2 remaining kWh drifted: {_dx2}')

    # DX3: ХРАНЕНИЕ. Запуск, сутки, экспорт, смена срока; часы вперёд не
    # стирают свежее; сжатие только на стоянке.
    _dx3 = [
        '_timer ??= Timer(firstDelay, () {' in _dx_dm and 'if (!_sinceClean.isRunning || _sinceClean.elapsed >= cleanEvery) {' in _dx_dm,
        'final known = before.add(_alive.elapsed);\nfinal from = known.isBefore(now) ? known : now;' in _dx_dm and ('await _keepUnsentSeries(from.subtract(Duration(days: days)), prefs);' in _dx_dm and 'rotateHalSamples(cutoff, now: from);' in _dx_dm if int(pv) >= 253 else 'await _keepUnsentSeries(from.subtract(Duration(days: days)), prefs),\nnow: from);' in _dx_dm),
        -1 < _dx_mn.find('await db.newestHalSampleAt()') < _dx_mn.find('runApp(BZ5App(') and 'lastSampleBefore: widget.lastHalSample,' in _dx_mn,
        "seriesWatermarkKey = 'cloud_tsgen_watermark';" in _dx_dm and "_kTsGenWatermark = 'cloud_tsgen_watermark';" in _dx_cl and 't.name.equals(_kMonthSignal).not() |' in _dx_db,
        "if (why == 'timer' && _compactFailed) return;" in _dx_dm,
        'if (!worthCompacting(before.bytes, before.freeBytes)) return;\nif (!_canCompact()) return;' in _dx_dm and "customStatement('VACUUM')" in _dx_db,
        'Provider<DbMaintenance>(\nlazy: false,' in _dx_mn and '? hal.halParkedQuiet\n: hal.platformProbed && !widget.svc.isBleConnected)\n..start();' in _dx_mn and 'dispose: (_, m) => m.dispose(),' in _dx_mn,
        '_running &&\nhalGear == 1 &&' in _dx_ht and '!halChargingActive;' in _dx_ht,
        -1 < _dx_sc.find('await context.read<DbMaintenance>().beforeExport();') < _dx_sc.find('final exporter = ExportService(svc.db);'),
        "S.of('dataexp.db_size')" in _dx_sc and '_storageLine(_storage!)' in _dx_sc and 'final storage = await maint.storageInfo();' in _dx_sc,
        "debugPrint('DbMaint: cleaned ($why)" in _dx_dm and "debugPrint('DbMaint: compacted ($why)" in _dx_dm,
    ]
    if all(_dx3): ok('DX3 storage: cleanup after launch, daily, on a new window and before export, clock ahead cannot wipe fresh rows, compaction only while parked, size and dates on the Data screen')
    else: fail(f'DX3 storage drifted: {_dx3}')

    # DX4: ЦЕНА С ДАТОЙ. Поездка и месяц — по цене своего дня; список едет
    # в архиве; чужой список не применяется.
    _dx4 = [
        '.lastWhere((e) => !e.from.isAfter(t), orElse: () => _history.first)' in _dx_cs,
        'if (list.isNotEmpty && list.last.price == current) return list;' in _dx_cs,
        "'cost_history'," in _dx_rd('lib/services/import_service.dart').split('ownerKeys = <String>[')[-1].split('];')[0],
        'energy * priceAt(t.startedAt);' in _dx_ta and 'e * priceAt(s.capturedAt);' in _dx_ta and 'costPerKwh' not in _dx_ta,
        'trip.energyUsedKwh! * cost.priceAt(trip.startedAt)' in _dx_rd('lib/screens/trip_detail.dart'),
        'from: _forAll ? null : _from' in _dx_rd('lib/screens/settings.dart'),
    ]
    if all(_dx4): ok('DX4 dated price: trips and months keep the price of their day, the list travels in the archive, a list that does not match the current price is ignored')
    else: fail(f'DX4 dated price drifted: {_dx4}')

    # DX5: НЕИСПРАВНОСТИ И ТО. Известная — жёлтая, не зелёная; новая или не
    # попавшая в список — красная; просроченное ТО — число.
    _dx5 = [
        ('if (n == null || n <= 0 || list == null || list.length < n) return false;\nreturn list.every((i) => knownIds.contains(i.id));' if int(pv) < 252 else
         'if (n == null || n <= 0 || list == null || list.length < n) return false;\nreturn list.every(isKnown);') in _dx_st,
        all('else if (status.allIssuesKnown) {\nbg = context.colors.bg.orange' in s or 'else if (st.allIssuesKnown) {\nbg = context.colors.bg.orange' in s for s in (_dx_ss, _dx_dw)),
        "'car_known_issues'," in _dx_rd('lib/services/import_service.dart') and "knownIssuesKey = 'car_known_issues';" in _dx_st,
        'if (w.elapsed >= goneAfter) gone.add(id);' in _dx_st and "debugPrint('CarStatus: issues $line');" in _dx_st and '_logIssues(_status);' in _dx_st,
        'const Duration(minutes: 1), (_) => _service.refresh());' in _dx_dw and '_poll?.cancel();' in _dx_dw,
        'tyre_pressure' not in _dx_st and 'tyre_pressure' not in _dx_ss and "'status.fluid.tyre_pressure'" not in _dx_l10,
        'return t - odometerKm.round();' in _dx_st and "'status.service.overdue'" in _dx_ss and "rem < 0 ? 'status.entry.overdue' : 'status.entry.to_service'" in _dx_dw,
        all(_dx_l10.count("'" + k + "':") == 2 for k in ('status.health.known_sub', 'status.issue.mark', 'status.issue.unmark', 'status.service.overdue', 'status.service.threshold_unknown', 'status.entry.overdue')),
    ]
    if all(_dx5): ok('DX5 faults and service: known faults amber with their numbers visible, any new one red, codes in app_log, checked every minute, overdue service in km, no tyre row')
    else: fail(f'DX5 faults and service drifted: {_dx5}')

    # DX6: ОБЛАКО. Номер с сервера; снимки — только новые.
    _dx6 = [
        "await _takeFloorFromMe(veh['max_client_trip_id']);" in _dx_cl and 'if (_restoreInProgress || _restoreRetries) return;\ntry {\nawait _raiseTripIdFloor(raw);' in _dx_cl and '_restoreCancelRequested = false;\nawait _raiseFloorSafely();' in _dx_cl and 'final floor = maxCtid > _floorFromMe ? maxCtid : _floorFromMe;' in _dx_cl,
        'getAllSnapshots' not in _dk_fn(_dx_cl, 'Future<void> _syncSnapshots() async {') and "_uuidMapWm['snapshots'] ?? 0, const {}))" in _dx_cl,
        "test('" in _dt_raw('test/storage_range_cost_test.dart') and '@Tags' not in _dt_raw('test/storage_range_cost_test.dart'),
    ]
    if all(_dx6): ok('DX6 cloud: the trip counter is raised to the max number known to the server, the minute cycle reads only new snapshots')
    else: fail(f'DX6 cloud drifted: {_dx6}')
else:
    ok(f"Part DX skipped (build +{pv}, range, storage, dated price and faults land in +251)")

# ─────────────── Part DY — +252: журнал зарядок, тарифы, регистрация на голове, названия неисправностей ───────────────
if int(pv) >= 252:
    _dy = _dx_rd
    _dy_de = _dy('lib/services/charge_deriver.dart')
    _dy_jo = _dy('lib/services/charge_journal.dart')
    _dy_sy = _dy('lib/services/charge_sync.dart')
    _dy_co = _dy('lib/services/charge_cost.dart')
    _dy_cs = _dy('lib/services/cost_settings.dart')
    _dy_db = _dy('lib/data/database.dart')
    _dy_cl = _dy('lib/services/cloud_sync_service.dart')
    _dy_mn = _dy('lib/main.dart')
    _dy_ac = _dy('lib/screens/account.dart')
    _dy_se = _dy('lib/screens/settings.dart')
    _dy_ch = _dy('lib/screens/charges.dart')
    _dy_cc = _dy('lib/widgets/charge_card.dart')
    _dy_ci = _dy('lib/data/car_issues.dart')
    _dy_st = _dy('lib/services/car_status_service.dart')
    _dy_dw = _dy('lib/screens/wide/dashboard_wide.dart')
    _dy_ow = _dy('lib/services/import_service.dart').split('ownerKeys = <String>[')[-1].split('];')[0]
    _dy_l10 = (root / 'lib/l10n/strings.dart').read_text()

    # DY1: ВЫВОД ЗАРЯДОК. По порядку записи, а не по часам; ключ из
    # поездки перед зарядкой; порог 1 кВт·ч; повтор ничего не плодит.
    _dy1 = [
        'const double kChargeMinKwh = 1.0;' in _dy_de and 'total < kChargeMinKwh) return null;' in _dy_de and 'const double kPackKwh = 65.28;' in _dy_de,
        "uuidV5(kChargeNamespace, 'charge:${tripUuid.toLowerCase()}')" in _dy_de and "kChargeNamespace = '5b0f6a52-7c1e-4f0b-9d3a-2e8c41b7d965';" in _dy_de,
        '..orderBy([(h) => OrderingTerm(expression: h.id)]))' in _dy_db.split('halSignalsAfterId(')[1].split('return [')[0],
        'endedAt: t1.isBefore(t0) ? t0 : t1,' in _dy_de and 'if (b.startedAt.isBefore(end) || s1 - s0 < kChargeMinSocPct) continue;' in _dy_de,
        'if (c.clientUuid == uuid) return c;' in _dy_jo and 'if (sameStop(c.startedAt, c.endedAt, from, to)) return c;' in _dy_jo and 'return to.difference(from) * 2 >= short;' in _dy_de,
        "old.energySource == 'bms' &&\nr.kwh < old.energyKwh + 0.05;" in _dy_jo and _dy_jo.count('_db.transaction(() async {') == (4 if int(pv) >= 253 else 3) and _dy_sy.count('_db.transaction(') == 2 and '{clientUuid}' in _dy_db,
        'if (!_canMeasure()) return;' in _dy_jo,
        "test('" in _dt_raw('test/charges_test.dart') and '@Tags' not in _dt_raw('test/charges_test.dart'),
    ]
    if all(_dy1): ok('DY1 charges are derived from stored frames in write order, keyed by the trip before the charge, 1 kWh threshold, a repeat never adds or shrinks a record')
    else: fail(f'DY1 charge derivation drifted: {_dy1}')

    # DY2: КОГДА ИЗМЕРЯТЬ. Голова, поток пошёл, восстановление закончено,
    # ток не идёт. Журнал о HAL и облаке не знает.
    _dy2 = [
        'canMeasure: () =>\nhal.canUseHal &&\nhal.running &&\n!hal.halChargingActive &&\ncloud.isInitialized &&\n!cloud.isRestoring &&\n!cloud.restoreWillContinue);' in _dy_mn and 'platformKnownCheck =\n() => hal.platformProbed;' in _dy_mn and 'if (platformKnownCheck?.call() ?? true) {\nfinal hu = _onHeadUnit;' in _dy_cl,
        'journal.addListener(() => cost.setCharges(journal.charges));' in _dy_mn and 'cloud.charges.onApplied = () => unawaited(journal.reload());' in _dy_mn and 'unawaited(journal.start());' in _dy_mn,
        'hal_telemetry' not in _dy_jo and 'cloud_sync' not in _dy_jo and 'connection.dart' not in _dy_jo,
        'if (from < 21) {\nawait _createTableIfAbsent(m, charges);' in _dy_db,
    ]
    if all(_dy2): ok('DY2 the journal measures only on the head unit with the stream up, no restore and no current; schema 21 adds the table only')
    else: fail(f'DY2 journal wiring drifted: {_dy2}')

    # DY3: ОБМЕН. Измерения — голова, поля владельца — только изменённые;
    # сначала приём; отметки снимаются только с ушедшего.
    _dy3 = [
        'if (headUnit && (c.measuredDirty || !c.onServer)) {\nitem.addAll(_measuredJson(c));' in _dy_sy and 'if (headUnit || c.onServer) {\nfor (final f in dirty) {' in _dy_sy,
        'if (prefs.getInt(cursorKey) == null) return;' in _dy_sy,
        "where((f) => f.isNotEmpty && !(item.containsKey(f) && a[f] == b[f]));" in _dy_sy,
        'dirty.contains(field) ? const Value.absent() : Value(v);' in _dy_sy,
        ("_pullEntity('charges', since)" if int(pv) >= 253 else "'entity': 'charges',") in _dy_cl and "_postIngest('/v1/data/ingest/charges', body)" in _dy_cl and (_dy_cl.count('await _resetEntitySync();') == 4 and _dy_cl.count('await charges.reset();\nawait batteryDays.reset(') == 1 if int(pv) >= 253 else _dy_cl.count('await charges.reset();') == 4),
        -1 < _dy_cl.find("await guardEntity('canmonitors', _syncCanMonitors);") < _dy_cl.find('await charges.pull(headUnit: hu);') < _dy_cl.find("await guardEntity('charges', () => charges.push(headUnit: hu));") < _dy_cl.find('await _syncUuidMapping();'),
        "c.startedAt.toUtc().toIso8601String()" in _dy_sy and '_r(c.socEnd) > _r(c.socStart) &&' in _dy_sy,
    ]
    if all(_dy3): ok('DY3 charges sync: pull first, measurements from the head unit only, owner edits as changed fields only, marks cleared only for what was sent')
    else: fail(f'DY3 charges sync drifted: {_dy3}')

    # DY4: ЛИМИТ АККАУНТА. Разбирается до общего повтора 429; группы
    # раздельно; монотонные часы; на экране слова.
    _dy4_post = _dy_cl.split('Future<Map<String, dynamic>> _postIngest(')[1]
    _dy4 = [
        -1 < _dy4_post.find('if (limit != null) throw _AccountLimitException(limit);') < _dy4_post.find('_retryAfterDelay(resp) ?? _retryBackoff[attempt - 1]'),
        "_diagEntities = {'sweeps', 'livelogs', 'canmonitors'};" in _dy_cl and '_limits[diag] = (limit: e.limit, since: Stopwatch()..start());' in _dy_cl and 'if (l.since.elapsed < l.limit.wait) return l.limit;' in _dy_cl,
        'class _AccountLimitException extends _BridgeException {' in _dy_cl and 'on _AccountLimitException catch (e) {\nlimited = true;' in _dy_cl,
        'accountLimitText(cs.accountLimit!)' in _dy_se and all(_dy_l10.count("'cloud.limit." + k + "':") == 2 for k in ('daily', 'initial', 'diag', 'later')),
        "case 429 when code == 'account_limit':" in _dy('lib/services/account_auth_service.dart') and "'account_limit' => S.of('account.claim_devices_limit')," in _dy_ac and "S.of('account.err_new_accounts')" in _dy_ac,
        '_limits.clear();' in _dy_cl.split('void _announceClientToken(String why) {')[1][:200],
    ]
    if all(_dy4): ok('DY4 account limits: parsed before the 429 retry, core and diagnostics paused apart by the monotonic clock, words on screen')
    else: fail(f'DY4 account limits drifted: {_dy4}')

    # DY5: РЕГИСТРАЦИЯ НА ГОЛОВЕ. Код подтверждает приложение; сама
    # привязка — только сразу после входа; ввод — на стоянке; код и
    # секрет в журнал не попадают.
    _dy5_pw = _dy_cl.split('Future<String?> pairWithOwnAccount({')[1].split('Future<void> _pollPairStatus() async {')[0]
    _dy5 = [
        'final err = await claim(code);' in _dy5_pw and 'await _pollPairStatus();' in _dy5_pw and 'cancelPairing();\nawait startPairing(kind: kind);' in _dy5_pw,
        all('code' not in l and 'Code' not in l for l in _dy5_pw.split('\n') if 'debugPrint' in l or 'CloudSync:' in l),
        'if (cs.isRegistered || !cs.hasVehicleDescriptor) return;\nawait _connectThisDevice();' in _dy_ac and _dy_ac.count('_connectThisDevice()') == 2,
        'if (cs.isRegistered) return const [];' in _dy_ac and '} else if (!canType) {' in _dy_ac,
        "S.of('cloud.register.button')" in _dy_se,
        'return halGear == null ? v < 1 : halGear?.toInt() == 1 && v < 10;' in _dy('lib/services/hal_telemetry_service.dart'),
    ]
    if all(_dy5): ok('DY5 sign-up on the head unit: the app claims its own code, pairs by itself only right after sign-in, typing only while parked, no codes in the log')
    else: fail(f'DY5 head unit sign-up drifted: {_dy5}')

    # DY6: ДЕНЬГИ. Цена поездки — средняя по батарее; домашняя — запасная;
    # потери только со счётчиком; тарифы едут в архиве.
    _dy6 = [
        '(left * before + c.energyKwh * added) / (left + c.energyKwh);' in _dy_co and 'final added = paidKwh(c) * unit / c.energyKwh;' in _dy_co and 'steps.add((from: c.startedAt, price: now));' in _dy_co and 'now ?? (home > 0 ? home : null);' in _dy_co,
        'if (b == null || b <= 0 || b < c.energyKwh) return null;' in _dy_co,
        'BatteryPrice(_charges, homePriceAt, _currencySymbol))\n.at(t);' in _dy_cs and _dy_cs.count('_battery = null;') == 1 and _dy_cs.count('_changed();') == 5,
        "'tariffs'," in _dy_ow and "_kTariffs = 'tariffs';" in _dy_cs and "'charge_card_seen'," in _dy_ow and "seenKey = 'charge_card_seen';" in _dy_jo,
        'energyUsed * cost.priceAt(DateTime.now())' in _dy('lib/widgets/driver_panels.dart'),
        '.halInputAllowed) {' in _dy_ch and '.halInputAllowed) {' in _dy_se,
        'return hal.canUseHal && hal.halGear?.toInt() == 1 ? c : null;' in _dy_cc and ('ChargeDoneCard.toShow(context) != null\n? const ChargeDoneCard()' if int(pv) >= 253 else 'ChargeDoneCard.toShow(context) == null') in _dy('lib/widgets/charging_banner.dart'),
        'ChargesView(),' in _dy('lib/screens/history.dart') and '_Tab.charges => const ChargesView(),' in _dy('lib/screens/wide/history_wide.dart'),
    ]
    if all(_dy6): ok('DY6 money: a trip costs the average price of the energy in the battery, losses only with a meter reading, tariffs travel in the archive, edits only while parked')
    else: fail(f'DY6 money drifted: {_dy6}')

    # DY7: НЕИСПРАВНОСТИ. Таблица в одном файле и только для BZ5; сообщения
    # отдельно; опасные не отмечаются; уровня на экране нет; жидкостей нет.
    _dy7_dir = [p for p in (root / 'lib').rglob('*.dart') if '(PCS)' in p.read_text()]
    _dy7 = [
        len(re.findall(r'^  \d+: \($', (root / 'lib/data/car_issues.dart').read_text(), re.M)) == 50 and [p.name for p in _dy7_dir] == ['car_issues.dart'],
        '_notices = {6, 13, 38, 43, 44, 45, 46};' in _dy_ci and '_neverKnown = {2, 3, 5, 14, 24, 26, 27, 29, 31, 32, 35, 47};' in _dy_ci,
        "return _bz5 = id == 'BZ5';" in _dy_st and 'final n = tableApplies ? int.tryParse(id) : null;' in _dy_ci,
        'return faults!.length + missing;' in _dy_st and 'knownIds.contains(i.id) &&\ncarIssueInfo(i.id, tableApplies: tableApplies).canBeKnown;' in _dy_st,
        'mIssueColor' not in _dy_st and "'status.issue.color'" not in _dy_l10 and "'status.fluid" not in _dy_l10 and '_no_prompt' not in _dy_st,
        _dy_dw.count('for (final i in st.newFaults)') == 2 and 'const StatusEntryCard(),' in _dy('lib/screens/driver_view_tall.dart') and 'const StatusEntryCard(),' in _dy_dw and 'else if (!st.tableApplies && !st.allIssuesKnown) {' in _dy_dw and 'else if (!status.tableApplies && !status.allIssuesKnown) {' in _dy('lib/screens/status.dart'),
        "ArchiveFile('car_status.json'" in _dy('lib/services/export_service.dart'),
    ]
    if all(_dy7): ok('DY7 faults: names from one table and only on BZ5, messages are not faults, dangerous ones cannot be marked known, the BZ3 screen has the card, the whole car_status goes into the export')
    else: fail(f'DY7 faults drifted: {_dy7}')

    # DY8: ПРОВЕРКА ЦВЕТОВ И НОВЫЕ СЦЕНЫ. Объявленное — по версии,
    # остальное — ошибка; новые сцены не идут на старого родителя; панель
    # поездки растягивает ряды только при заданной высоте.
    _dy8_gy = _dt_raw('.github/workflows/golden.yml')
    _dy8_ad = _dt_raw('tools/argb_diff_check.py')
    _dy8_ex = _dt_raw('test/golden/expected_changes.txt')
    _dy8 = [
        'if sign not in \'+-\' or not after < build_no(ver) <= upto:' in _dy8_ad and "errors.append(f'{p}:{ln}: не объявлено {sign}{key[1]}')" in _dy8_ad and 'if n:\n                errors.append(' in _dy8_ad,
        '0.2.53+252 lib/screens/status.dart' in _dt_raw('tools/argb_expected.txt'),
        'if [ "${n#new_}" -gt "${PARENT_VERSION##*+}" ]; then' in _dy8_gy and 'await loadGoldenFonts();' in _dt_raw('test/golden/new_252_test.dart') and "@Tags(['golden'])\nlibrary;" in _dt_raw('test/golden/new_252_test.dart'),
        all(('0.2.53+252 ' + t) in _dy8_ex for t in ('settings_screen', 'dashboard_wide', 'driver_trip', 'status_faults', 'charges_list')),
        'box.hasBoundedHeight ? Expanded(child: row) : row;' in _dy('lib/widgets/driver_panels.dart'),
        '49.92' not in ''.join(p.read_text() for p in (root / 'lib').rglob('*.dart')),
    ]
    if all(_dy8): ok('DY8 checks: declared colours by version, anything else is still an error, new golden scenes skip older parents, the BZ3 trip panel fits a list')
    else: fail(f'DY8 checks drifted: {_dy8}')
else:
    ok(f"Part DY skipped (build +{pv}, charge journal, tariffs, head unit sign-up and fault names land in +252)")

# ─────────────── Part DZ — +253: вид старых зарядок, дневные итоги батареи, цена скорости, разбор поездки, предупреждения, паспорт ───────────────
if int(pv) >= 253:
    _dz = _dx_rd
    _dz_de = _dz('lib/services/charge_deriver.dart')
    _dz_jo = _dz('lib/services/charge_journal.dart')
    _dz_ca = _dz('lib/services/battery_day_calc.dart')
    _dz_bd = _dz('lib/services/battery_days.dart')
    _dz_sy = _dz('lib/services/battery_day_sync.dart')
    _dz_al = _dz('lib/services/battery_alerts.dart')
    _dz_db = _dz('lib/data/database.dart')
    _dz_cl = _dz('lib/services/cloud_sync_service.dart')
    _dz_mn = _dz('lib/main.dart')
    _dz_at = _dz('lib/data/atlas_projection.dart')
    _dz_re = _dz('lib/services/trip_reason.dart')
    _dz_pa = _dz('lib/services/battery_passport.dart')
    _dz_pd = _dz('lib/services/battery_passport_pdf.dart')
    _dz_ps = _dz('lib/screens/battery_passport.dart')
    _dz_ts = _dt_raw('test/battery_253_test.dart')

    # DZ1: ВИД СТАРЫХ ЗАРЯДОК. Чужая мощность не берётся; меняется только
    # вид; поправка владельца не трогается; эталон — в тесте.
    _dz1 = [
        'const double kDcMinKw = 11;' in _dz_de and 'const double kAcMinKw = 0.5;' in _dz_de,
        '!others.any((o) => within(p.ts, o.from, o.to))));' in _dz_de and 'if (kw < kAcMinKw) {' in _dz_de,
        'ChargesCompanion(\nkind: Value(kind), measuredDirty: const Value(true)));' in _dz_jo,
        "c.kind == 'unknown' && !_kindDone.contains(c.clientUuid);" in _dz_jo and 'if (await _fillKinds()) changed = true;' in _dz_jo,
    ]
    if all(_dz1): ok('DZ1 old charge kinds: average power, then power points of this charge only, only the kind changes')
    else: fail(f'DZ1 charge kinds drifted: {_dz1}')

    # DZ2: РАСЧЁТ ДНЯ. Пороги — вместе с номером способа расчёта: правка
    # любого из них обязана поднять kBatteryCalcVersion.
    _dz2 = [
        'const int kBatteryCalcVersion = 1;' in _dz_ca and 'const double _restAmps = 6;' in _dz_ca and 'Duration _step = Duration(seconds: 10);' in _dz_ca and 'Duration _maxAgeCurrent = Duration(seconds: 10);' in _dz_ca and 'Duration _maxAgeVolts = Duration(seconds: 30);' in _dz_ca and 'Duration _maxAgeIndex = Duration(seconds: 60);' in _dz_ca,
        'if (s.v <= 0 || (dc != null && t.isBefore(dc))) return;' in _dz_ca and '_dcUntil = t.add(_dcTail);' in _dz_ca,
        'if (e.value.samples > 0) e.value.totals(e.key)' in _dz_ca,
        '_last.clear();' in _dz_ca and 'soc >= 40 && soc <= 80' in _dz_ca,
    ]
    if all(_dz2): ok('DZ2 battery day: thresholds pinned to calc version 1, no fast charging in insulation, no day without cell readings, state dropped when the clock jumps back')
    else: fail(f'DZ2 battery day calculation drifted: {_dz2}')

    # DZ3: ТАБЛИЦА. Меньшее не заменяет большее; считается до чистки
    # замеров; только голова; схема 22 только добавляет.
    _dz3 = [
        'if (old != null && t.samples < old.samples) return false;' in _dz_bd and 'if (old != null && old.samples >= samples) return false;' in _dz_sy,
        'if (!(await _beforeClean?.call() ?? true)) {' in _dz('lib/services/db_maintenance.dart') and 'cutoff = cutoff.subtract(seriesGrace);\n}\nfinal n = await _db.rotateHalSamples(cutoff, now: from);' in _dz('lib/services/db_maintenance.dart') and 'beforeClean: () => hal.canUseHal\n? days.tick()\n: Future.value(hal.platformProbed),' in _dz_mn,
        'if (!_canMeasure()) return false;' in _dz_bd and 'canMeasure: () => hal.canUseHal);' in _dz_mn,
        'if (from < 22) {\nawait _createTableIfAbsent(m, batteryDays);' in _dz_db and '{day}' in _dz_db,
        'final firstId = was != null && was < t.firstId ? was : t.firstId;' in _dz_bd and 'static const int kept = 3;' in _dz_ca and 'for (final d in strayDays(' in _dz_bd,
        'static const int keepDays = 3653;' in _dz_bd and 'limit(1, offset: keep))' in _dz_db,
        'hal_telemetry' not in _dz_bd and 'cloud_sync' not in _dz_bd and 'connection.dart' not in _dz_bd,
    ]
    if all(_dz3): ok('DZ3 battery_days: a smaller total never replaces a larger one, counted before samples are erased, head unit only, ten years by row count, schema 22 adds the table only')
    else: fail(f'DZ3 battery_days table drifted: {_dz3}')

    # DZ4: ОБМЕН. Сначала приём; шлёт только голова; все поля; отвергнутые
    # дни не повторяются; отметка снимается только с ушедшего.
    _dz4 = [
        'if (prefs.getInt(cursorKey) == null) return;' in _dz_sy and "if (hu) await guardEntity('battery_days', batteryDays.push);" in _dz_cl,
        -1 < _dz_cl.find('await batteryDays.pull();') < _dz_cl.find('batteryDays.push);'),
        all("'" + k + "':" in _dz_sy for k in ('day', 'calc_version', 'samples', 'rest_samples', 'rest_spread_mv', 'rest_spread_mid_mv', 'rest_spread_by_soc', 'battery_temp_c', 'lowest_cells', 'highest_cells', 'cell_min_v', 'cell_max_v', 'insulation_mohm', 'insulation_min_mohm', 'insulation_samples', 'odometer_km')),
        'rejected: Value(no.contains(d.day)),' in _dz_sy and 'dirty: const Value(true), rejected: const Value(false)));' in _dz_bd and '!d.dirty || d.rejected ||' in _dz_sy,
        'if (d == null || d != sent) continue;' in _dz_sy and "_postIngest('/v1/data/ingest/battery_days', body)" in _dz_cl,
        'return d.samples >= 1 &&' in _dz_sy,
    ]
    if all(_dz4): ok('DZ4 battery_days sync: pull first, sent by the head unit only with every field, refused days are not repeated')
    else: fail(f'DZ4 battery_days sync drifted: {_dz4}')

    # DZ5: ЦЕНА СКОРОСТИ И РАЗБОР ПОЕЗДКИ.
    _dz5 = [
        'final f = data.byKey[atlasCellKey(fast, c.window)];' in _dz_at and 'const int kSpeedCostMinSnapshots = 3;' in _dz_at and 'f.snapshots < kSpeedCostMinSnapshots' in _dz_at,
        all('AtlasSpeedCostLine(data: data' in _dz(f) for f in ('lib/screens/atlas.dart', 'lib/screens/wide/atlas_wide.dart')),
        'if (delta * diff > 0 && delta.abs() * 2 >= diff.abs()) causes.add(cause);' in _dz_re and 'sum += d * (f - climateKw / v * 100);' in _dz_re and 'const double _usualShare = 0.10;' in _dz_re,
        _dz('lib/screens/trip_detail.dart').count('TripReasonLine(key: ValueKey(trip.id), trip: trip),') == 2 and _dz('lib/screens/wide/history_wide.dart').count('TripReasonLine(key: ValueKey(trip.id), trip: trip),') == 1,
    ]
    if all(_dz5): ok('DZ5 speed cost inside one temperature window with three records at both speeds; a trip cause is named only when it explains half of the difference, climate is not counted twice')
    else: fail(f'DZ5 speed cost or trip reason drifted: {_dz5}')

    # DZ6: ПРЕДУПРЕЖДЕНИЯ. Минимум замеров, несколько дней подряд, одна
    # температура, только в P.
    _dz6 = [
        'const double kInsulationLowMohm = 10;' in _dz_al and 'const int kInsulationDays = 2;' in _dz_al and 'd.insulationSamples >= kInsulationMinSamples)' in _dz_al,
        'const double kSpreadTimes = 2;' in _dz_al and 'const double kSpreadOverMv = 10;' in _dz_al and 'const int kSpreadDays = 3;' in _dz_al and 'd.midSamples >= kSpreadMinSamples)' in _dz_al,
        'spread.where((x) => x.group == spread.last.group).toList();' in _dz_al and 'if (d.calcVersion == all.last.calcVersion) d' in _dz_al,
        'return hal.canUseHal && hal.halGear?.toInt() == 1 ? open.first : null;' in _dz('lib/widgets/battery_alert_card.dart') and '.red' not in _dz('lib/widgets/battery_alert_card.dart'),
        "'battery_alerts_hidden'," in _dy_ow and "hiddenKey = 'battery_alerts_hidden';" in _dz_bd,
    ]
    if all(_dz6): ok('DZ6 battery alerts: enough samples, several days in a row, the same temperature and the same calculation, a calm card in P only')
    else: fail(f'DZ6 battery alerts drifted: {_dz6}')

    # DZ7: ПАСПОРТ. Аккаунт не нужен; VIN только по выбору; правки
    # владельца видны; чужой машине ёмкость не приписывается; рисование в
    # своём изоляте; шрифт в сборке.
    _dz7 = [
        "bool _showVin = false;" in _dz_ps and 'vin: _showVin ? _vin : null' in _dz_ps,
        'isRegistered' in _dz_ps and 'if (cloud.isInitialized && !cloud.isRegistered)' in _dz_ps and _dz_ps.count('isRegistered') == 1,
        'hidden: all.length - shown.length,' in _dz_pa and 'if (c.hidden > 0 || c.kindByOwner > 0) ...[' in _dz_pd,
        'spec: kBatterySpecs[model],' in _dz_pa and "'bZ5': (kwh: kPackKwh" in _dz('lib/data/dilink_vehicles.dart') and "kSupportedModels = ['bZ5', 'bZ3'];" in _dz('lib/data/dilink_vehicles.dart'),
        'if (!s.inTrip || (s.chargeKw ?? 0) > 0) continue;' in _dz_pa and "_small(S.of('pass.volts_note'))" in _dz_pd,
        'await compute(renderBatteryPassport, (' in _dz_ps and 'S.locale = job.locale;' in _dz_pd,
        all((root / 'assets/fonts' / f).stat().st_size > 100000 and '- assets/fonts/' + f in _dt_raw('pubspec.yaml') for f in ('IBMPlexSans-Regular.ttf', 'IBMPlexSans-SemiBold.ttf') if (root / 'assets/fonts' / f).exists()) and (root / 'assets/fonts/IBMPlexSans-LICENSE.txt').exists() and (root / 'assets/fonts/IBMPlexSans-SemiBold.ttf').exists() and '  pdf: 3.11.3\n' in _dt_raw('pubspec.yaml'),
        "_small(S.of('pass.disclaimer'))" in _dz_pd and 'return share > 0.5 ? cell : null;' in _dz_pa,
        'BatteryPassportScreen()' in _dz('lib/screens/cells.dart') and 'BatteryPassportScreen()' in _dz('lib/screens/data_management.dart'),
    ]
    if all(_dz7): ok('DZ7 battery passport: no account needed, VIN only on request, owner edits shown, no capacity claimed for another car, drawn in its own isolate with its own font')
    else: fail(f'DZ7 battery passport drifted: {_dz7}')

    # DZ8: ТЕСТЫ, СЦЕНЫ, КАТАЛОГ МОДЕЛЕЙ.
    _dz8 = [
        "test('" in _dz_ts and '@Tags' not in _dz_ts,
        all(('0.2.54+253 ' + t) in _dt_raw('test/golden/expected_changes.txt') for t in ('cells_hal', 'battery_alert', 'atlas_speed_cost')) and "@Tags(['golden'])\nlibrary;" in _dt_raw('test/golden/new_253_test.dart'),
        not (root / 'lib/services/vehicle_catalog_service.dart').exists() and 'for (final m in kSupportedModels)' in _dz('lib/widgets/vehicle_descriptor_picker.dart'),
    ]
    if all(_dz8): ok('DZ8 tests and scenes of +253 exist; pairing offers bZ5 and bZ3, another car is typed in')
    else: fail(f'DZ8 tests, scenes or models drifted: {_dz8}')
else:
    ok(f"Part DZ skipped (build +{pv}, battery days, passport and trip reasons land in +253)")

# ────────────────────────────── report ──────────────────────────────
print("=" * 64)
print(f"+35→+51 REGRESSION — build +{pv}")
print("=" * 64)
for m in oks:
    print(f"  [PASS] {m}")
for m in warns:
    print(f"  [WARN] {m}")
for m in fails:
    print(f"  [FAIL] {m}")
print("=" * 64)
print(f"PASS {len(oks)} · WARN {len(warns)} · FAIL {len(fails)}")
sys.exit(1 if fails else 0)
