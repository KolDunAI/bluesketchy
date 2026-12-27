"""Картинки модели для ИИ: 3D-вид (тонировка + рёбра + подписи) и 2D-скетч.

Нужны numpy и Pillow. Рисование целиком программное (без OpenGL), чтобы
работать на сервере и в любой ОС.
"""
from __future__ import annotations

import io
import math
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFont

SS = 2  # суперсэмплинг

BODY_COLORS = [(122, 170, 232), (240, 168, 96), (130, 200, 140), (220, 130, 160),
               (180, 160, 230), (230, 210, 110), (110, 200, 210), (200, 150, 120)]
BG = (250, 251, 253)

VIEWS = {
    # имя: (направление на зрителя, «верх» мира)
    "iso": ((1, -1, 1), (0, 0, 1)),
    "iso_back": ((-1, 1, 1), (0, 0, 1)),
    "iso_left": ((-1, -1, 1), (0, 0, 1)),
    "iso_right_back": ((1, 1, 1), (0, 0, 1)),
    "iso_bottom": ((1, -1, -1), (0, 0, 1)),
    "front": ((0, -1, 0), (0, 0, 1)),
    "back": ((0, 1, 0), (0, 0, 1)),
    "right": ((1, 0, 0), (0, 0, 1)),
    "left": ((-1, 0, 0), (0, 0, 1)),
    "top": ((0, 0, 1), (0, 1, 0)),
    "bottom": ((0, 0, -1), (0, -1, 0)),
}


_FONT_FILES = [
    # Windows
    r"C:\Windows\Fonts\segoeui.ttf", r"C:\Windows\Fonts\arial.ttf", r"C:\Windows\Fonts\tahoma.ttf",
    # Linux / macOS
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/dejavu/DejaVuSans.ttf",
    "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
    "/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf", "/Library/Fonts/Arial Unicode.ttf",
    "/System/Library/Fonts/Supplemental/Arial.ttf",
]
_font_cache: dict = {}


def _font(px: int):
    """Шрифт с кириллицей: системный TTF, иначе встроенный в Pillow."""
    if px in _font_cache:
        return _font_cache[px]
    f = None
    for path in [os.environ.get("BLUESKETCH_FONT", "")] + _FONT_FILES:
        if path and os.path.exists(path):
            try:
                f = ImageFont.truetype(path, px)
                break
            except OSError:
                pass
    if f is None:
        try:
            f = ImageFont.load_default(size=px)
        except TypeError:  # Pillow < 10.1
            f = ImageFont.load_default()
    _font_cache[px] = f
    return f


def _png(img: Image.Image) -> bytes:
    b = io.BytesIO()
    img.save(b, "PNG")
    return b.getvalue()


def _norm(v):
    v = np.asarray(v, dtype=np.float64)
    n = np.linalg.norm(v)
    return v / n if n > 1e-12 else v


def camera(view) -> tuple[np.ndarray, np.ndarray, np.ndarray, str]:
    """view: имя из VIEWS, или {"dir":[x,y,z], "up":[...]}, или {"yaw":град, "pitch":град}."""
    if isinstance(view, dict):
        if "dir" in view:
            v, up, name = view["dir"], view.get("up", (0, 0, 1)), "custom"
        else:
            yaw, pitch = math.radians(view.get("yaw", -45)), math.radians(view.get("pitch", 35.26))
            v = (-math.sin(yaw) * math.cos(pitch), -math.cos(yaw) * math.cos(pitch), math.sin(pitch))
            up, name = (0, 0, 1), f"yaw {view.get('yaw', -45)}°, pitch {view.get('pitch', 35.26)}°"
    else:
        name = str(view or "iso")
        v, up = VIEWS.get(name, VIEWS["iso"])
    v = _norm(v)
    up = _norm(up)
    if abs(float(np.dot(v, up))) > 0.999:
        up = _norm((0, 1, 0)) if abs(v[1]) < 0.9 else _norm((0, 0, 1))
    right = _norm(np.cross(up, v))
    upv = _norm(np.cross(v, right))
    return v, right, upv, name


