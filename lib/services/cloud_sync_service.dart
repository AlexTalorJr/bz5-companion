/// v0.1.28: cloud backup via bz5-bridge.
///
/// PURPOSE
/// -------
/// Read-only sync of local Drift data to the bridge server so that:
///   * Trip history survives head-unit reinstall (Toyota DiLink doesn't
///     support APK updates — only uninstall + reinstall, which wipes
///     local SQLite).
///   * The owner can browse history via the bridge admin UI from any
///     browser instead of pulling CSV exports off-device.
///   * Future multi-device sync (head unit + phone seeing the same
///     trips) becomes possible without further client work.
///
/// SCOPE — what THIS service does and does not do
/// -----------------------------------------------
/// DOES:
///   * Read existing Drift tables (Trips, Snapshots, SweepRuns +
///     SweepResults, LiveLogSessions + LiveLogEntries). Read only —
///     never writes back.
///   * POST batches to /v1/data/ingest/*.
///   * Heartbeat /v1/data/ingest/heartbeat once per minute.
///   * Persist sync cursors in SharedPreferences so we never re-upload.
///   * Persist client_token in flutter_secure_storage (Keystore).
///   * Provide a setup flow (entered setup token → register-device →
///     get client_token).
///   * Expose status to the Settings UI as ChangeNotifier.
///
/// DOES NOT:
///   * Touch ConnectionService, ELM327, or any BLE plumbing.
///   * Add or modify any Drift table or column.
///   * Sync samples (server returns 403 samples_disabled by default —
///     handled gracefully; we just don't attempt).
///   * Run command long-polling (that's BridgeDiagService — Plane A,
///     separate singleton).
///   * Pull anything from the server (the read endpoints exist but
///     the client never calls them — local Drift is the source of
///     truth for the app's own UI).
///
/// LIFECYCLE
/// ---------
/// Created in main.dart in a MultiProvider. .init() is called once at
/// app startup; it loads persisted state from prefs + secure storage.
/// If both cloudSyncEnabled and registered() are true, a periodic
/// Timer.periodic(1 min) starts and fires syncOnce() each tick.
/// syncOnce() returns immediately if a sync is already in flight.
///
/// IDEMPOTENCY MODEL
/// -----------------
/// Bridge dedupes on (device_id, client_*_id) with ON CONFLICT DO
/// NOTHING. We just use the local Drift autoincrement id as the
/// client side id and walk it forward. Cursor logic:
///   1. fetch all Drift rows where id > lastSyncedTripId
///   2. POST them in batches
///   3. on success: lastSyncedTripId = max(id) in this batch
/// Server treats already-known ids as duplicates → safe to retry
/// the whole batch verbatim on transient failure.
///
/// KNOWN EDGE CASE (Track 1 Option A, accepted):
///   If the user clears the local Drift DB (Data Management →
///   Clear all) the autoincrement restarts at 1. Bridge already
///   has trip_id=1..N → new uploads are silently dropped as
///   duplicates. Fix: owner reissues setup token, user re-registers
///   the device (which gets a fresh device_id, so all old ids are
///   "new" again).
///
/// SECURITY
/// --------
/// client_token format: <device_id>.<secret>. We send the whole thing
/// as Bearer. Server only stores sha256(secret). Token lives in
/// platform secure storage (Android Keystore via flutter_secure_storage),
/// never SharedPreferences.
///
/// On 401 we mark the token bad and stop syncing. UI surfaces this
/// as "auth failed — re-register". No silent retries on 401 — they
/// just waste battery.
///
/// NETWORKING
/// ----------
/// One shared http.Client kept alive for keep-alive reuse. All HTTPS,
/// nginx-terminated. Body cap 25MB (sensible — we batch in chunks of
/// 50 trips / 200 snapshots / 1 sweep+results / 1 livelog+entries to
/// stay well under).
///
/// Retry policy mirrors CLIENT_API.md §8:
///   2xx        success
///   400/401/403/404/409  permanent — no retry, log + surface
///   408/429/5xx  exponential backoff 5/15/45/120s, then give up
///                this cycle (next periodic tick retries naturally)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException, TlsException;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/database.dart';
import '../data/uuid_v7.dart';
import 'battery_day_sync.dart';
import 'charge_sync.dart';
import 'native_car_channel.dart';
import 'tariff_sync.dart';

// ─── Public enums / value objects ──────────────────────────────────

/// Coarse UI status. Settings card reads this directly.
enum CloudSyncStatus {
  /// User has never run setup, or has disconnected.
  disconnected,

  /// Toggle is off but device is registered. Cursor preserved.
  pausedByUser,

  /// Registered + enabled + last sync ok (or no work to do).
  idle,

  /// A sync is in flight right now.
  syncing,

  /// Last sync failed. Settings shows the error. Next periodic tick
  /// will retry automatically; user can also press Force resync.
  error,

  /// Server returned 401. Token is bad — user must re-register with
  /// a fresh setup token from the owner.
  authFailed,

  /// v0.1.34+133: server gate — the account exists but the owner has
  /// not approved it yet (403 account_pending). Token and data intact;
  /// the periodic tick keeps probing, so approval is picked up
  /// automatically with zero user action.
  pendingApproval,

  /// v0.1.34+133: server gate — account_rejected / account_blocked.
  /// Permanent until the owner flips it; token and LOCAL DATA intact.
  accessDenied,

  /// v0.1.98+197: доступ ПРИОСТАНОВЛЕН (403 account_suspended).
  ///
  /// Обратимо — в этом всё отличие от [accessDenied]. Обращаемся как с
  /// [pendingApproval]: токен, курсоры и таймеры целы, обычная
  /// каденция, снятие подхватится само.
  ///
  /// Контракт v1.3 с Другом 2, заморожен 08.08. Код добавлен ДО того,
  /// как сервер начнёт его слать: незнакомый код просто не приходит, а
  /// приди он в сборку без этой ветки — владелец увидел бы сырую
  /// строку `HTTP 403 on /v2/sync/...` вместо спокойного текста.
  accountSuspended,

  /// v0.1.98+197: аккаунт помечен на удаление (403
  /// account_deletion_pending). Отдельно от [accessDenied], потому что
  /// у него есть СРОК и есть отмена. Дату отдаёт `/v2/device/me`; сама
  /// метка и текст с датой приедут вместе с кнопками, когда сервер
  /// построит ручки.
  accountDeletionPending,
}

/// КЛЮЧ СТРОКИ ДЛЯ СОСТОЯНИЯ ВОРОТ. Единственная раскладка. v0.2.1+200.
///
/// Заведено, когда про аккаунт заговорили в двух местах: подпись в
/// настройках и полоса на главном экране телефона. Два набора слов для
/// одного состояния однажды разошлись бы, и владелец получил бы два
/// разных ответа на один вопрос.
///
/// Отдаёт КЛЮЧ, а не текст: сервис не должен знать про словарь. И только
/// для состояний ворот — у `idle` и `syncing` текст зависит от числа
/// непереданных строк, а это забота экрана, не сервиса.
String? accountGateStringKey(CloudSyncStatus s) {
  switch (s) {
    case CloudSyncStatus.pendingApproval:
      return 'cloud.status.pending_approval';
    case CloudSyncStatus.accessDenied:
      return 'cloud.status.access_denied';
    case CloudSyncStatus.accountSuspended:
      return 'cloud.status.suspended';
    case CloudSyncStatus.accountDeletionPending:
      return 'cloud.status.deletion_pending';
    default:
      return null;
  }
}

/// Vehicle row from GET /v1/setup/vehicles.
class CloudVehicle {
  final String id;
  final String manufacturer;
  final String model;
  final int? modelYear;
  final String displayName;
  const CloudVehicle({
    required this.id,
    required this.manufacturer,
    required this.model,
    this.modelYear,
    required this.displayName,
  });
  factory CloudVehicle.fromJson(Map<String, dynamic> j) => CloudVehicle(
        id: j['id'] as String,
        manufacturer: j['manufacturer'] as String,
        model: j['model'] as String,
        modelYear: j['model_year'] as int?,
        displayName: j['display_name'] as String,
      );
}

/// Lightweight stats for the Settings card.
class CloudSyncStats {
  /// Counts pending (locally present, not yet on server) per table.
  /// Computed from `max(local id) - lastSyncedId`. Approximate when
  /// gaps exist (deleted rows) but good enough for "is sync caught up".
  final int pendingTrips;
  final int pendingSnapshots;
  final int pendingSweeps;
  final int pendingLiveLogs;
  /// v0.1.29+29: pending CAN monitor sessions awaiting upload.
  final int pendingCanMonitors;
  const CloudSyncStats({
    this.pendingTrips = 0,
    this.pendingSnapshots = 0,
    this.pendingSweeps = 0,
    this.pendingLiveLogs = 0,
    this.pendingCanMonitors = 0,
  });
  int get totalPending =>
      pendingTrips +
      pendingSnapshots +
      pendingSweeps +
      pendingLiveLogs +
      pendingCanMonitors;
}

/// v0.1.29+18: state machine for one restore operation (pull history
/// from the bridge into local Drift after a reinstall). Independent of
/// CloudSyncStatus — sync continues to push under the *new* identity
/// once the restore advances the cursors at the end.
/// v0.2.51+250: почему восстановление из облака не закончено. Экраны
/// показывают слова по [CloudSyncService.restoreIssueKey]; текст исключения
/// и адрес сервера остаются в журнале и в диагностике.
enum CloudRestoreIssue {
  /// Нет сети, сервер не ответил или временно занят (408/429/5xx).
  noNetwork,

  /// Аккаунт ещё не одобрен, приостановлен или ждёт удаления (его можно
  /// отменить) — сервер пустит позже.
  accountHold,

  /// Сервер отказал в доступе (401, аккаунт отклонён): само не пройдёт.
  denied,

  /// Остальное: ответ сервера не разобрать, ошибка базы. Повтор упёрся бы
  /// в то же место.
  failed,

  /// Остановлено владельцем.
  cancelled,
}

/// v0.1.29+127 (C3): device-side pairing state (CLIENT_API §1.2).
enum CloudPairingStatus {
  idle,

  /// POST /v2/pair/start in flight.
  starting,

  /// user_code on screen, polling /v2/pair/status every `interval`.
  waitingForClaim,

  /// Claimed. If a fresh token was minted (scenario b) the restore
  /// auto-starts — watch restoreStatus/restoreProgress for it.
  paired,

  /// 5-minute window elapsed without a claim.
  expired,

  error,
}

enum CloudRestoreStatus {
  /// Not started, or completed and acknowledged.
  idle,

  /// Validating the candidate client_token (probe GET).
  preflight,

  /// Paginating server data + inserting into Drift.
  fetching,

  /// Finished successfully.
  done,

  /// User pressed Cancel mid-loop. Already-inserted rows are kept;
  /// re-running with the same token resumes via row-level dedup.
  cancelled,

  /// Network or HTTP error stopped the loop. Same resume semantics as
  /// cancelled — retry is safe.
  error,
}

/// v0.1.29+18: counters for the in-flight or last completed restore.
/// `*Inserted` = `*Fetched` − duplicates already present locally.
/// v0.1.65+164 (B4): series/atlas/reveal counters joined the set — the
/// whole point of the restore for the owner is the atlas coming back,
/// and «done» with no numbers was indistinguishable from «done, zero
/// rows» in the field (26.07).
class CloudRestoreProgress {
  /// 'trips' / 'snapshots' / 'done' / null
  final String? phase;
  final int tripsFetched;
  final int tripsInserted;
  final int snapshotsFetched;
  final int snapshotsInserted;
  final int seriesInserted;
  final int atlasInserted;
  final int revealsInserted;

  /// Pages fetched AND applied so far (B1). A restore that dies mid-way
  /// now keeps everything up to this count instead of discarding all.
  final int pagesApplied;

  const CloudRestoreProgress({
    this.phase,
    this.tripsFetched = 0,
    this.tripsInserted = 0,
    this.snapshotsFetched = 0,
    this.snapshotsInserted = 0,
    this.seriesInserted = 0,
    this.atlasInserted = 0,
    this.revealsInserted = 0,
    this.pagesApplied = 0,
  });

  /// True when the restore genuinely brought nothing back. Drives the
  /// «nothing to restore» wording instead of a silent success.
  bool get isEmpty =>
      tripsInserted == 0 &&
      snapshotsInserted == 0 &&
      seriesInserted == 0 &&
      atlasInserted == 0 &&
      revealsInserted == 0;
}

// ─── Service ───────────────────────────────────────────────────────

class CloudSyncService extends ChangeNotifier {
  /// [httpClient] и [sleep] подменяют тесты восстановления
  /// (test/cloud_restore_test.dart); приложение их не передаёт.
  CloudSyncService({
    required AppDatabase db,
    http.Client? httpClient,
    Future<void> Function(Duration)? sleep,
  })  : _db = db,
        _http = httpClient ?? http.Client(),
        _sleep = sleep ?? Future<void>.delayed;

  final AppDatabase _db;

  /// v0.1.38+137: head-unit probe for the pull gate — settable field, not
  /// a constructor parameter. The +136 shape (`ctx.read<HAL>` inside THIS
  /// provider's create) was wrong: Provider.of only walks UP the element
  /// tree, and HAL is registered BELOW CloudSyncService in main.dart, so
  /// the lookup threw ProviderNotFound on every _syncPull tick (field
  /// evidence: HU log 2026-07-13 08:30–08:33, one error per minute).
  /// Correct wiring mirrors the proven `halOwnsTripCheck` pattern: the
  /// HAL provider's create (which CAN see CloudSyncService above it)
  /// assigns this field once HAL exists. Callback, never an import of
  /// the HAL class (AA2). Null / unwired → treated as "not a head unit".
  bool Function()? isHeadUnitCheck;

  /// v0.2.22+221: «токен устройства в общем хранилище сменился». Мост
  /// (BridgeDiagService) читает тот же ключ, но читал его только при
  /// создании и после ручной регистрации на экране настроек. Привязка и
  /// восстановление писали токен молча, а процесс на голове не
  /// перезапускается — тумблер «Удалённая диагностика» оставался серым,
  /// команды моста (114 = bleStartSweepQueue) ждали в очереди. Владелец
  /// токена — этот сервис, поэтому сообщает он, один раз на каждую
  /// запись и удаление ([_announceClientToken]). Проводка в main.dart,
  /// тем же приёмом, что [isHeadUnitCheck]: колбэк, без импорта моста.
  void Function()? onClientTokenChanged;

  /// v0.2.22+221: сеанс аккаунта, отданный `/v2/pair/status` (§1.2,
  /// `account_session`, форма ответа `/v2/auth/otp/verify`). Приходит
  /// ровно один раз, в ответе с первым `client_token`. Получатель —
  /// AccountAuthService; проводка в main.dart, колбэком (правило §0/§10:
  /// слои не знают друг о друге).
  Future<void> Function(Map<String, dynamic> session)? onAccountSession;

  void _announceClientToken(String why) {
    _limits.clear(); // v0.2.53+252: лимит был у прежней записи
    final cb = onClientTokenChanged;
    debugPrint('CloudSync: client token changed ($why) — '
        '${cb == null ? 'no bridge listener wired' : 'bridge notified'}');
    cb?.call();
  }

  // ── persistence keys ──
  static const _kEnabled = 'cloud_sync_enabled';
  static const _kBaseUrl = 'cloud_sync_base_url';
  static const _kDeviceId = 'cloud_sync_device_id';
  static const _kVehicleId = 'cloud_sync_vehicle_id';
  static const _kVehicleName = 'cloud_sync_vehicle_name';
  /// v0.2.31+230: `vehicle.headunit.present` из `/v2/device/me` (Друг 2,
  /// client-api.md §1.3.1, схема DeviceMeHeadunit). Последнее известное
  /// значение — без сети решает оно.
  static const _kVehicleHeadunitPresent = 'cloud_sync_vehicle_headunit_present';
  static const _kVehicleHeadunitLastSeen = 'cloud_sync_vehicle_headunit_last_seen';
  static const _kCursorTrip = 'cloud_sync_cursor_trip';
  static const _kCursorSnapshot = 'cloud_sync_cursor_snapshot';
  static const _kCursorSweep = 'cloud_sync_cursor_sweep';
  // v0.2.22+221: одноразовый сброс курсора свипов (см. init). Ключ
  // описывает БАЗУ и едет с ней в архиве: литерал повторён в
  // ImportService.sweepRewindKey, расхождение ловит гейт CW.
  static const _kSweepRewindDone = 'cloud_sync_sweep_rewind_221';
  static const _kCursorLiveLog = 'cloud_sync_cursor_livelog';
  /// v0.1.29+29: cursor for `/v1/data/ingest/canmonitor` uploads.
  /// Strictly id-ordered, same semantics as livelog cursor.
  static const _kCursorCanMonitor = 'cloud_sync_cursor_canmonitor';
  static const _kLastSuccessAt = 'cloud_sync_last_success_at';
  static const _kLastError = 'cloud_sync_last_error';
  // v0.1.37+136 (F3): incremental sync-down state. Cursor is the global
  // server_seq (§3.9); absent key = 0 → the first pull on an existing
  // install replays the whole history idempotently (this IS the phone
  // migration — no token rotation needed). The trip map links server
  // trips to local autoincrement ids across pulls so snapshots arriving
  // in a later page (or a later pull) still relink. Key: "device:ctid" —
  // device_id is canonical per-row (first-write-wins, curl-confirmed
  // 2026-07-13), used ONLY as a map key, never as a self-echo test.
  static const _kPullCursor = 'cloud_pull_cursor';
  static const _kPullLastAt = 'cloud_pull_last_at';
  static const _kPullTripMap = 'cloud_pull_trip_map';
  // v0.2.44+243: снимки из облака, ждущие свою поездку (см. _snapWait).
  static const _kPullSnapWait = 'cloud_pull_snap_wait';
  // v0.2.51+250: незаконченное восстановление (см. _restorePending) —
  // причина остановки или 'run', место продолжения, граница локальных
  // снимков и список снимков, сделанных за время восстановления.
  static const _kRestorePending = 'cloud_restore_pending';
  static const _kRestoreSince = 'cloud_restore_since';
  static const _kRestoreMaxCtid = 'cloud_restore_max_ctid';
  static const _kRestoreSnapMark = 'cloud_restore_snap_mark';
  static const _kSnapLate = 'cloud_snap_late_ids';
  static const _kSamplesRejectedAt = 'cloud_sync_samples_rejected_at';
  // v0.1.35+134: self-service vehicle descriptor sent on pair/start
  // (server head 0011). NOT the server-assigned _kVehicleId/_kVehicleName
  // pair above — this is what the USER declares their car to be, used
  // by the server to provision a vehicle for accounts that have none.
  static const _kVehDescMake = 'cloud_vehicle_desc_make';
  static const _kVehDescModel = 'cloud_vehicle_desc_model';
  static const _kVehDescName = 'cloud_vehicle_desc_name';
  // v0.1.43+142 §6: optional model year. Stored as int; the wire field
  // `generation` is a STRING per the live /openapi.json (VehicleDescriptor:
  // anyOf[string maxLength 80, null]) — serialized as '$year' in the body.
  static const _kVehDescGeneration = 'cloud_vehicle_desc_generation';

  // v0.1.29+20: per-row push tracking for trips. Trip rows in Drift
  // are MUTABLE (endTrip rewrites aggregates on close), unlike the
  // append-only snapshots/sweeps/livelogs tables. The old
  // `id > _cursorTrip` strategy pushed each trip exactly once at
  // insert time (with endedAt=NULL, all aggregates NULL), so the
  // server kept a half-baked row forever — fixed by paired changes:
  // server now UPSERTs (§P5.2 in ROADMAP), client now pushes a trip
  // only after it has been finalized (endedAt != null) AND remembers
  // which trip ids it has already pushed (this set). _cursorTrip is
  // retained for stats (pending count) but no longer gates push.
  static const _kPushedTripIds = 'cloud_sync_pushed_trip_ids';
  /// v0.2.33+232: uuid строк soh_history, принятых сервером. Множество
  /// маленькое (десятки). Импорт архива его не переносит — тогда журнал
  /// уходит ещё раз, сервер отвечает duplicates, вреда нет.
  static const _kPushedSohUuids = 'cloud_sync_pushed_soh_uuids';

  // v0.2.26+225 — СПИСОК «ОТПРАВИТЬ ЕЩЁ РАЗ». Поездка, уже бывшая в
  // _pushedTripIds, но изменившаяся (разделение энергии), уходит повторно
  // через этот список, а не правкой _pushedTripIds снаружи. В +222
  // requeueTrips снимал id из множества отправленных, и на проде из 451
  // поездки разделения не пришло ни у одной (справка Друга 2 05.11): (а)
  // досчёт при старте звал requeueTrips раньше, чем init загрузил
  // множество из prefs, — снимать было нечего, загрузка возвращала все
  // id; (б) _syncTrips после POST добавлял пакет обратно — id, снятый во
  // время POST, снова помечался отправленным. Теперь _syncTrips снимает
  // из списка только id, бывшие в нём на момент чтения поездок. Оба
  // ключа описывают БАЗУ: литералы повторены в ImportService
  // (repushTripIdsKey, splitRepushSeedKey), расхождение ловит гейт CZ.
  //
  // v0.2.27+226: флаг разовой постановки новый (_226). Постановка +225
  // на голове прошла, но Restore после спаривания очистил список, и ни
  // одна поездка с разделением не ушла (диагноз 06.11, подтверждён
  // Другом 2). Новый флаг ставит их ещё раз; старый ключ стирается в init.
  static const _kRepushTripIds = 'cloud_sync_repush_trip_ids';
  static const _kSplitRepushSeeded = 'cloud_sync_split_repush_226';
  static const _kSplitRepushSeededOld = 'cloud_sync_split_repush_225';

  // v0.1.29+117 (C1, spec v1.3 §3.3): per-entity high-water marks for the
  // uuid-mapping push to POST /v2/sync/uuid-mapping. Key = prefix + entity.
  // Semantics: every local row with id <= watermark has been included in a
  // successfully-accepted mapping POST. Watermarks (instead of a single
  // one-shot flag) close the C1→C4 gap: rows created and pushed via ingest
  // AFTER the initial mapping run (ingest carries no uuid until C4) still get
  // their uuid delivered by the next sync's delta-mapping. Server replay is a
  // free no-op (`already_set`), so advancing late is always safe, advancing
  // early never happens (only after 2xx).
  static const _kUuidMapWmPrefix = 'cloud_sync_uuid_map_wm_';

  // v0.1.29+120 (C4, CLIENT_API §3 dedup rules): push v2 gate. Ingest may
  // carry client_uuid ONLY after the initial uuid-mapping backfill pass has
  // completed for THIS device identity — a v2 row whose matching server row
  // still has client_uuid = NULL would collide on the legacy per-device key.
  // Set once by _syncUuidMapping when a full pass over all 5 entities
  // finishes without deferral; reset only on a new registration (fresh
  // device identity). forceFullResync deliberately does NOT reset it: the
  // server rows keep their uuids through a replay, so v2 push stays safe.
  static const _kUuidMapInitialDone = 'cloud_sync_uuid_map_initial_done';
  bool _uuidMapInitialDone = false;

  /// Canonical entity names per the agreed contract (review Q2). Order is
  /// push order; values are the current watermarks (loaded in init()).
  static const List<String> _uuidMapEntities = [
    'trips',
    'snapshots',
    'sweeps',
    'livelogs',
    'canmonitor',
  ];
  final Map<String, int> _uuidMapWm = {
    for (final e in _uuidMapEntities) e: 0,
  };

  // v0.1.29+18: persisted restore state. Status is non-persistent (in
  // memory only — a restore in flight when the app is killed becomes
  // 'idle' on next launch, and the user re-runs it; dedup makes that
  // safe). The last-completion-time + last-error pair IS persisted so
  // Settings can show "last restore N min ago" across launches.
  static const _kLastRestoreAt = 'cloud_sync_last_restore_at';
  static const _kLastRestoreError = 'cloud_sync_last_restore_error';
  /// v0.1.65+164 (B5): compact one-line outcome of the last completed
  /// restore. Survives the process; the AppDiagLog ring does not.
  static const _kLastRestoreSummary = 'cloud_sync_last_restore_summary';

  /// v0.1.65+164 (B3): page size for the RESTORE pull only. _syncPull
  /// keeps 500 — its pages are incremental and small. The restore is
  /// the one caller that walks the whole history, and a 500-row body
  /// is what the head unit's Wi-Fi could not hold open (26.07).
  static const int _kRestorePullLimit = 200;

  // secure storage key for client_token only
  static const _kTokenKey = 'cloud_sync_client_token';

  static const _defaultBaseUrl = 'https://carbridge.neardo.work';

  // ── state (loaded by init()) ──
  bool _enabled = false;
  String _baseUrl = _defaultBaseUrl;
  String? _clientToken;
  String? _deviceId;
  String? _vehicleId;
  String? _vehicleName;

  int _cursorTrip = 0;
  int _cursorSnapshot = 0;
  int _cursorSweep = 0;
  int _cursorLiveLog = 0;
  /// v0.1.29+29: cursor for CAN monitor session uploads. Same semantics
  /// as [_cursorLiveLog].
  int _cursorCanMonitor = 0;

  // v0.1.37+136 (F3): sync-down state (see the _kPull* key block).
  int _pullCursor = 0;
  DateTime? _lastPullAt;
  String? _lastPullError;
  int _lastPullTrips = 0;
  int _lastPullTripsUpdated = 0;
  int _lastPullSnaps = 0;
  int _lastPullAtlas = 0;
  int _lastPullReveals = 0;
  /// "device:ctid" → local trip id. Persisted as JSON (~1 row/trip).
  final Map<String, int> _pullTripMap = {};

  // ── v0.2.44+243 — СНИМКИ, ЖДУЩИЕ ПОЕЗДКУ ──
  //
  // Открытая поездка из облака на устройство не вставляется (финальное
  // правило [_applyPulledTrip] теперь и для вставки), а её снимки приходят
  // раньше закрытия. Снимок с `trip_client_uuid` (миграция 0024 Друга 2),
  // чьей поездки локально ещё нет, ложится без поездки и запоминается
  // здесь: client_uuid снимка → uuid поездки. Вставка поездки с этим uuid
  // (приём или Restore) привязывает их ([_relinkWaitingSnapshots]).
  // Сохраняется рядом с картой поездок; не больше [_kSnapWaitMax] строк —
  // лишние уходят с самых старых записей.
  //
  // v0.2.45+244: ключ — client_uuid снимка, а не локальный id (+243).
  // После импорта архива с заменой базы тот же id принадлежит другому
  // снимку, и он привязался бы к чужой поездке. Записи +243 с числовым
  // ключом при чтении отбрасываются.
  static const int _kSnapWaitMax = 2000;
  final Map<String, String> _snapWait = {};
  bool _snapWaitDirty = false;

  // ── v0.2.44+243 — ОТКРЫТАЯ ПОЕЗДКА В ОБЛАКО ВО ВРЕМЯ ЕЗДЫ ──
  //
  // Решение 29.11 (Друг 2 и владелец): первая отправка не раньше трёх
  // минут от старта — начало к этому времени окончательное (точный SOC,
  // остаток 0x2EE, одометр), а сервер начало после первой вставки не
  // меняет; дальше раз в пять минут; закрытие — как раньше, по
  // [_tripNeedsPush]. Время — по Stopwatch с момента, когда этот процесс
  // впервые увидел поездку открытой, а не по часам: часы головы прыгают
  // при приходе времени GPS. Такт синхронизации — минута, поэтому первая
  // отправка уходит на 3–4 минуте. Карты в памяти: после смерти процесса
  // открытая поездка уйдёт ещё раз — сервер сливает строку по client_uuid,
  // вреда нет. Строки поездок, которые больше не открыты, снимаются на
  // каждом проходе [_syncTrips].
  //
  // v0.2.46+245: шаг повторной отправки — порог 4.5 минуты, а не 5.
  // Порог проверяется на минутном такте, и часы отправки идут с конца
  // POST, а проверка на следующих тактах — с их начала плюс время до
  // прохода поездок. На пятом такте прошло чуть меньше пяти минут, и
  // открытая поездка уходила на шестом: на сервере шаг ровно 6:00 во
  // всех поездках (справка Друга 2 по +244). Запас в полминуты покрывает
  // разброс начала прохода внутри такта. Чаще раза в 4.5 минуты отправка
  // не уходит; на деле шаг — пять тактов, около 5:00.
  static const int _kOpenTripFirstMs = 3 * 60 * 1000;
  static const int _kOpenTripEveryMs = 4 * 60 * 1000 + 30 * 1000;
  final Map<int, Stopwatch> _openSeen = {};
  final Map<int, Stopwatch> _openSentAt = {};

  /// v0.2.45+244: поездки, уходившие открытыми, — для строки app_log при
  /// отправке закрытия. В +243 строка искала поездку в [_openSeen], а
  /// оттуда закрытую уже снял [_trackOpenTrips], и строка не печаталась
  /// никогда. Запись снимается при отправке закрытия либо когда поездки
  /// больше нет в базе.
  final Set<int> _openEverSent = <int>{};

  // ── v0.2.46+245 — ОДНА ОТПРАВКА ЗАКРЫТОЙ ПОЕЗДКИ ──
  //
  // Справка Друга 2 по +244: на старте следующей поездки закрытая
  // приходила дважды с интервалом в минуту. Причина найдена по коду,
  // по времени строк app_log 02.12: при старте процесса восстановление закрывает поездку-сироту
  // (20:17:15.332), разделение энергии считается по этому закрытию и
  // ставит её в список повторной отправки (.333), а синхронизация старта
  // (`syncOnce(reason: 'enable')`) в это же время уже взяла снимок списка
  // и прочитала поездку закрытой. Поездка уходит как новая, запись в
  // списке остаётся — так задумано в +225: что встало в список после
  // снимка, уходит следующим проходом (20:18:19 `re-sent`). Попала ли
  // запись разделения в первое чтение, зависит от порядка двух записей в
  // базе, и по снимку списка это не определить.
  //
  // Поэтому решает содержимое: для каждой закрытой поездки, отправленной
  // этим процессом, хранится отпечаток отправленной строки (хэш JSON).
  // Поездка из списка повторной отправки, уже отправленная, у которой
  // строка совпадает с отправленной, из списка снимается без отправки
  // (строка `unchanged since sent`). Разделение досчитано позже первой
  // отправки — строка другая, вторая отправка уходит, как раньше.
  // Отпечаток снимают пути, где облако показало, что у него не то, что
  // отправлено ([_queueCloudBehind]), и сброс множества отправленных.
  // Карта в памяти: после смерти процесса её нет, и повтор уходит, как в
  // +244. Потолок [_kSentPrintMax] — уходят самые старые записи.
  static const int _kSentPrintMax = 500;
  final Map<int, int> _sentTripPrint = <int, int>{};

  // v0.1.29+20: tracks which trip ids have been successfully pushed
  // since this device's registration. Loaded from SharedPrefs as a
  // JSON int list. See _kPushedTripIds doc above for rationale.
  final Set<int> _pushedTripIds = <int>{};
  final Set<String> _pushedSohUuids = <String>{};

  /// v0.2.33+232: строки журнала замеров ёмкости пришли с сервера —
  /// main.dart перечитывает показ ёмкости (HAL и UDS). AA2: колбэк.
  void Function()? onSohHistoryApplied;

  /// v0.2.53+252: журнал зарядок — свой приём и своя отправка.
  late final ChargeSync charges = ChargeSync(
    _db,
    post: (body) => _postIngest('/v1/data/ingest/charges', body),
    pull: (since) => _pullEntity('charges', since),
  );

  /// v0.2.54+253: дневные итоги батареи — то же устройство обмена.
  late final BatteryDaySync batteryDays = BatteryDaySync(
    _db,
    post: (body) => _postIngest('/v1/data/ingest/battery_days', body),
    pull: (since) => _pullEntity('battery_days', since),
  );

  /// v0.2.58+257: копия тарифа — одна запись на машину.
  late final TariffSync tariff = TariffSync(passportCall);

  /// Приём одной сущности со своим курсором; null — сервер её не знает.
  Future<Map<String, dynamic>?> _pullEntity(String entity, int since) async {
    try {
      return await _getJson('/v2/sync/pull',
          query: {
            if (_vehicleId != null) 'vehicle': _vehicleId!,
            'entity': entity,
            'since': '$since',
            'limit': '500',
          },
          v2Probe: true);
    } on _EndpointNotDeployedException {
      return null;
    }
  }

  /// Курсоры отдельных приёмов: запись в облаке сменилась.
  Future<void> _resetEntitySync() async {
    await charges.reset();
    await batteryDays.reset(
        phone: (platformKnownCheck?.call() ?? false) && !_onHeadUnit);
    await tariff.reset();
  }

  /// Проба платформы закончена. До неё журнал зарядок не обменивается:
  /// голова, принятая за телефон, уступила бы облаку свои измерения.
  bool Function()? platformKnownCheck;

  /// Голова ли это.
  bool get _onHeadUnit {
    try {
      return isHeadUnitCheck?.call() ?? false;
    } catch (_) {
      return false;
    }
  }

  // ── v0.2.53+252 — ЛИМИТЫ АККАУНТА (§9) ──
  //
  // `account_limit` — не сбой: сервер сам говорит, когда продолжить.
  // Общий повтор 429 (до 5 минут ожидания на каждый запрос) для него
  // бессмыслен. Группы независимы: исчерпанный лимит диагностики поездкам
  // не мешает. Отсчёт — монотонные часы: дата головы бывает неверной.
  static const Set<String> _diagEntities = {'sweeps', 'livelogs', 'canmonitors'};
  final Map<bool, ({AccountLimit limit, Stopwatch since})> _limits = {};

  AccountLimit? _limitFor({required bool diag}) {
    final l = _limits[diag];
    if (l == null) return null;
    if (l.since.elapsed < l.limit.wait) return l.limit;
    _limits.remove(diag);
    return null;
  }

  /// Для экрана: действующий лимит, сперва тот, что держит поездки.
  AccountLimit? get accountLimit =>
      _limitFor(diag: false) ?? _limitFor(diag: true);

  // v0.2.26+225: см. _kRepushTripIds.
  final Set<int> _repushTripIds = <int>{};

