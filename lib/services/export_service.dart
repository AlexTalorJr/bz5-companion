import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

import '../data/database.dart';
import 'app_diag_log.dart';
import 'energy_dump_store.dart';
import 'import_service.dart';
import 'native_car_channel.dart';
import 'theme_probe.dart';

/// v0.1.11: bundles all app data into one timestamped zip and hands it off
/// to the system share sheet for the user to save (e.g. to a USB flash via
/// the head unit's "Files" app, or to Google Drive / Telegram / email).
///
/// v0.1.13: added [exportToDownloads] path. Toyota BZ5 head unit launcher
/// does NOT register a share-sheet handler (system reports "no application
/// can perform this action" when share is invoked). For that platform we
/// instead write the zip straight to /storage/emulated/0/Download/, where
/// the user can find it via Toyota's built-in "Проводник" / file manager
/// and copy to USB flash from there.
///
/// Format inside the zip:
///   metadata.json            — schema version, export timestamp, table counts
///   trips.csv                — one row per trip with all aggregates
///   snapshots.csv            — long-term snapshots for trends
///   samples.sqlite           — raw drift DB copy (compact, opens in DB Browser)
///   sweep_runs.csv           — sweep run headers
///   sweep_results.csv        — sweep probe results
///   live_log_sessions.csv    — live-log session headers (v0.1.15+)
///   live_log_entries.csv     — live-log time-series entries (v0.1.15+)
///   prefs.json               — travelling settings (v0.1.81+180)
///   car_status.json          — the whole car_status table (v0.2.53+252)
///
/// v0.1.81+180: the archive stops being a dump and becomes a RESTORE
/// POINT — see `import_service.dart`. Two additions serve that and
/// nothing else: `prefs.json` (owner/car settings + the keys that
/// describe this database, never device identity or sync bookkeeping)
/// and a fixed-name copy of the zip. The copy exists because after an
/// uninstall the app cannot know the timestamp of the last export, and
/// listing public Downloads may return nothing on this firmware — a
/// constant name is readable by direct path.
/// ГЕОМЕТРИЯ ЭКРАНА, ПРИЕЗЖАЮЩАЯ САМА. v0.1.97+196.
///
/// +193 научил приложение замерять размер экрана, но строка уходила
/// только в журнал приложения — а он выгружается ОТДЕЛЬНОЙ кнопкой,
/// которую в поле не нажимают. За два визита число так и не доехало, и
/// разбор фотографии 05.08 дал ответ, расходящийся с тем, что записано
/// в `responsive.dart` (2175 × 1224). Спор о размере холста нельзя
/// решать фотографией.
///
/// Отсюда: те же три числа кладутся в `metadata.json` внутри архива
/// экспорта — файла, который владелец присылает и так. Отдельного
/// действия не требуется, лишнего похода к машине тоже.
///
/// Держится здесь, а не в `home.dart`, чтобы экспорт не зависел от
/// экрана: заполняет `home`, читает экспорт, и стрелка идёт в одну
/// сторону. Пусто до первой сборки кадра — тогда ключа в metadata
/// просто нет, и это честнее выдуманного значения.
class ScreenGeometry {
  ScreenGeometry._();

  static int? widthDp;
  static int? heightDp;
  static double? dpr;

  /// Снимок для `metadata.json`; `null`, пока кадр не собран ни разу.
  static Map<String, Object?>? snapshot() {
    final w = widthDp;
    final h = heightDp;
    final d = dpr;
    if (w == null || h == null || d == null) return null;
    return {'width_dp': w, 'height_dp': h, 'dpr': d};
  }
}

class ExportService {
  final AppDatabase db;
  ExportService(this.db);

  /// v0.2.19+218: archive entry with the in-app debugPrint ring
  /// ([AppDiagLog]). Named here, not in ImportService, because the import
  /// never reads it — it is for the person opening the zip.
  static const String kAppLogEntry = 'app_log.txt';

