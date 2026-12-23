#!/usr/bin/env python3
"""v0.2.48+247 — сверка ARGB: тёмная тема не изменилась ни на бит.

Сравнивает два дерева исходников (родительский коммит и текущее
рабочее дерево) файл за файлом. В каждом файле lib/ (кроме lib/theme/)
строится последовательность цветовых ссылок в порядке их появления в
коде, и каждая ссылка приводится к ARGB тёмной темы:

  * литералы Colors.<имя>[.shadeN] и Color(0x…) — по таблице Material
    (Flutter 3.27, material/colors.dart) или по числу;
  * AtlasTokens.<имя> (до +247) — по статическим константам атласа;
  * <…>.colors.<группа>.<имя> и colors.<группа>.<имя> (с +247) — по
    значениям `static const dark = …(` групп AppColors в lib/theme/;
  * псевдонимы `static const Color x = <цвет>;` — по своему значению
    (объявление само ссылкой не считается).

Вместе со значением сравнивается цепочка модификаторов после основы
(.withValues(alpha: …), .withOpacity(…), .withAlpha(…)) — текст без
пробелов. Последовательности родителя и текущего кода обязаны совпасть.
Отдельно: каждое имя AtlasTokens родителя есть в AtlasColors.dark с тем
же значением.

v0.2.53+252 — ОБЪЯВЛЕННЫЕ ИЗМЕНЕНИЯ. Патч, который добавляет или
убирает строки экрана, меняет и последовательность цветов: +251 упал на
семи намеренных. Такие изменения перечисляются в tools/argb_expected.txt
строкой «<версия pubspec> <файл> <+|-> <ARGB><цепочка> [xN]»: «+» —
ссылка добавлена, «-» — убрана. Действуют строки версий ПОСЛЕ
родительской и не позже текущей, поэтому сравнение через несколько
патчей работает, а следующий патч старые строки не читает. Всё, что не
объявлено, — по-прежнему ошибка; объявленное, но не найденное — тоже
(строка с опечаткой иначе молча разрешала бы лишнее). Готовые строки
печатает ключ --suggest.

Запуск:  python3 tools/argb_diff_check.py <git-ref родителя> [<корень>]
Код возврата 0 — совпало, 1 — расхождения (список в выводе). Новые и
удалённые файлы lib/ перечисляются без сравнения.

Регрессия (regress_plus35.py, гейт DU2) прогоняет этот модуль на
встроенных примерах (self_test): верная замена проходит, подмена
оттенка, альфы или цепочки ловится.
"""
import collections
import difflib
import re
import subprocess
import sys
from pathlib import Path

