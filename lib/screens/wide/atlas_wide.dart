// v0.1.62+161 «Атлас» patch 3 — the BZ5 atlas (SPEC.md v1.1 §7.2,
// mockup [2c]). A pushed route, entered from the parked «Замеры» screen.
//
// Head-unit rules, all three from the contract: viewing only («тап по
// ячейке ничего не открывает»), parking only, and an explicit «детали на
// телефоне» line so the driver is never left hunting for a tap target
// that does not exist.
//
// ~9 windows fit at 2175 dp without scrolling; wider matrices swipe
// horizontally with the band column pinned (AtlasGrid does that itself).

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/atlas_projection.dart';
import '../../l10n/strings.dart';
import '../../services/connection.dart';
import '../../services/locale_service.dart';
import '../../services/speed_profile_service.dart';
import '../../theme/app_colors.dart';
import '../../widgets/atlas_grid.dart';
import '../../widgets/atlas_speed_cost.dart';
import '../atlas_cell_detail.dart';

class AtlasWideScreen extends StatefulWidget {
  const AtlasWideScreen({super.key});

  @override
  State<AtlasWideScreen> createState() => _AtlasWideScreenState();
}

class _AtlasWideScreenState extends State<AtlasWideScreen> {
  Future<AtlasGridData>? _future;

  /// +162: re-read when the atlas on disk moves (freeze / reveal / «Ок»).
  int _loadedRevision = -1;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    final db = context.read<ConnectionService>().db;
    final sp = context.read<SpeedProfileService>();
    _loadedRevision = sp.atlasRevision;
    _future = db
        .getAtlasSnapshotsForGrid(maxBand: kAtlasBandMaxKmh)
        .then((rows) => AtlasGridData.fromRows(rows,
            // +164 (BC7b): rows of the RUNNING session are provisional
            // chunks — §6.13 paints them, the grid must not count them.
            activeSessionUid: sp.atlasSessionUid));
  }

  @override
  Widget build(BuildContext context) {
    context.watch<LocaleService>();
    // +162 (field verdict 25.07): no motion gate. The map holds nothing
    // live, so hiding it bought nothing and the blocking panel annoyed.
    final sp = context.watch<SpeedProfileService>();
    if (sp.atlasRevision != _loadedRevision) _reload();
    final pending = [
      for (final c in sp.atlasPendingCells())
        AtlasPending(band: c.band, window: c.window, kwh100: c.kwh100),
    ];
    final intent = sp.atlasIntent;

    return Scaffold(
      backgroundColor: context.colors.atlas.bg,
      body: SafeArea(
        minimum: const EdgeInsets.only(top: 8),
        child: FutureBuilder<AtlasGridData>(
          future: _future,
          builder: (context, snap) {
            if (snap.hasError) {
              return Center(
                child: Text('${S.of('atlas.load_failed')} ${snap.error}',
                    style: TextStyle(color: context.colors.atlas.t60)),
              );
            }
            if (!snap.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final data = snap.data!;
            return Padding(
              padding: const EdgeInsets.fromLTRB(26, 16, 26, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back, size: 34),
                        color: context.colors.atlas.t85,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 8),
                      Text(S.of('atlas.title_hu'),
                          style: TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w500,
                              letterSpacing: 2,
                              color: context.colors.atlas.t100)),
                      const SizedBox(width: 26),
                      Text(
                        atlasCountsLabel(data.cellCount, data.bandCount),
                        style: TextStyle(
                            fontSize: 22, color: context.colors.atlas.t55),
                      ),
                      const Spacer(),
                      Text(S.of('atlas.tap_for_detail'),
                          style: TextStyle(
                              fontSize: 20, color: context.colors.atlas.t40)),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Expanded(
                    child: ListView(
                      children: [
                        AtlasGrid(
                          data: data,
                          scale: AtlasGridScale.bz5,
                          pending: pending,
                          intentKey: intent?.key,
                          // ── КЛЕТКИ ОЖИЛИ. v0.2.0+199 ──
                          //
                          // Здесь стояло «Cells are dead by contract on
                          // the head unit», и это было решение владельца:
                          // подробности смотреть на телефоне. Владелец
                          // ОТМЕНИЛ его 10.08 своими словами: «я думал
                          // что будет удобно смотреть на телефоне, но по
                          // факту хочется после поездки или на светофоре
                          // посмотреть на машине».
                          //
                          // Причины безопасности за прежним запретом не
                          // стояло — это была догадка об удобстве, и
                          // поле её опровергло. Снимаем явно, с записью,
                          // а не тихо.
                          onTapCell: (cell) =>
                              Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => MediaQuery(
                              // Экран подробностей рисовался под телефон:
                              // шрифты 11–20. На вытянутой руке в машине
                              // это не читается. Множитель растит ТОЛЬКО
                              // текст и не трогает раскладку — экран
                              // прокручиваемый, а единственная коробка с
                              // жёсткой высотой держит столбики, а не
                              // буквы, и переполниться ей нечем.
                              data: MediaQuery.of(context).copyWith(
                                textScaler: const TextScaler.linear(1.7),
                              ),
                              child: AtlasCellDetailScreen(cell: cell),
                            ),
                          )),
                        ),
                        if (pending.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(S.of('atlas.pending_note'),
                              style: TextStyle(
                                  fontSize: 18, color: context.colors.atlas.t45)),
                        ],
                        AtlasSpeedCostLine(data: data, fontSize: 22),
                        const SizedBox(height: 20),
                        const AtlasMarkLegend(fontSize: 18),
                        const SizedBox(height: 18),
                        AtlasYearRow(data: data, scaleFactor: 1.7),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
