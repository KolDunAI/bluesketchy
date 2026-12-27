#!/usr/bin/env python3
"""BlueSketch MCP-сервер: ИИ создаёт, правит и «видит» модели BlueSketch (.bsk).

Запуск как MCP (stdio):   python bluesketch_mcp.py
Запуск из командной строки (без MCP-клиента):
    python bluesketch_mcp.py --list
    python bluesketch_mcp.py --call describe_model '{"file": "model.bsk"}'
    python bluesketch_mcp.py --call render_model '{"file": "model.bsk"}' --out shot.png

Протокол MCP (JSON-RPC 2.0 по строкам stdin/stdout) реализован здесь же,
поэтому кроме ядра BlueSketch нужны только numpy и Pillow (для картинок).
"""
from __future__ import annotations

import base64
import ctypes as C
import glob
import json
import re
import math
import os
import sys
import time
import traceback
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bscore as B  # noqa: E402

try:
    import bsrender as R  # noqa: E402
    RENDER_ERR = None
except Exception as _e:  # numpy / Pillow не установлены
    R = None
    RENDER_ERR = f"картинки недоступны: {_e} (pip install numpy pillow)"

SERVER_NAME = "bluesketch"
SERVER_VERSION = "1.0.0"
NOTES_ENTRY = "ui/ai_notes.md"
DIM_TYPES = ("distance", "distance_x", "distance_y", "radius", "diameter", "angle")

GUIDE = r"""
# BlueSketch: как строить модели через MCP

Модель = файл .bsk (ZIP: document.json, история, кэш, превью). Его открывает приложение BlueSketch
(«Проекты» → «Импорт .bsk»), и в него же приложение сохраняет модель («Поделиться файлом .bsk»).
Любой инструмент, который меняет модель, сразу сохраняет файл (вместе с превью для библиотеки).

Единицы: длины — мм, углы в инструментах — градусы (поля *_deg). Числовые поля операций и размеры
скетча — строки-выражения с единицами: "20 mm", "45 deg", "width/2 + 3 mm" (width — параметр).
Мир: Z вверх. Плоскость origin/xy — горизонтальная (вид сверху), origin/xz — фронтальная, origin/yz — боковая.
Скетч на origin/xz: локальная x = мировая X, локальная y = мировая Z.

## Порядок работы
1. create_model (или открыть готовый файл: любой инструмент принимает file).
2. set_parameter — именованные размеры (width = 80 mm), чтобы модель была параметрической.
3. create_sketch(plane, ops) — контур. Плоскость: origin/xy|xz|yz, face:<...> (плоская грань из
   list_geometry / render_model labels=faces), feature:<id> (опорная плоскость).
4. Смотреть результат: render_sketch (картинка скетча с id кривых), describe_model (текст).
5. add_feature("extrude", {"profiles": [id области из ответа create_sketch], "distance": "10 mm"}).
6. render_model — картинка 3D (labels="faces"/"edges" подписывает грани/рёбра и даёт их ссылки).
7. fillet / chamfer / shell / hole … по ссылкам на рёбра и грани. Проверять status операций.

## Операции (add_feature type → params). Не переданные поля = по умолчанию.
- sketch {"plane": ref}  (лучше create_sketch)
- extrude {"profiles":[ref], "direction":"one|symmetric|two", "extent":"distance|through_all|to",
  "distance":expr, "distance2":expr, "taper":expr, "flip":bool, "operation":"new|join|cut|intersect",
  "targets":[body ref], "thin": null|{"thickness":expr,"side":"inside|outside|center"}}
- revolve {"profiles":[...], "axis": ref (origin/x|y|z, sketch:<id>/<line id>, edge:...),
  "angle_type":"full|angle|two|range", "angle":expr, "operation", "targets"}
- fillet {"edges":[edge ref], "faces":[face ref], "radius":expr}
- chamfer {"edges":[...], "mode":"distance|two_distances|distance_angle", "distance", "distance2", "angle"}
- shell {"faces":[удаляемые грани], "thickness":expr, "direction":"inside|outside"}
- hole {"sketch": id скетча с точками, "points":[ref], "type":"simple|counterbore|countersink",
  "diameter", "extent":"distance|through_all", "depth", "cb_diameter", "cb_depth", "cs_diameter", "cs_angle", "targets"}
- boolean {"target": body ref, "tools":[body ref], "operation":"join|cut|intersect", "keep_tools":bool}
- primitive {"shape":"box|cylinder|sphere|torus|cone", "plane":ref, "position":[u,v], "centered":bool,
  "width","length","height","radius","radius2", "operation", "targets"}
- plane {"mode":"offset|angle|midplane|three_points|edge_point", "refs":[...], "offset", "angle", "flip"}
- axis {"mode":"cylinder|edge|two_points|two_planes|normal_at_point|perp_plane_point", "refs":[...]}
- point {"mode":"vertex|center|edge_plane|two_edges", "refs":[...]}
- move_body {"bodies":[...], "matrix":[16] | {"translate":[expr,expr,expr], "rotate_axis":ref, "angle":expr}, "copy":bool}
- pattern_linear {"bodies":[...], "direction":ref, "count", "spacing", "direction2", "count2", "spacing2", "operation":"new|join"}
- pattern_circular {"bodies":[...], "axis":ref, "count", "angle", "operation"}
- pattern_path, mirror_body {"bodies":[...], "plane":ref, "operation"}, sweep {"profiles","path"},
  loft {"profiles":[по порядку], "ruled", "closed"}, pipe {"path","diameter","inner_diameter"},
  coil, draft, offset_face, thicken, scale_body, split_body {"body","tool"}, delete_body {"bodies"}
Ссылки: body:<id> (id тела = id операции, создавшей его; join/cut сохраняют id цели),
face:<body>/<имя>, edge:<body>/<имя>, vertex:<body>/<имя>, sketch:<id>/region:... (профиль),
sketch:<id>/<entity id> (отрезок скетча как ось), origin/x|y|z, origin/xy|xz|yz, feature:<id>.
Имена граней устойчивы: f7.end — верхний торец выдавливания 7, f7.start — нижний, f7.s:c12 — боковая от кривой 12.

## Операции скетча (create_sketch / edit_sketch, поле ops — список, выполняется по порядку)
Координаты — мм в плоскости скетча (числа или выражения-строки). "as": "имя" запоминает результат,
дальше на него ссылаются "@имя", "@имя.start", "@имя.end", "@имя.center", "@rect.top", "@poly.sides.0";
на кривую по id: 12, "12.start". Вместо координат [x,y] точки можно дать такую ссылку: "p1":"@a.end".
Встроенные: "origin" (точка 0,0), "h_axis" (ось X скетча), "v_axis" (ось Y скетча).
Точки ближе 0,05 мм к существующим склеиваются автоматически (совпадение) — контур из line/polyline замыкается сам.
- {"op":"line","p1":[x,y],"p2":[x,y]}            → id отрезка (.start .end)
- {"op":"polyline","points":[[x,y],...],"closed":true} → {"lines":[...]}; .lines.0 …
- {"op":"rect","p1":[x,y],"p2":[x,y]}            → {bottom,right,top,left} (H/V уже стоят)
- {"op":"rect_center","center":[x,y],"w":..,"h":..} → {bottom,right,top,left,center}
- {"op":"rect_3pt","p1","p2","p3"}
- {"op":"circle","center":[x,y],"r":..}           → id (.center)
- {"op":"arc","center":[x,y],"r":..,"start_deg":0,"end_deg":90}  (против часовой)
- {"op":"arc_3pt","p1","mid","p2"}
- {"op":"polygon","center":[x,y],"r":..,"n":6,"inscribed":true,"angle_deg":90} → {sides:[...], circle}
- {"op":"slot","p1","p2","width"}  {"op":"arc_slot","center","r","start_deg","end_deg","width"}
- {"op":"ellipse","center","a","b","angle_deg"}  {"op":"spline","points":[[x,y],...],"fit":true}
- {"op":"point","p":[x,y]}
- {"op":"constraint","type":T,"refs":[...]}  T: coincident(точка,точка) horizontal/vertical(отрезок | 2 точки)
  parallel/perpendicular/collinear(2 отрезка) tangent equal concentric midpoint(точка, отрезок)
  symmetric(точка, точка, ось) point_on_curve(точка, кривая) fix
- {"op":"dimension","type":D,"refs":[...],"value":"40 mm","driving":true,"label":[x,y]}
  D: distance(отрезок | 2 точки | точка+отрезок | 2 параллельных) distance_x distance_y radius diameter angle(2 отрезка)
  Размер создаёт параметр dN; "value" может быть формулой "width/2".
- {"op":"set_dimension","id":..,"value":"50 mm"}  {"op":"delete","ids":[...]}  {"op":"delete_constraints","ids":[...]}
- {"op":"construction","ids":[...],"on":true}
- {"op":"fillet","a":line,"b":line,"r":"r1"}  → id дуги; размеры и симметрия остаются на вершине угла  {"op":"chamfer","a","b","d1","d2"}
- {"op":"trim","curve":id,"at":[x,y]}  {"op":"extend","curve":id,"at":[x,y]}
- {"op":"offset","ids":[...],"distance":2 | "формула","side":[x,y]}  → {created:[...], dimension}; цепочка кривых, стык в стык
- {"op":"mirror","ids":[...],"axis":"v_axis"|line}
- {"op":"pattern","ids":[...],"kind":"grid|circular|path","params":{...}} (grid: dir1,count1,step1,dir2,count2,step2;
  circular: center|center_point,count,angle(рад)|start_angle/end_angle; path: path,count,spacing,align)
- {"op":"transform","ids":[...],"dx":..,"dy":..,"angle_deg":..,"center":[x,y],"scale":1,"copy":false}
- {"op":"move_point","id":..,"to":[x,y]}   (перетаскивание с учётом ограничений)
- {"op":"project_edges","refs":["edge:..."],"passive":true}  (рёбра модели в скетч, следуют за моделью; passive: только для
  привязок, пунктир; без passive проекция ещё и делит области)
Хорошая практика: полностью определять скетч (dof = 0) размерами от origin и параметрами.

## Что видно в ответах
- Статусы операций: ok, warning, error (+ message), suppressed, rolled_back.
- render_model: тела раскрашены по id (легенда в ответе), видимые рёбра — тёмные, невидимые — серый пунктир,
  скетчи — синие (вспомогательные — оранжевый пунктир). labels=faces|edges|all подписывает F1.., E1..
  и даёт таблицу «подпись → ссылка» — её и надо класть в параметры операций.
- render_sketch: тёмные кривые — полностью определены, голубые — свободны, красные — конфликт,
  оранжевый пунктир — вспомогательные, голубая заливка — замкнутые области (профили).
- notes: заметки о замысле модели хранятся в самом файле (ui/ai_notes.md) — пиши, что и зачем строишь.
"""


