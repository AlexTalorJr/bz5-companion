import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/car_issues.dart';
import '../../l10n/strings.dart';
import '../../services/connection.dart';
import '../../services/hal_telemetry_service.dart';
import '../../services/soc_resolver.dart';
import '../../services/locale_service.dart';
import '../../services/car_status_service.dart';
import '../../theme/app_colors.dart';
import '../status.dart';

/// v0.1.4: Head-unit Dashboard.
///
/// Single-page passive monitor for at-a-glance reading while driving.
/// Layout: 3 columns, no scroll, all critical metrics visible.
///
/// Column 1 (priority — driver glances here first):
///   - SOC + range (large)
///   - PACK V (filtered + instant)
///   - Charging banner placeholder (only visible when isCharging)
///
/// Column 2 (status):
///   - 2x2 grid of small metrics (SOH, Battery temp, Odometer, Cycles)
///   - Large GEAR card with parking pawl indicator
///
/// Column 3 (battery health):
///   - Pack extremes (across 136 cells)
///   - Per-module list (10 rows: M1..M10) with min..max mV and temp
///
/// No interaction except pause/play polling in app bar — read-only by design
/// per v0.1.4 product decision.
class DashboardWideScreen extends StatelessWidget {
  const DashboardWideScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<ConnectionService>();
    final hal = context.watch<HalTelemetryService>();
    // v0.1.29+60: re-render on language switch (per-screen subscription
    // — const home subtree blocks MaterialApp-level rebuilds).
    context.watch<LocaleService>();
    final connected = svc.status == ConnectionStatus.connected;
    // v0.1.29+83 startup-gate: on the head unit a halOnly session needs no
    // BLE dongle — HAL feeds the screen. Block only when OBD2 is actually
    // required: not connected AND not a live HAL-capable halOnly session.
    final halActive = hal.canUseHal && hal.mode == HalSourceMode.halOnly;
    final blocked = !connected && !halActive;
    // Polling is an OBD2 concept — hide the toggle in halOnly.
    final showPolling = hal.mode != HalSourceMode.halOnly;
    // v0.1.62+161 (§5): compensation for the green isParked dot removed
    // from this screen's rail destination. The state itself is useful —
    // it just belongs in the screen's own header, not as a second
    // identical mark next to the «Замеры» badge.
    final gear = hal.useHalForGear
        ? hal.halGear
        : svc.readNumeric('791', '0009');
    final isParked = gear != null && gear.toInt() == 1;

    return Scaffold(
      appBar: AppBar(
        title: const Text('BZ5 Companion · Dashboard'),
        actions: [
          if (isParked) ...[
            const _ParkedChip(),
            const SizedBox(width: 12),
          ],
          if (showPolling) ...[
            IconButton(
              icon: Icon(svc.isPolling ? Icons.pause_circle : Icons.play_circle),
              iconSize: 32,
              tooltip: svc.isPolling
                  ? S.of('dashw.pause_polling')
                  : S.of('dashw.start_polling'),
              onPressed: !connected
                  ? null
                  : () {
                      if (svc.isPolling) {
                        svc.stopPolling();
                      } else {
                        svc.startPolling();
                      }
                    },
            ),
            const SizedBox(width: 12),
          ],
        ],
      ),
      body: blocked
          ? _NotConnectedHero(
              halDead: hal.mode == HalSourceMode.halOnly && !hal.running)
          : Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Column 1: SOC, PACK V, charging
                  Expanded(flex: 14, child: _LeftColumn(svc: svc)),
                  const SizedBox(width: 12),
                  // Column 2: status grid + gear
                  Expanded(flex: 10, child: _MiddleColumn(svc: svc)),
                  const SizedBox(width: 12),
                  // Column 3: pack extremes + modules
                  Expanded(flex: 11, child: _RightColumn(svc: svc)),
                ],
              ),
            ),
    );
  }
}

// ─────────────────────────── Parking chip (+161) ───────────────────────────

/// «P Стоянка» chip in the header of the «Автомобиль» screen — the
/// replacement for the navigation dot removed in v0.1.62+161 (§5 of the
/// UI contract). Static, no discrete surprise: the chip simply is or is
/// not there, exactly like the dot was, but on the surface it describes.
class _ParkedChip extends StatelessWidget {
  const _ParkedChip();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.colors.atlas.card,
        borderRadius: BorderRadius.circular(999),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('P',
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: context.colors.atlas.gearP)),
          const SizedBox(width: 8),
          Text(S.of('atlas.parked_chip'),
              style: TextStyle(fontSize: 16, color: context.colors.atlas.t60)),
        ],
      ),
    );
  }
}

// ─────────────────────────── Empty / disconnected ──────────────────────────

class _NotConnectedHero extends StatelessWidget {
  // v0.1.29+83: halDead = halOnly chosen but the HAL stream isn't running.
  // In that case "connect over BT" is a lie (the user picked HAL), so show
  // a HAL-stream message + a sync-disabled icon instead.
  const _NotConnectedHero({this.halDead = false});
  final bool halDead;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(halDead ? Icons.sync_disabled : Icons.bluetooth_disabled,
              size: 96, color: context.colors.fg.grey),
          const SizedBox(height: 24),
          Text(
              halDead
                  ? S.of('settings.datasource.hal_unavailable')
                  : S.of('common.not_connected_title'),
              style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 12),
          Text(
              halDead
                  ? S.of('datasource.hal_dead_hint')
                  : S.of('common.not_connected_hint'),
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: context.colors.fg.grey,
                  )),
        ],
      ),
    );
  }
}

// ───────────────────────────── Left column ─────────────────────────────────

class _LeftColumn extends StatelessWidget {
  final ConnectionService svc;
  const _LeftColumn({required this.svc});

