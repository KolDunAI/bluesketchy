// Overhangs left by a cut, found the way a slicer sees them: the body is cut
// into layers along the print direction and every layer has to lie on the one
// below. No OCCT here; triangles in, places that need a support out.
#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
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
  double angle = 0.7853981633974483;  // steepest lean from the vertical that prints by itself
  double span = 5;                    // mm that may hang between two held ends
  double cell = 0.4;
};

// A box in the print frame: the overhang is at the top of it, the free space
// under the overhang reaches down to lo[2].
struct Spot {
  V3 lo, hi;
  double area = 0;  // mm2 of hanging surface seen from below
  std::vector<std::array<double, 4>> pts;  // hanging places: a, b, bottom and top of the free space
};

class Columns {
 public:
  Columns(const std::vector<Tri>& tris, const Axes& ax, double a0, double b0, double cell, int na, int nb)
      : col_(size_t(na) * nb) {
    struct Hit {
      double w;
      int s;
    };
    std::vector<std::vector<Hit>> hits(col_.size());
    for (auto& t : tris) {
      V3 p[3];
      for (int k = 0; k < 3; ++k) {
        p[k] = ax.to(t.p[k]);
        p[k][0] = (p[k][0] - a0) / cell;
        p[k][1] = (p[k][1] - b0) / cell;
      }
      double A = (p[1][0] - p[0][0]) * (p[2][1] - p[0][1]) - (p[2][0] - p[0][0]) * (p[1][1] - p[0][1]);
      if (std::abs(A) < 1e-12) continue;
      int i0 = std::max(0, (int)std::ceil(std::min({p[0][0], p[1][0], p[2][0]}) - kOff));
      int i1 = std::min(na - 1, (int)std::floor(std::max({p[0][0], p[1][0], p[2][0]}) - kOff));
      int j0 = std::max(0, (int)std::ceil(std::min({p[0][1], p[1][1], p[2][1]}) - kOff));
      int j1 = std::min(nb - 1, (int)std::floor(std::max({p[0][1], p[1][1], p[2][1]}) - kOff));
      for (int j = j0; j <= j1; ++j)
        for (int i = i0; i <= i1; ++i) {
          double x = i + kOff, y = j + kOff;
          double u = ((x - p[0][0]) * (p[2][1] - p[0][1]) - (p[2][0] - p[0][0]) * (y - p[0][1])) / A;
          double v = ((p[1][0] - p[0][0]) * (y - p[0][1]) - (x - p[0][0]) * (p[1][1] - p[0][1])) / A;
          if (u < 0 || v < 0 || u + v > 1) continue;
          hits[size_t(j) * na + i].push_back({p[0][2] + u * (p[1][2] - p[0][2]) + v * (p[2][2] - p[0][2]), A > 0 ? -1 : 1});
        }
    }
    for (size_t c = 0; c < hits.size(); ++c) {
      auto& h = hits[c];
      std::sort(h.begin(), h.end(), [](const Hit& x, const Hit& y) { return x.w < y.w; });
      int in = 0;
      double from = 0;
      for (auto& x : h) {
        int was = in;
        in += x.s;
        if (was <= 0 && in > 0) from = x.w;
        if (was > 0 && in <= 0 && x.w > from) col_[c].push_back({from, x.w});
      }
    }
  }
  const std::array<double, 2>* at(size_t c, double w) const {
    for (auto& s : col_[c])
      if (w >= s[0] && w <= s[1]) return &s;
    return nullptr;
  }

 private:
  static constexpr double kOff = 0.5031;  // off the round numbers models are made of
  std::vector<std::vector<std::array<double, 2>>> col_;
};

