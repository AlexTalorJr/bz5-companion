// v0.1.62+161 «Атлас» patch 3 — design tokens of the UI contract
// (SPEC.md v1.1 §2) in one place. First file of lib/theme/ — the
// directory did not exist before this patch.
//
// Every colour is written as an explicit const ARGB literal rather than
// `Colors.x.withValues(alpha: …)`: const values can live inside const
// constructors (the const_l10n gate's sibling hazard is the opposite
// direction, but const-ness still buys us free widget canonicalisation),
// and the alpha byte is then auditable against the contract table.
//
// Alpha reference: .04→0x0A · .06→0x0F · .07→0x12 · .08→0x14 · .12→0x1F
// .14→0x24 · .18→0x2E · .20→0x33 · .25→0x40 · .35→0x59 · .40→0x66
// .45→0x73 · .46→0x75 · .50→0x80 · .55→0x8C · .60→0x99 · .66→0xA8
// .85→0xD9
//
// NOTE (owner decision, 25.07): the 1.1 draft renamed «Атлас» to
// «Альманах» and replaced the metal star with a chevron rosette. Both
// were REVERTED by the owner for this patch — the coverage mark stays a
// star with bronze / silver / gold tints, and every UI string keeps
// saying «Атлас». The token names below are the contract's
// (`markOne/Five/Fifteen`) because they are colour names, not word
// choices; the words live in l10n.
import 'package:flutter/material.dart';

import 'app_colors.dart';

// v0.2.48+247 — ТОКЕНЫ АТЛАСА СТАЛИ ГРУППОЙ ТЕМЫ. Класс статических
// констант AtlasTokens заменён группой AtlasColors внутри AppColors
// (lib/theme/app_colors.dart): одна система цветов, не две. Имена и
// значения прежние бит в бит — они в AtlasColors.dark. Экраны берут
// цвет из темы: `context.colors.atlas.<имя>`. Литералы, которые
// экраны атласа держали у себя (+247 вынесены сюда), — в разделе
// «вынесено из экранов». Светлые значения — AtlasColors.light (+249).
@immutable
class AtlasColors {
  // ── surfaces ──
  final Color bg;
  final Color card;
  final Color cardMuted;
  final Color cardActive;
  final Color exportPanel;

  // ── reveal / plate ──
  final Color revealBg;
  final Color revealBorder;

  // ── progress family ──
  final Color progress;
  final Color progressTrack;
  final Color progressGhost;
  final Color onProgress;

  // ── semantics ──
  final Color info;
  final Color success;
  final Color gearP;

  /// +163: the recording dot of the «Замеры» status chip (§6.2). The
  /// one token the mockup extract found missing — declared here, never
  /// as an inline literal (design gate).
  final Color rec;

  // ── coverage mark (star levels 1 / 5 / 15) ──
  final Color markOne;
  final Color markFive;
  final Color markFifteen;

  // ── temperature-window classes (§6.9) ──
  final Color rareWindow;
  final Color rareTint;
  final Color rareOutline;
  final Color hotWindow;
  final Color hotTint;

  // ── frontier ghost (§7.2) ──
  final Color ghostFrontier;

  // ── new-cell outline (§6.5) ──
  final Color newCellOutline;

  // ── band chart bars (+164, blocks [6d/6f/6g]) ──
  // Three states, and only three: a band with no steady time at all, a
  // band that has some, and the most economical of the latter. Declared
  // here rather than inline for the same reason `rec` was (design gate).
  /// rgba(255,255,255,.10) — полоса без набранного ровного времени.
  final Color chartBarIdle;

  /// rgba(29,233,182,.35) — полоса с набранным временем.
  final Color chartBarEarned;

  // ── text ladder (§2) ──
  final Color t100;
  final Color t85;
  final Color t60;
  final Color t55;
  final Color t50;
  final Color t45;
  final Color t40;
  final Color t35;
  final Color t22;
  final Color line;

  // ── export scale (§6.12) — DELIBERATELY not the screen tokens: on a
  // white social-media background and after PNG compression the screen
  // `card` / `cardActive` differ by under 2 % luminance and the map
  // reads as empty. ──
  final Color expAhead;
  final Color expOpen;
  final Color expMulti;
  final Color expBest;
  final Color expBestBorder;
  final Color expRareTint;
  final Color expHotTint;
  final Color expSwatchBorder;

