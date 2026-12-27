// Profile detection: builds a planar arrangement of the non-construction
// curves (split at all intersections) and extracts closed regions with holes.
// Each region gets a stable name made of its bounding curves and sides.
#include <algorithm>
#include <cmath>
#include <functional>
#include <map>
#include <numeric>
#include <set>
#include <unordered_map>

#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = 2 * kPi;

struct Curve {
  int64_t id;
  bool external = false;
  bool isLine;
  double x1, y1, x2, y2;  // line
  double cx, cy, r;       // circle/arc
  bool full;              // circle
  double a0, a1;          // arc (a1 > a0)
  std::vector<double> params;
  const Entity* ent = nullptr;  // ellipse / elliptic arc / spline: evaluated through `ev`
  bool sampled = false;
  double u0 = 0, u1 = 0;        // sampled: parameter range
  std::vector<std::array<double, 2>> P;  // spline poles
  std::vector<double> U;                 // spline flat knots
};

double normA(double a) {
  a = std::fmod(a, kTwoPi);
  if (a < 0) a += kTwoPi;
  return a;
}

struct Seg {
  int curve;      // index into curves
  double p0, p1;  // params (line t / angle; for arcs p1 > p0)
  int v0, v1;     // vertices
};

struct HalfEdge {
  int seg;
  bool fwd;
  int from, to;
  double angle, angle2;  // sort keys at `from`
  int twin;
  int next = -1;
  bool used = false;
};

}  // namespace

// Box of a circle, or of the drawn part of it.
static std::array<double, 4> arcBox(const Curve& c) {
  if (c.full) return {c.cx - c.r, c.cy - c.r, c.cx + c.r, c.cy + c.r};
  std::array<double, 4> b{1e300, 1e300, -1e300, -1e300};
  auto at = [&](double a) {
    const double x = c.cx + c.r * std::cos(a), y = c.cy + c.r * std::sin(a);
    b[0] = std::min(b[0], x), b[1] = std::min(b[1], y), b[2] = std::max(b[2], x), b[3] = std::max(b[3], y);
  };
  at(c.a0), at(c.a1);
  for (double q = std::ceil(c.a0 / (kPi / 2)) * (kPi / 2); q < c.a1; q += kPi / 2) at(q);
  return b;
}

