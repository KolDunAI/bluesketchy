// Live projections of model edges (0.27): follow the source edge on
// recompute, broken state, turning them into ordinary geometry, and moving
// what depends on one sketch element onto another.
#include <algorithm>
#include <cmath>
#include <limits>

#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr double kTwoPi = 6.28318530717958647692;
constexpr double kEps = 1e-9;

double normA(double a) {
  a = std::fmod(a, kTwoPi);
  if (a < 0) a += kTwoPi;
  return a;
}

// Circle through three points; a0 -> a1 counter-clockwise from p1 to p2 through pm.
bool arcFrom3(const std::vector<double>& g, double* cx, double* cy, double* r, double* a0, double* a1) {
  double x1 = g[0], y1 = g[1], xm = g[2], ym = g[3], x2 = g[4], y2 = g[5];
  double d = 2 * (x1 * (ym - y2) + xm * (y2 - y1) + x2 * (y1 - ym));
  if (std::abs(d) < 1e-12) return false;
  double s1 = x1 * x1 + y1 * y1, sm = xm * xm + ym * ym, s2 = x2 * x2 + y2 * y2;
  *cx = (s1 * (ym - y2) + sm * (y2 - y1) + s2 * (y1 - ym)) / d;
  *cy = (s1 * (x2 - xm) + sm * (x1 - x2) + s2 * (xm - x1)) / d;
  *r = std::hypot(x1 - *cx, y1 - *cy);
  double b1 = std::atan2(y1 - *cy, x1 - *cx), b2 = std::atan2(y2 - *cy, x2 - *cx);
  double cross = (xm - x1) * (y2 - ym) - (ym - y1) * (x2 - xm);
  *a0 = normA(cross > 0 ? b1 : b2);
  *a1 = normA(cross > 0 ? b2 : b1);
  if (*a1 <= *a0) *a1 += kTwoPi;
  return true;
}

bool sameCurveKind(EType a, EType b) {
  if (a == b) return true;
  return (a == Circle || a == Arc) && (b == Circle || b == Arc);
}
}  // namespace

std::vector<std::pair<int64_t, std::string>> Sketch::externalSources() const {
  std::vector<std::pair<int64_t, std::string>> out;
  for (auto& [id, e] : ents_)
    if (e.external && !e.parent && e.type != Point && !e.source.empty()) out.push_back({id, e.source});
  return out;
}

bool Sketch::syncExternals(const std::map<int64_t, ExtUpdate>& up) {
  bool changed = false;
  const Held from = held_.revision == revision_ && !held_.ents.empty() ? held_ : holdNow();
  std::set<int64_t> del;
  auto movePt = [&](int64_t pid, double x, double y) {
    auto it = ents_.find(pid);
    if (it == ents_.end()) return;
    if (std::abs(it->second.x - x) > kEps || std::abs(it->second.y - y) > kEps) {
      it->second.x = x;
      it->second.y = y;
      changed = true;
    }
  };
  auto referenced = [&](const Entity& e) {
    std::set<int64_t> own{e.id};
    for (int64_t p : pointsOf(e)) own.insert(p);
    for (auto& [cid, c] : cons_)
      for (int k = 0; k < c.nrefs; ++k)
        if (own.count(c.refs[k])) return true;
    return false;
  };
  for (auto& [id, u] : up) {
    auto it = ents_.find(id);
    if (it == ents_.end() || !it->second.external || it->second.source.empty()) continue;
    Entity& e = it->second;
    bool fits = u.found && ((u.kind == 0 && e.type == Line && u.g.size() == 4) ||
                            (u.kind == 1 && e.type == Circle && u.g.size() == 3) ||
                            (u.kind == 2 && e.type == Arc && u.g.size() == 6));
    if (!fits) {
      // A solid projection (0.29) bounds regions, so it stays like a referenced one.
      if (referenced(e) || !e.passive) {
        if (!e.broken) e.broken = true, changed = true;
      } else {
        del.insert(id);
        for (int64_t p : pointsOf(e)) del.insert(p);
      }
      continue;
    }
    if (e.broken) e.broken = false, changed = true;
    if (!u.ref.empty() && u.ref != e.source) e.source = u.ref, changed = true;
    if (e.type == Line) {
      movePt(e.pts[0], u.g[0], u.g[1]);
      movePt(e.pts[1], u.g[2], u.g[3]);
    } else if (e.type == Circle) {
      movePt(e.pts[0], u.g[0], u.g[1]);
      if (std::abs(e.r - u.g[2]) > kEps) e.r = u.g[2], changed = true;
    } else {
      double cx, cy, r, a0, a1;
      if (!arcFrom3(u.g, &cx, &cy, &r, &a0, &a1)) continue;
      movePt(e.pts[0], cx, cy);
      if (std::abs(e.r - r) > kEps) e.r = r, changed = true;
      if (std::abs(e.a0 - a0) > kEps || std::abs(e.a1 - a1) > kEps) e.a0 = a0, e.a1 = a1, changed = true;
      movePt(e.pts[1], cx + r * std::cos(a0), cy + r * std::sin(a0));
      movePt(e.pts[2], cx + r * std::cos(a1), cy + r * std::sin(a1));
    }
  }
  if (!del.empty()) {
    eraseRaw(del);
    changed = true;
  }
  if (changed) {
    refreshPatternFunctions();
    if (del.empty()) carryExternals(from);
    solve();
    touch();
  }
  return changed;
}

