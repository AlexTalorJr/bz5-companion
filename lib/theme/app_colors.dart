// v0.2.48+247 — ЦВЕТА ПРИЛОЖЕНИЯ: ОДИН ИСТОЧНИК.
//
// До +247 цвета стояли литералами в 40 файлах экранов (Colors.*,
// Color(0x…)) и в статических константах AtlasTokens. Теперь каждый
// цвет — токен расширения темы AppColors, экран берёт его из темы:
//
//     color: context.colors.fg.grey
//
// Группы по роли цвета: fg — текст, иконки и значения состояния;
// bg — фоны и заливки; line — рамки и разделители; chart — графики и
// CustomPainter; atlas — токены атласа (lib/theme/atlas_tokens.dart).
// Роль нужна светлой теме: серый текст и серая рамка на белом
// получают разные значения, на чёрном они были одним Colors.grey.
//
// Имя токена в группах fg/bg/line/chart — имя цвета Material, который
// стоял в коде (grey600 = Colors.grey.shade600), либо имя смысла для
// бывших шестнадцатеричных литералов. Так видно, что AppColors.dark
// равна прежним цветам бит в бит; это же сверяет гейт по диффу
// (tools/argb_diff_check.py). Одинаковые оттенки с разной ролью — разные
// токены; сводить их в общие смысловые имена — только с согласия
// владельца.
//
// v0.2.50+249 — СВЕТЛАЯ ТЕМА. У каждой группы, кроме dark, есть light:
// значение подобрано по роли токена, не инверсией. Имя осталось тёмным
// (fg.white в светлой теме — почти чёрный текст): имя говорит, какой
// цвет стоял в коде до +247, роль — какая группа. Два токена одного
// смысла в светлой теме могут совпасть. Контраст светлых пар — гейт
// tools/contrast_check.py; тёмные пары ниже порога только в отчёт.
//
// Цепочки .withValues(alpha:) / .withOpacity() остались на месте
// вызова: токен — только основа цвета.
//
// Вне lib/theme/ литералы цвета запрещены (гейт DU1, разрешён только
// Colors.transparent). Проверки яркости темы в виджетах запрещены (DU3) —
// виджет читает токен, а не режим.
import 'package:flutter/material.dart';

import 'atlas_tokens.dart';

export 'atlas_tokens.dart' show AtlasColors;

/// Передний план: текст, иконки, индикаторы, значения состояния (цвет,
/// который функция выбирает по порогу и отдаёт тексту или иконке).
@immutable
class FgColors {
  final Color white;
  final Color white70;
  final Color white60;
  final Color white54;
  final Color black87;
  final Color black54;
  final Color grey;
  final Color grey400;
  final Color grey600;
  final Color grey700;
  final Color red;
  final Color red300;
  final Color redAccent;
  final Color deepOrange;
  final Color deepOrangeAccent;
  final Color orange;
  final Color orange300;
  final Color orangeAccent;
  final Color amber;
  final Color amber900;
  final Color amberAccent;
  final Color yellowAccent;
  final Color yellowAccent700;
  final Color lightGreen;
  final Color lightGreenAccent;
  final Color green;
  final Color green300;
  final Color greenAccent;
  final Color greenAccent400;
  final Color tealAccent;
  final Color cyanAccent;
  final Color lightBlue300;
  final Color lightBlueAccent;
  final Color blue;
  final Color blue700;
  final Color blue900;
  final Color purpleAccent;
  /// Тёмный текст на светлой заливке полосы модуля (cells.dart).
  final Color onBrightFill;

