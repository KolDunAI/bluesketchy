// C ABI implementation (see include/bluesketch.h and docs/ffi-api.md).
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <set>
#include <string>

#include "bluesketch.h"
#include "doc/compute_cache.h"
#include "doc/document.h"
#include "image/image.h"
#include "io/bsk.h"
#include "io/threemf.h"
#include "light/shadow.h"
#include "light/tracer.h"
#include "occt/occt_loader.h"
#include "util/upath.h"
#include <filesystem>

using namespace bs;

struct bs_doc {
  std::unique_ptr<Document> d;
};

struct bs_sketch {
  Document* doc;
  SketchSession* session;
  sk::Sketch* sk;
};

struct bs_scene {
  std::shared_ptr<const Scene> s;
};

struct bs_shadow {
  light::ShadowMap map;
  std::string outline;
};

struct bs_light_tracer {
  std::unique_ptr<light::Tracer> t;
};

namespace {

thread_local std::string tErrJson;
thread_local std::string tErrMsg;

struct Config {
  std::string cacheDir;
  int threads = 0;
  bool lowMemory = false;
} gConfig;

int32_t fail(const Status& s) {
  tErrMsg = s.message;
  json j = {{"code", s.code}, {"message", s.message}, {"items", s.items}};
  if (s.pos >= 0) {
    j["pos"] = s.pos;
    j["len"] = s.len;
  }
  tErrJson = j.dump();
  return s.code;
}
int32_t fail(int32_t code, const std::string& msg) { return fail(Status::Err(code, msg)); }
int32_t done(const Status& s) {
  if (!s.ok()) return fail(s);
  return BS_OK;
}
int32_t ok() { return BS_OK; }

char* dupStr(const std::string& s) {
  char* p = (char*)std::malloc(s.size() + 1);
  std::memcpy(p, s.c_str(), s.size() + 1);
  return p;
}
int32_t outJson(const json& j, char** out) {
  if (!out) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  *out = dupStr(j.dump());
  return BS_OK;
}
bool parseJson(const char* text, json* out, bool allowNull = true) {
  if (!text || !*text) {
    *out = allowNull ? json(nullptr) : json::object();
    return true;
  }
  try {
    *out = json::parse(text);
    return true;
  } catch (const std::exception& ex) {
    fail(BS_ERR_PARSE, std::string("JSON: ") + ex.what());
    return false;
  }
}
std::string str(const char* s) { return s ? std::string(s) : std::string(); }
int32_t notImpl(const char* what) { return fail(BS_ERR_INTERNAL, std::string(what) + ": not implemented"); }

// Runs fn under the document lock, then delivers queued events outside it.
template <class F>
int32_t withDoc(bs_doc* doc, F&& fn) {
  if (!doc || !doc->d) return fail(BS_ERR_INVALID_ARG, "doc == NULL");
  int32_t r;
  {
    std::lock_guard<std::recursive_mutex> l(doc->d->mu);
    r = fn(*doc->d);
  }
  doc->d->flushEvents();
  return r;
}
template <class F>
int32_t withSketch(bs_sketch* sk, bool mutates, F&& fn) {
  if (!sk || !sk->sk) return fail(BS_ERR_INVALID_ARG, "sketch == NULL");
  int32_t r;
  {
    std::lock_guard<std::recursive_mutex> l(sk->doc->mu);
    if (sk->doc->session() != sk->session) return fail(BS_ERR_STATE, "Сессия скетча закрыта");
    r = fn(*sk->sk);
    if (mutates && r == BS_OK) sk->doc->sessionEdited();
  }
  sk->doc->flushEvents();
  return r;
}
// Creating calls (0.25): new points closer than 0.05 mm to existing points / curves are
// joined to them, inside the same undo step.
template <class F>
int32_t withSketchJoin(bs_sketch* sk, F&& fn) {
  int64_t mark = 0;
  bool have = false;
  return withSketch(sk, true, [&](sk::Sketch& s) {
    if (!have) mark = s.entityMark(), have = true;
    int32_t r = fn(s);
    if (r == BS_OK) s.autoJoin(mark);
    return r;
  });
}
std::vector<int64_t> ids(const int64_t* p, int32_t n) {
  return p && n > 0 ? std::vector<int64_t>(p, p + n) : std::vector<int64_t>();
}

struct OwnedSnapshot {
  bs_sk_snapshot snap;  // must be first
  std::vector<bs_sk_entity> ents;
  std::vector<bs_sk_constraint> cons;
};

// Committed sketch: the live one if not being edited, else a copy of the
// state at session open (analyzed read-only).
template <class F>
int32_t withCommittedSketch(bs_doc* doc, int64_t fid, F&& fn) {
  return withDoc(doc, [&](Document& d) {
    Feature* f = d.feature(fid);
    if (!f) return fail(BS_ERR_NOT_FOUND, "Операция не найдена");
    if (!f->sketch) return fail(BS_ERR_INVALID_ARG, "Операция не является скетчем");
    if (d.session() && d.session()->featureId == fid) {
      std::unique_ptr<sk::Sketch> copy;
      Status s = d.sketchCommitted(fid, &copy);
      if (!s.ok()) return fail(s);
      copy->analyze();
      return fn(*copy, d);
    }
    return fn(*f->sketch, d);
  });
}

}  // namespace

struct bs_image {
  std::shared_ptr<img::Image> img;
  // The last trace: putting a picture into the sketch right after its preview costs nothing.
  std::mutex mu;
  std::string key;
  img::Result last;
};

