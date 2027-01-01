// Overhangs left by a cut, found the way a slicer sees them: the body is cut
// into layers along the print direction, and what a layer adds has to be held.
// No OCCT here; triangles in, places that need a support and the plates of the
// break-away supports out.
//
// What needs a support (docs/ffi-api.md, "Вырез тенью"):
//  - a layer that starts in the air, touching nothing of the layer;
//  - a surface held on one side only that leans more than `angle`;
//  - a surface held on two sides, only where it is longer than `span`.
#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <map>
#include <vector>

namespace bs::overhang {

using V3 = std::array<double, 3>;
inline double dot(const V3& a, const V3& b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }

// Print frame: c = up, a and b horizontal.
struct Axes {
  V3 a, b, c;
  explicit Axes(const double up[3]) {
    double l = std::sqrt(up[0] * up[0] + up[1] * up[1] + up[2] * up[2]);
    c = {up[0] / l, up[1] / l, up[2] / l};
    V3 h = std::abs(c[0]) < 0.9 ? V3{1, 0, 0} : V3{0, 1, 0};
    double d = dot(h, c);
    a = {h[0] - d * c[0], h[1] - d * c[1], h[2] - d * c[2]};
    l = std::sqrt(dot(a, a));
    for (double& v : a) v /= l;
    b = {c[1] * a[2] - c[2] * a[1], c[2] * a[0] - c[0] * a[2], c[0] * a[1] - c[1] * a[0]};
  }
  V3 to(const V3& p) const { return {dot(p, a), dot(p, b), dot(p, c)}; }
  V3 from(const V3& p) const {
    V3 r;
    for (int k = 0; k < 3; ++k) r[k] = p[0] * a[k] + p[1] * b[k] + p[2] * c[k];
    return r;
  }
};

struct Tri {
  V3 p[3];  // outward, counter-clockwise
};

struct Options {
  double angle = 1.0471975511965976;  // steepest lean from the vertical that prints held on one side
  double span = 10;                   // mm that may hang between two held ends
  double ledge = 0.8;                 // mm that may stick out of one wall: two print lines
  double cell = 0.25;
};

struct Point {
  double a, b;      // print frame
  double top;       // the hanging surface
  double cutFloor;  // where the emptied space under it ends
  double reach;     // how far along the plane its support holds
};
// Hanging places next to each other.
struct Spot {
  std::vector<Point> pts;
  double area = 0;  // mm2 seen from below
};

// Material along vertical lines through a set of triangles.
class Probe {
 public:
  struct Seg {
    double lo, hi;
    double down;  // |cos| between the lower surface's normal and the vertical: 1 = a flat ceiling
  };
  Probe(const std::vector<Tri>& tris, const Axes& ax) {
    t_.reserve(tris.size());
    for (auto& t : tris) {
      T q;
      for (int k = 0; k < 3; ++k) {
        q.p[k] = ax.to(t.p[k]);
        // Off the round numbers models are made of: no line runs along an edge.
        q.p[k][0] += kOffA, q.p[k][1] += kOffB;
        for (int c = 0; c < 3; ++c) lo[c] = std::min(lo[c], q.p[k][c]), hi[c] = std::max(hi[c], q.p[k][c]);
      }
      const V3 &p = q.p[0], &r = q.p[1], &s = q.p[2];
      const V3 u{r[0] - p[0], r[1] - p[1], r[2] - p[2]}, v{s[0] - p[0], s[1] - p[1], s[2] - p[2]};
      const V3 n{u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]};
      const double l = std::sqrt(dot(n, n));
      q.area = n[2];
      if (l < 1e-15 || std::abs(n[2]) < 1e-12) continue;
      q.down = std::abs(n[2]) / l;
      t_.push_back(q);
    }
    if (t_.empty()) return;
    const double w = hi[0] - lo[0], h = hi[1] - lo[1];
    step_ = std::max({0.25, std::max(w, h) / 1000, std::sqrt(w * h / (2.0 * t_.size() + 1))});
    nx_ = (int)(w / step_) + 1, ny_ = (int)(h / step_) + 1;
    grid_.resize(size_t(nx_) * ny_);
    for (size_t i = 0; i < t_.size(); ++i) {
      int b[4];
      for (int c = 0; c < 2; ++c) {
        auto& p = t_[i].p;
        b[c] = (int)((std::min({p[0][c], p[1][c], p[2][c]}) - lo[c]) / step_);
        b[c + 2] = (int)((std::max({p[0][c], p[1][c], p[2][c]}) - lo[c]) / step_);
      }
      for (int y = b[1]; y <= std::min(b[3], ny_ - 1); ++y)
        for (int x = b[0]; x <= std::min(b[2], nx_ - 1); ++x) grid_[size_t(y) * nx_ + x].push_back((int)i);
    }
  }
  void at(double a, double b, std::vector<Seg>* out) const {
    out->clear();
    a += kOffA, b += kOffB;
    if (t_.empty() || a < lo[0] || b < lo[1] || a > hi[0] || b > hi[1]) return;
    struct Hit {
      double w;
      int s;
      double down;
    };
    thread_local std::vector<Hit> hits;
    hits.clear();
    const int x = std::min(nx_ - 1, (int)((a - lo[0]) / step_)), y = std::min(ny_ - 1, (int)((b - lo[1]) / step_));
    for (int i : grid_[size_t(y) * nx_ + x]) {
      const T& t = t_[i];
      const V3* p = t.p;
      const double u = ((a - p[0][0]) * (p[2][1] - p[0][1]) - (p[2][0] - p[0][0]) * (b - p[0][1])) / t.area;
      const double v = ((p[1][0] - p[0][0]) * (b - p[0][1]) - (a - p[0][0]) * (p[1][1] - p[0][1])) / t.area;
      if (u < 0 || v < 0 || u + v > 1) continue;
      hits.push_back({p[0][2] + u * (p[1][2] - p[0][2]) + v * (p[2][2] - p[0][2]), t.area > 0 ? -1 : 1, t.down});
    }
    std::sort(hits.begin(), hits.end(), [](const Hit& p, const Hit& q) { return p.w < q.w; });
    int in = 0;
    double from = 0, down = 0;
    for (auto& h : hits) {
      const int was = in;
      in += h.s;
      if (was <= 0 && in > 0) from = h.w, down = h.down;
      if (was > 0 && in <= 0 && h.w > from + 1e-6) out->push_back({from, h.w, down});
    }
  }
  V3 lo{1e300, 1e300, 1e300}, hi{-1e300, -1e300, -1e300};