  DateTime? _lastSuccessAt;
  String? _lastError;
  DateTime? _samplesRejectedAt;

  // v0.1.29+18: restore state. _restoreCancelRequested is a one-shot
  // flag the fetch loops check between pages; cleared on each
  // startRestore entry.
  CloudRestoreStatus _restoreStatus = CloudRestoreStatus.idle;
  CloudRestoreProgress _restoreProgress = const CloudRestoreProgress();
  String? _restoreError;
  bool _restoreCancelRequested = false;
  // v0.1.29+126: restore barrier — syncOnce is refused while true.
  bool _restoreInProgress = false;

  /// v0.2.51+250 — ВОССТАНОВЛЕНИЕ НЕ ЗАКОНЧЕНО. Ставится до первого запроса
  /// (спаривание — сразу после записи токена, ручной Restore — после
  /// проверки токена) и снимается только успехом, отключением или новой
  /// регистрацией. Переживает смерть процесса: на голове он умирает между
  /// стоянками.
  ///
  /// Пока флаг стоит, `_enabled == false` и отправки нет: курсоры и
  /// водяные знаки uuid ещё не за восстановленными строками. До +250 сбой
  /// сети посреди страниц оставлял синхронизацию выключенной молча, а
  /// ручное включение отправляло с наполовину восстановленной базы
  /// (21–22.12: 615 поездок в очереди). Теперь повтор идёт сам
  /// ([_armRestoreRetry]), а переключатель продолжает восстановление.
  bool _restorePending = false;
  CloudRestoreIssue? _restoreIssue;

  /// С какого места продолжать: `since` первой не применённой страницы.
  int _restoreSince = 0;

  /// Наибольший client_trip_id на применённых страницах.
  int _restoreMaxCtid = 0;

  /// Поколение учётных данных: растёт при новом токене спаривания, новом
  /// восстановлении, отключении и регистрации. Попытка помнит своё
  /// ([_restoreRunGen]); разошлись — попытка устарела и больше ничего не
  /// пишет. Иначе автоповтор, ждущий ответа сервера, затёр бы старым
  /// токеном одноразовый новый или отменил бы отключение.
  int _restoreGen = 0;
  int _restoreRunGen = 0;
  bool get _restoreSuperseded => _restoreRunGen != _restoreGen;

  /// Место, на котором повторная попытка после [CloudRestoreIssue.failed]
  /// уже делалась. Снова `failed` там же — владелец может отказаться от
  /// остатка ([setEnabled]).
  int? _restoreGiveUpAt;

  /// Локальные id снимков применяемой страницы: вставленные ею и найденные
  /// в базе. Они из облака и своими не считаются.
  final Set<int> _restorePageSnaps = <int>{};

  /// Токен незаконченного восстановления. Нужен, пока проверка токена не
  /// прошла: тогда `_clientToken` ещё прежний или пуст. После перезапуска
  /// тот же токен читается из защищённого хранилища.
  String? _restoreToken;
  Timer? _restoreRetryTimer;
  int _restoreRetryN = 0;
  Stopwatch? _restoreLastTry;
  AppLifecycleListener? _lifecycle;