  // ── вынесено из экранов (v0.2.48+247) ──
  /// rgba(29,233,182,.35) — заливка ячейки в детализации (atlas_cell_detail.dart).
  final Color detailFill;
  /// white .10 — дорожка полосы в карточке-призраке (band_card.dart).
  final Color ghostTrack;
  /// white .20 — столбцы гистограммы детализации, кроме максимального.
  final Color histBar;
  /// white .18 — контур кнопки карточки открытия (speed_profile.dart).
  final Color outline18;
  /// white .05 — разделитель строк детализации.
  final Color rowDivider;
  /// white .70 — подпись карточки «Замеров» на BZ3 (speed_profile.dart, +247 вынесено из литерала).
  final Color t70;
  /// white .75 — заголовок пустого состояния «Замеров» (band_card.dart, значение макета 2d/3d).
  final Color t75;
  /// white .80 — подпись чипа «Замеров» на BZ3 (speed_profile.dart, +247 вынесено из литерала).
  final Color t80;

  const AtlasColors({
    required this.bg,
    required this.card,
    required this.cardMuted,
    required this.cardActive,
    required this.exportPanel,
    required this.revealBg,
    required this.revealBorder,
    required this.progress,
    required this.progressTrack,
    required this.progressGhost,
    required this.onProgress,
    required this.info,
    required this.success,
    required this.gearP,
    required this.rec,
    required this.markOne,
    required this.markFive,
    required this.markFifteen,
    required this.rareWindow,
    required this.rareTint,
    required this.rareOutline,
    required this.hotWindow,
    required this.hotTint,
    required this.ghostFrontier,
    required this.newCellOutline,
    required this.chartBarIdle,
    required this.chartBarEarned,
    required this.t100,
    required this.t85,
    required this.t60,
    required this.t55,
    required this.t50,
    required this.t45,
    required this.t40,
    required this.t35,
    required this.t22,
    required this.line,
    required this.expAhead,
    required this.expOpen,
    required this.expMulti,
    required this.expBest,
    required this.expBestBorder,
    required this.expRareTint,
    required this.expHotTint,
    required this.expSwatchBorder,
    required this.detailFill,
    required this.ghostTrack,
    required this.histBar,
    required this.outline18,
    required this.rowDivider,
    required this.t70,
    required this.t75,
    required this.t80,
  });

  /// Тёмная тема — значения AtlasTokens до +247, бит в бит.
  static const dark = AtlasColors(
    bg: Color(0xFF07090D),
    card: Color(0xFF141A24),
    cardMuted: Color(0xFF101520),
    cardActive: Color(0xFF18222E),
    exportPanel: Color(0xFF0B0E13),
    revealBg: Color(0xFF141F1A),
    revealBorder: Color(0x405CE85C),
    progress: Color(0xFF1DE9B6),
    progressTrack: Color(0x14FFFFFF),
    progressGhost: Color(0x801DE9B6),
    onProgress: Color(0xFF00251C),
    info: Color(0xFF81D4FA),
    success: Color(0xFF5CE85C),
    gearP: Color(0xFF4FC3F7),
    rec: Color(0xFFFF5252),
    markOne: Color(0xFFC0895E),
    markFive: Color(0xFFB9C4CE),
    markFifteen: Color(0xFFE9C46A),
    rareWindow: Color(0xFF81D4FA),
    rareTint: Color(0x1281D4FA),
    rareOutline: Color(0x2E81D4FA),
    hotWindow: Color(0xFFFFB4A9),
    hotTint: Color(0x0FFFB4A9),
    ghostFrontier: Color(0x24FFFFFF),
    newCellOutline: Color(0x661DE9B6),
    chartBarIdle: Color(0x1AFFFFFF),
    chartBarEarned: Color(0x591DE9B6),
    t100: Color(0xFFFFFFFF),
    t85: Color(0xD9FFFFFF),
    t60: Color(0x99FFFFFF),
    t55: Color(0x8CFFFFFF),
    t50: Color(0x80FFFFFF),
    t45: Color(0x73FFFFFF),
    t40: Color(0x66FFFFFF),
    t35: Color(0x59FFFFFF),
    t22: Color(0x38FFFFFF),
    line: Color(0x14FFFFFF),
    expAhead: Color(0x0AFFFFFF),
    expOpen: Color(0x331DE9B6),
    expMulti: Color(0x751DE9B6),
    expBest: Color(0xA81DE9B6),
    expBestBorder: Color(0xFFE9C46A),
    expRareTint: Color(0x2481D4FA),
    expHotTint: Color(0x1FFFB4A9),
    expSwatchBorder: Color(0x1FFFFFFF),
    detailFill: Color(0x591DE9B6),
    ghostTrack: Color(0x1AFFFFFF),
    histBar: Color(0x33FFFFFF),
    outline18: Color(0x2EFFFFFF),
    rowDivider: Color(0x0DFFFFFF),
    t70: Color(0xB3FFFFFF),
    t75: Color(0xBFFFFFFF),
    t80: Color(0xCCFFFFFF),
  );