# ---------------------------------------------------------------- state
class State:
    def __init__(self):
        self.core = None
        self.docs: dict[str, B.Doc] = {}

    def get_core(self) -> B.Core:
        if self.core is None:
            self.core = B.Core()
        return self.core

    def norm(self, file: str) -> str:
        if not file:
            raise ValueError("нужен параметр file (путь к .bsk)")
        p = Path(os.path.expanduser(file))
        if not p.is_absolute():
            p = Path(os.environ.get("BLUESKETCH_MODELS_DIR", os.getcwd())) / p
        if p.suffix.lower() != ".bsk":
            p = p.with_suffix(".bsk")
        return str(p.resolve())

    def doc(self, file: str, must_exist=True) -> B.Doc:
        path = self.norm(file)
        d = self.docs.get(path)
        if d is not None:
            # файл поменяли снаружи (приложение)? — перечитать
            try:
                mt = os.path.getmtime(path)
            except OSError:
                mt = None
            if mt is not None and getattr(d, "_mtime", None) and mt > d._mtime + 0.5:
                d.close()
                del self.docs[path]
                d = None
        if d is None:
            if not os.path.exists(path):
                raise FileNotFoundError(f"нет файла {path}; создайте модель через create_model")
            d = B.Doc.open(self.get_core(), path)
            d._mtime = os.path.getmtime(path)
            self.docs[path] = d
            d.wait_computed(120)
        return d

    def save(self, d: B.Doc, thumb=True):
        d.wait_computed(120)
        if thumb and R is not None and self.core.has_3d:
            try:
                png = R.thumbnail(d.scene())
                if png:
                    d.set_thumbnail(png)
            except Exception:
                pass
        Path(d.path).parent.mkdir(parents=True, exist_ok=True)
        d.save()
        d._mtime = os.path.getmtime(d.path)


ST = State()


# ---------------------------------------------------------------- helpers
def fmt(v) -> str:
    if isinstance(v, float):
        s = f"{v:.4f}".rstrip("0").rstrip(".")
        return "0" if s in ("-0", "") else s
    return str(v)


def compact_params(p):
    """Развёрнутые числовые поля {"expr","display",...} → "expr (= display)"."""
    if isinstance(p, dict):
        if "expr" in p and "display" in p and "value" in p:
            e, dsp = p["expr"], p["display"]
            s = e if (e == dsp or e.replace(" ", "") == dsp.replace(" ", "")) else f"{e} (= {dsp})"
            if p.get("error"):
                s += f" [ошибка: {p['error']}]"
            return s
        return {k: compact_params(v) for k, v in p.items()}
    if isinstance(p, list):
        return [compact_params(x) for x in p]
    return p


def mesh_props(b):
    """Объём и площадь по сетке (замкнутое тело)."""
    pos, idx = b["positions"], b["indices"]
    vol = area = 0.0
    for k in range(0, len(idx), 3):
        i, j, m = idx[k] * 3, idx[k + 1] * 3, idx[k + 2] * 3
        ax, ay, az = pos[i], pos[i + 1], pos[i + 2]
        bx, by, bz = pos[j], pos[j + 1], pos[j + 2]
        cx, cy, cz = pos[m], pos[m + 1], pos[m + 2]
        vol += (ax * (by * cz - bz * cy) - ay * (bx * cz - bz * cx) + az * (bx * cy - by * cx)) / 6.0
        ux, uy, uz = bx - ax, by - ay, bz - az
        vx, vy, vz = cx - ax, cy - ay, cz - az
        area += 0.5 * math.sqrt((uy * vz - uz * vy) ** 2 + (uz * vx - ux * vz) ** 2 + (ux * vy - uy * vx) ** 2)
    return abs(vol), area


def eval_len(d: B.Doc, v, dim=1) -> float:
    """Число или выражение → мм (рад для dim=2)."""
    if isinstance(v, (int, float)):
        return float(v)
    out = B.Value()
    d.core.call("bs_expr_eval", d.h, B.s(v), B.i64(0), dim, C.byref(out))
    return out.value


def xy(d, v, name="точка"):
    if isinstance(v, dict):
        v = [v.get("x"), v.get("y")]
    if not isinstance(v, (list, tuple)) or len(v) != 2:
        raise ValueError(f"{name}: ожидается [x, y], получено {v!r}")
    return eval_len(d, v[0]), eval_len(d, v[1])


def text_result(obj, images=None, is_error=False):
    if isinstance(obj, str):
        text = obj
    else:
        text = json.dumps(obj, ensure_ascii=False, indent=1)
    content = [{"type": "text", "text": text}]
    for png in images or []:
        content.append({"type": "image", "data": base64.b64encode(png).decode(), "mimeType": "image/png"})
    return {"content": content, "isError": is_error}


def status_summary(d: B.Doc):
    tl = d.timeline()
    out = []
    for f in tl["features"]:
        item = {"id": f["id"], "name": f["name"], "type": f["type"], "status": f["status"]}
        if f.get("message"):
            item["message"] = f["message"]
        if f.get("refs_broken"):
            item["refs_broken"] = f["refs_broken"]
        if f.get("bodies"):
            item["bodies"] = f["bodies"]
        out.append(item)
    return out


def bodies_summary(scene):
    res = []
    for b in scene["bodies"]:
        vol, area = mesh_props(b)
        bb = b["bbox"]
        res.append({"body": b["ref"], "size_xyz": [round(bb[3] - bb[0], 3), round(bb[4] - bb[1], 3), round(bb[5] - bb[2], 3)],
                    "bbox_min": [round(x, 3) for x in bb[:3]], "bbox_max": [round(x, 3) for x in bb[3:]],
                    "volume_mm3": round(vol, 2), "area_mm2": round(area, 2), "faces": b["n_faces"], "edges": b["n_edges"]})
    return res


