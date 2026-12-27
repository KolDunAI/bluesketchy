#include "sketch/sketch.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>

#include "sketch/solver.h"

namespace bs::sk {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = 2 * kPi;
constexpr double kEps = 1e-9;

struct TypeName {
  int32_t t;
  const char* n;
};
const TypeName kTypeNames[] = {
    {BS_SKC_COINCIDENT, "coincident"}, {BS_SKC_HORIZONTAL, "horizontal"}, {BS_SKC_VERTICAL, "vertical"},
    {BS_SKC_PARALLEL, "parallel"},     {BS_SKC_PERPENDICULAR, "perpendicular"},
    {BS_SKC_TANGENT, "tangent"},       {BS_SKC_EQUAL, "equal"},           {BS_SKC_CONCENTRIC, "concentric"},
    {BS_SKC_MIDPOINT, "midpoint"},     {BS_SKC_SYMMETRIC, "symmetric"},   {BS_SKC_COLLINEAR, "collinear"},
    {BS_SKC_POINT_ON_CURVE, "point_on_curve"}, {BS_SKC_FIX, "fix"},       {BS_SKC_SMOOTH, "smooth"},
    {BS_SKC_ELLIPSE_AXIS, "ellipse_axis"},
    {BS_SKC_DISTANCE, "distance"},     {BS_SKC_DISTANCE_X, "distance_x"}, {BS_SKC_DISTANCE_Y, "distance_y"},
    {BS_SKC_RADIUS, "radius"},         {BS_SKC_DIAMETER, "diameter"},     {BS_SKC_ANGLE, "angle"},
};

const char* etypeName(EType t) {
  switch (t) {
    case Point: return "point";
    case Line: return "line";
    case Circle: return "circle";
    case Arc: return "arc";
    case Ellipse: return "ellipse";
    case EllipseArc: return "ellipse_arc";
    case Spline: return "spline";
  }
  return "point";
}
EType etypeFromName(const std::string& s) {
  if (s == "line") return Line;
  if (s == "circle") return Circle;
  if (s == "arc") return Arc;
  if (s == "ellipse") return Ellipse;
  if (s == "ellipse_arc") return EllipseArc;
  if (s == "spline") return Spline;
  return Point;
}
double normAngle(double a) {
  a = std::fmod(a, kTwoPi);
  if (a < 0) a += kTwoPi;
  return a;
}
}  // namespace

const char* constraintTypeName(int32_t t) {
  for (auto& n : kTypeNames)
    if (n.t == t) return n.n;
  return "unknown";
}
int32_t constraintTypeFromName(const std::string& s) {
  for (auto& n : kTypeNames)
    if (s == n.n) return n.t;
  return 0;
}

struct Sketch::Drag {
  std::unique_ptr<Solver> solver;
  json saved;
  std::vector<Solver::Target> targets;
  std::vector<std::array<double, 2>> offsets;
  // With a picture in the selection everything goes by the same distance and the solver settles
  // the rest: a picture is nothing it could pull at.
  std::set<int64_t> pictures;
  std::map<int64_t, std::array<double, 2>> base;  // where the moved points started
  std::array<double, 2> from{0, 0}, by{0, 0};
};

Sketch::Sketch(ParamTable* params, int64_t owner, IdAlloc alloc)
    : params_(params), owner_(owner), alloc_(std::move(alloc)) {}
Sketch::~Sketch() = default;

const Entity* Sketch::entity(int64_t id) const {
  auto it = ents_.find(id);
  return it == ents_.end() ? nullptr : &it->second;
}
const Constraint* Sketch::constraint(int64_t id) const {
  auto it = cons_.find(id);
  return it == cons_.end() ? nullptr : &it->second;
}

bool Sketch::pointXY(int64_t id, double* x, double* y) const {
  if (id == BS_SK_ORIGIN) {
    *x = 0;
    *y = 0;
    return true;
  }
  const Entity* e = entity(id);
  if (!e || e->type != Point) return false;
  *x = e->x;
  *y = e->y;
  return true;
}

// ------------------------------------------------------------------ geometry

int64_t Sketch::addPointRaw(double x, double y, int64_t parent) {
  Entity e;
  e.id = newId();
  e.type = Point;
  e.x = x;
  e.y = y;
  e.parent = parent;
  ents_[e.id] = e;
  return e.id;
}

static bool finite(std::initializer_list<double> v) {
  for (double d : v)
    if (!std::isfinite(d)) return false;
  return true;
}

Status Sketch::addPoint(double x, double y, int64_t* out) {
  if (!finite({x, y})) return Status::Err(BS_ERR_INVALID_ARG, "Некорректные координаты");
  pushUndo();
  int64_t id = addPointRaw(x, y, 0);
  solve();
  if (out) *out = id;
  return Status::Ok();
}

