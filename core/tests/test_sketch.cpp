#include <algorithm>
#include <chrono>
#include <cmath>

#include "doctest/doctest.h"
#include "sketch/sketch.h"

using namespace bs;
using namespace bs::sk;

namespace {
struct Fixture {
  ParamTable params;
  int64_t next = 1000;
  Sketch sk{&params, 1, [this] { return next++; }};
};
const bs_sk_entity* findE(const bs_sk_snapshot* s, int64_t id) {
  for (int i = 0; i < s->n_entities; ++i)
    if (s->entities[i].id == id) return &s->entities[i];
  return nullptr;
}
double lineLen(const Sketch& sk, int64_t id) {
  const Entity* l = sk.entity(id);
  double x1, y1, x2, y2;
  sk.pointXY(l->pts[0], &x1, &y1);
  sk.pointXY(l->pts[1], &x2, &y2);
  return std::hypot(x2 - x1, y2 - y1);
}
}  // namespace

TEST_CASE("sketch: rectangle, dimensions, fully constrained") {
  Fixture f;
  int64_t r[4];
  REQUIRE(f.sk.addRect(1, 1, 31, 21, r).ok());
  auto* s = f.sk.snapshot();
  CHECK(s->dof == 4);
  CHECK(s->solve_status == BS_SOLVE_UNDER);
  int64_t w, h, d;
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "40 mm", true, 0, -5, &w).ok());
  CHECK(lineLen(f.sk, r[0]) == doctest::Approx(40));
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[1]}, "d1 / 2", true, 45, 10, &h).ok());
  CHECK(lineLen(f.sk, r[1]) == doctest::Approx(20));
  // corner to origin
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(r[0])->pts[0], BS_SK_ORIGIN}, &d).ok());
  s = f.sk.snapshot();
  CHECK(s->dof == 0);
  CHECK(s->solve_status == BS_SOLVE_OK);
  CHECK((findE(s, r[2])->flags & BS_SKE_FULLY_CONSTRAINED));
  // formula follows
  REQUIRE(f.sk.setDimensionExpr(w, "60").ok());
  CHECK(lineLen(f.sk, r[1]) == doctest::Approx(30));
  auto dims = f.sk.dimensionsJson();
  CHECK(dims.size() == 2);
  CHECK(dims[1]["formula"] == true);
  CHECK(dims[1]["display"] == "30 mm");
  CHECK(dims[0]["name"] == "d1");
  // redundant / conflicting
  int64_t x;
  Status st = f.sk.addConstraint(BS_SKC_HORIZONTAL, {r[0]}, &x);
  CHECK(st.code == BS_ERR_REDUNDANT);
  st = f.sk.addDimension(BS_SKC_DISTANCE, {r[2]}, "50", true, 0, 0, &x);
  CHECK((st.code == BS_ERR_OVERCONSTRAINED || st.code == BS_ERR_REDUNDANT));
  CHECK(f.sk.constraints().size() == 11);
  CHECK(f.params.find("d3").has_value() == false);  // rejected dimension does not burn d3
  // reference dimension measures
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[2]}, nullptr, false, 0, 0, &x).ok());
  CHECK(f.sk.constraint(x)->value == doctest::Approx(60));
  CHECK(*f.params.value(f.sk.constraint(x)->paramId) == doctest::Approx(60));
}

TEST_CASE("sketch: undo/redo within session") {
  Fixture f;
  int64_t l;
  REQUIRE(f.sk.addLine(0, 0, 10, 0, &l).ok());
  int64_t d;
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {l}, "25", true, 0, 0, &d).ok());
  CHECK(lineLen(f.sk, l) == doctest::Approx(25));
  CHECK(f.sk.undo());
  CHECK(f.sk.constraints().empty());
  CHECK(f.params.all().empty());
  CHECK(lineLen(f.sk, l) == doctest::Approx(10));
  CHECK(f.sk.redo());
  CHECK(lineLen(f.sk, l) == doctest::Approx(25));
  CHECK(f.params.all().size() == 1);
}

TEST_CASE("sketch: drag keeps constraints") {
  Fixture f;
  int64_t r[4];
  REQUIRE(f.sk.addRect(0, 0, 30, 20, r).ok());
  int64_t corner = f.sk.entity(r[2])->pts[0];  // top-right
  REQUIRE(f.sk.dragBegin({corner}, 30, 20).ok());
  for (int k = 1; k <= 10; ++k) REQUIRE(f.sk.dragMove(30 + k, 20 + k).ok());
  REQUIRE(f.sk.dragEnd(true).ok());
  double x, y;
  f.sk.pointXY(corner, &x, &y);
  CHECK(x == doctest::Approx(40).epsilon(1e-6));
  CHECK(y == doctest::Approx(30).epsilon(1e-6));
  // still a rectangle
  const Entity* top = f.sk.entity(r[2]);
  double x1, y1, x2, y2;
  f.sk.pointXY(top->pts[0], &x1, &y1);
  f.sk.pointXY(top->pts[1], &x2, &y2);
  CHECK(y1 == doctest::Approx(y2));
  CHECK(f.sk.canUndo());
  // cancel drag restores
  REQUIRE(f.sk.dragBegin({corner}, 40, 30).ok());
  REQUIRE(f.sk.dragMove(100, 100).ok());
  REQUIRE(f.sk.dragEnd(false).ok());
  f.sk.pointXY(corner, &x, &y);
  CHECK(x == doctest::Approx(40));
}

TEST_CASE("sketch: circle, arc, tangent, profiles") {
  Fixture f;
  int64_t r[4];
  REQUIRE(f.sk.addRect(0, 0, 40, 30, r).ok());
  int64_t c;
  REQUIRE(f.sk.addCircle(20, 15, 5, &c).ok());
  auto regions = f.sk.regions();
  REQUIRE(regions.size() == 2);
  // rectangle with hole + circle disk
  const Region* plate = regions[0].holes.empty() ? &regions[1] : &regions[0];
  const Region* disk = regions[0].holes.empty() ? &regions[0] : &regions[1];
  CHECK(plate->holes.size() == 1);
  CHECK(plate->area == doctest::Approx(1200 - M_PI * 25).epsilon(1e-3));
  CHECK(disk->area == doctest::Approx(M_PI * 25).epsilon(1e-3));
  auto at = f.sk.profileAt(2, 2, 7);
  REQUIRE(at);
  CHECK(at->find("|") != std::string::npos);  // the plate (has a hole)
  auto at2 = f.sk.profileAt(20, 15, 7);
  REQUIRE(at2);
  CHECK(at2->find("|") == std::string::npos);
  CHECK(at2->rfind("sketch:7/region:", 0) == 0);

  // A line across the rectangle splits it into two regions.
  int64_t l;
  REQUIRE(f.sk.addLine(0, 25, 40, 25, &l).ok());
  CHECK(f.sk.regions().size() == 3);
  // Tangent circle to line
  int64_t c2, t;
  REQUIRE(f.sk.addCircle(10, 20, 3, &c2).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_TANGENT, {c2, l}, &t).ok());
  const Entity* ce = f.sk.entity(c2);
  double cx, cy;
  f.sk.pointXY(ce->pts[0], &cx, &cy);
  double lx1, ly1, lx2, ly2;
  f.sk.pointXY(f.sk.entity(l)->pts[0], &lx1, &ly1);
  f.sk.pointXY(f.sk.entity(l)->pts[1], &lx2, &ly2);
  double dist = std::abs((lx2 - lx1) * (cy - ly1) - (ly2 - ly1) * (cx - lx1)) / std::hypot(lx2 - lx1, ly2 - ly1);
  CHECK(dist == doctest::Approx(ce->r));

  // arc by 3 points
  int64_t a;
  REQUIRE(f.sk.addArc3pt(50, 0, 60, 10, 70, 0, &a).ok());
  const Entity* ae = f.sk.entity(a);
  CHECK(ae->r == doctest::Approx(10));
  int64_t rd;
  REQUIRE(f.sk.addDimension(BS_SKC_RADIUS, {a}, "12", true, 0, 0, &rd).ok());
  CHECK(f.sk.entity(a)->r == doctest::Approx(12));
}

TEST_CASE("sketch: slot-like closed contour of lines and arcs") {
  Fixture f;
  int64_t l1, l2, a1, a2, c;
  REQUIRE(f.sk.addLine(0, 0, 20, 0, &l1).ok());
  REQUIRE(f.sk.addLine(20, 10, 0, 10, &l2).ok());
  REQUIRE(f.sk.addArc(20, 5, 5, -M_PI / 2, M_PI / 2, &a1).ok());
  REQUIRE(f.sk.addArc(0, 5, 5, M_PI / 2, 3 * M_PI / 2, &a2).ok());
  auto P = [&](int64_t e, int k) { return f.sk.entity(e)->pts[k]; };
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {P(l1, 1), P(a1, 1)}, &c).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {P(a1, 2), P(l2, 0)}, &c).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {P(l2, 1), P(a2, 1)}, &c).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {P(a2, 2), P(l1, 0)}, &c).ok());
  auto rs = f.sk.regions();
  REQUIRE(rs.size() == 1);
  CHECK(rs[0].area == doctest::Approx(200 + M_PI * 25).epsilon(1e-3));
  CHECK(rs[0].outer.segs.size() == 4);
}

TEST_CASE("sketch: snapping and picking") {
  Fixture f;
  int64_t l;
  REQUIRE(f.sk.addLine(0, 0, 10, 0, &l).ok());
  bs_snap s = f.sk.snap(10.3, 0.2, 1.0, nullptr, {});
  CHECK(s.kind == BS_SNAP_POINT);
  CHECK(s.target == f.sk.entity(l)->pts[1]);
  s = f.sk.snap(5.1, 0.3, 1.0, nullptr, {});
  CHECK(s.kind == BS_SNAP_MIDPOINT);
  s = f.sk.snap(0.2, -0.3, 1.0, nullptr, {});
  CHECK(s.kind == BS_SNAP_POINT);  // line start beats origin? both at 0,0: a point snap
  double from[2] = {10, 0};
  s = f.sk.snap(20, 0.4, 1.0, from, {l});
  CHECK(s.kind == BS_SNAP_HORIZONTAL);
  CHECK(s.y == doctest::Approx(0));

  // draw second line from the end, snap applies coincident + horizontal
  int64_t l2;
  REQUIRE(f.sk.addLine(10, 0, 20, 0.4, &l2).ok());
  bs_snap e = f.sk.snap(10, 0, 1.0, nullptr, {l2});
  int64_t cc;
  REQUIRE(f.sk.applySnap(f.sk.entity(l2)->pts[0], e, &cc).ok());
  REQUIRE(f.sk.applySnap(f.sk.entity(l2)->pts[1], s, &cc).ok());
  CHECK((f.sk.snapshot()->constraints[1].flags & BS_SKC_F_AUTO));
  double x, y;
  f.sk.pointXY(f.sk.entity(l2)->pts[1], &x, &y);
  CHECK(y == doctest::Approx(0).epsilon(1e-6));

  auto ids = f.sk.pick(10, 0.1, 0.5, BS_PICK_ALL);
  REQUIRE(ids.size() >= 2);
  const Entity* first = f.sk.entity(ids[0]);
  CHECK(first->type == Point);
  auto win = f.sk.pickRect(-1, -1, 11, 1, true);
  CHECK(std::find(win.begin(), win.end(), l) != win.end());
  CHECK(std::find(win.begin(), win.end(), l2) == win.end());
  auto cross = f.sk.pickRect(-1, -1, 11, 1, false);
  CHECK(std::find(cross.begin(), cross.end(), l2) != cross.end());
}

