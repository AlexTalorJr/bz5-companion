// v0.1.29+56: Charging session UX — banner + full-screen route + auto-push.
//
// Design decision (owner-approved, 2026-06-10): charging does NOT get a
// permanent navigation tab. A tab that's useful only while a cable is
// plugged in would sit dead 95% of the time. Instead:
//
//   1. While [ConnectionService.isCharging] is true, a compact sticky
//      banner appears at the top of EVERY tab (both phone and head-unit
//      scaffolds): "⚡ Charging 48 kW • 67% • ~25 min".
//   2. Tapping the banner pushes the full-screen ChargingViewWide as a
//      route. Back button returns to wherever the user was; the banner
//      stays for the whole session, so "accidentally closed the
//      auto-popup" is recovered with one tap.
//   3. Auto-push (once per session). Head unit (v0.2.7+206, owner
//      decision 2026-08-14): fires from ANY tab — charging implies the
//      car is parked, so "plugged the cable in, screen reacted" wins
//      over "don't yank the user away". Phone: Dashboard tab only,
//      as before.
//   4. When the session ends, an open charging route pops itself and
//      the banner disappears.
//
// History note: ChargingViewWide (v0.1.26) was originally activated by
// conditional substitution inside DriverViewWideScreen. That wiring was
// silently lost in a later refactor — the screen became an orphan while
// its data plumbing (chargingHistory, chargingPhase, the ETA of the day)
// kept running in ConnectionService. The banner approach is deliberately
// LOUD in the widget tree (a visible wrapper at scaffold level) so a
// future refactor can't drop it without someone noticing the diff.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/format.dart';
import '../l10n/strings.dart';
import '../services/charge_state.dart';
import '../services/connection.dart';
import '../services/hal_telemetry_service.dart';
import '../services/soc_resolver.dart';
import '../services/speed_profile_service.dart';
import '../theme/app_colors.dart';
import 'battery_alert_card.dart';
import 'charge_card.dart';
import '../screens/wide/charging_view_wide.dart';

/// Wraps a scaffold body. Shows the charging banner above [child] while
/// a charging session is active. Handles the once-per-session auto-push
/// when [autoPushWhenVisible] is true (Driver tab passes true; all other
/// tabs false).
/// v0.2.10+209: ЕДИНСТВЕННЫЙ источник ответа «сессия зарядки есть?» для
/// баннера, автопоказа и полноэкранного маршрута. +207 перевёл на тройное
/// ИЛИ только видимость баннера; повторная проверка внутри отложенного
/// показа и развилка тела маршрута остались на голом svc.isCharging —
/// поле 17.08: баннер «запуск…» появляется, автопоказа нет (предохранитель
/// сгорал о ложную перепроверку), тап открывал «Зарядка завершена».
/// Семантика сессии: кабель воткнут ∨ ток идёт ∨ OBD-путь телефона.
/// v0.2.37+236: когда известен этап зарядки (DEVICE_STATE), оба слагаемых
/// HAL отвечают по нему внутри сервиса — сессия есть, пока вставлен
/// пистолет («подключено», «согласование», «идёт», «закончена»).
/// Выражение здесь не менялось.
/// Бейдж дашборда (+116) сознательно НЕ на этом помощнике — его
/// семантика «ток идёт сейчас», без хвоста «воткнут, но закончил».
bool _chargingSessionNow(ConnectionService svc, HalTelemetryService hal) =>
    svc.isCharging ||
    (hal.halChargerConnected ?? false) ||
    hal.halChargingActive;

class ChargingAwareBody extends StatefulWidget {
  final Widget child;

  /// True only for the tab where auto-push is allowed (Driver / Вождение).
  /// The banner itself shows on every tab regardless.
  final bool autoPushWhenVisible;

  /// v0.1.62+161 (§6.11): the sticky summary plate lives here, next to
  /// the charging banner — «над контентом ЛЮБОГО экрана». Set false on
  /// the tab that already hosts the summary card itself, so the driver
  /// never sees two prompts for one fact (the same conjunct the nav
  /// badge uses: `_index != <Замеры>`).
  final bool showAtlasPlate;

