// v0.2.47+246 — подменные сервисы для golden-тестов.
//
// Настоящие ConnectionService и CloudSyncService в конструкторе идут к
// платформе (отложенное автоподключение BLE, хранилище ключей), поэтому
// здесь — классы-заглушки через `implements`: виджет получает только те
// значения, которые тест задал явно. Член, который виджет читает, а
// заглушка не задала, приходит из noSuchMethod как null — для
// ненулевого типа это ошибка теста, а не тихая подмена, и её видно сразу.
// HalTelemetryService настоящий: его конструктор платформы не трогает.
//
// Тесты отдают сервисы через `.value` и не освобождают их: dispose()
// настоящего HAL зовёт канал halStreamStop, а в тесте канала нет —
// MissingPluginException вне catch провалил бы тест после снимка.
import 'package:flutter/foundation.dart';

import 'package:bz5_companion/services/cloud_sync_service.dart';
import 'package:bz5_companion/services/connection.dart';
import 'package:bz5_companion/services/energy_split_service.dart';
import 'package:bz5_companion/services/hal_telemetry_service.dart';

class FakeConnection extends ChangeNotifier implements ConnectionService {
  FakeConnection({
    this.status = ConnectionStatus.disconnected,
    this.statusMessage,
    this.adapterAddress,
    this.adapterVoltage,
    this.isCharging = false,
    this.chargingPowerKw = 0,
    this.socPrecisePct,
    this.currentTripId,
    this.tripDistanceKm,
    this.tripEnergyUsedPreciseKwh,
    this.tripAvgConsumptionPreciseKwh100km,
    this.tripDuration,
    this.tripPeakSpeedKmh,
    this.tripCurrentAvgSpeedKmh,
  });

  @override
  final ConnectionStatus status;
  @override
  final String? statusMessage;
  @override
  final String? adapterAddress;
  @override
  final double? adapterVoltage;
  @override
  final bool isCharging;
  @override
  final double chargingPowerKw;
  @override
  final double? socPrecisePct;
  @override
  final int? currentTripId;
  @override
  final double? tripDistanceKm;
  @override
  final double? tripEnergyUsedPreciseKwh;
  @override
  final double? tripAvgConsumptionPreciseKwh100km;
  @override
  final Duration? tripDuration;
  @override
  final double? tripPeakSpeedKmh;
  @override
  final double? tripCurrentAvgSpeedKmh;

  @override
  bool get chargingLogActive => false;
  @override
  int get chargingLogRowsWritten => 0;
  @override
  double? get chargingBlockAvgPassSeconds => null;

  @override
  double? readNumeric(String ecuTx, String did) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeCloudSync extends ChangeNotifier implements CloudSyncService {
  FakeCloudSync({this.isRegistered = true, this.status = CloudSyncStatus.idle});

  @override
  final bool isRegistered;
  @override
  final CloudSyncStatus status;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class FakeEnergySplit implements EnergySplitService {
  FakeEnergySplit(LiveEnergySplit? value) : live = ValueNotifier(value);

  @override
  final ValueNotifier<LiveEnergySplit?> live;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Голова: платформа HAL есть и проверена, источник — машина, поток идёт.
/// Остальное — как у настоящего сервиса без событий.
class HeadUnitHal extends HalTelemetryService {
  HeadUnitHal() : super();

  @override
  bool get canUseHal => true;
  @override
  bool get platformProbed => true;
  @override
  HalSourceMode get mode => HalSourceMode.halOnly;
  @override
  bool get running => true;
}