# ── таблица Material (Flutter 3.27.4, material/colors.dart) ──
_MAT = {
    'white': 0xFFFFFFFF, 'white70': 0xB3FFFFFF, 'white60': 0x99FFFFFF,
    'white54': 0x8AFFFFFF, 'white38': 0x62FFFFFF, 'white30': 0x4DFFFFFF,
    'white24': 0x3DFFFFFF, 'white12': 0x1FFFFFFF, 'white10': 0x1AFFFFFF,
    'black': 0xFF000000, 'black87': 0xDD000000, 'black54': 0x8A000000,
    'black45': 0x73000000, 'black38': 0x61000000, 'black26': 0x42000000,
    'black12': 0x1F000000,
}
_SW = {
    'grey': {50: 0xFFFAFAFA, 100: 0xFFF5F5F5, 200: 0xFFEEEEEE, 300: 0xFFE0E0E0, 350: 0xFFD6D6D6, 400: 0xFFBDBDBD, 500: 0xFF9E9E9E, 600: 0xFF757575, 700: 0xFF616161, 800: 0xFF424242, 850: 0xFF303030, 900: 0xFF212121},
    'red': {50: 0xFFFFEBEE, 100: 0xFFFFCDD2, 200: 0xFFEF9A9A, 300: 0xFFE57373, 400: 0xFFEF5350, 500: 0xFFF44336, 600: 0xFFE53935, 700: 0xFFD32F2F, 800: 0xFFC62828, 900: 0xFFB71C1C},
    'green': {50: 0xFFE8F5E9, 100: 0xFFC8E6C9, 200: 0xFFA5D6A7, 300: 0xFF81C784, 400: 0xFF66BB6A, 500: 0xFF4CAF50, 600: 0xFF43A047, 700: 0xFF388E3C, 800: 0xFF2E7D32, 900: 0xFF1B5E20},
    'lightGreen': {50: 0xFFF1F8E9, 100: 0xFFDCEDC8, 200: 0xFFC5E1A5, 300: 0xFFAED581, 400: 0xFF9CCC65, 500: 0xFF8BC34A, 600: 0xFF7CB342, 700: 0xFF689F38, 800: 0xFF558B2F, 900: 0xFF33691E},
    'orange': {50: 0xFFFFF3E0, 100: 0xFFFFE0B2, 200: 0xFFFFCC80, 300: 0xFFFFB74D, 400: 0xFFFFA726, 500: 0xFFFF9800, 600: 0xFFFB8C00, 700: 0xFFF57C00, 800: 0xFFEF6C00, 900: 0xFFE65100},
    'deepOrange': {50: 0xFFFBE9E7, 100: 0xFFFFCCBC, 200: 0xFFFFAB91, 300: 0xFFFF8A65, 400: 0xFFFF7043, 500: 0xFFFF5722, 600: 0xFFF4511E, 700: 0xFFE64A19, 800: 0xFFD84315, 900: 0xFFBF360C},
    'amber': {50: 0xFFFFF8E1, 100: 0xFFFFECB3, 200: 0xFFFFE082, 300: 0xFFFFD54F, 400: 0xFFFFCA28, 500: 0xFFFFC107, 600: 0xFFFFB300, 700: 0xFFFFA000, 800: 0xFFFF8F00, 900: 0xFFFF6F00},
    'yellow': {50: 0xFFFFFDE7, 100: 0xFFFFF9C4, 200: 0xFFFFF59D, 300: 0xFFFFF176, 400: 0xFFFFEE58, 500: 0xFFFFEB3B, 600: 0xFFFDD835, 700: 0xFFFBC02D, 800: 0xFFF9A825, 900: 0xFFF57F17},
    'blue': {50: 0xFFE3F2FD, 100: 0xFFBBDEFB, 200: 0xFF90CAF9, 300: 0xFF64B5F6, 400: 0xFF42A5F5, 500: 0xFF2196F3, 600: 0xFF1E88E5, 700: 0xFF1976D2, 800: 0xFF1565C0, 900: 0xFF0D47A1},
    'lightBlue': {50: 0xFFE1F5FE, 100: 0xFFB3E5FC, 200: 0xFF81D4FA, 300: 0xFF4FC3F7, 400: 0xFF29B6F6, 500: 0xFF03A9F4, 600: 0xFF039BE5, 700: 0xFF0288D1, 800: 0xFF0277BD, 900: 0xFF01579B},
    'cyan': {50: 0xFFE0F7FA, 100: 0xFFB2EBF2, 200: 0xFF80DEEA, 300: 0xFF4DD0E1, 400: 0xFF26C6DA, 500: 0xFF00BCD4, 600: 0xFF00ACC1, 700: 0xFF0097A7, 800: 0xFF00838F, 900: 0xFF006064},
    'teal': {50: 0xFFE0F2F1, 100: 0xFFB2DFDB, 200: 0xFF80CBC4, 300: 0xFF4DB6AC, 400: 0xFF26A69A, 500: 0xFF009688, 600: 0xFF00897B, 700: 0xFF00796B, 800: 0xFF00695C, 900: 0xFF004D40},
    'purple': {50: 0xFFF3E5F5, 100: 0xFFE1BEE7, 200: 0xFFCE93D8, 300: 0xFFBA68C8, 400: 0xFFAB47BC, 500: 0xFF9C27B0, 600: 0xFF8E24AA, 700: 0xFF7B1FA2, 800: 0xFF6A1B9A, 900: 0xFF4A148C},
    'indigo': {50: 0xFFE8EAF6, 100: 0xFFC5CAE9, 200: 0xFF9FA8DA, 300: 0xFF7986CB, 400: 0xFF5C6BC0, 500: 0xFF3F51B5, 600: 0xFF3949AB, 700: 0xFF303F9F, 800: 0xFF283593, 900: 0xFF1A237E},
    'blueGrey': {50: 0xFFECEFF1, 100: 0xFFCFD8DC, 200: 0xFFB0BEC5, 300: 0xFF90A4AE, 400: 0xFF78909C, 500: 0xFF607D8B, 600: 0xFF546E7A, 700: 0xFF455A64, 800: 0xFF37474F, 900: 0xFF263238},
}
_ACC = {
    'redAccent': {100: 0xFFFF8A80, 200: 0xFFFF5252, 400: 0xFFFF1744, 700: 0xFFD50000},
    'purpleAccent': {100: 0xFFEA80FC, 200: 0xFFE040FB, 400: 0xFFD500F9, 700: 0xFFAA00FF},
    'lightBlueAccent': {100: 0xFF80D8FF, 200: 0xFF40C4FF, 400: 0xFF00B0FF, 700: 0xFF0091EA},
    'cyanAccent': {100: 0xFF84FFFF, 200: 0xFF18FFFF, 400: 0xFF00E5FF, 700: 0xFF00B8D4},
    'tealAccent': {100: 0xFFA7FFEB, 200: 0xFF64FFDA, 400: 0xFF1DE9B6, 700: 0xFF00BFA5},
    'greenAccent': {100: 0xFFB9F6CA, 200: 0xFF69F0AE, 400: 0xFF00E676, 700: 0xFF00C853},
    'lightGreenAccent': {100: 0xFFCCFF90, 200: 0xFFB2FF59, 400: 0xFF76FF03, 700: 0xFF64DD17},
    'yellowAccent': {100: 0xFFFFFF8D, 200: 0xFFFFFF00, 400: 0xFFFFEA00, 700: 0xFFFFD600},
    'amberAccent': {100: 0xFFFFE57F, 200: 0xFFFFD740, 400: 0xFFFFC400, 700: 0xFFFFAB00},
    'orangeAccent': {100: 0xFFFFD180, 200: 0xFFFFAB40, 400: 0xFFFF9100, 700: 0xFFFF6D00},
    'deepOrangeAccent': {100: 0xFFFF9E80, 200: 0xFFFF6E40, 400: 0xFFFF3D00, 700: 0xFFDD2C00},
}
_GROUP_CLASS = {'FgColors': 'fg', 'BgColors': 'bg', 'LineColors': 'line',
                'ChartColors': 'chart', 'AtlasColors': 'atlas'}


