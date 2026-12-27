// Document: timeline of features, parameter table, undo/redo, recompute
// thread and scene publishing.
#pragma once

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "doc/scene.h"
#include "occt/geom_api.h"
#include "params/params.h"
#include "sketch/sketch.h"
#include "util/json.h"

namespace bs {

constexpr int32_t kFormatVersion = 1;
extern const char* kAppVersion;

// Feature that created a body id (split_body pieces past the second use a
// derived id: 2^40 + feature id * 1024 + k).
inline int64_t bodyOwnerFeature(int64_t bodyId) {
  return bodyId >= (int64_t(1) << 40) ? (bodyId - (int64_t(1) << 40)) / 1024 : bodyId;
}

struct Feature {
  int64_t id = 0;
  std::string type;
  std::string name;
  bool suppressed = false;
  bool visible = true;                 // display only; no effect on the model
  int32_t schema = 1;
  json params = json::object();       // numeric fields stored as {"param": id}
  std::unique_ptr<sk::Sketch> sketch; // type == "sketch"
  // computed
  std::string status = "dirty";
  std::string message;
  std::vector<int64_t> bodies;
  Frame frame;                         // sketch plane / datum plane
  bool frameOk = false;
  json refs = json::array();           // last recompute: state of every ref in params
  json refHints = json::object();      // ref -> geometric hint (saved, see refs.cpp)
};

namespace paint {
struct Resolved;
}

class Document;
struct ComputeCache;  // recompute.cpp
struct PreviewReq;
struct PublishedStates;
struct FileCache;      // compute_cache.h
struct SeedFile;
struct CacheBytes;

// Background job (STL export). Cancel flag is polled by the job.
struct Job {
  int64_t id = 0;
  std::atomic<bool> cancel{false};
};
using BodyShapes = std::map<int64_t, geom::ShapeP>;

// An open sketch editing session.
struct SketchSession {
  Document* doc = nullptr;
  int64_t featureId = 0;
  json featureBefore;                 // feature json at open
  std::map<int64_t, json> paramsBefore;  // whole param table at open
};

class Document {
 public:
  explicit Document(const json& options);
  ~Document();

  std::recursive_mutex mu;

  int64_t docId() const { return docId_; }
  uint64_t revision() const { return revision_; }
  bool dirty() const { return dirty_; }
  void setDirty(bool d) { dirty_ = d; }
  bool readOnly() const { return readOnly_; }
  void setReadOnly(bool r) { readOnly_ = r; }

  ParamTable& params() { return params_; }
  const std::vector<std::unique_ptr<Feature>>& features() const { return features_; }
  Feature* feature(int64_t id);
  int32_t indexOf(int64_t id) const;
  int32_t rollback() const { return rollback_; }
  LengthUnit units() const { return params_.units(); }
  int64_t allocId() { return nextId_++; }

  // ---- info
  json infoJson() const;
  Status setInfo(const json& patch);
  std::string name() const { return name_; }

  // ---- timeline (each call = one undo step unless inside a group)
  Status addFeature(const std::string& type, const json& params, int64_t* outId);
  Status updateFeature(int64_t id, const json& params);
  Status deleteFeature(int64_t id);
  Status renameFeature(int64_t id, const std::string& name);
  Status suppressFeature(int64_t id, bool s);
  Status setFeatureVisible(int64_t id, bool visible);
  Status moveFeature(int64_t id, int32_t newIndex);
  Status moveRange(int64_t id, int32_t* mn, int32_t* mx);
  Status setRollback(int32_t index);
  // Replace a ref string in the params of one feature (id) or all (id 0); "" removes it from lists.
  Status replaceRef(int64_t id, const std::string& oldRef, const std::string& newRef, int32_t* count);
  Status featureRefs(int64_t id, json* out) const;
  json timelineJson() const;
  Status featureJson(int64_t id, json* out) const;

  // ---- painting (rules: docs/ffi-api.md, "Покраска"); one undo step
  Status setPaint(const json& rules);
  json paintJson();
  // Call under mu. References are looked up in `base`, vertices in `points`.
  std::shared_ptr<const paint::Resolved> resolvedPaint(const Scene& base, const std::map<std::string, double>& points) const;
  std::shared_ptr<const paint::Resolved> resolvedPaint();  // against the last computed model
  // Distance between two references: "body:", "face:", "edge:", "vertex:".
  Status distance(const std::string& a, const std::string& b, double* out);

