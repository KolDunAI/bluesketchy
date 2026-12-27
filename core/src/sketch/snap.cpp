// Snapping (auto-constraints while drawing) and picking under a finger.
#include <algorithm>
#include <cmath>
#include <functional>
#include <set>

#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr double kPi = 3.14159265358979323846;

double distSeg(double px, double py, double x1, double y1, double x2, double y2, double* qx, double* qy) {
  double dx = x2 - x1, dy = y2 - y1, l2 = dx * dx + dy * dy;
  double t = l2 > 0 ? ((px - x1) * dx + (py - y1) * dy) / l2 : 0;
  t = std::clamp(t, 0.0, 1.0);
  *qx = x1 + t * dx;
  *qy = y1 + t * dy;
  return std::hypot(px - *qx, py - *qy);
}

bool angleInArc(double a, double a0, double a1) {
  double t = std::fmod(a - a0, 2 * kPi);
  if (t < 0) t += 2 * kPi;
  return t <= (a1 - a0) + 1e-12;
}

// Distance from (px,py) to a curve; nearest point in (qx,qy). Infinite if none.
double distCurve(const Sketch& s, const Entity& e, double px, double py, double* qx, double* qy) {
  double x1, y1, x2, y2;
  switch (e.type) {
    case Line:
      s.pointXY(e.pts[0], &x1, &y1);
      s.pointXY(e.pts[1], &x2, &y2);
      return distSeg(px, py, x1, y1, x2, y2, qx, qy);
    case Circle:
    case Arc: {
      double cx, cy;
      s.pointXY(e.pts[0], &cx, &cy);
      double a = std::atan2(py - cy, px - cx);
      if (e.type == Arc && !angleInArc(a, e.a0, e.a1)) {
        // nearest end
        double sx, sy, ex, ey;
        s.pointXY(e.pts[1], &sx, &sy);
        s.pointXY(e.pts[2], &ex, &ey);
        double ds = std::hypot(px - sx, py - sy), de = std::hypot(px - ex, py - ey);
        if (ds < de) { *qx = sx; *qy = sy; return ds; }
        *qx = ex; *qy = ey; return de;
      }
      *qx = cx + e.r * std::cos(a);
      *qy = cy + e.r * std::sin(a);
      return std::abs(std::hypot(px - cx, py - cy) - e.r);
    }
    case Ellipse:
    case EllipseArc:
    case Spline: {
      auto poly = sampleCurve(s, e, 32);
      if (e.type == Ellipse && !poly.empty()) poly.push_back(poly.front());
      double best = INFINITY;
      for (size_t k = 0; k + 1 < poly.size(); ++k) {
        double ax, ay;
        double d = distSeg(px, py, poly[k][0], poly[k][1], poly[k + 1][0], poly[k + 1][1], &ax, &ay);
        if (d < best) best = d, *qx = ax, *qy = ay;
      }
      return best;
    }
    default:
      return INFINITY;
  }
}
}  // namespace

