// Cutting a body with light: part of OcctKernel (kernel_occt.cpp includes this
// file inside the class). See geom::ShadowCutIn and docs/ffi-api.md, "Вырез тенью".
//
// Everything is exact B-rep: a planar region seen from the light is a cone with
// its apex in the light, so its walls are planes (straight edges) or ruled
// surfaces (curved edges) through the light.

// ---- planar loops of the profile, in plane coordinates
struct ScLoop {
  TopoDS_Wire wire;
  std::vector<gp_Pnt2d> poly;
};
static double scArea(const std::vector<gp_Pnt2d>& p) {
  double a = 0;
  for (size_t i = 0, n = p.size(); i < n; ++i) a += p[i].X() * p[(i + 1) % n].Y() - p[(i + 1) % n].X() * p[i].Y();
  return a / 2;
}
static bool scInside(const std::vector<gp_Pnt2d>& p, const gp_Pnt2d& q) {
  bool in = false;
  for (size_t i = 0, n = p.size(), j = n - 1; i < n; j = i++)
    if ((p[i].Y() > q.Y()) != (p[j].Y() > q.Y()) &&
        q.X() < (p[j].X() - p[i].X()) * (q.Y() - p[i].Y()) / (p[j].Y() - p[i].Y()) + p[i].X())
      in = !in;
  return in;
}
static ScLoop scLoop(const TopoDS_Wire& w, const TopoDS_Face& f, const Frame& fr, double angular = 0.2,
                     double tol = 0.05) {
  ScLoop L;
  L.wire = w;
  for (BRepTools_WireExplorer ex(w, f); ex.More(); ex.Next()) {
    BRepAdaptor_Curve c(ex.Current());
    std::vector<gp_Pnt> pts;
    if (c.GetType() == GeomAbs_Line) {
      pts = {c.Value(c.FirstParameter()), c.Value(c.LastParameter())};
    } else {
      GCPnts_TangentialDeflection d(c, angular, tol);
      for (int i = 1; i <= d.NbPoints(); ++i) pts.push_back(d.Value(i));
    }
    if (ex.Current().Orientation() == TopAbs_REVERSED) std::reverse(pts.begin(), pts.end());
    for (size_t i = 0; i + 1 < pts.size(); ++i) {
      double v[3] = {pts[i].X() - fr.o[0], pts[i].Y() - fr.o[1], pts[i].Z() - fr.o[2]};
      L.poly.push_back(gp_Pnt2d(v[0] * fr.x[0] + v[1] * fr.x[1] + v[2] * fr.x[2],
                                v[0] * fr.y[0] + v[1] * fr.y[1] + v[2] * fr.y[2]));
    }
  }
  return L;
}
static TopoDS_Face scFace(const gp_Pln& pln, const TopoDS_Wire& outer, const std::vector<TopoDS_Wire>& holes) {
  BRepBuilderAPI_MakeFace mf(pln, outer, true);
  for (auto& h : holes) mf.Add(h);
  if (!mf.IsDone()) throw Standard_Failure("не удалось построить область тени");
  ShapeFix_Face fix(mf.Face());
  fix.FixOrientation();
  return fix.Face();
}