std::vector<Region> Sketch::regions() const {
  std::vector<Curve> curves;
  double minx = 1e300, miny = 1e300, maxx = -1e300, maxy = -1e300;
  auto grow = [&](double x, double y) {
    minx = std::min(minx, x);
    miny = std::min(miny, y);
    maxx = std::max(maxx, x);
    maxy = std::max(maxy, y);
  };
  for (auto& [id, e] : ents_) {
    // Solid projections (0.29) bound regions like ordinary curves; dashed ones and the axes do not.
    if (e.construction || e.type == Point || (e.external && (e.passive || id < 0 || e.source.empty()))) continue;
    Curve c{};
    c.id = id;
    c.external = e.external;
    if (e.type == Ellipse || e.type == EllipseArc || e.type == Spline) {
      c.sampled = true;
      c.isLine = false;
      c.ent = &e;
      if (e.type == Spline) {
        for (int64_t p : e.poles) {
          double x, y;
          pointXY(p, &x, &y);
          c.P.push_back({x, y});
        }
        c.U = flatKnots(e);
        if (c.P.size() < 2 || c.U.size() != c.P.size() + e.degree + 1) continue;
        c.u0 = c.U[e.degree];
        c.u1 = c.U[c.P.size()];
      } else {
        pointXY(e.pts[0], &c.cx, &c.cy);
        if (e.r < 1e-9 || e.r2 < 1e-9) continue;
        c.full = e.type == Ellipse;
        c.u0 = c.full ? 0 : e.a0;
        c.u1 = c.full ? kTwoPi : e.a1;
        if (c.u1 <= c.u0) c.u1 += kTwoPi;
      }
      for (auto& p : sampleCurve(*this, e, 8)) grow(p[0], p[1]);
      curves.push_back(c);
      continue;
    }
    if (e.type == Line) {
      c.isLine = true;
      pointXY(e.pts[0], &c.x1, &c.y1);
      pointXY(e.pts[1], &c.x2, &c.y2);
      if (std::hypot(c.x2 - c.x1, c.y2 - c.y1) < 1e-9) continue;
      grow(c.x1, c.y1);
      grow(c.x2, c.y2);
    } else {
      c.isLine = false;
      pointXY(e.pts[0], &c.cx, &c.cy);
      c.r = e.r;
      if (c.r < 1e-9) continue;
      c.full = e.type == Circle;
      c.a0 = e.a0;
      c.a1 = e.a1;
      if (c.a1 <= c.a0) c.a1 += kTwoPi;
      // Only what is drawn: a nearly straight arc belongs to a circle of a hundred metres, and
      // all tolerances below follow from this size.
      const auto b = arcBox(c);
      grow(b[0], b[1]);
      grow(b[2], b[3]);
    }
    curves.push_back(c);
  }
  if (curves.empty()) return {};
  const double diag = std::max(1.0, std::hypot(maxx - minx, maxy - miny));
  const double tol = 1e-7 * diag;

  // Param of a point on a curve (angle for circles: in [a0, a0+2pi)).
  auto paramOf = [&](const Curve& c, double x, double y) {
    if (c.isLine) {
      double dx = c.x2 - c.x1, dy = c.y2 - c.y1;
      return ((x - c.x1) * dx + (y - c.y1) * dy) / (dx * dx + dy * dy);
    }
    double a = std::atan2(y - c.cy, x - c.cx);
    if (c.full) return normA(a);
    double t = normA(a - c.a0);
    // close to the end of a full turn and the arc end -> keep near a1 side
    return c.a0 + t;
  };
  auto onCurve = [&](const Curve& c, double x, double y) {
    if (c.isLine) {
      double t = paramOf(c, x, y);
      double len = std::hypot(c.x2 - c.x1, c.y2 - c.y1);
      return t >= -tol / len && t <= 1 + tol / len;
    }
    if (c.full) return true;
    double t = normA(std::atan2(y - c.cy, x - c.cx) - c.a0);
    double span = c.a1 - c.a0;
    double angTol = tol / c.r;
    return t <= span + angTol || t >= kTwoPi - angTol;
  };
  auto addPoint = [&](Curve& c, double x, double y) {
    if (!onCurve(c, x, y)) return;
    double p = paramOf(c, x, y);
    if (c.isLine) p = std::clamp(p, 0.0, 1.0);
    else if (!c.full) {
      double angTol = tol / c.r;
      if (p > c.a1 && p - c.a1 < kTwoPi - (c.a1 - c.a0)) {
        // beyond end: snap to whichever end is closer
        p = (p - c.a1 < c.a0 + kTwoPi - p) ? c.a1 : c.a0;
      }
      (void)angTol;
    }
    c.params.push_back(p);
  };

  // Endpoints.
  for (auto& c : curves) {
    if (c.isLine) {
      c.params.push_back(0);
      c.params.push_back(1);
    } else if (c.sampled) {
      if (!c.full) {
        c.params.push_back(c.u0);
        c.params.push_back(c.u1);
      }
    } else if (!c.full) {
      c.params.push_back(c.a0);
      c.params.push_back(c.a1);
    }
  }
  // Evaluation in each curve's own parameter (line t, arc/circle angle, ellipse angle, spline u).
  auto evalAny = [&](const Curve& c, double p, double* x, double* y) {
    if (c.isLine && !c.sampled) {
      *x = c.x1 + p * (c.x2 - c.x1);
      *y = c.y1 + p * (c.y2 - c.y1);
    } else if (!c.sampled) {
      *x = c.cx + c.r * std::cos(p);
      *y = c.cy + c.r * std::sin(p);
    } else if (c.ent->type == Spline) {
      splineEval(c.P, c.ent->weights, c.U, c.ent->degree, std::clamp(p, c.u0, c.u1), x, y);
    } else {
      double cr = std::cos(c.ent->rot), sr = std::sin(c.ent->rot), ct = std::cos(p), st = std::sin(p);
      *x = c.cx + c.ent->r * ct * cr - c.ent->r2 * st * sr;
      *y = c.cy + c.ent->r * ct * sr + c.ent->r2 * st * cr;
    }
  };
  // Parameter range and samples of any curve (for the numeric intersections).
  auto rangeOf = [&](const Curve& c, double* p0, double* p1) {
    if (c.isLine && !c.sampled) *p0 = 0, *p1 = 1;
    else if (c.sampled) *p0 = c.u0, *p1 = c.u1;
    else if (c.full) *p0 = 0, *p1 = kTwoPi;
    else *p0 = c.a0, *p1 = c.a1;
  };
  // Two points closer than this are one vertex.
  const double vtol = tol * 10;
  std::map<const Curve*, std::vector<std::array<double, 2>>> polyOf;
  // Nearest point of a curve: its parameter (kept within the curve) and the distance to it.
  auto footOn = [&](const Curve& c, double x, double y, double* dist) {
    double p;
    if (c.isLine && !c.sampled) {
      p = std::clamp(paramOf(c, x, y), 0.0, 1.0);
    } else if (!c.sampled) {
      p = paramOf(c, x, y);
      if (!c.full && p > c.a1) p = (p - c.a1 < c.a0 + kTwoPi - p) ? c.a1 : c.a0;
    } else {
      const int n = 256;
      auto& poly = polyOf[&c];
      if (poly.empty())
        for (int k = 0; k <= n; ++k) {
          double px, py;
          evalAny(c, c.u0 + (c.u1 - c.u0) * k / n, &px, &py);
          poly.push_back({px, py});
        }
      int bk = 0;
      double bd = 1e300;
      for (int k = 0; k <= n; ++k) {
        double d = std::hypot(poly[k][0] - x, poly[k][1] - y);
        if (d < bd) bd = d, bk = k;
      }
      double lo = c.u0 + (c.u1 - c.u0) * std::max(0, bk - 1) / n, hi = c.u0 + (c.u1 - c.u0) * std::min(n, bk + 1) / n;
      auto d2 = [&](double u) {
        double px, py;
        evalAny(c, u, &px, &py);
        return (px - x) * (px - x) + (py - y) * (py - y);
      };
      for (int it = 0; it < 80; ++it) {  // the minimum is bracketed: ternary search
        double m1 = lo + (hi - lo) / 3, m2 = hi - (hi - lo) / 3;
        if (d2(m1) < d2(m2)) hi = m2;
        else lo = m1;
      }
      p = (lo + hi) / 2;
      for (double e : {c.u0, c.u1})
        if (d2(e) <= d2(p)) p = e;
    }
    double qx, qy;
    evalAny(c, p, &qx, &qy);
    *dist = std::hypot(qx - x, qy - y);
    return p;
  };
  // Curve ends lying on the other curve of the pair being intersected: (x, y).
  std::vector<std::array<double, 2>> joints;
  // A crossing next to a joint with the curves running together in between is the same
  // meeting seen through rounding (tangent arc, overlapping lines): not another vertex.
  auto blurred = [&](const Curve& A, double pA, const Curve& B) {
    double x, y;
    evalAny(A, pA, &x, &y);
    for (auto& j : joints) {
      if (std::hypot(j[0] - x, j[1] - y) < vtol) return true;
      double dj, da, db;
      double qA = footOn(A, j[0], j[1], &dj), mx, my;
      double mid = (qA + pA) / 2;
      if (A.full && std::abs(qA - pA) > (A.sampled ? (A.u1 - A.u0) / 2 : kPi)) mid += A.sampled ? (A.u1 - A.u0) / 2 : kPi;
      evalAny(A, mid, &mx, &my);
      footOn(A, mx, my, &da);
      footOn(B, mx, my, &db);
      if (std::max(da, db) < vtol) return true;
    }
    return false;
  };
  auto numericHits = [&](Curve& A, Curve& B) {
    double a0, a1, b0, b1;
    rangeOf(A, &a0, &a1);
    rangeOf(B, &b0, &b1);
    int na = (A.isLine && !A.sampled) ? 1 : 256, nb = (B.isLine && !B.sampled) ? 1 : 256;
    std::vector<std::array<double, 2>> pa(na + 1), pb(nb + 1);
    for (int k = 0; k <= na; ++k) evalAny(A, a0 + (a1 - a0) * k / na, &pa[k][0], &pa[k][1]);
    for (int k = 0; k <= nb; ++k) evalAny(B, b0 + (b1 - b0) * k / nb, &pb[k][0], &pb[k][1]);
    std::vector<std::array<double, 2>> found;  // (pA, pB)
    const bool self = &A == &B;
    for (int i = 0; i < na; ++i) {
      double ax = pa[i][0], ay = pa[i][1], rx = pa[i + 1][0] - ax, ry = pa[i + 1][1] - ay;
      double lminx = std::min(ax, pa[i + 1][0]) - tol * 10, lmaxx = std::max(ax, pa[i + 1][0]) + tol * 10;
      double lminy = std::min(ay, pa[i + 1][1]) - tol * 10, lmaxy = std::max(ay, pa[i + 1][1]) + tol * 10;
      for (int j = self ? i + 2 : 0; j < nb; ++j) {
        double bx = pb[j][0], by = pb[j][1], sx = pb[j + 1][0] - bx, sy = pb[j + 1][1] - by;
        if (std::max(bx, pb[j + 1][0]) < lminx || std::min(bx, pb[j + 1][0]) > lmaxx ||
            std::max(by, pb[j + 1][1]) < lminy || std::min(by, pb[j + 1][1]) > lmaxy)
          continue;
        double den = rx * sy - ry * sx;
        double t, u;
        if (std::abs(den) < 1e-18) continue;
        t = ((bx - ax) * sy - (by - ay) * sx) / den;
        u = ((bx - ax) * ry - (by - ay) * rx) / den;
        double et = tol * 10 / std::max(std::hypot(rx, ry), 1e-12), eu = tol * 10 / std::max(std::hypot(sx, sy), 1e-12);
        if (t < -et || t > 1 + et || u < -eu || u > 1 + eu) continue;
        // Newton refinement on A(s) - B(v) = 0.
        double s = a0 + (a1 - a0) * (i + std::clamp(t, 0.0, 1.0)) / na;
        double v = b0 + (b1 - b0) * (j + std::clamp(u, 0.0, 1.0)) / nb;
        for (int it = 0; it < 30; ++it) {
          double xa, ya, xb, yb, xa2, ya2, xb2, yb2;
          double hs = (a1 - a0) * 1e-7, hv = (b1 - b0) * 1e-7;
          evalAny(A, s, &xa, &ya);
          evalAny(B, v, &xb, &yb);
          evalAny(A, s + hs, &xa2, &ya2);
          evalAny(B, v + hv, &xb2, &yb2);
          double fx = xa - xb, fy = ya - yb;
          if (std::hypot(fx, fy) < tol * 1e-3) break;
          double j11 = (xa2 - xa) / hs, j21 = (ya2 - ya) / hs, j12 = -(xb2 - xb) / hv, j22 = -(yb2 - yb) / hv;
          double d = j11 * j22 - j12 * j21;
          if (std::abs(d) < 1e-300) break;
          double ds = (fx * j22 - fy * j12) / d, dv = (j11 * fy - j21 * fx) / d;
          s -= ds, v -= dv;
        }
        double xa, ya, xb, yb;
        evalAny(A, s, &xa, &ya);
        evalAny(B, v, &xb, &yb);
        if (std::hypot(xa - xb, ya - yb) > tol * 10) continue;
        auto inR = [](double p, double lo, double hi, double e) { return p >= lo - e && p <= hi + e; };
        if (!inR(s, a0, a1, (a1 - a0) * 1e-9) || !inR(v, b0, b1, (b1 - b0) * 1e-9)) continue;
        s = std::clamp(s, a0, a1), v = std::clamp(v, b0, b1);
        if (self && std::abs(s - v) < (a1 - a0) * 1e-3) continue;             // Newton slid onto one point
        if (self && s <= a0 && v >= b1) continue;                             // the curve closes on itself
        if (!self && blurred(A, s, B)) continue;
        bool dup = false;
        for (auto& f : found) dup |= std::abs(f[0] - s) < (a1 - a0) * 1e-9;
        if (!dup) found.push_back({s, v});
      }
    }
    for (auto& f : found) {
      double pA = f[0], pB = f[1];
      if (A.full && !A.sampled) pA = normA(pA);
      if (B.full && !B.sampled) pB = normA(pB);
      A.params.push_back(pA);
      B.params.push_back(pB);
    }
  };

  // Intersections: only pairs whose boxes overlap (sweep along x).
  std::vector<std::array<double, 4>> box(curves.size());
  for (size_t i = 0; i < curves.size(); ++i) {
    const Curve& c = curves[i];
    double m = tol * 20;
    if (c.isLine && !c.sampled) {
      box[i] = {std::min(c.x1, c.x2) - m, std::min(c.y1, c.y2) - m, std::max(c.x1, c.x2) + m, std::max(c.y1, c.y2) + m};
    } else if (!c.sampled) {
      const auto b = arcBox(c);
      box[i] = {b[0] - m, b[1] - m, b[2] + m, b[3] + m};
    } else {
      std::array<double, 4> b{1e300, 1e300, -1e300, -1e300};
      for (auto& q : sampleCurve(*this, *c.ent, 16)) {
        b[0] = std::min(b[0], q[0]), b[1] = std::min(b[1], q[1]);
        b[2] = std::max(b[2], q[0]), b[3] = std::max(b[3], q[1]);
      }
      double pad = 0.05 * std::hypot(b[2] - b[0], b[3] - b[1]) + m;  // sampling may cut bulges
      box[i] = {b[0] - pad, b[1] - pad, b[2] + pad, b[3] + pad};
    }
  }
  std::vector<int> order(curves.size());
  std::iota(order.begin(), order.end(), 0);
  std::sort(order.begin(), order.end(), [&](int a, int b) { return box[a][0] < box[b][0]; });
  std::vector<std::pair<int, int>> pairs;
  for (size_t oi = 0; oi < order.size(); ++oi)
    for (size_t oj = oi + 1; oj < order.size() && box[order[oj]][0] <= box[order[oi]][2]; ++oj) {
      int a = order[oi], b = order[oj];
      if (box[a][1] > box[b][3] || box[b][1] > box[a][3]) continue;
      pairs.push_back({std::min(a, b), std::max(a, b)});
    }
  std::sort(pairs.begin(), pairs.end());  // same order as before: stable vertex numbering
  for (auto [pi, pj] : pairs) {
    {
      Curve& A = curves[pi];
      Curve& B = curves[pj];
      // Ends on the other curve (T-joints, shared corners, overlaps) split it exactly there.
      joints.clear();
      auto endsOn = [&](const Curve& from, Curve& on) {
        double p0, p1;
        if (from.full) return;
        rangeOf(from, &p0, &p1);
        for (double p : {p0, p1}) {
          double x, y, d;
          evalAny(from, p, &x, &y);
          double q = footOn(on, x, y, &d);
          if (d >= vtol) continue;
          on.params.push_back(on.full && !on.sampled ? normA(q) : q);
          joints.push_back({x, y});
        }
      };
      endsOn(A, B);
      endsOn(B, A);
      if (A.sampled || B.sampled) {
        numericHits(A, B);
        continue;
      }
      std::vector<std::array<double, 2>> pts;
      if (A.isLine && B.isLine) {
        double rx = A.x2 - A.x1, ry = A.y2 - A.y1, sx = B.x2 - B.x1, sy = B.y2 - B.y1;
        double den = rx * sy - ry * sx;
        if (std::abs(den) > 1e-14 * std::hypot(rx, ry) * std::hypot(sx, sy)) {
          double t = ((B.x1 - A.x1) * sy - (B.y1 - A.y1) * sx) / den;
          pts.push_back({A.x1 + t * rx, A.y1 + t * ry});
        }  // else parallel: an overlap is split at the ends (endsOn)
      } else if (A.isLine != B.isLine) {
        Curve& L = A.isLine ? A : B;
        Curve& C = A.isLine ? B : A;
        double dx = L.x2 - L.x1, dy = L.y2 - L.y1;
        double fx = L.x1 - C.cx, fy = L.y1 - C.cy;
        double a = dx * dx + dy * dy, b = 2 * (fx * dx + fy * dy), cc = fx * fx + fy * fy - C.r * C.r;
        double disc = b * b - 4 * a * cc;
        double len = std::sqrt(a);
        // tangency tolerance: distance from center to line vs r
        double dist = std::abs(dx * fy - dy * fx) / len;
        if (std::abs(dist - C.r) < tol) {
          double t = -b / (2 * a);
          pts.push_back({L.x1 + t * dx, L.y1 + t * dy});
        } else if (disc > 0) {
          double sq = std::sqrt(disc);
          for (double t : {(-b - sq) / (2 * a), (-b + sq) / (2 * a)}) pts.push_back({L.x1 + t * dx, L.y1 + t * dy});
        }
      } else {
        double dx = B.cx - A.cx, dy = B.cy - A.cy, d = std::hypot(dx, dy);
        // One circle drawn twice (or two arcs of it): split at the ends only.
        bool same = d < vtol && std::abs(A.r - B.r) < vtol;
        if (!same && d > 1e-12 && d <= A.r + B.r + tol && d >= std::abs(A.r - B.r) - tol) {
          double a = (A.r * A.r - B.r * B.r + d * d) / (2 * d);
          double h2 = A.r * A.r - a * a;
          double h = h2 > 0 ? std::sqrt(h2) : 0;
          double mx = A.cx + a * dx / d, my = A.cy + a * dy / d;
          if (h < tol) {
            pts.push_back({mx, my});
          } else {
            pts.push_back({mx + h * dy / d, my - h * dx / d});
            pts.push_back({mx - h * dy / d, my + h * dx / d});
          }
        }
      }
      for (auto& p : pts) {
        if (onCurve(A, p[0], p[1]) && onCurve(B, p[0], p[1]) &&
            (joints.empty() || !blurred(A, paramOf(A, p[0], p[1]), B))) {
          addPoint(A, p[0], p[1]);
          addPoint(B, p[0], p[1]);
        }
      }
    }
  }

  for (auto& c : curves)
    if (c.sampled && !c.full) joints.clear(), numericHits(c, c);  // a spline crossing itself

  // Vertices.
  std::vector<std::array<double, 2>> verts;
  // Spatial hash, cells of the merge distance: a match is in the 3x3 neighbourhood.
  const double cell = tol * 10;
  std::unordered_map<int64_t, std::vector<int>> grid;
  auto key = [](int64_t i, int64_t j) { return (i * 73856093) ^ (j * 19349663); };
  auto vertexAt = [&](double x, double y) {
    int64_t ci = (int64_t)std::floor(x / cell), cj = (int64_t)std::floor(y / cell);
    int bestK = -1;
    for (int64_t di = -1; di <= 1; ++di)
      for (int64_t dj = -1; dj <= 1; ++dj) {
        auto it = grid.find(key(ci + di, cj + dj));
        if (it == grid.end()) continue;
        for (int k : it->second)
          if (std::hypot(verts[k][0] - x, verts[k][1] - y) < tol * 10 && (bestK < 0 || k < bestK)) bestK = k;
      }
    if (bestK >= 0) return bestK;
    verts.push_back({x, y});
    grid[key(ci, cj)].push_back((int)verts.size() - 1);
    return (int)verts.size() - 1;
  };
  auto evalCurve = evalAny;

  std::vector<Seg> segs;
  for (int ci = 0; ci < (int)curves.size(); ++ci) {
    Curve& c = curves[ci];
    auto& ps = c.params;
    std::sort(ps.begin(), ps.end());
    // dedupe by position
    std::vector<double> u;
    for (double p : ps) {
      double x, y, ux, uy;
      evalCurve(c, p, &x, &y);
      if (!u.empty()) {
        evalCurve(c, u.back(), &ux, &uy);
        if (std::hypot(x - ux, y - uy) < tol * 10) {
          // Same place, but a whole loop may lie between (a closed spline, an arc of 360 degrees).
          evalCurve(c, (p + u.back()) / 2, &ux, &uy);
          if (c.isLine || std::hypot(x - ux, y - uy) < tol * 20) continue;
          u.push_back((p + u.back()) / 2);
        }
      }
      u.push_back(p);
    }
    if (c.full) {
      if (u.size() >= 2) {
        double x0, y0, x1, y1;
        evalCurve(c, u.front(), &x0, &y0);
        evalCurve(c, u.back(), &x1, &y1);
        if (std::hypot(x0 - x1, y0 - y1) < tol * 10) u.pop_back();
      }
      if (u.size() < 2) {
        double base = u.empty() ? 0 : u[0];
        u = {base, base + kPi};
      }
      for (size_t k = 0; k < u.size(); ++k) {
        double p0 = u[k], p1 = k + 1 < u.size() ? u[k + 1] : u[0] + kTwoPi;
        double x0, y0, x1, y1;
        evalCurve(c, p0, &x0, &y0);
        evalCurve(c, p1, &x1, &y1);
        segs.push_back({ci, p0, p1, vertexAt(x0, y0), vertexAt(x1, y1)});
      }
    } else {
      for (size_t k = 0; k + 1 < u.size(); ++k) {
        double x0, y0, x1, y1;
        evalCurve(c, u[k], &x0, &y0);
        evalCurve(c, u[k + 1], &x1, &y1);
        int v0 = vertexAt(x0, y0), v1 = vertexAt(x1, y1);
        if (v0 == v1 && c.isLine) continue;
        segs.push_back({ci, u[k], u[k + 1], v0, v1});
      }
    }
  }
  // The same edge drawn twice (rectangles side by side, a line traced over another one) is
  // one edge of the arrangement. The oldest curve of the sketch keeps it, so names are stable.
  {
    std::map<std::pair<int, int>, std::vector<int>> byEnds;
    std::vector<char> dead(segs.size(), 0);
    auto better = [&](int a, int b) {
      const Curve &A = curves[segs[a].curve], &B = curves[segs[b].curve];
      return A.external != B.external ? !A.external : A.id < B.id;
    };
    for (int i = 0; i < (int)segs.size(); ++i) {
      auto& same = byEnds[std::minmax(segs[i].v0, segs[i].v1)];
      for (int& j : same) {
        const Curve &A = curves[segs[i].curve], &B = curves[segs[j].curve];
        if (segs[i].curve == segs[j].curve) continue;
        if (!(A.isLine && B.isLine)) {
          // Compare a few inner points of A with the piece of B between the same ends.
          bool eq = true;
          for (double t : {0.25, 0.5, 0.75}) {
            double x, y, d;
            evalCurve(A, segs[i].p0 + (segs[i].p1 - segs[i].p0) * t, &x, &y);
            double q = footOn(B, x, y, &d);
            double lo = segs[j].p0, hi = segs[j].p1, turn = B.sampled ? B.u1 - B.u0 : kTwoPi;
            bool in = q >= lo && q <= hi;
            if (B.full) in = in || (q + turn >= lo && q + turn <= hi) || (q - turn >= lo && q - turn <= hi);
            if (d > vtol || !in) eq = false;
          }
          if (!eq) continue;
        }
        if (better(i, j)) dead[j] = 1, j = i;
        else dead[i] = 1;
        break;
      }
      if (!dead[i] && std::find(same.begin(), same.end(), i) == same.end()) same.push_back(i);
    }
    std::vector<Seg> keep;
    for (size_t i = 0; i < segs.size(); ++i)
      if (!dead[i]) keep.push_back(segs[i]);
    segs = std::move(keep);
  }
  if (segs.empty()) return {};

  // Half-edges. Edges with the same face on both sides (loose ends, a line joining an
  // inner contour to the outer one) bound nothing: they are dropped and the rest walked again.
  std::vector<HalfEdge> hes;
  auto tangentAngle = [&](const Seg& s, bool fwd) {
    const Curve& c = curves[s.curve];
    double p = fwd ? s.p0 : s.p1, tx, ty;
    if (c.sampled) {
      double h = (s.p1 - s.p0) * 1e-6, ax, ay, bx, by;
      double pp = fwd ? s.p0 : s.p1 - h;
      evalCurve(c, pp, &ax, &ay);
      evalCurve(c, pp + h, &bx, &by);
      tx = bx - ax, ty = by - ay;
    } else if (c.isLine) {
      tx = c.x2 - c.x1, ty = c.y2 - c.y1;
    } else {
      tx = -std::sin(p), ty = std::cos(p);
    }
    double a = normA(fwd ? std::atan2(ty, tx) : std::atan2(-ty, -tx));
    return kTwoPi - a < 1e-6 ? a - kTwoPi : a;  // 0 and 2pi are one direction
  };
  // Direction from the start of a half-edge to its point `dist` away (chord).
  auto chordAngle = [&](const HalfEdge& h, double dist) {
    const Seg& s = segs[h.seg];
    const Curve& c = curves[s.curve];
    double fx, fy, x, y, lo = 0, hi = 0.5;
    double p = h.fwd ? s.p0 : s.p1, dp = (s.p1 - s.p0) * (h.fwd ? 1 : -1);
    evalCurve(c, p, &fx, &fy);
    for (int it = 0; it < 50; ++it) {
      double m = (lo + hi) / 2;
      evalCurve(c, p + dp * m, &x, &y);
      if (std::hypot(x - fx, y - fy) < dist) lo = m;
      else hi = m;
    }
    evalCurve(c, p + dp * hi, &x, &y);
    return std::atan2(y - fy, x - fx);
  };
  auto reach = [&](const HalfEdge& h) {  // how far the first half of the edge gets from its start
    const Seg& s = segs[h.seg];
    double fx, fy, x, y;
    evalCurve(curves[s.curve], h.fwd ? s.p0 : s.p1, &fx, &fy);
    evalCurve(curves[s.curve], (s.p0 + s.p1) / 2, &x, &y);
    return std::hypot(x - fx, y - fy);
  };
  for (int pass = 0;; ++pass) {
    hes.clear();
    for (int si = 0; si < (int)segs.size(); ++si) {
      HalfEdge f{}, b{};
      f.seg = b.seg = si;
      f.fwd = true;
      b.fwd = false;
      f.from = segs[si].v0;
      f.to = segs[si].v1;
      b.from = segs[si].v1;
      b.to = segs[si].v0;
      f.angle = tangentAngle(segs[si], true);
      b.angle = tangentAngle(segs[si], false);
      int fi = (int)hes.size();
      f.twin = fi + 1;
      b.twin = fi;
      hes.push_back(f);
      hes.push_back(b);
    }
    std::vector<std::vector<int>> out(verts.size());
    for (int h = 0; h < (int)hes.size(); ++h) out[hes[h].from].push_back(h);
    for (auto& lst : out) {
      std::sort(lst.begin(), lst.end(), [&](int a, int b) { return hes[a].angle < hes[b].angle; });
      // Same tangent (touching curves): order by where each one is at the same distance from
      // the vertex, measured from the common tangent.
      for (size_t i = 0; i < lst.size();) {
        size_t j = i + 1;
        while (j < lst.size() && hes[lst[j]].angle - hes[lst[j - 1]].angle < 1e-6) ++j;
        if (j - i > 1) {
          double r = 1e300, ref = hes[lst[i]].angle;
          for (size_t k = i; k < j; ++k) r = std::min(r, reach(hes[lst[k]]));
          for (size_t k = i; k < j; ++k)
            hes[lst[k]].angle2 = std::remainder(chordAngle(hes[lst[k]], r * 0.5) - ref, kTwoPi);
          std::sort(lst.begin() + i, lst.begin() + j, [&](int a, int b) { return hes[a].angle2 < hes[b].angle2; });
        }
        i = j;
      }
    }
    for (auto& lst : out)
      for (int i = 0, n = (int)lst.size(); i < n; ++i) hes[hes[lst[i]].twin].next = lst[(i - 1 + n) % n];
    // Face of every half-edge; an edge between a face and itself goes.
    std::vector<int> face(hes.size(), -1);
    for (int h0 = 0; h0 < (int)hes.size(); ++h0)
      for (int h = h0; face[h] < 0; h = hes[h].next) face[h] = h0;
    std::vector<Seg> keep;
    for (int si = 0; si < (int)segs.size(); ++si)
      if (face[2 * si] != face[2 * si + 1]) keep.push_back(segs[si]);
    if (keep.size() == segs.size() || pass > 8) break;
    segs = std::move(keep);
    if (segs.empty()) return {};
  }

  // Tessellation of a half-edge (without its last point).
  auto tess = [&](int h, std::vector<std::array<double, 2>>& poly) {
    const HalfEdge& he = hes[h];
    const Seg& s = segs[he.seg];
    const Curve& c = curves[s.curve];
    int n = 1;
    if (c.sampled) n = std::max(4, (int)std::ceil((s.p1 - s.p0) / (c.u1 - c.u0) * 96));
    else if (!c.isLine) n = std::max(2, (int)std::ceil((s.p1 - s.p0) / (kPi / 36)));
    for (int k = 0; k < n; ++k) {
      double t = (double)k / n;
      double p = he.fwd ? s.p0 + (s.p1 - s.p0) * t : s.p1 - (s.p1 - s.p0) * t;
      double x, y;
      evalCurve(c, p, &x, &y);
      poly.push_back({x, y});
    }
  };
  // Exact signed area: shoelace over vertices + circular segments of arcs.
  auto exactArea = [&](const std::vector<int>& loop) {
    double a = 0;
    for (int h : loop) {
      const HalfEdge& he = hes[h];
      auto& u = verts[he.from];
      auto& v = verts[he.to];
      a += (u[0] * v[1] - v[0] * u[1]) / 2;
      const Seg& s = segs[he.seg];
      const Curve& c = curves[s.curve];
      if (c.sampled) {  // area between the chord and the curve, numerically
        const int n = 256;
        double acc = 0, px, py, qx, qy;
        evalCurve(c, s.p0, &px, &py);
        double sx = px, sy = py;
        for (int k = 1; k <= n; ++k) {
          evalCurve(c, s.p0 + (s.p1 - s.p0) * k / n, &qx, &qy);
          acc += (px * qy - qx * py) / 2;
          px = qx, py = qy;
        }
        acc -= (sx * py - px * sy) / 2;
        a += he.fwd ? acc : -acc;
      } else if (!c.isLine) {
        double th = s.p1 - s.p0;
        double seg = c.r * c.r / 2 * (th - std::sin(th));
        a += he.fwd ? seg : -seg;
      }
    }
    return a;
  };
  struct Face {
    std::vector<int> hes;
    std::vector<std::array<double, 2>> poly;
    double area;
    int comp;
  };
  // Connected components of vertices.
  std::vector<int> comp(verts.size());
  std::iota(comp.begin(), comp.end(), 0);
  std::function<int(int)> findc = [&](int v) { return comp[v] == v ? v : comp[v] = findc(comp[v]); };
  for (auto& s : segs) comp[findc(s.v0)] = findc(s.v1);

  std::vector<Face> faces;
  for (int h0 = 0; h0 < (int)hes.size(); ++h0) {
    if (hes[h0].used) continue;
    Face f;
    int h = h0;
    int guard = 0;
    while (!hes[h].used && guard++ < (int)hes.size() + 1) {
      hes[h].used = true;
      f.hes.push_back(h);
      h = hes[h].next;
    }
    if (f.hes.empty()) continue;
    for (int e : f.hes) tess(e, f.poly);
    f.area = exactArea(f.hes);
    f.comp = findc(hes[f.hes[0]].from);
    faces.push_back(std::move(f));
  }

  auto pointInPoly = [](const std::vector<std::array<double, 2>>& p, double x, double y) {
    bool in = false;
    for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++) {
      if (((p[i][1] > y) != (p[j][1] > y)) &&
          (x < (p[j][0] - p[i][0]) * (y - p[i][1]) / (p[j][1] - p[i][1]) + p[i][0]))
        in = !in;
    }
    return in;
  };

  const double minArea = tol * diag;
  std::vector<int> pos, neg;
  for (int k = 0; k < (int)faces.size(); ++k) {
    if (faces[k].area > minArea) pos.push_back(k);
    else if (faces[k].area < -minArea) neg.push_back(k);
  }
  // Holes: outer boundary of a component nested in the smallest enclosing positive face.
  std::map<int, std::vector<int>> holesOf;
  std::vector<std::array<double, 4>> fbox(faces.size());
  for (int q : pos) {
    std::array<double, 4> b{1e300, 1e300, -1e300, -1e300};
    for (auto& v : faces[q].poly) {
      b[0] = std::min(b[0], v[0]), b[1] = std::min(b[1], v[1]);
      b[2] = std::max(b[2], v[0]), b[3] = std::max(b[3], v[1]);
    }
    fbox[q] = b;
  }
  for (int n : neg) {
    auto& p = faces[n].poly;
    // sample: midpoint of first edge, nudged — use a vertex.
    double sx = p[0][0], sy = p[0][1];
    int best = -1;
    double bestA = 1e300;
    for (int q : pos) {
      if (faces[q].comp == faces[n].comp) continue;
      if (sx < fbox[q][0] || sx > fbox[q][2] || sy < fbox[q][1] || sy > fbox[q][3]) continue;
      if (faces[q].area < bestA && pointInPoly(faces[q].poly, sx, sy)) {
        best = q;
        bestA = faces[q].area;
      }
    }
    if (best >= 0) holesOf[best].push_back(n);
  }

  // Position of a picture's curve among all of that picture (names of long contours stay short).
  std::map<int64_t, int> inPicture;
  {
    std::map<int64_t, int> n;
    for (auto& [id, e] : ents_)
      if (e.picture && e.type != Point) inPicture[id] = n[e.picture]++;
  }
  auto signature = [&](const Face& f) {
    std::vector<std::string> parts;
    std::set<std::pair<int64_t, bool>> pic;  // curves of pictures: runs "first~last+"
    for (int h : f.hes) {
      const Curve& c = curves[segs[hes[h].seg].curve];
      if (inPicture.count(c.id)) {
        pic.insert({c.id, hes[h].fwd});
        continue;
      }
      parts.push_back(std::to_string(c.id) + (hes[h].fwd ? "+" : "-"));
    }
    // A contour is walked one way round, but its arcs point either way: the material side tells
    // the same for all of them.
    auto way = [&](const std::pair<int64_t, bool>& p) { return (ents_.at(p.first).side < 0) != p.second; };
    for (auto it = pic.begin(); it != pic.end();) {
      auto last = it, next = std::next(it);
      while (next != pic.end() && ents_.at(next->first).picture == ents_.at(it->first).picture &&
             inPicture[next->first] == inPicture[last->first] + 1 && way(*next) == way(*it))
        last = next++;
      parts.push_back(std::to_string(it->first) + (last == it ? "" : "~" + std::to_string(last->first)) + (way(*it) ? "+" : "-"));
      it = next;
    }
    std::sort(parts.begin(), parts.end());
    parts.erase(std::unique(parts.begin(), parts.end()), parts.end());
    std::string s;
    for (auto& p : parts) s += (s.empty() ? "" : ".") + p;
    return s;
  };
  // A contour passing one vertex twice (an inner contour touching the outer one at a corner)
  // is cut there into simple loops: the 3D module needs simple wires.
  auto simpleLoops = [&](const std::vector<int>& loop) {
    std::vector<std::vector<int>> res;
    std::vector<int> stack;
    std::map<int, size_t> at;  // vertex -> position in the stack of the edge leaving it
    for (int h : loop) {
      at[hes[h].from] = stack.size();
      stack.push_back(h);
      auto it = at.find(hes[h].to);
      if (it == at.end()) continue;
      size_t k = it->second;
      res.emplace_back(stack.begin() + k, stack.end());
      for (size_t i = k; i < stack.size(); ++i) at.erase(hes[stack[i]].from);
      stack.resize(k);
    }
    return res;
  };
  auto loopOf = [&](const std::vector<int>& part) {
    ProfileLoop L;
    for (int h : part) {
      const HalfEdge& he = hes[h];
      const Seg& s = segs[he.seg];
      const Curve& c = curves[s.curve];
      ProfileSeg ps{};
      ps.curve = c.id;
      double pa = he.fwd ? s.p0 : s.p1, pb = he.fwd ? s.p1 : s.p0;
      evalCurve(c, pa, &ps.x0, &ps.y0);
      evalCurve(c, pb, &ps.x1, &ps.y1);
      // exact shared vertex coordinates
      ps.x0 = verts[he.from][0];
      ps.y0 = verts[he.from][1];
      ps.x1 = verts[he.to][0];
      ps.y1 = verts[he.to][1];
      if (c.sampled) {
        ps.kind = c.ent->type == Spline ? 3 : 2;
        ps.ccw = he.fwd;
        ps.p0 = s.p0, ps.p1 = s.p1;
        if (ps.kind == 2) {
          ps.cx = c.cx, ps.cy = c.cy, ps.r = c.ent->r, ps.r2 = c.ent->r2, ps.rot = c.ent->rot;
        } else {
          ps.poles = c.P;
          ps.weights = c.ent->weights;
          ps.knots = c.U;
          ps.degree = c.ent->degree;
        }
      } else if (!c.isLine) {
        ps.kind = 1;
        ps.arc = true;
        ps.cx = c.cx;
        ps.cy = c.cy;
        ps.r = c.r;
        ps.ccw = he.fwd;
      }
      L.segs.push_back(ps);
    }
    for (int h : part) tess(h, L.poly);
    return L;
  };

  // Regions along the contours of a picture: is it the chosen part or not?
  auto ofPicture = [&](const Face& f, Region* r) {
    for (int h : f.hes) {
      const Entity& e = ents_.at(curves[segs[hes[h].seg].curve].id);
      if (!e.picture || !e.side) continue;
      r->picture = e.picture;
      r->material = (e.side > 0) == hes[h].fwd;  // the region is on the left of the way round it
      return true;
    }
    return false;
  };
  std::vector<Region> result;
  std::map<std::string, int> seen;
  for (int q : pos) {
    Region r;
    const Face& f = faces[q];
    std::string id = "region:" + signature(f);
    std::vector<std::string> hs;
    r.area = f.area;
    for (auto& part : simpleLoops(f.hes)) {
      if (exactArea(part) > 0 && r.outer.segs.empty()) r.outer = loopOf(part);
      else r.holes.push_back(loopOf(part));
    }
    for (int h : holesOf[q]) {
      for (auto& part : simpleLoops(faces[h].hes)) r.holes.push_back(loopOf(part));
      r.area += faces[h].area;  // negative
      hs.push_back(signature(faces[h]));
    }
    std::sort(hs.begin(), hs.end());
    for (auto& h : hs) id += "|" + h;
    if (seen[id]++) id += "#" + std::to_string(seen[id] - 1);
    r.id = id;
    if (!inPicture.empty() && !ofPicture(f, &r))
      for (int h : holesOf[q])
        if (ofPicture(faces[h], &r)) break;
    double bx0 = 1e300, by0 = 1e300, bx1 = -1e300, by1 = -1e300;
    for (auto& p : f.poly) {
      bx0 = std::min(bx0, p[0]);
      by0 = std::min(by0, p[1]);
      bx1 = std::max(bx1, p[0]);
      by1 = std::max(by1, p[1]);
    }
    r.bbox = {bx0, by0, bx1, by1};
    result.push_back(std::move(r));
  }
  return result;
}

