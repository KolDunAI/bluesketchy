#include "light/tracer.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

#include "light/vec.h"

namespace bs::light {

// ------------------------------------------------------------------ BVH

namespace {
constexpr float kInf = std::numeric_limits<float>::infinity();
constexpr int kLeaf = 4;
constexpr int kDepth = 60;

float halfArea(const float* lo, const float* hi) {
  float a = hi[0] - lo[0], b = hi[1] - lo[1], c = hi[2] - lo[2];
  return a < 0 ? 0 : a * b + b * c + c * a;
}
}  // namespace

void Bvh::build(std::vector<float> triangles) {
  tris_ = std::move(triangles);
  int32_t n = (int32_t)size();
  nodes_.clear();
  order_.resize(n);
  fast_.resize((size_t)n * 9);
  if (!n) return;
  std::vector<float> box((size_t)n * 6);
  for (int32_t i = 0; i < n; ++i) {
    order_[i] = i;
    for (int k = 0; k < 3; ++k) {
      const float* t = tri(i);
      box[i * 6 + k] = std::min({t[k], t[3 + k], t[6 + k]});
      box[i * 6 + 3 + k] = std::max({t[k], t[3 + k], t[6 + k]});
    }
  }
  nodes_.reserve(n);
  split(0, n, box, 0);
  for (int32_t i = 0; i < n; ++i) {
    const float* t = tri(order_[i]);
    float* f = &fast_[(size_t)i * 9];
    for (int k = 0; k < 3; ++k) f[k] = t[k], f[3 + k] = t[3 + k] - t[k], f[6 + k] = t[6 + k] - t[k];
  }
}

int32_t Bvh::split(int32_t a, int32_t b, std::vector<float>& box, int depth) {
  int32_t id = (int32_t)nodes_.size();
  Node nd;
  float clo[3], chi[3];
  for (int k = 0; k < 3; ++k) nd.lo[k] = clo[k] = kInf, nd.hi[k] = chi[k] = -kInf;
  for (int32_t i = a; i < b; ++i) {
    const float* q = &box[(size_t)order_[i] * 6];
    for (int k = 0; k < 3; ++k) {
      nd.lo[k] = std::min(nd.lo[k], q[k]), nd.hi[k] = std::max(nd.hi[k], q[3 + k]);
      float c = q[k] + q[3 + k];
      clo[k] = std::min(clo[k], c), chi[k] = std::max(chi[k], c);
    }
  }
  nd.first = a, nd.count = b - a;
  nodes_.push_back(nd);
  if (b - a <= kLeaf || depth >= kDepth) return id;
  // Surface area heuristic over 16 bins of the widest axis.
  int ax = 0;
  for (int k = 1; k < 3; ++k)
    if (chi[k] - clo[k] > chi[ax] - clo[ax]) ax = k;
  float w = chi[ax] - clo[ax];
  if (!(w > 0)) return id;
  constexpr int B = 16;
  struct Bin {
    float lo[3] = {kInf, kInf, kInf}, hi[3] = {-kInf, -kInf, -kInf};
    int n = 0;
    void add(const float* l, const float* h, int c) {
      for (int k = 0; k < 3; ++k) lo[k] = std::min(lo[k], l[k]), hi[k] = std::max(hi[k], h[k]);
      n += c;
    }
  } bin[B];
  auto binOf = [&](int32_t t) {
    const float* q = &box[(size_t)t * 6];
    return std::clamp((int)((q[ax] + q[3 + ax] - clo[ax]) / w * B), 0, B - 1);
  };
  for (int32_t i = a; i < b; ++i) {
    const float* q = &box[(size_t)order_[i] * 6];
    bin[binOf(order_[i])].add(q, q + 3, 1);
  }
  float right[B];
  Bin acc;
  for (int i = B - 1; i > 0; --i) {
    acc.add(bin[i].lo, bin[i].hi, bin[i].n);
    right[i] = acc.n ? halfArea(acc.lo, acc.hi) * acc.n : 0;
  }
  acc = Bin();
  float best = kInf;
  int cut = -1;
  for (int i = 0; i + 1 < B; ++i) {
    acc.add(bin[i].lo, bin[i].hi, bin[i].n);
    if (acc.n == 0 || acc.n == b - a) continue;
    float c = halfArea(acc.lo, acc.hi) * acc.n + right[i + 1];
    if (c < best) best = c, cut = i;
  }
  int32_t m = a;
  if (cut >= 0)
    m = (int32_t)(std::partition(order_.begin() + a, order_.begin() + b, [&](int32_t t) { return binOf(t) <= cut; }) -
                  order_.begin());
  if (m == a || m == b) return id;
  split(a, m, box, depth + 1);
  int32_t r = split(m, b, box, depth + 1);
  nodes_[id].first = r;
  nodes_[id].count = 0;
  return id;
}

// leaf(first, count, tmax) -> true to stop; may shorten tmax.
template <class F>
void Bvh::walk(const float o[3], const float d[3], float tmin, float& tmax, F&& leaf) const {
  if (nodes_.empty()) return;
  float inv[3];
  for (int k = 0; k < 3; ++k) inv[k] = 1 / (std::abs(d[k]) < 1e-20f ? std::copysign(1e-20f, d[k]) : d[k]);
  auto enter = [&](const Node& n) {
    float a = tmin, b = tmax;
    for (int k = 0; k < 3; ++k) {
      float t0 = (n.lo[k] - o[k]) * inv[k], t1 = (n.hi[k] - o[k]) * inv[k];
      a = std::max(a, std::min(t0, t1));
      b = std::min(b, std::max(t0, t1));
    }
    // A hair wider: a flat box must not lose its triangle to rounding.
    return a <= b * 1.0000004f + 1e-30f ? a : kInf;
  };
  struct Item {
    int32_t node;
    float t;
  } stack[2 * kDepth + 8];
  int sp = 0;
  float t0 = enter(nodes_[0]);
  if (t0 < kInf) stack[sp++] = {0, t0};
  while (sp) {
    Item it = stack[--sp];
    if (it.t > tmax) continue;
    const Node& n = nodes_[it.node];
    if (n.count > 0) {
      if (leaf(n.first, n.count, tmax)) return;
      continue;
    }
    int32_t l = it.node + 1, r = n.first;
    float tl = enter(nodes_[l]), tr = enter(nodes_[r]);
    if (tl > tr) std::swap(l, r), std::swap(tl, tr);
    if (tr < kInf) stack[sp++] = {r, tr};
    if (tl < kInf) stack[sp++] = {l, tl};
  }
}

namespace {
inline bool hitTri(const float* f, const float o[3], const float d[3], float tmin, float tmax, float* t, float* u,
                   float* v) {
  float p0 = d[1] * f[8] - d[2] * f[7], p1 = d[2] * f[6] - d[0] * f[8], p2 = d[0] * f[7] - d[1] * f[6];
  float det = f[3] * p0 + f[4] * p1 + f[5] * p2;
  if (det == 0) return false;
  float inv = 1 / det, s0 = o[0] - f[0], s1 = o[1] - f[1], s2 = o[2] - f[2];
  float a = (s0 * p0 + s1 * p1 + s2 * p2) * inv;
  if (a < -1e-6f || a > 1.000001f) return false;
  float q0 = s1 * f[5] - s2 * f[4], q1 = s2 * f[3] - s0 * f[5], q2 = s0 * f[4] - s1 * f[3];
  float b = (d[0] * q0 + d[1] * q1 + d[2] * q2) * inv;
  if (b < -1e-6f || a + b > 1.000001f) return false;
  float w = (f[6] * q0 + f[7] * q1 + f[8] * q2) * inv;
  if (!(w > tmin && w < tmax)) return false;
  *t = w, *u = a, *v = b;
  return true;
}
}  // namespace

bool Bvh::nearest(const float o[3], const float d[3], float tmin, float tmax, Hit* hit) const {
  hit->tri = -1;
  walk(o, d, tmin, tmax, [&](int32_t a, int32_t n, float& tm) {
    float t, u, v;
    for (int32_t i = a; i < a + n; ++i)
      if (hitTri(&fast_[(size_t)i * 9], o, d, tmin, tm, &t, &u, &v)) {
        tm = t;
        *hit = {t, u, v, order_[i]};
      }
    return false;
  });
  return hit->tri >= 0;
}

bool Bvh::blocked(const float o[3], const float d[3], float tmin, float tmax, const uint8_t* blocks) const {
  bool yes = false;
  walk(o, d, tmin, tmax, [&](int32_t a, int32_t n, float& tm) {
    float t, u, v;
    for (int32_t i = a; i < a + n; ++i)
      if (blocks[order_[i]] && hitTri(&fast_[(size_t)i * 9], o, d, tmin, tm, &t, &u, &v)) return yes = true;
    return false;
  });
  return yes;
}

// ------------------------------------------------------------------ Tracer

namespace {
float toLinear(int c) {
  float x = c / 255.0f;
  return x <= 0.04045f ? x / 12.92f : std::pow((x + 0.055f) / 1.055f, 2.4f);
}
void linearRgb(uint32_t rgb, float out[3]) {
  static const auto table = [] {
    std::array<float, 256> t{};
    for (int i = 0; i < 256; ++i) t[i] = toLinear(i);
    return t;
  }();
  for (int k = 0; k < 3; ++k) out[k] = table[rgb >> (16 - 8 * k) & 255];
}
uint8_t toByte(float x, float scale) {
  x = std::clamp(x, 0.0f, 1.0f);
  x = x <= 0.0031308f ? x * 12.92f : 1.055f * std::pow(x, 1 / 2.4f) - 0.055f;
  return (uint8_t)std::lround(x * scale * 255);
}
constexpr uint32_t kScreenRgb = 0xE8E4DC, kSelectedRgb = 0xFFD23F, kHolderRgb = 0xD8D8D8;
constexpr int kEmit = 256;
constexpr float kVeil = 0.45f;  // opacity of supports, as in the ordinary view
}  // namespace

Tracer::Tracer(std::shared_ptr<const Scene> sc) : sc_(std::move(sc)) {
  worker_ = std::thread([this] { loop(); });
}

Tracer::~Tracer() {
  {
    std::lock_guard<std::mutex> l(mu_);
    stop_ = true;
    cancel_ = true;
  }
  cv_.notify_all();
  worker_.join();
  if (next_) next_->done(BS_ERR_CANCELLED);
}

void Tracer::setOptions(TraceOptions o) {
  std::lock_guard<std::mutex> l(mu_);
  opt_ = std::make_shared<TraceOptions>(std::move(o));
}

void Tracer::start(const bs_gpu_view& view, int w, int h, int quality, uint8_t* rgba,
                   std::function<void(int32_t)> done) {
  auto j = std::make_unique<Job>(Job{view, w, h, quality, rgba, std::move(done), nullptr});
  {
    std::lock_guard<std::mutex> l(mu_);
    j->opt = opt_;
    next_.swap(j);
    cancel_ = true;
  }
  cv_.notify_all();
  if (j) j->done(BS_ERR_CANCELLED);  // never started
}

void Tracer::loop() {
  for (;;) {
    std::unique_ptr<Job> j;
    {
      std::unique_lock<std::mutex> l(mu_);
      cv_.wait(l, [&] { return stop_ || next_; });
      if (stop_) return;
      j = std::move(next_);
      cancel_ = false;
    }
    int32_t st = BS_OK;
    try {
      if (!ready_) prepare(), ready_ = true;
      if (!render(*j)) st = BS_ERR_CANCELLED;
    } catch (const std::exception&) {
      st = BS_ERR_INTERNAL;
    }
    j->done(st);
  }
}

void Tracer::prepare() {
  std::vector<float> tris, veil;
  auto addMat = [&](uint32_t rgb, int light) {
    Material m;
    linearRgb(rgb, m.rgb);
    m.light = light;
    mats_.push_back(m);
    return (int32_t)mats_.size() - 1;
  };
  for (auto& l : sc_->lights)
    if (l->on && l->lumens > 0) lights_.push_back(l.get());
  double lo[3] = {1e300, 1e300, 1e300}, hi[3] = {-1e300, -1e300, -1e300};
  for (int bi = 0; bi < (int)sc_->bodies.size(); ++bi) {
    const BodyMesh& b = *sc_->bodies[bi];
    if (b.flags & (BS_BODY_PREVIEW | BS_BODY_PREVIEW_CUT)) continue;
    int li = -1;
    bool glows = false;  // a switched off glowing body still casts no shadow
    for (auto& l : sc_->lights) glows |= l->body == b.bodyId;
    for (int i = 0; i < (int)lights_.size(); ++i)
      if (lights_[i]->body == b.bodyId) li = i;
    const bool support = (b.flags & BS_BODY_SUPPORT) && !glows;
    auto& pos = support ? veil : tris;
    auto& nrm = support ? veil_.normals : normals_;
    int32_t m = support ? -1 : addMat(b.color >> 8, li);
    for (size_t t = 0; t * 3 + 2 < b.indices.size(); ++t) {
      for (int k = 0; k < 3; ++k)
        for (int c = 0; c < 3; ++c) {
          size_t v = (size_t)b.indices[t * 3 + k] * 3 + c;
          pos.push_back(b.positions[v]);
          nrm.push_back(v < b.normals.size() ? b.normals[v] : 0);
          lo[c] = std::min(lo[c], (double)b.positions[v]), hi[c] = std::max(hi[c], (double)b.positions[v]);
        }
      uint32_t paint = t < b.triColor.size() ? b.triColor[t] : 0;
      (support ? veil_.color : color_).push_back((paint ? paint : b.color) >> 8);
      (support ? veil_.origin : origin_).push_back({bi, t < b.triFace.size() ? b.triFace[t] : -1});
      if (support) continue;
      blocks_.push_back(glows ? 0 : 1);
      mat_.push_back(m);
    }
  }
  auto addPart = [&](const std::vector<float>& t, int32_t m, uint32_t rgb, bool blocks) {
    for (size_t i = 0; i + 8 < t.size(); i += 9) {
      tris.insert(tris.end(), t.begin() + i, t.begin() + i + 9);
      normals_.insert(normals_.end(), 9, 0.0f);  // flat
      blocks_.push_back(blocks);
      mat_.push_back(m);
      color_.push_back(rgb);
      origin_.push_back({-1, -1});
    }
  };
  for (auto& l : sc_->lights) {
    int li = -1;
    for (int i = 0; i < (int)lights_.size(); ++i)
      if (lights_[i] == l.get()) li = i;
    if (!l->body) addPart(emitterMesh(*l), addMat(l->rgb, li), l->rgb, false);
    size_t from = normals_.size(), at = tris.size();
    addPart(holderMesh(*l), addMat(kHolderRgb, -1), kHolderRgb, true);
    // The round side is smooth: normals straight out from the axis.
    V3 o(l->frame.o), z(l->frame.n);
    for (; at < tris.size(); at += 9, from += 9) {
      V3 a(&tris[at]);
      if (std::abs(dot(cross(V3(&tris[at + 3]) - a, V3(&tris[at + 6]) - a).unit(), z)) > 0.5) continue;
      for (int k = 0; k < 9; k += 3) {
        V3 r = V3(&tris[at + k]) - o;
        r = (r - z * dot(r, z)).unit();
        normals_[from + k] = (float)r.x, normals_[from + k + 1] = (float)r.y, normals_[from + k + 2] = (float)r.z;
      }
    }
    for (int c = 0; c < 3; ++c) lo[c] = std::min(lo[c], l->frame.o[c]), hi[c] = std::max(hi[c], l->frame.o[c]);
  }
  size_ = lo[0] <= hi[0] ? std::max(1.0, V3(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]).len()) : 1;
  bvh_.build(std::move(tris));
  veil_.bvh.build(std::move(veil));
  for (auto* l : lights_) {
    emit_.push_back(emitters(*l, kEmit, bodyOf(*sc_, *l)));
    beam_.emplace_back(l->beam);
  }
  // One screen per plane, lit by every light on its side.
  occ_ = occluders(*sc_);
  for (auto& l : sc_->lights) {
    V3 n(l->screen.n), o(l->screen.o);
    double side = dot(V3(l->frame.o) - o, n) < 0 ? -1 : 1;
    ScreenPart* found = nullptr;
    for (auto& s : screens_)
      if (std::abs(dot(V3(s.f.n), n)) > 1 - 1e-9 && std::abs(dot(o - V3(s.f.o), n)) < 1e-6 &&
          (dot(V3(s.f.n), n) > 0 ? s.side == side : s.side == -side))
        found = &s;
    double r[4];
    if (l->screenSize > 0) {
      double u = dot(V3(l->frame.o) - o, V3(l->screen.x)), v = dot(V3(l->frame.o) - o, V3(l->screen.y));
      double h = l->screenSize / 2;
      r[0] = u - h, r[1] = v - h, r[2] = u + h, r[3] = v + h;
    } else {
      autoRect(occ_, {l.get()}, l->screen, r);
    }
    if (!found) {
      ScreenPart s;
      s.f = l->screen;
      s.side = side;
      std::copy(r, r + 4, s.rect);
      for (auto* q : lights_)
        if (dot(V3(q->frame.o) - o, n) * side > 0) s.lights.push_back(q);
      screens_.push_back(std::move(s));
      continue;
    }
    // Same plane, maybe turned: cover both rectangles.
    for (int c = 0; c < 4; ++c) {
      V3 p = V3(l->screen.o) + V3(l->screen.x) * r[c & 1 ? 2 : 0] + V3(l->screen.y) * r[c & 2 ? 3 : 1];
      double u = dot(p - V3(found->f.o), V3(found->f.x)), v = dot(p - V3(found->f.o), V3(found->f.y));
      found->rect[0] = std::min(found->rect[0], u), found->rect[2] = std::max(found->rect[2], u);
      found->rect[1] = std::min(found->rect[1], v), found->rect[3] = std::max(found->rect[3], v);
    }
  }
  screens(0);
  // Automatic exposure: white is the brightest twentieth of the screens, as
  // lit without the model. A lampshade lets much less out, and its picture
  // would be almost black, so there white comes down to the light that really
  // arrives beside the model: the hot spot under the lamp would hide the rest.
  std::vector<float> open, lit;
  for (auto& s : screens_) {
    const ShadowMap& m = *s.maps[0];
    open.insert(open.end(), m.open.begin(), m.open.end());
    double a[2] = {1e300, 1e300}, b[2] = {-1e300, -1e300};
    for (size_t i = 0; i + 2 < occ_.pos.size(); i += 3) {
      V3 d = V3(&occ_.pos[i]) - V3(s.f.o);
      double q[2] = {dot(d, V3(s.f.x)), dot(d, V3(s.f.y))};
      for (int c = 0; c < 2; ++c) a[c] = std::min(a[c], q[c]), b[c] = std::max(b[c], q[c]);
    }
    for (int y = 0; y < m.h; ++y)
      for (int x = 0; x < m.w; ++x) {
        double u = m.rect[0] + (x + 0.5) * (m.rect[2] - m.rect[0]) / m.w;
        double v = m.rect[1] + (y + 0.5) * (m.rect[3] - m.rect[1]) / m.h;
        size_t i = (size_t)y * m.w + x;
        if (u > a[0] && u < b[0] && v > a[1] && v < b[1]) continue;
        if (m.lux[i] > 0.05f * m.open[i]) lit.push_back(m.lux[i]);
      }
  }
  auto bright = [](std::vector<float>& v) {
    size_t k = v.size() * 95 / 100;
    std::nth_element(v.begin(), v.begin() + k, v.end());
    return v[k];
  };
  if (!open.empty()) {
    white_ = bright(open);
    // At most 5 times brighter: chinks in a closed lamp must not look like light.
    if (!lit.empty()) white_ = std::clamp((double)bright(lit), white_ / 5, white_);
  }
  if (!(white_ > 0)) white_ = 1;
}