  /// Пауза перед повтором; дальше — последняя. Внутри попытки каждая
  /// страница и так повторяется по [_retryBackoff].
  static const List<Duration> _kRestoreRetry = [
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 10),
    Duration(minutes: 15),
  ];

  /// Возврат из фона повторяет не чаще: на голове фокус уходит и
  /// возвращается при каждом открытии шторки лаунчера.
  static const Duration _kRestoreResumeGap = Duration(seconds: 30);

  /// Снимки, сделанные машиной, пока шло восстановление. Их id ниже
  /// курсора, который восстановление ставит за последней строкой, и без
  /// этого списка они не ушли бы в облако никогда — а ждать сеть можно и
  /// целую поездку. [_restoreSnapMark] — id, до которого снимки уже
  /// разобраны на «из облака» и «свои».
  final Set<int> _snapLate = <int>{};
  int _restoreSnapMark = 0;
  DateTime? _lastRestoreAt;
  String? _lastRestoreSummary;

  CloudSyncStatus _status = CloudSyncStatus.disconnected;

  /// Состояние аккаунта на сервере. `null` — сервер нас пускает.
  /// v0.2.2+201.
  ///
  /// Живёт ОТДЕЛЬНО от `_status`, и это главное в этом патче. `_status`
  /// меняется по многу раз за минуту: начало цикла ставит «идёт обмен»,
  /// конец ставит «готово», сетевая помеха ставит «ошибка». Пока
  /// приостановка аккаунта хранилась там же, любая из этих записей её
  /// стирала — и полоса на экране гасла, хотя сервер по-прежнему
  /// отказывал (найдено Другом 2 живьём 10.08 на сборке +200).
  ///
  /// Записать сюда имеет право только доказательство от сервера:
  /// отказ 403 с кодом про аккаунт ставит состояние, ответ
  /// `/v2/device/me` ставит или снимает его. Ни один расчёт, ни один
  /// удачный цикл и ни одна сетевая ошибка сюда не пишут. В частности
  /// цикл, не сделавший ни одного запроса, не может снять полосу —
  /// снимать её нечем, доказательства нет.
  CloudSyncStatus? _accountGate;
  CloudSyncStats _stats = const CloudSyncStats();
  bool _syncInProgress = false;
  bool _initialized = false;

  /// v0.1.29+9: per CLIENT_API.md §8 + §1, single 401s can be transient
  /// (clock skew on the server, intermittent token store glitch, race
  /// during owner-side admin maintenance). Per the spec, "a sustained
  /// run of 401s (e.g. 3 consecutive ingest 401s) is the signal" to
  /// wipe the token. We count consecutive 401s in memory only — a
  /// successful response of any kind resets to 0. Restart-the-app also
  /// resets to 0 (not persisted), which is what we want: a user who
  /// killed the app between 401s should get fresh attempts, not have
  /// the counter carry across.
  int _consecutiveAuthFailures = 0;

  Timer? _periodicTimer;
  Timer? _heartbeatTimer;
  final http.Client _http;

  /// Пауза между попытками чтения страницы ([_getJson]).
  final Future<void> Function(Duration) _sleep;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  // ── public getters ──
  bool get enabled => _enabled;
  bool get isRegistered => _clientToken != null && _deviceId != null;
  String get baseUrl => _baseUrl;
  String? get deviceId => _deviceId;
  String? get vehicleId => _vehicleId;
  String? get vehicleName => _vehicleName;
  DateTime? get lastSuccessAt => _lastSuccessAt;
  String? get lastError => _lastError;
  CloudSyncStatus get status => _status;
  CloudSyncStats get stats => _stats;
  bool get isInitialized => _initialized;

  // v0.1.29+18: restore observables.
  CloudRestoreStatus get restoreStatus => _restoreStatus;
  CloudRestoreProgress get restoreProgress => _restoreProgress;
  /// Технический текст последней ошибки — для диагностики. На экранах —
  /// [restoreIssueKey].
  String? get restoreError => _restoreError;

  bool get restorePending => _restorePending;

  /// v0.2.53+252: не закончено и ещё продолжится само. Отказ сервера, сбой
  /// и остановка владельцем ждать не дают: журнал зарядок стоял бы вечно.
  bool get restoreWillContinue =>
      _restorePending &&
      (_restoreIssue == null ||
          _restoreIssue == CloudRestoreIssue.noNetwork ||
          _restoreIssue == CloudRestoreIssue.accountHold);
  int get restoreSince => _restoreSince;
  CloudRestoreIssue? get restoreIssue => _restoreIssue;

  /// Ключ строки о незаконченном восстановлении; null — говорить не о чем.
  /// Ключ, а не текст: сервис не знает словаря (как [accountGateStringKey]).
  /// Советовать переключатель можно, только когда он есть на экране, то
  /// есть устройство подключено.
  String? get restoreIssueKey {
    final issue = _restoreIssue;
    if (issue == null) return null;
    final resumable = _restorePending && isRegistered;
    return switch (issue) {
      CloudRestoreIssue.noNetwork => _restorePending
          ? 'cloud.restore.issue.no_network'
          : 'cloud.restore.issue.no_network_once',
      CloudRestoreIssue.accountHold => _restorePending
          ? 'cloud.restore.issue.account_hold'
          : 'cloud.restore.issue.denied',
      CloudRestoreIssue.denied => 'cloud.restore.issue.denied',
      CloudRestoreIssue.failed => resumable
          ? (_restoreGiveUpAt == _restoreSince
              ? 'cloud.restore.issue.failed_again'
              : 'cloud.restore.issue.failed')
          : 'cloud.restore.issue.failed_once',
      CloudRestoreIssue.cancelled => 'cloud.restore.issue.cancelled',
    };
  }

  DateTime? get lastRestoreAt => _lastRestoreAt;
  /// v0.1.65+164 (B5/B6): persisted outcome of the last restore.
  String? get lastRestoreSummary => _lastRestoreSummary;
  bool get isRestoring =>
      _restoreStatus == CloudRestoreStatus.preflight ||
      _restoreStatus == CloudRestoreStatus.fetching;

  /// v0.1.29+18: expose the plaintext client_token to the UI so the
  /// owner can copy it into a password manager. Server stores only
  /// sha256(secret + pepper) per ADR-08 — once forgotten, only an
  /// admin-side rotation can produce a new working token. Letting
  /// the owner back it up themselves removes that round-trip from
  /// the routine head-unit reinstall workflow.
  ///
  /// This is the ONLY public read of `_clientToken`. Sync paths
  /// always use `_clientToken` directly through `_postIngest` /
  /// `_getJson`; this getter is purely for the "Backup client
  /// token" dialog in Settings.
  String? get clientTokenForBackup => _clientToken;

  // v0.1.29+122: read-only diagnostics surface for AppDiagScreen. The
  // +121 field run left three checklist items unverifiable because the
  // gate/watermark/cursor state only ever appeared in debugPrint (ADB-
  // less head unit) or second-hand from the server operator. Exposing
  // them read-only costs nothing and closes that loop on-device.
  bool get uuidMapInitialDone => _uuidMapInitialDone;
  Map<String, int> get uuidMapWatermarks => Map.unmodifiable(_uuidMapWm);
  int get cursorTrip => _cursorTrip;
  int get cursorSnapshot => _cursorSnapshot;
  int get cursorSweep => _cursorSweep;
  int get cursorLiveLog => _cursorLiveLog;
  int get cursorCanMonitor => _cursorCanMonitor;
  int get pushedTripCount => _pushedTripIds.length;

  // v0.1.37+136 (F3): sync-down observability for AppDiagScreen.
  int get pullCursor => _pullCursor;
  DateTime? get lastPullAt => _lastPullAt;
  String? get lastPullError => _lastPullError;
  int get lastPullTrips => _lastPullTrips;
  int get lastPullTripsUpdated => _lastPullTripsUpdated;
  int get lastPullSnaps => _lastPullSnaps;
  // v0.1.59+158: atlas pull counters (diag visibility on the phone —
  // the field check of the sync half reads these).
  int get lastPullAtlas => _lastPullAtlas;
  int get lastPullReveals => _lastPullReveals;

  // ─── init / disposal ─────────────────────────────────────────────

  /// Load persisted state + start background timers if conditions met.
  /// Safe to call once; idempotent on subsequent calls.
  Future<void> init() async {
    if (_initialized) return;
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool(_kEnabled) ?? false;
    _baseUrl = prefs.getString(_kBaseUrl) ?? _defaultBaseUrl;
    _deviceId = prefs.getString(_kDeviceId);
    _vehicleId = prefs.getString(_kVehicleId);
    _vehicleName = prefs.getString(_kVehicleName);
    _vehicleHeadunitPresent = prefs.getBool(_kVehicleHeadunitPresent);
    _vehicleHeadunitLastSeen = prefs.getString(_kVehicleHeadunitLastSeen);
    _cursorTrip = prefs.getInt(_kCursorTrip) ?? 0;
    _cursorSnapshot = prefs.getInt(_kCursorSnapshot) ?? 0;
    // v0.2.22+221 — КУРСОР СВИПОВ ОДИН РАЗ НАЗАД В НОЛЬ. До +221 прогон
    // уходил целиком один раз, даже незавершённым: на сервере лежат
    // обрезанные снимки (телефон 1, 3, 5, 6, 8, голова 1, 2 — справка
    // Друга 2 22.10). Сервер с 22.10 дописывает прогон по client_uuid и
    // (прогон, sequence), повтор полного — ничего не меняет, поэтому
    // переотправка всей истории безопасна и дорастит обрезанные. Флаг
    // ставится ПОСЛЕ курсора: падение между ними повторит сброс, а не
    // потеряет его. Импорт архива без флага сбрасывает его (ImportService),
    // и тогда сброс случится и для истории из архива.
    if (!(prefs.getBool(_kSweepRewindDone) ?? false)) {
      final was = prefs.getInt(_kCursorSweep) ?? 0;
      await prefs.setInt(_kCursorSweep, 0);
      await prefs.setBool(_kSweepRewindDone, true);
      debugPrint('CloudSync: sweep cursor rewound to 0 '
          '(one-time, +221; was $was)');
    }
    _cursorSweep = prefs.getInt(_kCursorSweep) ?? 0;
    _cursorLiveLog = prefs.getInt(_kCursorLiveLog) ?? 0;
    _cursorCanMonitor = prefs.getInt(_kCursorCanMonitor) ?? 0;
    // v0.1.29+117 (C1): uuid-mapping watermarks. Absent key (first launch
    // after the +117 upgrade) = 0 = full mapping backfill on next sync.
    for (final e in _uuidMapEntities) {
      _uuidMapWm[e] = prefs.getInt('$_kUuidMapWmPrefix$e') ?? 0;
    }
    _uuidMapInitialDone = prefs.getBool(_kUuidMapInitialDone) ?? false;
    final lastTs = prefs.getInt(_kLastSuccessAt);
    if (lastTs != null) {
      _lastSuccessAt = DateTime.fromMillisecondsSinceEpoch(lastTs);
    }
    _lastError = prefs.getString(_kLastError);
    // v0.2.2+201: если приложение закрыли при отказе по аккаунту, полоса
    // должна стоять сразу после запуска, а не через секунду-две, когда
    // ответит первый опрос состояния устройства. Восстанавливаем из
    // сохранённого кода — тем же соответствием, что и живой отказ.
    //
    // Это ДОГАДКА, а не доказательство: код сохранён с прошлого раза, и
    // за время, пока приложение было закрыто, отказ могли снять. Ниже
    // init всё равно спрашивает `/v2/device/me`, и его ответ перепишет
    // догадку на настоящее состояние. Ошибиться в эту сторону безопасно:
    // лишняя секунда полосы не вредит, а её отсутствие при живом отказе
    // — это ровно тот дефект, который мы чиним.
    final savedGate = _lastError;
    if (savedGate != null) {
      switch (savedGate) {
        case 'account_pending':
          _accountGate = CloudSyncStatus.pendingApproval;
          break;
        case 'account_suspended':
          _accountGate = CloudSyncStatus.accountSuspended;
          break;
        case 'account_deletion_pending':
          _accountGate = CloudSyncStatus.accountDeletionPending;
          break;
        case 'account_rejected':
        case 'account_blocked':
          _accountGate = CloudSyncStatus.accessDenied;
          break;
        default:
          break;
      }
    }
    // v0.1.35+134: user-declared vehicle descriptor.
    _vehDescMake = prefs.getString(_kVehDescMake);
    _vehDescModel = prefs.getString(_kVehDescModel);
    _vehDescName = prefs.getString(_kVehDescName);
    // v0.1.43+142 §6: optional model year.
    _vehDescGeneration = prefs.getInt(_kVehDescGeneration);
    final samplesRej = prefs.getInt(_kSamplesRejectedAt);
    if (samplesRej != null) {
      _samplesRejectedAt =
          DateTime.fromMillisecondsSinceEpoch(samplesRej);
    }
    // v0.1.29+18: restore — only the cross-launch fields. _restoreStatus
    // stays idle on launch; v0.2.51+250: незаконченное восстановление
    // продолжается само в конце init ([_loadRestorePending]).
    final lastRestoreTs = prefs.getInt(_kLastRestoreAt);
    if (lastRestoreTs != null) {
      _lastRestoreAt = DateTime.fromMillisecondsSinceEpoch(lastRestoreTs);
    }
    await _loadRestorePending(prefs);
    _lastRestoreSummary = prefs.getString(_kLastRestoreSummary);

    // v0.1.37+136 (F3): sync-down state. Errors in the map JSON are
    // swallowed to an empty map — worst case a few snapshots relink via
    // the unique-ctid fallback or land with tripId=null (degradation,
    // not corruption).
    _pullCursor = prefs.getInt(_kPullCursor) ?? 0;
    final pullTs = prefs.getInt(_kPullLastAt);
    if (pullTs != null) {
      _lastPullAt = DateTime.fromMillisecondsSinceEpoch(pullTs);
    }
    final mapRaw = prefs.getString(_kPullTripMap);
    if (mapRaw != null) {
      try {
        final decoded = jsonDecode(mapRaw);
        if (decoded is Map<String, dynamic>) {
          decoded.forEach((k, v) {
            if (v is int) _pullTripMap[k] = v;
          });
        }
      } catch (_) {
        // ignore — see above.
      }
    }
    // v0.2.44+243: снимки, ждущие поездку. Битый JSON — пустая карта:
    // снимки останутся без поездки, как до +243.
    final waitRaw = prefs.getString(_kPullSnapWait);
    if (waitRaw != null) {
      try {
        final decoded = jsonDecode(waitRaw);
        if (decoded is Map<String, dynamic>) {
          decoded.forEach((k, v) {
            if (_kUuidShape.hasMatch(k) && v is String) _snapWait[k] = v;
          });
        }
      } catch (_) {
        // ignore — see above.
      }
    }

    // v0.1.29+20: load pushed-trip-id set. Stored as JSON int list
    // (SharedPreferences supports List<String> natively but ints get
    // round-tripped through JSON to avoid String/int conversion noise).
    //
    // Note on first launch from a +17/+18/+19 upgrade: the key will be
    // absent and the set stays empty, so the next syncOnce will push
    // ALL locally-closed trips. Server-side UPSERT (§P5.2) absorbs
    // those as `{received:N, inserted:0, duplicates:N}` no-op merges
    // for trips already there, and as proper finalizes for trips that
    // +19 pushed prematurely with endedAt=NULL. Total cost is N HTTP
    // posts where N is the lifetime closed-trip count on this install
    // — acceptable in our scale, and avoids a subtle bug where the
    // migration would seed `pushed = closed-and-cursored` and then
    // skip the very re-push the +20 fix exists to enable.
    final sohJson = prefs.getString(_kPushedSohUuids);
    if (sohJson != null) {
      try {
        final decoded = jsonDecode(sohJson);
        if (decoded is List) {
          for (final v in decoded) {
            if (v is String) _pushedSohUuids.add(v);
          }
        }
      } catch (_) {/* bad blob — the journal re-sends, server dedups */}
    }
    final pushedJson = prefs.getString(_kPushedTripIds);
    if (pushedJson != null) {
      try {
        final decoded = jsonDecode(pushedJson);
        if (decoded is List) {
          for (final v in decoded) {
            if (v is int) _pushedTripIds.add(v);
          }
        }
      } on FormatException {
        debugPrint('CloudSync: corrupted pushed-trip-ids json, ignoring');
      }
    }
    // v0.2.26+225: список повторной отправки. Объединение, а не замена:
    // requeueTrips мог прийти раньше init (досчёт разделения при старте).
    _repushTripIds.addAll(_readIntList(prefs, _kRepushTripIds));
    // Разово: все поездки, посчитанные на этом устройстве в +222/+223, —
    // в список. Флаг ставится ПОСЛЕ списка: падение между ними повторит
    // постановку (множество, повтор безвреден), а не потеряет её.
    // v0.2.27+226: флаг +225 больше никто не читает — не копим его.
    await prefs.remove(_kSplitRepushSeededOld);
    if (!(prefs.getBool(_kSplitRepushSeeded) ?? false)) {
      try {
        final ids = await _db.tripIdsWithEnergySplit();
        _repushTripIds.addAll(ids);
        await _saveRepushTripIds(prefs);
        await prefs.setBool(_kSplitRepushSeeded, true);
        debugPrint('CloudSync: ${ids.length} trip(s) with energy split '
            'queued for re-send (one-time, +226)');
      } catch (e) {
        debugPrint('CloudSync: split re-send seed failed ($e), will retry');
      }
    }
    try {
      _clientToken = await _secureStorage.read(key: _kTokenKey);
    } catch (e) {
      // On some emulators or rooted devices, the keystore may be
      // unavailable. We don't want to crash the app — just treat the
      // user as disconnected; setup flow will retry the write.
      debugPrint('CloudSync: secure storage read failed: $e');
      _clientToken = null;
    }
    _initialized = true;
    // v0.1.48+147 (K5): one-time repair of trips finalized with NULL end
    // anchors (the pre-+147 hold-expiry defect — field case id93: 45 km
    // driven, end_odometer + distance_km both NULL). Runs here, AFTER
    // _pushedTripIds is loaded and BEFORE the timers start, so repaired
    // rows are requeued and the very first syncOnce re-pushes them —
    // push v2 UPSERTs by (vehicle_id, client_uuid), so the server row
    // heals too and a future restore can't resurrect the nulls.
    await _backfillTripEndAnchors(prefs);
    _recomputeStatus();
    await _recomputeStats();
    _restartTimers();
    notifyListeners();
    // v0.1.30+129: prefetch the hardware fingerprint for the diag screen
    // (also sent later on pair/start). Fire-and-forget — non-fatal.
    unawaited(NativeCarChannel.instance.hwFingerprint().then((v) {
      if (v != null) {
        _hwFingerprint = v.length > 200 ? v.substring(0, 200) : v;
        notifyListeners();
      }
    }).catchError((_) {}));
    // v0.1.42+141: seed the "linked to account" line on startup.
    // Fire-and-forget, display-only (see fetchDeviceMe).
    if (_clientToken != null) unawaited(fetchDeviceMe());
    // v0.2.51+250: незаконченное восстановление — при запуске и возврате.
    _lifecycle = AppLifecycleListener(onResume: () {
      final last = _restoreLastTry;
      if (last != null && last.elapsed < _kRestoreResumeGap) return;
      if (_restoreRetries) unawaited(_resumeRestore('resume'));
    });
    if (_restoreRetries) unawaited(_resumeRestore('launch'));
  }

  /// v0.1.48+147 (K5): repair closed trips whose end anchors were nulled by
  /// the pre-+147 hold-expiry defect (park-confirm close firing after the
  /// odometer/trip_a holds lapsed). For each closed trip with a NULL
  /// end_odometer, adopt the odometer of the last snapshot captured INSIDE
  /// the trip (started_at ≤ captured_at ≤ ended_at) — snapshots proved to be
  /// the reliable odometer oracle in the 17.07 mileage audit (1619 vs 680 km).
  /// A NULL distance_km is then recomputed as end−start when both anchors
  /// exist and the delta is sane. Repaired rows leave _pushedTripIds so the
  /// next syncOnce re-pushes them (uuid-keyed UPSERT heals the server row).
  /// One-time via prefs flag; a fresh install after restore re-runs it
  /// harmlessly (no null-anchor rows → no-op).
  static const _kEndAnchorBackfillDone = 'trip_end_anchor_backfill_147';

  Future<void> _backfillTripEndAnchors(SharedPreferences prefs) async {
    if (prefs.getBool(_kEndAnchorBackfillDone) ?? false) return;
    try {
      final trips = await _db.getAllTrips();
      final broken = trips
          .where((t) =>
              t.endedAt != null &&
              (t.endOdometer == null || t.distanceKm == null))
          .toList();
      if (broken.isEmpty) {
        await prefs.setBool(_kEndAnchorBackfillDone, true);
        return;
      }
      // Snapshot odometer timeline, oldest→newest, nulls dropped.
      final snaps = (await _db.getAllSnapshots())
          .where((s) => s.odometer != null)
          .toList()
        ..sort((a, b) => a.capturedAt.compareTo(b.capturedAt));
      var fixedOdo = 0, fixedDist = 0;
      final requeue = <int>[];
      for (final t in broken) {
        double? endOdo = t.endOdometer;
        if (endOdo == null) {
          // Last in-trip snapshot. Linear scan is fine at our scale
          // (~1.7k snapshots × a handful of broken rows, one-time).
          for (final s in snaps.reversed) {
            if (s.capturedAt.isAfter(t.endedAt!)) continue;
            if (s.capturedAt.isBefore(t.startedAt)) break;
            endOdo = s.odometer;
            break;
          }
        }
        double? dist = t.distanceKm;
        if (dist == null &&
            endOdo != null &&
            t.startOdometer != null) {
          final d = endOdo - t.startOdometer!;
          // Sanity: non-negative, and no plausible single trip exceeds
          // 2000 km (guards against a cross-trip snapshot mismatch).
          if (d >= 0 && d < 2000) dist = d;
        }
        final wantOdo = t.endOdometer == null && endOdo != null;
        final wantDist = t.distanceKm == null && dist != null;
        if (!wantOdo && !wantDist) continue;
        await (_db.update(_db.trips)..where((r) => r.id.equals(t.id)))
            .write(TripsCompanion(
          endOdometer: wantOdo ? Value(endOdo) : const Value.absent(),
          distanceKm: wantDist ? Value(dist) : const Value.absent(),
        ));
        if (wantOdo) fixedOdo++;
        if (wantDist) fixedDist++;
        requeue.add(t.id);
      }
      if (requeue.isNotEmpty) {
        _pushedTripIds.removeAll(requeue);
        await prefs.setString(
            _kPushedTripIds, jsonEncode(_pushedTripIds.toList()));
      }
      debugPrint('CloudSync: end-anchor backfill — scanned '
          '${broken.length} null-anchor trip(s), repaired odo=$fixedOdo '
          'dist=$fixedDist, requeued ${requeue.length} for re-push');
      await prefs.setBool(_kEndAnchorBackfillDone, true);
    } catch (e) {
      // Best-effort: never block init. Flag NOT set — retried next launch.
      debugPrint('CloudSync: end-anchor backfill failed ($e), will retry');
    }
  }

  @override
  void dispose() {
    _periodicTimer?.cancel();
    _heartbeatTimer?.cancel();
    _deviceMeTimer?.cancel();
    _pairPollTimer?.cancel(); // v0.1.29+127
    _restoreRetryTimer?.cancel();
    _lifecycle?.dispose();
    _http.close();
    super.dispose();
  }

  // ─── v0.1.29+127 (C3): pairing — device side (CLIENT_API §1.2) ────
  //
  // OAuth device-flow with two secrets that must never be conflated:
  //   * device_code — long, token-releasing. Lives ONLY in
  //     [_pairDeviceCode] (private, no getter), is never rendered,
  //     never logged, never interpolated into diag lines.
  //   * user_code — short, display-only. Shown big on this device,
  //     typed on the signed-in phone. Yields approval, never a token.
  //
  // Two scenarios, one flow:
  //   (a) live device (has a token): pair/start goes out with Bearer —
  //       claim just attaches the device to the account, token
  //       unchanged, nothing else happens.
  //   (b) fresh device (post-reinstall, no token): pair/start without
  //       auth; on "paired" the poll delivers a minted client_token
  //       EXACTLY ONCE → persisted to secure storage immediately, then
  //       startRestore() auto-runs with it (barrier +126 applies) —
  //       the manual paste-a-token step is gone.

  CloudPairingStatus _pairingStatus = CloudPairingStatus.idle;
  String? _pairUserCode;
  String? _pairDeviceCode; // token-releasing secret — no getter, ever
  DateTime? _pairExpiresAt;
  int _pairIntervalSec = 2;
  String? _pairError;
  Timer? _pairPollTimer;
  bool _pairPollInFlight = false;
  bool _pairMintedFresh = false;
  // v0.1.30+129: hardware fingerprint (ANDROID_ID) sent on pair/start so
  // the server re-attaches a reinstalled device to its existing identity
  // (§1.2). Cached for the diag screen; shown shortened there, never
  // logged in full.
  String? _hwFingerprint;
  // v0.1.30+129: attach_mode from the last paired response —
  // 'new' (fresh device row) or 'reattached' (existing row reused).
  String? _lastAttachMode;

  // ─── v0.1.42+141: device whoami (GET /v2/device/me, Appendix A) ───
  //
  // Read-only self-identity by the DEVICE token: "linked to
  // a***@mail.ru · pending". Closes the field complaint "entered the
  // code — and silence": the head unit has no account session (by
  // design) and until now had no way to show whom it belongs to.
  //
  // DISPLAY-ONLY by decree (Alex Q3, 14.07): this plane must never
  // touch CloudSyncStatus and never contribute to
  // _consecutiveAuthFailures — enforcement stays with the 403
  // account_* machinery (+133). Hence a deliberately self-contained
  // fetch below (direct _http.get, short timeout, no retries, all
  // failures swallowed to a diag line) instead of _getJson, whose 401
  // counter and _AccountGateException would couple the planes.
  //
  // email_masked arrives ALREADY masked by the server (first char +
  // domain) — the head unit is a shared car screen, the full address
  // never reaches this client. account:null = legacy device from the
  // setup-token era that was never claimed to an account.
  String? _deviceMeEmail; // masked, e.g. 'a***@mail.ru'
  String? _deviceMeStatus; // pending|approved|rejected|blocked
  bool? _deviceMeLinked; // null = never fetched OK; false = account:null
  DateTime? _deviceMeFetchedAt;
  bool _deviceMeInFlight = false;

  /// v0.1.98+197: периодический опрос состояния устройства.
  ///
  /// До этого патча ручка дёргалась ровно трижды: при запуске, после
  /// привязки и по ручному нажатию. Контракт v1.3 кладёт в неё СРОК
  /// удаления аккаунта, начатого с публичной веб-страницы, — а такой
  /// срок без периодического опроса не доехал бы до экрана в машине
  /// вовсе, хоть все тридцать дней.
  ///
  /// Десять минут согласованы с Другом 2 письменно, вместе с его
  /// встречным обязательством: ручка не получает гейт одобрения и не
  /// получает лимит строже одного запроса в минуту без предупреждения
  /// заранее.
  ///
  /// Остаётся ТОЛЬКО показом: `fetchDeviceMe` не трогает
  /// `CloudSyncStatus` и не участвует в счёте подряд идущих 401 —
  /// решение владельца от 14.07 в силе. Единственное исключение,
  /// разрешённое владельцем 08.08, — стирание местной метки об
  /// удалении, и оно приедет вместе с кнопками, не здесь.
  Timer? _deviceMeTimer;

  /// Текущий период опроса `/v2/device/me` — чтобы не пересоздавать
  /// таймер на каждый вызов и не сдвигать этим момент следующего
  /// запроса. v0.2.2+201.
  Duration? _deviceMePeriod;

  /// v0.2.31+230 — ЕСТЬ ЛИ У МАШИНЫ ГОЛОВА. null — неизвестно (сервер
  /// без поля или ответа ещё не было): поведение телефона прежнее. Порогом
  /// служит только `present`; `last_seen_at` — для показа в диагностике
  /// (отозванные головы сервер не считает — решение 09.11).
  bool? _vehicleHeadunitPresent;
  String? _vehicleHeadunitLastSeen;
  bool? get vehicleHeadunitPresent => _vehicleHeadunitPresent;
  String? get vehicleHeadunitLastSeen => _vehicleHeadunitLastSeen;

  String? get deviceMeEmail => _deviceMeEmail;
  String? get deviceMeStatus => _deviceMeStatus;
  bool? get deviceMeLinked => _deviceMeLinked;
  DateTime? get deviceMeFetchedAt => _deviceMeFetchedAt;

  /// Fetch /v2/device/me (not gated by approval — it exists precisely
  /// so a PENDING device can say "waiting for approval" instead of
  /// silence). Call sites: init() when a token is present, both paired
  /// branches of the pair poll, and a manual tap on the settings line.
  ///
  /// [tokenOverride] serves the scenario-(b) paired branch: the minted
  /// token is persisted to secure storage there but [_clientToken] is
  /// swapped later by the auto-restore — whoami must not race that.
  Future<void> fetchDeviceMe({String? tokenOverride}) async {
    final token = tokenOverride ?? _clientToken;
    if (token == null || _deviceMeInFlight) return;
    _deviceMeInFlight = true;
    try {
      final resp = await _http.get(
        Uri.parse('$_baseUrl/v2/device/me'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) {
        // 401 dead token, 404 not deployed, 5xx — all non-fatal here;
        // the UI keeps the last known line (or '—' if never fetched).
        debugPrint('CloudSync: device/me HTTP ${resp.statusCode} '
            '(display-only, keeping last known)');
        return;
      }
      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) {
        debugPrint('CloudSync: device/me unexpected JSON shape');
        return;
      }
      final acct = decoded['account'];
      if (acct is Map<String, dynamic>) {
        final em = acct['email_masked'];
        final st = acct['status'];
        _deviceMeEmail = (em is String && em.isNotEmpty) ? em : null;
        _deviceMeStatus = st is String ? st : null;
        _deviceMeLinked = true;
        // ── ИСТОЧНИК ИСТИНЫ О СОСТОЯНИИ АККАУНТА. v0.2.2+201 ──
        //
        // Решение владельца 10.08, окно №17, расширяющее разрешение от
        // 08.08: этому запросу позволено задавать состояние аккаунта в
        // приложении и возобновлять обмен, когда пришёл `approved`.
        // Токен, курсоры, счётчик отказов и записи о переданных строках
        // он по-прежнему не касается.
        //
        // Почему именно он: сервер не блокирует его никогда, он работает
        // по токену устройства и потому годится на головном устройстве,
        // где запрос про аккаунт недоступен. Состояние отсюда не зависит
        // от того, какой путь последним получил отказ, — значит его не
        // погасит ни свайп, ни удачный цикл, ни сетевая помеха.
        if (st is String && st.isNotEmpty) {
          await _applyAccountStatus(st);
        }
      } else {
        // account: null — legacy device, never claimed.
        _deviceMeEmail = null;
        _deviceMeStatus = null;
        _deviceMeLinked = false;
      }

      // v0.1.66+165: /v2/device/me отдаёт `vehicle: {id,
      // display_name}` (подтверждено Другом 2 27.07), а клиент его
      // не читал. Отсюда «(неизвестный автомобиль)» в настройках и
      // пустой _vehicleId на пути спаривания: до +165 машина
      // приезжала ТОЛЬКО через register-device, и attach-путь
      // оставался без неё навсегда. `id` принимаем и строкой, и
      // числом — контракт фиксирует поле, но не его тип.
      final veh = decoded['vehicle'];
      if (veh is Map<String, dynamic>) {
        final rawId = veh['id'];
        final vid = rawId is String
            ? rawId
            : (rawId is num ? '$rawId' : null);
        final vname = veh['display_name'];
        final prefs = await SharedPreferences.getInstance();
        if (vid != null && vid.isNotEmpty) {
          _vehicleId = vid;
          await prefs.setString(_kVehicleId, vid);
        }
        if (vname is String && vname.isNotEmpty) {
          _vehicleName = vname;
          await prefs.setString(_kVehicleName, vname);
        }
        await _takeFloorFromMe(veh['max_client_trip_id']);
        // v0.2.31+230: `vehicle.headunit {present, last_seen_at}`. Нет
        // поля — признак снимается (поведение как до +230).
        final hu = veh['headunit'];
        final present = hu is Map<String, dynamic> ? hu['present'] : null;
        if (present is bool) {
          final ls = (hu as Map<String, dynamic>)['last_seen_at'];
          _vehicleHeadunitPresent = present;
          _vehicleHeadunitLastSeen = ls is String ? ls : null;
          await prefs.setBool(_kVehicleHeadunitPresent, present);
          if (ls is String) {
            await prefs.setString(_kVehicleHeadunitLastSeen, ls);
          } else {
            await prefs.remove(_kVehicleHeadunitLastSeen);
          }
        } else {
          _vehicleHeadunitPresent = null;
          _vehicleHeadunitLastSeen = null;
          await prefs.remove(_kVehicleHeadunitPresent);
          await prefs.remove(_kVehicleHeadunitLastSeen);
        }
      }

      _deviceMeFetchedAt = DateTime.now();
      debugPrint('CloudSync: device/me ok, '
          '${_deviceMeLinked == true ? '${_deviceMeEmail ?? '?'}, ${_deviceMeStatus ?? '?'}' : 'not linked'}'
          ', vehicle=${_vehicleName ?? '?'} (${_vehicleId ?? '?'})'
          ', headunit=${_vehicleHeadunitPresent ?? '?'}');
      notifyListeners();
    } catch (e) {
      // Network blip / malformed body — display-only plane, swallow.
      debugPrint('CloudSync: device/me fetch failed (non-fatal): $e');
    } finally {
      _deviceMeInFlight = false;
    }
  }

  // v0.1.35+134: vehicle descriptor (make/model/name) — persisted,
  // always included in pair/start when set. For accounts that already
  // own a vehicle the server ignores it; for fresh accounts it
  // provisions the vehicle at claim (otherwise claim → 400 no_vehicle).
  String? _vehDescMake;
  String? _vehDescModel;
  String? _vehDescName;
  // v0.1.43+142 §6: optional model year (int locally; sent as a string —
  // the contract's `generation` field is a string, verified live Q5).
  int? _vehDescGeneration;

  String? get vehDescMake => _vehDescMake;
  String? get vehDescModel => _vehDescModel;
  String? get vehDescName => _vehDescName;
  int? get vehDescGeneration => _vehDescGeneration;

  /// True when pair/start will carry a vehicle block.
  bool get hasVehicleDescriptor =>
      (_vehDescMake?.isNotEmpty ?? false) &&
      (_vehDescModel?.isNotEmpty ?? false);

  /// v0.1.35+134: persist the user-declared vehicle. Values are stored
  /// and sent AS-IS (trimmed, length-capped) — no brand is ever
  /// substituted client- or server-side (multi-make contract rule).
  Future<void> setVehicleDescriptor({
    required String make,
    required String model,
    String? name,
    int? generation,
  }) async {
    String cap(String s) {
      final t = s.trim();
      return t.length > 80 ? t.substring(0, 80) : t;
    }

    _vehDescMake = cap(make);
    _vehDescModel = cap(model);
    final n = name == null ? '' : cap(name);
    _vehDescName = n.isEmpty ? null : n;
    // v0.1.43+142 §6: year sanity band 1990..2099 — anything outside
    // (typos, partial input) is treated as "not set", never sent.
    _vehDescGeneration =
        (generation != null && generation >= 1990 && generation <= 2099)
            ? generation
            : null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kVehDescMake, _vehDescMake!);
    await prefs.setString(_kVehDescModel, _vehDescModel!);
    if (_vehDescName != null) {
      await prefs.setString(_kVehDescName, _vehDescName!);
    } else {
      await prefs.remove(_kVehDescName);
    }
    if (_vehDescGeneration != null) {
      await prefs.setInt(_kVehDescGeneration, _vehDescGeneration!);
    } else {
      await prefs.remove(_kVehDescGeneration);
    }
    notifyListeners();
  }

  CloudPairingStatus get pairingStatus => _pairingStatus;
  String? get pairUserCode => _pairUserCode;
  DateTime? get pairExpiresAt => _pairExpiresAt;
  String? get pairError => _pairError;
  bool get pairMintedFresh => _pairMintedFresh;
  String? get hwFingerprint => _hwFingerprint;
  String? get lastAttachMode => _lastAttachMode;
  int get pairSecondsLeft {
    final t = _pairExpiresAt;
    if (t == null) return 0;
    final d = t.difference(DateTime.now()).inSeconds;
    return d > 0 ? d : 0;
  }

  Future<void> startPairing({
    required String kind,
    String? displayName,
  }) async {
    if (_pairingStatus == CloudPairingStatus.starting ||
        _pairingStatus == CloudPairingStatus.waitingForClaim) {
      return;
    }
    _pairError = null;
    _pairMintedFresh = false;
    _pairUserCode = null;
    _pairingStatus = CloudPairingStatus.starting;
    notifyListeners();
    // v0.1.30+129: best-effort hardware fingerprint. Any failure or
    // slowness degrades to "field not sent" — pairing never blocks on it.
    String? fp;
    try {
      fp = await NativeCarChannel.instance
          .hwFingerprint()
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      fp = null;
    }
    if (fp != null && fp.length > 200) fp = fp.substring(0, 200); // §1.2 cap
    _hwFingerprint = fp;
    try {
      final resp = await _http
          .post(
            Uri.parse('$_baseUrl/v2/pair/start'),
            headers: {
              'Content-Type': 'application/json',
              // Scenario (a): a live device authenticates so the claim
              // attaches it instead of minting a new token.
              //
              // v0.2.51+250: сервер этот токен уже отверг — с ним
              // спаривание не пройдёт, нужен новый.
              if (isRegistered &&
                  _clientToken != null &&
                  !(_restorePending &&
                      _restoreIssue == CloudRestoreIssue.denied))
                'Authorization': 'Bearer $_clientToken',
            },
            body: jsonEncode({
              'kind': kind,
              'client_kind': 'flutter-bz5-companion',
              'display_name': displayName ??
                  (kind == 'headunit' ? 'BZ5 head unit' : 'BZ5 phone'),
              // v0.1.30+129 (§1.2): lets the server reuse the existing
              // device row after reinstall instead of minting a new one.
              if (fp != null) 'hw_fingerprint': fp,
              // v0.1.35+134 (§1.2, server head 0011): self-service
              // vehicle provisioning. Rule per contract addendum:
              // "always send it if you have it" — accounts that already
              // own a vehicle get it ignored server-side; fresh accounts
              // get their vehicle created at claim. Without this a new
              // account hits 400 no_vehicle and cannot sync.
              if (hasVehicleDescriptor)
                'vehicle': {
                  'make': _vehDescMake,
                  'model': _vehDescModel,
                  // v0.1.43+142 §6: contract type is STRING (live
                  // /openapi.json, Q5) — serialize the int as text.
                  if (_vehDescGeneration != null)
                    'generation': '$_vehDescGeneration',
                  if (_vehDescName != null) 'name': _vehDescName,
                },
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode == 200) {
        final j = jsonDecode(resp.body) as Map<String, dynamic>;
        _pairDeviceCode = j['device_code'] as String?;
        _pairUserCode = j['user_code'] as String?;
        final iv = j['interval'];
        _pairIntervalSec = iv is int && iv > 0 ? iv : 2;
        final exp = j['expires_in'];
        _pairExpiresAt = DateTime.now()
            .add(Duration(seconds: exp is int && exp > 0 ? exp : 300));
        if (_pairDeviceCode == null || _pairUserCode == null) {
          _pairError = 'malformed pair/start response';
          _pairingStatus = CloudPairingStatus.error;
        } else {
          _pairingStatus = CloudPairingStatus.waitingForClaim;
          _pairPollTimer = Timer.periodic(
              Duration(seconds: _pairIntervalSec),
              (_) => _pollPairStatus());
          // Codes deliberately NOT logged — user_code is on the screen,
          // device_code must stay out of every sink.
          debugPrint('CloudSync: pairing started '
              '(${isRegistered ? 'live device' : 'fresh device'}, '
              'expires in ${pairSecondsLeft}s, poll ${_pairIntervalSec}s)');
        }
      } else {
        _pairError = 'pair/start HTTP ${resp.statusCode}';
        _pairingStatus = CloudPairingStatus.error;
        debugPrint('CloudSync: $_pairError');
      }
    } catch (e) {
      _pairError = 'network: $e';
      _pairingStatus = CloudPairingStatus.error;
      debugPrint('CloudSync: pair/start failed: $e');
    }
    notifyListeners();
  }

  /// v0.2.53+252 — ПРИВЯЗКА БЕЗ ВТОРОГО УСТРОЙСТВА. Владелец уже вошёл
  /// на этом же экране, и код привязки приложение подтверждает само
  /// ([claim] — AccountAuthService.claimPairing). Сервер это разрешает
  /// (Друг 2, 22.12). Возвращает null или код ошибки; дальше — тот же
  /// путь, что у привязки с телефона.
  Future<String?> pairWithOwnAccount({
    required String kind,
    required Future<String?> Function(String userCode) claim,
  }) async {
    // Прежняя попытка могла остаться открытой: код у неё старый.
    if (_pairingStatus == CloudPairingStatus.starting) return 'busy';
    cancelPairing();
    await startPairing(kind: kind);
    final code = _pairUserCode;
    if (_pairingStatus != CloudPairingStatus.waitingForClaim || code == null) {
      return _pairError ?? 'pairing';
    }
    final err = await claim(code);
    if (err != null) {
      cancelPairing();
      debugPrint('CloudSync: own claim refused ($err)');
      return err;
    }
    await _pollPairStatus();
    return null;
  }

  Future<void> _pollPairStatus() async {
    if (_pairPollInFlight) return;
    final code = _pairDeviceCode;
    if (code == null) return;
    if (_pairExpiresAt != null &&
        DateTime.now().isAfter(_pairExpiresAt!)) {
      _finishPairing(CloudPairingStatus.expired);
      debugPrint('CloudSync: pairing window expired');
      return;
    }
    _pairPollInFlight = true;
    try {
      final resp = await _http
          .post(
            Uri.parse('$_baseUrl/v2/pair/status'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'device_code': code}),
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        final j = jsonDecode(resp.body) as Map<String, dynamic>;
        final st = j['status'];
        if (st == 'paired') {
          // v0.1.30+129 (§1.2): 'new' | 'reattached' — whether the server
          // minted a fresh device row or reused an existing one (matched
          // hw_fingerprint, or scenario (a) attach by token).
          final am = j['attach_mode'];
          _lastAttachMode = am is String ? am : null;
          final minted = j['client_token'];
          if (minted is String && minted.isNotEmpty) {
            // Scenario (b): the token arrives EXACTLY ONCE — persist
            // to secure storage FIRST, before any state that could
            // throw; a second poll will not repeat it.
            // Идущая попытка со старым токеном устарела, следующая — уже
            // по новому.
            _restoreGen++;
            _restoreToken = minted;
            await _secureStorage.write(key: _kTokenKey, value: minted);
            _announceClientToken('pairing');
            // v0.2.22+221 (§1.2): сеанс аккаунта едет рядом с первым
            // токеном и больше не повторится — отдать его сразу, до
            // любого состояния, которое могло бы бросить.
            final acct = j['account_session'];
            if (acct is Map<String, dynamic>) {
              final cb = onAccountSession;
              debugPrint('CloudSync: pairing carried account_session — '
                  '${cb == null ? 'DROPPED, no account listener wired' : 'handed to the account layer'}');
              if (cb != null) unawaited(cb(acct));
            } else {
              debugPrint('CloudSync: pairing without account_session');
            }
            _pairMintedFresh = true;
            await _markRestorePending(minted);
            _finishPairing(CloudPairingStatus.paired);
            debugPrint('CloudSync: pairing complete — fresh token '
                'minted and persisted, auto-starting restore '
                '(attach_mode=${_lastAttachMode ?? '?'})');
            unawaited(startRestore(oldClientToken: minted));
            // v0.1.42+141: immediate "linked to a***@… · status" on the
            // pairing screen. Override because _clientToken is swapped
            // by the restore above, possibly later than this call.
            unawaited(fetchDeviceMe(tokenOverride: minted));
          } else {
            await _markRestorePending(_clientToken!);
            _finishPairing(CloudPairingStatus.paired);
            debugPrint('CloudSync: pairing complete — device attached '
                'to account (token unchanged, '
                'attach_mode=${_lastAttachMode ?? '?'}), '
                'auto-starting restore');
            // v0.1.37+136 (F2): scenario (a) attach-by-token — the token
            // did not change, so restore runs with our OWN token:
            // probeRestoreToken (GET /v1/data/trips?limit=1, not gated)
            // passes with it, the identity swap degenerates to a no-op,
            // and the +126 barrier applies as usual. Pairing is a rare
            // event — a full since=0 pull is acceptable and useful here
            // (re-seeds the pull cursor and the trip map).
            unawaited(startRestore(oldClientToken: _clientToken!));
            // v0.1.42+141: scenario (a) — token unchanged, whoami with
            // the current one shows the just-attached account.
            unawaited(fetchDeviceMe());
          }
        } else if (st == 'expired') {
          _finishPairing(CloudPairingStatus.expired);
          debugPrint('CloudSync: pairing expired (server)');
        } else {
          // pending — honor a server-updated interval if it changed.
          final iv = j['interval'];
          if (iv is int && iv > 0 && iv != _pairIntervalSec) {
            _pairIntervalSec = iv;
            _pairPollTimer?.cancel();
            _pairPollTimer = Timer.periodic(
                Duration(seconds: _pairIntervalSec),
                (_) => _pollPairStatus());
          }
        }
      } else if (resp.statusCode == 404) {
        _pairError = 'pairing_invalid';
        _finishPairing(CloudPairingStatus.error);
        debugPrint('CloudSync: pair/status 404 pairing_invalid');
      }
      // other statuses: transient — keep polling until expiry.
    } catch (e) {
      // Network blip mid-poll: keep polling until the window expires.
      debugPrint('CloudSync: pair/status poll error (will retry): $e');
    } finally {
      _pairPollInFlight = false;
    }
  }

  void _finishPairing(CloudPairingStatus terminal) {
    _pairPollTimer?.cancel();
    _pairPollTimer = null;
    _pairDeviceCode = null; // secret dies with the flow
    _pairingStatus = terminal;
    notifyListeners();
  }

  void cancelPairing() {
    _pairPollTimer?.cancel();
    _pairPollTimer = null;
    _pairDeviceCode = null;
    _pairUserCode = null;
    _pairExpiresAt = null;
    _pairMintedFresh = false;
    _pairError = null;
    _pairingStatus = CloudPairingStatus.idle;
    notifyListeners();
  }

  // ─── timers ──────────────────────────────────────────────────────

  /// Start (or restart) the periodic sync + heartbeat. Called whenever
  /// enabled-flag or registration changes. Cheap and safe to call.
  void _restartTimers() {
    _periodicTimer?.cancel();
    _heartbeatTimer?.cancel();
    // v0.1.98+197: опрос состояния устройства без регистрации
    // бессмыслен, а переживи он отключение — стучался бы мёртвым
    // токеном вечно. Поэтому гасим здесь, до выхода по «выключено или
    // не зарегистрированы».
    //
    // v0.2.2+201: прежняя редакция обещала, что опрос гаснет ВЕЗДЕ, где
    // гаснут те два. Это было неправдой уже тогда — восстановление из
    // облака гасит те два и не трогает опрос, — а с этого патча стало
    // неправдой намеренно: в отказе по аккаунту опрос обязан работать,
    // он единственный канал, по которому мы узнаём о снятии отказа.
    _deviceMeTimer?.cancel();
    if (!_enabled || !isRegistered) return;

    // Sync every 60s. Catches new trips/snapshots/sweeps/livelogs the
    // ConnectionService wrote in the last minute. If the device was
    // offline, multiple cycles' worth of data will go up at once.
    _periodicTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      syncOnce(reason: 'periodic');
    });

    // Heartbeat every 60s (offset by 30s from sync to spread load).
    _heartbeatTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _sendHeartbeat();
    });

    // v0.1.98+197: состояние устройства раз в 10 минут.
    // v0.2.2+201: ритм выбирает _armDeviceMeTimer — при живом отказе по
    // аккаунту он учащается до раза в минуту, потому что это
    // единственный канал, по которому мы узнаем о снятии отказа.
    // Запрос не проходит через _getJson и не может остановить таймер
    // или попасть в состояние обмена.
    _deviceMePeriod = null;
    _armDeviceMeTimer();

    // Kick off an immediate sync + heartbeat so the user sees activity
    // right after toggling on.
    Future.microtask(() => syncOnce(reason: 'enable'));
    Future.microtask(_sendHeartbeat);
  }

  // ─── public mutators ─────────────────────────────────────────────

  /// Toggle the master switch. When turned off, leaves device
  /// registration and cursors intact; turning back on resumes.
  ///
  /// v0.2.51+250: пока восстановление не закончено, включение продолжает
  /// его, а синхронизация включится сама по его окончании. Исключение —
  /// ошибка, на которой и повторная попытка остановилась там же: тогда
  /// владелец включает отправку с тем, что загружено, и курсоры сначала
  /// встают за эти строки.
  Future<void> setEnabled(bool v) async {
    if (_enabled == v) return;
    if (v && _restorePending) {
      if (isRestoring) return;
      if (_restoreIssue != CloudRestoreIssue.failed ||
          _restoreGiveUpAt != _restoreSince) {
        if (_restoreIssue == CloudRestoreIssue.failed) {
          _restoreGiveUpAt = _restoreSince;
        }
        unawaited(_resumeRestore('toggle'));
        return;
      }
      final p = await SharedPreferences.getInstance();
      await _advancePastRestored(p);
      // Сначала «включено»: смерть процесса между записями оставит отметку
      // незаконченного, а не выключенную без объяснения синхронизацию.
      await p.setBool(_kEnabled, true);
      await _clearRestorePending(p);
      debugPrint('CloudSync: restore left unfinished by the owner, '
          'sync starts with what landed');
    }
    _enabled = v;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kEnabled, v);
    _recomputeStatus();
    _restartTimers();
    notifyListeners();
  }

  /// Override the base URL (for moving to a self-hosted bridge or
  /// switching deployments). Edge case; most users never touch.
  Future<void> setBaseUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty || _baseUrl == trimmed) return;
    _baseUrl = trimmed;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, trimmed);
    notifyListeners();
  }

  /// List available vehicles for the setup flow. Requires the user-
  /// entered setup token. Throws on transport / auth errors so the
  /// dialog can show them.
  Future<List<CloudVehicle>> listVehiclesForSetup(String setupToken) async {
    final resp = await _http.get(
      Uri.parse('$_baseUrl/v1/setup/vehicles'),
      headers: {'Authorization': 'Bearer $setupToken'},
    ).timeout(const Duration(seconds: 15));
    if (resp.statusCode == 401) {
      throw const _BridgeException('Setup token is invalid or expired');
    }
    if (resp.statusCode != 200) {
      throw _BridgeException(
          'List vehicles failed (HTTP ${resp.statusCode}): ${resp.body}');
    }
    final raw = jsonDecode(resp.body) as List<dynamic>;
    return raw
        .map((e) => CloudVehicle.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Complete registration: POST /v1/setup/register-device, store the
  /// returned client_token in Keystore, set cursors to 0 (full first
  /// sync), turn the feature on. Throws on failure — caller shows the
  /// error to the user without committing any state.
  Future<void> registerDevice({
    required String setupToken,
    required String vehicleId,
    required String displayName,
    required String clientVersion,
    String kind = 'phone',
  }) async {
    final resp = await _http
        .post(
      Uri.parse('$_baseUrl/v1/setup/register-device'),
      headers: {
        'Authorization': 'Bearer $setupToken',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'vehicle_id': vehicleId,
        'kind': kind,
        'display_name': displayName,
        'client_kind': 'flutter-bz5-companion',
        'client_version': clientVersion,
      }),
    )
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode == 401) {
      throw const _BridgeException('Setup token is invalid or expired');
    }
    if (resp.statusCode != 201) {
      throw _BridgeException(
          'Register failed (HTTP ${resp.statusCode}): ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final token = data['client_token'] as String;
    final newDeviceId = data['device_id'] as String;
    final vehicle = data['vehicle'] as Map<String, dynamic>;
    final vehicleName = vehicle['display_name'] as String;

    // Persist atomically: secure store first (if it fails, prefs are
    // untouched so we're never in "registered without token").
    _dropRestoreAttempt();
    await _secureStorage.write(key: _kTokenKey, value: token);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDeviceId, newDeviceId);
    await prefs.setString(_kVehicleId, vehicleId);
    await prefs.setString(_kVehicleName, vehicleName);
    // Fresh device: start cursors at 0 so the entire local history
    // goes up on first sync.
    await prefs.setInt(_kCursorTrip, 0);
    await prefs.setInt(_kCursorSnapshot, 0);
    await prefs.setInt(_kCursorSweep, 0);
    await prefs.setInt(_kCursorLiveLog, 0);
    await prefs.setInt(_kCursorCanMonitor, 0);  // v0.1.29+29
    // v0.1.29+20: pushed-trip-id set is identity-scoped; new device =
    // empty set = all closed trips will re-upload.
    await prefs.remove(_kPushedTripIds);
    await prefs.remove(_kPushedSohUuids);
    _pushedSohUuids.clear();
    await _resetEntitySync();
    // v0.1.29+117 (C1): uuid-mapping watermarks are identity-scoped too — a
    // fresh device_id means the server has no rows for this device yet, so
    // the mapping must replay after the data re-uploads (mapping runs at the
    // END of syncOnce, after the pushes, exactly for this ordering).
    for (final e in _uuidMapEntities) {
      await prefs.remove('$_kUuidMapWmPrefix$e');
      _uuidMapWm[e] = 0;
    }
    // v0.1.29+120 (C4): fresh identity → v2 push OFF until the mapping pass
    // completes under the new device_id (first syncOnce: legacy pushes, then
    // mapping; v2 turns on from the second cycle).
    await prefs.remove(_kUuidMapInitialDone);
    _uuidMapInitialDone = false;
    await prefs.setBool(_kEnabled, true);
    await _clearRestorePending(prefs);
    await _clearSnapLate(prefs);

    _clientToken = token;
    _deviceId = newDeviceId;
    _vehicleId = vehicleId;
    _vehicleName = vehicleName;
    _cursorTrip = 0;
    _cursorSnapshot = 0;
    _cursorSweep = 0;
    _cursorLiveLog = 0;
    _cursorCanMonitor = 0;  // v0.1.29+29
    _pushedTripIds.clear();
    _sentTripPrint.clear();
    _enabled = true;
    _lastError = null;
    _samplesRejectedAt = null;

    _recomputeStatus();
    await _recomputeStats();
    _restartTimers();
    _announceClientToken('register');
    notifyListeners();
  }

  /// Forget the device on the client side. The server-side device row
  /// stays (admin can revoke explicitly if desired); but this app
  /// won't talk to it anymore. Cursors are wiped so a future re-
  /// register can start fresh.
  Future<void> disconnect() async {
    _dropRestoreAttempt();
    _periodicTimer?.cancel();
    _heartbeatTimer?.cancel();
    _deviceMeTimer?.cancel();
    try {
      await _secureStorage.delete(key: _kTokenKey);
    } catch (e) {
      debugPrint('CloudSync: secure delete failed: $e');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kDeviceId);
    await prefs.remove(_kVehicleId);
    await prefs.remove(_kVehicleName);
    await prefs.remove(_kVehicleHeadunitPresent);
    await prefs.remove(_kVehicleHeadunitLastSeen);
    await prefs.remove(_kCursorTrip);
    await prefs.remove(_kCursorSnapshot);
    await prefs.remove(_kCursorSweep);
    await prefs.remove(_kCursorLiveLog);
    await prefs.remove(_kCursorCanMonitor);  // v0.1.29+29
    // v0.1.29+20: pushed-trip-id set is identity-scoped.
    await prefs.remove(_kPushedTripIds);
    await prefs.remove(_kPushedSohUuids);
    _pushedSohUuids.clear();
    await _resetEntitySync();
    await prefs.remove(_kLastSuccessAt);
    await prefs.remove(_kLastError);
    await prefs.setBool(_kEnabled, false);
    await _clearRestorePending(prefs);
    await _clearSnapLate(prefs);

    _clientToken = null;
    _deviceId = null;
    _vehicleId = null;
    _vehicleName = null;
    _vehicleHeadunitPresent = null;
    _vehicleHeadunitLastSeen = null;
    _cursorTrip = 0;
    _cursorSnapshot = 0;
    _cursorSweep = 0;
    _cursorLiveLog = 0;
    _cursorCanMonitor = 0;  // v0.1.29+29
    _pushedTripIds.clear();
    _sentTripPrint.clear();
    _enabled = false;
    _lastSuccessAt = null;
    _lastError = null;

    _recomputeStatus();
    _announceClientToken('disconnect');
    notifyListeners();
  }

  /// Reset cursors to 0 — next sync replays the entire local history.
  /// Useful after Drift restore from backup, or to force a known
  /// state. No-op if not registered.
  Future<void> forceFullResync() async {
    if (!isRegistered) return;
    // v0.2.51+250: сброс курсоров посреди восстановления отправил бы
    // историю с наполовину восстановленной базы.
    if (_restorePending) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kCursorTrip, 0);
    await prefs.setInt(_kCursorSnapshot, 0);
    await prefs.setInt(_kCursorSweep, 0);
    await prefs.setInt(_kCursorLiveLog, 0);
    await prefs.setInt(_kCursorCanMonitor, 0);  // v0.1.29+29
    // v0.1.29+20: "force full resync" means re-push everything; the
    // pushed-trip-id set is the main gate on trip push now.
    await prefs.remove(_kPushedTripIds);
    await prefs.remove(_kPushedSohUuids);
    _pushedSohUuids.clear();
    await _resetEntitySync();
    // v0.1.29+126: uuid-map watermarks are deliberately NOT reset here
    // anymore (they were in +117, when "replay everything" was assumed
    // idempotent — mapping replay answered `already_set`). That
    // assumption broke the moment a restore shifted local ids: on a
    // post-restore DB a mapping replay pairs server client_ids with
    // uuids of DIFFERENT rows — the exact mis-stamp/conflict storm
    // from the 2026-07-04/05 field data. Mapping exists to attach
    // uuids to LEGACY rows only; rows above the watermark are already
    // uuid-known to the server via push v2, and replaying data pushes
    // (the cursors reset above) is uuid-dedup-safe without it.
    _cursorTrip = 0;
    _cursorSnapshot = 0;
    _cursorSweep = 0;
    _cursorLiveLog = 0;
    _cursorCanMonitor = 0;  // v0.1.29+29
    _pushedTripIds.clear();
    _sentTripPrint.clear();
    notifyListeners();
    await syncOnce(reason: 'force-resync');
  }

  // ─── sync core ───────────────────────────────────────────────────

  /// Perform one sync cycle. Returns immediately if already running.
  /// Catches all exceptions internally and writes _lastError; never
  /// throws to the caller.
  Future<void> syncOnce({String reason = 'manual'}) async {
    if (!_initialized) return;
    if (!_enabled || !isRegistered) return;
    if (_syncInProgress) return;
    // v0.1.29+126: hard barrier — no sync while a restore is anywhere
    // between identity swap and cursor/watermark advancement. Field
    // evidence (phone, 2026-07-05 18:21): a syncOnce interleaved with
    // the restore tail pushed 254 legacy duplicates (stale cursors,
    // gate still off) and full-scanned the uuid mapping before the
    // +123 watermark advance landed → 873+437 conflicts. The restore's
    // own finally kicks a syncOnce after the barrier drops, so nothing
    // is lost — only deferred a few seconds.
    if (_restoreInProgress) {
      debugPrint('CloudSync: syncOnce($reason) skipped — restore barrier');
      return;
    }
    _syncInProgress = true;
    // v0.2.2+201: через _setStatus. Раньше здесь стояла прямая запись,
    // и полоса на экране гасла в момент НАЧАЛА цикла — ещё до того, как
    // приложение вообще что-нибудь послало. Свайп владельца гасил её
    // мгновенно, без всякого ответа сервера.
    _setStatus(CloudSyncStatus.syncing);
    notifyListeners();
    try {
      // v0.1.47+146 (Phase-5 companion): pipeline resilience. Before this
      // patch every push ran bare in ONE try — a permanent 4xx
      // (_BridgeException) on the FIRST entity aborted the whole tail:
      // snapshots, sweeps, livelogs, uuid-mapping AND pull, every 5-min
      // tick, forever (the exact control-flow that made a server-side
      // hard-4xx on NULL-uuid a sync brick — see the Phase 5 exchange with
      // Друг 2, 17.07). The guard catches ONLY _BridgeException (permanent
      // client error, not retryable by definition) per entity: diag line,
      // first error kept for _lastError, cycle continues. Auth, transient,
      // retryable, account-gate and network exceptions keep their +9/+133
      // whole-cycle semantics — they still abort via the outer catches,
      // because a dead token or a gated account makes the tail pointless.
      // Retry semantics are unchanged: a guarded entity's cursors/sets do
      // not advance (its own code already guarantees that), so the next
      // tick re-attempts it naturally.
      final guarded = <String>[];
      var limited = false; // v0.2.53+252
      Future<void> guardEntity(
          String name, Future<void> Function() fn) async {
        final diag = _diagEntities.contains(name);
        if (_limitFor(diag: diag) != null) {
          limited = true;
          return;
        }
        try {
          await fn();
        } on _AccountLimitException catch (e) {
          limited = true;
          _limits[diag] = (limit: e.limit, since: Stopwatch()..start());
          debugPrint('CloudSync: account limit ${e.limit.name} on $name, '
              'paused for ${e.limit.wait.inMinutes} min');
        } on _BridgeException catch (e) {
          guarded.add('$name: ${e.message}');
          debugPrint('CloudSync: $name push failed permanently '
              '(${e.message}) — continuing cycle');
        }
      }

      await guardEntity('trips', _syncTrips);
      // v0.1.41+140: trip_series — generate for newly-closed trips (and
      // the throttled historical backfill), then push. AFTER _syncTrips
      // so the owning trip is server-side before its series in the
      // typical flow; the race remainder is covered server-side (orphan
      // rows are stored, not rejected — SPEC §3).
      // (+146: generation is local Drift work, no HTTP — stays unguarded.)
      await _generateTripSeries();
      await guardEntity('trip_series', _syncTripSeries);
      // v0.1.59+158: atlas entities (снимки полос + reveal-очередь).
      // Rows are BORN with client_uuid (no legacy generation), so the
      // uuid-mapping pass below never sees them — push v2 + pull only
      // (Друг 2, 23.07: no _ENTITY_MAP server-side either).
      await guardEntity('atlas_snapshots', _syncAtlasSnapshots);
      await guardEntity('atlas_reveals', _syncAtlasReveals);
      // v0.2.33+232: замеры ёмкости батареи (журнал soh_history).
      await guardEntity('soh_history', _syncSohHistory);
      await guardEntity('snapshots', _syncSnapshots);
      await guardEntity('sweeps', _syncSweeps);
      await guardEntity('livelogs', _syncLiveLogs);
      // v0.1.29+29: CAN passive monitor sessions (+ child frames).
      // Ordered last so a heavy sweep / livelog push doesn't starve
      // the bus monitor data, and so the bridge sees them after the
      // related livelog (rarely co-located on the same drive, but
      // we keep the convention).
      await guardEntity('canmonitors', _syncCanMonitors);
      // v0.2.53+252: приём — мимо лимита, чтение он не ограничивает.
      if (platformKnownCheck?.call() ?? true) {
        final hu = _onHeadUnit;
        try {
          await charges.pull(headUnit: hu);
        } on _BridgeException catch (e) {
          guarded.add('charges pull: ${e.message}');
        }
        await guardEntity('charges', () => charges.push(headUnit: hu));
        try {
          await batteryDays.pull();
        } on _BridgeException catch (e) {
          guarded.add('battery_days pull: ${e.message}');
        }
        // Считает дни только голова: второй источник заменял бы её строки.
        if (hu) await guardEntity('battery_days', batteryDays.push);
        await tariff.sync(
            headUnit: hu,
            phoneAlone: !hu && _vehicleHeadunitPresent == false);
      }
      // v0.1.29+117 (C1): uuid-mapping delta push, deliberately LAST — after
      // the ingest pushes above, so freshly-uploaded rows exist server-side
      // by the time their mapping arrives and land in `matched` rather than
      // `unmatched`. (On a brand-new device identity a mapping-first order
      // would map into the void, advance the watermarks, and leave every row
      // uuid-less on the server until C4.) Deviation from the plan doc §1.4
      // ("before _syncTrips") — server contract is unaffected.
      // (+146: deliberately NOT guarded — mapping/pull failures were never
      // maskable by an earlier entity, and their own error paths are the
      // outer catches' business, same as before.)
      await _syncUuidMapping();
      // v0.1.37+136 (F3): incremental sync-down — LAST, after every push
      // step, so a just-closed local trip is already server-side (and thus
      // a uuid-hit skip) by the time the pull echoes it back. Pull errors
      // never taint the push status (own _lastPullError; see the method).
      await _syncPull();
      if (guarded.isEmpty && limited) {
        // Не ошибка и не полный успех: причину экран берёт из accountLimit.
        _lastError = null;
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_kLastError);
      } else if (guarded.isEmpty) {
        _lastSuccessAt = DateTime.now();
        _lastError = null;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(
            _kLastSuccessAt, _lastSuccessAt!.millisecondsSinceEpoch);
        await prefs.remove(_kLastError);
      } else {
        // Mirror the outer-catch semantics (status=error, no
        // _recomputeStatus overwrite, error persisted) — a partially
        // blocked cycle is NOT a success even though the tail ran.
        // _lastSuccessAt deliberately not advanced: "last success" means
        // a fully clean cycle, and the Diagnostics screen reads both.
        _lastError = 'Push blocked (permanent): ${guarded.first}'
            '${guarded.length > 1 ? ' (+${guarded.length - 1} more)' : ''}';
        _setStatus(CloudSyncStatus.error);
        await _persistError(_lastError!);
      }
      await _recomputeStats();
      if (guarded.isEmpty) {
        _recomputeStatus();
      }
    } on _AuthException {
      // v0.1.29+9: permanent auth failure (3+ consecutive 401s OR
      // explicit 409 already_revoked). Wipe the token from secure
      // storage so the next app start doesn't keep retrying with a
      // dead credential, and stop the timers.
      //
      // v0.1.29+124 (C6): graceful wording. A sustained 401 means the
      // token was revoked or rotated (CLIENT_API §1.3/§6.5) — LOCAL
      // DATA IS INTACT and stays intact; only cloud access is lost.
      // Recovery paths that exist today: Restore with the previous
      // client token, or a fresh Setup. (Pairing via account — C3 —
      // will become the primary path.) startRestore() restarts the
      // timers, so the state is fully recoverable from the UI.
      _lastError = 'Cloud access revoked (3×401) — local data intact. '
          'Recover via Pairing (Account), Restore (previous token) or Setup.';
      _status = CloudSyncStatus.authFailed;
      await _persistError(_lastError!);
      await _wipeTokenAndCursors();
      _periodicTimer?.cancel();
      _heartbeatTimer?.cancel();
      _deviceMeTimer?.cancel();
    } on _TransientAuthException catch (e) {
      // v0.1.29+9: one or two 401s in a row — non-fatal. Surface a
      // soft error to UI but keep the token and let the next periodic
      // tick try again. The counter persists across syncOnce calls
      // (it's a field on this), so the third in-a-row across multiple
      // ticks will still flip to _AuthException.
      _lastError = e.toString();
      _setStatus(CloudSyncStatus.error);
      await _persistError(_lastError!);
    } on _RetryableException catch (e) {
      // v0.1.29+9: 5xx/429/408 that survived the internal retry
      // budget. Don't touch the token; the next periodic tick will
      // try again with a fresh request.
      _lastError = e.toString();
      _setStatus(CloudSyncStatus.error);
      await _persistError(_lastError!);
    } on _AccountGateException catch (e) {
      await _applyAccountGate(e);
    } on _BridgeException catch (e) {
      _lastError = e.message;
      _setStatus(CloudSyncStatus.error);
      await _persistError(e.message);
    } on SocketException catch (e) {
      _lastError = 'Network: ${e.message}';
      _setStatus(CloudSyncStatus.error);
      await _persistError(_lastError!);
    } on TimeoutException {
      _lastError = 'Timeout waiting for bridge';
      _setStatus(CloudSyncStatus.error);
      await _persistError(_lastError!);
    } catch (e, st) {
      debugPrint('CloudSync: unexpected error: $e\n$st');
      _lastError = 'Unexpected: $e';
      _setStatus(CloudSyncStatus.error);
      await _persistError(_lastError!);
    } finally {
      _syncInProgress = false;
      notifyListeners();
    }
  }

  /// v0.1.29+9: clear the credential and device-side cached identity
  /// when the server tells us we're done (3× 401 or explicit revoke).
  /// Keeps cursors so that if the user re-registers and the owner
  /// re-issues a token for the same device_id (rare but possible),
  /// we won't re-upload everything from scratch. If they re-register
  /// fresh (new device_id), the cursors are irrelevant because the
  /// server dedupes on (device_id, client_id).
  Future<void> _wipeTokenAndCursors() async {
    try {
      await _secureStorage.delete(key: _kTokenKey);
    } catch (e) {
      debugPrint('CloudSync: secure storage delete failed: $e');
    }
    _clientToken = null;
    _announceClientToken('wiped');
    // Leave _deviceId / _vehicleId in SharedPreferences for the UI
    // to display "Last registered as XYZ" if helpful. They're not
    // credentials.
  }

  /// v0.2.23+222: поездки, получившие разделение энергии, уходят ещё раз.
  /// Сервер обновит строку по client_uuid (Друг 2, §3). Зовёт
  /// EnergySplitService (main.dart); с +229 — и HalTelemetryService после
  /// починки стартового SOC.
  ///
  /// v0.2.26+225: id идут в список «отправить ещё раз», множество
  /// отправленных не трогается (см. _kRepushTripIds). Вызов до init
  /// допустим: сохранённый список сначала подмешивается, иначе запись
  /// ниже затёрла бы его.
  Future<void> requeueTrips(List<int> ids) async {
    if (ids.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    if (!_initialized) {
      _repushTripIds.addAll(_readIntList(prefs, _kRepushTripIds));
    }
    _repushTripIds.addAll(ids);
    await _saveRepushTripIds(prefs);
    // v0.2.30+229: зовут разделение энергии и починка стартового SOC.
    debugPrint('CloudSync: ${ids.length} trip(s) re-queued '
        '(re-send list ${_repushTripIds.length})');
    if (!_initialized) return;
    await _recomputeStats();
    notifyListeners();
  }

  /// v0.2.26+225: закрытая поездка ждёт отправки — ещё не отправлена или
  /// стоит в списке повторной отправки [repush]. Одно правило для
  /// _syncTrips и счётчика в настройках.
  bool _tripNeedsPush(Trip t, Set<int> repush) =>
      t.endedAt != null &&
      (!_pushedTripIds.contains(t.id) || repush.contains(t.id));

  /// v0.2.51+250: до начального прохода uuid-mapping строка уходит без
  /// uuid, и проставить его должен этот проход. Поездку ниже водяного
  /// знака он не возьмёт (восстановление ставит знак за последней
  /// строкой) — она ждёт его конца, один цикл, и уходит уже с uuid.
  bool _tripAwaitsUuid(Trip t) =>
      !_uuidMapInitialDone && t.id <= (_uuidMapWm['trips'] ?? 0);

  /// v0.2.46+245: отпечаток строки поездки, как она уходит на сервер.
  int _tripPrint(Map<String, dynamic> json) => jsonEncode(json).hashCode;

  /// v0.2.46+245: облако не держит того, что отправлено (пришла строка
  /// без разделения), — поездки в список повторной отправки, отпечатки
  /// снимаются, чтобы правило «строка не менялась» их не отменило.
  void _queueCloudBehind(Iterable<int> ids) {
    for (final id in ids) {
      _repushTripIds.add(id);
      _sentTripPrint.remove(id);
    }
  }

  /// v0.2.44+243: часы открытых поездок. Новая открытая — часы «увидена»
  /// пошли; поездки, которых среди открытых больше нет, из обеих карт
  /// снимаются (закрытая, удалённая).
  void _trackOpenTrips(List<Trip> all) {
    final open = {
      for (final t in all)
        if (t.endedAt == null) t.id,
    };
    _openSeen.removeWhere((id, _) => !open.contains(id));
    _openSentAt.removeWhere((id, _) => !open.contains(id));
    final known = {for (final t in all) t.id};
    _openEverSent.removeWhere((id) => !known.contains(id));
    for (final id in open) {
      _openSeen.putIfAbsent(id, () => Stopwatch()..start());
    }
  }

  /// v0.2.44+243: открытой поездке пора в облако — увидена открытой не
  /// меньше трёх минут назад и не отправлялась пять минут. Без client_uuid
  /// не уходит: сервер сливает строку только по нему (правила Друга 2,
  /// 29.11).
  bool _openTripDue(Trip t) {
    if (t.endedAt != null) return false;
    if (!_uuidMapInitialDone || t.clientUuid == null) return false;
    final seen = _openSeen[t.id];
    if (seen == null || seen.elapsedMilliseconds < _kOpenTripFirstMs) {
      return false;
    }
    final sent = _openSentAt[t.id];
    return sent == null || sent.elapsedMilliseconds >= _kOpenTripEveryMs;
  }

  /// v0.2.44+243: после удачного POST — часы отправки открытых и строки
  /// app_log; закрытая поездка, уходившая открытой, получает свою строку.
  ///
  /// v0.2.47+246: каждая отправка закрытых тоже видна в app_log — одна
  /// строка на пакет со всеми номерами (`closed trip N sent` для одной,
  /// `closed trips N,M,… sent` для нескольких). Одна строка на пакет, а не
  /// на поездку: после сброса множества отправленных уходят все закрытые
  /// пакетами по 50, и построчный вывод вытеснил бы из кольца app_log всё
  /// остальное.
  void _noteOpenTripsSent(List<Trip> open, Iterable<Trip> closed) {
    final now = DateTime.now();
    for (final t in open) {
      _openSentAt[t.id] = Stopwatch()..start();
      _openEverSent.add(t.id);
      debugPrint('CloudSync: open trip ${t.id} sent '
          '(age ${now.difference(t.startedAt).inSeconds}s, '
          'seen ${(_openSeen[t.id]?.elapsedMilliseconds ?? 0) ~/ 1000}s)');
    }
    final closedIds = [for (final t in closed) t.id];
    if (closedIds.length == 1) {
      debugPrint('CloudSync: closed trip ${closedIds.first} sent');
    } else if (closedIds.length > 1) {
      debugPrint('CloudSync: closed trips ${closedIds.join(',')} sent');
    }
    for (final t in closed) {
      if (!_openEverSent.remove(t.id)) continue;
      debugPrint('CloudSync: closed trip ${t.id} sent (was sent open)');
    }
  }

  /// v0.2.27+226: у локальной поездки есть разделение энергии, а облачная
  /// строка пришла без него — облако отстаёт, поездку надо отправить ещё
  /// раз. Одно правило для Restore и для приёма из облака.
  static bool _splitMissingInCloud(Trip local, Map<String, dynamic> data) =>
      local.energySplitModel != null && data['energy_split_model'] == null;

  static List<int> _readIntList(SharedPreferences prefs, String key) {
    final raw = prefs.getString(key);
    if (raw == null) return const <int>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.whereType<int>().toList();
    } on FormatException {
      debugPrint('CloudSync: corrupted $key json, ignoring');
    }
    return const <int>[];
  }

  Future<void> _saveRepushTripIds(SharedPreferences prefs) => prefs.setString(
      _kRepushTripIds, jsonEncode(_repushTripIds.toList()..sort()));

  Future<void> _syncTrips() async {
    // v0.1.29+20: changed semantics from id-cursor to finalize-gated
    // pushed-set. A Drift trip row is mutable (endTrip rewrites it on
    // close), so the previous "push exactly once at id > _cursorTrip"
    // strategy missed all finalize aggregates — server kept the open
    // start-only snapshot forever.
    //
    // New rule: push a trip only when (endedAt != null) AND (id not in
    // _pushedTripIds). After a successful batch POST, add the batched
    // ids to the set and persist. Server-side UPSERT (§P5.2) absorbs
    // any accidental re-push, so this is robust against partial
    // failures: a crash between POST and persist replays the batch,
    // and the server merges with no duplicate-row risk.
    //
    // _cursorTrip is still maintained as max(id seen) for the
    // pending-count stat in Settings; it no longer gates push.
    //
    // v0.2.26+225: плюс список «отправить ещё раз». Снимок списка берётся
    // ДО чтения поездок: id в снимке значит, что его изменение уже в базе
    // и попадёт в прочитанную строку. После POST из списка снимаются
    // только id из снимка; поставленный во время POST остаётся и уйдёт
    // следующим проходом с новыми полями.
    while (true) {
      final repushAtRead = Set<int>.of(_repushTripIds);
      final all = await _db.getAllTrips();
      // Поездка из снимка, которой нет в прочитанных, удалена — её id
      // остался бы в списке навсегда (не уйдёт, значит не снимется).
      final gone =
          repushAtRead.difference(all.map((t) => t.id).toSet());
      if (gone.isNotEmpty) {
        _repushTripIds.removeAll(gone);
        repushAtRead.removeAll(gone);
        await _saveRepushTripIds(await SharedPreferences.getInstance());
        debugPrint('CloudSync: ${gone.length} deleted trip(s) dropped '
            'from the re-send list');
      }
      // v0.2.46+245: строка не менялась с отправки этим процессом —
      // повторная отправка не нужна ([_sentTripPrint]).
      final unchanged = <int>[];
      for (final t in all) {
        if (t.endedAt == null || !repushAtRead.contains(t.id)) continue;
        if (!_pushedTripIds.contains(t.id)) continue;
        final p = _sentTripPrint[t.id];
        if (p != null && p == _tripPrint(_tripToJson(t))) unchanged.add(t.id);
      }
      if (unchanged.isNotEmpty) {
        _repushTripIds.removeAll(unchanged);
        repushAtRead.removeAll(unchanged);
        await _saveRepushTripIds(await SharedPreferences.getInstance());
        debugPrint('CloudSync: ${unchanged.length} trip(s) dropped from the '
            're-send list, unchanged since sent (${unchanged.join(',')})');
      }
      // v0.2.44+243: открытые поездки — по своему расписанию.
      _trackOpenTrips(all);
      final pending = all
          .where((t) => _tripNeedsPush(t, repushAtRead) || _openTripDue(t))
          .where((t) => !_tripAwaitsUuid(t))
          .toList()
        ..sort((a, b) => a.id.compareTo(b.id));
      if (pending.isEmpty) break;
      const batchSize = 50;
      final batch = pending.take(batchSize).toList();
      final items = batch.map(_tripToJson).toList();
      final body = {
        'items': items,
      };
      await _postIngest('/v1/data/ingest/trips', body);
      // v0.2.46+245: отпечатки отправленных закрытых строк.
      for (var k = 0; k < batch.length; k++) {
        if (batch[k].endedAt == null) continue;
        _sentTripPrint.remove(batch[k].id);
        _sentTripPrint[batch[k].id] = _tripPrint(items[k]);
      }
      while (_sentTripPrint.length > _kSentPrintMax) {
        _sentTripPrint.remove(_sentTripPrint.keys.first);
      }
      // Mark pushed only after POST succeeds. _postIngest throws on
      // any non-2xx (and the server-side UPSERT, once deployed,
      // guarantees a duplicate replay is a safe no-op).
      // v0.2.44+243: открытая поездка отправленной не становится — её
      // закрытие уйдёт отдельно; запоминается только время отправки.
      final sentOpen = batch.where((t) => t.endedAt == null).toList();
      _noteOpenTripsSent(sentOpen, batch.where((t) => t.endedAt != null));
      final sent = {
        for (final t in batch)
          if (t.endedAt != null) t.id,
      };
      _pushedTripIds.addAll(sent);
      final resent = sent.intersection(repushAtRead);
      _repushTripIds.removeAll(resent);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPushedTripIds,
          jsonEncode(_pushedTripIds.toList()));
      if (resent.isNotEmpty) {
        await _saveRepushTripIds(prefs);
        debugPrint('CloudSync: ${resent.length} trip(s) re-sent '
            '(re-send list ${_repushTripIds.length})');
      }
      // Keep _cursorTrip in sync with max trip id for the pending-
      // count stat. Use max(local trip id seen), not just batch.last —
      // open trips are tracked too because they still represent
      // "pending" work, just gated by their own finalize.
      final maxAllId =
          all.isEmpty ? 0 : all.map((t) => t.id).reduce((a, b) => a > b ? a : b);
      if (maxAllId > _cursorTrip) {
        _cursorTrip = maxAllId;
        await prefs.setInt(_kCursorTrip, _cursorTrip);
      }
      if (pending.length <= batchSize) break;
    }
  }

  // ── v0.1.41+140: trip_series (SPEC trip_series, server migration 0012) ──

  /// Series vocabulary → local sources. MUST mirror the _ChartCard source
  /// ladder in trip_detail.dart/history_wide.dart (same tx/did/hal names)
  /// so a stored series is bit-compatible with what the chart would have
  /// loaded live. Order inside halNames = preference order.
  static const List<({String series, String? ecuTx, String? did, List<String> halNames})>
      _kTripSeriesSources = [
    (series: 'soc', ecuTx: '790', did: '1FFD',
        halNames: ['soc_precise', 'soc_display']),
    (series: 'battery_temp_c', ecuTx: '790', did: '002F',
        halNames: ['probe_highest_temp', 'battery_temp_bigdata']),
    (series: 'pack_voltage_v', ecuTx: '740', did: '0022',
        halNames: ['pack_voltage']),
    // v0.2.35+234: battery_power_kw (recon p158), motor_power — до +234.
    (series: 'power_kw', ecuTx: null, did: null,
        halNames: ['battery_power_kw', 'motor_power']),
  ];

  static const int _kTripSeriesMaxPoints = 240;
  static const String _kTripSeriesAlgo = 'lttb240';
  static const int _kTripSeriesGenPerTick = 3;
  static const String _kTsGenWatermark = 'cloud_tsgen_watermark';

  /// LTTB (Largest-Triangle-Three-Buckets) downsampler. Deterministic;
  /// n ≤ threshold → passthrough copy. Points are (epochSeconds, value),
  /// strictly ascending ts. Endpoints are always preserved.
  static List<(int, double)> lttbDownsample(
      List<(int, double)> data, int threshold) {
    final n = data.length;
    if (threshold >= n || threshold < 3) return List.of(data);
    final sampled = <(int, double)>[data.first];
    final bucketSize = (n - 2) / (threshold - 2);
    var a = 0; // index of the last selected point
    for (var i = 0; i < threshold - 2; i++) {
      // Average of the NEXT bucket (the "C" vertex).
      var rs = (1 + (i + 1) * bucketSize).floor();
      var re = (1 + (i + 2) * bucketSize).floor().clamp(0, n);
      if (rs >= n) rs = n - 1;
      double avgX = 0, avgY = 0;
      final rl = (re - rs) > 0 ? (re - rs) : 1;
      for (var j = rs; j < rs + rl && j < n; j++) {
        avgX += data[j].$1;
        avgY += data[j].$2;
      }
      avgX /= rl;
      avgY /= rl;
      // Current bucket: pick the point maximizing triangle area A-P-C.
      final cs = (1 + i * bucketSize).floor();
      final ce = (1 + (i + 1) * bucketSize).floor().clamp(0, n);
      final ax = data[a].$1.toDouble(), ay = data[a].$2;
      var maxArea = -1.0;
      var maxIdx = cs;
      for (var j = cs; j < ce; j++) {
        final area = ((ax - avgX) * (data[j].$2 - ay) -
                (ax - data[j].$1) * (avgY - ay))
            .abs();
        if (area > maxArea) {
          maxArea = area;
          maxIdx = j;
        }
      }
      sampled.add(data[maxIdx]);
      a = maxIdx;
    }
    sampled.add(data.last);
    return sampled;
  }

  /// Generate series for closed trips past the watermark, ≤N per tick
  /// (doubles as the throttled historical backfill). The watermark stops
  /// at the first OPEN trip and never jumps over it. A closed trip
  /// without client_uuid (pre-C1 relic) or without any source data
  /// advances the watermark silently — nothing to protect.
  Future<void> _generateTripSeries() async {
    final prefs = await SharedPreferences.getInstance();
    var wm = prefs.getInt(_kTsGenWatermark) ?? 0;
    final trips = await _db.getTripsAfter(wm, _kTripSeriesGenPerTick);
    if (trips.isEmpty) return;
    var advanced = false;
    for (final trip in trips) {
      if (trip.endedAt == null) break; // open trip — stop, don't skip
      final uuid = trip.clientUuid;
      if (uuid != null) {
        final existing = await _db.getTripSeriesByTripUuid(uuid);
        if (existing.isEmpty) {
          await _generateSeriesForTrip(trip, uuid);
        } else if (existing.any((r) => r.tripId == null)) {
          // Pulled before this trip existed locally — heal the link.
          await _db.relinkOrphanTripSeries();
        }
      }
      wm = trip.id;
      advanced = true;
    }
    if (advanced) await prefs.setInt(_kTsGenWatermark, wm);
  }

  Future<void> _generateSeriesForTrip(Trip trip, String tripUuid) async {
    var made = 0;
    for (final src in _kTripSeriesSources) {
      // Same ladder as _ChartCard._loadPoints: OBD2 first, HAL names in
      // preference order. Raw numericValue — render-time transforms in
      // the chart stay where they are.
      List<(int, double)> raw = [];
      if (src.ecuTx != null && src.did != null) {
        final obd = await _db.getSamplesForTrip(trip.id,
            ecuTx: src.ecuTx!, did: src.did!);
        raw = [
          for (final s in obd)
            if (s.numericValue != null)
              (s.timestamp.millisecondsSinceEpoch ~/ 1000, s.numericValue!)
        ];
      }
      if (raw.isEmpty) {
        for (final n in src.halNames) {
          final hal = await _db.getHalSamplesForTripByName(trip.id, n);
          raw = [
            for (final s in hal)
              if (s.numericValue != null)
                (s.timestamp.millisecondsSinceEpoch ~/ 1000, s.numericValue!)
          ];
          if (raw.isNotEmpty) break;
        }
      }
      if (raw.length < 2) continue; // SPEC §2.2: <2 points → not stored
      raw.sort((a, b) => a.$1.compareTo(b.$1));
      // Collapse ts duplicates (keep last) — the server requires strict
      // ascent; throttled logs can land two frames in one second.
      final dedup = <(int, double)>[];
      for (final p in raw) {
        if (dedup.isNotEmpty && dedup.last.$1 == p.$1) {
          dedup[dedup.length - 1] = p;
        } else {
          dedup.add(p);
        }
      }
      if (dedup.length < 2) continue;
      final pts = lttbDownsample(dedup, _kTripSeriesMaxPoints);
      final now = DateTime.now();
      await _db.upsertTripSeries(TripSeriesCompanion(
        clientUuid: Value(uuidV7()),
        tripClientUuid: Value(tripUuid),
        tripId: Value(trip.id),
        series: Value(src.series),
        algo: Value(_kTripSeriesAlgo),
        pointCount: Value(pts.length),
        tsMin: Value(
            DateTime.fromMillisecondsSinceEpoch(pts.first.$1 * 1000)),
        tsMax: Value(DateTime.fromMillisecondsSinceEpoch(pts.last.$1 * 1000)),
        pointsJson: Value(jsonEncode([
          for (final p in pts) [p.$1, double.parse(p.$2.toStringAsFixed(2))]
        ])),
        syncedAt: const Value(null),
        updatedAt: Value(now),
      ));
      made++;
    }
    // v0.1.49+148: quiet when nothing was generated. Restored trips have
    // no raw samples/hal_samples (raw data dies with the wipe), so the
    // one-time throttled sweep after a restore printed "(0 series)" ×3 a
    // minute for ~32 minutes (19.07 log). The sweep is finite either way —
    // the watermark advances per trip regardless of `made` — this only
    // removes the noise. Trips that DO yield series still log.
    if (made > 0) {
      debugPrint('CloudSync: trip_series generated — trip #${trip.id} '
          '($made series)');
    }
  }

  /// Push unsynced series. 404 (server without migration 0012) is a
  /// silent no-op via tolerateNotDeployed — retried next tick forever,
  /// the SPEC §7 decoupling.
  Future<void> _syncTripSeries() async {
    final pending = await _db.getUnsyncedTripSeries();
    if (pending.isEmpty) return;
    const batchSize = 200; // blobs; server cap is 500
    for (int off = 0; off < pending.length; off += batchSize) {
      final end = (off + batchSize).clamp(0, pending.length);
      final batch = pending.sublist(off, end);
      try {
        await _postIngest(
          '/v1/data/ingest/tripseries',
          {'items': batch.map(_tripSeriesToJson).toList()},
          tolerateNotDeployed: true,
        );
      } on _EndpointNotDeployedException {
        return; // server not there yet — keep rows unsynced, retry later
      }
      await _db.markTripSeriesSynced(
          [for (final r in batch) r.id], DateTime.now());
    }
  }

  Map<String, dynamic> _tripSeriesToJson(TripSeriesRow r) => {
        'client_uuid': r.clientUuid,
        'trip_client_uuid': r.tripClientUuid,
        'series': r.series,
        'algo': r.algo,
        'point_count': r.pointCount,
        'ts_min': r.tsMin.toUtc().toIso8601String(),
        'ts_max': r.tsMax.toUtc().toIso8601String(),
        'points': jsonDecode(r.pointsJson),
      };

  /// Apply one pulled/restored trip_series row. Shared by _syncPull and
  /// the restore loop — linkage is via trip_client_uuid, so no tripIdMap
  /// is needed in either path. Upsert semantics mirror the server:
  /// identity (tripClientUuid, series), points overwritten, arriving row
  /// is by definition server-side → syncedAt set (never re-pushed).
  Future<bool> _applyPulledTripSeries(Map<String, dynamic> data) async {
    final tripUuid = data['trip_client_uuid'];
    final series = data['series'];
    final points = data['points'];
    if (tripUuid is! String || series is! String || points is! List) {
      return false;
    }
    if (points.length < 2) return false;
    final uuid = data['client_uuid'];
    DateTime parseDt(Object? v) =>
        v is String ? DateTime.parse(v).toLocal() : DateTime.now();
    // Local trip link, when the trip already exists (trips pass runs
    // first); otherwise stored as an orphan and re-linked lazily.
    final trip = await _db.getTripByClientUuid(tripUuid);
    final now = DateTime.now();
    await _db.upsertTripSeries(TripSeriesCompanion(
      clientUuid: Value(uuid is String ? uuid : uuidV7()),
      tripClientUuid: Value(tripUuid),
      tripId: Value(trip?.id),
      series: Value(series),
      algo: Value(data['algo'] is String ? data['algo'] as String : 'lttb240'),
      pointCount: Value(points.length),
      tsMin: Value(parseDt(data['ts_min'])),
      tsMax: Value(parseDt(data['ts_max'])),
      pointsJson: Value(jsonEncode(points)),
      syncedAt: Value(now),
      updatedAt: Value(now),
    ));
    return true;
  }

  // ── v0.1.59+158: atlas entities (contract 3a6ca9ed…48faf) ──────────
  //
  // Both mirror trip_series exactly: batches ≤200 to
  // /v1/data/ingest/atlas_*, tolerateNotDeployed, syncedAt watermark;
  // pull/restore via the unified /v2/sync/pull entity cases. Snapshots
  // are immutable append-only; reveals are write-once on revealed_at
  // (server COALESCE merge — a LOCAL reveal in patch 2 nulls syncedAt
  // to re-push the row).

  Future<void> _syncAtlasSnapshots() async {
    final pending = await _db.getUnsyncedAtlasSnapshots();
    if (pending.isEmpty) return;
    const batchSize = 200;
    for (int off = 0; off < pending.length; off += batchSize) {
      final end = (off + batchSize).clamp(0, pending.length);
      final batch = pending.sublist(off, end);
      try {
        await _postIngest(
          '/v1/data/ingest/atlas_snapshots',
          {'items': batch.map(_atlasSnapshotToJson).toList()},
          tolerateNotDeployed: true,
        );
      } on _EndpointNotDeployedException {
        return; // server half not there yet — retry next cycle
      }
      await _db.markAtlasSnapshotsSynced(
          [for (final r in batch) r.id], DateTime.now());
    }
  }

  /// v0.2.33+232 — ОТПРАВКА ЖУРНАЛА ЗАМЕРОВ ЁМКОСТИ. Сервер (Друг 2,
  /// §3.12) отвергает ВСЮ пачку, если хоть одна строка вне диапазонов, и
  /// повтор той же пачки снова получит 400 — поэтому строки проверяются
  /// здесь, по его же правилам, и плохая не уходит никогда (строка в лог
  /// на каждый цикл, пока она есть). Принятые uuid запоминаются.
  static bool sohRowValid(double pct, double delta, String source) =>
      pct >= 50 &&
      pct <= 120 &&
      delta >= 0 &&
      delta <= 100 &&
      (source == 'hal' || source == 'uds');

  Future<void> _syncSohHistory() async {
    final rows = await _db.sohHistoryForSync();
    final todo = <SohHistoryData>[];
    for (final r in rows) {
      final u = r.clientUuid;
      if (u == null || _pushedSohUuids.contains(u)) continue;
      if (!sohRowValid(r.sohAhPct, r.deltaSocCovered, r.source)) {
        debugPrint('CloudSync: soh_history row ${r.id} out of range — '
            'kept local (${r.sohAhPct}% / ${r.deltaSocCovered}% / '
            '${r.source})');
        continue;
      }
      todo.add(r);
    }
    if (todo.isEmpty) return;
    try {
      await _postIngest(
        '/v1/data/ingest/soh_history',
        {
          'items': [
            for (final r in todo)
              {
                'client_uuid': r.clientUuid,
                'computed_at': r.computedAt.toUtc().toIso8601String(),
                'soh_ah_pct': r.sohAhPct,
                'delta_soc_covered': r.deltaSocCovered,
                'source': r.source,
              }
          ]
        },
        tolerateNotDeployed: true,
      );
    } on _EndpointNotDeployedException {
      return;
    }
    _pushedSohUuids.addAll([for (final r in todo) r.clientUuid!]);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kPushedSohUuids, jsonEncode(_pushedSohUuids.toList()));
    debugPrint('CloudSync: soh_history pushed ${todo.length} row(s)');
  }

  /// v0.2.33+232: строка soh_history с сервера (pull и restore). Она уже
  /// на сервере — uuid сразу в множество отправленных.
  Future<bool> _applyPulledSohHistory(Map<String, dynamic> data) async {
    final uuid = data['client_uuid'];
    final at = data['computed_at'];
    final pct = data['soh_ah_pct'];
    final delta = data['delta_soc_covered'];
    final src = data['source'];
    if (uuid is! String ||
        at is! String ||
        pct is! num ||
        delta is! num ||
        src is! String) {
      return false;
    }
    final DateTime t;
    try {
      t = DateTime.parse(at).toLocal();
    } catch (_) {
      return false;
    }
    _pushedSohUuids.add(uuid);
    return _db.applyPulledSohHistory(
      clientUuid: uuid,
      computedAt: t,
      sohAhPct: pct.toDouble(),
      deltaSocCovered: delta.toDouble(),
      source: src,
    );
  }

  /// После прохода строк soh_history: сохранить множество и, если что-то
  /// вставлено, перечитать показ ёмкости.
  Future<void> _afterSohApplied(int inserted) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kPushedSohUuids, jsonEncode(_pushedSohUuids.toList()));
    if (inserted > 0) {
      debugPrint('CloudSync: soh_history applied $inserted row(s)');
      onSohHistoryApplied?.call();
    }
  }

  Future<void> _syncAtlasReveals() async {
    final pending = await _db.getUnsyncedAtlasReveals();
    if (pending.isEmpty) return; // always empty in +158 — generation is №2
    const batchSize = 200;
    for (int off = 0; off < pending.length; off += batchSize) {
      final end = (off + batchSize).clamp(0, pending.length);
      final batch = pending.sublist(off, end);
      try {
        await _postIngest(
          '/v1/data/ingest/atlas_reveals',
          {'items': batch.map(_atlasRevealToJson).toList()},
          tolerateNotDeployed: true,
        );
      } on _EndpointNotDeployedException {
        return;
      }
      await _db.markAtlasRevealsSynced(
          [for (final r in batch) r.id], DateTime.now());
    }
  }

  Map<String, dynamic> _atlasSnapshotToJson(AtlasSnapshotRow r) => {
        'client_uuid': r.clientUuid,
        'session_uid': r.sessionUid,
        'source': r.source,
        'band_kmh': r.bandKmh,
        'temp_window_c': r.tempWindowC,
        'kwh_100': r.kwh100,
        'steady_seconds': r.steadySeconds,
        'pack_temp_avg_c': r.packTempAvgC,
        'started_at': r.startedAt.toUtc().toIso8601String(),
        'frozen_at': r.frozenAt.toUtc().toIso8601String(),
        'app_version': r.appVersion,
      };

  Map<String, dynamic> _atlasRevealToJson(AtlasRevealRow r) => {
        'client_uuid': r.clientUuid,
        'session_uid': r.sessionUid,
        'type': r.type,
        'payload': jsonDecode(r.payloadJson),
        'created_at': r.createdAt.toUtc().toIso8601String(),
        'revealed_at': r.revealedAt?.toUtc().toIso8601String(),
        'revealed_by': r.revealedBy,
      };

  /// Apply one pulled/restored atlas snapshot. Idempotent by
  /// client_uuid, NEVER updates (immutable); arriving rows are
  /// server-side by definition → syncedAt set (the trip_series echo
  /// rule). Shared by _syncPull and the restore loop.
  Future<bool> _applyPulledAtlasSnapshot(Map<String, dynamic> data) async {
    final uuid = data['client_uuid'];
    final sessionUid = data['session_uid'];
    final band = data['band_kmh'];
    final kwh = data['kwh_100'];
    final steady = data['steady_seconds'];
    if (uuid is! String ||
        sessionUid is! String ||
        band is! int ||
        kwh is! num ||
        steady is! num) {
      return false;
    }
    DateTime parseDt(Object? v) =>
        v is String ? DateTime.parse(v).toLocal() : DateTime.now();
    final now = DateTime.now();
    return _db.applyPulledAtlasSnapshot(AtlasSnapshotsCompanion(
      clientUuid: Value(uuid),
      sessionUid: Value(sessionUid),
      source: Value(data['source'] is String ? data['source'] as String : 'hu'),
      bandKmh: Value(band),
      tempWindowC: Value((data['temp_window_c'] as num?)?.toInt()),
      kwh100: Value(kwh.toDouble()),
      steadySeconds: Value(steady.toDouble()),
      packTempAvgC: Value((data['pack_temp_avg_c'] as num?)?.toDouble()),
      startedAt: Value(parseDt(data['started_at'])),
      frozenAt: Value(parseDt(data['frozen_at'])),
      appVersion: Value(
          data['app_version'] is String ? data['app_version'] as String : null),
      syncedAt: Value(now),
      updatedAt: Value(now),
    ));
  }

  /// Apply one pulled/restored atlas reveal — the DAO does the
  /// write-once merge (client mirror of the server COALESCE).
  Future<bool> _applyPulledAtlasReveal(Map<String, dynamic> data) async {
    final uuid = data['client_uuid'];
    final sessionUid = data['session_uid'];
    final type = data['type'];
    if (uuid is! String || sessionUid is! String || type is! String) {
      return false;
    }
    DateTime parseDt(Object? v) =>
        v is String ? DateTime.parse(v).toLocal() : DateTime.now();
    final revealedAtRaw = data['revealed_at'];
    final now = DateTime.now();
    return _db.applyPulledAtlasReveal(AtlasRevealsCompanion(
      clientUuid: Value(uuid),
      sessionUid: Value(sessionUid),
      type: Value(type),
      payloadJson: Value(jsonEncode(data['payload'] ?? const {})),
      createdAt: Value(parseDt(data['created_at'])),
      revealedAt: Value(
          revealedAtRaw is String ? DateTime.parse(revealedAtRaw).toLocal() : null),
      revealedBy: Value(
          data['revealed_by'] is String ? data['revealed_by'] as String : null),
      syncedAt: Value(now),
      updatedAt: Value(now),
    ));
  }

  Future<void> _syncSnapshots() async {
    // v0.2.51+250: снимки, сделанные за время восстановления, стоят ниже
    // курсора ([_snapLate]). До начального прохода uuid-mapping они ждут:
    // без uuid строка на сервере осталась бы без него навсегда — водяной
    // знак восстановление уже поставило за ними.
    final late = _uuidMapInitialDone ? {..._snapLate} : const <int>{};
    // v0.2.52+251: только новые строки, а не вся таблица раз в минуту.
    final pending = await _db.snapshotsToSend(_cursorSnapshot, late);
    // Удалённый снимок не уйдёт и из списка сам не снимется — счётчик
    // неотправленного показывал бы его всегда.
    if (late.isNotEmpty) {
      final sent = {for (final s in pending) s.id};
      final gone = late.difference(sent);
      if (gone.isNotEmpty) {
        _snapLate.removeAll(gone);
        await _saveSnapLate(await SharedPreferences.getInstance());
      }
    }
    if (pending.isEmpty) return;
    // v0.2.44+243: uuid поездки снимка — по локальной поездке. Поездка
    // существует локально с момента создания, uuid у неё есть сразу.
    final tripUuids = {
      for (final t in await _db.getAllTrips())
        if (t.clientUuid != null) t.id: t.clientUuid!,
    };
    const batchSize = 200;
    for (int off = 0; off < pending.length; off += batchSize) {
      final end = (off + batchSize).clamp(0, pending.length);
      final batch = pending.sublist(off, end);
      final body = {
        'items': [for (final s in batch) _snapshotToJson(s, tripUuids)],
      };
      await _postIngest('/v1/data/ingest/snapshots', body);
      if (batch.last.id > _cursorSnapshot) _cursorSnapshot = batch.last.id;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kCursorSnapshot, _cursorSnapshot);
      if (late.isNotEmpty) {
        _snapLate.removeAll([for (final s in batch) s.id]);
        await _saveSnapLate(prefs);
      }
    }
  }

  Future<void> _syncSweeps() async {
    // v0.2.22+221 — ДВА УСЛОВИЯ ОТПРАВКИ.
    //
    // 1. Только после начального прохода uuid-mapping. Сервер (Друг 2,
    //    22.10) ведёт прогон по client_uuid; прогон без uuid идёт по
    //    старому ключу (устройство, client_sweep_id), first-write-wins,
    //    и повтор с uuid создал бы ВТОРОЙ прогон. Маппинг стоит в цикле
    //    последним и проставит uuid уже лежащим на сервере строкам, так
    //    что после новой регистрации свипы ждут ровно один цикл.
    // 2. Только завершённый прогон. Незавершённый уходил обрезанным
    //    (прогон 37/722 — 321 строка, 38/755 — 403, без exit=). Курсор
    //    его не перешагивает: `return`, а не `continue`, как у Live Log
    //    с +22. Брошенные прогоны закрывает main() на старте.
    if (!_uuidMapInitialDone) return;
    final all = await _db.getAllSweepRuns();
    final pending = all.where((s) => s.id > _cursorSweep).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (pending.isEmpty) return;
    // One parent + nested results per request, per CLIENT_API.md. Server
    // limits (Друг 2, 22.10): up to 50 000 results per request, 25 MB body;
    // a 0000–0FFF run is 4096 results, so no client-side split.
    for (final run in pending) {
      if (run.endedAt == null) return;
      final results = await _db.getSweepResults(run.id);
      final body = {
        'items': [_sweepRunToJson(run, results)]
      };
      await _postIngest('/v1/data/ingest/sweeps', body);
      _cursorSweep = run.id;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kCursorSweep, _cursorSweep);
    }
  }

  Future<void> _syncLiveLogs() async {
    final all = await _db.getAllLiveLogSessions();
    final pending = all.where((s) => s.id > _cursorLiveLog).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (pending.isEmpty) return;
    for (final session in pending) {
      // v0.1.29+22: do NOT push live log sessions while they are still
      // active (endedAt == null). Rationale and history:
      //
      // Cycle 3 (+21 verify, 2026-05-25): session id=3 froze mid-flight
      // at cycle 13/000A after writing 90 entries. ~1.5s before the
      // freeze, CloudSync's 60s tick had picked the session up here and
      // POSTed all 90 entries as a snapshot of an "in-progress"
      // session. The freeze happened immediately after. We could not
      // disprove that the cloud push (which competes for HTTP and the
      // sqflite isolate) was a contributing factor.
      //
      // Pushing partial sessions also has no functional value: bridge
      // already has the session metadata via the next sync after the
      // session ends, and partial-entries snapshots get rewritten
      // anyway. Skipping active sessions removes CloudSync as a
      // suspect for live-log freezes AND avoids re-pushing the same
      // session repeatedly while it grows.
      //
      // We `return` (not `continue`) on the first active session so
      // the cursor doesn't leapfrog past it. The next sync will pick
      // up where we left off — sessions are processed strictly in
      // id-order.
      if (session.endedAt == null) {
        return;
      }
      final entries = await _db.getLiveLogEntries(session.id);
      // A session of 1196s × 7 DIDs ≈ 8400 entries which serializes to
      // ~700KB JSON. Bridge nginx caps at 25M, plus server caps items
      // arrays at 10000. If we'd exceed either, split entries into
      // multiple POSTs of the same parent (parent insert is idempotent
      // so this is safe). For the foreseeable future a single session
      // fits in one request; the chunking logic below is preventive.
      const maxEntriesPerPost = 5000;
      if (entries.length <= maxEntriesPerPost) {
        final body = {
          'items': [_liveLogToJson(session, entries)]
        };
        await _postIngest('/v1/data/ingest/livelogs', body);
      } else {
        // Split: first POST has the parent + first chunk; subsequent
        // POSTs include the same parent (de-duped on server) + next
        // chunks. This is naive — entries get spread across multiple
        // POSTs. As long as server uses ON CONFLICT for entries too,
        // we'd be fine. The CLIENT_API doc doesn't explicitly say
        // entries are idempotent across multiple inserts for the same
        // session; until then, we only split if absolutely needed.
        // For now: send first chunk; log a warning that some entries
        // were skipped. v0.1.28+1 baseline: just upload first 5000.
        debugPrint('CloudSync: livelog ${session.id} has '
            '${entries.length} entries, only uploading first '
            '$maxEntriesPerPost');
        final body = {
          'items': [_liveLogToJson(session, entries.take(maxEntriesPerPost).toList())]
        };
        await _postIngest('/v1/data/ingest/livelogs', body);
      }
      _cursorLiveLog = session.id;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kCursorLiveLog, _cursorLiveLog);
    }
  }

  /// v0.1.29+29: push CAN monitor sessions (+ child frames) to bridge.
  ///
  /// Wire contract per bridge-changes-for-drug1.md (bridge commit c73f0fb):
  ///   - Endpoint: POST /v1/data/ingest/canmonitor
  ///   - Envelope: `{items: [<session>]}` — same as livelog
  ///   - Idempotency: bridge uses UNIQUE(device_id, client_session_id);
  ///     re-uploading the same session is a no-op with
  ///     `inserted=0, duplicates=1` in the response
  ///   - Empty frames array is valid (e.g. exit=no_frames_15s)
  ///
  /// Mirrors _syncLiveLogs' behaviour exactly:
  ///   - Don't push active sessions (endedAt == null) — bridge cursor
  ///     advances strictly in id order, so an active session in the
  ///     middle would block later finished sessions. Wait for the
  ///     finally-block in runCanMonitor to stamp endedAt + counts
  ///     before we push.
  ///   - Cursor-based: `_cursorCanMonitor` tracks the highest pushed
  ///     session id, persisted to SharedPreferences after each
  ///     successful POST.
  ///   - Single-POST per session: a 30s monitor at ~50 fps gives
  ///     ~1500 frames, JSON-encodes to ~150KB — well under bridge's
  ///     25M nginx cap. We don't yet split. If we ever hit a session
  ///     with 10000+ frames (e.g. extended drive sniff after Path A
  ///     proven open), revisit chunking analogous to the livelog
  ///     5000-entry guard.
  Future<void> _syncCanMonitors() async {
    final all = await _db.getAllCanMonitorSessions();
    final pending = all.where((s) => s.id > _cursorCanMonitor).toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (pending.isEmpty) return;
    for (final session in pending) {
      // Skip sessions still running. Same reasoning as livelog (see
      // _syncLiveLogs cycle-3 note).
      if (session.endedAt == null) {
        return;
      }
      final frames = await _db.getCanFrames(session.id);
      // v0.1.29+32: also ship the raw (pre-parse) line capture so
      // offline analysis can recover frames in formats the on-device
      // parser didn't recognise.
      final rawLines = await _db.getCanRawLines(session.id);
      final body = {
        'items': [_canMonitorToJson(session, frames, rawLines)]
      };
      await _postIngest('/v1/data/ingest/canmonitor', body);
      _cursorCanMonitor = session.id;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kCursorCanMonitor, _cursorCanMonitor);
    }
  }

  /// v0.1.29+117 (C1, spec v1.3 §3.3 + c1-mapping-contract-review.md):
  /// one-time-per-row (client_id → client_uuid) mapping push to
  /// `POST /v2/sync/uuid-mapping`, so the server can attach uuids to rows it
  /// already holds under the legacy (device_id, client_*_id) key.
  ///
  /// Delta semantics: per entity, rows with `id > watermark` are batched
  /// (≤ [_uuidMapBatchSize]/POST, review Q3), the watermark advances to the
  /// batch max id only after a 2xx. Replays after a crash are free — the
  /// server answers `already_set` (review §3.4). `unmatched` (rows the server
  /// never received) and `conflicts` (first-write-wins server-side) are
  /// counters, not errors; conflicts get a diag line here (review Q5) but do
  /// not block the watermark — a conflict is not retryable.
  ///
  /// Server not deployed yet (404/405, review Q4): swallow silently, keep the
  /// watermarks, retry on the next syncOnce. No user-visible error, no
  /// capability flag.
  static const int _uuidMapBatchSize = 1000;

  Future<void> _syncUuidMapping() async {
    // Snapshot the per-entity pending rows lazily so entities already at
    // their watermark cost one cheap in-memory pass and zero HTTP.
    // v0.1.92+191: арность записи здесь и у `out` ниже обязана совпадать.
    // Первая редакция +189 сменила `out` на тройку и забыла подпись —
    // сборка упала тремя ошибками подряд, потому что дальше по коду
    // разбор `(id, uuid, at)` пошёл против объявленной пары.
    Future<List<(int, String, DateTime)>> pendingFor(String entity) async {
      List<(int, String?, DateTime)> raw;
      switch (entity) {
        case 'trips':
          raw = (await _db.getAllTrips())
              .map((r) => (r.id, r.clientUuid, r.startedAt))
              .toList();
        case 'snapshots':
          // v0.2.52+251: строки не выше водяного знака ниже всё равно
          // отбрасываются — не читать их вовсе.
          raw = (await _db.snapshotsToSend(
                  _uuidMapWm['snapshots'] ?? 0, const {}))
              .map((r) => (r.id, r.clientUuid, r.capturedAt))
              .toList();
        case 'sweeps':
          raw = (await _db.getAllSweepRuns())
              .map((r) => (r.id, r.clientUuid, r.startedAt))
              .toList();
        case 'livelogs':
          raw = (await _db.getAllLiveLogSessions())
              .map((r) => (r.id, r.clientUuid, r.startedAt))
              .toList();
        case 'canmonitor':
          raw = (await _db.getAllCanMonitorSessions())
              .map((r) => (r.id, r.clientUuid, r.startedAt))
              .toList();
        default:
          raw = const [];
      }
      final wm = _uuidMapWm[entity] ?? 0;
      final out = <(int, String, DateTime)>[];
      for (final (id, uuid, at) in raw) {
        // uuid == null shouldn't exist post-migration (backfill + insert
        // injection), but stay defensive — a null-uuid row is simply not
        // mappable; skipping it must NOT advance the watermark past it,
        // hence the sort + early-stop structure below.
        if (id > wm && uuid != null) out.add((id, uuid, at));
      }
      out.sort((a, b) => a.$1.compareTo(b.$1));
      return out;
    }

    for (final entity in _uuidMapEntities) {
      final pending = await pendingFor(entity);
      if (pending.isEmpty) continue;
      for (var off = 0; off < pending.length; off += _uuidMapBatchSize) {
        final end = (off + _uuidMapBatchSize).clamp(0, pending.length);
        final batch = pending.sublist(off, end);
        final body = {
          'entity': entity,
          'items': [
            // v0.1.90+189: время строки едет третьим полем — пояс поверх
            // подтяжек, предложенный Другом 2 справкой 02.08. Сервер
            // откажется привязывать uuid, если у найденной им строки
            // время другое. Единый список ниже бьёт в корень, а это
            // ловит остаток: цена ошибки здесь — ТИХАЯ потеря (пуш
            // отбрасывается по `DO NOTHING`), а тихую потерю задним
            // числом не увидит никто.
            //
            // Для снапшотов это `captured_at`, для остальных четырёх —
            // `started_at`. Наружу оба уезжают под одним именем: смысл
            // поля — «собственное время строки», а не имя колонки.
            for (final (id, uuid, at) in batch)
              {
                'client_id': id,
                'client_uuid': uuid,
                'started_at': at.toUtc().toIso8601String(),
              },
          ],
        };
        Map<String, dynamic> resp;
        try {
          resp = await _postIngest('/v2/sync/uuid-mapping', body,
              tolerateNotDeployed: true);
        } on _EndpointNotDeployedException {
          // Review Q4: server slice not live yet. Quietly defer the whole
          // mapping (all entities) to a later sync; watermarks untouched.
          debugPrint('CloudSync: uuid-mapping endpoint not deployed yet '
              '(404/405), deferring');
          return;
        }
        final conflicts = resp['conflicts'];
        if (conflicts is int && conflicts > 0) {
          debugPrint('CloudSync: uuid-mapping $entity reported '
              '$conflicts conflict(s) — server kept its original uuids '
              '(first-write-wins), see server log');
        }
        _uuidMapWm[entity] = batch.last.$1;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(
            '$_kUuidMapWmPrefix$entity', _uuidMapWm[entity]!);
      }
    }
    // v0.1.29+120 (C4): reaching here means the pass covered all 5 entities
    // without a deferral return — every currently-known local row is mapped
    // (a fresh identity with an empty DB is trivially complete: rows created
    // later are born with a uuid and push v2-keyed, which is safe by
    // definition). From the NEXT ingest cycle on, serializers include
    // client_uuid and the server dedups on (vehicle_id, client_uuid) — the
    // wipe-safe key.
    if (!_uuidMapInitialDone) {
      _uuidMapInitialDone = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kUuidMapInitialDone, true);
      debugPrint('CloudSync: uuid-mapping initial pass complete — '
          'push v2 (client_uuid) enabled for this identity');
    }
  }

  /// Все состояния, в которых сервер нам отказывает по воротам аккаунта.
  ///
  /// v0.2.1+200: список был из двух, стал из четырёх. Приостановка и
  /// удаление приехали в +197, а этот ранний выход про них не узнал — и
  /// сердцебиение продолжало стучать раз в минуту в состоянии, где
  /// сервер всё равно отказывает.
  /// КОД ВОРОТ → СОСТОЯНИЕ. Единственное место. v0.2.1+200.
  ///
  /// Было в теле `syncOnce`. Вынесено, когда сердцебиение перестало
  /// глотать отказ: два пути, каждый со своей раскладкой кодов, однажды
  /// разошлись бы, и разошлись бы молча — один показывал бы приостановку,
  /// другой запрет навсегда.
  ///
  /// Это НЕ ошибка, а состояние: токен, курсоры и таймеры целы, а
  /// следующий опрос переспросит сам — снятие приостановки или одобрение
  /// подхватятся без участия владельца (SPEC сервера §2/§8).
  ///
  /// Умолчание — `accessDenied`, самое строгое из возможных: код попал в
  /// список ворот, но своей ветки не имеет, значит выглядеть он обязан
  /// запретом, а не разрешением.
  Future<void> _applyAccountGate(_AccountGateException e) async {
    final gate = e.code;
    if (gate == 'account_pending') {
      _accountGate = CloudSyncStatus.pendingApproval;
    } else if (gate == 'account_suspended') {
      _accountGate = CloudSyncStatus.accountSuspended;
    } else if (gate == 'account_deletion_pending') {
      _accountGate = CloudSyncStatus.accountDeletionPending;
    } else {
      _accountGate = CloudSyncStatus.accessDenied;
    }
    _status = _accountGate!;
    _lastError = e.code;
    await _persistError(e.code);
    _armDeviceMeTimer();
    // v0.2.2+201: отказ — это повод немедленно спросить, что на самом
    // деле с аккаунтом, а не ждать десять минут до следующего опроса.
    // `/v2/device/me` сервер не блокирует никогда (обязательство Друга 2
    // от 08.08, у него есть тест, который падает при попытке навесить
    // блокировку), поэтому ответ придёт и в приостановке. Замкнуться
    // этот вызов не может: он не ходит через `_getJson` и не умеет
    // бросать исключение про аккаунт.
    unawaited(fetchDeviceMe());
    notifyListeners();
  }

  /// Состояние аккаунта из ответа `/v2/device/me` → наше состояние.
  /// v0.2.2+201. Единственное место, где разбирается словарь статусов.
  ///
  /// Шесть значений контракта v1.3 §1.3 (Друг 2 поправил §1.3 сегодня,
  /// коммит `b9714f0` — до этого там было четыре, и `suspended` с
  /// `deletion_pending` в контракте не значились).
  ///
  /// `approved` → `null`: сервер пускает, полосы нет.
  /// Незнакомое значение → `_kAccountStatusUnknown`, и вызывающий НЕ
  /// трогает состояние. Снять полосу по слову, которого мы не понимаем,
  /// значит возобновить обмен в стену; поставить полосу по нему же
  /// значит запретить работу без причины. Правильного действия нет,
  /// поэтому не делаем никакого и оставляем решать отказам 403.
  static CloudSyncStatus? _gateForAccountStatus(String s) {
    switch (s) {
      case 'pending':
        return CloudSyncStatus.pendingApproval;
      case 'suspended':
        return CloudSyncStatus.accountSuspended;
      case 'deletion_pending':
        return CloudSyncStatus.accountDeletionPending;
      case 'rejected':
      case 'blocked':
        return CloudSyncStatus.accessDenied;
      default:
        // `approved` и всё, чего мы не знаем. Различает их вызывающий,
        // и различает по единственному слову, которое даёт нам право
        // снять полосу, — см. _applyAccountStatus.
        return null;
    }
  }

  /// Применить состояние аккаунта, пришедшее от `/v2/device/me`.
  /// v0.2.2+201. Это и есть источник истины из решения владельца.
  ///
  /// Снятие приостановки ловится ЗДЕСЬ и только здесь. До этого патча
  /// узнать о снятии было нечем: в приостановке сердцебиение молчит,
  /// а обмен без накопленных строк не делает ни одного запроса, значит
  /// отказов больше не приходит — и приходить перестаёт навсегда.
  /// Владельцу оставался ручной перезапуск приложения (Друг 2, 10.08:
  /// 22 минуты тишины после снятия отказа против 38 секунд на +198).
  Future<void> _applyAccountStatus(String raw) async {
    final next = _gateForAccountStatus(raw);
    // Снять полосу разрешено ТОЛЬКО по слову `approved`. Всё, что не
    // `approved` и не легло ни в одно известное состояние, — слово,
    // которого мы не понимаем: седьмое значение, опечатка сервера,
    // ответ чужой версии. Правильного действия для него нет. Снять
    // полосу значит возобновить обмен в стену; поставить — запретить
    // работу без причины. Поэтому не делаем ничего и оставляем решать
    // отказам 403.
    //
    // Условие написано так намеренно: оно не опирается на отдельный
    // список известных значений, который мог бы разойтись с разбором
    // выше. Разбор и часовой читают одно и то же.
    if (next == null && raw != 'approved') {
      debugPrint('CloudSync: device/me прислал незнакомое состояние '
          'аккаунта "$raw" — состояние не трогаем');
      return;
    }
    final was = _accountGate;
    if (next == was) return;
    _accountGate = next;
    if (next != null) {
      _status = next;
      _lastError = _errorCodeForGate(next);
      await _persistError(_lastError!);
      _armDeviceMeTimer();
      notifyListeners();
      return;
    }
    // ── Отказ снят. Возобновляем обмен сами, без перезапуска. ──
    _lastError = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kLastError);
    // Разрешение скачивать даётся не чаще раза в пять минут, и отсчёт
    // идёт от последнего УДАЧНОГО скачивания. После долгой приостановки
    // этот отсчёт давно истёк, но полагаться на это нельзя: короткая
    // приостановка уложится внутрь пяти минут, и первое скачивание
    // после снятия отказа молча не состоится. Сбрасываем отсчёт.
    _lastPullAt = null;
    _armDeviceMeTimer();
    _recomputeStatus();
    notifyListeners();
    debugPrint('CloudSync: аккаунт снова approved — возобновляем обмен');
    unawaited(syncOnce(reason: 'account_approved'));
  }

  /// Обратное соответствие: состояние → код отказа, как его пишет
  /// сервер. Нужно, чтобы строка последней ошибки выглядела одинаково
  /// независимо от того, приехало состояние отказом 403 или опросом
  /// `/v2/device/me`. v0.2.2+201.
  static String _errorCodeForGate(CloudSyncStatus s) {
    switch (s) {
      case CloudSyncStatus.pendingApproval:
        return 'account_pending';
      case CloudSyncStatus.accountSuspended:
        return 'account_suspended';
      case CloudSyncStatus.accountDeletionPending:
        return 'account_deletion_pending';
      default:
        return 'account_blocked';
    }
  }

  /// Выставить состояние, не затирая состояние аккаунта. v0.2.2+201.
  ///
  /// Через эту точку проходят ВСЕ записи состояния, кроме трёх местных
  /// истин, которые сильнее любого ответа сервера: нет токена, владелец
  /// выключил обмен, токен мёртв. Всё остальное — «идёт обмен»,
  /// «готово», «ошибка сети» — при живом отказе по аккаунту не
  /// записывается: полоса на экране важнее, чем отчёт о текущем цикле.
  void _setStatus(CloudSyncStatus s) {
    if (_accountGate != null) {
      _status = _accountGate!;
      return;
    }
    _status = s;
  }

  /// Ритм опроса `/v2/device/me`. v0.2.2+201.
  ///
  /// Обычно раз в десять минут (согласовано 08.08). При живом отказе по
  /// аккаунту — раз в минуту: это единственный канал, по которому мы
  /// узнаем о снятии отказа, и владелец не должен ждать до десяти минут
  /// с неработающим приложением. Чаще раза в минуту нельзя — предел
  /// сервера (Друг 2, справка §4).
  ///
  /// Таймер не останавливается ни в каком состоянии аккаунта. Именно
  /// его остановка вместе с обменом и делала положение безвыходным.
  void _armDeviceMeTimer() {
    final want = _accountGate == null
        ? const Duration(minutes: 10)
        : const Duration(minutes: 1);
    // Именно `isActive`, а не «ссылка не пустая». `cancel()` ссылку не
    // обнуляет: остановленный таймер остаётся объектом. Проверяй мы
    // ссылку, любое место, которое гасит опрос (отключение, мёртвый
    // токен), навсегда запирало бы его — этот метод решил бы, что
    // нужный таймер уже стоит, и не завёл бы новый.
    if (_deviceMeTimer?.isActive == true && _deviceMePeriod == want) return;
    _deviceMePeriod = want;
    _deviceMeTimer?.cancel();
    _deviceMeTimer = Timer.periodic(want, (_) {
      unawaited(fetchDeviceMe());
    });
  }

  /// Не в порядке ли аккаунт — для полосы на главном экране.
  ///
  /// v0.2.1+200. Отдельный признак, а не сравнение состояний в экране:
  /// список состояний ворот живёт в сервисе, и экрану незачем знать его
  /// наизусть. Добавится седьмое состояние — полоса подхватит его сама.
  /// v0.2.2+201: условие приведено ровно к тому, что делают экраны
  /// строкой ниже — `S.of(accountGateStringKey(cs.status)!)`. Раньше
  /// признак считался по одному списку состояний, а текст брался из
  /// другого перечисления, и совпадали они только на честном слове:
  /// стоило спискам разойтись, как экран падал на восклицательном
  /// знаке. Теперь признак и текст — одно и то же вычисление.
  bool get accountNeedsAttention => accountGateStringKey(_status) != null;

  /// Состояние аккаунта как таковое, без примеси текущего цикла.
  /// `null` — сервер нас пускает. v0.2.2+201.
  CloudSyncStatus? get accountGate => _accountGate;

  Future<void> _sendHeartbeat() async {
    if (!_enabled || !isRegistered) return;
    // v0.2.2+201: спрашиваем у состояния аккаунта напрямую, а не у
    // отдельного перечня отказных состояний. Перечень был вторым
    // списком тех же четырёх состояний — рядом с раскладкой текста в
    // accountGateStringKey. Ровно про такую пару в этом файле записано,
    // что однажды они разойдутся молча; одну такую пару патч +201 уже
    // развёл на экране, эта была последней.
    if (_accountGate != null) {
      // v0.2.2+201. Здесь стояло обоснование «проверок от основного
      // цикла достаточно». Оно было неверным, и на нём приложение
      // встало намертво.
      //
      // Основной цикл не делает НИ ОДНОГО запроса, когда отправлять
      // нечего: там стоит выход по пустой очереди. Скачивание к тому
      // же разрешено не чаще раза в пять минут. То есть в приостановке
      // замолкали все до единого запроса, отказов больше не приходило,
      // и узнать о снятии приостановки было нечем — до ручного
      // перезапуска приложения (Друг 2, 10.08: 22 минуты тишины).
      //
      // Молчать здесь по-прежнему правильно: это отправка данных,
      // сервер её отклоняет, повторять бессмысленно. Но проверяет
      // теперь не она и не основной цикл, а опрос `/v2/device/me` —
      // он идёт всегда и в приостановке учащается до раза в минуту.
      return;
    }
    try {
      await _postIngest('/v1/data/ingest/heartbeat',
          {'client_version': await _readAppVersion()});
    } on _AccountGateException catch (e) {
      // ── СЕРДЦЕБИЕНИЕ БОЛЬШЕ НЕ ГЛОТАЕТ ОТКАЗ ВОРОТ. v0.2.1+200 ──
      //
      // Найдено Другом 2 живьём 10.08 на сборке +198: аккаунт переведён
      // в suspended, девять отказов 403 за прогон — и на экране не
      // меняется ничего.
      //
      // Причина была здесь. Перехват ниже ловил ВСЁ подряд, включая наше
      // собственное исключение ворот, и молча писал в отладочный вывод.
      // А сердцебиение — самый частый запрос, раз в минуту: то есть
      // сигнал, который приходил чаще всех, единственный не доходил
      // никуда.
      //
      // Теперь он ставит состояние ровно так же, как syncOnce, — та же
      // раскладка кодов лежит в одном месте (_applyAccountGate), чтобы
      // два пути не разошлись.
      //
      // v0.2.2+201: добавлено ожидание. Без него вызов возвращал
      // недоделанную работу, которую никто не ждал: разбор пишет на
      // диск и оповещает экран, и эта запись могла лечь уже после
      // того, как следующий цикл поставит своё состояние. Порядок двух
      // записей был случайным. В основном цикле ожидание стояло с
      // самого начала — расходиться этим двум местам нельзя.
      await _applyAccountGate(e);
    } catch (e) {
      // Heartbeat failure is non-fatal; just log. Note: if this hits
      // a 401, _postIngest still increments _consecutiveAuthFailures,
      // so a heartbeat-induced auth storm will eventually trip the
      // 3-strike rule in the next syncOnce. We intentionally don't
      // re-handle the wipe path here — it would race with syncOnce.
      debugPrint('CloudSync: heartbeat failed: $e');
    }
  }

  // ─── Restore (Plane B pull) ──────────────────────────────────────
  //
  // After a reinstall, flutter_secure_storage is wiped → the next
  // register-device call mints a fresh device_id and the cloud
  // archive under the previous device_id becomes invisible to the
  // app (client tokens are scoped to their own device_id per
  // CLIENT_API.md §4). Restore recovers from this by accepting the
  // previous device's client_token (out-of-band from the bridge
  // owner) and pulling trips+snapshots back into local Drift.
  //
  // Strategy: re-arm this client as the previous device — write
  // the old token to secure storage, set _deviceId to the value
  // parsed from the token's <device_id>.<secret> prefix, then
  // GET-paginate /v1/data/trips and /v1/data/snapshots through the
  // standard scoped read endpoints (no server-side admin help
  // required). Dedup at the row level by (started_at, distance_km)
  // for trips and captured_at for snapshots — re-running with the
  // same token after a partial restore safely resumes.
  //
  // Scope limitation (v0.1.29+18): sweeps and live-log sessions are
  // NOT restored. They have nested children and rarer use cases;
  // a follow-up patch can extend if needed. The cloud archive for
  // those still exists under the old device — owner-side admin
  // inspection works regardless.
  //
  // Local-id collision note: if the user accumulated trips locally
  // BETWEEN reinstall and Restore (i.e. cloud sync was active under
  // the NEW device_id for a while), those local trips occupy low
  // autoincrement ids that may collide with the restored data's
  // server-side (old_device_id, client_trip_id=1..N) keys when
  // push resumes. The cursor advancement at the end of a successful
  // restore (set to max local id) ensures we don't blindly re-push
  // them; the pre-Restore local trips therefore remain in the app
  // but are NOT synced under the restored identity. The UI dialog
  // warns about this.

  /// v0.1.29+18: validate a candidate client_token against the
  /// server before committing to a restore. Hits GET /v1/data/trips
  /// with limit=1 — cheapest read that exercises authorisation.
  /// Returns the device_id parsed from the token's prefix (the
  /// server expects <device_id>.<secret> per CLIENT_API.md §1).
  ///
  /// Throws _BridgeException on bad format, 401, or non-200.
  Future<String> probeRestoreToken(String token) async {
    final trimmed = token.trim();
    if (!trimmed.contains('.')) {
      throw const _BridgeException(
          'Token format must be <device_id>.<secret>');
    }
    final deviceId = trimmed.split('.').first;
    if (deviceId.isEmpty) {
      throw const _BridgeException('Token has empty device_id prefix');
    }
    final uri = Uri.parse('$_baseUrl/v1/data/trips')
        .replace(queryParameters: {'limit': '1'});
    final resp = await _http.get(uri, headers: {
      'Authorization': 'Bearer $trimmed',
    }).timeout(const Duration(seconds: 15));
    if (resp.statusCode == 401) {
      throw const _ProbeException(
          401, 'Token rejected (HTTP 401) — check with the bridge owner');
    }
    if (resp.statusCode != 200) {
      throw _ProbeException(
          resp.statusCode,
          'Probe failed (HTTP ${resp.statusCode}): '
          '${_briefBody(resp.body)}');
    }
    return deviceId;
  }

  // ── v0.2.51+250: незаконченное восстановление ─────────────────────

  /// Повторять ли само: сеть и ожидание аккаунта проходят, остальное —
  /// нет. null — процесс умер посреди попытки.
  bool get _restoreRetries =>
      _restorePending &&
      (_restoreIssue == null ||
          _restoreIssue == CloudRestoreIssue.noNetwork ||
          _restoreIssue == CloudRestoreIssue.accountHold);

  static CloudRestoreIssue _restoreIssueOf(Object e) {
    if (e is SocketException ||
        e is TlsException ||
        e is TimeoutException ||
        e is http.ClientException ||
        e is _RetryableException ||
        e is _TransientAuthException) {
      return CloudRestoreIssue.noNetwork;
    }
    if (e is _AccountGateException) {
      return e.code == 'account_pending' ||
              e.code == 'account_suspended' ||
              e.code == 'account_deletion_pending'
          ? CloudRestoreIssue.accountHold
          : CloudRestoreIssue.denied;
    }
    if (e is _AuthException) return CloudRestoreIssue.denied;
    if (e is _ProbeException) {
      if (e.code == 401 || e.code == 403) return CloudRestoreIssue.denied;
      if (e.code == 408 || e.code == 429 || e.code >= 500) {
        return CloudRestoreIssue.noNetwork;
      }
    }
    return CloudRestoreIssue.failed;
  }

  Future<void> _loadRestorePending(SharedPreferences prefs) async {
    // Сборки до +250 хранили текст исключения с адресом сервера и
    // показывали его, пока следующее восстановление не пройдёт целиком.
    await prefs.remove(_kLastRestoreError);
    _snapLate.addAll(_readIntList(prefs, _kSnapLate));
    final state = prefs.getString(_kRestorePending);
    if (state == null) return;
    _restorePending = true;
    for (final i in CloudRestoreIssue.values) {
      if (i.name == state) _restoreIssue = i;
    }
    _restoreSince = prefs.getInt(_kRestoreSince) ?? 0;
    _restoreMaxCtid = prefs.getInt(_kRestoreMaxCtid) ?? 0;
    _restoreSnapMark = prefs.getInt(_kRestoreSnapMark) ?? _cursorSnapshot;
    _enabled = false;
    await _raiseFloorSafely();
  }

  /// На пути сбоя: ошибка базы здесь не должна сорвать остальное.
  Future<void> _raiseFloorSafely() async {
    try {
      await _raiseTripIdFloor(_restoreMaxCtid);
    } catch (e) {
      debugPrint('CloudSync: trip id floor not raised ($e)');
    }
  }

  /// Начать новое восстановление по [token] с первой страницы.
  Future<void> _markRestorePending(String token) async {
    _restoreRetryTimer?.cancel();
    _restoreRetryN = 0;
    _restoreGen++;
    // Снимки выше границы — свои, пока облако не покажет обратное. Прежнее
    // восстановление не закончено — граница прежняя: с тех пор машина
    // ездила. Первое — курсор отправки: всё после него ещё не ушло.
    if (!_restorePending) _restoreSnapMark = _cursorSnapshot;
    _restorePending = true;
    _restoreIssue = null;
    _restoreGiveUpAt = null;
    _restorePageSnaps.clear();
    _restoreSince = 0;
    _restoreMaxCtid = 0;
    _restoreToken = token;
    _enabled = false;
    _restartTimers(); // выключено — гасит таймеры отправки
    _recomputeStatus();
    // Не бросать: спаривание уже получило токен, второго раза не будет.
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kRestoreSince, 0);
      await prefs.setString(_kRestorePending, 'run');
      await prefs.setInt(_kRestoreMaxCtid, 0);
      await prefs.setInt(_kRestoreSnapMark, _restoreSnapMark);
      await prefs.setBool(_kEnabled, false);
    } catch (e) {
      debugPrint('CloudSync: could not persist restore state ($e)');
    }
    // v0.2.53+252: запись в облаке могла стать другой — журнал зарядок
    // спросит всё заново.
    await _resetEntitySync();
  }

  Future<void> _saveRestoreIssue(CloudRestoreIssue? issue) async {
    _restoreIssue = issue;
    if (!_restorePending) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kRestorePending, issue?.name ?? 'run');
    } catch (e) {
      debugPrint('CloudSync: could not persist restore state ($e)');
    }
  }

  /// Отключение и регистрация: идущая попытка устарела, новой не будет.
  /// До первого await — иначе попытка, закончившаяся, пока меняется токен,
  /// увидела бы незаконченное восстановление и начала его заново со старым
  /// токеном. Записи в prefs убирает [_clearRestorePending].
  void _dropRestoreAttempt() {
    _restoreGen++;
    _restoreRetryTimer?.cancel();
    _restorePending = false;
    _restoreToken = null;
  }

  Future<void> _clearRestorePending(SharedPreferences prefs) async {
    _restoreRetryTimer?.cancel();
    _restoreRetryN = 0;
    _restorePending = false;
    _restoreIssue = null;
    _restoreError = null;
    _restoreSince = 0;
    _restoreMaxCtid = 0;
    _restoreToken = null;
    _restoreGiveUpAt = null;
    _restorePageSnaps.clear();
    await prefs.remove(_kRestorePending);
    await prefs.remove(_kRestoreMaxCtid);
    await prefs.remove(_kRestoreSince);
    await prefs.remove(_kRestoreSnapMark);
  }

  /// Устаревшая попытка закончилась: незаконченное восстановление по новому
  /// токену (если оно есть) начинается сейчас, а не по таймеру.
  void _resumeIfSuperseded() {
    if (_restoreSuperseded && _restorePending) {
      unawaited(_resumeRestore('new token'));
    }
  }

  Future<void> _noteRestoreFailure(Object e, String token) async {
    if (_restoreSuperseded) {
      _restoreStatus = CloudRestoreStatus.idle;
      debugPrint('CloudSync: restore attempt superseded, nothing saved');
      return;
    }
    _restoreError = e.toString();
    _restoreStatus = CloudRestoreStatus.error;
    await _raiseFloorSafely();
    // Неудача другого токена (введён вручную) не отменяет повторов
    // незаконченного восстановления: причина остаётся его.
    final other = _restorePending && token != (_restoreToken ?? _clientToken);
    if (!other) await _saveRestoreIssue(_restoreIssueOf(e));
    debugPrint('CloudSync: restore stopped issue=${_restoreIssue?.name} '
        'pending=$_restorePending since=$_restoreSince — $e');
    _armRestoreRetry();
  }

  void _armRestoreRetry() {
    _restoreRetryTimer?.cancel();
    if (!_restoreRetries) return;
    final Duration wait;
    if (_restoreIssue == CloudRestoreIssue.accountHold ||
        _restoreRetryN >= _kRestoreRetry.length) {
      wait = _kRestoreRetry.last;
    } else {
      wait = _kRestoreRetry[_restoreRetryN++];
    }
    debugPrint('CloudSync: restore retry in ${wait.inMinutes} min');
    _restoreRetryTimer = Timer(wait, () => _resumeRestore('timer'));
  }

  Future<void> _resumeRestore(String reason) async {
    if (!_restorePending || isRestoring || _restoreInProgress) return;
    final token = _restoreToken ?? _clientToken;
    if (token == null) return;
    _restoreToken = token;
    debugPrint('CloudSync: restore continues ($reason) since=$_restoreSince');
    await startRestore(oldClientToken: token);
  }

  /// Свои снимки среди строк с id выше [_restoreSnapMark]: всё, чего нет
  /// среди [_restorePageSnaps]. Снимок, который облако показало позже,
  /// из списка своих уходит.
  Future<void> _noteLateSnapshots(SharedPreferences prefs) async {
    final ids = await _db.snapshotIdsAfter(_restoreSnapMark);
    final before = _snapLate.length;
    _snapLate.addAll(ids);
    final added = _snapLate.length - before;
    _snapLate.removeAll(_restorePageSnaps);
    if (added > 0 || _snapLate.length != before) await _saveSnapLate(prefs);
    if (ids.isEmpty) return;
    _restoreSnapMark = ids.last;
    await prefs.setInt(_kRestoreSnapMark, _restoreSnapMark);
  }

  Future<void> _saveSnapLate(SharedPreferences prefs) =>
      prefs.setString(_kSnapLate, jsonEncode(_snapLate.toList()));

  Future<void> _clearSnapLate(SharedPreferences prefs) async {
    _snapLate.clear();
    await prefs.remove(_kSnapLate);
  }

  /// v0.1.29+18: replace the active client_token with [oldClientToken]
  /// and pull trips+snapshots from the server into local Drift with
  /// row-level dedup. After successful completion the push cursors are
  /// advanced past max local id so the next sync cycle doesn't replay
  /// restored rows.
  ///
  /// All errors land in _restoreError + _restoreStatus = error; the
  /// method itself never throws. Safe to retry with the same token —
  /// already-inserted rows are skipped by dedup.
  /// v0.1.29+121 (C5, CLIENT_API §3.9): restore via GET /v2/sync/pull —
  /// cursor pull over a single global server_seq, applied idempotently by
  /// client_uuid (D8). Returns (tripsFetched, tripsInserted,
  /// snapshotsFetched, snapshotsInserted), or null when the endpoint is
  /// unusable (400/404/405 — a server without S4). Since +165 there is no
  /// fallback: null on the FIRST page fails the restore outright.
  ///
  /// Fetch is buffered and applied in two passes (trips, then snapshots):
  /// server_seq is insertion-ordered, and snapshots push continuously while
  /// their trip row only lands at close — so a snapshot routinely PRECEDES
  /// its own trip in seq order, which would break tripIdMap relinking in a
  /// single streamed pass. Buffer cost is bounded by history size (a few MB
  /// at current volumes — fine; revisit if history grows 100×).
  /// v0.1.37+136 (F3): incremental sync-down. Pulls /v2/sync/pull pages
  /// from `max(0, cursor - 100)` (contract overlap recommendation --
  /// re-application is idempotent by client_uuid) and applies each page
  /// two-pass (trips, then snapshots). Unlike the restore, only the PAGE
  /// is buffered, never the whole history -- cross-page snapshot-to-trip
  /// links resolve through the persistent map (see _kPullTripMap).
  ///
  /// Gates: head unit never pulls (its DB is the origin of the pushes --
  /// isHeadUnit callback); throttled to one pull per 5 min (syncOnce
  /// ticks every minute, so every 5th tick; server limit 120/min gives
  /// 600x headroom); the +126 restore barrier already ran at syncOnce
  /// entry.
  ///
  /// Error semantics: any network/parse failure logs to _lastPullError
  /// and returns WITHOUT advancing the cursor (no seq holes -- the next
  /// pull replays the same pages idempotently). Pull failures never
  /// taint the push-side _lastError/_status. A 400/404/405 probe result
  /// (endpoint not deployed / vehicle unknown) is a silent no-op.
  Future<void> _syncPull() async {
    // v0.1.38+137: probe wrapped — a throwing callback must not leak
    // into syncOnce's catch-all and taint the push status (that's
    // exactly what the +136 Provider bug did). Fail-safe direction:
    // if the probe itself fails we ASSUME head unit and skip the pull —
    // a phone missing one pull tick is harmless; a head unit pulling
    // its own echoes back is not.
    bool hu;
    try {
      hu = isHeadUnitCheck?.call() ?? false;
    } catch (e) {
      debugPrint('CloudSync: isHeadUnitCheck threw ($e) — '
          'skipping pull (fail-safe as HU)');
      return;
    }
    if (hu) return;
    if (_lastPullAt != null &&
        DateTime.now().difference(_lastPullAt!) <
            const Duration(minutes: 5)) {
      return;
    }
    var since = _pullCursor > 100 ? _pullCursor - 100 : 0;
    var finalCursor = _pullCursor;
    var tIns = 0, tUpd = 0, sIns = 0, srIns = 0;
    var tOpen = 0; // v0.2.44+243: открытые поездки, не вставленные
    var sRel = 0; // v0.2.42+241: снимки, привязанные к поездке
    var aIns = 0, arIns = 0; // v0.1.59+158: atlas counters
    var mapDirty = false;
    try {
      while (true) {
        final resp = await _getJson('/v2/sync/pull',
            query: {
              if (_vehicleId != null) 'vehicle': _vehicleId!,
              'since': '$since',
              'limit': '500',
            },
            v2Probe: true);
        final items = (resp['items'] as List?) ?? const [];
        // Page-local two-pass split. A snapshot whose trip sits in a
        // DIFFERENT page resolves via the persistent trip map.
        final tripRows = <Map<String, dynamic>>[];
        final snapRows = <Map<String, dynamic>>[];
        final seriesRows = <Map<String, dynamic>>[];
        final atlasRows = <Map<String, dynamic>>[];
        final revealRows = <Map<String, dynamic>>[];
        final sohRows = <Map<String, dynamic>>[];
        for (final raw in items) {
          if (raw is! Map<String, dynamic>) continue;
          if (raw['deleted_at'] != null) {
            // v0.2.31+230: tombstone поездки удаляет её локально; прочие
            // сущности по-прежнему пропускаются.
            if (await _applyTripTombstone(raw, 'pull')) mapDirty = true;
            continue;
          }
          final data = raw['data'];
          if (data is! Map<String, dynamic>) continue;
          // Envelope client_uuid is authoritative (same as the restore).
          final uuid = raw['client_uuid'];
          if (uuid is String && data['client_uuid'] is! String) {
            data['client_uuid'] = uuid;
          }
          switch (raw['entity']) {
            case 'trips':
              tripRows.add(data);
            case 'snapshots':
              snapRows.add(data);
            // v0.1.41+140: third restore-scope entity (SPEC §4).
            case 'trip_series':
              seriesRows.add(data);
            // v0.1.59+158: atlas entities (contract 3a6ca9ed…48faf) —
            // standalone, no trip linkage, no id maps.
            case 'atlas_snapshots':
              atlasRows.add(data);
            case 'atlas_reveals':
              revealRows.add(data);
            // v0.2.33+232: журнал замеров ёмкости.
            case 'soh_history':
              sohRows.add(data);
          }
        }
        // -- Pass 1: trips --
        for (final data in tripRows) {
          final r = await _applyPulledTrip(data);
          if (r == _PullApply.inserted) tIns++;
          if (r == _PullApply.updated) tUpd++;
          if (r == _PullApply.skippedOpen) tOpen++;
          if (r != _PullApply.skippedBad && r != _PullApply.skippedOpen) {
            mapDirty = true;
          }
        }
        // v0.2.27+226: _applyPulledTrip отметил принятые поездки
        // отправленными (и, если облако отстаёт по разделению, поставил
        // в список повторной отправки) — сохранить, пока страница цела.
        if (tripRows.isNotEmpty) {
          final pagePrefs = await SharedPreferences.getInstance();
          await pagePrefs.setString(
              _kPushedTripIds, jsonEncode(_pushedTripIds.toList()));
          await _saveRepushTripIds(pagePrefs);
        }
        // -- Pass 2: snapshots --
        for (final data in snapRows) {
          final a = await _applyPulledSnapshot(data);
          if (a == _SnapApply.inserted) sIns++;
          if (a == _SnapApply.relinked) sRel++;
        }
        // -- Pass 3: trip_series (v0.1.41+140) --
        for (final data in seriesRows) {
          if (await _applyPulledTripSeries(data)) srIns++;
        }
        if (seriesRows.isNotEmpty) await _db.relinkOrphanTripSeries();
        // -- Passes 4/5: atlas snapshots + reveals (v0.1.59+158) --
        for (final data in atlasRows) {
          if (await _applyPulledAtlasSnapshot(data)) aIns++;
        }
        for (final data in revealRows) {
          if (await _applyPulledAtlasReveal(data)) arIns++;
        }
        // -- Pass 6: soh_history (v0.2.33+232) --
        if (sohRows.isNotEmpty) {
          var sohIns = 0;
          for (final data in sohRows) {
            if (await _applyPulledSohHistory(data)) sohIns++;
          }
          await _afterSohApplied(sohIns);
        }
        final next = resp['next_since'];
        if (next is int && next > finalCursor) finalCursor = next;
        // Progress guard -- same shape as the restore loop.
        if (resp['has_more'] != true || next is! int || next <= since) {
          break;
        }
        since = next;
      }
      _pullCursor = finalCursor;
      _lastPullAt = DateTime.now();
      _lastPullError = null;
      _lastPullTrips = tIns;
      _lastPullTripsUpdated = tUpd;
      _lastPullSnaps = sIns;
      _lastPullAtlas = aIns;
      _lastPullReveals = arIns;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kPullCursor, _pullCursor);
      await prefs.setInt(_kPullLastAt, _lastPullAt!.millisecondsSinceEpoch);
      if (mapDirty) {
        await prefs.setString(_kPullTripMap, jsonEncode(_pullTripMap));
      }
      await _saveSnapWait(prefs);
      debugPrint('CloudSync: pull -- trips +$tIns (~$tUpd upd, '
          'open skipped $tOpen), '
          'snaps +$sIns (relinked $sRel), series +$srIns, '
          'atlas +$aIns/+$arIns, '
          'cursor=$_pullCursor');
    } on _EndpointNotDeployedException {
      // Server without S4 or vehicle unknown -- silent, not an error.
      return;
    } on _AccountGateException {
      // ── СКАЧИВАНИЕ БОЛЬШЕ НЕ ПРЯЧЕТ ОТКАЗ ПО АККАУНТУ. v0.2.2+201 ──
      //
      // Перехват ниже ловит всё подряд, чтобы помеха связи при
      // скачивании не красила состояние отправки. Правило верное, но
      // отказ по аккаунту — не помеха связи, а состояние, и он под это
      // правило попал по недосмотру.
      //
      // Последствие видел Друг 2 живьём 10.08: свайпом на главном
      // экране владелец запускает цикл, скачивание получает 403
      // «аккаунт приостановлен», отказ гасится здесь, цикл считает себя
      // удачным — и полоса на экране пропадает. То есть ровно то
      // действие, которым проверяют «всё ли в порядке», проблему и
      // прятало.
      //
      // Отпускаем наружу, к единственному месту разбора кодов в
      // `syncOnce`. Курсор при этом не двигается — он двигается только
      // в удачной ветке выше, а мы до неё не дошли.
      rethrow;
    } catch (e) {
      _lastPullError = e.toString();
      debugPrint('CloudSync: pull failed -- $e '
          '(cursor kept at $_pullCursor)');
    }
  }

  /// v0.1.37+136 (F3): apply one pulled trip row.
  ///
  /// uuid present locally: UPDATE only when incoming ended_at != null
  /// (finalize rule) -- open echo states are never mirrored; the phone
  /// receives the trip at close. The same rule doubles as the self-echo
  /// guard without any device_id knowledge: the phone's OWN open trip
  /// can't be regressed by its echo. A device_id "mine" test is
  /// explicitly rejected -- the canonical first-write-wins device_id
  /// stops matching the current identity after a re-pair. The update
  /// writes the companion MINUS identity: id is not in the companion at
  /// all, clientUuid is stripped via copyWith. Local snapshots.tripId
  /// references the local autoincrement id -- an update never moves it.
  ///
  /// uuid absent locally: insert. Null-uuid legacy rows: dedup by
  /// started_at plus distance_km as in the restore; insert-only, never
  /// update (finalize needs a uuid identity).
  ///
  /// v0.2.27+226 — ДВЕ ПРАВКИ.
  ///
  /// (1) Вставленная или обновлённая поездка отмечается отправленной:
  /// её строка теперь равна облачной. Без этого телефон отправлял
  /// принятые поездки обратно — 57 лишних сдвигов server_seq (1015–1072)
  /// на 0.2.20+219 (Друг 2, 06.11).
  ///
  /// (2) Облачная строка без `energy_split_model` не трогает столбцы
  /// разделения локальной строки — то же правило, что на сервере
  /// (разделение стирается, только когда модель пришла с пустыми
  /// частями). Раньше обновление писало строку целиком, и пустые поля
  /// облака стирали локальное разделение. Если локальное разделение
  /// есть, а в облаке его нет, поездка встаёт в список повторной
  /// отправки. Вставке и Restore это не нужно: вставка пишет в пустую
  /// строку, Restore существующие строки не обновляет.
  /// v0.2.31+230 — ПРИЁМ `deleted_at` ДЛЯ ПОЕЗДОК. Друг 2 ставит его у
  /// дублей (1011, 1012, 1210, 1211). Поездка ищется по client_uuid
  /// конверта и удаляется вместе с рядами (`trip_series`); её id уходит из
  /// множества отправленных и из списка повторной отправки (сохраняются
  /// сразу), связь в карте pull снимается. Не поездка или поездки нет —
  /// строка в лог, как раньше. Возвращает true, если карта pull менялась.
  Future<bool> _applyTripTombstone(
      Map<String, dynamic> raw, String path) async {
    final uuid = raw['client_uuid'];
    if (raw['entity'] != 'trips' || uuid is! String) {
      debugPrint('CloudSync: $path -- tombstone skipped '
          '(${raw['entity']}/$uuid)');
      return false;
    }
    final t = await _db.getTripByClientUuid(uuid);
    if (t == null) {
      debugPrint('CloudSync: $path -- tombstone for absent trip $uuid');
      return false;
    }
    await _db.deleteTripWithSeries(t.id, uuid);
    _pushedTripIds.remove(t.id);
    _repushTripIds.remove(t.id);
    _sentTripPrint.remove(t.id);
    final before = _pullTripMap.length;
    _pullTripMap.removeWhere((_, v) => v == t.id);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPushedTripIds, jsonEncode(_pushedTripIds.toList()));
    await _saveRepushTripIds(prefs);
    debugPrint('CloudSync: $path -- trip ${t.id} deleted by tombstone ($uuid)');
    notifyListeners();
    return _pullTripMap.length != before;
  }

  Future<_PullApply> _applyPulledTrip(Map<String, dynamic> data) async {
    final uuid = data['client_uuid'];
    final ctid = data['client_trip_id'];
    final dev = data['device_id'];
    void mapPut(int localId) {
      if (dev is String && ctid is int) {
        _pullTripMap['$dev:$ctid'] = localId;
      }
    }

    if (uuid is! String) {
      // Legacy identity -- same contract as restore/v1.
      final startedAtStr = data['started_at'];
      if (startedAtStr is! String) return _PullApply.skippedBad;
      final startedAt = DateTime.parse(startedAtStr).toLocal();
      final distanceKm = (data['distance_km'] as num?)?.toDouble();
      final query = _db.select(_db.trips)..limit(1);
      query.where((t) => t.startedAt.equals(startedAt));
      if (distanceKm != null) {
        query.where((t) => t.distanceKm.equals(distanceKm));
      } else {
        query.where((t) => t.distanceKm.isNull());
      }
      final legacy = await query.getSingleOrNull();
      if (legacy != null) {
        mapPut(legacy.id);
        return _PullApply.skippedExisting;
      }
      final newId =
          await _db.into(_db.trips).insert(_tripCompanionFromJson(data));
      mapPut(newId);
      _pushedTripIds.add(newId);
      return _PullApply.inserted;
    }
    final existing = await _db.getTripByClientUuid(uuid);
    if (existing == null) {
      // v0.2.44+243: открытая поездка другого устройства (голова шлёт её
      // во время езды) не вставляется: здесь она стала бы открытой
      // «своей», и закрытие сирот при старте опроса (connection.dart)
      // закрыло бы её по-своему. Придёт закрытой — вставится; её снимки
      // ждут в [_snapWait].
      if (data['ended_at'] == null) return _PullApply.skippedOpen;
      final newId =
          await _db.into(_db.trips).insert(_tripCompanionFromJson(data));
      mapPut(newId);
      _pushedTripIds.add(newId);
      await _relinkWaitingSnapshots(uuid, newId);
      return _PullApply.inserted;
    }
    mapPut(existing.id);
    if (data['ended_at'] == null) {
      // Open echo -- finalize rule: don't mirror.
      return _PullApply.skippedExisting;
    }
    var companion = _tripCompanionFromJson(data)
        .copyWith(clientUuid: const Value.absent());
    if (data['energy_split_model'] == null) {
      companion = companion.copyWith(
        energyMotionKwh: const Value.absent(),
        energyClimateKwh: const Value.absent(),
        energyOtherKwh: const Value.absent(),
        energyPackKwh: const Value.absent(),
        energySplitCoverage: const Value.absent(),
        energySplitModel: const Value.absent(),
      );
    }
    await (_db.update(_db.trips)
          ..where((t) => t.clientUuid.equals(uuid)))
        .write(companion);
    _pushedTripIds.add(existing.id);
    if (_splitMissingInCloud(existing, data)) _queueCloudBehind([existing.id]);
    return _PullApply.updated;
  }

  /// v0.1.37+136 (F3): apply one pulled snapshot row. Server-side
  /// snapshots are insert-only ingest -- uuid hit means skip, never
  /// update.
  /// v0.2.42+241: кроме одного — привязки к поездке ([_relinkPulledSnapshot]).
  Future<_SnapApply> _applyPulledSnapshot(Map<String, dynamic> data) async {
    final uuid = data['client_uuid'];
    if (uuid is String) {
      final existing = await _db.getSnapshotByClientUuid(uuid);
      if (existing != null) {
        return await _relinkPulledSnapshot(existing, data)
            ? _SnapApply.relinked
            : _SnapApply.skipped;
      }
    } else {
      // Legacy dedup by captured_at, as in the restore.
      final capturedAtStr = data['captured_at'];
      // v0.2.43+242: в +241 здесь осталось `return false` от прежнего
      // типа bool — сборка CI упала на этой строке.
      if (capturedAtStr is! String) return _SnapApply.skipped;
      final capturedAt = DateTime.parse(capturedAtStr).toLocal();
      final existing = await (_db.select(_db.snapshots)
            ..where((s) => s.capturedAt.equals(capturedAt))
            ..limit(1))
          .getSingleOrNull();
      if (existing != null) return _SnapApply.skipped;
    }
    final tripId = await _resolveSnapshotTripId(data);
    await _db.into(_db.snapshots)
        .insert(_snapshotCompanionFromJson(data, tripId: tripId));
    if (tripId == null) _noteSnapWait(data);
    return _SnapApply.inserted;
  }

  /// v0.2.42+241 — ПЕРЕПРИВЯЗКА СНИМКА. Снимок с этим client_uuid уже есть
  /// локально, но без поездки, а пришедшая строка указывает на известную
  /// поездку — снимок привязывается (Друг 2 29.11 перепривязал на сервере
  /// 47 снимков поездки 10525; на устройствах они лежали без поездки).
  /// Уже привязанный снимок не трогается. [pageMap] — как у
  /// [_resolveSnapshotTripId].
  Future<bool> _relinkPulledSnapshot(Snapshot existing, Map<String, dynamic> data,
      [Map<int, int>? pageMap]) async {
    if (existing.tripId != null) return false;
    final tripId = await _resolveSnapshotTripId(data, pageMap);
    if (tripId == null) {
      _noteSnapWait(data);
      return false;
    }
    await _db.setSnapshotTripId(existing.id, tripId);
    return true;
  }

  /// v0.2.42+241 — ПОЕЗДКА СНИМКА ИЗ ОБЛАКА, ОДНО МЕСТО для восстановления
  /// и обычного приёма. Точная пара «устройство + номер» верится сразу.
  /// Номер, найденный среди других устройств ([_resolvePullTripId]: шов
  /// перепривязки), а у строки без device_id — по карте страницы
  /// [pageMap], принимается, только если время снимка попадает в интервал
  /// поездки с допуском: после переустановки головы номера поездок разных
  /// устройств совпадают (26.11: 525). Иначе снимок остаётся без поездки.
  ///
  /// v0.2.46+245: допуск несимметричный, как на сервере (Друг 2, коммит
  /// ca8f541): до начала [_kSnapBeforeStart] 2 минуты, после конца
  /// [_kSnapAfterEnd] 10 минут. Поездка закрывается только через 10
  /// минут стоянки (`_kHalParkClose` в hal_telemetry_service.dart), и всё
  /// это время снимки идут под её номером. Когда закрытие вызвано началом
  /// зарядки, конец переносится назад, на момент остановки, и снимки
  /// стоянки до зарядки оказываются позже конца — до тех же 10 минут.
  /// С +243 допуск действует только для снимка без `trip_client_uuid`.
  static const Duration _kSnapBeforeStart = Duration(minutes: 2);
  static const Duration _kSnapAfterEnd = Duration(minutes: 10);

  Future<int?> _resolveSnapshotTripId(Map<String, dynamic> data,
      [Map<int, int>? pageMap]) async {
    // v0.2.44+243: uuid поездки (миграция 0024) — точная ссылка, первой и
    // без проверки времени. Поездки локально нет — снимок ждёт её
    // ([_noteSnapWait]), номер не подбирается.
    final tripUuid = data['trip_client_uuid'];
    if (tripUuid is String) {
      return (await _db.getTripByClientUuid(tripUuid))?.id;
    }
    final ctid = data['client_trip_id'];
    if (ctid is! int) return null;
    final dev = data['device_id'];
    if (dev is String) {
      final exact = _pullTripMap['$dev:$ctid'];
      if (exact != null) return exact;
    }
    final cand = _resolvePullTripId(data) ??
        (dev is String ? null : pageMap?[ctid]);
    if (cand == null) return null;
    final at = data['captured_at'];
    final trip = await _db.getTrip(cand);
    if (at is! String || trip == null) return null;
    final t = DateTime.parse(at).toLocal();
    final end = trip.endedAt ?? DateTime.now();
    if (t.isBefore(trip.startedAt.subtract(_kSnapBeforeStart)) ||
        t.isAfter(end.add(_kSnapAfterEnd))) {
      debugPrint('CloudSync: snapshot ctid=$ctid outside trip $cand '
          '(${trip.startedAt}..$end) — left without a trip');
      return null;
    }
    return cand;
  }

  /// v0.2.44+243: снимок без поездки, у которого есть `trip_client_uuid`,
  /// ждёт её вставки. Потолок [_kSnapWaitMax] — уходят самые старые
  /// записи (карта хранит порядок вставки). v0.2.45+244: ключ —
  /// client_uuid снимка; без него снимок не ждёт.
  void _noteSnapWait(Map<String, dynamic> data) {
    final tripUuid = data['trip_client_uuid'];
    final snapUuid = data['client_uuid'];
    if (tripUuid is! String || snapUuid is! String) return;
    _snapWait.remove(snapUuid);
    _snapWait[snapUuid] = tripUuid;
    while (_snapWait.length > _kSnapWaitMax) {
      _snapWait.remove(_snapWait.keys.first);
    }
    _snapWaitDirty = true;
  }

  /// v0.2.44+243: поездка [tripUuid] вставлена локально как [tripId] —
  /// ждущие её снимки привязываются. v0.2.45+244: снимок ищется по
  /// client_uuid и привязывается, только если он есть и всё ещё без
  /// поездки; запись из карты уходит в любом случае.
  Future<void> _relinkWaitingSnapshots(String tripUuid, int tripId) async {
    final uuids = [
      for (final e in _snapWait.entries)
        if (e.value == tripUuid) e.key,
    ];
    if (uuids.isEmpty) return;
    var linked = 0;
    for (final u in uuids) {
      final s = await _db.getSnapshotByClientUuid(u);
      if (s != null && s.tripId == null) {
        await _db.setSnapshotTripId(s.id, tripId);
        linked++;
      }
      _snapWait.remove(u);
    }
    _snapWaitDirty = true;
    debugPrint('CloudSync: $linked waiting snapshot(s) relinked '
        'to trip $tripId (waited ${uuids.length})');
  }

  Future<void> _saveSnapWait(SharedPreferences prefs) async {
    if (!_snapWaitDirty) return;
    await prefs.setString(_kPullSnapWait,
        jsonEncode(_snapWait));
    _snapWaitDirty = false;
  }

  /// v0.2.52+251: наибольший номер поездки машины по ответу сервера
  /// (`vehicle.max_client_trip_id` в device/me, поле Друга 2 от 22.12).
  int _floorFromMe = 0;

  /// Прежняя голова могла отправить больше, чем есть в принесённом архиве,
  /// — счётчик поднимается и без восстановления. Пока попытка идёт или
  /// начнётся сама, номер только запоминается: поднятый до вставки, он
  /// сдвинул бы номера восстановленных поездок. Учтёт его
  /// [_raiseTripIdFloor] в конце попытки, чем бы она ни кончилась.
  Future<void> _takeFloorFromMe(Object? raw) async {
    if (raw is! int || raw <= _floorFromMe) return;
    final was = _floorFromMe;
    _floorFromMe = raw;
    if (_restoreInProgress || _restoreRetries) return;
    try {
      await _raiseTripIdFloor(raw);
    } catch (e) {
      _floorFromMe = was;
      debugPrint('CloudSync: trip id floor from device/me not raised ($e)');
    }
  }

  /// v0.2.42+241: счётчик номеров поездок не ниже наибольшего
  /// client_trip_id машины, увиденного восстановлением (поездки и снимки
  /// всех устройств) — [AppDatabase.raiseTripIdFloor].
  ///
  /// v0.2.51+250: и при любом сбое ([_noteRestoreFailure]), и после смерти
  /// процесса ([_loadRestorePending]) — номер хранится постранично. Раньше
  /// сбой сети посреди страниц сюда не доходил, и новая поездка могла
  /// получить занятый номер (дефект 29.11, номер 525).
  Future<void> _raiseTripIdFloor(int maxCtid) async {
    final floor = maxCtid > _floorFromMe ? maxCtid : _floorFromMe;
    if (floor <= 0) return;
    await _db.raiseTripIdFloor(floor);
    debugPrint('CloudSync: trip id floor raised to $floor '
        '(max client_trip_id of the vehicle)');
  }

  /// v0.1.37+136 (F3): server trip reference to local trip id via the
  /// persistent map. Exact key "device:ctid" first. Re-pair seam: a
  /// snapshot pushed AFTER a re-pair (new device_id) referencing a trip
  /// pushed BEFORE (old device_id) misses the exact key -- fall back to
  /// a unique-ctid match; ambiguous (ctid seen from two or more
  /// devices) yields null (honest degradation, not corruption).
  int? _resolvePullTripId(Map<String, dynamic> data) {
    final ctid = data['client_trip_id'];
    if (ctid is! int) return null;
    final dev = data['device_id'];
    if (dev is String) {
      final exact = _pullTripMap['$dev:$ctid'];
      if (exact != null) return exact;
    }
    final suffix = ':$ctid';
    int? found;
    for (final e in _pullTripMap.entries) {
      if (!e.key.endsWith(suffix)) continue;
      if (found != null) return null; // ambiguous: 2+ devices share ctid
      found = e.value;
    }
    return found;
  }

  /// v0.1.65+164 (B1/B2/B3): restore via `/v2/sync/pull`, **applied page
  /// by page**.
  ///
  /// The +121 shape buffered every page of every entity into five lists
  /// and applied them in five passes AFTER the fetch loop finished. That
  /// made the whole restore atomic in the worst possible way: any fault
  /// between «fetched» and «applied» threw away everything. On 24–26.07
  /// it did exactly that three times running — a mid-body socket abort
  /// on page `since=16908` (see the ClientException note in _getJson)
  /// propagated out of this method and startRestore's catch-all
  /// discarded ~2500 buffered rows. The server had delivered them; the
  /// client dropped them.
  ///
  /// New shape — deliberately the SAME shape as [_syncPull], which has
  /// always applied per page and never lost a restore:
  ///   * page fetched → split into entity buckets → five passes on THAT
  ///     page → pull cursor persisted → next page;
  ///   * a fault costs one page, not the run;
  ///   * the persisted cursor means the next attempt resumes instead of
  ///     restarting at `since=0` and dying at the same fragile spot.
  ///
  /// `limit` is 200 here, not the 500 [_syncPull] uses: the restore is
  /// the one caller that pulls the whole history at once, and a 500-row
  /// body is precisely what the head unit's Wi-Fi could not hold open.
  ///
  /// Returns counters, or null when /v2/sync/pull is unusable on the
  /// FIRST page (since = 0). Null therefore still means «nothing has been
  /// applied yet»; there is no legacy v1 path left to fall back to, so
  /// the caller fails the restore. v0.2.51+250: once a page has landed —
  /// in this attempt or an earlier one — the endpoint going away is a
  /// temporary fault: it throws, and the restore continues later from
  /// [_restoreSince].
  ///
  /// v0.2.27+226: [restoredTripIds] — локальные id поездок, которые этот
  /// Restore вставил или нашёл в облаке; только они потом отмечаются
  /// отправленными. [splitBehindCloud] — найденные, у которых локально
  /// есть разделение, а облачная строка пришла без него.
  Future<(int, int, int, int)?> _tryRestoreViaSyncPullV2(
      Map<int, int> tripIdMap,
      Set<int> restoredTripIds,
      Set<int> splitBehindCloud) async {
    // v0.2.51+250: с первой не применённой страницы. Всё, что нужно от
    // применённых (номера поездок, отметки «отправлена», свои снимки),
    // сохраняется вместе с каждой страницей.
    var since = _restoreSince;
    var pages = 0;

    var tripsFetched = 0, ti = 0;
    var snapsFetched = 0, si = 0;
    var seriesFetched = 0, sri = 0;
    var atlasFetched = 0, ai = 0;
    var revealsFetched = 0, ari = 0;

    // v0.1.29+123: per-reason skip counters, itemized in the diag line.
    var tSkipUuid = 0, tSkipLegacy = 0, tSkipBad = 0;
    var tSkipOpen = 0; // v0.2.44+243
    var sSkipUuid = 0, sSkipLegacy = 0, sSkipBad = 0;
    // v0.2.42+241: перепривязанные снимки и наибольший client_trip_id машины.
    var sRelinked = 0;
    var maxCtid = _restoreMaxCtid;

    final prefs = await SharedPreferences.getInstance();

    CloudRestoreProgress snap(String phase) => CloudRestoreProgress(
          phase: phase,
          tripsFetched: tripsFetched,
          tripsInserted: ti,
          snapshotsFetched: snapsFetched,
          snapshotsInserted: si,
          seriesInserted: sri,
          atlasInserted: ai,
          revealsInserted: ari,
          pagesApplied: pages,
        );

    while (true) {
      if (_restoreCancelRequested || _restoreSuperseded) {
        _restoreStatus = CloudRestoreStatus.cancelled;
        _restoreProgress = snap('cancelled');
        notifyListeners();
        await _raiseTripIdFloor(maxCtid);
        return (tripsFetched, ti, snapsFetched, si);
      }

      Map<String, dynamic> resp;
      try {
        resp = await _getJson('/v2/sync/pull',
            query: {
              if (_vehicleId != null) 'vehicle': _vehicleId!,
              'since': '$since',
              'limit': '$_kRestorePullLimit',
            },
            v2Probe: true);
      } on _EndpointNotDeployedException {
        if (since > 0) {
          // Mid-run (this attempt or an earlier one): the server did serve
          // the pages before. v0.2.51+250: до этого цикл обрывался и
          // восстановление считалось удачным без остатка истории. Теперь
          // это временная недоступность: место запомнено, повтор придёт.
          throw const _RetryableException(404, '/v2/sync/pull went away');
        }
        debugPrint('CloudSync: /v2/sync/pull unusable '
            '(400/404/405), restore cannot proceed');
        return null;
      }

      if (_restoreSuperseded) continue; // выход — в начале цикла
      _restorePageSnaps.clear();

      // ── split this page ──
      final items = (resp['items'] as List?) ?? const [];
      final tripRows = <Map<String, dynamic>>[];
      final snapRows = <Map<String, dynamic>>[];
      final seriesRows = <Map<String, dynamic>>[];
      final atlasRows = <Map<String, dynamic>>[];
      final revealRows = <Map<String, dynamic>>[];
      final sohRows = <Map<String, dynamic>>[];
      for (final raw in items) {
        if (raw is! Map<String, dynamic>) continue;
        if (raw['deleted_at'] != null) {
          // v0.2.31+230: см. [_applyTripTombstone].
          await _applyTripTombstone(raw, 'restore');
          continue;
        }
        final data = raw['data'];
        if (data is! Map<String, dynamic>) continue;
        // The envelope's client_uuid is authoritative; copy it into the
        // row payload so the existing companion builders (+117) adopt it.
        final uuid = raw['client_uuid'];
        if (uuid is String && data['client_uuid'] is! String) {
          data['client_uuid'] = uuid;
        }
        switch (raw['entity']) {
          case 'trips':
            tripRows.add(data);
          case 'snapshots':
            snapRows.add(data);
          case 'trip_series':
            seriesRows.add(data);
          case 'atlas_snapshots':
            atlasRows.add(data);
          case 'atlas_reveals':
            revealRows.add(data);
          case 'soh_history':
            sohRows.add(data);
        }
      }
      tripsFetched += tripRows.length;
      snapsFetched += snapRows.length;
      seriesFetched += seriesRows.length;
      atlasFetched += atlasRows.length;
      revealsFetched += revealRows.length;

      // ── apply pass 1: trips ──
      // Trips before snapshots WITHIN the page, so a snapshot whose trip
      // arrived alongside it resolves locally; a snapshot whose trip sat
      // in an earlier page resolves through the persistent _pullTripMap.
      for (final data in tripRows) {
        final clientTripId = data['client_trip_id'];
        if (clientTripId is int && clientTripId > maxCtid) {
          maxCtid = clientTripId;
        }
        final uuid = data['client_uuid'];
        Trip? existing;
        if (uuid is String) {
          existing = await _db.getTripByClientUuid(uuid);
        }
        if (existing == null && uuid is! String) {
          // Null-uuid row (a device that never completed mapping): fall
          // back to the legacy identity — (started_at, distance_km).
          // This is about NULL-uuid rows, not the removed v1 path.
          final startedAtStr = data['started_at'];
          if (startedAtStr is! String) {
            tSkipBad++;
            continue;
          }
          final startedAt = DateTime.parse(startedAtStr).toLocal();
          final distanceKm = (data['distance_km'] as num?)?.toDouble();
          final query = _db.select(_db.trips)..limit(1);
          query.where((t) => t.startedAt.equals(startedAt));
          if (distanceKm != null) {
            query.where((t) => t.distanceKm.equals(distanceKm));
          } else {
            query.where((t) => t.distanceKm.isNull());
          }
          existing = await query.getSingleOrNull();
        }
        final dev = data['device_id'];
        if (existing != null) {
          if (uuid is String) {
            tSkipUuid++;
          } else {
            tSkipLegacy++;
          }
          if (clientTripId is int) tripIdMap[clientTripId] = existing.id;
          if (dev is String && clientTripId is int) {
            _pullTripMap['$dev:$clientTripId'] = existing.id;
          }
          restoredTripIds.add(existing.id);
          if (_splitMissingInCloud(existing, data)) {
            splitBehindCloud.add(existing.id);
          }
          continue;
        }
        // v0.2.44+243: открытая поездка из облака не вставляется — то же
        // правило, что у приёма ([_applyPulledTrip]). Номер выше уже учтён
        // для счётчика поездок.
        if (data['ended_at'] == null) {
          tSkipOpen++;
          continue;
        }
        final newLocalId =
            await _db.into(_db.trips).insert(_tripCompanionFromJson(data));
        if (uuid is String) await _relinkWaitingSnapshots(uuid, newLocalId);
        restoredTripIds.add(newLocalId);
        if (clientTripId is int) tripIdMap[clientTripId] = newLocalId;
        if (dev is String && clientTripId is int) {
          _pullTripMap['$dev:$clientTripId'] = newLocalId;
        }
        ti++;
      }

      // ── apply pass 2: snapshots ──
      for (final data in snapRows) {
        final snapCtid = data['client_trip_id'];
        if (snapCtid is int && snapCtid > maxCtid) maxCtid = snapCtid;
        final uuid = data['client_uuid'];
        if (uuid is String) {
          final existing = await _db.getSnapshotByClientUuid(uuid);
          if (existing != null) {
            sSkipUuid++;
            _restorePageSnaps.add(existing.id);
            if (await _relinkPulledSnapshot(existing, data, tripIdMap)) {
              sRelinked++;
            }
            continue;
          }
        } else {
          final capturedAtStr = data['captured_at'];
          if (capturedAtStr is! String) {
            sSkipBad++;
            continue;
          }
          final capturedAt = DateTime.parse(capturedAtStr).toLocal();
          final existing = await (_db.select(_db.snapshots)
                ..where((s) => s.capturedAt.equals(capturedAt))
                ..limit(1))
              .getSingleOrNull();
          if (existing != null) {
            sSkipLegacy++;
            _restorePageSnaps.add(existing.id);
            continue;
          }
        }
        // v0.2.42+241: точная пара «устройство + номер», иначе номер другого
        // устройства — только по времени снимка ([_resolveSnapshotTripId]).
        // Карта страницы по одному номеру больше не идёт первой: номера
        // разных устройств совпадают.
        final mappedTripId = await _resolveSnapshotTripId(data, tripIdMap);
        _restorePageSnaps.add(await _db
            .into(_db.snapshots)
            .insert(_snapshotCompanionFromJson(data, tripId: mappedTripId)));
        if (mappedTripId == null) _noteSnapWait(data);
        si++;
      }

      // ── apply pass 3: trip_series ──
      for (final data in seriesRows) {
        if (await _applyPulledTripSeries(data)) sri++;
      }
      if (seriesRows.isNotEmpty) await _db.relinkOrphanTripSeries();

      // ── apply passes 4/5: atlas snapshots + reveals ──
      for (final data in atlasRows) {
        if (await _applyPulledAtlasSnapshot(data)) ai++;
      }
      for (final data in revealRows) {
        if (await _applyPulledAtlasReveal(data)) ari++;
      }

      // ── apply pass 6: soh_history (v0.2.33+232) ──
      if (sohRows.isNotEmpty) {
        var sohIns = 0;
        for (final data in sohRows) {
          if (await _applyPulledSohHistory(data)) sohIns++;
        }
        await _afterSohApplied(sohIns);
      }

      pages++;
      if (_restoreSuperseded) continue; // место и отметки — уже не наши

      // ── B2: the page is IN Drift; only now move the cursor ──
      final next = resp['next_since'];
      if (next is int && next > _pullCursor) {
        _pullCursor = next;
        await prefs.setInt(_kPullCursor, _pullCursor);
      }
      await prefs.setString(_kPullTripMap, jsonEncode(_pullTripMap));
      await _saveSnapWait(prefs);
      await _markRestoredPushed(
          prefs, await _db.getAllTrips(), restoredTripIds, splitBehindCloud);
      await _noteLateSnapshots(prefs);
      _restoreMaxCtid = maxCtid;
      await prefs.setInt(_kRestoreMaxCtid, maxCtid);
      _restoreRetryN = 0;

      _restoreProgress = snap(pages == 1 ? 'trips' : 'snapshots');
      notifyListeners();

      // Progress guard: a non-advancing cursor must terminate the loop,
      // not spin it — has_more with a stale next_since would otherwise
      // re-pull the same page forever.
      if (resp['has_more'] != true || next is! int || next <= since) break;
      since = next;
      if (_restoreSuperseded) continue;
      // Последним: до этой строки страница при повторе пройдёт заново.
      // Строки узнаются по uuid, найденные снимки уходят из списка своих.
      _restoreSince = next;
      await prefs.setInt(_kRestoreSince, next);
    }

    await _raiseTripIdFloor(maxCtid);
    debugPrint('CloudSync: restore via /v2/sync/pull — $pages page(s), '
        'trips $tripsFetched/$ti new '
        '(skip uuid=$tSkipUuid legacy=$tSkipLegacy bad=$tSkipBad '
        'open=$tSkipOpen), '
        'snapshots $snapsFetched/$si new '
        '(skip uuid=$sSkipUuid legacy=$sSkipLegacy bad=$sSkipBad, '
        'relinked=$sRelinked), '
        'series $seriesFetched/$sri applied, '
        'atlas $atlasFetched/$ai + $revealsFetched/$ari applied');

    _restoreProgress = snap('done');
    return (tripsFetched, ti, snapsFetched, si);
  }

  /// Курсоры отправки и водяные знаки uuid — за последние локальные
  /// строки. Зовут успешное восстановление и владелец, включивший отправку
  /// после неисправимой ошибки.
  Future<void> _advancePastRestored(SharedPreferences prefs) async {
    // Свои снимки, появившиеся после последней страницы: курсор ниже
    // встанет и за ними.
    await _noteLateSnapshots(prefs);
    // ── Cursor advancement ──
    // After restore, push cursors must skip everything currently
    // in Drift, including (a) newly inserted restored rows and
    // (b) any pre-existing rows that were on this device before
    // Restore. Otherwise the next push would replay them under
    // the restored identity, and the server would dedupe most
    // (old_device_id, client_*_id) collisions silently.
    final allTrips = await _db.getAllTrips();
    final maxTripId = allTrips.isEmpty
        ? 0
        : allTrips.map((t) => t.id).reduce((a, b) => a > b ? a : b);
    // v0.1.49+148: MAX(id) directly. The old getRecentSnapshots(limit:1)
    // proxy picked the row with the newest captured_at — a live HAL
    // snapshot written mid-restore (the HAL writer runs outside the +126
    // barrier) owns that with a mid-range id, so the cursor/watermark
    // stopped UNDER the restored tail (19.07: wm 1105 of 1865 → 760
    // uuid-mapping conflicts + a re-push window).
    final maxSnapId = await _db.maxSnapshotId();
    _cursorTrip = maxTripId;
    _cursorSnapshot = maxSnapId;
    await prefs.setInt(_kCursorTrip, _cursorTrip);
    await prefs.setInt(_kCursorSnapshot, _cursorSnapshot);

    // v0.1.29+123: advance the uuid-mapping watermarks too, mirroring
    // the push-cursor advancement above. Restored rows are already
    // uuid-known to the server (the pull delivered them BY uuid) —
    // mapping them again under their NEW local Drift ids is exactly
    // what produced the field conflicts (2026-07-04: trips=50,
    // snapshots=13; 2026-07-05 fresh-install restore: trips=50,
    // snapshots=873+315): after any restore, local autoincrement id ≠
    // original client_*_id, so the mapping POST pairs a server
    // client_id with a uuid belonging to a DIFFERENT row →
    // first-write-wins conflict on every restored row. Entities the
    // restore never touches (sweeps/livelogs/canmonitor) keep their
    // watermarks — their local ids didn't shift. Sits in the common
    // success block, which since +165 is the only path there is.
    _uuidMapWm['trips'] = maxTripId;
    _uuidMapWm['snapshots'] = maxSnapId;
    await prefs.setInt('${_kUuidMapWmPrefix}trips', maxTripId);
    await prefs.setInt('${_kUuidMapWmPrefix}snapshots', maxSnapId);
  }

  /// Поездки, пришедшие из облака, отмечаются отправленными.
  ///
  /// v0.1.29+20: restored trips with endedAt != null are already on the
  /// server (the restore loop fetched them from there) and would be
  /// duplicates if re-pushed. Trips with endedAt == null are the
  /// half-finalized ones we WANT to re-push once the client recomputes
  /// aggregates; leaving them out of the set ensures that.
  ///
  /// v0.2.27+226: только поездки, которые этот Restore вставил или нашёл в
  /// облаке. Раньше отмечались ВСЕ локальные закрытые, и локальная поездка,
  /// которой в облаке нет, не уходила никогда. Restore не сдвигает id
  /// существующих строк, поэтому список повторной отправки остаётся как
  /// есть — его очистка в +225 и сорвала отправку разделения после
  /// спаривания (диагноз 06.11). Найденные поездки, чьё разделение облако
  /// не знает, встают в список.
  ///
  /// v0.2.51+250: на каждой странице. До этого сбой посреди страниц терял
  /// все отметки, и после включения уходила вся история.
  Future<void> _markRestoredPushed(
      SharedPreferences prefs,
      List<Trip> allTrips,
      Set<int> restoredTripIds,
      Set<int> splitBehindCloud) async {
    if (restoredTripIds.isEmpty) return;
    for (final t in allTrips) {
      if (t.endedAt != null && restoredTripIds.contains(t.id)) {
        _pushedTripIds.add(t.id);
      }
    }
    await prefs.setString(_kPushedTripIds,
        jsonEncode(_pushedTripIds.toList()));
    if (splitBehindCloud.isNotEmpty) {
      _queueCloudBehind(splitBehindCloud);
      await _saveRepushTripIds(prefs);
      debugPrint('CloudSync: restore — ${splitBehindCloud.length} trip(s) '
          'with energy split missing in the cloud queued for re-send '
          '(re-send list ${_repushTripIds.length})');
    }
    // Отмеченное сохранено; следующая страница начинает со своих.
    restoredTripIds.clear();
    splitBehindCloud.clear();
  }

  Future<void> startRestore({required String oldClientToken}) async {
    // Одна попытка за раз: пока первая ждёт идущую отправку, isRestoring
    // ещё false. Спаривание за это время её поколением отменит, и по
    // новому токену пойдёт следующая ([_resumeIfSuperseded]).
    if (isRestoring || _restoreInProgress) return;
    _restoreRetryTimer?.cancel();
    _restoreLastTry = Stopwatch()..start();

    // v0.1.29+126: raise the restore barrier FIRST — syncOnce refuses
    // to start while it is up (see the guard there). Cleared on every
    // exit path (two early error returns + the finally).
    _restoreInProgress = true;
    _restoreRunGen = _restoreGen;

    // …and wait out any syncOnce already in flight, bounded: pushes
    // racing a half-restored DB under mixed identity/cursors are
    // exactly what minted the 2026-07-05 duplicate layer (254 rows).
    var waitedMs = 0;
    while (_syncInProgress && waitedMs < 30000) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      waitedMs += 250;
    }
    if (_syncInProgress) {
      debugPrint('CloudSync: restore barrier — in-flight sync still '
          'running after ${waitedMs}ms, proceeding anyway');
    } else if (waitedMs > 0) {
      debugPrint(
          'CloudSync: restore barrier — waited ${waitedMs}ms for sync');
    }

    _restoreCancelRequested = false;
    _restoreStatus = CloudRestoreStatus.preflight;
    _restoreError = null;
    if (!_restorePending) _restoreIssue = null;
    _restoreProgress = const CloudRestoreProgress(phase: 'trips');
    notifyListeners();

    final trimmed = oldClientToken.trim();
    final String newDeviceId;
    try {
      newDeviceId = await probeRestoreToken(trimmed);
      if (_restoreSuperseded) throw const _RestoreSuperseded();
    } catch (e) {
      await _noteRestoreFailure(e, trimmed);
      _restoreInProgress = false; // v0.1.29+126: drop the barrier
      _resumeIfSuperseded();
      notifyListeners();
      return;
    }

    // Probe succeeded. Atomically replace credentials before entering
    // the fetch loop, so a 401 inside _getJson can't happen mid-page
    // with stale state.
    try {
      await _secureStorage.write(key: _kTokenKey, value: trimmed);
      // Поколение растёт ДО записи или удаления токена (спаривание,
      // регистрация, отключение): их запись идёт после нашей и остаётся.
      if (_restoreSuperseded) throw const _RestoreSuperseded();
    } catch (e) {
      await _noteRestoreFailure('Secure storage write failed: $e', trimmed);
      _restoreInProgress = false; // v0.1.29+126: drop the barrier
      _resumeIfSuperseded();
      notifyListeners();
      return;
    }
    _clientToken = trimmed;
    _deviceId = newDeviceId;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDeviceId, newDeviceId);
    _consecutiveAuthFailures = 0;
    _announceClientToken('restore');
    // v0.2.51+250: тот же токен — продолжение с места остановки; другой
    // или первое восстановление — с начала.
    if (!_restorePending || _restoreToken != trimmed) {
      await _markRestorePending(trimmed);
      _restoreRunGen = _restoreGen;
    }

    _restoreStatus = CloudRestoreStatus.fetching;
    notifyListeners();

    // Pause periodic push while pull is in flight — avoids racing
    // a (now stale-cursor) push against the pull. Restart at end if
    // _enabled is true (see finally block).
    _periodicTimer?.cancel();
    _heartbeatTimer?.cancel();

    final tripIdMap = <int, int>{}; // serverClientTripId → newLocalId
    // v0.2.27+226: см. _tryRestoreViaSyncPullV2.
    final restoredTripIds = <int>{};
    final splitBehindCloud = <int>{};

    try {
      // ── v0.1.29+121 (C5) → v0.1.66+165: restore goes through
      // /v2/sync/pull and ONLY through it.
      //
      // The legacy v1 fallback (two GET loops over /v1/data/trips and
      // /v1/data/snapshots) is gone. It existed for one stated reason:
      // «/v2/sync/pull 400s when `vehicle` is unknown to this client».
      // Друг 2 confirmed 27.07 that the server never does this — the
      // vehicle is derived from the device token and the `vehicle`
      // query param will never become mandatory. So the fallback
      // could no longer help, only harm: it restores trips and
      // snapshots but knows nothing of the atlas or trip_series, and
      // would have silently substituted a truncated restore for a
      // full one — exactly the failure mode +164 was built to end.
      final v2 = await _tryRestoreViaSyncPullV2(
          tripIdMap, restoredTripIds, splitBehindCloud);
      if (_restoreSuperseded) {
        _restoreStatus = CloudRestoreStatus.idle;
        return;
      }
      if (_restoreStatus == CloudRestoreStatus.cancelled) {
        await _saveRestoreIssue(CloudRestoreIssue.cancelled);
        return;
      }
      if (v2 == null) {
        // Unusable on the FIRST page (mid-run losses throw and are
        // retried — see the page loop). Nothing to restore
        // from, and staying silent would look like an empty cloud.
        _restoreError = 'Server does not serve /v2/sync/pull';
        _restoreStatus = CloudRestoreStatus.error;
        await _saveRestoreIssue(CloudRestoreIssue.failed);
        notifyListeners();
        return;
      }

      // Отметки «отправлена» и список повторной отправки уже сохранены
      // постранично ([_markRestoredPushed]).
      await _advancePastRestored(prefs);

      _restoreStatus = CloudRestoreStatus.done;
      // v0.1.65+164 (B4) → +165: the v2 path filled _restoreProgress
      // with the full counter set (series/atlas/reveals/pages) page by
      // page. The +164 rebuild-from-locals branch belonged to the
      // legacy v1 path and died with it — v2 is the only path now, so
      // the counters are simply carried over.
      {
        _restoreProgress = CloudRestoreProgress(
          phase: 'done',
          tripsFetched: _restoreProgress.tripsFetched,
          tripsInserted: _restoreProgress.tripsInserted,
          snapshotsFetched: _restoreProgress.snapshotsFetched,
          snapshotsInserted: _restoreProgress.snapshotsInserted,
          seriesInserted: _restoreProgress.seriesInserted,
          atlasInserted: _restoreProgress.atlasInserted,
          revealsInserted: _restoreProgress.revealsInserted,
          pagesApplied: _restoreProgress.pagesApplied,
        );
      }
      _lastRestoreAt = DateTime.now();
      await prefs.setInt(
          _kLastRestoreAt, _lastRestoreAt!.millisecondsSinceEpoch);

      // v0.1.65+164 (B5): PERSIST the outcome, don't just log it.
      //
      // The plan said «провести строку результата через AppDiagLog» —
      // checked, and the premise was wrong: AppDiagLog.install()
      // (main.dart:27) swaps the global debugPrint, so every
      // debugPrint in this file is ALREADY in the ring. The real gap
      // is that the ring is per-process: a restore that ran on a
      // previous launch leaves nothing behind, which is exactly why
      // the 26.07 export had no restore line. Error and timestamp
      // already survive (since +250 the reason: _kRestorePending); the
      // success counters did not. Now they do, and the diag dump
      // reads them (B6).
      final p = _restoreProgress;
      _lastRestoreSummary = p.isEmpty
          ? 'nothing restored (${p.pagesApplied} page(s), '
              'fetched ${p.tripsFetched}t/${p.snapshotsFetched}s)'
          : 'pages=${p.pagesApplied} trips=${p.tripsInserted}/'
              '${p.tripsFetched} snaps=${p.snapshotsInserted}/'
              '${p.snapshotsFetched} series=${p.seriesInserted} '
              'atlas=${p.atlasInserted} reveals=${p.revealsInserted}';
      await prefs.setString(_kLastRestoreSummary, _lastRestoreSummary!);
      debugPrint('CloudSync: restore done — $_lastRestoreSummary');

      // v0.1.29+18: head-unit reinstall path — Restore was the
      // entry point from a disconnected state (no prior Setup),
      // so _enabled is still false and periodic sync wouldn't
      // start. Flip it on; matches the post-Setup behaviour. If
      // restore ran from an already-registered state (rare —
      // someone wanting to merge histories), _enabled was true
      // anyway and this is a no-op write.
      //
      // v0.2.51+250: пока шла эта попытка, владелец мог спариться заново
      // или отключиться — тогда включать нечего (см. finally). Сначала
      // «включено», потом снятие отметки: смерть процесса между ними
      // повторит последнюю страницу, а не оставит всё выключенным.
      if (!_restoreSuperseded) {
        _enabled = true;
        await prefs.setBool(_kEnabled, true);
        await _clearRestorePending(prefs);
      }
      _lastError = null;
      await prefs.remove(_kLastError);
      _recomputeStatus();
    } catch (e) {
      if (!_restoreSuperseded) {
        // Страница могла примениться наполовину: её строки — из облака.
        try {
          await _markRestoredPushed(
              prefs, await _db.getAllTrips(), restoredTripIds, splitBehindCloud);
          await _noteLateSnapshots(prefs);
        } catch (e2) {
          debugPrint('CloudSync: partial page marks not saved ($e2)');
        }
      }
      await _noteRestoreFailure(e, trimmed);
    } finally {
      // v0.1.29+126: drop the barrier BEFORE restarting the timers —
      // the immediate syncOnce kicked by _restartTimers below is the
      // deliberate post-restore sync, now safe: cursors and uuid-map
      // watermarks are already advanced.
      _restoreInProgress = false;
      _restoreCancelRequested = false;
      // v0.2.52+251: номер из device/me, пришедший во время попытки.
      await _raiseFloorSafely();
      // v0.1.29+18: was `wasEnabled && isRegistered` — after the
      // success-path `_enabled = true` flip above, this is now the
      // same condition used everywhere else (`isRegistered && _enabled`).
      // On error / cancel _enabled is false (_markRestorePending), so
      // the push timers stay off until the restore is finished.
      if (isRegistered && _enabled) {
        _restartTimers();
      }
      _resumeIfSuperseded();
      await _recomputeStats();
      notifyListeners();
    }
  }

  /// v0.1.29+18: request cancellation of an in-flight restore. The
  /// fetch loops check the flag between pages and exit cleanly.
  /// Already-inserted rows are preserved (idempotent dedup makes
  /// resume on the next Restore press safe).
  void cancelRestore() {
    if (!isRestoring) return;
    _restoreCancelRequested = true;
    notifyListeners();
  }

  /// v0.1.29+18: focused GET-with-retries helper. Smaller than
  /// _postIngest because read endpoints have a tighter error surface
  /// (no samples_disabled 403, no already_revoked 409), but follows
  /// the same 401 / 408 / 429 / 5xx semantics from CLIENT_API.md §8.
  /// Reuses _retryBackoff and _consecutiveAuthFailures for spec
  /// consistency with the push side.
  Future<Map<String, dynamic>> _getJson(
    String path, {
    Map<String, String>? query,
    // v0.1.29+121 (C5): opt-in — treat 400/404/405 as "v2 endpoint
    // unusable" (_EndpointNotDeployedException) instead of a permanent
    // error.
    //
    // v0.1.66+165: the original justification for including 400 was
    // «/v2/sync/pull 400s when the required `vehicle` param is unknown
    // to this client». That is FALSE — Друг 2 confirmed 27.07 that the
    // vehicle is derived from the device token and a device-token pull
    // without `vehicle` is never rejected. 400 nevertheless STAYS in
    // the triple (owner's ruling 27.07): the other caller is the
    // incremental pull in syncOnce, which swallows this exception
    // silently, and narrowing the code there is a change to a path
    // outside this patch's frozen scope. Revisit together with that
    // path, not before.
    bool v2Probe = false,
  }) async {
    final token = _clientToken;
    if (token == null) {
      throw const _AuthException();
    }
    final uri = Uri.parse('$_baseUrl$path').replace(queryParameters: query);
    final headers = {'Authorization': 'Bearer $token'};

    var attempt = 0;
    while (true) {
      attempt++;
      http.Response resp;
      try {
        resp = await _http
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 30));
      } on TimeoutException {
        final delay = _retryBackoff[attempt - 1];
        if (delay == null) {
          throw const _RetryableException(408, 'client timeout');
        }
        await _sleep(delay);
        continue;
      } on SocketException {
        final delay = _retryBackoff[attempt - 1];
        if (delay == null) rethrow;
        await _sleep(delay);
        continue;
      } on http.ClientException catch (e) {
        // v0.1.65+164 (B0): THE root cause of the 24–26.07 restore
        // failures. `package:http` wraps a socket torn down WHILE THE
        // RESPONSE BODY IS BEING READ into ClientException, not
        // SocketException — and ClientException was caught nowhere in
        // lib/. On the head unit's flaky Wi-Fi a 500-row /v2/sync/pull
        // page reliably produced
        //   ClientException: Software caused connection abort,
        //   uri=…/v2/sync/pull?since=16908&limit=500
        // which propagated straight through _tryRestoreViaSyncPullV2
        // (no try around its page loop) into startRestore's catch-all,
        // discarding every buffered row. Same backoff ladder as
        // SocketException: this is a transient transport fault, not a
        // protocol error.
        final delay = _retryBackoff[attempt - 1];
        if (delay == null) rethrow;
        debugPrint('CloudSync: transport abort on $path attempt '
            '$attempt (${e.message}) — retrying in ${delay.inSeconds}s');
        await _sleep(delay);
        continue;
      }

      final code = resp.statusCode;
      if (code >= 200 && code < 300) {
        if (_consecutiveAuthFailures > 0) {
          _consecutiveAuthFailures = 0;
        }
        if (resp.body.isEmpty) return const {};
        try {
          final decoded = jsonDecode(resp.body);
          if (decoded is Map<String, dynamic>) return decoded;
          throw _BridgeException(
              'Unexpected JSON shape from $path: '
              '${_briefBody(resp.body)}');
        } on FormatException {
          throw _BridgeException(
              'Malformed JSON from $path: ${_briefBody(resp.body)}');
        }
      }
      if (code == 401) {
        _consecutiveAuthFailures++;
        if (_consecutiveAuthFailures >= 3) {
          throw const _AuthException();
        }
        throw _TransientAuthException(_consecutiveAuthFailures);
      }
      // 408 / 429 / 5xx → retry with backoff (same schedule as push).
      if (code == 408 || code == 429 || code >= 500) {
        final delay =
            _retryAfterDelay(resp) ?? _retryBackoff[attempt - 1];
        if (delay == null) {
          throw _RetryableException(code, _briefBody(resp.body));
        }
        await _sleep(delay);
        continue;
      }
      // v0.1.29+121 (C5): see the v2Probe doc on the signature. NOTE for
      // future edits: this anchor comment also exists in _postIngest — the
      // +117 incident put a branch in the wrong method through it. This one
      // belongs HERE (the v2Probe parameter is on _getJson).
      if (v2Probe && (code == 400 || code == 404 || code == 405)) {
        throw const _EndpointNotDeployedException();
      }
      // v0.1.34+133: data-plane approval gate (server SPEC §2) on the
      // pull/restore path. Recognized BEFORE the permanent-4xx collapse.
      if (code == 403) {
        final errCode = _parseErrorCode(resp.body);
        // v0.1.98+197: список расширен двумя кодами контракта v1.3.
        // Держим СПИСКОМ, а не «любой account_*»: незнакомый код обязан
        // остаться ошибкой, иначе мы молча проглотим состояние, которого
        // не понимаем. Оба места правятся вместе — их два, по одному на
        // путь запроса, и разойтись им нельзя (гейт CB2).
        if (errCode == 'account_pending' ||
            errCode == 'account_rejected' ||
            errCode == 'account_blocked' ||
            errCode == 'account_suspended' ||
            errCode == 'account_deletion_pending') {
          throw _AccountGateException(errCode!);
        }
      }
      // 400 / 403 / 404 / 409 / other 4xx → permanent client error.
      throw _BridgeException(
          'HTTP $code on $path: ${_briefBody(resp.body)}');
    }
  }

  /// v0.2.55+254: один запрос раздела паспорта (CLIENT_API.md 4.5).
  ///
  /// Без повторов: за ответом следит человек, он и повторит (v0.2.58+257:
  /// у [tariff], который ходит этим же запросом, — следующий цикл). Счётчик 401
  /// и состояние обмена не трогает. Ошибка — код сервера, `no_connection`
  /// или `http_<код>`.
  Future<({Map<String, dynamic> body, String? error})> passportCall(
    String method,
    String path, {
    Map<String, Object?>? json,
  }) async {
    const none = <String, dynamic>{};
    final token = _clientToken;
    if (token == null) return (body: none, error: 'http_401');
    final req = http.Request(method, Uri.parse('$_baseUrl$path'))
      ..headers['Authorization'] = 'Bearer $token';
    if (json != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(json);
    }
    final http.Response resp;
    try {
      resp = await _http
          .send(req)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 25));
    } on TimeoutException {
      return (body: none, error: 'no_connection');
    } on SocketException {
      return (body: none, error: 'no_connection');
    } on http.ClientException {
      return (body: none, error: 'no_connection');
    }
    final code = resp.statusCode;
    if (code < 200 || code >= 300) {
      return (
        body: none,
        error: _parseErrorCode(resp.body) ?? 'http_$code',
      );
    }
    if (resp.body.isEmpty) return (body: none, error: null);
    final decoded = jsonDecode(resp.body);
    return (body: decoded is Map<String, dynamic> ? decoded : none, error: null);
  }

  /// v0.1.29+18: build TripsCompanion from a server-returned JSON
  /// item. Server JSON shape mirrors the POST upload shape
  /// (snake_case) per CLIENT_API.md §3.1. Defensively typed —
  /// missing or wrong-typed fields fall through to null / 0.
  TripsCompanion _tripCompanionFromJson(Map<String, dynamic> j) {
    DateTime parseDt(Object? v) =>
        v is String ? DateTime.parse(v).toLocal() : DateTime.now();
    Value<DateTime?> parseDtN(Object? v) => v is String
        ? Value(DateTime.parse(v).toLocal())
        : const Value(null);
    Value<double?> parseRealN(Object? v) =>
        v is num ? Value(v.toDouble()) : const Value(null);
    Value<int?> parseIntN(Object? v) =>
        v is int ? Value(v) : const Value(null);
    Value<String?> parseStrN(Object? v) =>
        v is String ? Value(v) : const Value(null);
    return TripsCompanion(
      startedAt: Value(parseDt(j['started_at'])),
      endedAt: parseDtN(j['ended_at']),
      startSoc: parseRealN(j['start_soc']),
      endSoc: parseRealN(j['end_soc']),
      startOdometer: parseRealN(j['start_odometer']),
      endOdometer: parseRealN(j['end_odometer']),
      sampleCount: j['sample_count'] is int
          ? Value(j['sample_count'] as int)
          : const Value(0),
      notes: parseStrN(j['notes']),
      distanceKm: parseRealN(j['distance_km']),
      energyUsedKwh: parseRealN(j['energy_used_kwh']),
      avgConsumptionKwh100km: parseRealN(j['avg_consumption_kwh_100km']),
      minBatteryTempC: parseRealN(j['min_battery_temp_c']),
      maxBatteryTempC: parseRealN(j['max_battery_temp_c']),
      maxCellSpreadMv: parseRealN(j['max_cell_spread_mv']),
      minSoc: parseRealN(j['min_soc']),
      maxSoc: parseRealN(j['max_soc']),
      peakSpeedKmh: parseRealN(j['peak_speed_kmh']),
      peakPowerKw: parseRealN(j['peak_power_kw']),
      peakRegenKw: parseRealN(j['peak_regen_kw']),
      regenEnergyKwh: parseRealN(j['regen_energy_kwh']),
      avgMovingSpeedKmh: parseRealN(j['avg_moving_speed_kmh']),
      movingSeconds: parseIntN(j['moving_seconds']),
      idleSeconds: parseIntN(j['idle_seconds']),
      energyFromSocKwh: parseRealN(j['energy_from_soc_kwh']),
      // v0.2.23+222: разделение энергии возвращается с Restore (Друг 2 §4).
      energyMotionKwh: parseRealN(j['energy_motion_kwh']),
      energyClimateKwh: parseRealN(j['energy_climate_kwh']),
      energyOtherKwh: parseRealN(j['energy_other_kwh']),
      energyPackKwh: parseRealN(j['energy_pack_kwh']),
      energySplitCoverage: parseRealN(j['energy_split_coverage']),
      energySplitModel: parseStrN(j['energy_split_model']),
      // v0.1.29+37: server stores extra as jsonb (object). Re-encode to
      // the local string column. This is the whole point — on a restore
      // after a wipe, the speed histogram comes back so the Speed
      // Distribution chart renders even though raw samples are gone.
      extra: _encodeExtraOrAbsent(j['extra']),
      // v0.1.29+117 (C1): adopt the server's uuid when the pull payload
      // carries one (S4+ servers will); otherwise mint one locally, stamped
      // from the row's own started_at so historical ordering survives.
      // Without this, restored rows would be uuid-less while the mapping
      // watermarks may already be past them.
      clientUuid: j['client_uuid'] is String
          ? Value(j['client_uuid'] as String)
          : Value(uuidV7(time: parseDt(j['started_at']))),
    );
  }

  /// v0.1.29+37: server's jsonb extra (a Map/List) → local string column.
  /// Absent value leaves the column untouched; anything present is
  /// re-serialized verbatim.
  Value<String?> _encodeExtraOrAbsent(dynamic serverExtra) {
    if (serverExtra == null) return const Value.absent();
    try {
      return Value(jsonEncode(serverExtra));
    } catch (_) {
      return const Value.absent();
    }
  }

  /// v0.1.29+18: build SnapshotsCompanion from a server JSON item.
  /// tripId is supplied externally — the server's client_trip_id
  /// references the OLD device's autoincrement, which the caller
  /// has already remapped to a fresh local id via tripIdMap.
  SnapshotsCompanion _snapshotCompanionFromJson(
    Map<String, dynamic> j, {
    int? tripId,
  }) {
    DateTime parseDt(Object? v) =>
        v is String ? DateTime.parse(v).toLocal() : DateTime.now();
    Value<double?> parseRealN(Object? v) =>
        v is num ? Value(v.toDouble()) : const Value(null);
    Value<int?> parseIntN(Object? v) =>
        v is int ? Value(v) : const Value(null);
    Value<bool?> parseBoolN(Object? v) =>
        v is bool ? Value(v) : const Value(null);
    return SnapshotsCompanion(
      capturedAt: Value(parseDt(j['captured_at'])),
      soc: parseRealN(j['soc']),
      soh: parseRealN(j['soh']),
      batteryTempC: parseRealN(j['battery_temp_c']),
      cellVoltageMin: parseRealN(j['cell_voltage_min']),
      cellVoltageMax: parseRealN(j['cell_voltage_max']),
      cellSpread: parseRealN(j['cell_spread']),
      odometer: parseRealN(j['odometer']),
      tripId: Value(tripId),
      packVoltageV: parseRealN(j['pack_voltage_v']),
      hvBusV: parseRealN(j['hv_bus_v']),
      gear: parseIntN(j['gear']),
      pawlEngaged: parseBoolN(j['pawl_engaged']),
      isCharging: parseBoolN(j['is_charging']),
      chargingPowerKw: parseRealN(j['charging_power_kw']),
      cycleCount: parseIntN(j['cycle_count']),
      // v0.1.29+117 (C1): same uuid adoption/minting as the trip companion.
      clientUuid: j['client_uuid'] is String
          ? Value(j['client_uuid'] as String)
          : Value(uuidV7(time: parseDt(j['captured_at']))),
    );
  }

  // ─── HTTP wrapper ───────────────────────────────────────────────

  /// v0.1.29+9: backoff schedule from CLIENT_API.md §8 for retryable
  /// errors (408/429/5xx). Five entries → up to four retries before
  /// giving up; the final entry of `null` is the sentinel for "no
  /// more sleeping, give up now". The first attempt does not consume
  /// a slot — slot N is the sleep BEFORE attempt N+1.
  ///
  /// Total worst-case wall time per call: 5 + 15 + 45 + 120 = 185 s
  /// of sleeps plus 5 × (request RTT, capped at 30 s timeout each) =
  /// up to ~5 minutes. The next periodic tick (1 min) won't fire
  /// while syncOnce is in flight (the in-progress guard at line ~498
  /// blocks it), so this is safe — we won't pile up requests.
  static const List<Duration?> _retryBackoff = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 45),
    Duration(seconds: 120),
    null, // give up
  ];

  Future<Map<String, dynamic>> _postIngest(
      String path, Map<String, dynamic> body,
      {bool tolerateNotDeployed = false}) async {
    final token = _clientToken;
    if (token == null) {
      throw const _AuthException();
    }
    final uri = Uri.parse('$_baseUrl$path');
    final encodedBody = jsonEncode(body);
    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };

    int attempt = 0;
    while (true) {
      attempt++;
      http.Response resp;
      try {
        resp = await _http
            .post(uri, headers: headers, body: encodedBody)
            .timeout(const Duration(seconds: 30));
      } on TimeoutException {
        // Treat client-side timeout like 408: retryable per CLIENT_API
        // §8 (408/429/5xx → backoff 5/15/45/120s).
        final delay = _retryBackoff[attempt - 1];
        if (delay == null) {
          throw const _RetryableException(408, 'client timeout');
        }
        debugPrint('CloudSync: timeout on $path attempt $attempt, '
            'sleeping ${delay.inSeconds}s');
        await Future<void>.delayed(delay);
        continue;
      } on SocketException catch (e) {
        // Same treatment — transient network error, backoff and retry.
        final delay = _retryBackoff[attempt - 1];
        if (delay == null) {
          // Bubble up to syncOnce, which will catch SocketException
          // separately and mark the error without wiping the token.
          rethrow;
        }
        debugPrint(
            'CloudSync: network error on $path attempt $attempt: ${e.message}, '
            'sleeping ${delay.inSeconds}s');
        await Future<void>.delayed(delay);
        continue;
      } on http.ClientException catch (e) {
        // v0.1.65+164 (B0): the push half of the same hole — see the
        // long note in _getJson. Small bodies made this rare on the
        // push path, but the hole is identical: a mid-flight socket
        // abort surfaces as ClientException and was retried nowhere.
        final delay = _retryBackoff[attempt - 1];
        if (delay == null) rethrow;
        debugPrint('CloudSync: transport abort on $path attempt '
            '$attempt (${e.message}) — retrying in ${delay.inSeconds}s');
        await Future<void>.delayed(delay);
        continue;
      }

      final code = resp.statusCode;

      // v0.1.29+9: any 2xx clears the consecutive auth counter — a
      // single successful response is proof the token is valid.
      if (code >= 200 && code < 300) {
        if (_consecutiveAuthFailures > 0) {
          debugPrint('CloudSync: auth recovered after '
              '$_consecutiveAuthFailures consecutive 401s');
          _consecutiveAuthFailures = 0;
        }
        if (resp.body.isEmpty) return const {};
        try {
          return jsonDecode(resp.body) as Map<String, dynamic>;
        } catch (_) {
          return const {};
        }
      }

      // v0.1.29+9: 401 handling per CLIENT_API.md §1.
      // Threshold is exactly 3 consecutive — the spec uses "e.g. 3" as
      // the canonical example. Until then, treat as transient: the
      // outer syncOnce records a non-fatal error and the next periodic
      // tick will retry on a fresh request.
      if (code == 401) {
        _consecutiveAuthFailures++;
        debugPrint('CloudSync: 401 on $path '
            '(consecutive=$_consecutiveAuthFailures of 3)');
        if (_consecutiveAuthFailures >= 3) {
          throw const _AuthException();
        }
        throw _TransientAuthException(_consecutiveAuthFailures);
      }

      // 403 handling unchanged from v0.1.28+1 baseline: silently
      // remember samples_disabled, log other 403s. Not retryable.
      if (code == 403) {
        final errCode = _parseErrorCode(resp.body);
        // v0.1.34+133: data-plane approval gate (server SPEC §2).
        // Same nested wire shape as samples_disabled — _parseErrorCode
        // already unwraps detail.error.code.
        // v0.1.98+197: список расширен двумя кодами контракта v1.3.
        // Держим СПИСКОМ, а не «любой account_*»: незнакомый код обязан
        // остаться ошибкой, иначе мы молча проглотим состояние, которого
        // не понимаем. Оба места правятся вместе — их два, по одному на
        // путь запроса, и разойтись им нельзя (гейт CB2).
        if (errCode == 'account_pending' ||
            errCode == 'account_rejected' ||
            errCode == 'account_blocked' ||
            errCode == 'account_suspended' ||
            errCode == 'account_deletion_pending') {
          throw _AccountGateException(errCode!);
        }
        if (path.contains('/samples') && errCode == 'samples_disabled') {
          await _markSamplesRejected();
          throw _BridgeException('Samples ingest disabled on server');
        }
        throw _BridgeException(
            'Forbidden (${errCode ?? 'no code'}) on $path: ${resp.body}');
      }

      // v0.1.29+9: 409 codes per CLIENT_API.md §8 are all "permanent"
      // (already_finished, already_revoked, not_cancellable, device
      // revoked variants). For ingest endpoints the only realistically
      // reachable one is already_revoked (the owner revoked us in the
      // admin UI). Treat as permanent auth failure — wipe and stop —
      // because retrying would just hit the same 401-storm sequence.
      // already_finished / not_cancellable apply to command endpoints
      // (Plane A, BridgeDiagService — not us); for safety we still
      // surface them as _BridgeException rather than _AuthException.
      if (code == 429 || code == 409) {
        final limit = AccountLimit.parse(resp.body, resp.headers['retry-after']);
        if (limit != null) throw _AccountLimitException(limit);
      }
      if (code == 409) {
        final errCode = _parseErrorCode(resp.body);
        if (errCode == 'already_revoked' || errCode == 'device_revoked') {
          debugPrint('CloudSync: device revoked by owner — '
              'wiping token, requesting re-registration');
          throw const _AuthException();
        }
        throw _BridgeException(
            'Conflict (${errCode ?? 'no code'}) on $path: '
            '${_briefBody(resp.body)}');
      }

      // v0.1.29+118 (C1 hotfix, review Q4): a caller may opt in to treating
      // 404 (path absent) and 405 (known path / wrong method during a
      // partial deploy) as "endpoint not rolled out yet" instead of a
      // permanent client error. Used only by the uuid-mapping push. NOTE:
      // +117 shipped this branch inside _getJson by mistake (identical
      // anchor comment in two methods); it belongs here, where the
      // tolerateNotDeployed parameter lives.
      if (tolerateNotDeployed && (code == 404 || code == 405)) {
        throw const _EndpointNotDeployedException();
      }

      // 400 / 404 / other 4xx — permanent client error, no retry.
      // (CLIENT_API §8: 400/401/403/404/409 → no retry.)
      if (code >= 400 && code < 500) {
        throw _BridgeException(
            'HTTP $code on $path: ${_briefBody(resp.body)}');
      }

      // 408 / 429 / 5xx — retryable. Honour Retry-After if the server
      // sent it (HTTP/1.1 standard header; the bridge doesn't currently
      // emit one but might in the future). Otherwise use our schedule.
      if (code == 408 || code == 429 || code >= 500) {
        final delay = _retryAfterDelay(resp) ?? _retryBackoff[attempt - 1];
        if (delay == null) {
          throw _RetryableException(code, _briefBody(resp.body));
        }
        debugPrint('CloudSync: HTTP $code on $path attempt $attempt, '
            'sleeping ${delay.inSeconds}s');
        await Future<void>.delayed(delay);
        continue;
      }

      // 1xx / 3xx / anything weird — shouldn't happen via the bridge,
      // but be defensive: don't loop, surface as a bridge error.
      throw _BridgeException(
          'Unexpected HTTP $code on $path: ${_briefBody(resp.body)}');
    }
  }

  /// Parse Retry-After header per RFC 7231 §7.1.3. Two formats:
  ///   - Integer seconds: "Retry-After: 5"
  ///   - HTTP date: "Retry-After: Wed, 21 Oct 2026 07:28:00 GMT"
  /// We only honour the seconds form — the date form is rare in
  /// modern APIs and the bridge spec doesn't promise it.
  Duration? _retryAfterDelay(http.Response resp) {
    final header = resp.headers['retry-after'];
    if (header == null) return null;
    final seconds = int.tryParse(header.trim());
    if (seconds == null || seconds < 0) return null;
    // Cap at 5 minutes — refusing to obey "sleep for an hour" is the
    // right move for a foreground app.
    final capped = seconds > 300 ? 300 : seconds;
    return Duration(seconds: capped);
  }

  /// Extracts {"error":{"code":"..."}} (or {"detail":{"error":...}})
  /// shape per CLIENT_API.md §8.
  String? _parseErrorCode(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final err = decoded['error'] ?? decoded['detail']?['error'];
        if (err is Map<String, dynamic>) {
          return err['code'] as String?;
        }
      }
    } catch (_) {}
    return null;
  }

  String _briefBody(String body) {
    if (body.length <= 200) return body;
    return '${body.substring(0, 200)}...';
  }

  Future<void> _markSamplesRejected() async {
    _samplesRejectedAt = DateTime.now();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
        _kSamplesRejectedAt, _samplesRejectedAt!.millisecondsSinceEpoch);
  }

  Future<void> _persistError(String msg) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kLastError, msg);
  }

  void _recomputeStatus() {
    if (!isRegistered) {
      _status = CloudSyncStatus.disconnected;
    } else if (!_enabled) {
      _status = CloudSyncStatus.pausedByUser;
    } else if (_status == CloudSyncStatus.authFailed) {
      // sticky until reconnect/disconnect
    } else if (_accountGate != null) {
      // v0.2.2+201. Этой ветки не было, и она — вторая половина того
      // же дефекта. Пересчёт доходил до последнего «иначе» и ставил
      // «готово», чем стирал приостановку при каждом чистом с виду
      // цикле. Причём цикл выглядел чистым и тогда, когда не сделал ни
      // одного запроса: отправлять нечего, скачивание придушено — а
      // «ошибок не было» засчитывалось за успех.
      //
      // Снять состояние аккаунта отсюда нельзя в принципе: пересчёт не
      // спрашивает сервер, значит доказательства у него нет. Снимает
      // только `_applyAccountStatus` по ответу `/v2/device/me`.
      _status = _accountGate!;
    } else if (_lastError != null && _lastSuccessAt == null) {
      // Прямая запись, а не _setStatus: до сюда доходим только когда
      // состояния аккаунта нет — ветка выше уже вернула бы его.
      _status = CloudSyncStatus.error;
    } else {
      _status = CloudSyncStatus.idle;
    }
  }

  Future<void> _recomputeStats() async {
    // v0.1.29+20: trips pendingCount = closed (endedAt != null) trips
    // not yet in _pushedTripIds. Open trips are intentionally not
    // counted as pending — they're not eligible for push yet.
    // snapshots/sweeps/livelogs are append-only and use the old
    // max(id) - cursor approximation.
    try {
      final allTrips = await _db.getAllTrips();
      final snapshots = await _db.getRecentSnapshots(limit: 1);
      final sweeps = await _db.getAllSweepRuns();
      final logs = await _db.getAllLiveLogSessions();
      final canMonitors = await _db.getAllCanMonitorSessions();
      final pendingTrips =
          allTrips.where((t) => _tripNeedsPush(t, _repushTripIds)).length;
      final maxSnap = snapshots.isEmpty ? 0 : snapshots.first.id;
      final maxSweep =
          sweeps.isEmpty ? 0 : sweeps.map((s) => s.id).reduce((a, b) => a > b ? a : b);
      final maxLog =
          logs.isEmpty ? 0 : logs.map((s) => s.id).reduce((a, b) => a > b ? a : b);
      // v0.1.29+29: same max-id approximation as livelog.
      final maxCanMon = canMonitors.isEmpty
          ? 0
          : canMonitors.map((s) => s.id).reduce((a, b) => a > b ? a : b);
      // v0.2.51+250: плюс свои снимки ниже курсора (_snapLate). Пока
      // восстановление не закончено, выше курсора лежат и строки из
      // облака — тогда счёт идёт от границы разобранных.
      final int sentUpTo =
          _restorePending ? _restoreSnapMark : _cursorSnapshot;
      final int aboveCursor = maxSnap > sentUpTo ? maxSnap - sentUpTo : 0;
      _stats = CloudSyncStats(
        pendingTrips: pendingTrips,
        pendingSnapshots: _snapLate.length + aboveCursor,
        pendingSweeps: (maxSweep - _cursorSweep).clamp(0, 1 << 30),
        pendingLiveLogs: (maxLog - _cursorLiveLog).clamp(0, 1 << 30),
        pendingCanMonitors:
            (maxCanMon - _cursorCanMonitor).clamp(0, 1 << 30),
      );
    } catch (e) {
      debugPrint('CloudSync: recomputeStats failed: $e');
    }
  }

  // ─── JSON mappers ────────────────────────────────────────────────
  // These mirror CLIENT_API.md §3 exactly. Null-handling: send null
  // for any field absent locally — bridge schema is all-nullable for
  // optional columns.

  Map<String, dynamic> _tripToJson(Trip t) {
    // v0.2.44+243: открытая поездка уходит без полей закрытия — без
    // `ended_at`, разделения и `extra`. Ключа нет, а не null: у этих трёх
    // отсутствующий ключ поле на сервере не трогает (справка Друга 2
    // 30.11, §3). Прочие поля идут всегда: `end_soc`, `end_odometer`,
    // средние и `notes` без ключа сервер обнулил бы.
    final closed = t.endedAt != null;
    return {
      'client_trip_id': t.id,
      // v0.1.29+120 (C4, push v2): present only after the initial mapping
      // pass — flips the server dedup key to (vehicle_id, client_uuid),
      // closing the wipe-overwrite defect. Omitted key = legacy row.
      if (_uuidMapInitialDone && t.clientUuid != null)
        'client_uuid': t.clientUuid,
      'started_at': t.startedAt.toUtc().toIso8601String(),
      if (closed) 'ended_at': t.endedAt!.toUtc().toIso8601String(),
      'start_soc': t.startSoc,
      'end_soc': t.endSoc,
      'start_odometer': t.startOdometer,
      'end_odometer': t.endOdometer,
      'sample_count': t.sampleCount,
      'notes': t.notes,
      'distance_km': t.distanceKm,
      'energy_used_kwh': t.energyUsedKwh,
      'avg_consumption_kwh_100km': t.avgConsumptionKwh100km,
      'min_battery_temp_c': t.minBatteryTempC,
      'max_battery_temp_c': t.maxBatteryTempC,
      'max_cell_spread_mv': t.maxCellSpreadMv,
      'min_soc': t.minSoc,
      'max_soc': t.maxSoc,
      'peak_speed_kmh': t.peakSpeedKmh,
      'peak_power_kw': t.peakPowerKw,
      'peak_regen_kw': t.peakRegenKw,
      'regen_energy_kwh': t.regenEnergyKwh,
      'avg_moving_speed_kmh': t.avgMovingSpeedKmh,
      'moving_seconds': t.movingSeconds,
      'idle_seconds': t.idleSeconds,
      'energy_from_soc_kwh': t.energyFromSocKwh,
      // v0.2.23+222: разделение энергии — только когда поездка посчитана
      // на ЭТОМ устройстве (модель задана). Поездка без данных HAL полей
      // не шлёт вовсе: сервер стирает разделение, если пришла модель с
      // пустыми частями (Друг 2 §6.2), а чужое разделение стирать нельзя.
      if (closed && t.energySplitModel != null) ...<String, dynamic>{
        'energy_motion_kwh': t.energyMotionKwh,
        'energy_climate_kwh': t.energyClimateKwh,
        'energy_other_kwh': t.energyOtherKwh,
        'energy_pack_kwh': t.energyPackKwh,
        'energy_split_coverage': t.energySplitCoverage,
        'energy_split_model': t.energySplitModel,
      },
      // v0.1.29+37: derived aggregates (speed histogram). Stored locally
      // as a JSON string; the bridge column is jsonb, so decode to an
      // object here. Guard against a malformed local blob — on any parse
      // failure send null rather than a broken string.
      if (closed) 'extra': _decodeExtraOrNull(t.extra),
    };
  }

  /// v0.1.29+37: turn the locally-stored extra JSON string into an object
  /// for the jsonb column, or null if absent/malformed.
  dynamic _decodeExtraOrNull(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  /// v0.2.44+243: [tripUuids] — локальный id поездки → её client_uuid.
  /// Снимок на сервере после вставки не меняется, поэтому
  /// `trip_client_uuid` идёт с первой же отправки; условие то же, что у
  /// client_uuid (C4). Миграция 0024 на проде с 30.11 (справка Друга 2):
  /// кривой uuid (и пустая строка) даёт 400 на весь пакет, поэтому поле
  /// уходит только с uuid правильной формы, иначе ключа нет.
  static final RegExp _kUuidShape = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
  Map<String, dynamic> _snapshotToJson(
      Snapshot s, Map<int, String> tripUuids) {
    final u = s.tripId == null ? null : tripUuids[s.tripId];
    final tripUuid = u != null && _kUuidShape.hasMatch(u) ? u : null;
    return {
      'client_snapshot_id': s.id,
      // v0.1.29+120 (C4): see _tripToJson.
      if (_uuidMapInitialDone && s.clientUuid != null)
        'client_uuid': s.clientUuid,
      'captured_at': s.capturedAt.toUtc().toIso8601String(),
      'soc': s.soc,
      'soh': s.soh,
      'battery_temp_c': s.batteryTempC,
      'cell_voltage_min': s.cellVoltageMin,
      'cell_voltage_max': s.cellVoltageMax,
      'cell_spread': s.cellSpread,
      'odometer': s.odometer,
      'client_trip_id': s.tripId,
      if (_uuidMapInitialDone && tripUuid != null)
        'trip_client_uuid': tripUuid,
      'pack_voltage_v': s.packVoltageV,
      'hv_bus_v': s.hvBusV,
      'gear': s.gear,
      'pawl_engaged': s.pawlEngaged,
      'is_charging': s.isCharging,
      'charging_power_kw': s.chargingPowerKw,
      'cycle_count': s.cycleCount,
    };
  }

  Map<String, dynamic> _sweepRunToJson(SweepRun r, List<SweepResult> results) {
    return {
      'client_sweep_id': r.id,
      // v0.1.29+120 (C4): see _tripToJson.
      if (_uuidMapInitialDone && r.clientUuid != null)
        'client_uuid': r.clientUuid,
      'started_at': r.startedAt.toUtc().toIso8601String(),
      'ended_at': r.endedAt?.toUtc().toIso8601String(),
      'tx_ecu': r.txEcu,
      'rx_ecu': r.rxEcu,
      'start_did': r.startDid,
      'end_did': r.endDid,
      'period_ms': r.periodMs,
      'car_state': r.carState,
      'notes': r.notes,
      'total_probes': r.totalProbes,
      'valid_responses': r.validResponses,
      'results': results
          .map((res) => {
                'did': res.did,
                'raw_hex': res.rawHex,
                'error_code': res.errorCode,
                'sequence': res.sequence,
              })
          .toList(),
    };
  }

  Map<String, dynamic> _liveLogToJson(
      LiveLogSession s, List<LiveLogEntry> entries) {
    return {
      'client_session_id': s.id,
      // v0.1.29+120 (C4): see _tripToJson.
      if (_uuidMapInitialDone && s.clientUuid != null)
        'client_uuid': s.clientUuid,
      'started_at': s.startedAt.toUtc().toIso8601String(),
      'ended_at': s.endedAt?.toUtc().toIso8601String(),
      'did_list': s.didList,
      'car_state': s.carState,
      'notes': s.notes,
      'cycle_count': s.cycleCount,
      'entry_count': s.entryCount,
      'entries': entries
          .map((e) => {
                'timestamp': e.timestamp.toUtc().toIso8601String(),
                'ecu_tx': e.ecuTx,
                'did': e.did,
                'raw_hex': e.rawHex,
                'error_code': e.errorCode,
                'cycle': e.cycle,
              })
          .toList(),
    };
  }

  /// v0.1.29+29: serialize a CAN monitor session for the bridge.
  ///
  /// Schema per bridge-changes-for-drug1.md §"Ingest request shape":
  ///
  ///   {
  ///     client_session_id, started_at, ended_at, duration_sec,
  ///     car_state, notes, frame_count, unique_can_ids,
  ///     frames: [{sequence, ts_ms, can_id, payload_hex}, ...]
  ///   }
  ///
  /// `ts_ms` is **milliseconds since the session's started_at** (per
  /// the bridge example showing `ts_ms: 0` for the first frame), not
  /// a Unix epoch ms. We compute it client-side from the absolute
  /// DateTime stored in [CanFrame.tsMs]. This keeps the wire
  /// representation compact (BIGINT ~ low millions, not 13-digit
  /// epochs) and matches the bridge ingest expectation.
  ///
  /// `client_session_id` is the Drift row id, which was set explicitly
  /// at insert time from the SharedPreferences-backed monotonic
  /// counter (see ConnectionService._nextCanMonitorSessionId).
  Map<String, dynamic> _canMonitorToJson(
      CanMonitorSession s, List<CanFrame> frames, List<CanRawLine> rawLines) {
    final startMs = s.startedAt.millisecondsSinceEpoch;
    return {
      'client_session_id': s.id,
      // v0.1.29+120 (C4): see _tripToJson.
      if (_uuidMapInitialDone && s.clientUuid != null)
        'client_uuid': s.clientUuid,
      'started_at': s.startedAt.toUtc().toIso8601String(),
      'ended_at': s.endedAt?.toUtc().toIso8601String(),
      'duration_sec': s.durationSec,
      'car_state': s.carState,
      'notes': s.notes,
      // v0.1.29+32: which CAN protocol this session used (AT SP arg).
      'protocol': s.protocol,
      'frame_count': s.frameCount,
      'unique_can_ids': s.uniqueCanIds,
      'frames': frames
          .map((f) => {
                'sequence': f.sequence,
                'ts_ms': f.tsMs.millisecondsSinceEpoch - startMs,
                'can_id': f.canId,
                'payload_hex': f.payloadHex,
              })
          .toList(),
      // v0.1.29+32: raw pre-parse line capture. Bridge may not have a
      // column for these yet — that's fine, an unknown field is ignored
      // by the ingest endpoint (additive contract). When the bridge
      // adds storage, this data is already flowing. `parsed=false` rows
      // are the interesting ones (formats the device parser rejected).
      'raw_lines': rawLines
          .map((r) => {
                'sequence': r.sequence,
                'ts_ms': r.tsMs.millisecondsSinceEpoch - startMs,
                'raw': r.rawLine,
                'parsed': r.parsed,
              })
          .toList(),
    };
  }

  /// Read app version from the static value baked into the build.
  /// We don't have package_info_plus as a dep — pubspec-version is
  /// hardcoded here. Update when bumping. Off-by-one tolerated.
  Future<String> _readAppVersion() async => '0.2.58+257';
}

