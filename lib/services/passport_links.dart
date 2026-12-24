/// v0.2.55+254 — ССЫЛКИ НА ПАСПОРТ БАТАРЕИ (CLIENT_API.md, раздел 4.5).
///
/// Страницу и числа для неё делает сервер по данным облака. Приложение
/// создаёт ссылку, показывает действующие, продлевает и отключает, а PDF
/// с QR-кодом собирает из чисел самой ссылки.
///
/// Список живёт в памяти: он принадлежит машине в облаке и одинаков на
/// голове и телефоне. На диске только `client_uuid` незаконченного
/// создания: с ним повтор после обрыва связи вернёт ту же ссылку, а не
/// сделает вторую.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/battery_code.dart';
import '../data/uuid_v7.dart';
import 'cloud_sync_service.dart';

/// Одна действующая ссылка.
class PassportLink {
  const PassportLink({
    required this.id,
    required this.clientUuid,
    required this.url,
    required this.computedAt,
    required this.expiresAt,
  });

  final String id;
  final String? clientUuid;
  final String url;

  /// Когда сервер посчитал числа; продление их не меняет.
  final DateTime computedAt;
  final DateTime expiresAt;

  /// null — в ответе нет того, без чего ссылку не показать.
  static PassportLink? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], url = j['url'];
    final computed = DateTime.tryParse('${j['computed_at']}');
    final expires = DateTime.tryParse('${j['expires_at']}');
    if (id is! String || url is! String || computed == null ||
        expires == null) {
      return null;
    }
    return PassportLink(
      id: id,
      clientUuid: j['client_uuid'] as String?,
      url: url,
      computedAt: computed.toLocal(),
      expiresAt: expires.toLocal(),
    );
  }
}

class PassportLinksService extends ChangeNotifier {
  PassportLinksService(this._cloud, {required Future<String?> Function() zone})
      : _zone = zone;

  final CloudSyncService _cloud;

  /// Пояс машины именем IANA: сервер считает по нему дни и месяцы.
  final Future<String?> Function() _zone;

  static const String pendingKey = 'passport_link_uuid';
  static const String _path = '/v2/passport/links';

  /// Сколько ждать отправки накопленного перед созданием. Дольше не
  /// держим: по какое число данные, видно в самом паспорте.
  static const Duration kSyncWait = Duration(seconds: 60);

  List<PassportLink>? _links;

  /// null — список ещё не получен.
  List<PassportLink>? get links => _links;

  bool _busy = false;
  bool get busy => _busy;

  String? _error;

  /// Код последней ошибки; слова к нему — у экрана.
  String? get error => _error;

  /// Числа ссылок, созданных в этот запуск: PDF без второго запроса.
  final Map<String, Map<String, dynamic>> _passports = {};

  Future<void> refresh() => _run('list', _list);

  Future<void> create(BatteryInfo? battery) =>
      _run('create', () => _create(battery));

  Future<void> extend(PassportLink link) => _run('extend', () async {
        final r = await _cloud.passportCall('POST', '$_path/${link.id}/extend');
        if (r.error == 'link_not_found') return _gone(link);
        final next = r.error == null ? PassportLink.fromJson(r.body) : null;
        if (next == null) return r.error ?? 'bad_answer';
        _links = [
          for (final l in _links ?? const <PassportLink>[])
            l.id == link.id ? next : l
        ];
        return null;
      });

  Future<void> revoke(PassportLink link) => _run('revoke', () async {
        final r = await _cloud.passportCall('DELETE', '$_path/${link.id}');
        // Ссылки уже нет — это и просили.
        if (r.error != null && r.error != 'link_not_found') return r.error;
        _drop(link);
        return null;
      });

  /// Числа этой ссылки; null — не получены, причина в [error].
  Future<Map<String, dynamic>?> passportOf(PassportLink link) async {
    final known = _passports[link.id];
    if (known != null) return known;
    await _run('get', () async {
      final r = await _cloud.passportCall('GET', '$_path/${link.id}');
      if (r.error == 'link_not_found') return _gone(link);
      final p = r.body['passport'];
      if (r.error != null || p is! Map<String, dynamic>) {
        return r.error ?? 'bad_answer';
      }
      _passports[link.id] = p;
      return null;
    });
    return _passports[link.id];
  }

  // ── внутри ──

  /// Одно действие за раз. [body] возвращает код ошибки или null.
  Future<void> _run(String what, Future<String?> Function() body) async {
    if (_busy) return;
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      _error = await body();
    } catch (e) {
      debugPrint('PassportLink: $what failed — $e');
      _error = 'bad_answer';
    }
    _busy = false;
    debugPrint('PassportLink: $what ${_error ?? 'ok'}, '
        'links ${_links?.length ?? '-'}');
    notifyListeners();
  }

  Future<String?> _list() async {
    final r = await _cloud.passportCall('GET', _path);
    final raw = r.body['links'];
    if (r.error != null || raw is! List) return r.error ?? 'bad_answer';
    final got = raw.map(PassportLink.fromJson).whereType<PassportLink>();
    _links = got.toList()..sort((a, b) => b.computedAt.compareTo(a.computedAt));
    // Ответ на создание потерялся, а ссылка есть: следующее создание
    // должно сделать новую, а не вернуть эту.
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getString(pendingKey);
    if (pending != null && got.any((l) => l.clientUuid == pending)) {
      await prefs.remove(pendingKey);
    }
    return null;
  }

  Future<String?> _create(BatteryInfo? battery) async {
    final tz = await _zone();
    if (tz == null) return 'bad_timezone';
    await _sendPending();
    final prefs = await SharedPreferences.getInstance();
    var uuid = prefs.getString(pendingKey) ?? uuidV7();
    for (var attempt = 0;; attempt++) {
      await prefs.setString(pendingKey, uuid);
      final r = await _cloud.passportCall('POST', _path, json: {
        'client_uuid': uuid,
        'tz': tz,
        if (batteryInfoJson(battery) case final Object b) 'battery': b,
      });
      // Незаконченное создание удалось когда-то раньше, и ту ссылку уже
      // отключили: нужен новый номер.
      if (r.error == 'link_inactive' && attempt == 0) {
        uuid = uuidV7();
        continue;
      }
      if (r.error != null) return r.error;
      final link = PassportLink.fromJson(r.body);
      final passport = r.body['passport'];
      if (link == null || passport is! Map<String, dynamic>) {
        return 'bad_answer';
      }
      await prefs.remove(pendingKey);
      _passports[link.id] = passport;
      _links = [
        link,
        for (final l in _links ?? const <PassportLink>[])
          if (l.id != link.id) l
      ];
      return null;
    }
  }

  /// Отправить накопленное: числа сервер берёт из облака. Идущий обмен
  /// дождаться — второй рядом с ним не начнётся.
  Future<void> _sendPending() async {
    final until = DateTime.now().add(kSyncWait);
    while (_cloud.status == CloudSyncStatus.syncing &&
        DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final left = until.difference(DateTime.now());
    if (left <= Duration.zero) return;
    await _cloud
        .syncOnce(reason: 'passport-link')
        .timeout(left, onTimeout: () {});
  }

  String _gone(PassportLink link) {
    _drop(link);
    return 'link_not_found';
  }

  void _drop(PassportLink link) {
    _passports.remove(link.id);
    _links = [
      for (final l in _links ?? const <PassportLink>[])
        if (l.id != link.id) l
    ];
  }
}
