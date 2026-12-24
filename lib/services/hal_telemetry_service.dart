/// HAL telemetry service — overlapping data source for the display layer.
///
/// v0.1.29+64 proved the pattern with SPEED (HAL=cluster, confirmed on a
/// live drive); v0.1.29+66 extends it to the full overlapping wave:
/// pack_voltage, pack_current (as derived power), gear_enum and SOC —
/// each one an invisible source swap inside the SAME widget, with
/// automatic per-name fallback to OBD2.
///
/// Owns the live HAL push-telemetry subscription (the +61/+62 stream) and
/// exposes the latest decoded values the UI cares about.
///
/// Source policy (persisted in prefs 'hal_source_mode'):
///   - auto      : prefer HAL when its stream is live and fresh, else OBD2
///   - halOnly   : force HAL (display shows nothing if HAL is stale/down)
///   - obd2Only  : never use HAL for display (stream may still run for the
///                 HAL Test screen, but the resolver ignores it)
///
/// IMPORTANT — honesty of the data layer: this service feeds the DISPLAYED
/// speedometer only. Trip aggregates / livelog continue to read the OBD2
/// ConnectionService.vehicleSpeedKmh untouched, so the recorded data stays
/// single-sourced and honest during the pilot. Promoting HAL into the
/// aggregate path is a later, deliberate step.
library;

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'autostart_arm.dart';
import 'package:shared_preferences/shared_preferences.dart';
// v0.1.39+138: Value for the SnapshotsCompanion of the HAL snapshot
// writer — same show-only import shape as connection.dart line 5.
import 'package:drift/drift.dart' show Value;

import '../data/database.dart';
import 'bg_trip_builder.dart';
import 'cell_pair.dart';
import 'energy_split_service.dart';
import 'energy_dump_store.dart';
import 'charge_state.dart';
import 'firehose_check.dart';
import 'hal_bg_journal.dart';
import 'hal_telemetry_channel.dart';
import 'native_car_channel.dart';
import 'parked_climate.dart';
import 'range_estimate.dart';

enum HalSourceMode { auto, halOnly, obd2Only }

HalSourceMode _modeFromString(String? s) {
  switch (s) {
    case 'halOnly':
      return HalSourceMode.halOnly;
    case 'obd2Only':
      return HalSourceMode.obd2Only;
    default:
      return HalSourceMode.auto;
  }
}

String _modeToString(HalSourceMode m) {
  switch (m) {
    case HalSourceMode.halOnly:
      return 'halOnly';
    case HalSourceMode.obd2Only:
      return 'obd2Only';
    case HalSourceMode.auto:
      return 'auto';
  }
}

/// v0.1.32+131: user-selectable SOC for the UI (prefs 'soc_source').
///
/// The car keeps TWO state-of-charge figures and they legitimately differ
/// by ~1-2% (non-linearly across the range):
///   - display : the buffered/scaled percentage the instrument cluster
///               shows (HAL soc_display, live-verified equal to the
///               cluster on 2026-06-11). Integer, event-driven.
///   - precise : the BMS-internal (true) SOC — HAL soc_precise, 0.1%
///               resolution, ~30 s cadence.
/// Showing `precise` (the pre-+131 behaviour) made users compare against
/// the cluster and conclude the app "lies". Default is therefore
/// `display`; `precise` remains one toggle away for those who want the
/// real figure. The setting changes DISPLAYED digits only — trip energy,
/// SOH and charging-ETA math stay on precise unconditionally.
enum SocSource { display, precise }

SocSource _socSourceFromString(String? s) =>
    s == 'precise' ? SocSource.precise : SocSource.display;

String _socSourceToString(SocSource s) =>
    s == SocSource.precise ? 'precise' : 'display';

/// v0.1.67+166 (D1) — ШОВ ДЛЯ ТЕСТОВ.
///
/// Ровно те девять членов [HalTelemetryService], которые трогает
/// `SpeedProfileService`, и ничего сверх. Движок «Замеров» — чистый
/// конечный автомат над потоком событий, и единственное, что мешало
/// его тестировать, — прибитый к платформенному каналу синглтон
/// `HalTelemetryChannel.instance` внутри реализации.
///
/// Интерфейс поведения не меняет: [HalTelemetryService] реализует его
/// теми же членами, что и раньше. AA2 не задет — `connection.dart`
/// здесь по-прежнему не упоминается ни разу.
///
/// Наследует [Listenable] ради addListener/removeListener: движок
/// подписывается на сервис как на ChangeNotifier.
abstract class HalTelemetrySource implements Listenable {
  Stream<HalEvent> get rawEvents;
  Future<void> retainStream();
  Future<void> releaseStream();
  bool get canUseHal;
  bool get platformProbed;
  bool halFresh(String name);
  double? halValue(String name);

  /// v0.2.37+236: наружная температура (`fh_temp_out_c`) недостоверна до
  /// конца поездки — сверка с HAL разошлась. Атлас при этом пишет такты в
  /// «t° неизвестна» сразу, не дожидаясь срока свежести.
  bool get halOutsideTempUntrusted;
}

/// v0.1.89+188 — фоновый хвост, найденный для подхвата.
typedef _HalJoinTail = ({
  DateTime start,
  DateTime end,
  double? startOdo,
  double? startSoc,
  double distanceKm,
  double? peakSpeedKmh,
  double? minTempC,
  double? maxTempC,
});

/// v0.2.11+210: точка сессионной истории зарядки для графиков экрана.
/// Наполняется от зарядных событий с прореживанием >=60 с — переживает
/// скупой ON-CHANGE на медленной AC (поле 18.08: один замер тока в ~5 мин).
typedef HalChargePoint = ({
  DateTime t,
  double? kw,
  int? cellMinMv,
  int? cellMaxMv,
  double? tempC,
  double? socPct,
});

