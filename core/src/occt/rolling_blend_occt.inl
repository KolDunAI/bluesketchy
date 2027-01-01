// Fillet by a rolling ball: part of OcctKernel (kernel_occt.cpp includes this
// file inside the class). Used where BRepFilletAPI gives up: the edge ends on
// slivers and seams of one surface cut into pieces, has a slight bend, or the
// ball does not fit on a face and has to rest on that face's outer edge.
//
// The ball of radius r touches both sides of the edge chain. Its positions are
// found one by one from distances to the sides, so it does not matter how the
// sides are cut into faces. The sections (arc + a path just behind the faces)
// are lofted into a tool, which is joined to the body (inner edge) or cut from
// it (outer edge).

// One side of the chain: its faces and everything that continues them smoothly.
struct RbFace {
  TopoDS_Face face;
  Handle(Geom_Surface) surf;
  std::shared_ptr<BRepTopAdaptor_FClass2d> cls;
  struct Bound {
    TopoDS_Edge edge;
    Handle(Geom_Curve) curve;
    double f = 0, l = 0;
    enum Kind { Rest, Seam, Open } kind = Rest;  // the ball may rest on it; goes on in a neighbour; side is extended
  };
  std::vector<Bound> bounds;
};
struct RbSide {
  std::vector<RbFace> faces;
  bool has(const TopoDS_Shape& f) const {
    for (auto& x : faces)
      if (x.face.IsSame(f)) return true;
    return false;
  }
};
struct RbTouch {
  gp_Pnt p;
  double d = 1e100;
  bool rest = false;  // touches an edge, not a surface
  gp_Vec n;           // outward normal of the face
};
// One position of the ball.
struct RbStation {
  double s = 0;  // place on the chain: edge number + 0..1; outside [0, count] beyond the ends
  gp_Pnt c, e;   // centre of the ball, point of the edge
  RbTouch a, b;
  gp_Pnt pa, pb;  // ends of the arc
};

static gp_Vec rbFaceNormal(const TopoDS_Face& f, const Handle(Geom_Surface) & s, double u, double v) {
  gp_Pnt p;
  gp_Vec du, dv;
  s->D1(u, v, p, du, dv);
  gp_Vec n = du.Crossed(dv);
  if (n.Magnitude() < 1e-14) return gp_Vec(0, 0, 0);
  n.Normalize();
  if (f.Orientation() == TopAbs_REVERSED) n.Reverse();
  return n;
}
static gp_Vec rbNormalAt(const TopoDS_Face& f, const gp_Pnt& p) {
  Handle(Geom_Surface) s = BRep_Tool::Surface(f);
  GeomAPI_ProjectPointOnSurf pr(p, s);
  if (!pr.IsDone() || pr.NbPoints() == 0) return gp_Vec(0, 0, 0);
  double u, v;
  pr.LowerDistanceParameters(u, v);
  return rbFaceNormal(f, s, u, v);
}
static double rbEdgeBend(const TopoDS_Edge& e, const TopoDS_Face& f, const TopoDS_Face& g) {
  BRepAdaptor_Curve c(e);
  double worst = 0;
  for (double k : {0.2, 0.5, 0.8}) {
    gp_Pnt p = c.Value(c.FirstParameter() + k * (c.LastParameter() - c.FirstParameter()));
    gp_Vec a = rbNormalAt(f, p), b = rbNormalAt(g, p);
    if (a.Magnitude() < 0.5 || b.Magnitude() < 0.5) return M_PI;
    worst = std::max(worst, a.Angle(b));
  }
  return worst;
}
static std::vector<TopoDS_Face> rbFacesOf(const TopTools_IndexedDataMapOfShapeListOfShape& ef, const TopoDS_Shape& e) {
  std::vector<TopoDS_Face> r;
  if (!ef.Contains(e)) return r;
  for (TopTools_ListIteratorOfListOfShape it(ef.FindFromKey(e)); it.More(); it.Next()) {
    bool dup = false;
    for (auto& f : r) dup |= f.IsSame(it.Value());
    if (!dup) r.push_back(TopoDS::Face(it.Value()));
  }
  return r;
}

// `reach`: how far a side may be extended past its border.
static RbTouch rbTouch(const RbSide& side, const gp_Pnt& c, double reach) {
  RbTouch best;
  for (auto& F : side.faces) {
    // Nearest point of every border the ball could rest on.
    auto border = [&](const RbFace::Bound& b, const gp_Pnt& q) {
      std::pair<double, gp_Pnt> r{1e100, gp_Pnt()};
      auto take = [&](const gp_Pnt& p) {
        double d = p.Distance(q);
        if (d < r.first) r = {d, p};
      };
      take(b.curve->Value(b.f));
      take(b.curve->Value(b.l));
      GeomAPI_ProjectPointOnCurve pr(q, b.curve, b.f, b.l);
      if (pr.NbPoints() > 0) take(pr.NearestPoint());
      return r;
    };
    for (auto& b : F.bounds) {
      if (b.kind != RbFace::Bound::Rest) continue;
      auto [d, p] = border(b, c);
      if (d < best.d - 1e-9) {
        best.d = d, best.p = p, best.rest = true;
        best.n = rbNormalAt(F.face, p);
      }
    }
    GeomAPI_ProjectPointOnSurf pr(c, F.surf);
    if (!pr.IsDone()) continue;
    for (int i = 1; i <= pr.NbPoints(); ++i) {
      double d = pr.Distance(i);
      if (d >= best.d + 1e-9) continue;
      double u, v;
      pr.Parameters(i, u, v);
      TopAbs_State st = F.cls->Perform(gp_Pnt2d(u, v));
      if (st == TopAbs_OUT) {
        // Past an end of the chain the side goes on along its surface.
        double bd = 1e100;
        auto kind = RbFace::Bound::Rest;
        for (auto& b : F.bounds) {
          double x = border(b, pr.Point(i)).first;
          if (x < bd - 1e-9 || (x < bd + 1e-9 && b.kind == RbFace::Bound::Open)) bd = x, kind = b.kind;
        }
        if ((kind != RbFace::Bound::Open || bd > reach) && bd > 1e-6) continue;
      }
      best.d = d, best.p = pr.Point(i), best.rest = false;
      best.n = rbFaceNormal(F.face, F.surf, u, v);
    }
  }
  return best;
}

