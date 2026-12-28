// Offscreen GPU rendering of the 3D viewport (see bs_gpu_* in
// include/bluesketch.h).
//
// The app draws the model with Flutter's canvas; the expensive parts were
// two software z-buffers in Dart: the shaded faces image and the
// "which triangle is in front" buffer used to hide edges, sketch lines and
// picks behind bodies. Both are rendered here with OpenGL (Windows: WGL,
// desktop GL 2.0+) or OpenGL ES 2.0+ (Android/Linux: EGL) into an
// offscreen framebuffer and read back. No GL headers or link-time GL
// dependencies: libraries are loaded at run time, so a device without a
// usable driver simply reports bs_gpu_available() == 0 and the app keeps
// its CPU renderer.
//
// GL contexts are bound to a thread, so all GL work runs on one internal
// worker thread; the public functions post a job and wait for it.

#include <algorithm>
#include <cmath>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "bluesketch.h"

#if defined(_WIN32)
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#  define BS_GLAPI __stdcall
#elif defined(__APPLE__)
#  define BS_GLAPI
#  define BS_GPU_NONE 1
#else
#  include <dlfcn.h>
#  define BS_GLAPI
#endif

namespace {

// ------------------------------------------------------------------ GL ABI
using GLenum = unsigned int;
using GLuint = unsigned int;
using GLint = int;
using GLsizei = int;
using GLboolean = unsigned char;
using GLbitfield = unsigned int;
using GLfloat = float;
using GLchar = char;
using GLsizeiptr = std::ptrdiff_t;
using GLintptr = std::ptrdiff_t;

constexpr GLenum GL_TRIANGLES = 0x0004;
constexpr GLenum GL_DEPTH_TEST = 0x0B71;
constexpr GLenum GL_CULL_FACE = 0x0B44;
constexpr GLenum GL_BLEND = 0x0BE2;
constexpr GLenum GL_DITHER = 0x0BD0;
constexpr GLenum GL_SCISSOR_TEST = 0x0C11;
constexpr GLenum GL_LESS = 0x0201;
constexpr GLenum GL_LEQUAL = 0x0203;
constexpr GLenum GL_GREATER = 0x0204;
constexpr GLenum GL_BYTE = 0x1400;
constexpr GLenum GL_ZERO = 0;
constexpr GLenum GL_ONE = 1;
constexpr GLenum GL_SRC_ALPHA = 0x0302;
constexpr GLenum GL_ONE_MINUS_SRC_ALPHA = 0x0303;
constexpr GLbitfield GL_COLOR_BUFFER_BIT = 0x4000;
constexpr GLbitfield GL_DEPTH_BUFFER_BIT = 0x0100;
constexpr GLenum GL_RGBA = 0x1908;
constexpr GLenum GL_RGBA8 = 0x8058;
constexpr GLenum GL_UNSIGNED_BYTE = 0x1401;
constexpr GLenum GL_FLOAT = 0x1406;
constexpr GLenum GL_ARRAY_BUFFER = 0x8892;
constexpr GLenum GL_STATIC_DRAW = 0x88E4;
constexpr GLenum GL_DYNAMIC_DRAW = 0x88E8;
constexpr GLenum GL_FRAMEBUFFER = 0x8D40;
constexpr GLenum GL_RENDERBUFFER = 0x8D41;
constexpr GLenum GL_COLOR_ATTACHMENT0 = 0x8CE0;
constexpr GLenum GL_DEPTH_ATTACHMENT = 0x8D00;
constexpr GLenum GL_FRAMEBUFFER_COMPLETE = 0x8CD5;
constexpr GLenum GL_DEPTH_COMPONENT16 = 0x81A5;
constexpr GLenum GL_DEPTH_COMPONENT24 = 0x81A6;
constexpr GLenum GL_TEXTURE_2D = 0x0DE1;
constexpr GLenum GL_TEXTURE_MIN_FILTER = 0x2801;
constexpr GLenum GL_TEXTURE_MAG_FILTER = 0x2800;
constexpr GLenum GL_TEXTURE_WRAP_S = 0x2802;
constexpr GLenum GL_TEXTURE_WRAP_T = 0x2803;
constexpr GLenum GL_CLAMP_TO_EDGE = 0x812F;
constexpr GLenum GL_NEAREST = 0x2600;
constexpr GLenum GL_VERTEX_SHADER = 0x8B31;
constexpr GLenum GL_FRAGMENT_SHADER = 0x8B30;
constexpr GLenum GL_COMPILE_STATUS = 0x8B81;
constexpr GLenum GL_LINK_STATUS = 0x8B82;
constexpr GLenum GL_VENDOR = 0x1F00;
constexpr GLenum GL_RENDERER = 0x1F01;
constexpr GLenum GL_VERSION = 0x1F02;
constexpr GLenum GL_MAX_TEXTURE_SIZE = 0x0D33;
constexpr GLenum GL_MAX_RENDERBUFFER_SIZE = 0x84E8;
constexpr GLenum GL_PACK_ALIGNMENT = 0x0D05;

// name, return type, parameters
#define BS_GL_FUNCS(X)                                                                        \
  X(GetString, const unsigned char*, (GLenum))                                                \
  X(GetError, GLenum, ())                                                                     \
  X(GetIntegerv, void, (GLenum, GLint*))                                                      \
  X(Viewport, void, (GLint, GLint, GLsizei, GLsizei))                                         \
  X(ClearColor, void, (GLfloat, GLfloat, GLfloat, GLfloat))                                   \
  X(Clear, void, (GLbitfield))                                                                \
  X(Enable, void, (GLenum))                                                                   \
  X(Disable, void, (GLenum))                                                                  \
  X(DepthFunc, void, (GLenum))                                                                \
  X(DepthMask, void, (GLboolean))                                                             \
  X(BlendFuncSeparate, void, (GLenum, GLenum, GLenum, GLenum))                                \
  X(ReadPixels, void, (GLint, GLint, GLsizei, GLsizei, GLenum, GLenum, void*))                \
  X(PixelStorei, void, (GLenum, GLint))                                                       \
  X(Finish, void, ())                                                                         \
  X(DrawArrays, void, (GLenum, GLint, GLsizei))                                               \
  X(GenTextures, void, (GLsizei, GLuint*))                                                    \
  X(BindTexture, void, (GLenum, GLuint))                                                      \
  X(TexImage2D, void, (GLenum, GLint, GLint, GLsizei, GLsizei, GLint, GLenum, GLenum,         \
                       const void*))                                                          \
  X(TexParameteri, void, (GLenum, GLenum, GLint))                                             \
  X(DeleteTextures, void, (GLsizei, const GLuint*))                                           \
  X(CreateShader, GLuint, (GLenum))                                                           \
  X(ShaderSource, void, (GLuint, GLsizei, const GLchar* const*, const GLint*))                \
  X(CompileShader, void, (GLuint))                                                            \
  X(GetShaderiv, void, (GLuint, GLenum, GLint*))                                              \
  X(GetShaderInfoLog, void, (GLuint, GLsizei, GLsizei*, GLchar*))                             \
  X(DeleteShader, void, (GLuint))                                                             \
  X(CreateProgram, GLuint, ())                                                                \
  X(AttachShader, void, (GLuint, GLuint))                                                     \
  X(BindAttribLocation, void, (GLuint, GLuint, const GLchar*))                                \
  X(LinkProgram, void, (GLuint))                                                              \
  X(GetProgramiv, void, (GLuint, GLenum, GLint*))                                             \
  X(GetProgramInfoLog, void, (GLuint, GLsizei, GLsizei*, GLchar*))                            \
  X(UseProgram, void, (GLuint))                                                               \
  X(GetUniformLocation, GLint, (GLuint, const GLchar*))                                       \
  X(Uniform1f, void, (GLint, GLfloat))                                                        \
  X(Uniform3f, void, (GLint, GLfloat, GLfloat, GLfloat))                                      \
  X(Uniform4f, void, (GLint, GLfloat, GLfloat, GLfloat, GLfloat))                             \
  X(GenBuffers, void, (GLsizei, GLuint*))                                                     \
  X(BindBuffer, void, (GLenum, GLuint))                                                       \
  X(BufferData, void, (GLenum, GLsizeiptr, const void*, GLenum))                              \
  X(BufferSubData, void, (GLenum, GLintptr, GLsizeiptr, const void*))                         \
  X(DeleteBuffers, void, (GLsizei, const GLuint*))                                            \
  X(VertexAttribPointer, void, (GLuint, GLint, GLenum, GLboolean, GLsizei, const void*))      \
  X(EnableVertexAttribArray, void, (GLuint))                                                  \
  X(DisableVertexAttribArray, void, (GLuint))

// framebuffer objects: core in GLES 2 / GL 3.0, EXT on older desktop GL
#define BS_GL_FBO_FUNCS(X)                                                                    \
  X(GenFramebuffers, void, (GLsizei, GLuint*))                                                \
  X(BindFramebuffer, void, (GLenum, GLuint))                                                  \
  X(FramebufferTexture2D, void, (GLenum, GLenum, GLenum, GLuint, GLint))                      \
  X(FramebufferRenderbuffer, void, (GLenum, GLenum, GLenum, GLuint))                          \
  X(CheckFramebufferStatus, GLenum, (GLenum))                                                 \
  X(DeleteFramebuffers, void, (GLsizei, const GLuint*))                                       \
  X(GenRenderbuffers, void, (GLsizei, GLuint*))                                               \
  X(BindRenderbuffer, void, (GLenum, GLuint))                                                 \
  X(RenderbufferStorage, void, (GLenum, GLenum, GLsizei, GLsizei))                            \
  X(DeleteRenderbuffers, void, (GLsizei, const GLuint*))

struct Gl {
#define BS_DECL(name, ret, args) ret(BS_GLAPI* name) args = nullptr;
  BS_GL_FUNCS(BS_DECL)
  BS_GL_FBO_FUNCS(BS_DECL)
#undef BS_DECL
};

// ------------------------------------------------------------------ shaders
const char* kVertex = R"(
attribute vec3 a_pos;
attribute vec3 a_nrm;
attribute float a_tri;
attribute vec4 a_sel;  // x: 1 selected, 0.5 painted; yzw: painted colour
uniform vec4 u_mx;
uniform vec4 u_my;
uniform vec4 u_mz;
uniform vec4 u_ext;   // extent x, extent y, depth min, depth max
uniform vec3 u_view;
uniform float u_mode; // 0 colour, 1 triangle id
uniform float u_base;
uniform float u_flat;
uniform vec4 u_color;
uniform vec4 u_fill;
uniform vec4 u_selc;
varying vec4 v_col;
void main() {
  vec4 p = vec4(a_pos, 1.0);
  float sx = dot(u_mx, p);
  float sy = dot(u_my, p);
  float d = dot(u_mz, p);
  // screen y grows down; mapping y=0 to NDC -1 makes glReadPixels return
  // the top row first
  gl_Position = vec4(sx / u_ext.x * 2.0 - 1.0, sy / u_ext.y * 2.0 - 1.0,
                     (u_ext.w + u_ext.z - 2.0 * d) / (u_ext.w - u_ext.z), 1.0);
  if (u_mode > 0.5) {
    float id = u_base + a_tri + 1.0;
    float hi = floor(id / 65536.0);
    float rem = id - hi * 65536.0;
    float mid = floor(rem / 256.0);
    float lo = rem - mid * 256.0;
    v_col = vec4(lo, mid, hi, 255.0) / 255.0;
  } else {
    float lit = 0.45 + 0.55 * min(abs(dot(a_nrm, u_view)), 1.0);
    vec4 c = u_flat > 0.5 ? u_fill : u_color;
    if (a_sel.x > 0.75) {
      c = u_selc;
    } else if (a_sel.x > 0.25 && u_flat < 0.5) {
      c = vec4(a_sel.yzw, 1.0);
    } else if (u_flat > 0.5) {
      lit = 1.0;
    }
    v_col = vec4(c.rgb * lit, u_color.a);
  }
}
)";