extern "C" {

// ------------------------------------------------------------------ basics

BS_API int32_t bs_api_version(void) {
  return BS_API_VERSION_MAJOR * 10000 + BS_API_VERSION_MINOR * 100 + BS_API_VERSION_PATCH;
}

BS_API int32_t bs_init(const char* config_json) {
  json c;
  if (!parseJson(config_json, &c)) return BS_ERR_PARSE;
  if (c.is_object()) {
    gConfig.cacheDir = c.value("cache_dir", "");
    gConfig.threads = c.value("threads", 0);
    gConfig.lowMemory = c.value("low_memory", false);
  }
  return ok();
}
BS_API void bs_shutdown(void) {}

BS_API const char* bs_last_error_json(void) { return tErrJson.c_str(); }
BS_API const char* bs_last_error_message(void) { return tErrMsg.c_str(); }
BS_API void bs_free(void* p) { std::free(p); }
BS_API void bs_trim_memory(int32_t) {}
BS_API void bs_set_low_memory_mode(int32_t on) { gConfig.lowMemory = on != 0; }
BS_API int32_t bs_has_3d(void) { return occt::available() ? 1 : 0; }

BS_API void bs_set_event_callback(bs_event_cb cb, void* user) { setEventCallback(cb, user); }

// ------------------------------------------------------------------ document

BS_API bs_doc* bs_doc_new(const char* options_json) {
  json o;
  if (!parseJson(options_json, &o)) return nullptr;
  auto* d = new bs_doc{std::make_unique<Document>(o)};
  return d;
}
BS_API void bs_doc_close(bs_doc* doc) { delete doc; }
BS_API int64_t bs_doc_id(bs_doc* doc) { return doc && doc->d ? doc->d->docId() : 0; }
BS_API uint64_t bs_doc_revision(bs_doc* doc) {
  if (!doc || !doc->d) return 0;
  std::lock_guard<std::recursive_mutex> l(doc->d->mu);
  return doc->d->revision();
}

static int32_t openCommon(std::unique_ptr<Document> d, const Status& s, bs_doc** out, uint32_t fl, uint32_t* flags) {
  if (!s.ok()) return fail(s);
  if (flags) *flags = fl;
  *out = new bs_doc{std::move(d)};
  return ok();
}

BS_API int32_t bs_doc_open(const char* path, bs_doc** out_doc, uint32_t* out_flags) {
  if (!path || !out_doc) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  auto d = std::make_unique<Document>(json(nullptr));
  uint32_t fl = 0;
  Status s;
  {
    std::lock_guard<std::recursive_mutex> l(d->mu);
    s = io::loadFromFile(path, *d, &fl);
  }
  return openCommon(std::move(d), s, out_doc, fl, out_flags);
}

BS_API int32_t bs_doc_open_buffer(const uint8_t* data, size_t len, bs_doc** out_doc, uint32_t* out_flags) {
  if (!data || !out_doc) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  auto d = std::make_unique<Document>(json(nullptr));
  uint32_t fl = 0;
  Status s;
  {
    std::lock_guard<std::recursive_mutex> l(d->mu);
    s = io::loadFromBuffer(data, len, *d, &fl);
  }
  return openCommon(std::move(d), s, out_doc, fl, out_flags);
}

// Saves copy the document under its lock and do the rest (cache, compression,
// disk) without it, so they can run on a background thread while the
// document stays in use. Dirty is cleared only if nothing changed meanwhile.
static void markSaved(Document& d, uint64_t rev) {
  std::lock_guard<std::recursive_mutex> l(d.mu);
  if (d.revision() == rev) d.setDirty(false);
}

BS_API int32_t bs_doc_save(bs_doc* doc, const char* path) {
  if (!path) return fail(BS_ERR_INVALID_ARG, "path == NULL");
  if (!doc || !doc->d) return fail(BS_ERR_INVALID_ARG, "doc == NULL");
  uint64_t rev = 0;
  Status s = io::saveToFile(*doc->d, path, &rev);
  if (s.ok()) markSaved(*doc->d, rev);
  doc->d->flushEvents();
  return done(s);
}

BS_API int32_t bs_doc_save_buffer(bs_doc* doc, uint8_t** out_data, size_t* out_len) {
  if (!out_data || !out_len) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  if (!doc || !doc->d) return fail(BS_ERR_INVALID_ARG, "doc == NULL");
  std::vector<uint8_t> b;
  uint64_t rev = 0;
  Status s = io::saveToBuffer(*doc->d, &b, &rev);
  if (!s.ok()) return fail(s);
  *out_data = (uint8_t*)std::malloc(b.size());
  std::memcpy(*out_data, b.data(), b.size());
  *out_len = b.size();
  markSaved(*doc->d, rev);
  doc->d->flushEvents();
  return ok();
}

BS_API int32_t bs_doc_save_recovery(bs_doc* doc, const char* path) {
  if (!path) return fail(BS_ERR_INVALID_ARG, "path == NULL");
  if (!doc || !doc->d) return fail(BS_ERR_INVALID_ARG, "doc == NULL");
  return done(io::saveToFile(*doc->d, path));
}

BS_API int32_t bs_doc_set_history_limit(bs_doc* doc, int32_t steps) {
  if (steps < 0 || steps > 200) return fail(BS_ERR_INVALID_ARG, "Число шагов: от 0 до 200");
  return withDoc(doc, [&](Document& d) {
    d.historyLimit = steps;
    return ok();
  });
}

BS_API int32_t bs_doc_is_dirty(bs_doc* doc) {
  if (!doc || !doc->d) return 0;
  std::lock_guard<std::recursive_mutex> l(doc->d->mu);
  return doc->d->dirty() ? 1 : 0;
}

BS_API int32_t bs_doc_set_thumbnail_png(bs_doc* doc, const uint8_t* png, size_t len) {
  return withDoc(doc, [&](Document& d) {
    d.thumbnail.assign(png, png + (png ? len : 0));
    return ok();
  });
}

namespace {
bool uiEntryName(const std::string& n) {
  bool pre = n.rfind("drawings/", 0) == 0 || n.rfind("sections/", 0) == 0 || n.rfind("ui/", 0) == 0;
  return pre && n.size() < 256 && n.find("..") == std::string::npos && n.find('\\') == std::string::npos &&
         n.back() != '/';
}
}  // namespace

BS_API int32_t bs_doc_set_entry(bs_doc* doc, const char* name, const uint8_t* data, size_t len) {
  if (!name || !uiEntryName(name))
    return fail(BS_ERR_INVALID_ARG, "Имя записи должно начинаться с drawings/, sections/ или ui/");
  if (!data && len) return fail(BS_ERR_INVALID_ARG, "data == NULL");
  return withDoc(doc, [&](Document& d) {
    if (d.readOnly()) return fail(BS_ERR_READ_ONLY, "Документ открыт только для чтения");
    if (!data) d.extraEntries.erase(name);
    else d.extraEntries[name].assign(data, data + len);
    d.setDirty(true);
    return ok();
  });
}
BS_API int32_t bs_doc_get_entry(bs_doc* doc, const char* name, uint8_t** out, size_t* len) {
  if (!name || !out || !len) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  return withDoc(doc, [&](Document& d) {
    auto it = d.extraEntries.find(name);
    if (it == d.extraEntries.end()) return fail(BS_ERR_NOT_FOUND, "Запись не найдена");
    *out = (uint8_t*)std::malloc(it->second.size() ? it->second.size() : 1);
    if (!it->second.empty()) std::memcpy(*out, it->second.data(), it->second.size());
    *len = it->second.size();
    return ok();
  });
}
BS_API int32_t bs_doc_list_entries(bs_doc* doc, const char* prefix, char** out_json) {
  return withDoc(doc, [&](Document& d) {
    json a = json::array();
    for (auto& [n, data] : d.extraEntries) {
      bool match = prefix && *prefix ? n.rfind(prefix, 0) == 0 : uiEntryName(n);
      if (match) a.push_back({{"name", n}, {"size", data.size()}});
    }
    return outJson(a, out_json);
  });
}

BS_API int32_t bs_doc_info_json(bs_doc* doc, char** out_json) {
  return withDoc(doc, [&](Document& d) { return outJson(d.infoJson(), out_json); });
}
BS_API int32_t bs_doc_set_info_json(bs_doc* doc, const char* patch_json) {
  json p;
  if (!parseJson(patch_json, &p)) return BS_ERR_PARSE;
  return withDoc(doc, [&](Document& d) { return done(d.setInfo(p)); });
}

BS_API int32_t bs_file_peek_json(const char* path, char** out_json) {
  if (!path) return fail(BS_ERR_INVALID_ARG, "path == NULL");
  json j;
  Status s = io::peekFile(path, &j);
  if (!s.ok()) return fail(s);
  return outJson(j, out_json);
}
BS_API int32_t bs_file_thumbnail(const char* path, uint8_t** out_png, size_t* out_len) {
  if (!path || !out_png || !out_len) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  std::vector<uint8_t> png;
  Status s = io::thumbnailFromFile(path, &png);
  if (!s.ok()) return fail(s);
  *out_png = (uint8_t*)std::malloc(png.size());
  std::memcpy(*out_png, png.data(), png.size());
  *out_len = png.size();
  return ok();
}

// ------------------------------------------------------------------ undo

BS_API int32_t bs_doc_undo(bs_doc* doc) { return withDoc(doc, [](Document& d) { return done(d.undo()); }); }
BS_API int32_t bs_doc_redo(bs_doc* doc) { return withDoc(doc, [](Document& d) { return done(d.redo()); }); }
BS_API int32_t bs_doc_undo_state_json(bs_doc* doc, char** out_json) {
  return withDoc(doc, [&](Document& d) { return outJson(d.undoStateJson(), out_json); });
}
BS_API int32_t bs_doc_begin_group(bs_doc* doc, const char* label) {
  return withDoc(doc, [&](Document& d) { return done(d.beginGroup(str(label))); });
}
BS_API int32_t bs_doc_end_group(bs_doc* doc) {
  return withDoc(doc, [](Document& d) { return done(d.endGroup()); });
}

// ------------------------------------------------------------------ timeline

BS_API int32_t bs_doc_timeline_json(bs_doc* doc, char** out_json) {
  return withDoc(doc, [&](Document& d) { return outJson(d.timelineJson(), out_json); });
}
BS_API int32_t bs_doc_set_rollback(bs_doc* doc, int32_t index) {
  return withDoc(doc, [&](Document& d) { return done(d.setRollback(index)); });
}
BS_API int32_t bs_feature_add(bs_doc* doc, const char* type, const char* params_json, int64_t* out_id) {
  json p;
  if (!parseJson(params_json, &p)) return BS_ERR_PARSE;
  return withDoc(doc, [&](Document& d) { return done(d.addFeature(str(type), p, out_id)); });
}
BS_API int32_t bs_feature_update(bs_doc* doc, int64_t id, const char* params_json) {
  json p;
  if (!parseJson(params_json, &p, false)) return BS_ERR_PARSE;
  return withDoc(doc, [&](Document& d) { return done(d.updateFeature(id, p)); });
}
BS_API int32_t bs_feature_get_json(bs_doc* doc, int64_t id, char** out_json) {
  return withDoc(doc, [&](Document& d) {
    json j;
    Status s = d.featureJson(id, &j);
    if (!s.ok()) return fail(s);
    return outJson(j, out_json);
  });
}
BS_API int32_t bs_feature_delete(bs_doc* doc, int64_t id) {
  return withDoc(doc, [&](Document& d) { return done(d.deleteFeature(id)); });
}
BS_API int32_t bs_feature_refs_json(bs_doc* doc, int64_t id, char** out_json) {
  if (!out_json) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  return withDoc(doc, [&](Document& d) {
    json j;
    Status s = d.featureRefs(id, &j);
    if (!s.ok()) return done(s);
    return outJson(j, out_json);
  });
}
BS_API int32_t bs_feature_replace_ref(bs_doc* doc, int64_t id, const char* old_ref, const char* new_ref,
                                      int32_t* out_count) {
  if (!old_ref) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  return withDoc(doc, [&](Document& d) {
    int32_t n = 0;
    Status s = d.replaceRef(id, str(old_ref), new_ref ? str(new_ref) : std::string(), &n);
    if (s.ok() && out_count) *out_count = n;
    return done(s);
  });
}
BS_API int32_t bs_feature_rename(bs_doc* doc, int64_t id, const char* name) {
  return withDoc(doc, [&](Document& d) { return done(d.renameFeature(id, str(name))); });
}
BS_API int32_t bs_feature_suppress(bs_doc* doc, int64_t id, int32_t s) {
  return withDoc(doc, [&](Document& d) { return done(d.suppressFeature(id, s != 0)); });
}
BS_API int32_t bs_feature_set_visible(bs_doc* doc, int64_t id, int32_t visible) {
  return withDoc(doc, [&](Document& d) { return done(d.setFeatureVisible(id, visible != 0)); });
}
BS_API int32_t bs_feature_move(bs_doc* doc, int64_t id, int32_t idx) {
  return withDoc(doc, [&](Document& d) { return done(d.moveFeature(id, idx)); });
}
BS_API int32_t bs_feature_move_range(bs_doc* doc, int64_t id, int32_t* mn, int32_t* mx) {
  if (!mn || !mx) return fail(BS_ERR_INVALID_ARG, "NULL аргумент");
  return withDoc(doc, [&](Document& d) { return done(d.moveRange(id, mn, mx)); });
}
BS_API int32_t bs_preview(bs_doc* doc, const char* type, const char* params_json, int64_t replace_feature_id,
                          int64_t* out_token) {
  if (!type) return fail(BS_ERR_INVALID_ARG, "type == NULL");
  json params;
  if (params_json && *params_json) {
    params = json::parse(params_json, nullptr, false);
    if (params.is_discarded()) return fail(BS_ERR_PARSE, "Неверный JSON параметров");
  }
  return withDoc(doc, [&](Document& d) {
    int64_t tok = 0;
    Status s = d.preview(type, params, replace_feature_id, &tok);
    if (!s.ok()) return fail(s);
    if (out_token) *out_token = tok;
    return ok();
  });
}
BS_API int32_t bs_preview_clear(bs_doc* doc) {
  return withDoc(doc, [](Document& d) {
    d.previewClear();
    return ok();
  });
}

// ------------------------------------------------------------------ params

BS_API int32_t bs_params_json(bs_doc* doc, char** out_json) {
  return withDoc(doc, [&](Document& d) { return outJson(d.paramsJson(), out_json); });
}
BS_API int32_t bs_param_add(bs_doc* doc, const char* name, const char* expr, const char* comment, int64_t* out) {
  return withDoc(doc, [&](Document& d) { return done(d.paramAdd(str(name), str(expr), str(comment), out)); });
}
BS_API int32_t bs_param_set_expr(bs_doc* doc, int64_t id, const char* expr) {
  return withDoc(doc, [&](Document& d) { return done(d.paramSetExpr(id, str(expr))); });
}
BS_API int32_t bs_param_rename(bs_doc* doc, int64_t id, const char* name) {
  return withDoc(doc, [&](Document& d) { return done(d.paramRename(id, str(name))); });
}
BS_API int32_t bs_param_set_comment(bs_doc* doc, int64_t id, const char* c) {
  return withDoc(doc, [&](Document& d) { return done(d.paramSetComment(id, str(c))); });
}
BS_API int32_t bs_param_delete(bs_doc* doc, int64_t id, int32_t force) {
  return withDoc(doc, [&](Document& d) { return done(d.paramDelete(id, force != 0)); });
}
BS_API int32_t bs_param_usages_json(bs_doc* doc, int64_t id, char** out_json) {
  return withDoc(doc, [&](Document& d) {
    if (!d.params().get(id)) return fail(BS_ERR_NOT_FOUND, "Параметр не найден");
    return outJson(d.paramUsages(id), out_json);
  });
}
BS_API int32_t bs_param_find(bs_doc* doc, const char* name, int64_t* out) {
  return withDoc(doc, [&](Document& d) {
    auto id = d.params().find(str(name));
    if (!id) return fail(BS_ERR_NOT_FOUND, "Параметр не найден");
    if (out) *out = *id;
    return ok();
  });
}
BS_API int32_t bs_expr_eval(bs_doc* doc, const char* expr, int64_t ctx, int32_t expected, bs_value* out) {
  return withDoc(doc, [&](Document& d) {
    Quantity q;
    Status s = d.params().evalExpr(str(expr), ctx, expected, &q);
    if (!s.ok()) return fail(s);
    if (out) {
      out->value = q.v;
      out->dim = kindOfDim(q.dim);
      out->_pad = 0;
    }
    return ok();
  });
}
BS_API int32_t bs_format_value(bs_doc* doc, double value, int32_t dim, char** out_text) {
  return withDoc(doc, [&](Document& d) {
    if (!out_text) return fail(BS_ERR_INVALID_ARG, "out == NULL");
    *out_text = dupStr(formatQuantity(value, dim, d.units()));
    return ok();
  });
}

// ------------------------------------------------------------------ sketch session

BS_API int32_t bs_sketch_open(bs_doc* doc, int64_t fid, bs_sketch** out) {
  if (!out) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  return withDoc(doc, [&](Document& d) {
    SketchSession* s = nullptr;
    Status st = d.openSketch(fid, &s);
    if (!st.ok()) return fail(st);
    *out = new bs_sketch{&d, s, d.feature(fid)->sketch.get()};
    return ok();
  });
}

BS_API int32_t bs_sketch_close(bs_sketch* sk, int32_t commit) {
  if (!sk) return fail(BS_ERR_INVALID_ARG, "sketch == NULL");
  Document* d = sk->doc;
  int32_t r;
  {
    std::lock_guard<std::recursive_mutex> l(d->mu);
    r = d->session() == sk->session ? done(d->closeSketch(sk->session, commit != 0)) : ok();
  }
  d->flushEvents();
  delete sk;
  return r;
}

BS_API int32_t bs_sketch_plane(bs_sketch* sk, double m[12]) {
  if (!m) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  return withSketch(sk, false, [&](sk::Sketch& s) {
    Document& d = *sk->doc;
    Frame fr;
    std::string err;
    if (!d.sketchFrame(s.owner(), &fr, &err)) return fail(BS_ERR_NOT_FOUND, err);
    for (int k = 0; k < 3; ++k) {
      m[k] = fr.o[k];
      m[3 + k] = fr.x[k];
      m[6 + k] = fr.y[k];
      m[9 + k] = fr.n[k];
    }
    return ok();
  });
}

BS_API int32_t bs_sketch_undo(bs_sketch* sk) {
  return withSketch(sk, true, [](sk::Sketch& s) { return s.undo() ? ok() : fail(BS_ERR_STATE, "Нечего отменять"); });
}
BS_API int32_t bs_sketch_redo(bs_sketch* sk) {
  return withSketch(sk, true, [](sk::Sketch& s) { return s.redo() ? ok() : fail(BS_ERR_STATE, "Нечего повторять"); });
}
BS_API int32_t bs_sketch_undo_state(bs_sketch* sk, int32_t* u, int32_t* r) {
  return withSketch(sk, false, [&](sk::Sketch& s) {
    if (u) *u = s.canUndo();
    if (r) *r = s.canRedo();
    return ok();
  });
}

BS_API int32_t bs_sk_add_point(bs_sketch* sk, double x, double y, int64_t* out) {
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addPoint(x, y, out)); });
}
BS_API int32_t bs_sk_add_line(bs_sketch* sk, double x1, double y1, double x2, double y2, int64_t* out) {
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addLine(x1, y1, x2, y2, out)); });
}
BS_API int32_t bs_sk_add_circle(bs_sketch* sk, double cx, double cy, double r, int64_t* out) {
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addCircle(cx, cy, r, out)); });
}
BS_API int32_t bs_sk_add_arc(bs_sketch* sk, double cx, double cy, double r, double a0, double a1, int64_t* out) {
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addArc(cx, cy, r, a0, a1, out)); });
}
BS_API int32_t bs_sk_add_ellipse(bs_sketch* sk, double cx, double cy, double mx, double my, double b, int64_t out[3]) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    int64_t o[3];
    Status st = s.addEllipse(cx, cy, mx, my, b, false, 0, 0, o);
    if (st.ok() && out) out[0] = o[0], out[1] = o[1], out[2] = o[2];
    return done(st);
  });
}
BS_API int32_t bs_sk_add_ellipse_arc(bs_sketch* sk, double cx, double cy, double mx, double my, double b, double t0,
                                     double t1, int64_t out[3]) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    int64_t o[3];
    Status st = s.addEllipse(cx, cy, mx, my, b, true, t0, t1, o);
    if (st.ok() && out) out[0] = o[0], out[1] = o[1], out[2] = o[2];
    return done(st);
  });
}
BS_API int32_t bs_sk_add_spline(bs_sketch* sk, const double* xy, int32_t n, int32_t fit, char** o) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    if (!xy || n < 2) return fail(BS_ERR_INVALID_ARG, "Нужно хотя бы две точки");
    std::vector<std::array<double, 2>> pts;
    for (int32_t k = 0; k < n; ++k) pts.push_back({xy[2 * k], xy[2 * k + 1]});
    json j;
    Status st = s.addSpline(pts, fit != 0, &j);
    if (!st.ok()) return done(st);
    return o ? outJson(j, o) : ok();
  });
}
BS_API int32_t bs_sk_add_conic(bs_sketch* sk, double x0, double y0, double x1, double y1, double ax, double ay,
                               double rho, char** o) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json j;
    Status st = s.addConic(x0, y0, x1, y1, ax, ay, rho, &j);
    if (!st.ok()) return done(st);
    return o ? outJson(j, o) : ok();
  });
}
BS_API int32_t bs_sk_add_blend(bs_sketch* sk, int64_t c1, double x1, double y1, int64_t c2, double x2, double y2,
                               char** o) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json j;
    Status st = s.addBlend(c1, x1, y1, c2, x2, y2, &j);
    if (!st.ok()) return done(st);
    return o ? outJson(j, o) : ok();
  });
}
BS_API int32_t bs_sk_curves_json(bs_sketch* sk, char** o) {
  return withSketch(sk, false, [&](sk::Sketch& s) { return outJson(s.curvesJson(), o); });
}
BS_API int32_t bs_sk_add_arc_3pt(bs_sketch* sk, double x1, double y1, double xm, double ym, double x2, double y2,
                                 int64_t* out) {
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addArc3pt(x1, y1, xm, ym, x2, y2, out)); });
}
BS_API int32_t bs_sk_add_rect(bs_sketch* sk, double x1, double y1, double x2, double y2, int64_t out[4]) {
  int64_t tmp[4];
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addRect(x1, y1, x2, y2, out ? out : tmp)); });
}
BS_API int32_t bs_sk_add_rect_center(bs_sketch* sk, double cx, double cy, double qx, double qy, int64_t out[5]) {
  int64_t tmp[5];
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addRectCenter(cx, cy, qx, qy, out ? out : tmp)); });
}
BS_API int32_t bs_sk_add_rect_3pt(bs_sketch* sk, double x1, double y1, double x2, double y2, double x3, double y3,
                                  int64_t out[4]) {
  int64_t tmp[4];
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addRect3pt(x1, y1, x2, y2, x3, y3, out ? out : tmp)); });
}
BS_API int32_t bs_sk_add_polygon(bs_sketch* sk, double cx, double cy, double vx, double vy, int32_t n,
                                 int32_t inscribed, int64_t* out_ids) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    std::vector<int64_t> v;
    Status st = s.addPolygon(cx, cy, vx, vy, n, inscribed != 0, &v);
    if (st.ok() && out_ids)
      for (size_t k = 0; k < v.size(); ++k) out_ids[k] = v[k];
    return done(st);
  });
}
BS_API int32_t bs_sk_add_slot(bs_sketch* sk, double x1, double y1, double x2, double y2, double width,
                              int64_t out[5]) {
  int64_t tmp[5];
  return withSketchJoin(sk, [&](sk::Sketch& s) { return done(s.addSlot(x1, y1, x2, y2, width, out ? out : tmp)); });
}
BS_API int32_t bs_sk_add_arc_slot(bs_sketch* sk, double cx, double cy, double r, double a0, double a1, double width,
                                  int64_t out[5]) {
  int64_t tmp[5];
  return withSketch(sk, true,
                    [&](sk::Sketch& s) { return done(s.addArcSlot(cx, cy, r, a0, a1, width, out ? out : tmp)); });
}
BS_API int32_t bs_sk_mirror(bs_sketch* sk, const int64_t* p, int32_t n, int64_t axis, char** out_json) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json j;
    Status st = s.mirror(ids(p, n), axis, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_pattern_circular(bs_sketch* sk, const int64_t* p, int32_t n, double cx, double cy,
                                      int32_t count, double angle, char** out_json) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json j;
    Status st = s.patternCircular(ids(p, n), cx, cy, count, angle, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_pattern_grid(bs_sketch* sk, const int64_t* p, int32_t n, double dx1, double dy1, int32_t n1,
                                  double step1, double dx2, double dy2, int32_t n2, double step2, char** out_json) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json j;
    Status st = s.patternGrid(ids(p, n), dx1, dy1, n1, step1, dx2, dy2, n2, step2, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_pattern_path(bs_sketch* sk, const int64_t* p, int32_t n, const int64_t* path, int32_t npath,
                                  int32_t count, double spacing, int32_t align, char** out_json) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json j;
    Status st = s.patternPath(ids(p, n), ids(path, npath), count, spacing, align != 0, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_pattern(bs_sketch* sk, const int64_t* p, int32_t n, int32_t kind, const char* params_json,
                             char** out_json) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json def;
    try {
      def = params_json && *params_json ? json::parse(params_json) : json::object();
    } catch (const std::exception&) {
      return done(Status::Err(BS_ERR_PARSE, "Параметры массива: некорректный JSON"));
    }
    json j;
    Status st = s.pattern(ids(p, n), kind, def, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_pattern_update(bs_sketch* sk, int64_t pattern_id, const char* params_json, char** out_json) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json def;
    try {
      def = params_json && *params_json ? json::parse(params_json) : json::object();
    } catch (const std::exception&) {
      return done(Status::Err(BS_ERR_PARSE, "Параметры массива: некорректный JSON"));
    }
    json j;
    Status st = s.patternUpdate(pattern_id, def, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_patterns_json(bs_sketch* sk, char** out_json) {
  return withSketch(sk, false, [&](sk::Sketch& s) { return outJson(s.patternsJson(), out_json); });
}
BS_API int32_t bs_sk_pattern_unlink(bs_sketch* sk, int64_t pattern_id) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.unlinkPattern(pattern_id)); });
}
static int32_t skEdit(bs_sketch* sk, char** out_json, const std::function<Status(sk::Sketch&, json*)>& f) {
  return withSketchJoin(sk, [&](sk::Sketch& s) {
    json j;
    Status st = f(s, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_trim(bs_sketch* sk, int64_t c, double x, double y, char** o) {
  return skEdit(sk, o, [&](sk::Sketch& s, json* j) { return s.trim(c, x, y, j); });
}
BS_API int32_t bs_sk_extend(bs_sketch* sk, int64_t c, double x, double y, char** o) {
  return skEdit(sk, o, [&](sk::Sketch& s, json* j) { return s.extend(c, x, y, j); });
}
BS_API int32_t bs_sk_break(bs_sketch* sk, int64_t c, double x, double y, char** o) {
  return skEdit(sk, o, [&](sk::Sketch& s, json* j) { return s.breakAt(c, x, y, j); });
}
BS_API int32_t bs_sk_fillet_corner(bs_sketch* sk, int64_t a, int64_t b, double r, char** o) {
  return skEdit(sk, o, [&](sk::Sketch& s, json* j) { return s.corner(a, b, r, 0, 0, true, j); });
}
BS_API int32_t bs_sk_chamfer_corner(bs_sketch* sk, int64_t a, int64_t b, double d1, double d2, char** o) {
  return skEdit(sk, o, [&](sk::Sketch& s, json* j) { return s.corner(a, b, 0, d1, d2, false, j); });
}
BS_API int32_t bs_sk_offset(bs_sketch* sk, const int64_t* p, int32_t n, double d, double sx, double sy, char** o) {
  // Not joined to what it happens to touch (another offset, the centre of a corner's arc): that
  // would tie the distance to it.
  return withSketch(sk, true, [&](sk::Sketch& s) {
    json j;
    Status st = s.offset(ids(p, n), d, sx, sy, &j);
    if (!st.ok()) return done(st);
    return o ? outJson(j, o) : ok();
  });
}
BS_API int32_t bs_sk_transform(bs_sketch* sk, const int64_t* p, int32_t n, double dx, double dy, double angle,
                               double cx, double cy, double scale, int32_t copy, char** o) {
  return skEdit(sk, o, [&](sk::Sketch& s, json* j) {
    return s.transformSel(ids(p, n), dx, dy, angle, cx, cy, scale, copy != 0, j);
  });
}
BS_API int32_t bs_sk_chain(bs_sketch* sk, int64_t id, int64_t* out, int32_t cap, int32_t* out_n) {
  return withSketch(sk, false, [&](sk::Sketch& s) {
    std::vector<int64_t> v;
    Status st = s.chain(id, &v);
    if (!st.ok()) return done(st);
    for (int32_t k = 0; k < (int32_t)v.size() && k < cap && out; ++k) out[k] = v[k];
    if (out_n) *out_n = (int32_t)v.size();
    return ok();
  });
}
BS_API int32_t bs_sk_project_edges(bs_sketch* sk, const char* refs_json, char** out_json) {
  if (!sk || !sk->sk) return fail(BS_ERR_INVALID_ARG, "sketch == NULL");
  json refs;
  try {
    refs = json::parse(refs_json ? refs_json : "[]");
  } catch (...) {
    return fail(BS_ERR_INVALID_ARG, "Ожидается JSON-массив ссылок на рёбра");
  }
  // 0.29: {"refs": [...], "passive": true} makes dashed projections.
  bool passive = false;
  if (refs.is_object()) {
    passive = refs.value("passive", false);
    refs = refs.value("refs", json::array());
  }
  if (!refs.is_array() || refs.empty()) return fail(BS_ERR_INVALID_ARG, "Выберите рёбра");
  Document& d = *sk->doc;
  Frame fr;
  int64_t fid;
  {
    std::lock_guard<std::recursive_mutex> l(d.mu);
    if (d.session() != sk->session) return fail(BS_ERR_STATE, "Сессия скетча закрыта");
    fid = sk->sk->owner();
    std::string err;
    if (!d.sketchFrame(fid, &fr, &err)) return fail(BS_ERR_NOT_FOUND, err);
  }
  std::map<int64_t, geom::ShapeP> bodies;
  Status st = d.bodiesBefore(fid, &bodies);
  if (!st.ok()) return fail(st);
  geom::Kernel* K = occt::kernel();
  if (!K) return fail(BS_ERR_NO_3D, occt::loadError());
  struct G {
    int kind;
    std::vector<double> g;
    std::string ref;
  };
  std::vector<G> geo;
  json skipped = json::array();
  {
    std::lock_guard<std::mutex> kl(occt::kernelMutex());
    for (auto& r : refs) {
      if (!r.is_string()) continue;
      std::string ref = r.get<std::string>(), err;
      int kind;
      std::vector<double> g;
      if (projectEdge(K, bodies, fr, ref, &kind, &g, &err)) geo.push_back({kind, g, ref});
      else skipped.push_back({{"ref", ref}, {"reason", err}});
    }
  }
  return withSketch(sk, true, [&](sk::Sketch& s) {
    json created = json::array();
    if (!geo.empty()) s.pushUndo();
    for (auto& g : geo) {
      int64_t id;
      Status e = s.addExternal(g.kind, g.g, g.ref, &id, passive);
      if (e.ok()) created.push_back(id);
      else skipped.push_back({{"ref", g.ref}, {"reason", e.message}});
    }
    if (!geo.empty()) s.solve();
    json j = {{"created", created}, {"skipped", skipped}};
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_unexternal(bs_sketch* sk, const int64_t* p, int32_t n) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.unexternal(ids(p, n))); });
}
BS_API int32_t bs_sk_set_projection_passive(bs_sketch* sk, const int64_t* p, int32_t n, int32_t passive) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.setProjectionPassive(ids(p, n), passive != 0)); });
}
BS_API int32_t bs_sk_projections_json(bs_sketch* sk, char** out_json) {
  return withSketch(sk, false, [&](sk::Sketch& s) { return outJson(s.projectionsJson(), out_json); });
}
BS_API int32_t bs_sk_replace_refs(bs_sketch* sk, int64_t from, int64_t to, char** out_json) {
  return withSketch(sk, true, [&](sk::Sketch& s) {
    json j;
    Status st = s.replaceRefs(from, to, &j);
    if (!st.ok()) return done(st);
    return out_json ? outJson(j, out_json) : ok();
  });
}
BS_API int32_t bs_sk_delete(bs_sketch* sk, const int64_t* p, int32_t n) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.deleteEntities(ids(p, n))); });
}
BS_API int32_t bs_sk_set_construction(bs_sketch* sk, const int64_t* p, int32_t n, int32_t on) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.setConstruction(ids(p, n), on != 0)); });
}
BS_API int32_t bs_sk_add_constraint(bs_sketch* sk, int32_t type, const int64_t* refs, int32_t n, int64_t* out) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.addConstraint(type, ids(refs, n), out)); });
}
BS_API int32_t bs_sk_add_dimension(bs_sketch* sk, int32_t type, const int64_t* refs, int32_t n, const char* expr,
                                   int32_t driving, double lx, double ly, int64_t* out) {
  return withSketch(sk, true, [&](sk::Sketch& s) {
    return done(s.addDimension(type, ids(refs, n), expr, driving != 0, lx, ly, out));
  });
}
BS_API int32_t bs_sk_set_dimension_expr(bs_sketch* sk, int64_t cid, const char* expr) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.setDimensionExpr(cid, str(expr))); });
}
BS_API int32_t bs_sk_set_dimension_driving(bs_sketch* sk, int64_t cid, int32_t on) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.setDimensionDriving(cid, on != 0)); });
}
BS_API int32_t bs_sk_set_dimension_label(bs_sketch* sk, int64_t cid, double x, double y) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.setDimensionLabel(cid, x, y)); });
}
BS_API int32_t bs_sk_delete_constraints(bs_sketch* sk, const int64_t* p, int32_t n) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.deleteConstraints(ids(p, n))); });
}
BS_API int32_t bs_sk_applicable_constraints(bs_sketch* sk, const int64_t* p, int32_t n, int32_t* out, int32_t cap,
                                            int32_t* out_n) {
  return withSketch(sk, false, [&](sk::Sketch& s) {
    auto t = s.applicableConstraints(ids(p, n));
    int32_t k = 0;
    for (; k < (int32_t)t.size() && k < cap && out; ++k) out[k] = t[k];
    if (out_n) *out_n = (int32_t)t.size();
    return ok();
  });
}

