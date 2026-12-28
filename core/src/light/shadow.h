// Shadows of the model on a flat screen (0.32).
//
// Every part of the emitter projects all triangles of the model onto the
// plane; what they cover gets no light from that part. No rays are sampled
// and nothing is offset, so a shadow edge is exact to a pixel, and the soft
// edge has as many steps as the emitter has parts.
#pragma once

#include <memory>
#include <vector>

#include "doc/scene.h"
#include "light/light.h"

namespace bs::light {

// Triangles that block light: every body except glowing ones, previews and
// break-away supports (they are gone when the lamp is lit), plus the holders
// of the lights.
struct Occluders {
  std::vector<double> pos;  // xyz
  std::vector<uint32_t> tri;
};
// `bodies`: only these bodies, supports too if named (empty = all).
Occluders occluders(const Scene& sc, const std::vector<int64_t>& bodies = {});

struct ShadowMap {
  Frame frame;                      // the screen
  double rect[4] = {0, 0, 0, 0};    // u0 v0 u1 v1 in screen coordinates, mm
  int w = 0, h = 0;                 // row 0 is at v0; pixel centres at (i + 0.5)
  std::vector<float> lux;           // with the model
  std::vector<float> open;          // the same lights without the model
};

// Where the shadows of these lights land on the plane, with a margin.
void autoRect(const Occluders& occ, const std::vector<const Light*>& lights, const Frame& screen, double rect[4]);

// lights: all shine at once. samples: parts of each emitter (point sources use one).
ShadowMap shadowMap(const Scene& sc, const Occluders& occ, const std::vector<const Light*>& lights, const Frame& screen,
                    const double rect[4], int w, int h, int samples);

struct Region {
  std::vector<std::array<double, 2>> outer;  // counter-clockwise
  std::vector<std::vector<std::array<double, 2>>> holes;
};
// Outline of the shadow as if the light were a point at its centre: what a
// cut through that point must match. The error is at most `*tolerance` mm.
std::vector<Region> shadowOutline(const Occluders& occ, const Light& light, const Frame& screen, const double rect[4],
                                  int pixels, double* tolerance);

const BodyMesh* bodyOf(const Scene& sc, const Light& l);

}  // namespace bs::light
