// Cutting a body with light (0.34), through the C ABI. The result is checked
// with the independent shadow calculation (bs_shadow_compute).
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <thread>
#include <vector>

#include "bluesketch.h"
#include "doctest/doctest.h"
#include "occt/overhang.h"
#include "util/json.h"

using bs::json;

namespace {
json take(char* p) {
  json j = json::parse(p);
  bs_free(p);
  return j;
}
json settle(bs_doc* d) {
  for (int i = 0; i < 12000; ++i) {
    char* p;
    REQUIRE(bs_doc_timeline_json(d, &p) == BS_OK);
    json t = take(p);
    if (t["computed_revision"] == t["revision"]) return t;
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  FAIL("recompute did not finish");
  return {};
}
int64_t add(bs_doc* d, const char* type, const json& p) {
  int64_t id = 0;
  int32_t r = bs_feature_add(d, type, p.dump().c_str(), &id);
  INFO(bs_last_error_message());
  REQUIRE(r == BS_OK);
  return id;
}
json feature(bs_doc* d, int64_t id) {
  json t = settle(d);
  for (auto& f : t["features"])
    if (f["id"] == id) return f;
  return nullptr;
}
using Poly = std::vector<std::array<double, 2>>;
// Sketch on XY with closed polygons; returns its id.
int64_t polySketch(bs_doc* d, const std::vector<Poly>& loops) {
  int64_t sid = add(d, "sketch", {{"plane", "origin/xy"}});
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  for (auto& L : loops)
    for (size_t i = 0; i < L.size(); ++i) {
      auto &a = L[i], &b = L[(i + 1) % L.size()];
      int64_t id;
      REQUIRE(bs_sk_add_line(sk, a[0], a[1], b[0], b[1], &id) == BS_OK);
    }
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  return sid;
}
json profiles(bs_doc* d, int64_t sid) {
  char* p;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &p) == BS_OK);
  return take(p);
}
// The region that contains (or, area < 0, does not matter) with this area.
std::string regionOf(const json& pr, double area) {
  for (auto& r : pr)
    if (std::abs(r["area"].get<double>() - area) < 1e-3 * area) return r["id"];
  FAIL("no region with area " << area);
  return "";
}
std::string body(int64_t id) { return "body:" + std::to_string(id); }
std::string feat(int64_t id) { return "feature:" + std::to_string(id); }

// Open box 60 x 60 x 30, walls 2 mm, floor 2 mm, around the z axis.
int64_t lampBox(bs_doc* d) {
  int64_t a = add(d, "primitive", {{"shape", "box"}, {"centered", true}, {"width", "60 mm"}, {"length", "60 mm"}, {"height", "30 mm"}});
  int64_t pl = add(d, "plane", {{"mode", "offset"}, {"refs", {"origin/xy"}}, {"offset", "2 mm"}});
  add(d, "primitive", {{"shape", "box"}, {"plane", feat(pl)}, {"centered", true}, {"width", "56 mm"}, {"length", "56 mm"},
                       {"height", "40 mm"}, {"operation", "cut"}, {"targets", {body(a)}}});
  CHECK(feature(d, a)["status"] == "ok");
  return a;
}
int64_t lamp(bs_doc* d) { return add(d, "light", {{"height", "36 mm"}, {"diameter", "0 mm"}}); }

