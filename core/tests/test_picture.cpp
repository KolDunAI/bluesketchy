// Pictures: SVG / pixels -> contours -> sketch regions -> 3D.
#include <chrono>
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "bluesketch.h"
#include "doctest/doctest.h"
#include "image/image.h"
#include "sketch/sketch.h"
#include "util/json.h"

using namespace bs;

namespace {
struct Fixture {
  ParamTable params;
  int64_t next = 1000;
  sk::Sketch sk{&params, 1, [this] { return next++; }};
};
std::shared_ptr<img::Image> svg(const std::string& body) {
  std::shared_ptr<img::Image> r;
  const std::string t = R"(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">)" + body + "</svg>";
  REQUIRE(img::Image::fromSvg(t.data(), t.size(), &r).ok());
  return r;
}
// A ring with a square standing free inside it.
const char* kRing = R"(<path fill-rule="evenodd" d="M50 10A40 40 0 1 1 50 90A40 40 0 1 1 50 10Z
  M50 20A30 30 0 1 1 50 80A30 30 0 1 1 50 20Z"/><rect x="40" y="40" width="20" height="20"/>)";
const double kPi = 3.14159265358979;
const double kRingArea = kPi * (40 * 40 - 30 * 30);

int64_t put(sk::Sketch& s, const img::Image& im, const json& o, int64_t replace = 0, json* res = nullptr) {
  img::Options opt;
  REQUIRE(img::Options::fromJson(o, &opt).ok());
  img::Result r;
  REQUIRE(im.trace(opt, &r).ok());
  json out;
  REQUIRE(s.setPicture(r, o, im.width(), im.height(), replace, &out).ok());
  if (res) *res = out;
  return out["picture"].get<int64_t>();
}
struct Areas {
  double material = 0, empty = 0;
  int pieces = 0, holes = 0;
};
Areas areas(const sk::Sketch& s) {
  Areas a;
  for (auto& r : s.profilesJson(1)) {
    if (!r.contains("picture")) continue;
    const double v = r["area"].get<double>();
    if (r["material"].get<bool>()) a.material += v, ++a.pieces;
    else a.empty += v, ++a.holes;
  }
  return a;
}
json take(char* p) {
  json j = json::parse(p);
  bs_free(p);
  return j;
}
}  // namespace

TEST_CASE("picture: parts of an SVG and their regions") {
  auto im = svg(kRing);
  {
    Fixture f;
    put(f.sk, *im, {{"width", 100}});
    const Areas a = areas(f.sk);
    CHECK(a.pieces == 2);
    CHECK(a.holes == 1);
    CHECK(a.material == doctest::Approx(kRingArea + 400).epsilon(0.002));
    CHECK(a.empty == doctest::Approx(kPi * 900 - 400).epsilon(0.002));
    CHECK(f.sk.snapshot()->dof == 0);
  }
  {
    Fixture f;  // the outline, filled
    put(f.sk, *im, {{"width", 100}, {"part", "outer"}});
    const Areas a = areas(f.sk);
    CHECK(a.pieces == 1);
    CHECK(a.holes == 0);
    CHECK(a.material == doctest::Approx(kPi * 1600).epsilon(0.002));
  }
  {
    Fixture f;  // what is inside it
    put(f.sk, *im, {{"width", 100}, {"part", "inner"}});
    const Areas a = areas(f.sk);
    CHECK(a.material == doctest::Approx(kPi * 900 - 400).epsilon(0.002));
  }
  {
    Fixture f;  // a plate with the drawing cut out
    put(f.sk, *im, {{"width", 100}, {"frame", {{"margin", 10}}}});
    const Areas a = areas(f.sk);
    CHECK(a.pieces == 2);  // the disc inside the ring falls out: that is what bridges are for
    CHECK(a.empty == doctest::Approx(kRingArea + 400).epsilon(0.002));
  }
}

