/// v0.2.56+255 — регистрация в облаке для человека, который о ней не знает.
/// Карточка над списком поездок и строка входа в пустой «Истории».
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../screens/account.dart';
import '../services/cloud_hint.dart';
import '../services/cloud_sync_service.dart';
import '../services/hal_telemetry_service.dart';
import '../theme/app_colors.dart';

void _openAccount(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => const AccountScreen()));

/// Облако прочитано и не подключено, история из него сейчас не едет.
bool _offline(CloudSyncService c) =>
    c.isInitialized && !c.isRegistered && !c.isRestoring;

/// «История хранится только на этом устройстве». Место в списке занимает,
/// только когда видна. На голове — на стоянке.
class CloudHintCard extends StatelessWidget {
  const CloudHintCard(
      {super.key,
      required this.hasTrip,
      this.margin = const EdgeInsets.fromLTRB(12, 4, 12, 8)});

  /// Есть законченная поездка: до неё терять нечего.
  final bool hasTrip;

  /// Поля как у списка под карточкой.
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    // Службы нет в дереве (сцены Golden старше +255) — нечего показывать.
    final hint = context.watch<CloudHintService?>();
    final offline = context.select<CloudSyncService, bool>(_offline);
    final parked = context.select<HalTelemetryService, bool>(
        (h) => h.platformProbed && h.halInputAllowed);
    if (hint == null ||
        !hasTrip ||
        !offline ||
        !parked ||
        hint.hidden(DateTime.now())) {
      return const SizedBox.shrink();
    }
    hint.noteShown();
    return Card(
      margin: margin,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.cloud_off_outlined,
                    size: 20, color: context.colors.fg.lightBlueAccent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(S.of('cloud.hint.text'),
                      style: const TextStyle(fontSize: 13, height: 1.3)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: () => _openAccount(context),
                  child: Text(S.of('cloud.hint.save')),
                ),
                TextButton(
                  onPressed: () => hint.hide(DateTime.now()),
                  child: Text(S.of('cloud.hint.later')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Пустая «История»: переустановивший приложение ищет вход именно здесь.
class CloudSignInLine extends StatelessWidget {
  const CloudSignInLine({super.key});

  @override
  Widget build(BuildContext context) {
    if (!context.select<CloudSyncService, bool>(_offline)) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: TextButton(
        onPressed: () => _openAccount(context),
        child: Text(S.of('cloud.hint.signin'), textAlign: TextAlign.center),
      ),
    );
  }
}