# ---------------------------------------------------------------- 3D
class _Raster:
    def __init__(self, w, h):
        self.w, self.h = w, h
        self.z = np.full(w * h, np.inf, dtype=np.float64)
        self.tri = np.full(w * h, -1, dtype=np.int64)
        self.shade = np.zeros(w * h, dtype=np.float32)

    def triangles(self, P, Z, I, tri_ids):
        """P: (n,2) пиксели вершин, Z: (n,) глубина (меньше — ближе), I: (n,) яркость вершин,
        tri_ids: (t,3) индексы вершин; номер треугольника = позиция в tri_ids."""
        if len(tri_ids) == 0:
            return
        w, h = self.w, self.h
        a, b, c = P[tri_ids[:, 0]], P[tri_ids[:, 1]], P[tri_ids[:, 2]]
        lo = np.floor(np.minimum(np.minimum(a, b), c)).astype(np.int64)
        hi = np.ceil(np.maximum(np.maximum(a, b), c)).astype(np.int64)
        lo = np.maximum(lo, 0)
        hi[:, 0] = np.minimum(hi[:, 0], w - 1)
        hi[:, 1] = np.minimum(hi[:, 1], h - 1)
        bw = hi[:, 0] - lo[:, 0] + 1
        bh = hi[:, 1] - lo[:, 1] + 1
        ok = (bw > 0) & (bh > 0)
        area = (b[:, 0] - a[:, 0]) * (c[:, 1] - a[:, 1]) - (b[:, 1] - a[:, 1]) * (c[:, 0] - a[:, 0])
        ok &= np.abs(area) > 1e-9
        idx_all = np.nonzero(ok)[0]
        if len(idx_all) == 0:
            return
        kx = np.ceil(np.log2(np.maximum(bw[idx_all], 1))).astype(int)
        ky = np.ceil(np.log2(np.maximum(bh[idx_all], 1))).astype(int)
        for gx in np.unique(kx):
            for gy in np.unique(ky[kx == gx]):
                sel = idx_all[(kx == gx) & (ky == gy)]
                sx, sy = 1 << int(gx), 1 << int(gy)
                per = sx * sy
                chunk = max(1, 4_000_000 // per)
                ox, oy = np.meshgrid(np.arange(sx), np.arange(sy))
                ox, oy = ox.ravel(), oy.ravel()
                for k in range(0, len(sel), chunk):
                    t = sel[k:k + chunk]
                    px = lo[t, 0][:, None] + ox[None, :]
                    py = lo[t, 1][:, None] + oy[None, :]
                    inside = (px <= hi[t, 0][:, None]) & (py <= hi[t, 1][:, None])
                    cx, cy = px + 0.5, py + 0.5
                    A, B, Cc = a[t], b[t], c[t]
                    ar = area[t][:, None]
                    w0 = ((B[:, 0:1] - cx) * (Cc[:, 1:2] - cy) - (B[:, 1:2] - cy) * (Cc[:, 0:1] - cx)) / ar
                    w1 = ((Cc[:, 0:1] - cx) * (A[:, 1:2] - cy) - (Cc[:, 1:2] - cy) * (A[:, 0:1] - cx)) / ar
                    w2 = 1.0 - w0 - w1
                    eps = -1e-6
                    inside &= (w0 >= eps) & (w1 >= eps) & (w2 >= eps)
                    if not inside.any():
                        continue
                    ti = tri_ids[t]
                    z = w0 * Z[ti[:, 0]][:, None] + w1 * Z[ti[:, 1]][:, None] + w2 * Z[ti[:, 2]][:, None]
                    sh = w0 * I[ti[:, 0]][:, None] + w1 * I[ti[:, 1]][:, None] + w2 * I[ti[:, 2]][:, None]
                    pix = (py * w + px)[inside]
                    z = z[inside]
                    sh = sh[inside]
                    tt = np.broadcast_to(t[:, None], inside.shape)[inside]
                    np.minimum.at(self.z, pix, z)
                    win = z <= self.z[pix]
                    self.tri[pix[win]] = tt[win]
                    self.shade[pix[win]] = sh[win]


def _body_color(bodies, i):
    """Цвет тела по порядку исходных тел; копии массивов (длинные id) — одним серо-голубым."""
    if int(bodies[i]["id"]) >= 10_000_000:
        return (165, 180, 205)
    k = sum(1 for b in bodies[:i] if int(b["id"]) < 10_000_000)
    return BODY_COLORS[k % len(BODY_COLORS)]


def _edge_samples(S0, S1, step=0.6):
    """Точки вдоль отрезков (пиксели) и параметр длины для пунктира."""
    d = S1 - S0
    L = np.hypot(d[:, 0], d[:, 1])
    n = np.maximum(1, np.ceil(L / step).astype(np.int64)) + 1
    seg = np.repeat(np.arange(len(S0)), n)
    start = np.cumsum(n) - n
    k = np.arange(n.sum()) - np.repeat(start, n)
    t = k / np.repeat(n - 1, n).clip(min=1)
    return seg, t, L


def render_model(scene: dict, view="iso", size=(1000, 750), hidden=True, labels="bodies",
                 sketches=True, highlight: dict | None = None, title: str = "") -> tuple[bytes, dict]:
    """labels: "none" | "bodies" | "faces" | "edges" | "all". highlight: {"faces":[ref], "edges":[ref], "bodies":[id]}."""
    W, H = int(size[0]), int(size[1])
    w, h = W * SS, H * SS
    v, right, up, vname = camera(view)
    highlight = highlight or {}
    hl_faces, hl_edges = set(highlight.get("faces", [])), set(highlight.get("edges", []))
    hl_bodies = set(int(b) for b in highlight.get("bodies", []))

    bodies = [b for b in scene["bodies"] if b["positions"]]
    sk_wires = [s for s in scene.get("sketches", []) if sketches and s["visible"] and s["positions"]]
    datums = [d for d in scene.get("datums", []) if d["visible"] and not d["origin_datum"]]

    pts = []
    for b in bodies:
        pts.append(np.asarray(b["positions"], dtype=np.float64).reshape(-1, 3))
    for s_ in sk_wires:
        pts.append(np.asarray(s_["positions"], dtype=np.float64).reshape(-1, 3))
    for d in datums:
        o = np.asarray(d["origin"])
        if d["type"] == "plane":
            for su in (-1, 1):
                for sv in (-1, 1):
                    pts.append((o + d["size"] * (su * np.asarray(d["dir1"]) + sv * np.asarray(d["dir2"])))[None])
        elif d["type"] == "axis":
            pts.append(np.stack([o - d["size"] * np.asarray(d["dir1"]), o + d["size"] * np.asarray(d["dir1"])]))
        else:
            pts.append(o[None])
    legend = {"view": vname, "bodies": [], "faces": {}, "edges": {}}
    img = Image.new("RGB", (W, H), BG)
    if not pts:
        dr = ImageDraw.Draw(img)
        dr.text((20, 20), "Пусто: в модели нет тел и видимых скетчей", fill=(90, 90, 90), font=_font(18))
        return _png(img), legend
    allp = np.concatenate(pts)
    sx, sy, sz = allp @ right, allp @ up, allp @ v
    margin = 0.08
    spanx = max(sx.max() - sx.min(), 1e-6)
    spany = max(sy.max() - sy.min(), 1e-6)
    scale = min(w * (1 - 2 * margin) / spanx, (h * (1 - 2 * margin) - 40 * SS) / spany)
    cx, cy = (sx.max() + sx.min()) / 2, (sy.max() + sy.min()) / 2
    depth_span = max(sz.max() - sz.min(), 1e-6)

    def proj(p3):
        p3 = np.asarray(p3, dtype=np.float64).reshape(-1, 3)
        X = (p3 @ right - cx) * scale + w / 2
        Y = h / 2 - (p3 @ up - cy) * scale + 10 * SS
        return np.stack([X, Y], axis=1), -(p3 @ v)

    ras = _Raster(w, h)
    light1 = _norm(v * 0.7 + up * 0.5 + right * 0.3)
    tri_body, tri_face_global = [], []
    tri_offset = 0
    face_keys = []  # (body index, face index)
    face_base = {}
    vert_base = 0
    allP, allZ, allI, allT = [], [], [], []
    for bi, b in enumerate(bodies):
        Pw = np.asarray(b["positions"], dtype=np.float64).reshape(-1, 3)
        N = np.asarray(b["normals"], dtype=np.float64).reshape(-1, 3) if b["normals"] else np.zeros_like(Pw)
        T = np.asarray(b["indices"], dtype=np.int64).reshape(-1, 3)
        P2, Z = proj(Pw)
        nd = np.abs(N @ v)
        nl = np.abs(N @ light1)
        I = (0.35 + 0.4 * nd + 0.3 * nl).clip(0, 1.15)
        allP.append(P2)
        allZ.append(Z)
        allI.append(I)
        allT.append(T + vert_base)
        vert_base += len(Pw)
        tri_body.append(np.full(len(T), bi))
        tf = np.asarray(b["tri_face"], dtype=np.int64) if b["tri_face"] else np.zeros(len(T), dtype=np.int64)
        face_base[bi] = len(face_keys)
        face_keys.extend((bi, f) for f in range(b["n_faces"]))
        tri_face_global.append(tf + face_base[bi])
        tri_offset += len(T)
    if allT:
        Pc, Zc, Ic, Tc = np.concatenate(allP), np.concatenate(allZ), np.concatenate(allI), np.concatenate(allT)
        ras.triangles(Pc, Zc, Ic, Tc)
        tri_body = np.concatenate(tri_body)
        tri_face_global = np.concatenate(tri_face_global)
    rgb = np.empty((w * h, 3), dtype=np.float32)
    rgb[:] = BG
    hit = ras.tri >= 0
    if hit.any():
        tb = tri_body[ras.tri[hit]]
        tf = tri_face_global[ras.tri[hit]]
        base = np.array([_body_color(bodies, i) for i in range(len(bodies))], dtype=np.float32)
        col = base[tb]
        if hl_faces or hl_bodies:
            fmask = np.array([bodies[bi]["face_refs"][f] in hl_faces or int(bodies[bi]["id"]) in hl_bodies
                              for bi, f in face_keys], dtype=bool)
            sel = fmask[tf]
            col[sel] = (235, 80, 70)
        rgb[hit] = np.clip(col * ras.shade[hit][:, None], 0, 255)
    rgb = rgb.reshape(h, w, 3)
    zimg = ras.z.reshape(h, w)
    zmax = zimg.copy()
    zmax[~np.isfinite(zmax)] = np.inf
    # 3x3 максимум, чтобы рёбра на изломах не пропадали
    pad = np.pad(zmax, 1, mode="edge")
    zmax = np.max(np.stack([pad[dy:dy + h, dx:dx + w] for dy in range(3) for dx in range(3)]), axis=0)
    tol = depth_span * 0.004 + 1e-6

    def plot(Px, color, thick=2, alpha=1.0):
        if len(Px) == 0:
            return
        xi = np.round(Px[:, 0]).astype(np.int64)
        yi = np.round(Px[:, 1]).astype(np.int64)
        col = np.asarray(color, dtype=np.float32)
        r0 = -(thick // 2)
        for dy in range(r0, r0 + thick):
            for dx in range(r0, r0 + thick):
                xx, yy = xi + dx, yi + dy
                ok = (xx >= 0) & (xx < w) & (yy >= 0) & (yy < h)
                if alpha >= 1:
                    rgb[yy[ok], xx[ok]] = col
                else:
                    rgb[yy[ok], xx[ok]] = rgb[yy[ok], xx[ok]] * (1 - alpha) + col * alpha

    edge_label_pos = {}
    for bi, b in enumerate(bodies):
        if not b["edge_positions"]:
            continue
        E = np.asarray(b["edge_positions"], dtype=np.float64).reshape(-1, 2, 3)
        segE = np.asarray(b["seg_edge"], dtype=np.int64) if b["seg_edge"] else np.zeros(len(E), dtype=np.int64)
        S0, Z0 = proj(E[:, 0])
        S1, Z1 = proj(E[:, 1])
        seg, t, L = _edge_samples(S0, S1)
        Px = S0[seg] + (S1[seg] - S0[seg]) * t[:, None]
        Zs = Z0[seg] + (Z1[seg] - Z0[seg]) * t
        xi = np.clip(np.round(Px[:, 0]).astype(np.int64), 0, w - 1)
        yi = np.clip(np.round(Px[:, 1]).astype(np.int64), 0, h - 1)
        vis = Zs <= zmax[yi, xi] + tol
        eid = segE[seg]
        hl = np.array([r in hl_edges for r in b["edge_refs"]], dtype=bool)[eid] if hl_edges else np.zeros(len(eid), bool)
        if hidden:
            arc = np.cumsum(np.r_[0, np.hypot(np.diff(Px[:, 0]), np.diff(Px[:, 1]))])
            dash = (arc // (6 * SS)) % 2 == 0
            plot(Px[~vis & dash & ~hl], (150, 160, 175), thick=2)
        plot(Px[vis & ~hl], (25, 38, 58), thick=3)
        plot(Px[hl], (220, 40, 30), thick=5)
        # позиции подписей рёбер: середина видимой части
        if labels in ("edges", "all"):
            for e in np.unique(eid[vis]):
                m = (eid == e) & vis
                if m.sum() < 8 * SS:
                    continue
                q = Px[m]
                mid = q[len(q) // 2]
                edge_label_pos[(bi, int(e))] = (mid, int(m.sum()))

    for s_ in sk_wires:
        S = np.asarray(s_["positions"], dtype=np.float64).reshape(-1, 2, 3)
        kinds = np.asarray(s_["kinds"]) if s_["kinds"] else np.zeros(len(S))
        S0, Z0 = proj(S[:, 0])
        S1, Z1 = proj(S[:, 1])
        seg, t, _ = _edge_samples(S0, S1)
        Px = S0[seg] + (S1[seg] - S0[seg]) * t[:, None]
        Zs = Z0[seg] + (Z1[seg] - Z0[seg]) * t
        xi = np.clip(np.round(Px[:, 0]).astype(np.int64), 0, w - 1)
        yi = np.clip(np.round(Px[:, 1]).astype(np.int64), 0, h - 1)
        vis = Zs <= zmax[yi, xi] + tol
        cons = kinds[seg] == 1
        arc = np.cumsum(np.r_[0, np.hypot(np.diff(Px[:, 0]), np.diff(Px[:, 1]))])
        dash = (arc // (5 * SS)) % 2 == 0
        plot(Px[~cons & vis], (30, 110, 230), thick=3)
        plot(Px[~cons & ~vis & dash], (150, 185, 240), thick=2)
        plot(Px[cons & dash & vis], (230, 140, 40), thick=2)
    for d in datums:
        o = np.asarray(d["origin"])
        if d["type"] == "plane":
            a1, a2 = np.asarray(d["dir1"]) * d["size"], np.asarray(d["dir2"]) * d["size"]
            corners = [o - a1 - a2, o + a1 - a2, o + a1 + a2, o - a1 + a2]
            for k in range(4):
                Q0, _ = proj(corners[k])
                Q1, _ = proj(corners[(k + 1) % 4])
                seg, t, _ = _edge_samples(Q0, Q1)
                plot(Q0[seg] + (Q1[seg] - Q0[seg]) * t[:, None], (200, 150, 60), thick=2, alpha=0.8)
        elif d["type"] == "axis":
            a1 = np.asarray(d["dir1"]) * d["size"]
            Q0, _ = proj(o - a1)
            Q1, _ = proj(o + a1)
            seg, t, _ = _edge_samples(Q0, Q1)
            plot(Q0[seg] + (Q1[seg] - Q0[seg]) * t[:, None], (200, 120, 40), thick=2)

    img = Image.fromarray(rgb.astype(np.uint8)).resize((W, H), Image.LANCZOS)
    dr = ImageDraw.Draw(img)
    f_small, f_mid = _font(12), _font(14)

    def tag(xy, text, fill=(20, 20, 20), bg=(255, 255, 255), font=f_small):
        x, y = xy
        bb = dr.textbbox((0, 0), text, font=font)
        tw, th = bb[2] - bb[0], bb[3] - bb[1]
        x0, y0 = int(x - tw / 2) - 3, int(y - th / 2) - 3
        dr.rectangle([x0, y0, x0 + tw + 6, y0 + th + 6], fill=bg, outline=fill)
        dr.text((x0 + 3 - bb[0], y0 + 3 - bb[1]), text, fill=fill, font=font)

    # подписи тел (копии массивов имеют длинные id: подписываем B1, B2 … по порядку, ссылка — в легенде)
    many = len(bodies) > 16
    for bi, b in enumerate(bodies):
        bb = b["bbox"]
        c3 = [(bb[0] + bb[3]) / 2, (bb[1] + bb[4]) / 2, (bb[2] + bb[5]) / 2]
        p2, _ = proj(c3)
        lab = f"B{b['id']}" if int(b["id"]) < 10_000_000 else f"B·{bi + 1}"
        legend["bodies"].append({"label": lab, "ref": b["ref"],
                                 "color": "#%02x%02x%02x" % _body_color(bodies, bi)})
        if labels not in ("none", "edges") and (not many or int(b["id"]) < 10_000_000):
            tag((p2[0, 0] / SS, p2[0, 1] / SS), lab, fill=(10, 40, 110), font=f_mid)
    if len(legend["bodies"]) > 40:
        n_more = len(legend["bodies"]) - 40
        legend["bodies"] = legend["bodies"][:40] + [{"label": f"… ещё {n_more} тел"}]
    # подписи граней: по видимым пикселям
    if labels in ("faces", "all") and hit.any():
        tf_img = np.full(w * h, -1, dtype=np.int64)
        tf_img[hit] = tri_face_global[ras.tri[hit]]
        ys, xs = np.divmod(np.arange(w * h)[hit], w)
        fids = tf_img[hit]
        counts = np.bincount(fids, minlength=len(face_keys))
        sumx = np.bincount(fids, weights=xs, minlength=len(face_keys))
        sumy = np.bincount(fids, weights=ys, minlength=len(face_keys))
        n = 0
        for g in np.argsort(-counts):
            if counts[g] < 250 * SS * SS or n >= 60:
                break
            bi, f = face_keys[g]
            # точка подписи: пиксель этой грани, ближайший к центру масс
            mx, my = sumx[g] / counts[g], sumy[g] / counts[g]
            m = fids == g
            k = np.argmin((xs[m] - mx) ** 2 + (ys[m] - my) ** 2)
            px, py = xs[m][k], ys[m][k]
            n += 1
            lab = f"F{n}"
            info = bodies[bi]["face_info"][f] if f < len(bodies[bi]["face_info"]) else {}
            legend["faces"][lab] = {"ref": bodies[bi]["face_refs"][f], **{k_: info[k_] for k_ in ("type", "normal", "area") if k_ in info}}
            tag((px / SS, py / SS), lab, fill=(120, 30, 20), bg=(255, 245, 230))
    if labels in ("edges", "all"):
        n = 0
        for (bi, e), (mid, cnt) in sorted(edge_label_pos.items(), key=lambda kv: -kv[1][1])[:60]:
            n += 1
            lab = f"E{n}"
            legend["edges"][lab] = bodies[bi]["edge_refs"][e]
            tag((mid[0] / SS, mid[1] / SS), lab, fill=(20, 90, 30), bg=(235, 255, 235))

    # оси X/Y/Z в углу
    o2 = np.array([50.0, H - 50.0])
    for vec, name, colr in (((1, 0, 0), "X", (215, 50, 50)), ((0, 1, 0), "Y", (40, 160, 60)), ((0, 0, 1), "Z", (50, 90, 220))):
        d2 = np.array([np.dot(vec, right), -np.dot(vec, up)]) * 32
        if np.hypot(*d2) < 3:
            dr.ellipse([o2[0] - 3, o2[1] - 3, o2[0] + 3, o2[1] + 3], fill=colr)
            dr.text((o2[0] + 5, o2[1] - 14), name, fill=colr, font=f_mid)
            continue
        dr.line([tuple(o2), tuple(o2 + d2)], fill=colr, width=3)
        dr.text(tuple(o2 + d2 * 1.25 - 5), name, fill=colr, font=f_mid)
    bbmin = allp.min(axis=0)
    bbmax = allp.max(axis=0)
    footer = f"вид: {vname}   габарит X×Y×Z: {bbmax[0]-bbmin[0]:.2f} × {bbmax[1]-bbmin[1]:.2f} × {bbmax[2]-bbmin[2]:.2f} мм"
    if title:
        dr.text((12, 8), title, fill=(30, 30, 30), font=f_mid)
    dr.text((100, H - 22), footer, fill=(70, 70, 70), font=f_small)
    legend["bbox"] = [round(float(x), 4) for x in list(bbmin) + list(bbmax)]
    return _png(img), legend


# ---------------------------------------------------------------- 2D sketch
def render_sketch(snap: dict, curves: list | None, profiles: list | None, dims: list | None,
                  size=(1000, 750), labels="curves", title: str = "", refs: dict | None = None) -> bytes:
    """labels: "none" | "curves" | "all" (вместе с точками)."""
    W, H = int(size[0]), int(size[1])
    w, h = W * SS, H * SS
    ents = {e["id"]: e for e in snap["entities"]}
    curves_by_id = {c["id"]: c for c in (curves or [])}
    xs, ys = [0.0], [0.0]

    def arc_poly(cx, cy, r, a0, a1, n=None):
        while a1 <= a0:
            a1 += 2 * math.pi
        n = n or max(8, int((a1 - a0) / (2 * math.pi) * 96))
        t = np.linspace(a0, a1, n)
        return np.stack([cx + r * np.cos(t), cy + r * np.sin(t)], axis=1)

    geo = []  # (id, kind, poly ndarray, flags)
    for e in snap["entities"]:
        if e["id"] < 0:
            continue
        g, fl = e["g"], e["flags"]
        if e["type"] == "line":
            poly = np.array([[g[0], g[1]], [g[2], g[3]]])
        elif e["type"] == "circle":
            poly = arc_poly(g[0], g[1], g[2], 0, 2 * math.pi)
        elif e["type"] == "arc":
            poly = arc_poly(g[0], g[1], g[2], g[3], g[4])
        elif e["type"] in ("ellipse", "ellipse_arc", "spline") and e["id"] in curves_by_id:
            pl = curves_by_id[e["id"]].get("poly", [])
            poly = np.asarray(pl, dtype=np.float64).reshape(-1, 2)
        elif e["type"] == "point":
            xs.append(g[0])
            ys.append(g[1])
            continue
        else:
            continue
        if len(poly):
            xs.extend(poly[:, 0])
            ys.extend(poly[:, 1])
            geo.append((e["id"], e["type"], poly, fl))
    for c in snap["constraints"]:
        if c["type"] in ("distance", "distance_x", "distance_y", "radius", "diameter", "angle"):
            xs.append(c["label"][0])
            ys.append(c["label"][1])
    ref_polys = []
    if refs:
        for r in refs.get("edges", []):
            q = np.asarray(r["pts"], dtype=np.float64).reshape(-1, 2)
            if len(q):
                ref_polys.append(q)
    xs, ys = np.asarray(xs), np.asarray(ys)
    spanx, spany = max(xs.max() - xs.min(), 1.0), max(ys.max() - ys.min(), 1.0)
    margin = 0.1
    scale = min(w * (1 - 2 * margin) / spanx, (h * (1 - 2 * margin) - 40 * SS) / spany)
    cx, cy = (xs.max() + xs.min()) / 2, (ys.max() + ys.min()) / 2

    def tp(p):
        p = np.asarray(p, dtype=np.float64).reshape(-1, 2)
        return [(float((x - cx) * scale + w / 2), float(h / 2 - (y - cy) * scale + 10 * SS)) for x, y in p]

    img = Image.new("RGB", (w, h), BG)
    dr = ImageDraw.Draw(img, "RGBA")
    # сетка с «круглым» шагом
    step = 10 ** math.floor(math.log10(spanx / 8 if spanx > 0 else 1))
    for mult in (1, 2, 5, 10):
        if spanx / (step * mult) <= 14:
            step *= mult
            break
    x0 = math.floor((cx - w / 2 / scale) / step) * step
    x = x0
    while x < cx + w / 2 / scale:
        X = (x - cx) * scale + w / 2
        dr.line([(X, 0), (X, h)], fill=(232, 236, 242), width=1)
        x += step
    y = math.floor((cy - h / 2 / scale) / step) * step
    while y < cy + h / 2 / scale:
        Y = h / 2 - (y - cy) * scale + 10 * SS
        dr.line([(0, Y), (w, Y)], fill=(232, 236, 242), width=1)
        y += step
    ox, oy = tp([0, 0])[0]
    dr.line([(0, oy), (w, oy)], fill=(225, 120, 120, 150), width=SS)
    dr.line([(ox, 0), (ox, h)], fill=(110, 180, 110, 150), width=SS)
    for pr in profiles or []:
        outer = tp(pr.get("outer", []))
        if len(outer) >= 3:
            dr.polygon(outer, fill=(110, 160, 235, 45))
            for hole in pr.get("holes", []):
                hp = tp(hole)
                if len(hp) >= 3:
                    dr.polygon(hp, fill=BG + (255,))
    for q in ref_polys:
        pts = tp(q)
        if len(pts) > 1:
            dr.line(pts, fill=(160, 120, 200, 160), width=SS)

    def dashed(pts, fill, width, on=10, off=7):
        on, off = on * SS, off * SS
        acc, draw_on = 0.0, True
        for (x1, y1), (x2, y2) in zip(pts[:-1], pts[1:]):
            L = math.hypot(x2 - x1, y2 - y1)
            pos = 0.0
            while pos < L:
                seg = min((on if draw_on else off) - acc, L - pos)
                if draw_on:
                    t0, t1 = pos / L, (pos + seg) / L
                    dr.line([(x1 + (x2 - x1) * t0, y1 + (y2 - y1) * t0), (x1 + (x2 - x1) * t1, y1 + (y2 - y1) * t1)],
                            fill=fill, width=width)
                pos += seg
                acc += seg
                if acc >= (on if draw_on else off) - 1e-9:
                    acc, draw_on = 0.0, not draw_on

    for eid, kind, poly, fl in geo:
        pts = tp(poly)
        if fl & 8:
            col = (220, 40, 40)
        elif fl & 4:
            col = (150, 90, 200)
        elif fl & 2:
            col = (15, 40, 85)
        else:
            col = (40, 120, 235)
        if fl & 1:
            dashed(pts, (225, 140, 40), 2 * SS)
        else:
            dr.line(pts, fill=col, width=3 * SS, joint="curve")
    for e in snap["entities"]:
        if e["type"] != "point" or e["id"] < 0 or e["flags"] & 64:
            continue
        X, Y = tp(e["g"][:2])[0]
        r = 3 * SS if not e["flags"] & 32 else 2.5 * SS
        col = (15, 40, 85) if e["flags"] & 2 else (40, 120, 235)
        dr.ellipse([X - r, Y - r, X + r, Y + r], fill=col)

    img = img.resize((W, H), Image.LANCZOS)
    dr = ImageDraw.Draw(img)
    f_small, f_mid = _font(12), _font(14)

    def tag(X, Y, text, fill, bg):
        bb = dr.textbbox((0, 0), text, font=f_small)
        tw, th = bb[2] - bb[0], bb[3] - bb[1]
        x0, y0 = int(X - tw / 2) - 3, int(Y - th / 2) - 3
        dr.rectangle([x0, y0, x0 + tw + 6, y0 + th + 6], fill=bg, outline=fill)
        dr.text((x0 + 3 - bb[0], y0 + 3 - bb[1]), text, fill=fill, font=f_small)

    def to_img(x, y):
        X, Y = tp([x, y])[0]
        return X / SS, Y / SS

    dims_by_id = {d["id"]: d for d in (dims or [])}
    for c in snap["constraints"]:
        if c["type"] not in ("distance", "distance_x", "distance_y", "radius", "diameter", "angle"):
            continue
        d = dims_by_id.get(c["id"], {})
        text = f"{d.get('name', '')}={d.get('display', round(c['value'], 3))}"
        if c["type"] == "diameter":
            text = "⌀ " + text
        elif c["type"] == "radius":
            text = "R " + text
        if not c["flags"] & 1:
            text = f"({text})"
        X, Y = to_img(*c["label"])
        tag(X, Y, text, (120, 60, 0) if c["flags"] & 1 else (110, 110, 110), (255, 250, 235))
    if labels in ("curves", "all"):
        for eid, kind, poly, fl in geo:
            mid = poly[len(poly) // 2] if kind != "line" else poly.mean(axis=0)
            X, Y = to_img(*mid)
            tag(X, Y - 12, f"#{eid}", (15, 60, 140), (235, 243, 255))
    if labels == "all":
        for e in snap["entities"]:
            if e["type"] == "point" and e["id"] > 0 and not e["flags"] & 64:
                X, Y = to_img(*e["g"][:2])
                dr.text((X + 4, Y + 2), f"p{e['id']}", fill=(90, 90, 120), font=f_small)
    # масштабная линейка
    bar_px = step * scale / SS
    dr.line([(W - 30 - bar_px, H - 30), (W - 30, H - 30)], fill=(60, 60, 60), width=3)
    dr.text((W - 30 - bar_px, H - 26), f"{step:g} мм", fill=(60, 60, 60), font=f_small)
    status = {"fully_constrained": "полностью определён", "under_constrained": f"свобода: {snap['dof']}",
              "conflict": "КОНФЛИКТ ограничений", "failed": "решатель не сошёлся"}.get(snap["solve_status"], snap["solve_status"])
    dr.text((12, H - 22), f"{title}   {status}   оси: X — красная, Y — зелёная", fill=(70, 70, 70), font=f_small)
    if title:
        dr.text((12, 8), title, fill=(30, 30, 30), font=f_mid)
    return _png(img)


def thumbnail(scene: dict, size=256) -> bytes | None:
    if not any(b["positions"] for b in scene["bodies"]):
        return None
    png, _ = render_model(scene, "iso", (size, size), hidden=False, labels="none", sketches=False)
    return png
