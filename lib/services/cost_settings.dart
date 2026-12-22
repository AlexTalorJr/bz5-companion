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
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Цена [price] действует с [from] (начало местных суток).
typedef CostEntry = ({DateTime from, double price});

class CostSettings extends ChangeNotifier {
  static const String _kCostPerKwh = 'cost_per_kwh';
  static const String _kCostHistory = 'cost_history';
  static const String _kCurrencySymbol = 'currency_symbol';

  /// По возрастанию даты; пусто — цена не задана. Цена первой записи
  /// действует и до её даты.
  List<CostEntry> _history = const [];
  String _currencySymbol = '\$';
  bool _loaded = false;

  /// Cost of 1 kWh in the user's currency. 0 = not configured (UI
  /// hides cost displays when this is 0 or null).
  double get costPerKwh => _history.isEmpty ? 0.0 : _history.last.price;

  List<CostEntry> get history => _history;

  /// Цена, действовавшая в момент [t].
  double priceAt(DateTime t) {
    if (_history.isEmpty) return 0.0;
    return _history
        .lastWhere((e) => !e.from.isAfter(t), orElse: () => _history.first)
        .price;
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
    _loaded = true;
    notifyListeners();
  }

  static final DateTime _always = DateTime(2000);

  /// Список из настроек. Нет его, он испорчен или последняя цена не равна
  /// [current] (архив прежней версии) — одна цена на всё время, как было.
  static List<CostEntry> _decode(String? raw, double current) {
    if (current <= 0) return const [];
    if (raw != null) {
      try {
        final list = <CostEntry>[
          for (final e in jsonDecode(raw) as List)
            (
              from: DateTime.fromMillisecondsSinceEpoch((e as List)[0] as int),
              price: (e[1] as num).toDouble()
            )
        ]..sort((a, b) => a.from.compareTo(b.from));
        if (list.isNotEmpty && list.last.price == current) return list;
      } catch (e) {
        debugPrint('Cost: history unreadable, one price for all — $e');
      }
    }
    return [(from: _always, price: current)];
  }

  /// Новая цена. [from] — день, с которого она действует, до дня
  /// следующей записи; запись того же дня заменяется. null — цена для всех поездок (исправить
  /// ошибку ввода). 0 — цена не задана, список очищается.
  Future<void> setCost(double v, {DateTime? from}) async {
    final List<CostEntry> next;
    if (v <= 0) {
      next = const [];
    } else if (from == null || _history.isEmpty) {
      next = [(from: _always, price: v)];
    } else {
      final day = DateTime(from.year, from.month, from.day);
      next = [
        for (final e in _history)
          if (e.from.isBefore(day)) e,
        (from: day, price: v),
        for (final e in _history)
          if (e.from.isAfter(day)) e,
      ];
    }
    _history = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kCostPerKwh, costPerKwh);
    await prefs.setString(
        _kCostHistory,
        jsonEncode([
          for (final e in next) [e.from.millisecondsSinceEpoch, e.price]
        ]));
    notifyListeners();
  }

  /// Update currency symbol and persist. Empty → falls back to '$'.
  /// Truncates to 4 chars (enough for "USD" / "EUR" plus a space).
  Future<void> setCurrencySymbol(String s) async {
    final trimmed = s.trim();
    final normalized = trimmed.isEmpty
        ? '\$'
        : (trimmed.length <= 4 ? trimmed : trimmed.substring(0, 4));
    if (_currencySymbol == normalized) return;
    _currencySymbol = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCurrencySymbol, normalized);
    notifyListeners();
  }

  /// Format a monetary amount using the current symbol.
  ///
  /// Placement heuristic: symbols common in pre-amount position
  /// ($, €, £, ¥) go before the number with no space. Currency codes
  /// (USD, EUR, RUB) and symbols traditionally trailing (₽, ₸, kr)
  /// go after with a space. Tweak if needed — kept here so the
  /// formatting is consistent across all three UIs that display
  /// cost (Driver wide, trip_detail, future history aggregates).
  String formatAmount(double value) {
    final s = value < 10 ? value.toStringAsFixed(2) : value.toStringAsFixed(1);
    const leading = {'\$', '€', '£', '¥'};
    if (leading.contains(_currencySymbol)) {
      return '$_currencySymbol$s';
    }
    return '$s $_currencySymbol';
  }
}