BS_API int32_t bs_sk_drag_begin(bs_sketch* sk, const int64_t* p, int32_t n, double x, double y) {
  return withSketch(sk, false, [&](sk::Sketch& s) { return done(s.dragBegin(ids(p, n), x, y)); });
}
BS_API int32_t bs_sk_drag_move(bs_sketch* sk, double x, double y) {
  // Do not schedule a scene recompute for every finger move.
  return withSketch(sk, false, [&](sk::Sketch& s) { return done(s.dragMove(x, y)); });
}
BS_API int32_t bs_sk_drag_end(bs_sketch* sk, int32_t commit) {
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.dragEnd(commit != 0)); });
}

BS_API int32_t bs_sk_snap(bs_sketch* sk, double x, double y, double radius, const double* from_xy,
                          const int64_t* ex, int32_t nex, bs_snap* out) {
  if (!out) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  return withSketch(sk, false, [&](sk::Sketch& s) {
    auto v = ids(ex, nex);
    *out = s.snap(x, y, radius, from_xy, std::set<int64_t>(v.begin(), v.end()));
    return ok();
  });
}
BS_API int32_t bs_sk_apply_snap(bs_sketch* sk, int64_t pid, const bs_snap* snap, int64_t* outc) {
  if (!snap) return fail(BS_ERR_INVALID_ARG, "snap == NULL");
  return withSketch(sk, true, [&](sk::Sketch& s) { return done(s.applySnap(pid, *snap, outc)); });
}
BS_API int32_t bs_sk_pick(bs_sketch* sk, double x, double y, double r, int32_t filter, int64_t* out, int32_t cap,
                          int32_t* out_n) {
  return withSketch(sk, false, [&](sk::Sketch& s) {
    auto v = s.pick(x, y, r, filter);
    for (int32_t k = 0; k < (int32_t)v.size() && k < cap && out; ++k) out[k] = v[k];
    if (out_n) *out_n = (int32_t)v.size();
    return ok();
  });
}
BS_API int32_t bs_sk_pick_rect(bs_sketch* sk, double x1, double y1, double x2, double y2, int32_t window,
                               int64_t* out, int32_t cap, int32_t* out_n) {
  return withSketch(sk, false, [&](sk::Sketch& s) {
    auto v = s.pickRect(x1, y1, x2, y2, window != 0);
    for (int32_t k = 0; k < (int32_t)v.size() && k < cap && out; ++k) out[k] = v[k];
    if (out_n) *out_n = (int32_t)v.size();
    return ok();
  });
}

