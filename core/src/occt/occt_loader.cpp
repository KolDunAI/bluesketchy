#include "occt/occt_loader.h"

#include <cstdlib>
#include <memory>

#include "occt/geom_api.h"

#if defined(_WIN32)
#  include <windows.h>
#else
#  include <dlfcn.h>
#endif

namespace bs::occt {
namespace {
std::once_flag gOnce;
geom::Kernel* gKernel = nullptr;
std::string gError;

void anchor() {}

void load() {
  const char* dis = std::getenv("BS_DISABLE_3D");
  if (dis && *dis && *dis != '0') {
    gError = "3D-модуль отключён (BS_DISABLE_3D)";
    return;
  }
  bs_occt_create_kernel_fn fn = nullptr;
#if defined(_WIN32)
  HMODULE self = nullptr;
  HMODULE lib = nullptr;
  if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                         reinterpret_cast<LPCWSTR>(&anchor), &self)) {
    wchar_t buf[MAX_PATH * 2];
    DWORD n = GetModuleFileNameW(self, buf, (DWORD)(sizeof buf / sizeof buf[0]));
    if (n > 0 && n < sizeof buf / sizeof buf[0]) {
      std::wstring p(buf, n);
      auto cut = p.find_last_of(L"\\/");
      if (cut != std::wstring::npos) {
        p = p.substr(0, cut + 1) + L"bs_occt.dll";
        lib = LoadLibraryExW(p.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
      }
    }
  }
  if (!lib) lib = LoadLibraryW(L"bs_occt.dll");
  if (!lib) {
    gError = "bs_occt.dll не найдена";
    return;
  }
  fn = reinterpret_cast<bs_occt_create_kernel_fn>(GetProcAddress(lib, "bs_occt_create_kernel"));
#else
#  if defined(__APPLE__)
  const char* name = "libbs_occt.dylib";
#  else
  const char* name = "libbs_occt.so";
#  endif
  void* lib = nullptr;
  Dl_info info{};
  if (dladdr(reinterpret_cast<void*>(&anchor), &info) && info.dli_fname) {
    std::string p = info.dli_fname;
    auto cut = p.find_last_of('/');
    if (cut != std::string::npos) lib = dlopen((p.substr(0, cut + 1) + name).c_str(), RTLD_NOW | RTLD_LOCAL);
  }
  if (!lib) lib = dlopen(name, RTLD_NOW | RTLD_LOCAL);
  if (!lib) {
    const char* e = dlerror();
    gError = std::string("3D-модуль не загружен: ") + (e ? e : name);
    return;
  }
  fn = reinterpret_cast<bs_occt_create_kernel_fn>(dlsym(lib, "bs_occt_create_kernel"));
#endif
  if (!fn) {
    gError = "3D-модуль повреждён: нет bs_occt_create_kernel";
    return;
  }
  gKernel = fn();  // the module stays loaded for the process lifetime
  if (!gKernel) gError = "3D-модуль не инициализировался";
}
}  // namespace

geom::Kernel* kernel() {
  std::call_once(gOnce, load);
  return gKernel;
}
bool available() { return kernel() != nullptr; }
std::string loadError() {
  kernel();
  return gError;
}
std::mutex& kernelMutex() {
  static std::mutex m;
  return m;
}
}  // namespace bs::occt