TEST_CASE("sketch: center and rotated rectangles, applicable constraints") {
  Fixture f;
  int64_t r[5];
  REQUIRE(f.sk.addRectCenter(0, 0, 10, 5, r).ok());
  double x, y;
  f.sk.pointXY(r[4], &x, &y);
  CHECK(x == doctest::Approx(0));
  int64_t c;
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {r[4], BS_SK_ORIGIN}, &c).ok());
  int64_t d1, d2;
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "30", true, 0, 0, &d1).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[1]}, "10", true, 0, 0, &d2).ok());
  CHECK(f.sk.snapshot()->dof == 0);
  double bx, by;
  f.sk.pointXY(f.sk.entity(r[0])->pts[0], &bx, &by);
  CHECK(bx == doctest::Approx(-15));
  CHECK(by == doctest::Approx(-5));

  int64_t q[4];
  REQUIRE(f.sk.addRect3pt(50, 0, 60, 10, 50, 20, q).ok());
  CHECK(lineLen(f.sk, q[0]) == doctest::Approx(std::sqrt(200.0)));
  auto types = f.sk.applicableConstraints({q[0], q[1]});
  CHECK(std::find(types.begin(), types.end(), BS_SKC_ANGLE) != types.end());
  CHECK(std::find(types.begin(), types.end(), BS_SKC_TANGENT) == types.end());
}

TEST_CASE("sketch: json roundtrip and delete") {
  Fixture f;
  int64_t r[4];
  f.sk.addRect(0, 0, 30, 20, r);
  int64_t d;
  f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "35", true, 0, 0, &d);
  json j = f.sk.toJson();
  Sketch s2(&f.params, 1, [&] { return f.next++; });
  REQUIRE(s2.fromJson(j).ok());
  s2.solve();
  CHECK(lineLen(s2, r[0]) == doctest::Approx(35));
  CHECK(s2.snapshot()->dof == 3);
  REQUIRE(s2.deleteEntities({r[0]}).ok());
  CHECK(s2.entity(r[0]) == nullptr);
  CHECK(f.params.all().empty());  // the dimension param went with the line
}

TEST_CASE("sketch: drag benchmark (200 entities)") {
  Fixture f;
  // 25 chained rectangles with dimensions = 100 lines + 100 points-ish
  int64_t first = 0;
  for (int i = 0; i < 25; ++i) {
    int64_t r[4];
    REQUIRE(f.sk.addRect(i * 12, 0, i * 12 + 10, 8, r).ok());
    int64_t d;
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 0, 0, &d).ok());
    if (!first) first = f.sk.entity(r[2])->pts[0];
  }
  REQUIRE(f.sk.dragBegin({first}, 10, 8).ok());
  auto t0 = std::chrono::steady_clock::now();
  int n = 60;
  for (int k = 1; k <= n; ++k) REQUIRE(f.sk.dragMove(10 + k * 0.1, 8 + k * 0.1).ok());
  auto t1 = std::chrono::steady_clock::now();
  f.sk.dragEnd(true);
  double ms = std::chrono::duration<double, std::milli>(t1 - t0).count() / n;
  MESSAGE("drag solve per frame (", f.sk.entities().size(), " entities): ", ms, " ms");
  CHECK(ms < 20);
}

TEST_CASE("sketch: polygon, slots, tangent at a shared endpoint") {
  Fixture f;
  std::vector<int64_t> pg;
  REQUIRE(f.sk.addPolygon(0, 0, 10, 0, 6, true, &pg).ok());
  REQUIRE(pg.size() == 7);
  auto* s = f.sk.snapshot();
  CHECK(s->solve_status == BS_SOLVE_UNDER);
  CHECK(s->dof == 4);
  for (int k = 0; k < 6; ++k) CHECK(lineLen(f.sk, pg[k]) == doctest::Approx(10));
  CHECK(f.sk.entity(pg[6])->construction);
  // Size by the circle radius: all sides follow.
  int64_t d;
  REQUIRE(f.sk.addDimension(BS_SKC_RADIUS, {pg[6]}, "20", true, 0, 0, &d).ok());
  for (int k = 0; k < 6; ++k) CHECK(lineLen(f.sk, pg[k]) == doctest::Approx(20));

  Fixture g;
  std::vector<int64_t> sq;
  REQUIRE(g.sk.addPolygon(0, 0, 5, 0, 4, false, &sq).ok());  // circumscribed square, apothem 5
  CHECK(g.sk.snapshot()->dof == 4);
  for (int k = 0; k < 4; ++k) CHECK(lineLen(g.sk, sq[k]) == doctest::Approx(10));
  CHECK(g.sk.addPolygon(0, 0, 5, 0, 2, true, &sq).code == BS_ERR_INVALID_ARG);

  Fixture h;
  int64_t sl[5];
  REQUIRE(h.sk.addSlot(0, 0, 20, 0, 6, sl).ok());
  s = h.sk.snapshot();
  CHECK(s->solve_status == BS_SOLVE_UNDER);
  CHECK(h.sk.solveInfo().redundant.empty());
  CHECK(h.sk.solveInfo().conflicting.empty());
  CHECK(s->dof == 5);
  CHECK(lineLen(h.sk, sl[0]) == doctest::Approx(20));
  CHECK(h.sk.entity(sl[1])->r == doctest::Approx(3));
  CHECK(h.sk.entity(sl[4])->construction);
  REQUIRE(h.sk.regions().size() == 1);
  CHECK(h.sk.regions()[0].area == doctest::Approx(20 * 6 + 3.14159265 * 9).epsilon(1e-4));
  // Width by one arc radius: stays a slot.
  REQUIRE(h.sk.addDimension(BS_SKC_RADIUS, {sl[3]}, "5", true, 0, 0, &d).ok());
  CHECK(h.sk.entity(sl[1])->r == doctest::Approx(5));
  double x1, y1, x2, y2;
  h.sk.pointXY(h.sk.entity(sl[0])->pts[0], &x1, &y1);
  h.sk.pointXY(h.sk.entity(sl[2])->pts[1], &x2, &y2);
  CHECK(std::hypot(x2 - x1, y2 - y1) == doctest::Approx(10));

  Fixture a;
  int64_t as[5];
  REQUIRE(a.sk.addArcSlot(0, 0, 20, 0, 1.5707963267948966, 4, as).ok());
  CHECK(a.sk.solveInfo().redundant.empty());
  CHECK(a.sk.snapshot()->dof == 6);
  REQUIRE(a.sk.regions().size() == 1);
  // area = annulus quarter + two half discs = (22^2-18^2)*pi/4 + pi*4
  CHECK(a.sk.regions()[0].area == doctest::Approx((484 - 324) * 3.14159265 / 4 + 3.14159265 * 4).epsilon(1e-4));
  REQUIRE(a.sk.addDimension(BS_SKC_RADIUS, {as[3]}, "3", true, 0, 0, &d).ok());
  CHECK(a.sk.entity(as[0])->r - a.sk.entity(as[2])->r == doctest::Approx(6));
  CHECK(a.sk.entity(as[0])->r + a.sk.entity(as[2])->r == doctest::Approx(2 * a.sk.entity(as[4])->r));
  CHECK(a.sk.entity(as[1])->r == doctest::Approx(3));
  CHECK(a.sk.addArcSlot(0, 0, 2, 0, 1, 4, as).code == BS_ERR_INVALID_ARG);

  // Tangent between a line and an arc joined at an endpoint, already tangent.
  Fixture t;
  int64_t l, arc, c;
  REQUIRE(t.sk.addLine(0, 0, 10, 0, &l).ok());
  REQUIRE(t.sk.addArc(10, 5, 5, -1.5707963267948966, 0.5, &arc).ok());
  REQUIRE(t.sk.addConstraint(BS_SKC_COINCIDENT, {t.sk.entity(l)->pts[1], t.sk.entity(arc)->pts[1]}, &c).ok());
  int dof0 = t.sk.snapshot()->dof;
  REQUIRE(t.sk.addConstraint(BS_SKC_TANGENT, {l, arc}, &c).ok());
  CHECK(t.sk.snapshot()->dof == dof0 - 1);
}

TEST_CASE("sketch: mirror, patterns, chain") {
  Fixture f;
  int64_t r[4], d1, d2;
  REQUIRE(f.sk.addRect(10, 0, 20, 5, r).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 0, 0, &d1).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[1]}, "5", true, 0, 0, &d2).ok());
  int64_t circ;
  REQUIRE(f.sk.addCircle(15, 10, 2, &circ).ok());
  int dof0 = f.sk.snapshot()->dof;

  json m;
  REQUIRE(f.sk.mirror({r[0], r[1], r[2], r[3], circ}, BS_SK_V_AXIS, &m).ok());
  CHECK(m["created"].size() == 5);
  CHECK(f.sk.solveInfo().redundant.empty());
  CHECK(f.sk.snapshot()->dof == dof0);  // copies fully follow the originals
  int64_t mc = m["map"][4][1];
  double x, y;
  f.sk.pointXY(f.sk.entity(mc)->pts[0], &x, &y);
  CHECK(x == doctest::Approx(-15));
  CHECK(y == doctest::Approx(10));
  // Changing the original moves the copy.
  REQUIRE(f.sk.setDimensionExpr(d1, "16").ok());
  int64_t mb = m["map"][0][1];
  CHECK(lineLen(f.sk, mb) == doctest::Approx(16));
  // Arc mirror (orientation reversed, linked).
  int64_t arc;
  REQUIRE(f.sk.addArc(0, -10, 3, 0, 1.0, &arc).ok());
  int dofA = f.sk.snapshot()->dof;
  REQUIRE(f.sk.mirror({arc}, BS_SK_H_AXIS, &m).ok());
  CHECK(f.sk.solveInfo().redundant.empty());
  CHECK(f.sk.snapshot()->dof == dofA);
  const Entity* ma = f.sk.entity(m["created"][0].get<int64_t>());
  f.sk.pointXY(ma->pts[0], &x, &y);
  CHECK(y == doctest::Approx(10));
  CHECK(ma->a1 - ma->a0 == doctest::Approx(1.0));

  // Grid pattern of the rectangle: 3 x 2, copies keep shape and follow sizes.
  Fixture g;
  REQUIRE(g.sk.addRect(0, 0, 10, 5, r).ok());
  REQUIRE(g.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 0, 0, &d1).ok());
  json p;
  REQUIRE(g.sk.patternGrid({r[0], r[1], r[2], r[3]}, 1, 0, 3, 15, 0, 1, 2, 8, &p).ok());
  CHECK(p["copies"].size() == 5);
  CHECK(p["created"].size() == 20);
  CHECK(g.sk.solveInfo().redundant.empty());
  CHECK(g.sk.solveInfo().conflicting.empty());
  CHECK(g.sk.regions().size() == 6);
  REQUIRE(g.sk.setDimensionExpr(d1, "12").ok());
  for (auto& c : p["copies"]) CHECK(lineLen(g.sk, c[0].get<int64_t>()) == doctest::Approx(12));

  // Circular pattern: 6 rotated copies of a rectangle keep being rectangles.
  Fixture c;
  REQUIRE(c.sk.addRect(20, -2, 30, 2, r).ok());
  REQUIRE(c.sk.patternCircular({r[0], r[1], r[2], r[3]}, 0, 0, 6, 6.283185307179586, &p).ok());
  CHECK(p["copies"].size() == 5);
  CHECK(c.sk.solveInfo().redundant.empty());
  CHECK(c.sk.regions().size() == 6);
  int64_t c1 = p["copies"][0][0];  // bottom edge rotated by 60 deg
  double ax, ay, bx, by;
  c.sk.pointXY(c.sk.entity(c1)->pts[0], &ax, &ay);
  c.sk.pointXY(c.sk.entity(c1)->pts[1], &bx, &by);
  CHECK(std::atan2(by - ay, bx - ax) == doctest::Approx(3.14159265358979 / 3));
  CHECK(c.sk.patternCircular({r[0]}, 0, 0, 1, 1, &p).code == BS_ERR_INVALID_ARG);

  // Chain: rectangle edges are one path; a separate circle is its own.
  std::vector<int64_t> ch;
  REQUIRE(c.sk.chain(r[2], &ch).ok());
  CHECK(ch.size() == 4);
  REQUIRE(c.sk.chain(c.sk.entity(r[0])->pts[0], &ch).ok());  // a point selects its path too
  CHECK(ch.size() == 4);
  // Lines touching only geometrically (no constraint) still chain.
  Fixture q;
  int64_t l1, l2, l3;
  REQUIRE(q.sk.addLine(0, 0, 10, 0, &l1).ok());
  REQUIRE(q.sk.addLine(10, 0, 10, 10, &l2).ok());
  REQUIRE(q.sk.addLine(50, 50, 60, 60, &l3).ok());
  REQUIRE(q.sk.chain(l1, &ch).ok());
  CHECK(ch.size() == 2);
}

