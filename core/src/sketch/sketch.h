// BlueSketch sketcher: 2D geometry + constraints on a plane. Independent of
// OCCT; solving is delegated to PlaneGCS (solver.cpp).
#pragma once

#include <array>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "bluesketch.h"
#include "params/array_fn.h"
#include "params/params.h"
#include "util/json.h"

namespace bs::img {
struct Result;
}

namespace bs::sk {

enum EType : int32_t {
  Point = BS_SK_POINT,
  Line = BS_SK_LINE,
  Circle = BS_SK_CIRCLE,
  Arc = BS_SK_ARC,
  Ellipse = BS_SK_ELLIPSE,
  Spline = BS_SK_SPLINE,
  EllipseArc = BS_SK_ELLIPSE_ARC
};

struct Entity {
  int64_t id = 0;
  EType type = Point;
  bool construction = false;
  bool external = false;
  int64_t parent = 0;                  // owning curve for dependent points
  std::array<int64_t, 3> pts{0, 0, 0}; // line: start,end | circle: center | arc: center,start,end
  double x = 0, y = 0;                 // point
  double r = 0, a0 = 0, a1 = 0;        // circle / arc
  std::string source;                  // projected model edge ("edge:<body>/<name>"), external only
  bool broken = false;                 // external whose source edge is gone (0.27): kept, fixed in place
  bool passive = false;                // 0.29: dashed projection, kept for constraints only, not in profiles
  // Ellipse / elliptic arc: r = major radius, r2 = minor, rot = major axis angle; a0/a1 = parametric angles.
  double r2 = 0, rot = 0;
  // Spline: poles (sketch points owned by the spline), clamped knots (distinct values + multiplicities).
  std::vector<int64_t> poles;
  std::vector<double> weights, knots;
  std::vector<int32_t> mults;
  int32_t degree = 3;
  // Contour of a picture (pictures.cpp): fixed for the solver. side: the material is to the
  // left (1) or right (-1) of the curve's own direction, 0 = none.
  int64_t picture = 0;
  int8_t side = 0;
};

// Points owned by a curve (line ends, centre, arc ends, spline poles).
std::vector<int64_t> pointsOf(const Entity& e);
// Is it one of the curves the editing tools / patterns work with (line, circle, arc)?
inline bool isBasicCurve(const Entity& e) { return e.type == Line || e.type == Circle || e.type == Arc; }
// Polyline through a curve (closed curves: first point not repeated). For any curve type.
std::vector<std::array<double, 2>> sampleCurve(const class Sketch& sk, const Entity& e, int perQuarter = 16);
// Spline evaluation (de Boor, rational).
void splineEval(const std::vector<std::array<double, 2>>& poles, const std::vector<double>& weights,
                const std::vector<double>& flatKnots, int degree, double u, double* x, double* y);
std::vector<double> flatKnots(const Entity& e);

struct Constraint {
  int64_t id = 0;
  int32_t type = 0;                     // bs_sk_constraint_type_e
  std::array<int64_t, 4> refs{0, 0, 0, 0};
  int32_t nrefs = 0;
  bool driving = true;
  bool autoCreated = false;
  int64_t paramId = 0;                  // dimensions
  double value = 0;                     // current value (mm / rad)
  double lx = 0, ly = 0;                // label position
  std::array<double, 2> data{0, 0};     // FIX: x,y | orientation flags (ccw, internal)
  int64_t origin = 0;                   // pattern copies: the source constraint it was copied from
  int64_t pattern = 0;                  // copied onto a linked pattern copy: shown, solved by the link until unlinked
  // COINCIDENT: where the points were before they were joined (point id, x, y);
  // deleting the constraint puts them back.
  std::vector<std::array<double, 3>> restore;
  bool isDimension() const { return type >= 100; }
};

// Linked pattern: copies follow the source (shape, size) and each other.
// Copy k holds curves in the same order as `src`; points correspond by curve.
struct Pattern {
  int64_t id = 0;
  int32_t kind = 0;  // 0 linear / grid, 1 circular, 2 along a path
  std::vector<int64_t> src;
  std::vector<std::vector<int64_t>> copies;
  std::vector<std::array<double, 2>> coef;  // grid: (i, j) | circular: (k, 0) | path: (rotation, 0)
  int64_t center = 0;                       // circular: centre point
  int32_t count = 0;                        // circular over 360: instances (step fixed), else 0
  double step = 0;                          // circular: step angle at creation (rad)
  std::vector<int64_t> anchors;             // path: start point, then one point per copy (on the path)
  // 0.28: editable definition and per-copy functions.
  json def;                                 // creation parameters (bs_sk_pattern), null for older patterns
  ArrayMods mods;                           // formulas
  std::vector<ModValue> mv;                 // their values per copy (same order as copies)
  std::vector<ArrayVars> vars;              // variables per copy: formulas follow the document's parameters
  double pvx = 0, pvy = 0;                  // pivot of scale/turn: source centre minus its first point
  double start = 0;                         // circular: turn of the first instance (rad)
  const ModValue& mod(size_t k) const {
    static const ModValue id;
    return k < mv.size() ? mv[k] : id;
  }
};

// Contours traced from an SVG or a photo. options: as given to the tracer (img::Options) plus
// what the app keeps there; "x", "y", "angle", "width" follow moves of the picture.
struct Picture {
  int64_t id = 0;
  json options;
  double w = 0, h = 0;  // of the source, its own units
  int pieces = 0;
};

// One edge of a profile loop (exact geometry for the 3D module).
struct ProfileSeg {
  int32_t kind = 0;       // 0 line, 1 arc, 2 elliptic arc, 3 spline piece
  bool arc = false;       // kind == 1
  // kind 2: centre (cx, cy), r major, r2 minor, rot; kind 2/3: curve parameters p0 < p1 (ccw: walked p0 -> p1)
  double r2 = 0, rot = 0, p0 = 0, p1 = 0;
  std::vector<std::array<double, 2>> poles;  // kind 3
  std::vector<double> weights, knots;        // kind 3: flat knots
  int32_t degree = 0;
  double x0, y0, x1, y1;  // start / end
  double cx = 0, cy = 0, r = 0;
  bool ccw = true;        // arc direction
  int64_t curve = 0;      // sketch entity id
};
struct ProfileLoop {
  std::vector<ProfileSeg> segs;
  std::vector<std::array<double, 2>> poly;  // tessellated, closed (first != last)
};
struct Region {
  std::string id;        // stable name (without the "sketch:<id>/" prefix)
  double area = 0;
  ProfileLoop outer;
  std::vector<ProfileLoop> holes;
  std::array<double, 4> bbox{0, 0, 0, 0};
  int64_t picture = 0;    // bounded by contours of this picture
  bool material = false;  // ... and part of what was chosen in it (false: a hole or the space around)
};

struct SolveInfo {
  int32_t status = BS_SOLVE_OK;  // bs_sk_solve_status_e
  int32_t dof = 0;
  double ms = 0;
  std::set<int64_t> conflicting, redundant;  // constraint ids
  std::set<int64_t> fullyConstrained;        // entity ids
};

class Solver;

class Sketch {
 public:
  using IdAlloc = std::function<int64_t()>;

