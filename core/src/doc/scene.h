// Immutable render snapshot published by the compute thread.
#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "bluesketch.h"

namespace bs {

struct BodyMesh {
  int64_t bodyId = 0;
  uint32_t flags = BS_BODY_VISIBLE;
  uint32_t color = 0xB0B8C8FF;
  std::vector<float> positions, normals;
  std::vector<uint32_t> indices;
  std::vector<int32_t> triFace;
  std::vector<uint32_t> triColor;  // painted colour per triangle, 0 = body colour; empty = not painted
  std::vector<float> edgePositions;
  std::vector<int32_t> segEdge;
  int32_t nFaces = 0, nEdges = 0;
  double bbox[6] = {0, 0, 0, 0, 0, 0};
  std::string ref;
  std::vector<std::string> faceRefs, edgeRefs;
  std::vector<std::string> faceInfo;  // JSON per face
};

struct DatumItem {
  bs_datum d{};
  std::string ref;
};

struct SketchWire {
  int64_t featureId = 0;
  uint32_t flags = 1;
  std::vector<float> positions;
  std::vector<uint8_t> kinds;
};

struct Scene {
  uint64_t version = 0;
  std::vector<std::shared_ptr<const BodyMesh>> bodies;  // shared with the mesh cache
  std::vector<DatumItem> datums;
  std::vector<SketchWire> sketches;
};

// What a bs_scene* points to: a strong reference.
struct SceneHandle {
  std::shared_ptr<const Scene> scene;
};

// 3D frame of a sketch plane.
struct Frame {
  double o[3] = {0, 0, 0};
  double x[3] = {1, 0, 0};
  double y[3] = {0, 1, 0};
  double n[3] = {0, 0, 1};
  void toWorld(double u, double v, double out[3]) const {
    for (int k = 0; k < 3; ++k) out[k] = o[k] + u * x[k] + v * y[k];
  }
};

}  // namespace bs
