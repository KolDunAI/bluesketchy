// Light sources and shadows (API 0.32), through the C ABI.
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <string>
#include <thread>
#include <vector>

#include "bluesketch.h"
#include "doctest/doctest.h"
#include "util/json.h"

using bs::json;

namespace {
json take(char* p) {
  json j = json::parse(p);
  bs_free(p);
  return j;
}
void settle(bs_doc* d) {
  for (int i = 0; i < 12000; ++i) {
    char* p;
    REQUIRE(bs_doc_timeline_json(d, &p) == BS_OK);
    json t = take(p);
    if (t["computed_revision"] == t["revision"]) return;
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  FAIL("recompute did not finish");
}
int64_t add(bs_doc* d, const char* type, const json& p) {
  int64_t id = 0;
  REQUIRE(bs_feature_add(d, type, p.dump().c_str(), &id) == BS_OK);
  return id;
}
json feature(bs_doc* d, int64_t id) {
  char* p;
  REQUIRE(bs_doc_timeline_json(d, &p) == BS_OK);
  json t = take(p);
  for (auto& f : t["features"])
    if (f["id"] == id) return f;
  return nullptr;
}
json lights(bs_doc* d) {
  bs_scene* s = bs_scene_acquire(d);
  char* p;
  REQUIRE(bs_scene_lights_json(s, &p) == BS_OK);
  bs_scene_release(s);
  return take(p);
}
int64_t box(bs_doc* d, double x, double y, const char* plane, const char* w, const char* l, const char* h) {
  return add(d, "primitive", {{"shape", "box"}, {"plane", plane}, {"position", {x, y}}, {"centered", true},
                              {"width", w}, {"length", l}, {"height", h}});
}

struct Shadow {
  bs_shadow* s = nullptr;
  bs_shadow_info i{};
  Shadow(bs_doc* d, const json& q) {
    bs_scene* sc = bs_scene_acquire(d);
    int32_t r = bs_shadow_compute(sc, q.dump().c_str(), &s);
    bs_scene_release(sc);
    INFO(bs_last_error_message());
    REQUIRE(r == BS_OK);
    REQUIRE(bs_shadow_get(s, &i) == BS_OK);
  }
  ~Shadow() { bs_shadow_free(s); }
  int at(double u, double v) const {
    int x = (int)((u - i.rect[0]) / (i.rect[2] - i.rect[0]) * i.w), y = (int)((v - i.rect[1]) / (i.rect[3] - i.rect[1]) * i.h);
    REQUIRE((x >= 0 && x < i.w && y >= 0 && y < i.h));
    return y * i.w + x;
  }
  double lux(double u, double v) const { return i.lux[at(u, v)]; }
  double open(double u, double v) const { return i.open_lux[at(u, v)]; }
  double shade(double u, double v) const { return 1 - lux(u, v) / open(u, v); }
  json outline() const { return json::parse(i.outline_json); }
};
double polyArea(const json& p) {
  double a = 0;
  for (size_t i = 0; i < p.size(); ++i) {
    auto &u = p[i], &v = p[(i + 1) % p.size()];
    a += u[0].get<double>() * v[1].get<double>() - v[0].get<double>() * u[1].get<double>();
  }
  return a / 2;
}
json pointLight(const char* h = "100 mm") {
  return {{"height", h}, {"diameter", "0 mm"}, {"lumens", "10"}, {"beam", "120 deg"}};
}
}  // namespace

TEST_CASE("light: a feature with parameters, not a body") {
  bs_doc* d = bs_doc_new(nullptr);
  int64_t p;
  REQUIRE(bs_param_add(d, "high", "80 mm", "", &p) == BS_OK);
  int64_t l = add(d, "light", {{"height", "high + 20 mm"}, {"x", "5 mm"}, {"diameter", "3 mm"}});
  settle(d);
  CHECK(feature(d, l)["status"] == "ok");
  json j = lights(d);
  REQUIRE(j.size() == 1);
  CHECK(j[0]["id"] == l);
  CHECK(j[0]["position"][0].get<double>() == doctest::Approx(5));
  CHECK(j[0]["position"][2].get<double>() == doctest::Approx(100));
  CHECK(j[0]["direction"][2].get<double>() == doctest::Approx(-1));
  CHECK(j[0]["radius"].get<double>() == doctest::Approx(1.5));
  REQUIRE(bs_param_set_expr(d, p, "30 mm") == BS_OK);
  settle(d);
  CHECK(lights(d)[0]["position"][2].get<double>() == doctest::Approx(50));
  bs_scene* s = bs_scene_acquire(d);
  CHECK(bs_scene_body_count(s) == 0);
  bs_scene_release(s);
  // Tilted by 90 degrees it shines along the plane.
  REQUIRE(bs_feature_update(d, l, R"({"tilt":"90 deg"})") == BS_OK);
  settle(d);
  CHECK(std::abs(lights(d)[0]["direction"][2].get<double>()) < 1e-9);
  REQUIRE(bs_feature_set_visible(d, l, 0) == BS_OK);
  settle(d);
  CHECK(lights(d).empty());
  REQUIRE(bs_doc_undo(d) == BS_OK);
  settle(d);
  CHECK(lights(d).size() == 1);
  // Bad values are reported on the feature.
  REQUIRE(bs_feature_update(d, l, R"({"beam":"0 deg"})") == BS_OK);
  settle(d);
  CHECK(feature(d, l)["status"] == "error");
  CHECK(lights(d).empty());
  bs_doc_close(d);
}

TEST_CASE("light: illuminance follows the photometric laws") {
  bs_doc* d = bs_doc_new(nullptr);
  add(d, "light", pointLight("1000 mm"));
  settle(d);
  // 120 degrees = Lambert: I0 = flux / pi, E = I0 / r^2 straight below at 1 m.
  Shadow s(d, {{"rect", {-1500, -1500, 1500, 1500}}, {"pixels", 301}});
  CHECK(s.lux(0, 0) == doctest::Approx(10 / 3.14159265).epsilon(0.001));
  // 45 degrees off: cos (emitter) * cos (screen) / 2 (distance).
  CHECK(s.lux(1000, 0) == doctest::Approx(10 / 3.14159265 / 4).epsilon(0.01));
  bs_doc_close(d);
}

TEST_CASE("light: all light of a source arrives") {
  // The flux through a large screen close to the source, for every shape of emitter.
  for (json p : {json{{"shape", "disc"}, {"diameter", "3 mm"}, {"beam", "30 deg"}},
                 json{{"shape", "disc"}, {"diameter", "0 mm"}, {"beam", "120 deg"}},
                 json{{"shape", "rect"}, {"width", "5 mm"}, {"length", "2 mm"}, {"beam", "120 deg"}},
                 json{{"shape", "sphere"}, {"diameter", "4 mm"}}, json{{"shape", "disc"}, {"beam", "360 deg"}}}) {
    CAPTURE(p.dump());
    bool half = p["shape"] == "sphere" || p.value("beam", "") == "360 deg";  // the other half goes up
    bs_doc* d = bs_doc_new(nullptr);
    p["height"] = "20 mm";
    p["lumens"] = "100";
    add(d, "light", p);
    settle(d);
    Shadow s(d, {{"rect", {-600, -600, 600, 600}}, {"pixels", 1200}});
    double sum = 0;
    for (int i = 0; i < s.i.w * s.i.h; ++i) sum += s.i.lux[i];
    sum *= 1e-6;  // 1 mm^2 pixels
    CHECK(sum == doctest::Approx(half ? 50 : 100).epsilon(0.04));
    bs_doc_close(d);
  }
}

TEST_CASE("shadow: exact size, outline, holes, soft edge") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  // A thin 20 x 20 plate with its top 50 mm above the screen, the light at 100: shadow 40 x 40.
  int64_t pl = add(d, "plane", {{"refs", {"origin/xy"}}, {"offset", "49 mm"}});
  int64_t plate = box(d, 0, 0, ("feature:" + std::to_string(pl)).c_str(), "20 mm", "20 mm", "1 mm");
  int64_t l = add(d, "light", pointLight());
  settle(d);
  REQUIRE(feature(d, plate)["status"] == "ok");
  Shadow s(d, {{"rect", {-50, -50, 50, 50}}, {"pixels", 1000}, {"outline_pixels", 2000}});
  CHECK(s.shade(0, 0) == doctest::Approx(1));
  CHECK(s.shade(19.9, 19.9) == doctest::Approx(1));
  CHECK(s.shade(20.15, 0) == doctest::Approx(0));
  int dark = 0;
  for (int i = 0; i < s.i.w * s.i.h; ++i) dark += s.i.lux[i] == 0;
  CHECK(dark * 0.01 == doctest::Approx(1600).epsilon(0.002));
  json o = s.outline()[0];
  CHECK(o["light"] == l);
  REQUIRE(o["regions"].size() == 1);
  CHECK(o["regions"][0]["holes"].empty());
  CHECK(polyArea(o["regions"][0]["outer"]) == doctest::Approx(1600).epsilon(0.003));
  for (auto& p : o["regions"][0]["outer"])
    CHECK(std::max(std::abs(p[0].get<double>()), std::abs(p[1].get<double>())) <= 20 + o["tolerance"].get<double>());

