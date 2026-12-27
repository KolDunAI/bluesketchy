#include "expr/expr.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstring>

#include "bluesketch.h"

namespace bs {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr double kDeg = kPi / 180.0;

enum Fn : uint8_t {
  F_SIN, F_COS, F_TAN, F_ASIN, F_ACOS, F_ATAN, F_ATAN2, F_SQRT, F_ABS,
  F_MIN, F_MAX, F_ROUND, F_FLOOR, F_CEIL, F_COUNT
};
const char* kFnNames[F_COUNT] = {"sin", "cos", "tan", "asin", "acos", "atan", "atan2",
                                 "sqrt", "abs", "min", "max", "round", "floor", "ceil"};
// min/max arg counts
const int kFnMinArgs[F_COUNT] = {1, 1, 1, 1, 1, 1, 2, 1, 1, 1, 1, 1, 1, 1};
const int kFnMaxArgs[F_COUNT] = {1, 1, 1, 1, 1, 1, 2, 1, 1, 64, 64, 1, 1, 1};

struct UnitDef {
  const char* name;
  double scale;
  Dim dim;
};
const UnitDef kUnits[] = {
    {"mm", 1.0, {1, 0}},   {"cm", 10.0, {1, 0}},  {"m", 1000.0, {1, 0}},
    {"in", 25.4, {1, 0}},  {"\"", 25.4, {1, 0}},  {"deg", kDeg, {0, 1}},
    {"\xC2\xB0", kDeg, {0, 1}}, {"rad", 1.0, {0, 1}},
};

bool isIdentStart(unsigned char c) { return std::isalpha(c) || c == '_' || c >= 0x80; }
bool isIdentChar(unsigned char c) { return std::isalnum(c) || c == '_' || c >= 0x80; }
// Array variables end in "_%" (w_%, length_%, _%): a '%' right after '_' belongs to the name.
bool isPercentAfterUnderscore(const std::string& s, size_t i) { return s[i] == '%' && i > 0 && s[i - 1] == '_'; }

// Multi-byte operator glyphs that must not be eaten as identifier bytes.
bool startsWith(const std::string& s, size_t i, const char* lit) {
  return s.compare(i, std::strlen(lit), lit) == 0;
}
bool isOperatorGlyph(const std::string& s, size_t i) {
  return startsWith(s, i, "\xC3\x97") /* × */ || startsWith(s, i, "\xC3\xB7") /* ÷ */ ||
         startsWith(s, i, "\xE2\x88\x92") /* − */ || startsWith(s, i, "\xC2\xB0") /* ° */ ||
         startsWith(s, i, "\xE2\x8B\x85") /* ⋅ */;
}
}  // namespace

Dim dimOfKind(int32_t kind) {
  switch (kind) {
    case kDimLength: return {1, 0};
    case kDimAngle: return {0, 1};
    default: return {0, 0};
  }
}
int32_t kindOfDim(Dim d) {
  if (d.L == 0 && d.A == 0) return kDimNone;
  if (d.L == 1 && d.A == 0) return kDimLength;
  if (d.L == 0 && d.A == 1) return kDimAngle;
  return -2;
}

double lengthUnitScale(LengthUnit u) {
  switch (u) {
    case LengthUnit::mm: return 1.0;
    case LengthUnit::cm: return 10.0;
    case LengthUnit::m: return 1000.0;
    case LengthUnit::in: return 25.4;
  }
  return 1.0;
}
const char* lengthUnitName(LengthUnit u) {
  switch (u) {
    case LengthUnit::mm: return "mm";
    case LengthUnit::cm: return "cm";
    case LengthUnit::m: return "m";
    case LengthUnit::in: return "in";
  }
  return "mm";
}
std::optional<LengthUnit> parseLengthUnit(const std::string& s) {
  if (s == "mm") return LengthUnit::mm;
  if (s == "cm") return LengthUnit::cm;
  if (s == "m") return LengthUnit::m;
  if (s == "in") return LengthUnit::in;
  return std::nullopt;
}