  Sketch(ParamTable* params, int64_t ownerFeature, IdAlloc alloc);
  ~Sketch();
  Sketch(const Sketch&) = delete;
  Sketch& operator=(const Sketch&) = delete;

  int64_t owner() const { return owner_; }

  // --- geometry
  Status addPoint(double x, double y, int64_t* out);
  Status addLine(double x1, double y1, double x2, double y2, int64_t* out);
  Status addCircle(double cx, double cy, double r, int64_t* out);
  Status addArc(double cx, double cy, double r, double a0, double a1, int64_t* out);
  Status addArc3pt(double x1, double y1, double xm, double ym, double x2, double y2, int64_t* out);
  Status addRect(double x1, double y1, double x2, double y2, int64_t out[4]);
  Status addRectCenter(double cx, double cy, double qx, double qy, int64_t out[5]);
  Status addRect3pt(double x1, double y1, double x2, double y2, double x3, double y3, int64_t out[4]);
  // Regular polygon: n lines + construction circle (out: n line ids, circle id).
  Status addPolygon(double cx, double cy, double vx, double vy, int n, bool inscribed, std::vector<int64_t>* out);
  // Straight slot by centre points: out = line, arc at p2, line, arc at p1, construction centre line.
  Status addSlot(double x1, double y1, double x2, double y2, double width, int64_t out[5]);
  // Arc slot: out = outer arc, cap at a1, inner arc, cap at a0, construction centre arc.
  Status addArcSlot(double cx, double cy, double r, double a0, double a1, double width, int64_t out[5]);
  // Mirror copies linked by symmetry about a line. out = JSON {"created":[...],"map":[[src,copy]...]}.
  Status mirror(const std::vector<int64_t>& ids, int64_t axis, json* out);
  // Pattern copies with the selection's own constraints and dimensions (copies
  // follow the source dimensions through expressions). out = {"created","copies"}.
  Status patternCircular(const std::vector<int64_t>& ids, double cx, double cy, int count, double angle, json* out);
  Status patternGrid(const std::vector<int64_t>& ids, double dx1, double dy1, int n1, double step1, double dx2,
                     double dy2, int n2, double step2, json* out);
  // Copies along a chain of lines / arcs (or a circle): `count` instances incl.
  // the source, `spacing` apart along the path (0 = spread over the whole path),
  // `align` turns copies with the path tangent. Linked like the other patterns.
  Status patternPath(const std::vector<int64_t>& ids, const std::vector<int64_t>& path, int count, double spacing,
                     bool align, json* out);
  // 0.28: one entry point for all kinds with an editable definition
  // (kind 0 grid, 1 circular, 2 path; see bs_sk_pattern in bluesketch.h) and
  // rebuilding an existing pattern with a new definition.
  Status pattern(const std::vector<int64_t>& ids, int kind, const json& def, json* out);
  Status patternUpdate(int64_t id, const json& def, json* out);
  // Linked patterns: list / break the link (copies stay as plain geometry).
  json patternsJson() const;