// The chain of edges as one curve; beyond its ends it goes on along the tangent.
struct RbPath {
  struct Item {
    int edge = 0;  // index in the caller's list
    TopoDS_Edge e;
    Handle(Geom_Curve) curve;
    double f = 0, l = 0;
    bool back = false;
    double len = 0;
  };
  std::vector<Item> items;
  bool closed = false;
  int count() const { return (int)items.size(); }
  void d1(int i, double k, gp_Pnt& p, gp_Vec& t) const {
    const Item& it = items[i];
    double u = it.back ? it.l + (it.f - it.l) * k : it.f + (it.l - it.f) * k;
    it.curve->D1(u, p, t);
    if (it.back) t.Reverse();
    if (t.Magnitude() > 1e-12) t.Normalize();
  }
  void eval(double s, gp_Pnt& p, gp_Vec& t) const {
    int n = count();
    if (closed) s -= std::floor(s / n) * n;
    if (s < 0) {
      d1(0, 0, p, t);
      p.Translate(t * (s * items[0].len));
      return;
    }
    if (s > n) {
      d1(n - 1, 1, p, t);
      p.Translate(t * ((s - n) * items[n - 1].len));
      return;
    }
    int i = std::min(n - 1, (int)s);
    d1(i, s - i, p, t);
    // Where two edges meet at a small angle the section turns gradually.
    for (int side = 0; side < 2; ++side) {
      double k = side ? 1 - (s - i) : s - i;
      int j = side ? i + 1 : i - 1;
      if (closed) j = (j + n) % n;
      if (j < 0 || j >= n || (j == i && n > 1) || k > 0.5) continue;
      gp_Pnt q;
      gp_Vec t0, t1;
      d1(i, side ? 1 : 0, q, t0);
      d1(j, side ? 0 : 1, q, t1);
      t += (t1 - t0) * (0.5 * (1 - 2 * k));
    }
    t.Normalize();
  }
};

struct RbResult {
  std::unique_ptr<BRepAlgoAPI_BooleanOperation> bop;
  std::vector<TopoDS_Shape> tools;
  double volume = 0;  // of a mesh of the result
  std::vector<std::pair<TopoDS_Shape, int>> arcs;  // blend faces of the tools and the edge they belong to
};

// Volume of a fine mesh of the shape; false if some face can't be meshed. BRepCheck
// lets through faces whose outline is broken, the mesher doesn't.
static bool rbMeshVolume(const TopoDS_Shape& shape, double defl, double* volume) {
  TopoDS_Shape s = BRepBuilderAPI_Copy(shape).Shape();
  BRepMesh_IncrementalMesh(s, defl, false, 0.1, true);
  double v = 0;
  for (TopExp_Explorer x(s, TopAbs_FACE); x.More(); x.Next()) {
    TopLoc_Location loc;
    Handle(Poly_Triangulation) t = BRep_Tool::Triangulation(TopoDS::Face(x.Current()), loc);
    if (t.IsNull() || t->NbTriangles() == 0) {
      GProp_GProps g;
      BRepGProp::SurfaceProperties(x.Current(), g);
      if (std::abs(g.Mass()) > 25 * defl * defl) return false;  // a speck is fine
      continue;
    }
    for (int i = 1; i <= t->NbTriangles(); ++i) {
      int a, b, c;
      t->Triangle(i).Get(a, b, c);
      gp_XYZ p = t->Node(a).Transformed(loc).XYZ(), q = t->Node(b).Transformed(loc).XYZ(),
             r = t->Node(c).Transformed(loc).XYZ();
      v += (x.Current().Orientation() == TopAbs_REVERSED ? -1 : 1) * p.Dot(q.Crossed(r)) / 6;
    }
  }
  *volume = v;
  return true;
}

class RollingBlend {
 public:
  RollingBlend(const TopoDS_Shape& body, double r) : body_(body), r_(r) {
    TopExp::MapShapesAndAncestors(body, TopAbs_EDGE, TopAbs_FACE, ef_);
    TopExp::MapShapesAndAncestors(body, TopAbs_VERTEX, TopAbs_EDGE, ve_);
  }

  // The edges of one chain (see chains()).
  bool run(std::vector<TopoDS_Edge> edges, RbResult& out, std::string* err) {
    try {
      // Like BRepFilletAPI, go on along edges that continue without a bend.
      owner_.resize(edges.size());
      for (size_t i = 0; i < edges.size(); ++i) owner_[i] = (int)i;
      for (size_t i = 0; i < edges.size(); ++i)
        for (TopExp_Explorer v(edges[i], TopAbs_VERTEX); v.More(); v.Next())
          for (TopTools_ListIteratorOfListOfShape it(ve_.FindFromKey(v.Current())); it.More(); it.Next()) {
            TopoDS_Edge e = TopoDS::Edge(it.Value());
            bool known = BRep_Tool::Degenerated(e);
            for (auto& x : edges) known |= x.IsSame(e);
            if (known || !follows(edges[i], e, 0.02)) continue;
            edges.push_back(e);
            owner_.push_back(owner_[i]);
          }
      if (!order(edges, err) || !sides(err)) return false;
      // The boolean may trip over one exact position and take a slightly different one.
      for (double k : {2e-3, 1e-3, 5e-3}) {
        sink_ = k;
        st_.clear();
        breaks_.clear();
        point_[0] = point_[1] = false;
        out = RbResult();
        if (!roll(err)) return false;
        if (build(out, err)) return true;
      }
      return false;
    } catch (const Standard_Failure& e) {
      const char* m = e.GetMessageString();
      *err = std::string("OCCT: ") + (m && *m ? m : e.DynamicType()->Name());
      return false;
    }
  }

  // Is the ball's surface really there in `result`, a blend of these edges made
  // some other way? Looked at in the middle part of every edge.
  static bool present(const TopoDS_Shape& body, const std::vector<TopoDS_Edge>& edges, double r,
                      const TopoDS_Shape& result) {
    try {
      BRepClass3d_SolidClassifier cl(result);
      for (auto& e : edges) {
        RollingBlend b(body, r);
        std::string why;
        b.owner_ = {0};
        if (!b.order({e}, &why) || !b.sides(&why)) continue;
        int wrong = 0;
        for (double s : {0.3, 0.5, 0.7}) {
          RbStation q;
          if (!b.place(s, nullptr, q) || q.a.rest || q.b.rest) continue;
          gp_Vec m = gp_Vec(q.c, q.pa) + gp_Vec(q.c, q.pb);
          double gap = q.c.Distance(q.e) - r;  // from the edge to the ball
          if (m.Magnitude() < 1e-9 || gap < 0.02 * r) continue;
          m.Normalize();
          cl.Perform(q.c.Translated(m * (r + 0.3 * gap)), 1e-7);
          if (cl.State() == (b.inner_ ? TopAbs_OUT : TopAbs_IN)) ++wrong;
        }
        if (wrong > 1) return false;
      }
    } catch (const Standard_Failure&) {
    }
    return true;
  }

  // Edges the chosen ones go on along when there is only one way to go: the next
  // edge keeps the direction, the kind of corner and both sides (a wall cut in two
  // by a joint or a slight lean). Returns the edges to add, none of them chosen.
  std::vector<TopoDS_Edge> continuations(const std::vector<TopoDS_Edge>& edges) const {
    std::vector<TopoDS_Edge> all = edges;
    for (size_t i = 0; i < all.size(); ++i) {
      TopoDS_Vertex ends[2];
      TopExp::Vertices(all[i], ends[0], ends[1]);
      if (ends[0].IsNull() || ends[1].IsNull() || ends[0].IsSame(ends[1])) continue;
      for (auto& v : ends) {
        std::vector<TopoDS_Edge> next;
        for (TopTools_ListIteratorOfListOfShape it(ve_.FindFromKey(v)); it.More(); it.Next()) {
          const TopoDS_Edge& e = TopoDS::Edge(it.Value());
          bool dup = e.IsSame(all[i]) || BRep_Tool::Degenerated(e);
          for (auto& x : next) dup |= x.IsSame(e);
          if (!dup && goesOn(all[i], e, v)) next.push_back(e);
        }
        if (next.size() != 1) continue;
        bool known = false;
        for (auto& x : all) known |= x.IsSame(next[0]);
        if (!known) all.push_back(next[0]);
      }
    }
    return {all.begin() + edges.size(), all.end()};
  }

