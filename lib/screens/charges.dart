/// v0.2.53+252 — ЖУРНАЛ ЗАРЯДОК: список по месяцам и правка записи.
///
/// Энергию и время считает ChargeJournal, стоимость — charge_cost.dart.
/// Здесь только показ и поля владельца. На голове поля меняются на
/// стоянке, на телефоне — всегда.
library;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/database.dart';
import '../l10n/strings.dart';
import '../services/charge_cost.dart';
import '../services/charge_journal.dart';
import '../services/cost_settings.dart';
import '../services/hal_telemetry_service.dart';
import '../services/locale_service.dart';
import '../theme/app_colors.dart';
import '../widgets/charge_card.dart';

/// Число из поля: запятая и точка равны; пусто — null.
double? parseAmount(String s) {
  final v = double.tryParse(s.trim().replaceAll(',', '.'));
  return v != null && v.isFinite ? v : null;
}

class ChargesScreen extends StatelessWidget {
  const ChargesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    context.watch<LocaleService>();
    return Scaffold(
      appBar: AppBar(title: Text(S.of('charges.title'))),
      body: const ChargesView(),
    );
  }
}

/// Список; стоит и отдельным экраном, и вкладкой «Истории».
class ChargesView extends StatelessWidget {
  const ChargesView({super.key});

  @override
  Widget build(BuildContext context) {
    context.watch<LocaleService>();
    final journal = context.watch<ChargeJournal>();
    final cost = context.watch<CostSettings>();
    final list = journal.charges;
    if (!journal.isLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (list.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(S.of('charges.empty'),
              textAlign: TextAlign.center,
              style: TextStyle(color: context.colors.fg.grey)),
        ),
      );
    }
    // Заголовок месяца — строкой того же списка: записей бывает больше
    // сотни, и строить их все сразу незачем.
    final rows = <Object>[];
    String? month;
    for (final c in list) {
      final m = '${c.startedAt.year}-${c.startedAt.month}';
      if (m != month) {
        month = m;
        rows.add([
          for (final x in list)
            if ('${x.startedAt.year}-${x.startedAt.month}' == m) x
        ]);
      }
      rows.add(c);
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: rows.length,
      itemBuilder: (context, i) => switch (rows[i]) {
        final Charge c => _ChargeRow(charge: c, cost: cost),
        final Object m => _MonthHeader(charges: m as List<Charge>, cost: cost),
      },
    );
  }
}

class _MonthHeader extends StatelessWidget {
  final List<Charge> charges;
  final CostSettings cost;
  const _MonthHeader({required this.charges, required this.cost});

  @override
  Widget build(BuildContext context) {
    final d = charges.first.startedAt;
    final kwh = charges.fold<double>(0, (a, c) => a + c.energyKwh);
    // Складываются только суммы в текущей валюте.
    double? money;
    for (final c in charges) {
      final v = chargeCost(c, cost.homePriceAt);
      if (v == null ||
          chargeCurrency(c, cost.currencySymbol) != cost.currencySymbol) {
        continue;
      }
      money = (money ?? 0) + v;
    }
    final name = DateFormat.yMMMM(S.locale == 'ru' ? 'ru' : 'en').format(d);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(name,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600)),
          ),
          Text(
              [
                '${kwh.toStringAsFixed(0)} kWh',
                if (money != null) cost.formatAmount(money),
              ].join(' · '),
              style: TextStyle(fontSize: 13, color: context.colors.fg.grey)),
        ],
      ),
    );
  }
}

class _ChargeRow extends StatelessWidget {
  final Charge charge;
  final CostSettings cost;
  const _ChargeRow({required this.charge, required this.cost});

  static String _when(Charge c) {
    final day = DateFormat('dd.MM HH:mm');
    final a = day.format(c.startedAt), b = day.format(c.endedAt);
    if (!c.timesExact) {
      return S
          .of('charges.between')
          .replaceFirst('{a}', a)
          .replaceFirst('{b}', b);
    }
    final min = c.endedAt.difference(c.startedAt).inMinutes;
    final same = c.startedAt.day == c.endedAt.day &&
        c.startedAt.month == c.endedAt.month;
    return '$a – ${same ? DateFormat('HH:mm').format(c.endedAt) : b}'
        ' · ${min >= 60 ? '${min ~/ 60}h ${min % 60}m' : '${min}m'}';
  }