void Tracer::screens(int q) {
  for (auto& s : screens_) {
    if (s.maps[q]) continue;
    double U = s.rect[2] - s.rect[0], V = s.rect[3] - s.rect[1], px = std::max(U, V) / (q ? 1280 : 384);
    s.maps[q] = std::make_shared<ShadowMap>(shadowMap(*sc_, occ_, s.lights, s.f, s.rect,
                                                      std::max(1, (int)std::lround(U / px)),
                                                      std::max(1, (int)std::lround(V / px)), q ? 160 : 24));
  }
}

bool Tracer::render(const Job& j) {
  const bs_gpu_view& vw = j.view;
  const TraceOptions& opt = *j.opt;
  if (opt.screens && !screens_.empty()) {
    screens(j.quality ? 1 : 0);
    if (cancel_) return false;
  }
  V3 R(vw.m), U(vw.m + 4), D(vw.m + 8);
  R = R * (1 / dot(R, R)), U = U * (1 / dot(U, U)), D = D * (1 / dot(D, D));
  const float dir[3] = {(float)-D.x, (float)-D.y, (float)-D.z};
  // Start in front of everything, screens included.
  double nearest = vw.m[11], reach = size_;
  auto deep = [&](V3 p) {
    double d = dot(p, V3(vw.m + 8)) + vw.m[11];
    nearest = std::max(nearest, d);
    reach = std::max(reach, std::abs(d));
  };
  for (size_t i = 0; i < occ_.pos.size(); i += 3) deep(V3(&occ_.pos[i]));
  for (auto& b : sc_->bodies)
    for (int c = 0; c < 8; ++c) deep({b->bbox[c & 1 ? 3 : 0], b->bbox[c & 2 ? 4 : 1], b->bbox[c & 4 ? 5 : 2]});
  for (auto& l : sc_->lights) deep(V3(l->frame.o));
  for (auto& s : screens_)
    for (int c = 0; c < 4; ++c)
      deep(V3(s.f.o) + V3(s.f.x) * s.rect[c & 1 ? 2 : 0] + V3(s.f.y) * s.rect[c & 2 ? 3 : 1]);
  const double startD = nearest + 1;
  const float far = (float)(2 * reach + size_ + 2);
  const float bias = (float)(size_ * 2e-5 + 1e-4);

  std::vector<uint8_t> selected(bvh_.size(), 0), veilSelected(veil_.bvh.size(), 0);
  if (!opt.selected.empty()) {
    std::vector<std::vector<char>> pick(sc_->bodies.size());
    for (size_t b = 0; b < sc_->bodies.size(); ++b) {
      auto& m = *sc_->bodies[b];
      bool whole = opt.selected.count(m.ref) > 0;
      pick[b].assign(m.faceRefs.size() + 1, whole);
      if (!whole)
        for (size_t f = 0; f < m.faceRefs.size(); ++f) pick[b][f] = opt.selected.count(m.faceRefs[f]) > 0;
    }
    auto mark = [&](const std::vector<Origin>& from, std::vector<uint8_t>& to) {
      for (size_t t = 0; t < to.size(); ++t)
        if (from[t].body >= 0) {
          auto& p = pick[from[t].body];
          int f = from[t].face;
          to[t] = p[f < 0 || f + 1 >= (int)p.size() ? p.size() - 1 : f];
        }
    };
    mark(origin_, selected);
    mark(veil_.origin, veilSelected);
  }

  const int aa = j.quality ? 2 : 1;      // primary rays per pixel side
  const int rays = j.quality ? 6 : 2;    // to each light, per primary ray
  const int even = j.quality ? 64 : 16;  // parts of the emitter that light a point
  const float gain = (float)(opt.exposure / white_);
  float screenRgb[3];
  linearRgb(kScreenRgb, screenRgb);
  std::vector<std::array<float, 3>> lightRgb(lights_.size());
  for (size_t i = 0; i < lights_.size(); ++i) linearRgb(lights_[i]->rgb, lightRgb[i].data());

  // Light on the surface that a primary ray from o hits.
  auto surface = [&](const Bvh& bvh, const std::vector<float>& normals, const Bvh::Hit& hit, const V3& o,
                     uint32_t rgb, float jitter, float out[3]) {
    const float* tr = bvh.tri(hit.tri);
    V3 a(tr), g = cross(V3(tr + 3) - a, V3(tr + 6) - a).unit();
    if (dot(g, V3(dir)) > 0) g = g * -1.0;
    const float* nr = &normals[(size_t)hit.tri * 9];
    V3 n = V3(nr) * (1 - hit.u - hit.v) + V3(nr + 3) * hit.u + V3(nr + 6) * hit.v;
    n = n.len() > 1e-6 ? n.unit() : g;
    if (dot(n, g) < 0) n = n * -1.0;
    V3 p = o + V3(dir) * hit.t + g * bias;
    const float pf[3] = {(float)p.x, (float)p.y, (float)p.z};
    float col[3], light[3];
    linearRgb(rgb, col);
    // Weak even light with a hint of shape, or the dark side is one flat spot.
    float amb = (float)opt.ambient * (0.4f + 0.6f * (float)std::abs(dot(n, V3(dir))));
    for (int k = 0; k < 3; ++k) light[k] = amb;
    for (size_t li = 0; li < lights_.size(); ++li) {
      auto& em = emit_[li];
      if (em.empty()) continue;
      // How much light would come if nothing were in the way: from the same
      // parts at every pixel, so lit surfaces stay smooth.
      auto toward = [&](size_t q, V3* d, double* r) {
        *d = V3(em[q].p) - p;
        *r = d->len();
        if (*r < 1e-9) return false;
        *d = *d * (1 / *r);
        return dot(*d, g) > 0;
      };
      const size_t step = (em.size() + even - 1) / even;
      double upTo[64], all = 0, r;
      V3 d;
      int parts = 0;
      for (size_t q = 0; q < em.size(); q += step) {
        double cs;
        if (toward(q, &d, &r) && (cs = dot(n, d)) > 0) {
          double c = -dot(V3(em[q].n), d);
          all += (em[q].lambert ? std::max(0.0, c) / kPi : beam_[li].peak * beam_[li].at(c)) * cs / (r * r);
        }
        upTo[parts++] = all;
      }
      if (all <= 0) continue;
      // Rays tell which share of it arrives: each stands for an equal part of
      // the light, and every ray of a pixel goes to another place.
      const int cnt = (int)std::min<size_t>(rays, em.size());
      int came = 0;
      for (int i = 0, at = 0; i < cnt; ++i) {
        double want = all * (i + jitter) / cnt;
        while (at + 1 < parts && upTo[at] <= want) ++at;
        size_t q = at * step, near = std::min(q + (size_t)(jitter * step), em.size() - 1);
        if (!toward(near, &d, &r)) toward(q, &d, &r);
        const float df[3] = {(float)d.x, (float)d.y, (float)d.z};
        if (!bvh_.blocked(pf, df, 0, (float)r * 0.9999f, blocks_.data())) ++came;
      }
      const double e = lights_[li]->lumens / parts * all * came / cnt * 1e6;
      for (int k = 0; k < 3; ++k) light[k] += (float)e * gain * lightRgb[li][k];
    }
    for (int k = 0; k < 3; ++k) out[k] = col[k] * light[k];
  };

  // What is behind the supports; best: how far it is.
  auto solid = [&](const V3& o, const float of[3], float jitter, float& best, float out[4]) {
    Bvh::Hit hit;
    if (bvh_.nearest(of, dir, 0, far, &hit)) best = hit.t;
    // Screens: seen only from the side the light is on.
    const ScreenPart* scr = nullptr;
    double su = 0, sv = 0;
    if (opt.screens)
      for (auto& s : screens_) {
        V3 n(s.f.n);
        double dn = dot(V3(dir), n);
        if (dn * s.side >= -1e-9) continue;
        double t = dot(V3(s.f.o) - o, n) / dn;
        // On a face of the model the screen wins: it carries the shadow.
        if (!(t > 0 && t < best + bias)) continue;
        V3 p = o + V3(dir) * t - V3(s.f.o);
        double u = dot(p, V3(s.f.x)), v = dot(p, V3(s.f.y));
        if (u < s.rect[0] || u > s.rect[2] || v < s.rect[1] || v > s.rect[3]) continue;
        best = (float)t, scr = &s, su = u, sv = v;
      }
    if (scr) {
      const ShadowMap& m = *scr->maps[j.quality ? 1 : 0];
      double fx = (su - m.rect[0]) / (m.rect[2] - m.rect[0]) * m.w - 0.5;
      double fy = (sv - m.rect[1]) / (m.rect[3] - m.rect[1]) * m.h - 0.5;
      int x0 = std::clamp((int)std::floor(fx), 0, m.w - 1), y0 = std::clamp((int)std::floor(fy), 0, m.h - 1);
      int x1 = std::min(x0 + 1, m.w - 1), y1 = std::min(y0 + 1, m.h - 1);
      float a = (float)std::clamp(fx - x0, 0.0, 1.0), b = (float)std::clamp(fy - y0, 0.0, 1.0);
      auto at = [&](int x, int y) { return m.lux[(size_t)y * m.w + x]; };
      float e = (at(x0, y0) * (1 - a) + at(x1, y0) * a) * (1 - b) + (at(x0, y1) * (1 - a) + at(x1, y1) * a) * b;
      float tint[3] = {0, 0, 0}, sum = 0;
      for (auto* l : scr->lights) {
        float c[3];
        linearRgb(l->rgb, c);
        for (int k = 0; k < 3; ++k) tint[k] += c[k] * (float)l->lumens;
        sum += (float)l->lumens;
      }
      for (int k = 0; k < 3; ++k)
        out[k] = screenRgb[k] * ((float)opt.ambient * 0.5f + e * gain * (sum > 0 ? tint[k] / sum : 1));
      out[3] = 1;
      return;
    }
    if (hit.tri < 0) {
      out[0] = out[1] = out[2] = out[3] = 0;
      return;
    }
    out[3] = 1;
    const Material& m = mats_[mat_[hit.tri]];
    if (m.light >= 0) {  // glows: the light's colour, almost white
      for (int k = 0; k < 3; ++k) out[k] = 0.55f + 0.6f * lightRgb[m.light][k];
      return;
    }
    surface(bvh_, normals_, hit, o, selected[hit.tri] ? kSelectedRgb : color_[hit.tri], jitter, out);
  };

  auto shade = [&](float px, float py, float jitter, float out[4]) {
    double sx = px * vw.width / j.w, sy = py * vw.height / j.h;
    V3 o = R * (sx - vw.m[3]) + U * (sy - vw.m[7]) + D * (startD - vw.m[11]);
    const float of[3] = {(float)o.x, (float)o.y, (float)o.z};
    float best = far;
    solid(o, of, jitter, best, out);
    Bvh::Hit hit;
    if (!veil_.bvh.nearest(of, dir, 0, best, &hit)) return;
    float c[3];
    surface(veil_.bvh, veil_.normals, hit, o, veilSelected[hit.tri] ? kSelectedRgb : veil_.color[hit.tri], jitter, c);
    for (int k = 0; k < 3; ++k) out[k] = out[k] * (1 - kVeil) + std::min(c[k], 1.0f) * kVeil;
    out[3] = out[3] * (1 - kVeil) + kVeil;
  };

  parallelFor((j.h + 7) / 8, [&](int band) {
    if (cancel_) return;
    for (int y = band * 8; y < std::min(j.h, band * 8 + 8); ++y)
      for (int x = 0; x < j.w; ++x) {
        float sum[4] = {0, 0, 0, 0};
        for (int s = 0; s < aa * aa; ++s) {
          float c[4];
          // Interleaved gradient: neighbouring pixels take different parts.
          float ign = std::fmod(52.9829189f * std::fmod(0.06711056f * x + 0.00583715f * y, 1.0f), 1.0f);
          shade(x + (s % aa + 0.5f) / aa, y + (s / aa + 0.5f) / aa, (s + ign) / (aa * aa), c);
          // Soft shoulder per sample, so bright edges stay smooth too.
          for (int k = 0; k < 3; ++k) sum[k] += c[k] <= 0.7f ? c[k] : 1 - 0.3f * std::exp((0.7f - c[k]) / 0.3f);
          sum[3] += c[3];
        }
        uint8_t* o = j.rgba + ((size_t)y * j.w + x) * 4;
        float al = sum[3] / (aa * aa);
        for (int k = 0; k < 3; ++k) o[k] = sum[3] > 0 ? toByte(sum[k] / sum[3], al) : 0;
        o[3] = (uint8_t)std::lround(al * 255);
      }
  });
  return !cancel_;
}

}  // namespace bs::light
