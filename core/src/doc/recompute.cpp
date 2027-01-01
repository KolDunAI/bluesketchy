// Recompute pipeline: snapshot inputs under the document lock (phase 1),
// build geometry without the lock (phase 2, cancelled by newer edits),
// write results back if nothing changed meanwhile (phase 3).
#include <cstring>
#include <algorithm>
#include <cctype>
#include <cmath>
#include <optional>
#include <regex>
#include <set>

#include "bluesketch.h"
#include "doc/compute_cache.h"
#include "doc/paint.h"
#include "doc/document.h"
#include "light/vec.h"
#include "occt/occt_loader.h"
#include "params/array_fn.h"

namespace bs {
namespace {

constexpr double kPi = 3.14159265358979323846;

uint64_t fnv(uint64_t h, const std::string& s) {
  for (unsigned char c : s) {
    h ^= c;
    h *= 1099511628211ull;
  }
  h ^= 0xff;
  h *= 1099511628211ull;
  return h;
}

void addDatum(Scene& sc, int32_t type, int64_t fid, uint32_t flags, const double o[3], const double d1[3],
              const double d2[3], double size, const std::string& ref) {
  DatumItem it;
  it.d.feature_id = fid;
  it.d.type = type;
  it.d.flags = flags;
  for (int k = 0; k < 3; ++k) {
    it.d.origin[k] = o[k];
    it.d.dir1[k] = d1[k];
    it.d.dir2[k] = d2[k];
  }
  it.d.size = size;
  it.ref = ref;
  sc.datums.push_back(it);
}

bool originPlane(const std::string& ref, Frame* out) {
  Frame f;
  if (ref == "origin/xy") {
  } else if (ref == "origin/xz") {
    f = Frame{{0, 0, 0}, {1, 0, 0}, {0, 0, 1}, {0, -1, 0}};
  } else if (ref == "origin/yz") {
    f = Frame{{0, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 0, 0}};
  } else {
    return false;
  }
  *out = f;
  return true;
}

double num(const json& p, const char* key, double def = 0) {
  auto it = p.find(key);
  return it != p.end() && it->is_number() ? it->get<double>() : def;
}

std::vector<std::string> strList(const json& p, const char* key) {
  std::vector<std::string> r;
  auto it = p.find(key);
  if (it == p.end()) return r;
  if (it->is_string()) r.push_back(it->get<std::string>());
  if (it->is_array())
    for (auto& v : *it)
      if (v.is_string()) r.push_back(v.get<std::string>());
  return r;
}

// "<prefix>:<a>/<b>" -> a, b
bool parseRef2(const std::string& ref, const char* prefix, int64_t* a, int64_t* b) {
  std::string pre = std::string(prefix) + ":";
  if (ref.rfind(pre, 0) != 0) return false;
  auto slash = ref.find('/', pre.size());
  if (slash == std::string::npos) return false;
  try {
    size_t n1 = 0, n2 = 0;
    *a = std::stoll(ref.substr(pre.size(), slash - pre.size()), &n1);
    std::string rest = ref.substr(slash + 1);
    *b = std::stoll(rest, &n2);
    return n1 == slash - pre.size() && n2 == rest.size();
  } catch (...) {
    return false;
  }
}

bool parseBodyRef(const std::string& ref, int64_t* id) {
  if (ref.rfind("body:", 0) != 0) return false;
  try {
    size_t n = 0;
    *id = std::stoll(ref.substr(5), &n);
    return n == ref.size() - 5;
  } catch (...) {
    return false;
  }
}

}  // namespace

bool isSubRef(const std::string& ref, const char* kind) {
  std::string pre = std::string(kind) + ":";
  return ref.rfind(pre, 0) == 0 && ref.find('/', pre.size()) != std::string::npos;
}

bool resolveSubRef(geom::Kernel* K, const std::map<int64_t, geom::ShapeP>& bodies, const std::string& ref,
                   const char* kind, int64_t* body, int* index, std::string* err) {
  bool face = std::string(kind) == "face";
  bool vert = std::string(kind) == "vertex";
  const char* what = face ? "Грань" : vert ? "Вершина" : "Ребро";
  std::string pre = std::string(kind) + ":";
  auto slash = ref.find('/', pre.size());
  if (ref.rfind(pre, 0) != 0 || slash == std::string::npos) {
    *err = std::string("Неверная ссылка: ") + ref;
    return false;
  }
  try {
    size_t n = 0;
    *body = std::stoll(ref.substr(pre.size(), slash - pre.size()), &n);
    if (n != slash - pre.size()) throw 1;
  } catch (...) {
    *err = std::string("Неверная ссылка: ") + ref;
    return false;
  }
  auto it = bodies.find(*body);
  if (it == bodies.end()) {
    *err = std::string(what) + ": тело " + std::to_string(*body) + " не найдено";
    return false;
  }
  if (!K) {
    *err = "3D-модуль недоступен";
    return false;
  }
  std::string key = ref.substr(slash + 1);
  bool digits = !key.empty() && key.find_first_not_of("0123456789") == std::string::npos;
  int count = face ? K->faceCount(it->second) : vert ? K->vertexCount(it->second) : K->edgeCount(it->second);
  if (digits) {  // positional (0.3-0.5 refs)
    long long v = std::stoll(key);
    if (v < 0 || v >= count) {
      *err = std::string(what) + " не найдено: " + ref;
      return false;
    }
    *index = (int)v;
    return true;
  }
  auto names = face ? K->faceNames(it->second) : vert ? K->vertexNames(it->second) : K->edgeNames(it->second);
  for (int i = 0; i < (int)names.size(); ++i)
    if (names[i] == key) return *index = i, true;
  auto base = [](const std::string& x) {
    // strip every "#k" suffix (edge names contain several face names)
    std::string r;
    for (size_t i = 0; i < x.size(); ++i) {
      if (x[i] == '#') {
        while (i + 1 < x.size() && std::isdigit((unsigned char)x[i + 1])) ++i;
        continue;
      }
      r += x[i];
    }
    return r;
  };
  std::string bk = base(key);
  for (int i = 0; i < (int)names.size(); ++i)
    if (base(names[i]) == bk) return *index = i, true;
  *err = std::string(what) + " не найдено: модель изменилась, выберите заново (" + ref + ")";
  return false;
}

namespace {

class Builder {
 public:
  Builder(geom::Kernel* k, ModelState& st, const std::map<int64_t, const FIn*>& sketches,
          const ParamTable* params = nullptr, const LightMap* lights = nullptr)
      : K(k), st(st), sketches(sketches), params_(params), lights_(lights) {}

  void run(const FIn& in, FeatureOut& out) {
    const std::string& t = in.type;
    if (t == "sketch") return sketch(in, out);
    if (t == "plane") return plane(in, out);
    if (t == "image") return image(in, out);
    if (t == "axis") return axisFeature(in, out);
    if (t == "point") return pointFeature(in, out);
    if (t == "ucs") return ucs(in, out);
    if (t == "light") return lightSource(in, out);
    if (!K) return fail(out, "3D-модуль недоступен: " + occt::loadError());
    if (t == "extrude") return extrude(in, out);
    if (t == "revolve") return revolve(in, out);
    if (t == "boolean") return boolean(in, out);
    if (t == "fillet" || t == "chamfer") return blend(in, out);
    if (t == "move_body") return moveBody(in, out);
    if (t == "delete_body") return deleteBody(in, out);
    if (t == "split_body") return splitBody(in, out);
    if (t == "sweep") return sweep(in, out);
    if (t == "primitive") return primitive(in, out);
    if (t == "shell" || t == "draft" || t == "thicken" || t == "offset_face") return faceOp(in, out);
    if (t == "shadow_cut") return shadowCut(in, out);
    if (t == "scale_body") return scaleBody(in, out);
    if (t == "loft") return loft(in, out);
    if (t == "hole") return hole(in, out);
    if (t == "coil" || t == "pipe") return coilPipe(in, out);
    if (t == "pattern_linear" || t == "pattern_circular" || t == "pattern_path" || t == "mirror_body")
      return pattern(in, out);
    return fail(out, "Эта операция появится на следующем этапе ядра");
  }

 private:
  geom::Kernel* K;
  ModelState& st;
  const std::map<int64_t, const FIn*>& sketches;
  const ParamTable* params_ = nullptr;  // document parameters for function formulas
  const LightMap* lights_ = nullptr;    // lights earlier in the timeline

  static void fail(FeatureOut& out, const std::string& msg) {
    out.status = "error";
    out.message = msg;
  }

  // UCS parts: "feature:<id>/xy|yz|xz|x|y|z|o".
  bool ucsPart(const std::string& ref, std::string* part, Frame* f) {
    static const std::regex re("feature:(\\d+)/(xy|yz|xz|x|y|z|o)");
    std::smatch m;
    if (!std::regex_match(ref, m, re)) return false;
    auto it = st.planes.find(std::stoll(m[1].str()));
    if (it == st.planes.end()) return false;
    *part = m[2].str();
    *f = it->second;
    return true;
  }

  bool resolvePlane(const std::string& ref, Frame* fr, std::string* err) {
    if (originPlane(ref, fr)) return true;
    {
      std::string part;
      Frame u;
      if (ucsPart(ref, &part, &u)) {
        if (part == "xy") return *fr = u, true;
        Frame r = u;
        if (part == "yz") {  // x = Y, y = Z, n = X
          for (int k = 0; k < 3; ++k) r.x[k] = u.y[k], r.y[k] = u.n[k], r.n[k] = u.x[k];
          return *fr = r, true;
        }
        if (part == "xz") {  // x = X, y = Z, n = -Y
          for (int k = 0; k < 3; ++k) r.x[k] = u.x[k], r.y[k] = u.n[k], r.n[k] = -u.y[k];
          return *fr = r, true;
        }
        *err = "Это не плоскость системы координат: " + ref;
        return false;
      }
    }
    static const std::regex re("feature:(\\d+)");
    std::smatch m;
    if (std::regex_match(ref, m, re)) {
      auto it = st.planes.find(std::stoll(m[1].str()));
      if (it == st.planes.end()) {
        *err = "Опорная плоскость недоступна";
        return false;
      }
      *fr = it->second;
      return true;
    }
    if (isSubRef(ref, "face")) {
      if (!K) {
        *err = "Скетч на грани требует 3D-модуль";
        return false;
      }
      int64_t b;
      int f;
      if (!resolveSubRef(K, st.bodies, ref, "face", &b, &f, err)) return false;
      if (!K->facePlane(st.bodies[b], f, fr)) {
        *err = "Грань не найдена или не плоская";
        return false;
      }
      return true;
    }
    *err = "Неизвестная опорная плоскость";
    return false;
  }

  void sketch(const FIn& in, FeatureOut& out) {
    std::string err;
    Frame fr;
    if (!resolvePlane(in.plane, &fr, &err)) return fail(out, err);
    out.frame = fr;
    out.frameOk = true;
    st.sketchFrames[in.id] = fr;
    projections(in, fr, out);
    if (in.solveStatus == BS_SOLVE_FAILED) {
      out.status = "warning";
      out.message = "Скетч не решается";
    } else if (in.solveStatus == BS_SOLVE_CONFLICT) {
      out.status = "warning";
      out.message = "Конфликтующие ограничения";
    }
  }

  // Live projections (0.27): where each projected curve's source edge is now,
  // in the bodies before this sketch. Broken refs are healed from hints.
  void projections(const FIn& in, const Frame& fr, FeatureOut& out) {
    if (in.externals.empty() || !K) return;
    RefCtx ctx{K, st, sketches};
    if (!out.hints.is_object()) out.hints = json::object();
    for (auto& [eid, ref] : in.externals) {
      sk::Sketch::ExtUpdate u;
      std::string now = ref, err;
      if (refResolves(ctx, ref) == 0) {
        auto h = in.hints.is_object() ? in.hints.find(ref) : in.hints.end();
        now = h != in.hints.end() ? refHeal(ctx, ref, *h) : std::string();
      }
      if (!now.empty() && projectEdge(K, st.bodies, fr, now, &u.kind, &u.g, &err)) {
        u.found = true;
        u.ref = now;
        json hn = refHint(ctx, now);
        if (!hn.is_null()) out.hints[ref] = hn;
      }
      out.ext[eid] = std::move(u);
    }
  }

  // Frame from origin + normal; x follows `xHint` projected into the plane.
  static Frame frameFrom(const double o[3], const double nIn[3], const double* xHint) {
    Frame f;
    double n[3] = {nIn[0], nIn[1], nIn[2]};
    normalize(n);
    double x[3] = {1, 0, 0};
    if (xHint) for (int k = 0; k < 3; ++k) x[k] = xHint[k];
    double dn = dot(x, n);
    for (int k = 0; k < 3; ++k) x[k] -= dn * n[k];
    if (!normalize(x)) {
      double ref[3] = {std::abs(n[2]) < 0.9 ? 0.0 : 1.0, 0, std::abs(n[2]) < 0.9 ? 1.0 : 0.0};
      cross(ref, n, x);
      normalize(x);
    }
    double y[3];
    cross(n, x, y);
    for (int k = 0; k < 3; ++k) f.o[k] = o[k], f.n[k] = n[k], f.x[k] = x[k], f.y[k] = y[k];
    return f;
  }

  void plane(const FIn& in, FeatureOut& out) {
    std::string mode = in.p.value("mode", "offset");
    auto refs = strList(in.p, "refs");
    std::string err;
    Frame res;
    if (mode == "offset" && refs.size() == 1) {
      if (!resolvePlane(refs[0], &res, &err)) return fail(out, err);
      double off = num(in.p, "offset");
      for (int k = 0; k < 3; ++k) res.o[k] += off * res.n[k];
    } else if (mode == "angle" && (refs.size() == 2 || refs.size() == 1)) {
      // Through an axis (edge, sketch line, datum axis), turned from a plane/face by `angle`.
      // 0.28: the axis alone; the start is the origin plane the axis lies in best.
      Frame base;
      double o[3], d[3];
      if (refs.size() == 1) {
        if (!axis(refs[0], o, d, &err)) return fail(out, err);
        double best = 2;
        for (int k = 0; k < 3; ++k)
          if (std::abs(d[k]) < best) {  // normal of the start plane: the world axis most across the edge
            best = std::abs(d[k]);
            for (int q = 0; q < 3; ++q) base.n[q] = q == k ? 1 : 0;
          }
      } else if (!resolvePlane(refs[0], &base, &err) || !axis(refs[1], o, d, &err)) {
        return fail(out, err);
      }
      double a = num(in.p, "angle"), c = std::cos(a), sn = std::sin(a), n[3], kxn[3];
      // The plane contains the axis: start from the base normal made perpendicular to it.
      double dn = dot(base.n, d);
      for (int k = 0; k < 3; ++k) n[k] = base.n[k] - dn * d[k];
      if (!normalize(n)) return fail(out, "Ось перпендикулярна плоскости");
      cross(d, n, kxn);
      for (int k = 0; k < 3; ++k) n[k] = n[k] * c + kxn[k] * sn;  // Rodrigues, n ⟂ d
      res = frameFrom(o, n, d);
    } else if (mode == "midplane" && refs.size() == 2) {
      // Points equally far from both planes: midplane of parallel faces, bisector otherwise.
      Frame a, b;
      if (!resolvePlane(refs[0], &a, &err) || !resolvePlane(refs[1], &b, &err)) return fail(out, err);
      double m[3], mid[3];
      for (int k = 0; k < 3; ++k) m[k] = a.n[k] - b.n[k], mid[k] = (a.o[k] + b.o[k]) / 2;
      double len = std::sqrt(dot(m, m));
      if (len < 1e-9) {  // same orientation and parallel
        double pb = dot(b.n, b.o) - dot(b.n, a.o);  // distance a -> b along n
        double o[3];
        for (int k = 0; k < 3; ++k) o[k] = a.o[k] + a.n[k] * pb / 2;
        res = frameFrom(o, a.n, a.x);
      } else {
        double n[3] = {m[0] / len, m[1] / len, m[2] / len};
        double cst = (dot(a.n, a.o) - dot(b.n, b.o)) / len, t = cst - dot(n, mid), o[3];
        for (int k = 0; k < 3; ++k) o[k] = mid[k] + t * n[k];
        res = frameFrom(o, n, a.x);
      }
    } else if (mode == "three_points" && refs.size() == 3) {
      double p[3][3];
      for (int i = 0; i < 3; ++i)
        if (!point(refs[i], p[i], &err)) return fail(out, err);
      double u[3], v[3], n[3];
      for (int k = 0; k < 3; ++k) u[k] = p[1][k] - p[0][k], v[k] = p[2][k] - p[0][k];
      cross(u, v, n);
      if (!normalize(n)) return fail(out, "Точки лежат на одной прямой");
      res = frameFrom(p[0], n, u);
    } else if (mode == "edge_point" && refs.size() == 2) {
      double o[3], d[3], p[3];
      if (!axis(refs[0], o, d, &err) || !point(refs[1], p, &err)) return fail(out, err);
      double w[3] = {p[0] - o[0], p[1] - o[1], p[2] - o[2]}, n[3];
      cross(d, w, n);
      if (!normalize(n)) return fail(out, "Точка лежит на оси");
      res = frameFrom(o, n, d);
    } else if (mode == "tangent" && refs.size() == 2) {
      // Tangent to a (curved) face at the point of it nearest to refs[1].
      int64_t b;
      int fi;
      double p[3], q[3], n[3];
      if (!resolveSubRef(K, st.bodies, refs[0], "face", &b, &fi, &err) || !point(refs[1], p, &err)) return fail(out, err);
      if (!K->faceClosest(st.bodies[b], fi, p, q, n)) return fail(out, "Не удалось найти точку касания на грани");
      res = frameFrom(q, n, nullptr);
    } else if (mode == "perpendicular" && refs.size() == 2) {
      // Normal to a curve (edge or sketch line) at the point of it nearest to refs[1].
      double p[3], q[3], t[3];
      if (!point(refs[1], p, &err)) return fail(out, err);
      if (!curveClosest(refs[0], p, q, t, &err)) return fail(out, err);
      res = frameFrom(q, t, nullptr);
    } else if (mode == "two_edges" && refs.size() == 2) {
      double o1[3], d1[3], o2[3], d2[3], n[3], w[3];
      if (!axis(refs[0], o1, d1, &err) || !axis(refs[1], o2, d2, &err)) return fail(out, err);
      cross(d1, d2, n);
      if (!normalize(n)) {  // parallel: the plane through both lines
        for (int k = 0; k < 3; ++k) w[k] = o2[k] - o1[k];
        cross(d1, w, n);
        if (!normalize(n)) return fail(out, "Рёбра лежат на одной прямой");
      } else {
        for (int k = 0; k < 3; ++k) w[k] = o2[k] - o1[k];
        if (std::abs(dot(w, n)) > 1e-6) return fail(out, "Рёбра скрещиваются: через них нельзя провести плоскость");
      }
      res = frameFrom(o1, n, d1);
    } else if (mode == "along_path" && !refs.empty()) {
      std::vector<geom::Kernel::PathSeg> path;
      json pp = {{"path", refs}};
      double q[3], t[3];
      if (!pathSegs(pp, &path, &err) || !K->pathPoint(path, num(in.p, "fraction", 0), q, t, &err)) return fail(out, err);
      res = frameFrom(q, t, nullptr);
    } else {
      return fail(out, "Плоскость: способ «" + mode + "» с такими ссылками не поддерживается");
    }
    if (in.p.value("flip", false)) {
      for (int k = 0; k < 3; ++k) res.n[k] = -res.n[k], res.y[k] = -res.y[k];
    }
    out.frame = res;
    out.frameOk = true;
    st.planes[in.id] = res;
  }

