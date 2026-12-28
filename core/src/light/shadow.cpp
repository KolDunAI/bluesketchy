#include "light/shadow.h"

#include <algorithm>
#include <cmath>
#include <set>

#include "light/vec.h"

namespace bs::light {

namespace {

using P2 = std::array<double, 2>;

// Model in screen coordinates: u, v along the plane, h above it (on the
// light's side).
struct Local {
  std::vector<double> uvh;
  double side = 1;
};

Local toLocal(const Occluders& occ, const Frame& f, double side) {
  Local l;
  l.side = side;
  l.uvh.resize(occ.pos.size());
  V3 o(f.o), x(f.x), y(f.y), n(f.n);
  for (size_t i = 0; i + 2 < occ.pos.size(); i += 3) {
    V3 d = V3(&occ.pos[i]) - o;
    l.uvh[i] = dot(d, x);
    l.uvh[i + 1] = dot(d, y);
    l.uvh[i + 2] = dot(d, n) * side;
  }
  return l;
}

double sideOf(const Light& l, const Frame& f) { return dot(V3(l.frame.o) - V3(f.o), V3(f.n)) < 0 ? -1 : 1; }

// One bit per pixel, rows padded to 64.
struct Bits {
  int w = 0, h = 0, stride = 0;
  std::vector<uint64_t> d;
  void reset(int w_, int h_) {
    w = w_, h = h_, stride = (w + 63) / 64;
    d.assign((size_t)stride * h, 0);
  }
  bool get(int x, int y) const {
    return x >= 0 && y >= 0 && x < w && y < h && (d[(size_t)y * stride + (x >> 6)] >> (x & 63) & 1);
  }
  void span(int y, int a, int b) {  // [a, b)
    uint64_t* r = &d[(size_t)y * stride];
    int i = a >> 6, j = (b - 1) >> 6;
    uint64_t lo = ~0ull << (a & 63), hi = ~0ull >> (63 - ((b - 1) & 63));
    if (i == j) {
      r[i] |= lo & hi;
      return;
    }
    r[i] |= lo;
    for (int k = i + 1; k < j; ++k) r[k] = ~0ull;
    r[j] |= hi;
  }
};

// Pixels whose centre a convex polygon covers. A shared edge gives the same
// crossing for both neighbours, so meshes leave no cracks.
void fillConvex(Bits& out, const P2* p, int n) {
  double y0 = p[0][1], y1 = y0;
  for (int i = 1; i < n; ++i) y0 = std::min(y0, p[i][1]), y1 = std::max(y1, p[i][1]);
  if (!(y1 > 0) || !(y0 < out.h)) return;
  int r0 = std::max(0, (int)std::ceil(std::max(y0, 0.0) - 0.5));
  int r1 = std::min(out.h - 1, (int)std::ceil(std::min(y1, (double)out.h) - 0.5) - 1);
  for (int r = r0; r <= r1; ++r) {
    double c = r + 0.5, lo = 1e300, hi = -1e300;
    for (int i = 0; i < n; ++i) {
      const P2* a = &p[i];
      const P2* b = &p[i + 1 == n ? 0 : i + 1];
      if ((*b)[1] < (*a)[1] || ((*b)[1] == (*a)[1] && (*b)[0] < (*a)[0])) std::swap(a, b);
      if (!((*a)[1] <= c && c < (*b)[1])) continue;
      double x = (*a)[0] + ((*b)[0] - (*a)[0]) * ((c - (*a)[1]) / ((*b)[1] - (*a)[1]));
      lo = std::min(lo, x), hi = std::max(hi, x);
    }
    if (!(lo < hi)) continue;
    int a = (int)std::ceil(std::clamp(lo, 0.0, (double)out.w) - 0.5);
    int b = (int)std::ceil(std::clamp(hi, 0.0, (double)out.w) - 0.5);
    a = std::max(a, 0), b = std::min(b, out.w);
    if (a < b) out.span(r, a, b);
  }
}

// Shadow of the whole model from the point (su, sv, sh).
void project(Bits& out, const Occluders& occ, const Local& m, const double s[3], const double rect[4]) {
  const double kx = out.w / (rect[2] - rect[0]), ky = out.h / (rect[3] - rect[1]);
  const double sh = s[2];
  // Triangles lying in the screen itself cast nothing; what is level with the
  // light or above it casts nothing down here either.
  const double eps = 1e-6 * sh, top = sh * (1 - 1e-6);
  struct Q {
    double u, v, h;
  };
  for (size_t t = 0; t + 2 < occ.tri.size(); t += 3) {
    Q q[3];
    for (int k = 0; k < 3; ++k) {
      const double* p = &m.uvh[(size_t)occ.tri[t + k] * 3];
      q[k] = {p[0], p[1], p[2]};
    }
    double lo = std::min({q[0].h, q[1].h, q[2].h}), hi = std::max({q[0].h, q[1].h, q[2].h});
    if (hi <= eps || lo >= top) continue;
    Q poly[5];
    int n = 3;
    if (lo >= 0 && hi <= top) {
      std::copy(q, q + 3, poly);
    } else {
      Q tmp[5];
      auto clip = [](const Q* in, int cnt, Q* o, double level, bool above) {
        int k = 0;
        auto inside = [&](const Q& a) { return above ? a.h >= level : a.h <= level; };
        for (int i = 0; i < cnt; ++i) {
          const Q &a = in[i], &b = in[i + 1 == cnt ? 0 : i + 1];
          if (inside(a)) o[k++] = a;
          if (inside(a) != inside(b)) {
            // Always from the lower end: neighbours get the same point.
            const Q &c = a.h < b.h ? a : b, &d = a.h < b.h ? b : a;
            double f = (level - c.h) / (d.h - c.h);
            o[k++] = {c.u + (d.u - c.u) * f, c.v + (d.v - c.v) * f, level};
          }
        }
        return k;
      };
      n = clip(q, 3, tmp, 0, true);
      n = clip(tmp, n, poly, top, false);
      if (n < 3) continue;
    }
    P2 p[5];
    for (int i = 0; i < n; ++i) {
      double f = sh / (sh - poly[i].h);
      p[i] = {(s[0] + (poly[i].u - s[0]) * f - rect[0]) * kx, (s[1] + (poly[i].v - s[1]) * f - rect[1]) * ky};
    }
    fillConvex(out, p, n);
  }
}

void simplify(const std::vector<P2>& p, size_t a, size_t b, double tol, std::vector<char>& keep) {
  std::vector<std::pair<size_t, size_t>> todo{{a, b}};
  while (!todo.empty()) {
    auto [i, j] = todo.back();
    todo.pop_back();
    double dx = p[j][0] - p[i][0], dy = p[j][1] - p[i][1], l = std::hypot(dx, dy), worst = tol;
    size_t at = 0;
    for (size_t k = i + 1; k < j; ++k) {
      double ex = p[k][0] - p[i][0], ey = p[k][1] - p[i][1];
      double d = l > 1e-12 ? std::abs(ex * dy - ey * dx) / l : std::hypot(ex, ey);
      if (d > worst) worst = d, at = k;
    }
    if (!at) continue;
    keep[at] = 1;
    todo.push_back({i, at});
    todo.push_back({at, j});
  }
}

double area(const std::vector<P2>& p) {
  double a = 0;
  for (size_t i = 0; i < p.size(); ++i) {
    const P2 &u = p[i], &v = p[(i + 1) % p.size()];
    a += u[0] * v[1] - v[0] * u[1];
  }
  return a / 2;
}

bool contains(const std::vector<P2>& p, double x, double y) {
  bool in = false;
  for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++)
    if ((p[i][1] > y) != (p[j][1] > y) &&
        x < (p[j][0] - p[i][0]) * (y - p[i][1]) / (p[j][1] - p[i][1]) + p[i][0])
      in = !in;
  return in;
}

// Closed loops around the set pixels (inside on the left), through the
// middles of the pixel borders, simplified. In pixels.
std::vector<std::vector<P2>> loops(const Bits& b) {
  // Direction of the border leaving each grid corner: 0 +x, 1 +y, 2 -x, 3 -y.
  const int W = b.w + 1;
  std::vector<uint8_t> out((size_t)W * (b.h + 1), 0);
  for (int y = 0; y < b.h; ++y)
    for (int x = 0; x < b.w; ++x) {
      if ((x & 63) == 0 && b.d[(size_t)y * b.stride + (x >> 6)] == 0) {
        x += 63;
        continue;
      }
      if (!b.get(x, y)) continue;
      if (!b.get(x, y - 1)) out[(size_t)y * W + x] |= 1;
      if (!b.get(x + 1, y)) out[(size_t)y * W + x + 1] |= 2;
      if (!b.get(x, y + 1)) out[(size_t)(y + 1) * W + x + 1] |= 4;
      if (!b.get(x - 1, y)) out[(size_t)(y + 1) * W + x] |= 8;
    }
  static const int dx[4] = {1, 0, -1, 0}, dy[4] = {0, 1, 0, -1};
  std::vector<std::vector<P2>> res;
  for (int y = 0; y <= b.h; ++y)
    for (int x = 0; x < W; ++x)
      while (uint8_t have = out[(size_t)y * W + x]) {
        int d = 0;
        while (!(have >> d & 1)) ++d;
        std::vector<P2> p;
        int cx = x, cy = y;
        for (;;) {
          out[(size_t)cy * W + cx] &= ~(1 << d);
          p.push_back({cx + dx[d] * 0.5, cy + dy[d] * 0.5});
          cx += dx[d], cy += dy[d];
          if (cx == x && cy == y) break;
          uint8_t o = out[(size_t)cy * W + cx];
          // Left turn first: pixels touching by a corner stay separate.
          int nd = -1;
          for (int turn : {1, 0, 3})
            if (o >> ((d + turn) & 3) & 1) {
              nd = (d + turn) & 3;
              break;
            }
          if (nd < 0) break;
          d = nd;
        }
        if (p.size() < 4) continue;
        // Split at two far points, then Douglas-Peucker on both halves.
        size_t far = 0;
        double best = -1;
        for (size_t i = 1; i < p.size(); ++i) {
          double q = std::hypot(p[i][0] - p[0][0], p[i][1] - p[0][1]);
          if (q > best) best = q, far = i;
        }
        p.push_back(p[0]);
        std::vector<char> keep(p.size(), 0);
        keep[0] = keep[far] = 1;
        simplify(p, 0, far, 0.5, keep);
        simplify(p, far, p.size() - 1, 0.5, keep);
        std::vector<P2> s;
        for (size_t i = 0; i + 1 < p.size(); ++i)
          if (keep[i]) s.push_back(p[i]);
        if (s.size() >= 3) res.push_back(std::move(s));
      }
  return res;
}

}  // namespace