  const FgColors({
    required this.white,
    required this.white70,
    required this.white60,
    required this.white54,
    required this.black87,
    required this.black54,
    required this.grey,
    required this.grey400,
    required this.grey600,
    required this.grey700,
    required this.red,
    required this.red300,
    required this.redAccent,
    required this.deepOrange,
    required this.deepOrangeAccent,
    required this.orange,
    required this.orange300,
    required this.orangeAccent,
    required this.amber,
    required this.amber900,
    required this.amberAccent,
    required this.yellowAccent,
    required this.yellowAccent700,
    required this.lightGreen,
    required this.lightGreenAccent,
    required this.green,
    required this.green300,
    required this.greenAccent,
    required this.greenAccent400,
    required this.tealAccent,
    required this.cyanAccent,
    required this.lightBlue300,
    required this.lightBlueAccent,
    required this.blue,
    required this.blue700,
    required this.blue900,
    required this.purpleAccent,
    required this.onBrightFill,
  });

  /// Тёмная тема — цвета, стоявшие в коде до +247, бит в бит.
  static const dark = FgColors(
    white: Color(0xFFFFFFFF),
    white70: Color(0xB3FFFFFF),
    white60: Color(0x99FFFFFF),
    white54: Color(0x8AFFFFFF),
    black87: Color(0xDD000000),
    black54: Color(0x8A000000),
    grey: Color(0xFF9E9E9E),
    grey400: Color(0xFFBDBDBD),
    grey600: Color(0xFF757575),
    grey700: Color(0xFF616161),
    red: Color(0xFFF44336),
    red300: Color(0xFFE57373),
    redAccent: Color(0xFFFF5252),
    deepOrange: Color(0xFFFF5722),
    deepOrangeAccent: Color(0xFFFF6E40),
    orange: Color(0xFFFF9800),
    orange300: Color(0xFFFFB74D),
    orangeAccent: Color(0xFFFFAB40),
    amber: Color(0xFFFFC107),
    amber900: Color(0xFFFF6F00),
    amberAccent: Color(0xFFFFD740),
    yellowAccent: Color(0xFFFFFF00),
    yellowAccent700: Color(0xFFFFD600),
    lightGreen: Color(0xFF8BC34A),
    lightGreenAccent: Color(0xFFB2FF59),
    green: Color(0xFF4CAF50),
    green300: Color(0xFF81C784),
    greenAccent: Color(0xFF69F0AE),
    greenAccent400: Color(0xFF00E676),
    tealAccent: Color(0xFF64FFDA),
    cyanAccent: Color(0xFF18FFFF),
    lightBlue300: Color(0xFF4FC3F7),
    lightBlueAccent: Color(0xFF40C4FF),
    blue: Color(0xFF2196F3),
    blue700: Color(0xFF1976D2),
    blue900: Color(0xFF0D47A1),
    purpleAccent: Color(0xFFE040FB),
    onBrightFill: Color(0xFF1A0A00),
  );

  /// Светлая тема (+249). Роль токена, а не инверсия: текст и значки —
  /// тот же оттенок, затемнённый до контраста 4,5 на самой тёмной светлой
  /// поверхности (tools/contrast_check.py); белый с альфой — чёрный с
  /// альфой той же лестницы; black87 — подложка подсказки графика под
  /// текстом fg.white (заметно темнее поверхности: у подсказки нет рамки);
  /// lightBlue300 — верх шкалы, где низ — blue700 (dashboard.dart), поэтому
  /// другой тон (бирюза), а не второй тёмно-синий; black54 и onBrightFill
  /// стоят на светлых заливках в обеих темах и не меняются.
  static const light = FgColors(
    white: Color(0xFF191C20),
    white70: Color(0xAE000000),
    white60: Color(0x9A000000),
    white54: Color(0x8E000000),
    black87: Color(0xFFD5D8E0),
    black54: Color(0x8A000000),
    grey: Color(0xFF55595F),
    grey400: Color(0xFF46484E),
    grey600: Color(0xFF5E6168),
    grey700: Color(0xFF60636A),
    red: Color(0xFFC4170B),
    red300: Color(0xFFBF2424),
    redAccent: Color(0xFFCA0000),
    deepOrange: Color(0xFFBB2D00),
    deepOrangeAccent: Color(0xFFBA2D00),
    orange: Color(0xFF8F5500),
    orange300: Color(0xFF8F5500),
    orangeAccent: Color(0xFF945300),
    amber: Color(0xFF7C5D00),
    amber900: Color(0xFFA34700),
    amberAccent: Color(0xFF785F00),
    yellowAccent: Color(0xFF666600),
    yellowAccent700: Color(0xFF756200),
    lightGreen: Color(0xFF4B6C24),
    lightGreenAccent: Color(0xFF3C7000),
    green: Color(0xFF306F33),
    green300: Color(0xFF327035),
    greenAccent: Color(0xFF0B7240),
    greenAccent400: Color(0xFF00733B),
    tealAccent: Color(0xFF007156),
    cyanAccent: Color(0xFF006F6F),
    lightBlue300: Color(0xFF00695C),
    lightBlueAccent: Color(0xFF006A99),
    blue: Color(0xFF0966AF),
    blue700: Color(0xFF1564B2),
    blue900: Color(0xFF0D47A1),
    purpleAccent: Color(0xFFA804C4),
    onBrightFill: Color(0xFF1A0A00),
  );

