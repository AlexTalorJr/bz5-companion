// v0.1.64+163 «Замеры по контракту, заход A» — the band card of the
// «Замеры» screen (canon 1.2 §6.1, mockups 1i-A / 2a / 3a).
//
// Three stages, ONE card:
//   • тихая    — the band is not in the set; the card is not built at
//                all (no empty slots — the set is decided by the caller);
//   • зреющая  — «Полоса 60» + «зреет», the 0…120 s bar, «96 с из 120»;
//   • дозревшая— «Полоса 50» + «дозрела, замер этой поездки», the big
//                number + «кВт·ч/100 км» + «около 430 км».
// The maturing → matured transition is an AnimatedCrossFade ≤ 300 мс.
//
// DATA SOURCE (+163, решение владельца 26.07 п.1): the card renders the
// LEDGER, never the session overlay — the number on the card is the
// number that will land in the atlas. The atlas line («в атласе 12.6
// за 3 поездки») rides on BOTH stages whenever the cell already has a
// measurement in the display window: after a parked rotation the
// matured card collapses into a fresh maturing round, and the number
// the driver cares about stays on screen — already weight-updated.
//
// v0.1.66+165: the dimensions are NO LONGER the +163 mockup literals.
// Мокапы 1.3 рисовались на холсте 2175 без сверки с существующей
// шкалой приложения (и с рейлом 150 px против реальных 80 dp), из-за
// чего экран вышел примерно вдвое крупнее всего остального. Числа
// ниже — ступени общей лестницы (11/12/13/16/18/24/32), радиус 12,
// отступ 14. Гейт BD4 держит их на лестнице, BD6 — арифметику слота
// (82 + 10 = 92 dp, восемь карточек в колонке 736). «Примерно так
// же» по-прежнему регрессия.

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import '../services/speed_profile_service.dart';
import '../theme/app_colors.dart';
import 'atlas_grid.dart' show atlasPlural;

/// The ONE place range is derived from consumption (regress BB4):
/// 65.28 ÷ расход × 100, rounded to 5 km (canon §6.1 / §8). Every
/// surface — band cards, the summary card — calls this helper.
int atlasRangeKm(double kwh100) =>
    ((SpeedProfileService.packCapacityKwh / kwh100 * 100.0) / 5.0)
        .round() *
    5;

/// Everything one band card needs, resolved by the screen: the live
/// side (stage + progress + this-drive number) and the atlas side
/// (weighted mean + independent drives in the display window).
class BandCardModel {
  final int band;

  /// Steady seconds of the band's deepest live cell (0 when the band
  /// is in the set only through its atlas measurement).
  final double timeS;

  /// This drive's consumption — the deepest live cell's kwh100; null
  /// until the cell has any distance.
  final double? kwh100;

  /// Atlas line: the cell's weighted mean in the display window, null
  /// when the cell has no snapshot there yet.
  final double? atlasMean;

  /// Independent drives behind [atlasMean] (contract dedup count).
  final int atlasDrives;

  /// Температурное окно, в которое замер копится ПРЯМО СЕЙЧАС (нижняя
  /// граница пятиградусной ступени). v0.1.98+197.
  ///
  /// Стоит в подписи стадии, потому что с этого патча полоска считает
  /// именно это окно и при его смене начинается заново. Без подписи
  /// откат выглядел бы новой поломкой; с подписью видно причину —
  /// градусы сменились. null = температуры нет, подпись опускаем.
  final int? tempWindow;

  const BandCardModel({
    required this.band,
    required this.timeS,
    this.tempWindow,
    required this.kwh100,
    required this.atlasMean,
    required this.atlasDrives,
  });

  bool get matured => timeS >= kBandMinSeconds;
}

class BandCard extends StatelessWidget {
  final BandCardModel model;

  /// BZ3 (720×1106) renders the 3a numbers; BZ5 the 1i-A numbers.
  final bool bz3;

  const BandCard({super.key, required this.model, required this.bz3});