  /// Public method: build zip + open system share sheet.
  /// Works on phones (Telegram, Drive, Email etc.).
  /// On Toyota head unit the share sheet may be empty — use
  /// [exportToDownloads] instead.
  Future<ExportResult> exportAll({
    bool includeSamples = true,
    bool includeSweeps = true,
    bool includeSnapshots = true,
    bool includeTrips = true,
    bool includeLiveLogs = true,
    void Function(String stage)? onProgress,
  }) async {
    final built = await _buildZip(
      includeSamples: includeSamples,
      includeSweeps: includeSweeps,
      includeSnapshots: includeSnapshots,
      includeTrips: includeTrips,
      includeLiveLogs: includeLiveLogs,
      onProgress: onProgress,
      destDir: await getTemporaryDirectory(),
    );

    onProgress?.call('sharing');
    // ignore: deprecated_member_use
    final shareResult = await Share.shareXFiles(
      [
        XFile(
          built.zipPath,
          mimeType: 'application/zip',
          name: p.basename(built.zipPath),
        ),
      ],
      subject: 'BZ5 Companion export — ${built.timestamp}',
      text: 'Battery & trip data export from BZ5 Companion.',
    );

    return ExportResult(
      zipPath: built.zipPath,
      sizeBytes: built.sizeBytes,
      counts: built.counts,
      destinationKind: ExportDestinationKind.share,
      sharedSuccessfully: shareResult.status == ShareResultStatus.success,
    );
  }

  /// Public method: build zip and write it directly to the public Downloads
  /// folder (/storage/emulated/0/Download/). User can then access it via any
  /// file manager including Toyota's built-in "Проводник".
  ///
  /// Falls back to app's external files dir if Downloads is not writable
  /// (some Android storage policies restrict legacy paths even with
  /// MANAGE_EXTERNAL_STORAGE off).
  Future<ExportResult> exportToDownloads({
    bool includeSamples = true,
    bool includeSweeps = true,
    bool includeSnapshots = true,
    bool includeTrips = true,
    bool includeLiveLogs = true,
    void Function(String stage)? onProgress,
  }) async {
    // Try public Downloads first. If we can't write there (Android 11+
    // scoped storage restrictions), fall back to app's external Downloads.
    final destDir = await _resolveDownloadsDir();

    final built = await _buildZip(
      includeSamples: includeSamples,
      includeSweeps: includeSweeps,
      includeSnapshots: includeSnapshots,
      includeTrips: includeTrips,
      includeLiveLogs: includeLiveLogs,
      onProgress: onProgress,
      destDir: destDir,
    );

    return ExportResult(
      zipPath: built.zipPath,
      sizeBytes: built.sizeBytes,
      counts: built.counts,
      destinationKind: ExportDestinationKind.downloads,
      writeWarning: built.writeWarning,
      sharedSuccessfully: false,
    );
  }

