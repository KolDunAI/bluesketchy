// BlueSketch shim: replaces FreeCAD Base::Console with a no-op logger.
#pragma once
namespace Base {
struct ConsoleShim {
    template<class... A> void log(A&&...) {}
    template<class... A> void warning(A&&...) {}
    template<class... A> void error(A&&...) {}
    template<class... A> void message(A&&...) {}
};
inline ConsoleShim& Console() { static ConsoleShim c; return c; }
}  // namespace Base
