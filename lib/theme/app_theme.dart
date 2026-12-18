// v0.2.47+246 — ТЕМА ПРИЛОЖЕНИЯ В ОДНОМ МЕСТЕ.
//
// Вынесена из main.dart без единого изменения значения: те же seed,
// яркость, Material 3 и шрифт, что стояли в MaterialApp до +246. Зачем
// отдельный файл: golden-тесты (test/golden/) строят виджеты на этой же
// функции, а с +247 CI сравнивает картинки текущего коммита с картинками
// родительского — обе стороны обязаны звать одну и ту же функцию, иначе
// сравнение мерило бы разницу тестового окружения, а не разницу кода.
// В +247 сюда добавятся токены цветов, в +248 — светлая тема.
import 'package:flutter/material.dart';

ThemeData buildDarkTheme() => ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF1976D2),
        brightness: Brightness.dark,
      ),
      useMaterial3: true,
      fontFamily: 'Roboto',
    );