  // Profiles grouped by sketch: frame + regions.
  struct ProfileGroup {
    int64_t sketch = 0;
    Frame frame;
    std::vector<sk::Region> regions;
    geom::ShapeP faces;  // set: a planar face of a body ("face:" ref)
    geom::ShapeP build(geom::Kernel* K, std::string* err) const {
      return faces ? faces : K->profileFaces(frame, regions, err);
    }
  };
  bool profiles(const json& p, std::vector<ProfileGroup>* groups, std::string* err) {
    auto refs = strList(p, "profiles");
    if (refs.empty()) {
      *err = "Выберите профиль";
      return false;
    }
    static const std::regex re("sketch:(\\d+)/(.+)");
    for (auto& r : refs) {
      std::smatch m;
      if (K && isSubRef(r, "face")) {  // planar face of a body: outer loop + holes
        int64_t b;
        int fi;
        ProfileGroup g;
        if (!resolveSubRef(K, st.bodies, r, "face", &b, &fi, err)) return false;
        if (!K->facePlane(st.bodies[b], fi, &g.frame)) {
          *err = "Профилем может быть только плоская грань";
          return false;
        }
        g.faces = K->faceProfile(st.bodies[b], fi, err);
        if (!g.faces) return false;
        groups->push_back(std::move(g));
        continue;
      }
      if (!std::regex_match(r, m, re)) {
        *err = "Неверная ссылка на профиль: " + r;
        return false;
      }
      int64_t sid = std::stoll(m[1].str());
      std::string rid = m[2].str();
      auto sit = sketches.find(sid);
      auto fit = st.sketchFrames.find(sid);
      if (sit == sketches.end() || fit == st.sketchFrames.end()) {
        *err = "Скетч профиля недоступен";
        return false;
      }
      auto groupOf = [&]() -> ProfileGroup& {
        for (auto& x : *groups)
          if (x.sketch == sid) return x;
        groups->push_back({sid, fit->second, {}});
        return groups->back();
      };
      // "picture:<id>": everything chosen in a picture, whatever its contours are now.
      if (rid.rfind("picture:", 0) == 0) {
        const std::string pid = rid.substr(8);
        bool any = false;
        for (auto& reg : sit->second->regions) {
          if (!reg.material || std::to_string(reg.picture) != pid) continue;
          any = true;
          auto& have = groupOf().regions;
          if (std::none_of(have.begin(), have.end(), [&](auto& x) { return x.id == reg.id; })) have.push_back(reg);
        }
        if (!any) {
          *err = "В чертеже нет картинки, из которой взят профиль";
          return false;
        }
        continue;
      }
      const sk::Region* found = nullptr;
      for (auto& reg : sit->second->regions)
        if (reg.id == rid) found = &reg;
      if (!found) {  // holes changed: match by the outer loop
        std::string outer = rid.substr(0, rid.find('|'));
        for (auto& reg : sit->second->regions)
          if (reg.id.substr(0, reg.id.find('|')) == outer) found = &reg;
      }
      if (!found) {
        *err = "Профиль не найден: скетч изменился, выберите профиль заново";
        return false;
      }
      ProfileGroup* g = nullptr;
      for (auto& x : *groups)
        if (x.sketch == sid) g = &x;
      if (!g) {
        groups->push_back({sid, fit->second, {}});
        g = &groups->back();
      }
      bool dup = false;
      for (auto& x : g->regions) dup |= x.id == found->id;
      if (!dup) g->regions.push_back(*found);
    }
    return true;
  }

  double modelSize(const Frame* fr) {
    double lo[3] = {1e300, 1e300, 1e300}, hi[3] = {-1e300, -1e300, -1e300};
    bool any = false;
    for (auto& [id, s] : st.bodies) {
      double b[6];
      K->bbox(s, b);
      for (int k = 0; k < 3; ++k) {
        lo[k] = std::min(lo[k], b[k]);
        hi[k] = std::max(hi[k], b[3 + k]);
      }
      any = true;
    }
    double size = 0;
    if (any)
      for (int k = 0; k < 3; ++k) {
        double ext = std::max(std::abs(lo[k] - (fr ? fr->o[k] : 0)), std::abs(hi[k] - (fr ? fr->o[k] : 0)));
        size += ext * ext;
      }
    return 2 * std::sqrt(size) + 100;
  }

  std::vector<int64_t> bodyList(const json& p, const char* key, std::string* err) {
    std::vector<int64_t> ids;
    for (auto& r : strList(p, key)) {
      int64_t id;
      if (!parseBodyRef(r, &id) || !st.bodies.count(id)) {
        *err = "Тело не найдено: " + r;
        return {};
      }
      if (std::find(ids.begin(), ids.end(), id) == ids.end()) ids.push_back(id);
    }
    return ids;
  }

  // Combine a new tool solid with the model per "operation".
  void applyOp(const json& p, int64_t fid, const geom::ShapeP& tool, FeatureOut& out) {
    std::string op = p.value("operation", "new");
    std::string err;
    if (op == "new") {
      st.bodies[fid] = tool;
      out.bodies = {fid};
      return;
    }
    std::vector<int64_t> targets = bodyList(p, "targets", &err);
    if (!err.empty()) return fail(out, err);
    if (targets.empty())
      for (auto& [id, s] : st.bodies)
        if (K->bboxOverlap(s, tool)) targets.push_back(id);
    if (op == "join") {
      if (targets.empty()) {
        st.bodies[fid] = tool;
        out.bodies = {fid};
        return;
      }
      geom::ShapeP acc = st.bodies[targets[0]];
      for (size_t k = 1; k < targets.size(); ++k) {
        acc = K->boolean(geom::BoolOp::Fuse, acc, st.bodies[targets[k]], &err);
        if (!acc) return fail(out, err);
      }
      acc = K->boolean(geom::BoolOp::Fuse, acc, tool, &err);
      if (!acc) return fail(out, err);
      st.bodies[targets[0]] = acc;
      for (int64_t t : targets)
        if (!st.supports.count(t)) st.supports.erase(targets[0]);  // now a part of the model
      for (size_t k = 1; k < targets.size(); ++k) st.bodies.erase(targets[k]);
      out.bodies = {targets[0]};
      return;
    }
    if (op != "cut" && op != "intersect") return fail(out, "Неизвестная операция: " + op);
    if (targets.empty()) {
      out.status = "warning";
      out.message = op == "cut" ? "Нечего вырезать: инструмент не задевает тела" : "Нет тел для пересечения";
      return;
    }
    auto bop = op == "cut" ? geom::BoolOp::Cut : geom::BoolOp::Common;
    std::map<int64_t, geom::ShapeP> res;
    for (int64_t t : targets) {
      auto r = K->boolean(bop, st.bodies[t], tool, &err);
      if (!r) return fail(out, err);
      res[t] = r;
    }
    for (auto& [t, r] : res) {
      if (K->isEmpty(r)) st.bodies.erase(t);
      else st.bodies[t] = r;
      out.bodies.push_back(t);
    }
  }

  // Per-operation functions of extrude/revolve ("functions" object, same
  // formulas as pattern copies): scale, turns about each local axis of the
  // profile frame (legacy "angle" = about the local normal), offsets along
  // local X/Y (and Z = normal if given) — applied to the tool body about
  // its bbox centre. One evaluation: variables i=0, n=1, _%=1, plus the
  // operation's own distance (length) and angle (rad) for formulas.
  bool applyBodyFunctions(const json& p, const Frame& frame, double driverLen, double driverAng,
                          geom::ShapeP& tool, FeatureOut& out) {
    ArrayMods mods = ArrayMods::fromJson(p.contains("functions") ? p["functions"] : json::object());
    if (!mods.any()) return true;
    std::vector<ArrayVars> vars = {{{"i", qNum(0)},
                                     {"n", qNum(1)},
                                     {"_%", qNum(1)},
                                     {"distance", qLen(driverLen)},
                                     {"length", qLen(driverLen)},
                                     {"angle", qAng(driverAng)}}};
    std::vector<ModValue> mv;
    Status fs = evalArrayMods(mods, vars, params_, 0, &mv);
    if (!fs.ok()) {
      fail(out, fs.message);
      return false;
    }
    const ModValue m = mv.empty() ? ModValue{} : mv[0];
    if (m.identity()) return true;
    std::string err;
    double bb[6], ctr[3];
    K->bbox(tool, bb);
    for (int q = 0; q < 3; ++q) ctr[q] = (bb[q] + bb[3 + q]) / 2;
    geom::ShapeP base = tool;
    if (m.s != 1) {
      base = K->scale(tool, ctr, m.s, m.s, m.s, &err);
      if (!base) {
        fail(out, err);
        return false;
      }
    }
    double M[16], zero[3] = {0, 0, 0};
    rigid(ctr, frame.n, 0, zero, M);  // identity through the centre
    const double* axes[4] = {frame.n, frame.x, frame.y, frame.n};
    const double angs[4] = {m.a, m.ax, m.ay, m.az};
    for (int q = 0; q < 4; ++q) {
      if (angs[q] == 0) continue;
      double R[16];
      rigid(ctr, axes[q], angs[q], zero, R);
      mul(M, R, M);
    }
    for (int k = 0; k < 3; ++k) M[k * 4 + 3] += frame.x[k] * m.x + frame.y[k] * m.y + frame.n[k] * m.z;
    tool = K->transform(base, M, &err);
    if (!tool) {
      fail(out, err);
      return false;
    }
    return true;
  }

  void extrude(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string extent = p.value("extent", "distance");
    // Taper: outer walls `taper`; hole walls follow it ("same": both lean the same
    // way, the wall keeps its thickness), mirror it ("opposite") or use taper_inner.
    std::string link = p.value("taper_link", "same");
    if (link != "same" && link != "opposite" && link != "separate")
      return fail(out, "Связь уклонов: same, opposite или separate");
    double taperOut = num(p, "taper", 0);
    double taperIn = link == "same" ? taperOut : link == "opposite" ? -taperOut : num(p, "taper_inner", 0);
    const json* thin = p.contains("thin") && p["thin"].is_object() ? &p["thin"] : nullptr;
    double thick = thin ? num(*thin, "thickness", 1) : 0;
    int side = 0;
    if (thin) {
      std::string sd = thin->value("side", "inside");
      side = sd == "inside" ? -1 : sd == "outside" ? 1 : 0;
      if (sd != "inside" && sd != "outside" && sd != "center") return fail(out, "Сторона стенки: inside, outside или center");
      if (thick <= 0) return fail(out, "Толщина стенки должна быть больше нуля");
      if (taperOut != 0 || taperIn != 0) return fail(out, "Уклон вместе с тонкой стенкой пока не поддерживается");
    }
    if (extent != "distance" && extent != "through_all" && extent != "to")
      return fail(out, "Неизвестный способ длины: " + extent);
    std::vector<ProfileGroup> groups;
    std::string err;
    if (!profiles(p, &groups, &err)) return fail(out, err);
    std::string dirMode = p.value("direction", "one");
    bool flip = p.value("flip", false);
    std::string dref = p.contains("direction_ref") && p["direction_ref"].is_string() ? p["direction_ref"].get<std::string>() : "";
    double refDir[3] = {0, 0, 0};
    if (!dref.empty()) {
      if (!direction(dref, refDir, &err)) return fail(out, err);
      if (taperOut != 0 || taperIn != 0) return fail(out, "Уклон при выдавливании по направлению пока не поддерживается");
    }
    geom::ShapeP tool;
    double fnLen = 0;  // first group's extrusion length, for "functions"
    for (auto& g : groups) {
      // Extrusion direction: the sketch normal, or the chosen edge / axis / face
      // normal, turned to the sketch's front side. Lengths are measured along it.
      double dir[3] = {g.frame.n[0], g.frame.n[1], g.frame.n[2]};
      if (!dref.empty()) {
        double c = dot(refDir, g.frame.n);
        if (std::abs(c) < 1e-6) return fail(out, "Направление выдавливания лежит в плоскости профиля");
        for (int k = 0; k < 3; ++k) dir[k] = c < 0 ? -refDir[k] : refDir[k];
      }
      double d1, d2;
      double dist = num(p, "distance", 10);
      if (extent == "through_all") dist = modelSize(&g.frame);
      if (extent == "to") {  // up to a plane / planar face parallel to the sketch, or a point
        std::string tr = p.contains("to") && p["to"].is_string() ? p["to"].get<std::string>() : "";
        if (tr.empty()) return fail(out, "Выберите, до чего выдавливать");
        double tp[3];
        Frame tf;
        std::string e2;
        if (resolvePlane(tr, &tf, &e2)) {
          if (std::abs(std::abs(dot(tf.n, g.frame.n)) - 1) > 1e-6)
            return fail(out, "Плоскость «до» должна быть параллельна скетчу");
          for (int k = 0; k < 3; ++k) tp[k] = tf.o[k];
        } else if (!point(tr, tp, &e2)) {
          return fail(out, "«До»: нужна плоскость, плоская грань или точка");
        }
        double w[3] = {tp[0] - g.frame.o[0], tp[1] - g.frame.o[1], tp[2] - g.frame.o[2]};
        dist = dot(w, g.frame.n) / dot(dir, g.frame.n) * (flip ? -1 : 1);
        if (std::abs(dist) < 1e-9) return fail(out, "Цель «до» лежит в плоскости скетча");
      }
      if (dirMode == "symmetric") {
        d1 = d2 = dist / 2;
      } else if (dirMode == "two") {
        d1 = dist;
        d2 = extent == "through_all" ? dist : num(p, "distance2", 0);
      } else {
        d1 = dist;
        d2 = 0;
      }
      if (flip)
        for (double& c : dir) c = -c;
      if (d1 + d2 < 0) {  // negative length: same span [-d2, d1], described along -dir
        for (double& c : dir) c = -c;
        d1 = -d1;
        d2 = -d2;
      }
      if (std::abs(d1 + d2) < 1e-9) return fail(out, "Нулевая длина выдавливания");
      if (fnLen == 0) fnLen = d1 + d2;
      auto faces = g.build(K, &err);
      if (!faces) return fail(out, err);
      auto solid = thin ? K->thinExtrude(faces, dir, d1, d2, thick, side, "f" + std::to_string(in.id), &err)
                        : K->extrude(faces, dir, d1, d2, taperOut, taperIn, "f" + std::to_string(in.id), &err);
      if (!solid) return fail(out, err);
      if (!tool) {
        tool = solid;
      } else {
        tool = K->boolean(geom::BoolOp::Fuse, tool, solid, &err);
        if (!tool) return fail(out, err);
      }
    }
    if (tool && !groups.empty() && !applyBodyFunctions(p, groups.front().frame, fnLen, 0, tool, out)) return;
    applyOp(p, in.id, tool, out);
  }

  // A direction: straight edge, sketch line, axis, plane / planar face normal.
  bool direction(const std::string& ref, double d[3], std::string* err) {
    double o[3];
    Frame f;
    std::string e1, e2;
    bool face = isSubRef(ref, "face");
    if (face && resolvePlane(ref, &f, &e1)) {
      for (int k = 0; k < 3; ++k) d[k] = f.n[k];
      return true;
    }
    if (axis(ref, o, d, &e2)) return true;
    if (!face && resolvePlane(ref, &f, &e1)) {
      for (int k = 0; k < 3; ++k) d[k] = f.n[k];
      return true;
    }
    *err = "Направление: нужно прямое ребро, отрезок скетча, ось, плоскость или плоская грань (" + ref + ")";
    return false;
  }

  // Sweep / pattern path: sketch lines, arcs, circles and model edges.
  bool pathSegs(const json& p, std::vector<geom::Kernel::PathSeg>* out, std::string* err) {
    auto failS = [](std::string* e, const std::string& m) { *e = m; return false; };
    auto refs = strList(p, "path");
    if (refs.empty()) return failS(err, "Выберите путь");
    for (auto& r : refs) {
      geom::Kernel::PathSeg sg;
      int64_t sid, eid;
      if (parseRef2(r, "sketch", &sid, &eid)) {
        auto sit = sketches.find(sid);
        auto fit = st.sketchFrames.find(sid);
        if (sit == sketches.end() || fit == st.sketchFrames.end()) return failS(err, "Скетч пути недоступен");
        const Frame& fr = fit->second;
        auto lit = sit->second->lines.find(eid);
        auto ait = sit->second->arcs.find(eid);
        if (lit != sit->second->lines.end()) {
          auto& L = lit->second;
          sg.kind = 0;
          fr.toWorld(L[0], L[1], sg.a);
          fr.toWorld(L[2], L[3], sg.b);
        } else if (ait != sit->second->arcs.end()) {
          auto& A = ait->second;
          double cx = A[0], cy = A[1], rr = A[2], a0 = A[3], a1 = A[4];
          while (a1 <= a0) a1 += 2 * kPi;
          if (std::abs(a1 - a0 - 2 * kPi) < 1e-9) {
            sg.kind = 2;
            fr.toWorld(cx, cy, sg.a);
            for (int k = 0; k < 3; ++k) sg.m[k] = fr.n[k];
            sg.r = rr;
          } else {
            double am = (a0 + a1) / 2;
            sg.kind = 1;
            fr.toWorld(cx + rr * std::cos(a0), cy + rr * std::sin(a0), sg.a);
            fr.toWorld(cx + rr * std::cos(am), cy + rr * std::sin(am), sg.m);
            fr.toWorld(cx + rr * std::cos(a1), cy + rr * std::sin(a1), sg.b);
          }
        } else {
          return failS(err, "Путь: в скетче подходят отрезки, дуги и окружности (" + r + ")");
        }
      } else if (isSubRef(r, "edge")) {
        int64_t b;
        int ei;
        if (!resolveSubRef(K, st.bodies, r, "edge", &b, &ei, err)) return false;
        sg.kind = 3;
        sg.body = st.bodies[b];
        sg.edge = ei;
      } else {
        return failS(err, "Путь: нужны линии скетча или рёбра модели (" + r + ")");
      }
      out->push_back(std::move(sg));
    }
    return true;
  }

