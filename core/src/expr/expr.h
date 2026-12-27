// Expression engine: parses formulas like "width / 2 + 3 mm" into a compact
// bytecode once; evaluation is a tight stack loop (microseconds).
#pragma once

#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <vector>

namespace bs {

// Physical dimension: exponents of length and angle.
struct Dim {
  int8_t L = 0;
  int8_t A = 0;
  bool operator==(const Dim& o) const { return L == o.L && A == o.A; }
  bool operator!=(const Dim& o) const { return !(*this == o); }
  bool isNone() const { return L == 0 && A == 0; }
};

// Value in internal units: mm for length, rad for angle.
struct Quantity {
  double v = 0;
  Dim dim;
};

// Public dimension kinds (match bs_dim_e in bluesketch.h).
enum DimKind : int32_t { kDimAny = -1, kDimNone = 0, kDimLength = 1, kDimAngle = 2 };
Dim dimOfKind(int32_t kind);
// -2 if the dim is not one of none/length/angle.
int32_t kindOfDim(Dim d);

struct ExprError {
  int32_t code = 0;     // bs_status_e
  std::string message;  // Russian, user-facing
  int32_t pos = -1;     // UTF-16 offset into the source
  int32_t len = 0;
};

// Units of the document (bare numbers in length fields).
enum class LengthUnit { mm, cm, m, in };
double lengthUnitScale(LengthUnit u);  // mm per unit
const char* lengthUnitName(LengthUnit u);
std::optional<LengthUnit> parseLengthUnit(const std::string& s);

class Expr {
 public:
  // Resolves an identifier to a parameter id (nullopt = unknown name).
  using NameResolver = std::function<std::optional<int64_t>(const std::string&)>;
  // Value of a referenced parameter; may fail (e.g. referenced param has an error).
  using ValueResolver = std::function<std::optional<Quantity>(int64_t)>;
  // Current name of a parameter id (for re-printing after rename).
  using NameOf = std::function<std::string(int64_t)>;

  Expr() = default;

  // Compiles source. On failure returns false and fills err.
  bool compile(const std::string& source, const NameResolver& names, ExprError* err);

  // Evaluates. expected: DimKind. defaultLength: unit for bare numbers.
  bool eval(const ValueResolver& values, int32_t expected, LengthUnit defaultLength, Quantity* out,
            ExprError* err) const;

  const std::string& source() const { return source_; }
  // Rebuilds source text with current parameter names (after a rename).
  void refreshNames(const NameOf& nameOf);
  // Replace every reference to `id` by a literal text (used when deleting a param).
  void inlineReference(int64_t id, const std::string& literal, const NameResolver& names);

  const std::vector<int64_t>& references() const { return refIds_; }
  bool isLiteral() const;  // no references and no functions (plain "20 mm")
  bool empty() const { return code_.empty(); }
  // Keep text that failed to compile (shown to the user as an error).
  void setRaw(const std::string& text) { *this = Expr(); source_ = text; }

  struct Instr {
    enum Op : uint8_t { Num, Ref, Neg, Add, Sub, Mul, Div, Pow, Call } op;
    uint8_t fn = 0;    // Call: function index
    uint8_t argc = 0;  // Call: argument count
    bool bare = false; // Num: plain literal without unit
    Dim dim;           // Num
    double num = 0;    // Num
    int64_t ref = 0;   // Ref
    int32_t pos = 0, len = 0;  // byte span in source (for errors)
  };

 private:
  struct Span {
    int32_t offset, len;  // bytes
    int64_t id;
  };
  std::string source_;
  std::vector<Instr> code_;
  std::vector<Span> spans_;
  std::vector<int64_t> refIds_;
  friend class ExprParser;
};

// Formats a value for display: "25 mm", "45°", "1.5". Trims trailing zeros.
std::string formatQuantity(double value, int32_t dimKind, LengthUnit unit, int precision = 3);
// Literal for inlining: "25 mm" / "45 deg" / "1.5" — exact, re-parsable.
std::string literalQuantity(double value, int32_t dimKind, LengthUnit unit);

// UTF-8 byte offset -> UTF-16 code unit offset.
int32_t utf16Offset(const std::string& s, int32_t byteOffset);

// Valid identifier for a parameter name?
bool isValidParamName(const std::string& name);
// Reserved words (functions, constants, units).
bool isReservedName(const std::string& name);

}  // namespace bs
