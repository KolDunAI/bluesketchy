// Photo -> a few dark masses a shadow can show (method "shadow"): the background goes light,
// skin and hair are each split against their own surroundings, pale parts get an outline,
// nothing is thinner than the given detail, loose pieces hang on along the darkest way.
#include <algorithm>
#include <cmath>
#include <functional>
#include <queue>

#include "image/image.h"
#include "image/raster_util.h"

namespace bs::img {

namespace {
using Mask = std::vector<char>;
constexpr float kFar = 1e12f;

// Squared distance to the nearest set pixel (Felzenszwalb, Huttenlocher).
Field dist2(const Mask& m, int w, int h) {
  const int most = std::max(w, h);
  Field d((size_t)w * h);
  for (size_t i = 0; i < d.size(); ++i) d[i] = m[i] ? 0 : kFar;
  std::vector<double> f(most), z(most + 1);
  std::vector<int> v(most);
  auto pass = [&](float* p, int n, int step) {
    for (int i = 0; i < n; ++i) f[i] = p[(size_t)i * step];
    int k = 0;
    v[0] = 0, z[0] = -1e30, z[1] = 1e30;
    for (int q = 1; q < n; ++q) {
      auto cross = [&](int a) { return ((f[q] + (double)q * q) - (f[a] + (double)a * a)) / (2.0 * (q - a)); };
      double s = cross(v[k]);
      while (s <= z[k]) s = cross(v[--k]);
      v[++k] = q, z[k] = s, z[k + 1] = 1e30;
    }
    k = 0;
    for (int q = 0; q < n; ++q) {
      while (z[k + 1] < q) ++k;
      p[(size_t)q * step] = (float)((double)(q - v[k]) * (q - v[k]) + f[v[k]]);
    }
  };
  for (int y = 0; y < h; ++y) pass(&d[(size_t)y * w], w, 1);
  for (int x = 0; x < w; ++x) pass(&d[x], h, w);
  return d;
}
Mask grown(const Mask& m, int w, int h, double r) {
  const Field d = dist2(m, w, h);
  Mask o(m.size());
  for (size_t i = 0; i < o.size(); ++i) o[i] = d[i] <= r * r;
  return o;
}
Mask shrunk(Mask m, int w, int h, double r) {
  for (char& c : m) c = !c;
  m = grown(m, w, h, r);
  for (char& c : m) c = !c;
  return m;
}

struct Part {
  size_t area = 0, rim = 0;  // rim: pixels on the picture border
};
// Connected parts of the pixels equal to `on`; label -1 elsewhere.
std::vector<Part> partsOf(const Mask& m, bool on, int w, int h, std::vector<int>* label) {
  label->assign(m.size(), -1);
  std::vector<Part> parts;
  std::vector<int> todo;
  for (size_t s = 0; s < m.size(); ++s) {
    if ((m[s] != 0) != on || (*label)[s] >= 0) continue;
    const int id = (int)parts.size();
    Part p;
    todo.push_back((int)s), (*label)[s] = id;
    while (!todo.empty()) {
      const int i = todo.back(), x = i % w, y = i / w;
      todo.pop_back();
      ++p.area, p.rim += x == 0 || y == 0 || x == w - 1 || y == h - 1;
      auto go = [&](int j) {
        if ((m[j] != 0) == on && (*label)[j] < 0) (*label)[j] = id, todo.push_back(j);
      };
      if (x > 0) go(i - 1);
      if (x < w - 1) go(i + 1);
      if (y > 0) go(i - w);
      if (y < h - 1) go(i + w);
    }
    parts.push_back(p);
  }
  return parts;
}

// The even area (a gradient too) that holds most of the picture border. Empty if there is none.
Mask background(const Raster& r) {
  const int w = r.w, h = r.h;
  const double side = std::max(w, h);
  Mask back(r.lum.size(), 0);
  if (r.hasAlpha) {
    for (size_t i = 0; i < back.size(); ++i) back[i] = r.a[i] < 0.5f;
    return back;
  }
  Mask edge(back.size(), 0);
  for (const Field* c : {&r.r, &r.g, &r.b}) {
    Field f = *c;
    blur(f, w, h, side / 700);
    for (int y = 1; y < h - 1; ++y)
      for (int x = 1; x < w - 1; ++x) {
        const size_t i = (size_t)y * w + x;
        const double g = std::hypot(f[i + 1] - f[i - 1], f[i + w] - f[i - w]) / 2;
        if (g * side > 9) edge[i] = 1;
      }
  }
  // Small gaps in the outline of the subject are closed before the background is filled.
  const double seal = side / 250;
  std::vector<int> label;
  const auto parts = partsOf(grown(edge, w, h, seal), false, w, h, &label);
  int best = -1;
  for (int i = 0; i < (int)parts.size(); ++i)
    if (parts[i].rim && (best < 0 || parts[i].rim > parts[best].rim)) best = i;
  if (best < 0 || parts[best].area < back.size() / 20 || parts[best].rim < (size_t)(w + h) / 5) return back;
  for (size_t i = 0; i < back.size(); ++i) back[i] = label[i] == best;
  // Pieces of it seen between a hand and a shoulder: the same colour as the background nearby.
  std::vector<double> off(parts.size(), 0);
  Field share(back.size());
  for (size_t i = 0; i < back.size(); ++i) share[i] = back[i];
  blur(share, w, h, side * 0.1);
  for (const Field* c : {&r.r, &r.g, &r.b}) {
    Field f = *c;
    for (size_t i = 0; i < f.size(); ++i) f[i] *= back[i];
    blur(f, w, h, side * 0.1);
    for (size_t i = 0; i < f.size(); ++i)
      if (label[i] >= 0) off[label[i]] += share[i] < 1e-3f ? 1 : std::abs((*c)[i] - f[i] / share[i]);
  }
  for (size_t i = 0; i < back.size(); ++i)
    if (label[i] >= 0 && off[label[i]] < 0.15 * (double)parts[label[i]].area) back[i] = 1;
  back = grown(back, w, h, seal);
  for (size_t i = 0; i < back.size(); ++i) back[i] = back[i] && !edge[i];
  return back;
}
}  // namespace

Field shadowField(const Raster& r, const Options& o, double* used) {
  const int w = r.w, h = r.h;
  const size_t n = r.lum.size();
  const double side = std::max(w, h);
  const double thin = std::max(3.0, (o.detail > 0 ? o.detail / o.width : 0.011) * w);  // pixels
  const double t = o.threshold < 0 ? 0.5 : o.threshold;
  if (used) *used = t;

  Mask back = background(r);
  Field f = r.lum;
  blur(f, w, h, std::max(0.0, o.smooth) * side / 360);

  // Half the tone of the surroundings, half that of the whole subject.
  Field subject, around = f, weight(n);
  for (size_t i = 0; i < n; ++i) {
    weight[i] = back[i] ? 0.f : 1.f;
    around[i] *= weight[i];
    if (!back[i]) subject.push_back(f[i]);
  }
  if (subject.empty()) return Field(n, -1.f);
  const float whole = (float)otsu(subject), shift = (float)((t - 0.5) * 0.6);
  blur(around, w, h, side * 0.08), blur(weight, w, h, side * 0.08);
  Field over(n);  // brighter than the limit by
  Mask ink(n);
  for (size_t i = 0; i < n; ++i) {
    over[i] = f[i] - ((around[i] / std::max(weight[i], 1e-3f) + whole) / 2 + shift);
    ink[i] = !back[i] && over[i] < 0;
  }

  // A pale hand on a pale background is told by its outline.
  if (std::find(back.begin(), back.end(), 1) != back.end()) {
    const Field d = dist2(back, w, h);
    for (size_t i = 0; i < n; ++i)
      if (!back[i] && d[i] <= thin * thin) ink[i] = 1;
  }

  // No slits and no lines thinner than the detail, no specks.
  const double rad = thin * 0.33;
  ink = shrunk(grown(ink, w, h, rad), w, h, rad);
  ink = grown(shrunk(ink, w, h, rad), w, h, rad);
  std::vector<int> label;
  const size_t speck = (size_t)(2.2 * thin * thin);
  auto drop = [&](bool on) {
    const auto parts = partsOf(ink, on, w, h, &label);
    for (size_t i = 0; i < n; ++i)
      if (label[i] >= 0 && parts[label[i]].area < speck) ink[i] = !on;
  };
  drop(false), drop(true);

  // Loose pieces: joined where the picture is darkest on the way. Small far ones go.
  // Inverted, the light is what gets cut out and the plate holds everything at the border.
  if (o.autoBridges) {
    const auto parts = partsOf(ink, true, w, h, &label);
    int main = -1;
    for (int i = 0; i < (int)parts.size(); ++i)
      if (main < 0 || parts[i].area > parts[main].area) main = i;
    std::vector<char> held(parts.size(), 0);
    for (int i = 0; i < (int)parts.size(); ++i) held[i] = i == main || (o.invert && parts[i].rim);
    std::vector<std::vector<int>> cells(parts.size());
    for (size_t i = 0; i < n; ++i)
      if (label[i] >= 0) cells[label[i]].push_back((int)i);
    Field cost(n, kFar);
    std::vector<int> from(n, -1);
    using Node = std::pair<float, int>;
    std::priority_queue<Node, std::vector<Node>, std::greater<Node>> todo;
    auto start = [&](int part) {
      for (int i : cells[part]) cost[i] = 0, from[i] = -1, todo.push({0.f, i});
    };
    for (int i = 0; i < (int)parts.size(); ++i)
      if (held[i]) start(i);
    Mask way(n, 0);
    std::vector<char> gone(parts.size(), 0);
    while (!todo.empty()) {
      const auto [c, i] = todo.top();
      todo.pop();
      if (c > cost[i]) continue;
      if (const int p = label[i]; p >= 0 && !held[p] && !gone[p]) {
        size_t len = 0;
        for (int j = i; j >= 0 && cost[j] > 0; j = from[j]) ++len;
        if (parts[p].area < 16 * thin * thin && len > std::sqrt((double)parts[p].area)) {
          gone[p] = 1;
        } else {
          for (int j = i; j >= 0 && cost[j] > 0; j = from[j]) way[j] = 1;
          held[p] = 1;
          start(p);
          continue;
        }
      }
      const int x = i % w, y = i / w;
      auto go = [&](int j, float l) {
        const float v = c + l * (0.12f + 4 * std::max(0.f, over[j])) * (back[j] ? 6 : 1);
        if (v < cost[j]) cost[j] = v, from[j] = i, todo.push({v, j});
      };
      for (int dy = -1; dy <= 1; ++dy)
        for (int dx = -1; dx <= 1; ++dx)
          if ((dx || dy) && x + dx >= 0 && y + dy >= 0 && x + dx < w && y + dy < h)
            go(i + dy * w + dx, dx && dy ? 1.4142f : 1.f);
    }
    for (size_t i = 0; i < n; ++i)
      if (label[i] >= 0 && gone[label[i]]) ink[i] = 0;
    if (std::find(way.begin(), way.end(), 1) != way.end()) {
      way = grown(way, w, h, thin * 0.5);
      for (size_t i = 0; i < n; ++i) ink[i] |= way[i];
      drop(false);
    }
  }

  Field out(n);
  for (size_t i = 0; i < n; ++i) out[i] = ink[i] ? 1.f : 0.f;
  blur(out, w, h, thin * 0.22);
  for (float& v : out) v -= 0.5f;
  return out;
}

}  // namespace bs::img
