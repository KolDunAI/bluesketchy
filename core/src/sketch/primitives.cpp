// Composite sketch tools: polygon, slots, mirror, patterns, chain selection.
#include <algorithm>
#include <cmath>
#include <deque>

#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = 2 * kPi;

bool finiteAll(std::initializer_list<double> v) {
  for (double d : v)
    if (!std::isfinite(d)) return false;
  return true;
}
double normA(double a) {
  a = std::fmod(a, kTwoPi);
  if (a < 0) a += kTwoPi;
  return a;
}
}  // namespace

// ------------------------------------------------------------------ raw builders

int64_t Sketch::addLineRaw(double x1, double y1, double x2, double y2, bool construction) {
  Entity e;
  e.id = newId();
  e.type = Line;
  e.construction = construction;
  e.pts[0] = addPointRaw(x1, y1, e.id);
  e.pts[1] = addPointRaw(x2, y2, e.id);
  ents_[e.id] = e;
  return e.id;
}

int64_t Sketch::addArcRaw(double cx, double cy, double r, double a0, double a1, bool construction) {
  a0 = normA(a0);
  a1 = normA(a1);
  if (a1 <= a0) a1 += kTwoPi;
  Entity e;
  e.id = newId();
  e.type = Arc;
  e.construction = construction;
  e.r = r;
  e.a0 = a0;
  e.a1 = a1;
  e.pts[0] = addPointRaw(cx, cy, e.id);
  e.pts[1] = addPointRaw(cx + r * std::cos(a0), cy + r * std::sin(a0), e.id);
  e.pts[2] = addPointRaw(cx + r * std::cos(a1), cy + r * std::sin(a1), e.id);
  ents_[e.id] = e;
  return e.id;
}

int64_t Sketch::addCircleRaw(double cx, double cy, double r, bool construction) {
  Entity e;
  e.id = newId();
  e.type = Circle;
  e.construction = construction;
  e.r = r;
  e.pts[0] = addPointRaw(cx, cy, e.id);
  ents_[e.id] = e;
  return e.id;
}

int64_t Sketch::addConsRaw(int32_t type, std::initializer_list<int64_t> refs) {
  Constraint c;
  c.id = newId();
  c.type = type;
  for (int64_t r : refs) c.refs[c.nrefs++] = r;
  initOrientation(c);
  cons_[c.id] = c;
  return c.id;
}

// ------------------------------------------------------------------ polygon