// The selected faces, or (complement) everything around them inside `rect`
// (u0 v0 u1 v1 in the plane). Loops that do not touch are regrouped without a
// boolean operation; pictures with thousands of lines need that.
static TopoDS_Shape scRegion(const TopoDS_Shape& faces, const Frame& fr, bool complement, const double rect[4]) {
  gp_Ax3 ax(gp_Pnt(fr.o[0], fr.o[1], fr.o[2]), gp_Dir(fr.n[0], fr.n[1], fr.n[2]), gp_Dir(fr.x[0], fr.x[1], fr.x[2]));
  gp_Pln pln(ax);
  std::vector<ScLoop> loops;
  int nFaces = 0;
  for (TopExp_Explorer f(faces, TopAbs_FACE); f.More(); f.Next(), ++nFaces)
    for (TopExp_Explorer w(f.Current(), TopAbs_WIRE); w.More(); w.Next())
      loops.push_back(scLoop(TopoDS::Wire(w.Current()), TopoDS::Face(f.Current()), fr));
  if (nFaces == 1 && !complement) return faces;
  // Do any two loops share a corner? (Regions next to each other.)
  bool touch = false;
  {
    std::map<std::pair<long long, long long>, size_t> seen;
    for (size_t i = 0; i < loops.size() && !touch; ++i)
      for (auto& p : loops[i].poly) {
        std::pair<long long, long long> k{std::llround(p.X() * 1e4), std::llround(p.Y() * 1e4)};
        auto it = seen.emplace(k, i).first;
        if (it->second != i) {
          touch = true;
          break;
        }
      }
  }
  auto rectWire = [&] {
    BRepBuilderAPI_MakePolygon mp;
    for (auto [u, v] : {std::pair{rect[0], rect[1]}, {rect[2], rect[1]}, {rect[2], rect[3]}, {rect[0], rect[3]}})
      mp.Add(toW(fr, u, v));
    mp.Close();
    return mp.Wire();
  };
  if (touch) {  // general case: let OCCT merge the areas
    TopoDS_Shape all;
    TopTools_ListOfShape args, tools;
    int k = 0;
    for (TopExp_Explorer f(faces, TopAbs_FACE); f.More(); f.Next(), ++k) (k ? tools : args).Append(f.Current());
    if (tools.IsEmpty()) {
      all = args.First();
    } else {
      BRepAlgoAPI_Fuse fu;
      fu.SetArguments(args);
      fu.SetTools(tools);
      fu.Build();
      if (!fu.IsDone()) throw Standard_Failure("не удалось объединить области тени");
      all = unify(fu.Shape());
    }
    if (!complement) return all;
    BRepAlgoAPI_Cut cu(scFace(pln, rectWire(), {}), all);
    if (!cu.IsDone()) throw Standard_Failure("не удалось построить область тени");
    return cu.Shape();
  }
  if (!complement) return faces;
  // Depth of every loop: loops at an even depth start a selected area, at an
  // odd depth a hole in it. The complement is the rectangle and all holes,
  // each without the selected areas right inside.
  const size_t n = loops.size();
  std::vector<std::array<double, 4>> bb(n);
  std::vector<double> area(n);
  for (size_t i = 0; i < n; ++i) {
    bb[i] = {1e300, 1e300, -1e300, -1e300};
    for (auto& p : loops[i].poly) {
      bb[i][0] = std::min(bb[i][0], p.X()), bb[i][1] = std::min(bb[i][1], p.Y());
      bb[i][2] = std::max(bb[i][2], p.X()), bb[i][3] = std::max(bb[i][3], p.Y());
    }
    area[i] = std::abs(scArea(loops[i].poly));
  }
  std::vector<int> parent(n, -1), depth(n, 0);
  std::vector<size_t> order(n);
  for (size_t i = 0; i < n; ++i) order[i] = i;
  std::sort(order.begin(), order.end(), [&](size_t a, size_t b) { return area[a] > area[b]; });
  for (size_t a = 0; a < n; ++a) {
    size_t i = order[a];
    const gp_Pnt2d& q = loops[i].poly[0];
    for (size_t b = a; b-- > 0;) {  // the smallest loop around it
      size_t j = order[b];
      if (q.X() < bb[j][0] || q.X() > bb[j][2] || q.Y() < bb[j][1] || q.Y() > bb[j][3]) continue;
      if (!scInside(loops[j].poly, q)) continue;
      parent[i] = (int)j;
      depth[i] = depth[j] + 1;
      break;
    }
  }
  BRep_Builder bb2;
  TopoDS_Compound out;
  bb2.MakeCompound(out);
  auto childrenOf = [&](int p) {
    std::vector<TopoDS_Wire> h;
    for (size_t i = 0; i < n; ++i)
      if (parent[i] == p) h.push_back(loops[i].wire);
    return h;
  };
  bb2.Add(out, scFace(pln, rectWire(), childrenOf(-1)));
  for (size_t i = 0; i < n; ++i)
    if (depth[i] % 2 == 1) bb2.Add(out, scFace(pln, TopoDS::Wire(loops[i].wire.Oriented(TopAbs_FORWARD)), childrenOf((int)i)));
  return out;
}

// The same area with every curve replaced by chords no further than `tol` from
// it. Null: there are no curves.
static TopoDS_Shape scFacet(const TopoDS_Shape& area, const Frame& fr, double tol) {
  bool curved = false;
  for (TopExp_Explorer x(area, TopAbs_EDGE); x.More() && !curved; x.Next())
    curved = BRepAdaptor_Curve(TopoDS::Edge(x.Current())).GetType() != GeomAbs_Line;
  if (!curved) return TopoDS_Shape();
  gp_Pln pln(gp_Ax3(gp_Pnt(fr.o[0], fr.o[1], fr.o[2]), gp_Dir(fr.n[0], fr.n[1], fr.n[2]), gp_Dir(fr.x[0], fr.x[1], fr.x[2])));
  std::vector<TopoDS_Shape> out;
  for (TopExp_Explorer fx(area, TopAbs_FACE); fx.More(); fx.Next()) {
    const TopoDS_Face& f = TopoDS::Face(fx.Current());
    const TopoDS_Wire outer = BRepTools::OuterWire(f);
    TopoDS_Wire rim;
    std::vector<TopoDS_Wire> holes;
    for (TopExp_Explorer w(f, TopAbs_WIRE); w.More(); w.Next()) {
      ScLoop l = scLoop(TopoDS::Wire(w.Current()), f, fr, 0.7, tol);
      BRepBuilderAPI_MakePolygon mp;
      for (auto& p : l.poly) mp.Add(toW(fr, p.X(), p.Y()));
      mp.Close();
      if (w.Current().IsSame(outer)) rim = mp.Wire();
      else holes.push_back(mp.Wire());
    }
    out.push_back(scFace(pln, rim, holes));
  }
  return scCompound(out);
}