  /// Internal: build zip in [destDir]. Returns a _BuildResult so callers
  /// know the final path / size / counts.
  Future<_BuildResult> _buildZip({
    required bool includeSamples,
    required bool includeSweeps,
    required bool includeSnapshots,
    required bool includeTrips,
    required bool includeLiveLogs,
    required Directory destDir,
    void Function(String stage)? onProgress,
  }) async {
    final ts = DateFormat('yyyyMMdd-HHmmss').format(DateTime.now());
    final zipPath = p.join(destDir.path, 'bz5_export_$ts.zip');

    final counts = <String, int>{};
    final archive = Archive();

    if (includeTrips) {
      onProgress?.call('trips');
      final trips = await db.getAllTrips();
      counts['trips'] = trips.length;
      final csv = _tripsToCsv(trips);
      final bytes = utf8.encode(csv);
      archive.addFile(ArchiveFile('trips.csv', bytes.length, bytes));
    }

    if (includeSnapshots) {
      onProgress?.call('snapshots');
      final snapshots = await db.getAllSnapshots();
      counts['snapshots'] = snapshots.length;
      final csv = _snapshotsToCsv(snapshots);
      final bytes = utf8.encode(csv);
      archive.addFile(ArchiveFile('snapshots.csv', bytes.length, bytes));
    }

    if (includeSweeps) {
      onProgress?.call('sweeps');
      final runs = await db.getAllSweepRuns();
      counts['sweep_runs'] = runs.length;
      archive.addFile(ArchiveFile(
        'sweep_runs.csv',
        0,
        utf8.encode(_sweepRunsToCsv(runs)),
      ));
      final allResults = <SweepResult>[];
      for (final r in runs) {
        allResults.addAll(await db.getSweepResults(r.id));
      }
      counts['sweep_results'] = allResults.length;
      archive.addFile(ArchiveFile(
        'sweep_results.csv',
        0,
        utf8.encode(_sweepResultsToCsv(allResults)),
      ));
    }

    if (includeLiveLogs) {
      onProgress?.call('live_logs');
      final sessions = await db.getAllLiveLogSessions();
      counts['live_log_sessions'] = sessions.length;
      archive.addFile(ArchiveFile(
        'live_log_sessions.csv',
        0,
        utf8.encode(_liveLogSessionsToCsv(sessions)),
      ));
      final allEntries = <LiveLogEntry>[];
      for (final s in sessions) {
        allEntries.addAll(await db.getLiveLogEntries(s.id));
      }
      counts['live_log_entries'] = allEntries.length;
      archive.addFile(ArchiveFile(
        'live_log_entries.csv',
        0,
        utf8.encode(_liveLogEntriesToCsv(allEntries)),
      ));
    }

    if (includeSamples) {
      onProgress?.call('samples');
      counts['samples'] = await db.countAllSamples();
      final dbFile = await _findDatabaseFile();
      if (dbFile != null && await dbFile.exists()) {
        final bytes = await dbFile.readAsBytes();
        archive.addFile(ArchiveFile('samples.sqlite', bytes.length, bytes));
      } else {
        debugPrint('ExportService: db file not found, falling back to CSV');
        final samples = await db.getAllSamples();
        archive.addFile(ArchiveFile(
          'samples.csv',
          0,
          utf8.encode(_samplesToCsv(samples)),
        ));
      }
      // v0.1.29+87: HAL/BigData diagnostic samples. The .sqlite copy above
      // already carries the hal_samples table, but emit a CSV too so the
      // HAL stream is readable without opening the DB.
      final halSamples = await db.getAllHalSamples();
      counts['hal_samples'] = halSamples.length;
      archive.addFile(ArchiveFile(
        'hal_samples.csv',
        0,
        utf8.encode(_halSamplesToCsv(halSamples)),
      ));
    }

    // v0.1.81+180: переезжающие настройки. Пишутся ВСЕГДА, не под
    // флагом: они весят десятки байт, а их отсутствие обнаруживается
    // только при восстановлении — то есть в единственный момент, когда
    // исправить уже нечем.
    onProgress?.call('settings');
    var prefsCount = 0;
    try {
      final blob = await ImportService.collectPrefs();
      final entries = blob['entries'];
      prefsCount = entries is List ? entries.length : 0;
      final prefsBytes =
          utf8.encode(const JsonEncoder.withIndent('  ').convert(blob));
      archive.addFile(ArchiveFile(
        ImportService.kPrefsEntry,
        prefsBytes.length,
        prefsBytes,
      ));
    } catch (e) {
      debugPrint('Export: settings skipped — $e');
    }

    // v0.2.19+218: the in-app debugPrint ring rides along, always, like the
    // settings above. Until now the ring left the device only by hand from
    // the App Diagnostics screen — a separate step nobody takes while the
    // car is being packed up. Every field export is analysed off-device
    // anyway, so the last [AppDiagLog.capacity] lines belong next to the
    // tables they explain: a trip row that failed to open, a sync that was
    // refused, an uncaught error. Lines/dropped go to metadata so the
    // reader knows how much of the window the ring actually covers.
    // Counted in `counts` too: the export screen prints counts>0 as its
    // summary, so the driver sees app_log=N without opening the zip.
    var appLogLines = 0;
    var appLogDropped = 0;
    try {
      final log = AppDiagLog.instance;
      appLogLines = log.length;
      appLogDropped = log.dropped;
      final logBytes = utf8.encode(log.exportText());
      archive.addFile(ArchiveFile(kAppLogEntry, logBytes.length, logBytes));
      counts['app_log'] = appLogLines;
    } catch (e) {
      debugPrint('Export: app log skipped — $e');
    }

    // v0.2.53+252: таблица `car_status` как есть, все ключи: неисправности,
    // ТО и то, чьего смысла мы ещё не знаем (BZ3). Время чтения — рядом:
    // снимок на момент экспорта. Не голова или нет ответа — файла нет.
    try {
      final st = await NativeCarChannel.instance
          .queryCarStatus()
          .timeout(const Duration(seconds: 5));
      if (st != null && st['available'] == true) {
        final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert({
          'read_at': DateTime.now().toIso8601String(),
          'platform': (await NativeCarChannel.instance
              .halActivePlatform()
              .timeout(const Duration(seconds: 5)))['platformId'],
          'kv': st['kv'] is Map
              ? {
                  for (final e in (st['kv'] as Map).entries)
                    '${e.key}': e.value?.toString()
                }
              : null,
        }));
        archive.addFile(ArchiveFile('car_status.json', bytes.length, bytes));
        counts['car_status'] = 1;
      }
    } catch (e) {
      debugPrint('Export: car_status skipped — $e');
    }

