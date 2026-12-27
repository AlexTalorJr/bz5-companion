/// v0.1.27: per-trip cost settings.
///
/// Lightweight ChangeNotifier kept separate from ConnectionService
/// (3519-LOC god-object that CLAUDE.md says not to touch) and from
/// SettingsScreen state (which is local to that widget and not
/// observable from anywhere else).
///
/// Persisted values:
///   * cost_per_kwh    — number (in user's currency units)
///   * currency_symbol — short string shown next to amounts ('$', '₽',
///                       '€', '¥', or any custom string up to 4 chars)
///
/// Default: cost_per_kwh = 0 (treated as "not configured" → all cost
/// UI is hidden so users who don't care never see the feature).
/// Default currency symbol: '$' (most universally recognisable).
///
/// Why not stash this in SharedPreferences and re-read on every build
/// from the UI:
///   1. Driver view re-reads currentTripId / svc fields on every
///      ConnectionService notify (poll cycle, 1Hz+). Re-reading prefs
///      that often is wasteful.
///   2. When the user edits cost in Settings and switches back to
///      Driver, we want the change to appear immediately, not after
///      next tab rebuild. Provider + notifyListeners handles that
///      cleanly: write triggers rebuild in every watcher.
///
/// Why not in ConnectionService:
///   * Per CLAUDE.md, ConnectionService stays untouched. Adding
///     fields/persistence/notify hooks there for an unrelated user
///     setting risks regressing the BLE flow.
///
/// v0.2.52+251 — ЦЕНА С ДАТОЙ НАЧАЛА. До +251 новая цена пересчитывала
/// все прошлые поездки и месяцы. Теперь цены лежат списком «с какой даты
/// — сколько» (`cost_history`), и поездка считается по цене дня своего
/// начала ([priceAt]). Поездки в базе не меняются. `cost_per_kwh` — цена
/// последней записи: его читают прежние версии и архивы.
///
/// v0.2.53+252 — ТАРИФЫ И ЦЕНА ЭНЕРГИИ В БАТАРЕЕ. Цена выше — «домашняя»
/// ([homePriceAt]); рядом список других тарифов с названиями ([tariffs]),
/// из него выбирают цену отдельной зарядки. Поездки, месяцы и панель
/// водителя спрашивают [priceAt] — среднюю цену энергии в батарее
/// (charge_cost.dart); записи журнала отдаёт [setCharges].
///
/// v0.2.58+257 — ТАРИФ ДЛЯ БЫСТРЫХ И КОПИЯ В ОБЛАКЕ. Тариф с видом 'dc' сам
/// применяется к быстрой зарядке, домашний — только когда другой цены нет
/// ([tariffFor]). У такого тарифа, как у домашнего, есть даты.
/// Главное хранилище — это устройство: экраны читают отсюда, облако
/// (tariff_sync.dart) только копирует, без аккаунта всё работает так же.
/// Правка владельца пишется сразу и помечается в [unsent] до отправки.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/database.dart' show Charge;
import '../l10n/strings.dart';
import 'charge_cost.dart';
import 'charge_journal.dart' show ChargeView;

/// Цена [price] действует с [from] (начало местных суток).
typedef CostEntry = ({DateTime from, double price});

/// Тариф: название, вид зарядки, к которой он применяется сам ('dc' или
/// null — только выбором в записи), и цены по датам.
typedef Tariff = ({String name, String? kind, List<CostEntry> prices});

/// Цена, действовавшая в момент [t]: первая запись действует и до своей
/// даты. null — цен нет.
double? priceOn(List<CostEntry> prices, DateTime t) => prices.isEmpty
    ? null
    : prices
        .lastWhere((e) => !e.from.isAfter(t), orElse: () => prices.first)
        .price;

extension TariffPrice on Tariff {
  /// Последняя цена; null — не задана.
  double? get price => prices.isEmpty ? null : prices.last.price;
}

/// Части тарифа, которые отправляются и сравниваются по отдельности.
const List<String> kTariffParts = ['currency', 'home', 'tariffs'];

typedef _Book = ({
  String? currency,
  List<CostEntry> home,
  List<Tariff> tariffs
});

class CostSettings extends ChangeNotifier {
  static const String _kCostPerKwh = 'cost_per_kwh';
  static const String _kCostHistory = 'cost_history';
  static const String _kCurrencySymbol = 'currency_symbol';
  static const String _kTariffs = 'tariffs';

