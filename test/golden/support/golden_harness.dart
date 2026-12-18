// v0.2.47+246 — общий стенд golden-тестов.
//
// Три устройства. Голова BZ5 — измеренная геометрия из metadata.json
// 26.08 (lib/widgets/responsive.dart): 1280 × 656 dp при dpr 1,5. Число
// 2175 × 1224 из задания устарело с +213 и здесь не используется. BZ3 —
// 720 × 1106 dp (поле владельца, band_card.dart), телефон — 411 × 891 dp.
//
// Тема — buildDarkTheme() из приложения, та же функция, что в
// MaterialApp. Шрифт тестовый (квадраты Ahem): сравниваются цвет и
// разметка, начертание — нет. Язык строк — русский, как у владельца.
//
// Эталоны в репозиторий не коммитятся (.gitignore): в +246 CI снимает
// их и выкладывает артефактом, с +247 сравнивает с родительским
// коммитом в том же прогоне.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import 'package:bz5_companion/l10n/strings.dart';
import 'package:bz5_companion/theme/app_theme.dart';

class GoldenDevice {
  final String name;
  final Size dp;
  final double dpr;
  const GoldenDevice(this.name, this.dp, this.dpr);
}

const kPhone = GoldenDevice('phone', Size(411, 891), 1.0);
const kBz5 = GoldenDevice('bz5', Size(1280, 656), 1.5);
const kBz3 = GoldenDevice('bz3', Size(720, 1106), 1.0);
const kDevices = <GoldenDevice>[kPhone, kBz5, kBz3];

/// Строит [body] на экране [device] в теме приложения и даёт кадрам
/// анимаций дойти до конца. pumpAndSettle не используется: бесконечная
/// анимация (индикатор) подвесила бы тест, а не провалила.
Future<void> pumpGolden(
  WidgetTester tester, {
  required GoldenDevice device,
  required Widget body,
  List<SingleChildWidget> providers = const [],
  bool scaffold = true,
}) async {
  tester.view.physicalSize = device.dp * device.dpr;
  tester.view.devicePixelRatio = device.dpr;
  addTearDown(tester.view.reset);
  final previous = S.locale;
  S.locale = 'ru';
  addTearDown(() => S.locale = previous);
  Widget app = MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildDarkTheme(),
    home: scaffold
        ? Scaffold(
            body: SafeArea(
              child: Align(alignment: Alignment.topLeft, child: body),
            ),
          )
        : body,
  );
  if (providers.isNotEmpty) {
    app = MultiProvider(providers: providers, child: app);
  }
  await tester.pumpWidget(app);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 500));
}

/// Имя файла эталона: `goldens/<цель>_<устройство>.png` рядом с тестом.
String goldenPath(String target, GoldenDevice device) =>
    'goldens/${target}_${device.name}.png';
