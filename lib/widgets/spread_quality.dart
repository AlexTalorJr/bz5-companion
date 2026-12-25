/// v0.2.55+254: слово и цвет к разбросу ячеек — одни на всех экранах.
/// Порогов здесь нет, они в data/cell_spread_norm.dart.
library;

import 'package:flutter/material.dart';

import '../data/cell_spread_norm.dart';
import '../l10n/strings.dart';
import '../theme/app_colors.dart';

typedef SpreadQuality = ({String label, Color color});

/// [mv] null — пары нет: прочерк.
SpreadQuality spreadQuality(AppColors colors, num? mv, double? socPct) {
  if (mv == null) return (label: '—', color: colors.fg.grey);
  return switch (spreadLevel(mv, socPct)) {
    SpreadLevel.unrated => (
        label: S.of('spread.unrated'),
        color: colors.fg.white70
      ),
    SpreadLevel.usual => (label: S.of('spread.usual'), color: colors.fg.green),
    SpreadLevel.usualLow => (
        label: S.of('spread.usual_low'),
        color: colors.fg.white70
      ),
    SpreadLevel.usualFull => (
        label: S.of('spread.usual_full'),
        color: colors.fg.white70
      ),
    SpreadLevel.raised => (
        label: S.of('spread.raised'),
        color: colors.fg.orange
      ),
    SpreadLevel.high => (label: S.of('spread.high'), color: colors.fg.red),
  };
}
