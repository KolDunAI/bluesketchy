// Shared by the readers of photos.
#pragma once

#include "image/image.h"

namespace bs::img {

using Field = std::vector<float>;

// Gaussian blur as three box blurs, edges repeated.
void blur(Field& f, int w, int h, double sigma);
// The tone that splits light from dark best.
double otsu(const Field& f);
// portrait.cpp: method "shadow", > 0 where the shadow is.
Field shadowField(const Raster& r, const Options& o, double* used);

}  // namespace bs::img
