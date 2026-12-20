// v0.2.50+249 — замена theme_compat.dart для родителя без светлой темы
// (до +249). CI кладёт этот файл на место theme_compat.dart в рабочей
// копии родителя, если в её lib/theme/app_theme.dart нет buildLightTheme
// (.github/workflows/golden.yml). В текущем коммите не используется.
import 'package:flutter/material.dart';
import 'package:provider/single_child_widget.dart';

ThemeData? goldenLightTheme() => null;

List<SingleChildWidget> themeProviders() => const [];