// Overhangs of `body` that hang over `removed` (what the cut took away).
inline std::vector<Spot> find(const std::vector<Tri>& body, const std::vector<Tri>& removed, const Axes& ax,
                              const Options& opt) {
  std::vector<Spot> out;
  if (body.empty() || removed.empty()) return out;
  V3 lo{1e300, 1e300, 1e300}, hi{-1e300, -1e300, -1e300};
  for (auto& t : body)
    for (auto& q : t.p) {
      V3 p = ax.to(q);
      for (int k = 0; k < 3; ++k) lo[k] = std::min(lo[k], p[k]), hi[k] = std::max(hi[k], p[k]);
    }
  const double cell = std::max(opt.cell, std::max(hi[0] - lo[0], hi[1] - lo[1]) / 1200);
  const int na = (int)std::ceil((hi[0] - lo[0]) / cell) + 3, nb = (int)std::ceil((hi[1] - lo[1]) / cell) + 3;
  const double a0 = lo[0] - cell, b0 = lo[1] - cell;
  Columns mat(body, ax, a0, b0, cell, na, nb), gone(removed, ax, a0, b0, cell, na, nb);
  const double tg = std::tan(std::clamp(opt.angle, 0.05, 1.5));
  const double h = std::max(0.2, 2 * cell / std::max(tg, 0.5));
  const double reach = h * tg / cell + 0.5;  // in cells
  std::vector<std::array<int, 2>> disc;
  for (int j = -(int)reach; j <= (int)reach; ++j)
    for (int i = -(int)reach; i <= (int)reach; ++i)
      if (i * i + j * j <= reach * reach) disc.push_back({i, j});
  const size_t n = size_t(na) * nb;
  std::vector<uint8_t> prev(n, 0), cur(n), hang(n);
  std::vector<int> mark(n, 0);
  int stamp = 0;
  const int layers = (int)std::ceil((hi[2] - lo[2]) / h);
  struct Item {
    Spot s;
    bool dead = false;
  };
  std::vector<Item> items;
  for (int k = 0; k < layers; ++k) {
    const double w = lo[2] + (k + 0.5) * h;
    for (size_t c = 0; c < n; ++c) cur[c] = mat.at(c, w) != nullptr;
    if (k > 0) {
      std::fill(hang.begin(), hang.end(), 0);
      for (int j = 1; j < nb - 1; ++j)
        for (int i = 1; i < na - 1; ++i) {
          size_t c = size_t(j) * na + i;
          if (!cur[c] || prev[c]) continue;
          bool held = false;
          for (auto& d : disc) {
            int x = i + d[0], y = j + d[1];
            if (x >= 0 && y >= 0 && x < na && y < nb && prev[size_t(y) * na + x]) {
              held = true;
              break;
            }
          }
          hang[c] = !held;
        }
      for (size_t s = 0; s < n; ++s) {
        if (hang[s] != 1) continue;
        std::vector<size_t> comp{s}, rim;
        hang[s] = 2;
        ++stamp;
        int i0 = na, i1 = 0, j0 = nb, j1 = 0;
        for (size_t q = 0; q < comp.size(); ++q) {
          int i = (int)(comp[q] % na), j = (int)(comp[q] / na);
          i0 = std::min(i0, i), i1 = std::max(i1, i), j0 = std::min(j0, j), j1 = std::max(j1, j);
          for (int dj = -1; dj <= 1; ++dj)
            for (int di = -1; di <= 1; ++di) {
              size_t c = size_t(j + dj) * na + i + di;
              if (hang[c] == 1) hang[c] = 2, comp.push_back(c);
              else if (!hang[c] && cur[c] && mark[c] != stamp) mark[c] = stamp, rim.push_back(c);
            }
        }
        // Held ends: groups of held cells next to the hanging ones.
        int ends = 0;
        for (size_t r : rim) {
          if (mark[r] != stamp) continue;
          ++ends;
          std::vector<size_t> st{r};
          mark[r] = 0;
          while (!st.empty()) {
            size_t c = st.back();
            st.pop_back();
            for (int dj = -1; dj <= 1; ++dj)
              for (int di = -1; di <= 1; ++di) {
                size_t e = c + (ptrdiff_t)dj * na + di;
                if (mark[e] == stamp) mark[e] = 0, st.push_back(e);
              }
          }
        }
        double len = std::hypot(i1 - i0 + 1, j1 - j0 + 1) * cell;
        if (ends >= 2 && len <= opt.span) continue;     // a short bridge prints
        if (ends >= 1 && comp.size() <= 3) continue;    // a nub on the side of a wall
        Item it;
        it.s.lo = {1e300, 1e300, 1e300}, it.s.hi = {-1e300, -1e300, -1e300};
        for (size_t c : comp) {
          // bottom of the material here, and the free space of the cut right under it
          auto m = mat.at(c, w);
          double under = std::max((*m)[0] - 0.02, w - h) - 0.05;
          auto g = gone.at(c, under);
          if (!g) g = gone.at(c, w - h);
          if (!g) continue;
          int i = (int)(c % na), j = (int)(c / na);
          V3 p{a0 + (i + 0.5) * cell, b0 + (j + 0.5) * cell, 0};
          for (int q = 0; q < 2; ++q) it.s.lo[q] = std::min(it.s.lo[q], p[q] - cell / 2), it.s.hi[q] = std::max(it.s.hi[q], p[q] + cell / 2);
          it.s.lo[2] = std::min(it.s.lo[2], (*g)[0]);
          it.s.hi[2] = std::max(it.s.hi[2], std::max((*g)[1], w));
          it.s.area += cell * cell;
          it.s.pts.push_back({p[0], p[1], (*g)[0], std::max((*g)[1], w)});
        }
        if (it.s.area > 0) items.push_back(it);
      }
    }
    prev.swap(cur);
  }
  // Places next to each other share one support.
  const double join = 1.0;
  for (bool again = true; again;) {
    again = false;
    for (size_t i = 0; i < items.size(); ++i) {
      if (items[i].dead) continue;
      for (size_t j = i + 1; j < items.size(); ++j) {
        if (items[j].dead) continue;
        auto &A = items[i].s, &B = items[j].s;
        bool hit = A.lo[2] < B.hi[2] && B.lo[2] < A.hi[2];
        for (int q = 0; q < 2; ++q) hit &= A.lo[q] - join < B.hi[q] && B.lo[q] - join < A.hi[q];
        if (!hit) continue;
        for (int q = 0; q < 3; ++q) A.lo[q] = std::min(A.lo[q], B.lo[q]), A.hi[q] = std::max(A.hi[q], B.hi[q]);
        A.area += B.area;
        A.pts.insert(A.pts.end(), B.pts.begin(), B.pts.end());
        B.pts.clear();
        items[j].dead = again = true;
      }
    }
  }
  for (auto& it : items)
    if (!it.dead) out.push_back(it.s);
  return out;
}

}  // namespace bs::overhang