bs_snap Sketch::snap(double x, double y, double radius, const double* from,
                     const std::set<int64_t>& excludeIn) const {
  // Expand exclusions: curves exclude their own points and vice versa.
  std::set<int64_t> ex = excludeIn;
  for (int64_t id : excludeIn) {
    const Entity* e = entity(id);
    if (!e) continue;
    if (e->parent) ex.insert(e->parent);
    for (int64_t p : pointsOf(*e)) ex.insert(p);
  }
  bs_snap best{};
  best.kind = BS_SNAP_NONE;
  best.x = x;
  best.y = y;
  double bestD = radius;
  int bestPrio = 99;
  auto offer = [&](int prio, int kind, int64_t target, double sx, double sy) {
    double d = std::hypot(sx - x, sy - y);
    if (d > radius) return;
    if (prio < bestPrio || (prio == bestPrio && d < bestD)) {
      bestPrio = prio;
      bestD = d;
      best.kind = kind;
      best.target = target;
      best.x = sx;
      best.y = sy;
    }
  };
  // 1. Points (one per group of joined points)
  auto merged = mergedPoints();
  for (auto& [id, e] : ents_) {
    if (e.type != Point || ex.count(id) || merged.count(id)) continue;
    const Entity* par = e.parent ? entity(e.parent) : nullptr;
    bool center = par && (par->type == Circle || par->type == Arc || par->type == Ellipse || par->type == EllipseArc) &&
                  par->pts[0] == id;
    if (center && e.picture && par->type == Arc) continue;  // centres of traced arcs mean nothing
    offer(center ? 1 : 0, center ? BS_SNAP_CENTER : BS_SNAP_POINT, id, e.x, e.y);
  }
  offer(0, BS_SNAP_ORIGIN, BS_SK_ORIGIN, 0, 0);  // existing points win ties
  if (bestPrio <= 1) return best;
  // 2. Midpoints
  for (auto& [id, e] : ents_) {
    if (e.type != Line || ex.count(id)) continue;
    double x1, y1, x2, y2;
    pointXY(e.pts[0], &x1, &y1);
    pointXY(e.pts[1], &x2, &y2);
    offer(2, BS_SNAP_MIDPOINT, id, (x1 + x2) / 2, (y1 + y2) / 2);
  }
  if (bestPrio <= 2) return best;
  // 3. Horizontal / vertical alignment with the start point.
  if (from) {
    double dh = std::abs(y - from[1]), dv = std::abs(x - from[0]);
    if (dh <= radius && dh <= dv && std::abs(x - from[0]) > radius) offer(3, BS_SNAP_HORIZONTAL, 0, x, from[1]);
    else if (dv <= radius && std::abs(y - from[1]) > radius) offer(3, BS_SNAP_VERTICAL, 0, from[0], y);
  }
  if (bestPrio <= 3) return best;
  // 4. On curve (including the axes).
  for (auto& [id, e] : ents_) {
    if (e.type == Point || ex.count(id)) continue;
    double qx, qy;
    double d = distCurve(*this, e, x, y, &qx, &qy);
    if (d <= radius) offer(4, BS_SNAP_ON_CURVE, id, qx, qy);
  }
  if (std::abs(y) <= radius && bestPrio > 4) offer(5, BS_SNAP_ON_CURVE, BS_SK_H_AXIS, x, 0);
  if (std::abs(x) <= radius && bestPrio > 4) offer(5, BS_SNAP_ON_CURVE, BS_SK_V_AXIS, 0, y);
  return best;
}

Status Sketch::applySnap(int64_t pointId, const bs_snap& s, int64_t* outConstraint) {
  if (const Entity* p = entity(pointId)) {  // the drawn curve comes to what is there, not the other way round
    movable_ = {pointId, p->parent};
    if (const Entity* c = p->parent ? entity(p->parent) : nullptr)
      for (int64_t q : pointsOf(*c)) movable_.insert(q);
  }
  Status r = applySnapRaw(pointId, s, outConstraint);
  movable_.clear();
  // Already holds (e.g. the creating call joined the point itself, 0.25): nothing to add.
  if (r.code == BS_ERR_REDUNDANT) {
    if (outConstraint) *outConstraint = 0;
    return Status::Ok();
  }
  return r;
}

Status Sketch::applySnapRaw(int64_t pointId, const bs_snap& s, int64_t* outConstraint) {
  if (outConstraint) *outConstraint = 0;
  const Entity* p = entity(pointId);
  if (!p || p->type != Point) return Status::Err(BS_ERR_INVALID_ARG, "Привязка применяется к точке");
  switch (s.kind) {
    case BS_SNAP_NONE: return Status::Ok();
    case BS_SNAP_POINT:
    case BS_SNAP_CENTER:
    case BS_SNAP_ORIGIN:
      return addConstraint(BS_SKC_COINCIDENT, {pointId, s.target}, outConstraint, true);
    case BS_SNAP_MIDPOINT:
      return addConstraint(BS_SKC_MIDPOINT, {pointId, s.target}, outConstraint, true);
    case BS_SNAP_ON_CURVE:
      return addConstraint(BS_SKC_POINT_ON_CURVE, {pointId, s.target}, outConstraint, true);
    case BS_SNAP_HORIZONTAL:
    case BS_SNAP_VERTICAL: {
      int32_t t = s.kind == BS_SNAP_HORIZONTAL ? BS_SKC_HORIZONTAL : BS_SKC_VERTICAL;
      if (s.target) return addConstraint(t, {pointId, s.target}, outConstraint, true);
      if (p->parent) {
        const Entity* l = entity(p->parent);
        if (l && l->type == Line) return addConstraint(t, {l->id}, outConstraint, true);
      }
      return Status::Err(BS_ERR_INVALID_ARG, "Нет отрезка для горизонтали/вертикали");
    }
    default:
      return Status::Err(BS_ERR_INVALID_ARG, "Этот тип привязки пока не поддерживается");
  }
}

