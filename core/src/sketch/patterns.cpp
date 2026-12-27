// Linked patterns (grid, circular, along a path) with an editable definition
// and per-copy functions (0.28).
#include <algorithm>
#include <cmath>

#include "sketch/sketch.h"

namespace bs::sk {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = 2 * kPi;
constexpr int kMaxInstances = 2000;

bool finiteAll(std::initializer_list<double> v) {
  for (double d : v)
    if (!std::isfinite(d)) return false;
  return true;
}
double num(const json& j, const char* k, double def) {
  return j.contains(k) && j[k].is_number() ? j[k].get<double>() : def;
}
bool vec2(const json& j, const char* k, double* x, double* y) {
  if (!j.contains(k) || !j[k].is_array() || j[k].size() != 2 || !j[k][0].is_number() || !j[k][1].is_number())
    return false;
  *x = j[k][0].get<double>();
  *y = j[k][1].get<double>();
  return true;
}
double posMod(double a, double m) {
  a = std::fmod(a, m);
  if (a < 0) a += m;
  return a;
}
}  // namespace

// ------------------------------------------------------------------ legacy entry points

Status Sketch::patternCircular(const std::vector<int64_t>& ids, double cx, double cy, int count, double angle,
                               json* out) {
  if (!std::isfinite(angle) || std::abs(angle) < 1e-9 || std::abs(angle) > kTwoPi + 1e-9)
    return Status::Err(BS_ERR_INVALID_ARG, "Угол массива должен быть от 0 до 360°");
  json def = {{"center", {cx, cy}}, {"count", count}, {"angle", angle}};
  return pattern(ids, 1, def, out);
}

Status Sketch::patternGrid(const std::vector<int64_t>& ids, double dx1, double dy1, int n1, double step1, double dx2,
                           double dy2, int n2, double step2, json* out) {
  json def = {{"dir1", {dx1, dy1}}, {"count1", n1}, {"step1", step1},
              {"dir2", {dx2, dy2}}, {"count2", n2}, {"step2", step2}};
  return pattern(ids, 0, def, out);
}

Status Sketch::patternPath(const std::vector<int64_t>& ids, const std::vector<int64_t>& path, int count,
                           double spacing, bool align, json* out) {
  json def = {{"path", path}, {"count", count}, {"spacing", spacing}, {"align", align}};
  return pattern(ids, 2, def, out);
}

// ------------------------------------------------------------------ create / update

Status Sketch::pattern(const std::vector<int64_t>& idsIn, int kind, const json& def, json* out) {
  if (kind < 0 || kind > 2) return Status::Err(BS_ERR_INVALID_ARG, "Вид массива: 0 сетка, 1 круговой, 2 по пути");
  if (!def.is_object()) return Status::Err(BS_ERR_INVALID_ARG, "Параметры массива — объект JSON");
  Status st;
  auto ids = normalizeSelection(idsIn, &st);
  if (!st.ok()) return st;
  if (Status b = basicOnly(ids); !b.ok()) return b;
  if (Status b = fewPictureCurves(ids); !b.ok()) return b;
  pushUndo();
  Pattern pat;
  pat.kind = kind;
  pat.src = ids;
  pat.id = newId();
  Status bs = buildPattern(pat, def, out);
  if (!bs.ok()) {  // a bad definition leaves no trace
    restoreState(undo_.back());
    undo_.pop_back();
    return bs;
  }
  pats_[pat.id] = pat;
  solve();
  (*out)["pattern"] = pat.id;
  return Status::Ok();
}

