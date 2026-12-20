#!/usr/bin/env python3
"""v0.2.50+249 — контраст светлой темы по токенам AppColors.

Читает значения `static const dark = …(` и `static const light = …(`
групп AppColors (lib/theme/app_colors.dart, lib/theme/atlas_tokens.dart)
и поверхности Material из tools/data/theme_surfaces.json (их же сверяет
test/theme_surfaces_test.dart с buildDarkTheme()/buildLightTheme()).
Каждая пара считается по WCAG 2.1: цвет с альфой сначала накладывается
на свою подложку, подложка с альфой — на фон экрана.

Пары — по роли токена, не по месту в коде:
  T  текст и значки fg на поверхностях, где стоит текст (экран,
     карточки Material, карточки bg.grey900/grey800/…)      — 4,5;
  F  текст на своей заливке: подсказка графика, бледные карточки,
     шкала модулей, тонированная плашка того же оттенка (15 %) — 4,5;
  I  цветные заливки-индикаторы bg на экране                 — 3,0;
  L  заметные рамки line на экране и карточке                — 3,0;
  C  серии графиков chart на экране и карточках              — 3,0;
  A  текст атласа на фоне и карточках атласа                 — 4,5
     (t35 — второстепенный, 3,0), значки и прогресс           — 3,0.
Вне пар — с причиной в EXEMPT: разделители и тихие рамки, сетка,
наложения «светлее/темнее фона», призрак t22, экспортная шкала (картинка
экспорта всегда тёмная).

Гейт — светлая тема: любая пара ниже порога → код возврата 1. Тёмная
тема только в отчёт: её значения заморожены (DU6), список пар ниже
порога печатается для сведения и ничего не роняет.

Запуск:  python3 tools/contrast_check.py [<корень>]
"""
import json
import re
import sys
from pathlib import Path

_GROUPS = (('fg', 'FgColors', 'lib/theme/app_colors.dart'),
           ('bg', 'BgColors', 'lib/theme/app_colors.dart'),
           ('line', 'LineColors', 'lib/theme/app_colors.dart'),
           ('chart', 'ChartColors', 'lib/theme/app_colors.dart'),
           ('atlas', 'AtlasColors', 'lib/theme/atlas_tokens.dart'))

TEXT = 4.5
UI = 3.0

# Токены вне пар — с причиной. Гейт CC (regress) требует, чтобы каждый
# токен был либо в паре, либо здесь: новый токен без решения — FAIL.
EXEMPT = {
    'fg.black87': 'подложка подсказки графика — проверяется парой F с fg.white',
    'bg.white': 'наложение «светлее фона» с альфой на месте вызова; в светлой — темнее фона',
    'bg.white24': 'дорожка индикатора прогресса — наложение',
    'bg.amber50': 'бледная карточка — подложка пары F',
    'bg.green50': 'бледная карточка — подложка пары F',
    'bg.orange900': 'тонированная карточка с альфой на месте вызова — подложка',
    'bg.amber900': 'тонированная карточка с альфой на месте вызова — подложка',
    'bg.brakeBar': 'полоса торможения — одинакова в обеих темах',
    'bg.brakeGlow': 'свечение полосы торможения — тень',
    'line.white': 'разделитель с альфой на месте вызова',
    'line.white24': 'разделитель',
    'line.white12': 'разделитель',
    'line.grey800': 'тихая рамка карточки (outlineVariant)',
    'chart.white': 'наложение и сетка с альфой на месте вызова',
    'chart.grey600': 'столбец «вне выборки» — фон, не серия',
    'chart.grey800': 'сетка и пустой столбец',
    'atlas.t22': 'призрак фронтира — намеренно на грани видимости',
    'atlas.line': 'разделитель',
    'atlas.rowDivider': 'разделитель строк',
    'atlas.progressTrack': 'дорожка прогресса',
    'atlas.progressGhost': 'тень будущего прогресса',
    'atlas.ghostFrontier': 'призрак фронтира',
    'atlas.ghostTrack': 'дорожка карточки-призрака',
    'atlas.chartBarIdle': 'полоса без времени — намеренно тихая',
    'atlas.chartBarEarned': 'заливка полосы под текстом значения',
    'atlas.detailFill': 'заливка ячейки детализации под текстом',
    'atlas.histBar': 'столбцы гистограммы — второстепенные',
    'atlas.outline18': 'контур кнопки',
    'atlas.newCellOutline': 'контур новой ячейки поверх заливки',
    'atlas.rareTint': 'подкраска окна',
    'atlas.rareOutline': 'контур окна',
    'atlas.hotTint': 'подкраска окна',
    'atlas.revealBorder': 'контур плашки открытия',
    'atlas.revealBg': 'подложка пары A',
    'atlas.bg': 'подложка пар A',
    'atlas.card': 'подложка пар A',
    'atlas.cardMuted': 'подложка пар A',
    'atlas.cardActive': 'подложка пар A',
    'atlas.exportPanel': 'экспорт рисуется всегда в тёмной теме',
}


