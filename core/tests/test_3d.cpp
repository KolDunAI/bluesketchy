// 3D pipeline through the C ABI: extrude / revolve / boolean / fillet / STL.
// Skipped when the OCCT module is not built.
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iterator>
#include <filesystem>
#include <map>
#include <set>
#include <mutex>
#include <string>
#include <thread>

#include "bluesketch.h"
#include "doctest/doctest.h"
#include "util/json.h"
#include "miniz.h"

using bs::json;

namespace {
json take(char* p) {
  json j = json::parse(p);
  bs_free(p);
  return j;
}
json timeline(bs_doc* d) {
  char* p;
  REQUIRE(bs_doc_timeline_json(d, &p) == BS_OK);
  return take(p);
}
// Wait until the last edit is computed and published.
json settle(bs_doc* d) {
  for (int i = 0; i < 2000; ++i) {
    json t = timeline(d);
    if (t["computed_revision"] == t["revision"]) return t;
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  FAIL("recompute did not finish");
  return {};
}
json status(const json& t, int64_t id) {
  for (auto& f : t["features"])
    if (f["id"] == id) return f;
  return {};
}
struct SceneView {
  bs_scene* s;
  explicit SceneView(bs_doc* d) : s(bs_scene_acquire(d)) {}
  ~SceneView() { bs_scene_release(s); }
  int bodies() { return bs_scene_body_count(s); }
  bs_body_mesh body(int i) {
    bs_body_mesh m{};
    REQUIRE(bs_scene_body(s, i, &m) == BS_OK);
    return m;
  }
};
// Sketch with a rectangle; returns feature id and its profile ref.
int64_t rectSketch(bs_doc* d, const char* plane, double x1, double y1, double x2, double y2, std::string* profile) {
  int64_t sid;
  std::string params = std::string(R"({"plane":")") + plane + "\"}";
  REQUIRE(bs_feature_add(d, "sketch", params.c_str(), &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4];
  REQUIRE(bs_sk_add_rect(sk, x1, y1, x2, y2, r) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json pr = take(pj);
  REQUIRE(pr.size() == 1);
  *profile = pr[0]["id"].get<std::string>();
  return sid;
}
std::atomic<int> gJobDone{0}, gJobStatus{0};
void onEv(void*, int32_t ev, int64_t, int64_t, int64_t b) {
  if (ev == BS_EV_JOB_DONE) {
    gJobStatus = (int)b;
    ++gJobDone;
  }
}
}  // namespace

TEST_CASE("3d: extrude, cut, fillet, param change, undo, STL") {
  if (!bs_has_3d()) {
    MESSAGE("3D module not available, skipping");
    return;
  }
  bs_set_event_callback(onEv, nullptr);
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 30, 20, &prof);
  int64_t ex;
  std::string p = R"({"profiles":[")" + prof + R"("],"distance":"10 mm"})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex) == BS_OK);
  json t = settle(d);
  CHECK(status(t, ex)["status"] == "ok");
  CHECK(status(t, ex)["bodies"] == json::array({ex}));
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    CHECK(m.body_id == ex);
    CHECK(m.n_faces == 6);
    CHECK(m.n_edges == 12);
    CHECK(m.n_triangles >= 12);
    CHECK(m.bbox[0] == doctest::Approx(0).epsilon(1e-6));
    CHECK(m.bbox[3] == doctest::Approx(30));
    CHECK(m.bbox[4] == doctest::Approx(20));
    CHECK(m.bbox[5] == doctest::Approx(10));
    CHECK(std::string(bs_scene_body_ref(sv.s, 0)) == "body:" + std::to_string(ex));
    CHECK(std::string(bs_scene_face_ref(sv.s, 0, 2)).rfind("face:" + std::to_string(ex) + "/f" + std::to_string(ex) + ".", 0) == 0);
    // find the top face (normal +Z) for sketch-on-face
    int top = -1;
    for (int f = 0; f < m.n_faces; ++f) {
      char* fj;
      REQUIRE(bs_scene_face_info_json(sv.s, 0, f, &fj) == BS_OK);
      json fi = take(fj);
      if (fi["planar"] == true && fi["normal"][2].get<double>() > 0.99) top = f;
    }
    REQUIRE(top >= 0);
    // Pocket from the top face: hole 10x10 through all, cut.
    std::string faceRef = "face:" + std::to_string(ex) + "/" + std::to_string(top);
    std::string prof2;
    int64_t s2 = rectSketch(d, faceRef.c_str(), 5, 5, 15, 15, &prof2);
    double fm[12];
    settle(d);
    REQUIRE(bs_doc_sketch_plane(d, s2, fm) == BS_OK);
    CHECK(fm[2] == doctest::Approx(10));  // origin on the top face
    CHECK(fm[11] == doctest::Approx(1));  // normal +Z
    int64_t cut;
    std::string pc = R"({"profiles":[")" + prof2 + R"("],"extent":"through_all","flip":true,"operation":"cut"})";
    REQUIRE(bs_feature_add(d, "extrude", pc.c_str(), &cut) == BS_OK);
  }
  t = settle(d);
  int64_t cut = t["features"][3]["id"];
  CHECK(status(t, cut)["status"] == "ok");
  CHECK(status(t, cut)["bodies"] == json::array({ex}));
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).n_faces == 10);  // box + 4 hole walls
  }
  // Fillet one vertical outer edge.
  int64_t fil;
  REQUIRE(bs_feature_add(d, "fillet", (R"({"edges":["edge:)" + std::to_string(ex) + R"(/0"],"radius":"1 mm"})").c_str(),
                         &fil) == BS_OK);
  t = settle(d);
  CHECK(status(t, fil)["status"] == "ok");
  int faces;
  {
    SceneView sv(d);
    faces = sv.body(0).n_faces;
    CHECK(faces == 11);
  }
  // Too large radius (the blend would take the whole body) -> error status, body unchanged.
  REQUIRE(bs_feature_update(d, fil, R"({"radius":"500 mm"})") == BS_OK);
  t = settle(d);
  CHECK(status(t, fil)["status"] == "error");
  REQUIRE(bs_feature_update(d, fil, R"({"radius":"1 mm"})") == BS_OK);

  // Parameter change of the extrude distance.
  REQUIRE(bs_feature_update(d, ex, R"({"distance":"25 mm"})") == BS_OK);
  settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[5] == doctest::Approx(25));
  }
  // Undo -> back to 10 mm.
  REQUIRE(bs_doc_undo(d) == BS_OK);
  settle(d);
  {
    SceneView sv(d);
    CHECK(sv.body(0).bbox[5] == doctest::Approx(10));
  }

  // STL binary: 84 + 50 * n bytes.
  auto dir = std::filesystem::temp_directory_path() / "bs_test_stl";
  std::filesystem::create_directories(dir);
  std::string path = (dir / "part.stl").string();
  bs_stl_options o{1, BS_STL_NORMAL, 0, 0, 0, 0};
  int64_t job;
  gJobDone = 0;
  REQUIRE(bs_export_stl(d, path.c_str(), nullptr, 0, &o, &job) == BS_OK);
  for (int i = 0; i < 2000 && gJobDone == 0; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  REQUIRE(gJobDone == 1);
  CHECK(gJobStatus == BS_OK);
  auto sz = std::filesystem::file_size(path);
  FILE* f = std::fopen(path.c_str(), "rb");
  REQUIRE(f);
  unsigned char hdr[84];
  REQUIRE(std::fread(hdr, 1, 84, f) == 84);
  std::fclose(f);
  uint32_t n = hdr[80] | (hdr[81] << 8) | (hdr[82] << 16) | ((uint32_t)hdr[83] << 24);
  CHECK(n > 20);
  CHECK(sz == 84 + 50ull * n);
  // ASCII, inches, per-body files.
  o = {0, BS_STL_COARSE, 0, 0, 1, 1};
  gJobDone = 0;
  REQUIRE(bs_export_stl(d, (dir / "bodies").string().c_str(), nullptr, 0, &o, &job) == BS_OK);
  for (int i = 0; i < 2000 && gJobDone == 0; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
  CHECK(gJobStatus == BS_OK);
  CHECK(std::filesystem::exists(dir / "bodies" / ("body_" + std::to_string(ex) + ".stl")));
  int64_t missing = 999999;
  CHECK(bs_export_stl(d, path.c_str(), &missing, 1, &o, &job) == BS_ERR_NOT_FOUND);
  CHECK(bs_job_cancel(424242) == BS_ERR_NOT_FOUND);
  std::filesystem::remove_all(dir);
  bs_set_event_callback(nullptr, nullptr);
  bs_doc_close(d);
}

TEST_CASE("3d: revolve, join, boolean, delete, errors") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  // Rectangle in XZ from x=10..20, revolve around Z -> ring.
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4], axisLine;
  REQUIRE(bs_sk_add_rect(sk, 10, 0, 20, 5, r) == BS_OK);
  REQUIRE(bs_sk_add_line(sk, 0, -5, 0, 10, &axisLine) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json pr = take(pj);
  REQUIRE(pr.size() == 1);
  std::string prof = pr[0]["id"];
  int64_t rv;
  std::string p = R"({"profiles":[")" + prof + R"("],"axis":"origin/z"})";
  REQUIRE(bs_feature_add(d, "revolve", p.c_str(), &rv) == BS_OK);
  json t = settle(d);
  CHECK(status(t, rv)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    CHECK(m.bbox[0] == doctest::Approx(-20).epsilon(1e-3));
    CHECK(m.bbox[3] == doctest::Approx(20).epsilon(1e-3));
    CHECK(m.bbox[5] == doctest::Approx(5).epsilon(1e-3));
  }
  // Same profile, half turn around the sketch line (= world Z), new body.
  int64_t rv2;
  p = R"({"profiles":[")" + prof + R"("],"axis":"sketch:)" + std::to_string(sid) + "/" + std::to_string(axisLine) +
      R"(","angle_type":"angle","angle":"90 deg"})";
  REQUIRE(bs_feature_add(d, "revolve", p.c_str(), &rv2) == BS_OK);
  t = settle(d);
  CHECK(status(t, rv2)["status"] == "ok");
  { CHECK(SceneView(d).bodies() == 2); }
  // Combine: cut the quarter from the ring.
  int64_t bo;
  p = R"({"target":"body:)" + std::to_string(rv) + R"(","tools":["body:)" + std::to_string(rv2) + R"("],"operation":"cut"})";
  REQUIRE(bs_feature_add(d, "boolean", p.c_str(), &bo) == BS_OK);
  t = settle(d);
  CHECK(status(t, bo)["status"] == "ok");
  { CHECK(SceneView(d).bodies() == 1); }
  // Delete the remaining body.
  int64_t del;
  REQUIRE(bs_feature_add(d, "delete_body", (R"({"bodies":["body:)" + std::to_string(rv) + R"("]})").c_str(), &del) ==
          BS_OK);
  settle(d);
  { CHECK(SceneView(d).bodies() == 0); }
  // Suppress delete -> body back.
  REQUIRE(bs_feature_suppress(d, del, 1) == BS_OK);
  settle(d);
  { CHECK(SceneView(d).bodies() == 1); }
  // Rollback before the boolean -> two bodies.
  REQUIRE(bs_doc_set_rollback(d, 2) == BS_OK);
  t = settle(d);
  CHECK(status(t, bo)["status"] == "rolled_back");
  { CHECK(SceneView(d).bodies() == 2); }
  REQUIRE(bs_doc_set_rollback(d, -1) == BS_OK);

  // Errors are statuses, not crashes.
  int64_t e1, e2, e3;
  REQUIRE(bs_feature_add(d, "extrude", R"({"profiles":[]})", &e1) == BS_OK);
  CHECK(bs_feature_add(d, "extrude", R"({"profiles":["sketch:999/region:x"]})", &e2) != BS_OK);
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":["sketch:)" + std::to_string(sid) + R"(/region:nope"]})").c_str(),
                         &e2) == BS_OK);
  REQUIRE(bs_feature_add(d, "revolve", (R"({"profiles":[")" + prof + R"("]})").c_str(), &e3) == BS_OK);
  t = settle(d);
  CHECK(status(t, e1)["status"] == "error");
  CHECK(status(t, e2)["status"] == "error");
  CHECK(status(t, e3)["status"] == "error");  // no axis
  bs_doc_close(d);
}

TEST_CASE("3d: plane offset sketch + join into existing body") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"5"})").c_str(), &ex) == BS_OK);
  int64_t pl;
  REQUIRE(bs_feature_add(d, "plane", R"({"refs":["origin/xy"],"offset":"5 mm"})", &pl) == BS_OK);
  std::string prof2;
  rectSketch(d, ("feature:" + std::to_string(pl)).c_str(), 2, 2, 8, 8, &prof2);
  int64_t ex2;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof2 + R"("],"distance":"3","operation":"join"})").c_str(),
                         &ex2) == BS_OK);
  json t = settle(d);
  CHECK(status(t, ex2)["status"] == "ok");
  CHECK(status(t, ex2)["bodies"] == json::array({ex}));
  SceneView sv(d);
  REQUIRE(sv.bodies() == 1);
  CHECK(sv.body(0).bbox[5] == doctest::Approx(8));
  CHECK(sv.body(0).n_faces == 11);  // box 6 (top gets a hole) + boss 4 sides + top
  bs_doc_close(d);
}

namespace {
std::mutex gPrevMu;
std::map<int64_t, int> gPrevDone;  // token -> status
std::atomic<int64_t> gPrevTok{0};
std::atomic<int> gPrevStatus{1};
void onPrev(void*, int32_t ev, int64_t, int64_t a, int64_t b) {
  if (ev != BS_EV_PREVIEW_DONE) return;
  std::lock_guard<std::mutex> l(gPrevMu);
  gPrevDone[a] = (int)b;
}
bool waitPreview() {
  for (int i = 0; i < 2000; ++i) {
    {
      std::lock_guard<std::mutex> l(gPrevMu);
      auto it = gPrevDone.find(gPrevTok);
      if (it != gPrevDone.end()) {
        gPrevStatus = it->second;
        return true;
      }
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  return false;
}
}  // namespace

TEST_CASE("3d: preview") {
  if (!bs_has_3d()) return;
  bs_set_event_callback(onPrev, nullptr);
  bs_doc* d = bs_doc_new(nullptr);
  CHECK(bs_preview_clear(d) == BS_OK);  // nothing to clear
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"5"})").c_str(), &ex) == BS_OK);
  settle(d);
  // New cut through the existing body: tool only, red.
  int64_t tok;
  gPrevStatus = 1;
  std::string p = R"({"profiles":[")" + prof + R"("],"distance":"20 mm","operation":"cut"})";
  REQUIRE(bs_preview(d, "extrude", p.c_str(), 0, &tok) == BS_OK);
  gPrevTok = tok;
  REQUIRE(waitPreview());
  CHECK(gPrevStatus == BS_OK);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 2);
    auto m = sv.body(1);
    CHECK((m.flags & BS_BODY_PREVIEW_CUT) != 0);
    CHECK(m.bbox[5] == doctest::Approx(20));
  }
  // Edit of the existing extrude.
  gPrevStatus = 1;
  REQUIRE(bs_preview(d, "extrude", R"({"distance":"12"})", ex, &tok) == BS_OK);
  gPrevTok = tok;
  REQUIRE(waitPreview());
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 2);
    CHECK((sv.body(1).flags & BS_BODY_PREVIEW) != 0);
    CHECK(sv.body(1).bbox[5] == doctest::Approx(12));
  }
  // Bad expression -> immediate error, no event.
  CHECK(bs_preview(d, "extrude", R"({"distance":"5 deg"})", ex, &tok) == BS_ERR_UNITS);
  // Geometry error -> PREVIEW_DONE with error status.
  gPrevStatus = 1;
  REQUIRE(bs_preview(d, "extrude", R"({"profiles":[]})", 0, &tok) == BS_OK);
  gPrevTok = tok;
  REQUIRE(waitPreview());
  CHECK(gPrevStatus == BS_ERR_INVALID_ARG);
  // Clear -> only the real body.
  REQUIRE(bs_preview_clear(d) == BS_OK);
  { CHECK(SceneView(d).bodies() == 1); }
  // Commit clears the preview too.
  gPrevStatus = 1;
  REQUIRE(bs_preview(d, "extrude", R"({"distance":"12"})", ex, &tok) == BS_OK);
  gPrevTok = tok;
  REQUIRE(waitPreview());
  REQUIRE(bs_feature_update(d, ex, R"({"distance":"12"})") == BS_OK);
  settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[5] == doctest::Approx(12));
  }
  bs_set_event_callback(nullptr, nullptr);
  bs_doc_close(d);
}

TEST_CASE("3d: sketch on face opens right away (also after fillet)") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 40, 20, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  settle(d);
  for (int round = 0; round < 2; ++round) {
    SceneView sv(d);
    auto m = sv.body(0);
    for (int f = 0; f < m.n_faces; ++f) {
      char* fj;
      REQUIRE(bs_scene_face_info_json(sv.s, 0, f, &fj) == BS_OK);
      json fi = take(fj);
      if (fi["planar"] != true) continue;
      std::string params = R"({"plane":"face:)" + std::to_string(ex) + "/" + std::to_string(f) + R"("})";
      int64_t sid;
      REQUIRE(bs_feature_add(d, "sketch", params.c_str(), &sid) == BS_OK);
      bs_sketch* sk;
      REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
      double pm[12];
      CHECK(bs_sketch_plane(sk, pm) == BS_OK);
      for (int k = 0; k < 3; ++k) CHECK(pm[9 + k] == doctest::Approx(fi["normal"][k].get<double>()));
      REQUIRE(bs_sketch_close(sk, 0) == BS_OK);
      REQUIRE(bs_feature_delete(d, sid) == BS_OK);
    }
    if (round == 0) {
      int64_t fil;
      REQUIRE(bs_feature_add(d, "fillet", (R"({"edges":["edge:)" + std::to_string(ex) + R"(/0"],"radius":"2"})").c_str(),
                             &fil) == BS_OK);
      settle(d);
    }
  }
  bs_doc_close(d);
}