std::vector<int64_t> Sketch::pick(double x, double y, double radius, int32_t filter) const {
  std::vector<std::pair<double, int64_t>> pts, curves, cons;
  if (filter & BS_PICK_POINTS) {
    if (std::hypot(x, y) <= radius) pts.push_back({std::hypot(x, y), BS_SK_ORIGIN});
    auto merged = mergedPoints();
    for (auto& [id, e] : ents_)
      if (e.type == Point && !merged.count(id)) {
        if (e.picture)
          if (const Entity* par = entity(e.parent); par && par->type == Arc && par->pts[0] == id) continue;
        double d = std::hypot(e.x - x, e.y - y);
        if (d <= radius) pts.push_back({d, id});
      }
  }
  if (filter & BS_PICK_CURVES) {
    for (auto& [id, e] : ents_) {
      if (e.type == Point) continue;
      double qx, qy;
      double d = distCurve(*this, e, x, y, &qx, &qy);
      if (d <= radius) curves.push_back({d, id});
    }
  }
  if (filter & BS_PICK_CONSTRAINTS) {
    for (auto& [id, c] : cons_)
      if (c.isDimension()) {
        double d = std::hypot(c.lx - x, c.ly - y);
        if (d <= radius) cons.push_back({d, id});
      }
  }
  std::sort(pts.begin(), pts.end());
  std::sort(curves.begin(), curves.end());
  std::sort(cons.begin(), cons.end());
  std::vector<int64_t> out;
  for (auto& v : {&pts, &curves, &cons})
    for (auto& [d, id] : *v) out.push_back(id);
  return out;
}

std::vector<int64_t> Sketch::pickRect(double x1, double y1, double x2, double y2, bool window) const {
  double xa = std::min(x1, x2), xb = std::max(x1, x2), ya = std::min(y1, y2), yb = std::max(y1, y2);
  auto inside = [&](double px, double py) { return px >= xa && px <= xb && py >= ya && py <= yb; };
  auto segHits = [&](double ax, double ay, double bx, double by) {
    if (inside(ax, ay) || inside(bx, by)) return true;
    // segment vs rectangle edges
    auto inter = [](double p0x, double p0y, double p1x, double p1y, double q0x, double q0y, double q1x, double q1y) {
      auto cr = [](double ax, double ay, double bx, double by) { return ax * by - ay * bx; };
      double rx = p1x - p0x, ry = p1y - p0y, sx = q1x - q0x, sy = q1y - q0y;
      double den = cr(rx, ry, sx, sy);
      if (std::abs(den) < 1e-15) return false;
      double t = cr(q0x - p0x, q0y - p0y, sx, sy) / den, u = cr(q0x - p0x, q0y - p0y, rx, ry) / den;
      return t >= 0 && t <= 1 && u >= 0 && u <= 1;
    };
    double c[4][2] = {{xa, ya}, {xb, ya}, {xb, yb}, {xa, yb}};
    for (int k = 0; k < 4; ++k)
      if (inter(ax, ay, bx, by, c[k][0], c[k][1], c[(k + 1) % 4][0], c[(k + 1) % 4][1])) return true;
    return false;
  };
  std::vector<int64_t> out;
  for (auto& [id, e] : ents_) {
    bool hit = false;
    switch (e.type) {
      case Point:
        hit = !e.parent && inside(e.x, e.y);
        break;
      case Line: {
        double ax, ay, bx, by;
        pointXY(e.pts[0], &ax, &ay);
        pointXY(e.pts[1], &bx, &by);
        hit = window ? inside(ax, ay) && inside(bx, by) : segHits(ax, ay, bx, by);
        break;
      }
      case Circle:
      case Arc: {
        double cx, cy;
        pointXY(e.pts[0], &cx, &cy);
        // sample the curve
        double a0 = e.type == Arc ? e.a0 : 0, a1 = e.type == Arc ? e.a1 : 2 * kPi;
        int n = 48;
        bool all = true, any = false;
        double px = cx + e.r * std::cos(a0), py = cy + e.r * std::sin(a0);
        for (int k = 1; k <= n; ++k) {
          double a = a0 + (a1 - a0) * k / n;
          double qx = cx + e.r * std::cos(a), qy = cy + e.r * std::sin(a);
          if (!inside(qx, qy)) all = false;
          if (!any && segHits(px, py, qx, qy)) any = true;
          px = qx;
          py = qy;
        }
        hit = window ? all : any;
        break;
      }
      case Ellipse:
      case EllipseArc:
      case Spline: {
        auto poly = sampleCurve(*this, e, 12);
        if (e.type == Ellipse && !poly.empty()) poly.push_back(poly.front());
        bool all = true, any = false;
        for (size_t k = 0; k < poly.size(); ++k) {
          if (!inside(poly[k][0], poly[k][1])) all = false;
          if (k && !any && segHits(poly[k - 1][0], poly[k - 1][1], poly[k][0], poly[k][1])) any = true;
        }
        hit = window ? all : any;
        break;
      }
      default:
        break;
    }
    if (hit) out.push_back(id);
  }
  return out;
}


