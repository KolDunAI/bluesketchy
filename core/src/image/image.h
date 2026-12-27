// Pictures (SVG, photos) -> closed contours of lines and arcs for a sketch. No sketch and no
// OCCT here: pixels or SVG text in, geometry in mm out (x right, y up, picture centre at 0, 0).
//
//   source -> "ink" polygons -> chosen part -> bridges -> lines and arcs
#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "bluesketch.h"
#include "clipper/clipper.hpp"
#include "params/params.h"
#include "util/json.h"

namespace bs::img {

using Pt = std::array<double, 2>;
using Polyline = std::vector<Pt>;

// One piece of a contour, walked from (x0, y0) to (x1, y1).
struct Seg {
  enum Kind { Line, Arc, Circle } kind = Line;
  double x0 = 0, y0 = 0, x1 = 0, y1 = 0;
  double cx = 0, cy = 0, r = 0;
  bool ccw = true;  // arcs
};
struct Contour {
  std::vector<Seg> segs;
  bool hole = false;
  bool open = false;  // a line that closes nothing (SVG drawings)
};
struct Bridge {
  double x1 = 0, y1 = 0, x2 = 0, y2 = 0, w = 0;
};

struct Options {
  // Reading the picture.
  std::string method = "tone";  // tone | local | lines | subject | shadow (photos only)
  double threshold = -1;        // 0..1, < 0: chosen from the picture
  bool invert = false;
  double smooth = 1;            // blur, picture pixels (at 1000 px on the long side)
  double detail = 0;            // shadow: thinnest line and gap, mm; 0: 1.1 % of the width
  std::string strokes = "auto"; // SVG lines: width (as drawn) | center (their middle) | auto
  // Size and precision, mm.
  double width = 100;           // of the whole picture
  double tolerance = 0.05;
  double speck = 0.6;           // islands and holes smaller than speck x speck go
  int maxEdges = 2000;          // the tolerance grows until the contours fit
  // What becomes the material.
  std::string part = "all";     // all | outer (filled outline) | inner (what is inside it)
  bool frame = false;           // a plate around the picture with the part cut out of it
  double margin = 5, corner = 0;
  bool frameRound = false;
  std::vector<Pt> toggles;      // points of areas switched on / off by hand
  // Bridges.
  bool autoBridges = false;
  int bridgesPerPiece = 1;
  double bridgeWidth = 1.5;
  std::vector<Bridge> bridges;  // placed by hand
  // Placement in the sketch.
  double x = 0, y = 0, angle = 0;

  static Status fromJson(const json& j, Options* out);
};

struct Result {
  std::vector<Contour> contours;
  std::vector<Bridge> bridges;  // all of them, automatic ones too
  int pieces = 0;               // separate parts of the material
  int edges = 0;
  double tolerance = 0;         // used (grows with maxEdges)
  double threshold = 0;         // used
  bool simplified = false;      // the tolerance had to grow
  std::array<double, 4> bbox{0, 0, 0, 0};
  json toJson() const;          // for the preview, before placement
};

// ---- raster.cpp
struct Raster {
  int w = 0, h = 0;
  std::vector<float> lum, r, g, b, a;  // 0..1, lum over white
  bool hasAlpha = false;
  bool hard = false;  // black and white with stepped edges, nothing in between
};
Raster rasterFrom(int w, int h, const uint8_t* rgba);
// Ink outlines in pixels (y down), even-odd.
std::vector<Polyline> rasterInk(const Raster& r, const Options& o, double minArea, double* usedThreshold);
// {"method", "invert"} that suit the picture.
json rasterHints(const Raster& r);

// ---- svg.cpp
struct Shape {
  std::vector<Polyline> paths;
  std::vector<bool> closed;
  bool fill = false, evenOdd = false, stroke = false;
  double fillLum = 0, strokeLum = 0, strokeWidth = 0;
  int cap = 0, join = 0;  // 0 butt / miter, 1 round, 2 square / bevel
  int clip = -1;          // index into SvgImage::clips
};
struct SvgImage {
  double x = 0, y = 0, w = 0, h = 0;  // view box
  double widthMm = 0;                 // 0: the file does not say
  std::vector<Shape> shapes;
  std::vector<std::vector<Polyline>> clips;
  int texts = 0, images = 0;          // skipped elements
};
Status parseSvg(const char* text, size_t len, SvgImage* out);

// ---- fit.cpp
// Lines and arcs within tol of a polyline. grain: size of a pixel (0 for exact outlines).
// sharpen: blunted corners go to where their sides meet.
std::vector<Seg> fitCurve(const Polyline& p, bool closed, double tol, double grain, bool sharpen = true);
// Pairs of contours (or a contour with itself) that touch or cross; indices, sorted.
std::vector<int> crossingContours(const std::vector<Contour>& c, double gap);
Polyline tessellate(const std::vector<Seg>& segs, double tol);

// ---- trace.cpp
class Image {
 public:
  static Status fromRgba(int w, int h, const uint8_t* rgba, std::shared_ptr<Image>* out);
  static Status fromSvg(const char* text, size_t len, std::shared_ptr<Image>* out);
  json info() const;
  Status trace(const Options& o, Result* out) const;
  double width() const { return w_; }
  double height() const { return h_; }

 private:
  struct Ink {
    std::string key;
    ClipperLib::Paths area;            // material, in grid units
    std::vector<Polyline> lines;       // open lines, mm
    double threshold = 0;
  };
  Ink inkOf(const Options& o) const;
  Ink svgInk(const Options& o) const;

  bool vector_ = false;
  double w_ = 0, h_ = 0;
  Raster raster_;
  SvgImage svg_;
  mutable std::mutex mu_;
  mutable std::vector<Ink> cache_;   // the last few, newest at the back
};

}  // namespace bs::img
