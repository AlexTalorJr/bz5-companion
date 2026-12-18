import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/ecu_registry.dart';
import '../l10n/strings.dart';
import '../services/connection.dart';
import '../services/locale_service.dart';
import '../theme/app_colors.dart';

class EcuExplorerScreen extends StatelessWidget {
  const EcuExplorerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // v0.1.29+60: re-render on language switch (per-screen subscription).
    context.watch<LocaleService>();
    return Scaffold(
      appBar: AppBar(title: Text(S.of('ecux.title'))),
      body: ListView.builder(
        itemCount: allBz5Ecus.length,
        itemBuilder: (context, i) {
          final entry = allBz5Ecus[i];
          return Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: entry.detailed != null ? context.colors.bg.blue : context.colors.bg.grey800,
                child: Text(entry.txId.substring(1, 3),
                    style: const TextStyle(fontSize: 12)),
              ),
              title: Text('${entry.txId} → ${entry.rxId}'),
              // v0.2.21+220: part number from DID 0105 under the label.
              subtitle: Text(entry.partNumber == null
                  ? entry.label
                  : '${entry.label}\nP/N ${entry.partNumber}'),
              trailing: entry.detailed != null
                  ? const Icon(Icons.chevron_right)
                  : Icon(Icons.help_outline, color: context.colors.fg.grey),
              onTap: entry.detailed == null ? null : () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => _EcuDetailScreen(spec: entry.detailed!),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class _EcuDetailScreen extends StatelessWidget {
  final EcuSpec spec;
  const _EcuDetailScreen({required this.spec});

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<ConnectionService>();
    final values = svc.latestValues[spec.txId] ?? {};

    return Scaffold(
      appBar: AppBar(
        title: Text('${spec.name} ${spec.txId}→${spec.rxId}'),
      ),
      body: ListView.builder(
        itemCount: spec.dids.length,
        itemBuilder: (context, i) {
          final d = spec.dids[i];
          final val = values[d.did];
          return ListTile(
            dense: true,
            leading: SizedBox(
              width: 48,
              child: Text(d.did,
                  style: TextStyle(fontFamily: 'monospace', color: context.colors.fg.lightBlueAccent)),
            ),
            title: Text(d.name),
            subtitle: d.notes != null
                ? Text(d.notes!, style: TextStyle(fontSize: 11, color: context.colors.fg.grey))
                : null,
            trailing: val == null
                ? Text('—', style: TextStyle(color: context.colors.fg.grey))
                : Text(val.display,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
          );
        },
      ),
    );
  }
}