std::map<int64_t, int64_t> Sketch::mergedPoints() const {
  std::map<int64_t, int64_t> up;
  std::function<int64_t(int64_t)> find = [&](int64_t a) -> int64_t {
    auto it = up.find(a);
    if (it == up.end() || it->second == a) return a;
    int64_t r = find(it->second);
    up[a] = r;
    return r;
  };
  auto isPt = [&](int64_t id) {
    if (id == BS_SK_ORIGIN) return true;
    const Entity* e = entity(id);
    return e && e->type == Point;
  };
  // rank: origin, then standalone points, then lower id
  auto better = [&](int64_t a, int64_t b) {
    if (a == BS_SK_ORIGIN || b == BS_SK_ORIGIN) return a == BS_SK_ORIGIN;
    const Entity *ea = entity(a), *eb = entity(b);
    bool sa = ea && !ea->parent, sb = eb && !eb->parent;
    if (sa != sb) return sa;
    return a < b;
  };
  bool any = false;
  for (auto& [cid, c] : cons_) {
    if (c.type != BS_SKC_COINCIDENT || c.nrefs != 2 || !isPt(c.refs[0]) || !isPt(c.refs[1])) continue;
    int64_t a = find(c.refs[0]), b = find(c.refs[1]);
    if (a == b) continue;
    if (better(a, b)) up[b] = a, up[a] = a;
    else up[a] = b, up[b] = b;
    any = true;
  }
  std::map<int64_t, int64_t> out;
  if (!any) return out;
  std::vector<int64_t> keys;
  for (auto& [k, v] : up) keys.push_back(k);
  for (int64_t k : keys) {
    int64_t r = find(k);
    if (r != k) out[k] = r;
  }
  return out;
}