  @override
  Widget build(BuildContext context) {
    final m = model;
    return Container(
      constraints: bz3 ? null : const BoxConstraints(minHeight: 82),
      decoration: BoxDecoration(
        color: context.colors.atlas.card,
        borderRadius: BorderRadius.circular(12),
      ),
      padding: bz3
          ? const EdgeInsets.all(12)
          : const EdgeInsets.all(14),
      child: bz3
          // 3a (720 wide): stacked — title block, then the stage body
          // full-width beneath (the bar needs a bounded width).
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _leftBlock(context.colors),
                const SizedBox(height: 12),
                _crossFade(context.colors),
              ],
            )
          // 1i-A: two-block row, the stage body flushed right.
          //
          // ── ШИРИНЫ ДОЛЯМИ, А НЕ ЧИСЛОМ. v0.1.97+196 ──
          //
          // Левый блок стоял жёстко в 200 dp, и подпись стадии обрезалась
          // на любом экране: ширину мерили на АНГЛИЙСКОЙ подписи зреющей
          // полосы («140–144 km/h · maturing», около 152 px), а самая
          // длинная — русская подпись ДОЗРЕВШЕЙ («88–92 км/ч · дозрела,
          // замер этой поездки», около 240). Поле 05.08: «замер это…».
          //
          // Число заменено долями, потому что чинить надо не промах в
          // сорок пикселей, а зависимость от угаданного холста: доли
          // подстраиваются под любую ширину сами. Три к двум, а не
          // поровну: левому блоку нужна длинная фраза, правому — цифра и
          // одна подпись под ней.
          //
          // Правая доля обязана остаться ГИБКОЙ (`Expanded`), а не
          // ужаться по содержимому: бар зреющей стадии тянется на всю
          // ширину, и в нефлексовом ребёнке `Row` он получил бы
          // бесконечную ширину и уронил раскладку.
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(flex: 3, child: _leftBlock(context.colors)),
                const SizedBox(width: 32),
                Expanded(flex: 2, child: _crossFade(context.colors)),
              ],
            ),
    );
  }

  Widget _crossFade(AppColors colors) {
    return AnimatedCrossFade(
      duration: const Duration(milliseconds: 280),
      crossFadeState: model.matured
          ? CrossFadeState.showSecond
          : CrossFadeState.showFirst,
      firstChild: _maturingRight(colors),
      secondChild: _maturedRight(colors),
      alignment: bz3 ? Alignment.centerLeft : Alignment.centerRight,
    );
  }

  Widget _leftBlock(AppColors colors) {
    final m = model;
    // ── ОКНО ПОЛОСЫ НАЗВАНО ВСЛУХ, И БЕЗ НОВОЙ СТРОКИ ──
    //
    // v0.1.94+193. Полоса 50 принимает 48…52 настоящих километра в час при
    // шаге полос в десять — то есть шесть километров из десяти не
    // принадлежат никакой полосе. Диагностика: 10 999 тиков из 16 387 легли
    // «вне». Владелец видел замерший бар и читал это как сбой прибора, а
    // прибор был прав.
    //
    // Границы ВЫВОДЯТСЯ из `kBandHalfWidthKmh`, а не написаны цифрами:
    // литерал разошёлся бы с константой при первой же её правке.
    //
    // Кладётся в строку стадии, а не отдельной строкой, и это не косметика.
    // Слот карточки — 82 + 10 = 92 dp, восемь карточек в колонке 736
    // (гейт BD6). Четвёртая строка в левом блоке растит его примерно до 92,
    // и в колонку встала бы одна карточка меньше — цена, которой можно не
    // платить: окно и стадия описывают одно и то же, просто с разных сторон.
    final window = S
        .of('measure.band_window')
        .replaceFirst('{lo}', '${m.band - kBandHalfWidthKmh}')
        .replaceFirst('{hi}', '${m.band + kBandHalfWidthKmh}');
    // v0.1.98+197: окно температуры в конце подписи. Полоска с этого
    // патча считает клетку текущего окна, и при смене окна счёт идёт
    // заново — подпись объясняет откат ровно в тот момент, когда он
    // случается. Пятиградусная ступень: нижняя граница и следующая.
    final tw = m.tempWindow;
    final tail = tw == null
        ? ''
        : ' · ' +
            S
                .of('measure.temp_window')
                .replaceFirst('{lo}', '$tw')
                .replaceFirst('{hi}', '${tw + kAtlasWindowStepC}');
    final stage = '$window · ' +
        (m.matured
            ? S.of('measure.stage_matured')
            : S.of('measure.stage_maturing')) +
        tail;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${S.of('measure.band')} ${m.band}',
            style: TextStyle(
                fontSize: bz3 ? 16 : 18,
                fontWeight: FontWeight.w500,
                color: colors.atlas.t85)),
        const SizedBox(height: 2),
        // Одна строка ЖЁСТКО. Без этого длинная подпись обернулась бы во
        // вторую, левый блок вырос бы, и слот 82 + 10 поехал бы ровно так,
        // как если бы окно стояло отдельной строкой, — то есть смысл
        // объединения потерялся бы молча.
        //
        // v0.1.97+196: прежний замер здесь врал и стоил поля. Он назывался
        // «самая длинная подпись — 140–144 km/h · maturing, около 152 px в
        // слоте 200», но это подпись ЗРЕЮЩЕЙ полосы и по-английски. Самая
        // длинная — русская подпись дозревшей, около 240 px, и в слот 200
        // она не влезала никогда. Слота больше нет, ширина берётся долей
        // от карточки; многоточие осталось последней защитой, а не
        // ежедневным состоянием.
        Text(stage,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: bz3 ? 11 : 12, color: colors.atlas.t40)),
        // Atlas line (решение 26.07 п.3, расширено на обе стадии): the
        // collected number stays visible through a fresh maturing round.
        if (m.atlasMean != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              S
                  .of('measure.in_atlas')
                  .replaceFirst('{x}', m.atlasMean!.toStringAsFixed(1))
                  .replaceFirst('{n}', '${m.atlasDrives}')
                  .replaceFirst(
                      '{trips}',
                      atlasPlural(
                          m.atlasDrives,
                          S.of('measure.trip_one'),
                          S.of('measure.trip_few'),
                          S.of('measure.trip_many'))),
              style: TextStyle(
                  fontSize: bz3 ? 11 : 12, color: colors.atlas.t40),
            ),
          ),
      ],
    );
  }

  /// Maturing stage: the 0…120 s bar + «96 с из 120» under it. The bar
  /// crawls smoothly, never changes colour, never pulses at the finish
  /// (canon §6.1).
  Widget _maturingRight(AppColors colors) {
    final m = model;
    final barH = bz3 ? 12.0 : 14.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(barH / 2),
          child: LinearProgressIndicator(
            value: (m.timeS / kBandMinSeconds).clamp(0.0, 1.0),
            minHeight: barH,
            backgroundColor: colors.atlas.progressTrack,
            color: colors.atlas.progress,
          ),
        ),
        SizedBox(height: bz3 ? 12 : 10),
        Text(
          S
              .of('measure.of_120')
              .replaceFirst('{s}', '${m.timeS.floor()}')
              .replaceFirst('{m}', '${kBandMinSeconds.floor()}'),
          style: TextStyle(fontSize: bz3 ? 11 : 12, color: colors.atlas.t40),
        ),
      ],
    );
  }

  /// Matured stage: baseline-aligned number row, right-flushed. BZ3
  /// drops the range line (canon §7.4 — no derived range on the narrow
  /// head unit). A regen-heavy band (kwh100 ≤ 0.5) shows the number
  /// without a range — «≈ −65280 км» would be arithmetic, not truth.
  Widget _maturedRight(AppColors colors) {
    final m = model;
    final cons = m.kwh100;
    final numText = cons == null ? '—' : cons.toStringAsFixed(1);
    // v0.1.94+193 сделал строку «около N км» гибкой, чтобы она не врала
    // обрезанным числом. Поле 05.08 показало, чем это кончилось на самом
    // экране: «16.7 кВт·ч/100 км около…» — числа не видно вовсе. Честно,
    // но бесполезно, и одной строкой это не лечится: трём кускам в ряд
    // нужно около 300 dp, а свободно было около 30.
    //
    // v0.1.97+196, решение владельца по фотографии: цифра поднимается
    // наверх, обе подписи уходят под неё ОДНОЙ строкой размера левой
    // колонки. Ширины нужно вдвое меньше, высота карточки не растёт —
    // левый блок и так стоит в три строки, слот 82 + 10 цел (гейт BD6).
    //
    // Диапазон приклеен к единице, а не живёт отдельным `Text`: два
    // куска в столбик снова разошлись бы по ширине, и обрезался бы тот,
    // что длиннее. Один кусок — один обрыв, видимый многоточием.
    final unit = S.of('measure.kwh100');
    final range = (!bz3 && cons != null && cons > 0.5)
        ? S
            .of('measure.range_est')
            .replaceFirst('{km}', '${atlasRangeKm(cons)}')
        : null;
    final caption = Text(
      range == null ? unit : '$unit · $range',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: TextStyle(fontSize: bz3 ? 11 : 12, color: colors.atlas.t50),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(numText,
            style: TextStyle(
                fontSize: bz3 ? 24 : 32,
                fontWeight: FontWeight.w700,
                color: colors.atlas.t100,
                fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(height: 2),
        caption,
      ],
    );
  }
}

