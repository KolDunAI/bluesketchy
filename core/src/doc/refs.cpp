// Reference healing: every sketch / face / edge / vertex ref an operation
// uses gets a geometric hint (where the thing was) when it last resolved.
// When a name stops resolving (a curve was broken and redrawn, a contour was
// closed with a new line), the hint finds the same geometry under its new
// name. Nothing is guessed when the geometry really changed: the ref stays
// broken and the UI asks the user to pick again (bs_feature_replace_ref).
#include <algorithm>
#include <cmath>
#include <regex>

#include "doc/compute_cache.h"

namespace bs {
namespace {

constexpr double kPi = 3.14159265358979323846;

double dot3(const double a[3], const double b[3]) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
double dist3(const double a[3], const double b[3]) {
  double x = a[0] - b[0], y = a[1] - b[1], z = a[2] - b[2];
  return std::sqrt(x * x + y * y + z * z);
}
json arr3(const double a[3]) { return json::array({a[0], a[1], a[2]}); }
bool get3(const json& j, const char* k, double out[3]) {
  auto it = j.find(k);
  if (it == j.end() || !it->is_array() || it->size() != 3) return false;
  for (int i = 0; i < 3; ++i) {
    if (!(*it)[i].is_number()) return false;
    out[i] = (*it)[i].get<double>();
  }
  return true;
}

bool isRefString(const std::string& s) {
  return s.rfind("sketch:", 0) == 0 || s.rfind("face:", 0) == 0 || s.rfind("edge:", 0) == 0 ||
         s.rfind("vertex:", 0) == 0;
}

void walk(const json& j, const std::string& ptr, std::vector<std::pair<std::string, std::string>>* out) {
  if (j.is_string()) {
    const auto& s = j.get_ref<const std::string&>();
    if (isRefString(s)) out->push_back({ptr, s});
  } else if (j.is_array()) {
    for (size_t i = 0; i < j.size(); ++i) walk(j[i], ptr + "/" + std::to_string(i), out);
  } else if (j.is_object()) {
    for (auto& [k, v] : j.items()) {
      std::string e;
      for (char c : k) e += c == '~' ? std::string("~0") : c == '/' ? std::string("~1") : std::string(1, c);
      walk(v, ptr + "/" + e, out);
    }
  }
}

// "sketch:<sid>/<rest>"
bool splitSketchRef(const std::string& ref, int64_t* sid, std::string* rest) {
  static const std::regex re("sketch:(\\d+)/(.+)");
  std::smatch m;
  if (!std::regex_match(ref, m, re)) return false;
  try {
    *sid = std::stoll(m[1].str());
  } catch (...) {
    return false;
  }
  *rest = m[2].str();
  return true;
}
bool isInt(const std::string& s, int64_t* v) {
  if (s.empty() || s.find_first_not_of("-0123456789") != std::string::npos) return false;
  try {
    size_t n = 0;
    *v = std::stoll(s, &n);
    return n == s.size();
  } catch (...) {
    return false;
  }
}

// "face:<body>/<key>" -> body id
bool subBody(const std::string& ref, const char* kind, int64_t* body) {
  std::string pre = std::string(kind) + ":";
  auto slash = ref.find('/', pre.size());
  if (ref.rfind(pre, 0) != 0 || slash == std::string::npos) return false;
  return isInt(ref.substr(pre.size(), slash - pre.size()), body);
}

const sk::Region* findRegion(const FIn& s, const std::string& rid) {
  for (auto& reg : s.regions)
    if (reg.id == rid) return &reg;
  std::string outer = rid.substr(0, rid.find('|'));
  for (auto& reg : s.regions)
    if (reg.id.substr(0, reg.id.find('|')) == outer) return &reg;
  return nullptr;
}

bool inPoly(const std::vector<std::array<double, 2>>& P, double x, double y) {
  bool in = false;
  for (size_t i = 0, j = P.size() - 1; i < P.size(); j = i++) {
    if ((P[i][1] > y) != (P[j][1] > y) &&
        x < (P[j][0] - P[i][0]) * (y - P[i][1]) / (P[j][1] - P[i][1]) + P[i][0])
      in = !in;
  }
  return in;
}
bool inRegion(const sk::Region& r, double x, double y) {
  if (r.outer.poly.size() < 3 || !inPoly(r.outer.poly, x, y)) return false;
  for (auto& h : r.holes)
    if (h.poly.size() >= 3 && inPoly(h.poly, x, y)) return false;
  return true;
}

// A point well inside a region: middle of the widest inside run of a few scanlines.
bool interiorPoint(const sk::Region& r, double* px, double* py) {
  double best = -1;
  const double fr[] = {0.5, 0.37, 0.63, 0.25, 0.75, 0.13, 0.87};
  for (double f : fr) {
    double y = r.bbox[1] + (r.bbox[3] - r.bbox[1]) * f;
    std::vector<double> xs;
    auto cut = [&](const std::vector<std::array<double, 2>>& P) {
      for (size_t i = 0, j = P.size() - 1; i < P.size(); j = i++)
        if ((P[i][1] > y) != (P[j][1] > y))
          xs.push_back((P[j][0] - P[i][0]) * (y - P[i][1]) / (P[j][1] - P[i][1]) + P[i][0]);
    };
    cut(r.outer.poly);
    for (auto& h : r.holes) cut(h.poly);
    std::sort(xs.begin(), xs.end());
    for (size_t i = 0; i + 1 < xs.size(); i += 2)
      if (xs[i + 1] - xs[i] > best) {
        best = xs[i + 1] - xs[i];
        *px = (xs[i] + xs[i + 1]) / 2;
        *py = y;
      }
  }
  return best > 0;
}

double sketchTol(const FIn& s) {
  double lo[2] = {1e300, 1e300}, hi[2] = {-1e300, -1e300};
  auto grow = [&](double x, double y) {
    lo[0] = std::min(lo[0], x), lo[1] = std::min(lo[1], y);
    hi[0] = std::max(hi[0], x), hi[1] = std::max(hi[1], y);
  };
  for (auto& [id, L] : s.lines) grow(L[0], L[1]), grow(L[2], L[3]);
  for (auto& [id, A] : s.arcs) grow(A[0] - A[2], A[1] - A[2]), grow(A[0] + A[2], A[1] + A[2]);
  for (auto& [id, P] : s.points) grow(P[0], P[1]);
  double d = hi[0] >= lo[0] ? std::hypot(hi[0] - lo[0], hi[1] - lo[1]) : 0;
  return std::max(1e-4, 1e-5 * d);
}

double normA(double a) {
  a = std::fmod(a, 2 * kPi);
  return a < 0 ? a + 2 * kPi : a;
}
// Overlap of two ccw angle ranges (a0..a1, b0..b1), radians.
double arcOverlap(double a0, double a1, double b0, double b1) {
  double la = a1 - a0, lb = b1 - b0;
  while (la <= 0) la += 2 * kPi;
  while (lb <= 0) lb += 2 * kPi;
  if (la >= 2 * kPi - 1e-9 || lb >= 2 * kPi - 1e-9) return std::min(la, lb);
  double s = normA(b0 - a0), best = 0;
  for (double off : {s, s - 2 * kPi}) {
    double lo = std::max(0.0, off), hi = std::min(la, off + lb);
    best = std::max(best, hi - lo);
  }
  return best;
}

}  // namespace

std::vector<std::pair<std::string, std::string>> collectRefs(const json& p) {
  std::vector<std::pair<std::string, std::string>> out;
  walk(p, "", &out);
  return out;
}

double RefCtx::modelTol() {
  if (tol3d > 0) return tol3d;
  double d = 0;
  if (K)
    for (auto& [id, s] : st.bodies) {
      double b[6];
      K->bbox(s, b);
      d = std::max(d, std::sqrt((b[3] - b[0]) * (b[3] - b[0]) + (b[4] - b[1]) * (b[4] - b[1]) +
                                (b[5] - b[2]) * (b[5] - b[2])));
    }
  return tol3d = std::max(1e-4, 1e-5 * d);
}

int refResolves(RefCtx& c, const std::string& ref) {
  int64_t sid;
  std::string rest;
  if (splitSketchRef(ref, &sid, &rest)) {
    auto it = c.sketches.find(sid);
    if (it == c.sketches.end()) return 0;
    const FIn& s = *it->second;
    int64_t eid;
    if (isInt(rest, &eid)) return s.lines.count(eid) || s.arcs.count(eid) || s.points.count(eid) ? 1 : 0;
    if (rest.rfind("picture:", 0) == 0) {
      for (auto& r : s.regions)
        if (r.material && "picture:" + std::to_string(r.picture) == rest) return 1;
      return 0;
    }
    return findRegion(s, rest) ? 1 : 0;
  }
  const char* kind = ref.rfind("face:", 0) == 0 ? "face" : ref.rfind("edge:", 0) == 0 ? "edge" : "vertex";
  if (!c.K) return -1;  // no 3D: cannot tell
  int64_t b;
  int idx;
  std::string err;
  return resolveSubRef(c.K, c.st.bodies, ref, kind, &b, &idx, &err) ? 1 : 0;
}

json refHint(RefCtx& c, const std::string& ref) {
  int64_t sid;
  std::string rest;
  if (splitSketchRef(ref, &sid, &rest)) {
    auto it = c.sketches.find(sid);
    if (it == c.sketches.end()) return nullptr;
    const FIn& s = *it->second;
    int64_t eid;
    if (isInt(rest, &eid)) {
      if (auto l = s.lines.find(eid); l != s.lines.end())
        return {{"k", "line"}, {"v", {l->second[0], l->second[1], l->second[2], l->second[3]}}};
      if (auto a = s.arcs.find(eid); a != s.arcs.end())
        return {{"k", "arc"}, {"v", {a->second[0], a->second[1], a->second[2], a->second[3], a->second[4]}}};
      if (auto p = s.points.find(eid); p != s.points.end())
        return {{"k", "point"}, {"v", {p->second[0], p->second[1]}}};
      return nullptr;
    }
    const sk::Region* r = findRegion(s, rest);
    double x, y;
    if (!r || !interiorPoint(*r, &x, &y)) return nullptr;
    return {{"k", "region"}, {"v", {x, y}}, {"area", r->area}};
  }
  if (!c.K) return nullptr;
  bool face = ref.rfind("face:", 0) == 0, edge = ref.rfind("edge:", 0) == 0;
  int64_t b;
  int idx;
  std::string err;
  if (!resolveSubRef(c.K, c.st.bodies, ref, face ? "face" : edge ? "edge" : "vertex", &b, &idx, &err)) return nullptr;
  const auto& shape = c.st.bodies.at(b);
  if (face) {
    geom::FaceInfo fi;
    double q[3], n[3];
    if (!c.K->faceInfo(shape, idx, &fi) || !c.K->faceClosest(shape, idx, fi.origin, q, n)) return nullptr;
    return {{"k", "face"}, {"p", arr3(q)}, {"n", arr3(n)}, {"t", fi.type}, {"area", fi.area}};
  }
  if (edge) {
    double a[3], m[3], e[3], q[3], t[3];
    bool closed = false;
    if (!c.K->edgeSample(shape, idx, a, m, e, &closed) || !c.K->edgeClosest(shape, idx, m, q, t)) return nullptr;
    return {{"k", "edge"}, {"a", arr3(a)}, {"p", arr3(q)}, {"b", arr3(e)}, {"t", arr3(t)}, {"closed", closed}};
  }
  double p[3];
  if (!c.K->vertexPos(shape, idx, p)) return nullptr;
  return {{"k", "vertex"}, {"p", arr3(p)}};
}

std::string refHeal(RefCtx& c, const std::string& ref, const json& h) {
  if (!h.is_object() || !h.contains("k")) return "";
  std::string k = h.value("k", "");
  int64_t sid;
  std::string rest;
  if (splitSketchRef(ref, &sid, &rest)) {
    auto it = c.sketches.find(sid);
    if (it == c.sketches.end()) return "";
    const FIn& s = *it->second;
    const json& v = h.at("v");
    std::string pre = "sketch:" + std::to_string(sid) + "/";
    double tol = sketchTol(s);
    if (k == "region") {
      double x = v[0], y = v[1], area = h.value("area", 0.0);
      const sk::Region* best = nullptr;
      double bestScore = 1e300;
      for (auto& r : s.regions) {
        if (!inRegion(r, x, y)) continue;
        double ratio = area > 0 && r.area > 0 ? r.area / area : 0;
        if (ratio < 0.5 || ratio > 2) continue;  // the region grew or shrank a lot: not the same one
        double score = std::abs(std::log(ratio));
        if (score < bestScore) bestScore = score, best = &r;
      }
      return best ? pre + best->id : "";
    }
    if (k == "line") {
      double x1 = v[0], y1 = v[1], x2 = v[2], y2 = v[3];
      double dx = x2 - x1, dy = y2 - y1, len = std::hypot(dx, dy);
      if (len < 1e-12) return "";
      dx /= len, dy /= len;
      int64_t best = 0;
      double bestOv = 0;
      for (auto& [id, L] : s.lines) {
        // both ends of the candidate on the hint's carrier line, then overlap along it
        auto off = [&](double x, double y) { return std::abs((x - x1) * dy - (y - y1) * dx); };
        if (off(L[0], L[1]) > tol || off(L[2], L[3]) > tol) continue;
        double t0 = (L[0] - x1) * dx + (L[1] - y1) * dy, t1 = (L[2] - x1) * dx + (L[3] - y1) * dy;
        if (t0 > t1) std::swap(t0, t1);
        double ov = std::min(t1, len) - std::max(t0, 0.0);
        if (ov > bestOv + 1e-12) bestOv = ov, best = id;
      }
      return best && bestOv > tol ? pre + std::to_string(best) : "";
    }
    if (k == "arc") {
      double cx = v[0], cy = v[1], r = v[2], a0 = v[3], a1 = v[4];
      int64_t best = 0;
      double bestOv = 0;
      for (auto& [id, A] : s.arcs) {
        if (std::hypot(A[0] - cx, A[1] - cy) > tol || std::abs(A[2] - r) > tol) continue;
        double ov = arcOverlap(a0, a1, A[3], A[4]);
        if (ov > bestOv + 1e-12) bestOv = ov, best = id;
      }
      return best && bestOv > 1e-9 ? pre + std::to_string(best) : "";
    }
    if (k == "point") {
      int64_t best = 0;
      double bd = tol;
      for (auto& [id, P] : s.points) {
        double d = std::hypot(P[0] - (double)v[0], P[1] - (double)v[1]);
        if (d <= bd) bd = d, best = id;
      }
      return best ? pre + std::to_string(best) : "";
    }
    return "";
  }
  if (!c.K) return "";
  const char* kind = k == "face" ? "face" : k == "edge" ? "edge" : k == "vertex" ? "vertex" : nullptr;
  int64_t b;
  if (!kind || !subBody(ref, kind, &b)) return "";
  auto bit = c.st.bodies.find(b);
  if (bit == c.st.bodies.end()) return "";
  const auto& shape = bit->second;
  double p[3];
  if (!get3(h, "p", p)) return "";
  double tol = c.modelTol();
  double bb[6];
  c.K->bbox(shape, bb);
  for (int i = 0; i < 3; ++i)
    if (p[i] < bb[i] - tol || p[i] > bb[3 + i] + tol) return "";
  std::string pre = std::string(kind) + ":" + std::to_string(b) + "/";
  if (k == "face") {
    double n[3];
    if (!get3(h, "n", n)) return "";
    std::string type = h.value("t", "");
    double area = h.value("area", 0.0);
    auto names = c.K->faceNames(shape);
    int best = -1;
    double bestScore = 1e300;
    for (int i = 0; i < (int)names.size(); ++i) {
      double q[3], m[3];
      if (!c.K->faceClosest(shape, i, p, q, m)) continue;
      double d = dist3(p, q);
      if (d > tol || dot3(n, m) < 0.999) continue;
      geom::FaceInfo fi;
      if (!c.K->faceInfo(shape, i, &fi) || (!type.empty() && fi.type != type)) continue;
      double score = d + (area > 0 && fi.area > 0 ? tol * std::abs(std::log(fi.area / area)) : 0);
      if (score < bestScore) bestScore = score, best = i;
    }
    return best >= 0 ? pre + names[best] : "";
  }
  if (k == "edge") {
    double t[3], a[3], e[3];
    if (!get3(h, "t", t) || !get3(h, "a", a) || !get3(h, "b", e)) return "";
    auto names = c.K->edgeNames(shape);
    int best = -1;
    double bestScore = 1e300;
    for (int i = 0; i < (int)names.size(); ++i) {
      double q[3], u[3];
      if (!c.K->edgeClosest(shape, i, p, q, u)) continue;
      double d = dist3(p, q);
      if (d > tol || std::abs(dot3(t, u)) < 0.999) continue;
      // prefer the piece that also has the old ends (an edge split in two keeps one name each)
      double qa[3], qb[3], ua[3];
      double score = d;
      if (c.K->edgeClosest(shape, i, a, qa, ua)) score += 1e-3 * dist3(a, qa);
      if (c.K->edgeClosest(shape, i, e, qb, ua)) score += 1e-3 * dist3(e, qb);
      if (score < bestScore) bestScore = score, best = i;
    }
    return best >= 0 ? pre + names[best] : "";
  }
  auto names = c.K->vertexNames(shape);
  int best = -1;
  double bd = tol;
  for (int i = 0; i < (int)names.size(); ++i) {
    double q[3];
    if (!c.K->vertexPos(shape, i, q)) continue;
    double d = dist3(p, q);
    if (d <= bd) bd = d, best = i;
  }
  return best >= 0 ? pre + names[best] : "";
}

bool healRefs(RefCtx& c, json& p, const json& hints, json* report, json* newHints) {
  bool changed = false;
  *report = json::array();
  *newHints = json::object();
  std::map<std::string, std::pair<int, std::string>> done;  // ref -> state, new ref
  for (auto& [ptr, ref] : collectRefs(p)) {
    auto d = done.find(ref);
    if (d == done.end()) {
      int ok = refResolves(c, ref);
      std::string now;
      int state = ok;  // 1 ok, 0 broken, -1 unknown, 2 healed
      if (ok == 0) {
        auto h = hints.is_object() ? hints.find(ref) : hints.end();
        if (h != hints.end()) now = refHeal(c, ref, *h);
        if (!now.empty() && refResolves(c, now) == 1) state = 2;
        else now.clear();
      }
      if (state == 1 || state == 2) {
        json hn = refHint(c, state == 2 ? now : ref);
        if (!hn.is_null()) (*newHints)[ref] = hn;
      }
      d = done.emplace(ref, std::make_pair(state, now)).first;
    }
    auto [state, now] = d->second;
    json e = {{"path", ptr}, {"ref", ref}, {"state", state == 1 ? "ok" : state == 2 ? "healed" : state == 0 ? "broken" : "unknown"}};
    if (state == 2) {
      e["now"] = now;
      p[json::json_pointer(ptr)] = now;
      changed = true;
    }
    report->push_back(std::move(e));
  }
  return changed;
}

}  // namespace bs