  // A hole in the plate is a hole in the shadow.
  int64_t in = box(d, 0, 0, ("feature:" + std::to_string(pl)).c_str(), "8 mm", "8 mm", "1 mm");
  add(d, "boolean", {{"target", "body:" + std::to_string(plate)}, {"tools", {"body:" + std::to_string(in)}}, {"operation", "cut"}});
  settle(d);
  Shadow h(d, {{"rect", {-50, -50, 50, 50}}, {"pixels", 0}, {"outline_pixels", 2000}});
  CHECK(h.i.lux == nullptr);
  o = h.outline()[0];
  REQUIRE(o["regions"].size() == 1);
  REQUIRE(o["regions"][0]["holes"].size() == 1);
  // Through a 1 mm thick plate the lower edge of the hole, 49 mm up, is the narrow one.
  double side = 8 * 100.0 / 51;
  CHECK(std::abs(polyArea(o["regions"][0]["holes"][0])) == doctest::Approx(side * side).epsilon(0.01));

  // A 10 mm source: penumbra 10 mm wide around the edge at 20 mm.
  REQUIRE(bs_feature_update(d, l, R"({"shape":"rect","width":"10 mm","length":"10 mm"})") == BS_OK);
  settle(d);
  Shadow p(d, {{"rect", {-50, -50, 50, 50}}, {"pixels", 500}, {"samples", 400}});
  CHECK(p.shade(14, 0) > 0.98);
  CHECK(p.shade(20, 0) == doctest::Approx(0.5).epsilon(0.1));
  CHECK(p.shade(26, 0) < 0.01);
  bs_doc_close(d);
}