  // ---- params (one undo step each)
  Status paramAdd(const std::string& name, const std::string& expr, const std::string& comment, int64_t* out);
  Status paramSetExpr(int64_t id, const std::string& expr);
  Status paramRename(int64_t id, const std::string& name);
  Status paramSetComment(int64_t id, const std::string& c);
  Status paramDelete(int64_t id, bool force);
  json paramsJson() const;
  json paramUsages(int64_t id) const;

  // ---- undo
  Status undo();
  Status redo();
  json undoStateJson() const;
  Status beginGroup(const std::string& label);
  Status endGroup();
  // Undo/redo stacks for the .bsk "history/undo.json" entry (last `limit` steps each).
  json historyJson(size_t limit) const;
  // Restores stacks saved by historyJson (call right after fromJson).
  Status restoreHistory(const json& j);
  int32_t historyLimit = 50;  // steps saved into .bsk (0 = none)

  // ---- sketch sessions
  Status openSketch(int64_t featureId, SketchSession** out);
  Status closeSketch(SketchSession* s, bool commit);
  SketchSession* session() { return session_.get(); }
  // Read-only snapshot of a sketch's committed state (owned copy).
  Status sketchCommitted(int64_t featureId, std::unique_ptr<sk::Sketch>* out);
  // Call after any edit through a session (marks revision/dirty, events).
  void sessionEdited();

  // ---- scene
  std::shared_ptr<const Scene> scene();
  // B-rep bodies of the last published scene (body id -> shape).
  std::shared_ptr<const BodyShapes> shapes();
  // Bodies turned into light sources: not physical, left out of "export all".
  std::set<int64_t> glowingBodies();
  void requestRecompute();
  // Lightweight preview (tool body only, coarse mesh) shown on top of the scene.
  Status preview(const std::string& type, const json& params, int64_t replaceId, int64_t* token);
  void previewClear();
  // Scene as it was right before a feature (from the last recompute; no undo, no recompute).
  Status sceneBefore(int64_t featureId, std::shared_ptr<const Scene>* out);
  // B-rep bodies right before a feature (from the last recompute).
  Status bodiesBefore(int64_t featureId, std::map<int64_t, geom::ShapeP>* out);
  // Bodies of the computed model at the timeline marker.
  Status currentBodies(std::map<int64_t, geom::ShapeP>* out);
  // Geometry cache for .bsk: published states if they match the document now.
  std::shared_ptr<const PublishedStates> cacheSnapshot();
  // Cache of the opened .bsk: meshes shown at once, the rest taken by the
  // first recompute.
  void seedFromFile(std::unique_ptr<SeedFile> seed);
  // cache/ entries of the opened file (see FileCache); set by the loader.
  std::shared_ptr<const FileCache> fileCache;
  // Last serialized cache (saves reuse it while the model is unchanged).
  std::shared_ptr<const CacheBytes> cacheBytes();
  void setCacheBytes(std::shared_ptr<const CacheBytes> b);
  // Serializes saves of this document (one temp file, newest snapshot last).
  std::mutex saveMu;
  // Sketch plane: last computed frame, or resolved now for datum planes.
  Status numericParams(const std::string& type, const json& in, int64_t replaceId, json* out);
  Status pictures(const json& extra, int64_t extraId, json* out);
  bool sketchFrame(int64_t featureId, Frame* out, std::string* err) const;

  // ---- background jobs: fn runs on its own thread, returns a bs_status.
  // BS_EV_JOB_PROGRESS / BS_EV_JOB_DONE are posted for it.
  int64_t startJob(std::function<int32_t(Job&, const std::function<bool(double)>&)> fn);
  static bool cancelJob(int64_t id);

  // ---- persistence
  json toJson() const;
  Status fromJson(const json& j);
  std::vector<uint8_t> thumbnail;
  std::map<std::string, std::vector<uint8_t>> extraEntries;  // unknown .bsk entries, preserved

  // ---- events (flushed outside the lock by the C API)
  void post(int32_t ev, int64_t a, int64_t b);
  void flushEvents();

  // Sketch plane frame for a ref ("origin/xy", "feature:<id>").
  bool resolvePlane(const std::string& ref, int32_t beforeIndex, Frame* out, std::string* err) const;
  bool planeFrame(const Feature& f, int32_t index, Frame* out, std::string* err) const;