  /// Что из тарифа изменено здесь и ещё не ушло в облако: части через
  /// запятую. Едет в архиве.
  static const String unsentKey = 'tariff_dirty';

  Set<String> _unsent = {};
  Set<String> get unsent => _unsent;

  /// Владелец изменил тариф на этом устройстве — отправить, не дожидаясь
  /// очередного цикла.
  void Function()? onOwnerEdit;

  /// Кроме домашнего.
  List<Tariff> _tariffs = const [];
  List<Charge> _charges = const [];
  BatteryPrice? _battery;

  /// По возрастанию даты; пусто — цена не задана. Цена первой записи
  /// действует и до её даты.
  List<CostEntry> _history = const [];
  String _currencySymbol = '\$';
  bool _loaded = false;

  /// Cost of 1 kWh in the user's currency. 0 = not configured (UI
  /// hides cost displays when this is 0 or null).
  double get costPerKwh => _history.isEmpty ? 0.0 : _history.last.price;

  List<CostEntry> get history => _history;

  List<Tariff> get tariffs => _tariffs;

  /// Тариф, который сам применяется к быстрым зарядкам.
  Tariff? get fastTariff {
    for (final t in _tariffs) {
      if (t.kind == 'dc' && t.prices.isNotEmpty) return t;
    }
    return null;
  }

  /// Единственное место, где зарядке выбирается тариф из настроек: быстрой —
  /// для быстрых, остальным — домашний того дня. null — цены нет.
  double? tariffFor(Charge c) {
    if (c.shownKind == 'dc') {
      final fast = fastTariff;
      if (fast != null) return priceOn(fast.prices, c.startedAt);
    }
    final home = homePriceAt(c.startedAt);
    return home > 0 ? home : null;
  }

  /// Цена 1 кВт·ч для поездки, начатой в [t]: средняя по батарее.
  double priceAt(DateTime t) => (_battery ??= BatteryPrice(
          _charges, homePriceAt, tariffFor, _currencySymbol))
      .at(t);

  /// Записи журнала без скрытых.
  void setCharges(List<Charge> list) {
    _charges = list;
    _changed();
  }

  void _changed() {
    _battery = null;
    notifyListeners();
  }

  /// Правка владельца началась. Отметка ставится вместе с самим значением, до
  /// первого ожидания: иначе запись из облака, пришедшая в эту секунду,
  /// заменила бы новую цену старой.
  void _mark(String part) => _unsent = {..._unsent, part};

  /// Правка сохранена: записать отметку и сообщить.
  Future<void> _ownerChanged(SharedPreferences prefs) async {
    await prefs.setString(unsentKey, _unsent.join(','));
    _changed();
    onOwnerEdit?.call();
  }