# ---------------------------------------------------------------- sketch ops
class SketchBatch:
    def __init__(self, d: B.Doc, sk: B.Sketch, names: dict | None = None):
        self.d, self.sk, self.core = d, sk, d.core
        self.names = names if names is not None else {}

    # ---- refs
    def ent(self, eid):
        for e in self.sk.snapshot()["entities"]:
            if e["id"] == eid:
                return e
        raise ValueError(f"нет сущности #{eid} в скетче")

    def ref(self, r) -> int:
        if isinstance(r, bool):
            raise ValueError(f"плохая ссылка {r!r}")
        if isinstance(r, (int, float)):
            return int(r)
        if not isinstance(r, str):
            raise ValueError(f"плохая ссылка {r!r}")
        t = r.strip()
        builtin = {"origin": -1, "h_axis": -2, "x_axis": -2, "v_axis": -3, "y_axis": -3}
        if t in builtin:
            return builtin[t]
        if t.lstrip("-").isdigit():
            return int(t)
        if t.startswith("#") and t[1:].isdigit():
            return int(t[1:])
        parts = t.lstrip("#@").split(".")
        if not t.startswith("@") and parts[0].isdigit():
            val = int(parts[0])  # "123.start"
        elif not t.startswith("@"):
            raise ValueError(f"плохая ссылка {r!r}: ожидается id, '@имя[.часть]', origin, h_axis, v_axis")
        elif parts[0] not in self.names:
            raise ValueError(f"имя {parts[0]!r} не задано (поле \"as\" в предыдущих операциях)")
        else:
            val = self.names[parts[0]]
        for p in parts[1:]:
            if isinstance(val, dict) and p in val:
                val = val[p]
            elif isinstance(val, list) and p.lstrip("-").isdigit():
                val = val[int(p)]
            elif isinstance(val, int) and p in ("start", "end", "center"):
                e = self.ent(val)
                k = {"line": {"start": 0, "end": 1}, "circle": {"center": 0}, "arc": {"center": 0, "start": 1, "end": 2},
                     "ellipse": {"center": 0}, "ellipse_arc": {"center": 0, "start": 1, "end": 2},
                     "spline": {"start": 0, "end": 1}}.get(e["type"], {}).get(p)
                if k is None:
                    raise ValueError(f"у {e['type']} #{val} нет точки {p!r}")
                val = e["pts"][k]
            else:
                raise ValueError(f"в {t!r} не найдено {p!r}")
        if isinstance(val, dict):
            raise ValueError(f"{t!r} — группа {sorted(val)}: укажите часть, например {t}.{next(iter(val))}")
        if isinstance(val, list):
            raise ValueError(f"{t!r} — список из {len(val)}: укажите номер, например {t}.0")
        return int(val)

    def refs(self, lst):
        if not isinstance(lst, list):
            lst = [lst]
        return [self.ref(x) for x in lst]

    def num(self, op, key, default=None, dim=1):
        v = op.get(key, default)
        if v is None:
            raise ValueError(f"нет поля {key!r}")
        return eval_len(self.d, v, dim)

    def pt(self, op, key, alt=None):
        if key in op:
            return self.at(op[key], key)
        if alt and all(a in op for a in alt):
            return eval_len(self.d, op[alt[0]]), eval_len(self.d, op[alt[1]])
        raise ValueError(f"нет поля {key!r}")

    def at(self, v, name="точка"):
        """[x, y] или ссылка на готовую точку скетча."""
        if not isinstance(v, str):
            return xy(self.d, v, name)
        i = self.ref(v)
        if i == -1:
            return 0.0, 0.0
        e = self.ent(i)
        if e["type"] != "point":
            raise ValueError(f"{name}: {v!r} — {e['type']}, а нужна точка (например {v}.start)")
        return e["g"][0], e["g"][1]

    def jcall(self, name, *args):
        return self.sk.call_json(name, *args) or {}

    def label_for(self, refs, kind=None):
        xs, ys = [], []
        snap = self.sk.snapshot()
        em = {e["id"]: e for e in snap["entities"]}
        for r in refs:
            e = em.get(r)
            if not e:
                continue
            g = e["g"]
            if e["type"] == "point":
                xs.append(g[0]); ys.append(g[1])
            elif e["type"] == "line":
                if r < 0:
                    continue
                xs += [g[0], g[2]]; ys += [g[1], g[3]]
            else:
                xs.append(g[0] + g[2] * 0.75); ys.append(g[1] + g[2] * 0.75)
        if not xs:
            return 5.0, 5.0
        mx, my = sum(xs) / len(xs), sum(ys) / len(ys)
        allx = [e["g"][0] for e in snap["entities"] if e["type"] == "point"] or [0]
        span = max(10.0, max(allx) - min(allx))
        if kind == "distance_x":
            return mx, my - span * 0.08
        if kind == "distance_y":
            return mx - span * 0.08, my
        return mx + span * 0.04, my + span * 0.05

    def formula(self, curve, expr):
        """Размер радиуса кривой получает выражение вместо числа."""
        for c in self.sk.snapshot()["constraints"]:
            if c["type"] == "radius" and c["refs"][0] == curve:
                self.sk.call("bs_sk_set_dimension_expr", B.i64(c["id"]), B.s(expr))

    # ---- ops
    def run(self, op: dict):
        kind = op.get("op")
        sk = self.sk
        o = B.i64()
        if kind == "point":
            x, y = self.pt(op, "p", ("x", "y"))
            sk.call("bs_sk_add_point", x, y, C.byref(o))
            return o.value
        if kind == "line":
            x1, y1 = self.pt(op, "p1", ("x1", "y1"))
            x2, y2 = self.pt(op, "p2", ("x2", "y2"))
            sk.call("bs_sk_add_line", x1, y1, x2, y2, C.byref(o))
            return o.value
        if kind == "polyline":
            pts = [self.at(p) for p in op["points"]]
            if op.get("closed") and pts[0] != pts[-1]:
                pts.append(pts[0])
            lines = []
            for (x1, y1), (x2, y2) in zip(pts[:-1], pts[1:]):
                sk.call("bs_sk_add_line", x1, y1, x2, y2, C.byref(o))
                lines.append(o.value)
            return {"lines": lines}
        if kind == "circle":
            x, y = self.pt(op, "center", ("cx", "cy"))
            r = self.num(op, "r") if "r" in op else self.num(op, "d") / 2
            sk.call("bs_sk_add_circle", x, y, r, C.byref(o))
            return o.value
        if kind == "arc":
            x, y = self.pt(op, "center", ("cx", "cy"))
            a0 = math.radians(float(op.get("start_deg", 0)))
            a1 = math.radians(float(op.get("end_deg", 90)))
            sk.call("bs_sk_add_arc", x, y, self.num(op, "r"), a0, a1, C.byref(o))
            return o.value
        if kind == "arc_3pt":
            (x1, y1), (xm, ym), (x2, y2) = self.pt(op, "p1"), self.pt(op, "mid"), self.pt(op, "p2")
            sk.call("bs_sk_add_arc_3pt", x1, y1, xm, ym, x2, y2, C.byref(o))
            return o.value
        if kind == "rect":
            (x1, y1), (x2, y2) = self.pt(op, "p1", ("x1", "y1")), self.pt(op, "p2", ("x2", "y2"))
            out = (B.i64 * 4)()
            sk.call("bs_sk_add_rect", x1, y1, x2, y2, out)
            return dict(zip(("bottom", "right", "top", "left"), list(out)))
        if kind == "rect_center":
            cx, cy = self.pt(op, "center", ("cx", "cy"))
            w, h = self.num(op, "w"), self.num(op, "h")
            out = (B.i64 * 5)()
            sk.call("bs_sk_add_rect_center", cx, cy, cx + w / 2, cy + h / 2, out)
            return dict(zip(("bottom", "right", "top", "left", "center"), list(out)))
        if kind == "rect_3pt":
            (x1, y1), (x2, y2), (x3, y3) = self.pt(op, "p1"), self.pt(op, "p2"), self.pt(op, "p3")
            out = (B.i64 * 4)()
            sk.call("bs_sk_add_rect_3pt", x1, y1, x2, y2, x3, y3, out)
            return {"sides": list(out)}
        if kind == "polygon":
            cx, cy = self.pt(op, "center", ("cx", "cy"))
            r, n = self.num(op, "r"), int(op.get("n", 6))
            a = math.radians(float(op.get("angle_deg", 90)))
            out = (B.i64 * (n + 1))()
            sk.call("bs_sk_add_polygon", cx, cy, cx + r * math.cos(a), cy + r * math.sin(a), n,
                    1 if op.get("inscribed", True) else 0, out)
            return {"sides": list(out)[:n], "circle": out[n]}
        if kind == "slot":
            (x1, y1), (x2, y2) = self.pt(op, "p1"), self.pt(op, "p2")
            out = (B.i64 * 5)()
            sk.call("bs_sk_add_slot", x1, y1, x2, y2, self.num(op, "width"), out)
            return dict(zip(("line1", "arc2", "line2", "arc1", "axis"), list(out)))
        if kind == "arc_slot":
            cx, cy = self.pt(op, "center", ("cx", "cy"))
            out = (B.i64 * 5)()
            sk.call("bs_sk_add_arc_slot", cx, cy, self.num(op, "r"), math.radians(float(op.get("start_deg", 0))),
                    math.radians(float(op.get("end_deg", 90))), self.num(op, "width"), out)
            return dict(zip(("outer", "cap_end", "inner", "cap_start", "axis"), list(out)))
        if kind == "ellipse":
            cx, cy = self.pt(op, "center", ("cx", "cy"))
            a, b = self.num(op, "a"), self.num(op, "b")
            ang = math.radians(float(op.get("angle_deg", 0)))
            out = (B.i64 * 3)()
            sk.call("bs_sk_add_ellipse", cx, cy, cx + a * math.cos(ang), cy + a * math.sin(ang), b, out)
            return dict(zip(("ellipse", "major", "minor"), list(out)))
        if kind == "spline":
            pts = [xy(self.d, p) for p in op["points"]]
            arr = (B.f64 * (2 * len(pts)))(*[c for p in pts for c in p])
            return self.jcall("bs_sk_add_spline", arr, len(pts), 1 if op.get("fit", True) else 0)
        if kind == "constraint":
            t = B.CONSTRAINT_TYPES.get(str(op.get("type", "")).lower())
            if t is None or t >= 100:
                raise ValueError(f"неизвестный тип ограничения {op.get('type')!r}")
            arr, n = B.ids_arr(self.refs(op["refs"]))
            r = self.core.lib.bs_sk_add_constraint(sk.h, t, arr, n, C.byref(o))
            if r == -10:
                return {"skipped": "уже выполнено (избыточно)"}
            self.core.err(r, "bs_sk_add_constraint")
            return o.value if o.value else {"skipped": "уже следовало из других ограничений, геометрия подвинута"}
        if kind == "dimension":
            t = B.CONSTRAINT_TYPES.get(str(op.get("type", "")).lower())
            if t is None or t < 100:
                raise ValueError(f"неизвестный тип размера {op.get('type')!r}; возможны: {', '.join(DIM_TYPES)}")
            refs = self.refs(op["refs"])
            arr, n = B.ids_arr(refs)
            lx, ly = xy(self.d, op["label"]) if "label" in op else self.label_for(refs, op.get("type"))
            val = op.get("value")
            if isinstance(val, (int, float)):
                val = f"{val} deg" if t == 105 else f"{val} mm"
            r = self.core.lib.bs_sk_add_dimension(sk.h, t, arr, n, B.s(val), 1 if op.get("driving", True) else 0,
                                                  lx, ly, C.byref(o))
            self.core.err(r, "bs_sk_add_dimension")
            return o.value
        if kind == "set_dimension":
            val = op["value"]
            if isinstance(val, (int, float)):
                val = f"{val} mm"
            sk.call("bs_sk_set_dimension_expr", B.i64(self.ref(op["id"])), B.s(val))
            if "driving" in op:
                sk.call("bs_sk_set_dimension_driving", B.i64(self.ref(op["id"])), 1 if op["driving"] else 0)
            return "ok"
        if kind == "delete":
            arr, n = B.ids_arr(self.refs(op["ids"]))
            sk.call("bs_sk_delete", arr, n)
            return "ok"
        if kind == "delete_constraints":
            arr, n = B.ids_arr(self.refs(op["ids"]))
            sk.call("bs_sk_delete_constraints", arr, n)
            return "ok"
        if kind == "construction":
            arr, n = B.ids_arr(self.refs(op["ids"]))
            sk.call("bs_sk_set_construction", arr, n, 1 if op.get("on", True) else 0)
            return "ok"
        if kind == "fillet":
            res = self.jcall("bs_sk_fillet_corner", B.i64(self.ref(op["a"])), B.i64(self.ref(op["b"])), self.num(op, "r"))
            if isinstance(op["r"], str):  # формула остаётся в размере радиуса
                self.formula(res["created"][0], op["r"])
            return res["created"][0]
        if kind == "chamfer":
            d1 = self.num(op, "d1")
            return self.jcall("bs_sk_chamfer_corner", B.i64(self.ref(op["a"])), B.i64(self.ref(op["b"])), d1,
                              self.num(op, "d2", d1))
        if kind in ("trim", "extend"):
            x, y = self.pt(op, "at", ("x", "y"))
            return self.jcall(f"bs_sk_{kind}", B.i64(self.ref(op["curve"])), x, y)
        if kind == "offset":
            arr, n = B.ids_arr(self.refs(op["ids"]))
            sx, sy = self.pt(op, "side")
            res = self.jcall("bs_sk_offset", arr, n, self.num(op, "distance"), sx, sy)
            if isinstance(op["distance"], str) and res.get("dimension"):
                sk.call("bs_sk_set_dimension_expr", B.i64(res["dimension"]), B.s(op["distance"]))
            return res
        if kind == "mirror":
            arr, n = B.ids_arr(self.refs(op["ids"]))
            return self.jcall("bs_sk_mirror", arr, n, B.i64(self.ref(op.get("axis", "v_axis"))))
        if kind == "pattern":
            arr, n = B.ids_arr(self.refs(op["ids"]))
            k = {"grid": 0, "circular": 1, "path": 2}[op.get("kind", "grid")]
            params = dict(op.get("params", {}))
            for key in ("center_point",):
                if key in params:
                    params[key] = self.ref(params[key])
            if "path" in params:
                params["path"] = self.refs(params["path"])
            return self.jcall("bs_sk_pattern", arr, n, k, B.s(json.dumps(params)))
        if kind == "transform":
            arr, n = B.ids_arr(self.refs(op["ids"]))
            cx, cy = self.pt(op, "center") if "center" in op else (0.0, 0.0)
            return self.jcall("bs_sk_transform", arr, n, self.num(op, "dx", 0), self.num(op, "dy", 0),
                              math.radians(float(op.get("angle_deg", 0))), cx, cy, float(op.get("scale", 1)),
                              1 if op.get("copy") else 0)
        if kind == "move_point":
            pid = self.ref(op["id"])
            e = self.ent(pid)
            x, y = self.pt(op, "to")
            arr, n = B.ids_arr([pid])
            sk.call("bs_sk_drag_begin", arr, n, e["g"][0], e["g"][1])
            try:
                steps = 10
                for k in range(1, steps + 1):
                    sk.call("bs_sk_drag_move", e["g"][0] + (x - e["g"][0]) * k / steps, e["g"][1] + (y - e["g"][1]) * k / steps)
            except Exception:
                self.core.lib.bs_sk_drag_end(sk.h, 0)
                raise
            sk.call("bs_sk_drag_end", 1)
            return "ok"
        if kind == "project_edges":
            refs = op["refs"] if isinstance(op["refs"], list) else [op["refs"]]
            return self.jcall("bs_sk_project_edges", B.s(json.dumps({"refs": refs, "passive": bool(op.get("passive"))})))
        raise ValueError(f"неизвестная операция скетча {kind!r}")