def material(name, shade=None):
    if name in _MAT and shade is None:
        return _MAT[name]
    if name in _SW:
        return _SW[name][int(shade) if shade else 500]
    if name in _ACC:
        return _ACC[name][int(shade) if shade else 200]
    raise KeyError(f'Colors.{name}' + (f'.shade{shade}' if shade else ''))


def mask(src):
    """Комментарии и тела строк заменены пробелами, смещения сохранены.
    Интерполяция ${…} остаётся кодом."""
    out = list(src)
    n = len(src)

    def blank(a, b):
        for k in range(a, b):
            if out[k] != '\n':
                out[k] = ' '

    def string(i):
        raw = src[i] in 'rR'
        if raw:
            i += 1
        q = src[i]
        triple = src[i:i + 3] == q * 3
        i += 3 if triple else 1
        b = i
        while i < n:
            if not raw and src[i] == '\\':
                i += 2
                continue
            if triple and src[i:i + 3] == q * 3:
                blank(b, i)
                return i + 3
            if not triple and src[i] == q:
                blank(b, i)
                return i + 1
            if not raw and src.startswith('${', i):
                blank(b, i)
                i = code(i + 2, True)
                b = i
                continue
            if not triple and src[i] == '\n':
                blank(b, i)
                return i
            i += 1
        blank(b, n)
        return n

    def code(i, interp=False):
        depth = 0
        while i < n:
            c = src[i]
            if src.startswith('//', i):
                j = src.find('\n', i)
                j = n if j < 0 else j
                blank(i, j)
                i = j
                continue
            if src.startswith('/*', i):
                d, j = 0, i
                while j < n:
                    if src.startswith('/*', j):
                        d += 1
                        j += 2
                        continue
                    if src.startswith('*/', j):
                        d -= 1
                        j += 2
                        if d == 0:
                            break
                        continue
                    j += 1
                blank(i, j)
                i = j
                continue
            if c in '\'"':
                i = string(i)
                continue
            if c in 'rR' and i + 1 < n and src[i + 1] in '\'"' and \
                    (i == 0 or not (src[i - 1].isalnum() or src[i - 1] == '_')):
                i = string(i)
                continue
            if c == '{':
                depth += 1
            elif c == '}':
                if interp and depth == 0:
                    return i + 1
                depth -= 1
            i += 1
        return i

    code(0)
    return ''.join(out)