BS_API const bs_sk_snapshot* bs_sk_snapshot_get(bs_sketch* sk) {
  if (!sk || !sk->sk) return nullptr;
  std::lock_guard<std::recursive_mutex> l(sk->doc->mu);
  if (sk->doc->session() != sk->session) return nullptr;
  return sk->sk->snapshot();
}
BS_API int32_t bs_sk_dimensions_json(bs_sketch* sk, char** out) {
  return withSketch(sk, false, [&](sk::Sketch& s) { return outJson(s.dimensionsJson(), out); });
}
BS_API int32_t bs_sk_profiles_json(bs_sketch* sk, char** out) {
  return withSketch(sk, false, [&](sk::Sketch& s) { return outJson(s.profilesJson(s.owner()), out); });
}
BS_API int32_t bs_sk_profile_at(bs_sketch* sk, double x, double y, char** out) {
  return withSketch(sk, false, [&](sk::Sketch& s) {
    auto p = s.profileAt(x, y, s.owner());
    if (!p) return fail(BS_ERR_NOT_FOUND, "Под точкой нет замкнутой области");
    if (out) *out = dupStr(*p);
    return ok();
  });
}

// ------------------------------------------------------------------ sketch without session

BS_API int32_t bs_doc_sketch_snapshot(bs_doc* doc, int64_t fid, bs_sk_snapshot** out) {
  if (!out) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  return withCommittedSketch(doc, fid, [&](sk::Sketch& s, Document&) {
    const bs_sk_snapshot* src = s.snapshot();
    auto* o = new OwnedSnapshot();
    o->snap = *src;
    o->ents.assign(src->entities, src->entities + src->n_entities);
    o->cons.assign(src->constraints, src->constraints + src->n_constraints);
    o->snap.entities = o->ents.data();
    o->snap.constraints = o->cons.data();
    *out = &o->snap;
    return ok();
  });
}
BS_API void bs_sk_snapshot_free(bs_sk_snapshot* s) { delete reinterpret_cast<OwnedSnapshot*>(s); }
BS_API int32_t bs_doc_sketch_dimensions_json(bs_doc* doc, int64_t fid, char** out) {
  return withCommittedSketch(doc, fid, [&](sk::Sketch& s, Document&) { return outJson(s.dimensionsJson(), out); });
}
BS_API int32_t bs_doc_sketch_curves_json(bs_doc* doc, int64_t fid, char** out) {
  return withCommittedSketch(doc, fid, [&](sk::Sketch& s, Document&) { return outJson(s.curvesJson(), out); });
}
BS_API int32_t bs_doc_sketch_profiles_json(bs_doc* doc, int64_t fid, char** out) {
  return withCommittedSketch(doc, fid, [&](sk::Sketch& s, Document&) { return outJson(s.profilesJson(fid), out); });
}
BS_API int32_t bs_doc_sketch_plane(bs_doc* doc, int64_t fid, double m[12]) {
  if (!m) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  return withDoc(doc, [&](Document& d) {
    Frame fr;
    std::string err;
    if (!d.sketchFrame(fid, &fr, &err)) return fail(BS_ERR_NOT_FOUND, err);
    for (int k = 0; k < 3; ++k) {
      m[k] = fr.o[k];
      m[3 + k] = fr.x[k];
      m[6 + k] = fr.y[k];
      m[9 + k] = fr.n[k];
    }
    return ok();
  });
}