    // v0.2.39+238: сырые события шумовых минут (последние 5 поездок) —
    // папкой energy_dumps/. Папки может не быть: это не ошибка экспорта.
    try {
      var dumps = 0;
      for (final f in await EnergyDumpStore.list()) {
        final bytes = await f.readAsBytes();
        archive.addFile(ArchiveFile(
            '${EnergyDumpStore.dirName}/${p.basename(f.path)}',
            bytes.length,
            bytes));
        dumps++;
      }
      if (dumps > 0) counts['energy_dumps'] = dumps;
    } catch (e) {
      debugPrint('Export: energy dumps skipped — $e');
    }

    onProgress?.call('metadata');
    // v0.2.47+246: зонд источников темы — ночной режим Android, пояс и
    // смещение (местные метки архива пишутся без смещения, здесь оно
    // есть), провайдеры местоположения без координат. Ключа нет, если
    // канал не ответил за 3 с.
    final themeProbe = await ThemeProbe.snapshot();
    final metadata = {
      'app': 'BZ5 Companion',
      'schema_version': db.schemaVersion,
      'prefs_count': prefsCount,
      'prefs_format': ImportService.kPrefsFormat,
      'app_log_lines': appLogLines,
      'app_log_dropped': appLogDropped,
      'exported_at': DateTime.now().toIso8601String(),
      // v0.1.97+196: ключа нет, пока экран ни разу не собирался.
      if (ScreenGeometry.snapshot() != null)
        'screen': ScreenGeometry.snapshot(),
      if (themeProbe != null) 'theme_probe': themeProbe,
      'counts': counts,
      'includes': {
        'trips': includeTrips,
        'snapshots': includeSnapshots,
        'sweeps': includeSweeps,
        'live_logs': includeLiveLogs,
        'samples': includeSamples,
      },
    };
    final metaBytes =
        utf8.encode(const JsonEncoder.withIndent('  ').convert(metadata));
    archive.addFile(ArchiveFile('metadata.json', metaBytes.length, metaBytes));

    // v0.1.71+170: приватная копия маркера автостарта.
    //
    // AutostartService пишет маркер в публичные Downloads, а при
    // отказе (слетевшее после переустановки разрешение на хранилище)
    // отступает в приватную папку — там его не достать ни файловым
    // менеджером, ни без ADB. Из-за этого результат опыта +169 был
    // нечитаем: сервис жил, а сказать об этом было нечем.
    //
    // getApplicationSupportDirectory() на Android — это в точности
    // Context.getFilesDir(), куда пишет Kotlin. Файла может не быть
    // (публичный путь исправен, или сервис ни разу не стартовал) —
    // это не ошибка экспорта, поэтому блок молчаливо пропускается.
    try {
      final support = await getApplicationSupportDirectory();
      final mk = File(p.join(support.path, 'bz5_companion_autostart_log.txt'));
      if (await mk.exists()) {
        final bytes = await mk.readAsBytes();
        archive.addFile(
            ArchiveFile('autostart_marker.txt', bytes.length, bytes));
      }
    } catch (e) {
      debugPrint('Export: autostart marker skipped — $e');
    }

    onProgress?.call('compressing');
    final encoder = ZipEncoder();
    final zipBytes = encoder.encode(archive);
    if (zipBytes == null) {
      throw Exception('zip encoding returned null');
    }
    final zipFile = File(zipPath);
    await zipFile.create(recursive: true);
    await zipFile.writeAsBytes(zipBytes, flush: true);

