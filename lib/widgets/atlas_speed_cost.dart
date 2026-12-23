/// v0.2.54+253: строка под атласом «100 вместо 120: плюс 100 km». Считает
/// atlasSpeedCost, здесь только показ. Нет остатка, наружной температуры
/// или записей на обеих скоростях — строки нет (телефон, стоящий поток).
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/atlas_projection.dart';
import '../l10n/strings.dart';
import '../services/hal_telemetry_service.dart';
import '../services/speed_profile_service.dart';
import '../theme/app_colors.dart';

class AtlasSpeedCostLine extends StatelessWidget {
  final AtlasGridData data;
  final double fontSize;
  const AtlasSpeedCostLine(
      {super.key, required this.data, required this.fontSize});

  @override
  Widget build(BuildContext context) {
    final c = atlasSpeedCost(
      data,
      remainingKwh: context.watch<HalTelemetryService>().halRemainingKwh,
      tempC: context.watch<SpeedProfileService>().currentAtlasTempC,
    );
    if (c == null) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: fontSize),
      child: Text(
        S
            .of('atlas.speed_cost')
            .replaceFirst('{slow}', '${c.slow}')
            .replaceFirst('{fast}', '${c.fast}')
            .replaceFirst('{km}', '${c.km}')
            .replaceFirst('{temp}', atlasWindowLabel(c.window)),
        style: TextStyle(
            fontSize: fontSize, height: 1.4, color: context.colors.atlas.t85),
      ),
    );
  }
}
