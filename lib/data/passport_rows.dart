/// v0.2.54+253: строки базы, из которых считается паспорт батареи. Отдельно
/// от расчёта: база не должна импортировать то, что импортирует её.
library;

typedef PassportSnapshot = ({
  DateTime ts,
  double? soc,
  double? soh,
  double? odometerKm,
  double? spreadMv,
  double? tempC,
  double? chargeKw,
  bool inTrip,
});

typedef PassportTrip = ({
  DateTime ts,
  double? km,
  double? kwh,
  double? minTempC,
  double? maxTempC,
});