TEST_CASE("shadow: bodies on the screen, level with the light and above it") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  // Stands on the screen and is taller than the light.
  box(d, 30, 0, "origin/xy", "10 mm", "10 mm", "200 mm");
  add(d, "light", pointLight());
  settle(d);
  Shadow s(d, {{"rect", {-100, -100, 300, 100}}, {"pixels", 800}});
  CHECK(s.shade(0, 0) == 0);
  CHECK(s.shade(-50, 0) == 0);
  CHECK(s.shade(30, 0) == 1);   // under the box
  CHECK(s.shade(290, 0) == 1);  // the shadow never ends
  CHECK(s.shade(290, 90) == 0);
  // The automatic size stays finite.
  Shadow a(d, {{"pixels", 64}});
  CHECK(a.i.rect[2] - a.i.rect[0] < 1300);
  bs_doc_close(d);
}

TEST_CASE("light: a body turned into a source") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t pl = add(d, "plane", {{"refs", {"origin/xy"}}, {"offset", "95 mm"}});
  std::string up = "feature:" + std::to_string(pl);
  int64_t glow = box(d, 0, 0, up.c_str(), "10 mm", "10 mm", "10 mm");
  int64_t l = add(d, "light", {{"kind", "object"}, {"body", "body:" + std::to_string(glow)}, {"lumens", "60"}});
  settle(d);
  REQUIRE(feature(d, l)["status"] == "ok");
  json j = lights(d)[0];
  CHECK(j["shape"] == "body");
  CHECK(j["position"][2].get<double>() == doctest::Approx(100));
  Shadow s(d, {{"rect", {-200, -200, 200, 200}}, {"pixels", 200}, {"samples", 300}});
  CHECK(s.shade(0, 0) == 0);  // does not shadow itself
  // One face of six looks down: 10 lm Lambert from 95 mm.
  CHECK(s.lux(0, 0) == doctest::Approx(10 / 3.14159265 / 0.095 / 0.095).epsilon(0.05));

  // Not printed: with nothing else there is nothing to export.
  auto path = (std::filesystem::temp_directory_path() / "bs_light.stl").string();
  int64_t job;
  CHECK(bs_export_stl(d, path.c_str(), nullptr, 0, nullptr, &job) == BS_ERR_NOT_FOUND);
  REQUIRE(bs_feature_delete(d, l) == BS_OK);
  settle(d);
  CHECK(bs_export_stl(d, path.c_str(), nullptr, 0, nullptr, &job) == BS_OK);
  bs_doc_close(d);
}