TEST_CASE("sketch: linked patterns follow any instance; pattern along a path") {
  const double kPi = 3.14159265358979323846;
  int64_t r[4], d;
  json p;
  // Grid: the copies are tied to the source; a size set on a copy changes all.
  Fixture g;
  REQUIRE(g.sk.addRect(0, 0, 10, 5, r).ok());
  int dof0 = g.sk.snapshot()->dof;
  REQUIRE(g.sk.patternGrid({r[0], r[1], r[2], r[3]}, 1, 0, 3, 15, 0, 1, 2, 8, &p).ok());
  CHECK(g.sk.solveInfo().redundant.empty());
  CHECK(g.sk.snapshot()->dof == dof0 + 4);  // only the two step vectors are new
  CHECK(g.sk.patterns().size() == 1);
  int64_t last = p["copies"][4][0];  // bottom edge of instance (2,1)
  REQUIRE(g.sk.addDimension(BS_SKC_DISTANCE, {last}, "14", true, 0, 0, &d).ok());
  CHECK(lineLen(g.sk, r[0]) == doctest::Approx(14));
  for (auto& c : p["copies"]) CHECK(lineLen(g.sk, c[0].get<int64_t>()) == doctest::Approx(14));
  CHECK(g.sk.regions().size() == 6);
  // Spacing: a distance on the first copy moves the whole row.
  int64_t c10 = p["copies"][0][0];
  int64_t dx;
  REQUIRE(g.sk.addDimension(BS_SKC_DISTANCE_X, {g.sk.entity(r[0])->pts[0], g.sk.entity(c10)->pts[0]}, "20", true, 0, 0,
                            &dx).ok());
  double x, y;
  int64_t c20 = p["copies"][1][0];
  g.sk.pointXY(g.sk.entity(c20)->pts[0], &x, &y);
  double x0, y0;
  g.sk.pointXY(g.sk.entity(r[0])->pts[0], &x0, &y0);
  CHECK(x - x0 == doctest::Approx(40));
  // Persistence round trip keeps the link.
  json saved = g.sk.toJson();
  REQUIRE(g.sk.fromJson(saved).ok());
  g.sk.solve();
  CHECK(g.sk.patterns().size() == 1);
  REQUIRE(g.sk.setDimensionExpr(d, "11").ok());
  CHECK(lineLen(g.sk, r[0]) == doctest::Approx(11));
  // Deleting one copy keeps the rest linked; unlinking keeps copies whole.
  REQUIRE(g.sk.deleteEntities({p["copies"][4][0].get<int64_t>(), p["copies"][4][1].get<int64_t>(),
                               p["copies"][4][2].get<int64_t>(), p["copies"][4][3].get<int64_t>()})
              .ok());
  REQUIRE(g.sk.patterns().size() == 1);
  CHECK(g.sk.patterns().begin()->second.copies.size() == 4);
  REQUIRE(g.sk.addDimension(BS_SKC_DISTANCE, {r[1]}, "6", true, 0, 0, &d).ok());
  CHECK(lineLen(g.sk, p["copies"][0][1].get<int64_t>()) == doctest::Approx(6));
  REQUIRE(g.sk.unlinkPattern(p["pattern"].get<int64_t>()).ok());
  CHECK(g.sk.patterns().empty());
  CHECK(g.sk.solveInfo().conflicting.empty());
  CHECK(g.sk.regions().size() == 5);
  REQUIRE(g.sk.undo());
  CHECK(g.sk.patterns().size() == 1);

  // Circular over 360 around the origin: no new freedom, copies follow edits.
  Fixture c;
  REQUIRE(c.sk.addRect(20, -2, 30, 2, r).ok());
  int dofC = c.sk.snapshot()->dof;
  REQUIRE(c.sk.patternCircular({r[0], r[1], r[2], r[3]}, 0, 0, 6, 2 * kPi, &p).ok());
  CHECK(c.sk.solveInfo().redundant.empty());
  CHECK(c.sk.snapshot()->dof == dofC);
  CHECK(c.sk.patterns().begin()->second.center == BS_SK_ORIGIN);
  int64_t e3 = p["copies"][2][1];  // right edge of instance 3
  REQUIRE(c.sk.addDimension(BS_SKC_DISTANCE, {e3}, "7", true, 0, 0, &d).ok());
  CHECK(lineLen(c.sk, r[1]) == doctest::Approx(7));
  for (auto& cp : p["copies"]) CHECK(lineLen(c.sk, cp[1].get<int64_t>()) == doctest::Approx(7));
  int64_t c1 = p["copies"][0][0];
  double ax, ay, bx, by;
  c.sk.pointXY(c.sk.entity(c1)->pts[0], &ax, &ay);
  c.sk.pointXY(c.sk.entity(c1)->pts[1], &bx, &by);
  CHECK(std::atan2(by - ay, bx - ax) == doctest::Approx(kPi / 3));
  // Partial angle: the step stays free (one more degree of freedom).
  Fixture c2;
  REQUIRE(c2.sk.addRect(20, -2, 30, 2, r).ok());
  dofC = c2.sk.snapshot()->dof;
  REQUIRE(c2.sk.patternCircular({r[0], r[1], r[2], r[3]}, 0, 0, 3, kPi / 2, &p).ok());
  CHECK(c2.sk.snapshot()->dof == dofC + 1);
  CHECK(c2.sk.solveInfo().redundant.empty());

  // Along a path: a line then a tangent-free arc; copies stay on it.
  Fixture q;
  int64_t l1, a1, circ;
  REQUIRE(q.sk.addLine(0, 0, 40, 0, &l1).ok());
  REQUIRE(q.sk.addArc(40, 20, 20, -kPi / 2, 0, &a1).ok());
  REQUIRE(q.sk.addConstraint(BS_SKC_COINCIDENT, {q.sk.entity(l1)->pts[1], q.sk.entity(a1)->pts[1]}, nullptr).ok());
  REQUIRE(q.sk.addCircle(0, 0, 2, &circ).ok());
  double L = 40 + 20 * kPi / 2;
  REQUIRE(q.sk.patternPath({circ}, {a1, l1}, 5, 0, true, &p).ok());
  CHECK(q.sk.solveInfo().conflicting.empty());
  CHECK(q.sk.solveInfo().redundant.empty());
  REQUIRE(p["copies"].size() == 4);
  auto centre = [&](int64_t id, double* cx, double* cy) { q.sk.pointXY(q.sk.entity(id)->pts[0], cx, cy); };
  centre(p["copies"][0][0], &x, &y);
  CHECK(x == doctest::Approx(L / 4));
  CHECK(y == doctest::Approx(0).epsilon(1e-6));
  centre(p["copies"][3][0], &x, &y);  // path end
  CHECK(x == doctest::Approx(60));
  CHECK(y == doctest::Approx(20));
  // A radius set on any copy applies to all.
  REQUIRE(q.sk.addDimension(BS_SKC_RADIUS, {p["copies"][2][0].get<int64_t>()}, "3", true, 0, 0, &d).ok());
  CHECK(q.sk.entity(circ)->r == doctest::Approx(3));
  CHECK(q.sk.entity(p["copies"][0][0].get<int64_t>())->r == doctest::Approx(3));
  // Too long a step: clear error.
  CHECK(q.sk.patternPath({circ}, {l1}, 5, 20, false, &p).code == BS_ERR_INVALID_ARG);
  // Deleting the source dissolves the link, copies stay.
  size_t before = q.sk.entities().size();
  REQUIRE(q.sk.deleteEntities({circ}).ok());
  CHECK(q.sk.patterns().empty());
  CHECK(q.sk.entities().size() == before - 2);
}