// Solids "area seen from the light", from s0 to s1 of the way to the plane.
// `names`: which profile edge every side wall comes from.
static TopoDS_Shape scCone(const TopoDS_Shape& area, const gp_Pnt& L, double s0, double s1,
                           const std::vector<std::pair<TopoDS_Shape, std::string>>& tags, const std::string& prefix,
                           std::vector<std::pair<TopoDS_Shape, std::string>>* names) {
  std::map<const void*, std::string> tagOf;
  for (auto& t : tags) tagOf[&*t.first.TShape()] = t.second;
  BRep_Builder bb;
  TopoDS_Compound out;
  bb.MakeCompound(out);
  auto scaled = [&](const TopoDS_Shape& s, double k) {
    gp_Trsf t;
    t.SetScale(L, k);
    return BRepBuilderAPI_Transform(s, t, true).Shape();
  };
  for (TopExp_Explorer fx(area, TopAbs_FACE); fx.More(); fx.Next()) {
    TopoDS_Shape a = scaled(fx.Current(), s0), b = scaled(fx.Current(), s1);
    TopTools_IndexedMapOfShape va, vb, ea, eb;
    TopExp::MapShapes(a, TopAbs_VERTEX, va);
    TopExp::MapShapes(b, TopAbs_VERTEX, vb);
    TopExp::MapShapes(a, TopAbs_EDGE, ea);
    TopExp::MapShapes(b, TopAbs_EDGE, eb);
    TopTools_IndexedMapOfShape src;
    TopExp::MapShapes(fx.Current(), TopAbs_EDGE, src);
    // Which way the far cap walks each of its edges: the side wall must walk it back.
    TopTools_MapOfShape fwd;
    for (TopExp_Explorer x(b, TopAbs_EDGE); x.More(); x.Next())
      if (x.Current().Orientation() == TopAbs_FORWARD) fwd.Add(x.Current());
    if (va.Extent() != vb.Extent() || ea.Extent() != eb.Extent()) throw Standard_Failure("конус тени не построен");
    std::vector<TopoDS_Edge> rail(va.Extent() + 1);
    for (int i = 1; i <= va.Extent(); ++i) {
      BRepBuilderAPI_MakeEdge me(TopoDS::Vertex(va(i).Oriented(TopAbs_FORWARD)), TopoDS::Vertex(vb(i).Oriented(TopAbs_FORWARD)));
      if (!me.IsDone()) throw Standard_Failure("конус тени не построен");
      rail[i] = me.Edge();
    }
    bool curved = false;
    TopoDS_Shell shell;
    bb.MakeShell(shell);
    bb.Add(shell, a.Reversed());
    bb.Add(shell, b);
    for (int i = 1; i <= ea.Extent(); ++i) {
      TopoDS_Edge e0 = TopoDS::Edge(ea(i).Oriented(TopAbs_FORWARD)), e1 = TopoDS::Edge(eb(i).Oriented(TopAbs_FORWARD));
      TopoDS_Vertex p, q;
      TopExp::Vertices(e0, p, q);
      const TopoDS_Edge &rp = rail[va.FindIndex(p)], &rq = rail[va.FindIndex(q)];
      BRepAdaptor_Curve c(e1);
      TopoDS_Face f;
      if (c.GetType() == GeomAbs_Line) {
        gp_Pnt A = c.Value(c.FirstParameter()), B = c.Value(c.LastParameter());
        gp_Vec n = gp_Vec(L, A).Crossed(gp_Vec(L, B));
        if (n.Magnitude() < 1e-14) throw Standard_Failure("источник света лежит в плоскости тени");
        TopoDS_Wire w;
        bb.MakeWire(w);
        bb.Add(w, e0);
        bb.Add(w, rq);
        bb.Add(w, e1.Reversed());
        bb.Add(w, rp.Reversed());
        w.Closed(true);
        f = BRepBuilderAPI_MakeFace(gp_Pln(A, gp_Dir(n)), w, true).Face();
      } else {
        f = BRepFill::Face(e0, e1);  // ruled surface; its rails are new edges, sewn below
        curved = true;
      }
      for (TopExp_Explorer x(f, TopAbs_EDGE); x.More(); x.Next())
        if (x.Current().IsSame(e1) && (x.Current().Orientation() == TopAbs_FORWARD) == fwd.Contains(e1)) {
          f.Reverse();
          break;
        }
      auto t = i <= src.Extent() ? tagOf.find(&*src(i).TShape()) : tagOf.end();
      names->push_back({f, prefix + (t == tagOf.end() ? "c0" : t->second)});
      bb.Add(shell, f);
    }
    if (curved) {
      BRepBuilderAPI_Sewing sew(1e-6);
      for (TopoDS_Iterator it(shell); it.More(); it.Next()) sew.Add(it.Value());
      sew.Perform();
      TopExp_Explorer sh(sew.SewedShape(), TopAbs_SHELL);
      if (!sh.More()) throw Standard_Failure("конус тени не замкнут");
      for (auto& nm : *names)
        if (sew.IsModified(nm.first)) nm.first = sew.Modified(nm.first);
      shell = TopoDS::Shell(sh.Current());
    }
    shell.Closed(true);
    TopoDS_Solid so = BRepBuilderAPI_MakeSolid(shell);
    BRepLib::OrientClosedSolid(so);
    bb.Add(out, so);
  }
  return out;
}

