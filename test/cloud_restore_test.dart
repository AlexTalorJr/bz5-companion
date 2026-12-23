// v0.2.51+250 — восстановление из облака, прерванное посреди страниц
// (CloudSyncService): продолжение с места остановки, отметки «отправлена»,
// номер новой поездки, свои снимки за время ожидания, отказ сервера,
// неисправимая ошибка, остановка владельцем. HTTP подменный, база в памяти.
@Timeout(Duration(seconds: 60))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/services/cloud_sync_service.dart';

const _token = 'dev1.secret';

String _uuid(int n) =>
    '01900000-0000-7000-8000-${n.toString().padLeft(12, '0')}';

Map<String, Object?> _trip(int n) => {
      'entity': 'trips',
      'client_uuid': _uuid(n),
      'data': {
        'client_trip_id': n,
        'device_id': 'old',
        'started_at': '2026-12-01T10:00:00Z',
        'ended_at': '2026-12-01T11:00:00Z',
        'distance_km': 10.0 + n,
      },
    };

Map<String, Object?> _snap(int n) => {
      'entity': 'snapshots',
      'client_uuid': _uuid(n),
      'data': {
        'client_snapshot_id': n,
        'device_id': 'old',
        'captured_at': '2026-12-01T10:30:00Z',
        'soc': 50.0,
      },
    };

http.Response get _denied => _Server.json({
      'detail': {
        'error': {'code': 'account_rejected'}
      }
    }, 403);

/// Сервер: две страницы, вторая — по [second].
class _Server {
  http.Response Function()? second;
  http.Response Function()? probe;
  Future<void> Function()? beforeProbe;
  int? maxCtid; // v0.2.52+251: vehicle.max_client_trip_id
  // v0.2.53+252: ответ приёма по имени сущности (лимит аккаунта).
  http.Response? Function(String entity)? ingest;
  int ingestCalls = 0;
  final List<String> since = [];
  final Map<String, List<Object?>> pushed = {};

  static http.Response json(Object? body, [int code = 200]) =>
      http.Response(jsonEncode(body), code,
          headers: {'content-type': 'application/json'});

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.path;
    if (r.method == 'GET' && path == '/v1/data/trips') {
      await beforeProbe?.call();
      return probe?.call() ?? json({'items': <Object?>[]});
    }
    if (path == '/v2/device/me' && maxCtid != null) {
      return json({
        'vehicle': {'id': 'v1', 'max_client_trip_id': maxCtid}
      });
    }
    if (path == '/v2/pair/start') {
      return json({
        'device_code': 'dc', 'user_code': '123', //
        'interval': 1, 'expires_in': 300,
      });
    }
    if (path == '/v2/pair/status') {
      return json({'status': 'paired', 'client_token': 'dev9.minted'});
    }
    if (path == '/v2/sync/pull') {
      // Обычный приём после восстановления просит с перехлёстом и другим
      // limit — считаются только страницы восстановления.
      if (r.url.queryParameters['limit'] != '200') {
        return json({'items': <Object?>[], 'has_more': false, 'next_since': 0});
      }
      final s = r.url.queryParameters['since']!;
      since.add(s);
      if (s == '0') {
        return json({
          'items': [_trip(700), _snap(5001)],
          'has_more': true,
          'next_since': 100,
        });
      }
      return second?.call() ??
          json({
            'items': [_trip(701), _snap(5002)],
            'has_more': false,
            'next_since': 200,
          });
    }
    if (r.method == 'POST' && path.startsWith('/v1/data/ingest/')) {
      ingestCalls++;
      final said = ingest?.call(path.split('/').last);
      if (said != null) return said;
      final items = (jsonDecode(r.body) as Map)['items'] as List;
      pushed.putIfAbsent(path.split('/').last, () => []).addAll(items);
      return json({'received': items.length});
    }
    return json(<String, Object?>{});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _Server server;
  late List<String> lines;
  late DebugPrintCallback saved;
  final services = <CloudSyncService>[];