TEST_CASE("sketch: trim, extend, break, corner, offset, transform") {
  const double kPi = 3.14159265358979323846;
  json o;
  double x, y;
  auto P = [](const Sketch& sk, int64_t curve, int k, double* x, double* y) {
    sk.pointXY(sk.entity(curve)->pts[k], x, y);
  };
  SUBCASE("trim to a crossing, in the middle, nothing crossing") {
    Fixture f;
    int64_t a, v1, v2, lone;
    REQUIRE(f.sk.addLine(0, 0, 10, 0, &a).ok());
    REQUIRE(f.sk.addLine(3, -5, 3, 5, &v1).ok());
    REQUIRE(f.sk.addLine(7, -5, 7, 5, &v2).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_HORIZONTAL, {a}, nullptr).ok());
    REQUIRE(f.sk.trim(a, 5, 0, &o).ok());
    REQUIRE(o["created"].size() == 1);
    int64_t b = o["created"][0];
    P(f.sk, a, 0, &x, &y);
    CHECK(x == doctest::Approx(0));
    P(f.sk, a, 1, &x, &y);
    CHECK(x == doctest::Approx(3));
    P(f.sk, b, 0, &x, &y);
    CHECK(x == doctest::Approx(7));
    P(f.sk, b, 1, &x, &y);
    CHECK(x == doctest::Approx(10));
    CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
    // The cut ends stay on the cutting lines when those move.
    double vx, vy;
    P(f.sk, v1, 0, &vx, &vy);
    REQUIRE(f.sk.dragBegin({v1}, vx, vy).ok());
    REQUIRE(f.sk.dragMove(vx - 1, vy).ok());
    REQUIRE(f.sk.dragEnd(true).ok());
    P(f.sk, v1, 0, &vx, &vy);
    P(f.sk, a, 1, &x, &y);
    CHECK(x == doctest::Approx(vx).epsilon(1e-6));
    CHECK(y == doctest::Approx(0).scale(1));
    // Undo brings back the whole line.
    REQUIRE(f.sk.undo());
    REQUIRE(f.sk.undo());
    CHECK(f.sk.entity(b) == nullptr);
    P(f.sk, a, 1, &x, &y);
    CHECK(x == doctest::Approx(10));
    // Trim of an end span.
    REQUIRE(f.sk.trim(a, 9, 0, &o).ok());
    P(f.sk, a, 1, &x, &y);
    CHECK(x == doctest::Approx(7));
    REQUIRE(f.sk.addLine(20, 20, 30, 20, &lone).ok());
    REQUIRE(f.sk.trim(lone, 25, 20, &o).ok());
    CHECK(f.sk.entity(lone) == nullptr);
  }
  SUBCASE("trim and break a circle") {
    Fixture f;
    int64_t c, l;
    REQUIRE(f.sk.addCircle(0, 0, 5, &c).ok());
    REQUIRE(f.sk.addLine(-10, 0, 10, 0, &l).ok());
    REQUIRE(f.sk.trim(c, 0, 5, &o).ok());
    REQUIRE(o["created"].size() == 1);
    const Entity* arc = f.sk.entity(o["created"][0]);
    REQUIRE(arc);
    CHECK(arc->type == Arc);
    CHECK(arc->r == doctest::Approx(5));
    CHECK(arc->a0 == doctest::Approx(kPi));
    CHECK(arc->a1 == doctest::Approx(2 * kPi));
    CHECK(f.sk.entity(c) == nullptr);
    REQUIRE(f.sk.undo());
    REQUIRE(f.sk.breakAt(c, 0, 5, &o).ok());
    CHECK(o["created"].size() == 2);
    CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
    CHECK(f.sk.regions().size() == 2);
  }
  SUBCASE("extend and break lines") {
    Fixture f;
    int64_t a, v;
    REQUIRE(f.sk.addLine(0, 0, 4, 0, &a).ok());
    REQUIRE(f.sk.addLine(7, -5, 7, 5, &v).ok());
    CHECK(f.sk.extend(a, 1, 0, &o).code == BS_ERR_INVALID_ARG);  // nothing behind the start
    REQUIRE(f.sk.extend(a, 3, 0, &o).ok());
    P(f.sk, a, 1, &x, &y);
    CHECK(x == doctest::Approx(7));
    REQUIRE(f.sk.breakAt(v, 7, 3, &o).ok());
    REQUIRE(o["created"].size() == 1);
    int64_t v2 = o["created"][0];
    P(f.sk, v, 1, &x, &y);
    CHECK(y == doctest::Approx(0));
    P(f.sk, v2, 0, &x, &y);
    CHECK(y == doctest::Approx(0));
    P(f.sk, v2, 1, &x, &y);
    CHECK(y == doctest::Approx(5));
    CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
    // An arc extends along its circle (CCW end) up to a line crossing it at 180 deg.
    int64_t arc, w;
    REQUIRE(f.sk.addArc(20, 20, 5, 0, kPi / 2, &arc).ok());
    REQUIRE(f.sk.addLine(10, 20, 16, 20, &w).ok());
    REQUIRE(f.sk.extend(arc, 20, 25, &o).ok());
    CHECK(f.sk.entity(arc)->a1 == doctest::Approx(kPi));
    CHECK(f.sk.entity(arc)->r == doctest::Approx(5));
  }
  SUBCASE("fillet and chamfer a corner") {
    Fixture f;
    int64_t a, b, c;
    REQUIRE(f.sk.addLine(0, 0, 10, 0, &a).ok());
    REQUIRE(f.sk.addLine(10, 0, 10, 10, &b).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(a)->pts[1], f.sk.entity(b)->pts[0]}, nullptr).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_HORIZONTAL, {a}, nullptr).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_VERTICAL, {b}, nullptr).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_FIX, {f.sk.entity(a)->pts[0]}, nullptr).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_FIX, {f.sk.entity(b)->pts[1]}, nullptr).ok());
    REQUIRE(f.sk.corner(a, b, 2, 0, 0, true, &o).ok());
    int64_t arc = o["created"][0];
    const Entity* e = f.sk.entity(arc);
    REQUIRE(e);
    CHECK(e->r == doctest::Approx(2));
    P(f.sk, arc, 0, &x, &y);
    CHECK(x == doctest::Approx(8));
    CHECK(y == doctest::Approx(2));
    P(f.sk, a, 1, &x, &y);
    CHECK(x == doctest::Approx(8));
    P(f.sk, b, 0, &x, &y);
    CHECK(y == doctest::Approx(2));
    CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
    // The radius is a driving dimension.
    int64_t dim = 0;
    for (auto& [cid, k] : f.sk.constraints())
      if (k.type == BS_SKC_RADIUS) dim = cid;
    REQUIRE(dim);
    REQUIRE(f.sk.setDimensionExpr(dim, "3").ok());
    P(f.sk, a, 1, &x, &y);
    CHECK(x == doctest::Approx(7));
    // Chamfer the other corner.
    REQUIRE(f.sk.addLine(10, 10, 0, 10, &c).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(b)->pts[1], f.sk.entity(c)->pts[0]}, nullptr).ok());
    REQUIRE(f.sk.corner(b, c, 0, 2, 3, false, &o).ok());
    P(f.sk, b, 1, &x, &y);
    CHECK(y == doctest::Approx(8));
    P(f.sk, c, 0, &x, &y);
    CHECK(x == doctest::Approx(7));
    CHECK(f.sk.corner(a, a, 1, 0, 0, true, &o).code == BS_ERR_INVALID_ARG);
  }
  SUBCASE("offset a closed chain, one dimension drives all") {
    Fixture f;
    int64_t r[4];
    REQUIRE(f.sk.addRect(0, 0, 10, 6, r).ok());
    int64_t d1, d2;
    REQUIRE(f.sk.addConstraint(BS_SKC_FIX, {f.sk.entity(r[0])->pts[0]}, nullptr).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 0, 0, &d1).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[1]}, "6", true, 0, 0, &d2).ok());
    REQUIRE(f.sk.offset({r[0], r[1], r[2], r[3]}, 1, -3, -3, &o).ok());
    REQUIRE(o["created"].size() == 4);
    CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
    double lx = 1e9, hx = -1e9, ly = 1e9, hy = -1e9;
    auto box = [&]() {
      lx = ly = 1e9, hx = hy = -1e9;
      for (auto& id : o["created"])
        for (int k = 0; k < 2; ++k) {
          P(f.sk, id.get<int64_t>(), k, &x, &y);
          lx = std::min(lx, x), hx = std::max(hx, x), ly = std::min(ly, y), hy = std::max(hy, y);
        }
    };
    box();
    CHECK(lx == doctest::Approx(-1));
    CHECK(hx == doctest::Approx(11));
    CHECK(ly == doctest::Approx(-1));
    CHECK(hy == doctest::Approx(7));
    REQUIRE(f.sk.setDimensionExpr(o["dimension"], "2").ok());
    box();
    CHECK(lx == doctest::Approx(-2));
    CHECK(hy == doctest::Approx(8));
    CHECK(f.sk.regions().size() == 2);
    // Inside, one circle.
    int64_t c;
    REQUIRE(f.sk.addCircle(30, 0, 5, &c).ok());
    REQUIRE(f.sk.offset({c}, 2, 30, 1, &o).ok());
    CHECK(f.sk.entity(o["created"][0])->r == doctest::Approx(3));
  }
  SUBCASE("move, rotate, scale, copy") {
    Fixture f;
    int64_t r[4], c, d;
    REQUIRE(f.sk.addRect(0, 0, 10, 6, r).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 5, -2, &d).ok());
    REQUIRE(f.sk.addCircle(5, 3, 2, &c).ok());
    std::vector<int64_t> sel{r[0], r[1], r[2], r[3], c};
    REQUIRE(f.sk.transformSel(sel, 5, 1, 0, 0, 0, 1, false, &o).ok());
    P(f.sk, c, 0, &x, &y);
    CHECK(x == doctest::Approx(10));
    CHECK(y == doctest::Approx(4));
    // Scale in place: the literal dimension follows.
    REQUIRE(f.sk.transformSel(sel, 0, 0, 0, 10, 4, 2, false, &o).ok());
    CHECK(lineLen(f.sk, r[0]) == doctest::Approx(20));
    CHECK(f.sk.entity(c)->r == doctest::Approx(4));
    CHECK(f.sk.constraint(d)->value == doctest::Approx(20));
    // Rotated copy: horizontal/vertical become parallel/perpendicular, sizes are free.
    REQUIRE(f.sk.transformSel(sel, 0, 0, kPi / 4, 10, 4, 0.5, true, &o).ok());
    REQUIRE(o["created"].size() == 5);
    int64_t cl = o["created"][0];
    CHECK(lineLen(f.sk, cl) == doctest::Approx(10));
    CHECK(f.sk.entity(o["created"][4])->r == doctest::Approx(2));
    double x0, y0, x1, y1;
    P(f.sk, cl, 0, &x0, &y0);
    P(f.sk, cl, 1, &x1, &y1);
    CHECK(std::atan2(y1 - y0, x1 - x0) == doctest::Approx(kPi / 4));
    CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
    CHECK(f.sk.regions().size() >= 4);
  }
}

TEST_CASE("sketch: ellipse, elliptic arc, splines, conic, blend") {
  const double kPi = 3.14159265358979323846;
  json o;
  double x, y;
  auto distTo = [](const Sketch& sk, int64_t curve, double px, double py) {
    auto poly = sampleCurve(sk, *sk.entity(curve), 256);
    double best = 1e300;
    for (size_t k = 0; k + 1 < poly.size(); ++k) {
      double ax = poly[k][0], ay = poly[k][1], dx = poly[k + 1][0] - ax, dy = poly[k + 1][1] - ay;
      double t = std::clamp(((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy), 0.0, 1.0);
      best = std::min(best, std::hypot(px - ax - t * dx, py - ay - t * dy));
    }
    return best;
  };
  SUBCASE("ellipse with axes; dimensions on the axes drive it") {
    Fixture f;
    int64_t e[3], d;
    REQUIRE(f.sk.addEllipse(0, 0, 10, 0, 5, false, 0, 0, e).ok());
    const Entity* el = f.sk.entity(e[0]);
    REQUIRE(el);
    CHECK(el->type == Ellipse);
    CHECK(el->r == doctest::Approx(10));
    CHECK(el->r2 == doctest::Approx(5));
    CHECK(lineLen(f.sk, e[1]) == doctest::Approx(20));
    CHECK(lineLen(f.sk, e[2]) == doctest::Approx(10));
    auto rg = f.sk.regions();
    REQUIRE(rg.size() == 1);
    CHECK(rg[0].area == doctest::Approx(kPi * 50).epsilon(1e-4));
    REQUIRE(f.sk.addConstraint(BS_SKC_HORIZONTAL, {e[1]}, nullptr).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {el->pts[0], BS_SK_ORIGIN}, nullptr).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {e[1]}, "30", true, 0, 0, &d).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {e[2]}, "8", true, 0, 0, &d).ok());
    CHECK(f.sk.entity(e[0])->r == doctest::Approx(15));
    CHECK(f.sk.entity(e[0])->r2 == doctest::Approx(4));
    CHECK(std::sin(f.sk.entity(e[0])->rot) == doctest::Approx(0).scale(1));
    CHECK(f.sk.solveInfo().status == BS_SOLVE_OK);
    CHECK(f.sk.snapshot()->dof == 0);
    // A point on the ellipse stays on it.
    int64_t p;
    REQUIRE(f.sk.addPoint(15, 3, &p).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_POINT_ON_CURVE, {p, e[0]}, nullptr).ok());
    f.sk.pointXY(p, &x, &y);
    CHECK(distTo(f.sk, e[0], x, y) < 1e-3);
    // Json round trip, then delete takes the axes along.
    json saved = f.sk.toJson();
    REQUIRE(f.sk.fromJson(saved).ok());
    f.sk.solve();
    CHECK(f.sk.entity(e[0])->r == doctest::Approx(15));
    REQUIRE(f.sk.deleteEntities({e[0]}).ok());
    CHECK(f.sk.entity(e[1]) == nullptr);
    CHECK(f.sk.entity(e[2]) == nullptr);
  }
  SUBCASE("elliptic arc closed by a line") {
    Fixture f;
    int64_t e[3], l;
    REQUIRE(f.sk.addEllipse(0, 0, 0, 6, 3, true, 0, kPi, e).ok());  // major axis vertical
    const Entity* el = f.sk.entity(e[0]);
    CHECK(el->type == EllipseArc);
    double sx, sy, ex, ey;
    f.sk.pointXY(el->pts[1], &sx, &sy);
    f.sk.pointXY(el->pts[2], &ex, &ey);
    CHECK(sx == doctest::Approx(0).scale(1));
    CHECK(sy == doctest::Approx(6));
    CHECK(ey == doctest::Approx(-6));
    REQUIRE(f.sk.addLine(ex, ey, sx, sy, &l).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(l)->pts[0], el->pts[2]}, nullptr).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(l)->pts[1], el->pts[1]}, nullptr).ok());
    auto rg = f.sk.regions();
    REQUIRE(rg.size() == 1);
    CHECK(rg[0].area == doctest::Approx(kPi * 18 / 2).epsilon(1e-4));
    bool hasEll = false;
    for (auto& s : rg[0].outer.segs) hasEll |= s.kind == 2;
    CHECK(hasEll);
    // Copy, rotated and mirrored-safe.
    REQUIRE(f.sk.transformSel({e[0]}, 20, 0, kPi / 2, 0, 0, 1, true, &o).ok());
    const Entity* c = f.sk.entity(o["created"][0]);
    REQUIRE(c);
    CHECK(c->type == EllipseArc);
    CHECK(c->r == doctest::Approx(6));
  }
  SUBCASE("fit point spline passes through the points; drag a fit point") {
    Fixture f;
    std::vector<std::array<double, 2>> pts{{0, 0}, {10, 8}, {20, 2}, {30, 9}};
    REQUIRE(f.sk.addSpline(pts, true, &o).ok());
    int64_t sp = o["spline"];
    REQUIRE(o["fit_points"].size() == 4);
    for (auto& q : pts) CHECK(distTo(f.sk, sp, q[0], q[1]) < 1e-3);
    int64_t fp = o["fit_points"][1];
    REQUIRE(f.sk.dragBegin({fp}, 10, 8).ok());
    REQUIRE(f.sk.dragMove(10, 12).ok());
    REQUIRE(f.sk.dragEnd(true).ok());
    f.sk.pointXY(fp, &x, &y);
    CHECK(y == doctest::Approx(12).epsilon(1e-3));
    CHECK(distTo(f.sk, sp, x, y) < 1e-3);
    // Undo / redo through json.
    REQUIRE(f.sk.undo());
    f.sk.pointXY(fp, &x, &y);
    CHECK(y == doctest::Approx(8));
  }
  SUBCASE("control point spline and a line make a region; conic area") {
    Fixture f;
    REQUIRE(f.sk.addSpline({{0, 0}, {5, 10}, {15, 10}, {20, 0}}, false, &o).ok());
    int64_t sp = o["spline"];
    const Entity* s = f.sk.entity(sp);
    CHECK(s->degree == 3);
    int64_t l;
    REQUIRE(f.sk.addLine(20, 0, 0, 0, &l).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(l)->pts[0], s->poles.back()}, nullptr).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(l)->pts[1], s->poles.front()}, nullptr).ok());
    auto rg = f.sk.regions();
    REQUIRE(rg.size() == 1);
    // Area under this cubic Bezier: 105 (numerically integrated).
    CHECK(rg[0].area == doctest::Approx(105).epsilon(1e-3));
    Fixture g;
    REQUIRE(g.sk.addConic(0, 0, 10, 0, 5, 10, 0.5, &o).ok());
    int64_t cl;
    REQUIRE(g.sk.addLine(10, 0, 0, 0, &cl).ok());
    auto rc = g.sk.regions();
    REQUIRE(rc.size() == 1);
    CHECK(rc[0].area == doctest::Approx(10 * 5 * 2.0 / 3).epsilon(1e-3));
    // Line across the spline: two regions.
    REQUIRE(f.sk.addLine(10, -5, 10, 20, &l).ok());
    CHECK(f.sk.regions().size() == 2);
  }
  SUBCASE("blend curve is tangent to both lines") {
    Fixture f;
    int64_t a, b;
    REQUIRE(f.sk.addLine(0, 0, 10, 0, &a).ok());
    REQUIRE(f.sk.addLine(20, 5, 30, 5, &b).ok());
    REQUIRE(f.sk.addBlend(a, 9, 0, b, 21, 5, &o).ok());
    const Entity* s = f.sk.entity(o["spline"]);
    REQUIRE(s);
    CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
    double p1x, p1y, p2x, p2y;
    f.sk.pointXY(s->poles[1], &p1x, &p1y);
    f.sk.pointXY(s->poles[2], &p2x, &p2y);
    CHECK(p1y == doctest::Approx(0).scale(1));
    CHECK(p2y == doctest::Approx(5));
    // Rotating line b keeps the blend tangent.
    REQUIRE(f.sk.dragBegin({f.sk.entity(b)->pts[1]}, 30, 5).ok());
    REQUIRE(f.sk.dragMove(30, 10).ok());
    REQUIRE(f.sk.dragEnd(true).ok());
    double bx0, by0, bx1, by1;
    f.sk.pointXY(f.sk.entity(b)->pts[0], &bx0, &by0);
    f.sk.pointXY(f.sk.entity(b)->pts[1], &bx1, &by1);
    f.sk.pointXY(s->poles[2], &p2x, &p2y);
    double cr = (bx1 - bx0) * (p2y - by0) - (by1 - by0) * (p2x - bx0);
    CHECK(cr == doctest::Approx(0).scale(1).epsilon(1e-6));
  }
}