def sketch_text(d: B.Doc, fid: int, snap=None, dims=None, max_items=400) -> dict:
    snap = snap or d.sketch_snapshot(fid)
    dims = dims if dims is not None else (d.sketch_json("bs_doc_sketch_dimensions_json", fid) or [])
    dmap = {x["id"]: x for x in dims}
    ents, cons = [], []
    for e in snap["entities"]:
        if e["id"] < 0:
            continue
        fl, g = e["flags"], e["g"]
        tags = []
        if fl & B.SKE_CONSTRUCTION: tags.append("вспомогательная")
        if fl & B.SKE_EXTERNAL: tags.append("проекция модели")
        if fl & B.SKE_CONFLICT: tags.append("КОНФЛИКТ")
        if fl & B.SKE_FIXED: tags.append("зафиксирована")
        tags.append("определена" if fl & B.SKE_FULLY else "свободна")
        t = e["type"]
        if t == "point":
            if fl & (B.SKE_MERGED | B.SKE_DEPENDENT):
                continue  # концы и центры перечислены у своих кривых
            geo = f"({fmt(g[0])}, {fmt(g[1])})"
        elif t == "line":
            L = math.hypot(g[2] - g[0], g[3] - g[1])
            geo = f"({fmt(g[0])}, {fmt(g[1])}) → ({fmt(g[2])}, {fmt(g[3])}), длина {fmt(L)}; точки p{e['pts'][0]}, p{e['pts'][1]}"
        elif t == "circle":
            geo = f"центр ({fmt(g[0])}, {fmt(g[1])}) p{e['pts'][0]}, R {fmt(g[2])}"
        elif t == "arc":
            geo = (f"центр ({fmt(g[0])}, {fmt(g[1])}) p{e['pts'][0]}, R {fmt(g[2])}, "
                   f"{fmt(math.degrees(g[3]))}° → {fmt(math.degrees(g[4]))}°; концы p{e['pts'][1]}, p{e['pts'][2]}")
        elif t in ("ellipse", "ellipse_arc"):
            geo = f"центр ({fmt(g[0])}, {fmt(g[1])}), a {fmt(g[2])}, b {fmt(g[3])}, поворот {fmt(math.degrees(g[4]))}°"
        else:
            geo = f"концы p{e['pts'][0]}, p{e['pts'][1]}"
        ents.append(f"#{e['id']} {t}: {geo} [{', '.join(tags)}]")
    for c in snap["constraints"]:
        refs = ", ".join({-1: "origin", -2: "h_axis", -3: "v_axis"}.get(r, f"#{r}") for r in c["refs"])
        s = f"c{c['id']} {c['type']}({refs})"
        if c["type"] in DIM_TYPES:
            dd = dmap.get(c["id"], {})
            s += f" {dd.get('name', '')} = {dd.get('expr', '')}"
            if dd.get("display") and dd.get("display") != dd.get("expr"):
                s += f" (= {dd['display']})"
            if not c["flags"] & B.SKC_DRIVING:
                s += " [справочный]"
        fl = []
        if c["flags"] & B.SKC_CONFLICT: fl.append("КОНФЛИКТ")
        if c["flags"] & B.SKC_REDUNDANT: fl.append("избыточно")
        if c["flags"] & B.SKC_AUTO: fl.append("авто")
        if fl:
            s += f" [{', '.join(fl)}]"
        cons.append(s)
    out = {"solve": snap["solve_status"], "dof": snap["dof"], "entities": ents[:max_items], "constraints": cons[:max_items]}
    if len(ents) > max_items or len(cons) > max_items:
        out["truncated"] = True
    return out


