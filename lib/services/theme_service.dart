// v0.2.50+249 — ТЕМА ПРИЛОЖЕНИЯ: РЕЖИМ И ПРИМЕНЯЕМАЯ ЯРКОСТЬ.
//
// Единственное место, где решается, светлая тема сейчас или тёмная
// (effectiveBrightness). Виджеты читают токены (context.colors), а не
// режим; MaterialApp получает обе темы и themeMode отсюда и не
// пересоздаётся — экран, открытый диалог и идущий свип переживают смену.
//
// Режимы (ключ theme_mode, едет в архиве — ImportService.ownerKeys):
//   light, dark      — как выбрано;
//   auto             — по восходу и закату (sun_times.dart) по координатам
//                      устройства; цепочка источников: свежие координаты
//                      (получены в этом процессе) → кэш theme_geo_cache →
//                      последняя применённая тема theme_last_applied →
//                      тёмная. Системной темы в цепочке нет (решение
//                      владельца 18.12). Режим auto не сбрасывается, когда
//                      координат нет: в настройках строка «нет
//                      местоположения, оставлена текущая тема»;
//   system           — как ночной режим Android. На голове пункт скрыт
//                      (DiLink держит ночной режим постоянно, решение
//                      владельца 20.12), а сохранённый system — например,
//                      приехавший в архиве с телефона — читается на голове
//                      как dark; в prefs остаётся system, архив назад на
//                      телефон вернёт его.
// Нет ключа (новая установка, архив до +249) — dark, на телефоне и голове.
//
// theme_last_applied ('light'|'dark') пишется при каждой смене применённой
// яркости: по ней MainActivity красит окно до первого кадра Flutter, и на
// ней стоит цепочка auto без координат. theme_geo_cache — {lat, lon, at},
// координаты уже округлены Kotlin до 0,1°. Обе строки описывают
// устройство и в архив не едут.
//
// Пересчёт: запуск, возврат из фона, смена режима, таймер на ближайшее
// переключение, смена ночного режима Android (режим system), событие
// времени Kotlin (ACTION_TIME_CHANGED/TIMEZONE_CHANGED/DATE_CHANGED), план
// Б — расхождение настенных часов с монотонными больше 2 минут (проверка
// на событиях потока HAL, колбэком из main.dart), новые координаты. Таймер
// один; в фоне снят. Опроса нет.
//
// Местоположение (ThemeGeo.kt, канал bz5/theme): разрешение спрашивается
// только по действию владельца — выбор auto (один раз за выбор), кнопка
// «Разрешить» в настройках или восстановление архива с режимом auto
// (v0.2.55+254, theme_geo_ask: переустановка снимает разрешение, и тема
// оставалась тёмной днём); отказ сам не повторяется. Вопрос после архива
// идёт через askDelay: на запуске свои диалоги показывают Bluetooth и HAL,
// а Android второй одновременный запрос отменяет — тогда вопрос остаётся
// до следующего возврата на экран. При запуске и возврате из фона —
// обновление без вопроса, если кэш старше 24 ч. Ответ, пришедший после
// смены режима, отбрасывается по номеру поколения запроса. Точка не
// пришла за срок — ещё ОДИН запрос через geoRetryAfter, пока приложение на
// экране (v0.2.51+250): после включения головы GPS ловит небо не сразу.
// Следующий повтор — только после нового возврата из фона или выбора.
//
// Изоляция: сервис не знает HAL, подключение и облако (гейт DV) — голова
// и часы приходят колбэками из main.dart, как AA2.
//
// Строки app_log (координат в них нет):
//   Theme: mode=… applied=light|dark src=sun|cache|last|default|user|system next=HH:MM|none
//   Theme: geo src=gps|network|passive|fused age=<s> en=<флаг источника>
//     via=last|fix — точка есть; en=false via=fix значит «флаг говорит
//     выключен, а точка пришла»
//   Theme: geo src=none age=- status=… reason=… prov=<источник>:en=…:sub=…,…
//     — точки нет: у каждого источника флаг и исход подписки
//   Theme: time changed, rescheduled src=TIME_SET|TIMEZONE_CHANGED|DATE_CHANGED|clock
import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Brightness, PlatformDispatcher;

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sun_times.dart';

