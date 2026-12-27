// Ellipses, elliptic arcs and B-splines (control points, fit points, conic, blend).
#include <algorithm>
#include <cmath>

#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = 2 * kPi;

double normA(double a) {
  a = std::fmod(a, kTwoPi);
  if (a < 0) a += kTwoPi;
  return a;
}
}  // namespace

std::vector<int64_t> pointsOf(const Entity& e) {
  switch (e.type) {
    case Line: return {e.pts[0], e.pts[1]};
    case Circle:
    case Ellipse: return {e.pts[0]};
    case Arc:
    case EllipseArc: return {e.pts[0], e.pts[1], e.pts[2]};
    case Spline: return e.poles;
    default: return {};
  }
}

std::vector<double> flatKnots(const Entity& e) {
  std::vector<double> f;
  for (size_t i = 0; i < e.knots.size() && i < e.mults.size(); ++i)
    for (int k = 0; k < e.mults[i]; ++k) f.push_back(e.knots[i]);
  return f;
}

void splineEval(const std::vector<std::array<double, 2>>& P, const std::vector<double>& W,
                const std::vector<double>& U, int p, double u, double* x, double* y) {
  int n = (int)P.size();
  if (n == 0) { *x = *y = 0; return; }
  // Knot span.
  int k = p;
  while (k < n - 1 && u >= U[k + 1]) ++k;
  std::vector<std::array<double, 3>> d(p + 1);
  for (int j = 0; j <= p; ++j) {
    int i = std::clamp(j + k - p, 0, n - 1);
    double w = i < (int)W.size() ? W[i] : 1;
    d[j] = {P[i][0] * w, P[i][1] * w, w};
  }
  for (int r = 1; r <= p; ++r)
    for (int j = p; j >= r; --j) {
      double den = U[j + 1 + k - r] - U[j + k - p];
      double a = den > 0 ? (u - U[j + k - p]) / den : 0;
      for (int c = 0; c < 3; ++c) d[j][c] = (1 - a) * d[j - 1][c] + a * d[j][c];
    }
  *x = d[p][0] / d[p][2];
  *y = d[p][1] / d[p][2];
}

static void ellipseAt(double cx, double cy, double a, double b, double rot, double t, double* x, double* y) {
  double c = std::cos(rot), s = std::sin(rot), ct = std::cos(t), st = std::sin(t);
  *x = cx + a * ct * c - b * st * s;
  *y = cy + a * ct * s + b * st * c;
}

std::vector<std::array<double, 2>> sampleCurve(const Sketch& sk, const Entity& e, int perQuarter) {
  std::vector<std::array<double, 2>> out;
  double cx = 0, cy = 0;
  if (e.type != Spline && e.type != Point && e.type != Line) sk.pointXY(e.pts[0], &cx, &cy);
  switch (e.type) {
    case Line: {
      double x0, y0, x1, y1;
      sk.pointXY(e.pts[0], &x0, &y0);
      sk.pointXY(e.pts[1], &x1, &y1);
      out = {{x0, y0}, {x1, y1}};
      break;
    }
    case Circle:
    case Arc:
    case Ellipse:
    case EllipseArc: {
      bool full = e.type == Circle || e.type == Ellipse;
      double t0 = full ? 0 : e.a0, t1 = full ? kTwoPi : e.a1;
      while (t1 <= t0) t1 += kTwoPi;
      int n = std::max(2, (int)std::ceil((t1 - t0) / (kPi / 2) * perQuarter));
      bool ell = e.type == Ellipse || e.type == EllipseArc;
      for (int k = 0; k <= n - (full ? 1 : 0); ++k) {
        double t = t0 + (t1 - t0) * k / n, x, y;
        if (ell) ellipseAt(cx, cy, e.r, e.r2, e.rot, t, &x, &y);
        else x = cx + e.r * std::cos(t), y = cy + e.r * std::sin(t);
        out.push_back({x, y});
      }
      break;
    }
    case Spline: {
      std::vector<std::array<double, 2>> P;
      for (int64_t p : e.poles) {
        double x, y;
        sk.pointXY(p, &x, &y);
        P.push_back({x, y});
      }
      auto U = flatKnots(e);
      if (P.size() < 2 || U.size() != P.size() + e.degree + 1) break;
      int n = std::max(8, (int)(P.size() - 1) * perQuarter);
      double u0 = U[e.degree], u1 = U[P.size()];
      for (int k = 0; k <= n; ++k) {
        double x, y;
        splineEval(P, e.weights, U, e.degree, u0 + (u1 - u0) * k / n, &x, &y);
        out.push_back({x, y});
      }
      break;
    }
    default: break;
  }
  return out;
}