Status Sketch::addLine(double x1, double y1, double x2, double y2, int64_t* out) {
  if (!finite({x1, y1, x2, y2})) return Status::Err(BS_ERR_INVALID_ARG, "Некорректные координаты");
  if (std::hypot(x2 - x1, y2 - y1) < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Отрезок нулевой длины");
  pushUndo();
  Entity e;
  e.id = newId();
  e.type = Line;
  e.pts[0] = addPointRaw(x1, y1, e.id);
  e.pts[1] = addPointRaw(x2, y2, e.id);
  ents_[e.id] = e;
  solve();
  if (out) *out = e.id;
  return Status::Ok();
}

Status Sketch::addCircle(double cx, double cy, double r, int64_t* out) {
  if (!finite({cx, cy, r}) || r <= 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Некорректный радиус");
  pushUndo();
  Entity e;
  e.id = newId();
  e.type = Circle;
  e.r = r;
  e.pts[0] = addPointRaw(cx, cy, e.id);
  ents_[e.id] = e;
  solve();
  if (out) *out = e.id;
  return Status::Ok();
}

Status Sketch::addArc(double cx, double cy, double r, double a0, double a1, int64_t* out) {
  if (!finite({cx, cy, r, a0, a1}) || r <= 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Некорректная дуга");
  a0 = normAngle(a0);
  a1 = normAngle(a1);
  if (a1 <= a0) a1 += kTwoPi;
  if (a1 - a0 < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Дуга нулевой длины");
  pushUndo();
  Entity e;
  e.id = newId();
  e.type = Arc;
  e.r = r;
  e.a0 = a0;
  e.a1 = a1;
  e.pts[0] = addPointRaw(cx, cy, e.id);
  e.pts[1] = addPointRaw(cx + r * std::cos(a0), cy + r * std::sin(a0), e.id);
  e.pts[2] = addPointRaw(cx + r * std::cos(a1), cy + r * std::sin(a1), e.id);
  ents_[e.id] = e;
  solve();
  if (out) *out = e.id;
  return Status::Ok();
}

Status Sketch::addArc3pt(double x1, double y1, double xm, double ym, double x2, double y2, int64_t* out) {
  double d = 2 * (x1 * (ym - y2) + xm * (y2 - y1) + x2 * (y1 - ym));
  if (std::abs(d) < 1e-12) return Status::Err(BS_ERR_INVALID_ARG, "Точки лежат на одной прямой");
  double s1 = x1 * x1 + y1 * y1, sm = xm * xm + ym * ym, s2 = x2 * x2 + y2 * y2;
  double cx = (s1 * (ym - y2) + sm * (y2 - y1) + s2 * (y1 - ym)) / d;
  double cy = (s1 * (x2 - xm) + sm * (x1 - x2) + s2 * (xm - x1)) / d;
  double r = std::hypot(x1 - cx, y1 - cy);
  double a1 = std::atan2(y1 - cy, x1 - cx), a2 = std::atan2(y2 - cy, x2 - cx);
  // Turn direction p1 -> pm -> p2: CCW means the arc runs CCW from p1 to p2.
  double cross = (xm - x1) * (y2 - ym) - (ym - y1) * (x2 - xm);
  return cross > 0 ? addArc(cx, cy, r, a1, a2, out) : addArc(cx, cy, r, a2, a1, out);
}

Status Sketch::addRect(double x1, double y1, double x2, double y2, int64_t out[4]) {
  double xa = std::min(x1, x2), xb = std::max(x1, x2), ya = std::min(y1, y2), yb = std::max(y1, y2);
  if (!finite({x1, y1, x2, y2}) || xb - xa < 1e-9 || yb - ya < 1e-9)
    return Status::Err(BS_ERR_INVALID_ARG, "Прямоугольник нулевого размера");
  pushUndo();
  double c[4][2] = {{xa, ya}, {xb, ya}, {xb, yb}, {xa, yb}};
  int64_t ids[4];
  for (int k = 0; k < 4; ++k) {
    Entity e;
    e.id = newId();
    e.type = Line;
    e.pts[0] = addPointRaw(c[k][0], c[k][1], e.id);
    e.pts[1] = addPointRaw(c[(k + 1) % 4][0], c[(k + 1) % 4][1], e.id);
    ents_[e.id] = e;
    ids[k] = e.id;
  }
  auto add = [&](int32_t type, std::initializer_list<int64_t> refs) {
    Constraint cc;
    cc.id = newId();
    cc.type = type;
    for (int64_t r : refs) cc.refs[cc.nrefs++] = r;
    cons_[cc.id] = cc;
  };
  for (int k = 0; k < 4; ++k) add(BS_SKC_COINCIDENT, {ents_[ids[k]].pts[1], ents_[ids[(k + 1) % 4]].pts[0]});
  add(BS_SKC_HORIZONTAL, {ids[0]});
  add(BS_SKC_HORIZONTAL, {ids[2]});
  add(BS_SKC_VERTICAL, {ids[1]});
  add(BS_SKC_VERTICAL, {ids[3]});
  solve();
  for (int k = 0; k < 4; ++k) out[k] = ids[k];
  return Status::Ok();
}

Status Sketch::addRectCenter(double cx, double cy, double qx, double qy, int64_t out[5]) {
  double dx = std::abs(qx - cx), dy = std::abs(qy - cy);
  if (!finite({cx, cy, qx, qy}) || dx < 1e-9 || dy < 1e-9)
    return Status::Err(BS_ERR_INVALID_ARG, "Прямоугольник нулевого размера");
  int64_t ids[4];
  Status s = addRect(cx - dx, cy - dy, cx + dx, cy + dy, ids);
  if (!s.ok()) return s;
  // The undo step was pushed by addRect; extend it without a new step.
  Entity diag;
  diag.id = newId();
  diag.type = Line;
  diag.construction = true;
  diag.pts[0] = addPointRaw(cx - dx, cy - dy, diag.id);
  diag.pts[1] = addPointRaw(cx + dx, cy + dy, diag.id);
  ents_[diag.id] = diag;
  int64_t center = addPointRaw(cx, cy, 0);
  auto add = [&](int32_t type, std::initializer_list<int64_t> refs) {
    Constraint cc;
    cc.id = newId();
    cc.type = type;
    for (int64_t r : refs) cc.refs[cc.nrefs++] = r;
    cons_[cc.id] = cc;
  };
  add(BS_SKC_COINCIDENT, {diag.pts[0], ents_[ids[0]].pts[0]});  // bottom-left
  add(BS_SKC_COINCIDENT, {diag.pts[1], ents_[ids[2]].pts[0]});  // top-right
  add(BS_SKC_MIDPOINT, {center, diag.id});
  solve();
  for (int k = 0; k < 4; ++k) out[k] = ids[k];
  out[4] = center;
  return Status::Ok();
}

Status Sketch::addRect3pt(double x1, double y1, double x2, double y2, double x3, double y3, int64_t out[4]) {
  double ex = x2 - x1, ey = y2 - y1, len = std::hypot(ex, ey);
  if (!finite({x1, y1, x2, y2, x3, y3}) || len < 1e-9)
    return Status::Err(BS_ERR_INVALID_ARG, "Прямоугольник нулевого размера");
  double nx = -ey / len, ny = ex / len;
  double w = (x3 - x1) * nx + (y3 - y1) * ny;
  if (std::abs(w) < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Прямоугольник нулевого размера");
  pushUndo();
  double c[4][2] = {{x1, y1}, {x2, y2}, {x2 + nx * w, y2 + ny * w}, {x1 + nx * w, y1 + ny * w}};
  int64_t ids[4];
  for (int k = 0; k < 4; ++k) {
    Entity e;
    e.id = newId();
    e.type = Line;
    e.pts[0] = addPointRaw(c[k][0], c[k][1], e.id);
    e.pts[1] = addPointRaw(c[(k + 1) % 4][0], c[(k + 1) % 4][1], e.id);
    ents_[e.id] = e;
    ids[k] = e.id;
  }
  auto add = [&](int32_t type, std::initializer_list<int64_t> refs) {
    Constraint cc;
    cc.id = newId();
    cc.type = type;
    for (int64_t r : refs) cc.refs[cc.nrefs++] = r;
    cons_[cc.id] = cc;
  };
  for (int k = 0; k < 4; ++k) add(BS_SKC_COINCIDENT, {ents_[ids[k]].pts[1], ents_[ids[(k + 1) % 4]].pts[0]});
  add(BS_SKC_PARALLEL, {ids[0], ids[2]});
  add(BS_SKC_PARALLEL, {ids[1], ids[3]});
  add(BS_SKC_PERPENDICULAR, {ids[0], ids[1]});
  solve();
  for (int k = 0; k < 4; ++k) out[k] = ids[k];
  return Status::Ok();
}

Status Sketch::deleteEntities(const std::vector<int64_t>& idsIn) {
  std::set<int64_t> del;
  for (int64_t id : idsIn) {
    const Entity* e = entity(id);
    if (!e) {
      if (id < 0) return Status::Err(BS_ERR_INVALID_ARG, "Встроенные оси и начало координат удалить нельзя");
      return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
    }
    int64_t curve = e->parent ? e->parent : id;
    del.insert(curve);
  }
  // An ellipse takes its construction axes along.
  for (auto& [cid, c] : cons_)
    if (c.type == BS_SKC_ELLIPSE_AXIS && del.count(c.refs[0])) del.insert(c.refs[1]);
  // Dependent points of deleted curves.
  for (int64_t id : std::set<int64_t>(del)) {
    const Entity* e = entity(id);
    if (!e) continue;
    for (int64_t p : pointsOf(*e)) del.insert(p);
  }
  pushUndo();
  inheritFromDeletedPoints(del);
  eraseRaw(del);
  solve();
  return Status::Ok();
}

// A deleted point joined (COINCIDENT) to a surviving point hands its other
// constraints to that point: a rectangle side lying on a line keeps the
// freed corners on the line when the side is deleted.
void Sketch::inheritFromDeletedPoints(const std::set<int64_t>& del) {
  std::map<int64_t, int64_t> heir;  // deleted point -> surviving coincident point
  for (auto& [cid, c] : cons_) {
    if (c.type != BS_SKC_COINCIDENT || c.nrefs != 2) continue;
    int64_t a = c.refs[0], b = c.refs[1];
    if (del.count(a) && !del.count(b)) heir.emplace(a, b);
    else if (del.count(b) && !del.count(a)) heir.emplace(b, a);
  }
  if (heir.empty()) return;
  auto key = [](const Constraint& c) {
    std::vector<int64_t> r(c.refs.begin(), c.refs.begin() + c.nrefs);
    std::sort(r.begin(), r.end());
    return std::make_pair(c.type, r);
  };
  std::set<std::pair<int32_t, std::vector<int64_t>>> have;
  for (auto& [cid, c] : cons_) {
    bool dead = false;
    for (int k = 0; k < c.nrefs; ++k) dead |= del.count(c.refs[k]) > 0;
    if (!dead) have.insert(key(c));
  }
  for (auto& [cid, c] : cons_) {
    if (c.pattern || c.type == BS_SKC_ELLIPSE_AXIS) continue;
    Constraint n = c;
    bool changed = false, dead = false;
    for (int k = 0; k < n.nrefs; ++k) {
      auto h = heir.find(n.refs[k]);
      if (h != heir.end()) {
        n.refs[k] = h->second;
        changed = true;
      } else if (del.count(n.refs[k])) {
        dead = true;
      }
    }
    if (!changed || dead) continue;
    // the joint itself (p = q) or a constraint folded onto one point
    bool degenerate = n.nrefs >= 2;
    for (int k = 1; k < n.nrefs; ++k) degenerate &= n.refs[k] == n.refs[0];
    if (degenerate || (n.type == BS_SKC_COINCIDENT && n.refs[0] == n.refs[1])) continue;
    if (!have.insert(key(n)).second) continue;  // the survivor already has it
    n.restore.erase(std::remove_if(n.restore.begin(), n.restore.end(),
                                   [&](const std::array<double, 3>& r) { return del.count(int64_t(r[0])) > 0; }),
                    n.restore.end());
    // keep id and parameter: eraseRaw then sees no deleted reference
    c = n;
  }
}

// Removes entities (with their points already in `del`) and every constraint on them.
void Sketch::eraseRaw(const std::set<int64_t>& del) {
  std::vector<int64_t> deadCons;
  for (auto& [cid, c] : cons_)
    for (int k = 0; k < c.nrefs; ++k)
      if (del.count(c.refs[k])) {
        deadCons.push_back(cid);
        break;
      }
  for (int64_t cid : deadCons) {
    if (cons_[cid].paramId) params_->remove(cons_[cid].paramId, true);
    cons_.erase(cid);
  }
  patternsOnDelete(del);
  for (int64_t id : del) ents_.erase(id);
  dropEmptyPictures();
  touch();
}

Status Sketch::setConstruction(const std::vector<int64_t>& ids, bool on) {
  for (int64_t id : ids)
    if (!entity(id)) return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
  pushUndo();
  for (int64_t id : ids) {
    Entity& e = ents_[id];
    int64_t cur = e.parent ? e.parent : id;
    ents_[cur].construction = on;
  }
  touch();
  return Status::Ok();
}

// ------------------------------------------------------------------ constraints

int32_t Sketch::dimKindOf(int32_t type) const { return type == BS_SKC_ANGLE ? kDimAngle : kDimLength; }

Status Sketch::validateRefs(int32_t type, const std::vector<int64_t>& in, std::vector<int64_t>* out) const {
  auto kind = [&](int64_t id) -> int {
    if (id == BS_SK_ORIGIN) return Point;
    if (id == BS_SK_H_AXIS || id == BS_SK_V_AXIS) return Line;
    const Entity* e = entity(id);
    return e ? (int)e->type : 0;
  };
  for (int64_t id : in)
    if (!kind(id)) return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
  std::vector<int64_t> r = in;
  auto bad = [&]() { return Status::Err(BS_ERR_INVALID_ARG, std::string("Ограничение '") + constraintTypeName(type) + "' не применимо к выбранным элементам"); };
  auto isPt = [&](size_t k) { return k < r.size() && kind(r[k]) == Point; };
  auto isLn = [&](size_t k) { return k < r.size() && kind(r[k]) == Line; };
  auto isCi = [&](size_t k) { return k < r.size() && (kind(r[k]) == Circle || kind(r[k]) == Arc); };
  auto isEl = [&](size_t k) { return k < r.size() && (kind(r[k]) == Ellipse || kind(r[k]) == EllipseArc); };
  auto isSp = [&](size_t k) { return k < r.size() && kind(r[k]) == Spline; };
  auto isCurve = [&](size_t k) { return isLn(k) || isCi(k) || isEl(k) || isSp(k); };
  auto pointFirst = [&]() { if (r.size() == 2 && !isPt(0) && isPt(1)) std::swap(r[0], r[1]); };
  bool ok = false;
  switch (type) {
    case BS_SKC_COINCIDENT: ok = r.size() == 2 && isPt(0) && isPt(1) && r[0] != r[1]; break;
    case BS_SKC_HORIZONTAL:
    case BS_SKC_VERTICAL: ok = (r.size() == 1 && isLn(0) && r[0] > 0) || (r.size() == 2 && isPt(0) && isPt(1)); break;
    case BS_SKC_PARALLEL:
    case BS_SKC_PERPENDICULAR:
    case BS_SKC_COLLINEAR: ok = r.size() == 2 && isLn(0) && isLn(1) && r[0] != r[1]; break;
    case BS_SKC_TANGENT:
      if (r.size() == 2 && (isCi(0) || isEl(0) || isSp(0)) && isLn(1)) std::swap(r[0], r[1]);
      if (r.size() == 2 && isSp(0) && !isSp(1)) std::swap(r[0], r[1]);
      ok = r.size() == 2 && r[0] != r[1] &&
           ((isCurve(0) && isCi(1)) || (isLn(0) && isEl(1)) ||
            (isSp(1) && (isLn(0) || kind(r[0]) == Arc || isSp(0) || kind(r[0]) == EllipseArc)));
      break;
    case BS_SKC_EQUAL: ok = r.size() == 2 && r[0] != r[1] && ((isLn(0) && isLn(1)) || (isCi(0) && isCi(1))); break;
    case BS_SKC_CONCENTRIC: ok = r.size() == 2 && isCi(0) && isCi(1) && r[0] != r[1]; break;
    case BS_SKC_MIDPOINT:
      pointFirst();
      ok = r.size() == 2 && isPt(0) && isLn(1);
      break;
    case BS_SKC_SYMMETRIC: ok = r.size() == 3 && isPt(0) && isPt(1) && (isLn(2) || isPt(2)); break;
    case BS_SKC_POINT_ON_CURVE:
      pointFirst();
      ok = r.size() == 2 && isPt(0) && isCurve(1);
      break;
    case BS_SKC_FIX: ok = r.size() == 1 && r[0] > 0; break;
    case BS_SKC_ELLIPSE_AXIS: ok = false; break;  // created with the ellipse only
    case BS_SKC_DISTANCE:
      pointFirst();
      ok = (r.size() == 1 && isLn(0) && r[0] > 0) || (r.size() == 2 && isPt(0) && (isPt(1) || isLn(1) || isCi(1))) ||
           (r.size() == 2 && isLn(0) && isLn(1)) || (r.size() == 2 && isCi(0) && isCi(1) && r[0] != r[1]);
      break;
    case BS_SKC_DISTANCE_X:
    case BS_SKC_DISTANCE_Y: ok = (r.size() == 1 && isLn(0) && r[0] > 0) || (r.size() == 2 && isPt(0) && isPt(1)); break;
    case BS_SKC_RADIUS:
    case BS_SKC_DIAMETER: ok = r.size() == 1 && isCi(0); break;
    case BS_SKC_ANGLE: ok = r.size() == 2 && isLn(0) && isLn(1) && r[0] != r[1]; break;
    default: return Status::Err(BS_ERR_INVALID_ARG, "Неизвестный тип ограничения");
  }
  if (!ok) return bad();
  // A point constrained to its own curve, or a curve's own endpoints coincident, is meaningless.
  if (type == BS_SKC_POINT_ON_CURVE || type == BS_SKC_MIDPOINT) {
    const Entity* p = entity(r[0]);
    if (p && p->parent == r[1]) return bad();
  }
  if (type == BS_SKC_COINCIDENT) {
    const Entity *a = entity(r[0]), *b = entity(r[1]);
    if (a && b && a->parent && a->parent == b->parent) return bad();
  }
  *out = r;
  return Status::Ok();
}

static bool circleLike(const Sketch& s, int64_t id) {
  const Entity* e = id > 0 ? s.entity(id) : nullptr;
  return e && (e->type == Circle || e->type == Arc);
}
static void lineEnds(const Sketch& s, int64_t id, double* x1, double* y1, double* x2, double* y2) {
  if (id == BS_SK_H_AXIS) { *x1 = 0; *y1 = 0; *x2 = 1; *y2 = 0; return; }
  if (id == BS_SK_V_AXIS) { *x1 = 0; *y1 = 0; *x2 = 0; *y2 = 1; return; }
  const Entity* e = s.entity(id);
  s.pointXY(e->pts[0], x1, y1);
  s.pointXY(e->pts[1], x2, y2);
}

void Sketch::initOrientation(Constraint& c) const {
  auto isLine = [&](int64_t id) {
    if (id == BS_SK_H_AXIS || id == BS_SK_V_AXIS) return true;
    const Entity* e = entity(id);
    return e && e->type == Line;
  };
  double x1, y1, x2, y2, px, py;
  switch (c.type) {
    case BS_SKC_TANGENT: {
      const Entity* b = entity(c.refs[1]);
      double cx, cy;
      pointXY(b->pts[0], &cx, &cy);
      if (isLine(c.refs[0])) {
        lineEnds(*this, c.refs[0], &x1, &y1, &x2, &y2);
        c.data[0] = ((x2 - x1) * (cy - y1) - (y2 - y1) * (cx - x1)) > 0 ? 1 : 0;
      } else {
        const Entity* a = entity(c.refs[0]);
        double ax, ay;
        pointXY(a->pts[0], &ax, &ay);
        double d = std::hypot(cx - ax, cy - ay);
        c.data[1] = (d < a->r || d < b->r) ? 1 : 0;
      }
      break;
    }
    case BS_SKC_DISTANCE:
      if (c.nrefs == 2 && circleLike(*this, c.refs[0]) && circleLike(*this, c.refs[1])) {
        // Two circles (0.25): the meaning is fixed by how they lie now.
        // data[0]: 1 concentric (difference of radii), 2 crossing (between centres),
        // 3 apart (gap between them), 4 one inside the other (smallest gap inside);
        // data[1] = 1 when refs[0] is the bigger one (modes 1 and 4).
        const Entity *a = entity(c.refs[0]), *b = entity(c.refs[1]);
        double ax, ay, bx, by;
        pointXY(a->pts[0], &ax, &ay);
        pointXY(b->pts[0], &bx, &by);
        double d = std::hypot(bx - ax, by - ay), tol = 1e-6 * std::max(1.0, std::max(a->r, b->r));
        c.data[1] = a->r >= b->r ? 1 : 0;
        if (d <= tol) c.data[0] = 1;
        else if (d >= a->r + b->r) c.data[0] = 3;
        else if (d <= std::abs(a->r - b->r)) c.data[0] = 4;
        else c.data[0] = 2;
        break;
      }
      if (c.nrefs == 2 && isLine(c.refs[1])) {
        if (isLine(c.refs[0])) {
          lineEnds(*this, c.refs[1], &px, &py, &x2, &y2);  // l2.p1
          lineEnds(*this, c.refs[0], &x1, &y1, &x2, &y2);
        } else {
          pointXY(c.refs[0], &px, &py);
          lineEnds(*this, c.refs[1], &x1, &y1, &x2, &y2);
        }
        c.data[0] = ((x2 - x1) * (py - y1) - (y2 - y1) * (px - x1)) > 0 ? 1 : 0;
      }
      break;
    case BS_SKC_DISTANCE_X:
    case BS_SKC_DISTANCE_Y: {
      if (c.nrefs == 1) lineEnds(*this, c.refs[0], &x1, &y1, &x2, &y2);
      else { pointXY(c.refs[0], &x1, &y1); pointXY(c.refs[1], &x2, &y2); }
      double d = c.type == BS_SKC_DISTANCE_X ? x2 - x1 : y2 - y1;
      c.data[0] = d < 0 ? -1 : 1;
      break;
    }
    case BS_SKC_ANGLE: {
      double ax1, ay1, ax2, ay2;
      lineEnds(*this, c.refs[0], &ax1, &ay1, &ax2, &ay2);
      lineEnds(*this, c.refs[1], &x1, &y1, &x2, &y2);
      double dx1 = ax2 - ax1, dy1 = ay2 - ay1, dx2 = x2 - x1, dy2 = y2 - y1;
      double a = std::atan2(dx1 * dy2 - dy1 * dx2, dx1 * dx2 + dy1 * dy2);
      c.data[0] = a < 0 ? -1 : 1;
      break;
    }
    default:
      break;
  }
}

double Sketch::measure(const Constraint& c) const {
  auto isLine = [&](int64_t id) {
    if (id == BS_SK_H_AXIS || id == BS_SK_V_AXIS) return true;
    const Entity* e = entity(id);
    return e && e->type == Line;
  };
  double x1, y1, x2, y2, px, py;
  switch (c.type) {
    case BS_SKC_DISTANCE:
      if (c.nrefs == 1) {
        lineEnds(*this, c.refs[0], &x1, &y1, &x2, &y2);
        return std::hypot(x2 - x1, y2 - y1);
      }
      if (circleLike(*this, c.refs[0]) && circleLike(*this, c.refs[1])) {
        const Entity *a = entity(c.refs[0]), *b = entity(c.refs[1]);
        double ax, ay, bx, by;
        pointXY(a->pts[0], &ax, &ay);
        pointXY(b->pts[0], &bx, &by);
        double d = std::hypot(bx - ax, by - ay);
        double big = c.data[1] != 0 ? a->r : b->r, small = c.data[1] != 0 ? b->r : a->r;
        switch ((int)c.data[0]) {
          case 1: return big - small;
          case 2: return d;
          case 3: return d - a->r - b->r;
          default: return big - small - d;
        }
      }
      if (isLine(c.refs[1])) {
        if (isLine(c.refs[0])) {
          lineEnds(*this, c.refs[1], &px, &py, &x2, &y2);
          lineEnds(*this, c.refs[0], &x1, &y1, &x2, &y2);
        } else {
          pointXY(c.refs[0], &px, &py);
          lineEnds(*this, c.refs[1], &x1, &y1, &x2, &y2);
        }
        double len = std::hypot(x2 - x1, y2 - y1);
        return len < kEps ? 0 : std::abs((x2 - x1) * (py - y1) - (y2 - y1) * (px - x1)) / len;
      }
      pointXY(c.refs[0], &px, &py);
      if (const Entity* e = entity(c.refs[1]); e && (e->type == Circle || e->type == Arc)) {
        double cx, cy;
        pointXY(e->pts[0], &cx, &cy);
        return std::abs(std::hypot(px - cx, py - cy) - e->r);
      }
      pointXY(c.refs[1], &x2, &y2);
      return std::hypot(x2 - px, y2 - py);
    case BS_SKC_DISTANCE_X:
    case BS_SKC_DISTANCE_Y:
      if (c.nrefs == 1) lineEnds(*this, c.refs[0], &x1, &y1, &x2, &y2);
      else { pointXY(c.refs[0], &x1, &y1); pointXY(c.refs[1], &x2, &y2); }
      return (c.data[0] < 0 ? -1 : 1) * (c.type == BS_SKC_DISTANCE_X ? x2 - x1 : y2 - y1);
    case BS_SKC_RADIUS:
      return entity(c.refs[0])->r;
    case BS_SKC_DIAMETER:
      return 2 * entity(c.refs[0])->r;
    case BS_SKC_ANGLE: {
      double ax1, ay1, ax2, ay2;
      lineEnds(*this, c.refs[0], &ax1, &ay1, &ax2, &ay2);
      lineEnds(*this, c.refs[1], &x1, &y1, &x2, &y2);
      double dx1 = ax2 - ax1, dy1 = ay2 - ay1, dx2 = x2 - x1, dy2 = y2 - y1;
      double a = std::atan2(dx1 * dy2 - dy1 * dx2, dx1 * dx2 + dy1 * dy2);
      return (c.data[0] < 0 ? -1 : 1) * a;
    }
    default:
      return 0;
  }
}

double Sketch::residualOf(const Constraint& c) {
  bool had = cons_.count(c.id) > 0;
  if (!had) cons_[c.id] = c;
  for (auto& [id, k] : cons_)
    if (k.isDimension() && k.driving)
      if (auto v = params_->value(k.paramId)) k.value = *v;
  Solver s(*this);
  s.build();
  double e = s.constraintError(c.id);
  if (!had) cons_.erase(c.id);
  return e < 0 ? 1e300 : e;
}

Status Sketch::commitConstraint(Constraint c, int64_t* out, const json* preState) {
  json own;
  const json* saved = preState;
  if (!saved) own = stateJson(), saved = &own;
  int64_t savedD = params_->nextDNumber();
  // Does the drawing satisfy it already? Then it only counts if it removes freedom.
  bool satisfied = residualOf(c) < 1e-7;
  if (!satisfied) {
    // Implied by the rest, but the drawing lags behind it (an earlier solve failed): bringing the
    // rest into place is enough, a redundant constraint would only stall the solver.
    Solver rest(*this);
    rest.build();
    if (rest.maxError() > 1e-6) {
      SolveInfo again;
      if (runSolve(&again, true) && residualOf(c) < 1e-6) {
        params_->setNextDNumber(savedD);
        info_ = std::move(again);
        refreshDimensionValues();
        touch();
        if (out) *out = 0;
        return Status::Ok();
      }
      restoreState(*saved);
    }
  }
  cons_[c.id] = c;
  SolveInfo info;
  const auto before = ents_;
  bool ok = runSolve(&info, true, c.id);
  // Only a size may make things tiny; a relation that squashes a line means something else was wanted.
  if (ok && !c.isDimension() && collapsedSince(before, 0.02)) ok = false;
  Status err;
  if (ok && satisfied && (info.redundant.count(c.id) || (!info.redundant.empty() && dofWithout(c.id) == info.dof))) {
    err = Status::Err(BS_ERR_REDUNDANT, "Ограничение уже следует из других");
    for (int64_t r : info.redundant)
      if (r != c.id) err.items.push_back({{"constraint", r}});
  } else if (!ok && (info.conflicting.count(c.id) || info.redundant.count(c.id))) {
    err = Status::Err(BS_ERR_OVERCONSTRAINED, "Ограничение конфликтует с существующими");
    std::set<int64_t> with = info.conflicting;
    with.insert(info.redundant.begin(), info.redundant.end());
    for (int64_t r : with)
      if (r != c.id) err.items.push_back({{"constraint", r}});
  } else if (!ok) {
    err = Status::Err(BS_ERR_SOLVE_FAILED, "Геометрия не решается с этим ограничением: линия стянулась бы в точку или другие ограничения не пускают");
  }
  if (!err.ok()) {
    restoreState(*saved);
    params_->setNextDNumber(savedD);
    if (!undo_.empty()) undo_.pop_back();
    return err;
  }
  info_ = std::move(info);
  refreshDimensionValues();
  touch();
  if (out) *out = c.id;
  return Status::Ok();
}

std::vector<std::pair<int32_t, std::vector<int64_t>>> Sketch::expandConstraint(
    int32_t type, const std::vector<int64_t>& in) const {
  using List = std::vector<std::pair<int32_t, std::vector<int64_t>>>;
  std::vector<int64_t> all, pts, lines, round, curves;  // unique, in the order of selection
  for (int64_t id : in) {
    if (std::find(all.begin(), all.end(), id) != all.end()) continue;
    const Entity* e = id > 0 ? entity(id) : nullptr;
    if (!e && id != BS_SK_ORIGIN && id != BS_SK_H_AXIS && id != BS_SK_V_AXIS) return {};
    all.push_back(id);
    EType t = id == BS_SK_ORIGIN ? Point : id < 0 ? Line : e->type;
    (t == Point ? pts : t == Line ? lines : t == Circle || t == Arc ? round : curves).push_back(id);
  }
  const size_t np = pts.size(), nl = lines.size(), nr = round.size(), nc = nl + nr + curves.size();
  List res;
  std::vector<int64_t> tmp;
  if (validateRefs(type, all, &tmp).ok()) return {{type, all}};
  auto chain = [&](const std::vector<int64_t>& v) {  // everything after the first one
    for (size_t k = 1; k < v.size(); ++k) res.push_back({type, {v[0], v[k]}});
  };
  auto onCurve = [&] {
    int64_t c = nl ? lines[0] : nr ? round[0] : curves[0];
    for (int64_t p : pts) res.push_back({BS_SKC_POINT_ON_CURVE, {p, c}});
  };
  switch (type) {
    case BS_SKC_HORIZONTAL:
    case BS_SKC_VERTICAL:
      if (nr || !curves.empty()) break;
      for (int64_t l : lines)
        if (l > 0) res.push_back({type, {l}});
      chain(pts);
      if (np == 1) res.clear();
      break;
    case BS_SKC_PARALLEL:
      if (all.size() == nl) chain(lines);
      break;
    case BS_SKC_PERPENDICULAR:  // a line and a circle: the line looks at the centre
      if (nl == 1 && nr == 1 && all.size() == 2)
        res.push_back({BS_SKC_POINT_ON_CURVE, {entity(round[0])->pts[0], lines[0]}});
      break;
    case BS_SKC_COLLINEAR:
      if (all.size() == nl) chain(lines);
      else if (nl == 1 && np && all.size() == np + 1) onCurve();
      break;
    case BS_SKC_EQUAL:
      if (all.size() == nl) chain(lines);
      else if (all.size() == nr) chain(round);
      break;
    case BS_SKC_COINCIDENT:
      if (all.size() == np) chain(pts);
      else if (nc == 1 && np) onCurve();
      break;
    case BS_SKC_POINT_ON_CURVE:
      if (nc == 1 && np) onCurve();
      break;
    case BS_SKC_CONCENTRIC: {  // centres and points together
      if (nl || all.size() < 2) break;
      std::vector<int64_t> centres;
      bool ok = np <= 1;
      for (int64_t id : all) {
        const Entity* e = id > 0 ? entity(id) : nullptr;
        if (!e || e->type == Point) centres.push_back(id);
        else if (e->type == Spline) ok = false;
        else centres.push_back(e->pts[0]);
      }
      type = BS_SKC_COINCIDENT;
      if (ok) chain(centres);
      break;
    }
    case BS_SKC_FIX:
      for (int64_t id : all)
        if (id > 0) res.push_back({type, {id}});
      break;
    case BS_SKC_SYMMETRIC: {
      // The axis: a built-in one, else the only line among other things, else a construction
      // line, else what was picked last.
      if (all.size() != 3 || !curves.empty()) break;
      int64_t axis = 0;
      auto isAxis = [&](int64_t id) { return id == BS_SK_H_AXIS || id == BS_SK_V_AXIS || id == BS_SK_ORIGIN; };
      if (nl == 1) axis = lines[0];
      else if (np == 1) axis = pts[0];
      for (int64_t id : all)
        if (!axis && isAxis(id)) axis = id;
      if (!axis && nl == 3) {
        int n = 0;
        for (int64_t id : lines)
          if (entity(id)->construction) axis = id, ++n;
        if (n != 1) axis = 0;
      }
      if (!axis) axis = all.back();
      std::vector<int64_t> two;
      for (int64_t id : all)
        if (id != axis) two.push_back(id);
      const Entity *a = two[0] > 0 ? entity(two[0]) : nullptr, *b = two[1] > 0 ? entity(two[1]) : nullptr;
      if (!a || !b) {
        if (two[0] == BS_SK_ORIGIN || two[1] == BS_SK_ORIGIN) res.push_back({type, {two[0], two[1], axis}});
        break;
      }
      if (a->type != b->type) break;
      if (a->type == Point) {
        res.push_back({type, {a->id, b->id, axis}});
        break;
      }
      if (a->type != Line) res.push_back({type, {a->pts[0], b->pts[0], axis}});
      if (a->type == Circle) {
        res.push_back({BS_SKC_EQUAL, {a->id, b->id}});
        break;
      }
      // Ends pair up the way they already lie: mirror one and take the nearer end.
      int k0 = a->type == Line ? 0 : 1;
      double ax, ay, x[2], y[2], mx, my;
      pointXY(a->pts[k0], &ax, &ay);
      for (int k = 0; k < 2; ++k) pointXY(b->pts[k0 + k], &x[k], &y[k]);
      if (std::find(pts.begin(), pts.end(), axis) != pts.end()) {
        double cx, cy;
        pointXY(axis, &cx, &cy);
        mx = 2 * cx - ax, my = 2 * cy - ay;
      } else {
        double x1, y1, x2, y2;
        lineEnds(*this, axis, &x1, &y1, &x2, &y2);
        double dx = x2 - x1, dy = y2 - y1, l2 = std::max(dx * dx + dy * dy, 1e-18);
        double u = ((ax - x1) * dx + (ay - y1) * dy) / l2;
        mx = 2 * (x1 + u * dx) - ax, my = 2 * (y1 + u * dy) - ay;
      }
      bool cross = std::hypot(x[1] - mx, y[1] - my) < std::hypot(x[0] - mx, y[0] - my);
      if (a->type == Arc) cross = std::find(pts.begin(), pts.end(), axis) == pts.end();  // a mirrored arc runs back
      res.push_back({type, {a->pts[k0], b->pts[k0 + (cross ? 1 : 0)], axis}});
      res.push_back({type, {a->pts[k0 + 1], b->pts[k0 + (cross ? 0 : 1)], axis}});
      break;
    }
    default:
      break;
  }
  for (auto& [t, r] : res)
    if (!validateRefs(t, r, &tmp).ok()) return {};
  return res;
}

Status Sketch::addConstraint(int32_t type, const std::vector<int64_t>& refs, int64_t* out, bool autoCreated) {
  auto list = expandConstraint(type, refs);
  if (list.empty()) return addSingleConstraint(type, refs, out, autoCreated);  // for its error
  if (list.size() == 1) return addSingleConstraint(list[0].first, list[0].second, out, autoCreated);
  // One command, one undo step: all of them or none.
  const json pre = stateJson();
  const auto undo = undo_, redo = redo_;
  int64_t first = 0;
  int added = 0;
  Status implied;
  for (auto& [t, r] : list) {
    int64_t id = 0;
    Status s = addSingleConstraint(t, r, &id, autoCreated);
    if (s.code == BS_ERR_REDUNDANT) {
      implied = s;
      continue;
    }
    if (!s.ok()) {
      restoreState(pre);
      undo_ = undo, redo_ = redo;
      return s;
    }
    ++added;
    if (!first) first = id;
  }
  undo_ = undo;
  if (!added) {
    redo_ = redo;
    return implied;
  }
  undo_.push_back(pre);
  if (out) *out = first;
  return Status::Ok();
}

Status Sketch::addSingleConstraint(int32_t type, const std::vector<int64_t>& refsIn, int64_t* out, bool autoCreated) {
  if (type >= 100) return Status::Err(BS_ERR_INVALID_ARG, "Размер создаётся через add_dimension");
  std::vector<int64_t> refs;
  Status s = validateRefs(type, refsIn, &refs);
  if (!s.ok()) return s;
  if (onlyPictures(refs)) return Status::Err(BS_ERR_INVALID_ARG, "Контуры картинки закреплены. Чтобы менять линии по одной, сделайте их обычными");
  pushUndo();
  Constraint c;
  c.id = newId();
  c.type = type;
  c.autoCreated = autoCreated;
  for (size_t k = 0; k < refs.size() && k < 4; ++k) c.refs[c.nrefs++] = refs[k];
  if (type == BS_SKC_COINCIDENT)
    for (int k = 0; k < 2; ++k) {
      double x = 0, y = 0;
      if (c.refs[k] != BS_SK_ORIGIN) pointXY(c.refs[k], &x, &y);
      c.restore.push_back({(double)c.refs[k], x, y});
    }
  initOrientation(c);
  return commitConstraint(c, out, &undo_.back());  // the state just saved for undo
}

Status Sketch::addDimension(int32_t type, const std::vector<int64_t>& refsIn, const char* expr, bool driving,
                            double lx, double ly, int64_t* out) {
  if (type < 100) return Status::Err(BS_ERR_INVALID_ARG, "Это не размер");
  std::vector<int64_t> refs;
  Status s = validateRefs(type, refsIn, &refs);
  if (!s.ok()) return s;
  if (onlyPictures(refs)) driving = false;  // it can only be measured
  Constraint c;
  c.id = newId();
  c.type = type;
  c.driving = driving;
  c.lx = lx;
  c.ly = ly;
  for (size_t k = 0; k < refs.size() && k < 4; ++k) c.refs[c.nrefs++] = refs[k];
  initOrientation(c);
  double measured = measure(c);
  int32_t dk = dimKindOf(type);
  std::string text = (expr && *expr && driving) ? std::string(expr) : literalQuantity(measured, dk, params_->units());
  // Validate the expression before touching anything (forward refs in this feature's context).
  Quantity q;
  Status es = params_->evalExpr(text, owner_, dk, &q);
  if (!es.ok()) return es;
  if (driving && q.v <= 0 && type != BS_SKC_ANGLE && type != BS_SKC_DISTANCE_X && type != BS_SKC_DISTANCE_Y)
    return Status::Err(BS_ERR_INVALID_ARG, "Размер должен быть больше нуля");
  pushUndo();
  const json& pre = undo_.back();
  int64_t savedD = params_->nextDNumber();
  int64_t pid = 0;
  s = params_->add("", text, "", ParamKind::Dimension, owner_, dk, &pid);
  if (!s.ok()) {
    if (!undo_.empty()) undo_.pop_back();
    return s;
  }
  c.paramId = pid;
  c.value = driving ? q.v : measured;
  Status r = commitConstraint(c, out, &pre);
  if (!r.ok()) params_->setNextDNumber(savedD);
  return r;
}

Status Sketch::setDimensionExpr(int64_t cid, const std::string& expr) {
  auto it = cons_.find(cid);
  if (it == cons_.end() || !it->second.isDimension()) return Status::Err(BS_ERR_NOT_FOUND, "Размер не найден");
  // A size copied onto a linked pattern copy follows its source: editing it edits the source.
  if (it->second.pattern && pats_.count(it->second.pattern)) {
    const Param* p = params_->get(it->second.paramId);
    if (p && p->expr.references().size() == 1)
      for (auto& [sid, sc] : cons_)
        if (sc.paramId == p->expr.references()[0] && sid != cid) return setDimensionExpr(sid, expr);
  }
  Constraint& c = it->second;
  if (!c.driving) return Status::Err(BS_ERR_STATE, "Справочный размер нельзя изменить");
  Quantity q;
  Status es = params_->evalExpr(expr, owner_, dimKindOf(c.type), &q);
  if (!es.ok()) return es;
  pushUndo();
  const json& saved = undo_.back();
  Status s = params_->setExpr(c.paramId, expr);
  if (!s.ok()) {
    undo_.pop_back();
    return s;
  }
  refreshDimensionValues();
  SolveInfo info;
  if (!runSolve(&info, true)) {
    restoreState(saved);
    undo_.pop_back();
    return Status::Err(BS_ERR_SOLVE_FAILED, "Геометрия не решается с этим значением");
  }
  info_ = std::move(info);
  refreshDimensionValues();
  touch();
  return Status::Ok();
}

Status Sketch::setDimensionDriving(int64_t cid, bool driving) {
  auto it = cons_.find(cid);
  if (it == cons_.end() || !it->second.isDimension()) return Status::Err(BS_ERR_NOT_FOUND, "Размер не найден");
  if (it->second.driving == driving) return Status::Ok();
  if (driving && onlyPictures({it->second.refs.begin(), it->second.refs.begin() + it->second.nrefs}))
    return Status::Err(BS_ERR_INVALID_ARG, "Контуры картинки закреплены. Чтобы менять линии по одной, сделайте их обычными");
  pushUndo();
  Constraint c = it->second;
  if (!driving) {
    it->second.driving = false;
    solve();
    return Status::Ok();
  }
  // Becoming driving: keep the current measured value, check for conflicts.
  json pre = stateJson();
  c.driving = true;
  c.value = measure(c);
  params_->setExpr(c.paramId, literalQuantity(c.value, dimKindOf(c.type), params_->units()));
  cons_.erase(cid);
  return commitConstraint(c, nullptr, &pre);
}

Status Sketch::setDimensionLabel(int64_t cid, double x, double y) {
  auto it = cons_.find(cid);
  if (it == cons_.end()) return Status::Err(BS_ERR_NOT_FOUND, "Размер не найден");
  if (it->second.lx == x && it->second.ly == y) return Status::Ok();  // no move, no undo step
  pushUndo();  // a label move is its own undo step (0.24)
  it = cons_.find(cid);
  it->second.lx = x;
  it->second.ly = y;
  touch();
  return Status::Ok();
}

Status Sketch::deleteConstraints(const std::vector<int64_t>& idsIn) {
  for (int64_t id : idsIn)
    if (!cons_.count(id)) return Status::Err(BS_ERR_NOT_FOUND, "Ограничение не найдено");
  // A constraint of a linked pattern's source goes together with its copies on the other instances.
  std::set<int64_t> del(idsIn.begin(), idsIn.end());
  for (auto& [cid, c] : cons_)
    if (c.pattern && c.origin && del.count(c.origin) && pats_.count(c.pattern)) del.insert(cid);
  std::vector<int64_t> ids(del.begin(), del.end());
  pushUndo();
  std::vector<std::array<double, 3>> back;
  for (int64_t id : ids) {
    for (auto& r : cons_[id].restore) back.push_back(r);
    if (cons_[id].paramId) params_->remove(cons_[id].paramId, true);
    cons_.erase(id);
  }
  // Joined points go back to where they were before the join (0.25).
  for (auto& r : back) {
    auto it = ents_.find((int64_t)r[0]);
    if (it != ents_.end() && it->second.type == Point && !it->second.external) {
      it->second.x = r[1];
      it->second.y = r[2];
    }
  }
  solve();
  return Status::Ok();
}

std::vector<int32_t> Sketch::applicableConstraints(const std::vector<int64_t>& ids) const {
  std::vector<int32_t> all = {BS_SKC_COINCIDENT, BS_SKC_HORIZONTAL, BS_SKC_VERTICAL,  BS_SKC_PARALLEL,
                              BS_SKC_PERPENDICULAR, BS_SKC_TANGENT, BS_SKC_EQUAL,   BS_SKC_CONCENTRIC,
                              BS_SKC_MIDPOINT, BS_SKC_SYMMETRIC, BS_SKC_COLLINEAR,  BS_SKC_POINT_ON_CURVE,
                              BS_SKC_FIX,     BS_SKC_DISTANCE,  BS_SKC_DISTANCE_X, BS_SKC_DISTANCE_Y,
                              BS_SKC_RADIUS,  BS_SKC_DIAMETER,  BS_SKC_ANGLE};
  std::vector<int32_t> out;
  for (int32_t t : all) {
    std::vector<int64_t> tmp;
    if (validateRefs(t, ids, &tmp).ok() || (t < 100 && !expandConstraint(t, ids).empty())) out.push_back(t);
  }
  return out;
}

// ------------------------------------------------------------------ solving

void Sketch::refreshDimensionValues() {
  for (auto& [id, c] : cons_) {
    if (!c.isDimension()) continue;
    if (c.driving) {
      if (auto v = params_->value(c.paramId)) c.value = *v;
    } else {
      c.value = measure(c);
    }
  }
}

// Has a curve that had a size shrunk to nothing?
bool Sketch::collapsedSince(const std::map<int64_t, Entity>& before, double ratio) const {
  auto len = [](const std::map<int64_t, Entity>& m, const Entity& e) {
    const Entity &a = m.at(e.pts[0]), &b = m.at(e.pts[1]);
    return std::hypot(a.x - b.x, a.y - b.y);
  };
  for (auto& [id, e] : ents_) {
    auto it = before.find(id);
    if (it == before.end() || e.external) continue;
    double was = 0, now = 0;
    if (e.type == Line) was = len(before, it->second), now = len(ents_, e);
    else if (e.type == Circle || e.type == Arc) was = it->second.r, now = e.r;
    else continue;
    if (was > 1e-6 && (now < 1e-6 || now < was * ratio)) return true;
  }
  return false;
}

int32_t Sketch::dofWithout(int64_t cid) {
  auto node = cons_.extract(cid);
  Solver s(*this);
  s.build();
  SolveInfo info;
  s.diagnose(&info);
  cons_.insert(std::move(node));
  return info.dof;
}

namespace {
constexpr double kHolds = 1e-8;  // constraint error of a solved sketch
}

bool Sketch::approach(int64_t turning) {
  if (turning) {
    Solver a(*this);
    a.build(nullptr, turning);
    if (!a.follow()) return false;
    a.writeBack();
  }
  {
    Solver s(*this);
    s.build();
    if (s.maxError() < kHolds) return true;
    if (!s.follow()) return false;
    s.writeBack();
  }
  Solver s(*this);
  s.build();
  return s.maxError() < kHolds * 100;
}

bool Sketch::runSolve(SolveInfo* info, bool diagnose, int64_t turning) {
  for (auto& [id, c] : cons_)
    if (c.isDimension() && c.driving)
      if (auto v = params_->value(c.paramId)) c.value = *v;
  const auto t0 = std::chrono::steady_clock::now();
  auto s = std::make_unique<Solver>(*this);
  s->build();
  bool ok = s->maxError() < kHolds;
  if (!ok) {
    const auto before = ents_;
    const auto consBefore = cons_;  // point-on-spline parameters
    auto attempt = [&](int64_t turn) {
      if (!approach(turn)) return false;
      s = std::make_unique<Solver>(*this);
      s->build();
      return true;
    };
    auto rewind = [&] { ents_ = before, cons_ = consBefore; };
    ok = turning && attempt(turning);
    if (!ok) rewind(), ok = attempt(0);
    if (!ok && !movable_.empty()) {
      rewind();
      movable_.clear();
      ok = attempt(turning);
      if (!ok) rewind(), ok = attempt(0);
    }
    if (!ok) {  // PlaneGCS itself; a solution with a line squashed to a point is not one
      rewind();
      s = std::make_unique<Solver>(*this);
      s->build();
      ok = s->solve(diagnose, info);
      if (ok) {
        Solver check(*this);
        check.build();
        ok = check.maxError() < 1e-5 && !collapsedSince(before, 1e-4);
        if (!ok) {
          rewind();
          if (info) info->status = BS_SOLVE_FAILED;
        }
      }
      return ok;
    }
  }
  if (info) {
    if (diagnose) {
      s->diagnose(info);
      // Everything holds on this geometry: what PlaneGCS calls a conflict is a repetition.
      info->redundant.insert(info->conflicting.begin(), info->conflicting.end());
      info->conflicting.clear();
      // PlaneGCS flags a constraint when any of its equations repeats: two points that already
      // slide along one circle still need their join. Only what removes no freedom is redundant.
      if (info->redundant.size() <= 8)
        for (auto it = info->redundant.begin(); it != info->redundant.end();)
          it = cons_.count(*it) && dofWithout(*it) > info->dof ? info->redundant.erase(it) : std::next(it);
    }
    info->status = !info->conflicting.empty() ? BS_SOLVE_CONFLICT : info->dof > 0 ? BS_SOLVE_UNDER : BS_SOLVE_OK;
    info->ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  }
  return true;
}

void Sketch::refreshPatternFunctions() {
  bool changed = false;
  for (auto& [id, p] : pats_) {
    if (!p.mods.any() || p.vars.size() != p.copies.size()) continue;
    std::vector<ModValue> mv;
    if (!evalArrayMods(p.mods, p.vars, params_, owner_, &mv).ok()) continue;
    const std::vector<ModValue> old = std::move(p.mv);
    p.mv = std::move(mv);
    for (size_t k = 0; k < p.mv.size(); ++k) {
      const ModValue a = k < old.size() ? old[k] : ModValue{}, &b = p.mv[k];
      changed |= a.s != b.s || a.a != b.a || a.x != b.x || a.y != b.y;
    }
    if (p.kind != 0) continue;
    // The step of a grid is read off its first copies: they move with their own functions, or the
    // step would make up for the change.
    auto offsetOf = [&](const ModValue& m) {
      const double c = std::cos(m.a) * m.s, s = std::sin(m.a) * m.s;
      return std::array<double, 2>{(1 - c) * p.pvx + s * p.pvy + m.x, -s * p.pvx + (1 - c) * p.pvy + m.y};
    };
    for (size_t k = 0; k < p.copies.size(); ++k) {
      if (std::abs(p.coef[k][0]) + std::abs(p.coef[k][1]) != 1) continue;
      const auto a = offsetOf(k < old.size() ? old[k] : ModValue{}), b = offsetOf(p.mod(k));
      if (a == b) continue;
      std::set<int64_t> pts;
      for (int64_t id : p.copies[k])
        if (const Entity* e = entity(id)) {
          if (e->type == Point) pts.insert(id);
          else for (int64_t q : pointsOf(*e)) pts.insert(q);
        }
      for (int64_t q : pts) ents_[q].x += b[0] - a[0], ents_[q].y += b[1] - a[1];
    }
  }
  if (changed) {  // copies without constraints of their own are placed when the solution is written
    Solver s(*this);
    s.build();
    s.writeBack();
  }
}

void Sketch::solve() {
  refreshPatternFunctions();
  SolveInfo info;
  runSolve(&info, true);
  info_ = std::move(info);
  refreshDimensionValues();
  // Reference dimensions publish their measured value as a parameter.
  for (auto& [id, c] : cons_) {
    if (!c.isDimension() || c.driving || !c.paramId) continue;
    auto v = params_->value(c.paramId);
    if (!v || std::abs(*v - c.value) > 1e-9)
      params_->setExpr(c.paramId, literalQuantity(c.value, dimKindOf(c.type), params_->units()));
  }
  touch();
}

void Sketch::onParamsChanged() {
  // Projections catch up only when the model is computed again: until then the new sizes may not
  // fit them. Remember where the sketch held, to go on from there (syncExternals).
  bool live = false;
  for (auto& [id, e] : ents_) live |= e.external && !e.parent && !e.source.empty();
  if (live && !(held_.revision == revision_ && !held_.ents.empty())) held_ = holdNow();
  solve();
  held_.revision = revision_;
}

void Sketch::analyze() {
  SolveInfo info;
  runSolve(&info, true);
  info_ = std::move(info);
  refreshDimensionValues();
  touch();
}

// ------------------------------------------------------------------ drag

Status Sketch::dragBegin(const std::vector<int64_t>& ids, double x, double y) {
  if (drag_) return Status::Err(BS_ERR_STATE, "Перетаскивание уже идёт");
  if (ids.empty()) return Status::Err(BS_ERR_INVALID_ARG, "Нечего перетаскивать");
  auto d = std::make_unique<Drag>();
  d->saved = stateJson();
  d->pictures = picturesOf(ids);
  if (!d->pictures.empty()) {
    std::vector<int64_t> all = ids;
    wholePictures(all);
    for (int64_t id : all) {
      const Entity* e = entity(id);
      if (!e || e->external) continue;
      if (e->type == Point) d->base[id] = {e->x, e->y};
      for (int64_t p : pointsOf(*e)) d->base[p] = {ents_[p].x, ents_[p].y};
    }
    d->from = {x, y};
    drag_ = std::move(d);
    return Status::Ok();
  }
  std::set<int64_t> pointsToMove;
  bool edgeDrag = false;
  for (int64_t id : ids) {
    const Entity* e = entity(id);
    if (!e) return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
    if (e->external) continue;
    if (e->type == Point) {
      pointsToMove.insert(id);
    } else if (e->type == Line) {
      pointsToMove.insert(e->pts[0]);
      pointsToMove.insert(e->pts[1]);
    } else if (ids.size() == 1 && e->type != Spline) {
      // Single circle/arc/ellipse: the edge follows the finger (radius changes).
      d->targets.push_back({id, x, y});
      d->offsets.push_back({0, 0});
      edgeDrag = true;
    } else {
      for (int64_t p : pointsOf(*e)) pointsToMove.insert(p);
    }
  }
  (void)edgeDrag;
  for (int64_t pid : pointsToMove) {
    const Entity& p = ents_[pid];
    d->targets.push_back({pid, p.x, p.y});
    d->offsets.push_back({p.x - x, p.y - y});
  }
  if (d->targets.empty()) return Status::Err(BS_ERR_INVALID_ARG, "Элемент нельзя перетаскивать");
  d->solver = std::make_unique<Solver>(*this);
  d->solver->build(&d->targets);
  drag_ = std::move(d);
  return Status::Ok();
}

Status Sketch::dragMove(double x, double y) {
  if (!drag_) return Status::Err(BS_ERR_STATE, "Перетаскивание не начато");
  if (!drag_->pictures.empty()) {
    const auto before = ents_;
    drag_->by = {x - drag_->from[0], y - drag_->from[1]};
    for (auto& [id, p] : drag_->base) ents_[id].x = p[0] + drag_->by[0], ents_[id].y = p[1] + drag_->by[1];
    SolveInfo info = info_;
    if (!cons_.empty() && !runSolve(&info, false)) {
      ents_ = before;
      return Status::Err(BS_ERR_SOLVE_FAILED, "Не удалось решить");
    }
    info_.ms = info.ms;
    refreshDimensionValues();
    touch();
    return Status::Ok();
  }
  for (size_t i = 0; i < drag_->targets.size(); ++i)
    drag_->solver->setTarget(i, x + drag_->offsets[i][0], y + drag_->offsets[i][1]);
  SolveInfo info = info_;
  const auto before = ents_;
  const auto consBefore = cons_;
  bool ok = drag_->solver->solve(false, &info);
  info_.ms = info.ms;
  // The target pulls harder than a badly placed constraint holds: a frame that breaks one or
  // squashes a line is dropped, the geometry waits where it was for a better one.
  if (ok && (drag_->solver->maxError() > 1e-5 || collapsedSince(before, 1e-3))) {
    ents_ = before, cons_ = consBefore;
    drag_->solver = std::make_unique<Solver>(*this);
    drag_->solver->build(&drag_->targets);
    ok = false;
  }
  if (!ok) return Status::Err(BS_ERR_SOLVE_FAILED, "Не удалось решить");
  refreshDimensionValues();
  touch();
  return Status::Ok();
}

Status Sketch::dragEnd(bool commit) {
  if (!drag_) return Status::Err(BS_ERR_STATE, "Перетаскивание не начато");
  json saved = std::move(drag_->saved);
  const auto pictures = drag_->pictures;
  const auto by = drag_->by;
  drag_.reset();
  if (commit) {
    for (int64_t p : pictures) placePicture(p, by[0], by[1], 0, 0, 0, 1);
    undo_.push_back(std::move(saved));
    redo_.clear();
    solve();
  } else {
    restoreState(saved);
  }
  return Status::Ok();
}

// ------------------------------------------------------------------ snapshot

const bs_sk_snapshot* Sketch::snapshot() {
  if (!snapDirty_) return &snap_;
  snapEnts_.clear();
  snapCons_.clear();
  std::set<int64_t> fixed, conflictEnts;
  for (auto& [id, c] : cons_) {
    if (c.type == BS_SKC_FIX) fixed.insert(c.refs[0]);
    if (info_.conflicting.count(id))
      for (int k = 0; k < c.nrefs; ++k) conflictEnts.insert(c.refs[k]);
  }
  // Built-in references.
  {
    bs_sk_entity o{};
    o.id = BS_SK_ORIGIN;
    o.type = BS_SK_POINT;
    o.flags = BS_SKE_EXTERNAL | BS_SKE_FULLY_CONSTRAINED;
    snapEnts_.push_back(o);
    bs_sk_entity h{};
    h.id = BS_SK_H_AXIS;
    h.type = BS_SK_LINE;
    h.flags = BS_SKE_EXTERNAL | BS_SKE_FULLY_CONSTRAINED | BS_SKE_CONSTRUCTION;
    h.pts[0] = BS_SK_ORIGIN;
    h.g[2] = 1;
    snapEnts_.push_back(h);
    bs_sk_entity v = h;
    v.id = BS_SK_V_AXIS;
    v.g[2] = 0;
    v.g[3] = 1;
    snapEnts_.push_back(v);
  }
  auto merged = mergedPoints();
  for (auto& [id, e] : ents_) {
    bs_sk_entity s{};
    s.id = id;
    s.type = e.type;
    if (merged.count(id)) s.flags |= BS_SKE_MERGED;
    const Entity* owner = e.parent ? entity(e.parent) : nullptr;
    if (e.construction || (owner && owner->construction)) s.flags |= BS_SKE_CONSTRUCTION;
    if (info_.fullyConstrained.count(id)) s.flags |= BS_SKE_FULLY_CONSTRAINED;
    if (e.external) s.flags |= BS_SKE_EXTERNAL;
    if (e.picture) s.flags |= BS_SKE_PICTURE;
    if (e.broken || (owner && owner->broken)) s.flags |= BS_SKE_BROKEN;
    if (e.passive || (owner && owner->passive)) s.flags |= BS_SKE_PASSIVE;
    if (conflictEnts.count(id)) s.flags |= BS_SKE_CONFLICT;
    if (fixed.count(id) || (owner && fixed.count(owner->id))) s.flags |= BS_SKE_FIXED;
    if (e.parent) s.flags |= BS_SKE_DEPENDENT;
    for (int k = 0; k < 3; ++k) s.pts[k] = e.pts[k];
    double px, py;
    switch (e.type) {
      case Point:
        s.g[0] = e.x;
        s.g[1] = e.y;
        break;
      case Line:
        pointXY(e.pts[0], &s.g[0], &s.g[1]);
        pointXY(e.pts[1], &s.g[2], &s.g[3]);
        break;
      case Circle:
        pointXY(e.pts[0], &px, &py);
        s.g[0] = px;
        s.g[1] = py;
        s.g[2] = e.r;
        break;
      case Arc:
        pointXY(e.pts[0], &px, &py);
        s.g[0] = px;
        s.g[1] = py;
        s.g[2] = e.r;
        s.g[3] = e.a0;
        s.g[4] = e.a1;
        break;
      case Ellipse:
      case EllipseArc:
        pointXY(e.pts[0], &px, &py);
        s.g[0] = px;
        s.g[1] = py;
        s.g[2] = e.r;
        s.g[3] = e.r2;
        s.g[4] = e.rot;
        s.g[5] = e.type == EllipseArc ? e.a0 : 0;
        break;
      case Spline:
        break;
    }
    snapEnts_.push_back(s);
  }
  for (auto& [id, c] : cons_) {
    bs_sk_constraint s{};
    s.id = id;
    s.type = c.type;
    if (c.driving) s.flags |= BS_SKC_F_DRIVING;
    if (info_.conflicting.count(id)) s.flags |= BS_SKC_F_CONFLICT;
    if (info_.redundant.count(id)) s.flags |= BS_SKC_F_REDUNDANT;
    if (c.autoCreated) s.flags |= BS_SKC_F_AUTO;
    if (c.pattern && pats_.count(c.pattern)) s.flags |= BS_SKC_F_PATTERN;
    if (c.paramId) {
      const Param* p = params_->get(c.paramId);
      if (p && !p->expr.isLiteral()) s.flags |= BS_SKC_F_FORMULA;
    }
    for (int k = 0; k < 4; ++k) s.refs[k] = c.refs[k];
    s.nrefs = c.nrefs;
    s.value = c.value;
    s.label_x = c.lx;
    s.label_y = c.ly;
    s.param_id = c.paramId;
    snapCons_.push_back(s);
  }
  snap_.revision = revision_;
  snap_.solve_status = info_.status;
  snap_.dof = info_.dof;
  snap_.n_entities = (int32_t)snapEnts_.size();
  snap_.n_constraints = (int32_t)snapCons_.size();
  snap_.entities = snapEnts_.data();
  snap_.constraints = snapCons_.data();
  snap_.solve_ms = info_.ms;
  snapDirty_ = false;
  return &snap_;
}

json Sketch::dimensionsJson() const {
  json arr = json::array();
  for (auto& [id, c] : cons_) {
    if (!c.isDimension()) continue;
    const Param* p = params_->get(c.paramId);
    int32_t dk = dimKindOf(c.type);
    double shown = c.type == BS_SKC_DISTANCE_X || c.type == BS_SKC_DISTANCE_Y ? std::abs(c.value) : c.value;
    arr.push_back({{"id", id},
                   {"type", constraintTypeName(c.type)},
                   {"param_id", c.paramId},
                   {"name", p ? p->name : ""},
                   {"expr", p ? p->expr.source() : ""},
                   {"value", c.value},
                   {"display", formatQuantity(shown, dk, params_->units())},
                   {"driving", c.driving},
                   {"formula", p && !p->expr.isLiteral()},
                   {"error", p && !p->ok ? json(p->error.message) : json(nullptr)}});
  }
  return arr;
}

// ------------------------------------------------------------------ undo / persistence

json Sketch::stateJson() const {
  json params = json::array();
  for (auto& [id, p] : params_->all())
    if (p.owner == owner_) params.push_back(params_->paramToJson(p));
  return {{"sketch", toJson()}, {"params", params}};
}

void Sketch::restoreState(const json& j) {
  std::vector<int64_t> owned;
  for (auto& [id, p] : params_->all())
    if (p.owner == owner_) owned.push_back(id);
  for (int64_t id : owned) params_->erase(id);
  for (auto& p : j.at("params")) params_->restoreParam(p);
  params_->evaluateAll();
  fromJson(j.at("sketch"));
  solve();
}

void Sketch::pushUndo() {
  undo_.push_back(stateJson());
  if (undo_.size() > 200) undo_.erase(undo_.begin());
  redo_.clear();
}

bool Sketch::undo() {
  if (undo_.empty() || drag_) return false;
  redo_.push_back(stateJson());
  json s = std::move(undo_.back());
  undo_.pop_back();
  restoreState(s);
  return true;
}

bool Sketch::redo() {
  if (redo_.empty() || drag_) return false;
  undo_.push_back(stateJson());
  json s = std::move(redo_.back());
  redo_.pop_back();
  restoreState(s);
  return true;
}

json Sketch::toJson() const {
  json ents = json::array();
  std::set<int64_t> packed;
  json pictures = pics_.empty() ? json() : picturesToJson(&packed);
  for (auto& [id, e] : ents_) {
    if (packed.count(id)) continue;
    json j = {{"id", id}, {"type", etypeName(e.type)}};
    if (e.construction) j["construction"] = true;
    if (e.external) j["external"] = true;
    if (!e.source.empty()) j["source"] = e.source;
    if (e.broken) j["broken"] = true;
    if (e.passive) j["passive"] = true;
    if (e.parent) j["parent"] = e.parent;
    if (e.picture) j["picture"] = e.picture;
    if (e.side) j["side"] = e.side;
    switch (e.type) {
      case Point: j["x"] = e.x; j["y"] = e.y; break;
      case Line: j["pts"] = {e.pts[0], e.pts[1]}; break;
      case Circle: j["pts"] = {e.pts[0]}; j["r"] = e.r; break;
      case Arc: j["pts"] = {e.pts[0], e.pts[1], e.pts[2]}; j["r"] = e.r; j["a0"] = e.a0; j["a1"] = e.a1; break;
      case Ellipse:
      case EllipseArc:
        j["pts"] = e.type == Ellipse ? json{e.pts[0]} : json{e.pts[0], e.pts[1], e.pts[2]};
        j["r"] = e.r, j["r2"] = e.r2, j["rot"] = e.rot;
        if (e.type == EllipseArc) j["a0"] = e.a0, j["a1"] = e.a1;
        break;
      case Spline:
        j["poles"] = e.poles, j["weights"] = e.weights, j["knots"] = e.knots, j["mults"] = e.mults;
        j["degree"] = e.degree;
        break;
    }
    ents.push_back(j);
  }
  json cons = json::array();
  for (auto& [id, c] : cons_) {
    json j = {{"id", id}, {"type", constraintTypeName(c.type)},
              {"refs", std::vector<int64_t>(c.refs.begin(), c.refs.begin() + c.nrefs)}};
    if (c.isDimension()) {
      j["driving"] = c.driving;
      j["param"] = c.paramId;
      j["label"] = {c.lx, c.ly};
    }
    if (c.autoCreated) j["auto"] = true;
    if (c.pattern) j["pattern"] = c.pattern;
    if (c.origin) j["origin"] = c.origin;
    if (c.data[0] != 0 || c.data[1] != 0) j["data"] = {c.data[0], c.data[1]};
    if (!c.restore.empty()) {
      json rs = json::array();
      for (auto& r : c.restore) rs.push_back({(int64_t)r[0], r[1], r[2]});
      j["restore"] = rs;
    }
    cons.push_back(j);
  }
  json r = {{"entities", ents}, {"constraints", cons}};
  if (!pics_.empty()) r["pictures"] = std::move(pictures);
  if (!pats_.empty()) {
    json pa = json::array();
    for (auto& [id, p] : pats_) {
      json c = json::array();
      for (auto& x : p.coef) c.push_back({x[0], x[1]});
      json jp = {{"id", id}, {"kind", p.kind}, {"src", p.src}, {"copies", p.copies}, {"coef", c},
                 {"center", p.center}, {"count", p.count}, {"step", p.step}, {"anchors", p.anchors}};
      if (!p.def.is_null()) jp["def"] = p.def;
      if (p.start != 0) jp["start"] = p.start;
      if (p.pvx != 0 || p.pvy != 0) jp["pivot"] = {p.pvx, p.pvy};
      if (!p.mv.empty()) {
        json mv = json::array();
        for (auto& m : p.mv) mv.push_back({m.s, m.a, m.x, m.y, m.z});
        jp["mv"] = mv;
      }
      if (!p.vars.empty()) {
        json names = json::array(), rows = json::array();
        for (auto& v : p.vars[0]) names.push_back({v.first, v.second.dim.L, v.second.dim.A});
        for (auto& row : p.vars) {
          json r = json::array();
          for (auto& v : row) r.push_back(v.second.v);
          rows.push_back(r);
        }
        jp["vars"] = {{"names", names}, {"rows", rows}};
      }
      pa.push_back(jp);
    }
    r["patterns"] = pa;
  }
  return r;
}

Status Sketch::fromJson(const json& j) {
  ents_.clear();
  cons_.clear();
  pats_.clear();
  pics_.clear();
  try {
    if (j.contains("pictures")) picturesFromJson(j["pictures"]);
    for (auto& je : j.at("entities")) {
      Entity e;
      e.id = je.at("id").get<int64_t>();
      e.type = etypeFromName(je.at("type").get<std::string>());
      e.construction = je.value("construction", false);
      e.external = je.value("external", false);
      e.source = je.value("source", "");
      e.broken = je.value("broken", false);
      e.passive = je.value("passive", false);
      e.parent = je.value("parent", (int64_t)0);
      e.picture = je.value("picture", (int64_t)0);
      e.side = je.value("side", (int8_t)0);
      e.x = je.value("x", 0.0);
      e.y = je.value("y", 0.0);
      e.r = je.value("r", 0.0);
      e.a0 = je.value("a0", 0.0);
      e.a1 = je.value("a1", 0.0);
      e.r2 = je.value("r2", 0.0);
      e.rot = je.value("rot", 0.0);
      if (e.type == Spline) {
        e.poles = je.at("poles").get<std::vector<int64_t>>();
        e.weights = je.at("weights").get<std::vector<double>>();
        e.knots = je.at("knots").get<std::vector<double>>();
        e.mults = je.at("mults").get<std::vector<int32_t>>();
        e.degree = je.value("degree", 3);
        if (e.poles.size() < 2) continue;
        e.pts[0] = e.poles.front();
        e.pts[1] = e.poles.back();
      }
      if (je.contains("pts")) {
        int k = 0;
        for (auto& p : je["pts"]) if (k < 3) e.pts[k++] = p.get<int64_t>();
      }
      ents_[e.id] = e;
    }
    for (auto& jc : j.at("constraints")) {
      Constraint c;
      c.id = jc.at("id").get<int64_t>();
      c.type = constraintTypeFromName(jc.at("type").get<std::string>());
      if (!c.type) continue;  // unknown type from a newer version: dropped from solving
      for (auto& r : jc.at("refs")) if (c.nrefs < 4) c.refs[c.nrefs++] = r.get<int64_t>();
      c.driving = jc.value("driving", true);
      c.paramId = jc.value("param", (int64_t)0);
      c.autoCreated = jc.value("auto", false);
      c.pattern = jc.value("pattern", (int64_t)0);
      c.origin = jc.value("origin", (int64_t)0);
      if (jc.contains("restore") && jc["restore"].is_array())
        for (auto& r : jc["restore"])
          if (r.is_array() && r.size() == 3)
            c.restore.push_back({(double)r[0].get<int64_t>(), r[1].get<double>(), r[2].get<double>()});
      if (jc.contains("label")) {
        c.lx = jc["label"][0].get<double>();
        c.ly = jc["label"][1].get<double>();
      }
      if (jc.contains("data")) {
        c.data[0] = jc["data"][0].get<double>();
        c.data[1] = jc["data"][1].get<double>();
      }
      cons_[c.id] = c;
    }
    if (j.contains("patterns"))
      for (auto& jp : j["patterns"]) {
        Pattern p;
        p.id = jp.at("id").get<int64_t>();
        p.kind = jp.at("kind").get<int32_t>();
        p.src = jp.at("src").get<std::vector<int64_t>>();
        p.copies = jp.at("copies").get<std::vector<std::vector<int64_t>>>();
        for (auto& c : jp.at("coef")) p.coef.push_back({c[0].get<double>(), c[1].get<double>()});
        p.center = jp.value("center", (int64_t)0);
        p.count = jp.value("count", 0);
        p.step = jp.value("step", 0.0);
        p.anchors = jp.value("anchors", std::vector<int64_t>{});
        if (jp.contains("def")) {
          p.def = jp["def"];
          if (p.def.contains("functions")) p.mods = ArrayMods::fromJson(p.def["functions"]);
        }
        p.start = jp.value("start", 0.0);
        if (jp.contains("pivot")) p.pvx = jp["pivot"][0].get<double>(), p.pvy = jp["pivot"][1].get<double>();
        if (jp.contains("mv"))
          for (auto& m : jp["mv"])
            p.mv.push_back({m[0].get<double>(), m[1].get<double>(), m[2].get<double>(), m[3].get<double>(),
                            m[4].get<double>()});
        if (!p.mv.empty() && p.mv.size() != p.copies.size()) p.mv.clear();
        if (jp.contains("vars")) {
          const json &names = jp["vars"].at("names"), &rows = jp["vars"].at("rows");
          for (auto& r : rows) {
            ArrayVars v;
            for (size_t i = 0; i < names.size(); ++i)
              v.push_back({names[i][0].get<std::string>(),
                           Quantity{r.at(i).get<double>(), {names[i][1].get<int8_t>(), names[i][2].get<int8_t>()}}});
            p.vars.push_back(std::move(v));
          }
          if (p.vars.size() != p.copies.size()) p.vars.clear();
        }
        if (p.coef.size() == p.copies.size()) pats_[p.id] = p;
      }
  } catch (const std::exception& ex) {
    return Status::Err(BS_ERR_FORMAT, std::string("Повреждённые данные скетча: ") + ex.what());
  }
  refreshDimensionValues();
  touch();
  return Status::Ok();
}

}  // namespace bs::sk
