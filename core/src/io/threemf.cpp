#include "io/threemf.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include <unordered_map>

#include "miniz.h"
#include "util/upath.h"

namespace bs::io {

namespace {

using V3 = std::array<double, 3>;
using Tri = std::array<uint32_t, 3>;
struct P2 {
  double x, y;
};

double orient(const P2& a, const P2& b, const P2& c) { return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x); }
bool same(const P2& a, const P2& b) { return a.x == b.x && a.y == b.y; }

// ------------------------------------------------------------------ polygon with holes -> triangles

struct Poly {
  const std::vector<V3>& v;
  P2 at(uint32_t i) const { return {v[i][0], v[i][1]}; }

  double area(const std::vector<uint32_t>& l) const {
    double s = 0;
    for (size_t i = 0; i < l.size(); ++i) {
      P2 a = at(l[i]), b = at(l[(i + 1) % l.size()]);
      s += a.x * b.y - b.x * a.y;
    }
    return s / 2;
  }
  bool inside(const std::vector<uint32_t>& l, const P2& p) const {
    bool in = false;
    for (size_t i = 0, j = l.size() - 1; i < l.size(); j = i++) {
      P2 a = at(l[i]), b = at(l[j]);
      if ((a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) in = !in;
    }
    return in;
  }
  // Is direction to q inside the corner i of loop l (interior on the left)?
  bool inCone(const std::vector<uint32_t>& l, size_t i, const P2& q) const {
    P2 a = at(l[(i + l.size() - 1) % l.size()]), b = at(l[i]), c = at(l[(i + 1) % l.size()]);
    if (orient(a, b, c) > 0) return orient(a, b, q) > 0 && orient(b, c, q) > 0;
    return orient(a, b, q) > 0 || orient(b, c, q) > 0;
  }
  // Open segment pq touches an edge of the loop (shared end points aside).
  bool blocked(const std::vector<uint32_t>& l, const P2& p, const P2& q) const {
    for (size_t i = 0; i < l.size(); ++i) {
      P2 a = at(l[i]), b = at(l[(i + 1) % l.size()]);
      if (!same(a, p) && !same(a, q) && orient(p, q, a) == 0 && (a.x - p.x) * (a.x - q.x) + (a.y - p.y) * (a.y - q.y) < 0)
        return true;
      if (same(a, p) || same(a, q) || same(b, p) || same(b, q)) continue;
      double d1 = orient(p, q, a), d2 = orient(p, q, b), d3 = orient(a, b, p), d4 = orient(a, b, q);
      if (((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))) return true;
    }
    return false;
  }

  bool bridge(std::vector<uint32_t>& outer, std::vector<std::vector<uint32_t>>& holes) const {
    auto maxX = [&](const std::vector<uint32_t>& h) {
      size_t k = 0;
      for (size_t i = 1; i < h.size(); ++i)
        if (at(h[i]).x > at(h[k]).x) k = i;
      return k;
    };
    std::sort(holes.begin(), holes.end(), [&](auto& a, auto& b) { return at(a[maxX(a)]).x > at(b[maxX(b)]).x; });
    while (!holes.empty()) {
      bool merged = false;
      for (size_t h = 0; h < holes.size() && !merged; ++h) {
        auto hole = holes[h];
        // The rightmost corner first; the others only if nothing is visible from it.
        std::vector<size_t> starts = {maxX(hole)};
        for (size_t i = 0; i < hole.size(); ++i)
          if (i != starts[0]) starts.push_back(i);
        for (size_t s : starts) {
          const P2 m = at(hole[s]);
          std::vector<std::pair<double, size_t>> cand;
          for (size_t i = 0; i < outer.size(); ++i) {
            P2 p = at(outer[i]);
            cand.push_back({(p.x - m.x) * (p.x - m.x) + (p.y - m.y) * (p.y - m.y), i});
          }
          std::sort(cand.begin(), cand.end());
          for (auto& [d, i] : cand) {
            const P2 p = at(outer[i]);
            if (!same(p, m)) {
              if (!inCone(outer, i, m) || !inCone(hole, s, p) || blocked(outer, m, p)) continue;
              bool hit = false;
              for (auto& o : holes) hit = hit || blocked(o, m, p);
              if (hit) continue;
            }
            std::vector<uint32_t> ins(hole.begin() + s, hole.end());
            ins.insert(ins.end(), hole.begin(), hole.begin() + s);
            ins.push_back(hole[s]);
            ins.push_back(outer[i]);
            outer.insert(outer.begin() + i + 1, ins.begin(), ins.end());
            holes.erase(holes.begin() + h);
            merged = true;
            break;
          }
          if (merged) break;
        }
      }
      if (!merged) return false;
    }
    return true;
  }

  // Ears. Points on a straight run are kept as corners (their walls need
  // them); flat triangles are used only when nothing else is left.
  bool ears(std::vector<uint32_t> l, std::vector<Tri>* out) const {
    size_t i = 0, idle = 0;
    bool flat = false;
    while (l.size() > 3) {
      const size_t n = l.size();
      i %= n;
      uint32_t a = l[(i + n - 1) % n], b = l[i], c = l[(i + 1) % n];
      P2 pa = at(a), pb = at(b), pc = at(c);
      double o = orient(pa, pb, pc);
      bool ok = o > 0;
      if (ok) {
        for (size_t k = 0; k < n && ok; ++k) {
          P2 q = at(l[k]);
          if (same(q, pa) || same(q, pb) || same(q, pc)) continue;
          if (orient(pa, pb, q) >= 0 && orient(pb, pc, q) >= 0 && orient(pc, pa, q) >= 0) ok = false;
        }
      } else if (flat && o == 0) {
        ok = true;
      }
      if (ok) {
        if (a != b && b != c && a != c) out->push_back({a, b, c});
        l.erase(l.begin() + i);
        ++i;  // skip one corner: fewer long fans
        idle = 0;
        flat = false;
      } else {
        ++i;
        if (++idle > n) {
          if (flat) return false;
          flat = true;
          idle = 0;
        }
      }
    }
    if (l.size() == 3 && l[0] != l[1] && l[1] != l[2] && l[0] != l[2]) {
      if (orient(at(l[0]), at(l[1]), at(l[2])) < 0) return false;
      out->push_back({l[0], l[1], l[2]});
    }
    return true;
  }

  // loops: interior on the left. false if it could not be filled exactly.
  bool fill(const std::vector<std::vector<uint32_t>>& loops, std::vector<Tri>* out) const {
    std::vector<std::vector<uint32_t>> outers, holes;
    double want = 0;
    for (auto& l : loops) {
      double a = area(l);
      want += a;
      if (a > 0) outers.push_back(l);
      else holes.push_back(l);
    }
    std::vector<std::vector<std::vector<uint32_t>>> own(outers.size());
    for (auto& h : holes) {
      int best = -1;
      double ba = 0;
      for (size_t o = 0; o < outers.size(); ++o) {
        double a = area(outers[o]);
        if (best >= 0 && a >= ba) continue;
        int votes = 0;  // by edge middles: corners may touch the outer loop
        for (size_t i = 0; i < h.size(); ++i) {
          P2 p = at(h[i]), q = at(h[(i + 1) % h.size()]);
          votes += inside(outers[o], {(p.x + q.x) / 2, (p.y + q.y) / 2}) ? 1 : -1;
        }
        if (votes > 0) best = (int)o, ba = a;
      }
      if (best < 0) {
        if (std::abs(area(h)) < 1e-9) continue;
        return false;
      }
      own[best].push_back(h);
    }
    const size_t from = out->size();
    for (size_t o = 0; o < outers.size(); ++o)
      if (!bridge(outers[o], own[o]) || !ears(outers[o], out)) return false;
    double got = 0;
    for (size_t k = from; k < out->size(); ++k) got += orient(at((*out)[k][0]), at((*out)[k][1]), at((*out)[k][2])) / 2;
    return std::abs(got - want) <= 1e-6 * std::max(1.0, std::abs(want));
  }
};

// ------------------------------------------------------------------ welding

struct Soup {
  std::vector<V3> v;
  std::vector<Tri> t;
  std::vector<int32_t> face;
};

using Edge = std::pair<uint32_t, uint32_t>;
// Directed edges without a partner in the other direction.
std::map<Edge, int> openEdges(const std::vector<Tri>& t) {
  std::map<Edge, int> e;
  for (auto& x : t)
    for (int k = 0; k < 3; ++k) {
      uint32_t a = x[k], b = x[(k + 1) % 3];
      auto r = e.find({b, a});
      if (r != e.end()) {
        if (--r->second == 0) e.erase(r);
      } else {
        ++e[{a, b}];
      }
    }
  return e;
}

Soup weld(const BodyMesh& m, double eps, const std::vector<double>& cuts) {
  Soup s;
  std::vector<uint32_t> id(m.positions.size() / 3);
  std::unordered_map<uint64_t, std::vector<uint32_t>> grid;
  const double cell = eps * 4;
  auto key = [](int64_t x, int64_t y, int64_t z) {
    return (uint64_t)x * 73856093u ^ (uint64_t)y * 19349663u ^ (uint64_t)z * 83492791u;
  };
  for (size_t i = 0; i < id.size(); ++i) {
    V3 p = {m.positions[i * 3], m.positions[i * 3 + 1], m.positions[i * 3 + 2]};
    for (double z : cuts)
      if (std::abs(p[2] - z) <= 1e-4) p[2] = z;
    int64_t c[3];
    for (int k = 0; k < 3; ++k) c[k] = (int64_t)std::floor(p[k] / cell);
    int found = -1;
    for (int dx = -1; dx <= 1 && found < 0; ++dx)
      for (int dy = -1; dy <= 1 && found < 0; ++dy)
        for (int dz = -1; dz <= 1 && found < 0; ++dz) {
          auto it = grid.find(key(c[0] + dx, c[1] + dy, c[2] + dz));
          if (it == grid.end()) continue;
          for (uint32_t j : it->second)
            if (std::abs(s.v[j][0] - p[0]) <= eps && std::abs(s.v[j][1] - p[1]) <= eps && std::abs(s.v[j][2] - p[2]) <= eps) {
              found = (int)j;
              break;
            }
        }
    if (found < 0) {
      found = (int)s.v.size();
      s.v.push_back(p);
      grid[key(c[0], c[1], c[2])].push_back((uint32_t)found);
    }
    id[i] = (uint32_t)found;
  }
  for (size_t t = 0; t + 2 < m.indices.size(); t += 3) {
    Tri x = {id[m.indices[t]], id[m.indices[t + 1]], id[m.indices[t + 2]]};
    if (x[0] == x[1] || x[1] == x[2] || x[0] == x[2]) continue;
    s.t.push_back(x);
    s.face.push_back(t / 3 < m.triFace.size() ? m.triFace[t / 3] : 0);
  }
  return s;
}

void cutAt(Soup& s, double z) {
  std::map<Edge, uint32_t> made;
  auto point = [&](uint32_t a, uint32_t b) {
    if (a > b) std::swap(a, b);
    auto it = made.find({a, b});
    if (it != made.end()) return it->second;
    double t = (z - s.v[a][2]) / (s.v[b][2] - s.v[a][2]);
    V3 p = {s.v[a][0] + (s.v[b][0] - s.v[a][0]) * t, s.v[a][1] + (s.v[b][1] - s.v[a][1]) * t, z};
    // as written to the file, so that later tests see the same points
    for (int k = 0; k < 2; ++k) p[k] = (double)(float)p[k];
    s.v.push_back(p);
    return made[{a, b}] = (uint32_t)s.v.size() - 1;
  };
  std::vector<Tri> t;
  std::vector<int32_t> f;
  for (size_t i = 0; i < s.t.size(); ++i) {
    std::vector<uint32_t> lo, hi;
    bool up = false, down = false;
    for (int k = 0; k < 3; ++k) {
      double d = s.v[s.t[i][k]][2] - z;
      up |= d > 0;
      down |= d < 0;
    }
    if (!up || !down) {
      t.push_back(s.t[i]);
      f.push_back(s.face[i]);
      continue;
    }
    for (int k = 0; k < 3; ++k) {
      uint32_t a = s.t[i][k], b = s.t[i][(k + 1) % 3];
      double da = s.v[a][2] - z, db = s.v[b][2] - z;
      if (da <= 0) lo.push_back(a);
      if (da >= 0) hi.push_back(a);
      if (da * db < 0) {
        uint32_t p = point(a, b);
        lo.push_back(p);
        hi.push_back(p);
      }
    }
    for (auto* poly : {&lo, &hi})
      for (size_t k = 1; k + 1 < poly->size(); ++k) {
        t.push_back({(*poly)[0], (*poly)[k], (*poly)[k + 1]});
        f.push_back(s.face[i]);
      }
  }
  s.t = std::move(t);
  s.face = std::move(f);
}

// Open edges -> closed loops, always taking the leftmost way on.
bool traceLoops(const std::vector<V3>& v, const std::map<Edge, int>& edges, std::vector<std::vector<uint32_t>>* out) {
  std::map<uint32_t, std::vector<uint32_t>> next;
  size_t left = 0;
  for (auto& [e, n] : edges)
    for (int k = 0; k < n; ++k) next[e.first].push_back(e.second), ++left;
  while (left > 0) {
    auto it = std::find_if(next.begin(), next.end(), [](auto& x) { return !x.second.empty(); });
    const uint32_t first = it->first;
    uint32_t prev = first, cur = it->second.back();
    it->second.pop_back();
    --left;
    std::vector<uint32_t> loop = {first};
    while (cur != first) {
      loop.push_back(cur);
      auto n = next.find(cur);
      if (n == next.end() || n->second.empty()) return false;
      size_t best = 0;
      double ba = -10;
      double ix = v[cur][0] - v[prev][0], iy = v[cur][1] - v[prev][1];
      for (size_t k = 0; k < n->second.size(); ++k) {
        double ox = v[n->second[k]][0] - v[cur][0], oy = v[n->second[k]][1] - v[cur][1];
        double a = std::atan2(ix * oy - iy * ox, ix * ox + iy * oy);
        if (a > 3.14159265) a = -3.2;  // straight back is the last choice
        if (a > ba) ba = a, best = k;
      }
      prev = cur;
      cur = n->second[best];
      n->second.erase(n->second.begin() + best);
      --left;
    }
    // A loop may pass one corner twice: split it there.
    std::vector<uint32_t> st;
    for (uint32_t x : loop) {
      auto f = std::find(st.begin(), st.end(), x);
      if (f != st.end()) {
        std::vector<uint32_t> part(f, st.end());
        if (part.size() >= 3) out->push_back(part);
        st.erase(f + 1, st.end());
      } else {
        st.push_back(x);
      }
    }
    if (st.size() >= 3) out->push_back(st);
  }
  return true;
}

PrintMesh compact(const std::vector<V3>& v, std::vector<Tri> t, std::vector<uint32_t> color) {
  PrintMesh m;
  std::vector<int64_t> to(v.size(), -1);
  for (auto& x : t)
    for (uint32_t& i : x) {
      if (to[i] < 0) {
        to[i] = (int64_t)m.v.size();
        m.v.push_back(v[i]);
      }
      i = (uint32_t)to[i];
    }
  m.t = std::move(t);
  m.color = std::move(color);
  return m;
}
}  // namespace

std::vector<PrintPart> printParts(const PrintBody& b, const paint::Resolved& paint, bool* whole) {
  if (whole) *whole = false;
  double z0 = INFINITY, z1 = -INFINITY;
  for (size_t i = 2; i < b.mesh.positions.size(); i += 3) {
    z0 = std::min(z0, (double)b.mesh.positions[i]);
    z1 = std::max(z1, (double)b.mesh.positions[i]);
  }
  if (!(z1 > z0)) return {};
  auto rgba = [&](int rule) { return rule < 0 ? 0u : paint.rules[rule].rgba; };
  // Heights where the colour of the solid really changes.
  std::vector<double> all = paint::cutHeights(paint, z0, z1), cuts;
  std::vector<uint32_t> slab;
  for (size_t i = 0; i <= all.size(); ++i) {
    double lo = i ? all[i - 1] : z0, hi = i < all.size() ? all[i] : z1;
    uint32_t c = rgba(paint::volumeRule(paint, b.id, (lo + hi) / 2));
    if (!slab.empty() && slab.back() == c) continue;
    if (i) cuts.push_back(lo);
    slab.push_back(c);
  }
  std::vector<int> surf;
  for (int f = 0; f < b.mesh.nFaces; ++f)
    surf.push_back(paint::surfaceRule(paint, b.id, f < (int)b.faceNames.size() ? b.faceNames[f] : ""));

  // Triangles are cut at every height a rule names: a painted face can cover
  // one band and not the next.
  Soup s = weld(b.mesh, 1e-5, all);
  if (!openEdges(s.t).empty()) {
    Soup w = weld(b.mesh, 1e-3, all);
    if (openEdges(w.t).empty()) s = std::move(w);
  }
  for (double z : all) cutAt(s, z);
  auto sample = [&](size_t i) { return paint::sampleZ(s.v[s.t[i][0]].data(), s.v[s.t[i][1]].data(), s.v[s.t[i][2]].data()); };
  std::vector<uint32_t> color(s.t.size());
  std::vector<int> layer(s.t.size());
  for (size_t i = 0; i < s.t.size(); ++i) {
    double z = sample(i);
    int f = s.face[i] >= 0 && s.face[i] < (int)surf.size() ? surf[s.face[i]] : -1;
    color[i] = rgba(std::max(f, paint::volumeRule(paint, b.id, z)));
    layer[i] = (int)(std::lower_bound(cuts.begin(), cuts.end(), z) - cuts.begin());
  }

  std::vector<PrintPart> out;
  std::vector<std::vector<Tri>> caps(cuts.size());
  bool ok = true;
  for (size_t c = 0; c < cuts.size() && ok; ++c) {
    std::vector<Tri> below;
    for (size_t i = 0; i < s.t.size(); ++i)
      if (layer[i] <= (int)c) below.push_back(s.t[i]);
    // The lid closes the open edges: it runs along them the other way.
    std::map<Edge, int> rim;
    for (auto& [e, n] : openEdges(below)) {
      if (s.v[e.first][2] != cuts[c] || s.v[e.second][2] != cuts[c]) ok = false;
      rim[{e.second, e.first}] = n;
    }
    std::vector<std::vector<uint32_t>> loops;
    ok = ok && traceLoops(s.v, rim, &loops) && Poly{s.v}.fill(loops, &caps[c]);
  }
  auto finish = [&](std::vector<Tri> t, std::vector<uint32_t> col, uint32_t solid, size_t own) {
    // Every painted-over side the same colour: the solid itself is that colour.
    bool one = own > 0;
    for (size_t i = 1; i < own && one; ++i) one = col[i] == col[0];
    if (one) solid = col[0];
    for (size_t i = own; i < col.size(); ++i) col[i] = solid;
    PrintPart p;
    p.name = b.name;
    p.color = solid;
    p.mesh = compact(s.v, std::move(t), std::move(col));
    out.push_back(std::move(p));
  };
  if (!ok) {
    if (whole) *whole = true;
    finish(s.t, color, slab.front(), s.t.size());
    return out;
  }
  for (size_t k = 0; k <= cuts.size(); ++k) {
    std::vector<Tri> t;
    std::vector<uint32_t> col;
    for (size_t i = 0; i < s.t.size(); ++i)
      if (layer[i] == (int)k) t.push_back(s.t[i]), col.push_back(color[i]);
    const size_t own = t.size();
    if (k > 0)
      for (auto& x : caps[k - 1]) t.push_back({x[0], x[2], x[1]});
    if (k < cuts.size()) t.insert(t.end(), caps[k].begin(), caps[k].end());
    if (t.empty()) continue;
    col.resize(t.size(), slab[k]);
    finish(std::move(t), std::move(col), slab[k], own);
  }
  return out;
}

namespace {
std::string xml(const std::string& s) {
  std::string o;
  for (char c : s) {
    if (c == '&') o += "&amp;";
    else if (c == '<') o += "&lt;";
    else if (c == '>') o += "&gt;";
    else if (c == '"') o += "&quot;";
    else if ((unsigned char)c < 0x20) o += ' ';
    else o += c;
  }
  return o;
}
std::string num(double v) {
  char b[40];
  std::snprintf(b, sizeof b, "%.6f", v);
  std::string s = b;
  for (char& c : s)
    if (c == ',') c = '.';
  while (s.back() == '0') s.pop_back();
  if (s.back() == '.') s.pop_back();
  return s == "-0" ? "0" : s;
}
// Triangle painted wholly with one filament, as Bambu Studio, OrcaSlicer and
// PrusaSlicer store it (TriangleSelector: hex digits, last one first).
std::string paintCode(int slot) {
  static const char* hex = "0123456789ABCDEF";
  if (slot < 3) return std::string(1, hex[slot << 2]);
  std::string tail;
  int n = slot - 3;
  while (n >= 15) tail = "F" + tail, n -= 15;
  return std::string(1, hex[n]) + tail + "C";
}
}  // namespace

bool write3mf(const std::string& path, const std::string& title, const std::vector<PrintBody>& bodies,
              const paint::Resolved& paint, const std::function<bool(double)>& progress, std::string* err) {
  std::vector<PrintPart> parts;
  for (size_t i = 0; i < bodies.size(); ++i) {
    if (progress && !progress(0.5 + 0.3 * i / bodies.size())) return *err = "Отменено", false;
    bool whole = false;
    for (auto& p : printParts(bodies[i], paint, &whole)) parts.push_back(std::move(p));
  }
  if (parts.empty()) return *err = "Нет тел для экспорта", false;

  // Slots from the bed up: the filament the print starts with is the first.
  std::map<uint32_t, double> low;
  for (auto& p : parts) {
    auto see = [&](uint32_t c, double z) {
      auto it = low.find(c);
      if (it == low.end() || z < it->second) low[c] = z;
    };
    for (size_t i = 0; i < p.mesh.t.size(); ++i)
      for (uint32_t v : p.mesh.t[i]) {
        see(p.color, p.mesh.v[v][2]);
        see(p.mesh.color[i], p.mesh.v[v][2] + 1e-6);
      }
  }
  std::vector<std::pair<double, uint32_t>> order;
  for (auto& [c, z] : low) order.push_back({z, c});
  std::sort(order.begin(), order.end());
  std::map<uint32_t, int> slot;
  for (auto& [z, c] : order) slot[c] = (int)slot.size() + 1;
  if (slot.size() > 16) return *err = "Больше 16 цветов: слайсеры столько не поддерживают", false;

  std::string m =
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<model unit=\"millimeter\" xml:lang=\"en-US\" "
      "xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\" "
      "xmlns:slic3rpe=\"http://schemas.slic3r.org/3mf/2017/06\">\n"
      " <metadata name=\"Title\">" + xml(title) + "</metadata>\n <metadata name=\"Application\">BlueSketch</metadata>\n <resources>\n"
      "  <basematerials id=\"1\">\n";
  for (auto& [z, c] : order) {
    const std::string t = paint::colorText(c ? c : BodyMesh().color);
    m += "   <base name=\"" + t + "\" displaycolor=\"" + t + "FF\"/>\n";
  }
  m += "  </basematerials>\n";
  std::string orca, prusa = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<config>\n", comps;
  for (size_t i = 0; i < parts.size(); ++i) {
    if (progress && !progress(0.8 + 0.15 * i / parts.size())) return *err = "Отменено", false;
    const PrintPart& p = parts[i];
    const std::string id = std::to_string(i + 2), ex = std::to_string(slot[p.color]);
    const std::string name = xml(p.name + " " + paint::colorText(p.color ? p.color : BodyMesh().color));
    m += "  <object id=\"" + id + "\" type=\"model\" name=\"" + name + "\" pid=\"1\" pindex=\"" +
         std::to_string(slot[p.color] - 1) + "\">\n   <mesh>\n    <vertices>\n";
    for (auto& v : p.mesh.v)
      m += "     <vertex x=\"" + num(v[0]) + "\" y=\"" + num(v[1]) + "\" z=\"" + num(v[2]) + "\"/>\n";
    m += "    </vertices>\n    <triangles>\n";
    for (size_t k = 0; k < p.mesh.t.size(); ++k) {
      auto& t = p.mesh.t[k];
      m += "     <triangle v1=\"" + std::to_string(t[0]) + "\" v2=\"" + std::to_string(t[1]) + "\" v3=\"" + std::to_string(t[2]) + "\"";
      if (p.mesh.color[k] != p.color) {
        const int s = slot[p.mesh.color[k]];
        const std::string code = paintCode(s);
        m += " pid=\"1\" p1=\"" + std::to_string(s - 1) + "\" paint_color=\"" + code + "\" slic3rpe:mmu_segmentation=\"" + code + "\"";
      }
      m += "/>\n";
    }
    m += "    </triangles>\n   </mesh>\n  </object>\n";
    comps += "    <component objectid=\"" + id + "\"/>\n";
    orca += "  <part id=\"" + id + "\" subtype=\"normal_part\">\n   <metadata key=\"name\" value=\"" + name +
            "\"/>\n   <metadata key=\"extruder\" value=\"" + ex + "\"/>\n  </part>\n";
    prusa += " <object id=\"" + id + "\" instances_count=\"1\">\n  <metadata type=\"object\" key=\"name\" value=\"" + name +
             "\"/>\n  <metadata type=\"object\" key=\"extruder\" value=\"" + ex + "\"/>\n  <volume firstid=\"0\" lastid=\"" +
             std::to_string(p.mesh.t.size() - 1) + "\">\n   <metadata type=\"volume\" key=\"name\" value=\"" + name +
             "\"/>\n   <metadata type=\"volume\" key=\"extruder\" value=\"" + ex + "\"/>\n  </volume>\n </object>\n";
  }
  const std::string top = std::to_string(parts.size() + 2);
  m += "  <object id=\"" + top + "\" type=\"model\" name=\"" + xml(title) + "\">\n   <components>\n" + comps +
       "   </components>\n  </object>\n </resources>\n <build>\n  <item objectid=\"" + top + "\"/>\n </build>\n</model>\n";
  orca = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<config>\n <object id=\"" + top + "\">\n  <metadata key=\"name\" value=\"" +
         xml(title) + "\"/>\n  <metadata key=\"extruder\" value=\"" + std::to_string(slot[parts[0].color]) + "\"/>\n" + orca +
         " </object>\n</config>\n";
  prusa += "</config>\n";
  const std::string types =
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">\n"
      " <Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>\n"
      " <Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/>\n"
      " <Default Extension=\"config\" ContentType=\"text/xml\"/>\n</Types>\n";
  const std::string rels =
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\n"
      " <Relationship Target=\"/3D/3dmodel.model\" Id=\"rel-1\" Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/>\n"
      "</Relationships>\n";

  mz_zip_archive zip{};
  if (!mz_zip_writer_init_heap(&zip, 0, 64 * 1024)) return *err = "zip init", false;
  bool ok = true;
  for (auto& [n, d] : std::initializer_list<std::pair<const char*, const std::string*>>{
           {"[Content_Types].xml", &types}, {"_rels/.rels", &rels}, {"3D/3dmodel.model", &m},
           {"Metadata/model_settings.config", &orca}, {"Metadata/Slic3r_PE_model.config", &prusa}})
    ok = ok && mz_zip_writer_add_mem(&zip, n, d->data(), d->size(), MZ_DEFAULT_COMPRESSION);
  void* buf = nullptr;
  size_t sz = 0;
  ok = ok && mz_zip_writer_finalize_heap_archive(&zip, &buf, &sz);
  if (ok) {
    std::ofstream f(u8path(path), std::ios::binary);
    f.write((const char*)buf, (std::streamsize)sz);
    f.close();
    ok = (bool)f;
  }
  if (buf) mz_free(buf);
  mz_zip_writer_end(&zip);
  if (!ok) return *err = "Не удалось записать файл " + path, false;
  if (progress) progress(1.0);
  return true;
}

}  // namespace bs::io