TEST_CASE("3d: axes, points, drawing views with hidden lines and section") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  // 40x20x10 box with a through hole r=5 at (20,10).
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4], c;
  REQUIRE(bs_sk_add_rect(sk, 0, 0, 40, 20, r) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 20, 10, 5, &c) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json pr = take(pj);
  std::string ring;
  for (auto& p : pr)
    if (p["holes"].size() == 1) ring = p["id"];
  REQUIRE(!ring.empty());
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + ring + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  settle(d);
  // Axis of the hole (cylindrical face) and a point where it meets the top plane.
  int cyl = -1;
  {
    SceneView sv(d);
    auto m = sv.body(0);
    for (int f = 0; f < m.n_faces; ++f) {
      char* fj;
      REQUIRE(bs_scene_face_info_json(sv.s, 0, f, &fj) == BS_OK);
      if (take(fj)["type"] == "cylinder") cyl = f;
    }
  }
  REQUIRE(cyl >= 0);
  int64_t ax, pl, pt, ax2;
  REQUIRE(bs_feature_add(d, "axis", (R"({"mode":"cylinder","refs":["face:)" + std::to_string(ex) + "/" +
                                     std::to_string(cyl) + R"("]})").c_str(), &ax) == BS_OK);
  REQUIRE(bs_feature_add(d, "plane", R"({"refs":["origin/xy"],"offset":"10"})", &pl) == BS_OK);
  REQUIRE(bs_feature_add(d, "point", (R"({"mode":"edge_plane","refs":["feature:)" + std::to_string(ax) +
                                      R"(","feature:)" + std::to_string(pl) + R"("]})").c_str(), &pt) == BS_OK);
  REQUIRE(bs_feature_add(d, "axis", R"({"mode":"two_planes","refs":["origin/xz","origin/yz"]})", &ax2) == BS_OK);
  json t = settle(d);
  CHECK(status(t, ax)["status"] == "ok");
  CHECK(status(t, pt)["status"] == "ok");
  CHECK(status(t, ax2)["status"] == "ok");
  {
    SceneView sv(d);
    bool foundPt = false, foundAx2 = false;
    for (int i = 0; i < bs_scene_datum_count(sv.s); ++i) {
      bs_datum dt;
      REQUIRE(bs_scene_datum(sv.s, i, &dt) == BS_OK);
      if (dt.feature_id == pt) {
        foundPt = true;
        CHECK(dt.type == BS_DATUM_POINT);
        CHECK(dt.origin[0] == doctest::Approx(20));
        CHECK(dt.origin[1] == doctest::Approx(10));
        CHECK(dt.origin[2] == doctest::Approx(10));
      }
      if (dt.feature_id == ax2) {
        foundAx2 = true;
        CHECK(std::abs(dt.dir1[2]) == doctest::Approx(1));
        CHECK(dt.origin[0] == doctest::Approx(0).epsilon(1e-9));
      }
    }
    CHECK(foundPt);
    CHECK(foundAx2);
  }
  // Revolve around a datum axis works too (resolver).
  // Front view: outline 40 x 10, hole shown as 2 hidden lines.
  char* vj;
  REQUIRE(bs_view_project(d, R"({"view":"front"})", &vj) == BS_OK);
  json v = take(vj);
  CHECK(v["bbox"][0].get<double>() == doctest::Approx(0).epsilon(1e-3));
  CHECK(v["bbox"][2].get<double>() == doctest::Approx(40).epsilon(1e-3));
  CHECK(v["bbox"][3].get<double>() == doctest::Approx(10).epsilon(1e-3));
  CHECK(v["v"][2] == 1);
  CHECK(v["visible"].size() >= 4);
  CHECK(v["hidden"].size() >= 2);
  CHECK(v["section"].empty());
  REQUIRE(v["center_lines"].size() == 1);  // hole axis across the front view
  CHECK(v["center_lines"][0][0].get<double>() == doctest::Approx(20));
  CHECK(v["center_marks"].empty());
  // Top view: hole visible as a circle.
  REQUIRE(bs_view_project(d, R"({"view":"top","hidden":false})", &vj) == BS_OK);
  v = take(vj);
  CHECK(v["hidden"].empty());
  CHECK(v["bbox"][3].get<double>() == doctest::Approx(20).epsilon(1e-3));
  REQUIRE(v["center_marks"].size() == 1);
  CHECK(v["center_marks"][0][0].get<double>() == doctest::Approx(20));
  CHECK(v["center_marks"][0][1].get<double>() == doctest::Approx(10));
  CHECK(v["center_marks"][0][2].get<double>() == doctest::Approx(5));
  // UI records in .bsk
  const uint8_t sheet[] = {'{', '}'};
  CHECK(bs_doc_set_entry(d, "evil/../x", sheet, 2) == BS_ERR_INVALID_ARG);
  REQUIRE(bs_doc_set_entry(d, "drawings/sheet1.json", sheet, 2) == BS_OK);
  {
    uint8_t* buf;
    size_t n;
    REQUIRE(bs_doc_save_buffer(d, &buf, &n) == BS_OK);
    bs_doc* d2 = nullptr;
    REQUIRE(bs_doc_open_buffer(buf, n, &d2, nullptr) == BS_OK);
    bs_free(buf);
    char* lj;
    REQUIRE(bs_doc_list_entries(d2, "drawings/", &lj) == BS_OK);
    json l = take(lj);
    REQUIRE(l.size() == 1);
    CHECK(l[0]["name"] == "drawings/sheet1.json");
    uint8_t* e;
    size_t en;
    REQUIRE(bs_doc_get_entry(d2, "drawings/sheet1.json", &e, &en) == BS_OK);
    CHECK(en == 2);
    bs_free(e);
    REQUIRE(bs_doc_set_entry(d2, "drawings/sheet1.json", nullptr, 0) == BS_OK);
    CHECK(bs_doc_get_entry(d2, "drawings/sheet1.json", &e, &en) == BS_ERR_NOT_FOUND);
    bs_doc_close(d2);
  }
  // Section through the hole axis (plane y = 10, looking from front).
  REQUIRE(bs_view_project(d, R"({"view":"front","section":{"origin":[0,10,0]}})", &vj) == BS_OK);
  v = take(vj);
  REQUIRE(v["section"].size() == 2);  // material left and right of the hole
  double area = 0;
  for (auto& reg : v["section"]) {
    auto& o = reg["outer"];
    double a = 0;
    size_t n = o.size() / 2;
    for (size_t i = 0; i < n; ++i) {
      size_t j = (i + 1) % n;
      a += o[2 * i].get<double>() * o[2 * j + 1].get<double>() - o[2 * j].get<double>() * o[2 * i + 1].get<double>();
    }
    area += std::abs(a) / 2;
  }
  CHECK(area == doctest::Approx(300).epsilon(1e-3));  // (40 - 10) * 10
  CHECK(bs_view_project(d, R"({"view":"sideways"})", &vj) == BS_ERR_INVALID_ARG);
  CHECK(bs_view_project(d, R"({"bodies":[12345]})", &vj) == BS_ERR_NOT_FOUND);
  bs_doc_close(d);
}

TEST_CASE("3d: stable names survive upstream topology changes") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  int64_t sid = rectSketch(d, "origin/xy", 0, 0, 40, 20, &prof);
  (void)sid;
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  settle(d);
  // Pick the top edge along +X at y = 0 (z = 10): adjacent to the end cap and to the side at y = 0.
  std::string edgeRef, topRef;
  {
    SceneView sv(d);
    auto m = sv.body(0);
    std::set<std::string> names;
    for (int f = 0; f < m.n_faces; ++f) {
      std::string r = bs_scene_face_ref(sv.s, 0, f);
      CHECK(names.insert(r).second);
      char* fj;
      REQUIRE(bs_scene_face_info_json(sv.s, 0, f, &fj) == BS_OK);
      json fi = take(fj);
      if (fi["normal"][2].get<double>() > 0.99) {
        topRef = r;
        CHECK(r == "face:" + std::to_string(ex) + "/f" + std::to_string(ex) + ".end");
      }
    }
    for (int i = 0; i < m.n_edge_segments; ++i) {
      const float* p = m.edge_positions + i * 6;
      if (std::abs(p[1]) < 1e-4 && std::abs(p[4]) < 1e-4 && std::abs(p[2] - 10) < 1e-4 && std::abs(p[5] - 10) < 1e-4)
        edgeRef = bs_scene_edge_ref(sv.s, 0, m.seg_edge[i]);
    }
  }
  REQUIRE(!edgeRef.empty());
  CHECK(edgeRef.find(".end") != std::string::npos);
  int64_t fil;
  REQUIRE(bs_feature_add(d, "fillet", (R"({"edges":[")" + edgeRef + R"("],"radius":"2"})").c_str(), &fil) == BS_OK);
  // Then a pocket from the top, moved BEFORE the fillet: positional edge indices change.
  std::string prof2;
  int64_t s2 = rectSketch(d, "origin/xy", 10, 5, 30, 15, &prof2);
  int64_t cut;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof2 + R"("],"direction":"symmetric","extent":"through_all","operation":"cut"})").c_str(), &cut) == BS_OK);
  json t = settle(d);
  CHECK(status(t, cut)["status"] == "ok");
  int32_t mn, mx;
  REQUIRE(bs_feature_move_range(d, s2, &mn, &mx) == BS_OK);
  REQUIRE(bs_feature_move(d, s2, 2) == BS_OK);   // sketch2 before fillet
  REQUIRE(bs_feature_move(d, cut, 3) == BS_OK);  // cut before fillet
  t = settle(d);
  REQUIRE(t["features"][4]["id"] == fil);
  CHECK(status(t, fil)["status"] == "ok");
  // The fillet face sits on the same edge: along X, at y ~ 2 - 2cos.., z ~ 8..10, i.e. its centroid y < 2, z > 8.
  {
    SceneView sv(d);
    auto m = sv.body(0);
    bool found = false;
    for (int f = 0; f < m.n_faces; ++f) {
      std::string r = bs_scene_face_ref(sv.s, 0, f);
      if (r.find("/f" + std::to_string(fil) + ".r:") == std::string::npos) continue;
      found = true;
      char* fj;
      REQUIRE(bs_scene_face_info_json(sv.s, 0, f, &fj) == BS_OK);
      json fi = take(fj);
      CHECK(fi["type"] == "cylinder");
      CHECK(fi["origin"][1].get<double>() < 2);
      CHECK(fi["origin"][2].get<double>() > 8);
    }
    CHECK(found);
  }
  // Scene before the fillet: the consumed edge exists there, by the same name.
  {
    bs_scene* before = bs_scene_acquire_before(d, fil);
    REQUIRE(before);
    REQUIRE(bs_scene_body_count(before) == 1);
    bs_body_mesh bm;
    REQUIRE(bs_scene_body(before, 0, &bm) == BS_OK);
    bool has = false;
    for (int e = 0; e < bm.n_edges; ++e) has |= std::string(bs_scene_edge_ref(before, 0, e)) == edgeRef;
    CHECK(has);
    bs_scene_release(before);
    SceneView now(d);
    auto m = now.body(0);
    bool still = false;
    for (int e = 0; e < m.n_edges; ++e) still |= std::string(bs_scene_edge_ref(now.s, 0, e)) == edgeRef;
    CHECK_FALSE(still);
    bs_scene* first = bs_scene_acquire_before(d, t["features"][0]["id"].get<int64_t>());
    REQUIRE(first);
    CHECK(bs_scene_body_count(first) == 0);
    CHECK(bs_scene_sketch_count(first) == 0);
    bs_scene_release(first);
    CHECK(bs_scene_acquire_before(d, 999999) == nullptr);
  }
  // Positional refs still work.
  int64_t fil2;
  REQUIRE(bs_feature_add(d, "chamfer", (R"({"edges":["edge:)" + std::to_string(ex) + R"(/0"],"distance":"0.5"})").c_str(), &fil2) == BS_OK);
  t = settle(d);
  CHECK(status(t, fil2)["status"] == "ok");
  bs_doc_close(d);
}

TEST_CASE("3d: extrude taper (draft) one side, two sides, preview") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 30, 20, &prof);
  int64_t ex;
  std::string p = R"({"profiles":[")" + prof + R"("],"distance":"10 mm","taper":"5 deg"})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  double grow = 10 * std::tan(5 * 3.14159265358979 / 180);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    CHECK(m.n_faces == 6);
    CHECK(m.bbox[0] == doctest::Approx(-grow).epsilon(1e-4));
    CHECK(m.bbox[3] == doctest::Approx(30 + grow).epsilon(1e-4));
    CHECK(m.bbox[2] == doctest::Approx(0).epsilon(1e-6));
    CHECK(m.bbox[5] == doctest::Approx(10).epsilon(1e-6));
    // Names stay stable: side faces keep their profile-curve names.
    int sides = 0;
    for (int f = 0; f < m.n_faces; ++f)
      if (std::string(bs_scene_face_ref(sv.s, 0, f)).find(".s:c") != std::string::npos) ++sides;
    CHECK(sides == 4);
  }
  // Negative taper narrows; two-sided narrows away from the sketch plane on both sides.
  std::string p2 = R"({"profiles":[")" + prof + R"("],"distance":"10 mm","taper":"-5 deg","direction":"symmetric"})";
  REQUIRE(bs_feature_update(d, ex, p2.c_str()) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  {
    SceneView sv(d);
    auto m = sv.body(0);
    CHECK(m.bbox[0] == doctest::Approx(0).epsilon(1e-6));
    CHECK(m.bbox[3] == doctest::Approx(30).epsilon(1e-6));
    CHECK(m.bbox[2] == doctest::Approx(-5).epsilon(1e-6));
    CHECK(m.bbox[5] == doctest::Approx(5).epsilon(1e-6));
    CHECK(m.n_faces == 10);  // 4 + 4 sides, 2 caps
  }
  // Too steep: a clear error, not a crash.
  std::string p3 = R"({"profiles":[")" + prof + R"("],"distance":"100 mm","taper":"-60 deg"})";
  REQUIRE(bs_feature_update(d, ex, p3.c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "error");
  // Preview with a taper.
  int64_t tok;
  std::string pp = R"({"profiles":[")" + prof + R"("],"distance":"5 mm","taper":"10 deg"})";
  CHECK(bs_preview(d, "extrude", pp.c_str(), 0, &tok) == BS_OK);
  bs_doc_close(d);
}

TEST_CASE("3d: model edge as revolve axis and move_body rotate axis") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  settle(d);
  // The vertical edge at x=10, y=0, picked on the model.
  std::string edgeRef;
  {
    SceneView sv(d);
    auto m = sv.body(0);
    for (int s = 0; s < m.n_edge_segments; ++s) {
      const float* v = m.edge_positions + 6 * s;
      if (std::abs(v[0] - 10) < 1e-4 && std::abs(v[1]) < 1e-4 && std::abs(v[3] - 10) < 1e-4 && std::abs(v[4]) < 1e-4 &&
          std::abs(v[2] - v[5]) > 1e-3)
        edgeRef = bs_scene_edge_ref(sv.s, 0, m.seg_edge[s]);
    }
  }
  REQUIRE(!edgeRef.empty());
  CHECK(edgeRef.find('&') != std::string::npos);  // stable name, not a positional index
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4];
  REQUIRE(bs_sk_add_rect(sk, 12, 0, 15, 5, r) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  std::string prof2 = take(pj)[0]["id"];
  std::string p = R"({"profiles":[")" + prof2 + R"("],"axis":")" + edgeRef + R"(","operation":"new"})";
  int64_t tok;
  CHECK(bs_preview(d, "revolve", p.c_str(), 0, &tok) == BS_OK);
  int64_t rv;
  REQUIRE(bs_feature_add(d, "revolve", p.c_str(), &rv) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, rv)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 2);
    for (int b = 0; b < 2; ++b) {
      auto m = sv.body(b);
      if (m.body_id != rv) continue;
      CHECK(m.bbox[0] == doctest::Approx(5).epsilon(1e-3));  // ring of radius 2..5 around x=10, y=0
      CHECK(m.bbox[3] == doctest::Approx(15).epsilon(1e-3));
      CHECK(m.bbox[1] == doctest::Approx(-5).epsilon(1e-3));
      CHECK(m.bbox[4] == doctest::Approx(5).epsilon(1e-3));
    }
  }
  // Rotate the ring a half turn about the same model edge.
  int64_t mv;
  p = R"({"bodies":["body:)" + std::to_string(rv) + R"("],"rotate_axis":")" + edgeRef + R"(","angle":"180 deg"})";
  REQUIRE(bs_feature_add(d, "move_body", p.c_str(), &mv) == BS_OK);
  t = settle(d);
  CHECK(status(t, mv)["status"] == "ok");
  // The axis follows the model: a taller box keeps the reference valid.
  REQUIRE(bs_feature_update(d, ex, (R"({"profiles":[")" + prof + R"("],"distance":"20"})").c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, rv)["status"] == "ok");
  CHECK(status(t, mv)["status"] == "ok");
  bs_doc_close(d);
}

