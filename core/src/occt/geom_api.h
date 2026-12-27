// Interface between the core (no OCCT headers) and the lazily loaded 3D
// module libbs_occt. Both sides are built by the same toolchain, so a C++
// abstract class is safe across the boundary; only the factory is extern "C".
#pragma once

#include <array>
#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "doc/scene.h"
#include "sketch/sketch.h"

namespace bs::geom {

struct Shape {
  virtual ~Shape() = default;
};
using ShapeP = std::shared_ptr<const Shape>;

enum class BoolOp { Fuse, Cut, Common };

struct FaceInfo {
  bool planar = false;
  std::string type;  // plane, cylinder, cone, sphere, torus, bspline, other
  double origin[3] = {0, 0, 0};
  double normal[3] = {0, 0, 1};
  double area = 0;
};

// Orthographic view for drawings (HLR). Output coordinates: u along `right`,
// v along toViewer x right ("up"), mm, origin = projection of the world origin.
struct ViewParams {
  double toViewer[3] = {0, -1, 0};
  double right[3] = {1, 0, 0};
  bool hidden = true;   // hidden lines
  bool smooth = false;  // tangent (smooth) edges
  double deflection = 0.05;
  bool section = false;
  double secOrigin[3] = {0, 0, 0};
  double secNormal[3] = {0, -1, 0};  // material on this side is removed
};
struct ViewRegion {
  std::vector<double> outer;               // u v u v ...
  std::vector<std::vector<double>> holes;
};
struct ViewResult {
  std::vector<std::vector<double>> visible, hidden, smooth, smoothHidden;  // polylines u v u v ...
  std::vector<ViewRegion> sectionRegions;
  std::vector<std::array<double, 3>> centerMarks;  // u v r: cylinder axis along the view direction
  std::vector<std::array<double, 4>> centerLines;  // u0 v0 u1 v1: cylinder axis across the view
  double bbox[4] = {0, 0, 0, 0};  // u0 v0 u1 v1 of visible geometry
};

// Cutting a body with light (shadow_cut_occt.inl, docs/ffi-api.md, "Вырез тенью").
struct ShadowCutIn {
  ShapeP body;
  ShapeP faces;               // planar faces of the chosen areas, in `plane`
  Frame plane;                // the shadow falls here
  double light[3] = {0, 0, 0};
  bool around = true;         // true: the areas stay dark, everything around them is cut; false: the areas are cut
  double keepLo[3] = {0, 0, 0}, keepHi[3] = {0, 0, 0};  // margins of the body's box that stay whole
  enum Loose { Keep, Bridge, Remove } loose = Bridge;  // pieces that would fall out
  enum Hang { Ignore, Supports, Bars } hang = Supports;  // overhangs the cut leaves
  double barWidth = 0.8;       // bridges and bars, mm
  double crumb = 0.2;          // pieces smaller than this (mm3) are dropped
  double up[3] = {0, 0, 1};    // print direction
  double angle = 0.7853981633974483, span = 5, gap = 0.2;
  bool wasteOnly = false;      // preview: only what the light takes away
  std::string tag;
};
struct ShadowCutOut {
  ShapeP body;                 // wasteOnly: the removed part
  ShapeP supports;             // break-away supports, nullptr = none
  bool nothing = false;        // no ray of the area meets the body
  double removed = 0;          // mm3
  int bridged = 0, dropped = 0, loose = 0;  // pieces tied, removed, still loose
  int hanging = 0, supportCount = 0, bars = 0;
};

class Kernel {
 public:
  virtual ~Kernel() = default;
  // Planar faces (one per region, holes included) on a sketch frame.
  virtual ShapeP profileFaces(const Frame& frame, const std::vector<sk::Region>& regions, std::string* err) = 0;
  // Linear sweep: d1 along dir, d2 against it. taper (radians): draft of the
  // side walls of the outer loops measured from the sketch plane; > 0 widens away
  // from it. taperInner: the same for the walls of holes; > 0 makes the hole wider.
  virtual ShapeP extrude(const ShapeP& faces, const double dir[3], double d1, double d2, double taper,
                         double taperInner, const std::string& tag, std::string* err) = 0;
  // Rotation about an axis: a1 positive, a2 negative direction (radians).
  // Thin-walled linear sweep: walls of `thickness` along the profile loops.
  // side: -1 inside the region, 0 centred on the loops, +1 outside.
  // A planar face of a body as a profile (outer loop + holes); its edges are
  // tagged from the body's edge names so swept walls get stable names.
  virtual ShapeP faceProfile(const ShapeP& body, int face, std::string* err) = 0;
  // Sweep path from pieces (any order, must connect end to end).
  struct PathSeg {
    int kind = 0;            // 0 line a-b, 1 arc a-m-b, 2 circle (a = center, m = normal, r), 3 body edge
    double a[3] = {0, 0, 0}, m[3] = {0, 0, 0}, b[3] = {0, 0, 0}, r = 0;
    ShapeP body;
    int edge = -1;
  };
  virtual ShapeP sweepAlong(const ShapeP& faces, const std::vector<PathSeg>& path, const std::string& tag,
                            std::string* err) = 0;
  // Frames (x y z tx ty tz) at count points along the path, `spacing` apart
  // (0 = spread over the whole path), from the end nearest to `nearPt`.
  virtual bool pathFrames(const std::vector<PathSeg>& path, const double nearPt[3], int count, double spacing,
                          std::vector<std::array<double, 6>>* out, std::string* err) = 0;
  // --- 0.14: primitives and modify tools
  // kind: 0 box (w, l, h), 1 cylinder (r, h), 2 sphere (r), 3 torus (R, r), 4 cone (r1, r2, h).
  // Placed in `frame` (box from the origin corner along x, y, n; others centred on o, axis n).
  virtual ShapeP primitive(int kind, const Frame& frame, const std::vector<double>& dims, const std::string& tag,
                           std::string* err) = 0;
  // Hollow the body: `faces` are removed (open), walls `t` thick inward (t > 0) or outward (t < 0).
  virtual ShapeP shell(const ShapeP& body, const std::vector<int>& faces, double t, const std::string& tag,
                       std::string* err) = 0;
  // Tilt faces by `angle` about their line on the neutral plane; pull direction = plane normal.
  virtual ShapeP draft(const ShapeP& body, const std::vector<int>& faces, const Frame& neutral, double angle,
                       const std::string& tag, std::string* err) = 0;
  // Scale about `c`: uniform if sx == sy == sz (world axes otherwise).
  virtual ShapeP scale(const ShapeP& body, const double c[3], double sx, double sy, double sz, std::string* err) = 0;
  // Loft through section faces (outer loops, in order); ruled = straight between sections.
  virtual ShapeP loft(const std::vector<ShapeP>& sections, bool ruled, bool closed, const std::string& tag,
                      std::string* err) = 0;
  // Solid from faces of a body offset by t (both sides if bothSides).
  virtual ShapeP thicken(const ShapeP& body, const std::vector<int>& faces, double t, bool bothSides,
                         const std::string& tag, std::string* err) = 0;
  // Hole tool solid at `o` going along `d` (unit): diameter, depth, tip angle (0 = flat),
  // counterbore (cbd, cbh) or countersink (csd, csAngle), 0 = none.
  virtual ShapeP holeTool(const double o[3], const double d[3], double dia, double depth, double tip, double cbd,
                          double cbh, double csd, double csAngle, std::string* err) = 0;
  // Coil: helix on axis (frame o, n) with radius r, pitch, turns; round section of radius sr.
  virtual ShapeP coil(const Frame& frame, double r, double pitch, double turns, double sr, const std::string& tag,
                      std::string* err) = 0;
  // Round pipe along a path: outer radius ro, inner ri (0 = solid).
  virtual ShapeP pipe(const std::vector<PathSeg>& path, double ro, double ri, const std::string& tag,
                      std::string* err) = 0;
  // --- 0.15: construction geometry helpers
  virtual std::vector<std::string> vertexNames(const ShapeP& s) = 0;  // "faceA&faceB&faceC" (sorted)
  virtual int vertexCount(const ShapeP& s) = 0;
  virtual bool vertexPos(const ShapeP& s, int idx, double p[3]) = 0;
  // Closest point on a face / edge to p, with the surface normal / curve tangent there.
  virtual bool faceClosest(const ShapeP& s, int face, const double p[3], double q[3], double n[3]) = 0;
  virtual bool edgeClosest(const ShapeP& s, int edge, const double p[3], double q[3], double t[3]) = 0;
  // Point and tangent at a fraction (0..1) of the path length, from its first end.
  virtual bool pathPoint(const std::vector<PathSeg>& path, double fraction, double q[3], double t[3],
                         std::string* err) = 0;
  virtual ShapeP thinExtrude(const ShapeP& faces, const double dir[3], double d1, double d2, double thickness,
                             int side, const std::string& tag, std::string* err) = 0;
  virtual ShapeP revolve(const ShapeP& faces, const double origin[3], const double dir[3], double a1, double a2,
                         const std::string& tag, std::string* err) = 0;
  virtual ShapeP boolean(BoolOp op, const ShapeP& a, const ShapeP& b, std::string* err) = 0;
  // One fuse of `a` with many tools (0.28): arrays join hundreds of copies at once.
  virtual ShapeP fuseMany(const ShapeP& a, const std::vector<ShapeP>& tools, std::string* err) = 0;
  // tag: naming prefix of new faces, "f<feature id>".
  virtual ShapeP fillet(const ShapeP& body, const std::vector<int>& edges, double r, const std::string& tag,
                        std::string* err) = 0;
  virtual ShapeP chamfer(const ShapeP& body, const std::vector<int>& edges, double d, const std::string& tag,
                         std::string* err) = 0;
  // Stable names (stage 3): face names follow the feature history ("f7.s:c12",
  // "f7.end", "f9.r:<edge>"); an edge is named by its adjacent faces.
  // Index = TopExp::MapShapes order, same as mesh().
  virtual std::vector<std::string> faceNames(const ShapeP& s) = 0;
  virtual std::vector<std::string> edgeNames(const ShapeP& s) = 0;
  // 4x4 row-major affine matrix (last row ignored).
  virtual ShapeP transform(const ShapeP& s, const double m[16], std::string* err) = 0;
  virtual bool isEmpty(const ShapeP& s) = 0;
  // Geometry cache: shapes as one BRep text; read back with their face names.
  virtual bool writeBrep(const std::vector<ShapeP>& shapes, std::string* out) = 0;
  virtual bool readBrep(const std::string& in, const std::vector<std::vector<std::string>>& names,
                        std::vector<ShapeP>* out) = 0;
  // Mirror image across a plane (face names carried over).
  virtual ShapeP mirror(const ShapeP& s, const Frame& plane, std::string* err) = 0;
  // Splits a body by a plane (tool == nullptr) or by another body (kept).
  // Pieces (solids) are ordered: by side of the plane (behind the normal
  // first) then centroid; for a body tool by centroid x, y, z. New faces
  // are named tag + ".split".
  virtual std::vector<ShapeP> split(const ShapeP& body, const ShapeP& tool, const Frame* plane,
                                    const std::string& tag, std::string* err) = 0;
  virtual bool bboxOverlap(const ShapeP& a, const ShapeP& b) = 0;
  virtual void bbox(const ShapeP& s, double out[6]) = 0;
  virtual int faceCount(const ShapeP& s) = 0;
  virtual int edgeCount(const ShapeP& s) = 0;
  virtual bool faceInfo(const ShapeP& s, int face, FaceInfo* out) = 0;
  // Frame of a planar face (origin = projection of the world origin).
  virtual bool facePlane(const ShapeP& s, int face, Frame* out) = 0;
  // Datum helpers (indices as in mesh()).
  virtual bool edgeLine(const ShapeP& s, int edge, double o[3], double d[3]) = 0;
  virtual bool edgeCircle(const ShapeP& s, int edge, double c[3], double n[3], double* r) = 0;
  // Start, middle and end points of an edge (in its orientation); closed = start == end.
  virtual bool edgeSample(const ShapeP& s, int edge, double a[3], double m[3], double b[3], bool* closed) = 0;
  // Distance between two parts: kind 'b' body, 'f' face, 'e' edge, 'v' vertex. A flat
  // face or straight edge parallel to the other part counts as endless.
  virtual bool distance(const ShapeP& a, char ka, int ia, const ShapeP& b, char kb, int ib, double* out) = 0;
  virtual bool faceAxis(const ShapeP& s, int face, double o[3], double d[3]) = 0;
  // Hidden-line projection (+ optional section) of several bodies.
  virtual bool project(const std::vector<ShapeP>& shapes, const ViewParams& vp, ViewResult* out,
                       const std::function<bool()>& cancelled, std::string* err) = 0;
  // Reference geometry for a sketch on `f`, in its (x, y) coordinates:
  // edges[i] = projection of edge i (MapShapes order; empty if it projects to
  // a point); section = polylines where the sketch plane cuts the body.
  virtual bool sketchRefs(const ShapeP& s, const Frame& f, double deflection,
                          std::vector<std::vector<double>>* edges, std::vector<std::vector<double>>* section,
                          std::string* err) = 0;
  // Tessellation for display. Face/edge indices = TopExp::MapShapes order.
  virtual void mesh(const ShapeP& s, double linDefl, double angDefl, BodyMesh* out) = 0;
  // Watertight STL of several shapes. scale: mm -> file units. progress(0..1) returns false to cancel.
  virtual bool writeStl(const std::vector<ShapeP>& shapes, const std::string& path, bool binary, double linDefl,
                        double angDefl, double scale, const std::function<bool(double)>& progress, std::string* err) = 0;
  // Cuts `body` along the light rays so that its shadow takes the shape of `faces`.
  virtual bool shadowCut(const ShadowCutIn& in, ShadowCutOut* out, std::string* err) = 0;
};

}  // namespace bs::geom

extern "C" {
typedef bs::geom::Kernel* (*bs_occt_create_kernel_fn)();
}
