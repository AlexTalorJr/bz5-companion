/// v0.2.54+253 — ПАСПОРТ БАТАРЕИ: РИСОВАНИЕ PDF.
///
/// Три страницы A4. Все числа и выводы готовит battery_passport.dart,
/// здесь только вид: раздел без данных становится строкой «данных пока
/// мало». Файл читают вне приложения, поэтому он всегда светлый и несёт
/// свой шрифт (IBM Plex Sans, OFL): в стандартных шрифтах PDF нет
/// кириллицы.
///
/// v0.2.55+254: числа печатаются теми же знаками, что на странице по
/// ссылке ([_num] лишь убирает нулевой хвост); в русском паспорте единицы
/// русские. Паспорт по ссылке несёт QR-код её адреса.
///
/// Вызывается в отдельном изоляте ([renderBatteryPassport] через compute):
/// разбор шрифта и сборка занимают секунды, экран головы не должен стоять.
library;

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../data/cell_spread_norm.dart';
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
      creator: 'BZ Companion',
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

  /// Число как в наборе: не больше [digits] знаков, без нулевого хвоста.
  static String _num(double v, [int digits = 1]) {
    var s = v.abs().toStringAsFixed(digits);
    if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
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
    return v < 0 && s != '0' ? '\u2212$s' : s;
  }

  /// Число с единицей: [unit] — ключ `pass.u.*`.
  static String _with(double v, String unit, [int digits = 1]) =>
      '${_num(v, digits)}\u00a0${S.of(unit)}';

  /// Английская дата словом: 01.06 часть читателей примет за 6 января.
  static String _date(DateTime t) => S.locale == 'ru'
      ? '${t.day.toString().padLeft(2, '0')}.'
          '${t.month.toString().padLeft(2, '0')}.${t.year}'
      : '${t.day} ${_month((year: t.year, month: t.month))} ${t.year}';

  static String _monthYear(PassportMonth m) => '${_month(m)} ${m.year}';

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
      : '${p.make ?? ''} ${p.model}'.trim();

  /// Норма разброса известна только для батареи, о которой есть данные.
  bool get _rated => p.spec != null;

  /// «Батарея выпущена: 01.06.2025, тип LFP»; null — ничего не известно.
  String? get _batteryLine {
    final made = p.battery?.made, type = p.battery?.type;
    final t = type == 'other' ? S.of('pass.type_other') : type;
    if (made != null) {
      final v = {'date': _date(made), 'type': t ?? ''};
      return _f(t == null ? 'pass.battery_made' : 'pass.battery_made_type', v);
    }
    return t == null ? null : _f('pass.battery_type', {'type': t});
  }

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

  /// Двенадцать месяцев и числа из пяти знаков: крупнее — переносятся.
  static double _monthSize(int months) => months > 9 ? 9.5 : 11.5;

  pw.Widget _table(List<List<String>> rows, List<double> widths,
          {double size = 11.5}) =>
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
                          : _text(c, size: size)),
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
        _fact(
            _with(rest.spreadMv, 'pass.u.mv'),
            S.of('pass.spread'),
            _f('pass.spread_note', {'n': '${rest.days}'}) +
                (_rated && rest.spreadMv <= kRestSpreadUsualMv
                    ? '. ${S.of('pass.spread_usual')}'
                    : '')),
      if (p.insulationMohm != null)
        _fact(
            _with(p.insulationMohm!, 'pass.u.mohm'),
            S.of('pass.insulation'),
            _f('pass.insulation_note', {
              'n': '${p.insulationDays}',
              'min': p.insulationMinMohm == null
                  ? '?'
                  : _num(p.insulationMinMohm!),
            })),
      if (cycles != null && spec != null)
        _fact(
            _num(cycles),
            S.of('pass.cycles'),
            _f('pass.cycles_note', {
              'kwh': _num(ch!.kwh, 2),
              'cap': _num(spec.kwh, 2),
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
            _with(p.dcPeakKw!, 'pass.u.kw'),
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
                  if (p.batteryCode != null)
                    _text(_f('pass.battery_code', {'code': p.batteryCode!}),
                        color: _muted),
                ]),
            pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    _small(_f('pass.made', {'date': _date(p.createdAt)})),
                    if (p.dataUntil != null)
                      _small(_f(
                          'pass.data_until', {'date': _date(p.dataUntil!)})),
                    _small(S.of(
                        p.link == null ? 'pass.by_app' : 'pass.by_app_link')),
                    if (p.link != null)
                      _small(_f('pass.check_online',
                          {'date': _date(p.link!.expiresAt)})),
                  ]),
              if (p.link != null) ...[
                pw.SizedBox(width: 10),
                pw.UrlLink(
                  destination: p.link!.url,
                  child: pw.BarcodeWidget(
                      barcode: pw.Barcode.qrCode(),
                      data: p.link!.url,
                      color: _ink,
                      width: 78,
                      height: 78),
                ),
              ],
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
              p.odometerKm == null ? null : _with(p.odometerKm!, 'pass.u.km')),
          if (spec != null) ...[
            top(S.of('pass.capacity'), _with(spec.kwh, 'pass.u.kwh', 2)),
            top(S.of('pass.capacity_ah'), _with(spec.ah.toDouble(), 'pass.u.ah')),
            top(S.of('pass.cells'), '${spec.cells}, LFP'),
          ],
        ]),
      ),
      if (_batteryLine case final String line) ...[
        pw.SizedBox(height: 8),
        _text(line),
      ],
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
                    '${_num(m.median)} %',
                    _ink,
                    spec == null
                        ? S.of('pass.soh_ah_plain')
                        : _f('pass.soh_ah',
                            {'ah': _num(m.median / 100 * spec.ah)}),
                    m.count == 1
                        ? _f('pass.soh_one', {
                            'date': _date(m.lastAt),
                            'pct': _num(m.lastCoveredPct)
                          })
                        : _f('pass.soh_many', {
                            'n': '${m.count}',
                            'a': _num(m.min),
                            'b': _num(m.max),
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
      for (final s in const [2, 5, 10, 20])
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
            left: left, bottom: 0, child: _small(_with(from, 'pass.u.km'))),
        pw.Positioned(right: 0, bottom: 0, child: _small(_with(to, 'pass.u.km'))),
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
        if (_rated) _small(S.of('spread.edge_note')),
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
              }) +
                (_rated && r.spreadMv <= kRestSpreadUsualMv
                    ? ' ${S.of('pass.weak_usual')}'
                    : '')),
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
        ],
            size: _monthSize(p.months.length)),
        pw.SizedBox(height: 6),
        _text(_trend()),
        pw.SizedBox(height: 2),
        _small(S.of('pass.by_month_note')),
      ],
      _h2(S.of('pass.volts')),
      if (r == null) _noData() else
        _table([
          ['', S.of('pass.value'), S.of('pass.when')],
          [S.of('pass.min_v'), '${_num(r.minV, 3)} ${S.of('pass.u.v')}', _date(r.minAt)],
          [S.of('pass.max_v'), '${_num(r.maxV, 3)} ${S.of('pass.u.v')}', _date(r.maxAt)],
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
    final key = !_rated
        ? 'pass.trend_plain'
        : t.grew
            ? 'pass.trend_grew'
            : t.after <= kRestSpreadUsualMv
                ? 'pass.trend_usual'
                : 'pass.trend_above';
    return _f(key, {
      'temp': _tempGroup(t.group),
      'a': _num(t.before),
      'ma': _monthYear(t.from),
      'b': _num(t.after),
      'mb': _monthYear(t.to),
    });
  }

  // ── страница 3 ──

  List<pw.Widget> _chargesAndUse() {
    final c = p.charges, r = p.rest, m = p.sohMeasured;
    final labels = [for (final x in p.months) _month(x)];
    String kwh(ChargeKindSum k) => _with(k.kwh, 'pass.u.kwh', 2);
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
      if (c == null)
        _noData()
      else if (c.count == 0) ...[
        _noData(),
        pw.SizedBox(height: 6),
        _ownerEdits(c),
      ] else ...[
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
          _ownerEdits(c),
        ],
        _grid([
          _habit('${_num(c.startMedianPct!)} %', S.of('pass.start')),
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
                  : _num(p.useByMonth[x]!)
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
        ],
            size: _monthSize(labels.length)),
      _h2(S.of('pass.sources')),
      for (final s in sources)
        pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 4),
            child: _text(s, size: 10.5)),
      _text(S.of(p.link == null ? 'pass.src_app' : 'pass.src_server'),
          size: 10.5),
      if (p.link != null) ...[
        pw.SizedBox(height: 4),
        _small(p.link!.url),
      ],
    ];
  }

  pw.Widget _ownerEdits(PassportCharges c) => _text(_f('pass.owner_edits',
      {'n': '${c.hidden}', 'm': '${c.kindByOwner}'}));

  /// Длинное значение («1030 из 1234») — мельче, иначе заходит на соседа.
  pw.Widget _habit(String v, String label) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            _text(v, size: v.length > 9 ? 14 : 18, bold: true),
            _small(label)
          ]);
}