def theme_tables(files):
    """{группа: {имя: ARGB}} тёмной темы дерева: группы AppColors с +247,
    статические константы AtlasTokens до +247."""
    t = {g: {} for g in _GROUP_CLASS.values()}
    for path, src in files.items():
        if not path.startswith('lib/theme/'):
            continue
        m = mask(src)
        for mo in re.finditer(r'static const dark = (\w+)\(', m):
            g = _GROUP_CLASS.get(mo.group(1))
            if g is None:
                continue
            end = m.index(');', mo.end())
            for e in re.finditer(r'(\w+):\s*Color\(0x([0-9A-Fa-f]{8})\)',
                                 m[mo.end():end]):
                t[g][e.group(1)] = int(e.group(2), 16)
        if 'class AtlasTokens' in m:
            for e in re.finditer(
                    r'static const Color (\w+) = Color\(0x([0-9A-Fa-f]{8})\);',
                    m):
                t['atlas'].setdefault(e.group(1), int(e.group(2), 16))
    return t


_CHAIN = re.compile(r'(?:\s*\.\s*(?:withValues|withOpacity|withAlpha)\s*\([^()]*\))*')
_LIT = re.compile(
    r'(?<![\w.])(?:const\s+)?(?:Colors\.([a-zA-Z]+?)([0-9]*)(?:\.shade([0-9]+))?(?![\w])'
    r'|Color\(0x([0-9A-Fa-f]{8})\))')
_TOK = re.compile(r'(?<![\w])(?:\w+\.)?colors\.(fg|bg|line|chart|atlas)\.(\w+)')
_ATL = re.compile(r'(?<![\w.])AtlasTokens\.(\w+)')
_ALIAS_DECL = re.compile(r'static const Color (\w+) = ([^;]+);')


def _lit_value(mo):
    if mo.group(4):
        return int(mo.group(4), 16)
    base, num, shade = mo.group(1), mo.group(2), mo.group(3)
    if base == 'transparent' and not num:
        return None
    name = base + num
    if name in _MAT:
        return material(name)
    if num:
        # Colors.<имя><цифры> без .shade — только white70/black54 и т.п.
        raise KeyError('Colors.' + name)
    return material(base, shade)


def aliases(files):
    """Псевдонимы: {(файл|*, имя): ARGB}. `static const Color x = <цвет>;`
    внутри класса C даёт C.x везде и x в своём файле."""
    out = {}
    for path, src in files.items():
        if not path.startswith('lib/') or path.startswith('lib/theme/'):
            continue
        m = mask(src)
        for mo in _ALIAS_DECL.finditer(m):
            lm = _LIT.fullmatch(mo.group(2).strip())
            if not lm:
                continue
            v = _lit_value(lm)
            cls = None
            for cm in re.finditer(r'class (\w+)[^{;]*\{', m[:mo.start()]):
                cls = cm.group(1)
            out[(path, mo.group(1))] = v
            if cls:
                out[('*', f'{cls}.{mo.group(1)}')] = v
    return out