  Future<void> setTariffs(List<Tariff> list) async {
    _mark('tariffs');
    _tariffs = [
      for (final t in list)
        if (t.name.trim().isNotEmpty && (t.price ?? 0) >= 0)
          (name: t.name.trim(), kind: t.kind, prices: t.prices)
    ];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kTariffs, _encodeTariffs(_tariffs));
    await _ownerChanged(prefs);
  }

  /// Первые два поля — как до +257: их читают прежние версии.
  static String _encodeTariffs(List<Tariff> list) => jsonEncode([
        for (final t in list)
          [
            t.name,
            t.price ?? 0,
            t.kind,
            [
              for (final e in t.prices)
                [e.from.millisecondsSinceEpoch, e.price]
            ],
          ]
      ]);

  static List<CostEntry> _entries(List<dynamic> raw) => <CostEntry>[
        for (final e in raw)
          (
            from: DateTime.fromMillisecondsSinceEpoch((e as List)[0] as int),
            price: (e[1] as num).toDouble()
          )
      ]..sort((a, b) => a.from.compareTo(b.from));

  /// До +257 у тарифа были только название и цена. Тариф с готовым названием
  /// «Быстрая станция» становится тарифом для быстрых. Название сохранено на
  /// том языке, на котором его добавили, поэтому сравнивается с обоими.
  static List<Tariff> _decodeTariffs(String? raw) {
    if (raw == null) return const [];
    try {
      var fast = false;
      final out = <Tariff>[];
      for (final e in jsonDecode(raw) as List) {
        final t = e as List;
        final name = t[0] as String;
        if (t.length > 3) {
          out.add((
            name: name,
            kind: t[2] as String?,
            prices: _entries(t[3] as List)
          ));
          continue;
        }
        final isFast = !fast && S.inAnyLanguage('tariff.fast', name);
        fast = fast || isFast;
        out.add((
          name: name,
          kind: isFast ? 'dc' : null,
          prices: [(from: _always, price: (t[1] as num).toDouble())]
        ));
      }
      return out;
    } catch (e) {
      debugPrint('Cost: tariffs unreadable — $e');
      return const [];
    }
  }

  /// Домашняя цена, действовавшая в момент [t].
  double homePriceAt(DateTime t) {
    return priceOn(_history, t) ?? 0.0;
  }

  /// Short string prepended/appended to monetary amounts.
  String get currencySymbol => _currencySymbol;

  /// True once load() has completed at least once. UI can use this to
  /// distinguish "still loading from prefs" from "loaded and value is 0".
  bool get isLoaded => _loaded;

  /// True iff a non-zero cost is configured. Convenience for "should
  /// I render the cost cell at all" checks.
  bool get isConfigured => costPerKwh > 0;

  /// Load both fields from SharedPreferences. Call once from the
  /// provider's create: callback in main.dart. Safe to call again —
  /// it will just refresh from disk.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _history = _decode(prefs.getString(_kCostHistory),
        prefs.getDouble(_kCostPerKwh) ?? 0.0);
    _currencySymbol = prefs.getString(_kCurrencySymbol) ?? '\$';
    _tariffs = _decodeTariffs(prefs.getString(_kTariffs));
    _unsent = _parts(prefs.getString(unsentKey));
    _loaded = true;
    _changed();
  }

  static final DateTime _always = DateTime(2000);

  static Set<String> _parts(String? raw) => {
        for (final p in (raw ?? '').split(','))
          if (kTariffParts.contains(p)) p
      };

  /// Список из настроек. Нет его, он испорчен или последняя цена не равна
  /// [current] (архив прежней версии) — одна цена на всё время, как было.
  static List<CostEntry> _decode(String? raw, double current) {
    if (current <= 0) return const [];
    if (raw != null) {
      try {
        final list = _entries(jsonDecode(raw) as List);
        if (list.isNotEmpty && list.last.price == current) return list;
      } catch (e) {
        debugPrint('Cost: history unreadable, one price for all — $e');
      }
    }
    return [(from: _always, price: current)];
  }

  /// Список цен с новой ценой [v]. [from] — день, с которого она действует,
  /// до дня следующей записи; запись того же дня заменяется. null — цена на
  /// всё время (исправить ошибку ввода).
  static List<CostEntry> withPrice(
      List<CostEntry> prices, double v, DateTime? from) {
    if (from == null || prices.isEmpty) return [(from: _always, price: v)];
    final day = DateTime(from.year, from.month, from.day);
    return [
      for (final e in prices)
        if (e.from.isBefore(day)) e,
      (from: day, price: v),
      for (final e in prices)
        if (e.from.isAfter(day)) e,
    ];
  }

  /// Новая домашняя цена, правила — [withPrice]. 0 — цена не задана, список
  /// очищается.
  Future<void> setCost(double v, {DateTime? from}) async {
    _mark('home');
    _history = v <= 0 ? const [] : withPrice(_history, v, from);
    final prefs = await SharedPreferences.getInstance();
    await _saveHome(prefs);
    await _ownerChanged(prefs);
  }

  Future<void> _saveHome(SharedPreferences prefs) async {
    await prefs.setDouble(_kCostPerKwh, costPerKwh);
    await prefs.setString(
        _kCostHistory,
        jsonEncode([
          for (final e in _history) [e.from.millisecondsSinceEpoch, e.price]
        ]));
  }

  // ── v0.2.58+257 — ФОРМА ДЛЯ ОБЛАКА (CLIENT_API §4.6) ──

  static List<Map<String, Object?>> _pricesJson(List<CostEntry> list) => [
        for (final e in list)
          {
            // Год, а не равенство: архив другого часового пояса сдвигает
            // полночь 01.01.2000.
            'from': e.from.year <= _always.year
                ? null
                : '${e.from.year.toString().padLeft(4, '0')}-'
                    '${e.from.month.toString().padLeft(2, '0')}-'
                    '${e.from.day.toString().padLeft(2, '0')}',
            'price': e.price,
          }
      ];

  static Map<String, Object?> _bookJson(_Book b) => {
        'currency': b.currency,
        'home': _pricesJson(b.home),
        'tariffs': [
          for (final t in b.tariffs)
            {'name': t.name, 'kind': t.kind, 'prices': _pricesJson(t.prices)}
        ],
      };

  /// Тариф этого устройства в форме сервера.
  Map<String, Object?> toCloud() => _bookJson(
      (currency: _currencySymbol, home: _history, tariffs: _tariffs));

  /// Есть ли что копировать: символ валюты сам по себе не тариф.
  bool get hasPrices => _history.isNotEmpty || _tariffs.isNotEmpty;

  static List<CostEntry> _pricesFrom(Object? raw) => <CostEntry>[
        for (final e in raw as List)
          (
            from: (e as Map)['from'] == null
                ? _always
                : DateTime.parse(e['from'] as String),
            price: (e['price'] as num).toDouble()
          )
      ]..sort((a, b) => a.from.compareTo(b.from));

  static _Book _bookFrom(Map<String, dynamic> j) => (
        currency: j['currency'] as String?,
        home: _pricesFrom(j['home']),
        tariffs: [
          for (final t in j['tariffs'] as List)
            (
              name: (t as Map)['name'] as String,
              kind: t['kind'] as String?,
              prices: _pricesFrom(t['prices'])
            )
        ],
      );

  /// Записать тариф из облака [j]. Пока здесь есть неотправленная правка —
  /// ничего не меняется: она новее. Испорченная запись бросает
  /// исключение до первого изменения. true — тариф стал другим.
  Future<bool> applyCloud(Map<String, dynamic> j) async {
    if (_unsent.isNotEmpty) return false;
    final parsed = _bookFrom(j);
    final book = (
      // Валюты в записи нет — остаётся своя.
      currency: parsed.currency ?? _currencySymbol,
      home: parsed.home,
      tariffs: parsed.tariffs
    );
    if (jsonEncode(_bookJson(book)) == jsonEncode(toCloud())) return false;
    _currencySymbol = book.currency;
    _history = book.home;
    _tariffs = book.tariffs;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCurrencySymbol, _currencySymbol);
    await _saveHome(prefs);
    await prefs.setString(_kTariffs, _encodeTariffs(_tariffs));
    _changed();
    return true;
  }

  /// Что считать неотправленным ([next]): после отправки — остаток, при
  /// смене привязки — ничего.
  Future<void> setUnsent(Set<String> next) async {
    _unsent = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(unsentKey, next.join(','));
  }

  /// Update currency symbol and persist. Empty → falls back to '$'.
  /// Truncates to 4 chars (enough for "USD" / "EUR" plus a space).
  Future<void> setCurrencySymbol(String s) async {
    final trimmed = s.trim();
    final normalized = trimmed.isEmpty
        ? '\$'
        : (trimmed.length <= 4 ? trimmed : trimmed.substring(0, 4));
    if (_currencySymbol == normalized) return;
    _mark('currency');
    _currencySymbol = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCurrencySymbol, normalized);
    await _ownerChanged(prefs);
  }

  /// Format a monetary amount using the current symbol.
  ///
  /// Placement heuristic: symbols common in pre-amount position
  /// ($, €, £, ¥) go before the number with no space. Currency codes
  /// (USD, EUR, RUB) and symbols traditionally trailing (₽, ₸, kr)
  /// go after with a space. Tweak if needed — kept here so the
  /// formatting is consistent across all three UIs that display
  /// cost (Driver wide, trip_detail, future history aggregates).
  String formatAmount(double value) => formatIn(value, _currencySymbol);

  /// Сумма в валюте [symbol]: у зарядки она может быть своей.
  /// [cents] — всегда две цифры: сумма, которую сверяют с чеком.
  static String formatIn(double value, String symbol, {bool cents = false}) {
    final s = value.toStringAsFixed(cents || value < 10 ? 2 : 1);
    const leading = {'\$', '€', '£', '¥'};
    return leading.contains(symbol) ? '$symbol$s' : '$s $symbol';
  }
}