/// Мост к Kotlin-стороне (ThemeGeo.kt). В тестах — подмена.
abstract class ThemePlatform {
  /// Одна точка. Ответ: {status: ok|no_perm|denied|none|error, src, lat,
  /// lon (уже 0,1°), age_s, reason}. null — канал не ответил.
  Future<Map<String, Object?>?> location({required bool ask});

  /// Фон окна Android под цвет применённой темы.
  void window({required bool light});

  /// События времени Kotlin: action — имя действия Intent.
  void listen(void Function(String action) onTimeChanged);
}

class MethodChannelThemePlatform implements ThemePlatform {
  static const MethodChannel _ch = MethodChannel('bz5/theme');

  @override
  Future<Map<String, Object?>?> location({required bool ask}) async {
    try {
      final r = await _ch.invokeMethod<Object?>('location', {'ask': ask});
      if (r is Map) return r.map((k, v) => MapEntry('$k', v));
    } catch (e) {
      debugPrint('Theme: geo channel error — $e');
    }
    return null;
  }

  @override
  void window({required bool light}) {
    _ch.invokeMethod<void>('window', {'light': light}).catchError((_) {});
  }

  @override
  void listen(void Function(String action) onTimeChanged) {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'time') {
        final a = call.arguments;
        onTimeChanged(a is Map ? '${a['action']}' : '-');
      }
      return null;
    });
  }
}

/// Координаты для солнца: уже округлены, at — когда получены (UTC).
class ThemeGeoFix {
  final double lat;
  final double lon;
  final DateTime at;
  const ThemeGeoFix(this.lat, this.lon, this.at);

  String encode() => jsonEncode(
      {'lat': lat, 'lon': lon, 'at': at.toUtc().millisecondsSinceEpoch});

  static ThemeGeoFix? decode(String? s) {
    if (s == null) return null;
    try {
      final m = jsonDecode(s);
      if (m is! Map) return null;
      final lat = (m['lat'] as num).toDouble();
      final lon = (m['lon'] as num).toDouble();
      final at = DateTime.fromMillisecondsSinceEpoch((m['at'] as num).toInt(),
          isUtc: true);
      if (lat.abs() > 90 || lon.abs() > 180) return null;
      return ThemeGeoFix(lat, lon, at);
    } catch (_) {
      return null;
    }
  }
}

class ThemeService extends ChangeNotifier with WidgetsBindingObserver {
  static const String prefsKey = 'theme_mode';
  static const String lastAppliedKey = 'theme_last_applied';
  static const String geoCacheKey = 'theme_geo_cache';
  /// Ставит ImportService (themeAskKey).
  static const String askAfterImportKey = 'theme_geo_ask';
  static const Duration askDelay = Duration(seconds: 5);
  static const List<String> modes = ['light', 'dark', 'auto', 'system'];

  /// Кэш координат старше этого обновляется при запуске и возврате.
  static const Duration geoMaxAge = Duration(hours: 24);

  /// Новые координаты дальше этого от кэша заменяют его; ближе — кэш
  /// остаётся, обновляется только время (на солнце 1° — минуты).
  static const double geoShiftDeg = 1.0;

  /// План Б: расхождение настенных и монотонных часов больше этого —
  /// время переставили, таймер пересчитывается.
  static const Duration clockJump = Duration(minutes: 2);

  /// План Б проверяет часы не чаще, чем раз в это время.
  static const Duration clockCheckGap = Duration(seconds: 10);

  /// Ожидание ответа геолокации: диалог разрешения (до 90 с,
  /// PENDING_STALE_MS в ThemeGeo.kt) плюс до 60 с на точку и запас.
  /// Дольше — запрос считается пропавшим.
  static const Duration geoTimeout = Duration(seconds: 160);

  /// Единственный повтор, если за срок не пришло ни одной точки.
  static const Duration geoRetryAfter = Duration(minutes: 5);