/// The 2d / 3d empty state: icon → title → a ghost band card at
/// opacity .4 with its explaining caption. No tutorials, no buttons.
class BandEmptyState extends StatelessWidget {
  final bool bz3;
  const BandEmptyState({super.key, required this.bz3});

  @override
  Widget build(BuildContext context) {
    final ghost = Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: context.colors.atlas.cardMuted,
        borderRadius: BorderRadius.circular(12),
      ),
      padding: bz3
          ? const EdgeInsets.all(12)
          : const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${S.of('measure.band')} 60',
              style: TextStyle(
                  fontSize: bz3 ? 16 : 18,
                  fontWeight: FontWeight.w500,
                  color: context.colors.atlas.t85)),
          SizedBox(height: bz3 ? 10 : 12),
          Text(
              S
                  .of('measure.of_120')
                  .replaceFirst('{s}', '96')
                  .replaceFirst('{m}', '${kBandMinSeconds.floor()}'),
              style: TextStyle(
                  fontSize: bz3 ? 11 : 12, color: context.colors.atlas.t60)),
          SizedBox(height: bz3 ? 10 : 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(bz3 ? 6 : 7),
            child: LinearProgressIndicator(
              value: 0.8,
              minHeight: bz3 ? 12 : 14,
              backgroundColor: context.colors.atlas.ghostTrack,
              color: context.colors.atlas.progressGhost,
            ),
          ),
        ],
      ),
    );
    // +164 [2d/3d]: the caption moved OUT of the ghost. Inside it read
    // as part of the fake card; outside it is what it actually is — a
    // sentence about the picture above.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(S.of('measure.empty_title'),
            style: TextStyle(
                fontSize: bz3 ? 20 : 24,
                height: 1.35,
                fontWeight: FontWeight.w500,
                // white .75 — the 2d/3d mockup value; deliberately a
                // local literal, .75 is not a rung of the §2 ladder.
                color: context.colors.atlas.t75)),
        SizedBox(height: bz3 ? 14 : 18),
        Text(S.of('measure.empty_body'),
            style: TextStyle(
                fontSize: bz3 ? 14 : 16,
                height: 1.45,
                color: context.colors.atlas.t60)),
        SizedBox(height: bz3 ? 24 : 32),
        // BB6: the ghost stays at exactly .4.
        Opacity(opacity: 0.4, child: ghost),
        SizedBox(height: bz3 ? 12 : 14),
        Text(S.of('measure.empty_ghost'),
            style: TextStyle(
                fontSize: bz3 ? 11 : 12, color: context.colors.atlas.t50)),
      ],
    );
  }
}