double volume(const bs_body_mesh& m) {
  double v = 0;
  for (int t = 0; t < m.n_triangles; ++t) {
    const float* p[3];
    for (int k = 0; k < 3; ++k) p[k] = m.positions + 3 * m.indices[3 * t + k];
    v += (p[0][0] * (p[1][1] * p[2][2] - p[1][2] * p[2][1]) - p[0][1] * (p[1][0] * p[2][2] - p[1][2] * p[2][0]) +
          p[0][2] * (p[1][0] * p[2][1] - p[1][1] * p[2][0])) / 6;
  }
  return v;
}
struct Bodies {
  bs_scene* s;
  explicit Bodies(bs_doc* d) : s(bs_scene_acquire(d)) {}
  ~Bodies() { bs_scene_release(s); }
  int count() const { return bs_scene_body_count(s); }
  bs_body_mesh get(int64_t id) const {
    bs_body_mesh m{};
    for (int i = 0; i < count(); ++i) {
      REQUIRE(bs_scene_body(s, i, &m) == BS_OK);
      if (m.body_id == id) return m;
    }
    FAIL("no body " << id);
    return m;
  }
  std::vector<bs::overhang::Tri> tris(int64_t id) const {
    auto m = get(id);
    std::vector<bs::overhang::Tri> r;
    for (int t = 0; t < m.n_triangles; ++t) {
      bs::overhang::Tri q;
      for (int k = 0; k < 3; ++k)
        for (int c = 0; c < 3; ++c) q.p[k][c] = m.positions[3 * m.indices[3 * t + k] + c];
      r.push_back(q);
    }
    return r;
  }
};
// Shaded share (point light) at points of the XY plane.
struct Shade {
  bs_shadow* s = nullptr;
  bs_shadow_info i{};
  Shade(bs_doc* d, int64_t light, double half, int px = 801) {
    json q = {{"lights", {light}}, {"rect", {-half, -half, half, half}}, {"pixels", px},
              {"screen", {{"origin", {0, 0, 0}}, {"x", {1, 0, 0}}, {"y", {0, 1, 0}}}}};
    bs_scene* sc = bs_scene_acquire(d);
    int32_t r = bs_shadow_compute(sc, q.dump().c_str(), &s);
    bs_scene_release(sc);
    INFO(bs_last_error_message());
    REQUIRE(r == BS_OK);
    REQUIRE(bs_shadow_get(s, &i) == BS_OK);
  }
  ~Shade() { bs_shadow_free(s); }
  bool dark(double u, double v) const {
    int x = (int)((u - i.rect[0]) / (i.rect[2] - i.rect[0]) * i.w), y = (int)((v - i.rect[1]) / (i.rect[3] - i.rect[1]) * i.h);
    int c = y * i.w + x;
    return i.lux[c] < 0.5 * i.open_lux[c];
  }
};
bool inside(const Poly& p, double x, double y) {
  bool in = false;
  for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++)
    if ((p[i][1] > y) != (p[j][1] > y) && x < (p[j][0] - p[i][0]) * (y - p[i][1]) / (p[j][1] - p[i][1]) + p[i][0]) in = !in;
  return in;
}
double dist(const Poly& p, double x, double y) {
  double best = 1e300;
  for (size_t i = 0; i < p.size(); ++i) {
    auto &a = p[i], &b = p[(i + 1) % p.size()];
    double dx = b[0] - a[0], dy = b[1] - a[1], t = std::clamp(((x - a[0]) * dx + (y - a[1]) * dy) / (dx * dx + dy * dy), 0.0, 1.0);
    best = std::min(best, std::hypot(x - a[0] - t * dx, y - a[1] - t * dy));
  }
  return best;
}
double areaOf(const Poly& p) {
  double a = 0;
  for (size_t i = 0; i < p.size(); ++i) a += p[i][0] * p[(i + 1) % p.size()][1] - p[(i + 1) % p.size()][0] * p[i][1];
  return std::abs(a / 2);
}
// Shadow of the uncut walls reaches 6 x 30 = 180 mm; the star stays inside.
Poly star() {
  Poly p;
  for (int i = 0; i < 16; ++i) {
    double a = 2 * M_PI * i / 16 + 0.1, r = i % 2 ? 85 : 150;
    p.push_back({r * std::cos(a), r * std::sin(a)});
  }
  return p;
}
}  // namespace

