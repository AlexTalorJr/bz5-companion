/// v0.2.55+254 — ОТКУДА ПРИЛОЖЕНИЕ ЗНАЕТ БАТАРЕЮ.
///
/// Голова: код приходит из потока HAL, не пришёл — читается один раз за
/// процесс. Хранится в настройках этого устройства, в архив не едет.
/// Телефон: дата и тип приезжают с поездками (`trips.extra`, ключ `bat`),
/// сам код — нет.
///
/// В журнал пишется только итог разбора, код — никогда.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/battery_code.dart';
import '../data/database.dart';

class BatteryCodeService {
  BatteryCodeService(this._db, {required Future<String?> Function() read})
      : _read = read;

  final AppDatabase _db;

  /// Голова? Колбэк из main.dart (HAL), сервис HAL не знает.
  bool Function()? headUnitCheck;
  bool get _onHead => headUnitCheck?.call() ?? false;

  /// Разовое чтение кода из машины.
  final Future<String?> Function() _read;

  static const String prefsKey = 'battery_code';

  BatteryCode? _code;
  Future<void>? _loading;
  bool _readTried = false;
  bool _badLogged = false;

  /// Код целиком — только для PDF, по выключателю. null на телефоне.
  String? get code => _code?.code;

  Future<void> _load() => _loading ??= () async {
        final prefs = await SharedPreferences.getInstance();
        final s = prefs.getString(prefsKey);
        if (s != null) _code ??= BatteryCode.parse(s);
      }();

  /// Строка от машины. [src] — откуда: `event` или `get`.
  Future<void> offer(String raw, String src) async {
    await _load();
    final c = BatteryCode.parse(raw);
    if (c == null) {
      if (!_badLogged) {
        _badLogged = true;
        debugPrint('BatteryCode: not recognised, src=$src '
            'len=${raw.length}');
      }
      return;
    }
    if (c.code == _code?.code) return;
    _code = c;
    debugPrint('BatteryCode: src=$src made=${batteryMadeDay(c.info) ?? '-'} '
        'type=${c.info.type ?? '-'}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefsKey, c.code);
  }

  /// Дата и тип: из своего кода, иначе из последней поездки, где они есть.
  Future<BatteryInfo?> info() async {
    try {
      await _load();
      if (_code == null && _onHead && !_readTried) {
        _readTried = true;
        final raw = await _read();
        if (raw != null) await offer(raw, 'get');
      }
      final own = _code;
      if (own != null) return own.info;
      final extra = await _db.latestTripExtraWith('bat');
      if (extra == null) return null;
      return parseBatteryInfo((jsonDecode(extra) as Map)['bat']);
    } catch (e) {
      debugPrint('BatteryCode: not read — $e');
      return null;
    }
  }

  /// Кусок `trips.extra` этой поездки; null — писать нечего.
  Future<String?> tripPatch() async {
    if (!_onHead) return null;
    final b = batteryInfoJson(await info());
    return b == null ? null : jsonEncode({'v': 1, 'bat': b});
  }
}