// Edge lines as screen-space quads (6 vertices per segment): GL line
// width above 1 px is not portable.
const char* kLineVertex = R"(
attribute vec3 a_a;
attribute vec3 a_b;
attribute vec4 a_n1;
attribute vec4 a_n2;
attribute vec4 a_corner; // along 0/1, side 0/1, silhouette candidate
attribute float a_sel;
uniform vec4 u_mx;
uniform vec4 u_my;
uniform vec4 u_mz;
uniform vec4 u_ext;
uniform vec3 u_view;
uniform float u_bias;
uniform vec4 u_width;    // visible, selected, hidden
uniform float u_hidden;  // 1: pass for the parts behind faces
uniform vec4 u_color;
uniform vec4 u_selc;
uniform vec4 u_hidc;
varying vec4 v_col;
varying float v_along;
void main() {
  v_col = vec4(0.0);
  v_along = 0.0;
  if (a_corner.z > 0.5) {
    float d1 = dot(a_n1.xyz, u_view);
    float d2 = dot(a_n2.xyz, u_view);
    // a facet seen exactly edge-on (d = 0) counts as a back one
    if ((d1 > 0.0) == (d2 > 0.0) || u_hidden > 0.5) {
      gl_Position = vec4(2.0, 2.0, 2.0, 1.0); // not a silhouette: clipped
      return;
    }
  }
  vec4 pa = vec4(a_a, 1.0);
  vec4 pb = vec4(a_b, 1.0);
  vec2 sa = vec2(dot(u_mx, pa), dot(u_my, pa));
  vec2 sb = vec2(dot(u_mx, pb), dot(u_my, pb));
  vec2 dir = sb - sa;
  float len = length(dir);
  dir = len > 0.0001 ? dir / len : vec2(1.0, 0.0);
  vec2 nrm = vec2(-dir.y, dir.x);
  float along = a_corner.x;
  bool sel = a_sel > 0.5 && u_hidden < 0.5;
  float w = u_hidden > 0.5 ? u_width.z : (sel ? u_width.y : u_width.x);
  vec2 s = mix(sa, sb, along) + nrm * (a_corner.y * 2.0 - 1.0) * w * 0.5 +
           dir * (along * 2.0 - 1.0) * w * 0.5;
  float d = mix(dot(u_mz, pa), dot(u_mz, pb), along) + u_bias;
  gl_Position = vec4(s.x / u_ext.x * 2.0 - 1.0, s.y / u_ext.y * 2.0 - 1.0,
                     (u_ext.w + u_ext.z - 2.0 * d) / (u_ext.w - u_ext.z), 1.0);
  v_along = along * len;
  v_col = u_hidden > 0.5 ? u_hidc : (sel ? u_selc : u_color);
}
)";

const char* kLineFragment = R"(
uniform vec3 u_dashp; // dash, gap, hidden pass
varying vec4 v_col;
varying float v_along;
void main() {
  if (u_dashp.z > 0.5 && mod(v_along, u_dashp.x + u_dashp.y) > u_dashp.x) discard;
  gl_FragColor = v_col;
}
)";

const char* kFragment = R"(
varying vec4 v_col;
void main() { gl_FragColor = v_col; }
)";

// ------------------------------------------------------------------ worker
class Worker {
 public:
  Worker() : th_([this] { loop(); }) {}
  ~Worker() {
    {
      std::lock_guard<std::mutex> l(m_);
      stop_ = true;
    }
    cv_.notify_all();
    if (th_.joinable()) th_.join();
  }
  void run(const std::function<void()>& f) {
    if (std::this_thread::get_id() == th_.get_id()) {
      f();
      return;
    }
    std::mutex dm;
    std::condition_variable dcv;
    bool done = false;
    {
      std::lock_guard<std::mutex> l(m_);
      q_.push_back([&] {
        f();
        std::lock_guard<std::mutex> g(dm);
        done = true;
        dcv.notify_all();
      });
    }
    cv_.notify_all();
    std::unique_lock<std::mutex> g(dm);
    dcv.wait(g, [&] { return done; });
  }

 private:
  void loop() {
    for (;;) {
      std::function<void()> job;
      {
        std::unique_lock<std::mutex> l(m_);
        cv_.wait(l, [&] { return stop_ || !q_.empty(); });
        if (q_.empty()) return;
        job = std::move(q_.front());
        q_.erase(q_.begin());
      }
      job();
#if defined(_WIN32)
      MSG msg;  // the hidden window gets no input, but keep its queue empty
      while (PeekMessageW(&msg, nullptr, 0, 0, PM_REMOVE)) DispatchMessageW(&msg);
#endif
    }
  }
  std::mutex m_;
  std::condition_variable cv_;
  std::vector<std::function<void()>> q_;
  bool stop_ = false;
  std::thread th_;
};

