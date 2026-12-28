// Internal: recompute cache and helpers shared by document.cpp / recompute.cpp.
#pragma once

#include <cstdint>
#include <array>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <vector>

#include "doc/scene.h"
#include "occt/geom_api.h"
#include "util/json.h"

namespace bs {

// Numeric (expression) fields per feature type: JSON pointer -> dimension.
const std::map<std::string, std::map<std::string, int32_t>>& exprFields();
// Default params of a feature type (null for unknown types).
json defaultsFor(const std::string& type);

struct WireSeg {
  double u0, v0, u1, v1;
  uint8_t kind;
};

// Everything the geometry step needs about one feature, copied under the lock.
struct FIn {
  int64_t id = 0;
  std::string type, name;
  std::string preStatus, preMessage;  // set: feature is not computed
  json p;                             // params, numeric fields as numbers (mm / rad)
  // sketch
  std::string plane;
  std::vector<sk::Region> regions;
  std::vector<WireSeg> wire;
  std::map<int64_t, std::array<double, 4>> lines;  // line entity -> x1 y1 x2 y2
  std::map<int64_t, std::array<double, 2>> points;  // standalone point entity -> x y
  std::map<int64_t, std::array<double, 5>> arcs;   // arc/circle entity -> cx cy r a0 a1 (circle: 0, 2pi)
  int32_t solveStatus = 0;
  std::vector<std::pair<int64_t, std::string>> externals;  // projected curves -> source edge (0.27)
  bool editing = false;
  std::string keyText;
  json hints;  // ref -> where it was when it last resolved (refs.cpp), not part of keyText
};

struct PreviewReq {
  int64_t token = 0;
  FIn in;
  int64_t baseFeature = 0;  // model state after this feature (0 = empty)
  std::string operation;    // original operation (cut -> red preview)
};

// "face:<body>/<name|index>" / "edge:<body>/<name|index>" -> body id + index.
// Names are matched exactly, then by base name (without "#k").
bool resolveSubRef(geom::Kernel* K, const std::map<int64_t, geom::ShapeP>& bodies, const std::string& ref,
                   const char* kind, int64_t* body, int* index, std::string* err);
// Projection of a model edge onto a sketch plane (bs_sk_project_edges and live
// projections): kind 0 line (x1 y1 x2 y2), 1 circle (cx cy r), 2 arc (x1 y1 xm ym x2 y2).
// Caller holds the kernel mutex.
bool projectEdge(geom::Kernel* K, const std::map<int64_t, geom::ShapeP>& bodies, const Frame& fr,
                 const std::string& ref, int* kind, std::vector<double>* g, std::string* err);
// Is this a face/edge ref (any key)?
bool isSubRef(const std::string& ref, const char* kind);

// Model state between features while recomputing.
struct ModelState {
  std::map<int64_t, geom::ShapeP> bodies;   // body id -> shape
  std::map<int64_t, Frame> planes;          // plane feature id -> frame
  std::map<int64_t, Frame> sketchFrames;    // sketch feature id -> frame
  std::map<int64_t, std::array<double, 6>> axes;   // axis feature id -> origin, direction
  std::map<int64_t, std::array<double, 3>> points; // point feature id -> position
  std::set<int64_t> supports;               // break-away supports (may hold ids of bodies already gone)
};

// Light sources before a feature: feature id -> resolved light. Kept apart from
// ModelState, so moving a light rebuilds only the features that refer to it.
using LightMap = std::map<int64_t, std::shared_ptr<const light::Light>>;

struct FeatureOut {
  std::string status = "ok";
  std::string message;
  std::vector<int64_t> bodies;
  Frame frame;
  bool frameOk = false;
  json refs;   // [{"path", "ref", "state": ok|healed|broken|unknown, "now"?}]
  json hints;  // ref -> hint (refs that resolved before this feature ran)
  std::shared_ptr<const light::Light> light;  // type "light" (0.32); not in the .bsk cache
  std::map<int64_t, sk::Sketch::ExtUpdate> ext;  // sketch: where each projection's edge is now
};

struct ComputeCache {
  struct Entry {
    uint64_t key = 0;
    ModelState after;
    FeatureOut out;
  };
  std::map<int64_t, Entry> byFeature;
  bool noSupports = false;  // read from a file that does not say which bodies are supports
  std::shared_ptr<const std::vector<FIn>> lastPlan;  // sketches for previews
  struct MeshEntry {
    geom::ShapeP shape;  // keeps the key pointer alive
    std::shared_ptr<const BodyMesh> mesh;
  };
  std::map<std::pair<const geom::Shape*, int64_t>, MeshEntry> meshes;
};

// cache/ entries of the opened .bsk, kept to write them back unchanged (and
// without compressing them again) while the model still matches the file.
struct FileCache {
  struct Part {
    std::string data;      // uncompressed
    std::string deflated;  // raw deflate stream from the file ("" = compress again)
    uint32_t crc = 0;      // crc32 of data
  };
  Part states, brep, meshes;
};

// A display mesh from cache/meshes.bin and the index of its shape in shapes.brep.
struct CachedMesh {
  uint32_t shape = 0;
  std::shared_ptr<BodyMesh> mesh;
};
bool parseCacheMeshes(const std::string& bin, std::vector<CachedMesh>* out);

// Taken by the first recompute after open: the BRep is parsed there, on the
// compute thread, not in bs_doc_open.
struct SeedFile {
  std::shared_ptr<const FileCache> file;
  std::vector<CachedMesh> meshes;
};

// Published with each scene: model state after every computed feature and
// the display meshes, for "scene before feature X" queries from any thread.
struct PublishedStates {
  std::map<int64_t, ModelState> after;
  std::map<int64_t, ComputeCache::Entry> entries;  // for the .bsk geometry cache
  std::map<std::pair<const geom::Shape*, int64_t>, ComputeCache::MeshEntry> meshes;
  bool sameAsFile = false;  // everything came from the opened file's cache, unchanged
};

// Serialized cache of one PublishedStates (reused by later saves).
struct CacheBytes {
  std::shared_ptr<const PublishedStates> pub;
  std::string states, brep, meshes;
};

// .bsk geometry cache: computed feature states <-> JSON + BRep text, plus the
// display meshes of those shapes (binary, optional: missing ones are rebuilt).
bool cacheToBsk(geom::Kernel* K, const PublishedStates& pub, std::string* statesJson, std::string* brep,
                std::string* meshes);
bool cacheFromBsk(geom::Kernel* K, const std::string& statesJson, const std::string& brep,
                  const std::vector<CachedMesh>& meshes, ComputeCache* out);

// ---- reference healing (refs.cpp)
struct RefCtx {
  geom::Kernel* K;
  const ModelState& st;
  const std::map<int64_t, const FIn*>& sketches;
  double tol3d = -1;
  double modelTol();
};
// sketch:/face:/edge:/vertex: strings inside params: (JSON pointer, ref).
std::vector<std::pair<std::string, std::string>> collectRefs(const json& p);
int refResolves(RefCtx& c, const std::string& ref);  // 1 yes, 0 no, -1 cannot tell (no 3D)
json refHint(RefCtx& c, const std::string& ref);     // null: not resolvable
std::string refHeal(RefCtx& c, const std::string& ref, const json& hint);  // "" = nothing matches
// Rewrites broken refs in p that a hint finds again. report/newHints as in FeatureOut.
bool healRefs(RefCtx& c, json& p, const json& hints, json* report, json* newHints);

std::shared_ptr<BodyMesh> buildBodyMesh(geom::Kernel* K, const geom::ShapeP& shape, int64_t bodyId);

}  // namespace bs
