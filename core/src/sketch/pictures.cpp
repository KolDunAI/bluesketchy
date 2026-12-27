// Pictures in a sketch: contours traced from an SVG or a photo (src/image). Their lines and
// arcs are ordinary curves for snapping, regions and 3D, but the solver sees them as constants
// and the file keeps them packed: thousands of them cost about as much as one.
#include <algorithm>
#include <cmath>
#include <cstring>

#include "image/image.h"
#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr char k64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string pack64(const std::string& b) {
  std::string s;
  s.reserve(b.size() * 4 / 3 + 4);
  for (size_t i = 0; i < b.size(); i += 3) {
    uint32_t v = 0;
    for (size_t k = 0; k < 3; ++k) v = v << 8 | (i + k < b.size() ? (uint8_t)b[i + k] : 0);
    for (size_t k = 0; k < 4; ++k) s += k64[v >> (18 - 6 * k) & 63];
  }
  return s;
}
std::string unpack64(const std::string& s) {
  static const auto table = [] {
    std::array<int8_t, 256> t;
    t.fill(-1);
    for (int i = 0; i < 64; ++i) t[(uint8_t)k64[i]] = (int8_t)i;
    return t;
  }();
  std::string b;
  b.reserve(s.size() * 3 / 4);
  for (size_t i = 0; i + 3 < s.size(); i += 4) {
    uint32_t v = 0;
    for (size_t k = 0; k < 4; ++k) v = v << 6 | (uint32_t)std::max<int8_t>(0, table[(uint8_t)s[i + k]]);
    b += (char)(v >> 16), b += (char)(v >> 8), b += (char)v;
  }
  return b;
}
template <class T>
void put(std::string& b, T v) {
  char c[sizeof(T)];
  std::memcpy(c, &v, sizeof(T));
  b.append(c, sizeof(T));
}
struct In {
  const std::string& b;
  size_t at = 0;
  bool ok = true;
  template <class T>
  T get() {
    T v{};
    if (at + sizeof(T) > b.size()) return ok = false, v;
    std::memcpy(&v, b.data() + at, sizeof(T));
    at += sizeof(T);
    return v;
  }
};
int pointCount(EType t) { return t == Line ? 2 : t == Circle ? 1 : 3; }
constexpr double kTwoPi = 6.283185307179586;
}  // namespace

Status Sketch::setPicture(const img::Result& res, const json& options, double w, double h, int64_t replace, json* out) {
  if (res.contours.empty()) return Status::Err(BS_ERR_INVALID_ARG, "В картинке не нашлось контуров: измените порог или вид обработки");
  if (replace && !pics_.count(replace)) return Status::Err(BS_ERR_NOT_FOUND, "Картинка не найдена");
  img::Options o;
  if (Status st = img::Options::fromJson(options, &o); !st.ok()) return st;
  pushUndo();
  Picture p;
  const int64_t pid = p.id = replace ? replace : newId();
  p.options = options;
  p.w = w, p.h = h;
  p.pieces = res.pieces;
  if (replace) {
    std::vector<int64_t> old;
    for (auto& [id, e] : ents_)
      if (e.picture == replace && e.type != Point) old.push_back(id);
    deleteEntitiesNoUndo(old);
  }
  const double c = std::cos(o.angle), s = std::sin(o.angle);
  auto X = [&](double x, double y) { return o.x + c * x - s * y; };
  auto Y = [&](double x, double y) { return o.y + s * x + c * y; };
  int edges = 0;
  for (auto& k : res.contours) {
    // Which side of the way it is drawn the material is on.
    int side = 0;
    if (!k.open) {
      const auto t = img::tessellate(k.segs, res.tolerance > 0 ? res.tolerance : 0.1);
      double a = 0;
      for (size_t i = 0, j = t.size() - 1; i < t.size(); j = i++) a += t[j][0] * t[i][1] - t[i][0] * t[j][1];
      side = (a > 0) != k.hole ? 1 : -1;
    }
    for (auto& g : k.segs) {
      int64_t id;
      bool natural = true;  // drawn from the entity's start to its end
      if (g.kind == img::Seg::Circle) {
        id = addCircleRaw(X(g.cx, g.cy), Y(g.cx, g.cy), g.r);
      } else if (g.kind == img::Seg::Arc) {
        const double a0 = std::atan2(g.y0 - g.cy, g.x0 - g.cx) + o.angle, a1 = std::atan2(g.y1 - g.cy, g.x1 - g.cx) + o.angle;
        natural = g.ccw;
        id = addArcRaw(X(g.cx, g.cy), Y(g.cx, g.cy), g.r, natural ? a0 : a1, natural ? a1 : a0);
      } else {
        id = addLineRaw(X(g.x0, g.y0), Y(g.x0, g.y0), X(g.x1, g.y1), Y(g.x1, g.y1));
      }
      Entity& e = ents_[id];
      e.picture = p.id;
      e.side = (int8_t)(natural ? side : -side);
      for (int64_t q : pointsOf(e)) ents_[q].picture = p.id;
      ++edges;
    }
  }
  pics_[p.id] = std::move(p);
  touch();
  solve();
  *out = {{"picture", pid}, {"edges", edges}, {"pieces", res.pieces}};
  return Status::Ok();
}

