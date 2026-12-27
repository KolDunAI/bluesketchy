// Sketch editing tools: trim, extend, break, offset, corner fillet / chamfer,
// move / rotate / scale (optionally as a copy).
#include <algorithm>
#include <cmath>

#include "expr/expr.h"
#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr double kTwoPi = 6.283185307179586;
constexpr double kEps = 1e-7;

double normA(double a) {
  a = std::fmod(a, kTwoPi);
  if (a < 0) a += kTwoPi;
  return a;
}

// Plain geometry of one curve.
struct G {
  EType type = Line;
  double x0 = 0, y0 = 0, x1 = 0, y1 = 0;   // line
  double cx = 0, cy = 0, r = 0, a0 = 0, a1 = 0;  // circle / arc (a1 > a0 for arcs)
  double span() const { return type == Arc ? a1 - a0 : kTwoPi; }
  // Curve parameter of a point on it: line t, arc angle from a0, circle angle.
  double param(double x, double y) const {
    if (type == Line) {
      double dx = x1 - x0, dy = y1 - y0, l2 = dx * dx + dy * dy;
      return l2 > 0 ? ((x - x0) * dx + (y - y0) * dy) / l2 : 0;
    }
    double a = std::atan2(y - cy, x - cx);
    return type == Arc ? normA(a - a0) : normA(a);
  }
  bool contains(double s) const {
    if (type == Line) return s > -kEps && s < 1 + kEps;
    if (type == Arc) return s < span() + kEps || s > kTwoPi - kEps;
    return true;
  }
  void at(double s, double* x, double* y) const {
    if (type == Line) {
      *x = x0 + (x1 - x0) * s, *y = y0 + (y1 - y0) * s;
    } else {
      double a = (type == Arc ? a0 : 0) + s;
      *x = cx + r * std::cos(a), *y = cy + r * std::sin(a);
    }
  }
};

// Intersections of the full carriers (infinite line / full circle).
std::vector<std::array<double, 2>> carrierHits(const G& a, const G& b) {
  std::vector<std::array<double, 2>> out;
  auto lineCircle = [&](const G& l, const G& c) {
    double dx = l.x1 - l.x0, dy = l.y1 - l.y0;
    double fx = l.x0 - c.cx, fy = l.y0 - c.cy;
    double A = dx * dx + dy * dy, B = 2 * (fx * dx + fy * dy), C = fx * fx + fy * fy - c.r * c.r;
    double D = B * B - 4 * A * C;
    if (A < 1e-18 || D < -1e-9 * A) return;
    D = std::sqrt(std::max(D, 0.0));
    for (double t : {(-B - D) / (2 * A), (-B + D) / (2 * A)}) out.push_back({l.x0 + t * dx, l.y0 + t * dy});
    if (D == 0) out.pop_back();
  };
  if (a.type == Line && b.type == Line) {
    double d1x = a.x1 - a.x0, d1y = a.y1 - a.y0, d2x = b.x1 - b.x0, d2y = b.y1 - b.y0;
    double den = d1x * d2y - d1y * d2x;
    if (std::abs(den) < 1e-12) return out;
    double t = ((b.x0 - a.x0) * d2y - (b.y0 - a.y0) * d2x) / den;
    out.push_back({a.x0 + t * d1x, a.y0 + t * d1y});
  } else if (a.type == Line) {
    lineCircle(a, b);
  } else if (b.type == Line) {
    lineCircle(b, a);
  } else {
    double dx = b.cx - a.cx, dy = b.cy - a.cy, d = std::hypot(dx, dy);
    if (d < 1e-12 || d > a.r + b.r + 1e-9 || d < std::abs(a.r - b.r) - 1e-9) return out;
    double l = (a.r * a.r - b.r * b.r + d * d) / (2 * d), h2 = a.r * a.r - l * l, h = std::sqrt(std::max(h2, 0.0));
    double mx = a.cx + l * dx / d, my = a.cy + l * dy / d;
    out.push_back({mx + h * dy / d, my - h * dx / d});
    if (h > 1e-9) out.push_back({mx - h * dy / d, my + h * dx / d});
  }
  return out;
}
}  // namespace

// Geometry of a curve entity.
static bool geomOf(const Sketch& sk, int64_t id, G* g) {
  const Entity* e = sk.entity(id);
  if (!e) return false;
  g->type = e->type;
  if (e->type == Line) {
    sk.pointXY(e->pts[0], &g->x0, &g->y0);
    sk.pointXY(e->pts[1], &g->x1, &g->y1);
    return true;
  }
  if (e->type == Circle || e->type == Arc) {
    sk.pointXY(e->pts[0], &g->cx, &g->cy);
    g->r = e->r;
    g->a0 = e->type == Arc ? e->a0 : 0;
    g->a1 = e->type == Arc ? e->a1 : kTwoPi;
    while (g->a1 <= g->a0) g->a1 += kTwoPi;
    return true;
  }
  return false;
}

namespace {
struct Hit {
  double s;        // parameter on the edited curve
  double x, y;
  int64_t other;   // the cutting curve
  int64_t otherPt; // its end point at the hit, if any
};
}  // namespace

// Where other curves cross `id` (bounded on both sides unless `extendSelf`).
static std::vector<Hit> hitsOn(const Sketch& sk, int64_t id, bool extendSelf) {
  std::vector<Hit> hs;
  G g;
  if (!geomOf(sk, id, &g)) return hs;
  const Entity* self = sk.entity(id);
  for (auto& [oid, e] : sk.entities()) {
    if (oid == id || (e.type != Line && e.type != Circle && e.type != Arc)) continue;
    G o;
    if (!geomOf(sk, oid, &o)) continue;
    for (auto& p : carrierHits(g, o)) {
      double so = o.param(p[0], p[1]);
      if (!o.contains(so)) continue;
      double s = g.param(p[0], p[1]);
      if (!extendSelf && !g.contains(s)) continue;
      int64_t opt = 0;
      int np = e.type == Line ? 2 : e.type == Arc ? 3 : 0;
      for (int k = (e.type == Arc ? 1 : 0); k < np; ++k) {
        double px, py;
        sk.pointXY(e.pts[k], &px, &py);
        if (std::hypot(px - p[0], py - p[1]) < 1e-6) opt = e.pts[k];
      }
      // A curve that only touches at our own shared end point does not cut.
      bool ownEnd = false;
      int sn = self->type == Line ? 2 : self->type == Arc ? 3 : 0;
      for (int k = (self->type == Arc ? 1 : 0); k < sn; ++k) {
        double px, py;
        sk.pointXY(self->pts[k], &px, &py);
        if (std::hypot(px - p[0], py - p[1]) < 1e-6) ownEnd = true;
      }
      if (ownEnd) continue;
      hs.push_back({s, p[0], p[1], oid, opt});
    }
  }
  std::sort(hs.begin(), hs.end(), [](const Hit& a, const Hit& b) { return a.s < b.s; });
  return hs;
}