  @override
  Widget build(BuildContext context) {
    final c = charge;
    final grey = TextStyle(fontSize: 12, color: context.colors.fg.grey);
    final kind = switch (c.shownKind) {
      'ac' => 'AC',
      'dc' => 'DC',
      _ => null,
    };
    final loss = chargeLoss(c);
    final details = [
      if (kind != null)
        c.peakKw == null
            ? kind
            : '$kind, ${S.of('charges.peak').replaceFirst('{kw}', c.peakKw!.toStringAsFixed(0))}',
      if (c.place?.isNotEmpty ?? false) c.place!,
      if (loss != null)
        S
            .of('charges.loss')
            .replaceFirst('{kwh}', loss.kwh.toStringAsFixed(1))
            .replaceFirst('{pct}', loss.pct.toStringAsFixed(0)),
      if (c.energySource == 'soc') S.of('charges.estimate'),
    ];
    final price = chargeCostText(c, cost);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () => _edit(context),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(kind == 'DC' ? Icons.bolt : Icons.ev_station,
                  color: context.colors.fg.lightBlueAccent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        '+${c.energyKwh.toStringAsFixed(1)} kWh · '
                        '${chargeSocSpan(c)}',
                        style: const TextStyle(fontSize: 16)),
                    const SizedBox(height: 2),
                    Text(_when(c), style: grey),
                    if (details.isNotEmpty)
                      Text(details.join(' · '), style: grey),
                  ],
                ),
              ),
              if (price != null) ...[
                const SizedBox(width: 8),
                Text(price,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w500)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _edit(BuildContext context) {
    if (!context.read<HalTelemetryService>().halInputAllowed) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(S.of('common.when_parked'))));
      return;
    }
    showDialog<void>(
        context: context, builder: (_) => _ChargeDialog(charge: charge));
  }
}

class _ChargeDialog extends StatefulWidget {
  final Charge charge;
  const _ChargeDialog({required this.charge});

  @override
  State<_ChargeDialog> createState() => _ChargeDialogState();
}

class _ChargeDialogState extends State<_ChargeDialog> {
  late final TextEditingController _price;
  late final TextEditingController _billed;
  late final TextEditingController _place;
  late String? _kind = widget.charge.kindOwner;
  String? _error;

  /// Валюта цены: у записи своя, выбранный тариф — в текущей.
  late String _currency = chargeCurrency(
      widget.charge, context.read<CostSettings>().currencySymbol);

  static String _num(double? v) => v == null ? '' : '$v';

  @override
  void initState() {
    super.initState();
    final c = widget.charge;
    _price = TextEditingController(text: _num(c.pricePerKwh));
    _billed = TextEditingController(text: _num(c.billedKwh));
    _place = TextEditingController(text: c.place ?? '');
  }

  @override
  void dispose() {
    _price.dispose();
    _billed.dispose();
    _place.dispose();
    super.dispose();
  }

  void _pick(Tariff? t) => setState(() {
        final cost = context.read<CostSettings>();
        _price.text = t == null ? '' : _num(t.price);
        _currency = cost.currencySymbol;
        if (t != null) {
          _place.text = t.name;
        } else if (cost.tariffs.any((x) => x.name == _place.text)) {
          _place.clear(); // название тарифа, а не введённое место
        }
      });

