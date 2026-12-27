// Light sources (0.31): a resolved "light" feature. Lights are not geometry:
// they never appear among the bodies, in exports or in booleans. How shadows
// are computed from them: light/shadow.h, light/tracer.h.
#pragma once

#include <array>
#include <cstdint>
#include <string>
#include <vector>

#include "doc/frame.h"
#include "util/json.h"

namespace bs {
struct BodyMesh;
}

namespace bs::light {

struct Light {
  enum Shape { Disc, Rect, Sphere, Cylinder, Body };

  int64_t id = 0;  // feature id
  std::string kind = "led";  // led | candle | object
  std::string preset;
  bool on = true;

  // Emitter: `frame.o` is its centre, the one point to project shadows from;
  // `frame.n` is where it shines, x and y span the emitter.
  Frame frame;
  Shape shape = Disc;
  double diameter = 0;             // Disc, Sphere, Cylinder
  double width = 0, length = 0;    // Rect: along x, y. Cylinder: length along n
  double beam = 2.0943951023932;   // full angle at half intensity, radians (Disc, Rect)
  double lumens = 10;
  uint32_t rgb = 0xFFD9A8;         // 0xRRGGBB
  int64_t body = 0;                // Shape::Body: the body that glows

  // Opaque holder behind the emitter (candle cup): a cylinder along -n.
  // It blocks light but is not part of the model. holderGap: from the centre.
  double holderDiameter = 0, holderHeight = 0, holderGap = 0;

  // The plane it was placed on, its origin moved to the point x, y and height
  // are counted from. Not for Shape::Body.
  Frame place;

  // Where the shadow falls. The light shines on the side it stands on.
  Frame screen;
  double screenSize = 0;  // side of the square shown, mm; 0 = automatic

  // Radius of a sphere around the emitter: 0 = a point, larger = softer shadow.
  double radius = 0;
};

// One small part of the emitter.
struct Emit {
  double p[3];
  double n[3];
  double flux;    // lumens
  bool lambert;   // true: shines from its own surface along n (cosine law);
                  // false: the light's beam around frame.n
};

// Relative intensity at angle acos(c) from the axis, and the peak intensity
// in candela per lumen for a beam of this width.
struct Beam {
  explicit Beam(double beam);
  double at(double c) const;
  double peak = 0;

 private:
  bool wide_ = false;
  double k_ = 1;
};

// Splits the emitter into about n parts, evenly and always the same way.
// `body`: mesh of the glowing body (Shape::Body), else nullptr.
std::vector<Emit> emitters(const Light& l, int n, const BodyMesh* body);

// Triangles (9 numbers each) of the emitter and of its holder, world mm.
std::vector<float> emitterMesh(const Light& l);
std::vector<float> holderMesh(const Light& l);

// Area centroid of a triangle mesh and the radius around it.
bool meshCentre(const BodyMesh& m, double centre[3], double* radius);

json lightJson(const Light& l);

// Runs fn(i) for i in [0, n) on all processor cores.
template <class F>
void parallelFor(int n, F&& fn);

}  // namespace bs::light

#include "light/parallel.h"