int32_t utf16Offset(const std::string& s, int32_t byteOffset) {
  int32_t u = 0;
  for (int32_t i = 0; i < byteOffset && i < (int32_t)s.size();) {
    unsigned char c = s[i];
    int n = c < 0x80 ? 1 : (c >> 5) == 6 ? 2 : (c >> 4) == 14 ? 3 : (c >> 3) == 30 ? 4 : 1;
    u += (n == 4) ? 2 : 1;
    i += n;
  }
  return u;
}

bool isReservedName(const std::string& n) {
  for (auto* f : kFnNames)
    if (n == f) return true;
  for (auto& u : kUnits)
    if (n == u.name) return true;
  return n == "pi";
}

bool isValidParamName(const std::string& n) {
  if (n.empty() || n.size() > 64) return false;
  if (!isIdentStart((unsigned char)n[0])) return false;
  for (size_t i = 0; i < n.size(); ++i) {
    if (isOperatorGlyph(n, i)) return false;
    if (!isIdentChar((unsigned char)n[i])) return false;
  }
  return !isReservedName(n);
}

// ------------------------------------------------------------------ parser

class ExprParser {
 public:
  ExprParser(const std::string& s, const Expr::NameResolver& names, Expr& out, ExprError* err)
      : s_(s), names_(names), out_(out), err_(err) {}

  bool run() {
    skipWs();
    if (i_ >= s_.size()) return fail(BS_ERR_PARSE, "Пустое выражение", 0, 0);
    if (!parseExpr()) return false;
    skipWs();
    if (i_ < s_.size()) return fail(BS_ERR_PARSE, "Лишние символы в конце", (int)i_, (int)(s_.size() - i_));
    return true;
  }

 private:
  const std::string& s_;
  const Expr::NameResolver& names_;
  Expr& out_;
  ExprError* err_;
  size_t i_ = 0;
  int callDepth_ = 0;

  bool fail(int code, const std::string& msg, int pos, int len) {
    if (err_) {
      err_->code = code;
      err_->message = msg;
      err_->pos = utf16Offset(s_, pos);
      err_->len = utf16Offset(s_, pos + len) - err_->pos;
    }
    return false;
  }
  void skipWs() {
    while (i_ < s_.size() && (s_[i_] == ' ' || s_[i_] == '\t' || s_[i_] == '\n' || s_[i_] == '\r'))
      ++i_;
  }
  bool eat(const char* lit) {
    skipWs();
    if (startsWith(s_, i_, lit)) {
      i_ += std::strlen(lit);
      return true;
    }
    return false;
  }
  void emit(Expr::Instr::Op op, int pos, int len) {
    Expr::Instr in{};
    in.op = op;
    in.pos = pos;
    in.len = len;
    out_.code_.push_back(in);
  }

