"""ctypes-обвязка C API ядра BlueSketch (core/include/bluesketch.h).

Без зависимостей, кроме стандартной библиотеки. Библиотека ищется так:
  1. переменная окружения BLUESKETCH_LIB (полный путь к bluesketch.dll / libbluesketch.so);
  2. рядом с этим файлом: ./lib/;
  3. в дереве проекта: ../build-core-win/Release, ../core/build, ../core/build/Release.
OCCT (3D): BLUESKETCH_OCCT_DIR или ../core/third_party/occt/<платформа>[/lib|/bin].
"""
from __future__ import annotations

import ctypes as C
import json
import os
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
IS_WIN = sys.platform.startswith("win")

i32, i64, u32, u64, f64, f32 = C.c_int32, C.c_int64, C.c_uint32, C.c_uint64, C.c_double, C.c_float
vp, cp = C.c_void_p, C.c_char_p
P = C.POINTER

STATUS = {
    0: "OK", -1: "INVALID_ARG", -2: "NOT_FOUND", -3: "PARSE", -4: "UNITS", -5: "CYCLE",
    -6: "FORWARD_REF", -7: "NAME_TAKEN", -8: "IN_USE", -9: "OVERCONSTRAINED", -10: "REDUNDANT",
    -11: "SOLVE_FAILED", -12: "DEPENDENCY", -13: "IO", -14: "FORMAT", -15: "READ_ONLY",
    -16: "NO_3D", -17: "BUSY", -18: "CANCELLED", -19: "STATE", -100: "INTERNAL",
}

ENTITY_TYPES = {1: "point", 2: "line", 3: "circle", 4: "arc", 5: "ellipse", 6: "spline", 7: "ellipse_arc"}
CONSTRAINT_TYPES = {
    "coincident": 1, "horizontal": 2, "vertical": 3, "parallel": 4, "perpendicular": 5,
    "tangent": 6, "equal": 7, "concentric": 8, "midpoint": 9, "symmetric": 10,
    "collinear": 11, "point_on_curve": 12, "fix": 13, "smooth": 14, "ellipse_axis": 15,
    "distance": 100, "distance_x": 101, "distance_y": 102, "radius": 103, "diameter": 104,
    "angle": 105,
}
CONSTRAINT_NAMES = {v: k for k, v in CONSTRAINT_TYPES.items()}
SOLVE_STATUS = {0: "fully_constrained", 1: "under_constrained", 2: "conflict", 3: "failed"}

SKE_CONSTRUCTION, SKE_FULLY, SKE_EXTERNAL, SKE_CONFLICT = 1, 2, 4, 8
SKE_FIXED, SKE_DEPENDENT, SKE_MERGED, SKE_BROKEN = 16, 32, 64, 128
SKC_DRIVING, SKC_CONFLICT, SKC_REDUNDANT, SKC_FORMULA, SKC_AUTO, SKC_PATTERN = 1, 2, 4, 8, 16, 32


class CoreError(Exception):
    def __init__(self, code: int, where: str, detail: dict | None = None):
        self.code = code
        self.detail = detail or {}
        msg = self.detail.get("message") or STATUS.get(code, str(code))
        super().__init__(f"{where}: {STATUS.get(code, code)}: {msg}")


# ---------------------------------------------------------------- structs
class SkEntity(C.Structure):
    _fields_ = [("id", i64), ("type", i32), ("flags", u32), ("pts", i64 * 3), ("g", f64 * 6)]


class SkConstraint(C.Structure):
    _fields_ = [("id", i64), ("type", i32), ("flags", u32), ("refs", i64 * 4), ("nrefs", i32),
                ("_pad", i32), ("value", f64), ("label_x", f64), ("label_y", f64), ("param_id", i64)]


class SkSnapshot(C.Structure):
    _fields_ = [("revision", u64), ("solve_status", i32), ("dof", i32), ("n_entities", i32),
                ("n_constraints", i32), ("entities", P(SkEntity)), ("constraints", P(SkConstraint)),
                ("solve_ms", f64)]


class BodyMesh(C.Structure):
    _fields_ = [("body_id", i64), ("flags", u32), ("color_rgba", u32),
                ("positions", P(f32)), ("normals", P(f32)), ("indices", P(u32)), ("tri_face", P(i32)),
                ("edge_positions", P(f32)), ("seg_edge", P(i32)),
                ("n_vertices", i32), ("n_triangles", i32), ("n_faces", i32),
                ("n_edge_segments", i32), ("n_edges", i32), ("_pad", i32), ("bbox", f64 * 6)]


