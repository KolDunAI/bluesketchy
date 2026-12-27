// Painting rules and the coloured 3MF (API 0.30), through the C ABI.
#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <map>
#include <string>
#include <thread>
#include <vector>

#include "bluesketch.h"
#include "doctest/doctest.h"
#include "miniz.h"
#include "util/json.h"

using bs::json;

namespace {
constexpr uint32_t kSilver = 0xC0C0C0FF, kBlack = 0x111111FF, kWhite = 0xFFFFFFFF;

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
int64_t block(bs_doc* d, double x1, double y1, double x2, double y2, const char* h, const char* op, double r = 0) {
  int64_t s = add(d, "sketch", {{"plane", "origin/xy"}});
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, s, &sk) == BS_OK);
  int64_t id[4];
  if (r > 0) REQUIRE(bs_sk_add_circle(sk, x1, y1, r, id) == BS_OK);
  else REQUIRE(bs_sk_add_rect(sk, x1, y1, x2, y2, id) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, s, &pj) == BS_OK);
  return add(d, "extrude", {{"profiles", json::array({take(pj)[0]["id"]})}, {"distance", h}, {"operation", op}});
}
// 30 x 20 x 10 plate with a round hole and a 10 x 10 boss up to z = 14.
struct Part {
  bs_doc* d = bs_doc_new(nullptr);
  int64_t plate, boss, param = 0;
  Part() {
    REQUIRE(bs_param_add(d, "lay", "4 mm", "", &param) == BS_OK);
    plate = block(d, 0, 0, 30, 20, "10 mm", "new");
    boss = block(d, 15, 5, 25, 15, "14 mm", "join");
    block(d, 8, 10, 0, 0, "20 mm", "cut", 3);
    settle(d);
  }
  ~Part() { bs_doc_close(d); }
};
int32_t setPaint(bs_doc* d, const json& r) {
  int32_t s = bs_doc_paint_set_json(d, r.dump().c_str());
  settle(d);
  return s;
}
json rules(bs_doc* d) {
  char* p;
  REQUIRE(bs_doc_paint_json(d, &p) == BS_OK);
  return take(p);
}
// Area painted with each colour, and its height range.
struct Look {
  double area = 0, z0 = 1e9, z1 = -1e9;
};
std::map<uint32_t, Look> look(bs_doc* d) {
  std::map<uint32_t, Look> out;
  bs_scene* s = bs_scene_acquire(d);
  for (int b = 0; b < bs_scene_body_count(s); ++b) {
    bs_body_mesh m{};
    REQUIRE(bs_scene_body(s, b, &m) == BS_OK);
    const uint32_t* c = bs_scene_body_tri_colors(s, b);
    for (int t = 0; t < m.n_triangles; ++t) {
      const float* p[3];
      for (int k = 0; k < 3; ++k) p[k] = m.positions + m.indices[t * 3 + k] * 3;
      double u[3], v[3];
      for (int k = 0; k < 3; ++k) u[k] = p[1][k] - p[0][k], v[k] = p[2][k] - p[0][k];
      double n[3] = {u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]};
      Look& l = out[c ? c[t] : 0];
      l.area += std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]) / 2;
      for (auto* q : p) l.z0 = std::min(l.z0, (double)q[2]), l.z1 = std::max(l.z1, (double)q[2]);
    }
  }
  bs_scene_release(s);
  return out;
}
double total(const std::map<uint32_t, Look>& l) {
  double a = 0;
  for (auto& [c, x] : l) a += x.area;
  return a;
}

