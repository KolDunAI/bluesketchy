// Lazy loader for the OpenCASCADE 3D module (libbs_occt / bs_occt.dll).
#pragma once
#include <mutex>
#include <string>

namespace bs::geom {
class Kernel;
}

namespace bs::occt {
// Loads the module on first call (thread-safe). nullptr if it is missing.
// Looked up next to libbluesketch first, then by the loader's search path.
// BS_DISABLE_3D=1 in the environment forces "missing" (tests, diagnostics).
geom::Kernel* kernel();
bool available();
// Why the module is unavailable (empty if loaded).
std::string loadError();
// OCCT is not safe for concurrent use on shared shapes: every kernel call
// (recompute, export) holds this lock.
std::mutex& kernelMutex();
}  // namespace bs::occt