    // v0.1.81+180: копия под постоянным именем — вход импорта. Пишется
    // отдельными байтами, а не копированием файла: `copy()` на этой
    // прошивке ходит через тот же слой, что и перечисление каталога, и
    // отказать может там, где запись прямым путём работает (маркер
    // 31.07 доказал именно запись).
    //
    // v0.1.88+187 — ЗДЕСЬ СТОЯЛО ОБЕЩАНИЕ, ЧТО ОТКАЗ НИЧЕГО НЕ СТОИТ:
    // мол, архив с меткой времени уже на диске, и импорт доберётся до
    // него перечислением каталога. ЭТО БЫЛО НЕВЕРНО, и неверно ровно
    // тем способом, который стоил поля 02.08: `findArchive` возвращал
    // файл по `exists()` и до перечисления не доходил НИКОГДА. Значит
    // чужой нечитаемый файл под постоянным именем заслонял собой свежий
    // архив, написанный нами же и прекрасно читаемый. Текст описывал
    // свойство, которого у кода не было.
    //
    // Свойство теперь есть — выбор идёт по читаемости, — но обещание
    // отсюда убрано: пусть его держит тот код, который его выполняет.
    // Отказ перестал быть немым: строка уходит в журнал приложения, а
    // он уезжает диаг-дампом.
    // ── КОПИЮ ПОД ПОСТОЯННЫМ ИМЕНЕМ БОЛЬШЕ НЕ ПИШЕМ ──
    //
    // v0.1.94+193. На этом ГУ имя мертво по устройству прошивки: файл,
    // созданный прежней установкой, принадлежит прежнему uid, дописать и
    // перезаписать его нельзя, а прочитать — тем более. Путаницы это
    // принесло дважды, и второй раз дорого.
    //
    // Поле 04.08: жалоба «экспорт негоден» указывала на
    // `bz5_export_latest.zip` с 4 585 082 байтами при ожидаемых 6 548 267 —
    // и это байт в байт СТАРЫЙ файл от 03.08. То есть сверка записи
    // проверяла файл, записать который мы не смогли вовсе, и жаловалась на
    // чужую длину. Свежий архив со штампом времени при этом был цел.
    //
    // Перестаём писать — и жалоба исчезает вместе с причиной. УЗНАВАТЬ имя
    // в перечислении при восстановлении мы продолжаем (ImportService
    // держит его в списке): перестать узнавать — это смена контракта, а не
    // уборка. Единственное постоянное имя, которое мы создаём сами, —
    // `kStagedName`.

    // v0.1.93+192 — ЭКСПОРТ ПЕРЕЧИТЫВАЕТ ТО, ЧТО НАПИСАЛ.
    //
    // Поле 03.08: один и тот же экспорт оказался на диске в двух видах —
    // 4 585 082 байта целым и 4 096 000 обрезанным, ровно на границе
    // блока. `writeAsBytes` при этом не пожаловался ни разу. Пока запись
    // не сверяется с тем, что хотели записать, обрыв неотличим от успеха,
    // и узнаётся он через сутки по трём файлам на трёх носителях.
    //
    // Проверяются оба: длина и наличие конца архива. Дороже это одного
    // чтения хвоста, а взамен владелец узнаёт про негодный файл СРАЗУ,
    // пока машина ещё под рукой.
    // Сверяется ТОЛЬКО то, что мы писали. Прежний список включал копию
    // под постоянным именем, и её отказ выглядел как обрезанный экспорт.
    final writeWarning = await _verifyWritten(zipBytes.length, [
      File(zipPath),
    ]);