std::atomic<int> gDone{0}, gStatus{0};
void onEv(void*, int32_t ev, int64_t, int64_t, int64_t b) {
  if (ev == BS_EV_JOB_DONE) gStatus = (int)b, ++gDone;
}
struct Solid {
  std::string color;
  double volume = 0, z0 = 1e9, z1 = -1e9;
  int open = 0, painted = 0, tris = 0;
};
std::string attr(const std::string& s, size_t at, const char* name) {
  size_t end = s.find('>', at), p = s.find(std::string(" ") + name + "=\"", at);
  if (p == std::string::npos || p > end) return "";
  p = s.find('"', p) + 1;
  return s.substr(p, s.find('"', p) - p);
}
std::vector<Solid> export3mf(bs_doc* d, const std::string& path, std::string* config = nullptr) {
  bs_set_event_callback(onEv, nullptr);
  gDone = 0;
  int64_t job;
  REQUIRE(bs_export_3mf(d, path.c_str(), nullptr, 0, nullptr, &job) == BS_OK);
  for (int i = 0; i < 12000 && !gDone; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  bs_set_event_callback(nullptr, nullptr);
  REQUIRE(gDone == 1);
  REQUIRE(gStatus == BS_OK);
  mz_zip_archive z{};
  REQUIRE(mz_zip_reader_init_file(&z, path.c_str(), 0));
  auto read = [&](const char* n) {
    size_t sz = 0;
    void* p = mz_zip_reader_extract_file_to_heap(&z, n, &sz, 0);
    REQUIRE(p);
    std::string s((char*)p, sz);
    mz_free(p);
    return s;
  };
  std::string m = read("3D/3dmodel.model");
  if (config) *config = read("Metadata/model_settings.config");
  CHECK(!read("[Content_Types].xml").empty());
  mz_zip_reader_end(&z);
  std::vector<std::string> base;
  for (size_t p = 0; (p = m.find("<base ", p)) != std::string::npos; ++p) base.push_back(attr(m, p, "displaycolor"));
  std::vector<Solid> out;
  for (size_t p = 0; (p = m.find("<object ", p)) != std::string::npos; ++p) {
    size_t end = m.find("</object>", p);
    if (m.find("<mesh>", p) > end) continue;
    Solid s;
    s.color = base[std::stoi(attr(m, p, "pindex"))];
    std::vector<std::array<double, 3>> v;
    for (size_t q = p; (q = m.find("<vertex ", q)) < end; ++q) {
      v.push_back({std::stod(attr(m, q, "x")), std::stod(attr(m, q, "y")), std::stod(attr(m, q, "z"))});
      s.z0 = std::min(s.z0, v.back()[2]);
      s.z1 = std::max(s.z1, v.back()[2]);
    }
    std::map<std::pair<int, int>, int> e;
    for (size_t q = p; (q = m.find("<triangle ", q)) < end; ++q) {
      int t[3] = {std::stoi(attr(m, q, "v1")), std::stoi(attr(m, q, "v2")), std::stoi(attr(m, q, "v3"))};
      auto &a = v[t[0]], &b = v[t[1]], &c = v[t[2]];
      s.volume += (a[0] * (b[1] * c[2] - b[2] * c[1]) + a[1] * (b[2] * c[0] - b[0] * c[2]) + a[2] * (b[0] * c[1] - b[1] * c[0])) / 6;
      for (int k = 0; k < 3; ++k) ++e[{t[k], t[(k + 1) % 3]}], --e[{t[(k + 1) % 3], t[k]}];
      if (!attr(m, q, "paint_color").empty()) ++s.painted;
      ++s.tris;
    }
    for (auto& [k, n] : e) s.open += n != 0;
    out.push_back(s);
  }
  return out;
}
std::string tmp(const char* n) { return (std::filesystem::temp_directory_path() / n).string(); }
}  // namespace