static TopoDS_Shape scBox(const double lo[3], const double hi[3]) {
  return BRepPrimAPI_MakeBox(gp_Pnt(lo[0], lo[1], lo[2]), gp_Pnt(hi[0], hi[1], hi[2])).Shape();
}
static std::vector<TopoDS_Shape> scSolids(const TopoDS_Shape& s) {
  std::vector<TopoDS_Shape> r;
  if (!s.IsNull())
    for (TopExp_Explorer x(s, TopAbs_SOLID); x.More(); x.Next()) r.push_back(x.Current());
  return r;
}
static TopoDS_Shape scCompound(const std::vector<TopoDS_Shape>& v) {
  BRep_Builder bb;
  TopoDS_Compound c;
  bb.MakeCompound(c);
  for (auto& s : v) bb.Add(c, s);
  return c;
}
template <class Op>
static std::unique_ptr<Op> scBool(const TopoDS_Shape& a, const std::vector<TopoDS_Shape>& tools, bool parallel = true) {
  auto op = std::make_unique<Op>();
  TopTools_ListOfShape A, B;
  A.Append(a);
  for (auto& t : tools) B.Append(t);
  op->SetArguments(A);
  op->SetTools(B);
  op->SetRunParallel(parallel);
  op->Build();
  if (!op->IsDone()) throw Standard_Failure("булева операция не удалась");
  return op;
}
static std::vector<overhang::Tri> scTris(const TopoDS_Shape& s) {
  std::vector<overhang::Tri> out;
  if (s.IsNull()) return out;
  BRepMesh_IncrementalMesh(s, 0.05, false, 0.3, false);
  for (TopExp_Explorer x(s, TopAbs_FACE); x.More(); x.Next()) {
    TopLoc_Location loc;
    Handle(Poly_Triangulation) t = BRep_Tool::Triangulation(TopoDS::Face(x.Current()), loc);
    if (t.IsNull()) continue;
    gp_Trsf tr = loc.Transformation();
    for (int i = 1; i <= t->NbTriangles(); ++i) {
      int v[3];
      t->Triangle(i).Get(v[0], v[1], v[2]);
      if (x.Current().Orientation() == TopAbs_REVERSED) std::swap(v[1], v[2]);
      overhang::Tri q;
      for (int k = 0; k < 3; ++k) {
        gp_Pnt p = t->Node(v[k]).Transformed(tr);
        q.p[k] = {p.X(), p.Y(), p.Z()};
      }
      out.push_back(q);
    }
  }
  return out;
}
// A flat bar of thickness `w` along p..q whose plane goes through `through`
// (seen from there it is only a thin line). `deep`: how far it reaches to both
// sides of p..q inside that plane.
static TopoDS_Shape scFin(const gp_Pnt& p, const gp_Pnt& q, const gp_Pnt& through, double w, double deep,
                          double extP) {
  gp_Vec along(p, q), ray(through, gp_Pnt((p.XYZ() + q.XYZ()) / 2));
  if (along.Magnitude() < 1e-6 || ray.Magnitude() < 1e-6) return TopoDS_Shape();
  along.Normalize();
  gp_Vec n = along.Crossed(ray.Normalized());
  if (n.Magnitude() < 1e-3) n = along.Crossed(std::abs(along.X()) < 0.9 ? gp_Vec(1, 0, 0) : gp_Vec(0, 1, 0));
  n.Normalize();
  gp_Vec side = n.Crossed(along);
  double len = p.Distance(q) + extP + w;
  gp_Pnt o = p.Translated(along * -extP + side * -deep + n * (-w / 2));
  return BRepPrimAPI_MakeBox(gp_Ax2(o, gp_Dir(n), gp_Dir(along)), len, 2 * deep, w).Shape();
}

