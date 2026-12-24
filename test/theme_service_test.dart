// v0.2.50+249 — ThemeService (lib/services/theme_service.dart): режимы,
// умолчание и миграция, архив, цепочка «Автоматически», граница ±1 с,
// кэш координат, таймер, фон и возврат, поздний ответ геолокации, вопрос
// разрешения один раз за выбор, план Б и событие времени Kotlin, строки
// журнала. Платформа подменная; часы и монотонное время внедрены.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/services/import_service.dart';
import 'package:bz5_companion/services/sun_times.dart';
import 'package:bz5_companion/services/theme_service.dart';

const _minskLat = 53.9, _minskLon = 27.6;

class _FakePlatform implements ThemePlatform {
  final List<bool> asks = [];
  int listens = 0;
  void Function(String)? onTime;
  Completer<Map<String, Object?>?>? pending;
  Map<String, Object?>? answer;

  @override
  Future<Map<String, Object?>?> location({required bool ask}) {
    asks.add(ask);
    if (answer != null) return Future.value(answer);
    pending = Completer<Map<String, Object?>?>();
    return pending!.future;
  }

  final List<bool> windows = [];
  @override
  void window({required bool light}) => windows.add(light);

  @override
  void listen(void Function(String action) onTimeChanged) {
    listens++;
    onTime = onTimeChanged;
  }
}

/// Часы теста: стена и монотонное время двигаются вместе, если не
/// сказано иначе.
class _Clock {
  DateTime wall;
  Duration mono = Duration.zero;
  _Clock(this.wall);
  void advance(Duration d) {
    wall = wall.add(d);
    mono += d;
  }
}

ThemeService _svc(_Clock c, _FakePlatform p,
        {Brightness platform = Brightness.dark, bool head = false}) =>
    ThemeService(
      platform: p,
      now: () => c.wall,
      monotonic: () => c.mono,
      platformBrightness: () => platform,
      disableAnimations: () => false,
    )..headUnitCheck = () => head;

String _geo(double lat, double lon, DateTime at) =>
    ThemeGeoFix(lat, lon, at).encode();