  /// Plate tap → the «Замеры» tab. The scaffold owns the tab index, so
  /// it hands the jump down instead of the plate guessing a navigator.
  final VoidCallback? onPlateTap;

  const ChargingAwareBody({
    super.key,
    required this.child,
    this.autoPushWhenVisible = false,
    this.showAtlasPlate = false,
    this.onPlateTap,
  });

  @override
  State<ChargingAwareBody> createState() => _ChargingAwareBodyState();
}

class _ChargingAwareBodyState extends State<ChargingAwareBody> {
  /// Session-scoped guard: auto-push fired for the current charging
  /// session. Reset when isCharging goes false. Static so that the
  /// guard is shared across ALL ChargingAwareBody instances (phone tabs
  /// + HU tabs each wrap their own body — without a shared guard, each
  /// wrapper would fire its own push).
  static bool _autoPushedThisSession = false;

  /// Tracks whether WE pushed a charging route that is still open, so
  /// the end-of-session auto-pop doesn't pop someone else's route.
  static bool _chargingRouteOpen = false;

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<ConnectionService>();
    final hal = context.watch<HalTelemetryService>();
    // v0.2.8+207 ввёл тройное ИЛИ, v0.2.10+209 собрал его в единственный
    // помощник _chargingSessionNow — историю см. над ним.
    final charging = _chargingSessionNow(svc, hal);

    if (!charging) {
      // Session over: reset the auto-push guard so the next session
      // can fire again. Auto-pop an open charging route.
      if (_autoPushedThisSession || _chargingRouteOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _autoPushedThisSession = false;
          if (_chargingRouteOpen && mounted) {
            _chargingRouteOpen = false;
            // Pop only if the charging route is actually on top.
            // maybePop respects WillPopScope and does nothing if the
            // navigator has nothing to pop.
            Navigator.of(context).popUntil((route) {
              return route.settings.name != _kChargingRouteName;
            });
          }
        });
      }
      // v0.2.53+252: последняя зарядка, пока её не закрыли.
      // v0.2.54+253: нет её — предупреждение о батарее. Одна карточка за раз.
      final Widget? card = ChargeDoneCard.toShow(context) != null
          ? const ChargeDoneCard()
          : BatteryAlertCard.toShow(context) != null
              ? const BatteryAlertCard()
              : null;
      return _withPlate(
          card == null ? null : SafeArea(bottom: false, child: card));
    }

    // Charging active → maybe auto-push (once, only from the allowed tab).
    if (widget.autoPushWhenVisible && !_autoPushedThisSession) {
      _autoPushedThisSession = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // +209: перепроверка обязана быть ТЕМ ЖЕ предикатом, что и
        // видимость. Голый svc.isCharging здесь гасил автопоказ на ГУ
        // и жёг предохранитель до конца сессии.
        if (mounted &&
            _chargingSessionNow(context.read<ConnectionService>(),
                context.read<HalTelemetryService>())) {
          _openChargingScreen(context);
        }
      });
    }

    return _withPlate(
        _ChargingBanner(onTap: () => _openChargingScreen(context)));
  }

  /// One layout for both states. When neither the banner nor the plate
  /// has anything to say the tree is the bare child, exactly as before
  /// +161 — no Column, no Expanded, zero layout delta for every screen
  /// that never sees either.
  ///
  /// v0.2.30+229 — ВЕРХНИЙ ОТСТУП РЕШАЕТСЯ ЗДЕСЬ, В ОДНОМ МЕСТЕ. На BZ3
  /// (720×1106, системная строка сверху) плашка атласа стояла первой в
  /// колонке без отступа и уходила под часы и иконки, а экран под ней
  /// делал свой SafeArea ещё раз — пустая полоса ниже плашки (фото
  /// владельца 07.11). Теперь верх колонки занимает строку состояния
  /// один раз: баннер зарядки и карточка зарядки делают это сами (свой
  /// SafeArea), плашка — если она первая; экрану под ними отступ сверху снят, его SafeArea
  /// и AppBar второго не добавят. На BZ5 строки состояния нет, отступ
  /// нулевой — раскладка не меняется.
  Widget _withPlate(Widget? banner) {
    if (banner == null && !widget.showAtlasPlate) return widget.child;
    return Column(
      children: [
        if (banner != null) banner,
        // Charging on top when both are up (§6.11).
        if (widget.showAtlasPlate)
          SafeArea(
            top: banner == null,
            bottom: false,
            child: AtlasSummaryPlate(onTap: widget.onPlateTap),
          ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: widget.child,
          ),
        ),
      ],
    );
  }

  static const _kChargingRouteName = '/charging-session';

  void _openChargingScreen(BuildContext context) {
    if (_chargingRouteOpen) return; // already open — don't stack
    _chargingRouteOpen = true;
    Navigator.of(context)
        .push(MaterialPageRoute(
          settings: const RouteSettings(name: _kChargingRouteName),
          builder: (_) => const _ChargingSessionScreen(),
        ))
        .whenComplete(() => _chargingRouteOpen = false);
  }
}

