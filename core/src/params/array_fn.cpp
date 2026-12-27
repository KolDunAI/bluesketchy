#include "params/array_fn.h"
#include "bluesketch.h"

#include <cmath>

namespace bs {

json ArrayMods::toJson() const {
  json j = json::object();
  if (!scale.empty()) j["scale"] = scale;
  if (!angle.empty()) j["angle"] = angle;
  if (!x.empty()) j["x_offset"] = x;
  if (!y.empty()) j["y_offset"] = y;
  if (!z.empty()) j["z_offset"] = z;
  if (!ax.empty()) j["angle_x"] = ax;
  if (!ay.empty()) j["angle_y"] = ay;
  if (!az.empty()) j["angle_z"] = az;
  return j;
}

ArrayMods ArrayMods::fromJson(const json& j) {
  ArrayMods m;
  if (!j.is_object()) return m;
  auto str = [&](const char* k) {
    if (!j.contains(k) || !j[k].is_string()) return std::string();
    std::string s = j[k].get<std::string>();
    size_t a = s.find_first_not_of(" \t\r\n");
    if (a == std::string::npos) return std::string();
    return s.substr(a, s.find_last_not_of(" \t\r\n") - a + 1);
  };
  m.scale = str("scale");
  m.angle = str("angle");
  m.x = str("x_offset");
  m.y = str("y_offset");
  m.z = str("z_offset");
  m.ax = str("angle_x");
  m.ay = str("angle_y");
  m.az = str("angle_z");
  return m;
}

Status evalArrayMods(const ArrayMods& m, const std::vector<ArrayVars>& vars, const ParamTable* params,
                     int64_t contextFeature, std::vector<ModValue>* out) {
  (void)contextFeature;
  out->assign(vars.size(), ModValue{});
  if (!m.any() || vars.empty()) return Status::Ok();
  // Variables get negative ids (same set of names for every copy).
  const ArrayVars& names = vars[0];
  auto resolver = [&](const std::string& n) -> std::optional<int64_t> {
    for (size_t i = 0; i < names.size(); ++i)
      if (names[i].first == n) return -(int64_t)i - 1;
    if (params)
      if (auto id = params->find(n)) return *id;
    return std::nullopt;
  };
  struct Field {
    const std::string* src;
    const char* label;
    int32_t dim;
    double ModValue::*dst;
  };
  const Field fields[] = {{&m.scale, "Масштаб", kDimNone, &ModValue::s},
                          {&m.angle, "Поворот", kDimAngle, &ModValue::a},
                          {&m.ax, "Поворот вокруг X", kDimAngle, &ModValue::ax},
                          {&m.ay, "Поворот вокруг Y", kDimAngle, &ModValue::ay},
                          {&m.az, "Поворот вокруг Z", kDimAngle, &ModValue::az},
                          {&m.x, "Смещение X", kDimLength, &ModValue::x},
                          {&m.y, "Смещение Y", kDimLength, &ModValue::y},
                          {&m.z, "Смещение Z", kDimLength, &ModValue::z}};
  LengthUnit unit = params ? params->units() : LengthUnit::mm;
  for (const Field& f : fields) {
    if (f.src->empty()) continue;
    Expr e;
    ExprError err;
    if (!e.compile(*f.src, resolver, &err)) {
      Status st = Status::FromExpr(err);
      st.message = std::string(f.label) + ": " + st.message;
      return st;
    }
    for (size_t k = 0; k < vars.size(); ++k) {
      const ArrayVars& v = vars[k];
      auto values = [&](int64_t id) -> std::optional<Quantity> {
        if (id < 0) {
          size_t i = (size_t)(-id - 1);
          if (i < v.size()) return v[i].second;
          return std::nullopt;
        }
        if (!params) return std::nullopt;
        const Param* p = params->get(id);
        if (!p || !p->ok) return std::nullopt;
        return p->value;
      };
      Quantity q;
      if (!e.eval(values, f.dim, unit, &q, &err)) {
        Status st = Status::FromExpr(err);
        st.message = std::string(f.label) + ": " + st.message;
        return st;
      }
      if (!std::isfinite(q.v)) {
        Status st = Status::Err(BS_ERR_INVALID_ARG, std::string(f.label) + ": значение не число (копия " +
                                                        std::to_string(k + 1) + ")");
        return st;
      }
      if (f.dim == kDimNone && q.v <= 1e-9)
        return Status::Err(BS_ERR_INVALID_ARG, std::string(f.label) + ": должен быть больше 0 (копия " +
                                                   std::to_string(k + 1) + ")");
      (*out)[k].*f.dst = q.v;
    }
  }
  return Status::Ok();
}

}  // namespace bs