/// Восход в Минске 20.03.2026 (UTC).
DateTime _sunrise() => SunTimes.eventsBetween(DateTime.utc(2026, 3, 20),
        DateTime.utc(2026, 3, 21), _minskLat, _minskLon)
    .firstWhere((e) => e.kind == SunEventKind.sunrise)
    .at;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> lines;
  late DebugPrintCallback saved;

  setUp(() {
    lines = [];
    saved = debugPrint;
    debugPrint = (String? m, {int? wrapWidth}) => lines.add(m ?? '');
  });
  tearDown(() => debugPrint = saved);

  test('нет ключа — тёмная, последняя применённая записана', () async {
    SharedPreferences.setMockInitialValues({});
    final t = _svc(_Clock(DateTime.utc(2026, 6, 1, 12)), _FakePlatform());
    await t.load();
    expect(t.mode, 'dark');
    expect(t.effectiveBrightness, Brightness.dark);
    await Future<void>.delayed(Duration.zero);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(ThemeService.lastAppliedKey), 'dark');
    t.dispose();
  });

  test('миграция: неизвестное значение — тёмная', () async {
    SharedPreferences.setMockInitialValues({ThemeService.prefsKey: 'sepia'});
    final t = _svc(_Clock(DateTime.utc(2026, 6, 1, 12)), _FakePlatform());
    await t.load();
    expect(t.mode, 'dark');
    t.dispose();
  });

  test('архив: theme_mode едет, последняя тема и координаты — нет', () async {
    expect(ImportService.ownerKeys, contains('theme_mode'));
    expect(ImportService.travellingKeys, isNot(contains('theme_last_applied')));
    expect(ImportService.travellingKeys, isNot(contains('theme_geo_cache')));
    // Архив с ключом — его значение; без ключа — тёмная.
    SharedPreferences.setMockInitialValues({ThemeService.prefsKey: 'light'});
    final a = _svc(_Clock(DateTime.utc(2026, 6, 1, 12)), _FakePlatform());
    await a.load();
    expect(a.effectiveBrightness, Brightness.light);
    a.dispose();
  });

  test('светлая, тёмная, как в системе; на голове system читается как dark',
      () async {
    SharedPreferences.setMockInitialValues({ThemeService.prefsKey: 'system'});
    final c = _Clock(DateTime.utc(2026, 6, 1, 12));
    final phone = _svc(c, _FakePlatform(), platform: Brightness.light);
    await phone.load();
    expect(phone.activeMode, 'system');
    expect(phone.effectiveBrightness, Brightness.light);
    expect(phone.systemModeAvailable, isTrue);
    final head = _svc(c, _FakePlatform(), platform: Brightness.light, head: true);
    await head.load();
    expect(head.mode, 'system');
    expect(head.activeMode, 'dark');
    expect(head.effectiveBrightness, Brightness.dark);
    expect(head.systemModeAvailable, isFalse);
    await phone.setMode('light');
    expect(phone.effectiveBrightness, Brightness.light);
    await phone.setMode('dark');
    expect(phone.effectiveBrightness, Brightness.dark);
    phone.dispose();
    head.dispose();
  });

  test('автоматически без координат: последняя применённая, иначе тёмная',
      () async {
    final c = _Clock(DateTime.utc(2026, 6, 1, 12));
    SharedPreferences.setMockInitialValues({ThemeService.prefsKey: 'auto'});
    final a = _svc(c, _FakePlatform());
    await a.load();
    expect(a.source, 'default');
    expect(a.effectiveBrightness, Brightness.dark);
    a.dispose();
    SharedPreferences.setMockInitialValues({
      ThemeService.prefsKey: 'auto',
      ThemeService.lastAppliedKey: 'light',
    });
    final b = _svc(c, _FakePlatform());
    await b.load();
    expect(b.source, 'last');
    expect(b.effectiveBrightness, Brightness.light);
    expect(b.mode, 'auto'); // режим не сбрасывается
    b.dispose();
  });

  test('автоматически: кэш, затем свежие координаты; граница ±1 с', () async {
    final rise = _sunrise();
    for (final (dt, light) in [
      (const Duration(seconds: -1), false),
      (Duration.zero, true),
      (const Duration(seconds: 1), true),
    ]) {
      final c = _Clock(rise.add(dt));
      SharedPreferences.setMockInitialValues({
        ThemeService.prefsKey: 'auto',
        ThemeService.geoCacheKey: _geo(_minskLat, _minskLon, c.wall),
      });
      final t = _svc(c, _FakePlatform());
      await t.load();
      expect(t.source, 'cache');
      expect(t.effectiveBrightness, light ? Brightness.light : Brightness.dark,
          reason: 'восход ${dt.inSeconds} с');
      t.dispose();
    }
  });

  test('кэш: ближе 1° — координаты прежние, дальше — новые', () async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({ThemeService.prefsKey: 'dark'});
    final p = _FakePlatform()
      ..answer = {'status': 'ok', 'src': 'network', 'lat': 53.9, 'lon': 27.6, 'age_s': 5, 'en': 'false', 'via': 'fix'};
    final t = _svc(c, p);
    await t.load();
    await t.setMode('auto');
    await pumpEventQueue();
    expect(t.source, 'sun');
    final prefs = await SharedPreferences.getInstance();
    expect(ThemeGeoFix.decode(prefs.getString(ThemeService.geoCacheKey))!.lat, 53.9);
    expect(lines, contains('Theme: geo src=network age=5 en=false via=fix'));
    expect(lines.where((l) => RegExp(r'\d+\.\d').hasMatch(l)), isEmpty,
        reason: 'координат в журнале нет');
    // Ближе 1° — кэш прежний.
    p.answer = {'status': 'ok', 'src': 'gps', 'lat': 54.4, 'lon': 27.1, 'age_s': 0};
    await t.setMode('dark');
    await t.setMode('auto');
    await pumpEventQueue();
    expect(ThemeGeoFix.decode(prefs.getString(ThemeService.geoCacheKey))!.lat, 53.9);
    // Дальше 1° — новые.
    p.answer = {'status': 'ok', 'src': 'gps', 'lat': 55.8, 'lon': 37.6, 'age_s': 0};
    await t.setMode('dark');
    await t.setMode('auto');
    await pumpEventQueue();
    expect(ThemeGeoFix.decode(prefs.getString(ThemeService.geoCacheKey))!.lat, 55.8);
    t.dispose();
  });

  test('разрешение — один раз за выбор «Автоматически»', () async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({});
    final p = _FakePlatform()..answer = {'status': 'denied'};
    final t = _svc(c, p);
    await t.load();
    await t.setMode('auto');
    await t.setMode('auto'); // повторный выбор того же — без вопроса
    await pumpEventQueue();
    expect(p.asks, [true]);
    expect(t.geoStatus, 'denied');
    await t.setMode('dark');
    await t.setMode('auto');
    await pumpEventQueue();
    expect(p.asks, [true, true]);
    t.dispose();
  });

  test('возврат после диалога разрешения не перебивает запрос', () async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({});
    final p = _FakePlatform();
    final t = _svc(c, p);
    await t.load();
    t.start();
    await t.setMode('auto');
    // Диалог: inactive, затем resumed — второго запроса нет.
    t.didChangeAppLifecycleState(AppLifecycleState.inactive);
    t.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(p.asks, [true]);
    p.pending!.complete({'status': 'ok', 'src': 'network', 'lat': 53.9, 'lon': 27.6, 'age_s': 3});
    await pumpEventQueue();
    expect(t.hasLocation, isTrue);
    expect(t.source, 'sun');
    t.dispose();
  });

  test('после восстановления архива: auto без разрешения — кнопка «Разрешить»',
      () async {
    // Голова после переустановки: режим auto приехал в архиве, разрешения
    // и кэша координат нет.
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({ThemeService.prefsKey: 'auto'});
    final p = _FakePlatform()..answer = {'status': 'no_perm'};
    final t = _svc(c, p);
    await t.load();
    t.start();
    await pumpEventQueue();
    expect(p.asks, [false]); // при запуске — без вопроса
    expect(t.geoStatus, 'no_perm');
    // Повторные возвраты — без новых строк журнала.
    final n = lines.where((l) => l.startsWith('Theme: geo')).length;
    t.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(lines.where((l) => l.startsWith('Theme: geo')).length, n);
    // Кнопка: вопрос по действию владельца.
    p.answer = {'status': 'ok', 'src': 'network', 'lat': 53.9, 'lon': 27.6, 'age_s': 1};
    await t.askLocation();
    expect(p.asks.last, isTrue);
    expect(t.source, 'sun');
    expect(t.geoStatus, 'ok');
    t.dispose();
  });

  testWidgets('после архива: вопрос один раз, отменённый ждёт возврата',
      (tester) async {
    expect(ImportService.themeAskKey, ThemeService.askAfterImportKey);
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({
      ThemeService.prefsKey: 'auto',
      ThemeService.askAfterImportKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    // Свой диалог в это время показал Bluetooth: Android запрос отменил.
    final p = _FakePlatform()
      ..answer = {'status': 'no_perm', 'reason': 'cancelled'};
    final t = _svc(c, p);
    await t.load();
    t.start();
    await tester.pump();
    expect(p.asks, isEmpty, reason: 'не сразу на запуске');
    await tester.pump(ThemeService.askDelay);
    await tester.pump();
    expect(p.asks, [true]);
    expect(prefs.getBool(ThemeService.askAfterImportKey), isTrue);
    // Уход в фон снимает, возврат спрашивает снова; отказ — это ответ.
    t.didChangeAppLifecycleState(AppLifecycleState.paused);
    await tester.pump(ThemeService.askDelay);
    expect(p.asks, [true]);
    p.answer = {'status': 'denied'};
    t.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump(ThemeService.askDelay);
    await tester.pump();
    expect(p.asks, [true, true]);
    expect(prefs.getBool(ThemeService.askAfterImportKey), isNull);
    t.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump(ThemeService.askDelay);
    expect(p.asks.where((a) => a).length, 2, reason: 'больше не спрашивает');
    t.dispose();

    // Другой режим: вопроса нет, отметка снята.
    SharedPreferences.setMockInitialValues({
      ThemeService.prefsKey: 'dark',
      ThemeService.askAfterImportKey: true,
    });
    final q = _FakePlatform();
    final u = _svc(c, q);
    await u.load();
    u.start();
    await tester.pump(ThemeService.askDelay);
    expect(q.asks, isEmpty);
    expect(
        (await SharedPreferences.getInstance())
            .getBool(ThemeService.askAfterImportKey),
        isNull);
    u.dispose();
    debugPrint = saved;
  });

  testWidgets('точка не пришла за срок: один повтор через 5 минут на экране',
      (tester) async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({ThemeService.prefsKey: 'auto'});
    final p = _FakePlatform()
      ..answer = {
        'status': 'none',
        'reason': 'timeout',
        'prov': 'gps:en=false:sub=ok,network:en=false:sub=SecurityException',
      };
    final t = _svc(c, p);
    await t.load();
    t.start();
    await tester.pump();
    expect(p.asks, [false]);
    expect(
        lines,
        contains('Theme: geo src=none age=- status=none reason=timeout '
            'prov=gps:en=false:sub=ok,network:en=false:sub=SecurityException'));
    expect(t.geoRetryActive, isTrue);
    await tester.pump(ThemeService.geoRetryAfter);
    await tester.pump();
    expect(p.asks, [false, false]);
    expect(t.geoRetryActive, isFalse, reason: 'повтор один, не опрос');
    // Возврат из фона даёт новый запрос и новый повтор; уход в фон снимает.
    t.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    expect(p.asks.length, 3);
    expect(t.geoRetryActive, isTrue);
    t.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(t.geoRetryActive, isFalse);
    // Геолокация выключена владельцем: повтора нет.
    p.answer = {'status': 'none', 'reason': 'loc_off'};
    t.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    expect(t.geoRetryActive, isFalse);
    t.dispose();
    // testWidgets сверяет debugPrint до tearDown.
    debugPrint = saved;
  });

  test('тот же режим ещё раз не отменяет идущий запрос', () async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({});
    final p = _FakePlatform();
    final t = _svc(c, p);
    await t.load();
    await t.setMode('auto');
    await t.setMode('auto');
    p.pending!.complete({'status': 'ok', 'src': 'gps', 'lat': 53.9, 'lon': 27.6, 'age_s': 0});
    await pumpEventQueue();
    expect(t.hasLocation, isTrue);
    t.dispose();
  });

  test('поздний ответ геолокации после смены режима отбрасывается', () async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({});
    final p = _FakePlatform();
    final t = _svc(c, p);
    await t.load();
    await t.setMode('auto');
    expect(t.geoStatus, 'asking');
    await t.setMode('dark');
    p.pending!.complete({'status': 'ok', 'src': 'gps', 'lat': 53.9, 'lon': 27.6, 'age_s': 0});
    await pumpEventQueue();
    expect(t.hasLocation, isFalse);
    expect(t.effectiveBrightness, Brightness.dark);
    t.dispose();
  });

  testWidgets('таймер переключает на закате; фон снимает, возврат ставит',
      (tester) async {
    // testWidgets в конце сверяет debugPrint с исходным — подмена журнала
    // из setUp здесь не нужна и уронила бы тест.
    debugPrint = saved;
    final t0 = tester.binding.clock.now();
    final base = DateTime.utc(2026, 3, 20, 12);
    DateTime now() => base.add(tester.binding.clock.now().difference(t0));
    SharedPreferences.setMockInitialValues({
      ThemeService.prefsKey: 'auto',
      ThemeService.geoCacheKey: _geo(_minskLat, _minskLon, base),
    });
    // Ответ геолокации сразу: ожидающий запрос оставил бы таймер
    // таймаута после теста.
    final p = _FakePlatform()
      ..answer = {'status': 'ok', 'src': 'gps', 'lat': 53.9, 'lon': 27.6, 'age_s': 0};
    final t = ThemeService(
      platform: p,
      now: now,
      monotonic: () => tester.binding.clock.now().difference(t0),
      platformBrightness: () => Brightness.dark,
      disableAnimations: () => false,
    )..headUnitCheck = () => false;
    await t.load();
    t.start();
    t.start(); // второй раз ничего не добавляет
    expect(p.listens, 1);
    expect(t.effectiveBrightness, Brightness.light);
    expect(t.timerActive, isTrue);
    final sunset = t.nextSwitch!.toUtc();
    await tester.pump(sunset.difference(now()) + const Duration(seconds: 2));
    expect(t.effectiveBrightness, Brightness.dark);
    expect(t.timerActive, isTrue); // уже на восход
    for (var i = 0; i < 20; i++) {
      t.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(t.timerActive, isFalse);
      t.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(t.timerActive, isTrue);
    }
    for (var i = 0; i < 100; i++) {
      await t.setMode(i.isEven ? 'light' : 'auto');
    }
    await tester.pump(); // ответы геолокации доходят до конца
    expect(t.timerActive, isTrue);
    expect(p.listens, 1);
    expect(p.asks.where((a) => a).length, 50); // один вопрос на каждый выбор auto
    t.dispose();
    expect(t.timerActive, isFalse);
  });

  test('план Б и событие Kotlin: строка и пересчёт', () async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({
      ThemeService.prefsKey: 'auto',
      ThemeService.geoCacheKey: _geo(_minskLat, _minskLon, c.wall),
    });
    final p = _FakePlatform();
    final t = _svc(c, p);
    await t.load();
    t.start();
    expect(t.effectiveBrightness, Brightness.light);
    // Ровный ход часов — ничего.
    c.advance(const Duration(seconds: 30));
    t.checkClockJump();
    expect(lines.where((l) => l.contains('time changed')), isEmpty);
    expect(p.windows, [true]); // фон окна под светлую при start()
    // Стена прыгнула на 10 ч вперёд (время GPS после загрузки): ночь.
    c.wall = c.wall.add(const Duration(hours: 10));
    c.mono += const Duration(seconds: 15);
    t.checkClockJump();
    expect(lines, contains('Theme: time changed, rescheduled src=clock'));
    expect(t.effectiveBrightness, Brightness.dark);
    expect(p.windows, [true, false]); // и окно перекрашено
    // Событие Kotlin — та же строка.
    lines.clear();
    p.onTime!('android.intent.action.TIME_SET');
    expect(lines, contains('Theme: time changed, rescheduled src=TIME_SET'));
    t.dispose();
  });

  test('строка режима: mode, applied, src, next', () async {
    final c = _Clock(DateTime.utc(2026, 3, 20, 12));
    SharedPreferences.setMockInitialValues({
      ThemeService.prefsKey: 'auto',
      ThemeService.geoCacheKey: _geo(_minskLat, _minskLon, c.wall),
    });
    final t = _svc(c, _FakePlatform());
    await t.load();
    t.start();
    expect(
        lines.any((l) => RegExp(
                r'^Theme: mode=auto applied=light src=cache next=\d\d:\d\d$')
            .hasMatch(l)),
        isTrue,
        reason: lines.join('\n'));
    await t.setMode('dark');
    expect(lines.last, 'Theme: mode=dark applied=dark src=user next=none');
    t.dispose();
  });
}