TEST_CASE("sketch: pattern copies carry the source constraints") {
  const double kPi = 3.14159265358979323846;
  Fixture f;
  int64_t r[4], d;
  json p;
  REQUIRE(f.sk.addRect(0, 0, 10, 5, r).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 5, -2, &d).ok());
  auto countOn = [&](int64_t curve, int32_t type, bool patternOnly) {
    int n = 0;
    for (auto& [cid, c] : f.sk.constraints()) {
      if (c.type != type || (patternOnly && !c.pattern)) continue;
      for (int k = 0; k < c.nrefs; ++k) n += c.refs[k] == curve;
    }
    return n;
  };
  int dof0 = f.sk.snapshot()->dof;
  REQUIRE(f.sk.patternCircular({r[0], r[1], r[2], r[3]}, 30, 0, 3, kPi, &p).ok());
  CHECK(f.sk.solveInfo().redundant.empty());
  CHECK(f.sk.solveInfo().conflicting.empty());
  // Rotated copies: horizontal/vertical turn into parallel/perpendicular, coincidences and the size are copied.
  int64_t c0 = p["copies"][0][0];
  CHECK(countOn(c0, BS_SKC_DISTANCE, true) == 1);
  CHECK(countOn(c0, BS_SKC_PARALLEL, true) + countOn(c0, BS_SKC_PERPENDICULAR, true) >= 1);
  CHECK(countOn(f.sk.entity(c0)->pts[0], BS_SKC_COINCIDENT, true) == 1);
  CHECK(f.sk.snapshot()->dof == dof0 + 3);  // only the centre point and the step angle are new
  bool flagged = false;
  for (int i = 0; i < f.sk.snapshot()->n_constraints; ++i)
    flagged |= (f.sk.snapshot()->constraints[i].flags & BS_SKC_F_PATTERN) != 0;
  CHECK(flagged);
  // Editing the copied size edits the source: every instance follows.
  int64_t cd = 0;
  for (auto& [cid, c] : f.sk.constraints())
    if (c.pattern && c.type == BS_SKC_DISTANCE && c.refs[0] == c0) cd = cid;
  REQUIRE(cd);
  REQUIRE(f.sk.setDimensionExpr(cd, "14").ok());
  CHECK(lineLen(f.sk, r[0]) == doctest::Approx(14));
  CHECK(lineLen(f.sk, c0) == doctest::Approx(14));
  // Unlink: the copies keep their constraints, now active; no redundancy.
  json saved = f.sk.toJson();
  REQUIRE(f.sk.fromJson(saved).ok());
  f.sk.solve();
  REQUIRE(f.sk.unlinkPattern(p["pattern"]).ok());
  CHECK(f.sk.solveInfo().redundant.empty());
  CHECK(f.sk.solveInfo().conflicting.empty());
  CHECK(countOn(c0, BS_SKC_DISTANCE, false) == 1);
  REQUIRE(f.sk.setDimensionExpr(d, "12").ok());
  CHECK(lineLen(f.sk, c0) == doctest::Approx(12));  // the copy's size is still a formula of the source's
}

TEST_CASE("sketch: big linked patterns stay fast and exact") {
  const double kPi = 3.14159265358979323846;
  using clk = std::chrono::steady_clock;
  json p;
  double x, y, qx, qy;
  // Grid 20 x 20 of a rectangle with a circle: 400 instances.
  Fixture f;
  int64_t r[4], d, c;
  REQUIRE(f.sk.addRect(0, 0, 10, 5, r).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 5, -2, &d).ok());
  REQUIRE(f.sk.addCircle(5, 2.5, 1, &c).ok());
  auto t0 = clk::now();
  REQUIRE(f.sk.patternGrid({r[0], r[1], r[2], r[3], c}, 1, 0, 20, 15, 0, 1, 20, 8, &p).ok());
  CHECK(std::chrono::duration<double>(clk::now() - t0).count() < 2.0);
  int64_t far = p["copies"][398][0];  // instance (19, 19)
  f.sk.pointXY(f.sk.entity(far)->pts[0], &x, &y);
  CHECK(x == doctest::Approx(19 * 15));
  CHECK(y == doctest::Approx(19 * 8));
  // A size change reaches every instance.
  REQUIRE(f.sk.setDimensionExpr(d, "12").ok());
  CHECK(lineLen(f.sk, far) == doctest::Approx(12));
  CHECK(f.sk.entity(p["copies"][398][4])->r == doctest::Approx(1));
  // Dragging the source moves the far copy too; a drag frame is quick.
  int64_t sp = f.sk.entity(r[0])->pts[0];
  f.sk.pointXY(sp, &x, &y);
  REQUIRE(f.sk.dragBegin({sp}, x, y).ok());
  t0 = clk::now();
  for (int k = 1; k <= 5; ++k) REQUIRE(f.sk.dragMove(x - k, y - k).ok());
  CHECK(std::chrono::duration<double>(clk::now() - t0).count() / 5 < 0.25);
  REQUIRE(f.sk.dragEnd(true).ok());
  // The steps are set by the first copy in each direction: the far copy is exactly where they put it.
  f.sk.pointXY(f.sk.entity(far)->pts[0], &qx, &qy);
  double sx, sy, ax, ay, bx, by;
  f.sk.pointXY(sp, &sx, &sy);
  f.sk.pointXY(f.sk.entity(p["copies"][0][0].get<int64_t>())->pts[0], &ax, &ay);   // (1, 0)
  f.sk.pointXY(f.sk.entity(p["copies"][19][0].get<int64_t>())->pts[0], &bx, &by);  // (0, 1)
  CHECK(qx == doctest::Approx(sx + 19 * (ax - sx) + 19 * (bx - sx)));
  CHECK(qy == doctest::Approx(sy + 19 * (ay - sy) + 19 * (by - sy)));
  // A constraint on a copy pulls it back into the system and still drives all.
  int64_t mid = p["copies"][200][1];
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {mid}, "7", true, 0, 0, &d).ok());
  CHECK(lineLen(f.sk, r[1]) == doctest::Approx(7));
  CHECK(lineLen(f.sk, p["copies"][398][1]) == doctest::Approx(7));
  CHECK(f.sk.regions().size() == 800);
  // Deleting a source constraint deletes its copies on the instances.
  size_t before = f.sk.constraints().size();
  int64_t hz = 0;
  for (auto& [cid, k] : f.sk.constraints())
    if (k.type == BS_SKC_HORIZONTAL && k.refs[0] == r[0]) hz = cid;
  REQUIRE(hz);
  REQUIRE(f.sk.deleteConstraints({hz}).ok());
  CHECK(f.sk.constraints().size() == before - 400);
  // Circular, 360 degrees, 60 instances: rotated copies placed exactly.
  Fixture g;
  int64_t a;
  REQUIRE(g.sk.addArc(20, 0, 2, 0, kPi / 2, &a).ok());
  REQUIRE(g.sk.patternCircular({a}, 0, 0, 60, 2 * kPi, &p).ok());
  const Entity* ca = g.sk.entity(p["copies"][14][0]);  // 15 steps = 90 degrees
  g.sk.pointXY(ca->pts[0], &x, &y);
  CHECK(x == doctest::Approx(0).scale(1));
  CHECK(y == doctest::Approx(20));
  CHECK(ca->a0 == doctest::Approx(kPi / 2));
  CHECK(ca->r == doctest::Approx(2));
}