TEST_CASE("shadow cut: the shadow takes the shape of the area") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box = lampBox(d), light = lamp(d);
  Poly st = star();
  int64_t sk = polySketch(d, {st});
  std::string ref = regionOf(profiles(d, sk), areaOf(st));
  settle(d);  // a preview is built on the finished model
  double whole = volume(Bodies(d).get(box)), waste = 0;
  json p = {{"bodies", {body(box)}}, {"light", feat(light)}, {"profiles", {ref}}, {"overhangs", "none"}};
  // The preview shows exactly what will be taken away.
  int64_t token = 0;
  REQUIRE(bs_preview(d, "shadow_cut", p.dump().c_str(), 0, &token) == BS_OK);
  for (int i = 0; i < 2000 && waste == 0; ++i) {
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
    Bodies b(d);
    for (int k = 0; k < b.count(); ++k) {
      bs_body_mesh m{};
      REQUIRE(bs_scene_body(b.s, k, &m) == BS_OK);
      if (m.flags & BS_BODY_PREVIEW_CUT) waste = volume(m);
    }
  }
  bs_preview_clear(d);
  int64_t cut = add(d, "shadow_cut", p);
  json f = feature(d, cut);
  INFO(f.dump());
  CHECK(f["status"] == "ok");
  CHECK(f["bodies"] == json::array({box}));
  CHECK(waste > 100);
  CHECK(whole - volume(Bodies(d).get(box)) == doctest::Approx(waste).epsilon(0.01));
  {
    Bodies b(d);
    REQUIRE(b.count() == 1);
    auto m = b.get(box);
    CHECK(volume(m) < whole - 100);
    CHECK(m.bbox[2] == doctest::Approx(0));
    CHECK(m.bbox[5] > 20);
    CHECK(m.bbox[5] <= 30.001);
  }
  // Every point more than 1.5 mm off the outline: dark inside, lit outside.
  Shade sh(d, light, 200);
  int wrong = 0, seen = 0;
  for (double y = -190; y <= 190; y += 3.7)
    for (double x = -190; x <= 190; x += 3.7) {
      if (std::max(std::abs(x), std::abs(y)) < 40 || dist(st, x, y) < 1.5) continue;  // the box and its kept bottom
      ++seen;
      wrong += sh.dark(x, y) != inside(st, x, y);
    }
  CHECK(seen > 5000);
  CHECK(wrong == 0);
  // The other way round: the area itself is lit.
  REQUIRE(bs_feature_update(d, cut, R"({"area":"light","loose":"keep"})") == BS_OK);
  f = feature(d, cut);
  CHECK(f["status"] != "error");
  Shade in(d, light, 200);
  wrong = 0;
  for (double y = -160; y <= 160; y += 3.7)
    for (double x = -160; x <= 160; x += 3.7) {
      if (std::max(std::abs(x), std::abs(y)) < 40 || dist(st, x, y) < 1.5) continue;
      wrong += in.dark(x, y) == inside(st, x, y);
    }
  CHECK(wrong == 0);
  bs_doc_close(d);
}

TEST_CASE("shadow cut: zones that stay whole") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box = lampBox(d), light = lamp(d);
  // A thin ring far out: without zones it leaves almost nothing of the walls.
  Poly sq{{-20, -20}, {20, -20}, {20, 20}, {-20, 20}};
  int64_t sk = polySketch(d, {sq});
  std::string ref = regionOf(profiles(d, sk), 1600);
  int64_t cut = add(d, "shadow_cut", {{"bodies", {body(box)}}, {"light", feat(light)}, {"profiles", {ref}}, {"overhangs", "none"},
                                      {"keep_bottom", "10 mm"}, {"keep_left", "15 mm"}});
  json f = feature(d, cut);
  INFO(f.dump());
  CHECK(f["status"] == "ok");
  // Left of x = -15 the box is whole, right of it only the lowest 10 mm.
  auto m = Bodies(d).get(box);
  float topRight = -1, topLeft = -1;
  for (int i = 0; i < m.n_vertices; ++i) {
    const float* v = m.positions + 3 * i;
    if (v[0] > -14.99) topRight = std::max(topRight, v[2]);
    else topLeft = std::max(topLeft, v[2]);
  }
  CHECK(topRight == doctest::Approx(10));
  CHECK(topLeft == doctest::Approx(30));
  // Outer 60 x 60 minus inner 56 x 56, floor 2 mm; full height for the left 15 mm.
  double exact = 60 * 60 * 2 + (3600 - 3136) * 8 + (15 * 2 * 2 + 56 * 2) * 20;
  CHECK(volume(m) == doctest::Approx(exact).epsilon(1e-4));
  // Zones that cover everything are an error, not an empty cut.
  REQUIRE(bs_feature_update(d, cut, R"({"keep_top":"25 mm"})") == BS_OK);
  CHECK(feature(d, cut)["status"] == "error");
  bs_doc_close(d);
}

