/// v0.2.54+253 — ПАСПОРТ БАТАРЕИ: РИСОВАНИЕ PDF.
///
/// Три страницы A4. Все числа и выводы готовит battery_passport.dart,
/// здесь только вид: раздел без данных становится строкой «данных пока
/// мало». Файл читают вне приложения, поэтому он всегда светлый и несёт
/// свой шрифт (IBM Plex Sans, OFL): в стандартных шрифтах PDF нет
/// кириллицы.
///
/// Вызывается в отдельном изоляте ([renderBatteryPassport] через compute):
/// разбор шрифта и сборка занимают секунды, экран головы не должен стоять.
library;

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../data/dilink_vehicles.dart';
import '../l10n/strings.dart';
import 'battery_passport.dart';

typedef PassportJob = ({
  BatteryPassport data,
  String locale,
  ByteData regular,
  ByteData semiBold,
});

Future<Uint8List> renderBatteryPassport(PassportJob job) {
  // Свой изолят — своя копия статического поля.
  S.locale = job.locale;
  return _Pdf(job).build();
}

const _ink = PdfColor.fromInt(0xff14202b);
const _muted = PdfColor.fromInt(0xff4b5a66);
const _accent = PdfColor.fromInt(0xff0b5f7a);
const _line = PdfColor.fromInt(0xffb9c4cc);

class _Pdf {
  _Pdf(PassportJob job)
      : p = job.data,
        _regular = pw.Font.ttf(job.regular),
        _bold = pw.Font.ttf(job.semiBold);

  final BatteryPassport p;
  final pw.Font _regular;
  final pw.Font _bold;

  static const double _width = 595.28 - 84;

  Future<Uint8List> build() {
    final doc = pw.Document(
      title: S.of('pass.title'),
      creator: 'BZ5 Companion',
      theme: pw.ThemeData.withFont(base: _regular, bold: _bold),
    );
    _page(doc, 1, _first());
    _page(doc, 2, _cells());
    _page(doc, 3, _chargesAndUse());
    return doc.save();
  }

