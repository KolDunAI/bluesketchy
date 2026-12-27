# PlaneGCS (vendored)

Geometric constraint solver from FreeCAD, `src/Mod/Sketcher/App/planegcs`,
taken from FreeCAD `main` on 2026-12-08. License: LGPL-2.1-or-later (see file headers).

The sources under `Sketcher/App/planegcs/` are unmodified except one accessor in `GCS.h`
(2026-12-26: `System::constraints()`, read access to the constraint list). FreeCAD-specific
dependencies are replaced by small headers in `shim/` (no-op `Base::Console`,
a 40-line replacement for the `boost::adjacency_list` / `connected_components`
subset, `SketcherGlobal.h` export macro) and a force-included
`shim/planegcs_prelude.h` with the standard headers FreeCAD gets from its
precompiled header. Builds as C++23 (uses `std::unreachable`).

It is built as its own shared library (`libplanegcs.so` / `planegcs.dll`) so the
LGPL dynamic-linking terms are met. Any future change to these files must be
published (fork) and listed here.