TEST_CASE("paint: body, feature, face, height; later rules win") {
  if (!bs_has_3d()) return;
  Part p;
  const std::string body = "body:" + std::to_string(p.plate);
  auto l = look(p.d);
  REQUIRE(l.size() == 1);
  const double all = l[0].area;

  REQUIRE(setPaint(p.d, {{{"kind", "body"}, {"ref", body}, {"color", "#ffffff"}},
                         {{"kind", "feature"}, {"feature", p.boss}, {"color", "#C0C0C0"}}}) == BS_OK);
  l = look(p.d);
  CHECK(l.count(0) == 0);
  CHECK(total(l) == doctest::Approx(all).epsilon(1e-5));
  CHECK(l[kSilver].area == doctest::Approx(4 * 10 * 4 + 100).epsilon(1e-4));  // boss walls above the plate and its top
  json r = rules(p.d);
  CHECK(r[0]["color"] == "#FFFFFF");
  CHECK(r[0]["used"] == true);

  // One face, then the height over everything
  std::string top;
  bs_scene* s = bs_scene_acquire(p.d);
  bs_body_mesh m{};
  bs_scene_body(s, 0, &m);
  for (int t = 0; t < m.n_triangles; ++t) {
    bool flat = true;
    for (int k = 0; k < 3; ++k) flat &= std::abs(m.positions[m.indices[t * 3 + k] * 3 + 2] - 14) < 1e-6;
    if (flat) top = bs_scene_face_ref(s, 0, m.tri_face[t]);
  }
  bs_scene_release(s);
  REQUIRE(!top.empty());
  REQUIRE(setPaint(p.d, {{{"kind", "face"}, {"ref", top}, {"color", "#111111"}}}) == BS_OK);
  l = look(p.d);
  CHECK(l[kBlack].area == doctest::Approx(100).epsilon(1e-6));
  CHECK(l[0].area == doctest::Approx(all - 100).epsilon(1e-5));

  REQUIRE(setPaint(p.d, {{{"kind", "face"}, {"ref", top}, {"color", "#111111"}},
                         {{"kind", "height"}, {"from", "lay"}, {"to", nullptr}, {"color", "#C0C0C0"}},
                         {{"kind", "height"}, {"from", "10"}, {"to", nullptr}, {"color", nullptr}}}) == BS_OK);
  l = look(p.d);
  CHECK(l.count(kBlack) == 0);
  CHECK(l[kSilver].z0 == doctest::Approx(4));
  CHECK(l[kSilver].z1 == doctest::Approx(10));
  CHECK(total(l) == doctest::Approx(all).epsilon(1e-5));
  // walls 4..10 and the plate's top (a flat top belongs to the layer under it)
  const double pi = 3.14159265358979;
  CHECK(l[kSilver].area == doctest::Approx(6 * (100 + 6 * pi) + 600 - 100 - 9 * pi).epsilon(2e-3));

  // Cleared: no colours at all
  REQUIRE(setPaint(p.d, json::array()) == BS_OK);
  s = bs_scene_acquire(p.d);
  CHECK(bs_scene_body_tri_colors(s, 0) == nullptr);
  bs_scene_release(s);
}

TEST_CASE("paint: parameters, undo, file, bad rules") {
  if (!bs_has_3d()) return;
  Part p;
  const json low = {{{"kind", "height"}, {"from", nullptr}, {"to", "lay*2"}, {"color", "#111111"}}};
  REQUIRE(setPaint(p.d, low) == BS_OK);
  CHECK(look(p.d)[kBlack].z1 == doctest::Approx(8));
  REQUIRE(bs_param_set_expr(p.d, p.param, "3 mm") == BS_OK);
  settle(p.d);
  CHECK(look(p.d)[kBlack].z1 == doctest::Approx(6));
  CHECK(rules(p.d)[0]["to_value"].get<double>() == doctest::Approx(6));
  REQUIRE(bs_param_rename(p.d, p.param, "layer_h") == BS_OK);
  CHECK(rules(p.d)[0]["to"] == "layer_h*2");

  // Undo of the rename brings the old text back; save and load keep the paint
  REQUIRE(bs_doc_undo(p.d) == BS_OK);
  CHECK(rules(p.d)[0]["to"] == "lay*2");
  const std::string f = tmp("bs_paint_test.bsk");
  REQUIRE(bs_doc_save(p.d, f.c_str()) == BS_OK);
  bs_doc* q;
  uint32_t flags;
  REQUIRE(bs_doc_open(f.c_str(), &q, &flags) == BS_OK);
  settle(q);
  CHECK(look(q)[kBlack].z1 == doctest::Approx(6));
  bs_doc_close(q);
  std::filesystem::remove(f);

  // A deleted parameter leaves the painted height where it was
  REQUIRE(bs_param_delete(p.d, p.param, 1) == BS_OK);
  settle(p.d);
  CHECK(look(p.d)[kBlack].z1 == doctest::Approx(6));
  REQUIRE(bs_doc_undo(p.d) == BS_OK);

  // One edit is one undo step
  REQUIRE(setPaint(p.d, json::array()) == BS_OK);
  CHECK(look(p.d).count(kBlack) == 0);
  REQUIRE(bs_doc_undo(p.d) == BS_OK);
  settle(p.d);
  CHECK(look(p.d)[kBlack].z1 == doctest::Approx(6));

  for (json bad : {json{{"kind", "glitter"}, {"color", "#111111"}}, json{{"kind", "all"}, {"color", "red"}},
                   json{{"kind", "face"}, {"ref", "body:1"}}, json{{"kind", "body"}, {"ref", "face:1/a"}},
                   json{{"kind", "height"}}, json{{"kind", "height"}, {"from", "5"}, {"to", "5"}},
                   json{{"kind", "height"}, {"to", "nope + 1"}}, json{{"kind", "feature"}}})
    CHECK(bs_doc_paint_set_json(p.d, json::array({bad}).dump().c_str()) != BS_OK);
  CHECK(rules(p.d).size() == 1);
  // Not there (any more): kept, reported as unused
  REQUIRE(setPaint(p.d, {{{"kind", "feature"}, {"feature", 9999}, {"color", "#111111"}}}) == BS_OK);
  CHECK(rules(p.d)[0]["used"] == false);
}