def profiles_brief(profiles):
    return [{"id": p["id"], "area": round(p["area"], 3), "bbox": [round(x, 3) for x in p["bbox"]],
             "holes": len(p.get("holes", []))} for p in profiles or []]


def run_sketch_ops(d: B.Doc, fid: int, ops: list, atomic=True):
    if not isinstance(ops, list):
        raise ValueError("ops должен быть списком операций")
    sk = B.Sketch(d, fid)
    batch = SketchBatch(d, sk)
    results, warnings = [], []
    ok = False
    try:
        for i, op in enumerate(ops):
            try:
                res = batch.run(op)
            except (B.CoreError, ValueError, KeyError, TypeError) as e:
                msg = str(e)
                if isinstance(e, B.CoreError) and e.detail.get("items"):
                    msg += f" (конфликтующие: {e.detail['items']})"
                if isinstance(e, KeyError):
                    msg = f"нет поля {e}"
                if not atomic or (isinstance(e, B.CoreError) and op.get("op") in ("constraint", "dimension")
                                  and e.code in (-9, -10)):
                    warnings.append({"op_index": i, "op": op.get("op"), "error": msg})
                    results.append({"error": msg})
                    continue
                raise RuntimeError(f"операция {i} ({op.get('op')}) не выполнена: {msg}. Весь пакет отменён, скетч не изменён.")
            if op.get("as"):
                batch.names[op["as"]] = res
            results.append(res)
        snap = sk.snapshot()
        dims = sk.json("bs_sk_dimensions_json") or []
        profiles = sk.json("bs_sk_profiles_json") or []
        ok = True
    finally:
        sk.close(commit=ok)
    named = {k: v for k, v in batch.names.items()}
    return {"results": results, "named": named, "warnings": warnings,
            "sketch": sketch_text(d, fid, snap, dims), "profiles": profiles_brief(profiles)}


# ---------------------------------------------------------------- tools
TOOLS = []


def tool(name, description, props, required=()):
    def deco(fn):
        TOOLS.append({"name": name, "description": description,
                      "inputSchema": {"type": "object", "properties": props, "required": list(required)},
                      "fn": fn})
        return fn
    return deco


FILE = {"type": "string", "description": "Путь к файлу модели .bsk (абсолютный или относительно BLUESKETCH_MODELS_DIR)"}
OBJ = {"type": "object"}


@tool("guide", "Справка: как устроены модели BlueSketch, все типы операций, ссылки, операции скетча и порядок работы. "
      "Прочитай один раз перед первой правкой.", {})
def t_guide(a):
    return text_result(GUIDE.strip())


@tool("list_models", "Список файлов .bsk: в папке folder (если не задана — рабочая папка BLUESKETCH_MODELS_DIR и "
      "библиотека проектов приложения BlueSketch на этом ПК, если найдена).", {"folder": {"type": "string"}})
def t_list(a):
    folders = []
    if a.get("folder"):
        folders.append(os.path.expanduser(a["folder"]))
    else:
        folders.append(os.environ.get("BLUESKETCH_MODELS_DIR", os.getcwd()))
        for pat in (os.path.expandvars(r"%APPDATA%\*\bluesketch\Projects"), os.path.expanduser("~/.local/share/*/Projects"),
                    os.path.expanduser("~/.local/share/bluesketch/Projects")):
            folders += [p for p in glob.glob(pat) if os.path.isdir(p)]
    core = ST.get_core()
    out = []
    for f in dict.fromkeys(folders):
        for p in sorted(glob.glob(os.path.join(f, "*.bsk"))):
            try:
                info = core.call_json("bs_file_peek_json", B.s(p))
            except B.CoreError as e:
                info = {"error": str(e)}
            out.append({"file": p, **{k: info.get(k) for k in ("name", "modified", "feature_count", "has_3d", "error") if k in info}})
    return text_result({"folders": list(dict.fromkeys(folders)), "models": out})


@tool("create_model", "Создать новую пустую модель и сохранить в file (.bsk). Перезаписывает существующий файл только при overwrite=true.",
      {"file": FILE, "name": {"type": "string", "description": "Имя проекта, как в библиотеке приложения"},
       "units": {"type": "string", "enum": ["mm", "cm", "m", "in"]}, "overwrite": {"type": "boolean"},
       "notes": {"type": "string", "description": "Замысел модели (сохраняется в файле)"}}, ["file"])
def t_create(a):
    path = ST.norm(a["file"])
    if os.path.exists(path) and not a.get("overwrite"):
        raise FileExistsError(f"{path} уже есть: передайте overwrite=true или другое имя")
    if path in ST.docs:
        ST.docs.pop(path).close()
    d = B.Doc.new(ST.get_core(), a.get("name") or Path(path).stem, a.get("units", "mm"))
    d.path = path
    if a.get("notes"):
        d.set_entry(NOTES_ENTRY, a["notes"].encode())
    ST.save(d, thumb=False)
    ST.docs[path] = d
    return text_result({"file": path, "name": a.get("name") or Path(path).stem, "3d_available": ST.core.has_3d})


@tool("describe_model", "Текстовое описание модели: параметры, история операций (статусы, ошибки, параметры), "
      "тела (габарит, объём, площадь), скетчи (кривые, ограничения, размеры, степени свободы, профили), заметки. "
      "detail: summary | normal | full.",
      {"file": FILE, "detail": {"type": "string", "enum": ["summary", "normal", "full"]}}, ["file"])
