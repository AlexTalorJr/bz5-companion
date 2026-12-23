/// v0.2.54+253 — экран паспорта батареи: что в него войдёт, показывать ли
/// VIN, сохранить (голова) или поделиться (телефон).
///
/// Аккаунт не нужен: числа считает battery_passport.dart из базы этого
/// устройства. Без привязки к облаку стоит карточка о регистрации —
/// история батареи тогда лежит только здесь.
library;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/database.dart';
import '../data/dilink_vehicles.dart';
import '../l10n/strings.dart';
import '../services/battery_alerts.dart';
import '../services/battery_days.dart';
import '../services/battery_passport.dart';
import '../services/battery_passport_pdf.dart';
import '../services/cloud_sync_service.dart';
import '../services/connection.dart';
import '../services/export_service.dart';
import '../services/hal_telemetry_service.dart';
import '../services/locale_service.dart';
import '../services/native_car_channel.dart';
import '../theme/app_colors.dart';
import 'account.dart';

/// «Изоляция 8,2 МОм, обычно 17,4» — одна фраза для карточки и экрана.
String batteryAlertText(BatteryAlert a) {
  final u = a.usual;
  // Разброс без «обычно» не бывает: сравнение и есть предупреждение.
  final (text, digits) = switch (a.kind) {
    BatteryAlertKind.insulation => u == null
        ? (S.of('balert.insulation'), 1)
        : (S.of('balert.insulation_usual'), 1),
    BatteryAlertKind.spread => (S.of('balert.spread_usual'), 0),
  };
  return text
      .replaceFirst('{v}', a.value.toStringAsFixed(digits))
      .replaceFirst('{u}', (u ?? 0).toStringAsFixed(digits));
}

class BatteryPassportScreen extends StatefulWidget {
  const BatteryPassportScreen({super.key});

  @override
  State<BatteryPassportScreen> createState() => _BatteryPassportScreenState();
}

class _BatteryPassportScreenState extends State<BatteryPassportScreen> {
  BatteryPassport? _data;
  String? _error;
  String? _vin;
  bool _showVin = false;
  bool _busy = false;
  String? _result;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<BatteryPassport> _build(AppDatabase db, String? model,
          {String? vin}) async =>
      BatteryPassport.build(
        now: DateTime.now(),
        model: model,
        vin: vin,
        snapshots: await db.passportSnapshots(),
        trips: await db.passportTrips(),
        charges: await db.getCharges(),
        days: await db.getBatteryDays(),
        measured: [
          for (final m in await db.sohHistoryForSync())
            (at: m.computedAt, pct: m.sohAhPct, coveredPct: m.deltaSocCovered)
        ],
      );

  /// На голове модель называет платформа HAL, на телефоне — то, что
  /// владелец выбрал при привязке.
  Future<String?> _model(bool headUnit, CloudSyncService cloud) async {
    if (!headUnit) {
      final m = cloud.vehDescModel;
      return cloud.vehDescMake == kSupportedMake && kSupportedModels.contains(m)
          ? m
          : null;
    }
    try {
      final p = await NativeCarChannel.instance
          .halActivePlatform()
          .timeout(const Duration(seconds: 3));
      return modelOfPlatform(p['platformId']);
    } catch (_) {
      return null;
    }
  }

  Future<void> _load() async {
    final hal = context.read<HalTelemetryService>();
    final cloud = context.read<CloudSyncService>();
    final days = context.read<BatteryDaysService>();
    final db = context.read<ConnectionService>().db;
    try {
      // Сегодняшний день до последней строки.
      await days.tick();
      final data = await _build(db, await _model(hal.canUseHal, cloud));
      if (!mounted) return;
      setState(() => _data = data);
    } catch (e) {
      debugPrint('Passport: not built — $e');
      if (mounted) setState(() => _error = S.of('pass.failed'));
      return;
    }
    if (!hal.canUseHal) return;
    String? vin;
    try {
      vin = await NativeCarChannel.instance
          .detectVin()
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      vin = null;
    }
    if (mounted && vin != null && vin.length == 17) setState(() => _vin = vin);
  }

