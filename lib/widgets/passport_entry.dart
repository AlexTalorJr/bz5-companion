/// v0.2.56+255 — вход в паспорт батареи, один вид на все места: «Автомобиль»
/// на BZ5, вкладка «Батарея» на телефоне и BZ3, раздел «Автомобиль» в
/// настройках.
library;

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../screens/battery_passport.dart';
import '../theme/app_colors.dart';

class PassportEntryTile extends StatelessWidget {
  const PassportEntryTile({super.key});

  @override
  Widget build(BuildContext context) => ListTile(
        leading: Icon(Icons.description_outlined,
            color: context.colors.fg.lightBlueAccent),
        title: Text(S.of('pass.title')),
        subtitle: Text(S.of('pass.entry_sub')),
        trailing: Icon(Icons.chevron_right, color: context.colors.fg.grey),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => const BatteryPassportScreen())),
      );
}

class PassportEntryCard extends StatelessWidget {
  const PassportEntryCard({super.key});

  @override
  Widget build(BuildContext context) => const Card(
      clipBehavior: Clip.antiAlias, child: PassportEntryTile());
}