 private:
  int64_t docId_;
  std::string name_;
  ParamTable params_;
  std::vector<std::unique_ptr<Feature>> features_;
  int32_t rollback_ = -1;
  json paint_ = json::array();
  int64_t nextId_ = 1;
  uint64_t revision_ = 0;
  uint64_t computedRev_ = 0;  // revision of the last published recompute

 public:
  uint64_t computedRevision() const { return computedRev_; }

 private:
  bool dirty_ = false;
  bool readOnly_ = false;

  // undo
  struct Change {
    enum Kind { FeatureC, ParamC, MetaC } kind;
    int64_t id;
    json before, after;  // null = absent
  };
  struct Tx {
    std::string label;
    std::vector<Change> changes;
  };
  std::vector<Tx> undo_, redo_;
  int groupDepth_ = 0;
  std::optional<Tx> open_;
  std::map<int64_t, json> touchedF_, touchedP_;
  bool touchedMeta_ = false;
  json metaBefore_;
  void beginTx(const std::string& label);
  void touchFeature(int64_t id);
  void touchParam(int64_t id);
  void touchAllParams();
  void touchMeta();
  void commitTx();
  void abortTx();
  void applyChanges(const std::vector<Change>& ch, bool useBefore);
  json featureToJson(const Feature& f) const;
  std::unique_ptr<Feature> featureFromJson(const json& j);
  json metaJson() const;
  void applyMeta(const json& j);
  void edited();  // revision++, dirty, recompute, DOC_CHANGED

  // features
  Status bindParams(Feature& f, const json& in, bool update);
  json expandParams(const Feature& f) const;
  std::set<int64_t> featureDeps(const Feature& f) const;
  std::string uniqueFeatureName(const std::string& type) const;
  void resolveSketchesAfterParamChange(const std::map<int64_t, double>& before);
  std::map<int64_t, double> paramValues() const;

  std::unique_ptr<SketchSession> session_;

  // compute thread
  std::thread worker_;
  std::mutex wmu_;
  std::condition_variable wcv_;
  bool wDirty_ = false;
  bool wStop_ = false;
  std::mutex sceneMu_;
  std::shared_ptr<const Scene> scene_;      // base + preview overlay
  std::shared_ptr<const Scene> baseScene_;  // last recompute
  std::vector<std::shared_ptr<const BodyMesh>> overlay_;
  std::shared_ptr<const light::Light> overlayLight_;  // light being placed or edited (id 0 = new)
  std::shared_ptr<const paint::Resolved> paintNow_;  // sceneMu_
  std::map<std::string, double> paintPoints_;        // z of the vertices used by rules; sceneMu_
  struct PaintedMesh {
    std::shared_ptr<const BodyMesh> src, out;  // out == nullptr: nothing painted
    std::string key;
  };
  std::map<const BodyMesh*, PaintedMesh> painted_;  // sceneMu_
  void paintSceneLocked(Scene& sc);                 // sceneMu_ held
  bool replaceInPaint(const std::string& name, const std::string& with);
  std::shared_ptr<const BodyShapes> shapes_;
  std::shared_ptr<const PublishedStates> published_;  // sceneMu_
  std::unique_ptr<PreviewReq> pendingPreview_;  // wmu_
  int64_t previewToken_ = 0;                    // wmu_
  void publishSceneLocked();
  // Drops bodies / sketch wires / datums of hidden features (call under mu).
  void filterHiddenLocked(Scene& sc) const;                    // sceneMu_ held
  void runPreview();
  uint64_t sceneVersion_ = 0;
  std::unique_ptr<ComputeCache> cache_;  // worker thread only
  std::unique_ptr<SeedFile> seed_;  // mu; taken by the worker
  std::mutex cacheBytesMu_;
  std::shared_ptr<const CacheBytes> cacheBytes_;
  void workerLoop();
  void recompute();
  bool recomputeAborted();

  std::mutex jobsMu_;
  std::vector<std::thread> jobThreads_;
  std::vector<std::shared_ptr<Job>> jobs_;

  std::mutex evMu_;
  std::vector<std::array<int64_t, 3>> events_;
};

// Global event callback (set by the C API).
using EventCb = void (*)(void* user, int32_t ev, int64_t doc, int64_t a, int64_t b);
void setEventCallback(EventCb cb, void* user);

}  // namespace bs