 private:
  static constexpr double kOffA = 0.00031, kOffB = 0.00047;
  struct T {
    V3 p[3];
    double area, down;
  };
  std::vector<T> t_;
  std::vector<std::vector<int>> grid_;
  double step_ = 1;
  int nx_ = 0, ny_ = 0;
};

// Overhangs of `mat` that hang over `gone` (what the cut took away).
inline std::vector<Spot> find(const Probe& mat, const Probe& gone, const Options& opt) {
  std::vector<Spot> out;
  if (mat.hi[0] < mat.lo[0] || gone.hi[0] < gone.lo[0]) return out;
  const double cell = std::max(opt.cell, std::max(mat.hi[0] - mat.lo[0], mat.hi[1] - mat.lo[1]) / 1200);
  const int na = (int)std::ceil((mat.hi[0] - mat.lo[0]) / cell) + 4, nb = (int)std::ceil((mat.hi[1] - mat.lo[1]) / cell) + 4;
  const double a0 = mat.lo[0] - 2 * cell, b0 = mat.lo[1] - 2 * cell;
  const double h = 0.2, z0 = mat.lo[2];
  const int layers = (int)std::ceil((mat.hi[2] - z0) / h);
  const double steep = std::sin(std::clamp(opt.angle, 0.05, 1.5));
  const size_t n = size_t(na) * nb;
  auto A = [&](size_t c) { return a0 + (double(c % na) + 0.5) * cell; };
  auto B = [&](size_t c) { return b0 + (double(c / na) + 0.5) * cell; };

  // Everything a layer adds to the one below starts at the bottom of a segment.
  struct Seg {
    float lo, hi, reach;  // reach: how far from a wall the overhang over it goes
    bool flat;            // leans too much
    bool cut;             // the cut made this surface
    float floor;
  };
  std::vector<Seg> segs;
  std::vector<uint32_t> first(n + 1, 0);
  std::vector<std::vector<std::pair<uint32_t, uint32_t>>> fresh(layers);  // layer -> cell, segment
  auto layerOf = [&](double z) { return (int)std::ceil((z - z0) / h - 0.5); };  // first layer with its middle over z
  {
    std::vector<Probe::Seg> m, g;
    for (size_t c = 0; c < n; ++c) {
      first[c] = (uint32_t)segs.size();
      mat.at(A(c), B(c), &m);
      if (m.empty()) continue;
      bool asked = false;
      for (size_t i = 0; i < m.size(); ++i) {
        const int k = layerOf(m[i].lo);
        if (k < 0 || k >= layers || z0 + (k + 0.5) * h > m[i].hi) continue;
        // A slit thinner than a layer is not there for the printer.
        if (!segs.empty() && segs.size() > first[c] && layerOf(segs.back().hi) >= k) {
          segs.back().hi = (float)m[i].hi;
          continue;
        }
        Seg s{(float)m[i].lo, (float)m[i].hi, 0, m[i].down > steep, false, 0};
        if (k > 0) {
          if (!asked) gone.at(A(c), B(c), &g), asked = true;
          for (auto& q : g)
            if (q.lo < m[i].lo - 0.05 && q.hi > m[i].lo - 0.05) s.cut = true, s.floor = (float)q.lo;
          fresh[k].push_back({(uint32_t)c, (uint32_t)segs.size()});
        }
        segs.push_back(s);
      }
    }
    first[n] = (uint32_t)segs.size();
  }
  auto segAt = [&](size_t c, double w) -> int {
    for (uint32_t i = first[c]; i < first[c + 1]; ++i)
      if (w >= segs[i].lo && w <= segs[i].hi) return (int)i;
    return -1;
  };

  static constexpr double kPi = 3.14159265358979323846;
  struct Flag {
    uint32_t c;
    int seg;
    double reach;
  };
  std::vector<Flag> flags;
  std::vector<uint8_t> state(n, 0);  // in this layer: 1 new and waiting, 2 new and seen, 3 new, too flat
  for (int k = 1; k < layers; ++k) {
    auto& add = fresh[k];
    if (add.empty()) continue;
    const double w = z0 + (k + 0.5) * h;
    for (auto& [c, s] : add) state[c] = 1;
    std::vector<std::pair<uint32_t, uint32_t>> flat;
    for (auto& [c0, s0] : add) {
      if (state[c0] != 1) continue;
      std::vector<uint32_t> comp{c0};
      state[c0] = 2;
      bool held = false;
      for (size_t q = 0; q < comp.size(); ++q)
        for (int dj = -1; dj <= 1; ++dj)
          for (int di = -1; di <= 1; ++di) {
            const uint32_t c = uint32_t(comp[q] + (ptrdiff_t)dj * na + di);
            if (state[c] == 1) state[c] = 2, comp.push_back(c);
            else if (!held && state[c] == 0 && segAt(c, w) >= 0) held = true;
          }
      for (uint32_t c : comp) {
        const int s = segAt(c, w);
        if (s < 0) continue;
        if (!held) {
          if (segs[s].cut) flags.push_back({c, s, 1.5});
        } else if (segs[s].flat) {
          state[c] = 3, flat.push_back({c, (uint32_t)s}), segs[s].reach = 1e9f;
        }
      }
    }
    if (!flat.empty()) {
      // How far these places stick out of what is held: over the layers below too.
      std::vector<std::pair<uint32_t, uint32_t>> wave = flat;
      for (int turn = 0; !wave.empty() && turn < 4000; ++turn) {
        std::vector<std::pair<uint32_t, uint32_t>> next;
        for (auto& [c, s] : wave) {
          float best = segs[s].reach;
          for (int dj = -1; dj <= 1; ++dj)
            for (int di = -1; di <= 1; ++di) {
              if (!di && !dj) continue;
              const int e = segAt(c + (ptrdiff_t)dj * na + di, w);
              if (e >= 0) best = std::min(best, segs[e].reach + float(cell * std::hypot(di, dj)));
            }
          if (best < segs[s].reach - 1e-4f) {
            segs[s].reach = best;
            for (int dj = -1; dj <= 1; ++dj)
              for (int di = -1; di <= 1; ++di) {
                const uint32_t c2 = uint32_t(c + (ptrdiff_t)dj * na + di);
                if (state[c2] == 3) next.push_back({c2, (uint32_t)segAt(c2, w)});
              }
          }
        }
        std::sort(next.begin(), next.end());
        next.erase(std::unique(next.begin(), next.end()), next.end());
        wave.swap(next);
      }
      for (auto& [c, s] : flat) {
        if (!segs[s].cut || segs[s].reach <= opt.ledge) continue;
        // Held on both sides: a straight line of plastic runs through the layer
        // from one held place to another.
        const double a = double(c % na) + 0.5, b = double(c / na) + 0.5, farthest = 150 / cell;
        double shortest = 1e300, side = 0;
        for (int d = 0; d < 16; ++d) {
          const double x = std::cos(kPi * d / 16), y = std::sin(kPi * d / 16);
          double len[2] = {-1, -1};
          for (int e = 0; e < 2; ++e)
            for (double t = 1; t < farthest; t += 1) {
              const double sg = e ? -t : t;
              const int i = (int)std::floor(a + x * sg), j = (int)std::floor(b + y * sg);
              if (i < 0 || j < 0 || i >= na || j >= nb) break;
              const size_t c2 = size_t(j) * na + i;
              if (state[c2] == 3) continue;
              const int s2 = segAt(c2, w);
              if (s2 >= 0 && segs[s2].reach <= opt.ledge) len[e] = t * cell;
              if (s2 < 0 || len[e] >= 0) break;
            }
          if (len[0] >= 0 && len[1] >= 0 && len[0] + len[1] < shortest)
            shortest = len[0] + len[1], side = std::min(len[0], len[1]);
        }
        if (shortest <= opt.span + cell) continue;
        if (shortest < 1e300) {
          if (side >= 0.45 * opt.span) flags.push_back({c, (int)s, std::max(1.5, 0.4 * opt.span)});
        } else {
          flags.push_back({c, (int)s, 1.5});
        }
      }
    }
    for (auto& [c, s] : add) state[c] = 0;
  }

  // Neighbours at about the same height make one spot.
  std::map<uint32_t, std::vector<int>> at;
  for (size_t i = 0; i < flags.size(); ++i) at[flags[i].c].push_back((int)i);
  std::vector<char> seen(flags.size(), 0);
  for (size_t i = 0; i < flags.size(); ++i) {
    if (seen[i]) continue;
    Spot s;
    std::vector<int> st{(int)i};
    seen[i] = 1;
    while (!st.empty()) {
      const Flag f = flags[st.back()];
      st.pop_back();
      const Seg& g = segs[f.seg];
      s.pts.push_back({A(f.c), B(f.c), g.lo, g.floor, f.reach});
      for (int dj = -2; dj <= 2; ++dj)
        for (int di = -2; di <= 2; ++di) {
          auto it = at.find(uint32_t(f.c + (ptrdiff_t)dj * na + di));
          if (it == at.end()) continue;
          for (int q : it->second)
            if (!seen[q] && std::abs(segs[flags[q].seg].lo - g.lo) < 1.2) seen[q] = 1, st.push_back(q);
        }
    }
    s.area = s.pts.size() * cell * cell;
    if (s.area >= 0.15) out.push_back(std::move(s));
  }
  return out;
}