// Reference of the face / vertex at a height.
std::string flatFace(bs_doc* d, double z) {
  std::string r;
  bs_scene* s = bs_scene_acquire(d);
  bs_body_mesh m{};
  REQUIRE(bs_scene_body(s, 0, &m) == BS_OK);
  for (int f = 0; f < m.n_faces; ++f) {
    char* p;
    REQUIRE(bs_scene_face_info_json(s, 0, f, &p) == BS_OK);
    json i = take(p);
    if (i["planar"] == true && std::fabs(std::fabs(i["normal"][2].get<double>()) - 1) < 1e-9 &&
        std::fabs(i["origin"][2].get<double>() - z) < 1e-9)
      r = bs_scene_face_ref(s, 0, f);
  }
  bs_scene_release(s);
  REQUIRE(!r.empty());
  return r;
}
std::string vertexAt(bs_doc* d, double z) {
  char* p;
  REQUIRE(bs_doc_body_vertices_json(d, 0, &p) == BS_OK);
  for (auto& v : take(p))
    if (std::fabs(v["p"][2].get<double>() - z) < 1e-6) return v["ref"];
  FAIL("no vertex");
  return "";
}

TEST_CASE("paint: from one thing to another or by a distance") {
  if (!bs_has_3d()) return;
  Part t;
  bs_doc* d = t.d;
  const std::string low = flatFace(d, 0), mid = flatFace(d, 10), top = flatFace(d, 14), pt = vertexAt(d, 14);
  const std::string body = "body:" + std::to_string(t.plate);
  auto span = [&](json r) {
    r["kind"] = "height";
    r["color"] = "#111111";
    const int32_t s = setPaint(d, json::array({r}));
    REQUIRE_MESSAGE(s == BS_OK, bs_last_error_message());
    json x = rules(d)[0];
    return x.contains("error") ? std::make_pair(-1.0, -1.0)
                               : std::make_pair(x["from_value"].is_null() ? -99 : x["from_value"].get<double>(),
                                                x["to_value"].is_null() ? 99 : x["to_value"].get<double>());
  };
  using P = std::pair<double, double>;
  CHECK(span({{"from_ref", mid}, {"to_ref", top}}) == P(10, 14));
  CHECK(look(d)[kBlack].z0 == doctest::Approx(10));
  CHECK(span({{"from_ref", pt}, {"to_ref", mid}}) == P(10, 14));  // upside down
  CHECK(span({{"from_ref", mid}, {"from", "lay/2"}, {"to_ref", top}, {"to", "-1"}}) == P(12, 13));
  CHECK(span({{"from_ref", mid}, {"distance", "lay"}}) == P(10, 14));
  CHECK(span({{"from_ref", mid}, {"distance", "-3"}}) == P(7, 10));
  CHECK(span({{"from", "2"}, {"distance", "3"}}) == P(2, 5));
  CHECK(span({{"from_ref", body}, {"to_ref", mid}}) == P(0, 10));
  CHECK(span({{"from_ref", body}, {"from_side", "top"}, {"to_ref", mid}}) == P(10, 14));
  CHECK(span({{"from_ref", mid}}) == P(10, 99));
  CHECK(span({{"from_ref", low}, {"to_ref", "origin/xy"}}) == P(-1, -1));  // same height
  CHECK(rules(d)[0]["used"] == false);

  // follows the model and the parameters
  CHECK(span({{"from_ref", mid}, {"to_ref", pt}}) == P(10, 14));
  char* p;
  REQUIRE(bs_feature_get_json(d, t.boss, &p) == BS_OK);
  json f = take(p)["params"];
  REQUIRE(bs_feature_update(d, t.boss, json{{"distance", "17 mm"}}.dump().c_str()) == BS_OK);
  settle(d);
  CHECK(rules(d)[0]["to_value"] == 17);
  CHECK(look(d)[kBlack].z1 == doctest::Approx(17));
  CHECK(span({{"from_ref", mid}, {"distance", "lay"}}) == P(10, 14));
  REQUIRE(bs_param_rename(d, t.param, "coat") == BS_OK);
  CHECK(rules(d)[0]["distance"] == "coat");
  // and survives saving
  const auto file = (std::filesystem::temp_directory_path() / "bs_paint_ref.bsk").string();
  CHECK(span({{"from_ref", mid}, {"to_ref", pt}}) == P(10, 17));
  REQUIRE(bs_doc_save(d, file.c_str()) == BS_OK);
  bs_doc* e;
  uint32_t flags;
  REQUIRE(bs_doc_open(file.c_str(), &e, &flags) == BS_OK);
  settle(e);
  CHECK(rules(e)[0]["to_value"] == 17);
  bs_doc_close(e);
  std::filesystem::remove(file);
  // gone from the model: kept, but says so
  CHECK(span({{"from_ref", "face:" + std::to_string(t.plate) + "/f999.end"}, {"distance", "1"}}) == P(-1, -1));

  auto bad = [&](json r) {
    r["kind"] = "height";
    CHECK(bs_doc_paint_set_json(d, json::array({r}).dump().c_str()) == BS_ERR_INVALID_ARG);
  };
  bad({{"distance", "3"}});
  bad({{"from", "1"}, {"to", "2"}, {"distance", "3"}});
  bad({{"from", "1"}, {"distance", "0"}});
  bad({{"from_ref", "sketch:1/2"}});

  double x = 0;
  REQUIRE(bs_doc_distance(d, low.c_str(), mid.c_str(), &x) == BS_OK);
  CHECK(x == doctest::Approx(10));
  REQUIRE(bs_doc_distance(d, vertexAt(d, 17).c_str(), low.c_str(), &x) == BS_OK);
  CHECK(x == doctest::Approx(17));
  REQUIRE(bs_doc_distance(d, body.c_str(), pt.c_str(), &x) == BS_OK);
  CHECK(x == doctest::Approx(0));
  CHECK(bs_doc_distance(d, "face:1/zz", low.c_str(), &x) != BS_OK);
  CHECK(bs_doc_distance(d, "origin", low.c_str(), &x) == BS_ERR_INVALID_ARG);
}