// ─── Internal exceptions ────────────────────────────────────────────

/// v0.2.53+252: лимит аккаунта из ответа `account_limit`.
class AccountLimit {
  /// `daily_rows`, `initial_rows`, `daily_diag_rows`, …
  final String name;
  final int? max;

  /// Сколько ждать: Retry-After, сервер считает его сам. Нет — час.
  final Duration wait;
  final DateTime? resetsAt;
  const AccountLimit(this.name, this.max, this.wait, this.resetsAt);

  static AccountLimit? parse(String body, String? retryAfter) {
    try {
      dynamic j = jsonDecode(body);
      if (j is Map && j['detail'] != null) j = j['detail'];
      final e = j is Map ? j['error'] : null;
      if (e is! Map || e['code'] != 'account_limit') return null;
      final sec = int.tryParse((retryAfter ?? '').trim());
      final max = e['max'];
      return AccountLimit(
          '${e['limit']}',
          max is int ? max : null,
          sec != null && sec > 0
              ? Duration(seconds: sec)
              : const Duration(hours: 1),
          DateTime.tryParse('${e['resets_at']}')?.toLocal());
    } catch (_) {
      return null;
    }
  }
}

/// Потомок [_BridgeException]: где лимит не разобран отдельно, он
/// остаётся отказом без повтора.
class _AccountLimitException extends _BridgeException {
  final AccountLimit limit;
  _AccountLimitException(this.limit) : super('account limit: ${limit.name}');
}