Status Sketch::unlinkPicture(int64_t id) {
  if (!pics_.count(id)) return Status::Err(BS_ERR_NOT_FOUND, "Картинка не найдена");
  std::vector<int64_t> curves;
  for (auto& [eid, e] : ents_)
    if (e.picture == id && e.type != Point) curves.push_back(eid);
  if (curves.size() > kMaxFreeCurves)
    return Status::Err(BS_ERR_INVALID_ARG, "В картинке " + std::to_string(curves.size()) + " линий. Обычными можно сделать до " +
                                               std::to_string(kMaxFreeCurves) + ": уменьшите подробность");
  pushUndo();
  // Ends that meet get joined, or the contours would fall apart at the first drag.
  std::map<std::pair<int64_t, int64_t>, std::vector<int64_t>> at;
  auto cell = [](double v) { return (int64_t)std::llround(v * 1e4); };
  for (int64_t cid : curves) {
    const Entity e = ents_[cid];
    if (e.type == Circle) continue;
    for (int k = e.type == Line ? 0 : 1, n = 0; n < 2; ++k, ++n) {
      const Entity& q = ents_[e.pts[k]];
      int64_t mate = 0;
      for (int dx = -1; dx <= 1 && !mate; ++dx)
        for (int dy = -1; dy <= 1 && !mate; ++dy)
          if (auto it = at.find({cell(q.x) + dx, cell(q.y) + dy}); it != at.end() && !it->second.empty())
            mate = it->second.back(), it->second.pop_back();
      if (mate) addConsRaw(BS_SKC_COINCIDENT, {mate, q.id});
      else at[{cell(q.x), cell(q.y)}].push_back(q.id);
    }
  }
  for (auto& [eid, e] : ents_)
    if (e.picture == id) e.picture = 0, e.side = 0;
  pics_.erase(id);
  touch();
  solve();
  return Status::Ok();
}

void Sketch::dropEmptyPictures() {
  if (pics_.empty()) return;
  std::set<int64_t> live;
  for (auto& [id, e] : ents_)
    if (e.picture) live.insert(e.picture);
  for (auto it = pics_.begin(); it != pics_.end();) it = live.count(it->first) ? std::next(it) : pics_.erase(it);
}

std::set<int64_t> Sketch::picturesOf(const std::vector<int64_t>& ids) const {
  std::set<int64_t> r;
  for (int64_t id : ids)
    if (const Entity* e = entity(id); e && e->picture && pics_.count(e->picture)) r.insert(e->picture);
  return r;
}

void Sketch::wholePictures(std::vector<int64_t>& curves) const {
  const auto pics = picturesOf(curves);
  if (pics.empty()) return;
  std::set<int64_t> have(curves.begin(), curves.end());
  for (auto& [id, e] : ents_)
    if (e.type != Point && pics.count(e.picture) && have.insert(id).second) curves.push_back(id);
}

