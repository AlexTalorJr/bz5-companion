import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import 'data/database.dart';
import 'services/power_history_service.dart';
import 'services/account_auth_service.dart';
import 'services/app_diag_log.dart';
import 'services/hal_telemetry_service.dart';
import 'services/import_service.dart';
import 'services/battery_code_service.dart';
import 'services/battery_days.dart';
import 'services/charge_journal.dart';
import 'services/connection.dart';
import 'services/cost_settings.dart';
import 'services/db_maintenance.dart';
import 'services/cloud_hint.dart';
import 'services/cloud_sync_service.dart';
import 'services/bridge_diag_service.dart';
import 'services/autostart_arm.dart';
import 'services/locale_service.dart';
import 'services/native_car_channel.dart';
import 'services/passport_links.dart';
import 'services/theme_probe.dart';
import 'services/theme_service.dart';
import 'theme/app_theme.dart';
import 'services/speed_profile_service.dart';
import 'services/energy_split_service.dart';
import 'screens/dashboard.dart' show kAppVersion;
import 'screens/home.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // v0.1.29+122: capture every debugPrint line into the in-app ring
  // buffer BEFORE any service init, so startup lines (CloudSync init,
  // HAL engine selection, locale resolution) are readable on the
  // ADB-less head unit via Settings → App log & sync state.
  AppDiagLog.instance.install();
  // v0.2.19+218: uncaught asynchronous errors reach the ring too. Widget
  // errors already do — FlutterError.dumpErrorToConsole prints through
  // debugPrint, which the ring wraps. An exception escaping a Timer, a
  // stream callback or an un-awaited Future does NOT: the engine logs it
  // to logcat and the head unit has no ADB, so on the car it simply never
  // happened. Return true = handled; debugPrint still forwards to logcat
  // for anyone who does have adb, so nothing is lost on the phone.
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    // The handler must not become a source of errors itself: a foreign
    // toString() may throw, and that would land right back here.
    try {
      final frames = stack.toString().split('\n').take(6).join('\n');
      debugPrint('UNCAUGHT ${error.runtimeType}: $error\n$frames');
    } catch (_) {
      debugPrint('UNCAUGHT error: details could not be printed');
    }
    return true;
  };
  // v0.1.29+49: initialize the ru locale for intl BEFORE any DateFormat
  // call. Without this, `DateFormat.MMM('ru').format(...)` throws a
  // LocaleDataException at the first render. In debug that surfaces as
  // a red error widget; in release Flutter swallows the throw and the
  // failing widget renders as a BLANK WHITE BOX with the slot's
  // dimensions — exactly the "белый прямоугольник" the owner saw on
  // the Trends cost card. Three sites in trends.dart use MMM('ru'):
  // _textFallback for <3-month cost card (the one that blanked), the
  // ≤400d branch of _timeSideTitles, and _periodBarSideTitles for ≥3
  // months with a single calendar year. All three depended on this
  // initializer existing — it never did. await before runApp so the
  // first frame is safe.
  await initializeDateFormatting('ru');
  // v0.1.29+58: resolve + load the app language BEFORE the first frame.
  // load() is a single SharedPreferences read (sub-ms after the prefs
  // file is cached by _requestPermissions/plugins init); awaiting here
  // avoids an en→ru flash on Russian-configured installs.
  final localeService = LocaleService();
  await localeService.load();
  // v0.2.47+246: зонд источников темы — строка при запуске (и при
  // возврате из фона, см. didChangeAppLifecycleState). Из того же
  // снимка — версия SDK для стартового запроса разрешений ниже.
  ThemeProbe.install();
  final probe = await ThemeProbe.log('start');
  final sdk = probe?['sdk'];
  await _requestPermissions(sdk is int ? sdk : null);
  // v0.1.81+180: ОБМЕН ФАЙЛА БАЗЫ ЗДЕСЬ, И ТОЛЬКО ЗДЕСЬ.
  //
  // Импорт из архива не подменяет базу под живым дескриптором Drift —
  // он кладёт файл рядом и поднимает флаг, а замена происходит на
  // следующем старте, в этой строке. Место выбрано по одному признаку:
  // ниже стоит `AppDatabase()`, и после него менять файл уже нельзя.
  // Позвать раньше тоже нельзя — нужен готовый биндинг для
  // SharedPreferences и path_provider (он есть с первой строки main).
  //
  // Ошибка обмена не должна мешать запуску: приложение обязано
  // подняться на прежней базе и сказать об этом в журнале, а не
  // упасть в белый экран на устройстве без ADB.
  final importApplied = await ImportService.applyPending();
  if (importApplied != null) {
    debugPrint(importApplied.ok
        ? 'Import: database replaced, settings restored: '
            '${importApplied.prefsRestored}'
        : 'Import: FAILED — ${importApplied.error}');
  }
  // v0.2.50+249: тема — после применения архива (theme_mode едет в нём) и
  // до первого кадра: первый кадр уже в своей теме, без перехода.
  final themeService = ThemeService();
  await themeService.load();
  themeService.start();
  final db = AppDatabase();
  // Бухгалтерию синхронизации пересобираем ПОСЛЕ открытия базы: до него
  // максимальных id не существует. Внутри стоит собственный флаг, так
  // что на обычном старте это один чтение prefs и выход.
  final rebuilt = await ImportService.rebuildSyncBookkeeping(db);
  if (rebuilt != null) {
    debugPrint('Import: sync cursors rebuilt — $rebuilt');
  }
  // v0.2.22+221: БРОШЕННЫЕ ПРОГОНЫ СВИПА ЗАКРЫВАЮТСЯ ЗДЕСЬ. Прогон без
  // `ended_at` больше не уходит в облако и держит курсор (см.
  // _syncSweeps), поэтому прогон, чей процесс умер посреди работы, без
  // этого шага заблокировал бы отправку всех следующих. Место выбрано
  // по одному признаку: свип идёт в Dart этого процесса, а main()
  // выполняется только на новом движке — сейчас не может идти ни один
  // прогон. После пересборки бухгалтерии, чтобы закрыть и прогоны,
  // приехавшие с архивом.
  try {
    // v0.2.23+222: с ограничением по времени. Это ожидание стоит до
    // runApp; зависший Drift (такое было, конец прогона в connection.dart
    // ограничен 10 с по той же причине) держал бы белый экран без ADB.
    // TimeoutException ловит catch ниже, запуск продолжается.
    final orphans = await db
        .closeOrphanSweepRuns()
        .timeout(const Duration(seconds: 5));
    if (orphans > 0) {
      debugPrint('Sweep: $orphans orphan run(s) closed with exit=orphaned');
    }
  } catch (e) {
    debugPrint('Sweep: orphan close skipped — $e');
  }
  // v0.2.52+251: до старта потока HAL — после него последняя строка уже
  // помечена часами этого запуска (см. DbMaintenance).
  DateTime? lastHalSample;
  try {
    lastHalSample =
        await db.newestHalSampleAt().timeout(const Duration(seconds: 5));
  } catch (e) {
    debugPrint('DbMaint: last sample time unknown — $e');
  }
  final svc = ConnectionService(db);
  runApp(BZ5App(
      db: db,
      svc: svc,
      lastHalSample: lastHalSample,
      localeService: localeService,
      themeService: themeService));
}