bool shadowCut(const ShadowCutIn& in, ShadowCutOut* out, std::string* err) override {
  try {
    const TopoDS_Shape& body = S(in.body);
    const Frame& fr = in.plane;
    const gp_Pnt L(in.light[0], in.light[1], in.light[2]);
    // Height of the light over the plane; the frame normal may point either way.
    double H = 0;
    for (int k = 0; k < 3; ++k) H += (in.light[k] - fr.o[k]) * fr.n[k];
    if (std::abs(H) < 1e-3) return *err = "Источник света лежит в плоскости тени: поднимите его над ней", false;
    {
      BRepClass3d_SolidClassifier cl(body, L, 1e-6);
      if (cl.State() == TopAbs_IN) return *err = "Источник света внутри материала: ему нужно свободное место", false;
    }
    BRepExtrema_DistShapeShape ds(BRepBuilderAPI_MakeVertex(L).Vertex(), body);
    double D = ds.IsDone() ? ds.Value() : 0;
    if (D < 0.01) return *err = "Источник света касается тела", false;

    // The part of the body that may be cut.
    double bb[6], lo[3], hi[3];
    bbox(in.body, bb);
    bool zone = false;
    for (int k = 0; k < 3; ++k) {
      double pad = 1 + 0.01 * (bb[3 + k] - bb[k]);
      lo[k] = in.keepLo[k] > 0 ? bb[k] + in.keepLo[k] : bb[k] - pad;
      hi[k] = in.keepHi[k] > 0 ? bb[3 + k] - in.keepHi[k] : bb[3 + k] + pad;
      zone |= in.keepLo[k] > 0 || in.keepHi[k] > 0;
      if (hi[k] - lo[k] < 1e-3) return *err = "Нетронутые зоны закрывают всё тело: уменьшите отступы", false;
    }
    // How maxReach down the rays the body goes, and where its points fall on the
    // plane. Rays almost parallel to the plane (60 heights away) are left out.
    double s1 = 0, rect[4] = {1e300, 1e300, -1e300, -1e300}, lu = 0, lv = 0;
    // Not "far"/"near": windows.h defines them as macros.
    const double maxReach = 60 * std::abs(H);
    for (int k = 0; k < 3; ++k) lu += (in.light[k] - fr.o[k]) * fr.x[k], lv += (in.light[k] - fr.o[k]) * fr.y[k];
    auto grow = [&](double u, double v) {
      rect[0] = std::min(rect[0], u), rect[1] = std::min(rect[1], v);
      rect[2] = std::max(rect[2], u), rect[3] = std::max(rect[3], v);
    };
    for (int c = 0; c < 8; ++c) {
      double w[3], dn = 0, du = 0, dv = 0;
      for (int k = 0; k < 3; ++k) {
        w[k] = (c >> k & 1 ? std::min(hi[k], bb[3 + k]) : std::max(lo[k], bb[k])) - in.light[k];
        dn += w[k] * fr.n[k], du += w[k] * fr.x[k], dv += w[k] * fr.y[k];
      }
      double t = -dn / H;  // 0 at the light, 1 on the plane
      s1 = std::max(s1, t);
      t = std::clamp(t, 1e-4, 1.0);
      grow(lu + std::clamp(du / t, -maxReach, maxReach), lv + std::clamp(dv / t, -maxReach, maxReach));
    }
    if (s1 <= 1e-4) return *err = "Тело не стоит между источником света и плоскостью тени", false;
    s1 = std::min(1.0, s1 * 1.01 + 1e-3);
    for (TopExp_Explorer x(S(in.faces), TopAbs_VERTEX); x.More(); x.Next()) {
      gp_Pnt p = BRep_Tool::Pnt(TopoDS::Vertex(x.Current()));
      double u = 0, v = 0, w[3] = {p.X() - fr.o[0], p.Y() - fr.o[1], p.Z() - fr.o[2]};
      for (int k = 0; k < 3; ++k) u += w[k] * fr.x[k], v += w[k] * fr.y[k];
      grow(u, v);
    }
    double pad = 1 + 0.02 * std::max(rect[2] - rect[0], rect[3] - rect[1]);
    rect[0] -= pad, rect[1] -= pad, rect[2] += pad, rect[3] += pad;

    TopoDS_Shape area = scRegion(S(in.faces), fr, in.around, rect);
    double R = 0;
    for (TopExp_Explorer x(area, TopAbs_VERTEX); x.More(); x.Next())
      R = std::max(R, L.Distance(BRep_Tool::Pnt(TopoDS::Vertex(x.Current()))));
    // Nothing of the body is closer to the light than D: the cone starts there.
    double s0 = std::clamp(0.9 * D / R, 1e-4, 0.5 * s1);
    std::vector<std::pair<TopoDS_Shape, std::string>> coneNames;
    TopoDS_Shape cone = scCone(area, L, s0, s1, O(in.faces).edgeTags, in.tag + ".s:", &coneNames);

    // One intersection of body, cone and cutting zone gives both the rest and the waste.
    BOPAlgo_CellsBuilder cb;
    TopTools_ListOfShape args, none, onlyBody, onlyCone, waste, zoneList;
    args.Append(body);
    args.Append(cone);
    onlyBody.Append(body);
    onlyCone.Append(cone);
    waste.Append(body);
    waste.Append(cone);
    if (zone) {
      TopoDS_Shape zoneBox = scBox(lo, hi);
      args.Append(zoneBox);
      zoneList.Append(zoneBox);
    }
    cb.SetArguments(args);
    cb.SetRunParallel(true);
    cb.Perform();
    if (cb.HasErrors()) return *err = "Вырез не построен: упростите область тени", false;
    cb.AddToResult(onlyBody, onlyCone, 1);
    if (zone) cb.AddToResult(waste, zoneList, 1);
    cb.RemoveInternalBoundaries();
    ShapeP cut;
    {
      NameMap nm(cb.Shape());
      nm.carry(in.body, cb);
      for (auto& [f, name] : coneNames) {
        const TopTools_ListOfShape& mods = cb.Modified(f);
        for (TopTools_ListIteratorOfListOfShape it(mods); it.More(); it.Next()) nm.set(it.Value(), name);
        if (mods.IsEmpty()) nm.set(f, name);
      }
      cut = make(cb.Shape(), nm.done(in.tag + ".keep"));
    }
    cb.RemoveAllFromResult();
    if (zone) waste.Append(zoneList.First());
    cb.AddToResult(waste, none, 2);
    cb.RemoveInternalBoundaries();
    TopoDS_Shape gone = scCompound(scSolids(cb.Shape()));
    const double vBody = solidVolume(body), vGone = std::max(0.0, solidVolume(gone));
    out->removed = vGone;
    if (vGone < 1e-6) {
      out->body = in.body;
      out->nothing = true;
      return true;
    }
    if (std::abs(std::max(0.0, solidVolume(S(cut))) + vGone - vBody) > 1e-3 + 1e-4 * vBody)
      return *err = "Вырез не построен точно: сдвиньте источник света или упростите область тени", false;
    if (in.wasteOnly) {
      out->body = make(gone, nameFaces(gone, [&](const TopoDS_Shape&) { return in.tag; }));
      return true;
    }
    if (scSolids(S(cut)).empty()) return *err = "Вырез удалил бы всё тело: проверьте область тени и нетронутые зоны", false;

    // Adds bars to the cut body where it was emptied. Returns how much was added.
    std::vector<TopoDS_Shape> placedBars;
    auto addBars = [&](const std::vector<TopoDS_Shape>& bars) {
      if (bars.empty()) return;
      placedBars.insert(placedBars.end(), bars.begin(), bars.end());
      auto st = scBool<BRepAlgoAPI_Common>(gone, bars);
      auto pieces = scSolids(st->Shape());
      if (pieces.empty()) return;
      ShapeP sp = make(st->Shape(), nameFaces(st->Shape(), [&](const TopoDS_Shape&) { return in.tag + ".bar"; }));
      auto fu = scBool<BRepAlgoAPI_Fuse>(S(cut), {S(sp)});
      NameMap nm(fu->Shape());
      nm.carry(cut, *fu);
      nm.carry(sp, *fu);
      ShapeP next = unifyNamed(fu->Shape(), nm, in.tag + ".bar");
      double was = solidVolume(S(cut)), now = solidVolume(S(next)), add = solidVolume(S(sp));
      if (now < was - 1e-3 || now > was + add + 1e-3 + 1e-4 * vBody) throw Standard_Failure("перемычки не построены");
      cut = next;
      gone = scBool<BRepAlgoAPI_Cut>(gone, bars)->Shape();
    };

    // ---- pieces that would fall out
    const size_t whole = scSolids(body).size();
    auto solids = scSolids(S(cut));
    if (solids.size() > whole && in.loose != ShadowCutIn::Keep) {
      std::vector<std::pair<double, size_t>> order;
      for (size_t i = 0; i < solids.size(); ++i) order.push_back({-solidVolume(solids[i]), i});
      std::sort(order.begin(), order.end());
      std::vector<TopoDS_Shape> mains, loose;
      for (size_t i = 0; i < order.size(); ++i) {
        const TopoDS_Shape& s = solids[order[i].second];
        if (i < whole) mains.push_back(s);
        // Crumbs thinner than a print line are dropped in any mode.
        else if (in.loose == ShadowCutIn::Bridge && -order[i].first >= in.crumb) loose.push_back(s);
        else ++out->dropped;
      }
      if (out->dropped) {
        std::vector<TopoDS_Shape> keep = mains;
        keep.insert(keep.end(), loose.begin(), loose.end());
        TopoDS_Shape c = scCompound(keep);
        TopTools_IndexedMapOfShape was;
        TopExp::MapShapes(S(cut), TopAbs_FACE, was);
        const auto names = O(cut).faceNames;
        cut = make(c, nameFaces(c, [&](const TopoDS_Shape& f) {
          int i = was.FindIndex(f);
          return i > 0 ? NameMap::baseName(names[i - 1]) : in.tag;
        }));
      }
      if (!loose.empty()) {
        // Nearest first, like growing a tree: every piece is tied to whatever is
        // already held, so the bars stay short.
        auto points = [](const TopoDS_Shape& s, size_t cap) {
          std::vector<gp_Pnt> p;
          TopTools_IndexedMapOfShape ed;
          TopExp::MapShapes(s, TopAbs_EDGE, ed);
          for (int i = 1; i <= ed.Extent(); ++i) {
            if (BRep_Tool::Degenerated(TopoDS::Edge(ed(i)))) continue;
            BRepAdaptor_Curve c(TopoDS::Edge(ed(i)));
            double a = c.FirstParameter(), b = c.LastParameter();
            int n = std::clamp((int)(c.Value(a).Distance(c.Value(b)) / 1.0), 1, 200);
            for (int k = 0; k <= n; ++k) p.push_back(c.Value(a + (b - a) * k / n));
          }
          if (p.size() > cap) {
            std::vector<gp_Pnt> q;
            for (size_t i = 0; i < cap; ++i) q.push_back(p[i * p.size() / cap]);
            p.swap(q);
          }
          return p;
        };
        struct Item {
          std::vector<gp_Pnt> pts;
          double best = 1e300;
          gp_Pnt a, b;
          bool done = false;
        };
        std::vector<Item> items(loose.size());
        std::vector<gp_Pnt> held;
        for (auto& m : mains) {
          auto p = points(m, 6000);
          held.insert(held.end(), p.begin(), p.end());
        }
        auto update = [](Item& it, const std::vector<gp_Pnt>& to) {
          for (auto& p : it.pts)
            for (auto& q : to) {
              double d = p.SquareDistance(q);
              if (d < it.best) it.best = d, it.a = p, it.b = q;
            }
        };
        // A point well inside a piece, close to `to`: middles between points of its
        // edges, as deep as the bar is thick or the deepest there is.
        auto inside = [&](const TopoDS_Shape& s, const std::vector<gp_Pnt>& p, const gp_Pnt& to, gp_Pnt* at) {
          struct Cand {
            double cost;
            gp_Pnt p;
          };
          std::vector<Cand> cs;
          const size_t step = std::max<size_t>(1, p.size() / 40);
          for (size_t i = 0; i < p.size(); i += step)
            for (size_t j = i + step; j < p.size(); j += step) {
              gp_Pnt m((p[i].XYZ() + p[j].XYZ()) / 2);
              double d = 1e300;
              for (auto& q : p) d = std::min(d, m.SquareDistance(q));
              d = std::min(std::sqrt(d), 0.6 * in.barWidth);
              if (d > 0.05 * in.barWidth) cs.push_back({m.Distance(to) - 20 * d, m});
            }
          std::sort(cs.begin(), cs.end(), [](const Cand& x, const Cand& y) { return x.cost < y.cost; });
          BRepClass3d_SolidClassifier in3(s);
          for (size_t i = 0; i < cs.size() && i < 120; ++i) {
            in3.Perform(cs[i].p, 1e-4);
            if (in3.State() == TopAbs_IN) return *at = cs[i].p, true;
          }
          return false;
        };
        for (size_t i = 0; i < items.size(); ++i) items[i].pts = points(loose[i], 150), update(items[i], held);
        std::vector<TopoDS_Shape> bars;
        for (size_t n = 0; n < items.size(); ++n) {
          Item* pick = nullptr;
          for (auto& it : items)
            if (!it.done && (!pick || it.best < pick->best)) pick = &it;
          // The bar ends inside the piece, not past it: near the height of the
          // light even a short stub draws a long line in the shadow.
          gp_Pnt end = pick->a;
          double ext = 0.3 * in.barWidth;
          if (inside(loose[pick - items.data()], pick->pts, pick->b, &end)) ext = 0;
          TopoDS_Shape bar = scFin(end, pick->b, L, in.barWidth, 0.5 * L.Distance(end), ext);
          if (!bar.IsNull()) bars.push_back(bar);
          pick->done = true;
          for (auto& it : items)
            if (!it.done) update(it, pick->pts);
        }
        addBars(bars);
      }
      size_t left = scSolids(S(cut)).size();
      out->loose = left > whole ? (int)(left - whole) : 0;
      out->bridged = std::max(0, (int)loose.size() - out->loose);
    } else if (solids.size() > whole) {
      out->loose = (int)(solids.size() - whole);
    }

    // ---- overhangs
    if (in.hang != ShadowCutIn::Ignore) {
      overhang::Axes ax(in.up);
      overhang::Options opt;
      opt.angle = in.angle;
      opt.span = in.span;
      auto look = [&] { return overhang::find(scTris(S(cut)), scTris(gone), ax, opt); };
      auto spots = look();
      out->hanging = (int)spots.size();
      auto world = [&](double a, double b, double c) {
        auto p = ax.from({a, b, c});
        return gp_Pnt(p[0], p[1], p[2]);
      };
      if (in.hang == ShadowCutIn::Bars && !spots.empty()) {
        // Upright bars under the overhang, turned edge-on to the light, not
        // further apart than what prints as a bridge. The lowest places first:
        // that is where a hanging tooth starts. A bar may uncover a new place.
        std::vector<std::array<double, 4>> placed;
        for (int round = 0; round < 3 && !spots.empty(); ++round) {
          std::vector<std::array<double, 4>> want;
          for (auto& s : spots) want.insert(want.end(), s.pts.begin(), s.pts.end());
          std::sort(want.begin(), want.end(), [](auto& x, auto& y) { return std::tie(x[3], x[0], x[1]) < std::tie(y[3], y[0], y[1]); });
          std::vector<TopoDS_Shape> bars;
          const double step = (round ? 0.3 : 0.8) * in.span;
          for (auto& w : want) {
            bool have = false;
            for (auto& q : placed)
              have |= std::hypot(q[0] - w[0], q[1] - w[1]) < step && q[2] < w[3] - 0.1 && w[2] < q[3] - 0.1 && q[3] > w[3] - step;
            if (have) continue;
            placed.push_back(w);
            TopoDS_Shape bar = scFin(world(w[0], w[1], w[2]), world(w[0], w[1], w[3]), L, in.barWidth, 0.6 * in.span, in.barWidth);
            if (!bar.IsNull()) bars.push_back(bar);
          }
          if (bars.empty()) break;
          addBars(bars);
          out->bars += (int)bars.size();
          spots = look();
        }
        out->hanging = (int)spots.size();
      } else if (in.hang == ShadowCutIn::Supports && !spots.empty()) {
        // The support is the emptied space under the overhang, pulled back by the
        // gap: up and down from the surfaces, and sideways from the walls.
        const double g = in.gap;
        struct Cell {
          double lo[3], hi[3];
        };
        auto boxOf = [&](const Cell& c, double grow) {
          gp_Vec up(world(0, 0, 0), world(0, 0, 1)), x(world(0, 0, 0), world(1, 0, 0));
          return BRepPrimAPI_MakeBox(gp_Ax2(world(c.lo[0] - grow, c.lo[1] - grow, c.lo[2] - grow), gp_Dir(up), gp_Dir(x)),
                                     c.hi[0] - c.lo[0] + 2 * grow, c.hi[1] - c.lo[1] + 2 * grow,
                                     c.hi[2] - c.lo[2] + 2 * grow).Shape();
        };
        auto faces = [](const TopoDS_Shape& s) {
          TopTools_IndexedMapOfShape m;
          TopExp::MapShapes(s, TopAbs_FACE, m);
          return m.Extent();
        };
        // The emptied space in a cell. Meeting its own shifted copies takes it
        // milliseconds a face, so a busy cell is halved and the halves are
        // worked on side by side.
        struct Job {
          Cell c;
          TopoDS_Shape piece;
          std::vector<TopoDS_Shape> got;
        };
        std::function<void(const Cell&, const std::vector<TopoDS_Shape>&, std::vector<Job>&)> split =
            [&](const Cell& c, const std::vector<TopoDS_Shape>& from, std::vector<Job>& to) {
              TopoDS_Shape big = boxOf(c, 2 * g + 0.2);
              Bnd_Box bbx;
              BRepBndLib::Add(big, bbx);
              std::vector<TopoDS_Shape> nearby;
              for (auto& s : from) {
                Bnd_Box b;
                BRepBndLib::Add(s, b);
                if (!b.IsOut(bbx)) nearby.push_back(s);
              }
              if (nearby.empty()) return;
              auto local = scSolids(scBool<BRepAlgoAPI_Common>(big, nearby)->Shape());
              int n = 0, k = 0;
              for (auto& s : local) n += faces(s);
              for (int q = 1; q < 3; ++q)
                if (c.hi[q] - c.lo[q] > c.hi[k] - c.lo[k]) k = q;
              if (n > 60 && c.hi[k] - c.lo[k] > std::max(4.0, 10 * g)) {
                Cell a = c, b = c;
                a.hi[k] = b.lo[k] = (c.lo[k] + c.hi[k]) / 2;
                split(a, local, to);
                split(b, local, to);
                return;
              }
              // A copy of its own: nothing is shared between the threads.
              for (auto& piece : local) to.push_back({c, BRepBuilderAPI_Copy(piece).Shape(), {}});
            };
        auto pull = [&](Job& job) {
          GProp_GProps gp;
          BRepGProp::VolumeProperties(job.piece, gp);
          gp_Vec up(world(0, 0, 0), world(0, 0, 1)), side = up.Crossed(gp_Vec(L, gp.CentreOfMass()));
          if (side.Magnitude() < 1e-6) side = gp_Vec(world(0, 0, 0), world(1, 0, 0));
          side.Normalize();
          TopoDS_Shape e = boxOf(job.c, 0);
          for (gp_Vec v : {up * g, up * -g, side * g, side * -g}) {
            gp_Trsf t;
            t.SetTranslation(v);
            e = scBool<BRepAlgoAPI_Common>(e, {job.piece.Moved(TopLoc_Location(t))}, false)->Shape();
            if (scSolids(e).empty()) return;
          }
          job.got = scSolids(e);
        };
        std::vector<TopoDS_Shape> parts;
        // Curved walls are taken as facets here: a support does not need them
        // exact, and a curved wall against its own shifted copy takes seconds.
        TopoDS_Shape space = gone, flat = scFacet(area, fr, 0.015 / s1);
        if (!flat.IsNull()) {
          std::vector<std::pair<TopoDS_Shape, std::string>> unused;
          space = scBool<BRepAlgoAPI_Common>(body, scSolids(scCone(flat, L, s0, s1, {}, "", &unused)))->Shape();
          if (zone) space = scBool<BRepAlgoAPI_Common>(scBox(lo, hi), scSolids(space))->Shape();
          if (!placedBars.empty()) space = scBool<BRepAlgoAPI_Cut>(space, placedBars)->Shape();
        }
        const auto waste1 = scSolids(space);
        for (auto& s : spots) {
          Cell c;
          for (int q = 0; q < 2; ++q) {  // a foot that can stand by itself
            double add = std::max(0.0, 2.0 - (s.hi[q] - s.lo[q])) / 2;
            c.lo[q] = s.lo[q] - add, c.hi[q] = s.hi[q] + add;
          }
          c.lo[2] = s.lo[2] - 1, c.hi[2] = s.hi[2] + 1;
          std::vector<Job> jobs;
          split(c, waste1, jobs);
          std::atomic<size_t> next{0};
          std::atomic<bool> failed{false};
          auto work = [&] {
            for (size_t i; !failed && (i = next++) < jobs.size();) try {
                pull(jobs[i]);
              } catch (...) {
                failed = true;
              }
          };
          std::vector<std::thread> crew;
          const size_t hands = std::min<size_t>(jobs.size(), std::clamp(std::thread::hardware_concurrency(), 1u, 8u));
          for (size_t i = 1; i < hands; ++i) crew.emplace_back(work);
          work();
          for (auto& t : crew) t.join();
          if (failed) throw Standard_Failure("поддержка не построена");
          std::vector<TopoDS_Shape> got;
          for (auto& job : jobs) got.insert(got.end(), job.got.begin(), job.got.end());
          if (got.size() > 1) {  // the halves of one support grow together again
            std::vector<TopoDS_Shape> rest(got.begin() + 1, got.end());
            got = scSolids(scBool<BRepAlgoAPI_Fuse>(got[0], rest)->Shape());
          }
          for (auto& r : got)
            if (solidVolume(r) >= in.crumb) parts.push_back(r);
        }
        if (!parts.empty()) {
          TopoDS_Shape c = unify(scCompound(parts));
          out->supports = make(c, nameFaces(c, [&](const TopoDS_Shape&) { return in.tag + ".support"; }));
          out->supportCount = (int)parts.size();
        }
      }
    }
    out->body = cut;
    return true;
  } catch (const Standard_Failure& e) {
    *err = what(e);
    return false;
  }
}