const BodyMesh* bodyOf(const Scene& sc, const Light& l) {
  if (!l.body) return nullptr;
  for (auto& b : sc.bodies)
    if (b->bodyId == l.body && !(b->flags & (BS_BODY_PREVIEW | BS_BODY_PREVIEW_CUT))) return b.get();
  return nullptr;
}

Occluders occluders(const Scene& sc, const std::vector<int64_t>& bodies) {
  Occluders o;
  std::set<int64_t> glow, only(bodies.begin(), bodies.end());
  for (auto& l : sc.lights)
    if (l->body) glow.insert(l->body);
  for (auto& b : sc.bodies) {
    if (b->flags & (BS_BODY_PREVIEW | BS_BODY_PREVIEW_CUT)) continue;
    if (glow.count(b->bodyId) || (!only.empty() && !only.count(b->bodyId))) continue;
    if (only.empty() && (b->flags & BS_BODY_SUPPORT)) continue;
    uint32_t base = (uint32_t)(o.pos.size() / 3);
    o.pos.insert(o.pos.end(), b->positions.begin(), b->positions.end());
    for (uint32_t i : b->indices) o.tri.push_back(base + i);
  }
  for (auto& l : sc.lights)
    for (float x : holderMesh(*l)) {
      if (o.pos.size() % 3 == 0) o.tri.push_back((uint32_t)(o.pos.size() / 3));
      o.pos.push_back(x);
    }
  return o;
}

