// Outlines (dense polylines) -> as few lines and arcs as the tolerance allows. Corners stay
// sharp, smooth stretches become pairs of arcs that meet without a kink.
#include <algorithm>
#include <cmath>
#include <set>
#include <unordered_map>

#include "image/image.h"

namespace bs::img {

namespace {
constexpr double kPi = 3.14159265358979323846;

double dist(const Pt& a, const Pt& b) { return std::hypot(a[0] - b[0], a[1] - b[1]); }
double wrap(double a) { return std::remainder(a, 2 * kPi); }
double dirOf(const Pt& a, const Pt& b) { return std::atan2(b[1] - a[1], b[0] - a[0]); }

double toLine(const Pt& p, const Pt& a, const Pt& b) {
  const double dx = b[0] - a[0], dy = b[1] - a[1], l2 = dx * dx + dy * dy;
  const double t = l2 > 0 ? std::clamp(((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2, 0.0, 1.0) : 0;
  return std::hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy);
}

double sweepOf(const Seg& s) {  // signed
  double d = std::atan2(s.y1 - s.cy, s.x1 - s.cx) - std::atan2(s.y0 - s.cy, s.x0 - s.cx);
  if (s.ccw && d <= 0) d += 2 * kPi;
  if (!s.ccw && d >= 0) d -= 2 * kPi;
  return d;
}

double toSeg(const Pt& p, const Seg& s) {
  const Pt a{s.x0, s.y0}, b{s.x1, s.y1};
  if (s.kind == Seg::Line) return toLine(p, a, b);
  const double r = std::hypot(p[0] - s.cx, p[1] - s.cy);
  if (s.kind == Seg::Circle) return std::abs(r - s.r);
  double t = std::atan2(p[1] - s.cy, p[0] - s.cx) - std::atan2(s.y0 - s.cy, s.x0 - s.cx);
  const double sw = sweepOf(s);
  if (sw > 0 && t < 0) t += 2 * kPi;
  if (sw < 0 && t > 0) t -= 2 * kPi;
  if (std::abs(t) <= std::abs(sw)) return std::abs(r - s.r);
  return std::min(dist(p, a), dist(p, b));
}

Seg lineSeg(const Pt& a, const Pt& b) {
  Seg s;
  s.x0 = a[0], s.y0 = a[1], s.x1 = b[0], s.y1 = b[1];
  return s;
}
// Arc from a to b leaving a in direction t (a line when it is that flat).
Seg arcFrom(const Pt& a, double t, const Pt& b, double flat) {
  Seg s = lineSeg(a, b);
  const double c = dist(a, b), d = wrap(dirOf(a, b) - t);  // half of the sweep
  if (std::abs(c * std::tan(d / 2) / 2) < flat || std::abs(std::sin(d)) < 1e-9) return s;
  const double r = c / (2 * std::sin(d));  // signed: > 0 turns left
  s.kind = Seg::Arc;
  s.ccw = r > 0, s.r = std::abs(r);
  s.cx = a[0] - r * std::sin(t), s.cy = a[1] + r * std::cos(t);
  return s;
}

class Fitter {
 public:
  Fitter(double tol, double grain, bool sharpen) : tol_(tol), grain_(grain), sharpen_(sharpen) {}

  std::vector<Seg> run(Polyline in, bool closed) {
    Polyline p;
    for (auto& q : in)
      if (p.empty() || dist(p.back(), q) > tol_ * 1e-4) p.push_back(q);
    if (closed)
      while (p.size() > 1 && dist(p.back(), p.front()) <= tol_ * 1e-4) p.pop_back();
    if (p.size() < 2 || (closed && p.size() < 3)) return {};
    if (closed)
      if (Seg c; circle(p, &c)) return {c};

    auto corners = findCorners(p, closed);  // moves the corner points to where the sides meet
    std::vector<Seg> out;
    const size_t n = p.size();
    if (closed && corners.empty()) {
      // No corners: start in the flattest place, the curve closes smoothly onto itself.
      Polyline q(p.begin(), p.end());
      q.push_back(p[0]);
      smooth(q, true, out);
    } else {
      std::vector<size_t> at;
      if (!closed) at.push_back(0);
      for (size_t c : corners)
        if (at.empty() || at.back() != c) at.push_back(c);
      if (!closed && at.back() != n - 1) at.push_back(n - 1);
      const size_t runs = closed ? at.size() : at.size() - 1;
      for (size_t k = 0; k < runs; ++k) {
        const size_t a = at[k], b = at[(k + 1) % at.size()];
        Polyline q{p[a]};
        size_t i = a;
        do {
          i = (i + 1) % n;
          if (i == b || !drop_[i]) q.push_back(p[i]);
        } while (i != b);
        if (q.size() == 2 && dist(q[0], q[1]) < tol_ * 1e-3) continue;
        smooth(q, false, out);
      }
    }
    return tidy(out, closed);
  }

 private:
  double tol_, grain_;
  bool sharpen_;
  std::vector<char> drop_;  // rounded-off points next to a sharpened corner

  bool circle(const Polyline& p, Seg* out) const {
    // Weighted by length, or a dense side would pull the centre.
    double w = 0, mx = 0, my = 0;
    const size_t n = p.size();
    if (n < 6) return false;
    std::vector<double> k(n);
    for (size_t i = 0; i < n; ++i) {
      k[i] = dist(p[i], p[(i + 1) % n]) + dist(p[i], p[(i + n - 1) % n]);
      w += k[i], mx += k[i] * p[i][0], my += k[i] * p[i][1];
    }
    mx /= w, my /= w;
    double a = 0, b = 0, c = 0, d = 0, e = 0, z = 0;
    for (size_t i = 0; i < n; ++i) {
      const double x = p[i][0] - mx, y = p[i][1] - my, q = x * x + y * y;
      a += k[i] * x * x, b += k[i] * x * y, c += k[i] * y * y, d += k[i] * x * q, e += k[i] * y * q, z += k[i] * q;
    }
    const double det = a * c - b * b;
    if (det < 1e-12 * (a + c) * (a + c)) return false;
    const double cx = (d * c - e * b) / det / 2, cy = (a * e - b * d) / det / 2, r = std::sqrt(z / w + cx * cx + cy * cy);
    out->kind = Seg::Circle;
    out->cx = mx + cx, out->cy = my + cy, out->r = r;
    for (size_t i = 0; i < n; ++i) {
      const Pt m{(p[i][0] + p[(i + 1) % n][0]) / 2, (p[i][1] + p[(i + 1) % n][1]) / 2};
      if (toSeg(p[i], *out) > tol_ || toSeg(m, *out) > tol_) return false;
    }
    return r > tol_ * 3;
  }

  std::vector<size_t> findCorners(Polyline& p, bool closed) {
    const size_t n = p.size();
    drop_.assign(n, 0);
    std::vector<double> s(n + 1, 0);
    for (size_t i = 0; i < n; ++i) s[i + 1] = s[i] + dist(p[i], p[(i + 1) % n]);
    const double total = closed ? s[n] : s[n - 1];
    const double arm = std::min(std::max(2.4 * grain_, 1.5 * tol_), total / 8);
    // Point on the outline `d` along from vertex i (d < 0: back).
    auto along = [&](size_t i, double d) -> Pt {
      double t = s[i] + d;
      if (closed) t = std::fmod(std::fmod(t, total) + total, total);
      else t = std::clamp(t, 0.0, total);
      size_t k = std::upper_bound(s.begin(), s.end(), t) - s.begin();
      k = std::min(k ? k - 1 : 0, n - 1);
      const Pt &a = p[k], &b = p[(k + 1) % n];
      const double l = s[k + 1] - s[k], u = l > 0 ? (t - s[k]) / l : 0;
      return {a[0] + u * (b[0] - a[0]), a[1] + u * (b[1] - a[1])};
    };
    std::vector<double> turn(n, 0);
    for (size_t i = 0; i < n; ++i) {
      if (!closed && (s[i] < arm * 0.5 || s[i] > total - arm * 0.5)) continue;
      turn[i] = std::abs(wrap(dirOf(p[i], along(i, arm)) - dirOf(along(i, -arm), p[i])));
    }
    const double lim = 34 * kPi / 180, sharp = 13 * kPi / 180;
    std::vector<size_t> found;
    for (size_t i = 0; i < n; ++i) {
      bool is = turn[i] > lim;
      // Exact outlines: a single vertex that turns this much is a corner of the drawing.
      if (!is && grain_ == 0 && (closed || (i > 0 && i + 1 < n)) && turn[i] > sharp)
        is = std::abs(wrap(dirOf(p[i], p[(i + 1) % n]) - dirOf(p[(i + n - 1) % n], p[i]))) > sharp;
      if (!is) continue;
      // The sharpest one around.
      bool top = true;
      for (int dir : {1, -1})
        for (size_t k = 1; k < n && top; ++k) {
          if (!closed && ((dir > 0 && i + k >= n) || (dir < 0 && k > i))) break;
          const size_t j = (i + n + (dir > 0 ? k : n - k)) % n;
          double d = std::abs(s[j] - s[i]);
          if (closed) d = std::min(d, total - d);
          if (d >= arm) break;
          if (turn[j] > turn[i] || (turn[j] == turn[i] && j < i)) top = false;
        }
      if (top) found.push_back(i);
    }
    // Pixels and tiny roundings blunt the corners: put them where the sides would meet.
    std::vector<Pt> moved;
    for (size_t i : found) {
      Pt best = p[i];
      const Pt a0 = along(i, -arm), a1 = along(i, -2.2 * arm), b0 = along(i, arm), b1 = along(i, 2.2 * arm);
      const double rx = a0[0] - a1[0], ry = a0[1] - a1[1], sx = b0[0] - b1[0], sy = b0[1] - b1[1];
      const double den = rx * sy - ry * sx;
      if (sharpen_ && std::abs(den) > 0.3 * std::hypot(rx, ry) * std::hypot(sx, sy)) {
        const double t = ((b1[0] - a1[0]) * sy - (b1[1] - a1[1]) * sx) / den;
        const Pt q{a1[0] + t * rx, a1[1] + t * ry};
        if (dist(q, p[i]) < std::max(1.3 * grain_, 0.8 * tol_)) best = q;
      }
      moved.push_back(best);
    }
    for (size_t k = 0; k < found.size(); ++k) {
      const size_t i = found[k];
      if (dist(moved[k], p[i]) < tol_ * 1e-3) continue;
      p[i] = moved[k];
      for (int dir : {1, -1})
        for (size_t q = 1; q < n; ++q) {
          if (!closed && ((dir > 0 && i + q >= n) || (dir < 0 && q > i))) break;
          const size_t j = (i + n + (dir > 0 ? q : n - q)) % n;
          double d = std::abs(s[j] - s[i]);
          if (closed) d = std::min(d, total - d);
          if (d >= arm) break;
          drop_[j] = 1;
        }
    }
    return found;
  }

  // A stretch without corners. loop: it closes smoothly.
  void smooth(const Polyline& in, bool loop, std::vector<Seg>& out) const {
    // Points close enough together that checking them is checking the curve.
    Polyline q;
    const double step = std::max(tol_ * 6, grain_);
    for (size_t i = 0; i < in.size(); ++i) {
      if (i) {
        const double l = dist(in[i - 1], in[i]);
        const int k = std::min(2000, (int)std::ceil(l / step));
        for (int j = 1; j < k; ++j)
          q.push_back({in[i - 1][0] + (in[i][0] - in[i - 1][0]) * j / k, in[i - 1][1] + (in[i][1] - in[i - 1][1]) * j / k});
      }
      q.push_back(in[i]);
    }
    const size_t n = q.size();
    if (n < 3) {
      if (n == 2) out.push_back(lineSeg(q[0], q[1]));
      return;
    }
    std::vector<double> s(n, 0);
    for (size_t i = 1; i < n; ++i) s[i] = s[i - 1] + dist(q[i - 1], q[i]);
    const double total = s[n - 1], arm = std::min(std::max(3 * grain_, 2 * tol_), total / 6);
    auto at = [&](double t) -> Pt {
      if (loop) t = std::fmod(std::fmod(t, total) + total, total);
      t = std::clamp(t, 0.0, total);
      size_t k = std::upper_bound(s.begin(), s.end(), t) - s.begin();
      k = std::clamp<size_t>(k, 1, n - 1);
      const double l = s[k] - s[k - 1], u = l > 0 ? (t - s[k - 1]) / l : 0;
      return {q[k - 1][0] + u * (q[k][0] - q[k - 1][0]), q[k - 1][1] + u * (q[k][1] - q[k - 1][1])};
    };
    std::vector<double> dir(n);
    for (size_t i = 0; i < n; ++i) {
      if (loop || (s[i] >= arm && s[i] <= total - arm)) {
        dir[i] = dirOf(at(s[i] - arm), at(s[i] + arm));
      } else {  // near an end: follow how the direction changes further in
        const double g = s[i] < arm ? 1 : -1, e = g > 0 ? 0 : total;
        const Pt a = at(e), b = at(e + g * arm), c = at(e + g * 2 * arm);
        const double d1 = g > 0 ? dirOf(a, b) : dirOf(b, a), d2 = g > 0 ? dirOf(b, c) : dirOf(c, b);
        dir[i] = d1 + wrap(d2 - d1) * (std::abs(s[i] - e) / arm - 0.5);
      }
    }
    if (loop) dir[n - 1] = dir[0];

    // A line only where the outline is straight: a slight bend looks better as an arc.
    const double lineTol = std::min(tol_, std::max(0.35 * grain_, 0.35 * tol_));
    auto lineOk = [&](size_t i, size_t j) {
      for (size_t k = i + 1; k < j; ++k)
        if (toLine(q[k], q[i], q[j]) > lineTol) return false;
      return true;
    };
    Seg pr[2];
    auto pair = [&](size_t i, size_t j, Seg o[2]) {
      const Pt &a = q[i], &b = q[j];
      const double c = dist(a, b), len = s[j] - s[i];
      if (c < len * 0.35 || c < 1e-12) return false;
      const double ta = dir[i], tb = dir[j];
      // Equal tangent lengths d: |b - a - d (Ta + Tb)| = 2 d.
      const double vx = b[0] - a[0], vy = b[1] - a[1], tx = std::cos(ta) + std::cos(tb), ty = std::sin(ta) + std::sin(tb);
      const double vt = vx * tx + vy * ty, A = 2 * (1 - std::cos(ta - tb));
      double d;
      if (A < 1e-9) {
        if (vt <= 0) return false;
        d = (vx * vx + vy * vy) / (2 * vt);
      } else {
        const double disc = vt * vt + A * (vx * vx + vy * vy);
        d = (-vt + std::sqrt(disc)) / A;
      }
      if (!(d > 0) || d > 2 * len) return false;
      const Pt m{(a[0] + b[0] + d * (std::cos(ta) - std::cos(tb))) / 2, (a[1] + b[1] + d * (std::sin(ta) - std::sin(tb))) / 2};
      if (std::min(dist(a, m), dist(m, b)) < 0.05 * c) return false;
      const double flat = tol_ * 0.02;
      o[0] = arcFrom(a, ta, m, flat);
      Seg back = arcFrom(b, tb + kPi, m, flat);
      o[1] = back;
      std::swap(o[1].x0, o[1].x1), std::swap(o[1].y0, o[1].y1);
      o[1].ccw = !back.ccw;
      for (int k = 0; k < 2; ++k)
        if (o[k].kind == Seg::Arc && std::abs(sweepOf(o[k])) > 2.6) return false;
      return true;
    };
    auto pairOk = [&](size_t i, size_t j) {
      if (!pair(i, j, pr)) return j == i + 1;
      for (size_t k = i + 1; k < j; ++k)
        if (std::min(toSeg(q[k], pr[0]), toSeg(q[k], pr[1])) > tol_) return false;
      return true;
    };
    auto farthest = [&](size_t i, auto&& good) {
      size_t ok = i + 1, step2 = 2;
      while (ok + 1 < n) {
        const size_t j = std::min(n - 1, i + step2);
        if (!good(i, j)) {
          size_t lo = ok, hi = j;
          while (hi - lo > 1) {
            const size_t m = (lo + hi) / 2;
            if (good(i, m)) lo = m;
            else hi = m;
          }
          return lo;
        }
        ok = j;
        step2 *= 2;
      }
      return ok;
    };
    for (size_t i = 0; i + 1 < n;) {
      const size_t l = farthest(i, lineOk), b = farthest(i, pairOk);
      if ((!loop || l < n - 1) && (s[l] - s[i] >= 0.7 * (s[b] - s[i]) || l == n - 1)) {
        out.push_back(lineSeg(q[i], q[l]));
        i = l;
      } else if (pair(i, b, pr)) {
        out.push_back(pr[0]), out.push_back(pr[1]);
        i = b;
      } else {
        out.push_back(lineSeg(q[i], q[b]));
        i = b;
      }
    }
  }

  // Joins what one line can hold and drops crumbs.
  std::vector<Seg> tidy(std::vector<Seg> v, bool closed) const {
    auto len = [](const Seg& s) { return std::hypot(s.x1 - s.x0, s.y1 - s.y0); };
    bool again = true;
    while (again && v.size() > (closed ? 3u : 1u)) {
      again = false;
      const size_t n = v.size();
      for (size_t i = 0; i < (closed ? n : n - 1) && v.size() > 3; ++i) {
        Seg &a = v[i], &b = v[(i + 1) % n];
        if (a.kind != Seg::Line || b.kind != Seg::Line) continue;
        const Pt A{a.x0, a.y0}, M{a.x1, a.y1}, B{b.x1, b.y1};
        const bool straight = toLine(M, A, B) < tol_ * 0.12 && std::abs(wrap(dirOf(A, M) - dirOf(M, B))) < 0.06;
        const bool crumb = std::min(len(a), len(b)) < tol_ * 0.25;
        if (!straight && !crumb) continue;
        a.x1 = b.x1, a.y1 = b.y1;
        v.erase(v.begin() + (i + 1) % n);
        again = true;
        break;
      }
    }
    return v;
  }
};
}  // namespace

std::vector<Seg> fitCurve(const Polyline& p, bool closed, double tol, double grain, bool sharpen) {
  return Fitter(tol, grain, sharpen).run(p, closed);
}

Polyline tessellate(const std::vector<Seg>& segs, double tol) {
  Polyline out;
  for (auto& s : segs) {
    if (s.kind == Seg::Line) {
      out.push_back({s.x0, s.y0});
      continue;
    }
    const double full = s.kind == Seg::Circle ? 2 * kPi : sweepOf(s);
    const double a0 = s.kind == Seg::Circle ? 0 : std::atan2(s.y0 - s.cy, s.x0 - s.cx);
    const double st = 2 * std::acos(std::clamp(1 - tol / s.r, -1.0, 1.0));
    const int n = std::clamp((int)std::ceil(std::abs(full) / std::max(st, 0.02)), s.kind == Seg::Circle ? 12 : 1, 200);
    for (int k = 0; k < n; ++k) {
      if (!k && s.kind == Seg::Arc) out.push_back({s.x0, s.y0});
      else out.push_back({s.cx + s.r * std::cos(a0 + full * k / n), s.cy + s.r * std::sin(a0 + full * k / n)});
    }
  }
  if (!segs.empty() && segs.back().kind != Seg::Circle) out.push_back({segs.back().x1, segs.back().y1});
  return out;
}

// Neighbours that share the point j and meet once more: a needle too thin to show in a
// tessellation. The other meeting mirrors j in the line between the centres (in the
// perpendicular from the centre for a line).
static bool meetAgain(const Seg& a, const Seg& b, const Pt& j) {
  if (a.kind == Seg::Line && b.kind == Seg::Line) return false;
  Pt o, d;  // the mirror: a point on it and its direction
  if (a.kind != Seg::Line && b.kind != Seg::Line) {
    o = {a.cx, a.cy}, d = {b.cx - a.cx, b.cy - a.cy};
  } else {
    const Seg &l = a.kind == Seg::Line ? a : b, &r = a.kind == Seg::Line ? b : a;
    o = {r.cx, r.cy}, d = {l.y0 - l.y1, l.x1 - l.x0};
  }
  const double dd = d[0] * d[0] + d[1] * d[1];
  if (dd < 1e-24) return false;
  const double t = ((j[0] - o[0]) * d[0] + (j[1] - o[1]) * d[1]) / dd;
  const Pt q{2 * (o[0] + t * d[0]) - j[0], 2 * (o[1] + t * d[1]) - j[1]};
  auto inside = [&](const Seg& s) {
    if (std::min(std::hypot(q[0] - s.x0, q[1] - s.y0), std::hypot(q[0] - s.x1, q[1] - s.y1)) < 1e-9) return false;
    if (s.kind == Seg::Line) return (q[0] - s.x0) * (q[0] - s.x1) + (q[1] - s.y0) * (q[1] - s.y1) < 0;
    // On the arc's side of its chord.
    const double side = (s.x1 - s.x0) * (q[1] - s.y0) - (s.y1 - s.y0) * (q[0] - s.x0);
    return s.ccw ? side < 0 : side > 0;
  };
  return inside(a) && inside(b);
}

std::vector<int> crossingContours(const std::vector<Contour>& c, double gap) {
  struct Piece { Pt a, b; int c, k, n; double s, len; };  // s: way along the contour, len: all of it
  std::vector<Piece> v;
  double x0 = 1e300, y0 = 1e300, x1 = -1e300, y1 = -1e300, sum = 0;
  for (int i = 0; i < (int)c.size(); ++i) {
    if (c[i].open) continue;
    auto t = tessellate(c[i].segs, gap * 0.03);  // finer than what is looked for below
    if (t.size() > 1 && dist(t.front(), t.back()) < 1e-9) t.pop_back();
    const int n = (int)t.size();
    double way = 0, len = 0;
    for (int k = 0; k < n; ++k) len += dist(t[k], t[(k + 1) % n]);
    for (int k = 0; k < n; ++k) {
      v.push_back({t[k], t[(k + 1) % n], i, k, n, way, len});
      way += dist(t[k], t[(k + 1) % n]);
      x0 = std::min(x0, t[k][0]), y0 = std::min(y0, t[k][1]), x1 = std::max(x1, t[k][0]), y1 = std::max(y1, t[k][1]), sum += dist(t[k], t[(k + 1) % n]);
    }
  }
  if (v.empty()) return {};
  // Points this close are one vertex for the sketch (Sketch::regions, with a margin).
  const double one = 3e-6 * std::hypot(x1 - x0, y1 - y0);
  gap = std::max(gap, one);
  const double cell = std::max(sum / v.size() * 1.5, gap * 4);
  std::unordered_map<int64_t, std::vector<int>> grid;
  auto range = [&](const Piece& p, auto&& f) {
    const int i0 = (int)std::floor((std::min(p.a[0], p.b[0]) - gap - x0) / cell), i1 = (int)std::floor((std::max(p.a[0], p.b[0]) + gap - x0) / cell);
    const int j0 = (int)std::floor((std::min(p.a[1], p.b[1]) - gap - y0) / cell), j1 = (int)std::floor((std::max(p.a[1], p.b[1]) + gap - y0) / cell);
    for (int i = i0; i <= i1; ++i)
      for (int j = j0; j <= j1; ++j) {
        // Long segments: only the cells they pass near.
        const Pt m{x0 + (i + 0.5) * cell, y0 + (j + 0.5) * cell};
        if (toLine(m, p.a, p.b) < cell * 0.71 + gap) f((int64_t)i << 32 ^ (uint32_t)j);
      }
  };
  std::set<int> bad;
  for (int i = 0; i < (int)c.size(); ++i) {
    const auto& g = c[i].segs;
    for (size_t k = 0; !c[i].open && g.size() > 1 && k < g.size(); ++k)
      if (meetAgain(g[k], g[(k + 1) % g.size()], {g[k].x1, g[k].y1})) bad.insert(i);
  }
  for (int i = 0; i < (int)v.size(); ++i) {
    const Piece& p = v[i];
    range(p, [&](int64_t key) {
      auto& lst = grid[key];
      for (int j : lst) {
        const Piece& q = v[j];
        if (bad.count(p.c) && bad.count(q.c)) continue;
        if (p.c == q.c) {
          const int d = std::abs(p.k - q.k);
          if (d <= 1 || d >= p.n - 1) continue;
        }
        auto side = [](const Pt& a, const Pt& b, const Pt& c) { return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]); };
        const bool cross = side(p.a, p.b, q.a) * side(p.a, p.b, q.b) < 0 && side(q.a, q.b, p.a) * side(q.a, q.b, p.b) < 0;
        double lim = gap;
        if (p.c == q.c) {  // near along the contour is near, that is no meeting
          const Piece &u = p.k < q.k ? p : q, &w = p.k < q.k ? q : p;
          const double on = w.s - u.s - dist(u.a, u.b), back = w.len - w.s - dist(w.a, w.b) + u.s;
          lim = std::min({std::max(gap * 0.05, one), on * 0.01, back * 0.01});
        }
        if (cross || toLine(p.a, q.a, q.b) < lim || toLine(p.b, q.a, q.b) < lim || toLine(q.a, p.a, p.b) < lim ||
            toLine(q.b, p.a, p.b) < lim)
          bad.insert(p.c), bad.insert(q.c);
      }
      lst.push_back(i);
    });
  }
  return {bad.begin(), bad.end()};
}

}  // namespace bs::img