bool Sketch::onlyPictures(const std::vector<int64_t>& refs) const {
  bool any = false;
  for (int64_t id : refs) {
    const Entity* e = entity(id);  // nullptr: origin and axes
    if (e && !e->picture && !e->external) return false;
    any |= e && e->picture;
  }
  return any;
}

Status Sketch::fewPictureCurves(const std::vector<int64_t>& curves) const {
  size_t n = 0;
  for (int64_t id : curves)
    if (const Entity* e = entity(id); e && e->picture) ++n;
  if (n <= kMaxFreeCurves) return Status::Ok();
  return Status::Err(BS_ERR_INVALID_ARG, "Выбрано " + std::to_string(n) + " линий картинки, здесь можно до " +
                                             std::to_string(kMaxFreeCurves) + ". Уменьшите подробность картинки");
}

void Sketch::copyPictures(const std::vector<int64_t>& src, const std::vector<int64_t>& created, double dx, double dy,
                          double angle, double cx, double cy, double scale) {
  std::map<int64_t, size_t> total, chosen;
  for (auto& [id, e] : ents_)
    if (e.picture && e.type != Point) ++total[e.picture];
  for (int64_t id : src) ++chosen[ents_[id].picture];
  std::map<int64_t, int64_t> twin;
  for (auto& [pid, n] : total) {
    if (!chosen.count(pid) || chosen[pid] != n) continue;  // some lines only: ordinary copies
    Picture p = pics_[pid];
    p.id = twin[pid] = newId();
    pics_[p.id] = std::move(p);
    placePicture(twin[pid], dx, dy, angle, cx, cy, scale);
  }
  std::set<int64_t> fixed;
  for (size_t i = 0; i < src.size() && i < created.size(); ++i) {
    const Entity s = ents_[src[i]];
    auto t = twin.find(s.picture);
    if (!s.picture || t == twin.end()) continue;
    Entity& e = ents_[created[i]];
    e.picture = t->second, e.side = s.side;
    fixed.insert(e.id);
    for (int64_t p : pointsOf(e)) ents_[p].picture = e.picture, fixed.insert(p);
  }
}

void Sketch::placePicture(int64_t id, double dx, double dy, double angle, double cx, double cy, double scale) {
  auto it = pics_.find(id);
  if (it == pics_.end()) return;
  json& o = it->second.options;
  auto num = [&](const char* k, double d) { return o.contains(k) && o[k].is_number() ? o[k].get<double>() : d; };
  const double c = std::cos(angle), s = std::sin(angle), x = (num("x", 0) - cx) * scale, y = (num("y", 0) - cy) * scale;
  o["x"] = cx + x * c - y * s + dx, o["y"] = cy + x * s + y * c + dy;
  o["angle"] = std::remainder(num("angle", 0) + angle, kTwoPi);
  if (scale == 1) return;
  // Everything measured in mm grows along.
  const img::Options d;
  o["width"] = num("width", d.width) * scale, o["tolerance"] = num("tolerance", d.tolerance) * scale;
  o["speck"] = num("speck", d.speck) * scale;
  if (o.contains("frame") && o["frame"].is_object())
    for (const char* k : {"margin", "corner"})
      if (o["frame"].contains(k)) o["frame"][k] = o["frame"][k].get<double>() * scale;
  if (o.contains("toggles"))
    for (auto& p : o["toggles"])
      for (auto& v : p) v = v.get<double>() * scale;
  if (o.contains("bridges") && o["bridges"].is_object()) {
    o["bridges"]["width"] = o["bridges"].value("width", d.bridgeWidth) * scale;
    if (o["bridges"].contains("list"))
      for (auto& p : o["bridges"]["list"])
        for (auto& v : p) v = v.get<double>() * scale;
  }
}

