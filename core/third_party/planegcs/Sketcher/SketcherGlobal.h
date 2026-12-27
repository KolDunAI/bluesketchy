// BlueSketch shim for FreeCAD's SketcherGlobal.h: PlaneGCS is built as its own
// shared library (libplanegcs) so LGPL-2.1 dynamic-linking terms are met.
#pragma once
#if defined(_WIN32)
#  if defined(PLANEGCS_BUILDING)
#    define SketcherExport __declspec(dllexport)
#  else
#    define SketcherExport __declspec(dllimport)
#  endif
#else
#  define SketcherExport __attribute__((visibility("default")))
#endif
