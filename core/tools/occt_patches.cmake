# BlueSketch fixes applied to the OCCT source tree before it is built.
# Included by build_occt.cmake; can also be run alone:
#   cmake -DOCCT_SRC=<dir> -P core/tools/occt_patches.cmake
# Idempotent: a patched file is left as it is.
#
# usd-wire-guard: ShapeUpgrade_UnifySameDomain::IntUnifyFaces (7.6-7.8) can
# loop forever while it rebuilds the wire of merged periodic faces (cylinders):
# ReconstructMissedSeam keeps returning a next edge and the wire grows until
# the process runs out of memory (seen on Android arm64 after a fuse). The
# guard caps the number of edges per wire and gives up unifying, the same way
# the function already gives up when no next edge is found.

if(NOT OCCT_SRC)
  message(FATAL_ERROR "occt_patches.cmake: OCCT_SRC is not set")
endif()

set(BS_OCCT_PATCHES "")

set(f "${OCCT_SRC}/src/ShapeUpgrade/ShapeUpgrade_UnifySameDomain.cxx")
file(READ "${f}" src)
if(src MATCHES "BlueSketch usd-wire-guard")
  list(APPEND BS_OCCT_PATCHES usd-wire-guard)
else()
  set(a_old "        TopoDS_Edge CurEdge = StartEdge;
        for (;;) //loop till the end of current new wire
        {
")
  set(a_new "        TopoDS_Edge CurEdge = StartEdge;
        // BlueSketch usd-wire-guard: a wire never needs more edges than this.
        Standard_Integer aBsWireGuard = 0;
        const Standard_Integer aBsWireGuardMax = 2 * (edges.Length() + RemovedEdges.Length()) + 16;
        for (;;) //loop till the end of current new wire
        {
          if (++aBsWireGuard > aBsWireGuardMax)
            return;
")
  set(b_old "        TopExp::Vertices(aFirstEdge, VV[0], VV[1]);
        for (;;)
        {
")
  set(b_new "        TopExp::Vertices(aFirstEdge, VV[0], VV[1]);
        Standard_Integer aBsIntGuard = 0; // BlueSketch usd-wire-guard
        for (;;)
        {
          if (++aBsIntGuard > 2 * IntVEmap.Extent() + 16)
            break;
")
  string(FIND "${src}" "${a_old}" ia)
  string(FIND "${src}" "${b_old}" ib)
  if(ia EQUAL -1 OR ib EQUAL -1)
    message(WARNING "OCCT patch usd-wire-guard does not apply to this OCCT version; skipped")
  else()
    string(REPLACE "${a_old}" "${a_new}" src "${src}")
    string(REPLACE "${b_old}" "${b_new}" src "${src}")
    file(WRITE "${f}" "${src}")
    message(STATUS "OCCT patch applied: usd-wire-guard")
    list(APPEND BS_OCCT_PATCHES usd-wire-guard)
  endif()
endif()

# Written next to the install by build_occt.cmake; core/CMakeLists.txt reads it.
function(bs_write_occt_patch_marker prefix)
  string(REPLACE ";" "\n" lines "${BS_OCCT_PATCHES}")
  file(WRITE "${prefix}/bluesketch-occt-patches.txt" "${lines}\n")
endfunction()