TEST_CASE("3d: revolve start/end angles and reverse") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4];
  REQUIRE(bs_sk_add_rect(sk, 10, 0, 20, 5, r) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  std::string prof = take(pj)[0]["id"];
  int64_t pa;
  REQUIRE(bs_param_add(d, "a0", "90 deg", nullptr, &pa) == BS_OK);
  auto bboxOf = [&](int64_t id, double bb[6]) {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    CHECK(m.body_id == id);
    for (int k = 0; k < 6; ++k) bb[k] = m.bbox[k];
  };
  std::string p = R"({"profiles":[")" + prof +
                  R"("],"axis":"origin/z","angle_type":"range","start_angle":"a0","end_angle":"a0 + 90 deg"})";
  int64_t tok;
  CHECK(bs_preview(d, "revolve", p.c_str(), 0, &tok) == BS_OK);
  int64_t rv;
  REQUIRE(bs_feature_add(d, "revolve", p.c_str(), &rv) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, rv)["status"] == "ok");
  double bb[6];
  bboxOf(rv, bb);  // second quadrant: x in [-20,0], y in [0,20]
  CHECK(bb[0] == doctest::Approx(-20).epsilon(1e-3));
  CHECK(bb[3] == doctest::Approx(0).epsilon(1e-3));
  CHECK(bb[1] == doctest::Approx(0).epsilon(1e-3));
  CHECK(bb[4] == doctest::Approx(20).epsilon(1e-3));
  // Reverse: the other way round the axis -> third quadrant.
  p = R"({"profiles":[")" + prof +
      R"("],"axis":"origin/z","angle_type":"range","start_angle":"a0","end_angle":"a0 + 90 deg","reverse":true})";
  REQUIRE(bs_feature_update(d, rv, p.c_str()) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, rv)["status"] == "ok");
  bboxOf(rv, bb);
  CHECK(bb[1] == doctest::Approx(-20).epsilon(1e-3));
  CHECK(bb[4] == doctest::Approx(0).epsilon(1e-3));
  CHECK(bb[0] == doctest::Approx(-20).epsilon(1e-3));
  // Parameter drives the start angle.
  REQUIRE(bs_param_set_expr(d, pa, "0 deg") == BS_OK);
  t = settle(d);
  bboxOf(rv, bb);  // 0..-90 deg: x in [0,20], y in [-20,0]
  CHECK(bb[0] == doctest::Approx(0).epsilon(1e-3));
  CHECK(bb[3] == doctest::Approx(20).epsilon(1e-3));
  // Reverse also works for a plain angle; equal start/end is an error.
  p = R"({"profiles":[")" + prof + R"("],"axis":"origin/z","angle_type":"range","start_angle":"10 deg","end_angle":"10 deg"})";
  REQUIRE(bs_feature_update(d, rv, p.c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, rv)["status"] == "error");
  bs_doc_close(d);
}

TEST_CASE("3d: construction planes on faces of bodies") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  settle(d);
  std::string E = std::to_string(ex);
  std::string top = "face:" + E + "/f" + E + ".end", bottom = "face:" + E + "/f" + E + ".start";
  // A sketch on a plane can be opened right away; its frame comes from the plane.
  auto planeOf = [&](int64_t planeId, double m[12]) {
    int64_t sk;
    REQUIRE(bs_feature_add(d, "sketch", (R"({"plane":"feature:)" + std::to_string(planeId) + R"("})").c_str(), &sk) ==
            BS_OK);
    REQUIRE(bs_doc_sketch_plane(d, sk, m) == BS_OK);
    REQUIRE(bs_feature_delete(d, sk) == BS_OK);
  };
  double m[12];
  // Offset 5 above the top face, usable before recompute.
  int64_t p1;
  REQUIRE(bs_feature_add(d, "plane", (R"({"mode":"offset","refs":[")" + top + R"("],"offset":"5"})").c_str(), &p1) ==
          BS_OK);
  planeOf(p1, m);
  CHECK(m[2] == doctest::Approx(15));
  CHECK(m[11] == doctest::Approx(1));
  json t = settle(d);
  CHECK(status(t, p1)["status"] == "ok");
  // Midplane between top and bottom faces.
  int64_t p2;
  REQUIRE(bs_feature_add(d, "plane", (R"({"mode":"midplane","refs":[")" + top + R"(",")" + bottom + R"("]})").c_str(),
                         &p2) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, p2)["status"] == "ok");
  planeOf(p2, m);
  CHECK(m[2] == doctest::Approx(5));
  CHECK(std::abs(m[11]) == doctest::Approx(1));
  // Through the top edge at y=0 (along X), turned 45 deg from the top face; flipped.
  std::string edgeRef;
  {
    SceneView sv(d);
    auto mm = sv.body(0);
    for (int s = 0; s < mm.n_edge_segments; ++s) {
      const float* v = mm.edge_positions + 6 * s;
      if (std::abs(v[1]) < 1e-4 && std::abs(v[4]) < 1e-4 && std::abs(v[2] - 10) < 1e-4 && std::abs(v[5] - 10) < 1e-4)
        edgeRef = bs_scene_edge_ref(sv.s, 0, mm.seg_edge[s]);
    }
  }
  REQUIRE(!edgeRef.empty());
  int64_t p3;
  REQUIRE(bs_feature_add(d, "plane",
                         (R"({"mode":"angle","refs":[")" + top + R"(",")" + edgeRef + R"("],"angle":"90 deg"})").c_str(),
                         &p3) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, p3)["status"] == "ok");
  planeOf(p3, m);
  CHECK(std::abs(m[10]) == doctest::Approx(1).epsilon(1e-6));  // 90 deg from the top face: the y=0 side plane
  CHECK(m[1] == doctest::Approx(0).epsilon(1e-6));
  // Plane through an edge and a datum point; flip reverses the normal.
  int64_t pt, p4;
  REQUIRE(bs_feature_add(d, "point", R"({"mode":"vertex","refs":["origin"]})", &pt) == BS_OK);
  REQUIRE(bs_feature_add(d, "plane",
                         (R"({"mode":"edge_point","refs":[")" + edgeRef + R"(","feature:)" + std::to_string(pt) +
                          R"("],"flip":true})").c_str(),
                         &p4) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, p4)["status"] == "ok");
  planeOf(p4, m);  // contains the x axis and the top edge: normal along y
  CHECK(std::abs(m[10]) == doctest::Approx(1).epsilon(1e-6));
  // The planes follow the body.
  REQUIRE(bs_feature_update(d, ex, (R"({"profiles":[")" + prof + R"("],"distance":"20"})").c_str()) == BS_OK);
  t = settle(d);
  planeOf(p1, m);
  CHECK(m[2] == doctest::Approx(25));
  planeOf(p2, m);
  CHECK(m[2] == doctest::Approx(10));
  bs_doc_close(d);
}

TEST_CASE("3d: projected model edges and section for a sketch") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  int64_t s0 = rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  int64_t pl;
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"5"})", &pl) == BS_OK);
  int64_t sk;
  REQUIRE(bs_feature_add(d, "sketch", (R"({"plane":"feature:)" + std::to_string(pl) + R"("})").c_str(), &sk) == BS_OK);
  settle(d);
  char* pj;
  REQUIRE(bs_doc_sketch_refs_json(d, sk, &pj) == BS_OK);
  json r = take(pj);
  CHECK(r["edges"].size() == 8);  // vertical edges project to points
  for (auto& e : r["edges"]) CHECK(e["ref"].get<std::string>().rfind("edge:" + std::to_string(ex) + "/f", 0) == 0);
  REQUIRE(r["section"].size() == 4);  // the 10x10 square at z = 5
  double maxU = -1e9, minU = 1e9;
  for (auto& s : r["section"])
    for (size_t k = 0; k < s["pts"].size(); k += 2) {
      maxU = std::max(maxU, s["pts"][k].get<double>());
      minU = std::min(minU, s["pts"][k].get<double>());
    }
  CHECK(minU == doctest::Approx(0));
  CHECK(maxU == doctest::Approx(10));
  // Sketch on the top face: the face outline is the section.
  int64_t sk2;
  std::string E = std::to_string(ex);
  REQUIRE(bs_feature_add(d, "sketch", (R"({"plane":"face:)" + E + "/f" + E + R"(.end"})").c_str(), &sk2) == BS_OK);
  settle(d);
  REQUIRE(bs_doc_sketch_refs_json(d, sk2, &pj) == BS_OK);
  r = take(pj);
  CHECK(r["edges"].size() == 8);
  CHECK(r["section"].size() == 4);
  // The first sketch has nothing before it.
  REQUIRE(bs_doc_sketch_refs_json(d, s0, &pj) == BS_OK);
  r = take(pj);
  CHECK(r["edges"].empty());
  CHECK(r["section"].empty());
  CHECK(bs_doc_sketch_refs_json(d, ex, &pj) != BS_OK);  // not a sketch
  bs_doc_close(d);
}

TEST_CASE("3d: negative extrude distance and revolve angle go the other way") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"-7"})").c_str(), &ex) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  auto zr = [&](double* z0, double* z1) {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    *z0 = m.bbox[2];
    *z1 = m.bbox[5];
  };
  double z0, z1;
  zr(&z0, &z1);
  CHECK(z0 == doctest::Approx(-7));
  CHECK(z1 == doctest::Approx(0).epsilon(1e-6));
  // Flip + negative = positive side.
  REQUIRE(bs_feature_update(d, ex, (R"({"profiles":[")" + prof + R"("],"distance":"-7","flip":true})").c_str()) == BS_OK);
  settle(d);
  zr(&z0, &z1);
  CHECK(z0 == doctest::Approx(0).epsilon(1e-6));
  CHECK(z1 == doctest::Approx(7));
  // Two directions, both negative: [-(-2), -5] -> z in [-5, 2].
  REQUIRE(bs_feature_update(d, ex, (R"({"profiles":[")" + prof +
                                    R"("],"direction":"two","distance":"-5","distance2":"-2","flip":false})").c_str()) == BS_OK);
  settle(d);
  zr(&z0, &z1);
  CHECK(z0 == doctest::Approx(-5));
  CHECK(z1 == doctest::Approx(2));
  // Negative taper side check: tapered negative extrude also goes down.
  REQUIRE(bs_feature_update(d, ex, (R"({"profiles":[")" + prof + R"("],"distance":"-7","taper":"3 deg","direction":"one"})").c_str()) ==
          BS_OK);
  t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  zr(&z0, &z1);
  CHECK(z0 == doctest::Approx(-7));
  bs_doc_close(d);

  // Revolve by a negative angle: the other way round.
  d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4];
  REQUIRE(bs_sk_add_rect(sk, 10, 0, 20, 5, r) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  std::string pr = take(pj)[0]["id"];
  int64_t rv;
  REQUIRE(bs_feature_add(d, "revolve",
                         (R"({"profiles":[")" + pr + R"("],"axis":"origin/z","angle_type":"angle","angle":"-90 deg"})").c_str(),
                         &rv) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, rv)["status"] == "ok");
  {
    SceneView sv(d);
    auto m = sv.body(0);
    CHECK(m.bbox[1] == doctest::Approx(-20).epsilon(1e-3));  // -90 deg about +Z: towards -Y
    CHECK(m.bbox[4] == doctest::Approx(0).epsilon(1e-3));
  }
  REQUIRE(bs_feature_update(d, rv,
                            (R"({"profiles":[")" + pr + R"("],"axis":"origin/z","angle_type":"angle","angle":"90 deg"})").c_str()) ==
          BS_OK);
  settle(d);
  {
    SceneView sv(d);
    auto m = sv.body(0);
    CHECK(m.bbox[1] == doctest::Approx(0).epsilon(1e-3));
    CHECK(m.bbox[4] == doctest::Approx(20).epsilon(1e-3));
  }
  bs_doc_close(d);
}

TEST_CASE("3d: feature visibility (scene, undo, timeline, .bsk)") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  int64_t s0 = rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex, pl;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"5"})", &pl) == BS_OK);
  settle(d);
  auto counts = [&](int* b, int* s, int* dt) {
    SceneView sv(d);
    *b = sv.bodies();
    *s = bs_scene_sketch_count(sv.s);
    *dt = bs_scene_datum_count(sv.s);
  };
  int b0, sk0, d0, b, sk, dt;
  counts(&b0, &sk0, &d0);
  REQUIRE(b0 == 1);
  REQUIRE(sk0 >= 1);
  REQUIRE(bs_feature_set_visible(d, ex, 0) == BS_OK);
  REQUIRE(bs_feature_set_visible(d, s0, 0) == BS_OK);
  REQUIRE(bs_feature_set_visible(d, pl, 0) == BS_OK);
  json t = settle(d);
  CHECK(status(t, ex)["visible"] == false);
  CHECK(status(t, ex)["status"] == "ok");  // the model is unaffected
  counts(&b, &sk, &dt);
  CHECK(b == 0);
  CHECK(sk == sk0 - 1);
  CHECK(dt == d0 - 1);
  // Rename keeps the id; references still work through it.
  REQUIRE(bs_feature_rename(d, ex, "Основание") == BS_OK);
  CHECK(status(timeline(d), ex)["name"] == "Основание");
  // Undo: rename, then show the plane again.
  REQUIRE(bs_doc_undo(d) == BS_OK);
  REQUIRE(bs_doc_undo(d) == BS_OK);
  settle(d);
  counts(&b, &sk, &dt);
  CHECK(dt == d0);
  CHECK(b == 0);
  // Saved and reopened hidden.
  std::vector<uint8_t> bytes;
  uint8_t* buf;
  size_t len;
  REQUIRE(bs_doc_save_buffer(d, &buf, &len) == BS_OK);
  bs_doc* d2;
  uint32_t fl;
  REQUIRE(bs_doc_open_buffer(buf, len, &d2, &fl) == BS_OK);
  bs_free(buf);
  t = settle(d2);
  CHECK(status(t, ex)["visible"] == false);
  CHECK(status(t, pl)["visible"] == true);
  {
    SceneView sv(d2);
    CHECK(sv.bodies() == 0);
  }
  // No-op does not add an undo step: the next undo still shows the sketch again.
  REQUIRE(bs_feature_set_visible(d2, ex, 0) == BS_OK);
  REQUIRE(bs_doc_undo(d2) == BS_OK);
  t = settle(d2);
  CHECK(status(t, s0)["visible"] == true);
  CHECK(status(t, ex)["visible"] == false);
  REQUIRE(bs_feature_set_visible(d2, ex, 1) == BS_OK);
  settle(d2);
  {
    SceneView sv(d2);
    CHECK(sv.bodies() == 1);
  }
  CHECK(bs_feature_set_visible(d2, 999999, 0) == BS_ERR_NOT_FOUND);
  bs_doc_close(d2);
  bs_doc_close(d);
}

TEST_CASE("3d: split_body by a plane and by a body") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex, pl, sp;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/yz"],"offset":"4"})", &pl) == BS_OK);
  REQUIRE(bs_feature_add(d, "split_body",
                         (R"({"body":"body:)" + std::to_string(ex) + R"(","tool":"feature:)" + std::to_string(pl) + R"("})").c_str(),
                         &sp) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, sp)["status"] == "ok");
  CHECK(status(t, sp)["bodies"] == json::array({ex, sp}));
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 2);
    for (int i = 0; i < 2; ++i) {
      auto m = sv.body(i);
      CHECK(m.n_faces == 6);
      if (m.body_id == ex) CHECK(m.bbox[3] == doctest::Approx(4));
      else CHECK(m.bbox[0] == doctest::Approx(4));
      bool cap = false;
      for (int f = 0; f < m.n_faces; ++f)
        if (std::string(bs_scene_face_ref(sv.s, i, f)).find("f" + std::to_string(sp) + ".split") != std::string::npos) cap = true;
      CHECK(cap);
    }
  }
  bs_doc_close(d);

  // By a body passing through: three pieces, the third with a derived id that later features can use.
  d = bs_doc_new(nullptr);
  std::string p1, p2;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &p1);
  int64_t b1, b2, s2, del;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + p1 + R"("],"distance":"10"})").c_str(), &b1) == BS_OK);
  rectSketch(d, "origin/xy", 3, -5, 6, 15, &p2);
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + p2 + R"("],"distance":"20","operation":"new"})").c_str(),
                         &b2) == BS_OK);
  REQUIRE(bs_feature_add(d, "split_body",
                         (R"({"body":"body:)" + std::to_string(b1) + R"(","tool":"body:)" + std::to_string(b2) + R"("})").c_str(),
                         &s2) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, s2)["status"] == "ok");
  auto ids = status(t, s2)["bodies"];
  REQUIRE(ids.size() == 3);
  CHECK(ids[0] == b1);
  CHECK(ids[1] == s2);
  int64_t third = ids[2];
  CHECK(third > (int64_t(1) << 40));
  { CHECK(SceneView(d).bodies() == 4); }  // 3 pieces + the tool
  REQUIRE(bs_feature_add(d, "delete_body", (R"({"bodies":["body:)" + std::to_string(third) + R"("]})").c_str(), &del) == BS_OK);
  t = settle(d);
  CHECK(status(t, del)["status"] == "ok");
  { CHECK(SceneView(d).bodies() == 3); }
  // Errors: no intersection, missing tool.
  int64_t bad;
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/yz"],"offset":"100"})", &pl) == BS_OK);
  REQUIRE(bs_feature_add(d, "split_body",
                         (R"({"body":"body:)" + std::to_string(b2) + R"(","tool":"feature:)" + std::to_string(pl) + R"("})").c_str(),
                         &bad) == BS_OK);
  t = settle(d);
  CHECK(status(t, bad)["status"] == "error");
  bs_doc_close(d);
}