// Constraints that stay valid when a curve is shortened / split.
static bool keepsOnCut(const Constraint& c, int64_t curve, bool line) {
  bool onCurve = false;
  for (int k = 0; k < c.nrefs; ++k) onCurve |= c.refs[k] == curve;
  if (!onCurve) return true;
  switch (c.type) {
    case BS_SKC_HORIZONTAL: case BS_SKC_VERTICAL: case BS_SKC_PARALLEL: case BS_SKC_PERPENDICULAR:
    case BS_SKC_COLLINEAR: case BS_SKC_CONCENTRIC: case BS_SKC_POINT_ON_CURVE: case BS_SKC_RADIUS:
    case BS_SKC_DIAMETER: case BS_SKC_FIX:
      return true;
    case BS_SKC_EQUAL:
      return !line;  // equal radius still holds, equal length does not
    default:
      return false;
  }
}

int64_t Sketch::addDimRaw(int32_t type, std::initializer_list<int64_t> refs, const std::string& expr, double lx,
                          double ly) {
  Constraint c;
  c.id = newId();
  c.type = type;
  for (int64_t r : refs) c.refs[c.nrefs++] = r;
  c.lx = lx, c.ly = ly;
  initOrientation(c);
  int32_t dk = dimKindOf(type);
  Quantity q;
  if (!params_->evalExpr(expr, owner_, dk, &q).ok()) return 0;
  int64_t pid = 0;
  if (!params_->add("", expr, "", ParamKind::Dimension, owner_, dk, &pid).ok()) return 0;
  c.paramId = pid;
  c.value = q.v;
  cons_[c.id] = c;
  return c.id;
}

void Sketch::deleteEntitiesNoUndo(const std::vector<int64_t>& ids) {
  std::set<int64_t> del;
  for (int64_t id : ids) {
    const Entity* e = entity(id);
    if (!e) continue;
    del.insert(id);
    for (int64_t p : pointsOf(*e)) del.insert(p);
  }
  dropConstraints([&](const Constraint& c) {
    for (int k = 0; k < c.nrefs; ++k)
      if (del.count(c.refs[k])) return true;
    return false;
  });
  patternsOnDelete(del);
  for (int64_t id : del) ents_.erase(id);
  dropEmptyPictures();
  touch();
}

void Sketch::dropConstraints(const std::function<bool(const Constraint&)>& drop) {
  std::vector<int64_t> dead;
  for (auto& [cid, c] : cons_)
    if (drop(c)) dead.push_back(cid);
  for (int64_t cid : dead) {
    if (cons_[cid].paramId) params_->remove(cons_[cid].paramId, true);
    cons_.erase(cid);
  }
}

// Ties an end point to what cut it: the other curve's end point, or the curve.
void Sketch::attachTo(int64_t pt, int64_t other, int64_t otherPt) {
  if (otherPt) addConsRaw(BS_SKC_COINCIDENT, {pt, otherPt});
  else addConsRaw(BS_SKC_POINT_ON_CURVE, {pt, other});
}

// Keep [s0, s1] of curve `id` (parameters as in G). Returns the new piece's id
// (the original id is reused when keepId). Endpoints get attached by the caller.
int64_t Sketch::pieceOf(int64_t id, double s0, double s1, bool keepId) {
  Entity e = ents_[id];
  G g;
  geomOf(*this, id, &g);
  double x0, y0, x1, y1;
  g.at(s0, &x0, &y0);
  g.at(s1, &x1, &y1);
  if (e.type == Line) {
    if (keepId) {
      ents_[e.pts[0]].x = x0, ents_[e.pts[0]].y = y0;
      ents_[e.pts[1]].x = x1, ents_[e.pts[1]].y = y1;
      return id;
    }
    return addLineRaw(x0, y0, x1, y1, e.construction);
  }
  double a0 = (e.type == Arc ? g.a0 : 0) + s0, a1 = (e.type == Arc ? g.a0 : 0) + s1;
  if (keepId && e.type == Arc) {
    Entity& m = ents_[id];
    m.a0 = normA(a0);
    m.a1 = normA(a1);
    if (m.a1 <= m.a0) m.a1 += kTwoPi;
    ents_[e.pts[1]].x = x0, ents_[e.pts[1]].y = y0;
    ents_[e.pts[2]].x = x1, ents_[e.pts[2]].y = y1;
    return id;
  }
  return addArcRaw(g.cx, g.cy, g.r, a0, a1, e.construction);
}

