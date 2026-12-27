// The way from ink to contours: which part is the material, areas switched by hand, bridges,
// frame, then lines and arcs that do not touch each other.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <functional>
#include <map>
#include <numeric>

#include "image/image.h"

namespace bs::img {

using ClipperLib::Clipper;
using ClipperLib::ClipperOffset;
using ClipperLib::IntPoint;
using ClipperLib::Path;
using ClipperLib::Paths;

namespace {
constexpr double kGrid = 1 << 26;  // grid units across the longer side
constexpr double kPi = 3.14159265358979323846;

Paths boolean(const Paths& a, const Paths& b, ClipperLib::ClipType op,
              ClipperLib::PolyFillType rule = ClipperLib::pftNonZero, ClipperLib::PolyFillType ruleB = ClipperLib::pftNonZero) {
  Clipper c;
  c.AddPaths(a, ClipperLib::ptSubject, true);
  c.AddPaths(b, ClipperLib::ptClip, true);
  Paths out;
  c.Execute(op, out, rule, ruleB);
  return out;
}
Paths clean(const Paths& a, ClipperLib::PolyFillType rule = ClipperLib::pftNonZero) {
  Clipper c;
  c.AddPaths(a, ClipperLib::ptSubject, true);
  Paths out;
  c.Execute(ClipperLib::ctUnion, out, rule, rule);
  return out;
}
Paths grow(const Paths& a, double d, double arc) {
  ClipperOffset o(2, arc);
  o.AddPaths(a, ClipperLib::jtRound, ClipperLib::etClosedPolygon);
  Paths out;
  o.Execute(out, d);
  return out;
}
// One separate piece of the area: outer contour and its holes.
struct Piece {
  Path outer;
  Paths holes;
};
std::vector<Piece> piecesOf(const Paths& a) {
  Clipper c;
  c.AddPaths(a, ClipperLib::ptSubject, true);
  ClipperLib::PolyTree t;
  c.Execute(ClipperLib::ctUnion, t, ClipperLib::pftNonZero, ClipperLib::pftNonZero);
  std::vector<Piece> out;
  std::vector<ClipperLib::PolyNode*> todo(t.Childs.begin(), t.Childs.end());
  while (!todo.empty()) {
    auto* n = todo.back();
    todo.pop_back();
    Piece p;
    p.outer = n->Contour;
    for (auto* h : n->Childs) {
      p.holes.push_back(h->Contour);
      todo.insert(todo.end(), h->Childs.begin(), h->Childs.end());
    }
    out.push_back(std::move(p));
  }
  std::sort(out.begin(), out.end(), [](auto& a, auto& b) {
    return std::abs(ClipperLib::Area(a.outer)) > std::abs(ClipperLib::Area(b.outer));
  });
  return out;
}
bool inside(const Piece& p, const IntPoint& q) {
  if (ClipperLib::PointInPolygon(q, p.outer) == 0) return false;
  for (auto& h : p.holes)
    if (ClipperLib::PointInPolygon(q, h) == 1) return false;
  return true;
}
Path rectPath(double x0, double y0, double x1, double y1) {
  auto P = [](double x, double y) { return IntPoint((ClipperLib::cInt)std::llround(x), (ClipperLib::cInt)std::llround(y)); };
  return {P(x0, y0), P(x1, y0), P(x1, y1), P(x0, y1)};
}

double num(const json& j, const char* k, double d) {
  auto it = j.find(k);
  return it != j.end() && it->is_number() && std::isfinite(it->get<double>()) ? it->get<double>() : d;
}
}  // namespace

Status Options::fromJson(const json& j, Options* o) {
  if (!j.is_object()) return Status::Err(BS_ERR_INVALID_ARG, "Настройки картинки: ожидается объект JSON");
  try {
    o->method = j.value("method", o->method);
    o->threshold = num(j, "threshold", -1);
    o->invert = j.value("invert", false);
    o->smooth = std::clamp(num(j, "smooth", o->smooth), 0.0, 20.0);
    o->strokes = j.value("strokes", o->strokes);
    o->width = num(j, "width", o->width);
    o->detail = std::max(0.0, num(j, "detail", o->detail));
    o->tolerance = num(j, "tolerance", o->tolerance);
    o->speck = std::max(0.0, num(j, "speck", o->speck));
    o->maxEdges = std::clamp((int)num(j, "max_edges", o->maxEdges), 10, 20000);
    o->part = j.value("part", o->part);
    if (j.contains("frame") && j["frame"].is_object()) {
      const json& f = j["frame"];
      o->frame = true;
      o->margin = std::max(0.1, num(f, "margin", o->margin));
      o->corner = std::max(0.0, num(f, "corner", 0));
      o->frameRound = f.value("shape", "rect") == "round";
    }
    if (j.contains("toggles"))
      for (auto& p : j["toggles"]) o->toggles.push_back({p.at(0).get<double>(), p.at(1).get<double>()});
    if (j.contains("bridges") && j["bridges"].is_object()) {
      const json& b = j["bridges"];
      o->autoBridges = b.value("auto", false);
      o->bridgesPerPiece = std::clamp((int)num(b, "per_piece", 1), 1, 2);
      o->bridgeWidth = num(b, "width", o->bridgeWidth);
      if (b.contains("list"))
        for (auto& p : b["list"])
          o->bridges.push_back({p.at(0).get<double>(), p.at(1).get<double>(), p.at(2).get<double>(), p.at(3).get<double>(),
                                p.size() > 4 ? p[4].get<double>() : 0});
    }
    o->x = num(j, "x", 0), o->y = num(j, "y", 0), o->angle = num(j, "angle", 0);
  } catch (const std::exception& e) {
    return Status::Err(BS_ERR_INVALID_ARG, std::string("Настройки картинки: ") + e.what());
  }
  auto one = [](const std::string& s, std::initializer_list<const char*> v) {
    return std::any_of(v.begin(), v.end(), [&](const char* x) { return s == x; });
  };
  if (!one(o->method, {"tone", "local", "lines", "subject", "shadow"}) || !one(o->part, {"all", "outer", "inner"}) ||
      !one(o->strokes, {"auto", "width", "center"}))
    return Status::Err(BS_ERR_INVALID_ARG, "Настройки картинки: неизвестное значение");
  if (!(o->width >= 0.1 && o->width <= 1e5)) return Status::Err(BS_ERR_INVALID_ARG, "Ширина картинки: от 0,1 мм до 100 м");
  if (!(o->bridgeWidth > 0)) return Status::Err(BS_ERR_INVALID_ARG, "Ширина перемычки должна быть больше нуля");
  o->tolerance = std::clamp(o->tolerance, o->width * 1e-5, o->width * 0.05);
  return Status::Ok();
}

Status Image::fromRgba(int w, int h, const uint8_t* rgba, std::shared_ptr<Image>* out) {
  if (!rgba || w < 2 || h < 2 || w > 30000 || h > 30000) return Status::Err(BS_ERR_INVALID_ARG, "Картинка пустая или слишком большая");
  auto i = std::make_shared<Image>();
  i->raster_ = rasterFrom(w, h, rgba);
  i->w_ = i->raster_.w, i->h_ = i->raster_.h;
  *out = i;
  return Status::Ok();
}

Status Image::fromSvg(const char* text, size_t len, std::shared_ptr<Image>* out) {
  auto i = std::make_shared<Image>();
  i->vector_ = true;
  if (Status st = parseSvg(text, len, &i->svg_); !st.ok()) return st;
  i->w_ = i->svg_.w, i->h_ = i->svg_.h;
  if (!(i->w_ > 0 && i->h_ > 0) || i->w_ / i->h_ > 1e4 || i->h_ / i->w_ > 1e4)
    return Status::Err(BS_ERR_FORMAT, "В SVG не указан размер рисунка");
  *out = i;
  return Status::Ok();
}

json Image::info() const {
  json j = {{"kind", vector_ ? "svg" : "photo"}, {"width", w_}, {"height", h_}};
  if (vector_) {
    if (svg_.widthMm > 0) j["width_mm"] = svg_.widthMm;
    j["shapes"] = svg_.shapes.size();
    j["skipped_text"] = svg_.texts;
    j["skipped_images"] = svg_.images;
    j["hints"] = {{"method", "tone"}, {"invert", false}};
  } else {
    j["hints"] = rasterHints(raster_);
  }
  return j;
}

// ------------------------------------------------------------------ ink of an SVG

Image::Ink Image::svgInk(const Options& o) const {
  const double k = kGrid / std::max(w_, h_);
  auto P = [&](const Pt& p) {
    return IntPoint((ClipperLib::cInt)std::llround(std::clamp((p[0] - svg_.x) * k, -4 * kGrid, 4 * kGrid)),
                    (ClipperLib::cInt)std::llround(std::clamp((p[1] - svg_.y) * k, -4 * kGrid, 4 * kGrid)));
  };
  auto pathOf = [&](const Polyline& l) {
    Path r;
    r.reserve(l.size());
    for (auto& q : l) r.push_back(P(q));
    return r;
  };
  Ink ink;
  bool anyFill = false;
  double thick = 0, lo = 1, hi = 1;  // the paper is white
  for (auto& s : svg_.shapes) {
    anyFill |= s.fill;
    if (s.stroke) thick = std::max(thick, s.strokeWidth);
    if (s.fill) lo = std::min(lo, s.fillLum), hi = std::max(hi, s.fillLum);
    if (s.stroke) lo = std::min(lo, s.strokeLum), hi = std::max(hi, s.strokeLum);
  }
  const double thr = o.threshold >= 0 ? o.threshold : hi - lo > 1e-3 ? (lo + hi) / 2 : 2;
  ink.threshold = std::min(thr, 1.0);
  const bool center = o.strokes == "center" || (o.strokes == "auto" && !anyFill && thick < 0.006 * std::max(w_, h_));

  if (center && !anyFill) {
    // A technical drawing: thin lines are the contours themselves. Loose pieces are joined.
    std::vector<Polyline> open;
    Paths area;
    for (auto& s : svg_.shapes)
      for (size_t i = 0; i < s.paths.size(); ++i) {
        if (s.closed[i]) area.push_back(pathOf(s.paths[i]));
        else open.push_back(s.paths[i]);
      }
    const double join = std::max(w_, h_) * 5e-4;
    auto d2 = [](const Pt& a, const Pt& b) { return std::hypot(a[0] - b[0], a[1] - b[1]); };
    // Ends in cells of the joining distance.
    std::map<std::pair<int64_t, int64_t>, std::vector<std::pair<int, int>>> ends;
    auto cell = [&](const Pt& p) { return std::pair{(int64_t)std::floor(p[0] / join), (int64_t)std::floor(p[1] / join)}; };
    for (int i = 0; i < (int)open.size(); ++i)
      ends[cell(open[i].front())].push_back({i, 0}), ends[cell(open[i].back())].push_back({i, 1});
    std::vector<char> used(open.size(), 0);
    auto take = [&](const Pt& p) {
      const auto c = cell(p);
      std::pair<int, int> best{-1, 0};
      double bd = join;
      for (int64_t dx = -1; dx <= 1; ++dx)
        for (int64_t dy = -1; dy <= 1; ++dy)
          if (auto it = ends.find({c.first + dx, c.second + dy}); it != ends.end())
            for (auto& e : it->second)
              if (!used[e.first])
                if (const double d = d2(p, e.second ? open[e.first].back() : open[e.first].front()); d <= bd) bd = d, best = e;
      return best;
    };
    for (int i = 0; i < (int)open.size(); ++i) {
      if (used[i]) continue;
      used[i] = 1;
      Polyline l = open[i];
      bool closed = false;
      for (int side = 0; side < 2 && !closed; ++side) {
        while (true) {
          if (l.size() > 2 && d2(l.front(), l.back()) < join) { closed = true; break; }
          auto [n, e] = take(l.back());
          if (n < 0) break;
          used[n] = 1;
          Polyline m = open[n];
          if (e) std::reverse(m.begin(), m.end());
          l.insert(l.end(), m.begin() + (d2(l.back(), m.front()) < join * 1e-3 ? 1 : 0), m.end());
        }
        if (!closed) std::reverse(l.begin(), l.end());
      }
      if (closed) area.push_back(pathOf(l));
      else ink.lines.push_back(l);
    }
    ink.area = clean(area, ClipperLib::pftEvenOdd);
  } else {
    // Painter's order: dark paint adds ink, light paint covers it. Runs of one kind go at once.
    Paths batch;
    bool batchDark = true;
    auto flush = [&] {
      if (!batch.empty())
        ink.area = boolean(ink.area, batch, batchDark ? ClipperLib::ctUnion : ClipperLib::ctDifference);
      batch.clear();
    };
    auto put = [&](Paths a, double lum, int clip) {
      if (clip >= 0) {
        Paths c;
        for (auto& l : svg_.clips[clip]) c.push_back(pathOf(l));
        a = boolean(a, clean(c), ClipperLib::ctIntersection);
      }
      const bool dark = lum < thr;
      if (dark != batchDark) flush(), batchDark = dark;
      if (batchDark || !ink.area.empty()) batch.insert(batch.end(), a.begin(), a.end());
    };
    for (auto& s : svg_.shapes) {
      Paths p;
      for (auto& l : s.paths) p.push_back(pathOf(l));
      if (s.fill) {
        Paths a = clean(p, s.evenOdd ? ClipperLib::pftEvenOdd : ClipperLib::pftNonZero);
        put(std::move(a), s.fillLum, s.clip);
      }
      if (s.stroke) {
        ClipperOffset off(4, std::max(kGrid * 1e-5, s.strokeWidth * k * 0.002));
        const auto jt = s.join == 1 ? ClipperLib::jtRound : s.join == 2 ? ClipperLib::jtSquare : ClipperLib::jtMiter;
        const auto et = s.cap == 1 ? ClipperLib::etOpenRound : s.cap == 2 ? ClipperLib::etOpenSquare : ClipperLib::etOpenButt;
        for (size_t i = 0; i < p.size(); ++i) off.AddPath(p[i], jt, s.closed[i] ? ClipperLib::etClosedLine : et);
        Paths a;
        off.Execute(a, s.strokeWidth * k / 2);
        put(std::move(a), s.strokeLum, s.clip);
      }
    }
    flush();
  }
  // Nothing outside the picture.
  const Paths page{rectPath(0, 0, w_ * k, h_ * k)};
  ink.area = o.invert ? boolean(page, ink.area, ClipperLib::ctDifference) : boolean(ink.area, page, ClipperLib::ctIntersection);
  return ink;
}

Image::Ink Image::inkOf(const Options& o) const {
  char key[256];
  std::snprintf(key, sizeof key, "%s %.6g %d %.6g %s %.6g %d", o.method.c_str(), o.threshold, (int)o.invert, o.smooth, o.strokes.c_str(),
                o.method == "shadow" ? o.detail / o.width : 0.0, o.method == "shadow" && o.autoBridges);
  std::lock_guard<std::mutex> l(mu_);
  for (auto& c : cache_)
    if (c.key == key) return c;
  Ink made;
  if (vector_) {
    made = svgInk(o);
  } else {
    const double k = kGrid / std::max(w_, h_);
    Ink ink;
    for (auto& p : rasterInk(raster_, o, 2.0, &ink.threshold)) {
      Path q;
      q.reserve(p.size());
      for (auto& v : p) q.push_back(IntPoint((ClipperLib::cInt)std::llround(v[0] * k), (ClipperLib::cInt)std::llround(v[1] * k)));
      ink.area.push_back(std::move(q));
    }
    ink.area = clean(ink.area, ClipperLib::pftEvenOdd);
    made = std::move(ink);
  }
  made.key = key;
  if (cache_.size() >= 12) cache_.erase(cache_.begin());
  cache_.push_back(made);
  return made;
}

// ------------------------------------------------------------------ bridges

namespace {
struct Net {
  std::vector<Piece> pieces;
  std::vector<std::vector<Pt>> pts;  // outline of each piece, sampled
};

Pt nearestOn(const Piece& p, const Pt& q) {
  Pt best{0, 0};
  double bd = 1e300;
  auto walk = [&](const Path& a) {
    for (size_t i = 0, j = a.size() - 1; i < a.size(); j = i++) {
      const double x = (double)a[j].X, y = (double)a[j].Y, dx = (double)a[i].X - x, dy = (double)a[i].Y - y, l = dx * dx + dy * dy;
      const double t = l > 0 ? std::clamp(((q[0] - x) * dx + (q[1] - y) * dy) / l, 0.0, 1.0) : 0;
      const Pt c{x + t * dx, y + t * dy};
      const double d = std::hypot(c[0] - q[0], c[1] - q[1]);
      if (d < bd) bd = d, best = c;
    }
  };
  walk(p.outer);
  for (auto& h : p.holes) walk(h);
  return best;
}

// How far the material goes on from a along (ux, uy).
double depthFrom(const Paths& area, const Pt& a, double ux, double uy, double most) {
  double d = most;
  for (auto& p : area)
    for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++) {
      const double x = (double)p[j].X - a[0], y = (double)p[j].Y - a[1], ex = (double)(p[i].X - p[j].X), ey = (double)(p[i].Y - p[j].Y);
      const double den = ux * ey - uy * ex;
      if (std::abs(den) < 1e-9) continue;
      const double t = (x * ey - y * ex) / den, s = (x * uy - y * ux) / den;
      if (s >= 0 && s <= 1 && t > kGrid * 1e-5 && t < d) d = t;
    }
  return d;
}

struct Strip {
  Pt a, b;
};
std::vector<Strip> autoStrips(const std::vector<Piece>& pieces, int perPiece, double width) {
  const int n = (int)pieces.size();
  std::vector<Strip> out;
  if (n < 2) return out;
  // Sampled outlines, about 6000 points in all.
  double total = 0;
  auto len = [](const Path& p) {
    double l = 0;
    for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++) l += std::hypot((double)(p[i].X - p[j].X), (double)(p[i].Y - p[j].Y));
    return l;
  };
  for (auto& p : pieces) {
    total += len(p.outer);
    for (auto& h : p.holes) total += len(h);
  }
  const double step = std::max(total / 6000, 1.0);
  std::vector<std::vector<Pt>> pts(n);
  for (int i = 0; i < n; ++i) {
    auto add = [&](const Path& p) {
      double left = 0;
      for (size_t a = p.size() - 1, b = 0; b < p.size(); a = b++) {
        const double x = (double)p[a].X, y = (double)p[a].Y, dx = (double)p[b].X - x, dy = (double)p[b].Y - y, l = std::hypot(dx, dy);
        double t = left;
        for (; t < l; t += step) pts[i].push_back({x + dx * t / l, y + dy * t / l});
        left = t - l;
      }
      if (pts[i].empty()) pts[i].push_back({(double)p[0].X, (double)p[0].Y});
    };
    add(pieces[i].outer);
    for (auto& h : pieces[i].holes) add(h);
  }
  // Prim's tree from the largest piece: every piece hangs on its nearest neighbour.
  struct Link { double d = 1e300; Pt own{0, 0}, other{0, 0}; int to = 0; };
  std::vector<Link> best(n);
  std::vector<char> in(n, 0);
  int cur = 0;
  in[0] = 1;
  for (int round = 1; round < n; ++round) {
    for (int i = 0; i < n; ++i) {
      if (in[i]) continue;
      for (auto& p : pts[i])
        for (auto& q : pts[cur])
          if (const double d = std::hypot(p[0] - q[0], p[1] - q[1]); d < best[i].d) best[i] = {d, p, q, cur};
    }
    cur = -1;
    for (int i = 0; i < n; ++i)
      if (!in[i] && (cur < 0 || best[i].d < best[cur].d)) cur = i;
    in[cur] = 1;
    // Exact nearest points from the sampled ones.
    Pt a = best[cur].own, b = best[cur].other;
    for (int k = 0; k < 6; ++k) b = nearestOn(pieces[best[cur].to], a), a = nearestOn(pieces[cur], b);
    out.push_back({a, b});
    if (perPiece < 2) continue;
    // A second one on the far side keeps the piece from swinging: any neighbour already in.
    double cx = 0, cy = 0;
    for (auto& p : pts[cur]) cx += p[0], cy += p[1];
    cx /= (double)pts[cur].size(), cy /= (double)pts[cur].size();
    const double ux = a[0] - cx, uy = a[1] - cy, ul = std::hypot(ux, uy);
    Link far;
    for (auto& p : pts[cur]) {
      const double vx = p[0] - cx, vy = p[1] - cy, vl = std::hypot(vx, vy);
      if (ul < 1 || vl < 1 || (ux * vx + uy * vy) / (ul * vl) > -0.5) continue;
      for (int i = 0; i < n; ++i) {
        if (!in[i] || i == cur) continue;
        for (auto& q : pts[i])
          if (const double d = std::hypot(p[0] - q[0], p[1] - q[1]);
              d < far.d && (vx * (q[0] - p[0]) + vy * (q[1] - p[1])) > 0) far = {d, p, q, i};
      }
    }
    if (far.d < 1e300 && std::hypot(far.own[0] - a[0], far.own[1] - a[1]) > width * 1.5) {
      // Not across other material: that piece is held already.
      out.push_back({far.own, far.other});
    }
  }
  return out;
}
}  // namespace