BS_API int32_t bs_doc_body_vertices_json(bs_doc* doc, int64_t body_id, char** out_json) {
  if (!out_json) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  if (!doc || !doc->d) return fail(BS_ERR_INVALID_ARG, "doc == NULL");
  std::map<int64_t, geom::ShapeP> bodies;
  Status st = doc->d->currentBodies(&bodies);
  if (!st.ok()) return fail(st);
  json a = json::array();
  for (auto& [bid, sh] : bodies) {
    if (body_id && bid != body_id) continue;
    geom::Kernel* K = occt::kernel();
    if (!K) return fail(BS_ERR_NO_3D, occt::loadError());
    std::lock_guard<std::mutex> kl(occt::kernelMutex());
    auto names = K->vertexNames(sh);
    for (int i = 0; i < (int)names.size(); ++i) {
      double p[3];
      if (!K->vertexPos(sh, i, p)) continue;
      a.push_back({{"ref", "vertex:" + std::to_string(bid) + "/" + names[i]}, {"body", bid},
                   {"p", {std::round(p[0] * 1e4) / 1e4, std::round(p[1] * 1e4) / 1e4, std::round(p[2] * 1e4) / 1e4}}});
    }
  }
  if (body_id && bodies.find(body_id) == bodies.end()) return fail(BS_ERR_NOT_FOUND, "Тело не найдено");
  return outJson(a, out_json);
}

BS_API int32_t bs_doc_sketch_refs_json(bs_doc* doc, int64_t fid, char** out_json) {
  if (!out_json) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  if (!doc || !doc->d) return fail(BS_ERR_INVALID_ARG, "doc == NULL");
  Document& d = *doc->d;
  Frame fr;
  std::map<int64_t, geom::ShapeP> bodies;
  uint64_t rev = 0;
  {
    std::lock_guard<std::recursive_mutex> l(d.mu);
    std::string err;
    if (!d.sketchFrame(fid, &fr, &err)) return fail(BS_ERR_NOT_FOUND, err);
    rev = d.computedRevision();
  }
  Status st = d.bodiesBefore(fid, &bodies);
  if (!st.ok()) return fail(st);
  json edges = json::array(), section = json::array();
  if (!bodies.empty()) {
    geom::Kernel* K = occt::kernel();
    if (!K) return fail(BS_ERR_NO_3D, occt::loadError());
    std::lock_guard<std::mutex> kl(occt::kernelMutex());
    auto r4 = [](const std::vector<double>& v) {
      json a = json::array();
      for (double x : v) a.push_back(std::round(x * 1e4) / 1e4);
      return a;
    };
    for (auto& [bid, sh] : bodies) {
      double bb[6];
      K->bbox(sh, bb);
      double diag = std::sqrt((bb[3] - bb[0]) * (bb[3] - bb[0]) + (bb[4] - bb[1]) * (bb[4] - bb[1]) +
                              (bb[5] - bb[2]) * (bb[5] - bb[2]));
      double defl = std::clamp(diag * 1e-3, 0.005, 0.5);
      std::vector<std::vector<double>> ep, sp;
      std::string err;
      if (!K->sketchRefs(sh, fr, defl, &ep, &sp, &err)) return fail(BS_ERR_INTERNAL, err);
      auto names = K->edgeNames(sh);
      for (size_t i = 0; i < ep.size(); ++i) {
        if (ep[i].empty()) continue;
        std::string ref = "edge:" + std::to_string(bid) + "/" + (i < names.size() ? names[i] : std::to_string(i));
        edges.push_back({{"ref", ref}, {"body", bid}, {"pts", r4(ep[i])}});
      }
      for (auto& p : sp) section.push_back({{"body", bid}, {"pts", r4(p)}});
    }
  }
  return outJson({{"computed_revision", rev}, {"edges", edges}, {"section", section}}, out_json);
}