// ------------------------------------------------------------------ context
struct Context {
  virtual ~Context() = default;
  virtual void* proc(const char* name) = 0;
  bool gles = true;
};

#if defined(BS_GPU_NONE)
Context* create_context(std::string& why) {
  why = "GPU rendering is not implemented on this platform";
  return nullptr;
}
#elif defined(_WIN32)
using PFN_wglCreateContext = HGLRC(WINAPI*)(HDC);
using PFN_wglDeleteContext = BOOL(WINAPI*)(HGLRC);
using PFN_wglMakeCurrent = BOOL(WINAPI*)(HDC, HGLRC);
using PFN_wglGetProcAddress = PROC(WINAPI*)(LPCSTR);

struct WglContext : Context {
  HMODULE lib = nullptr;
  HWND wnd = nullptr;
  HDC dc = nullptr;
  HGLRC rc = nullptr;
  PFN_wglCreateContext createContext = nullptr;
  PFN_wglDeleteContext deleteContext = nullptr;
  PFN_wglMakeCurrent makeCurrent = nullptr;
  PFN_wglGetProcAddress getProc = nullptr;

  ~WglContext() override {
    if (rc) {
      makeCurrent(nullptr, nullptr);
      deleteContext(rc);
    }
    if (dc) ReleaseDC(wnd, dc);
    if (wnd) DestroyWindow(wnd);
    if (lib) FreeLibrary(lib);
  }
  void* proc(const char* name) override {
    PROC p = getProc(name);
    auto v = reinterpret_cast<intptr_t>(p);
    if (v == 0 || v == 1 || v == 2 || v == 3 || v == -1) p = GetProcAddress(lib, name);
    return reinterpret_cast<void*>(p);
  }
  bool init(std::string& why) {
    gles = false;
    lib = LoadLibraryW(L"opengl32.dll");
    if (!lib) return why = "opengl32.dll not found", false;
    createContext = reinterpret_cast<PFN_wglCreateContext>(GetProcAddress(lib, "wglCreateContext"));
    deleteContext = reinterpret_cast<PFN_wglDeleteContext>(GetProcAddress(lib, "wglDeleteContext"));
    makeCurrent = reinterpret_cast<PFN_wglMakeCurrent>(GetProcAddress(lib, "wglMakeCurrent"));
    getProc = reinterpret_cast<PFN_wglGetProcAddress>(GetProcAddress(lib, "wglGetProcAddress"));
    if (!createContext || !deleteContext || !makeCurrent || !getProc)
      return why = "opengl32.dll: wgl functions missing", false;
    HINSTANCE inst = GetModuleHandleW(nullptr);
    WNDCLASSW wc{};
    wc.style = CS_OWNDC;
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = inst;
    wc.lpszClassName = L"BlueSketchGpuContext";
    RegisterClassW(&wc);  // fails harmlessly if already registered
    wnd = CreateWindowExW(0, wc.lpszClassName, L"", WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, inst,
                          nullptr);
    if (!wnd) return why = "CreateWindow failed", false;
    dc = GetDC(wnd);
    PIXELFORMATDESCRIPTOR pfd{};
    pfd.nSize = sizeof(pfd);
    pfd.nVersion = 1;
    pfd.dwFlags = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER;
    pfd.iPixelType = PFD_TYPE_RGBA;
    pfd.cColorBits = 32;
    pfd.cAlphaBits = 8;
    pfd.cDepthBits = 24;
    pfd.iLayerType = PFD_MAIN_PLANE;
    int pf = ChoosePixelFormat(dc, &pfd);
    if (pf == 0) return why = "no OpenGL pixel format", false;
    DescribePixelFormat(dc, pf, sizeof(pfd), &pfd);
    if ((pfd.dwFlags & PFD_GENERIC_FORMAT) && !(pfd.dwFlags & PFD_GENERIC_ACCELERATED))
      return why = "only the GDI software OpenGL is available", false;
    if (!SetPixelFormat(dc, pf, &pfd)) return why = "SetPixelFormat failed", false;
    rc = createContext(dc);
    if (!rc) return why = "wglCreateContext failed", false;
    if (!makeCurrent(dc, rc)) return why = "wglMakeCurrent failed", false;
    return true;
  }
};

Context* create_context(std::string& why) {
  auto* c = new WglContext;
  if (!c->init(why)) {
    delete c;
    return nullptr;
  }
  return c;
}
#else
// EGL (Android, Linux)
using EGLDisplay = void*;
using EGLConfig = void*;
using EGLContext = void*;
using EGLSurface = void*;
using EGLint = int32_t;
using EGLBoolean = unsigned int;
constexpr EGLint EGL_NONE = 0x3038;
constexpr EGLint EGL_RED_SIZE = 0x3024;
constexpr EGLint EGL_GREEN_SIZE = 0x3023;
constexpr EGLint EGL_BLUE_SIZE = 0x3022;
constexpr EGLint EGL_ALPHA_SIZE = 0x3021;
constexpr EGLint EGL_SURFACE_TYPE = 0x3033;
constexpr EGLint EGL_PBUFFER_BIT = 0x0001;
constexpr EGLint EGL_RENDERABLE_TYPE = 0x3040;
constexpr EGLint EGL_OPENGL_ES2_BIT = 0x0004;
constexpr EGLint EGL_WIDTH = 0x3057;
constexpr EGLint EGL_HEIGHT = 0x3056;
constexpr EGLint EGL_CONTEXT_CLIENT_VERSION = 0x3098;
constexpr unsigned EGL_OPENGL_ES_API = 0x30A0;
constexpr unsigned EGL_PLATFORM_SURFACELESS_MESA = 0x31DD;

struct EglContext : Context {
  void* egl = nullptr;
  void* gles2 = nullptr;
  EGLDisplay dpy = nullptr;
  EGLContext ctx = nullptr;
  EGLSurface surf = nullptr;

  EGLDisplay (*getDisplay)(void*) = nullptr;
  EGLBoolean (*initialize)(EGLDisplay, EGLint*, EGLint*) = nullptr;
  EGLBoolean (*terminate)(EGLDisplay) = nullptr;
  EGLBoolean (*bindApi)(unsigned) = nullptr;
  EGLBoolean (*chooseConfig)(EGLDisplay, const EGLint*, EGLConfig*, EGLint, EGLint*) = nullptr;
  EGLContext (*createContext)(EGLDisplay, EGLConfig, EGLContext, const EGLint*) = nullptr;
  EGLBoolean (*destroyContext)(EGLDisplay, EGLContext) = nullptr;
  EGLSurface (*createPbuffer)(EGLDisplay, EGLConfig, const EGLint*) = nullptr;
  EGLBoolean (*destroySurface)(EGLDisplay, EGLSurface) = nullptr;
  EGLBoolean (*makeCurrent)(EGLDisplay, EGLSurface, EGLSurface, EGLContext) = nullptr;
  void* (*getProcAddress)(const char*) = nullptr;