TEST_CASE("sketch: star from a circular pattern, points of source and copy merge") {
  const double kPi = 3.14159265358979323846;
  Fixture f;
  int64_t co, ci, a, b;
  REQUIRE(f.sk.addCircle(0, 0, 100, &co).ok());
  REQUIRE(f.sk.addCircle(0, 0, 40, &ci).ok());
  REQUIRE(f.sk.setConstruction({co, ci}, true).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(co)->pts[0], BS_SK_ORIGIN}, nullptr).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_CONCENTRIC, {co, ci}, nullptr).ok());
  double ax = 40 * std::cos(kPi / 2 + 0.5), ay = 40 * std::sin(kPi / 2 + 0.5);
  double bx = 40 * std::cos(kPi / 2 - 0.5), by = 40 * std::sin(kPi / 2 - 0.5);
  REQUIRE(f.sk.addLine(ax, ay, 0, 100, &a).ok());
  REQUIRE(f.sk.addLine(0, 100, bx, by, &b).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {f.sk.entity(a)->pts[1], f.sk.entity(b)->pts[0]}, nullptr).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_POINT_ON_CURVE, {f.sk.entity(a)->pts[1], co}, nullptr).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_POINT_ON_CURVE, {f.sk.entity(a)->pts[0], ci}, nullptr).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_POINT_ON_CURVE, {f.sk.entity(b)->pts[1], ci}, nullptr).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_EQUAL, {a, b}, nullptr).ok());
  json p;
  REQUIRE(f.sk.patternCircular({a, b}, 0, 0, 5, 2 * kPi, &p).ok());
  int64_t c1b = p["copies"][0][1];  // right line turned by 72 degrees: its inner end meets the source's left one
  int64_t pa = f.sk.entity(a)->pts[0], pc = f.sk.entity(c1b)->pts[1];
  double x1, y1, x2, y2;
  f.sk.pointXY(pa, &x1, &y1);
  f.sk.pointXY(pc, &x2, &y2);
  REQUIRE(std::hypot(x2 - x1, y2 - y1) > 1);
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {pa, pc}, nullptr).ok());
  f.sk.pointXY(pa, &x1, &y1);
  f.sk.pointXY(pc, &x2, &y2);
  CHECK(std::hypot(x2 - x1, y2 - y1) < 1e-6);
  // The merge implies one of the star's point-on-circle joins: repeated, not in conflict.
  CHECK(f.sk.solveInfo().conflicting.empty());
  // A drawing that lags behind what the rest implies: a merge that is "already implied" but not
  // shown yet is accepted and solved instead of being refused.
  Fixture g;
  int64_t p1, p2, p3;
  REQUIRE(g.sk.addPoint(0, 0, &p1).ok());
  REQUIRE(g.sk.addPoint(5, 0, &p2).ok());
  REQUIRE(g.sk.addPoint(9, 3, &p3).ok());
  REQUIRE(g.sk.addConstraint(BS_SKC_COINCIDENT, {p1, p2}, nullptr).ok());
  REQUIRE(g.sk.addConstraint(BS_SKC_COINCIDENT, {p2, p3}, nullptr).ok());
  json st = g.sk.toJson();
  for (auto& e : st["entities"])
    if (e["id"] == p1) e["x"] = 20;  // stale, unsolved drawing
  REQUIRE(g.sk.fromJson(st).ok());
  Status gs = g.sk.addConstraint(BS_SKC_COINCIDENT, {p1, p3}, nullptr);
  INFO(gs.code);
  REQUIRE(gs.ok());
  g.sk.pointXY(p1, &x1, &y1);
  g.sk.pointXY(p3, &x2, &y2);
  CHECK(std::hypot(x2 - x1, y2 - y1) < 1e-6);
  // Already together and implied: still refused (nothing to do).
  CHECK(g.sk.addConstraint(BS_SKC_COINCIDENT, {p3, p1}, nullptr).code == BS_ERR_REDUNDANT);
}

TEST_CASE("sketch: diameter dimension drives the radius to d/2") {
  Fixture f;
  int64_t r[4], c, d, m;
  REQUIRE(f.sk.addRect(0, 0, 60, 40, r).ok());
  REQUIRE(f.sk.addCircle(30, 20, 8, &c).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DIAMETER, {c}, "16 mm", true, 40, 30, &d).ok());
  CHECK(f.sk.entity(c)->r == doctest::Approx(8));
  CHECK(f.sk.regions().size() == 2);
  REQUIRE(f.sk.setDimensionExpr(d, "20").ok());
  CHECK(f.sk.entity(c)->r == doctest::Approx(10));
  REQUIRE(f.sk.addDimension(BS_SKC_DIAMETER, {c}, nullptr, false, 0, 0, &m).ok());  // reference
  CHECK(f.sk.constraint(m)->value == doctest::Approx(20));
}

TEST_CASE("sketch: moving a dimension label is one undo step") {
  Fixture f;
  int64_t r[4], d;
  REQUIRE(f.sk.addRect(0, 0, 40, 20, r).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "40", true, 20, -5, &d).ok());
  REQUIRE(f.sk.setDimensionLabel(d, 25, -12).ok());
  CHECK(f.sk.constraint(d)->lx == doctest::Approx(25));
  REQUIRE(f.sk.setDimensionLabel(d, 25, -12).ok());  // same place: no extra step
  REQUIRE(f.sk.undo());
  CHECK(f.sk.constraint(d)->lx == doctest::Approx(20));
  CHECK(f.sk.constraint(d)->ly == doctest::Approx(-5));
  CHECK(f.sk.constraint(d) != nullptr);  // the dimension itself is still there
  REQUIRE(f.sk.redo());
  CHECK(f.sk.constraint(d)->ly == doctest::Approx(-12));
}

TEST_CASE("sketch: distance between two circles: concentric, apart, crossing, nested; point to circle") {
  auto setup = [](Fixture& f, double ax, double ar, double bx, double br, int64_t* a, int64_t* b) {
    REQUIRE(f.sk.addCircle(ax, 0, ar, a).ok());
    REQUIRE(f.sk.addCircle(bx, 0, br, b).ok());
    int64_t x;
    REQUIRE(f.sk.addConstraint(BS_SKC_FIX, {f.sk.entity(*a)->pts[0]}, &x).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_HORIZONTAL, {f.sk.entity(*a)->pts[0], f.sk.entity(*b)->pts[0]}, &x).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_RADIUS, {*a}, nullptr, true, 0, 0, &x).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_RADIUS, {*b}, nullptr, true, 0, 0, &x).ok());
  };
  auto cx = [](Fixture& f, int64_t c) {
    double x, y;
    f.sk.pointXY(f.sk.entity(c)->pts[0], &x, &y);
    return x;
  };
  {  // concentric: difference of radii
    Fixture f;
    int64_t a, b, d;
    REQUIRE(f.sk.addCircle(0, 0, 10, &a).ok());
    REQUIRE(f.sk.addCircle(0, 0, 6, &b).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_RADIUS, {a}, nullptr, true, 0, 0, &d).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {b, a}, nullptr, true, 0, 0, &d).ok());
    CHECK(f.sk.constraint(d)->value == doctest::Approx(4));
    REQUIRE(f.sk.setDimensionExpr(d, "5").ok());
    CHECK(f.sk.entity(b)->r == doctest::Approx(5));
    CHECK(f.sk.entity(a)->r == doctest::Approx(10));
  }
  {  // apart: smallest gap
    Fixture f;
    int64_t a, b, d;
    setup(f, 0, 5, 20, 5, &a, &b);
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {a, b}, nullptr, true, 0, 0, &d).ok());
    CHECK(f.sk.constraint(d)->value == doctest::Approx(10));
    REQUIRE(f.sk.setDimensionExpr(d, "12").ok());
    CHECK(cx(f, b) == doctest::Approx(22));
  }
  {  // crossing: between centres
    Fixture f;
    int64_t a, b, d;
    setup(f, 0, 5, 6, 5, &a, &b);
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {a, b}, nullptr, true, 0, 0, &d).ok());
    CHECK(f.sk.constraint(d)->value == doctest::Approx(6));
    REQUIRE(f.sk.setDimensionExpr(d, "8").ok());
    CHECK(cx(f, b) == doctest::Approx(8));
  }
  {  // one inside the other: smallest gap inside
    Fixture f;
    int64_t a, b, d;
    setup(f, 0, 10, 2, 3, &a, &b);
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {b, a}, nullptr, true, 0, 0, &d).ok());
    CHECK(f.sk.constraint(d)->value == doctest::Approx(5));
    REQUIRE(f.sk.setDimensionExpr(d, "4").ok());
    CHECK(cx(f, b) == doctest::Approx(3));
  }
  {  // point to the circle line
    Fixture f;
    int64_t a, p, d, x;
    REQUIRE(f.sk.addCircle(0, 0, 10, &a).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_FIX, {f.sk.entity(a)->pts[0]}, &x).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_RADIUS, {a}, nullptr, true, 0, 0, &x).ok());
    REQUIRE(f.sk.addPoint(15, 0, &p).ok());
    REQUIRE(f.sk.addConstraint(BS_SKC_HORIZONTAL, {p, f.sk.entity(a)->pts[0]}, &x).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {p, a}, nullptr, true, 0, 0, &d).ok());
    CHECK(f.sk.constraint(d)->value == doctest::Approx(5));
    REQUIRE(f.sk.setDimensionExpr(d, "7").ok());
    CHECK(f.sk.entity(p)->x == doctest::Approx(17));
  }
}

TEST_CASE("sketch: new points within 0.05 mm join existing points and curves") {
  Fixture f;
  int64_t l1, l2, l3, p, l4;
  REQUIRE(f.sk.addLine(0, 0, 10, 0, &l1).ok());
  size_t n0 = f.sk.constraints().size();
  int64_t mark = f.sk.entityMark();
  REQUIRE(f.sk.addLine(10.03, 0.02, 10, 10, &l2).ok());
  CHECK(f.sk.autoJoin(mark) == 1);
  double x1, y1, x2, y2;
  f.sk.pointXY(f.sk.entity(l1)->pts[1], &x1, &y1);
  f.sk.pointXY(f.sk.entity(l2)->pts[0], &x2, &y2);
  CHECK(std::hypot(x2 - x1, y2 - y1) < 1e-9);
  // near a curve: point on it
  mark = f.sk.entityMark();
  REQUIRE(f.sk.addLine(5, 0.04, 5, -8, &l3).ok());
  CHECK(f.sk.autoJoin(mark) == 1);
  {
    double px, py, ax, ay, bx, by;
    f.sk.pointXY(f.sk.entity(l3)->pts[0], &px, &py);
    f.sk.pointXY(f.sk.entity(l1)->pts[0], &ax, &ay);
    f.sk.pointXY(f.sk.entity(l1)->pts[1], &bx, &by);
    CHECK(std::abs((bx - ax) * (py - ay) - (by - ay) * (px - ax)) < 1e-6);
  }
  // a new line passing an existing point
  REQUIRE(f.sk.addPoint(20, 5, &p).ok());
  mark = f.sk.entityMark();
  REQUIRE(f.sk.addLine(15, 5.03, 25, 5.03, &l4).ok());
  CHECK(f.sk.autoJoin(mark) == 1);
  f.sk.pointXY(f.sk.entity(l4)->pts[0], &x1, &y1);
  f.sk.pointXY(f.sk.entity(l4)->pts[1], &x2, &y2);
  CHECK(std::abs((x2 - x1) * (f.sk.entity(p)->y - y1) - (y2 - y1) * (f.sk.entity(p)->x - x1)) < 1e-6);
  // farther than 0.05: nothing
  mark = f.sk.entityMark();
  int64_t l5;
  REQUIRE(f.sk.addLine(0.1, 0.1, 0.1, 5, &l5).ok());
  CHECK(f.sk.autoJoin(mark) == 0);
  CHECK(f.sk.constraints().size() == n0 + 3);
  // the joined end shows as one point: one of the two is hidden and not picked
  auto merged = f.sk.mergedPoints();
  CHECK(merged.size() == 1);
  auto* s = f.sk.snapshot();
  int hidden = 0;
  for (int i = 0; i < s->n_entities; ++i) hidden += (s->entities[i].flags & BS_SKE_MERGED) ? 1 : 0;
  CHECK(hidden == 1);
  auto picked = f.sk.pick(10, 0, 0.5, BS_PICK_POINTS);
  CHECK(picked.size() == 1);
}

TEST_CASE("sketch: deleting a coincidence puts the points back") {
  Fixture f;
  int64_t a, b, c;
  REQUIRE(f.sk.addLine(0, 0, 10, 0, &a).ok());
  REQUIRE(f.sk.addLine(12, 3, 20, 8, &b).ok());
  int64_t pa = f.sk.entity(a)->pts[1], pb = f.sk.entity(b)->pts[0];
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {pa, pb}, &c).ok());
  double x1, y1, x2, y2;
  f.sk.pointXY(pa, &x1, &y1);
  f.sk.pointXY(pb, &x2, &y2);
  CHECK(std::hypot(x2 - x1, y2 - y1) < 1e-9);
  CHECK(f.sk.mergedPoints().size() == 1);
  REQUIRE(f.sk.deleteConstraints({c}).ok());
  f.sk.pointXY(pa, &x1, &y1);
  f.sk.pointXY(pb, &x2, &y2);
  CHECK(x1 == doctest::Approx(10));
  CHECK(y1 == doctest::Approx(0));
  CHECK(x2 == doctest::Approx(12));
  CHECK(y2 == doctest::Approx(3));
  CHECK(f.sk.mergedPoints().empty());
  // survives save / load
  REQUIRE(f.sk.addConstraint(BS_SKC_COINCIDENT, {pa, pb}, &c).ok());
  json j = f.sk.toJson();
  Fixture g;
  g.sk.fromJson(j);
  REQUIRE(g.sk.deleteConstraints({c}).ok());
  g.sk.pointXY(pb, &x2, &y2);
  CHECK(x2 == doctest::Approx(12));
}