  bool parseExpr() {
    if (!parseTerm()) return false;
    for (;;) {
      skipWs();
      size_t p = i_;
      if (eat("+")) {
        if (!parseTerm()) return false;
        emit(Expr::Instr::Add, (int)p, 1);
      } else if (eat("-") || eat("\xE2\x88\x92")) {
        if (!parseTerm()) return false;
        emit(Expr::Instr::Sub, (int)p, 1);
      } else {
        return true;
      }
    }
  }
  bool parseTerm() {
    if (!parseUnary()) return false;
    for (;;) {
      skipWs();
      size_t p = i_;
      if (eat("*") || eat("\xC3\x97") || eat("\xE2\x8B\x85")) {
        if (!parseUnary()) return false;
        emit(Expr::Instr::Mul, (int)p, 1);
      } else if (eat("/") || eat("\xC3\xB7")) {
        if (!parseUnary()) return false;
        emit(Expr::Instr::Div, (int)p, 1);
      } else {
        return true;
      }
    }
  }
  bool parseUnary() {
    skipWs();
    size_t p = i_;
    if (eat("-") || eat("\xE2\x88\x92")) {
      if (!parseUnary()) return false;
      emit(Expr::Instr::Neg, (int)p, 1);
      return true;
    }
    if (eat("+")) return parseUnary();
    return parsePower();
  }
  bool parsePower() {
    if (!parsePostfix()) return false;
    skipWs();
    size_t p = i_;
    if (eat("**") || eat("^")) {
      if (!parseUnary()) return false;
      emit(Expr::Instr::Pow, (int)p, 1);
    }
    return true;
  }
  // primary followed by an optional unit
  bool parsePostfix() {
    if (!parsePrimary()) return false;
    skipWs();
    // unit?
    for (auto& u : kUnits) {
      size_t n = std::strlen(u.name);
      if (startsWith(s_, i_, u.name)) {
        // must not be the prefix of a longer identifier ("mm" vs "mmx")
        bool alpha = std::isalpha((unsigned char)u.name[0]);
        if (alpha && i_ + n < s_.size() && isIdentChar((unsigned char)s_[i_ + n]) &&
            !isOperatorGlyph(s_, i_ + n))
          continue;
        // "m" could be a parameter named m only if not directly after a primary — here it is a unit.
        Expr::Instr in{};
        in.op = Expr::Instr::Num;
        in.num = u.scale;
        in.dim = u.dim;
        in.pos = (int)i_;
        in.len = (int)n;
        out_.code_.push_back(in);
        emit(Expr::Instr::Mul, (int)i_, (int)n);
        i_ += n;
        return true;
      }
    }
    return true;
  }
  bool parseNumber() {
    size_t start = i_;
    std::string buf;
    bool seenDot = false, seenDigit = false;
    while (i_ < s_.size()) {
      char c = s_[i_];
      if (std::isdigit((unsigned char)c)) {
        buf += c;
        seenDigit = true;
        ++i_;
      } else if ((c == '.' || (c == ',' && callDepth_ == 0)) && !seenDot && i_ + 1 < s_.size() &&
                 std::isdigit((unsigned char)s_[i_ + 1])) {
        buf += '.';
        seenDot = true;
        ++i_;
      } else if (c == '.' && !seenDot) {
        buf += '.';
        seenDot = true;
        ++i_;
      } else {
        break;
      }
    }
    // exponent
    if (i_ < s_.size() && (s_[i_] == 'e' || s_[i_] == 'E')) {
      size_t j = i_ + 1;
      if (j < s_.size() && (s_[j] == '+' || s_[j] == '-')) ++j;
      if (j < s_.size() && std::isdigit((unsigned char)s_[j])) {
        buf += 'e';
        buf.append(s_, i_ + 1, j - i_ - 1);
        i_ = j;
        while (i_ < s_.size() && std::isdigit((unsigned char)s_[i_])) buf += s_[i_++];
      }
    }
    if (!seenDigit) return fail(BS_ERR_PARSE, "Ожидается число", (int)start, 1);
    Expr::Instr in{};
    in.op = Expr::Instr::Num;
    in.num = std::strtod(buf.c_str(), nullptr);
    in.bare = true;
    in.pos = (int)start;
    in.len = (int)(i_ - start);
    out_.code_.push_back(in);
    return true;
  }
  bool parsePrimary() {
    skipWs();
    if (i_ >= s_.size()) return fail(BS_ERR_PARSE, "Выражение оборвалось", (int)s_.size(), 0);
    char c = s_[i_];
    if (std::isdigit((unsigned char)c) || (c == '.' && i_ + 1 < s_.size() && std::isdigit((unsigned char)s_[i_ + 1])))
      return parseNumber();
    if (c == '(') {
      size_t p = i_;
      ++i_;
      int saved = callDepth_;
      callDepth_ = 0;
      if (!parseExpr()) return false;
      callDepth_ = saved;
      if (!eat(")")) return fail(BS_ERR_PARSE, "Не закрыта скобка", (int)p, 1);
      return true;
    }
    if (isIdentStart((unsigned char)c) && !isOperatorGlyph(s_, i_)) {
      size_t start = i_;
      while (i_ < s_.size() &&
             ((isIdentChar((unsigned char)s_[i_]) && !isOperatorGlyph(s_, i_)) || isPercentAfterUnderscore(s_, i_)))
        ++i_;
      std::string name = s_.substr(start, i_ - start);
      skipWs();
      // function call?
      if (i_ < s_.size() && s_[i_] == '(') {
        int fn = -1;
        for (int f = 0; f < F_COUNT; ++f)
          if (name == kFnNames[f]) fn = f;
        if (name == "arcsin") fn = F_ASIN;
        if (name == "arccos") fn = F_ACOS;
        if (name == "arctan") fn = F_ATAN;
        if (fn < 0)
          return fail(BS_ERR_PARSE, "Неизвестная функция '" + name + "'", (int)start, (int)name.size());
        ++i_;
        ++callDepth_;
        int argc = 0;
        skipWs();
        if (i_ < s_.size() && s_[i_] == ')') {
          ++i_;
        } else {
          for (;;) {
            if (!parseExpr()) return false;
            ++argc;
            if (eat(",") || eat(";")) continue;
            if (eat(")")) break;
            return fail(BS_ERR_PARSE, "Ожидается ')' или ','", (int)i_, 1);
          }
        }
        --callDepth_;
        if (argc < kFnMinArgs[fn] || argc > kFnMaxArgs[fn])
          return fail(BS_ERR_PARSE, "Неверное число аргументов у " + name, (int)start, (int)(i_ - start));
        Expr::Instr in{};
        in.op = Expr::Instr::Call;
        in.fn = (uint8_t)fn;
        in.argc = (uint8_t)argc;
        in.pos = (int)start;
        in.len = (int)(i_ - start);
        out_.code_.push_back(in);
        return true;
      }
      if (name == "pi") {
        Expr::Instr in{};
        in.op = Expr::Instr::Num;
        in.num = kPi;
        in.bare = true;
        in.pos = (int)start;
        in.len = 2;
        out_.code_.push_back(in);
        return true;
      }
      auto id = names_ ? names_(name) : std::nullopt;
      if (!id)
        return fail(BS_ERR_NOT_FOUND, "Неизвестное имя '" + name + "'", (int)start, (int)name.size());
      Expr::Instr in{};
      in.op = Expr::Instr::Ref;
      in.ref = *id;
      in.pos = (int)start;
      in.len = (int)name.size();
      out_.code_.push_back(in);
      out_.spans_.push_back({(int32_t)start, (int32_t)name.size(), *id});
      return true;
    }
    return fail(BS_ERR_PARSE, std::string("Неожиданный символ"), (int)i_, 1);
  }
};

