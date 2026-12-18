// v0.2.47+246 — формат строк зонда источников темы (lib/services/
// theme_probe.dart). Строки разбираются по экспорту после поездки, поэтому
// формат держит тест: ключи на месте, координат нет, пустые поля — «-».

import 'package:flutter_test/flutter_test.dart';

import 'package:bz5_companion/services/theme_probe.dart';

void main() {
  final snap = <String, dynamic>{
    'sdk': 32,
    'ui_night': 'no',
    'ui_mgr_night': 1,
    'tz_id': 'Europe/Minsk',
    'tz_off_min': 180,
    'tz_dst': false,
    'dart_off_min': 180,
    'auto_time': 1,
    'auto_tz': 0,
    'loc_on': true,
    'coarse': 'denied',
    'fine': 'denied',
    'providers': [
      {'name': 'passive', 'enabled': true, 'last': 'no_perm'},
      {'name': 'gps', 'enabled': true, 'last': 'ok', 'age_s': 12, 'acc_m': 25},
      {'name': 'network', 'enabled': false, 'last': 'none'},
    ],
  };

  test('снимок: все поля по порядку, провайдеры через запятую', () {
    expect(
        ThemeProbe.describe(snap),
        'sdk=32 uimode=no uimgr=no tz=Europe/Minsk off=+180 dst=false '
        'dart_off=+180 auto_time=1 auto_tz=0 loc_on=true coarse=denied '
        'fine=denied providers=passive:on:no_perm,gps:on:ok/12s/25m,'
        'network:off:none');
  });

  test('пустой снимок не падает, поля — «-»', () {
    expect(
        ThemeProbe.describe(<String, dynamic>{'loc': 'no_service'}),
        'sdk=- uimode=- uimgr=- tz=- off=- dst=- dart_off=- auto_time=- '
        'auto_tz=- loc_on=- coarse=- fine=- loc=no_service');
  });

  test('события: смена времени и ночного режима', () {
    expect(
        ThemeProbe.eventLine(<String, dynamic>{
          'kind': 'time',
          'action': 'android.intent.action.TIME_SET',
          'jump_ms': 41230,
          'tz_id': 'Europe/Minsk',
          'tz_off_min': 180,
        }),
        'time changed action=TIME_SET jump=41230ms tz=Europe/Minsk off=+180');
    expect(
        ThemeProbe.eventLine(
            <String, dynamic>{'kind': 'uimode', 'ui_night': 'yes', 'ui_mgr_night': 0}),
        'uiMode changed uimode=yes uimgr=auto');
  });

  test('кнопка: итог с точками, отказ, ошибка', () {
    expect(
        ThemeProbe.checkLine(<String, dynamic>{
          'ok': true,
          'asked': true,
          'granted': true,
          'snapshot': <String, dynamic>{'loc': 'no_service'},
          'fixes': [
            {'name': 'gps', 'fix': 'ok', 'after_ms': 3200, 'acc_m': 12, 'age_s': 0},
            {'name': 'network', 'fix': 'timeout'},
          ],
        }),
        endsWith('loc=no_service fixes=gps:ok/3200ms/12m/0s,network:timeout'));
    expect(
        ThemeProbe.checkLine(
            <String, dynamic>{'ok': true, 'asked': true, 'granted': false}),
        'asked=true granted=false');
    expect(ThemeProbe.checkLine(<String, dynamic>{'ok': false, 'error': 'busy'}),
        'error=busy');
  });

  test('смещение со знаком, отрицательное и нулевое', () {
    expect(ThemeProbe.offName(-300), '-300');
    expect(ThemeProbe.offName(0), '+0');
    expect(ThemeProbe.offName(null), '-');
    expect(ThemeProbe.uiMgrName(3), 'custom');
    expect(ThemeProbe.uiMgrName(7), '7');
  });
}