  // Placement frame: a plane ref + optional "position" [x, y] in its coordinates.
  bool placement(const json& p, Frame* f, std::string* err) {
    std::string pr = p.contains("plane") && p["plane"].is_string() ? p["plane"].get<std::string>() : "origin/xy";
    if (!resolvePlane(pr, f, err)) return false;
    if (p.contains("position") && p["position"].is_array() && p["position"].size() == 2) {
      double u = p["position"][0].is_number() ? p["position"][0].get<double>() : 0;
      double v = p["position"][1].is_number() ? p["position"][1].get<double>() : 0;
      for (int k = 0; k < 3; ++k) f->o[k] += u * f->x[k] + v * f->y[k];
    }
    return true;
  }

  void primitive(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err, sh = p.value("shape", "box");
    Frame f;
    if (!placement(p, &f, &err)) return fail(out, err);
    int kind;
    std::vector<double> d;
    if (sh == "box") {
      kind = 0;
      d = {num(p, "width", 10), num(p, "length", 10), num(p, "height", 10)};
      if (p.value("centered", false))
        for (int k = 0; k < 3; ++k) f.o[k] -= d[0] / 2 * f.x[k] + d[1] / 2 * f.y[k];
    } else if (sh == "cylinder") {
      kind = 1, d = {num(p, "radius", 5), num(p, "height", 10)};
    } else if (sh == "sphere") {
      kind = 2, d = {num(p, "radius", 5)};
    } else if (sh == "torus") {
      kind = 3, d = {num(p, "radius", 10), num(p, "radius2", 2)};
    } else if (sh == "cone") {
      kind = 4, d = {num(p, "radius", 5), num(p, "radius2", 0), num(p, "height", 10)};
    } else {
      return fail(out, "Неизвестный примитив: " + sh);
    }
    if (p.value("flip", false))
      for (int k = 0; k < 3; ++k) f.n[k] = -f.n[k], f.y[k] = -f.y[k];
    auto s = K->primitive(kind, f, d, "f" + std::to_string(in.id), &err);
    if (!s) return fail(out, err);
    applyOp(p, in.id, s, out);
  }

  // Faces of one body: body id + indices.
  bool facesOf(const json& p, const char* key, int64_t* body, std::vector<int>* idx, std::string* err) {
    *body = -1;
    for (auto& r : strList(p, key)) {
      int64_t b;
      int fi;
      if (!resolveSubRef(K, st.bodies, r, "face", &b, &fi, err)) return false;
      if (*body >= 0 && b != *body) {
        *err = "Грани должны быть на одном теле";
        return false;
      }
      *body = b;
      idx->push_back(fi);
    }
    if (idx->empty()) {
      *err = "Выберите грани";
      return false;
    }
    return true;
  }

  void faceOp(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err, tag = "f" + std::to_string(in.id);
    int64_t b;
    std::vector<int> faces;
    if (!facesOf(p, "faces", &b, &faces, &err)) return fail(out, err);
    geom::ShapeP r;
    if (in.type == "shell") {
      double t = num(p, "thickness", 1);
      if (t <= 0) return fail(out, "Толщина стенки должна быть больше нуля");
      r = K->shell(st.bodies[b], faces, p.value("direction", "inside") == "outside" ? -t : t, tag, &err);
    } else if (in.type == "draft") {
      Frame pl;
      std::string pr = p.contains("plane") && p["plane"].is_string() ? p["plane"].get<std::string>() : "";
      if (pr.empty()) return fail(out, "Выберите нейтральную плоскость");
      if (!resolvePlane(pr, &pl, &err)) return fail(out, err);
      if (p.value("flip", false))
        for (double& c : pl.n) c = -c;
      double a = num(p, "angle", 0);
      if (std::abs(a) >= 1.4) return fail(out, "Слишком большой угол уклона");
      r = K->draft(st.bodies[b], faces, pl, a, tag, &err);
    } else if (in.type == "thicken") {
      double t = num(p, "thickness", 1);
      if (t == 0) return fail(out, "Толщина не может быть нулевой");
      auto s = K->thicken(st.bodies[b], faces, t, p.value("direction", "one") == "symmetric", tag, &err);
      if (!s) return fail(out, err);
      return applyOp(p, in.id, s, out);
    } else {  // offset_face: planar faces pushed / pulled along their normal
      double d = num(p, "distance", 1);
      if (std::abs(d) < 1e-9) return fail(out, "Нулевое смещение");
      r = st.bodies[b];
      for (int fi : faces) {
        Frame fr;
        if (!K->facePlane(st.bodies[b], fi, &fr)) return fail(out, "Смещение грани: пока только плоские грани");
        auto prof = K->faceProfile(st.bodies[b], fi, &err);
        if (!prof) return fail(out, err);
        double dir[3] = {fr.n[0], fr.n[1], fr.n[2]};
        auto tool = K->extrude(prof, dir, std::abs(d) * (d > 0 ? 1 : 0), d < 0 ? std::abs(d) : 0, 0, 0, tag, &err);
        if (!tool) return fail(out, err);
        r = K->boolean(d > 0 ? geom::BoolOp::Fuse : geom::BoolOp::Cut, r, tool, &err);
        if (!r) return fail(out, err);
      }
    }
    if (!r) return fail(out, err);
    st.bodies[b] = r;
    out.bodies = {b};
  }

  // Cuts bodies along the rays of a light so that their shadow on the sketch
  // plane takes the shape of the chosen areas (docs/ffi-api.md, "Вырез тенью").
  void shadowCut(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    geom::ShadowCutIn c;
    c.tag = "f" + std::to_string(in.id);

    std::string lr = p.contains("light") && p["light"].is_string() ? p["light"].get<std::string>() : "";
    if (lr.empty()) return fail(out, "Выберите источник света");
    int64_t glowing = 0;  // a body that is the light itself is never cut
    bool isLight = false;
    static const std::regex fre("feature:(\\d+)");
    std::smatch m;
    if (lights_ && std::regex_match(lr, m, fre)) {
      auto it = lights_->find(std::stoll(m[1].str()));
      if (it != lights_->end() && it->second) {
        isLight = true;
        glowing = it->second->body;
        for (int k = 0; k < 3; ++k) c.light[k] = it->second->frame.o[k];
      }
    }
    if (!isLight && !point(lr, c.light, &err)) return fail(out, "Источник света недоступен: выберите источник или точку");

    std::vector<ProfileGroup> groups;
    if (!profiles(p, &groups, &err)) return fail(out, err);
    if (groups.size() != 1) return fail(out, "Области тени должны лежать на одном чертеже");
    c.plane = groups[0].frame;
    c.faces = groups[0].build(K, &err);
    if (!c.faces) return fail(out, err);
    std::string areaMode = p.value("area", "shadow");
    if (areaMode != "shadow" && areaMode != "light") return fail(out, "Область: shadow или light");
    c.around = areaMode == "shadow";

    const char* lo[3] = {"keep_left", "keep_front", "keep_bottom"};
    const char* hi[3] = {"keep_right", "keep_back", "keep_top"};
    for (int k = 0; k < 3; ++k) {
      c.keepLo[k] = num(p, lo[k]), c.keepHi[k] = num(p, hi[k]);
      if (c.keepLo[k] < 0 || c.keepHi[k] < 0) return fail(out, "Отступ нетронутой зоны не может быть меньше нуля");
    }
    std::string loose = p.value("loose", "bridge"), hang = p.value("overhangs", "supports");
    if (loose == "bridge") c.loose = geom::ShadowCutIn::Bridge;
    else if (loose == "remove") c.loose = geom::ShadowCutIn::Remove;
    else if (loose == "keep") c.loose = geom::ShadowCutIn::Keep;
    else return fail(out, "Отдельные куски: bridge, remove или keep");
    if (hang == "supports") c.hang = geom::ShadowCutIn::Supports;
    else if (hang == "bridges") c.hang = geom::ShadowCutIn::Bars;
    else if (hang == "none") c.hang = geom::ShadowCutIn::Ignore;
    else return fail(out, "Нависания: supports, bridges или none");
    c.barWidth = num(p, "bridge_width", 0.8);
    c.gap = num(p, "support_gap", 0.2);
    c.angle = num(p, "overhang_angle", kPi / 3);
    c.span = num(p, "bridge_span", 10);
    if (c.barWidth < 0.05) return fail(out, "Ширина перемычки слишком мала");
    if (c.gap < 0.01) return fail(out, "Зазор поддержки должен быть больше нуля, иначе она прирастёт");
    if (c.angle < 0.09 || c.angle > 1.5) return fail(out, "Угол нависания: от 5 до 85 градусов");
    if (c.span < 0.5) return fail(out, "Пролёт без опоры должен быть не меньше 0,5 мм");
    std::string ur = p.contains("print_up") && p["print_up"].is_string() ? p["print_up"].get<std::string>() : "origin/z";
    if (!direction(ur, c.up, &err)) return fail(out, err);
    if (p.value("print_flip", false))
      for (double& v : c.up) v = -v;

    c.wasteOnly = p.value("waste_only", false);  // set by Document::preview
    auto ids = bodyList(p, "bodies", &err);
    if (!err.empty()) return fail(out, err);
    if (ids.empty()) return fail(out, "Выберите тело, которое нужно прорезать");
    ModelState next = st;
    int bridged = 0, dropped = 0, left = 0, hanging = 0, supports = 0, bars = 0, cut = 0;
    size_t extra = 0;
    std::vector<int64_t> made;
    bool closed = false;  // the uncut margins cover a whole body
    for (int64_t b : ids) {
      if (b == glowing) return fail(out, "Это тело само светит: выберите другое тело для выреза");
      c.body = st.bodies[b];
      double bb[6];
      K->bbox(c.body, bb);
      for (int k = 0; k < 3; ++k) closed |= bb[k] + c.keepLo[k] > bb[3 + k] - c.keepHi[k] - 0.01;
      geom::ShadowCutOut r;
      if (!K->shadowCut(c, &r, &err)) return fail(out, err);
      if (c.wasteOnly && r.nothing) continue;
      out.bodies.push_back(b);
      if (r.nothing) continue;
      ++cut;
      next.bodies[b] = r.body;
      if (r.supports) {
        ++extra;
        int64_t id = pieceId(b, in.id, extra);
        next.bodies[id] = r.supports;
        next.supports.insert(id);
        made.push_back(id);
      }
      bridged += r.bridged, dropped += r.dropped, left += r.loose;
      hanging += r.hanging, supports += r.supportCount, bars += r.bars;
    }
    st = std::move(next);
    out.bodies.insert(out.bodies.end(), made.begin(), made.end());
    if (!cut) {
      out.status = "warning";
      out.message = closed ? "Вырезать нечего: отступы «не трогать» закрывают всё тело, уменьшите их"
                           : "Вырезать нечего: лучи не проходят через тело вокруг выбранной области";
      return;
    }
    std::string msg;
    auto say = [&](int n, const char* what) {
      if (n > 0) msg += (msg.empty() ? "" : ", ") + std::string(what) + ": " + std::to_string(n);
    };
    say(bridged, "перемычек для кусков");
    say(bars, "перемычек под нависаниями");
    say(supports, "поддержек");
    say(dropped, "удалено мелких кусков");
    say(left, "кусков ни на чём не держится");
    if (c.hang == geom::ShadowCutIn::Bars) say(hanging, "нависаний осталось");
    out.message = msg;
    if (left > 0 || (c.hang == geom::ShadowCutIn::Bars && hanging > 0)) out.status = "warning";
  }

  void scaleBody(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    auto ids = bodyList(p, "bodies", &err);
    if (!err.empty()) return fail(out, err);
    if (ids.empty()) return fail(out, "Выберите тела");
    double c[3] = {0, 0, 0};
    std::string pr = p.contains("point") && p["point"].is_string() ? p["point"].get<std::string>() : "origin";
    if (!point(pr, c, &err)) return fail(out, err);
    double s = num(p, "scale", 1), sx = s, sy = s, sz = s;
    if (p.value("nonuniform", false)) sx = num(p, "scale_x", 1), sy = num(p, "scale_y", 1), sz = num(p, "scale_z", 1);
    for (int64_t b : ids) {
      auto r = K->scale(st.bodies[b], c, sx, sy, sz, &err);
      if (!r) return fail(out, err);
      st.bodies[b] = r;
      out.bodies.push_back(b);
    }
  }

  void loft(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    std::vector<geom::ShapeP> secs;
    for (auto& r : strList(p, "profiles")) {
      std::vector<ProfileGroup> g;
      json one = {{"profiles", {r}}};
      if (!profiles(one, &g, &err)) return fail(out, err);
      auto f = g[0].build(K, &err);
      if (!f) return fail(out, err);
      secs.push_back(f);
    }
    if (secs.size() < 2) return fail(out, "Выберите минимум два профиля по порядку");
    auto s = K->loft(secs, p.value("ruled", false), p.value("closed", false), "f" + std::to_string(in.id), &err);
    if (!s) return fail(out, err);
    applyOp(p, in.id, s, out);
  }

  void hole(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    // Centres: points of the placement sketch (all standalone points, or the listed ones).
    int64_t sid = p.contains("sketch") && p["sketch"].is_number_integer() ? p["sketch"].get<int64_t>() : 0;
    auto sit = sketches.find(sid);
    auto fit = st.sketchFrames.find(sid);
    if (!sid || sit == sketches.end() || fit == st.sketchFrames.end())
      return fail(out, "Выберите скетч с точками центров отверстий");
    const Frame& fr = fit->second;
    std::vector<std::array<double, 2>> pts;
    auto listed = strList(p, "points");
    for (auto& r : listed) {
      int64_t s2, pid;
      if (!parseRef2(r, "sketch", &s2, &pid) || s2 != sid || !sit->second->points.count(pid))
        return fail(out, "Точка центра не найдена: " + r);
      pts.push_back(sit->second->points.at(pid));
    }
    if (listed.empty())
      for (auto& [pid, xy] : sit->second->points) pts.push_back(xy);
    if (pts.empty()) return fail(out, "В скетче нет точек: поставьте точки центров");
    double dia = num(p, "diameter", 5);
    std::string ext = p.value("extent", "distance");
    double depth = ext == "through_all" ? modelSize(&fr) : num(p, "depth", 10);
    std::string ty = p.value("type", "simple");
    double cbd = 0, cbh = 0, csd = 0, csa = 0;
    if (ty == "counterbore") cbd = num(p, "cb_diameter", dia * 1.6), cbh = num(p, "cb_depth", dia / 2);
    else if (ty == "countersink") csd = num(p, "cs_diameter", dia * 2), csa = num(p, "cs_angle", 1.5708);
    else if (ty != "simple") return fail(out, "Тип отверстия: simple, counterbore или countersink");
    if (ty == "counterbore" && (cbd <= dia || cbh <= 0)) return fail(out, "Цековка: диаметр больше отверстия, глубина больше нуля");
    if (ty == "countersink" && csd <= dia) return fail(out, "Зенковка: диаметр больше отверстия");
    double tip = ext == "through_all" ? 0 : num(p, "tip_angle", 0);
    double d[3] = {-fr.n[0], -fr.n[1], -fr.n[2]};
    if (p.value("flip", false))
      for (double& c : d) c = -c;
    geom::ShapeP tool;
    for (auto& xy : pts) {
      double o[3];
      fr.toWorld(xy[0], xy[1], o);
      auto t = K->holeTool(o, d, dia, depth, tip, cbd, cbh, csd, csa, &err);
      if (!t) return fail(out, err);
      tool = tool ? K->boolean(geom::BoolOp::Fuse, tool, t, &err) : t;
      if (!tool) return fail(out, err);
    }
    json q = p;
    q["operation"] = "cut";
    applyOp(q, in.id, tool, out);
  }

  void coilPipe(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err, tag = "f" + std::to_string(in.id);
    geom::ShapeP s;
    if (in.type == "coil") {
      Frame f;
      if (!placement(p, &f, &err)) return fail(out, err);
      s = K->coil(f, num(p, "diameter", 20) / 2, num(p, "pitch", 5), num(p, "turns", 5), num(p, "section", 2) / 2, tag,
                  &err);
    } else {
      std::vector<geom::Kernel::PathSeg> path;
      if (!pathSegs(p, &path, &err)) return fail(out, err);
      s = K->pipe(path, num(p, "diameter", 5) / 2, num(p, "inner_diameter", 0) / 2, tag, &err);
    }
    if (!s) return fail(out, err);
    applyOp(p, in.id, s, out);
  }

  // Sweep along a path of sketch curves and / or model edges.
  void sweep(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::vector<ProfileGroup> groups;
    std::string err;
    if (!profiles(p, &groups, &err)) return fail(out, err);
    std::vector<geom::Kernel::PathSeg> path;
    if (!pathSegs(p, &path, &err)) return fail(out, err);
    geom::ShapeP tool;
    for (auto& g : groups) {
      auto faces = g.build(K, &err);
      if (!faces) return fail(out, err);
      auto solid = K->sweepAlong(faces, path, "f" + std::to_string(in.id), &err);
      if (!solid) return fail(out, err);
      tool = tool ? K->boolean(geom::BoolOp::Fuse, tool, solid, &err) : solid;
      if (!tool) return fail(out, err);
    }
    applyOp(p, in.id, tool, out);
  }