def t_describe(a):
    d = ST.doc(a["file"])
    detail = a.get("detail", "normal")
    d.wait_computed(120)
    info = d.info()
    tl = d.timeline()
    out = {"file": d.path, "name": info.get("name"), "units": info.get("units"),
           "3d_available": d.core.has_3d, "rollback": tl.get("rollback")}
    notes = d.get_entry(NOTES_ENTRY)
    if notes:
        out["notes"] = notes.decode("utf-8", "replace")
    params = d.params()
    user = [p for p in params if p["kind"] == "user"]
    out["parameters"] = [f"{p['name']} = {p['expr']}" + (f" (= {p['display']})" if p['display'] != p['expr'] else "")
                         + (f"  «{p['comment']}»" if p.get("comment") else "") + ("" if p.get("used") else "  [не используется]")
                         for p in user]
    if detail == "full":
        out["all_parameters"] = [f"{p['name']} = {p['expr']} → {p['display']} ({p['kind']}, операция #{p['owner']})" for p in params if p["kind"] != "user"]
    feats = []
    for f in tl["features"]:
        item = {"id": f["id"], "name": f["name"], "type": f["type"], "status": f["status"]}
        if f.get("message"): item["message"] = f["message"]
        if f.get("suppressed"): item["suppressed"] = True
        if not f.get("visible", True): item["hidden"] = True
        if f.get("refs_broken"): item["refs_broken"] = f["refs_broken"]
        if f.get("bodies"): item["bodies"] = f["bodies"]
        if detail != "summary":
            try:
                fj = d.feature(f["id"])
                item["params"] = compact_params(fj.get("params", {}))
                bad = [r for r in fj.get("refs", []) if r.get("state") not in ("ok",)]
                if bad: item["refs_problems"] = bad
            except B.CoreError as e:
                item["params_error"] = str(e)
            if f["type"] == "sketch":
                try:
                    st = sketch_text(d, f["id"])
                    if detail == "normal" and len(st["entities"]) > 60:
                        st["entities"] = st["entities"][:60] + [f"… ещё {len(st['entities']) - 60} (detail=full)"]
                        st["constraints"] = st["constraints"][:60]
                    item["sketch"] = st
                    item["profiles"] = profiles_brief(d.sketch_json("bs_doc_sketch_profiles_json", f["id"]))
                except B.CoreError as e:
                    item["sketch_error"] = str(e)
        feats.append(item)
    out["features"] = feats
    if d.core.has_3d:
        sc = d.scene()
        out["bodies"] = bodies_summary(sc)
        out["datums"] = [{"ref": x["ref"], "type": x["type"], "origin": [round(v, 3) for v in x["origin"]]}
                         for x in sc["datums"] if not x["origin_datum"]]
    u = d.undo_state() or {}
    out["undo"] = {"can_undo": u.get("can_undo"), "undo_label": u.get("undo_label"), "can_redo": u.get("can_redo")}
    return text_result(out)


@tool("render_model", "Картинка 3D-модели так, как её видно в приложении: тонированные тела (цвет по id), видимые рёбра, "
      "невидимые пунктиром, скетчи, опорные плоскости, оси X/Y/Z и габарит. labels=faces|edges|all подписывает "
      "грани F1../рёбра E1.. и возвращает их ссылки для операций. views — до 4 видов: iso, iso_back, iso_left, "
      "iso_bottom, front, back, left, right, top, bottom или {\"dir\":[x,y,z]}.",
      {"file": FILE, "views": {"type": "array", "items": {}}, "labels": {"type": "string", "enum": ["none", "bodies", "faces", "edges", "all"]},
       "hidden_edges": {"type": "boolean"}, "sketches": {"type": "boolean"},
       "highlight": {"type": "object", "description": "{\"faces\":[ref], \"edges\":[ref], \"bodies\":[id]} — подсветить красным"},
       "width": {"type": "integer"}, "height": {"type": "integer"}}, ["file"])
def t_render(a):
    if R is None:
        raise RuntimeError(RENDER_ERR)
    d = ST.doc(a["file"])
    if not d.core.has_3d:
        raise RuntimeError("3D-модуль ядра (OCCT) не загружен: доступны только скетчи (render_sketch)")
    d.wait_computed(120)
    sc = d.scene()
    views = a.get("views") or ["iso"]
    if not isinstance(views, list):
        views = [views]
    size = (int(a.get("width", 900)), int(a.get("height", 680)))
    imgs, legends = [], []
    for v in views[:4]:
        png, leg = R.render_model(sc, v, size, hidden=a.get("hidden_edges", True), labels=a.get("labels", "bodies"),
                                  sketches=a.get("sketches", True), highlight=a.get("highlight"),
                                  title=d.info().get("name", ""))
        imgs.append(png)
        legends.append(leg)
    errs = [f for f in status_summary(d) if f["status"] in ("error", "warning")]
    res = {"legend": legends if len(legends) > 1 else legends[0], "bodies": bodies_summary(sc)}
    if errs:
        res["problems"] = errs
    return text_result(res, imgs)


@tool("render_sketch", "Картинка скетча в его плоскости: кривые с id (#12), точки, размеры с именами параметров, "
      "заливка замкнутых областей (профилей), состояние (определён / степени свободы / конфликт). "
      "model_refs=true добавляет проекцию рёбер модели (фиолетовым).",
      {"file": FILE, "sketch_id": {"type": "integer"}, "labels": {"type": "string", "enum": ["none", "curves", "all"]},
       "model_refs": {"type": "boolean"}, "width": {"type": "integer"}, "height": {"type": "integer"}}, ["file", "sketch_id"])
def t_render_sketch(a):
    if R is None:
        raise RuntimeError(RENDER_ERR)
    d = ST.doc(a["file"])
    fid = int(a["sketch_id"])
    snap = d.sketch_snapshot(fid)
    curves = d.sketch_json("bs_doc_sketch_curves_json", fid) or []
    profiles = d.sketch_json("bs_doc_sketch_profiles_json", fid) or []
    dims = d.sketch_json("bs_doc_sketch_dimensions_json", fid) or []
    refs = None
    if a.get("model_refs") and d.core.has_3d:
        try:
            refs = d.sketch_json("bs_doc_sketch_refs_json", fid)
        except B.CoreError:
            refs = None
    name = next((f["name"] for f in d.timeline()["features"] if f["id"] == fid), f"#{fid}")
    png = R.render_sketch(snap, curves, profiles, dims, (int(a.get("width", 900)), int(a.get("height", 680))),
                          a.get("labels", "curves"), title=f"{name} (#{fid})", refs=refs)
    return text_result({"sketch": sketch_text(d, fid, snap, dims), "profiles": profiles_brief(profiles)}, [png])


@tool("list_geometry", "Грани, рёбра и вершины тел со ссылками для операций: тип грани, нормаль, площадь, центр; "
      "рёбра — тип (прямое/кривое), длина, концы. Фильтр body (id тела) и kinds.",
      {"file": FILE, "body": {"type": "integer"}, "kinds": {"type": "array", "items": {"type": "string", "enum": ["faces", "edges", "vertices"]}},
       "limit": {"type": "integer"}}, ["file"])
def t_geometry(a):
    d = ST.doc(a["file"])
    if not d.core.has_3d:
        raise RuntimeError("3D-модуль недоступен")
    d.wait_computed(120)
    sc = d.scene()
    kinds = set(a.get("kinds") or ["faces", "edges"])
    lim = int(a.get("limit", 300))
    out = []
    for b in sc["bodies"]:
        if a.get("body") and int(b["id"]) != int(a["body"]):
            continue
        item = {"body": b["ref"]}
        if "faces" in kinds:
            pos, idx, tf = b["positions"], b["indices"], b["tri_face"]
            acc = {}
            for t in range(len(tf)):
                f = tf[t]
                i0, i1, i2 = idx[3 * t] * 3, idx[3 * t + 1] * 3, idx[3 * t + 2] * 3
                c = [(pos[i0 + k] + pos[i1 + k] + pos[i2 + k]) / 3 for k in range(3)]
                ux, uy, uz = pos[i1] - pos[i0], pos[i1 + 1] - pos[i0 + 1], pos[i1 + 2] - pos[i0 + 2]
                vx, vy, vz = pos[i2] - pos[i0], pos[i2 + 1] - pos[i0 + 1], pos[i2 + 2] - pos[i0 + 2]
                ar = 0.5 * math.sqrt((uy * vz - uz * vy) ** 2 + (uz * vx - ux * vz) ** 2 + (ux * vy - uy * vx) ** 2)
                s_ = acc.setdefault(f, [0.0, 0.0, 0.0, 0.0])
                s_[0] += ar; s_[1] += c[0] * ar; s_[2] += c[1] * ar; s_[3] += c[2] * ar
            faces = []
            for f, ref in enumerate(b["face_refs"]):
                info = b["face_info"][f] if f < len(b["face_info"]) else {}
                s_ = acc.get(f, [0, 0, 0, 0])
                e = {"ref": ref, "type": info.get("type")}
                if info.get("normal"): e["normal"] = [round(x, 4) for x in info["normal"]]
                if info.get("area") is not None: e["area"] = round(info["area"], 3)
                if s_[0] > 0: e["center"] = [round(s_[k] / s_[0], 3) for k in (1, 2, 3)]
                for k in ("radius", "axis", "origin"):
                    if k in info and k != "origin":
                        e[k] = info[k]
                faces.append(e)
            item["faces"] = faces[:lim]
        if "edges" in kinds:
            ep, se = b["edge_positions"], b["seg_edge"]
            segs = {}
            for k in range(len(se)):
                segs.setdefault(se[k], []).append(ep[6 * k:6 * k + 6])
            edges = []
            for e_i, ref in enumerate(b["edge_refs"]):
                ss = segs.get(e_i, [])
                if not ss:
                    edges.append({"ref": ref})
                    continue
                L = sum(math.dist(q[:3], q[3:]) for q in ss)
                p0, p1 = ss[0][:3], ss[-1][3:]
                chord = math.dist(p0, p1)
                kind = "line" if len(ss) <= 2 and abs(chord - L) < 1e-4 * max(L, 1) else ("closed" if chord < 1e-6 * max(L, 1) else "curve")
                edges.append({"ref": ref, "kind": kind, "length": round(L, 3),
                              "from": [round(x, 3) for x in p0], "to": [round(x, 3) for x in p1]})
            item["edges"] = edges[:lim]
        if "vertices" in kinds:
            try:
                vs = d.core.call_json("bs_doc_body_vertices_json", d.h, B.i64(int(b["id"]))) or []
                item["vertices"] = [{"ref": v["ref"], "p": [round(x, 3) for x in v["p"]]} for v in vs][:lim]
            except B.CoreError as e:
                item["vertices_error"] = str(e)
        out.append(item)
    return text_result(out)