TEST_CASE("light: saved, reopened with the geometry cache, later features kept") {
  if (!bs_has_3d()) return;
  auto path = (std::filesystem::temp_directory_path() / "bs_light.bsk").string();
  bs_doc* d = bs_doc_new(nullptr);
  add(d, "light", {{"kind", "candle"}, {"shape", "cylinder"}, {"diameter", "6 mm"}, {"length", "12 mm"}, {"height", "0 mm"},
                   {"beam", "360 deg"}, {"holder_diameter", "38 mm"}, {"holder_height", "18 mm"}});
  box(d, 60, 0, "origin/xy", "10 mm", "10 mm", "30 mm");
  settle(d);
  json was = lights(d);
  CHECK(was[0]["position"][2].get<double>() == doctest::Approx(24));
  // The cup shades the table around the candle; the box throws a long shadow.
  Shadow s(d, {{"rect", {-200, -200, 200, 200}}, {"pixels", 400}, {"samples", 200}});
  CHECK(s.shade(-22, 0) == 1);
  // The rim hides the lowest 2.6 mm of the 12 mm flame from there.
  CHECK(s.shade(-150, 0) == doctest::Approx(2.6 / 12).epsilon(0.2));
  CHECK(s.shade(120, 0) > 0.9);
  REQUIRE(bs_doc_save(d, path.c_str()) == BS_OK);
  bs_doc_close(d);
  uint32_t flags;
  REQUIRE(bs_doc_open(path.c_str(), &d, &flags) == BS_OK);
  settle(d);
  CHECK((flags & BS_OPEN_CACHE_USED) != 0);
  CHECK(lights(d) == was);
  bs_doc_close(d);
}

