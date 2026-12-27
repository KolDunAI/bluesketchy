#pragma once

#include <cmath>

namespace bs::light {

constexpr double kPi = 3.14159265358979323846;

struct V3 {
  double x = 0, y = 0, z = 0;
  V3() = default;
  V3(double a, double b, double c) : x(a), y(b), z(c) {}
  explicit V3(const double* p) : x(p[0]), y(p[1]), z(p[2]) {}
  explicit V3(const float* p) : x(p[0]), y(p[1]), z(p[2]) {}
  V3 operator+(const V3& o) const { return {x + o.x, y + o.y, z + o.z}; }
  V3 operator-(const V3& o) const { return {x - o.x, y - o.y, z - o.z}; }
  V3 operator*(double k) const { return {x * k, y * k, z * k}; }
  double len() const { return std::sqrt(x * x + y * y + z * z); }
  V3 unit() const {
    double l = len();
    return l > 0 ? *this * (1 / l) : *this;
  }
  void to(double* p) const { p[0] = x, p[1] = y, p[2] = z; }
};
inline double dot(const V3& a, const V3& b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline V3 cross(const V3& a, const V3& b) {
  return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}

}  // namespace bs::light