class Datum(C.Structure):
    _fields_ = [("feature_id", i64), ("type", i32), ("flags", u32), ("origin", f64 * 3),
                ("dir1", f64 * 3), ("dir2", f64 * 3), ("size", f64)]


class SketchWire(C.Structure):
    _fields_ = [("feature_id", i64), ("flags", u32), ("n_segments", i32), ("positions", P(f32)),
                ("seg_kind", P(C.c_uint8))]


class Value(C.Structure):
    _fields_ = [("value", f64), ("dim", i32), ("_pad", i32)]


# ---------------------------------------------------------------- loading
def _candidates() -> list[Path]:
    env = os.environ.get("BLUESKETCH_LIB")
    if env:
        return [Path(env)]
    name = "bluesketch.dll" if IS_WIN else ("libbluesketch.dylib" if sys.platform == "darwin" else "libbluesketch.so")
    dirs = [HERE / "lib", ROOT / "build-core-win" / "Release", ROOT / "core" / "build" / "Release",
            ROOT / "core" / "build", HERE / "build"]
    return [d / name for d in dirs]


def _occt_dirs() -> list[Path]:
    env = os.environ.get("BLUESKETCH_OCCT_DIR")
    if env:
        return [Path(p) for p in env.split(os.pathsep) if p]
    plat = "windows-x64" if IS_WIN else "linux-x64"
    base = ROOT / "core" / "third_party" / "occt" / plat
    return [base, base / "bin", base / "lib", HERE / "lib"]