TEST_CASE("paint: 3MF solids are closed and add up") {
  if (!bs_has_3d()) return;
  Part p;
  const std::string f = tmp("bs_paint_test.3mf");
  auto s = export3mf(p.d, f);
  REQUIRE(s.size() == 1);
  const double vol = s[0].volume;
  CHECK(vol == doctest::Approx(6000 - 90 * 3.14159265 + 400).epsilon(2e-3));
  CHECK(s[0].open == 0);

  // Three layers of colour
  REQUIRE(setPaint(p.d, {{{"kind", "all"}, {"color", "#FFFFFF"}},
                         {{"kind", "height"}, {"from", "lay"}, {"to", "10"}, {"color", "#111111"}},
                         {{"kind", "height"}, {"from", "10"}, {"to", nullptr}, {"color", "#C0C0C0"}}}) == BS_OK);
  std::string cfg;
  s = export3mf(p.d, f, &cfg);
  REQUIRE(s.size() == 3);
  CHECK(s[0].color == "#FFFFFFFF");
  CHECK(s[1].color == "#111111FF");
  CHECK(s[2].color == "#C0C0C0FF");
  double sum = 0;
  for (auto& x : s) {
    CHECK(x.open == 0);
    CHECK(x.painted == 0);
    sum += x.volume;
  }
  CHECK(sum == doctest::Approx(vol).epsilon(1e-6));
  CHECK(s[2].volume == doctest::Approx(400).epsilon(1e-6));
  CHECK(s[1].z0 == doctest::Approx(4));
  CHECK(s[1].z1 == doctest::Approx(10));
  CHECK(cfg.find("key=\"extruder\" value=\"3\"") != std::string::npos);

  // A painted feature on top: triangles, the solids stay the same
  REQUIRE(setPaint(p.d, {{{"kind", "height"}, {"from", nullptr}, {"to", "lay"}, {"color", "#FFFFFF"}},
                         {{"kind", "feature"}, {"feature", p.boss}, {"color", "#C0C0C0"}}}) == BS_OK);
  s = export3mf(p.d, f);
  REQUIRE(s.size() == 2);
  CHECK(s[0].painted == 0);
  CHECK(s[1].painted > 0);
  CHECK(s[1].painted < s[1].tris);
  CHECK(s[0].open + s[1].open == 0);
  std::filesystem::remove(f);
}