Status Sketch::trimOrBreak(int64_t id, double x, double y, bool trim, json* out) {
  const Entity* e = entity(id);
  if (!e || (e->type != Line && e->type != Circle && e->type != Arc))
    return Status::Err(BS_ERR_INVALID_ARG, "Выберите отрезок, дугу или окружность");
  if (e->external) return Status::Err(BS_ERR_INVALID_ARG, "Спроецированную геометрию менять нельзя");
  G g;
  geomOf(*this, id, &g);
  auto hs = hitsOn(*this, id, false);
  double s = g.param(x, y);
  if (g.type == Line) s = std::clamp(s, 0.0, 1.0);
  if (g.type == Arc && s > g.span()) s = (s - g.span() < kTwoPi - s) ? g.span() : 0;
  // Neighbouring cuts around the picked point.
  const Hit* lo = nullptr;
  const Hit* hi = nullptr;
  double end = g.type == Line ? 1 : g.span();
  if (g.type != Circle) {  // cuts at the curve's own ends (or past them) do not count
    hs.erase(std::remove_if(hs.begin(), hs.end(), [&](const Hit& h) { return h.s <= kEps || h.s >= end - kEps; }),
             hs.end());
  }
  for (auto& h : hs) {
    if (h.s < s && (!lo || h.s > lo->s)) lo = &h;
    if (h.s > s && (!hi || h.s < hi->s)) hi = &h;
  }
  if (g.type == Circle) {  // wrap around
    if (!lo && !hs.empty()) lo = &hs.back();
    if (!hi && !hs.empty()) hi = &hs.front();
    if (hs.size() < 2) {
      if (!trim) return Status::Err(BS_ERR_INVALID_ARG, "Окружность можно разбить минимум в двух точках пересечения");
      pushUndo();
      deleteEntitiesNoUndo({id});
      solve();
      *out = {{"deleted", {id}}, {"created", json::array()}};
      return Status::Ok();
    }
  }
  if (trim && !lo && !hi) {  // nothing crosses: delete the whole curve
    pushUndo();
    deleteEntitiesNoUndo({id});
    solve();
    *out = {{"deleted", {id}}, {"created", json::array()}};
    return Status::Ok();
  }
  if (!trim && !lo && !hi) return Status::Err(BS_ERR_INVALID_ARG, "Кривую ничто не пересекает");
  pushUndo();
  json created = json::array();
  Entity e0 = *e;
  if (g.type == Circle) {
    // Remaining arc: from hi to lo (CCW) when trimming; both arcs when breaking.
    double a = hi->s, b = lo->s;
    if (b <= a) b += kTwoPi;
    int64_t arc = addArcRaw(g.cx, g.cy, g.r, a, b, e0.construction);
    // Keep the circle's centre constraints by tying the new centre to the old one's ties: reuse.
    const Entity& na = ents_[arc];
    attachTo(na.pts[1], hi->other, hi->otherPt);
    attachTo(na.pts[2], lo->other, lo->otherPt);
    created.push_back(arc);
    if (!trim) {
      double c = lo->s, d = hi->s;
      if (d <= c) d += kTwoPi;
      int64_t arc2 = addArcRaw(g.cx, g.cy, g.r, c, d, e0.construction);
      const Entity& nb = ents_[arc2];
      addConsRaw(BS_SKC_COINCIDENT, {nb.pts[1], ents_[arc].pts[2]});
      addConsRaw(BS_SKC_COINCIDENT, {nb.pts[2], ents_[arc].pts[1]});
      addConsRaw(BS_SKC_COINCIDENT, {nb.pts[0], ents_[arc].pts[0]});
      created.push_back(arc2);
    }
    // Centre ties and size constraints of the old circle move to the new arc.
    dropConstraints([&](const Constraint& c) { return !keepsOnCut(c, id, false); });
    for (auto& [cid, c] : cons_)
      for (int k = 0; k < c.nrefs; ++k) {
        if (c.refs[k] == e0.pts[0]) c.refs[k] = ents_[arc].pts[0];
        if (c.refs[k] == id) c.refs[k] = arc;
      }
    deleteEntitiesNoUndo({id});
    solve();
    *out = {{"deleted", {id}}, {"created", created}};
    return Status::Ok();
  }
  // Line / arc: pieces [0, lo], [lo, hi], [hi, end].
  int64_t startPt = e0.type == Line ? e0.pts[0] : e0.pts[1];
  int64_t endPt = e0.type == Line ? e0.pts[1] : e0.pts[2];
  double sl = lo ? lo->s : 0, sh = hi ? hi->s : end;
  auto endsOf = [&](int64_t c, int64_t* a, int64_t* b) {
    const Entity& x = ents_[c];
    *a = x.type == Line ? x.pts[0] : x.pts[1];
    *b = x.type == Line ? x.pts[1] : x.pts[2];
  };
  json deleted = json::array();
  if (trim) {
    // Drop constraints the cut invalidates (on the removed ends and the curve itself).
    std::set<int64_t> deadPts;
    if (!lo) deadPts.insert(startPt);
    if (!hi) deadPts.insert(endPt);
    if (lo && hi) deadPts.insert(endPt);  // the far end moves to the new piece
    int64_t keepEnd = endPt;
    dropConstraints([&](const Constraint& c) {
      if (!keepsOnCut(c, id, e0.type == Line)) return true;
      if (lo && hi) {
        // constraints on the end point move to the new piece below
        return false;
      }
      for (int k = 0; k < c.nrefs; ++k)
        if (deadPts.count(c.refs[k])) return true;
      return false;
    });
    if (lo && hi) {
      // [0, lo] keeps the id; [hi, end] is new and inherits the end point's ties.
      int64_t p2 = pieceOf(id, sh, end, false);
      pieceOf(id, 0, sl, true);
      int64_t a2, b2;
      endsOf(p2, &a2, &b2);
      for (auto& [cid, c] : cons_)
        for (int k = 0; k < c.nrefs; ++k)
          if (c.refs[k] == keepEnd) c.refs[k] = b2;
      if (e0.type == Line) addConsRaw(BS_SKC_COLLINEAR, {id, p2});
      else {
        addConsRaw(BS_SKC_COINCIDENT, {ents_[p2].pts[0], ents_[id].pts[0]});
        addConsRaw(BS_SKC_EQUAL, {id, p2});
      }
      attachTo(endPt, lo->other, lo->otherPt);
      attachTo(a2, hi->other, hi->otherPt);
      created.push_back(p2);
    } else if (lo) {
      pieceOf(id, 0, sl, true);
      attachTo(endPt, lo->other, lo->otherPt);
    } else {
      pieceOf(id, sh, end, true);
      attachTo(startPt, hi->other, hi->otherPt);
    }
  } else {
    // Break: the picked span becomes its own curve (one or two cuts).
    std::vector<double> cuts;
    if (lo) cuts.push_back(sl);
    if (hi) cuts.push_back(sh);
    std::vector<std::pair<double, double>> spans;
    double prev = 0;
    for (double c : cuts) spans.push_back({prev, c}), prev = c;
    spans.push_back({prev, end});
    // Last spans first become new curves; the first keeps the id.
    std::vector<int64_t> pieces(spans.size());
    for (size_t i = spans.size(); i-- > 1;) pieces[i] = pieceOf(id, spans[i].first, spans[i].second, false);
    // End point ties move to the last piece.
    int64_t a, b;
    endsOf(pieces.back(), &a, &b);
    dropConstraints([&](const Constraint& c) { return !keepsOnCut(c, id, e0.type == Line); });
    for (auto& [cid, c] : cons_)
      for (int k = 0; k < c.nrefs; ++k)
        if (c.refs[k] == endPt) c.refs[k] = b;
    pieceOf(id, spans[0].first, spans[0].second, true);
    pieces[0] = id;
    for (size_t i = 1; i < pieces.size(); ++i) {
      int64_t pa, pb, qa, qb;
      endsOf(pieces[i - 1], &pa, &pb);
      endsOf(pieces[i], &qa, &qb);
      addConsRaw(BS_SKC_COINCIDENT, {pb, qa});
      if (e0.type == Line) addConsRaw(BS_SKC_COLLINEAR, {pieces[0], pieces[i]});
      else {
        addConsRaw(BS_SKC_COINCIDENT, {ents_[pieces[i]].pts[0], ents_[id].pts[0]});
        addConsRaw(BS_SKC_EQUAL, {pieces[0], pieces[i]});
      }
      created.push_back(pieces[i]);
    }
  }
  touch();
  solve();
  *out = {{"deleted", deleted}, {"created", created}};
  return Status::Ok();
}