  bool axis(const std::string& ref, double o[3], double d[3], std::string* err) {
    for (int k = 0; k < 3; ++k) o[k] = d[k] = 0;
    {
      std::string part;
      Frame u;
      if (ucsPart(ref, &part, &u) && (part == "x" || part == "y" || part == "z")) {
        const double* v = part == "x" ? u.x : part == "y" ? u.y : u.n;
        for (int k = 0; k < 3; ++k) o[k] = u.o[k], d[k] = v[k];
        return true;
      }
    }
    if (ref == "origin/x") return d[0] = 1, true;
    if (ref == "origin/y") return d[1] = 1, true;
    if (ref == "origin/z") return d[2] = 1, true;
    int64_t sid, eid;
    if (parseRef2(ref, "sketch", &sid, &eid)) {
      auto sit = sketches.find(sid);
      auto fit = st.sketchFrames.find(sid);
      if (sit == sketches.end() || fit == st.sketchFrames.end()) {
        *err = "Скетч оси недоступен";
        return false;
      }
      auto lit = sit->second->lines.find(eid);
      if (lit == sit->second->lines.end()) {
        auto ait = sit->second->arcs.find(eid);  // arc / circle: its axis through the centre
        if (ait == sit->second->arcs.end()) {
          *err = "Ось: в скетче подходят отрезок, дуга или окружность";
          return false;
        }
        fit->second.toWorld(ait->second[0], ait->second[1], o);
        for (int k = 0; k < 3; ++k) d[k] = fit->second.n[k];
        return true;
      }
      auto& L = lit->second;
      double a[3], b[3];
      fit->second.toWorld(L[0], L[1], a);
      fit->second.toWorld(L[2], L[3], b);
      double len = std::sqrt((b[0] - a[0]) * (b[0] - a[0]) + (b[1] - a[1]) * (b[1] - a[1]) + (b[2] - a[2]) * (b[2] - a[2]));
      if (len < 1e-9) {
        *err = "Ось нулевой длины";
        return false;
      }
      for (int k = 0; k < 3; ++k) {
        o[k] = a[k];
        d[k] = (b[k] - a[k]) / len;
      }
      return true;
    }
    static const std::regex fre("feature:(\\d+)");
    std::smatch m;
    if (std::regex_match(ref, m, fre)) {
      auto it = st.axes.find(std::stoll(m[1].str()));
      if (it == st.axes.end()) {
        *err = "Опорная ось недоступна";
        return false;
      }
      for (int k = 0; k < 3; ++k) o[k] = it->second[k], d[k] = it->second[3 + k];
      return true;
    }
    int64_t b;
    int ii;
    if (K && isSubRef(ref, "edge")) {
      if (!resolveSubRef(K, st.bodies, ref, "edge", &b, &ii, err)) return false;
      double r;
      if (K->edgeLine(st.bodies[b], ii, o, d) || K->edgeCircle(st.bodies[b], ii, o, d, &r)) return true;
      *err = "Ось: ребро должно быть прямым или дугой окружности";
      return false;
    }
    if (K && isSubRef(ref, "face")) {
      if (!resolveSubRef(K, st.bodies, ref, "face", &b, &ii, err)) return false;
      if (K->faceAxis(st.bodies[b], ii, o, d)) return true;
      *err = "Ось: грань должна быть цилиндрической, конической, сферической или тором";
      return false;
    }
    *err = ref.empty() ? "Выберите ось" : "Ось не найдена: " + ref;
    return false;
  }

  bool point(const std::string& ref, double p[3], std::string* err) {
    if (ref == "origin") return p[0] = p[1] = p[2] = 0, true;
    {
      std::string part;
      Frame u;
      if (ucsPart(ref, &part, &u) && part == "o") {
        for (int k = 0; k < 3; ++k) p[k] = u.o[k];
        return true;
      }
    }
    if (K && isSubRef(ref, "vertex")) {
      int64_t vb;
      int vi;
      if (!resolveSubRef(K, st.bodies, ref, "vertex", &vb, &vi, err)) return false;
      return K->vertexPos(st.bodies[vb], vi, p);
    }
    static const std::regex fre("feature:(\\d+)");
    std::smatch m;
    if (std::regex_match(ref, m, fre)) {
      auto it = st.points.find(std::stoll(m[1].str()));
      if (it == st.points.end()) {
        *err = "Опорная точка недоступна";
        return false;
      }
      for (int k = 0; k < 3; ++k) p[k] = it->second[k];
      return true;
    }
    int64_t b, i;
    if (K && isSubRef(ref, "edge")) {
      int ii;
      if (!resolveSubRef(K, st.bodies, ref, "edge", &b, &ii, err)) return false;
      double n[3], r;
      if (K->edgeCircle(st.bodies[b], ii, p, n, &r)) return true;
    }
    if (parseRef2(ref, "sketch", &b, &i)) {  // sketch line: its midpoint
      double o[3], d[3];
      auto sit = sketches.find(b);
      auto fit = st.sketchFrames.find(b);
      if (sit != sketches.end() && fit != st.sketchFrames.end()) {
        auto lit = sit->second->lines.find(i);
        if (lit != sit->second->lines.end()) {
          auto& L = lit->second;
          fit->second.toWorld((L[0] + L[2]) / 2, (L[1] + L[3]) / 2, p);
          (void)o, (void)d;
          return true;
        }
      }
    }
    *err = "Точка не найдена: " + ref + " (подходят начало координат, опорная точка, круговое ребро)";
    return false;
  }

  static double dot(const double a[3], const double b[3]) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
  static void cross(const double a[3], const double b[3], double r[3]) {
    r[0] = a[1] * b[2] - a[2] * b[1];
    r[1] = a[2] * b[0] - a[0] * b[2];
    r[2] = a[0] * b[1] - a[1] * b[0];
  }
  static bool normalize(double v[3]) {
    double l = std::sqrt(dot(v, v));
    if (l < 1e-12) return false;
    for (int k = 0; k < 3; ++k) v[k] /= l;
    return true;
  }

  bool curveClosest(const std::string& ref, const double p[3], double q[3], double t[3], std::string* err) {
    if (K && isSubRef(ref, "edge")) {
      int64_t b;
      int e;
      if (!resolveSubRef(K, st.bodies, ref, "edge", &b, &e, err)) return false;
      if (K->edgeClosest(st.bodies[b], e, p, q, t)) return true;
      *err = "Не удалось найти точку на ребре";
      return false;
    }
    int64_t sid, eid;
    if (parseRef2(ref, "sketch", &sid, &eid)) {
      auto sit = sketches.find(sid);
      auto fit = st.sketchFrames.find(sid);
      if (sit == sketches.end() || fit == st.sketchFrames.end()) {
        *err = "Скетч недоступен";
        return false;
      }
      const Frame& fr = fit->second;
      double w[3] = {p[0] - fr.o[0], p[1] - fr.o[1], p[2] - fr.o[2]};
      double u = dot(w, fr.x), v = dot(w, fr.y);
      auto lit = sit->second->lines.find(eid);
      auto ait = sit->second->arcs.find(eid);
      double qu, qv, tu, tv;
      if (lit != sit->second->lines.end()) {
        auto& L = lit->second;
        double dx = L[2] - L[0], dy = L[3] - L[1], len2 = dx * dx + dy * dy;
        if (len2 < 1e-18) return *err = "Отрезок нулевой длины", false;
        double s = std::clamp(((u - L[0]) * dx + (v - L[1]) * dy) / len2, 0.0, 1.0);
        qu = L[0] + s * dx, qv = L[1] + s * dy;
        double l = std::sqrt(len2);
        tu = dx / l, tv = dy / l;
      } else if (ait != sit->second->arcs.end()) {
        auto& A = ait->second;
        double a = std::atan2(v - A[1], u - A[0]);
        qu = A[0] + A[2] * std::cos(a), qv = A[1] + A[2] * std::sin(a);
        tu = -std::sin(a), tv = std::cos(a);
      } else {
        *err = "Кривая не найдена: " + ref;
        return false;
      }
      fr.toWorld(qu, qv, q);
      for (int k = 0; k < 3; ++k) t[k] = tu * fr.x[k] + tv * fr.y[k];
      return true;
    }
    *err = "Нужно ребро модели или линия скетча";
    return false;
  }

  // User coordinate system: origin + optional X and Z directions.
  // A picture lying on a plane as a reference: not geometry, st is left alone. The frame is that
  // of its plane; the place on it is worked out where it is asked for (Document::pictures).
  void image(const FIn& in, FeatureOut& out) {
    std::string err;
    const auto it = in.p.find("plane");
    Frame f;
    if (!resolvePlane(it != in.p.end() && it->is_string() ? it->get<std::string>() : "origin/xy", &f, &err)) return fail(out, err);
    if (!(num(in.p, "width", 100) > 0)) return fail(out, "Ширина картинки должна быть больше нуля");
    out.frame = f;
    out.frameOk = true;
  }

  void ucs(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    double o[3] = {0, 0, 0}, z[3] = {0, 0, 1}, x[3] = {1, 0, 0};
    auto str = [&](const char* k) { return p.contains(k) && p[k].is_string() ? p[k].get<std::string>() : ""; };
    if (!str("origin").empty() && !point(str("origin"), o, &err)) return fail(out, err);
    if (!str("z").empty() && !direction(str("z"), z, &err)) return fail(out, err);
    if (!str("x").empty() && !direction(str("x"), x, &err)) return fail(out, err);
    if (!normalize(z)) return fail(out, "Нулевая ось Z");
    double dz = dot(x, z);
    for (int k = 0; k < 3; ++k) x[k] -= dz * z[k];
    if (!normalize(x)) {  // X along Z: pick any perpendicular
      double h[3] = {std::abs(z[0]) < 0.9 ? 1.0 : 0.0, std::abs(z[0]) < 0.9 ? 0.0 : 1.0, 0};
      double d2 = dot(h, z);
      for (int k = 0; k < 3; ++k) x[k] = h[k] - d2 * z[k];
      normalize(x);
    }
    if (p.value("flip_x", false))
      for (double& c : x) c = -c;
    Frame f = frameFrom(o, z, x);
    st.planes[in.id] = f;
    st.axes[in.id] = {o[0], o[1], o[2], z[0], z[1], z[2]};
    st.points[in.id] = {o[0], o[1], o[2]};
    out.frame = f;
    out.frameOk = true;
  }

  void axisFeature(const FIn& in, FeatureOut& out) {
    std::string mode = in.p.value("mode", "two_points");
    auto refs = strList(in.p, "refs");
    double o[3] = {0, 0, 0}, d[3] = {0, 0, 1};
    std::string err;
    if ((mode == "edge" || mode == "cylinder") && refs.size() == 1) {
      if (!axis(refs[0], o, d, &err)) return fail(out, err);
    } else if (mode == "two_points" && refs.size() == 2) {
      double a[3], b[3];
      if (!point(refs[0], a, &err) || !point(refs[1], b, &err)) return fail(out, err);
      for (int k = 0; k < 3; ++k) o[k] = a[k], d[k] = b[k] - a[k];
      if (!normalize(d)) return fail(out, "Точки совпадают");
    } else if (mode == "two_planes" && refs.size() == 2) {
      Frame p1, p2;
      if (!resolvePlane(refs[0], &p1, &err) || !resolvePlane(refs[1], &p2, &err)) return fail(out, err);
      cross(p1.n, p2.n, d);
      if (!normalize(d)) return fail(out, "Плоскости параллельны");
      // point on both planes closest to p1.o: solve with the third plane through p1.o along d
      double h1 = dot(p1.n, p1.o), h2 = dot(p2.n, p2.o), h3 = dot(d, p1.o);
      double c23[3], c31[3], c12[3];
      cross(p2.n, d, c23);
      cross(d, p1.n, c31);
      cross(p1.n, p2.n, c12);
      double det = dot(p1.n, c23);
      for (int k = 0; k < 3; ++k) o[k] = (h1 * c23[k] + h2 * c31[k] + h3 * c12[k]) / det;
    } else if (mode == "normal_at_point" && refs.size() == 2) {
      Frame pl;
      if (!resolvePlane(refs[0], &pl, &err) || !point(refs[1], o, &err)) return fail(out, err);
      for (int k = 0; k < 3; ++k) d[k] = pl.n[k];
    } else {
      return fail(out, "Ось: способ «" + mode + "» с такими ссылками не поддерживается");
    }
    st.axes[in.id] = {o[0], o[1], o[2], d[0], d[1], d[2]};
    Frame f;
    for (int k = 0; k < 3; ++k) f.o[k] = o[k], f.x[k] = d[k];
    double ref[3] = {std::abs(d[2]) < 0.9 ? 0.0 : 1.0, 0, std::abs(d[2]) < 0.9 ? 1.0 : 0.0}, y[3];
    cross(d, ref, y);
    normalize(y);
    for (int k = 0; k < 3; ++k) f.y[k] = y[k];
    out.frame = f;
    out.frameOk = true;
  }

  // Light source (0.32): not geometry, st is left alone.
  void lightSource(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    auto ref = [&](const char* key) {
      return p.contains(key) && p[key].is_string() ? p[key].get<std::string>() : std::string();
    };
    auto l = std::make_shared<light::Light>();
    l->id = in.id;
    l->kind = p.value("kind", "led");
    l->preset = ref("preset");
    l->on = p.value("on", true);
    l->lumens = num(p, "lumens", 10);
    if (!(l->lumens >= 0)) return fail(out, "Световой поток не может быть отрицательным");
    if (uint32_t c = paint::parseColor(ref("color"))) l->rgb = c >> 8;
    else return fail(out, "Цвет света: ожидается #RRGGBB");
    l->screenSize = num(p, "screen_size", 0);
    if (!(l->screenSize >= 0)) return fail(out, "Размер экрана не может быть отрицательным");

    if (l->kind == "object") {
      l->shape = light::Light::Body;
      std::string br = ref("body");
      int64_t b = 0;
      if (br.empty()) return fail(out, "Выберите тело, которое станет источником света");
      if (!parseBodyRef(br, &b) || !st.bodies.count(b)) return fail(out, "Тело источника света не найдено");
      l->body = b;
      BodyMesh m;
      K->mesh(st.bodies[b], 0.5, 0.5, &m);
      if (!light::meshCentre(m, l->frame.o, &l->radius)) return fail(out, "У тела нет поверхности");
      l->beam = 2 * light::kPi;
    } else if (l->kind == "led" || l->kind == "candle") {
      static const std::map<std::string, light::Light::Shape> shapes = {{"disc", light::Light::Disc},
                                                                        {"rect", light::Light::Rect},
                                                                        {"sphere", light::Light::Sphere},
                                                                        {"cylinder", light::Light::Cylinder}};
      auto sh = shapes.find(p.value("shape", "disc"));
      if (sh == shapes.end()) return fail(out, "Неизвестная форма источника света");
      l->shape = sh->second;
      l->diameter = num(p, "diameter", 0);
      l->width = num(p, "width", 0);
      l->length = num(p, "length", 0);
      l->beam = num(p, "beam", l->beam);
      l->holderDiameter = num(p, "holder_diameter", 0);
      l->holderHeight = num(p, "holder_height", 0);
      if (l->diameter < 0 || l->width < 0 || l->length < 0 || l->holderDiameter < 0 || l->holderHeight < 0)
        return fail(out, "Размеры источника света не могут быть отрицательными");
      if (!(l->beam > 0) || l->beam > 2 * light::kPi + 1e-9) return fail(out, "Угол света должен быть от 0 до 360°");
      Frame f;
      std::string pl = ref("plane"), pt = ref("point");
      if (!resolvePlane(pl.empty() ? "origin/xy" : pl, &f, &err)) return fail(out, err);
      if (!pt.empty() && !point(pt, f.o, &err)) return fail(out, err);
      l->place = f;
      double u = num(p, "x", 0), v = num(p, "y", 0), h = num(p, "height", 0);
      for (int k = 0; k < 3; ++k) f.o[k] += u * f.x[k] + v * f.y[k] + h * f.n[k];
      if (l->kind != "candle" && p.value("flip", false))  // shines back at the plane
        for (int k = 0; k < 3; ++k) f.n[k] = -f.n[k], f.y[k] = -f.y[k];
      // Turn about the plane normal, then tilt away from it.
      auto spin = [](double* a, double* b, double t) {
        for (int k = 0; k < 3; ++k) {
          double x = a[k], y = b[k];
          a[k] = x * std::cos(t) + y * std::sin(t);
          b[k] = y * std::cos(t) - x * std::sin(t);
        }
      };
      spin(f.x, f.y, num(p, "turn", 0));
      spin(f.n, f.x, num(p, "tilt", 0));
      using L = light::Light;
      double up = l->shape == L::Cylinder ? l->length / 2 : l->shape == L::Sphere ? l->diameter / 2 : 0;
      if (l->holderDiameter > 0 && l->holderHeight > 0) {
        // Placed by the bottom of the holder: a candle stands on its plane.
        l->holderGap = up;
        for (int k = 0; k < 3; ++k) f.o[k] += f.n[k] * (l->holderHeight + up);
      }
      l->frame = f;
      l->radius = l->shape == L::Rect       ? std::hypot(l->width, l->length) / 2
                  : l->shape == L::Cylinder ? std::hypot(l->diameter, l->length) / 2
                                            : l->diameter / 2;
    } else {
      return fail(out, "Неизвестный вид источника света: " + l->kind);
    }
    std::string sr = ref("screen");
    if (!resolvePlane(sr.empty() ? "origin/xy" : sr, &l->screen, &err)) return fail(out, "Экран: " + err);
    out.light = l;
  }

  void pointFeature(const FIn& in, FeatureOut& out) {
    std::string mode = in.p.value("mode", "vertex");
    auto refs = strList(in.p, "refs");
    double p[3];
    std::string err;
    if ((mode == "center" || mode == "vertex") && refs.size() == 1) {
      if (!point(refs[0], p, &err)) return fail(out, err);
    } else if (mode == "edge_plane" && refs.size() == 2) {
      double o[3], d[3];
      Frame pl;
      if (!axis(refs[0], o, d, &err) || !resolvePlane(refs[1], &pl, &err)) return fail(out, err);
      double den = dot(d, pl.n);
      if (std::abs(den) < 1e-12) return fail(out, "Ось параллельна плоскости");
      double diff[3] = {pl.o[0] - o[0], pl.o[1] - o[1], pl.o[2] - o[2]};
      double t = dot(diff, pl.n) / den;
      for (int k = 0; k < 3; ++k) p[k] = o[k] + t * d[k];
    } else if (mode == "two_edges" && refs.size() == 2) {
      double o1[3], d1[3], o2[3], d2[3];
      if (!axis(refs[0], o1, d1, &err) || !axis(refs[1], o2, d2, &err)) return fail(out, err);
      double w[3] = {o1[0] - o2[0], o1[1] - o2[1], o1[2] - o2[2]};
      double b = dot(d1, d2), dd = dot(d1, w), e = dot(d2, w), den = 1 - b * b;
      if (den < 1e-12) return fail(out, "Прямые параллельны");
      double s = (b * e - dd) / den, t = (e - b * dd) / den;
      for (int k = 0; k < 3; ++k) p[k] = ((o1[k] + s * d1[k]) + (o2[k] + t * d2[k])) / 2;
    } else if (mode == "three_planes" && refs.size() == 3) {
      Frame a, b, c;
      if (!resolvePlane(refs[0], &a, &err) || !resolvePlane(refs[1], &b, &err) || !resolvePlane(refs[2], &c, &err))
        return fail(out, err);
      double c23[3], c31[3], c12[3];
      cross(b.n, c.n, c23);
      cross(c.n, a.n, c31);
      cross(a.n, b.n, c12);
      double det = dot(a.n, c23);
      if (std::abs(det) < 1e-9) return fail(out, "Плоскости не пересекаются в одной точке");
      double h1 = dot(a.n, a.o), h2 = dot(b.n, b.o), h3 = dot(c.n, c.o);
      for (int k = 0; k < 3; ++k) p[k] = (h1 * c23[k] + h2 * c31[k] + h3 * c12[k]) / det;
    } else if (mode == "along_path" && !refs.empty()) {
      std::vector<geom::Kernel::PathSeg> path;
      json pp = {{"path", refs}};
      double t[3];
      if (!pathSegs(pp, &path, &err) || !K->pathPoint(path, num(in.p, "fraction", 0), p, t, &err)) return fail(out, err);
    } else {
      return fail(out, "Точка: способ «" + mode + "» с такими ссылками не поддерживается");
    }
    st.points[in.id] = {p[0], p[1], p[2]};
    Frame f;
    for (int k = 0; k < 3; ++k) f.o[k] = p[k];
    out.frame = f;
    out.frameOk = true;
  }