Status Sketch::patternUpdate(int64_t id, const json& defPatch, json* out) {
  auto it = pats_.find(id);
  if (it == pats_.end()) return Status::Err(BS_ERR_NOT_FOUND, "Массив не найден");
  if (!defPatch.is_object()) return Status::Err(BS_ERR_INVALID_ARG, "Параметры массива — объект JSON");
  Pattern old = it->second;
  json def = old.def.is_object() ? old.def : json::object();
  if (!old.def.is_object()) {
    // Older pattern: rebuild its definition from what is stored.
    if (old.kind == 1) {
      double cx = 0, cy = 0;
      pointXY(old.center, &cx, &cy);
      int n = (int)old.copies.size() + 1;
      def = {{"center", {cx, cy}}, {"count", n}, {"angle", old.count > 0 ? kTwoPi : old.step * (n - 1)}};
    } else {
      return Status::Err(BS_ERR_INVALID_ARG, "Этот массив создан старой версией: разорвите связь и создайте заново");
    }
  }
  // null in the patch removes the key
  for (auto& [k, v] : defPatch.items()) {
    if (v.is_null()) def.erase(k);
    else def[k] = v;
  }
  if (defPatch.contains("angle") && !defPatch["angle"].is_null()) def.erase("end_angle");
  if (defPatch.contains("end_angle") && !defPatch["end_angle"].is_null()) def.erase("angle");
  if (defPatch.contains("center_point") && !defPatch["center_point"].is_null()) def.erase("center");
  if (defPatch.contains("center") && !defPatch["center"].is_null()) def.erase("center_point");
  pushUndo();
  auto rollback = [&] {
    restoreState(undo_.back());
    undo_.pop_back();
  };
  // Drop the old copies (and path anchors made for them) without touching the source.
  pats_.erase(it);
  std::set<int64_t> del;
  for (auto& c : old.copies)
    for (int64_t e : c) {
      del.insert(e);
      if (const Entity* en = entity(e))
        for (int64_t q : pointsOf(*en)) del.insert(q);
    }
  for (size_t k = 1; k < old.anchors.size(); ++k) del.insert(old.anchors[k]);
  if (old.kind == 1 && old.center && old.center != BS_SK_ORIGIN) {
    // a centre point made for the pattern goes too when nothing else uses it
    bool used = false;
    for (auto& [cid, c] : cons_)
      for (int r = 0; r < c.nrefs; ++r) used |= c.refs[r] == old.center;
    for (auto& [pid, p] : pats_) used |= p.center == old.center;
    if (!used && def.contains("center")) del.insert(old.center);
  }
  for (auto e = del.begin(); e != del.end();) e = entity(*e) ? std::next(e) : del.erase(e);
  eraseRaw(del);
  Pattern pat;
  pat.id = old.id;
  pat.kind = old.kind;
  pat.src = old.src;
  for (int64_t s : pat.src)
    if (!entity(s)) {
      rollback();
      return Status::Err(BS_ERR_NOT_FOUND, "Исходные элементы массива удалены");
    }
  Status bs = buildPattern(pat, def, out);
  if (!bs.ok()) {
    rollback();
    return bs;
  }
  pats_[pat.id] = pat;
  solve();
  (*out)["pattern"] = pat.id;
  return Status::Ok();
}

// ------------------------------------------------------------------ build