  /// Светлая тема (+249). Фон и карточки атласа светлые, бирюза прогресса
  /// — teal 700 с белым текстом, лестница текста t* — чёрный с альфой (t40
  /// и выше — контраст 4,5, t35 — 3,0, t22 — призрак). Экспортная шкала
  /// exp* и exportPanel равны тёмным: картинка экспорта всегда рисуется в
  /// тёмной теме (lib/widgets/atlas_export.dart).
  static const light = AtlasColors(
    bg: Color(0xFFF4F6F9),
    card: Color(0xFFFFFFFF),
    cardMuted: Color(0xFFEEF1F5),
    cardActive: Color(0xFFE4ECF3),
    exportPanel: Color(0xFF0B0E13),
    revealBg: Color(0xFFE3F2E5),
    revealBorder: Color(0x662E7D32),
    progress: Color(0xFF00796B),
    progressTrack: Color(0x1F000000),
    progressGhost: Color(0x8000796B),
    onProgress: Color(0xFFFFFFFF),
    info: Color(0xFF066F9F),
    success: Color(0xFF117911),
    gearP: Color(0xFF076F9E),
    rec: Color(0xFFD40000),
    markOne: Color(0xFFB47646),
    markFive: Color(0xFF71879C),
    markFifteen: Color(0xFFA77D19),
    rareWindow: Color(0xFF066F9F),
    rareTint: Color(0x140277BD),
    rareOutline: Color(0x4D0277BD),
    hotWindow: Color(0xFFCF1B00),
    hotTint: Color(0x12C62828),
    ghostFrontier: Color(0x29000000),
    newCellOutline: Color(0x9900796B),
    chartBarIdle: Color(0x1A000000),
    chartBarEarned: Color(0x5900796B),
    t100: Color(0xDE000000),
    t85: Color(0xCC000000),
    t60: Color(0xB2000000),
    t55: Color(0xAB000000),
    t50: Color(0xA3000000),
    t45: Color(0x9C000000),
    t40: Color(0x94000000),
    t35: Color(0x78000000),
    t22: Color(0x57000000),
    line: Color(0x1F000000),
    expAhead: Color(0x0AFFFFFF),
    expOpen: Color(0x331DE9B6),
    expMulti: Color(0x751DE9B6),
    expBest: Color(0xA81DE9B6),
    expBestBorder: Color(0xFFE9C46A),
    expRareTint: Color(0x2481D4FA),
    expHotTint: Color(0x1FFFB4A9),
    expSwatchBorder: Color(0x1FFFFFFF),
    detailFill: Color(0x4D00796B),
    ghostTrack: Color(0x1A000000),
    histBar: Color(0x33000000),
    outline18: Color(0x33000000),
    rowDivider: Color(0x14000000),
    t70: Color(0xBA000000),
    t75: Color(0xC2000000),
    t80: Color(0xC7000000),
  );

  /// Coverage-mark tint for a cell with [sessions] independent logical
  /// sessions. Levels are 1 / 5 / 15 (§6.4 thresholds kept from the
  /// reward engine — `star_up` fires at 5 and 15).
  Color markColor(int sessions) {
    if (sessions >= 15) return markFifteen;
    if (sessions >= 5) return markFive;
    return markOne;
  }