class _BridgeException implements Exception {
  final String message;
  const _BridgeException(this.message);
  @override
  String toString() => message;
}

/// v0.2.51+250: пока попытка ждала, учётные данные сменились
/// ([CloudSyncService._restoreGen]).
class _RestoreSuperseded implements Exception {
  const _RestoreSuperseded();
}

/// v0.2.51+250: проверка токена ответила не 200. Код нужен, чтобы отличить
/// отказ от временной недоступности ([CloudRestoreIssue]).
class _ProbeException extends _BridgeException {
  final int code;
  const _ProbeException(this.code, super.message);
}

/// v0.1.34+133: data-plane approval gate (server SPEC §2). Carries the
/// server error code so syncOnce can map pending vs rejected/blocked.
class _AccountGateException implements Exception {
  // v0.1.98+197: + account_suspended | account_deletion_pending
  final String code;
  const _AccountGateException(this.code);
}

/// v0.1.29+117 (C1): the requested endpoint answered 404/405 and the caller
/// opted in to treating that as "server slice not deployed yet" (review Q4).
/// Non-fatal: caught by _syncUuidMapping, which quietly defers to a later
/// sync. Never surfaces to the user or the error state.
class _EndpointNotDeployedException implements Exception {
  const _EndpointNotDeployedException();
  @override
  String toString() => 'endpoint not deployed (404/405)';
}