int Sketch::autoJoin(int64_t mark) {
  if (ents_.empty() || ents_.rbegin()->first <= mark) return 0;
  std::vector<int64_t> newPts, newCurves;
  for (auto it = ents_.upper_bound(mark); it != ents_.end(); ++it) {
    const Entity& e = it->second;
    if (e.external || e.picture) continue;
    if (e.type == Point) newPts.push_back(it->first);
    else newCurves.push_back(it->first);
  }
  if (newPts.empty()) return 0;
  const double tol = kJoinTol;
  // Points already tied to old geometry by the tool itself (trim, fillet, snaps...).
  std::set<int64_t> tied;
  for (auto& [cid, c] : cons_) {
    if (c.type != BS_SKC_COINCIDENT && c.type != BS_SKC_POINT_ON_CURVE && c.type != BS_SKC_MIDPOINT) continue;
    bool hasOld = false;
    for (int k = 0; k < c.nrefs; ++k) hasOld |= c.refs[k] <= mark;
    if (hasOld)
      for (int k = 0; k < c.nrefs; ++k) tied.insert(c.refs[k]);
  }
  std::vector<int64_t> oldPts{BS_SK_ORIGIN}, oldCurves;
  for (auto it = ents_.begin(); it != ents_.end() && it->first <= mark; ++it)
    (it->second.type == Point ? oldPts : oldCurves).push_back(it->first);
  auto ptXY = [&](int64_t id, double* x, double* y) {
    if (id == BS_SK_ORIGIN) return *x = 0, *y = 0, void();
    pointXY(id, x, y);
  };
  std::vector<Constraint> add;
  auto make = [&](int32_t type, int64_t a, int64_t b) {
    std::vector<int64_t> r;
    if (!validateRefs(type, {a, b}, &r).ok()) return;
    Constraint c;
    c.id = newId();
    c.type = type;
    c.autoCreated = true;
    for (size_t k = 0; k < r.size(); ++k) c.refs[c.nrefs++] = r[k];
    if (type == BS_SKC_COINCIDENT)
      for (int64_t id : r) {
        double x, y;
        ptXY(id, &x, &y);
        c.restore.push_back({(double)id, x, y});
      }
    add.push_back(c);
  };
  std::set<int64_t> joined;  // old points already used
  // Points already joined among themselves (a rectangle's corner is two points) join once.
  auto groups = mergedPoints();
  auto rep = [&](int64_t id) {
    auto it = groups.find(id);
    return it == groups.end() ? id : it->second;
  };
  std::set<int64_t> doneGroups;
  for (int64_t p : newPts) {
    if (tied.count(p) || tied.count(rep(p)) || doneGroups.count(rep(p))) continue;
    doneGroups.insert(rep(p));
    double px, py;
    pointXY(p, &px, &py);
    int64_t best = 0;
    double bd = tol;
    for (int64_t q : oldPts) {
      double qx, qy;
      ptXY(q, &qx, &qy);
      double d = std::hypot(px - qx, py - qy);
      if (d <= bd) bd = d, best = q;
    }
    if (best) {
      make(BS_SKC_COINCIDENT, p, best);
      joined.insert(best);
      continue;
    }
    const Entity* pe = entity(p);
    int64_t bc = 0;
    bd = tol;
    for (int64_t cid : oldCurves) {
      double qx, qy;
      double d = distCurve(*this, ents_.at(cid), px, py, &qx, &qy);
      if (d <= bd) bd = d, bc = cid;
    }
    if (bc && pe && pe->parent != bc) make(BS_SKC_POINT_ON_CURVE, p, bc);
  }
  // Old points that the new curves pass by (not at their ends).
  for (int64_t cid : newCurves) {
    const Entity& e = ents_.at(cid);
    if (e.type != Line && e.type != Circle && e.type != Arc) continue;
    auto own = pointsOf(e);
    for (int64_t q : oldPts) {
      if (joined.count(q) || tied.count(q) || q == BS_SK_ORIGIN) continue;
      const Entity* qe = entity(q);
      if (!qe || qe->type != Point) continue;
      double qx = qe->x, qy = qe->y, cx, cy;
      if (distCurve(*this, e, qx, qy, &cx, &cy) > tol) continue;
      bool nearEnd = false;
      for (int64_t op : own) {
        double ox, oy;
        pointXY(op, &ox, &oy);
        nearEnd |= std::hypot(ox - qx, oy - qy) <= tol;
      }
      if (!nearEnd) make(BS_SKC_POINT_ON_CURVE, q, cid);
    }
  }
  if (add.empty()) return 0;
  for (auto& c : add) cons_[c.id] = c;
  movable_.insert(newPts.begin(), newPts.end());
  movable_.insert(newCurves.begin(), newCurves.end());
  SolveInfo info;
  bool ok = runSolve(&info, true);
  std::set<int64_t> drop;
  for (auto& c : add)
    if (!ok || info.redundant.count(c.id) || info.conflicting.count(c.id)) drop.insert(c.id);
  if (!drop.empty()) {
    for (int64_t id : drop) cons_.erase(id);
    runSolve(&info, true);
    // Mutually implied joins are all flagged: put them back one at a time.
    if (ok && drop.size() <= 16) {
      std::vector<int64_t> again(drop.begin(), drop.end());
      for (int64_t id : again) {
        for (auto& c : add)
          if (c.id == id) cons_[id] = c;
        SolveInfo one;
        bool good = runSolve(&one, true);
        if (good && !one.redundant.count(id) && !one.conflicting.count(id)) {
          drop.erase(id);
          info = std::move(one);
        } else {
          cons_.erase(id);
        }
      }
      if (!drop.empty()) runSolve(&info, true);
    }
  }
  movable_.clear();
  info_ = std::move(info);
  refreshDimensionValues();
  touch();
  return (int)(add.size() - drop.size());
}

}  // namespace bs::sk
