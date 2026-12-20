// v0.1.62+161 «Атлас» patch 3 — the shareable 1080×1350 PNG
// (SPEC.md v1.1 §6.12, mockups [5g] / [5h]).
//
// HOW THE CAPTURE WORKS (owner decision, 25.07 — «Поделиться только для
// телефона, делай как предлагаешь»): the artwork is rendered on a VISIBLE
// preview route and captured from that live RepaintBoundary. The
// alternative — an off-screen render — is a trap: `Offstage` subtrees are
// never painted, so `toImage` on a boundary inside one throws, and the
// manual PipelineOwner/RenderView dance is ~60 lines of version-sensitive
// plumbing for zero user benefit. A preview also means the owner sees
// exactly what leaves the phone before it leaves.
//
// The boundary is laid out at exactly 1080×1350 logical px, so
// `toImage(pixelRatio: 2.0)` is a 2160×2700 PNG regardless of the screen
// it was previewed on (v0.2.0+199 — числа в клетках требуют плотности). The outer FittedBox only scales the PAINTED
// result down to the viewport; the boundary keeps its own size.
//
// Deviation on the cell size (documented): the contract says «клетка
// 15×15 px», which is the CSS pixel of the 360-wide mockup. On the
// 1080-wide canvas the same fixed cell is 45 dp (≈40 after the
// fit-to-canvas factor). The invariant that matters — a FIXED cell so
// the whole 11×12 matrix is always present, never a screenshot of the
// visible part — is preserved, and the bigger cell is what makes
// checklist п.14 (open cells distinguishable in a compressed PNG on a
// white feed) actually pass.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../data/atlas_projection.dart';
import '../l10n/strings.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import 'atlas_grid.dart' show atlasDaysWord, atlasMonthNamesFull;

/// Install page the QR points at (§6.12 п.6).
const String kAtlasShareUrl =
    'https://apkpure.com/p/com.bz5companion.bz5_companion';

/// Below this many open cells the hero line speaks in the «начато»
/// register instead of the «собрано» one (mockup [5h] vs [5g]).
const int kAtlasHeroMatureCells = 3;

/// Preview + share route. Phone only — the head unit is a viewer
/// («просмотр — детали на телефоне», §7.2) and has no share sheet worth
/// the name.
class AtlasExportScreen extends StatefulWidget {
  final AtlasGridData data;
  const AtlasExportScreen({super.key, required this.data});

  @override
  State<AtlasExportScreen> createState() => _AtlasExportScreenState();
}

class _AtlasExportScreenState extends State<AtlasExportScreen> {
  final GlobalKey _boundaryKey = GlobalKey();
  bool _busy = false;