  Future<void> _save({bool? dismissed}) async {
    final c = widget.charge;
    final price = parseAmount(_price.text);
    final billed = parseAmount(_billed.text);
    if ((price == null && _price.text.trim().isNotEmpty) ||
        (billed == null && _billed.text.trim().isNotEmpty) ||
        (price ?? 0) < 0 ||
        (billed ?? 0) < 0 ||
        (billed ?? 0) > 300) {
      setState(() => _error = S.of('charges.bad_number'));
      return;
    }
    final journal = context.read<ChargeJournal>();
    final messenger = ScaffoldMessenger.of(context);
    final place = _place.text.trim();
    // Уходят только изменённые поля.
    Value<T?> diff<T>(T? was, T? now) =>
        was == now ? const Value.absent() : Value(now);
    final currency = price == null ? null : _currency;
    Navigator.of(context).pop();
    await journal.edit(
      c,
      kindOwner: diff(c.kindOwner, _kind),
      pricePerKwh: diff(c.pricePerKwh, price),
      // Валюта — вместе с ценой: цена без валюты ничего не значит.
      currency: diff(c.currency, currency),
      billedKwh: diff(c.billedKwh, billed),
      place: diff(c.place, place.isEmpty ? null : place),
      dismissed: dismissed == null ? const Value.absent() : Value(dismissed),
    );
    if (dismissed ?? false) {
      messenger.showSnackBar(SnackBar(
        content: Text(S.of('charges.hidden')),
        action: SnackBarAction(
            label: S.of('charges.unhide'),
            onPressed: () => journal.edit(c, dismissed: const Value(false))),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cost = context.watch<CostSettings>();
    final c = widget.charge;
    final home = cost.homePriceAt(c.startedAt);
    const decimal = TextInputType.numberWithOptions(decimal: true);
    return AlertDialog(
      title: Text('+${c.energyKwh.toStringAsFixed(1)} kWh · '
          '${chargeSocSpan(c)}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ActionChip(
                      label: Text(home > 0
                          ? '${S.of('tariff.home')} · ${cost.formatAmount(home)}'
                          : S.of('tariff.home')),
                      onPressed: () => _pick(null)),
                  for (final t in cost.tariffs)
                    ActionChip(
                        label:
                            Text('${t.name} · ${cost.formatAmount(t.price)}'),
                        onPressed: () => _pick(t)),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _price,
                keyboardType: decimal,
                decoration: InputDecoration(
                    labelText: S.of('charges.price'),
                    helperText: S.of('charges.price_hint'),
                    helperMaxLines: 2,
                    suffixText: _currency),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _billed,
                keyboardType: decimal,
                decoration: InputDecoration(
                    labelText: S.of('charges.billed'),
                    helperText: S.of('charges.billed_hint'),
                    helperMaxLines: 2,
                    suffixText: 'kWh'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _place,
                maxLength: 80,
                decoration: InputDecoration(
                    labelText: S.of('charges.place'), counterText: ''),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String?>(
                segments: [
                  ButtonSegment(
                      value: null, label: Text(S.of('charges.kind_auto'))),
                  const ButtonSegment(value: 'ac', label: Text('AC')),
                  const ButtonSegment(value: 'dc', label: Text('DC')),
                ],
                selected: {_kind},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => _kind = s.first),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!,
                    style: TextStyle(color: context.colors.fg.orangeAccent)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _save(dismissed: true),
          child: Text(S.of('charges.hide')),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(S.of('common.cancel')),
        ),
        TextButton(
          onPressed: () => _save(),
          child: Text(S.of('common.save')),
        ),
      ],
    );
  }
}

/// Тарифы кроме домашнего: название и цена. Пустая строка в конце — новый.
class TariffsDialog extends StatefulWidget {
  final CostSettings settings;
  const TariffsDialog({super.key, required this.settings});

  @override
  State<TariffsDialog> createState() => _TariffsDialogState();
}

class _TariffsDialogState extends State<TariffsDialog> {
  final List<(TextEditingController, TextEditingController)> _rows = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final t in widget.settings.tariffs) {
      _add(t.name, '${t.price}');
    }
  }

  void _add([String name = '', String price = '']) => _rows.add((
        TextEditingController(text: name),
        TextEditingController(text: price)
      ));

  @override
  void dispose() {
    for (final (a, b) in _rows) {
      a.dispose();
      b.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final out = <Tariff>[];
    for (final (name, price) in _rows) {
      final n = name.text.trim();
      final p = parseAmount(price.text);
      if (n.isEmpty && price.text.trim().isEmpty) continue;
      if (n.isEmpty || p == null || p < 0) {
        setState(() => _error = S.of('tariff.bad'));
        return;
      }
      out.add((name: n, price: p));
    }
    Navigator.of(context).pop();
    await widget.settings.setTariffs(out);
  }

  @override
  Widget build(BuildContext context) {
    final names = {for (final (n, _) in _rows) n.text};
    return AlertDialog(
      title: Text(S.of('tariff.title')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(S.of('tariff.hint'),
                  style:
                      TextStyle(fontSize: 12, color: context.colors.fg.grey)),
              for (final (i, (name, price)) in _rows.indexed)
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: name,
                        maxLength: 40,
                        decoration: InputDecoration(
                            labelText: S.of('tariff.name'), counterText: ''),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: price,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: InputDecoration(
                            labelText: S.of('tariff.price'),
                            suffixText: widget.settings.currencySymbol),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: S.of('common.delete'),
                      onPressed: () {
                        final (a, b) = _rows[i];
                        setState(() => _rows.removeAt(i));
                        // Поля ещё в дереве до конца кадра.
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          a.dispose();
                          b.dispose();
                        });
                      },
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final k in const [
                    'tariff.day',
                    'tariff.night',
                    'tariff.fast'
                  ])
                    if (!names.contains(S.of(k)))
                      ActionChip(
                          label: Text(S.of(k)),
                          onPressed: () => setState(() => _add(S.of(k)))),
                  ActionChip(
                      avatar: const Icon(Icons.add, size: 16),
                      label: Text(S.of('tariff.other')),
                      onPressed: () => setState(() => _add())),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!,
                    style: TextStyle(color: context.colors.fg.orangeAccent)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(S.of('common.cancel')),
        ),
        TextButton(onPressed: _save, child: Text(S.of('common.save'))),
      ],
    );
  }
}