void autoRect(const Occluders& occ, const std::vector<const Light*>& lights, const Frame& f, double rect[4]) {
  double lo[2] = {1e300, 1e300}, hi[2] = {-1e300, -1e300};
  for (const Light* l : lights) {
    double side = sideOf(*l, f);
    V3 d = V3(l->frame.o) - V3(f.o);
    double su = dot(d, V3(f.x)), sv = dot(d, V3(f.y)), sh = std::max(dot(d, V3(f.n)) * side, 1.0);
    // At least the lit spot under the light, at most what it lights usefully.
    double a[2] = {su - sh * 0.75, sv - sh * 0.75}, b[2] = {su + sh * 0.75, sv + sh * 0.75};
    Local m = toLocal(occ, f, side);
    for (size_t i = 0; i + 2 < m.uvh.size(); i += 3) {
      double h = std::clamp(m.uvh[i + 2], 0.0, sh * 0.9), k = sh / (sh - h);
      for (int c = 0; c < 2; ++c) {
        double s = c ? sv : su, p = s + (m.uvh[i + c] - s) * k;
        a[c] = std::min(a[c], p), b[c] = std::max(b[c], p);
      }
    }
    for (int c = 0; c < 2; ++c) {
      double s = c ? sv : su, pad = 0.08 * (b[c] - a[c]);
      lo[c] = std::min(lo[c], std::max(a[c] - pad, s - 6 * sh));
      hi[c] = std::max(hi[c], std::min(b[c] + pad, s + 6 * sh));
    }
  }
  if (!(lo[0] < hi[0])) lo[0] = lo[1] = -100, hi[0] = hi[1] = 100;
  rect[0] = lo[0], rect[1] = lo[1], rect[2] = hi[0], rect[3] = hi[1];
}