  void _page(pw.Document doc, int n, List<pw.Widget> body) {
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(42, 38, 42, 28),
      build: (_) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          ...body,
          pw.Spacer(),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.SizedBox(width: 420, child: _small(S.of('pass.disclaimer'))),
              _small(S.of('pass.page').replaceFirst('{n}', '$n')),
            ],
          ),
        ],
      ),
    ));
  }

  // ── текст ──

  static String _num(double v, [int digits = 0]) {
    var s = v.abs().toStringAsFixed(digits);
    final dot = s.indexOf('.');
    var whole = dot < 0 ? s : s.substring(0, dot);
    final rest = dot < 0 ? '' : s.substring(dot + 1);
    // Четыре цифры — слитно: пакет pdf переносит строку и по
    // неразрывному пробелу.
    for (var i = whole.length - 3; i > 0 && whole.length > 4; i -= 3) {
      whole = '${whole.substring(0, i)}\u00a0${whole.substring(i)}';
    }
    final point = S.locale == 'ru' ? ',' : '.';
    s = rest.isEmpty ? whole : '$whole$point$rest';
    return v < 0 && double.parse(v.toStringAsFixed(digits)) != 0
        ? '\u2212$s'
        : s;
  }

  static String _date(DateTime t) => '${t.day.toString().padLeft(2, '0')}.'
      '${t.month.toString().padLeft(2, '0')}.${t.year}';

  static String _month(PassportMonth m) =>
      S.of('pass.months').split(',')[m.month - 1];

  static String _f(String key, Map<String, String> v) {
    var s = S.of(key);
    v.forEach((k, x) => s = s.replaceFirst('{$k}', x));
    return s;
  }

  static String _tempGroup(int g) => switch (g) {
        0 => S.of('pass.temp0'),
        1 => S.of('pass.temp1'),
        2 => S.of('pass.temp2'),
        _ => S.of('pass.temp3'),
      };

  String get _car => p.model == null
      ? S.of('pass.car_unknown')
      : '$kSupportedMake ${p.model}';

  pw.Widget _text(String s,
          {double size = 11.5,
          PdfColor color = _ink,
          bool bold = false,
          pw.TextAlign? align}) =>
      pw.Text(s,
          textAlign: align,
          style: pw.TextStyle(
              fontSize: size,
              color: color,
              lineSpacing: 1.5,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal));

  pw.Widget _small(String s) => _text(s, size: 9.5, color: _muted);

  pw.Widget _h2(String s) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 17, bottom: 7),
      child: _text(s, size: 16, bold: true));

  pw.Widget _head(String s) => pw.Container(
        padding: const pw.EdgeInsets.only(bottom: 8),
        decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(color: _ink))),
        child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              _text(s, size: 22, bold: true),
              _small('$_car, ${_date(p.createdAt)}'),
            ]),
      );

  pw.Widget _noData() => _text(S.of('pass.no_data'), color: _muted);

  /// Большое число с подписью и пояснением.
  pw.Widget _fact(String value, String label, String note) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            _text(value, size: 20, bold: true),
            pw.SizedBox(height: 2),
            _text(label, bold: true),
            _small(note),
          ]);

  pw.Widget _grid(List<pw.Widget> cells, int columns) => pw.Column(children: [
        for (var i = 0; i < cells.length; i += columns)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 12),
            child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  for (var j = i; j < i + columns; j++)
                    pw.Expanded(
                        child: pw.Padding(
                            padding: const pw.EdgeInsets.only(right: 14),
                            child: j < cells.length
                                ? cells[j]
                                : pw.SizedBox())),
                ]),
          ),
      ]);

  pw.Widget _table(List<List<String>> rows, List<double> widths) =>
      pw.Table(
        columnWidths: {
          for (var i = 0; i < widths.length; i++)
            i: pw.FlexColumnWidth(widths[i])
        },
        children: [
          for (var r = 0; r < rows.length; r++)
            pw.TableRow(
              decoration: pw.BoxDecoration(
                  border: r == rows.length - 1
                      ? null
                      : pw.Border(
                          bottom: pw.BorderSide(
                              color: r == 0 ? _ink : _line, width: 0.7))),
              children: [
                for (final c in rows[r])
                  pw.Padding(
                      padding: const pw.EdgeInsets.fromLTRB(0, 4, 6, 4),
                      child: r == 0
                          ? _text(c, size: 10, color: _muted)
                          : _text(c)),
              ],
            ),
        ],
      );

  /// Столбики с числом сверху и подписью снизу; null — «нет».
  pw.Widget _bars(List<double?> v, List<String> labels, double height) {
    final max = v.fold(0.0, (m, x) => x != null && x > m ? x : m);
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < v.length; i++)
          pw.Expanded(
            child: pw.Column(children: [
              if (v[i] == null)
                _small(S.of('pass.none'))
              else ...[
                _text(_num(v[i]!), size: 11, bold: true),
                pw.Container(
                  height: max <= 0 ? 0 : height * v[i]! / max,
                  margin: const pw.EdgeInsets.symmetric(horizontal: 5),
                  color: _accent,
                ),
              ],
              pw.Container(height: 0.8, color: _ink),
              pw.SizedBox(height: 3),
              _small(labels[i]),
            ]),
          ),
      ],
    );
  }

  // ── страница 1 ──

  List<pw.Widget> _first() {
    final spec = p.spec, soh = p.sohPct, m = p.sohMeasured;
    final rest = p.rest, ch = p.charges, cycles = p.cycles;
    final facts = <pw.Widget>[
      if (rest != null)
        _fact('${_num(rest.spreadMv)} mV', S.of('pass.spread'),
            _f('pass.spread_note', {'n': '${rest.days}'})),
      if (p.insulationMohm != null)
        _fact(
            '${_num(p.insulationMohm!, 1)} M\u03a9',
            S.of('pass.insulation'),
            _f('pass.insulation_note', {
              'n': '${p.insulationDays}',
              'min': p.insulationMinMohm == null
                  ? '?'
                  : _num(p.insulationMinMohm!, 1),
            })),
      if (cycles != null)
        _fact(
            _num(cycles),
            S.of('pass.cycles'),
            _f('pass.cycles_note', {
              'kwh': _num(ch!.kwh),
              'cap': _num(spec!.kwh, 2),
              'from': p.fromAt == null ? '?' : _date(p.fromAt!),
            })),
      if (ch != null)
        _fact(
            '${ch.dc.count}',
            S.of('pass.dc'),
            _f('pass.dc_note',
                {'ac': '${ch.ac.count}', 'un': '${ch.unknown.count}'})),
      if (p.dcPeakKw != null)
        _fact(
            '${_num(p.dcPeakKw!)} kW',
            S.of('pass.peak'),
            p.dcPeakSoc == null
                ? _date(p.dcPeakAt!)
                : _f('pass.peak_note', {
                    'date': _date(p.dcPeakAt!),
                    'soc': _num(p.dcPeakSoc!)
                  })),
      if (p.tempMinC != null && p.tempMaxC != null)
        _fact('${_num(p.tempMinC!)}\u2026${_num(p.tempMaxC!)} °C',
            S.of('pass.temp'), S.of('pass.temp_note')),
    ];
    pw.Widget top(String label, String? value) => pw.Expanded(
            child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
              _small(label),
              _text(value ?? S.of('pass.none'), size: 13.5, bold: true),
            ]));
    return [
      pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  _text(S.of('pass.title'), size: 32, bold: true),
                  _text(_car, size: 15, color: _muted),
                  if (p.vin != null) _text('VIN ${p.vin}', color: _muted),
                ]),
            pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  _small(_f('pass.made', {'date': _date(p.createdAt)})),
                  _small(S.of('pass.by_app')),
                ]),
          ]),
      pw.SizedBox(height: 14),
      pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 9),
        decoration: const pw.BoxDecoration(
            border: pw.Border(
                top: pw.BorderSide(color: _ink),
                bottom: pw.BorderSide(color: _line))),
        child: pw.Row(children: [
          top(S.of('pass.odometer'),
              p.odometerKm == null ? null : '${_num(p.odometerKm!)} km'),
          if (spec != null) ...[
            top(S.of('pass.capacity'), '${_num(spec.kwh, 2)} kWh'),
            top(S.of('pass.capacity_ah'), '${spec.ah} Ah'),
            top(S.of('pass.cells'), '${spec.cells}, LFP'),
          ],
        ]),
      ),
      _h2(S.of('pass.soh_title')),
      if (soh == null && m == null)
        _noData()
      else ...[
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          if (soh != null)
            pw.Expanded(
                child: _soh('${_num(soh)} %', _accent, S.of('pass.soh_car'),
                    S.of('pass.soh_car_note'))),
          if (m != null)
            pw.Expanded(
                child: _soh(
                    '${_num(m.median, 1)} %',
                    _ink,
                    spec == null
                        ? S.of('pass.soh_ah_plain')
                        : _f('pass.soh_ah',
                            {'ah': _num(m.median / 100 * spec.ah, 1)}),
                    m.count == 1
                        ? _f('pass.soh_one', {
                            'date': _date(m.lastAt),
                            'pct': _num(m.lastCoveredPct, 1)
                          })
                        : _f('pass.soh_many', {
                            'n': '${m.count}',
                            'a': _num(m.min, 1),
                            'b': _num(m.max, 1),
                            'date': _date(m.lastAt)
                          }))),
        ]),
        if (soh != null && m != null)
          pw.Padding(
              padding: const pw.EdgeInsets.only(top: 6),
              child: _small(S.of('pass.soh_why'))),
      ],
      if (soh != null) ...[
        _h2(S.of('pass.soh_by_km')),
        _sohChart(),
        pw.SizedBox(height: 4),
        _small(_f('pass.soh_since', {
          'soh': _num(soh),
          'date': _date(p.sohSteps.last.ts),
          'km': _num(p.sohSteps.last.km)
        })),
      ],
      pw.SizedBox(height: 14),
      pw.Container(height: 0.7, color: _line),
      if (facts.isEmpty) ...[pw.SizedBox(height: 10), _noData()] else
        _grid(facts, 3),
    ];
  }

  pw.Widget _soh(String v, PdfColor c, String label, String note) =>
      pw.Padding(
          padding: const pw.EdgeInsets.only(right: 16),
          child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                _text(v, size: 46, bold: true, color: c),
                _text(label),
                _small(note),
              ]));

  /// Ступени SOH машины по пробегу. Шаг линий — наименьший, при котором их
  /// не больше семи; низ шкалы кратен ему, лежит ниже данных и подписан.
  pw.Widget _sohChart() {
    const left = 34.0, h = 96.0, w = _width - left;
    final steps = p.sohSteps;
    final lowest = steps.fold(100.0, (m, s) => s.soh < m ? s.soh : m);
    final (step, bottom) = [
      for (final s in const [2, 5, 10])
        (s, ((lowest - 1) / s).floor() * s.toDouble())
    ].firstWhere((x) => (100 - x.$2) / x.$1 <= 6);
    final from = steps.first.km;
    final to = p.odometerKm! > from ? p.odometerKm! : from + 1;
    double x(double km) => left + (km - from) / (to - from) * w;
    double y(double soh) => (soh - bottom) / (100 - bottom) * h;
    final grid = [
      for (var s = 100.0; s >= bottom; s -= step) s,
    ];
    return pw.SizedBox(
      height: h + 26,
      child: pw.Stack(children: [
        pw.Positioned.fill(
          child: pw.CustomPaint(painter: (c, size) {
            // Начало координат PDF — внизу; под осью 20 пунктов подписей.
            const base = 20.0;
            for (final g in grid) {
              c
                ..setStrokeColor(g == grid.last ? _ink : _line)
                ..setLineWidth(0.6)
                ..drawLine(left, base + y(g), left + w, base + y(g))
                ..strokePath();
            }
            c
              ..setStrokeColor(_accent)
              ..setLineWidth(2.2)
              ..moveTo(x(steps.first.km), base + y(steps.first.soh));
            for (var i = 1; i < steps.length; i++) {
              c
                ..lineTo(x(steps[i].km), base + y(steps[i - 1].soh))
                ..lineTo(x(steps[i].km), base + y(steps[i].soh));
            }
            c
              ..lineTo(x(to), base + y(steps.last.soh))
              ..strokePath();
          }),
        ),
        for (final g in grid)
          pw.Positioned(
              left: 0, bottom: 20 + y(g) - 5, child: _small('${_num(g)} %')),
        pw.Positioned(
            left: left, bottom: 0, child: _small('${_num(from)} km')),
        pw.Positioned(right: 0, bottom: 0, child: _small('${_num(to)} km')),
      ]),
    );
  }

  // ── страница 2 ──

  List<pw.Widget> _cells() {
    final r = p.rest;
    return [
      _head(S.of('pass.cells_title')),
      _h2(S.of('pass.by_soc')),
      if (r == null) _noData() else ...[
        _bars(r.bySoc,
            [for (var i = 0; i < 10; i++) '${i * 10}–${i * 10 + 10}'], 74),
        pw.SizedBox(height: 4),
        _small(_f('pass.by_soc_note',
            {'a': _date(r.from), 'b': _date(r.to), 'n': '${r.days}'})),
      ],
      _h2(S.of('pass.extreme')),
      if (r == null || r.lowest.isEmpty || r.highest.isEmpty)
        _noData()
      else ...[
        _cellTable(S.of('pass.lowest'), r.lowest),
        pw.SizedBox(height: 6),
        _cellTable(S.of('pass.highest'), r.highest),
        pw.SizedBox(height: 6),
        _text(p.weakCell == null
            ? _f('pass.no_weak', {'n': '${r.lowestCount}'})
            : _f('pass.weak', {
                'cell': '${p.weakCell}',
                'pct': _num(r.lowest.first.$2 * 100)
              })),
      ],
      _h2(S.of('pass.by_month')),
      if (p.spreadByMonth.isEmpty) _noData() else ...[
        _table([
          [S.of('pass.battery'), for (final m in p.months) _month(m)],
          for (final row in p.spreadByMonth)
            [
              _tempGroup(row.group),
              for (final v in row.byMonth)
                v == null ? S.of('pass.none') : _num(v)
            ],
        ], [
          2.6,
          for (final _ in p.months) 1
        ]),
        pw.SizedBox(height: 6),
        _text(_trend()),
        pw.SizedBox(height: 2),
        _small(S.of('pass.by_month_note')),
      ],
      _h2(S.of('pass.volts')),
      if (r == null) _noData() else
        _table([
          ['', S.of('pass.value'), S.of('pass.when')],
          [S.of('pass.min_v'), '${_num(r.minV, 2)} V', _date(r.minAt)],
          [S.of('pass.max_v'), '${_num(r.maxV, 2)} V', _date(r.maxAt)],
        ], const [
          3,
          2,
          5
        ]),
      if (r != null) ...[
        pw.SizedBox(height: 4),
        _small(S.of('pass.volts_note')),
      ],
    ];
  }

  pw.Widget _cellTable(String title, List<(int, double)> cells) => _table([
        [title, for (final (n, _) in cells) '№ $n'],
        [
          S.of('pass.share'),
          for (final (_, s) in cells) '${_num(s * 100)} %'
        ],
      ], [
        2,
        for (final _ in cells) 1
      ]);

  String _trend() {
    final t = p.spreadTrend;
    if (t == null) return S.of('pass.trend_cold');
    return _f(t.grew ? 'pass.trend_grew' : 'pass.trend_same', {
      'temp': _tempGroup(t.group),
      'a': _num(t.before),
      'ma': _month(t.from),
      'b': _num(t.after),
      'mb': _month(t.to),
    });
  }

  // ── страница 3 ──

  List<pw.Widget> _chargesAndUse() {
    final c = p.charges, r = p.rest, m = p.sohMeasured;
    final labels = [for (final x in p.months) _month(x)];
    String kwh(ChargeKindSum k) => '${_num(k.kwh)} kWh';
    final sources = <String>[
      if (p.fromAt != null)
        _f('pass.src_period',
            {'date': _date(p.fromAt!), 'km': _num(p.fromKm!)}),
      if (c != null)
        _f('pass.src_energy',
            {'n': '${c.exact}', 'm': '${c.count - c.exact}'}),
      if (m != null) S.of('pass.src_soh'),
      if (r != null) S.of('pass.src_cells'),
    ];
    return [
      _head(S.of('pass.charging_title')),
      _h2(S.of('pass.kwh_by_month')),
      if (c == null) _noData() else ...[
        _bars([for (final x in p.months) c.byMonth[x]], labels, 84),
        pw.SizedBox(height: 12),
        _table([
          [S.of('pass.kind'), S.of('pass.count'), S.of('pass.energy')],
          [S.of('pass.kind_ac'), '${c.ac.count}', kwh(c.ac)],
          [S.of('pass.kind_dc'), '${c.dc.count}', kwh(c.dc)],
          [S.of('pass.kind_unknown'), '${c.unknown.count}', kwh(c.unknown)],
        ], const [
          3,
          1,
          2
        ]),
        if (c.hidden > 0 || c.kindByOwner > 0) ...[
          pw.SizedBox(height: 6),
          _text(_f('pass.owner_edits',
              {'n': '${c.hidden}', 'm': '${c.kindByOwner}'})),
        ],
        _grid([
          _habit('${_num(c.startMedianPct)} %', S.of('pass.start')),
          _habit(_f('pass.of', {'a': '${c.to95}', 'b': '${c.count}'}),
              S.of('pass.to95')),
          _habit('${c.below20}', S.of('pass.below20')),
          _habit('${c.below10}', S.of('pass.below10')),
        ], 4),
      ],
      _h2(S.of('pass.use')),
      if (p.useByMonth.isEmpty && p.kmByMonth.isEmpty) _noData() else
        _table([
          ['', ...labels],
          [
            S.of('pass.use_row'),
            for (final x in p.months)
              p.useByMonth[x] == null
                  ? S.of('pass.none')
                  : _num(p.useByMonth[x]!, 1)
          ],
          [
            S.of('pass.km_row'),
            for (final x in p.months)
              p.kmByMonth[x] == null
                  ? S.of('pass.none')
                  // Без пробела в тысячах: узкая колонка.
                  : p.kmByMonth[x]!.toStringAsFixed(0)
          ],
        ], [
          2.6,
          for (final _ in labels) 1
        ]),
      _h2(S.of('pass.sources')),
      for (final s in sources)
        pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 4),
            child: _text(s, size: 10.5)),
      _text(S.of('pass.src_app'), size: 10.5),
    ];
  }

  pw.Widget _habit(String v, String label) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [_text(v, size: 18, bold: true), _small(label)]);
}