TEST_CASE("3d: body patterns and mirror") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 20, 0, 30, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  std::string B = "body:" + std::to_string(ex);
  int64_t lin;
  REQUIRE(bs_feature_add(d, "pattern_linear",
                         (R"({"bodies":[")" + B + R"("],"direction":"origin/x","count":"3","spacing":"15 mm",
                              "direction2":"origin/y","count2":"2","spacing2":"20"})").c_str(),
                         &lin) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, lin)["status"] == "ok");
  CHECK(status(t, lin)["bodies"].size() == 5);
  { CHECK(SceneView(d).bodies() == 6); }
  // Join: overlapping copies merge into the source body.
  REQUIRE(bs_feature_update(d, lin, R"({"direction2":null,"count":"3","spacing":"5","operation":"join"})") == BS_OK);
  t = settle(d);
  REQUIRE(status(t, lin)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    CHECK(m.body_id == ex);
    CHECK(m.bbox[0] == doctest::Approx(20));
    CHECK(m.bbox[3] == doctest::Approx(40));
    CHECK(m.n_faces == 6);
  }
  REQUIRE(bs_feature_delete(d, lin) == BS_OK);
  // Circular: 4 around Z.
  int64_t circ;
  REQUIRE(bs_feature_add(d, "pattern_circular",
                         (R"({"bodies":[")" + B + R"("],"axis":"origin/z","count":"4"})").c_str(), &circ) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, circ)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 4);
    double minX = 1e9, minY = 1e9;
    for (int i = 0; i < 4; ++i) {
      minX = std::min(minX, (double)sv.body(i).bbox[0]);
      minY = std::min(minY, (double)sv.body(i).bbox[1]);
    }
    CHECK(minX == doctest::Approx(-30));
    CHECK(minY == doctest::Approx(-30));
  }
  REQUIRE(bs_feature_delete(d, circ) == BS_OK);
  // Mirror across YZ: names carried, new body on the other side.
  int64_t mir;
  REQUIRE(bs_feature_add(d, "mirror_body", (R"({"bodies":[")" + B + R"("],"plane":"origin/yz"})").c_str(), &mir) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, mir)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 2);
    for (int i = 0; i < 2; ++i) {
      auto m = sv.body(i);
      if (m.body_id != mir) continue;
      CHECK(m.bbox[0] == doctest::Approx(-30));
      CHECK(m.bbox[3] == doctest::Approx(-20));
      CHECK(m.n_faces == 6);
      CHECK(std::string(bs_scene_face_ref(sv.s, i, 0)).find("/f" + std::to_string(ex) + ".") != std::string::npos);
    }
  }
  // The source size drives the copies.
  REQUIRE(bs_feature_update(d, ex, R"({"distance":"4"})") == BS_OK);
  settle(d);
  {
    SceneView sv(d);
    for (int i = 0; i < sv.bodies(); ++i) CHECK(sv.body(i).bbox[5] == doctest::Approx(4));
  }
  int64_t bad;
  REQUIRE(bs_feature_add(d, "pattern_circular", (R"({"bodies":[")" + B + R"("],"count":"1"})").c_str(), &bad) == BS_OK);
  t = settle(d);
  CHECK(status(t, bad)["status"] == "error");
  bs_doc_close(d);
}

TEST_CASE("3d: thin extrude and extrude up to a plane") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4], c;
  REQUIRE(bs_sk_add_rect(sk, 0, 0, 20, 10, r) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 10, 5, 2, &c) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json pr = take(pj);
  std::string ring;  // the rectangle with the hole
  for (auto& x : pr)
    if (x["holes"].size() == 1 || x.value("hole_count", 0) == 1) ring = x["id"];
  if (ring.empty())
    for (auto& x : pr)
      if (x["id"].get<std::string>().find('|') != std::string::npos) ring = x["id"];
  REQUIRE(!ring.empty());
  int64_t ex;
  std::string p = R"({"profiles":[")" + ring + R"("],"distance":"5","thin":{"thickness":"1 mm","side":"inside"}})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);  // outer wall ring + the tube around the hole, one body
#if BS_OCCT_USD_GUARD
    CHECK(sv.body(0).n_faces == 10 + 4);
#else
    // OCCT without the BlueSketch patch: periodic faces are not merged, so
    // both walls of the tube stay in two halves.
    CHECK(sv.body(0).n_faces == 10 + 6);
#endif
    double minX = 1e9, maxX = -1e9;
    for (int i = 0; i < 1; ++i) {
      minX = std::min(minX, (double)sv.body(i).bbox[0]);
      maxX = std::max(maxX, (double)sv.body(i).bbox[3]);
    }
    CHECK(minX == doctest::Approx(0).epsilon(1e-6));
    CHECK(maxX == doctest::Approx(20));
  }
  REQUIRE(bs_feature_update(d, ex, R"({"thin":{"thickness":"1 mm","side":"outside"}})") == BS_OK);
  t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  {
    SceneView sv(d);
    double minX = 1e9;
    for (int i = 0; i < sv.bodies(); ++i) minX = std::min(minX, (double)sv.body(i).bbox[0]);
    CHECK(minX == doctest::Approx(-1));
  }
  REQUIRE(bs_feature_update(d, ex, R"({"thin":{"thickness":"1 mm","side":"center"}})") == BS_OK);
  t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  {
    SceneView sv(d);
    double minX = 1e9;
    for (int i = 0; i < sv.bodies(); ++i) minX = std::min(minX, (double)sv.body(i).bbox[0]);
    CHECK(minX == doctest::Approx(-0.5));
  }
  // Up to a parallel plane.
  int64_t pl;
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"-7"})", &pl) == BS_OK);
  REQUIRE(bs_feature_move(d, pl, 0) == BS_OK);
  p = R"({"thin":null,"extent":"to","to":"feature:)" + std::to_string(pl) + R"("})";
  REQUIRE(bs_feature_update(d, ex, p.c_str()) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[2] == doctest::Approx(-7));
    CHECK(sv.body(0).bbox[5] == doctest::Approx(0).epsilon(1e-6));
  }
  // Not parallel: clear error.
  REQUIRE(bs_feature_update(d, ex, R"({"to":"origin/yz"})") == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "error");
  bs_doc_close(d);
}

TEST_CASE("3d: project model edges into a sketch as references") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  int64_t pl, sid;
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"20"})", &pl) == BS_OK);
  REQUIRE(bs_feature_add(d, "sketch", (R"({"plane":"feature:)" + std::to_string(pl) + R"("})").c_str(), &sid) == BS_OK);
  settle(d);
  char* pj;
  REQUIRE(bs_doc_sketch_refs_json(d, sid, &pj) == BS_OK);
  json r = take(pj);
  json refs = json::array();
  for (auto& e : r["edges"]) refs.push_back(e["ref"]);
  REQUIRE(refs.size() == 8);
  // A vertical edge: reported as skipped.
  std::string vertical;
  {
    SceneView sv(d);
    auto m = sv.body(0);
    for (int s = 0; s < m.n_edge_segments; ++s) {
      const float* v = m.edge_positions + 6 * s;
      if (std::abs(v[2] - v[5]) > 1) vertical = bs_scene_edge_ref(sv.s, 0, m.seg_edge[s]);
    }
  }
  refs.push_back(vertical);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  REQUIRE(bs_sk_project_edges(sk, refs.dump().c_str(), &pj) == BS_OK);
  json pr = take(pj);
  CHECK(pr["created"].size() == 8);  // top and bottom outlines (coincident in projection)
  CHECK(pr["skipped"].size() == 1);
  int64_t ext = pr["created"][0];
  const bs_sk_snapshot* snap = bs_sk_snapshot_get(sk);
  const bs_sk_entity* e = nullptr;
  for (int i = 0; i < snap->n_entities; ++i)
    if (snap->entities[i].id == ext) e = &snap->entities[i];
  REQUIRE(e);
  CHECK((e->flags & BS_SKE_EXTERNAL));
  // A new line snapped onto the projected corner with a constraint: the reference doesn't move.
  int64_t ln, c;
  REQUIRE(bs_sk_add_line(sk, 1, 1, 30, 30, &ln) == BS_OK);
  snap = bs_sk_snapshot_get(sk);
  int64_t lnStart = 0, extStart = 0;
  for (int i = 0; i < snap->n_entities; ++i) {
    if (snap->entities[i].id == ln) lnStart = snap->entities[i].pts[0];
    if (snap->entities[i].id == ext) extStart = snap->entities[i].pts[0];
  }
  int64_t cr[2] = {lnStart, extStart};
  REQUIRE(bs_sk_add_constraint(sk, BS_SKC_COINCIDENT, cr, 2, &c) == BS_OK);
  // Solid projections bound a region, also where the top and bottom outlines lie on each other.
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  CHECK(!take(pj).empty());
  // Bad input.
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  CHECK(bs_sk_project_edges(sk, "not json", nullptr) == BS_ERR_INVALID_ARG);
  REQUIRE(bs_sketch_close(sk, 0) == BS_OK);
  bs_doc_close(d);
}

TEST_CASE("3d: projections follow their edges, break, turn ordinary, hand over constraints") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box, pl, sid;
  REQUIRE(bs_feature_add(d, "primitive", R"({"shape":"box","width":"20","length":"10","height":"5"})", &box) == BS_OK);
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"20"})", &pl) == BS_OK);
  REQUIRE(bs_feature_add(d, "sketch", (R"({"plane":"feature:)" + std::to_string(pl) + R"("})").c_str(), &sid) == BS_OK);
  settle(d);
  char* pj;
  REQUIRE(bs_doc_sketch_refs_json(d, sid, &pj) == BS_OK);
  json r = take(pj);
  // Horizontal edges along x: the lowest y and the highest y.
  std::string lowRef, highRef, sideRef;
  double ylo = 1e9, yhi = -1e9;
  for (auto& e : r["edges"]) {
    auto& p = e["pts"];
    if (p.size() != 4) continue;
    double y0 = p[1], y1 = p[3], x0 = p[0], x1 = p[2];
    if (std::abs(y0 - y1) < 1e-9 && std::abs(x1 - x0) > 1) {
      if (y0 < ylo) ylo = y0, lowRef = e["ref"];
      if (y0 > yhi) yhi = y0, highRef = e["ref"];
    } else if (std::abs(x0 - x1) < 1e-9 && sideRef.empty()) {
      sideRef = e["ref"];
    }
  }
  REQUIRE(!lowRef.empty());
  REQUIRE(!highRef.empty());
  REQUIRE(!sideRef.empty());
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  REQUIRE(bs_sk_project_edges(sk, json::array({lowRef, highRef, sideRef}).dump().c_str(), &pj) == BS_OK);
  json pr = take(pj);
  REQUIRE(pr["created"].size() == 3);
  int64_t A = pr["created"][0], C = pr["created"][1], S = pr["created"][2];
  auto ent = [&](int64_t id) -> bs_sk_entity {
    const bs_sk_snapshot* snap = bs_sk_snapshot_get(sk);
    for (int i = 0; i < snap->n_entities; ++i)
      if (snap->entities[i].id == id) return snap->entities[i];
    return bs_sk_entity{};
  };
  auto xy = [&](int64_t pid, double* x, double* y) {
    bs_sk_entity e = ent(pid);
    *x = e.g[0];
    *y = e.g[1];
  };
  auto lineLen = [&](int64_t id) {
    bs_sk_entity e = ent(id);
    double x0, y0, x1, y1;
    xy(e.pts[0], &x0, &y0);
    xy(e.pts[1], &x1, &y1);
    return std::hypot(x1 - x0, y1 - y0);
  };
  CHECK(lineLen(A) == doctest::Approx(20));
  // A regular line joined to A's start, one parallel to C. S stays unreferenced.
  int64_t ln, ln2, c1, c2;
  double ax, ay;
  xy(ent(A).pts[0], &ax, &ay);
  REQUIRE(bs_sk_add_line(sk, ax - 3, ay - 7, ax - 20, ay - 30, &ln) == BS_OK);
  int64_t cr[2] = {ent(ln).pts[0], ent(A).pts[0]};
  REQUIRE(bs_sk_add_constraint(sk, BS_SKC_COINCIDENT, cr, 2, &c1) == BS_OK);
  REQUIRE(bs_sk_add_line(sk, -40, -40, -30, -35, &ln2) == BS_OK);
  int64_t pr2[2] = {ln2, C};
  REQUIRE(bs_sk_add_constraint(sk, BS_SKC_PARALLEL, pr2, 2, &c2) == BS_OK);
  // Snapping and auto-join treat projections like any geometry.
  {
    bs_sk_entity ce = ent(C);
    double cx0, cy0, cx1, cy1;
    xy(ce.pts[0], &cx0, &cy0);
    xy(ce.pts[1], &cx1, &cy1);
    bs_snap sn{};
    REQUIRE(bs_sk_snap(sk, (cx0 + cx1) / 2, cy0 + 0.3, 1.0, nullptr, nullptr, 0, &sn) == BS_OK);
    CHECK(sn.target == C);
    REQUIRE(bs_sk_snap(sk, cx1 + 0.2, cy1 + 0.1, 1.0, nullptr, nullptr, 0, &sn) == BS_OK);
    CHECK(sn.kind == BS_SNAP_POINT);
    CHECK(sn.target == ce.pts[1]);
    int64_t l3;
    // (The corners are shared with the side projection: join on the middle of C.)
    double mx = cx0 + 0.3 * (cx1 - cx0);
    REQUIRE(bs_sk_add_line(sk, mx, cy0 + 0.02, mx + 5, cy0 + 8, &l3) == BS_OK);
    const bs_sk_snapshot* snap = bs_sk_snapshot_get(sk);
    bool joined = false;
    int64_t p3 = ent(l3).pts[0];
    for (int i = 0; i < snap->n_constraints; ++i) {
      auto& k = snap->constraints[i];
      if (k.type == BS_SKC_POINT_ON_CURVE && k.refs[0] == p3 && k.refs[1] == C)
        joined = true;
    }
    CHECK(joined);
  }
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  settle(d);

  // The box gets wider: projections follow, the joined line end follows A.
  REQUIRE(bs_feature_update(d, box, R"({"width":"30"})") == BS_OK);
  json t = settle(d);
  CHECK(status(t, sid)["status"] == "ok");
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  CHECK(lineLen(A) == doctest::Approx(30));
  CHECK(lineLen(C) == doctest::Approx(30));
  {
    double lx, ly, px, py;
    xy(ent(ln).pts[0], &lx, &ly);
    xy(ent(A).pts[0], &px, &py);
    CHECK(std::hypot(lx - px, ly - py) < 1e-6);
  }
  // 0.29: S dashed (passive); projections are solid by default and bound regions.
  CHECK(!(ent(S).flags & BS_SKE_PASSIVE));
  REQUIRE(bs_sk_set_projection_passive(sk, &S, 1, 1) == BS_OK);
  CHECK((ent(S).flags & BS_SKE_PASSIVE));
  {
    char* pj = nullptr;
    REQUIRE(bs_sk_projections_json(sk, &pj) == BS_OK);
    json pl = json::parse(pj);
    bs_free(pj);
    CHECK(pl.size() >= 3);
  }
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  settle(d);

  // The edges are gone: referenced projections stay (broken), the free dashed one is deleted.
  REQUIRE(bs_feature_suppress(d, box, 1) == BS_OK);
  settle(d);
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  CHECK((ent(A).flags & BS_SKE_BROKEN));
  CHECK((ent(C).flags & BS_SKE_BROKEN));
  CHECK((ent(A).flags & BS_SKE_EXTERNAL));
  CHECK(ent(S).id == 0);
  CHECK(lineLen(A) == doctest::Approx(30));
  REQUIRE(bs_sketch_close(sk, 0) == BS_OK);
  // Back again: not broken any more.
  REQUIRE(bs_feature_suppress(d, box, 0) == BS_OK);
  settle(d);
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  CHECK_FALSE((ent(A).flags & BS_SKE_BROKEN));
  CHECK_FALSE((ent(C).flags & BS_SKE_BROKEN));
  REQUIRE(bs_sketch_close(sk, 0) == BS_OK);
  REQUIRE(bs_feature_suppress(d, box, 1) == BS_OK);
  settle(d);

  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  // C becomes an ordinary line held in place.
  REQUIRE(bs_sk_unexternal(sk, &C, 1) == BS_OK);
  CHECK_FALSE((ent(C).flags & (BS_SKE_EXTERNAL | BS_SKE_BROKEN)));
  CHECK((ent(C).flags & BS_SKE_FIXED));
  CHECK(bs_sk_unexternal(sk, &ln, 1) == BS_ERR_INVALID_ARG);
  // An end of the broken projection A: its coincidence moves to a free point; A has nothing
  // left on it and goes away. Undo brings it back.
  {
    int64_t pt;
    REQUIRE(bs_sk_add_point(sk, 100, 100, &pt) == BS_OK);
    REQUIRE(bs_sk_replace_refs(sk, ent(A).pts[0], pt, &pj) == BS_OK);
    json rp = take(pj);
    CHECK(rp["moved"].size() == 1);
    CHECK(ent(A).id == 0);
    double lx, ly, px, py;
    xy(ent(ln).pts[0], &lx, &ly);
    xy(pt, &px, &py);
    CHECK(std::hypot(lx - px, ly - py) < 1e-6);
    REQUIRE(bs_sketch_undo(sk) == BS_OK);
    CHECK(ent(A).id == A);
    // The point's own curve is not a target.
    CHECK(bs_sk_replace_refs(sk, ent(A).pts[0], A, nullptr) == BS_ERR_INVALID_ARG);
  }
  // What hung on A moves to a new line; A goes away.
  int64_t L2;
  REQUIRE(bs_sk_add_line(sk, 50, 50, 70, 50, &L2) == BS_OK);
  REQUIRE(bs_sk_replace_refs(sk, A, L2, &pj) == BS_OK);
  json rr = take(pj);
  CHECK(rr["moved"].size() == 1);
  CHECK(rr["skipped"].empty());
  CHECK(ent(A).id == 0);
  {
    double lx, ly, px, py;
    xy(ent(ln).pts[0], &lx, &ly);
    xy(ent(L2).pts[0], &px, &py);
    CHECK(std::hypot(lx - px, ly - py) < 1e-6);
  }
  // Undo brings A back with its constraint.
  REQUIRE(bs_sketch_undo(sk) == BS_OK);
  CHECK(ent(A).id == A);
  REQUIRE(bs_sketch_redo(sk) == BS_OK);
  CHECK(ent(A).id == 0);
  // Line -> point is refused.
  CHECK(bs_sk_replace_refs(sk, L2, ent(ln).pts[1], nullptr) == BS_ERR_INVALID_ARG);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  settle(d);
  // C took part in no profile before; now it is ordinary geometry.
  REQUIRE(bs_doc_sketch_curves_json(d, sid, &pj) == BS_OK);
  CHECK(take(pj).dump().find("\"broken\"") == std::string::npos);
  bs_doc_close(d);
}