  void revolve(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::vector<ProfileGroup> groups;
    std::string err;
    if (!profiles(p, &groups, &err)) return fail(out, err);
    double o[3], d[3];
    if (!axis(p.contains("axis") && p["axis"].is_string() ? p["axis"].get<std::string>() : "", o, d, &err))
      return fail(out, err);
    std::string at = p.value("angle_type", "full");
    double a1 = 2 * kPi, a2 = 0;
    if (at == "angle") a1 = num(p, "angle", 2 * kPi);
    if (at == "two") {
      a1 = num(p, "angle", kPi);
      a2 = num(p, "angle2", 0);
    }
    if (at == "range") {  // body between start_angle and end_angle, measured from the profile
      a1 = num(p, "end_angle", kPi / 2);
      a2 = -num(p, "start_angle", 0);
    } else if (at != "full" && at != "angle" && at != "two") {
      return fail(out, "Неизвестный тип угла: " + at);
    }
    if (p.value("reverse", false))
      for (double& c : d) c = -c;
    if (a1 + a2 < 0) {  // negative sweep: same span, described around -axis
      for (double& c : d) c = -c;
      a1 = -a1;
      a2 = -a2;
    }
    if (a1 + a2 > 2 * kPi + 1e-9) return fail(out, "Угол вращения больше 360°");
    if (a1 + a2 < 1e-9) return fail(out, "Нулевой угол вращения");
    geom::ShapeP tool;
    for (auto& g : groups) {
      auto faces = g.build(K, &err);
      if (!faces) return fail(out, err);
      auto solid = K->revolve(faces, o, d, a1, a2, "f" + std::to_string(in.id), &err);
      if (!solid) return fail(out, err);
      tool = tool ? K->boolean(geom::BoolOp::Fuse, tool, solid, &err) : solid;
      if (!tool) return fail(out, err);
    }
    if (tool && !groups.empty() && !applyBodyFunctions(p, groups.front().frame, 0, a1, tool, out)) return;
    applyOp(p, in.id, tool, out);
  }

  void boolean(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    auto tgt = bodyList(p, "target", &err);
    if (!err.empty()) return fail(out, err);
    if (tgt.size() != 1) return fail(out, "Выберите целевое тело");
    auto tools = bodyList(p, "tools", &err);
    if (!err.empty()) return fail(out, err);
    tools.erase(std::remove(tools.begin(), tools.end(), tgt[0]), tools.end());
    if (tools.empty()) return fail(out, "Выберите тела-инструменты");
    std::string op = p.value("operation", "join");
    auto bop = op == "join" ? geom::BoolOp::Fuse : op == "cut" ? geom::BoolOp::Cut : op == "intersect" ? geom::BoolOp::Common : (geom::BoolOp)-1;
    if ((int)bop < 0) return fail(out, "Неизвестная операция: " + op);
    geom::ShapeP acc = st.bodies[tgt[0]];
    for (int64_t t : tools) {
      acc = K->boolean(bop, acc, st.bodies[t], &err);
      if (!acc) return fail(out, err);
    }
    if (op == "join")
      for (int64_t t : tools)
        if (!st.supports.count(t)) st.supports.erase(tgt[0]);  // now a part of the model
    if (!p.value("keep_tools", false))
      for (int64_t t : tools) st.bodies.erase(t);
    if (K->isEmpty(acc)) {
      st.bodies.erase(tgt[0]);
      out.status = "warning";
      out.message = "Результат пуст: тело удалено";
    } else {
      st.bodies[tgt[0]] = acc;
    }
    out.bodies = {tgt[0]};
  }

  void blend(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    bool fil = in.type == "fillet";
    if (!fil && p.value("mode", "distance") != "distance") return fail(out, "Этот вид фаски появится позже");
    if (!strList(p, "faces").empty()) return fail(out, "Выбор граней для скругления появится позже; выберите рёбра");
    std::map<int64_t, std::vector<int>> byBody;
    for (auto& r : strList(p, "edges")) {
      int64_t b;
      int e;
      std::string rerr;
      if (!resolveSubRef(K, st.bodies, r, "edge", &b, &e, &rerr)) return fail(out, rerr);
      byBody[b].push_back(e);
    }
    if (byBody.empty()) return fail(out, "Выберите рёбра");
    double v = num(p, fil ? "radius" : "distance", 1);
    if (v <= 0) return fail(out, fil ? "Радиус должен быть больше нуля" : "Размер фаски должен быть больше нуля");
    std::string err;
    std::map<int64_t, geom::ShapeP> res;
    for (auto& [b, edges] : byBody) {
      auto r = fil ? K->fillet(st.bodies[b], edges, v, "f" + std::to_string(in.id), &err)
                   : K->chamfer(st.bodies[b], edges, v, "f" + std::to_string(in.id), &err);
      if (!r) return fail(out, err);
      res[b] = r;
    }
    for (auto& [b, r] : res) {
      st.bodies[b] = r;
      out.bodies.push_back(b);
    }
  }

  void moveBody(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    auto ids = bodyList(p, "bodies", &err);
    if (!err.empty()) return fail(out, err);
    if (ids.empty()) return fail(out, "Выберите тела");
    double m[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    if (p.contains("matrix") && p["matrix"].is_array() && p["matrix"].size() == 16) {
      for (int k = 0; k < 16; ++k) m[k] = p["matrix"][k].is_number() ? p["matrix"][k].get<double>() : 0;
    } else {
      double t[3] = {0, 0, 0};
      if (p.contains("translate") && p["translate"].is_array())
        for (int k = 0; k < 3 && k < (int)p["translate"].size(); ++k)
          t[k] = p["translate"][k].is_number() ? p["translate"][k].get<double>() : 0;
      double ang = num(p, "angle");
      if (ang != 0 && p.contains("rotate_axis") && p["rotate_axis"].is_string()) {
        double o[3], d[3];
        if (!axis(p["rotate_axis"].get<std::string>(), o, d, &err)) return fail(out, err);
        double c = std::cos(ang), s = std::sin(ang), C = 1 - c;
        double R[3][3] = {{c + d[0] * d[0] * C, d[0] * d[1] * C - d[2] * s, d[0] * d[2] * C + d[1] * s},
                          {d[1] * d[0] * C + d[2] * s, c + d[1] * d[1] * C, d[1] * d[2] * C - d[0] * s},
                          {d[2] * d[0] * C - d[1] * s, d[2] * d[1] * C + d[0] * s, c + d[2] * d[2] * C}};
        for (int r = 0; r < 3; ++r) {
          double ro = 0;
          for (int k = 0; k < 3; ++k) {
            m[r * 4 + k] = R[r][k];
            ro += R[r][k] * o[k];
          }
          m[r * 4 + 3] = o[r] - ro;  // rotate about o
        }
      }
      for (int r = 0; r < 3; ++r) m[r * 4 + 3] += t[r];
    }
    bool copy = p.value("copy", false);
    if (copy && ids.size() > 1) return fail(out, "Копирование нескольких тел сразу появится позже");
    for (int64_t id : ids) {
      auto r = K->transform(st.bodies[id], m, &err);
      if (!r) return fail(out, err);
      int64_t dst = copy ? in.id : id;
      st.bodies[dst] = r;
      if (st.supports.count(id)) st.supports.insert(dst);
      out.bodies.push_back(dst);
    }
  }

  // Body ids of split pieces: the first keeps the body's id, the second gets
  // the feature id, further ones a derived id (stable for the same order).
  static int64_t pieceId(int64_t body, int64_t fid, size_t k) {
    if (k == 0) return body;
    if (k == 1) return fid;
    return (int64_t(1) << 40) + fid * 1024 + (int64_t)k;
  }

  void splitBody(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string bref = p.contains("body") && p["body"].is_string() ? p["body"].get<std::string>() : "";
    std::string tref = p.contains("tool") && p["tool"].is_string() ? p["tool"].get<std::string>() : "";
    int64_t bid;
    if (!parseBodyRef(bref, &bid) || !st.bodies.count(bid)) return fail(out, bref.empty() ? "Выберите тело" : "Тело не найдено: " + bref);
    if (tref.empty()) return fail(out, "Выберите плоскость, грань или тело-инструмент");
    std::string err;
    std::vector<geom::ShapeP> pieces;
    int64_t tid;
    if (parseBodyRef(tref, &tid)) {
      if (!st.bodies.count(tid)) return fail(out, "Тело-инструмент не найдено: " + tref);
      if (tid == bid) return fail(out, "Тело не может разделять само себя");
      pieces = K->split(st.bodies[bid], st.bodies[tid], nullptr, "f" + std::to_string(in.id), &err);
    } else {
      Frame pl;
      if (!resolvePlane(tref, &pl, &err)) return fail(out, err);
      pieces = K->split(st.bodies[bid], nullptr, &pl, "f" + std::to_string(in.id), &err);
    }
    if (pieces.empty()) return fail(out, err);
    st.bodies.erase(bid);
    for (size_t k = 0; k < pieces.size(); ++k) {
      int64_t id = pieceId(bid, in.id, k);
      st.bodies[id] = pieces[k];
      if (st.supports.count(bid)) st.supports.insert(id);
      out.bodies.push_back(id);
    }
  }

  // Rigid motion as a row-major 4x4 (rotation about axis o,d by a, then + t).
  static void rigid(const double o[3], const double d[3], double a, const double t[3], double m[16]) {
    double c = std::cos(a), s = std::sin(a), C = 1 - c;
    double R[3][3] = {{c + d[0] * d[0] * C, d[0] * d[1] * C - d[2] * s, d[0] * d[2] * C + d[1] * s},
                      {d[1] * d[0] * C + d[2] * s, c + d[1] * d[1] * C, d[1] * d[2] * C - d[0] * s},
                      {d[2] * d[0] * C - d[1] * s, d[2] * d[1] * C + d[0] * s, c + d[2] * d[2] * C}};
    for (int r = 0; r < 4; ++r)
      for (int k = 0; k < 4; ++k) m[r * 4 + k] = r == k ? 1 : 0;
    for (int r = 0; r < 3; ++r) {
      double ro = 0;
      for (int k = 0; k < 3; ++k) {
        m[r * 4 + k] = R[r][k];
        ro += R[r][k] * o[k];
      }
      m[r * 4 + 3] = o[r] - ro + t[r];
    }
  }

  // Row-major 3x4 affine product: out = A * B.
  static void mul(const double A[16], const double B[16], double out[16]) {
    double r[16] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1};
    for (int i = 0; i < 3; ++i) {
      for (int j = 0; j < 4; ++j) {
        double v = 0;
        for (int k = 0; k < 3; ++k) v += A[i * 4 + k] * B[k * 4 + j];
        r[i * 4 + j] = v + (j == 3 ? A[i * 4 + 3] : 0);
      }
    }
    for (int i = 0; i < 16; ++i) out[i] = r[i];
  }

  // Body patterns and mirror: copies as new bodies (derived ids) or joined
  // into each source body. 0.28: per-copy functions (scale, angle, x/y/z
  // offset) and one boolean for all joined copies.
  void pattern(const FIn& in, FeatureOut& out) {
    const json& p = in.p;
    std::string err;
    auto ids = bodyList(p, "bodies", &err);
    if (!err.empty()) return fail(out, err);
    if (ids.empty()) return fail(out, "Выберите тела");
    std::string op = p.value("operation", "new");
    if (op != "new" && op != "join") return fail(out, "Операция массива: new или join");
    // Copies per source body: a list of transforms (or a mirror), their variables
    // and the axis a copy turns about with the "angle" function.
    std::vector<std::array<double, 16>> moves;
    std::vector<ArrayVars> vars;
    double modAxis[3] = {0, 0, 1};
    bool mirror = in.type == "mirror_body";
    const int kMax = 2000;
    Frame mpl;
    if (mirror) {
      std::string pref = p.contains("plane") && p["plane"].is_string() ? p["plane"].get<std::string>() : "";
      if (!resolvePlane(pref, &mpl, &err)) return fail(out, err);
    } else if (in.type == "pattern_linear") {
      auto dirOf = [&](const char* key, double d[3]) {
        double o[3];
        std::string r = p.contains(key) && p[key].is_string() ? p[key].get<std::string>() : "";
        if (r.empty()) return false;
        if (!axis(r, o, d, &err)) return false;
        return true;
      };
      double d1[3], d2[3] = {0, 0, 0};
      if (!dirOf("direction", d1)) return fail(out, err.empty() ? "Выберите направление" : err);
      int n1 = (int)std::llround(num(p, "count", 1)), n2 = 1;
      double s1 = num(p, "spacing"), s2 = 0;
      bool two = false;
      if (p.contains("direction2") && p["direction2"].is_string()) {
        if (!dirOf("direction2", d2)) return fail(out, err);
        n2 = (int)std::llround(num(p, "count2", 1));
        s2 = num(p, "spacing2");
        two = true;
      }
      if (n1 < 1 || n2 < 1 || n1 * n2 < 2) return fail(out, "Количество должно быть не меньше 2");
      if ((int64_t)n1 * n2 * (int64_t)ids.size() > kMax) return fail(out, "Слишком много копий (больше 2000)");
      // Turn axis: normal of the two directions, else Z (X if the direction is Z).
      double nn[3];
      cross(d1, d2, nn);
      if (two && normalize(nn)) {
        for (int k = 0; k < 3; ++k) modAxis[k] = nn[k];
      } else if (std::abs(d1[2]) > 0.9) {
        modAxis[0] = 1, modAxis[2] = 0;
      }
      int total = n1 * n2;
      for (int j = 0; j < n2; ++j)
        for (int i = 0; i < n1; ++i) {
          if (!i && !j) continue;
          double o[3] = {0, 0, 0}, z[3] = {0, 0, 1}, t[3];
          for (int k = 0; k < 3; ++k) t[k] = d1[k] * s1 * i + d2[k] * s2 * j;
          std::array<double, 16> m;
          rigid(o, z, 0, t, m.data());
          moves.push_back(m);
          int idx = j * n1 + i;
          vars.push_back({{"i", qNum(idx)},
                          {"n", qNum(total)},
                          {"col", qNum(i)},
                          {"row", qNum(j)},
                          {"w_%", qNum(n1 > 1 ? (double)i / (n1 - 1) : 0)},
                          {"h_%", qNum(n2 > 1 ? (double)j / (n2 - 1) : 0)},
                          {"_%", qNum((double)idx / (total - 1))}});
        }
    } else if (in.type == "pattern_path") {
      std::vector<geom::Kernel::PathSeg> path;
      if (!pathSegs(p, &path, &err)) return fail(out, err);
      int n = (int)std::llround(num(p, "count", 1));
      if (n < 2) return fail(out, "Количество должно быть не меньше 2");
      if (n * (int64_t)ids.size() > kMax) return fail(out, "Слишком много копий (больше 2000)");
      double bb[6], nearP[3];
      K->bbox(st.bodies[ids[0]], bb);
      for (int k = 0; k < 3; ++k) nearP[k] = (bb[k] + bb[3 + k]) / 2;
      std::vector<std::array<double, 6>> fr;
      double spacing = num(p, "spacing", 0);
      if (!K->pathFrames(path, nearP, n, spacing, &fr, &err)) return fail(out, err);
      bool align = p.value("align", false);
      const double* p0 = fr[0].data();
      const double* t0 = fr[0].data() + 3;
      // Distance along the path of each copy (chord sum of a fine sampling when spread evenly).
      double total = 0;
      if (spacing <= 0) {
        double prev[3], q[3], tq[3];
        for (int s = 0; s <= 256; ++s) {
          if (!K->pathPoint(path, s / 256.0, q, tq, &err)) break;
          if (s) total += std::sqrt((q[0] - prev[0]) * (q[0] - prev[0]) + (q[1] - prev[1]) * (q[1] - prev[1]) +
                                    (q[2] - prev[2]) * (q[2] - prev[2]));
          for (int k = 0; k < 3; ++k) prev[k] = q[k];
        }
        err.clear();
      }
      for (int k = 1; k < n; ++k) {
        const double* pk = fr[k].data();
        const double* tk = fr[k].data() + 3;
        double t[3] = {pk[0] - p0[0], pk[1] - p0[1], pk[2] - p0[2]}, ax[3] = {0, 0, 1}, ang = 0;
        double cr[3];
        cross(t0, tk, cr);
        double turn = std::atan2(std::sqrt(dot(cr, cr)), dot(t0, tk));
        if (align) {
          for (int q = 0; q < 3; ++q) ax[q] = cr[q];
          double sn = std::sqrt(dot(ax, ax)), cs = dot(t0, tk);
          ang = std::atan2(sn, cs);
          if (sn < 1e-12) {
            if (cs > 0) ang = 0;
            else {  // half turn about any perpendicular
              double h[3] = {1, 0, 0};
              if (std::abs(t0[0]) > 0.9) h[0] = 0, h[1] = 1;
              cross(t0, h, ax);
            }
          }
          if (!normalize(ax)) ax[0] = 0, ax[1] = 0, ax[2] = 1, ang = 0;
        }
        std::array<double, 16> m;
        rigid(p0, ax, ang, t, m.data());
        moves.push_back(m);
        double len = spacing > 0 ? spacing * k : total * k / (n - 1);
        vars.push_back({{"i", qNum(k)},
                        {"n", qNum(n)},
                        {"length", qLen(len)},
                        {"curr_angle", qAng(turn)},
                        {"length_%", qNum((double)k / (n - 1))},
                        {"_%", qNum((double)k / (n - 1))}});
      }
    } else {
      double o[3], d[3];
      std::string ar = p.contains("axis") && p["axis"].is_string() ? p["axis"].get<std::string>() : "";
      if (!axis(ar, o, d, &err)) return fail(out, err);
      int n = (int)std::llround(num(p, "count", 1));
      double total = num(p, "angle", 2 * kPi);
      double start = num(p, "start_angle", 0);
      if (p.contains("end_angle") && p["end_angle"].is_number()) {
        double e = num(p, "end_angle", 2 * kPi);
        total = std::fmod(e - start, 2 * kPi);
        if (total <= 1e-9) total += 2 * kPi;
      }
      if (p.value("direction", std::string("ccw")) == "cw") total = -std::abs(total);
      if (n < 2) return fail(out, "Количество должно быть не меньше 2");
      if (n * (int64_t)ids.size() > kMax) return fail(out, "Слишком много копий (больше 2000)");
      if (std::abs(total) < 1e-9 || std::abs(total) > 2 * kPi + 1e-9) return fail(out, "Угол массива: от 0 до 360°");
      bool full = std::abs(std::abs(total) - 2 * kPi) < 1e-9;
      double step = full ? total / n : total / (n - 1);
      bool atOriginal = std::abs(std::remainder(start, 2 * kPi)) < 1e-9;
      for (int k = 0; k < 3; ++k) modAxis[k] = d[k];
      for (int i = atOriginal ? 1 : 0; i < n; ++i) {
        double t[3] = {0, 0, 0};
        std::array<double, 16> m;
        double a = (atOriginal ? 0 : start) + step * i;
        rigid(o, d, a, t, m.data());
        moves.push_back(m);
        vars.push_back({{"i", qNum(i)}, {"n", qNum(n)}, {"angle", qAng(a)}, {"_%", qNum((double)i / (n - 1))}});
      }
    }
    // Per-copy functions.
    std::vector<ModValue> mv;
    if (!mirror) {
      ArrayMods mods = ArrayMods::fromJson(p.contains("functions") ? p["functions"] : json::object());
      Status fs = evalArrayMods(mods, vars, params_, in.id, &mv);
      if (!fs.ok()) return fail(out, fs.message);
    }
    std::map<int64_t, geom::ShapeP> res;
    int64_t k = 0;
    for (int64_t b : ids) {
      geom::ShapeP src = st.bodies[b];
      double bb[6], ctr[3];
      K->bbox(src, bb);
      for (int q = 0; q < 3; ++q) ctr[q] = (bb[q] + bb[3 + q]) / 2;
      size_t nc = mirror ? 1 : moves.size();
      std::vector<geom::ShapeP> joined;
      for (size_t i = 0; i < nc; ++i) {
        geom::ShapeP c;
        if (mirror) {
          c = K->mirror(src, mpl, &err);
        } else {
          const ModValue m = i < mv.size() ? mv[i] : ModValue{};
          geom::ShapeP base = src;
          if (m.s != 1) {
            base = K->scale(src, ctr, m.s, m.s, m.s, &err);
            if (!base) return fail(out, err);
          }
          double M[16];
          std::copy(moves[i].begin(), moves[i].end(), M);
          if (m.a != 0) {  // turn about its own centre
            double R[16], z[3] = {0, 0, 0};
            rigid(ctr, modAxis, m.a, z, R);
            mul(M, R, M);
          }
          // Turns about the global X/Y/Z axes through the centre (any axis,
          // on top of the legacy `angle` about the pattern axis).
          const double axes[3][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}};
          const double angs[3] = {m.ax, m.ay, m.az};
          for (int q = 0; q < 3; ++q) {
            if (angs[q] == 0) continue;
            double R[16], z[3] = {0, 0, 0};
            rigid(ctr, axes[q], angs[q], z, R);
            mul(M, R, M);
          }
          M[3] += m.x, M[7] += m.y, M[11] += m.z;
          c = K->transform(base, M, &err);
        }
        if (!c) return fail(out, err);
        ++k;
        if (op == "join") {
          joined.push_back(c);
        } else {
          // ids of the first 1000 copies as before 0.28 (refs in saved files stay valid)
          int64_t id = k == 1      ? in.id
                       : k <= 1000 ? (int64_t(1) << 40) + in.id * 1024 + k
                                   : (int64_t(1) << 41) + in.id * 4096 + k;
          res[id] = c;
          if (st.supports.count(b)) st.supports.insert(id);
        }
      }
      if (op == "join") {
        geom::ShapeP acc = K->fuseMany(src, joined, &err);
        if (!acc) return fail(out, err);
        res[b] = acc;
      }
    }
    for (auto& [id, s] : res) {
      st.bodies[id] = s;
      out.bodies.push_back(id);
    }
  }

