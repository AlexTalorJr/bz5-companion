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

import 'package:bz5_companion/data/database.dart';
import 'package:bz5_companion/services/cell_pair.dart';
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
    // v0.2.48+247: экраны водителя и ячеек.
    this.vehicleSpeedKmh,
    this.instantPowerKw,
    this.powerFlowDirection,
    this.parkingPawlEngaged,
    this.rangeEstimateKm,
    this.packVoltageFromCells,
    this.hvBusV,
    this.packCurrentA,
    this.packCellCount,
    this.packModuleCount,
    this.globalMinCellMv,
    this.globalMaxCellMv,
    this.globalMinCellIndex,
    this.globalMaxCellIndex,
    this.tripMinTempC,
    this.tripMaxTempC,
    this.sohAhPct,
    this.liveCells = const [],
    this.moduleSnapshots = const [],
    this.numerics = const {},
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
  final double? vehicleSpeedKmh;
  @override
  final double? instantPowerKw;
  @override
  final int? powerFlowDirection;
  @override
  final bool? parkingPawlEngaged;
  @override
  final double? rangeEstimateKm;
  @override
  final double? packVoltageFromCells;
  @override
  final double? hvBusV;
  @override
  final double? packCurrentA;
  @override
  final int? packCellCount;
  @override
  final int? packModuleCount;
  @override
  final int? globalMinCellMv;
  @override
  final int? globalMaxCellMv;
  @override
  final int? globalMinCellIndex;
  @override
  final int? globalMaxCellIndex;
  @override
  final double? tripMinTempC;
  @override
  final double? tripMaxTempC;
  @override
  final double? sohAhPct;
  @override
  final List<int> liveCells;
  @override
  final List<ModuleSnapshot> moduleSnapshots;

  /// Ответы readNumeric по ключу '<ECU>/<DID>', например '791/0009'
  /// (передача). Нет ключа — null, как у сервиса без данных.
  final Map<String, double> numerics;

  // Ненулевые члены, которые читают экраны водителя и ячеек: без
  // явного значения noSuchMethod вернул бы null и уронил тест.
  @override
  bool get matchSpeedometer => false;
  @override
  List<ChargingSample> get chargingHistory => const [];

  @override
  bool get chargingLogActive => false;
  @override
  int get chargingLogRowsWritten => 0;
  @override
  double? get chargingBlockAvgPassSeconds => null;

  @override
  double? readNumeric(String ecuTx, String did) => numerics['$ecuTx/$did'];

  @override
  AppDatabase get db => FakeTripDb();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// v0.2.58+257: карточка поездки читает разброс ячеек из базы. Метод без
/// `@override`: на коде родителя его может не быть.
class FakeTripDb implements AppDatabase {
  Future<Map<int, double>> tripSpreads({int? tripId}) async =>
      {if (tripId != null) tripId: 9};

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

/// v0.2.48+247: голова с данными BMS для экрана ячеек — сводка HAL
/// (без донгла поячеечных значений нет). Значения — как в поездке
/// 02.12: пара ячеек 3,301–3,309 В, батарея 21 °C, изоляция 14,7 МОм.
class CellsHal extends HeadUnitHal {
  @override
  bool get useHalForCellSpread => true;
  @override
  CellTriple? get halCellTripleForDisplay =>
      (minMv: 3301.0, maxMv: 3309.0, spreadMv: 8.0);
  @override
  double? get halCellIdxLowest => 47;
  @override
  double? get halCellIdxHighest => 112;
  @override
  double? get halBatteryTempC => 21;
  @override
  bool get useHalForInsulation => true;
  @override
  double? get halInsulationMOhm => 14.7;
  @override
  double? get halSohAhPct => 97.5;
}
