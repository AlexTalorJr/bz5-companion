/// v0.1.29+100: reader for the byd `car_status` ContentProvider.
///
/// This is a self-contained service feature — vehicle health + maintenance
/// + fluid-reminder flags — read **directly from a head-unit-local
/// ContentProvider**. It does NOT use HAL, does NOT use UDS, and does NOT
/// need the dongle. It is therefore completely independent of
/// [ConnectionService] and [HalTelemetryService]; Honesty AA2 is untouched
/// (this file never references either, and neither references it).
///
/// Availability: the provider lives in the head-unit system image. On a
/// phone the authority does not resolve and the native side returns
/// `available=false` with an empty map — the UI shows an honest empty
/// state. The Status screen is gated to the head unit anyway (via
/// HalTelemetryService.canUseHal, the same "are we on the HU?" signal), so
/// in practice this is only ever queried where it can succeed.
///
/// Source spec: Друг 3 (recon) `CarStatusProviderReadProbe`, 2026-06-27.
/// Field replay values (parked, odo ≈ 4347): car_status_issue=[],
/// issue_num=0, maintenance_mile=20001, all *_no_prompt=0.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_car_channel.dart';

/// One fluid reminder flag as surfaced on the Status screen.
///
/// Polarity note: the raw `*_no_prompt` flags read 0 on the field sample.
/// Друг 3 flags the polarity as UNCONFIRMED (0 = reminders on? or 0 = no
/// problem?). We deliberately do NOT claim "reminders on/off". We present
/// 0 as "ok / no problem flagged" per the owner's reading, and anything
/// non-zero as "attention" so a real future fault still surfaces loudly.
@immutable
class FluidFlag {
  final String key;
  final String label;
  final String? raw;

  const FluidFlag({required this.key, required this.label, this.raw});

  /// Field sample shows all flags = "0". We treat 0 (and null/empty) as
  /// "ok"; any other value as "needs attention". This is intentionally
  /// conservative: if the provider ever reports a non-zero value we show
  /// it rather than silently calling it fine.
  bool get isOk {
    final r = raw?.trim();
    if (r == null || r.isEmpty) return true;
    return r == '0';
  }
}

/// v0.2.52+251: одна неисправность из `car_status_issue` (JSON-список
/// объектов {mIssueId, mIssueColor, mIssueTime(мс)}). Названий машина не
/// отдаёт, смысл уровня не документирован — показываем как есть.
@immutable
class CarIssue {
  final String id;
  final String? color;
  final DateTime? since;
  const CarIssue({required this.id, this.color, this.since});

  /// null — строка не разобралась как список; элементы без номера
  /// пропускаются (их наличие видно по [CarStatus.issueNum]).
  static List<CarIssue>? parse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is! List) return null;
      return [
        for (final it in list)
          if (it is Map && it['mIssueId'] != null)
            CarIssue(
                id: '${it['mIssueId']}',
                color: it['mIssueColor']?.toString(),
                since: _time(it['mIssueTime'])),
      ];
    } catch (_) {
      return null;
    }
  }

  /// Метка только в окне 2000…2100: секунды вместо миллисекунд дали бы
  /// 1970-й год (+211).
  static DateTime? _time(Object? ms) {
    if (ms is! num) return null;
    final v = ms.toInt();
    if (v < 946684800000 || v > 4102444800000) return null;
    return DateTime.fromMillisecondsSinceEpoch(v);
  }
}

/// Parsed, UI-ready snapshot of the `car_status` table.
@immutable
class CarStatus {
  /// True when the provider was reachable and returned rows. False on a
  /// phone (no such provider) or if the query was refused/threw.
  final bool available;

  /// Number of active vehicle issues (`car_status_issue_num`). null if the
  /// key was absent.
  final int? issueNum;

  /// Raw `car_status_issue` value (e.g. "[]" when empty, or a list-ish
  /// string when populated). Kept raw — we only know the empty shape from
  /// the field sample.
  final String? issueRaw;

  /// v0.2.52+251: разобранный список; null — разобрать не удалось.
  final List<CarIssue>? issues;

  /// Номера, которые владелец отметил известными.
  final Set<String> knownIds;

  /// Maintenance mileage THRESHOLD in km (`car_status_maintenance_mile`).
  /// This is the absolute odometer at which the next service is due, NOT a
  /// remaining distance — remaining is computed against the live odometer.
  final int? maintenanceMileThresholdKm;

  /// Raw maintenance-time value (`car_status_maintenance_time`). Semantics
  /// UNCONFIRMED (days? interval?) — we store it but do NOT render a
  /// "days remaining" until Друг 3's second-sample test resolves it.
  final String? maintenanceTimeRaw;