ShadowMap shadowMap(const Scene& sc, const Occluders& occ, const std::vector<const Light*>& lights, const Frame& f,
                    const double rect[4], int w, int h, int samples) {
  ShadowMap r;
  r.frame = f;
  std::copy(rect, rect + 4, r.rect);
  r.w = w, r.h = h;
  r.lux.assign((size_t)w * h, 0);
  r.open.assign((size_t)w * h, 0);
  const double du = (rect[2] - rect[0]) / w, dv = (rect[3] - rect[1]) / h;
  V3 o(f.o), x(f.x), y(f.y), n(f.n);
  constexpr int kTable = 2048;
  for (const Light* l : lights) {
    if (!l->on || l->lumens <= 0) continue;
    double side = sideOf(*l, f);
    Local m = toLocal(occ, f, side);
    auto parts = emitters(*l, samples, bodyOf(sc, *l));
    // Beam by sin(angle / 2): fine steps near the axis, where beams are narrow.
    Beam beam(l->beam);
    std::vector<float> table(kTable + 2);
    for (int i = 0; i < kTable + 2; ++i) {
      double s = std::min(1.0, (double)i / kTable);
      table[i] = (float)beam.at(1 - 2 * s * s);
    }
    struct Src {
      double p[3], n[3], power;
      bool lambert;
    };
    std::vector<Src> src;
    for (auto& e : parts) {
      V3 d = V3(e.p) - o, en(e.n);
      Src s;
      s.p[0] = dot(d, x), s.p[1] = dot(d, y), s.p[2] = dot(d, n) * side;
      s.n[0] = dot(en, x), s.n[1] = dot(en, y), s.n[2] = dot(en, n) * side;
      s.lambert = e.lambert;
      s.power = e.flux * (e.lambert ? 1 / kPi : beam.peak) * 1e6;  // mm -> m
      if (s.p[2] <= 1e-6) continue;                                // behind the screen
      if (s.lambert && s.n[2] >= 0 && std::hypot(s.n[0], s.n[1]) < 1e-9) continue;  // looks straight away
      src.push_back(s);
    }
    const int kBatch = 32;
    std::vector<Bits> bits(std::min<size_t>(kBatch, src.size()));
    for (size_t from = 0; from < src.size(); from += kBatch) {
      int cnt = (int)std::min<size_t>(kBatch, src.size() - from);
      parallelFor(cnt, [&](int i) {
        bits[i].reset(w, h);
        project(bits[i], occ, m, src[from + i].p, rect);
      });
      parallelFor((h + 15) / 16, [&](int band) {
        for (int yy = band * 16; yy < std::min(h, band * 16 + 16); ++yy) {
          float* lux = &r.lux[(size_t)yy * w];
          float* open = &r.open[(size_t)yy * w];
          for (int i = 0; i < cnt; ++i) {
            const Src& s = src[from + i];
            const uint64_t* row = &bits[i].d[(size_t)yy * bits[i].stride];
            const float ey = (float)(rect[1] + (yy + 0.5) * dv - s.p[1]), ez = (float)-s.p[2];
            const float c0 = ey * (float)s.n[1] + ez * (float)s.n[2], nx = (float)s.n[0];
            const float yz = ey * ey + ez * ez, x0 = (float)(rect[0] + 0.5 * du - s.p[0]), step = (float)du;
            const float pw = (float)(s.power * s.p[2]);
            for (int xx = 0; xx < w; ++xx) {
              float ex = x0 + step * xx, d2 = ex * ex + yz, inv = 1 / std::sqrt(d2);
              float c = (c0 + ex * nx) * inv, g;  // cosine at the emitter
              if (s.lambert) {
                g = std::max(c, 0.0f);
              } else {
                float t = std::sqrt(std::max(0.0f, (1 - c) * 0.5f)) * kTable;
                int k = std::min((int)t, kTable);
                g = table[k] + (table[k + 1] - table[k]) * (t - k);
              }
              float e = pw * g * inv * inv * inv;
              open[xx] += e;
              if (!(row[xx >> 6] >> (xx & 63) & 1)) lux[xx] += e;
            }
          }
        }
      });
    }
  }
  return r;
}