  // Edges that go on into each other (bend up to 25 degrees): lists of indices.
  std::vector<std::vector<int>> chains(const std::vector<TopoDS_Edge>& edges) const {
    int n = (int)edges.size();
    std::vector<int> id(n);
    for (int i = 0; i < n; ++i) id[i] = i;
    for (int i = 0; i < n; ++i)
      for (int j = i + 1; j < n; ++j)
        if (follows(edges[i], edges[j])) {
          int a = id[i], b = id[j];
          for (int& x : id)
            if (x == b) x = a;
        }
    std::map<int, std::vector<int>> by;
    for (int i = 0; i < n; ++i) by[id[i]].push_back(i);
    std::vector<std::vector<int>> r;
    for (auto& [k, v] : by) r.push_back(v);
    return r;
  }

 private:
  static constexpr double kSmooth = 0.09;  // faces at a smaller angle (5 degrees) are one side
  TopoDS_Shape body_;
  double r_;
  TopTools_IndexedDataMapOfShapeListOfShape ef_, ve_;
  RbPath path_;
  std::vector<int> owner_;  // edge of the chain -> edge asked for
  RbSide A_, B_;
  bool inner_ = true;  // material is added
  std::vector<TopoDS_Face> caps_[2];
  // Instead of end faces, when the outline of a flat side runs into the end of
  // the chain (an earlier blend there): the new blend stays above that side.
  TopoDS_Face over_[2];
  std::vector<RbStation> st_;
  std::vector<double> breaks_;
  bool point_[2] = {false, false};  // the blend runs out to nothing at this end

  static gp_Vec awayFrom(const TopoDS_Edge& e, const TopoDS_Vertex& v) {
    BRepAdaptor_Curve c(e);
    gp_Pnt p;
    gp_Vec t;
    TopoDS_Vertex f, l;
    TopExp::Vertices(e, f, l);
    if (f.IsSame(v)) {
      c.D1(c.FirstParameter(), p, t);
    } else {
      c.D1(c.LastParameter(), p, t);
      t.Reverse();
    }
    return t;
  }
  bool follows(const TopoDS_Edge& a, const TopoDS_Edge& b, double bend = 0.44) const {
    TopoDS_Vertex av[2], bv[2];
    TopExp::Vertices(a, av[0], av[1]);
    TopExp::Vertices(b, bv[0], bv[1]);
    for (auto& x : av)
      for (auto& y : bv)
        if (!x.IsNull() && !y.IsNull() && x.IsSame(y)) {
          gp_Vec t = awayFrom(a, x), u = awayFrom(b, x);
          if (t.Magnitude() > 1e-12 && u.Magnitude() > 1e-12 && t.Angle(u) > M_PI - bend &&
              convexity(a) == convexity(b))
            return true;
        }
    return false;
  }

  // Does b go on from a past their common vertex v: same direction, kind of
  // corner and faces on both sides (up to a slight turn)?
  bool goesOn(const TopoDS_Edge& a, const TopoDS_Edge& b, const TopoDS_Vertex& v) const {
    constexpr double kTurn = 0.44;  // 25 degrees, as in follows()
    gp_Vec t = awayFrom(a, v), u = awayFrom(b, v);
    if (t.Magnitude() < 1e-12 || u.Magnitude() < 1e-12 || t.Angle(u) < M_PI - kTurn) return false;
    int cv = convexity(a);
    if (cv == 0 || convexity(b) != cv) return false;
    gp_Pnt p = BRep_Tool::Pnt(v);
    // Normals of the faces left and right of the way a -> v -> b.
    auto sides = [&](const TopoDS_Edge& e, gp_Vec way, gp_Vec n[2]) {
      way.Normalize();
      TopoDS_Vertex first, last;
      TopExp::Vertices(e, first, last);
      bool along = way.Dot(awayFrom(e, v)) > 0 ? first.IsSame(v) : last.IsSame(v);
      for (auto& f : rbFacesOf(ef_, e)) {
        gp_Vec m = rbNormalAt(f, p);
        if (m.Magnitude() < 0.5) return false;
        bool left = intoFace(e, f, along ? way : way.Reversed(), m).Dot(m.Crossed(way)) > 0;
        n[left ? 0 : 1] = m;
      }
      return n[0].Magnitude() > 0.5 && n[1].Magnitude() > 0.5;
    };
    gp_Vec na[2], nb[2];
    return sides(a, t.Reversed(), na) && sides(b, u, nb) && na[0].Angle(nb[0]) < kTurn && na[1].Angle(nb[1]) < kTurn;
  }

