// v0.2.47+246 — ЗОНД ИСТОЧНИКОВ ТЕМЫ, Dart-сторона.
//
// Только журнал и metadata.json экспорта, поведения для водителя нет.
// Kotlin-сторона — ThemeProbe.kt (канал `bz5/theme_probe`): ночной режим
// Android, пояс и часы, провайдеры местоположения. Строки app_log:
//
//   ThemeProbe: start|resume <снимок>        — запуск и возврат из фона
//   ThemeProbe: uiMode changed uimode=… uimgr=…
//   ThemeProbe: time changed action=… jump=…ms tz=… off=…
//   ThemeProbe: location check <итог>        — кнопка в диагностике
//   LocProbe: gps en=false sub=ok fix=yes t=12s age=0s acc=5
//   LocProbe: network en=false sub=ok fix=none disabled_cb=yes
//   LocProbe: sec mode=3 allowed=null black=null white=error(…)
//     — v0.2.51+250, проба источников независимо от их флага (en). sub —
//     исход подписки, disabled_cb — был вызов «источник выключен». sec —
//     ключи Settings.Secure: null — ключ не задан, error — прочитать не
//     дали, и это НЕ пустой список.
//
// Координат в строках нет и быть не может: Kotlin их не отдаёт.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ThemeProbe {
  ThemeProbe._();

  static const MethodChannel _ch = MethodChannel('bz5/theme_probe');

  /// Возврат из фона пишется не чаще раза в минуту: на голове фокус
  /// уходит и возвращается при каждом открытии шторки лаунчера, и строка
  /// на каждый такой возврат вытеснила бы из кольца app_log остальное.
  static const int kResumeGapMs = 60000;

  /// Ожидание кнопки: запрос разрешения (до 90 с) плюс до 60 с пробы и
  /// запас. Дольше — экран перестаёт ждать, кнопка снова доступна.
  static const Duration kCheckTimeout = Duration(seconds: 160);

  static Stopwatch? _lastLog;

  /// Приём событий Kotlin-стороны. Ставится в main() до первого снимка.
  static void install() {
    _ch.setMethodCallHandler((call) async {
      if (call.method != 'event') return null;
      final m = _deep(call.arguments);
      if (m is Map<String, dynamic>) {
        try {
          debugPrint('ThemeProbe: ${eventLine(m)}');
        } catch (_) {
          debugPrint('ThemeProbe: event could not be printed');
        }
      }
      return null;
    });
  }

  /// Снимок с Kotlin-стороны плюс пояс так, как его видит Dart (по нему
  /// пишутся местные метки экспорта). null — канал не ответил за 3 с.
  static Future<Map<String, dynamic>?> snapshot() async {
    try {
      final raw = await _ch
          .invokeMethod<Object?>('snapshot')
          .timeout(const Duration(seconds: 3));
      final m = _deep(raw);
      if (m is! Map<String, dynamic>) return null;
      final now = DateTime.now();
      m['dart_tz'] = now.timeZoneName;
      m['dart_off_min'] = now.timeZoneOffset.inMinutes;
      if (_lastCheck != null) m['loc_probe'] = _lastCheck;
      return m;
    } catch (e) {
      debugPrint('ThemeProbe: snapshot failed — $e');
      return null;
    }
  }

  /// Строка снимка в app_log. [reason] — `start` или `resume`; возврат из
  /// фона чаще [kResumeGapMs] пропускается. Возвращает снимок (main берёт
  /// из него версию SDK), null — пропущено или канал не ответил.
  static Future<Map<String, dynamic>?> log(String reason) async {
    final last = _lastLog;
    if (reason == 'resume' &&
        last != null &&
        last.elapsedMilliseconds < kResumeGapMs) {
      return null;
    }
    _lastLog = Stopwatch()..start();
    final m = await snapshot();
    if (m != null) debugPrint('ThemeProbe: $reason ${describe(m)}');
    return m;
  }

  /// Итог последней пробы этого процесса — в metadata.json экспорта
  /// ([snapshot]). Процесс умер — итога нет, строки остаются только в
  /// журнале того же процесса: экспорт делается в том же сеансе.
  static Map<String, dynamic>? _lastCheck;

  /// Кнопка «Проверить местоположение». Возвращает строки итога (они же
  /// уходят в app_log): первая — снимок, дальше `LocProbe: …`.
  static Future<String> checkLocation() async {
    String line;
    var probe = const <String>[];
    try {
      final raw = await _ch
          .invokeMethod<Object?>('checkLocation')
          .timeout(kCheckTimeout);
      final m = _deep(raw);
      if (m is Map<String, dynamic>) {
        line = checkLine(m);
        probe = probeLines(m);
        if (probe.isNotEmpty) {
          _lastCheck = <String, dynamic>{
            'at': DateTime.now().toIso8601String(),
            'fixes': m['fixes'],
            'sec': m['sec'],
          };
        }
      } else {
        line = 'error=no answer';
      }
    } on TimeoutException {
      line = 'error=timeout';
    } catch (e) {
      line = 'error=$e';
    }
    debugPrint('ThemeProbe: location check $line');
    for (final l in probe) {
      debugPrint(l);
    }
    return [line, ...probe].join('\n');
  }

  /// Экран диагностики закрыт: Kotlin снимает подписки идущей пробы, её
  /// ответ — error=cancelled.
  static void cancelCheck() {
    _ch.invokeMethod<void>('cancelCheck').catchError((_) {});
  }

  // ── форматирование (чистые функции, покрыты тестом) ──

  @visibleForTesting
  static String describe(Map<String, dynamic> m) {
    final b = StringBuffer()
      ..write('sdk=${m['sdk'] ?? '-'}')
      ..write(' uimode=${m['ui_night'] ?? '-'}')
      ..write(' uimgr=${uiMgrName(m['ui_mgr_night'])}')
      ..write(' tz=${m['tz_id'] ?? '-'}')
      ..write(' off=${offName(m['tz_off_min'])}')
      ..write(' dst=${m['tz_dst'] ?? '-'}')
      ..write(' dart_off=${offName(m['dart_off_min'])}')
      ..write(' auto_time=${m['auto_time'] ?? '-'}')
      ..write(' auto_tz=${m['auto_tz'] ?? '-'}')
      ..write(' loc_on=${m['loc_on'] ?? '-'}')
      ..write(' coarse=${m['coarse'] ?? '-'}')
      ..write(' fine=${m['fine'] ?? '-'}');
    final ps = m['providers'];
    if (ps is List) {
      b.write(' providers=');
      b.write(ps.whereType<Map>().map(_provider).join(','));
    } else if (m['loc'] != null) {
      b.write(' loc=${m['loc']}');
    }
    return b.toString();
  }

  @visibleForTesting
  static String eventLine(Map<String, dynamic> m) {
    switch (m['kind']) {
      case 'time':
        final a = '${m['action'] ?? '-'}'
            .replaceFirst('android.intent.action.', '');
        return 'time changed action=$a jump=${m['jump_ms'] ?? '-'}ms '
            'tz=${m['tz_id'] ?? '-'} off=${offName(m['tz_off_min'])}';
      case 'uimode':
        return 'uiMode changed uimode=${m['ui_night'] ?? '-'} '
            'uimgr=${uiMgrName(m['ui_mgr_night'])}';
      default:
        return 'event ${m['kind'] ?? '-'} ${m['what'] ?? ''}'.trimRight();
    }
  }

  @visibleForTesting
  static String checkLine(Map<String, dynamic> m) {
    if (m['ok'] != true) return 'error=${m['error'] ?? '-'}';
    final b = StringBuffer('asked=${m['asked'] ?? '-'} '
        'granted=${m['granted'] ?? '-'}');
    final snap = m['snapshot'];
    if (snap is Map<String, dynamic>) b.write(' ${describe(snap)}');
    return b.toString();
  }

  /// Строки `LocProbe:` — по одной на источник и одна на ключи системы.
  /// Пусто, если проба не дошла до источников (отказ, отмена, ошибка).
  @visibleForTesting
  static List<String> probeLines(Map<String, dynamic> m) {
    final fx = m['fixes'];
    if (m['ok'] != true || fx is! List) return const [];
    final sec = m['sec'];
    return [
      for (final f in fx.whereType<Map>()) 'LocProbe: ${_fix(f)}',
      if (sec is Map)
        'LocProbe: sec ${sec.entries.map((e) => '${e.key}=${_secure(e.value)}').join(' ')}',
    ];
  }

  @visibleForTesting
  static String uiMgrName(Object? v) => switch (v) {
        0 => 'auto',
        1 => 'no',
        2 => 'yes',
        3 => 'custom',
        null => '-',
        _ => '$v',
      };

  @visibleForTesting
  static String offName(Object? v) {
    if (v is! int) return '-';
    return v >= 0 ? '+$v' : '$v';
  }

  static String _provider(Map p) {
    final en = p['enabled'] == true
        ? 'on'
        : p['enabled'] == false
            ? 'off'
            : '?';
    final last = '${p['last'] ?? '-'}';
    final tail = last == 'ok'
        ? 'ok/${p['age_s'] ?? '?'}s/${p['acc_m'] ?? '?'}m'
        : last;
    return '${p['name']}:$en:$tail';
  }

  static String _fix(Map f) {
    final b = StringBuffer('${f['name']} en=${f['en'] ?? '-'} '
        'sub=${f['sub'] ?? '-'} fix=${f['fix'] ?? '-'}');
    if (f['fix'] == 'yes') {
      b.write(' t=${f['t_s'] ?? '?'}s age=${f['age_s'] ?? '?'}s '
          'acc=${f['acc_m'] ?? '?'}');
    }
    if (f['disabled_cb'] == true) b.write(' disabled_cb=yes');
    return b.toString();
  }

  /// Значение, «ключ не задан» и ошибка чтения — три разных вида. Пустая
  /// строка видна кавычками.
  static String _secure(Object? v) {
    if (v is! Map) return '-';
    return switch (v['state']) {
      'ok' => '${v['value']}'.isEmpty ? '""' : '${v['value']}',
      'null' => 'null',
      _ => 'error(${v['value'] ?? '-'})',
    };
  }

  /// Канал отдаёт Map<Object?, Object?> и List<Object?>; для строк и
  /// для JsonEncoder экспорта — Map<String, dynamic> на всю глубину.
  static Object? _deep(Object? v) {
    if (v is Map) {
      return <String, dynamic>{
        for (final e in v.entries) '${e.key}': _deep(e.value),
      };
    }
    if (v is List) return [for (final x in v) _deep(x)];
    return v;
  }
}
