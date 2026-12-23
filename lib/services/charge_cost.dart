/// v0.2.53+252 — СКОЛЬКО СТОИТ ЗАРЯДКА И ЭНЕРГИЯ В БАТАРЕЕ.
///
/// Поездка едет на той энергии, что залили раньше, поэтому и цена у неё —
/// средняя по батарее, а не тариф дня. После каждой зарядки цена
/// усредняется: что оставалось — по прежней цене, что добавили — по своей.
/// До первой записи журнала действует цена с датой (+251).
///
/// Чистые функции; журнал и настройки приходят параметрами.
library;

import '../data/database.dart';
import 'charge_deriver.dart' show kPackKwh;

typedef PriceAt = double Function(DateTime t);

/// Цена 1 кВт·ч этой зарядки: своя, иначе домашний тариф того дня. null —
/// цены нет или она в другой валюте, чем сейчас в настройках.
double? chargePrice(Charge c, PriceAt homeAt, String currency) {
  final own = c.pricePerKwh;
  if (own != null) {
    return chargeCurrency(c, currency) == currency ? own : null;
  }
  final p = homeAt(c.startedAt);
  return p > 0 ? p : null;
}

/// За сколько кВт·ч заплатили: счётчик, если владелец его ввёл.
double paidKwh(Charge c) => c.billedKwh ?? c.energyKwh;

/// Стоимость в своей валюте зарядки ([chargeCurrency]); null — неизвестна.
double? chargeCost(Charge c, PriceAt homeAt) {
  final p = c.pricePerKwh ?? homeAt(c.startedAt);
  if (c.pricePerKwh == null && p <= 0) return null;
  return paidKwh(c) * p;
}

String chargeCurrency(Charge c, String current) => c.pricePerKwh == null
    ? current
    : (c.currency == null || c.currency!.isEmpty ? current : c.currency!);

/// Потери — только когда введено показание счётчика и оно не меньше
/// энергии в батарее.
({double kwh, double pct})? chargeLoss(Charge c) {
  final b = c.billedKwh;
  if (b == null || b <= 0 || b < c.energyKwh) return null;
  return (kwh: b - c.energyKwh, pct: (b - c.energyKwh) / b * 100);
}

/// Средняя цена энергии в батарее по времени.
class BatteryPrice {
  BatteryPrice._(this._homeAt, this._steps);

  final PriceAt _homeAt;
  final List<({DateTime from, double price})> _steps;

  /// [charges] — без скрытых, в любом порядке.
  factory BatteryPrice(
      Iterable<Charge> charges, PriceAt homeAt, String currency) {
    final list = [...charges]
      ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final steps = <({DateTime from, double price})>[];
    double? now;
    for (final c in list) {
      final unit = chargePrice(c, homeAt, currency);
      if (unit == null || c.energyKwh <= 0) continue;
      final added = paidKwh(c) * unit / c.energyKwh;
      final left = (c.socStart / 100 * kPackKwh).clamp(0.0, kPackKwh);
      // Ноль — бесплатная зарядка, а не «неизвестно». Неизвестна цена
      // остатка — вся батарея по цене зарядки.
      final home = homeAt(c.startedAt);
      final before = now ?? (home > 0 ? home : null);
      now = before == null
          ? added
          : (left * before + c.energyKwh * added) / (left + c.energyKwh);
      // С начала, а не с конца: поездки внутри зарядки не бывает, а конец
      // известен по первому кадру после сна — водитель мог тронуться
      // раньше, и поездка попала бы в прежнюю цену.
      steps.add((from: c.startedAt, price: now));
    }
    return BatteryPrice._(homeAt, steps);
  }

  double at(DateTime t) {
    for (final s in _steps.reversed) {
      if (!s.from.isAfter(t)) return s.price;
    }
    return _homeAt.call(t);
  }
}