/// The compact sticky banner. Amber accent, one line, tappable.
class _ChargingBanner extends StatelessWidget {
  final VoidCallback onTap;
  const _ChargingBanner({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<ConnectionService>();
    // v0.2.14+213: поле 24.08 — баннер писал «запуск…» при живых 2.5 kW и
    // 40.2 % на том же экране. Все три слагаемых он брал у `svc`, то есть
    // у пути через донгл, которого на голове нет: список оставался пустым
    // и включалась запасная надпись — навсегда, сколько бы ни прошло
    // времени. Теперь мощность и SOC идут через общие определители, а ETA
    // получила тот же запасной путь по HAL, что уже стоит на экране фазы.
    final hal = context.watch<HalTelemetryService>();
    final kw = resolveChargePowerKw(hal, svc);
    final soc = resolveUiSocPct(hal, svc);
    // v0.2.17+216: единый определитель времени — тот же, что на экране.
    // v0.2.58+257: на быстрой — до 80 %, та же функция, что у экрана.
    final wait = resolveChargeWait(hal, svc);

    final parts = <String>[];
    if (kw > 0) {
      // v0.2.44+243: мощность пака — в батарею, не отдача зарядного.
      parts.add(S.of('chg.kw_into_batt')
          .replaceFirst('{kw}', kw.toStringAsFixed(1)));
    }
    if (soc != null) {
      parts.add('${soc.toStringAsFixed(0)}%');
    }
    // v0.2.37+236: этап без тока называется словами — «запуск…» при
    // законченной зарядке было бы неправдой. Этап решает сервис; без
    // потока HAL (телефон с донглом) он null, и строка прежняя.
    final stage = hal.halChargeStage;
    final stageWord = switch (stage) {
      ChargeStage.plugged => S.of('chg.stage_idle'),
      ChargeStage.handshake => S.of('chg.stage_wait'),
      ChargeStage.finished => S.of('chg.stage_done'),
      _ => null,
    };
    if (stageWord != null) {
      parts.insert(0, stageWord);
    } else if (wait != null && wait.seconds > 0) {
      // Время до конца — только у идущей зарядки.
      final t = etaText(wait.seconds, approx: true);
      parts.add(wait.to80
          ? S.of('chg.eta80_short').replaceFirst('{t}', t)
          : t);
    }
    final detail = parts.isEmpty ? S.of('chg.starting') : parts.join(' • ');

    return Material(
      color: context.colors.bg.amber900.withValues(alpha: 0.25),
      child: InkWell(
        onTap: onTap,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.bolt, color: context.colors.fg.amber, size: 20),
                const SizedBox(width: 8),
                // v0.2.39+238: длинная строка этапа уменьшается под ширину,
                // а не обрезается многоточием (поле 25.11).
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      S.of('chg.banner').replaceFirst('{detail}', detail),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontWeight: FontWeight.w500,
                        color: context.colors.fg.amber,
                      ),
                    ),
                  ),
                ),
                Icon(Icons.chevron_right, color: context.colors.fg.amber, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// v0.1.62+161 «липкая плашка итогов» (SPEC.md v1.1 §6.11, mockup [5f]).
///
/// Why it exists: the 8 dp borderless badge of +160 was physically
/// invisible in the field. The plate is the loud half of the pair — the
/// badge stays (14 dp + 2 dp outline since this patch) and both die on
/// the same «Ок».
///
/// Existence conditions, all conjuncts (so «в движении не существует» is
/// true BY EXPRESSION, not by a hidden branch — инвариант И1):
///   • gear P (the isParked precedent — HAL when fresh, else UDS 791/0009)
///   • at least one unrevealed reveal event
/// The trip line reads from the live ledger; on a phone there is no gear
/// at all, so the plate is head-unit-only in practice — consistent with
/// §11 («микро-лут живёт только в локальном состоянии ГУ»).
class AtlasSummaryPlate extends StatelessWidget {
  final VoidCallback? onTap;
  const AtlasSummaryPlate({super.key, this.onTap});

  @override
  Widget build(BuildContext context) {
    final hal = context.watch<HalTelemetryService>();
    final svc = context.watch<ConnectionService>();
    final gear =
        hal.useHalForGear ? hal.halGear : svc.readNumeric('791', '0009');
    final isParked = gear != null && gear.toInt() == 1;
    final unrevealed =
        context.select<SpeedProfileService, int>((s) => s.unrevealedCount);
    if (!isParked || unrevealed <= 0) return const SizedBox.shrink();

    final sp = context.read<SpeedProfileService>();
    final t = sp.currentAtlasTempC;
    final km = sp.atlasSessionDistKm.toStringAsFixed(1);
    final sub = t == null
        ? S.of('measure.card_trip_nt').replaceFirst('{km}', km)
        : S
            .of('measure.card_trip')
            .replaceFirst('{km}', km)
            .replaceFirst('{t}', '${t.round()}');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Material(
        color: context.colors.atlas.revealBg,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            height: 56,
            decoration: BoxDecoration(
              border: Border.all(color: context.colors.atlas.revealBorder),
              borderRadius: BorderRadius.circular(14),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(Icons.inventory_2,
                    size: 20, color: context.colors.atlas.success),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        S
                            .of('measure.plate_title')
                            .replaceFirst('{n}', '$unrevealed'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: context.colors.atlas.t100),
                      ),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, color: context.colors.atlas.t50),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right,
                    size: 20, color: context.colors.atlas.t40),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-screen charging session route. Wraps ChargingViewWide with an
/// AppBar (so there's always an explicit back affordance) and shows a
/// session-over state if charging stops while the screen is open and
/// the auto-pop hasn't fired yet.
class _ChargingSessionScreen extends StatelessWidget {
  const _ChargingSessionScreen();

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<ConnectionService>();
    // v0.2.9+208: тип пистолета в заголовке — AC или DC, когда известен
    // (enum 0x2EB00832, подтверждён полем; AC/DC — универсальные
    // обозначения, локализация не нужна).
    final hal = context.watch<HalTelemetryService>();
    final gunType = hal.halChargerTypeLabel;
    return Scaffold(
      appBar: AppBar(
        title: Text(gunType == null
            ? S.of('chg.session_title')
            : '${S.of('chg.session_title')} · $gunType'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      // +209: развилка active/ended — тем же предикатом, что и баннер.
      body: _chargingSessionNow(svc, hal)
          ? const ChargingViewWide()
          : Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.power_off, size: 64, color: context.colors.fg.grey),
                  const SizedBox(height: 16),
                  Text(S.of('chg.session_ended'),
                      style: TextStyle(fontSize: 18, color: context.colors.fg.grey)),
                ],
              ),
            ),
    );
  }
}