// ------------------------------------------------------------------ ellipse

int64_t Sketch::addEllipseRaw(double cx, double cy, double a, double b, double rot, bool arc, double t0, double t1,
                              bool construction) {
  if (b > a) {  // the major axis is the longer one
    std::swap(a, b);
    rot += kPi / 2;
    t0 -= kPi / 2, t1 -= kPi / 2;
  }
  Entity e;
  e.id = newId();
  e.type = arc ? EllipseArc : Ellipse;
  e.construction = construction;
  e.r = a, e.r2 = b, e.rot = normA(rot);
  e.pts[0] = addPointRaw(cx, cy, e.id);
  if (arc) {
    e.a0 = normA(t0);
    e.a1 = normA(t1);
    if (e.a1 <= e.a0) e.a1 += kTwoPi;
    double x, y;
    ellipseAt(cx, cy, a, b, e.rot, e.a0, &x, &y);
    e.pts[1] = addPointRaw(x, y, e.id);
    ellipseAt(cx, cy, a, b, e.rot, e.a1, &x, &y);
    e.pts[2] = addPointRaw(x, y, e.id);
  }
  ents_[e.id] = e;
  return e.id;
}

Status Sketch::addEllipse(double cx, double cy, double mx, double my, double b, bool arc, double t0, double t1,
                          int64_t out[3]) {
  double a = std::hypot(mx - cx, my - cy);
  if (!(a > 1e-9) || !(b > 1e-9) || !std::isfinite(a + b + t0 + t1))
    return Status::Err(BS_ERR_INVALID_ARG, "Радиусы эллипса должны быть больше нуля");
  if (arc && std::abs(normA(t1 - t0)) < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Дуга эллипса нулевой длины");
  pushUndo();
  double rot = std::atan2(my - cy, mx - cx);
  int64_t id = addEllipseRaw(cx, cy, a, b, rot, arc, t0, t1, false);
  const Entity& e = ents_[id];
  // Construction axes: their lengths are the diameters, so they carry dimensions and H/V.
  double ca = std::cos(e.rot), sa = std::sin(e.rot);
  int64_t maj = addLineRaw(cx - e.r * ca, cy - e.r * sa, cx + e.r * ca, cy + e.r * sa, true);
  int64_t mnr = addLineRaw(cx + e.r2 * sa, cy - e.r2 * ca, cx - e.r2 * sa, cy + e.r2 * ca, true);
  int64_t c1 = addConsRaw(BS_SKC_ELLIPSE_AXIS, {id, maj});
  int64_t c2 = addConsRaw(BS_SKC_ELLIPSE_AXIS, {id, mnr});
  cons_[c1].data[0] = 0;
  cons_[c2].data[0] = 1;
  touch();
  solve();
  out[0] = id, out[1] = maj, out[2] = mnr;
  return Status::Ok();
}

// ------------------------------------------------------------------ splines

int64_t Sketch::addSplineRaw(const std::vector<std::array<double, 2>>& P, const std::vector<double>& W,
                             const std::vector<double>& flat, int degree, bool construction) {
  Entity e;
  e.id = newId();
  e.type = Spline;
  e.construction = construction;
  e.degree = degree;
  for (auto& p : P) e.poles.push_back(addPointRaw(p[0], p[1], e.id));
  e.weights = W.empty() ? std::vector<double>(P.size(), 1.0) : W;
  for (double u : flat) {
    if (!e.knots.empty() && std::abs(e.knots.back() - u) < 1e-12) ++e.mults.back();
    else e.knots.push_back(u), e.mults.push_back(1);
  }
  e.pts[0] = e.poles.front();
  e.pts[1] = e.poles.back();
  ents_[e.id] = e;
  return e.id;
}

static std::vector<double> uniformClamped(int n, int p) {
  std::vector<double> U;
  for (int k = 0; k <= p; ++k) U.push_back(0);
  for (int k = 1; k < n - p; ++k) U.push_back(k);
  for (int k = 0; k <= p; ++k) U.push_back(std::max(1, n - p));
  return U;
}

// B-spline basis functions N_{i,p}(u) for all i (n of them).
static std::vector<double> basisAll(const std::vector<double>& U, int p, int n, double u) {
  std::vector<double> N(U.size() - 1, 0.0);
  double uMax = U[n];
  for (size_t i = 0; i + 1 < U.size(); ++i)
    if ((u >= U[i] && u < U[i + 1]) || (u >= uMax && U[i] < uMax && U[i + 1] >= uMax && i < (size_t)n)) N[i] = 1;
  for (int k = 1; k <= p; ++k)
    for (size_t i = 0; i + k + 1 < U.size(); ++i) {
      double a = U[i + k] - U[i] > 0 ? (u - U[i]) / (U[i + k] - U[i]) * N[i] : 0;
      double b = U[i + k + 1] - U[i + 1] > 0 ? (U[i + k + 1] - u) / (U[i + k + 1] - U[i + 1]) * N[i + 1] : 0;
      N[i] = a + b;
    }
  N.resize(n);
  return N;
}

// Global interpolation through Q (chord length parameters, averaged knots).
static bool interpolate(const std::vector<std::array<double, 2>>& Q, int p, std::vector<std::array<double, 2>>* P,
                        std::vector<double>* Uout, std::vector<double>* params) {
  int m = (int)Q.size();
  std::vector<double> t(m, 0.0);
  double total = 0;
  for (int k = 1; k < m; ++k) total += std::hypot(Q[k][0] - Q[k - 1][0], Q[k][1] - Q[k - 1][1]);
  if (total <= 0) return false;
  for (int k = 1; k < m; ++k) t[k] = t[k - 1] + std::hypot(Q[k][0] - Q[k - 1][0], Q[k][1] - Q[k - 1][1]) / total;
  t[m - 1] = 1;
  std::vector<double> U(p + 1, 0.0);
  for (int j = 1; j < m - p; ++j) {
    double s = 0;
    for (int i = j; i < j + p; ++i) s += t[i];
    U.push_back(s / p);
  }
  for (int k = 0; k <= p; ++k) U.push_back(1);
  // Dense solve (m is small: fit points drawn by hand).
  std::vector<std::vector<double>> A(m, std::vector<double>(m + 2));
  for (int k = 0; k < m; ++k) {
    auto N = basisAll(U, p, m, t[k]);
    for (int i = 0; i < m; ++i) A[k][i] = N[i];
    A[k][m] = Q[k][0];
    A[k][m + 1] = Q[k][1];
  }
  for (int c = 0; c < m; ++c) {
    int piv = c;
    for (int r = c + 1; r < m; ++r)
      if (std::abs(A[r][c]) > std::abs(A[piv][c])) piv = r;
    if (std::abs(A[piv][c]) < 1e-14) return false;
    std::swap(A[c], A[piv]);
    for (int r = 0; r < m; ++r) {
      if (r == c) continue;
      double f = A[r][c] / A[c][c];
      for (int k = c; k < m + 2; ++k) A[r][k] -= f * A[c][k];
    }
  }
  P->resize(m);
  for (int k = 0; k < m; ++k) (*P)[k] = {A[k][m] / A[k][k], A[k][m + 1] / A[k][k]};
  *Uout = U;
  *params = t;
  return true;
}

Status Sketch::addSpline(const std::vector<std::array<double, 2>>& pts, bool fit, json* out) {
  int n = (int)pts.size();
  if (n < 2) return Status::Err(BS_ERR_INVALID_ARG, "Нужно хотя бы две точки");
  for (auto& p : pts)
    if (!std::isfinite(p[0]) || !std::isfinite(p[1])) return Status::Err(BS_ERR_INVALID_ARG, "Некорректная точка");
  int p = std::min(3, n - 1);
  pushUndo();
  json fits = json::array();
  int64_t id;
  if (!fit) {
    id = addSplineRaw(pts, {}, uniformClamped(n, p), p, false);
  } else {
    std::vector<std::array<double, 2>> P;
    std::vector<double> U, t;
    if (!interpolate(pts, p, &P, &U, &t)) {
      undo_.pop_back();
      return Status::Err(BS_ERR_INVALID_ARG, "Через эти точки сплайн не строится (совпадающие точки?)");
    }
    id = addSplineRaw(P, {}, U, p, false);
    // Fit points: ends are the end poles; inner ones lie on the curve and can be dragged.
    const Entity& e = ents_[id];
    fits.push_back(e.poles.front());
    for (int k = 1; k + 1 < n; ++k) {
      int64_t fp = addPointRaw(pts[k][0], pts[k][1], 0);
      int64_t c = addConsRaw(BS_SKC_POINT_ON_CURVE, {fp, id});
      cons_[c].data[0] = t[k];
      fits.push_back(fp);
    }
    fits.push_back(e.poles.back());
  }
  touch();
  solve();
  *out = {{"spline", id}, {"poles", ents_[id].poles}, {"fit_points", fits}};
  return Status::Ok();
}

Status Sketch::addConic(double x0, double y0, double x1, double y1, double ax, double ay, double rho, json* out) {
  if (!(rho > 0 && rho < 1)) return Status::Err(BS_ERR_INVALID_ARG, "Коэффициент rho должен быть между 0 и 1");
  double cr = (x1 - x0) * (ay - y0) - (y1 - y0) * (ax - x0);
  if (std::abs(cr) < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Вершина не должна лежать на хорде");
  pushUndo();
  // Rational quadratic Bezier: middle weight rho / (1 - rho) (0.5 = parabola, < 0.5 ellipse, > 0.5 hyperbola).
  int64_t id = addSplineRaw({{x0, y0}, {ax, ay}, {x1, y1}}, {1, rho / (1 - rho), 1}, {0, 0, 0, 1, 1, 1}, 2, false);
  touch();
  solve();
  *out = {{"spline", id}, {"poles", ents_[id].poles}};
  return Status::Ok();
}

// End point of curve `c` nearest to (x, y) and the unit tangent pointing out of the curve there.
bool Sketch::curveEnd(int64_t c, double x, double y, int64_t* pt, double* tx, double* ty) const {
  const Entity* e = entity(c);
  if (!e) return false;
  int64_t a, b;
  if (e->type == Line) a = e->pts[0], b = e->pts[1];
  else if (e->type == Arc || e->type == EllipseArc) a = e->pts[1], b = e->pts[2];
  else if (e->type == Spline) a = e->poles.front(), b = e->poles.back();
  else return false;
  double ax, ay, bx, by;
  pointXY(a, &ax, &ay);
  pointXY(b, &bx, &by);
  bool atB = std::hypot(bx - x, by - y) < std::hypot(ax - x, ay - y);
  *pt = atB ? b : a;
  double px = atB ? bx : ax, py = atB ? by : ay;
  double dx = 0, dy = 0;
  if (e->type == Line) {
    dx = atB ? bx - ax : ax - bx, dy = atB ? by - ay : ay - by;
  } else if (e->type == Arc) {
    double cx, cy;
    pointXY(e->pts[0], &cx, &cy);
    // CCW tangent at the end, reversed at the start.
    dx = -(py - cy), dy = px - cx;
    if (!atB) dx = -dx, dy = -dy;
  } else if (e->type == EllipseArc) {
    double t = atB ? e->a1 : e->a0, c0 = std::cos(e->rot), s0 = std::sin(e->rot);
    dx = -e->r * std::sin(t) * c0 - e->r2 * std::cos(t) * s0;
    dy = -e->r * std::sin(t) * s0 + e->r2 * std::cos(t) * c0;
    if (!atB) dx = -dx, dy = -dy;
  } else {
    int64_t q = atB ? e->poles[e->poles.size() - 2] : e->poles[1];
    double qx, qy;
    pointXY(q, &qx, &qy);
    dx = px - qx, dy = py - qy;
  }
  double l = std::hypot(dx, dy);
  if (l < 1e-12) return false;
  *tx = dx / l, *ty = dy / l;
  return true;
}

Status Sketch::addBlend(int64_t c1, double x1, double y1, int64_t c2, double x2, double y2, json* out) {
  int64_t p1, p2;
  double t1x, t1y, t2x, t2y;
  if (c1 == c2 || !curveEnd(c1, x1, y1, &p1, &t1x, &t1y) || !curveEnd(c2, x2, y2, &p2, &t2x, &t2y))
    return Status::Err(BS_ERR_INVALID_ARG, "Выберите концы двух разных отрезков, дуг или сплайнов");
  double ax, ay, bx, by;
  pointXY(p1, &ax, &ay);
  pointXY(p2, &bx, &by);
  double d = std::hypot(bx - ax, by - ay);
  if (d < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Концы совпадают");
  pushUndo();
  double k = d / 3;
  int64_t id = addSplineRaw({{ax, ay}, {ax + t1x * k, ay + t1y * k}, {bx + t2x * k, by + t2y * k}, {bx, by}}, {},
                            {0, 0, 0, 0, 1, 1, 1, 1}, 3, false);
  const Entity& e = ents_[id];
  addConsRaw(BS_SKC_COINCIDENT, {e.poles.front(), p1});
  addConsRaw(BS_SKC_COINCIDENT, {e.poles.back(), p2});
  addConsRaw(BS_SKC_TANGENT, {c1, id});
  addConsRaw(BS_SKC_TANGENT, {c2, id});
  touch();
  solve();
  *out = {{"spline", id}, {"poles", e.poles}};
  return Status::Ok();
}

json Sketch::curvesJson() const {
  json a = json::array();
  for (auto& [id, e] : ents_) {
    if (e.type != Ellipse && e.type != EllipseArc && e.type != Spline) continue;
    json j = {{"id", id}};
    if (e.type == Spline) {
      j["type"] = "spline";
      j["poles"] = e.poles;
      j["weights"] = e.weights;
      j["knots"] = e.knots;
      j["mults"] = e.mults;
      j["degree"] = e.degree;
    } else {
      j["type"] = e.type == Ellipse ? "ellipse" : "ellipse_arc";
      double cx, cy;
      pointXY(e.pts[0], &cx, &cy);
      j["center"] = {cx, cy};
      j["a"] = e.r;
      j["b"] = e.r2;
      j["rot"] = e.rot;
      if (e.type == EllipseArc) j["t0"] = e.a0, j["t1"] = e.a1;
    }
    json poly = json::array();
    for (auto& p : sampleCurve(*this, e)) poly.push_back(p[0]), poly.push_back(p[1]);
    j["poly"] = poly;
    a.push_back(j);
  }
  return a;
}

}  // namespace bs::sk