// ------------------------------------------------------------------ everything together

Status Image::trace(const Options& o, Result* out) const {
  *out = Result();
  Options read = o;
  Ink ink = inkOf(read);
  const double k = kGrid / std::max(w_, h_);      // picture units -> grid
  const double mm = o.width / (w_ * k);           // grid -> mm
  const double W = w_ * k, H = h_ * k;
  auto toMm = [&](double x, double y) -> Pt { return {(x - W / 2) * mm, (H / 2 - y) * mm}; };
  auto toGrid = [&](const Pt& p) -> Pt { return {p[0] / mm + W / 2, H / 2 - p[1] / mm}; };
  out->threshold = ink.threshold;

  const double grain = vector_ ? 0 : o.width / w_;
  // Finer than this there is nothing but the steps between pixels.
  double tol = std::max(o.tolerance, (raster_.hard ? 0.6 : 0.35) * grain), speck = o.speck;
  bool bridging = false;  // automatic bridges come last, once the detail is settled
  for (int attempt = 0;; ++attempt) {
    // Specks: small islands and small holes.
    const double least = speck * speck / (mm * mm);
    Paths a;
    for (auto& p : ink.area)
      if (std::abs(ClipperLib::Area(p)) >= std::max(least, 16.0)) a.push_back(p);
    a = clean(a, ClipperLib::pftEvenOdd);

    if (o.part != "all") {
      Paths full;
      for (auto& p : piecesOf(a)) full.push_back(p.outer);
      for (auto& p : full)
        if (!ClipperLib::Orientation(p)) ClipperLib::ReversePath(p);
      full = clean(full);
      a = o.part == "outer" ? full : boolean(full, a, ClipperLib::ctDifference);
    }
    if (o.frame) {
      double x0 = 1e300, y0 = 1e300, x1 = -1e300, y1 = -1e300;
      for (auto& p : a)
        for (auto& q : p) x0 = std::min(x0, (double)q.X), y0 = std::min(y0, (double)q.Y), x1 = std::max(x1, (double)q.X), y1 = std::max(y1, (double)q.Y);
      if (x1 < x0) x0 = 0, y0 = 0, x1 = W, y1 = H;
      const double m = o.margin / mm;
      x0 -= m, y0 -= m, x1 += m, y1 += m;
      Paths f;
      if (o.frameRound) {
        const double cx = (x0 + x1) / 2, cy = (y0 + y1) / 2;
        double r = 0;
        for (auto& p : a)
          for (auto& q : p) r = std::max(r, std::hypot((double)q.X - cx, (double)q.Y - cy));
        r = r > 0 ? r + m : (x1 - x0) / 2;
        Path c;
        for (int i = 0; i < 720; ++i) c.push_back(IntPoint((ClipperLib::cInt)std::llround(cx + r * std::cos(i * kPi / 360)), (ClipperLib::cInt)std::llround(cy + r * std::sin(i * kPi / 360))));
        f.push_back(c);
      } else {
        f.push_back(rectPath(x0, y0, x1, y1));
        const double r = std::min(o.corner / mm, std::min(x1 - x0, y1 - y0) * 0.49);
        if (r > 1) f = grow({rectPath(x0 + r, y0 + r, x1 - r, y1 - r)}, r, std::max(1.0, 0.05 * tol / mm));
      }
      a = boolean(f, a, ClipperLib::ctDifference);
    }

    // Areas switched by hand: the area under the point changes sides.
    if (!o.toggles.empty()) {
      double x0 = -W, y0 = -H, x1 = 2 * W, y1 = 2 * H;
      for (auto& p : a)
        for (auto& q : p) x0 = std::min(x0, (double)q.X - W), y0 = std::min(y0, (double)q.Y - H), x1 = std::max(x1, (double)q.X + W), y1 = std::max(y1, (double)q.Y + H);
      const Paths before = a, page{rectPath(x0, y0, x1, y1)};
      auto on = piecesOf(before), off = piecesOf(boolean(page, before, ClipperLib::ctDifference));
      for (auto& t : o.toggles) {
        const Pt g = toGrid(t);
        const IntPoint q((ClipperLib::cInt)std::llround(g[0]), (ClipperLib::cInt)std::llround(g[1]));
        for (auto* set : {&on, &off})
          for (auto& p : *set) {
            if (!inside(p, q)) continue;
            const bool outside = set == &off && ClipperLib::PointInPolygon(IntPoint((ClipperLib::cInt)x0 + 2, (ClipperLib::cInt)y0 + 2), p.outer) != 0;
            if (outside) continue;
            Paths v = p.holes;
            v.push_back(p.outer);
            // Grown by a hair so that no seam stays between neighbours.
            a = set == &on ? boolean(a, grow(clean(v, ClipperLib::pftEvenOdd), 4, 1), ClipperLib::ctDifference)
                           : boolean(a, grow(clean(v, ClipperLib::pftEvenOdd), 4, 1), ClipperLib::ctUnion);
          }
      }
    }

    // Bridges.
    out->bridges.clear();
    auto lay = [&](Pt p, Pt q, double w, bool sink, double least = 0) {
      const double l = std::hypot(q[0] - p[0], q[1] - p[1]);
      if (l < 1) return;
      const double ux = (q[0] - p[0]) / l, uy = (q[1] - p[1]) / l;
      if (sink) {  // into the material on both sides, but not through a thin wall
        const double e1 = std::max(least, 0.9 * depthFrom(a, p, -ux, -uy, w * 0.6));
        const double e2 = std::max(least, 0.9 * depthFrom(a, q, ux, uy, w * 0.6));
        p = {p[0] - ux * e1, p[1] - uy * e1}, q = {q[0] + ux * e2, q[1] + uy * e2};
      }
      const double nx = -uy * w / 2, ny = ux * w / 2;
      Path r;
      for (auto& c : {Pt{p[0] + nx, p[1] + ny}, Pt{q[0] + nx, q[1] + ny}, Pt{q[0] - nx, q[1] - ny}, Pt{p[0] - nx, p[1] - ny}})
        r.push_back(IntPoint((ClipperLib::cInt)std::llround(c[0]), (ClipperLib::cInt)std::llround(c[1])));
      if (!ClipperLib::Orientation(r)) ClipperLib::ReversePath(r);
      a = boolean(a, {r}, ClipperLib::ctUnion);
    };
    for (auto b : o.bridges) {
      if (b.w <= 0) b.w = o.bridgeWidth;
      lay(toGrid({b.x1, b.y1}), toGrid({b.x2, b.y2}), b.w / mm, false);
      out->bridges.push_back(b);
    }
    // Necks, slits and touching corners thinner than a hair would make solids that share an edge.
    const double hair = std::max(tol * 0.12, o.width * 2e-5) / mm;
    auto tidy = [&] {
      a = grow(grow(a, hair, hair * 0.1), -2 * hair, hair * 0.1);
      a = grow(a, hair, hair * 0.1);
    };
    // Again if a bridge only grazed its piece: then it goes deeper.
    for (int pass = 0; bridging && pass < 4; ++pass) {
      const auto strips = autoStrips(piecesOf(a), pass ? 1 : o.bridgesPerPiece, o.bridgeWidth / mm);
      for (auto& s : strips) {
        const Pt p = toMm(s.a[0], s.a[1]), q = toMm(s.b[0], s.b[1]);
        out->bridges.push_back({p[0], p[1], q[0], q[1], o.bridgeWidth});
        lay(s.a, s.b, o.bridgeWidth / mm, true, pass * 0.4 * o.bridgeWidth / mm);
      }
      tidy();
      if (strips.empty()) break;
    }
    if (!bridging) tidy();
    {
      Paths b;
      for (auto& p : a)
        if (std::abs(ClipperLib::Area(p)) >= std::max(std::min(least, 1e300), hair * hair * 20)) b.push_back(p);
      a = std::move(b);
    }

    // Lines and arcs.
    std::vector<Polyline> raw;
    out->contours.clear();
    auto fit = [&](const Path& p, bool hole) {
      Polyline l;
      l.reserve(p.size());
      for (auto& q : p) l.push_back(toMm((double)q.X, (double)q.Y));
      auto s = fitCurve(l, true, tol, grain);
      if (s.empty() || (s.size() < 2 && s[0].kind != Seg::Circle)) return;
      raw.push_back(std::move(l));
      out->contours.push_back({std::move(s), hole, false});
    };
    const auto pieces = piecesOf(a);
    for (auto& p : pieces) {
      fit(p.outer, false);
      for (auto& h : p.holes) fit(h, true);
    }
    out->pieces = (int)pieces.size();
    // Rounding to lines and arcs may make close contours meet: those are drawn more exactly.
    double t2 = tol;
    for (int again = 0; again < 6; ++again) {
      const auto bad = crossingContours(out->contours, std::min(hair * mm * 0.4, tol * 0.05));
      if (bad.empty()) break;
      if (again) t2 *= 0.35;  // first only without sharpened corners
      for (int i : bad) {
        std::vector<Seg> s;
        if (again < 5) {
          s = fitCurve(raw[i], true, t2, again < 3 ? grain : 0, false);
        } else {
          for (size_t q = 0; q < raw[i].size(); ++q) {
            Seg e;
            const Pt &u = raw[i][q], &v = raw[i][(q + 1) % raw[i].size()];
            e.x0 = u[0], e.y0 = u[1], e.x1 = v[0], e.y1 = v[1];
            s.push_back(e);
          }
        }
        if (s.size() >= 2 || (s.size() == 1 && s[0].kind == Seg::Circle)) out->contours[i].segs = std::move(s);
      }
    }
    for (auto& l : ink.lines) {
      Polyline m;
      for (auto& q : l) m.push_back(toMm((q[0] - svg_.x) * k, (q[1] - svg_.y) * k));
      auto s = fitCurve(m, false, tol, 0);
      if (!s.empty()) out->contours.push_back({std::move(s), false, true});
    }
    // Slivers that rounding folded into one line there and back enclose nothing.
    std::erase_if(out->contours, [](const Contour& c) {
      return !c.open && c.segs.size() == 2 && c.segs[0].kind == Seg::Line && c.segs[1].kind == Seg::Line;
    });
    out->edges = 0;
    for (auto& c : out->contours) out->edges += (int)c.segs.size();
    out->tolerance = tol;
    if (bridging) break;
    if (out->edges <= o.maxEdges || attempt >= 12) {
      if (!o.autoBridges || out->pieces < 2) break;
      if (!vector_ && o.method == "shadow" && o.invert && !o.frame) break;  // openings: the dark is joined already
      bridging = true;
      continue;
    }
    const double over = (double)out->edges / o.maxEdges;
    // Photos: smoother first (that is what noise asks for), the tolerance follows slowly.
    // Line art would melt together instead.
    const bool photo = !vector_ && (o.method == "tone" || o.method == "subject");
    tol = std::min(tol * std::clamp(over, 1.15, vector_ ? 1.5 : 1.25), o.width * 0.05);
    speck = std::max(speck * std::clamp(std::sqrt(over), 1.15, 1.6), o.width * 1e-3);
    if (photo && read.smooth < std::max(o.smooth, 0.7) * 4) {
      read.smooth = std::max(read.smooth, 0.7) * std::clamp(std::sqrt(over), 1.15, 1.5);
      ink = inkOf(read);
    }
    if (o.method == "lines" && !vector_) {  // the faintest lines go
      read.threshold = (read.threshold < 0 ? 0.5 : read.threshold) * 0.88;
      read.smooth = std::min(std::max(read.smooth, 0.7) * 1.08, std::max(o.smooth, 0.7) * 1.6);
      ink = inkOf(read);
    }
    out->simplified = true;
  }
  out->bbox = {1e300, 1e300, -1e300, -1e300};
  for (auto& c : out->contours)
    for (auto& p : tessellate(c.segs, tol)) {
      out->bbox[0] = std::min(out->bbox[0], p[0]), out->bbox[1] = std::min(out->bbox[1], p[1]);
      out->bbox[2] = std::max(out->bbox[2], p[0]), out->bbox[3] = std::max(out->bbox[3], p[1]);
    }
  if (out->contours.empty()) out->bbox = {0, 0, 0, 0};
  return Status::Ok();
}

json Result::toJson() const {
  json cs = json::array();
  for (auto& c : contours) {
    json pts = json::array();
    for (auto& p : tessellate(c.segs, std::max(tolerance * 0.3, 1e-4))) pts.push_back(p[0]), pts.push_back(p[1]);
    cs.push_back({{"pts", std::move(pts)}, {"hole", c.hole}, {"open", c.open}, {"edges", c.segs.size()}});
  }
  json bs = json::array();
  for (auto& b : bridges) bs.push_back({b.x1, b.y1, b.x2, b.y2, b.w});
  return {{"contours", std::move(cs)}, {"bridges", std::move(bs)}, {"pieces", pieces},     {"edges", edges},
          {"tolerance", tolerance},    {"threshold", threshold},   {"simplified", simplified}, {"bbox", bbox}};
}

}  // namespace bs::img