json Sketch::picturesJson() const {
  json r = json::array();
  for (auto& [id, p] : pics_) {
    int n = 0;
    double b[4] = {1e300, 1e300, -1e300, -1e300};
    auto grow = [&](double x, double y) {
      b[0] = std::min(b[0], x), b[1] = std::min(b[1], y), b[2] = std::max(b[2], x), b[3] = std::max(b[3], y);
    };
    std::vector<int64_t> ids;
    for (auto& [eid, e] : ents_) {
      if (e.picture != id || e.type == Point) continue;
      ++n;
      ids.push_back(eid);
      if (e.type == Circle) {
        double x, y;
        pointXY(e.pts[0], &x, &y);
        grow(x - e.r, y - e.r), grow(x + e.r, y + e.r);
      } else {
        for (int k = e.type == Line ? 0 : 1, q = 0; q < 2; ++k, ++q) {
          double x, y;
          pointXY(e.pts[k], &x, &y);
          grow(x, y);
        }
      }
    }
    r.push_back({{"id", id}, {"options", p.options}, {"edges", n}, {"pieces", p.pieces}, {"width", p.w}, {"height", p.h},
                 {"ids", ids}, {"bbox", {b[0], b[1], b[2], b[3]}}});
  }
  return r;
}

// ------------------------------------------------------------------ file

bool Sketch::packable(const Entity& e) const {
  if (!e.picture || e.external || (e.type != Line && e.type != Arc && e.type != Circle)) return false;
  for (int k = 0; k < pointCount(e.type); ++k) {
    if (e.pts[k] != e.id + 1 + k) return false;
    const Entity* p = entity(e.pts[k]);
    if (!p || p->parent != e.id || p->picture != e.picture || p->construction || p->external) return false;
  }
  return true;
}

json Sketch::picturesToJson(std::set<int64_t>* packed) const {
  std::map<int64_t, std::string> data;
  for (auto& [id, e] : ents_) {
    if (!e.picture || e.type == Point || !packable(e)) continue;
    std::string& b = data[e.picture];
    put<int64_t>(b, id);
    put<uint8_t>(b, (uint8_t)(e.type | (e.construction ? 16 : 0) | (e.side > 0 ? 32 : e.side < 0 ? 64 : 0)));
    packed->insert(id);
    for (int k = 0; k < pointCount(e.type); ++k) {
      const Entity& p = ents_.at(e.pts[k]);
      put(b, p.x), put(b, p.y);
      packed->insert(p.id);
    }
    if (e.type != Line) put(b, e.r);
    if (e.type == Arc) put(b, e.a0), put(b, e.a1);
  }
  json r = json::array();
  for (auto& [id, p] : pics_)
    r.push_back({{"id", id}, {"options", p.options}, {"pieces", p.pieces}, {"w", p.w}, {"h", p.h}, {"curves", pack64(data[id])}});
  return r;
}

void Sketch::picturesFromJson(const json& j) {
  for (auto& jp : j) {
    Picture p;
    p.id = jp.at("id").get<int64_t>();
    p.options = jp.value("options", json::object());
    p.pieces = jp.value("pieces", 0);
    p.w = jp.value("w", 0.0), p.h = jp.value("h", 0.0);
    const std::string b = unpack64(jp.value("curves", ""));
    In in{b};
    while (in.at + 9 <= b.size()) {
      Entity e;
      e.id = in.get<int64_t>();
      const uint8_t f = in.get<uint8_t>();
      const int t = f & 15;
      if (e.id <= 0 || (t != Line && t != Circle && t != Arc)) break;  // padding at the end
      e.type = (EType)t;
      e.construction = f & 16;
      e.side = f & 32 ? 1 : f & 64 ? -1 : 0;
      e.picture = p.id;
      std::vector<Entity> pts;
      for (int k = 0; k < pointCount(e.type); ++k) {
        Entity q;
        q.id = e.id + 1 + k;
        q.parent = e.id;
        q.picture = p.id;
        q.x = in.get<double>(), q.y = in.get<double>();
        e.pts[k] = q.id;
        pts.push_back(q);
      }
      if (e.type != Line) e.r = in.get<double>();
      if (e.type == Arc) e.a0 = in.get<double>(), e.a1 = in.get<double>();
      if (!in.ok) break;
      for (auto& q : pts) ents_[q.id] = q;
      ents_[e.id] = e;
    }
    pics_[p.id] = std::move(p);
  }
}

}  // namespace bs::sk