  static FgColors lerp(FgColors a, FgColors b, double t) => FgColors(
        white: Color.lerp(a.white, b.white, t)!,
        white70: Color.lerp(a.white70, b.white70, t)!,
        white60: Color.lerp(a.white60, b.white60, t)!,
        white54: Color.lerp(a.white54, b.white54, t)!,
        black87: Color.lerp(a.black87, b.black87, t)!,
        black54: Color.lerp(a.black54, b.black54, t)!,
        grey: Color.lerp(a.grey, b.grey, t)!,
        grey400: Color.lerp(a.grey400, b.grey400, t)!,
        grey600: Color.lerp(a.grey600, b.grey600, t)!,
        grey700: Color.lerp(a.grey700, b.grey700, t)!,
        red: Color.lerp(a.red, b.red, t)!,
        red300: Color.lerp(a.red300, b.red300, t)!,
        redAccent: Color.lerp(a.redAccent, b.redAccent, t)!,
        deepOrange: Color.lerp(a.deepOrange, b.deepOrange, t)!,
        deepOrangeAccent: Color.lerp(a.deepOrangeAccent, b.deepOrangeAccent, t)!,
        orange: Color.lerp(a.orange, b.orange, t)!,
        orange300: Color.lerp(a.orange300, b.orange300, t)!,
        orangeAccent: Color.lerp(a.orangeAccent, b.orangeAccent, t)!,
        amber: Color.lerp(a.amber, b.amber, t)!,
        amber900: Color.lerp(a.amber900, b.amber900, t)!,
        amberAccent: Color.lerp(a.amberAccent, b.amberAccent, t)!,
        yellowAccent: Color.lerp(a.yellowAccent, b.yellowAccent, t)!,
        yellowAccent700: Color.lerp(a.yellowAccent700, b.yellowAccent700, t)!,
        lightGreen: Color.lerp(a.lightGreen, b.lightGreen, t)!,
        lightGreenAccent: Color.lerp(a.lightGreenAccent, b.lightGreenAccent, t)!,
        green: Color.lerp(a.green, b.green, t)!,
        green300: Color.lerp(a.green300, b.green300, t)!,
        greenAccent: Color.lerp(a.greenAccent, b.greenAccent, t)!,
        greenAccent400: Color.lerp(a.greenAccent400, b.greenAccent400, t)!,
        tealAccent: Color.lerp(a.tealAccent, b.tealAccent, t)!,
        cyanAccent: Color.lerp(a.cyanAccent, b.cyanAccent, t)!,
        lightBlue300: Color.lerp(a.lightBlue300, b.lightBlue300, t)!,
        lightBlueAccent: Color.lerp(a.lightBlueAccent, b.lightBlueAccent, t)!,
        blue: Color.lerp(a.blue, b.blue, t)!,
        blue700: Color.lerp(a.blue700, b.blue700, t)!,
        blue900: Color.lerp(a.blue900, b.blue900, t)!,
        purpleAccent: Color.lerp(a.purpleAccent, b.purpleAccent, t)!,
        onBrightFill: Color.lerp(a.onBrightFill, b.onBrightFill, t)!,
      );
}