  @override
  Widget build(BuildContext context) {
    // v0.1.29+66 overlapping wave: SOC and pack V prefer the HAL push
    // stream when fresh (per-value OBD2 fallback). Invisible swap —
    // same heroes, same places. See HalTelemetryService.
    final hal = context.watch<HalTelemetryService>();
    final soc = svc.readNumeric('790', '0005');
    // v0.1.29+102: EV range — HAL hybrid when SOC available via HAL, else OBD2.
    final rangeKm = hal.useHalForRange ? hal.halRangeKm : svc.rangeEstimateKm;
    // v0.1.27+2: primary live pack V = sum-of-cells average × N
    // (N = BMS-reported series cell count, defaults to 136 for BZ5).
    // The previous primary (hvBusV via 790/0x0015) was confirmed unreliable
    // during DC charging — measured −83V below sum-of-cells at 76 kW peak,
    // which is physically impossible. See connection.dart packVoltageFromCells
    // for the rationale. Legacy sources kept as side-panel diagnostics.
    final packFromCells = hal.useHalForPackV
        ? hal.halPackVoltage
        : svc.packVoltageFromCells;
    final packV = svc.packVoltageV;
    final packVInst = svc.packVoltageInstantV;
    final hvBus = svc.hvBusV;
    // v0.1.29+116: charging badge/panel resolve HAL→OBD2 like every other
    // display site (AA3). svc.isCharging is UDS-only — without a dongle a
    // 90 kW DC charge showed "Not charging" (Alex, 3 Jul). HAL side is the
    // debounce-confirmed detector from the SOH machine; power falls back to
    // |pack V × I| from HAL when the UDS value is dead.
    final isCharging = svc.isCharging || hal.halChargingActive;
    // v0.2.17+216: четвёртая копия цепочки мощности ушла в определитель,
    // время — из него же (панель считала сама по 65.28 / мощность).
    final chargingPower = resolveChargePowerKw(hal, svc);
    final etaS80 = resolveEtaSeconds(hal, svc, targetPct: 80);
    final etaS100 = resolveEtaSeconds(hal, svc);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 5, child: _SocHero(
                soc: soc,
                // v0.1.32+131: user-selected SOC source (display/precise).
                socPrecise: resolveUiSocPct(hal, svc),
                rangeKm: rangeKm,
                // v0.2.42+241: ждём первый кадр остатка — прочерк.
                rangeWait: hal.useHalForRange && rangeKm == null,
                remaining: remainingEnergyLabel(hal))),
        const SizedBox(height: 12),
        Expanded(
          flex: 3,
          child: _PackVoltageHero(
            packFromCells: packFromCells,
            nominalV: packV,
            nominalInstV: packVInst,
            hvBusV: hvBus,
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          flex: 2,
          child: _ChargingPanel(
            isCharging: isCharging,
            powerKw: chargingPower,
            etaH80: etaS80 == null ? null : etaS80 / 3600.0,
            etaH100: etaS100 == null ? null : etaS100 / 3600.0,
            // v0.1.44+143 §A2: dongle-free fallback — same ΔSOC×capacity
            // formula from the HAL session anchor when the UDS figure is
            // dead (no dongle).
            chargedSession:
                svc.chargedThisSessionKwh ?? hal.halChargedThisSessionKwh,
            // v0.1.44+143 §A3: live session stats (honesty-nulls). SOC is
            // deliberately NOT resolveUiSocPct — it feeds the ETA math,
            // which stays on precise regardless of the display setting
            // (same rule as the phone banner, +131).
            socPct: hal.useHalForSoc ? hal.halSocPct : svc.socPrecisePct,
            socDeltaPct: hal.halChargeSessionSocDeltaPct,
            chargeCurrentA: hal.halFresh('pack_current')
                ? hal.halValue('pack_current')
                : null,
            packVoltageV: hal.halFresh('pack_voltage')
                ? hal.halValue('pack_voltage')
                : null,
            batteryTempC: hal.halBatteryTempC,
            // v0.2.39+238: «запасено за стоянку» — строкой до первой поездки.
            storedKwh: hal.halStoredEnergyKwh,
          ),
        ),
      ],
    );
  }
}

class _SocHero extends StatelessWidget {
  final double? soc;          // integer SOC from 790/0x0005 (fallback)
  final double? socPrecise;   // v0.1.21: precise SOC from 1FFD
  final double? rangeKm;
  // v0.2.42+241: запас ждёт первый кадр остатка (решение — в
  // HalTelemetryService.halRangeKm); строка с прочерком.
  final bool rangeWait;
  final String? remaining; // v0.2.52+251: remainingEnergyLabel
  const _SocHero(
      {this.soc,
      this.socPrecise,
      this.rangeKm,
      this.rangeWait = false,
      this.remaining});

  @override
  Widget build(BuildContext context) {
    // v0.1.21+3: prefer precise SOC, fall back to integer until 1FFD
    // has been polled at least once.
    final displaySoc = socPrecise ?? soc;
    final pct = displaySoc ?? 0;
    final color = pct < 20
        ? context.colors.fg.red
        : pct < 50
            ? context.colors.fg.orange
            : context.colors.fg.green;

    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(S.of('drv.soc'),
                style: TextStyle(
                    fontSize: 13, letterSpacing: 1.5, color: context.colors.fg.grey)),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  // v0.1.21+3: big integer + small fraction (FP-safe split
                  // in splitSocDigits). v0.1.32+131: integral values
                  // (SocSource.display) render with no suffix — "72".
                  splitSocDigits(displaySoc).$1,
                  style: TextStyle(
                      fontSize: 96,
                      fontWeight: FontWeight.w300,
                      color: color,
                      height: 1.0),
                ),
                if (splitSocDigits(displaySoc).$2.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      splitSocDigits(displaySoc).$2,
                      style: TextStyle(
                          fontSize: 48,
                          fontWeight: FontWeight.w300,
                          color: color,
                          height: 1.0),
                    ),
                  ),
                const SizedBox(width: 6),
                Padding(
                  padding: EdgeInsets.only(bottom: 18),
                  child:
                      Text('%', style: TextStyle(fontSize: 28, color: context.colors.fg.grey)),
                ),
                const Spacer(),
                if (rangeKm != null || rangeWait)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(S.of('dash.range'),
                            style: TextStyle(
                                fontSize: 12, color: context.colors.fg.grey)),
                        Text(rangeKm == null ? '~— km' : '~${rangeKm!.toInt()} km',
                            style: const TextStyle(
                                fontSize: 32, fontWeight: FontWeight.w300)),
                        if (remaining != null)
                          Text(remaining!,
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w400,
                                  color: context.colors.fg.white70)),
                      ],
                    ),
                  ),
              ],
            ),
            const Spacer(),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: pct / 100,
                minHeight: 10,
                backgroundColor: context.colors.bg.grey800,
                valueColor: AlwaysStoppedAnimation(color),
              ),
            ),
            // v0.1.45+144: removed the hardcoded "@ 14.4 kWh/100km ·
            // 65.28 kWh capacity" footer that lived here. Same reasoning
            // as the phone dashboard (+129, dashboard.dart): 14.4 is a
            // WLTP marketing figure not matching observed reality
            // (16-18 kWh/100km on this car), and the 65.28 kWh capacity
            // repeats a constant nobody needs at a glance. The phone screen dropped it two waves ago; the wide/
            // head-unit twin was missed until now.
          ],
        ),
      ),
    );
  }
}

