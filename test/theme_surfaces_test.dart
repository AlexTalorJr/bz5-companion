// v0.2.50+249 — поверхности Material обеих тем равны таблице
// tools/data/theme_surfaces.json. По ней tools/contrast_check.py считает
// контраст, а res/values/colors.xml красит окно до первого кадра (гейт
// DV1 сверяет его с таблицей). Обновление Flutter, сдвинувшее
// ColorScheme.fromSeed, ловится здесь, а не глазами на голове.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bz5_companion/theme/app_colors.dart';
import 'package:bz5_companion/theme/app_theme.dart';

void main() {
  final table = jsonDecode(
          File('tools/data/theme_surfaces.json').readAsStringSync())
      as Map<String, dynamic>;

  int hex(Object? v) => int.parse((v as String).substring(2), radix: 16);
  // Color.value устарел, toARGB32 в Flutter 3.27 ещё нет — по каналам.
  int argb(Color c) =>
      ((c.a * 255).round() << 24) |
      ((c.r * 255).round() << 16) |
      ((c.g * 255).round() << 8) |
      (c.b * 255).round();

  for (final (name, theme, ext) in [
    ('dark', buildDarkTheme(), AppColors.dark),
    ('light', buildLightTheme(), AppColors.light),
  ]) {
    test('$name: поверхности и расширение AppColors', () {
      final want = table[name] as Map<String, dynamic>;
      final cs = theme.colorScheme;
      final got = <String, Color>{
        'surface': cs.surface,
        'surfaceContainerLowest': cs.surfaceContainerLowest,
        'surfaceContainerLow': cs.surfaceContainerLow,
        'surfaceContainer': cs.surfaceContainer,
        'surfaceContainerHigh': cs.surfaceContainerHigh,
        'surfaceContainerHighest': cs.surfaceContainerHighest,
        'onSurface': cs.onSurface,
      };
      for (final k in got.keys) {
        expect(argb(got[k]!), hex(want[k]), reason: '$name.$k');
      }
      expect(theme.scaffoldBackgroundColor, cs.surface);
      expect(theme.extension<AppColors>(), same(ext));
      expect(cs.brightness,
          name == 'dark' ? Brightness.dark : Brightness.light);
    });
  }
}
