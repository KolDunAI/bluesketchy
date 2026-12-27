#include "doc/paint.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <limits>
#include <map>
#include <tuple>

#include "doc/document.h"

namespace bs::paint {

namespace {
constexpr double kSnap = 1e-4;  // mm: closer to a cut height than this counts as on it

std::string baseName(const std::string& n) {
  auto h = n.rfind('#');
  return h == std::string::npos ? n : n.substr(0, h);
}
}  // namespace

uint32_t parseColor(const std::string& s) {
  if (s.size() != 7 || s[0] != '#') return 0;
  uint32_t v = 0;
  for (size_t i = 1; i < 7; ++i) {
    char c = s[i];
    int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
    if (d < 0) return 0;
    v = v << 4 | (uint32_t)d;
  }
  return v << 8 | 0xFF;
}

std::string colorText(uint32_t rgba) {
  char b[8];
  std::snprintf(b, sizeof b, "#%06X", rgba >> 8);
  return b;
}

bool parseFaceRef(const std::string& ref, int64_t* body, std::string* name) {
  if (ref.rfind("face:", 0) != 0) return false;
  size_t slash = ref.find('/');
  if (slash == std::string::npos || slash == 5 || slash + 1 >= ref.size()) return false;
  int64_t id = 0;
  for (size_t i = 5; i < slash; ++i) {
    if (ref[i] < '0' || ref[i] > '9' || id > INT64_MAX / 10 - 10) return false;
    id = id * 10 + (ref[i] - '0');
  }
  *body = id;
  *name = ref.substr(slash + 1);
  return true;
}

namespace {
bool matchFace(const Rule& r, int64_t body, const std::string& name) {
  if (r.kind == Rule::Face) {
    if (r.id != body) return false;
    // A face painted before it was split paints all its pieces.
    return name == r.face || (r.face.find('#') == std::string::npos && baseName(name) == r.face);
  }
  if (r.kind != Rule::Feature) return false;
  if (r.ownBodies) return bodyOwnerFeature(body) == r.id;
  const std::string p = "f" + std::to_string(r.id) + ".";
  return name.compare(0, p.size(), p) == 0;
}

std::string faceName(const BodyMesh& m, int f) {
  if (f < 0 || f >= (int)m.faceRefs.size()) return "";
  auto s = m.faceRefs[f].find('/');
  return s == std::string::npos ? "" : m.faceRefs[f].substr(s + 1);
}
}  // namespace

int surfaceRule(const Resolved& r, int64_t body, const std::string& name) {
  for (int i = (int)r.rules.size() - 1; i >= 0; --i)
    if (r.rules[i].surface() && matchFace(r.rules[i], body, name)) return i;
  return -1;
}

int volumeRule(const Resolved& r, int64_t body, double z) {
  for (int i = (int)r.rules.size() - 1; i >= 0; --i) {
    const Rule& x = r.rules[i];
    if (x.kind == Rule::All || (x.kind == Rule::Body && x.id == body) ||
        (x.kind == Rule::Height && z > x.z0 && z <= x.z1))
      return i;
  }
  return -1;
}

bool matchesBody(const Rule& r, const BodyMesh& m) {
  if (r.kind == Rule::All) return true;
  if (r.kind == Rule::Body) return r.id == m.bodyId;
  if (r.kind == Rule::Height) return m.bbox[5] > r.z0 + kSnap && m.bbox[2] < r.z1 - kSnap;
  for (int f = 0; f < m.nFaces; ++f)
    if (matchFace(r, m.bodyId, faceName(m, f))) return true;
  return false;
}

bool refHeights(const Scene& base, const std::map<std::string, double>& points, const std::string& ref, double z[2]) {
  z[0] = std::numeric_limits<double>::infinity();
  z[1] = -z[0];
  auto add = [&](double v) { z[0] = std::min(z[0], v), z[1] = std::max(z[1], v); };
  auto it = points.find(ref);
  if (it != points.end()) {
    add(it->second);
  } else if (ref == "origin" || ref == "origin/xy") {
    add(0);
  } else if (ref.rfind("feature:", 0) == 0) {
    for (auto& d : base.datums)
      if (d.ref == ref) {
        const double* u = d.d.dir1;
        const double* v = d.d.dir2;
        if (d.d.type == BS_DATUM_POINT || (d.d.type == BS_DATUM_PLANE && std::fabs(u[2]) < 1e-9 && std::fabs(v[2]) < 1e-9))
          add(d.d.origin[2]);
      }
  } else {
    int64_t body = 0;
    std::string name;
    const bool face = parseFaceRef(ref, &body, &name);
    Rule r;
    r.kind = Rule::Face;
    r.id = body;
    r.face = name;
    for (auto& b : base.bodies) {
      if (!b) continue;
      const BodyMesh& m = *b;
      if (ref == "body:" + std::to_string(m.bodyId)) {
        for (size_t i = 2; i < m.positions.size(); i += 3) add(m.positions[i]);
      } else if (face && body == m.bodyId) {
        std::vector<char> hit(std::max(m.nFaces, 0));
        for (int f = 0; f < m.nFaces; ++f) hit[f] = matchFace(r, m.bodyId, faceName(m, f));
        for (size_t t = 0; t < m.triFace.size() && t * 3 + 2 < m.indices.size(); ++t)
          if (m.triFace[t] >= 0 && m.triFace[t] < (int)hit.size() && hit[m.triFace[t]])
            for (int k = 0; k < 3; ++k) add(m.positions[m.indices[t * 3 + k] * 3 + 2]);
      } else if (ref.rfind("edge:", 0) == 0) {
        for (size_t s = 0; s < m.segEdge.size() && s * 6 + 5 < m.edgePositions.size(); ++s) {
          int e = m.segEdge[s];
          if (e >= 0 && e < (int)m.edgeRefs.size() && m.edgeRefs[e] == ref)
            add(m.edgePositions[s * 6 + 2]), add(m.edgePositions[s * 6 + 5]);
        }
      }
    }
  }
  return z[0] <= z[1];
}

std::vector<double> cutHeights(const Resolved& r, double zmin, double zmax) {
  std::vector<double> c;
  for (auto& x : r.rules)
    if (x.kind == Rule::Height)
      for (double z : {x.z0, x.z1})
        if (std::isfinite(z) && z > zmin + kSnap && z < zmax - kSnap) c.push_back(z);
  std::sort(c.begin(), c.end());
  c.erase(std::unique(c.begin(), c.end(), [](double a, double b) { return b - a < 2 * kSnap; }), c.end());
  return c;
}

double sampleZ(const double a[3], const double b[3], const double c[3]) {
  double ux = b[0] - a[0], uy = b[1] - a[1], uz = b[2] - a[2];
  double vx = c[0] - a[0], vy = c[1] - a[1], vz = c[2] - a[2];
  double nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
  double l = std::sqrt(nx * nx + ny * ny + nz * nz);
  return (a[2] + b[2] + c[2]) / 3 - (l > 0 ? 10 * kSnap * nz / l : 0);
}

std::shared_ptr<const BodyMesh> paintMesh(const BodyMesh& m, const Resolved& r) {
  bool any = false;
  for (auto& x : r.rules) any = any || matchesBody(x, m);
  if (!any || m.indices.empty()) return nullptr;
  auto out = std::make_shared<BodyMesh>(m);
  out->indices.clear();
  out->triFace.clear();
  std::vector<int> surf(std::max(m.nFaces, 0));
  for (int f = 0; f < m.nFaces; ++f) surf[f] = surfaceRule(r, m.bodyId, faceName(m, f));
  const std::vector<double> cuts = cutHeights(r, m.bbox[2], m.bbox[5]);

  auto& P = out->positions;
  auto& N = out->normals;
  const bool hasN = m.normals.size() == m.positions.size();
  std::map<std::tuple<uint32_t, uint32_t, int>, uint32_t> made;  // edge x cut -> vertex
  auto cutEdge = [&](uint32_t a, uint32_t b, int ci) {
    // The same end first whichever face asks: neighbours get identical points.
    auto pa = &P[a * 3], pb = &P[b * 3];
    if (std::lexicographical_compare(pb, pb + 3, pa, pa + 3)) std::swap(a, b);
    auto key = std::make_tuple(a, b, ci);
    auto it = made.find(key);
    if (it != made.end()) return it->second;
    double za = P[a * 3 + 2], zb = P[b * 3 + 2], t = (cuts[ci] - za) / (zb - za);
    float v[3], n[3];
    for (int k = 0; k < 3; ++k) {
      v[k] = (float)(P[a * 3 + k] + (P[b * 3 + k] - (double)P[a * 3 + k]) * t);
      if (hasN) n[k] = (float)(N[a * 3 + k] + (N[b * 3 + k] - (double)N[a * 3 + k]) * t);
    }
    v[2] = (float)cuts[ci];
    uint32_t id = (uint32_t)(P.size() / 3);
    P.insert(P.end(), v, v + 3);
    if (hasN) {
      double l = std::sqrt((double)n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
      for (float& x : n) x = l > 0 ? (float)(x / l) : 0.f;
      N.insert(N.end(), n, n + 3);
    }
    made[key] = id;
    return id;
  };

  auto emit = [&](uint32_t a, uint32_t b, uint32_t c, int32_t face) {
    double p[3][3];
    uint32_t id[3] = {a, b, c};
    for (int j = 0; j < 3; ++j)
      for (int k = 0; k < 3; ++k) p[j][k] = P[id[j] * 3 + k];
    int s = face >= 0 && face < (int)surf.size() ? surf[face] : -1;
    int rule = std::max(s, volumeRule(r, m.bodyId, sampleZ(p[0], p[1], p[2])));
    out->indices.insert(out->indices.end(), {a, b, c});
    out->triFace.push_back(face);
    out->triColor.push_back(rule < 0 ? 0 : r.rules[rule].rgba);
  };

  for (size_t t = 0; t + 2 < m.indices.size(); t += 3) {
    int32_t face = t / 3 < m.triFace.size() ? m.triFace[t / 3] : 0;
    std::vector<uint32_t> poly = {m.indices[t], m.indices[t + 1], m.indices[t + 2]};
    for (int ci = 0; ci < (int)cuts.size() && poly.size() >= 3; ++ci) {
      auto side = [&](uint32_t v) {
        double d = P[v * 3 + 2] - cuts[ci];
        return d > kSnap ? 1 : d < -kSnap ? -1 : 0;
      };
      bool up = false, down = false;
      for (uint32_t v : poly) up |= side(v) > 0, down |= side(v) < 0;
      if (!up) break;       // the rest of the cuts are higher
      if (!down) continue;  // wholly above this one
      std::vector<uint32_t> lo, hi;
      for (size_t i = 0; i < poly.size(); ++i) {
        uint32_t a = poly[i], b = poly[(i + 1) % poly.size()];
        int sa = side(a), sb = side(b);
        if (sa <= 0) lo.push_back(a);
        if (sa >= 0) hi.push_back(a);
        if (sa * sb < 0) {
          uint32_t v = cutEdge(a, b, ci);
          lo.push_back(v);
          hi.push_back(v);
        }
      }
      for (size_t i = 1; i + 1 < lo.size(); ++i) emit(lo[0], lo[i], lo[i + 1], face);
      poly = hi;
    }
    for (size_t i = 1; i + 1 < poly.size(); ++i) emit(poly[0], poly[i], poly[i + 1], face);
  }
  return out;
}

}  // namespace bs::paint