// ------------------------------------------------------------------ scene

BS_API bs_scene* bs_scene_acquire(bs_doc* doc) {
  if (!doc || !doc->d) return nullptr;
  return new bs_scene{doc->d->scene()};
}
BS_API void bs_scene_release(bs_scene* s) { delete s; }
BS_API bs_scene* bs_scene_acquire_before(bs_doc* doc, int64_t fid) {
  if (!doc || !doc->d) {
    fail(BS_ERR_INVALID_ARG, "doc == NULL");
    return nullptr;
  }
  std::shared_ptr<const Scene> sc;
  Status st = doc->d->sceneBefore(fid, &sc);
  if (!st.ok()) {
    fail(st);
    return nullptr;
  }
  return new bs_scene{sc};
}
BS_API uint64_t bs_scene_version(bs_scene* s) { return s ? s->s->version : 0; }
BS_API int32_t bs_scene_body_count(bs_scene* s) { return s ? (int32_t)s->s->bodies.size() : 0; }
BS_API int32_t bs_scene_body(bs_scene* s, int32_t i, bs_body_mesh* out) {
  if (!s || !out || i < 0 || i >= (int32_t)s->s->bodies.size()) return fail(BS_ERR_INVALID_ARG, "Индекс тела");
  const BodyMesh& b = *s->s->bodies[i];
  out->body_id = b.bodyId;
  out->flags = b.flags;
  out->color_rgba = b.color;
  out->positions = b.positions.data();
  out->normals = b.normals.data();
  out->indices = b.indices.data();
  out->tri_face = b.triFace.data();
  out->edge_positions = b.edgePositions.data();
  out->seg_edge = b.segEdge.data();
  out->n_vertices = (int32_t)(b.positions.size() / 3);
  out->n_triangles = (int32_t)(b.indices.size() / 3);
  out->n_faces = b.nFaces;
  out->n_edge_segments = (int32_t)(b.edgePositions.size() / 6);
  out->n_edges = b.nEdges;
  out->_pad = 0;
  for (int k = 0; k < 6; ++k) out->bbox[k] = b.bbox[k];
  return ok();
}
BS_API const uint32_t* bs_scene_body_tri_colors(bs_scene* s, int32_t i) {
  if (!s || i < 0 || i >= (int32_t)s->s->bodies.size()) return nullptr;
  auto& v = s->s->bodies[i]->triColor;
  return v.empty() ? nullptr : v.data();
}
BS_API const char* bs_scene_body_ref(bs_scene* s, int32_t i) {
  if (!s || i < 0 || i >= (int32_t)s->s->bodies.size()) return nullptr;
  return s->s->bodies[i]->ref.c_str();
}
BS_API const char* bs_scene_face_ref(bs_scene* s, int32_t i, int32_t f) {
  if (!s || i < 0 || i >= (int32_t)s->s->bodies.size()) return nullptr;
  auto& v = s->s->bodies[i]->faceRefs;
  return f >= 0 && f < (int32_t)v.size() ? v[f].c_str() : nullptr;
}
BS_API const char* bs_scene_edge_ref(bs_scene* s, int32_t i, int32_t e) {
  if (!s || i < 0 || i >= (int32_t)s->s->bodies.size()) return nullptr;
  auto& v = s->s->bodies[i]->edgeRefs;
  return e >= 0 && e < (int32_t)v.size() ? v[e].c_str() : nullptr;
}
BS_API int32_t bs_scene_face_info_json(bs_scene* s, int32_t i, int32_t f, char** out) {
  if (!s || i < 0 || i >= (int32_t)s->s->bodies.size()) return fail(BS_ERR_INVALID_ARG, "Индекс тела");
  auto& v = s->s->bodies[i]->faceInfo;
  if (f < 0 || f >= (int32_t)v.size()) return fail(BS_ERR_INVALID_ARG, "Индекс грани");
  if (out) *out = dupStr(v[f]);
  return ok();
}
BS_API int32_t bs_scene_datum_count(bs_scene* s) { return s ? (int32_t)s->s->datums.size() : 0; }
BS_API int32_t bs_scene_datum(bs_scene* s, int32_t i, bs_datum* out) {
  if (!s || !out || i < 0 || i >= (int32_t)s->s->datums.size()) return fail(BS_ERR_INVALID_ARG, "Индекс");
  *out = s->s->datums[i].d;
  return ok();
}
BS_API const char* bs_scene_datum_ref(bs_scene* s, int32_t i) {
  if (!s || i < 0 || i >= (int32_t)s->s->datums.size()) return nullptr;
  return s->s->datums[i].ref.c_str();
}
BS_API int32_t bs_scene_sketch_count(bs_scene* s) { return s ? (int32_t)s->s->sketches.size() : 0; }
BS_API int32_t bs_scene_sketch(bs_scene* s, int32_t i, bs_sketch_wire* out) {
  if (!s || !out || i < 0 || i >= (int32_t)s->s->sketches.size()) return fail(BS_ERR_INVALID_ARG, "Индекс");
  const SketchWire& w = s->s->sketches[i];
  out->feature_id = w.featureId;
  out->flags = w.flags;
  out->n_segments = (int32_t)w.kinds.size();
  out->positions = w.positions.data();
  out->seg_kind = w.kinds.data();
  return ok();
}

// ------------------------------------------------------------------ drawing views

namespace {
bool vec3(const json& j, double out[3]) {
  if (!j.is_array() || j.size() != 3) return false;
  for (int k = 0; k < 3; ++k) {
    if (!j[k].is_number()) return false;
    out[k] = j[k].get<double>();
  }
  return true;
}
double r4(double x) { return std::round(x * 1e4) / 1e4; }
static const auto polys = [](const std::vector<std::vector<double>>& v) -> json {
  json a = json::array();
  for (auto& p : v) {
    json q = json::array();
    for (double x : p) q.push_back(r4(x));
    a.push_back(std::move(q));
  }
  return a;
};
}  // namespace