/// v0.1.37+136 (F3): per-row outcome of a pulled trip application, so
/// _syncPull can count inserts vs finalize-updates for the diag line.
enum _PullApply { inserted, updated, skippedExisting, skippedBad, skippedOpen }

/// v0.2.42+241: итог приёма снимка из облака.
enum _SnapApply { skipped, inserted, relinked }

/// Permanent auth failure: 3+ consecutive 401s, OR a single 409
/// already_revoked. Causes the service to wipe the stored client_token,
/// mark the device as needing re-registration, and stop the periodic
/// timers. The user must start the setup flow again with a fresh
/// setup token from the owner.
class _AuthException implements Exception {
  const _AuthException();
  @override
  String toString() => 'Authentication failed';
}

/// v0.1.29+9: transient auth blip — a single 401 (or 1-2 consecutive).
/// CLIENT_API.md §1 explicitly tolerates this: "a sustained run of
/// 401s (e.g. 3 consecutive ingest 401s) is the signal" — so a one-off
/// shouldn't wipe the token. We treat this like any other transient
/// network error: log it, surface a non-fatal error to UI, retry on
/// the next periodic tick.
class _TransientAuthException implements Exception {
  final int consecutiveCount;
  const _TransientAuthException(this.consecutiveCount);
  @override
  String toString() =>
      'Auth blip (#$consecutiveCount of 3 — retrying next cycle)';
}

/// v0.1.29+9: server returned 408/429/5xx after the inner retry budget
/// was exhausted. The outer syncOnce should NOT mark the token bad,
/// just record the error and let the next periodic tick try again.
class _RetryableException implements Exception {
  final int statusCode;
  final String body;
  const _RetryableException(this.statusCode, this.body);
  @override
  String toString() => 'Retryable HTTP $statusCode: $body';
}
