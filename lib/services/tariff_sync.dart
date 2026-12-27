/// v0.2.58+257 — КОПИЯ ТАРИФА В ОБЛАКЕ (CLIENT_API §4.6).
///
/// Тариф живёт на устройстве (CostSettings): без аккаунта, без сети и при
/// любой ошибке здесь ничего не меняется. Облако держит одну запись на
/// машину с номером `rev`, который ставит сервер.
///
/// Порядок всегда один: сначала прочитать, потом решать.
///  * Записи нет — её создаёт голова. Телефон создаёт, только если головы у
///    машины нет или владелец сейчас изменил тариф на телефоне: старый
///    тариф телефона не должен опередить голову.
///  * Запись есть, здесь ничего не менялось — действует она. Поэтому старый
///    архив не вернёт старые цены.
///  * Здесь есть правка — в запись переносятся только изменённые части.
///
/// Сетью и таймерами владеет CloudSyncService, сюда он отдаёт один вызов.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cost_settings.dart';

/// Один запрос без повторов; ошибка — код сервера, `no_connection` или
/// `http_<код>`.
typedef TariffCall
    = Future<({Map<String, dynamic> body, String? error})> Function(
        String method, String path,
        {Map<String, Object?>? json});

class TariffSync {
  TariffSync(TariffCall call) : _call = call;

  final TariffCall _call;

  /// Номер записи, с которой этот тариф совпадал в последний раз. Едет в
  /// архиве вместе с тарифом.
  static const String revKey = 'tariff_rev';

  /// Правки, сделанные до привязки к нынешней записи в облаке.
  static const String priorKey = 'tariff_dirty_prior';

  static const String path = '/v2/tariff';
  static const Duration every = Duration(minutes: 5);

  /// Тариф устройства; отдаёт main.dart. null — обмена нет.
  CostSettings? settings;

  /// Сколько прошло с последнего законченного обмена или отказа сервера.
  Stopwatch? _since;
  bool _refused = false;

  /// Устройство привязали (в том числе заново, после переустановки).
  /// Неотправленная правка из архива уйдёт, только если запись в облаке с
  /// тех пор не менялась: иначе она старее записи.
  Future<void> reset() async {
    _since = null;
    _refused = false;
    try {
      final s = settings;
      final prefs = await SharedPreferences.getInstance();
      // Тариф мог ещё не загрузиться — правки берутся оттуда, где лежат.
      final now = s != null && s.isLoaded
          ? s.unsent.join(',')
          : prefs.getString(CostSettings.unsentKey) ?? '';
      if (now.isEmpty) return;
      final before = prefs.getString(priorKey) ?? '';
      await prefs.setString(priorKey, before.isEmpty ? now : '$before,$now');
      if (s != null && s.isLoaded) {
        await s.setUnsent({});
      } else {
        await prefs.remove(CostSettings.unsentKey);
      }
    } catch (e) {
      debugPrint('Tariff: state not reset — $e');
    }
  }

  /// Раз в [every], с неотправленной правкой — в каждом цикле. [phoneAlone]
  /// — это телефон, и головы у машины нет.
  Future<void> sync({required bool headUnit, required bool phoneAlone}) async {
    final s = settings;
    if (s == null || !s.isLoaded) return;
    final w = _since;
    final due = w == null || w.elapsed >= every;
    if (!due && (_refused || s.unsent.isEmpty)) return;
    try {
      await _pass(s, headUnit: headUnit, phoneAlone: phoneAlone);
    } catch (e) {
      // Непонятный ответ: тариф устройства цел, спросить позже.
      _refuse('$e');
    }
  }

  void _refuse(String why) {
    _since = Stopwatch()..start();
    _refused = true;
    debugPrint('Tariff: not synced — $why');
  }

  Future<void> _pass(CostSettings s,
      {required bool headUnit, required bool phoneAlone}) async {
    final got = await _call('GET', path);
    if (got.error != null) {
      // Связи нет — попробовать в следующем цикле.
      if (got.error != 'no_connection') _refuse('read ${got.error}');
      return;
    }
    if (!got.body.containsKey('tariff')) return _refuse('read: no tariff key');
    final cloud = got.body['tariff'] as Map<String, dynamic>?;
    final prefs = await SharedPreferences.getInstance();
    final rev = prefs.getInt(revKey);

    final prior = {
      for (final p in (prefs.getString(priorKey) ?? '').split(','))
        if (kTariffParts.contains(p)) p
    };
    if (prior.isNotEmpty) {
      if (cloud != null && rev != null && cloud['rev'] == rev) {
        await s.setUnsent({...s.unsent, ...prior});
      }
      await prefs.remove(priorKey);
    }
    // Первая встреча головы с записью, которую создал телефон: пустая часть
    // записи не значит, что владелец убрал цены, — на телефоне их могло не
    // быть вовсе.
    if (headUnit && cloud != null && rev == null) {
      final mine = s.toCloud();
      await s.setUnsent({
        ...s.unsent,
        for (final p in const ['home', 'tariffs'])
          if ((cloud[p] as List).isEmpty && (mine[p] as List).isNotEmpty) p,
      });
    }

    if (cloud == null) {
      // Номер относился к записи, которой больше нет.
      await prefs.remove(revKey);
      if (!s.hasPrices) {
        // Копировать нечего; правка вроде символа валюты записи не создаёт.
        if (s.unsent.isNotEmpty) await s.setUnsent({});
        return _done();
      }
      if (!headUnit && !phoneAlone && s.unsent.isEmpty) return _done();
      return _send(s, prefs, s.toCloud(), null);
    }
    if (s.unsent.isEmpty) {
      final changed = await s.applyCloud(cloud);
      if (s.unsent.isNotEmpty) return; // изменили, пока шёл запрос
      await prefs.setInt(revKey, cloud['rev'] as int);
      if (changed) debugPrint('Tariff: taken from the cloud, rev ${cloud['rev']}');
      return _done();
    }
    final mine = s.toCloud();
    return _send(
        s,
        prefs,
        {
          for (final p in kTariffParts)
            p: s.unsent.contains(p) ? mine[p] : cloud[p]
        },
        cloud['rev'] as int);
  }

  void _done() {
    _since = Stopwatch()..start();
    _refused = false;
  }

  Future<void> _send(CostSettings s, SharedPreferences prefs,
      Map<String, Object?> body, int? rev) async {
    final sent = await _call('PUT', path, json: {'rev': rev, ...body});
    if (sent.error != null) {
      // Запись сменилась между чтением и отправкой: правка остаётся
      // неотправленной, следующий цикл прочитает новую и повторит.
      if (sent.error == 'stale_rev' || sent.error == 'no_connection') return;
      return _refuse('send ${sent.error}');
    }
    final saved = sent.body['tariff'] as Map<String, dynamic>;
    // Снять отметки только с того, что за время запроса не менялось.
    final now = s.toCloud();
    await s.setUnsent({
      for (final p in s.unsent)
        if (jsonEncode(now[p]) != jsonEncode(body[p])) p
    });
    await prefs.setInt(revKey, saved['rev'] as int);
    // Остальные части могли прийти из записи.
    await s.applyCloud(saved);
    debugPrint('Tariff: sent, rev ${saved['rev']}');
    _done();
  }
}
