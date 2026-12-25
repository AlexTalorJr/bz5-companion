// v0.2.56+255 — температура и даты на экранах, «Не сейчас» на карточке про
// облако, тексты для человека без регистрации.
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bz5_companion/data/atlas_projection.dart';
import 'package:bz5_companion/l10n/format.dart';
import 'package:bz5_companion/l10n/strings.dart';
import 'package:bz5_companion/services/cloud_hint.dart';
import 'package:bz5_companion/services/import_service.dart';

void main() {
  group('температура', () {
    test('минус виден, плюс — только где просили', () {
      expect(tempText(-4), '−4°C');
      expect(tempText(-4, plus: true), '−4°C');
      expect(tempText(12, plus: true), '+12°C');
      expect(tempText(12), '12°C');
    });
    test('дробь округляется, а не отбрасывается', () {
      expect(tempText(-4.6), '−5°C');
      expect(tempText(21.6), '22°C');
      expect(tempText(-4.6, digits: 1), '−4.6°C');
    });
    test('ноль без знака', () {
      expect(tempText(-0.4, plus: true), '0°C');
      expect(tempText(0.4, plus: true), '0°C');
      expect(tempText(-0.04, digits: 1), '0.0°C');
    });
    test('диапазон не читается как минус', () {
      expect(tempRange(-4, -1), '−4…−1°C');
      expect(tempRange(-4.4, -4.1), '−4°C');
      expect(tempRange(-19, 43, digits: 1, unit: ' °C'), '−19.0…43.0 °C');
      expect(tempRange(18, 24, plus: true), '+18…+24°C');
    });
    test('окна атласа', () {
      expect(atlasWindowLabel(-20), '≤ −20');
      expect(atlasWindowLabel(-10), '−10…−5');
      expect(atlasWindowLabel(-5), '−5…0');
      expect(atlasWindowLabel(20), '20…25');
    });
  });

  group('даты', () {
    final previous = S.locale;
    tearDown(() => S.locale = previous);
    test('месяцы на языке приложения', () async {
      await initializeDateFormatting('ru');
      final t = DateTime(2026, 12, 23, 8, 5);
      S.locale = 'ru';
      expect(localDate('d MMMM y, HH:mm', t), '23 декабря 2026, 08:05');
      expect(localDate('d MMM HH:mm', t), '23 дек. 08:05');
      S.locale = 'en';
      expect(localDate('d MMMM y, HH:mm', t), '23 December 2026, 08:05');
    });
  });

  group('«Не сейчас»', () {
    final now = DateTime(2026, 12, 25, 12);
    test('30 дней, потом снова', () {
      expect(CloudHintService.hiddenAtNow(null, now), isFalse);
      expect(CloudHintService.hiddenAtNow(now, now), isTrue);
      expect(
          CloudHintService.hiddenAtNow(
              now.subtract(const Duration(days: 29)), now),
          isTrue);
      expect(
          CloudHintService.hiddenAtNow(
              now.subtract(const Duration(days: 30)), now),
          isFalse);
    });
    test('неверные часы не прячут навсегда', () {
      expect(CloudHintService.hiddenAtNow(DateTime(2099), now), isFalse);
      expect(CloudHintService.hiddenAtNow(DateTime(1970), now), isFalse);
      expect(
          CloudHintService.hiddenAtNow(now.add(const Duration(hours: 3)), now),
          isTrue);
    });
    test('помнится после перезапуска; до чтения карточки нет', () async {
      SharedPreferences.setMockInitialValues({});
      final a = CloudHintService();
      expect(a.hidden(now), isTrue);
      await a.load();
      expect(a.hidden(now), isFalse);
      await a.hide(now);
      expect(a.hidden(now), isTrue);
      final b = CloudHintService();
      await b.load();
      expect(b.hidden(now), isTrue);
      expect(b.hidden(now.add(const Duration(days: 31))), isFalse);
    });
    test('едет в архиве', () {
      expect(ImportService.ownerKeys, contains(CloudHintService.hiddenKey));
    });
  });

  group('тексты без регистрации', () {
    final previous = S.locale;
    tearDown(() => S.locale = previous);
    test('ни токена, ни владельца сервера', () {
      final bad = RegExp(r'токен|владел|token|owner|bridge',
          caseSensitive: false);
      for (final locale in ['ru', 'en']) {
        S.locale = locale;
        for (final k in [
          'cloud.hint.text',
          'cloud.hint.save',
          'cloud.hint.signin',
          'cloud.intro',
          'cloud.register.title',
          'cloud.register.body',
          'cloud.register.button',
          'cloud.menu.disconnected',
          'cloud.disconnect.title',
          'cloud.disconnect.body',
          'account.intro',
          'account.code_sent_neutral',
          'account.err_not_allowed',
          'account.err_not_configured',
          'account.err_session',
          'account.claim_hint',
          'account.claim_no_vehicle',
          'pairing.intro_fresh',
          'pairing.intro_live',
          'pairing.paired_fresh',
          'vehicle.pairing_hint',
        ]) {
          expect(S.of(k), isNot(matches(bad)), reason: '$locale $k');
          expect(S.of(k), isNot(k), reason: 'нет текста $locale $k');
        }
      }
    });
  });
}