TEST_CASE("3d: fillet and chamfer keep going over neighbouring edges") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t box;
  // 20 x 10 x 5 box; its top edges along x are 20 long, the side faces 5 high.
  REQUIRE(bs_feature_add(d, "primitive", R"({"shape":"box","width":"20","length":"10","height":"5"})", &box) == BS_OK);
  settle(d);
  double bb0[6];
  std::string topX, topX2, vert;
  {
    SceneView sv(d);
    auto m = sv.body(0);
    for (int k = 0; k < 6; ++k) bb0[k] = m.bbox[k];
    for (int sgi = 0; sgi < m.n_edge_segments; ++sgi) {
      const float* v = m.edge_positions + 6 * sgi;
      bool alongX = std::abs(v[0] - v[3]) > 1 && std::abs(v[1] - v[4]) < 1e-4 && std::abs(v[2] - v[5]) < 1e-4;
      std::string ref = bs_scene_edge_ref(sv.s, 0, m.seg_edge[sgi]);
      if (alongX && std::abs(v[2] - bb0[5]) < 1e-4) {
        if (topX.empty()) topX = ref;
        else if (ref != topX && topX2.empty()) topX2 = ref;
      }
      if (std::abs(v[2] - v[5]) > 1 && vert.empty()) vert = ref;
    }
  }
  REQUIRE(!topX.empty());
  REQUIRE(!topX2.empty());
  auto volume = [&]() {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    double vol = 0;
    for (int t = 0; t < m.n_triangles; ++t) {
      const float* a = m.positions + 3 * m.indices[3 * t];
      const float* b = m.positions + 3 * m.indices[3 * t + 1];
      const float* c = m.positions + 3 * m.indices[3 * t + 2];
      vol += (a[0] * (b[1] * c[2] - b[2] * c[1]) - a[1] * (b[0] * c[2] - b[2] * c[0]) + a[2] * (b[0] * c[1] - b[1] * c[0])) / 6;
    }
    return std::abs(vol);
  };
  double v0 = volume();
  CHECK(v0 == doctest::Approx(1000).epsilon(0.01));
  // Radius 6 on a top edge: larger than the 5 high side face, the ball runs over the bottom edge.
  int64_t fil;
  REQUIRE(bs_feature_add(d, "fillet", (R"({"edges":[")" + topX + R"("],"radius":"6"})").c_str(), &fil) == BS_OK);
  json t = settle(d);
  CHECK(status(t, fil)["status"] == "ok");
  double v1 = volume();
  CHECK(v1 < v0 - 20);
  CHECK(v1 > 100);
  // Both top edges along x, radius 4: each blend runs into the other's face.
  REQUIRE(bs_feature_update(d, fil, (R"({"edges":[")" + topX + R"(",")" + topX2 + R"("],"radius":"4.9"})").c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, fil)["status"] == "ok");
  CHECK(volume() < v0 - 20);
  // A chamfer larger than the side face.
  REQUIRE(bs_feature_delete(d, fil) == BS_OK);
  int64_t ch;
  REQUIRE(bs_feature_add(d, "chamfer", (R"({"edges":[")" + topX + R"("],"distance":"7"})").c_str(), &ch) == BS_OK);
  t = settle(d);
  CHECK(status(t, ch)["status"] == "ok");
  double v2 = volume();
  CHECK(v2 < v0 - 20);
  CHECK(v2 > 100);
  // Ordinary sizes still go through OCCT's own blend (faces named after the edge).
  REQUIRE(bs_feature_update(d, ch, (R"({"edges":[")" + topX + R"(",")" + vert + R"("],"distance":"1"})").c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, ch)["status"] == "ok");
  CHECK(volume() == doctest::Approx(v0 - 0.5 * 20 - 0.5 * 5).epsilon(0.02));
  REQUIRE(bs_feature_delete(d, ch) == BS_OK);
  REQUIRE(bs_feature_delete(d, box) == BS_OK);
  // Round edge: a disc 3 high, top rim rounded with radius 4 (runs over the bottom rim).
  int64_t cyl;
  REQUIRE(bs_feature_add(d, "primitive", R"({"shape":"cylinder","radius":"10","height":"3"})", &cyl) == BS_OK);
  settle(d);
  std::string rim;
  double cv0 = volume();
  {
    SceneView sv(d);
    auto m = sv.body(0);
    for (int sgi = 0; sgi < m.n_edge_segments && rim.empty(); ++sgi) {
      const float* v = m.edge_positions + 6 * sgi;
      if (std::abs(v[2] - m.bbox[5]) < 1e-4 && std::abs(v[5] - m.bbox[5]) < 1e-4) rim = bs_scene_edge_ref(sv.s, 0, m.seg_edge[sgi]);
    }
  }
  REQUIRE(!rim.empty());
  REQUIRE(bs_feature_add(d, "fillet", (R"({"edges":[")" + rim + R"("],"radius":"4"})").c_str(), &fil) == BS_OK);
  t = settle(d);
  CHECK(status(t, fil)["status"] == "ok");
  double cv1 = volume();
  CHECK(cv1 < cv0 - 10);
  CHECK(cv1 > cv0 / 3);
  bs_doc_close(d);
}

// A leaning post grown into a thin ring: seams of one cylinder cut into pieces, a
// sliver beside the edge, a slight bend of the edge, a ledge narrower than the radius.
TEST_CASE("3d: fillet where a leaning post meets a ring") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  auto circle = [&](double y, double r, double hole) {
    int64_t sid, c;
    REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
    bs_sketch* sk;
    REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
    REQUIRE(bs_sk_add_circle(sk, 0, y, r, &c) == BS_OK);
    if (hole > 0) REQUIRE(bs_sk_add_circle(sk, 0, y, hole, &c) == BS_OK);
    REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
    char* pj;
    REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
    // With a hole: the region that has it, i.e. the one with the larger bounds.
    std::string best;
    for (auto& q : take(pj))
      if (best.empty() || q["id"].get<std::string>().find('|') != std::string::npos) best = q["id"].get<std::string>();
    return best;
  };
  std::string ring = circle(0, 27.5, 25), post = circle(28.1, 3.1, 0);
  int64_t lean, line[3];
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/yz"})", &lean) == BS_OK);
  {
    bs_sketch* sk;
    REQUIRE(bs_sketch_open(d, lean, &sk) == BS_OK);
    REQUIRE(bs_sk_add_line(sk, 28.1, 0, 28.1 + 8 * std::tan(10 * M_PI / 180), 8, line) == BS_OK);
    REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  }
  auto extrude = [&](const std::string& prof, const char* dist, const char* op, bool leaning) {
    int64_t id;
    std::string p = R"({"profiles":[")" + prof + R"("],"distance":")" + dist + R"(","operation":")" + op + "\"";
    if (leaning) p += R"(,"direction_ref":"sketch:)" + std::to_string(lean) + "/" + std::to_string(line[0]) + "\"";
    REQUIRE(bs_feature_add(d, "extrude", (p + "}").c_str(), &id) == BS_OK);
    json f = status(settle(d), id);
    CHECK_MESSAGE(f["status"] == "ok", f.dump());
  };
  extrude(ring, "-0.8", "new", false);
  extrude(ring, "4", "join", false);
  extrude(post, "-0.8", "join", false);
  extrude(post, "10", "join", true);

  // From a fine STL: the display mesh is too coarse for a couple of mm3.
  bs_set_event_callback(onEv, nullptr);
  auto volume = [&]() {
    std::string path = (std::filesystem::temp_directory_path() / "bs_test_leaning_post.stl").string();
    bs_stl_options o{1, BS_STL_CUSTOM, 0.002, 0.05, 0, 0};
    int64_t job;
    gJobDone = 0;
    REQUIRE(bs_export_stl(d, path.c_str(), nullptr, 0, &o, &job) == BS_OK);
    for (int i = 0; i < 4000 && gJobDone == 0; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
    REQUIRE(gJobDone == 1);
    REQUIRE(gJobStatus == BS_OK);
    std::ifstream f(path, std::ios::binary);
    std::string bin((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    f.close();
    std::filesystem::remove(path);
    double vol = 0;
    for (size_t at = 84; at + 50 <= bin.size(); at += 50) {
      float v[9];
      std::memcpy(v, bin.data() + at + 12, sizeof v);
      const float *a = v, *b = v + 3, *c = v + 6;
      vol += (a[0] * (b[1] * c[2] - b[2] * c[1]) - a[1] * (b[0] * c[2] - b[2] * c[0]) + a[2] * (b[0] * c[1] - b[1] * c[0])) / 6;
    }
    return vol;
  };
  // The edges between post and ring: up the wall at x > 0, and on top of the ring.
  std::set<std::string> wall, top;
  {
    SceneView sv(d);
    auto m = sv.body(0);
    const double tan10 = std::tan(10 * M_PI / 180);
    std::map<std::string, std::array<int, 3>> seen;  // segments, on the wall edge, on the top edge
    for (int i = 0; i < m.n_edge_segments; ++i) {
      const float* v = m.edge_positions + 6 * i;
      auto& n = seen[bs_scene_edge_ref(sv.s, 0, m.seg_edge[i])];
      ++n[0];
      bool onPost = true, onRing = true, flat = true;
      for (const float* q : {v, v + 3}) {
        onPost &= std::abs(std::hypot(q[0], q[1] - 28.1 - std::max(0.f, q[2]) * tan10) - 3.1) < 0.02;
        onRing &= std::abs(std::hypot(q[0], q[1]) - 27.5) < 0.02;
        flat &= std::abs(q[2] - 4) < 1e-3;
      }
      if (onPost && onRing && !flat && v[0] > 0 && std::abs(v[2] - v[5]) > 1e-3) ++n[1];
      if (onPost && flat) ++n[2];
    }
    for (auto& [ref, n] : seen) {
      if (n[1] == n[0]) wall.insert(ref);
      if (n[2] == n[0]) top.insert(ref);
    }
  }
  REQUIRE(wall.size() == 2);
  REQUIRE(!top.empty());
  double v0 = volume();
  auto fillet = [&](const std::set<std::string>& edges, const char* r) {
    int64_t id;
    REQUIRE(bs_feature_add(d, "fillet", json{{"edges", edges}, {"radius", r}}.dump().c_str(), &id) == BS_OK);
    json f = status(settle(d), id);
    CHECK_MESSAGE(f["status"] == "ok", f.dump());
    return id;
  };
  int64_t f1 = fillet(wall, "2");
  double v1 = volume();
  CHECK(v1 - v0 == doctest::Approx(2.83).epsilon(0.05));
  // The joint cuts the wall edge in two; either piece alone rounds the whole side.
  for (auto& one : wall) {
    REQUIRE(bs_feature_delete(d, f1) == BS_OK);
    f1 = fillet({one}, "2");
    CHECK_MESSAGE(volume() == doctest::Approx(v1).epsilon(1e-5), one);
  }
  // The ledge is 0.7 wide at its narrowest, the ball rests on its inner edge.
  // This one also passes over the end of the first fillet.
  int64_t f2 = fillet(top, "3");
  double v2 = volume();
  CHECK(v2 - v1 == doctest::Approx(8.92).epsilon(0.05));
  // Alone.
  REQUIRE(bs_feature_delete(d, f2) == BS_OK);
  REQUIRE(bs_feature_delete(d, f1) == BS_OK);
  settle(d);
  CHECK(volume() == doctest::Approx(v0).epsilon(1e-6));  // the blend left the body before it alone
  fillet(top, "1");
  double v3 = volume();
  CHECK(v3 - v0 == doctest::Approx(1.08).epsilon(0.05));
  // A size that can't be: an honest error, the body stays.
  int64_t big;
  REQUIRE(bs_feature_add(d, "fillet", json{{"edges", wall}, {"radius", "200"}}.dump().c_str(), &big) == BS_OK);
  CHECK(status(settle(d), big)["status"] == "error");
  CHECK(volume() == doctest::Approx(v3).epsilon(1e-4));
  bs_set_event_callback(nullptr, nullptr);
  bs_doc_close(d);
}

// A wall edge cut in two where a post starts to lean: OCCT can't round one piece
// alone, and the other is the only way to go on, so either piece is enough.
TEST_CASE("3d: one piece of a cut edge rounds the whole side") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t flat, lean, ring, inner, post, line[3];
  bs_sketch* sk;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &flat) == BS_OK);
  REQUIRE(bs_sketch_open(d, flat, &sk) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 27.5, &ring) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 25, &inner) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 0, 28.1, 3.1, &post) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/yz"})", &lean) == BS_OK);
  REQUIRE(bs_sketch_open(d, lean, &sk) == BS_OK);
  REQUIRE(bs_sk_add_line(sk, 28.1, 0, 28.1 + 8 * std::tan(10 * M_PI / 180), 8, line) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, flat, &pj) == BS_OK);
  std::vector<std::string> base, posts, rings;
  for (auto& q : take(pj)) {
    std::string id = q["id"].get<std::string>();
    if (id.find(std::to_string(post) + "+") != std::string::npos) posts.push_back(id);
    if (id.find(":" + std::to_string(ring) + "+") != std::string::npos) rings.push_back(id);
    if (id.find(":" + std::to_string(inner) + "+") == std::string::npos) base.push_back(id);
  }
  REQUIRE(posts.size() == 2);
  REQUIRE(rings.size() == 2);
  REQUIRE(base.size() == 3);
  auto add = [&](const char* type, const json& p) {
    int64_t id;
    REQUIRE(bs_feature_add(d, type, p.dump().c_str(), &id) == BS_OK);
    return status(settle(d), id);
  };
  CHECK(add("extrude", {{"profiles", base}, {"distance", "-0.8"}, {"operation", "new"}})["status"] == "ok");
  CHECK(add("extrude", {{"profiles", posts},
                        {"distance", "10"},
                        {"operation", "join"},
                        {"direction_ref", "sketch:" + std::to_string(lean) + "/" + std::to_string(line[0])}})["status"] == "ok");
  CHECK(add("extrude", {{"profiles", rings}, {"distance", "4"}, {"operation", "join"}})["status"] == "ok");
  // The two pieces at x > 0: below the plane of the sketch and above it.
  std::vector<std::string> wall;
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    std::map<std::string, bool> on;
    for (int i = 0; i < m.n_edge_segments; ++i) {
      const float* v = m.edge_positions + 6 * i;
      bool& ok = on.emplace(bs_scene_edge_ref(sv.s, 0, m.seg_edge[i]), true).first->second;
      ok &= std::abs(v[2] - v[5]) > 1e-3;
      for (const float* q : {v, v + 3}) ok &= q[0] > 2 && std::abs(std::hypot(q[0], q[1]) - 27.5) < 0.02;
    }
    for (auto& [ref, ok] : on)
      if (ok) wall.push_back(ref);
  }
  REQUIRE(wall.size() == 2);
  auto rounded = [&](const std::vector<std::string>& edges, const char* r) {
    json f = add("fillet", {{"edges", edges}, {"radius", r}});
    CHECK_MESSAGE(f["status"] == "ok", f.dump());
    double top = -1e9, low = 1e9;  // height of the rounded faces
    {
      SceneView sv(d);
      auto m = sv.body(0);
      for (int t = 0; t < m.n_triangles; ++t) {
        std::string ref = bs_scene_face_ref(sv.s, 0, m.tri_face[t]);
        if (ref.find(".r:") == std::string::npos) continue;
        for (int k = 0; k < 3; ++k) {
          double z = m.positions[3 * m.indices[3 * t + k] + 2];
          top = std::max(top, z), low = std::min(low, z);
        }
      }
    }
    REQUIRE(bs_feature_delete(d, f["id"].get<int64_t>()) == BS_OK);
    settle(d);
    return std::make_pair(low, top);
  };
  for (const char* r : {"0.5", "2.3"})
    for (auto& edges : {std::vector<std::string>{wall[0]}, std::vector<std::string>{wall[1]}, wall}) {
      auto [low, top] = rounded(edges, r);
      CHECK(low == doctest::Approx(-0.8).epsilon(0.01));
      CHECK(top == doctest::Approx(4).epsilon(0.01));
    }
  bs_doc_close(d);
}

#if defined(_WIN32)
// The arc where the leaning part of a post starts from the upright one: OCCT reads
// through a null pointer there, which used to end the whole process.
TEST_CASE("3d: a null access inside OCCT's fillet does not end the program") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  // All circles in one sketch: the post's outline is then cut where the ring crosses it.
  int64_t flat, lean, ring, inner, post, line[3];
  bs_sketch* sk;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &flat) == BS_OK);
  REQUIRE(bs_sketch_open(d, flat, &sk) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 27.5, &ring) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 25, &inner) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 0, 28.1, 3.1, &post) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/yz"})", &lean) == BS_OK);
  REQUIRE(bs_sketch_open(d, lean, &sk) == BS_OK);
  REQUIRE(bs_sk_add_line(sk, 28.1, 0, 28.1 + 8 * std::tan(10 * M_PI / 180), 8, line) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, flat, &pj) == BS_OK);
  std::vector<std::string> base, posts;  // ring and post; the post alone
  for (auto& q : take(pj)) {
    std::string id = q["id"].get<std::string>();
    if (id.find(std::to_string(post) + "+") != std::string::npos) posts.push_back(id);
    if (id.find(":" + std::to_string(inner) + "+") == std::string::npos) base.push_back(id);
  }
  REQUIRE(posts.size() == 2);
  REQUIRE(base.size() == 3);
  auto add = [&](const char* type, const json& p) {
    int64_t id;
    REQUIRE(bs_feature_add(d, type, p.dump().c_str(), &id) == BS_OK);
    return status(settle(d), id);
  };
  CHECK(add("extrude", {{"profiles", base}, {"distance", "-0.8"}, {"operation", "new"}})["status"] == "ok");
  CHECK(add("extrude", {{"profiles", posts},
                        {"distance", "10"},
                        {"operation", "join"},
                        {"direction_ref", "sketch:" + std::to_string(lean) + "/" + std::to_string(line[0])}})["status"] == "ok");
  std::set<std::string> foot;
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    std::map<std::string, bool> on;
    for (int i = 0; i < m.n_edge_segments; ++i) {
      const float* v = m.edge_positions + 6 * i;
      bool& ok = on.emplace(bs_scene_edge_ref(sv.s, 0, m.seg_edge[i]), true).first->second;
      for (const float* q : {v, v + 3})
        ok &= std::abs(q[2]) < 1e-3 && std::abs(std::hypot(q[0], q[1] - 28.1) - 3.1) < 0.02 &&
              std::hypot(q[0], q[1]) > 27.45;
    }
    for (auto& [ref, ok] : on)
      if (ok) foot.insert(ref);
  }
  REQUIRE(foot.size() == 1);
  for (const char* r : {"0.5", "2.3"}) {
    json f = add("fillet", {{"edges", foot}, {"radius", r}});
    // Rounded another way or refused with a reason; either way there is still a body.
    INFO(f.dump());
    if (f["status"] != "ok") {
      CHECK(f["status"] == "error");
      CHECK(f["message"].is_string());
    }
    CHECK(SceneView(d).bodies() == 1);
    REQUIRE(bs_feature_delete(d, f["id"].get<int64_t>()) == BS_OK);
    settle(d);
  }
  // The kernel still works after the fault.
  CHECK(add("primitive", {{"shape", "box"}, {"width", "5"}, {"length", "5"}, {"height", "5"}})["status"] == "ok");
  bs_doc_close(d);
}
#endif