class HalTelemetryService extends ChangeNotifier
    implements HalTelemetrySource {
  final _hal = HalTelemetryChannel.instance;
  StreamSubscription<HalEvent>? _sub;

  // v0.1.29+87: optional diagnostic sink. When [_diagDb] is set, the HAL
  // stream is throttle-logged to the hal_samples table so an export can
  // show what HAL/BigData actually delivered (closing the blind spot where
  // HAL lived only in memory). Null in tests / if not wired — logging is
  // then simply skipped. [_currentTripId] lets rows be tagged with the
  // active OBD2 trip when one exists, without importing ConnectionService.
  final AppDatabase? _diagDb;

  /// v0.1.83+182: итог последнего втягивания фонового журнала. Показывается
  /// в разделе хранилища. Null означает «журнала не было», а не «ноль строк»
  /// — различать обязательно: второе означало бы поездку без событий, то
  /// есть отрицательный ответ на главное неизвестное.
  HalBgIngestResult? _lastBgIngest;
  HalBgIngestResult? get lastBgIngest => _lastBgIngest;

  /// v0.1.86+185: отчёт последней сборки поездок из фоновых строк.
  /// Живёт рядом с отчётом втягивания и по той же причине: считается
  /// всегда, читается тем, кому надо.
  BgTripBuildResult? _lastBgTrips;
  BgTripBuildResult? get lastBgTrips => _lastBgTrips;
  final int? Function()? _currentTripId;
  // v0.1.29+106: reads ConnectionService.isBleConnected — true when an ELM327
  // dongle is physically connected RIGHT NOW. Trip ownership keys off this
  // fact (NOT the source mode): dongle present → OBD2 owns the trip and the
  // HAL tracker stays silent; dongle absent → HAL owns, in ANY mode. AA2-safe:
  // a bool callback, never an import of ConnectionService (same one-way bridge
  // as _currentTripId). Null in tests / if unwired → treated as "no dongle".
  final bool Function()? _dongleConnected;

  HalTelemetryService({
    AppDatabase? diagDb,
    int? Function()? currentTripId,
    bool Function()? dongleConnected,
  })  : _diagDb = diagDb,
        _currentTripId = currentTripId,
        _dongleConnected = dongleConnected;

  HalSourceMode _mode = HalSourceMode.auto;
  HalSourceMode get mode => _mode;

  // v0.1.32+131: UI SOC source (see the SocSource doc above). Read by
  // resolveUiSocPct (soc_resolver.dart); persisted in init()/setSocSource.
  SocSource _socSource = SocSource.display;
  SocSource get socSource => _socSource;

  // v0.1.29+83: platform gate. HAL only exists on the BYD head unit (the
  // BYDAutoBodyworkDevice framework class is present there and absent on a
  // phone). Probed once in init() via the same reflection NativeDetector
  // uses — no CAN I/O, .kt untouched. When false (phone), halOnly is not a
  // real option: the UI hides the HAL radio and the startup gate never
  // unblocks on it. Truth source for "can this device do HAL at all".
  bool _isHeadUnit = false;
  bool get canUseHal => _isHeadUnit;

  // v0.1.40+139: false until the init() platform probe has actually run.
  // The stale-dashboard gate needs to tell "phone" apart from "head unit
  // whose probe hasn't settled yet" — canUseHal alone reads false in both
  // cases, which would flash the stale cards on a cold-starting BZ3.
  bool _platformProbed = false;
  bool get platformProbed => _platformProbed;

  bool _running = false;
  bool get running => _running;

  /// v0.1.29+84: HAL is the active driving source — pinned to halOnly AND
  /// the stream is up. The driver screen's middle band (motor rpm/torque/
  /// power, motor/inverter temp via HalExtrasPanel) was previously gated on
  /// an OBD2 trip (currentTripId), so in halOnly without a BLE dongle the
  /// whole band — and all motor data — vanished even though the signals
  /// flow. This getter lets the band show on live HAL alone. The panel
  /// itself is honest per-signal (held→shown, stale→dimmed, absent→"—"),
  /// so showing it with some cells empty on a stationary car is fine.
  bool get halDriveActive => _mode == HalSourceMode.halOnly && _running;

  /// v0.1.29+99: does HAL own trip creation right now? Used by the OBD2
  /// tracker (via a callback set in main) to suppress its own trip rows so
  /// only ONE tracker writes Trips at a time — otherwise, with the dongle
  /// connected in halOnly, both trackers opened a trip into the same table
  /// and history showed two simultaneous "ACTIVE" trips (the #45 OBD2 +
  /// #46 HAL pair seen on 2026-06-27).
  ///
  /// v0.1.29+106: ownership keys off the DONGLE, not the mode (Alex, 30 Jun).
  ///   dongle connected  → OBD2 owns; HAL stays silent (only OBD2 can read
  ///                       UDS, so it's the right owner whenever it's live).
  ///   dongle absent      → HAL owns, in ANY mode — this fixes bug C, where
  ///                       in `auto` with no dongle NEITHER tracker logged a
  ///                       trip (HAL waited for halOnly, OBD2 was dead).
  /// Gated on `_running` too, so a dead HAL stream doesn't claim ownership.
  /// No duplicates: dongle present → only OBD2 can physically log; absent →
  /// only HAL. The cumulative-energy SUM stays clean. Distinct from
  /// halDriveActive (display-only, halOnly-bound) — the dashboard is unaffected.
  bool get halOwnsTrip => _running && !(_dongleConnected?.call() ?? false);

  HalStartStatus? _status;
  HalStartStatus? get status => _status;

  // ─── Latest decoded values (v0.1.29+66 overlapping wave) ────────────
  //
  // Per-name latest sample. Two freshness classes, matching how the HAL
  // actually delivers (field rates from the 2026-06-11 drive, HAL Test):
  //
  //  * CONTINUOUS — pushed at a steady rate while the stream is up:
  //      speed ~8 Hz, pack_current ~2.2 Hz, pack_voltage ~0.8 Hz.
  //      Freshness = sample age within a per-name
  //      window; a stall (binder loss) trips the fallback well before
  //      the user notices a frozen value.
  //  * EVENT-DRIVEN — pushed only when the value CHANGES: soc_display,
  //      soc_battery (0.0 Hz at steady state; SOC can sit for many
  //      minutes) and — v0.1.29+111 — gear_enum: the selector pushes ONE
  //      frame per lever move (the +96 export showed 348/1014/1497 s
  //      mid-drive gaps; the "~3.4 Hz" from the 2026-06-11 drive was an
  //      artifact of frequent shifting during that test). Under the old
  //      6 s window + 90 s hold the gear cell fell back to OBD2 — a dash
  //      without a dongle — 90 s after every shift. An age window would
  //      falsely expire event-driven names, so they count as fresh while
  //      the stream is RUNNING and are cleared on stop.
  static const Map<String, Duration> _continuousWindow = {
    'speed': Duration(milliseconds: 1500),
    'pack_voltage': Duration(seconds: 6),
    // v0.2.0+199: дробное напряжение с того же устройства. Та же
    // придержка, что у целочисленного зеркала — поток тот же.
    'pack_voltage_fine': Duration(seconds: 6),
    'pack_current': Duration(seconds: 6),
    // v0.1.29+72: battery/drive temperatures. Slow signals — probe runs
    // ~0.5 Hz (n=12-15 per recon chunk), motor/inverter similar — so the
    // freshness window is generous (8 s) to avoid flicker between updates.
    'probe_highest_temp': Duration(seconds: 8),
    'motor_temp': Duration(seconds: 8),
    'inverter_temp': Duration(seconds: 8),
    // v0.1.29+74: odometer + trip meters. Monotonic, change slowly; the
    // sticky hold keeps them populated. Generous window.
    'odometer': Duration(seconds: 10),
    'trip_a': Duration(seconds: 10),
    'trip_b': Duration(seconds: 10),
    // v0.1.29+75: drive-side motor signals (BYDAutoEngineDevice). Fast,
    // live drive data — rpm/torque/power update with the powertrain, so
    // the window is tight (1.5 s) like speed; the sticky hold still keeps
    // the driver HAL split populated across brief gaps (dims via isStale).
    'motor_rpm': Duration(milliseconds: 1500),
    'motor_torque': Duration(milliseconds: 1500),
    // v0.2.35+234: recon p158 — motor_power стал battery_power_kw.
    'battery_power_kw': Duration(milliseconds: 1500),
    // v0.2.37+236: поля firehose, у которых появились потребители (экран
    // зарядки, атлас). Кадры 0x2EB и 0x2FC идут около 1 Гц — 10 с покрывают
    // несколько пропусков подряд; 0x2D0 идёт раз в 30 с.
    'fh_charging_device_state': Duration(seconds: 10),
    'fh_charging_gun_connect_state': Duration(seconds: 10),
    'fh_charging_type': Duration(seconds: 10),
    'fh_temp_out_c': Duration(seconds: 10),
    'gb_cycle_regen_kwh': Duration(seconds: 90),
    // v0.2.41+240: остаток пака 0x2EE — та же группа gb_*, что и 0x2D0
    // (на BZ3 раз в 30 с), то же окно. Потребители — запас хода и
    // «потрачено» поездки ([halRemainingKwh]).
    'gb_remaining_energy_kwh': Duration(seconds: 90),
    // v0.2.38+237: ток нагрузки 12 В, кадр около 1 Гц на BZ5. Окно — для
    // общего halFresh; потребитель [halBoard12Kw] держит значение по
    // [Board12Hold] (+239: на BZ3 кадр раз в 30 с).
    'dcdc_load_current_a': Duration(seconds: 10),
    // v0.1.29+82: brake_pedal is EDGE-triggered (frame on change only) and
    // now STICKY — halBrakePedalPressed reads the held _lastGood value, not
    // halFresh, so this window is no longer the gate. Kept (used by isStale/
    // halFresh elsewhere); 3 s is harmless given the value is held sticky.
    'brake_pedal': Duration(seconds: 3),
    // v0.1.29+84: BigData-borne battery signals (recon confirmed flowing
    // via DecodedStreamSink on v0.10.68, ground-truth-matched). cell_v
    // lo/hi update with balancing — moderately fast, 6 s like pack_voltage.
    // cell_idx tracks the same frames. insulation is slow (Statistic), so a
    // generous 30 s window avoids flicker between sparse updates.
    'cell_v_lowest': Duration(seconds: 6),
    'cell_v_highest': Duration(seconds: 6),
    'cell_idx_lowest': Duration(seconds: 6),
    'cell_idx_highest': Duration(seconds: 6),
    // v0.2.3+202: insulation_resistance переехало в _eventDriven ниже.
    // Здесь его запись была бы мёртвой — halFresh спрашивает _eventDriven
    // первым, — а мёртвое объявление рано или поздно прочтут как
    // действующее.
    // v0.1.29+86: fractional SOC from BigData 0x044C (recon p091 decode
    // record → soc_precise, DBL = u16LE[10]×0.1). Confirmed by Друг 3 to
    // arrive once per ~30 s on the CAN bus (NOT 1 Hz — frame is genuinely
    // sparse; whitelist did not raise the rate). Window set to 75 s — a
    // 2.5× cushion over the 30 s cadence so a single dropped frame does
    // not expire it (continuous-tight windows would falsely flap it).
    'soc_precise': Duration(seconds: 75),
    // v0.1.29+90: BigData BMS signals. soh (0x02D3 b[10]) arrives ~1 Hz —
    // a short 10 s window is enough. battery_temp_bigdata (0x044C b[7])
    // shares 0x044C's ~30 s cadence → 75 s window like soc_precise.
    'soh': Duration(seconds: 10),
    'battery_temp_bigdata': Duration(seconds: 75),
  };
  // soc_precise is NOT event-driven — it arrives on a steady ~30 s tick,
  // so it lives in _continuousWindow above, not in _eventDriven (those are
  // the integer-SOC change-only frames). See halSocForTrip below.
  static const Set<String> _eventDriven = {
    'soc_display', 'soc_battery',
    // v0.1.29+111: gear is event-driven (see the class comment) — display
    // now holds it for the whole running stream, like _stickyGear does
    // for the trip machine and +82 did for brake_pedal.
    'gear_enum',
    // v0.2.3+202: сопротивление изоляции приходит редко и без
    // расписания — платформа шлёт кадр, когда сама решит. Срок годности
    // в 30 или 90 секунд для него бессмысленен: значение не портится от
    // того, что следующий кадр задержался. Прежняя запись в
    // _continuousWindow (30 с) убрана — она противоречила этой.
    'insulation_resistance',
    // ── v0.2.15+214: ток пака событийный, и это доказано полем ──
    //
    // AC-сессия 28.08 21:16-21:23 (экспорт 31.08): ток пришёл ТРИ раза за
    // семь минут — −6.0 A, −6.5 A, −6.6 A, разрывы 221 и 121 секунда.
    // Окно _coreHold = 90 с короче обоих, поэтому `_useHal('pack_current')`
    // возвращал false, `halPowerKw` отдавал null, и экран падал на
    // заниженную оценку по счётчику: на фото 2.9 kW без знака в 21:16,
    // дальше ≈1.7 до конца сессии.
    //
    // Причина редкости — не смерть потока, а природа сигнала: на AC ток
    // около −6 A и почти не меняется, событиям неоткуда взяться. У разведки
    // на DC −190 A с колебаниями, события идут часто, разрывы короткие.
    // Одно поведение при разной величине тока.
    //
    // Возраст значения теперь виден наружу через [halPackCurrentHeld] —
    // бессрочное удержание без такого признака показывало бы минутной
    // давности число как сегодняшнее.
    'pack_current',
  };

  // Range guards per name — same role as the 0..220 speed guard from the
  // +64 pilot: drop frame-misalignment junk before it reaches a display.
  static const Map<String, (double, double)> _range = {
    'speed': (0, 220),
    'pack_voltage': (250, 500),
    // Тот же коридор, что у целочисленного: 136 ячеек LFP дают
    // 415…479 В по наблюдениям, запас с обеих сторон.
    'pack_voltage_fine': (250, 500),
    'pack_current': (-600, 600),
    // v0.2.31+230: ток инвертора (0x40800008, перекрытие companion) —
    // второй ток модели разделения v2. Без имени здесь событие
    // отбрасывалось: за всю историю 65 строк. Коридор тот же, что у тока
    // батареи; на P ровно 0.
    'inverter_current': (-600, 600),
    'gear_enum': (0, 15),
    'soc_display': (0, 100),
    'soc_battery': (0, 100),
    // v0.1.29+72: temperatures. probe_highest_temp verified as battery
    // temp (HAL 22 °C = cluster Bat 21 °C, recon p083 promotes it as
    // canonical). motor/inverter are distinct sensors (r=0.03). Guard
    // band −40..150 °C drops frame-misalignment junk (e.g. the broken
    // cell_temp_lowest 1.03e9 raw).
    'probe_highest_temp': (-40, 150),
    'motor_temp': (-40, 150),
    'inverter_temp': (-40, 150),
    // v0.1.29+74: odometer up to 1e6 km; trips up to 100k km. Lower bound
    // 0 (can't be negative). Decoder already applies ×0.1 → value in km.
    'odometer': (0, 1000000),
    'trip_a': (0, 100000),
    'trip_b': (0, 100000),
    // v0.1.29+75: motor signals. rpm 0..25000 (nameplate max ~16000, head-
    // room above); torque ±400 Nm (peak 330 Nm nameplate, signed for
    // regen); power ±250 kW (peak 208 ≈ 200 kW spec, signed for regen).
    // Guards drop frame-misalignment junk before display.
    //
    // v0.2.4+203 — ОБОРОТЫ СТАЛИ ЗНАКОВЫМИ. Задний ход даёт отрицательные
    // обороты: экспорт 11.08 показал −461…9385 при 266 отброшенных
    // замерах из 13 434, то есть 2 %. Отбрасывалось не мусорное
    // выравнивание кадра, а вся езда назад, и на панели обороты в заднем
    // ходу гасли.
    //
    // Страж `battery_power_kw` (до +234 `motor_power`) НЕ трогаем сознательно. Он отбраковывает 6
    // замеров из 8863, и все шесть — ровно 3095 с 0x15100020 в разные
    // дни. Одинаковое до цифры значение — это метка «нет данных» от
    // машины, а не настоящая мощность 3 МВт. Здесь страж работает как
    // задумано.
    'motor_rpm': (-25000, 25000),
    'motor_torque': (-400, 400),
    'battery_power_kw': (-250, 250),
    // v0.1.29+80: brake-pedal toggle (GEARBOX_BRAKE_PEDAL, already decoded
    // by the vendored DecoderTable and pushed via the Gearbox subscription;
    // adding it to _range is what makes the service actually CONSUME it).
    // 0 = released, 1 = pressed. Guard 0..1 drops any junk.
    'brake_pedal': (0, 1),
    // v0.1.29+84: BigData battery signals. cell_v LFP 3.10–3.44 V observed
    // (recon) → guard 2.5..4.0 drops misalignment junk. cell_idx 1..136
    // (pack is 136S) → guard 0..200.
    //
    // v0.2.4+203 — СТРАЖ ИЗОЛЯЦИИ ПЕРЕВЕДЁН В МЕГАОМЫ, И ЭТО ПОЧИНКА
    // ДЕФЕКТА, ЖИВШЕГО С +84.
    //
    // Замечание «insulation arrives RAW, scale ×0.001 NOT applied
    // upstream» было неверным. Масштаб применяет Kotlin:
    // `CompanionDecoderOverrides` заводит 0x47300018 со `scale = 0.001`,
    // то есть сюда приходят готовые мегаомы — 6.1…17.1 по 108 замерам
    // экспорта 11.08. Страж стоял в килоомах, 14.7 < 1000, и
    // отбраковывались ВСЕ 100 % замеров прямо здесь, до записи в
    // `_latest` и до `_lastGood`. Ячейка изоляции на экране была пустой
    // с самого своего появления.
    //
    // Низ 0.01 МОм, а не 1: норматив ISO 6469-3 для постоянного тока при
    // 452 В требует 0.045 МОм, и страж, отсекающий всё ниже единицы,
    // выбросил бы ровно то показание, ради которого ячейка существует —
    // настоящее падение изоляции. Ноль и отрицательные не проходят, а
    // приговор по числу выносит `_insulVerdict`, а не страж.
    'cell_v_lowest': (2.5, 4.0),
    'cell_v_highest': (2.5, 4.0),
    'cell_idx_lowest': (0, 200),
    'cell_idx_highest': (0, 200),
    'insulation_resistance': (0.01, 100),
    // v0.1.29+86: fractional SOC (soc_precise) is a percentage. Recon
    // already validates frame integrity upstream (length==14 AND the
    // b[10]+b[13]==325 checksum AND 0..100) and emits null on failure, so
    // anything that reaches us is in-range; this guard is the same belt-
    // and-braces 0..100 we use for the integer SOC names.
    'soc_precise': (0, 100),
    // v0.1.29+90: SOH percent (0x02D3 b[10], =97 confirmed). battery_temp
    // from BigData (0x044C b[7], °C = raw−40) shares the temp guard band.
    'soh': (0, 100),
    'battery_temp_bigdata': (-40, 150),
    // v0.1.44+143: accumulated charge energy (BYDAutoChargingDevice|
    // 0x2C100818, recon p084 — verified live on AC). v0.2.16+215: НЕ
    // пожизненный и НЕ kWh 1:1 — см. заметку у _kHalEnergyRiseWindow. Страж
    // остаётся широкой полосой здравого смысла; детектор потребляет его
    // строго по производной (см. _trackChargeEnergy). NOT sticky, NOT
    // displayed.
    'charge_energy_kwh': (0, 10000000),
    // v0.2.9+208 — СТРАЖИ ДЛЯ 29 ИМЁН, ПИСАВШИХСЯ БЕЗ НИХ. Диапазоны
    // сняты с экспорта 17.08 (518k строк, 12 дней); границы = наблюдённое
    // с запасом. cell_temp_lowest за всю историю не дал НИ ОДНОГО
    // здравого значения (28 строк, все ~1.03e9 — мусор выравнивания
    // кадра); температурная полоса дропает их все, и это задумано.
    'motor_control_voltage': (0, 600),        // 45…465 набл.
    'ev_range': (0, 1000),                    // 120…446 км
    'avg_consumption_50km': (0, 100),         // 12…15.4
    'epb_state': (0, 15),                     // enum 0…2
    'cell_temp_lowest': (-40, 150),
    // v0.2.37+236: имя recon p159 (было charging_gun_state).
    'charging_gun_connect_state': (0, 15),    // enum 1/2/3, поле 14–16.08
    // v0.2.37+236: состояние зарядки по HAL (recon p159) — 15 покой,
    // 0 старт, 1 зарядка, 2 остановка; событие на изменение. Запасной
    // источник этапа за firehose и строка в hal_samples.
    'charging_device_state': (0, 15),
    // Бортовое зарядное, только AC (0/1/2/3). Потребителя нет — только
    // hal_samples, для сверки порядка событий с recon.
    'charging_working_status': (0, 15),
    // v0.2.36+235: флаг кабеля 0/1 (0x0A50000D). С +207 был в липких и в
    // геттере, но не здесь — фильтр выбрасывал его, в hal_samples за всю
    // историю ни строки. Друг 3 13.11: на AC приходит 1 через 0.2 с после
    // пистолета.
    'charger_connect_state': (0, 15),
    'tyre_pressure_fl': (0, 600),             // 275…302 кПа, все четыре
    'tyre_pressure_fr': (0, 600),
    'tyre_pressure_rl': (0, 600),
    'tyre_pressure_rr': (0, 600),
    'tyre_temp_fl': (-40, 150),
    'tyre_temp_fr': (-40, 150),
    'tyre_temp_rl': (-40, 150),
    'tyre_temp_rr': (-40, 150),
    'radar_obstacle_left': (0, 1000),         // 127 = «чисто», дм
    'radar_obstacle_right': (0, 1000),
    'radar_obstacle_left_front': (0, 1000),
    'radar_obstacle_right_front': (0, 1000),
    'radar_obstacle_front_left_mid': (0, 1000),
    'radar_obstacle_front_right_mid': (0, 1000),
    'radar_obstacle_left_rear': (0, 1000),
    'radar_obstacle_right_rear': (0, 1000),
    'radar_state_left': (0, 15),              // enum 0…3, все семь
    'radar_state_right': (0, 15),
    'radar_state_left_front': (0, 15),
    'radar_state_right_front': (0, 15),
    'radar_state_front_left_mid': (0, 15),
    'radar_state_front_right_mid': (0, 15),
    'radar_state_right_rear': (0, 15),
  };

  final Map<String, ({double value, DateTime at})> _latest = {};

  /// v0.1.29+73: sticky cache for the slow temperature signals. probe /
  /// motor / inverter update at ~0.5 Hz and individual frames sometimes
  /// arrive misaligned (dropped by the range guard), so the plain
  /// _latest+8s-window flickers to "—" between good frames. The temps are
  /// physically slow (battery/coolant temperature can't jump in seconds),
  /// so we keep the last in-range value for a long hold (90 s) and only
  /// fall back to OBD2/"—" if the stream is truly gone. A bad/out-of-range
  /// frame never overwrites a good one — it's simply ignored.
  static const _tempHold = Duration(seconds: 90);

  /// v0.1.29+74: the discrete-source UX (HAL vs OBD2, no Auto) needs the
  /// overlapping core (speed/V/I/SOC/power/gear + odometer) to keep
  /// reading even across brief stream gaps when the user pinned HAL —
  /// otherwise the widgets would blink. So ALL of these get the same
  /// sticky hold as temps: the last good value is retained for _coreHold,
  /// and [isStale] reports when the retained value is older than the
  /// per-name freshness window so the UI can dim it (held but ageing).
  /// This does NOT change auto-mode behaviour (still per-name OBD2
  /// fallback) — it only adds the held value + staleness signal.
  static const _coreHold = Duration(seconds: 90);
  static const _stickyNames = {
    'speed', 'pack_voltage', 'pack_current', 'gear_enum',
    'soc_display', 'soc_battery', 'odometer', 'trip_a', 'trip_b',
    'probe_highest_temp', 'motor_temp', 'inverter_temp',
    // v0.1.29+75: motor signals held across brief drive-stream gaps so
    // the driver HAL split stays populated (dims via isStale when ageing).
    'motor_rpm', 'motor_torque', 'battery_power_kw',
    // v0.2.8+207: флаг кабеля — событийный (1 при втыкании, 0 при
    // выдёргивании, между ними часы тишины); без липкости значение
    // пропадает на первом же удержании _lastGood.
    'charger_connect_state',
    // v0.2.9+208: тип пистолета — тоже событийный (2/3 при втыкании,
    // 1 при выдёргивании), та же липкость по той же причине.
    'charging_gun_connect_state',
    // v0.2.37+236: состояние зарядки по HAL — тоже событийное.
    'charging_device_state',
    // ── v0.2.16+215: ТОЧНОЕ НАПРЯЖЕНИЕ НАКОНЕЦ ДОХОДИТ ДО МОЩНОСТИ ──
    //
    // +214 объявил «точный канал ведёт», но `halPowerKw` спрашивает
    // _useHal по точному имени, а тот для непрерывных имён читает
    // `_lastGood` — куда пишут только имена из этого набора. Имени здесь
    // не было, ветка была мертва с рождения, мощность по-прежнему жила
    // от грубого `pack_voltage`. Тот на AC-сессии 05.09 (2 ч 31 мин,
    // сборка 0.2.15.289) пришёл семью всплесками и замолчал в 19:01: из
    // 151 снимка мощность записана в 19, и ровно в тех, где грубый канал
    // моложе 90 с — совпадение 151 из 151. Остальные полтора часа экран
    // показывал оценку по счётчику, 1.7 kW при 2.9 на щитке.
    //
    // Тот же случай, что insulation_resistance в +202 и пара ячеек в +103:
    // разрешение читать есть, значения нет. Гейт CR1 теперь сторожит это
    // по устройству: любое непрерывное имя, спрошенное через _useHal,
    // обязано быть здесь.
    'pack_voltage_fine',
    // v0.1.29+82: brake_pedal is EDGE-triggered — the framework pushes a
    // frame only on CHANGE (1 on press, 0 on release), nothing while the
    // pedal is held. +81 treated it as a level signal with a 3 s freshness
    // window, so the bar went dark ~3 s into a held brake (no refresh frame
    // arrived). Owner-confirmed: a 0 frame DOES arrive on release. So hold
    // the last value sticky and let the explicit 0 clear it — the bar now
    // stays lit for the whole brake and drops the instant 0 lands.
    // _stopStream() clears _lastGood, so no cross-session latch.
    'brake_pedal',
    // v0.1.29+86: soc_precise held sticky like the other core signals so a
    // brief gap between the ~30 s frames keeps the trip energy populated
    // (dims via isStale when ageing past its 75 s window).
    'soc_precise',
    // v0.1.29+90: SOH + BigData battery temp held sticky across frame gaps
    // (soh ~1 Hz, battery_temp_bigdata ~30 s) so the dashboard cells don't
    // flicker to "—" between frames.
    'soh',
    'battery_temp_bigdata',
    // v0.1.29+105: cell-spread pair held sticky. REGRESSION FIX for +103.
    // These four flow from BYDAutoEnergyDevice (DOUBLE, ~48 Hz, dongle-free
    // via BigData) and pass the range guard in _onEvent → they land in
    // _latest, but WITHOUT being in this set they were never copied to
    // _lastGood. useHalForCellSpread → _useHal('cell_v_lowest') reads the
    // held value (_lastGood) in halOnly, found null, and the dashboard_wide
    // battery block fell through to the OBD2 branch — empty M1–M10 list +
    // an "Экстремумы: загрузка…" that never resolved (OBD2 cell extremes are
    // null with no dongle). Adding them here makes the held value populate,
    // so the +103 HAL fork fires and shows the pack-temp panel + min/max V.
    // The signal is physically present (Друг 3 confirmed) — it just wasn't
    // being held. Same treatment as soh/battery_temp_bigdata above.
    'cell_v_lowest', 'cell_v_highest',
    'cell_idx_lowest', 'cell_idx_highest',
    // ── ПРИЧИНА ПРОЧЕРКА В ЯЧЕЙКЕ ИЗОЛЯЦИИ. v0.2.3+202 ──
    //
    // Ровно тот же случай, что с парой cell_v_lowest/highest в +105.
    // Замер проходит проверку диапазона в _onEvent и ложится в _latest,
    // но БЕЗ этой строки он никогда не попадал в _lastGood. А читают
    // его только оттуда: halInsulationMOhm и useHalForInsulation оба
    // идут через _heldValue → _lastGood. Значит разрешение показывать
    // было всегда «нет», а число всегда null, и прочерк на широком
    // экране стоял постоянно, а не «после 90 секунд без кадра».
    //
    // Сигнал физически идёт — экспорт 10.08 его содержит. Не хватало
    // одной строки здесь.
    'insulation_resistance',
  };
  final Map<String, ({double value, DateTime at})> _lastGood = {};

  // ─── HAL trip tracker (v0.1.29+85, Design C) ────────────────────────
  //
  // A SECOND trip tracker that lives entirely here, mirroring the OBD2
  // ConnectionService trip math so the driver/dashboard look identical in
  // halOnly mode with no BLE dongle. The OBD2 tracker (ConnectionService)
  // is NOT touched — it keeps owning the database, history and the
  // honest single-sourced aggregates. This one is display-only:
  //
  //   distance     ← Δ HAL trip_a (cluster trip meter A)
  //   energy       ← (startSoc − nowSoc) × capacity, the SAME ΔSOC×kWh
  //                  method ConnectionService uses (batteryCapacityKwh);
  //                  v0.2.41+240: remaining 0x2EE first, see
  //                  halTripEnergyUsedKwh
  //   consumption  ← energy / distance × 100
  //   duration     ← wall clock since start
  //   peak / avg   ← accumulated from HAL speed via the ~1 s tick below
  //
  // Start: gear_enum ≠ Park (1) AND the first valid HAL SOC has arrived
  //   (latches _halTripStartSoc on that frame, so the first seconds of
  //   energy are anchored honestly to a real reading).
  // Stop / segmentation: parked (gear == P) longer than the SAME
  //   thresholds OBD2 uses (_kHalParkConfirm debounce + _kHalParkClose).
  //   On close we reset the aggregates so the next drive starts clean.
  //
  // Battery capacity duplicated here as a const (Bz5Model.batteryCapacityKwh
  // = 65.28) to avoid importing ConnectionService into this service — same
  // value, kept in sync by hand if the pack variant ever changes.
  static const double _halPackCapacityKwh = 65.28;
  // v0.1.29+105: nominal pack capacity in Ah — the 100%-SOH reference for the
  // HAL coulomb-counted SOH (full_Ah / this × 100). Duplicated here as a const
  // (Bz5Model.batteryCapacityAh = 150.0) to avoid importing ConnectionService
  // — same rationale as _halPackCapacityKwh above. The DC fast-charge session
  // of 2026-06-28 integrated 38.2 Ah over a 25.9% SOC rise → 147.5 Ah full,
  // against BMS SOH ~98%; 150.0 nominal resolves that to 98.3%. Keep in sync
  // with ConnectionService.Bz5Model.batteryCapacityAh by hand.
  static const double _halSohPackCapacityAh = 150.0;
  // ── ПОРОГ ОХВАТА ЗАРЯДА 20 → 40 %. v0.2.3+202 ──
  //
  // Близнец _kSohMinDeltaSocPct из connection.dart, обоснование там же:
  // при погрешности определения заряда на концах около 1,5 пункта окно
  // в 27 % даёт ±5,9 % на выходе, и это не оценка, а шум.
  //
  // Числа обязаны совпадать — два пути пишут в одну таблицу soh_estimates
  // (id=1 адаптер, id=2 HAL), и разные пороги дали бы две несравнимые
  // оценки в одном показе. Равенство сторожит гейт CF1.
  //
  // Все зарядки владельца за 2,5 месяца по охвату: 25,8 · 25,3 · 20,6 ·
  // 15,0 · 3,8 · 0,4 % и восемь по нулям. Порог 40 % пока не проходила
  // ни одна — это ожидаемо и есть смысл правки: лучше показать честное
  // число машины, чем свою оценку с разбросом в шесть пунктов.
  static const double _kHalSohMinDeltaSocPct = 40.0; // min SOC span to accept
  static const double _kHalSohMinCoverage = 0.90;    // min live-current frac
  // v0.1.29+116: crash-safe SOH sessions. The whole session state used to
  // live in RAM only and was finalized ONLY on a live charge→idle edge — so
  // the realistic DC-charge flow (charge, lock the car, walk away → the head
  // unit powers the process down) silently lost the entire session (Alex,
  // 3 Jul field run: 26→68% DC charge, no SOH update). While a session is
  // CONFIRMED, its running state is snapshotted to SharedPreferences every
  // _kHalSohPersistEvery; on the next init() the snapshot is consumed and,
  // if it passes the exact same ΔSOC/coverage/sanity gates, written to id=2.
  static const String _kHalSohPendingKey = 'hal_soh_pending_session';
  static const Duration _kHalSohPersistEvery = Duration(seconds: 30);
  static const double _halMovingKmh = 1.0; // > this counts as moving
  static const Duration _kHalParkConfirm = Duration(seconds: 30);
  static const Duration _kHalParkClose = Duration(minutes: 10);
  // v0.1.29+106: how often the active-trip watchdog flushes lastAliveTs + the
  // aggregate snapshot to the row. 15 s is well inside the park-close window
  // and cheap (one row update); on a kill, recovery is at most this stale.
  static const Duration _kHalAliveFlush = Duration(seconds: 15);

  // v0.1.29+104: speed-based trip-start fallback. The primary start path
  // keys off the gear selector leaving Park (see _updateHalTrip), but
  // gear_enum is EVENT-DRIVEN — a frame arrives only when the lever moves.
  // If the app launches while the car is ALREADY rolling in D, no gear
  // frame ever lands, _stickyGear stays null, and the gear path never
  // fires — so the whole drive produces no trip (the bug Alex hit). This
  // fallback starts the trip on sustained speed alone when gear is still
  // unknown: speed > _halMovingKmh held for _kHalSpeedStartConfirm. Both
  // paths funnel into _startHalTrip(), guarded by !_halTripActive, so they
  // never double-start. Distance/duration then anchor from THIS moment
  // (app launch), which is the accepted behaviour for this edge case.
  static const Duration _kHalSpeedStartConfirm = Duration(milliseconds: 2500);

  /// v0.1.89+188 — СКОЛЬКО НАЗАД ЗАГЛЯДЫВАТЬ ЗА ФОНОВЫМ ХВОСТОМ.
  ///
  /// Полчаса — не порог склейки, а потолок ЧТЕНИЯ: разрыв, режущий
  /// поездки, один на весь проект и живёт в [BgTripBuilder.kMotionGap].
  /// Дублировать его здесь значило бы завести второе определение того,
  /// что такое «та же поездка», и первое же расхождение развело бы
  /// живой путь с фоновым молча.
  static const Duration _kHalJoinLookback = Duration(minutes: 30);

  /// Насколько одометр должен вырасти, чтобы это считалось движением.
  /// Он приходит с шагом 0.1 км, поэтому порог — один шаг: меньше
  /// означало бы ловить округление, больше — терять первые сотни метров.
  static const double _kHalOdoGrowthKm = 0.1;
  // v0.1.29+101: charge-onset close. A HAL trip that doesn't close promptly
  // when the car stops can swallow a charge that starts a few minutes later
  // (observed: trip #45 ended at 4% SOC but the row showed 18% because a DC
  // charge begun ~4 min after Park flowed into the still-open trip). OBD2 is
  // immune because its isCharging gate (b00History) freezes its tracker —
  // but isCharging is OBD2-only (needs the dongle reading 790/0B00) and is
  // dead in halOnly, so the HAL tracker needs its OWN charge detector built
  // from HAL data it already has: pack_current.
  //
  // Charge ≠ regen. Regen happens WHILE MOVING and is brief; a real charge
  // is STATIONARY and sustained. Field check of trip #45 found regen bursts
  // up to 40 s at -80 A while driving at 89 km/h — so current+time ALONE
  // would false-fire mid-drive. The discriminator is speed: charge requires
  // speed ≈ 0. So: (speed ≤ _halMovingKmh) AND (pack_current < threshold)
  // held for the debounce → it's a charge, close the trip.
  static const double _kHalChargeCurrentA = -10.0; // more negative = charging
  static const Duration _kHalChargeConfirm = Duration(seconds: 20);

  // v0.1.44+143 Part B: AC charge detect via the charge_energy_kwh counter.
  // Single-phase AC (~3.5 kW) lands at ~−8…−9 A after the OBC at 350–400 V —
  // structurally BELOW _kHalChargeCurrentA, so the current detector above
  // never fires on slow AC (field complaint, 15.07). The counter
  // (BYDAutoChargingDevice|0x2C100818, recon p084) only rises while charging →
  // detection is strictly by DERIVATIVE (an increase observed within the
  // window), never by level; per-session energy is a delta from the value
  // latched at the session anchor. The window doubles as both the detect
  // hold (counter LSBs land sparsely on slow AC) and the session-end
  // latency: once the counter stops rising the detect decays after
  // _kHalEnergyRiseWindow and the SOH machine finalizes.
  //
  // ── v0.2.16+215: ЧТО СЧЁТЧИК УМЕЕТ И ЧЕГО НЕ УМЕЕТ ──
  //
  // Экспорт 05.09, AC-сессия 18:08–20:39. Счётчик шагал ровно 0.002 каждые
  // 4 с, во всех пятнадцати десятиминутках 1.716–1.728 «kWh»/ч без единого
  // отклонения — при том, что V×I по HAL гуляло 2.83–2.98 kW и в среднем
  // дало 2.93, щиток машины показывал 2.9, а ΔSOC 25→35 % за 2.5 ч даёт
  // ≈2.8. Три величины сходятся, счётчик на 41 % ниже и на колебания
  // мощности не отвечает. Что бы он ни считал, это не kWh в батарею в
  // масштабе 1:1. Плюс он СБРОСИЛСЯ в ноль при перетыке (20:39:29,
  // 4.353 → 0.000) — прежняя запись «пожизненный монотонный» неверна;
  // ветка «пошёл назад — переякориться» в _trackChargeEnergy это уже
  // держала, теперь она описана как штатный случай, а не как мусор.
  //
  // Решение владельца (окно №23): счётчик ОСТАЁТСЯ детектором зарядки —
  // растёт он только на зарядке и стабильно, здесь он честен — и УХОДИТ из
  // цепочки мощности: геттер halEnergySlopePowerKw, кольцо _halEnergyPts и
  // константы _kHalSlope* удалены, флаг approx и знак «≈» на экранах сняты.
  // Без V×I экран показывает отсутствие числа, а не заниженное. Прежнее
  // оправдание запасного пути — «потоки V×I умирают через ~90 с» — было
  // нашей константой, а не машиной (+214), и держалось на мёртвой ветке
  // точного напряжения (см. _stickyNames).
  static const Duration _kHalEnergyRiseWindow = Duration(seconds: 180);
  static const double _kHalEnergyRiseEpsKwh = 0.001; // counter LSB noise floor
  // v0.1.46+145 (K2): self-calibrated series cell count for the cells→pack-V
  // fallback. NOT a per-model const (BZ5 and BZ3 both have 136 cells, but a
  // hard-coded count on another car would sail through any sanity
  // window): while pack_voltage AND the cell extremes are fresh
  // together (driving; first ~90 s of a charge), latch
  // round(pack_voltage / cell_avg). The fallback is armed only after a
  // successful latch in THIS run — never calibrated → null → the card keeps
  // its honest dash, exactly today's behaviour.
  int? _halSeriesCellsEst;
  // v0.1.49+148 (K6): latch stabilizers. Candidates are collected only at
  // standstill and the MODE of a short window latches — see
  // _maybeLatchSeriesCells for the field rationale (19.07 log: 26
  // re-latches flapping 135/136/137 in a 7-minute drive).
  final List<int> _seriesCellCandidates = <int>[];
  DateTime? _seriesLatchLogAt;
  static const int _kSeriesLatchWindow = 9;
  static const Duration _kSeriesLatchLogEvery = Duration(seconds: 60);
  double? _halChargeEnergyLast;        // last counter value seen
  DateTime? _halChargeEnergyLastAt;    // when that value was seen
  DateTime? _halChargeEnergyRiseAt;    // last observed INCREASE
  double _halChargeEnergyRiseRateKw = 0; // dE/dt across the last increase
  DateTime? _halChargeEnergyRiseLogAt; // 60-s diag-line throttle
  double? _halSohStartChargeEnergy;    // counter latched at the session anchor
  // v0.1.44+143 Part B.3: last seen charging_gun_connect_state value — only for the
  // change line in app_log (v0.2.36+235: the value itself now reaches
  // _latest through the common path). See the branch in _onEvent.
  double? _gunConnectLastVal;

  /// v0.2.31+230: климат и подогревы на стоянке ([ParkedClimateMeter]).
  /// Время — монотонное, по Stopwatch.
  final ParkedClimateMeter parkedClimate = ParkedClimateMeter();
  final Stopwatch _parkedClimateClock = Stopwatch()..start();

  /// Один отсчёт в [parkedClimate]: P — gear_enum 1, климат — последнее
  /// событие `ac_power_state` (до первого события — неизвестно, карточки
  /// нет), мощность — [halPowerKw]. Зовётся из [_onEvent] на каждом
  /// принятом сигнале и из [_logAcChange] на смене состояния климата.
  /// v0.2.38+237: бортовая сеть 12 В — по току `dcdc_load_current_a`
  /// ([halBoard12Kw]); пока тока нет, счётчик вычитает прежнюю базу.
  void _feedParkedClimate({bool streamStopped = false}) {
    final ac = _acLastVal['ac_power_state'];
    final done = parkedClimate.feed(
      t: _parkedClimateClock.elapsed,
      parked: !streamStopped && halGear == 1,
      acOn: ac == null ? null : ac == 1,
      packKw: halPowerKw,
      boardKw: halBoard12Kw,
    );
    if (done != null) {
      debugPrint('ParkedClimate: ${done.dur.inSeconds} s, '
          'mean ${done.meanKw.toStringAsFixed(2)} kW, '
          '${done.kwh.toStringAsFixed(3)} kWh, '
          'board12 ${done.boardKwh?.toStringAsFixed(3) ?? '-'} kWh '
          '(base ${ParkedClimateMeter.baseKw} kW when no 12 V current)');
    }
  }

  /// v0.2.38+237: мощность бортовой сети 12 В на стороне батареи, кВт —
  /// по току нагрузки DC-DC; null — тока нет или последний кадр старше
  /// удержания [Board12Hold] (+239), firehose недостоверен. Правило
  /// пересчёта — [EnergySplitModel.board12Kw].
  double? get halBoard12Kw {
    final a = _latest['dcdc_load_current_a']?.value;
    if (a == null ||
        !_board12Hold.fresh(_board12Clock.elapsedMilliseconds)) {
      return null;
    }
    return EnergySplitModel.board12Kw(a);
  }

  /// v0.2.40+239: удержание тока 12 В на стоянке — то же правило, что у
  /// сумм поездки; время — монотонные часы процесса.
  final Board12Hold _board12Hold = Board12Hold();
  final Stopwatch _board12Clock = Stopwatch()..start();

  /// v0.2.20+219: last logged value per `ac_*` name — see [_logAcChange].
  final Map<String, double> _acLastVal = {};

  bool _halTripActive = false;
  DateTime? _halTripStartedAt;
  double? _halTripStartSoc;     // latched start SOC (whole %, smoothed via EMA)
  /// v0.2.41+240: остаток пака на старте поездки; не null — «потрачено»
  /// этой поездки считается по остатку 0x2EE целиком ([halTripEnergyUsedKwh]).
  double? _halTripStartRemKwh;
  /// v0.2.41+240: поездка переведена на SOC до конца (подхват хвоста с
  /// прошлым стартом либо firehose стал недостоверным) — остаток в ней
  /// больше не защёлкивается.
  bool _halTripRemOff = false;
  /// v0.2.30+229: старт защёлкнут по точному SOC. false — по целому с
  /// приборки (точного ещё не было); тогда первый точный в пределах
  /// [_kStartSocUpgradeWindow] от начала поездки его заменит.
  bool _halTripStartSocPrecise = false;
  static const Duration _kStartSocUpgradeWindow = Duration(minutes: 2);
  double? _halTripStartTripA;   // latched start odo-trip (km) from trip_a
  // v0.1.29+103: survive a user-reset of the native trip_a counter mid-trip.
  // trip_a is the dashboard "Trip A" the driver can zero from the car's own
  // UI. The HAL trip distance is Δtrip_a from a latched start, so a reset
  // makes the live trip_a drop below the latched start and (pre-+103) the
  // distance getter returned null forever — the dashboard showed 0.0 km while
  // duration/energy kept counting (observed 2026-06-29). We now detect the
  // drop, bank the distance covered up to the reset into an accumulator, and
  // re-latch the start to the new (low) trip_a so counting continues from the
  // new zero without losing the kilometres already driven.
  double _halTripDistAccumKm = 0;   // banked km from before any trip_a reset
  double? _halTripLastTripA;        // last seen trip_a (to bank on reset)
  double? _halPeakSpeedKmh;
  double _halSpeedSum = 0;      // moving-sample speed sum (for avg)
  int _halSpeedSamples = 0;     // moving-sample count
  // v0.1.29+91: DB-backed HAL trip. _halTripDbId holds the Trips row id
  // opened on start (db.startTrip), written on close (db.endTrip) — the
  // SAME contract the OBD2 tracker uses, so halOnly drives populate history
  // and feed the cumulative-energy total. connection.dart is NOT touched:
  // this write path lives entirely here (honesty AA2: connection.dart stays
  // HAL-free). The write is best-effort/async; a DB failure never disturbs
  // the live tracker or the stream. Null when no DB or no live HAL trip.
  int? _halTripDbId;
  double? _halTripStartOdo;     // latched start odometer (km) for the row
  // Lightweight min/max accumulators so the persisted row is as complete as
  // the OBD2 one (these mirror ConnectionService's _tripMin*/_tripMax*).
  // Updated on each frame in _accumulateHalTripStats; reset on start/close.
  double? _halTripMinTempC;
  double? _halTripMaxTempC;
  double? _halTripMaxCellSpreadMv;
  double? _halTripMinSoc;
  double? _halTripMaxSoc;
  double? _halTripPeakPowerKw;  // most-positive power (discharge)
  double? _halTripPeakRegenKw;  // most-negative power (regen), stored signed
  // v0.1.29+98: idle/regen accumulators so the persisted HAL row reaches
  // full parity with the OBD2 one (history showed HAL trips missing the
  // moving/idle split, regen energy and sample count). Both are summed in
  // the 1 s tick: _halIdleSeconds counts ticks with speed ≤ _halMovingKmh
  // (Ready-but-stationary, the same notion as the OBD2 tracker's
  // _tripIdleMs), and _halRegenEnergyKwh integrates regen power (halPowerKw
  // < 0) over time (kW × 1 s ÷ 3600 = kWh), mirroring OBD2's
  // _tripRegenEnergyKwh. sampleCount is read async on close from
  // db.countHalSamplesForTrip (the hal_samples row count for the trip),
  // since OBD2 stores per-sample rows but HAL's per-sample stream lives in
  // the hal_samples table.
  int _halIdleSeconds = 0;
  double _halRegenEnergyKwh = 0;
  // EMA-smoothed energy so a whole-% SOC step (~0.65 kWh on this pack)
  // doesn't make the energy cell jump. v0.1.29+85 uses whole SOC only;
  // the fractional BigData SOC (0x044C) is a later step once recon p090
  // adds it to the frame_trace whitelist (~1 Hz). The EMA hides the steps
  // in the meantime.
  double? _halEnergyEma;
  static const double _halEnergyEmaAlpha = 0.15;
  // Park-segmentation debounce/clock, same shape as the OBD2 tracker.
  DateTime? _halParkConfirmStart;
  DateTime? _halParkedSince;
  // v0.1.29+101: charge-onset debounce clock — first sample of the current
  // (stationary + charging-current) streak. Reset whenever the car moves or
  // the current goes non-charging.
  DateTime? _halChargeConfirmStart;
  // v0.1.29+104: speed-based start debounce clock — first sample of the
  // current (moving + gear-still-unknown) streak. Reset when speed drops to
  // ≤ _halMovingKmh or once a gear frame arrives (then the gear path owns
  // the start). See _kHalSpeedStartConfirm and the start block in
  // _updateHalTrip.
  DateTime? _halSpeedStartConfirmStart;

  /// v0.1.89+188 — опорный одометр запасного пути. Держит последнее
  /// НИЗШЕЕ виденное значение, пока поездки нет: рост относительно него и
  /// есть движение. Сбрасывается на старте поездки, иначе следующий
  /// старт сравнивался бы с одометром позапрошлой стоянки.
  double? _halStartOdoWatch;
  // v0.1.29+101: rolling snapshot of the LAST moment the car was moving,
  // captured each tick while speed > _halMovingKmh. When a charge-onset
  // close fires, the trip is finalized AS OF this snapshot (variant A:
  // back-date to the stop) so the charge never contaminates end_soc /
  // distance / energy. Null until the first moving sample.
  _HalStopSnapshot? _halLastMovingSnapshot;
  // v0.2.34+233: событийный счёт энергии открытой HAL-поездки. Живёт от
  // _startHalTrip до _closeHalTrip; кормится в _onEvent каждым событием
  // сигналов счёта со временем HAL. Суммы — в trips.extra раз в
  // [_kEventEnergyPersist] и при закрытии. Записи идут одной очередью
  // (_eventEnergyWrites): поздняя минутная запись не может лечь поверх
  // итоговой.
  EventEnergyAccumulator? _eventEnergy;
  final Stopwatch _eventEnergyPersistClock = Stopwatch();
  static const Duration _kEventEnergyPersist = Duration(minutes: 1);
  Future<void> _eventEnergyWrites = Future<void>.value();
  // v0.2.35+234: сверка контрольных полей firehose с HAL (заново на каждую
  // поездку) и её состояние в суммах поездки.
  final FirehoseCheck _firehoseCheck = FirehoseCheck();
  String get firehoseState => _firehoseCheck.state;
  // v0.1.29+106: watchdog flush clock. While a HAL trip is active, the trip's
  // aggregate snapshot + a last-alive timestamp are written to the row every
  // _kHalAliveFlush (on the speed ticks — no separate Timer). If the process is
  // killed (head unit sleeps) the row keeps a recent snapshot, so orphan
  // recovery can close it with full aggregates + a real end time instead of the
  // old "ACTIVE for 2 h, all dashes" outcome. Crucially the watchdog never
  // writes endedAt (that would let cloud-sync push a still-active trip early —
  // the +19 bug), only lastAliveTs + the aggregates. Null until the first flush.
  DateTime? _halLastAliveFlush;
  // ── v0.1.29+105: HAL coulomb-counted SOH charge-state machine ──────────
  //
  // INDEPENDENT of the trip machine above (Вариант A). The UDS SOH integral
  // in connection.dart only runs while the OBD2 isCharging gate is true, and
  // that gate reads 0x0B00 over UDS — DEAD in halOnly with no dongle. So this
  // is the HAL-side equivalent: it detects a charge from HAL data alone
  // (stationary + charging current, the same discriminator the +101 trip
  // close uses) and integrates ∫|pack_current|·dt across the session. It does
  // NOT depend on a trip being active — a real charge happens AFTER the car
  // has parked and the trip has already closed, so this must run on its own.
  //
  // Driven from _updateHalCharge(), called from _onEvent alongside (NOT
  // inside) _updateHalTrip, so it ticks regardless of trip state. On the
  // charge→idle edge, if ΔSOC ≥ _kHalSohMinDeltaSocPct AND coverage ≥
  // _kHalSohMinCoverage, full_Ah = accumAh / ΔSOC_frac and SOH% = full_Ah /
  // _halSohPackCapacityAh × 100 is written to soh_estimates id=2 (source
  // 'hal'). connection.dart is NOT touched — AA2 stays intact.
  bool _halSohCharging = false;          // confirmed charging right now
  // v0.1.29+105: anchor set (start SOC latched + integral running) on the
  // FIRST charge-level frame, BEFORE the debounce confirms. This separates
  // "session anchored / integrating" from "debounce satisfied" so the charge
  // delivered during the 20 s debounce is counted in BOTH the Ah integral and
  // the ΔSOC (latching the start SOC only after the debounce would exclude
  // ~0.7% SOC of DC charge from ΔSOC and understate SOH).
  bool _halSohSessionAnchored = false;
  // v0.2.17+216: момент, с которого заякоренная сессия НЕ видит зарядки.
  // null — зарядка идёт. Сессия закрывается только если пауза пережила
  // _kHalChargeReplugGrace. Повод — перетык 05.09 20:39:29 (пистолет
  // 1 → 2 за 20 с, счётчик 4.353 → 0). ЧЕСТНО: тот конкретный перетык
  // пережил бы и старый код — детектор по счётчику сам держит 180 с после
  // последнего роста, и до кадра «не заряжаемся» дело не дошло. Окно здесь
  // защищает паузы длиннее: зарядник, который замолчал на 3–6 минут
  // (расписание, просадка сети), больше не обнуляет «старт N %» и прирост
  // после часов зарядки. Суммарно сессия переживает ≈6 минут тишины:
  // 180 с детектора плюс 3 минуты окна.
  DateTime? _halChargePausedAt;
  static const Duration _kHalChargeReplugGrace = Duration(minutes: 3);
  // ── v0.2.13+212: честная подпись сумм сессии, HAL-половина ──
  //
  // Та же беда, что в connection.dart: якорь ниже встаёт на ПЕРВОМ кадре
  // зарядного уровня. Если поток поднялся, когда машина уже заряжается,
  // якорь совпадает не с втычкой, а с началом наблюдения. Решение
  // владельца (окно №22, 2.4): живую сессию не восстанавливаем, а суммы
  // подписываем «с запуска приложения». Флаг помнит кадр «не заряжаемся»,
  // снимок на якоре отдаётся экрану.
  bool _halSawIdleBeforeCharge = false;
  bool _halChargeSessionFromStart = false;
  DateTime? _halSohChargeConfirmStart;   // debounce clock for charge onset
  DateTime? _halSohStartedAt;            // session start (debounce satisfied)
  // v0.2.11+210: сессионная история для графиков экрана зарядки.
  final List<HalChargePoint> _halChargeHist = [];
  DateTime? _halChargeHistLastAt;
  double? _halSohStartSoc;               // SOC latched at session start
  double _halSohChargeAhAccum = 0.0;     // ∫|I|·dt this session, Ah
  DateTime? _halSohLastIntegrationAt;    // previous integration tick
  double _halSohCoverageLiveSec = 0.0;   // seconds with a live pack_current
  double _halSohCoverageTotalSec = 0.0;  // total seconds integrated
  // v0.1.29+116: last time the confirmed session was snapshotted to prefs
  // (crash-safe recovery). Null until the first snapshot of a session.
  DateTime? _halSohLastPersistAt;
  // Cached latest HAL SOH percent (id=2), hydrated on init, refreshed on each
  // qualifying session close. Null until the first valid HAL charge session.
  double? _halSohAhPctCached;
  // v0.1.43+142 §2: computedAt of the cached id=2 estimate — hydrated
  // alongside the percent in loadHalSohEstimate, refreshed STRICTLY inside
  // the +119 ordered section of _storeHalSohIfValid (after "upsert landed",
  // before the crash-snapshot cleanup). Feeds the "estimate: {age}"
  // subtitle on the SOH cards.
  DateTime? _halSohComputedAtCached;
  // v0.2.3+202: охват заряда у записи id=2, которую отбраковал порог при
  // чтении. Экран берёт отсюда число «последний был N %» для строки о
  // том, чего не хватает. Null означает «отбраковывать было нечего».
  double? _halSohRejectedDeltaSoc;
  // v0.1.43+142 §2: one-shot "SOH just recomputed" marker (Q2 variant A —
  // no new dependencies). Set in the same ordered section; the dashboards
  // consume it via takeSohFreshlyComputedAt() and show a SnackBar once.
  DateTime? _sohFreshlyComputedAt;
  // ~1 s tick that samples HAL speed into peak/avg while a trip is live.
  // Lives with the stream — started on first trip start, cancelled in
  // _stopStream() so a stopped stream never keeps accumulating.
  Timer? _halTripTick;

  // v0.1.29+91: cached lifetime cumulative drive energy (kWh) = SUM over all
  // Trips rows. Read synchronously by the dashboard cell at paint; refreshed
  // async from the DB on init and whenever a HAL trip closes. Null until the
  // first refresh completes (cell shows "—"). This is "energy spent driving"
  // (sum of per-trip ΔSOC consumption), not a net battery balance.
  double? _totalDriveEnergyKwh;
  double? get totalDriveEnergyKwh => _totalDriveEnergyKwh;

  /// v0.2.52+251: P, машина стоит и не заряжается — базу можно сжимать.
  bool get halParkedQuiet =>
      _running &&
      halGear == 1 &&
      (halValue('speed') ?? 0) == 0 &&
      !halChargingActive;

  /// v0.2.53+252: на голове вводить текст можно только на стоянке. Телефон —
  /// всегда. Передача и скорость приходят событиями: P бывает старым
  /// (тогда выдаёт скорость), а последняя скорость перед P — 1–7 км/ч
  /// вместо нуля (поле 13.11), поэтому в P порог 10. Передачи ещё нет —
  /// решает скорость.
  bool get halInputAllowed {
    if (!canUseHal) return true;
    final v = halValue('speed') ?? 0;
    return halGear == null ? v < 1 : halGear?.toInt() == 1 && v < 10;
  }

  /// Refresh the cached cumulative drive energy from the DB (best-effort).
  /// Cheap single-row SUM; notifies listeners on change so the cell repaints.
  Future<void> refreshTotalDriveEnergy() async {
    final db = _diagDb;
    if (db == null) return;
    try {
      final v = await db.totalDriveEnergyKwh();
      if (v != _totalDriveEnergyKwh) {
        _totalDriveEnergyKwh = v;
        notifyListeners();
      }
    } catch (_) {
      // best-effort — cell stays on its last value / "—"
    }
  }

  /// v0.1.29+92: sweep HAL trips left open by a previous run and resolve each
  /// one. Runs once at init() on the head unit, BEFORE this session opens any
  /// new trip, so `_halTripDbId` is still null and every open row is a true
  /// orphan (never the live drive). Two outcomes per row, matching the agreed
  /// policy:
  ///
  ///   • empty pup (no distance AND no HAL samples) → DELETE. A power-off that
  ///     happened seconds after pulling away leaves a row with nothing in it;
  ///     keeping it would show "Nh — — —" in history and add nothing to the
  ///     cumulative-energy SUM. Drop it.
  ///   • real drive (has samples) → CLOSE at its last HAL-sample timestamp
  ///     (variant A: the real end-of-drive instant), leaving aggregates as
  ///     they are. We do NOT fabricate distance/energy from raw hal_samples
  ///     here — those rows are diagnostic signal/CAN dumps, not the OBD2
  ///     sample series forceCloseTrip recovers from, and inventing aggregates
  ///     would violate the honesty rule. The row simply stops being ACTIVE
  ///     and shows what it legitimately captured (often just duration).
  ///
  /// Idempotent: a second run finds nothing open. Best-effort throughout —
  /// any failure is logged and swallowed so startup never blocks on the DB.
  Future<void> _recoverOrphanHalTrips() async {
    final db = _diagDb;
    if (db == null) return;
    try {
      final open = await db.getOpenTrips();
      for (final t in open) {
        // Never touch the live drive (null this early, but guard anyway).
        if (_halTripDbId != null && t.id == _halTripDbId) continue;
        final samples = await db.countHalSamplesForTrip(t.id);
        final isEmptyPup = t.distanceKm == null && samples == 0;
        if (isEmptyPup) {
          await db.deleteTrip(t.id);
          debugPrint('HAL recovery: deleted empty orphan Trip #${t.id} '
              '(started ${t.startedAt})');
          continue;
        }
        // v0.1.29+106: two cases now.
        //
        //   (a) lastAliveTs present → the watchdog flushed before the kill, so
        //       the row ALREADY holds correct aggregates (distance, energy,
        //       min/max, …). We only need to stamp endedAt = lastAliveTs +
        //       notes. closeHalOrphanAt touches just those two columns and
        //       leaves aggregates alone — so this gives a full record with no
        //       recompute. This is the main path (a normal drive / DC flushes
        //       within _kHalAliveFlush).
        //
        //   (b) lastAliveTs null → an old pre-+106 row, or a kill before the
        //       first flush. Aggregates weren't snapshotted, so fall back to
        //       the last hal-sample time for endedAt and try a COARSE energy
        //       reconstruction from soc_precise (ΔSOC × pack capacity). We do
        //       NOT reconstruct distance — the throttled hal_samples can't give
        //       an honest figure — so it stays whatever the row had (likely
        //       null). energyUsedKwh is only written when the reconstruction
        //       yields a value AND the row doesn't already have one.
        if (t.lastAliveTs != null) {
          await db.closeHalOrphanAt(t.id, t.lastAliveTs!,
              note: 'auto-closed: orphaned');
          // v0.1.29+111: freeze the derived row bits too (see helper).
          await _backfillOrphanDerived(db, t.id, samples);
          debugPrint('HAL recovery: closed orphan Trip #${t.id} via watchdog '
              'snapshot (started ${t.startedAt}) → endedAt=${t.lastAliveTs}');
          continue;
        }
        final endTs = await db.lastHalSampleTimeForTrip(t.id) ??
            t.startedAt.add(const Duration(seconds: 1));
        double? energyKwh;
        if (t.energyUsedKwh == null) {
          energyKwh = await db.reconstructHalEnergyFromSamples(t.id);
        }
        await db.closeHalOrphanAt(t.id, endTs,
            note: 'auto-closed: orphaned', energyUsedKwh: energyKwh);
        // v0.1.29+111: freeze the derived row bits too (see helper).
        await _backfillOrphanDerived(db, t.id, samples);
        debugPrint('HAL recovery: closed orphan Trip #${t.id} '
            '(started ${t.startedAt}) → endedAt=$endTs'
            '${energyKwh != null ? ', energy≈$energyKwh kWh (reconstructed)' : ''}');
      }
    } catch (e) {
      debugPrint('HAL orphan recovery failed (non-fatal): $e');
    }
  }

  /// v0.1.29+111: derived-row backfill for a recovered orphan. The LIVE
  /// finalize freezes the speed histogram (+93) and the hal sample count
  /// (+98) onto the row, but the orphan path never did. Ignition-off ends
  /// most real drives (the head unit kills the app before the park timer
  /// fires), and hal_samples are NOT cloud-restored — so after the next
  /// reinstall wipe those trips lost their speed distribution for good
  /// (the "sometimes no distribution" bug). Compute both from hal_samples
  /// while the rows still exist. Best-effort: a null histogram (no speed
  /// rows) leaves `extra` untouched; count is written only when > 0 so an
  /// OBD2-counted row is never clobbered with a zero.
  Future<void> _backfillOrphanDerived(
      AppDatabase db, int tripId, int samples) async {
    if (samples == 0) return;
    final extraJson = await db.computeHalSpeedHistogramJson(tripId);
    await db.updateTripExtra(tripId, extraJson);
    await _addTripBattery(db, tripId);
    await db.updateTripSampleCount(tripId, samples);
  }

  /// Last good value held across short dropouts / bad frames, or null if
  /// never received or the hold expired. Used by both the temp getters
  /// and (in halOnly mode) the overlapping-core getters.
  double? _heldValue(String name, Duration hold) {
    final s = _lastGood[name];
    if (s == null) return null;
    if (!_running) return null;
    // ── СОБСТВЕННОЕ ЗНАЧЕНИЕ И РАЗРЕШЕНИЕ ЕГО ПОКАЗАТЬ ОБЯЗАНЫ ЖИТЬ
    //    ОДИНАКОВО ДОЛГО. v0.2.3+202 ──
    //
    // _useHal для событийного имени отвечает «да» без срока годности:
    // кадр приходит только на изменение, значит последнее значение
    // верно весь прогон. Здесь такой проверки не было, и получалась
    // пара «показывать разрешено, а числа нет» — экран рисовал прочерк
    // при живом разрешении. Сегодня это чинит ячейку изоляции, но чинит
    // по устройству, а не по имени: следующее событийное имя в эту яму
    // уже не попадёт.
    //
    // На нынешние три имени (soc_display, soc_battery, gear_enum) не
    // влияет — ни одно из них не читается через _heldValue, они идут
    // через halValue и _lastGood напрямую. Проверено на дереве +201.
    if (_eventDriven.contains(name)) return s.value;
    if (DateTime.now().difference(s.at) > hold) return null;
    return s.value;
  }

  /// Back-compat shim for the +73 temp getters.
  double? _tempValue(String name) => _heldValue(name, _tempHold);

  /// v0.1.29+96: STICKY gear for the trip state machine.
  ///
  /// gear_enum is purely event-driven on this car — the platform pushes a
  /// frame only when the driver actually moves the selector. On a normal
  /// drive that means one frame leaving Park, then nothing for the whole
  /// trip (export 2026-06-27 showed gaps of 348 s / 1014 s / 1497 s between
  /// gear frames). The display getters gate on _coreHold (90 s), which is
  /// correct for a speedo cell but WRONG for the trip machine: after 90 s the
  /// held gear expired to null, so _updateHalTrip saw neither "in Park" nor
  /// "moving", the park-close timer kept resetting, and the trip panel
  /// flickered / vanished (the bug Alex saw — trip screen disappearing).
  ///
  /// The fix: the selector position is genuinely sticky. Once HAL reports
  /// Drive, the car IS in Drive until a NEW frame says otherwise — there is
  /// no "staleness" to a gear lever. So the trip machine reads the last good
  /// gear with no time window (only the _running guard, so a stopped stream
  /// still resets it). Park is always an explicit frame, never an expiry.
  double? get _stickyGear {
    if (!_running) return null;
    return _lastGood['gear_enum']?.value;
  }

  /// Latest raw value for a consumed name, or null if never received.
  double? halValue(String name) => _latest[name]?.value;

  /// Freshness per the name's class (see the field-rate table above).
  bool halFresh(String name) {
    final s = _latest[name];
    if (s == null) return false;
    if (_eventDriven.contains(name)) return _running;
    final w = _continuousWindow[name];
    if (w == null) return false;
    return DateTime.now().difference(s.at) <= w;
  }

  /// v0.1.29+74: the displayed HAL value is stale — i.e. we are showing a
  /// held value that is older than its freshness window. The widget stays
  /// populated (held), but the UI should dim it to signal "ageing". Only
  /// meaningful while a HAL value is actually on display.
  bool isStale(String name) {
    if (_mode == HalSourceMode.obd2Only) return false;
    if (_lastGood[name] == null) return false;
    return !halFresh(name);
  }

  /// Source policy gate: does the UI show HAL for this name?
  /// v0.1.29+74 (discrete sources, Approach 1):
  ///   - obd2Only : never (false).
  ///   - halOnly  : yes whenever we have a held value within _coreHold —
  ///                even if momentarily stale (UI dims via [isStale]).
  ///                This is what keeps HAL feeling like a complete
  ///                interface with no gaps.
  ///   - auto     : UNCHANGED legacy behaviour — HAL only while genuinely
  ///                fresh, else per-name OBD2 fallback. Kept as a safety
  ///                net; the UI no longer offers Auto, but persisted
  ///                'auto' prefs still resolve here harmlessly.
  bool _useHal(String name) {
    switch (_mode) {
      case HalSourceMode.obd2Only:
        return false;
      case HalSourceMode.halOnly:
        // v0.1.29+111: event-driven names (gear, the SOC pair) have no
        // staleness — a frame arrives only on CHANGE, so the last good
        // value is valid for the whole running stream (mirrors
        // _stickyGear and the +82 brake_pedal precedent). The 90 s hold
        // below stays for the continuous names only.
        if (_eventDriven.contains(name)) {
          return _running && _lastGood[name] != null;
        }
        return _heldValue(name, _coreHold) != null;
      case HalSourceMode.auto:
        return halFresh(name);
    }
  }

  // ── speed (kept from the +64 pilot — same names, same semantics) ──

  /// Raw HAL speed in km/h, or null if never received.
  double? get halSpeedKmh => halValue('speed');

  /// True if a HAL speed value arrived within the freshness window.
  bool get halSpeedFresh => halFresh('speed');

  /// Whether the resolver should use HAL speed for display right now:
  /// mode permits it AND a fresh value exists.
  bool get useHalForSpeed => _useHal('speed');

  // ── pack voltage (direct measurement; OBD2 shows sum-of-cells) ──

  double? get halPackVoltage => halValue('pack_voltage');
  bool get useHalForPackV => _useHal('pack_voltage');

  // ── gear (HAL gear_enum confirmed same encoding as OBD2 791/0009:
  //    1=P 2=R 4=D live-verified 2026-06-11; both feed the same
  //    _gearStr mapping so the swap is invisible) ──

  double? get halGear => halValue('gear_enum');

  /// v0.2.8+207: кабель зарядки воткнут? null — событие ещё не приходило
  /// (например, рестарт посреди сессии); тогда решает токовая машина
  /// [halChargingActive] или OBD-путь ConnectionService.isCharging.
  /// v0.2.11+210: точка истории раз в >=60 с, пока сессия заякорена.
  /// Потолок 720 точек (12 часов) — ночная AC-сессия 18.08 шла 15 часов,
  /// старые точки уступают место новым.
  void _maybeSampleChargeHistory(DateTime now) {
    if (!_halSohSessionAnchored) return;
    final last = _halChargeHistLastAt;
    if (last != null && now.difference(last).inSeconds < 60) return;
    _halChargeHistLastAt = now;
    final vLo = halValue('cell_v_lowest');
    final vHi = halValue('cell_v_highest');
    _halChargeHist.add((
      t: now,
      kw: halChargePowerKw,
      cellMinMv: vLo == null ? null : (vLo * 1000).round(),
      cellMaxMv: vHi == null ? null : (vHi * 1000).round(),
      tempC: halValue('battery_temp_bigdata') ?? halValue('probe_highest_temp'),
      socPct: halSocForTrip,
    ));
    if (_halChargeHist.length > 720) _halChargeHist.removeAt(0);
  }

  /// История точек текущей сессии для графиков (пусто вне сессии).
  List<HalChargePoint> get halChargingHistory =>
      List.unmodifiable(_halChargeHist);

  /// Якорное время сессии — «Сессия N мин» на экране без донгла.
  DateTime? get halChargeSessionStartedAt =>
      _halSohSessionAnchored ? _halSohStartedAt : null;

  /// v0.2.13+212: совпал ли HAL-якорь сессии с настоящей втычкой. false —
  /// суммы идут с момента, когда поток начал смотреть, и подпись на экране
  /// говорит это прямо.
  bool get halChargeSessionFromStart => _halChargeSessionFromStart;

  /// v0.2.11+210: ETA до 100 % по средней скорости роста SOC за сессию.
  /// Осторожные ворота: >=2 мин наблюдения и >=0.5 % набранного SOC,
  /// иначе оценка — шум. Дополняет OBD-ETA, никогда не заменяет.
  bool? get halChargerConnected {
    // v0.2.11+210: пистолет — ПЕРВИЧНЫЙ источник. Поле 18.08: AC-сессия
    // дала события пистолета (2 при втыкании, 1 при выдёргивании) и НИ
    // ОДНОГО события флага 0x0A50000D — флаг оказался DC-только. Пистолет
    // универсален (enum 1/2/3 = отключён/AC/DC), флаг остаётся вторым.
    // v0.2.36+235: «DC-только» — ошибка вывода: флаг не проходил фильтр
    // `_range` и до приложения не доходил вовсе (как и пистолет). Друг 3
    // 13.11 видит его в HAL и на AC. Оба теперь в `_range`.
    // v0.2.37+236: когда этап известен (DEVICE_STATE), сессию определяет
    // он: она есть на всех этапах, кроме «пистолета нет». Пистолет и флаг
    // ниже — запасной путь, пока DEVICE_STATE не приходил.
    final stage = halChargeStage;
    if (stage != null) return stage != ChargeStage.none;
    final gun = halValue('charging_gun_connect_state');
    if (gun != null) return gun >= 1.5;
    final v = halValue('charger_connect_state');
    return v == null ? null : v >= 0.5;
  }

  /// v0.2.9+208: тип подключённого пистолета по enum 0x2EB00832
  /// (1=отключён, 2=AC, 3=DC — подтверждено полем 14–16.08).
  /// null — событие ещё не приходило либо пистолет отключён.
  /// v0.2.37+236: пистолет — firehose (текущее значение) либо событие
  /// HAL; нет пистолета — тип зарядки firehose 9/11. Правило в
  /// [chargeTypeOf].
  String? get halChargerTypeLabel => chargeTypeOf(
        gun: _chargeInputs.gun,
        fhType: _fhFresh('fh_charging_type'),
      );

  bool get useHalForGear => _useHal('gear_enum');

  // ── SOC. v0.1.29+90: PREFER the fractional soc_precise (BigData 0x044C,
  //    u16LE[10]×0.1, ~30 s cadence) so the displayed % carries the tenth
  //    (53.2, not 53) — Alex's standing rule: fractional SOC everywhere.
  //    Falls back to the integer cluster value (soc_display, live-verified
  //    = cluster) then soc_battery only when soc_precise hasn't arrived yet.
  //    soc_precise is held ~75 s so it spans its own gaps. (Trip energy uses
  //    halSocForTrip, which has the same precise-first preference.)
  double? get halSocPct {
    final p = _heldValue('soc_precise', _socPreciseHold);
    if (p != null) return p;
    if (_useHal('soc_display')) return halValue('soc_display');
    return halValue('soc_battery');
  }
  bool get useHalForSoc =>
      _heldValue('soc_precise', _socPreciseHold) != null ||
      _useHal('soc_display') ||
      _useHal('soc_battery');

  /// v0.1.32+131: cluster-matching SOC for SocSource.display. Same
  /// no-window sticky semantics as halSocForTrip (both names are
  /// event-driven — the last frame is valid for the whole running
  /// stream); null on a dead stream or before the first frame, letting
  /// resolveUiSocPct fall back honestly.
  double? get halSocDisplayPct {
    if (!_running) return null;
    final d = halValue('soc_display');
    if (d != null) return d;
    return halValue('soc_battery');
  }

  // ── EV range estimate (v0.1.29+102). The OBD2 path (connection.dart
  //    rangeEstimateKm) needs readNumeric('790','0005') for SOC plus the
  //    OBD2 trip-consumption history, so in halOnly without a dongle it
  //    returns null and the SOC card shows "—". This HAL path is the same
  //    calculation sourced entirely from HAL, so range works dongle-free:
  //      remaining kWh = BMS frame 0x2EE, else halSocPct × capacity / 100
  //      consumption   = last 100 km incl. the live trip (RangeEstimate,
  //                      v0.2.52+251), else the nominal constant while there
  //                      is no history (Bz5Model.avgConsumptionWhKm=144).
  //    AA2: HAL never imports connection.dart, so the nominal is duplicated
  //    here as a const (same as _halPackCapacityKwh above).
  static const double _halNominalConsumptionWhKm = 144.0;

  /// v0.2.41+240 — ОСТАТОК ПАКА ПО BMS (0x2EE `gb_remaining_energy_kwh`),
  /// кВт·ч; null — кадра нет дольше окна свежести (90 с) или firehose
  /// недостоверен (тогда поле до `_latest` не доходит). Первый источник
  /// для запаса хода и «потрачено» поездки; SOC × 65.28 — запасной
  /// (телефон, BZ без кадра, недостоверный firehose). Остаток не равен
  /// SOC × ёмкость: экспорты 19–25.11 — около 0.69 кВт·ч на 1 % между 49
  /// и 99 %, 65.2 кВт·ч при 98.9 %.
  double? get halRemainingKwh => _fhFresh('gb_remaining_energy_kwh');

  /// v0.2.52+251: остаток для показа рядом с запасом хода. expected — в
  /// этом запуске кадр 0x2EE уже приходил или его ещё ждём: вместо
  /// пропавшего значения прочерк. Из процентов остаток не считается:
  /// экспорт 22.12 — 0.65 кВт·ч на 1 % выше 80 % и 0.48 ниже 20 %.
  ({double? kwh, bool expected}) get halRemainingShown {
    final kwh = halRemainingKwh;
    return (
      kwh: kwh,
      expected: kwh != null ||
          (_running && halValue('gb_remaining_energy_kwh') != null) ||
          (useHalForRange && _rangeRemainingKwh == null),
    );
  }

  /// v0.2.42+241 — ЗАПАС ХОДА ЖДЁТ ПЕРВЫЙ КАДР ОСТАТКА. Кадр 0x2EE
  /// приходит раз в 30 с (экспорты BZ5 26.11 и BZ3 25.11). Пока его нет,
  /// запас считался по SOC × 65.28 и с первым кадром прыгал: поездка #526,
  /// SOC 64.6 % — 42.2 против 40.7 кВт·ч, около 8 км. Теперь при живом
  /// потоке без свежего остатка — null (на экране прочерк) не дольше
  /// [_kRemainingWaitMs] от первого запроса; дальше, как и при
  /// недостоверном firehose, — SOC × ёмкость. Ожидание начинается заново
  /// после свежего кадра и при старте потока. Телефон сюда не попадает:
  /// у него нет потока HAL, запас считает OBD-путь.
  static const int _kRemainingWaitMs = 75000;
  final Stopwatch _remWaitClock = Stopwatch()..start();
  int? _remWaitFromMs;

  double? get _rangeRemainingKwh {
    final r = halRemainingKwh;
    if (r != null) {
      _remWaitFromMs = null;
      return r;
    }
    final soc = halSocPct;
    if (soc == null) return null;
    if (_running && _firehoseCheck.state != FirehoseCheck.mismatch) {
      final now = _remWaitClock.elapsedMilliseconds;
      final from = _remWaitFromMs ??= now;
      if (now - from < _kRemainingWaitMs) return null;
    }
    return _halPackCapacityKwh * soc / 100.0;
  }

  /// v0.2.52+251: закрытые поездки для расхода ([RangeEstimate]).
  List<DriveSpend> _recentDrives = const [];
  StreamSubscription<List<DriveSpend>>? _recentDrivesSub;

  void _watchRecentDrives() {
    _recentDrivesSub ??= _diagDb?.watchRecentDrives().listen((d) {
      _recentDrives = d;
      notifyListeners();
    }, onError: (Object e) => debugPrint('HAL: drives for range failed — $e'));
  }

  double? get halRangeKm {
    // v0.2.41+240: остаток BMS первым, SOC × ёмкость — запасной.
    // v0.2.42+241: решение о запасном пути — в [_rangeRemainingKwh].
    final remainingKwh = _rangeRemainingKwh;
    if (remainingKwh == null) return null;

    // v0.2.52+251: расход за последние 100 км, текущая поездка входит по
    // мере пути. Истории меньше 20 км — постоянная.
    final cons = RangeEstimate.consumption(_recentDrives,
        km: halTripDistanceKm, kwh: halTripEnergyUsedKwh);
    if (cons != null) return remainingKwh / cons * 100.0;

    // Fallback: nominal constant (Wh/km → km).
    return remainingKwh * 1000 / _halNominalConsumptionWhKm;
  }

  /// True when the HAL range estimate can be shown (SOC available via HAL).
  /// The display substitutes hal.halRangeKm for svc.rangeEstimateKm under
  /// this flag, invisibly, like speed/SOC/odometer.
  /// v0.2.42+241: при этом флаге halRangeKm == null значит одно — ждём
  /// первый кадр остатка ([_rangeRemainingKwh]); экран ставит прочерк.
  bool get useHalForRange => halSocPct != null;

  // ── power (derived: HAL pack_current × HAL pack_voltage). Both
  //    sources are discharge-positive (same convention as the OBD2
  //    C33 path — see the vendored decoder-table header note), so the
  //    sign semantics of instantPowerKw carry over unchanged. ──

  double? get halPowerKw {
    if (!_useHal('pack_current')) return null;
    final i = halValue('pack_current');
    if (i == null) return null;
    // v0.2.15+214: напряжение берём ТОЧНОЕ. На той же AC-сессии грубый
    // pack_voltage дал 56 точек с разрывом до 199 с, а pack_voltage_fine —
    // 206 точек с разрывом 38 с. Требовать грубый канал свежим значило
    // держать второе узкое место после тока. Грубый остаётся запасным: тот
    // же физический сигнал, только реже.
    final v = _useHal('pack_voltage_fine')
        ? halValue('pack_voltage_fine')
        : (_useHal('pack_voltage') ? halValue('pack_voltage') : null);
    if (v == null) return null;
    return v * i / 1000.0;
  }

  /// v0.2.24+223: ток пака для показа, А, разряд положительный. Та же
  /// охрана, что у [halPowerKw]: вне окна доверия HAL — null, и тогда
  /// [resolvePackCurrent] берёт донгл.
  double? get halPackCurrentA {
    if (!_useHal('pack_current')) return null;
    return halValue('pack_current');
  }

  /// v0.2.15+214: сколько секунд назад пришёл ток пака. null — не приходил.
  int? get halPackCurrentAgeSec {
    final s = _lastGood['pack_current'];
    if (s == null) return null;
    return DateTime.now().difference(s.at).inSeconds;
  }

  /// v0.2.15+214: правда ли, что ток сейчас УДЕРЖИВАЕТСЯ, а не измеряется.
  ///
  /// Бессрочное удержание событийного тока чинит провал на оценку, но само
  /// по себе опасно: без признака экран показал бы минутной давности число
  /// как сегодняшнее. Здесь ответ на вопрос «оно ещё измеряется?» — экран
  /// подписывает возраст вместо того, чтобы притворяться.
  ///
  /// v0.2.17+216: порог поднят с 20 с до 5 минут. Прежние 20 с выбирались
  /// по медиане 3 с с сессии 28.08; на сессии 05.09 разрывы тока кратны
  /// 30 с, медиана 60 с, и пометка горела бы 85 % времени с числами до
  /// «1146 с назад». Для машины это штатный ритм, значение верно всю
  /// сессию — а водитель читает такую строку как неисправность. Пять минут
  /// молчания это уже 28 % времени и действительно долгий разрыв; ниже
  /// экран молчит. Возраст наружу отдаётся в минутах ([halPackCurrentAgeMin]),
  /// секунды на экране не читаются.
  bool get halPackCurrentHeld {
    final s = _lastGood['pack_current'];
    if (s == null) return false;
    return DateTime.now().difference(s.at) > _kCurrentFreshFor;
  }

  /// Возраст удерживаемого тока в целых минутах для подписи на экране.
  int? get halPackCurrentAgeMin {
    final s = halPackCurrentAgeSec;
    return s == null ? null : s ~/ 60;
  }

  static const Duration _kCurrentFreshFor = Duration(minutes: 5);

  /// Flow direction mirroring ConnectionService.powerFlowDirection
  /// (1 discharge / −1 regen-or-charge / 0 near zero). Same ±3 A
  /// deadband so the UI behaves identically whichever source feeds it.
  int? get halFlowDir {
    if (!_useHal('pack_current')) return null;
    final i = halValue('pack_current');
    if (i == null) return null;
    if (i > 3.0) return 1;
    if (i < -3.0) return -1;
    return 0;
  }

  bool get useHalForPower => halPowerKw != null;

  /// v0.1.29+116: HAL-confirmed charging, for the dashboard badge/panel.
  /// The old badge read ONLY ConnectionService.isCharging (UDS) — dead
  /// without a dongle, so a 90 kW DC charge showed "Not charging" (Alex,
  /// 3 Jul). True once the SOH charge machine has confirmed a session past
  /// the 20 s debounce AND pack_current is still fresh at charge level —
  /// the freshness re-check keeps a stalled stream from freezing the badge
  /// on. Display-only; trips/SOH have their own machines.
  /// v0.2.36+235: OR the current criterion [_halChargeByCurrent] (P, speed
  /// 0, last post-start pack current below −1 A) — no 20 s debounce.
  /// v0.2.37+236: when the charge stage is known (DEVICE_STATE from the
  /// firehose or HAL) it decides alone: active = stage `charging`. The
  /// current criterion and the SOH machine below are the fallback while
  /// DEVICE_STATE has not arrived.
  bool get halChargingActive {
    if (!_running) return false;
    final stage = halChargeStage;
    if (stage != null) return stage == ChargeStage.charging;
    // v0.2.36+235: признак Друга 3 — открывает экран без 20 с машины SOH.
    if (_halChargeByCurrent) return true;
    if (!_halSohCharging) return false;
    final pi = halValue('pack_current');
    if (pi != null && pi < _kHalChargeCurrentA) return true;
    // v0.1.44+143: AC path — single-phase current (~−8 A) sits below the
    // current threshold; a recent counter rise is the AC evidence. Same OR
    // as the state machine (never instead); the rise window doubles as the
    // freshness re-check that keeps a stalled stream from freezing the
    // badge on.
    return _halEnergyRising(DateTime.now());
  }

  // ── v0.2.36+235 — ПРИЗНАК ЗАРЯДКИ ПО ТОКУ И СБРОС ФЛАГОВ КАБЕЛЯ ──
  //
  // Поле 13.11: экран зарядки появлялся поздно после начала зарядки и
  // иногда — после её конца при свободном порте. Первая причина видна в
  // экспорте 13.11: пистолет и флаг кабеля до +235 не доходили до
  // `_latest`, а токовая машина ждёт ток ниже −10 А 20 с подряд; AC идёт
  // около −5 А (DC около −200 А, стоянка без зарядки +0.75…3 А) и
  // ловится только ростом счётчика энергии — экран через 28 с после
  // вставки. Вторая — запас на будущее: теперь флаги доходят, а они
  // событийные и липкие, «вставлен» от прошлой стоянки держался бы, пока
  // жив поток. Позднее появление после конца зарядки этим экспортом не
  // объяснено (конец зарядки в нём не снят).
  //
  // Признак Друга 3: машина стоит, последний ток батареи ниже
  // [_kHalChargeOnsetA] — и только ток, пришедший после старта потока.
  // «Стоит» = передача P. Скорость в P не проверяется: по экспорту 13.11
  // последнее событие скорости перед P в 20 из 26 парковок было 1–7 км/ч
  // (нуля HAL не прислал), и в `_latest` оно так и остаётся. Скорость
  // нужна, только пока передача после старта потока не пришла. Пистолет
  // «отключён» гасит признак сразу. На AC событие тока приходит раз в
  // 30–40 с (экспорт 13.11: 18:41:23, :26, 18:42:03, :33), на этом
  // интервале и держится задержка. Частота 0x2FF00030 признаком не
  // годится: пачки до 3–4 Гц в READY с климатом. Признак входит в
  // [halChargingActive] — то же условие, что открывает экран и баннер
  // (charging_banner.dart, одно место).
  //
  // Флаги кабеля (`charging_gun_connect_state`, `charger_connect_state`;
  // с +236 и событие `charging_device_state`) и ток
  // забываются при старте потока, флаги — ещё и на каждом событии
  // передачи вне P (R/N/D; 0 — «нет данных», не считается): заряжаться
  // можно только в P, значит, «вставлен» от прошлой стоянки устарел.
  // Передача, а не скорость: переход «стоим → едем» по застрявшей
  // скорости 2 км/ч не случился бы никогда.
  static const double _kHalChargeOnsetA = -1.0;
  // v0.2.37+236: события зарядки, которые пишутся в hal_samples все.
  static const _kChargeEventNames = {
    'charging_gun_connect_state',
    'charger_connect_state',
    'charging_device_state',
    'charging_working_status',
  };
  static const _kChargePresenceNames = [
    'charging_gun_connect_state',
    'charger_connect_state',
    'charging_device_state',
  ];
  bool _halChargeByCurrentLogged = false;

  bool get _halChargeByCurrent {
    final gear = _stickyGear;
    if (gear != null) {
      if (gear.round() != 1) return false;
    } else {
      final speed = halValue('speed');
      if (speed == null || speed > _halMovingKmh) return false;
    }
    // Пистолет, пришедший после старта потока, сказал «отключён» (1) —
    // зарядки нет, даже если последний ток (AC: раз в 30–40 с) ещё прежний.
    final gun = halValue('charging_gun_connect_state');
    if (gun != null && gun < 1.5) return false;
    final pi = halValue('pack_current');
    return pi != null && pi < _kHalChargeOnsetA;
  }

  // ── v0.2.37+236 — ЭТАП ЗАРЯДКИ ПО DEVICE_STATE ──
  //
  // Одно место решения для экрана, баннера и бейджа: [halChargeStage].
  // Пистолета нет — сессии нет; вставлен и 15 — «подключено, зарядка не
  // идёт»; 0 — согласование; 1 — идёт; 2 (с +245 и 5) либо 15 после
  // зарядки в этом же подключении — закончена (таблица Друга 3 от 21.11,
  // правило в charge_state.dart). Признак «зарядка в этом подключении уже шла»
  // ([_chargedThisPlugIn]) ведёт [_trackChargeStage]; поток, стартовавший
  // после конца зарядки, единицы не видел и честно говорит «подключено,
  // зарядка не идёт». Источник — firehose, кадр 0x2EB около
  // 1 Гц с первой секунды потока: это текущее состояние, а не событие,
  // и «вставлен» от прошлой стоянки в нём застрять не может. Событие HAL
  // (0x2EB00018, на изменение) — запасной источник, пока кадра firehose
  // нет или firehose недостоверен; оно забывается вместе с флагами кабеля
  // ([_forgetChargePresence]). Этап не известен вовсе — работают признак
  // по току и флаги кабеля, как в +235.
  //
  // [halChargingActive] и [halChargerConnected] читают этап первыми;
  // условие баннера (charging_banner.dart) составлено из них и не
  // менялось.

  /// Поле firehose, если оно свежее. Недостоверный firehose до `_latest`
  /// не доходит вовсе ([_consumeFirehose]).
  double? _fhFresh(String name) => halFresh(name) ? halValue(name) : null;

  /// DEVICE_STATE и пистолет (шкала HAL 1/2/3) для [chargeStageOf].
  ({double? ds, double? gun, bool fromFirehose}) get _chargeInputs {
    final fds = _fhFresh('fh_charging_device_state');
    final fgun = _fhFresh('fh_charging_gun_connect_state');
    return (
      ds: fds ?? halValue('charging_device_state'),
      // Firehose: 0 нет, 1 AC, 2 DC; HAL = это + 1.
      gun: fgun != null ? fgun + 1 : halValue('charging_gun_connect_state'),
      fromFirehose: fds != null,
    );
  }

  /// Этап сессии зарядки; null — DEVICE_STATE не известен (или поток
  /// стоит), решает запасной путь.
  ChargeStage? get halChargeStage {
    if (!_running) return null;
    final i = _chargeInputs;
    return chargeStageOf(
      deviceState: i.ds,
      gun: i.gun,
      chargedThisPlugIn: _chargedThisPlugIn,
    );
  }

  // «Залито» по счётчику 0x2D0 и контроль ∫V·I — см. charge_state.dart.
  final ChargedEnergyCounter _chargedCounter = ChargedEnergyCounter();
  ChargeStage? _chargeStageLogged;
  bool _chargeStageEverLogged = false;

  /// В этом подключении пистолета зарядка уже шла — отличает «закончена»
  /// от «ещё не начиналась» при DEVICE_STATE 15.
  bool _chargedThisPlugIn = false;
  bool _chargedDivergeLogged = false;

  // ── v0.2.44+243 — БАЙТ 0 КАДРА 0x2EB И «МАШИНА ПОТРЕБЛЯЕТ» ──
  //
  // `fh_charging_ctrl_byte0` — кандидат firehose (сырое значение, Kotlin
  // отдаёт его не чаще раза в 5 с). В `_latest` кандидаты не идут, поэтому
  // значение держится здесь, по монотонным часам, и читается только
  // правилом «закончена» ([nextChargedThisPlugIn]). Недостоверный firehose
  // байт не даёт. Свежесть — три периода кадра кандидата.
  static const int _kCtrlByte0FreshMs = 15000;
  double? _ctrlByte0;
  int? _ctrlByte0AtMs;

  /// v0.2.45+244: пистолет хоть раз увиден вынутым с начала потока.
  bool _gunSeenOut = false;

  double? get _ctrlByte0Fresh {
    final v = _ctrlByte0, at = _ctrlByte0AtMs;
    if (v == null || at == null) return null;
    if (_firehoseCheck.state == FirehoseCheck.mismatch) return null;
    if (_halDiagClock.elapsedMilliseconds - at > _kCtrlByte0FreshMs) {
      return null;
    }
    return v;
  }

  /// Климат до подключения ([CarLoadBeforePlug], charge_state.dart).
  final CarLoadBeforePlug _carLoad = CarLoadBeforePlug();

  /// Пистолет на прошлом вызове [_trackCarLoadPlug]: true — вставлен,
  /// false — нет, null — не известен.
  bool? _carLoadGunIn;

  /// Вставка пистолета фиксирует климат до подключения (строка app_log),
  /// вынимание сбрасывает. Пистолет не известен — ничего не меняется.
  void _trackCarLoadPlug(double? gun) {
    if (gun == null) return;
    final inNow = gun.round() != 1;
    final was = _carLoadGunIn;
    _carLoadGunIn = inNow;
    if (!inNow) {
      if (was == true) _carLoad.reset();
      return;
    }
    if (was == true || _carLoad.frozen) return;
    _carLoad.freeze(_halDiagClock.elapsedMilliseconds,
        DateTime.now().millisecondsSinceEpoch);
    final board = halBoard12Kw;
    debugPrint('Charge: car load before plug '
        'pack=${_carLoad.packMeanKw?.toStringAsFixed(2) ?? '-'} '
        'dcdc=${board?.toStringAsFixed(2) ?? '-'} '
        'climate=${_carLoad.climateKw?.toStringAsFixed(2) ?? '-'} kW'
        '${was == null ? ' (gun first seen plugged)' : ''}');
    _scheduleNotify();
  }

  /// Отсчёт для окна до подключения: поток идёт, пистолета нет, передача
  /// P, мощность пака и 12 В известны. Зовётся на каждом принятом событии.
  void _feedCarLoad() {
    if (!_running || _carLoadGunIn != false) return;
    final g = halGear;
    if (g == null || g.round() != 1) return;
    final pack = halPowerKw;
    final board = halBoard12Kw;
    if (pack == null || board == null) return;
    _carLoad.feed(_halDiagClock.elapsedMilliseconds,
        DateTime.now().millisecondsSinceEpoch, pack, board);
  }

  /// v0.2.44+243: «машина потребляет» на зарядке — 12 В живым током DC-DC
  /// плюс климат, зафиксированный до подключения. Климата нет (голова
  /// проснулась уже на кабеле, окно не годилось) — только 12 В,
  /// `climateKw` null. Весь ответ null: поток стоит, пистолет не вставлен
  /// или тока 12 В нет. Одно место решения для экрана.
  ({double kw, double boardKw, double? climateKw})? get halCarLoad {
    if (!_running || _carLoadGunIn != true) return null;
    final board = halBoard12Kw;
    if (board == null) return null;
    final c = _carLoad.climateKw;
    return (kw: board + (c ?? 0), boardKw: board, climateKw: c);
  }
  int? _chargeIntegralLastMs;

  /// Сессия для счётчика «залито»: то же условие, что у баннера.
  bool get _chargeSessionOpen =>
      (halChargerConnected ?? false) || halChargingActive;

  /// Смена этапа — строка app_log и перерисовка; открытие и закрытие
  /// сессии счётчика. Зовётся на каждом значении зарядных полей firehose
  /// и на событиях HAL, от которых зависит этап или запасной путь.
  /// v0.2.41+240: [storedRise] — подтверждён рост остатка после сна
  /// ([_feedStoredEnergy]): зарядка в этом подключении шла.
  void _trackChargeStage({bool storedRise = false}) {
    final i = _chargeInputs;
    final b0 = _ctrlByte0Fresh;
    // v0.2.45+244: пистолет увиден вынутым в этом потоке — байт 0 больше
    // не признак ([nextChargedThisPlugIn]).
    final g = i.gun;
    if (g != null && g.round() == 1) _gunSeenOut = true;
    // Память подключения — до расчёта этапа: он её читает.
    _chargedThisPlugIn = _running &&
        nextChargedThisPlugIn(_chargedThisPlugIn,
            deviceState: i.ds,
            gun: i.gun,
            storedRise: storedRise,
            ctrlByte0: b0,
            gunSeenOut: _gunSeenOut);
    _trackCarLoadPlug(i.gun);
    final stage = halChargeStage;
    if (!_chargeStageEverLogged || stage != _chargeStageLogged) {
      debugPrint('Charge: stage ${stage?.name ?? 'unknown'}'
          '${_chargeStageEverLogged ? ' (was ${_chargeStageLogged?.name ?? 'unknown'})' : ''}'
          ' src=${i.fromFirehose ? 'firehose' : (i.ds != null ? 'hal' : 'none')}'
          ' ds=${i.ds?.toStringAsFixed(0) ?? '-'}'
          ' gun=${i.gun?.toStringAsFixed(0) ?? '-'}'
          ' b0=${b0?.toStringAsFixed(0) ?? '-'}'
          '${_gunSeenOut ? ' gun-seen-out' : ''}'
          ' charged=$_chargedThisPlugIn');
      _chargeStageEverLogged = true;
      _chargeStageLogged = stage;
      _scheduleNotify();
    }
    final open = _chargeSessionOpen;
    if (open && !_chargedCounter.isOpen) {
      _chargedCounter.open(beforeCharging: !halChargingActive);
      _chargedDivergeLogged = false;
      _chargeIntegralLastMs = null;
      debugPrint('Charge: counter session open '
          '(fromStart=${_chargedCounter.fromStart})');
    } else if (!open && _chargedCounter.isOpen) {
      _logChargedSessionEnd('session closed');
      _chargedCounter.close();
    }
  }

  void _logChargedSessionEnd(String why) {
    debugPrint('Charge: counter session end ($why) '
        'counter=${_chargedCounter.kwh?.toStringAsFixed(1) ?? '-'} kWh '
        'integral=${_chargedCounter.integralKwh.toStringAsFixed(2)} kWh '
        'resets=${_chargedCounter.resets} '
        'fromStart=${_chargedCounter.fromStart}');
  }

  /// Контроль ∫V·I: удержанная мощность батареи на интервал между
  /// событиями HAL, по монотонным часам.
  void _feedChargeIntegral() {
    if (!_chargedCounter.isOpen) return;
    final nowMs = _halDiagClock.elapsedMilliseconds;
    final last = _chargeIntegralLastMs;
    _chargeIntegralLastMs = nowMs;
    if (last == null) return;
    _chargedCounter.addIntegral(halPowerKw, (nowMs - last) / 1000.0);
    if (!_chargedDivergeLogged && _chargedCounter.diverged) {
      _chargedDivergeLogged = true;
      debugPrint('Charge: counter and V*I integral DIVERGE '
          '(counter=${_chargedCounter.kwh?.toStringAsFixed(1)} kWh, '
          'integral=${_chargedCounter.integralKwh.toStringAsFixed(2)} kWh)');
    }
  }

  // ── v0.2.37+236 — НАРУЖНАЯ ТЕМПЕРАТУРА ДЛЯ АТЛАСА ──
  //
  // `fh_temp_out_c` (firehose 0x2FC, около 1 Гц) лежит в `_latest`, атлас
  // читает его обычными halFresh/halValue. Событие HAL `ac_temp_out` —
  // контроль ([OutsideTempCheck]); расхождение снимает значение из
  // `_latest` и держит [halOutsideTempUntrusted] до начала следующей
  // поездки. Расхождение общей сверки firehose делает то же.
  final OutsideTempCheck _outsideTempCheck = OutsideTempCheck();

  @override
  bool get halOutsideTempUntrusted =>
      _outsideTempCheck.untrusted ||
      _firehoseCheck.state == FirehoseCheck.mismatch;

  /// Поля firehose с потребителями: имя → допустимый диапазон. Остальные
  /// подтверждённые поля в `_latest` по-прежнему не идут.
  static const Map<String, (double, double)> _fhConsumed = {
    'fh_charging_device_state': (0, 15),
    'fh_charging_gun_connect_state': (0, 7),
    'fh_charging_type': (0, 15),
    'fh_temp_out_c': (-50, 60),
    'gb_cycle_regen_kwh': (0, 6553.5),
    // v0.2.41+240: остаток пака, шаг 0.1 кВт·ч (батарея 65.28).
    'gb_remaining_energy_kwh': (0, StoredEnergyTracker.maxKwh),
    // v0.2.38+237: ток нагрузки 12 В (8 бит × 0.5 А).
    'dcdc_load_current_a': (0, 127.5),
  };
  static const _fhChargeNames = {
    'fh_charging_device_state',
    'fh_charging_gun_connect_state',
    'fh_charging_type',
  };

  /// Подтверждённое поле firehose с потребителем → `_latest`. Firehose
  /// недостоверен (сверка контрольных полей разошлась) — значение не
  /// пишется, прежние убраны ([_dropFirehoseConsumed]).
  void _consumeFirehose(String name, double d) {
    final guard = _fhConsumed[name];
    if (guard == null) return;
    if (_firehoseCheck.state == FirehoseCheck.mismatch) return;
    if (d < guard.$1 || d > guard.$2) return;
    if (name == 'fh_temp_out_c') {
      if (_outsideTempCheck.feedFirehose(
          d, _halDiagClock.elapsedMilliseconds)) {
        debugPrint('Atlas: outside temperature DIVERGES from HAL '
            '(${_outsideTempCheck.lastDetail}) — untrusted until the '
            'next trip');
      }
      if (_outsideTempCheck.untrusted) {
        _latest.remove(name);
        return;
      }
    }
    _latest[name] = (value: d, at: DateTime.now());
    if (name == 'gb_cycle_regen_kwh') _chargedCounter.feed(d);
    // v0.2.38+237: бортовая сеть 12 В — в суммы поездки («Прочее»).
    if (name == 'dcdc_load_current_a') _eventEnergy?.addBoard12(d);
    // v0.2.40+239: и в удержание стоянки — по периоду кадров.
    if (name == 'dcdc_load_current_a') {
      _board12Hold.frame(_board12Clock.elapsedMilliseconds);
    }
    // v0.2.39+238: и в буфер сырых событий — с меткой последнего события HAL.
    if (name == 'dcdc_load_current_a') {
      final t = _eventEnergy?.lastTsMs;
      if (t != null) _energyRing.add(t, name, d);
    }
    if (_fhChargeNames.contains(name)) _trackChargeStage();
  }

  /// Firehose стал недостоверным: поля с потребителями — из `_latest`.
  void _dropFirehoseConsumed() {
    for (final n in _fhConsumed.keys) {
      _latest.remove(n);
    }
    // v0.2.40+239: период кадров 12 В — заново после восстановления.
    _board12Hold.reset();
    _eventEnergy?.clearBoard12();
    _trackChargeStage();
  }

  /// Флаги кабеля (и ток при [packCurrent]) — из `_latest` и `_lastGood`.
  void _forgetChargePresence({required bool packCurrent, required String why}) {
    var had = false;
    for (final n in [
      ..._kChargePresenceNames,
      if (packCurrent) 'pack_current',
    ]) {
      if (_latest.remove(n) != null) had = true;
      if (_lastGood.remove(n) != null) had = true;
    }
    _gunConnectLastVal = null;
    // v0.2.37+236: память подключения — вместе с флагами: без firehose
    // пистолет после сброса не известен, и «закончена» прошлой стоянки
    // досталась бы следующей вставке.
    _chargedThisPlugIn = false;
    if (had) debugPrint('Charge: cable flags reset ($why)');
  }

  /// Событие из живого потока после фильтра `_range`: передача вне P
  /// сбрасывает флаги кабеля; смена признака по току — строка app_log.
  void _trackChargePresence(String name, double v) {
    if (name == 'gear_enum') {
      final g = v.round();
      if (g != 1 && g != 0) {
        _forgetChargePresence(packCurrent: false, why: 'gear $g');
      }
    }
    if (name != 'pack_current' &&
        name != 'gear_enum' &&
        name != 'speed' &&
        name != 'charging_gun_connect_state' &&
        name != 'charger_connect_state' &&
        name != 'charging_device_state') {
      return;
    }
    // v0.2.37+236: этап и сессия счётчика — на тех же событиях.
    _trackChargeStage();
    // v0.2.38+237: строки признака по току — только пока он решает, то
    // есть этап не известен. При известном этапе рекуперация на почти
    // нулевой скорости давала пару «началась / закончилась» за 10 мс
    // (поле 22.11, дважды за поездку).
    final on = halChargeStage == null && _halChargeByCurrent;
    if (on == _halChargeByCurrentLogged) return;
    _halChargeByCurrentLogged = on;
    final pi = halValue('pack_current');
    debugPrint(on
        ? 'Charge: onset by current (I=${pi?.toStringAsFixed(1)} A, '
            'gear=${_stickyGear?.round() ?? '-'}, '
            'speed=${halValue('speed')?.toStringAsFixed(0) ?? '-'})'
        : 'Charge: current criterion off (I=${pi?.toStringAsFixed(1) ?? '-'} A)');
  }

  // ── v0.1.44+143 §A1/§A2: charge-session getters for the banner. The
  //    underlying fields have been maintained since the plug-in anchor
  //    (+105/+116) — these only expose them, gated on an anchored session
  //    so a stale value never leaks between sessions. ──

  /// SOC latched at the session anchor (plug-in). Null when no session.
  double? get halChargeSessionStartSoc =>
      _halSohSessionAnchored ? _halSohStartSoc : null;

  /// ∫|I|·dt so far this session, Ah. Diag/cross-check figure — the
  /// banner's kWh value uses the ΔSOC path below for UDS consistency.
  double? get halChargeSessionAh =>
      _halSohSessionAnchored ? _halSohChargeAhAccum : null;

  /// SOC gained since the anchor, % — the banner "+Δ" chip. Null when no
  /// session or SOC is not up yet; negative (junk) reads as null.
  double? get halChargeSessionSocDeltaPct {
    final s = halChargeSessionStartSoc;
    final cur = halSocForTrip;
    if (s == null || cur == null) return null;
    final d = cur - s;
    return d >= 0 ? d : null;
  }

  /// v0.1.44+143 §A2: dongle-free "charged this session", kWh — the SAME
  /// formula as UDS ConnectionService.chargedThisSessionKwh
  /// ((SOC − startSoc) × capacity / 100), so the two sources agree by
  /// construction. The Ah integral stays in diag for cross-checking.
  /// v0.2.37+236: первым — счётчик 0x2D0 `gb_cycle_regen_kwh` за сессию
  /// ([ChargedEnergyCounter]): энергия в батарею по BMS, шаг 0.1 кВт·ч.
  /// Формула по SOC остаётся для случая, когда счётчика нет (BZ3, firehose
  /// недостоверен, кадр ещё не пришёл). На DC 20.11 счётчик дал +12.7,
  /// SOC — 11.7 кВт·ч. Пока счётчик открыт, но не вырос, — null, без
  /// перехода на SOC: два источника в одной сессии дали бы скачок.
  double? get halChargedThisSessionKwh {
    final c = _chargedCounter.kwh;
    if (c != null) return c >= 0.05 ? c : null;
    final d = halChargeSessionSocDeltaPct;
    if (d == null || d <= 0) return null;
    return d * _halPackCapacityKwh / 100.0;
  }

  // ── v0.2.39+238 — «ЗАПАСЕНО ЗА СТОЯНКУ» ──
  //
  // Правило — [StoredEnergyTracker] (charge_state.dart). Здесь: последнее
  // значение остатка и сумма запаса переживают смерть процесса (голова
  // выключается вместе с машиной), признак перерыва и сброс в начале
  // поездки. Настройки пишутся только на смену значения (шаг 0.1 кВт·ч),
  // в архив экспорта они не входят: после переустановки первый кадр
  // становится базой, и старое значение из архива запаса не даст.
  static const String _kStoredLastKey = 'stored_energy_last_kwh';
  static const String _kStoredLastAtKey = 'stored_energy_last_at_ms';
  static const String _kStoredSumKey = 'stored_energy_kwh';
  final StoredEnergyTracker _storedEnergy = StoredEnergyTracker();

  /// Время последнего кадра остатка, мс настенных часов. Монотонные часы
  /// не годятся: сон головы они не считают.
  int? _storedLastFrameMs;

  /// Запасено за стоянку, кВт·ч (оценка BMS); null — зарядки на стоянке
  /// не было или уже началась поездка. Показывается на экране зарядки и
  /// строкой на дашборде.
  double? get halStoredEnergyKwh => _storedEnergy.storedKwh;

  Future<void> _loadStoredEnergy(SharedPreferences prefs) async {
    _storedEnergy.load(
      lastKwh: prefs.getDouble(_kStoredLastKey),
      storedKwh: prefs.getDouble(_kStoredSumKey),
    );
    _storedLastFrameMs = prefs.getInt(_kStoredLastAtKey);
    if (_storedEnergy.storedKwh != null) {
      debugPrint('Charge: stored while parked (restored) '
          '${_storedEnergy.storedKwh!.toStringAsFixed(1)} kWh');
    }
  }

  void _feedStoredEnergy(double d) {
    if (_firehoseCheck.state == FirehoseCheck.mismatch) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final prev = _storedLastFrameMs;
    // Назад часы идут при приходе времени GPS после загрузки — это тоже
    // перерыв.
    final afterBreak = prev == null ||
        (now - prev).abs() >= StoredEnergyTracker.breakSeconds * 1000;
    _storedLastFrameMs = now;
    final before = _storedEnergy.lastKwh;
    final rise = _storedEnergy.feed(d, afterBreak: afterBreak);
    final last = _storedEnergy.lastKwh;
    if (rise != null) {
      debugPrint('Charge: stored while parked +${rise.toStringAsFixed(1)} kWh '
          '(remaining ${(last! - rise).toStringAsFixed(1)} → '
          '${last.toStringAsFixed(1)}, total '
          '${_storedEnergy.storedKwh!.toStringAsFixed(1)} kWh)');
      _persistStoredEnergy(sum: true);
      // v0.2.41+240: пистолет вставлен после ночной зарядки — «закончена».
      _trackChargeStage(storedRise: true);
      _scheduleNotify();
    } else if (last != before) {
      _persistStoredEnergy(sum: false);
    }
  }

  void _persistStoredEnergy({required bool sum}) {
    final last = _storedEnergy.lastKwh;
    final at = _storedLastFrameMs;
    final stored = _storedEnergy.storedKwh;
    SharedPreferences.getInstance().then((prefs) async {
      if (last != null) await prefs.setDouble(_kStoredLastKey, last);
      if (at != null) await prefs.setInt(_kStoredLastAtKey, at);
      if (sum) {
        if (stored != null) {
          await prefs.setDouble(_kStoredSumKey, stored);
        } else {
          await prefs.remove(_kStoredSumKey);
        }
      }
    }).catchError((Object e) {
      debugPrint('Charge: stored energy not persisted — $e');
    });
  }

  /// Началась поездка: запас стоянки больше не показывается.
  void _clearStoredEnergy() {
    if (_storedEnergy.storedKwh == null) return;
    _storedEnergy.clear();
    _persistStoredEnergy(sum: true);
    _scheduleNotify();
  }

  /// v0.2.37+236: сумма «залито» идёт с начала зарядки? Отвечает тот же
  /// источник, что дал число выше.
  bool get halChargedFromStart => _chargedCounter.kwh != null
      ? _chargedCounter.fromStart
      : _halChargeSessionFromStart;

  /// v0.1.29+116: charge power for the badge/panel while halChargingActive —
  /// |pack V × I| in kW, same signals as halPowerKw, unsigned because the
  /// charging UI renders magnitude. Null when not HAL-charging so callers
  /// can fall back to the OBD2 value verbatim.
  double? get halChargePowerKw {
    if (!halChargingActive) return null;
    final p = halPowerKw;
    if (p == null) return null;
    return p.abs();
  }

  /// v0.1.46+145 (K2): pack voltage from the HAL cell extremes — the
  /// dongle-free fallback for when pack_voltage (2D300008) goes quiet
  /// during AC (field export 17.07: cells streamed to the last sample
  /// while pack_voltage died at 21:16:53). (lo+hi)/2 ≈ pack mean is the
  /// established +105 cell-spread approximation; on a 4 mV BZ5 spread the
  /// error is <0.5 V (export cross-check: avg(3.328, 3.332) × 136 =
  /// 452.9 V vs 452–453 V live). Armed ONLY after [_halSeriesCellsEst]
  /// latched this run — see the field comment for why there is no
  /// per-model constant here.
  double? get halPackVoltageFromCells {
    final n = _halSeriesCellsEst;
    if (n == null) return null;
    if (!_useHal('cell_v_lowest') || !_useHal('cell_v_highest')) return null;
    final lo = halValue('cell_v_lowest') ?? _lastGood['cell_v_lowest']?.value;
    final hi =
        halValue('cell_v_highest') ?? _lastGood['cell_v_highest']?.value;
    if (lo == null || hi == null) return null;
    final avg = (lo + hi) / 2.0;
    if (avg < 2.5 || avg > 3.7) return null; // LFP physical envelope
    final packV = avg * n;
    if (packV < 150 || packV > 500) return null; // BZ5 и BZ3 ~360–480 V
    return packV;
  }

  /// v0.1.46+145 (K2): latch series count while pack_voltage and the cell
  /// extremes are fresh TOGETHER (driving; the first ~90 s of a charge).
  /// v0.1.49+148 (K6): the +145 "re-latches freely" rule flapped in the
  /// field — under load pack_voltage sags at a different instant than the
  /// cell extremes are sampled, so the rounded ratio oscillated
  /// 135/136/137 (19.07 log: 26 re-latches in 7 minutes of driving).
  /// Now: candidates are collected ONLY at standstill (coherent samples —
  /// no sag skew), the MODE of a short window latches instead of every
  /// instantaneous ratio, and the diag line is throttled (first latch
  /// always prints; refinements at most once a minute).
  void _maybeLatchSeriesCells() {
    if (!halFresh('pack_voltage')) return;
    final v = halValue('pack_voltage');
    final lo = halValue('cell_v_lowest');
    final hi = halValue('cell_v_highest');
    if (v == null || lo == null || hi == null) return;
    // K6: standstill gate. Movement also clears the window so a
    // stop-light latch never mixes in driving samples.
    final spd = halValue('speed');
    if (spd != null && spd > 1.0) {
      _seriesCellCandidates.clear();
      return;
    }
    final avg = (lo + hi) / 2.0;
    if (avg < 2.5 || avg > 3.7) return;
    final n = (v / avg).round();
    if (n < 60 || n > 220) return; // sanity: BZ5 and BZ3 have 136
    _seriesCellCandidates.add(n);
    if (_seriesCellCandidates.length < _kSeriesLatchWindow) return;
    // Mode of the window — at rest pack_voltage ticks ~1-2 Hz, so a full
    // window arrives within seconds of any stop / charge onset.
    final counts = <int, int>{};
    for (final c in _seriesCellCandidates) {
      counts[c] = (counts[c] ?? 0) + 1;
    }
    var mode = _seriesCellCandidates.first;
    var best = 0;
    counts.forEach((k, c) {
      if (c > best) {
        best = c;
        mode = k;
      }
    });
    _seriesCellCandidates.clear();
    if (_halSeriesCellsEst == mode) return;
    final firstLatch = _halSeriesCellsEst == null;
    _halSeriesCellsEst = mode;
    final now = DateTime.now();
    if (firstLatch ||
        _seriesLatchLogAt == null ||
        now.difference(_seriesLatchLogAt!) >= _kSeriesLatchLogEvery) {
      _seriesLatchLogAt = now;
      debugPrint('HAL: series cells latched — $mode '
          '(${v.toStringAsFixed(0)} V / ${avg.toStringAsFixed(3)} V)');
    }
  }

  // ── temperatures (v0.1.29+72). Battery temp = probe_highest_temp
  //    (0x47800010), verified against the instrument cluster (HAL 22 °C
  //    vs Bat 21 °C) and recon's ~0.5 Hz stream. motor_temp (0x3DB00010)
  //    and inverter_temp (0x3DB00008) are distinct drive-side sensors
  //    (r=0.03). OBD2 has battery temp only (790/002F → ConnectionService
  //    .avgTemp); motor/inverter have no OBD2 source, so their card cells
  //    show "—" when HAL is stale (honesty rule). ──

  // Battery temp: confirmed probe 0x47800010 (exact = cluster) FIRST; it is
  // event-driven and sleeps at standstill, so when it's silent fall back to
  // the BigData candidate 0x044C b[7] (°C = raw−40, matched OBD2 002F at 98%
  // over a narrow range — held ~30 s). v0.1.29+90: the fallback keeps the
  // cell populated in halOnly when the probe hasn't fired (the dash Alex
  // saw). Probe still wins whenever present, so accuracy is unchanged when
  // it's awake; the candidate only fills the gaps.
  double? get halBatteryTempC {
    final probe = _tempValue('probe_highest_temp');
    if (probe != null) return probe;
    return _heldValue('battery_temp_bigdata', _socPreciseHold);
  }
  bool get useHalForBatteryTemp => halBatteryTempC != null;

  double? get halMotorTempC => _tempValue('motor_temp');
  bool get useHalForMotorTemp => _tempValue('motor_temp') != null;

  double? get halInverterTempC => _tempValue('inverter_temp');
  bool get useHalForInverterTemp => _tempValue('inverter_temp') != null;

  // ── SOH (v0.1.29+90). state-of-health % from the BigData BMS frame
  //    0x02D3 b[10] (direct read, =97 matched OBD2 790/0029, ~1 Hz). This
  //    is the ONLY HAL source of SOH — without it halOnly shows "SOH —"
  //    (OBD2 790/0029 needs the dongle). Held sticky (~1 Hz, 10 s window).
  double? get halSoh => _heldValue('soh', _coreHold);
  bool get useHalForSoh => _heldValue('soh', _coreHold) != null;

  /// v0.1.29+105: independent HAL coulomb-counted SOH percent (id=2), or null
  /// until the first qualifying HAL charge session. This is the dongle-free
  /// twin of ConnectionService.sohAhPct (UDS, id=1); the dashboard prefers
  /// this over the UDS estimate and the BMS value (HAL-priority). Computed by
  /// the _updateHalCharge state machine, hydrated by loadHalSohEstimate().
  double? get halSohAhPct => _halSohAhPctCached;

  /// v0.1.43+142 §2: when the cached HAL estimate was computed — the date
  /// half of [halSohAhPct], always from the SAME id=2 row / session, so the
  /// card subtitle never mixes sources with the shown percent.
  DateTime? get halSohComputedAt => _halSohComputedAtCached;

  /// v0.2.3+202: требуемый охват заряда, проценты. Открыт наружу, чтобы
  /// экран строил объяснение из того же числа, что и проверка, а не из
  /// второго списка, который однажды разойдётся.
  double get halSohMinDeltaSocPct => _kHalSohMinDeltaSocPct;

  /// v0.2.3+202: охват сохранённой записи, отбракованной при чтении, или
  /// null, если отбраковывать было нечего. Экран показывает это число в
  /// строке «последний был N %».
  double? get halSohRejectedDeltaSoc => _halSohRejectedDeltaSoc;

  /// v0.1.43+142 §2: one-shot "SOH just recomputed" flag. Non-null exactly
  /// once after a finalize/recovery lands; a dashboard build consumes it
  /// via [takeSohFreshlyComputedAt].
  DateTime? get sohFreshlyComputedAt => _sohFreshlyComputedAt;

  /// Consume-once accessor for the snack flag. Resets SILENTLY (no
  /// notifyListeners) — it is called from build(), where notifying would
  /// re-enter the build phase. The IndexedStack twins (dashboard_wide +
  /// driver_view_wide) both build per frame; consuming synchronously in
  /// the first build guarantees a single SnackBar.
  DateTime? takeSohFreshlyComputedAt() {
    final v = _sohFreshlyComputedAt;
    _sohFreshlyComputedAt = null;
    return v;
  }

  // ── odometer + trip meters (v0.1.29+74). All from BYDAutoStatistic-
  //    Device, decoder applies ×0.1 so values are already in km. Held via
  //    the sticky cache (monotonic, slow). odometer is part of the cross-
  //    mode core (also readable from OBD2 791/0026); trip_a/trip_b are
  //    HAL-only cluster trip meters shown in the driver HAL split. ──

  double? get halOdometerKm => _heldValue('odometer', _coreHold);
  // 0x49502010 = STATISTIC_TOTAL_MILEAGE, decoder applies ×0.1 → km.
  // Sanity-check HAL vs OBD2 791/0026 once while parked (values must match
  // at a standstill); both should equal the cluster odometer.
  bool get useHalForOdometer => _useHal('odometer');

  double? get halTripAKm => _heldValue('trip_a', _coreHold);
  bool get useHalForTripA => _useHal('trip_a');

  double? get halTripBKm => _heldValue('trip_b', _coreHold);
  bool get useHalForTripB => _useHal('trip_b');

  // ── motor signals (v0.1.29+75). BYDAutoEngineDevice, HAL-only (no OBD2
  //    source): motor_rpm 0x28A00008 (RPM, slope 79.3 RPM per km/h vs
  //    speed r=0.968, recon-confirmed), motor_torque 0x28A00018 (Nm,
  //    signed — drive +, regen −, peak 330 Nm nameplate), motor_power
  //    0x15100020 (kW, signed, whole kW). Shown only in the driver HAL
  //    trip-split; held via the sticky cache and dimmed by isStale.
  //    v0.2.34+233: это мощность БАТАРЕИ, а не вала: по корпусу recon
  //    09.11 её интеграл 3.37 кВт·ч при паке 3.60 и вале 2.03.
  //    v0.2.35+234: recon p158 переименовал её в `battery_power_kw`; в
  //    hal_samples до +234 она лежит под `motor_power`, графики читают
  //    оба имени. Только для показа, не интегрировать. ──

  double? get halMotorRpm => _heldValue('motor_rpm', _coreHold);
  bool get useHalForMotorRpm => _useHal('motor_rpm');

  double? get halMotorTorqueNm => _heldValue('motor_torque', _coreHold);
  bool get useHalForMotorTorque => _useHal('motor_torque');

  double? get halBatteryPowerKw => _heldValue('battery_power_kw', _coreHold);
  bool get useHalForBatteryPower => _useHal('battery_power_kw');

  // ── BigData battery signals (v0.1.29+84). Recon confirmed these flow via
  //    DecodedStreamSink on v0.10.68 and ground-truth-matched them, so no
  //    recon patch is needed — only the allowlist + these getters. Used to
  //    fill the halOnly dashboard cells that were OBD2-only (cell spread,
  //    insulation), via invisible source substitution like speed/SOC.
  //
  //    cell_v_lowest 0x45400010 / cell_v_highest 0x45400030 (DBL, V,
  //    BYDAutoEnergyDevice) — the pair gives cell spread = max − min without
  //    the 136-cell UDS poll. cell_idx_* 0x45400008/0x45400028 (INT, 1..136)
  //    name which cell. insulation_resistance 0x47300018 (Statistic) arrives
  //    RAW (~13272) — scale ×0.001 → MΩ is applied HERE (recon does not
  //    apply it upstream). ──

  double? get halCellVLowest => _heldValue('cell_v_lowest', _coreHold);
  double? get halCellVHighest => _heldValue('cell_v_highest', _coreHold);

  /// v0.1.32+131: the min/max frames must have arrived close together
  /// before we subtract them. Both cell_v names stream at ~48 Hz, so a
  /// healthy pair is milliseconds apart; a gap means one side stalled and
  /// _heldValue (90 s) is serving a frame from a different electrical
  /// moment — subtracting across that gap manufactures a spread that
  /// never existed. Field evidence: the 195 mV outlier latched into a
  /// trip's max (the +130 Trends spread card) while the UDS path — whose
  /// min/max come from ONE poll and are immune by construction — never
  /// saw anything like it.
  // v0.1.94+193: само окно переехало в `cell_pair.dart`
  // (`kCellPairWindowLiveMs`) вместе с правилом — три писателя обязаны
  // мерить одной линейкой. Полевая улика выше сохранена: она объясняет,
  // ЗАЧЕМ окно, и остаётся верной.

  /// Cell spread in mV from the HAL min/max pair, or null if either is
  /// absent. (max − min) V × 1000 → mV, matching the OBD2 cell-spread unit.
  /// v0.1.32+131: null too when the pair is mismatched in time (see
  /// `kCellPairWindowLiveMs`) — feeds BOTH consumers (the live Balance tile and
  /// the per-trip max accumulator) through this single gate.
  /// v0.1.94+193 — правило переехало в общий помощник, а решений стало
  /// два, и они РАЗНЫЕ по назначению.
  ///
  /// Согласованная тройка для ЗАПИСИ: либо целиком, либо ничего. До этого
  /// патча живой писатель брал min и max непроверенной парой (`:3155`), а
  /// охраняли только разброс — то есть в базу уезжали границы из разных
  /// мгновений при пустой разности. Ошибка та же, лишь без признака.
  CellTriple? get halCellTripleForRecord => cellTriple(
        loVolts: halCellVLowest,
        hiVolts: halCellVHighest,
        loAtMs: _lastGood['cell_v_lowest']?.at.millisecondsSinceEpoch,
        hiAtMs: _lastGood['cell_v_highest']?.at.millisecondsSinceEpoch,
        windowMs: kCellPairWindowLiveMs,
      );

  /// v0.2.41+240 — ТРОЙКА ДЛЯ ПОКАЗА, ОДНА НА ВСЕ ЭКРАНЫ. «Вождение»,
  /// «Батарея» и «Автомобиль» берут минимум, максимум и разброс отсюда;
  /// до +240 «Автомобиль» вычитал удержанные min и max без пары.
  /// Политика владельца 26.11 (заменяет 04.08, где был ноль): годной
  /// пары нет — держится последняя годная не дольше
  /// [_kCellDisplayHoldMs], затем null (прочерк). Время — монотонные часы.
  /// В базу идёт только настоящая пара ([halCellTripleForRecord]).
  CellTriple? get halCellTripleForDisplay {
    final t = halCellTripleForRecord;
    final now = _cellDisplayClock.elapsedMilliseconds;
    if (t != null) {
      _cellDisplayPair = t;
      _cellDisplayPairMs = now;
      return t;
    }
    final at = _cellDisplayPairMs;
    if (at != null && now - at <= _kCellDisplayHoldMs) return _cellDisplayPair;
    return null;
  }

  static const int _kCellDisplayHoldMs = 10000;
  CellTriple? _cellDisplayPair;
  int? _cellDisplayPairMs;
  final Stopwatch _cellDisplayClock = Stopwatch()..start();

  /// Разброс для показа, мВ — из [halCellTripleForDisplay]; null — пары
  /// нет дольше удержания (прочерк) либо данных нет вовсе.
  double? get halCellSpreadMv => halCellTripleForDisplay?.spreadMv;

  bool get useHalForCellSpread =>
      _useHal('cell_v_lowest') && _useHal('cell_v_highest');

  double? get halCellIdxLowest => _heldValue('cell_idx_lowest', _coreHold);
  double? get halCellIdxHighest => _heldValue('cell_idx_highest', _coreHold);

  /// Сопротивление изоляции, МОм.
  ///
  /// v0.2.4+203 — УМНОЖЕНИЕ НА 0.001 УБРАНО. Масштаб применяет Kotlin
  /// (`CompanionDecoderOverrides`, 0x47300018, `scale = 0.001`), сюда
  /// приходят готовые мегаомы. Прежнее замечание «recon emits it
  /// unscaled» было неверным, и умножение здесь было вторым по счёту:
  /// починив только страж, экран показал бы 0,0147 МОм вместо 14,7.
  double? get halInsulationMOhm {
    return _heldValue('insulation_resistance', _coreHold);
  }

  bool get useHalForInsulation => _useHal('insulation_resistance');



  // ── ЧТО ДЛЯ ЭТОЙ МАШИНЫ ОБЫЧНО. v0.2.0+199 ──
  //
  // Норматив ISO 6469-3 требует не меньше 100 Ом на вольт для постоянного
  // тока. При 452 В это 0,045 МОм. Замеры владельца: медиана 15,5 МОм,
  // худший за пять дней 6,2. То есть даже худшее показание в 136 раз выше
  // нормы, а обычное — в 343 раза.
  //
  // Светофор от норматива был бы вечно зелёным: пока изоляция не рухнет в
  // триста раз, он ничего не скажет — а к тому времени машина поднимет
  // тревогу сама, для этого у неё есть штатная система слежения, чьи
  // показания мы и читаем.
  //
  // Полезен не порог, а падение относительно СОБСТВЕННОЙ привычной
  // величины: 15 МОм, ставшие тремя, — это сигнал, хотя три по нормативу
  // отличные. Поэтому норму считаем по своим же замерам за месяц.
  //
  // Медиана, а не среднее: просадки на зарядке — законная часть выборки,
  // и среднее они бы утянули вниз, сделав норму мягче, чем надо.
  double? _insulBaselineMOhm;
  DateTime? _insulBaselineAt;

  /// Привычная величина изоляции, МОм. null — замеров ещё мало.
  double? get insulationBaselineMOhm => _insulBaselineMOhm;

  /// Сколько замеров легло в норму. Наружу не отдаётся: экран решает по
  /// самой норме — она null, пока замеров меньше [_kInsulBaselineMin], и
  /// этого достаточно. Счётчик остаётся для диагностики внутри.
  int _insulBaselineN = 0;

  static const int _kInsulBaselineMin = 20;
  static const Duration _kInsulBaselineWindow = Duration(days: 30);
  static const Duration _kInsulBaselineEvery = Duration(minutes: 30);

  /// Пересчёт нормы. Дёшево и редко: раз в полчаса, и только если с
  /// прошлого раза прошло достаточно.
  ///
  /// Таблица `hal_samples` местная и умирает при переустановке — значит
  /// после каждой установки норма набирается заново за пару дней. Это
  /// принято сознательно: показать «копим, что для неё обычно» честнее,
  /// чем вывести оценку по трём замерам.
  Future<void> refreshInsulationBaseline() async {
    final now = DateTime.now();
    final was = _insulBaselineAt;
    if (was != null && now.difference(was) < _kInsulBaselineEvery) return;
    final db = _diagDb;
    if (db == null) return;
    _insulBaselineAt = now;
    try {
      final since = now.subtract(_kInsulBaselineWindow);
      final vals = await db.halSampleValues(
        name: 'insulation_resistance',
        since: since,
      );
      if (vals.length < _kInsulBaselineMin) {
        _insulBaselineN = vals.length;
        _insulBaselineMOhm = null;
        notifyListeners();
        return;
      }
      vals.sort();
      final mid = vals.length ~/ 2;
      final med = vals.length.isOdd
          ? vals[mid]
          : (vals[mid - 1] + vals[mid]) / 2.0;
      _insulBaselineN = vals.length;
      // v0.2.4+203 — И ЗДЕСЬ УМНОЖЕНИЕ НА 0.001 УБРАНО. Это было ТРЕТЬЕ
      // место масштабирования одного и того же числа, и в плане патча его
      // не было — нашлось сверкой. `hal_samples` наполняется фоновым
      // журналом (`insertBackgroundHalSamples`), а тот `_range` не
      // спрашивает вовсе, поэтому замеры изоляции в базе лежат с самого
      // начала и лежат в мегаомах: 108 штук, медиана 15,504. Оставь
      // умножение — норма вышла бы 0,0155 МОм, и приговор `_insulVerdict`
      // сравнивал бы настоящее число с нормой в тысячу раз меньшей.
      _insulBaselineMOhm = med;
      notifyListeners();
    } catch (e) {
      debugPrint('Insulation baseline skipped — $e');
    }
  }

  // ── brake-light indicator (v0.1.29+78, reworked +80). The real stop-lamp
  //    state (LIGHT_CMD_STOP_LIGHT_STATE 0x33100012) is UNREACHABLE for our
  //    uid: recon p086/p087 closed it for good (class_not_found on the HAL
  //    class, BYDAUTO_LIGHT COMMON+GET both granted=false, all three light
  //    binders null; the Bodywork 0x06200020 alternative is dead too since
  //    p078). So this bar is DERIVED, not the lamp wire — flagged as such.
  //
  //    Two independent triggers, OR'd (v0.1.29+80):
  //
  //    (A) brake_pedal == 1 — UNCONDITIONAL. Foot physically on the brake is
  //        a 100%-reliable "the car is braking", so we light the bar without
  //        qualification. GEARBOX_BRAKE_PEDAL is granted and pushed with the
  //        Gearbox wave (it shows live on HAL Test). This covers ordinary
  //        friction braking that the regen pair might miss.
  //
  //    (B) regen pair — motor_torque < −50 Nm AND pack_current < −60 A
  //        (discharge-positive, so regen is negative). This is the case the
  //        pedal signal CANNOT cover: hard one-pedal regen with the foot OFF
  //        the brake. BOTH are required inside this branch — torque alone
  //        twitches at the −48/−56 Nm coast/regen boundary; pairing it with a
  //        clear charge current removes those false positives (run data
  //        2026-06-21: −97/−134, −117/−124, −56/−83 Nm/A — both well past
  //        the thresholds together).
  //
  //    +80 freshness fix — the root cause of the bar never lighting on the
  //    drive: the old code read halValue() = the RAW _latest with NO age
  //    check, so it would test a stale coast-frame (e.g. −10 Nm captured
  //    ~400 ms before regen built up) and, with torque/current arriving at
  //    different rates (~1.5 s vs ~2.2 Hz windows), the two raw latests
  //    rarely sat inside the regen window together on a short (1–2 s) brake.
  //    We now gate every input through halFresh(name) (per-name age window)
  //    so only a genuinely-current frame counts; a signal that has gone
  //    stale no longer "hangs" at its last value. HAL-only by nature: in
  //    OBD2-only mode none of these are present, so the bar never fires. ──
  static const double _brakeTorqueNm = -50;
  // v0.1.29+82: loosened −60 → −45 A. recon run 09:56 (HAL↔OBD2 journal)
  // logged the weakest real regen episode at −48 Nm / −64 A and a faint
  // coast at the −50/−64 boundary; with torque pinned at −50 the AND gate
  // could miss soft one-pedal regen on "D". −45 A widens the current side
  // while keeping both-required, so coast noise (small −I, near-zero torque)
  // still can't trip it.
  static const double _brakeCurrentA = -45;

  /// True if the brake pedal is currently reported pressed, per the LAST
  /// known HAL frame (GEARBOX_BRAKE_PEDAL, 0/1).
  ///
  /// v0.1.29+82: brake_pedal is EDGE-triggered — a frame arrives only on
  /// change (1 press / 0 release), nothing while held. +81 gated on
  /// halFresh() with a 3 s window, so a held brake went dark ~3 s in (no
  /// refresh frame). Now brake_pedal is sticky (_lastGood holds the last
  /// value), and we read that held value: it stays "pressed" for the whole
  /// brake and clears the instant the explicit 0 release-frame lands.
  /// _heldValue gates on _running and a generous hold, so a stopped stream
  /// (which also clears _lastGood) won't latch the bar between sessions.
  bool get halBrakePedalPressed {
    if (_mode == HalSourceMode.obd2Only) return false;
    final p = _heldValue('brake_pedal', _coreHold);
    return p != null && p >= 0.5;
  }

  bool get brakeRegenActive {
    // (A) foot on the brake — unconditional, last-known sticky value
    // (held through the press; clears on the explicit 0 release-frame).
    if (halBrakePedalPressed) return true;
    // (B) hard one-pedal regen with foot off the brake. Both signals must
    // be fresh (age-guarded) AND past their thresholds — no stale latest.
    final torqueOk = _useHal('motor_torque') && halFresh('motor_torque');
    final currentOk = _useHal('pack_current') && halFresh('pack_current');
    if (!torqueOk || !currentOk) return false;
    final t = halValue('motor_torque');
    final i = halValue('pack_current');
    if (t == null || i == null) return false;
    return t < _brakeTorqueNm && i < _brakeCurrentA;
  }

  // ─── HAL trip tracker logic (v0.1.29+85) ────────────────────────────
  //
  // Driven once per HAL frame from _onEvent (cheap — just reads held
  // values) plus the ~1 s tick for speed accumulation. Mirrors the OBD2
  // ConnectionService trip lifecycle; see the field block above.

  /// SOC (%) for the trip energy calc, halOnly. Priority:
  ///   1. soc_precise — fractional, ~30 s cadence (recon p091, 0x044C).
  ///      Preferred: finer resolution AND 10× more frequent than (2).
  ///   2. soc_display / soc_battery — integer, ~5 min cadence (0x2D300030).
  ///      Fallback used until soc_precise is flowing (pre-p091) or if it
  ///      drops out.
  ///
  /// soc_precise is read through its 75 s held window (a dropped 30 s frame
  /// still counts). The INTEGER SOC is read via halValue (latest, no
  /// expiry) on purpose: it arrives only ~every 5 min, so any age-based
  /// window would null it out between frames (exactly the +85 start bug).
  /// The value is monotonic battery state — the latest reading is always
  /// the current truth, so holding it indefinitely while the stream is up
  /// is correct. Cleared on _stopStream like everything else.
  double? get halSocForTrip {
    final p = _heldValue('soc_precise', _socPreciseHold);
    if (p != null) return p;
    if (!_running) return null;
    final d = halValue('soc_display');
    if (d != null) return d;
    return halValue('soc_battery');
  }

  static const _socPreciseHold = Duration(seconds: 75);

  /// Run the start/stop state machine. Called from _onEvent after a frame
  /// is consumed; no-ops when HAL is not the live driving source.
  void _updateHalTrip() {
    // v0.1.29+106: gate on OWNERSHIP (halOwnsTrip), not display (halDriveActive).
    // HAL runs the trip whenever it owns it = stream live AND no dongle, in ANY
    // mode (Alex, 30 Jun). This is what lets a trip get logged in `auto` with no
    // dongle (bug C). halDriveActive stays display-only for the widgets — do NOT
    // swap it here. When ownership is lost (dongle plugged in mid-drive, or the
    // stream dies) close any open HAL trip and stand down.
    if (!halOwnsTrip) {
      if (_halTripActive) _closeHalTrip();
      return;
    }
    // v0.1.29+96: trip start/stop reads the STICKY gear (last good, no time
    // window) — see _stickyGear. The old _heldValue(_coreHold) expired the
    // gear to null between the rare selector frames and made the panel
    // flicker. Display getters keep their _coreHold gating; only the trip
    // machine changes.
    final gear = _stickyGear;
    final soc = halSocForTrip;
    final inPark = gear != null && gear.round() == 1; // 1 = Park

    if (!_halTripActive) {
      // v0.1.29+86: start on gear ≠ Park ALONE — do NOT wait for SOC.
      // The integer SOC can take up to ~5 min to arrive and soc_precise up
      // to ~30 s; gating the whole trip section on it left the driver with
      // no trip panel for minutes after pulling away (the bug Alex saw with
      // no dongle). Distance/duration/speed all come from continuously-
      // flowing signals, so the section is useful immediately. The start
      // SOC is latched LATER, on the first valid frame (see below), and
      // until then the energy cell shows "—" honestly.
      if (gear != null && !inPark) {
        _startHalTrip();
        _halSpeedStartConfirmStart = null;
        return;
      }

      // v0.1.29+104: speed-based start fallback for the "launched while
      // already rolling" case. gear_enum is event-driven, so if the lever
      // hasn't moved since app start, gear is still null here and the path
      // above can't fire. Start on sustained motion instead: speed >
      // _halMovingKmh held for _kHalSpeedStartConfirm, but ONLY while gear
      // is still unknown (gear == null) — once any gear frame arrives the
      // gear path takes over and we drop this clock. Funnels into the same
      // _startHalTrip(); the !_halTripActive guard above prevents any
      // double-start. Distance/duration anchor from here (app launch).
      // v0.1.89+188 — ЗАПАСНОЙ ПУТЬ БОЛЬШЕ НЕ ГЛУШИТСЯ КАДРОМ ПЕРЕДАЧИ.
      //
      // До этого патча он работал ТОЛЬКО пока `gear == null`: считалось,
      // что раз кадр передачи пришёл, дальше стартом заведует путь по
      // передаче. Поле 02.08 показало цену: за 93 минуты кадров передачи
      // было четыре, и любой из них — включая Park на стоянке — снимал
      // запасной путь на всю оставшуюся поездку. Проснуться на трассе с
      // последним известным Park означало не завести поездку вовсе.
      //
      // Условие сужено ровно до смысла: путь по передаче стартует сам,
      // когда передача НЕ Park, а этот остаётся на случай, когда мы уже
      // едем, а рычаг с тех пор не трогали. Двойной старт невозможен —
      // оба заходят в `_startHalTrip()` под охраной `!_halTripActive`.
      //
      // ДВИЖЕНИЕ = СКОРОСТЬ ИЛИ РОСТ ОДОМЕТРА. То же определение, что у
      // фонового строителя, и по той же причине: `speed` приходит ПО
      // ИЗМЕНЕНИЮ, и на ровном ходу пауза между кадрами доходила в поле
      // до 88 секунд. Одометр в это время растёт исправно.
      final sp = halSpeedKmh;
      final odo = _heldValue('odometer', _coreHold);
      final odoGrew = odo != null &&
          _halStartOdoWatch != null &&
          odo > _halStartOdoWatch! + _kHalOdoGrowthKm;
      if (odo != null && (_halStartOdoWatch == null || odo < _halStartOdoWatch!)) {
        _halStartOdoWatch = odo;
      }
      if ((sp != null && sp > _halMovingKmh) || odoGrew) {
        _halSpeedStartConfirmStart ??= DateTime.now();
        if (DateTime.now().difference(_halSpeedStartConfirmStart!) >=
            _kHalSpeedStartConfirm) {
          _startHalTrip();
          _halSpeedStartConfirmStart = null;
        }
      } else {
        // Ниже порога движения до подтверждения — сбросить часы.
        _halSpeedStartConfirmStart = null;
      }
      if (odo != null) _halStartOdoWatch ??= odo;
      return;
    }

    // Late-latch the start SOC: the trip began without one, so capture the
    // first valid SOC that arrives as the energy baseline. Energy reads "—"
    // until this fires, then counts from here.
    if (_halTripStartSoc == null && soc != null) {
      _halTripStartSoc = soc;
      _halTripStartSocPrecise =
          _heldValue('soc_precise', _socPreciseHold) != null;
      // v0.2.41+240: остаток — в тот же момент, что и SOC.
      if (!_halTripRemOff) _halTripStartRemKwh = halRemainingKwh;
      // v0.1.29+91: back-fill the DB row's start_soc once we have it (the row
      // was opened with a null anchor). Same pattern as the OBD2 tracker's
      // updateTripStartAnchors. Best-effort; null odo leaves that column be.
      _backfillHalTripStart();
    } else if (_halTripStartSoc != null && !_halTripStartSocPrecise) {
      // v0.2.30+229 — ЦЕЛЫЙ СТАРТ ЗАМЕНЯЕТСЯ ПЕРВЫМ ТОЧНЫМ. Поездка в
      // первые ~30 с после запуска потока защёлкивала целый SOC с приборки
      // (точного ещё нет), а конец считался по точному: два источника в
      // одной поездке. #462 (07.11): старт 72.0 при настоящих 73.4, заряд
      // «вырос», энергия и расход — прочерк весь путь, в истории пусто.
      // Замена — только в первые две минуты: позже точный SOC уже ушёл от
      // старта, и замена исказила бы энергию. Строка поездки обновляется
      // сразу, до закрытия и до первой отправки — сервер получит верный
      // старт (start_soc на сервере после вставки неизменяем, Друг 2).
      final p = _heldValue('soc_precise', _socPreciseHold);
      final started = _halTripStartedAt;
      if (p != null &&
          started != null &&
          DateTime.now().difference(started) <= _kStartSocUpgradeWindow) {
        debugPrint('HAL trip: start SOC '
            '${_halTripStartSoc!.toStringAsFixed(1)} → '
            '${p.toStringAsFixed(1)} (precise)');
        _halTripStartSoc = p;
        _halTripStartSocPrecise = true;
        _halEnergyEma = null; // сглаживание считалось от старого старта
        // Минимум и максимум до этого кадра копились по целому SOC — он
        // и есть ошибка; точных в них ещё не было. Начинаются заново.
        _halTripMinSoc = p;
        _halTripMaxSoc = p;
        _backfillHalTripStart();
      }
    }
    // v0.2.41+240 — ОСТАТОК ПРИШЁЛ ПОЗЖЕ SOC. На BZ3 группа gb_* идёт
    // раз в 30 с, и SOC защёлкивается раньше первого кадра остатка. Окно —
    // то же, что у замены целого SOC точным (две минуты): позже остаток
    // уже ушёл от старта. Поездка с этого кадра считается по остатку,
    // сглаживание — заново; энергия первых секунд в неё не входит, как и
    // при замене SOC.
    if (_halTripStartSoc != null &&
        _halTripStartRemKwh == null &&
        !_halTripRemOff) {
      final r = halRemainingKwh;
      final started = _halTripStartedAt;
      if (r != null &&
          started != null &&
          DateTime.now().difference(started) <= _kStartSocUpgradeWindow) {
        _halTripStartRemKwh = r;
        _halEnergyEma = null;
        debugPrint('HAL trip: energy by remaining 0x2EE, start '
            '${r.toStringAsFixed(1)} kWh (late frame)');
      }
    }
    // trip_a may also have been null at start — latch it once it arrives so
    // distance reads from zero (handled in halTripDistanceKm).
    // v0.1.29+91: also latch the absolute start odometer for the DB row if it
    // was null at start; once present, back-fill the row anchor.
    if (_halTripStartOdo == null) {
      final odoNow = _heldValue('odometer', _coreHold);
      if (odoNow != null) {
        _halTripStartOdo = odoNow;
        _backfillHalTripStart();
      }
    }

    // v0.1.29+91: fold this frame into the persisted-row min/max accumulators.
    _accumulateHalTripStats();

    final now = DateTime.now();
    final speed = halSpeedKmh;
    final moving = speed != null && speed > _halMovingKmh;

    // v0.1.29+106: watchdog flush. Every _kHalAliveFlush, stamp the row with a
    // last-alive time + the current aggregate snapshot, WITHOUT setting endedAt
    // (the trip stays ACTIVE; cloud-sync won't push it early). If the process
    // is killed before a clean close, orphan recovery finds this fresh snapshot
    // and finalizes the trip with real aggregates + endedAt = lastAliveTs,
    // instead of leaving "ACTIVE 2 h / all dashes". Runs on the speed ticks
    // (no separate Timer); the lastAliveTs tracks the last MOVING moment so it
    // never drifts forward into a post-stop charge. Gated on a live DB row.
    if (_halTripDbId != null &&
        (_halLastAliveFlush == null ||
            now.difference(_halLastAliveFlush!) >= _kHalAliveFlush)) {
      _halLastAliveFlush = now;
      final db = _diagDb;
      final id = _halTripDbId;
      if (db != null && id != null) {
        final a = _collectHalTripAggregates();
        final aliveTs = _halLastMovingSnapshot?.at ?? now;
        db
            .touchTripAlive(
              id,
              lastAliveTs: aliveTs,
              endSoc: a.endSoc,
              endOdo: a.endOdo,
              distanceKm: a.distanceKm,
              energyUsedKwh: a.energyKwh,
              avgConsumptionKwh100km: a.consumption,
              minBatteryTempC: a.minTemp,
              maxBatteryTempC: a.maxTemp,
              maxCellSpreadMv: a.maxSpread,
              minSoc: a.minSoc,
              maxSoc: a.maxSoc,
              peakSpeedKmh: a.peakSpeed,
              peakPowerKw: a.peakPower,
              peakRegenKw: a.peakRegen,
              avgMovingSpeedKmh: a.avgMoving,
              movingSeconds: a.movingSecs,
              idleSeconds: a.idleSecs,
              regenEnergyKwh: a.regenKwh,
            )
            .catchError((Object err) {
          _noteDbFailure('touchTripAlive', err);
        });
      }
    }

    // v0.1.29+101: while moving, keep a rolling snapshot of the trip end-state
    // (time + SOC + odometer). If a charge-onset close fires later, we
    // back-date the trip to this stop (variant A) so the charge never
    // contaminates end_soc / distance / energy.
    if (moving) {
      _halLastMovingSnapshot = _HalStopSnapshot(
        at: now,
        soc: halSocForTrip,
        odometerKm: _heldValue('odometer', _coreHold),
        // v0.2.34+233: суммы на момент последнего движения — закрытие по
        // началу зарядки не должно унести в поездку энергию зарядки.
        eventEnergy: _eventEnergy?.snapshot(),
      );
    }

    // v0.1.29+101: charge-onset close. Charge ≠ regen — regen is brief and
    // happens WHILE MOVING, a charge is STATIONARY and sustained. So require
    // BOTH stationary (speed ≈ 0) AND charging current, held for the debounce.
    // This is the HAL-side equivalent of the OBD2 isCharging gate (which is
    // dead in halOnly). On fire, finalize AS OF the last moving snapshot so
    // the post-stop charge is excluded.
    final packI = halValue('pack_current');
    final chargingNow =
        !moving && packI != null && packI < _kHalChargeCurrentA;
    if (chargingNow) {
      _halChargeConfirmStart ??= now;
      if (now.difference(_halChargeConfirmStart!) >= _kHalChargeConfirm) {
        _closeHalTrip(asOf: _halLastMovingSnapshot);
        return;
      }
    } else {
      _halChargeConfirmStart = null;
    }

    // Active trip — park-based segmentation (same thresholds as the OBD2
    // tracker: debounce P, then close after the park window). v0.1.29+101:
    // closing now requires Park AND stationary (speed ≈ 0), not Park alone —
    // a stray Park frame while still rolling must not close a live trip.
    final parkedStill = inPark && !moving;
    if (!parkedStill) {
      _halParkConfirmStart = null;
      _halParkedSince = null;
      return;
    }
    _halParkConfirmStart ??= now;
    if (now.difference(_halParkConfirmStart!) < _kHalParkConfirm) return;
    _halParkedSince ??= now;
    if (now.difference(_halParkedSince!) >= _kHalParkClose) {
      _closeHalTrip();
    }
  }

  void _startHalTrip() {
    _resetHalTripAggregates();
    _halTripActive = true;
    // v0.2.39+238: «запасено за стоянку» — до начала первой поездки.
    _clearStoredEnergy();
    // v0.2.39+238: буфер сырых событий — с начала поездки.
    _energyRing.clear();
    _energyDumpDone = false;
    _halTripStartedAt = DateTime.now();
    // v0.2.34+233: событийный счёт — с начала поездки, минуты от него же.
    _eventEnergy =
        EventEnergyAccumulator(_halTripStartedAt!.millisecondsSinceEpoch);
    _eventEnergyPersistClock
      ..reset()
      ..start();
    // v0.2.35+234: сверка firehose — заново на каждую поездку.
    _firehoseCheck.resetForTrip();
    // v0.2.37+236: сверка наружной температуры — тоже на поездку.
    _outsideTempCheck.resetForTrip();
    _eventEnergy!.firehoseStatus = _firehoseCheck.state;
    _halTripStartSoc = null;      // latched later, on first valid SOC frame
    _halTripStartSocPrecise = false;
    _halTripStartRemKwh = null;   // v0.2.41+240: вместе со стартом SOC
    _halTripRemOff = false;
    _halSpeedStartConfirmStart = null; // v0.1.29+104: clear speed-start clock
    _halStartOdoWatch = null;     // v0.1.89+188: опорный одометр живёт только между поездками
    _halLastAliveFlush = null;    // v0.1.29+106: flush promptly for the new trip
    _halTripStartTripA = _heldValue('trip_a', _coreHold); // may be null early
    // v0.1.29+103: reset the distance accumulator / last-seen on trip start.
    _halTripDistAccumKm = 0;
    _halTripLastTripA = _halTripStartTripA;
    // v0.1.29+91: latch the absolute odometer at start, used ONLY for the
    // row's start_odometer column (so history shows the odometer at trip
    // start). The trip DISTANCE itself comes from halTripDistanceKm = Δ trip_a
    // (cluster trip meter), the same value the live dashboard shows — so the
    // persisted distance matches what was on screen during the drive.
    _halTripStartOdo = _heldValue('odometer', _coreHold); // may be null early
    // Open the DB row best-effort. _halTripDbId stays null on failure (or no
    // DB) and the close path simply skips the write — the live tracker is
    // unaffected either way. startSoc/startOdo may be null this early; they
    // are back-filled on close from the latched values if they arrive later.
    _openHalTripRow();
    // Kick the speed tick if it isn't already running.
    _halTripTick ??= Timer.periodic(
        const Duration(seconds: 1), (_) => _onHalTripTick());
  }

  /// v0.1.29+91: open a Trips row for the live HAL trip (best-effort/async).
  /// Mirrors db.startTrip used by the OBD2 tracker. Guards against double-open.
  Future<void> _openHalTripRow() async {
    final db = _diagDb;
    if (db == null || _halTripDbId != null) return;
    try {
      // v0.1.89+188 — СНАЧАЛА ОГЛЯНУТЬСЯ НАЗАД. Поле 02.08: в 21:29:10
      // владелец тронулся при закрытом приложении, сервис писал в
      // журнал, в 21:30:10 приложение открылось — и живая поездка
      // началась с нуля на одометре 6676.8, тогда как ехать начали с
      // 6676.3. Полкилометра стали бы отдельной поездкой при следующем
      // открытии: один заезд, две записи в истории.
      //
      // Подхват идёт ДО `startTrip`, а не правкой уже открытой строки:
      // строка, рождённая с временем «сейчас» и исправленная секундой
      // позже, успела бы уехать в облако с неверным стартом.
      final join = await _findJoinableTail(db);
      // ОКНО МЕЖДУ РЕШЕНИЕМ И ВСТАВКОЙ СТАЛО ДЛИННЕЕ, и это надо было
      // закрыть. Поиск хвоста читает до 20 000 строк, то есть между
      // «поездка началась» и «строка вставлена» теперь проходит заметно
      // больше времени, чем до этого патча. Закройся поездка в этом окне
      // (потеря владения, воткнули донгл, умер поток) — вставка создала
      // бы строку для уже мёртвой поездки, и висела бы она до
      // восстановления сирот. Проверка стоит ПЕРЕД вставкой, а не после:
      // после — это уже сирота.
      if (!_halTripActive) return;
      if (join != null) _adoptJoinedTail(join);
      final id = await db.startTrip(
        startSoc: _halTripStartSoc,
        startOdo: _halTripStartOdo,
        startedAt: _halTripStartedAt,
      );
      // Only adopt the id if a trip is still live (a close may have raced).
      if (!_halTripActive) return;
      _halTripDbId = id;
      if (join != null) {
        // Штамп снимает строки с фонового строителя: приписанная строка
        // больше не попадёт в его выборку. Вторая поездка на тот же
        // отрезок становится невозможной по построению, а не
        // маловероятной.
        final n = await db.stampHalSamplesInWindow(
          tripId: id,
          from: join.start,
          to: join.end,
        );
        // Происхождение — контракт с сервером: Друг 2 вывел поездку с
        // этим ключом из-под инварианта непрерывности одометра, потому
        // что её начало лежит раньше конца предыдущей записи. Слияние, а
        // не запись блоба целиком: писателей у `extra` трое.
        // JSON СТРОКОЙ, а не картой: `mergeTripExtra(int, String)`
        // принимает уже сериализованный патч и сам его разбирает. Форма
        // `{"v":1,...}` — та же, что у фонового строителя: версия блоба
        // общая для всех писателей `extra`.
        await db.mergeTripExtra(id, '{"v":1,"joinedInProgress":true}');
        debugPrint('HAL trip: подхвачен фоновый хвост '
            '${join.start.toIso8601String()} → ${join.end.toIso8601String()}, '
            '${join.distanceKm.toStringAsFixed(1)} км, строк $n');
      }
    } catch (e) {
      // best-effort — no DB row, so history will not include this drive.
      // +218: it used to happen without a word; now the ring carries the
      // exception. Which call threw (startTrip, the tail join, the
      // stamping) is not named — only the database's own message is.
      _noteDbFailure('openHalTripRow', e);
    }
  }

  /// v0.1.89+188 — ПОСЛЕДНИЙ КЛАСТЕР ДВИЖЕНИЯ, ЕЩЁ НИКОМУ НЕ ПРИПИСАННЫЙ.
  ///
  /// Ищет ровно то, что живой старт пропустил: строки, записанные
  /// сервисом в фоне, у которых нет поездки, и последнее движение по
  /// которым было меньше [BgTripBuilder.kMotionGap] назад. Разрыв берётся
  /// у строителя, а не заводится здесь: определение «та же поездка»
  /// обязано быть одно на проект, иначе живой путь и фоновый разойдутся
  /// молча.
  ///
  /// ПОРОГА НА ДЛИНУ НЕТ, и это сознательно. У строителя он есть (0.3 км,
  /// перекат не поездка), но там решается, ЗАВОДИТЬ ЛИ поездку. Здесь она
  /// уже заводится, и решается другое — приписать ей проеханное или
  /// выбросить. Двести метров, которые строитель отбросил бы, при
  /// подхвате достаются владельцу.
  Future<_HalJoinTail?> _findJoinableTail(AppDatabase db) async {
    final now = DateTime.now();
    final rows = await db.getUnassignedHalSamples(
      after: now.subtract(_kHalJoinLookback),
      limit: 20000,
    );
    if (rows.length < 2) return null;

    // Движение = скорость > 0 ИЛИ рост одометра. То же определение, что
    // у строителя, и по той же причине: `speed` приходит по изменению.
    final motion = <DateTime>[];
    double? lastOdo;
    for (final r in rows) {
      final v = r.numericValue;
      if (v == null) continue;
      if (r.name == 'speed') {
        if (v > 0) motion.add(r.timestamp);
      } else if (r.name == 'odometer') {
        if (lastOdo != null && v > lastOdo) motion.add(r.timestamp);
        lastOdo = v;
      }
    }
    if (motion.length < 2) return null;
    motion.sort();
    final end = motion.last;
    if (now.difference(end) >= BgTripBuilder.kMotionGap) return null;
    var start = end;
    for (var i = motion.length - 1; i > 0; i--) {
      if (motion[i].difference(motion[i - 1]) >= BgTripBuilder.kMotionGap) {
        break;
      }
      start = motion[i - 1];
    }
    if (!start.isBefore(end)) return null;

    // Опорные значения кластера. Берутся из тех же строк — второго
    // источника у прошлого не существует.
    double? firstOdo;
    double? lastOdoIn;
    double? firstSoc;
    double? peakSpeed;
    double? minTemp;
    double? maxTemp;
    for (final r in rows) {
      if (r.timestamp.isBefore(start) || r.timestamp.isAfter(end)) continue;
      final v = r.numericValue;
      if (v == null) continue;
      if (r.name == 'odometer') {
        firstOdo ??= v;
        lastOdoIn = v;
      } else if (r.name == 'soc_precise') {
        firstSoc ??= v;
      } else if (r.name == 'speed') {
        if (peakSpeed == null || v > peakSpeed) peakSpeed = v;
      } else if (r.name == 'battery_temp_bigdata') {
        if (minTemp == null || v < minTemp) minTemp = v;
        if (maxTemp == null || v > maxTemp) maxTemp = v;
      }
    }
    final dist = (firstOdo != null && lastOdoIn != null && lastOdoIn > firstOdo)
        ? lastOdoIn - firstOdo
        : 0.0;
    return (
      start: start,
      end: end,
      startOdo: firstOdo,
      startSoc: firstSoc,
      distanceKm: dist,
      peakSpeedKmh: peakSpeed,
      minTempC: minTemp,
      maxTempC: maxTemp,
    );
  }

  /// Перенести найденный хвост в ЖИВЫЕ счётчики.
  ///
  /// ДИСТАНЦИЯ КЛАДЁТСЯ В СУЩЕСТВУЮЩИЙ АККУМУЛЯТОР, а не заводит второй
  /// путь. `_halTripDistAccumKm` появился в +103 ровно под «километры,
  /// проеханные до текущего якоря», и подхваченный хвост — это он и есть.
  /// Отсюда важное следствие: карточка показывает подхват СРАЗУ, и
  /// записанная при закрытии дистанция совпадает с тем, что владелец
  /// видел в дороге. Второго числа про одно и то же не заводим.
  ///
  /// Пики и температуры переносятся по той же причине: не перенеси мы их,
  /// карточка показала бы пик скорости только живой половины — то есть
  /// число, которое врёт вниз и выглядит правдоподобно.
  void _adoptJoinedTail(_HalJoinTail j) {
    _halTripStartedAt = j.start;
    // v0.2.41+240: старт SOC берётся из кластера в прошлом, остатка на тот
    // момент нет — поездка считается по SOC целиком.
    _halTripStartRemKwh = null;
    _halTripRemOff = true;
    // v0.1.93+192 — ЯКОРЯ БЕРУТСЯ ИЗ КЛАСТЕРА, А НЕ ДОСТРАИВАЮТСЯ.
    //
    // Здесь стояло `??=` с обоснованием «живой старт мог успеть
    // защёлкнуть свои якоря из свежих кадров, и они точнее прошлых».
    // ПОЛЕ ОПРОВЕРГЛО ЭТО ЗА ОДИН ЗАЕЗД. Поездка 03.08 12:09:56:
    //
    //   start_odometer в строке   6700.8   (защёлкнут живым стартом)
    //   первая строка кластера    6699.8   (настоящее начало движения)
    //   distance_km                  2.5
    //   6700.8 → 6702.3               1.5
    //
    // Строка вышла внутренне противоречивой: два числа про одну поездку.
    // Ошибка была в самом слове «точнее»: живое значение не точнее, оно
    // ПОЗЖЕ, а у поездки с отодвинутым назад началом якоря обязаны
    // соответствовать этому началу. Кластер здесь — единственный
    // источник правды, и он побеждает, когда значение у него есть.
    _halTripStartOdo = j.startOdo ?? _halTripStartOdo;
    _halTripStartSoc = j.startSoc ?? _halTripStartSoc;
    // v0.2.30+229: хвост журнала берёт старт только из soc_precise.
    if (j.startSoc != null) _halTripStartSocPrecise = true;
    if (j.distanceKm > 0) _halTripDistAccumKm += j.distanceKm;
    final ps = j.peakSpeedKmh;
    if (ps != null && (_halPeakSpeedKmh == null || ps > _halPeakSpeedKmh!)) {
      _halPeakSpeedKmh = ps;
    }
    final mn = j.minTempC;
    if (mn != null && (_halTripMinTempC == null || mn < _halTripMinTempC!)) {
      _halTripMinTempC = mn;
    }
    final mx = j.maxTempC;
    if (mx != null && (_halTripMaxTempC == null || mx > _halTripMaxTempC!)) {
      _halTripMaxTempC = mx;
    }
  }

  /// v0.1.29+91: back-fill the HAL trip row's start_soc / start_odometer once
  /// those anchors arrive (they may be null at open time). Mirrors the OBD2
  /// tracker's updateTripStartAnchors. Best-effort/async; no-op without a row.
  /// v0.2.30+229: поездки, которым починка ниже переписала энергию, —
  /// CloudSyncService.requeueTrips (проводка в main.dart).
  void Function(List<int> tripIds)? onTripsRepaired;

  /// v0.2.30+229 — ПОЧИНКА ПОЕЗДОК С ЦЕЛЫМ СТАРТОМ И ПУСТОЙ ЭНЕРГИЕЙ.
  ///
  /// Для поездок, закрытых до замены старта первым точным SOC (см. ветку
  /// в _updateHalTrip) или закрытых восстановлением раньше, чем замена
  /// успела. Условия — все сразу: энергия пуста; старт — целый SOC; первый
  /// soc_precise поездки пришёл в первые две минуты; конец — точный
  /// (дробный или равен последнему точному); точный старт выше конца.
  /// Тогда старт = первый точный, энергия = ΔSOC × ёмкость, расход,
  /// минимум и максимум — по точным замерам поездки. Разделение
  /// сбрасывается и пересчитывается к новой энергии.
  ///
  /// Без флага: проход идемпотентен (после починки энергия не пуста), а
  /// кандидатов единицы. Поездки с законно пустой энергией (заряд вырос по
  /// точному SOC) условию «точный старт выше конца» не отвечают и остаются.
  /// Поездки старше хранения hal_samples не трогаются — проверить их нечем.
  /// #462 от 07.11: 72.0 → 73.4, 0.457 kWh.
  Future<void> _repairIntegerStartSoc() async {
    final db = _diagDb;
    if (db == null) return;
    try {
      final since = await db.earliestHalSampleAt();
      if (since == null) return;
      final fixed = <int>[];
      for (final t in await db.closedTripsWithoutEnergySince(since)) {
        final s0 = t.startSoc!;
        final s1 = t.endSoc!;
        if (s0 != s0.roundToDouble()) continue;
        final pts = await db.halSignalsBetween(
            t.startedAt, t.endedAt!, const ['soc_precise']);
        if (pts.isEmpty) continue;
        if (pts.first.ts.difference(t.startedAt) > _kStartSocUpgradeWindow) {
          continue;
        }
        if (s1 == s1.roundToDouble() && pts.last.v != s1) continue;
        final p0 = pts.first.v;
        if (p0 <= s1) continue;
        final energy = (p0 - s1) * _halPackCapacityKwh / 100.0;
        var mn = p0 < s1 ? p0 : s1;
        var mx = p0 > s1 ? p0 : s1;
        for (final pt in pts) {
          if (pt.v < mn) mn = pt.v;
          if (pt.v > mx) mx = pt.v;
        }
        final dist = t.distanceKm;
        await db.repairTripStartSoc(
          t.id,
          startSoc: p0,
          energyUsedKwh: energy,
          avgConsumptionKwh100km:
              dist != null && dist >= 0.1 ? energy / dist * 100.0 : null,
          minSoc: mn,
          maxSoc: mx,
        );
        debugPrint('HAL repair: trip ${t.id} start SOC '
            '${s0.toStringAsFixed(1)} → ${p0.toStringAsFixed(1)} (precise), '
            'energy ${energy.toStringAsFixed(3)} kWh');
        fixed.add(t.id);
      }
      if (fixed.isNotEmpty) onTripsRepaired?.call(fixed);
    } catch (e) {
      debugPrint('HAL repair: start SOC pass failed: $e');
    }
  }

  Future<void> _backfillHalTripStart() async {
    final db = _diagDb;
    final id = _halTripDbId;
    if (db == null || id == null) return;
    try {
      await db.updateTripStartAnchors(
        id,
        startSoc: _halTripStartSoc,
        startOdo: _halTripStartOdo,
      );
    } catch (e) {
      // best-effort; logged since +218
      _noteDbFailure('updateTripStartAnchors', e);
    }
  }

  void _closeHalTrip({_HalStopSnapshot? asOf}) {
    // v0.1.29+91: persist the row BEFORE clearing state — finalize reads the
    // live getters/accumulators, which the resets below would wipe. The write
    // itself is async/best-effort and detached from this synchronous reset so
    // the lifecycle (and the stream) never blocks on the DB.
    // v0.1.29+101: asOf (when non-null) back-dates the end-state to the last
    // moving moment so a post-stop charge is excluded (variant A).
    _finalizeHalTripRow(asOf: asOf);
    _halTripActive = false;
    _halTripStartedAt = null;
    _halTripStartSoc = null;
    _halTripStartSocPrecise = false;
    _halTripStartRemKwh = null; // v0.2.41+240
    _halTripRemOff = false;
    _halTripStartTripA = null;
    // v0.1.29+103: clear distance accumulator / last-seen on trip close.
    _halTripDistAccumKm = 0;
    _halTripLastTripA = null;
    _halTripStartOdo = null;
    _halParkConfirmStart = null;
    _halParkedSince = null;
    _halChargeConfirmStart = null;
    _halSpeedStartConfirmStart = null; // v0.1.29+104: clear speed-start clock
    _halLastMovingSnapshot = null;
    _halLastAliveFlush = null;         // v0.1.29+106: clear watchdog clock
    _resetHalTripAggregates();
    _halTripTick?.cancel();
    _halTripTick = null;
    _halTripDbId = null;
    // v0.2.34+233: суммы ушли в итоговую запись (_finalizeHalTripRow выше).
    _eventEnergy = null;
    _eventEnergyPersistClock
      ..stop()
      ..reset();
  }

  /// v0.1.29+106: snapshot of every HAL-trip aggregate, taken at one instant
  /// from the live getters/accumulators. Shared by the watchdog flush
  /// (touchTripAlive) and the final write (_finalizeHalTripRow) so both derive
  /// the SAME numbers — a watchdog snapshot then equals what a clean close
  /// would have written, and orphan recovery just stamps endedAt onto a row
  /// that already holds correct aggregates (no recompute, no fabrication).
  /// All fields nullable: anything HAL doesn't know stays null (honest).
  ///
  /// `asOf` (charge-onset close): when supplied, end SOC/odometer come from the
  /// last moving moment, not the live charging values — otherwise the charge
  /// inflates end_soc (the #45 bug: ended 4% but recorded 18%). Distance/energy
  /// derive from trip_a / start-SOC deltas captured while driving, so they stay
  /// correct; only the absolute end anchors need the back-date.
  _HalTripAgg _collectHalTripAggregates({_HalStopSnapshot? asOf}) {
    // v0.2.35+234: рекуперация поездки — в батарею по событиям, если суммы
    // покрывают поездку (то же правило, что у раскладки); иначе — прежний
    // счёт по секундным тикам мощности батареи.
    final ev = _eventEnergyAt(asOf);
    final start = _halTripStartedAt;
    final evRegen = ev != null &&
            start != null &&
            eventSumsCoverTrip(ev, start, asOf?.at ?? DateTime.now())
        ? ev.batteryRegenKwh
        : null;
    return (
      endSoc: asOf?.soc ?? halSocForTrip,
      // v0.1.48+147 (K5): third link — last-good odometer. Field case id93
      // (17.07 19:47): park-confirm fired ~11 min after the car stopped,
      // the odometer stream had slept, the 90 s hold had expired → endOdo
      // wrote NULL and 45 km vanished from the stats. The odometer is
      // monotonic and FROZEN while parked, so the last-good value from the
      // final moving moment IS the end anchor — this is recall of a true
      // reading, not fabrication.
      endOdo: asOf?.odometerKm ??
          _heldValue('odometer', _coreHold) ??
          _lastGood['odometer']?.value,
      distanceKm: halTripDistanceKm, // Δ trip_a (live display delta)
      energyKwh: halTripEnergyUsedKwh, // ΔSOC × capacity (EMA)
      consumption: halTripAvgConsumptionKwh100km,
      peakSpeed: _halPeakSpeedKmh,
      avgMoving: halTripCurrentAvgMovingKmh,
      // movingSeconds = seconds spent MOVING (speed > 1 km/h), NOT the full
      // trip duration — _halSpeedSamples is one increment per 1 s moving tick,
      // mirroring the OBD2 tracker's _tripMovingMs ~/ 1000. Trip duration is
      // derived by the UI from endedAt − startedAt, so it must NOT be written
      // here (writing full duration would show "[whole trip] / —" for the
      // moving/idle split, which is wrong).
      movingSecs: _halSpeedSamples > 0 ? _halSpeedSamples : null,
      idleSecs: _halIdleSeconds > 0 ? _halIdleSeconds : null,
      regenKwh: evRegen ?? (_halRegenEnergyKwh > 0 ? _halRegenEnergyKwh : null),
      minTemp: _halTripMinTempC,
      maxTemp: _halTripMaxTempC,
      maxSpread: _halTripMaxCellSpreadMv,
      minSoc: _halTripMinSoc,
      maxSoc: _halTripMaxSoc,
      peakPower: _halTripPeakPowerKw,
      peakRegen: _halTripPeakRegenKw,
    );
  }

  /// v0.1.29+91: write the HAL trip's final aggregates to its Trips row via
  /// db.endTrip — the SAME call the OBD2 tracker uses. Snapshots every value
  /// it needs synchronously (BEFORE _closeHalTrip's resets run), then fires
  /// the async write. No-op when there is no DB row (open failed / no DB).
  /// Any present field is written; anything the HAL tracker doesn't know
  /// stays null (honest — no fabricated values), exactly like an orphan
  /// recovery on the OBD2 side.
  void _finalizeHalTripRow({_HalStopSnapshot? asOf}) {
    final db = _diagDb;
    final id = _halTripDbId;
    if (db == null || id == null) return;
    // v0.1.29+106: collect the aggregate snapshot through the SHARED collector
    // so the watchdog flush (touchTripAlive) and this final write derive every
    // field identically — a recovered orphan then carries exactly what a clean
    // close would have. See _collectHalTripAggregates for the per-field notes.
    final a = _collectHalTripAggregates(asOf: asOf);
    // v0.2.34+233: итоговые событийные суммы ложатся в extra ДО endTrip.
    // Служба разделения берёт поездку в расчёт, как только у неё появился
    // endedAt, и читает суммы из extra: в обратном порядке она посчитала бы
    // по hal_samples. Закрытие по началу зарядки (asOf) — суммы последнего
    // движения; если их нет, суммы не пишутся (минутные остаются).
    final ev = _eventEnergyAt(asOf);
    // v0.2.41+240: источник «потрачено» и та же величина по SOC — для
    // сверки по экспорту; ключи короткие, extra заменяется на сервере целиком.
    final s0 = _halTripStartSoc;
    final s1 = asOf?.soc ?? halSocForTrip;
    final eSrc = jsonEncode({
      'v': 1,
      'esrc': _halTripStartRemKwh != null ? 'rem' : 'soc',
      if (_halTripStartRemKwh != null) 'rem0': _halTripStartRemKwh,
      if (s0 != null && s1 != null && s0 > s1)
        'e_soc': ((s0 - s1) * _halPackCapacityKwh / 100.0 * 1000).round() /
            1000,
    });
    // Fire-and-forget; a DB error must never disturb the stream/lifecycle.
    (ev == null ? Future<void>.value() : _queueEventEnergyWrite(db, id, ev))
        .then((_) => db.mergeTripExtra(id, eSrc))
        .then((_) => _addTripBattery(db, id))
        .then((_) => db.endTrip(
          id,
          endSoc: a.endSoc,
          endOdo: a.endOdo,
          distanceKm: a.distanceKm,
          energyUsedKwh: a.energyKwh,
          avgConsumptionKwh100km: a.consumption,
          minBatteryTempC: a.minTemp,
          maxBatteryTempC: a.maxTemp,
          maxCellSpreadMv: a.maxSpread,
          minSoc: a.minSoc,
          maxSoc: a.maxSoc,
          peakSpeedKmh: a.peakSpeed,
          peakPowerKw: a.peakPower,
          peakRegenKw: a.peakRegen,
          avgMovingSpeedKmh: a.avgMoving,
          movingSeconds: a.movingSecs,
          // v0.1.29+98: OBD2-parity fields — idle time and regen energy.
          idleSeconds: a.idleSecs,
          regenEnergyKwh: a.regenKwh,
          // v0.1.29+101: back-date the end time when closing because a charge
          // began (asOf = the stop). Null asOf → endTrip defaults to now, the
          // normal clean/park close.
          endedAt: asOf?.at,
        ))
        // v0.1.29+93: freeze the speed-distribution histogram onto the row
        // from this trip's hal_samples speed series, so the chart renders in
        // history AND survives a DB wipe + cloud restore (mirrors the OBD2
        // endTrip path, which writes extra inline). Computed here because the
        // hal_samples read is async and can't be done at the synchronous
        // snapshot point above. Best-effort; null (no HAL speed samples)
        // leaves extra untouched.
        .then((_) => db.computeHalSpeedHistogramJson(id))
        .then((extraJson) => db.updateTripExtra(id, extraJson))
        // v0.1.29+98: backfill sample_count from the hal_samples row count
        // for this trip. OBD2 increments sample_count per inserted sample; the
        // HAL per-sample stream lives in hal_samples, so the equivalent count
        // is read here (async, like the histogram) and written to the row.
        // Without this, HAL trips showed sample_count = 0 in history despite
        // thousands of hal_samples.
        .then((_) => db.countHalSamplesForTrip(id))
        .then((n) => db.updateTripSampleCount(id, n))
        .then((_) => refreshTotalDriveEnergy())
        .catchError((Object err) {
      _noteDbFailure('closeHalTrip', err);
    });
  }

  /// v0.2.55+254: код батареи из потока и кусок `extra` с датой выпуска и
  /// типом для телефона. Разбирает и хранит BatteryCodeService, ставит
  /// main.dart.
  void Function(String raw)? onBatteryCode;
  Future<String?> Function()? tripBatteryPatch;

  /// Не дольше трёх секунд: закрытие поездки его не ждёт вечно.
  Future<void> _addTripBattery(AppDatabase db, int id) async {
    final read = tripBatteryPatch;
    if (read == null) return;
    try {
      final patch = await read().timeout(const Duration(seconds: 3));
      if (patch != null) await db.mergeTripExtra(id, patch);
    } catch (e) {
      debugPrint('BatteryCode: trip #$id without it — $e');
    }
  }

  /// v0.2.35+234: суммы на момент закрытия — одно место для итоговой
  /// записи и для агрегатов поездки. Закрытие по началу зарядки (asOf) —
  /// суммы последнего движения.
  EventEnergySums? _eventEnergyAt(_HalStopSnapshot? asOf) =>
      asOf != null ? asOf.eventEnergy : _eventEnergy?.snapshot();

  /// v0.2.42+241: суммы открытой поездки [tripId] на этот момент — для
  /// живой строки разделения (EnergySplitService.liveSums). null — поездка
  /// не та или счёта нет.
  EventEnergySums? liveEventSums(int tripId) =>
      _halTripDbId == tripId ? _eventEnergy?.snapshot() : null;

  /// v0.2.36+235 — ПОЛЕ FIREHOSE ИЗ ЖИВОГО ПОТОКА. Подтверждённое: в
  /// hal_samples не чаще [_kFirehoseSampleEvery], в сверку и счётчики
  /// поездки. Кандидат: в hal_samples каждое пришедшее — Kotlin уже отдаёт
  /// его не чаще раза в 5 с на имя; в сверку, счётчики и `_latest` не идёт
  /// (сырое значение, не физика).
  /// v0.2.37+236: подтверждённые поля с потребителями (экран зарядки,
  /// атлас, «залито») идут в `_latest` через [_consumeFirehose]; остальные
  /// подтверждённые — по-прежнему нет. Поля-состояния ([_fhStateNames])
  /// пишутся в hal_samples на смену значения и раз в минуту, а не раз в
  /// секунду: значение меняется редко, а пять новых полей по строке в
  /// секунду удвоили бы поток строк firehose.
  void _onFirehoseField(HalEvent e) {
    final v = e.value;
    if (v == null) return;
    final d = v.toDouble();
    if (e.firehose == HalEvent.firehoseConfirmed) {
      if (_fhStateNames.contains(e.name)) {
        final changed = _fhStateLast[e.name] != d;
        _fhStateLast[e.name] = d;
        _logHalDiag(e, d,
            every: changed ? Duration.zero : _kFirehoseStateEvery);
      } else {
        _logHalDiag(e, d, every: _kFirehoseSampleEvery);
      }
      _feedFirehose(e, d);
      _consumeFirehose(e.name, d);
      // v0.2.39+238: остаток 0x2EE — «запасено за стоянку».
      if (e.name == 'gb_remaining_energy_kwh') _feedStoredEnergy(d);
    } else {
      _logHalDiag(e, d, every: Duration.zero);
      // v0.2.44+243: байт 0 кадра 0x2EB — в правило «закончена».
      if (e.name == 'fh_charging_ctrl_byte0') {
        _ctrlByte0 = d;
        _ctrlByte0AtMs = _halDiagClock.elapsedMilliseconds;
        _trackChargeStage();
      }
    }
  }

  /// v0.2.35+234: поле firehose — сверка контрольных полей с HAL (обе
  /// стороны приходят сюда же) и первое/последнее значение счётчиков за
  /// поездку. Смена состояния сверки — строка в app_log и в суммы поездки.
  /// v0.2.36+235: зовут две ветки `_onEvent` до фильтра `_range` —
  /// подтверждённые поля firehose и HAL-сторона пар.
  void _feedFirehose(HalEvent e, double v) {
    if (_firehoseCheck.feed(e.name, v, e.ts)) {
      final st = _firehoseCheck.state;
      debugPrint(st == FirehoseCheck.mismatch
          ? 'Firehose: control fields DIVERGE from HAL '
              '(${_firehoseCheck.lastDetail}) — firehose values untrusted '
              'until the next trip'
          : 'Firehose: control fields match HAL — firehose values trusted');
      _eventEnergy?.firehoseStatus = st;
      // v0.2.37+236: недостоверный firehose не кормит экран и атлас.
      if (st == FirehoseCheck.mismatch) {
        _dropFirehoseConsumed();
        // v0.2.41+240: «потрачено» поездки — по SOC целиком, с её старта:
        // смешивать остаток до расхождения и SOC после нельзя.
        if (_halTripActive && _halTripStartRemKwh != null) {
          debugPrint('HAL trip: energy back to SOC (firehose untrusted)');
          _halTripStartRemKwh = null;
          _halEnergyEma = null;
        }
        _halTripRemOff = true;
      }
    }
    _eventEnergy?.addFirehose(e.name, v);
  }

  /// v0.2.34+233: запись событийных сумм в extra — в очередь за прежними.
  /// Ошибка записи не останавливает очередь и закрытие поездки.
  Future<void> _queueEventEnergyWrite(
      AppDatabase db, int tripId, EventEnergySums sums) {
    final next = _eventEnergyWrites
        .then((_) => db.mergeTripExtra(tripId, sums.toExtraPatch()))
        .catchError((Object e) {
      _noteDbFailure('eventEnergy', e);
    });
    _eventEnergyWrites = next;
    return next;
  }

  /// v0.2.34+233: событие сигнала счёта → в суммы открытой поездки; раз в
  /// [_kEventEnergyPersist] — суммы в extra (переживают смерть процесса:
  /// восстановление сироты закроет поездку с ними). Время — метка HAL.
  void _feedEventEnergy(HalEvent e, double v) {
    final acc = _eventEnergy;
    if (acc == null) return;
    acc.add(e.name, v, e.ts);
    // v0.2.39+238: буфер сырых событий и его сброс на шумовой минуте.
    _energyRing.add(e.ts, e.name, v);
    _maybeDumpEnergyRing(acc);
    final db = _diagDb;
    final id = _halTripDbId;
    if (db == null ||
        id == null ||
        _eventEnergyPersistClock.elapsed < _kEventEnergyPersist) {
      return;
    }
    _eventEnergyPersistClock
      ..reset()
      ..start();
    unawaited(_queueEventEnergyWrite(db, id, acc.snapshot()));
  }

  /// v0.2.39+238: последние 90 с токов и напряжения поездки.
  final EnergyEventRing _energyRing = EnergyEventRing();

  /// Сброс буфера уже был в этой поездке.
  bool _energyDumpDone = false;

  /// Первая закрытая шумовая минута поездки (ниже −0.5 кВт) — буфер в
  /// файл экспорта, один раз за поездку.
  void _maybeDumpEnergyRing(EventEnergyAccumulator acc) {
    if (_energyDumpDone || acc.closedNoiseMinutes == 0) return;
    _energyDumpDone = true;
    final start = _halTripStartedAt;
    final minute = acc.lastNoiseMinute;
    final kw = acc.lastNoiseKw;
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp = start == null
        ? '${acc.startMs}'
        : '${start.year}${two(start.month)}${two(start.day)}-'
            '${two(start.hour)}${two(start.minute)}${two(start.second)}';
    final fileName = 'dump_${stamp}_m${minute ?? '-'}.csv';
    final rows = _energyRing.length;
    final text = _energyRing.toCsv('# trip=${_halTripDbId ?? '-'} '
        'started=${start?.toIso8601String() ?? '-'} minute=${minute ?? '-'} '
        'kw=${kw?.toStringAsFixed(3) ?? '-'} start_ms=${acc.startMs} '
        'span_ms=${EnergyEventRing.spanMs}');
    EnergyDumpStore.write(fileName, text).then((_) {
      debugPrint('EnergySplit: noise minute ${minute ?? '-'} '
          '(${kw?.toStringAsFixed(2) ?? '-'} kW) — $rows raw events dumped '
          'to ${EnergyDumpStore.dirName}/$fileName');
    }).catchError((Object e) {
      debugPrint('EnergySplit: raw events dump failed — $e');
    });
  }

  void _resetHalTripAggregates() {
    _halPeakSpeedKmh = null;
    _halSpeedSum = 0;
    _halSpeedSamples = 0;
    _halEnergyEma = null;
    // v0.1.29+91: min/max accumulators for the persisted row.
    _halTripMinTempC = null;
    _halTripMaxTempC = null;
    _halTripMaxCellSpreadMv = null;
    _halTripMinSoc = null;
    _halTripMaxSoc = null;
    _halTripPeakPowerKw = null;
    _halTripPeakRegenKw = null;
    // v0.1.29+98: reset the idle/regen accumulators for the new trip.
    _halIdleSeconds = 0;
    _halRegenEnergyKwh = 0;
  }

  // ── v0.1.29+105: HAL coulomb-counted SOH charge-state machine (Вариант A)
  //
  // Called every frame from _onEvent, INDEPENDENT of the trip machine. Mirrors
  // the UDS integral in connection.dart (_maintainChargingHistory +
  // _finalizeSohEstimate) but sources both the charge detection and the
  // current from HAL, so it works in halOnly with no dongle. Charge detection
  // reuses the +101 discriminator: stationary (speed ≈ 0) AND charge-level
  // current (pack_current < _kHalChargeCurrentA), held for _kHalChargeConfirm
  // — that rejects mid-drive regen (always moving) and brief glitches.
  //
  // Integration runs ∫|pack_current|·dt (Ah) every frame once a session is
  // confirmed. Coverage = liveSec / totalSec (a frame with no pack_current
  // contributes 0 Ah but still counts time, lowering coverage); a session
  // with too many gaps is discarded. On the charge→idle edge the session is
  // finalized (ΔSOC + coverage gates) and, if valid, written to id=2.
  void _updateHalCharge() {
    final now = DateTime.now();
    // v0.1.44+143: track the charge_energy_kwh counter BEFORE the ownership
    // gate (cheap; avoids a stale anchor producing a phantom "rise" when
    // ownership returns after a dongle interval). Detection itself is only
    // consumed inside the owned path below.
    _trackChargeEnergy(now);
    // v0.1.46+145 (K2): opportunistic series-count latch — same cheap
    // pre-ownership spot as the counter tracker, for the same reason: it
    // must run while the V+cells overlap exists (driving / charge onset),
    // not only when the owned path is active.
    _maybeLatchSeriesCells();
    // v0.1.29+116: gate on OWNERSHIP (halOwnsTrip = stream live AND no
    // dongle), not display (halDriveActive) — the exact +106 rule the trip
    // machine already follows. The old halDriveActive gate additionally
    // required mode == halOnly; today init() migrates 'auto' to halOnly so
    // the practical gap is small, but the two machines must not diverge:
    // with a dongle the UDS integral in connection.dart owns SOH (id=1) and
    // this machine stands down; without one HAL owns it (id=2) in ANY mode.
    // If we were mid-session and ownership is lost (dongle plugged in, or
    // the stream died), finalize what we have (the gates will discard a
    // too-short one) and reset.
    if (!halOwnsTrip) {
      if (_halSohSessionAnchored) {
        if (_halSohCharging) _finalizeHalSohEstimate();
        _resetHalSohSession();
      }
      // v0.2.13+212: владение потеряно — мы перестали смотреть, и право
      // сказать «с втычки» теряется вместе с наблюдением. Следующий якорь
      // будет честно помечен как «с начала наблюдения». Осторожно в
      // сторону правды: хуже подписать точную сессию скромнее, чем выдать
      // подобранную посередине за полную.
      _halSawIdleBeforeCharge = false;
      return;
    }

    final sp = halSpeedKmh;
    final pi = halValue('pack_current');
    final stationary = sp == null || sp <= _halMovingKmh;
    final chargingLevel = pi != null && pi < _kHalChargeCurrentA;
    // v0.1.44+143: AC path — a recent charge_energy_kwh rise is charging
    // evidence the current threshold can't see (~−8 A single-phase AC).
    // OR with the current detect, NEVER instead (spec +143; Alex: live
    // from day one). The existing 20 s debounce below applies to BOTH
    // paths unchanged.
    final energyRising = _halEnergyRising(now);
    final chargingNow = stationary && (chargingLevel || energyRising);

    if (chargingNow) {
      // v0.2.17+216: зарядка вернулась внутри льготного окна — сессия та же,
      // якорь и суммы живут дальше. Запись в журнал, чтобы по экспорту
      // было видно склеивание, а не гадать по «старт N %».
      if (_halChargePausedAt != null) {
        final pausedSec = now.difference(_halChargePausedAt!).inSeconds;
        _halChargePausedAt = null;
        if (_halSohSessionAnchored) {
          debugPrint('hal charge resume: paused=${pausedSec}s'
              ' anchor kept, counter='
              '${halValue('charge_energy_kwh')?.toStringAsFixed(2) ?? '—'}');
        }
      }
      // Anchor on the FIRST charge-level frame so the start SOC and the
      // integral both begin at plug-in, not 20 s later. _halSohChargeConfirm
      // then gates VALIDITY (a brief glitch that doesn't last the debounce is
      // discarded on the next non-charging frame before it ever counts).
      //
      // v0.1.29+116: the anchor now WAITS for a live SOC. pack_current flows
      // within ~a second of stream start, but SOC can take up to ~30 s
      // (soc_precise) — the same lag the trip machine documents. Anchoring
      // with a null SOC latched _halSohStartSoc = null PERMANENTLY, and
      // _finalizeHalSohEstimate then silently discarded the whole session —
      // exactly what killed the 3 Jul field run (app restarted mid-charge,
      // 26→68% DC session, no SOH). Deferring the anchor keeps Ah and ΔSOC
      // starting at the SAME instant, so the estimate stays unbiased; the
      // few seconds of charge lost before SOC arrives shrink the window,
      // never skew it.
      if (!_halSohSessionAnchored) {
        final anchorSoc = halSocForTrip;
        if (anchorSoc == null) return; // SOC not up yet — retry next frame
        _halSohSessionAnchored = true;
        _halSohChargeConfirmStart = now;
        _halSohStartedAt = now;
        _halSohStartSoc = anchorSoc;
        // v0.2.13+212: снимок знания ровно на якоре — решение принимает
        // тот, кто ставит якорь, экран только показывает.
        _halChargeSessionFromStart = _halSawIdleBeforeCharge;
        // +210: новая сессия — новая история графиков.
        _halChargeHist.clear();
        _halChargeHistLastAt = null;
        _halSohChargeAhAccum = 0.0;
        _halSohLastIntegrationAt = now; // seed only; first dt next frame
        _halSohCoverageLiveSec = 0.0;
        _halSohCoverageTotalSec = 0.0;
        // v0.1.44+143: latch the monotonic counter at the anchor — the
        // per-session energy delta is counter(now) − this (diag cross-check
        // against both the ΔSOC path and the Ah integral); plus the diag
        // line that names WHICH detector anchored (post-+86 rule: the first
        // AC session is confirmed via export/diag before trusting the path).
        _halSohStartChargeEnergy = halValue('charge_energy_kwh');
        debugPrint('hal charge anchor: src='
            '${chargingLevel ? (energyRising ? 'both' : 'current') : 'energy'}'
            ' soc=${anchorSoc.toStringAsFixed(1)}'
            // v0.2.13+212: след для полевой проверки. Экран показывает
            // подпись сумм, но по одному скриншоту не понять, ПОЧЕМУ она
            // такая. Здесь видно решение прямо на якоре.
            ' fromStart=$_halChargeSessionFromStart'
            ' counter=${_halSohStartChargeEnergy?.toStringAsFixed(2) ?? '—'}');
        return;
      }

      // Promote anchored → confirmed once the debounce has elapsed. This flag
      // only marks that the session is now trusted; integration has been
      // running since the anchor frame regardless.
      if (!_halSohCharging &&
          _halSohChargeConfirmStart != null &&
          now.difference(_halSohChargeConfirmStart!) >= _kHalChargeConfirm) {
        _halSohCharging = true;
        // v0.1.44+143 diag: detect source + dE/dt + counter at confirm.
        debugPrint('hal charge confirmed: src='
            '${chargingLevel ? (energyRising ? 'both' : 'current') : 'energy'}'
            ' dE/dt=${_halChargeEnergyRiseRateKw.toStringAsFixed(2)} kW'
            ' counter='
            '${halValue('charge_energy_kwh')?.toStringAsFixed(2) ?? '—'} kWh');
      }

      // Integrate ∫|I|·dt every frame from the anchor onward.
      if (_halSohLastIntegrationAt != null) {
        final dtSec =
            now.difference(_halSohLastIntegrationAt!).inMilliseconds / 1000.0;
        // Guard clock weirdness / suspends: ignore non-positive or > 30 s gaps
        // (same bound as the UDS integral — a long gap isn't trustworthy to
        // interpolate across).
        if (dtSec > 0 && dtSec <= 30.0) {
          _halSohCoverageTotalSec += dtSec;
          _maybeSampleChargeHistory(now);
          // pi is guaranteed non-null here (chargingLevel), but re-read defen-
          // sively in case a frame without it slips through a future edit.
          final i = halValue('pack_current');
          if (i != null) {
            _halSohChargeAhAccum += i.abs() * dtSec / 3600.0;
            _halSohCoverageLiveSec += dtSec;
          }
        }
      }
      _halSohLastIntegrationAt = now;

      // v0.1.29+116: crash-safe snapshot. Once the session is CONFIRMED,
      // persist its running state every _kHalSohPersistEvery so a process
      // death (ignition off / car locked mid- or right after a charge — the
      // realistic DC flow) loses at most the last 30 s of the window instead
      // of the whole session. Consumed by _recoverPendingSohSession() on the
      // next init(); cleared on any clean finalize/reset. Anchored-but-not-
      // confirmed sessions are never persisted — a glitch must not survive
      // a restart.
      if (_halSohCharging &&
          (_halSohLastPersistAt == null ||
              now.difference(_halSohLastPersistAt!) >=
                  _kHalSohPersistEvery)) {
        _halSohLastPersistAt = now;
        unawaited(_persistPendingSohSession());
      }
    } else {
      // v0.2.13+212: кадр «не заряжаемся» увиден при живом владении —
      // следующий якорь совпадёт с настоящей втычкой.
      _halSawIdleBeforeCharge = true;
      // Not charging this frame. If a session was anchored, the charge has
      // ended (unplugged / driving away). Finalize only if it ever confirmed
      // past the debounce; either way reset so the next charge starts clean.
      // A glitch that anchored but never confirmed is dropped silently.
      if (_halSohSessionAnchored) {
        // v0.2.17+216: не закрывать сессию первым же кадром без зарядки.
        // Сюда попадаем уже ПОСЛЕ того, как детектор молчал 180 с; пауза
        // короче _kHalChargeReplugGrace сверх этого — перетык или пауза
        // зарядника, якорь остаётся. Экран при этом честен сам по себе:
        // halChargingActive уже погас по ритму счётчика, от якоря он не
        // зависит. Дольше окна — настоящий конец.
        _halChargePausedAt ??= now;
        if (now.difference(_halChargePausedAt!) < _kHalChargeReplugGrace) {
          return;
        }
        _halChargePausedAt = null;
        // v0.1.44+143 diag: session end with the counter delta from the
        // anchor — an independent third figure next to the Ah integral and
        // the ΔSOC path for the first-AC export cross-check.
        final eNow = halValue('charge_energy_kwh');
        final eDelta = (eNow != null && _halSohStartChargeEnergy != null)
            ? eNow - _halSohStartChargeEnergy!
            : null;
        debugPrint('hal charge session end:'
            ' ah=${_halSohChargeAhAccum.toStringAsFixed(2)}'
            ' counterΔ=${eDelta?.toStringAsFixed(2) ?? '—'} kWh'
            ' confirmed=$_halSohCharging');
        if (_halSohCharging) _finalizeHalSohEstimate();
        _resetHalSohSession();
      }
    }
  }

  // ── v0.1.44+143: charge_energy_kwh derivative tracker (AC detect) ──
  //
  // The counter is a monotonic lifetime kWh total (recon p084) that never
  // resets between sessions — so "charging" is inferred ONLY from a rise
  // observed within _kHalEnergyRiseWindow, never from the level. On slow
  // AC the LSBs land sparsely (~0.01 kWh every tens of seconds at 3.5 kW),
  // hence the generous window; it also sets the session-end latency once
  // the counter stops rising. Rise instants and the dE/dt across the last
  // increment are kept for the diag lines the +143 spec requires.
  void _trackChargeEnergy(DateTime now) {
    final e = halValue('charge_energy_kwh');
    if (e == null) return;
    final last = _halChargeEnergyLast;
    if (last == null) {
      _halChargeEnergyLast = e;
      _halChargeEnergyLastAt = now;
      return;
    }
    if (e > last + _kHalEnergyRiseEpsKwh) {
      final wasRising = _halEnergyRising(now);
      final dtH = _halChargeEnergyLastAt == null
          ? null
          : now.difference(_halChargeEnergyLastAt!).inMilliseconds / 3.6e6;
      if (dtH != null && dtH > 0) {
        _halChargeEnergyRiseRateKw = (e - last) / dtH;
      }
      _halChargeEnergyRiseAt = now;
      _halChargeEnergyLast = e;
      _halChargeEnergyLastAt = now;
      // Diag: log the rise onset immediately, then at most once per 60 s.
      if (!wasRising ||
          _halChargeEnergyRiseLogAt == null ||
          now.difference(_halChargeEnergyRiseLogAt!) >=
              const Duration(seconds: 60)) {
        _halChargeEnergyRiseLogAt = now;
        debugPrint('charge_energy rising: ${e.toStringAsFixed(2)} kWh '
            '(dE/dt ≈ ${_halChargeEnergyRiseRateKw.toStringAsFixed(2)} kW)');
      }
    } else if (e < last - 0.5) {
      // The counter went BACKWARDS by a non-trivial amount. v0.2.16+215:
      // это ШТАТНО, а не мусор — счётчик посессионный и обнуляется при
      // перетыке (05.09 20:39:29: 4.353 → 0.000 вслед за пистолетом
      // 1 → 2). Переякориваемся молча. Sub-eps jitter and equal values
      // leave the anchor alone so a slow counter still registers a rise
      // the moment the next LSB lands (the dt then spans the true
      // inter-increment interval → honest dE/dt).
      _halChargeEnergyLast = e;
      _halChargeEnergyLastAt = now;
    }
  }

  /// True while a charge_energy_kwh increase was observed within the rise
  /// window — the AC-charging evidence (OR'd with the current detect).
  bool _halEnergyRising(DateTime now) =>
      _halChargeEnergyRiseAt != null &&
      now.difference(_halChargeEnergyRiseAt!) <= _kHalEnergyRiseWindow;

  /// Compute + persist the HAL SOH from the just-finished charge session, to
  /// soh_estimates id=2 (source 'hal'). Discards the session unless the SOC
  /// span and current-coverage gates both pass. Mirrors
  /// ConnectionService._finalizeSohEstimate exactly, but on HAL data.
  void _finalizeHalSohEstimate() {
    // v0.2.3+202: оба выхода ниже были молчаливыми. Сюда попадают
    // сессии, у которых не оказалось заряда на одном из концов, — и
    // снаружи это неотличимо от «зарядки не было вовсе». Отдельная
    // причина, отдельная запись.
    final startSoc = _halSohStartSoc;
    if (startSoc == null) {
      unawaited(AutostartArm.write(
          'soh-drop: нет заряда на начало сессии, считать не из чего'));
      return;
    }
    final curSoc = halSocForTrip;
    if (curSoc == null) {
      unawaited(AutostartArm.write('soh-drop: нет текущего заряда на конец '
          'сессии, начало было ${startSoc.toStringAsFixed(1)}%'));
      return;
    }
    _storeHalSohIfValid(
      startSoc: startSoc,
      endSoc: curSoc,
      chargeAh: _halSohChargeAhAccum,
      liveSec: _halSohCoverageLiveSec,
      totalSec: _halSohCoverageTotalSec,
    );
  }

  /// v0.1.29+116: the gate + store half of the old _finalizeHalSohEstimate,
  /// split out so the crash-recovery path (_recoverPendingSohSession) runs
  /// the EXACT same ΔSOC / coverage / sanity gates and the same id=2 write
  /// as a live finalize — one rule set, two entry points.
  /// v0.2.3+202: имя первого непрошедшего условия, для записи в журнал.
  ///
  /// Порядок проверок здесь тот же, что в булевом выражении gatesPass
  /// ниже, и это не совпадение: если порядок разойдётся, журнал начнёт
  /// называть не то условие, из-за которого сессия отброшена. Менять
  /// одно без другого нельзя.
  static String _halSohFailedGateName({
    required double deltaSocPct,
    required double chargeAh,
    required double liveSec,
    required double totalSec,
  }) {
    if (deltaSocPct < _kHalSohMinDeltaSocPct) return 'охват';
    if (totalSec <= 0) return 'нет отсчётов времени';
    if ((liveSec / totalSec) < _kHalSohMinCoverage) return 'покрытие';
    if (chargeAh <= 0) return 'не набрано ампер-часов';
    return 'ничего';
  }

  void _storeHalSohIfValid({
    required double startSoc,
    required double endSoc,
    required double chargeAh,
    required double liveSec,
    required double totalSec,
  }) {
    final deltaSocPct = endSoc - startSoc;
    // v0.1.29+119: gate failures now clear the pending snapshot EXPLICITLY
    // (it used to happen in _resetHalSohSession) — a discarded session is
    // void and must not resurrect at the next startup. The single valid
    // path below, in contrast, keeps the snapshot alive until the DB write
    // is CONFIRMED.
    final bool gatesPass = deltaSocPct >= _kHalSohMinDeltaSocPct &&
        totalSec > 0 &&
        (liveSec / totalSec) >= _kHalSohMinCoverage &&
        chargeAh > 0;
    if (!gatesPass) {
      // ── ОТБРОШЕННАЯ СЕССИЯ ОБЯЗАНА СЕБЯ ОБЪЯСНИТЬ. v0.2.3+202 ──
      //
      // Здесь стояла молчаливая очистка заготовки. Владелец собирается
      // зарядиться на медленной станции и сравнить результат; без этой
      // записи опыт нечем интерпретировать — сессия просто исчезнет, и
      // останется гадать, порог по охвату не прошёл или покрытие.
      //
      // Предупреждение по расчёту: 40 % на 2 кВт это около тринадцати
      // часов, а условие покрытия 90 % почти наверняка не пройдёт —
      // самая длинная медленная сессия в данных 64 минуты. Тогда в
      // журнале будет видно именно «покрытие», а не «охват».
      // Покрытие считаем ДО записи. Тернарный оператор внутри
      // подстановки со своим строковым литералом внутри внешнего
      // литерала — законный Dart, но проверить это может только
      // компилятор, а его в песочнице нет. Одна лишняя строка дешевле
      // упавшей сборки.
      final String coverStr = totalSec > 0
          ? (liveSec / totalSec * 100).toStringAsFixed(0)
          : '—';
      final String failedGate = _halSohFailedGateName(
        deltaSocPct: deltaSocPct,
        chargeAh: chargeAh,
        liveSec: liveSec,
        totalSec: totalSec,
      );
      unawaited(AutostartArm.write('soh-drop: '
          'охват ${deltaSocPct.toStringAsFixed(1)}% '
          'из ${_kHalSohMinDeltaSocPct.toStringAsFixed(0)}% · '
          'покрытие $coverStr% '
          'из ${(_kHalSohMinCoverage * 100).toStringAsFixed(0)}% · '
          'набрано ${chargeAh.toStringAsFixed(1)} А·ч · '
          'не прошло: $failedGate'));
      unawaited(_clearPendingSohSession());
      return;
    }
    final fullAh = chargeAh / (deltaSocPct / 100.0);
    final sohPct = fullAh / _halSohPackCapacityAh * 100.0;
    // Sanity clamp — outside this band means a bad session, so drop it.
    if (sohPct < 50.0 || sohPct > 110.0) {
      // v0.2.3+202: и этот выход тоже был молчаливым. Сессия прошла все
      // условия, но результат вышел за коридор правдоподобия 50…110 % —
      // значит счёт ампер-часов или заряд на концах врут. Число надо
      // видеть: без него отличить «сессии не было» от «сессия дала 140 %»
      // нечем.
      unawaited(AutostartArm.write('soh-drop: '
          'расчёт ${sohPct.toStringAsFixed(1)}% вне коридора 50…110% · '
          'охват ${deltaSocPct.toStringAsFixed(1)}% · '
          'набрано ${chargeAh.toStringAsFixed(1)} А·ч'));
      unawaited(_clearPendingSohSession());
      return;
    }
    _halSohAhPctCached = sohPct;
    final db = _diagDb;
    if (db == null) {
      // No DB this run: the RAM cache is all we have. Keep the pending
      // snapshot — next-startup recovery is then the only persistence path.
      notifyListeners();
      return;
    }
    // v0.1.29+119 (BZ3 field bug, "SOH сбрасывается на старый"): the +116..
    // +118 code fired this upsert unawaited AND _resetHalSohSession cleared
    // the crash snapshot immediately after. Ignition-off in that window
    // (charge just ended → driver leaves → head unit killed) lost BOTH the
    // write and the safety net, so the next run hydrated the OLD id=2 row.
    // Order guarantee now: upsert first, snapshot cleared only after the
    // write lands; if the write never completes, the snapshot survives and
    // _recoverPendingSohSession recomputes the same estimate at next init.
    unawaited(() async {
      // v0.1.43+142 §2: one stamp for the upsert, the history append and
      // the subtitle cache — the three surfaces must agree on the session
      // time (the UDS path already shares its `now` the same way).
      final computedAt = DateTime.now();
      try {
        await db.upsertSohEstimate(
          sohAhPct: sohPct,
          computedAt: computedAt,
          deltaSocCovered: deltaSocPct,
          rowId: 2,
          source: 'hal',
        );
        debugPrint('HalSoh: id=2 upsert landed '
            '(${sohPct.toStringAsFixed(1)}%, ΔSOC '
            '${deltaSocPct.toStringAsFixed(1)}%)');
        // v0.1.43+142 §2: subtitle date + one-shot SnackBar flag — set
        // strictly inside the +119 ordered section: AFTER the upsert
        // landed (so the card never announces an estimate that isn't
        // persisted), BEFORE the crash-snapshot cleanup. The recovery
        // path converges here too, so "charged and locked the car" fires
        // the snack on the next launch. notifyListeners re-renders the
        // SOH cards and lets a dashboard pick the flag up.
        _halSohComputedAtCached = computedAt;
        _sohFreshlyComputedAt = computedAt;
        notifyListeners();
        // v0.1.31+130 (Trends v2): append the same estimate to the
        // soh_history time series. Placement matters: AFTER the upsert
        // landed (so history never leads the dashboard), BEFORE the
        // snapshot cleanup (inside the +119 ordered section). Guarded
        // separately — a history failure must NOT abort the cleanup below
        // or the recovery path would replay forever; the recovery re-write
        // of the same session is deduped inside appendSohHistory itself.
        try {
          await db.appendSohHistory(
            sohAhPct: sohPct,
            computedAt: computedAt,
            deltaSocCovered: deltaSocPct,
            source: 'hal',
          );
        } catch (e) {
          debugPrint('HalSoh: history append failed ($e) — non-fatal');
        }
        // Clear the snapshot ONLY if no new session anchored while this
        // write was in flight — a live session owns the key now (its 30 s
        // persist cadence refreshes it), and deleting it here would strip
        // that session's crash safety. Worst case of skipping: a stale
        // snapshot of THIS (already written) session survives and is
        // re-recovered once at next startup — same value, idempotent
        // id=2 upsert, harmless.
        if (!_halSohSessionAnchored) {
          await _clearPendingSohSession();
        }
      } catch (e) {
        // Keep the cache AND the pending snapshot — recovery next start.
        debugPrint('HalSoh: id=2 upsert failed ($e), '
            'pending snapshot kept for recovery');
      }
    }());
    notifyListeners();
  }

  /// v0.1.29+116: snapshot the CONFIRMED in-flight session to prefs so a
  /// process death mid-charge doesn't lose it. Best-effort — a failed write
  /// just means recovery has a staler (or no) snapshot.
  Future<void> _persistPendingSohSession() async {
    final startSoc = _halSohStartSoc;
    final curSoc = halSocForTrip;
    if (startSoc == null || curSoc == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _kHalSohPendingKey,
          jsonEncode(<String, Object>{
            'start_soc': startSoc,
            'last_soc': curSoc,
            'ah': _halSohChargeAhAccum,
            'live_sec': _halSohCoverageLiveSec,
            'total_sec': _halSohCoverageTotalSec,
            'saved_at': DateTime.now().toIso8601String(),
          }));
    } catch (_) {/* best-effort */}
  }

  /// v0.1.29+116: drop the pending snapshot. Called from _resetHalSohSession
  /// — by then the session has either been finalized through the normal gates
  /// or intentionally discarded, so the snapshot must not outlive it.
  Future<void> _clearPendingSohSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kHalSohPendingKey);
    } catch (_) {/* best-effort */}
  }

  /// v0.1.29+116: consume a session snapshot left by a process death and, if
  /// it passes the standard gates, store it as the HAL SOH (id=2). Runs once
  /// per startup from init(), AFTER loadHalSohEstimate (so hydration can't
  /// clobber a fresher recovered value) — v0.1.98+197 привёл КОД к этому
  /// утверждению: до него восстановление шло первым, а гидрация стояла
  /// последней строкой init(), то есть текст лгал с самого начала.
  /// Тринадцатый случай класса «текст не соответствует коду», и первый,
  /// найденный не в собственном патче, а в чужом при чтении рядом.
  /// И BEFORE the stream starts (so a
  /// new session can't race the snapshot). The snapshot is removed up front —
  /// whatever the outcome, it must be consumed exactly once. The recovered
  /// window ends at the last snapshot (≤ _kHalSohPersistEvery before the
  /// kill): Ah and last_soc were captured at the same instant, so the
  /// estimate stays unbiased — the tail of the charge is simply not counted.
  Future<void> _recoverPendingSohSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kHalSohPendingKey);
      if (raw == null) return;
      await prefs.remove(_kHalSohPendingKey);
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final startSoc = (m['start_soc'] as num?)?.toDouble();
      final lastSoc = (m['last_soc'] as num?)?.toDouble();
      final ah = (m['ah'] as num?)?.toDouble();
      final liveSec = (m['live_sec'] as num?)?.toDouble();
      final totalSec = (m['total_sec'] as num?)?.toDouble();
      if (startSoc == null ||
          lastSoc == null ||
          ah == null ||
          liveSec == null ||
          totalSec == null) {
        return;
      }
      _storeHalSohIfValid(
        startSoc: startSoc,
        endSoc: lastSoc,
        chargeAh: ah,
        liveSec: liveSec,
        totalSec: totalSec,
      );
    } catch (_) {/* corrupt / unreadable snapshot — drop silently */}
  }

  /// Clear the HAL SOH session state for the next charge.
  void _resetHalSohSession() {
    _halSohCharging = false;
    _halChargePausedAt = null;
    // v0.1.44+143: per-session counter anchor dies with the session; the
    // derivative tracker state itself persists (the counter is a lifetime
    // total shared across sessions).
    _halSohStartChargeEnergy = null;
    _halSohSessionAnchored = false;
    // v0.2.13+212: пометка «с втычки» — свойство КОНКРЕТНОЙ сессии, умирает
    // с ней. Наблюдение (`_halSawIdleBeforeCharge`) тут не трогаем: его
    // владелец — сам цикл, он же и решает, видит ли ещё поток.
    _halChargeSessionFromStart = false;
    _halSohChargeConfirmStart = null;
    _halSohStartedAt = null;
    _halSohStartSoc = null;
    _halSohChargeAhAccum = 0.0;
    _halSohLastIntegrationAt = null;
    _halSohCoverageLiveSec = 0.0;
    _halSohCoverageTotalSec = 0.0;
    _halSohLastPersistAt = null;
    // v0.1.29+119: reset NO LONGER clears the pending snapshot. Ownership
    // moved to the two consumers: _storeHalSohIfValid clears it on gate
    // failure or after a CONFIRMED db write (keeping it when the write
    // fails or the process dies first), and _recoverPendingSohSession
    // consumes it at startup. Clearing here raced the unawaited upsert —
    // the +118 field bug where a corrected SOH reverted on the next trip.
    // Every path into this reset goes through finalize-or-discard first,
    // so the key is never left owning stale data by skipping the clear.
  }

  /// v0.1.29+105: hydrate the cached HAL SOH (id=2) from the DB at startup so
  /// the dashboard shows the last computed value before any new session.
  /// Best-effort — a missing/un-migrated DB just leaves the cache null and the
  /// UI falls through to the UDS estimate / BMS.
  /// v0.2.33+232: журнал замеров ёмкости пришёл из облака — перечитать
  /// замер HAL и обновить экран (зовётся из main.dart колбэком
  /// CloudSyncService.onSohHistoryApplied).
  Future<void> reloadSohAfterCloud() async {
    await loadHalSohEstimate();
    notifyListeners();
  }

  Future<void> loadHalSohEstimate() async {
    // v0.1.29+116: never clobber a value already computed THIS run — the
    // crash-recovery path (_recoverPendingSohSession) fills the cache before
    // this hydration runs, and its DB upsert is fire-and-forget, so reading
    // the DB here could still see the OLD row and silently roll the fresher
    // recovered estimate back.
    if (_halSohAhPctCached != null) {
      await AutostartArm.write('soh-load: skip · уже посчитано в этом запуске');
      return;
    }
    final db = _diagDb;
    if (db == null) {
      await AutostartArm.write('soh-load: fail · базы нет');
      return;
    }
    try {
      final row = await db.getLatestSohEstimate(rowId: 2);
      if (row != null && row.deltaSocCovered < _kHalSohMinDeltaSocPct) {
        // ── ОТБОР ПРИ ЧТЕНИИ, НЕ ПРИ ЗАПИСИ. v0.2.3+202 ──
        //
        // Порог поднят с 20 до 40 %, и запись, посчитанная по узкому
        // окну, лежит в базе с прошлого раза. Проверка стоит здесь, а
        // не только в момент записи: тогда новый порог действует назад,
        // а строка в базе остаётся целой и переживёт обратное решение.
        //
        // Кэш не заполняем — и показ сам спускается на число машины.
        // Решение владельца 11.08: пока нет записи с измеренной
        // оценкой, показываем оценку машины.
        _halSohRejectedDeltaSoc = row.deltaSocCovered;
        debugPrint('HalSoh: stored id=2 rejected — covered '
            '${row.deltaSocCovered.toStringAsFixed(1)}% < '
            '${_kHalSohMinDeltaSocPct.toStringAsFixed(0)}%');
        await AutostartArm.write('soh-load: narrow · охват '
            '${row.deltaSocCovered.toStringAsFixed(1)}% меньше '
            '${_kHalSohMinDeltaSocPct.toStringAsFixed(0)}%, '
            'показываем число машины');
        return;
      }
      if (row != null) {
        _halSohAhPctCached = row.sohAhPct;
        // v0.1.43+142 §2: hydrate the subtitle date with the percent.
        _halSohComputedAtCached = row.computedAt;
        debugPrint('HalSoh: hydrated id=2 → '
            '${row.sohAhPct.toStringAsFixed(1)}% '
            '(computed ${row.computedAt.toIso8601String()})');
        await AutostartArm.write('soh-load: ok · '
            '${row.sohAhPct.toStringAsFixed(1)}% от '
            '${row.computedAt.toIso8601String()}');
      } else {
        debugPrint('HalSoh: no stored id=2 estimate — '
            'display falls through to live BMS/UDS');
        await AutostartArm.write('soh-load: none · записи нет, '
            'показываем число машины');
      }
    } catch (e) {
      // ── ПУСТОЙ ПЕРЕХВАТ БОЛЬШЕ НЕ ГЛОТАЕТ. v0.1.98+197 ──
      //
      // Здесь стоял `catch (_) {}` без единой строки. Владелец три
      // недели видел «SOH 96 %» вместо своих 102 после каждой ночи, а
      // разобрать было нечем: если чтение спотыкалось, значение молча
      // терялось, повтора не было, и в журнале не оставалось следа.
      //
      // Причину мы ДО СИХ ПОР не знаем — 07.08 цепочка отработала
      // целиком, и воспроизвести отказ не удалось. Поэтому чиним не
      // причину, а слепоту: следующий случай объяснит себя сам.
      //
      // Уронить запуск из-за журнала нельзя, поэтому перехват остаётся
      // — но теперь он говорит.
      debugPrint('HalSoh: hydrate failed — $e');
      await AutostartArm.write('soh-load: fail · $e');
    }
  }

  /// v0.1.29+91: fold the current frame into the trip min/max accumulators
  /// (temp, cell spread, SOC, peak power/regen) so db.endTrip writes a row
  /// as complete as the OBD2 one. Called from _updateHalTrip while a trip is
  /// live; reads only held values, so it's cheap. Each field self-guards on
  /// availability — a missing signal simply doesn't update its accumulator.
  void _accumulateHalTripStats() {
    // v0.1.29+101: do not fold stats while stationary AND charging. A charge
    // that begins after the car stops (before the charge-onset close fires
    // its debounce) would otherwise inflate max_soc / temp into the trip
    // (the #45 symptom: 18% max on a trip that ended at 4%). Driving regen is
    // unaffected — this guard only trips when speed ≈ 0 and current is
    // charge-level, i.e. a genuine plugged-in charge, never mid-drive regen.
    final sp = halSpeedKmh;
    final pi = halValue('pack_current');
    final stationaryCharging = (sp == null || sp <= _halMovingKmh) &&
        pi != null &&
        pi < _kHalChargeCurrentA;
    if (stationaryCharging) return;
    final t = halBatteryTempC;
    if (t != null) {
      _halTripMinTempC = _halTripMinTempC == null
          ? t
          : (t < _halTripMinTempC! ? t : _halTripMinTempC);
      _halTripMaxTempC = _halTripMaxTempC == null
          ? t
          : (t > _halTripMaxTempC! ? t : _halTripMaxTempC);
    }
    // v0.1.94+193: максимум накапливается по ДОВЕРЕННОЙ тройке, не по
    // показному значению. Показное при непригодной паре равно нулю (чтобы
    // нижняя строка не прыгала), и ноль максимум не портит, но опираться на
    // презентационную политику в записи нельзя: поменяется политика —
    // молча поедет агрегат.
    final spread = halCellTripleForRecord?.spreadMv;
    if (spread != null) {
      _halTripMaxCellSpreadMv = _halTripMaxCellSpreadMv == null
          ? spread
          : (spread > _halTripMaxCellSpreadMv! ? spread : _halTripMaxCellSpreadMv);
    }
    final soc = halSocForTrip;
    if (soc != null) {
      _halTripMinSoc =
          _halTripMinSoc == null ? soc : (soc < _halTripMinSoc! ? soc : _halTripMinSoc);
      _halTripMaxSoc =
          _halTripMaxSoc == null ? soc : (soc > _halTripMaxSoc! ? soc : _halTripMaxSoc);
    }
    final p = halPowerKw;
    if (p != null) {
      // v0.1.29+91: peakPowerKw stores the peak DISCHARGE magnitude (positive),
      // matching the OBD2 tracker which writes pwr.abs() into this column and
      // the UI which renders it unsigned. Discharge is positive in halPowerKw
      // (V×I, discharge-positive), so only positive samples update peak power;
      // an all-coast/regen trip leaves it null rather than writing a negative.
      if (p > 0 && (_halTripPeakPowerKw == null || p > _halTripPeakPowerKw!)) {
        _halTripPeakPowerKw = p;
      }
      // peakRegenKw stays SIGNED most-negative (regen), exactly like OBD2.
      if (p < 0 && (_halTripPeakRegenKw == null || p < _halTripPeakRegenKw!)) {
        _halTripPeakRegenKw = p;
      }
    }
  }

  /// ~1 s tick: sample HAL speed into peak + moving-average accumulators
  /// while a trip is live. Mirrors the OBD2 moving>1.0 km/h gate.
  void _onHalTripTick() {
    if (!_halTripActive) return;
    final s = _heldValue('speed', _coreHold);
    if (s == null) return;
    if (_halPeakSpeedKmh == null || s > _halPeakSpeedKmh!) {
      _halPeakSpeedKmh = s;
    }
    if (s > _halMovingKmh) {
      _halSpeedSum += s;
      _halSpeedSamples++;
    } else {
      // v0.1.29+98: stationary-but-Ready second → idle time, the OBD2 parity
      // counterpart of _halSpeedSamples (moving seconds). The trip tick only
      // runs while a trip is active, so every non-moving tick is genuine idle.
      _halIdleSeconds++;
    }
    // v0.1.29+98: integrate regen energy (negative power) over this 1 s tick.
    // kW × (1 s / 3600) = kWh. Stored as a positive magnitude to match the
    // OBD2 _tripRegenEnergyKwh column and the way the UI renders regen energy.
    final pw = halPowerKw;
    if (pw != null && pw < 0) {
      _halRegenEnergyKwh += (-pw) / 3600.0;
    }
  }

  // ── HAL trip getters: SAME names as the OBD2 ConnectionService getters,
  //    so TripMetricsPanel can swap source invisibly (like speed/SOC). ──

  /// True while the HAL trip tracker holds a live trip. The UI pairs this
  /// with halDriveActive to decide whether to read HAL or OBD2 trip data.
  bool get halTripActive => _halTripActive;

  /// v0.1.29+96: the DB row id of the live HAL trip, or null before the row
  /// opens / after it closes. Exposed so the driver panel can show the real
  /// trip number ("#42") instead of the +85 placeholder literal "trip".
  /// v0.1.29+111/+112: the History screens also select() on this to refresh
  /// their trips list the moment a dongle-free trip opens/closes. (+112:
  /// +111 accidentally added a DUPLICATE of this getter near halOwnsTrip —
  /// missed that this one already existed — which broke compilation; the
  /// duplicate is gone, this original serves both consumers.)
  int? get halTripDbId => _halTripDbId;

  /// Synthetic trip flag for the panel's "trip exists?" checks. v0.1.29+85
  /// writes no DB row in halOnly (history comes in the next patch), so
  /// there is no real id — the panel shows the label "trip" without a
  /// number. Non-null while a HAL trip is live so the null-guards pass.
  Object? get halCurrentTripMarker => _halTripActive ? 'trip' : null;

  /// Distance so far = Δ trip_a (cluster trip meter A). Null until both a
  /// start anchor and a current reading exist and the delta is sane.
  double? get halTripDistanceKm {
    if (!_halTripActive) return null;
    final start = _halTripStartTripA;
    // v0.1.48+147 (K5): same last-good rationale as the endOdo anchor —
    // trip_a is frozen while parked, so when the fresh hold has expired
    // (park-confirm close fires minutes after the stop) the last SEEN
    // value is the true final reading. Pre-+147 this getter returned null
    // at exactly the moment the close needed it (field case id93: 45 km
    // driven, distance_km written NULL).
    final cur = _heldValue('trip_a', _coreHold) ?? _halTripLastTripA;
    // trip_a can be null at the very start (frame not yet seen). Once it
    // arrives, latch it as the start so distance reads from zero.
    if (start == null) {
      if (cur != null) {
        _halTripStartTripA = cur;
        _halTripLastTripA = cur;
      }
      return cur != null ? 0.0 : null;
    }
    if (cur == null) return null;
    // v0.1.29+103: native trip_a was reset under us (dropped below the
    // latched start by more than noise). Bank the distance driven up to the
    // reset (last seen − start) and re-latch the start to the new low value
    // so counting resumes from the new zero. ε guards against trip_a jitter
    // triggering a false re-anchor. The kilometres already driven are kept
    // in the accumulator, so distance never regresses to zero.
    const double kEpsKm = 0.05;
    if (cur < start - kEpsKm) {
      final lastBeforeReset = _halTripLastTripA ?? start;
      final banked = lastBeforeReset - start;
      if (banked > 0) _halTripDistAccumKm += banked;
      _halTripStartTripA = cur;
      _halTripLastTripA = cur;
      return _halTripDistAccumKm;
    }
    _halTripLastTripA = cur;
    return _halTripDistAccumKm + (cur - start);
  }

  /// Energy used so far (kWh) = (startSoc − nowSoc) × capacity, the SAME
  /// ΔSOC×kWh method as ConnectionService.tripEnergyUsedPreciseKwh. EMA-
  /// smoothed so a coarse SOC step doesn't make the value jump.
  ///
  /// v0.1.29+86: the start SOC is latched late (on the first valid frame
  /// after pull-away), so until then _halTripStartSoc is null and this
  /// returns null → the cell shows "—" honestly rather than a fake 0.
  ///
  /// v0.2.41+240: поездка с защёлкнутым остатком ([_halTripStartRemKwh])
  /// считается по остатку 0x2EE: старт − сейчас. Остаток не свежий —
  /// держится последнее значение, как при пропуске SOC. Источник один на
  /// всю поездку; без остатка — прежний ΔSOC × ёмкость.
  double? get halTripEnergyUsedKwh {
    if (!_halTripActive) return null;
    final start = _halTripStartSoc;
    if (start == null) return null; // start SOC not captured yet → "—"
    final double raw;
    final r0 = _halTripStartRemKwh;
    if (r0 != null) {
      final r = halRemainingKwh;
      if (r == null || r >= r0) return _halEnergyEma;
      raw = r0 - r;
    } else {
      final now = halSocForTrip;
      if (now == null || now >= start) {
        return _halEnergyEma; // hold last smoothed value through transient
      }
      raw = (start - now) * _halPackCapacityKwh / 100.0;
    }
    _halEnergyEma = _halEnergyEma == null
        ? raw
        : _halEnergyEma! + _halEnergyEmaAlpha * (raw - _halEnergyEma!);
    return _halEnergyEma;
  }

  /// Consumption so far (kWh/100km) = energy / distance × 100. Null below
  /// 0.1 km to match the OBD2 getter's guard.
  double? get halTripAvgConsumptionKwh100km {
    final dist = halTripDistanceKm;
    final energy = halTripEnergyUsedKwh;
    if (dist == null || energy == null || dist < 0.1) return null;
    return (energy / dist) * 100.0;
  }

  /// Duration so far. Null if no trip.
  Duration? get halTripDuration {
    if (!_halTripActive || _halTripStartedAt == null) return null;
    return DateTime.now().difference(_halTripStartedAt!);
  }

  /// Peak speed seen this trip (km/h). Null until the first sample.
  double? get halTripPeakSpeedKmh => _halPeakSpeedKmh;

  /// Live moving-average speed (km/h), moving samples only. Null until the
  /// trip has at least one moving sample. (Internal / parity with OBD2.)
  double? get halTripCurrentAvgMovingKmh {
    if (!_halTripActive || _halSpeedSamples == 0) return null;
    return _halSpeedSum / _halSpeedSamples;
  }

  /// v0.1.29+91: live OVERALL average speed (km/h), INCLUDING stops —
  /// distance ÷ wall-clock elapsed. Shown in the driver "avg speed" cell in
  /// halOnly (mirrors ConnectionService.tripCurrentAvgSpeedKmh). distance is
  /// Δ trip_a; elapsed is the HAL trip wall clock. Null until both exist and
  /// elapsed is non-zero.
  double? get halTripCurrentAvgSpeedKmh {
    final dist = halTripDistanceKm;
    final dur = halTripDuration;
    if (dist == null || dur == null) return null;
    final secs = dur.inSeconds;
    if (secs <= 0 || dist <= 0) return null;
    return dist / secs * 3600.0;
  }


  /// Raw event stream (all decoders), for the dev HAL Test screen. The
  /// service is the SINGLE owner of the native subscription; HAL Test
  /// observes through here and brackets the screen with retain/release so
  /// it never stops a stream the speedometer is relying on.
  Stream<HalEvent> get rawEvents => _hal.events;

  // Diagnostic retainers (HAL Test). The stream stays up while the source
  // mode wants it OR at least one diagnostic retainer is active.
  int _retain = 0;

  /// Ensure the stream is running for a diagnostic consumer (HAL Test).
  Future<void> retainStream() async {
    _retain++;
    if (!_running) {
      await _startStream();
      notifyListeners();
    }
  }

  /// Release a diagnostic retainer. Stops the stream only if nothing else
  /// wants it — i.e. the source mode is obd2Only AND no retainers remain.
  Future<void> releaseStream() async {
    if (_retain > 0) _retain--;
    if (_retain == 0 && _mode == HalSourceMode.obd2Only) {
      await _stopStream();
      notifyListeners();
    }
  }

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    // v0.2.39+238: до старта потока — первый кадр остатка сравнивается
    // с последним значением прежнего процесса.
    await _loadStoredEnergy(prefs);
    _mode = _modeFromString(prefs.getString('hal_source_mode'));
    // v0.1.32+131: UI SOC source. Missing pref → display (cluster match).
    _socSource = _socSourceFromString(prefs.getString('soc_source'));
    // v0.1.29+74: discrete-source migration. The UI no longer offers Auto.
    // Anyone with a persisted 'auto' (the old default) is moved to halOnly
    // — which behaves like the old auto for the common case (HAL live) but
    // holds values across gaps instead of silently swapping to OBD2. The
    // 'auto' enum value still resolves safely in _useHal as a net.
    if (_mode == HalSourceMode.auto) {
      _mode = HalSourceMode.halOnly;
      await prefs.setString('hal_source_mode', _modeToString(_mode));
    }
    // v0.1.29+83: platform probe. isNativeAvailable() is a cheap reflection
    // check (Class.forName on the BYD framework) — true on the head unit,
    // false on a phone. Never throws (platform side swallows). On a phone
    // HAL is physically impossible, so force obd2Only: this keeps a stray
    // persisted 'halOnly' from stranding the user on a dead screen, and the
    // Settings UI drops the HAL radio when !canUseHal.
    try {
      _isHeadUnit = await NativeCarChannel.instance.isNativeAvailable();
    } catch (_) {
      _isHeadUnit = false;
    }
    // v0.1.40+139: the probe verdict is in — from here on canUseHal is
    // the truth, not a warm-up default. Widgets pick this up on the
    // init-end notifyListeners (or any earlier rebuild trigger).
    _platformProbed = true;
    if (!_isHeadUnit && _mode == HalSourceMode.halOnly) {
      _mode = HalSourceMode.obd2Only;
      await prefs.setString('hal_source_mode', _modeToString(_mode));
    }
    // v0.1.29+92: recover HAL trips orphaned by a previous ignition-off,
    // BEFORE starting the stream (so it runs before _updateHalTrip can open
    // this session's trip — _halTripDbId is still null, every open row is a
    // true orphan). A clean close needs the Park-window timer to fire, but
    // that timer only ticks while HAL frames arrive — ignition-off kills the
    // process first, so the row is left open and the next drive stacks a
    // second ACTIVE trip on top (the bug Alex saw: #42 stuck ACTIVE, #43
    // opened over it). Head-unit only (phones never open HAL trips).
    // Best-effort; a failure must not block startup.
    if (_isHeadUnit) {
      await _recoverOrphanHalTrips();
      // v0.2.30+229: после восстановления — оно тоже закрывает поездки.
      await _repairIntegerStartSoc();
    }
    // ── ЧТЕНИЕ СОХРАНЁННОЙ ОЦЕНКИ — В НАЧАЛО. v0.1.98+197 ──
    //
    // Стояло последним вызовом init(), ПОСЛЕ втягивания фонового
    // журнала и запуска потока — то есть после самой тяжёлой работы с
    // базой. Пока оно не дошло, экран показывал число самой машины
    // (96 %) вместо посчитанной нами оценки (102 %).
    //
    // Ту ли болезнь это лечит, мы не знаем: воспроизвести отказ не
    // удалось. Но держать чтение за тяжёлой работой не было причин
    // никогда, а строка `soh-load:` в журнале теперь скажет, чем
    // кончилась попытка.
    //
    // Порядок с восстановлением сохранён и теперь СОВПАДАЕТ с тем, что
    // обещает комментарий на объявлении `_recoverPendingSohSession`:
    // сначала гидрация, потом восстановление. Восстановление пишет в
    // кэш напрямую и потому по-прежнему перекрывает гидрацию более
    // свежим значением — направление защиты не изменилось.
    await loadHalSohEstimate();
    // v0.2.0+199: норма изоляции. Сама себя придерживает — пересчёт не
    // чаще раза в полчаса, — поэтому её можно звать из мест, которые
    // случаются часто, не боясь молотить базу.
    unawaited(refreshInsulationBaseline());
    // v0.1.29+116: consume any SOH session snapshot left by a process death
    // (ignition off mid-charge). MUST run before _startStream — once frames
    // flow, a new session's reset would clear the pending key before it is
    // read. Writes the recovered value to the cache + DB; it runs AFTER the
    // hydration above and overwrites it, which is the intended direction.
    await _recoverPendingSohSession();
    // v0.1.83+182: ВТЯНУТЬ ФОНОВЫЙ ЖУРНАЛ HAL — И СТРОГО ДО `_startStream`.
    //
    // Порядок здесь не косметика, а единственный правильный. Подписка одна
    // на процесс (HalStreamOwner), и `_startStream` перенаправляет её выход
    // из журнала в EventChannel. Позови втягивание ПОСЛЕ — и оно прочитает
    // файл, который уже никому не нужен, зато пропустит всё, что фон
    // дописал до перенаправления.
    //
    // ПРЕЖНЯЯ РЕДАКЦИЯ ЭТОГО КОММЕНТАРИЯ ЛГАЛА, и это стоит записать.
    // Здесь стояло «усечение и перенаправление разделены, и потерянного
    // окна не существует». Окно существовало: между чтением файла и его
    // удалением фоновый писатель продолжал дописывать, и эти строки
    // исчезали. Девятый случай класса «текст не соответствует коду» и
    // первый, найденный в собственном патче. Лечение не в комментарии:
    // втягивание забирает файл ПЕРЕИМЕНОВАНИЕМ (см.
    // `HalBgJournal.consumingName`), после чего писатель заводит новый
    // файл и догнать читателя не может. Теперь утверждение про
    // отсутствие окна верно.
    //
    // Гейт на этот порядок стоит (BP7), потому что перестановка двух
    // строк не ломает ни сборку, ни один отчёт — она теряет данные, и
    // узналось бы это полевым визитом.
    final bgDb = _diagDb;
    if (_isHeadUnit && bgDb != null) {
      final ing = await HalBgJournal.ingest(bgDb);
      if (ing.present) {
        debugPrint('HAL background $ing');
        _lastBgIngest = ing;
      }
      // Писателю сообщаем ОТСЮДА: канал принадлежит этому слою (гейт Y4),
      // а журнал — чистый перевод файла в таблицу. Без уведомления первая
      // же переполненная поездка выключила бы фоновый сбор до конца жизни
      // процесса: журнал при `full` до файловой системы не доходит и
      // заметить, что файл забрали, не может.
      if (ing.consumed) {
        await HalTelemetryChannel.instance.noteJournalConsumed();
      }
      // v0.1.86+185: СОБРАТЬ ПОЕЗДКИ ИЗ ВТЯНУТЫХ СТРОК — здесь и только
      // здесь. Место выбрано за то, что строки уже в таблице, а живой
      // поток ещё не пущен (`_startStream` ниже): собранная поездка
      // закрыта прошлым и с текущей, которую вот-вот начнёт живой путь,
      // пересечься не может.
      //
      // Строитель зовётся ОТСЮДА, но НЕ ЗНАЕТ ОБ ЭТОМ СЛОЕ: он принимает
      // базу и возвращает отчёт. Обратной ссылки нет, инвариант AA2 не
      // задет ни с одной стороны.
      _lastBgTrips = await BgTripBuilder.run(bgDb);
      if (_lastBgTrips!.built > 0) {
        debugPrint('HAL background ${_lastBgTrips!}');
        notifyListeners();
      }
    }
    // Start the stream unless the user pinned OBD2-only. On a phone the
    // platform returns null and we simply stay on OBD2 — no harm.
    if (_mode != HalSourceMode.obd2Only) {
      await _startStream();
      // v0.2.21+220: a target that failed to register for a missing
      // runtime permission gets one repair attempt (see the method).
      unawaited(_repairMissingPermissions());
    }
    // v0.1.29+91: prime the cumulative drive-energy cell from existing trips.
    await refreshTotalDriveEnergy();
    if (_isHeadUnit) _watchRecentDrives();
    // v0.1.29+105: hydrate the cached HAL SOH (id=2) so the dashboard shows
    // the last computed value before any new charge session this run.
    notifyListeners();
  }

  /// v0.1.32+131: persist + broadcast the UI SOC source. Applies without
  /// a restart — every consumer resolves through resolveUiSocPct inside a
  /// widget that already watches this service, so notifyListeners is the
  /// whole live-apply mechanism (same contract as setMode).
  Future<void> setSocSource(SocSource s) async {
    if (s == _socSource) return;
    _socSource = s;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('soc_source', _socSourceToString(s));
    notifyListeners();
  }

  Future<void> setMode(HalSourceMode m) async {
    if (m == _mode) return;
    _mode = m;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('hal_source_mode', _modeToString(m));

    if (m == HalSourceMode.obd2Only) {
      // Keep the stream alive if HAL Test is currently retaining it.
      if (_retain == 0) await _stopStream();
    } else if (!_running) {
      await _startStream();
    }
    notifyListeners();
  }

  /// v0.2.21+220: BYDAUTO_AC_COMMON is declared since +66 but is a
  /// runtime-grantable permission, and the only request lived behind a
  /// button in Native Explorer. After a reinstall (uid changed 10218 →
  /// 10370 on 21.10) the grant was gone and BYDAutoAcDevice.getInstance
  /// threw SecurityException: 7 of 8 targets registered, all ac_* silent.
  ///
  /// Once per process, when the start status blames a permission: ask
  /// the platform for every declared-but-ungranted BYDAUTO_* permission,
  /// then poll briefly for the grant (the system may show a dialog or
  /// grant silently) and restart the stream so the failed target
  /// registers. Needs a bound Activity — the UI start path; the
  /// background service start never comes through init().
  bool _permissionRepairTried = false;

  Future<void> _repairMissingPermissions() async {
    if (_permissionRepairTried) return;
    final st = _status;
    if (st == null || st.failed == 0) return;
    final blamesPermission = st.errors.values.any((e) {
      final t = '$e';
      return t.contains('SecurityException') || t.contains('permission');
    });
    if (!blamesPermission) return;
    _permissionRepairTried = true;
    final ch = NativeCarChannel.instance;
    List<PermissionStatus> perms;
    try {
      perms = await ch.checkPermissions();
    } catch (e) {
      debugPrint('hal perms: checkPermissions failed: $e');
      return;
    }
    final missing = perms
        .where((p) => p.dangerous && p.declared && !p.granted)
        .map((p) => p.permission)
        .toList();
    if (missing.isEmpty) {
      debugPrint('hal perms: register failed but every BYDAUTO permission '
          'is granted — not a permission problem');
      return;
    }
    debugPrint('hal perms: ${missing.length} not granted '
        '(${missing.join(', ')}) — requesting');
    try {
      final r = await ch.requestRuntimePermissions();
      debugPrint('hal perms: request → $r');
    } catch (e) {
      debugPrint('hal perms: request failed: $e');
      return;
    }
    for (int i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      try {
        perms = await ch.checkPermissions();
      } catch (_) {
        return;
      }
      final still = perms
          .where((p) => missing.contains(p.permission) && !p.granted)
          .length;
      if (still < missing.length) {
        debugPrint('hal perms: ${missing.length - still} granted — '
            'restarting HAL stream');
        if (_mode != HalSourceMode.obd2Only) {
          await _stopStream();
          await _startStream();
        }
        return;
      }
    }
    debugPrint('hal perms: nothing granted after request '
        '(${missing.join(', ')})');
  }

  /// v0.2.34+233 — ОДИН ЗАПУСК ПОТОКА. Проверка `_running` стояла до
  /// `await _hal.start()`, а `_running` ставится после него: два вызова
  /// подряд (10.11 17:52:02, экспорт головы) оба прошли проверку и
  /// подписались дважды — каждое событие приходило в _onEvent два раза.
  /// Второй вызов теперь ждёт тот же запуск.
  Future<void>? _streamStarting;

  Future<void> _startStream() {
    if (_running) return Future<void>.value();
    final pending = _streamStarting;
    if (pending != null) {
      debugPrint('HAL: stream start already in flight — joined');
      return pending;
    }
    final f = _startStreamOnce();
    _streamStarting = f;
    return f.whenComplete(() => _streamStarting = null);
  }

  Future<void> _startStreamOnce() async {
    // v0.2.36+235: флаги кабеля и ток прошлого потока не переживают старт —
    // признак зарядки берёт только ток, пришедший после него.
    _forgetChargePresence(packCurrent: true, why: 'stream start');
    _halChargeByCurrentLogged = false;
    // v0.2.37+236: этап зарядки нового потока пишется в app_log заново.
    _chargeStageEverLogged = false;
    _chargeStageLogged = null;
    _chargedThisPlugIn = false;
    // v0.2.44+243: байт 0 и окно до подключения прошлого потока не
    // переживают старт.
    _ctrlByte0 = null;
    _ctrlByte0AtMs = null;
    _gunSeenOut = false;
    _carLoad.reset();
    _carLoadGunIn = null;
    // Listen FIRST (platform rejects start with HAL_NO_SINK otherwise).
    _sub = _hal.events.listen(_onEvent, onError: (Object _) {});
    final status = await _hal.start();
    _status = status;
    // v0.2.23+222 → v0.2.29+228: цели, которые companion добавляет сверх
    // вендорного списка и чья регистрация — открытый вопрос, — отдельной
    // строкой, чтобы не искать её в общем статусе. Текст отказа полный
    // (HalStreamOwner.withFullGetInstanceErrors): SecurityException назовёт
    // разрешение; `_GET` в тексте значит, что класс закрыт подписью.
    // Ключи — ровно ключи целей из HalStreamOwner.buildTargets.
    if (status != null) {
      for (final key in const [
        'BYDAutoSettingDevice',
      ]) {
        final err = status.errors[key];
        debugPrint(err == null
            ? 'HAL: $key registered (no error)'
            : 'HAL: $key failed: $err');
      }
    }
    if (status == null) {
      // HAL unavailable (phone, or stream failed) — drop the listener and
      // stay on OBD2. Not an error from the user's perspective.
      await _sub?.cancel();
      _sub = null;
      _running = false;
    } else {
      _running = true;
      // v0.2.42+241: новое ожидание первого кадра остатка для запаса хода.
      _remWaitFromMs = null;
    }
  }

  Future<void> _stopStream() async {
    await _hal.stop();
    await _sub?.cancel();
    _sub = null;
    _running = false;
    // Stale values must not survive a stop — event-driven names (SOC)
    // count as fresh while running, so leaving them would lie after a
    // restart with the car in a different state.
    _latest.clear();
    _lastGood.clear();
    // v0.2.37+236: счётчик «залито» — значение остановленного потока базой
    // быть не может; сверка наружной температуры ждала ответа firehose,
    // которого уже не будет.
    if (_chargedCounter.isOpen) _logChargedSessionEnd('stream stopped');
    _chargedCounter.forget();
    _chargedThisPlugIn = false;
    _ctrlByte0 = null;
    _ctrlByte0AtMs = null;
    _gunSeenOut = false;
    _carLoad.reset();
    _carLoadGunIn = null;
    _outsideTempCheck.resetForTrip();
    _fhStateLast.clear();
    // v0.1.44+143: the energy-rise detect state must not survive a stop —
    // a stale rise timestamp would keep the AC detect "on" for up to the
    // window after a stream restart; the counter anchor is re-seeded from
    // the first live frame of the next stream.
    _halChargeEnergyLast = null;
    _halChargeEnergyLastAt = null;
    _halChargeEnergyRiseAt = null;
    // v0.1.29+85: a stopped stream must not keep a HAL trip "open" or let
    // the 1 s tick accumulate against a dead stream. Close it cleanly.
    _closeHalTrip();
    // v0.2.31+230: остановленный поток закрывает и стоянку с климатом —
    // иначе строка «Климат и подогревы» висела бы с последним числом.
    _feedParkedClimate(streamStopped: true);
    // v0.1.29+105: same for the SOH charge session — finalize what we have
    // (the gates discard a too-short one) and reset so a stopped stream never
    // leaves a session dangling. _onEvent won't tick once the stream is down,
    // so this is the only place a mid-charge stop gets cleaned up. Finalize
    // only if the session confirmed past the debounce.
    if (_halSohSessionAnchored) {
      if (_halSohCharging) _finalizeHalSohEstimate();
      _resetHalSohSession();
    }
  }

  void _onEvent(HalEvent e) {
    // v0.1.29+88: raw BigData diagnostic frames (whitelisted CAN-IDs) come
    // through as name=="bigdata_raw" carrying the full frame hex. They are
    // NOT a consumed signal and carry no value — log them straight to
    // hal_samples (source='bigdata') and return BEFORE the range-guard, so
    // they never touch _latest / the trip state machine. This is the row
    // recon diffs against, and the one that answers "did 0x044C arrive?".
    if (e.name == 'bigdata_raw') {
      _logBigDataRaw(e);
      return;
    }
    // v0.2.55+254: код батареи. Ни в hal_samples, ни в app_log.
    if (e.name == 'battery_code') {
      final raw = e.text;
      if (raw != null) onBatteryCode?.call(raw);
      return;
    }
    // v0.2.36+235: поле firehose — своя ветка ДО всех остальных. В +234
    // поля шли общим путём и выбрасывались фильтром `_range` (их имён в
    // нём нет и быть не должно): ни строк hal_samples из живого потока, ни
    // сверки, ни счётчиков поездки — у поездки 1242 `fh.st=unchecked`.
    // Признак — ключ события, а не список имён: поле с именем на `ac_`
    // (до recon p159 — кандидат `ac_temp_out_raw`) иначе ушло бы в журнал
    // климата веткой `ac_`.
    if (e.firehose != null) {
      _onFirehoseField(e);
      return;
    }
    // v0.2.36+235: HAL-сторона контрольных пар сверки — тоже до веток,
    // которые её забирают (`ac_temp_main`/`ac_temp_deputy` уходят в журнал
    // климата, `energy_state` не проходит `_range`). Без return: дальше
    // событие идёт своим прежним путём.
    if (FirehoseCheck.isHalSide(e.name)) {
      final v = e.value;
      if (v != null) _feedFirehose(e, v.toDouble());
    }
    // v0.2.37+236: HAL-сторона сверки наружной температуры — здесь же, до
    // ветки `ac_`, которая забирает событие в журнал климата.
    if (e.name == 'ac_temp_out') {
      final v = e.value;
      if (v != null) {
        _outsideTempCheck.feedHal(
            v.toDouble(), _halDiagClock.elapsedMilliseconds);
      }
    }
    // v0.1.44+143 Part B.3 ввёл эту ветку для кандидата пистолета (только
    // журнал, мимо `_range`); +208 подтвердил enum (1/2/3).
    // v0.2.36+235 — ПИСТОЛЕТ ДОХОДИТ ДО _latest. +208 переименовал эту
    // ветку кандидата в настоящее имя и оставил в ней `return`: имя стояло
    // в `_range` и в липких, геттер `halChargerConnected` читал его первым,
    // а значение туда не попадало ни разу (как и `charger_connect_state`,
    // которого не было в `_range`). Экран зарядки держался на токовой
    // машине SOH: на AC 13.11 — через 28 с после вставки. Здесь теперь
    // только строка app_log на смену значения; запись в hal_samples и
    // `_latest` — общим путём ниже.
    if (e.name == 'charging_gun_connect_state') {
      final v = e.value?.toDouble();
      if (v != null && v != _gunConnectLastVal) {
        final prev = _gunConnectLastVal;
        _gunConnectLastVal = v;
        debugPrint('Charge: gun state ${v.toStringAsFixed(0)}'
            '${prev == null ? '' : ' (was ${prev.toStringAsFixed(0)})'}');
      }
    }
    // v0.2.20+219: every AC signal (ac_*: the eight catalog names in the
    // shared table plus seven candidates in CompanionDecoderOverrides) is
    // a CANDIDATE — values unverified. Never in _range, so no widget can
    // read it; every VALUE CHANGE goes to hal_samples + the diag journal
    // with a timestamp, so the stationary climate test lands in the
    // export without depending on the recon build.
    // v0.2.22+221: сырые поля кадра климата. Стоит ДО ветки `ac_`, иначе
    // имя `ac_raw_…` ушло бы в журнал расшифрованных значений без текста.
    // Решение «по изменению» уже принято на стороне Kotlin
    // (DecodedStreamSink) — здесь только запись.
    if (e.name.startsWith('ac_raw_')) {
      _logAcRaw(e);
      return;
    }
    // v0.2.23+222: сигналы подогрева — та же сырая запись.
    // v0.2.27+226: состояния нагрузок (фары, сиденья, руль, 12 В, DC-DC)
    // — тем же путём; префикс выбран в DecodedStreamSink.
    if (e.name.startsWith('heat_raw_') || e.name.startsWith('state_raw_')) {
      _logHeatRaw(e);
      return;
    }
    if (e.name.startsWith('ac_')) {
      _logAcChange(e);
      return;
    }
    // v0.1.29+66: consume the overlapping-wave allowlist (speed,
    // pack_voltage, pack_current, gear_enum, soc_display, soc_battery).
    // v0.1.29+72: + battery/drive temps (probe_highest_temp, motor_temp,
    // inverter_temp) — promoted after probe verified vs the cluster.
    // Everything else flows but is ignored here — the HAL Test screen
    // still shows the full set, including the charging-context temp
    // CANDIDATES from CompanionDecoderOverrides, which stay out of this
    // allowlist until verified on a charge session.
    final guard = _range[e.name];
    if (guard == null) return; // not a consumed name
    final v = e.value;
    if (v == null) return;
    final d = v.toDouble();
    if (d < guard.$1 || d > guard.$2) return; // frame-misalignment junk
    _latest[e.name] = (value: d, at: DateTime.now());
    // v0.1.29+73/+74: sticky-held names (temps + overlapping core) feed
    // the _lastGood cache so the widgets hold the last good reading across
    // dropouts / bad frames (no flicker; halOnly mode shows held values).
    if (_stickyNames.contains(e.name)) {
      _lastGood[e.name] = (value: d, at: DateTime.now());
    }
    // v0.1.29+87/+88: diagnostic capture — throttle-log this decoded signal
    // to hal_samples with its real target/subtype (parsed from e.key) so an
    // export shows the real HAL stream and matches recon's schema. Throttled
    // per-name so the ~15 Hz stream doesn't bloat the DB. No-op without DB.
    // v0.2.37+236: события зарядки (пистолет, флаг кабеля, DEVICE_STATE,
    // статус бортового зарядного) приходят на изменение и пачкой за
    // секунды (15 → 0 → 1) — порог 3 с на имя съел бы переходы.
    _logHalDiag(e, d,
        every: _kChargeEventNames.contains(e.name)
            ? Duration.zero
            : _halDiagThrottle);
    // v0.2.34+233: событийный счёт энергии — до машины поездки, чтобы
    // закрытие на этом же событии получило его в суммах.
    _feedEventEnergy(e, d);
    // v0.2.36+235: сверка firehose кормится выше, до фильтра `_range`.
    _trackChargePresence(e.name, d);
    _feedParkedClimate();
    // v0.2.44+243: окно «машина потребляет» до подключения.
    _feedCarLoad();
    // v0.2.0+199: замер изоляции пришёл — подтянуть норму. Место
    // выбрано здесь, а не в геттере: геттер читается на каждой
    // перерисовке панели, и побочное действие в нём — та самая
    // неряшливость, которую ревизия обязана отклонять. Здесь же событие
    // настоящее, а сам пересчёт придерживается получасом внутри.
    //
    // Отдельного таймера нет сознательно: он молотил бы на стоянке
    // впустую, а норма нужна только когда сигнал реально идёт.
    if (e.name == 'insulation_resistance') {
      unawaited(refreshInsulationBaseline());
    }
    // v0.1.39+138: periodic HAL snapshot — same event path, own 60-s gate
    // inside (no new timers). Restores the snapshots plane that died on
    // 2026-06-24 with the move to HAL-only (OBD2 ConnectionService was
    // the only snapshot writer; HAL never wrote any).
    _maybeWriteHalSnapshot();
    // No notifyListeners() per event — at ~15 Hz aggregate that would
    // over-rebuild. The widgets already rebuild on the OBD2
    // ConnectionService poll cadence; the resolvers read our latest
    // values at paint time. A coalesced notify keeps displays lively
    // without flooding.
    // v0.1.29+85/+86: drive the HAL trip state machine off the same frames
    // (cheap — it only reads held values). Start fires on gear≠Park alone;
    // the start SOC latches later on the first soc_precise/integer frame.
    _updateHalTrip();
    // v0.1.29+105: drive the independent HAL SOH charge-state machine off the
    // same frames, ALONGSIDE the trip machine (not inside it) — a charge runs
    // after the trip has closed, so this must tick regardless of trip state.
    _updateHalCharge();
    // v0.2.37+236: контроль ∫V·I для «залито» — на тех же событиях.
    _feedChargeIntegral();
    _scheduleNotify();
  }

  // ── HAL diagnostic logging (+87/+88) ──
  //
  // v0.1.39+138: periodic HAL snapshot writer state. Cadence gate lives
  // inside _maybeWriteHalSnapshot (pattern of _halDiagThrottle below).
  static const Duration _halSnapshotEvery = Duration(seconds: 60);
  DateTime? _lastHalSnapshotAt;
  int _halSnapshotsWritten = 0;

  /// v0.1.39+138: app_diag observability.
  DateTime? get lastHalSnapshotAt => _lastHalSnapshotAt;
  int get halSnapshotsWritten => _halSnapshotsWritten;

  /// v0.1.39+138: write one snapshots row from live HAL values, at most
  /// once per [_halSnapshotEvery]. Ordered gates, each a silent return:
  /// db → running → dongle → cadence → min-fields. Dongle present means
  /// the OBD2 ConnectionService owns the snapshots plane (its two write
  /// sites in connection.dart) — we stay silent so the two writers can
  /// never double-write. insertSnapshot injects clientUuid, so cloud
  /// push (_syncSnapshots) and phone pull pick these up with zero sync
  /// changes. Charging comes free: the stream is alive on charge, so
  /// isCharging/chargingPowerKw land in the same rows. gear stays NULL
  /// on purpose — halGear is gear_enum, a different encoding than the
  /// OBD2 raw 791/0009 this column historically holds; do not mix.
  void _maybeWriteHalSnapshot() {
    final db = _diagDb;
    if (db == null) return;
    if (!_running) return;
    if (_dongleConnected?.call() == true) return;
    final now = DateTime.now();
    if (_lastHalSnapshotAt != null &&
        now.difference(_lastHalSnapshotAt!) < _halSnapshotEvery) {
      return;
    }
    final soc = halSocPct;
    final packV = halPackVoltage;
    if (soc == null && packV == null) return; // warm-up: no empty rows
    // v0.1.94+193: тройка берётся ОДНИМ решением. Прежняя редакция брала
    // границы непроверенной парой, а охраняла только разность.
    final triple = halCellTripleForRecord;
    _lastHalSnapshotAt = now;
    unawaited(() async {
      try {
        await db.insertSnapshot(SnapshotsCompanion(
          capturedAt: Value(now),
          soc: Value(soc),
          soh: Value(halSoh),
          batteryTempC: Value(halBatteryTempC),
          cellVoltageMin: Value(
              triple == null ? null : triple.minMv.roundToDouble()),
          cellVoltageMax: Value(
              triple == null ? null : triple.maxMv.roundToDouble()),
          cellSpread: Value(triple?.spreadMv),
          odometer: Value(halOdometerKm),
          tripId: Value(_halTripDbId),
          packVoltageV: Value(packV),
          isCharging: Value(halChargingActive),
          chargingPowerKw: Value(halChargePowerKw),
        ));
        _halSnapshotsWritten++;
      } catch (e) {
        debugPrint('HAL snapshot write failed: $e');
      }
    }());
  }

  //
  // Per-name throttle so a high-rate signal writes at most once per window.
  // soc_precise is slow (~1 frame / 15 s) so it is NOT throttled away — the
  // window is short enough that every soc_precise frame is captured. The
  // map holds the last-logged time per signal name.
  static const Duration _halDiagThrottle = Duration(seconds: 3);
  // v0.2.36+235: порог по монотонным часам. Настенные часы на голове
  // прыгают при приходе GPS-времени после включения; при пороге в 1 с
  // (поля firehose) скачок дал бы пропуск или пачку строк.
  final Stopwatch _halDiagClock = Stopwatch()..start();
  final Map<String, int> _halDiagLastLogMs = {};

  /// v0.2.36+235: подтверждённое поле firehose — в hal_samples не чаще
  /// раза в секунду (выбор владельца 13.11): кадры 0x2FC и 0x208 идут
  /// около 1 Гц, 0x2D0 и 0x2EE — раз в 30 с и проходят все.
  static const Duration _kFirehoseSampleEvery = Duration(seconds: 1);

  /// v0.2.37+236: поля-состояния firehose — в hal_samples на смену
  /// значения и не реже раза в минуту.
  static const Duration _kFirehoseStateEvery = Duration(seconds: 60);
  static const _fhStateNames = {
    'fh_charging_device_state',
    'fh_charging_gun_connect_state',
    'fh_charging_type',
    'fh_obc_working_status',
    'fh_temp_out_c',
  };
  final Map<String, double> _fhStateLast = {};

  // ── DB write failures are logged, one line per operation per 30 s (+218) ──
  //
  // Every fire-and-forget write in this service used to end in an empty
  // catch or a handler returning a dummy value: a trip row that failed to
  // open, aggregates that never landed, a signal row that never got in — all
  // silent, and the head unit has no ADB. The lines now go through
  // debugPrint into AppDiagLog, which +218 also ships inside every export.
  // Throttled per operation because a dying database fails every write of
  // the 3-second signal logger, and unthrottled that would push everything
  // else out of the 1500-line ring within minutes. Suppressed repeats are
  // counted in one shared counter (not per operation) and reported on the
  // next line that gets through, whichever operation that is.
  static const Duration _kDbFailLogGap = Duration(seconds: 30);
  // Monotonic on purpose: the head unit's wall clock jumps at boot when
  // GPS time arrives minutes after start. Measured against DateTime.now()
  // a backward jump would mute this log for the length of the jump; a
  // Stopwatch cannot jump.
  final Stopwatch _dbFailClock = Stopwatch()..start();
  final Map<String, Duration> _dbFailLastLog = {};
  int _dbFailSuppressed = 0;

  /// Returns 0 so it can stand in as the value of a failed `Future<int>`.
  int _noteDbFailure(String op, Object e) {
    final now = _dbFailClock.elapsed;
    final last = _dbFailLastLog[op];
    if (last != null && now - last < _kDbFailLogGap) {
      _dbFailSuppressed++;
      return 0;
    }
    _dbFailLastLog[op] = now;
    final suppressed = _dbFailSuppressed;
    _dbFailSuppressed = 0;
    debugPrint('HAL db write failed: $op — $e'
        '${suppressed > 0 ? ' (+$suppressed suppressed)' : ''}');
    return 0;
  }

  /// v0.2.20+219: log one `ac_*` event if its value differs from the last
  /// logged value of that name. Not time-throttled on purpose: AC fids are
  /// event-driven (a press = one event), and two presses inside one second
  /// must both land. Volume is bounded by how often the value changes.
  void _logAcChange(HalEvent e) {
    final v = e.value?.toDouble();
    if (v == null || _acLastVal[e.name] == v) return;
    final prev = _acLastVal[e.name];
    _acLastVal[e.name] = v;
    if (e.name == 'ac_power_state') {
      _feedParkedClimate();
      _scheduleNotify();
    }
    debugPrint('ac candidate: ${e.name}=$v'
        '${prev == null ? '' : ' (was $prev)'} [${e.key}]');
    final db = _diagDb;
    if (db == null) return;
    final (target, subtypeHex) = _splitKey(e.key);
    db
        .insertHalSignal(
          tripId: _halTripDbId ?? _currentTripId?.call(),
          targetKey: target,
          subtype: subtypeHex,
          name: e.name,
          numeric: v,
          // v0.2.23+222: метка конфликта носителя (recon p155). По ней
          // в экспорте видно, у каких fid таблица всё ещё объявляет не то
          // поле; у остальных строк текст пуст, как и был.
          text: e.typeConflict ? 'type_conflict carrier=${e.carrier}' : null,
        )
        .catchError((Object err) => _noteDbFailure('insertHalSignal', err));
  }

  /// v0.2.23+222: первое событие каждого сигнала подогрева за процесс —
  /// строкой в app_log (Friend 3 сверяет по ней, пришёл ли сигнал вообще).
  /// Запись — общим путём сырых кадров.
  /// v0.2.27+226: то же для `state_raw_` — строка `HAL state: first …`.
  final Set<String> _heatRawSeen = {};

  void _logHeatRaw(HalEvent e) {
    if (_heatRawSeen.add(e.name)) {
      final kind = e.name.startsWith('state_raw_') ? 'state' : 'heat';
      debugPrint('HAL $kind: first ${e.name} ${e.text} [${e.key}]');
    }
    _logAcRaw(e);
  }

  /// v0.2.22+221: одна строка `ac_raw_<FID>` в hal_samples — числом
  /// непустое из двух полей, текстом обе пары как пришли и время HAL.
  /// Не в `_range`: потребителя у неё нет и быть не должно.
  void _logAcRaw(HalEvent e) {
    final db = _diagDb;
    if (db == null) return;
    final (target, subtypeHex) = _splitKey(e.key);
    db
        .insertHalSignal(
          tripId: _halTripDbId ?? _currentTripId?.call(),
          targetKey: target,
          subtype: subtypeHex,
          name: e.name,
          numeric: e.value?.toDouble(),
          text: e.text,
        )
        .catchError((Object err) => _noteDbFailure('insertHalSignal', err));
  }

  /// Split a canonical key "targetKey|0xSUBTYPE" into its parts.
  /// Returns ('targetKey', 'SUBTYPE') or (key, '') if it doesn't match.
  (String, String) _splitKey(String key) {
    final i = key.indexOf('|0x');
    if (i < 0) return (key, '');
    return (key.substring(0, i), key.substring(i + 3));
  }

  void _logHalDiag(HalEvent e, double value,
      {Duration every = _halDiagThrottle}) {
    final db = _diagDb;
    if (db == null) return; // diagnostics not wired
    final nowMs = _halDiagClock.elapsedMilliseconds;
    final last = _halDiagLastLogMs[e.name];
    if (last != null && nowMs - last < every.inMilliseconds) return;
    _halDiagLastLogMs[e.name] = nowMs;
    final (target, subtypeHex) = _splitKey(e.key);
    // v0.1.29+92: tag with the live HAL trip's own row id when one is open,
    // so the rows form a per-trip series (orphan recovery reads the last
    // such timestamp as the real end-of-drive). Fall back to the OBD2 trip
    // id (the +91 behaviour) when there's a dongle trip but no HAL row.
    final tid = _halTripDbId ?? _currentTripId?.call();
    // Fire-and-forget; never let a logging failure disturb the stream —
    // but say so (+218): this is the 3-second logger, the write that
    // fails once per active signal name every 3 s when the database is gone.
    db
        .insertHalSignal(
          tripId: tid,
          targetKey: target,
          subtype: subtypeHex,
          name: e.name,
          numeric: value,
        )
        .catchError((Object err) => _noteDbFailure('insertHalSignal', err));
  }

  /// v0.1.29+88: log a raw BigData frame (source='bigdata'). NOT throttled —
  /// only whitelisted CAN-IDs reach here (gated platform-side), so volume is
  /// already bounded. This is the row Друг 3 diffs against recon and the one
  /// that confirms whether a frame (e.g. 0x044C) actually arrives.
  void _logBigDataRaw(HalEvent e) {
    final db = _diagDb;
    if (db == null) return;
    final canId = e.canIdHex;
    final buf = e.bufHex;
    if (canId == null || buf == null) return;
    // v0.1.29+92: same per-trip tagging as the decoded path above.
    final tid = _halTripDbId ?? _currentTripId?.call();
    db
        .insertBigDataFrame(
          tripId: tid,
          canId: canId,
          rawHex: buf,
        )
        .catchError((Object err) => _noteDbFailure('insertBigDataFrame', err));
  }

  Timer? _notifyTimer;
  void _scheduleNotify() {
    _notifyTimer ??= Timer(const Duration(milliseconds: 200), () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    _notifyTimer?.cancel();
    _halTripTick?.cancel();
    _recentDrivesSub?.cancel();
    _stopStream();
    super.dispose();
  }
}

