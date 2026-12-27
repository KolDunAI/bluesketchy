// Integration tests through the public C ABI (what Flutter calls).
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <functional>
#include <string>
#include <thread>

#include "bluesketch.h"
#include "doctest/doctest.h"
#include "util/json.h"

using bs::json;

namespace {
json takeJson(char* p) {
  json j = json::parse(p);
  bs_free(p);
  return j;
}
std::atomic<int> gSceneEvents{0};
void onEvent(void*, int32_t ev, int64_t, int64_t, int64_t) {
  if (ev == BS_EV_SCENE_UPDATED) ++gSceneEvents;
}
bool waitFor(const std::function<bool()>& f) {
  for (int i = 0; i < 200; ++i) {
    if (f()) return true;
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  return false;
}
}  // namespace

TEST_CASE("capi: version, errors") {
  CHECK(bs_api_version() == BS_API_VERSION_MAJOR * 10000 + BS_API_VERSION_MINOR * 100 + BS_API_VERSION_PATCH);
  bs_doc* d = bs_doc_new(R"({"name":"T"})");
  REQUIRE(d);
  int64_t id;
  CHECK(bs_feature_add(d, "nonsense", nullptr, &id) == BS_ERR_INVALID_ARG);
  json e = json::parse(bs_last_error_json());
  CHECK(e["code"] == BS_ERR_INVALID_ARG);
  CHECK(bs_param_add(d, "w", "40 + ", "", &id) == BS_ERR_PARSE);
  e = json::parse(bs_last_error_json());
  CHECK(e.contains("pos"));
  bs_doc_close(d);
}

TEST_CASE("capi: sketch session, params, undo, save/load") {
  bs_set_event_callback(onEvent, nullptr);
  bs_doc* d = bs_doc_new(nullptr);
  int64_t width;
  REQUIRE(bs_param_add(d, "width", "40 mm", "Ширина", &width) == BS_OK);
  int64_t skId;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xz"})", &skId) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, skId, &sk) == BS_OK);
  CHECK(bs_doc_undo(d) == BS_ERR_BUSY);
  double m[12];
  REQUIRE(bs_sketch_plane(sk, m) == BS_OK);
  CHECK(m[10] == doctest::Approx(-1));  // XZ normal = -Y

  int64_t r[4];
  REQUIRE(bs_sk_add_rect(sk, 0, 0, 30, 20, r) == BS_OK);
  int64_t dim;
  REQUIRE(bs_sk_add_dimension(sk, BS_SKC_DISTANCE, &r[0], 1, "width", 1, 15, -5, &dim) == BS_OK);
  const bs_sk_snapshot* s = bs_sk_snapshot_get(sk);
  REQUIRE(s);
  CHECK(s->n_entities == 3 + 12);
  bool found = false;
  for (int i = 0; i < s->n_entities; ++i)
    if (s->entities[i].id == r[0]) {
      found = true;
      CHECK(s->entities[i].g[2] - s->entities[i].g[0] == doctest::Approx(40));
    }
  CHECK(found);
  // profiles
  char* pj;
  REQUIRE(bs_sk_profiles_json(sk, &pj) == BS_OK);
  json profiles = takeJson(pj);
  REQUIRE(profiles.size() == 1);
  CHECK(profiles[0]["area"].get<double>() == doctest::Approx(800));
  // read-only snapshot while open = committed state (empty sketch)
  bs_sk_snapshot* ro;
  REQUIRE(bs_doc_sketch_snapshot(d, skId, &ro) == BS_OK);
  CHECK(ro->n_entities == 3);
  bs_sk_snapshot_free(ro);
  // sketch undo
  int32_t cu, cr;
  bs_sketch_undo_state(sk, &cu, &cr);
  CHECK(cu == 1);
  REQUIRE(bs_sketch_close(sk, 1) == BS_OK);

  REQUIRE(bs_doc_sketch_snapshot(d, skId, &ro) == BS_OK);
  CHECK(ro->n_entities == 15);
  bs_sk_snapshot_free(ro);

  // change the user parameter -> sketch follows
  REQUIRE(bs_param_set_expr(d, width, "50") == BS_OK);
  char* dj;
  REQUIRE(bs_doc_sketch_dimensions_json(d, skId, &dj) == BS_OK);
  json dims = takeJson(dj);
  CHECK(dims[0]["display"] == "50 mm");
  CHECK(dims[0]["expr"] == "width");
  // cannot delete used param
  CHECK(bs_param_delete(d, width, 0) == BS_ERR_IN_USE);
  json err = json::parse(bs_last_error_json());
  CHECK(err["items"].size() == 1);
  // rename propagates into the dimension
  REQUIRE(bs_param_rename(d, width, "w") == BS_OK);
  REQUIRE(bs_doc_sketch_dimensions_json(d, skId, &dj) == BS_OK);
  CHECK(takeJson(dj)[0]["expr"] == "w");

  // undo rename, undo set_expr
  REQUIRE(bs_doc_undo(d) == BS_OK);
  REQUIRE(bs_doc_undo(d) == BS_OK);
  REQUIRE(bs_doc_sketch_dimensions_json(d, skId, &dj) == BS_OK);
  dims = takeJson(dj);
  CHECK(dims[0]["expr"] == "width");
  CHECK(dims[0]["display"] == "40 mm");
  // undo the sketch session (one step)
  REQUIRE(bs_doc_undo(d) == BS_OK);
  REQUIRE(bs_doc_sketch_snapshot(d, skId, &ro) == BS_OK);
  CHECK(ro->n_entities == 3);
  bs_sk_snapshot_free(ro);
  REQUIRE(bs_doc_redo(d) == BS_OK);
  REQUIRE(bs_doc_sketch_snapshot(d, skId, &ro) == BS_OK);
  CHECK(ro->n_entities == 15);
  bs_sk_snapshot_free(ro);

  // plane feature + sketch on it
  int64_t pl, sk2;
  REQUIRE(bs_feature_add(d, "plane", R"({"refs":["origin/xy"],"offset":"width/2"})", &pl) == BS_OK);
  std::string p2 = "{\"plane\":\"feature:" + std::to_string(pl) + "\"}";
  REQUIRE(bs_feature_add(d, "sketch", p2.c_str(), &sk2) == BS_OK);
  REQUIRE(bs_doc_sketch_plane(d, sk2, m) == BS_OK);
  CHECK(m[2] == doctest::Approx(20));
  char* fj;
  REQUIRE(bs_feature_get_json(d, pl, &fj) == BS_OK);
  json fjj = takeJson(fj);
  CHECK(fjj["params"]["offset"]["display"] == "20 mm");
  CHECK(fjj["params"]["offset"]["formula"] == true);
  // moving the sketch before its plane is refused
  CHECK(bs_feature_move(d, sk2, 0) == BS_ERR_DEPENDENCY);
  int32_t mn, mx;
  REQUIRE(bs_feature_move_range(d, sk2, &mn, &mx) == BS_OK);
  CHECK(mn == 2);

  // timeline + scene
  char* tj;
  REQUIRE(bs_doc_timeline_json(d, &tj) == BS_OK);
  json tl = takeJson(tj);
  CHECK(tl["features"].size() == 3);
  CHECK(tl["features"][0]["name"] == "Sketch1");
  REQUIRE(waitFor([&] {
    bs_scene* sc = bs_scene_acquire(d);
    int n = bs_scene_sketch_count(sc);
    int nd = bs_scene_datum_count(sc);
    bs_scene_release(sc);
    return n == 2 && nd == 8;
  }));
  CHECK(waitFor([] { return gSceneEvents.load() > 0; }));  // event is flushed just after publishing
  bs_scene* sc = bs_scene_acquire(d);
  bs_sketch_wire w;
  REQUIRE(bs_scene_sketch(sc, 0, &w) == BS_OK);
  CHECK(w.n_segments == 4);
  // XZ plane: y == 0 for all points
  for (int i = 0; i < w.n_segments * 2; ++i) CHECK(w.positions[i * 3 + 1] == doctest::Approx(0));
  bs_scene_release(sc);

  // save / load roundtrip
  std::string path = "/tmp/bs_test.bsk";
  REQUIRE(bs_doc_save(d, path.c_str()) == BS_OK);
  CHECK(bs_doc_is_dirty(d) == 0);
  char* peek;
  REQUIRE(bs_file_peek_json(path.c_str(), &peek) == BS_OK);
  json pk = takeJson(peek);
  CHECK(pk["feature_count"] == 3);
  CHECK(pk["has_3d"] == false);
  bs_doc* d2;
  uint32_t fl;
  REQUIRE(bs_doc_open(path.c_str(), &d2, &fl) == BS_OK);
  CHECK(fl == 0);
  REQUIRE(bs_doc_sketch_dimensions_json(d2, skId, &dj) == BS_OK);
  dims = takeJson(dj);
  CHECK(dims[0]["display"] == "40 mm");
  char* pjs;
  REQUIRE(bs_params_json(d2, &pjs) == BS_OK);
  json params = takeJson(pjs);
  CHECK(params.size() == 3);  // width, d1, d2
  // new ids continue after loaded ones
  int64_t sk3;
  REQUIRE(bs_feature_add(d2, "sketch", nullptr, &sk3) == BS_OK);
  CHECK(sk3 > sk2);
  bs_sketch* s3;
  REQUIRE(bs_sketch_open(d2, sk3, &s3) == BS_OK);
  int64_t c3, dd;
  REQUIRE(bs_sk_add_circle(s3, 0, 0, 5, &c3) == BS_OK);
  REQUIRE(bs_sk_add_dimension(s3, BS_SKC_DIAMETER, &c3, 1, nullptr, 1, 0, 0, &dd) == BS_OK);
  REQUIRE(bs_sk_dimensions_json(s3, &dj) == BS_OK);
  dims = takeJson(dj);
  CHECK(dims[0]["name"] == "d3");  // never reuses d1/d2
  CHECK(dims[0]["display"] == "10 mm");
  REQUIRE(bs_sketch_close(s3, 0) == BS_OK);  // discard
  REQUIRE(bs_params_json(d2, &pjs) == BS_OK);
  CHECK(takeJson(pjs).size() == 3);

  // buffer roundtrip
  uint8_t* buf;
  size_t len;
  REQUIRE(bs_doc_save_buffer(d2, &buf, &len) == BS_OK);
  bs_doc* d3;
  REQUIRE(bs_doc_open_buffer(buf, len, &d3, &fl) == BS_OK);
  bs_free(buf);
  bs_doc_close(d3);
  bs_doc_close(d2);
  bs_doc_close(d);
  bs_set_event_callback(nullptr, nullptr);
  std::remove(path.c_str());
}


