#include "doc/document.h"
#include "doc/compute_cache.h"
#include "doc/paint.h"
#include "occt/occt_loader.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <limits>
#include <regex>

#include "bluesketch.h"

namespace bs {

const char* kAppVersion = "0.1.0";

const std::map<std::string, std::map<std::string, int32_t>>& exprFields() {
  static const std::map<std::string, std::map<std::string, int32_t>> m = {
      {"extrude", {{"/distance", kDimLength}, {"/distance2", kDimLength}, {"/taper", kDimAngle}, {"/taper_inner", kDimAngle}, {"/thin/thickness", kDimLength}}},
      {"pattern_linear", {{"/count", kDimNone}, {"/spacing", kDimLength}, {"/count2", kDimNone}, {"/spacing2", kDimLength}}},
      {"pattern_circular", {{"/count", kDimNone}, {"/angle", kDimAngle}, {"/start_angle", kDimAngle}, {"/end_angle", kDimAngle}}},
      {"pattern_path", {{"/count", kDimNone}, {"/spacing", kDimLength}}},
      {"primitive", {{"/width", kDimLength}, {"/length", kDimLength}, {"/height", kDimLength}, {"/radius", kDimLength}, {"/radius2", kDimLength}}},
      {"shell", {{"/thickness", kDimLength}}},
      {"draft", {{"/angle", kDimAngle}}},
      {"thicken", {{"/thickness", kDimLength}}},
      {"offset_face", {{"/distance", kDimLength}}},
      {"scale_body", {{"/scale", kDimNone}, {"/scale_x", kDimNone}, {"/scale_y", kDimNone}, {"/scale_z", kDimNone}}},
      {"hole", {{"/diameter", kDimLength}, {"/depth", kDimLength}, {"/tip_angle", kDimAngle}, {"/cb_diameter", kDimLength}, {"/cb_depth", kDimLength}, {"/cs_diameter", kDimLength}, {"/cs_angle", kDimAngle}}},
      {"coil", {{"/diameter", kDimLength}, {"/pitch", kDimLength}, {"/turns", kDimNone}, {"/section", kDimLength}}},
      {"pipe", {{"/diameter", kDimLength}, {"/inner_diameter", kDimLength}}},
      {"revolve", {{"/angle", kDimAngle}, {"/angle2", kDimAngle}, {"/start_angle", kDimAngle}, {"/end_angle", kDimAngle}}},
      {"fillet", {{"/radius", kDimLength}}},
      {"chamfer", {{"/distance", kDimLength}, {"/distance2", kDimLength}, {"/angle", kDimAngle}}},
      {"image", {{"/x", kDimLength}, {"/y", kDimLength}, {"/width", kDimLength}, {"/angle", kDimAngle}}},
      {"plane", {{"/offset", kDimLength}, {"/angle", kDimAngle}}},
      {"move_body", {{"/translate/0", kDimLength}, {"/translate/1", kDimLength}, {"/translate/2", kDimLength}, {"/angle", kDimAngle}}},
      {"shadow_cut", {{"/keep_left", kDimLength}, {"/keep_right", kDimLength}, {"/keep_front", kDimLength}, {"/keep_back", kDimLength}, {"/keep_bottom", kDimLength}, {"/keep_top", kDimLength}, {"/bridge_width", kDimLength}, {"/support_gap", kDimLength}, {"/overhang_angle", kDimAngle}, {"/bridge_span", kDimLength}}},
      {"light", {{"/x", kDimLength}, {"/y", kDimLength}, {"/height", kDimLength}, {"/tilt", kDimAngle}, {"/turn", kDimAngle},
                 {"/diameter", kDimLength}, {"/width", kDimLength}, {"/length", kDimLength}, {"/beam", kDimAngle},
                 {"/lumens", kDimNone}, {"/holder_diameter", kDimLength}, {"/holder_height", kDimLength}, {"/screen_size", kDimLength}}},
  };
  return m;
}

json defaultsFor(const std::string& type) {
  if (type == "sketch") return {{"plane", "origin/xy"}};
  if (type == "extrude")
    return {{"profiles", json::array()}, {"direction", "one"}, {"extent", "distance"}, {"distance", "10 mm"},
            {"flip", false}, {"taper", "0 deg"}, {"taper_inner", "0 deg"}, {"taper_link", "same"}, {"operation", "new"}, {"targets", json::array()}, {"thin", nullptr}, {"direction_ref", nullptr}};
  if (type == "revolve")
    return {{"profiles", json::array()}, {"axis", nullptr}, {"angle_type", "full"}, {"angle", "360 deg"},
            {"start_angle", "0 deg"}, {"end_angle", "90 deg"}, {"reverse", false}, {"operation", "new"}, {"targets", json::array()}};
  if (type == "fillet") return {{"edges", json::array()}, {"faces", json::array()}, {"radius", "1 mm"}};
  if (type == "chamfer") return {{"edges", json::array()}, {"mode", "distance"}, {"distance", "1 mm"}};
  if (type == "boolean") return {{"target", nullptr}, {"tools", json::array()}, {"operation", "join"}, {"keep_tools", false}};
  if (type == "image")
    return {{"plane", "origin/xy"}, {"source", ""}, {"x", "0 mm"}, {"y", "0 mm"}, {"width", "100 mm"}, {"aspect", 1.0},
            {"angle", "0 deg"}, {"opacity", 0.6}, {"flip", false}};
  if (type == "plane") return {{"mode", "offset"}, {"refs", json::array({"origin/xy"})}, {"offset", "10 mm"}};
  if (type == "axis") return {{"mode", "two_points"}, {"refs", json::array()}};
  if (type == "point") return {{"mode", "vertex"}, {"refs", json::array()}};
  if (type == "move_body") return {{"bodies", json::array()}, {"copy", false}};
  if (type == "sweep")
    return {{"profiles", json::array()}, {"path", json::array()}, {"operation", "new"}, {"targets", json::array()}};
  if (type == "split_body") return {{"body", nullptr}, {"tool", nullptr}};
  if (type == "delete_body") return {{"bodies", json::array()}};
  if (type == "pattern_linear")
    return {{"bodies", json::array()}, {"direction", "origin/x"}, {"count", "3"}, {"spacing", "10 mm"},
            {"direction2", nullptr}, {"count2", "1"}, {"spacing2", "10 mm"}, {"operation", "new"}};
  if (type == "pattern_circular")
    return {{"bodies", json::array()}, {"axis", "origin/z"}, {"count", "6"}, {"angle", "360 deg"}, {"operation", "new"}};
  if (type == "ucs") return {{"origin", "origin"}, {"x", nullptr}, {"z", nullptr}, {"flip_x", false}};
  if (type == "primitive")
    return {{"shape", "box"}, {"plane", "origin/xy"}, {"position", {0, 0}}, {"centered", false}, {"width", "10 mm"},
            {"length", "10 mm"}, {"height", "10 mm"}, {"radius", "5 mm"}, {"radius2", "2 mm"}, {"flip", false},
            {"operation", "new"}, {"targets", json::array()}};
  if (type == "shell") return {{"faces", json::array()}, {"thickness", "1 mm"}, {"direction", "inside"}};
  if (type == "draft") return {{"faces", json::array()}, {"plane", nullptr}, {"angle", "3 deg"}, {"flip", false}};
  if (type == "thicken")
    return {{"faces", json::array()}, {"thickness", "1 mm"}, {"direction", "one"}, {"operation", "new"}, {"targets", json::array()}};
  if (type == "offset_face") return {{"faces", json::array()}, {"distance", "1 mm"}};
  if (type == "scale_body")
    return {{"bodies", json::array()}, {"point", "origin"}, {"scale", "1"}, {"nonuniform", false}, {"scale_x", "1"},
            {"scale_y", "1"}, {"scale_z", "1"}};
  if (type == "loft") return {{"profiles", json::array()}, {"ruled", false}, {"closed", false}, {"operation", "new"}, {"targets", json::array()}};
  if (type == "hole")
    return {{"sketch", nullptr}, {"points", json::array()}, {"type", "simple"}, {"diameter", "5 mm"}, {"extent", "distance"},
            {"depth", "10 mm"}, {"tip_angle", "118 deg"}, {"cb_diameter", "9 mm"}, {"cb_depth", "3 mm"},
            {"cs_diameter", "10 mm"}, {"cs_angle", "90 deg"}, {"flip", false}, {"targets", json::array()}};
  if (type == "coil")
    return {{"plane", "origin/xy"}, {"position", {0, 0}}, {"diameter", "20 mm"}, {"pitch", "5 mm"}, {"turns", "5"},
            {"section", "2 mm"}, {"operation", "new"}, {"targets", json::array()}};
  if (type == "pipe")
    return {{"path", json::array()}, {"diameter", "5 mm"}, {"inner_diameter", "0 mm"}, {"operation", "new"}, {"targets", json::array()}};
  if (type == "pattern_path")
    return {{"bodies", json::array()}, {"path", json::array()}, {"count", "5"}, {"spacing", "0 mm"}, {"align", false},
            {"operation", "new"}};
  if (type == "mirror_body") return {{"bodies", json::array()}, {"plane", "origin/yz"}, {"operation", "new"}};
  if (type == "shadow_cut")
    return {{"bodies", json::array()}, {"light", nullptr}, {"profiles", json::array()}, {"area", "shadow"},
            {"keep_left", "0 mm"}, {"keep_right", "0 mm"}, {"keep_front", "0 mm"}, {"keep_back", "0 mm"},
            {"keep_bottom", "3 mm"}, {"keep_top", "0 mm"}, {"loose", "bridge"}, {"bridge_width", "0.8 mm"},
            {"overhangs", "supports"}, {"support_gap", "0.2 mm"}, {"overhang_angle", "60 deg"},
            {"bridge_span", "10 mm"}, {"print_up", "origin/z"}, {"print_flip", false}};
  if (type == "light")
    return {{"kind", "led"}, {"preset", ""}, {"on", true}, {"plane", "origin/xy"}, {"point", nullptr}, {"body", nullptr},
            {"x", "0 mm"}, {"y", "0 mm"}, {"height", "50 mm"}, {"tilt", "0 deg"}, {"turn", "0 deg"}, {"flip", true},
            {"shape", "disc"}, {"diameter", "3 mm"}, {"width", "3 mm"}, {"length", "3 mm"}, {"beam", "120 deg"},
            {"lumens", "10"}, {"color", "#FFD9A8"}, {"holder_diameter", "0 mm"}, {"holder_height", "0 mm"},
            {"screen", "origin/xy"}, {"screen_size", "0 mm"}};
  return nullptr;
}


namespace {
std::atomic<int64_t> gNextDocId{1};
std::mutex gCbMu;
EventCb gCb = nullptr;
void* gCbUser = nullptr;
constexpr double kPi = 3.14159265358979323846;

const char* typeTitle(const std::string& t) {
  static const std::map<std::string, const char*> m = {
      {"sketch", "Sketch"}, {"extrude", "Extrude"}, {"revolve", "Revolve"}, {"fillet", "Fillet"},
      {"chamfer", "Chamfer"}, {"boolean", "Combine"}, {"plane", "Plane"}, {"image", "Picture"}, {"axis", "Axis"},
      {"point", "Point"}, {"move_body", "Move"}, {"split_body", "Split"}, {"sweep", "Sweep"}, {"delete_body", "Delete"},
      {"pattern_linear", "LinearPattern"}, {"pattern_circular", "CircularPattern"}, {"mirror_body", "Mirror"}, {"pattern_path", "PathPattern"},
      {"primitive", "Primitive"}, {"shell", "Shell"}, {"draft", "Draft"}, {"thicken", "Thicken"},
      {"offset_face", "OffsetFace"}, {"scale_body", "Scale"}, {"loft", "Loft"}, {"hole", "Hole"}, {"coil", "Coil"},
      {"pipe", "Pipe"}, {"ucs", "UCS"}, {"light", "Light"}, {"shadow_cut", "ShadowCut"}};
  auto it = m.find(t);
  return it == m.end() ? "Feature" : it->second;
}

bool isNumber(const json& j) { return j.is_number(); }
}  // namespace

void setEventCallback(EventCb cb, void* user) {
  std::lock_guard<std::mutex> l(gCbMu);
  gCb = cb;
  gCbUser = user;
}

// ------------------------------------------------------------------ lifetime

Document::Document(const json& options) : docId_(gNextDocId++) {
  name_ = options.is_object() ? options.value("name", "Без названия") : "Без названия";
  if (options.is_object() && options.contains("units"))
    if (auto u = parseLengthUnit(options["units"].get<std::string>())) params_.setUnits(*u);
  params_.setOrderFn([this](int64_t fid) { return indexOf(fid); });
  params_.setIdAlloc([this] { return allocId(); });
  auto sc = std::make_shared<Scene>();
  scene_ = sc;
  baseScene_ = sc;
  shapes_ = std::make_shared<BodyShapes>();
  cache_ = std::make_unique<ComputeCache>();
  worker_ = std::thread([this] { workerLoop(); });
  requestRecompute();
}

Document::~Document() {
  {
    std::lock_guard<std::mutex> l(wmu_);
    wStop_ = true;
  }
  wcv_.notify_all();
  if (worker_.joinable()) worker_.join();
  std::vector<std::thread> th;
  {
    std::lock_guard<std::mutex> l(jobsMu_);
    for (auto& j : jobs_) j->cancel = true;
    th.swap(jobThreads_);
  }
  for (auto& t : th)
    if (t.joinable()) t.join();
}

Feature* Document::feature(int64_t id) {
  for (auto& f : features_)
    if (f->id == id) return f.get();
  return nullptr;
}
int32_t Document::indexOf(int64_t id) const {
  for (size_t i = 0; i < features_.size(); ++i)
    if (features_[i]->id == id) return (int32_t)i;
  return -1;
}

// ------------------------------------------------------------------ events

void Document::post(int32_t ev, int64_t a, int64_t b) {
  std::lock_guard<std::mutex> l(evMu_);
  events_.push_back({ev, a, b});
}

void Document::flushEvents() {
  std::vector<std::array<int64_t, 3>> evs;
  {
    std::lock_guard<std::mutex> l(evMu_);
    evs.swap(events_);
  }
  if (evs.empty()) return;
  EventCb cb;
  void* user;
  {
    std::lock_guard<std::mutex> l(gCbMu);
    cb = gCb;
    user = gCbUser;
  }
  if (!cb) return;
  for (auto& e : evs) cb(user, (int32_t)e[0], docId_, e[1], e[2]);
}

void Document::edited() {
  previewClear();  // a committed edit replaces any preview
  ++revision_;
  dirty_ = true;
  post(BS_EV_DOC_CHANGED, (int64_t)revision_, 0);
  requestRecompute();
}

// ------------------------------------------------------------------ info

json Document::infoJson() const {
  return {{"name", name_},
          {"units", lengthUnitName(params_.units())},
          {"format_version", kFormatVersion},
          {"app_version", kAppVersion},
          {"read_only", readOnly_},
          {"dirty", dirty_},
          {"revision", revision_},
          {"feature_count", features_.size()}};
}

Status Document::setInfo(const json& patch) {
  if (readOnly_) return Status::Err(BS_ERR_READ_ONLY, "Документ открыт только для чтения");
  if (!patch.is_object()) return Status::Err(BS_ERR_INVALID_ARG, "Ожидается объект JSON");
  beginTx("Свойства");
  touchMeta();
  if (patch.contains("name")) name_ = patch["name"].get<std::string>();
  if (patch.contains("units")) {
    auto u = parseLengthUnit(patch["units"].get<std::string>());
    if (!u) {
      abortTx();
      return Status::Err(BS_ERR_INVALID_ARG, "Неизвестные единицы");
    }
    // Bare numbers keep their meaning: expressions are re-evaluated with the new
    // default unit only where they had none — same as Fusion.
    touchAllParams();
    params_.setUnits(*u);
    params_.evaluateAll();
  }
  commitTx();
  edited();
  return Status::Ok();
}

// ------------------------------------------------------------------ undo machinery

json Document::metaJson() const {
  json order = json::array();
  for (auto& f : features_) order.push_back(f->id);
  return {{"order", order}, {"rollback", rollback_}, {"name", name_}, {"units", lengthUnitName(params_.units())},
          {"next_d", params_.nextDNumber()}, {"paint", paint_}};
}

void Document::applyMeta(const json& m) {
  std::vector<std::unique_ptr<Feature>> reordered;
  for (auto& id : m["order"]) {
    for (auto& f : features_)
      if (f && f->id == id.get<int64_t>()) {
        reordered.push_back(std::move(f));
        break;
      }
  }
  features_ = std::move(reordered);
  rollback_ = m.value("rollback", -1);
  name_ = m.value("name", name_);
  if (m.contains("paint")) paint_ = m["paint"];  // absent in history saved before 0.30
  if (auto u = parseLengthUnit(m.value("units", "mm"))) params_.setUnits(*u);
}

// ------------------------------------------------------------------ painting

Status Document::setPaint(const json& rules) {
  if (readOnly_) return Status::Err(BS_ERR_READ_ONLY, "Документ открыт только для чтения");
  if (!rules.is_array()) return Status::Err(BS_ERR_INVALID_ARG, "Покраска: ожидается список правил");
  json out = json::array();
  for (auto& r : rules) {
    auto bad = [&](const std::string& m) {
      return Status::Err(BS_ERR_INVALID_ARG, "Покраска, правило " + std::to_string(out.size() + 1) + ": " + m);
    };
    if (!r.is_object() || !r.contains("kind") || !r["kind"].is_string()) return bad("нет поля kind");
    const std::string kind = r["kind"];
    json n = {{"kind", kind}, {"color", nullptr}};
    if (r.contains("color") && !r["color"].is_null()) {
      uint32_t c = r["color"].is_string() ? paint::parseColor(r["color"].get<std::string>()) : 0;
      if (!c) return bad("цвет задаётся как #RRGGBB");
      n["color"] = paint::colorText(c);
    }
    if (kind == "body" || kind == "face") {
      int64_t body = 0;
      std::string name;
      const std::string ref = r.contains("ref") && r["ref"].is_string() ? r["ref"].get<std::string>() : "";
      if (kind == "face" ? !paint::parseFaceRef(ref, &body, &name)
                         : !(ref.rfind("body:", 0) == 0 && ref.size() > 5 && ref.size() < 24 &&
                             ref.find_first_not_of("0123456789", 5) == std::string::npos))
        return bad(kind == "face" ? "нужна ссылка face:…" : "нужна ссылка body:…");
      n["ref"] = ref;
    } else if (kind == "feature") {
      if (!r.contains("feature") || !r["feature"].is_number_integer()) return bad("нет номера операции");
      n["feature"] = r["feature"];
    } else if (kind == "height") {
      // Ends: an expression, or a reference with the expression as an offset
      // from it; "distance" replaces "to" and is counted from "from".
      double v[3] = {0, 0, 0};
      bool has[3] = {false, false, false}, ref[2] = {false, false};
      const char* key[3] = {"from", "to", "distance"};
      for (int k = 0; k < 2; ++k) {
        const std::string rk = std::string(key[k]) + "_ref", sk = std::string(key[k]) + "_side";
        if (!r.contains(rk) || r[rk].is_null()) continue;
        const std::string t = r[rk].is_string() ? r[rk].get<std::string>() : "";
        if (t != "origin" && t != "origin/xy" && t.rfind("body:", 0) && t.rfind("face:", 0) && t.rfind("edge:", 0) &&
            t.rfind("vertex:", 0) && t.rfind("feature:", 0))
          return bad(rk + ": нужна ссылка на объект, грань, ребро или точку");
        n[rk] = t;
        ref[k] = true;
        if (r.contains(sk) && !r[sk].is_null()) {
          if (r[sk] != "bottom" && r[sk] != "top") return bad(sk + ": bottom или top");
          n[sk] = r[sk];
        }
      }
      for (int k = 0; k < 3; ++k) {
        if (k < 2) n[key[k]] = nullptr;
        if (!r.contains(key[k]) || r[key[k]].is_null()) continue;
        const json& x = r[key[k]];
        if (!x.is_string() && !x.is_number()) return bad(std::string(key[k]) + ": ожидается длина");
        const std::string text = x.is_string() ? x.get<std::string>() : x.dump() + " mm";
        Quantity q;
        Status s = params_.evalExpr(text, 0, kDimLength, &q);
        if (!s.ok()) {
          s.message = "Высота покраски «" + text + "»: " + s.message;
          return s;
        }
        n[key[k]] = text;
        v[k] = q.v;
        has[k] = true;
      }
      if (has[2]) {
        if (has[1] || ref[1]) return bad("нужно одно из двух: «до» или расстояние");
        if (!has[0] && !ref[0]) return bad("расстояние считается от «от»: задайте его");
        if (std::fabs(v[2]) < 1e-9) return bad("расстояние равно нулю");
      } else if (!has[0] && !has[1] && !ref[0] && !ref[1]) {
        return bad("задайте высоту «от» или «до»");
      }
      if (has[0] && has[1] && !ref[0] && !ref[1] && v[1] <= v[0]) return bad("«до» должно быть больше «от»");
    } else if (kind != "all") {
      return bad("неизвестный вид " + kind);
    }
    out.push_back(std::move(n));
  }
  if (out == paint_) return Status::Ok();
  beginTx("Покраска");
  touchMeta();
  paint_ = std::move(out);
  commitTx();
  edited();
  return Status::Ok();
}

namespace {
// Height of a rule's end; false if the expression is broken.
bool paintHeight(const ParamTable& params, const json& r, const char* key, double none, double* out, std::string* err) {
  *out = none;
  if (!r.contains(key) || !r[key].is_string()) return true;
  Quantity q;
  Status s = params.evalExpr(r[key].get<std::string>(), 0, kDimLength, &q);
  if (!s.ok()) {
    if (err) *err = s.message;
    return false;
  }
  *out = q.v;
  return true;
}
// Both ends of a height rule in mm; an open end is infinite.
bool paintSpan(const ParamTable& params, const json& r, const Scene& base, const std::map<std::string, double>& points,
               double z[2], std::string* err) {
  const double inf = std::numeric_limits<double>::infinity();
  const char* key[2] = {"from", "to"};
  bool ref[2];
  double h[2][2], off[2], dist = 0;
  const bool byDist = r.contains("distance") && r["distance"].is_string();
  if (byDist && !paintHeight(params, r, "distance", 0, &dist, err)) return false;
  for (int k = 0; k < 2; ++k) {
    const std::string rk = std::string(key[k]) + "_ref";
    ref[k] = r.contains(rk) && r[rk].is_string();
    if (!paintHeight(params, r, key[k], ref[k] ? 0 : k ? inf : -inf, &off[k], err)) return false;
    if (ref[k] && !paint::refHeights(base, points, r[rk].get<std::string>(), h[k])) {
      if (err) *err = k ? "«До»: выбранного больше нет на модели" : "«От»: выбранного больше нет на модели";
      return false;
    }
  }
  // Without a side both chosen things are painted too, whichever is higher.
  const bool down = byDist ? dist < 0 : ref[0] && ref[1] && h[0][0] + h[0][1] > h[1][0] + h[1][1];
  for (int k = 0; k < 2; ++k) {
    z[k] = off[k];
    if (!ref[k]) continue;
    const std::string side = r.value(std::string(key[k]) + "_side", "");
    z[k] += h[k][side == "top" ? 1 : side == "bottom" ? 0 : (k == 1) != down];
  }
  if (byDist) z[1] = z[0] + dist;
  if ((byDist || ref[0] || ref[1]) && z[1] < z[0]) std::swap(z[0], z[1]);
  // Mesh heights are floats: 1.8 comes back as 1.79999995.
  for (int k = 0; k < 2; ++k)
    if (std::isfinite(z[k])) z[k] = std::round(z[k] * 1e5) / 1e5;
  if (z[1] - z[0] < 1e-4) {
    if (err) *err = ref[0] || ref[1] ? "Начало и конец на одной высоте" : "«до» должно быть больше «от»";
    return false;
  }
  return true;
}
// Operations that place whole copies: their faces keep the names of the source.
bool copiesBodies(const std::string& t) {
  return t.rfind("pattern_", 0) == 0 || t == "mirror_body" || t == "move_body" || t == "split_body";
}
}  // namespace

std::shared_ptr<const paint::Resolved> Document::resolvedPaint(const Scene& base, const std::map<std::string, double>& points) const {
  auto out = std::make_shared<paint::Resolved>();
  for (auto& r : paint_) {
    paint::Rule x;
    try {
      const std::string kind = r.at("kind");
      if (r.contains("color") && r["color"].is_string()) x.rgba = paint::parseColor(r["color"].get<std::string>());
      if (kind == "all") {
        x.kind = paint::Rule::All;
      } else if (kind == "body") {
        x.kind = paint::Rule::Body;
        x.id = std::stoll(r.at("ref").get<std::string>().substr(5));
      } else if (kind == "feature") {
        x.kind = paint::Rule::Feature;
        x.id = r.at("feature").get<int64_t>();
        for (auto& f : features_)
          if (f->id == x.id) x.ownBodies = copiesBodies(f->type);
      } else if (kind == "face") {
        x.kind = paint::Rule::Face;
        if (!paint::parseFaceRef(r.at("ref").get<std::string>(), &x.id, &x.face)) continue;
      } else if (kind == "height") {
        x.kind = paint::Rule::Height;
        double z[2];
        if (!paintSpan(params_, r, base, points, z, nullptr)) continue;
        x.z0 = z[0], x.z1 = z[1];
      } else {
        continue;  // from a newer version: kept in the file, not shown
      }
    } catch (const std::exception&) {
      continue;
    }
    char num[64];
    std::snprintf(num, sizeof num, "|%.6g|%.6g|", x.z0, x.z1);
    out->key += std::to_string((int)x.kind) + ":" + std::to_string(x.id) + (x.ownBodies ? "*" : "") + ":" + x.face + num +
                std::to_string(x.rgba) + ";";
    out->rules.push_back(std::move(x));
  }
  return out;
}

std::shared_ptr<const paint::Resolved> Document::resolvedPaint() {
  std::shared_ptr<const Scene> base;
  std::map<std::string, double> points;
  {
    std::lock_guard<std::mutex> l(sceneMu_);
    base = baseScene_;
    points = paintPoints_;
  }
  return resolvedPaint(*base, points);
}

json Document::paintJson() {
  std::shared_ptr<const Scene> base;
  std::map<std::string, double> points;
  {
    std::lock_guard<std::mutex> l(sceneMu_);
    base = baseScene_;
    points = paintPoints_;
  }
  const auto now = resolvedPaint(*base, points);
  json out = json::array();
  size_t k = 0;  // resolvedPaint skips rules it cannot use, in order
  for (auto& r : paint_) {
    json x = r;
    std::string err;
    bool usable = true;
    if (r.value("kind", "") == "height") {
      double z[2];
      usable = paintSpan(params_, r, *base, points, z, &err);
      if (usable) {
        x["from_value"] = std::isfinite(z[0]) ? json(z[0]) : json(nullptr);
        x["to_value"] = std::isfinite(z[1]) ? json(z[1]) : json(nullptr);
      }
    } else {
      const std::string kind = r.value("kind", "");
      usable = kind == "all" || kind == "body" || kind == "feature" || kind == "face";
    }
    bool hit = false;
    if (usable && k < now->rules.size()) {
      for (auto& b : base->bodies) hit = hit || (b && paint::matchesBody(now->rules[k], *b));
      ++k;
    }
    x["used"] = hit;
    if (!err.empty()) x["error"] = err;
    out.push_back(std::move(x));
  }
  return out;
}

// Replaces a parameter name inside height expressions.
bool Document::replaceInPaint(const std::string& name, const std::string& with) {
  auto word = [](unsigned char c) { return std::isalnum(c) || c == '_' || c >= 0x80; };
  bool changed = false;
  json next = paint_;
  for (auto& r : next)
    for (const char* key : {"from", "to", "distance"}) {
      if (!r.contains(key) || !r[key].is_string()) continue;
      const std::string s = r[key];
      std::string t;
      for (size_t i = 0; i < s.size();) {
        if (s.compare(i, name.size(), name) == 0 && (i == 0 || !word((unsigned char)s[i - 1])) &&
            (i + name.size() == s.size() || !word((unsigned char)s[i + name.size()]))) {
          t += with;
          i += name.size();
          changed = true;
        } else {
          t += s[i++];
        }
      }
      r[key] = t;
    }
  if (changed) {
    touchMeta();
    paint_ = std::move(next);
  }
  return changed;
}

void Document::beginTx(const std::string& label) {
  if (open_) return;  // inside a group
  open_ = Tx{label, {}};
  touchedF_.clear();
  touchedP_.clear();
  touchedMeta_ = false;
}

void Document::touchFeature(int64_t id) {
  if (!open_ || touchedF_.count(id)) return;
  Feature* f = feature(id);
  touchedF_[id] = f ? featureToJson(*f) : json(nullptr);
}
void Document::touchParam(int64_t id) {
  if (!open_ || touchedP_.count(id)) return;
  const Param* p = params_.get(id);
  touchedP_[id] = p ? params_.paramToJson(*p) : json(nullptr);
}
void Document::touchAllParams() {
  for (auto& [id, p] : params_.all()) touchParam(id);
}
void Document::touchMeta() {
  if (!open_ || touchedMeta_) return;
  touchedMeta_ = true;
  metaBefore_ = metaJson();
}

void Document::commitTx() {
  if (!open_ || groupDepth_ > 0) return;
  Tx tx = std::move(*open_);
  open_.reset();
  for (auto& [id, before] : touchedF_) {
    Feature* f = feature(id);
    json after = f ? featureToJson(*f) : json(nullptr);
    if (after != before) tx.changes.push_back({Change::FeatureC, id, before, after});
  }
  // New params created during the tx were not touched: find them.
  for (auto& [id, p] : params_.all())
    if (!touchedP_.count(id) && p.owner != 0 && touchedF_.count(p.owner)) touchedP_[id] = nullptr;
  for (auto& [id, before] : touchedP_) {
    const Param* p = params_.get(id);
    json after = p ? params_.paramToJson(*p) : json(nullptr);
    if (after != before) tx.changes.push_back({Change::ParamC, id, before, after});
  }
  if (touchedMeta_) {
    json after = metaJson();
    if (after != metaBefore_) tx.changes.push_back({Change::MetaC, 0, metaBefore_, after});
  }
  if (tx.changes.empty()) return;
  undo_.push_back(std::move(tx));
  if (undo_.size() > 200) undo_.erase(undo_.begin());
  redo_.clear();
}

void Document::abortTx() {
  if (!open_) return;
  Tx tx;
  tx.label = open_->label;
  for (auto& [id, before] : touchedF_) tx.changes.push_back({Change::FeatureC, id, before, nullptr});
  for (auto& [id, before] : touchedP_) tx.changes.push_back({Change::ParamC, id, before, nullptr});
  if (touchedMeta_) tx.changes.push_back({Change::MetaC, 0, metaBefore_, nullptr});
  open_.reset();
  groupDepth_ = 0;
  applyChanges(tx.changes, true);
}

void Document::applyChanges(const std::vector<Change>& ch, bool useBefore) {
  // Params first (raw), features, meta, then recompile & re-solve.
  for (auto& c : ch) {
    if (c.kind != Change::ParamC) continue;
    const json& v = useBefore ? c.before : c.after;
    if (v.is_null()) params_.erase(c.id);
    else params_.restoreParam(v);
  }
  for (auto& c : ch) {
    if (c.kind != Change::FeatureC) continue;
    const json& v = useBefore ? c.before : c.after;
    auto it = std::find_if(features_.begin(), features_.end(), [&](auto& f) { return f->id == c.id; });
    if (v.is_null()) {
      if (it != features_.end()) features_.erase(it);
    } else {
      auto nf = featureFromJson(v);
      if (it != features_.end()) *it = std::move(nf);
      else features_.push_back(std::move(nf));
    }
  }
  for (auto& c : ch) {
    if (c.kind != Change::MetaC) continue;
    const json& v = useBefore ? c.before : c.after;
    if (!v.is_null()) applyMeta(v);
  }
  params_.recompileAll();
  for (auto& f : features_)
    if (f->sketch) f->sketch->solve();
}

Status Document::undo() {
  if (session_) return Status::Err(BS_ERR_BUSY, "Открыт скетч: используйте отмену скетча");
  if (undo_.empty()) return Status::Err(BS_ERR_STATE, "Нечего отменять");
  Tx tx = std::move(undo_.back());
  undo_.pop_back();
  applyChanges(tx.changes, true);
  redo_.push_back(std::move(tx));
  edited();
  return Status::Ok();
}

Status Document::redo() {
  if (session_) return Status::Err(BS_ERR_BUSY, "Открыт скетч: используйте повтор скетча");
  if (redo_.empty()) return Status::Err(BS_ERR_STATE, "Нечего повторять");
  Tx tx = std::move(redo_.back());
  redo_.pop_back();
  applyChanges(tx.changes, false);
  undo_.push_back(std::move(tx));
  edited();
  return Status::Ok();
}

json Document::undoStateJson() const {
  return {{"can_undo", !undo_.empty() && !session_},
          {"can_redo", !redo_.empty() && !session_},
          {"undo_label", undo_.empty() ? json(nullptr) : json(undo_.back().label)},
          {"redo_label", redo_.empty() ? json(nullptr) : json(redo_.back().label)}};
}

json Document::historyJson(size_t limit) const {
  auto kindName = [](Change::Kind k) { return k == Change::FeatureC ? "f" : k == Change::ParamC ? "p" : "m"; };
  auto stack = [&](const std::vector<Tx>& v) {
    json a = json::array();
    size_t from = v.size() > limit ? v.size() - limit : 0;
    for (size_t i = from; i < v.size(); ++i) {
      json ch = json::array();
      for (auto& c : v[i].changes)
        ch.push_back({{"k", kindName(c.kind)}, {"id", c.id}, {"before", c.before}, {"after", c.after}});
      a.push_back({{"label", v[i].label}, {"changes", ch}});
    }
    return a;
  };
  return {{"version", 1}, {"undo", stack(undo_)}, {"redo", stack(redo_)}};
}

Status Document::restoreHistory(const json& j) {
  try {
    if (j.value("version", 0) != 1) return Status::Err(BS_ERR_FORMAT, "Неизвестная версия истории");
    auto stack = [](const json& a, std::vector<Tx>* out) {
      out->clear();
      for (auto& t : a) {
        Tx tx;
        tx.label = t.value("label", "");
        for (auto& c : t.at("changes")) {
          std::string k = c.at("k");
          Change::Kind kind = k == "f" ? Change::FeatureC : k == "p" ? Change::ParamC : Change::MetaC;
          tx.changes.push_back({kind, c.at("id").get<int64_t>(), c.at("before"), c.at("after")});
        }
        out->push_back(std::move(tx));
      }
    };
    std::vector<Tx> u, r;
    stack(j.at("undo"), &u);
    stack(j.at("redo"), &r);
    undo_ = std::move(u);
    redo_ = std::move(r);
  } catch (const std::exception& ex) {
    return Status::Err(BS_ERR_FORMAT, std::string("Повреждённая история: ") + ex.what());
  }
  // New ids must not collide with ids that redo/undo could bring back.
  std::function<void(const json&)> scan = [&](const json& v) {
    if (v.is_object()) {
      for (auto it = v.begin(); it != v.end(); ++it) {
        if ((it.key() == "id") && it->is_number_integer()) nextId_ = std::max<int64_t>(nextId_, it->get<int64_t>() + 1);
        scan(*it);
      }
    } else if (v.is_array()) {
      for (auto& x : v) scan(x);
    }
  };
  for (auto* st : {&undo_, &redo_})
    for (auto& tx : *st)
      for (auto& c : tx.changes) {
        nextId_ = std::max<int64_t>(nextId_, c.id + 1);
        scan(c.before);
        scan(c.after);
      }
  return Status::Ok();
}

Status Document::beginGroup(const std::string& label) {
  if (groupDepth_ == 0) beginTx(label);
  ++groupDepth_;
  return Status::Ok();
}
Status Document::endGroup() {
  if (groupDepth_ == 0) return Status::Err(BS_ERR_STATE, "Группа не открыта");
  if (--groupDepth_ == 0) commitTx();
  return Status::Ok();
}

// ------------------------------------------------------------------ features: json

json Document::featureToJson(const Feature& f) const {
  json j = {{"id", f.id}, {"type", f.type}, {"name", f.name}, {"suppressed", f.suppressed}, {"visible", f.visible},
            {"schema", f.schema}, {"params", f.params}};
  if (f.sketch) j["sketch"] = f.sketch->toJson();
  if (f.refHints.is_object() && !f.refHints.empty()) j["ref_hints"] = f.refHints;
  return j;
}

std::unique_ptr<Feature> Document::featureFromJson(const json& j) {
  auto f = std::make_unique<Feature>();
  f->id = j.at("id").get<int64_t>();
  f->type = j.at("type").get<std::string>();
  f->name = j.value("name", "");
  f->suppressed = j.value("suppressed", false);
  f->visible = j.value("visible", true);
  f->schema = j.value("schema", 1);
  f->params = j.value("params", json::object());
  if (j.contains("ref_hints") && j["ref_hints"].is_object()) f->refHints = j["ref_hints"];
  if (f->type == "sketch") {
    f->sketch = std::make_unique<sk::Sketch>(&params_, f->id, [this] { return allocId(); });
    if (j.contains("sketch")) f->sketch->fromJson(j["sketch"]);
  }
  return f;
}

std::string Document::uniqueFeatureName(const std::string& type) const {
  std::string base = typeTitle(type);
  for (int n = 1;; ++n) {
    std::string cand = base + std::to_string(n);
    bool used = false;
    for (auto& f : features_)
      if (f->name == cand) used = true;
    if (!used) return cand;
  }
}

Status Document::bindParams(Feature& f, const json& in, bool update) {
  if (!in.is_null() && !in.is_object()) return Status::Err(BS_ERR_INVALID_ARG, "Параметры операции должны быть объектом JSON");
  json merged = update ? f.params : defaultsFor(f.type);
  if (merged.is_null()) merged = json::object();
  // Shallow merge of top-level keys (nested objects such as "thin" are replaced whole).
  json pending = json::object();  // pointer -> new expression text
  auto fieldsIt = exprFields().find(f.type);
  static const std::map<std::string, int32_t> none;
  const auto& fields = fieldsIt == exprFields().end() ? none : fieldsIt->second;
  if (in.is_object())
    for (auto& [k, v] : in.items()) merged[k] = v;
  // Walk expression fields.
  for (auto& [ptrStr, dim] : fields) {
    json::json_pointer ptr(ptrStr);
    if (!merged.contains(ptr)) continue;
    json& v = merged[ptr];
    if (v.is_object() && v.contains("param") && v.size() == 1) continue;  // already bound
    std::string text;
    if (v.is_string()) text = v.get<std::string>();
    else if (isNumber(v)) text = literalQuantity(v.get<double>(), dim, params_.units());
    else if (v.is_object() && v.contains("expr")) text = v["expr"].get<std::string>();
    else if (v.is_null()) continue;
    else return Status::Err(BS_ERR_INVALID_ARG, "Поле " + ptrStr.substr(1) + ": ожидается выражение");
    // Existing param at this pointer in the old params?
    int64_t existing = 0;
    if (f.params.contains(ptr) && f.params[ptr].is_object() && f.params[ptr].contains("param"))
      existing = f.params[ptr]["param"].get<int64_t>();
    if (existing && params_.get(existing)) {
      touchParam(existing);
      Status s = params_.setExpr(existing, text);
      if (!s.ok()) {
        s.message = ptrStr.substr(1) + ": " + s.message;
        return s;
      }
      v = json{{"param", existing}};
    } else {
      int64_t pid = 0;
      Status s = params_.add("", text, "", ParamKind::Feature, f.id, dim, &pid);
      if (!s.ok()) {
        s.message = ptrStr.substr(1) + ": " + s.message;
        return s;
      }
      touchedP_[pid] = nullptr;
      v = json{{"param", pid}};
    }
  }
  f.params = merged;
  return Status::Ok();
}

json Document::expandParams(const Feature& f) const {
  json out = f.params;
  auto fieldsIt = exprFields().find(f.type);
  if (fieldsIt == exprFields().end()) return out;
  for (auto& [ptrStr, dim] : fieldsIt->second) {
    json::json_pointer ptr(ptrStr);
    if (!out.contains(ptr) || !out[ptr].is_object() || !out[ptr].contains("param")) continue;
    int64_t pid = out[ptr]["param"].get<int64_t>();
    const Param* p = params_.get(pid);
    if (!p) continue;
    out[ptr] = {{"param", pid},
                {"name", p->name},
                {"expr", p->expr.source()},
                {"value", p->ok ? json(p->value.v) : json(nullptr)},
                {"display", p->ok ? formatQuantity(p->value.v, dim, params_.units()) : "?"},
                {"formula", !p->expr.isLiteral()},
                {"error", p->ok ? json(nullptr) : json(p->error.message)}};
  }
  return out;
}

std::set<int64_t> Document::featureDeps(const Feature& f) const {
  std::set<int64_t> deps;
  static const std::regex re("(?:sketch|feature|face|edge|body|vertex):(\\d+)");
  std::function<void(const json&)> walk = [&](const json& j) {
    if (j.is_string()) {
      const std::string& s = j.get_ref<const std::string&>();
      for (std::sregex_iterator it(s.begin(), s.end(), re), end; it != end; ++it)
        deps.insert(bodyOwnerFeature(std::stoll((*it)[1].str())));
    } else if (j.is_array() || j.is_object()) {
      for (auto& v : j) walk(v);
    }
  };
  walk(f.params);
  if (f.params.contains("sketch") && f.params["sketch"].is_number_integer()) deps.insert(f.params["sketch"].get<int64_t>());
  deps.erase(f.id);
  return deps;
}

// ------------------------------------------------------------------ features: edits

#define BS_RO_CHECK() \
  if (readOnly_) return Status::Err(BS_ERR_READ_ONLY, "Документ открыт только для чтения")

Status Document::addFeature(const std::string& type, const json& in, int64_t* outId) {
  BS_RO_CHECK();
  if (defaultsFor(type).is_null()) return Status::Err(BS_ERR_INVALID_ARG, "Неизвестный тип операции '" + type + "'");
  beginTx(typeTitle(type));
  touchMeta();
  auto f = std::make_unique<Feature>();
  f->id = allocId();
  f->type = type;
  if (type == "shadow_cut") f->schema = 2;  // see fromJson
  f->name = uniqueFeatureName(type);
  if (in.is_object() && in.contains("name") && in["name"].is_string()) f->name = in["name"].get<std::string>();
  touchedF_[f->id] = nullptr;
  int32_t pos = rollback_ < 0 ? (int32_t)features_.size() : rollback_ + 1;
  Feature* raw = f.get();
  features_.insert(features_.begin() + pos, std::move(f));
  if (rollback_ >= 0) rollback_ = pos;
  json p = in;
  if (p.is_object()) p.erase("name");
  Status s = bindParams(*raw, p, false);
  if (s.ok()) {
    // References must point backwards.
    for (int64_t d : featureDeps(*raw)) {
      int32_t di = indexOf(d);
      if (di < 0 || di >= pos) {
        s = Status::Err(BS_ERR_FORWARD_REF, "Ссылка на операцию, которой нет раньше в истории");
        break;
      }
    }
  }
  if (!s.ok()) {
    abortTx();
    return s;
  }
  if (type == "sketch") raw->sketch = std::make_unique<sk::Sketch>(&params_, raw->id, [this] { return allocId(); });
  commitTx();
  edited();
  if (outId) *outId = raw->id;
  return Status::Ok();
}

Status Document::updateFeature(int64_t id, const json& in) {
  BS_RO_CHECK();
  Feature* f = feature(id);
  if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  if (session_ && session_->featureId == id) return Status::Err(BS_ERR_BUSY, "Скетч открыт для редактирования");
  auto before = paramValues();
  beginTx(f->name);
  touchFeature(id);
  Status s = bindParams(*f, in, true);
  if (s.ok()) {
    int32_t pos = indexOf(id);
    for (int64_t d : featureDeps(*f)) {
      int32_t di = indexOf(d);
      if (di < 0 || di >= pos) {
        s = Status::Err(BS_ERR_FORWARD_REF, "Ссылка на операцию, которой нет раньше в истории");
        break;
      }
    }
  }
  if (!s.ok()) {
    abortTx();
    return s;
  }
  resolveSketchesAfterParamChange(before);
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::deleteFeature(int64_t id) {
  BS_RO_CHECK();
  int32_t idx = indexOf(id);
  if (idx < 0) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  if (session_ && session_->featureId == id) return Status::Err(BS_ERR_BUSY, "Скетч открыт для редактирования");
  auto before = paramValues();
  beginTx("Удалить " + features_[idx]->name);
  touchMeta();
  touchFeature(id);
  touchAllParams();
  params_.removeOwnedBy(id);
  features_.erase(features_.begin() + idx);
  if (rollback_ >= idx) rollback_ = std::max(-1, rollback_ - 1);
  resolveSketchesAfterParamChange(before);
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::renameFeature(int64_t id, const std::string& name) {
  BS_RO_CHECK();
  Feature* f = feature(id);
  if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  if (name.empty()) return Status::Err(BS_ERR_NAME_TAKEN, "Пустое имя");
  beginTx("Переименовать");
  touchFeature(id);
  f->name = name;
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::suppressFeature(int64_t id, bool sup) {
  BS_RO_CHECK();
  Feature* f = feature(id);
  if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  beginTx(sup ? "Подавить" : "Включить");
  touchFeature(id);
  f->suppressed = sup;
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::setFeatureVisible(int64_t id, bool vis) {
  BS_RO_CHECK();
  Feature* f = feature(id);
  if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  if (f->visible == vis) return Status::Ok();
  beginTx(vis ? "Показать" : "Скрыть");
  touchFeature(id);
  f->visible = vis;
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::moveFeature(int64_t id, int32_t newIndex) {
  BS_RO_CHECK();
  int32_t idx = indexOf(id);
  if (idx < 0) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  if (newIndex < 0 || newIndex >= (int32_t)features_.size()) return Status::Err(BS_ERR_INVALID_ARG, "Индекс вне таймлайна");
  if (newIndex == idx) return Status::Ok();
  json meta = metaJson();
  auto f = std::move(features_[idx]);
  features_.erase(features_.begin() + idx);
  features_.insert(features_.begin() + newIndex, std::move(f));
  // Validate.
  Status s;
  for (size_t i = 0; i < features_.size() && s.ok(); ++i) {
    for (int64_t d : featureDeps(*features_[i])) {
      int32_t di = indexOf(d);
      if (di >= (int32_t)i) {
        s = Status::Err(BS_ERR_DEPENDENCY, "'" + features_[i]->name + "' ссылается на '" + features_[di]->name + "'");
        s.items.push_back({{"feature", features_[di]->id}, {"name", features_[di]->name}});
        s.items.push_back({{"feature", features_[i]->id}, {"name", features_[i]->name}});
        break;
      }
    }
  }
  if (s.ok()) {
    Status ps = params_.validateOrder();
    if (!ps.ok()) {
      s = ps;
      s.code = BS_ERR_DEPENDENCY;
    }
  }
  if (!s.ok()) {
    applyMeta(meta);
    return s;
  }
  json after = metaJson();
  // Record as one undo step (meta only).
  Tx tx{"Переместить", {{Change::MetaC, 0, meta, after}}};
  if (open_) {
    if (!touchedMeta_) {
      touchedMeta_ = true;
      metaBefore_ = meta;
    }
  } else {
    undo_.push_back(std::move(tx));
    redo_.clear();
  }
  edited();
  return Status::Ok();
}

Status Document::moveRange(int64_t id, int32_t* mn, int32_t* mx) {
  int32_t idx = indexOf(id);
  if (idx < 0) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  Feature* f = features_[idx].get();
  int32_t lo = 0, hi = (int32_t)features_.size() - 1;
  // Must stay after everything it references, before everything that references it.
  for (int64_t d : featureDeps(*f)) lo = std::max(lo, indexOf(d) + 1);
  for (auto& p : params_.all()) {
    if (p.second.owner != id) continue;
    for (int64_t r : p.second.expr.references()) {
      const Param* rp = params_.get(r);
      if (rp && rp->owner && rp->owner != id) lo = std::max(lo, indexOf(rp->owner) + 1);
    }
  }
  for (size_t i = 0; i < features_.size(); ++i) {
    if ((int32_t)i == idx) continue;
    auto deps = featureDeps(*features_[i]);
    bool uses = deps.count(id) > 0;
    if (!uses)
      for (auto& p : params_.all()) {
        if (p.second.owner != features_[i]->id) continue;
        for (int64_t r : p.second.expr.references()) {
          const Param* rp = params_.get(r);
          if (rp && rp->owner == id) uses = true;
        }
      }
    if (uses) hi = std::min(hi, (int32_t)i - ((int32_t)i > idx ? 1 : 0));
  }
  *mn = std::min(lo, idx);
  *mx = std::max(hi, idx);
  return Status::Ok();
}

Status Document::setRollback(int32_t index) {
  if (index < -1 || index >= (int32_t)features_.size()) return Status::Err(BS_ERR_INVALID_ARG, "Индекс вне таймлайна");
  rollback_ = index == (int32_t)features_.size() - 1 ? -1 : index;
  edited();
  return Status::Ok();
}

namespace {
int brokenCount(const json& refs) {
  int n = 0;
  if (refs.is_array())
    for (auto& r : refs) n += r.value("state", "") == "broken";
  return n;
}
}  // namespace

json Document::timelineJson() const {
  json arr = json::array();
  for (size_t i = 0; i < features_.size(); ++i) {
    auto& f = features_[i];
    arr.push_back({{"id", f->id},
                   {"type", f->type},
                   {"name", f->name},
                   {"index", i},
                   {"suppressed", f->suppressed},
              {"visible", f->visible},
                   {"visible", f->visible},
                   {"status", f->status},
                   {"message", f->message.empty() ? json(nullptr) : json(f->message)},
                   {"schema", f->schema},
                   {"bodies", f->bodies},
                   {"refs_broken", brokenCount(f->refs)},
                   {"projections_broken", f->sketch ? f->sketch->brokenProjections() : 0}});
  }
  return {{"revision", revision_}, {"computed_revision", computedRev_}, {"rollback", rollback_}, {"features", arr}};
}

Status Document::featureRefs(int64_t id, json* out) const {
  for (auto& f : features_)
    if (f->id == id) {
      *out = f->refs.is_array() ? f->refs : json::array();
      return Status::Ok();
    }
  return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
}

Status Document::replaceRef(int64_t id, const std::string& oldRef, const std::string& newRef, int32_t* count) {
  BS_RO_CHECK();
  if (oldRef.empty() || oldRef == newRef) return Status::Err(BS_ERR_INVALID_ARG, "Пустая или та же самая ссылка");
  std::vector<Feature*> targets;
  if (id) {
    Feature* f = feature(id);
    if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
    targets.push_back(f);
  } else {
    for (auto& f : features_) targets.push_back(f.get());
  }
  for (Feature* f : targets)
    if (session_ && session_->featureId == f->id && f->type == "sketch")
      return Status::Err(BS_ERR_BUSY, "Скетч открыт для редактирования");
  // Replace (or drop from lists) every occurrence; returns how many.
  std::function<int(json&)> rep = [&](json& j) -> int {
    int n = 0;
    if (j.is_array()) {
      for (size_t i = 0; i < j.size();) {
        if (j[i].is_string() && j[i].get_ref<const std::string&>() == oldRef) {
          ++n;
          if (newRef.empty()) {
            j.erase(i);
            continue;
          }
          bool dup = false;  // a list already holding the new ref keeps one copy
          for (auto& x : j) dup |= x.is_string() && x.get_ref<const std::string&>() == newRef;
          if (dup) {
            j.erase(i);
            continue;
          }
          j[i] = newRef;
        } else {
          n += rep(j[i]);
        }
        ++i;
      }
    } else if (j.is_object()) {
      for (auto& [k, v] : j.items()) {
        if (v.is_string() && v.get_ref<const std::string&>() == oldRef) {
          v = newRef;
          ++n;
        } else {
          n += rep(v);
        }
      }
    }
    return n;
  };
  int total = 0;
  beginTx("Заменить ссылку");
  for (Feature* f : targets) {
    json p = f->params;
    int n = rep(p);
    if (!n) continue;
    touchFeature(f->id);
    f->params = std::move(p);
    if (f->refHints.is_object() && f->refHints.contains(oldRef)) {
      if (!newRef.empty() && !f->refHints.contains(newRef)) f->refHints[newRef] = f->refHints[oldRef];
      f->refHints.erase(oldRef);
    }
    int32_t pos = indexOf(f->id);
    for (int64_t d : featureDeps(*f)) {
      int32_t di = indexOf(d);
      if (di < 0 || di >= pos) {
        abortTx();
        return Status::Err(BS_ERR_FORWARD_REF, "Ссылка на операцию, которой нет раньше в истории");
      }
    }
    total += n;
  }
  if (count) *count = total;
  if (!total) {
    abortTx();
    return Status::Ok();
  }
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::featureJson(int64_t id, json* out) const {
  for (auto& f : features_)
    if (f->id == id) {
      *out = {{"id", f->id},
              {"type", f->type},
              {"name", f->name},
              {"suppressed", f->suppressed},
              {"visible", f->visible},
              {"status", f->status},
              {"message", f->message.empty() ? json(nullptr) : json(f->message)},
              {"schema", f->schema},
              {"index", indexOf(id)},
              {"refs", f->refs},
              {"params", expandParams(*f)}};
      return Status::Ok();
    }
  return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
}

// ------------------------------------------------------------------ params

std::map<int64_t, double> Document::paramValues() const {
  std::map<int64_t, double> m;
  for (auto& [id, p] : params_.all()) m[id] = p.ok ? p.value.v : NAN;
  return m;
}

void Document::resolveSketchesAfterParamChange(const std::map<int64_t, double>& before) {
  std::set<int64_t> owners;
  for (auto& [id, p] : params_.all()) {
    auto it = before.find(id);
    double now = p.ok ? p.value.v : NAN;
    if (it == before.end() || !(it->second == now || (std::isnan(it->second) && std::isnan(now)))) owners.insert(p.owner);
  }
  for (auto& f : features_)
    if (f->sketch && (owners.count(f->id) || (!owners.empty() && f->sketch->hasPatternFunctions()))) f->sketch->onParamsChanged();
}

Status Document::paramAdd(const std::string& name, const std::string& expr, const std::string& comment, int64_t* out) {
  BS_RO_CHECK();
  beginTx("Параметр " + name);
  int64_t id = 0;
  Status s = params_.add(name, expr, comment, ParamKind::User, 0, kDimAny, &id);
  if (!s.ok()) {
    abortTx();
    return s;
  }
  touchedP_[id] = nullptr;
  commitTx();
  edited();
  if (out) *out = id;
  return Status::Ok();
}

Status Document::paramSetExpr(int64_t id, const std::string& expr) {
  BS_RO_CHECK();
  const Param* p = params_.get(id);
  if (!p) return Status::Err(BS_ERR_NOT_FOUND, "Параметр не найден");
  auto before = paramValues();
  beginTx(p->name + " = " + expr);
  touchParam(id);
  Status s = params_.setExpr(id, expr);
  if (!s.ok()) {
    abortTx();
    return s;
  }
  resolveSketchesAfterParamChange(before);
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::paramRename(int64_t id, const std::string& name) {
  BS_RO_CHECK();
  if (!params_.get(id)) return Status::Err(BS_ERR_NOT_FOUND, "Параметр не найден");
  beginTx("Переименовать параметр");
  touchParam(id);
  for (int64_t u : params_.directUsers(id)) touchParam(u);
  const std::string old = params_.get(id)->name;
  Status s = params_.rename(id, name);
  if (!s.ok()) {
    abortTx();
    return s;
  }
  replaceInPaint(old, name);
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::paramSetComment(int64_t id, const std::string& c) {
  BS_RO_CHECK();
  beginTx("Комментарий");
  touchParam(id);
  Status s = params_.setComment(id, c);
  if (!s.ok()) {
    abortTx();
    return s;
  }
  commitTx();
  edited();
  return Status::Ok();
}

Status Document::paramDelete(int64_t id, bool force) {
  BS_RO_CHECK();
  const Param* p = params_.get(id);
  if (!p) return Status::Err(BS_ERR_NOT_FOUND, "Параметр не найден");
  if (p->owner != 0) return Status::Err(BS_ERR_STATE, "Размер удаляется вместе со своим ограничением или операцией");
  auto before = paramValues();
  beginTx("Удалить параметр");
  touchParam(id);
  for (int64_t u : params_.directUsers(id)) touchParam(u);
  const std::string gone = p->name;
  const std::string value =
      p->ok ? "(" + literalQuantity(p->value.v, std::max(0, kindOfDim(p->value.dim)), params_.units()) + ")" : "";
  Status s = params_.remove(id, force);
  if (!s.ok()) {
    abortTx();
    // Enrich usages with feature names.
    for (auto& it : s.items)
      if (it.contains("feature"))
        if (Feature* f = feature(it["feature"].get<int64_t>())) it["feature_name"] = f->name;
    return s;
  }
  if (!value.empty()) replaceInPaint(gone, value);  // painted heights stay where they were
  resolveSketchesAfterParamChange(before);
  commitTx();
  edited();
  return Status::Ok();
}

json Document::paramsJson() const {
  json arr = json::array();
  for (auto& [id, p] : params_.all()) {
    int32_t dk = p.ok ? kindOfDim(p.value.dim) : p.expectedDim;
    arr.push_back({{"id", id},
                   {"name", p.name},
                   {"kind", paramKindName(p.kind)},
                   {"expr", p.expr.source()},
                   {"value", p.ok ? json(p.value.v) : json(nullptr)},
                   {"dim", dk < 0 ? 0 : dk},
                   {"display", p.ok ? formatQuantity(p.value.v, dk, params_.units()) : "?"},
                   {"comment", p.comment},
                   {"owner", p.owner},
                   {"formula", !p.expr.isLiteral()},
                   {"used", !params_.directUsers(id).empty()},
                   {"error", p.ok ? json(nullptr) : json(p.error.message)}});
  }
  return arr;
}

json Document::paramUsages(int64_t id) const {
  json arr = json::array();
  for (int64_t u : params_.directUsers(id)) {
    const Param* up = params_.get(u);
    json it = {{"param", u}, {"name", up->name}};
    if (up->owner) {
      it["feature"] = up->owner;
      for (auto& f : features_)
        if (f->id == up->owner) it["feature_name"] = f->name;
    }
    arr.push_back(it);
  }
  return arr;
}

// ------------------------------------------------------------------ sketch sessions

Status Document::openSketch(int64_t fid, SketchSession** out) {
  BS_RO_CHECK();
  if (session_) return Status::Err(BS_ERR_BUSY, "Другой скетч уже открыт");
  Feature* f = feature(fid);
  if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  if (!f->sketch) return Status::Err(BS_ERR_INVALID_ARG, "Операция не является скетчем");
  if (groupDepth_ > 0) return Status::Err(BS_ERR_STATE, "Нельзя открыть скетч внутри группы правок");
  session_ = std::make_unique<SketchSession>();
  session_->doc = this;
  session_->featureId = fid;
  session_->featureBefore = featureToJson(*f);
  for (auto& [id, p] : params_.all()) session_->paramsBefore[id] = params_.paramToJson(p);
  f->sketch->clearUndo();
  f->sketch->solve();
  *out = session_.get();
  edited();
  return Status::Ok();
}

Status Document::closeSketch(SketchSession* s, bool commit) {
  if (!session_ || s != session_.get()) return Status::Err(BS_ERR_INVALID_ARG, "Сессия скетча не найдена");
  Feature* f = feature(s->featureId);
  if (f && f->sketch && f->sketch->dragging()) f->sketch->dragEnd(commit);
  std::vector<Change> ch;
  if (f) {
    json after = featureToJson(*f);
    if (after != s->featureBefore) ch.push_back({Change::FeatureC, f->id, s->featureBefore, after});
  }
  std::set<int64_t> ids;
  for (auto& [id, j] : s->paramsBefore) ids.insert(id);
  for (auto& [id, p] : params_.all()) ids.insert(id);
  for (int64_t id : ids) {
    auto it = s->paramsBefore.find(id);
    json before = it == s->paramsBefore.end() ? json(nullptr) : it->second;
    const Param* p = params_.get(id);
    json after = p ? params_.paramToJson(*p) : json(nullptr);
    if (before != after) ch.push_back({Change::ParamC, id, before, after});
  }
  std::string name = f ? f->name : "Скетч";
  int64_t fid = s->featureId;
  session_.reset();
  if (commit) {
    if (!ch.empty()) {
      undo_.push_back({name, ch});
      if (undo_.size() > 200) undo_.erase(undo_.begin());
      redo_.clear();
    }
  } else if (!ch.empty()) {
    applyChanges(ch, true);
  }
  // applyChanges may have replaced the feature object: look it up again.
  if (Feature* nf = feature(fid); nf && nf->sketch) nf->sketch->clearUndo();
  edited();
  return Status::Ok();
}

void Document::sessionEdited() {
  ++revision_;
  dirty_ = true;
  requestRecompute();
}

Status Document::sketchCommitted(int64_t fid, std::unique_ptr<sk::Sketch>* out) {
  Feature* f = feature(fid);
  if (!f) return Status::Err(BS_ERR_NOT_FOUND, "Операция не найдена");
  if (!f->sketch) return Status::Err(BS_ERR_INVALID_ARG, "Операция не является скетчем");
  // Copy shares the param table read-only: the copy never edits params.
  auto copy = std::make_unique<sk::Sketch>(&params_, fid, [this] { return allocId(); });
  if (session_ && session_->featureId == fid) copy->fromJson(session_->featureBefore["sketch"]);
  else copy->fromJson(f->sketch->toJson());
  // Values/flags: take the live sketch's info for non-open sketches, re-solve otherwise.
  *out = std::move(copy);
  return Status::Ok();
}

// ------------------------------------------------------------------ planes

bool Document::resolvePlane(const std::string& ref, int32_t beforeIndex, Frame* out, std::string* err) const {
  Frame f;
  if (ref == "origin/xy") {
    *out = f;
    return true;
  }
  if (ref == "origin/xz") {
    f.x[0] = 1; f.x[1] = 0; f.x[2] = 0;
    f.y[0] = 0; f.y[1] = 0; f.y[2] = 1;
    f.n[0] = 0; f.n[1] = -1; f.n[2] = 0;
    *out = f;
    return true;
  }
  if (ref == "origin/yz") {
    f.x[0] = 0; f.x[1] = 1; f.x[2] = 0;
    f.y[0] = 0; f.y[1] = 0; f.y[2] = 1;
    f.n[0] = 1; f.n[1] = 0; f.n[2] = 0;
    *out = f;
    return true;
  }
  static const std::regex re("feature:(\\d+)");
  std::smatch m;
  if (std::regex_match(ref, m, re)) {
    int64_t id = std::stoll(m[1].str());
    for (int32_t i = 0; i < (int32_t)features_.size() && i < beforeIndex; ++i) {
      auto& ft = features_[i];
      if (ft->id != id) continue;
      if (ft->type != "plane") break;
      if (ft->suppressed || (rollback_ >= 0 && i > rollback_) || !planeFrame(*ft, i, out, err)) {
        if (err) *err = "Опорная плоскость '" + ft->name + "' недоступна: " + *err;
        return false;
      }
      return true;
    }
    if (err) *err = "Опорная плоскость не найдена";
    return false;
  }
  if (isSubRef(ref, "face")) {  // from the last published bodies
    auto bodies = const_cast<Document*>(this)->shapes();
    geom::Kernel* K = occt::kernel();
    if (!K || !bodies) {
      if (err) *err = "Грань ещё не вычислена";
      return false;
    }
    std::lock_guard<std::mutex> kl(occt::kernelMutex());
    int64_t b;
    int fi;
    std::string e;
    if (!resolveSubRef(K, *bodies, ref, "face", &b, &fi, &e) || !K->facePlane(bodies->at(b), fi, out)) {
      if (err) *err = e.empty() ? "Грань не найдена или не плоская" : e;
      return false;
    }
    return true;
  }
  if (err) *err = "Неизвестная опорная плоскость";
  return false;
}

bool Document::sketchFrame(int64_t fid, Frame* out, std::string* err) const {
  int32_t i = indexOf(fid);
  if (i < 0 || !features_[i]->sketch) {
    if (err) *err = "Скетч не найден";
    return false;
  }
  const Feature& f = *features_[i];
  std::string ref = f.params.value("plane", "origin/xy");
  if (f.frameOk) {
    *out = f.frame;
    return true;
  }
  // Not computed yet (just added / plane changed): a face plane is taken
  // from the last published bodies right away.
  if (isSubRef(ref, "face")) {
    auto bodies = const_cast<Document*>(this)->shapes();
    geom::Kernel* K = occt::kernel();
    if (!K) {
      if (err) *err = "Скетч на грани требует 3D-модуль";
      return false;
    }
    std::lock_guard<std::mutex> kl(occt::kernelMutex());
    int64_t b;
    int fi;
    std::string e;
    if (!resolveSubRef(K, *bodies, ref, "face", &b, &fi, &e) || !K->facePlane(bodies->at(b), fi, out)) {
      if (err) *err = e.empty() ? "Грань не найдена или не плоская" : e;
      return false;
    }
    return true;
  }
  return resolvePlane(ref, i, out, err);
}

// ------------------------------------------------------------------ jobs

namespace {
std::mutex gJobsMu;
std::map<int64_t, std::weak_ptr<Job>> gJobs;
std::atomic<int64_t> gNextJob{1};
}  // namespace

int64_t Document::startJob(std::function<int32_t(Job&, const std::function<bool(double)>&)> fn) {
  auto job = std::make_shared<Job>();
  job->id = gNextJob++;
  {
    std::lock_guard<std::mutex> l(gJobsMu);
    gJobs[job->id] = job;
  }
  std::lock_guard<std::mutex> l(jobsMu_);
  jobs_.push_back(job);
  jobThreads_.emplace_back([this, job, fn = std::move(fn)] {
    int64_t last = -1;
    auto progress = [&](double x) {
      int64_t pm = (int64_t)std::clamp(x * 1000.0, 0.0, 1000.0);
      if (pm != last) {
        last = pm;
        post(BS_EV_JOB_PROGRESS, job->id, pm);
        flushEvents();
      }
      return !job->cancel.load();
    };
    int32_t st;
    try {
      st = fn(*job, progress);
    } catch (...) {
      st = BS_ERR_INTERNAL;
    }
    if (job->cancel.load() && st != BS_OK) st = BS_ERR_CANCELLED;
    {
      std::lock_guard<std::mutex> l2(gJobsMu);
      gJobs.erase(job->id);
    }
    post(BS_EV_JOB_DONE, job->id, st);
    flushEvents();
  });
  return job->id;
}

bool Document::cancelJob(int64_t id) {
  std::lock_guard<std::mutex> l(gJobsMu);
  auto it = gJobs.find(id);
  if (it == gJobs.end()) return false;
  if (auto j = it->second.lock()) j->cancel = true;
  return true;
}

bool Document::planeFrame(const Feature& f, int32_t index, Frame* out, std::string* err) const {
  std::string mode = f.params.value("mode", "offset");
  json refs = f.params.value("refs", json::array());
  std::string e = "Плоскость ещё не вычислена";
  Frame base;
  if (mode == "offset" && refs.size() == 1 && refs[0].is_string() && resolvePlane(refs[0].get<std::string>(), index, &base, &e)) {
    double off = 0;
    if (f.params.contains("offset") && f.params["offset"].is_object()) {
      auto v = params_.value(f.params["offset"]["param"].get<int64_t>());
      if (!v) {
        if (err) *err = "Ошибка в значении смещения";
        return false;
      }
      off = *v;
    }
    *out = base;
    for (int k = 0; k < 3; ++k) out->o[k] += off * base.n[k];
    return true;
  }
  // Other modes and face-based planes: the frame from the last recompute.
  if (f.frameOk) {
    *out = f.frame;
    return true;
  }
  if (err) *err = e;
  return false;
}

// ------------------------------------------------------------------ recompute

std::shared_ptr<const Scene> Document::scene() {
  std::lock_guard<std::mutex> l(sceneMu_);
  return scene_;
}

std::set<int64_t> Document::glowingBodies() {
  std::lock_guard<std::mutex> l(sceneMu_);
  std::set<int64_t> r;
  for (auto& x : baseScene_->lights)
    if (x->body) r.insert(x->body);
  return r;
}

void Document::requestRecompute() {
  {
    std::lock_guard<std::mutex> l(wmu_);
    wDirty_ = true;
  }
  wcv_.notify_one();
}

void Document::workerLoop() {
  for (;;) {
    bool re;
    {
      std::unique_lock<std::mutex> l(wmu_);
      wcv_.wait(l, [this] { return wDirty_ || pendingPreview_ || wStop_; });
      if (wStop_) return;
      re = wDirty_;
      wDirty_ = false;
    }
    if (re) {
      recompute();
      flushEvents();
    }
    runPreview();
    flushEvents();
  }
}

// ------------------------------------------------------------------ persistence

json Document::toJson() const {
  json feats = json::array();
  for (auto& f : features_) feats.push_back(featureToJson(*f));
  json out = {{"format", "bluesketch"},
          {"format_version", kFormatVersion},
          {"name", name_},
          {"units", lengthUnitName(params_.units())},
          {"next_id", nextId_},
          {"rollback", rollback_},
          {"params", params_.toJson()},
          {"features", feats}};
  if (!paint_.empty()) out["paint"] = paint_;
  return out;
}

Status Document::fromJson(const json& j) {
  bool migrated = false;
  try {
    if (j.value("format", "") != "bluesketch") return Status::Err(BS_ERR_FORMAT, "Это не документ BlueSketch");
    name_ = j.value("name", "Без названия");
    if (auto u = parseLengthUnit(j.value("units", "mm"))) params_.setUnits(*u);
    nextId_ = j.value("next_id", (int64_t)1);
    rollback_ = j.value("rollback", -1);
    paint_ = j.contains("paint") && j["paint"].is_array() ? j["paint"] : json::array();
    features_.clear();
    // Features first (order fn for params needs them), then params.
    for (auto& jf : j.at("features")) {
      json copy = jf;
      json sketch = copy.contains("sketch") ? copy["sketch"] : json(nullptr);
      copy.erase("sketch");
      auto f = featureFromJson(copy);
      if (f->sketch && !sketch.is_null()) f->sketch->fromJson(sketch);
      features_.push_back(std::move(f));
    }
    params_.fromJson(j.at("params"));
    // Shadow cuts made before 0.37 have the old limits for overhangs, which put
    // supports where none are needed. Limits that were changed by hand stay.
    for (auto& f : features_) {
      if (f->type != "shadow_cut" || f->schema >= 2) continue;
      f->schema = 2, migrated = true;
      for (auto [key, was, now] : {std::tuple{"overhang_angle", "45 deg", "60 deg"}, {"bridge_span", "5 mm", "10 mm"}}) {
        if (!f->params.contains(key)) continue;
        const json& v = f->params[key];
        const Param* p = v.is_object() && v.contains("param") ? params_.get(v["param"].get<int64_t>()) : nullptr;
        if (p && p->expr.source() == was) params_.setExpr(p->id, now);
      }
    }
    // Guarantee id allocation stays above everything stored.
    int64_t maxId = 0;
    for (auto& [id, p] : params_.all()) maxId = std::max(maxId, id);
    for (auto& f : features_) {
      maxId = std::max(maxId, f->id);
      if (f->sketch) {
        for (auto& [eid, e] : f->sketch->entities()) maxId = std::max(maxId, eid);
        for (auto& [cid, c] : f->sketch->constraints()) maxId = std::max(maxId, cid);
        for (auto& [pid, pt] : f->sketch->patterns()) maxId = std::max(maxId, pid);
      }
    }
    nextId_ = std::max(nextId_, maxId + 1);
    if (rollback_ >= (int32_t)features_.size()) rollback_ = -1;
    for (auto& f : features_)
      if (f->sketch) f->sketch->solve();
  } catch (const std::exception& ex) {
    return Status::Err(BS_ERR_FORMAT, std::string("Повреждённый документ: ") + ex.what());
  }
  undo_.clear();
  redo_.clear();
  ++revision_;
  dirty_ = migrated;
  requestRecompute();
  return Status::Ok();
}

}  // namespace bs