  /// Fluid reminder flags, in display order.
  final List<FluidFlag> fluids;

  /// Diagnostic summary string from the native side (for debugging).
  final String? summary;

  const CarStatus({
    required this.available,
    this.issueNum,
    this.issueRaw,
    this.issues,
    this.knownIds = const {},
    this.maintenanceMileThresholdKm,
    this.maintenanceTimeRaw,
    this.fluids = const [],
    this.summary,
  });

  /// True when the vehicle reports zero active issues. Drives the green
  /// "no errors" health banner. When [issueNum] is null (key missing) we
  /// do NOT claim healthy — return false so the UI shows "unknown".
  bool get isHealthy => issueNum != null && issueNum == 0;

  /// Whether we have enough to show the health banner at all.
  bool get hasHealthSignal => available && issueNum != null;

  /// Тот же снимок с другими отметками.
  CarStatus withKnown(Set<String> ids) => CarStatus(
        available: available,
        issueNum: issueNum,
        issueRaw: issueRaw,
        issues: issues,
        knownIds: ids,
        maintenanceMileThresholdKm: maintenanceMileThresholdKm,
        maintenanceTimeRaw: maintenanceTimeRaw,
        fluids: fluids,
        summary: summary,
      );

  /// v0.2.52+251: все неисправности отмечены известными. Одна
  /// неотмеченная или не попавшая в список (счётчик больше списка) —
  /// уже тревога.
  bool get allIssuesKnown {
    final n = issueNum;
    final list = issues;
    if (n == null || n <= 0 || list == null || list.length < n) return false;
    return list.every((i) => knownIds.contains(i.id));
  }

  /// Km to next service given a live odometer reading; negative — overdue
  /// by that many km (v0.2.52+251, before that overdue came out as null and
  /// the screen asked for an odometer). null — no threshold or odometer.
  int? remainingKmToService(double? odometerKm) {
    final t = maintenanceMileThresholdKm;
    if (t == null || odometerKm == null) return null;
    return t - odometerKm.round();
  }

  /// An unavailable snapshot (phone / provider absent / error).
  static const CarStatus unavailable = CarStatus(available: false);
}

/// Reads and parses the `car_status` provider on demand. Stateless beyond
/// a cached last-good snapshot; the Status screen calls [refresh] on open
/// and on pull-to-refresh, the dashboard card once a minute (v0.2.52+251:
/// a new fault must show up while the card is on screen).
class CarStatusService extends ChangeNotifier {
  CarStatus _status = CarStatus.unavailable;
  bool _loading = false;
  int _misses = 0; // v0.2.52+251: сбоев подряд
  DateTime? _lastFetch;

  CarStatus get status => _status;
  bool get loading => _loading;
  DateTime? get lastFetch => _lastFetch;

  /// Fluid keys in the order Друг 3 documented them, with display
  /// labels resolved by the caller (we keep keys here; the UI maps to
  /// localized strings so this service stays l10n-free).
  ///
  /// v0.1.29+101: engine_oil and at_fluid are deliberately EXCLUDED. The
  /// car_status provider is a generic BYD table that lists them for ICE/PHEV
  /// models, but the BZ5 is a pure BEV — it has no engine oil and no
  /// (multi-speed) transmission fluid, so showing those rows is misleading.
  /// We only surface fluids the car actually has.
  ///
  /// v0.2.52+251: `tyre_pressure_guidance_no_prompt` убран. Признак не
  /// связан с давлением: на зимнем комплекте без датчиков экран машины
  /// показывал прочерки у всех колёс, а здесь оставалось бы «в норме».
  static const List<String> fluidKeys = [
    'dicare_brake_fluid_no_prompt',
    'dicare_battery_coolant_no_prompt',
    'dicare_motor_coolant_no_prompt',
  ];

  /// Query the provider and parse. Safe to call repeatedly. Never throws —
  /// failure resolves to an `unavailable` snapshot.
  Future<void> refresh() async {
    _loading = true;
    notifyListeners();
    try {
      final map = await NativeCarChannel.instance.queryCarStatus();
      if (map?['available'] != true && _status.available && ++_misses < 3) {
        return; // один-два сбоя подряд: держим последний снимок
      }
      _misses = 0;
      final prefs = await SharedPreferences.getInstance();
      final known = {...?prefs.getStringList(knownIssuesKey)};
      final parsed = _parse(map);
      await _forgetGone(parsed, known, prefs);
      _status = parsed.withKnown(known);
      _logIssues(_status);
    } catch (e) {
      if (!_status.available || ++_misses >= 3) {
        _status = CarStatus.unavailable;
      }
    } finally {
      _loading = false;
      _lastFetch = DateTime.now();
      notifyListeners();
    }
  }

