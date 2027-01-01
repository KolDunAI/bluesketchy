// OpenCASCADE implementation of bs::geom::Kernel (built as libbs_occt).
#include <BRepAdaptor_Curve.hxx>
#include <BRepLib.hxx>
#include <BRepPrimAPI_MakeBox.hxx>
#include <BRepTools.hxx>
#include <BinTools.hxx>
#include <TopoDS_Iterator.hxx>
#include <functional>
#include <numeric>
#include <sstream>
#include <BRepTools_WireExplorer.hxx>
#include <HLRAlgo_Projector.hxx>
#include <HLRBRep_Algo.hxx>
#include <HLRBRep_HLRToShape.hxx>
#include <gp_Cylinder.hxx>
#include <gp_Cone.hxx>
#include <gp_Sphere.hxx>
#include <gp_Torus.hxx>
#include <BRepAdaptor_Surface.hxx>
#include <BRepAlgoAPI_BooleanOperation.hxx>
#include <BOPAlgo_CellsBuilder.hxx>
#include <BRepAlgoAPI_Common.hxx>
#include <BRepBuilderAPI_Copy.hxx>
#include <BRepBuilderAPI_MakePolygon.hxx>
#include <BRepBuilderAPI_MakeSolid.hxx>
#include <BRepBuilderAPI_Sewing.hxx>
#include <BRepFill.hxx>
#include <BRepAlgoAPI_Section.hxx>
#include <BRepAlgoAPI_Splitter.hxx>
#include <BRepAlgoAPI_Cut.hxx>
#include <BRepAlgoAPI_Fuse.hxx>
#include <BRepBndLib.hxx>
#include <BRepBuilderAPI_MakeEdge.hxx>
#include <BRepBuilderAPI_MakeFace.hxx>
#include <BRepBuilderAPI_MakeWire.hxx>
#include <BRepBuilderAPI_Transform.hxx>
#include <BRepFilletAPI_MakeChamfer.hxx>
#include <BRepFilletAPI_MakeFillet.hxx>
#include <BRepGProp.hxx>
#include <BRepGProp_Domain.hxx>
#include <BRepGProp_Face.hxx>
#include <BRepGProp_Vinert.hxx>
#include <BRepMesh_IncrementalMesh.hxx>
#include <BRepPrimAPI_MakePrism.hxx>
#include <BRepOffsetAPI_DraftAngle.hxx>
#include <BRepOffsetAPI_MakeThickSolid.hxx>
#include <Precision.hxx>
#include <Geom_Surface.hxx>
#include <gp_Pln.hxx>
#include <BRepPrimAPI_MakeRevol.hxx>
#include <TopoDS_Vertex.hxx>
#include <BRepLProp_SLProps.hxx>
#include <BRepBuilderAPI_MakeVertex.hxx>
#include <BRepExtrema_DistShapeShape.hxx>
#include <BRepTopAdaptor_FClass2d.hxx>
#include <GeomAPI_Interpolate.hxx>
#include <GeomAPI_ProjectPointOnCurve.hxx>
#include <TColStd_HArray1OfReal.hxx>
#include <TColgp_HArray1OfPnt.hxx>
#include <TopoDS_Shell.hxx>
#include <GeomAPI_ProjectPointOnSurf.hxx>
#include <BRepOffset_MakeOffset.hxx>
#include <BRepClass3d_SolidClassifier.hxx>
#include <ShapeAnalysis_FreeBounds.hxx>
#include <Geom2d_Line.hxx>
#include <Geom_CylindricalSurface.hxx>
#include <BRepOffsetAPI_MakePipeShell.hxx>
#include <gp_GTrsf.hxx>
#include <BRepBuilderAPI_GTransform.hxx>
#include <BRepOffsetAPI_ThruSections.hxx>
#include <BRepPrimAPI_MakeCone.hxx>
#include <BRepPrimAPI_MakeTorus.hxx>
#include <BRepPrimAPI_MakeSphere.hxx>
#include <BRepPrimAPI_MakeCylinder.hxx>
#include <BRepOffsetAPI_MakePipe.hxx>
#include <BRepAdaptor_CompCurve.hxx>
#include <GCPnts_AbscissaPoint.hxx>
#include <GeomFill_Trihedron.hxx>
#include <BRepCheck_Analyzer.hxx>
#include <BRepClass_FaceClassifier.hxx>
#include <memory>
#include <BRep_Builder.hxx>
#include <BRep_Tool.hxx>
#include <Bnd_Box.hxx>
#include <GCPnts_TangentialDeflection.hxx>
#include <GC_MakeArcOfCircle.hxx>
#include <Geom_BSplineCurve.hxx>
#include <Geom_Ellipse.hxx>
#include <TColStd_Array1OfInteger.hxx>
#include <TColStd_Array1OfReal.hxx>
#include <TColgp_Array1OfPnt.hxx>
#include <GC_MakeSegment.hxx>
#include <ElCLib.hxx>
#include <ElSLib.hxx>
#include <Geom_Circle.hxx>
#include <Geom_Line.hxx>
#include <GProp_GProps.hxx>
#include <Poly_Triangulation.hxx>
#include <Poly_PolygonOnTriangulation.hxx>
#include <Geom2d_Curve.hxx>
#include <ShapeFix_Face.hxx>
#include <ShapeUpgrade_UnifySameDomain.hxx>
#include <Standard_Failure.hxx>
#include <TopExp.hxx>
#include <TopExp_Explorer.hxx>
#include <TopTools_MapOfShape.hxx>
#include <TopTools_IndexedMapOfShape.hxx>
#include <TopTools_IndexedDataMapOfShapeListOfShape.hxx>
#include <TopTools_ListIteratorOfListOfShape.hxx>
#include <BRepTools_History.hxx>
#include <TopoDS.hxx>
#include <TopoDS_Compound.hxx>
#include <TopoDS_Face.hxx>
#include <gp_Ax1.hxx>
#include <gp_Circ.hxx>
#include <gp_Pln.hxx>
#include <gp_Trsf.hxx>
#include <gp_Pnt2d.hxx>

#include <cmath>
#include <algorithm>
#include <atomic>
#include <array>
#include <map>
#include <mutex>
#include <set>
#include <thread>
#include <tuple>
#include <unordered_map>
#include <cstdio>
#include <fstream>

#include "occt/geom_api.h"
#include "occt/overhang.h"
#include "util/upath.h"

#if defined(_WIN32)
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  define WIN32_LEAN_AND_MEAN
#  include <excpt.h>
#  include <windows.h>
#  define BS_OCCT_EXPORT __declspec(dllexport)
#else
#  define BS_OCCT_EXPORT __attribute__((visibility("default")))
#endif

namespace bs::geom {
namespace {

// A shape plus stable names of its faces (index = TopExp::MapShapes order).
// Profile compounds also carry edge tags ("c<sketch curve id>").
struct OShape : Shape {
  TopoDS_Shape s;
  std::vector<std::string> faceNames;
  std::vector<std::pair<TopoDS_Shape, std::string>> edgeTags;
  // Profile faces of one sketch: faces with different numbers do not touch.
  std::vector<int> island;
  explicit OShape(TopoDS_Shape sh) : s(std::move(sh)) {}
};
const TopoDS_Shape& S(const ShapeP& p) { return static_cast<const OShape*>(p.get())->s; }
const OShape& O(const ShapeP& p) { return *static_cast<const OShape*>(p.get()); }

gp_Pnt toW(const Frame& f, double u, double v) {
  double w[3];
  f.toWorld(u, v, w);
  return gp_Pnt(w[0], w[1], w[2]);
}

std::string what(const Standard_Failure& e) {
  const char* m = e.GetMessageString();
  return std::string("OCCT: ") + (m && *m ? m : e.DynamicType()->Name());
}

std::array<long long, 3> centroidKey(const TopoDS_Shape& f) {
  GProp_GProps g;
  if (f.ShapeType() == TopAbs_FACE) BRepGProp::SurfaceProperties(f, g);
  else BRepGProp::LinearProperties(f, g);
  gp_Pnt c = g.CentreOfMass();
  return {std::llround(c.X() * 1e4), std::llround(c.Y() * 1e4), std::llround(c.Z() * 1e4)};
}

// Make names unique: duplicates get "#1", "#2"... ordered by centroid.
void uniquify(const TopTools_IndexedMapOfShape& m, std::vector<std::string>& names) {
  std::map<std::string, std::vector<int>> groups;
  for (int i = 0; i < (int)names.size(); ++i) groups[names[i]].push_back(i);
  for (auto& [n, idx] : groups) {
    if (idx.size() < 2) continue;
    std::vector<std::pair<std::array<long long, 3>, int>> order;
    for (int i : idx) order.push_back({centroidKey(m(i + 1)), i});
    std::sort(order.begin(), order.end());
    for (size_t k = 0; k < order.size(); ++k) names[order[k].second] = n + "#" + std::to_string(k + 1);
  }
}

// Names of result faces from a naming function (empty -> "x").
std::vector<std::string> nameFaces(const TopoDS_Shape& r, const std::function<std::string(const TopoDS_Shape&)>& fn) {
  TopTools_IndexedMapOfShape m;
  TopExp::MapShapes(r, TopAbs_FACE, m);
  std::vector<std::string> names(m.Extent());
  for (int i = 1; i <= m.Extent(); ++i) {
    std::string n = fn(m(i));
    names[i - 1] = n.empty() ? "x" : n;
  }
  uniquify(m, names);
  return names;
}

// Collects result-face names from inputs through a history.
class NameMap {
 public:
  explicit NameMap(const TopoDS_Shape& result) { TopExp::MapShapes(result, TopAbs_FACE, res_); names_.resize(res_.Extent()); }
  void set(const TopoDS_Shape& f, const std::string& n) {
    int i = res_.FindIndex(f);
    if (i > 0 && (names_[i - 1].empty() || n < names_[i - 1])) names_[i - 1] = n;
  }
  template <class H>
  void carry(const ShapeP& in, H& hist) {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(S(in), TopAbs_FACE, m);
    const auto& fn = O(in).faceNames;
    for (int i = 1; i <= m.Extent(); ++i) {
      std::string n = i - 1 < (int)fn.size() ? baseName(fn[i - 1]) : "x";
      const TopoDS_Shape& f = m(i);
      const TopTools_ListOfShape& mods = hist.Modified(f);
      if (!mods.IsEmpty()) {
        for (TopTools_ListIteratorOfListOfShape it(mods); it.More(); it.Next()) set(it.Value(), n);
      } else if (!hist.IsDeleted(f)) {
        set(f, n);
      }
    }
  }
  // Second pass through another history (e.g. UnifySameDomain).
  template <class H>
  NameMap through(const TopoDS_Shape& result, H& hist) const {
    NameMap nm(result);
    for (int i = 1; i <= res_.Extent(); ++i) {
      const std::string& n = names_[i - 1];
      if (n.empty()) continue;
      const TopTools_ListOfShape& mods = hist.Modified(res_(i));
      if (!mods.IsEmpty()) {
        for (TopTools_ListIteratorOfListOfShape it(mods); it.More(); it.Next()) nm.set(it.Value(), n);
      } else if (!hist.IsRemoved(res_(i))) {
        nm.set(res_(i), n);
      }
    }
    return nm;
  }
  std::vector<std::string> done(const std::string& fallback) {
    for (auto& n : names_)
      if (n.empty()) n = fallback;
    uniquify(res_, names_);
    return names_;
  }
  static std::string baseName(const std::string& n) {
    auto h = n.rfind('#');
    return h == std::string::npos ? n : n.substr(0, h);
  }

