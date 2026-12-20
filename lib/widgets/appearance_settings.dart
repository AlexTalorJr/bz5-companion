// v0.2.50+249 — НАСТРОЙКИ «ВНЕШНИЙ ВИД».
//
// Строка в настройках (AppearanceTile, одна для телефона и головы:
// settings_wide.dart показывает тот же SettingsScreen) и экран выбора
// (AppearanceScreen): варианты темы, превью обеих тем из токенов и для
// «Автоматически» — восход, закат, текущая тема, следующее переключение.
//
// Решений здесь нет: что применено, откуда и когда переключится — всё
// читается из ThemeService. Виджет не смотрит на режим яркости (гейт
// DU3): превью строятся из AppColors.dark/light, а не из текущей темы.
// «Как в системе» на голове не показывается (ThemeService
// .systemModeAvailable): DiLink держит ночной режим Android постоянно.
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../services/locale_service.dart';
import '../services/theme_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';

String _modeName(String mode) => switch (mode) {
      'light' => S.of('settings.appearance.light'),
      'auto' => S.of('settings.appearance.auto'),
      'system' => S.of('settings.appearance.system'),
      _ => S.of('settings.appearance.dark'),
    };

String _appliedName(ThemeService t) => t.themeMode == ThemeMode.light
    ? S.of('settings.appearance.now_light')
    : S.of('settings.appearance.now_dark');

/// Время для подписи: формат часов Android (24/12), дата — если не сегодня.
String _time(BuildContext context, DateTime t) {
  final s = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(t),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));
  final now = DateTime.now();
  if (t.year == now.year && t.month == now.month && t.day == now.day) return s;
  final dd = t.day.toString().padLeft(2, '0');
  final mm = t.month.toString().padLeft(2, '0');
  return '$dd.$mm $s';
}

/// Строка настроек: текущий режим, для «Автоматически» — и текущая тема.
class AppearanceTile extends StatelessWidget {
  const AppearanceTile({super.key});

  @override
  Widget build(BuildContext context) {
    context.watch<LocaleService>();
    final t = context.watch<ThemeService>();
    final mode = t.activeMode;
    final sub = mode == 'auto'
        ? '${_modeName(mode)} · ${_appliedName(t)}'
        : _modeName(mode);
    return ListTile(
      leading: Icon(Icons.palette_outlined,
          color: context.colors.fg.lightBlueAccent),
      title: Text(S.of('settings.appearance.title')),
      subtitle: Text(sub),
      trailing: Icon(Icons.chevron_right, color: context.colors.fg.grey),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const AppearanceScreen()),
      ),
    );
  }
}

class AppearanceScreen extends StatelessWidget {
  const AppearanceScreen({super.key});

  @override
  Widget build(BuildContext context) {
    context.watch<LocaleService>();
    final t = context.watch<ThemeService>();
    final mode = t.activeMode;
    final options = <(String, String?)>[
      ('light', null),
      ('dark', null),
      ('auto', S.of('settings.appearance.auto_sub')),
      if (t.systemModeAvailable) ('system', S.of('settings.appearance.system_sub')),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(S.of('settings.appearance.title'))),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: _ThemePreview(
                    label: S.of('settings.appearance.dark'),
                    tokens: AppColors.dark,
                    surface: _surfaces.$1,
                    selected: t.themeMode == ThemeMode.dark,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _ThemePreview(
                    label: S.of('settings.appearance.light'),
                    tokens: AppColors.light,
                    surface: _surfaces.$2,
                    selected: t.themeMode == ThemeMode.light,
                  ),
                ),
              ],
            ),
          ),
          for (final (m, sub) in options)
            RadioListTile<String>(
              title: Text(_modeName(m)),
              subtitle: sub == null ? null : Text(sub),
              value: m,
              groupValue: mode,
              onChanged: (v) {
                if (v != null) t.setMode(v);
              },
            ),
          if (mode == 'auto') _AutoDetails(t: t),
        ],
      ),
    );
  }
}

/// Фон экрана обеих тем — один раз: ColorScheme.fromSeed не дешёвый.
final (Color, Color) _surfaces = (
  buildDarkTheme().colorScheme.surface,
  buildLightTheme().colorScheme.surface,
);

class _AutoDetails extends StatelessWidget {
  final ThemeService t;
  const _AutoDetails({required this.t});

  @override
  Widget build(BuildContext context) {
    final grey = context.colors.fg.grey;
    final rows = <Widget>[];
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            children: [
              Expanded(child: Text(k, style: TextStyle(color: grey))),
              Text(v),
            ],
          ),
        );
    if (t.geoStatus == 'asking') {
      rows.add(Text(S.of('settings.appearance.locating'),
          style: TextStyle(color: grey)));
    } else if (!t.hasLocation) {
      rows.add(Text(S.of('settings.appearance.no_location'),
          style: TextStyle(color: context.colors.fg.amber)));
      // Разрешения нет (после переустановки режим приехал в архиве, а
      // разрешение — нет) или в нём отказали: вопрос по нажатию.
      if (t.geoStatus == 'no_perm' || t.geoStatus == 'denied') {
        rows.add(Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: t.askLocation,
            icon: const Icon(Icons.my_location, size: 18),
            label: Text(S.of('settings.appearance.allow_location')),
          ),
        ));
      }
    } else {
      final polar = t.polarDay;
      if (polar != null) {
        rows.add(Text(
            S.of(polar
                ? 'settings.appearance.polar_day'
                : 'settings.appearance.polar_night'),
            style: TextStyle(color: grey)));
      } else {
        final rise = t.sunriseToday, fall = t.sunsetToday;
        rows.add(row(S.of('settings.appearance.sunrise'),
            rise == null ? '—' : _time(context, rise)));
        rows.add(row(S.of('settings.appearance.sunset'),
            fall == null ? '—' : _time(context, fall)));
      }
    }
    rows.add(row(S.of('settings.appearance.now'), _appliedName(t)));
    final next = t.nextSwitch;
    rows.add(row(S.of('settings.appearance.next'),
        next == null ? '—' : _time(context, next)));
    return Padding(
      padding: const EdgeInsets.fromLTRB(72, 4, 16, 12),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: rows),
    );
  }
}

/// Превью темы из её токенов: фон экрана, карточка, строка текста,
/// второстепенная строка, значение и рамка выбранной.
class _ThemePreview extends StatelessWidget {
  final String label;
  final AppColors tokens;
  final Color surface;
  final bool selected;
  const _ThemePreview({
    required this.label,
    required this.tokens,
    required this.surface,
    required this.selected,
  });

  @override
  Widget build(BuildContext context) {
    final c = tokens;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected
              ? context.colors.fg.lightBlueAccent
              : context.colors.line.grey700,
          width: selected ? 2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  color: c.fg.white, fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: c.bg.grey900,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              children: [
                Icon(Icons.bolt, size: 18, color: c.fg.greenAccent),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('16.4',
                          style: TextStyle(
                              color: c.fg.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600)),
                      Text(S.of('settings.appearance.preview_unit'),
                          style: TextStyle(color: c.fg.grey, fontSize: 11)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
