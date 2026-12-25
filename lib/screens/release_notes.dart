import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/format.dart';
import '../l10n/release_notes.dart';
import '../l10n/strings.dart';
import '../services/locale_service.dart';
import '../theme/app_colors.dart';

/// v0.2.57+256: «Что нового» из «О приложении» — изменения по версиям.
class ReleaseNotesScreen extends StatelessWidget {
  const ReleaseNotesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    context.watch<LocaleService>();
    final colors = context.colors;
    return Scaffold(
      appBar: AppBar(title: Text(S.of('about.news'))),
      body: Align(
        alignment: Alignment.topCenter,
        // На широком экране строка во всю ширину читается плохо.
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: kReleaseNotes.length,
            itemBuilder: (_, i) {
              final note = kReleaseNotes[i];
              return Padding(
                padding: const EdgeInsets.only(bottom: 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        '${note.version} · '
                        '${localDate('d MMMM y', note.date)}',
                        style: TextStyle(
                            fontSize: 13, color: colors.fg.lightBlueAccent)),
                    for (final item in note.items)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('•  ',
                                style: TextStyle(
                                    fontSize: 15, color: colors.fg.grey)),
                            Expanded(
                              child: Text(item,
                                  style: const TextStyle(
                                      fontSize: 15, height: 1.35)),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