// Pieces of a picture's curve stay in the picture: fixed, so nothing has to hold them together.
Status Sketch::cutCurve(int64_t id, double x, double y, bool trim, json* out) {
  const Entity* e = entity(id);
  const int64_t pic = e ? e->picture : 0;
  const int8_t side = e ? e->side : 0;
  const int64_t mark = cons_.empty() ? 0 : cons_.rbegin()->first;
  Status st = trimOrBreak(id, x, y, trim, out);
  if (!st.ok() || !pic) return st;
  std::vector<int64_t> pieces{id};
  for (auto& c : (*out)["created"]) pieces.push_back(c.get<int64_t>());
  std::set<int64_t> mine;
  for (int64_t pid : pieces) {
    auto it = ents_.find(pid);
    if (it == ents_.end()) continue;
    it->second.picture = pic, it->second.side = side;
    mine.insert(pid);
    for (int64_t q : pointsOf(it->second)) ents_[q].picture = pic, mine.insert(q);
  }
  dropConstraints([&](const Constraint& c) {
    if (c.id <= mark) return false;
    for (int k = 0; k < c.nrefs; ++k)
      if (mine.count(c.refs[k])) return true;
    return false;
  });
  dropEmptyPictures();
  touch();
  solve();
  return st;
}

Status Sketch::trim(int64_t id, double x, double y, json* out) { return cutCurve(id, x, y, true, out); }
Status Sketch::breakAt(int64_t id, double x, double y, json* out) { return cutCurve(id, x, y, false, out); }

Status Sketch::extend(int64_t id, double x, double y, json* out) {
  const Entity* e = entity(id);
  if (!e || (e->type != Line && e->type != Arc)) return Status::Err(BS_ERR_INVALID_ARG, "Выберите отрезок или дугу");
  if (e->external) return Status::Err(BS_ERR_INVALID_ARG, "Спроецированную геометрию менять нельзя");
  if (e->picture) return Status::Err(BS_ERR_INVALID_ARG, "Контуры картинки закреплены. Чтобы менять линии по одной, сделайте их обычными");
  G g;
  geomOf(*this, id, &g);
  double end = g.type == Line ? 1 : g.span();
  double s = g.param(x, y);
  if (g.type == Arc && s > end) s = (s - end < kTwoPi - s) ? end : 0;
  bool atEnd = s > end / 2;  // extend the end nearest to the pick
  auto hs = hitsOn(*this, id, true);
  const Hit* best = nullptr;
  for (auto& h : hs) {
    double hsv = h.s;
    if (g.type == Line) {
      if (atEnd && hsv > 1 + kEps && (!best || hsv < best->s)) best = &h;
      if (!atEnd && hsv < -kEps && (!best || hsv > best->s)) best = &h;
    } else {  // arc: beyond the end going CCW, or before the start going CW
      if (hsv <= end + kEps) continue;
      double fwd = hsv - end, back = kTwoPi - hsv;
      double key = atEnd ? fwd : back;
      double bestKey = !best ? 1e300 : (atEnd ? best->s - end : kTwoPi - best->s);
      if (key < bestKey) best = &h;
    }
  }
  if (!best) return Status::Err(BS_ERR_INVALID_ARG, "Продлевать не до чего: на продолжении кривой ничего нет");
  pushUndo();
  int64_t pt = e->type == Line ? e->pts[atEnd ? 1 : 0] : e->pts[atEnd ? 2 : 1];
  // The moved end loses its old ties.
  dropConstraints([&](const Constraint& c) {
    if (c.type == BS_SKC_DISTANCE && c.nrefs == 1 && c.refs[0] == id) return true;  // length
    for (int k = 0; k < c.nrefs; ++k)
      if (c.refs[k] == pt) return true;
    return false;
  });
  if (g.type == Line) {
    ents_[pt].x = best->x, ents_[pt].y = best->y;
  } else {
    Entity& m = ents_[id];
    double a = normA(std::atan2(best->y - g.cy, best->x - g.cx));
    if (atEnd) m.a1 = a;
    else m.a0 = a;
    if (m.a1 <= m.a0) m.a1 += kTwoPi;
    ents_[pt].x = best->x, ents_[pt].y = best->y;
  }
  attachTo(pt, best->other, best->otherPt);
  touch();
  solve();
  *out = {{"point", pt}, {"to", best->other}};
  return Status::Ok();
}

// ------------------------------------------------------------------ corners

namespace {
// End of line `l` nearest to (x, y): 0 or 1.
int nearEnd(const G& l, double x, double y) {
  return std::hypot(l.x0 - x, l.y0 - y) <= std::hypot(l.x1 - x, l.y1 - y) ? 0 : 1;
}
}  // namespace