// ---------------------------------------------------------------- supports
//
// Thin upright plates, edge-on to the light, a few millimetres apart, tied
// together near the floor (and higher up when they are tall): the overhang lies
// on narrow ridges, and the whole comb comes out in one piece.
struct Plate {
  double o[2], d[2];                         // plan: middle line, its direction
  std::vector<std::array<double, 2>> ring;   // closed outline: along d, height
  std::vector<std::vector<std::array<double, 2>>> holes;
  double lo = 0, hi = 0;  // extent along d
};
struct Bar {  // a box lying in the plan from p to q
  double p[2], q[2], lo, hi, width;
};
struct Comb {
  std::vector<Plate> plates;
  std::vector<Bar> bars;
};
struct CombOptions {
  double gap = 0.2, thick = 0.8, tie = 0.8;
};

namespace detail {
struct Span {
  double lo = -1e300, hi = 1e300;
  bool bed = false;
  bool ok() const { return hi - lo > 0.6; }
};
// The free space around `w` over the point; `bed`: it goes down to the plate.
inline Span freeAt(const Probe& mat, double a, double b, double lo, double hi) {
  thread_local std::vector<Probe::Seg> m;
  mat.at(a, b, &m);
  Span best;
  double most = -1, from = mat.lo[2];
  bool bed = true;
  for (size_t i = 0; i <= m.size(); ++i) {
    const double to = i < m.size() ? m[i].lo : 1e300, o = std::min(to, hi) - std::max(from, lo);
    if (o > most) most = o, best.lo = from, best.hi = to, best.bed = bed;
    if (i < m.size()) from = m[i].hi, bed = false;
  }
  if (most <= 0) best.lo = 0, best.hi = 0;
  return best;
}
// The free space at a point of a plate, `gap` away from everything around it:
// offsets across (x) and along (y) the plate, with their distance from it.
struct Around {
  struct O {
    double x, y, drop;
  };
  std::vector<O> o;
  Around(double half, double gap) {
    // Each offset stands for the stretch around it: `slack` to either side.
    const double slack = gap / 8;
    std::vector<double> xs{0, -half / 2, half / 2, -half, half}, ys{0};
    for (int k = 1; k <= 4; ++k)
      for (double q : {-k * gap / 4, k * gap / 4}) xs.push_back(q < 0 ? q - half : q + half), ys.push_back(q);
    for (double x : xs)
      for (double y : ys) {
        const double out = std::max(0.0, std::abs(x) - half - slack), along = std::max(0.0, std::abs(y) - slack);
        const double r = out * out + along * along;
        if (r < gap * gap) o.push_back({x, y, std::sqrt(gap * gap - r)});
      }
  }
  Span at(const Probe& mat, double a, double b, const double d[2], double lo, double hi) const {
    Span s;
    bool first = true;
    for (auto& q : o) {
      const Span f = freeAt(mat, a + q.y * d[0] - q.x * d[1], b + q.y * d[1] + q.x * d[0], lo, hi);
      s.hi = std::min(s.hi, f.hi - q.drop);
      const double fl = f.bed ? f.lo : f.lo + q.drop;
      if (first) s.bed = f.bed;
      if (fl > s.lo) s.lo = fl;
      first = false;
    }
    return s;
  }
};
// Drops the points of a chain that lie on the line between the others.
inline void thin(std::vector<std::array<double, 2>>* p, double tol) {
  if (p->size() < 3) return;
  std::vector<char> keep(p->size(), 0);
  keep.front() = keep.back() = 1;
  std::vector<std::pair<size_t, size_t>> st{{0, p->size() - 1}};
  while (!st.empty()) {
    auto [i, j] = st.back();
    st.pop_back();
    double worst = tol;
    size_t k0 = 0;
    for (size_t k = i + 1; k < j; ++k) {
      const double t = ((*p)[k][0] - (*p)[i][0]) / ((*p)[j][0] - (*p)[i][0]);
      const double e = std::abs((*p)[i][1] + t * ((*p)[j][1] - (*p)[i][1]) - (*p)[k][1]);
      if (e > worst) worst = e, k0 = k;
    }
    if (k0) keep[k0] = 1, st.push_back({i, k0}), st.push_back({k0, j});
  }
  size_t n = 0;
  for (size_t i = 0; i < p->size(); ++i)
    if (keep[i]) (*p)[n++] = (*p)[i];
  p->resize(n);
}
}  // namespace detail