  /// Смена темы анимируется (lerp AppColors).
  static const Duration animation = Duration(milliseconds: 250);

  final ThemePlatform _platform;
  final DateTime Function() _now;
  final Duration Function() _mono;
  final Brightness Function() _platformBrightness;
  final bool Function() _disableAnimations;

  /// Голова? Колбэк из main.dart (HAL), сервис HAL не знает.
  bool Function()? headUnitCheck;

  ThemeService({
    ThemePlatform? platform,
    DateTime Function()? now,
    Duration Function()? monotonic,
    Brightness Function()? platformBrightness,
    bool Function()? disableAnimations,
  })  : _platform = platform ?? MethodChannelThemePlatform(),
        _now = now ?? DateTime.now,
        _mono = monotonic ?? _defaultMono(),
        _platformBrightness = platformBrightness ??
            (() => PlatformDispatcher.instance.platformBrightness),
        _disableAnimations = disableAnimations ??
            (() => PlatformDispatcher
                .instance.accessibilityFeatures.disableAnimations);

  static Duration Function() _defaultMono() {
    final sw = Stopwatch()..start();
    return () => sw.elapsed;
  }

  String _mode = 'dark';
  String? _lastApplied;
  ThemeGeoFix? _geo;
  bool _geoFresh = false;
  String _geoStatus = 'none';
  Brightness _applied = Brightness.dark;
  String _src = 'default';
  SunState? _sun;
  DateTime? _sunrise;
  DateTime? _sunset;
  Timer? _timer;
  int _geoGen = 0;
  /// Поколение запроса геолокации, который ещё в пути; 0 — нет такого.
  int _geoInFlight = 0;
  Timer? _geoRetry;
  /// Повтор уже израсходован; возвращается запуском, возвратом из фона и
  /// действием владельца.
  bool _geoRetryUsed = false;

  /// Архив восстановлен, местоположение ещё не спрошено.
  bool _askPending = false;
  Timer? _askTimer;
  bool _started = false;
  bool _disposed = false;
  /// Последняя строка журнала о геолокации без точки — повтор не пишется
  /// (иначе каждый возврат из фона без разрешения добавлял бы строку).
  String _lastGeoMiss = '';
  bool _foreground = true;
  bool _headUnit = false;
  String _logKey = '';
  Duration _monoBase = Duration.zero;
  Duration _monoCheck = Duration.zero;
  DateTime _wallBase = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  // ── чтение ──

  /// Сохранённый режим.
  String get mode => _mode;

  /// Режим, который действует: на голове system читается как dark.
  String get activeMode => (_mode == 'system' && _headUnit) ? 'dark' : _mode;

  /// Показывать ли пункт «Как в системе».
  bool get systemModeAvailable => !_headUnit;

  /// Применяемая яркость — единственное решение темы в приложении.
  Brightness get effectiveBrightness => _applied;

  ThemeMode get themeMode =>
      _applied == Brightness.light ? ThemeMode.light : ThemeMode.dark;

  Duration get animationDuration =>
      _disableAnimations() ? Duration.zero : animation;

  /// Откуда взята применённая тема: sun, cache, last, default, user, system.
  String get source => _src;

  /// Состояние геолокации для настроек: none (точки нет), asking,
  /// ok, denied (отказ в диалоге), no_perm (разрешения нет — например,
  /// после переустановки с восстановлением архива: режим приехал, а
  /// разрешение — нет; в настройках кнопка «Разрешить»).
  String get geoStatus => _geoStatus;

  bool get hasLocation => _geo != null;

  /// Восход и закат в местные сегодняшние сутки (null — нет события).
  DateTime? get sunriseToday => _sunrise?.toLocal();
  DateTime? get sunsetToday => _sunset?.toLocal();

  /// Следующее переключение темы, местное время; null — нет.
  DateTime? get nextSwitch =>
      activeMode == 'auto' ? _sun?.next?.at.toLocal() : null;

  /// Полярный день (true), полярная ночь (false), обычные сутки (null).
  bool? get polarDay =>
      (activeMode == 'auto' && _sun != null && _sun!.polar) ? _sun!.day : null;