Status Sketch::corner(int64_t a, int64_t b, double r, double d1, double d2, bool fillet, json* out) {
  const Entity* ea = entity(a);
  const Entity* eb = entity(b);
  if (!ea || !eb || ea->type != Line || eb->type != Line || a == b)
    return Status::Err(BS_ERR_INVALID_ARG, "Выберите два отрезка, образующих угол");
  if (ea->picture || eb->picture) return Status::Err(BS_ERR_INVALID_ARG, "Контуры картинки закреплены. Чтобы менять линии по одной, сделайте их обычными");
  if (fillet ? !(r > 0) : !(d1 > 0 && d2 > 0)) return Status::Err(BS_ERR_INVALID_ARG, "Размер должен быть больше нуля");
  G ga, gb;
  geomOf(*this, a, &ga);
  geomOf(*this, b, &gb);
  auto ip = carrierHits(ga, gb);
  if (ip.empty()) return Status::Err(BS_ERR_INVALID_ARG, "Отрезки параллельны");
  double px = ip[0][0], py = ip[0][1];
  int ka = nearEnd(ga, px, py), kb = nearEnd(gb, px, py);
  // Unit directions from the corner along each line (towards its far end).
  double fax = ka ? ga.x0 : ga.x1, fay = ka ? ga.y0 : ga.y1, fbx = kb ? gb.x0 : gb.x1, fby = kb ? gb.y0 : gb.y1;
  double ux = fax - px, uy = fay - py, vx = fbx - px, vy = fby - py;
  double la = std::hypot(ux, uy), lb = std::hypot(vx, vy);
  if (la < 1e-9 || lb < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Отрезок вырожден");
  ux /= la, uy /= la, vx /= lb, vy /= lb;
  double cosT = std::clamp(ux * vx + uy * vy, -1.0, 1.0), theta = std::acos(cosT);
  if (theta < 1e-6 || theta > kTwoPi / 2 - 1e-6) return Status::Err(BS_ERR_INVALID_ARG, "Отрезки лежат на одной прямой");
  double ta = fillet ? r / std::tan(theta / 2) : d1, tb = fillet ? r / std::tan(theta / 2) : d2;
  if (ta > la + 1e-9 || tb > lb + 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Слишком большой размер для этих отрезков");
  pushUndo();
  int64_t pa = ea->pts[ka], pb = eb->pts[kb];
  // The ends move away from the corner. What held them (sizes, symmetry, an axis) keeps holding
  // the corner itself: a point where the two lines would meet takes their place.
  const bool cons = ea->construction;
  const int64_t farA = ea->pts[1 - ka], farB = eb->pts[1 - kb];
  auto atEnd = [&](int64_t id) { return id == pa || id == pb; };
  dropConstraints([&](const Constraint& c) {
    bool ours = false, line = false;
    for (int k = 0; k < c.nrefs; ++k) ours |= atEnd(c.refs[k]), line |= c.refs[k] == a || c.refs[k] == b;
    if (c.type == BS_SKC_COINCIDENT && atEnd(c.refs[0]) && atEnd(c.refs[1])) return true;
    if (c.type == BS_SKC_POINT_ON_CURVE && ours && line) return true;  // an end on the other line
    if (c.pattern) return ours;
    // "Equal length" meant the uncut lines; between the two cut ones it still holds.
    return c.type == BS_SKC_EQUAL && line && !((c.refs[0] == a || c.refs[0] == b) && (c.refs[1] == a || c.refs[1] == b));
  });
  auto wholeLine = [&](const Constraint& c) {  // measures or halves one of the lines
    if (c.type == BS_SKC_MIDPOINT) return c.refs[1] == a || c.refs[1] == b;
    return (c.type == BS_SKC_DISTANCE || c.type == BS_SKC_DISTANCE_X || c.type == BS_SKC_DISTANCE_Y) && c.nrefs == 1 &&
           (c.refs[0] == a || c.refs[0] == b);
  };
  bool held = !fillet;  // a chamfer is measured from the corner
  for (auto& [cid, c] : cons_) {
    held |= wholeLine(c);
    for (int k = 0; k < c.nrefs; ++k) held |= atEnd(c.refs[k]);
  }
  int64_t v = 0;
  if (held) {
    v = addPointRaw(px, py, 0);
    std::set<std::pair<int32_t, std::vector<int64_t>>> have;
    std::set<int64_t> twice;
    for (auto& [cid, c] : cons_) {
      bool touched = false;
      if (wholeLine(c)) {
        bool onA = c.refs[c.type == BS_SKC_MIDPOINT ? 1 : 0] == a;
        // Keep the direction start -> end: the sign of horizontal and vertical sizes depends on it.
        int64_t s = onA ? (ka ? farA : v) : (kb ? farB : v), e = onA ? (ka ? v : farA) : (kb ? v : farB);
        if (c.type == BS_SKC_MIDPOINT) c.type = BS_SKC_SYMMETRIC, c.refs = {s, e, c.refs[0], 0}, c.nrefs = 3;
        else c.refs = {s, e, 0, 0}, c.nrefs = 2;
        touched = true;
      }
      for (int k = 0; k < c.nrefs; ++k)
        if (atEnd(c.refs[k])) c.refs[k] = v, touched = true;
      if (!touched) continue;
      c.restore.clear();
      std::vector<int64_t> key(c.refs.begin(), c.refs.begin() + c.nrefs);
      std::sort(key.begin(), key.end());
      if (!c.isDimension() && !have.insert({c.type, key}).second) twice.insert(cid);
    }
    dropConstraints([&](const Constraint& c) { return twice.count(c.id) > 0; });
  }
  double ax = px + ux * ta, ay = py + uy * ta, bx = px + vx * tb, by = py + vy * tb;
  ents_[pa].x = ax, ents_[pa].y = ay;
  ents_[pb].x = bx, ents_[pb].y = by;
  int64_t nid;
  auto mm = [](double x) {
    char buf[64];
    std::snprintf(buf, sizeof buf, "%.6g mm", x);
    return std::string(buf);
  };
  if (fillet) {
    // Centre on the bisector.
    double bxs = ux + vx, bys = uy + vy, bl = std::hypot(bxs, bys);
    double dc = r / std::sin(theta / 2);
    double cx = px + bxs / bl * dc, cy = py + bys / bl * dc;
    double a0 = std::atan2(ay - cy, ax - cx), a1 = std::atan2(by - cy, bx - cx);
    // The short arc between the two tangent points, CCW.
    double sp = normA(a1 - a0);
    bool swap = sp > kTwoPi / 2;
    nid = addArcRaw(cx, cy, r, swap ? a1 : a0, swap ? a0 : a1, cons);
    const Entity& arc = ents_[nid];
    addConsRaw(BS_SKC_COINCIDENT, {swap ? arc.pts[2] : arc.pts[1], pa});
    addConsRaw(BS_SKC_COINCIDENT, {swap ? arc.pts[1] : arc.pts[2], pb});
    addConsRaw(BS_SKC_TANGENT, {a, nid});
    addConsRaw(BS_SKC_TANGENT, {b, nid});
    addDimRaw(BS_SKC_RADIUS, {nid}, mm(r), cx, cy);
  } else {
    nid = addLineRaw(ax, ay, bx, by, cons);
    const Entity& l = ents_[nid];
    addConsRaw(BS_SKC_COINCIDENT, {l.pts[0], pa});
    addConsRaw(BS_SKC_COINCIDENT, {l.pts[1], pb});
    addDimRaw(BS_SKC_DISTANCE, {v, pa}, mm(d1), (px + ax) / 2, (py + ay) / 2);
    addDimRaw(BS_SKC_DISTANCE, {v, pb}, mm(d2), (px + bx) / 2, (py + by) / 2);
  }
  if (v) {
    addConsRaw(BS_SKC_POINT_ON_CURVE, {v, a});
    addConsRaw(BS_SKC_POINT_ON_CURVE, {v, b});
  }
  touch();
  solve();
  *out = {{"created", {nid}}};
  return Status::Ok();
}

// ------------------------------------------------------------------ offset

Status Sketch::offset(const std::vector<int64_t>& idsIn, double dist, double sx, double sy, json* out) {
  if (!(dist > 0) || !std::isfinite(dist)) return Status::Err(BS_ERR_INVALID_ARG, "Смещение должно быть больше нуля");
  std::vector<int64_t> ids;
  for (int64_t id : idsIn) {
    const Entity* e = entity(id);
    if (e && (e->type == Line || e->type == Arc || e->type == Circle)) ids.push_back(id);
  }
  if (ids.empty()) return Status::Err(BS_ERR_INVALID_ARG, "Выберите отрезки, дуги или окружности");
  if (Status b = fewPictureCurves(ids); !b.ok()) return b;
  // Order the chain end to end; remember the direction of travel per curve.
  struct C {
    int64_t id;
    G g;
    bool rev;
  };
  std::vector<C> chain;
  for (int64_t id : ids) {
    C c{id, {}, false};
    geomOf(*this, id, &c.g);
    chain.push_back(c);
  }
  auto sxy = [](const C& c, double* x, double* y) {
    if (c.g.type == Line) *x = c.rev ? c.g.x1 : c.g.x0, *y = c.rev ? c.g.y1 : c.g.y0;
    else c.g.at(c.rev ? c.g.span() : 0, x, y);
  };
  auto exy = [](const C& c, double* x, double* y) {
    if (c.g.type == Line) *x = c.rev ? c.g.x0 : c.g.x1, *y = c.rev ? c.g.y0 : c.g.y1;
    else c.g.at(c.rev ? 0 : c.g.span(), x, y);
  };
  bool single = chain.size() == 1 && chain[0].g.type == Circle;
  if (!single) {
    for (auto& c : chain)
      if (c.g.type == Circle) return Status::Err(BS_ERR_INVALID_ARG, "Окружность смещается только отдельно");
    std::vector<C> ord{chain[0]};
    std::vector<bool> used(chain.size(), false);
    used[0] = true;
    // grow both ways
    for (bool grew = true; grew;) {
      grew = false;
      for (size_t i = 0; i < chain.size(); ++i) {
        if (used[i]) continue;
        double ex, ey, bx, by;
        exy(ord.back(), &ex, &ey);
        sxy(ord.front(), &bx, &by);
        C c = chain[i];
        double cs[2], ce[2];
        c.rev = false;
        sxy(c, &cs[0], &cs[1]);
        exy(c, &ce[0], &ce[1]);
        if (std::hypot(cs[0] - ex, cs[1] - ey) < 1e-6) { ord.push_back(c); used[i] = grew = true; continue; }
        if (std::hypot(ce[0] - ex, ce[1] - ey) < 1e-6) { c.rev = true; ord.push_back(c); used[i] = grew = true; continue; }
        if (std::hypot(ce[0] - bx, ce[1] - by) < 1e-6) { ord.insert(ord.begin(), c); used[i] = grew = true; continue; }
        if (std::hypot(cs[0] - bx, cs[1] - by) < 1e-6) { c.rev = true; ord.insert(ord.begin(), c); used[i] = grew = true; continue; }
      }
    }
    if (ord.size() != chain.size()) return Status::Err(BS_ERR_INVALID_ARG, "Выбранные кривые должны идти одной цепочкой");
    chain = ord;
  }
  bool closed = false;
  if (!single && chain.size() > 1) {
    double a[2], b[2];
    sxy(chain.front(), &a[0], &a[1]);
    exy(chain.back(), &b[0], &b[1]);
    closed = std::hypot(a[0] - b[0], a[1] - b[1]) < 1e-6;
  }
  // Side: left of travel (+1) or right (-1), from the pick point vs. the nearest curve. Next to a
  // corner two curves are equally near: the one seen most squarely decides.
  int side = 1;
  {
    double best = 1e300, square = -1;
    for (const C& c : chain) {
      double t = c.g.param(sx, sy), tx, ty, px, py;
      if (c.g.type != Circle) {
        double hi = c.g.type == Line ? 1 : c.g.span();
        if (c.g.type == Arc && t > hi) t = t - hi < kTwoPi - t ? hi : 0;
        t = std::clamp(t, 0.0, hi);
      }
      c.g.at(t, &px, &py);
      if (c.g.type == Line) {
        tx = c.g.x1 - c.g.x0, ty = c.g.y1 - c.g.y0;
      } else {
        double a = (c.g.type == Arc ? c.g.a0 : 0) + t;
        tx = -std::sin(a), ty = std::cos(a);
      }
      if (c.rev) tx = -tx, ty = -ty;
      double d = std::hypot(sx - px, sy - py), off = (tx * (sy - py) - ty * (sx - px)) / std::hypot(tx, ty);
      if (d > best + 1e-7 || (d > best - 1e-7 && std::abs(off) <= square)) continue;
      best = std::min(d, best), square = std::abs(off), side = off >= 0 ? 1 : -1;
    }
  }
  // An arc smaller than the offset disappears: its neighbours meet in a corner.
  if (chain.size() > 2)
    for (size_t i = 0; i < chain.size() && chain.size() > 2;) {
      const C& c = chain[i];
      bool inner = closed || (i > 0 && i + 1 < chain.size());
      if (c.g.type == Arc && inner && c.g.r - dist * (c.rev ? -1 : 1) * side <= 1e-6) chain.erase(chain.begin() + i);
      else ++i;
    }
  // Smooth joints (line into arc) stay smooth: direction of travel at the end / start of a piece.
  auto travel = [&](const C& c, bool start) {
    if (c.g.type == Line) return std::atan2(c.g.y1 - c.g.y0, c.g.x1 - c.g.x0) + (c.rev ? kTwoPi / 2 : 0);
    double a = c.g.a0 + (start != c.rev ? 0 : c.g.span());
    return a + (c.rev ? -kTwoPi / 4 : kTwoPi / 4);
  };
  auto smooth = [&](size_t i) {  // joint before piece i
    size_t n = chain.size();
    if (single || n < 2 || (i % n == 0 && !closed)) return false;
    const C &p = chain[(i + n - 1) % n], &q = chain[i % n];
    if (p.g.type == Line && q.g.type == Line) return false;
    return std::abs(std::remainder(travel(p, false) - travel(q, true), kTwoPi)) < 1e-5;
  };
  // Start a loop at a corner, if it has one.
  bool allSmooth = closed;
  for (size_t i = 0; closed && i < chain.size(); ++i)
    if (!smooth(i)) {
      std::rotate(chain.begin(), chain.begin() + i, chain.end());
      allSmooth = false;
      break;
    }
  // Offset carriers.
  std::vector<G> og;
  for (auto& c : chain) {
    G o = c.g;
    if (o.type == Line) {
      double tx = o.x1 - o.x0, ty = o.y1 - o.y0, l = std::hypot(tx, ty);
      double nx = -ty / l, ny = tx / l;  // left of x0->x1
      double sgn = (c.rev ? -1 : 1) * side;
      o.x0 += nx * dist * sgn, o.y0 += ny * dist * sgn, o.x1 += nx * dist * sgn, o.y1 += ny * dist * sgn;
    } else {
      // left of CCW travel is the inside
      double sgn = (c.rev ? -1 : 1) * side;
      o.r -= dist * sgn;
      if (o.r <= 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Смещение больше радиуса дуги");
    }
    og.push_back(o);
  }
  pushUndo();
  // Joints: neighbours meet at their carriers' intersection nearest to the old joint.
  size_t n = chain.size();
  std::vector<std::array<double, 2>> js(n + 1);  // joint i = start of piece i
  auto ends = [&](size_t i, bool start, double* x, double* y) {
    C c = chain[i];
    c.g = og[i];
    if (start) sxy(c, x, y);
    else exy(c, x, y);
  };
  for (size_t i = 0; i <= n; ++i) {
    bool hasPrev = i > 0 || closed, hasNext = i < n || closed;
    size_t ip = (i + n - 1) % n, in = i % n;
    if (i == n && !closed) {
      ends(n - 1, false, &js[i][0], &js[i][1]);
      continue;
    }
    if (!hasPrev) {
      ends(0, true, &js[i][0], &js[i][1]);
      continue;
    }
    (void)hasNext;
    double ox, oy, qx, qy;  // old joint (between the neighbours of a vanished arc)
    sxy(chain[in], &ox, &oy);
    exy(chain[ip], &qx, &qy);
    ox = (ox + qx) / 2, oy = (oy + qy) / 2;
    auto hs = carrierHits(og[ip], og[in]);
    if (hs.empty() || smooth(i)) {  // tangent / parallel: meet at the offset of the old joint
      ends(in, true, &js[i][0], &js[i][1]);
      continue;
    }
    std::sort(hs.begin(), hs.end(), [&](auto& p, auto& q) {
      return std::hypot(p[0] - ox, p[1] - oy) < std::hypot(q[0] - ox, q[1] - oy);
    });
    js[i] = hs[0];
  }
  if (closed) js[n] = js[0];
  json created = json::array();
  std::vector<int64_t> made;
  int64_t firstDim = 0;
  std::string firstName;
  // Distance from the source: one driving dimension, the rest follow it. A run of pieces with
  // smooth joints needs it once: tangency passes it on.
  int64_t freeLine = 0;
  if (allSmooth)
    for (size_t i = 0; i < n; ++i)
      if (chain[i].g.type == Line) freeLine = chain[i].id;  // its direction comes from its two arcs
  auto follow = [&](int64_t a, int64_t b, double x, double y) {
    std::string expr = firstDim ? firstName : literalQuantity(dist, kDimLength, params_->units());
    int64_t dim = addDimRaw(BS_SKC_DISTANCE, {a, b}, expr, x, y);
    if (!dim || firstDim) return;
    firstDim = dim;
    if (const Param* pp = params_->get(cons_[dim].paramId)) firstName = pp->name;
  };
  for (size_t i = 0; i < n; ++i) {
    const C& c = chain[i];
    const bool measured = i == 0 || !smooth(i);
    double x0 = js[i][0], y0 = js[i][1], x1 = js[i + 1][0], y1 = js[i + 1][1];
    if (c.rev) std::swap(x0, x1), std::swap(y0, y1);
    int64_t nid;
    const Entity& src = ents_[c.id];
    if (og[i].type == Line) {
      nid = addLineRaw(x0, y0, x1, y1, src.construction);
      if (c.id != freeLine) addConsRaw(BS_SKC_PARALLEL, {c.id, nid});
      if (measured) follow(src.pts[0], nid, (x0 + x1) / 2, (y0 + y1) / 2);
    } else if (og[i].type == Circle) {
      nid = addCircleRaw(og[i].cx, og[i].cy, og[i].r, src.construction);
      addConsRaw(BS_SKC_CONCENTRIC, {c.id, nid});
      follow(c.id, nid, og[i].cx + og[i].r, og[i].cy);
    } else {
      double a0 = std::atan2(y0 - og[i].cy, x0 - og[i].cx), a1 = std::atan2(y1 - og[i].cy, x1 - og[i].cx);
      nid = addArcRaw(og[i].cx, og[i].cy, og[i].r, a0, a1, src.construction);
      addConsRaw(BS_SKC_CONCENTRIC, {c.id, nid});
      if (measured)
        follow(c.id, nid, og[i].cx + og[i].r * std::cos((a0 + a1) / 2), og[i].cy + og[i].r * std::sin((a0 + a1) / 2));
    }
    made.push_back(nid);
    created.push_back(nid);
  }
  // Join the new pieces end to end.
  auto endPt = [&](int64_t id, bool start, bool rev) {
    const Entity& e = ents_[id];
    bool first = start != rev;
    return e.type == Line ? e.pts[first ? 0 : 1] : e.pts[first ? 1 : 2];
  };
  for (size_t i = 1; i < n; ++i)
    addConsRaw(BS_SKC_COINCIDENT, {endPt(made[i - 1], false, chain[i - 1].rev), endPt(made[i], true, chain[i].rev)});
  if (closed && n > 1)
    addConsRaw(BS_SKC_COINCIDENT, {endPt(made[n - 1], false, chain[n - 1].rev), endPt(made[0], true, chain[0].rev)});
  for (size_t i = closed ? 0 : 1; i < n; ++i)
    if (smooth(i)) {
      int64_t p = made[(i + n - 1) % n], q = made[i];
      if (ents_[q].type == Line) std::swap(p, q);  // the line first
      addConsRaw(BS_SKC_TANGENT, {p, q});
    }
  touch();
  solve();
  *out = {{"created", created}, {"dimension", firstDim}};
  return Status::Ok();
}

// ------------------------------------------------------------------ move / rotate / scale

Status Sketch::transformSel(const std::vector<int64_t>& idsIn, double dx, double dy, double angle, double cx, double cy,
                            double scale, bool copy, json* out) {
  if (!std::isfinite(dx) || !std::isfinite(dy) || !std::isfinite(angle) || !(scale > 0))
    return Status::Err(BS_ERR_INVALID_ARG, "Некорректное преобразование");
  Status st;
  auto ids = normalizeSelection(idsIn, &st);
  if (!st.ok()) return st;
  double ca = std::cos(angle), sa = std::sin(angle);
  auto T = [&](double x, double y, double* rx, double* ry) {
    double px = (x - cx) * scale, py = (y - cy) * scale;
    *rx = cx + px * ca - py * sa + dx;
    *ry = cy + px * sa + py * ca + dy;
  };
  bool rot = std::abs(std::remainder(angle, kTwoPi)) > 1e-9;
  if (!copy) wholePictures(ids);  // a picture moves as one
  pushUndo();
  if (copy) {
    // Copies keep their shape constraints; sizes are not linked to the source.
    std::vector<int64_t> created;
    copyTransformed(ids, T, angle, !rot, &created, true);
    copyInternal(curveMap(ids, created), T, !rot, false);
    for (size_t i = 0; i < created.size(); ++i) {
      Entity& e = ents_[created[i]];
      if (e.type != Circle && e.type != Arc) continue;  // ellipses and splines are already scaled
      e.r = ents_[ids[i]].r * scale;
      if (e.type == Arc) {
        double cx0 = ents_[e.pts[0]].x, cy0 = ents_[e.pts[0]].y;
        ents_[e.pts[1]].x = cx0 + e.r * std::cos(e.a0), ents_[e.pts[1]].y = cy0 + e.r * std::sin(e.a0);
        ents_[e.pts[2]].x = cx0 + e.r * std::cos(e.a1), ents_[e.pts[2]].y = cy0 + e.r * std::sin(e.a1);
      }
    }
    if (!pics_.empty()) copyPictures(ids, created, dx, dy, angle, cx, cy, scale);
    touch();
    solve();
    *out = {{"created", created}};
    return Status::Ok();
  }
  for (int64_t p : picturesOf(ids)) placePicture(p, dx, dy, angle, cx, cy, scale);
  // In place: move the points; external ties may pull them back in the solve.
  std::set<int64_t> pts;
  for (int64_t id : ids) {
    const Entity& e = ents_[id];
    if (e.type == Point) pts.insert(id);
    for (int64_t p : pointsOf(e)) pts.insert(p);
  }
  for (int64_t p : pts) {
    Entity& e = ents_[p];
    T(e.x, e.y, &e.x, &e.y);
  }
  for (int64_t id : ids) {
    Entity& e = ents_[id];
    if (e.type == Circle || e.type == Arc || e.type == Ellipse || e.type == EllipseArc) e.r *= scale;
    if (e.type == Ellipse || e.type == EllipseArc) e.r2 *= scale, e.rot = normA(e.rot + angle);
    if (e.type == Arc) {
      double span = e.a1 - e.a0;
      e.a0 = normA(e.a0 + angle);
      e.a1 = e.a0 + span;
    }
  }
  std::set<int64_t> sel(ids.begin(), ids.end());
  sel.insert(pts.begin(), pts.end());
  auto inside = [&](const Constraint& c) {
    for (int k = 0; k < c.nrefs; ++k)
      if (!sel.count(c.refs[k])) return false;
    return c.nrefs > 0;
  };
  // Rotation breaks horizontal / vertical inside the selection; fixed points move with it.
  dropConstraints([&](const Constraint& c) {
    if (!inside(c)) return false;
    if (rot && (c.type == BS_SKC_HORIZONTAL || c.type == BS_SKC_VERTICAL || c.type == BS_SKC_DISTANCE_X ||
                c.type == BS_SKC_DISTANCE_Y))
      return true;
    return false;
  });
  for (auto& [cid, c] : cons_) {
    if (!inside(c)) continue;
    if (c.type == BS_SKC_FIX) T(c.data[0], c.data[1], &c.data[0], &c.data[1]);
    if (c.isDimension() && scale != 1 && c.type != BS_SKC_ANGLE && c.paramId) {
      // Sizes scale: only plain numbers are rewritten (formulas are left to the user).
      const Param* p = params_->get(c.paramId);
      if (p && p->expr.isLiteral() && c.driving) {
        c.value *= scale;
        params_->setExpr(c.paramId, literalQuantity(c.value, kDimLength, params_->units()));
      }
    }
    T(c.lx, c.ly, &c.lx, &c.ly);
  }
  touch();
  solve();
  *out = {{"moved", ids}};
  return Status::Ok();
}

}  // namespace bs::sk