Status Sketch::addPolygon(double cx, double cy, double vx, double vy, int n, bool inscribed,
                          std::vector<int64_t>* out) {
  if (!finiteAll({cx, cy, vx, vy})) return Status::Err(BS_ERR_INVALID_ARG, "Некорректные координаты");
  if (n < 3 || n > 64) return Status::Err(BS_ERR_INVALID_ARG, "Число сторон должно быть от 3 до 64");
  double d = std::hypot(vx - cx, vy - cy);
  if (d < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Многоугольник нулевого размера");
  double th0 = std::atan2(vy - cy, vx - cx);
  double R = d;
  if (!inscribed) {  // (vx,vy) is the midpoint of the first side
    R = d / std::cos(kPi / n);
    th0 -= kPi / n;
  }
  pushUndo();
  std::vector<int64_t> lines;
  for (int k = 0; k < n; ++k) {
    double a = th0 + kTwoPi * k / n, b = th0 + kTwoPi * (k + 1) / n;
    lines.push_back(addLineRaw(cx + R * std::cos(a), cy + R * std::sin(a), cx + R * std::cos(b), cy + R * std::sin(b)));
  }
  int64_t circ = addCircleRaw(cx, cy, inscribed ? R : d, true);
  for (int k = 0; k < n; ++k) {
    addConsRaw(BS_SKC_COINCIDENT, {ents_[lines[k]].pts[1], ents_[lines[(k + 1) % n]].pts[0]});
    if (inscribed) addConsRaw(BS_SKC_POINT_ON_CURVE, {ents_[lines[k]].pts[0], circ});
    else addConsRaw(BS_SKC_TANGENT, {lines[k], circ});
    if (k > 0) addConsRaw(BS_SKC_EQUAL, {lines[0], lines[k]});
  }
  solve();
  *out = lines;
  out->push_back(circ);
  return Status::Ok();
}

// ------------------------------------------------------------------ slots

Status Sketch::addSlot(double x1, double y1, double x2, double y2, double width, int64_t out[5]) {
  if (!finiteAll({x1, y1, x2, y2, width})) return Status::Err(BS_ERR_INVALID_ARG, "Некорректные координаты");
  double L = std::hypot(x2 - x1, y2 - y1);
  if (L < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Центры паза совпадают");
  if (width <= 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Ширина паза должна быть больше нуля");
  double r = width / 2, ux = (x2 - x1) / L, uy = (y2 - y1) / L, nx = -uy, ny = ux;
  double an = std::atan2(ny, nx);  // direction of +normal
  pushUndo();
  int64_t cl = addLineRaw(x1, y1, x2, y2, true);
  int64_t la = addLineRaw(x1 - nx * r, y1 - ny * r, x2 - nx * r, y2 - ny * r);
  int64_t arcB = addArcRaw(x2, y2, r, an + kPi, an + kTwoPi);  // from -n through +u to +n
  int64_t lb = addLineRaw(x2 + nx * r, y2 + ny * r, x1 + nx * r, y1 + ny * r);
  int64_t arcA = addArcRaw(x1, y1, r, an, an + kPi);  // from +n through -u to -n
  const Entity &A = ents_[la], &B = ents_[arcB], &C = ents_[lb], &D = ents_[arcA], &M = ents_[cl];
  addConsRaw(BS_SKC_COINCIDENT, {B.pts[0], M.pts[1]});
  addConsRaw(BS_SKC_COINCIDENT, {D.pts[0], M.pts[0]});
  addConsRaw(BS_SKC_COINCIDENT, {A.pts[1], B.pts[1]});
  addConsRaw(BS_SKC_COINCIDENT, {B.pts[2], C.pts[0]});
  addConsRaw(BS_SKC_COINCIDENT, {C.pts[1], D.pts[1]});
  addConsRaw(BS_SKC_COINCIDENT, {D.pts[2], A.pts[0]});
  addConsRaw(BS_SKC_TANGENT, {la, arcB});
  addConsRaw(BS_SKC_TANGENT, {lb, arcB});
  addConsRaw(BS_SKC_TANGENT, {lb, arcA});
  addConsRaw(BS_SKC_TANGENT, {la, arcA});
  addConsRaw(BS_SKC_EQUAL, {arcA, arcB});
  solve();
  out[0] = la;
  out[1] = arcB;
  out[2] = lb;
  out[3] = arcA;
  out[4] = cl;
  return Status::Ok();
}

Status Sketch::addArcSlot(double cx, double cy, double r, double a0, double a1, double width, int64_t out[5]) {
  if (!finiteAll({cx, cy, r, a0, a1, width})) return Status::Err(BS_ERR_INVALID_ARG, "Некорректные координаты");
  double h = width / 2;
  if (width <= 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Ширина паза должна быть больше нуля");
  if (r - h <= 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Ширина паза должна быть меньше двух радиусов");
  a0 = normA(a0);
  a1 = normA(a1);
  if (a1 <= a0) a1 += kTwoPi;
  if (a1 - a0 < 1e-6 || a1 - a0 > kTwoPi - 1e-6) return Status::Err(BS_ERR_INVALID_ARG, "Некорректный угол паза");
  pushUndo();
  int64_t mid = addArcRaw(cx, cy, r, a0, a1, true);
  int64_t outer = addArcRaw(cx, cy, r + h, a0, a1);
  int64_t inner = addArcRaw(cx, cy, r - h, a0, a1);
  int64_t capE = addArcRaw(cx + r * std::cos(a1), cy + r * std::sin(a1), h, a1, a1 + kPi);
  int64_t capS = addArcRaw(cx + r * std::cos(a0), cy + r * std::sin(a0), h, a0 + kPi, a0 + kTwoPi);
  const Entity &M = ents_[mid], &O = ents_[outer], &I = ents_[inner], &E = ents_[capE], &S = ents_[capS];
  addConsRaw(BS_SKC_COINCIDENT, {O.pts[0], M.pts[0]});
  addConsRaw(BS_SKC_COINCIDENT, {I.pts[0], M.pts[0]});
  addConsRaw(BS_SKC_COINCIDENT, {E.pts[0], M.pts[2]});
  addConsRaw(BS_SKC_COINCIDENT, {S.pts[0], M.pts[1]});
  addConsRaw(BS_SKC_COINCIDENT, {O.pts[2], E.pts[1]});
  addConsRaw(BS_SKC_COINCIDENT, {E.pts[2], I.pts[2]});
  addConsRaw(BS_SKC_COINCIDENT, {I.pts[1], S.pts[1]});
  addConsRaw(BS_SKC_COINCIDENT, {S.pts[2], O.pts[1]});
  addConsRaw(BS_SKC_TANGENT, {outer, capE});
  addConsRaw(BS_SKC_TANGENT, {inner, capE});
  addConsRaw(BS_SKC_TANGENT, {outer, capS});
  addConsRaw(BS_SKC_TANGENT, {inner, capS});
  solve();
  out[0] = outer;
  out[1] = capE;
  out[2] = inner;
  out[3] = capS;
  out[4] = mid;
  return Status::Ok();
}

// ------------------------------------------------------------------ selection helpers

// Curves and free points of a selection (dependent points -> their curve).
std::vector<int64_t> Sketch::normalizeSelection(const std::vector<int64_t>& ids, Status* st) const {
  std::vector<int64_t> out;
  std::set<int64_t> seen;
  for (int64_t id : ids) {
    const Entity* e = entity(id);
    if (!e) {
      *st = Status::Err(id < 0 ? BS_ERR_INVALID_ARG : BS_ERR_NOT_FOUND,
                        id < 0 ? "Встроенные оси копировать нельзя" : "Элемент не найден");
      return {};
    }
    int64_t c = e->parent ? e->parent : id;
    if (seen.insert(c).second) out.push_back(c);
  }
  if (out.empty()) *st = Status::Err(BS_ERR_INVALID_ARG, "Ничего не выбрано");
  return out;
}

Status Sketch::basicOnly(const std::vector<int64_t>& ids) const {
  for (int64_t id : ids) {
    const Entity* e = entity(id);
    if (e && e->type != Point && !isBasicCurve(*e))
      return Status::Err(BS_ERR_INVALID_ARG, "Эллипсы и сплайны здесь пока не поддерживаются");
  }
  return Status::Ok();
}

// ------------------------------------------------------------------ mirror

Status Sketch::mirror(const std::vector<int64_t>& idsIn, int64_t axis, json* out) {
  double ax, ay, bx, by;
  if (axis == BS_SK_H_AXIS) { ax = 0; ay = 0; bx = 1; by = 0; }
  else if (axis == BS_SK_V_AXIS) { ax = 0; ay = 0; bx = 0; by = 1; }
  else {
    const Entity* l = entity(axis);
    if (!l || l->type != Line) return Status::Err(BS_ERR_INVALID_ARG, "Ось зеркала должна быть отрезком");
    pointXY(l->pts[0], &ax, &ay);
    pointXY(l->pts[1], &bx, &by);
  }
  double dx = bx - ax, dy = by - ay, L = std::hypot(dx, dy);
  if (L < 1e-12) return Status::Err(BS_ERR_INVALID_ARG, "Ось зеркала нулевой длины");
  dx /= L;
  dy /= L;
  Status st;
  std::vector<int64_t> ids;
  for (int64_t c : normalizeSelection(idsIn, &st))
    if (c != axis) ids.push_back(c);
  if (!st.ok()) return st;
  if (Status b = basicOnly(ids); !b.ok()) return b;
  if (ids.empty()) return Status::Err(BS_ERR_INVALID_ARG, "Нечего отражать");
  if (Status b = fewPictureCurves(ids); !b.ok()) return b;
  auto refl = [&](double x, double y, double* rx, double* ry) {
    double t = (x - ax) * dx + (y - ay) * dy;
    double px = ax + t * dx, py = ay + t * dy;
    *rx = 2 * px - x;
    *ry = 2 * py - y;
  };
  auto onAxis = [&](double x, double y) { return std::abs((x - ax) * dy - (y - ay) * dx) < 1e-9; };
  pushUndo();
  json created = json::array(), map = json::array();
  // Link a source point and its mirror image.
  auto link = [&](int64_t src, int64_t dst) {
    double x, y;
    pointXY(src, &x, &y);
    if (onAxis(x, y)) addConsRaw(BS_SKC_COINCIDENT, {src, dst});
    else addConsRaw(BS_SKC_SYMMETRIC, {src, dst, axis});
  };
  for (int64_t id : ids) {
    const Entity src = ents_[id];
    int64_t nid = 0;
    if (src.type == Point) {
      double rx, ry;
      refl(src.x, src.y, &rx, &ry);
      nid = addPointRaw(rx, ry, 0);
      link(id, nid);
    } else if (src.type == Line) {
      double x1, y1, x2, y2, r1x, r1y, r2x, r2y;
      pointXY(src.pts[0], &x1, &y1);
      pointXY(src.pts[1], &x2, &y2);
      refl(x1, y1, &r1x, &r1y);
      refl(x2, y2, &r2x, &r2y);
      nid = addLineRaw(r1x, r1y, r2x, r2y, src.construction);
      link(src.pts[0], ents_[nid].pts[0]);
      link(src.pts[1], ents_[nid].pts[1]);
    } else if (src.type == Circle) {
      double x, y, rx, ry;
      pointXY(src.pts[0], &x, &y);
      refl(x, y, &rx, &ry);
      nid = addCircleRaw(rx, ry, src.r, src.construction);
      link(src.pts[0], ents_[nid].pts[0]);
      addConsRaw(BS_SKC_EQUAL, {id, nid});
    } else if (src.type == Arc) {
      // Reflection reverses orientation: start' = image of end, end' = image of start.
      double x, y, rx, ry, sx, sy, ex, ey, rsx, rsy, rex, rey;
      pointXY(src.pts[0], &x, &y);
      pointXY(src.pts[1], &sx, &sy);
      pointXY(src.pts[2], &ex, &ey);
      refl(x, y, &rx, &ry);
      refl(ex, ey, &rsx, &rsy);
      refl(sx, sy, &rex, &rey);
      nid = addArcRaw(rx, ry, src.r, std::atan2(rsy - ry, rsx - rx), std::atan2(rey - ry, rex - rx), src.construction);
      link(src.pts[1], ents_[nid].pts[2]);
      link(src.pts[2], ents_[nid].pts[1]);
      addConsRaw(BS_SKC_EQUAL, {id, nid});
    }
    created.push_back(nid);
    map.push_back({id, nid});
  }
  solve();
  *out = {{"created", created}, {"map", map}};
  return Status::Ok();
}

// ------------------------------------------------------------------ patterns

Status Sketch::copyTransformed(const std::vector<int64_t>& curves, const PtMap& T, double rot, bool keepHV,
                               std::vector<int64_t>* created, bool linked, double scale) {
  std::map<int64_t, int64_t> m;  // source id (curve or point) -> copy
  for (int64_t id : curves) {
    const Entity src = ents_[id];
    int64_t nid = 0;
    if (src.type == Point) {
      double x, y;
      T(src.x, src.y, &x, &y);
      nid = addPointRaw(x, y, 0);
    } else if (src.type == Line) {
      double x1, y1, x2, y2;
      pointXY(src.pts[0], &x1, &y1);
      pointXY(src.pts[1], &x2, &y2);
      T(x1, y1, &x1, &y1);
      T(x2, y2, &x2, &y2);
      nid = addLineRaw(x1, y1, x2, y2, src.construction);
    } else if (src.type == Circle) {
      double x, y;
      pointXY(src.pts[0], &x, &y);
      T(x, y, &x, &y);
      nid = addCircleRaw(x, y, src.r * scale, src.construction);
    } else if (src.type == Arc) {
      double x, y;
      pointXY(src.pts[0], &x, &y);
      T(x, y, &x, &y);
      nid = addArcRaw(x, y, src.r * scale, src.a0 + rot, src.a1 + rot, src.construction);
    } else if (src.type == Ellipse || src.type == EllipseArc) {
      double cx, cy, ox, oy, ux, uy, vx, vy;
      pointXY(src.pts[0], &cx, &cy);
      double c = std::cos(src.rot), s = std::sin(src.rot);
      T(cx, cy, &ox, &oy);
      T(cx + c, cy + s, &ux, &uy);
      T(cx - s, cy + c, &vx, &vy);
      ux -= ox, uy -= oy, vx -= ox, vy -= oy;
      bool refl = ux * vy - uy * vx < 0;
      double t0 = refl ? -src.a1 : src.a0, t1 = refl ? -src.a0 : src.a1;
      nid = addEllipseRaw(ox, oy, src.r * std::hypot(ux, uy), src.r2 * std::hypot(vx, vy), std::atan2(uy, ux),
                          src.type == EllipseArc, t0, t1, src.construction);
      if (refl && src.type == EllipseArc) {  // start and end swap places
        m[src.pts[1]] = ents_[nid].pts[2];
        m[src.pts[2]] = ents_[nid].pts[1];
      }
    } else if (src.type == Spline) {
      std::vector<std::array<double, 2>> P;
      for (int64_t p : src.poles) {
        double x, y;
        pointXY(p, &x, &y);
        T(x, y, &x, &y);
        P.push_back({x, y});
      }
      nid = addSplineRaw(P, src.weights, flatKnots(src), src.degree, src.construction);
    }
    if (!nid) continue;
    const Entity& ne = ents_[nid];
    auto sp = pointsOf(src), np = pointsOf(ne);
    for (size_t k = 0; k < sp.size() && k < np.size(); ++k)
      if (!m.count(sp[k])) m[sp[k]] = np[k];
    m[id] = nid;
    created->push_back(nid);
  }
  // Linked copies get their shape from the pattern link instead.
  if (!linked) copyInternal(m, T, keepHV, true);
  return Status::Ok();
}

std::map<int64_t, int64_t> Sketch::curveMap(const std::vector<int64_t>& a, const std::vector<int64_t>& b) const {
  std::map<int64_t, int64_t> m;
  for (size_t i = 0; i < a.size() && i < b.size(); ++i) {
    const Entity* x = entity(a[i]);
    const Entity* y = entity(b[i]);
    if (!x || !y || x->type != y->type) continue;
    m[a[i]] = b[i];
    auto px = pointsOf(*x), py = pointsOf(*y);
    for (size_t k = 0; k < px.size() && k < py.size(); ++k) m[px[k]] = py[k];
  }
  return m;
}

void Sketch::copyInternal(const std::map<int64_t, int64_t>& mIn, const PtMap& T, bool keepHV, bool dims,
                          std::optional<std::vector<Constraint>>* inner) {
  std::map<int64_t, int64_t> m = mIn;
  // Constraints entirely inside the selection (computed once per pattern when `inner` is given).
  std::vector<int64_t> hs, vs;
  std::vector<Constraint> local;
  if (!inner || !inner->has_value()) {
    for (auto& [cid, c] : cons_) {
      bool inside = c.nrefs > 0;
      for (int k = 0; k < c.nrefs; ++k)
        if (!m.count(c.refs[k])) inside = false;
      if (inside) local.push_back(c);
    }
    if (inner) *inner = local;
  }
  const std::vector<Constraint>& src = inner ? **inner : local;
  for (const Constraint& c : src) {
    bool inside = c.nrefs > 0;
    for (int k = 0; k < c.nrefs; ++k)
      if (!m.count(c.refs[k])) inside = false;
    if (!inside || c.type == BS_SKC_FIX) continue;
    if ((c.type == BS_SKC_HORIZONTAL || c.type == BS_SKC_VERTICAL) && !keepHV) {
      if (c.nrefs == 1) (c.type == BS_SKC_HORIZONTAL ? hs : vs).push_back(m[c.refs[0]]);
      continue;
    }
    if (c.isDimension()) {
      if (!dims || !c.driving || !c.paramId) continue;
      if (!keepHV && (c.type == BS_SKC_DISTANCE_X || c.type == BS_SKC_DISTANCE_Y)) continue;
      const Param* sp = params_->get(c.paramId);
      if (!sp) continue;
      Constraint nc = c;
      nc.id = newId();
      nc.origin = c.id;
      for (int k = 0; k < c.nrefs; ++k) nc.refs[k] = m[c.refs[k]];
      nc.lx = c.lx;
      nc.ly = c.ly;
      T(c.lx, c.ly, &nc.lx, &nc.ly);
      int32_t dk = dimKindOf(c.type);
      Quantity q;
      if (!params_->evalExpr(sp->name, owner_, dk, &q).ok()) continue;
      int64_t pid = 0;
      if (!params_->add("", sp->name, "", ParamKind::Dimension, owner_, dk, &pid).ok()) continue;
      nc.paramId = pid;
      nc.value = q.v;
      initOrientation(nc);
      nc.data = c.data;  // keep the source sense (rigid motion preserves it)
      cons_[nc.id] = nc;
      continue;
    }
    Constraint nc = c;
    nc.id = newId();
    nc.origin = c.id;
    nc.autoCreated = false;
    for (int k = 0; k < c.nrefs; ++k) nc.refs[k] = m[c.refs[k]];
    cons_[nc.id] = nc;
  }
  for (size_t k = 1; k < hs.size(); ++k) addConsRaw(BS_SKC_PARALLEL, {hs[0], hs[k]});
  for (size_t k = 1; k < vs.size(); ++k) addConsRaw(BS_SKC_PARALLEL, {vs[0], vs[k]});
  if (!hs.empty() && !vs.empty()) addConsRaw(BS_SKC_PERPENDICULAR, {hs[0], vs[0]});
}

// ------------------------------------------------------------------ linked patterns

json Sketch::patternsJson() const {
  json a = json::array();
  static const char* kinds[] = {"grid", "circular", "path"};
  for (auto& [id, p] : pats_) {
    json j = {{"id", id}, {"kind", kinds[std::clamp(p.kind, 0, 2)]}, {"source", p.src}, {"copies", p.copies}};
    if (p.kind == 1) j["center"] = p.center;
    if (p.kind == 2) j["anchors"] = p.anchors;
    j["editable"] = p.def.is_object() || p.kind == 1;
    if (p.def.is_object()) j["def"] = p.def;
    a.push_back(j);
  }
  return a;
}

void Sketch::patternCopyCons(int64_t pat, const std::vector<int64_t>& src, const std::vector<int64_t>& copy,
                             const PtMap& T, bool keepHV, std::optional<std::vector<Constraint>>* inner, bool dims) {
  int64_t last = cons_.empty() ? 0 : cons_.rbegin()->first;  // ids only grow
  copyInternal(curveMap(src, copy), T, keepHV, dims, inner);
  for (auto it = cons_.upper_bound(last); it != cons_.end(); ++it) it->second.pattern = pat;
}

void Sketch::dissolvePattern(int64_t id) {
  auto it = pats_.find(id);
  if (it == pats_.end()) return;
  Pattern p = it->second;
  pats_.erase(it);
  // Copies made with their own constraints (0.19+): those simply become active.
  bool had = false;
  for (auto& [cid, c] : cons_)
    if (c.pattern == id) c.pattern = 0, had = true;
  if (had) return;
  // Older files: give each surviving copy its own geometric constraints back.
  auto same = [](double x, double y, double* rx, double* ry) { *rx = x, *ry = y; };
  for (size_t k = 0; k < p.copies.size(); ++k) {
    bool ok = true;
    for (int64_t c : p.copies[k]) ok &= entity(c) != nullptr;
    for (int64_t c : p.src) ok &= entity(c) != nullptr;
    if (ok) copyInternal(curveMap(p.src, p.copies[k]), same, p.kind == 0, false);
  }
}

void Sketch::patternsOnDelete(const std::set<int64_t>& del) {
  std::vector<int64_t> dissolve;
  for (auto& [id, p] : pats_) {
    bool srcGone = p.center && del.count(p.center);
    for (int64_t c : p.src) srcGone |= del.count(c) > 0;
    if (p.kind == 2 && !p.anchors.empty()) srcGone |= del.count(p.anchors[0]) > 0;
    if (srcGone) {
      dissolve.push_back(id);
      continue;
    }
    for (size_t k = p.copies.size(); k-- > 0;) {
      bool gone = false;
      for (int64_t c : p.copies[k]) gone |= del.count(c) > 0;
      if (p.kind == 2 && k + 1 < p.anchors.size()) gone |= del.count(p.anchors[k + 1]) > 0;
      if (!gone) continue;
      if (p.kind == 0 && ((p.coef[k][0] == 1 && p.coef[k][1] == 0) || (p.coef[k][0] == 0 && p.coef[k][1] == 1))) {
        dissolve.push_back(id);  // a grid basis copy: the others are defined by it
        break;
      }
      p.copies.erase(p.copies.begin() + k);
      p.coef.erase(p.coef.begin() + k);
      if (k < p.mv.size()) p.mv.erase(p.mv.begin() + k);
      if (k < p.vars.size()) p.vars.erase(p.vars.begin() + k);
      if (p.kind == 2 && k + 1 < p.anchors.size()) p.anchors.erase(p.anchors.begin() + k + 1);
    }
    if (p.copies.empty()) dissolve.push_back(id);
  }
  for (int64_t id : dissolve) {
    auto it = pats_.find(id);
    if (it == pats_.end()) continue;
    // Drop deleted copies first so only survivors get their constraints back.
    auto& p = it->second;
    for (size_t k = p.copies.size(); k-- > 0;) {
      bool gone = false;
      for (int64_t c : p.copies[k]) gone |= del.count(c) > 0;
      if (gone) p.copies.erase(p.copies.begin() + k);
    }
    bool srcGone = false;
    for (int64_t c : p.src) srcGone |= del.count(c) > 0;
    if (srcGone) pats_.erase(it);  // nothing to copy constraints from
    else dissolvePattern(id);
  }
}

Status Sketch::unlinkPattern(int64_t id) {
  if (!pats_.count(id)) return Status::Err(BS_ERR_NOT_FOUND, "Массив не найден");
  pushUndo();
  dissolvePattern(id);
  solve();
  return Status::Ok();
}

// ------------------------------------------------------------------ projected references

Status Sketch::addExternal(int kind, const std::vector<double>& g, const std::string& source, int64_t* out, bool passive) {
  int64_t id = 0;
  if (kind == 0 && g.size() == 4) {
    if (std::hypot(g[2] - g[0], g[3] - g[1]) < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Ребро проецируется в точку");
    id = addLineRaw(g[0], g[1], g[2], g[3]);
  } else if (kind == 1 && g.size() == 3 && g[2] > 1e-9) {
    id = addCircleRaw(g[0], g[1], g[2]);
  } else if (kind == 2 && g.size() == 6) {
    double x1 = g[0], y1 = g[1], xm = g[2], ym = g[3], x2 = g[4], y2 = g[5];
    double d = 2 * (x1 * (ym - y2) + xm * (y2 - y1) + x2 * (y1 - ym));
    if (std::abs(d) < 1e-12) return Status::Err(BS_ERR_INVALID_ARG, "Дуга вырождена");
    double s1 = x1 * x1 + y1 * y1, sm = xm * xm + ym * ym, s2 = x2 * x2 + y2 * y2;
    double cx = (s1 * (ym - y2) + sm * (y2 - y1) + s2 * (y1 - ym)) / d;
    double cy = (s1 * (x2 - xm) + sm * (x1 - x2) + s2 * (xm - x1)) / d;
    double r = std::hypot(x1 - cx, y1 - cy);
    double a1 = std::atan2(y1 - cy, x1 - cx), a2 = std::atan2(y2 - cy, x2 - cx);
    double cross = (xm - x1) * (y2 - ym) - (ym - y1) * (x2 - xm);
    id = cross > 0 ? addArcRaw(cx, cy, r, a1, a2) : addArcRaw(cx, cy, r, a2, a1);
  } else {
    return Status::Err(BS_ERR_INVALID_ARG, "Некорректная геометрия проекции");
  }
  Entity& e = ents_[id];
  e.external = true;
  e.passive = passive;
  e.source = source;
  int np = e.type == Line ? 2 : e.type == Circle ? 1 : 3;
  for (int k = 0; k < np; ++k) ents_[e.pts[k]].external = true;
  if (out) *out = id;
  return Status::Ok();
}

// ------------------------------------------------------------------ chain

Status Sketch::chain(int64_t id, std::vector<int64_t>* out) const {
  const Entity* e0 = entity(id);
  if (!e0) return Status::Err(id < 0 ? BS_ERR_INVALID_ARG : BS_ERR_NOT_FOUND, "Элемент не найден");
  int64_t start = e0->parent ? e0->parent : id;
  const Entity& s = ents_.at(start);
  out->clear();
  if (s.type == Point || s.type == Circle) {
    out->push_back(start);
    return Status::Ok();
  }
  // Point-level links: coincident constraints, plus geometric coincidence.
  std::map<int64_t, std::vector<int64_t>> links;
  for (auto& [cid, c] : cons_)
    if (c.type == BS_SKC_COINCIDENT && c.nrefs == 2) {
      links[c.refs[0]].push_back(c.refs[1]);
      links[c.refs[1]].push_back(c.refs[0]);
    }
  struct End {
    int64_t pt, curve;
    double x, y;
  };
  std::vector<End> ends;
  for (auto& [eid, e] : ents_) {
    if (e.construction != s.construction) continue;
    if (e.type == Line || e.type == Arc) {
      int a = e.type == Line ? 0 : 1;
      for (int k = a; k < a + 2; ++k) {
        End en{e.pts[k], eid, 0, 0};
        pointXY(en.pt, &en.x, &en.y);
        ends.push_back(en);
      }
    }
  }
  std::map<int64_t, int64_t> curveOf;
  for (auto& en : ends) curveOf[en.pt] = en.curve;
  std::set<int64_t> seen{start};
  std::deque<int64_t> q{start};
  while (!q.empty()) {
    int64_t cur = q.front();
    q.pop_front();
    out->push_back(cur);
    for (auto& en : ends) {
      if (en.curve != cur) continue;
      auto visit = [&](int64_t c) {
        if (seen.insert(c).second) q.push_back(c);
      };
      for (int64_t o : links[en.pt])
        if (curveOf.count(o)) visit(curveOf[o]);
      for (auto& other : ends)
        if (other.curve != cur && std::hypot(other.x - en.x, other.y - en.y) < 1e-6) visit(other.curve);
    }
  }
  return Status::Ok();
}

}  // namespace bs::sk
