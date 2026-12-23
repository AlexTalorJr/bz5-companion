/// v0.2.54+253: спокойная карточка над экраном — изоляция или разброс ячеек
/// несколько дней не такие, как обычно. Только в P и только на голове.
/// Закрытая не появляется, пока отклонение не пройдёт и не вернётся.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../screens/battery_passport.dart';
import '../services/battery_alerts.dart';
import '../services/battery_days.dart';
import '../services/hal_telemetry_service.dart';
import '../theme/app_colors.dart';

class BatteryAlertCard extends StatelessWidget {
  const BatteryAlertCard({super.key});

  /// Показывать ли её сейчас. Службы нет в дереве (тесты) — нечего.
  static BatteryAlert? toShow(BuildContext context) {
    final open = context.watch<BatteryDaysService?>()?.openAlerts;
    if (open == null || open.isEmpty) return null;
    final hal = context.watch<HalTelemetryService>();
    return hal.canUseHal && hal.halGear?.toInt() == 1 ? open.first : null;
  }

  @override
  Widget build(BuildContext context) {
    final a = toShow(context);
    if (a == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: Icon(Icons.info_outline, color: context.colors.fg.amber),
          title: Text(batteryAlertText(a),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: IconButton(
            icon: const Icon(Icons.close),
            tooltip: S.of('common.close'),
            onPressed: () =>
                context.read<BatteryDaysService>().hideAlert(a.kind),
          ),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const BatteryPassportScreen())),
        ),
      ),
    );
  }
}
