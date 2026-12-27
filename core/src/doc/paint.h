// Painting of bodies (0.30): an ordered list of rules, later rules cover
// earlier ones. Rules paint the whole model, a body, the faces made by one
// feature, one face, or everything between two heights (world Z).
#pragma once

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "doc/scene.h"

namespace bs::paint {

struct Rule {
  enum Kind { All, Body, Feature, Face, Height } kind = All;
  int64_t id = 0;          // body / feature id
  bool ownBodies = false;  // Feature: all faces of the bodies it created (patterns, mirror, copies)
  std::string face;        // Face: name inside the body
  double z0 = 0, z1 = 0;   // Height: (z0, z1], may be infinite
  uint32_t rgba = 0;       // 0 = back to the material colour
  bool surface() const { return kind == Feature || kind == Face; }
};

struct Resolved {
  std::vector<Rule> rules;
  std::string key;  // changes with the rules' effect
};

// "#RRGGBB" -> 0xRRGGBBFF; 0 on a bad string.
uint32_t parseColor(const std::string& s);
std::string colorText(uint32_t rgba);

// Face name inside its body ("face:<body>/<name>" -> body id and name).
bool parseFaceRef(const std::string& ref, int64_t* body, std::string* name);

// Last matching rule per kind of question, as an index into rules (-1 = none).
int surfaceRule(const Resolved& r, int64_t body, const std::string& faceName);
int volumeRule(const Resolved& r, int64_t body, double z);
// Does a rule have any effect on this body?
bool matchesBody(const Rule& r, const BodyMesh& m);

// Lowest and highest z of what a reference points at: "body:", "face:" (all
// pieces of a split face), "edge:", "feature:" (point or level plane),
// "origin", "origin/xy", or a vertex listed in `points`. False if it is gone.
bool refHeights(const Scene& base, const std::map<std::string, double>& points, const std::string& ref, double z[2]);

// Cut heights that matter for a body, ascending.
std::vector<double> cutHeights(const Resolved& r, double zmin, double zmax);

// Height used to choose a layer for a triangle: a flat top belongs to the
// material under it, a flat bottom to the material above it.
double sampleZ(const double a[3], const double b[3], const double c[3]);

// The mesh with triColor filled and triangles cut at the painted heights;
// nullptr if no rule touches it.
std::shared_ptr<const BodyMesh> paintMesh(const BodyMesh& m, const Resolved& r);

}  // namespace bs::paint
