#include "sketch/solver.h"

#include <chrono>
#include <cmath>
#include <functional>

#include "planegcs/GCS.h"

namespace bs::sk {

namespace {
constexpr double kTwoPi = 6.283185307179586;
constexpr double M_PI_ = 3.141592653589793;
// target = sum(w_i * p_i), constant weights (duplicate params allowed).
class LinCons : public GCS::Constraint {
 public:
  LinCons(double* target, const std::vector<double*>& terms, const std::vector<double>& w, double c = 0)
      : w_(w), c_(c) {
    pvec.push_back(target);
    for (double* t : terms) pvec.push_back(t);
    origpvec = pvec;
    rescale();
  }
  double error() override {
    double e = *pvec[0] - c_;
    for (size_t i = 0; i < w_.size(); ++i) e -= w_[i] * *pvec[i + 1];
    return scale * e;
  }
  double grad(double* param) override {
    double d = param == pvec[0] ? 1 : 0;
    for (size_t i = 0; i < w_.size(); ++i)
      if (pvec[i + 1] == param) d -= w_[i];
    return scale * d;
  }

 private:
  std::vector<double> w_;
  double c_;
};

// p = c + R(m * theta) (s - c), one coordinate. pvec: p, sx, sy, cx, cy, theta.
class RotCons : public GCS::Constraint {
 public:
  RotCons(int comp, double m, double* p, double* sx, double* sy, double* cx, double* cy, double* th)
      : comp_(comp), m_(m) {
    pvec = {p, sx, sy, cx, cy, th};
    origpvec = pvec;
    rescale();
  }
  double error() override {
    double a = m_ * *pvec[5], ca = std::cos(a), sa = std::sin(a);
    double dx = *pvec[1] - *pvec[3], dy = *pvec[2] - *pvec[4];
    double v = comp_ == 0 ? *pvec[3] + ca * dx - sa * dy : *pvec[4] + sa * dx + ca * dy;
    return scale * (*pvec[0] - v);
  }
  double grad(double* param) override {
    double a = m_ * *pvec[5], ca = std::cos(a), sa = std::sin(a);
    double dx = *pvec[1] - *pvec[3], dy = *pvec[2] - *pvec[4];
    double g[6];
    if (comp_ == 0) {
      g[0] = 1, g[1] = -ca, g[2] = sa, g[3] = -1 + ca, g[4] = -sa, g[5] = m_ * (sa * dx + ca * dy);
    } else {
      g[0] = 1, g[1] = -sa, g[2] = -ca, g[3] = sa, g[4] = -1 + ca, g[5] = -m_ * (ca * dx - sa * dy);
    }
    double d = 0;
    for (int i = 0; i < 6; ++i)
      if (pvec[i] == param) d += g[i];
    return scale * d;
  }

 private:
  int comp_;
  double m_;
};

// Circular copy with a per-copy function (0.28): one coordinate of
//   p = c + R(m * theta + a0) (s0 + d - c + M (s - s0 - d)) + off
// pvec: p, sx, sy, s0x, s0y, cx, cy, theta. M, d, off constant.
class ModRotCons : public GCS::Constraint {
 public:
  ModRotCons(int comp, double m, double a0, const double M[4], const double d[2], const double off[2], double* p,
             double* sx, double* sy, double* s0x, double* s0y, double* cx, double* cy, double* th)
      : comp_(comp), m_(m), a0_(a0) {
    for (int i = 0; i < 4; ++i) M_[i] = M[i];
    d_[0] = d[0], d_[1] = d[1], off_[0] = off[0], off_[1] = off[1];
    pvec = {p, sx, sy, s0x, s0y, cx, cy, th};
    origpvec = pvec;
    rescale();
  }
  void u(double* ux, double* uy) const {
    double vx = *pvec[1] - *pvec[3] - d_[0], vy = *pvec[2] - *pvec[4] - d_[1];
    *ux = *pvec[3] + d_[0] - *pvec[5] + M_[0] * vx + M_[1] * vy;
    *uy = *pvec[4] + d_[1] - *pvec[6] + M_[2] * vx + M_[3] * vy;
  }
  double error() override {
    double a = m_ * *pvec[7] + a0_, ca = std::cos(a), sa = std::sin(a), ux, uy;
    u(&ux, &uy);
    double v = comp_ == 0 ? *pvec[5] + ca * ux - sa * uy + off_[0] : *pvec[6] + sa * ux + ca * uy + off_[1];
    return scale * (*pvec[0] - v);
  }
  double grad(double* param) override {
    double a = m_ * *pvec[7] + a0_, ca = std::cos(a), sa = std::sin(a), ux, uy;
    u(&ux, &uy);
    // rows of R for this component: v = c_comp + r0 * ux + r1 * uy
    double r0 = comp_ == 0 ? ca : sa, r1 = comp_ == 0 ? -sa : ca;
    // du/d(sx, sy, s0x, s0y, cx, cy)
    double dux[6] = {M_[0], M_[1], 1 - M_[0], -M_[1], -1, 0};
    double duy[6] = {M_[2], M_[3], -M_[2], 1 - M_[3], 0, -1};
    double g[8];
    g[0] = 1;
    for (int i = 0; i < 6; ++i) g[i + 1] = -(r0 * dux[i] + r1 * duy[i]);
    g[5] -= comp_ == 0 ? 1 : 0;
    g[6] -= comp_ == 1 ? 1 : 0;
    double dv = comp_ == 0 ? m_ * (-sa * ux - ca * uy) : m_ * (ca * ux - sa * uy);
    g[7] = -dv;
    double d = 0;
    for (int i = 0; i < 8; ++i)
      if (pvec[i] == param) d += g[i];
    return scale * d;
  }