namespace {
std::vector<std::pair<std::string, std::string>> unzip(const uint8_t* d, size_t n) {
  std::vector<std::pair<std::string, std::string>> out;
  mz_zip_archive z{};
  REQUIRE(mz_zip_reader_init_mem(&z, d, n, 0));
  for (mz_uint i = 0; i < mz_zip_reader_get_num_files(&z); ++i) {
    mz_zip_archive_file_stat st;
    mz_zip_reader_file_stat(&z, i, &st);
    size_t sz;
    void* p = mz_zip_reader_extract_to_heap(&z, i, &sz, 0);
    out.push_back({st.m_filename, std::string((char*)p, sz)});
    mz_free(p);
  }
  mz_zip_reader_end(&z);
  return out;
}
std::vector<uint8_t> rezip(const std::vector<std::pair<std::string, std::string>>& es) {
  mz_zip_archive z{};
  REQUIRE(mz_zip_writer_init_heap(&z, 0, 0));
  for (auto& [n, d] : es) REQUIRE(mz_zip_writer_add_mem(&z, n.c_str(), d.data(), d.size(), MZ_DEFAULT_COMPRESSION));
  void* buf;
  size_t sz;
  REQUIRE(mz_zip_writer_finalize_heap_archive(&z, &buf, &sz));
  std::vector<uint8_t> v((uint8_t*)buf, (uint8_t*)buf + sz);
  mz_free(buf);
  mz_zip_writer_end(&z);
  return v;
}
std::vector<uint8_t> boxFile(double w, bool withPlane) {
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, w, 10, &prof);
  int64_t ex;
  std::string p = R"({"profiles":[")" + prof + R"("],"distance":"5"})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex) == BS_OK);
  if (withPlane) {
    int64_t pl;
    REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"3"})", &pl) == BS_OK);
  }
  json t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  uint8_t* data;
  size_t len;
  REQUIRE(bs_doc_save_buffer(d, &data, &len) == BS_OK);
  std::vector<uint8_t> v(data, data + len);
  bs_free(data);
  bs_doc_close(d);
  return v;
}
}  // namespace

TEST_CASE("3d: geometry cache in .bsk") {
  if (!bs_has_3d()) return;
  auto a = boxFile(20, true);
  auto ea = unzip(a.data(), a.size());
  std::map<std::string, std::string> ma(ea.begin(), ea.end());
  REQUIRE(ma.count("cache/states.json"));
  REQUIRE(ma.count("cache/shapes.brep"));
  REQUIRE(ma.count("cache/meshes.bin"));
  CHECK(ma["cache/shapes.brep"].find("Open CASCADE Topology") != std::string::npos);  // binary BRep
  json cs = json::parse(ma["cache/states.json"]);
  CHECK(cs["version"] == 1);
  CHECK(cs["features"].size() >= 3);

  // Normal open: cache used, same model.
  bs_doc* d;
  uint32_t fl = 0;
  REQUIRE(bs_doc_open_buffer(a.data(), a.size(), &d, &fl) == BS_OK);
  CHECK((fl & BS_OPEN_CACHE_USED) != 0);
  json t = settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(20));
    CHECK(sv.body(0).n_faces == 6);
  }
  for (auto& f : t["features"]) CHECK(f["status"] == "ok");
  bs_doc_close(d);

  // Proof that geometry comes from the cache, not a rebuild: swap in the
  // shapes and meshes of a 30 mm box (same topology). The document still
  // says 20 mm. The meshes are on screen right after open, before any
  // recompute.
  auto b = boxFile(30, true);
  auto eb = unzip(b.data(), b.size());
  std::string brepB, meshB;
  for (auto& [n, x] : eb)
    if (n == "cache/shapes.brep") brepB = x;
    else if (n == "cache/meshes.bin") meshB = x;
  REQUIRE(!brepB.empty());
  REQUIRE(!meshB.empty());
  for (auto& [n, x] : ea)
    if (n == "cache/shapes.brep") x = brepB;
    else if (n == "cache/meshes.bin") x = meshB;
  auto mixed = rezip(ea);
  REQUIRE(bs_doc_open_buffer(mixed.data(), mixed.size(), &d, &fl) == BS_OK);
  CHECK((fl & BS_OPEN_CACHE_USED) != 0);
  {
    SceneView sv(d);  // no settle: shown at once from meshes.bin
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(30));
  }
  t = settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(30));  // cached shape shown
  }
  for (auto& f : t["features"]) CHECK(f["status"] == "ok");
  // An edit rebuilds from the document: back to the real 20 mm.
  int64_t ex = -1;
  for (auto& f : t["features"])
    if (f["type"] == "extrude") ex = f["id"];
  REQUIRE(bs_feature_update(d, ex, R"({"distance":"6"})") == BS_OK);
  t = settle(d);
  {
    SceneView sv(d);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(20));
    CHECK(sv.body(0).bbox[5] == doctest::Approx(6));
  }
  bs_doc_close(d);

  // Only meshes.bin swapped: the stored meshes are drawn, not rebuilt.
  for (auto& [n, x] : ea)
    if (n == "cache/shapes.brep") x = ma["cache/shapes.brep"];
  auto meshOnly = rezip(ea);
  REQUIRE(bs_doc_open_buffer(meshOnly.data(), meshOnly.size(), &d, &fl) == BS_OK);
  settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(30));
  }
  bs_doc_close(d);

  // document.json changed (CRC mismatch): feature keys decide, the cache
  // still serves what matches.
  for (auto& [n, x] : ea)
    if (n == "document.json") x += " ";
  auto edited = rezip(ea);
  REQUIRE(bs_doc_open_buffer(edited.data(), edited.size(), &d, &fl) == BS_OK);
  CHECK((fl & BS_OPEN_CACHE_USED) != 0);
  settle(d);
  {
    SceneView sv(d);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(30));
  }
  bs_doc_close(d);

  // Garbage in the cache: never fatal, plain rebuild.
  for (auto& [n, x] : ea)
    if (n == "document.json") x.pop_back();
    else if (n == "cache/shapes.brep") x = "not a brep";
    else if (n == "cache/meshes.bin") x = "BSM1garbage";
  auto bad = rezip(ea);
  REQUIRE(bs_doc_open_buffer(bad.data(), bad.size(), &d, &fl) == BS_OK);
  settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(20));
  }
  bs_doc_close(d);
}

TEST_CASE("3d: geometry cache survives a save right after open") {
  if (!bs_has_3d()) return;
  auto a = boxFile(20, true);
  // Opened and saved again at once (rename / duplicate / closing during the
  // opening recompute): the file keeps a usable cache either way.
  bs_doc* d;
  uint32_t fl = 0;
  REQUIRE(bs_doc_open_buffer(a.data(), a.size(), &d, &fl) == BS_OK);
  uint8_t* data = nullptr;
  size_t len = 0;
  REQUIRE(bs_doc_save_buffer(d, &data, &len) == BS_OK);
  std::vector<uint8_t> b(data, data + len);
  bs_free(data);
  settle(d);
  bs_doc_close(d);
  auto eb = unzip(b.data(), b.size());
  std::map<std::string, std::string> mb(eb.begin(), eb.end());
  REQUIRE(mb.count("cache/states.json"));
  REQUIRE(mb.count("cache/shapes.brep"));
  CHECK(mb.count("cache/meshes.bin"));
  REQUIRE(bs_doc_open_buffer(b.data(), b.size(), &d, &fl) == BS_OK);
  CHECK((fl & BS_OPEN_CACHE_USED) != 0);
  json t = settle(d);
  {
    // Unchanged model: saved again with the very same cache entries.
    REQUIRE(bs_doc_save_buffer(d, &data, &len) == BS_OK);
    std::vector<uint8_t> again(data, data + len);
    bs_free(data);
    auto eg = unzip(again.data(), again.size());
    std::map<std::string, std::string> mg(eg.begin(), eg.end());
    CHECK(mg["cache/shapes.brep"] == mb["cache/shapes.brep"]);
    CHECK(mg["cache/meshes.bin"] == mb["cache/meshes.bin"]);
  }
  for (auto& f : t["features"]) CHECK(f["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[3] == doctest::Approx(20));
  }
  // An edit after opening: the saved cache follows the document; the stale
  // entries are recomputed on the next open, never shown as current.
  int64_t ex = -1;
  for (auto& f : t["features"])
    if (f["type"] == "extrude") ex = f["id"];
  REQUIRE(bs_feature_update(d, ex, R"({"distance":"7"})") == BS_OK);
  settle(d);
  REQUIRE(bs_doc_save_buffer(d, &data, &len) == BS_OK);
  std::vector<uint8_t> c(data, data + len);
  bs_free(data);
  bs_doc_close(d);
  REQUIRE(bs_doc_open_buffer(c.data(), c.size(), &d, &fl) == BS_OK);
  CHECK((fl & BS_OPEN_CACHE_USED) != 0);
  settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[5] == doctest::Approx(7));
  }
  bs_doc_close(d);
}

TEST_CASE("3d: extrude from a body face, along a direction, and sweep along a path") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 20, 10, &prof);
  int64_t ex;
  std::string p = R"({"profiles":[")" + prof + R"("],"distance":"5"})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex) == BS_OK);
  settle(d);
  // 1) The top face of the box as a profile: grows the box upward.
  std::string top = "face:" + std::to_string(ex) + "/f" + std::to_string(ex) + ".end";
  int64_t ex2;
  p = R"({"profiles":[")" + top + R"("],"distance":"3","operation":"join"})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex2) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, ex2)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[5] == doctest::Approx(8));
    CHECK(sv.body(0).n_faces == 6);  // coplanar walls merged
  }
  // Cut down into the box from the same face (negative length goes inside).
  REQUIRE(bs_feature_update(d, ex2, R"({"distance":"-2","operation":"cut"})") == BS_OK);
  t = settle(d);
  REQUIRE(status(t, ex2)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    CHECK(sv.body(0).bbox[5] == doctest::Approx(3));
  }
  // Side face as a revolve profile about a model edge: the quarter turn stays one valid body.
  int64_t rv;
  std::string side = "face:" + std::to_string(ex);
  {
    SceneView sv(d);
    for (int f = 0; f < sv.body(0).n_faces; ++f) {
      std::string r = bs_scene_face_ref(sv.s, 0, f);
      if (r.find(".s:") != std::string::npos) {
        side = r;
        break;
      }
    }
  }
  REQUIRE(side.find(".s:") != std::string::npos);
  REQUIRE(bs_feature_delete(d, ex2) == BS_OK);
  settle(d);
  // 2) Direction from a sketch line on XZ, 45 degrees: an oblique prism.
  int64_t sxz;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &sxz) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sxz, &sk) == BS_OK);
  int64_t ln[3];
  REQUIRE(bs_sk_add_line(sk, 0, 0, 10, 10, ln) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  t = settle(d);
  json lineFrame;
  int64_t ob;
  std::string prof2;
  rectSketch(d, "origin/xy", 100, 0, 110, 10, &prof2);
  p = R"({"profiles":[")" + prof2 + R"("],"distance":"10","direction_ref":"sketch:)" + std::to_string(sxz) + "/" +
      std::to_string(ln[0]) + R"("})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ob) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, ob)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 2);
    bs_body_mesh m = sv.body(1);
    double s = 10 / std::sqrt(2.0);
    // direction (1,0,±1)/sqrt2 turned to the sketch front (+z)
    CHECK(std::abs(m.bbox[5]) == doctest::Approx(s));
    CHECK(m.bbox[3] - m.bbox[0] == doctest::Approx(10 + s));
  }
  // Up to a plane along the direction: the cap ends on z = 4.
  int64_t pl;
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"4"})", &pl) == BS_OK);
  REQUIRE(bs_feature_move(d, pl, 0) == BS_OK);
  p = R"({"extent":"to","to":"feature:)" + std::to_string(pl) + R"("})";
  REQUIRE(bs_feature_update(d, ob, p.c_str()) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, ob)["status"] == "ok");
  {
    SceneView sv(d);
    CHECK(sv.body(1).bbox[5] == doctest::Approx(4));
    CHECK(sv.body(1).bbox[3] - sv.body(1).bbox[0] == doctest::Approx(14));
  }
  // Direction in the profile plane: clear error. Model edge as direction works.
  REQUIRE(bs_feature_update(d, ob, R"({"extent":"distance","direction_ref":"origin/x"})") == BS_OK);
  t = settle(d);
  CHECK(status(t, ob)["status"] == "error");
  REQUIRE(bs_feature_update(d, ob, R"({"direction_ref":"origin/z"})") == BS_OK);
  t = settle(d);
  CHECK(status(t, ob)["status"] == "ok");
  // Built outside the macro: MSVC cannot parse this raw string inside REQUIRE.
  const std::string dirTop = R"({"direction_ref":")" + top + "\"}";
  REQUIRE(bs_feature_update(d, ob, dirTop.c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, ob)["status"] == "ok");

  // 3) Sweep: circle r=1 on XY along a path on XZ: up 20, then a quarter arc.
  int64_t sc, sp, sw;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sc) == BS_OK);
  REQUIRE(bs_sketch_open(d, sc, &sk) == BS_OK);
  int64_t circ;
  REQUIRE(bs_sk_add_circle(sk, -50, 0, 1, &circ) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sc, &pj) == BS_OK);
  json pr = take(pj);
  REQUIRE(pr.size() == 1);
  std::string cprof = pr[0]["id"];
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &sp) == BS_OK);
  REQUIRE(bs_sketch_open(d, sp, &sk) == BS_OK);
  int64_t l2[3], arc[3];
  REQUIRE(bs_sk_add_line(sk, -50, 0, -50, 20, l2) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  t = settle(d);
  p = R"({"profiles":[")" + cprof + R"("],"path":["sketch:)" + std::to_string(sp) + "/" + std::to_string(l2[0]) + R"("]})";
  REQUIRE(bs_feature_add(d, "sweep", p.c_str(), &sw) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, sw)["status"] == "ok");
  int nb;
  {
    SceneView sv(d);
    nb = sv.bodies();
    bs_body_mesh m = sv.body(nb - 1);
    CHECK(m.bbox[0] == doctest::Approx(-51));
    CHECK(std::abs(m.bbox[5] - m.bbox[2]) == doctest::Approx(20));
    CHECK(m.n_faces <= 4);  // side (maybe split at the seam) + 2 caps
  }
  // Add a tangent quarter arc to the path (in any order).
  REQUIRE(bs_sketch_open(d, sp, &sk) == BS_OK);
  double kPi = 3.14159265358979323846;
  // the line's top end is at sketch (-50, 20); the arc centre is 10 to the right
  REQUIRE(bs_sk_add_arc(sk, -40, 20, 10, kPi / 2, kPi, arc) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  p = R"({"path":["sketch:)" + std::to_string(sp) + "/" + std::to_string(arc[0]) + R"(","sketch:)" +
      std::to_string(sp) + "/" + std::to_string(l2[0]) + R"("]})";
  REQUIRE(bs_feature_update(d, sw, p.c_str()) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, sw)["status"] == "ok");
  {
    SceneView sv(d);
    bs_body_mesh m = sv.body(sv.bodies() - 1);
    CHECK(m.bbox[0] == doctest::Approx(-51));
    CHECK(m.bbox[3] == doctest::Approx(-40));
  }
  // A path with a gap: clear error.
  REQUIRE(bs_sketch_open(d, sp, &sk) == BS_OK);
  int64_t gap[3];
  REQUIRE(bs_sk_add_line(sk, 0, 50, 10, 50, gap) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  p = R"({"path":["sketch:)" + std::to_string(sp) + "/" + std::to_string(gap[0]) + R"(","sketch:)" +
      std::to_string(sp) + "/" + std::to_string(l2[0]) + R"("]})";
  REQUIRE(bs_feature_update(d, sw, p.c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, sw)["status"] == "error");
  // Model edge as the path: a vertical box edge (between two side walls).
  {
    std::string er;
    {
      SceneView sv(d);
      for (int e = 0; e < sv.body(0).n_edges && er.empty(); ++e) {
        std::string r = bs_scene_edge_ref(sv.s, 0, e);
        size_t a = r.find(".s:");
        if (a != std::string::npos && r.find(".s:", a + 3) != std::string::npos) er = r;
      }
    }
    REQUIRE(!er.empty());
    p = R"({"path":[")" + er + R"("]})";
    REQUIRE(bs_feature_update(d, sw, p.c_str()) == BS_OK);
    t = settle(d);
    CHECK(status(t, sw)["status"] == "ok");
  }
  // 4) Revolve a body face about the axis of a sketch circle.
  int64_t sa, rv2, cc;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sa) == BS_OK);
  REQUIRE(bs_sketch_open(d, sa, &sk) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, -30, -30, 2, &cc) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  settle(d);
  p = R"({"profiles":[")" + side + R"("],"axis":"sketch:)" + std::to_string(sa) + "/" + std::to_string(cc) +
      R"(","angle_type":"angle","angle":"90 deg"})";
  REQUIRE(bs_feature_add(d, "revolve", p.c_str(), &rv2) == BS_OK);
  t = settle(d);
  CHECK(status(t, rv2)["status"] == "ok");
  (void)rv;
  bs_doc_close(d);
}

