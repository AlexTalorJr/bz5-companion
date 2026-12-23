/// Машины, на которых приложение проверено. Список один: из него выбор при
/// привязке и паспортные данные батареи.
///
/// v0.2.54+253 (решение владельца 23.12): только bZ5 и bZ3. До этого здесь
/// было 29 моделей Toyota, BYD и Denza и ещё один список с сервера. Другую
/// машину можно вписать словами: сервер хранит строки как есть и по ним
/// узнаёт модель, поэтому чужую нельзя записывать как bZ5.
library;

import '../services/charge_deriver.dart' show kPackKwh;

const String kSupportedMake = 'Toyota';
const List<String> kSupportedModels = ['bZ5', 'bZ3'];

/// Новая батарея: ёмкость, кВт·ч и А·ч, число ячеек LFP. У bZ5 и bZ3 она
/// одинаковая (подтверждено данными BZ3 23.12). О другой машине эти числа
/// не говорятся.
typedef BatterySpec = ({double kwh, int ah, int cells});

const Map<String, BatterySpec> kBatterySpecs = {
  'bZ5': (kwh: kPackKwh, ah: 150, cells: 136),
  'bZ3': (kwh: kPackKwh, ah: 150, cells: 136),
};

/// Модель по платформе HAL; null — платформа другая.
String? modelOfPlatform(Object? platformId) => switch (platformId) {
      'BZ5' => 'bZ5',
      'BZ3' => 'bZ3',
      _ => null,
    };