TEST_CASE("picture: bridges join free pieces") {
  auto im = svg(kRing);
  Fixture f;
  put(f.sk, *im, {{"width", 100}, {"bridges", {{"auto", true}, {"width", 2}}}});
  CHECK(areas(f.sk).pieces == 1);
  // By hand: from the square to the ring on the right.
  Fixture g;
  put(g.sk, *im, {{"width", 100}, {"bridges", {{"width", 2}, {"list", {{5, 0, 35, 0}}}}}});
  const Areas a = areas(g.sk);
  CHECK(a.pieces == 1);
  CHECK(a.material > kRingArea + 400 + 30);
  // A plate keeps its middle.
  Fixture h;
  put(h.sk, *im, {{"width", 100}, {"frame", {{"margin", 10}}}, {"bridges", {{"auto", true}, {"per_piece", 2}, {"width", 2}}}});
  CHECK(areas(h.sk).pieces == 1);
}

TEST_CASE("picture: photo by brightness") {
  const int n = 200;  // dark disc with a light hole on white
  std::vector<uint8_t> px(n * n * 4, 255);
  for (int y = 0; y < n; ++y)
    for (int x = 0; x < n; ++x) {
      const double d = std::hypot(x + 0.5 - 100, y + 0.5 - 100);
      if (d < 80 && d > 30) px[(y * n + x) * 4] = px[(y * n + x) * 4 + 1] = px[(y * n + x) * 4 + 2] = 20;
    }
  std::shared_ptr<img::Image> im;
  REQUIRE(img::Image::fromRgba(n, n, px.data(), &im).ok());
  Fixture f;
  json res;
  put(f.sk, *im, {{"width", 100}, {"method", "tone"}, {"tolerance", 0.1}}, 0, &res);
  const Areas a = areas(f.sk);
  CHECK(a.pieces == 1);
  CHECK(a.material == doctest::Approx(kPi * (1600 - 225)).epsilon(0.02));
  CHECK(res["edges"].get<int>() < 40);
}

TEST_CASE("picture: moves whole, survives save and undo, sits still in the solver") {
  auto im = svg(kRing);
  Fixture f;
  const int64_t pic = put(f.sk, *im, {{"width", 100}});
  const Areas a0 = areas(f.sk);
  const json saved = f.sk.toJson();
  CHECK(saved["entities"].empty());  // all of it is packed
  Fixture g;
  REQUIRE(g.sk.fromJson(saved).ok());
  CHECK(g.sk.toJson() == saved);
  CHECK(areas(g.sk).material == doctest::Approx(a0.material));

  // One of its curves pulls the rest along, and the placement for later edits.
  int64_t curve = 0;
  for (auto& [id, e] : f.sk.entities())
    if (e.picture && e.type != sk::Point) curve = id;
  REQUIRE(f.sk.dragBegin({curve}, 0, 0).ok());
  REQUIRE(f.sk.dragMove(3, 4).ok());
  REQUIRE(f.sk.dragMove(30, 7).ok());
  REQUIRE(f.sk.dragEnd(true).ok());
  json p = f.sk.picturesJson()[0];
  CHECK(p["options"]["x"].get<double>() == doctest::Approx(30));
  CHECK(p["options"]["y"].get<double>() == doctest::Approx(7));
  CHECK(p["bbox"][0].get<double>() == doctest::Approx(-10).epsilon(0.01));
  CHECK(areas(f.sk).material == doctest::Approx(a0.material));
  json out;
  REQUIRE(f.sk.transformSel({curve}, 0, 0, kPi / 2, 30, 7, 2, false, &out).ok());
  CHECK(areas(f.sk).material == doctest::Approx(4 * a0.material));
  p = f.sk.picturesJson()[0];
  CHECK(p["options"]["width"].get<double>() == doctest::Approx(200));
  CHECK(p["options"]["angle"].get<double>() == doctest::Approx(kPi / 2));
  // Traced again with these options it lands in the same place.
  const json box = p["bbox"];
  CHECK(put(f.sk, *im, p["options"], pic) == pic);
  p = f.sk.picturesJson()[0];
  for (int k = 0; k < 4; ++k) CHECK(p["bbox"][k].get<double>() == doctest::Approx(box[k].get<double>()).epsilon(0.001));
  CHECK(f.sk.pictures().size() == 1);

  for (int i = 0; i < 3; ++i) REQUIRE(f.sk.undo());
  CHECK(f.sk.toJson() == saved);

  // A copy is a picture of its own.
  std::vector<int64_t> all;
  const json now = f.sk.picturesJson();
  for (auto& id : now[0]["ids"]) all.push_back(id.get<int64_t>());
  REQUIRE(f.sk.transformSel(all, 200, 0, 0, 0, 0, 1, true, &out).ok());
  CHECK(f.sk.pictures().size() == 2);
  CHECK(areas(f.sk).material == doctest::Approx(2 * a0.material));
  REQUIRE(f.sk.deleteEntities(all).ok());
  CHECK(f.sk.pictures().size() == 1);
}