  static AtlasColors lerp(AtlasColors a, AtlasColors b, double t) =>
      AtlasColors(
        bg: Color.lerp(a.bg, b.bg, t)!,
        card: Color.lerp(a.card, b.card, t)!,
        cardMuted: Color.lerp(a.cardMuted, b.cardMuted, t)!,
        cardActive: Color.lerp(a.cardActive, b.cardActive, t)!,
        exportPanel: Color.lerp(a.exportPanel, b.exportPanel, t)!,
        revealBg: Color.lerp(a.revealBg, b.revealBg, t)!,
        revealBorder: Color.lerp(a.revealBorder, b.revealBorder, t)!,
        progress: Color.lerp(a.progress, b.progress, t)!,
        progressTrack: Color.lerp(a.progressTrack, b.progressTrack, t)!,
        progressGhost: Color.lerp(a.progressGhost, b.progressGhost, t)!,
        onProgress: Color.lerp(a.onProgress, b.onProgress, t)!,
        info: Color.lerp(a.info, b.info, t)!,
        success: Color.lerp(a.success, b.success, t)!,
        gearP: Color.lerp(a.gearP, b.gearP, t)!,
        rec: Color.lerp(a.rec, b.rec, t)!,
        markOne: Color.lerp(a.markOne, b.markOne, t)!,
        markFive: Color.lerp(a.markFive, b.markFive, t)!,
        markFifteen: Color.lerp(a.markFifteen, b.markFifteen, t)!,
        rareWindow: Color.lerp(a.rareWindow, b.rareWindow, t)!,
        rareTint: Color.lerp(a.rareTint, b.rareTint, t)!,
        rareOutline: Color.lerp(a.rareOutline, b.rareOutline, t)!,
        hotWindow: Color.lerp(a.hotWindow, b.hotWindow, t)!,
        hotTint: Color.lerp(a.hotTint, b.hotTint, t)!,
        ghostFrontier: Color.lerp(a.ghostFrontier, b.ghostFrontier, t)!,
        newCellOutline: Color.lerp(a.newCellOutline, b.newCellOutline, t)!,
        chartBarIdle: Color.lerp(a.chartBarIdle, b.chartBarIdle, t)!,
        chartBarEarned: Color.lerp(a.chartBarEarned, b.chartBarEarned, t)!,
        t100: Color.lerp(a.t100, b.t100, t)!,
        t85: Color.lerp(a.t85, b.t85, t)!,
        t60: Color.lerp(a.t60, b.t60, t)!,
        t55: Color.lerp(a.t55, b.t55, t)!,
        t50: Color.lerp(a.t50, b.t50, t)!,
        t45: Color.lerp(a.t45, b.t45, t)!,
        t40: Color.lerp(a.t40, b.t40, t)!,
        t35: Color.lerp(a.t35, b.t35, t)!,
        t22: Color.lerp(a.t22, b.t22, t)!,
        line: Color.lerp(a.line, b.line, t)!,
        expAhead: Color.lerp(a.expAhead, b.expAhead, t)!,
        expOpen: Color.lerp(a.expOpen, b.expOpen, t)!,
        expMulti: Color.lerp(a.expMulti, b.expMulti, t)!,
        expBest: Color.lerp(a.expBest, b.expBest, t)!,
        expBestBorder: Color.lerp(a.expBestBorder, b.expBestBorder, t)!,
        expRareTint: Color.lerp(a.expRareTint, b.expRareTint, t)!,
        expHotTint: Color.lerp(a.expHotTint, b.expHotTint, t)!,
        expSwatchBorder: Color.lerp(a.expSwatchBorder, b.expSwatchBorder, t)!,
        detailFill: Color.lerp(a.detailFill, b.detailFill, t)!,
        ghostTrack: Color.lerp(a.ghostTrack, b.ghostTrack, t)!,
        histBar: Color.lerp(a.histBar, b.histBar, t)!,
        outline18: Color.lerp(a.outline18, b.outline18, t)!,
        rowDivider: Color.lerp(a.rowDivider, b.rowDivider, t)!,
        t70: Color.lerp(a.t70, b.t70, t)!,
        t75: Color.lerp(a.t75, b.t75, t)!,
        t80: Color.lerp(a.t80, b.t80, t)!,
      );
}

/// The navigation badge of «Замеры» (§5): green dot `success`, **14 dp on
/// every device**, 2 dp outline in the colour of the surface underneath.
///
/// Material's own [Badge] has no border parameter, and the contract is
/// explicit about the outline (a borderless 8 dp dot was physically
/// invisible in the field — that is the whole reason the sticky plate
/// §6.11 exists), so the dot is drawn by hand.
class MeasureBadge extends StatelessWidget {
  final Widget child;
  final bool visible;

  /// Colour of the surface behind the badge — the outline paints in it
  /// so the dot reads as a hole punched in the icon. null — фон атласа
  /// из темы (`atlas.bg`); до +247 это было значение по умолчанию
  /// тот же цвет константой; константы по умолчанию из темы не бывает.
  final Color? surface;

  const MeasureBadge({
    super.key,
    required this.child,
    required this.visible,
    this.surface,
  });

  @override
  Widget build(BuildContext context) {
    if (!visible) return child;
    final colors = context.colors;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          top: -3,
          right: -6,
          child: Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              color: colors.atlas.success,
              shape: BoxShape.circle,
              border: Border.all(color: surface ?? colors.atlas.bg, width: 2),
            ),
          ),
        ),
      ],
    );
  }
}