TEST_CASE("shadow cut: loose pieces are tied, removed or reported") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box = lampBox(d), light = lamp(d);
  Poly isl{{95, -12}, {120, -12}, {120, 12}, {95, 12}};  // hangs in the middle of the right wall
  int64_t sk = polySketch(d, {isl});
  std::string ref = regionOf(profiles(d, sk), areaOf(isl));
  int64_t cut = add(d, "shadow_cut", {{"bodies", {body(box)}}, {"light", feat(light)}, {"profiles", {ref}}, {"overhangs", "none"}});
  json f = feature(d, cut);
  INFO(f.dump());
  CHECK(f["status"] == "ok");
  CHECK(f["message"].get<std::string>().find("перемычек для кусков: 1") != std::string::npos);
  double tied = volume(Bodies(d).get(box));
  REQUIRE(bs_feature_update(d, cut, R"({"loose":"keep"})") == BS_OK);
  f = feature(d, cut);
  CHECK(f["status"] == "warning");
  double loose = volume(Bodies(d).get(box));
  CHECK(tied > loose + 1);
  REQUIRE(bs_feature_update(d, cut, R"({"loose":"remove"})") == BS_OK);
  f = feature(d, cut);
  CHECK(f["status"] == "ok");
  CHECK(volume(Bodies(d).get(box)) < loose - 10);
  bs_doc_close(d);
}

// What needs a support: nothing under the layer, or held on one side only and
// leaning more than 60 degrees.
TEST_CASE("shadow cut: which overhangs get a support") {
  using namespace bs::overhang;
  const double up[3] = {0, 0, 1};
  const Axes ax(up);
  // A convex outline in x, z (counter-clockwise seen from -y) over y0..y1.
  auto prism = [](std::vector<Tri>* t, std::vector<std::array<double, 2>> p, double y0, double y1) {
    const size_t n = p.size();
    auto at = [&](size_t i, double y) { return V3{p[i % n][0], y, p[i % n][1]}; };
    for (size_t i = 0; i < n; ++i) {
      t->push_back({{at(i, y0), at(i + 1, y1), at(i + 1, y0)}});
      t->push_back({{at(i, y0), at(i, y1), at(i + 1, y1)}});
      if (i < 2) continue;
      t->push_back({{at(0, y0), at(i - 1, y0), at(i, y0)}});
      t->push_back({{at(0, y1), at(i, y1), at(i - 1, y1)}});
    }
  };
  auto box = [&](std::vector<Tri>* t, double x0, double z0, double x1, double z1, double y0 = 0, double y1 = 6) {
    prism(t, {{x0, z0}, {x1, z0}, {x1, z1}, {x0, z1}}, y0, y1);
  };
  std::vector<Tri> gone;
  box(&gone, -50, 2, 80, 60, -20, 30);
  const Probe air(gone, ax);
  auto spots = [&](const std::vector<Tri>& t) { return find(Probe(t, ax), air, {}); };
  auto base = [&] {
    std::vector<Tri> t;
    box(&t, 0, 0, 40, 2);
    box(&t, 0, 0, 4, 40);
    return t;
  };
  // An arm out of one wall, its underside leaning by `deg` from the vertical.
  auto arm = [&](double deg) {
    auto t = base();
    const double len = 12, rise = len / std::tan(deg * M_PI / 180);
    prism(&t, {{3, 15}, {4, 15}, {4 + len, 15 + rise}, {4 + len, 17 + rise}, {3, 17 + rise}}, 0, 6);
    return t;
  };
  CHECK(spots(base()).empty());
  CHECK(spots(arm(50)).empty());
  CHECK(spots(arm(58)).empty());
  CHECK(spots(arm(63)).size() == 1);
  CHECK(spots(arm(85)).size() == 1);
  // Two walls hold the same flat ceiling: a bridge, unless it is long.
  auto gate = [&](double w) {
    auto t = base();
    box(&t, 4 + w, 0, 8 + w, 40);
    box(&t, 2, 20, 6 + w, 24);
    return t;
  };
  CHECK(spots(gate(9)).empty());
  auto wide = spots(gate(20));
  REQUIRE(wide.size() == 1);
  for (auto& p : wide[0].pts) CHECK(std::abs(p.a - 14) < 6);  // in the middle only
  // A short ledge holds by itself.
  auto ledge = base();
  box(&ledge, 2, 20, 4.6, 24);
  CHECK(spots(ledge).empty());
  // A piece that starts in the air, however steep it is.
  auto island = base();
  prism(&island, {{20, 20}, {22, 28}, {18, 28}}, 0, 6);
  REQUIRE(spots(island).size() == 1);
  CHECK(spots(island)[0].pts[0].top == doctest::Approx(20).epsilon(0.05));
  // An arch: only where its tangent leans more than 60 degrees and nothing
  // has closed over it yet.
  auto arch = base();
  box(&arch, 34, 0, 38, 40);
  for (int i = 0; i < 60; ++i) {  // radius 15 round (19, 5), filled up to z = 24
    const double a0 = M_PI * i / 60, a1 = M_PI * (i + 1) / 60;
    const double x1 = 19 + 15 * std::cos(a0), z1 = 5 + 15 * std::sin(a0), x0 = 19 + 15 * std::cos(a1), z0 = 5 + 15 * std::sin(a1);
    prism(&arch, {{x0, z0}, {x1, z1}, {x1, 24}, {x0, 24}}, 0, 6);
  }
  auto top = spots(arch);
  REQUIRE(!top.empty());
  for (auto& s : top)
    for (auto& p : s.pts) CHECK(std::abs(p.a - 19) < 15 * 0.5 + 0.8);

  // The comb under the long arm: thin plates, tied, clear of everything.
  const auto t = arm(85);
  const Probe mat(t, ax);
  const auto s = spots(t);
  const Comb c = comb(s[0], mat, -20, 3, {});
  CHECK(c.plates.size() >= 2);
  CHECK(c.plates.size() <= 4);
  for (auto& p : c.plates)
    for (auto& q : p.ring) {
      CHECK(q[1] >= 2.195);
      CHECK(q[1] <= 15 + 12 / std::tan(85 * M_PI / 180) - 0.19);
    }
  CHECK(!c.bars.empty());
}