def _argb(s):
    return int(s, 16)


def tables(root):
    """{тема: {группа: {имя: ARGB}}} для 'dark' и 'light'."""
    out = {'dark': {}, 'light': {}}
    for g, cls, path in _GROUPS:
        src = (root / path).read_text()
        for theme in ('dark', 'light'):
            i = src.find(f'static const {theme} = {cls}(')
            if i < 0:
                out[theme][g] = {}
                continue
            j = src.index(');', i)
            out[theme][g] = {n: _argb(v) for n, v in re.findall(
                r'(\w+):\s*Color\(0x([0-9A-Fa-f]{8})\)', src[i:j])}
    return out


def surfaces(root):
    d = json.loads((root / 'tools/data/theme_surfaces.json').read_text())
    return {t: {k: _argb(v) for k, v in d[t].items()} for t in ('dark', 'light')}


def _ch(c):
    return (c >> 16) & 255, (c >> 8) & 255, c & 255, (c >> 24) & 255


def over(top, under):
    """top поверх непрозрачной under."""
    r, g, b, a = _ch(top)
    R, G, B, _ = _ch(under)
    a /= 255.0
    mix = [round(x * a + y * (1 - a)) for x, y in ((r, R), (g, G), (b, B))]
    return 0xFF000000 | (mix[0] << 16) | (mix[1] << 8) | mix[2]


def lum(c):
    def f(v):
        v /= 255.0
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b, _ = _ch(c)
    return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b)


def ratio(fg, bg):
    """Контраст fg (с альфой) поверх непрозрачной bg."""
    a, b = lum(over(fg, bg)), lum(bg)
    if a < b:
        a, b = b, a
    return (a + 0.05) / (b + 0.05)