  void deleteBody(const FIn& in, FeatureOut& out) {
    std::string err;
    auto ids = bodyList(in.p, "bodies", &err);
    if (!err.empty()) return fail(out, err);
    if (ids.empty()) return fail(out, "Выберите тела");
    for (int64_t id : ids) st.bodies.erase(id);
  }
};

std::string faceInfoJson(const geom::FaceInfo& fi) {
  json j = {{"type", fi.type}, {"planar", fi.planar}, {"origin", {fi.origin[0], fi.origin[1], fi.origin[2]}},
            {"area", fi.area}};
  if (fi.planar) j["normal"] = {fi.normal[0], fi.normal[1], fi.normal[2]};
  return j.dump();
}

// The same shape and body id may be a support in one state and not in another:
// a published mesh is never changed, only replaced by a copy.
void markSupport(std::shared_ptr<const BodyMesh>& m, bool support) {
  const uint32_t color = support ? BodyMesh::kSupport : BodyMesh::kPlain;
  if (!m || (((m->flags & BS_BODY_SUPPORT) != 0) == support && m->color == color)) return;
  auto c = std::make_shared<BodyMesh>(*m);
  c->flags = (c->flags & ~uint32_t(BS_BODY_SUPPORT)) | (support ? BS_BODY_SUPPORT : 0);
  c->color = color;
  m = c;
}

}  // namespace

std::shared_ptr<BodyMesh> buildBodyMesh(geom::Kernel* K, const geom::ShapeP& shape, int64_t bid) {
  auto m = std::make_shared<BodyMesh>();
  double bb[6];
  K->bbox(shape, bb);
  double diag =
      std::sqrt((bb[3] - bb[0]) * (bb[3] - bb[0]) + (bb[4] - bb[1]) * (bb[4] - bb[1]) + (bb[5] - bb[2]) * (bb[5] - bb[2]));
  double lin = std::clamp(diag * 0.002, 0.01, 0.5);
  try {
    K->mesh(shape, lin, 0.35, m.get());
  } catch (...) {
    m->flags |= BS_BODY_ERROR;
  }
  m->bodyId = bid;
  m->ref = "body:" + std::to_string(bid);
  auto fnames = K->faceNames(shape);
  auto enames = K->edgeNames(shape);
  for (int f = 0; f < m->nFaces; ++f) {
    m->faceRefs.push_back("face:" + std::to_string(bid) + "/" + (f < (int)fnames.size() ? fnames[f] : std::to_string(f)));
    geom::FaceInfo fi;
    m->faceInfo.push_back(K->faceInfo(shape, f, &fi) ? faceInfoJson(fi) : "{}");
  }
  for (int e = 0; e < m->nEdges; ++e)
    m->edgeRefs.push_back("edge:" + std::to_string(bid) + "/" + (e < (int)enames.size() ? enames[e] : std::to_string(e)));
  return m;
}

bool Document::recomputeAborted() {
  std::lock_guard<std::mutex> l(wmu_);
  return wDirty_ || wStop_;
}

void Document::recompute() {
  // ---------------------------------------------------------------- phase 1
  auto planP = std::make_shared<std::vector<FIn>>();
  std::vector<FIn>& plan = *planP;
  uint64_t rev;
  int32_t limit;  // features at or after this index keep their old results
  std::unique_ptr<SeedFile> seed;  // first recompute after opening a file with a cache
  std::map<std::string, double> points;  // vertices the paint rules refer to -> z
  {
    std::lock_guard<std::recursive_mutex> lock(mu);
    rev = revision_;
    seed = std::move(seed_);
    for (auto& r : paint_)
      for (const char* k : {"from_ref", "to_ref"})
        if (r.contains(k) && r[k].is_string() && r[k].get<std::string>().rfind("vertex:", 0) == 0) points[r[k]] = 0;
    post(BS_EV_RECOMPUTE_STARTED, (int64_t)rev, 0);
    limit = (int32_t)features_.size();
    if (session_) limit = std::min(limit, indexOf(session_->featureId) + 1);
    plan.reserve(limit);
    for (int32_t i = 0; i < limit; ++i) {
      Feature& f = *features_[i];
      FIn in;
      in.id = f.id;
      in.type = f.type;
      in.name = f.name;
      if (rollback_ >= 0 && i > rollback_) {
        in.preStatus = "rolled_back";
      } else if (f.suppressed) {
        in.preStatus = "suppressed";
      } else if (defaultsFor(f.type).is_null()) {
        in.preStatus = "error";
        in.preMessage = "Неизвестный тип операции (файл из новой версии)";
      } else if (f.type != "sketch") {
        for (auto& [pid, prm] : params_.all())
          if (prm.owner == f.id && !prm.ok) {
            in.preStatus = "error";
            in.preMessage = prm.name + ": " + prm.error.message;
          }
      }
      in.p = f.params;
      in.hints = f.refHints;
      auto ef = exprFields().find(f.type);
      if (ef != exprFields().end())
        for (auto& [ptr, dim] : ef->second) {
          json::json_pointer jp(ptr);
          if (!in.p.contains(jp)) continue;
          json& v = in.p[jp];
          if (v.is_object() && v.contains("param")) {
            auto val = params_.value(v["param"].get<int64_t>());
            v = val ? json(*val) : json(nullptr);
          }
        }
      if (f.type == "sketch" && f.sketch && in.preStatus.empty()) {
        in.plane = f.params.value("plane", "origin/xy");
        in.regions = f.sketch->regions();
        in.solveStatus = f.sketch->solveInfo().status;
        in.externals = f.sketch->externalSources();
        in.editing = session_ && session_->featureId == f.id;
        for (auto& [eid, e] : f.sketch->entities()) {
          uint8_t kind = e.construction ? 1 : 0;
          if (e.type == sk::Point && !e.parent) in.points[eid] = {e.x, e.y};
          if (e.type == sk::Line) {
            double x1, y1, x2, y2;
            f.sketch->pointXY(e.pts[0], &x1, &y1);
            f.sketch->pointXY(e.pts[1], &x2, &y2);
            in.wire.push_back({x1, y1, x2, y2, kind});
            in.lines[eid] = {x1, y1, x2, y2};
          } else if (e.type == sk::Circle || e.type == sk::Arc) {
            double cx, cy;
            f.sketch->pointXY(e.pts[0], &cx, &cy);
            double a0 = e.type == sk::Arc ? e.a0 : 0, a1 = e.type == sk::Arc ? e.a1 : 2 * kPi;
            in.arcs[eid] = {cx, cy, e.r, a0, a1};
            int n = std::max(8, (int)std::ceil((a1 - a0) / (kPi / 36)));
            for (int k = 0; k < n; ++k) {
              double t0 = a0 + (a1 - a0) * k / n, t1 = a0 + (a1 - a0) * (k + 1) / n;
              in.wire.push_back({cx + e.r * std::cos(t0), cy + e.r * std::sin(t0), cx + e.r * std::cos(t1),
                                 cy + e.r * std::sin(t1), kind});
            }
          }
        }
        in.keyText = f.sketch->toJson().dump();
        // The geometry of a failed solve may be the old one: its status still has to show.
        if (in.solveStatus == BS_SOLVE_FAILED || in.solveStatus == BS_SOLVE_CONFLICT)
          in.keyText += "!" + std::to_string(in.solveStatus);
      }
      in.keyText += "|" + in.type + "|" + in.preStatus + "|" + in.p.dump();
      // Supports are built differently since 0.37: results of older files do not count.
      if (f.type == "shadow_cut") in.keyText += "|supports2";
      plan.push_back(std::move(in));
    }
  }

  // ---------------------------------------------------------------- phase 2
  geom::Kernel* K = nullptr;
  bool need3d = false;
  for (auto& in : plan)
    if (in.preStatus.empty() && in.type != "sketch" && in.type != "plane" && in.type != "axis" && in.type != "point" &&
        in.type != "light" && in.type != "image")
      need3d = true;
    else if (in.preStatus.empty() && in.type == "light" && in.p.value("kind", "") == "object")
      need3d = true;
    else if (in.preStatus.empty() && (in.type == "axis" || in.type == "point" || in.type == "plane" || in.type == "image") &&
             in.p.dump().find("\"face:") != std::string::npos)
      need3d = true;
    else if (in.preStatus.empty() && (in.type == "axis" || in.type == "point" || in.type == "plane" || in.type == "ucs" || in.type == "light") &&
             (in.p.dump().find("\"edge:") != std::string::npos || in.p.dump().find("\"vertex:") != std::string::npos ||
              in.p.dump().find("\"face:") != std::string::npos || in.p.value("mode", "") == "along_path"))
      need3d = true;
  for (auto& in : plan)
    if (in.type == "sketch" && (in.plane.rfind("face:", 0) == 0 || !in.externals.empty())) need3d = true;
  if (need3d) K = occt::kernel();
  std::unique_lock<std::mutex> klock(occt::kernelMutex(), std::defer_lock);
  if (K) klock.lock();
  // Geometry cache of the opened file: features whose key still matches are
  // taken from it, with their display meshes (no rebuild, no re-mesh).
  bool seeded = false;
  if (seed && seed->file && K) {
    ComputeCache got;
    if (cacheFromBsk(K, seed->file->states.data, seed->file->brep.data, seed->meshes, &got)) {
      cache_->byFeature = std::move(got.byFeature);
      cache_->meshes = std::move(got.meshes);
      seeded = true;
      if (got.noSupports) {
        std::set<int64_t> cuts;
        for (auto& f : plan)
          if (f.type == "shadow_cut") cuts.insert(f.id);
        for (auto& [fid, e] : cache_->byFeature)
          for (auto& [bid, sh] : e.after.bodies)
            if (cuts.count(bodyOwnerFeature(bid))) e.after.supports.insert(bid);
      }
      // The file may come from an older kernel: try again what failed there,
      // and everything after it.
      bool retry = false;
      for (auto& f : plan) {
        auto it = cache_->byFeature.find(f.id);
        if (it == cache_->byFeature.end()) continue;
        retry = retry || (it->second.out.status == "error" && f.preStatus.empty());
        if (retry) cache_->byFeature.erase(it);
      }
    }
  }
  seed.reset();
  int32_t built = 0;  // features computed (not taken from the cache)

  ModelState st;
  std::map<int64_t, const FIn*> sketches;
  std::vector<FeatureOut> outs(plan.size());
  std::map<int64_t, ComputeCache::Entry> newCache;
  uint64_t key = 1469598103934665603ull;
  LightMap lights;
  // Where a light stands, for the keys of features that refer to it: its
  // brightness and colour do not change what they build.
  std::map<int64_t, std::string> lightPlace;
  static const std::regex featureRef("\"feature:(\\d+)");
  Builder bld(K, st, sketches, &params_, &lights);
  int32_t total = (int32_t)plan.size();
  for (int32_t i = 0; i < total; ++i) {
    const FIn& in = plan[i];
    FeatureOut& out = outs[i];
    const bool isLight = in.type == "light";
    uint64_t own = fnv(key, in.keyText);
    if (!isLight) {
      // What refers to a light depends on it; nothing else does.
      if (!lightPlace.empty()) {
        std::string text = in.p.dump();
        for (std::sregex_iterator it(text.begin(), text.end(), featureRef), end; it != end; ++it) {
          auto lit = lightPlace.find(std::stoll((*it)[1].str()));
          if (lit != lightPlace.end()) own = fnv(own, lit->second);
        }
      }
      key = own;
    }
    if (!in.preStatus.empty()) {
      if (isLight) lightPlace[in.id] = "none";
      out.status = in.preStatus;
      out.message = in.preMessage;
      newCache[in.id] = ComputeCache::Entry{own, st, out};
      continue;
    }
    if (in.type == "sketch") sketches[in.id] = &in;
    auto cit = cache_->byFeature.find(in.id);
    bool hit = cit != cache_->byFeature.end() && cit->second.key == own;
    if (isLight && hit) hit = cit->second.out.light != nullptr;  // not kept in the file
    // Refs: check, heal broken ones from hints, take fresh hints (state before this feature).
    std::optional<FIn> healed;
    json report, hints;
    bool refPass = false;
    {
      auto refs = collectRefs(in.p);
      bool missing = false;
      if (hit)
        for (auto& [ptr, r] : refs) missing |= !in.hints.is_object() || !in.hints.contains(r);
      if (!refs.empty() && (!hit || missing)) {
        RefCtx ctx{K, st, sketches};
        json p = in.p;
        refPass = true;
        try {
          if (healRefs(ctx, p, in.hints, &report, &hints)) {
            healed.emplace(in);
            healed->p = std::move(p);
            if (in.type == "sketch") healed->plane = healed->p.value("plane", in.plane);
          }
        } catch (const std::exception&) {
          refPass = false;
        }
      }
    }
    if (hit) {
      if (!isLight) st = cit->second.after;
      out = cit->second.out;
      if (refPass)
        for (auto& [r, h] : hints.items()) out.hints[r] = h;
    } else {
      if (recomputeAborted()) return;  // a newer edit will recompute
      if (!isLight) ++built;
      try {
        bld.run(healed ? *healed : in, out);
      } catch (const std::exception& e) {
        out = FeatureOut{};
        out.status = "error";
        out.message = std::string("Внутренняя ошибка: ") + e.what();
      }
      if (refPass) {
        out.refs = std::move(report);
        if (!out.hints.is_object()) out.hints = json::object();
        for (auto& [r, h] : hints.items()) out.hints[r] = h;
      }
    }
    if (isLight) {
      lightPlace[in.id] = "none";
      if (out.light) {
        lights[in.id] = out.light;
        json j = light::lightJson(*out.light);
        for (const char* k : {"lumens", "color", "on", "preset", "beam"}) j.erase(k);
        lightPlace[in.id] = j.dump();
      }
    }
    newCache[in.id] = ComputeCache::Entry{own, st, out};
    post(BS_EV_RECOMPUTE_PROGRESS, in.id, (int64_t)(i + 1) | ((int64_t)total << 32));
    flushEvents();
  }
  cache_->byFeature = std::move(newCache);
  cache_->lastPlan = planP;

  // Scene: datums, sketch wires, body meshes.
  auto sc = std::make_shared<Scene>();
  const double O[3] = {0, 0, 0}, X[3] = {1, 0, 0}, Y[3] = {0, 1, 0}, Z[3] = {0, 0, 1};
  addDatum(*sc, BS_DATUM_PLANE, 0, 3, O, X, Y, 50, "origin/xy");
  addDatum(*sc, BS_DATUM_PLANE, 0, 3, O, X, Z, 50, "origin/xz");
  addDatum(*sc, BS_DATUM_PLANE, 0, 3, O, Y, Z, 50, "origin/yz");
  addDatum(*sc, BS_DATUM_AXIS, 0, 3, O, X, Y, 50, "origin/x");
  addDatum(*sc, BS_DATUM_AXIS, 0, 3, O, Y, Z, 50, "origin/y");
  addDatum(*sc, BS_DATUM_AXIS, 0, 3, O, Z, X, 50, "origin/z");
  addDatum(*sc, BS_DATUM_POINT, 0, 3, O, X, Y, 0, "origin");
  for (int32_t i = 0; i < total; ++i) {
    const FIn& in = plan[i];
    const FeatureOut& out = outs[i];
    if (out.light) sc->lights.push_back(out.light);
    if (!out.frameOk) continue;
    const Frame& fr = out.frame;
    if (in.type == "plane") {
      addDatum(*sc, BS_DATUM_PLANE, in.id, 1, fr.o, fr.x, fr.y, 50, "feature:" + std::to_string(in.id));
    } else if (in.type == "axis") {
      addDatum(*sc, BS_DATUM_AXIS, in.id, 1, fr.o, fr.x, fr.y, 50, "feature:" + std::to_string(in.id));
    } else if (in.type == "point") {
      addDatum(*sc, BS_DATUM_POINT, in.id, 1, fr.o, fr.x, fr.y, 0, "feature:" + std::to_string(in.id));
    } else if (in.type == "ucs") {
      std::string b = "feature:" + std::to_string(in.id);
      addDatum(*sc, BS_DATUM_POINT, in.id, 1, fr.o, fr.x, fr.y, 0, b + "/o");
      addDatum(*sc, BS_DATUM_AXIS, in.id, 1, fr.o, fr.x, fr.y, 30, b + "/x");
      addDatum(*sc, BS_DATUM_AXIS, in.id, 1, fr.o, fr.y, fr.n, 30, b + "/y");
      addDatum(*sc, BS_DATUM_AXIS, in.id, 1, fr.o, fr.n, fr.x, 30, b + "/z");
      addDatum(*sc, BS_DATUM_PLANE, in.id, 1, fr.o, fr.x, fr.y, 25, b + "/xy");
      double my[3] = {-fr.y[0], -fr.y[1], -fr.y[2]};
      (void)my;
      addDatum(*sc, BS_DATUM_PLANE, in.id, 1, fr.o, fr.x, fr.n, 25, b + "/xz");
      addDatum(*sc, BS_DATUM_PLANE, in.id, 1, fr.o, fr.y, fr.n, 25, b + "/yz");
    } else if (in.type == "sketch") {
      SketchWire w;
      w.featureId = in.id;
      w.flags = 1 | (in.editing ? 2 : 0);
      for (auto& s : in.wire) {
        double a[3], b[3];
        fr.toWorld(s.u0, s.v0, a);
        fr.toWorld(s.u1, s.v1, b);
        for (int k = 0; k < 3; ++k) w.positions.push_back((float)a[k]);
        for (int k = 0; k < 3; ++k) w.positions.push_back((float)b[k]);
        w.kinds.push_back(s.kind);
      }
      sc->sketches.push_back(std::move(w));
    }
  }
  if (K && !st.bodies.empty()) {
    std::map<std::pair<const geom::Shape*, int64_t>, ComputeCache::MeshEntry> meshes;
    for (auto& [bid, shape] : st.bodies) {
      auto mk = std::make_pair(shape.get(), bid);
      auto mit = cache_->meshes.find(mk);
      if (mit != cache_->meshes.end()) {
        meshes[mk] = mit->second;
      } else {
        if (recomputeAborted()) return;
        ++built;
        auto m = buildBodyMesh(K, shape, bid);
        meshes[mk] = ComputeCache::MeshEntry{shape, m};
      }
      markSupport(meshes[mk].mesh, st.supports.count(bid) > 0);
      sc->bodies.push_back(meshes[mk].mesh);
    }
    cache_->meshes = std::move(meshes);
  } else if (!K) {
    cache_->meshes.clear();
  }
  for (auto it = points.begin(); it != points.end();) {
    const size_t slash = it->first.find('/');
    auto b = slash == std::string::npos ? st.bodies.end() : st.bodies.find(std::atoll(it->first.c_str() + 7));
    double p[3];
    bool ok = false;
    if (K && b != st.bodies.end()) {
      if (!klock.owns_lock()) klock.lock();
      const auto names = K->vertexNames(b->second);
      const auto n = std::find(names.begin(), names.end(), it->first.substr(slash + 1));
      ok = n != names.end() && K->vertexPos(b->second, (int)(n - names.begin()), p);
    }
    if (ok) (it++)->second = p[2];
    else it = points.erase(it);
  }
  if (klock.owns_lock()) klock.unlock();
  auto shapes = std::make_shared<BodyShapes>(st.bodies);

  // ---------------------------------------------------------------- phase 3
  {
    std::lock_guard<std::recursive_mutex> lock(mu);
    if (revision_ != rev) return;  // stale: the pending request recomputes
    computedRev_ = rev;
    bool projMoved = false;
    for (int32_t i = 0; i < total; ++i) {
      Feature* f = feature(plan[i].id);
      if (!f) continue;
      const FeatureOut& o = outs[i];
      f->status = o.status;
      f->message = o.message;
      f->bodies = o.bodies;
      f->frame = o.frame;
      f->frameOk = o.frameOk;
      f->refs = o.refs.is_array() ? o.refs : json::array();
      json keep = json::object();
      auto keepRef = [&](const std::string& r) {
        if (o.hints.is_object() && o.hints.contains(r)) keep[r] = o.hints[r];
        else if (f->refHints.is_object() && f->refHints.contains(r)) keep[r] = f->refHints[r];
      };
      for (auto& [ptr, r] : collectRefs(f->params)) keepRef(r);
      if (f->sketch)
        for (auto& [eid, r] : f->sketch->externalSources()) keepRef(r);
      // Live projections follow their edges; the sketch changed -> compute again.
      if (f->sketch && !o.ext.empty() && f->sketch->syncExternals(o.ext)) {
        projMoved = true;
        for (auto& [eid, r] : f->sketch->externalSources()) keepRef(r);
      }
      f->refHints = std::move(keep);
    }
    {
      std::lock_guard<std::mutex> l(sceneMu_);
      baseScene_ = sc;
      shapes_ = shapes;
      auto pub = std::make_shared<PublishedStates>();
      for (auto& [fid, e] : cache_->byFeature) pub->after[fid] = e.after;
      pub->entries = cache_->byFeature;
      pub->meshes = cache_->meshes;
      // Nothing built: still what the opened file's cache holds (a pass that
      // only re-checks after a projection sync keeps that).
      pub->sameAsFile = built == 0 && (seeded || (published_ && published_->sameAsFile));
      published_ = pub;
      paintPoints_ = std::move(points);
      paintNow_ = resolvedPaint(*baseScene_, paintPoints_);
      publishSceneLocked();
    }
    post(BS_EV_SCENE_UPDATED, (int64_t)scene_->version, 0);
    post(BS_EV_RECOMPUTE_DONE, (int64_t)scene_->version, BS_OK);
    if (projMoved) {
      // Not an edit: no undo step, but the sketch is newer than what was computed.
      ++revision_;
      dirty_ = true;
      post(BS_EV_DOC_CHANGED, (int64_t)revision_, 0);
      requestRecompute();
    }
  }
}