TEST_CASE("3d: body pattern along a path; sketch path pattern through the C API") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", -1, -1, 1, 1, &prof);
  int64_t ex;
  std::string p = R"({"profiles":[")" + prof + R"("],"distance":"2"})";
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex) == BS_OK);
  // Path in XY: line (0,0)-(40,0) and a quarter arc up to (60,20).
  int64_t sp;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sp) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sp, &sk) == BS_OK);
  int64_t l1, a1;
  const double kPi = 3.14159265358979323846;
  REQUIRE(bs_sk_add_line(sk, 0, 0, 40, 0, &l1) == BS_OK);
  REQUIRE(bs_sk_add_arc(sk, 40, 20, 20, -kPi / 2, 0, &a1) == BS_OK);
  // Sketch path pattern through the C API on the same path.
  int64_t c;
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 0.5, &c) == BS_OK);
  int64_t path[2] = {l1, a1};
  char* js;
  REQUIRE(bs_sk_pattern_path(sk, &c, 1, path, 2, 3, 0, 0, &js) == BS_OK);
  json pj = take(js);
  CHECK(pj["copies"].size() == 2);
  REQUIRE(bs_sk_patterns_json(sk, &js) == BS_OK);
  json pl = take(js);
  REQUIRE(pl.size() == 1);
  CHECK(pl[0]["kind"] == "path");
  REQUIRE(bs_sk_pattern_unlink(sk, pl[0]["id"].get<int64_t>()) == BS_OK);
  REQUIRE(bs_sk_patterns_json(sk, &js) == BS_OK);
  CHECK(take(js).empty());
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  settle(d);
  int64_t pp;
  p = R"({"bodies":["body:)" + std::to_string(ex) + R"("],"path":["sketch:)" + std::to_string(sp) + "/" +
      std::to_string(l1) + R"(","sketch:)" + std::to_string(sp) + "/" + std::to_string(a1) + R"("],"count":"3","align":true})";
  REQUIRE(bs_feature_add(d, "pattern_path", p.c_str(), &pp) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, pp)["status"] == "ok");
  double L = 40 + 20 * kPi / 2;
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 3);
    bool sawEnd = false, sawMid = false;
    for (int i = 0; i < 3; ++i) {
      auto b = sv.body(i);
      double cx = (b.bbox[0] + b.bbox[3]) / 2, cy = (b.bbox[1] + b.bbox[4]) / 2;
      if (std::abs(cx - 60) < 1e-6 && std::abs(cy - 20) < 1e-6) sawEnd = true;
      if (std::abs(cx - L / 2) < 1e-5 && std::abs(cy) < 1e-6) sawMid = true;
    }
    CHECK(sawEnd);
    CHECK(sawMid);
  }
  // Fixed spacing that does not fit: clear error.
  REQUIRE(bs_feature_update(d, pp, R"({"spacing":"50"})") == BS_OK);
  t = settle(d);
  CHECK(status(t, pp)["status"] == "error");
  REQUIRE(bs_feature_update(d, pp, R"({"spacing":"10","operation":"join"})") == BS_OK);
  t = settle(d);
  CHECK(status(t, pp)["status"] == "ok");
  bs_doc_close(d);
}

TEST_CASE("3d: primitives, shell, draft, scale, offset face, thicken, loft, hole, coil, pipe") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  auto add = [&](const char* type, const std::string& p) {
    int64_t id;
    REQUIRE(bs_feature_add(d, type, p.c_str(), &id) == BS_OK);
    return id;
  };
  auto bodyBox = [&](int64_t bid, double* bb) {
    SceneView sv(d);
    for (int i = 0; i < sv.bodies(); ++i) {
      bs_body_mesh m = sv.body(i);
      if (m.body_id == bid) {
        for (int k = 0; k < 6; ++k) bb[k] = m.bbox[k];
        return m.n_faces;
      }
    }
    FAIL("no body");
    return 0;
  };
  double bb[6];
  int64_t box = add("primitive", R"({"shape":"box","width":"20","length":"10","height":"5"})");
  int64_t cyl = add("primitive", R"({"shape":"cylinder","position":[50,0],"radius":"4","height":"10"})");
  int64_t sph = add("primitive", R"({"shape":"sphere","position":[100,0],"radius":"3"})");
  int64_t tor = add("primitive", R"({"shape":"torus","position":[150,0],"radius":"10","radius2":"2"})");
  json t = settle(d);
  for (int64_t id : {box, cyl, sph, tor}) CHECK(status(t, id)["status"] == "ok");
  CHECK(bodyBox(box, bb) == 6);
  CHECK(bb[3] == doctest::Approx(20));
  CHECK(bb[5] == doctest::Approx(5));
  bodyBox(cyl, bb);
  CHECK(bb[0] == doctest::Approx(46));
  CHECK(bb[5] == doctest::Approx(10));
  bodyBox(tor, bb);
  CHECK(bb[3] - bb[0] == doctest::Approx(24));
  // Shell: open the top, 1 mm walls.
  // find the top face by trying each: the shell of the top face keeps the bbox
  std::string shellFace;
  for (int f = 1; f <= 6 && shellFace.empty(); ++f) {
    std::string r = "face:" + std::to_string(box) + "/f" + std::to_string(box) + ".p" + std::to_string(f);
    int64_t sh = add("shell", R"({"faces":[")" + r + R"("],"thickness":"1"})");
    t = settle(d);
    CHECK(status(t, sh)["status"] == "ok");
    int nf = bodyBox(box, bb);
    if (nf >= 10 && bb[5] > 4.99) {
      SceneView sv(d);
      // open top: lowest point of the inner floor is z = 1; any top face works
      shellFace = r;
    } else {
      REQUIRE(bs_feature_delete(d, sh) == BS_OK);
      settle(d);
    }
  }
  CHECK(!shellFace.empty());
  // Scale the sphere 2x about its centre point.
  int64_t sc = add("scale_body", R"({"bodies":["body:)" + std::to_string(sph) + R"("],"scale":"2"})");
  t = settle(d);
  CHECK(status(t, sc)["status"] == "ok");
  bodyBox(sph, bb);
  CHECK(bb[3] - bb[0] == doctest::Approx(12).epsilon(1e-3));
  CHECK(bb[0] == doctest::Approx(194).epsilon(1e-3));  // scaled about the origin
  int64_t sc2 = add("scale_body", R"({"bodies":["body:)" + std::to_string(tor) + R"("],"nonuniform":true,"scale_x":"2","scale_y":"1","scale_z":"1"})");
  t = settle(d);
  CHECK(status(t, sc2)["status"] == "ok");
  // Draft the cylinder side about the XY plane.
  int64_t dr = -1;
  for (int f = 1; f <= 3; ++f) {
    std::string r = "face:" + std::to_string(cyl) + "/f" + std::to_string(cyl) + ".p" + std::to_string(f);
    int64_t x = add("draft", R"({"faces":[")" + r + R"("],"plane":"origin/xy","angle":"5 deg"})");
    t = settle(d);
    if (status(t, x)["status"] == "ok") {
      dr = x;
      break;
    }
    REQUIRE(bs_feature_delete(d, x) == BS_OK);
  }
  REQUIRE(dr > 0);
  bodyBox(cyl, bb);
  // Positive angle narrows towards the pull direction; negative widens.
  REQUIRE(bs_feature_update(d, dr, R"({"angle":"-5 deg"})") == BS_OK);
  t = settle(d);
  REQUIRE(status(t, dr)["status"] == "ok");
  bodyBox(cyl, bb);
  CHECK(bb[3] - bb[0] == doctest::Approx(8 + 2 * 10 * std::tan(5 * 3.14159265358979 / 180)).epsilon(1e-3));
  // Offset face: pull the cylinder's top cap? use a fresh box and push its top 3 mm.
  int64_t b2 = add("primitive", R"({"shape":"box","position":[0,50],"width":"10","length":"10","height":"10"})");
  settle(d);
  int64_t of = -1;
  for (int f = 1; f <= 6; ++f) {
    std::string r = "face:" + std::to_string(b2) + "/f" + std::to_string(b2) + ".p" + std::to_string(f);
    int64_t x = add("offset_face", R"({"faces":[")" + r + R"("],"distance":"3"})");
    t = settle(d);
    REQUIRE(status(t, x)["status"] == "ok");
    bodyBox(b2, bb);
    if (bb[5] > 12.9) {
      of = x;
      break;
    }
    REQUIRE(bs_feature_delete(d, x) == BS_OK);
    settle(d);
  }
  CHECK(of > 0);
  CHECK(bb[5] == doctest::Approx(13));
  // Thicken a face of that box into a new plate.
  int64_t th = add("thicken", R"({"faces":["face:)" + std::to_string(b2) + "/f" + std::to_string(b2) + R"(.p1"],"thickness":"2"})");
  t = settle(d);
  CHECK(status(t, th)["status"] == "ok");
  // Loft between a square on XY and a smaller one 20 mm up.
  std::string p1, p2;
  rectSketch(d, "origin/xy", 300, 0, 320, 20, &p1);
  int64_t pl = add("plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"20"})");
  settle(d);
  rectSketch(d, ("feature:" + std::to_string(pl)).c_str(), 305, 5, 315, 15, &p2);
  int64_t lf = add("loft", R"({"profiles":[")" + p1 + R"(",")" + p2 + R"("]})");
  t = settle(d);
  REQUIRE(status(t, lf)["status"] == "ok");
  bodyBox(lf, bb);
  CHECK(bb[5] == doctest::Approx(20));
  CHECK(bb[3] - bb[0] == doctest::Approx(20));
  // Hole: two points on a sketch on the box top, counterbored, through all.
  int64_t hb = add("primitive", R"({"shape":"box","position":[0,100],"width":"40","length":"20","height":"10"})");
  settle(d);
  int64_t hs;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &hs) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, hs, &sk) == BS_OK);
  int64_t q1, q2;
  REQUIRE(bs_sk_add_point(sk, 10, 110, &q1) == BS_OK);
  REQUIRE(bs_sk_add_point(sk, 30, 110, &q2) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  settle(d);
  int64_t ho = add("hole", R"({"sketch":)" + std::to_string(hs) +
                               R"(,"diameter":"4","extent":"through_all","type":"counterbore","cb_diameter":"8","cb_depth":"2","flip":true})");
  t = settle(d);
  REQUIRE(status(t, ho)["status"] == "ok");
  int nf = bodyBox(hb, bb);
  CHECK(nf == 6 + 2 * 3);  // each hole: wall, counterbore wall and floor
  // Coil and pipe.
  int64_t co = add("coil", R"({"position":[0,-100],"diameter":"20","pitch":"5","turns":"3","section":"2"})");
  t = settle(d);
  REQUIRE(status(t, co)["status"] == "ok");
  bodyBox(co, bb);
  CHECK(bb[3] - bb[0] == doctest::Approx(22).epsilon(0.02));
  CHECK(bb[5] - bb[2] == doctest::Approx(17).epsilon(0.02));
  int64_t ps;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &ps) == BS_OK);
  REQUIRE(bs_sketch_open(d, ps, &sk) == BS_OK);
  int64_t ln;
  REQUIRE(bs_sk_add_line(sk, -200, 0, -200, 30, &ln) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  settle(d);
  int64_t pi = add("pipe", R"({"path":["sketch:)" + std::to_string(ps) + "/" + std::to_string(ln) +
                               R"("],"diameter":"6","inner_diameter":"4"})");
  t = settle(d);
  REQUIRE(status(t, pi)["status"] == "ok");
  CHECK(bodyBox(pi, bb) == 4);  // outer, inner, two rings
  CHECK(bb[3] - bb[0] == doctest::Approx(6));
  bs_doc_close(d);
}

TEST_CASE("3d: construction geometry: tangent, perpendicular, two edges, along path, vertex, three planes, UCS") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  auto add = [&](const char* type, const std::string& p) {
    int64_t id;
    REQUIRE(bs_feature_add(d, type, p.c_str(), &id) == BS_OK);
    return id;
  };
  auto frameOf = [&](int64_t id, const char* ref) {
    SceneView sv(d);
    for (int i = 0; i < bs_scene_datum_count(sv.s); ++i) {
      bs_datum dt;
      REQUIRE(bs_scene_datum(sv.s, i, &dt) == BS_OK);
      if (dt.feature_id == id && std::string(bs_scene_datum_ref(sv.s, i)) == ref) return dt;
    }
    FAIL("datum not found");
    return bs_datum{};
  };
  int64_t cyl = add("primitive", R"({"shape":"cylinder","radius":"5","height":"20"})");
  int64_t box = add("primitive", R"({"shape":"box","position":[20,0],"width":"10","length":"10","height":"10"})");
  int64_t pt = add("point", R"({"mode":"three_planes","refs":["origin/yz","origin/xz","origin/xy"]})");
  json t = settle(d);
  REQUIRE(status(t, pt)["status"] == "ok");
  // Vertices of the box: 8, refs resolve as points.
  char* js;
  REQUIRE(bs_doc_body_vertices_json(d, box, &js) == BS_OK);
  json vs = take(js);
  REQUIRE(vs.size() == 8);
  std::string far;
  for (auto& v : vs)
    if (v["p"][0] == 30 && v["p"][1] == 10 && v["p"][2] == 10) far = v["ref"];
  REQUIRE(!far.empty());
  int64_t vp = add("point", R"({"mode":"vertex","refs":[")" + far + R"("]})");
  // Tangent plane to the cylinder side at the point nearest to (10, 0, 5).
  int64_t aux = add("point", R"({"mode":"three_planes","refs":["origin/xz","origin/xy","origin/yz"]})");
  (void)aux;
  std::string side;
  for (int f = 1; f <= 3; ++f) {
    std::string r = "face:" + std::to_string(cyl) + "/f" + std::to_string(cyl) + ".p" + std::to_string(f);
    int64_t tp = add("plane", R"({"mode":"tangent","refs":[")" + r + R"(",")" + far + R"("]})");
    t = settle(d);
    if (status(t, tp)["status"] == "ok") {
      bs_datum dt = frameOf(tp, ("feature:" + std::to_string(tp)).c_str());
      // a side tangent plane has a horizontal normal
      if (std::abs(dt.dir1[2]) < 1e-6 && std::abs(dt.dir2[2]) > 0.99) side = r;
      if (std::abs(dt.dir2[2]) > 0.99 || std::abs(dt.dir1[2]) > 0.99) {
        double ox = dt.origin[0], oy = dt.origin[1];
        CHECK(std::hypot(ox, oy) == doctest::Approx(5).epsilon(1e-6));
      }
    }
  }
  CHECK(!side.empty());
  t = settle(d);
  CHECK(status(t, vp)["status"] == "ok");
  // Perpendicular to a sketch line, two edges, along a path.
  int64_t sk;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sk) == BS_OK);
  bs_sketch* s;
  REQUIRE(bs_sketch_open(d, sk, &s) == BS_OK);
  int64_t l1, l2;
  REQUIRE(bs_sk_add_line(s, 0, 50, 40, 50, &l1) == BS_OK);
  REQUIRE(bs_sk_add_line(s, 0, 60, 40, 60, &l2) == BS_OK);
  REQUIRE(bs_sketch_close(s, 1) == BS_OK);
  std::string r1 = "sketch:" + std::to_string(sk) + "/" + std::to_string(l1);
  std::string r2 = "sketch:" + std::to_string(sk) + "/" + std::to_string(l2);
  int64_t pp = add("plane", R"({"mode":"perpendicular","refs":[")" + r1 + R"(","origin"]})");
  int64_t te = add("plane", R"({"mode":"two_edges","refs":[")" + r1 + R"(",")" + r2 + R"("]})");
  int64_t ap = add("plane", R"({"mode":"along_path","refs":[")" + r1 + R"("],"fraction":0.25})");
  int64_t apt = add("point", R"({"mode":"along_path","refs":[")" + r1 + R"("],"fraction":0.5})");
  t = settle(d);
  for (int64_t id : {pp, te, ap, apt}) CHECK(status(t, id)["status"] == "ok");
  {
    bs_datum dt = frameOf(ap, ("feature:" + std::to_string(ap)).c_str());
    CHECK(dt.origin[0] == doctest::Approx(10));
    CHECK(dt.origin[1] == doctest::Approx(50));
    bs_datum p2 = frameOf(apt, ("feature:" + std::to_string(apt)).c_str());
    CHECK(p2.origin[0] == doctest::Approx(20));
  }
  // UCS at the box corner vertex, X along a sketch line; a sketch on its XZ plane works.
  int64_t u = add("ucs", R"({"origin":")" + far + R"(","x":")" + r1 + R"("})");
  t = settle(d);
  REQUIRE(status(t, u)["status"] == "ok");
  bs_datum uo = frameOf(u, ("feature:" + std::to_string(u) + "/o").c_str());
  CHECK(uo.origin[0] == doctest::Approx(30));
  CHECK(uo.origin[2] == doctest::Approx(10));
  int64_t su;
  REQUIRE(bs_feature_add(d, "sketch", (R"({"plane":"feature:)" + std::to_string(u) + R"(/xz"})").c_str(), &su) == BS_OK);
  int64_t ax = add("axis", R"({"mode":"edge","refs":["feature:)" + std::to_string(u) + R"(/z"]})");
  t = settle(d);
  CHECK(status(t, su)["status"] == "ok");
  CHECK(status(t, ax)["status"] == "ok");
  bs_doc_close(d);
}