TEST_CASE("picture: other geometry can hold on to it") {
  auto im = svg(R"(<rect x="0" y="0" width="100" height="100"/>)");
  Fixture f;
  put(f.sk, *im, {{"width", 100}});
  std::vector<int64_t> lines;
  for (auto& [id, e] : f.sk.entities())
    if (e.type == sk::Line) lines.push_back(id);
  REQUIRE(lines.size() == 4);
  int64_t c, d, free = 0;
  REQUIRE(f.sk.addCircle(70, 3, 5, &c).ok());
  const sk::Entity* l = f.sk.entity(lines[0]);
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(c)->pts[0], l->pts[0]}, &d).ok());
  double x, y, px, py;
  f.sk.pointXY(f.sk.entity(c)->pts[0], &x, &y);
  f.sk.pointXY(l->pts[0], &px, &py);
  CHECK(std::hypot(x - px, y - py) < 1e-6);
  CHECK(std::abs(std::abs(px) - 50) < 1e-5);  // the picture did not give way
  // Between its own lines there is nothing to solve; a size only measures.
  CHECK(!f.sk.addConstraint(BS_SKC_PARALLEL, {lines[0], lines[1]}, &d).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {lines[0]}, nullptr, true, 0, 0, &d).ok());
  CHECK(!f.sk.constraint(d)->driving);
  CHECK(f.sk.constraint(d)->value == doctest::Approx(100));
  // Trimming leaves pieces that stay.
  REQUIRE(f.sk.addLine(-80, 10, 80, 10, &free).ok());
  json out;
  int64_t side = 0;
  for (int64_t id : lines) {
    f.sk.pointXY(f.sk.entity(id)->pts[0], &x, &y);
    f.sk.pointXY(f.sk.entity(id)->pts[1], &px, &py);
    if (x < -49 && px < -49) side = id;
  }
  const size_t cons = f.sk.constraints().size();
  REQUIRE(f.sk.breakAt(side, -50, 20, &out).ok());
  CHECK(out["created"].size() == 1);
  CHECK(f.sk.entity(out["created"][0].get<int64_t>())->picture != 0);
  CHECK(f.sk.constraints().size() == cons);
  CHECK(areas(f.sk).material == doctest::Approx(1e4).epsilon(0.001));

  // Made ordinary, the outline is held by its joints.
  Fixture g;
  const int64_t pic = put(g.sk, *im, {{"width", 100}});
  REQUIRE(g.sk.unlinkPicture(pic).ok());
  CHECK(g.sk.pictures().empty());
  CHECK(g.sk.constraints().size() == 4);
  CHECK(g.sk.snapshot()->dof == 8);
}

