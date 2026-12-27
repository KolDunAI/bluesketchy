#include <cmath>

#include "bluesketch.h"
#include "doctest/doctest.h"
#include "expr/expr.h"

using namespace bs;

static bool ev(const char* s, int32_t dim, double* v, ExprError* e = nullptr, LengthUnit u = LengthUnit::mm) {
  Expr x;
  ExprError err;
  auto names = [](const std::string& n) -> std::optional<int64_t> {
    if (n == "w") return 1;
    if (n == "a") return 2;
    if (n == "n") return 3;
    if (n == "ширина") return 4;
    return std::nullopt;
  };
  auto vals = [](int64_t id) -> std::optional<Quantity> {
    if (id == 1) return Quantity{40, {1, 0}};
    if (id == 2) return Quantity{M_PI / 6, {0, 1}};
    if (id == 3) return Quantity{4, {0, 0}};
    if (id == 4) return Quantity{10, {1, 0}};
    return std::nullopt;
  };
  if (!x.compile(s, names, &err)) { if (e) *e = err; return false; }
  Quantity q;
  if (!x.eval(vals, dim, u, &q, &err)) { if (e) *e = err; return false; }
  *v = q.v;
  return true;
}

TEST_CASE("expr: literals and units") {
  double v;
  CHECK(ev("25", kDimLength, &v)); CHECK(v == doctest::Approx(25));
  CHECK(ev("2.5 cm", kDimLength, &v)); CHECK(v == doctest::Approx(25));
  CHECK(ev("1 in", kDimLength, &v)); CHECK(v == doctest::Approx(25.4));
  CHECK(ev("1\"", kDimLength, &v)); CHECK(v == doctest::Approx(25.4));
  CHECK(ev("2", kDimLength, &v, nullptr, LengthUnit::in)); CHECK(v == doctest::Approx(50.8));
  CHECK(ev("90", kDimAngle, &v)); CHECK(v == doctest::Approx(M_PI / 2));
  CHECK(ev("45°", kDimAngle, &v)); CHECK(v == doctest::Approx(M_PI / 4));
  CHECK(ev("1,5", kDimLength, &v)); CHECK(v == doctest::Approx(1.5));
  CHECK(ev("1e1 mm", kDimLength, &v)); CHECK(v == doctest::Approx(10));
}

TEST_CASE("expr: arithmetic and refs") {
  double v;
  CHECK(ev("w / 2", kDimLength, &v)); CHECK(v == doctest::Approx(20));
  CHECK(ev("w/2 + 3", kDimLength, &v)); CHECK(v == doctest::Approx(23));
  CHECK(ev("w × 2 − 5 mm", kDimLength, &v)); CHECK(v == doctest::Approx(75));
  CHECK(ev("-2^2", kDimNone, &v)); CHECK(v == doctest::Approx(-4));
  CHECK(ev("sqrt(w^2 + (30 mm)^2)", kDimLength, &v)); CHECK(v == doctest::Approx(50));
  CHECK(ev("w - 2 * n * 1 mm", kDimLength, &v)); CHECK(v == doctest::Approx(32));
  CHECK(ev("ширина*2", kDimLength, &v)); CHECK(v == doctest::Approx(20));
  CHECK(ev("max(w, 50)", kDimLength, &v)); CHECK(v == doctest::Approx(50));
  CHECK(ev("min(1,5; 2)", kDimNone, &v));  // ';' separator ok, comma inside call is separator
  CHECK(ev("sin(a)", kDimNone, &v)); CHECK(v == doctest::Approx(0.5));
  CHECK(ev("sin(30 deg)", kDimNone, &v)); CHECK(v == doctest::Approx(0.5));
  CHECK(ev("sin(pi/2)", kDimNone, &v)); CHECK(v == doctest::Approx(1));
  CHECK(ev("atan(1)", kDimAngle, &v)); CHECK(v == doctest::Approx(M_PI / 4));
  CHECK(ev("a * 2", kDimAngle, &v)); CHECK(v == doctest::Approx(M_PI / 3));
  CHECK(ev("pi * 10", kDimLength, &v)); CHECK(v == doctest::Approx(M_PI * 10));
  CHECK(ev("round(12.6 mm)", kDimLength, &v)); CHECK(v == doctest::Approx(13));
  // A dimensionless parameter acts like a bare number (0.26).
  double n;
  CHECK(ev("n", kDimNone, &n));
  CHECK(ev("n", kDimLength, &v)); CHECK(v == doctest::Approx(n));
  CHECK(ev("n", kDimAngle, &v)); CHECK(v == doctest::Approx(n * M_PI / 180));
  CHECK(ev("w + n", kDimLength, &v)); CHECK(v == doctest::Approx(40 + n));
  // Bare numbers take powers of the default unit too.
  CHECK(ev("sqrt(w^2 + 900)", kDimLength, &v)); CHECK(v == doctest::Approx(50));
  CHECK(ev("(w + 2) * 3", kDimLength, &v)); CHECK(v == doctest::Approx(126));
  // Any dimensionless result is in the field's default unit.
  CHECK(ev("sin(30 deg) * 10", kDimLength, &v)); CHECK(v == doctest::Approx(5));
  CHECK(ev("max(3, 5)", kDimLength, &v)); CHECK(v == doctest::Approx(5));
  CHECK(ev("atan2(1, 1) / a", kDimAngle, &v)); CHECK(v == doctest::Approx(1.5 * M_PI / 180));
  CHECK(ev("2**3", kDimNone, &v)); CHECK(v == doctest::Approx(8));
  CHECK(ev("w * 2**2", kDimLength, &v)); CHECK(v == doctest::Approx(160));
}

TEST_CASE("expr: errors") {
  double v;
  ExprError e;
  CHECK_FALSE(ev("w + a", kDimLength, &v, &e)); CHECK(e.code == BS_ERR_UNITS);
  CHECK_FALSE(ev("w", kDimAngle, &v, &e)); CHECK(e.code == BS_ERR_UNITS);
  CHECK_FALSE(ev("w * w", kDimLength, &v, &e)); CHECK(e.code == BS_ERR_UNITS);
  CHECK_FALSE(ev("n * 2 mm", kDimAngle, &v, &e)); CHECK(e.code == BS_ERR_UNITS);
  CHECK_FALSE(ev("widht + 1", kDimLength, &v, &e)); CHECK(e.code == BS_ERR_NOT_FOUND);
  CHECK(e.pos == 0); CHECK(e.len == 5);
  CHECK_FALSE(ev("(1 + 2", kDimNone, &v, &e)); CHECK(e.code == BS_ERR_PARSE);
  CHECK_FALSE(ev("", kDimNone, &v, &e)); CHECK(e.code == BS_ERR_PARSE);
  CHECK_FALSE(ev("1 / 0", kDimNone, &v, &e));
  CHECK_FALSE(ev("foo(1)", kDimNone, &v, &e));
  CHECK_FALSE(ev("ширина + x", kDimLength, &v, &e)); CHECK(e.pos == 9); CHECK(e.len == 1);  // UTF-16 offsets
}

TEST_CASE("expr: format") {
  CHECK(formatQuantity(25, kDimLength, LengthUnit::mm) == "25 mm");
  CHECK(formatQuantity(25.4, kDimLength, LengthUnit::in) == "1 in");
  CHECK(formatQuantity(M_PI / 4, kDimAngle, LengthUnit::mm) == "45°");
  CHECK(formatQuantity(1.23456, kDimNone, LengthUnit::mm) == "1.235");
}