TEST_CASE("sketch: profiles of circles touching each other (tangent at 90 deg)") {
  // Rings R27.5 / R25 / R22.5 with three lugs (R3.1 + R1.5 hole) at radius 28.1: the lugs touch R25.
  Fixture f;
  int64_t id;
  REQUIRE(f.sk.addCircle(0, 0, 27.5, &id).ok());
  REQUIRE(f.sk.addCircle(0, 0, 25, &id).ok());
  REQUIRE(f.sk.addCircle(0, 0, 22.5, &id).ok());
  for (double a : {90.0, 210.0, 330.0}) {
    double r = a * 3.14159265358979323846 / 180;
    REQUIRE(f.sk.addCircle(28.1 * std::cos(r), 28.1 * std::sin(r), 1.5, &id).ok());
    REQUIRE(f.sk.addCircle(28.1 * std::cos(r), 28.1 * std::sin(r), 3.1, &id).ok());
  }
  auto regs = f.sk.regions();
  CHECK(regs.size() == 17);
  bool ring = false;
  double total = 0;
  for (auto& r : regs) {
    total += r.area;
    if (r.holes.size() == 1 && std::abs(r.area - 3.14159265358979 * (25 * 25 - 22.5 * 22.5)) < 1e-3) ring = true;
  }
  CHECK(ring);
  // everything inside R27.5 plus the lug parts outside it, counted once
  double lugOut = 0;
  for (auto& r : regs) {
    double cx = (r.bbox[0] + r.bbox[2]) / 2, cy = (r.bbox[1] + r.bbox[3]) / 2;
    if (std::hypot(cx, cy) > 27.5 && r.holes.empty()) lugOut += r.area;
  }
  CHECK(total - lugOut == doctest::Approx(3.14159265358979 * 27.5 * 27.5).epsilon(1e-6));
}

TEST_CASE("sketch 0.28: pattern functions, editable definition") {
  const double kPi = 3.14159265358979323846;
  // Grid 3 x 1 of a 10 x 5 rectangle, each copy scaled by 1 + col about its centre.
  Fixture g;
  int64_t r[4];
  REQUIRE(g.sk.addRect(0, 0, 10, 5, r).ok());
  json p;
  json def = {{"dir1", {1, 0}}, {"count1", 3}, {"step1", 15}, {"dir2", {0, 1}}, {"count2", 1}, {"step2", 0},
              {"functions", {{"scale", "1 + col"}, {"y_offset", "2 * col"}}}};
  REQUIRE(g.sk.pattern({r[0], r[1], r[2], r[3]}, 0, def, &p).ok());
  REQUIRE(p["copies"].size() == 2);
  int64_t pid = p["pattern"];
  auto bottom = [&](int k) { return p["copies"][k][0].get<int64_t>(); };
  CHECK(lineLen(g.sk, bottom(0)) == doctest::Approx(20));
  CHECK(lineLen(g.sk, bottom(1)) == doctest::Approx(30));
  double x, y;
  g.sk.pointXY(g.sk.entity(bottom(1))->pts[0], &x, &y);
  CHECK(x == doctest::Approx(35 - 15));   // centre 35 (= 5 + 30), half width 15
  CHECK(y == doctest::Approx(2.5 - 7.5 + 4));
  CHECK(g.sk.solveInfo().conflicting.empty());
  // The source changes: the copies follow (still scaled).
  int64_t d1;
  REQUIRE(g.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "12", true, 0, 0, &d1).ok());
  CHECK(lineLen(g.sk, bottom(1)) == doctest::Approx(36));
  // Edit: 5 instances, turn instead of scale.
  REQUIRE(g.sk.patternUpdate(pid, {{"count1", 5}, {"functions", {{"angle", "90 * w_%"}}}}, &p).ok());
  REQUIRE(p["copies"].size() == 4);
  CHECK(lineLen(g.sk, p["copies"][3][0].get<int64_t>()) == doctest::Approx(12));
  {
    const Entity* l = g.sk.entity(p["copies"][3][0].get<int64_t>());
    double ax, ay, bx, by;
    g.sk.pointXY(l->pts[0], &ax, &ay);
    g.sk.pointXY(l->pts[1], &bx, &by);
    CHECK(std::abs(bx - ax) < 1e-6);  // turned by 90°
  }
  json pj = g.sk.patternsJson();
  CHECK(pj[0]["def"]["count1"] == 5);
  CHECK(pj[0]["def"]["functions"]["angle"] == "90 * w_%");
  // Undo restores the 3-copy version, a bad formula leaves everything as it was.
  REQUIRE(g.sk.undo());
  CHECK(g.sk.patternsJson()[0]["copies"].size() == 2);
  size_t nEnt = g.sk.snapshot()->n_entities;
  Status bad = g.sk.patternUpdate(pid, {{"functions", {{"scale", "1 + nosuch"}}}}, &p);
  CHECK(!bad.ok());
  CHECK(bad.message.find("Масштаб") != std::string::npos);
  CHECK((size_t)g.sk.snapshot()->n_entities == nEnt);

  // Circular: from 90° to 180° clockwise... i.e. through 0°: 4 instances, the original stays apart.
  Fixture c;
  REQUIRE(c.sk.addCircle(10, 0, 1, &r[0]).ok());
  json def2 = {{"center", {0, 0}}, {"count", 4}, {"start_angle", kPi / 2}, {"end_angle", kPi}, {"direction", "cw"},
               {"functions", {{"scale", "1 + _%"}}}};
  REQUIRE(c.sk.pattern({r[0]}, 1, def2, &p).ok());
  REQUIRE(p["copies"].size() == 4);  // start != 0: every instance is a copy
  const Entity* last = c.sk.entity(p["copies"][3][0].get<int64_t>());
  c.sk.pointXY(last->pts[0], &x, &y);
  CHECK(x == doctest::Approx(-10).epsilon(1e-6));  // 90° -> cw 270° -> 180°
  CHECK(std::abs(y) < 1e-6);
  CHECK(last->r == doctest::Approx(2));
  const Entity* first = c.sk.entity(p["copies"][0][0].get<int64_t>());
  c.sk.pointXY(first->pts[0], &x, &y);
  CHECK(std::abs(x) < 1e-6);
  CHECK(y == doctest::Approx(10));
  CHECK(c.sk.solveInfo().conflicting.empty());

  // Path: copies along a line with an offset growing with length.
  Fixture pth;
  int64_t ln;
  REQUIRE(pth.sk.addRect(0, 0, 2, 2, r).ok());
  REQUIRE(pth.sk.addLine(0, 0, 100, 0, &ln).ok());
  json def3 = {{"path", {ln}}, {"count", 5}, {"spacing", 0}, {"align", true},
               {"functions", {{"y_offset", "length / 10"}}}};
  REQUIRE(pth.sk.pattern({r[0], r[1], r[2], r[3]}, 2, def3, &p).ok());
  const Entity* b4 = pth.sk.entity(p["copies"][3][0].get<int64_t>());
  pth.sk.pointXY(b4->pts[0], &x, &y);
  CHECK(x == doctest::Approx(100));
  CHECK(y == doctest::Approx(10));
  CHECK(pth.sk.solveInfo().conflicting.empty());
}

TEST_CASE("sketch 0.28: big patterns with functions stay fast") {
  Fixture g;
  int64_t r[4];
  REQUIRE(g.sk.addRect(0, 0, 10, 5, r).ok());
  int64_t d1;
  REQUIRE(g.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "10", true, 0, 0, &d1).ok());
  json p;
  auto t0 = std::chrono::steady_clock::now();
  json def = {{"dir1", {1, 0}}, {"count1", 40}, {"step1", 15}, {"dir2", {0, 1}}, {"count2", 40}, {"step2", 8},
              {"functions", {{"angle", "30 * sin(w_% * 180 deg)"}, {"scale", "1 + h_% / 2"}}}};
  REQUIRE(g.sk.pattern({r[0], r[1], r[2], r[3]}, 0, def, &p).ok());
  auto t1 = std::chrono::steady_clock::now();
  REQUIRE(g.sk.setDimensionExpr(d1, "11").ok());
  auto t2 = std::chrono::steady_clock::now();
  double a = std::chrono::duration<double>(t1 - t0).count(), b = std::chrono::duration<double>(t2 - t1).count();
  MESSAGE("1600 instances with functions: create " << a << " s, edit " << b << " s");
  CHECK(a < 3);
  CHECK(b < 2);
  CHECK(g.sk.solveInfo().conflicting.empty());
}

TEST_CASE("sketch: deleting a rectangle side keeps freed corners on the line") {
  Fixture f;
  int64_t base;
  REQUIRE(f.sk.addLine(-10, 0, 50, 0, &base).ok());
  int64_t r[4];
  REQUIRE(f.sk.addRect(0, 0, 30, 20, r).ok());
  const Entity* bottom = f.sk.entity(r[0]);
  REQUIRE(bottom);
  int64_t c;
  REQUIRE(f.sk.addConstraint(BS_SKC_POINT_ON_CURVE, {bottom->pts[0], base}, &c).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_POINT_ON_CURVE, {bottom->pts[1], base}, &c).ok());
  REQUIRE(f.sk.deleteEntities({r[0]}).ok());
  int onBase = 0;
  for (auto& [id, k] : f.sk.constraints()) {
    if (k.type != BS_SKC_POINT_ON_CURVE) continue;
    bool refBase = false;
    for (int i = 0; i < k.nrefs; ++i) {
      CHECK(f.sk.entity(k.refs[i]) != nullptr);
      refBase |= k.refs[i] == base;
    }
    onBase += refBase;
  }
  CHECK(onBase == 2);
  CHECK(f.sk.snapshot()->solve_status <= BS_SOLVE_UNDER);
  REQUIRE(f.sk.undo());
  CHECK(f.sk.entity(r[0]) != nullptr);
}

TEST_CASE("sketch: dashed and solid projections (0.29)") {
  Fixture f;
  // Three sides drawn by hand, the fourth is a projected model edge.
  int64_t l1, l2, l3, ex;
  REQUIRE(f.sk.addLine(0, 0, 40, 0, &l1).ok());
  REQUIRE(f.sk.addLine(40, 0, 40, 30, &l2).ok());
  REQUIRE(f.sk.addLine(40, 30, 0, 30, &l3).ok());
  REQUIRE(f.sk.addExternal(0, {0, 30, 0, 0}, "edge:1/e1", &ex).ok());
  // Solid by default: closes the region.
  CHECK(f.sk.regions().size() == 1);
  CHECK((findE(f.sk.snapshot(), ex)->flags & BS_SKE_PASSIVE) == 0);
  // Dashed: no region, flag on the curve and its points.
  REQUIRE(f.sk.setProjectionPassive({ex}, true).ok());
  CHECK(f.sk.regions().empty());
  auto snap = f.sk.snapshot();
  CHECK((findE(snap, ex)->flags & BS_SKE_PASSIVE) != 0);
  CHECK((findE(snap, f.sk.entity(ex)->pts[0])->flags & BS_SKE_PASSIVE) != 0);
  CHECK(f.sk.canUndo());
  // By a point of the curve, back to solid.
  REQUIRE(f.sk.setProjectionPassive({f.sk.entity(ex)->pts[1]}, false).ok());
  CHECK(f.sk.regions().size() == 1);
  CHECK(f.sk.setProjectionPassive({l1}, true).code == BS_ERR_INVALID_ARG);
  // Saved and loaded.
  REQUIRE(f.sk.setProjectionPassive({ex}, true).ok());
  auto js = f.sk.projectionsJson();
  REQUIRE(js.size() == 1);
  CHECK(js[0]["passive"] == true);
  CHECK(js[0]["source"] == "edge:1/e1");
  CHECK(f.sk.toJson().dump().find("\"passive\":true") != std::string::npos);
  // A dashed projection with nothing on it goes with its edge; a solid one stays broken.
  int64_t ex2;
  REQUIRE(f.sk.addExternal(0, {0, 50, 40, 50}, "edge:1/e2", &ex2).ok());
  std::map<int64_t, Sketch::ExtUpdate> up;
  up[ex] = {};
  up[ex2] = {};
  f.sk.syncExternals(up);
  CHECK(f.sk.entity(ex) == nullptr);
  REQUIRE(f.sk.entity(ex2) != nullptr);
  CHECK(f.sk.entity(ex2)->broken);
  CHECK(f.sk.brokenProjections() == 1);
  // Ordinary geometry again: no longer dashed or broken.
  REQUIRE(f.sk.unexternal({ex2}).ok());
  CHECK(!f.sk.entity(ex2)->passive);
  CHECK(f.sk.brokenProjections() == 0);
}