bool Expr::compile(const std::string& source, const NameResolver& names, ExprError* err) {
  Expr tmp;
  tmp.source_ = source;
  ExprParser p(tmp.source_, names, tmp, err);
  if (!p.run()) return false;
  for (auto& sp : tmp.spans_)
    if (std::find(tmp.refIds_.begin(), tmp.refIds_.end(), sp.id) == tmp.refIds_.end())
      tmp.refIds_.push_back(sp.id);
  *this = std::move(tmp);
  return true;
}

bool Expr::isLiteral() const {
  for (auto& in : code_)
    if (in.op == Instr::Ref || in.op == Instr::Call) return false;
  return true;
}

void Expr::refreshNames(const NameOf& nameOf) {
  if (spans_.empty()) return;
  std::string out;
  int32_t last = 0;
  std::vector<Span> newSpans;
  int32_t delta = 0;
  for (auto& sp : spans_) {
    out.append(source_, last, sp.offset - last);
    std::string n = nameOf(sp.id);
    newSpans.push_back({(int32_t)out.size(), (int32_t)n.size(), sp.id});
    out += n;
    last = sp.offset + sp.len;
    delta += (int32_t)n.size() - sp.len;
  }
  out.append(source_, last, std::string::npos);
  // Fix byte positions in code (for error reporting). Positions of refs shift.
  for (auto& in : code_) {
    int32_t shift = 0;
    for (size_t k = 0; k < spans_.size(); ++k)
      if (spans_[k].offset < in.pos) shift += newSpans[k].len - spans_[k].len;
    in.pos += shift;
  }
  source_ = std::move(out);
  spans_ = std::move(newSpans);
}