/// Фон и заливки: карточки, плашки, подложки, фон кнопок и значков.
@immutable
class BgColors {
  final Color white;
  final Color white24;
  final Color black;
  final Color grey;
  final Color grey800;
  final Color grey900;
  final Color blueGrey900;
  final Color red;
  final Color redAccent;
  final Color orange;
  final Color orange900;
  final Color orangeAccent;
  final Color amber;
  final Color amber50;
  final Color amber900;
  final Color amberAccent;
  final Color green;
  final Color green50;
  final Color green900;
  final Color greenAccent;
  final Color lightBlueAccent;
  final Color blue;
  final Color indigo900;
  /// Полоса торможения рекуперацией (driver_panels.dart).
  final Color brakeBar;
  /// Свечение полосы торможения (тень BoxShadow).
  final Color brakeGlow;

  const BgColors({
    required this.white,
    required this.white24,
    required this.black,
    required this.grey,
    required this.grey800,
    required this.grey900,
    required this.blueGrey900,
    required this.red,
    required this.redAccent,
    required this.orange,
    required this.orange900,
    required this.orangeAccent,
    required this.amber,
    required this.amber50,
    required this.amber900,
    required this.amberAccent,
    required this.green,
    required this.green50,
    required this.green900,
    required this.greenAccent,
    required this.lightBlueAccent,
    required this.blue,
    required this.indigo900,
    required this.brakeBar,
    required this.brakeGlow,
  });

  /// Тёмная тема — цвета, стоявшие в коде до +247, бит в бит.
  static const dark = BgColors(
    white: Color(0xFFFFFFFF),
    white24: Color(0x3DFFFFFF),
    black: Color(0xFF000000),
    grey: Color(0xFF9E9E9E),
    grey800: Color(0xFF424242),
    grey900: Color(0xFF212121),
    blueGrey900: Color(0xFF263238),
    red: Color(0xFFF44336),
    redAccent: Color(0xFFFF5252),
    orange: Color(0xFFFF9800),
    orange900: Color(0xFFE65100),
    orangeAccent: Color(0xFFFFAB40),
    amber: Color(0xFFFFC107),
    amber50: Color(0xFFFFF8E1),
    amber900: Color(0xFFFF6F00),
    amberAccent: Color(0xFFFFD740),
    green: Color(0xFF4CAF50),
    green50: Color(0xFFE8F5E9),
    green900: Color(0xFF1B5E20),
    greenAccent: Color(0xFF69F0AE),
    lightBlueAccent: Color(0xFF40C4FF),
    blue: Color(0xFF2196F3),
    indigo900: Color(0xFF1A237E),
    brakeBar: Color(0xFFFF3B30),
    brakeGlow: Color(0x80FF3B30),
  );

  /// Светлая тема (+249). Подложки и карточки — светлые оттенки того же
  /// смысла (grey900 — карточка, заметно темнее фона экрана, иначе она
  /// сливается с ним; grey800 — приподнятая плашка, black —
  /// утопленная панель, *900 — тонированная карточка); white и white24 —
  /// наложение «светлее фона», в светлой теме это чёрный с той же альфой;
  /// цветные заливки — тот же оттенок с контрастом 3,0 к фону; полоса
  /// торможения и бледные amber50/green50 — без изменений.
  static const light = BgColors(
    white: Color(0xFF000000),
    white24: Color(0x3D000000),
    black: Color(0xFFE1E2E9),
    grey: Color(0xFF8E9099),
    grey800: Color(0xFFDFE1E8),
    grey900: Color(0xFFEBEDF3),
    blueGrey900: Color(0xFFE6EBEF),
    red: Color(0xFFF44336),
    redAccent: Color(0xFFFF5252),
    orange: Color(0xFFD17D00),
    orange900: Color(0xFFFBE6D4),
    orangeAccent: Color(0xFFD67800),
    amber: Color(0xFFB78900),
    amber50: Color(0xFFFFF8E1),
    amber900: Color(0xFFFBEBC8),
    amberAccent: Color(0xFFB08B00),
    green: Color(0xFF47A34A),
    green50: Color(0xFFE8F5E9),
    green900: Color(0xFFDDEFDF),
    greenAccent: Color(0xFF11A55D),
    lightBlueAccent: Color(0xFF0099DE),
    blue: Color(0xFF1F95F3),
    indigo900: Color(0xFFE6E8F5),
    brakeBar: Color(0xFFFF3B30),
    brakeGlow: Color(0x80FF3B30),
  );