// A real model: BS_PAINT_MODEL=<file.bsk>, BS_PAINT_OUT=<file.3mf>.
TEST_CASE("paint: real model by height") {
  const char* path = std::getenv("BS_PAINT_MODEL");
  const char* out = std::getenv("BS_PAINT_OUT");
  if (!bs_has_3d() || !path || !out) return;
  bs_doc* d;
  uint32_t flags;
  REQUIRE(bs_doc_open(path, &d, &flags) == BS_OK);
  settle(d);
  auto t0 = std::chrono::steady_clock::now();
  auto lap = [&](const char* what) {
    auto t = std::chrono::steady_clock::now();
    MESSAGE(what << ": " << std::chrono::duration<double, std::milli>(t - t0).count() << " ms");
    t0 = t;
  };
  auto whole = export3mf(d, out);
  lap("plain 3MF");
  REQUIRE(setPaint(d, {{{"kind", "all"}, {"color", "#FFFFFF"}},
                       {{"kind", "height"}, {"from", "1.8"}, {"to", "2.4"}, {"color", "#111111"}},
                       {{"kind", "height"}, {"from", "2.4"}, {"to", nullptr}, {"color", "#C0C0C0"}}}) == BS_OK);
  lap("paint");
  auto l = look(d);
  for (auto& [c, x] : l) MESSAGE(c << " area " << x.area << " z " << x.z0 << ".." << x.z1);
  t0 = std::chrono::steady_clock::now();
  auto s = export3mf(d, out);
  lap("painted 3MF");
  double a = 0, b = 0;
  for (auto& x : whole) {
    a += x.volume;
    MESSAGE("whole: " << x.tris << " tris, open " << x.open << ", volume " << x.volume);
  }
  for (auto& x : s) {
    b += x.volume;
    MESSAGE(x.color << ": " << x.tris << " tris, open " << x.open << ", painted " << x.painted << ", volume " << x.volume << " z " << x.z0 << ".." << x.z1);
    CHECK(x.open == 0);
  }
  CHECK(s.size() == 3);
  CHECK(a == doctest::Approx(b).epsilon(1e-5));
  bs_doc_close(d);
}