// ------------------------------------------------------------------ preview

void Document::filterHiddenLocked(Scene& sc) const {
  std::set<int64_t> hidden;
  for (auto& f : features_)
    if (!f->visible) hidden.insert(f->id);
  if (hidden.empty()) return;
  auto& b = sc.bodies;
  b.erase(std::remove_if(b.begin(), b.end(), [&](auto& m) { return m && hidden.count(bodyOwnerFeature(m->bodyId)); }), b.end());
  auto& w = sc.sketches;
  w.erase(std::remove_if(w.begin(), w.end(), [&](auto& x) { return hidden.count(x.featureId) > 0; }), w.end());
  auto& d = sc.datums;
  d.erase(std::remove_if(d.begin(), d.end(), [&](auto& x) { return hidden.count(x.d.feature_id) > 0; }), d.end());
  auto& l = sc.lights;
  l.erase(std::remove_if(l.begin(), l.end(), [&](auto& x) { return hidden.count(x->id) > 0; }), l.end());
}

// Swaps painted bodies for copies with colours (kept while neither the mesh
// nor the rules change). Preview tool bodies are never painted.
void Document::paintSceneLocked(Scene& sc) {
  std::map<const BodyMesh*, PaintedMesh> next;
  if (paintNow_ && !paintNow_->rules.empty())
    for (auto& b : sc.bodies) {
      auto it = painted_.find(b.get());
      PaintedMesh p = it != painted_.end() && it->second.key == paintNow_->key
                          ? it->second
                          : PaintedMesh{b, paint::paintMesh(*b, *paintNow_), paintNow_->key};
      next[b.get()] = p;
      if (p.out) b = p.out;
    }
  painted_ = std::move(next);
}

void Document::publishSceneLocked() {
  auto sc = std::make_shared<Scene>(*baseScene_);
  filterHiddenLocked(*sc);
  paintSceneLocked(*sc);
  for (auto& m : overlay_) sc->bodies.push_back(m);
  if (overlayLight_) {
    auto& l = sc->lights;
    l.erase(std::remove_if(l.begin(), l.end(), [&](auto& x) { return x->id == overlayLight_->id; }), l.end());
    l.push_back(overlayLight_);
  }
  sc->version = ++sceneVersion_;
  scene_ = sc;
}

// Parameters of an operation being set up, over those of `replaceId` or the defaults, with
// expressions turned into numbers (mm, radians).
Status Document::numericParams(const std::string& type, const json& in, int64_t replaceId, json* out) {
  json& merged = *out;
  if (replaceId) {
    Feature* f = feature(replaceId);
    if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
    if (f->type != type) return Status::Err(BS_ERR_INVALID_ARG, "Тип не совпадает с заменяемой операцией");
    merged = f->params;
  } else {
    merged = defaultsFor(type);
    if (merged.is_null()) return Status::Err(BS_ERR_INVALID_ARG, "Неизвестный тип операции: " + type);
  }
  if (!in.is_null() && !in.is_object()) return Status::Err(BS_ERR_INVALID_ARG, "Параметры операции должны быть объектом JSON");
  if (in.is_object())
    for (auto& [k, v] : in.items()) merged[k] = v;
  auto ef = exprFields().find(type);
  if (ef != exprFields().end())
    for (auto& [ptrStr, dim] : ef->second) {
      json::json_pointer ptr(ptrStr);
      if (!merged.contains(ptr)) continue;
      json& v = merged[ptr];
      std::string text;
      if (v.is_object() && v.contains("param") && v.size() == 1) {
        auto val = params_.value(v["param"].get<int64_t>());
        if (!val) return Status::Err(BS_ERR_PARSE, ptrStr.substr(1) + ": ошибка в значении");
        v = *val;
        continue;
      }
      if (v.is_string()) text = v.get<std::string>();
      else if (v.is_number()) text = literalQuantity(v.get<double>(), dim, params_.units());
      else if (v.is_object() && v.contains("expr")) text = v["expr"].get<std::string>();
      else if (v.is_null()) continue;
      else return Status::Err(BS_ERR_INVALID_ARG, "Поле " + ptrStr.substr(1) + ": ожидается выражение");
      Quantity q;
      Status s = params_.evalExpr(text, replaceId, dim, &q);
      if (!s.ok()) {
        s.message = ptrStr.substr(1) + ": " + s.message;
        return s;
      }
      v = q.v;
    }
  return Status::Ok();
}

// Pictures on planes: centre, axes and size of each, for drawing. `extra`: parameters of one
// being placed (0 = new) or edited, drawn instead of what is stored.
Status Document::pictures(const json& extra, int64_t extraId, json* out) {
  *out = json::array();
  auto place = [&](const json& p, Frame f, int64_t id, const std::string& name) {
    auto n = [&](const char* k, double d) { return p.contains(k) && p[k].is_number() ? p[k].get<double>() : d; };
    const double x = n("x", 0), y = n("y", 0), a = n("angle", 0), w = n("width", 100), c = std::cos(a), s = std::sin(a);
    if (!(w > 0) || !std::isfinite(x + y + a + w)) return;
    double ux[3], uy[3];
    for (int k = 0; k < 3; ++k) {
      f.o[k] += x * f.x[k] + y * f.y[k];
      ux[k] = c * f.x[k] + s * f.y[k], uy[k] = c * f.y[k] - s * f.x[k];
      if (p.value("flip", false)) ux[k] = -ux[k];  // mirrored: reads right from behind
    }
    out->push_back({{"id", id}, {"name", name}, {"source", p.value("source", "")}, {"plane", p.value("plane", "")},
                    {"o", {f.o[0], f.o[1], f.o[2]}}, {"x", {ux[0], ux[1], ux[2]}}, {"y", {uy[0], uy[1], uy[2]}},
                    {"width", w}, {"height", w / std::max(1e-6, n("aspect", 1))}, {"opacity", n("opacity", 0.6)}});
  };
  bool drawn = false;
  std::string err;
  for (int32_t i = 0; i < (int32_t)features_.size(); ++i) {
    Feature& f = *features_[i];
    if (f.type != "image") continue;
    const bool edited = extraId == f.id && extra.is_object();
    drawn |= edited;
    if (!edited && (f.suppressed || !f.visible || (rollback_ >= 0 && i > rollback_))) continue;
    json p;
    if (Status s = numericParams("image", edited ? extra : json(), f.id, &p); !s.ok()) {
      if (edited) return s;
      continue;
    }
    Frame fr = f.frame;
    if (!f.frameOk || (edited && p.value("plane", "") != f.params.value("plane", "")))
      if (!resolvePlane(p.value("plane", "origin/xy"), i, &fr, &err)) {
        if (edited) return Status::Err(BS_ERR_NOT_FOUND, err);
        continue;
      }
    place(p, fr, f.id, f.name);
  }
  if (extra.is_object() && !drawn && !extraId) {
    json p;
    if (Status s = numericParams("image", extra, 0, &p); !s.ok()) return s;
    Frame fr;
    if (!resolvePlane(p.value("plane", "origin/xy"), (int32_t)features_.size(), &fr, &err)) return Status::Err(BS_ERR_NOT_FOUND, err);
    place(p, fr, 0, "");
  }
  return Status::Ok();
}

Status Document::preview(const std::string& type, const json& in, int64_t replaceId, int64_t* token) {
  json merged;
  if (Status s = numericParams(type, in, replaceId, &merged); !s.ok()) return s;
  int32_t idx = replaceId ? indexOf(replaceId) : (rollback_ < 0 ? (int32_t)features_.size() : rollback_ + 1);
  auto req = std::make_unique<PreviewReq>();
  req->in.id = replaceId;
  req->in.type = type;
  req->operation = merged.value("operation", "new");
  if (type == "extrude" || type == "revolve" || type == "sweep") merged["operation"] = "new";  // tool body only
  if (type == "shadow_cut") {  // the part that goes away, in the colour of a cut
    merged["waste_only"] = true;
    req->operation = "cut";
  }
  req->in.p = merged;
  if (replaceId) req->in.hints = feature(replaceId)->refHints;
  req->baseFeature = idx > 0 ? features_[idx - 1]->id : 0;
  int64_t superseded = 0;
  {
    std::lock_guard<std::mutex> l(wmu_);
    req->token = ++previewToken_;
    *token = req->token;
    if (pendingPreview_) superseded = pendingPreview_->token;
    pendingPreview_ = std::move(req);
  }
  wcv_.notify_one();
  if (superseded) post(BS_EV_PREVIEW_DONE, superseded, BS_ERR_CANCELLED);
  return Status::Ok();
}

void Document::previewClear() {
  int64_t superseded = 0;
  {
    std::lock_guard<std::mutex> l(wmu_);
    if (pendingPreview_) superseded = pendingPreview_->token;
    pendingPreview_.reset();
    ++previewToken_;  // a preview being computed now will be dropped
  }
  if (superseded) post(BS_EV_PREVIEW_DONE, superseded, BS_ERR_CANCELLED);
  bool changed = false;
  {
    std::lock_guard<std::mutex> l(sceneMu_);
    if (!overlay_.empty() || overlayLight_) {
      overlay_.clear();
      overlayLight_.reset();
      publishSceneLocked();
      changed = true;
    }
  }
  if (changed) post(BS_EV_SCENE_UPDATED, (int64_t)scene()->version, 0);
}