def _after_edit(d: B.Doc, fid=None, render=False, extra=None):
    ST.save(d)
    res = dict(extra or {})
    feats = status_summary(d)
    if fid is not None:
        me = next((f for f in feats if f["id"] == fid), None)
        if me:
            res["feature"] = me
    res["problems"] = [f for f in feats if f["status"] in ("error", "warning")] or None
    if res["problems"] is None:
        del res["problems"]
    imgs = []
    if d.core.has_3d:
        sc = d.scene()
        res["bodies"] = bodies_summary(sc)
        if render and R is not None:
            png, leg = R.render_model(sc, "iso", (800, 600), labels="bodies", title=d.info().get("name", ""))
            imgs.append(png)
    res["saved"] = d.path
    return text_result(res, imgs)


@tool("add_feature", "Добавить операцию в историю (после маркера отката): extrude, revolve, fillet, chamfer, shell, hole, "
      "boolean, primitive, plane, axis, point, move_body, pattern_*, mirror_body, sweep, loft, pipe, coil и др. "
      "(см. guide). Возвращает id, статус после пересчёта и тела. render=true — сразу картинка iso.",
      {"file": FILE, "type": {"type": "string"}, "params": OBJ, "name": {"type": "string"}, "render": {"type": "boolean"}},
      ["file", "type", "params"])
def t_add_feature(a):
    d = ST.doc(a["file"])
    o = B.i64()
    d.core.call("bs_feature_add", d.h, B.s(a["type"]), B.s(json.dumps(a.get("params") or {})), C.byref(o))
    if a.get("name"):
        d.core.call("bs_feature_rename", d.h, o, B.s(a["name"]))
    if a.get("hide_sketches", True) and a["type"] != "sketch":  # использованные скетчи не закрывают модель
        used = {int(m) for m in re.findall(r"sketch:(\d+)/region", json.dumps(a.get("params") or {}))}
        for sid in used:
            d.core.call("bs_feature_set_visible", d.h, B.i64(sid), 0)
    return _after_edit(d, o.value, a.get("render", False), {"id": o.value, "body_ref_if_new": f"body:{o.value}"})


@tool("update_feature", "Изменить параметры операции (частично: только переданные ключи).",
      {"file": FILE, "id": {"type": "integer"}, "params": OBJ, "render": {"type": "boolean"}}, ["file", "id", "params"])
def t_update_feature(a):
    d = ST.doc(a["file"])
    d.core.call("bs_feature_update", d.h, B.i64(int(a["id"])), B.s(json.dumps(a["params"])))
    return _after_edit(d, int(a["id"]), a.get("render", False))


@tool("feature_action", "Действие над операцией: delete, suppress, unsuppress, hide, show, rename (value=имя), "
      "move (value=новый индекс в истории), replace_ref (value={\"old\":ref,\"new\":ref}).",
      {"file": FILE, "id": {"type": "integer"}, "action": {"type": "string", "enum": ["delete", "suppress", "unsuppress", "hide", "show", "rename", "move", "replace_ref"]},
       "value": {}}, ["file", "id", "action"])
def t_feature_action(a):
    d = ST.doc(a["file"])
    fid, act, v = B.i64(int(a["id"])), a["action"], a.get("value")
    c = d.core
    if act == "delete": c.call("bs_feature_delete", d.h, fid)
    elif act == "suppress": c.call("bs_feature_suppress", d.h, fid, 1)
    elif act == "unsuppress": c.call("bs_feature_suppress", d.h, fid, 0)
    elif act == "hide": c.call("bs_feature_set_visible", d.h, fid, 0)
    elif act == "show": c.call("bs_feature_set_visible", d.h, fid, 1)
    elif act == "rename": c.call("bs_feature_rename", d.h, fid, B.s(v))
    elif act == "move": c.call("bs_feature_move", d.h, fid, int(v))
    elif act == "replace_ref":
        n = B.i32()
        c.call("bs_feature_replace_ref", d.h, fid, B.s(v["old"]), B.s(v.get("new") or ""), C.byref(n))
    return _after_edit(d, None if act == "delete" else int(a["id"]))


@tool("create_sketch", "Создать скетч на плоскости и сразу нарисовать его операциями ops (см. guide: line, rect, circle, "
      "arc, polygon, slot, constraint, dimension, fillet, mirror, pattern …). При ошибке скетч не создаётся. Возвращает id скетча, id созданных кривых, состояние решателя и профили "
      "(id областей для extrude/revolve). render=true — картинка скетча.",
      {"file": FILE, "plane": {"type": "string", "description": "origin/xy | origin/xz | origin/yz | face:... | feature:<id>"},
       "ops": {"type": "array", "items": OBJ}, "name": {"type": "string"}, "render": {"type": "boolean"}},
      ["file", "plane", "ops"])
def t_create_sketch(a):
    d = ST.doc(a["file"])
    c = d.core
    fid = B.i64()
    c.call("bs_feature_add", d.h, b"sketch", B.s(json.dumps({"plane": a["plane"]})), C.byref(fid))
    if a.get("name"):
        c.call("bs_feature_rename", d.h, fid, B.s(a["name"]))
    try:
        res = run_sketch_ops(d, fid.value, a.get("ops") or [], atomic=True)
    except Exception:
        c.lib.bs_feature_delete(d.h, fid)
        raise
    return _sketch_reply(d, fid.value, res, a.get("render", False))


def _sketch_reply(d, fid, res, render):
    ST.save(d)
    out = {"sketch_id": fid, **res, "saved": d.path}
    st = next((f for f in status_summary(d) if f["id"] == fid), None)
    if st and st["status"] != "ok":
        out["sketch_status"] = st
    probs = [f for f in status_summary(d) if f["status"] in ("error", "warning") and f["id"] != fid]
    if probs:
        out["problems_after"] = probs
    imgs = []
    if render and R is not None:
        snap = d.sketch_snapshot(fid)
        imgs.append(R.render_sketch(snap, d.sketch_json("bs_doc_sketch_curves_json", fid),
                                    d.sketch_json("bs_doc_sketch_profiles_json", fid),
                                    d.sketch_json("bs_doc_sketch_dimensions_json", fid), (900, 680), "curves",
                                    title=f"скетч #{fid}"))
    return text_result(out, imgs)


@tool("edit_sketch", "Изменить существующий скетч операциями ops (как в create_sketch; плюс set_dimension, delete, "
      "delete_constraints, construction, move_point, trim …). Атомарно: при ошибке ничего не меняется "
      "(atomic=false — пропускать неудачные операции).",
      {"file": FILE, "sketch_id": {"type": "integer"}, "ops": {"type": "array", "items": OBJ},
       "atomic": {"type": "boolean"}, "render": {"type": "boolean"}}, ["file", "sketch_id", "ops"])
def t_edit_sketch(a):
    d = ST.doc(a["file"])
    res = run_sketch_ops(d, int(a["sketch_id"]), a.get("ops") or [], atomic=a.get("atomic", True))
    return _sketch_reply(d, int(a["sketch_id"]), res, a.get("render", False))


@tool("set_parameter", "Создать или изменить параметр документа (name = expr), например width = \"80 mm\", "
      "angle = \"30 deg\", h = \"width/2\". Так же меняются размеры dN, созданные скетчем/операциями.",
      {"file": FILE, "name": {"type": "string"}, "expr": {"type": "string"}, "comment": {"type": "string"},
       "rename_to": {"type": "string"}}, ["file", "name"])