  static BgColors lerp(BgColors a, BgColors b, double t) => BgColors(
        white: Color.lerp(a.white, b.white, t)!,
        white24: Color.lerp(a.white24, b.white24, t)!,
        black: Color.lerp(a.black, b.black, t)!,
        grey: Color.lerp(a.grey, b.grey, t)!,
        grey800: Color.lerp(a.grey800, b.grey800, t)!,
        grey900: Color.lerp(a.grey900, b.grey900, t)!,
        blueGrey900: Color.lerp(a.blueGrey900, b.blueGrey900, t)!,
        red: Color.lerp(a.red, b.red, t)!,
        redAccent: Color.lerp(a.redAccent, b.redAccent, t)!,
        orange: Color.lerp(a.orange, b.orange, t)!,
        orange900: Color.lerp(a.orange900, b.orange900, t)!,
        orangeAccent: Color.lerp(a.orangeAccent, b.orangeAccent, t)!,
        amber: Color.lerp(a.amber, b.amber, t)!,
        amber50: Color.lerp(a.amber50, b.amber50, t)!,
        amber900: Color.lerp(a.amber900, b.amber900, t)!,
        amberAccent: Color.lerp(a.amberAccent, b.amberAccent, t)!,
        green: Color.lerp(a.green, b.green, t)!,
        green50: Color.lerp(a.green50, b.green50, t)!,
        green900: Color.lerp(a.green900, b.green900, t)!,
        greenAccent: Color.lerp(a.greenAccent, b.greenAccent, t)!,
        lightBlueAccent: Color.lerp(a.lightBlueAccent, b.lightBlueAccent, t)!,
        blue: Color.lerp(a.blue, b.blue, t)!,
        indigo900: Color.lerp(a.indigo900, b.indigo900, t)!,
        brakeBar: Color.lerp(a.brakeBar, b.brakeBar, t)!,
        brakeGlow: Color.lerp(a.brakeGlow, b.brakeGlow, t)!,
      );
}

/// Линии: рамки, разделители, контуры.
@immutable
class LineColors {
  final Color white;
  final Color white24;
  final Color white12;
  final Color grey700;
  final Color grey800;
  final Color amberAccent;
  final Color greenAccent;

  const LineColors({
    required this.white,
    required this.white24,
    required this.white12,
    required this.grey700,
    required this.grey800,
    required this.amberAccent,
    required this.greenAccent,
  });

  /// Тёмная тема — цвета, стоявшие в коде до +247, бит в бит.
  static const dark = LineColors(
    white: Color(0xFFFFFFFF),
    white24: Color(0x3DFFFFFF),
    white12: Color(0x1FFFFFFF),
    grey700: Color(0xFF616161),
    grey800: Color(0xFF424242),
    amberAccent: Color(0xFFFFD740),
    greenAccent: Color(0xFF69F0AE),
  );

  /// Светлая тема (+249). Белые линии с альфой — чёрные с той же альфой;
  /// grey700 — заметная рамка (контур Material), grey800 — тихая
  /// (outlineVariant); цветные — контраст 3,0 к фону.
  static const light = LineColors(
    white: Color(0xFF000000),
    white24: Color(0x3D000000),
    white12: Color(0x1F000000),
    grey700: Color(0xFF74777F),
    grey800: Color(0xFFC3C6CF),
    amberAccent: Color(0xFFAB8700),
    greenAccent: Color(0xFF10A15A),
  );

