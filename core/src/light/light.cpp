#include "light/light.h"

#include <cmath>
#include <cstdio>

#include "doc/scene.h"
#include "light/vec.h"

namespace bs::light {

namespace {
// Low-discrepancy pairs (R2 sequence): any prefix covers the square evenly.
void r2(int i, double* a, double* b) {
  *a = std::fmod(0.5 + 0.7548776662466927 * (i + 1), 1.0);
  *b = std::fmod(0.5 + 0.5698402909980532 * (i + 1), 1.0);
}

const char* shapeName(Light::Shape s) {
  switch (s) {
    case Light::Disc: return "disc";
    case Light::Rect: return "rect";
    case Light::Sphere: return "sphere";
    case Light::Cylinder: return "cylinder";
    default: return "body";
  }
}

void addTri(std::vector<float>& o, const V3& a, const V3& b, const V3& c) {
  for (const V3* p : {&a, &b, &c}) {
    o.push_back((float)p->x);
    o.push_back((float)p->y);
    o.push_back((float)p->z);
  }
}

// Closed cylinder around `axis`: from `base` over `h`, triangles facing out.
void addCylinder(std::vector<float>& o, V3 base, V3 axis, V3 x, V3 y, double r, double h, int seg) {
  V3 top = base + axis * h;
  for (int i = 0; i < seg; ++i) {
    double a0 = 2 * kPi * i / seg, a1 = 2 * kPi * (i + 1) / seg;
    V3 d0 = x * (r * std::cos(a0)) + y * (r * std::sin(a0));
    V3 d1 = x * (r * std::cos(a1)) + y * (r * std::sin(a1));
    addTri(o, base + d0, base + d1, top + d1);
    addTri(o, base + d0, top + d1, top + d0);
    addTri(o, top, top + d0, top + d1);
    addTri(o, base, base + d1, base + d0);
  }
}
}  // namespace

Beam::Beam(double beam) {
  beam = std::clamp(beam, 0.5 * kPi / 180, 2 * kPi);
  double c = std::cos(beam / 2);
  // Up to 170 degrees: cos^k, the usual LED law (120 degrees = Lambert). Wider
  // sources also shine sideways and back: ((1 + cos) / 2)^k, even at 360.
  wide_ = beam > 170 * kPi / 180;
  if (wide_) {
    double b = (1 + c) / 2;
    k_ = b < 1e-12 ? 0 : std::log(0.5) / std::log(b);
    peak = (k_ + 1) / (4 * kPi);
  } else {
    k_ = std::log(0.5) / std::log(c);
    peak = (k_ + 1) / (2 * kPi);
  }
}

double Beam::at(double c) const {
  if (wide_) return k_ == 0 ? 1 : std::pow(std::max(0.0, (1 + c) / 2), k_);
  return c <= 0 ? 0 : k_ == 1 ? c : std::pow(c, k_);
}

std::vector<Emit> emitters(const Light& l, int n, const BodyMesh* body) {
  std::vector<Emit> out;
  n = std::max(1, n);
  V3 o(l.frame.o), x(l.frame.x), y(l.frame.y), z(l.frame.n);
  auto add = [&](V3 p, V3 d, bool lambert) {
    Emit e;
    p.to(e.p);
    d.to(e.n);
    e.lambert = lambert;
    e.flux = 0;
    out.push_back(e);
  };
  switch (l.shape) {
    case Light::Disc:
      if (l.diameter <= 0) n = 1;
      for (int i = 0; i < n; ++i) {
        // Sunflower spiral: equal areas.
        double r = n == 1 ? 0 : l.diameter / 2 * std::sqrt((i + 0.5) / n), a = i * 2.399963229728653;
        add(o + x * (r * std::cos(a)) + y * (r * std::sin(a)), z, false);
      }
      break;
    case Light::Rect:
      if (l.width <= 0 && l.length <= 0) n = 1;
      for (int i = 0; i < n; ++i) {
        double a = 0.5, b = 0.5;
        if (n > 1) r2(i, &a, &b);
        add(o + x * ((a - 0.5) * l.width) + y * ((b - 0.5) * l.length), z, false);
      }
      break;
    case Light::Sphere:
      for (int i = 0; i < n; ++i) {
        double h = 1 - 2 * (i + 0.5) / n, r = std::sqrt(1 - h * h), a = i * 2.399963229728653;
        V3 d = x * (r * std::cos(a)) + y * (r * std::sin(a)) + z * h;
        add(o + d * (l.diameter / 2), d, true);
      }
      break;
    case Light::Cylinder: {
      double r = l.diameter / 2, side = 2 * r * l.length, cap = r * r;  // areas / pi
      double all = side + 2 * cap;
      for (int i = 0; i < n; ++i) {
        double a, b;
        r2(i, &a, &b);
        double s = a * all, t = b * 2 * kPi;
        V3 d = x * std::cos(t) + y * std::sin(t);
        if (s < side) {
          add(o + d * r + z * ((s / side - 0.5) * l.length), d, true);
        } else {
          double q = (s - side) / cap;
          double up = q < 1 ? 1 : -1;
          add(o + d * (r * std::sqrt(q < 1 ? q : std::min(1.0, q - 1))) + z * (up * l.length / 2), z * up, true);
        }
      }
      break;
    }
    case Light::Body: {
      if (!body || body->indices.empty()) break;
      size_t nt = body->indices.size() / 3;
      auto vtx = [&](size_t t, int k) { return V3(&body->positions[body->indices[t * 3 + k] * 3]); };
      std::vector<double> sum(nt);
      double total = 0;
      for (size_t t = 0; t < nt; ++t) {
        V3 a = vtx(t, 0);
        sum[t] = total += cross(vtx(t, 1) - a, vtx(t, 2) - a).len();
      }
      if (total <= 0) break;
      size_t t = 0;
      for (int i = 0; i < n; ++i) {
        double want = total * (i + 0.5) / n, a, b;
        while (t + 1 < nt && sum[t] < want) ++t;
        r2(i, &a, &b);
        if (a + b > 1) a = 1 - a, b = 1 - b;
        V3 p0 = vtx(t, 0), e1 = vtx(t, 1) - p0, e2 = vtx(t, 2) - p0;
        V3 g = cross(e1, e2).unit();
        // Which way is out: the vertex normals know.
        V3 vn(&body->normals[body->indices[t * 3] * 3]);
        if (dot(g, vn) < 0) g = g * -1.0;
        add(p0 + e1 * a + e2 * b, g, true);
      }
      break;
    }
  }
  for (auto& e : out) e.flux = l.lumens / (double)out.size();
  return out;
}

std::vector<float> emitterMesh(const Light& l) {
  std::vector<float> t;
  V3 o(l.frame.o), x(l.frame.x), y(l.frame.y), z(l.frame.n);
  // A point source still needs something to look at.
  double r = std::max(l.diameter / 2, 0.25);
  const int seg = 32;
  if (l.shape == Light::Disc) {
    addCylinder(t, o - z * (0.05 * r), z, x, y, r, 0.1 * r, seg);
  } else if (l.shape == Light::Rect) {
    double w = std::max(l.width, 0.5) / 2, h = std::max(l.length, 0.5) / 2, d = 0.05 * std::min(w, h);
    V3 c[8];
    for (int i = 0; i < 8; ++i) c[i] = o + x * (i & 1 ? w : -w) + y * (i & 2 ? h : -h) + z * (i & 4 ? d : -d);
    static const int q[6][4] = {{0, 2, 3, 1}, {4, 5, 7, 6}, {0, 1, 5, 4}, {2, 6, 7, 3}, {0, 4, 6, 2}, {1, 3, 7, 5}};
    for (auto& f : q) addTri(t, c[f[0]], c[f[1]], c[f[2]]), addTri(t, c[f[0]], c[f[2]], c[f[3]]);
  } else if (l.shape == Light::Cylinder) {
    addCylinder(t, o - z * (l.length / 2), z, x, y, r, std::max(l.length, 0.1), seg);
  } else if (l.shape == Light::Sphere) {
    const int rows = 16;
    auto at = [&](int i, int j) {
      double a = kPi * i / rows, b = 2 * kPi * j / seg;
      return o + (z * std::cos(a) + x * (std::sin(a) * std::cos(b)) + y * (std::sin(a) * std::sin(b))) * r;
    };
    for (int i = 0; i < rows; ++i)
      for (int j = 0; j < seg; ++j) {
        if (i > 0) addTri(t, at(i, j), at(i + 1, j), at(i, j + 1));
        if (i + 1 < rows) addTri(t, at(i, j + 1), at(i + 1, j), at(i + 1, j + 1));
      }
  }
  return t;
}

std::vector<float> holderMesh(const Light& l) {
  std::vector<float> t;
  if (l.holderDiameter <= 0 || l.holderHeight <= 0) return t;
  V3 o(l.frame.o), z(l.frame.n);
  addCylinder(t, o - z * (l.holderGap + l.holderHeight), z, V3(l.frame.x), V3(l.frame.y), l.holderDiameter / 2,
              l.holderHeight, 48);
  return t;
}

bool meshCentre(const BodyMesh& m, double centre[3], double* radius) {
  V3 c;
  double total = 0;
  for (size_t t = 0; t + 2 < m.indices.size(); t += 3) {
    V3 a(&m.positions[m.indices[t] * 3]), b(&m.positions[m.indices[t + 1] * 3]), d(&m.positions[m.indices[t + 2] * 3]);
    double s = cross(b - a, d - a).len();
    c = c + (a + b + d) * (s / 3);
    total += s;
  }
  if (total <= 0) return false;
  c = c * (1 / total);
  double r = 0;
  for (size_t i = 0; i + 2 < m.positions.size(); i += 3) r = std::max(r, (V3(&m.positions[i]) - c).len());
  c.to(centre);
  if (radius) *radius = r;
  return true;
}

json lightJson(const Light& l) {
  auto v = [](const double* p) { return json::array({p[0], p[1], p[2]}); };
  char col[8];
  std::snprintf(col, sizeof col, "#%06X", l.rgb & 0xFFFFFFu);
  json j = {{"id", l.id},
            {"kind", l.kind},
            {"preset", l.preset},
            {"on", l.on},
            {"position", v(l.frame.o)},
            {"direction", v(l.frame.n)},
            {"x", v(l.frame.x)},
            {"y", v(l.frame.y)},
            {"shape", shapeName(l.shape)},
            {"diameter", l.diameter},
            {"width", l.width},
            {"length", l.length},
            {"radius", l.radius},
            {"beam", l.beam},
            {"lumens", l.lumens},
            {"color", col},
            {"body", l.body ? json("body:" + std::to_string(l.body)) : json(nullptr)},
            {"place", nullptr},
            {"holder", nullptr},
            {"screen", {{"origin", v(l.screen.o)}, {"x", v(l.screen.x)}, {"y", v(l.screen.y)}, {"size", l.screenSize}}}};
  if (l.shape != Light::Body)
    j["place"] = {{"origin", v(l.place.o)}, {"x", v(l.place.x)}, {"y", v(l.place.y)}, {"normal", v(l.place.n)}};
  if (l.holderDiameter > 0 && l.holderHeight > 0)
    j["holder"] = {{"diameter", l.holderDiameter}, {"height", l.holderHeight}, {"gap", l.holderGap}};
  return j;
}

}  // namespace bs::light