static bool inPoly(const std::vector<std::array<double, 2>>& p, double x, double y) {
  bool in = false;
  for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++) {
    if (((p[i][1] > y) != (p[j][1] > y)) && (x < (p[j][0] - p[i][0]) * (y - p[i][1]) / (p[j][1] - p[i][1]) + p[i][0]))
      in = !in;
  }
  return in;
}

json Sketch::profilesJson(int64_t featureId) const {
  json arr = json::array();
  for (auto& r : regions()) {
    json outer = json::array();
    for (auto& p : r.outer.poly) outer.push_back({p[0], p[1]});
    json holes = json::array();
    for (auto& h : r.holes) {
      json hp = json::array();
      for (auto& p : h.poly) hp.push_back({p[0], p[1]});
      holes.push_back(hp);
    }
    json one = {{"id", "sketch:" + std::to_string(featureId) + "/" + r.id},
                   {"area", r.area},
                   {"outer", outer},
                   {"holes", holes},
                   {"bbox", {r.bbox[0], r.bbox[1], r.bbox[2], r.bbox[3]}}};
    if (r.picture) one["picture"] = r.picture, one["material"] = r.material;
    arr.push_back(std::move(one));
  }
  return arr;
}

std::optional<std::string> Sketch::profileAt(double x, double y, int64_t featureId) const {
  const Region* best = nullptr;
  auto rs = regions();
  for (auto& r : rs) {
    if (!inPoly(r.outer.poly, x, y)) continue;
    bool inHole = false;
    for (auto& h : r.holes)
      if (inPoly(h.poly, x, y)) inHole = true;
    if (inHole) continue;
    if (!best || r.area < best->area) best = &r;
  }
  if (!best) return std::nullopt;
  return "sketch:" + std::to_string(featureId) + "/" + best->id;
}

}  // namespace bs::sk