  // --- ellipses and splines (curves.cpp)
  // Centre, end of the major radius (sets a and the axis angle), minor radius b. arc: parametric angles t0..t1.
  // out: ellipse, construction major axis, minor axis (their lengths are the diameters).
  Status addEllipse(double cx, double cy, double mx, double my, double b, bool arc, double t0, double t1,
                    int64_t out[3]);
  // fit: passes through the points (inner ones become points on the curve); else they are control points.
  Status addSpline(const std::vector<std::array<double, 2>>& pts, bool fit, json* out);
  // Conic from p0 to p1 with apex (tangent intersection) a and shape rho in (0, 1).
  Status addConic(double x0, double y0, double x1, double y1, double ax, double ay, double rho, json* out);
  // Smooth (tangent) cubic between the ends of two curves nearest to the picked points.
  Status addBlend(int64_t c1, double x1, double y1, int64_t c2, double x2, double y2, json* out);
  json curvesJson() const;
  bool curveEnd(int64_t c, double x, double y, int64_t* pt, double* tx, double* ty) const;

  // --- editing tools (edit.cpp). (x, y): the picked point on the curve.
  // Trim: removes the span between the nearest crossings around the pick (whole curve if none).
  Status trim(int64_t id, double x, double y, json* out);
  // Extend: the end nearest the pick goes to the nearest crossing on the curve's continuation.
  Status extend(int64_t id, double x, double y, json* out);
  // Break: splits at the crossings around the pick; pieces stay joined.
  Status breakAt(int64_t id, double x, double y, json* out);
  // Corner of two lines: fillet (radius r) or chamfer (d1 along a, d2 along b).
  Status corner(int64_t a, int64_t b, double r, double d1, double d2, bool fillet, json* out);
  // Offset of a chain (or one circle) by dist to the side of (sx, sy).
  Status offset(const std::vector<int64_t>& ids, double dist, double sx, double sy, json* out);
  // Scale about (cx, cy), rotate by angle about it, then move by (dx, dy); in place or as a copy.
  Status transformSel(const std::vector<int64_t>& ids, double dx, double dy, double angle, double cx, double cy,
                      double scale, bool copy, json* out);
  Status unlinkPattern(int64_t id);
  const std::map<int64_t, Pattern>& patterns() const { return pats_; }
  // Curves connected end to end with `id` (incl. itself), same construction flag.
  Status chain(int64_t id, std::vector<int64_t>* out) const;
  // Read-only reference geometry projected from the model (BS_SKE_EXTERNAL):
  // usable in constraints and snapping, not part of profiles.
  // kind: 0 line (x1 y1 x2 y2), 1 circle (cx cy r), 2 arc through 3 points (x1 y1 xm ym x2 y2).
  Status addExternal(int kind, const std::vector<double>& g, const std::string& source, int64_t* out,
                     bool passive = false);
  // Live projections (0.27). Curves projected from a model edge, with their source ref.
  std::vector<std::pair<int64_t, std::string>> externalSources() const;
  // Where each source edge is now (recompute). found=false: the edge is gone.
  struct ExtUpdate {
    bool found = false;
    int kind = 0;                // as addExternal
    std::vector<double> g;
    std::string ref;             // healed ref (may differ from the stored one)
  };
  // Moves projections to their edges, renames healed refs; a projection whose
  // edge is gone is deleted when nothing refers to it, else kept in place and
  // marked broken. No undo step. Returns true if the sketch changed.
  bool hasPatternFunctions() const {
    for (auto& [id, p] : pats_)
      if (p.mods.any()) return true;
    return false;
  }
  bool syncExternals(const std::map<int64_t, ExtUpdate>& up);
  // Projections (or their points) become ordinary geometry held by FIX. One undo step.
  Status unexternal(const std::vector<int64_t>& ids);
  // 0.29: dashed (passive, not in profiles) or solid (active, in profiles) projections.
  // Ids of curves or their points; non-projections are an error. One undo step if anything changes.
  Status setProjectionPassive(const std::vector<int64_t>& ids, bool passive);
  // 0.29: [{"id", "source", "passive", "broken"}] for every projected curve.
  json projectionsJson() const;
  int brokenProjections() const;
  // Constraints and dimensions on `from` (and on its points) move to `to`, then
  // `from` is deleted. Curve -> curve of the same kind; point -> point; points
  // of a curve go to the nearest point of `to`. One undo step.
  // out: {"moved":[constraint ids],"skipped":[{"constraint":id,"reason":...}]}
  Status replaceRefs(int64_t from, int64_t to, json* out);
  Status deleteEntities(const std::vector<int64_t>& ids);
  Status setConstruction(const std::vector<int64_t>& ids, bool on);