  static LineColors lerp(LineColors a, LineColors b, double t) => LineColors(
        white: Color.lerp(a.white, b.white, t)!,
        white24: Color.lerp(a.white24, b.white24, t)!,
        white12: Color.lerp(a.white12, b.white12, t)!,
        grey700: Color.lerp(a.grey700, b.grey700, t)!,
        grey800: Color.lerp(a.grey800, b.grey800, t)!,
        amberAccent: Color.lerp(a.amberAccent, b.amberAccent, t)!,
        greenAccent: Color.lerp(a.greenAccent, b.greenAccent, t)!,
      );
}

/// Графики и рисование: серии, сетка, полосы, заливки в CustomPainter.
@immutable
class ChartColors {
  final Color white;
  final Color grey600;
  final Color grey800;
  final Color redAccent;
  final Color orangeAccent;
  final Color amberAccent;
  final Color greenAccent;
  final Color lightBlueAccent;
  /// Полоса температуры модуля: холодный край шкалы.
  final Color moduleTempCool;
  /// Полоса температуры модуля: все модули в пределах 0,5 °C.
  final Color moduleTempEven;
  /// Полоса температуры модуля: горячий край шкалы.
  final Color moduleTempHot;
  /// Разделение энергии: климат и подогревы (было EnergySplitBar.climateColor).
  final Color splitClimate;
  /// Разделение энергии: движение (было EnergySplitBar.motionColor).
  final Color splitMotion;
  /// Разделение энергии: прочее (было EnergySplitBar.otherColor).
  final Color splitOther;

  const ChartColors({
    required this.white,
    required this.grey600,
    required this.grey800,
    required this.redAccent,
    required this.orangeAccent,
    required this.amberAccent,
    required this.greenAccent,
    required this.lightBlueAccent,
    required this.moduleTempCool,
    required this.moduleTempEven,
    required this.moduleTempHot,
    required this.splitClimate,
    required this.splitMotion,
    required this.splitOther,
  });

  /// Тёмная тема — цвета, стоявшие в коде до +247, бит в бит.
  static const dark = ChartColors(
    white: Color(0xFFFFFFFF),
    grey600: Color(0xFF757575),
    grey800: Color(0xFF424242),
    redAccent: Color(0xFFFF5252),
    orangeAccent: Color(0xFFFFAB40),
    amberAccent: Color(0xFFFFD740),
    greenAccent: Color(0xFF69F0AE),
    lightBlueAccent: Color(0xFF40C4FF),
    moduleTempCool: Color(0xFF7AB9D4),
    moduleTempEven: Color(0xFFA8A496),
    moduleTempHot: Color(0xFFD4944A),
    splitClimate: Color(0xFFFFAB40),
    splitMotion: Color(0xFF40C4FF),
    splitOther: Color(0xFF9E9E9E),
  );

  /// Светлая тема (+249). Серии — тот же оттенок с контрастом 3,2 к фону
  /// графика; white с альфой — чёрный с той же альфой; сетка — светло-серая;
  /// шкала температуры модулей — средние тона, читаются на обоих фонах.
  static const light = ChartColors(
    white: Color(0xFF000000),
    grey600: Color(0xFFA3A6AE),
    grey800: Color(0xFFDCDEE5),
    redAccent: Color(0xFFFF3333),
    orangeAccent: Color(0xFFC77000),
    amberAccent: Color(0xFFA38100),
    greenAccent: Color(0xFF0F9A56),
    lightBlueAccent: Color(0xFF008DCC),
    moduleTempCool: Color(0xFF7AB9D4),
    moduleTempEven: Color(0xFFA8A496),
    moduleTempHot: Color(0xFFD4944A),
    splitClimate: Color(0xFFC77000),
    splitMotion: Color(0xFF008DCC),
    splitOther: Color(0xFF868686),
  );