TEST_CASE("tracer: lit view, shadow, cancelling") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t pl = add(d, "plane", {{"refs", {"origin/xy"}}, {"offset", "49 mm"}});
  box(d, 0, 0, ("feature:" + std::to_string(pl)).c_str(), "20 mm", "20 mm", "1 mm");
  json p = pointLight();
  p["color"] = "#FFFFFF";
  add(d, "light", p);
  settle(d);
  bs_scene* sc = bs_scene_acquire(d);
  bs_light_tracer* t = bs_light_tracer_new(sc);
  bs_scene_release(sc);
  // From above, 2 px per mm, the origin in the middle of 200 x 200.
  bs_gpu_view v{};
  const float m[12] = {2, 0, 0, 100, 0, -2, 0, 100, 0, 0, 1, 0};
  std::copy(m, m + 12, v.m);
  v.width = v.height = 200;
  struct Done {
    std::atomic<int> n{0};
    std::atomic<int> status[8];
  } done;
  auto cb = [](void* u, int64_t token, int32_t st) {
    auto* x = (Done*)u;
    x->status[token] = st;
    ++x->n;
  };
  std::vector<uint8_t> a(200 * 200 * 4), b(a.size());
  REQUIRE(bs_light_tracer_start(t, &v, 200, 200, 1, a.data(), cb, &done, 0) == BS_OK);
  REQUIRE(bs_light_tracer_start(t, &v, 200, 200, 1, b.data(), cb, &done, 1) == BS_OK);
  for (int i = 0; i < 4000 && done.n < 2; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  REQUIRE(done.n == 2);
  CHECK(done.status[1] == BS_OK);
  auto at = [&](double x, double y) {
    const uint8_t* q = &b[((int)(100 - 2 * y) * 200 + (int)(100 + 2 * x)) * 4];
    CHECK(q[3] == 255);
    return (int)q[0];
  };
  CHECK(at(30, 0) > 200);                    // lit table
  CHECK(at(15, 0) < 100);                    // shadow beside the plate
  CHECK(at(5, 5) > 200);                     // lit top of the plate
  // Freed with work pending: the callback still comes.
  REQUIRE(bs_light_tracer_start(t, &v, 200, 200, 1, a.data(), cb, &done, 2) == BS_OK);
  bs_light_tracer_free(t);
  CHECK(done.n == 3);
  bs_doc_close(d);
}

TEST_CASE("tracer: light let out by a lampshade is not lost") {
  if (!bs_has_3d()) return;
  // A lamp 100 mm over the table and a plate close under it: the hot middle is
  // shut off, only the weak light far away gets past.
  auto table = [](bool shade) {
    bs_doc* d = bs_doc_new(nullptr);
    if (shade) {
      int64_t pl = add(d, "plane", {{"refs", {"origin/xy"}}, {"offset", "92 mm"}});
      box(d, 0, 0, ("feature:" + std::to_string(pl)).c_str(), "20 mm", "20 mm", "1 mm");
    }
    json p = pointLight();
    p["color"] = "#FFFFFF";
    p["screen_size"] = "400 mm";
    add(d, "light", p);
    settle(d);
    bs_scene* sc = bs_scene_acquire(d);
    bs_light_tracer* t = bs_light_tracer_new(sc);
    bs_scene_release(sc);
    bs_gpu_view v{};
    const float m[12] = {0.5, 0, 0, 100, 0, -0.5, 0, 100, 0, 0, 1, 0};
    std::copy(m, m + 12, v.m);
    v.width = v.height = 200;
    std::atomic<int> done{0};
    std::vector<uint8_t> a(200 * 200 * 4);
    auto cb = [](void* u, int64_t, int32_t st) { *(std::atomic<int>*)u = st == BS_OK ? 1 : -1; };
    REQUIRE(bs_light_tracer_start(t, &v, 200, 200, 0, a.data(), cb, &done, 0) == BS_OK);
    for (int i = 0; i < 4000 && !done; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
    REQUIRE(done == 1);
    bs_light_tracer_free(t);
    bs_doc_close(d);
    return (int)a[(100 * 200 + 185) * 4];  // 170 mm from the middle
  };
  int bare = table(false), shaded = table(true);
  MESSAGE(bare << " -> " << shaded);
  CHECK(shaded > bare + 30);
}