BS_API int32_t bs_view_project(bs_doc* doc, const char* view_json, char** out_json) {
  if (!out_json) return fail(BS_ERR_INVALID_ARG, "out == NULL");
  json v = json::object();
  if (view_json && *view_json) {
    v = json::parse(view_json, nullptr, false);
    if (v.is_discarded() || !v.is_object()) return fail(BS_ERR_PARSE, "Неверный JSON вида");
  }
  geom::ViewParams vp;
  std::string name = v.value("view", "front");
  struct Preset {
    const char* name;
    double n[3], r[3];
  };
  static const Preset presets[] = {
      {"front", {0, -1, 0}, {1, 0, 0}},  {"back", {0, 1, 0}, {-1, 0, 0}},  {"top", {0, 0, 1}, {1, 0, 0}},
      {"bottom", {0, 0, -1}, {1, 0, 0}}, {"right", {1, 0, 0}, {0, 1, 0}},  {"left", {-1, 0, 0}, {0, -1, 0}},
      {"iso", {0.5773502691896258, -0.5773502691896258, 0.5773502691896258}, {0.7071067811865476, 0.7071067811865476, 0}}};
  if (v.contains("dir")) {
    double n[3], up[3] = {0, 0, 1};
    if (!vec3(v["dir"], n)) return fail(BS_ERR_INVALID_ARG, "dir: ожидается [x,y,z]");
    if (v.contains("up") && !vec3(v["up"], up)) return fail(BS_ERR_INVALID_ARG, "up: ожидается [x,y,z]");
    double l = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
    if (l < 1e-12) return fail(BS_ERR_INVALID_ARG, "dir: нулевой вектор");
    for (double& c : n) c /= l;
    // right = up x toViewer
    double r[3] = {up[1] * n[2] - up[2] * n[1], up[2] * n[0] - up[0] * n[2], up[0] * n[1] - up[1] * n[0]};
    if (std::sqrt(r[0] * r[0] + r[1] * r[1] + r[2] * r[2]) < 1e-9) {
      double alt[3] = {0, 1, 0};
      r[0] = alt[1] * n[2] - alt[2] * n[1], r[1] = alt[2] * n[0] - alt[0] * n[2], r[2] = alt[0] * n[1] - alt[1] * n[0];
    }
    for (int k = 0; k < 3; ++k) vp.toViewer[k] = n[k], vp.right[k] = r[k];
  } else {
    const Preset* p = nullptr;
    for (auto& x : presets)
      if (name == x.name) p = &x;
    if (!p) return fail(BS_ERR_INVALID_ARG, "view: front|back|top|bottom|left|right|iso или dir");
    for (int k = 0; k < 3; ++k) vp.toViewer[k] = p->n[k], vp.right[k] = p->r[k];
  }
  vp.hidden = v.value("hidden", true);
  vp.smooth = v.value("smooth", false);
  vp.deflection = v.value("deflection", 0.05);
  if (!(vp.deflection > 0)) return fail(BS_ERR_INVALID_ARG, "deflection > 0");
  if (v.contains("section") && v["section"].is_object()) {
    vp.section = true;
    const json& sj = v["section"];
    for (int k = 0; k < 3; ++k) vp.secNormal[k] = vp.toViewer[k];
    if (sj.contains("origin") && !vec3(sj["origin"], vp.secOrigin)) return fail(BS_ERR_INVALID_ARG, "section.origin");
    if (sj.contains("normal") && !vec3(sj["normal"], vp.secNormal)) return fail(BS_ERR_INVALID_ARG, "section.normal");
  }
  geom::Kernel* K = occt::kernel();
  if (!K) return fail(BS_ERR_NO_3D, occt::loadError());
  std::vector<geom::ShapeP> shapes;
  int32_t r = withDoc(doc, [&](Document& d) {
    auto all = d.shapes();
    if (v.contains("bodies") && v["bodies"].is_array() && !v["bodies"].empty()) {
      for (auto& b : v["bodies"]) {
        int64_t id = b.is_number_integer() ? b.get<int64_t>() : 0;
        auto it = all->find(id);
        if (it == all->end()) return fail(BS_ERR_NOT_FOUND, "Тело " + b.dump() + " не найдено");
        shapes.push_back(it->second);
      }
    } else {
      for (auto& [id, sh] : *all) shapes.push_back(sh);
    }
    return ok();
  });
  if (r != BS_OK) return r;
  if (shapes.empty()) return fail(BS_ERR_NOT_FOUND, "Нет тел");
  geom::ViewResult res;
  std::string err;
  bool good;
  {
    std::lock_guard<std::mutex> kl(occt::kernelMutex());
    good = K->project(shapes, vp, &res, nullptr, &err);
  }
  if (!good) return fail(BS_ERR_INVALID_ARG, err);
  double n[3] = {vp.toViewer[0], vp.toViewer[1], vp.toViewer[2]};
  double ln = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
  for (double& c : n) c /= ln;
  double rr[3] = {vp.right[0], vp.right[1], vp.right[2]};
  double dd = rr[0] * n[0] + rr[1] * n[1] + rr[2] * n[2];
  for (int k = 0; k < 3; ++k) rr[k] -= dd * n[k];
  double lr = std::sqrt(rr[0] * rr[0] + rr[1] * rr[1] + rr[2] * rr[2]);
  for (double& c : rr) c /= lr;
  double up[3] = {n[1] * rr[2] - n[2] * rr[1], n[2] * rr[0] - n[0] * rr[2], n[0] * rr[1] - n[1] * rr[0]};
  json sec = json::array();
  for (auto& reg : res.sectionRegions) {
    json o = json::array();
    for (double x : reg.outer) o.push_back(r4(x));
    sec.push_back({{"outer", o}, {"holes", polys(reg.holes)}});
  }
  json out = {{"u", {r4(rr[0]), r4(rr[1]), r4(rr[2])}},
              {"v", {r4(up[0]), r4(up[1]), r4(up[2])}},
              {"dir", {r4(n[0]), r4(n[1]), r4(n[2])}},
              {"bbox", {r4(res.bbox[0]), r4(res.bbox[1]), r4(res.bbox[2]), r4(res.bbox[3])}},
              {"visible", polys(res.visible)},
              {"hidden", polys(res.hidden)},
              {"smooth", polys(res.smooth)},
              {"smooth_hidden", polys(res.smoothHidden)},
              {"section", sec},
              {"center_marks", json::array()},
              {"center_lines", json::array()}};
  for (auto& m : res.centerMarks) out["center_marks"].push_back({r4(m[0]), r4(m[1]), r4(m[2])});
  for (auto& l : res.centerLines) out["center_lines"].push_back({r4(l[0]), r4(l[1]), r4(l[2]), r4(l[3])});
  *out_json = dupStr(out.dump());
  return ok();
}

// ------------------------------------------------------------------ export

BS_API int32_t bs_export_stl(bs_doc* doc, const char* path, const int64_t* body_ids, int32_t n,
                             const bs_stl_options* opts, int64_t* out_job_id) {
  if (!path || !*path) return fail(BS_ERR_INVALID_ARG, "path == NULL");
  if (n < 0 || (n > 0 && !body_ids)) return fail(BS_ERR_INVALID_ARG, "body_ids");
  if (!occt::kernel()) return fail(BS_ERR_NO_3D, occt::loadError());
  bs_stl_options o{1, BS_STL_NORMAL, 0, 0, 0, 0};
  if (opts) o = *opts;
  double lin, ang;
  switch (o.quality) {
    case BS_STL_COARSE: lin = 0.1, ang = 0.5; break;
    case BS_STL_NORMAL: lin = 0.05, ang = 0.35; break;
    case BS_STL_FINE: lin = 0.01, ang = 0.2; break;
    case BS_STL_CUSTOM:
      lin = o.linear_deflection, ang = o.angular_deflection;
      if (!(lin > 0) || !(ang > 0)) return fail(BS_ERR_INVALID_ARG, "linear/angular_deflection должны быть > 0");
      break;
    default: return fail(BS_ERR_INVALID_ARG, "quality");
  }
  if (o.units != 0 && o.units != 1) return fail(BS_ERR_INVALID_ARG, "units");
  double scale = o.units == 1 ? 1.0 / 25.4 : 1.0;
  return withDoc(doc, [&](Document& d) {
    auto all = d.shapes();
    std::vector<std::pair<int64_t, geom::ShapeP>> sel;
    if (n == 0) {
      auto glow = d.glowingBodies();
      for (auto& [id, s] : *all)
        if (!glow.count(id)) sel.push_back({id, s});
    } else {
      for (int32_t i = 0; i < n; ++i) {
        auto it = all->find(body_ids[i]);
        if (it == all->end()) return fail(BS_ERR_NOT_FOUND, "Тело " + std::to_string(body_ids[i]) + " не найдено");
        sel.push_back(*it);
      }
    }
    if (sel.empty()) return fail(BS_ERR_NOT_FOUND, "Нет тел для экспорта");
    std::string target = path;
    bool binary = o.binary != 0, perBody = o.per_body_files != 0;
    int64_t id = d.startJob([=](Job& job, const std::function<bool(double)>& progress) -> int32_t {
      geom::Kernel* K = occt::kernel();
      std::lock_guard<std::mutex> kl(occt::kernelMutex());
      std::string err;
      if (!perBody) {
        std::vector<geom::ShapeP> v;
        for (auto& p : sel) v.push_back(p.second);
        return K->writeStl(v, target, binary, lin, ang, scale, progress, &err) ? BS_OK
               : job.cancel ? BS_ERR_CANCELLED : BS_ERR_IO;
      }
      std::error_code ec;
      std::filesystem::create_directories(u8path(target), ec);
      for (size_t k = 0; k < sel.size(); ++k) {
        std::string file = target + "/body_" + std::to_string(sel[k].first) + ".stl";
        auto sub = [&](double x) { return progress((k + x) / sel.size()); };
        if (!K->writeStl({sel[k].second}, file, binary, lin, ang, scale, sub, &err))
          return job.cancel ? BS_ERR_CANCELLED : BS_ERR_IO;
      }
      return BS_OK;
    });
    if (out_job_id) *out_job_id = id;
    return ok();
  });
}
BS_API int32_t bs_export_3mf(bs_doc* doc, const char* path, const int64_t* body_ids, int32_t n,
                             const bs_stl_options* opts, int64_t* out_job_id) {
  if (!path || !*path) return fail(BS_ERR_INVALID_ARG, "path == NULL");
  if (n < 0 || (n > 0 && !body_ids)) return fail(BS_ERR_INVALID_ARG, "body_ids");
  if (!occt::kernel()) return fail(BS_ERR_NO_3D, occt::loadError());
  bs_stl_options o{1, BS_STL_NORMAL, 0, 0, 0, 0};
  if (opts) o = *opts;
  double lin = 0.05, ang = 0.35;
  if (o.quality == BS_STL_COARSE) lin = 0.1, ang = 0.5;
  else if (o.quality == BS_STL_FINE) lin = 0.01, ang = 0.2;
  else if (o.quality == BS_STL_CUSTOM) lin = o.linear_deflection, ang = o.angular_deflection;
  else if (o.quality != BS_STL_NORMAL) return fail(BS_ERR_INVALID_ARG, "quality");
  if (!(lin > 0) || !(ang > 0)) return fail(BS_ERR_INVALID_ARG, "linear/angular_deflection должны быть > 0");
  return withDoc(doc, [&](Document& d) {
    auto all = d.shapes();
    std::vector<int64_t> want = ids(body_ids, n);
    if (want.empty()) {
      auto glow = d.glowingBodies();
      for (auto& b : d.scene()->bodies)
        if (!(b->flags & (BS_BODY_PREVIEW | BS_BODY_PREVIEW_CUT)) && !glow.count(b->bodyId)) want.push_back(b->bodyId);
    }
    struct Item {
      int64_t id;
      std::string name;
      geom::ShapeP shape;
    };
    std::vector<Item> sel;
    for (int64_t id : want) {
      auto it = all->find(id);
      if (it == all->end()) return fail(BS_ERR_NOT_FOUND, "Тело " + std::to_string(id) + " не найдено");
      Feature* f = d.feature(bodyOwnerFeature(id));
      sel.push_back({id, f ? f->name : "Body " + std::to_string(id), it->second});
    }
    if (sel.empty()) return fail(BS_ERR_NOT_FOUND, "Нет тел для экспорта");
    std::string target = path, title = d.name();
    auto rules = d.resolvedPaint();
    std::set<uint32_t> used = {0};
    for (auto& r : rules->rules) used.insert(r.rgba);
    if (used.size() > 17) return fail(BS_ERR_INVALID_ARG, "Больше 16 цветов: слайсеры столько не поддерживают");
    int64_t id = d.startJob([=](Job& job, const std::function<bool(double)>& progress) -> int32_t {
      std::vector<io::PrintBody> bodies;
      {
        geom::Kernel* K = occt::kernel();
        std::lock_guard<std::mutex> kl(occt::kernelMutex());
        for (auto& s : sel) {
          if (!progress(0.5 * bodies.size() / sel.size())) return BS_ERR_CANCELLED;
          io::PrintBody b;
          b.id = s.id;
          b.name = s.name;
          K->mesh(s.shape, lin, ang, &b.mesh);
          b.faceNames = K->faceNames(s.shape);
          bodies.push_back(std::move(b));
        }
      }
      std::string err;
      return io::write3mf(target, title, bodies, *rules, progress, &err) ? BS_OK
             : job.cancel ? BS_ERR_CANCELLED : BS_ERR_IO;
    });
    if (out_job_id) *out_job_id = id;
    return ok();
  });
}