class _PackVoltageHero extends StatelessWidget {
  /// v0.1.27+2: primary = pack voltage computed from average cell V × N
  /// (N = BMS-reported series cell count, 136 for BZ5).
  /// This is the most reliable live source (see ConnectionService
  /// `packVoltageFromCells` for rationale — hvBusV showed −83V offsets
  /// during DC fast charging, physically impossible).
  ///
  /// Side panel keeps the legacy sources for diagnostic visibility:
  ///   - HV bus (790/0x0015): downstream of contactor, useful for
  ///     debugging precharge sequence and seeing main-contactor drop.
  ///   - Nominal (740/0x0022): platform constant ~450V, kept as a
  ///     "platform identifier" reference.
  ///   - Nominal alt (740/0x0014): same idea, different source.
  final double? packFromCells; // primary live source
  final double? nominalV;      // was filteredV (740/0x0022)
  final double? nominalInstV;  // was instantV (740/0x0014)
  final double? hvBusV;        // HV bus downstream of contactor
  const _PackVoltageHero({
    this.packFromCells,
    this.nominalV,
    this.nominalInstV,
    this.hvBusV,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bolt, color: context.colors.fg.yellowAccent, size: 22),
                const SizedBox(width: 6),
                Text(S.of('dash.packv_live'),
                    style: TextStyle(
                        fontSize: 12,
                        letterSpacing: 1.5,
                        color: context.colors.fg.grey)),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  packFromCells != null
                      ? '${packFromCells!.toStringAsFixed(1)} V'
                      : '—',
                  style: TextStyle(
                      fontSize: 48,
                      fontWeight: FontWeight.w300,
                      color: context.colors.fg.yellowAccent,
                      height: 1.0),
                ),
                const Spacer(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (hvBusV != null) ...[
                      Text('HV BUS',
                          style: TextStyle(
                              fontSize: 11, color: context.colors.fg.grey)),
                      Text('${hvBusV!.toStringAsFixed(1)} V',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w300)),
                      const SizedBox(height: 6),
                    ],
                    if (nominalV != null) ...[
                      Text(S.of('dash.nominal'),
                          style: TextStyle(
                              fontSize: 11, color: context.colors.fg.grey)),
                      Text('${nominalV!.toStringAsFixed(1)} V',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w300,
                              color: context.colors.fg.white54)),
                    ],
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ChargingPanel extends StatelessWidget {
  final bool isCharging;
  final double powerKw;
  final double? chargedSession;
  // v0.1.44+143 §A3: live session stats (the wide twin of the phone
  // banner's additions, compacted to one FittedBox line — the panel lives
  // in a height-fixed Expanded slot). All honesty-nulls: an absent value
  // simply drops out of the line; the line itself is absent when empty.
  // ev_range deliberately NOT here (Q2: no).
  final double? socPct;
  final double? socDeltaPct;
  final double? chargeCurrentA;
  final double? packVoltageV;
  final double? batteryTempC;
  // v0.2.17+216: часы до 80 % и 100 % из resolveEtaSeconds, null = нет.
  final double? etaH80;
  final double? etaH100;
  // v0.2.39+238: запасено за стоянку по остатку BMS; null — строки нет.
  final double? storedKwh;
  const _ChargingPanel({
    this.storedKwh,
    required this.isCharging,
    required this.powerKw,
    this.chargedSession,
    this.etaH80,
    this.etaH100,
    this.socPct,
    this.socDeltaPct,
    this.chargeCurrentA,
    this.packVoltageV,
    this.batteryTempC,
  });

  @override
  Widget build(BuildContext context) {
    if (!isCharging) {
      return Card(
        color: context.colors.bg.grey900,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(Icons.bolt_outlined, color: context.colors.fg.grey, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(S.of('dash.not_charging'),
                        style: TextStyle(
                            color: context.colors.fg.grey,
                            letterSpacing: 1.0,
                            fontSize: 13)),
                    if (storedKwh != null)
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                            S.of('dash.stored').replaceFirst(
                                '{n}', storedKwh!.toStringAsFixed(1)),
                            maxLines: 1,
                            style: TextStyle(
                                color: context.colors.fg.lightBlueAccent,
                                fontSize: 15)),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    // v0.1.44+143 §A3: ETA to 80% (Q1 yes) and 100%. v0.2.17+216: числа
    // приходят из resolveEtaSeconds, здесь только формат.
    String fmtH(double h) {
      final hours = h.floor();
      final mins = ((h - hours) * 60).round();
      return hours > 0 ? '${hours}h ${mins}m' : '${mins}m';
    }

    final parts = <String>[
      if (storedKwh != null)
        S.of('dash.stored').replaceFirst('{n}', storedKwh!.toStringAsFixed(1)),
      if (socPct != null)
        '${socPct!.toStringAsFixed(1)}%'
            '${socDeltaPct != null ? ' (+${socDeltaPct!.toStringAsFixed(1)})' : ''}',
      if (chargeCurrentA != null) '${chargeCurrentA!.toStringAsFixed(1)} A',
      if (packVoltageV != null) '${packVoltageV!.toStringAsFixed(0)} V',
      if (batteryTempC != null) '${batteryTempC!.toStringAsFixed(0)}°C',
      if (etaH80 != null) '→80% ${fmtH(etaH80!)}',
      if (etaH100 != null) '→100% ${fmtH(etaH100!)}',
    ];
    final statsLine = parts.isEmpty ? null : parts.join(' · ');

    return Card(
      color: context.colors.bg.indigo900,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.bolt, color: context.colors.fg.amber, size: 32),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(S.of('dash.charging'),
                          style: TextStyle(
                              letterSpacing: 1.5,
                              color: context.colors.fg.amber,
                              fontSize: 12)),
                      Text(
                        powerKw > 0.1
                            ? '${powerKw.toStringAsFixed(1)} kW'
                            : S.of('dash.connected'),
                        style: const TextStyle(
                            fontSize: 24, fontWeight: FontWeight.w400),
                      ),
                    ],
                  ),
                ),
                if (chargedSession != null && chargedSession! > 0.05)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(S.of('dash.this_session'),
                          style: TextStyle(
                              fontSize: 11, color: context.colors.fg.lightBlueAccent)),
                      // v0.2.37+236: один знак, как на экране зарядки.
                      Text('${chargedSession!.toStringAsFixed(1)} kWh',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w400)),
                    ],
                  ),
              ],
            ),
            if (statsLine != null) ...[
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(statsLine,
                    style: TextStyle(
                        fontSize: 12, color: context.colors.fg.white.withOpacity(0.7))),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ──────────────────────────── Middle column ────────────────────────────────

class _MiddleColumn extends StatelessWidget {
  final ConnectionService svc;
  const _MiddleColumn({required this.svc});

  @override
  Widget build(BuildContext context) {
    // v0.1.29+66/+91: gear/speed/SOH/temp/odo prefer HAL when fresh (all
    // live-verified vs cluster); declared first so the resolvers below can
    // use it.
    final hal = context.watch<HalTelemetryService>();
    // v0.1.29+104: SOH precedence — independent coulomb-counted estimate
    // (svc.sohAhPct, bare %) first; else HAL BigData SOH (bare %, unchanged);
    // else BMS 0x0029 tagged "(BMS)". sohDisplay is the formatted string.
    // v0.1.29+105: HAL coulomb-counted SOH (dongle-free) is preferred ahead of
    // the UDS coulomb estimate, then the HAL BigData (0x02D3) SOH, then BMS.
    final double? sohAh = hal.halSohAhPct ?? svc.sohAhPct;
    final double? sohHal = hal.useHalForSoh ? hal.halSoh : null;
    final double? sohBms = svc.readNumeric('790', '0029');
    final String sohDisplay = sohAh != null
        ? '${sohAh.round()}%'
        : (sohHal != null
            ? '${sohHal.toInt()}%'
            : (sohBms != null ? '${sohBms.toInt()}% (BMS)' : '—'));
    // v0.1.43+142 §2: card subtitle date, same ladder as the percent —
    // the date belongs to the source whose value is shown. HAL-BigData /
    // BMS fallbacks (no Ah estimate) → no subtitle.
    final DateTime? sohDate = hal.halSohAhPct != null
        ? hal.halSohComputedAt
        : (svc.sohAhPct != null ? svc.sohComputedAt : null);
    // v0.2.3+202: подписи две, а не одна. Есть своя оценка — дата, как
    // раньше. Нет — строка о том, чего для неё не хватает, потому что в
    // самой ячейке в этот момент стоит число машины, и без объяснения
    // непонятно, чьё оно и почему сменилось.
    final String? sohSub = sohDate != null
        ? S.of('soh.computed_at').replaceFirst('{age}', _relTime(sohDate))
        : sohMissingReasonText(
            minDeltaSocPct: hal.halSohMinDeltaSocPct,
            lastDeltaSocPct:
                hal.halSohRejectedDeltaSoc ?? svc.sohRejectedDeltaSoc,
          );
    // v0.1.43+142 §2: one-shot "SOH recomputed" SnackBar (variant A).
    _maybeShowSohSnack(context, hal, svc);
    final tempRaw = hal.useHalForBatteryTemp
        ? hal.halBatteryTempC
        : svc.readNumeric('790', '002F');
    final odo =
        hal.useHalForOdometer ? hal.halOdometerKm : svc.readNumeric('791', '0026');
    // v0.1.29+91: the "Cycles" cell (790/0B02) was a meaningless static
    // counter on this vehicle (never changed; not charge cycles) — replaced
    // by lifetime cumulative drive energy (kWh), SUM over all trips, same in
    // both sources (HAL trips are now persisted too). Null → "—".
    // ── СОПРОТИВЛЕНИЕ ИЗОЛЯЦИИ ВМЕСТО «ЭНЕРГИЯ ВСЕГО». v0.2.0+199 ──
    //
    // Решение владельца 10.08. «Энергия всего» — накопительный итог,
    // который меняется на десятые за поездку и ни о чём не спрашивает.
    // Изоляция — показатель безопасности: она отвечает на вопрос, не
    // пробивает ли высокое напряжение на кузов, и мы её уже читаем со
    // штатной системы слежения машины.
    //
    // Сама цифра без опоры бесполезна: 15 МОм — это много или мало,
    // владелец знать не обязан. Поэтому рядом идёт короткая оценка
    // относительно того, что для ЭТОЙ машины обычно (см.
    // refreshInsulationBaseline).
    final insulation = hal.useHalForInsulation ? hal.halInsulationMOhm : null;
    final insulBase = hal.insulationBaselineMOhm;
    // v0.1.29+91: inverter temp from HAL (0x3DB00008) for the PDU slot in
    // halOnly — the PDU UDS DIDs (740/0010-0011) need the dongle, so without
    // it that card was blank. With the dongle the card keeps showing PDU
    // T1/T2 exactly as before (the card itself switches on halInvActive).
    final halInvActive = hal.useHalForInverterTemp;
    final inverterTempC = hal.halInverterTempC;
    final gear = hal.useHalForGear
        ? hal.halGear
        : svc.readNumeric('791', '0009');
    final parkingEngaged = svc.parkingPawlEngaged;
    // v0.1.29+116: HAL→OBD2 like the right column — the gear hero goes
    // amber during a dongle-free charge too.
    final isCharging = svc.isCharging || hal.halChargingActive;
    // v0.1.22: new live signals exposed on wide dashboard.
    final vehicleSpeed =
        hal.useHalForSpeed ? hal.halSpeedKmh : svc.vehicleSpeedKmh;
    final pduTemp1 = svc.readNumeric('740', '0010');
    final pduTemp2 = svc.readNumeric('740', '0011');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // v0.1.4 hotfix: replaced GridView.count(childAspectRatio:...) with
        // manual Row/Column nesting because GridView with a fixed aspect ratio
        // inside Expanded leaves vertical empty space when the available height
        // is larger than (width / aspect) * rows. With Expanded+flex on rows,
        // cells grow to fill exactly the available space.
        //
        // v0.1.22: extended from 2 rows to 3 rows to accommodate Speed
        // and PDU temps. Flex bumped 5→7 so each cell stays roughly the
        // same height as before (cells: ~5/8 of column = 62 % → ~7/10 = 70 %,
        // ceded from gear hero panel which was previously oversized).
        Expanded(
          flex: 7,
          child: Column(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: _SmallMetricCard(
                        icon: Icons.favorite,
                        color: context.colors.fg.green,
                        label: 'SOH',
                        value: sohDisplay,
                        sub: sohSub,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _SmallMetricCard(
                        icon: Icons.thermostat,
                        color: context.colors.fg.orange,
                        label: S.of('dash.battery'),
                        value:
                            tempRaw != null ? '${tempRaw.toInt()}°C' : '—',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: _SmallMetricCard(
                        icon: Icons.speed,
                        color: context.colors.fg.blue,
                        label: S.of('dash.odometer'),
                        value: odo != null ? odo.toStringAsFixed(1) : '—',
                        unit: 'km',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _SmallMetricCard(
                        icon: Icons.shield_outlined,
                        color: _insulColor(context.colors, insulation, insulBase, isCharging),
                        label: S.of('dash.insulation'),
                        value: insulation != null
                            ? insulation.toStringAsFixed(1)
                            : '—',
                        unit: 'MΩ',
                        sub: _insulNote(insulation, insulBase, isCharging),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // v0.1.22: third row — Speed + PDU heatsink temperatures.
              // Speed gets the cyan accent matching the phone dashboard.
              // PDU temps share a single card to save width (two values
              // alongside each other with a divider).
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: _SmallMetricCard(
                        icon: Icons.directions_car_filled,
                        color: context.colors.fg.cyanAccent,
                        label: S.of('drv.speed'),
                        value: vehicleSpeed != null
                            ? vehicleSpeed.toStringAsFixed(0)
                            : '—',
                        unit: 'km/h',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      // v0.1.29+91: halOnly → inverter temp (HAL); with dongle
                      // → PDU T1/T2 as before. PDU has no HAL source, so the
                      // slot carries the nearest available power-electronics
                      // temperature instead of a blank when there's no dongle.
                      child: halInvActive
                          ? _SmallMetricCard(
                              icon: Icons.thermostat,
                              color: context.colors.fg.deepOrangeAccent,
                              label: S.of('dash.inverter'),
                              value: inverterTempC != null
                                  ? '${inverterTempC.toInt()}°C'
                                  : '—',
                            )
                          : _PduTempsCard(t1: pduTemp1, t2: pduTemp2),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          flex: 3,
          child: _GearHero(
            gear: gear,
            parkingEngaged: parkingEngaged,
            isCharging: isCharging,
          ),
        ),
      ],
    );
  }
}

/// Цвет плитки изоляции. v0.2.0+199.
///
/// Пороги — доли от СОБСТВЕННОЙ нормы машины, а не от норматива:
/// норматив ISO 6469-3 (100 Ом на вольт, у нас это 0,045 МОм) ниже
/// обычных показаний в триста раз, и светофор от него был бы вечно
/// зелёным.
///
/// Абсолютный низ всё же есть: 0,25 МОм. Это ещё впятеро выше требования
/// для постоянного тока, но уже ниже требования для переменного — то
/// есть такая машина небезопасна на зарядке независимо от того, к чему
/// она привыкла.
///
/// На зарядке не тревожим: просадка там законна, через станцию
/// добавляется параллельный путь. Поле 06.08 — 7,5 МОм прямо в зарядной
/// сессии при обычных пятнадцати.
/// Приговор по изоляции. ОДНО место, где живут пороги.
///
/// Найдено собственной ревизией до поля: первая редакция считала пороги
/// ДВАЖДЫ — отдельно для цвета, отдельно для подписи. Они уже успели
/// разойтись: при падении ниже 0,25 МОм на зарядке цвет становился
/// красным, а подпись говорила «на зарядке просадка обычна». Экран
/// противоречил сам себе.
///
/// Теперь приговор один, а цвет и подпись — два его прочтения.
enum _Insul { unknown, learning, charging, normal, watch, alarm }

_Insul _insulVerdict(double? mOhm, double? base, bool charging) {
  if (mOhm == null) return _Insul.unknown;
  // Абсолютный низ сильнее всего остального, включая зарядку. 0,25 МОм
  // ещё впятеро выше требования ISO 6469-3 для постоянного тока, но уже
  // ниже требования для переменного — такая машина небезопасна на
  // зарядке независимо от того, к чему она привыкла.
  if (mOhm < 0.25) return _Insul.alarm;
  // Просадка на зарядке законна: через станцию добавляется параллельный
  // путь. Поле 06.08 — 7,5 МОм прямо в зарядной сессии при обычных
  // пятнадцати. Тревожить тут значило бы приучить не верить тревоге.
  if (charging) return _Insul.charging;
  if (base == null) return _Insul.learning;
  if (mOhm < base * 0.25 || mOhm < 1.0) return _Insul.alarm;
  if (mOhm < base * 0.5) return _Insul.watch;
  return _Insul.normal;
}

Color _insulColor(AppColors colors, double? mOhm, double? base, bool charging) {
  switch (_insulVerdict(mOhm, base, charging)) {
    case _Insul.unknown:
      return colors.fg.grey;
    case _Insul.alarm:
      return colors.fg.redAccent;
    case _Insul.watch:
      return colors.fg.amber;
    case _Insul.learning:
    case _Insul.charging:
    case _Insul.normal:
      return colors.fg.lightGreenAccent;
  }
}

/// Подпись под числом изоляции — короткая и на человеческом языке.
String? _insulNote(double? mOhm, double? base, bool charging) {
  switch (_insulVerdict(mOhm, base, charging)) {
    case _Insul.unknown:
      return null;
    case _Insul.learning:
      return S.of('dash.insul_learning');
    case _Insul.charging:
      return S.of('dash.insul_charging');
    case _Insul.normal:
      return S.of('dash.insul_normal');
    case _Insul.watch:
      return S.of('dash.insul_watch');
    case _Insul.alarm:
      return S.of('dash.insul_alarm');
  }
}

class _SmallMetricCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String value;
  final String? unit;
  // v0.1.43+142 §2: optional small grey line under the value (SOH card
  // "estimate: N min ago"). Null = no extra line, layout unchanged.
  final String? sub;
  const _SmallMetricCard({
    required this.icon,
    required this.color,
    required this.label,
    required this.value,
    this.unit,
    this.sub,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 20),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 11,
                          letterSpacing: 0.8,
                          color: context.colors.fg.grey),
                      overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
            const Spacer(),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(value,
                      style: const TextStyle(
                          fontSize: 32, fontWeight: FontWeight.w300)),
                  if (unit != null) ...[
                    const SizedBox(width: 4),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Text(unit!,
                          style: TextStyle(
                              fontSize: 13, color: context.colors.fg.grey)),
                    ),
                  ],
                ],
              ),
            ),
            // v0.1.43+142 §2: the optional sub line, small and grey.
            if (sub != null)
              Text(sub!,
                  style:
                      TextStyle(fontSize: 10, color: context.colors.fg.grey600),
                  overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }
}