def sequence(path, src, tables, alias):
    """[(строка, ARGB, цепочка)] цветовых ссылок файла."""
    m = mask(src)
    hits = []
    decl_spans = [(d.start(), d.end()) for d in _ALIAS_DECL.finditer(m)]

    def in_decl(p):
        return any(a <= p < b for a, b in decl_spans)

    for mo in _LIT.finditer(m):
        if in_decl(mo.start()):
            continue
        v = _lit_value(mo)
        if v is None:
            continue
        hits.append((mo.start(), mo.end(), v))
    for mo in _TOK.finditer(m):
        g, n = mo.group(1), mo.group(2)
        if g == 'atlas' and n == 'markColor':
            hits.append((mo.start(), mo.end(), 'markColor'))
            continue
        if n not in tables[g]:
            hits.append((mo.start(), mo.end(), f'UNKNOWN {g}.{n}'))
            continue
        hits.append((mo.start(), mo.end(), tables[g][n]))
    for mo in _ATL.finditer(m):
        n = mo.group(1)
        if n == 'markColor':
            hits.append((mo.start(), mo.end(), 'markColor'))
            continue
        hits.append((mo.start(), mo.end(),
                     tables['atlas'].get(n, f'UNKNOWN AtlasTokens.{n}')))
    for (scope, name), v in alias.items():
        if scope not in ('*', path):
            continue
        rx = (r'(?<![\w.])' + re.escape(name) + r'(?![\w])') if scope == path \
            else (r'(?<![\w.])' + re.escape(name) + r'(?![\w])')
        for mo in re.finditer(rx, m):
            if in_decl(mo.start()):
                continue
            hits.append((mo.start(), mo.end(), v))
    hits.sort()
    out = []
    for a, b, v in hits:
        ch = _CHAIN.match(m, b)
        chain = re.sub(r'\s+', '', src[b:ch.end()]) if ch else ''
        out.append((src.count('\n', 0, a) + 1, v, chain))
    return out


def _val(v):
    return v if isinstance(v, str) else f'0x{v:08X}'


def changes(sp, sc):
    """Чем sc отличается от sp: ([убранные], [добавленные]) ссылки."""
    a = [(v, c) for _, v, c in sp]
    b = [(v, c) for _, v, c in sc]
    gone, new = [], []
    ops = difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes()
    for op, i1, i2, j1, j2 in ops:
        if op != 'equal':
            gone += sp[i1:i2]
            new += sc[j1:j2]
    return gone, new


def build_no(version):
    return int(version.rsplit('+', 1)[1])


def parse_expected(text, after, upto):
    """{файл: Counter{('+'|'-', '0x…цепочка'): сколько}} строк версий из
    (after, upto]."""
    out = {}
    for line in text.splitlines():
        p = line.split()
        if not p or p[0].startswith('#'):
            continue
        ver, path, sign, colour = p[:4]
        if sign not in '+-' or not after < build_no(ver) <= upto:
            continue
        n = int(p[4][1:]) if len(p) > 4 else 1
        out.setdefault(path, collections.Counter())[(sign, colour)] += n
    return out


