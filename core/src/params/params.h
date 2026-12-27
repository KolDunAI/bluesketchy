// Document-wide parameter table: user parameters, sketch dimensions (dN) and
// numeric fields of features — one namespace, one dependency graph.
#pragma once

#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

#include "expr/expr.h"
#include "util/json.h"

namespace bs {

enum class ParamKind { User = 0, Dimension = 1, Feature = 2 };
const char* paramKindName(ParamKind k);

struct Param {
  int64_t id = 0;
  std::string name;
  ParamKind kind = ParamKind::User;
  std::string comment;
  int64_t owner = 0;            // feature id (0 for user params)
  int32_t expectedDim = kDimAny;
  Expr expr;
  // evaluation result
  bool ok = false;
  Quantity value;
  ExprError error;
};

struct Status {
  int32_t code = 0;
  std::string message;
  int32_t pos = -1, len = 0;
  json items = json::array();
  bool ok() const { return code == 0; }
  static Status Ok() { return {}; }
  static Status Err(int32_t c, std::string m) {
    Status s;
    s.code = c;
    s.message = std::move(m);
    return s;
  }
  static Status FromExpr(const ExprError& e) {
    Status s;
    s.code = e.code;
    s.message = e.message;
    s.pos = e.pos;
    s.len = e.len;
    return s;
  }
};

class ParamTable {
 public:
  // Timeline index of a feature (owner). Return -1 if unknown.
  using OrderFn = std::function<int32_t(int64_t featureId)>;
  using IdAlloc = std::function<int64_t()>;

  void setOrderFn(OrderFn f) { order_ = std::move(f); }
  void setIdAlloc(IdAlloc f) { alloc_ = std::move(f); }
  void setUnits(LengthUnit u) { units_ = u; }
  LengthUnit units() const { return units_; }

  // Creates a parameter. name empty -> auto "dN" (for Dimension/Feature).
  Status add(const std::string& name, const std::string& expr, const std::string& comment,
             ParamKind kind, int64_t owner, int32_t expectedDim, int64_t* outId);
  Status setExpr(int64_t id, const std::string& expr);
  Status rename(int64_t id, const std::string& newName);
  Status setComment(int64_t id, const std::string& comment);
  // force: replace references by the current value literal.
  Status remove(int64_t id, bool force);
  // Remove all params owned by a feature (no usage check; used by feature delete
  // after the caller verified). Returns removed ids.
  std::vector<int64_t> removeOwnedBy(int64_t owner);

  // Params that reference `id` directly.
  std::vector<int64_t> directUsers(int64_t id) const;

  // Evaluate an expression in the context of a feature (0 = end of timeline).
  Status evalExpr(const std::string& text, int64_t contextFeature, int32_t expectedDim,
                  Quantity* out) const;

  // Re-evaluates everything in dependency order. Returns ids whose value or
  // status changed.
  std::set<int64_t> evaluateAll();

  // Validates forward references for the whole table (after a timeline move).
  Status validateOrder() const;

  const Param* get(int64_t id) const;
  Param* getMutable(int64_t id);
  std::optional<int64_t> find(const std::string& name) const;
  const std::map<int64_t, Param>& all() const { return params_; }
  std::optional<double> value(int64_t id) const;

  // Timeline position used for forward-reference checks.
  int32_t effectivePos(int64_t id) const;

  json toJson() const;
  Status fromJson(const json& j);
  // Restore / drop a single param (undo).
  json paramToJson(const Param& p) const;
  void restoreParam(const json& j);  // re-inserts or replaces
  void erase(int64_t id);
  int64_t nextDNumber() const { return nextD_; }
  void setNextDNumber(int64_t n) { nextD_ = n; }

  void clear();
  // Recompile every expression from its source text (after bulk restore).
  void recompileAll();

 private:
  std::map<int64_t, Param> params_;
  std::unordered_map<std::string, int64_t> byName_;
  OrderFn order_;
  IdAlloc alloc_;
  LengthUnit units_ = LengthUnit::mm;
  int64_t nextD_ = 1;
  int64_t localNextId_ = 1;

  Expr::NameResolver nameResolver() const;
  Status checkGraph(int64_t changedId, const Expr& newExpr) const;
  int32_t ownerPos(const Param& p) const;
  int32_t effectivePosWith(int64_t id, int64_t overId, const Expr* overExpr,
                           std::map<int64_t, int32_t>& memo, int depth) const;
  std::string autoName();
};

}  // namespace bs