// ------------------------------------------------------------------ painting

BS_API int32_t bs_doc_paint_set_json(bs_doc* doc, const char* rules_json) {
  json j;
  if (!parseJson(rules_json, &j)) return BS_ERR_PARSE;
  if (j.is_null()) j = json::array();
  return withDoc(doc, [&](Document& d) { return done(d.setPaint(j)); });
}
BS_API int32_t bs_doc_distance(bs_doc* doc, const char* a, const char* b, double* out) {
  if (!a || !b || !out) return fail(BS_ERR_INVALID_ARG, "NULL");
  if (!doc || !doc->d) return fail(BS_ERR_INVALID_ARG, "doc == NULL");
  Status s = doc->d->distance(a, b, out);
  return s.ok() ? ok() : fail(s);
}

BS_API int32_t bs_doc_paint_json(bs_doc* doc, char** out) {
  return withDoc(doc, [&](Document& d) { return outJson(d.paintJson(), out); });
}

// ------------------------------------------------------------------ light and shadow

BS_API int32_t bs_scene_lights_json(bs_scene* s, char** out) {
  if (!s) return fail(BS_ERR_INVALID_ARG, "scene == NULL");
  json a = json::array();
  for (auto& l : s->s->lights) a.push_back(light::lightJson(*l));
  return outJson(a, out);
}

BS_API int32_t bs_shadow_compute(bs_scene* s, const char* request, bs_shadow** out) {
  if (!s || !out) return fail(BS_ERR_INVALID_ARG, "scene / out == NULL");
  json q;
  if (!parseJson(request, &q, false)) return BS_ERR_PARSE;
  if (!q.is_object()) return fail(BS_ERR_INVALID_ARG, "Запрос тени должен быть объектом JSON");
  const Scene& sc = *s->s;
  try {
    std::vector<const light::Light*> lights;
    if (q.contains("lights") && !q["lights"].is_null()) {
      for (int64_t id : q["lights"].get<std::vector<int64_t>>()) {
        const light::Light* found = nullptr;
        for (auto& l : sc.lights)
          if (l->id == id) found = l.get();
        if (!found) return fail(BS_ERR_NOT_FOUND, "Источник света " + std::to_string(id) + " не найден");
        lights.push_back(found);
      }
    } else {
      for (auto& l : sc.lights)
        if (l->on) lights.push_back(l.get());
    }
    if (lights.empty()) return fail(BS_ERR_NOT_FOUND, "В модели нет включённых источников света");
    Frame f = lights[0]->screen;
    if (q.contains("screen") && !q["screen"].is_null()) {
      const json& j = q["screen"];
      double x[3], y[3];
      if (!j.is_object() || !vec3(j.value("origin", json()), f.o) || !vec3(j.value("x", json()), x) ||
          !vec3(j.value("y", json()), y))
        return fail(BS_ERR_INVALID_ARG, "screen: ожидается {origin, x, y}");
      double lx = std::sqrt(x[0] * x[0] + x[1] * x[1] + x[2] * x[2]);
      if (lx < 1e-12) return fail(BS_ERR_INVALID_ARG, "screen: нулевая ось x");
      for (double& c : x) c /= lx;
      double k = x[0] * y[0] + x[1] * y[1] + x[2] * y[2];
      for (int i = 0; i < 3; ++i) y[i] -= k * x[i];
      double ly = std::sqrt(y[0] * y[0] + y[1] * y[1] + y[2] * y[2]);
      if (ly < 1e-12) return fail(BS_ERR_INVALID_ARG, "screen: оси x и y параллельны");
      for (double& c : y) c /= ly;
      for (int i = 0; i < 3; ++i) f.x[i] = x[i], f.y[i] = y[i];
      f.n[0] = x[1] * y[2] - x[2] * y[1], f.n[1] = x[2] * y[0] - x[0] * y[2], f.n[2] = x[0] * y[1] - x[1] * y[0];
    }
    std::vector<int64_t> only;
    if (q.contains("bodies") && !q["bodies"].is_null()) only = q["bodies"].get<std::vector<int64_t>>();
    auto occ = light::occluders(sc, only);
    double r[4];
    if (q.contains("rect") && !q["rect"].is_null()) {
      auto v = q["rect"].get<std::vector<double>>();
      if (v.size() != 4 || !(v[2] > v[0]) || !(v[3] > v[1]))
        return fail(BS_ERR_INVALID_ARG, "rect: ожидается [u0, v0, u1, v1]");
      std::copy(v.begin(), v.end(), r);
    } else {
      light::autoRect(occ, lights, f, r);
    }
    int px = q.value("pixels", 1024), samples = q.value("samples", 128);
    if (px < 0 || px > 8192 || samples < 1 || samples > 4096)
      return fail(BS_ERR_INVALID_ARG, "pixels: 0-8192, samples: 1-4096");
    auto res = std::make_unique<bs_shadow>();
    double U = r[2] - r[0], V = r[3] - r[1], step = std::max(U, V) / std::max(px, 1);
    if (px > 0) {
      res->map = light::shadowMap(sc, occ, lights, f, r, std::max(1, (int)std::lround(U / step)),
                                  std::max(1, (int)std::lround(V / step)), samples);
    } else {
      res->map.frame = f;
      std::copy(r, r + 4, res->map.rect);
    }
    int op = q.value("outline_pixels", 0);
    if (op < 0 || op > 16384) return fail(BS_ERR_INVALID_ARG, "outline_pixels: 0-16384");
    if (op > 0) {
      json a = json::array();
      for (auto* l : lights) {
        double tol = 0;
        json regions = json::array();
        for (auto& g : light::shadowOutline(occ, *l, f, r, op, &tol))
          regions.push_back({{"outer", g.outer}, {"holes", g.holes}});
        a.push_back({{"light", l->id}, {"tolerance", tol}, {"regions", regions}});
      }
      res->outline = a.dump();
    }
    *out = res.release();
    return ok();
  } catch (const json::exception& e) {
    return fail(BS_ERR_INVALID_ARG, std::string("Запрос тени: ") + e.what());
  } catch (const std::bad_alloc&) {
    return fail(BS_ERR_INTERNAL, "Не хватило памяти для расчёта тени");
  }
}
BS_API int32_t bs_shadow_get(bs_shadow* s, bs_shadow_info* out) {
  if (!s || !out) return fail(BS_ERR_INVALID_ARG, "shadow / out == NULL");
  const Frame& f = s->map.frame;
  for (int k = 0; k < 3; ++k) out->plane[k] = f.o[k], out->plane[3 + k] = f.x[k], out->plane[6 + k] = f.y[k], out->plane[9 + k] = f.n[k];
  std::copy(s->map.rect, s->map.rect + 4, out->rect);
  out->w = s->map.w, out->h = s->map.h;
  out->lux = s->map.lux.empty() ? nullptr : s->map.lux.data();
  out->open_lux = s->map.open.empty() ? nullptr : s->map.open.data();
  out->outline_json = s->outline.empty() ? nullptr : s->outline.c_str();
  return ok();
}
BS_API void bs_shadow_free(bs_shadow* s) { delete s; }

BS_API bs_light_tracer* bs_light_tracer_new(bs_scene* s) {
  if (!s) return nullptr;
  return new bs_light_tracer{std::make_unique<light::Tracer>(s->s)};
}
BS_API void bs_light_tracer_free(bs_light_tracer* t) { delete t; }
BS_API int32_t bs_light_tracer_options(bs_light_tracer* t, const char* text) {
  if (!t) return fail(BS_ERR_INVALID_ARG, "tracer == NULL");
  json q;
  if (!parseJson(text, &q, false)) return BS_ERR_PARSE;
  try {
    light::TraceOptions o;
    for (auto& r : q.value("selected", json::array())) o.selected.insert(r.get<std::string>());
    o.exposure = std::clamp(q.value("exposure", o.exposure), 0.001, 1000.0);
    o.ambient = std::clamp(q.value("ambient", o.ambient), 0.0, 1.0);
    o.screens = q.value("screens", true);
    t->t->setOptions(std::move(o));
  } catch (const json::exception& e) {
    return fail(BS_ERR_INVALID_ARG, std::string("Настройки света: ") + e.what());
  }
  return ok();
}
BS_API int32_t bs_light_tracer_start(bs_light_tracer* t, const bs_gpu_view* view, int32_t w, int32_t h, int32_t quality,
                                     uint8_t* rgba, bs_light_done_cb done, void* user, int64_t token) {
  if (!t || !view || !rgba || !done || w < 1 || h < 1) return fail(BS_ERR_INVALID_ARG, "bs_light_tracer_start");
  t->t->start(*view, w, h, quality, rgba, [=](int32_t st) { done(user, token, st); });
  return ok();
}

BS_API int32_t bs_job_cancel(int64_t job_id) {
  return Document::cancelJob(job_id) ? ok() : fail(BS_ERR_NOT_FOUND, "Задача не найдена или уже завершена");
}

#include "capi_image.inc"

}  // extern "C"