def pairs(t, s):
    """[(код, верх, подложка-имя, подложка ARGB, порог)] для одной темы."""
    fg, bg, line, chart, at = t['fg'], t['bg'], t['line'], t['chart'], t['atlas']
    scr = s['surface']
    screen = [(k, s[k]) for k in ('surface', 'surfaceContainerLowest',
                                  'surfaceContainerLow', 'surfaceContainer',
                                  'surfaceContainerHigh')]
    cards = [(f'bg.{k}', over(bg[k], scr)) for k in
             ('grey900', 'grey800', 'blueGrey900', 'black', 'indigo900', 'green900')
             if k in bg]
    text_s = screen + cards
    out = []
    on_fill = {'black87', 'black54', 'onBrightFill'}
    for n, v in fg.items():
        if n in on_fill:
            continue
        for sn, sv in text_s:
            out.append(('T', f'fg.{n}', sn, sv, TEXT))
    # F: текст на своей заливке.
    for sn, sv in screen:
        out.append(('F', 'fg.white', 'fg.black87', over(fg['black87'], sv), TEXT))
    for k in ('green50', 'amber50'):
        out.append(('F', 'fg.black54', f'bg.{k}', over(bg[k], scr), TEXT))
    for k in ('moduleTempCool', 'moduleTempEven', 'moduleTempHot'):
        out.append(('F', 'fg.onBrightFill', f'chart.{k}', over(chart[k], scr), TEXT))
    for n in sorted(set(fg) & set(bg)):
        if n in ('white',):
            continue
        tint = (0x26 << 24) | (bg[n] & 0xFFFFFF)  # 15 %
        out.append(('F', f'fg.{n}', f'bg.{n}@15%', over(tint, scr), TEXT))
    # I: цветные заливки-индикаторы.
    for n in ('red', 'redAccent', 'orange', 'orangeAccent', 'amber',
              'amberAccent', 'green', 'greenAccent', 'lightBlueAccent',
              'blue', 'grey'):
        out.append(('I', f'bg.{n}', 'surface', scr, UI))
    # L: заметные рамки.
    for n in ('grey700', 'amberAccent', 'greenAccent'):
        for sn in ('surface', 'surfaceContainerLow'):
            out.append(('L', f'line.{n}', sn, s[sn], UI))
    # C: серии графиков.
    for n in ('redAccent', 'orangeAccent', 'amberAccent', 'greenAccent',
              'lightBlueAccent', 'splitClimate', 'splitMotion', 'splitOther'):
        for sn, sv in screen[:3] + [('bg.grey900', over(bg['grey900'], scr))]:
            out.append(('C', f'chart.{n}', sn, sv, UI))
    # A: атлас.
    abg = [(f'atlas.{k}', over(at[k], scr)) for k in ('bg', 'card', 'cardMuted', 'cardActive')]
    for n in ('t100', 't85', 't80', 't75', 't70', 't60', 't55', 't50', 't45',
              't40', 'info', 'success', 'gearP', 'rec', 'rareWindow', 'hotWindow'):
        for sn, sv in abg:
            out.append(('A', f'atlas.{n}', sn, sv, TEXT))
    for n in ('success', 'info'):
        out.append(('A', f'atlas.{n}', 'atlas.revealBg', over(at['revealBg'], scr), TEXT))
    for sn, sv in abg:
        out.append(('A', 'atlas.t35', sn, sv, UI))
    out.append(('A', 'atlas.onProgress', 'atlas.progress', over(at['progress'], scr), TEXT))
    for n in ('markOne', 'markFive', 'markFifteen', 'progress'):
        for sn, sv in abg:
            out.append(('A', f'atlas.{n}', sn, sv, UI))
    return out


def _value(t, name):
    g, n = name.split('.', 1)
    return t[g][n]


def covered(t):
    """Имена токенов, у которых есть пара или причина в EXEMPT."""
    names = set(EXEMPT)
    for code, top, sub, _, _ in pairs(t, {k: 0xFF000000 for k in (
            'surface', 'surfaceContainerLowest', 'surfaceContainerLow',
            'surfaceContainer', 'surfaceContainerHigh')}):
        names.add(top)
        names.add(sub.split('@')[0])
    return names


def check(root):
    """(светлые_ниже_порога, тёмные_ниже_порога, число_пар, без_решения)."""
    t, s = tables(root), surfaces(root)
    res = {}
    for theme in ('light', 'dark'):
        bad = []
        ps = pairs(t[theme], s[theme])
        for code, top, sub, sv, th in ps:
            r = ratio(_value(t[theme], top), sv)
            if r < th:
                bad.append((code, top, sub, round(r, 2), th))
        res[theme] = (bad, len(ps))
    every = {f'{g}.{n}' for g in t['light'] for n in t['light'][g]}
    every |= {f'{g}.{n}' for g in t['dark'] for n in t['dark'][g]}
    exp = {f'atlas.{n}' for n in t['dark']['atlas'] if n.startswith('exp')}
    undecided = sorted(every - covered(t['light']) - exp)
    return res['light'][0], res['dark'][0], res['light'][1], undecided


def main(argv):
    root = Path(argv[1]) if len(argv) > 1 else Path('.')
    light, dark, n, undecided = check(root)
    print(f'contrast: {n} pairs per theme')
    for code, top, sub, r, th in light:
        print(f'  LIGHT FAIL {code} {top} on {sub}: {r} < {th}')
    for name in undecided:
        print(f'  UNDECIDED {name}: no pair and no EXEMPT reason')
    print(f'dark (report only, values frozen): {len(dark)} pairs below threshold')
    for code, top, sub, r, th in dark:
        print(f'  dark {code} {top} on {sub}: {r} < {th}')
    ok = not light and not undecided
    print('CONTRAST ' + ('PASS' if ok else 'FAIL'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