Status Sketch::buildPattern(Pattern& pat, const json& defIn, json* out) {
  const std::vector<int64_t>& ids = pat.src;
  json def = defIn;
  pat.mods = ArrayMods::fromJson(def.contains("functions") ? def["functions"] : json::object());
  // Source anchor s0 and pivot (centre of the source's bounding box).
  double s0x, s0y;
  {
    const Entity* e = entity(ids[0]);
    if (!e) return Status::Err(BS_ERR_NOT_FOUND, "Элемент не найден");
    pointXY(e->type == Point ? ids[0] : pointsOf(*e)[0], &s0x, &s0y);
  }
  {
    double x0 = 1e300, y0 = 1e300, x1 = -1e300, y1 = -1e300;
    auto add = [&](double x, double y) {
      x0 = std::min(x0, x), y0 = std::min(y0, y), x1 = std::max(x1, x), y1 = std::max(y1, y);
    };
    for (int64_t id : ids) {
      const Entity* e = entity(id);
      if (!e) continue;
      if (e->type == Point) {
        add(e->x, e->y);
        continue;
      }
      for (auto& p : sampleCurve(*this, *e, 4)) add(p[0], p[1]);
    }
    if (x0 <= x1) pat.pvx = (x0 + x1) / 2 - s0x, pat.pvy = (y0 + y1) / 2 - s0y;
  }

  // Per-instance base placement: T (source point -> copy point), its turn and the variables.
  struct Inst {
    std::function<void(double, double, double*, double*)> T;
    double rot = 0;
    std::array<double, 2> coef{0, 0};
    ArrayVars vars;
    int64_t anchorCurve = 0;  // path: curve the anchor point lies on
    double ax = 0, ay = 0;    // path: anchor position
  };
  std::vector<Inst> inst;
  int nTotal = 0;  // instances including the original (if it is one)

  if (pat.kind == 0) {
    double dx1 = 1, dy1 = 0, dx2 = 0, dy2 = 1;
    vec2(def, "dir1", &dx1, &dy1);
    vec2(def, "dir2", &dx2, &dy2);
    int n1 = (int)std::llround(num(def, "count1", 1)), n2 = (int)std::llround(num(def, "count2", 1));
    double step1 = num(def, "step1", 0), step2 = num(def, "step2", 0);
    if (!finiteAll({dx1, dy1, step1, dx2, dy2, step2}))
      return Status::Err(BS_ERR_INVALID_ARG, "Некорректные параметры массива");
    if (n1 < 1 || n2 < 1 || (int64_t)n1 * n2 < 2 || (int64_t)n1 * n2 > kMaxInstances)
      return Status::Err(BS_ERR_INVALID_ARG, "Размер массива: от 2 до 2000 экземпляров");
    double l1 = std::hypot(dx1, dy1), l2 = std::hypot(dx2, dy2);
    if ((n1 > 1 && l1 < 1e-12) || (n2 > 1 && l2 < 1e-12))
      return Status::Err(BS_ERR_INVALID_ARG, "Не задано направление");
    if (n1 > 1) dx1 /= l1, dy1 /= l1;
    if (n2 > 1) dx2 /= l2, dy2 /= l2;
    nTotal = n1 * n2;
    for (int j = 0; j < n2; ++j)
      for (int i = 0; i < n1; ++i) {
        if (!i && !j) continue;
        double tx = (n1 > 1 ? dx1 * step1 * i : 0) + (n2 > 1 ? dx2 * step2 * j : 0);
        double ty = (n1 > 1 ? dy1 * step1 * i : 0) + (n2 > 1 ? dy2 * step2 * j : 0);
        Inst in;
        in.T = [tx, ty](double x, double y, double* rx, double* ry) { *rx = x + tx, *ry = y + ty; };
        in.coef = {(double)i, (double)j};
        int idx = j * n1 + i;
        in.vars = {{"i", qNum(idx)},
                   {"n", qNum(nTotal)},
                   {"col", qNum(i)},
                   {"row", qNum(j)},
                   {"w_%", qNum(n1 > 1 ? (double)i / (n1 - 1) : 0)},
                   {"h_%", qNum(n2 > 1 ? (double)j / (n2 - 1) : 0)},
                   {"_%", qNum((double)idx / (nTotal - 1))}};
        inst.push_back(std::move(in));
      }
    def["dir1"] = {dx1, dy1};
    def["dir2"] = {dx2, dy2};
  } else if (pat.kind == 1) {
    double cx = 0, cy = 0;
    int64_t cpt = (int64_t)num(def, "center_point", 0);
    if (cpt) {
      const Entity* e = entity(cpt);
      if (!e) return Status::Err(BS_ERR_NOT_FOUND, "Центр массива не найден");
      if (e->type == Point) pointXY(cpt, &cx, &cy);
      else if (e->type == Circle || e->type == Arc) pointXY(e->pts[0], &cx, &cy), cpt = e->pts[0];
      else return Status::Err(BS_ERR_INVALID_ARG, "Центр массива: точка, окружность или дуга");
    } else if (!vec2(def, "center", &cx, &cy)) {
      return Status::Err(BS_ERR_INVALID_ARG, "Не задан центр массива");
    }
    int count = (int)std::llround(num(def, "count", 0));
    double start = num(def, "start_angle", 0);
    bool cw = def.value("direction", std::string("ccw")) == "cw";
    double sweep;
    if (def.contains("end_angle")) {
      double end = num(def, "end_angle", kTwoPi);
      sweep = cw ? -posMod(start - end, kTwoPi) : posMod(end - start, kTwoPi);
      if (std::abs(sweep) < 1e-9) sweep = cw ? -kTwoPi : kTwoPi;
    } else {
      sweep = num(def, "angle", kTwoPi);
      if (cw) sweep = -std::abs(sweep);
    }
    if (!finiteAll({cx, cy, sweep, start})) return Status::Err(BS_ERR_INVALID_ARG, "Некорректные параметры массива");
    if (count < 2 || count > kMaxInstances) return Status::Err(BS_ERR_INVALID_ARG, "Количество должно быть от 2 до 2000");
    if (std::abs(sweep) < 1e-9 || std::abs(sweep) > kTwoPi + 1e-9)
      return Status::Err(BS_ERR_INVALID_ARG, "Угол массива должен быть от 0 до 360°");
    bool full = std::abs(std::abs(sweep) - kTwoPi) < 1e-9;
    double step = full ? sweep / count : sweep / (count - 1);
    bool startAtOriginal = std::abs(std::remainder(start, kTwoPi)) < 1e-9;
    if (startAtOriginal) start = 0;
    pat.count = full ? count : 0;
    pat.step = step;
    pat.start = start;
    // Centre: the given point, an existing point there (origin included), else a new point.
    pat.center = cpt;
    if (!pat.center)
      for (auto& [pid, e] : ents_)
        if (e.type == Point && std::hypot(e.x - cx, e.y - cy) < 1e-7) pat.center = pid;
    if (!pat.center && std::hypot(cx, cy) < 1e-7) pat.center = BS_SK_ORIGIN;
    if (!pat.center) pat.center = addPointRaw(cx, cy, 0);
    nTotal = count;
    for (int k = startAtOriginal ? 1 : 0; k < count; ++k) {
      double a = start + step * k, ca = std::cos(a), sa = std::sin(a);
      Inst in;
      in.T = [=](double x, double y, double* rx, double* ry) {
        double px = x - cx, py = y - cy;
        *rx = cx + px * ca - py * sa;
        *ry = cy + px * sa + py * ca;
      };
      in.rot = a;
      in.coef = {(double)k, 0};
      in.vars = {{"i", qNum(k)},
                 {"n", qNum(count)},
                 {"angle", qAng(a)},
                 {"_%", qNum(count > 1 ? (double)k / (count - 1) : 0)}};
      inst.push_back(std::move(in));
    }
    def.erase("center_point");
    def["center"] = {cx, cy};
    def["start_angle"] = start;
    def["angle"] = std::abs(sweep);
    def["direction"] = cw ? "cw" : "ccw";
    def.erase("end_angle");
  } else {
    std::vector<int64_t> pathIds = def.contains("path") && def["path"].is_array()
                                       ? def["path"].get<std::vector<int64_t>>()
                                       : std::vector<int64_t>{};
    int count = (int)std::llround(num(def, "count", 0));
    double spacing = num(def, "spacing", 0);
    bool align = def.value("align", true);
    if (!std::isfinite(spacing) || spacing < 0) return Status::Err(BS_ERR_INVALID_ARG, "Некорректный шаг массива");
    if (count < 2 || count > kMaxInstances) return Status::Err(BS_ERR_INVALID_ARG, "Количество должно быть от 2 до 2000");
    if (pathIds.empty()) return Status::Err(BS_ERR_INVALID_ARG, "Выберите путь");
    struct Seg {
      int64_t curve;
      bool arc;
      double ax, ay, bx, by;
      double cx = 0, cy = 0, r = 0, a0 = 0, a1 = 0;
      int64_t pa = 0, pb = 0;
      bool rev = false;
      double len() const { return arc ? r * (a1 - a0) : std::hypot(bx - ax, by - ay); }
    };
    std::vector<Seg> segs;
    bool closedCircle = false;
    for (int64_t id : pathIds) {
      const Entity* e = entity(id);
      if (!e) return Status::Err(BS_ERR_NOT_FOUND, "Элемент пути не найден");
      for (int64_t x : ids)
        if (x == id) return Status::Err(BS_ERR_INVALID_ARG, "Путь не может быть частью копируемых элементов");
      Seg g{id, false, 0, 0, 0, 0};
      if (e->type == Line) {
        pointXY(e->pts[0], &g.ax, &g.ay);
        pointXY(e->pts[1], &g.bx, &g.by);
        g.pa = e->pts[0], g.pb = e->pts[1];
      } else if (e->type == Arc || e->type == Circle) {
        g.arc = true;
        pointXY(e->pts[0], &g.cx, &g.cy);
        g.r = e->r;
        g.a0 = e->type == Arc ? e->a0 : 0;
        g.a1 = e->type == Arc ? e->a1 : kTwoPi;
        while (g.a1 <= g.a0) g.a1 += kTwoPi;
        g.ax = g.cx + g.r * std::cos(g.a0), g.ay = g.cy + g.r * std::sin(g.a0);
        g.bx = g.cx + g.r * std::cos(g.a1), g.by = g.cy + g.r * std::sin(g.a1);
        if (e->type == Arc) g.pa = e->pts[1], g.pb = e->pts[2];
        if (e->type == Circle) {
          if (pathIds.size() > 1) return Status::Err(BS_ERR_INVALID_ARG, "Окружность может быть путём только сама по себе");
          closedCircle = true;
        }
      } else {
        return Status::Err(BS_ERR_INVALID_ARG, "Путь: отрезки, дуги или окружность");
      }
      segs.push_back(g);
    }
    auto isNear = [](double x1, double y1, double x2, double y2) { return std::hypot(x2 - x1, y2 - y1) < 1e-6; };
    auto sx = [](const Seg& g) { return g.rev ? g.bx : g.ax; };
    auto sy = [](const Seg& g) { return g.rev ? g.by : g.ay; };
    auto ex = [](const Seg& g) { return g.rev ? g.ax : g.bx; };
    auto ey = [](const Seg& g) { return g.rev ? g.ay : g.by; };
    std::vector<Seg> chain;
    if (!closedCircle) {
      auto degree = [&](double x, double y) {
        int n = 0;
        for (auto& g : segs) n += isNear(g.ax, g.ay, x, y) + isNear(g.bx, g.by, x, y);
        return n;
      };
      size_t first = 0;
      bool firstRev = false;
      for (size_t i = 0; i < segs.size(); ++i) {
        if (degree(segs[i].ax, segs[i].ay) == 1) { first = i, firstRev = false; break; }
        if (degree(segs[i].bx, segs[i].by) == 1) { first = i, firstRev = true; break; }
      }
      std::vector<bool> used(segs.size(), false);
      Seg cur = segs[first];
      cur.rev = firstRev;
      used[first] = true;
      chain.push_back(cur);
      for (size_t n = 1; n < segs.size(); ++n) {
        double x = ex(chain.back()), y = ey(chain.back());
        bool found = false;
        for (size_t i = 0; i < segs.size() && !found; ++i) {
          if (used[i]) continue;
          Seg g = segs[i];
          if (isNear(g.ax, g.ay, x, y)) g.rev = false, found = true;
          else if (isNear(g.bx, g.by, x, y)) g.rev = true, found = true;
          if (found) used[i] = true, chain.push_back(g);
        }
        if (!found) return Status::Err(BS_ERR_INVALID_ARG, "Путь должен быть одной непрерывной линией без разветвлений");
      }
    } else {
      chain = segs;
    }
    double L = 0;
    for (auto& g : chain) L += g.len();
    if (L < 1e-9) return Status::Err(BS_ERR_INVALID_ARG, "Путь нулевой длины");
    bool closed = closedCircle || isNear(sx(chain.front()), sy(chain.front()), ex(chain.back()), ey(chain.back()));
    bool reverse = def.value("reverse", false);
    // Start from the end nearest to the source (by its first point); "reverse" flips it.
    bool flip = !closed && std::hypot(ex(chain.back()) - s0x, ey(chain.back()) - s0y) <
                               std::hypot(sx(chain.front()) - s0x, sy(chain.front()) - s0y);
    if (flip != reverse) {
      std::reverse(chain.begin(), chain.end());
      for (auto& g : chain) g.rev = !g.rev;
    }
    double stepLen = spacing > 0 ? spacing : (closed ? L / count : L / (count - 1));
    if (stepLen * (count - 1) > L + 1e-7)
      return Status::Err(BS_ERR_INVALID_ARG, "Копии не помещаются на пути: уменьшите шаг или количество");
    // Position + tangent angle at distance d (continuous along arcs); also the piece it lies on.
    auto at = [&](double d, double* x, double* y, double* ang, int64_t* curve) {
      for (size_t i = 0; i < chain.size(); ++i) {
        const Seg& g = chain[i];
        double l = g.len();
        if (d > l + 1e-9 && i + 1 < chain.size()) {
          d -= l;
          continue;
        }
        double t = std::clamp(d / l, 0.0, 1.0);
        *curve = g.curve;
        if (!g.arc) {
          *x = sx(g) + (ex(g) - sx(g)) * t;
          *y = sy(g) + (ey(g) - sy(g)) * t;
          *ang = std::atan2(ey(g) - sy(g), ex(g) - sx(g));
        } else {
          double a = g.rev ? g.a1 - (g.a1 - g.a0) * t : g.a0 + (g.a1 - g.a0) * t;
          *x = g.cx + g.r * std::cos(a);
          *y = g.cy + g.r * std::sin(a);
          *ang = a + (g.rev ? -kTwoPi / 4 : kTwoPi / 4);
        }
        return;
      }
    };
    double x0, y0, ang0;
    int64_t c0;
    at(0, &x0, &y0, &ang0, &c0);
    // Path start: its existing end point, or (circle) a point on it.
    int64_t q0 = chain.front().rev ? chain.front().pb : chain.front().pa;
    if (!q0) {
      q0 = addPointRaw(x0, y0, 0);
      addConsRaw(BS_SKC_POINT_ON_CURVE, {q0, c0});
    }
    pat.anchors.push_back(q0);
    nTotal = count;
    double prevAng = ang0, unwrapped = 0;
    for (int k = 1; k < count; ++k) {
      double x, y, ang;
      int64_t cv;
      at(stepLen * k, &x, &y, &ang, &cv);
      // turn of the tangent since the start, unwrapped (a full circle gives 360°)
      unwrapped += std::remainder(ang - prevAng, kTwoPi);
      prevAng = ang;
      double rot = align ? unwrapped : 0, cr = std::cos(rot), sr = std::sin(rot);
      Inst in;
      in.T = [=](double px, double py, double* rx, double* ry) {
        double dx = px - x0, dy = py - y0;
        *rx = x + dx * cr - dy * sr;
        *ry = y + dx * sr + dy * cr;
      };
      in.rot = rot;
      in.coef = {rot, 0};
      in.anchorCurve = cv;
      in.ax = x, in.ay = y;
      in.vars = {{"i", qNum(k)},
                 {"n", qNum(count)},
                 {"length", qLen(stepLen * k)},
                 {"curr_angle", qAng(unwrapped)},
                 {"length_%", qNum((double)k / (count - 1))},
                 {"_%", qNum((double)k / (count - 1))}};
      inst.push_back(std::move(in));
    }
    def["align"] = align;
  }

  // Functions.
  {
    std::vector<ArrayVars> vars;
    for (auto& in : inst) vars.push_back(in.vars);
    Status fs = evalArrayMods(pat.mods, vars, params_, owner_, &pat.mv);
    if (!fs.ok()) return fs;
    if (pat.mods.any()) pat.vars = vars;
    bool any = false;
    for (auto& m : pat.mv) any |= !m.identity();
    if (!any) pat.mv.clear();
  }
  def["functions"] = pat.mods.toJson();
  pat.def = def;

  // Copies.
  std::optional<std::vector<Constraint>> inner;
  json copies = json::array(), created = json::array();
  bool keepHVBase = pat.kind == 0 || (pat.kind == 2 && !def.value("align", true));
  for (size_t k = 0; k < inst.size(); ++k) {
    const Inst& in = inst[k];
    const ModValue& m = pat.mod(k);
    // Turns about the in-plane axes (angle_x/angle_y) tilt the copy out of
    // the sketch plane; a sketch can only hold its projection, which is a
    // squash by cos() along the tilted axis (angle_z is the in-plane turn,
    // folded into `angle` as before). Circles/arcs take the geometric-mean
    // radius — exact under uniform parts, approximate under squash.
    double ms = m.s, ca = std::cos(m.a) * ms, sa = std::sin(m.a) * ms;
    double sx = ms * std::cos(m.ay), sy = ms * std::cos(m.ax);
    double dx = pat.pvx, dy = pat.pvy, ox = m.x, oy = m.y;
    auto base = in.T;
    PtMap T = [=](double x, double y, double* rx, double* ry) {
      double vx = (x - s0x - dx) * sx, vy = (y - s0y - dy) * sy;
      double px = s0x + dx + ca / ms * vx - sa / ms * vy, py = s0y + dy + sa / ms * vx + ca / ms * vy;
      base(px, py, rx, ry);
      *rx += ox, *ry += oy;
    };
    bool rigid2d = m.a == 0 && m.ax == 0 && m.ay == 0;
    double msEff = ms * std::sqrt(std::abs(std::cos(m.ax) * std::cos(m.ay)));
    std::vector<int64_t> c;
    copyTransformed(ids, T, in.rot + m.a, keepHVBase && rigid2d, &c, true, msEff);
    patternCopyCons(pat.id, ids, c, T, keepHVBase && rigid2d, &inner, ms == 1 && rigid2d);
    if (pat.kind == 2) {
      int64_t q = addPointRaw(in.ax, in.ay, 0);
      addConsRaw(BS_SKC_POINT_ON_CURVE, {q, in.anchorCurve});
      pat.anchors.push_back(q);
    }
    pat.copies.push_back(c);
    pat.coef.push_back(in.coef);
    copies.push_back(c);
    for (int64_t id : c) created.push_back(id);
  }
  (void)nTotal;
  *out = {{"created", created}, {"copies", copies}};
  if (pat.kind == 2) (*out)["anchors"] = pat.anchors;
  return Status::Ok();
}

}  // namespace bs::sk
