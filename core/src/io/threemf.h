// Coloured 3MF for multi-material printing (0.30).
#pragma once

#include <array>
#include <functional>
#include <string>
#include <vector>

#include "doc/paint.h"
#include "util/json.h"

namespace bs::io {

struct PrintBody {
  int64_t id = 0;
  std::string name;
  BodyMesh mesh;                       // positions, indices, triFace
  std::vector<std::string> faceNames;  // names inside the body
};

struct PrintMesh {  // closed, welded
  std::vector<std::array<double, 3>> v;
  std::vector<std::array<uint32_t, 3>> t;
  std::vector<uint32_t> color;  // per triangle, 0 = not painted
};
struct PrintPart {
  std::string name;
  uint32_t color = 0;  // of the solid; triangles that differ are painted
  PrintMesh mesh;
};

// Solids of one body: cut into closed slabs where the painted heights change
// the colour. If a cut cannot be closed the body stays whole with painted
// triangles and *whole is set.
std::vector<PrintPart> printParts(const PrintBody& b, const paint::Resolved& paint, bool* whole);

// One object, one part per solid, one filament slot per colour (in order of
// height). Understood by Bambu Studio, OrcaSlicer, PrusaSlicer.
bool write3mf(const std::string& path, const std::string& title, const std::vector<PrintBody>& bodies,
              const paint::Resolved& paint, const std::function<bool(double)>& progress, std::string* err);

}  // namespace bs::io