 private:
  int comp_;
  double m_, a0_, M_[4], d_[2], off_[2];
};

double normAngle(double a) {
  a = std::fmod(a, kTwoPi);
  if (a < 0) a += kTwoPi;
  return a;
}
}  // namespace

Solver::Solver(Sketch& sk) : sk_(sk) {}
Solver::~Solver() = default;

double* Solver::param(double v) {
  pool_.push_back(v);
  return &pool_.back();
}

GCS::Point* Solver::point(int64_t id) {
  auto it = pts_.find(id);
  return it == pts_.end() ? nullptr : it->second.get();
}
GCS::Line* Solver::line(int64_t id) {
  auto it = lines_.find(id);
  return it == lines_.end() ? nullptr : it->second.get();
}
GCS::Ellipse* Solver::ellipseLike(int64_t id) {
  auto it = ellipses_.find(id);
  if (it != ellipses_.end()) return it->second.get();
  auto ia = earcs_.find(id);
  return ia == earcs_.end() ? nullptr : ia->second.get();
}

GCS::Circle* Solver::circleLike(int64_t id) {
  auto it = circles_.find(id);
  if (it != circles_.end()) return it->second.get();
  auto ia = arcs_.find(id);
  return ia == arcs_.end() ? nullptr : ia->second.get();
}

int64_t Solver::sharedEndpoint(int64_t a, int64_t b) const {
  auto ends = [&](int64_t id, int64_t out[2]) {
    const Entity* e = sk_.entity(id);
    if (!e) return 0;
    if (e->type == Line) { out[0] = e->pts[0]; out[1] = e->pts[1]; return 2; }
    if (e->type == Arc || e->type == EllipseArc) { out[0] = e->pts[1]; out[1] = e->pts[2]; return 2; }
    if (e->type == Spline) { out[0] = e->poles.front(); out[1] = e->poles.back(); return 2; }
    return 0;
  };
  int64_t ea[2], eb[2];
  int na = ends(a, ea), nb = ends(b, eb);
  if (!na || !nb) return 0;
  // The ends may be joined directly or through other points of the same corner.
  std::map<int64_t, std::vector<int64_t>> next;
  for (auto& [cid, c] : sk_.cons_)
    if (c.type == BS_SKC_COINCIDENT && c.nrefs == 2)
      next[c.refs[0]].push_back(c.refs[1]), next[c.refs[1]].push_back(c.refs[0]);
  for (int i = 0; i < na; ++i) {
    std::set<int64_t> seen{ea[i]};
    std::vector<int64_t> todo{ea[i]};
    while (!todo.empty()) {
      int64_t p = todo.back();
      todo.pop_back();
      for (int j = 0; j < nb; ++j)
        if (p == eb[j]) return ea[i];
      if (auto it = next.find(p); it != next.end())
        for (int64_t q : it->second)
          if (seen.insert(q).second) todo.push_back(q);
    }
  }
  return 0;
}

int64_t Solver::endOnCurve(int64_t a, int64_t b) const {
  const Entity* e = sk_.entity(a);
  if (!e || (e->type != Line && e->type != Arc)) return 0;
  int k0 = e->type == Line ? 0 : 1;
  for (auto& [cid, c] : sk_.cons_)
    if (c.type == BS_SKC_POINT_ON_CURVE && c.refs[1] == b && (c.refs[0] == e->pts[k0] || c.refs[0] == e->pts[k0 + 1]))
      return c.refs[0];
  return 0;
}

void Solver::build(const std::vector<Target>* targets, int64_t turning) {
  sys_ = std::make_unique<GCS::System>();
  pool_.clear();
  unknowns_.clear();
  pts_.clear();
  lines_.clear();
  circles_.clear();
  arcs_.clear();
  ellipses_.clear();
  earcs_.clear();
  splines_.clear();
  curveParam_.clear();
  passive_.clear();
  passiveCopies_.clear();
  patTheta_.clear();
  tagToCons_.clear();
  targets_.clear();
  targetPts_.clear();

  // Built-in references (constants).
  {
    auto o = std::make_unique<GCS::Point>(param(0), param(0));
    GCS::Point origin = *o;
    pts_[BS_SK_ORIGIN] = std::move(o);
    auto h = std::make_unique<GCS::Line>();
    h->p1 = origin;
    h->p2 = GCS::Point(param(1), param(0));
    lines_[BS_SK_H_AXIS] = std::move(h);
    auto v = std::make_unique<GCS::Line>();
    v->p1 = origin;
    v->p2 = GCS::Point(param(0), param(1));
    lines_[BS_SK_V_AXIS] = std::move(v);
  }

  choosePassive(targets);
  // Points first.
  for (auto& [id, e] : sk_.ents_) {
    if (e.type != Point || passive_.count(id)) continue;
    double* x = param(e.x);
    double* y = param(e.y);
    pts_[id] = std::make_unique<GCS::Point>(x, y);
    if (!e.external && !e.picture) {
      unknowns_.push_back(x);
      unknowns_.push_back(y);
    }
  }
  // Curves.
  for (auto& [id, e] : sk_.ents_) {
    if (passive_.count(id)) continue;
    switch (e.type) {
      case Line: {
        auto l = std::make_unique<GCS::Line>();
        l->p1 = *point(e.pts[0]);
        l->p2 = *point(e.pts[1]);
        lines_[id] = std::move(l);
        break;
      }
      case Circle: {
        auto c = std::make_unique<GCS::Circle>();
        c->center = *point(e.pts[0]);
        c->rad = param(e.r);
        if (!e.external && !e.picture) unknowns_.push_back(c->rad);
        circles_[id] = std::move(c);
        break;
      }
      case Arc: {
        auto a = std::make_unique<GCS::Arc>();
        a->center = *point(e.pts[0]);
        a->start = *point(e.pts[1]);
        a->end = *point(e.pts[2]);
        a->rad = param(e.r);
        double a0 = e.a0, a1 = e.a1;
        while (a1 <= a0) a1 += kTwoPi;
        a->startAngle = param(a0);
        a->endAngle = param(a1);
        if (!e.external && !e.picture) {
          unknowns_.push_back(a->rad);
          unknowns_.push_back(a->startAngle);
          unknowns_.push_back(a->endAngle);
        }
        sys_->addConstraintArcRules(*a, 0);
        arcs_[id] = std::move(a);
        break;
      }
      case Ellipse:
      case EllipseArc: {
        // PlaneGCS form: centre, focus 1 and the minor radius.
        double cx = sk_.ents_[e.pts[0]].x, cy = sk_.ents_[e.pts[0]].y;
        double f = std::sqrt(std::max(e.r * e.r - e.r2 * e.r2, 0.0));
        std::unique_ptr<GCS::Ellipse> el;
        GCS::ArcOfEllipse* ae = nullptr;
        if (e.type == EllipseArc) {
          auto a = std::make_unique<GCS::ArcOfEllipse>();
          ae = a.get();
          el = std::move(a);
        } else {
          el = std::make_unique<GCS::Ellipse>();
        }
        el->center = *point(e.pts[0]);
        el->focus1 = GCS::Point(param(cx + f * std::cos(e.rot)), param(cy + f * std::sin(e.rot)));
        el->radmin = param(e.r2);
        if (!e.external) {
          unknowns_.push_back(el->focus1.x);
          unknowns_.push_back(el->focus1.y);
          unknowns_.push_back(el->radmin);
        }
        if (ae) {
          ae->start = *point(e.pts[1]);
          ae->end = *point(e.pts[2]);
          double a0 = e.a0, a1 = e.a1;
          while (a1 <= a0) a1 += kTwoPi;
          ae->startAngle = param(a0);
          ae->endAngle = param(a1);
          if (!e.external) {
            unknowns_.push_back(ae->startAngle);
            unknowns_.push_back(ae->endAngle);
          }
          sys_->addConstraintArcOfEllipseRules(*ae, 0);
          el.release();
          earcs_[id].reset(ae);
        } else {
          ellipses_[id] = std::move(el);
        }
        break;
      }
      case Spline: {
        auto b = std::make_unique<GCS::BSpline>();
        bool ok = e.poles.size() >= 2;
        for (int64_t p : e.poles) {
          GCS::Point* q = point(p);
          if (!q) ok = false;
          else b->poles.push_back(*q);
        }
        if (!ok) break;
        for (size_t k = 0; k < e.poles.size(); ++k) b->weights.push_back(param(k < e.weights.size() ? e.weights[k] : 1));
        for (double u : e.knots) b->knots.push_back(param(u));
        b->mult = std::vector<int>(e.mults.begin(), e.mults.end());
        b->degree = e.degree;
        b->periodic = false;
        b->start = b->poles.front();
        b->end = b->poles.back();
        b->setupFlattenedKnots();
        splines_[id] = std::move(b);
        break;
      }
      default:
        break;
    }
  }

  // Constraints.
  int tag = 1;
  for (auto& [id, c] : sk_.cons_) {
    if (c.isDimension() && !c.driving) continue;
    if (c.pattern && sk_.pats_.count(c.pattern)) continue;  // held by the pattern link
    if ((id == turning && addTurning(c, tag)) || addConstraint(c, tag)) {
      tagToCons_[tag] = id;
      ++tag;
    }
  }

  // Linked patterns.
  for (auto& [pid, p] : sk_.pats_)
    if (addPattern(p, tag)) {
      tagToCons_[tag] = pid;
      ++tag;
    }

  // Drag targets (temporary, lower priority).
  if (targets) {
    for (auto& t : *targets) {
      double* tx = param(t.x);
      double* ty = param(t.y);
      auto tp = std::make_unique<GCS::Point>(tx, ty);
      const Entity* e = sk_.entity(t.entity);
      if (!e) continue;
      if (e->type == Point) {
        if (auto* p = point(t.entity)) {
          sys_->addConstraintP2PCoincident(*tp, *p, GCS::DefaultTemporaryConstraint);
        }
      } else if (e->type == Circle) {
        sys_->addConstraintPointOnCircle(*tp, *circles_[t.entity], GCS::DefaultTemporaryConstraint);
      } else if (e->type == Arc) {
        sys_->addConstraintPointOnCircle(*tp, *arcs_[t.entity], GCS::DefaultTemporaryConstraint);
      } else if (auto* el = ellipseLike(t.entity)) {
        sys_->addConstraintPointOnEllipse(*tp, *el, GCS::DefaultTemporaryConstraint);
      }
      targets_.push_back({tx, ty});
      targetPts_.push_back(std::move(tp));
    }
  }

  sys_->declareUnknowns(unknowns_);
  sys_->initSolution(GCS::DogLeg);
}

bool Solver::addPattern(const Pattern& pat, int tag) {
  auto& S = *sys_;
  auto add = [&](GCS::Constraint* c) {
    c->setTag(tag);
    S.addConstraint(c);
  };
  // Point / radius pairs of one copy (source -> copy), in curve order.
  struct Pairs {
    std::vector<std::pair<GCS::Point*, GCS::Point*>> pts;
    std::vector<std::pair<double*, double*>> radii;
    bool ok = true;
  };
  auto pairsOf = [&](const std::vector<int64_t>& copy) {
    Pairs r;
    for (size_t i = 0; i < pat.src.size(); ++i) {
      const Entity* a = i < copy.size() ? sk_.entity(pat.src[i]) : nullptr;
      const Entity* b = i < copy.size() ? sk_.entity(copy[i]) : nullptr;
      if (!a || !b || a->type != b->type) {
        r.ok = false;
        return r;
      }
      if (a->type == Point) {
        r.pts.push_back({point(a->id), point(b->id)});
        continue;
      }
      int np = a->type == Line ? 2 : a->type == Circle ? 1 : 3;
      for (int k = 0; k < np; ++k) r.pts.push_back({point(a->pts[k]), point(b->pts[k])});
      if (a->type == Circle) r.radii.push_back({circles_[a->id]->rad, circles_[b->id]->rad});
    }
    for (auto& [x, y] : r.pts) r.ok &= x && y;
    return r;
  };
  if (pat.copies.empty() || pat.src.empty()) return false;
  std::vector<Pairs> all;
  std::vector<bool> live;
  for (auto& c : pat.copies) {
    bool pas = !c.empty() && passive_.count(c[0]);
    live.push_back(!pas);
    all.push_back(pas ? Pairs{} : pairsOf(c));
    if (!pas && !all.back().ok) return false;
  }
  GCS::Point* s0 = nullptr;
  {
    const Entity* e0 = sk_.entity(pat.src[0]);
    if (!e0) return false;
    s0 = point(e0->type == Point ? e0->id : pointsOf(*e0)[0]);
    if (!s0) return false;
  }
  auto lin = [&](double* t, std::vector<double*> terms, std::vector<double> w) {
    // drop zero weights
    std::vector<double*> tt;
    std::vector<double> ww;
    for (size_t i = 0; i < w.size(); ++i)
      if (w[i] != 0) tt.push_back(terms[i]), ww.push_back(w[i]);
    add(new LinCons(t, tt, ww));
  };
  for (size_t k = 0; k < all.size(); ++k)
    for (auto& [a, b] : all[k].radii) lin(b, {a}, {pat.mod(k).s});
  // Per-copy function (0.28): local similarity M about the pivot s0 + d, then a global offset.
  const double dvx = pat.pvx, dvy = pat.pvy;
  auto Mof = [&](size_t k, double M[4]) {
    const ModValue& m = pat.mod(k);
    double c = std::cos(m.a) * m.s, s = std::sin(m.a) * m.s;
    M[0] = c, M[1] = -s, M[2] = s, M[3] = c;
  };
  // c_k = (I - M) d + off
  auto cOf = [&](size_t k, double* cx, double* cy) {
    double M[4];
    Mof(k, M);
    const ModValue& m = pat.mod(k);
    *cx = (1 - M[0]) * dvx - M[1] * dvy + m.x;
    *cy = -M[2] * dvx + (1 - M[3]) * dvy + m.y;
  };
  auto linc = [&](double* t, std::vector<double*> terms, std::vector<double> w, double c) {
    std::vector<double*> tt;
    std::vector<double> ww;
    for (size_t i = 0; i < w.size(); ++i)
      if (w[i] != 0) tt.push_back(terms[i]), ww.push_back(w[i]);
    add(new LinCons(t, tt, ww, c));
  };

  if (pat.kind == 0) {  // grid: anchor A_k = image of s0
    int b10 = -1, b01 = -1;
    for (size_t k = 0; k < pat.coef.size(); ++k) {
      if (pat.coef[k][0] == 1 && pat.coef[k][1] == 0) b10 = (int)k;
      if (pat.coef[k][0] == 0 && pat.coef[k][1] == 1) b01 = (int)k;
    }
    for (size_t k = 0; k < all.size(); ++k) {
      if (!live[k]) continue;
      double i = pat.coef[k][0], j = pat.coef[k][1];
      GCS::Point* A = all[k].pts[0].second;  // first point of the copy: anchor + c_k
      if ((int)k != b10 && (int)k != b01) {
        if ((i != 0 && b10 < 0) || (j != 0 && b01 < 0)) return false;
        GCS::Point* A10 = b10 >= 0 ? all[b10].pts[0].second : s0;
        GCS::Point* A01 = b01 >= 0 ? all[b01].pts[0].second : s0;
        double ckx, cky, c10x = 0, c10y = 0, c01x = 0, c01y = 0;
        cOf(k, &ckx, &cky);
        if (b10 >= 0) cOf(b10, &c10x, &c10y);
        if (b01 >= 0) cOf(b01, &c01x, &c01y);
        linc(A->x, {s0->x, A10->x, A01->x}, {1 - i - j, i, j}, ckx - i * c10x - j * c01x);
        linc(A->y, {s0->y, A10->y, A01->y}, {1 - i - j, i, j}, cky - i * c10y - j * c01y);
      }
      double M[4];
      Mof(k, M);
      for (size_t q = 1; q < all[k].pts.size(); ++q) {
        auto [s, p] = all[k].pts[q];
        lin(p->x, {A->x, s->x, s0->x, s->y, s0->y}, {1, M[0], -M[0], M[1], -M[1]});
        lin(p->y, {A->y, s->x, s0->x, s->y, s0->y}, {1, M[2], -M[2], M[3], -M[3]});
      }
    }
    return true;
  }
  if (pat.kind == 1) {  // circular: shared step angle (fixed over 360)
    GCS::Point* c = point(pat.center);
    if (!c) return false;
    double init = pat.step;
    for (size_t k = 0; k < all.size(); ++k)
      if (pat.coef[k][0] == 1) {
        // Current position of the first copy's first point (it may be outside the system).
        const Entity* ce = sk_.entity(pat.copies[k][0]);
        if (!ce) continue;
        double ax, ay;
        sk_.pointXY(ce->type == Point ? ce->id : pointsOf(*ce)[0], &ax, &ay);
        double a = std::atan2(ay - *c->y, ax - *c->x) - std::atan2(*s0->y - *c->y, *s0->x - *c->x) - pat.start;
        while (a - pat.step > M_PI_) a -= kTwoPi;
        while (a - pat.step < -M_PI_) a += kTwoPi;
        if (std::hypot(*s0->x - *c->x, *s0->y - *c->y) > 1e-9) init = a;
      }
    double* th = param(pat.count > 0 ? pat.step : init);
    if (pat.count == 0) unknowns_.push_back(th);
    patTheta_[pat.id] = th;
    for (size_t k = 0; k < all.size(); ++k) {
      if (pat.mod(k).identity() && pat.start == 0) {
        for (auto& [s, p] : all[k].pts) {
          add(new RotCons(0, pat.coef[k][0], p->x, s->x, s->y, c->x, c->y, th));
          add(new RotCons(1, pat.coef[k][0], p->y, s->x, s->y, c->x, c->y, th));
        }
        continue;
      }
      double M[4], d[2] = {dvx, dvy}, off[2] = {pat.mod(k).x, pat.mod(k).y};
      Mof(k, M);
      for (auto& [s, p] : all[k].pts) {
        add(new ModRotCons(0, pat.coef[k][0], pat.start, M, d, off, p->x, s->x, s->y, s0->x, s0->y, c->x, c->y, th));
        add(new ModRotCons(1, pat.coef[k][0], pat.start, M, d, off, p->y, s->x, s->y, s0->x, s0->y, c->x, c->y, th));
      }
    }
    return true;
  }
  if (pat.kind == 2) {  // path: p = Q_k + R(phi_k) (s - Q_0)
    if (pat.anchors.size() != all.size() + 1) return false;
    GCS::Point* q0 = point(pat.anchors[0]);
    if (!q0) return false;
    for (size_t k = 0; k < all.size(); ++k) {
      GCS::Point* q = point(pat.anchors[k + 1]);
      if (!q) return false;
      if (!live[k]) continue;
      double f = pat.coef[k][0], cf = std::cos(f), sf = std::sin(f);
      if (pat.mod(k).identity()) {
        for (auto& [s, p] : all[k].pts) {
          lin(p->x, {q->x, s->x, q0->x, s->y, q0->y}, {1, cf, -cf, -sf, sf});
          lin(p->y, {q->y, s->x, q0->x, s->y, q0->y}, {1, sf, -sf, cf, -cf});
        }
        continue;
      }
      // p = Q_k - R Q0 + (R - N) s0 + N s + (R - N) d + off, N = R M
      double M[4], R[4] = {cf, -sf, sf, cf}, N[4];
      Mof(k, M);
      N[0] = R[0] * M[0] + R[1] * M[2], N[1] = R[0] * M[1] + R[1] * M[3];
      N[2] = R[2] * M[0] + R[3] * M[2], N[3] = R[2] * M[1] + R[3] * M[3];
      const ModValue& mv = pat.mod(k);
      double kx = (R[0] - N[0]) * dvx + (R[1] - N[1]) * dvy + mv.x;
      double ky = (R[2] - N[2]) * dvx + (R[3] - N[3]) * dvy + mv.y;
      for (auto& [s, p] : all[k].pts) {
        linc(p->x, {q->x, q0->x, q0->y, s0->x, s0->y, s->x, s->y},
             {1, -R[0], -R[1], R[0] - N[0], R[1] - N[1], N[0], N[1]}, kx);
        linc(p->y, {q->y, q0->x, q0->y, s0->x, s0->y, s->x, s->y},
             {1, -R[2], -R[3], R[2] - N[2], R[3] - N[3], N[2], N[3]}, ky);
      }
    }
    return true;
  }
  return false;
}

double Solver::constraintError(int64_t cid) {
  for (auto& [tag, id] : tagToCons_)
    if (id == cid) return std::abs(sys_->calculateConstraintErrorByTag(tag));
  return -1;
}

void Solver::setTarget(size_t i, double x, double y) {
  if (i >= targets_.size()) return;
  *targets_[i].first = x;
  *targets_[i].second = y;
}

// The angle form of a direction constraint: to the nearest suitable direction.
bool Solver::addTurning(const Constraint& c, int tag) {
  auto& s = *sys_;
  const auto& r = c.refs;
  auto dirOf = [](const GCS::Point& a, const GCS::Point& b) { return std::atan2(*b.y - *a.y, *b.x - *a.x); };
  // Nearest of `base` + k * pi to the angle a.
  auto nearest = [](double a, double base) { return base + M_PI_ * std::round((a - base) / M_PI_); };
  if (c.type == BS_SKC_HORIZONTAL || c.type == BS_SKC_VERTICAL) {
    GCS::Point *a = nullptr, *b = nullptr;
    if (c.nrefs == 1 && line(r[0])) a = &line(r[0])->p1, b = &line(r[0])->p2;
    else if (c.nrefs == 2) a = point(r[0]), b = point(r[1]);
    if (!a || !b || std::hypot(*a->x - *b->x, *a->y - *b->y) < 1e-9) return false;
    double base = c.type == BS_SKC_HORIZONTAL ? 0 : M_PI_ / 2;
    s.addConstraintP2PAngle(*a, *b, param(nearest(dirOf(*a, *b), base)), tag);
    return true;
  }
  if (c.type == BS_SKC_PARALLEL || c.type == BS_SKC_PERPENDICULAR || c.type == BS_SKC_COLLINEAR) {
    GCS::Line *a = line(r[0]), *b = line(r[1]);
    if (!a || !b) return false;
    double turn = std::remainder(dirOf(b->p1, b->p2) - dirOf(a->p1, a->p2), kTwoPi);
    s.addConstraintL2LAngle(*a, *b, param(nearest(turn, c.type == BS_SKC_PERPENDICULAR ? M_PI_ / 2 : 0)), tag);
    return true;
  }
  return false;
}

bool Solver::addConstraint(const Constraint& c, int tag) {
  auto& s = *sys_;
  const auto& r = c.refs;
  auto P = [&](int k) { return point(r[k]); };
  auto L = [&](int k) { return line(r[k]); };
  auto C = [&](int k) { return circleLike(r[k]); };
  auto isArc = [&](int k) { return arcs_.count(r[k]) > 0; };
  bool ccw = c.data[0] != 0;
  bool internal = c.data[1] != 0;
  // Dimension value as solver parameter (sign folded in for signed dims).
  auto dimParam = [&]() {
    double sign = (c.type == BS_SKC_DISTANCE_X || c.type == BS_SKC_DISTANCE_Y || c.type == BS_SKC_ANGLE) &&
                          c.data[0] < 0
                      ? -1.0
                      : 1.0;
    return param(sign * c.value);
  };

  // m is the middle of a and b. Linear: the PlaneGCS form (on the line and on the bisector)
  // holds for any m when a and b meet.
  auto middle = [&](GCS::Point& a, GCS::Point& b, GCS::Point& m) {
    for (auto [t, u, v] : {std::array{m.x, a.x, b.x}, std::array{m.y, a.y, b.y}}) {
      auto* k = new LinCons(t, {u, v}, {0.5, 0.5});
      k->setTag(tag);
      s.addConstraint(k);
    }
  };

  switch (c.type) {
    case BS_SKC_COINCIDENT:
      if (!P(0) || !P(1)) return false;
      s.addConstraintP2PCoincident(*P(0), *P(1), tag);
      return true;
    case BS_SKC_HORIZONTAL:
    case BS_SKC_VERTICAL: {
      bool h = c.type == BS_SKC_HORIZONTAL;
      if (c.nrefs == 1 && L(0)) {
        h ? s.addConstraintHorizontal(*L(0), tag) : s.addConstraintVertical(*L(0), tag);
        return true;
      }
      if (c.nrefs == 2 && P(0) && P(1)) {
        h ? s.addConstraintHorizontal(*P(0), *P(1), tag) : s.addConstraintVertical(*P(0), *P(1), tag);
        return true;
      }
      return false;
    }
    case BS_SKC_PARALLEL:
      if (!L(0) || !L(1)) return false;
      s.addConstraintParallel(*L(0), *L(1), tag);
      return true;
    case BS_SKC_PERPENDICULAR:
      if (!L(0) || !L(1)) return false;
      s.addConstraintPerpendicular(*L(0), *L(1), tag);
      return true;
    case BS_SKC_TANGENT: {
      // Curves joined at an endpoint (coincident constraint): tangency at that
      // point via the angle between tangents (0 or pi). The plain "distance =
      // radius" form is rank-deficient together with the shared point.
      auto curveOf = [&](int k) -> GCS::Curve* {
        if (L(k)) return L(k);
        if (C(k)) return C(k);
        if (auto* el = ellipseLike(r[k])) return el;
        auto it = splines_.find(r[k]);
        return it == splines_.end() ? nullptr : it->second.get();
      };
      // A spline knows its tangent only at its own end points: use its end as the joint.
      bool spl = splines_.count(r[1]) > 0;
      int64_t jp = spl ? sharedEndpoint(r[1], r[0]) : sharedEndpoint(r[0], r[1]);
      if (!jp && !spl) jp = endOnCurve(r[0], r[1]);
      if (!jp && !spl) jp = endOnCurve(r[1], r[0]);
      if (jp) {
        GCS::Curve* ca = curveOf(0);
        GCS::Curve* cb = curveOf(1);
        GCS::Point* jpt = point(jp);
        if (ca && cb && jpt) {
          double ang = s.calculateAngleViaPoint(*ca, *cb, *jpt);
          double a = std::remainder(ang, 2 * M_PI_);
          double target = std::abs(a) < M_PI_ / 2 ? 0.0 : M_PI_;
          s.addConstraintAngleViaPoint(*ca, *cb, *jpt, param(target), tag);
          return true;
        }
      }
      if (L(0) && C(1)) {
        if (isArc(1)) s.addConstraintTangent(*L(0), *static_cast<GCS::Arc*>(C(1)), ccw, tag);
        else s.addConstraintTangent(*L(0), *C(1), ccw, tag);
        return true;
      }
      if (L(0) && ellipseLike(r[1])) {
        s.addConstraintTangent(*L(0), *ellipseLike(r[1]), tag);
        return true;
      }
      if (C(0) && C(1)) {
        s.addConstraintTangentCircumf(C(0)->center, C(1)->center, C(0)->rad, C(1)->rad, internal, tag);
        return true;
      }
      return false;
    }
    case BS_SKC_EQUAL:
      if (L(0) && L(1)) {
        s.addConstraintEqualLength(*L(0), *L(1), tag);
        return true;
      }
      if (C(0) && C(1)) {
        s.addConstraintEqual(C(0)->rad, C(1)->rad, tag);
        return true;
      }
      return false;
    case BS_SKC_ELLIPSE_AXIS: {
      GCS::Ellipse* el = ellipseLike(r[0]);
      if (!el || !L(1)) return false;
      if (c.data[0] == 0) s.addConstraintInternalAlignmentEllipseMajorDiameter(*el, L(1)->p1, L(1)->p2, tag);
      else s.addConstraintInternalAlignmentEllipseMinorDiameter(*el, L(1)->p1, L(1)->p2, tag);
      return true;
    }
    case BS_SKC_CONCENTRIC:
      if (!C(0) || !C(1)) return false;
      s.addConstraintP2PCoincident(C(0)->center, C(1)->center, tag);
      return true;
    case BS_SKC_MIDPOINT:
      if (!P(0) || !L(1)) return false;
      middle(L(1)->p1, L(1)->p2, *P(0));
      return true;
    case BS_SKC_SYMMETRIC:
      if (!P(0) || !P(1)) return false;
      if (L(2)) {
        s.addConstraintP2PSymmetric(*P(0), *P(1), *L(2), tag);
        return true;
      }
      if (P(2)) {
        middle(*P(0), *P(1), *P(2));
        return true;
      }
      return false;
    case BS_SKC_COLLINEAR:
      if (!L(0) || !L(1)) return false;
      s.addConstraintPointOnLine(L(1)->p1, *L(0), tag);
      s.addConstraintPointOnLine(L(1)->p2, *L(0), tag);
      return true;
    case BS_SKC_POINT_ON_CURVE:
      if (!P(0)) return false;
      if (L(1)) {
        s.addConstraintPointOnLine(*P(0), *L(1), tag);
        return true;
      }
      if (auto* el = ellipseLike(r[1])) {
        s.addConstraintPointOnEllipse(*P(0), *el, tag);
        return true;
      }
      if (auto it = splines_.find(r[1]); it != splines_.end()) {
        double* u = param(c.data[0]);
        unknowns_.push_back(u);
        curveParam_[c.id] = u;
        s.addConstraintPointOnBSpline(*P(0), *it->second, u, tag);
        return true;
      }
      if (C(1)) {
        if (isArc(1)) s.addConstraintPointOnArc(*P(0), *static_cast<GCS::Arc*>(C(1)), tag);
        else s.addConstraintPointOnCircle(*P(0), *C(1), tag);
        return true;
      }
      return false;
    case BS_SKC_FIX: {
      const Entity* e = sk_.entity(r[0]);
      if (!e) return false;
      auto fixPt = [&](int64_t pid) {
        const Entity* pe = sk_.entity(pid);
        GCS::Point* p = point(pid);
        if (!pe || !p) return;
        s.addConstraintCoordinateX(*p, param(pe->x), tag);
        s.addConstraintCoordinateY(*p, param(pe->y), tag);
      };
      if (e->type == Point) {
        fixPt(e->id);
      } else {
        int n = e->type == Line ? 2 : e->type == Circle ? 1 : 3;
        for (int k = 0; k < n; ++k) fixPt(e->pts[k]);
        if (e->type == Circle || e->type == Arc) s.addConstraintEqual(C(0)->rad, param(e->r), tag);
      }
      return true;
    }
    // ---- dimensions
    case BS_SKC_DISTANCE: {
      if (c.nrefs == 1 && L(0)) {
        s.addConstraintP2PDistance(L(0)->p1, L(0)->p2, dimParam(), tag);
        return true;
      }
      if (P(0) && P(1)) {
        s.addConstraintP2PDistance(*P(0), *P(1), dimParam(), tag);
        return true;
      }
      if (P(0) && L(1)) {
        s.addConstraintP2LDistance(*P(0), *L(1), dimParam(), ccw, tag);
        return true;
      }
      if (L(0) && L(1)) {
        s.addConstraintP2LDistance(L(1)->p1, *L(0), dimParam(), ccw, tag);
        return true;
      }
      if (P(0) && C(1)) {
        s.addConstraintP2CDistance(*P(0), *C(1), dimParam(), tag);
        return true;
      }
      if (C(0) && C(1)) {  // two circles, mode chosen when the size was made (Sketch::initOrientation)
        bool firstBig = c.data[1] != 0;
        GCS::Circle *big = firstBig ? C(0) : C(1), *small = firstBig ? C(1) : C(0);
        switch ((int)c.data[0]) {
          case 1: s.addConstraintDifference(small->rad, big->rad, dimParam(), tag); return true;
          case 2: s.addConstraintP2PDistance(C(0)->center, C(1)->center, dimParam(), tag); return true;
          case 3: s.addConstraintC2CDistance(*C(0), *C(1), dimParam(), std::nullopt, tag); return true;
          default: s.addConstraintC2CDistance(*C(0), *C(1), dimParam(), firstBig, tag); return true;
        }
      }
      return false;
    }
    case BS_SKC_DISTANCE_X:
    case BS_SKC_DISTANCE_Y: {
      bool xdim = c.type == BS_SKC_DISTANCE_X;
      GCS::Point *a = nullptr, *b = nullptr;
      if (c.nrefs == 1 && L(0)) {
        a = &L(0)->p1;
        b = &L(0)->p2;
      } else if (P(0) && P(1)) {
        a = P(0);
        b = P(1);
      }
      if (!a || !b) return false;
      s.addConstraintDifference(xdim ? a->x : a->y, xdim ? b->x : b->y, dimParam(), tag);
      return true;
    }
    case BS_SKC_RADIUS:
      if (!C(0)) return false;
      s.addConstraintEqual(C(0)->rad, dimParam(), tag);
      return true;
    case BS_SKC_DIAMETER:
      if (!C(0)) return false;
      s.addConstraintProportional(C(0)->rad, dimParam(), 0.5, tag);  // rad = 0.5 * d
      return true;
    case BS_SKC_ANGLE:
      if (!L(0) || !L(1)) return false;
      s.addConstraintL2LAngle(*L(0), *L(1), dimParam(), tag);
      return true;
    default:
      return false;
  }
}

void Solver::writeBack() {
  for (auto& [id, e] : sk_.ents_) {
    if (e.external || e.picture || passive_.count(id)) continue;
    if (e.type == Point) {
      auto* p = point(id);
      e.x = *p->x;
      e.y = *p->y;
    } else if (e.type == Circle) {
      e.r = *circles_[id]->rad;
    } else if (e.type == Arc) {
      auto& a = arcs_[id];
      e.r = *a->rad;
      double a0 = *a->startAngle, a1 = *a->endAngle;
      if (e.r < 0) e.r = -e.r;
      double span = a1 - a0;
      e.a0 = normAngle(a0);
      e.a1 = e.a0 + std::fmod(std::fmod(span, kTwoPi) + kTwoPi, kTwoPi);
      if (e.a1 <= e.a0) e.a1 += kTwoPi;
    }
  }
  for (auto& [id, e] : sk_.ents_)
    if (e.type == Circle && e.r < 0) e.r = -e.r;
  for (auto& [id, e] : sk_.ents_) {
    if (e.external || (e.type != Ellipse && e.type != EllipseArc)) continue;
    GCS::Ellipse* el = ellipseLike(id);
    if (!el) continue;
    double fx = *el->focus1.x - *el->center.x, fy = *el->focus1.y - *el->center.y, f = std::hypot(fx, fy);
    e.r2 = std::abs(*el->radmin);
    e.r = std::sqrt(f * f + e.r2 * e.r2);
    if (f > 1e-12) e.rot = normAngle(std::atan2(fy, fx));
    if (e.type == EllipseArc) {
      auto* a = earcs_[id].get();
      double a0 = *a->startAngle, a1 = *a->endAngle, span = a1 - a0;
      e.a0 = normAngle(a0);
      e.a1 = e.a0 + std::fmod(std::fmod(span, kTwoPi) + kTwoPi, kTwoPi);
      if (e.a1 <= e.a0) e.a1 += kTwoPi;
    }
  }
  for (auto& [cid, u] : curveParam_) {
    auto it = sk_.cons_.find(cid);
    if (it != sk_.cons_.end()) it->second.data[0] = *u;
  }
  placePassive();
}

void Solver::choosePassive(const std::vector<Target>* targets) {
  if (!sk_.pics_.empty()) {
    // Contours of pictures never move: only what something refers to has to be there at all.
    std::set<int64_t> used;
    auto use = [&](int64_t id) {
      const Entity* e = sk_.entity(id);
      if (!e || !e->picture) return;
      used.insert(id);
      for (int64_t p : pointsOf(*e)) used.insert(p);
    };
    for (auto& [cid, c] : sk_.cons_)
      for (int k = 0; k < c.nrefs; ++k) use(c.refs[k]);
    for (auto& [pid, p] : sk_.pats_) {
      use(p.center);
      for (auto* v : {&p.src, &p.anchors})
        for (int64_t id : *v) use(id);
      for (auto& c : p.copies)
        for (int64_t id : c) use(id);
    }
    if (targets)
      for (auto& t : *targets) use(t.entity);
    for (auto& [id, e] : sk_.ents_)
      if (e.picture && !used.count(id)) passive_.insert(id);
  }
  if (sk_.pats_.empty()) return;
  // Everything something else refers to stays in the system.
  std::set<int64_t> pinned;
  for (auto& [cid, c] : sk_.cons_) {
    if (c.isDimension() && !c.driving) {
      for (int k = 0; k < c.nrefs; ++k) pinned.insert(c.refs[k]);  // measured: needs live geometry? no, but cheap
      continue;
    }
    if (c.pattern && sk_.pats_.count(c.pattern)) continue;
    for (int k = 0; k < c.nrefs; ++k) pinned.insert(c.refs[k]);
  }
  if (targets)
    for (auto& t : *targets) pinned.insert(t.entity);
  std::map<int64_t, int> inPatterns;  // entity -> number of patterns using it
  for (auto& [pid, p] : sk_.pats_) {
    pinned.insert(p.center);
    for (int64_t a : p.anchors) pinned.insert(a);
    for (int64_t s : p.src) pinned.insert(s);
    for (auto& c : p.copies)
      for (int64_t id : c) ++inPatterns[id];
  }
  for (auto& [pid, p] : sk_.pats_) {
    int b10 = -1, b01 = -1;
    if (p.kind == 0)
      for (size_t k = 0; k < p.coef.size(); ++k) {
        if (p.coef[k][0] == 1 && p.coef[k][1] == 0) b10 = (int)k;
        if (p.coef[k][0] == 0 && p.coef[k][1] == 1) b01 = (int)k;
      }
    if (p.kind == 2 && p.anchors.size() != p.copies.size() + 1) continue;
    for (size_t k = 0; k < p.copies.size(); ++k) {
      if ((int)k == b10 || (int)k == b01 || p.copies[k].size() != p.src.size()) continue;
      std::vector<int64_t> ids;
      bool ok = true;
      for (size_t i = 0; i < p.copies[k].size() && ok; ++i) {
        const Entity* e = sk_.entity(p.copies[k][i]);
        const Entity* s = sk_.entity(p.src[i]);
        if (!e || !s || e->type != s->type || inPatterns[e->id] != 1 || e->external) ok = false;
        if (!ok) break;
        ids.push_back(e->id);
        for (int64_t q : pointsOf(*e)) ids.push_back(q);
      }
      for (int64_t id : ids) ok = ok && !pinned.count(id);
      if (!ok) continue;
      passive_.insert(ids.begin(), ids.end());
      passiveCopies_.push_back({pid, k});
    }
  }
}

void Solver::placePassive() {
  for (auto& [pid, k] : passiveCopies_) {
    auto pit = sk_.pats_.find(pid);
    if (pit == sk_.pats_.end()) continue;
    const Pattern& p = pit->second;
    auto xy = [&](int64_t id, double* x, double* y) { sk_.pointXY(id, x, y); };
    auto firstPt = [&](int64_t curve) {
      const Entity& e = sk_.ents_[curve];
      return e.type == Point ? e.id : pointsOf(e)[0];
    };
    double s0x, s0y;
    xy(firstPt(p.src[0]), &s0x, &s0y);
    // Map of a source point to its copy and the rotation of the copy.
    std::function<void(double, double, double*, double*)> T;
    double rot = 0;
    if (p.kind == 0) {
      double tx = 0, ty = 0;
      for (size_t b = 0; b < p.coef.size(); ++b) {
        double w = (p.coef[b][0] == 1 && p.coef[b][1] == 0) ? p.coef[k][0]
                   : (p.coef[b][0] == 0 && p.coef[b][1] == 1) ? p.coef[k][1] : 0;
        if (w == 0) continue;
        double ax, ay;
        xy(firstPt(p.copies[b][0]), &ax, &ay);
        const ModValue& mb = p.mod(b);  // the basis copy's own function shifts its first point
        double c = std::cos(mb.a) * mb.s, sn = std::sin(mb.a) * mb.s;
        ax -= (1 - c) * p.pvx + sn * p.pvy + mb.x;
        ay -= -sn * p.pvx + (1 - c) * p.pvy + mb.y;
        tx += w * (ax - s0x), ty += w * (ay - s0y);
      }
      T = [=](double x, double y, double* rx, double* ry) { *rx = x + tx, *ry = y + ty; };
    } else if (p.kind == 1) {
      double cx, cy;
      xy(p.center, &cx, &cy);
      auto th = patTheta_.find(pid);
      double step = th != patTheta_.end() ? *th->second : p.step;
      rot = step * p.coef[k][0] + p.start;
      double c = std::cos(rot), s = std::sin(rot);
      T = [=](double x, double y, double* rx, double* ry) {
        *rx = cx + (x - cx) * c - (y - cy) * s;
        *ry = cy + (x - cx) * s + (y - cy) * c;
      };
    } else {
      double qx, qy, q0x, q0y;
      xy(p.anchors[k + 1], &qx, &qy);
      xy(p.anchors[0], &q0x, &q0y);
      rot = p.coef[k][0];
      double c = std::cos(rot), s = std::sin(rot);
      T = [=](double x, double y, double* rx, double* ry) {
        *rx = qx + (x - q0x) * c - (y - q0y) * s;
        *ry = qy + (x - q0x) * s + (y - q0y) * c;
      };
    }
    // Per-copy function: local similarity about the pivot, then a global offset.
    const ModValue& mv = p.mod(k);
    if (!mv.identity()) {
      double ca = std::cos(mv.a) * mv.s, sa = std::sin(mv.a) * mv.s;
      double px0 = s0x + p.pvx, py0 = s0y + p.pvy, ox = mv.x, oy = mv.y;
      auto base = T;
      T = [=](double x, double y, double* rx, double* ry) {
        double vx = x - px0, vy = y - py0;
        base(px0 + ca * vx - sa * vy, py0 + sa * vx + ca * vy, rx, ry);
        *rx += ox, *ry += oy;
      };
      rot += mv.a;
    }
    for (size_t i = 0; i < p.src.size() && i < p.copies[k].size(); ++i) {
      const Entity& s = sk_.ents_[p.src[i]];
      Entity& e = sk_.ents_[p.copies[k][i]];
      if (s.type == Point) {
        T(s.x, s.y, &e.x, &e.y);
        continue;
      }
      auto sp = pointsOf(s), cp = pointsOf(e);
      for (size_t q = 0; q < sp.size() && q < cp.size(); ++q) {
        Entity& d = sk_.ents_[cp[q]];
        const Entity& o = sk_.ents_[sp[q]];
        T(o.x, o.y, &d.x, &d.y);
      }
      e.r = s.r * mv.s;
      if (s.type == Arc) {
        e.a0 = normAngle(s.a0 + rot);
        e.a1 = e.a0 + (s.a1 - s.a0);
      }
    }
  }
}

void Solver::diagnose(SolveInfo* info) {
  int dofs = sys_->diagnose(GCS::DogLeg);
  info->dof = dofs < 0 ? 0 : dofs;
  GCS::VEC_I conf, red;
  sys_->getConflicting(conf);
  sys_->getRedundant(red);
  for (int t : conf)
    if (tagToCons_.count(t)) info->conflicting.insert(tagToCons_[t]);
  for (int t : red)
    if (tagToCons_.count(t)) info->redundant.insert(tagToCons_[t]);
  GCS::VEC_pD dep;
  sys_->getDependentParams(dep);
  std::set<double*> free(dep.begin(), dep.end());
  auto pointFull = [&](int64_t pid) {
    auto* p = point(pid);
    return p && !free.count(p->x) && !free.count(p->y);
  };
  for (auto& [id, e] : sk_.ents_) {
    if (e.picture) {
      info->fullyConstrained.insert(id);
      continue;
    }
    if (passive_.count(id)) continue;  // decided below from the source
    bool full = true;
    switch (e.type) {
      case Point: full = pointFull(id); break;
      case Line: full = pointFull(e.pts[0]) && pointFull(e.pts[1]); break;
      case Circle: full = pointFull(e.pts[0]) && !free.count(circles_[id]->rad); break;
      case Ellipse:
      case EllipseArc: {
        GCS::Ellipse* el = ellipseLike(id);
        full = el && pointFull(e.pts[0]) && !free.count(el->focus1.x) && !free.count(el->focus1.y) &&
               !free.count(el->radmin);
        if (e.type == EllipseArc) full = full && pointFull(e.pts[1]) && pointFull(e.pts[2]);
        break;
      }
      case Spline:
        for (int64_t p : e.poles) full = full && pointFull(p);
        break;
      case Arc: {
        auto& a = arcs_[id];
        full = pointFull(e.pts[0]) && pointFull(e.pts[1]) && pointFull(e.pts[2]) && !free.count(a->rad) &&
               !free.count(a->startAngle) && !free.count(a->endAngle);
        break;
      }
    }
    if (e.external) full = true;
    if (full) info->fullyConstrained.insert(id);
  }
  for (auto& [pid, k] : passiveCopies_) {
    const Pattern& p = sk_.pats_[pid];
    bool stepFixed = p.kind != 1 || p.count > 0 || !free.count(patTheta_[pid]);
    for (size_t i = 0; i < p.src.size() && i < p.copies[k].size(); ++i) {
      if (!stepFixed || !info->fullyConstrained.count(p.src[i])) continue;
      const Entity& e = sk_.ents_[p.copies[k][i]];
      info->fullyConstrained.insert(e.id);
      for (int64_t q : pointsOf(e)) info->fullyConstrained.insert(q);
    }
  }
}

bool Solver::solve(bool diag, SolveInfo* info) {
  auto t0 = std::chrono::steady_clock::now();
  SolveInfo local;
  if (diag) diagnose(&local);
  GCS::SolveStatus st = sys_->solve(GCS::DogLeg);
  if (st != GCS::SolveStatus::Success) {
    sys_->undoSolution();
    sys_->initSolution(GCS::LevenbergMarquardt);
    st = sys_->solve(GCS::LevenbergMarquardt);
  }
  if (st != GCS::SolveStatus::Success) {
    sys_->undoSolution();
    sys_->initSolution(GCS::BFGS);
    st = sys_->solve(GCS::BFGS);
  }
  bool ok = st == GCS::SolveStatus::Success;
  if (ok) {
    sys_->applySolution();
    writeBack();
  } else {
    sys_->undoSolution();
  }
  // Restore DogLeg as the default for the next (drag) iteration.
  sys_->initSolution(GCS::DogLeg);
  auto t1 = std::chrono::steady_clock::now();
  if (info) {
    if (diag) {
      info->dof = local.dof;
      info->conflicting = std::move(local.conflicting);
      info->redundant = std::move(local.redundant);
      info->fullyConstrained = std::move(local.fullyConstrained);
    }
    info->ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
    if (!ok) info->status = BS_SOLVE_FAILED;
    else if (!info->conflicting.empty()) info->status = BS_SOLVE_CONFLICT;
    else info->status = info->dof > 0 ? BS_SOLVE_UNDER : BS_SOLVE_OK;
  }
  return ok;
}

}  // namespace bs::sk