std::vector<Region> shadowOutline(const Occluders& occ, const Light& l, const Frame& f, const double rect[4], int pixels,
                                  double* tolerance) {
  std::vector<Region> out;
  double U = rect[2] - rect[0], V = rect[3] - rect[1], px = std::max(U, V) / pixels;
  int w = std::max(1, (int)std::ceil(U / px - 1e-9)), h = std::max(1, (int)std::ceil(V / px - 1e-9));
  double r[4] = {rect[0], rect[1], rect[0] + w * px, rect[1] + h * px};
  if (tolerance) *tolerance = 1.5 * px;
  double side = sideOf(l, f);
  V3 d = V3(l.frame.o) - V3(f.o);
  double s[3] = {dot(d, V3(f.x)), dot(d, V3(f.y)), dot(d, V3(f.n)) * side};
  if (s[2] <= 1e-6) return out;
  Bits b;
  b.reset(w, h);
  project(b, occ, toLocal(occ, f, side), s, r);
  std::vector<std::vector<P2>> holes;
  for (auto& p : loops(b)) {
    double a = area(p);
    // Below two pixels it is noise of the raster, not a shape.
    if (std::abs(a) < 2) continue;
    if (a > 0) out.push_back({std::move(p), {}});
    else holes.push_back(std::move(p));
  }
  std::vector<double> size;
  for (auto& q : out) size.push_back(area(q.outer));
  for (auto& q : holes) {
    int best = -1;
    // A point just outside the shadow, i.e. inside the hole's border.
    double hx = (q[0][0] + q[1][0]) / 2, hy = (q[0][1] + q[1][1]) / 2;
    for (int i = 0; i < (int)out.size(); ++i)
      if (size[i] > -area(q) && contains(out[i].outer, hx, hy) && (best < 0 || size[i] < size[best])) best = i;
    if (best >= 0) out[best].holes.push_back(std::move(q));
  }
  auto mm = [&](std::vector<P2>& p) {
    for (auto& c : p) c = {r[0] + c[0] * px, r[1] + c[1] * px};
  };
  for (auto& q : out) {
    mm(q.outer);
    for (auto& g : q.holes) mm(g);
  }
  return out;
}

}  // namespace bs::light
