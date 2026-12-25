/// v0.2.54+253 — экран паспорта батареи: что в него войдёт, показывать ли
/// VIN, сохранить (голова) или поделиться (телефон).
///
/// Аккаунт не нужен: числа считает battery_passport.dart из базы этого
/// устройства. Без привязки к облаку стоит карточка о регистрации —
/// история батареи тогда лежит только здесь.
///
/// v0.2.55+254: с привязкой — раздел ссылок (passport_links.dart). Там
/// числа считает сервер, и PDF ссылки собирается из них.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, rootBundle;
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/dilink_vehicles.dart';
import '../l10n/format.dart';
import '../l10n/strings.dart';
import '../services/battery_alerts.dart';
import '../services/battery_code_service.dart';
import '../services/battery_days.dart';
import '../services/battery_passport.dart';
import '../services/battery_passport_pdf.dart';
import '../services/cloud_sync_service.dart';
import '../services/connection.dart';
import '../services/export_service.dart';
import '../services/hal_telemetry_service.dart';
import '../services/locale_service.dart';
import '../services/native_car_channel.dart';
import '../services/passport_links.dart';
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
  /// Печатать VIN и код батареи.
  bool _showIds = false;

  /// Файл составляется.
  bool _busy = false;
  String? _result;

  /// Тот же итог, но под ссылкой, чей это файл.
  String? _resultOf;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Для экрана и для файла: те же округлённые числа, что на сервере.
  Future<BatteryPassport> _build(String? model) async {
    final db = context.read<ConnectionService>().db;
    final battery = context.read<BatteryCodeService>();
    final now = DateTime.now();
    final built = BatteryPassport.build(
      now: now,
      model: model,
      battery: await battery.info(),
      snapshots: await db.passportSnapshots(),
      trips: await db.passportTrips(),
      charges: await db.getCharges(),
      days: BatteryDaysService.countedDays(await db.getBatteryDays(), now),
      measured: [
        for (final m in await db.sohHistoryForSync())
          (at: m.computedAt, pct: m.sohAhPct, coveredPct: m.deltaSocCovered)
      ],
    );
    return BatteryPassport.fromJson(built.toJson(),
        createdAt: now,
        vin: _showIds ? _vin : null,
        batteryCode: _showIds ? battery.code : null);
  }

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
    final links = context.read<PassportLinksService>();
    if (cloud.isRegistered) unawaited(links.refresh());
    try {
      // Сегодняшний день до последней строки.
      await days.tick();
      final model = await _model(hal.canUseHal, cloud);
      if (!mounted) return;
      final data = await _build(model);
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

  /// PDF: свой, а с [link] — из чисел этой ссылки, с её QR-кодом.
  Future<void> _make({required bool share, PassportLink? link}) async {
    final db = context.read<ConnectionService>().db;
    final cloud = context.read<CloudSyncService>();
    final links = context.read<PassportLinksService>();
    final headUnit = context.read<HalTelemetryService>().canUseHal;
    final code = context.read<BatteryCodeService>().code;
    setState(() {
      _busy = true;
      _result = null;
      _resultOf = link?.id;
    });
    String result = '';
    try {
      final BatteryPassport? data;
      if (link == null) {
        // Платформа могла не ответить вовремя — спросить ещё раз.
        final model = _data!.model ?? await _model(headUnit, cloud);
        if (!mounted) return;
        data = await _build(model);
      } else {
        final json = await links.passportOf(link);
        data = json == null
            ? null // причину показывает раздел ссылок
            : BatteryPassport.fromJson(json,
                createdAt: link.computedAt,
                vin: _showIds ? _vin : null,
                batteryCode: _showIds ? code : null,
                link: (url: link.url, expiresAt: link.expiresAt));
      }
      if (data != null) {
        final bytes = await compute(renderBatteryPassport, (
          data: data,
          locale: S.locale,
          regular:
              await rootBundle.load('assets/fonts/IBMPlexSans-Regular.ttf'),
          semiBold:
              await rootBundle.load('assets/fonts/IBMPlexSans-SemiBold.ttf'),
        ));
        // Со временем: файл прошлой установки приложения Android не даёт ни
        // прочитать, ни переписать.
        final name = 'battery_passport_${link == null ? '' : 'link_'}'
            '${data.model ?? 'car'}_'
            '${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.pdf';
        final files = ExportService(db);
        if (share) {
          await files.shareFile(name, bytes, mimeType: 'application/pdf');
        } else {
          final path = await files.saveToDownloads(name, bytes);
          result = S.of('pass.saved').replaceFirst('{path}', path);
        }
        debugPrint('Passport: ${share ? 'shared' : 'saved'} ${bytes.length} b, '
            'days ${data.rest?.days ?? 0}, '
            'charges ${data.charges?.count ?? 0}, '
            'link ${link != null}, vin ${data.vin != null}, '
            'code ${data.batteryCode != null}');
      }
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
    final code = context.read<BatteryCodeService>().code;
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
                _row('pass.spread', data.rest?.spreadMv, U.mv),
                _row('pass.insulation', data.insulationMohm, U.mohm, 1),
                _row('pass.dc', data.charges?.dc.count.toDouble(), ''),
                _row('pass.odometer', data.odometerKm, U.km),
                const SizedBox(height: 8),
                if (_vin != null || code != null)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(S.of(code == null
                        ? 'pass.show_vin'
                        : _vin == null
                            ? 'pass.show_code'
                            : 'pass.show_vin_code')),
                    subtitle: Text(S.of('pass.show_vin_sub')),
                    value: _showIds,
                    onChanged:
                        _busy ? null : (v) => setState(() => _showIds = v),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  icon: _busy && _resultOf == null
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(headUnit ? Icons.save_alt : Icons.ios_share),
                  label:
                      Text(S.of(headUnit ? 'pass.save' : 'pass.share_file')),
                  onPressed: _busy ? null : () => _make(share: !headUnit),
                ),
                if (_resultOf == null) _resultText(),
              ],
              if (cloud.isRegistered) _linksSection(headUnit),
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

  Widget _resultText() => _result?.isNotEmpty ?? false
      ? Padding(
          padding: const EdgeInsets.only(top: 10),
          child: SelectableText(_result!))
      : const SizedBox.shrink();

  // ── ссылки ──

  Widget _linksSection(bool headUnit) {
    final svc = context.watch<PassportLinksService>();
    final links = svc.links;
    final error = svc.error;
    final free = !svc.busy && !_busy;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 28),
      Text(S.of('plink.title'), style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 6),
      Text(S.of('plink.about'),
          style: TextStyle(fontSize: 13, color: context.colors.fg.grey)),
      const SizedBox(height: 12),
      Row(children: [
        Flexible(
          child: OutlinedButton.icon(
            icon: const Icon(Icons.add_link),
            label: Text(S.of('plink.create')),
            onPressed: free ? () => _create(svc) : null,
          ),
        ),
        if (svc.busy) ...[
          const SizedBox(width: 14),
          const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2)),
        ],
      ]),
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(children: [
            Expanded(
                child: Text(_linkError(error),
                    style: TextStyle(color: context.colors.fg.amber))),
            if (links == null)
              TextButton(
                  onPressed: free ? svc.refresh : null,
                  child: Text(S.of('plink.retry'))),
          ]),
        ),
      for (final l in links ?? const <PassportLink>[])
        _linkCard(svc, l, headUnit, free),
    ]);
  }

  Future<void> _create(PassportLinksService svc) async {
    final info = await context.read<BatteryCodeService>().info();
    await svc.create(info);
  }

  Widget _linkCard(
          PassportLinksService svc, PassportLink l, bool headUnit, bool free) =>
      Card(
        margin: const EdgeInsets.only(top: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                S
                    .of('plink.until')
                    .replaceFirst('{date}', _day(l.expiresAt)),
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(
                S
                    .of('plink.created')
                    .replaceFirst('{date}', _day(l.computedAt)),
                style:
                    TextStyle(fontSize: 13, color: context.colors.fg.grey)),
            if (_resultOf == l.id) _resultText(),
            Wrap(spacing: 4, children: [
              TextButton(
                  onPressed: () => _showQr(l), child: Text(S.of('plink.qr'))),
              TextButton(
                  onPressed: () => _copy(l), child: Text(S.of('plink.copy'))),
              TextButton(
                  onPressed: free
                      ? () => _make(share: !headUnit, link: l)
                      : null,
                  child: Text(S.of('plink.pdf'))),
              TextButton(
                  onPressed: free ? () => svc.extend(l) : null,
                  child: Text(S.of('plink.extend'))),
              TextButton(
                  onPressed: free ? () => _revoke(svc, l) : null,
                  child: Text(S.of('plink.revoke'))),
            ]),
          ]),
        ),
      );

  static String _day(DateTime t) =>
      DateFormat(S.locale == 'ru' ? 'dd.MM.yyyy' : 'd MMM yyyy').format(t);

  Future<void> _copy(PassportLink l) async {
    await Clipboard.setData(ClipboardData(text: l.url));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(S.of('plink.copied'))));
  }

  Future<void> _showQr(PassportLink l) => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: SingleChildScrollView(
            child: SizedBox(
              width: 280,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  color: ctx.colors.bg.white,
                  child: QrImageView(
                    data: l.url,
                    size: 240,
                    backgroundColor: ctx.colors.bg.white,
                  ),
                ),
                const SizedBox(height: 12),
                SelectableText(l.url, style: const TextStyle(fontSize: 13)),
              ]),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(S.of('common.close'))),
          ],
        ),
      );

  Future<void> _revoke(PassportLinksService svc, PassportLink l) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.of('plink.revoke_title')),
        content: Text(S.of('plink.revoke_body')),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(S.of('common.cancel'))),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(S.of('plink.revoke'))),
        ],
      ),
    );
    if (yes ?? false) await svc.revoke(l);
  }

  String _linkError(String code) => switch (code) {
        'no_connection' => S.of('plink.err_connection'),
        'no_data' => S.of('plink.err_no_data'),
        'too_many_links' => S.of('plink.err_many'),
        'link_not_found' => S.of('plink.err_gone'),
        'bad_timezone' => S.of('plink.err_zone'),
        'rate_limited' || 'http_429' => S.of('plink.err_rate'),
        _ when code.startsWith('account_') => S.of('plink.err_account'),
        _ => S.of('plink.err_other').replaceFirst('{code}', code),
      };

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