// Supports for one spot. `la`, `lb`: the light in the plan.
inline Comb comb(const Spot& spot, const Probe& mat, double la, double lb, const CombOptions& opt) {
  using namespace detail;
  static constexpr double kPi = 3.14159265358979323846;
  Comb out;
  if (spot.pts.empty()) return out;
  const double step = 0.1, T = opt.thick;
  // Plates run along the rays; over the light itself, or when the spot goes all
  // round it at close quarters, they stand side by side instead.
  double ma = 0, mb = 0, rlo = 1e300, rhi = 0;
  for (auto& p : spot.pts) {
    ma += p.a / spot.pts.size(), mb += p.b / spot.pts.size();
    const double r = std::hypot(p.a - la, p.b - lb);
    rlo = std::min(rlo, r), rhi = std::max(rhi, r);
  }
  const bool polar = rlo > 2 && rlo > 0.25 * rhi;
  double ux = 1, uy = 0;  // along the plates when they are side by side: the short way across
  if (!polar) {
    double xx = 0, yy = 0, xy = 0;
    for (auto& p : spot.pts) xx += (p.a - ma) * (p.a - ma), yy += (p.b - mb) * (p.b - mb), xy += (p.a - ma) * (p.b - mb);
    const double t = 0.5 * std::atan2(2 * xy, xx - yy) + kPi / 2;
    ux = std::cos(t), uy = std::sin(t);
  }
  struct Q {
    double t, s;  // across the plates, along them
    double top, reach;
    double a, b;
  };
  std::vector<Q> pts;
  const double turn = polar ? std::atan2(mb - lb, ma - la) : 0;
  for (auto& p : spot.pts) {
    if (polar) {
      double f = std::atan2(p.b - lb, p.a - la) - turn;
      f -= 2 * kPi * std::floor((f + kPi) / (2 * kPi));
      pts.push_back({f * rhi, std::hypot(p.a - la, p.b - lb), p.top, p.reach, p.a, p.b});
    } else {
      pts.push_back({-(p.a - ma) * uy + (p.b - mb) * ux, (p.a - ma) * ux + (p.b - mb) * uy, p.top, p.reach, p.a, p.b});
    }
  }
  std::sort(pts.begin(), pts.end(), [](const Q& x, const Q& y) { return std::tie(x.t, x.s) < std::tie(y.t, y.s); });
  const double tEnd = pts.back().t;
  auto frame = [&](double t, double o[2], double d[2]) {
    if (polar) {
      const double f = t / rhi + turn;
      o[0] = la, o[1] = lb, d[0] = std::cos(f), d[1] = std::sin(f);
    } else {
      o[0] = ma - t * uy, o[1] = mb + t * ux, d[0] = ux, d[1] = uy;
    }
  };
  // Hanging points by place, to ask "does it hang here".
  const double cs = 0.5;
  std::map<std::pair<int, int>, std::vector<int>> places;  // not "near": a macro in windows.h
  for (size_t i = 0; i < pts.size(); ++i)
    places[{(int)std::floor(pts[i].a / cs), (int)std::floor(pts[i].b / cs)}].push_back((int)i);
  auto hangs = [&](double a, double b) -> const Q* {
    const Q* best = nullptr;
    double d = 0.3 * 0.3;
    const int x = (int)std::floor(a / cs), y = (int)std::floor(b / cs);
    for (int i = x - 1; i <= x + 1; ++i)
      for (int j = y - 1; j <= y + 1; ++j) {
        auto it = places.find({i, j});
        if (it == places.end()) continue;
        for (int k : it->second) {
          const double e = (pts[k].a - a) * (pts[k].a - a) + (pts[k].b - b) * (pts[k].b - b);
          if (e < d) d = e, best = &pts[k];
        }
      }
    return best;
  };
  const Around around(T / 2, opt.gap);

  struct Placed {
    double t;
    size_t plate;
  };
  std::vector<Placed> placed;
  auto place = [&](double t) {
    double o[2], d[2];
    frame(t, o, d);
    double s0 = 1e300, s1 = -1e300;
    for (auto& p : pts)
      if (std::abs(p.t - t) < 1) s0 = std::min(s0, p.s), s1 = std::max(s1, p.s);
    if (s0 > s1) return false;
    const double grow = 1.0;  // room to widen a narrow plate
    s0 -= grow, s1 += grow;
    const int n = (int)std::ceil((s1 - s0) / step) + 1;
    struct Smp {
      double s, top;
      bool hang;
      Span f;
      bool open = false;  // nothing over it here
    };
    std::vector<Smp> v(n);
    for (int i = 0; i < n; ++i) {
      v[i].s = s0 + i * step;
      const Q* q = hangs(o[0] + v[i].s * d[0], o[1] + v[i].s * d[1]);
      v[i].top = q ? q->top : 0;
      // Right under the overhang, not beside it.
      v[i].hang = q && freeAt(mat, o[0] + v[i].s * d[0], o[1] + v[i].s * d[1], q->top - 1, q->top - 0.05).hi < q->top + 1;
    }
    bool any = false;
    for (int i = 0; i < n;) {
      if (!v[i].hang) {
        ++i;
        continue;
      }
      int j = i;
      for (int k = i + 1; k < n && (v[k].s - v[j].s) < 1.0; ++k)
        if (v[k].hang && std::abs(v[k].top - v[j].top) < 1.5) j = k;
      int a = i, b = j;
      for (bool left = true; v[b].s - v[a].s < 1.2 && (a > 0 || b < n - 1); left = !left) {
        if (left && a > 0) --a;
        else if (!left && b < n - 1) ++b;
      }
      for (int k = a; k <= b; ++k) {
        int c = k;  // the nearest place that hangs
        for (int e = 0; e < n; ++e)
          if (k - e >= i && k - e <= j && v[k - e].hang) { c = k - e; break; }
          else if (k + e >= i && k + e <= j && v[k + e].hang) { c = k + e; break; }
        v[k].f = around.at(mat, o[0] + v[k].s * d[0], o[1] + v[k].s * d[1], d, v[c].top - 1.0, v[c].top - 0.05);
        v[k].open = v[k].f.hi > v[c].top + 0.5;
      }
      // Beside the overhang the plate goes on as high as it is under its rim.
      int lid = -1;
      for (int k = a; k <= b; ++k)
        if (!v[k].open) { lid = k; break; }
      for (int k = a; k <= b; ++k) {
        if (!v[k].open) lid = k;
        else if (lid >= 0) v[k].f.hi = v[lid].f.hi;
        else v[k].f.hi = v[k].f.lo;
      }
      // Nor does what only widens the plate rise over it.
      for (int k = i - 1; k >= a; --k) v[k].f.hi = std::min(v[k].f.hi, v[k + 1].f.hi);
      for (int k = j + 1; k <= b; ++k) v[k].f.hi = std::min(v[k].f.hi, v[k - 1].f.hi);
      // The rim of a plate that looks out of the wall does not reach down along
      // the wall to the bed.
      int l = -1, r = -1;
      for (int k = i; k <= j; ++k)
        if (v[k].hang && v[k].f.ok() && !v[k].f.bed) r = k, l = l < 0 ? k : l;
      if (l < 0 || v[l].s - v[i].s > 1.2) l = i;
      if (r < 0 || v[j].s - v[r].s > 1.2) r = j;
      for (int k = l - 1; k >= a; --k) v[k].f.lo = std::max(v[k].f.lo, v[k + 1].f.lo);
      for (int k = r + 1; k <= b; ++k) v[k].f.lo = std::max(v[k].f.lo, v[k - 1].f.lo);
      for (int k = a; k <= b;) {
        if (!v[k].f.ok()) {
          ++k;
          continue;
        }
        int e = k;
        // One plate goes on while its parts stand on each other.
        while (e < b && v[e + 1].f.ok() &&
               std::min(v[e].f.hi, v[e + 1].f.hi) - std::max(v[e].f.lo, v[e + 1].f.lo) > 0.6)
          ++e;
        bool hang = false;
        for (int q = k; q <= e; ++q) hang |= v[q].hang;
        if (hang && v[e].s - v[k].s >= 0.55) {
          Plate p;
          p.o[0] = o[0], p.o[1] = o[1], p.d[0] = d[0], p.d[1] = d[1];
          p.lo = v[k].s, p.hi = v[e].s;
          std::vector<std::array<double, 2>> bot, top;
          for (int q = k; q <= e; ++q) bot.push_back({v[q].s, v[q].f.lo}), top.push_back({v[q].s, v[q].f.hi});
          // A deep plate is a frame: posts every few millimetres.
          const double post = 1.2, beam = 1.6, width = p.hi - p.lo;
          const int slots = (int)std::floor((width - post) / (4.0 + post));
          for (int x = 0; x < slots; ++x) {
            const double pitch = (width - post) / slots, l = p.lo + post + x * pitch, r = l + pitch - post;
            double z0 = -1e300, z1 = 1e300;
            for (int q = k; q <= e; ++q)
              if (v[q].s > l - step && v[q].s < r + step) z0 = std::max(z0, v[q].f.lo), z1 = std::min(z1, v[q].f.hi);
            z0 += beam, z1 -= beam;
            if (z1 - z0 < 2) continue;
            p.holes.push_back({{l, z0}, {r, z0}, {r, z1}, {l, z1}});
          }
          thin(&bot, 0.015), thin(&top, 0.015);
          p.ring = bot;
          p.ring.insert(p.ring.end(), top.rbegin(), top.rend());
          placed.push_back({t, out.plates.size()});
          out.plates.push_back(std::move(p));
          any = true;
        }
        k = e + 1;
      }
      i = j + 1;
    }
    return any;
  };
  auto holds = [&](const Placed& p, const Q& q) {
    const Plate& pl = out.plates[p.plate];
    return std::abs(p.t - q.t) <= q.reach + 0.13 && q.s > pl.lo - 1.5 && q.s < pl.hi + 1.5;
  };
  for (auto& q : pts) {
    bool have = false;
    for (auto& p : placed) have |= holds(p, q);
    if (have) continue;
    // As far on as it still holds this point, but inside the spot.
    double t = q.t + q.reach;
    if (t > tEnd - T / 2) t = std::max(q.t, tEnd - q.t < T ? (q.t + tEnd) / 2 : tEnd - T / 2);
    double own = 1e300;
    for (auto& p : pts)
      if (std::abs(p.s - q.s) < 0.8 && p.t >= q.t && p.t <= t) own = p.t;  // the same strip
    if (own < 1e300) t = own;
    if (!place(t) && t != q.t) place(q.t);
  }
  if (placed.empty()) return out;
  // Later plates may have made earlier ones needless.
  {
    std::vector<int> held(pts.size(), 0);
    for (auto& p : placed)
      for (size_t i = 0; i < pts.size(); ++i) held[i] += holds(p, pts[i]);
    std::vector<size_t> order(placed.size());
    for (size_t i = 0; i < order.size(); ++i) order[i] = i;
    auto width = [&](size_t i) { return out.plates[placed[i].plate].hi - out.plates[placed[i].plate].lo; };
    std::stable_sort(order.begin(), order.end(), [&](size_t x, size_t y) { return width(x) < width(y); });
    std::vector<char> drop(placed.size(), 0);
    for (size_t k : order) {
      bool needed = false;
      for (size_t i = 0; i < pts.size() && !needed; ++i) needed = held[i] == 1 && holds(placed[k], pts[i]);
      if (needed) continue;
      drop[k] = 1;
      for (size_t i = 0; i < pts.size(); ++i) held[i] -= holds(placed[k], pts[i]);
    }
    std::vector<Plate> keep;
    std::vector<Placed> left;
    for (size_t k = 0; k < placed.size(); ++k)
      if (!drop[k]) left.push_back({placed[k].t, keep.size()}), keep.push_back(out.plates[placed[k].plate]);
    out.plates.swap(keep), placed.swap(left);
  }

  // ---- ties
  auto heightAt = [](const Plate& p, double s, double* lo, double* hi) {
    const size_t n = p.ring.size();
    *lo = 1e300, *hi = -1e300;
    for (size_t i = 0; i < n; ++i) {
      auto &x = p.ring[i], &y = p.ring[(i + 1) % n];
      if (s < std::min(x[0], y[0]) - 1e-9 || s > std::max(x[0], y[0]) + 1e-9) continue;
      const double dx = y[0] - x[0];
      for (double z : std::abs(dx) < 1e-9 ? std::array<double, 2>{x[1], y[1]}
                                         : std::array<double, 2>{x[1] + (s - x[0]) / dx * (y[1] - x[1]), x[1] + (s - x[0]) / dx * (y[1] - x[1])})
        *lo = std::min(*lo, z), *hi = std::max(*hi, z);
    }
  };
  const Around beside(opt.tie / 2, opt.gap);
  // A bar from p to q somewhere in [lo, hi]; the lowest place where it is free.
  auto tie = [&](const double p[2], const double q[2], double lo, double hi) -> double {
    const double len = std::hypot(q[0] - p[0], q[1] - p[1]);
    if (len < 0.3) return -1e300;
    const double d[2] = {(q[0] - p[0]) / len, (q[1] - p[1]) / len};
    const int n = std::max(2, (int)std::ceil(len / 0.3));
    Span f;
    f.lo = lo, f.hi = hi;
    for (int i = 0; i <= n; ++i) {
      const Span g = beside.at(mat, p[0] + (q[0] - p[0]) * i / n, p[1] + (q[1] - p[1]) * i / n, d, lo, hi);
      f.lo = std::max(f.lo, g.lo), f.hi = std::min(f.hi, g.hi);
    }
    if (f.hi - f.lo < opt.tie) return -1e300;
    out.bars.push_back({{p[0], p[1]}, {q[0], q[1]}, f.lo, f.lo + opt.tie, opt.tie});
    return f.lo;
  };
  std::sort(placed.begin(), placed.end(), [](const Placed& x, const Placed& y) { return std::tie(x.t, x.plate) < std::tie(y.t, y.plate); });
  std::vector<char> tied(out.plates.size(), 0);
  for (size_t i = 0; i < placed.size(); ++i) {
    const Plate& p = out.plates[placed[i].plate];
    int best = -1;
    double bt = 1e300;
    for (size_t j = i + 1; j < placed.size(); ++j) {
      const Plate& q = out.plates[placed[j].plate];
      if (placed[j].t - placed[i].t < 0.5 || placed[j].t > bt + 1e-9) continue;
      if (std::min(p.hi, q.hi) - std::max(p.lo, q.lo) < 0.4) continue;
      best = (int)j, bt = placed[j].t;
    }
    if (best < 0 || bt - placed[i].t > 10) continue;
    const Plate& q = out.plates[placed[best].plate];
    // Inside both plates: never along the edge of one.
    const double s = (std::max(p.lo, q.lo) + std::min(p.hi, q.hi)) / 2;
    double l0, h0, l1, h1;
    heightAt(p, s, &l0, &h0), heightAt(q, s, &l1, &h1);
    const double x[2] = {p.o[0] + s * p.d[0], p.o[1] + s * p.d[1]}, y[2] = {q.o[0] + s * q.d[0], q.o[1] + s * q.d[1]};
    double from = std::max(l0, l1);
    const double to = std::min(h0, h1);
    for (int level = 0; level < 20 && to - from > opt.tie; ++level) {
      const double z = tie(x, y, from, to);
      if (z < -1e299) break;
      tied[placed[i].plate] = tied[placed[best].plate] = 1;
      if (to - z < 14) break;
      from = z + 10;
    }
  }
  // A tall plate on its own gets a foot across.
  for (auto& f : placed) {
    const Plate p = out.plates[f.plate];
    double l, h;
    const double s = (p.lo + p.hi) / 2;
    heightAt(p, s, &l, &h);
    if (tied[f.plate] || h - l < 5) continue;
    const double c[2] = {p.o[0] + s * p.d[0], p.o[1] + s * p.d[1]};
    for (double e : {2.0, 1.4}) {
      const double x[2] = {c[0] + e * p.d[1], c[1] - e * p.d[0]}, y[2] = {c[0] - e * p.d[1], c[1] + e * p.d[0]};
      if (tie(x, y, l, std::min(h, l + 3)) > -1e299) break;
    }
  }
  return out;
}

}  // namespace bs::overhang
