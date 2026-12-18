// v0.2.26+225: полоса разделения энергии — общая для карточки истории
// (EnergySplitCard в trip_detail.dart) и живой строки на экране вождения
// (TripMetricsPanel в driver_panels.dart). Цвета частей — токены
// темы chart.splitMotion / splitClimate / splitOther (lib/theme/,
// v0.2.48+247), одни на все экраны. Доли считает energySplitShares
// (energy_split_service.dart); здесь только показ.

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

class EnergySplitBar extends StatelessWidget {
  final ({double motion, double climate, double other}) shares;
  final double height;
  const EnergySplitBar({super.key, required this.shares, this.height = 10});

  @override
  Widget build(BuildContext context) {
    // «Прочее» у v1 и «Движение» у v2 (v0.2.32+231: тяга − рекуперация)
    // могут быть отрицательными: полоса рисует только положительные части,
    // число в строке показывается как есть.
    final parts = <(double, Color)>[
      (shares.motion, context.colors.chart.splitMotion),
      (shares.climate, context.colors.chart.splitClimate),
      (shares.other, context.colors.chart.splitOther),
    ];
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: height,
        child: Row(children: [
          for (final p in parts)
            if (p.$1 > 0)
              Expanded(
                flex: (p.$1 * 1000).round().clamp(1, 1000),
                child: Container(color: p.$2),
              ),
        ]),
      ),
    );
  }
}