/// v0.1.43+142 §2: private relative-time formatter — the 12-line duplicate
/// precedent (+139/settings), rel.* keys shared.
String _relTime(DateTime t) {
  final diff = DateTime.now().difference(t);
  if (diff.inSeconds < 60) {
    return S.of('rel.s_ago').replaceFirst('{n}', '${diff.inSeconds}');
  }
  if (diff.inMinutes < 60) {
    return S.of('rel.m_ago').replaceFirst('{n}', '${diff.inMinutes}');
  }
  if (diff.inHours < 24) {
    return S.of('rel.h_ago').replaceFirst('{n}', '${diff.inHours}');
  }
  return S.of('rel.d_ago').replaceFirst('{n}', '${diff.inDays}');
}

/// v0.1.43+142 §2: one-shot "SOH recomputed" SnackBar — same contract as
/// the dashboard.dart copy (synchronous silent take in build so the
/// IndexedStack twin can't double-fire; snack shown post-frame).
void _maybeShowSohSnack(BuildContext context, HalTelemetryService hal,
    ConnectionService svc) {
  final halFresh = hal.takeSohFreshlyComputedAt();
  final udsFresh = svc.takeSohFreshlyComputedAt();
  if (halFresh == null && udsFresh == null) return;
  final double? pct = hal.halSohAhPct ?? svc.sohAhPct;
  if (pct == null) return;
  final msg = S
      .of('soh.recomputed_snack')
      .replaceFirst('{pct}', pct.toStringAsFixed(1));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  });
}