  // --- pictures (pictures.cpp)
  // Adds the traced contours, or puts them in place of picture `replace` (same id, so
  // "picture:<id>" refs go on). out = {"picture","edges","pieces"}.
  Status setPicture(const img::Result& res, const json& options, double w, double h, int64_t replace, json* out);
  // The curves become ordinary ones, joined at their ends. Up to kMaxFreeCurves.
  Status unlinkPicture(int64_t id);
  json picturesJson() const;
  const std::map<int64_t, Picture>& pictures() const { return pics_; }
  static constexpr size_t kMaxFreeCurves = 200;

  // --- constraints
  Status addConstraint(int32_t type, const std::vector<int64_t>& refs, int64_t* out, bool autoCreated = false);
  // What one constraint command on a selection means: the constraints to create, in order.
  // Any number of elements and any order ("equal" for five lines, "symmetric" for two lines or
  // circles and an axis, "coincident" for a point and a curve). Empty: not applicable.
  std::vector<std::pair<int32_t, std::vector<int64_t>>> expandConstraint(int32_t type,
                                                                         const std::vector<int64_t>& refs) const;
  Status addDimension(int32_t type, const std::vector<int64_t>& refs, const char* expr, bool driving,
                      double lx, double ly, int64_t* out);
  Status setDimensionExpr(int64_t cid, const std::string& expr);
  Status setDimensionDriving(int64_t cid, bool driving);
  Status setDimensionLabel(int64_t cid, double x, double y);
  Status deleteConstraints(const std::vector<int64_t>& ids);
  std::vector<int32_t> applicableConstraints(const std::vector<int64_t>& ids) const;

  // --- drag
  Status dragBegin(const std::vector<int64_t>& ids, double x, double y);
  Status dragMove(double x, double y);
  Status dragEnd(bool commit);
  bool dragging() const { return drag_ != nullptr; }