TEST_CASE("capi: undo history survives save/open; save creates the folder") {
  bs_doc* d = bs_doc_new(R"({"name":"Hist"})");
  int64_t p1, p2;
  REQUIRE(bs_param_add(d, "w", "10 mm", nullptr, &p1) == BS_OK);
  REQUIRE(bs_param_add(d, "h", "w * 2", nullptr, &p2) == BS_OK);
  REQUIRE(bs_param_set_expr(d, p1, "15 mm") == BS_OK);
  REQUIRE(bs_doc_undo(d) == BS_OK);  // w back to 10, redo has one step
  // Missing nested folder: created on save (first save in a fresh app folder).
  std::string dir = std::string(std::getenv("TMPDIR") ? std::getenv("TMPDIR") : "/tmp") + "/bs_hist_" +
                    std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + "/Projects";
  std::string path = dir + "/p.bsk";
  REQUIRE(bs_doc_save(d, path.c_str()) == BS_OK);
  bs_doc_close(d);

  bs_doc* d2 = nullptr;
  uint32_t fl = 0;
  REQUIRE(bs_doc_open(path.c_str(), &d2, &fl) == BS_OK);
  char* p;
  REQUIRE(bs_doc_undo_state_json(d2, &p) == BS_OK);
  json u = takeJson(p);
  CHECK(u["can_undo"] == true);
  CHECK(u["can_redo"] == true);
  auto exprOf = [&](bs_doc* doc, const char* name) {
    char* pj;
    REQUIRE(bs_params_json(doc, &pj) == BS_OK);
    json ps = takeJson(pj);
    for (auto& it : ps)
      if (it["name"] == name) return it["expr"].get<std::string>();
    return std::string();
  };
  CHECK(exprOf(d2, "w") == "10 mm");
  REQUIRE(bs_doc_redo(d2) == BS_OK);
  CHECK(exprOf(d2, "w") == "15 mm");
  REQUIRE(bs_doc_undo(d2) == BS_OK);
  REQUIRE(bs_doc_undo(d2) == BS_OK);  // removes h
  CHECK(exprOf(d2, "h").empty());
  REQUIRE(bs_doc_undo(d2) == BS_OK);  // removes w
  CHECK(bs_doc_undo(d2) != BS_OK);
  // New ids never collide with ids redo can bring back.
  int64_t p3;
  REQUIRE(bs_param_add(d2, "z", "1", nullptr, &p3) == BS_OK);
  CHECK(p3 > p2);

  // Limit 0: nothing stored.
  REQUIRE(bs_doc_set_history_limit(d2, 0) == BS_OK);
  REQUIRE(bs_doc_save(d2, path.c_str()) == BS_OK);  // overwrites the existing file
  bs_doc_close(d2);
  bs_doc* d3 = nullptr;
  REQUIRE(bs_doc_open(path.c_str(), &d3, &fl) == BS_OK);
  REQUIRE(bs_doc_undo_state_json(d3, &p) == BS_OK);
  CHECK(takeJson(p)["can_undo"] == false);
  CHECK(bs_doc_set_history_limit(d3, -1) == BS_ERR_INVALID_ARG);
  bs_doc_close(d3);
  std::error_code ec;
  std::filesystem::remove_all(std::filesystem::path(dir).parent_path(), ec);
}