void Document::runPreview() {
  std::unique_ptr<PreviewReq> req;
  {
    std::lock_guard<std::mutex> l(wmu_);
    req.swap(pendingPreview_);
  }
  if (!req) return;
  auto stillCurrent = [&] {
    std::lock_guard<std::mutex> l(wmu_);
    return !pendingPreview_ && previewToken_ == req->token && !wStop_;
  };
  std::vector<std::shared_ptr<const BodyMesh>> meshes;
  int32_t status = BS_OK;
  bool solid = req->in.type != "sketch" && req->in.type != "plane" && req->in.type != "image";
  bool isLight = req->in.type == "light";
  std::shared_ptr<const light::Light> lamp;
  geom::Kernel* K = solid ? occt::kernel() : nullptr;
  if (solid && !K) {
    status = BS_ERR_NO_3D;
  } else if (solid) {
    std::lock_guard<std::mutex> kl(occt::kernelMutex());
    ModelState st;
    if (req->baseFeature) {
      auto it = cache_->byFeature.find(req->baseFeature);
      if (it != cache_->byFeature.end()) st = it->second.after;
    }
    std::map<int64_t, const FIn*> sketches;
    if (cache_->lastPlan)
      for (auto& f : *cache_->lastPlan)
        if (f.type == "sketch") sketches[f.id] = &f;
    ModelState before = st;
    FeatureOut out;
    LightMap lights;
    for (auto& [id, e] : cache_->byFeature)
      if (e.out.light) lights[id] = e.out.light;
    Builder bld(K, st, sketches, &params_, &lights);
    try {
      if (req->in.hints.is_object() && !req->in.hints.empty()) {  // same healing as the recompute
        RefCtx ctx{K, st, sketches};
        json rep, hn;
        healRefs(ctx, req->in.p, req->in.hints, &rep, &hn);
      }
      bld.run(req->in, out);
    } catch (...) {
      out.status = "error";
    }
    if (out.status == "error") {
      status = BS_ERR_INVALID_ARG;
    } else if (isLight) {
      lamp = out.light;
    } else {
      uint32_t flags = BS_BODY_VISIBLE | (req->operation == "cut" ? BS_BODY_PREVIEW_CUT : BS_BODY_PREVIEW);
      for (int64_t bid : out.bodies) {
        auto it = st.bodies.find(bid);
        if (it == st.bodies.end()) continue;
        if (!stillCurrent()) break;
        auto m = std::make_shared<BodyMesh>();
        double bb[6];
        K->bbox(it->second, bb);
        double diag = std::sqrt((bb[3] - bb[0]) * (bb[3] - bb[0]) + (bb[4] - bb[1]) * (bb[4] - bb[1]) +
                                (bb[5] - bb[2]) * (bb[5] - bb[2]));
        try {
          K->mesh(it->second, std::clamp(diag * 0.01, 0.05, 2.0), 0.5, m.get());
        } catch (...) {
          continue;
        }
        m->bodyId = bid;
        m->flags = flags;
        meshes.push_back(m);
      }
    }
  }
  if (!stillCurrent()) {
    post(BS_EV_PREVIEW_DONE, req->token, BS_ERR_CANCELLED);
    return;
  }
  {
    std::lock_guard<std::mutex> l(sceneMu_);
    overlay_ = std::move(meshes);
    overlayLight_ = lamp;
    publishSceneLocked();
  }
  post(BS_EV_SCENE_UPDATED, (int64_t)scene()->version, 0);
  post(BS_EV_PREVIEW_DONE, req->token, status);
}

std::shared_ptr<const PublishedStates> Document::cacheSnapshot() {
  // Also while a newer edit is computing or a sketch is open: every entry
  // carries the key of the inputs it was computed from, and on open only
  // entries whose key still matches are reused.
  std::lock_guard<std::mutex> l(sceneMu_);
  return published_;
}

void Document::seedFromFile(std::unique_ptr<SeedFile> seed) {
  std::lock_guard<std::recursive_mutex> lock(mu);
  // The stored meshes are on screen right away; datums, sketches and the
  // states follow from the first recompute.
  if (!seed->meshes.empty()) {
    std::lock_guard<std::mutex> l(sceneMu_);
    auto sc = std::make_shared<Scene>(*baseScene_);
    for (auto& m : seed->meshes) {
      // Files saved before 0.36 do not mark supports.
      const Feature* f = feature(bodyOwnerFeature(m.mesh->bodyId));
      if (f && f->type == "shadow_cut") m.mesh->flags |= BS_BODY_SUPPORT, m.mesh->color = BodyMesh::kSupport;
      sc->bodies.push_back(m.mesh);
    }
    baseScene_ = sc;
    paintNow_ = resolvedPaint(*baseScene_, paintPoints_);
    publishSceneLocked();
  }
  seed_ = std::move(seed);
}

std::shared_ptr<const CacheBytes> Document::cacheBytes() {
  std::lock_guard<std::mutex> l(cacheBytesMu_);
  return cacheBytes_;
}

void Document::setCacheBytes(std::shared_ptr<const CacheBytes> b) {
  std::lock_guard<std::mutex> l(cacheBytesMu_);
  cacheBytes_ = std::move(b);
}

namespace {
json frameJ(const Frame& f) {
  json a = json::array();
  for (const double* v : {f.o, f.x, f.y, f.n})
    for (int k = 0; k < 3; ++k) a.push_back(v[k]);
  return a;
}
Frame frameF(const json& a) {
  Frame f;
  double* v[4] = {f.o, f.x, f.y, f.n};
  for (int i = 0; i < 4; ++i)
    for (int k = 0; k < 3; ++k) v[i][k] = a.at(i * 3 + k).get<double>();
  return f;
}
}  // namespace

namespace {
// Display meshes in cache/meshes.bin: "BSM1", count, then per mesh the index
// of its shape in shapes.brep and the BodyMesh fields. Little-endian (all
// supported targets).
struct MeshWriter {
  std::string& o;
  template <class T> void pod(const T& v) { o.append((const char*)&v, sizeof v); }
  template <class T> void vec(const std::vector<T>& v) {
    pod((uint32_t)v.size());
    if (!v.empty()) o.append((const char*)v.data(), v.size() * sizeof(T));
  }
  void str(const std::string& v) {
    pod((uint32_t)v.size());
    o.append(v);
  }
  void strs(const std::vector<std::string>& v) {
    pod((uint32_t)v.size());
    for (auto& x : v) str(x);
  }
};
struct MeshReader {
  const std::string& in;
  size_t at = 0;
  bool ok = true;
  template <class T> void pod(T& v) {
    if (!ok || in.size() - at < sizeof v) { ok = false; return; }
    std::memcpy(&v, in.data() + at, sizeof v);
    at += sizeof v;
  }
  template <class T> void vec(std::vector<T>& v) {
    uint32_t n = 0;
    pod(n);
    if (!ok || (in.size() - at) / sizeof(T) < n) { ok = false; return; }
    v.resize(n);
    if (n) std::memcpy(v.data(), in.data() + at, n * sizeof(T));
    at += n * sizeof(T);
  }
  void str(std::string& v) {
    uint32_t n = 0;
    pod(n);
    if (!ok || in.size() - at < n) { ok = false; return; }
    v.assign(in.data() + at, n);
    at += n;
  }
  void strs(std::vector<std::string>& v) {
    uint32_t n = 0;
    pod(n);
    if (!ok || in.size() - at < n) { ok = false; return; }  // >= 4 bytes each
    v.resize(n);
    for (auto& x : v) str(x);
  }
};
template <class IO, class M> void meshFields(IO& io, M& m) {
  io.pod(m.flags);
  io.pod(m.color);
  io.pod(m.nFaces);
  io.pod(m.nEdges);
  io.pod(m.bbox);
  io.vec(m.positions);
  io.vec(m.normals);
  io.vec(m.indices);
  io.vec(m.triFace);
  io.vec(m.edgePositions);
  io.vec(m.segEdge);
  io.str(m.ref);
  io.strs(m.faceRefs);
  io.strs(m.edgeRefs);
  io.strs(m.faceInfo);
}
}  // namespace

bool cacheToBsk(geom::Kernel* K, const PublishedStates& pub, std::string* statesJson, std::string* brep,
                std::string* meshes) {
  std::map<const geom::Shape*, size_t> index;
  std::vector<geom::ShapeP> shapes;
  json names = json::array(), feats = json::array();
  for (auto& [fid, e] : pub.entries) {
    json bodies = json::object();
    for (auto& [bid, sh] : e.after.bodies) {
      auto it = index.find(sh.get());
      if (it == index.end()) {
        it = index.emplace(sh.get(), shapes.size()).first;
        shapes.push_back(sh);
        names.push_back(K->faceNames(sh));
      }
      bodies[std::to_string(bid)] = it->second;
    }
    json planes = json::object(), sf = json::object(), axes = json::object(), pts = json::object();
    for (auto& [id, f] : e.after.planes) planes[std::to_string(id)] = frameJ(f);
    for (auto& [id, f] : e.after.sketchFrames) sf[std::to_string(id)] = frameJ(f);
    for (auto& [id, a] : e.after.axes) axes[std::to_string(id)] = a;
    for (auto& [id, p] : e.after.points) pts[std::to_string(id)] = p;
    feats.push_back({{"id", fid},
                     {"key", std::to_string(e.key)},
                     {"status", e.out.status},
                     {"message", e.out.message},
                     {"out_bodies", e.out.bodies},
                     {"frame", frameJ(e.out.frame)},
                     {"frame_ok", e.out.frameOk},
                     {"bodies", bodies},
                     {"planes", planes},
                     {"sketch_frames", sf},
                     {"axes", axes},
                     {"points", pts},
                     {"supports", e.after.supports}});
  }
  if (shapes.empty()) return false;
  if (!K->writeBrep(shapes, brep)) return false;
  *statesJson = json({{"version", 1}, {"names", names}, {"features", feats}}).dump();
  meshes->clear();
  if (!pub.meshes.empty()) {
    MeshWriter w{*meshes};
    meshes->append("BSM1");
    uint32_t n = 0;
    for (auto& [k, me] : pub.meshes) n += me.mesh && index.count(k.first) ? 1 : 0;
    w.pod(n);
    for (auto& [k, me] : pub.meshes) {
      auto it = index.find(k.first);
      if (!me.mesh || it == index.end()) continue;
      w.pod((uint32_t)it->second);
      w.pod(k.second);
      meshFields(w, *me.mesh);
    }
  }
  return true;
}

bool parseCacheMeshes(const std::string& bin, std::vector<CachedMesh>* out) {
  out->clear();
  if (bin.size() < 8 || bin.compare(0, 4, "BSM1") != 0) return false;
  MeshReader r{bin, 4};
  uint32_t n = 0;
  r.pod(n);
  std::vector<CachedMesh> got;
  for (uint32_t i = 0; i < n && r.ok; ++i) {
    CachedMesh cm;
    int64_t bid = 0;
    r.pod(cm.shape);
    r.pod(bid);
    cm.mesh = std::make_shared<BodyMesh>();
    meshFields(r, *cm.mesh);
    cm.mesh->bodyId = bid;
    if (r.ok) got.push_back(std::move(cm));
  }
  if (!r.ok) return false;  // all or nothing: a damaged entry only costs a re-mesh
  *out = std::move(got);
  return true;
}

bool cacheFromBsk(geom::Kernel* K, const std::string& statesJson, const std::string& brep,
                  const std::vector<CachedMesh>& meshes, ComputeCache* cc) {
  auto* out = &cc->byFeature;
  try {
    json j = json::parse(statesJson);
    if (j.value("version", 0) != 1) return false;
    std::vector<std::vector<std::string>> names = j.at("names").get<std::vector<std::vector<std::string>>>();
    std::vector<geom::ShapeP> shapes;
    if (!K->readBrep(brep, names, &shapes)) return false;
    out->clear();
    for (auto& f : j.at("features")) {
      ComputeCache::Entry e;
      e.key = std::stoull(f.at("key").get<std::string>());
      e.out.status = f.at("status");
      e.out.message = f.at("message");
      e.out.bodies = f.at("out_bodies").get<std::vector<int64_t>>();
      e.out.frame = frameF(f.at("frame"));
      e.out.frameOk = f.at("frame_ok");
      for (auto& [k, v] : f.at("bodies").items()) {
        size_t i = v.get<size_t>();
        if (i >= shapes.size()) return false;
        e.after.bodies[std::stoll(k)] = shapes[i];
      }
      for (auto& [k, v] : f.at("planes").items()) e.after.planes[std::stoll(k)] = frameF(v);
      for (auto& [k, v] : f.at("sketch_frames").items()) e.after.sketchFrames[std::stoll(k)] = frameF(v);
      for (auto& [k, v] : f.at("axes").items()) e.after.axes[std::stoll(k)] = v.get<std::array<double, 6>>();
      for (auto& [k, v] : f.at("points").items()) e.after.points[std::stoll(k)] = v.get<std::array<double, 3>>();
      if (f.contains("supports")) e.after.supports = f["supports"].get<std::set<int64_t>>();
      else cc->noSupports = true;
      (*out)[f.at("id").get<int64_t>()] = std::move(e);
    }
    cc->meshes.clear();
    for (auto& m : meshes)
      if (m.shape < shapes.size())
        cc->meshes[{shapes[m.shape].get(), m.mesh->bodyId}] = ComputeCache::MeshEntry{shapes[m.shape], m.mesh};
    return true;
  } catch (...) {
    return false;
  }
}

Status Document::bodiesBefore(int64_t fid, std::map<int64_t, geom::ShapeP>* out) {
  std::shared_ptr<const PublishedStates> pub;
  int64_t prev = 0;
  {
    std::lock_guard<std::recursive_mutex> lock(mu);
    int32_t idx = indexOf(fid);
    if (idx < 0) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
    if (idx > 0) prev = features_[idx - 1]->id;
    std::lock_guard<std::mutex> l(sceneMu_);
    pub = published_;
  }
  out->clear();
  if (!prev) return Status::Ok();
  if (!pub) return Status::Err(BS_ERR_STATE, "Модель ещё не вычислена");
  auto it = pub->after.find(prev);
  if (it == pub->after.end()) return Status::Err(BS_ERR_STATE, "Состояние перед операцией не вычислено (откат или пересчёт)");
  *out = it->second.bodies;
  return Status::Ok();
}

Status Document::currentBodies(std::map<int64_t, geom::ShapeP>* out) {
  std::shared_ptr<const PublishedStates> pub;
  int64_t last = 0;
  {
    std::lock_guard<std::recursive_mutex> lock(mu);
    int32_t idx = rollback_ < 0 ? (int32_t)features_.size() - 1 : rollback_;
    if (idx >= 0 && idx < (int32_t)features_.size()) last = features_[idx]->id;
    std::lock_guard<std::mutex> l(sceneMu_);
    pub = published_;
  }
  out->clear();
  if (!last) return Status::Ok();
  if (!pub) return Status::Err(BS_ERR_STATE, "Модель ещё не вычислена");
  auto it = pub->after.find(last);
  if (it == pub->after.end()) return Status::Err(BS_ERR_STATE, "Модель ещё не вычислена");
  *out = it->second.bodies;
  return Status::Ok();
}

Status Document::distance(const std::string& a, const std::string& b, double* out) {
  std::map<int64_t, geom::ShapeP> bodies;
  Status s = currentBodies(&bodies);
  if (!s.ok()) return s;
  geom::Kernel* K = occt::kernel();
  if (!K) return Status::Err(BS_ERR_NO_3D, occt::loadError());
  std::lock_guard<std::mutex> kl(occt::kernelMutex());
  geom::ShapeP sh[2];
  int idx[2] = {-1, -1};
  char kind[2];
  for (int k = 0; k < 2; ++k) {
    const std::string& r = k ? b : a;
    const size_t colon = r.find(':'), slash = r.find('/');
    const std::string t = r.substr(0, colon == std::string::npos ? 0 : colon);
    if (t != "body" && t != "face" && t != "edge" && t != "vertex")
      return Status::Err(BS_ERR_INVALID_ARG, "Расстояние измеряется между объектами, гранями, рёбрами и вершинами");
    auto it = bodies.find(std::atoll(r.c_str() + colon + 1));
    if (it == bodies.end()) return Status::Err(BS_ERR_NOT_FOUND, "Выбранного нет на модели");
    sh[k] = it->second;
    kind[k] = t[0];
    if (t == "body") continue;
    const auto names = t == "face" ? K->faceNames(sh[k]) : t == "edge" ? K->edgeNames(sh[k]) : K->vertexNames(sh[k]);
    const auto n = std::find(names.begin(), names.end(), slash == std::string::npos ? "" : r.substr(slash + 1));
    if (n == names.end()) return Status::Err(BS_ERR_NOT_FOUND, "Выбранного нет на модели");
    idx[k] = (int)(n - names.begin());
  }
  if (!K->distance(sh[0], kind[0], idx[0], sh[1], kind[1], idx[1], out))
    return Status::Err(BS_ERR_INTERNAL, "Не удалось измерить расстояние");
  return Status::Ok();
}

Status Document::sceneBefore(int64_t fid, std::shared_ptr<const Scene>* out) {
  std::shared_ptr<const PublishedStates> pub;
  std::shared_ptr<const Scene> base;
  int64_t prev = 0;
  std::set<int64_t> earlier;  // features before fid
  {
    std::lock_guard<std::recursive_mutex> lock(mu);
    int32_t idx = indexOf(fid);
    if (idx < 0) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
    if (idx > 0) prev = features_[idx - 1]->id;
    for (int32_t i = 0; i < idx; ++i) earlier.insert(features_[i]->id);
    std::lock_guard<std::mutex> l(sceneMu_);
    pub = published_;
    base = baseScene_;
  }
  ModelState st;
  if (prev) {
    if (!pub) return Status::Err(BS_ERR_STATE, "Модель ещё не вычислена");
    auto it = pub->after.find(prev);
    if (it == pub->after.end()) return Status::Err(BS_ERR_STATE, "Состояние перед операцией не вычислено (откат или пересчёт)");
    st = it->second;
  }
  auto sc = std::make_shared<Scene>();
  sc->version = base->version;
  for (auto& d : base->datums)
    if (d.d.feature_id == 0 || earlier.count(d.d.feature_id)) sc->datums.push_back(d);
  for (auto& w : base->sketches)
    if (earlier.count(w.featureId)) sc->sketches.push_back(w);
  if (!st.bodies.empty()) {
    geom::Kernel* K = occt::kernel();
    if (!K) return Status::Err(BS_ERR_NO_3D, occt::loadError());
    std::unique_lock<std::mutex> kl(occt::kernelMutex(), std::defer_lock);
    for (auto& [bid, shape] : st.bodies) {
      auto it = pub->meshes.find({shape.get(), bid});
      if (it != pub->meshes.end()) {
        sc->bodies.push_back(it->second.mesh);
      } else {
        if (!kl.owns_lock()) kl.lock();
        sc->bodies.push_back(buildBodyMesh(K, shape, bid));
      }
      markSupport(sc->bodies.back(), st.supports.count(bid) > 0);
    }
  }
  {
    std::lock_guard<std::recursive_mutex> lock(mu);
    filterHiddenLocked(*sc);
    std::map<std::string, double> points;
    {
      std::lock_guard<std::mutex> l(sceneMu_);
      points = paintPoints_;
    }
    const auto now = resolvedPaint(*sc, points);
    if (!now->rules.empty())
      for (auto& b : sc->bodies)
        if (auto p = paint::paintMesh(*b, *now)) b = p;
  }
  *out = sc;
  return Status::Ok();
}

std::shared_ptr<const BodyShapes> Document::shapes() {
  std::lock_guard<std::mutex> l(sceneMu_);
  return shapes_;
}

}  // namespace bs
