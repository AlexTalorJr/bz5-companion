/// v0.2.53+252: карточка последней зарядки и общий текст о зарядке.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/database.dart';
import '../l10n/strings.dart';
import '../screens/charges.dart';
import '../services/charge_cost.dart';
import '../services/charge_journal.dart';
import '../services/cost_settings.dart';
import '../services/hal_telemetry_service.dart';
import '../theme/app_colors.dart';

/// Проценты точного SOC (`soc_precise`), как у поездок. Приборы показывают
/// свою шкалу: в середине она до 5 % ниже (экспорты 22–23.12).
String chargeSocSpan(Charge c) => '${c.socStart.toStringAsFixed(0)} → '
    '${c.socEnd.toStringAsFixed(0)} %';

/// Стоимость с валютой; null — цена неизвестна.
String? chargeCostText(Charge c, CostSettings cost) {
  final v = chargeCost(c, cost.homePriceAt);
  if (v == null) return null;
  return CostSettings.formatIn(v, chargeCurrency(c, cost.currencySymbol),
      cents: true);
}

/// Строка над экраном после зарядки: «Зарядка: +33.9 kWh, 51 → 99 %,
/// 10.85 Br». Спокойная: без цвета тревоги, только на стоянке, до первого
/// закрытия или открытия. Нажатие открывает запись.
class ChargeDoneCard extends StatelessWidget {
  const ChargeDoneCard({super.key});

  /// Показывать ли её сейчас. Журнала нет в дереве (тесты) — нечего.
  static Charge? toShow(BuildContext context) {
    final c = context.watch<ChargeJournal?>()?.fresh;
    if (c == null) return null;
    final hal = context.watch<HalTelemetryService>();
    return hal.canUseHal && hal.halGear?.toInt() == 1 ? c : null;
  }

  @override
  Widget build(BuildContext context) {
    final c = toShow(context);
    if (c == null) return const SizedBox.shrink();
    final journal = context.read<ChargeJournal>();
    final price = chargeCostText(c, context.watch<CostSettings>());
    final text = S
        .of('charges.done')
        .replaceFirst('{kwh}', c.energyKwh.toStringAsFixed(1))
        .replaceFirst('{soc}', chargeSocSpan(c));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: Icon(Icons.ev_station,
              color: context.colors.fg.lightBlueAccent),
          title: Text(price == null ? text : '$text, $price',
              maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: IconButton(
            icon: const Icon(Icons.close),
            tooltip: S.of('common.close'),
            onPressed: () => journal.markSeen(c),
          ),
          onTap: () {
            journal.markSeen(c);
            Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => const ChargesScreen()));
          },
        ),
      ),
    );
  }
}
