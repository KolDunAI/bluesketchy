// 3D frame of a plane: origin, x, y and normal.
#pragma once

namespace bs {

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