TEST_CASE("picture: extruded, and the body follows a new trace") {
  bs_doc* d = bs_doc_new(nullptr);
  const std::string t = std::string(R"(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">)") + kRing + "</svg>";
  bs_image* im = bs_image_open_svg(t.data(), (int64_t)t.size());
  REQUIRE(im);
  CHECK(bs_image_open_svg("nonsense", 8) == nullptr);
  char* p;
  REQUIRE(bs_image_trace_json(im, R"({"width":50})", &p) == BS_OK);
  CHECK(take(p)["pieces"] == 2);
  int64_t sid, ex;
  REQUIRE(bs_feature_add(d, "sketch", R"({"plane":"origin/xy"})", &sid) == BS_OK);
  auto edit = [&](const char* o, int64_t replace) {
    bs_sketch* sk;
    REQUIRE(bs_sketch_open(d, sid, &sk) == BS_OK);
    REQUIRE(bs_sk_picture_set(sk, im, o, replace, &p) == BS_OK);
    const int64_t id = take(p)["picture"].get<int64_t>();
    REQUIRE(bs_sketch_close(sk, 1) == BS_OK);
    return id;
  };
  const int64_t pic = edit(R"({"width":50,"bridges":{"auto":true,"width":2}})", 0);
  if (bs_has_3d()) {
    const std::string params = R"({"profiles":["sketch:)" + std::to_string(sid) + "/picture:" + std::to_string(pic) + R"("],"distance":"4 mm"})";
    REQUIRE(bs_feature_add(d, "extrude", params.c_str(), &ex) == BS_OK);
    auto volume = [&] {
      for (int i = 0; i < 4000; ++i) {
        REQUIRE(bs_doc_timeline_json(d, &p) == BS_OK);
        json tl = take(p);
        if (tl["computed_revision"] == tl["revision"]) {
          for (auto& f : tl["features"]) CHECK_MESSAGE(f["status"] == "ok", f.dump());
          break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
      }
      bs_scene* s = bs_scene_acquire(d);
      double v = 0;
      CHECK(bs_scene_body_count(s) == 1);
      for (int b = 0; b < bs_scene_body_count(s); ++b) {
        bs_body_mesh m{};
        REQUIRE(bs_scene_body(s, b, &m) == BS_OK);
        for (int k = 0; k < 3 * m.n_triangles; k += 3) {
          const float *a = m.positions + 3 * m.indices[k], *q = m.positions + 3 * m.indices[k + 1], *c = m.positions + 3 * m.indices[k + 2];
          v += (a[0] * (q[1] * c[2] - q[2] * c[1]) - a[1] * (q[0] * c[2] - q[2] * c[0]) + a[2] * (q[0] * c[1] - q[1] * c[0])) / 6.0;
        }
      }
      bs_scene_release(s);
      return v;
    };
    const double v = volume();
    CHECK(v > (kRingArea + 400) / 4 * 4);
    CHECK(v < (kRingArea + 400) / 4 * 4 * 1.05);
    CHECK(edit(R"({"width":50,"part":"outer"})", pic) == pic);
    CHECK(volume() == doctest::Approx(kPi * 400 * 4).epsilon(0.01));
  }
  bs_image_close(im);
  bs_doc_close(d);
}

TEST_CASE("sketch: a nearly straight arc does not blur the regions") {
  Fixture f;
  int64_t r[4], id;
  REQUIRE(f.sk.addRect(0, 0, 2, 2, r).ok());
  REQUIRE(f.sk.addArc(0, 1e4 + 5, 1e4, -kPi / 2 - 1e-3, -kPi / 2 + 1e-3, &id).ok());
  CHECK(f.sk.regions().size() == 1);
}

TEST_CASE("picture: a photo on a plane") {
  bs_doc* d = bs_doc_new(nullptr);
  int64_t plane, id;
  char* p;
  REQUIRE(bs_feature_add(d, "plane", R"({"mode":"offset","refs":["origin/xy"],"offset":"10 mm"})", &plane) == BS_OK);
  const std::string on = "\"plane\":\"feature:" + std::to_string(plane) + "\"";
  REQUIRE(bs_doc_images_json(d, ("{" + on + R"(,"width":"80 mm","aspect":2})").c_str(), 0, &p) == BS_OK);  // being placed
  json r = take(p);
  REQUIRE(r.size() == 1);
  CHECK(r[0]["o"] == json({0.0, 0.0, 10.0}));
  CHECK(r[0]["height"].get<double>() == doctest::Approx(40));
  REQUIRE(bs_feature_add(d, "image", ("{" + on + R"(,"width":"80 mm","x":"5 mm","angle":"90 deg","source":"ui/pictures/a"})").c_str(), &id) == BS_OK);
  auto stored = [&] {
    REQUIRE(bs_doc_images_json(d, nullptr, 0, &p) == BS_OK);
    return take(p);
  };
  r = stored();
  REQUIRE(r.size() == 1);
  CHECK(r[0]["id"] == id);
  CHECK(r[0]["source"] == "ui/pictures/a");
  CHECK(r[0]["o"][0].get<double>() == doctest::Approx(5));
  CHECK(r[0]["x"][1].get<double>() == doctest::Approx(1));
  REQUIRE(bs_doc_images_json(d, R"({"width":"20 mm"})", id, &p) == BS_OK);  // being edited
  CHECK(take(p)[0]["width"].get<double>() == doctest::Approx(20));
  REQUIRE(bs_doc_undo(d) == BS_OK);
  CHECK(stored().empty());
  bs_doc_close(d);
}

namespace {
// A pale "hand" and a dark "head" with a pale face on a background that goes from yellow to orange.
// Eyes and a mouth stand free in the face; between the arm and the head there is background again.
std::vector<uint8_t> portrait(int n) {
  std::vector<uint8_t> px((size_t)n * n * 4, 255);
  for (int y = 0; y < n; ++y)
    for (int x = 0; x < n; ++x) {
      const double u = (x + 0.5) / n, v = (y + 0.5) / n;
      double c[3] = {240, 205 - 60 * v, 100};
      auto set = [&](double r, double g, double b) { c[0] = r, c[1] = g, c[2] = b; };
      auto in = [&](double cx, double cy, double rx, double ry) { return std::pow((u - cx) / rx, 2) + std::pow((v - cy) / ry, 2) < 1; };
      if (v > 0.8) set(40, 50, 80);
      if (in(0.4, 0.45, 0.28, 0.33)) set(60, 40, 25);
      if (in(0.4, 0.5, 0.18, 0.22)) set(235, 190, 160);
      if (in(0.33, 0.45, 0.04, 0.025) || in(0.47, 0.45, 0.04, 0.025) || in(0.4, 0.62, 0.07, 0.02)) set(50, 30, 30);
      if (std::abs(u - 0.85) < 0.06 && v > 0.35) set(235, 215, 200);
      for (int k = 0; k < 3; ++k) px[((size_t)y * n + x) * 4 + k] = (uint8_t)c[k];
    }
  return px;
}
bool darkAt(const img::Result& r, double x, double y) {
  bool in = false;
  for (auto& c : r.contours) {
    const auto p = img::tessellate(c.segs, 0.05);
    for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++)
      if ((p[i][1] > y) != (p[j][1] > y) && x < (p[j][0] - p[i][0]) * (y - p[i][1]) / (p[j][1] - p[i][1]) + p[i][0]) in = !in;
  }
  return in;
}
}  // namespace

