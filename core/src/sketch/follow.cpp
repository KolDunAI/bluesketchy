// Path-following solver. PlaneGCS jumps straight to a solution: on under-defined sketches it
// may collapse a line to a point, flip a contour or give up when the geometry has to turn far.
// Here every constraint error is faded out step by step (F(x) = (1 - t) F(x0), t: 0 -> 1) and
// each step moves the points as little as possible while the lines keep their lengths, so the
// drawing slides to the nearest shape that satisfies everything.
#include <Eigen/SparseCholesky>
#include <Eigen/SparseCore>
#include <algorithm>
#include <cmath>
#include <unordered_map>

#include "planegcs/GCS.h"
#include "sketch/solver.h"

namespace bs::sk {

namespace {
constexpr double kPointW = 1, kRadiusW = 2, kOtherW = 1e-2;  // resistance to change
constexpr double kLengthW = 200;                             // resistance of line lengths
constexpr double kHeld = 1e6;                                // geometry that should stay put
constexpr double kDamp = 1e-8;
constexpr double kDone = 1e-9;       // mm, normalized constraint error
constexpr double kFloor = 1e-7;      // the same for repeated constraints that disagree by rounding
constexpr double kMaxTurn = 0.8;     // rad per step: a line turning faster means a jump
constexpr size_t kMaxUnknowns = 6000;

struct Row {
  GCS::Constraint* c;
  std::vector<std::pair<double*, int>> vars;
};
struct SoftLine {
  double *p[4];  // x1 y1 x2 y2
  int i[4];
  double len0;
  double len() const { return std::hypot(*p[2] - *p[0], *p[3] - *p[1]); }
};
}  // namespace

double Solver::maxError() const {
  std::set<double*> unk(unknowns_.begin(), unknowns_.end());
  double worst = 0;
  for (GCS::Constraint* c : sys_->constraints()) {
    if (c->getTag() < 0) continue;
    double g2 = 0;
    std::set<double*> seen;
    for (double* p : c->params())
      if (unk.count(p) && seen.insert(p).second) {
        double g = c->grad(p);
        g2 += g * g;
      }
    double e = std::abs(c->error());
    if (!std::isfinite(e)) return 1e300;
    worst = std::max(worst, g2 > 1e-24 ? e / std::max(std::sqrt(g2), 1e-6) : e);
  }
  return worst;
}

bool Solver::follow() {
  const int n = (int)unknowns_.size();
  if (n == 0 || unknowns_.size() > kMaxUnknowns) return false;
  std::unordered_map<double*, int> index;
  for (int i = 0; i < n; ++i) index[unknowns_[i]] = i;
  std::vector<Row> rows;
  for (GCS::Constraint* c : sys_->constraints()) {
    if (c->getTag() < 0) continue;
    Row r{c, {}};
    for (double* p : c->params()) {
      auto it = index.find(p);
      if (it == index.end()) continue;
      bool dup = false;
      for (auto& v : r.vars) dup |= v.first == p;
      if (!dup) r.vars.push_back({p, it->second});
    }
    rows.push_back(std::move(r));
  }
  const int m = (int)rows.size();

  // Resistance of each unknown, line lengths and radii to watch.
  Eigen::VectorXd w = Eigen::VectorXd::Constant(n, kOtherW);
  double minx = 1e300, miny = 1e300, maxx = -1e300, maxy = -1e300;
  auto idx = [&](double* p) {
    auto it = index.find(p);
    return it == index.end() ? -1 : it->second;
  };
  auto hold = [&](int64_t id) { return sk_.movable_.empty() || sk_.movable_.count(id) ? 1.0 : kHeld; };
  for (auto& [id, p] : pts_) {
    if (int i = idx(p->x); i >= 0) w[i] = kPointW * hold(id);
    if (int i = idx(p->y); i >= 0) w[i] = kPointW * hold(id);
    minx = std::min(minx, *p->x), maxx = std::max(maxx, *p->x);
    miny = std::min(miny, *p->y), maxy = std::max(maxy, *p->y);
  }
  std::vector<double*> radii;
  auto addRadius = [&](int64_t id, double* r) {
    if (int i = idx(r); i >= 0) w[i] = kRadiusW * hold(id), radii.push_back(r);
  };
  for (auto& [id, c] : circles_) addRadius(id, c->rad);
  for (auto& [id, a] : arcs_) addRadius(id, a->rad);
  for (auto& [id, e] : ellipses_) addRadius(id, e->radmin);
  for (auto& [id, e] : earcs_) addRadius(id, e->radmin);
  for (double* r : radii) minx = std::min(minx, -*r), maxx = std::max(maxx, *r);
  const double size = std::clamp(std::hypot(maxx - minx, maxy - miny), 1e-3, 1e7);
  std::vector<SoftLine> lines;
  for (auto& [id, l] : lines_) {
    if (id < 0) continue;
    SoftLine s{{l->p1.x, l->p1.y, l->p2.x, l->p2.y}, {}, 0};
    bool live = false;
    for (int k = 0; k < 4; ++k) live |= (s.i[k] = idx(s.p[k])) >= 0;
    s.len0 = s.len();
    if (live && s.len0 > 1e-9 * size) lines.push_back(s);
  }

  auto get = [&]() {
    Eigen::VectorXd x(n);
    for (int i = 0; i < n; ++i) x[i] = *unknowns_[i];
    return x;
  };
  auto put = [&](const Eigen::VectorXd& x) {
    for (int i = 0; i < n; ++i) *unknowns_[i] = x[i];
  };

  Eigen::VectorXd f0(m), norm(m);
  for (int r = 0; r < m; ++r) {
    f0[r] = rows[r].c->error();
    if (!std::isfinite(f0[r])) return false;
  }

  Eigen::SimplicialLDLT<Eigen::SparseMatrix<double>, Eigen::Lower> ldlt;
  bool analyzed = false;
  Eigen::SparseMatrix<double> K(n + m, n + m);
  std::vector<Eigen::Triplet<double>> tr;
  int work = 0;
  // Newton to F(x) = keep * f0 from the current values, staying close to xref.
  auto settle = [&](double keep, const Eigen::VectorXd& xref, double trust) {
    Eigen::VectorXd x = get(), rhs(n + m), pull = Eigen::VectorXd::Zero(m);
    double last = 1e300, moved = 0;
    for (int it = 0; it < 14; ++it) {
      ++work;
      tr.clear();
      rhs.head(n) = -w.cwiseProduct(x - xref);
      for (int i = 0; i < n; ++i) tr.emplace_back(i, i, w[i]);
      for (auto& s : lines) {
        double len = s.len();
        if (len < 1e-12) return false;
        double ux = (*s.p[2] - *s.p[0]) / len, uy = (*s.p[3] - *s.p[1]) / len;
        double g[4] = {-ux, -uy, ux, uy};
        for (int a = 0; a < 4; ++a) {
          if (s.i[a] < 0) continue;
          rhs[s.i[a]] -= kLengthW * (len - s.len0) * g[a];
          for (int b = 0; b < 4; ++b)
            if (s.i[b] >= 0 && s.i[a] >= s.i[b]) tr.emplace_back(s.i[a], s.i[b], kLengthW * g[a] * g[b]);
        }
      }
      double err = 0;
      for (int r = 0; r < m; ++r) {
        double e = rows[r].c->error() - keep * f0[r], g2 = 0;
        size_t first = tr.size();
        for (auto& [p, i] : rows[r].vars) {
          double g = rows[r].c->grad(p);
          g2 += g * g;
          tr.emplace_back(n + r, i, g);
        }
        double nn = g2 > 1e-24 ? std::max(std::sqrt(g2), 1e-6) : 1;
        for (size_t k = first; k < tr.size(); ++k) tr[k] = {tr[k].row(), tr[k].col(), tr[k].value() / nn};
        tr.emplace_back(n + r, n + r, -kDamp);
        rhs[n + r] = -e / nn - kDamp * pull[r];  // the damping must not hold errors back
        if (!std::isfinite(e)) return false;
        err = std::max(err, std::abs(e) / nn);
      }
      if (err < kDone * std::max(1.0, size * 1e-3) && it > 0 && (moved < 1e-4 * size || it > 5)) return true;
      // Projections and repeated constraints agree only up to rounding: nothing left to gain.
      if (it > 2 && err < kFloor && moved < 1e-9 * size) return true;
      if (it > 6 && err > last * 0.7) return false;
      last = err;
      K.setFromTriplets(tr.begin(), tr.end());
      if (!analyzed) ldlt.analyzePattern(K), analyzed = true;
      ldlt.factorize(K);
      if (ldlt.info() != Eigen::Success) return false;
      Eigen::VectorXd d = ldlt.solve(rhs);
      if (!d.allFinite()) return false;
      double big = 0;
      for (int i = 0; i < n; ++i)
        if (w[i] >= kPointW) big = std::max(big, std::abs(d[i]));
      moved = big;
      if (big > trust) return false;
      pull = d.tail(m);
      x += d.head(n);
      put(x);
    }
    return false;
  };

  double t = 0, dt = maxError() < 0.02 * size ? 1.0 : 0.25;
  std::vector<std::array<double, 2>> dir(lines.size());
  while (t < 1) {
    if (work > 600) return false;
    Eigen::VectorXd x0 = get();
    for (size_t k = 0; k < lines.size(); ++k)
      dir[k] = {*lines[k].p[2] - *lines[k].p[0], *lines[k].p[3] - *lines[k].p[1]};
    double t1 = std::min(1.0, t + dt);
    bool ok = settle(1 - t1, x0, size * 1.5);
    for (size_t k = 0; ok && k < lines.size(); ++k) {
      double dx = *lines[k].p[2] - *lines[k].p[0], dy = *lines[k].p[3] - *lines[k].p[1];
      double len = std::hypot(dx, dy);
      if (len < lines[k].len0 * 1e-4 || len < 1e-7 * size) ok = false;  // collapses
      else if (std::abs(std::atan2(dir[k][0] * dy - dir[k][1] * dx, dir[k][0] * dx + dir[k][1] * dy)) > kMaxTurn)
        ok = false;
    }
    for (double* r : radii) ok = ok && *r > 1e-6 * size;
    if (ok) {
      t = t1;
      dt = std::min(1.0, dt * 2);
      continue;
    }
    put(x0);
    dt = (t1 - t) / 4;
    if (dt < 1e-3) return false;
  }
  return true;
}

}  // namespace bs::sk
