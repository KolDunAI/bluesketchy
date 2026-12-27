#include "params/params.h"

#include <algorithm>
#include <climits>

#include "bluesketch.h"

namespace bs {

const char* paramKindName(ParamKind k) {
  switch (k) {
    case ParamKind::User: return "user";
    case ParamKind::Dimension: return "dimension";
    case ParamKind::Feature: return "feature";
  }
  return "user";
}

static ParamKind kindFromName(const std::string& s) {
  if (s == "dimension") return ParamKind::Dimension;
  if (s == "feature") return ParamKind::Feature;
  return ParamKind::User;
}

void ParamTable::clear() {
  params_.clear();
  byName_.clear();
  nextD_ = 1;
}

Expr::NameResolver ParamTable::nameResolver() const {
  return [this](const std::string& n) -> std::optional<int64_t> { return find(n); };
}

std::optional<int64_t> ParamTable::find(const std::string& name) const {
  auto it = byName_.find(name);
  if (it == byName_.end()) return std::nullopt;
  return it->second;
}

const Param* ParamTable::get(int64_t id) const {
  auto it = params_.find(id);
  return it == params_.end() ? nullptr : &it->second;
}
Param* ParamTable::getMutable(int64_t id) {
  auto it = params_.find(id);
  return it == params_.end() ? nullptr : &it->second;
}

std::optional<double> ParamTable::value(int64_t id) const {
  auto* p = get(id);
  if (!p || !p->ok) return std::nullopt;
  return p->value.v;
}

std::string ParamTable::autoName() {
  for (;;) {
    std::string n = "d" + std::to_string(nextD_++);
    if (!byName_.count(n)) return n;
  }
}

int32_t ParamTable::ownerPos(const Param& p) const {
  if (p.owner == 0) return -1;
  int32_t pos = order_ ? order_(p.owner) : -1;
  return pos < 0 ? INT_MAX / 2 : pos;
}

int32_t ParamTable::effectivePosWith(int64_t id, int64_t overId, const Expr* overExpr,
                                     std::map<int64_t, int32_t>& memo, int depth) const {
  auto m = memo.find(id);
  if (m != memo.end()) return m->second;
  const Param* p = get(id);
  if (!p) return -1;
  if (depth > 1000) return INT_MAX / 2;
  int32_t pos;
  if (p->owner != 0) {
    pos = ownerPos(*p);
  } else {
    pos = -1;
    const Expr& e = (id == overId && overExpr) ? *overExpr : p->expr;
    for (int64_t r : e.references()) pos = std::max(pos, effectivePosWith(r, overId, overExpr, memo, depth + 1));
  }
  memo[id] = pos;
  return pos;
}

int32_t ParamTable::effectivePos(int64_t id) const {
  std::map<int64_t, int32_t> memo;
  return effectivePosWith(id, 0, nullptr, memo, 0);
}

Status ParamTable::checkGraph(int64_t changedId, const Expr& newExpr) const {
  // 1. Cycles: does any path from newExpr's refs lead back to changedId?
  if (changedId != 0) {
    std::vector<int64_t> path;
    std::set<int64_t> visited;
    std::function<bool(int64_t)> dfs = [&](int64_t id) -> bool {
      if (id == changedId) {
        path.push_back(id);
        return true;
      }
      if (!visited.insert(id).second) return false;
      const Param* p = get(id);
      if (!p) return false;
      for (int64_t r : p->expr.references())
        if (dfs(r)) {
          path.push_back(id);
          return true;
        }
      return false;
    };
    for (int64_t r : newExpr.references()) {
      if (dfs(r)) {
        path.push_back(changedId);
        std::reverse(path.begin(), path.end());
        Status s = Status::Err(BS_ERR_CYCLE, "Циклическая ссылка");
        std::string chain;
        for (int64_t id : path) {
          const Param* p = get(id);
          std::string n = p ? p->name : "?";
          s.items.push_back({{"param", id}, {"name", n}});
          chain += (chain.empty() ? "" : " → ") + n;
        }
        s.message = "Циклическая ссылка: " + chain;
        return s;
      }
    }
  }
  // 2. Forward references along the timeline.
  std::map<int64_t, int32_t> memo;
  for (auto& [id, p] : params_) {
    if (p.owner == 0) continue;
    const Expr& e = (id == changedId) ? newExpr : p.expr;
    int32_t own = ownerPos(p);
    for (int64_t r : e.references()) {
      if (effectivePosWith(r, changedId, &newExpr, memo, 0) > own) {
        const Param* rp = get(r);
        Status s = Status::Err(BS_ERR_FORWARD_REF,
                               "'" + (rp ? rp->name : std::string("?")) +
                                   "' зависит от операции, которая идёт позже '" + p.name + "' в истории");
        s.items.push_back({{"param", id}, {"name", p.name}});
        s.items.push_back({{"param", r}, {"name", rp ? rp->name : ""}});
        return s;
      }
    }
  }
  return Status::Ok();
}

Status ParamTable::validateOrder() const { return checkGraph(0, Expr()); }

Status ParamTable::add(const std::string& nameIn, const std::string& text, const std::string& comment,
                       ParamKind kind, int64_t owner, int32_t expectedDim, int64_t* outId) {
  std::string name = nameIn;
  if (name.empty()) {
    if (kind == ParamKind::User) return Status::Err(BS_ERR_NAME_TAKEN, "Пустое имя параметра");
    name = autoName();
  } else {
    if (!isValidParamName(name))
      return Status::Err(BS_ERR_NAME_TAKEN, "Недопустимое имя '" + name + "'");
    if (byName_.count(name)) return Status::Err(BS_ERR_NAME_TAKEN, "Имя '" + name + "' уже занято");
  }
  Param p;
  p.id = alloc_ ? alloc_() : localNextId_++;
  p.name = name;
  p.kind = kind;
  p.comment = comment;
  p.owner = owner;
  p.expectedDim = expectedDim;
  ExprError e;
  if (!p.expr.compile(text, nameResolver(), &e)) {
    if (nameIn.empty()) --nextD_;  // do not burn a dN for a failed attempt
    return Status::FromExpr(e);
  }
  // Order check: an owned param may only see earlier things.
  params_[p.id] = p;
  byName_[name] = p.id;
  Status s = checkGraph(p.id, p.expr);
  if (s.ok()) {
    Quantity q;
    ExprError ee;
    auto vals = [this](int64_t r) -> std::optional<Quantity> {
      auto* rp = get(r);
      if (!rp || !rp->ok) return std::nullopt;
      return rp->value;
    };
    if (!p.expr.eval(vals, expectedDim, units_, &q, &ee)) s = Status::FromExpr(ee);
    else if (kind == ParamKind::User && expectedDim == kDimAny) params_[p.id].expectedDim = kindOfDim(q.dim);
  }
  if (!s.ok()) {
    params_.erase(p.id);
    byName_.erase(name);
    if (nameIn.empty()) --nextD_;
    return s;
  }
  evaluateAll();
  if (outId) *outId = p.id;
  return Status::Ok();
}

Status ParamTable::setExpr(int64_t id, const std::string& text) {
  Param* p = getMutable(id);
  if (!p) return Status::Err(BS_ERR_NOT_FOUND, "Параметр не найден");
  Expr e;
  ExprError ee;
  if (!e.compile(text, nameResolver(), &ee)) return Status::FromExpr(ee);
  Status s = checkGraph(id, e);
  if (!s.ok()) return s;
  // Units check: evaluate with the new expression before committing.
  Quantity q;
  auto vals = [this](int64_t r) -> std::optional<Quantity> {
    auto* rp = get(r);
    if (!rp || !rp->ok) return std::nullopt;
    return rp->value;
  };
  int32_t newExpected = p->expectedDim;
  if (p->kind == ParamKind::User) {
    // User params keep their dimension when a bare number is typed ("100" for a
    // length stays mm); an explicit unit can change it.
    ExprError e1;
    if (!e.eval(vals, kDimAny, units_, &q, &e1)) return Status::FromExpr(e1);
    int32_t k = kindOfDim(q.dim);
    if (k == kDimNone && (p->expectedDim == kDimLength || p->expectedDim == kDimAngle)) {
      Quantity q2;
      ExprError e2;
      if (e.eval(vals, p->expectedDim, units_, &q2, &e2)) k = p->expectedDim;
    }
    newExpected = k;
  } else if (!e.eval(vals, p->expectedDim, units_, &q, &ee)) {
    return Status::FromExpr(ee);
  }
  int32_t oldExpected = p->expectedDim;
  p->expectedDim = newExpected;
  // A user param with "any" dimension must keep its dimension if it is used:
  // changing width from mm to deg would break users. Check users still evaluate.
  Expr old = p->expr;
  p->expr = e;
  evaluateAll();
  for (int64_t u : directUsers(id)) {
    const Param* up = get(u);
    if (up && !up->ok && up->error.code == BS_ERR_UNITS) {
      p->expr = old;
      p->expectedDim = oldExpected;
      evaluateAll();
      Status us = Status::Err(BS_ERR_UNITS, "Изменение размерности ломает '" + up->name + "': " + up->error.message);
      us.items.push_back({{"param", u}, {"name", up->name}});
      return us;
    }
  }
  return Status::Ok();
}

Status ParamTable::rename(int64_t id, const std::string& newName) {
  Param* p = getMutable(id);
  if (!p) return Status::Err(BS_ERR_NOT_FOUND, "Параметр не найден");
  if (newName == p->name) return Status::Ok();
  if (!isValidParamName(newName)) return Status::Err(BS_ERR_NAME_TAKEN, "Недопустимое имя '" + newName + "'");
  if (byName_.count(newName)) return Status::Err(BS_ERR_NAME_TAKEN, "Имя '" + newName + "' уже занято");
  byName_.erase(p->name);
  p->name = newName;
  byName_[newName] = id;
  auto nameOf = [this](int64_t r) {
    auto* rp = get(r);
    return rp ? rp->name : std::string("?");
  };
  for (auto& [pid, q] : params_)
    if (std::find(q.expr.references().begin(), q.expr.references().end(), id) != q.expr.references().end())
      q.expr.refreshNames(nameOf);
  return Status::Ok();
}

Status ParamTable::setComment(int64_t id, const std::string& c) {
  Param* p = getMutable(id);
  if (!p) return Status::Err(BS_ERR_NOT_FOUND, "Параметр не найден");
  p->comment = c;
  return Status::Ok();
}

std::vector<int64_t> ParamTable::directUsers(int64_t id) const {
  std::vector<int64_t> out;
  for (auto& [pid, q] : params_)
    if (std::find(q.expr.references().begin(), q.expr.references().end(), id) != q.expr.references().end())
      out.push_back(pid);
  return out;
}

Status ParamTable::remove(int64_t id, bool force) {
  Param* p = getMutable(id);
  if (!p) return Status::Err(BS_ERR_NOT_FOUND, "Параметр не найден");
  auto users = directUsers(id);
  if (!users.empty() && !force) {
    Status s = Status::Err(BS_ERR_IN_USE, "Параметр '" + p->name + "' используется");
    for (int64_t u : users) {
      const Param* up = get(u);
      json it = {{"param", u}, {"name", up->name}};
      if (up->owner) it["feature"] = up->owner;
      s.items.push_back(it);
    }
    return s;
  }
  std::string lit = p->ok ? literalQuantity(p->value.v, kindOfDim(p->value.dim), units_) : "0";
  std::string name = p->name;
  byName_.erase(name);
  Param removed = *p;
  params_.erase(id);
  // Resolver that still knows the removed name is not needed: inlining replaces the span.
  for (int64_t u : users) {
    Param* up = getMutable(u);
    up->expr.inlineReference(id, lit, nameResolver());
  }
  evaluateAll();
  return Status::Ok();
}

std::vector<int64_t> ParamTable::removeOwnedBy(int64_t owner) {
  std::vector<int64_t> ids;
  for (auto& [id, p] : params_)
    if (p.owner == owner) ids.push_back(id);
  for (int64_t id : ids) remove(id, true);
  return ids;
}

Status ParamTable::evalExpr(const std::string& text, int64_t contextFeature, int32_t expectedDim,
                            Quantity* out) const {
  Expr e;
  ExprError ee;
  if (!e.compile(text, nameResolver(), &ee)) return Status::FromExpr(ee);
  if (contextFeature != 0) {
    int32_t ctx = order_ ? order_(contextFeature) : -1;
    if (ctx < 0) ctx = INT_MAX / 2;
    for (int64_t r : e.references()) {
      const Param* rp = get(r);
      // Params owned by the context feature itself (other dims of the same sketch) are fine.
      if (rp && rp->owner == contextFeature) continue;
      if (effectivePos(r) > ctx) {
        Status s = Status::Err(BS_ERR_FORWARD_REF, "'" + rp->name + "' определён позже в истории");
        s.items.push_back({{"param", r}, {"name", rp->name}});
        return s;
      }
    }
  }
  auto vals = [this](int64_t r) -> std::optional<Quantity> {
    auto* rp = get(r);
    if (!rp || !rp->ok) return std::nullopt;
    return rp->value;
  };
  if (!e.eval(vals, expectedDim, units_, out, &ee)) return Status::FromExpr(ee);
  return Status::Ok();
}

std::set<int64_t> ParamTable::evaluateAll() {
  std::set<int64_t> changed;
  // Topological order by DFS.
  std::vector<int64_t> order;
  std::map<int64_t, int> state;  // 0 new, 1 visiting, 2 done
  std::function<void(int64_t)> visit = [&](int64_t id) {
    int& st = state[id];
    if (st) return;
    st = 1;
    if (auto* p = get(id))
      for (int64_t r : p->expr.references()) visit(r);
    st = 2;
    order.push_back(id);
  };
  for (auto& [id, p] : params_) visit(id);
  auto vals = [this](int64_t r) -> std::optional<Quantity> {
    auto* rp = get(r);
    if (!rp || !rp->ok) return std::nullopt;
    return rp->value;
  };
  for (int64_t id : order) {
    Param* p = getMutable(id);
    if (!p) continue;
    Quantity q;
    ExprError e;
    bool ok = p->expr.eval(vals, p->expectedDim, units_, &q, &e);
    bool diff = ok != p->ok || (ok && (q.v != p->value.v || q.dim != p->value.dim));
    p->ok = ok;
    if (ok) {
      p->value = q;
      p->error = {};
    } else {
      p->error = e;
    }
    if (diff) changed.insert(id);
  }
  return changed;
}

json ParamTable::paramToJson(const Param& p) const {
  json j = {{"id", p.id},       {"name", p.name},   {"kind", paramKindName(p.kind)},
            {"expr", p.expr.source()}, {"comment", p.comment}, {"owner", p.owner},
            {"expected_dim", p.expectedDim}};
  return j;
}

json ParamTable::toJson() const {
  json arr = json::array();
  for (auto& [id, p] : params_) arr.push_back(paramToJson(p));
  return {{"next_d", nextD_}, {"items", arr}};
}

void ParamTable::erase(int64_t id) {
  auto it = params_.find(id);
  if (it == params_.end()) return;
  byName_.erase(it->second.name);
  params_.erase(it);
}

void ParamTable::restoreParam(const json& j) {
  Param p;
  p.id = j.at("id").get<int64_t>();
  erase(p.id);
  p.name = j.at("name").get<std::string>();
  p.kind = kindFromName(j.value("kind", "user"));
  p.comment = j.value("comment", "");
  p.owner = j.value("owner", (int64_t)0);
  p.expectedDim = j.value("expected_dim", (int32_t)kDimAny);
  params_[p.id] = p;
  byName_[p.name] = p.id;
  // Expression compiled in a second pass by the caller (fromJson) or now.
  ExprError e;
  Param& ref = params_[p.id];
  if (!ref.expr.compile(j.value("expr", "0"), nameResolver(), &e)) {
    // Keep source text so nothing is lost; it will show as an error.
    ref.expr.setRaw(j.value("expr", "0"));
    ref.ok = false;
    ref.error = e;
  }
}

Status ParamTable::fromJson(const json& j) {
  clear();
  nextD_ = j.value("next_d", (int64_t)1);
  const json& items = j.at("items");
  // Pass 1: names (so forward textual references resolve in pass 2).
  for (auto& it : items) {
    Param p;
    p.id = it.at("id").get<int64_t>();
    p.name = it.at("name").get<std::string>();
    p.kind = kindFromName(it.value("kind", "user"));
    p.comment = it.value("comment", "");
    p.owner = it.value("owner", (int64_t)0);
    p.expectedDim = it.value("expected_dim", (int32_t)kDimAny);
    params_[p.id] = p;
    byName_[p.name] = p.id;
  }
  // Pass 2: expressions.
  for (auto& it : items) {
    Param& p = params_[it.at("id").get<int64_t>()];
    ExprError e;
    std::string src = it.value("expr", "0");
    if (!p.expr.compile(src, nameResolver(), &e)) {
      p.expr.setRaw(src);
      p.ok = false;
      p.error = e;
    }
  }
  evaluateAll();
  return Status::Ok();
}

}  // namespace bs

namespace bs {
void ParamTable::recompileAll() {
  for (auto& [id, p] : params_) {
    std::string src = p.expr.source();
    ExprError e;
    Expr x;
    if (x.compile(src, nameResolver(), &e)) {
      p.expr = std::move(x);
    } else {
      p.expr.setRaw(src);
      p.ok = false;
      p.error = e;
    }
  }
  evaluateAll();
}
}  // namespace bs