  // --- snapping / picking
  bs_snap snap(double x, double y, double radius, const double* from, const std::set<int64_t>& exclude) const;
  Status applySnap(int64_t pointId, const bs_snap& s, int64_t* outConstraint);
  Status applySnapRaw(int64_t pointId, const bs_snap& s, int64_t* outConstraint);
  std::vector<int64_t> pick(double x, double y, double radius, int32_t filter) const;
  // Points joined by COINCIDENT into one: hidden point -> the point shown for the group.
  std::map<int64_t, int64_t> mergedPoints() const;
  // Highest entity id now; entities created later have larger ids (autoJoin).
  int64_t entityMark() const { return ents_.empty() ? INT64_MIN : ents_.rbegin()->first; }
  // Joins points of entities created after `mark` to existing points (COINCIDENT) and
  // curves (POINT_ON_CURVE) closer than kJoinTol, and existing points lying on the new
  // curves. Part of the creating step (no own undo step). Returns constraints added.
  int autoJoin(int64_t mark);
  static constexpr double kJoinTol = 0.05;  // mm
  std::vector<int64_t> pickRect(double x1, double y1, double x2, double y2, bool window) const;

  // --- solving
  // Full solve + diagnosis. Called automatically after every edit.
  void solve();
  // Parameters changed outside (params panel): re-read dimension values + solve.
  void onParamsChanged();
  // Solve + diagnose without writing anything to the parameter table (read-only copies).
  void analyze();
  const SolveInfo& solveInfo() const { return info_; }

  // --- output
  const bs_sk_snapshot* snapshot();
  json dimensionsJson() const;
  std::vector<Region> regions() const;
  json profilesJson(int64_t featureId) const;
  std::optional<std::string> profileAt(double x, double y, int64_t featureId) const;

  // --- session undo (snapshot based; includes owned dimension params)
  void pushUndo();
  bool undo();
  bool redo();
  bool canUndo() const { return !undo_.empty(); }
  bool canRedo() const { return !redo_.empty(); }
  void clearUndo() { undo_.clear(); redo_.clear(); }

  // --- persistence (geometry + constraints; params live in the ParamTable)
  json toJson() const;
  Status fromJson(const json& j);
  // Full state incl. owned params (for undo / discard).
  json stateJson() const;
  void restoreState(const json& j);

  // --- access
  const std::map<int64_t, Entity>& entities() const { return ents_; }
  const std::map<int64_t, Constraint>& constraints() const { return cons_; }
  const Entity* entity(int64_t id) const;
  const Constraint* constraint(int64_t id) const;
  double measure(const Constraint& c) const;
  // Point coordinates (works for the built-in origin).
  bool pointXY(int64_t id, double* x, double* y) const;

  ParamTable* params() const { return params_; }

 private:
  friend class Solver;
  ParamTable* params_;
  int64_t owner_;
  IdAlloc alloc_;
  std::map<int64_t, Entity> ents_;
  std::map<int64_t, Constraint> cons_;
  std::map<int64_t, Pattern> pats_;
  std::map<int64_t, Picture> pics_;
  SolveInfo info_;

  // snapshot cache
  bool snapDirty_ = true;
  uint64_t revision_ = 0;
  std::vector<bs_sk_entity> snapEnts_;
  std::vector<bs_sk_constraint> snapCons_;
  bs_sk_snapshot snap_{};

  std::vector<json> undo_, redo_;

  struct Drag;
  std::unique_ptr<Drag> drag_;

  void dropEmptyPictures();
  std::set<int64_t> picturesOf(const std::vector<int64_t>& ids) const;
  void wholePictures(std::vector<int64_t>& curves) const;  // adds the rest of touched pictures
  void placePicture(int64_t id, double dx, double dy, double angle, double cx, double cy, double scale);
  bool onlyPictures(const std::vector<int64_t>& refs) const;  // nothing there can move
  Status fewPictureCurves(const std::vector<int64_t>& curves) const;
  // Copies of whole pictures are pictures of their own.
  void copyPictures(const std::vector<int64_t>& src, const std::vector<int64_t>& created, double dx, double dy,
                    double angle, double cx, double cy, double scale);
  bool packable(const Entity& e) const;
  json picturesToJson(std::set<int64_t>* packed) const;
  void picturesFromJson(const json& j);

