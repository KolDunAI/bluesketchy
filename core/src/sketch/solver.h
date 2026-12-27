// Bridge between the BlueSketch sketch model and PlaneGCS.
#pragma once

#include <deque>
#include <map>
#include <set>
#include <memory>
#include <vector>

#include "sketch/sketch.h"

namespace GCS {
class System;
class Point;
class Line;
class Circle;
class Arc;
class Ellipse;
class ArcOfEllipse;
class BSpline;
}  // namespace GCS

namespace bs::sk {

class Solver {
 public:
  // A temporary (low priority) drag target.
  struct Target {
    int64_t entity;   // point (moves to target) or circle/arc (passes through target)
    double x, y;
  };

  explicit Solver(Sketch& sk);
  ~Solver();

  // Builds the system. `turning` = a direction constraint (horizontal, parallel...) entered
  // through the angle of its line, so that follow() turns the line instead of squashing it.
  void build(const std::vector<Target>* targets = nullptr, int64_t turning = 0);
  // Path-following solve (follow.cpp): geometry slides to the nearest solution without collapsed
  // or flipped lines. Writes back only when it returns true.
  bool follow();
  // Largest constraint error of the current geometry, in mm (normalized by the gradient).
  double maxError() const;
  void writeBack();
  // DOF, redundant / conflicting constraints, fully constrained entities.
  void diagnose(SolveInfo* info);
  // Solves and (if ok) writes geometry back into the sketch. diagnose: also
  // compute DOF / conflicts / fully constrained entities.
  bool solve(bool diagnose, SolveInfo* info);
  void setTarget(size_t i, double x, double y);
  // Current error of one sketch constraint (as built; -1 if it is not in the system).
  double constraintError(int64_t cid);

 private:
  Sketch& sk_;
  std::unique_ptr<GCS::System> sys_;
  std::deque<double> pool_;
  std::vector<double*> unknowns_;
  std::map<int64_t, std::unique_ptr<GCS::Point>> pts_;
  std::map<int64_t, std::unique_ptr<GCS::Line>> lines_;
  std::map<int64_t, std::unique_ptr<GCS::Circle>> circles_;
  std::map<int64_t, std::unique_ptr<GCS::Arc>> arcs_;
  std::map<int64_t, std::unique_ptr<GCS::Ellipse>> ellipses_;  // full ellipses
  std::map<int64_t, std::unique_ptr<GCS::ArcOfEllipse>> earcs_;
  std::map<int64_t, std::unique_ptr<GCS::BSpline>> splines_;
  std::map<int64_t, double*> curveParam_;  // point-on-spline constraint -> its curve parameter
  // Pattern copies nothing else refers to are left out of the system and placed by their
  // pattern's transform after each solve (big arrays cost about as much as one instance).
  std::set<int64_t> passive_;                         // entity ids (curves and their points)
  std::vector<std::pair<int64_t, size_t>> passiveCopies_;  // (pattern id, copy index)
  std::map<int64_t, double*> patTheta_;               // circular pattern -> step angle param
  void choosePassive(const std::vector<Target>* targets);
  void placePassive();
  std::map<int, int64_t> tagToCons_;
  std::vector<std::pair<double*, double*>> targets_;  // (x, y) params
  std::vector<std::unique_ptr<GCS::Point>> targetPts_;

  double* param(double v);
  GCS::Point* point(int64_t id);
  GCS::Line* line(int64_t id);
  GCS::Circle* circleLike(int64_t id);  // circle or arc
  GCS::Ellipse* ellipseLike(int64_t id);  // ellipse or arc of ellipse
  bool addConstraint(const Constraint& c, int tag);
  bool addPattern(const Pattern& p, int tag);
  // Endpoint of curve a joined to an endpoint of curve b by a coincident constraint (0 = none).
  int64_t sharedEndpoint(int64_t a, int64_t b) const;
  // End of a held on curve b by "point on curve" (0 = none).
  int64_t endOnCurve(int64_t a, int64_t b) const;
  bool addTurning(const Constraint& c, int tag);
};

}  // namespace bs::sk