  // Direction into face f from its edge e at p (t: tangent of the edge's curve).
  static gp_Vec intoFace(const TopoDS_Edge& e, const TopoDS_Face& f, const gp_Vec& t, const gp_Vec& n) {
    TopAbs_Orientation o = TopAbs_FORWARD;
    for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next())
      if (x.Current().IsSame(e)) {
        o = x.Current().Orientation();
        break;
      }
    gp_Vec d = n.Crossed(o == TopAbs_REVERSED ? t.Reversed() : t);
    if (d.Magnitude() > 1e-12) d.Normalize();
    return d;
  }
  // +1 inner (concave) edge, -1 outer, 0 smooth or not between two faces.
  int convexity(const TopoDS_Edge& e) const {
    auto fs = rbFacesOf(ef_, e);
    if (fs.size() != 2) return 0;
    BRepAdaptor_Curve c(e);
    gp_Pnt p;
    gp_Vec t;
    c.D1((c.FirstParameter() + c.LastParameter()) / 2, p, t);
    if (t.Magnitude() < 1e-12) return 0;
    t.Normalize();
    gp_Vec n0 = rbNormalAt(fs[0], p), n1 = rbNormalAt(fs[1], p);
    if (n0.Magnitude() < 0.5 || n1.Magnitude() < 0.5) return 0;
    double x = intoFace(e, fs[0], t, n0).Dot(n1);
    return x > 0.02 ? 1 : x < -0.02 ? -1 : 0;
  }

  bool order(const std::vector<TopoDS_Edge>& edges, std::string* err) {
    int n = (int)edges.size();
    std::vector<bool> used(n, false);
    auto item = [&](int i, bool back) {
      RbPath::Item it;
      it.edge = owner_[i], it.e = edges[i], it.back = back;
      it.curve = BRep_Tool::Curve(edges[i], it.f, it.l);
      if (it.curve.IsNull()) throw Standard_Failure("вырожденное ребро");
      GProp_GProps g;
      BRepGProp::LinearProperties(edges[i], g);
      it.len = std::max(g.Mass(), 1e-6);
      return it;
    };
    auto ends = [&](const RbPath::Item& it, bool last) {
      TopoDS_Vertex f, l;
      TopExp::Vertices(TopoDS::Edge(it.e.Oriented(TopAbs_FORWARD)), f, l);
      return last != it.back ? l : f;
    };
    path_.items = {item(0, false)};
    used[0] = true;
    for (bool more = true; more;) {
      more = false;
      for (int i = 0; i < n; ++i) {
        if (used[i]) continue;
        TopoDS_Vertex f, l;
        TopExp::Vertices(TopoDS::Edge(edges[i].Oriented(TopAbs_FORWARD)), f, l);
        TopoDS_Vertex a = ends(path_.items.front(), false), b = ends(path_.items.back(), true);
        if (f.IsSame(b) || l.IsSame(b)) path_.items.push_back(item(i, !f.IsSame(b)));
        else if (f.IsSame(a) || l.IsSame(a)) path_.items.insert(path_.items.begin(), item(i, f.IsSame(a)));
        else continue;
        used[i] = more = true;
      }
    }
    if ((int)path_.items.size() != n) {
      *err = "рёбра не идут одно за другим";
      return false;
    }
    TopoDS_Vertex a = ends(path_.items.front(), false), b = ends(path_.items.back(), true);
    path_.closed = a.IsSame(b);
    if (path_.closed) {
      gp_Pnt p;
      gp_Vec t0, t1;
      path_.d1(0, 0, p, t0);
      path_.d1(n - 1, 1, p, t1);
      if (t0.Angle(t1) > 0.44) path_.closed = false;
    }
    end_[0] = a, end_[1] = b;
    int cv = convexity(edges[0]);
    for (auto& e : edges)
      if (cv == 0 || convexity(e) != cv) {
        *err = "грани у ребра почти касаются";
        return false;
      }
    inner_ = cv > 0;
    return true;
  }
  TopoDS_Vertex end_[2];

  bool sides(std::string* err) {
    std::vector<TopoDS_Face> sa, sb;
    TopTools_MapOfShape chain;
    for (auto& it : path_.items) {
      chain.Add(it.e);
      auto fs = rbFacesOf(ef_, it.e);
      BRepAdaptor_Curve c(it.e);
      gp_Pnt p;
      gp_Vec t;
      c.D1((c.FirstParameter() + c.LastParameter()) / 2, p, t);
      if (it.back) t.Reverse();
      t.Normalize();
      // Side A is to the left of the path seen from outside of the body.
      gp_Vec n0 = rbNormalAt(fs[0], p), n1 = rbNormalAt(fs[1], p);
      gp_Vec d0 = n0.Crossed(t);
      bool left = d0.Dot(intoFace(it.e, fs[0], it.back ? t.Reversed() : t, n0)) > 0;
      sa.push_back(left ? fs[0] : fs[1]);
      sb.push_back(left ? fs[1] : fs[0]);
    }
    fill(A_, sa, chain);
    fill(B_, sb, chain);
    for (auto& f : A_.faces)
      if (B_.has(f.face)) {
        *err = "грани у ребра плавно переходят одна в другую";
        return false;
      }
    // What the chain runs into at its free ends.
    for (int k = 0; k < 2 && !path_.closed; ++k) {
      if (!ve_.Contains(end_[k])) continue;
      for (TopTools_ListIteratorOfListOfShape it(ve_.FindFromKey(end_[k])); it.More(); it.Next())
        for (auto& f : rbFacesOf(ef_, it.Value())) {
          if (A_.has(f) || B_.has(f)) continue;
          bool dup = false;
          for (auto& g : caps_[k]) dup |= g.IsSame(f);
          if (!dup) caps_[k].push_back(f);
        }
    }
    TopTools_MapOfShape open;
    for (auto& c : caps_) grow(open, c, true);
    TopTools_MapOfShape walls;  // of over_
    for (int k = 0; k < 2 && inner_ && !path_.closed; ++k) {
      if (!caps_[k].empty() || !ve_.Contains(end_[k])) continue;
      for (TopTools_ListIteratorOfListOfShape it(ve_.FindFromKey(end_[k])); it.More() && over_[k].IsNull(); it.Next()) {
        const TopoDS_Edge& e = TopoDS::Edge(it.Value());
        if (chain.Contains(e) || convexity(e) >= 0) continue;
        for (auto& f : {k ? sa.back() : sa.front(), k ? sb.back() : sb.front()}) {
          auto fs = rbFacesOf(ef_, e);
          if (BRepAdaptor_Surface(f, false).GetType() != GeomAbs_Plane || !(fs[0].IsSame(f) || fs[1].IsSame(f))) continue;
          over_[k] = f;
          grow(walls, {fs[0].IsSame(f) ? fs[1] : fs[0]}, false);
        }
      }
    }
    for (RbSide* s : {&A_, &B_})
      for (auto& F : s->faces)
        if (F.face.IsSame(over_[0]) || F.face.IsSame(over_[1]))
          for (auto& b : F.bounds)
            for (auto& f : rbFacesOf(ef_, b.edge))
              if (b.kind == RbFace::Bound::Rest && !f.IsSame(F.face) && walls.Contains(f)) b.kind = RbFace::Bound::Open;
    for (RbSide* s : {&A_, &B_})
      for (auto& F : s->faces)
        for (auto& b : F.bounds) {
          if (b.kind != RbFace::Bound::Rest) continue;
          for (auto& f : rbFacesOf(ef_, b.edge))
            if (open.Contains(f)) b.kind = RbFace::Bound::Open;
        }
    return true;
  }

  // Adds the faces and everything that continues them smoothly.
  void grow(TopTools_MapOfShape& set, std::vector<TopoDS_Face> todo, bool notSides) const {
    while (!todo.empty()) {
      TopoDS_Face f = todo.back();
      todo.pop_back();
      if ((notSides && (A_.has(f) || B_.has(f))) || !set.Add(f)) continue;
      for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next()) {
        const TopoDS_Edge& e = TopoDS::Edge(x.Current());
        if (BRep_Tool::Degenerated(e)) continue;
        for (auto& g : rbFacesOf(ef_, e))
          if (!g.IsSame(f) && !set.Contains(g) && rbEdgeBend(e, f, g) < kSmooth) todo.push_back(g);
      }
    }
  }

  void fill(RbSide& side, std::vector<TopoDS_Face> todo, const TopTools_MapOfShape& chain) const {
    Bnd_Box around;
    for (auto& it : path_.items) BRepBndLib::Add(it.e, around);
    around.Enlarge(3 * r_);
    TopTools_MapOfShape seen;
    while (!todo.empty()) {
      TopoDS_Face f = todo.back();
      todo.pop_back();
      if (!seen.Add(f)) continue;
      RbFace F;
      F.face = f;
      F.surf = BRep_Tool::Surface(f);
      F.cls = std::make_shared<BRepTopAdaptor_FClass2d>(f, 1e-7);
      for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next()) {
        RbFace::Bound b;
        b.edge = TopoDS::Edge(x.Current());
        if (BRep_Tool::Degenerated(b.edge)) continue;
        b.curve = BRep_Tool::Curve(b.edge, b.f, b.l);
        if (b.curve.IsNull()) continue;
        if (BRep_Tool::IsClosed(b.edge, f)) {
          b.kind = RbFace::Bound::Seam;
        } else if (chain.Contains(b.edge)) {
          b.kind = RbFace::Bound::Open;
        } else {
          for (auto& g : rbFacesOf(ef_, b.edge)) {
            if (g.IsSame(f) || rbEdgeBend(b.edge, f, g) > kSmooth) continue;
            Bnd_Box gb;
            BRepBndLib::Add(g, gb);
            if (gb.IsOut(around)) continue;
            b.kind = RbFace::Bound::Seam;
            todo.push_back(g);
          }
        }
        F.bounds.push_back(b);
      }
      side.faces.push_back(std::move(F));
    }
  }

  // ---- positions of the ball

  // How far the arc goes past a face it touches: the tool then crosses the
  // face at a small angle (3-4 degrees) instead of touching it.
  double sink() const { return sink_ * r_; }
  double sink_ = 2e-3;

  bool place(double s, const gp_Pnt* guess, RbStation& q) const {
    gp_Pnt o;
    gp_Vec t;
    path_.eval(s, o, t);
    q.s = s;
    q.e = o;
    gp_Pnt c;
    if (guess) {
      c = *guess;
      c.Translate(t * gp_Vec(c, o).Dot(t));
    } else {
      int i = std::clamp((int)s, 0, path_.count() - 1);
      auto fs = rbFacesOf(ef_, path_.items[i].e);
      gp_Pnt p;
      gp_Vec tt;
      path_.d1(i, s - i, p, tt);
      gp_Vec tc = path_.items[i].back ? tt.Reversed() : tt;
      gp_Vec d0 = intoFace(path_.items[i].e, fs[0], tc, rbNormalAt(fs[0], p));
      gp_Vec d1 = intoFace(path_.items[i].e, fs[1], tc, rbNormalAt(fs[1], p));
      gp_Vec bis = d0 + d1;
      double th = d0.Angle(d1);
      if (bis.Magnitude() < 1e-6 || th < 1e-3) return false;
      bis.Normalize();
      c = o.Translated(bis * (r_ / std::sin(th / 2)));
    }
    for (int it = 0; it < 40; ++it) {
      q.a = rbTouch(A_, c, 1.2 * r_);
      q.b = rbTouch(B_, c, 1.2 * r_);
      if (q.a.d > 1e50 || q.b.d > 1e50 || q.a.d < 1e-9 || q.b.d < 1e-9) return false;
      double fa = q.a.d - (q.a.rest ? r_ : r_ - sink()), fb = q.b.d - (q.b.rest ? r_ : r_ - sink());
      if (std::abs(fa) < 1e-8 && std::abs(fb) < 1e-8) {
        q.c = c;
        q.pa = c.Translated(gp_Vec(c, q.a.p) * (r_ / q.a.d));
        q.pb = c.Translated(gp_Vec(c, q.b.p) * (r_ / q.b.d));
        return true;
      }
      gp_Vec ga(q.a.p, c), gb(q.b.p, c);
      ga /= q.a.d, gb /= q.b.d;
      ga -= t * ga.Dot(t), gb -= t * gb.Dot(t);
      double aa = ga.Dot(ga), ab = ga.Dot(gb), bb = gb.Dot(gb), det = aa * bb - ab * ab;
      if (det < 1e-10) return false;
      gp_Vec step = ga * ((-fa * bb + fb * ab) / det) + gb * ((-fb * aa + fa * ab) / det);
      double m = step.Magnitude();
      if (m > 0.5 * r_) step *= 0.5 * r_ / m;
      c.Translate(step);
    }
    return false;
  }

 public:
  const std::vector<RbStation>& stations() const { return st_; }
  const std::vector<double>& breaks() const { return breaks_; }
  bool inner() const { return inner_; }

 private:
  // How far point p sticks out of an end face (> 0: past it).
  double past(int k, const gp_Pnt& p) const {
    double m = -1e100;
    for (auto& f : caps_[k]) {
      Handle(Geom_Surface) s = BRep_Tool::Surface(f);
      GeomAPI_ProjectPointOnSurf pr(p, s);
      if (!pr.IsDone() || pr.NbPoints() == 0) continue;
      double u, v;
      pr.LowerDistanceParameters(u, v);
      double d = gp_Vec(pr.NearestPoint(), p).Dot(rbFaceNormal(f, s, u, v));
      m = std::max(m, inner_ ? d : -d);
    }
    return m;
  }

  bool roll(std::string* err) {
    const std::string noFit = "шар такого радиуса не помещается";
    int n = path_.count();
    // Start in the middle of the longest edge and walk both ways.
    int i0 = 0;
    for (int i = 1; i < n; ++i)
      if (path_.items[i].len > path_.items[i0].len) i0 = i;
    RbStation q;
    if (!place(i0 + 0.5, nullptr, q)) {
      *err = noFit;
      return false;
    }
    std::vector<RbStation> way[2];
    for (int dir : {0, 1}) {
      RbStation cur = q;
      double sgn = dir ? 1 : -1, stop = dir ? (path_.closed ? i0 + 0.5 + n : n) : (path_.closed ? i0 + 0.5 : 0);
      while (sgn * (stop - cur.s) > 1e-9) {
        int i = dir ? (int)std::floor(cur.s + 1e-9) : (int)std::ceil(cur.s - 1e-9) - 1;
        i = ((i % n) + n) % n;
        double len = path_.items[i].len / r_, cnt = std::clamp(std::ceil(4 * len), std::clamp(std::ceil(16 * len), 2.0, 16.0), 48.0);
        // The next edge starts on a whole number: always stop there.
        double lim = dir ? std::floor(cur.s + 1e-9) + 1 : std::ceil(cur.s - 1e-9) - 1;
        double nx = cur.s + sgn / cnt;
        if (sgn * (nx - lim) > -0.3 / cnt) nx = lim;
        if (sgn * (nx - stop) > 0) nx = stop;
        RbStation nq;
        gp_Pnt g = cur.c.Translated(gp_Vec(cur.e, pointAt(nx)));
        if (!place(nx, &g, nq) || nq.c.Distance(g) > r_) {
          // A blend that shrinks to nothing at the end of the edge.
          if (nx == stop && caps_[dir].empty() && cur.pa.Distance(cur.pb) < 0.35 * r_) {
            point_[dir] = true;
            break;
          }
          *err = noFit;
          return false;
        }
        if (nx == stop && !path_.closed && caps_[dir].empty() && nq.pa.Distance(nq.pb) < 0.05 * r_) {
          point_[dir] = true;
          break;
        }
        way[dir].push_back(nq);
        cur = nq;
      }
      // Past the end until the whole section is outside.
      if (path_.closed || caps_[dir].empty()) continue;
      double len = path_.items[dir ? n - 1 : 0].len, h = 0.1 * r_ / len;
      for (int k = 0; k < 40; ++k) {
        double m = std::min({past(dir, cur.pa), past(dir, cur.pb), past(dir, cur.e)});
        if (m > 0.05 * r_ + 2 * depth()) break;
        if (k == 0 && m <= -1e99) break;
        double nx = cur.s + sgn * h;
        RbStation nq;
        gp_Pnt g = cur.c.Translated(gp_Vec(cur.e, pointAt(nx)));
        if (!place(nx, &g, nq)) {
          *err = noFit;
          return false;
        }
        way[dir].push_back(nq);
        cur = nq;
      }
    }
    st_.assign(way[0].rbegin(), way[0].rend());
    st_.push_back(q);
    st_.insert(st_.end(), way[1].begin(), way[1].end());
    // A place where the ball moves from a face onto its edge ends a piece.
    for (size_t i = 0; i + 1 < st_.size(); ++i) {
      if (st_[i].a.rest == st_[i + 1].a.rest && st_[i].b.rest == st_[i + 1].b.rest) continue;
      RbStation lo = st_[i], hi = st_[i + 1];
      for (int k = 0; k < 30 && hi.s - lo.s > 1e-7; ++k) {
        RbStation m;
        if (!place((lo.s + hi.s) / 2, &lo.c, m)) break;
        (m.a.rest == lo.a.rest && m.b.rest == lo.b.rest ? lo : hi) = m;
      }
      breaks_.push_back(hi.s);
      // Stations too close to the break make the loft ripple.
      double w = 0.3 * (st_[i + 1].s - st_[i].s);
      if (hi.s - st_[i].s > w) st_[i + 1].s - hi.s > w ? (void)st_.insert(st_.begin() + i + 1, hi) : (void)(st_[i + 1] = hi);
      else st_[i] = hi;
    }
    return true;
  }
  gp_Pnt pointAt(double s) const {
    gp_Pnt p;
    gp_Vec t;
    path_.eval(s, p, t);
    return p;
  }

  // How deep behind the faces the hidden walls of the tool go.
  double depth() const { return std::min(0.05, 0.05 * r_); }

  // Closed section: the arc from side A to side B and the way back behind the faces.
  static constexpr int kBack = 4;  // points per side
  bool section(const RbStation& q, TopoDS_Wire& w, TopoDS_Edge& arc) const {
    gp_Vec ua(q.c, q.pa), ub(q.c, q.pb);
    gp_Vec n = ua.Crossed(ub);
    if (n.Magnitude() < 1e-6 * r_ * r_) return false;
    n.Normalize();
    // The edge in the plane of the arc: the nearest place on both sides where the
    // path crosses it. The path's parameter jumps in speed from edge to edge.
    auto off = [&](double x) { return gp_Vec(q.c, pointAt(x)).Dot(n); };
    double s = q.s, f0 = off(q.s);
    if (std::abs(f0) > 1e-9) {
      double x[2] = {q.s, q.s};
      bool found = false;
      for (int k = 0; k < 200 && !found; ++k)
        for (int d = 0; d < 2 && !found; ++d) {
          double from = x[d];
          int i = std::clamp((int)std::floor(d ? from + 1e-9 : from - 1e-9), 0, path_.count() - 1);
          double to = from + (d ? 1 : -1) * 0.01 * r_ / path_.items[i].len;
          if (d ? from < i + 1 - 1e-9 && to > i + 1 : from > i + 1e-9 && to < i) to = d ? i + 1 : i;
          x[d] = to;
          if ((off(to) > 0) == (f0 > 0)) continue;
          found = true;
          for (int m = 0; m < 60; ++m) {
            double h = (from + to) / 2;
            ((off(h) > 0) == (f0 > 0) ? from : to) = h;
          }
          s = to;
        }
    }
    gp_Pnt e = pointAt(s);
    if (std::abs(gp_Vec(q.c, e).Dot(n)) > 1e-6) return false;
    double dep = depth(), sg = inner_ ? -1 : 1;
    auto flat = [&](gp_Pnt p) { return p.Translated(n * -gp_Vec(q.c, p).Dot(n)); };
    std::vector<gp_Pnt> back;  // from pb round to pa
    auto side = [&](const RbSide& S, const RbTouch& t, const gp_Pnt& p, bool rev) {
      std::vector<gp_Pnt> r;
      gp_Vec in(p, e);
      double len = in.Magnitude();
      if (len < 1e-9) return false;
      in /= len;
      double dd = std::min(dep, 0.25 * len);
      r.push_back(flat(p.Translated(in * dd + t.n * (sg * dd))));
      for (int k = 1; k < kBack; ++k) {
        gp_Pnt x = p.Translated(in * (len * k / kBack));
        RbTouch h = rbTouch(S, x, 1.2 * r_);
        if (h.d > 1e50 || h.n.Magnitude() < 0.5) return false;
        r.push_back(flat(h.p.Translated(h.n * (sg * dd))));
      }
      if (rev) std::reverse(r.begin(), r.end());
      back.insert(back.end(), r.begin(), r.end());
      return true;
    };
    if (!side(B_, q.b, q.pb, false)) return false;
    {
      gp_Vec m = q.a.n + q.b.n;
      double c2 = 1 + q.a.n.Dot(q.b.n);
      double dd = std::min({dep, 0.25 * e.Distance(q.pa), 0.25 * e.Distance(q.pb)});
      back.push_back(flat(e.Translated(m * (sg * dd / std::max(c2, 0.2)))));
    }
    if (!side(A_, q.a, q.pa, true)) return false;
    gp_Vec mid = ua + ub;
    if (mid.Magnitude() < 1e-6 * r_) return false;
    mid.Normalize();
    arc = BRepBuilderAPI_MakeEdge(
              Handle(Geom_Curve)(GC_MakeArcOfCircle(q.pa, q.c.Translated(mid * r_), q.pb).Value()))
              .Edge();
    // Back of the section: a short step behind face B, a curve along it to the
    // corner, a curve along face A, a step back.
    const int half = (int)back.size() / 2;
    TopoDS_Vertex va = TopExp::FirstVertex(arc), vb = TopExp::LastVertex(arc);
    TopoDS_Vertex v1 = BRepBuilderAPI_MakeVertex(back.front()).Vertex(), v2 = BRepBuilderAPI_MakeVertex(back[half]).Vertex(),
                  v3 = BRepBuilderAPI_MakeVertex(back.back()).Vertex();
    auto along = [&](int from, const TopoDS_Vertex& x, const TopoDS_Vertex& y) {
      Handle(TColgp_HArray1OfPnt) pts = new TColgp_HArray1OfPnt(1, half + 1);
      Handle(TColStd_HArray1OfReal) us = new TColStd_HArray1OfReal(1, half + 1);  // the same in all sections
      for (int k = 0; k <= half; ++k) pts->SetValue(k + 1, back[from + k]), us->SetValue(k + 1, (double)k / half);
      GeomAPI_Interpolate ip(pts, us, false, 1e-9);
      ip.Perform();
      if (!ip.IsDone()) throw Standard_Failure("не удалось построить сечение");
      return BRepBuilderAPI_MakeEdge(Handle(Geom_Curve)(ip.Curve()), x, y).Edge();
    };
    for (size_t k = 1; k < back.size(); ++k)
      if (back[k].Distance(back[k - 1]) < 1e-6) return false;
    BRepBuilderAPI_MakeWire mw(arc);
    mw.Add(BRepBuilderAPI_MakeEdge(vb, v1).Edge());
    mw.Add(along(0, v1, v2));
    mw.Add(along(half, v2, v3));
    mw.Add(BRepBuilderAPI_MakeEdge(v3, va).Edge());
    if (!mw.IsDone()) return false;
    w = mw.Wire();
    return true;
  }

  // Solid on the inner (material) side of an end face, or null if the face is too complex.
  TopoDS_Shape behind(const TopoDS_Face& f, double size, const gp_Pnt& at, bool& materialInside) const {
    BRepAdaptor_Surface s(f, false);
    if (s.GetType() == GeomAbs_Plane) {
      gp_Vec n = rbNormalAt(f, at);
      gp_Pln pl(at.Translated(n * -gp_Vec(s.Plane().Location(), at).Dot(n)), gp_Dir(n));
      TopoDS_Face big = BRepBuilderAPI_MakeFace(pl, -size, size, -size, size).Face();
      materialInside = true;
      return BRepPrimAPI_MakePrism(big, n * -size).Shape();
    }
    if (s.GetType() == GeomAbs_Cylinder) {
      gp_Cylinder c = s.Cylinder();
      gp_Dir d = c.Axis().Direction();
      double h = gp_Vec(c.Location(), at).Dot(gp_Vec(d));
      gp_Pnt o = c.Location().Translated(gp_Vec(d) * h);
      materialInside = gp_Vec(o, at).Dot(rbNormalAt(f, at)) > 0;
      return BRepPrimAPI_MakeCylinder(gp_Ax2(o.Translated(gp_Vec(d) * -size), d), c.Radius(), 2 * size).Shape();
    }
    return TopoDS_Shape();
  }

  // The flat side together with what the body has in its plane next to it (the
  // foot of the wall): a leaning wall needs the blend above that too.
  TopoDS_Shape levelOf(const TopoDS_Face& f, double size) const {
    TopoDS_Shape big = BRepBuilderAPI_MakeFace(BRepAdaptor_Surface(f, false).Plane(), -size, size, -size, size).Face();
    BRepAlgoAPI_Common level(big, BRepBuilderAPI_Copy(body_).Shape());  // a copy: this one may touch its arguments
    if (!level.IsDone()) return f;
    ShapeUpgrade_UnifySameDomain u(level.Shape(), true, true, false);
    u.Build();
    // Only the piece with the flat side.
    BRepBuilderAPI_MakeVertex at(pointAt(path_.count() * 0.5));
    TopoDS_Shape best = f;
    double d = 1e-3 * r_;
    for (TopExp_Explorer x(u.Shape(), TopAbs_FACE); x.More(); x.Next()) {
      double y = BRepExtrema_DistShapeShape(at.Vertex(), x.Current()).Value();
      if (y < d) d = y, best = x.Current();
    }
    return best;
  }

  bool build(RbResult& out, std::string* err) {
    const std::string bad = "не удалось построить поверхность скругления";
    // Pieces between the breaks; a single piece with two trimmed ends is halved.
    std::vector<std::pair<size_t, size_t>> pieces;
    size_t from = 0;
    for (size_t i = 1; i + 1 < st_.size(); ++i)
      for (double b : breaks_)
        if (st_[i].s == b && i > from) {
          pieces.push_back({from, i});
          from = i;
        }
    pieces.push_back({from, st_.size() - 1});
    if (pieces.size() == 1 && st_.size() > 6) {
      size_t m = st_.size() / 2;
      pieces = {{0, m}, {m, st_.size() - 1}};
    }
    // The same wire serves both neighbours.
    std::vector<TopoDS_Wire> wires(st_.size());
    std::vector<TopoDS_Edge> arcs(st_.size());
    double kinkGap = 0.12 * r_;
    std::vector<bool> skip(st_.size(), false);
    // Next to a bend of the chain the loft bridges a short gap.
    for (size_t i = 0; i < st_.size(); ++i) {
      double w = std::round(st_[i].s);
      if (path_.closed || w < 0.5 || w > path_.count() - 0.5) continue;
      int k = std::abs(st_[i].s - w) < 1e-12 ? 0 : st_[i].s < w ? (int)w - 1 : (int)w;
      if (std::abs(st_[i].s - w) * path_.items[k].len < kinkGap && bend((int)w) > 0.01) skip[i] = true;
    }
    // Short edges in the chain crowd the stations: uneven steps make the loft fold.
    for (auto& [a, b] : pieces) {
      std::vector<double> steps;
      for (size_t i = a; i < b; ++i) steps.push_back(st_[i].e.Distance(st_[i + 1].e));
      std::nth_element(steps.begin(), steps.begin() + steps.size() / 2, steps.end());
      double least = 0.5 * steps[steps.size() / 2];
      gp_Pnt last = st_[a].e;
      for (size_t i = a + 1; i < b; ++i) {
        if (skip[i]) continue;
        if (st_[i].e.Distance(last) < least || st_[i].e.Distance(st_[b].e) < least) skip[i] = true;
        else last = st_[i].e;
      }
    }
    for (auto& [a, b] : pieces) skip[a] = skip[b] = false;
    for (size_t i = 0; i < st_.size(); ++i)
      if (!skip[i] && !section(st_[i], wires[i], arcs[i])) {
        *err = bad;
        return false;
      }
    double size = 0;
    {
      Bnd_Box bb;
      BRepBndLib::Add(body_, bb);
      size = 2 * std::sqrt(bb.SquareExtent()) + 10 * r_;
    }
    BRepBuilderAPI_Sewing sew(1e-5);
    for (size_t p = 0; p < pieces.size(); ++p) {
      auto [a, b] = pieces[p];
      BRepOffsetAPI_ThruSections loft(true, false, 1e-6);
      loft.CheckCompatibility(false);
      bool first = p == 0, last = p + 1 == pieces.size();
      if (first && point_[0]) loft.AddVertex(BRepBuilderAPI_MakeVertex(pointAt(0)).Vertex());
      size_t arcAt = a;
      for (size_t i = a; i <= b; ++i)
        if (!skip[i]) loft.AddWire(wires[i]);
      if (last && point_[1]) loft.AddVertex(BRepBuilderAPI_MakeVertex(pointAt(path_.count())).Vertex());
      loft.Build();
      if (!loft.IsDone()) {
        *err = bad;
        return false;
      }
      TopoDS_Shape tool = loft.Shape();
      TopoDS_Shape blend = loft.GeneratedFace(arcs[arcAt]);
      if (BRepClass3d_SolidClassifier sc(tool); (sc.PerformInfinitePoint(1e-6), sc.State() == TopAbs_IN)) tool.Reverse();
      std::vector<TopoDS_Shape> faces;
      if (!blend.IsNull()) faces.push_back(blend);
      for (int k = 0; k < 2; ++k) {
        if (k ? !last : !first) continue;
        auto trim = [&](const TopoDS_Shape& half, bool common) {
          std::unique_ptr<BRepAlgoAPI_BooleanOperation> cut;
          if (common) cut = std::make_unique<BRepAlgoAPI_Common>(tool, half);
          else cut = std::make_unique<BRepAlgoAPI_Cut>(tool, half);
          if (!cut->IsDone()) return false;
          std::vector<TopoDS_Shape> next;
          for (auto& x : faces) {
            const TopTools_ListOfShape& m = cut->Modified(x);
            if (m.IsEmpty() && !cut->IsDeleted(x)) next.push_back(x);
            for (TopTools_ListIteratorOfListOfShape it(m); it.More(); it.Next()) next.push_back(it.Value());
          }
          faces = next;
          tool = cut->Shape();
          return true;
        };
        if (!over_[k].IsNull()) {
          gp_Vec up = rbNormalAt(over_[k], pointAt(k ? path_.count() : 0));
          if (!trim(BRepPrimAPI_MakePrism(levelOf(over_[k], size), up * (4 * r_)).Shape(), true)) {
            *err = bad;
            return false;
          }
        }
        for (auto& f : caps_[k]) {
          gp_Pnt at = pointAt(k ? path_.count() : 0), x;
          gp_Vec t;
          path_.eval(k ? path_.count() : 0, x, t);
          if (!k) t.Reverse();
          double lean = t.Dot(rbNormalAt(f, at));
          if (inner_ ? lean < 1e-3 : lean > -1e-3) continue;  // runs into material (air)
          bool inside = true;
          TopoDS_Shape half = behind(f, size, at, inside);
          if (half.IsNull()) {
            *err = "ребро упирается в сложную грань";
            return false;
          }
          if (!trim(half, inside == inner_)) {
            *err = bad;
            return false;
          }
        }
      }
      TopExp_Explorer solids(tool, TopAbs_SOLID);
      if (!solids.More()) continue;  // the whole piece was past the end
      int item = std::clamp((int)st_[(a + b) / 2].s, 0, path_.count() - 1);
      for (; solids.More(); solids.Next()) out.tools.push_back(solids.Current());
      for (auto& x : faces) out.arcs.push_back({x, path_.items[item].edge});
      for (TopExp_Explorer x(tool, TopAbs_FACE); x.More(); x.Next())
        if (!((!last || path_.closed) && x.Current().IsSame(loft.LastShape())) &&
            !((!first || path_.closed) && x.Current().IsSame(loft.FirstShape())))
          sew.Add(x.Current());
    }
    if (out.tools.empty()) {
      *err = bad;
      return false;
    }
    // One solid instead of several that touch: fewer faces for the boolean.
    if (out.tools.size() > 1) {
      sew.Perform();
      TopoDS_Shape sh = sew.SewedShape();
      TopExp_Explorer x(sh, TopAbs_SHELL);
      if (x.More()) {
        TopoDS_Shell shell = TopoDS::Shell(x.Current());
        x.Next();
        if (!x.More() && BRep_Tool::IsClosed(shell)) {
          TopoDS_Solid one = BRepBuilderAPI_MakeSolid(shell).Solid();
          BRepLib::OrientClosedSolid(one);
          if (BRepCheck_Analyzer(one).IsValid()) {
            out.tools = {one};
            for (auto& [f, i] : out.arcs)
              if (sew.IsModifiedSubShape(f)) f = sew.ModifiedSubShape(f);
          }
        }
      }
    }
    // Later tries glue borders that nearly coincide.
    for (double fuzzy : {1e-5, 1e-4}) {
      if (inner_) out.bop = std::make_unique<BRepAlgoAPI_Fuse>();
      else out.bop = std::make_unique<BRepAlgoAPI_Cut>();
      TopTools_ListOfShape args, tl;
      args.Append(body_);
      for (auto& t : out.tools) tl.Append(t);
      out.bop->SetArguments(args);
      out.bop->SetNonDestructive(true);  // the body also lives in the cache of the feature before
      out.bop->SetTools(tl);
      out.bop->SetRunParallel(true);
      if (fuzzy > 0) out.bop->SetFuzzyValue(fuzzy);
      out.bop->Build();
      if (out.bop->IsDone() && good(out.bop->Shape(), out.tools, &out.volume)) return true;
    }
    *err = "булева операция не удалась";
    return false;
  }
  double bend(int w) const {
    gp_Pnt p;
    gp_Vec a, b;
    path_.d1(w - 1, 1, p, a);
    path_.d1(w, 0, p, b);
    return a.Angle(b);
  }

  // The ball's surface is the border of the result and nothing else changed.
  bool good(const TopoDS_Shape& s, const std::vector<TopoDS_Shape>& tools, double* volume) const {
    if (!BRepCheck_Analyzer(s).IsValid()) return false;
    int solids = 0, before = 0;
    for (TopExp_Explorer x(s, TopAbs_SOLID); x.More(); x.Next()) ++solids;
    for (TopExp_Explorer x(body_, TopAbs_SOLID); x.More(); x.Next()) ++before;
    if (solids != before) return false;
    double m0, m1, tool = 0;
    if (!rbMeshVolume(body_, 2e-3 * r_, &m0) || !rbMeshVolume(s, 2e-3 * r_, &m1)) return false;
    for (auto& t : tools) {
      double v;
      if (!rbMeshVolume(t, 2e-3 * r_, &v)) return false;
      tool += std::abs(v);
    }
    *volume = m1;
    double change = inner_ ? m1 - m0 : m0 - m1;
    if (change < 0.1 * tool || change > 1.05 * tool) return false;
    BRepClass3d_SolidClassifier cl(s);
    double eps = 0.01 * r_;
    for (auto& q : st_) {
      if (q.s < 0.02 || q.s > path_.count() - 0.02) continue;
      gp_Vec m = gp_Vec(q.c, q.pa) + gp_Vec(q.c, q.pb);
      m.Normalize();
      double deep = r_ - (q.pa.Distance(q.pb) / 2);  // sagitta-like size of the section
      if (q.pa.Distance(q.pb) < 0.2 * r_ || deep < -r_) continue;
      gp_Pnt air = q.c.Translated(m * (r_ - eps)), mat = q.c.Translated(m * (r_ + eps));
      if (past(0, air) > -eps || past(1, air) > -eps) continue;
      bool cut = false;  // not above the flat side
      for (auto& f : over_) {
        if (f.IsNull()) continue;
        double u, w;
        ElSLib::Parameters(BRepAdaptor_Surface(f, false).Plane(), mat, u, w);
        cut |= BRepClass_FaceClassifier(f, gp_Pnt2d(u, w), 2 * eps).State() != TopAbs_IN;
      }
      if (cut) continue;
      cl.Perform(air, 1e-7);
      if (cl.State() != (inner_ ? TopAbs_OUT : TopAbs_IN)) return false;
      cl.Perform(mat, 1e-7);
      if (cl.State() != (inner_ ? TopAbs_IN : TopAbs_OUT)) return false;
    }
    return true;
  }
};