  int64_t newId() { return alloc_(); }
  int64_t addPointRaw(double x, double y, int64_t parent);
  int64_t addLineRaw(double x1, double y1, double x2, double y2, bool construction = false);
  int64_t addArcRaw(double cx, double cy, double r, double a0, double a1, bool construction = false);
  int64_t addCircleRaw(double cx, double cy, double r, bool construction = false);
  int64_t addConsRaw(int32_t type, std::initializer_list<int64_t> refs);
  Status basicOnly(const std::vector<int64_t>& ids) const;
  std::vector<int64_t> normalizeSelection(const std::vector<int64_t>& ids, Status* st) const;
  using PtMap = std::function<void(double, double, double*, double*)>;
  Status copyTransformed(const std::vector<int64_t>& curves, const PtMap& T, double rot, bool keepHV,
                         std::vector<int64_t>* created, bool linked = false, double scale = 1);
  // Builds the copies of `pat` (kind, src set) from `def` (no undo, no solve).
  Status buildPattern(Pattern& pat, const json& def, json* out);
  // Constraints entirely inside `curves`, re-created on the mapped copies.
  void copyInternal(const std::map<int64_t, int64_t>& m, const PtMap& T, bool keepHV, bool dims,
                    std::optional<std::vector<Constraint>>* inner = nullptr);
  std::map<int64_t, int64_t> curveMap(const std::vector<int64_t>& a, const std::vector<int64_t>& b) const;
  void dissolvePattern(int64_t id);
  // Source constraints onto pattern copy `copy` (marked with the pattern id).
  void patternCopyCons(int64_t pat, const std::vector<int64_t>& src, const std::vector<int64_t>& copy, const PtMap& T,
                       bool keepHV, std::optional<std::vector<Constraint>>* inner, bool dims = true);
  void patternsOnDelete(const std::set<int64_t>& del);
  int64_t addEllipseRaw(double cx, double cy, double a, double b, double rot, bool arc, double t0, double t1,
                        bool construction);
  int64_t addSplineRaw(const std::vector<std::array<double, 2>>& poles, const std::vector<double>& weights,
                       const std::vector<double>& flatKnots, int degree, bool construction);
  Status cutCurve(int64_t id, double x, double y, bool trim, json* out);
  Status trimOrBreak(int64_t id, double x, double y, bool trim, json* out);
  int64_t pieceOf(int64_t id, double s0, double s1, bool keepId);
  void attachTo(int64_t pt, int64_t other, int64_t otherPt);
  void dropConstraints(const std::function<bool(const Constraint&)>& drop);
  void deleteEntitiesNoUndo(const std::vector<int64_t>& ids);
  int64_t addDimRaw(int32_t type, std::initializer_list<int64_t> refs, const std::string& expr, double lx, double ly);
  void touch() { snapDirty_ = true; ++revision_; }
  Status validateRefs(int32_t type, const std::vector<int64_t>& refs, std::vector<int64_t>* norm) const;
  void eraseRaw(const std::set<int64_t>& del);
  void inheritFromDeletedPoints(const std::set<int64_t>& del);
  void initOrientation(Constraint& c) const;
  void syncCurvePoints();  // circle/arc derived data from points
  void refreshDimensionValues();
  int32_t dimKindOf(int32_t type) const;
  Status addSingleConstraint(int32_t type, const std::vector<int64_t>& refs, int64_t* out, bool autoCreated);
  void refreshPatternFunctions();  // formulas of arrays after a parameter change
  // Moves projections from where the sketch last held to where they are now in small steps, with
  // dimensions going to their new values alongside: everything keeps its side of the model.
  struct Held {
    uint64_t revision = 0;
    std::map<int64_t, Entity> ents;
    std::map<int64_t, double> values;
  };
  Held held_;  // the last solved state before parameters changed; good while `revision` matches
  Held holdNow() const;
  bool carryExternals(const Held& from);
  // Try to add a constraint; rejects on conflict/redundancy/solve failure.
  Status commitConstraint(Constraint c, int64_t* out, const json* preState = nullptr);
  // `turning`: id of a just added direction constraint (see Solver::build), else 0.
  bool runSolve(SolveInfo* info, bool diagnose, int64_t turning = 0);
  bool approach(int64_t turning = 0);  // solves by continuation from the current geometry
  int32_t dofWithout(int64_t cid);  // DOF with one constraint left out
  // While drawing and snapping only these (points, circles, arcs) should move; the rest is held
  // unless there is no other way. Empty: everything moves alike.
  std::set<int64_t> movable_;
  bool collapsedSince(const std::map<int64_t, Entity>& before, double ratio) const;
  double residualOf(const Constraint& c);  // error of a constraint on the current geometry
};

const char* constraintTypeName(int32_t t);
int32_t constraintTypeFromName(const std::string& s);

}  // namespace bs::sk