def compare(parent, current, expected=None):
    """parent/current: {путь: текст}. Возвращает (ошибки, заметки)."""
    left = {k: collections.Counter(v) for k, v in (expected or {}).items()}
    errors, notes = [], []
    tp, tc = theme_tables(parent), theme_tables(current)
    ap, ac = aliases(parent), aliases(current)
    paths = sorted(p for p in set(parent) | set(current)
                   if p.startswith('lib/') and p.endswith('.dart')
                   and not p.startswith('lib/theme/'))
    for p in paths:
        if p not in parent:
            notes.append(f'{p}: новый файл, не сравнивается')
            continue
        if p not in current:
            notes.append(f'{p}: файл удалён, не сравнивается')
            continue
        sp = sequence(p, parent[p], tp, ap)
        sc = sequence(p, current[p], tc, ac)
        for ln, v, _ in sc:
            if isinstance(v, str) and v.startswith('UNKNOWN'):
                errors.append(f'{p}:{ln}: {v} — токена нет в тёмной теме')
        if p in left:
            gone, new = changes(sp, sc)
            for sign, items in (('-', gone), ('+', new)):
                for ln, v, c in items:
                    key = (sign, _val(v) + c)
                    if left[p][key] > 0:
                        left[p][key] -= 1
                    else:
                        errors.append(f'{p}:{ln}: не объявлено {sign}{key[1]}')
            continue
        if [(v, c) for _, v, c in sp] != [(v, c) for _, v, c in sc]:
            k = 0
            while k < min(len(sp), len(sc)) and \
                    (sp[k][1], sp[k][2]) == (sc[k][1], sc[k][2]):
                k += 1
            def fmt(x):
                ln, v, c = x
                vv = v if isinstance(v, str) else f'0x{v:08X}'
                return f'строка {ln}: {vv}{c}'
            a = fmt(sp[k]) if k < len(sp) else 'конец'
            b = fmt(sc[k]) if k < len(sc) else 'конец'
            errors.append(f'{p}: расхождение №{k + 1} из {len(sp)}/{len(sc)} '
                          f'— родитель {a}; сейчас {b}')
    # Через несколько версий цвет, добавленный одной и убранный другой, в
    # разности не виден: такая пара строк законна.
    for p, cnt in sorted(left.items()):
        for colour in sorted({c for _, c in cnt}):
            n = cnt[('+', colour)] - cnt[('-', colour)]
            if n:
                errors.append(f'{p}: объявлено, но не найдено '
                              f'{"+" if n > 0 else "-"}{colour} x{abs(n)}')
    # имена атласа
    for n, v in tp['atlas'].items():
        if tc['atlas'].get(n) != v:
            errors.append(f'atlas.{n}: родитель 0x{v:08X}, сейчас '
                          f'{tc["atlas"].get(n)}')
    return errors, notes


def _tree_from_git(ref, root):
    names = subprocess.run(['git', '-C', str(root), 'ls-tree', '-r',
                            '--name-only', ref, 'lib'],
                           capture_output=True, text=True, check=True
                           ).stdout.split()
    out = {}
    for n in names:
        if n.endswith('.dart'):
            out[n] = subprocess.run(['git', '-C', str(root), 'show',
                                     f'{ref}:{n}'], capture_output=True,
                                    text=True, check=True).stdout
    return out


def _tree_from_disk(root):
    root = Path(root)
    return {str(p.relative_to(root)): p.read_text()
            for p in (root / 'lib').rglob('*.dart')}


