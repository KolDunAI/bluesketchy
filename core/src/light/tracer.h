// The 3D view lit by the document's light sources (0.32): rays on the CPU, so
// the picture is the same on every device and does not depend on the GPU.
#pragma once

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "bluesketch.h"
#include "doc/scene.h"
#include "light/shadow.h"

namespace bs::light {

// Bounding volume hierarchy over triangles.
class Bvh {
 public:
  struct Hit {
    float t = 0, u = 0, v = 0;
    int32_t tri = -1;
  };
  void build(std::vector<float> triangles);  // 9 floats each
  // Nearest hit in (tmin, tmax); skipping triangles with skip[tri] != 0.
  bool nearest(const float o[3], const float d[3], float tmin, float tmax, Hit* hit) const;
  // Anything that blocks light (blocks[tri] != 0) in (tmin, tmax)?
  bool blocked(const float o[3], const float d[3], float tmin, float tmax, const uint8_t* blocks) const;
  size_t size() const { return tris_.size() / 9; }
  const float* tri(size_t i) const { return &tris_[i * 9]; }

 private:
  struct Node {
    float lo[3], hi[3];
    int32_t first;  // leaf: first triangle in order_; inner: right child (left is next)
    int32_t count;  // > 0: leaf
  };
  std::vector<Node> nodes_;
  std::vector<int32_t> order_;
  std::vector<float> tris_;
  std::vector<float> fast_;  // in leaf order: v0, e1, e2
  int32_t split(int32_t a, int32_t b, std::vector<float>& box, int depth);
  template <class F>
  void walk(const float o[3], const float d[3], float tmin, float& tmax, F&& leaf) const;
};

struct TraceOptions {
  std::set<std::string> selected;  // "body:..", "face:.."
  double exposure = 1;             // on top of the automatic one
  double ambient = 0.10;           // so that the dark side can be seen
  bool screens = true;             // draw the screens with the shadows
};

class Tracer {
 public:
  explicit Tracer(std::shared_ptr<const Scene> sc);
  ~Tracer();  // cancels and waits

  void setOptions(TraceOptions o);
  // Draws into rgba (w * h * 4, premultiplied) on a worker thread; a newer
  // start cancels the running one. done(status) is called exactly once.
  void start(const bs_gpu_view& view, int w, int h, int quality, uint8_t* rgba, std::function<void(int32_t)> done);

 private:
  struct Job {
    bs_gpu_view view;
    int w, h, quality;
    uint8_t* rgba;
    std::function<void(int32_t)> done;
    std::shared_ptr<const TraceOptions> opt;
  };
  struct Material {
    float rgb[3];
    int32_t light = -1;  // glows: index into lights_
  };
  struct ScreenPart {
    Frame f;
    double side;
    std::vector<const Light*> lights;
    double rect[4];
    std::shared_ptr<const ShadowMap> maps[2];
  };

  void prepare();
  void loop();
  bool render(const Job& j);
  void screens(int quality);

  std::shared_ptr<const Scene> sc_;
  Bvh bvh_;
  std::vector<uint8_t> blocks_;
  std::vector<float> normals_;       // 9 per triangle
  std::vector<int32_t> mat_;         // per triangle
  std::vector<uint32_t> color_;      // per triangle, 0xRRGGBB
  std::vector<Material> mats_;
  struct Origin { int32_t body, face; };
  std::vector<Origin> origin_;       // scene body and face, -1 for light parts
  // Break-away supports: seen through, never in the way of light.
  struct Veil {
    Bvh bvh;
    std::vector<float> normals;
    std::vector<uint32_t> color;
    std::vector<Origin> origin;
  } veil_;
  std::vector<const Light*> lights_;
  std::vector<std::vector<Emit>> emit_;
  std::vector<Beam> beam_;
  std::vector<ScreenPart> screens_;
  Occluders occ_;
  double size_ = 1;
  double white_ = 0;  // illuminance shown as full white, lux
  bool ready_ = false;

  std::mutex mu_;
  std::condition_variable cv_;
  std::unique_ptr<Job> next_;
  std::shared_ptr<const TraceOptions> opt_ = std::make_shared<TraceOptions>();
  std::atomic<bool> cancel_{false};
  bool stop_ = false;
  std::thread worker_;
};

}  // namespace bs::light
