// v0.2.58+257 — сколько ждать на зарядке и холодная батарея.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:bz5_companion/services/hal_telemetry_service.dart';
import 'package:bz5_companion/services/soc_resolver.dart';

import 'golden/support/fakes.dart';

class _Hal extends HalTelemetryService {
  _Hal({this.type, required this.kw, required this.soc, this.temp});
  final String? type;
  final double kw, soc;
  final double? temp;
  @override
  String? get halChargerTypeLabel => type;
  @override
  double? get halChargePowerKw => kw;
  @override
  bool get useHalForSoc => true;
  @override
  double? get halSocPct => soc;
  @override
  double? get halBatteryTempC => temp;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('сколько ждать на зарядке', () {
    ({bool to80, int seconds})? wait(_Hal h) =>
        resolveChargeWait(h, FakeConnection());
    double? cold(_Hal h) => resolveColdFastCharge(h, FakeConnection());
    test('быстрая — до 80 %, потом и медленная — до 100', () {
      // 20 % от 60 до 80 = 13,056 кВт·ч.
      final w = wait(_Hal(type: 'DC', kw: 65.28, soc: 60))!;
      expect(w.to80, isTrue);
      expect(w.seconds, 720);
      expect(wait(_Hal(type: 'DC', kw: 30, soc: 81))!.to80, isFalse);
      expect(wait(_Hal(type: 'AC', kw: 3, soc: 20))!.to80, isFalse);
      expect(wait(_Hal(type: 'DC', kw: 0, soc: 20)), isNull);
    });
    test('тип неизвестен — по мощности', () {
      expect(wait(_Hal(kw: 11, soc: 20))!.to80, isFalse);
      expect(wait(_Hal(kw: 11.5, soc: 20))!.to80, isTrue);
    });
    test('холод: только на быстрой, ниже 15 °C и до 80 %', () {
      expect(cold(_Hal(type: 'DC', kw: 46, soc: 34, temp: 7)), 7);
      expect(cold(_Hal(type: 'DC', kw: 60, soc: 34, temp: 15)), isNull);
      expect(cold(_Hal(type: 'DC', kw: 60, soc: 34)), isNull);
      expect(cold(_Hal(type: 'AC', kw: 3, soc: 34, temp: 7)), isNull);
      expect(cold(_Hal(type: 'DC', kw: 30, soc: 85, temp: 7)), isNull);
    });
  });
}
