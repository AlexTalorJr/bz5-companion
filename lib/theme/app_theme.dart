// v0.2.47+246 — ТЕМА ПРИЛОЖЕНИЯ В ОДНОМ МЕСТЕ.
//
// Вынесена из main.dart без единого изменения значения: те же seed,
// яркость, Material 3 и шрифт, что стояли в MaterialApp до +246. Зачем
// отдельный файл: golden-тесты (test/golden/) строят виджеты на этой же
// функции, а с +247 CI сравнивает картинки текущего коммита с картинками
// родительского — обе стороны обязаны звать одну и ту же функцию, иначе
// сравнение мерило бы разницу тестового окружения, а не разницу кода.
//
// v0.2.48+247: тема несёт расширение AppColors (lib/theme/app_colors.dart)
// — все цвета экранов. Тёмные значения равны прежним литералам бит в
// бит, ColorScheme не менялся. В +248 сюда добавится светлая тема.
import 'package:flutter/material.dart';

import 'app_colors.dart';

ThemeData buildDarkTheme() => ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF1976D2),
        brightness: Brightness.dark,
      ),
      useMaterial3: true,
      fontFamily: 'Roboto',
      extensions: const <ThemeExtension<dynamic>>[AppColors.dark],
    );
