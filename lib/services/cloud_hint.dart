/// v0.2.56+255 — напоминание, что история хранится только на этом
/// устройстве. Здесь одно решение: спрятано ли оно кнопкой «Не сейчас».
/// Когда его показывать, решает карточка (widgets/cloud_hint_card.dart).
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CloudHintService extends ChangeNotifier {
  /// Едет в архиве (ImportService.ownerKeys): каждое обновление головы идёт
  /// через удаление, и без этого «Не сейчас» забывалось бы.
  static const String hiddenKey = 'cloud_hint_hidden_at';

  /// Решение владельца 25.12: напомнить снова через 30 дней.
  static const Duration hideFor = Duration(days: 30);

  DateTime? _hiddenAt;
  bool _loaded = false;
  bool _noted = false;

  Future<void> load() async {
    final ms = (await SharedPreferences.getInstance()).getInt(hiddenKey);
    // Нажатое, пока шло чтение, новее прочитанного.
    if (ms != null) _hiddenAt ??= DateTime.fromMillisecondsSinceEpoch(ms);
    _loaded = true;
    notifyListeners();
  }

  /// До чтения настроек — спрятано: иначе карточка мелькнула бы.
  bool hidden(DateTime now) => !_loaded || hiddenAtNow(_hiddenAt, now);

  /// Часы головы бывают неверны в обе стороны, поэтому считается
  /// расстояние между датами: отметка из далёкого будущего не прячет
  /// карточку навсегда.
  static bool hiddenAtNow(DateTime? at, DateTime now) =>
      at != null && now.difference(at).abs() < hideFor;

  Future<void> hide(DateTime now) async {
    _hiddenAt = now;
    notifyListeners();
    debugPrint('CloudHint: later, hidden for ${hideFor.inDays} d');
    await (await SharedPreferences.getInstance())
        .setInt(hiddenKey, now.millisecondsSinceEpoch);
  }

  /// Одна строка в журнал за запуск.
  void noteShown() {
    if (_noted) return;
    _noted = true;
    debugPrint('CloudHint: shown');
  }
}