  @visibleForTesting
  bool get timerActive => _timer?.isActive ?? false;

  @visibleForTesting
  bool get geoRetryActive => _geoRetry?.isActive ?? false;

  // ── запуск ──

  /// До первого кадра (main.dart): режим, последняя тема и кэш из prefs,
  /// применённая тема посчитана. Без платформы и без таймера.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(prefsKey);
    _mode = (stored != null && modes.contains(stored)) ? stored : 'dark';
    final last = prefs.getString(lastAppliedKey);
    _lastApplied = (last == 'light' || last == 'dark') ? last : null;
    _geo = ThemeGeoFix.decode(prefs.getString(geoCacheKey));
    _geoFresh = false;
    if (_geo != null) _geoStatus = 'ok';
    _askPending = prefs.getBool(askAfterImportKey) ?? false;
    _recompute('load', log: false);
  }

  /// После load: наблюдатель жизненного цикла, события времени Kotlin,
  /// строка журнала, обновление устаревших координат. Повторный вызов
  /// ничего не делает.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _platform.listen(_onTimeChanged);
    _resetClock();
    _recompute('start');
    // Фон окна — под применённую тему (до первого кадра его покрасила
    // MainActivity по той же строке theme_last_applied).
    _platform.window(light: _applied == Brightness.light);
    if (!_armAskAfterImport()) _refreshGeoIfStale();
  }

  @override
  void dispose() {
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _started = false;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _askTimer?.cancel();
    _askTimer = null;
    _dropGeoRetry();
    _geoGen++;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ── выбор пользователя ──

  Future<void> setMode(String m) async {
    if (!modes.contains(m) || _disposed) return;
    final changed = m != _mode;
    _mode = m;
    // Владелец выбрал сам — вопрос после архива не нужен.
    _askTimer?.cancel();
    _askTimer = null;
    unawaited(_askAnswered());
    if (changed) {
      // Ответ геолокации прежнего выбора больше не нужен. Тот же выбор
      // ещё раз ничего не отменяет.
      _geoGen++;
      _geoInFlight = 0;
      _dropGeoRetry();
      if (_geoStatus == 'asking') _geoStatus = _geo != null ? 'ok' : 'none';
    }
    _recompute('mode');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, m);
    } catch (e) {
      debugPrint('Theme: mode not saved — $e');
    }
    // Разрешение — только здесь и один раз за выбор: повторное нажатие
    // уже выбранного «Автоматически» ничего не спрашивает.
    if (m == 'auto' && changed) unawaited(_refreshGeo(ask: true));
  }

  /// Кнопка «Разрешить» в настройках (geoStatus no_perm или denied):
  /// вопрос разрешения по действию владельца, как при выборе auto.
  Future<void> askLocation() async {
    if (activeMode != 'auto' || _disposed || _geoInFlight != 0) return;
    await _refreshGeo(ask: true);
  }

  // ── события ──

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _foreground = true;
        _resetClock();
        _recompute('resume');
        _dropGeoRetry();
        if (!_armAskAfterImport()) _refreshGeoIfStale();
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _foreground = false;
        _timer?.cancel();
        _timer = null;
        _geoRetry?.cancel();
        _geoRetry = null;
        _askTimer?.cancel();
        _askTimer = null;
        break;
      case AppLifecycleState.inactive:
        break;
    }
  }

  @override
  void didChangePlatformBrightness() {
    if (activeMode == 'system') _recompute('system');
  }

  @override
  void didChangeAccessibilityFeatures() => notifyListeners();

  void _onTimeChanged(String action) {
    if (_disposed) return;
    // Короткое имя действия: TIME_SET, TIMEZONE_CHANGED, DATE_CHANGED
    // (последнее — каждую полночь: сегодняшние восход и закат обновятся).
    debugPrint('Theme: time changed, rescheduled src=${action.split('.').last}');
    _resetClock();
    _recompute('time');
  }

  void _resetClock() {
    _monoBase = _mono();
    _monoCheck = _monoBase;
    _wallBase = _now().toUtc();
  }

  /// План Б. Зовётся на событиях потока HAL (main.dart): дёшево, пока
  /// часы идут ровно. Заодно замечает, что выяснилось «это голова».
  void checkClockJump() {
    final head = headUnitCheck?.call() ?? false;
    if (head != _headUnit) {
      _recompute('head');
      return;
    }
    final mono = _mono();
    if (mono - _monoCheck < clockCheckGap) return;
    _monoCheck = mono;
    final drift = _now().toUtc().difference(_wallBase) - (mono - _monoBase);
    if (drift.abs() > clockJump) {
      // Источник clock: настенные часы разошлись с монотонными — время
      // переставили (приход времени GPS) или устройство спало с
      // приложением на экране (монотонные часы сон не считают). В обоих
      // случаях пересчёт и нужен.
      debugPrint('Theme: time changed, rescheduled src=clock');
      _resetClock();
      _recompute('time');
    }
  }

  // ── геолокация ──

  void _refreshGeoIfStale() {
    if (activeMode != 'auto') return;
    // Запрос уже в пути. Диалог разрешения уводит приложение в inactive,
    // после него приходит resumed: второй запрос сменил бы поколение, и
    // ответ первого — тот, где владелец дал разрешение, — был бы отброшен.
    if (_geoInFlight != 0) return;
    final g = _geo;
    if (g != null && _now().toUtc().difference(g.at) < geoMaxAge) return;
    unawaited(_refreshGeo(ask: false));
  }

  /// Вопрос после архива. false — спрашивать нечего.
  bool _armAskAfterImport() {
    if (!_askPending) return false;
    if (activeMode != 'auto') {
      unawaited(_askAnswered());
      return false;
    }
    _askTimer?.cancel();
    _askTimer = Timer(askDelay, () async {
      if (_geoInFlight != 0 || !_askPending) return;
      if (await _refreshGeo(ask: true)) await _askAnswered();
    });
    return true;
  }

  Future<void> _askAnswered() async {
    if (!_askPending) return;
    _askPending = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(askAfterImportKey);
  }

  void _dropGeoRetry() {
    _geoRetry?.cancel();
    _geoRetry = null;
    _geoRetryUsed = false;
  }

  /// Один повтор на экране. Только после «за срок точки не было»: отказ,
  /// выключенная геолокация и отсутствие службы сами не пройдут.
  void _armGeoRetry() {
    if (_geoRetryUsed || !_started || !_foreground) return;
    _geoRetryUsed = true;
    _geoRetry = Timer(geoRetryAfter, _refreshGeoIfStale);
  }

  /// true — на вопрос ответили (или спрашивать не понадобилось): диалог
  /// Android не отменил и канал не промолчал.
  Future<bool> _refreshGeo({required bool ask}) async {
    if (activeMode != 'auto') return false;
    final gen = ++_geoGen;
    _geoInFlight = gen;
    if (ask) {
      _geoStatus = 'asking';
      notifyListeners();
    }
    Map<String, Object?>? r;
    try {
      r = await _platform.location(ask: ask).timeout(geoTimeout);
    } catch (_) {
      r = null;
    } finally {
      if (_geoInFlight == gen) _geoInFlight = 0;
    }
    // Поздний ответ: режим сменили или пришёл более новый запрос (Kotlin
    // отвечает ему тем же, что и этому).
    if (gen != _geoGen || activeMode != 'auto' || _disposed) return false;
    final answered = r != null && r['reason'] != 'cancelled';
    final status = r?['status'];
    if (status == 'ok') {
      final lat = (r!['lat'] as num?)?.toDouble();
      final lon = (r['lon'] as num?)?.toDouble();
      final age = (r['age_s'] as num?)?.toInt() ?? 0;
      if (lat != null && lon != null && lat.abs() <= 90 && lon.abs() <= 180) {
        debugPrint('Theme: geo src=${r['src']} age=$age '
            'en=${r['en'] ?? '-'} via=${r['via'] ?? '-'}'
            '${r['prov'] == null ? '' : ' prov=${r['prov']}'}');
        final at = _now().toUtc().subtract(Duration(seconds: age));
        final old = _geo;
        _geo = (old == null ||
                (old.lat - lat).abs() > geoShiftDeg ||
                (old.lon - lon).abs() > geoShiftDeg)
            ? ThemeGeoFix(lat, lon, at)
            : ThemeGeoFix(old.lat, old.lon, at);
        _geoFresh = true;
        _geoStatus = 'ok';
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(geoCacheKey, _geo!.encode());
        } catch (_) {}
        if (gen != _geoGen || activeMode != 'auto' || _disposed) return true;
        _lastGeoMiss = '';
        _recompute('geo');
        return true;
      }
    }
    final miss = 'Theme: geo src=none age=- status=${status ?? 'no_answer'}'
        ' reason=${r?['reason'] ?? '-'}'
        '${r?['prov'] == null ? '' : ' prov=${r!['prov']}'}';
    if (miss != _lastGeoMiss) {
      _lastGeoMiss = miss;
      debugPrint(miss);
    }
    _geoStatus = switch (status) {
      'denied' => 'denied',
      'no_perm' => 'no_perm',
      _ => _geo != null ? 'ok' : 'none',
    };
    if (r?['reason'] == 'timeout') _armGeoRetry();
    _recompute('geo');
    return answered;
  }

  // ── решение ──

  void _recompute(String why, {bool log = true}) {
    _headUnit = headUnitCheck?.call() ?? false;
    final m = activeMode;
    final nowUtc = _now().toUtc();
    Brightness b;
    String src;
    SunState? sun;
    DateTime? rise, fall;
    switch (m) {
      case 'light':
        b = Brightness.light;
        src = 'user';
        break;
      case 'system':
        b = _platformBrightness();
        src = 'system';
        break;
      case 'auto':
        final g = _geo;
        if (g != null) {
          sun = SunTimes.stateAt(nowUtc, g.lat, g.lon);
          b = sun.day ? Brightness.light : Brightness.dark;
          src = _geoFresh ? 'sun' : 'cache';
          final local = _now().toLocal();
          final from = DateTime(local.year, local.month, local.day);
          final to = DateTime(local.year, local.month, local.day + 1);
          for (final e in SunTimes.eventsBetween(
              from.toUtc(), to.toUtc(), g.lat, g.lon)) {
            if (e.kind == SunEventKind.sunrise) rise ??= e.at;
            if (e.kind == SunEventKind.sunset) fall ??= e.at;
          }
        } else if (_lastApplied != null) {
          b = _lastApplied == 'light' ? Brightness.light : Brightness.dark;
          src = 'last';
        } else {
          b = Brightness.dark;
          src = 'default';
        }
        break;
      default:
        b = Brightness.dark;
        src = 'user';
    }
    _sun = sun;
    _sunrise = rise;
    _sunset = fall;
    _src = src;
    final appliedName = b == Brightness.light ? 'light' : 'dark';
    if (b != _applied || _lastApplied != appliedName) {
      final windowChanged = b != _applied;
      _applied = b;
      _lastApplied = appliedName;
      unawaited(_saveLastApplied(appliedName));
      if (_started && windowChanged) {
        _platform.window(light: b == Brightness.light);
      }
    }
    _timer?.cancel();
    _timer = null;
    final next = sun?.next;
    if (_started && _foreground && next != null) {
      var wait = next.at.difference(nowUtc) + const Duration(seconds: 1);
      if (wait.isNegative) wait = Duration.zero;
      _timer = Timer(wait, () => _recompute('timer'));
    }
    if (log) {
      final n = next?.at.toLocal();
      final hhmm = n == null
          ? 'none'
          : '${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
      final key = 'mode=$m applied=$appliedName src=$src next=$hhmm';
      if (key != _logKey) {
        _logKey = key;
        debugPrint('Theme: $key');
      }
    }
    notifyListeners();
  }

  Future<void> _saveLastApplied(String v) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(lastAppliedKey, v);
    } catch (_) {}
  }
}