TEST_CASE("shadow cut: supports keep the gap, bars leave no overhang") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box = lampBox(d), light = lamp(d);
  // A lit window in the right wall with a flat top 20+ mm wide.
  Poly win{{75, -60}, {130, -60}, {130, 60}, {75, 60}};
  int64_t sk = polySketch(d, {win});
  std::string ref = regionOf(profiles(d, sk), areaOf(win));
  json p = {{"bodies", {body(box)}}, {"light", feat(light)}, {"profiles", {ref}}, {"area", "light"}};
  int64_t cut = add(d, "shadow_cut", p);
  json f = feature(d, cut);
  INFO(f.dump());
  CHECK(f["status"] == "ok");
  REQUIRE(f["bodies"].size() == 2);
  int64_t sup = f["bodies"][1];
  CHECK(sup == cut);
  {
    Bodies b(d);
    REQUIRE(b.count() == 2);
    auto bt = b.tris(box), st = b.tris(sup);
    const double up[3] = {0, 0, 1};
    bs::overhang::Axes ax(up);
    // Columns through the wall: body, 0.2 mm of air, support, 0.2 mm of air, body.
    bs::overhang::Probe body(bt, ax), support(st, ax);
    int seen = 0, all = 0, ridge = 0;
    std::vector<bs::overhang::Probe::Seg> in, on;
    for (double y = -30; y < 30; y += 0.1)
      for (double x = 27; x < 31; x += 0.1) {
        support.at(x, y, &in);
        body.at(x, y, &on);
        if (on.size() > 1) ++all;
        if (in.empty()) continue;
        ++seen;
        if (on.size() != 2) continue;  // not under the wall: the rim of a plate
        CHECK(in.front().lo - on[0].hi >= 0.17);
        CHECK(on[1].lo - in.back().hi >= 0.17);
        ridge += on[1].lo - in.back().hi < 0.35;  // a plate; the rest are ties between them
        // Held at both sides of the window: nothing stands next to them.
        CHECK(std::abs(y) < 12);
      }
    // Posts a light finger can take away, not a plug: a small part of the window.
    CHECK(ridge > 20);
    CHECK(seen < all / 5);
    CHECK((b.get(sup).flags & BS_BODY_SUPPORT) != 0);
    CHECK((b.get(box).flags & BS_BODY_SUPPORT) == 0);
  }
  // They fill the window, but the light goes through as if they were gone.
  Shade sh(d, light, 200);
  int blocked = 0, seen = 0;
  for (double y = -55; y <= 55; y += 5)
    for (double x = 80; x <= 125; x += 5) ++seen, blocked += sh.dark(x, y);
  CHECK(seen > 200);
  CHECK(blocked == 0);
  CHECK(sh.dark(100, 70));
  // In the file for printing they are whole: both volumes are there.
  {
    double all = volume(Bodies(d).get(box)) + volume(Bodies(d).get(sup));
    CHECK(volume(Bodies(d).get(sup)) > 2);
    std::string path = "supports_test.stl";
    int64_t job = 0;
    static std::atomic<int> done;
    done = 0;
    bs_set_event_callback([](void*, int32_t e, int64_t, int64_t, int64_t) { if (e == BS_EV_JOB_DONE) done = 1; }, nullptr);
    REQUIRE(bs_export_stl(d, path.c_str(), nullptr, 0, nullptr, &job) == BS_OK);
    for (int i = 0; i < 4000 && !done; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
    bs_set_event_callback(nullptr, nullptr);
    REQUIRE(done == 1);
    std::ifstream in(path, std::ios::binary);
    std::string stl((std::istreambuf_iterator<char>(in)), {});
    in.close();
    std::remove(path.c_str());
    REQUIRE(stl.size() > 84);
    uint32_t n;
    std::memcpy(&n, stl.data() + 80, 4);
    REQUIRE(stl.size() == 84 + 50 * (size_t)n);
    double v = 0;
    for (uint32_t t = 0; t < n; ++t) {
      float p[9];
      std::memcpy(p, stl.data() + 84 + 50 * (size_t)t + 12, 36);
      v += (p[0] * (p[4] * p[8] - p[5] * p[7]) - p[1] * (p[3] * p[8] - p[5] * p[6]) + p[2] * (p[3] * p[7] - p[4] * p[6])) / 6;
    }
    CHECK(v == doctest::Approx(all).epsilon(1e-3));
  }
  // The mark is kept in the file and passes to copies, not to what they are joined with.
  {
    int64_t copy = add(d, "move_body", {{"bodies", {body(sup)}}, {"copy", true}, {"translate", {"0 mm", "0 mm", "100 mm"}}});
    CHECK(feature(d, copy)["status"] == "ok");
    CHECK((Bodies(d).get(copy).flags & BS_BODY_SUPPORT) != 0);
    uint8_t* buf;
    size_t n;
    REQUIRE(bs_doc_save_buffer(d, &buf, &n) == BS_OK);
    bs_doc* e = nullptr;
    REQUIRE(bs_doc_open_buffer(buf, n, &e, nullptr) == BS_OK);
    bs_free(buf);
    settle(e);
    CHECK((Bodies(e).get(sup).flags & BS_BODY_SUPPORT) != 0);
    CHECK((Bodies(e).get(copy).flags & BS_BODY_SUPPORT) != 0);
    CHECK((Bodies(e).get(box).flags & BS_BODY_SUPPORT) == 0);
    bs_doc_close(e);
    int64_t one = add(d, "boolean", {{"target", {body(sup)}}, {"tools", {body(box)}}, {"operation", "join"}});
    CHECK(feature(d, one)["status"] == "ok");
    CHECK((Bodies(d).get(sup).flags & BS_BODY_SUPPORT) == 0);
    REQUIRE(bs_doc_undo(d) == BS_OK);
    REQUIRE(bs_doc_undo(d) == BS_OK);
    settle(d);
  }
  // Undo removes both the cut and its supports; hiding the feature hides the supports.
  REQUIRE(bs_feature_set_visible(d, cut, 0) == BS_OK);
  settle(d);
  CHECK(Bodies(d).count() == 1);
  REQUIRE(bs_doc_undo(d) == BS_OK);
  REQUIRE(bs_feature_update(d, cut, R"({"overhangs":"bridges"})") == BS_OK);
  f = feature(d, cut);
  INFO(f.dump());
  CHECK(f["status"] == "ok");
  CHECK(f["bodies"].size() == 1);
  CHECK(f["message"].get<std::string>().find("под нависаниями") != std::string::npos);
  bs_doc_close(d);
}