// ---- closed regions, constraints and offsets found while modelling a real part (Dec 26)

namespace {
constexpr double kPi = 3.14159265358979323846;

std::vector<double> areas(const Sketch& sk) {
  std::vector<double> a;
  for (auto& r : sk.regions()) a.push_back(r.area);
  std::sort(a.begin(), a.end());
  return a;
}
double angleOf(const Sketch& sk, int64_t id) {
  double x1, y1, x2, y2;
  sk.pointXY(sk.entity(id)->pts[0], &x1, &y1);
  sk.pointXY(sk.entity(id)->pts[1], &x2, &y2);
  return std::atan2(y2 - y1, x2 - x1);
}
}  // namespace

TEST_CASE("sketch regions: shared, repeated and touching curves") {
  int64_t r[4], id;
  SUBCASE("two rectangles with a common side") {
    Fixture f;
    REQUIRE(f.sk.addRect(0, 0, 10, 10, r).ok());
    REQUIRE(f.sk.addRect(10, 0, 25, 10, r).ok());
    auto a = areas(f.sk);
    REQUIRE(a.size() == 2);
    CHECK(a[0] == doctest::Approx(100));
    CHECK(a[1] == doctest::Approx(150));
  }
  SUBCASE("a side that covers a part of the other") {
    Fixture f;
    REQUIRE(f.sk.addRect(0, 0, 10, 10, r).ok());
    REQUIRE(f.sk.addRect(10, 3, 20, 7, r).ok());
    auto a = areas(f.sk);
    REQUIRE(a.size() == 2);
    CHECK(a[0] == doctest::Approx(40));
    CHECK(a[1] == doctest::Approx(100));
  }
  SUBCASE("the same shape drawn twice") {
    Fixture f;
    REQUIRE(f.sk.addRect(0, 0, 10, 10, r).ok());
    REQUIRE(f.sk.addRect(0, 0, 10, 10, r).ok());
    REQUIRE(f.sk.addCircle(5, 5, 2, &id).ok());
    REQUIRE(f.sk.addCircle(5, 5, 2, &id).ok());
    auto a = areas(f.sk);
    REQUIRE(a.size() == 2);
    CHECK(a[0] == doctest::Approx(4 * kPi));
    CHECK(a[1] == doctest::Approx(100 - 4 * kPi));
  }
  SUBCASE("a loose end and a bridge do not break the outline") {
    Fixture f;
    REQUIRE(f.sk.addRect(0, 0, 20, 20, r).ok());
    REQUIRE(f.sk.addLine(20, 20, 30, 30, &id).ok());
    REQUIRE(f.sk.addLine(0, 0, 5, 5, &id).ok());
    REQUIRE(f.sk.addRect(5, 5, 10, 10, r).ok());
    auto a = areas(f.sk);
    REQUIRE(a.size() == 2);
    CHECK(a[0] == doctest::Approx(25));
    CHECK(a[1] == doctest::Approx(375));
  }
  SUBCASE("a circle touching another from inside") {
    Fixture f;
    REQUIRE(f.sk.addCircle(0, 0, 10, &id).ok());
    REQUIRE(f.sk.addCircle(6, 0, 4, &id).ok());
    auto a = areas(f.sk);
    REQUIRE(a.size() == 2);
    CHECK(a[0] == doctest::Approx(16 * kPi));
    CHECK(a[1] == doctest::Approx(84 * kPi));
  }
}

TEST_CASE("sketch constraints: lines keep their length, nothing collapses") {
  Fixture f;
  int64_t a, b, c;
  REQUIRE(f.sk.addLine(0, 0, 3, 20, &a).ok());
  REQUIRE(f.sk.addLine(10, 0, 30, 4, &b).ok());
  const double la = lineLen(f.sk, a), lb = lineLen(f.sk, b);
  REQUIRE(f.sk.addConstraint(BS_SKC_HORIZONTAL, {a}, &c).ok());
  CHECK(std::abs(std::sin(angleOf(f.sk, a))) < 1e-8);
  CHECK(lineLen(f.sk, a) == doctest::Approx(la).epsilon(0.01));
  REQUIRE(f.sk.addConstraint(BS_SKC_PERPENDICULAR, {a, b}, &c).ok());
  CHECK(std::abs(std::cos(angleOf(f.sk, a) - angleOf(f.sk, b))) < 1e-8);
  CHECK(lineLen(f.sk, a) == doctest::Approx(la).epsilon(0.01));
  CHECK(lineLen(f.sk, b) == doctest::Approx(lb).epsilon(0.01));
}

TEST_CASE("sketch constraints: several elements at once are one step") {
  Fixture f;
  int64_t l[4], c;
  for (int i = 0; i < 4; ++i) REQUIRE(f.sk.addLine(i * 10, 0, i * 10 + 2 + i, 15 + i, &l[i]).ok());
  const size_t before = f.sk.constraints().size();
  REQUIRE(f.sk.addConstraint(BS_SKC_PARALLEL, {l[0], l[1], l[2], l[3]}, &c).ok());
  CHECK(f.sk.constraints().size() == before + 3);
  for (int i = 1; i < 4; ++i) CHECK(std::abs(std::sin(angleOf(f.sk, l[i]) - angleOf(f.sk, l[0]))) < 1e-8);
  REQUIRE(f.sk.undo());
  CHECK(f.sk.constraints().size() == before);
}

TEST_CASE("sketch fillet keeps the dimensions of the corner") {
  Fixture f;
  int64_t r[4], w, h;
  REQUIRE(f.sk.addRect(0, 0, 30, 20, r).ok());
  REQUIRE(f.sk.addConstraint(BS_SKC_FIX, {f.sk.entity(r[0])->pts[0]}, nullptr).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "30", true, 0, 0, &w).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[1]}, "20", true, 0, 0, &h).ok());
  json o;
  REQUIRE(f.sk.corner(r[0], r[1], 4, 0, 0, true, &o).ok());
  CHECK(f.sk.snapshot()->dof == 0);
  REQUIRE(f.sk.constraint(w));
  REQUIRE(f.sk.setDimensionExpr(w, "40").ok());
  auto a = areas(f.sk);
  REQUIRE(a.size() == 1);
  CHECK(a[0] == doctest::Approx(40 * 20 - 16 * (1 - kPi / 4)));
}

TEST_CASE("sketch offset: rounded outline, side, vanishing arcs, circles") {
  auto rounded = [](Fixture& f, double rad) {
    int64_t r[4];
    REQUIRE(f.sk.addRect(0, 0, 30, 20, r).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[0]}, "30", true, 0, 0, nullptr).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {r[1]}, "20", true, 0, 0, nullptr).ok());
    std::vector<int64_t> ids(r, r + 4);
    for (int i = 0; i < 4; ++i) {
      json o;
      REQUIRE(f.sk.corner(r[i], r[(i + 1) % 4], rad, 0, 0, true, &o).ok());
    }
    for (auto& [id, e] : f.sk.entities())
      if (e.type == Arc) ids.push_back(id);
    REQUIRE(ids.size() == 8);
    return ids;
  };
  auto area = [](double w, double h, double r) { return w * h - r * r * (4 - kPi); };
  json o;
  SUBCASE("in and out") {
    Fixture f;
    auto ids = rounded(f, 3);
    const int32_t dof = f.sk.snapshot()->dof;
    REQUIRE(f.sk.offset(ids, 1, 15, 10, &o).ok());
    CHECK(f.sk.snapshot()->dof == dof);  // one distance sizes it all
    REQUIRE(f.sk.setDimensionExpr(o["dimension"], "2").ok());
    auto a = areas(f.sk);
    REQUIRE(a.size() == 2);
    CHECK(a[1] == doctest::Approx(area(26, 16, 1)));
    // Next to the opposite corner, outside.
    REQUIRE(f.sk.offset(ids, 1, 31, 21, &o).ok());
    REQUIRE(f.sk.setDimensionExpr(o["dimension"], "1.5").ok());
    CHECK(f.sk.snapshot()->dof == dof);
    double sum = 0;
    for (double x : areas(f.sk)) sum += x;
    CHECK(sum == doctest::Approx(area(33, 23, 4.5)));
  }
  SUBCASE("an arc smaller than the distance disappears") {
    Fixture f;
    auto ids = rounded(f, 1);
    REQUIRE(f.sk.offset(ids, 2, 15, 10, &o).ok());
    CHECK(o["created"].size() == 4);
    CHECK(areas(f.sk).back() == doctest::Approx(26 * 16));
  }
  SUBCASE("a circle keeps its distance") {
    Fixture f;
    int64_t c, d;
    REQUIRE(f.sk.addCircle(0, 0, 5, &c).ok());
    REQUIRE(f.sk.offset({c}, 2, 9, 0, &o).ok());
    REQUIRE(f.sk.addDimension(BS_SKC_RADIUS, {c}, "8", true, 0, 0, &d).ok());
    CHECK(f.sk.entity(o["created"][0])->r == doctest::Approx(10));
  }
}

TEST_CASE("sketch: a jump of a projection keeps everything on its side") {
  Fixture f;
  int64_t ex, c, d;
  int64_t h;
  REQUIRE(f.params.add("h", "50 mm", "", ParamKind::User, 0, kDimAny, &h).ok());
  REQUIRE(f.sk.addExternal(0, {3, 47, 4, 40}, "edge:1/e1", &ex).ok());
  REQUIRE(f.sk.addCircle(3.2, 45.6, 0.5, &c).ok());
  int64_t ctr = f.sk.entity(c)->pts[0];
  REQUIRE(f.sk.addConstraint(BS_SKC_POINT_ON_CURVE, {ctr, ex}, nullptr).ok());
  REQUIRE(f.sk.addDimension(BS_SKC_DISTANCE, {f.sk.entity(ex)->pts[0], ctr}, "h * 0.03", true, 0, 0, &d).ok());
  double x, y;
  // The model shrinks: sizes first, the projection with the next computation.
  REQUIRE(f.params.setExpr(h, "40 mm").ok());
  f.sk.onParamsChanged();
  std::map<int64_t, Sketch::ExtUpdate> up;
  up[ex] = {true, 0, {2.8, 37.5, 3.4, 31.8}, "edge:1/e1"};
  REQUIRE(f.sk.syncExternals(up));
  f.sk.pointXY(ctr, &x, &y);
  CHECK(std::hypot(x - 2.8, y - 37.5) == doctest::Approx(1.2));
  CHECK(y < 37.5);
  CHECK(f.sk.solveInfo().status < BS_SOLVE_CONFLICT);
}

TEST_CASE("sketch: array formulas follow the parameters") {
  Fixture f;
  int64_t pitch, c;
  REQUIRE(f.params.add("pitch", "4 mm", "", ParamKind::User, 0, kDimAny, &pitch).ok());
  REQUIRE(f.sk.addCircle(0, 0, 1, &c).ok());
  json o;
  json def = {{"dir1", {1, 0}}, {"count1", 3}, {"step1", 0}, {"functions", {{"x_offset", "i * pitch"}}}};
  REQUIRE(f.sk.pattern({c}, 0, def, &o).ok());
  int64_t last = o["copies"][1][0];
  auto dist = [&] {
    double x0, y0, x1, y1;
    f.sk.pointXY(f.sk.entity(c)->pts[0], &x0, &y0);
    f.sk.pointXY(f.sk.entity(last)->pts[0], &x1, &y1);
    return std::hypot(x1 - x0, y1 - y0);
  };
  CHECK(dist() == doctest::Approx(8));
  REQUIRE(f.sk.hasPatternFunctions());
  REQUIRE(f.params.setExpr(pitch, "5 mm").ok());
  f.sk.onParamsChanged();
  CHECK(dist() == doctest::Approx(10));
  // Still so after saving and loading.
  json saved = f.sk.toJson();
  REQUIRE(f.sk.fromJson(saved).ok());
  REQUIRE(f.params.setExpr(pitch, "6 mm").ok());
  f.sk.onParamsChanged();
  CHECK(dist() == doctest::Approx(12));
}