void Expr::inlineReference(int64_t id, const std::string& literal, const NameResolver& names) {
  std::string out;
  int32_t last = 0;
  for (auto& sp : spans_) {
    out.append(source_, last, sp.offset - last);
    if (sp.id == id)
      out += "(" + literal + ")";
    else
      out.append(source_, sp.offset, sp.len);
    last = sp.offset + sp.len;
  }
  out.append(source_, last, std::string::npos);
  ExprError e;
  Expr tmp;
  if (tmp.compile(out, names, &e)) *this = std::move(tmp);
}

// ------------------------------------------------------------------ eval

namespace {
struct Slot {
  Quantity q;
  bool bare;
};
}  // namespace

bool Expr::eval(const ValueResolver& values, int32_t expected, LengthUnit defLen, Quantity* out,
                ExprError* err) const {
  auto fail = [&](int code, const std::string& msg, const Instr& in) {
    if (err) {
      err->code = code;
      err->message = msg;
      err->pos = utf16Offset(source_, in.pos);
      err->len = utf16Offset(source_, in.pos + in.len) - err->pos;
    }
    return false;
  };
  // Give a bare number the default units of `d`: length in the document unit,
  // angle in degrees, also powers of them ("sqrt(di^2 + 9)": 9 is mm^2).
  auto adopt = [&](Slot& s, Dim d) {
    if (!s.bare || !s.q.dim.isNone()) return;
    if (d.isNone()) return;
    s.q.v *= std::pow(lengthUnitScale(defLen), d.L) * std::pow(kDeg, d.A);
    s.q.dim = d;
    s.bare = false;
  };

  Slot stack[64];
  int sp = 0;
  for (const Instr& in : code_) {
    switch (in.op) {
      case Instr::Num:
        if (sp >= 64) return fail(BS_ERR_PARSE, "Слишком сложное выражение", in);
        stack[sp++] = {{in.num, in.dim}, in.bare};
        break;
      case Instr::Ref: {
        if (sp >= 64) return fail(BS_ERR_PARSE, "Слишком сложное выражение", in);
        auto q = values ? values(in.ref) : std::nullopt;
        if (!q) return fail(BS_ERR_NOT_FOUND, "Значение '" + source_.substr(in.pos, in.len) + "' не вычислено", in);
        // A dimensionless parameter ("k = 3") acts like a bare number: in a
        // length field it means 3 mm, next to a length it is mm.
        stack[sp++] = {*q, q->dim.isNone()};
        break;
      }
      case Instr::Neg:
        stack[sp - 1].q.v = -stack[sp - 1].q.v;
        break;
      case Instr::Add:
      case Instr::Sub: {
        Slot b = stack[--sp];
        Slot& a = stack[sp - 1];
        adopt(a, b.q.dim);
        adopt(b, a.q.dim);
        if (a.q.dim != b.q.dim) return fail(BS_ERR_UNITS, "Нельзя складывать величины разной размерности", in);
        a.q.v = in.op == Instr::Add ? a.q.v + b.q.v : a.q.v - b.q.v;
        a.bare = a.bare && b.bare;
        break;
      }
      case Instr::Mul:
      case Instr::Div: {
        Slot b = stack[--sp];
        Slot& a = stack[sp - 1];
        if (in.op == Instr::Mul) {
          a.q.v *= b.q.v;
          a.q.dim.L += b.q.dim.L;
          a.q.dim.A += b.q.dim.A;
        } else {
          if (b.q.v == 0) return fail(BS_ERR_PARSE, "Деление на ноль", in);
          a.q.v /= b.q.v;
          a.q.dim.L -= b.q.dim.L;
          a.q.dim.A -= b.q.dim.A;
        }
        // A literal with a unit ("20 mm") is not bare any more.
        a.bare = a.bare && b.bare && a.q.dim.isNone();
        if (std::abs(a.q.dim.L) > 8 || std::abs(a.q.dim.A) > 8)
          return fail(BS_ERR_UNITS, "Недопустимая размерность", in);
        break;
      }
      case Instr::Pow: {
        Slot b = stack[--sp];
        Slot& a = stack[sp - 1];
        if (!b.q.dim.isNone()) return fail(BS_ERR_UNITS, "Показатель степени должен быть безразмерным", in);
        if (!a.q.dim.isNone()) {
          double n = std::round(b.q.v);
          if (std::abs(n - b.q.v) > 1e-12 || std::abs(n) > 4)
            return fail(BS_ERR_UNITS, "Размерную величину можно возводить только в целую степень", in);
          a.q.dim.L = (int8_t)(a.q.dim.L * n);
          a.q.dim.A = (int8_t)(a.q.dim.A * n);
        }
        a.q.v = std::pow(a.q.v, b.q.v);
        a.bare = a.bare && b.bare;
        break;
      }
      case Instr::Call: {
        int n = in.argc;
        Slot* args = &stack[sp - n];
        Slot r{};
        auto needNone = [&](Slot& s) { return s.q.dim.isNone(); };
        auto angleArg = [&](Slot& s, double* rad) {
          if (s.q.dim == Dim{0, 1}) { *rad = s.q.v; return true; }
          if (s.q.dim.isNone()) { *rad = s.q.v; return true; }  // dimensionless = radians
          return false;
        };
        double x;
        switch (in.fn) {
          case F_SIN: case F_COS: case F_TAN:
            if (!angleArg(args[0], &x)) return fail(BS_ERR_UNITS, "Аргумент должен быть углом", in);
            r.q.v = in.fn == F_SIN ? std::sin(x) : in.fn == F_COS ? std::cos(x) : std::tan(x);
            break;
          case F_ASIN: case F_ACOS: case F_ATAN:
            if (!needNone(args[0])) return fail(BS_ERR_UNITS, "Аргумент должен быть безразмерным", in);
            x = args[0].q.v;
            if ((in.fn != F_ATAN) && (x < -1 || x > 1)) return fail(BS_ERR_PARSE, "Аргумент вне [-1, 1]", in);
            r.q.v = in.fn == F_ASIN ? std::asin(x) : in.fn == F_ACOS ? std::acos(x) : std::atan(x);
            r.q.dim = {0, 1};
            break;
          case F_ATAN2:
            adopt(args[0], args[1].q.dim);
            adopt(args[1], args[0].q.dim);
            if (args[0].q.dim != args[1].q.dim) return fail(BS_ERR_UNITS, "Аргументы atan2 разной размерности", in);
            r.q.v = std::atan2(args[0].q.v, args[1].q.v);
            r.q.dim = {0, 1};
            break;
          case F_SQRT:
            if (args[0].q.dim.L % 2 || args[0].q.dim.A % 2)
              return fail(BS_ERR_UNITS, "Корень из величины нечётной размерности", in);
            if (args[0].q.v < 0) return fail(BS_ERR_PARSE, "Корень из отрицательного числа", in);
            r.q.v = std::sqrt(args[0].q.v);
            r.q.dim = {(int8_t)(args[0].q.dim.L / 2), (int8_t)(args[0].q.dim.A / 2)};
            r.bare = args[0].bare;
            break;
          case F_ABS: case F_ROUND: case F_FLOOR: case F_CEIL:
            r = args[0];
            r.q.v = in.fn == F_ABS ? std::abs(r.q.v) : in.fn == F_ROUND ? std::round(r.q.v)
                  : in.fn == F_FLOOR ? std::floor(r.q.v) : std::ceil(r.q.v);
            break;
          case F_MIN: case F_MAX: {
            Dim d = args[0].q.dim;
            for (int k = 0; k < n; ++k) if (!args[k].q.dim.isNone()) d = args[k].q.dim;
            for (int k = 0; k < n; ++k) adopt(args[k], d);
            r = args[0];
            for (int k = 1; k < n; ++k) {
              if (args[k].q.dim != r.q.dim) return fail(BS_ERR_UNITS, "Аргументы разной размерности", in);
              r.q.v = in.fn == F_MIN ? std::min(r.q.v, args[k].q.v) : std::max(r.q.v, args[k].q.v);
              r.bare = r.bare && args[k].bare;
            }
            break;
          }
        }
        sp -= n;
        stack[sp++] = r;
        break;
      }
    }
  }
  if (sp != 1) {
    if (err) { err->code = BS_ERR_PARSE; err->message = "Некорректное выражение"; err->pos = 0; err->len = 0; }
    return false;
  }
  Slot res = stack[0];
  // A dimensionless result in a length or angle field is in the document
  // units, like a bare number: "k", "max(3, 5)", "sin(30 deg) * 10" (0.26).
  if ((expected == kDimLength || expected == kDimAngle) && res.q.dim.isNone()) {
    res.bare = true;
    adopt(res, dimOfKind(expected));
  }
  if (!std::isfinite(res.q.v)) {
    if (err) { err->code = BS_ERR_PARSE; err->message = "Результат не является числом"; err->pos = 0; err->len = utf16Offset(source_, (int)source_.size()); }
    return false;
  }
  if (expected != kDimAny && res.q.dim != dimOfKind(expected)) {
    if (err) {
      err->code = BS_ERR_UNITS;
      err->message = expected == kDimLength  ? "Ожидается длина"
                     : expected == kDimAngle ? "Ожидается угол"
                                             : "Ожидается безразмерное число";
      err->pos = 0;
      err->len = utf16Offset(source_, (int)source_.size());
    }
    return false;
  }
  if (expected == kDimAny && kindOfDim(res.q.dim) == -2) {
    if (err) { err->code = BS_ERR_UNITS; err->message = "Результат должен быть длиной, углом или числом"; err->pos = 0; err->len = utf16Offset(source_, (int)source_.size()); }
    return false;
  }
  *out = res.q;
  return true;
}