  ~EglContext() override {
    if (dpy) {
      makeCurrent(dpy, nullptr, nullptr, nullptr);
      if (ctx) destroyContext(dpy, ctx);
      if (surf) destroySurface(dpy, surf);
      // eglTerminate is not called: the display is shared with Flutter's
      // own EGL use on some devices
    }
    if (gles2) dlclose(gles2);
    if (egl) dlclose(egl);
  }
  void* proc(const char* name) override {
    void* p = gles2 ? dlsym(gles2, name) : nullptr;
    if (!p && getProcAddress) p = getProcAddress(name);
    return p;
  }
  template <class F>
  bool sym(F& f, const char* name) {
    f = reinterpret_cast<F>(dlsym(egl, name));
    return f != nullptr;
  }
  bool tryDisplay(EGLDisplay d) {
    if (!d) return false;
    EGLint major = 0, minor = 0;
    if (!initialize(d, &major, &minor)) return false;
    dpy = d;
    return true;
  }
  bool init(std::string& why) {
    for (const char* n : {"libEGL.so", "libEGL.so.1"})
      if ((egl = dlopen(n, RTLD_NOW | RTLD_LOCAL))) break;
    if (!egl) return why = "libEGL not found", false;
    if (!sym(getDisplay, "eglGetDisplay") || !sym(initialize, "eglInitialize") ||
        !sym(terminate, "eglTerminate") || !sym(bindApi, "eglBindAPI") ||
        !sym(chooseConfig, "eglChooseConfig") || !sym(createContext, "eglCreateContext") ||
        !sym(destroyContext, "eglDestroyContext") || !sym(createPbuffer, "eglCreatePbufferSurface") ||
        !sym(destroySurface, "eglDestroySurface") || !sym(makeCurrent, "eglMakeCurrent") ||
        !sym(getProcAddress, "eglGetProcAddress"))
      return why = "libEGL: functions missing", false;
    if (!tryDisplay(getDisplay(nullptr))) {
      // headless Linux (tests, CI): Mesa's surfaceless platform
      using GetPlatformDisplay = EGLDisplay (*)(unsigned, void*, const EGLint*);
      auto gpd = reinterpret_cast<GetPlatformDisplay>(getProcAddress("eglGetPlatformDisplayEXT"));
      if (!gpd || !tryDisplay(gpd(EGL_PLATFORM_SURFACELESS_MESA, nullptr, nullptr)))
        return why = "eglInitialize failed", false;
    }
    bindApi(EGL_OPENGL_ES_API);
    const EGLint pbufAttrs[] = {EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE,
                                EGL_OPENGL_ES2_BIT, EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8,
                                EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE};
    const EGLint anyAttrs[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT, EGL_NONE};
    EGLConfig cfg = nullptr;
    EGLint n = 0;
    bool pbuf = chooseConfig(dpy, pbufAttrs, &cfg, 1, &n) && n > 0;
    if (!pbuf && !(chooseConfig(dpy, anyAttrs, &cfg, 1, &n) && n > 0))
      return why = "no OpenGL ES 2 config", false;
    const EGLint ctxAttrs[] = {EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE};
    ctx = createContext(dpy, cfg, nullptr, ctxAttrs);
    if (!ctx) return why = "eglCreateContext failed", false;
    if (pbuf) {
      const EGLint sa[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
      surf = createPbuffer(dpy, cfg, sa);
    }
    // all drawing goes to our own framebuffer object; without a pbuffer
    // the context is made current surfaceless (EGL_KHR_surfaceless_context)
    if (!makeCurrent(dpy, surf, surf, ctx)) return why = "eglMakeCurrent failed", false;
    for (const char* n2 : {"libGLESv2.so", "libGLESv2.so.2"})
      if ((gles2 = dlopen(n2, RTLD_NOW | RTLD_LOCAL))) break;
    return true;
  }
};

Context* create_context(std::string& why) {
  auto* c = new EglContext;
  if (!c->init(why)) {
    delete c;
    return nullptr;
  }
  return c;
}
#endif

// ------------------------------------------------------------------ renderer
struct Mesh {
  GLuint vbo = 0;  // per vertex: pos xyz, normal xyz, triangle index (7 floats)
  GLuint sel = 0;  // per vertex: 4 bytes, see uploadLook
  int32_t nTris = 0;
  std::vector<uint8_t> selected;  // per triangle, empty = none
  std::vector<uint32_t> colors;   // per triangle, empty = not painted
};

struct Lines {
  GLuint vbo = 0;  // per vertex: a xyz, b xyz (floats), n1, n2 (4 bytes), corner (4 bytes)
  GLuint sel = 0;  // per vertex: 4 bytes, first = selected
  int32_t n = 0;
};
constexpr int kLineStride = 6 * 4 + 12;

struct Target {
  GLuint fbo = 0, tex = 0, depth = 0;
  int w = 0, h = 0;
};

class Renderer {
 public:
  bool ok = false;
  std::string info;

  void init() {
    if (const char* e = std::getenv("BLUESKETCH_NO_GPU"); e && *e && std::strcmp(e, "0") != 0) {
      info = "disabled by BLUESKETCH_NO_GPU";
      return;
    }
    std::string why;
    ctx_ = create_context(why);
    if (!ctx_) {
      info = why;
      return;
    }
    if (!load(why) || !buildProgram(why)) {
      info = why;
      return;
    }
    gl_.GetIntegerv(GL_MAX_TEXTURE_SIZE, &maxSize_);
    GLint rb = 0;
    gl_.GetIntegerv(GL_MAX_RENDERBUFFER_SIZE, &rb);
    if (rb > 0) maxSize_ = std::min(maxSize_, rb);
    auto str = [&](GLenum e) {
      const unsigned char* s = gl_.GetString(e);
      return s ? std::string(reinterpret_cast<const char*>(s)) : std::string("?");
    };
    info = str(GL_RENDERER) + " | " + str(GL_VERSION) + " | " + str(GL_VENDOR);
    ok = true;
    if (!selfTest()) {
      ok = false;
      info = "self test failed: " + info;
    }
  }

