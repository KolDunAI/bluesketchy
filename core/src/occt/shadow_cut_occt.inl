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
static ScLoop scLoop(const TopoDS_Wire& w, const TopoDS_Face& f, const Frame& fr) {
  ScLoop L;
  L.wire = w;
  for (BRepTools_WireExplorer ex(w, f); ex.More(); ex.Next()) {
    BRepAdaptor_Curve c(ex.Current());
    std::vector<gp_Pnt> pts;
    if (c.GetType() == GeomAbs_Line) {
      pts = {c.Value(c.FirstParameter()), c.Value(c.LastParameter())};
    } else {
      GCPnts_TangentialDeflection d(c, 0.2, 0.05);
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

// Solids "area seen from the light", from s0 to s1 of the way to the plane.
static TopoDS_Shape scCone(const TopoDS_Shape& area, const gp_Pnt& L, double s0, double s1) {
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
      bb.Add(shell, f);
    }
    if (curved) {
      BRepBuilderAPI_Sewing sew(1e-6);
      for (TopoDS_Iterator it(shell); it.More(); it.Next()) sew.Add(it.Value());
      sew.Perform();
      TopExp_Explorer sh(sew.SewedShape(), TopAbs_SHELL);
      if (!sh.More()) throw Standard_Failure("конус тени не замкнут");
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

bool shadowCut(const ShadowCutIn& in, ShadowCutOut* out, std::string* err) override {
  try {
    auto T0 = std::chrono::steady_clock::now();
    auto lap = [&](const char* n) {
      if (std::getenv("BS_SC_TIME"))
        std::fprintf(stderr, "%s %.2fs\n", n, std::chrono::duration<double>(std::chrono::steady_clock::now() - T0).count());
    };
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
    // How far down the rays the body goes, and where its points fall on the plane.
    double s1 = 0, rect[4] = {1e300, 1e300, -1e300, -1e300};
    const double far = 60 * std::abs(H);
    auto hit = [&](const gp_Pnt& p) {
      double w[3] = {p.X() - L.X(), p.Y() - L.Y(), p.Z() - L.Z()}, dn = 0, du = 0, dv = 0, lu = 0, lv = 0;
      for (int k = 0; k < 3; ++k) {
        dn += w[k] * fr.n[k], du += w[k] * fr.x[k], dv += w[k] * fr.y[k];
        lu += (in.light[k] - fr.o[k]) * fr.x[k], lv += (in.light[k] - fr.o[k]) * fr.y[k];
      }
      double t = -dn / H;  // 0 at the light, 1 on the plane
      s1 = std::max(s1, t);
      t = std::clamp(t, 1e-4, 1.0);
      double u = std::clamp(du / t, -far, far), v = std::clamp(dv / t, -far, far);
      rect[0] = std::min(rect[0], lu + u), rect[1] = std::min(rect[1], lv + v);
      rect[2] = std::max(rect[2], lu + u), rect[3] = std::max(rect[3], lv + v);
    };
    for (int c = 0; c < 8; ++c) {
      gp_Pnt p(c & 1 ? std::min(hi[0], bb[3]) : std::max(lo[0], bb[0]), c & 2 ? std::min(hi[1], bb[4]) : std::max(lo[1], bb[1]),
               c & 4 ? std::min(hi[2], bb[5]) : std::max(lo[2], bb[2]));
      hit(p);
    }
    if (s1 <= 1e-4) return *err = "Свет не проходит через тело к плоскости тени: источник должен быть с другой стороны тела", false;
    s1 = std::min(1.0, s1 * 1.01 + 1e-3);
    ScLoop dummy;
    for (TopExp_Explorer x(S(in.faces), TopAbs_VERTEX); x.More(); x.Next()) {
      gp_Pnt p = BRep_Tool::Pnt(TopoDS::Vertex(x.Current()));
      double u = 0, v = 0, w[3] = {p.X() - fr.o[0], p.Y() - fr.o[1], p.Z() - fr.o[2]};
      for (int k = 0; k < 3; ++k) u += w[k] * fr.x[k], v += w[k] * fr.y[k];
      rect[0] = std::min(rect[0], u), rect[1] = std::min(rect[1], v), rect[2] = std::max(rect[2], u), rect[3] = std::max(rect[3], v);
    }
    double pad = 1 + 0.02 * std::max(rect[2] - rect[0], rect[3] - rect[1]);
    rect[0] -= pad, rect[1] -= pad, rect[2] += pad, rect[3] += pad;

    TopoDS_Shape area = scRegion(S(in.faces), fr, in.around, rect);
    lap("region");
    double R = 0;
    for (TopExp_Explorer x(area, TopAbs_VERTEX); x.More(); x.Next())
      R = std::max(R, L.Distance(BRep_Tool::Pnt(TopoDS::Vertex(x.Current()))));
    double s0 = std::clamp(0.9 * D / R, 1e-4, 0.5 * s1);
    TopoDS_Shape cone = scCone(area, L, s0, s1);
    lap("cone");
    if (std::getenv("BS_SC_TIME")) std::fprintf(stderr, "cone valid %d vol %g\n", BRepCheck_Analyzer(cone).IsValid(), solidVolume(cone));

    BOPAlgo_CellsBuilder cb;
    TopTools_ListOfShape args, none, takeR, avoidT, avoidZ, justB, bt;
    args.Append(body);
    args.Append(cone);
    TopoDS_Shape zoneBox;
    if (zone) args.Append(zoneBox = scBox(lo, hi));
    cb.SetArguments(args);
    cb.SetRunParallel(true);
    cb.Perform();
    lap("cells");
    if (cb.HasErrors()) return *err = "Вырез не построен: упростите область тени", false;
    justB.Append(body);
    avoidT.Append(cone);
    cb.AddToResult(justB, avoidT, 1);
    if (zone) {
      bt.Append(body);
      bt.Append(cone);
      avoidZ.Append(zoneBox);
      cb.AddToResult(bt, avoidZ, 1);
    }
    cb.RemoveInternalBoundaries();
    lap("cut");
    TopoDS_Shape cut = cb.Shape();
    out->body = make(cut, std::vector<std::string>(faceCount(make(cut, {})), "x"));
    if (std::getenv("BS_SC_TIME")) {
      int n = 0;
      for (TopExp_Explorer x(cut, TopAbs_SOLID); x.More(); x.Next()) ++n;
      std::fprintf(stderr, "solids %d vol %g of %g valid %d faces %d\n", n, solidVolume(cut), solidVolume(body), BRepCheck_Analyzer(cut).IsValid(), faceCount(out->body));
    }
    return true;
  } catch (const Standard_Failure& e) {
    *err = what(e);
    return false;
  }
}
