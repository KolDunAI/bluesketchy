#include "bluesketch.h"
#include "doctest/doctest.h"
#include "params/params.h"

using namespace bs;

TEST_CASE("params: add, formula, rename, cycle, delete") {
  ParamTable t;
  int64_t w, wall, d1;
  REQUIRE(t.add("width", "40 mm", "", ParamKind::User, 0, kDimAny, &w).ok());
  REQUIRE(t.add("wall", "width / 20", "", ParamKind::User, 0, kDimAny, &wall).ok());
  CHECK(*t.value(wall) == doctest::Approx(2));
  REQUIRE(t.add("", "width - 2*wall", "", ParamKind::Dimension, 0, kDimLength, &d1).ok());
  CHECK(t.get(d1)->name == "d1");
  CHECK(*t.value(d1) == doctest::Approx(36));
  CHECK(t.setExpr(w, "100").ok());
  CHECK(*t.value(d1) == doctest::Approx(90));

  // cycle
  Status s = t.setExpr(w, "d1 * 2");
  CHECK(s.code == BS_ERR_CYCLE);
  CHECK(s.items.size() >= 2);
  CHECK(*t.value(d1) == doctest::Approx(90));  // unchanged

  // rename propagates
  CHECK(t.rename(w, "shaft_d").ok());
  CHECK(t.get(wall)->expr.source() == "shaft_d / 20");
  CHECK(t.get(d1)->expr.source() == "shaft_d - 2*wall");
  CHECK(t.rename(w, "wall").code == BS_ERR_NAME_TAKEN);
  CHECK(t.rename(w, "sin").code == BS_ERR_NAME_TAKEN);

  // delete in use
  CHECK(t.remove(wall, false).code == BS_ERR_IN_USE);
  CHECK(t.remove(wall, true).ok());
  CHECK(*t.value(d1) == doctest::Approx(90));
  CHECK(t.get(d1)->expr.source().find("wall") == std::string::npos);

  // d numbers are never reused
  int64_t d2;
  REQUIRE(t.add("", "5", "", ParamKind::Dimension, 0, kDimLength, &d2).ok());
  CHECK(t.get(d2)->name == "d2");
  t.remove(d2, true);
  int64_t d3;
  REQUIRE(t.add("", "5", "", ParamKind::Dimension, 0, kDimLength, &d3).ok());
  CHECK(t.get(d3)->name == "d3");

  // dimension change that breaks users
  int64_t ang;
  REQUIRE(t.add("ang", "10 mm", "", ParamKind::User, 0, kDimAny, &ang).ok());
  int64_t d4;
  REQUIRE(t.add("", "ang * 2", "", ParamKind::Dimension, 0, kDimLength, &d4).ok());
  CHECK(t.setExpr(ang, "30 deg").code == BS_ERR_UNITS);
  CHECK(*t.value(d4) == doctest::Approx(20));
}

TEST_CASE("params: forward references along the timeline") {
  ParamTable t;
  std::map<int64_t, int32_t> order = {{100, 0}, {200, 1}};
  t.setOrderFn([&](int64_t f) { auto it = order.find(f); return it == order.end() ? -1 : it->second; });
  int64_t a, b, u;
  REQUIRE(t.add("", "10", "", ParamKind::Feature, 100, kDimLength, &a).ok());
  REQUIRE(t.add("", "d1 * 2", "", ParamKind::Feature, 200, kDimLength, &b).ok());
  int64_t c;
  REQUIRE(t.add("", "7", "", ParamKind::Feature, 200, kDimLength, &c).ok());
  // feature 100 cannot reference d3 (owned by later feature 200)
  CHECK(t.setExpr(a, "d3").code == BS_ERR_FORWARD_REF);
  CHECK(t.setExpr(a, "d2").code == BS_ERR_CYCLE);
  // via a user param
  REQUIRE(t.add("u", "d3 + 1", "", ParamKind::User, 0, kDimAny, &u).ok());
  CHECK(t.setExpr(a, "u").code == BS_ERR_FORWARD_REF);
  Quantity q;
  CHECK(t.evalExpr("u", 100, kDimLength, &q).code == BS_ERR_FORWARD_REF);
  CHECK(t.evalExpr("u", 0, kDimLength, &q).ok());
  // moving: swap order -> invalid
  order = {{100, 1}, {200, 0}};
  CHECK(t.validateOrder().code == BS_ERR_FORWARD_REF);
}

TEST_CASE("params: json roundtrip") {
  ParamTable t;
  int64_t w, d;
  t.add("width", "40 mm", "Ширина", ParamKind::User, 0, kDimAny, &w);
  t.add("", "width/2", "", ParamKind::Dimension, 7, kDimLength, &d);
  json j = t.toJson();
  ParamTable t2;
  t2.fromJson(j);
  CHECK(*t2.value(d) == doctest::Approx(20));
  CHECK(t2.get(w)->comment == "Ширина");
  int64_t d2;
  t2.add("", "1", "", ParamKind::Dimension, 7, kDimLength, &d2);
  CHECK(t2.get(d2)->name == "d2");
}
