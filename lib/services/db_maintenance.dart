/// v0.2.52+251 — СРОК ХРАНЕНИЯ ЗАМЕРОВ HAL И РАЗМЕР ФАЙЛА БАЗЫ.
///
/// До +251 чистка звалась из двух закрытий поездки и из настройки. На
/// голове поездку почти всегда закрывает следующий запуск: голова глушит
/// процесс раньше, чем кончаются 10 минут стоянки. Экспорт 22.12: так
/// закрыты 99 поездок из 105 с 26.11, срок стоял 7 суток, а лежало 26
/// суток — 1,58 млн лишних строк, файл 230 МБ. Кроме того, удаление
/// строк файл не уменьшает: SQLite держит пустые страницы у себя.
///
/// Теперь одно место: через [firstDelay] после запуска (брошенные поездки
/// к этому времени закрыты, их итоги посчитаны), дальше раз в сутки
/// жизни процесса, по смене срока и перед экспортом. Сжатие — когда
/// пустого места много и только когда [_canCompact] говорит «стоянка»:
/// на время сжатия остальные запросы к базе ждут.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/database.dart';

/// Что показать в «Данных».
typedef DbStorageInfo = ({int bytes, DateTime? oldest, DateTime? lastCleanAt});

class DbMaintenance {
  /// [lastSampleBefore] — время последнего замера ПРОШЛОГО запуска,
  /// прочитанное до старта потока HAL; null — замеров не было.
  DbMaintenance(this._db,
      {required bool Function() canCompact,
      required DateTime? lastSampleBefore,
      Future<bool> Function()? beforeClean})
      : _canCompact = canCompact,
        _beforeClean = beforeClean,
        _lastSampleBefore = lastSampleBefore;

  final AppDatabase _db;
  final bool Function() _canCompact;

  /// v0.2.54+253: свести замеры, пока их не стёрли (дневные итоги батареи).
  /// false — не сведены: тогда граница отодвигается на [seriesGrace], и
  /// день не пропадает, а база при постоянном сбое всё же не растёт вечно.
  final Future<bool> Function()? _beforeClean;
  final DateTime? _lastSampleBefore;
  final Stopwatch _alive = Stopwatch()..start();

  static const String retentionKey = 'hal_retention_days';
  static const String lastCleanKey = 'db_last_clean_ms';

  /// Литерал повторяет `_kTsGenWatermark` в CloudSyncService (гейт DX3).
  static const String seriesWatermarkKey = 'cloud_tsgen_watermark';

  /// Насколько дольше срока ждать поездку, чьи графики ещё не построены
  /// для облака (нет связи, обмен выключен).
  static const Duration seriesGrace = Duration(days: 30);

  static const Duration firstDelay = Duration(minutes: 2);
  static const Duration checkEvery = Duration(minutes: 5);
  static const Duration cleanEvery = Duration(hours: 24);

  /// Сжимать, если пустого не меньше 20 МБ и не меньше пятой части файла.
  static bool worthCompacting(int bytes, int freeBytes) =>
      freeBytes >= 20 * 1024 * 1024 && freeBytes * 5 >= bytes;

  Timer? _timer;

  /// Сжатие по таймеру не удалось (например, нет места) — до следующего
  /// запуска не повторять: каждая попытка пишет копию базы.
  bool _compactFailed = false;

  /// Монотонные часы: дата на голове бывает неверной.
  final Stopwatch _sinceClean = Stopwatch();

  /// Работы идут по одной: экспорт не должен застать чистку на середине.
  Future<void> _queue = Future<void>.value();