TEST_CASE("capi: drawing joins nearby points; snaps already held are fine; grid patterns stay fast") {
  bs_doc* d = bs_doc_new(nullptr);
  int64_t sid;
  REQUIRE(bs_feature_add(d, "sketch", nullptr, &sid) == BS_OK);
  bs_sketch* sk;
  REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
  int64_t l1, r[4];
  REQUIRE(bs_sk_add_line(sk, 0, 0, 30, 0, &l1) == BS_OK);
  // a rectangle drawn with its corner 0.02 mm off the line end, its bottom on the line
  REQUIRE(bs_sk_add_rect(sk, 30.02, 0.01, 50, 20, r) == BS_OK);
  const bs_sk_snapshot* s = bs_sk_snapshot_get(sk);
  int merged = 0, autoC = 0;
  for (int i = 0; i < s->n_entities; ++i) merged += (s->entities[i].flags & BS_SKE_MERGED) ? 1 : 0;
  CHECK(merged >= 1);
  (void)autoC;
  // the UI then applies the snap it showed: already held, so OK and nothing added
  int64_t p0 = 0;
  for (int i = 0; i < s->n_entities; ++i)
    if (s->entities[i].id == r[0]) p0 = s->entities[i].pts[0];
  REQUIRE(p0);
  int64_t l1end = 0;
  for (int i = 0; i < s->n_entities; ++i)
    if (s->entities[i].id == l1) l1end = s->entities[i].pts[1];
  bs_snap sn{};
  sn.kind = BS_SNAP_POINT;
  sn.target = l1end;
  int64_t oc = -1;
  CHECK(bs_sk_apply_snap(sk, p0, &sn, &oc) == BS_OK);
  CHECK(oc == 0);
  // one undo step removes the rectangle and its joins together
  REQUIRE(bs_sketch_undo(sk) == BS_OK);
  s = bs_sk_snapshot_get(sk);
  REQUIRE(s->n_constraints == 1);  // only the line's start joined to the origin when it was drawn
  CHECK(s->constraints[0].type == BS_SKC_COINCIDENT);
  CHECK(s->constraints[0].refs[1] == BS_SK_ORIGIN);
  // a 20 x 20 linked grid of squares touching each other
  int64_t q[4];
  REQUIRE(bs_sk_add_rect(sk, 100, 100, 110, 110, q) == BS_OK);
  auto t0 = std::chrono::steady_clock::now();
  char* pj;
  REQUIRE(bs_sk_pattern_grid(sk, q, 4, 1, 0, 20, 10, 0, 1, 20, 10, &pj) == BS_OK);
  bs_free(pj);
  double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
  MESSAGE("grid 20x20 with joins: ", secs, " s");
  CHECK(secs < 3.0);
  REQUIRE(bs_sketch_close(sk, 0) == BS_OK);
  bs_doc_close(d);
}