namespace bs {

bool projectEdge(geom::Kernel* K, const std::map<int64_t, geom::ShapeP>& bodies, const Frame& fr,
                 const std::string& ref, int* kind, std::vector<double>* g, std::string* err) {
  if (!K) {
    *err = "3D-ядро недоступно";
    return false;
  }
  auto uv = [&](const double p[3], double* u, double* v) {
    double w[3] = {p[0] - fr.o[0], p[1] - fr.o[1], p[2] - fr.o[2]};
    *u = w[0] * fr.x[0] + w[1] * fr.x[1] + w[2] * fr.x[2];
    *v = w[0] * fr.y[0] + w[1] * fr.y[1] + w[2] * fr.y[2];
  };
  int64_t b;
  int ei;
  if (!resolveSubRef(K, bodies, ref, "edge", &b, &ei, err)) return false;
  const geom::ShapeP& body = bodies.at(b);
  double pa[3], pm[3], pb[3], o[3], dd[3], c[3], n[3], rad;
  bool closed;
  if (!K->edgeSample(body, ei, pa, pm, pb, &closed)) {
    *err = "Ребро не найдено";
    return false;
  }
  double ua, va, um, vm, ub, vb;
  uv(pa, &ua, &va);
  uv(pm, &um, &vm);
  uv(pb, &ub, &vb);
  if (K->edgeLine(body, ei, o, dd)) {
    if (std::hypot(ub - ua, vb - va) < 1e-9) {
      *err = "Ребро перпендикулярно плоскости скетча";
      return false;
    }
    *kind = 0;
    *g = {ua, va, ub, vb};
    return true;
  }
  if (K->edgeCircle(body, ei, c, n, &rad) &&
      std::abs(std::abs(n[0] * fr.n[0] + n[1] * fr.n[1] + n[2] * fr.n[2]) - 1) < 1e-6) {
    double uc, vc;
    uv(c, &uc, &vc);
    if (closed) {
      *kind = 1;
      *g = {uc, vc, rad};
    } else {
      *kind = 2;
      *g = {ua, va, um, vm, ub, vb};
    }
    return true;
  }
  *err = "Проецируются прямые рёбра и окружности, параллельные скетчу";
  return false;
}

}  // namespace bs