TEST_CASE("picture: a portrait for a shadow") {
  const int n = 500;
  const auto px = portrait(n);
  std::shared_ptr<img::Image> im;
  REQUIRE(img::Image::fromRgba(n, n, px.data(), &im).ok());
  auto run = [&](json o) {
    o["method"] = "shadow", o["width"] = 100;
    img::Options opt;
    REQUIRE(img::Options::fromJson(o, &opt).ok());
    img::Result r;
    REQUIRE(im->trace(opt, &r).ok());
    return r;
  };
  auto at = [](const img::Result& r, double u, double v) { return darkAt(r, u * 100 - 50, 50 - v * 100); };
  const auto r = run({{"detail", 2}});
  CHECK_FALSE(at(r, 0.05, 0.05));  // the background is light at both ends of its gradient
  CHECK_FALSE(at(r, 0.05, 0.78));
  CHECK_FALSE(at(r, 0.74, 0.6));
  CHECK(at(r, 0.4, 0.2));          // hair, clothes, eyes
  CHECK(at(r, 0.4, 0.9));
  CHECK(at(r, 0.33, 0.45));
  CHECK_FALSE(at(r, 0.4, 0.53));   // face
  CHECK_FALSE(at(r, 0.85, 0.6));   // the arm is light inside its outline
  CHECK(at(r, 0.80, 0.6));
  CHECK(r.pieces > 1);

  const auto one = run({{"detail", 2}, {"bridges", {{"auto", true}, {"width", 2}}}});
  CHECK(one.pieces == 1);
  CHECK(at(one, 0.4, 0.62));       // the mouth stays

  // Inverted: the light parts, and nothing dark floats in them.
  const auto light = run({{"detail", 2}, {"invert", true}, {"bridges", {{"auto", true}}}});
  CHECK(at(light, 0.4, 0.53));
  CHECK_FALSE(at(light, 0.4, 0.2));
  CHECK(light.bridges.empty());
  CHECK(at(light, 0.05, 0.05));
}