  Future<void> _share() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ctx = _boundaryKey.currentContext;
      final obj = ctx?.findRenderObject();
      if (obj is! RenderRepaintBoundary) {
        throw StateError('export boundary not mounted');
      }
      // ── КАРТИНКА ВДВОЕ КРУПНЕЕ. v0.2.0+199 ──
      //
      // Была 1080×1350 при pixelRatio 1.0. С числами внутри клеток этого
      // мало: цифра в клетке 45 px рисуется шрифтом 17 и в сжатом PNG
      // расплывается ровно там, где её и надо прочитать.
      //
      // pixelRatio 2.0 даёт 2160×2700 без единой правки раскладки —
      // границе по-прежнему 1080×1350 логических точек, меняется только
      // плотность. Владелец 10.08: «необязательно, чтобы картинка
      // помещалась на экране, она может быть и больше размерностью, но с
      // данными».
      final image = await obj.toImage(pixelRatio: 2.0);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (png == null) throw StateError('png encode returned null');
      final dir = await getTemporaryDirectory();
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(RegExp(r'[^0-9]'), '')
          .substring(0, 14);
      final name = 'bz5_atlas_$stamp.png';
      final file = File('${dir.path}/$name');
      await file.writeAsBytes(png.buffer.asUint8List(), flush: true);
      // ignore: deprecated_member_use
      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'image/png', name: name)],
        subject: S.of('export.share_subject'),
        text: S.of('export.share_text'),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${S.of('export.failed')} $e'),
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.colors.atlas.bg,
      appBar: AppBar(title: Text(S.of('export.title'))),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: RepaintBoundary(
                    key: _boundaryKey,
                    // v0.2.50+249: картинка экспорта — всегда в тёмной
                    // теме, как до +249: это изображение для чужой ленты,
                    // тема приложения у отправителя тут ни при чём.
                    // Экспортная шкала (exp*) рассчитана на тёмную панель;
                    // её светлые значения равны тёмным только для
                    // полноты таблицы.
                    child: Theme(
                      data: buildDarkTheme(),
                      child: AtlasExportArtwork(data: widget.data),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
            child: Column(
              children: [
                Text(S.of('export.caption'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 11, color: context.colors.atlas.t45)),
                const SizedBox(height: 10),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: context.colors.atlas.progress,
                    foregroundColor: context.colors.atlas.onProgress,
                    shape: const StadiumBorder(),
                    padding: const EdgeInsets.symmetric(
                        vertical: 12, horizontal: 28),
                  ),
                  onPressed: _busy ? null : _share,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.ios_share, size: 20),
                  label: Text(S.of('export.share')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The artwork itself: exactly 1080×1350 logical px.
class AtlasExportArtwork extends StatelessWidget {
  final AtlasGridData data;
  const AtlasExportArtwork({super.key, required this.data});

  static const double kWidth = 1080;
  static const double kHeight = 1350;

  /// Fill class of one matrix cell (§6.12 table).
  static Color _fill(
      AppColors colors, AtlasGridData d, int band, int? window) {
    final c = d.byKey[atlasCellKey(band, window)];
    if (c == null) return colors.atlas.expAhead;
    if (d.best != null && d.best!.key == c.key) return colors.atlas.expBest;
    return c.sessions >= 2 ? colors.atlas.expMulti : colors.atlas.expOpen;
  }

  String _hero() {
    final months = atlasMonthNamesFull();
    final best = data.best;
    final first = data.firstCell;
    final days = data.daysCollected();
    if (data.cellCount >= kAtlasHeroMatureCells && best != null) {
      return S
          .of('export.hero_mature')
          .replaceFirst('{n}', '$days')
          .replaceFirst('{days}', atlasDaysWord(days))
          .replaceFirst('{v}', '${best.band}')
          .replaceFirst('{w}', _windowWord(best.window))
          .replaceFirst('{x}', best.mean.toStringAsFixed(1));
    }
    if (first != null) {
      return S
          .of('export.hero_early')
          .replaceFirst('{n}', '$days')
          .replaceFirst('{days}', atlasDaysWord(days))
          .replaceFirst('{v}', '${first.band}')
          .replaceFirst('{w}', _windowWord(first.window))
          .replaceFirst('{x}', first.mean.toStringAsFixed(1));
    }
    // Empty atlas — honest, still shareable («карта впереди»).
    return S.of('export.hero_none').replaceFirst(
        '{month}', months[DateTime.now().month - 1]);
  }

  static String _windowWord(int? w) =>
      w == null ? S.of('atlas.window_unknown') : '${atlasWindowLabel(w)}°';

  @override
  Widget build(BuildContext context) {
    final months = atlasMonthNamesFull();
    final now = DateTime.now();
    final bands = atlasAllBands();
    final windows = atlasAllWindows();

    return SizedBox(
      width: kWidth,
      height: kHeight,
      child: ColoredBox(
        color: context.colors.atlas.bg,
        child: Center(
          // Fit-to-canvas: the column is laid out at its intrinsic
          // height and scaled to the canvas. Overflow stripes in a
          // shared PNG are unacceptable, and BoxFit.contain makes them
          // structurally impossible.
          child: FittedBox(
            fit: BoxFit.contain,
            child: SizedBox(
              width: kWidth,
              child: Padding(
                padding: const EdgeInsets.all(60),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1. Name + month.
                    Row(
                      children: [
                        Icon(Icons.speed,
                            size: 54, color: context.colors.atlas.progress),
                        const SizedBox(width: 24),
                        Text('BZ5 Companion',
                            style: TextStyle(
                                fontSize: 39,
                                fontWeight: FontWeight.w500,
                                letterSpacing: 0.9,
                                color: context.colors.atlas.t100)),
                        const Spacer(),
                        Text(
                          S
                              .of('export.month_line')
                              .replaceFirst('{month}', months[now.month - 1])
                              .replaceFirst('{year}', '${now.year}'),
                          style: TextStyle(
                              fontSize: 33, color: context.colors.atlas.t40),
                        ),
                      ],
                    ),
                    const SizedBox(height: 42),
                    // 2. Hero line for a recipient who has never seen
                    // the grid.
                    Text(_hero(),
                        style: TextStyle(
                            fontSize: 45,
                            height: 1.4,
                            color: context.colors.atlas.t85)),
                    const SizedBox(height: 42),
                    // 3–4. The WHOLE matrix + axis captions.
                    _ExportMatrix(data: data, bands: bands, windows: windows),
                    const SizedBox(height: 42),
                    // 5–6. Legend + QR.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        const Expanded(child: _ExportLegend()),
                        const SizedBox(width: 36),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: context.colors.bg.white,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: QrImageView(
                            data: kAtlasShareUrl,
                            version: QrVersions.auto,
                            size: 168,
                            backgroundColor: context.colors.bg.white,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 30),
                    Text(S.of('export.footer'),
                        style: TextStyle(
                            fontSize: 27,
                            height: 1.5,
                            color: context.colors.atlas.t35)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExportMatrix extends StatelessWidget {
  final AtlasGridData data;
  final List<int> bands;
  final List<int?> windows;
  const _ExportMatrix({
    required this.data,
    required this.bands,
    required this.windows,
  });

  static const double _cell = 45;
  static const double _gap = 6;
  static const double _labelW = 66;

  /// Bands that carry at least one OPEN cell — the label is brighter for
  /// them. Ghosts do not exist in the export (§6.12: the whole map is
  /// drawn, unopened cells are a thin slab, never a dashed outline).
  Set<int> get _liveBands => {for (final c in data.cells) c.band};

  /// Расход клетки, если в ней вообще ездили. v0.2.0+199.
  ///
  /// Тот же `mean`, что показывает экран атласа, — взвешенное по ровным
  /// секундам среднее. Второго расчёта нет намеренно: два места, где
  /// одно и то же число считается по-своему, однажды разойдутся, и
  /// разойдутся молча.
  double? _meanOf(int band, int? window) {
    for (final c in data.cells) {
      if (c.band == band && c.window == window) return c.mean;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.colors.atlas.exportPanel,
        border: Border.all(color: context.colors.atlas.line, width: 1.5),
        borderRadius: BorderRadius.circular(36),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 36),
      child: Column(
        children: [
          // Window class strip (§6.9 tints, .14 / .12 in the export).
          Row(
            children: [
              const SizedBox(width: _labelW),
              for (final w in windows) ...[
                const SizedBox(width: _gap),
                Expanded(
                  child: Container(
                    height: 27,
                    decoration: BoxDecoration(
                      color: atlasWindowIsRare(w)
                          ? context.colors.atlas.expRareTint
                          : (atlasWindowIsHot(w)
                              ? context.colors.atlas.expHotTint
                              : null),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ],
            ],
          ),
          for (final b in bands) ...[
            const SizedBox(height: _gap),
            Row(
              children: [
                SizedBox(
                  width: _labelW,
                  child: Text(
                    '$b',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: _liveBands.contains(b)
                          ? FontWeight.w500
                          : FontWeight.w400,
                      color: _liveBands.contains(b)
                          ? context.colors.atlas.t55
                          : context.colors.atlas.t35,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                for (final w in windows) ...[
                  const SizedBox(width: _gap),
                  Expanded(
                    child: _ExportCell(
                      fill: AtlasExportArtwork._fill(context.colors, data, b, w),
                      best: data.best != null &&
                          data.best!.band == b &&
                          data.best!.window == w,
                      mean: _meanOf(b, w),
                    ),
                  ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 15),
          // Edge window captions (§6.12 п.4).
          Padding(
            padding: const EdgeInsets.only(left: _labelW + _gap),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final s in const ['≤ −20°', '0–5°', '20–25°', '+40°'])
                  Text(s,
                      style: TextStyle(
                          fontSize: 24, color: context.colors.atlas.t35)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ExportCell extends StatelessWidget {
  final Color fill;
  final bool best;

  /// Расход клетки, кВт·ч на 100 км. null — в этом окне не ездили.
  final double? mean;

  const _ExportCell({required this.fill, required this.best, this.mean});

  @override
  Widget build(BuildContext context) {
    // ── ЧИСЛА В КЛЕТКАХ. v0.2.0+199, поле 10.08 ──
    //
    // Владелец: «экспорт показывает картинку с пустыми ячейками, в них
    // ничего нет, это бессмысленно». Так и было: раскрашенная сетка без
    // единой цифры. Цвет отвечал на вопрос «ездил ли я тут», а на
    // главный вопрос — «сколько там расход» — картинка не отвечала, и
    // переслать её было незачем.
    //
    // Пустыми остаются только клетки, где не ездили: там числа нет, и
    // рисовать нечего. Пустая клетка означает пусто, а не «не влезло».
    final m = mean;
    return Container(
      height: _ExportMatrix._cell,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(6),
        border: best
            ? Border.all(color: context.colors.atlas.expBestBorder, width: 4.5)
            : null,
      ),
      child: m == null
          ? null
          : Text(
              m.toStringAsFixed(1),
              maxLines: 1,
              style: TextStyle(
                fontSize: 17,
                height: 1.0,
                fontWeight: FontWeight.w600,
                color: context.colors.atlas.exportPanel,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
    );
  }
}

class _ExportLegend extends StatelessWidget {
  const _ExportLegend();

  @override
  Widget build(BuildContext context) {
    Widget row(Color fill, Color border, double width, String label) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: border, width: width),
                ),
              ),
              const SizedBox(width: 21),
              Text(label,
                  style: TextStyle(
                      fontSize: 30, color: context.colors.atlas.t55)),
            ],
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row(context.colors.atlas.expOpen, context.colors.atlas.expSwatchBorder, 3,
            S.of('export.legend_open')),
        row(context.colors.atlas.expMulti, context.colors.atlas.expSwatchBorder, 3,
            S.of('export.legend_multi')),
        row(context.colors.atlas.expBest, context.colors.atlas.expBestBorder, 4.5,
            S.of('export.legend_best')),
        row(context.colors.atlas.expRareTint, context.colors.atlas.rareOutline, 3,
            S.of('export.legend_rare')),
        row(context.colors.atlas.expAhead, context.colors.atlas.expSwatchBorder, 3,
            S.of('export.legend_ahead')),
      ],
    );
  }
}