  void start() {
    _timer ??= Timer(firstDelay, () {
      unawaited(_tick());
      _timer = Timer.periodic(checkEvery, (_) => unawaited(_tick()));
    });
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _tick() => _serial(() async {
        if (!_sinceClean.isRunning || _sinceClean.elapsed >= cleanEvery) {
          await _clean('timer');
        }
        await _compactIfWorth('timer');
      });

  /// Перед экспортом: архив несёт файл базы целиком.
  Future<void> beforeExport() => _serial(() async {
        await _clean('export');
        await _compactIfWorth('export');
      });

  /// Новый срок (0 — хранить всё) действует сразу. Возвращает число
  /// удалённых строк.
  Future<int> setRetentionDays(int days) async {
    // До очереди: выбор не должен пропасть, если идущая чистка долгая.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(retentionKey, days);
    return _serial(() async {
      final n = await _clean('setting');
      await _compactIfWorth('setting');
      return n;
    });
  }

  Future<DbStorageInfo> storageInfo() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(lastCleanKey);
    return (
      bytes: (await _db.fileUsage()).bytes,
      oldest: await _db.oldestRotatedHalSampleAt(),
      lastCleanAt: ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms),
    );
  }

  Future<T> _serial<T>(Future<T> Function() job) {
    final run = _queue.then((_) => job());
    _queue = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// Удалить замеры старше срока. Сбой не мешает вызвавшему.
  Future<int> _clean(String why) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final days = prefs.getInt(retentionKey) ?? 0;
      if (days <= 0) return 0;
      // Точка отсчёта — раннее из «сейчас» и конца прошлого запуска плюс
      // время жизни этого: часы, убежавшие вперёд, успевают пометить собой
      // новые строки, и по ним скачка не видно. Долгий простой машины
      // только откладывает чистку до следующего запуска.
      final before = _lastSampleBefore;
      if (before == null) return 0;
      final now = DateTime.now();
      final known = before.add(_alive.elapsed);
      final from = known.isBefore(now) ? known : now;
      var cutoff =
          await _keepUnsentSeries(from.subtract(Duration(days: days)), prefs);
      if (!(await _beforeClean?.call() ?? true)) {
        debugPrint('DbMaint: battery days not ready, keeping samples longer');
        cutoff = cutoff.subtract(seriesGrace);
      }
      final n = await _db.rotateHalSamples(cutoff, now: from);
      _sinceClean
        ..reset()
        ..start();
      await prefs.setInt(lastCleanKey, now.millisecondsSinceEpoch);
      final u = await _db.fileUsage();
      debugPrint('DbMaint: cleaned ($why) $n rows older than $days d, '
          'file ${_mb(u.bytes)} MB, empty ${_mb(u.freeBytes)} MB');
      return n;
    } catch (e) {
      debugPrint('DbMaint: clean ($why) failed — $e');
      return 0;
    }
  }

  /// Графики поездок для облака строит CloudSyncService из этих же
  /// замеров, и только при связи. Первая поездка, до которой он не дошёл,
  /// отодвигает границу, но не дальше [seriesGrace]. Облаком не
  /// пользовались — водяного знака нет, граница прежняя.
  Future<DateTime> _keepUnsentSeries(
      DateTime cutoff, SharedPreferences prefs) async {
    final wm = prefs.getInt(seriesWatermarkKey);
    if (wm == null) return cutoff;
    final next = await _db.getTripsAfter(wm, 1);
    if (next.isEmpty || !next.first.startedAt.isBefore(cutoff)) return cutoff;
    final limit = cutoff.subtract(seriesGrace);
    final start = next.first.startedAt;
    return start.isAfter(limit) ? start : limit;
  }

  Future<void> _compactIfWorth(String why) async {
    if (why == 'timer' && _compactFailed) return;
    try {
      final before = await _db.fileUsage();
      if (!worthCompacting(before.bytes, before.freeBytes)) return;
      if (!_canCompact()) return;
      final clock = Stopwatch()..start();
      await _db.compactFile();
      final after = await _db.fileUsage();
      debugPrint('DbMaint: compacted ($why) ${_mb(before.bytes)} → '
          '${_mb(after.bytes)} MB in ${clock.elapsed.inSeconds} s');
    } catch (e) {
      _compactFailed = true;
      debugPrint('DbMaint: compact ($why) failed — $e');
    }
  }

  static String _mb(int b) => (b / (1024 * 1024)).toStringAsFixed(1);
}