Sketch::Held Sketch::holdNow() const {
  Held h;
  h.revision = revision_;
  h.ents = ents_;
  for (auto& [id, c] : cons_)
    if (c.isDimension() && c.driving) h.values[id] = c.value;
  return h;
}

bool Sketch::carryExternals(const Held& from) {
  if (from.ents.size() != ents_.size()) return false;
  const auto now = ents_;
  const auto consNow = cons_;
  double shift = 0, small = 1e300;
  auto turnTo = [](double a, double b) { return a + std::remainder(b - a, kTwoPi); };
  for (auto& [id, e] : now) {
    auto it = from.ents.find(id);
    if (it == from.ents.end() || it->second.type != e.type) return false;
    if (!e.external) continue;
    if (e.type == Point) shift = std::max(shift, std::hypot(e.x - it->second.x, e.y - it->second.y));
    if (e.type == Circle || e.type == Arc) shift = std::max(shift, std::abs(e.r - it->second.r));
  }
  std::map<int64_t, double> target;
  for (auto& [id, c] : cons_) {
    if (!c.isDimension() || !c.driving) continue;
    auto v = params_->value(c.paramId);
    if (!v || !from.values.count(id)) return false;
    target[id] = *v;
    double a = std::abs(from.values.at(id));
    if (dimKindOf(c.type) == kDimLength && a > 1e-6) small = std::min(small, a);
  }
  if (shift < 1e-9) return false;
  // Steps shorter than the smallest size: nothing jumps over its neighbour.
  const int steps = std::clamp((int)std::ceil(shift / (0.5 * small)), 1, 32);
  ents_ = from.ents;
  for (int k = 1; k <= steps; ++k) {
    const double t = (double)k / steps;
    for (auto& [id, e] : ents_) {
      const Entity& b = now.at(id);
      if (!b.external) continue;
      const Entity& a = from.ents.at(id);
      if (k == steps) {
        e = b;
        continue;
      }
      e.x = a.x + (b.x - a.x) * t, e.y = a.y + (b.y - a.y) * t, e.r = a.r + (b.r - a.r) * t;
      e.a0 = a.a0 + (turnTo(a.a0, b.a0) - a.a0) * t;
      e.a1 = e.a0 + (a.a1 - a.a0) + ((b.a1 - b.a0) - (a.a1 - a.a0)) * t;
    }
    for (auto& [id, v] : target) cons_[id].value = from.values.at(id) + (v - from.values.at(id)) * t;
    if (!approach()) {
      ents_ = now;
      cons_ = consNow;
      return false;
    }
  }
  return true;
}

Status Sketch::unexternal(const std::vector<int64_t>& ids) {
  std::set<int64_t> curves;
  for (int64_t id : ids) {
    const Entity* e = entity(id);
    if (!e) return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
    int64_t c = e->parent ? e->parent : id;
    const Entity* ce = entity(c);
    if (!ce || !ce->external) return Status::Err(BS_ERR_INVALID_ARG, "Это не проекция");
    curves.insert(c);
  }
  if (curves.empty()) return Status::Ok();
  pushUndo();
  for (int64_t c : curves) {
    Entity& e = ents_[c];
    e.external = false;
    e.broken = false;
    e.passive = false;
    e.source.clear();
    for (int64_t p : pointsOf(e)) ents_[p].external = false;
    Constraint fx;
    fx.id = newId();
    fx.type = BS_SKC_FIX;
    fx.refs[0] = c;
    fx.nrefs = 1;
    cons_[fx.id] = fx;
  }
  solve();
  touch();
  return Status::Ok();
}

Status Sketch::setProjectionPassive(const std::vector<int64_t>& ids, bool passive) {
  std::set<int64_t> curves;
  for (int64_t id : ids) {
    const Entity* e = entity(id);
    if (!e) return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
    int64_t c = e->parent ? e->parent : id;
    const Entity* ce = entity(c);
    if (!ce || !ce->external || c < 0 || ce->type == Point) return Status::Err(BS_ERR_INVALID_ARG, "Это не проекция");
    if (ce->passive != passive) curves.insert(c);
  }
  if (curves.empty()) return Status::Ok();
  pushUndo();
  for (int64_t c : curves) ents_[c].passive = passive;
  touch();
  return Status::Ok();
}

json Sketch::projectionsJson() const {
  json out = json::array();
  for (auto& [id, e] : ents_)
    if (e.external && id > 0 && !e.parent && e.type != Point)
      out.push_back({{"id", id}, {"source", e.source}, {"passive", e.passive}, {"broken", e.broken}});
  return out;
}

int Sketch::brokenProjections() const {
  int n = 0;
  for (auto& [id, e] : ents_) n += e.external && e.broken && !e.parent && e.type != Point;
  return n;
}