TEST_CASE("3d: extrude ellipse and spline profiles") {
  if (!bs_has_3d()) return;
  const double kPi = 3.14159265358979323846;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t e[3];
  REQUIRE(bs_sk_add_ellipse(sk, 0, 0, 10, 4, 3, e) == BS_OK);
  double xy[] = {30, 0, 35, 10, 45, 10, 50, 0};
  char* oj;
  REQUIRE(bs_sk_add_spline(sk, xy, 4, 0, &oj) == BS_OK);
  json sp = take(oj);
  int64_t l;
  REQUIRE(bs_sk_add_line(sk, 50, 0, 30, 0, &l) == BS_OK);
  char* cj;
  REQUIRE(bs_sk_curves_json(sk, &cj) == BS_OK);
  json curves = take(cj);
  CHECK(curves.size() == 2);
  CHECK(curves[0]["poly"].size() > 20);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json pr = take(pj);
  REQUIRE(pr.size() == 2);
  std::string p = R"({"profiles":[")" + pr[0]["id"].get<std::string>() + R"(",")" + pr[1]["id"].get<std::string>() +
                  R"("],"distance":"10 mm"})";
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", p.c_str(), &ex) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, ex)["status"] == "ok");
  {
  SceneView sv(d);
  REQUIRE(sv.bodies() >= 1);
  std::vector<double> tops;
  for (int b = 0; b < sv.bodies(); ++b) {
    auto m = sv.body(b);
    CHECK(m.bbox[5] == doctest::Approx(10));
    for (int f = 0; f < m.n_faces; ++f) {
      char* fj;
      REQUIRE(bs_scene_face_info_json(sv.s, b, f, &fj) == BS_OK);
      json fi = take(fj);
      if (fi["planar"] == true && fi["normal"][2].get<double>() > 0.99) tops.push_back(fi["area"].get<double>());
    }
  }
  std::sort(tops.begin(), tops.end());
  REQUIRE(tops.size() == 2);
  CHECK(tops[0] == doctest::Approx(kPi * std::hypot(10, 4) * 3).epsilon(1e-4));  // ellipse
  CHECK(tops[1] == doctest::Approx(105).epsilon(1e-4));                          // spline + line
  }
  bs_doc_close(d);
}

TEST_CASE("3d: sketch curves without a session") {
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t e[3];
  REQUIRE(bs_sk_add_ellipse_arc(sk, 0, 0, 10, 0, 4, 0, 2, e) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* cj;
  REQUIRE(bs_doc_sketch_curves_json(d, sid, &cj) == BS_OK);
  json c = take(cj);
  REQUIRE(c.size() == 1);
  CHECK(c[0]["type"] == "ellipse_arc");
  CHECK(c[0]["t1"].get<double>() == doctest::Approx(2));
  bs_doc_close(d);
}

TEST_CASE("3d: broken refs heal from geometry hints and can be re-pointed") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t r[4];
  REQUIRE(bs_sk_add_rect(sk, 0, 0, 40, 20, r) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  std::string prof = take(pj)[0]["id"];
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  settle(d);
  // top edge along X at y = 0
  std::string edgeRef;
  {
    SceneView sv(d);
    auto m = sv.body(0);
    for (int i = 0; i < m.n_edge_segments; ++i) {
      const float* p = m.edge_positions + i * 6;
      if (std::abs(p[1]) < 1e-4 && std::abs(p[4]) < 1e-4 && std::abs(p[2] - 10) < 1e-4 && std::abs(p[5] - 10) < 1e-4)
        edgeRef = bs_scene_edge_ref(sv.s, 0, m.seg_edge[i]);
    }
  }
  REQUIRE(!edgeRef.empty());
  int64_t fil;
  REQUIRE(bs_feature_add(d, "fillet", (R"({"edges":[")" + edgeRef + R"("],"radius":"2"})").c_str(), &fil) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, fil)["status"] == "ok");
  CHECK(status(t, ex)["refs_broken"] == 0);
  char* rj;
  REQUIRE(bs_feature_refs_json(d, ex, &rj) == BS_OK);
  json refs = take(rj);
  REQUIRE(refs.size() == 1);
  CHECK(refs[0]["path"] == "/profiles/0");
  CHECK(refs[0]["state"] == "ok");
  // hints are saved with the feature
  REQUIRE(bs_feature_get_json(d, fil, &rj) == BS_OK);
  CHECK(take(rj)["refs"][0]["state"] == "ok");

  // 1. Delete the bottom line (y = 0): the profile is gone, both features fail.
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  REQUIRE(bs_sk_delete(sk, &r[0], 1) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "error");
  CHECK(status(t, ex)["refs_broken"] == 1);
  REQUIRE(bs_feature_refs_json(d, ex, &rj) == BS_OK);
  CHECK(take(rj)[0]["state"] == "broken");

  // 2. Redraw it (new entity id): the extrude finds its region, the fillet its edge.
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t nl;
  REQUIRE(bs_sk_add_line(sk, 0, 0, 40, 0, &nl) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "ok");
  CHECK(status(t, fil)["status"] == "ok");
  REQUIRE(bs_feature_refs_json(d, ex, &rj) == BS_OK);
  refs = take(rj);
  CHECK(refs[0]["state"] == "healed");
  CHECK(refs[0]["now"] != prof);
  REQUIRE(bs_feature_refs_json(d, fil, &rj) == BS_OK);
  refs = take(rj);
  CHECK(refs[0]["state"] == "healed");
  CHECK(refs[0]["now"].get<std::string>().find("c" + std::to_string(nl)) != std::string::npos);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    bool round = false;
    auto m = sv.body(0);
    for (int f = 0; f < m.n_faces; ++f)
      round |= std::string(bs_scene_face_ref(sv.s, 0, f)).find("/f" + std::to_string(fil) + ".r:") != std::string::npos;
    CHECK(round);
  }

  // 3. Break a line in the middle: region renamed, still healed.
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  char* bj;
  int64_t stub;
  REQUIRE(bs_sk_add_line(sk, 20, 20, 20, 30, &stub) == BS_OK);
  REQUIRE(bs_sk_break(sk, r[2], 10, 20, &bj) == BS_OK);
  CHECK(take(bj)["created"].size() >= 1);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "ok");
  CHECK(status(t, fil)["status"] == "ok");

  // 4. A region that grew a lot is not taken silently: open the contour, add a bigger one.
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  REQUIRE(bs_sk_delete(sk, &nl, 1) == BS_OK);
  int64_t big[4];
  REQUIRE(bs_sk_add_rect(sk, -50, -50, 100, 100, big) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "error");
  CHECK(status(t, ex)["refs_broken"] == 1);

  // 5. Re-point the broken profile to the new region: one undo step.
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json prs = take(pj);
  REQUIRE(prs.size() == 1);
  std::string newProf = prs[0]["id"];
  int32_t n = -1;
  CHECK(bs_feature_replace_ref(d, ex, prof.c_str(), newProf.c_str(), &n) == BS_OK);
  CHECK(n == 1);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "ok");
  CHECK(status(t, ex)["refs_broken"] == 0);
  REQUIRE(bs_feature_get_json(d, ex, &rj) == BS_OK);
  CHECK(take(rj)["params"]["profiles"][0] == newProf);
  // the fillet edge is gone for real now (the side at y = 0 moved to y = -50)
  CHECK(status(t, fil)["status"] == "error");
  CHECK(status(t, fil)["refs_broken"] == 1);
  // nothing to replace: no undo step
  n = -1;
  CHECK(bs_feature_replace_ref(d, ex, "sketch:999/x", "sketch:999/y", &n) == BS_OK);
  CHECK(n == 0);
  // remove from a list
  CHECK(bs_feature_replace_ref(d, fil, edgeRef.c_str(), "", &n) == BS_OK);
  CHECK(n == 1);
  REQUIRE(bs_feature_get_json(d, fil, &rj) == BS_OK);
  CHECK(take(rj)["params"]["edges"].empty());
  REQUIRE(bs_doc_undo(d) == BS_OK);
  REQUIRE(bs_doc_undo(d) == BS_OK);
  REQUIRE(bs_feature_get_json(d, ex, &rj) == BS_OK);
  CHECK(take(rj)["params"]["profiles"][0] == prof);
  // forward refs are refused
  CHECK(bs_feature_replace_ref(d, ex, prof.c_str(), ("sketch:" + std::to_string(fil + 100) + "/x").c_str(), &n) ==
        BS_ERR_FORWARD_REF);
  // the same through a plain update of the profile list (what the edit panel does)
  REQUIRE(bs_feature_update(d, ex, (R"({"profiles":[")" + newProf + R"("]})").c_str()) == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "ok");
  CHECK(status(t, ex)["refs_broken"] == 0);
  REQUIRE(bs_doc_undo(d) == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "error");
  // all features at once (id 0)
  CHECK(bs_feature_replace_ref(d, 0, prof.c_str(), newProf.c_str(), &n) == BS_OK);
  CHECK(n == 1);

  // Hints survive save / load.
  uint8_t* buf;
  size_t len;
  REQUIRE(bs_doc_save_buffer(d, &buf, &len) == BS_OK);
  bs_doc* d2;
  uint32_t fl;
  REQUIRE(bs_doc_open_buffer(buf, len, &d2, &fl) == BS_OK);
  bs_free(buf);
  settle(d2);
  REQUIRE(bs_feature_get_json(d2, ex, &rj) == BS_OK);
  CHECK(take(rj)["status"] == "ok");
  bs_doc_close(d2);
  bs_doc_close(d);
}

TEST_CASE("3d: extrude taper of a ring: outer and hole walls same, opposite, separate") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t c1, c2;
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 10, &c1) == BS_OK);
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 6, &c2) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  std::string ring;
  for (auto& p : take(pj))
    if (!p["holes"].empty()) ring = p["id"];
  REQUIRE(!ring.empty());
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + ring + R"("],"distance":"20","taper":"-10 deg"})").c_str(), &ex) == BS_OK);
  // Radii of the far cap (z = 20): min = hole, max = outer.
  auto cap = [&](double* rin, double* rout) {
    json t = settle(d);
    if (status(t, ex)["status"] != "ok") return false;
    SceneView sv(d);
    auto m = sv.body(0);
    *rin = 1e9, *rout = 0;
    for (int i = 0; i < m.n_vertices; ++i) {
      const float* p = m.positions + 3 * i;
      if (std::abs(p[2] - 20) > 1e-3) continue;
      double r = std::hypot(p[0], p[1]);
      *rin = std::min(*rin, r), *rout = std::max(*rout, r);
    }
    return true;
  };
  double t10 = 20 * std::tan(10 * 3.14159265358979 / 180);  // 3.527
  double ri, ro;
  // default "same": both walls lean inward, the wall keeps its thickness
  REQUIRE(cap(&ri, &ro));
  CHECK(ro == doctest::Approx(10 - t10).epsilon(1e-3));
  CHECK(ri == doctest::Approx(6 - t10).epsilon(1e-3));
  REQUIRE(bs_feature_update(d, ex, R"({"taper":"10 deg"})") == BS_OK);
  REQUIRE(cap(&ri, &ro));
  CHECK(ro == doctest::Approx(10 + t10).epsilon(1e-3));
  CHECK(ri == doctest::Approx(6 + t10).epsilon(1e-3));
  // "opposite": the hole narrows while the outside widens
  REQUIRE(bs_feature_update(d, ex, R"({"taper_link":"opposite"})") == BS_OK);
  REQUIRE(cap(&ri, &ro));
  CHECK(ro == doctest::Approx(10 + t10).epsilon(1e-3));
  CHECK(ri == doctest::Approx(6 - t10).epsilon(1e-3));
  // "opposite" the other way: walls would cross -> clear error, no broken body
  REQUIRE(bs_feature_update(d, ex, R"({"taper":"-10 deg"})") == BS_OK);
  json t = settle(d);
  CHECK(status(t, ex)["status"] == "error");
  CHECK(status(t, ex)["message"].get<std::string>().find("пересекаются") != std::string::npos);
  // "separate": outer straight, hole widens by 5 deg
  REQUIRE(bs_feature_update(d, ex, R"({"taper_link":"separate","taper":"0 deg","taper_inner":"5 deg"})") == BS_OK);
  REQUIRE(cap(&ri, &ro));
  CHECK(ro == doctest::Approx(10).epsilon(1e-3));
  CHECK(ri == doctest::Approx(6 + 20 * std::tan(5 * 3.14159265358979 / 180)).epsilon(1e-3));
  CHECK(bs_feature_update(d, ex, R"({"taper_link":"sideways"})") == BS_OK);
  t = settle(d);
  CHECK(status(t, ex)["status"] == "error");
  bs_doc_close(d);
}

TEST_CASE("3d 0.28: pattern functions and a fast join of many copies") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  std::string prof;
  rectSketch(d, "origin/xy", 0, 0, 10, 10, &prof);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + prof + R"("],"distance":"10"})").c_str(), &ex) == BS_OK);
  std::string B = "body:" + std::to_string(ex);
  int64_t lin;
  REQUIRE(bs_feature_add(d, "pattern_linear",
                         (R"({"bodies":[")" + B + R"("],"direction":"origin/x","count":"3","spacing":"20",
                              "functions":{"scale":"1 + col","z_offset":"5 * col"}})").c_str(),
                         &lin) == BS_OK);
  json t = settle(d);
  REQUIRE(status(t, lin)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 3);
    bool seen = false;
    for (int i = 0; i < 3; ++i) {
      auto m = sv.body(i);
      if (std::abs(m.bbox[3] - m.bbox[0] - 30) > 1e-6) continue;  // col 2: scale 3
      seen = true;
      CHECK((m.bbox[0] + m.bbox[3]) / 2 == doctest::Approx(45));    // centre 5 + 40
      CHECK(m.bbox[2] == doctest::Approx(5 - 15 + 10));              // centre z 5 + 10, half 15
    }
    CHECK(seen);
  }
  // Circular with a turn of each copy about its own centre.
  REQUIRE(bs_feature_update(d, lin, R"({"functions":{"x_offset":"nosuch"}})") == BS_OK);
  t = settle(d);
  CHECK(status(t, lin)["status"] == "error");
  REQUIRE(bs_feature_delete(d, lin) == BS_OK);
  int64_t circ;
  REQUIRE(bs_feature_add(d, "pattern_circular",
                         (R"({"bodies":[")" + B + R"("],"axis":"origin/z","count":"4","start_angle":"90 deg",
                              "end_angle":"180 deg","direction":"cw","functions":{"angle":"45"}})").c_str(),
                         &circ) == BS_OK);
  t = settle(d);
  REQUIRE(status(t, circ)["status"] == "ok");
  { CHECK(SceneView(d).bodies() == 5); }  // original + 4 (start is not the original)
  REQUIRE(bs_feature_delete(d, circ) == BS_OK);
  // Join of 200 overlapping copies: one body, done in one boolean.
  int64_t big;
  auto t0 = std::chrono::steady_clock::now();
  REQUIRE(bs_feature_add(d, "pattern_linear",
                         (R"({"bodies":[")" + B + R"("],"direction":"origin/x","count":"20","spacing":"6",
                              "direction2":"origin/y","count2":"10","spacing2":"6","operation":"join"})").c_str(),
                         &big) == BS_OK);
  for (int i = 0; i < 12000; ++i) {
    json tt = timeline(d);
    if (tt["computed_revision"] == tt["revision"]) break;
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  double sec = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  MESSAGE("join of 200 copies: " << sec << " s");
  t = timeline(d);
  CHECK(status(t, big)["status"] == "ok");
  { CHECK(SceneView(d).bodies() == 1); }
  CHECK(sec < 30);
  bs_doc_close(d);
}

TEST_CASE("3d 0.28: no seam or tangent edges in the mesh") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t c;
  REQUIRE(bs_sk_add_circle(sk, 0, 0, 5, &c) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json pr = take(pj);
  int64_t ex;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + pr[0]["id"].get<std::string>() + R"("],"distance":"10"})").c_str(),
                         &ex) == BS_OK);
  settle(d);
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    std::set<int> shown;
    for (int i = 0; i < m.n_edge_segments; ++i) shown.insert(m.seg_edge[i]);
    // the side has seams (or joints of its halves): none of them is drawn,
    // every drawn segment lies on the top or bottom circle
    CHECK(shown.size() < (size_t)m.n_edges);
    for (int i = 0; i < m.n_edge_segments; ++i) {
      float z0 = m.edge_positions[i * 6 + 2], z1 = m.edge_positions[i * 6 + 5];
      CHECK(std::abs(z0 - z1) < 1e-4);
    }
  }
  bs_doc_close(d);
}

// A relief on the face of a plate with a spline outline: the quick volume of
// such a body is off by 1e-4, and the right result was thrown away as broken.
TEST_CASE("3d: join on the face of a plate with a spline outline") {
  if (!bs_has_3d()) return;
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  const double half[] = {0, -18, 8, -17, 12, -10, 9, -3, 11, 4, 6, 9, 2, 8};
  double other[14];
  for (int i = 0; i < 7; ++i) {
    other[2 * i] = -half[12 - 2 * i];
    other[2 * i + 1] = half[13 - 2 * i];
  }
  char* oj;
  REQUIRE(bs_sk_add_spline(sk, half, 7, 1, &oj) == BS_OK);
  bs_free(oj);
  REQUIRE(bs_sk_add_spline(sk, other, 7, 1, &oj) == BS_OK);
  bs_free(oj);
  int64_t line;
  REQUIRE(bs_sk_add_line(sk, 2, 8, -2, 8, &line) == BS_OK);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
  char* pj;
  REQUIRE(bs_doc_sketch_profiles_json(d, sid, &pj) == BS_OK);
  json pr = take(pj);
  REQUIRE(pr.size() == 1);
  int64_t plate, relief;
  REQUIRE(bs_feature_add(d, "extrude", (R"({"profiles":[")" + pr[0]["id"].get<std::string>() + R"("],"distance":"4"})").c_str(),
                         &plate) == BS_OK);
  std::string prof;
  rectSketch(d, "origin/xz", -3, -12, 4, 2, &prof);
  REQUIRE(bs_feature_add(d, "extrude",
                         (R"({"profiles":[")" + prof + R"("],"distance":"0.6","operation":"join","flip":true})").c_str(),
                         &relief) == BS_OK);
  json t = settle(d);
  CHECK(status(t, relief)["status"] == "ok");
  {
    SceneView sv(d);
    REQUIRE(sv.bodies() == 1);
    auto m = sv.body(0);
    CHECK(m.bbox[1] == doctest::Approx(-4));
    CHECK(m.bbox[4] == doctest::Approx(0.6));
  }
  bs_doc_close(d);
}