  // ── v0.2.52+251 — ИЗВЕСТНЫЕ НЕИСПРАВНОСТИ ──
  //
  // Поле 22.12: две неисправности (LDA и PCS по экрану машины) держат
  // красную карточку постоянно, и третья отличалась бы от них только
  // цифрой. Владелец отмечает неисправность известной — карточка
  // становится жёлтой, но не зелёной; любая новая снова красная.

  static const String knownIssuesKey = 'car_known_issues';

  /// Сколько номер должен отсутствовать, чтобы отметка снялась. После
  /// включения машины список может прийти пустым на время самопроверки,
  /// и снятие сразу сбрасывало бы отметку каждую поездку.
  static const Duration goneAfter = Duration(minutes: 10);

  /// Общие для карточки дашборда и экрана: процесс один, отметки одни.
  static final Map<String, Stopwatch> _absent = {};

  /// Время с прошлого опроса. Долгий перерыв — не наблюдавшееся
  /// отсутствие: отсчёт начинается заново.
  static final Stopwatch _sinceLook = Stopwatch();
  static String? _loggedIssues;

  Future<void> setIssueKnown(String id, bool known) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = {...?prefs.getStringList(knownIssuesKey)};
    if (known) {
      ids.add(id);
    } else {
      ids.remove(id);
    }
    _absent.remove(id);
    await prefs.setStringList(knownIssuesKey, ids.toList()..sort());
    // Сразу, не дожидаясь ответа машины.
    _status = _status.withKnown(ids);
    notifyListeners();
  }

  /// Снять отметки с пропавших: и в настройках, и в [known].
  static Future<void> _forgetGone(
      CarStatus st, Set<String> known, SharedPreferences prefs) async {
    final list = st.issues;
    // Списка нет или он короче счётчика — об отсутствии судить нельзя.
    if (known.isEmpty ||
        list == null ||
        st.issueNum == null ||
        list.length < st.issueNum!) {
      return;
    }
    if (_sinceLook.elapsed > const Duration(minutes: 3)) _absent.clear();
    _sinceLook
      ..reset()
      ..start();
    final now = {for (final i in list) i.id};
    final gone = <String>[];
    for (final id in known) {
      if (now.contains(id)) {
        _absent.remove(id);
      } else {
        final w = _absent.putIfAbsent(id, () => Stopwatch()..start());
        if (w.elapsed >= goneAfter) gone.add(id);
      }
    }
    if (gone.isEmpty) return;
    known.removeAll(gone);
    gone.forEach(_absent.remove);
    await prefs.setStringList(knownIssuesKey, known.toList()..sort());
    debugPrint('CarStatus: known mark dropped, issue gone: $gone');
  }

  /// Строка в журнал при каждом изменении списка: в экспорте видны коды.
  static void _logIssues(CarStatus st) {
    if (!st.available) return;
    final raw = st.issueRaw ?? '-';
    final line = 'n=${st.issueNum ?? '-'} known=${st.knownIds.toList()..sort()} '
        '${raw.length > 400 ? '${raw.substring(0, 400)}…' : raw}';
    if (line == _loggedIssues) return;
    _loggedIssues = line;
    debugPrint('CarStatus: issues $line');
  }

  CarStatus _parse(Map<String, dynamic>? map) {
    if (map == null) return CarStatus.unavailable;
    final available = map['available'] == true;
    if (!available) {
      return CarStatus(available: false, summary: map['summary'] as String?);
    }
    final kvRaw = map['kv'];
    final kv = <String, String>{};
    if (kvRaw is Map) {
      kvRaw.forEach((k, v) {
        if (k != null) kv['$k'] = v == null ? '' : '$v';
      });
    }

    int? parseIntKey(String key) {
      final v = kv[key];
      if (v == null) return null;
      return int.tryParse(v.trim());
    }

    final fluids = <FluidFlag>[];
    for (final key in fluidKeys) {
      // Only include a flag if the provider actually has the key — we
      // never fabricate a "fine" row for a key the firmware didn't send.
      if (kv.containsKey(key)) {
        fluids.add(FluidFlag(key: key, label: key, raw: kv[key]));
      }
    }

    return CarStatus(
      available: true,
      issueNum: parseIntKey('car_status_issue_num'),
      issueRaw: kv['car_status_issue'],
      issues: CarIssue.parse(kv['car_status_issue']),
      maintenanceMileThresholdKm: parseIntKey('car_status_maintenance_mile'),
      maintenanceTimeRaw: kv['car_status_maintenance_time'],
      fluids: fluids,
      summary: map['summary'] as String?,
    );
  }
}