/// v0.2.47+246: местоположение — только на Android 11 и ниже (SDK ≤ 30),
/// где оно нужно BLE-сканированию. С +246 COARSE объявлено в манифесте и
/// для Android 12+ (для темы), и прежний безусловный запрос показал бы
/// там диалог местоположения на каждом запуске. Версия неизвестна (канал
/// зонда не ответил) — не просим: на Android 12+ BLE обходится без
/// местоположения, а лишний диалог на голове хуже.
Future<void> _requestPermissions(int? sdk) async {
  await [
    Permission.bluetoothScan,
    Permission.bluetoothConnect,
    if (sdk != null && sdk <= 30) Permission.location,
  ].request();
}

class BZ5App extends StatefulWidget {
  final AppDatabase db;
  final ConnectionService svc;
  final DateTime? lastHalSample;
  final LocaleService localeService;
  final ThemeService themeService;

  const BZ5App(
      {super.key,
      required this.db,
      required this.svc,
      required this.lastHalSample,
      required this.localeService,
      required this.themeService});

  @override
  State<BZ5App> createState() => _BZ5AppState();
}

class _BZ5AppState extends State<BZ5App> with WidgetsBindingObserver {
  // v0.2.50+249: темы строятся один раз — ColorScheme.fromSeed не дешёвый,
  // а MaterialApp перестраивается на каждую смену темы.
  final ThemeData _darkTheme = buildDarkTheme();
  final ThemeData _lightTheme = buildLightTheme();
  @override
  void initState() {
    super.initState();
    // v0.1.22: register lifecycle observer so we can retry auto-connect
    // when the app returns to foreground. Fixes the bug where user opens
    // the app at home (out of BLE range), sees "адаптер не найден",
    // closes the app, walks to car, opens the app again — and nothing
    // happens. Now the second foreground entry triggers a fresh scan.
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      // Fire-and-forget. The service throttles internally (30 s minimum
      // between attempts) so flipping focus rapidly doesn't queue scans.
      // No-op if already connected, or if user disabled auto-connect.
      widget.svc.tryAutoConnect();
      // v0.2.47+246: строка зонда темы, не чаще раза в минуту.
      unawaited(ThemeProbe.log('resume'));
    }
  }

  @override
  Widget build(BuildContext context) {
    // v0.1.27: wrap in MultiProvider so reactive Cost-settings are
    // available alongside ConnectionService. CostSettings is its own
    // ChangeNotifier (see services/cost_settings.dart) — kept separate
    // from ConnectionService per CLAUDE.md (don't touch the 3519-LOC
    // BLE god-object).
    //
    // v0.1.28: CloudSyncService added as a third independent provider.
    // It reads Drift tables read-only (never writes back) and pushes
    // to the bz5-bridge server. Lives entirely independently of
    // ConnectionService — bridge work is additive per CLAUDE.md.
    // Its .init() is fire-and-forget; first build shows
    // CloudSyncStatus.disconnected until prefs/keystore loads complete.
    //
    // v0.1.29+15: BridgeDiagService added as a fourth provider — the
    // Plane A command channel from CLIENT_API.md §7. Independent of
    // CloudSyncService but reads the same client_token from secure
    // storage. Off by default; user toggles it from Settings.
    // Its .init() is also fire-and-forget.
    //
    // v0.1.29+17 (Turn B): now takes ConnectionService via constructor
    // injection so it can dispatch bleStart*/bleStopActiveOperation
    // commands. Logical dependency — Plane A drives the car through
    // the same channels ConnectionService already manages.
    // v0.1.29+58: LocaleService added as a fifth provider — app
    // language (System/Русский/English). Created and loaded in main()
    // so the first frame is already in the right language. Localized
    // screens subscribe via context.watch<LocaleService>() themselves;
    // a MaterialApp-level rebuild would NOT reach them through the
    // `home: const HomeScreen()` const subtree (Flutter skips identical
    // const children), so per-screen watch is the rebuild mechanism.
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ConnectionService>.value(value: widget.svc),
        ChangeNotifierProvider<LocaleService>.value(
            value: widget.localeService),
        // v0.2.50+249: тема (режим и применяемая яркость). Создана и
        // загружена в main() — первый кадр уже в своей теме.
        ChangeNotifierProvider<ThemeService>.value(
            value: widget.themeService),
        ChangeNotifierProvider<CostSettings>(
          // load() fires async; UI uses CostSettings.isLoaded to avoid
          // briefly displaying a 0 value as "not configured" before
          // prefs actually arrive. In practice load is sub-100ms so
          // this only matters on the very first frame.
          create: (_) => CostSettings()..load(),
        ),
        // v0.2.56+255: «Не сейчас» на карточке про облако.
        ChangeNotifierProvider<CloudHintService>(
          create: (_) => CloudHintService()..load(),
        ),
        ChangeNotifierProvider<CloudSyncService>(
          // v0.1.38+137: back to the plain create. The +136 attempt to
          // ctx.read<HalTelemetryService> from HERE was a direction
          // error — Provider.of walks UP the tree, HAL sits BELOW.
          // The HU-gate callback is wired inside the HAL provider's
          // create instead (see below, same pattern as halOwnsTripCheck).
          create: (_) => CloudSyncService(db: widget.db)..init(),
        ),
        ChangeNotifierProvider<BridgeDiagService>(
          // v0.2.22+221: lazy: false. Ленивый провайдер создавал мост
          // только когда экран настроек впервые его читал — до этого
          // цикл команд не шёл даже при включённом тумблере, и колбэк
          // ниже было бы некому повесить. Проводка тем же приёмом, что
          // isHeadUnitCheck: CloudSyncService выше по списку, ctx его
          // видит; мост получает колбэк, а не класс.
          lazy: false,
          create: (ctx) {
            final bd = BridgeDiagService(svc: widget.svc);
            ctx.read<CloudSyncService>().onClientTokenChanged =
                () => unawaited(bd.refreshTokenFromSharedStorage());
            bd.init();
            return bd;
          },
        ),
        // v0.1.29+124 (C2): account layer (email OTP, CLIENT_API §1.1).
        // Independent of CloudSyncService/BridgeDiagService per the
        // §0/§10 rule — phone-side credential, own lifecycle. init()
        // is a local secure-storage read (no network).
        // v0.2.23+222: разделение энергии поездки. Не ChangeNotifier —
        // экрану нечего слушать, он читает поля поездки. lazy: false:
        // сервис сам следит за таблицей поездок с запуска. Повторная
        // отправка посчитанных поездок — колбэком в CloudSyncService.
        Provider<EnergySplitService>(
          lazy: false,
          create: (ctx) {
            final es = EnergySplitService(widget.db);
            final cs = ctx.read<CloudSyncService>();
            es.onTripsSplit = (ids) => unawaited(cs.requeueTrips(ids));
            es.start();
            return es;
          },
          dispose: (_, es) => es.dispose(),
        ),
        ChangeNotifierProvider<AccountAuthService>(
          // v0.2.22+221: lazy: false и колбэк сеанса из привязки (§1.2
          // account_session). Сеанс приходит один раз; ленивый провайдер
          // мог бы ещё не существовать, и сеанс ушёл бы в никуда.
          lazy: false,
          create: (ctx) {
            final auth = AccountAuthService();
            ctx.read<CloudSyncService>().onAccountSession =
                auth.adoptPairingSession;
            auth.init();
            return auth;
          },
        ),
        // v0.2.55+254: ссылки на паспорт батареи.
        ChangeNotifierProvider<PassportLinksService>(
          create: (ctx) => PassportLinksService(ctx.read<CloudSyncService>(),
              zone: () async {
            final device = await ThemeProbe.snapshot();
            return device?['tz_id'] as String?;
          }),
        ),
        // v0.2.55+254: код батареи. До HAL: тот отдаёт ему строку из
        // потока и берёт дату с типом для поездки.
        Provider<BatteryCodeService>(
          create: (_) => BatteryCodeService(widget.db,
              read: NativeCarChannel.instance.readBatteryCode),
        ),
        // v0.1.29+64: HAL push-telemetry (SPEED overlapping pilot). Owns
        // the live HAL stream + source mode; feeds the DISPLAYED speedo
        // only — trip aggregates stay on OBD2 ConnectionService.
        // v0.1.29+87: pass the DB + a current-trip-id reader so the HAL
        // stream is throttle-logged to hal_samples for diagnostics.
        ChangeNotifierProvider<HalTelemetryService>(
          // v0.1.38+137: `_` → `ctx` — the create body now reads
          // CloudSyncService (registered above) to wire the HU-gate.
          create: (ctx) {
            final hal = HalTelemetryService(
              diagDb: widget.db,
              currentTripId: () => widget.svc.currentTripId,
              // v0.1.29+106: HAL trip ownership keys off the dongle, not the
              // mode. This bool callback reads ConnectionService.isBleConnected
              // (HAL → connection is the allowed one-way direction, like
              // currentTripId). dongle present → halOwnsTrip false → OBD2
              // creates the trip; absent → HAL owns it in any mode (fixes the
              // no-trip-in-auto-without-dongle bug). AA2 holds: a callback,
              // never an import of the HAL class.
              dongleConnected: () => widget.svc.isBleConnected,
            );
            // v0.1.29+99: wire the trip-ownership arbiter. The OBD2
            // ConnectionService is built before HAL (above), so this is set
            // here once HAL exists. With it, only ONE tracker writes Trips
            // per source mode — halOnly/auto-live → HAL, obd2Only → OBD2 —
            // killing the two-simultaneous-ACTIVE-trips bug. AA2 holds: svc
            // receives a bool callback, never the HAL class.
            widget.svc.halOwnsTripCheck = () => hal.halOwnsTrip;
            // v0.2.42+241: живая строка разделения берёт суммы прямо из
            // счёта HAL, а не из extra (раз в минуту со сдвигом). AA2:
            // колбэк, не класс.
            ctx.read<EnergySplitService>().liveSums = hal.liveEventSums;
            // v0.1.38+137: HU-gate for sync-down (F3). Wired HERE — the
            // HAL provider's ctx CAN see CloudSyncService (it's above in
            // the MultiProvider list), the reverse direction is what
            // crashed +136. Same shape as halOwnsTripCheck one line up:
            // a bool callback, never the HAL class itself (AA2).
            ctx.read<CloudSyncService>().isHeadUnitCheck =
                () => hal.canUseHal;
            ctx.read<CloudSyncService>().platformKnownCheck =
                () => hal.platformProbed;
            // v0.2.30+229: починка целого стартового SOC переписывает
            // энергию уже отправленных поездок — отправить ещё раз.
            hal.onTripsRepaired = (ids) =>
                unawaited(ctx.read<CloudSyncService>().requeueTrips(ids));
            // v0.2.31+230: у машины есть голова — телефон не ведёт
            // поездки и не пишет снимки. Только не на самой голове: там
            // поездки ведёт HAL, а с подключённым донглом — OBD. AA2:
            // колбэки, не классы.
            final cloud = ctx.read<CloudSyncService>();
            widget.svc.headunitOwnsTripsCheck = () =>
                !hal.canUseHal && cloud.vehicleHeadunitPresent == true;
            widget.svc.onDongleConnected =
                () => unawaited(cloud.fetchDeviceMe());
            // v0.2.33+232: замеры ёмкости пришли из облака — перечитать
            // показ ёмкости и на HAL, и на UDS.
            cloud.onSohHistoryApplied = () {
              unawaited(hal.reloadSohAfterCloud());
              unawaited(widget.svc.reloadSohAfterCloud());
            };
            final battery = ctx.read<BatteryCodeService>()
              ..headUnitCheck = () => hal.canUseHal;
            hal.onBatteryCode =
                (raw) => unawaited(battery.offer(raw, 'event'));
            hal.tripBatteryPatch = battery.tripPatch;
            // v0.2.50+249: тема узнаёт «это голова» и проверяет часы
            // (план Б) на событиях потока HAL. Колбэки, не класс: сервис
            // темы HAL не знает.
            final theme = widget.themeService;
            theme.headUnitCheck = () => hal.canUseHal;
            hal.addListener(theme.checkClockJump);
            hal.init();
            // v0.1.56+155: arm the autostart net once the head-unit
            // verdict settles (no-op on phones).
            AutostartArm.attach(hal);
            return hal;
          },
        ),
        // v0.2.54+253: дневные итоги батареи. Считает голова, телефон
        // показывает пришедшее из облака. Стоит перед чисткой замеров: та
        // зовёт его, прежде чем стереть старые дни.
        ChangeNotifierProvider<BatteryDaysService>(
          lazy: false,
          create: (ctx) {
            final hal = ctx.read<HalTelemetryService>();
            final days = BatteryDaysService(widget.db,
                canMeasure: () => hal.canUseHal);
            ctx.read<CloudSyncService>().batteryDays.onApplied =
                () => unawaited(days.reload());
            unawaited(days.start());
            return days;
          },
        ),
        // v0.2.52+251: срок хранения и размер базы. Не ChangeNotifier —
        // экран «Данные» спрашивает сам. Сжимать базу можно на голове
        // только на стоянке (P, не заряжается), на телефоне — пока донгл
        // не подключён. Колбэк, а не классы служб.
        Provider<DbMaintenance>(
          lazy: false,
          create: (ctx) {
            final hal = ctx.read<HalTelemetryService>();
            final days = ctx.read<BatteryDaysService>();
            return DbMaintenance(widget.db,
                lastSampleBefore: widget.lastHalSample,
                // Телефону сводить нечего; пока неясно, голова ли это, —
                // не стирать.
                beforeClean: () => hal.canUseHal
                    ? days.tick()
                    : Future.value(hal.platformProbed),
                canCompact: () => hal.canUseHal
                    ? hal.halParkedQuiet
                    : hal.platformProbed && !widget.svc.isBleConnected)
              ..start();
          },
          dispose: (_, m) => m.dispose(),
        ),
        // v0.2.53+252: журнал зарядок. После HAL и облака: измеряет он на
        // голове, когда поток пошёл (фоновые поездки к этому времени
        // собраны), восстановление закончено и ток не идёт. Колбэки, не
        // классы.
        ChangeNotifierProvider<ChargeJournal>(
          lazy: false,
          create: (ctx) {
            final hal = ctx.read<HalTelemetryService>();
            final cloud = ctx.read<CloudSyncService>();
            final cost = ctx.read<CostSettings>();
            final journal = ChargeJournal(widget.db,
                canMeasure: () =>
                    hal.canUseHal &&
                    hal.running &&
                    !hal.halChargingActive &&
                    cloud.isInitialized &&
                    !cloud.isRestoring &&
                    !cloud.restoreWillContinue);
            journal.addListener(() => cost.setCharges(journal.charges));
            cloud.charges.onApplied = () => unawaited(journal.reload());
            // v0.2.58+257: тариф копируется в облако; правка цены, зарядки
            // или счётчика уходит сразу, а не со следующей минутой.
            cloud.tariff.settings = cost;
            void send() =>
                unawaited(cloud.syncOnce(reason: 'owner-edit'));
            cost.onOwnerEdit = send;
            journal.onOwnerEdit = send;
            unawaited(journal.start());
            return journal;
          },
        ),
        // v0.1.52+151: speed-profile sessions («Замеры»). A passive
        // observer of the HAL stream — created AFTER the HAL provider
        // so ctx.read can hand it the instance (the allowed downward
        // direction; the service itself never imports connection.dart,
        // AA2 holds). init() silently resumes a session that survived
        // a head-unit restart (crash-safe prefs snapshot, spec §5).
        ChangeNotifierProvider<SpeedProfileService>(
          create: (ctx) {
            // v0.1.59+158: the service owns the atlas freeze funnel —
            // it gets the shared AppDatabase (the HAL _diagDb
            // precedent) and the build version for snapshot provenance
            // (kAppVersion re-export; a service must not import a
            // screen, so main hands the literal down).
            final sp = SpeedProfileService(
              ctx.read<HalTelemetryService>(),
              db: widget.db,
              appVersion: kAppVersion,
            );
            sp.init();
            return sp;
          },
        ),
        // v0.1.94+193: история мощности для графика на экране «Вождение».
        // Живёт ЗДЕСЬ, выше навигатора, потому что раньше кольцо лежало в
        // состоянии карточки и обнулялось при каждом уходе с экрана.
        //
        // Создаётся последним: ему нужны оба источника, а получает он их
        // ОДНИМ колбэком — то же выражение, что стоит на самих экранах.
        // Сервис не импортирует ни HalTelemetryService, ни
        // ConnectionService, поэтому новых связей между ними не возникает
        // (AA2 цел; там запрещено взаимное знание двух, а здесь и знания
        // никакого нет — есть значение).
        ChangeNotifierProvider<PowerHistoryService>(
          create: (ctx) {
            final hal = ctx.read<HalTelemetryService>();
            return PowerHistoryService(
              read: () => hal.useHalForPower
                  ? hal.halPowerKw
                  : widget.svc.instantPowerKw,
            );
          },
        ),
      ],
      // v0.2.50+249: обе темы и themeMode из ThemeService. MaterialApp не
      // пересоздаётся — меняется только themeMode, экран и открытый
      // диалог остаются на месте; цвета переходят за 250 мс (ноль при
      // отключённых анимациях).
      child: ListenableBuilder(
        listenable: widget.themeService,
        builder: (context, _) => MaterialApp(
          title: 'BZ Companion',
          debugShowCheckedModeBanner: false,
          theme: _lightTheme,
          darkTheme: _darkTheme,
          themeMode: widget.themeService.themeMode,
          themeAnimationDuration: widget.themeService.animationDuration,
          themeAnimationCurve: Curves.easeInOut,
          home: const HomeScreen(),
        ),
      ),
    );
  }
}
