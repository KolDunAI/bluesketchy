"""Собирает lib/widgets/bs_icons.g.dart из рисунков icons.py.
Запуск: python3 tool/icons/gen_dart.py (из app/)."""
import math, os, re, sys
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
sys.dont_write_bytecode = True
from icons import ICONS

NUM = re.compile(r'[-+]?(?:\d+\.?\d*|\.\d+)')
CNT = dict(M=2, L=2, H=1, V=1, C=6, S=4, Q=4, A=7, Z=0)

def f(v):
    s = ('%.2f' % v).rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s

def tokens(d):
    i = 0; cmd = None
    while i < len(d):
        ch = d[i]
        if ch in ' ,\n': i += 1; continue
        if ch.isalpha():
            cmd = ch; i += 1
            if cmd in 'zZ': yield 'Z', False, []; continue
        a = []
        up = cmd.upper()
        while len(a) < CNT[up]:
            while d[i] in ' ,\n': i += 1
            if up == 'A' and len(a) in (3, 4): a.append(float(d[i])); i += 1; continue
            m = NUM.match(d, i); a.append(float(m[0])); i = m.end()
        yield up, cmd.islower(), a
        if cmd == 'M': cmd = 'L'
        if cmd == 'm': cmd = 'l'

def absolute(d):
    """Только M L C Q A Z с абсолютными координатами."""
    out = []; x = y = sx = sy = 0; ctl = None
    for c, rel, a in tokens(d):
        ox, oy = (x, y) if rel else (0, 0)
        if c == 'Z': out.append('Z'); x, y = sx, sy; continue
        if c == 'H': x = ox + a[0]; out.append(f'L {f(x)} {f(y)}'); continue
        if c == 'V': y = oy + a[0]; out.append(f'L {f(x)} {f(y)}'); continue
        if c == 'A':
            x, y = ox + a[5], oy + a[6]
            out.append(f'A {f(a[0])} {f(a[1])} {int(a[3])} {int(a[4])} {f(x)} {f(y)}'); continue
        p = [v + (oy if k % 2 else ox) for k, v in enumerate(a)]
        if c == 'S':
            p = [2 * x - ctl[0], 2 * y - ctl[1], *p] if ctl else [x, y, *p]; c = 'C'
        x, y = p[-2:]
        if c == 'M': sx, sy = x, y
        ctl = p[2:4] if c == 'C' else None
        out.append(c + ' ' + ' '.join(map(f, p)))
    return ' '.join(out)

def cut(d):
    """Вырез: линия превращается в полосу шириной 4.6."""
    d = absolute(d)
    if 'Z' in d: return d
    p = [float(v) for v in NUM.findall(d)]
    assert len(p) == 4, d
    x0, y0, x1, y1 = p; n = math.hypot(x1 - x0, y1 - y0)
    ux, uy = (x1 - x0) / n * 2.3, (y1 - y0) / n * 2.3
    q = [x0-uy-ux, y0+ux-uy, x1-uy+ux, y1+ux+uy, x1+uy+ux, y1-ux+uy, x0+uy-ux, y0-ux-uy]
    return 'M ' + ' L '.join(f'{f(q[k])} {f(q[k+1])}' for k in range(0, 8, 2)) + ' Z'

KIND = {'M': 'm', 'Q': 'q', 'H': 'h', 'T': 't', 'T2': 'u', 'S': 's', 'K': 'k'}

def name(i):
    p = re.split(r'[._]', i)
    return p[0] + ''.join(w[0].upper() + w[1:] for w in p[1:])

out = ['// Собрано tool/icons/gen_dart.py из tool/icons/icons.py. Руками не править.',
       "part of 'bs_icons.dart';", '', '/// Нарисованные значки BlueSketch.', 'abstract final class BsIcons {']
seen = set()
for i, cat, label, layers in ICONS:
    nm = name(i); assert nm not in seen, nm; seen.add(nm)
    body = ';'.join(KIND[t] + (cut(d) if t == 'K' else absolute(d)) for t, d in layers)
    out += [f'  /// {label}.', f"  static const {nm} = BsIcon('{i}', '{body}');"]
out += ['', '  static const all = <BsIcon>[', *[f'    {name(i[0])},' for i in ICONS], '  ];', '}', '']
open(os.path.join(here, '../../lib/widgets/bs_icons.g.dart'), 'w').write('\n'.join(out))
print(len(ICONS))