  Future<void> _make({required bool share}) async {
    final db = context.read<ConnectionService>().db;
    final cloud = context.read<CloudSyncService>();
    final headUnit = context.read<HalTelemetryService>().canUseHal;
    final shown = _data!;
    setState(() {
      _busy = true;
      _result = null;
    });
    String result;
    try {
      final data =
          await _build(
          db,
          // Платформа могла не ответить вовремя — спросить ещё раз.
          shown.model ?? await _model(headUnit, cloud),
          vin: _showVin ? _vin : null);
      final bytes = await compute(renderBatteryPassport, (
        data: data,
        locale: S.locale,
        regular: await rootBundle.load('assets/fonts/IBMPlexSans-Regular.ttf'),
        semiBold:
            await rootBundle.load('assets/fonts/IBMPlexSans-SemiBold.ttf'),
      ));
      // Со временем: файл прошлой установки приложения Android не даёт ни
      // прочитать, ни переписать.
      final name = 'battery_passport_${data.model ?? 'car'}_'
          '${DateFormat('yyyyMMdd_HHmm').format(data.createdAt)}.pdf';
      final files = ExportService(db);
      if (share) {
        await files.shareFile(name, bytes, mimeType: 'application/pdf');
        result = '';
      } else {
        final path = await files.saveToDownloads(name, bytes);
        result = S.of('pass.saved').replaceFirst('{path}', path);
      }
      debugPrint('Passport: ${share ? 'shared' : 'saved'} ${bytes.length} b, '
          'days ${data.rest?.days ?? 0}, charges ${data.charges?.count ?? 0}, '
          'vin ${data.vin != null}');
    } catch (e) {
      debugPrint('Passport: file failed — $e');
      result = S.of('pass.failed');
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    context.watch<LocaleService>();
    final headUnit = context.watch<HalTelemetryService>().canUseHal;
    final cloud = context.watch<CloudSyncService>();
    final alerts = context.watch<BatteryDaysService>().alerts;
    final grey = TextStyle(fontSize: 13, color: context.colors.fg.grey);
    final data = _data;
    return Scaffold(
      appBar: AppBar(title: Text(S.of('pass.title'))),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(S.of('pass.about'), style: grey),
              const SizedBox(height: 12),
              for (final a in alerts)
                Card(
                  child: ListTile(
                    leading: Icon(Icons.info_outline,
                        color: context.colors.fg.amber),
                    title: Text(batteryAlertText(a)),
                    subtitle: Text(S.of('balert.advice')),
                  ),
                ),
              if (_error != null)
                Text(_error!)
              else if (data == null)
                const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()))
              else ...[
                _row('pass.soh_car', data.sohPct, '%'),
                _row('pass.soh_ah_plain', data.sohMeasured?.median, '%', 1),
                _row('pass.spread', data.rest?.spreadMv, 'mV'),
                _row('pass.insulation', data.insulationMohm, 'MΩ', 1),
                _row('pass.dc', data.charges?.dc.count.toDouble(), ''),
                _row('pass.odometer', data.odometerKm, 'km'),
                const SizedBox(height: 8),
                if (_vin != null)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(S.of('pass.show_vin')),
                    subtitle: Text(S.of('pass.show_vin_sub')),
                    value: _showVin,
                    onChanged:
                        _busy ? null : (v) => setState(() => _showVin = v),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(headUnit ? Icons.save_alt : Icons.ios_share),
                  label:
                      Text(S.of(headUnit ? 'pass.save' : 'pass.share_file')),
                  onPressed: _busy ? null : () => _make(share: !headUnit),
                ),
                if (_result?.isNotEmpty ?? false)
                  Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: SelectableText(_result!)),
              ],
              if (cloud.isInitialized && !cloud.isRegistered)
                Card(
                  margin: const EdgeInsets.only(top: 20),
                  child: ListTile(
                    leading: const Icon(Icons.cloud_outlined),
                    title: Text(S.of('pass.register')),
                    subtitle: Text(S.of('pass.register_sub')),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const AccountScreen())),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(String key, double? v, String unit, [int digits = 0]) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Expanded(child: Text(S.of(key))),
          const SizedBox(width: 12),
          Text(
              v == null
                  ? S.of('pass.no_data')
                  : '${v.toStringAsFixed(digits)} $unit'.trim(),
              style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      );
}