TEST_CASE("shadow cut: curved areas, picture regions with holes, file round trip") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box = lampBox(d), light = lamp(d);
  int64_t sk = add(d, "sketch", {{"plane", "origin/xy"}});
  bs_sketch* s;
  REQUIRE(bs_sketch_open(d, sk, &s) == BS_OK);
  int64_t c1, c2;
  REQUIRE(bs_sk_add_circle(s, 0, 0, 140, &c1) == BS_OK);
  REQUIRE(bs_sk_add_circle(s, 110, 10, 12, &c2) == BS_OK);
  REQUIRE(bs_sketch_close(s, 1) == BS_OK);
  std::string ref = regionOf(profiles(d, sk), M_PI * (140 * 140 - 144));
  int64_t cut = add(d, "shadow_cut", {{"bodies", {body(box)}}, {"light", feat(light)}, {"profiles", {ref}}, {"overhangs", "none"}});
  json f = feature(d, cut);
  INFO(f.dump());
  CHECK(f["status"] == "ok");
  Shade sh(d, light, 200);
  CHECK(!sh.dark(110, 10));
  CHECK(!sh.dark(110, 20.5));
  CHECK(sh.dark(110, 24));
  CHECK(sh.dark(0, 138));
  CHECK(!sh.dark(0, 142));
  // Few faces: the circle stays a curve, not hundreds of facets.
  CHECK(Bodies(d).get(box).n_faces < 40);
  double v = volume(Bodies(d).get(box));
  uint8_t* buf;
  size_t n;
  REQUIRE(bs_doc_save_buffer(d, &buf, &n) == BS_OK);
  bs_doc* e = nullptr;
  REQUIRE(bs_doc_open_buffer(buf, n, &e, nullptr) == BS_OK);
  bs_free(buf);
  CHECK(feature(e, cut)["status"] == "ok");
  CHECK(volume(Bodies(e).get(box)) == doctest::Approx(v).epsilon(1e-4));
  bs_doc_close(e);
  // Moving the light cuts again.
  REQUIRE(bs_feature_update(d, light, R"({"x":"5 mm"})") == BS_OK);
  CHECK(feature(d, cut)["status"] == "ok");
  CHECK(std::abs(volume(Bodies(d).get(box)) - v) > 0.1);
  // Clear errors.
  REQUIRE(bs_feature_update(d, light, R"({"height":"1 mm"})") == BS_OK);
  f = feature(d, cut);
  CHECK(f["status"] == "error");
  CHECK(f["message"].get<std::string>().find("внутри материала") != std::string::npos);
  bs_doc_close(d);
}