/// v0.1.29+101: immutable snapshot of the trip's end-state as of the last
/// moving moment, used to back-date a charge-onset close to the stop
/// (variant A) so a charge that begins after the car parks never flows into
/// the trip's end_soc / distance / energy. Captured each tick while moving;
/// consumed by the charge-onset branch of _updateHalTrip.
class _HalStopSnapshot {
  final DateTime at;
  final double? soc;
  final double? odometerKm;
  /// v0.2.34+233: событийные суммы на этот момент.
  final EventEnergySums? eventEnergy;
  const _HalStopSnapshot(
      {required this.at, this.soc, this.odometerKm, this.eventEnergy});
}

/// v0.1.29+106: one HAL-trip aggregate snapshot. A Dart record (not a class)
/// to keep it lightweight — produced by _collectHalTripAggregates and consumed
/// by both the watchdog flush and the final endTrip write so the two agree
/// field-for-field. Every field nullable: unknown stays null (honesty rule).
typedef _HalTripAgg = ({
  double? endSoc,
  double? endOdo,
  double? distanceKm,
  double? energyKwh,
  double? consumption,
  double? peakSpeed,
  double? avgMoving,
  int? movingSecs,
  int? idleSecs,
  double? regenKwh,
  double? minTemp,
  double? maxTemp,
  double? maxSpread,
  double? minSoc,
  double? maxSoc,
  double? peakPower,
  double? peakRegen,
});
