// v0.2.50+249 — ТО, ЧЕГО НЕТ У РОДИТЕЛЯ ДО +249.
//
// Golden CI снимает эталоны тёмной темы на родительском коммите ТЕМ ЖЕ
// стендом (копия test/golden/), поэтому стенд обязан компилироваться и
// там. Всё, что появилось в +249 (светлая тема, ThemeService), стенд
// берёт только отсюда. На родителе без buildLightTheme CI заменяет этот
// файл на theme_compat_pre249.dart (.github/workflows/golden.yml): там
// светлой темы нет (её снимки пропускаются) и провайдера темы нет
// (настройки родителя его не читают).
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import 'package:bz5_companion/services/theme_service.dart';
import 'package:bz5_companion/theme/app_theme.dart';

/// Светлая тема приложения; null — у этого кода её нет.
ThemeData? goldenLightTheme() => buildLightTheme();

/// Провайдеры, которых требуют экраны с +249 (настройки — строка
/// «Внешний вид»). Сервис без платформы и без start(): режим по
/// умолчанию — тёмный, каналов не трогает.
List<SingleChildWidget> themeProviders() => [
      ChangeNotifierProvider<ThemeService>.value(
          value: ThemeService(platform: _NoPlatform())),
    ];

class _NoPlatform implements ThemePlatform {
  @override
  Future<Map<String, Object?>?> location({required bool ask}) async => null;

  @override
  void window({required bool light}) {}

  @override
  void listen(void Function(String action) onTimeChanged) {}
}
