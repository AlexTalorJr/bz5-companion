// v0.2.47+246 — общий стенд golden-тестов.
//
// Три устройства. Голова BZ5 — измеренная геометрия из metadata.json
// 26.08 (lib/widgets/responsive.dart): 1280 × 656 dp при dpr 1,5. Число
// 2175 × 1224 из задания устарело с +213 и здесь не используется. BZ3 —
// 720 × 1106 dp (поле владельца, band_card.dart), телефон — 411 × 891 dp.
//
// Тема — buildDarkTheme() из приложения, та же функция, что в
// MaterialApp. Язык строк — русский, как у владельца.
//
// v0.2.48+247 — ШРИФТЫ НАСТОЯЩИЕ. В +246 текст рисовался тестовым
// шрифтом (квадраты Ahem): глиф шириной в кегль, примерно вдвое шире
// цифры Roboto. На нём вилка ячейки атласа «14.6–15.7» не влезала в
// ячейку и переносилась — Golden падал на переполнении, которого на
// устройстве нет (замер ширины с Roboto — +170, комментарий в
// atlas_grid.dart). Теперь loadGoldenFonts() грузит Roboto и
// MaterialIcons из кэша Flutter SDK (bin/cache/artifacts/material_fonts)
// — те же файлы, что `flutter build` кладёт в APK. Нет файлов — тест
// падает с явным сообщением, а не снимает квадраты молча.
//
// Эталоны в репозиторий не коммитятся (.gitignore): CI снимает их на
// родительском коммите и сравнивает с текущим в том же прогоне
// (.github/workflows/golden.yml). Этот файл копируется в рабочую копию
// родителя, поэтому обязан компилироваться и на его коде: только
// buildDarkTheme() и виджеты, без AppColors.
//
// v0.2.50+249 — ДВЕ ТЕМЫ. Каждая цель снимается в тёмной теме (имя файла
// прежнее — сравнение с родителем, 0 различий) и, если задан
// --dart-define=GOLDEN_LIGHT=true и у кода есть светлая тема, в светлой
// (<цель>_<устройство>_light.png). Светлые снимки не сравниваются ни с
// чем — CI выкладывает их артефактом, владелец смотрит до установки.
// Светлая тема и провайдер темы — из support/theme_compat.dart (на
// родителе до +249 CI заменяет его заглушкой).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import 'package:bz5_companion/l10n/strings.dart';
import 'package:bz5_companion/theme/app_theme.dart';

import 'theme_compat.dart';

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

/// Темы прогона: тёмная всегда; светлая — по флагу и если она есть.
final List<bool> goldenThemes = <bool>[
  false,
  if (const bool.fromEnvironment('GOLDEN_LIGHT') && goldenLightTheme() != null)
    true,
];

/// Суффикс имени теста и файла для темы.
String themeTag(bool light) => light ? ' light' : '';

/// Строит [body] на экране [device] в теме приложения и даёт кадрам
/// анимаций дойти до конца. pumpAndSettle не используется: бесконечная
/// анимация (индикатор) подвесила бы тест, а не провалила.
Future<void> pumpGolden(
  WidgetTester tester, {
  required GoldenDevice device,
  required Widget body,
  List<SingleChildWidget> providers = const [],
  bool scaffold = true,
  bool light = false,
}) async {
  tester.view.physicalSize = device.dp * device.dpr;
  tester.view.devicePixelRatio = device.dpr;
  addTearDown(tester.view.reset);
  final previous = S.locale;
  S.locale = 'ru';
  // v0.2.57+256: русские названия месяцев, как в main(). Раньше их грузил
  // каждый файл сам, и файл без этой строки падал на первой дате.
  await initializeDateFormatting('ru');
  addTearDown(() => S.locale = previous);
  Widget app = MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: light ? goldenLightTheme()! : buildDarkTheme(),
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
String goldenPath(String target, GoldenDevice device, {bool light = false}) =>
    'goldens/${target}_${device.name}${light ? '_light' : ''}.png';


/// Каталог шрифтов Material в кэше SDK. Ищется от FLUTTER_ROOT (если
/// задан) и от пути исполняемого файла тестов: flutter_tester лежит в
/// <FLUTTER_ROOT>/bin/cache/artifacts/engine/<платформа>/.
Directory _materialFontsDir() {
  final candidates = <String>[];
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null && root.isNotEmpty) {
    candidates.add('$root/bin/cache/artifacts/material_fonts');
  }
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 6; i++) {
    candidates.add('${dir.path}/bin/cache/artifacts/material_fonts');
    candidates.add('${dir.path}/material_fonts');
    dir = dir.parent;
  }
  for (final c in candidates) {
    final d = Directory(c);
    if (d.existsSync() &&
        d.listSync().any((e) => e.path.endsWith('MaterialIcons-Regular.otf'))) {
      return d;
    }
  }
  throw StateError(
      'golden: шрифты Material не найдены (искал: ${candidates.join(', ')}). '
      'Без них снимки сняли бы тестовый шрифт — сравнение было бы ложным.');
}

bool _fontsLoaded = false;

/// Грузит Roboto (все начертания Roboto-*.ttf) и MaterialIcons в движок
/// тестов. Звать из setUpAll каждого файла golden: загрузка — настоящий
/// ввод-вывод, внутри testWidgets (поддельное время) он бы завис.
Future<void> loadGoldenFonts() async {
  if (_fontsLoaded) return;
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = _materialFontsDir();
  final files = dir.listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  final roboto = FontLoader('Roboto');
  var robotoCount = 0;
  for (final f in files) {
    final name = f.uri.pathSegments.last;
    if (name.startsWith('Roboto-') && name.endsWith('.ttf')) {
      final bytes = f.readAsBytesSync();
      roboto.addFont(Future.value(ByteData.sublistView(bytes)));
      robotoCount++;
    }
  }
  if (robotoCount == 0) {
    throw StateError('golden: в ${dir.path} нет файлов Roboto-*.ttf');
  }
  await roboto.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.sublistView(
        File('${dir.path}/MaterialIcons-Regular.otf').readAsBytesSync())));
  await icons.load();
  _fontsLoaded = true;
}
