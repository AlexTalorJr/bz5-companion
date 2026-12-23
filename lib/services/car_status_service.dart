/// v0.1.29+100: reader for the byd `car_status` ContentProvider.
///
/// This is a self-contained service feature — vehicle health and
/// maintenance — read **directly from a head-unit-local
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
///
/// v0.2.53+252: карточки жидкостей больше нет. Ключи `*_no_prompt` значат
/// «подсказка отключена» (Друг 3, 23.12), о самих жидкостях они не говорят.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/car_issues.dart';
import 'native_car_channel.dart';

/// v0.2.52+251: одна неисправность из `car_status_issue` (JSON-список
/// объектов {mIssueId, mIssueColor, mIssueTime(мс)}). Названия — в
/// car_issues.dart. `mIssueColor` не читается: в прошивке это константа 2
/// у всех ошибок. `mIssueTime` машина ставит заново при каждом включении.
@immutable
class CarIssue {
  final String id;
  final DateTime? since;
  const CarIssue({required this.id, this.since});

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

  /// Таблица названий снята с этой машины (BZ5).
  final bool tableApplies;

  /// Maintenance mileage THRESHOLD in km (`car_status_maintenance_mile`).
  /// This is the absolute odometer at which the next service is due, NOT a
  /// remaining distance — remaining is computed against the live odometer.
  final int? maintenanceMileThresholdKm;

  /// Raw maintenance-time value (`car_status_maintenance_time`). Semantics
  /// UNCONFIRMED (days? interval?) — we store it but do NOT render a
  /// "days remaining" until Друг 3's second-sample test resolves it.
  final String? maintenanceTimeRaw;

  /// Diagnostic summary string from the native side (for debugging).
  final String? summary;

  const CarStatus({
    required this.available,
    this.issueNum,
    this.issueRaw,
    this.issues,
    this.knownIds = const {},
    this.tableApplies = false,
    this.maintenanceMileThresholdKm,
    this.maintenanceTimeRaw,
    this.summary,
  });

  /// True when the vehicle reports zero active issues. Drives the green
  /// "no errors" health banner. When [issueNum] is null (key missing) we
  /// do NOT claim healthy — return false so the UI shows "unknown".
  bool get isHealthy => faultCount == 0;

  bool _isFault(CarIssue i) =>
      carIssueInfo(i.id, tableApplies: tableApplies).fault;

  /// Неисправности из списка; null — список не разобрался.
  List<CarIssue>? get faults => issues?.where(_isFault).toList();

  /// Сообщения машины: дверь, холодная батарея и подобное.
  List<CarIssue> get notices => [
        for (final i in issues ?? const <CarIssue>[])
          if (!_isFault(i)) i
      ];

  /// Сколько неисправностей. Счётчик машины считает и сообщения, поэтому
  /// берётся список; чего в списке не хватает до счётчика — тоже
  /// неисправности. null — неизвестно.
  int? get faultCount {
    final n = issueNum, list = issues;
    if (list == null) return n;
    final missing = n == null || n <= list.length ? 0 : n - list.length;
    if (n == null && list.isEmpty) return null;
    return faults!.length + missing;
  }

  /// Отмечена и отметка для этого номера разрешена.
  bool isKnown(CarIssue i) =>
      knownIds.contains(i.id) &&
      carIssueInfo(i.id, tableApplies: tableApplies).canBeKnown;

  /// Ещё не отмеченные неисправности — их называет карточка дашборда.
  List<CarIssue> get newFaults => [
        for (final i in faults ?? const <CarIssue>[])
          if (!isKnown(i)) i
      ];

  /// Whether we have enough to show the health banner at all.
  bool get hasHealthSignal => available && faultCount != null;

  /// Тот же снимок с другими отметками.
  CarStatus withKnown(Set<String> ids) => CarStatus(
        available: available,
        issueNum: issueNum,
        issueRaw: issueRaw,
        issues: issues,
        knownIds: ids,
        tableApplies: tableApplies,
        maintenanceMileThresholdKm: maintenanceMileThresholdKm,
        maintenanceTimeRaw: maintenanceTimeRaw,
        summary: summary,
      );

  /// v0.2.52+251: все неисправности отмечены известными. Одна
  /// неотмеченная или не попавшая в список (счётчик больше списка) —
  /// уже тревога.
  bool get allIssuesKnown {
    final n = faultCount, list = faults;
    if (n == null || n <= 0 || list == null || list.length < n) return false;
    return list.every(isKnown);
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
      final parsed = _parse(map, await _isBz5());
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

  /// Машина определяется один раз за процесс. Не BZ5 или не ответила —
  /// без названий: чужая таблица хуже номера.
  static bool? _bz5;

  @visibleForTesting
  static void forgetPlatform() => _bz5 = null;

  static Future<bool> _isBz5() async {
    if (_bz5 != null) return _bz5!;
    try {
      final id = (await NativeCarChannel.instance
          .halActivePlatform()
          .timeout(const Duration(seconds: 3)))['platformId'];
      if (id == null || id == 'UNKNOWN') return false;
      return _bz5 = id == 'BZ5';
    } catch (_) {
      return false;
    }
  }

  CarStatus _parse(Map<String, dynamic>? map, bool bz5) {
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

    return CarStatus(
      available: true,
      issueNum: parseIntKey('car_status_issue_num'),
      issueRaw: kv['car_status_issue'],
      issues: kv.containsKey('car_status_issue')
          ? CarIssue.parse(kv['car_status_issue'])
          : null,
      tableApplies: bz5,
      maintenanceMileThresholdKm: parseIntKey('car_status_maintenance_mile'),
      maintenanceTimeRaw: kv['car_status_maintenance_time'],
      summary: map['summary'] as String?,
    );
  }
}