 private:
  TopTools_IndexedMapOfShape res_;
  std::vector<std::string> names_;
};

ShapeP make(const TopoDS_Shape& s, std::vector<std::string> names) {
  auto o = std::make_shared<OShape>(s);
  o->faceNames = std::move(names);
  return o;
}

// OCCT 7.6-7.8 can loop forever in UnifySameDomain while rebuilding the seam
// of merged periodic faces (IntUnifyFaces keeps adding edges to one wire until
// memory runs out; seen on Android arm64 after a fuse). OCCT built by
// tools/build_occt.cmake has a guard for it (BS_OCCT_USD_GUARD). Any other
// OCCT: keep every edge of a periodic face (cylinder, cone, torus, sphere), so
// those faces are never grouped and that code path never runs; planar faces
// still merge.
#ifndef BS_OCCT_USD_GUARD
#define BS_OCCT_USD_GUARD 0
#endif
void keepPeriodic(ShapeUpgrade_UnifySameDomain& u, const TopoDS_Shape& s, bool always = false) {
  if (BS_OCCT_USD_GUARD && !always) return;
  TopTools_MapOfShape keep;
  for (TopExp_Explorer f(s, TopAbs_FACE); f.More(); f.Next()) {
    BRepAdaptor_Surface a(TopoDS::Face(f.Current()), false);
    if (!a.IsUPeriodic() && !a.IsVPeriodic()) continue;
    for (TopExp_Explorer e(f.Current(), TopAbs_EDGE); e.More(); e.Next()) keep.Add(e.Current());
  }
  if (!keep.IsEmpty()) u.KeepShapes(keep);
}

// UnifySameDomain keeping names (merged faces take the smallest name).
// flatOnly: leave periodic faces alone even where the guard is there.
ShapeP unifyNamed(const TopoDS_Shape& s, NameMap nm, const std::string& fallback, bool flatOnly = false) {
  try {
    ShapeUpgrade_UnifySameDomain u(s, true, true, false);
    keepPeriodic(u, s, flatOnly);
    u.Build();
    Handle(BRepTools_History) h = u.History();
    NameMap n2 = nm.through(u.Shape(), *h);
    return make(u.Shape(), n2.done(fallback));
  } catch (...) {
    return make(s, nm.done(fallback));
  }
}

TopoDS_Shape unify(const TopoDS_Shape& s) {
  try {
    ShapeUpgrade_UnifySameDomain u(s, true, true, false);
    keepPeriodic(u, s);
    u.Build();
    return u.Shape();
  } catch (...) {
    return s;
  }
}

class OcctKernel final : public Kernel {
 public:
  ShapeP profileFaces(const Frame& fr, const std::vector<sk::Region>& regions, std::string* err) override {
    try {
      BRep_Builder bb;
      TopoDS_Compound comp;
      bb.MakeCompound(comp);
      gp_Ax3 ax(gp_Pnt(fr.o[0], fr.o[1], fr.o[2]), gp_Dir(fr.n[0], fr.n[1], fr.n[2]), gp_Dir(fr.x[0], fr.x[1], fr.x[2]));
      gp_Pln pln(ax);
      std::vector<std::pair<TopoDS_Shape, std::string>> tags;
      auto loopWire = [&](const sk::ProfileLoop& L) {
        // One vertex per corner, shared by its two edges. Curve ends may miss the corner by the
        // sketch solver's rounding: the vertex tolerance covers it.
        const size_t n = L.segs.size();
        if (n == 0) throw Standard_Failure("контур профиля не замкнут");
        std::vector<TopoDS_Vertex> vs(n);
        for (size_t k = 0; k < n; ++k) {
          const auto &s = L.segs[k], &prev = L.segs[(k + n - 1) % n];
          if (std::hypot(prev.x1 - s.x0, prev.y1 - s.y0) > 1e-9) throw Standard_Failure("контур профиля не замкнут");
          bb.MakeVertex(vs[k], toW(fr, s.x0, s.y0), Precision::Confusion());
        }
        // Edge on a curve walked from parameter u0 to u1 (u0 < u1), or back.
        auto edgeOn = [&](const Handle(Geom_Curve) & cv, double u0, double u1, size_t k, bool fwd) {
          const TopoDS_Vertex &v0 = vs[fwd ? k : (k + 1) % n], &v1 = vs[fwd ? (k + 1) % n : k];
          for (auto& [v, u] : {std::pair<const TopoDS_Vertex&, double>{v0, u0}, {v1, u1}}) {
            double d = BRep_Tool::Pnt(v).Distance(cv->Value(u));
            if (d > 0.01) throw Standard_Failure("контур профиля не замкнут");
            bb.UpdateVertex(v, d * 1.01 + Precision::Confusion());
          }
          TopoDS_Edge e;
          bb.MakeEdge(e, cv, Precision::Confusion());
          bb.Add(e, v0.Oriented(TopAbs_FORWARD));
          bb.Add(e, v1.Oriented(TopAbs_REVERSED));
          bb.Range(e, u0, u1);
          return fwd ? e : TopoDS::Edge(e.Reversed());
        };
        TopoDS_Wire wire;
        bb.MakeWire(wire);
        for (size_t k = 0; k < n; ++k) {
          const auto& s = L.segs[k];
          gp_Pnt a = toW(fr, s.x0, s.y0), b = toW(fr, s.x1, s.y1);
          TopoDS_Edge e;
          if (s.kind == 2 || s.kind == 3) {
            gp_Dir n(fr.n[0], fr.n[1], fr.n[2]), xd(fr.x[0], fr.x[1], fr.x[2]);
            gp_Dir yd(fr.y[0], fr.y[1], fr.y[2]);
            Handle(Geom_Curve) cv;
            if (s.kind == 2) {
              gp_Vec ax = gp_Vec(xd) * std::cos(s.rot) + gp_Vec(yd) * std::sin(s.rot);
              cv = new Geom_Ellipse(gp_Elips(gp_Ax2(toW(fr, s.cx, s.cy), n, gp_Dir(ax)), s.r, s.r2));
            } else {
              int np = (int)s.poles.size();
              TColgp_Array1OfPnt P(1, np);
              TColStd_Array1OfReal W(1, np);
              bool rational = false;
              for (int k = 0; k < np; ++k) {
                P.SetValue(k + 1, toW(fr, s.poles[k][0], s.poles[k][1]));
                double w = k < (int)s.weights.size() ? s.weights[k] : 1;
                W.SetValue(k + 1, w);
                rational |= std::abs(w - 1) > 1e-12;
              }
              std::vector<double> kn;
              std::vector<int> mu;
              for (double u : s.knots) {
                if (!kn.empty() && std::abs(kn.back() - u) < 1e-12) ++mu.back();
                else kn.push_back(u), mu.push_back(1);
              }
              TColStd_Array1OfReal K(1, (int)kn.size());
              TColStd_Array1OfInteger M(1, (int)kn.size());
              for (size_t k = 0; k < kn.size(); ++k) K.SetValue((int)k + 1, kn[k]), M.SetValue((int)k + 1, mu[k]);
              cv = rational ? new Geom_BSplineCurve(P, W, K, M, s.degree) : new Geom_BSplineCurve(P, K, M, s.degree);
            }
            e = edgeOn(cv, s.p0, s.p1, k, s.ccw);
          } else if (!s.arc) {
            if (a.Distance(b) < Precision::Confusion()) throw Standard_Failure("в контуре есть отрезок нулевой длины");
            e = edgeOn(new Geom_Line(a, gp_Dir(gp_Vec(a, b))), 0, a.Distance(b), k, true);
          } else {
            gp_Circ c(gp_Ax2(toW(fr, s.cx, s.cy), gp_Dir(fr.n[0], fr.n[1], fr.n[2]), gp_Dir(fr.x[0], fr.x[1], fr.x[2])), s.r);
            double u0 = ElCLib::Parameter(c, s.ccw ? a : b), u1 = ElCLib::Parameter(c, s.ccw ? b : a);
            while (u1 <= u0 + 1e-9) u1 += 2 * M_PI;
            e = edgeOn(new Geom_Circle(c), u0, u1, k, s.ccw);
          }
          bb.Add(wire, e);
          tags.push_back({e, "c" + std::to_string(s.curve)});
        }
        wire.Closed(true);
        return wire;
      };
      int n = 0;
      for (auto& r : regions) {
        BRepBuilderAPI_MakeFace mf(pln, loopWire(r.outer), true);
        for (auto& h : r.holes) mf.Add(loopWire(h));
        if (!mf.IsDone()) throw Standard_Failure("не удалось построить грань профиля");
        ShapeFix_Face fix(mf.Face());
        fix.FixOrientation();
        fix.Perform();
        bb.Add(comp, fix.Face());
        ++n;
      }
      if (!n) {
        *err = "Нет профилей";
        return nullptr;
      }
      auto o = std::make_shared<OShape>(comp);
      // Keep only tags of edges that survived into the faces.
      TopTools_IndexedMapOfShape em;
      TopExp::MapShapes(comp, TopAbs_EDGE, em);
      for (auto& t : tags)
        if (em.Contains(t.first)) o->edgeTags.push_back(t);
      o->faceNames.assign(n, "profile");
      o->island = islandsOf(regions);
      return o;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  // Regions of one sketch meet only at its vertices or along its curves, between vertices.
  static std::vector<int> islandsOf(const std::vector<sk::Region>& regions) {
    std::vector<int> up(regions.size());
    std::iota(up.begin(), up.end(), 0);
    std::function<int(int)> root = [&](int i) { return up[i] == i ? i : up[i] = root(up[i]); };
    std::map<std::pair<long long, long long>, int> at;
    const double cell = 1e-4;  // coarse on purpose: a needless fuse is only slower
    for (int i = 0; i < (int)regions.size(); ++i) {
      auto loop = [&](const sk::ProfileLoop& l) {
        for (auto& g : l.segs)
          for (long long dx = 0; dx < 2; ++dx)
            for (long long dy = 0; dy < 2; ++dy) {
              auto [it, fresh] = at.insert({{(long long)std::floor(g.x0 / cell) + dx, (long long)std::floor(g.y0 / cell) + dy}, i});
              if (!fresh) up[root(i)] = root(it->second);
            }
      };
      loop(regions[i].outer);
      for (auto& h : regions[i].holes) loop(h);
    }
    for (int i = 0; i < (int)up.size(); ++i) up[i] = root(i);
    return up;
  }

  // Sweep (prism or revolution) of each profile face, named per profile edge.
  // apart: what does not touch in the profile does not touch in the result either.
  template <class MakeFn>
  ShapeP sweep(const ShapeP& faces, const TopoDS_Shape& base, const gp_Trsf* pre, const std::string& tag, MakeFn makeOne,
               std::string* err, bool apart = false) {
    const OShape& in = O(faces);
    struct Island {
      TopoDS_Shape result;
      std::vector<std::string> names;
    };
    std::vector<Island> done;
    std::map<int, int> islandAt;
    TopTools_IndexedMapOfShape baseFaces;
    TopExp::MapShapes(base, TopAbs_FACE, baseFaces);
    // tags for edges of the (possibly moved) base
    TopTools_IndexedMapOfShape origEdges, baseEdges;
    TopExp::MapShapes(S(faces), TopAbs_EDGE, origEdges);
    TopExp::MapShapes(base, TopAbs_EDGE, baseEdges);
    std::vector<const std::string*> tagAt(origEdges.Extent() + 1, nullptr);
    for (auto& t : in.edgeTags)
      if (int i = origEdges.FindIndex(t.first); i > 0 && !tagAt[i]) tagAt[i] = &t.second;
    auto tagOf = [&](const TopoDS_Shape& e) -> std::string {
      int i = baseEdges.FindIndex(e);  // same index in the original: Transform keeps the order
      return i > 0 && i < (int)tagAt.size() && tagAt[i] ? *tagAt[i] : "c?";
    };
    apart = apart && (int)in.island.size() == baseFaces.Extent();
    for (int fi = 1; fi <= baseFaces.Extent(); ++fi) {
      const TopoDS_Shape& f = baseFaces(fi);
      auto mk = makeOne(f);
      if (!mk->IsDone()) throw Standard_Failure("построение не удалось");
      TopoDS_Shape part = mk->Shape();
      TopTools_IndexedMapOfShape pf;
      TopExp::MapShapes(part, TopAbs_FACE, pf);
      std::vector<std::string> pn(pf.Extent());
      for (TopExp_Explorer ex(f, TopAbs_EDGE); ex.More(); ex.Next()) {
        const TopTools_ListOfShape& g = mk->Generated(ex.Current());
        for (TopTools_ListIteratorOfListOfShape it(g); it.More(); it.Next()) {
          int i = pf.FindIndex(it.Value());
          if (i > 0) pn[i - 1] = tag + ".s:" + tagOf(ex.Current());
        }
      }
      TopoDS_Shape first = mk->FirstShape(f), last = mk->LastShape(f);
      for (TopExp_Explorer ex(first, TopAbs_FACE); ex.More(); ex.Next())
        if (int i = pf.FindIndex(ex.Current())) pn[i - 1] = tag + ".start";
      for (TopExp_Explorer ex(last, TopAbs_FACE); ex.More(); ex.Next())
        if (int i = pf.FindIndex(ex.Current())) pn[i - 1] = tag + ".end";
      auto partP = make(part, nameFacesFrom(pf, pn, tag));
      auto [slot, fresh] = islandAt.insert({apart ? in.island[fi - 1] : 0, (int)done.size()});
      if (fresh) {
        done.push_back({part, O(partP).faceNames});
        continue;
      }
      auto& [result, names] = done[slot->second];
      ShapeP acc = make(result, names);
      BRepAlgoAPI_Fuse fu(result, part);
      if (!fu.IsDone()) throw Standard_Failure("объединение профилей не удалось");
      NameMap nm(fu.Shape());
      nm.carry(acc, fu);
      nm.carry(partP, fu);
      ShapeP merged = unifyNamed(fu.Shape(), nm, tag);
      result = S(merged);
      names = O(merged).faceNames;
    }
    (void)pre;
    (void)err;
    if (done.empty()) return make(TopoDS_Shape(), {});
    if (done.size() == 1) return make(done[0].result, done[0].names);
    TopoDS_Compound all;
    BRep_Builder bb;
    bb.MakeCompound(all);
    for (auto& d : done) {
      if (d.result.ShapeType() != TopAbs_COMPOUND) {
        bb.Add(all, d.result);
        continue;
      }
      for (TopoDS_Iterator it(d.result); it.More(); it.Next()) bb.Add(all, it.Value());
    }
    NameMap nm(all);
    for (auto& d : done) {
      TopTools_IndexedMapOfShape m;
      TopExp::MapShapes(d.result, TopAbs_FACE, m);
      for (int i = 1; i <= m.Extent() && i <= (int)d.names.size(); ++i) nm.set(m(i), NameMap::baseName(d.names[i - 1]));
    }
    return unifyNamed(all, nm, tag);
  }

  static std::vector<std::string> nameFacesFrom(const TopTools_IndexedMapOfShape& m, std::vector<std::string> n,
                                                const std::string& tag) {
    for (auto& x : n)
      if (x.empty()) x = tag + ".x";
    uniquify(m, n);
    return n;
  }

  ShapeP extrude(const ShapeP& faces, const double dir[3], double d1, double d2, double taper, double taperInner,
                 const std::string& tag, std::string* err) override {
    try {
      gp_Vec v(dir[0], dir[1], dir[2]);
      v.Normalize();
      double len = d1 + d2;
      if (std::abs(len) < 1e-9) {
        *err = "Нулевая длина выдавливания";
        return nullptr;
      }
      if (std::abs(taper) >= 1.4 || std::abs(taperInner) >= 1.4) {  // ~80 deg
        *err = "Слишком большой угол уклона";
        return nullptr;
      }
      auto prism = [&](const gp_Vec& dv, double from, double l) {
        TopoDS_Shape base = S(faces);
        gp_Trsf t;
        if (from != 0) {
          t.SetTranslation(dv * from);
          base = base.Moved(TopLoc_Location(t));  // keeps edge order for naming
        }
        return sweep(faces, base, &t, tag, [&](const TopoDS_Shape& f) {
          return std::make_unique<BRepPrimAPI_MakePrism>(f, dv * l, true);
        }, err, true);
      };
      if (std::abs(taper) < 1e-12 && std::abs(taperInner) < 1e-12) return prism(v, -d2, len);
      // Side walls that come from holes (inner wires of the profile faces).
      std::set<std::string> innerSide;
      {
        const OShape& in = O(faces);
        for (TopExp_Explorer fx(S(faces), TopAbs_FACE); fx.More(); fx.Next()) {
          TopoDS_Face f = TopoDS::Face(fx.Current());
          TopTools_IndexedMapOfShape oe;
          TopExp::MapShapes(BRepTools::OuterWire(f), TopAbs_EDGE, oe);
          for (TopExp_Explorer ex(f, TopAbs_EDGE); ex.More(); ex.Next()) {
            if (oe.Contains(ex.Current())) continue;
            for (auto& t : in.edgeTags)
              if (t.first.IsSame(ex.Current())) innerSide.insert(tag + ".s:" + t.second);
          }
        }
      }
      // Tapered: draft the side walls about the sketch plane. Both sides of a
      // two-way extrusion are built separately so each widens/narrows away
      // from the sketch plane, then fused.
      TopExp_Explorer vx(S(faces), TopAbs_VERTEX);
      if (!vx.More()) throw Standard_Failure("пустой профиль");
      gp_Pnt p0 = BRep_Tool::Pnt(TopoDS::Vertex(vx.Current()));
      auto draft = [&](const ShapeP& piece, const gp_Dir& pull) -> ShapeP {
        BRepOffsetAPI_DraftAngle d(S(piece));
        gp_Pln neutral(p0, pull);
        TopTools_IndexedMapOfShape m;
        TopExp::MapShapes(S(piece), TopAbs_FACE, m);
        const auto& fn = O(piece).faceNames;
        for (int i = 1; i <= m.Extent(); ++i) {
          if (i - 1 >= (int)fn.size() || fn[i - 1].find(".s:") == std::string::npos) continue;
          // DraftAngle measures from the face's own material side: the outer wall
          // leans out for -angle, a hole wall leans out (hole grows) for +angle.
          double a = innerSide.count(NameMap::baseName(fn[i - 1])) ? taperInner : -taper;
          if (std::abs(a) < 1e-12) continue;
          d.Add(TopoDS::Face(m(i)), pull, a, neutral, Standard_True);
          if (!d.AddDone()) throw Standard_Failure("уклон для этого профиля построить не удалось");
        }
        d.Build();
        if (!d.IsDone()) throw Standard_Failure("уклон для этого профиля построить не удалось");
        // Walls that lean into each other cross before the far cap: refuse instead of
        // returning a self-intersecting body.
        {
          BRepCheck_Analyzer chk(d.Shape());
          GProp_GProps g;
          BRepGProp::VolumeProperties(d.Shape(), g);
          bool bad = !chk.IsValid() || g.Mass() <= 0;
          TopTools_IndexedMapOfShape rf;
          TopExp::MapShapes(d.Shape(), TopAbs_FACE, rf);
          for (int i = 1; i <= rf.Extent() && !bad; ++i) {
            GProp_GProps fg;
            BRepGProp::SurfaceProperties(rf(i), fg);
            bad = fg.Mass() <= 1e-9;
          }
          if (bad) throw Standard_Failure("стенки с таким уклоном пересекаются — уменьшите угол или длину");
        }
        // Every face maps 1:1 (drafted or unchanged): ModifiedShape gives the image.
        NameMap nm(d.Shape());
        for (int i = 1; i <= m.Extent(); ++i)
          if (i - 1 < (int)fn.size()) nm.set(d.ModifiedShape(m(i)), NameMap::baseName(fn[i - 1]));
        return make(d.Shape(), nm.done(tag + ".x"));
      };
      if (d1 > 1e-9 && d2 > 1e-9) {
        ShapeP fwd = prism(v, 0, d1);
        ShapeP back = prism(-v, 0, d2);
        if (!fwd || !back) return nullptr;
        // The far cap of the backward piece is this feature's start face.
        auto& bn = const_cast<OShape&>(O(back)).faceNames;
        for (auto& n : bn)
          if (NameMap::baseName(n) == tag + ".end") n = tag + ".start";
        ShapeP a = draft(fwd, gp_Dir(v)), b = draft(back, gp_Dir(-v));
        BRepAlgoAPI_Fuse fu(S(a), S(b));
        if (!fu.IsDone()) throw Standard_Failure("объединение сторон не удалось");
        NameMap nm(fu.Shape());
        nm.carry(a, fu);
        nm.carry(b, fu);
        return unifyNamed(fu.Shape(), nm, tag + ".x");
      }
      ShapeP piece = prism(v, -d2, len);
      if (!piece) return nullptr;
      return draft(piece, gp_Dir(v));
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  static std::string shortHash(const std::string& s) {
    uint32_t h = 2166136261u;
    for (unsigned char c : s) h = (h ^ c) * 16777619u;
    char buf[16];
    std::snprintf(buf, sizeof buf, "e%08x", h);
    return buf;
  }

  ShapeP faceProfile(const ShapeP& body, int face, std::string* err) override {
    try {
      TopTools_IndexedMapOfShape fm, em;
      TopExp::MapShapes(S(body), TopAbs_FACE, fm);
      TopExp::MapShapes(S(body), TopAbs_EDGE, em);
      if (face < 0 || face >= fm.Extent()) {
        *err = "Грань не найдена";
        return nullptr;
      }
      TopoDS_Face f = TopoDS::Face(fm(face + 1));
      BRepAdaptor_Surface sa(f);
      if (sa.GetType() != GeomAbs_Plane) {
        *err = "Профилем может быть только плоская грань";
        return nullptr;
      }
      auto names = edgeNames(body);
      auto o = std::make_shared<OShape>(f.Oriented(TopAbs_FORWARD));
      TopTools_IndexedMapOfShape fe;
      TopExp::MapShapes(o->s, TopAbs_EDGE, fe);
      for (int i = 1; i <= fe.Extent(); ++i) {
        int bi = em.FindIndex(fe(i));
        std::string n = bi > 0 && bi - 1 < (int)names.size() ? NameMap::baseName(names[bi - 1]) : "e";
        o->edgeTags.push_back({fe(i), shortHash(n)});
      }
      o->faceNames = {"profile"};
      return o;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  // MakePipe through the interface sweep() expects.
  struct PipeOp {
    BRepOffsetAPI_MakePipe mk;
    PipeOp(const TopoDS_Wire& w, const TopoDS_Shape& f) : mk(w, f, GeomFill_IsCorrectedFrenet) { mk.Build(); }
    bool IsDone() const { return mk.IsDone(); }
    const TopoDS_Shape& Shape() { return mk.Shape(); }
    const TopTools_ListOfShape& Generated(const TopoDS_Shape& s) { return mk.Generated(s); }
    TopoDS_Shape FirstShape(const TopoDS_Shape&) { return mk.FirstShape(); }
    TopoDS_Shape LastShape(const TopoDS_Shape&) { return mk.LastShape(); }
  };

  bool pathWire(const std::vector<PathSeg>& path, TopoDS_Wire* wout, std::string* err) {
      TopTools_ListOfShape edges;
      for (auto& p : path) {
        gp_Pnt a(p.a[0], p.a[1], p.a[2]), m(p.m[0], p.m[1], p.m[2]), b(p.b[0], p.b[1], p.b[2]);
        if (p.kind == 0) {
          if (a.Distance(b) < 1e-9) continue;
          edges.Append(BRepBuilderAPI_MakeEdge(a, b).Edge());
        } else if (p.kind == 1) {
          edges.Append(BRepBuilderAPI_MakeEdge(GC_MakeArcOfCircle(a, m, b).Value()).Edge());
        } else if (p.kind == 2) {
          gp_Circ c(gp_Ax2(a, gp_Dir(p.m[0], p.m[1], p.m[2])), p.r);
          edges.Append(BRepBuilderAPI_MakeEdge(c).Edge());
        } else {
          TopTools_IndexedMapOfShape em;
          TopExp::MapShapes(S(p.body), TopAbs_EDGE, em);
          if (p.edge < 0 || p.edge >= em.Extent()) throw Standard_Failure("ребро пути не найдено");
          edges.Append(em(p.edge + 1));
        }
      }
      BRepBuilderAPI_MakeWire mw;
      mw.Add(edges);
      if (!mw.IsDone()) {
        *err = "Путь должен быть одной непрерывной линией без разветвлений";
        return false;
      }
      TopoDS_Wire w = mw.Wire();
      *wout = w;
      {
        TopTools_IndexedMapOfShape we;
        TopExp::MapShapes(w, TopAbs_EDGE, we);
        if (we.Extent() != edges.Extent()) {
          *err = "Путь должен быть одной непрерывной линией без разветвлений";
          return false;
        }
      }
      return true;
  }

  bool pathFrames(const std::vector<PathSeg>& path, const double nearPt[3], int count, double spacing,
                  std::vector<std::array<double, 6>>* out, std::string* err) override {
    try {
      if (path.empty()) {
        *err = "Выберите путь";
        return false;
      }
      TopoDS_Wire w;
      if (!pathWire(path, &w, err)) return false;
      BRepAdaptor_CompCurve cc(w);
      double u0 = cc.FirstParameter(), u1 = cc.LastParameter();
      double L = GCPnts_AbscissaPoint::Length(cc);
      if (L < 1e-9) {
        *err = "Путь нулевой длины";
        return false;
      }
      gp_Pnt a = cc.Value(u0), b = cc.Value(u1), n(nearPt[0], nearPt[1], nearPt[2]);
      bool closed = a.Distance(b) < 1e-6;
      bool rev = !closed && b.Distance(n) < a.Distance(n);
      double step = spacing > 0 ? spacing : (closed ? L / count : L / (count - 1));
      if (step * (count - 1) > L + 1e-7) {
        *err = "Копии не помещаются на пути: уменьшите шаг или количество";
        return false;
      }
      out->clear();
      for (int k = 0; k < count; ++k) {
        double d = std::min(step * k, L);
        double u = rev ? GCPnts_AbscissaPoint(cc, -d, u1).Parameter() : GCPnts_AbscissaPoint(cc, d, u0).Parameter();
        gp_Pnt p;
        gp_Vec t;
        cc.D1(u, p, t);
        if (t.Magnitude() < 1e-12) throw Standard_Failure("вырожденная касательная");
        t.Normalize();
        if (rev) t.Reverse();
        out->push_back({p.X(), p.Y(), p.Z(), t.X(), t.Y(), t.Z()});
      }
      return true;
    } catch (const Standard_Failure& e) {
      *err = "Путь: " + what(e);
      return false;
    }
  }

  ShapeP sweepAlong(const ShapeP& faces, const std::vector<PathSeg>& path, const std::string& tag,
                    std::string* err) override {
    try {
      if (path.empty()) {
        *err = "Выберите путь";
        return nullptr;
      }
      TopoDS_Wire w;
      if (!pathWire(path, &w, err)) return nullptr;
      gp_Trsf none;
      ShapeP r = sweep(faces, S(faces), &none, tag, [&](const TopoDS_Shape& f) {
        return std::make_unique<PipeOp>(w, f);
      }, err);
      if (!r) return nullptr;
      BRepCheck_Analyzer chk(S(r));
      GProp_GProps gp;
      BRepGProp::VolumeProperties(S(r), gp);
      if (!chk.IsValid() || std::abs(gp.Mass()) < 1e-9) {
        *err = "Тело по пути получилось с самопересечением: уменьшите профиль или скруглите углы пути";
        return nullptr;
      }
      return r;
    } catch (const Standard_Failure& e) {
      *err = "Построение по пути не удалось: " + what(e);
      return nullptr;
    }
  }

  static gp_Ax2 axOf(const Frame& f) {
    return gp_Ax2(gp_Pnt(f.o[0], f.o[1], f.o[2]), gp_Dir(f.n[0], f.n[1], f.n[2]), gp_Dir(f.x[0], f.x[1], f.x[2]));
  }
  // Faces named by their index in the primitive's own map: stable for given kind.
  static ShapeP namedByIndex(const TopoDS_Shape& s, const std::string& tag) {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(s, TopAbs_FACE, m);
    std::vector<std::string> n;
    for (int i = 1; i <= m.Extent(); ++i) n.push_back(tag + ".p" + std::to_string(i));
    return make(s, n);
  }

  ShapeP primitive(int kind, const Frame& f, const std::vector<double>& d, const std::string& tag,
                   std::string* err) override {
    try {
      auto need = [&](size_t n) {
        if (d.size() < n) throw Standard_Failure("мало размеров");
        for (size_t i = 0; i < n; ++i)
          if (!(d[i] > 0) && !(kind == 4 && i < 2 && d[i] == 0)) throw Standard_Failure("размеры должны быть больше нуля");
      };
      gp_Ax2 ax = axOf(f);
      TopoDS_Shape s;
      if (kind == 0) need(3), s = BRepPrimAPI_MakeBox(ax, d[0], d[1], d[2]).Shape();
      else if (kind == 1) need(2), s = BRepPrimAPI_MakeCylinder(ax, d[0], d[1]).Shape();
      else if (kind == 2) need(1), s = BRepPrimAPI_MakeSphere(ax, d[0]).Shape();
      else if (kind == 3) {
        need(2);
        if (d[1] >= d[0]) throw Standard_Failure("радиус сечения тора должен быть меньше радиуса тора");
        s = BRepPrimAPI_MakeTorus(ax, d[0], d[1]).Shape();
      } else if (kind == 4) {
        need(3);
        if (d[0] == 0 && d[1] == 0) throw Standard_Failure("оба радиуса конуса нулевые");
        s = BRepPrimAPI_MakeCone(ax, d[0], d[1], d[2]).Shape();
      } else throw Standard_Failure("неизвестный примитив");
      return namedByIndex(s, tag);
    } catch (const Standard_Failure& e) {
      *err = "Примитив: " + what(e);
      return nullptr;
    }
  }

  ShapeP shell(const ShapeP& body, const std::vector<int>& faces, double t, const std::string& tag,
               std::string* err) override {
    try {
      TopTools_IndexedMapOfShape fm;
      TopExp::MapShapes(S(body), TopAbs_FACE, fm);
      TopTools_ListOfShape rm;
      for (int i : faces) {
        if (i < 0 || i >= fm.Extent()) throw Standard_Failure("грань не найдена");
        rm.Append(fm(i + 1));
      }
      BRepOffsetAPI_MakeThickSolid mk;
      mk.MakeThickSolidByJoin(S(body), rm, -t, 1e-4, BRepOffset_Skin, Standard_False, Standard_False,
                              GeomAbs_Intersection);
      mk.Build();
      if (!mk.IsDone()) {
        *err = "Оболочка не построилась: стенка толще детали или сложные грани";
        return nullptr;
      }
      NameMap nm(mk.Shape());
      const auto& fn = O(body).faceNames;
      for (int i = 1; i <= fm.Extent(); ++i) {
        std::string n = i - 1 < (int)fn.size() ? NameMap::baseName(fn[i - 1]) : "x";
        nm.set(fm(i), n);
        const TopTools_ListOfShape& mods = mk.Modified(fm(i));
        for (TopTools_ListIteratorOfListOfShape it(mods); it.More(); it.Next())
          if (!it.Value().IsSame(fm(i))) nm.set(it.Value(), tag + ".sh:" + n);
        const TopTools_ListOfShape& gen = mk.Generated(fm(i));
        for (TopTools_ListIteratorOfListOfShape it(gen); it.More(); it.Next()) nm.set(it.Value(), tag + ".sh:" + n);
      }
      return make(mk.Shape(), nm.done(tag + ".x"));
    } catch (const Standard_Failure& e) {
      *err = "Оболочка: " + what(e);
      return nullptr;
    }
  }

  ShapeP draft(const ShapeP& body, const std::vector<int>& faces, const Frame& pl, double angle,
               const std::string& tag, std::string* err) override {
    try {
      TopTools_IndexedMapOfShape fm;
      TopExp::MapShapes(S(body), TopAbs_FACE, fm);
      gp_Dir pull(pl.n[0], pl.n[1], pl.n[2]);
      gp_Pln neutral(gp_Pnt(pl.o[0], pl.o[1], pl.o[2]), pull);
      BRepOffsetAPI_DraftAngle dr(S(body));
      for (int i : faces) {
        if (i < 0 || i >= fm.Extent()) throw Standard_Failure("грань не найдена");
        dr.Add(TopoDS::Face(fm(i + 1)), pull, angle, neutral, Standard_True);
        if (!dr.AddDone()) {
          *err = "Уклон для этой грани построить нельзя (грань параллельна плоскости или не подходит по форме)";
          return nullptr;
        }
      }
      dr.Build();
      if (!dr.IsDone()) {
        *err = "Уклон не построился";
        return nullptr;
      }
      NameMap nm(dr.Shape());
      const auto& fn = O(body).faceNames;
      for (int i = 1; i <= fm.Extent(); ++i)
        if (i - 1 < (int)fn.size()) nm.set(dr.ModifiedShape(fm(i)), NameMap::baseName(fn[i - 1]));
      return make(dr.Shape(), nm.done(tag + ".x"));
    } catch (const Standard_Failure& e) {
      *err = "Уклон: " + what(e);
      return nullptr;
    }
  }

  ShapeP scale(const ShapeP& body, const double c[3], double sx, double sy, double sz, std::string* err) override {
    try {
      if (!(sx > 0 && sy > 0 && sz > 0)) {
        *err = "Масштаб должен быть больше нуля";
        return nullptr;
      }
      if (std::abs(sx - sy) < 1e-12 && std::abs(sx - sz) < 1e-12) {
        gp_Trsf t;
        t.SetScale(gp_Pnt(c[0], c[1], c[2]), sx);
        BRepBuilderAPI_Transform tr(S(body), t, Standard_True);
        NameMap nm(tr.Shape());
        nm.carry(body, tr);
        return make(tr.Shape(), nm.done("scaled"));
      }
      gp_GTrsf g;
      g.SetValue(1, 1, sx), g.SetValue(2, 2, sy), g.SetValue(3, 3, sz);
      g.SetValue(1, 4, c[0] * (1 - sx)), g.SetValue(2, 4, c[1] * (1 - sy)), g.SetValue(3, 4, c[2] * (1 - sz));
      BRepBuilderAPI_GTransform tr(S(body), g, Standard_True);
      NameMap nm(tr.Shape());
      nm.carry(body, tr);
      return make(tr.Shape(), nm.done("scaled"));
    } catch (const Standard_Failure& e) {
      *err = "Масштаб: " + what(e);
      return nullptr;
    }
  }

  ShapeP loft(const std::vector<ShapeP>& sections, bool ruled, bool closed, const std::string& tag,
              std::string* err) override {
    try {
      if (sections.size() < 2) {
        *err = "Нужно минимум два профиля";
        return nullptr;
      }
      BRepOffsetAPI_ThruSections ts(Standard_True, ruled ? Standard_True : Standard_False);
      std::vector<TopoDS_Wire> wires;
      for (auto& sct : sections) {
        TopExp_Explorer fx(S(sct), TopAbs_FACE);
        if (!fx.More()) throw Standard_Failure("пустой профиль");
        TopoDS_Face f = TopoDS::Face(fx.Current());
        fx.Next();
        if (fx.More()) {
          *err = "Лофт: в каждом профиле должна быть одна область";
          return nullptr;
        }
        TopoDS_Wire w = BRepTools::OuterWire(f);
        int nw = 0;
        for (TopExp_Explorer wx(f, TopAbs_WIRE); wx.More(); wx.Next()) ++nw;
        if (nw > 1) {
          *err = "Лофт: профили с отверстиями пока не поддерживаются";
          return nullptr;
        }
        wires.push_back(w);
        ts.AddWire(w);
      }
      if (closed) ts.AddWire(wires.front());
      ts.CheckCompatibility(Standard_True);
      ts.Build();
      if (!ts.IsDone()) {
        *err = "Лофт не построился: проверьте порядок и форму профилей";
        return nullptr;
      }
      TopTools_IndexedMapOfShape m;
      TopExp::MapShapes(ts.Shape(), TopAbs_FACE, m);
      std::vector<std::string> n(m.Extent());
      for (size_t si = 0; si < wires.size(); ++si) {
        int ei = 0;
        for (BRepTools_WireExplorer we(wires[si]); we.More(); we.Next(), ++ei) {
          TopoDS_Shape gf = ts.GeneratedFace(we.Current());
          if (int i = gf.IsNull() ? 0 : m.FindIndex(gf)) n[i - 1] = tag + ".s" + std::to_string(ei);
        }
      }
      if (!closed) {
        if (int i = m.FindIndex(ts.FirstShape())) n[i - 1] = tag + ".start";
        if (int i = m.FindIndex(ts.LastShape())) n[i - 1] = tag + ".end";
        for (TopExp_Explorer ex(ts.FirstShape(), TopAbs_FACE); ex.More(); ex.Next())
          if (int i = m.FindIndex(ex.Current())) n[i - 1] = tag + ".start";
        for (TopExp_Explorer ex(ts.LastShape(), TopAbs_FACE); ex.More(); ex.Next())
          if (int i = m.FindIndex(ex.Current())) n[i - 1] = tag + ".end";
      }
      for (auto& x : n)
        if (x.empty()) x = tag + ".s";
      uniquify(m, n);
      return make(ts.Shape(), n);
    } catch (const Standard_Failure& e) {
      *err = "Лофт: " + what(e);
      return nullptr;
    }
  }

  ShapeP thicken(const ShapeP& body, const std::vector<int>& faces, double t, bool both, const std::string& tag,
                 std::string* err) override {
    try {
      TopTools_IndexedMapOfShape fm;
      TopExp::MapShapes(S(body), TopAbs_FACE, fm);
      if (faces.empty()) throw Standard_Failure("выберите грани");
      ShapeP acc;
      int k = 0;
      for (int i : faces) {
        if (i < 0 || i >= fm.Extent()) throw Standard_Failure("грань не найдена");
        TopoDS_Shape f = fm(i + 1);
        auto one = [&](double off) -> TopoDS_Shape {
          BRepOffsetAPI_MakeThickSolid mk;
          mk.MakeThickSolidBySimple(f, off);
          mk.Build();
          if (!mk.IsDone()) throw Standard_Failure("утолщение не построилось");
          return mk.Shape();
        };
        std::vector<TopoDS_Shape> parts;
        if (both) parts = {one(t / 2), one(-t / 2)};
        else parts = {one(t)};
        for (auto& p : parts) {
          ShapeP ps = namedByIndex(p, tag + ".t" + std::to_string(k++));
          if (!acc) acc = ps;
          else {
            acc = boolean(BoolOp::Fuse, acc, ps, err);
            if (!acc) return nullptr;
          }
        }
      }
      return acc;
    } catch (const Standard_Failure& e) {
      *err = "Утолщение: " + what(e);
      return nullptr;
    }
  }

  ShapeP holeTool(const double o[3], const double d[3], double dia, double depth, double tip, double cbd, double cbh,
                  double csd, double csAngle, std::string* err) override {
    try {
      if (!(dia > 0) || !(depth > 0)) {
        *err = "Диаметр и глубина отверстия должны быть больше нуля";
        return nullptr;
      }
      gp_Dir dir(d[0], d[1], d[2]);
      double lift = 0.01 + std::max(cbh, 0.0);  // start slightly above the face
      gp_Pnt top = gp_Pnt(o[0], o[1], o[2]).Translated(gp_Vec(dir) * -0.01);
      gp_Ax2 ax(top, dir);
      TopoDS_Shape tool = BRepPrimAPI_MakeCylinder(ax, dia / 2, depth + 0.01).Shape();
      auto fuse = [&](const TopoDS_Shape& x) {
        BRepAlgoAPI_Fuse fu(tool, x);
        if (!fu.IsDone()) throw Standard_Failure("сборка инструмента отверстия");
        tool = fu.Shape();
      };
      if (tip > 1e-6 && tip < M_PI - 1e-6) {
        double h = (dia / 2) / std::tan(tip / 2);
        gp_Ax2 ax2(top.Translated(gp_Vec(dir) * (depth + 0.01)), dir);
        fuse(BRepPrimAPI_MakeCone(ax2, dia / 2, 0, h).Shape());
      }
      if (cbd > dia && cbh > 0) {
        fuse(BRepPrimAPI_MakeCylinder(ax, cbd / 2, cbh + 0.01).Shape());
      } else if (csd > dia && csAngle > 1e-6 && csAngle < M_PI) {
        double h = (csd - dia) / 2 / std::tan(csAngle / 2);
        gp_Ax2 ax3(top, dir);
        // cone from the countersink diameter at the face down to the hole diameter
        fuse(BRepPrimAPI_MakeCone(ax3, csd / 2 + 0.01 * std::tan(csAngle / 2), dia / 2, h + 0.01).Shape());
      }
      (void)lift;
      ShapeUpgrade_UnifySameDomain u(tool, true, true, false);
      keepPeriodic(u, tool);
      u.Build();
      return namedByIndex(u.Shape(), "hole");
    } catch (const Standard_Failure& e) {
      *err = "Отверстие: " + what(e);
      return nullptr;
    }
  }

  ShapeP coil(const Frame& f, double r, double pitch, double turns, double sr, const std::string& tag,
              std::string* err) override {
    try {
      if (!(r > 0) || !(pitch > 0) || !(turns > 0) || !(sr > 0)) {
        *err = "Пружина: все размеры должны быть больше нуля";
        return nullptr;
      }
      if (sr * 2 >= pitch) {
        *err = "Пружина: сечение больше шага, витки пересекаются";
        return nullptr;
      }
      if (sr >= r) {
        *err = "Пружина: сечение больше радиуса";
        return nullptr;
      }
      gp_Ax3 ax(axOf(f));
      Handle(Geom_CylindricalSurface) cyl = new Geom_CylindricalSurface(ax, r);
      // Helix: a line on the cylinder's (u = angle, v = height) parameter plane.
      gp_Lin2d ln(gp_Pnt2d(0, 0), gp_Dir2d(2 * M_PI, pitch));
      Handle(Geom2d_Line) l2 = new Geom2d_Line(ln);
      double len = turns * std::sqrt(4 * M_PI * M_PI + pitch * pitch);
      TopoDS_Edge he = BRepBuilderAPI_MakeEdge(l2, cyl, 0, len).Edge();
      BRepLib::BuildCurves3d(he);
      TopoDS_Wire spine = BRepBuilderAPI_MakeWire(he).Wire();
      // Section: circle at the helix start, normal to its tangent.
      BRepAdaptor_Curve hc(he);
      gp_Pnt p0;
      gp_Vec t0;
      hc.D1(hc.FirstParameter(), p0, t0);
      gp_Circ sc(gp_Ax2(p0, gp_Dir(t0)), sr);
      TopoDS_Wire sw = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(sc).Edge()).Wire();
      BRepOffsetAPI_MakePipeShell ps(spine);
      ps.SetMode(gp_Dir(f.n[0], f.n[1], f.n[2]));  // binormal mode: no twist about the axis
      ps.Add(sw);
      ps.Build();
      if (!ps.IsDone() || !ps.MakeSolid()) {
        *err = "Пружина не построилась";
        return nullptr;
      }
      return namedByIndex(ps.Shape(), tag);
    } catch (const Standard_Failure& e) {
      *err = "Пружина: " + what(e);
      return nullptr;
    }
  }

  ShapeP pipe(const std::vector<PathSeg>& path, double ro, double ri, const std::string& tag,
              std::string* err) override {
    try {
      if (!(ro > 0) || ri < 0 || ri >= ro) {
        *err = "Труба: наружный диаметр больше внутреннего и больше нуля";
        return nullptr;
      }
      TopoDS_Wire w;
      if (!pathWire(path, &w, err)) return nullptr;
      BRepAdaptor_CompCurve cc(w);
      gp_Pnt p0;
      gp_Vec t0;
      cc.D1(cc.FirstParameter(), p0, t0);
      gp_Ax2 ax(p0, gp_Dir(t0));
      TopoDS_Wire outer = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(ax, ro)).Edge()).Wire();
      BRepBuilderAPI_MakeFace mf(gp_Pln(ax), outer);
      std::vector<std::pair<TopoDS_Shape, std::string>> tags;
      if (ri > 0) {
        TopoDS_Wire inner = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(gp_Circ(ax, ri)).Edge()).Wire();
        inner.Reverse();
        mf.Add(inner);
      }
      TopoDS_Face face = mf.Face();
      auto o = std::make_shared<OShape>(face);
      for (TopExp_Explorer ex(face, TopAbs_EDGE); ex.More(); ex.Next()) {
        BRepAdaptor_Curve c(TopoDS::Edge(ex.Current()));
        o->edgeTags.push_back({ex.Current(), c.Circle().Radius() > (ro + ri) / 2 ? "outer" : "inner"});
      }
      o->faceNames = {"profile"};
      gp_Trsf none;
      ShapeP r = sweep(o, face, &none, tag, [&](const TopoDS_Shape& fc) { return std::make_unique<PipeOp>(w, fc); },
                       err);
      if (!r) return nullptr;
      BRepCheck_Analyzer chk(S(r));
      if (!chk.IsValid()) {
        *err = "Труба получилась с самопересечением: уменьшите диаметр или скруглите углы пути";
        return nullptr;
      }
      return r;
    } catch (const Standard_Failure& e) {
      *err = "Труба: " + what(e);
      return nullptr;
    }
  }

  std::vector<std::string> vertexNames(const ShapeP& s) override {
    TopTools_IndexedMapOfShape faces, verts;
    TopExp::MapShapes(S(s), TopAbs_FACE, faces);
    TopExp::MapShapes(S(s), TopAbs_VERTEX, verts);
    TopTools_IndexedDataMapOfShapeListOfShape anc;
    TopExp::MapShapesAndAncestors(S(s), TopAbs_VERTEX, TopAbs_FACE, anc);
    const auto& fn = O(s).faceNames;
    std::vector<std::string> names(verts.Extent());
    for (int i = 1; i <= verts.Extent(); ++i) {
      std::set<std::string> adj;
      if (anc.Contains(verts(i)))
        for (TopTools_ListIteratorOfListOfShape it(anc.FindFromKey(verts(i))); it.More(); it.Next()) {
          int fi = faces.FindIndex(it.Value());
          if (fi > 0 && fi - 1 < (int)fn.size()) adj.insert(fn[fi - 1]);
        }
      std::string n;
      for (auto& a : adj) n += (n.empty() ? "" : "&") + a;
      names[i - 1] = n.empty() ? "v" : n;
    }
    uniquify(verts, names);
    return names;
  }
  int vertexCount(const ShapeP& s) override {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(S(s), TopAbs_VERTEX, m);
    return m.Extent();
  }
  bool vertexPos(const ShapeP& s, int idx, double p[3]) override {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(S(s), TopAbs_VERTEX, m);
    if (idx < 0 || idx >= m.Extent()) return false;
    gp_Pnt q = BRep_Tool::Pnt(TopoDS::Vertex(m(idx + 1)));
    p[0] = q.X(), p[1] = q.Y(), p[2] = q.Z();
    return true;
  }
  bool faceClosest(const ShapeP& s, int face, const double p[3], double q[3], double n[3]) override {
    try {
      TopoDS_Shape f = nth(s, TopAbs_FACE, face);
      if (f.IsNull()) return false;
      BRepExtrema_DistShapeShape ds(BRepBuilderAPI_MakeVertex(gp_Pnt(p[0], p[1], p[2])).Vertex(), f);
      if (!ds.IsDone() || ds.NbSolution() < 1) return false;
      gp_Pnt c = ds.PointOnShape2(1);
      double u, v;
      if (ds.SupportTypeShape2(1) != BRepExtrema_IsInFace) {
        BRepAdaptor_Surface sa(TopoDS::Face(f));
        GeomAPI_ProjectPointOnSurf pr(c, BRep_Tool::Surface(TopoDS::Face(f)));
        if (pr.NbPoints() < 1) return false;
        pr.LowerDistanceParameters(u, v);
      } else {
        ds.ParOnFaceS2(1, u, v);
      }
      BRepAdaptor_Surface sa(TopoDS::Face(f));
      BRepLProp_SLProps pr(sa, u, v, 1, 1e-7);
      if (!pr.IsNormalDefined()) return false;
      gp_Dir nd = pr.Normal();
      if (f.Orientation() == TopAbs_REVERSED) nd.Reverse();
      q[0] = c.X(), q[1] = c.Y(), q[2] = c.Z();
      n[0] = nd.X(), n[1] = nd.Y(), n[2] = nd.Z();
      return true;
    } catch (const Standard_Failure&) {
      return false;
    }
  }
  bool edgeClosest(const ShapeP& s, int edge, const double p[3], double q[3], double t[3]) override {
    try {
      TopoDS_Shape e = nth(s, TopAbs_EDGE, edge);
      if (e.IsNull()) return false;
      BRepExtrema_DistShapeShape ds(BRepBuilderAPI_MakeVertex(gp_Pnt(p[0], p[1], p[2])).Vertex(), e);
      if (!ds.IsDone() || ds.NbSolution() < 1) return false;
      double w;
      BRepAdaptor_Curve c(TopoDS::Edge(e));
      if (ds.SupportTypeShape2(1) == BRepExtrema_IsOnEdge) ds.ParOnEdgeS2(1, w);
      else {
        gp_Pnt x = ds.PointOnShape2(1);
        w = c.Value(c.FirstParameter()).Distance(x) < c.Value(c.LastParameter()).Distance(x) ? c.FirstParameter()
                                                                                                : c.LastParameter();
      }
      gp_Pnt x;
      gp_Vec v;
      c.D1(w, x, v);
      if (v.Magnitude() < 1e-12) return false;
      v.Normalize();
      q[0] = x.X(), q[1] = x.Y(), q[2] = x.Z();
      t[0] = v.X(), t[1] = v.Y(), t[2] = v.Z();
      return true;
    } catch (const Standard_Failure&) {
      return false;
    }
  }
  bool pathPoint(const std::vector<PathSeg>& path, double fr, double q[3], double t[3], std::string* err) override {
    try {
      TopoDS_Wire w;
      if (!pathWire(path, &w, err)) return false;
      BRepAdaptor_CompCurve cc(w);
      double L = GCPnts_AbscissaPoint::Length(cc);
      double u = GCPnts_AbscissaPoint(cc, std::clamp(fr, 0.0, 1.0) * L, cc.FirstParameter()).Parameter();
      gp_Pnt p;
      gp_Vec v;
      cc.D1(u, p, v);
      if (v.Magnitude() < 1e-12) throw Standard_Failure("вырожденная касательная");
      v.Normalize();
      q[0] = p.X(), q[1] = p.Y(), q[2] = p.Z();
      t[0] = v.X(), t[1] = v.Y(), t[2] = v.Z();
      return true;
    } catch (const Standard_Failure& e) {
      *err = "Путь: " + what(e);
      return false;
    }
  }

  ShapeP thinExtrude(const ShapeP& faces, const double dir[3], double d1, double d2, double t, int side,
                     const std::string& tag, std::string* err) override {
    try {
      if (t <= 1e-9) {
        *err = "Толщина стенки должна быть больше нуля";
        return nullptr;
      }
      gp_Vec v(dir[0], dir[1], dir[2]);
      v.Normalize();
      double len = d1 + d2;
      if (std::abs(len) < 1e-9) {
        *err = "Нулевая длина выдавливания";
        return nullptr;
      }
      const OShape& in = O(faces);
      // One single-loop face per profile loop: holes become faces of their own
      // whose walls grow the other way.
      std::vector<std::pair<TopoDS_Face, double>> loops;  // face, sign
      for (TopExp_Explorer fx(S(faces), TopAbs_FACE); fx.More(); fx.Next()) {
        TopoDS_Face f = TopoDS::Face(fx.Current());
        Handle(Geom_Surface) surf = BRep_Tool::Surface(f);
        TopoDS_Wire outer = BRepTools::OuterWire(f);
        for (TopExp_Explorer wx(f, TopAbs_WIRE); wx.More(); wx.Next()) {
          TopoDS_Wire w = TopoDS::Wire(wx.Current());
          bool isOuter = w.IsSame(outer);
          BRepBuilderAPI_MakeFace mf(surf, isOuter ? w : TopoDS::Wire(w.Reversed()), Precision::Confusion());
          if (!mf.IsDone()) throw Standard_Failure("контур профиля");
          ShapeFix_Face fix(mf.Face());
          fix.FixOrientation();
          fix.Perform();
          loops.push_back({fix.Face(), isOuter ? 1.0 : -1.0});
        }
      }
      std::vector<double> offs;
      if (side < 0) offs = {-t};
      else if (side > 0) offs = {t};
      else offs = {-t / 2, t / 2};
      ShapeP acc;
      for (auto& [lf, sign] : loops) {
        auto lo = std::make_shared<OShape>(lf);
        TopTools_IndexedMapOfShape em;
        TopExp::MapShapes(lf, TopAbs_EDGE, em);
        for (auto& tg : in.edgeTags)
          for (int i = 1; i <= em.Extent(); ++i)
            if (em(i).IsSame(tg.first)) lo->edgeTags.push_back({em(i), tg.second});
        lo->faceNames = {"profile"};
        ShapeP loP = lo;
        TopoDS_Shape base = lf;
        gp_Trsf tr;
        if (d2 != 0) {
          tr.SetTranslation(v * -d2);
          base = base.Moved(TopLoc_Location(tr));
        }
        ShapeP prism = sweep(loP, base, &tr, tag, [&](const TopoDS_Shape& f) {
          return std::make_unique<BRepPrimAPI_MakePrism>(f, v * len, true);
        }, err);
        if (!prism) return nullptr;
        for (double off : offs) {
          TopTools_ListOfShape caps;
          TopTools_IndexedMapOfShape pm;
          TopExp::MapShapes(S(prism), TopAbs_FACE, pm);
          const auto& pn = O(prism).faceNames;
          for (int i = 1; i <= pm.Extent(); ++i) {
            std::string b = NameMap::baseName(pn[i - 1]);
            if (b == tag + ".start" || b == tag + ".end") caps.Append(pm(i));
          }
          BRepOffsetAPI_MakeThickSolid mk;
          mk.MakeThickSolidByJoin(S(prism), caps, off * sign, 1e-6, BRepOffset_Skin, Standard_False, Standard_False,
                                  GeomAbs_Intersection);
          mk.Build();
          if (!mk.IsDone()) throw Standard_Failure("тонкая стенка не построена (слишком большая толщина?)");
          NameMap nm(mk.Shape());
          nm.carry(prism, mk);
          // Offset walls: named after the wall they were offset from.
          for (int i = 1; i <= pm.Extent(); ++i) {
            const TopTools_ListOfShape& g = mk.Generated(pm(i));
            for (TopTools_ListIteratorOfListOfShape it(g); it.More(); it.Next())
              nm.set(it.Value(), NameMap::baseName(pn[i - 1]) + ".thin");
          }
          ShapeP piece = make(mk.Shape(), nm.done(tag + ".thin"));
          if (!acc) {
            acc = piece;
          } else {
            BRepAlgoAPI_Fuse fu(S(acc), S(piece));
            if (!fu.IsDone()) throw Standard_Failure("объединение стенок не удалось");
            NameMap n2(fu.Shape());
            n2.carry(acc, fu);
            n2.carry(piece, fu);
            acc = unifyNamed(fu.Shape(), n2, tag + ".thin");
          }
        }
      }
      return acc;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  ShapeP revolve(const ShapeP& faces, const double o[3], const double d[3], double a1, double a2, const std::string& tag,
                 std::string* err) override {
    try {
      gp_Ax1 ax(gp_Pnt(o[0], o[1], o[2]), gp_Dir(d[0], d[1], d[2]));
      TopoDS_Shape base = S(faces);
      double total = a1 + a2;
      gp_Trsf t;
      if (a2 != 0) {
        t.SetRotation(ax, -a2);
        base = base.Moved(TopLoc_Location(t));
      }
      if (total <= 1e-9) {
        *err = "Нулевой угол вращения";
        return nullptr;
      }
      bool full = total >= 2 * 3.14159265358979323846 - 1e-9;
      return sweep(faces, base, &t, tag, [&](const TopoDS_Shape& f) {
        return full ? std::make_unique<BRepPrimAPI_MakeRevol>(f, ax, true)
                    : std::make_unique<BRepPrimAPI_MakeRevol>(f, ax, total, true);
      }, err, true);
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  // Volume of a solid shape, -1 when it has no solids (faces, wires).
  static double solidVolume(const TopoDS_Shape& s) {
    if (s.IsNull() || !TopExp_Explorer(s, TopAbs_SOLID).More()) return -1;
    GProp_GProps g;
    BRepGProp::VolumeProperties(s, g);
    return g.Mass();
  }

  // Vertices that lie far apart are sometimes merged into one with a tolerance
  // of millimetres. Such a body looks right but breaks the next operations.
  // So a new body may not be much rougher than what it was made of.
  static double vertexTolerance(const TopoDS_Shape& s) {
    double t = 0;
    for (TopExp_Explorer x(s, TopAbs_VERTEX); x.More(); x.Next())
      t = std::max(t, BRep_Tool::Tolerance(TopoDS::Vertex(x.Current())));
    return t;
  }
  static double toleranceLimit(double before) { return std::max(0.05, 2 * before); }

  // The same by Gauss-Kronrod: slower, for faces bounded by splines, where the
  // quick integral is off by some 1e-4 of the volume. (VolumeProperties with a
  // tolerance is no better there: it stops at values off by several percent.)
  static double exactVolume(const TopoDS_Shape& s) {
    if (s.IsNull() || !TopExp_Explorer(s, TopAbs_SOLID).More()) return -1;
    GProp_GProps g;
    BRepGProp::VolumePropertiesGK(s, g, 1e-6, Standard_False, Standard_True);
    return g.Mass();
  }

  // Whether the operation can give volume `v` out of `va` and `vb`.
  static bool volumeFits(BoolOp op, double va, double vb, double v, double rel) {
    double eps = 1e-6 + rel * (va + vb);
    if (op == BoolOp::Fuse) return v >= std::max(va, vb) - eps && v <= va + vb + eps;
    if (op == BoolOp::Cut) return v >= va - vb - eps && v <= va + eps;
    return v <= std::min(va, vb) + eps;
  }

  // OCCT can report success and still lose a part of the body when faces
  // nearly coincide, so the volume must be one the operation can give.
  static bool resultOk(BoolOp op, const TopoDS_Shape& a, const TopoDS_Shape& b, double va, double vb, double tol,
                       const TopoDS_Shape& r) {
    if (va < 0 || vb < 0) return true;
    if (vertexTolerance(r) > tol) return false;
    double v = std::max(0.0, solidVolume(r));
    if (volumeFits(op, va, vb, v, 1e-5)) return true;
    // A near miss may be the error of the quick integral, not of the result.
    if (!volumeFits(op, va, vb, v, 1e-2)) return false;
    return volumeFits(op, exactVolume(a), exactVolume(b), std::max(0.0, exactVolume(r)), 1e-5);
  }

  ShapeP boolean(BoolOp op, const ShapeP& a, const ShapeP& b, std::string* err) override {
    try {
      double va = solidVolume(S(a)), vb = solidVolume(S(b));
      double tol = toleranceLimit(std::max(vertexTolerance(S(a)), vertexTolerance(S(b))));
      // The second and third tries glue what the exact one could not match.
      for (double fuzzy : {0.0, 1e-5, 1e-4}) {
        std::unique_ptr<BRepAlgoAPI_BooleanOperation> bop;
        if (op == BoolOp::Fuse) bop = std::make_unique<BRepAlgoAPI_Fuse>();
        else if (op == BoolOp::Cut) bop = std::make_unique<BRepAlgoAPI_Cut>();
        else bop = std::make_unique<BRepAlgoAPI_Common>();
        TopTools_ListOfShape args, tools;
        args.Append(S(a));
        tools.Append(S(b));
        bop->SetArguments(args);
        bop->SetTools(tools);
        if (fuzzy > 0) bop->SetFuzzyValue(fuzzy);
        bop->Build();
        if (!bop->IsDone() || !resultOk(op, S(a), S(b), va, vb, tol, bop->Shape())) continue;
        NameMap nm(bop->Shape());
        nm.carry(a, *bop);
        nm.carry(b, *bop);
        ShapeP r = unifyNamed(bop->Shape(), nm, "x");
        if (r && resultOk(op, S(a), S(b), va, vb, tol, S(r))) return r;
      }
      *err = "Булева операция не удалась: грани тел почти совпадают. Сдвиньте одну из них";
      return nullptr;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  ShapeP fuseMany(const ShapeP& a, const std::vector<ShapeP>& tools, std::string* err) override {
    try {
      if (tools.empty()) return a;
      BRepAlgoAPI_Fuse op;
      TopTools_ListOfShape args, tl;
      args.Append(S(a));
      for (auto& t : tools) tl.Append(S(t));
      op.SetArguments(args);
      op.SetTools(tl);
      op.SetRunParallel(Standard_True);
      op.Build();
      if (!op.IsDone() || op.HasErrors()) {
        *err = "Булева операция не удалась";
        return nullptr;
      }
      NameMap nm(op.Shape());
      nm.carry(a, op);
      for (auto& t : tools) nm.carry(t, op);
      ShapeP r = unifyNamed(op.Shape(), nm, "x");
      // Part of the body lost: join one by one, with the retries of boolean().
      double most = solidVolume(S(a)), sum = most, tol = vertexTolerance(S(a));
      bool solids = most >= 0;
      for (auto& t : tools) {
        double v = solidVolume(S(t));
        solids = solids && v >= 0;
        most = std::max(most, v);
        sum += v;
        tol = std::max(tol, vertexTolerance(S(t)));
      }
      tol = toleranceLimit(tol);
      double v = r ? solidVolume(S(r)) : -1, eps = 1e-6 + 1e-5 * sum;
      if (!solids || (v >= most - eps && v <= sum + eps && vertexTolerance(S(r)) <= tol)) return r;
      r = a;
      for (auto& t : tools)
        if (!(r = boolean(BoolOp::Fuse, r, t, err))) return nullptr;
      return r;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  // Faces made by a blend are named after the edge they replace
  // (tag + ".r:" + edge name). `names`: edge names to use instead of the body's.
  template <class Mk>
  ShapeP blendNamed(const ShapeP& body, Mk& mk, const std::vector<int>& edges, const std::string& tag,
                    const std::vector<std::string>* names = nullptr) {
    NameMap nm(mk.Shape());
    nm.carry(body, mk);
    auto en = edgeNames(body);
    TopTools_IndexedMapOfShape em;
    TopExp::MapShapes(S(body), TopAbs_EDGE, em);
    for (size_t k = 0; k < edges.size(); ++k) {
      int e = edges[k];
      const std::string& n = names && k < names->size() ? (*names)[k] : en[e];
      const TopTools_ListOfShape& g = mk.Generated(em(e + 1));
      for (TopTools_ListIteratorOfListOfShape it(g); it.More(); it.Next()) nm.set(it.Value(), tag + ".r:" + n);
    }
    return make(mk.Shape(), nm.done(tag + ".v"));
  }

  static bool solidOk(const TopoDS_Shape& s) {
    if (s.IsNull()) return false;
    BRepCheck_Analyzer chk(s);
    if (!chk.IsValid()) return false;
    GProp_GProps g;
    BRepGProp::VolumeProperties(s, g);
    return g.Mass() > 1e-9;
  }

  // Where an edge lies, to find it again after other blends changed the body.
  struct EdgeSig {
    int type = 0;  // 1 line, 2 circle, 0 other
    gp_Pnt p, mid;
    gp_Dir d;
    double t0 = 0, t1 = 0, r = 0;
    std::string name;
  };
  static EdgeSig edgeSig(const TopoDS_Edge& e) {
    EdgeSig g;
    BRepAdaptor_Curve c(e);
    double f = c.FirstParameter(), l = c.LastParameter();
    g.mid = c.Value((f + l) / 2);
    if (c.GetType() == GeomAbs_Line) {
      g.type = 1;
      g.p = c.Value(f);
      g.d = c.Line().Direction();
      g.t0 = 0;
      g.t1 = gp_Vec(g.p, c.Value(l)).Dot(gp_Vec(g.d));
      if (g.t1 < g.t0) std::swap(g.t0, g.t1);
    } else if (c.GetType() == GeomAbs_Circle) {
      g.type = 2;
      g.p = c.Circle().Location();
      g.d = c.Circle().Axis().Direction();
      g.r = c.Circle().Radius();
    }
    return g;
  }
  static int findEdge(const TopoDS_Shape& s, const EdgeSig& g, double tol) {
    TopTools_IndexedMapOfShape em;
    TopExp::MapShapes(s, TopAbs_EDGE, em);
    int best = -1;
    double bestLen = 0;
    for (int i = 1; i <= em.Extent(); ++i) {
      const TopoDS_Edge& e = TopoDS::Edge(em(i));
      if (BRep_Tool::Degenerated(e)) continue;
      BRepAdaptor_Curve c(e);
      double f = c.FirstParameter(), l = c.LastParameter();
      double len = 0;
      if (g.type == 1) {
        if (c.GetType() != GeomAbs_Line) continue;
        gp_Dir d = c.Line().Direction();
        if (gp_Vec(d).Crossed(gp_Vec(g.d)).Magnitude() > 1e-7) continue;
        gp_Pnt a = c.Value(f), b = c.Value(l);
        gp_Vec va(g.p, a);
        if (va.Crossed(gp_Vec(g.d)).Magnitude() > tol) continue;
        double s0 = va.Dot(gp_Vec(g.d)), s1 = gp_Vec(g.p, b).Dot(gp_Vec(g.d));
        if (s1 < s0) std::swap(s0, s1);
        len = std::min(s1, g.t1) - std::max(s0, g.t0);
        if (len <= tol) continue;
      } else if (g.type == 2) {
        if (c.GetType() != GeomAbs_Circle) continue;
        gp_Circ ci = c.Circle();
        if (ci.Location().Distance(g.p) > tol || std::abs(ci.Radius() - g.r) > tol ||
            gp_Vec(ci.Axis().Direction()).Crossed(gp_Vec(g.d)).Magnitude() > 1e-7)
          continue;
        len = (l - f) * ci.Radius();
      } else {
        if (c.Value((f + l) / 2).Distance(g.mid) > tol) continue;
        len = 1;
      }
      if (len > bestLen) bestLen = len, best = i - 1;
    }
    return best;
  }

  // Blend of one edge as a boolean with the swept corner profile: works where
  // OCCT's rolling ball stops, e.g. when the blend runs over the next edge
  // (radius larger than a neighbouring face). Straight edges between planes,
  // circles between coaxial planes / cylinders / cones.
  ShapeP profileBlend(const ShapeP& body, int ei, double v, bool fil, const std::string& tag,
                      const std::string& edgeName, std::string* err) {
    TopTools_IndexedMapOfShape em;
    TopExp::MapShapes(S(body), TopAbs_EDGE, em);
    const TopoDS_Edge& E = TopoDS::Edge(em(ei + 1));
    TopTools_IndexedDataMapOfShapeListOfShape ef;
    TopExp::MapShapesAndAncestors(S(body), TopAbs_EDGE, TopAbs_FACE, ef);
    std::vector<TopoDS_Face> faces;
    for (TopTools_ListIteratorOfListOfShape it(ef.FindFromKey(E)); it.More(); it.Next()) {
      TopoDS_Face f = TopoDS::Face(it.Value());
      bool dup = false;
      for (auto& g : faces) dup |= g.IsSame(f);
      if (!dup) faces.push_back(f);
    }
    if (faces.size() != 2) {
      *err = "ребро должно разделять ровно две грани";
      return nullptr;
    }
    BRepAdaptor_Curve c(E);
    bool line = c.GetType() == GeomAbs_Line, circ = c.GetType() == GeomAbs_Circle;
    for (auto& f : faces) {
      BRepAdaptor_Surface sa(f, false);
      auto t = sa.GetType();
      if (line && t != GeomAbs_Plane) line = false;
      if (circ) {
        gp_Ax1 ax = c.Circle().Axis();
        bool ok = t == GeomAbs_Plane ? sa.Plane().Axis().Direction().IsParallel(ax.Direction(), 1e-7)
                  : t == GeomAbs_Cylinder ? sa.Cylinder().Axis().IsCoaxial(ax, 1e-7, 1e-6)
                  : t == GeomAbs_Cone ? sa.Cone().Axis().IsCoaxial(ax, 1e-7, 1e-6)
                  : false;
        if (!ok) circ = false;
      }
    }
    if (!line && !circ) {
      *err = "для такого ребра запасной способ не подходит";
      return nullptr;
    }
    double f0 = c.FirstParameter(), f1 = c.LastParameter(), tm = (f0 + f1) / 2;
    gp_Pnt P;
    gp_Vec T;
    c.D1(tm, P, T);
    if (T.Magnitude() < 1e-12) {
      *err = "вырожденное ребро";
      return nullptr;
    }
    T.Normalize();
    // Outward normal and the direction into each face, across the edge.
    gp_Vec N[2], D[2];
    double eps = std::max(1e-4, 1e-3 * v);
    for (int k = 0; k < 2; ++k) {
      Handle(Geom_Surface) surf = BRep_Tool::Surface(faces[k]);
      GeomAPI_ProjectPointOnSurf pr(P, surf);
      if (!pr.IsDone() || pr.NbPoints() == 0) {
        *err = "не удалось найти нормаль грани";
        return nullptr;
      }
      double u, w;
      pr.LowerDistanceParameters(u, w);
      BRepAdaptor_Surface sa(faces[k]);
      BRepLProp_SLProps pp(sa, u, w, 1, 1e-9);
      if (!pp.IsNormalDefined()) {
        *err = "не удалось найти нормаль грани";
        return nullptr;
      }
      N[k] = gp_Vec(pp.Normal());
      if (faces[k].Orientation() == TopAbs_REVERSED) N[k].Reverse();
      D[k] = T.Crossed(N[k]);
      D[k].Normalize();
      BRepClass_FaceClassifier cl(faces[k], P.Translated(D[k] * eps), 1e-7);
      if (cl.State() != TopAbs_IN && cl.State() != TopAbs_ON) D[k].Reverse();
      BRepClass_FaceClassifier cl2(faces[k], P.Translated(D[k] * eps), 1e-7);
      if (cl2.State() != TopAbs_IN && cl2.State() != TopAbs_ON) {
        *err = "грань у ребра слишком узкая";
        return nullptr;
      }
    }
    bool convex = D[0].Dot(N[1]) < 0;
    double th = D[0].Angle(D[1]);
    if (th < 1e-3 || th > M_PI - 1e-3) {
      *err = "грани у ребра почти касаются";
      return nullptr;
    }
    // Corner profile in the plane across the edge at P.
    TopoDS_Wire wire;
    if (fil) {
      double t = v / std::tan(th / 2);
      gp_Vec bis = D[0] + D[1];
      bis.Normalize();
      gp_Pnt A1 = P.Translated(D[0] * t), A2 = P.Translated(D[1] * t);
      gp_Pnt C = P.Translated(bis * (v / std::sin(th / 2)));
      gp_Pnt M = C.Translated(bis * -v);
      Handle(Geom_TrimmedCurve) arc = GC_MakeArcOfCircle(A1, M, A2).Value();
      wire = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(P, A1).Edge(), BRepBuilderAPI_MakeEdge(arc).Edge(),
                                     BRepBuilderAPI_MakeEdge(A2, P).Edge())
                 .Wire();
    } else {
      gp_Pnt A1 = P.Translated(D[0] * v), A2 = P.Translated(D[1] * v);
      wire = BRepBuilderAPI_MakeWire(BRepBuilderAPI_MakeEdge(P, A1).Edge(), BRepBuilderAPI_MakeEdge(A1, A2).Edge(),
                                     BRepBuilderAPI_MakeEdge(A2, P).Edge())
                 .Wire();
    }
    BRepBuilderAPI_MakeFace mf(wire, true);
    if (!mf.IsDone()) {
      *err = "не удалось построить профиль";
      return nullptr;
    }
    TopoDS_Shape tool;
    if (line) {
      gp_Pnt a = c.Value(f0), b = c.Value(f1);
      gp_Vec along(a, b);
      gp_Trsf mv;
      mv.SetTranslation(gp_Vec(P, a));
      TopoDS_Shape prof = mf.Face().Moved(TopLoc_Location(mv));
      tool = BRepPrimAPI_MakePrism(prof, along).Shape();
    } else {
      gp_Ax1 ax = c.Circle().Axis();
      bool closed = BRep_Tool::IsClosed(E) || std::abs(f1 - f0 - 2 * M_PI) < 1e-9;
      if (closed) {
        tool = BRepPrimAPI_MakeRevol(mf.Face(), ax, 2 * M_PI).Shape();
      } else {
        // The circle's parameter is its angle: start the sweep at the edge start.
        gp_Trsf rot;
        rot.SetRotation(ax, f0 - tm);
        TopoDS_Shape prof = mf.Face().Moved(TopLoc_Location(rot));
        tool = BRepPrimAPI_MakeRevol(prof, ax, f1 - f0).Shape();
      }
    }
    std::unique_ptr<BRepAlgoAPI_BooleanOperation> bop;
    if (convex) bop = std::make_unique<BRepAlgoAPI_Cut>(S(body), tool);
    else bop = std::make_unique<BRepAlgoAPI_Fuse>(S(body), tool);
    if (!bop->IsDone() || !solidOk(bop->Shape())) {
      *err = "булева операция не удалась";
      return nullptr;
    }
    NameMap nm(bop->Shape());
    nm.carry(body, *bop);
    // Faces of the tool that ended up in the result are the blend.
    std::string bn = tag + ".r:" + edgeName;
    for (TopExp_Explorer fx(tool, TopAbs_FACE); fx.More(); fx.Next()) {
      const TopTools_ListOfShape& mods = bop->Modified(fx.Current());
      if (!mods.IsEmpty())
        for (TopTools_ListIteratorOfListOfShape it(mods); it.More(); it.Next()) nm.set(it.Value(), bn);
      else if (!bop->IsDeleted(fx.Current()))
        nm.set(fx.Current(), bn);
    }
    ShapeP r = unifyNamed(bop->Shape(), nm, tag + ".v");
    if (!solidOk(S(r))) {
      *err = "результат некорректен";
      return nullptr;
    }
    return r;
  }

  // OCCT sometimes calls a shape with a piece torn out or grown on it a success.
  // A blend changes the volume by about section x length and never leaves the box of the body.
  template <class Mk>
  static bool blendSane(const ShapeP& body, Mk& mk, double v, bool fil) {
    Bnd_Box b0, b1;
    BRepBndLib::AddOptimal(S(body), b0, false, false);
    BRepBndLib::AddOptimal(mk.Shape(), b1, false, false);
    b0.Enlarge(1e-3 + 0.05 * v);
    double lo[3], hi[3], l[3], h[3];
    b0.Get(lo[0], lo[1], lo[2], hi[0], hi[1], hi[2]);
    b1.Get(l[0], l[1], l[2], h[0], h[1], h[2]);
    for (int k = 0; k < 3; ++k)
      if (l[k] < lo[k] || h[k] > hi[k]) return false;
    TopTools_IndexedDataMapOfShapeListOfShape ef;
    TopExp::MapShapesAndAncestors(S(body), TopAbs_EDGE, TopAbs_FACE, ef);
    double most = 0;
    for (int c = 1; c <= mk.NbContours(); ++c) {
      most += 4 * v * v * v;
      for (int i = 1; i <= mk.NbEdges(c); ++i) {
        const TopoDS_Edge& e = mk.Edge(c, i);
        auto fs = rbFacesOf(ef, e);
        double bend = fs.size() == 2 ? rbEdgeBend(e, fs[0], fs[1]) : M_PI / 2;
        double half = std::max(0.05, (M_PI - std::min(bend, M_PI)) / 2);  // half of the angle between the faces
        GProp_GProps g;
        BRepGProp::LinearProperties(e, g);
        most += 1.5 * g.Mass() * v * v * (fil ? std::max(0.0, 1 / std::tan(half) - (M_PI / 2 - half)) : 0.5);
      }
    }
    GProp_GProps g0, g1;
    BRepGProp::VolumeProperties(S(body), g0);
    BRepGProp::VolumeProperties(mk.Shape(), g1);
    return std::abs(g1.Mass() - g0.Mass()) <= most + 1e-5 * std::abs(g0.Mass());
  }

  // mk.Build(); false if OCCT read through a null pointer on the way (it does so where
  // a blend ends at a vertex it can't sort out, ChFi3d_Builder::PerformIntersectionAtEnd).
  // Only on Windows; elsewhere such a fault still ends the process. mk stays
  // destructible, its result must not be used.
  template <class Mk>
  static bool buildGuarded(Mk& mk) {
#if defined(_MSC_VER)
    return callGuarded([](void* p) { static_cast<Mk*>(p)->Build(); }, &mk);
#else
    mk.Build();
    return true;
#endif
  }
#if defined(_MSC_VER)
  // Apart from the template: a function with __try can't hold objects with destructors.
  // Anything but a null access (C++ exceptions, wild pointers) is passed on.
  static bool callGuarded(void (*fn)(void*), void* arg) {
    __try {
      fn(arg);
      return true;
    } __except (nullAccess(GetExceptionInformation()) ? EXCEPTION_EXECUTE_HANDLER : EXCEPTION_CONTINUE_SEARCH) {
      return false;
    }
  }
  static bool nullAccess(const EXCEPTION_POINTERS* x) {
    const EXCEPTION_RECORD* r = x->ExceptionRecord;
    return r->ExceptionCode == EXCEPTION_ACCESS_VIOLATION && r->NumberParameters >= 2 &&
           r->ExceptionInformation[1] < 0x10000;  // the first 64 KB are never mapped
  }
#endif

  // One OCCT blend over `edges` of `body`; null if OCCT gives up or the result is broken.
  ShapeP occtBlend(const ShapeP& body, const std::vector<int>& edges, double v, bool fil, const std::string& tag,
                   const std::vector<std::string>* names) {
    try {
      TopTools_IndexedMapOfShape map;
      TopExp::MapShapes(S(body), TopAbs_EDGE, map);
      double tol = std::max(0.1 * v, toleranceLimit(vertexTolerance(S(body))));
      if (fil) {
        BRepFilletAPI_MakeFillet mf(S(body));
        for (int e : edges) mf.Add(v, TopoDS::Edge(map(e + 1)));
        if (!buildGuarded(mf)) return nullptr;
        if (!mf.IsDone() || !solidOk(mf.Shape()) || vertexTolerance(mf.Shape()) > tol ||
            !blendSane(body, mf, v, true))
          return nullptr;
        std::vector<TopoDS_Edge> es;
        for (int e : edges) es.push_back(TopoDS::Edge(map(e + 1)));
        if (!RollingBlend::present(S(body), es, v, mf.Shape())) return nullptr;
        return blendNamed(body, mf, edges, tag, names);
      }
      BRepFilletAPI_MakeChamfer mc(S(body));
      for (int e : edges) mc.Add(v, TopoDS::Edge(map(e + 1)));
      if (!buildGuarded(mc)) return nullptr;
      if (!mc.IsDone() || !solidOk(mc.Shape()) || vertexTolerance(mc.Shape()) > tol ||
          !blendSane(body, mc, v, false))
        return nullptr;
      return blendNamed(body, mc, edges, tag, names);
    } catch (const Standard_Failure&) {
      return nullptr;
    }
  }

  // Fillet by a rolling ball (rolling_blend_occt.inl), one chain of edges after another.
  ShapeP rollingFillet(const ShapeP& given, const std::vector<int>& edges, double v, const std::string& tag,
                       std::string* err) {
    // On a copy (same order of faces and edges): the steps below may touch the
    // tolerances and curves of the body, which also lives in the cache.
    ShapeP body = make(BRepBuilderAPI_Copy(S(given)).Shape(), O(given).faceNames);
    struct Item {
      EdgeSig sig;
      TopoDS_Edge edge;
    };
    auto en = edgeNames(body);
    TopTools_IndexedMapOfShape map;
    TopExp::MapShapes(S(body), TopAbs_EDGE, map);
    double diag = 1;
    {
      Bnd_Box bb;
      BRepBndLib::Add(S(body), bb);
      if (!bb.IsVoid()) diag = std::sqrt(bb.SquareExtent());
    }
    double tol = std::max(1e-6, 1e-7 * diag);
    std::vector<Item> items;
    std::vector<TopoDS_Edge> es;
    for (int e : edges) {
      Item it;
      it.edge = TopoDS::Edge(map(e + 1));
      it.sig = edgeSig(it.edge);
      it.sig.name = en[e];
      items.push_back(it);
      es.push_back(it.edge);
    }
    ShapeP cur = body;
    for (auto& chain : RollingBlend(S(body), v).chains(es)) {
      std::vector<TopoDS_Edge> now;
      std::vector<std::string> names;
      TopTools_IndexedMapOfShape cm;
      TopExp::MapShapes(S(cur), TopAbs_EDGE, cm);
      for (int i : chain) {
        // An earlier blend may have changed the edge or taken it away.
        int k = cm.FindIndex(items[i].edge);
        if (k == 0) k = findEdge(S(cur), items[i].sig, tol) + 1;
        if (k == 0) continue;
        bool twice = false;
        for (auto& x : now) twice |= x.IsSame(cm(k));
        if (twice) continue;
        now.push_back(TopoDS::Edge(cm(k)));
        names.push_back(items[i].sig.name);
      }
      if (now.empty()) continue;
      RollingBlend rb(S(cur), v);
      RbResult res;
      std::string why;
      if (!rb.run(now, res, &why)) {
        *err = "Скругление не удалось у ребра " + names[0] + ": " + why + ". Уменьшите радиус";
        return nullptr;
      }
      NameMap nm(res.bop->Shape());
      nm.carry(cur, *res.bop);
      for (auto& [f, i] : res.arcs) {
        const std::string n = tag + ".r:" + names[i];
        const TopTools_ListOfShape& mods = res.bop->Modified(f);
        for (TopTools_ListIteratorOfListOfShape it(mods); it.More(); it.Next()) nm.set(it.Value(), n);
        if (mods.IsEmpty() && !res.bop->IsDeleted(f)) nm.set(f, n);
      }
      // Merging faces after a blend may break one of them: then leave them as they
      // are. Round faces next to a blend also hang UnifySameDomain in a loop the
      // guard does not cover (RelocatePCurvesToNewUorigin).
      double m0 = res.volume, m1 = 0;
      ShapeP merged = unifyNamed(res.bop->Shape(), nm, tag + ".v", true);
      bool fine = solidOk(S(merged)) && rbMeshVolume(S(merged), 2e-3 * v, &m1) &&
                  std::abs(m1 - m0) < 1e-3 * std::abs(m0);
      cur = fine ? merged : make(res.bop->Shape(), nm.done(tag + ".v"));
    }
    return cur;
  }

  // Fillet / chamfer that keeps going: all edges at once; if OCCT can't, edge
  // by edge; an edge OCCT can't blend is cut (or filled) with the swept corner
  // profile, which runs over neighbouring edges instead of stopping at them.
  // A fillet that fails there too is rolled as a ball along whole chains of edges.
  // Edges go on along their only continuation (RollingBlend::continuations), so one
  // piece of a cut edge is enough; if that can't be built, just the chosen ones.
  ShapeP blendRobust(const ShapeP& body, const std::vector<int>& edges, double v, bool fil, const std::string& tag,
                     std::string* err) {
    TopTools_IndexedMapOfShape map;
    TopExp::MapShapes(S(body), TopAbs_EDGE, map);
    for (int e : edges)
      if (e < 0 || e >= map.Extent()) {
        *err = fil ? "Ребро для скругления не найдено" : "Ребро для фаски не найдено";
        return nullptr;
      }
    std::vector<int> all = edges;
    try {
      std::vector<TopoDS_Edge> es;
      for (int e : edges) es.push_back(TopoDS::Edge(map(e + 1)));
      for (auto& e : RollingBlend(S(body), v).continuations(es)) all.push_back(map.FindIndex(e) - 1);
    } catch (const Standard_Failure&) {
      all = edges;
    }
    if (auto r = blendEdges(body, all, v, fil, tag, err)) return r;
    if (all.size() == edges.size()) return nullptr;
    std::string why;
    auto r = blendEdges(body, edges, v, fil, tag, &why);
    if (r) err->clear();
    return r;
  }

  // blendRobust for exactly these edges.
  ShapeP blendEdges(const ShapeP& body, const std::vector<int>& edges, double v, bool fil, const std::string& tag,
                    std::string* err) {
    TopTools_IndexedMapOfShape map;
    TopExp::MapShapes(S(body), TopAbs_EDGE, map);
    // Near-tangent corners make OCCT fail for one exact size and work a hair
    // beside it (up to 0.1%, far below any manufacturing accuracy).
    static constexpr double kNudge[] = {1, 1 - 1e-4, 1 + 1e-4, 1 - 1e-3, 1 + 1e-3};
    for (double k : kNudge)
      if (auto r = occtBlend(body, edges, v * k, fil, tag, nullptr)) return r;
    auto en = edgeNames(body);
    double diag = 1;
    {
      Bnd_Box bb;
      BRepBndLib::Add(S(body), bb);
      if (!bb.IsVoid()) diag = std::sqrt(bb.SquareExtent());
    }
    double tol = std::max(1e-6, 1e-7 * diag);
    std::vector<EdgeSig> sigs;
    for (int e : edges) {
      EdgeSig g = edgeSig(TopoDS::Edge(map(e + 1)));
      g.name = en[e];
      sigs.push_back(g);
    }
    // Longest edges first: their blends are the ones others run into.
    std::sort(sigs.begin(), sigs.end(), [](const EdgeSig& a, const EdgeSig& b) {
      return (a.t1 - a.t0) + a.r > (b.t1 - b.t0) + b.r;
    });
    ShapeP cur = body;
    for (auto& g : sigs) {
      int ei = findEdge(S(cur), g, tol);
      if (ei < 0) continue;  // swallowed by an earlier blend
      std::vector<std::string> nm{g.name};
      ShapeP one;
      for (double k : kNudge)
        if ((one = occtBlend(cur, {ei}, v * k, fil, tag, &nm))) break;
      if (one) {
        cur = one;
        continue;
      }
      std::string why;
      ShapeP r;
      try {
        r = profileBlend(cur, ei, v, fil, tag, g.name, &why);
      } catch (const Standard_Failure& e) {
        why = what(e);
      }
      if (!r && fil)
        if (auto rolled = rollingFillet(body, edges, v, tag, err)) return rolled;
      if (!r) {
        if (fil && !err->empty()) return nullptr;
        *err = std::string(fil ? "Скругление не удалось" : "Фаска не удалась") + " у ребра " + g.name + ": " + why +
               (fil ? ". Уменьшите радиус" : ". Уменьшите размер");
        return nullptr;
      }
      cur = r;
    }
    return cur;
  }

  ShapeP fillet(const ShapeP& body, const std::vector<int>& edges, double r, const std::string& tag,
                std::string* err) override {
    try {
      return blendRobust(body, edges, r, true, tag, err);
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  ShapeP chamfer(const ShapeP& body, const std::vector<int>& edges, double d, const std::string& tag,
                 std::string* err) override {
    try {
      return blendRobust(body, edges, d, false, tag, err);
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  ShapeP transform(const ShapeP& s, const double m[16], std::string* err) override {
    try {
      gp_Trsf t;
      t.SetValues(m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8], m[9], m[10], m[11]);
      // Moving by a location keeps faces and their MapShapes order, so names carry over as-is.
      return make(S(s).Moved(TopLoc_Location(t)), O(s).faceNames);
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  std::vector<ShapeP> split(const ShapeP& body, const ShapeP& tool, const Frame* plane, const std::string& tag,
                            std::string* err) override {
    try {
      TopoDS_Shape toolShape;
      gp_Pnt po;
      gp_Dir pn(0, 0, 1);
      if (plane) {
        Bnd_Box b;
        BRepBndLib::Add(S(body), b);
        po = gp_Pnt(plane->o[0], plane->o[1], plane->o[2]);
        pn = gp_Dir(plane->n[0], plane->n[1], plane->n[2]);
        double L = std::sqrt(b.SquareExtent()) + po.Distance(gp_Pnt(0, 0, 0)) + 10;
        toolShape = BRepBuilderAPI_MakeFace(gp_Pln(po, pn), -2 * L, 2 * L, -2 * L, 2 * L).Face();
      } else {
        toolShape = S(tool);
      }
      BRepAlgoAPI_Splitter sp;
      TopTools_ListOfShape args, tools;
      args.Append(S(body));
      tools.Append(toolShape);
      sp.SetArguments(args);
      sp.SetTools(tools);
      sp.Build();
      if (!sp.IsDone()) {
        *err = "Разделение не удалось";
        return {};
      }
      NameMap nm(sp.Shape());
      nm.carry(body, sp);
      std::vector<std::string> all = nm.done(tag + ".split");
      TopTools_IndexedMapOfShape rf;
      TopExp::MapShapes(sp.Shape(), TopAbs_FACE, rf);
      struct Piece {
        TopoDS_Shape s;
        double key[4];
      };
      std::vector<Piece> pieces;
      for (TopExp_Explorer ex(sp.Shape(), TopAbs_SOLID); ex.More(); ex.Next()) {
        GProp_GProps g;
        BRepGProp::VolumeProperties(ex.Current(), g);
        gp_Pnt c = g.CentreOfMass();
        double side = plane ? gp_Vec(po, c).Dot(gp_Vec(pn)) : 0;
        pieces.push_back({ex.Current(), {plane ? (side < 0 ? 0.0 : 1.0) : 0.0, c.X(), c.Y(), c.Z()}});
      }
      if (pieces.size() < 2) {
        *err = "Тело не пересекается с инструментом";
        return {};
      }
      std::sort(pieces.begin(), pieces.end(), [](const Piece& a, const Piece& b) {
        for (int k = 0; k < 4; ++k)
          if (std::abs(a.key[k] - b.key[k]) > 1e-7) return a.key[k] < b.key[k];
        return false;
      });
      std::vector<ShapeP> out;
      for (auto& pc : pieces) {
        TopTools_IndexedMapOfShape m;
        TopExp::MapShapes(pc.s, TopAbs_FACE, m);
        std::vector<std::string> names(m.Extent());
        for (int i = 1; i <= m.Extent(); ++i) {
          int j = rf.FindIndex(m(i));
          names[i - 1] = j > 0 ? NameMap::baseName(all[j - 1]) : tag + ".split";
        }
        uniquify(m, names);
        out.push_back(make(pc.s, names));
      }
      return out;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return {};
    }
  }

  ShapeP mirror(const ShapeP& s, const Frame& f, std::string* err) override {
    try {
      gp_Trsf t;
      t.SetMirror(gp_Ax2(gp_Pnt(f.o[0], f.o[1], f.o[2]), gp_Dir(f.n[0], f.n[1], f.n[2])));
      BRepBuilderAPI_Transform tr(S(s), t, Standard_True);
      if (!tr.IsDone()) {
        *err = "Зеркальное отражение не удалось";
        return nullptr;
      }
      NameMap nm(tr.Shape());
      nm.carry(s, tr);
      return make(tr.Shape(), nm.done("x"));
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return nullptr;
    }
  }

  bool writeBrep(const std::vector<ShapeP>& shapes, std::string* out) override {
    try {
      BRep_Builder bb;
      TopoDS_Compound c;
      bb.MakeCompound(c);
      for (auto& s : shapes) bb.Add(c, S(s));
      // Binary, without triangulations (display meshes are stored apart):
      // a fraction of the size of text BRep and several times faster.
      std::ostringstream os(std::ios::out | std::ios::binary);
      BinTools::Write(c, os, Standard_False, Standard_False, BinTools_FormatVersion_CURRENT);
      *out = os.str();
      return true;
    } catch (...) {
      return false;
    }
  }

  bool readBrep(const std::string& in, const std::vector<std::vector<std::string>>& names,
                std::vector<ShapeP>* out) override {
    const std::string head = in.substr(0, 256);
    if (head.find("CASCADE Topology") == std::string::npos) return false;
    const bool binary = head.find("Open CASCADE Topology") != std::string::npos;
    try {
      std::istringstream is(in, std::ios::in | std::ios::binary);
      TopoDS_Shape c;
      if (binary) {
        BinTools::Read(c, is);
      } else {
        BRep_Builder bb;
        BRepTools::Read(c, is, bb);
      }
      if (c.IsNull()) return false;
      out->clear();
      size_t i = 0;
      for (TopoDS_Iterator it(c); it.More(); it.Next(), ++i) {
        TopTools_IndexedMapOfShape m;
        TopExp::MapShapes(it.Value(), TopAbs_FACE, m);
        if (i >= names.size() || (int)names[i].size() != m.Extent()) return false;
        out->push_back(make(it.Value(), names[i]));
      }
      return out->size() == names.size();
    } catch (...) {
      return false;
    }
  }

  std::vector<std::string> faceNames(const ShapeP& s) override { return O(s).faceNames; }

  std::vector<std::string> edgeNames(const ShapeP& s) override {
    TopTools_IndexedMapOfShape faces, edges;
    TopExp::MapShapes(S(s), TopAbs_FACE, faces);
    TopExp::MapShapes(S(s), TopAbs_EDGE, edges);
    TopTools_IndexedDataMapOfShapeListOfShape anc;
    TopExp::MapShapesAndAncestors(S(s), TopAbs_EDGE, TopAbs_FACE, anc);
    const auto& fn = O(s).faceNames;
    std::vector<std::string> names(edges.Extent());
    for (int i = 1; i <= edges.Extent(); ++i) {
      std::set<std::string> adj;
      if (anc.Contains(edges(i)))
        for (TopTools_ListIteratorOfListOfShape it(anc.FindFromKey(edges(i))); it.More(); it.Next()) {
          int fi = faces.FindIndex(it.Value());
          if (fi > 0 && fi - 1 < (int)fn.size()) adj.insert(fn[fi - 1]);
        }
      std::string n;
      for (auto& a : adj) n += (n.empty() ? "" : "&") + a;
      names[i - 1] = n.empty() ? "e" : n;
    }
    uniquify(edges, names);
    return names;
  }

  bool isEmpty(const ShapeP& s) override {
    if (!s || S(s).IsNull()) return true;
    TopExp_Explorer ex(S(s), TopAbs_FACE);
    return !ex.More();
  }

  void bbox(const ShapeP& s, double out[6]) override {
    Bnd_Box b;
    BRepBndLib::AddOptimal(S(s), b, false, false);
    if (b.IsVoid()) {
      for (int k = 0; k < 6; ++k) out[k] = 0;
      return;
    }
    b.Get(out[0], out[1], out[2], out[3], out[4], out[5]);
  }

  bool bboxOverlap(const ShapeP& a, const ShapeP& b) override {
    Bnd_Box ba, bb;
    BRepBndLib::Add(S(a), ba);
    BRepBndLib::Add(S(b), bb);
    return !ba.IsOut(bb);
  }

  int faceCount(const ShapeP& s) override {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(S(s), TopAbs_FACE, m);
    return m.Extent();
  }
  int edgeCount(const ShapeP& s) override {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(S(s), TopAbs_EDGE, m);
    return m.Extent();
  }

  // Asked face by face for the whole body: the list of its faces is kept.
  ShapeP infoShape_;
  TopTools_IndexedMapOfShape infoFaces_;
  bool faceInfo(const ShapeP& s, int idx, FaceInfo* out) override {
    TopTools_IndexedMapOfShape& m = infoFaces_;
    if (infoShape_ != s) {
      m.Clear();
      TopExp::MapShapes(S(s), TopAbs_FACE, m);
      infoShape_ = s;
    }
    if (idx < 0 || idx >= m.Extent()) return false;
    TopoDS_Face f = TopoDS::Face(m(idx + 1));
    BRepAdaptor_Surface su(f);
    switch (su.GetType()) {
      case GeomAbs_Plane: out->type = "plane"; break;
      case GeomAbs_Cylinder: out->type = "cylinder"; break;
      case GeomAbs_Cone: out->type = "cone"; break;
      case GeomAbs_Sphere: out->type = "sphere"; break;
      case GeomAbs_Torus: out->type = "torus"; break;
      case GeomAbs_BSplineSurface: out->type = "bspline"; break;
      default: out->type = "other"; break;
    }
    GProp_GProps g;
    BRepGProp::SurfaceProperties(f, g);
    out->area = g.Mass();
    gp_Pnt c = g.CentreOfMass();
    out->origin[0] = c.X();
    out->origin[1] = c.Y();
    out->origin[2] = c.Z();
    out->planar = su.GetType() == GeomAbs_Plane;
    if (out->planar) {
      gp_Dir n = su.Plane().Axis().Direction();
      if (f.Orientation() == TopAbs_REVERSED) n.Reverse();
      out->normal[0] = n.X();
      out->normal[1] = n.Y();
      out->normal[2] = n.Z();
    }
    return true;
  }

  bool facePlane(const ShapeP& s, int idx, Frame* out) override {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(S(s), TopAbs_FACE, m);
    if (idx < 0 || idx >= m.Extent()) return false;
    TopoDS_Face f = TopoDS::Face(m(idx + 1));
    BRepAdaptor_Surface su(f);
    if (su.GetType() != GeomAbs_Plane) return false;
    gp_Pln p = su.Plane();
    gp_Dir n = p.Axis().Direction();
    gp_Dir x = p.XAxis().Direction();
    if (f.Orientation() == TopAbs_REVERSED) {
      n.Reverse();
      x.Reverse();
    }
    gp_Dir y = n.Crossed(x);
    gp_Pnt loc = p.Location();
    // origin = projection of the world origin onto the plane
    gp_Vec lo(loc.XYZ());
    double dist = lo.Dot(gp_Vec(n));
    gp_Pnt o(n.X() * dist, n.Y() * dist, n.Z() * dist);
    double vals[4][3] = {{o.X(), o.Y(), o.Z()}, {x.X(), x.Y(), x.Z()}, {y.X(), y.Y(), y.Z()}, {n.X(), n.Y(), n.Z()}};
    for (int k = 0; k < 3; ++k) {
      out->o[k] = vals[0][k];
      out->x[k] = vals[1][k];
      out->y[k] = vals[2][k];
      out->n[k] = vals[3][k];
    }
    return true;
  }

  TopoDS_Shape nth(const ShapeP& s, TopAbs_ShapeEnum t, int idx) {
    TopTools_IndexedMapOfShape m;
    TopExp::MapShapes(S(s), t, m);
    if (idx < 0 || idx >= m.Extent()) return TopoDS_Shape();
    return m(idx + 1);
  }

  bool distance(const ShapeP& a, char ka, int ia, const ShapeP& b, char kb, int ib, double* out) override {
    try {
      auto part = [&](const ShapeP& s, char k, int i) {
        return k == 'b' ? S(s) : nth(s, k == 'f' ? TopAbs_FACE : k == 'e' ? TopAbs_EDGE : TopAbs_VERTEX, i);
      };
      const TopoDS_Shape x = part(a, ka, ia), y = part(b, kb, ib);
      if (x.IsNull() || y.IsNull()) return false;
      // Flat face / straight edge / point as a plane, a line or a point.
      struct Simple {
        char t = 0;
        gp_Pnt p;
        gp_Dir d;
      };
      auto simple = [&](const ShapeP& s, char k, int i, const TopoDS_Shape& f) {
        Simple r;
        if (k == 'v') r.t = 'v', r.p = BRep_Tool::Pnt(TopoDS::Vertex(f));
        if (k == 'f') {
          BRepAdaptor_Surface sf(TopoDS::Face(f));
          if (sf.GetType() == GeomAbs_Plane) r.t = 'f', r.p = sf.Plane().Location(), r.d = sf.Plane().Axis().Direction();
        }
        double o[3], d[3];
        if (k == 'e' && edgeLine(s, i, o, d)) r.t = 'e', r.p = gp_Pnt(o[0], o[1], o[2]), r.d = gp_Dir(d[0], d[1], d[2]);
        return r;
      };
      Simple p = simple(a, ka, ia, x), q = simple(b, kb, ib, y);
      if (q.t == 'f') std::swap(p, q);
      const double tol = 1e-6;
      if (p.t == 'f' && q.t && (q.t == 'v' || (q.t == 'f' ? p.d.IsParallel(q.d, tol) : p.d.IsNormal(q.d, tol)))) {
        *out = std::fabs(gp_Vec(p.p, q.p).Dot(gp_Vec(p.d)));
        return true;
      }
      if (q.t == 'e') std::swap(p, q);
      if (p.t == 'e' && (q.t == 'v' || (q.t == 'e' && p.d.IsParallel(q.d, tol)))) {
        *out = gp_Lin(p.p, p.d).Distance(q.p);
        return true;
      }
      BRepExtrema_DistShapeShape ds(x, y);
      if (!ds.IsDone() || ds.NbSolution() < 1) return false;
      *out = ds.Value();
      return true;
    } catch (const Standard_Failure&) {
      return false;
    }
  }

  bool edgeLine(const ShapeP& s, int idx, double o[3], double d[3]) override {
    TopoDS_Shape e = nth(s, TopAbs_EDGE, idx);
    if (e.IsNull() || BRep_Tool::Degenerated(TopoDS::Edge(e))) return false;
    BRepAdaptor_Curve c(TopoDS::Edge(e));
    if (c.GetType() != GeomAbs_Line) return false;
    gp_Pnt a = c.Value(c.FirstParameter()), b = c.Value(c.LastParameter());
    gp_Vec v(a, b);
    if (v.Magnitude() < 1e-12) return false;
    v.Normalize();
    o[0] = a.X(), o[1] = a.Y(), o[2] = a.Z();
    d[0] = v.X(), d[1] = v.Y(), d[2] = v.Z();
    return true;
  }

  bool edgeCircle(const ShapeP& s, int idx, double ctr[3], double n[3], double* r) override {
    TopoDS_Shape e = nth(s, TopAbs_EDGE, idx);
    if (e.IsNull()) return false;
    BRepAdaptor_Curve c(TopoDS::Edge(e));
    if (c.GetType() != GeomAbs_Circle) return false;
    gp_Circ ci = c.Circle();
    gp_Pnt p = ci.Location();
    gp_Dir a = ci.Axis().Direction();
    ctr[0] = p.X(), ctr[1] = p.Y(), ctr[2] = p.Z();
    n[0] = a.X(), n[1] = a.Y(), n[2] = a.Z();
    *r = ci.Radius();
    return true;
  }

  bool edgeSample(const ShapeP& s, int idx, double a[3], double m[3], double b[3], bool* closed) override {
    TopoDS_Shape e = nth(s, TopAbs_EDGE, idx);
    if (e.IsNull() || BRep_Tool::Degenerated(TopoDS::Edge(e))) return false;
    BRepAdaptor_Curve c(TopoDS::Edge(e));
    double t0 = c.FirstParameter(), t1 = c.LastParameter();
    if (e.Orientation() == TopAbs_REVERSED) std::swap(t0, t1);
    gp_Pnt pa = c.Value(t0), pm = c.Value((t0 + t1) / 2), pb = c.Value(t1);
    for (int k = 0; k < 3; ++k) a[k] = pa.Coord(k + 1), m[k] = pm.Coord(k + 1), b[k] = pb.Coord(k + 1);
    *closed = pa.Distance(pb) < 1e-7;
    return true;
  }

  bool faceAxis(const ShapeP& s, int idx, double o[3], double d[3]) override {
    TopoDS_Shape f = nth(s, TopAbs_FACE, idx);
    if (f.IsNull()) return false;
    BRepAdaptor_Surface su(TopoDS::Face(f));
    gp_Ax1 ax;
    switch (su.GetType()) {
      case GeomAbs_Cylinder: ax = su.Cylinder().Axis(); break;
      case GeomAbs_Cone: ax = su.Cone().Axis(); break;
      case GeomAbs_Torus: ax = su.Torus().Axis(); break;
      case GeomAbs_Sphere: ax = su.Sphere().Position().Axis(); break;
      default: return false;
    }
    o[0] = ax.Location().X(), o[1] = ax.Location().Y(), o[2] = ax.Location().Z();
    d[0] = ax.Direction().X(), d[1] = ax.Direction().Y(), d[2] = ax.Direction().Z();
    return true;
  }

  static void discretize(const TopoDS_Edge& e, double defl, const std::function<void(const gp_Pnt&)>& add) {
    BRepAdaptor_Curve c(e);
    GCPnts_TangentialDeflection d(c, 0.1, defl);
    int n = d.NbPoints();
    bool rev = e.Orientation() == TopAbs_REVERSED;
    for (int i = 1; i <= n; ++i) add(d.Value(rev ? n + 1 - i : i));
  }

  bool sketchRefs(const ShapeP& sh, const Frame& f, double defl, std::vector<std::vector<double>>* edges,
                  std::vector<std::vector<double>>* section, std::string* err) override {
    try {
      auto uv = [&](const gp_Pnt& p, std::vector<double>& v) {
        double d[3] = {p.X() - f.o[0], p.Y() - f.o[1], p.Z() - f.o[2]};
        double u = d[0] * f.x[0] + d[1] * f.x[1] + d[2] * f.x[2];
        double w = d[0] * f.y[0] + d[1] * f.y[1] + d[2] * f.y[2];
        size_t k = v.size();
        if (k >= 2 && std::abs(v[k - 2] - u) < 1e-9 && std::abs(v[k - 1] - w) < 1e-9) return;
        v.push_back(u);
        v.push_back(w);
      };
      TopTools_IndexedMapOfShape em;
      TopExp::MapShapes(S(sh), TopAbs_EDGE, em);
      edges->assign(em.Extent(), {});
      for (int i = 1; i <= em.Extent(); ++i) {
        TopoDS_Edge e = TopoDS::Edge(em(i));
        if (BRep_Tool::Degenerated(e)) continue;
        std::vector<double> poly;
        discretize(e, defl, [&](const gp_Pnt& p) { uv(p, poly); });
        if (poly.size() >= 4) (*edges)[i - 1] = std::move(poly);
      }
      gp_Pln pl(gp_Pnt(f.o[0], f.o[1], f.o[2]), gp_Dir(f.n[0], f.n[1], f.n[2]));
      BRepAlgoAPI_Section sec(S(sh), pl, Standard_False);
      sec.Approximation(Standard_True);
      sec.Build();
      if (sec.IsDone()) {
        for (TopExp_Explorer ex(sec.Shape(), TopAbs_EDGE); ex.More(); ex.Next()) {
          std::vector<double> poly;
          discretize(TopoDS::Edge(ex.Current()), defl, [&](const gp_Pnt& p) { uv(p, poly); });
          if (poly.size() >= 4) section->push_back(std::move(poly));
        }
      }
      return true;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return false;
    }
  }

  bool project(const std::vector<ShapeP>& shapes, const ViewParams& vp, ViewResult* out,
               const std::function<bool()>& cancelled, std::string* err) override {
    try {
      gp_Dir N(vp.toViewer[0], vp.toViewer[1], vp.toViewer[2]);
      gp_Vec xr(vp.right[0], vp.right[1], vp.right[2]);
      xr -= gp_Vec(N) * xr.Dot(gp_Vec(N));
      if (xr.Magnitude() < 1e-9) {
        *err = "Направление «вправо» параллельно направлению взгляда";
        return false;
      }
      gp_Ax2 ax(gp_Pnt(0, 0, 0), N, gp_Dir(xr));
      gp_Dir X = ax.XDirection(), Y = ax.YDirection();
      auto uv = [&](const gp_Pnt& p, std::vector<double>& v) {
        double u = p.X() * X.X() + p.Y() * X.Y() + p.Z() * X.Z();
        double w = p.X() * Y.X() + p.Y() * Y.Y() + p.Z() * Y.Z();
        size_t k = v.size();
        if (k >= 2 && std::abs(v[k - 2] - u) < 1e-9 && std::abs(v[k - 1] - w) < 1e-9) return;
        v.push_back(u);
        v.push_back(w);
      };
      std::vector<TopoDS_Shape> input;
      for (auto& sp : shapes) input.push_back(S(sp));
      if (vp.section) {
        Bnd_Box b;
        for (auto& sh : input) BRepBndLib::Add(sh, b);
        if (b.IsVoid()) {
          *err = "Нет тел";
          return false;
        }
        gp_Pnt so(vp.secOrigin[0], vp.secOrigin[1], vp.secOrigin[2]);
        gp_Dir sn(vp.secNormal[0], vp.secNormal[1], vp.secNormal[2]);
        double L = std::sqrt(b.SquareExtent()) + so.Distance(gp_Pnt(0, 0, 0)) + 10;
        gp_Ax2 pa(so, sn);
        gp_Vec dx(pa.XDirection()), dy(pa.YDirection()), dn(sn);
        gp_Pnt corner = so.Translated(-L * dx - L * dy - L * dn);
        TopoDS_Shape box = BRepPrimAPI_MakeBox(gp_Ax2(corner, sn, pa.XDirection()), 2 * L, 2 * L, L).Shape();
        std::vector<TopoDS_Shape> cut;
        for (auto& sh : input) {
          if (cancelled && cancelled()) return false;
          BRepAlgoAPI_Common c(sh, box);
          if (!c.IsDone()) {
            *err = "Разрез не удался";
            return false;
          }
          TopoDS_Shape r = unify(c.Shape());
          cut.push_back(r);
          for (TopExp_Explorer fx(r, TopAbs_FACE); fx.More(); fx.Next()) {
            TopoDS_Face f = TopoDS::Face(fx.Current());
            BRepAdaptor_Surface su(f);
            if (su.GetType() != GeomAbs_Plane) continue;
            gp_Pln pl = su.Plane();
            if (std::abs(std::abs(pl.Axis().Direction().Dot(sn)) - 1) > 1e-7 || pl.Distance(so) > 1e-6) continue;
            ViewRegion reg;
            TopoDS_Wire outerW = BRepTools::OuterWire(f);
            for (TopExp_Explorer wx(f, TopAbs_WIRE); wx.More(); wx.Next()) {
              TopoDS_Wire w = TopoDS::Wire(wx.Current());
              std::vector<double> poly;
              for (BRepTools_WireExplorer we(w, f); we.More(); we.Next())
                discretize(we.Current(), vp.deflection, [&](const gp_Pnt& p) { uv(p, poly); });
              if (poly.size() >= 6 && std::abs(poly[0] - poly[poly.size() - 2]) < 1e-9 &&
                  std::abs(poly[1] - poly.back()) < 1e-9)
                poly.resize(poly.size() - 2);  // closed: drop the repeated first point
              if (w.IsSame(outerW)) reg.outer = std::move(poly);
              else reg.holes.push_back(std::move(poly));
            }
            if (!reg.outer.empty()) out->sectionRegions.push_back(std::move(reg));
          }
        }
        input = cut;
      }
      // Centre marks / centre lines of cylindrical faces (holes, bosses).
      {
        std::set<std::array<long long, 4>> seen;
        auto key = [](double a, double b, double c, double d) {
          return std::array<long long, 4>{std::llround(a * 1e3), std::llround(b * 1e3), std::llround(c * 1e3),
                                          std::llround(d * 1e3)};
        };
        for (auto& sh : input)
          for (TopExp_Explorer fx(sh, TopAbs_FACE); fx.More(); fx.Next()) {
            TopoDS_Face f = TopoDS::Face(fx.Current());
            BRepAdaptor_Surface su(f);
            if (su.GetType() != GeomAbs_Cylinder) continue;
            gp_Cylinder cy = su.Cylinder();
            gp_Dir dir = cy.Axis().Direction();
            gp_Pnt loc = cy.Location();
            double u0, u1, v0, v1;
            BRepTools::UVBounds(f, u0, u1, v0, v1);
            std::vector<double> a, b;
            uv(loc.Translated(gp_Vec(dir) * v0), a);
            uv(loc.Translated(gp_Vec(dir) * v1), b);
            double c = std::abs(dir.Dot(N));
            if (c > 0.999) {
              if (seen.insert(key(a[0], a[1], cy.Radius(), -1)).second)
                out->centerMarks.push_back({a[0], a[1], cy.Radius()});
            } else if (c < 1e-3 && b.size() == 2) {
              if (a[0] > b[0] || (a[0] == b[0] && a[1] > b[1])) std::swap(a, b);
              if (seen.insert(key(a[0], a[1], b[0], b[1])).second) out->centerLines.push_back({a[0], a[1], b[0], b[1]});
            }
          }
      }
      if (cancelled && cancelled()) return false;
      Handle(HLRBRep_Algo) algo = new HLRBRep_Algo();
      for (auto& sh : input) algo->Add(sh);
      algo->Projector(HLRAlgo_Projector(ax));
      algo->Update();
      algo->Hide();
      if (cancelled && cancelled()) return false;
      HLRBRep_HLRToShape h(algo);
      double lo[2] = {1e300, 1e300}, hi[2] = {-1e300, -1e300};
      auto collect = [&](const TopoDS_Shape& c, std::vector<std::vector<double>>& dst, bool box) {
        if (c.IsNull()) return;
        BRepLib::BuildCurves3d(c);
        for (TopExp_Explorer ex(c, TopAbs_EDGE); ex.More(); ex.Next()) {
          std::vector<double> poly;
          try {
            discretize(TopoDS::Edge(ex.Current()), vp.deflection, [&](const gp_Pnt& p) {
              poly.push_back(p.X());
              poly.push_back(p.Y());
            });
          } catch (...) {
            continue;
          }
          if (poly.size() < 4) continue;
          if (box)
            for (size_t i = 0; i < poly.size(); i += 2)
              for (int k = 0; k < 2; ++k) {
                lo[k] = std::min(lo[k], poly[i + k]);
                hi[k] = std::max(hi[k], poly[i + k]);
              }
          dst.push_back(std::move(poly));
        }
      };
      collect(h.VCompound(), out->visible, true);
      collect(h.OutLineVCompound(), out->visible, true);
      if (vp.smooth) collect(h.Rg1LineVCompound(), out->smooth, true);
      if (vp.hidden) {
        collect(h.HCompound(), out->hidden, false);
        collect(h.OutLineHCompound(), out->hidden, false);
        if (vp.smooth) collect(h.Rg1LineHCompound(), out->smoothHidden, false);
      }
      if (lo[0] <= hi[0]) {
        out->bbox[0] = lo[0], out->bbox[1] = lo[1], out->bbox[2] = hi[0], out->bbox[3] = hi[1];
      }
      return true;
    } catch (const Standard_Failure& e) {
      *err = what(e);
      return false;
    }
  }

  void mesh(const ShapeP& sp, double lin, double ang, BodyMesh* out) override {
    const TopoDS_Shape& s = S(sp);
    // Copies of one body (patterns, nested patterns) share the same TShape
    // and differ only by TopLoc_Location (transform() is Moved()). Meshing
    // every copy re-runs BRepMesh, MapShapes and per-edge BRepGProp_Face
    // normal classification — that, not the transforms, is what makes
    // pattern-on-pattern crawl. Cache the collected mesh of the first
    // call per TShape+deflection and re-place it by the relative location
    // transform (cheap matrix apply). The stored Handle keeps the TShape
    // alive so its address cannot be recycled by a different shape.
    struct MeshKey {
      const void* tshape;
      int orient, type;
      int64_t linQ, angQ;
      bool operator<(const MeshKey& o) const {
        if (tshape != o.tshape) return tshape < o.tshape;
        if (orient != o.orient) return orient < o.orient;
        if (type != o.type) return type < o.type;
        if (linQ != o.linQ) return linQ < o.linQ;
        return angQ < o.angQ;
      }
    };
    struct MeshEntry {
      TopoDS_Shape keep;  // holds the TShape handle alive (key stays valid)
      double root[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
      std::vector<float> pos, nor, edgePos;
      std::vector<uint32_t> idx;
      std::vector<int32_t> triFace, segEdge;
      int32_t nFaces = 0, nEdges = 0;
      double bbox[6] = {0, 0, 0, 0, 0, 0};
    };
    static std::map<MeshKey, MeshEntry> meshCache;
    static std::mutex meshCacheMu;
    MeshKey mkey{&*s.TShape(), (int)s.Orientation(), (int)s.ShapeType(), std::llround(lin * 1e6), std::llround(ang * 1e6)};
    {
      std::lock_guard<std::mutex> lock(meshCacheMu);
      auto it = meshCache.find(mkey);
      if (it != meshCache.end()) {
        const MeshEntry& e = it->second;
        // rel = M1 * inv(M0) from the two root locations (3x4 affine).
        double m0[12], m1[12];
        {
          gp_Trsf t0 = e.keep.Location().Transformation();
          gp_Trsf t1 = s.Location().Transformation();
          for (int r = 0; r < 3; ++r)
            for (int c = 0; c < 4; ++c) {
              m0[r * 4 + c] = t0.Value(r + 1, c + 1);
              m1[r * 4 + c] = t1.Value(r + 1, c + 1);
            }
        }
        double a = m0[0], b = m0[1], c = m0[2], d = m0[4], f = m0[5], g = m0[6], h = m0[8], i = m0[9], j = m0[10];
        double det = a * (f * j - g * i) - b * (d * j - g * h) + c * (d * i - f * h);
        if (std::abs(det) > 1e-15) {
          double inv[9] = {(f * j - g * i) / det, (c * i - b * j) / det, (b * g - c * f) / det,
                           (g * h - d * j) / det, (a * j - c * h) / det, (c * d - a * g) / det,
                           (d * i - f * h) / det, (b * h - a * i) / det, (a * f - b * d) / det};
          double rel[12];
          for (int r = 0; r < 3; ++r)
            for (int k = 0; k < 3; ++k) {
              double v = 0;
              for (int q = 0; q < 3; ++q) v += m1[r * 4 + q] * inv[q * 3 + k];
              rel[r * 4 + k] = v;
            }
          double rdet = rel[0] * (rel[5] * rel[10] - rel[6] * rel[9]) - rel[1] * (rel[4] * rel[10] - rel[6] * rel[8]) +
                        rel[2] * (rel[4] * rel[9] - rel[5] * rel[8]);
          if (rdet > 0) {  // mirrored placements: fall through to a real mesh
            for (int r = 0; r < 3; ++r) {
              double v = m1[r * 4 + 3];
              for (int q = 0; q < 3; ++q) v -= rel[r * 4 + q] * m0[q * 4 + 3];
              rel[r * 4 + 3] = v;
            }
            auto xform = [&](const std::vector<float>& src, bool normal) {
              std::vector<float> dst(src.size());
              for (size_t p = 0; p + 2 < src.size(); p += 3) {
                double x = src[p], y = src[p + 1], z = src[p + 2], nx, ny, nz;
                nx = rel[0] * x + rel[1] * y + rel[2] * z + (normal ? 0 : rel[3]);
                ny = rel[4] * x + rel[5] * y + rel[6] * z + (normal ? 0 : rel[7]);
                nz = rel[8] * x + rel[9] * y + rel[10] * z + (normal ? 0 : rel[11]);
                if (normal) {
                  double l = std::sqrt(nx * nx + ny * ny + nz * nz);
                  if (l > 1e-15) nx /= l, ny /= l, nz /= l;
                }
                dst[p] = (float)nx, dst[p + 1] = (float)ny, dst[p + 2] = (float)nz;
              }
              return dst;
            };
            out->positions = xform(e.pos, false);
            out->normals = xform(e.nor, true);
            out->edgePositions = xform(e.edgePos, false);
            out->indices = e.idx;
            out->triFace = e.triFace;
            out->segEdge = e.segEdge;
            out->nFaces = e.nFaces;
            out->nEdges = e.nEdges;
            // bbox of the cached placement through rel (corners of the box:
            // exact for the rigid/uniform placements patterns produce is
            // not guaranteed, so recompute from transformed positions).
            if (!out->positions.empty()) {
              for (int q = 0; q < 3; ++q) out->bbox[q] = 1e300, out->bbox[q + 3] = -1e300;
              for (size_t p = 0; p + 2 < out->positions.size(); p += 3)
                for (int q = 0; q < 3; ++q) {
                  out->bbox[q] = std::min((double)out->bbox[q], (double)out->positions[p + q]);
                  out->bbox[q + 3] = std::max((double)out->bbox[q + 3], (double)out->positions[p + q]);
                }
            } else {
              for (int q = 0; q < 6; ++q) out->bbox[q] = e.bbox[q];
            }
            return;
          }
        }
      }
    }
    try {
      BRepMesh_IncrementalMesh(s, lin, false, ang, false);  // not parallel: deterministic, no TBB threads
    } catch (...) {
    }
    TopTools_IndexedMapOfShape faces, edges;
    TopExp::MapShapes(s, TopAbs_FACE, faces);
    TopExp::MapShapes(s, TopAbs_EDGE, edges);
    out->nFaces = faces.Extent();
    out->nEdges = edges.Extent();
    // Unbounded adaptors: finding the bounds of a face walks all its edges, and
    // a wall with a picture cut through it has thousands.
    auto outward = [](const BRepAdaptor_Surface& sf, bool reversed, const gp_Pnt2d& uv) {
      gp_Pnt p;
      gp_Vec du, dv;
      sf.D1(uv.X(), uv.Y(), p, du, dv);
      gp_Vec v = du.Crossed(dv);
      return reversed ? v.Reversed() : v;
    };
    for (int fi = 1; fi <= faces.Extent(); ++fi) {
      TopoDS_Face f = TopoDS::Face(faces(fi));
      TopLoc_Location loc;
      Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(f, loc);
      if (tri.IsNull()) continue;
      bool rev = f.Orientation() == TopAbs_REVERSED;
      const int nn = tri->NbNodes();
      std::vector<gp_Dir> nrm(nn + 1, gp_Dir(0, 0, 1));
      if (tri->HasNormals()) {
        for (int i = 1; i <= nn; ++i) {
          gp_Dir d = tri->Normal(i);
          d.Transform(loc.Transformation());
          if (rev) d.Reverse();
          nrm[i] = d;
        }
      } else if (tri->HasUVNodes()) {
        BRepAdaptor_Surface sf(f, false);
        for (int i = 1; i <= nn; ++i) {
          gp_Pnt2d uv = tri->UVNode(i);
          gp_Vec v = outward(sf, rev, uv);
          if (v.Magnitude() > 1e-12) nrm[i] = gp_Dir(v);
        }
      } else {
        std::vector<gp_Vec> acc(nn + 1, gp_Vec(0, 0, 0));
        for (int t = 1; t <= tri->NbTriangles(); ++t) {
          int a, b, c;
          tri->Triangle(t).Get(a, b, c);
          if (rev) std::swap(b, c);
          gp_Pnt pa = tri->Node(a), pb = tri->Node(b), pc = tri->Node(c);
          gp_Vec n = gp_Vec(pa, pb).Crossed(gp_Vec(pa, pc));
          acc[a] += n;
          acc[b] += n;
          acc[c] += n;
        }
        for (int i = 1; i <= nn; ++i)
          if (acc[i].Magnitude() > 1e-15) {
            gp_Dir d(acc[i]);
            d.Transform(loc.Transformation());
            nrm[i] = d;
          }
      }
      gp_Trsf tr = loc.Transformation();
      uint32_t base = (uint32_t)(out->positions.size() / 3);
      for (int i = 1; i <= tri->NbNodes(); ++i) {
        gp_Pnt p = tri->Node(i).Transformed(tr);
        out->positions.push_back((float)p.X());
        out->positions.push_back((float)p.Y());
        out->positions.push_back((float)p.Z());
        const gp_Dir& n = nrm[i];
        out->normals.push_back((float)n.X());
        out->normals.push_back((float)n.Y());
        out->normals.push_back((float)n.Z());
      }
      for (int t = 1; t <= tri->NbTriangles(); ++t) {
        int a, b, c;
        tri->Triangle(t).Get(a, b, c);
        if (rev) std::swap(b, c);
        out->indices.push_back(base + a - 1);
        out->indices.push_back(base + b - 1);
        out->indices.push_back(base + c - 1);
        out->triFace.push_back(fi - 1);
      }
    }
    // Edges (0.28): only where the shape has a crease. Seams of closed
    // surfaces and edges between tangent faces are construction lines of the
    // B-rep, not features of the form, so they get no segments. The segments
    // follow the face triangulation (no gaps or z-fighting with the faces).
    TopTools_IndexedDataMapOfShapeListOfShape e2f;
    TopExp::MapShapesAndUniqueAncestors(s, TopAbs_EDGE, TopAbs_FACE, e2f);
    std::unordered_map<const void*, std::unique_ptr<BRepAdaptor_Surface>> surfaces;
    auto faceNormal = [&](const TopoDS_Edge& e, const TopoDS_Face& f, double t, gp_Dir* n) {
      try {
        double f0, f1;
        Handle(Geom2d_Curve) pc = BRep_Tool::CurveOnSurface(e, f, f0, f1);
        if (pc.IsNull()) return false;
        gp_Pnt2d uv = pc->Value(f0 + (f1 - f0) * t);
        const TopoDS_Face placed = TopoDS::Face(f.Oriented(TopAbs_FORWARD));
        auto sf = surfaces.find(&*f.TShape());
        if (sf == surfaces.end() || !sf->second->Face().IsSame(placed))
          sf = surfaces.insert_or_assign(&*f.TShape(), std::make_unique<BRepAdaptor_Surface>(placed, false)).first;
        gp_Vec v = outward(*sf->second, f.Orientation() == TopAbs_REVERSED, uv);
        if (v.Magnitude() < 1e-12) return false;
        *n = gp_Dir(v);
        return true;
      } catch (...) {
        return false;
      }
    };
    for (int ei = 1; ei <= edges.Extent(); ++ei) {
      TopoDS_Edge e = TopoDS::Edge(edges(ei));
      if (BRep_Tool::Degenerated(e)) continue;
      int ix = e2f.FindIndex(e);
      std::vector<TopoDS_Face> fl;
      if (ix > 0)
        for (TopTools_ListIteratorOfListOfShape it(e2f(ix)); it.More(); it.Next()) fl.push_back(TopoDS::Face(it.Value()));
      bool seam = false;
      for (auto& f : fl) seam |= BRep_Tool::IsClosed(e, f) == Standard_True;
      if (seam) continue;
      if (fl.size() == 2) {
        // smooth when the normals agree along the edge (three samples)
        bool smooth = true;
        for (double t : {0.15, 0.5, 0.85}) {
          gp_Dir n1, n2;
          if (!faceNormal(e, fl[0], t, &n1) || !faceNormal(e, fl[1], t, &n2) || n1.Angle(n2) > 0.035) {
            smooth = false;
            break;
          }
        }
        if (smooth) continue;
      }
      bool done = false;
      // polyline of the face triangulation along this edge
      for (auto& f : fl) {
        TopLoc_Location loc;
        Handle(Poly_Triangulation) tri = BRep_Tool::Triangulation(f, loc);
        if (tri.IsNull()) continue;
        Handle(Poly_PolygonOnTriangulation) poly = BRep_Tool::PolygonOnTriangulation(e, tri, loc);
        if (poly.IsNull() || poly->NbNodes() < 2) continue;
        gp_Trsf tr = loc.Transformation();
        const TColStd_Array1OfInteger& nodes = poly->Nodes();
        for (int i = nodes.Lower(); i < nodes.Upper(); ++i) {
          gp_Pnt a = tri->Node(nodes(i)).Transformed(tr), b = tri->Node(nodes(i + 1)).Transformed(tr);
          float v[6] = {(float)a.X(), (float)a.Y(), (float)a.Z(), (float)b.X(), (float)b.Y(), (float)b.Z()};
          out->edgePositions.insert(out->edgePositions.end(), v, v + 6);
          out->segEdge.push_back(ei - 1);
        }
        done = true;
        break;
      }
      if (done) continue;
      try {
        BRepAdaptor_Curve c(e);
        GCPnts_TangentialDeflection d(c, ang, lin);
        for (int i = 1; i < d.NbPoints(); ++i) {
          gp_Pnt a = d.Value(i), b = d.Value(i + 1);
          float v[6] = {(float)a.X(), (float)a.Y(), (float)a.Z(), (float)b.X(), (float)b.Y(), (float)b.Z()};
          out->edgePositions.insert(out->edgePositions.end(), v, v + 6);
          out->segEdge.push_back(ei - 1);
        }
      } catch (...) {
      }
    }
    bbox(sp, out->bbox);
    try {
      std::lock_guard<std::mutex> lock(meshCacheMu);
      if (meshCache.size() > 128) meshCache.clear();
      MeshEntry e;
      e.keep = s;
      e.pos = out->positions;
      e.nor = out->normals;
      e.edgePos = out->edgePositions;
      e.idx = out->indices;
      e.triFace = out->triFace;
      e.segEdge = out->segEdge;
      e.nFaces = out->nFaces;
      e.nEdges = out->nEdges;
      for (int q = 0; q < 6; ++q) e.bbox[q] = out->bbox[q];
      meshCache[mkey] = std::move(e);
    } catch (...) {
    }
  }

  bool writeStl(const std::vector<ShapeP>& shapes, const std::string& path, bool binary, double lin, double ang,
                double scale, const std::function<bool(double)>& progress, std::string* err) override {
    struct Tri {
      float n[3], v[9];
    };
    std::vector<Tri> tris;
    for (size_t k = 0; k < shapes.size(); ++k) {
      if (progress && !progress(0.8 * k / shapes.size())) {
        *err = "Отменено";
        return false;
      }
      BodyMesh m;
      mesh(shapes[k], lin, ang, &m);
      for (size_t t = 0; t + 2 < m.indices.size(); t += 3) {
        Tri tr{};
        for (int j = 0; j < 3; ++j)
          for (int c = 0; c < 3; ++c) tr.v[j * 3 + c] = (float)(m.positions[m.indices[t + j] * 3 + c] * scale);
        float ux = tr.v[3] - tr.v[0], uy = tr.v[4] - tr.v[1], uz = tr.v[5] - tr.v[2];
        float vx = tr.v[6] - tr.v[0], vy = tr.v[7] - tr.v[1], vz = tr.v[8] - tr.v[2];
        float nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
        float l = std::sqrt(nx * nx + ny * ny + nz * nz);
        if (l > 0) {
          tr.n[0] = nx / l;
          tr.n[1] = ny / l;
          tr.n[2] = nz / l;
        }
        tris.push_back(tr);
      }
    }
    std::ofstream f(u8path(path), std::ios::binary);
    if (!f) {
      *err = "Не удалось создать файл " + path;
      return false;
    }
    if (binary) {
      char header[80] = "BlueSketch STL";
      f.write(header, 80);
      uint32_t n = (uint32_t)tris.size();
      f.write((const char*)&n, 4);
      for (auto& t : tris) {
        f.write((const char*)t.n, 12);
        f.write((const char*)t.v, 36);
        uint16_t attr = 0;
        f.write((const char*)&attr, 2);
      }
    } else {
      f << "solid bluesketch\n";
      char buf[256];
      for (auto& t : tris) {
        std::snprintf(buf, sizeof buf, "facet normal %g %g %g\n outer loop\n", t.n[0], t.n[1], t.n[2]);
        f << buf;
        for (int j = 0; j < 3; ++j) {
          std::snprintf(buf, sizeof buf, "  vertex %.6g %.6g %.6g\n", t.v[j * 3], t.v[j * 3 + 1], t.v[j * 3 + 2]);
          f << buf;
        }
        f << " endloop\nendfacet\n";
      }
      f << "endsolid bluesketch\n";
    }
    if (progress) progress(1.0);
    if (!f) {
      *err = "Ошибка записи файла";
      return false;
    }
    return true;
  }

#include "occt/shadow_cut_occt.inl"
#include "occt/rolling_blend_occt.inl"
};

}  // namespace
}  // namespace bs::geom

extern "C" BS_OCCT_EXPORT bs::geom::Kernel* bs_occt_create_kernel() { return new bs::geom::OcctKernel(); }