  CloudSyncService make() {
    final c = CloudSyncService(
      db: db,
      httpClient: MockClient(server.handle),
      sleep: (_) async {},
    );
    services.add(c);
    return c;
  }

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 2000 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ok(), isTrue, reason: lines.join('\n'));
  }

  http.Response offline() =>
      throw const SocketException('Failed host lookup');

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'cloud_sync_uuid_map_initial_done': true,
      'trip_end_anchor_backfill_147': true,
    });
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    server = _Server();
    lines = [];
    saved = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => lines.add(m ?? '');
  });

  tearDown(() async {
    // Цикл отправки мог быть в пути: после dispose он позвал бы слушателей
    // уничтоженного сервиса, после close — закрытую базу.
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (services.every((c) => c.status != CloudSyncStatus.syncing)) break;
    }
    for (final c in services) {
      c.dispose();
    }
    services.clear();
    debugPrint = saved;
    await db.close();
  });

  // v0.2.52+251: наибольший номер машины на сервере.
  Future<int> nextTrip() => db.into(db.trips).insert(TripsCompanion.insert(
      startedAt: DateTime(2026, 12, 23), clientUuid: Value(_uuid(9))));

  // v0.2.53+252 — лимит аккаунта и привязка на этом же экране.
  http.Response limit(String name) => http.Response(
          jsonEncode({
            'detail': {
              'error': {
                'code': 'account_limit', 'limit': name, 'max': 3000, //
                'resets_at': '2026-12-24T00:00:00Z',
              }
            }
          }),
          429,
          headers: {'content-type': 'application/json', 'retry-after': '7200'});

  test('лимит поездок: один запрос, пауза, не ошибка', () async {
    SharedPreferences.setMockInitialValues({
      'cloud_sync_uuid_map_initial_done': true,
      'trip_end_anchor_backfill_147': true,
      'cloud_sync_enabled': true,
      'cloud_sync_device_id': 'd1',
    });
    FlutterSecureStorage.setMockInitialValues(
        {'cloud_sync_client_token': _token});
    await db.into(db.trips).insert(TripsCompanion.insert(
        startedAt: DateTime(2026, 12, 23, 10),
        endedAt: Value(DateTime(2026, 12, 23, 11)),
        clientUuid: Value(_uuid(9))));
    server.ingest = (e) => e == 'trips' ? limit('daily_rows') : null;
    final c = make();
    await c.init();
    await until(() =>
        c.accountLimit != null && c.status != CloudSyncStatus.syncing);
    expect(c.accountLimit!.name, 'daily_rows');
    expect(c.lastError, isNull);
    expect(c.status, CloudSyncStatus.idle);
    expect(c.lastSuccessAt, isNull);
    final n = server.ingestCalls;
    server.ingest = null;
    await c.syncOnce(reason: 'test');
    expect(server.pushed.containsKey('trips'), isFalse);
    expect(server.ingestCalls, n);
  });

  test('привязка своим аккаунтом: код подтверждается без ввода', () async {
    final c = make();
    await c.init();
    String? seen;
    final err = await c.pairWithOwnAccount(
        kind: 'headunit',
        claim: (code) async {
          seen = code;
          return null;
        });
    expect((err, seen), (null, '123'));
    expect(c.pairingStatus, CloudPairingStatus.paired);
    await until(() => c.enabled);
    expect(lines.any((l) => l.contains('123') && l.contains('pair')), isFalse);
  });

  test('привязка своим аккаунтом: отказ возвращает код и закрывает попытку',
      () async {
    final c = make();
    await c.init();
    final err = await c.pairWithOwnAccount(
        kind: 'headunit', claim: (_) async => 'account_limit');
    expect(err, 'account_limit');
    expect(c.pairingStatus, CloudPairingStatus.idle);
    expect(c.isRegistered, isFalse);
  });

  test('номер из device/me: без восстановления действует сразу', () async {
    server.maxCtid = 900;
    final c = make();
    await c.fetchDeviceMe(tokenOverride: _token);
    expect(await nextTrip(), 901);
  });

  test('номер из device/me во время восстановления не сдвигает поездки',
      () async {
    server.maxCtid = 900;
    final c = make();
    await c.init();
    server.beforeProbe = () => c.fetchDeviceMe(tokenOverride: _token);
    await c.startRestore(oldClientToken: _token);
    expect([for (final t in await db.getAllTrips()) t.id], [1, 2]);
    expect(await nextTrip(), 901);
  });

  test('номер из device/me: восстановление отказано — действует', () async {
    server.maxCtid = 900;
    server.probe = () => _denied;
    final c = make();
    await c.init();
    server.beforeProbe = () => c.fetchDeviceMe(tokenOverride: _token);
    await c.startRestore(oldClientToken: _token);
    expect(await nextTrip(), 901);
  });

  test('сеть пропала посреди страниц: ждёт, продолжает с места остановки',
      () async {
    server.second = offline;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);

    expect(a.restorePending, isTrue);
    expect(a.restoreIssue, CloudRestoreIssue.noNetwork);
    expect(a.restoreIssueKey, 'cloud.restore.issue.no_network');
    expect(a.enabled, isFalse);
    expect(a.restoreSince, 100);
    expect(server.pushed, isEmpty);

    // Пока ждём сеть, машина едет: своя поездка и свой снимок.
    final own = await db.into(db.trips).insert(TripsCompanion.insert(
        startedAt: DateTime(2026, 12, 22, 9),
        clientUuid: Value(_uuid(1)),
        endedAt: Value(DateTime(2026, 12, 22, 10))));
    expect(own, greaterThan(700), reason: 'номер 700 занят в облаке');
    await db.into(db.snapshots).insert(SnapshotsCompanion.insert(
        capturedAt: DateTime(2026, 12, 22, 9, 30),
        clientUuid: Value(_uuid(2))));

    // Процесс умер; следующий запуск, сеть есть.
    a.dispose();
    services.remove(a);
    server.second = null;
    final b = make();
    await b.init();
    await until(() => b.enabled && !b.restorePending);
    expect(server.since.last, '100', reason: 'первая страница не повторяется');
    expect(b.restoreIssueKey, isNull);
    expect(b.restoreError, isNull);
    expect((await db.getAllTrips()).length, 3);

    // Отправка после восстановления: только своё.
    await until(() =>
        server.pushed['trips'] != null && server.pushed['snapshots'] != null);
    expect([for (final t in server.pushed['trips']!) (t! as Map)['client_uuid']],
        [_uuid(1)]);
    expect(
        [for (final s in server.pushed['snapshots']!) (s! as Map)['client_uuid']],
        [_uuid(2)]);
  });

  test('переключатель продолжает восстановление, а не отправку', () async {
    server.second = offline;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    await a.setEnabled(true);
    await until(() => server.since.length > 6 && !a.isRestoring);
    expect(a.enabled, isFalse);
    expect(server.pushed, isEmpty);
    server.second = null;
    await a.setEnabled(true);
    await until(() => a.enabled);
    expect(a.restorePending, isFalse);
  });

  test('сеть пропала на проверке токена: ручное — без повтора', () async {
    server.probe = offline;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    expect(a.restorePending, isFalse);
    expect(a.restoreIssueKey, 'cloud.restore.issue.no_network_once');
  });

  test('спаривание: сбой на проверке токена переживает перезапуск', () async {
    // Состояние сразу после выдачи токена: он в хранилище, device_id нет.
    SharedPreferences.setMockInitialValues({
      'cloud_sync_uuid_map_initial_done': true,
      'trip_end_anchor_backfill_147': true,
      'cloud_restore_pending': 'run',
    });
    FlutterSecureStorage.setMockInitialValues(
        {'cloud_sync_client_token': _token});
    server.probe = offline;
    final a = make();
    await a.init();
    await until(() => a.restoreIssue == CloudRestoreIssue.noNetwork);
    expect(a.isRegistered, isFalse);
    a.dispose();
    services.remove(a);
    server.probe = null;
    final b = make();
    await b.init();
    await until(() => b.enabled);
    expect(b.isRegistered, isTrue);
  });

  test('сервер отказал: сам не повторяет, в том числе после запуска', () async {
    server.second = () => _denied;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    expect(a.restoreIssue, CloudRestoreIssue.denied);
    expect(a.restoreIssueKey, 'cloud.restore.issue.denied');
    a.dispose();
    services.remove(a);
    final n = server.since.length;
    final b = make();
    await b.init();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(server.since.length, n);
    expect(b.restoreIssue, CloudRestoreIssue.denied);
    expect(b.enabled, isFalse);
  });

  test('ошибка: первое включение повторяет, второе идёт без остатка',
      () async {
    // Вторая страница применяется наполовину: у второго снимка дата
    // не разбирается.
    server.second = () => _Server.json({
          'items': [
            _trip(701),
            _snap(5002),
            {
              ..._snap(5003),
              'data': {'client_snapshot_id': 5003, 'captured_at': 'x'},
            },
          ],
          'has_more': false,
          'next_since': 200,
        });
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    expect(a.restoreIssue, CloudRestoreIssue.failed);
    expect(a.restoreIssueKey, 'cloud.restore.issue.failed');
    final n = server.since.length;
    await a.setEnabled(true);
    await until(() => server.since.length > n && !a.isRestoring);
    expect(a.enabled, isFalse);
    expect(a.restoreIssueKey, 'cloud.restore.issue.failed_again');
    await a.setEnabled(true);
    expect(a.enabled, isTrue);
    expect(a.restorePending, isFalse);
    expect(a.cursorSnapshot, await db.maxSnapshotId());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(server.pushed['trips'], isNull, reason: 'пришедшее не отправляется');
    expect(server.pushed['snapshots'], isNull);
  });

  test('конечная точка пропала на второй странице: не «готово», а повтор',
      () async {
    server.second = () => http.Response('', 404);
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    expect(a.restoreIssue, CloudRestoreIssue.noNetwork);
    expect(a.restoreSince, 100);
    expect(a.enabled, isFalse);
  });

  test('новое восстановление после отказа не теряет своих снимков', () async {
    server.second = () => _denied;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    await db.into(db.snapshots).insert(SnapshotsCompanion.insert(
        capturedAt: DateTime(2026, 12, 22, 9, 30),
        clientUuid: Value(_uuid(2))));
    server.second = null;
    await a.startRestore(oldClientToken: 'dev2.other');
    await until(() => server.pushed['snapshots'] != null);
    expect(server.since.last, '100');
    expect(server.since.where((s) => s == '0').length, 2,
        reason: 'другой токен — с начала');
    expect(
        [for (final s in server.pushed['snapshots']!) (s! as Map)['client_uuid']],
        [_uuid(2)],
        reason: 'пришедшие раньше найдены в облаке и не отправляются');
  });

  test('отключение во время проверки токена остаётся отключением', () async {
    server.second = offline;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    final gate = Completer<void>();
    server.beforeProbe = () => gate.future;
    final retry = a.setEnabled(true);
    await until(() => a.isRestoring);
    await a.disconnect();
    gate.complete();
    await retry;
    await until(() => !a.isRestoring);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(a.isRegistered, isFalse);
    expect(a.enabled, isFalse);
    expect(a.restorePending, isFalse);
    expect(
        await const FlutterSecureStorage().read(key: 'cloud_sync_client_token'),
        isNull);
  });

  test('отключение, пока отвечает проверка токена, не отменяется', () async {
    server.second = offline;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    final gate = Completer<void>();
    server.beforeProbe = () => gate.future;
    unawaited(a.setEnabled(true));
    await until(() => a.isRestoring);
    // Проверка отвечает раньше, чем отключение закончило свои записи.
    final off = a.disconnect();
    gate.complete();
    await off;
    server.beforeProbe = null;
    server.second = null;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(a.isRegistered, isFalse);
    expect(a.enabled, isFalse);
    expect(
        await const FlutterSecureStorage().read(key: 'cloud_sync_client_token'),
        isNull);
  });

  test('удалённые владельцем снимки не висят в неотправленных', () async {
    SharedPreferences.setMockInitialValues({
      'cloud_sync_uuid_map_initial_done': true,
      'trip_end_anchor_backfill_147': true,
      'cloud_snap_late_ids': '[41,42]',
    });
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    await until(() => a.enabled && a.stats.pendingSnapshots == 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('cloud_snap_late_ids'), '[]');
  });

  test('новый токен спаривания не затирается идущим автоповтором', () async {
    server.second = offline;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    final gate = Completer<void>();
    server.beforeProbe = () => gate.future;
    await a.startPairing(kind: 'headunit');
    unawaited(a.setEnabled(true)); // автоповтор ждёт проверки токена
    await until(() => a.isRestoring);
    await until(() => a.pairingStatus == CloudPairingStatus.paired);
    server.second = null;
    server.beforeProbe = null;
    gate.complete();
    await until(() => a.enabled);
    expect(
        await const FlutterSecureStorage().read(key: 'cloud_sync_client_token'),
        'dev9.minted');
    expect(a.deviceId, 'dev9');
    expect(a.restorePending, isFalse);
  });

  test('без начального прохода uuid своя поездка ждёт его', () async {
    SharedPreferences.setMockInitialValues(
        {'trip_end_anchor_backfill_147': true});
    server.second = offline;
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    await db.into(db.trips).insert(TripsCompanion.insert(
        startedAt: DateTime(2026, 12, 22, 9),
        clientUuid: Value(_uuid(1)),
        endedAt: Value(DateTime(2026, 12, 22, 10))));
    server.second = null;
    await a.setEnabled(true);
    await until(() => a.enabled && a.uuidMapInitialDone);
    await until(() => a.status != CloudSyncStatus.syncing);
    await a.syncOnce();
    await until(() => server.pushed['trips'] != null);
    expect([for (final t in server.pushed['trips']!) (t! as Map)['client_uuid']],
        [_uuid(1)]);
  });

  test('ожидающий удаления аккаунт — ожидание, а не отказ', () async {
    server.second = () => _Server.json({
          'detail': {
            'error': {'code': 'account_deletion_pending'}
          }
        }, 403);
    final a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    expect(a.restoreIssue, CloudRestoreIssue.accountHold);
  });

  test('остановлено владельцем: продолжает переключатель', () async {
    late CloudSyncService a;
    server.second = () {
      a.cancelRestore();
      return _Server.json({
        'items': [_trip(701)],
        'has_more': true,
        'next_since': 200,
      });
    };
    a = make();
    await a.init();
    await a.startRestore(oldClientToken: _token);
    expect(a.restoreIssueKey, 'cloud.restore.issue.cancelled');
    expect(a.restoreSince, 200);
    server.second = null;
    await a.setEnabled(true);
    await until(() => a.enabled);
    expect(server.since.last, '200');
  });

  test('старый текст ошибки сборок до +250 убирается при запуске', () async {
    SharedPreferences.setMockInitialValues({
      'cloud_sync_last_restore_error':
          "ClientException with SocketException: Failed host lookup: 'x'",
      'trip_end_anchor_backfill_147': true,
    });
    final a = make();
    await a.init();
    expect(a.restoreIssueKey, isNull);
    expect(a.restoreError, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('cloud_sync_last_restore_error'), isFalse);
  });
}