_SIGS = {
    "bs_api_version": (i32, []),
    "bs_init": (i32, [cp]),
    "bs_last_error_json": (cp, []),
    "bs_free": (None, [vp]),
    "bs_has_3d": (i32, []),
    "bs_doc_new": (vp, [cp]),
    "bs_doc_close": (None, [vp]),
    "bs_doc_revision": (u64, [vp]),
    "bs_doc_open": (i32, [cp, P(vp), P(u32)]),
    "bs_doc_save": (i32, [vp, cp]),
    "bs_doc_is_dirty": (i32, [vp]),
    "bs_doc_set_thumbnail_png": (i32, [vp, P(C.c_uint8), C.c_size_t]),
    "bs_doc_set_entry": (i32, [vp, cp, P(C.c_uint8), C.c_size_t]),
    "bs_doc_get_entry": (i32, [vp, cp, P(P(C.c_uint8)), P(C.c_size_t)]),
    "bs_doc_info_json": (i32, [vp, P(vp)]),
    "bs_doc_set_info_json": (i32, [vp, cp]),
    "bs_file_peek_json": (i32, [cp, P(vp)]),
    "bs_doc_undo": (i32, [vp]),
    "bs_doc_redo": (i32, [vp]),
    "bs_doc_undo_state_json": (i32, [vp, P(vp)]),
    "bs_doc_begin_group": (i32, [vp, cp]),
    "bs_doc_end_group": (i32, [vp]),
    "bs_doc_timeline_json": (i32, [vp, P(vp)]),
    "bs_doc_set_rollback": (i32, [vp, i32]),
    "bs_feature_add": (i32, [vp, cp, cp, P(i64)]),
    "bs_feature_update": (i32, [vp, i64, cp]),
    "bs_feature_get_json": (i32, [vp, i64, P(vp)]),
    "bs_feature_delete": (i32, [vp, i64]),
    "bs_feature_rename": (i32, [vp, i64, cp]),
    "bs_feature_suppress": (i32, [vp, i64, i32]),
    "bs_feature_set_visible": (i32, [vp, i64, i32]),
    "bs_feature_refs_json": (i32, [vp, i64, P(vp)]),
    "bs_feature_replace_ref": (i32, [vp, i64, cp, cp, P(i32)]),
    "bs_feature_move": (i32, [vp, i64, i32]),
    "bs_params_json": (i32, [vp, P(vp)]),
    "bs_param_add": (i32, [vp, cp, cp, cp, P(i64)]),
    "bs_param_set_expr": (i32, [vp, i64, cp]),
    "bs_param_rename": (i32, [vp, i64, cp]),
    "bs_param_set_comment": (i32, [vp, i64, cp]),
    "bs_param_delete": (i32, [vp, i64, i32]),
    "bs_param_find": (i32, [vp, cp, P(i64)]),
    "bs_expr_eval": (i32, [vp, cp, i64, i32, P(Value)]),
    "bs_sketch_open": (i32, [vp, i64, P(vp)]),
    "bs_sketch_close": (i32, [vp, i32]),
    "bs_sketch_plane": (i32, [vp, f64 * 12]),
    "bs_sk_add_point": (i32, [vp, f64, f64, P(i64)]),
    "bs_sk_add_line": (i32, [vp, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_circle": (i32, [vp, f64, f64, f64, P(i64)]),
    "bs_sk_add_arc": (i32, [vp, f64, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_arc_3pt": (i32, [vp, f64, f64, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_ellipse": (i32, [vp, f64, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_spline": (i32, [vp, P(f64), i32, i32, P(vp)]),
    "bs_sk_add_rect": (i32, [vp, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_rect_center": (i32, [vp, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_rect_3pt": (i32, [vp, f64, f64, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_polygon": (i32, [vp, f64, f64, f64, f64, i32, i32, P(i64)]),
    "bs_sk_add_slot": (i32, [vp, f64, f64, f64, f64, f64, P(i64)]),
    "bs_sk_add_arc_slot": (i32, [vp, f64, f64, f64, f64, f64, f64, P(i64)]),
    "bs_sk_mirror": (i32, [vp, P(i64), i32, i64, P(vp)]),
    "bs_sk_pattern": (i32, [vp, P(i64), i32, i32, cp, P(vp)]),
    "bs_sk_trim": (i32, [vp, i64, f64, f64, P(vp)]),
    "bs_sk_extend": (i32, [vp, i64, f64, f64, P(vp)]),
    "bs_sk_fillet_corner": (i32, [vp, i64, i64, f64, P(vp)]),
    "bs_sk_chamfer_corner": (i32, [vp, i64, i64, f64, f64, P(vp)]),
    "bs_sk_offset": (i32, [vp, P(i64), i32, f64, f64, f64, P(vp)]),
    "bs_sk_transform": (i32, [vp, P(i64), i32, f64, f64, f64, f64, f64, f64, i32, P(vp)]),
    "bs_sk_project_edges": (i32, [vp, cp, P(vp)]),
    "bs_sk_delete": (i32, [vp, P(i64), i32]),
    "bs_sk_set_construction": (i32, [vp, P(i64), i32, i32]),
    "bs_sk_add_constraint": (i32, [vp, i32, P(i64), i32, P(i64)]),
    "bs_sk_add_dimension": (i32, [vp, i32, P(i64), i32, cp, i32, f64, f64, P(i64)]),
    "bs_sk_set_dimension_expr": (i32, [vp, i64, cp]),
    "bs_sk_set_dimension_driving": (i32, [vp, i64, i32]),
    "bs_sk_delete_constraints": (i32, [vp, P(i64), i32]),
    "bs_sk_drag_begin": (i32, [vp, P(i64), i32, f64, f64]),
    "bs_sk_drag_move": (i32, [vp, f64, f64]),
    "bs_sk_drag_end": (i32, [vp, i32]),
    "bs_sk_snapshot_get": (P(SkSnapshot), [vp]),
    "bs_sk_curves_json": (i32, [vp, P(vp)]),
    "bs_sk_profiles_json": (i32, [vp, P(vp)]),
    "bs_sk_dimensions_json": (i32, [vp, P(vp)]),
    "bs_doc_sketch_snapshot": (i32, [vp, i64, P(P(SkSnapshot))]),
    "bs_sk_snapshot_free": (None, [P(SkSnapshot)]),
    "bs_doc_sketch_dimensions_json": (i32, [vp, i64, P(vp)]),
    "bs_doc_sketch_plane": (i32, [vp, i64, f64 * 12]),
    "bs_doc_sketch_curves_json": (i32, [vp, i64, P(vp)]),
    "bs_doc_sketch_profiles_json": (i32, [vp, i64, P(vp)]),
    "bs_doc_sketch_refs_json": (i32, [vp, i64, P(vp)]),
    "bs_doc_body_vertices_json": (i32, [vp, i64, P(vp)]),
    "bs_scene_acquire": (vp, [vp]),
    "bs_scene_release": (None, [vp]),
    "bs_scene_body_count": (i32, [vp]),
    "bs_scene_body": (i32, [vp, i32, P(BodyMesh)]),
    "bs_scene_body_ref": (cp, [vp, i32]),
    "bs_scene_face_ref": (cp, [vp, i32, i32]),
    "bs_scene_edge_ref": (cp, [vp, i32, i32]),
    "bs_scene_face_info_json": (i32, [vp, i32, i32, P(vp)]),
    "bs_scene_datum_count": (i32, [vp]),
    "bs_scene_datum": (i32, [vp, i32, P(Datum)]),
    "bs_scene_datum_ref": (cp, [vp, i32]),
    "bs_scene_sketch_count": (i32, [vp]),
    "bs_scene_sketch": (i32, [vp, i32, P(SketchWire)]),
    "bs_view_project": (i32, [vp, cp, P(vp)]),
    "bs_export_stl": (i32, [vp, cp, P(i64), i32, vp, P(i64)]),
}


class Core:
    def __init__(self):
        self.lib = None
        self.path = None
        errors = []
        for cand in _candidates():
            if not cand.exists():
                errors.append(f"{cand}: нет файла")
                continue
            try:
                self._prepare_occt(cand.parent)
                self.lib = C.CDLL(str(cand))
                self.path = cand
                break
            except OSError as e:
                errors.append(f"{cand}: {e}")
        if self.lib is None:
            raise RuntimeError("Ядро BlueSketch не найдено. Задайте BLUESKETCH_LIB. Пробовал:\n  " + "\n  ".join(errors))
        for name, (res, args) in _SIGS.items():
            fn = getattr(self.lib, name, None)
            if fn is None:
                continue  # старое ядро без этой функции
            fn.restype = res
            fn.argtypes = args
        cache = Path(os.environ.get("BLUESKETCH_CACHE", Path.home() / ".bluesketch-mcp" / "cache"))
        cache.mkdir(parents=True, exist_ok=True)
        self.lib.bs_init(json.dumps({"cache_dir": str(cache), "log_level": "warn"}).encode())
        self.api_version = self.lib.bs_api_version()
        self.has_3d = bool(self.lib.bs_has_3d())

    @staticmethod
    def _prepare_occt(lib_dir: Path):
        dirs = [lib_dir] + [d for d in _occt_dirs() if d.is_dir()]
        if IS_WIN:
            os.environ["PATH"] = os.pathsep.join(str(d) for d in dirs) + os.pathsep + os.environ.get("PATH", "")
            for d in dirs:
                try:
                    os.add_dll_directory(str(d))
                except (OSError, AttributeError):
                    pass
        else:
            pg = lib_dir / "libplanegcs.so"
            if pg.exists():
                try:
                    C.CDLL(str(pg), mode=C.RTLD_GLOBAL)
                except OSError:
                    pass
            # bs_occt грузится dlopen'ом изнутри ядра: заранее подгружаем TK*.so глобально,
            # тогда LD_LIBRARY_PATH не нужен.
            order = ["TKernel", "TKMath", "TKG2d", "TKG3d", "TKGeomBase", "TKBRep", "TKGeomAlgo",
                     "TKTopAlgo", "TKPrim", "TKBO", "TKShHealing", "TKBool", "TKFillet", "TKOffset",
                     "TKMesh", "TKHLR"]
            for d in dirs:
                if not (d / "libTKernel.so").exists() and not list(d.glob("libTKernel.so*")):
                    continue
                for n in order:
                    hits = sorted(d.glob(f"lib{n}.so*"))
                    if hits:
                        try:
                            C.CDLL(str(hits[0]), mode=C.RTLD_GLOBAL)
                        except OSError:
                            pass
                break

    # ------------------------------------------------------------ helpers
    def err(self, code: int, where: str):
        if code >= 0:
            return code
        raw = self.lib.bs_last_error_json()
        detail = {}
        if raw:
            try:
                detail = json.loads(raw.decode("utf-8"))
            except ValueError:
                detail = {"message": raw.decode("utf-8", "replace")}
        raise CoreError(code, where, detail)

    def call(self, name: str, *args):
        return self.err(getattr(self.lib, name)(*args), name)

    def call_json(self, name: str, *args):
        out = vp()
        self.err(getattr(self.lib, name)(*args, C.byref(out)), name)
        if not out.value:
            return None
        try:
            s = C.string_at(out.value).decode("utf-8")
        finally:
            self.lib.bs_free(out)
        return json.loads(s) if s else None


def s(x) -> bytes | None:
    return None if x is None else str(x).encode("utf-8")


def ids_arr(ids):
    ids = [int(i) for i in ids]
    return (i64 * max(1, len(ids)))(*ids), len(ids)


class Doc:
    """Открытый документ .bsk."""

    def __init__(self, core: Core, handle, path: str | None, flags: int = 0):
        self.core, self.h, self.path, self.flags = core, handle, path, flags

    @classmethod
    def new(cls, core: Core, name: str, units: str = "mm"):
        h = core.lib.bs_doc_new(s(json.dumps({"name": name, "units": units})))
        if not h:
            core.err(-100, "bs_doc_new")
        return cls(core, h, None)

    @classmethod
    def open(cls, core: Core, path: str):
        h, fl = vp(), u32()
        core.call("bs_doc_open", s(path), C.byref(h), C.byref(fl))
        return cls(core, h.value, path, fl.value)

    def close(self):
        if self.h:
            self.core.lib.bs_doc_close(self.h)
            self.h = None

    def save(self, path: str | None = None):
        path = path or self.path
        self.core.call("bs_doc_save", self.h, s(path))
        self.path = path

    # ------------------------------------------------------------ info
    def info(self):
        return self.core.call_json("bs_doc_info_json", self.h)

    def set_info(self, patch: dict):
        self.core.call("bs_doc_set_info_json", self.h, s(json.dumps(patch)))

    def timeline(self):
        return self.core.call_json("bs_doc_timeline_json", self.h)

    def params(self):
        return self.core.call_json("bs_params_json", self.h) or []

    def feature(self, fid: int):
        return self.core.call_json("bs_feature_get_json", self.h, i64(fid))

    def feature_refs(self, fid: int):
        return self.core.call_json("bs_feature_refs_json", self.h, i64(fid)) or []

    def undo_state(self):
        return self.core.call_json("bs_doc_undo_state_json", self.h)

    def wait_computed(self, timeout: float = 120.0) -> bool:
        end = time.time() + timeout
        while time.time() < end:
            tl = self.timeline()
            busy = tl.get("computed_revision", 0) < tl.get("revision", 0) or tl.get("computing") or any(
                f.get("status") in ("dirty", "computing") for f in tl.get("features", []))
            if not busy:
                return True
            time.sleep(0.05)
        return False

    # ------------------------------------------------------------ entries
    def get_entry(self, name: str) -> bytes | None:
        data, n = P(C.c_uint8)(), C.c_size_t()
        r = self.core.lib.bs_doc_get_entry(self.h, s(name), C.byref(data), C.byref(n))
        if r == -2:
            return None
        self.core.err(r, "bs_doc_get_entry")
        try:
            return C.string_at(data, n.value)
        finally:
            self.core.lib.bs_free(data)

    def set_entry(self, name: str, data: bytes | None):
        if data is None:
            self.core.call("bs_doc_set_entry", self.h, s(name), None, 0)
        else:
            buf = (C.c_uint8 * len(data)).from_buffer_copy(data)
            self.core.call("bs_doc_set_entry", self.h, s(name), buf, len(data))

    def set_thumbnail(self, png: bytes):
        buf = (C.c_uint8 * len(png)).from_buffer_copy(png)
        self.core.call("bs_doc_set_thumbnail_png", self.h, buf, len(png))

    # ------------------------------------------------------------ sketch (read-only)
    def sketch_snapshot(self, fid: int) -> dict:
        ptr = P(SkSnapshot)()
        self.core.call("bs_doc_sketch_snapshot", self.h, i64(fid), C.byref(ptr))
        try:
            return snapshot_to_dict(ptr.contents)
        finally:
            self.core.lib.bs_sk_snapshot_free(ptr)

    def sketch_plane(self, fid: int):
        m = (f64 * 12)()
        self.core.call("bs_doc_sketch_plane", self.h, i64(fid), m)
        return list(m)

    def sketch_json(self, name: str, fid: int):
        return self.core.call_json(name, self.h, i64(fid))

    # ------------------------------------------------------------ scene
    def scene(self) -> dict:
        """Снимок сцены, скопированный в Python (меши — массивы float)."""
        lib = self.core.lib
        sc = lib.bs_scene_acquire(self.h)
        out = {"bodies": [], "datums": [], "sketches": []}
        if not sc:
            return out
        try:
            for i in range(lib.bs_scene_body_count(sc)):
                m = BodyMesh()
                if lib.bs_scene_body(sc, i, C.byref(m)) != 0:
                    continue
                nv, nt, ns = m.n_vertices, m.n_triangles, m.n_edge_segments
                b = {
                    "index": i, "id": m.body_id, "flags": m.flags, "color": m.color_rgba,
                    "ref": (lib.bs_scene_body_ref(sc, i) or b"").decode(),
                    "bbox": list(m.bbox), "n_faces": m.n_faces, "n_edges": m.n_edges,
                    "positions": _copy(m.positions, nv * 3, f32),
                    "normals": _copy(m.normals, nv * 3, f32),
                    "indices": _copy(m.indices, nt * 3, u32),
                    "tri_face": _copy(m.tri_face, nt, i32),
                    "edge_positions": _copy(m.edge_positions, ns * 6, f32),
                    "seg_edge": _copy(m.seg_edge, ns, i32),
                }
                b["face_refs"] = [(lib.bs_scene_face_ref(sc, i, f) or b"").decode() for f in range(m.n_faces)]
                b["edge_refs"] = [(lib.bs_scene_edge_ref(sc, i, e) or b"").decode() for e in range(m.n_edges)]
                b["face_info"] = []
                for f in range(m.n_faces):
                    try:
                        b["face_info"].append(self.core.call_json("bs_scene_face_info_json", sc, i, f) or {})
                    except CoreError:
                        b["face_info"].append({})
                out["bodies"].append(b)
            for i in range(lib.bs_scene_datum_count(sc)):
                d = Datum()
                if lib.bs_scene_datum(sc, i, C.byref(d)) != 0:
                    continue
                out["datums"].append({
                    "feature_id": d.feature_id, "type": {1: "plane", 2: "axis", 3: "point"}.get(d.type, d.type),
                    "visible": bool(d.flags & 1), "origin_datum": bool(d.flags & 2),
                    "origin": list(d.origin), "dir1": list(d.dir1), "dir2": list(d.dir2), "size": d.size,
                    "ref": (lib.bs_scene_datum_ref(sc, i) or b"").decode()})
            for i in range(lib.bs_scene_sketch_count(sc)):
                w = SketchWire()
                if lib.bs_scene_sketch(sc, i, C.byref(w)) != 0:
                    continue
                out["sketches"].append({
                    "feature_id": w.feature_id, "visible": bool(w.flags & 1),
                    "positions": _copy(w.positions, w.n_segments * 6, f32),
                    "kinds": _copy(w.seg_kind, w.n_segments, C.c_uint8)})
        finally:
            lib.bs_scene_release(sc)
        return out


def _copy(ptr, n, ctype):
    if not ptr or n <= 0:
        return []
    return list(C.cast(ptr, P(ctype * n)).contents)


def snapshot_to_dict(sn: SkSnapshot) -> dict:
    ents, cons = [], []
    for k in range(sn.n_entities):
        e = sn.entities[k]
        ents.append({"id": e.id, "type": ENTITY_TYPES.get(e.type, e.type), "flags": e.flags,
                     "pts": list(e.pts), "g": list(e.g)})
    for k in range(sn.n_constraints):
        c = sn.constraints[k]
        cons.append({"id": c.id, "type": CONSTRAINT_NAMES.get(c.type, c.type), "flags": c.flags,
                     "refs": list(c.refs[:c.nrefs]), "value": c.value, "label": [c.label_x, c.label_y],
                     "param_id": c.param_id})
    return {"revision": sn.revision, "solve_status": SOLVE_STATUS.get(sn.solve_status, sn.solve_status),
            "dof": sn.dof, "entities": ents, "constraints": cons}


class Sketch:
    """Открытая сессия редактирования скетча."""

    def __init__(self, doc: Doc, fid: int):
        self.doc, self.core, self.fid = doc, doc.core, fid
        h = vp()
        self.core.call("bs_sketch_open", doc.h, i64(fid), C.byref(h))
        self.h = h.value

    def close(self, commit: bool = True):
        if self.h:
            self.core.call("bs_sketch_close", self.h, 1 if commit else 0)
            self.h = None

    def snapshot(self) -> dict:
        return snapshot_to_dict(self.core.lib.bs_sk_snapshot_get(self.h).contents)

    def json(self, name: str):
        return self.core.call_json(name, self.h)

    def call(self, name, *args):
        return self.core.call(name, self.h, *args)

    def call_json(self, name, *args):
        return self.core.call_json(name, self.h, *args)