/// v0.1.22: dual-temperature card for PDU heatsinks (740/0x0010 + 0x0011).
/// Layout: two values side-by-side with a thin divider, label "PDU".
/// Each gets its own color via the same threshold gradient as phone
/// dashboard's _pduTempColor.
class _PduTempsCard extends StatelessWidget {
  final double? t1;
  final double? t2;
  const _PduTempsCard({this.t1, this.t2});

  Color _color(AppColors colors, double t) {
    if (t < 35) return colors.fg.lightBlueAccent;
    if (t < 45) return colors.fg.greenAccent;
    if (t < 55) return colors.fg.yellowAccent;
    if (t < 65) return colors.fg.orangeAccent;
    return colors.fg.redAccent;
  }

  Widget _half(AppColors colors, double? t, String label) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 10, color: colors.fg.grey, letterSpacing: 0.5)),
          const Spacer(),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  t != null ? t.toInt().toString() : '—',
                  style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w300,
                      color: t != null ? _color(colors, t) : colors.fg.grey),
                ),
                const SizedBox(width: 2),
                Padding(
                  padding: EdgeInsets.only(bottom: 4),
                  child: Text('°C',
                      style: TextStyle(fontSize: 11, color: colors.fg.grey)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.device_thermostat, color: context.colors.fg.orangeAccent, size: 20),
                SizedBox(width: 6),
                Text('PDU',
                    style: TextStyle(
                        fontSize: 11,
                        letterSpacing: 0.8,
                        color: context.colors.fg.grey)),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Row(
                children: [
                  _half(context.colors, t1, 'T1'),
                  Container(
                    width: 1,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    color: context.colors.bg.grey800,
                  ),
                  _half(context.colors, t2, 'T2'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GearHero extends StatelessWidget {
  final double? gear;
  final bool? parkingEngaged;
  final bool isCharging;
  const _GearHero({this.gear, this.parkingEngaged, required this.isCharging});

  @override
  Widget build(BuildContext context) {
    final gearStr = _gearStr(gear);
    final gearColor = _gearColor(context.colors, gear, parkingEngaged, isCharging);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(S.of('dash.gear_hdr'),
                      style: TextStyle(
                          fontSize: 11,
                          letterSpacing: 1.5,
                          color: context.colors.fg.grey)),
                  Expanded(
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(gearStr,
                            style: TextStyle(
                                fontSize: 84,
                                fontWeight: FontWeight.w300,
                                color: gearColor,
                                height: 1.0)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 3,
              child: _ParkingPawlBlock(engaged: parkingEngaged),
            ),
          ],
        ),
      ),
    );
  }

  String _gearStr(double? g) {
    if (g == null) return '—';
    return switch (g.toInt()) {
      1 => 'P',
      2 => 'R',
      3 => 'N',
      4 => 'D',
      _ => '?',
    };
  }

  Color _gearColor(AppColors colors, double? g, bool? engaged, bool isCharging) {
    if (g == null) return colors.fg.grey;
    if (engaged == true) return colors.fg.lightBlueAccent;
    if (isCharging) return colors.fg.amber;
    return switch (g.toInt()) {
      1 => colors.fg.lightBlueAccent,
      2 => colors.fg.redAccent,
      3 => colors.fg.orangeAccent,
      4 => colors.fg.greenAccent,
      _ => colors.fg.grey,
    };
  }
}

class _ParkingPawlBlock extends StatelessWidget {
  final bool? engaged;
  const _ParkingPawlBlock({this.engaged});

  @override
  Widget build(BuildContext context) {
    if (engaged == null) {
      return const SizedBox.shrink();
    }
    final eng = engaged!;
    return Container(
      decoration: BoxDecoration(
        color: eng ? context.colors.bg.green900 : context.colors.bg.grey800,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(eng ? Icons.lock : Icons.lock_open,
              color: eng ? context.colors.fg.greenAccent : context.colors.fg.grey,
              size: 28),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(eng
                        ? S.of('dash.pawl_engaged')
                        : S.of('dash.pawl_released'),
                    style: TextStyle(
                        fontSize: 12,
                        letterSpacing: 1.0,
                        color: eng ? context.colors.fg.greenAccent : context.colors.fg.grey)),
                Text(eng
                        ? S.of('dash.pawl_engaged_sub')
                        : S.of('dash.pawl_released_sub'),
                    style: TextStyle(fontSize: 11, color: context.colors.fg.grey)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────── Right column ────────────────────────────────

class _RightColumn extends StatelessWidget {
  final ConnectionService svc;
  const _RightColumn({required this.svc});

  @override
  Widget build(BuildContext context) {
    final modules = svc.moduleSnapshots;
    final cellCount = svc.packCellCount;
    final moduleCount = svc.packModuleCount;
    // v0.1.6: prefer new getters (read via _pollExtraDids) over readNumeric
    // (which fails because cells category is filtered out of _pollEcu).
    // Fallback to readNumeric in case future versions add proper polling.
    final minV = svc.globalMinCellMv?.toDouble()
        ?? svc.readNumeric('790', '002B');
    final maxV = svc.globalMaxCellMv?.toDouble()
        ?? svc.readNumeric('790', '002D');
    final minIdx = svc.globalMinCellIndex;
    final maxIdx = svc.globalMaxCellIndex;
    // v0.1.29+66: same SOC resolution as the hero (HAL cluster % first).
    final hal = context.watch<HalTelemetryService>();
    // v0.1.32+131: deliberately NOT resolveUiSocPct — this SOC feeds the
    // spread-quality classifier thresholds (math), not a displayed digit.
    final soc = (hal.useHalForSoc ? hal.halSocPct : svc.socPrecisePct)
        ?? svc.readNumeric('790', '0005')
        ?? 50;

    // v0.1.29+103: HAL cumulative branch. In halOnly without a dongle the
    // OBD2 cell extremes (globalMin/MaxCellMv) and per-module snapshots are
    // empty, so pre-+103 this panel showed "Pack extremes: loading…" forever
    // plus an empty M1–M10 list (observed 2026-06-29). When the recon BMS
    // min/max pair is available (dongle-free), feed extremes from HAL and
    // HIDE the per-module list entirely (HAL has no per-module data — it is
    // UDS-only). The +102 _HalCumulativeView in cells.dart is kept as-is in
    // case a per-module HAL source is ever found.
    final halCumulative = hal.useHalForCellSpread;
    // v0.2.41+240: минимум и максимум — из той же пары, что и разброс на
    // «Вождении» и «Батарее» ([HalTelemetryService.halCellTripleForDisplay]).
    final cellPair = halCumulative ? hal.halCellTripleForDisplay : null;
    final exMinV = halCumulative ? cellPair?.minMv : minV;
    final exMaxV = halCumulative ? cellPair?.maxMv : maxV;
    final exMinIdx = halCumulative ? hal.halCellIdxLowest?.toInt() : minIdx;
    final exMaxIdx = halCumulative ? hal.halCellIdxHighest?.toInt() : maxIdx;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PackExtremesPanel(
          minV: exMinV,
          maxV: exMaxV,
          minIdx: exMinIdx,
          maxIdx: exMaxIdx,
          cellCount: cellCount ?? 136,
          socPct: soc,
          // v0.2.42+241: HAL живой — нет пары даёт прочерки в своей
          // разметке, а не карточку «загрузка».
          live: halCumulative,
        ),
        const SizedBox(height: 12),
        // Per-module list: OBD2 only. In HAL cumulative mode show a compact
        // pack-temperature panel instead (single number — no per-module temp
        // via HAL), so the column isn't an empty M1–M10 skeleton.
        if (halCumulative)
          _HalPackTempPanel(hal: hal)
        else
          Expanded(
            child: _ModulesListPanel(
              modules: modules,
              moduleCount: moduleCount ?? 10,
            ),
          ),
        const SizedBox(height: 12),
        // v0.1.29+100: tap-through to the Status screen with a live health
        // glance (no errors / N errors / —). Reads the car_status provider
        // itself (head-unit only); on a phone the card simply hides. Fixed
        // height so it doesn't steal flex from the modules list.
        const StatusEntryCard(),
      ],
    );
  }
}

/// v0.1.29+100: compact head-unit health glance + tap-through to the
/// Status screen. Owns a [CarStatusService] (fetch on build and once a
/// minute) because the card lives permanently on the dashboard while the
/// full Status screen owns its own service instance. Head-unit only (BZ5
/// here, BZ3 in driver_view_tall.dart since v0.2.53+252); if the provider
/// is absent the card renders nothing (shrinks to zero height).
///
/// v0.2.53+252: новые неисправности названы словами, а не числом.
class StatusEntryCard extends StatefulWidget {
  const StatusEntryCard({super.key});

  @override
  State<StatusEntryCard> createState() => _StatusEntryCardState();
}

class _StatusEntryCardState extends State<StatusEntryCard> {
  final CarStatusService _service = CarStatusService();
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _service.refresh();
    // v0.2.52+251: раньше — один запрос на жизнь карточки, и неисправность,
    // появившаяся в дороге, ждала следующего открытия экрана.
    _poll = Timer.periodic(
        const Duration(minutes: 1), (_) => _service.refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _service.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _service,
      builder: (context, _) {
        final st = _service.status;
        // Provider absent (phone / refused) → nothing to show on the
        // dashboard. The Status screen itself shows the honest empty state;
        // the glance card just stays out of the way.
        if (!st.available) return const SizedBox.shrink();

        final healthy = st.isHealthy;
        final unknown = !st.hasHealthSignal;
        final n = st.faultCount;

        final Color bg;
        final Color fg;
        final IconData icon;
        final String title;
        final String sub;

        if (unknown) {
          bg = context.colors.bg.grey.withValues(alpha: 0.15);
          fg = context.colors.fg.grey;
          icon = Icons.help_outline;
          title = S.of('status.entry.title');
          sub = S.of('status.health.unknown');
        } else if (healthy) {
          bg = context.colors.bg.green.withValues(alpha: 0.15);
          fg = context.colors.fg.green;
          icon = Icons.check_circle;
          title = S.of('status.entry.title');
          // "no errors · to service N km" — compact one-liner.
          final remTxt = _remainingText(context, st);
          sub = remTxt == null
              ? S.of('status.health.ok')
              : '${S.of('status.health.ok')} · $remTxt';
        } else if (!st.tableApplies && !st.allIssuesKnown) {
          // Без таблицы (BZ3) неизвестно, дверь это или тормоза: видно, но без
          // красного.
          bg = context.colors.bg.orange.withValues(alpha: 0.15);
          fg = context.colors.fg.orangeAccent;
          icon = Icons.info_outline;
          title = S.of('status.health.codes');
          sub = [
            for (final i in st.newFaults)
              carIssueShort(i.id, tableApplies: false)
          ].join('; ');
        } else if (st.allIssuesKnown) {
          bg = context.colors.bg.orange.withValues(alpha: 0.15);
          fg = context.colors.fg.orangeAccent;
          icon = Icons.warning_amber;
          title = S.of('status.entry.title');
          sub = S.of('status.health.known_sub').replaceFirst('{n}', '$n');
        } else {
          bg = context.colors.bg.red.withValues(alpha: 0.15);
          fg = context.colors.fg.redAccent;
          icon = Icons.error;
          title = S.of('status.entry.title');
          final names = [
            for (final i in st.newFaults)
              carIssueShort(i.id, tableApplies: st.tableApplies)
          ];
          sub = names.isEmpty
              ? S
                  .of('status.health.fault_sub')
                  .replaceFirst('{n}', '${n ?? '?'}')
              : names.join('; ');
        }

        return Card(
          color: bg,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const StatusScreen()),
            ).then((_) {
              // Отметка «известная» ставится там — перечитать.
              if (mounted) _service.refresh();
            }),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(icon, size: 28, color: fg),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(title,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: fg)),
                        const SizedBox(height: 1),
                        Text(sub,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12,
                                color: fg.withValues(alpha: 0.85))),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 22, color: fg),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String? _remainingText(BuildContext context, CarStatus st) {
    final hal = context.read<HalTelemetryService>();
    final svc = context.read<ConnectionService>();
    final odo =
        hal.useHalForOdometer ? hal.halOdometerKm : svc.readNumeric('791', '0026');
    final rem = st.remainingKmToService(odo);
    if (rem == null) return null;
    return S
        .of(rem < 0 ? 'status.entry.overdue' : 'status.entry.to_service')
        .replaceFirst('{km}', _grouped(rem.abs()));
  }

  static String _grouped(int n) {
    final s = n.abs().toString();
    final buf = StringBuffer(n < 0 ? '-' : '');
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write('\u202F');
      buf.write(s[i]);
    }
    return buf.toString();
  }
}

class _PackExtremesPanel extends StatelessWidget {
  final double? minV;
  final double? maxV;
  final int? minIdx;
  final int? maxIdx;
  final int cellCount;
  final double socPct;

  /// v0.2.42+241: источник живой (HAL, обе границы приходят). Пары нет —
  /// панель остаётся в своей разметке с «—» в минимуме, максимуме и
  /// разбросе; серая карточка «загрузка» — только когда данных нет вовсе.
  /// До +241 пауза пары дольше 10 с меняла панель на карточку, и разметка
  /// экрана прыгала.
  final bool live;
  const _PackExtremesPanel({
    this.minV,
    this.maxV,
    this.minIdx,
    this.maxIdx,
    required this.cellCount,
    required this.socPct,
    this.live = false,
  });

  /// Same SOC-aware thresholds as cells.dart _PackExtremesCard and
  /// dashboard.dart _CellsSummaryCard. Keep in sync.
  ({String label, Color color}) _classifySpread(AppColors colors, int spread, double soc) {
    int excellent, good, fair;
    if (soc >= 90) {
      excellent = 50; good = 100; fair = 150;
    } else if (soc < 30) {
      excellent = 10; good = 20; fair = 40;
    } else {
      excellent = 20; good = 40; fair = 80;
    }
    if (spread <= excellent) {
      return (label: S.of('dash.excellent'), color: colors.fg.green);
    }
    if (spread <= good) {
      return (label: S.of('dash.good'), color: colors.fg.lightGreen);
    }
    if (spread <= fair) {
      return (label: S.of('dash.fair'), color: colors.fg.orange);
    }
    return (label: S.of('dash.check'), color: colors.fg.red);
  }

  @override
  Widget build(BuildContext context) {
    final hasPair = minV != null && maxV != null;
    if (!hasPair && !live) {
      return Card(
        color: context.colors.bg.grey900,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Text(S.of('dash.pack_extremes_loading'),
              style: TextStyle(color: context.colors.fg.grey, fontSize: 13)),
        ),
      );
    }
    final int? spread = hasPair ? (maxV! - minV!).round() : null;
    final ({String label, Color color}) quality = spread == null
        ? (label: ' ', color: context.colors.fg.grey)
        : _classifySpread(context.colors, spread, socPct);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.battery_full,
                    color: context.colors.fg.lightBlueAccent, size: 18),
                const SizedBox(width: 6),
                Text(S
                        .of('dash.pack_extremes')
                        .replaceFirst('{n}', '$cellCount'),
                    style: TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.0,
                        color: context.colors.fg.grey)),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                    child: _ExtremeTile(
                  label: S.of('dash.min_hdr'),
                  valueMv: hasPair ? minV!.toInt() : null,
                  cellIdx: hasPair ? minIdx : null,
                )),
                Expanded(
                    child: _ExtremeTile(
                  label: S.of('dash.max_hdr'),
                  valueMv: hasPair ? maxV!.toInt() : null,
                  cellIdx: hasPair ? maxIdx : null,
                )),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Δ',
                          style:
                              TextStyle(fontSize: 11, color: context.colors.fg.grey)),
                      const SizedBox(height: 2),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(spread == null ? '—' : '$spread',
                              style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w400,
                                  color: quality.color)),
                          Padding(
                            padding: EdgeInsets.only(bottom: 3, left: 3),
                            child: Text('mV',
                                style: TextStyle(
                                    fontSize: 11, color: context.colors.fg.grey)),
                          ),
                        ],
                      ),
                      Text(quality.label,
                          style: TextStyle(
                              fontSize: 11,
                              color: quality.color,
                              letterSpacing: 0.3)),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ExtremeTile extends StatelessWidget {
  final String label;
  final int? valueMv; // v0.2.42+241: null — «—»
  final int? cellIdx;
  const _ExtremeTile({
    required this.label,
    required this.valueMv,
    this.cellIdx,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: context.colors.fg.grey)),
        const SizedBox(height: 2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(valueMv == null ? '—' : '$valueMv',
                style: const TextStyle(
                    fontSize: 24, fontWeight: FontWeight.w400)),
            Padding(
              padding: EdgeInsets.only(bottom: 3, left: 3),
              child: Text('mV',
                  style: TextStyle(fontSize: 11, color: context.colors.fg.grey)),
            ),
          ],
        ),
        Text(cellIdx != null
                ? S.of('dash.cell_n').replaceFirst('{n}', '$cellIdx')
                : S.of('dash.cell_dash'),
            style: TextStyle(
                fontSize: 11, color: context.colors.fg.grey, letterSpacing: 0.3)),
      ],
    );
  }
}