// ------------------------------------------------------------------ formatting

static std::string trimNum(double v, int precision) {
  char buf[64];
  if (std::abs(v) < 0.5 * std::pow(10.0, -precision)) v = 0;
  std::snprintf(buf, sizeof buf, "%.*f", precision, v);
  std::string s = buf;
  if (s.find('.') != std::string::npos) {
    while (!s.empty() && s.back() == '0') s.pop_back();
    if (!s.empty() && s.back() == '.') s.pop_back();
  }
  if (s == "-0") s = "0";
  return s;
}

std::string formatQuantity(double value, int32_t kind, LengthUnit unit, int precision) {
  if (kind == kDimLength) return trimNum(value / lengthUnitScale(unit), precision) + " " + lengthUnitName(unit);
  if (kind == kDimAngle) return trimNum(value / kDeg, precision) + "\xC2\xB0";
  return trimNum(value, precision);
}

std::string literalQuantity(double value, int32_t kind, LengthUnit unit) {
  char buf[64];
  if (kind == kDimLength) {
    std::snprintf(buf, sizeof buf, "%.12g %s", value / lengthUnitScale(unit), lengthUnitName(unit));
  } else if (kind == kDimAngle) {
    std::snprintf(buf, sizeof buf, "%.12g deg", value / kDeg);
  } else {
    std::snprintf(buf, sizeof buf, "%.12g", value);
  }
  return buf;
}

}  // namespace bs