def t_set_param(a):
    d = ST.doc(a["file"])
    c = d.core
    pid = B.i64()
    r = c.lib.bs_param_find(d.h, B.s(a["name"]), C.byref(pid))
    if r == 0:
        if a.get("expr") is not None:
            c.call("bs_param_set_expr", d.h, pid, B.s(a["expr"]))
        if a.get("comment") is not None:
            c.call("bs_param_set_comment", d.h, pid, B.s(a["comment"]))
        if a.get("rename_to"):
            c.call("bs_param_rename", d.h, pid, B.s(a["rename_to"]))
        created = False
    else:
        if a.get("expr") is None:
            raise ValueError(f"параметра {a['name']} нет; для создания нужен expr")
        c.call("bs_param_add", d.h, B.s(a["name"]), B.s(a["expr"]), B.s(a.get("comment", "")), C.byref(pid))
        created = True
    p = next((x for x in d.params() if x["id"] == pid.value), {})
    return _after_edit(d, None, False, {"parameter": {"name": p.get("name"), "expr": p.get("expr"), "value": p.get("display")},
                                        "created": created})


@tool("delete_parameter", "Удалить пользовательский параметр. force=true — заменить его использования текущим значением.",
      {"file": FILE, "name": {"type": "string"}, "force": {"type": "boolean"}}, ["file", "name"])
def t_del_param(a):
    d = ST.doc(a["file"])
    pid = B.i64()
    d.core.call("bs_param_find", d.h, B.s(a["name"]), C.byref(pid))
    d.core.call("bs_param_delete", d.h, pid, 1 if a.get("force") else 0)
    return _after_edit(d)


@tool("undo", "Отменить (или повторить, redo=true) последние steps действий в модели.",
      {"file": FILE, "steps": {"type": "integer"}, "redo": {"type": "boolean"}}, ["file"])
def t_undo(a):
    d = ST.doc(a["file"])
    fn = "bs_doc_redo" if a.get("redo") else "bs_doc_undo"
    n = 0
    for _ in range(max(1, int(a.get("steps", 1)))):
        if getattr(d.core.lib, fn)(d.h) != 0:
            break
        n += 1
    return _after_edit(d, None, False, {"done_steps": n, "undo_state": d.undo_state()})


@tool("set_rollback", "Маркер отката: index последней активной операции (-1 = конец истории). Новые операции "
      "вставляются после маркера.", {"file": FILE, "index": {"type": "integer"}}, ["file", "index"])
def t_rollback(a):
    d = ST.doc(a["file"])
    d.core.call("bs_doc_set_rollback", d.h, int(a["index"]))
    return _after_edit(d)


@tool("notes", "Прочитать или записать заметки ИИ о замысле модели (хранятся в файле .bsk, видны в следующий раз). "
      "text не задан — прочитать; append=true — дописать.",
      {"file": FILE, "text": {"type": "string"}, "append": {"type": "boolean"}}, ["file"])
def t_notes(a):
    d = ST.doc(a["file"])
    cur = (d.get_entry(NOTES_ENTRY) or b"").decode("utf-8", "replace")
    if a.get("text") is None:
        return text_result(cur or "(заметок нет)")
    new = (cur.rstrip() + "\n\n" + a["text"]) if a.get("append") and cur else a["text"]
    d.set_entry(NOTES_ENTRY, new.encode())
    ST.save(d, thumb=False)
    return text_result({"saved": d.path, "notes_chars": len(new)})


@tool("save_as", "Сохранить копию модели в другой файл (например, для передачи пользователю).",
      {"file": FILE, "to": {"type": "string"}}, ["file", "to"])
def t_save_as(a):
    d = ST.doc(a["file"])
    to = ST.norm(a["to"])
    d.wait_computed(120)
    d.core.call("bs_doc_save", d.h, B.s(to))
    d.core.call("bs_doc_save", d.h, B.s(d.path))  # путь документа остаётся прежним
    return text_result({"saved_copy": to})


@tool("export_stl", "Экспорт видимых тел в STL (binary).", {"file": FILE, "to": {"type": "string"},
      "quality": {"type": "string", "enum": ["coarse", "normal", "fine"]}}, ["file", "to"])
def t_stl(a):
    d = ST.doc(a["file"])
    d.wait_computed(120)

    class Opts(C.Structure):
        _fields_ = [("binary", B.i32), ("quality", B.i32), ("lin", B.f64), ("ang", B.f64), ("units", B.i32), ("per_body", B.i32)]
    o = Opts(1, {"coarse": 0, "normal": 1, "fine": 2}.get(a.get("quality", "normal"), 1), 0, 0, 0, 0)
    to = os.path.abspath(os.path.expanduser(a["to"]))
    job = B.i64()
    before = os.path.getmtime(to) if os.path.exists(to) else None
    d.core.call("bs_export_stl", d.h, B.s(to), None, 0, C.byref(o), C.byref(job))
    end = time.time() + 300
    while time.time() < end:
        time.sleep(0.2)
        if os.path.exists(to) and os.path.getmtime(to) != before and os.path.getsize(to) > 84:
            time.sleep(0.3)
            break
    return text_result({"stl": to, "bytes": os.path.getsize(to) if os.path.exists(to) else 0})


@tool("close_model", "Закрыть модель в памяти сервера (файл уже сохранён). Нужно, если файл правили в приложении.",
      {"file": FILE}, ["file"])
def t_close(a):
    p = ST.norm(a["file"])
    d = ST.docs.pop(p, None)
    if d:
        d.close()
    return text_result({"closed": bool(d)})


# ---------------------------------------------------------------- dispatch
def call_tool(name: str, args: dict):
    t = next((t for t in TOOLS if t["name"] == name), None)
    if t is None:
        return text_result(f"нет инструмента {name}", is_error=True)
    try:
        return t["fn"](args or {})
    except B.CoreError as e:
        msg = str(e)
        if e.detail.get("items"):
            msg += "\nподробности: " + json.dumps(e.detail["items"], ensure_ascii=False)
        if e.detail.get("pos") is not None:
            msg += f"\nпозиция в выражении: {e.detail.get('pos')}"
        return text_result(msg, is_error=True)
    except Exception as e:
        tb = traceback.format_exc(limit=3) if os.environ.get("BLUESKETCH_MCP_DEBUG") else ""
        return text_result(f"{type(e).__name__}: {e}\n{tb}".strip(), is_error=True)


def tool_list():
    return [{k: v for k, v in t.items() if k != "fn"} for t in TOOLS]


def serve():
    import io
    # протокол — строго UTF-8 и \n (Windows по умолчанию дал бы cp1251 и \r\n)
    out = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", newline="\n")
    inp = io.TextIOWrapper(sys.stdin.buffer, encoding="utf-8")
    sys.stdout = sys.stderr  # всё лишнее — в stderr, stdout только для протокола

    def send(msg):
        out.write(json.dumps(msg, ensure_ascii=False) + "\n")
        out.flush()

    for line in inp:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error"}})
            continue
        mid, method, params = msg.get("id"), msg.get("method"), msg.get("params") or {}
        if mid is None:
            continue  # уведомления (initialized, cancelled) ответа не требуют
        try:
            if method == "initialize":
                result = {"protocolVersion": params.get("protocolVersion", "2025-06-18"),
                          "capabilities": {"tools": {"listChanged": False}},
                          "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
                          "instructions": "BlueSketch CAD: создавайте и правьте параметрические модели (.bsk). "
                                          "Начните с инструмента guide. После каждой правки проверяйте картинкой "
                                          "(render_model / render_sketch) и статусами операций."}
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": tool_list()}
            elif method == "tools/call":
                result = call_tool(params.get("name"), params.get("arguments") or {})
            elif method in ("resources/list", "prompts/list"):
                result = {method.split("/")[0]: []}
            else:
                send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"unknown method {method}"}})
                continue
            send({"jsonrpc": "2.0", "id": mid, "result": result})
        except Exception as e:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32603, "message": str(e)}})


def cli(argv):
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except (AttributeError, ValueError):
        pass
    if argv[0] == "--list":
        for t in TOOLS:
            print(f"{t['name']}: {t['description']}\n")
        return 0
    if argv[0] == "--call":
        name = argv[1]
        args = json.loads(argv[2]) if len(argv) > 2 and not argv[2].startswith("--") else {}
        out_png = argv[argv.index("--out") + 1] if "--out" in argv else None
        res = call_tool(name, args)
        n = 0
        for c in res["content"]:
            if c["type"] == "text":
                print(c["text"])
            elif c["type"] == "image":
                path = out_png or f"{name}.png"
                if n:
                    root, ext = os.path.splitext(path)
                    path = f"{root}_{n}{ext}"
                Path(path).write_bytes(base64.b64decode(c["data"]))
                print(f"[картинка: {path}]")
                n += 1
        return 1 if res.get("isError") else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    if len(sys.argv) > 1:
        sys.exit(cli(sys.argv[1:]))
    serve()
