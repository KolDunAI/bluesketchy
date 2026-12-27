// Pictures -> sketch contours (0.35). Included by capi.cpp inside extern "C": uses its helpers.

static int32_t traceImage(bs_image* im, const char* options, json* oj, img::Result* out) {
  if (!im) return fail(BS_ERR_INVALID_ARG, "image == NULL");
  if (!parseJson(options, oj, false)) return BS_ERR_PARSE;
  if (!oj->is_object()) return fail(BS_ERR_INVALID_ARG, "Параметры картинки: нужен объект JSON");
  img::Options o;
  if (Status s = img::Options::fromJson(*oj, &o); !s.ok()) return fail(s);
  json shape = *oj;
  for (const char* k : {"x", "y", "angle"}) shape.erase(k);
  const std::string key = shape.dump();
  {
    std::lock_guard<std::mutex> l(im->mu);
    if (im->key == key) return *out = im->last, BS_OK;
  }
  if (Status s = im->img->trace(o, out); !s.ok()) return fail(s);
  std::lock_guard<std::mutex> l(im->mu);
  im->key = key, im->last = *out;
  return BS_OK;
}

BS_API bs_image* bs_image_open_rgba(const uint8_t* rgba, int32_t w, int32_t h) {
  auto r = std::make_unique<bs_image>();
  Status s = rgba ? img::Image::fromRgba(w, h, rgba, &r->img) : Status::Err(BS_ERR_INVALID_ARG, "rgba == NULL");
  if (!s.ok()) return fail(s), nullptr;
  return r.release();
}
BS_API bs_image* bs_image_open_svg(const char* text, int64_t len) {
  auto r = std::make_unique<bs_image>();
  Status s = text && len > 0 ? img::Image::fromSvg(text, (size_t)len, &r->img) : Status::Err(BS_ERR_INVALID_ARG, "Пустой файл SVG");
  if (!s.ok()) return fail(s), nullptr;
  return r.release();
}
BS_API void bs_image_close(bs_image* im) { delete im; }
BS_API int32_t bs_image_info_json(bs_image* im, char** out) {
  if (!im) return fail(BS_ERR_INVALID_ARG, "image == NULL");
  return outJson(im->img->info(), out);
}
BS_API int32_t bs_image_trace_json(bs_image* im, const char* options, char** out) {
  json oj;
  img::Result r;
  if (int32_t e = traceImage(im, options, &oj, &r); e != BS_OK) return e;
  return outJson(r.toJson(), out);
}
BS_API int32_t bs_sk_picture_set(bs_sketch* sk, bs_image* im, const char* options, int64_t replace, char** out) {
  json oj;
  img::Result r;  // before taking the document's lock: it may take a second
  if (int32_t e = traceImage(im, options, &oj, &r); e != BS_OK) return e;
  return withSketch(sk, true, [&](sk::Sketch& s) {
    json res;
    if (Status st = s.setPicture(r, oj, im->img->width(), im->img->height(), replace, &res); !st.ok()) return fail(st);
    return out ? outJson(res, out) : ok();
  });
}
BS_API int32_t bs_doc_images_json(bs_doc* doc, const char* extra, int64_t feature, char** out) {
  json e;
  if (!parseJson(extra, &e)) return BS_ERR_PARSE;
  return withDoc(doc, [&](Document& d) {
    json r;
    Status st = d.pictures(e, feature, &r);
    return st.ok() ? outJson(r, out) : fail(st);
  });
}
BS_API int32_t bs_sk_pictures_json(bs_sketch* sk, char** out) {
  return withSketch(sk, false, [&](sk::Sketch& s) { return outJson(s.picturesJson(), out); });
}
BS_API int32_t bs_sk_picture_unlink(bs_sketch* sk, int64_t picture) {
  return withSketch(sk, true, [&](sk::Sketch& s) {
    Status st = s.unlinkPicture(picture);
    return st.ok() ? ok() : fail(st);
  });
}