    return _BuildResult(
      writeWarning: writeWarning,
      zipPath: zipPath,
      sizeBytes: zipBytes.length,
      counts: counts,
      timestamp: ts,
    );
  }

  /// v0.2.54+253: a ready file (battery passport) into the same folder as
  /// the archive. Returns the full path. The size is read back: the head
  /// unit's USB and shared storage have cut files short before.
  Future<String> saveToDownloads(String name, List<int> bytes) async {
    final dir = await _resolveDownloadsDir();
    final file = File(p.join(dir.path, name));
    await file.writeAsBytes(bytes, flush: true);
    if (await file.length() != bytes.length) {
      throw FileSystemException('short write', file.path);
    }
    return file.path;
  }

  /// v0.2.54+253: the same file through the system share sheet (phone).
  Future<void> shareFile(String name, List<int> bytes,
      {required String mimeType}) async {
    final dir = await getTemporaryDirectory();
    final file = File(p.join(dir.path, name));
    await file.writeAsBytes(bytes, flush: true);
    // ignore: deprecated_member_use
    await Share.shareXFiles([XFile(file.path, mimeType: mimeType, name: name)]);
  }

  /// Resolve the best directory for "save to Downloads" — public Downloads
  /// if writable, else app's external Downloads dir as fallback.
  Future<Directory> _resolveDownloadsDir() async {
    // On Android < 11, public Downloads requires WRITE_EXTERNAL_STORAGE
    // permission. On Android 11+ the permission is gone (scoped storage),
    // but Flutter's File API can still write to public Downloads if the
    // manifest has android:requestLegacyExternalStorage="true". Many Toyota
    // head units run Android 9-10 where the permission path works.
    try {
      if (Platform.isAndroid) {
        final status = await Permission.storage.request();
        if (!status.isGranted) {
          debugPrint('Storage permission denied, falling back to app-private dir');
        }
      }
    } catch (e) {
      debugPrint('Permission request error: $e (continuing anyway)');
    }

    // Public Downloads — works without permission on Android < 11, and on
    // Android 11+ if app has legacy storage opt-in.
    final publicDownloads = Directory('/storage/emulated/0/Download');
    try {
      if (await publicDownloads.exists()) {
        // Probe write access by creating + deleting a tiny test file.
        final probe = File(p.join(publicDownloads.path,
            '.bz5_write_probe_${DateTime.now().millisecondsSinceEpoch}'));
        try {
          await probe.create();
          await probe.delete();
          return publicDownloads;
        } catch (_) {
          // Not writable — fall through to app-private.
        }
      }
    } catch (_) {}

    // App-private external Downloads — always writable, visible to user
    // through some file managers under "Android/data/com.bz5companion/files".
    try {
      final ext = await getExternalStorageDirectory();
      if (ext != null) {
        final dlDir = Directory(p.join(ext.path, 'Downloads'));
        await dlDir.create(recursive: true);
        return dlDir;
      }
    } catch (_) {}

    // Last resort — app docs dir (private).
    return getApplicationDocumentsDirectory();
  }

  Future<File?> _findDatabaseFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File(p.join(dir.path, 'bz5_data.sqlite'));
      if (await f.exists()) return f;
    } catch (_) {}
    try {
      final docs = await getApplicationDocumentsDirectory();
      final f = File(p.join(docs.path, 'bz5_data.sqlite'));
      if (await f.exists()) return f;
    } catch (_) {}
    return null;
  }

  // ───────────────────────────── CSV builders ──────────────────────────────

  String _tripsToCsv(List<Trip> trips) {
    final buf = StringBuffer();
    buf.writeln(
      'id,started_at,ended_at,duration_seconds,'
      'start_soc,end_soc,start_odometer_km,end_odometer_km,'
      'distance_km,energy_used_kwh,avg_consumption_kwh_100km,'
      'min_battery_temp_c,max_battery_temp_c,max_cell_spread_mv,'
      'min_soc,max_soc,peak_speed_kmh,peak_power_kw,peak_regen_kw,'
      'regen_energy_kwh,'
      // v0.1.21 trip aggregates — speed-based and precise-SOC-derived:
      'avg_moving_speed_kmh,moving_seconds,idle_seconds,energy_from_soc_kwh,'
      'sample_count,notes',
    );
    for (final t in trips) {
      final duration = t.endedAt?.difference(t.startedAt).inSeconds;
      buf.writeln([
        t.id,
        t.startedAt.toIso8601String(),
        t.endedAt?.toIso8601String() ?? '',
        duration ?? '',
        t.startSoc ?? '',
        t.endSoc ?? '',
        t.startOdometer ?? '',
        t.endOdometer ?? '',
        t.distanceKm ?? '',
        t.energyUsedKwh ?? '',
        t.avgConsumptionKwh100km ?? '',
        t.minBatteryTempC ?? '',
        t.maxBatteryTempC ?? '',
        t.maxCellSpreadMv ?? '',
        t.minSoc ?? '',
        t.maxSoc ?? '',
        t.peakSpeedKmh ?? '',
        t.peakPowerKw ?? '',
        t.peakRegenKw ?? '',
        t.regenEnergyKwh ?? '',
        // v0.1.21:
        t.avgMovingSpeedKmh ?? '',
        t.movingSeconds ?? '',
        t.idleSeconds ?? '',
        t.energyFromSocKwh ?? '',
        t.sampleCount,
        _csvEscape(t.notes ?? ''),
      ].join(','));
    }
    return buf.toString();
  }

  String _snapshotsToCsv(List<Snapshot> snapshots) {
    final buf = StringBuffer();
    buf.writeln(
      'id,captured_at,trip_id,soc,soh,battery_temp_c,'
      'cell_voltage_min_mv,cell_voltage_max_mv,cell_spread_mv,odometer_km,'
      'pack_voltage_v,hv_bus_v,gear,pawl_engaged,is_charging,'
      'charging_power_kw,cycle_count',
    );
    for (final s in snapshots) {
      buf.writeln([
        s.id,
        s.capturedAt.toIso8601String(),
        s.tripId ?? '',
        s.soc ?? '',
        s.soh ?? '',
        s.batteryTempC ?? '',
        s.cellVoltageMin ?? '',
        s.cellVoltageMax ?? '',
        s.cellSpread ?? '',
        s.odometer ?? '',
        s.packVoltageV ?? '',
        s.hvBusV ?? '',
        s.gear ?? '',
        s.pawlEngaged ?? '',
        s.isCharging ?? '',
        s.chargingPowerKw ?? '',
        s.cycleCount ?? '',
      ].join(','));
    }
    return buf.toString();
  }

  String _samplesToCsv(List<Sample> samples) {
    final buf = StringBuffer();
    buf.writeln(
        'id,timestamp,trip_id,charging_session_id,ecu_tx,did,raw_hex,numeric,text');
    for (final s in samples) {
      buf.writeln([
        s.id,
        s.timestamp.toIso8601String(),
        s.tripId ?? '',
        _csvEscape(s.chargingSessionId ?? ''),
        s.ecuTx,
        s.did,
        s.rawHex,
        s.numericValue ?? '',
        _csvEscape(s.textValue ?? ''),
      ].join(','));
    }
    return buf.toString();
  }

  /// v0.1.29+87: HAL/BigData diagnostic samples CSV.
  String _halSamplesToCsv(List<HalSample> samples) {
    final buf = StringBuffer();
    buf.writeln(
        'id,timestamp,trip_id,source,target_key,subtype,name,can_id,raw_hex,numeric,text');
    for (final s in samples) {
      buf.writeln([
        s.id,
        s.timestamp.toIso8601String(),
        s.tripId ?? '',
        s.source,
        s.targetKey ?? '',
        s.subtype ?? '',
        s.name ?? '',
        s.canId ?? '',
        s.rawHex ?? '',
        s.numericValue ?? '',
        _csvEscape(s.textValue ?? ''),
      ].join(','));
    }
    return buf.toString();
  }

  String _sweepRunsToCsv(List<SweepRun> runs) {
    final buf = StringBuffer();
    buf.writeln(
      'id,started_at,ended_at,duration_seconds,tx_ecu,rx_ecu,start_did,end_did,'
      'period_ms,total_probes,valid_responses,car_state,notes',
    );
    for (final r in runs) {
      buf.writeln([
        r.id,
        r.startedAt.toIso8601String(),
        r.endedAt?.toIso8601String() ?? '',
        r.endedAt?.difference(r.startedAt).inSeconds ?? '',
        r.txEcu,
        r.rxEcu,
        r.startDid,
        r.endDid,
        r.periodMs,
        r.totalProbes,
        r.validResponses,
        _csvEscape(r.carState ?? ''),
        _csvEscape(r.notes ?? ''),
      ].join(','));
    }
    return buf.toString();
  }

  String _sweepResultsToCsv(List<SweepResult> results) {
    final buf = StringBuffer();
    buf.writeln('id,sweep_run_id,sequence,did,raw_hex,error_code');
    for (final r in results) {
      buf.writeln([
        r.id,
        r.sweepRunId,
        r.sequence,
        r.did,
        r.rawHex ?? '',
        r.errorCode ?? '',
      ].join(','));
    }
    return buf.toString();
  }

  String _liveLogSessionsToCsv(List<LiveLogSession> sessions) {
    final buf = StringBuffer();
    buf.writeln(
      'id,started_at,ended_at,duration_seconds,did_list,cycle_count,'
      'entry_count,car_state,notes',
    );
    for (final s in sessions) {
      buf.writeln([
        s.id,
        s.startedAt.toIso8601String(),
        s.endedAt?.toIso8601String() ?? '',
        s.endedAt?.difference(s.startedAt).inSeconds ?? '',
        _csvEscape(s.didList),
        s.cycleCount,
        s.entryCount,
        _csvEscape(s.carState ?? ''),
        _csvEscape(s.notes ?? ''),
      ].join(','));
    }
    return buf.toString();
  }

  String _liveLogEntriesToCsv(List<LiveLogEntry> entries) {
    final buf = StringBuffer();
    buf.writeln('id,session_id,cycle,timestamp,ecu_tx,did,raw_hex,error_code');
    for (final e in entries) {
      buf.writeln([
        e.id,
        e.sessionId,
        e.cycle,
        e.timestamp.toIso8601String(),
        e.ecuTx,
        e.did,
        e.rawHex ?? '',
        e.errorCode ?? '',
      ].join(','));
    }
    return buf.toString();
  }

  String _csvEscape(String s) {
    if (s.isEmpty) return '';
    if (s.contains(',') || s.contains('"') || s.contains('\n')) {
      final escaped = s.replaceAll('"', '""');
      return '"$escaped"';
    }
    return s;
  }
}