// v0.1.29+103: compact pack-temperature panel shown in HAL cumulative mode
// in place of the per-module M1–M10 list (which has no HAL data source).
// Single pack number from battery_temp_bigdata (0x044C b[12], the +101 fix),
// resolved via useHalForBatteryTemp like the battery hero.
class _HalPackTempPanel extends StatelessWidget {
  final HalTelemetryService hal;
  const _HalPackTempPanel({required this.hal});

  @override
  Widget build(BuildContext context) {
    final t = hal.useHalForBatteryTemp ? hal.halBatteryTempC : null;
    // v0.1.43+142 §1: insulation resistance under the pack temperature —
    // same gate + colour rule as the cells.dart row (HAL-only, honesty:
    // no value flowing → no line at all; red below 1.0 MΩ, no scale).
    final double? insulationMOhm =
        hal.useHalForInsulation ? hal.halInsulationMOhm : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(S.of('cells.pack_temp'),
                    style: TextStyle(
                        fontSize: 11, letterSpacing: 1.0, color: context.colors.fg.grey)),
                Text(t == null ? '—' : '+${t.toInt()}°C',
                    style: const TextStyle(
                        fontSize: 20, fontWeight: FontWeight.w500)),
              ],
            ),
            if (insulationMOhm != null) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(S.of('cells.insulation'),
                      style: TextStyle(
                          fontSize: 11,
                          letterSpacing: 1.0,
                          color: context.colors.fg.grey)),
                  Text('${insulationMOhm.toStringAsFixed(1)} MΩ',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color:
                              insulationMOhm < 1.0 ? context.colors.fg.red : null)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ModulesListPanel extends StatelessWidget {
  final List<ModuleSnapshot> modules;
  final int moduleCount;
  const _ModulesListPanel({required this.modules, required this.moduleCount});

  @override
  Widget build(BuildContext context) {
    // Compute global temp range once for color normalization
    final reportedTemps = <double>[];
    for (final m in modules) {
      if (m.temp1C != null) reportedTemps.add(m.temp1C!);
      if (m.temp2C != null) reportedTemps.add(m.temp2C!);
    }
    double? tmin, tmax;
    if (reportedTemps.isNotEmpty) {
      tmin = reportedTemps.reduce((a, b) => a < b ? a : b);
      tmax = reportedTemps.reduce((a, b) => a > b ? a : b);
    }

    // v0.1.29+4: mirror the neighbour-fallback logic from cells.dart
    // (introduced in v0.1.27+1) so modules without their own temp sensor
    // (M6 on BZ5 is structural, no sensor by design) get the colour of
    // the nearest sensored module instead of an empty grey-bordered
    // rectangle. Search backward first (M6 borrows M5), then forward
    // as a safety net for the unlikely case where module index 0 lacks
    // a sensor. The fallback affects ONLY the bar colour — the row
    // identity (M6 label, mV range) stays unambiguous.
    final fallbackTemps = <double?>[];
    for (int i = 0; i < modules.length; i++) {
      double? fallback;
      if (!modules[i].hasAnyTemp) {
        for (int j = i - 1; j >= 0; j--) {
          final t = modules[j].avgTemp;
          if (t != null) { fallback = t; break; }
        }
        if (fallback == null) {
          for (int j = i + 1; j < modules.length; j++) {
            final t = modules[j].avgTemp;
            if (t != null) { fallback = t; break; }
          }
        }
      }
      fallbackTemps.add(fallback);
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(S
                        .of('dash.modules_hdr')
                        .replaceFirst('{n}', '$moduleCount'),
                    style: TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.0,
                        color: context.colors.fg.grey)),
              ],
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                physics: const ClampingScrollPhysics(),
                itemCount: modules.length,
                itemBuilder: (context, i) {
                  return _ModuleRow(
                    module: modules[i],
                    tempMin: tmin,
                    tempMax: tmax,
                    fallbackTempC: fallbackTemps[i],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModuleRow extends StatelessWidget {
  final ModuleSnapshot module;
  final double? tempMin;
  final double? tempMax;
  /// v0.1.29+4: temperature borrowed from a neighbouring module for
  /// colour purposes only. Used when the module has no temp sensor
  /// (M6 on BZ5). Null when not applicable.
  final double? fallbackTempC;
  const _ModuleRow({
    required this.module,
    this.tempMin,
    this.tempMax,
    this.fallbackTempC,
  });

  @override
  Widget build(BuildContext context) {
    final temp = module.avgTemp;
    // v0.1.29+4: hasTemp now true when EITHER the module reports its own
    // temp OR a neighbour fallback is available. Effect: the bar gets
    // filled with the (borrowed) colour instead of showing an empty
    // grey-bordered rectangle. Bars from real sensors and bars from
    // fallback render identically — matches the Cells screen behaviour.
    final tempForColor = temp ?? fallbackTempC;
    final hasTemp = tempForColor != null;

    Color barColor = context.colors.chart.moduleTempCool;
    if (hasTemp && tempMin != null && tempMax != null) {
      if ((tempMax! - tempMin!) > 0.5) {
        final ratio =
            ((tempForColor - tempMin!) / (tempMax! - tempMin!)).clamp(0.0, 1.0);
        barColor = Color.lerp(
          context.colors.chart.moduleTempCool,
          context.colors.chart.moduleTempHot,
          ratio,
        )!;
      } else {
        barColor = context.colors.chart.moduleTempEven;
      }
    }

    final cellMin = module.cellMinmV;
    final cellMax = module.cellMaxmV;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Text('M${module.index}',
                style: TextStyle(
                    fontSize: 13, color: context.colors.fg.white70)),
          ),
          Expanded(
            child: Container(
              height: 18,
              decoration: BoxDecoration(
                color: hasTemp ? barColor : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
                border: hasTemp
                    ? null
                    : Border.all(color: context.colors.line.grey700, width: 1),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 92,
            child: Text(
              (cellMin != null && cellMax != null)
                  ? '$cellMin–$cellMax'
                  : '—',
              style: TextStyle(
                  fontSize: 12,
                  color: context.colors.fg.white70,
                  fontFeatures: [FontFeature.tabularFigures()]),
              textAlign: TextAlign.right,
            ),
          ),
          SizedBox(
            width: 56,
            child: Text(
              // v0.1.29+5: text label gated on `temp != null` (the module's
              // OWN measurement), not on hasTemp (which is true when a
              // neighbour fallback was found). This achieves two things:
              //   1. Dart flow analysis promotes `temp` to non-null inside
              //      the then-branch — without this guard the build fails
              //      with "Operator '>=' cannot be called on 'double?'".
              //   2. UX semantics: M6 (no sensor, borrows colour from M5)
              //      still shows the "no temp" label here, because we only
              //      borrow the COLOUR for the bar, not the measurement
              //      itself. Matches cells.dart behaviour exactly.
              temp != null
                  ? ((tempMax != null &&
                          tempMin != null &&
                          (tempMax! - tempMin!) > 0.5)
                      ? '${temp >= 0 ? '+' : ''}${temp.toStringAsFixed(1)}°'
                      : '${temp >= 0 ? '+' : ''}${temp.toStringAsFixed(0)}°')
                  // v0.1.6: 'no temp' clearer than 'no s.' — emphasises that
                  // only the temperature reading is missing for this module
                  // (cell voltages still readout normally — see column to left)
                  : S.of('dash.no_temp'),
              style: TextStyle(
                  fontSize: 12,
                  color: temp != null ? context.colors.fg.white70 : context.colors.fg.grey,
                  fontFeatures: const [FontFeature.tabularFigures()]),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }
}