Status Sketch::replaceRefs(int64_t from, int64_t to, json* out) {
  const Entity* ef = entity(from);
  const Entity* et = entity(to);
  if (!ef || !et) return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
  // A point of a curve (e.g. the end of a projection): only what hangs on that
  // point moves; the curve stays (a broken projection goes if nothing is left on it).
  int64_t ownerCurve = ef->parent;
  if (to == from || (et->parent && et->parent == from) || (ownerCurve && to == ownerCurve))
    return Status::Err(BS_ERR_INVALID_ARG, "Цель совпадает с исходным элементом");
  bool fromPt = ef->type == Point, toPt = et->type == Point;
  if (!fromPt && (toPt || !sameCurveKind(ef->type, et->type)))
    return Status::Err(BS_ERR_INVALID_ARG, "Линию можно заменить только линией, окружность или дугу — окружностью или дугой");
  // Old element ids -> new ones.
  std::map<int64_t, int64_t> map;
  map[from] = to;
  if (!fromPt) {
    auto tp = pointsOf(*et);
    for (int64_t p : pointsOf(*ef)) {
      double x, y;
      pointXY(p, &x, &y);
      int64_t best = 0;
      double bd = std::numeric_limits<double>::infinity();
      // Line ends go to line ends, a centre to the centre, arc ends to arc ends.
      bool isCentre = (ef->type == Circle || ef->type == Arc) && p == ef->pts[0];
      for (size_t k = 0; k < tp.size(); ++k) {
        bool tCentre = (et->type == Circle || et->type == Arc) && tp[k] == et->pts[0];
        if (isCentre != tCentre) continue;
        double tx, ty;
        pointXY(tp[k], &tx, &ty);
        double d = std::hypot(tx - x, ty - y);
        if (d < bd) bd = d, best = tp[k];
      }
      if (best) map[p] = best;
    }
  }
  std::set<int64_t> own{from};
  if (!ownerCurve)
    for (int64_t p : pointsOf(*ef)) own.insert(p);

  pushUndo();
  json moved = json::array(), skipped = json::array();
  std::vector<int64_t> touched;
  for (auto& [cid, c] : cons_) {
    bool hit = false;
    for (int k = 0; k < c.nrefs; ++k) hit |= own.count(c.refs[k]) > 0;
    if (!hit) continue;
    std::vector<int64_t> refs;
    int32_t type = c.type;
    bool lost = false;
    for (int k = 0; k < c.nrefs; ++k) {
      int64_t r = c.refs[k];
      if (own.count(r)) {
        auto m = map.find(r);
        if (m == map.end()) {
          lost = true;
          break;
        }
        r = m->second;
      }
      refs.push_back(r);
    }
    // A point that lay on `from` (a point moved onto a curve): coincidence becomes point-on-curve.
    if (!lost && fromPt && !toPt && type == BS_SKC_COINCIDENT && refs.size() == 2) {
      int64_t other = refs[0] == to ? refs[1] : refs[0];
      refs = {other, to};
      type = BS_SKC_POINT_ON_CURVE;
    }
    std::vector<int64_t> norm;
    Status v = lost ? Status::Err(BS_ERR_INVALID_ARG, "Нет соответствующей точки") : validateRefs(type, refs, &norm);
    bool selfRef = false;
    for (size_t a = 0; a < norm.size(); ++a)
      for (size_t b = a + 1; b < norm.size(); ++b) selfRef |= norm[a] == norm[b];
    if (!v.ok() || selfRef) {
      skipped.push_back({{"constraint", cid}, {"reason", v.ok() ? "Ограничение свелось к одному элементу" : v.message}});
      continue;
    }
    c.type = type;
    c.nrefs = 0;
    c.refs = {0, 0, 0, 0};
    for (size_t k = 0; k < norm.size() && k < 4; ++k) c.refs[c.nrefs++] = norm[k];
    c.restore.clear();
    initOrientation(c);
    touched.push_back(cid);
    moved.push_back(cid);
  }
  if (!ownerCurve) {
    // `from` goes away (with whatever could not move).
    eraseRaw(own);
  } else {
    // Constraints that could not move are dropped; the curve keeps its point.
    std::set<int64_t> dead;
    for (auto& [cid, c] : cons_)
      for (int k = 0; k < c.nrefs; ++k)
        if (c.refs[k] == from) dead.insert(cid);
    for (int64_t cid : dead) {
      if (cons_[cid].paramId) params_->remove(cons_[cid].paramId, true);
      cons_.erase(cid);
    }
    const Entity* oc = entity(ownerCurve);
    if (oc && oc->broken) {
      std::set<int64_t> mine{ownerCurve};
      for (int64_t p : pointsOf(*oc)) mine.insert(p);
      bool used = false;
      for (auto& [cid, c] : cons_)
        for (int k = 0; k < c.nrefs; ++k) used |= mine.count(c.refs[k]) > 0;
      if (!used) eraseRaw(mine);
    }
  }
  solve();
  touch();
  if (out) *out = {{"moved", moved}, {"skipped", skipped}};
  return Status::Ok();
}

}  // namespace bs::sk