def self_test():
    """Встроенные примеры: (имя, ожидание, родитель, текущий)."""
    theme_old = {'lib/theme/atlas_tokens.dart':
                 'class AtlasTokens {\n'
                 '  static const Color bg = Color(0xFF07090D);\n}\n'}
    theme_new = {'lib/theme/app_colors.dart':
                 'class FgColors {\n  static const dark = FgColors(\n'
                 '    grey: Color(0xFF9E9E9E),\n'
                 '    grey600: Color(0xFF757575),\n'
                 '    white70: Color(0xB3FFFFFF),\n  );\n}\n',
                 'lib/theme/atlas_tokens.dart':
                 'class AtlasColors {\n  static const dark = AtlasColors(\n'
                 '    bg: Color(0xFF07090D),\n  );\n}\n'}
    w_old = ('Widget build(BuildContext context) => Column(children: [\n'
             '  const Text("a", style: TextStyle(color: Colors.grey)),\n'
             '  Icon(Icons.x, color: Colors.grey.shade600),\n'
             '  Container(color: Colors.white70.withValues(alpha: 0.5)),\n'
             '  Container(color: AtlasTokens.bg),\n]);\n')
    good = ('Widget build(BuildContext context) => Column(children: [\n'
            '  Text("a", style: TextStyle(color: context.colors.fg.grey)),\n'
            '  Icon(Icons.x, color: context.colors.fg.grey600),\n'
            '  Container(color: context.colors.fg.white70\n'
            '      .withValues(alpha: 0.5)),\n'
            '  Container(color: context.colors.atlas.bg),\n]);\n')
    cases = [
        ('верная замена', True, good),
        ('подмена оттенка', False, good.replace('fg.grey600', 'fg.grey')),
        ('подмена альфы', False, good.replace('alpha: 0.5', 'alpha: 0.6')),
        ('потеря цепочки', False,
         good.replace('\n      .withValues(alpha: 0.5)', '')),
        ('пропущенный цвет', False,
         good.replace('  Icon(Icons.x, color: context.colors.fg.grey600),\n',
                      '  Icon(Icons.x),\n')),
        ('неизвестный токен', False, good.replace('fg.grey600', 'fg.grey601')),
    ]
    results = []
    for name, expect, cur in cases:
        parent = dict(theme_old)
        parent['lib/w.dart'] = w_old
        current = dict(theme_new)
        current['lib/w.dart'] = cur
        errs, _ = compare(parent, current)
        results.append((name, expect, not errs))
    # значение атласа изменено
    tn = dict(theme_new)
    tn['lib/theme/atlas_tokens.dart'] = tn['lib/theme/atlas_tokens.dart'] \
        .replace('0xFF07090D', '0xFF07090E')
    parent = dict(theme_old)
    parent['lib/w.dart'] = w_old
    tn['lib/w.dart'] = good
    errs, _ = compare(parent, tn)
    results.append(('значение атласа изменено', False, not errs))
    # объявленные изменения
    decl = ('# заметка\n1.0.0+2 lib/w.dart + 0xFF757575\n'
            '1.0.0+1 lib/w.dart - 0xFF07090D\n')
    more = good.replace('  Container(color: context.colors.atlas.bg),\n',
                        '  Icon(Icons.y, color: context.colors.fg.grey600),\n'
                        '  Container(color: context.colors.atlas.bg),\n')
    lost = more.replace('  Container(color: context.colors.atlas.bg),\n', '')
    parent['lib/w.dart'] = w_old
    for name, expect, cur, after in (
            ('объявленный новый цвет', True, more, 1),
            ('объявленного нет в коде', False, good, 1),
            ('рядом с объявленным пропал другой', False, lost, 1),
            ('строка прежней версии не действует', False, lost, 1),
            ('две версии подряд', True, lost, 0)):
        c = dict(theme_new)
        c['lib/w.dart'] = cur
        errs, _ = compare(parent, c, parse_expected(decl, after, 2))
        results.append((name, expect, not errs))
    return results


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    suggest = '--suggest' in argv
    argv = [a for a in argv if a != '--suggest']
    root = Path(argv[2]) if len(argv) > 2 else Path(__file__).resolve().parents[1]
    parent = _tree_from_git(argv[1], root)
    current = _tree_from_disk(root)

    def version(text):
        return re.search(r'^version:\s*(\S+)', text, re.M).group(1)
    now = version((root / 'pubspec.yaml').read_text())
    was = version(subprocess.run(
        ['git', '-C', str(root), 'show', f'{argv[1]}:pubspec.yaml'],
        capture_output=True, text=True, check=True).stdout)
    if suggest:
        tp, tc = theme_tables(parent), theme_tables(current)
        ap, ac = aliases(parent), aliases(current)
        for p in sorted(set(parent) & set(current)):
            if p.startswith('lib/theme/'):
                continue
            gone, new = changes(sequence(p, parent[p], tp, ap),
                                sequence(p, current[p], tc, ac))
            for sign, items in (('+', new), ('-', gone)):
                cnt = collections.Counter(_val(v) + c for _, v, c in items)
                for k, n in sorted(cnt.items()):
                    print(now, p, sign, k + (f' x{n}' if n > 1 else ''))
        return 0
    f = root / 'tools/argb_expected.txt'
    expected = parse_expected(f.read_text() if f.exists() else '',
                              build_no(was), build_no(now))
    errors, notes = compare(parent, current, expected)
    total = sum(len(sequence(p, s, theme_tables(current), aliases(current)))
                for p, s in current.items()
                if p.startswith('lib/') and not p.startswith('lib/theme/'))
    for n in notes:
        print('  [NOTE]', n)
    for e in errors:
        print('  [FAIL]', e)
    print(f'ARGB: {total} цветовых ссылок, расхождений {len(errors)}')
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
