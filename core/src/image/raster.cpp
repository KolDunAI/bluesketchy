// Photos: brightness field, its level lines by marching squares (sub-pixel, always closed).
#include <algorithm>
#include <cmath>
#include <queue>

#include "image/image.h"
#include "image/raster_util.h"

namespace bs::img {

void blur(Field& f, int w, int h, double sigma) {
  if (sigma < 0.3) return;
  const int rad = std::max(1, (int)std::lround(std::sqrt(4 * sigma * sigma + 1) / 2 - 0.5));
  // Small sigmas: blend with the original so that the strength stays continuous.
  const double got = std::sqrt(((2.0 * rad + 1) * (2.0 * rad + 1) - 1) / 4);
  const float mix = (float)std::min(1.0, sigma * sigma / (got * got));
  Field orig;
  if (mix < 0.999f) orig = f;
  Field tmp(f.size());
  const float inv = 1.0f / (2 * rad + 1);
  for (int pass = 0; pass < 3; ++pass) {
    for (int y = 0; y < h; ++y) {
      const float* s = &f[(size_t)y * w];
      float* d = &tmp[(size_t)y * w];
      double acc = 0;
      for (int k = -rad; k <= rad; ++k) acc += s[std::clamp(k, 0, w - 1)];
      for (int x = 0; x < w; ++x) {
        d[x] = (float)acc * inv;
        acc += s[std::min(x + rad + 1, w - 1)] - s[std::max(x - rad, 0)];
      }
    }
    std::vector<double> col(w, 0);
    for (int k = -rad; k <= rad; ++k) {
      const float* s = &tmp[(size_t)std::clamp(k, 0, h - 1) * w];
      for (int x = 0; x < w; ++x) col[x] += s[x];
    }
    for (int y = 0; y < h; ++y) {
      float* d = &f[(size_t)y * w];
      const float* in = &tmp[(size_t)std::min(y + rad + 1, h - 1) * w];
      const float* out = &tmp[(size_t)std::max(y - rad, 0) * w];
      for (int x = 0; x < w; ++x) d[x] = (float)col[x] * inv, col[x] += in[x] - out[x];
    }
  }
  if (mix < 0.999f)
    for (size_t i = 0; i < f.size(); ++i) f[i] = orig[i] + mix * (f[i] - orig[i]);
}

double otsu(const Field& f) {
  std::array<double, 256> hist{};
  for (float v : f) hist[std::clamp((int)(v * 255 + 0.5f), 0, 255)] += 1;
  double total = (double)f.size(), sum = 0;
  for (int i = 0; i < 256; ++i) sum += i * hist[i];
  double wb = 0, sb = 0, best = -1;
  int lo = 127, hi = 127;
  for (int i = 0; i < 255; ++i) {
    wb += hist[i], sb += i * hist[i];
    if (wb == 0 || wb == total) continue;
    const double d = sb / wb - (sum - sb) / (total - wb), v = wb * (total - wb) * d * d;
    if (v > best * (1 + 1e-9)) best = v, lo = hi = i;
    else if (v > best * (1 - 1e-9)) hi = i;  // an empty gap between two tones: its middle
  }
  return ((lo + hi) / 2.0 + 0.5) / 255;
}

namespace {
constexpr int kMaxSide = 1600;

// 1 where the picture differs from the background seen along its border.
Field subjectMask(const Raster& r, double threshold) {
  const int w = r.w, h = r.h;
  Field m((size_t)w * h, 1);
  std::vector<char> back(m.size(), 0);
  // Background colour: medians near the four corners, blended in between (lit backgrounds).
  std::array<std::array<float, 3>, 4> corner;
  const int bw = std::max(2, w / 8), bh = std::max(2, h / 8), rim = std::max(1, std::min(w, h) / 60);
  for (int c = 0; c < 4; ++c) {
    std::array<std::vector<float>, 3> v;
    for (int y = 0; y < bh; ++y)
      for (int x = 0; x < bw; ++x) {
        if (x >= rim && y >= rim) continue;
        const size_t i = (size_t)(c & 2 ? h - 1 - y : y) * w + (c & 1 ? w - 1 - x : x);
        v[0].push_back(r.r[i]), v[1].push_back(r.g[i]), v[2].push_back(r.b[i]);
      }
    for (int k = 0; k < 3; ++k) {
      std::nth_element(v[k].begin(), v[k].begin() + v[k].size() / 2, v[k].end());
      corner[c][k] = v[k][v[k].size() / 2];
    }
  }
  const float lim = (float)(0.02 + 0.36 * threshold);
  auto isBack = [&](int x, int y) {
    const size_t i = (size_t)y * w + x;
    if (r.hasAlpha) return r.a[i] < 0.5f;
    const float fx = (float)x / std::max(1, w - 1), fy = (float)y / std::max(1, h - 1);
    const float px[3] = {r.r[i], r.g[i], r.b[i]};
    float d2 = 0;
    for (int k = 0; k < 3; ++k) {
      const float bg = (1 - fy) * ((1 - fx) * corner[0][k] + fx * corner[1][k]) +
                       fy * ((1 - fx) * corner[2][k] + fx * corner[3][k]);
      d2 += (px[k] - bg) * (px[k] - bg);
    }
    return d2 < 3 * lim * lim;
  };
  std::vector<int> todo;
  auto visit = [&](int x, int y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    const size_t i = (size_t)y * w + x;
    if (back[i] || !isBack(x, y)) return;
    back[i] = 1, m[i] = 0;
    todo.push_back((int)i);
  };
  if (r.hasAlpha) {  // transparent holes inside count too
    for (int y = 0; y < h; ++y)
      for (int x = 0; x < w; ++x) m[(size_t)y * w + x] = r.a[(size_t)y * w + x];
    return m;
  }
  for (int x = 0; x < w; ++x) visit(x, 0), visit(x, h - 1);
  for (int y = 0; y < h; ++y) visit(0, y), visit(w - 1, y);
  while (!todo.empty()) {
    const int i = todo.back();
    todo.pop_back();
    const int x = i % w, y = i / w;
    visit(x - 1, y), visit(x + 1, y), visit(x, y - 1), visit(x, y + 1);
  }
  return m;
}

// Level line f = 0, f > 0 inside. The field is taken as negative outside the picture.
std::vector<Polyline> levelLines(const Field& f, int w, int h, double minArea) {
  // Grid with a rim of one node around the picture; node (i, j) is the pixel centre (i - 0.5, j - 0.5).
  const int W = w + 2, H = h + 2;
  auto at = [&](int i, int j) -> float {
    if (i < 1 || j < 1 || i > w || j > h) return -1e-3f - std::abs(f[(size_t)std::clamp(j - 1, 0, h - 1) * w +
                                                                   std::clamp(i - 1, 0, w - 1)]);
    const float v = f[(size_t)(j - 1) * w + (i - 1)];
    return std::abs(v) < 1e-6f ? (v < 0 ? -1e-6f : 1e-6f) : v;
  };
  // Crossing on a grid edge: 2 * node for the edge to the right, + 1 for the edge down.
  std::vector<int32_t> next((size_t)W * H * 2, -1);
  auto hid = [&](int i, int j) { return 2 * (j * W + i); };
  auto vid = [&](int i, int j) { return 2 * (j * W + i) + 1; };
  for (int j = 0; j + 1 < H; ++j) {
    float a = at(0, j), d = at(0, j + 1);
    for (int i = 0; i + 1 < W; ++i) {
      const float b = at(i + 1, j), c = at(i + 1, j + 1);
      const int k = (a > 0) | (b > 0) << 1 | (c > 0) << 2 | (d > 0) << 3;
      if (k != 0 && k != 15) {
        const int T = hid(i, j), R = vid(i + 1, j), B = hid(i, j + 1), L = vid(i, j);
        // Inside kept on the right hand (y down): outer loops come out in one direction.
        switch (k) {
          case 1: next[T] = L; break;
          case 2: next[R] = T; break;
          case 3: next[R] = L; break;
          case 4: next[B] = R; break;
          case 6: next[B] = T; break;
          case 7: next[B] = L; break;
          case 8: next[L] = B; break;
          case 9: next[T] = B; break;
          case 11: next[R] = B; break;
          case 12: next[L] = R; break;
          case 13: next[T] = R; break;
          case 14: next[L] = T; break;
          case 5:
            if (a + b + c + d > 0) next[T] = R, next[B] = L;
            else next[T] = L, next[B] = R;
            break;
          case 10:
            if (a + b + c + d > 0) next[L] = T, next[R] = B;
            else next[R] = T, next[L] = B;
            break;
        }
      }
      a = b, d = c;
    }
  }
  std::vector<Polyline> out;
  auto pos = [&](int32_t e) -> Pt {
    const int n = e / 2, i = n % W, j = n / W;
    const bool v = e & 1;
    const double p = at(i, j), q = v ? at(i, j + 1) : at(i + 1, j), t = p / (p - q);
    const double x = i - 0.5 + (v ? 0 : t), y = j - 0.5 + (v ? t : 0);
    return {std::clamp(x, 0.0, (double)w), std::clamp(y, 0.0, (double)h)};
  };
  for (int32_t s = 0; s < (int32_t)next.size(); ++s) {
    if (next[s] < 0) continue;
    Polyline p;
    double area = 0;
    for (int32_t e = s; e >= 0 && next[e] >= 0;) {
      p.push_back(pos(e));
      const int32_t n = next[e];
      next[e] = -1;
      e = n;
    }
    for (size_t i = 0, j = p.size() - 1; i < p.size(); j = i++) area += p[j][0] * p[i][1] - p[i][0] * p[j][1];
    if (std::abs(area) / 2 >= minArea && p.size() >= 3) out.push_back(std::move(p));
  }
  return out;
}
}  // namespace

Raster rasterFrom(int w, int h, const uint8_t* rgba) {
  Raster r;
  // Large photos are averaged down: the outline is sub-pixel anyway.
  const double k = std::max(1.0, (double)std::max(w, h) / kMaxSide);
  r.w = std::max(1, (int)std::lround(w / k)), r.h = std::max(1, (int)std::lround(h / k));
  const size_t n = (size_t)r.w * r.h;
  for (Field* f : {&r.lum, &r.r, &r.g, &r.b, &r.a}) f->resize(n);
  size_t clear = 0;
  for (int y = 0; y < r.h; ++y) {
    const int y0 = (int)((int64_t)y * h / r.h), y1 = std::max(y0 + 1, (int)((int64_t)(y + 1) * h / r.h));
    for (int x = 0; x < r.w; ++x) {
      const int x0 = (int)((int64_t)x * w / r.w), x1 = std::max(x0 + 1, (int)((int64_t)(x + 1) * w / r.w));
      double c[4] = {0, 0, 0, 0};
      for (int v = y0; v < y1; ++v)
        for (int u = x0; u < x1; ++u) {
          const uint8_t* p = rgba + ((size_t)v * w + u) * 4;
          for (int q = 0; q < 3; ++q) c[q] += p[q] * p[3] / 255.0;
          c[3] += p[3];
        }
      const double m = 1.0 / (255.0 * (x1 - x0) * (y1 - y0)), a = c[3] * m;
      const size_t i = (size_t)y * r.w + x;
      r.r[i] = (float)(c[0] * m + 1 - a), r.g[i] = (float)(c[1] * m + 1 - a), r.b[i] = (float)(c[2] * m + 1 - a);
      r.a[i] = (float)a;
      r.lum[i] = 0.299f * r.r[i] + 0.587f * r.g[i] + 0.114f * r.b[i];
      if (a < 0.5) ++clear;
    }
  }
  r.hasAlpha = clear > n / 200;
  size_t steps = 0, ramps = 0;
  for (int y = 0; y < r.h; ++y)
    for (int x = 1; x < r.w; ++x) {
      const float d = std::abs(r.lum[(size_t)y * r.w + x] - r.lum[(size_t)y * r.w + x - 1]);
      (d > 0.6f ? steps : ramps) += d > 0.1f;
    }
  r.hard = steps > 4 * ramps;
  return r;
}

json rasterHints(const Raster& r) {
  Field f = r.lum;
  const double t = otsu(f);
  size_t dark = 0, rim = 0;
  double solid = 0, lum = 0;
  for (int y = 0; y < r.h; ++y)
    for (int x = 0; x < r.w; ++x) {
      const size_t i = (size_t)y * r.w + x;
      if (r.a[i] > 0.5f) solid += 1, lum += r.lum[i];
      if (x && y && x < r.w - 1 && y < r.h - 1) continue;
      ++rim;
      dark += f[i] < t;
    }
  // A pale logo on a transparent background is found by its transparency.
  if (r.hasAlpha && solid > 0 && lum / solid > 0.75) return {{"method", "subject"}, {"invert", false}};
  return {{"method", "tone"}, {"invert", dark * 2 > rim}};
}

std::vector<Polyline> rasterInk(const Raster& r, const Options& o, double minArea, double* used) {
  const int w = r.w, h = r.h;
  const double side = std::max(w, h), sigma = std::max(0.0, o.smooth) * std::max(r.hard ? 1.5 : 1.0, side / 1000);
  double t = o.threshold;
  Field f;
  if (o.method == "shadow") {
    f = shadowField(r, o, &t);
  } else if (o.method == "subject") {
    if (t < 0) t = 0.25;
    f = subjectMask(r, t);
    blur(f, w, h, std::max(sigma, 0.7));
    for (float& v : f) v -= 0.5f;
  } else if (o.method == "lines") {
    // Difference of blurs: a line is where the picture is darker than its near surroundings.
    if (t < 0) t = 0.5;
    f = r.lum;
    blur(f, w, h, std::max(sigma, 0.6));
    Field wide = f;
    blur(wide, w, h, std::max(sigma, 0.6) * 2.5);
    const float lim = (float)(0.002 + 0.09 * (1 - t) * (1 - t));
    for (size_t i = 0; i < f.size(); ++i) f[i] = wide[i] - f[i] - lim;
  } else if (o.method == "local") {
    if (t < 0) t = 0.5;
    f = r.lum;
    blur(f, w, h, sigma);
    Field wide = f;
    blur(wide, w, h, side * 0.06);
    const float shift = (float)((0.5 - t) * 0.4 + 0.03);
    for (size_t i = 0; i < f.size(); ++i) f[i] = wide[i] - f[i] - shift;
  } else {
    f = r.lum;
    blur(f, w, h, sigma);
    if (t < 0) t = otsu(r.lum);
    for (float& v : f) v = (float)t - v;
  }
  if (o.invert)
    for (float& v : f) v = -v;
  if (used) *used = t;
  return levelLines(f, w, h, minArea);
}

}  // namespace bs::img
