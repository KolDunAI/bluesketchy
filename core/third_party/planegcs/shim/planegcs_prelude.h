// BlueSketch: force-included when compiling PlaneGCS (FreeCAD builds it with
// precompiled headers that provide these).
#pragma once
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdlib>
#include <iterator>  // std::inserter: MSVC gets it transitively, libc++ (Android NDK) does not
#include <limits>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <utility>
#include <vector>
using std::sqrt; using std::sin; using std::cos; using std::atan2; using std::fabs; using std::pow;
