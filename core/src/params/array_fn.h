// Per-instance functions of arrays (API 0.28): the scale, turn and offset of
// every copy can follow a formula of the array's own variables, e.g.
//   angle = 30 deg * sin(_% * 180 deg)      scale = 1 + row / 10
// Variables by array kind (copy k of n, the original is k = 0):
//   all:      i (index), n (count)
//   circular: angle (its turn about the centre), _% (0 at the original .. 1 at the last copy)
//   grid:     row, col (from 0), w_% / h_% (0 .. 1 across columns / rows)
//   path:     length (distance along the path), curr_angle (turn of the path
//             tangent from the start), length_% (0 .. 1 along the path)
// User parameters of the document can be used too.
#pragma once

#include <string>
#include <utility>
#include <vector>

#include "params/params.h"

namespace bs {

struct ArrayMods {
  std::string scale, angle, x, y, z;  // empty = identity (1, 0, 0, 0, 0)
  std::string ax, ay, az;             // turn about X/Y/Z axes (rad), on top of `angle`
  bool any() const {
    return !scale.empty() || !angle.empty() || !x.empty() || !y.empty() || !z.empty() || !ax.empty() ||
           !ay.empty() || !az.empty();
  }
  json toJson() const;
  // object {"scale","angle","angle_x","angle_y","angle_z","x_offset","y_offset","z_offset"}
  static ArrayMods fromJson(const json& j);
};

struct ModValue {
  double s = 1, a = 0, x = 0, y = 0, z = 0;  // scale, turn (rad), offsets (mm)
  double ax = 0, ay = 0, az = 0;             // turns about X/Y/Z axes (rad)
  bool identity() const { return s == 1 && a == 0 && x == 0 && y == 0 && z == 0 && ax == 0 && ay == 0 && az == 0; }
};

// One copy's variables: name -> value (angles in rad with angle dimension).
using ArrayVars = std::vector<std::pair<std::string, Quantity>>;

inline Quantity qNum(double v) { return {v, {}}; }
inline Quantity qLen(double v) { return {v, {1, 0}}; }
inline Quantity qAng(double v) { return {v, {0, 1}}; }

// Evaluates the formulas for every copy. A bare number is a scale factor,
// degrees for the angle and mm for offsets. Errors name the field
// ("scale: ...") and keep the expression position.
Status evalArrayMods(const ArrayMods& m, const std::vector<ArrayVars>& vars, const ParamTable* params,
                     int64_t contextFeature, std::vector<ModValue>* out);

}  // namespace bs