enum ExportDestinationKind { share, downloads }

/// v0.1.93+192 — ПЕРЕЧИТАТЬ НАПИСАННОЕ.
///
/// Возвращает null, когда всё сошлось, иначе человеческую жалобу. Свободная
/// функция, а не метод: ей нужны только байты и пути, и держать её в классе
/// значило бы намекать на доступ к состоянию, которого она не касается.
Future<String?> _verifyWritten(int expectLen, List<File> files) async {
  for (final f in files) {
    try {
      if (!await f.exists()) continue;
      final len = await f.length();
      if (len != expectLen) {
        return '${p.basename(f.path)}: записано $len из $expectLen байт';
      }
      final h = await f.open();
      try {
        final tailLen = len < 65536 ? len : 65536;
        await h.setPosition(len - tailLen);
        final tail = await h.read(tailLen);
        // Одно определение «дописанного файла» на проект: скан живёт в
        // `ImportService`, потому что там же им проверяются кандидаты.
        // Своя копия здесь означала бы, что запись и чтение могут
        // разойтись в понимании одного и того же признака.
        if (!ImportService.hasZipTail(tail)) {
          return '${p.basename(f.path)}: конец архива не найден';
        }
      } finally {
        await h.close();
      }
    } catch (e) {
      return '${p.basename(f.path)}: проверка не удалась — $e';
    }
  }
  return null;
}

class _BuildResult {
  final String zipPath;
  final int sizeBytes;
  final Map<String, int> counts;
  final String timestamp;

  /// v0.1.93+192 — жалоба самопроверки записи, или null.
  final String? writeWarning;

  _BuildResult({
    required this.zipPath,
    required this.sizeBytes,
    required this.counts,
    required this.timestamp,
    this.writeWarning,
  });
}

class ExportResult {
  final String zipPath;
  final int sizeBytes;
  final Map<String, int> counts;
  final ExportDestinationKind destinationKind;
  final bool sharedSuccessfully;

  /// v0.1.93+192 — жалоба самопроверки записи, или null.
  ///
  /// Необязательное поле с умолчанием намеренно: два существующих места
  /// сборки результата остаются нетронутыми, а значит правка не может
  /// сломать путь «Поделиться», к которому отношения не имеет.
  final String? writeWarning;

  ExportResult({
    required this.zipPath,
    required this.sizeBytes,
    required this.counts,
    required this.destinationKind,
    required this.sharedSuccessfully,
    this.writeWarning,
  });

  String get humanSize {
    if (sizeBytes < 1024) return '${sizeBytes}B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