  static ChartColors lerp(ChartColors a, ChartColors b, double t) => ChartColors(
        white: Color.lerp(a.white, b.white, t)!,
        grey600: Color.lerp(a.grey600, b.grey600, t)!,
        grey800: Color.lerp(a.grey800, b.grey800, t)!,
        redAccent: Color.lerp(a.redAccent, b.redAccent, t)!,
        orangeAccent: Color.lerp(a.orangeAccent, b.orangeAccent, t)!,
        amberAccent: Color.lerp(a.amberAccent, b.amberAccent, t)!,
        greenAccent: Color.lerp(a.greenAccent, b.greenAccent, t)!,
        lightBlueAccent: Color.lerp(a.lightBlueAccent, b.lightBlueAccent, t)!,
        moduleTempCool: Color.lerp(a.moduleTempCool, b.moduleTempCool, t)!,
        moduleTempEven: Color.lerp(a.moduleTempEven, b.moduleTempEven, t)!,
        moduleTempHot: Color.lerp(a.moduleTempHot, b.moduleTempHot, t)!,
        splitClimate: Color.lerp(a.splitClimate, b.splitClimate, t)!,
        splitMotion: Color.lerp(a.splitMotion, b.splitMotion, t)!,
        splitOther: Color.lerp(a.splitOther, b.splitOther, t)!,
      );
}

/// Расширение темы: все цвета приложения. Регистрируется в
/// buildDarkTheme() и buildLightTheme() (lib/theme/app_theme.dart). lerp
/// нужен анимации смены темы (MaterialApp.themeAnimationDuration, 250 мс).
@immutable
class AppColors extends ThemeExtension<AppColors> {
  final FgColors fg;
  final BgColors bg;
  final LineColors line;
  final ChartColors chart;
  final AtlasColors atlas;

  const AppColors({
    required this.fg,
    required this.bg,
    required this.line,
    required this.chart,
    required this.atlas,
  });

  /// Тёмная тема: значения до +247 бит в бит.
  static const dark = AppColors(
    fg: FgColors.dark,
    bg: BgColors.dark,
    line: LineColors.dark,
    chart: ChartColors.dark,
    atlas: AtlasColors.dark,
  );

  /// Светлая тема (+249): значения по роли токена, контраст проверяет
  /// tools/contrast_check.py.
  static const light = AppColors(
    fg: FgColors.light,
    bg: BgColors.light,
    line: LineColors.light,
    chart: ChartColors.light,
    atlas: AtlasColors.light,
  );

  /// Цвета темы ближайшего Theme. Если в теме нет расширения (дерево
  /// построено не на buildDarkTheme()), — тёмные: так выглядело
  /// приложение до +247, и отсутствие расширения не роняет экран.
  static AppColors of(BuildContext context) =>
      Theme.of(context).extension<AppColors>() ?? dark;

  @override
  AppColors copyWith({
    FgColors? fg,
    BgColors? bg,
    LineColors? line,
    ChartColors? chart,
    AtlasColors? atlas,
  }) =>
      AppColors(
        fg: fg ?? this.fg,
        bg: bg ?? this.bg,
        line: line ?? this.line,
        chart: chart ?? this.chart,
        atlas: atlas ?? this.atlas,
      );

  @override
  AppColors lerp(covariant ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    return AppColors(
      fg: FgColors.lerp(fg, other.fg, t),
      bg: BgColors.lerp(bg, other.bg, t),
      line: LineColors.lerp(line, other.line, t),
      chart: ChartColors.lerp(chart, other.chart, t),
      atlas: AtlasColors.lerp(atlas, other.atlas, t),
    );
  }
}

/// `context.colors` — короткая запись AppColors.of(context). Зависимость
/// от Theme регистрируется, смена темы перестраивает виджет.
extension AppColorsContext on BuildContext {
  AppColors get colors => AppColors.of(this);
}