// A traced photo: hundreds of curves and loose pieces. With curved cut walls
// this took gigabytes, and Android killed the app when the project was opened.
TEST_CASE("shadow cut: a drawing with many curves gets flat walls and bridges") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box = lampBox(d), light = lamp(d);
  int64_t sk = add(d, "sketch", {{"plane", "origin/xy"}});
  bs_sketch* s;
  REQUIRE(bs_sketch_open(d, sk, &s) == BS_OK);
  int64_t id;
  REQUIRE(bs_sk_add_circle(s, 0, 0, 140, &id) == BS_OK);
  int holes = 0;
  for (int i = -8; i <= 8; ++i)
    for (int j = -8; j <= 8; ++j) {
      double x = 17 * i, y = 17 * j, r = std::hypot(x, y);
      if (r < 78 || r > 130) continue;
      REQUIRE(bs_sk_add_circle(s, x, y, 4, &id) == BS_OK);
      ++holes;
    }
  REQUIRE(holes > 64);
  const Poly islands{{160, 0}, {-160, 0}, {0, 160}};
  for (auto& c : islands) REQUIRE(bs_sk_add_circle(s, c[0], c[1], 7, &id) == BS_OK);
  REQUIRE(bs_sketch_close(s, 1) == BS_OK);
  json refs = json::array(), pr = profiles(d, sk);
  refs.push_back(regionOf(pr, M_PI * (140 * 140 - 16 * holes)));
  for (auto& r : pr)
    if (std::abs(r["area"].get<double>() - M_PI * 49) < 0.5) refs.push_back(r["id"]);
  REQUIRE(refs.size() == 4);
  int64_t cut = add(d, "shadow_cut", {{"bodies", {body(box)}}, {"light", feat(light)}, {"profiles", refs}, {"overhangs", "none"}});
  json f = feature(d, cut);
  INFO(f.dump());
  CHECK(f["status"] == "ok");
  CHECK(f["message"].get<std::string>().find("перемычек для кусков: 3") != std::string::npos);
  Shade sh(d, light, 200, 1601);
  for (auto& c : islands) CHECK(sh.dark(c[0], c[1]));
  CHECK(!sh.dark(102, 0));
  CHECK(!sh.dark(102, 3.6));
  CHECK(sh.dark(102, 4.6));
  CHECK(sh.dark(93.5, 8.5));
  CHECK(sh.dark(97, 97));
  CHECK(!sh.dark(101, 101));
  // Curved walls are what took the memory.
  Bodies b(d);
  REQUIRE(b.count() == 1);
  int curved = 0;
  for (int i = 0, n = b.get(box).n_faces; i < n; ++i) {
    char* p;
    REQUIRE(bs_scene_face_info_json(b.s, 0, i, &p) == BS_OK);
    curved += !take(p).value("planar", false);
  }
  CHECK(curved == 0);
  bs_doc_close(d);
}