  int32_t createMesh(const float* pos, const float* nrm, int32_t nv, const uint32_t* idx, int32_t nt) {
    if (!ok || !pos || !idx || nv <= 0 || nt <= 0) return 0;
    std::vector<float> v(static_cast<size_t>(nt) * 3 * 7);
    float* o = v.data();
    for (int32_t t = 0; t < nt; t++) {
      for (int j = 0; j < 3; j++) {
        uint32_t i = idx[t * 3 + j];
        if (i >= static_cast<uint32_t>(nv)) return 0;
        o[0] = pos[i * 3];
        o[1] = pos[i * 3 + 1];
        o[2] = pos[i * 3 + 2];
        o[3] = nrm ? nrm[i * 3] : 0.f;
        o[4] = nrm ? nrm[i * 3 + 1] : 0.f;
        o[5] = nrm ? nrm[i * 3 + 2] : 1.f;
        o[6] = static_cast<float>(t);
        o += 7;
      }
    }
    Mesh m;
    m.nTris = nt;
    gl_.GenBuffers(1, &m.vbo);
    gl_.BindBuffer(GL_ARRAY_BUFFER, m.vbo);
    gl_.BufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(v.size() * sizeof(float)), v.data(),
                   GL_STATIC_DRAW);
    std::vector<uint8_t> s(static_cast<size_t>(nt) * 3 * 4, 0);
    gl_.GenBuffers(1, &m.sel);
    gl_.BindBuffer(GL_ARRAY_BUFFER, m.sel);
    gl_.BufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(s.size()), s.data(), GL_DYNAMIC_DRAW);
    gl_.BindBuffer(GL_ARRAY_BUFFER, 0);
    if (gl_.GetError() != 0) {
      gl_.DeleteBuffers(1, &m.vbo);
      gl_.DeleteBuffers(1, &m.sel);
      return 0;
    }
    int32_t h = ++nextMesh_;
    meshes_[h] = m;
    return h;
  }

  void destroyMesh(int32_t h) {
    auto it = meshes_.find(h);
    if (it == meshes_.end()) return;
    gl_.DeleteBuffers(1, &it->second.vbo);
    gl_.DeleteBuffers(1, &it->second.sel);
    meshes_.erase(it);
  }

  int32_t createLines(const float* seg, const float* nrm, int32_t n) {
    if (!ok || !seg || n <= 0) return 0;
    std::vector<uint8_t> v(static_cast<size_t>(n) * 6 * kLineStride);
    auto packNormal = [](const float* p, uint8_t* o) {
      float l = std::sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]);
      float k = l > 0 ? 127.f / l : 0.f;
      for (int i = 0; i < 3; i++)
        o[i] = static_cast<uint8_t>(static_cast<int8_t>(std::lround(p[i] * k)));
      o[3] = 0;
    };
    // two triangles: (0,0) (1,0) (1,1) / (0,0) (1,1) (0,1) as (along, side)
    static const uint8_t corners[6][2] = {{0, 0}, {255, 0}, {255, 255}, {0, 0}, {255, 255}, {0, 255}};
    uint8_t* o = v.data();
    for (int32_t i = 0; i < n; i++) {
      for (int c = 0; c < 6; c++) {
        std::memcpy(o, seg + i * 6, 6 * sizeof(float));
        if (nrm) {
          packNormal(nrm + i * 6, o + 24);
          packNormal(nrm + i * 6 + 3, o + 28);
        } else {
          std::memset(o + 24, 0, 8);
        }
        o[32] = corners[c][0];
        o[33] = corners[c][1];
        o[34] = nrm ? 255 : 0;
        o[35] = 0;
        o += kLineStride;
      }
    }
    Lines l;
    l.n = n;
    gl_.GenBuffers(1, &l.vbo);
    gl_.BindBuffer(GL_ARRAY_BUFFER, l.vbo);
    gl_.BufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(v.size()), v.data(), GL_STATIC_DRAW);
    std::vector<uint8_t> s(static_cast<size_t>(n) * 6 * 4, 0);
    gl_.GenBuffers(1, &l.sel);
    gl_.BindBuffer(GL_ARRAY_BUFFER, l.sel);
    gl_.BufferData(GL_ARRAY_BUFFER, static_cast<GLsizeiptr>(s.size()), s.data(), GL_DYNAMIC_DRAW);
    gl_.BindBuffer(GL_ARRAY_BUFFER, 0);
    if (gl_.GetError() != 0) {
      gl_.DeleteBuffers(1, &l.vbo);
      gl_.DeleteBuffers(1, &l.sel);
      return 0;
    }
    int32_t h = ++nextMesh_;
    lines_[h] = l;
    return h;
  }

  void destroyLines(int32_t h) {
    auto it = lines_.find(h);
    if (it == lines_.end()) return;
    gl_.DeleteBuffers(1, &it->second.vbo);
    gl_.DeleteBuffers(1, &it->second.sel);
    lines_.erase(it);
  }

  int32_t setLineSelection(int32_t h, const uint8_t* sel) {
    auto it = lines_.find(h);
    if (it == lines_.end()) return BS_ERR_NOT_FOUND;
    const Lines& l = it->second;
    std::vector<uint8_t> s(static_cast<size_t>(l.n) * 6 * 4, 0);
    if (sel)
      for (int32_t i = 0; i < l.n; i++)
        if (sel[i])
          for (int c = 0; c < 6; c++) s[(i * 6 + c) * 4] = 255;
    gl_.BindBuffer(GL_ARRAY_BUFFER, l.sel);
    gl_.BufferSubData(GL_ARRAY_BUFFER, 0, static_cast<GLsizeiptr>(s.size()), s.data());
    gl_.BindBuffer(GL_ARRAY_BUFFER, 0);
    return BS_OK;
  }

  int32_t setSelection(int32_t h, const uint8_t* sel) {
    auto it = meshes_.find(h);
    if (it == meshes_.end()) return BS_ERR_NOT_FOUND;
    Mesh& m = it->second;
    m.selected.assign(sel ? sel : nullptr, sel ? sel + m.nTris : nullptr);
    return uploadLook(m);
  }

  int32_t setColors(int32_t h, const uint32_t* rgba) {
    auto it = meshes_.find(h);
    if (it == meshes_.end()) return BS_ERR_NOT_FOUND;
    Mesh& m = it->second;
    m.colors.assign(rgba ? rgba : nullptr, rgba ? rgba + m.nTris : nullptr);
    return uploadLook(m);
  }

  // Selection and painted colours share one buffer.
  int32_t uploadLook(const Mesh& m) {
    std::vector<uint8_t> s(static_cast<size_t>(m.nTris) * 3 * 4, 0);
    for (size_t t = 0; t < static_cast<size_t>(m.nTris); t++) {
      const uint32_t c = m.colors.empty() ? 0 : m.colors[t];
      const bool on = !m.selected.empty() && m.selected[t];
      if (!c && !on) continue;
      for (size_t k = 0; k < 3; k++) {
        uint8_t* o = &s[(t * 3 + k) * 4];
        o[0] = on ? 255 : 128;
        o[1] = static_cast<uint8_t>(c >> 24);
        o[2] = static_cast<uint8_t>(c >> 16);
        o[3] = static_cast<uint8_t>(c >> 8);
      }
    }
    gl_.BindBuffer(GL_ARRAY_BUFFER, m.sel);
    gl_.BufferSubData(GL_ARRAY_BUFFER, 0, static_cast<GLsizeiptr>(s.size()), s.data());
    gl_.BindBuffer(GL_ARRAY_BUFFER, 0);
    return BS_OK;
  }

  int32_t render(const bs_gpu_view& v, const bs_gpu_draw* draws, int32_t n, int32_t cw, int32_t ch,
                 uint8_t* color, int32_t iw, int32_t ih, int32_t* ids,
                 const bs_gpu_line_draw* lines = nullptr, int32_t nl = 0, float bias = 0) {
    if (!ok) return BS_ERR_STATE;
    if (n < 0 || (n > 0 && !draws) || !(v.width > 0) || !(v.height > 0)) return BS_ERR_INVALID_ARG;
    if (nl < 0 || (nl > 0 && !lines)) return BS_ERR_INVALID_ARG;
    if (color && cw > 0 && ch > 0) {
      if (cw <= 0 || ch <= 0 || cw > maxSize_ || ch > maxSize_) return BS_ERR_INVALID_ARG;
      if (!pass(v, draws, n, cw, ch, v.width, v.height, false, color_, nl > 0))
        return BS_ERR_INTERNAL;
      if (nl > 0) linePass(v, lines, nl, bias, v.width, v.height);
      gl_.ReadPixels(0, 0, cw, ch, GL_RGBA, GL_UNSIGNED_BYTE, color);
    }
    if (ids && iw > 0 && ih > 0) {
      if (iw <= 0 || ih <= 0 || iw > maxSize_ || ih > maxSize_ || !(v.id_cell > 0))
        return BS_ERR_INVALID_ARG;
      if (!pass(v, draws, n, iw, ih, iw * v.id_cell, ih * v.id_cell, true, id_))
        return BS_ERR_INTERNAL;
      // RGBA bytes (id + 1 in r | g<<8 | b<<16, 0 = empty) -> id or -1
      gl_.ReadPixels(0, 0, iw, ih, GL_RGBA, GL_UNSIGNED_BYTE, ids);
      auto* u = reinterpret_cast<uint8_t*>(ids);
      const size_t cnt = static_cast<size_t>(iw) * ih;
      for (size_t i = 0; i < cnt; i++) {
        const uint8_t* p = u + i * 4;
        ids[i] = static_cast<int32_t>(p[0] | (p[1] << 8) | (p[2] << 16)) - 1;
      }
    }
    gl_.BindFramebuffer(GL_FRAMEBUFFER, 0);
    return gl_.GetError() == 0 ? BS_OK : BS_ERR_INTERNAL;
  }

  ~Renderer() {
    if (ctx_) {
      for (auto& [h, m] : meshes_) {
        gl_.DeleteBuffers(1, &m.vbo);
        gl_.DeleteBuffers(1, &m.sel);
      }
      for (auto& [h, l] : lines_) {
        gl_.DeleteBuffers(1, &l.vbo);
        gl_.DeleteBuffers(1, &l.sel);
      }
      freeTarget(color_);
      freeTarget(id_);
      delete ctx_;
    }
  }

 private:
  bool load(std::string& why) {
    bool good = true;
#define BS_LOAD(name, ret, args)                                                   \
  gl_.name = reinterpret_cast<ret(BS_GLAPI*) args>(ctx_->proc("gl" #name));        \
  if (!gl_.name) {                                                                 \
    why = "missing gl" #name;                                                      \
    good = false;                                                                  \
  }
    BS_GL_FUNCS(BS_LOAD)
#undef BS_LOAD
    if (!good) return false;
#define BS_LOAD_FBO(name, ret, args)                                               \
  gl_.name = reinterpret_cast<ret(BS_GLAPI*) args>(ctx_->proc("gl" #name));        \
  if (!gl_.name)                                                                   \
    gl_.name = reinterpret_cast<ret(BS_GLAPI*) args>(ctx_->proc("gl" #name "EXT")); \
  if (!gl_.name) {                                                                 \
    why = "no framebuffer objects (gl" #name ")";                                  \
    good = false;                                                                  \
  }
    BS_GL_FBO_FUNCS(BS_LOAD_FBO)
#undef BS_LOAD_FBO
    return good;
  }

  GLuint compile(GLenum type, const char* body, std::string& why) {
    std::string src = ctx_->gles ? "#version 100\n" : "#version 120\n#define highp\n#define mediump\n";
    if (ctx_->gles)
      src += type == GL_VERTEX_SHADER
                 ? "precision highp float;\n"
                 : "#ifdef GL_FRAGMENT_PRECISION_HIGH\nprecision highp float;\n#else\n"
                   "precision mediump float;\n#endif\n";
    src += body;
    GLuint s = gl_.CreateShader(type);
    if (!s) return why = "glCreateShader failed", 0;
    const char* p = src.c_str();
    gl_.ShaderSource(s, 1, &p, nullptr);
    gl_.CompileShader(s);
    GLint okc = 0;
    gl_.GetShaderiv(s, GL_COMPILE_STATUS, &okc);
    if (!okc) {
      char log[1024] = {0};
      gl_.GetShaderInfoLog(s, sizeof(log) - 1, nullptr, log);
      why = std::string("shader: ") + log;
      gl_.DeleteShader(s);
      return 0;
    }
    return s;
  }

  bool buildProgram(std::string& why) {
    GLuint vs = compile(GL_VERTEX_SHADER, kVertex, why);
    if (!vs) return false;
    GLuint fs = compile(GL_FRAGMENT_SHADER, kFragment, why);
    if (!fs) return false;
    prog_ = gl_.CreateProgram();
    gl_.AttachShader(prog_, vs);
    gl_.AttachShader(prog_, fs);
    gl_.BindAttribLocation(prog_, 0, "a_pos");
    gl_.BindAttribLocation(prog_, 1, "a_nrm");
    gl_.BindAttribLocation(prog_, 2, "a_tri");
    gl_.BindAttribLocation(prog_, 3, "a_sel");
    gl_.LinkProgram(prog_);
    gl_.DeleteShader(vs);
    gl_.DeleteShader(fs);
    GLint okl = 0;
    gl_.GetProgramiv(prog_, GL_LINK_STATUS, &okl);
    if (!okl) {
      char log[1024] = {0};
      gl_.GetProgramInfoLog(prog_, sizeof(log) - 1, nullptr, log);
      why = std::string("link: ") + log;
      return false;
    }
    for (auto& [name, loc] : std::initializer_list<std::pair<const char*, GLint*>>{
             {"u_mx", &uMx_}, {"u_my", &uMy_}, {"u_mz", &uMz_}, {"u_ext", &uExt_},
             {"u_view", &uView_}, {"u_mode", &uMode_}, {"u_base", &uBase_}, {"u_flat", &uFlat_},
             {"u_color", &uColor_}, {"u_fill", &uFill_}, {"u_selc", &uSel_}})
      *loc = gl_.GetUniformLocation(prog_, name);
    return buildLineProgram(why);
  }

  bool buildLineProgram(std::string& why) {
    GLuint vs = compile(GL_VERTEX_SHADER, kLineVertex, why);
    if (!vs) return false;
    GLuint fs = compile(GL_FRAGMENT_SHADER, kLineFragment, why);
    if (!fs) return false;
    lprog_ = gl_.CreateProgram();
    gl_.AttachShader(lprog_, vs);
    gl_.AttachShader(lprog_, fs);
    const char* attrs[] = {"a_a", "a_b", "a_n1", "a_n2", "a_corner", "a_sel"};
    for (GLuint i = 0; i < 6; i++) gl_.BindAttribLocation(lprog_, i, attrs[i]);
    gl_.LinkProgram(lprog_);
    gl_.DeleteShader(vs);
    gl_.DeleteShader(fs);
    GLint okl = 0;
    gl_.GetProgramiv(lprog_, GL_LINK_STATUS, &okl);
    if (!okl) {
      char log[1024] = {0};
      gl_.GetProgramInfoLog(lprog_, sizeof(log) - 1, nullptr, log);
      why = std::string("line link: ") + log;
      return false;
    }
    for (auto& [name, loc] : std::initializer_list<std::pair<const char*, GLint*>>{
             {"u_mx", &lMx_}, {"u_my", &lMy_}, {"u_mz", &lMz_}, {"u_ext", &lExt_},
             {"u_view", &lView_}, {"u_bias", &lBias_}, {"u_width", &lWidth_},
             {"u_hidden", &lHidden_}, {"u_color", &lColor_}, {"u_selc", &lSel_},
             {"u_hidc", &lHid_}, {"u_dashp", &lDash_}})
      *loc = gl_.GetUniformLocation(lprog_, name);
    return true;
  }

  // Lines over the faces already in the bound colour target: the parts
  // behind faces first (dashed, depth GREATER), then the visible ones.
  void linePass(const bs_gpu_view& v, const bs_gpu_line_draw* lines, int32_t nl, float bias,
                float extX, float extY) {
    gl_.UseProgram(lprog_);
    gl_.Uniform4f(lMx_, v.m[0], v.m[1], v.m[2], v.m[3]);
    gl_.Uniform4f(lMy_, v.m[4], v.m[5], v.m[6], v.m[7]);
    gl_.Uniform4f(lMz_, v.m[8], v.m[9], v.m[10], v.m[11]);
    float dmax = v.depth_max > v.depth_min ? v.depth_max : v.depth_min + 1.f;
    gl_.Uniform4f(lExt_, extX, extY, v.depth_min, dmax);
    gl_.Uniform3f(lView_, v.view_dir[0], v.view_dir[1], v.view_dir[2]);
    gl_.Uniform1f(lBias_, bias);
    gl_.Enable(GL_BLEND);
    gl_.BlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    gl_.DepthMask(0);
    for (GLuint i = 0; i < 6; i++) gl_.EnableVertexAttribArray(i);
    for (int hidden = 1; hidden >= 0; hidden--) {
      gl_.DepthFunc(hidden ? GL_GREATER : GL_LEQUAL);
      gl_.Uniform1f(lHidden_, static_cast<float>(hidden));
      for (int32_t i = 0; i < nl; i++) {
        const bs_gpu_line_draw& d = lines[i];
        auto it = lines_.find(d.lines);
        if (it == lines_.end()) continue;
        if (hidden && (d.hidden_rgba & 0xFF) == 0) continue;
        const Lines& l = it->second;
        float c[4];
        rgba(d.color_rgba, c);
        gl_.Uniform4f(lColor_, c[0], c[1], c[2], c[3]);
        rgba(d.sel_rgba, c);
        gl_.Uniform4f(lSel_, c[0], c[1], c[2], c[3]);
        rgba(d.hidden_rgba, c);
        gl_.Uniform4f(lHid_, c[0], c[1], c[2], c[3]);
        gl_.Uniform4f(lWidth_, d.width, d.sel_width, d.hidden_width, 0);
        gl_.Uniform3f(lDash_, d.dash > 0 ? d.dash : 5.f, d.gap > 0 ? d.gap : 4.f,
                      static_cast<float>(hidden));
        gl_.BindBuffer(GL_ARRAY_BUFFER, l.vbo);
        gl_.VertexAttribPointer(0, 3, GL_FLOAT, 0, kLineStride, reinterpret_cast<const void*>(0));
        gl_.VertexAttribPointer(1, 3, GL_FLOAT, 0, kLineStride, reinterpret_cast<const void*>(12));
        gl_.VertexAttribPointer(2, 4, GL_BYTE, 1, kLineStride, reinterpret_cast<const void*>(24));
        gl_.VertexAttribPointer(3, 4, GL_BYTE, 1, kLineStride, reinterpret_cast<const void*>(28));
        gl_.VertexAttribPointer(4, 4, GL_UNSIGNED_BYTE, 1, kLineStride,
                                reinterpret_cast<const void*>(32));
        gl_.BindBuffer(GL_ARRAY_BUFFER, l.sel);
        gl_.VertexAttribPointer(5, 1, GL_UNSIGNED_BYTE, 1, 4, reinterpret_cast<const void*>(0));
        gl_.DrawArrays(GL_TRIANGLES, 0, l.n * 6);
      }
    }
    for (GLuint i = 0; i < 6; i++) gl_.DisableVertexAttribArray(i);
    gl_.BindBuffer(GL_ARRAY_BUFFER, 0);
    gl_.DepthMask(1);
    gl_.DepthFunc(GL_LESS);
    gl_.Disable(GL_BLEND);
  }

  void freeTarget(Target& t) {
    if (t.fbo) gl_.DeleteFramebuffers(1, &t.fbo);
    if (t.tex) gl_.DeleteTextures(1, &t.tex);
    if (t.depth) gl_.DeleteRenderbuffers(1, &t.depth);
    t = Target{};
  }

  bool ensureTarget(Target& t, int w, int h) {
    if (t.fbo && t.w == w && t.h == h) {
      gl_.BindFramebuffer(GL_FRAMEBUFFER, t.fbo);
      return true;
    }
    freeTarget(t);
    gl_.GenTextures(1, &t.tex);
    gl_.BindTexture(GL_TEXTURE_2D, t.tex);
    gl_.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    gl_.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    gl_.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl_.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl_.TexImage2D(GL_TEXTURE_2D, 0, ctx_->gles ? GL_RGBA : GL_RGBA8, w, h, 0, GL_RGBA,
                   GL_UNSIGNED_BYTE, nullptr);
    gl_.BindTexture(GL_TEXTURE_2D, 0);
    gl_.GenFramebuffers(1, &t.fbo);
    gl_.BindFramebuffer(GL_FRAMEBUFFER, t.fbo);
    gl_.FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t.tex, 0);
    gl_.GenRenderbuffers(1, &t.depth);
    gl_.BindRenderbuffer(GL_RENDERBUFFER, t.depth);
    // 24-bit depth where available (GLES: OES_depth24), else 16-bit
    for (GLenum fmt : {GL_DEPTH_COMPONENT24, GL_DEPTH_COMPONENT16}) {
      while (gl_.GetError() != 0) {
      }
      gl_.RenderbufferStorage(GL_RENDERBUFFER, fmt, w, h);
      if (gl_.GetError() != 0) continue;
      gl_.FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, t.depth);
      if (gl_.CheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
        t.w = w;
        t.h = h;
        return true;
      }
    }
    freeTarget(t);
    return false;
  }

  static void rgba(uint32_t c, float out[4]) {
    out[0] = ((c >> 24) & 0xFF) / 255.f;
    out[1] = ((c >> 16) & 0xFF) / 255.f;
    out[2] = ((c >> 8) & 0xFF) / 255.f;
    out[3] = (c & 0xFF) / 255.f;
  }

  // Translucent draws come last, only their nearest layer shows. keepDepth:
  // leave the depth of the opaque ones alone, for the lines.
  bool pass(const bs_gpu_view& v, const bs_gpu_draw* draws, int32_t n, int w, int h, float extX,
            float extY, bool idMode, Target& t, bool keepDepth = false) {
    if (!ensureTarget(t, w, h)) return false;
    gl_.Viewport(0, 0, w, h);
    gl_.Disable(GL_DITHER);  // dithering would corrupt triangle ids
    gl_.Disable(GL_BLEND);
    gl_.Disable(GL_CULL_FACE);
    gl_.Disable(GL_SCISSOR_TEST);
    gl_.Enable(GL_DEPTH_TEST);
    gl_.DepthFunc(GL_LESS);
    gl_.DepthMask(1);
    gl_.ClearColor(0, 0, 0, 0);
    gl_.Clear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
    gl_.PixelStorei(GL_PACK_ALIGNMENT, 1);
    gl_.UseProgram(prog_);
    gl_.Uniform4f(uMx_, v.m[0], v.m[1], v.m[2], v.m[3]);
    gl_.Uniform4f(uMy_, v.m[4], v.m[5], v.m[6], v.m[7]);
    gl_.Uniform4f(uMz_, v.m[8], v.m[9], v.m[10], v.m[11]);
    float dmax = v.depth_max > v.depth_min ? v.depth_max : v.depth_min + 1.f;
    gl_.Uniform4f(uExt_, extX, extY, v.depth_min, dmax);
    gl_.Uniform3f(uView_, v.view_dir[0], v.view_dir[1], v.view_dir[2]);
    gl_.Uniform1f(uMode_, idMode ? 1.f : 0.f);
    gl_.Uniform1f(uFlat_, v.flat_fill ? 1.f : 0.f);
    float c[4];
    rgba(v.fill_rgba, c);
    gl_.Uniform4f(uFill_, c[0], c[1], c[2], c[3]);
    rgba(v.sel_rgba, c);
    gl_.Uniform4f(uSel_, c[0], c[1], c[2], c[3]);
    gl_.EnableVertexAttribArray(0);
    gl_.EnableVertexAttribArray(1);
    gl_.EnableVertexAttribArray(2);
    gl_.EnableVertexAttribArray(3);
    auto clear = [&](const bs_gpu_draw& d) { return !idMode && (d.color_rgba & 0xFF) < 0xFF; };
    bool veil = false;
    for (int32_t i = 0; i < n; i++) veil = veil || clear(draws[i]);
    drawMeshes(draws, n, [&](const bs_gpu_draw& d) { return !clear(d); });
    if (veil) {
      gl_.Uniform1f(uFlat_, 0.f);
      gl_.Enable(GL_BLEND);
      // depth only, then the colour of what is left in front
      gl_.BlendFuncSeparate(GL_ZERO, GL_ONE, GL_ZERO, GL_ONE);
      drawMeshes(draws, n, clear);
      gl_.DepthMask(0);
      gl_.DepthFunc(GL_LEQUAL);
      gl_.BlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
      drawMeshes(draws, n, clear);
      gl_.DepthMask(1);
      gl_.DepthFunc(GL_LESS);
      if (keepDepth) {
        gl_.Clear(GL_DEPTH_BUFFER_BIT);
        gl_.BlendFuncSeparate(GL_ZERO, GL_ONE, GL_ZERO, GL_ONE);
        drawMeshes(draws, n, [&](const bs_gpu_draw& d) { return !clear(d); });
      }
      gl_.Disable(GL_BLEND);
    }
    gl_.DisableVertexAttribArray(0);
    gl_.DisableVertexAttribArray(1);
    gl_.DisableVertexAttribArray(2);
    gl_.DisableVertexAttribArray(3);
    gl_.BindBuffer(GL_ARRAY_BUFFER, 0);
    return true;
  }

  template <class F>
  void drawMeshes(const bs_gpu_draw* draws, int32_t n, F&& want) {
    float c[4];
    for (int32_t i = 0; i < n; i++) {
      auto it = meshes_.find(draws[i].mesh);
      if (it == meshes_.end() || !want(draws[i])) continue;
      const Mesh& m = it->second;
      rgba(draws[i].color_rgba, c);
      gl_.Uniform4f(uColor_, c[0], c[1], c[2], c[3]);
      gl_.Uniform1f(uBase_, static_cast<float>(draws[i].id_base));
      gl_.BindBuffer(GL_ARRAY_BUFFER, m.vbo);
      const GLsizei stride = 7 * sizeof(float);
      gl_.VertexAttribPointer(0, 3, GL_FLOAT, 0, stride, reinterpret_cast<const void*>(0));
      gl_.VertexAttribPointer(1, 3, GL_FLOAT, 0, stride,
                              reinterpret_cast<const void*>(3 * sizeof(float)));
      gl_.VertexAttribPointer(2, 1, GL_FLOAT, 0, stride,
                              reinterpret_cast<const void*>(6 * sizeof(float)));
      gl_.BindBuffer(GL_ARRAY_BUFFER, m.sel);
      gl_.VertexAttribPointer(3, 4, GL_UNSIGNED_BYTE, 1, 4, reinterpret_cast<const void*>(0));
      gl_.DrawArrays(GL_TRIANGLES, 0, m.nTris * 3);
    }
  }

  // Two triangles splitting a 40x20 view into a front-left and back-right
  // half, with an overlap where the nearer one must win.
  bool selfTest() {
    const float pos[] = {0, 0, 1, 24, 0, 1, 0, 20, 1,  // near, ids 1
                         16, 0, 0, 40, 0, 0, 40, 20, 0, 16, 20, 0};
    const uint32_t idx[] = {0, 1, 2, 3, 4, 5, 3, 5, 6};
    int32_t h = createMesh(pos, nullptr, 7, idx, 3);
    if (!h) return false;
    bs_gpu_view v{};
    v.m[0] = 1;   // sx = x
    v.m[5] = 1;   // sy = y
    v.m[10] = 1;  // depth = z
    v.depth_min = -1;
    v.depth_max = 2;
    v.width = 40;
    v.height = 20;
    v.view_dir[2] = 1;
    v.id_cell = 2;
    v.sel_rgba = 0xFF0000FF;
    bs_gpu_draw d{h, 100, 0x808080FF};
    std::vector<int32_t> ids(20 * 10);
    std::vector<uint8_t> col(40 * 20 * 4);
    bool good = render(v, &d, 1, 40, 20, col.data(), 20, 10, ids.data()) == BS_OK;
    auto at = [&](int x, int y) { return ids[y * 20 + x]; };
    // top-left: near triangle (local 0); right: far quad (local 1/2);
    // bottom-left corner below the near triangle's hypotenuse: empty
    good = good && at(1, 1) == 100 && (at(18, 5) == 101 || at(18, 5) == 102);
    good = good && at(8, 1) == 100;  // overlap, near wins
    good = good && at(1, 9) == -1;
    good = good && col[(1 * 40 + 1) * 4 + 3] == 255 && col[(19 * 40 + 1) * 4 + 3] == 0;
    // screen top row first: the near triangle is at the top-left
    good = good && col[(1 * 40 + 1) * 4] == 128;
    destroyMesh(h);
    return good && gridTest();
  }

  // A 150x150 quad grid (45 000 triangles, ids from 1 000 000): every id
  // pixel away from triangle borders must name its triangle exactly. Catches
  // drivers that lose precision in the id encoding or read back rows in
  // another order.
  bool gridTest() {
    const int N = 150;
    const float q = 3;  // px per quad
    std::vector<float> pos;
    pos.reserve((N + 1) * (N + 1) * 3);
    for (int j = 0; j <= N; j++)
      for (int i = 0; i <= N; i++) {
        pos.push_back(i * q);
        pos.push_back(j * q);
        pos.push_back(0.001f * (i + 2 * j));
      }
    std::vector<uint32_t> idx;
    idx.reserve(N * N * 6);
    for (int j = 0; j < N; j++)
      for (int i = 0; i < N; i++) {
        uint32_t k = j * (N + 1) + i;
        uint32_t t[6] = {k, k + 1, k + N + 2, k, k + N + 2, k + N + 1};
        idx.insert(idx.end(), t, t + 6);
      }
    int32_t h = createMesh(pos.data(), nullptr, (N + 1) * (N + 1), idx.data(), N * N * 2);
    if (!h) return false;
    bs_gpu_view v{};
    v.m[0] = 1;
    v.m[5] = 1;
    v.m[10] = 1;
    v.depth_min = -1;
    v.depth_max = 1;
    v.width = N * q;
    v.height = N * q;
    v.view_dir[2] = 1;
    v.id_cell = 2;
    const int iw = static_cast<int>(N * q / 2), ih = iw;
    const int32_t base = 1000000;
    bs_gpu_draw d{h, base, 0x808080FF};
    std::vector<int32_t> ids(static_cast<size_t>(iw) * ih);
    bool good = render(v, &d, 1, 0, 0, nullptr, iw, ih, ids.data()) == BS_OK;
    destroyMesh(h);
    if (!good) return false;
    int checked = 0, bad = 0;
    for (int y = 0; y < ih; y++)
      for (int x = 0; x < iw; x++) {
        float sx = (x + 0.5f) * 2 / q, sy = (y + 0.5f) * 2 / q;
        int i = static_cast<int>(sx), j = static_cast<int>(sy);
        float fx = sx - i, fy = sy - j;
        if (i >= N || j >= N || fx < 0.05f || fx > 0.95f || fy < 0.05f || fy > 0.95f ||
            std::fabs(fx - fy) < 0.05f)
          continue;
        int32_t want = base + (j * N + i) * 2 + (fy > fx ? 1 : 0);
        checked++;
        if (ids[static_cast<size_t>(y) * iw + x] != want) bad++;
      }
    return checked > 1000 && bad == 0;
  }

  Context* ctx_ = nullptr;
  Gl gl_;
  GLuint prog_ = 0;
  GLint uMx_ = -1, uMy_ = -1, uMz_ = -1, uExt_ = -1, uView_ = -1, uMode_ = -1, uBase_ = -1,
        uFlat_ = -1, uColor_ = -1, uFill_ = -1, uSel_ = -1;
  GLuint lprog_ = 0;
  GLint lMx_ = -1, lMy_ = -1, lMz_ = -1, lExt_ = -1, lView_ = -1, lBias_ = -1, lWidth_ = -1,
        lHidden_ = -1, lColor_ = -1, lSel_ = -1, lHid_ = -1, lDash_ = -1;
  GLint maxSize_ = 2048;
  std::map<int32_t, Lines> lines_;
  std::map<int32_t, Mesh> meshes_;
  int32_t nextMesh_ = 0;
  Target color_, id_;
};

std::mutex g_initMu;
Worker* g_worker = nullptr;
Renderer* g_renderer = nullptr;
std::atomic<int> g_state{0};  // 0 not tried, 1 available, -1 unavailable

bool ensure() {
  int s = g_state.load();
  if (s != 0) return s > 0;
  std::lock_guard<std::mutex> l(g_initMu);
  if (g_state.load() != 0) return g_state.load() > 0;
  // both live for the life of the process: tearing a GL context down from
  // a static destructor at exit is a common source of driver crashes
  g_worker = new Worker;
  g_renderer = new Renderer;
  g_worker->run([] { g_renderer->init(); });
  g_state = g_renderer->ok ? 1 : -1;
  return g_renderer->ok;
}

}  // namespace

extern "C" {

BS_API int32_t bs_gpu_available(void) { return ensure() ? 1 : 0; }

BS_API const char* bs_gpu_info(void) {
  ensure();
  return g_renderer ? g_renderer->info.c_str() : "";
}

BS_API int32_t bs_gpu_mesh_create(const float* positions, const float* normals, int32_t n_verts,
                                  const uint32_t* indices, int32_t n_tris) {
  if (!ensure()) return 0;
  int32_t h = 0;
  g_worker->run([&] { h = g_renderer->createMesh(positions, normals, n_verts, indices, n_tris); });
  return h;
}

BS_API void bs_gpu_mesh_destroy(int32_t mesh) {
  if (g_state.load() <= 0) return;
  g_worker->run([&] { g_renderer->destroyMesh(mesh); });
}

BS_API int32_t bs_gpu_mesh_set_selection(int32_t mesh, const uint8_t* tri_selected) {
  if (!ensure()) return BS_ERR_STATE;
  int32_t r = BS_OK;
  g_worker->run([&] { r = g_renderer->setSelection(mesh, tri_selected); });
  return r;
}

BS_API int32_t bs_gpu_mesh_set_colors(int32_t mesh, const uint32_t* tri_rgba) {
  if (!ensure()) return BS_ERR_STATE;
  int32_t r = BS_OK;
  g_worker->run([&] { r = g_renderer->setColors(mesh, tri_rgba); });
  return r;
}

BS_API int32_t bs_gpu_render(const bs_gpu_view* view, const bs_gpu_draw* draws, int32_t n_draws,
                             int32_t color_w, int32_t color_h, uint8_t* color_out, int32_t id_w,
                             int32_t id_h, int32_t* id_out) {
  if (!view) return BS_ERR_INVALID_ARG;
  if (!ensure()) return BS_ERR_STATE;
  int32_t r = BS_OK;
  g_worker->run([&] {
    r = g_renderer->render(*view, draws, n_draws, color_w, color_h, color_out, id_w, id_h, id_out);
  });
  return r;
}

}  // extern "C"

extern "C" {

BS_API int32_t bs_gpu_lines_create(const float* segments, const float* normals, int32_t n) {
  if (!ensure()) return 0;
  int32_t h = 0;
  g_worker->run([&] { h = g_renderer->createLines(segments, normals, n); });
  return h;
}

BS_API void bs_gpu_lines_destroy(int32_t lines) {
  if (g_state.load() <= 0) return;
  g_worker->run([&] { g_renderer->destroyLines(lines); });
}

BS_API int32_t bs_gpu_lines_set_selection(int32_t lines, const uint8_t* selected) {
  if (!ensure()) return BS_ERR_STATE;
  int32_t r = BS_OK;
  g_worker->run([&] { r = g_renderer->setLineSelection(lines, selected); });
  return r;
}

BS_API int32_t bs_gpu_render2(const bs_gpu_view* view, const bs_gpu_draw* draws, int32_t n_draws,
                              const bs_gpu_line_draw* lines, int32_t n_lines, float depth_bias,
                              int32_t color_w, int32_t color_h, uint8_t* color_out, int32_t id_w,
                              int32_t id_h, int32_t* id_out) {
  if (!view) return BS_ERR_INVALID_ARG;
  if (!ensure()) return BS_ERR_STATE;
  int32_t r = BS_OK;
  g_worker->run([&] {
    r = g_renderer->render(*view, draws, n_draws, color_w, color_h, color_out, id_w, id_h, id_out,
                           lines, n_lines, depth_bias);
  });
  return r;
}

}  // extern "C"
