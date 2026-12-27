// SVG reader: shapes, paths, groups, transforms, <use>, CSS classes, strokes, clip paths.
// Curves are flattened finely; fit.cpp turns the outlines back into lines and arcs.
#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>

#include "image/image.h"

namespace bs::img {

namespace {
constexpr double kPi = 3.14159265358979323846;
constexpr int kMaxDepth = 64;
constexpr size_t kMaxShapes = 200000;

struct Node {
  std::string name, text;
  std::map<std::string, std::string> attr;
  std::vector<std::unique_ptr<Node>> kids;
  std::string get(const char* k) const {
    auto it = attr.find(k);
    return it == attr.end() ? std::string() : it->second;
  }
};

std::string local(const std::string& s) {
  const size_t c = s.find(':');
  return c == std::string::npos ? s : s.substr(c + 1);
}
std::string trim(const std::string& s) {
  size_t a = 0, b = s.size();
  while (a < b && std::isspace((unsigned char)s[a])) ++a;
  while (b > a && std::isspace((unsigned char)s[b - 1])) --b;
  return s.substr(a, b - a);
}
std::string lower(std::string s) {
  for (char& c : s) c = (char)std::tolower((unsigned char)c);
  return s;
}

// Forgiving XML reader: enough for SVG files, never throws.
class Xml {
 public:
  Xml(const char* s, size_t n) : p_(s), e_(s + n) {}
  std::unique_ptr<Node> parse() {
    auto root = std::make_unique<Node>();
    std::vector<Node*> stack{root.get()};
    while (p_ < e_) {
      if (*p_ != '<') {
        const char* s = p_;
        while (p_ < e_ && *p_ != '<') ++p_;
        stack.back()->text.append(s, p_);
        continue;
      }
      if (starts("<!--")) { skipTo("-->"); continue; }
      if (starts("<![CDATA[")) {
        p_ += 9;
        const char* s = p_;
        skipTo("]]>");
        stack.back()->text.append(s, std::max(s, p_ >= e_ ? e_ : p_ - 3));
        continue;
      }
      if (starts("<?")) { skipTo("?>"); continue; }
      if (starts("<!")) { doctype(); continue; }
      if (starts("</")) {
        p_ += 2;
        const std::string n = local(word());
        skipTo(">");
        for (size_t k = stack.size(); k-- > 1;)
          if (stack[k]->name == n) { stack.resize(k); break; }
        continue;
      }
      ++p_;
      auto node = std::make_unique<Node>();
      node->name = local(word());
      bool closed = false;
      while (p_ < e_) {
        space();
        if (p_ >= e_) break;
        if (*p_ == '>') { ++p_; break; }
        if (*p_ == '/') { ++p_; closed = p_ < e_ && *p_ == '>'; if (closed) { ++p_; break; } continue; }
        const std::string k = word();
        if (k.empty()) { ++p_; continue; }
        space();
        std::string v;
        if (p_ < e_ && *p_ == '=') {
          ++p_;
          space();
          if (p_ < e_ && (*p_ == '"' || *p_ == '\'')) {
            const char q = *p_++;
            const char* s = p_;
            while (p_ < e_ && *p_ != q) ++p_;
            v = entities(std::string(s, p_));
            if (p_ < e_) ++p_;
          } else {
            v = word();
          }
        }
        // "href" and "xlink:href" are the same thing; other prefixes stay apart.
        node->attr[k == "xlink:href" ? "href" : k] = v;
      }
      if (node->name.empty()) continue;
      Node* raw = node.get();
      stack.back()->kids.push_back(std::move(node));
      if (!closed && stack.size() < 512) stack.push_back(raw);
    }
    return root;
  }

 private:
  const char *p_, *e_;
  std::map<std::string, std::string> ent_;
  bool starts(const char* s) const {
    const size_t n = std::strlen(s);
    return (size_t)(e_ - p_) >= n && !std::memcmp(p_, s, n);
  }
  void skipTo(const char* s) {
    const size_t n = std::strlen(s);
    while (p_ < e_ && !starts(s)) ++p_;
    p_ = std::min(e_, p_ + n);
  }
  void space() { while (p_ < e_ && std::isspace((unsigned char)*p_)) ++p_; }
  std::string word() {
    const char* s = p_;
    while (p_ < e_ && !std::isspace((unsigned char)*p_) && !std::strchr("=>/<\"'", *p_)) ++p_;
    return std::string(s, p_);
  }
  void doctype() {  // Illustrator keeps namespaces as <!ENTITY name "value">
    int depth = 0;
    while (p_ < e_) {
      if (starts("<!ENTITY")) {
        p_ += 8;
        space();
        const std::string n = word();
        space();
        if (p_ < e_ && (*p_ == '"' || *p_ == '\'')) {
          const char q = *p_++;
          const char* s = p_;
          while (p_ < e_ && *p_ != q) ++p_;
          ent_[n] = std::string(s, p_);
          if (p_ < e_) ++p_;
        }
        skipTo(">");
        continue;
      }
      if (*p_ == '[') ++depth;
      if (*p_ == ']') --depth;
      if (*p_++ == '>' && depth <= 0) return;
    }
  }
  std::string entities(const std::string& s) const {
    if (s.find('&') == std::string::npos) return s;
    std::string r;
    for (size_t i = 0; i < s.size(); ++i) {
      const size_t e = s[i] == '&' ? s.find(';', i) : std::string::npos;
      if (e == std::string::npos) { r += s[i]; continue; }
      const std::string n = s.substr(i + 1, e - i - 1);
      if (n == "amp") r += '&';
      else if (n == "lt") r += '<';
      else if (n == "gt") r += '>';
      else if (n == "quot") r += '"';
      else if (n == "apos") r += '\'';
      else if (!n.empty() && n[0] == '#') {
        const long c = n.size() > 1 && n[1] == 'x' ? std::strtol(n.c_str() + 2, nullptr, 16) : std::atol(n.c_str() + 1);
        r += c > 0 && c < 128 ? (char)c : ' ';
      } else if (auto it = ent_.find(n); it != ent_.end()) r += it->second;
      i = e;
    }
    return r;
  }
};

struct Mat {
  double a = 1, b = 0, c = 0, d = 1, e = 0, f = 0;
  Pt operator()(double x, double y) const { return {a * x + c * y + e, b * x + d * y + f}; }
  Mat operator*(const Mat& m) const {
    return {a * m.a + c * m.b, b * m.a + d * m.b, a * m.c + c * m.d, b * m.c + d * m.d,
            a * m.e + c * m.f + e, b * m.e + d * m.f + f};
  }
  double scale() const { return std::sqrt(std::abs(a * d - b * c)); }
};

// Numbers of a list: "1,2-3.5.5e1". strtod depends on the locale, so this one is ours.
bool number(const char*& p, const char* e, double* out) {
  while (p < e && (std::isspace((unsigned char)*p) || *p == ',')) ++p;
  const char* s = p;
  double sign = 1, v = 0;
  if (p < e && (*p == '-' || *p == '+')) sign = *p++ == '-' ? -1 : 1;
  bool any = false;
  while (p < e && std::isdigit((unsigned char)*p)) v = v * 10 + (*p++ - '0'), any = true;
  if (p < e && *p == '.') {
    ++p;
    for (double k = 0.1; p < e && std::isdigit((unsigned char)*p); k /= 10) v += k * (*p++ - '0'), any = true;
  }
  if (!any) { p = s; return false; }
  if (p + 1 < e && (*p == 'e' || *p == 'E') &&
      (std::isdigit((unsigned char)p[1]) || ((p[1] == '-' || p[1] == '+') && p + 2 < e && std::isdigit((unsigned char)p[2])))) {
    ++p;
    int es = 1, x = 0;
    if (*p == '-' || *p == '+') es = *p++ == '-' ? -1 : 1;
    while (p < e && std::isdigit((unsigned char)*p)) x = std::min(400, x * 10 + (*p++ - '0'));
    v *= std::pow(10.0, es * x);
  }
  *out = sign * v;
  return std::isfinite(*out);
}
std::vector<double> numbers(const std::string& s) {
  std::vector<double> r;
  const char *p = s.c_str(), *e = p + s.size();
  for (double v; number(p, e, &v);) r.push_back(v);
  return r;
}
// Length in user units (px); % of `whole`. mm != null: the same in mm when the unit is a real one.
double length(const std::string& s, double whole, double def, double* mm = nullptr) {
  const char *p = s.c_str(), *e = p + s.size();
  double v;
  if (!number(p, e, &v)) return def;
  const std::string u = lower(trim(std::string(p, e)));
  double k = 1;
  bool real = true;
  if (u == "mm") k = 96 / 25.4;
  else if (u == "cm") k = 96 / 2.54;
  else if (u == "in") k = 96;
  else if (u == "pt") k = 96 / 72.0;
  else if (u == "pc") k = 16;
  else if (u == "em" || u == "rem") k = 16, real = false;
  else if (u == "%") k = whole / 100, real = false;
  else real = false;
  if (mm && real) *mm = v * k * 25.4 / 96;
  return v * k;
}

Mat transformOf(const std::string& s) {
  Mat m;
  size_t i = 0;
  while (true) {
    const size_t o = s.find('(', i), c = o == std::string::npos ? o : s.find(')', o);
    if (c == std::string::npos) return m;
    std::string n = trim(s.substr(i, o - i));
    while (!n.empty() && (n[0] == ',' || std::isspace((unsigned char)n[0]))) n.erase(0, 1);
    auto v = numbers(s.substr(o + 1, c - o - 1));
    auto at = [&](size_t k, double d) { return k < v.size() ? v[k] : d; };
    if (n == "matrix" && v.size() >= 6) m = m * Mat{v[0], v[1], v[2], v[3], v[4], v[5]};
    else if (n == "translate") m = m * Mat{1, 0, 0, 1, at(0, 0), at(1, 0)};
    else if (n == "scale") m = m * Mat{at(0, 1), 0, 0, at(1, at(0, 1)), 0, 0};
    else if (n == "rotate") {
      const double a = at(0, 0) * kPi / 180, x = at(1, 0), y = at(2, 0), ca = std::cos(a), sa = std::sin(a);
      m = m * Mat{ca, sa, -sa, ca, x - ca * x + sa * y, y - sa * x - ca * y};
    } else if (n == "skewX") m = m * Mat{1, 0, std::tan(at(0, 0) * kPi / 180), 1, 0, 0};
    else if (n == "skewY") m = m * Mat{1, std::tan(at(0, 0) * kPi / 180), 0, 1, 0, 0};
    i = c + 1;
  }
}

double lumOf(double r, double g, double b) { return 0.299 * r + 0.587 * g + 0.114 * b; }

// Brightness of a colour, -1 for "none" / fully transparent, -2 if unknown.
double colorLum(const std::string& in) {
  const std::string s = lower(trim(in));
  if (s.empty()) return -2;
  if (s == "none" || s == "transparent") return -1;
  if (s[0] == '#') {
    auto h = [&](size_t i, size_t n) { return (double)std::strtol(s.substr(i, n).c_str(), nullptr, 16); };
    if (s.size() == 4 || s.size() == 5) return lumOf(h(1, 1) / 15, h(2, 1) / 15, h(3, 1) / 15);
    if (s.size() >= 7) return lumOf(h(1, 2) / 255, h(3, 2) / 255, h(5, 2) / 255);
    return -2;
  }
  const size_t o = s.find('(');
  if (o != std::string::npos && s.rfind("rgb", 0) == 0) {
    auto v = numbers(s.substr(o + 1));
    if (s.find('%') != std::string::npos) {
      v.clear();
      const char *p = s.c_str() + o + 1, *e = s.c_str() + s.size();
      for (double x; number(p, e, &x);) {
        v.push_back(x * 2.55);
        if (p < e && *p == '%') ++p;
      }
    }
    if (v.size() >= 3) return lumOf(v[0] / 255, v[1] / 255, v[2] / 255);
    return -2;
  }
  if (o != std::string::npos && s.rfind("hsl", 0) == 0) {
    std::vector<double> v;
    const char *p = s.c_str() + o + 1, *e = s.c_str() + s.size();
    for (double x; number(p, e, &x);) {
      v.push_back(x);
      if (p < e && *p == '%') ++p;
    }
    return v.size() >= 3 ? v[2] / 100 : -2;
  }
  static const std::map<std::string, double> names = {
      {"black", 0}, {"white", 1}, {"red", .299}, {"green", .295}, {"lime", .587}, {"blue", .114}, {"yellow", .886},
      {"cyan", .701}, {"aqua", .701}, {"magenta", .413}, {"fuchsia", .413}, {"gray", .5}, {"grey", .5},
      {"darkgray", .66}, {"darkgrey", .66}, {"lightgray", .83}, {"lightgrey", .83}, {"dimgray", .41}, {"silver", .75},
      {"gainsboro", .86}, {"whitesmoke", .96}, {"snow", .98}, {"ivory", .99}, {"beige", .95}, {"orange", .68},
      {"gold", .8}, {"pink", .83}, {"brown", .33}, {"maroon", .15}, {"navy", .06}, {"purple", .21}, {"teal", .35},
      {"olive", .44}, {"indigo", .15}, {"violet", .74}, {"tomato", .55}, {"coral", .66}, {"salmon", .67},
      {"khaki", .88}, {"tan", .75}, {"darkblue", .06}, {"darkred", .16}, {"darkgreen", .23}, {"skyblue", .77},
      {"steelblue", .46}, {"currentcolor", 0}};
  auto it = names.find(s);
  return it == names.end() ? -2 : it->second;
}

struct Style {
  std::string fill = "black", stroke = "none", rule = "nonzero", cap = "butt", join = "miter", width = "1",
              color = "black", clipRule = "nonzero";
  double fillOp = 1, strokeOp = 1, op = 1;
  bool hidden = false;
};

struct CssRule {
  std::string tag, id;
  std::vector<std::string> cls;
  std::vector<std::pair<std::string, std::string>> props;
  int weight = 0;
};

std::vector<std::pair<std::string, std::string>> declarations(const std::string& s) {
  std::vector<std::pair<std::string, std::string>> r;
  for (size_t i = 0; i < s.size();) {
    size_t e = s.find(';', i);
    if (e == std::string::npos) e = s.size();
    const std::string d = s.substr(i, e - i);
    if (const size_t c = d.find(':'); c != std::string::npos) {
      std::string v = trim(d.substr(c + 1));
      if (const size_t im = v.find("!important"); im != std::string::npos) v = trim(v.substr(0, im));
      r.push_back({lower(trim(d.substr(0, c))), v});
    }
    i = e + 1;
  }
  return r;
}

class Reader {
 public:
  explicit Reader(SvgImage* out) : out_(*out) {}

  Status run(const Node& root) {
    const Node* svg = find(root, "svg");
    if (!svg) return Status::Err(BS_ERR_FORMAT, "Это не SVG: в файле нет рисунка");
    index(*svg);
    double mm = 0;
    auto vb = numbers(svg->get("viewBox"));
    const bool box = vb.size() == 4 && vb[2] > 0 && vb[3] > 0;
    double w = length(svg->get("width"), box ? vb[2] : 0, 0, &mm), h = length(svg->get("height"), box ? vb[3] : 0, 0);
    if (box) out_.x = vb[0], out_.y = vb[1], out_.w = vb[2], out_.h = vb[3];
    else out_.w = w, out_.h = h;
    out_.widthMm = mm;
    if (box && mm > 0 && h > 0 && w > 0) {
      // The drawing keeps its shape inside a box of another one.
      const double k = std::min(w / vb[2], h / vb[3]);
      out_.widthMm = vb[2] * k * 25.4 / 96;
    }
    flat_ = std::max({out_.w, out_.h, 1.0}) * 2e-5;
    if (out_.w <= 0 || out_.h <= 0) flat_ = 0.01;
    Style st;
    for (auto& k : svg->kids) walk(*k, Mat{}, apply(st, *svg), 0, -1);
    if (out_.w <= 0 || out_.h <= 0) fitBox();
    if (out_.shapes.empty())
      return Status::Err(BS_ERR_FORMAT, out_.texts ? "В SVG только текст: переведите его в кривые"
                                        : out_.images ? "В SVG вложено фото: загрузите само фото" : "В SVG нет линий");
    return Status::Ok();
  }

 private:
  SvgImage& out_;
  std::map<std::string, const Node*> ids_;
  std::map<std::string, int> clips_;
  std::set<std::string> clipBusy_;
  std::vector<CssRule> css_;
  double flat_ = 0.01;

  static const Node* find(const Node& n, const char* name) {
    for (auto& k : n.kids) {
      if (k->name == name) return k.get();
      if (auto* r = find(*k, name)) return r;
    }
    return nullptr;
  }
  void index(const Node& n) {
    if (auto id = n.get("id"); !id.empty()) ids_.emplace(id, &n);
    if (n.name == "style") css(n.text);
    for (auto& k : n.kids) index(*k);
  }
  void css(std::string s) {
    for (size_t a; (a = s.find("/*")) != std::string::npos;) {
      const size_t b = s.find("*/", a + 2);
      s.erase(a, b == std::string::npos ? std::string::npos : b + 2 - a);
    }
    for (size_t i = 0; i < s.size();) {
      const size_t o = s.find('{', i), c = o == std::string::npos ? o : s.find('}', o);
      if (c == std::string::npos) break;
      const auto props = declarations(s.substr(o + 1, c - o - 1));
      const std::string sel = s.substr(i, o - i) + ",";
      for (size_t a = 0, b; (b = sel.find(',', a)) != std::string::npos; a = b + 1) {
        std::string one = trim(sel.substr(a, b - a));
        if (one.empty() || one[0] == '@' || one.find_first_of(" >+~:[") != std::string::npos) continue;
        CssRule r;
        r.props = props;
        for (size_t k = 0; k < one.size();) {
          size_t e = one.find_first_of(".#", k + 1);
          if (e == std::string::npos) e = one.size();
          const std::string part = one.substr(k, e - k);
          if (part[0] == '.') r.cls.push_back(part.substr(1)), r.weight += 10;
          else if (part[0] == '#') r.id = part.substr(1), r.weight += 100;
          else if (part != "*") r.tag = part, r.weight += 1;
          k = e;
        }
        css_.push_back(std::move(r));
      }
      i = c + 1;
    }
    std::stable_sort(css_.begin(), css_.end(), [](auto& a, auto& b) { return a.weight < b.weight; });
  }
  static void set(Style& s, const std::string& k, const std::string& v) {
    if (v.empty() || v == "inherit") return;
    auto num = [&] {
      const double x = length(v, 1, 1);  // "50%" of 1
      return std::clamp(x, 0.0, 1.0);
    };
    if (k == "fill") s.fill = v;
    else if (k == "stroke") s.stroke = v;
    else if (k == "color") s.color = v;
    else if (k == "fill-rule") s.rule = v;
    else if (k == "clip-rule") s.clipRule = v;
    else if (k == "stroke-width") s.width = v;
    else if (k == "stroke-linecap") s.cap = v;
    else if (k == "stroke-linejoin") s.join = v;
    else if (k == "fill-opacity") s.fillOp = num();
    else if (k == "stroke-opacity") s.strokeOp = num();
    else if (k == "opacity") s.op *= num();
    else if (k == "display" && v == "none") s.hidden = true;
    else if (k == "visibility") s.hidden = v != "visible";
  }
  Style apply(Style s, const Node& n) const {
    for (auto& [k, v] : n.attr) set(s, k, trim(v));
    const std::string cls = " " + n.get("class") + " ", id = n.get("id");
    for (auto& r : css_) {
      if ((!r.tag.empty() && r.tag != n.name) || (!r.id.empty() && r.id != id)) continue;
      bool ok = true;
      for (auto& c : r.cls) ok = ok && cls.find(" " + c + " ") != std::string::npos;
      if (ok)
        for (auto& [k, v] : r.props) set(s, k, v);
    }
    for (auto& [k, v] : declarations(n.get("style"))) set(s, k, v);
    return s;
  }
  static std::string urlId(const std::string& s) {
    const size_t h = s.find('#'), e = h == std::string::npos ? h : s.find_first_of(")\"'", h);
    return s.rfind("url", 0) == 0 && h != std::string::npos ? s.substr(h + 1, e == std::string::npos ? e : e - h - 1) : "";
  }
  double paint(const std::string& v, const Style& s, int depth = 0) const {
    const std::string id = urlId(v);
    if (id.empty()) return colorLum(lower(v) == "currentcolor" ? s.color : v);
    // Gradient: the mean of its stops.
    auto it = ids_.find(id);
    if (it == ids_.end() || depth > 4) return 0;
    double sum = 0;
    int n = 0;
    for (auto& k : it->second->kids)
      if (k->name == "stop") {
        std::string c = k->get("stop-color");
        for (auto& [p, q] : declarations(k->get("style")))
          if (p == "stop-color") c = q;
        sum += std::max(0.0, colorLum(c)), ++n;
      }
    if (n) return sum / n;
    const std::string h = it->second->get("href");
    return h.size() > 1 && h[0] == '#' ? paint("url(" + h + ")", s, depth + 1) : 0;
  }

  void walk(const Node& n, const Mat& parent, const Style& ps, int depth, int clip) {
    if (depth > kMaxDepth || out_.shapes.size() > kMaxShapes) return;
    static const std::set<std::string> skip = {"defs", "symbol", "clipPath", "mask", "pattern", "marker", "style",
                                               "linearGradient", "radialGradient", "metadata", "title", "desc",
                                               "filter", "script", "namedview", "foreignObject"};
    if (skip.count(n.name)) return;
    const Style s = apply(ps, n);
    if (lower(n.get("display")) == "none" || (s.hidden && n.kids.empty())) return;
    for (auto& [k, v] : declarations(n.get("style")))
      if (k == "display" && v == "none") return;
    Mat m = parent * transformOf(n.get("transform"));
    if (const std::string c = urlId(n.get("clip-path")); !c.empty()) {
      const int own = clipOf(c, m, depth);
      if (own >= 0) clip = own;  // nested clips: the inner one is taken
    }
    if (n.name == "text") { ++out_.texts; return; }
    if (n.name == "image") { ++out_.images; return; }
    if (n.name == "use") {
      const std::string h = n.get("href");
      auto it = h.size() > 1 && h[0] == '#' ? ids_.find(h.substr(1)) : ids_.end();
      if (it == ids_.end()) return;
      m = m * Mat{1, 0, 0, 1, length(n.get("x"), out_.w, 0), length(n.get("y"), out_.h, 0)};
      const Node& t = *it->second;
      if (t.name == "symbol" || t.name == "svg") {
        m = m * viewBox(t, length(n.get("width"), out_.w, 0), length(n.get("height"), out_.h, 0));
        for (auto& k : t.kids) walk(*k, m, apply(s, t), depth + 1, clip);
      } else {
        walk(t, m, s, depth + 8, clip);
      }
      return;
    }
    if (n.name == "svg") {
      m = m * Mat{1, 0, 0, 1, length(n.get("x"), out_.w, 0), length(n.get("y"), out_.h, 0)};
      m = m * viewBox(n, length(n.get("width"), out_.w, 0), length(n.get("height"), out_.h, 0));
    }
    Shape sh;
    if (outline(n, m, &sh)) {
      if (s.hidden) return;
      const double f = paint(s.fill, s), k = paint(s.stroke, s);
      // Faint paint shows the white behind it.
      auto over = [](double l, double a) { return 1 - a + a * std::max(l, 0.0); };
      sh.fill = f != -1 && s.op * s.fillOp > 0.03 && n.name != "line";
      sh.fillLum = over(f, s.op * s.fillOp);
      sh.strokeWidth = length(s.width, std::max(out_.w, out_.h), 1) * m.scale();
      sh.stroke = k != -1 && s.op * s.strokeOp > 0.03 && sh.strokeWidth > 0;
      sh.strokeLum = over(k, s.op * s.strokeOp);
      sh.evenOdd = s.rule == "evenodd";
      sh.cap = s.cap == "round" ? 1 : s.cap == "square" ? 2 : 0;
      sh.join = s.join == "round" ? 1 : s.join == "bevel" ? 2 : 0;
      sh.clip = clip;
      if (sh.fill || sh.stroke) out_.shapes.push_back(std::move(sh));
      return;
    }
    for (auto& k : n.kids) walk(*k, m, s, depth + 1, clip);
  }
  static Mat viewBox(const Node& n, double w, double h) {
    auto vb = numbers(n.get("viewBox"));
    if (vb.size() != 4 || vb[2] <= 0 || vb[3] <= 0) return {};
    if (w <= 0) w = vb[2];
    if (h <= 0) h = vb[3];
    const double k = std::min(w / vb[2], h / vb[3]);
    return {k, 0, 0, k, (w - k * vb[2]) / 2 - k * vb[0], (h - k * vb[3]) / 2 - k * vb[1]};
  }
  int clipOf(const std::string& id, const Mat& m, int depth) {
    auto it = ids_.find(id);
    if (it == ids_.end() || it->second->name != "clipPath" || it->second->get("clipPathUnits") == "objectBoundingBox")
      return -1;
    char key[200];
    std::snprintf(key, sizeof key, "%.6g %.6g %.6g %.6g %.6g %.6g ", m.a, m.b, m.c, m.d, m.e, m.f);
    if (auto f = clips_.find(key + id); f != clips_.end()) return f->second;
    if (!clipBusy_.insert(id).second) return -1;
    std::vector<Shape> keep;
    keep.swap(out_.shapes);
    const Mat cm = m * transformOf(it->second->get("transform"));
    for (auto& k : it->second->kids) walk(*k, cm, Style{}, depth + 1, -1);
    std::vector<Polyline> paths;
    for (auto& s : out_.shapes)
      for (auto& p : s.paths) paths.push_back(std::move(p));
    out_.shapes.swap(keep);
    clipBusy_.erase(id);
    out_.clips.push_back(std::move(paths));
    return clips_[key + id] = (int)out_.clips.size() - 1;
  }
  void fitBox() {
    double x0 = 1e300, y0 = 1e300, x1 = -1e300, y1 = -1e300;
    for (auto& s : out_.shapes)
      for (auto& p : s.paths)
        for (auto& q : p) x0 = std::min(x0, q[0]), y0 = std::min(y0, q[1]), x1 = std::max(x1, q[0]), y1 = std::max(y1, q[1]);
    if (x1 < x0) return;
    out_.x = x0, out_.y = y0, out_.w = std::max(x1 - x0, 1e-3), out_.h = std::max(y1 - y0, 1e-3);
  }

  // ---- outlines
  struct Pen {
    Shape* sh;
    const Mat& m;
    double flat;
    Polyline cur;
    void begin(double x, double y) { end(false), cur.push_back(m(x, y)); }
    void to(double x, double y) {
      const Pt p = m(x, y);
      if (cur.empty() || std::hypot(p[0] - cur.back()[0], p[1] - cur.back()[1]) > 1e-12) cur.push_back(p);
    }
    void end(bool closed) {
      if (cur.size() >= 2) {
        const double gap = std::hypot(cur.front()[0] - cur.back()[0], cur.front()[1] - cur.back()[1]);
        if (gap < flat) {
          if (cur.size() > 3) closed = true;
          if (closed) cur.pop_back();
        }
        sh->paths.push_back(cur), sh->closed.push_back(closed);
      }
      cur.clear();
    }
    // Steps for a curve whose control polygon is this long and turns `turn` radians.
    int steps(double len, double turn) const {
      const double k = std::max(m.scale(), 1e-12);
      const int byTurn = (int)std::ceil(turn / 0.1), byLen = (int)std::ceil(std::sqrt(len * k * turn / (8 * flat)));
      return std::clamp(std::max(byTurn, byLen), 2, 400);
    }
    void cubic(double x0, double y0, double x1, double y1, double x2, double y2, double x3, double y3) {
      const double l = std::hypot(x1 - x0, y1 - y0) + std::hypot(x2 - x1, y2 - y1) + std::hypot(x3 - x2, y3 - y2);
      auto turn = [](double ax, double ay, double bx, double by) {
        return std::abs(std::atan2(ax * by - ay * bx, ax * bx + ay * by));
      };
      double t = turn(x1 - x0, y1 - y0, x2 - x1, y2 - y1) + turn(x2 - x1, y2 - y1, x3 - x2, y3 - y2);
      if (x1 == x0 && y1 == y0) t += turn(x2 - x0, y2 - y0, x3 - x2, y3 - y2);
      if (x3 == x2 && y3 == y2) t += turn(x1 - x0, y1 - y0, x3 - x1, y3 - y1);
      const int n = t < 1e-9 ? 1 : std::max(4, steps(l, t));
      for (int k = 1; k <= n; ++k) {
        const double u = (double)k / n, v = 1 - u, a = v * v * v, b = 3 * v * v * u, c = 3 * v * u * u, d = u * u * u;
        to(a * x0 + b * x1 + c * x2 + d * x3, a * y0 + b * y1 + c * y2 + d * y3);
      }
    }
    void arc(double x0, double y0, double rx, double ry, double rot, bool large, bool sweep, double x, double y) {
      rx = std::abs(rx), ry = std::abs(ry);
      if (rx < 1e-12 || ry < 1e-12) return to(x, y);
      if (x0 == x && y0 == y) return;
      const double ph = rot * kPi / 180, cp = std::cos(ph), sp = std::sin(ph);
      const double dx = (x0 - x) / 2, dy = (y0 - y) / 2, ux = cp * dx + sp * dy, uy = -sp * dx + cp * dy;
      const double l = ux * ux / (rx * rx) + uy * uy / (ry * ry);
      if (l > 1) rx *= std::sqrt(l), ry *= std::sqrt(l);
      const double num = rx * rx * ry * ry - rx * rx * uy * uy - ry * ry * ux * ux;
      double k = std::sqrt(std::max(0.0, num / (rx * rx * uy * uy + ry * ry * ux * ux)));
      if (large == sweep) k = -k;
      const double cxp = k * rx * uy / ry, cyp = -k * ry * ux / rx;
      const double cx = cp * cxp - sp * cyp + (x0 + x) / 2, cy = sp * cxp + cp * cyp + (y0 + y) / 2;
      const double a0 = std::atan2((uy - cyp) / ry, (ux - cxp) / rx);
      double da = std::atan2((-uy - cyp) / ry, (-ux - cxp) / rx) - a0;
      if (sweep && da < 0) da += 2 * kPi;
      if (!sweep && da > 0) da -= 2 * kPi;
      ellipse(cx, cy, rx, ry, ph, a0, da);
      cur.back() = m(x, y);
    }
    void ellipse(double cx, double cy, double rx, double ry, double ph, double a0, double da) {
      const int n = steps(std::max(rx, ry) * std::abs(da), std::abs(da));
      const double cp = std::cos(ph), sp = std::sin(ph);
      for (int k = 1; k <= n; ++k) {
        const double a = a0 + da * k / n, u = rx * std::cos(a), v = ry * std::sin(a);
        to(cx + cp * u - sp * v, cy + sp * u + cp * v);
      }
    }
  };

  bool outline(const Node& n, const Mat& m, Shape* sh) const {
    Pen pen{sh, m, flat_, {}};
    auto len = [&](const char* k, double whole, double d = 0) { return length(n.get(k), whole, d); };
    const double W = out_.w, H = out_.h, D = std::hypot(W, H) / std::sqrt(2.0);
    if (n.name == "path") {
      path(n.get("d"), pen);
    } else if (n.name == "rect") {
      const double x = len("x", W), y = len("y", H), w = len("width", W), h = len("height", H);
      double rx = len("rx", W, -1), ry = len("ry", H, -1);
      if (rx < 0) rx = ry;
      if (ry < 0) ry = rx;
      rx = std::clamp(rx, 0.0, std::max(0.0, w / 2)), ry = std::clamp(ry, 0.0, std::max(0.0, h / 2));
      if (w <= 0 || h <= 0) return true;
      pen.begin(x + rx, y);
      pen.to(x + w - rx, y);
      if (rx > 0 && ry > 0) pen.ellipse(x + w - rx, y + ry, rx, ry, 0, -kPi / 2, kPi / 2);
      pen.to(x + w, y + h - ry);
      if (rx > 0 && ry > 0) pen.ellipse(x + w - rx, y + h - ry, rx, ry, 0, 0, kPi / 2);
      pen.to(x + rx, y + h);
      if (rx > 0 && ry > 0) pen.ellipse(x + rx, y + h - ry, rx, ry, 0, kPi / 2, kPi / 2);
      pen.to(x, y + ry);
      if (rx > 0 && ry > 0) pen.ellipse(x + rx, y + ry, rx, ry, 0, kPi, kPi / 2);
      pen.end(true);
    } else if (n.name == "circle" || n.name == "ellipse") {
      const bool c = n.name == "circle";
      const double rx = c ? len("r", D) : len("rx", W), ry = c ? rx : len("ry", H), x = len("cx", W), y = len("cy", H);
      if (rx <= 0 || ry <= 0) return true;
      pen.begin(x + rx, y);
      pen.ellipse(x, y, rx, ry, 0, 0, 2 * kPi);
      pen.end(true);
    } else if (n.name == "line") {
      pen.begin(len("x1", W), len("y1", H));
      pen.to(len("x2", W), len("y2", H));
      pen.end(false);
    } else if (n.name == "polygon" || n.name == "polyline") {
      auto v = numbers(n.get("points"));
      for (size_t k = 0; k + 1 < v.size(); k += 2) k ? pen.to(v[k], v[k + 1]) : pen.begin(v[k], v[k + 1]);
      pen.end(n.name == "polygon");
    } else {
      return false;
    }
    return true;
  }

  static void path(const std::string& d, Pen& pen) {
    const char *p = d.c_str(), *e = p + d.size();
    double x = 0, y = 0, sx = 0, sy = 0, cx = 0, cy = 0;
    char cmd = 0, prev = 0;
    bool open = false;
    auto num = [&](double* v) { return number(p, e, v); };
    auto flag = [&](bool* f) {  // arc flags may be glued: "a1 1 0 01.5.5"
      while (p < e && (std::isspace((unsigned char)*p) || *p == ',')) ++p;
      if (p >= e || (*p != '0' && *p != '1')) return false;
      *f = *p++ == '1';
      return true;
    };
    auto start = [&] { if (!open) pen.begin(x, y), sx = x, sy = y, open = true; };
    while (true) {
      while (p < e && (std::isspace((unsigned char)*p) || *p == ',')) ++p;
      if (p >= e) break;
      if (std::isalpha((unsigned char)*p)) cmd = *p++;
      else if (cmd == 'M') cmd = 'L';
      else if (cmd == 'm') cmd = 'l';
      else if (cmd == 'z' || cmd == 'Z' || !cmd) break;
      const char u = (char)std::toupper((unsigned char)cmd);
      const bool rel = cmd != u;
      const double ox = rel ? x : 0, oy = rel ? y : 0;
      double a, b, c, f, g, h;
      if (u == 'Z') {
        if (open) pen.end(true);
        x = sx, y = sy, open = false;
      } else if (u == 'M') {
        if (!num(&a) || !num(&b)) break;
        x = ox + a, y = oy + b;
        pen.begin(x, y), sx = x, sy = y, open = true;
      } else if (u == 'L') {
        if (!num(&a) || !num(&b)) break;
        start(), x = ox + a, y = oy + b, pen.to(x, y);
      } else if (u == 'H') {
        if (!num(&a)) break;
        start(), x = ox + a, pen.to(x, y);
      } else if (u == 'V') {
        if (!num(&a)) break;
        start(), y = oy + a, pen.to(x, y);
      } else if (u == 'C' || u == 'S') {
        if (u == 'C') {
          if (!num(&a) || !num(&b)) break;
          a += ox, b += oy;
        } else {
          const bool k = prev == 'C' || prev == 'S';
          a = k ? 2 * x - cx : x, b = k ? 2 * y - cy : y;
        }
        if (!num(&c) || !num(&f) || !num(&g) || !num(&h)) break;
        start();
        pen.cubic(x, y, a, b, ox + c, oy + f, ox + g, oy + h);
        cx = ox + c, cy = oy + f, x = ox + g, y = oy + h;
      } else if (u == 'Q' || u == 'T') {
        if (u == 'Q') {
          if (!num(&a) || !num(&b)) break;
          a += ox, b += oy;
        } else {
          const bool k = prev == 'Q' || prev == 'T';
          a = k ? 2 * x - cx : x, b = k ? 2 * y - cy : y;
        }
        if (!num(&g) || !num(&h)) break;
        start();
        const double ex = ox + g, ey = oy + h;
        pen.cubic(x, y, x + 2 * (a - x) / 3, y + 2 * (b - y) / 3, ex + 2 * (a - ex) / 3, ey + 2 * (b - ey) / 3, ex, ey);
        cx = a, cy = b, x = ex, y = ey;
      } else if (u == 'A') {
        bool l, s;
        if (!num(&a) || !num(&b) || !num(&c) || !flag(&l) || !flag(&s) || !num(&g) || !num(&h)) break;
        start();
        pen.arc(x, y, a, b, c, l, s, ox + g, oy + h);
        x = ox + g, y = oy + h;
      } else {
        break;  // as browsers do: what was read before the error stays
      }
      prev = u;
    }
    pen.end(false);
  }
};
}  // namespace

Status parseSvg(const char* text, size_t len, SvgImage* out) {
  std::string utf8;
  if (len >= 2 && (((uint8_t)text[0] == 0xFF && (uint8_t)text[1] == 0xFE) ||
                   ((uint8_t)text[0] == 0xFE && (uint8_t)text[1] == 0xFF))) {  // UTF-16: markup is ASCII
    const size_t lo = (uint8_t)text[0] == 0xFF ? 0 : 1;
    for (size_t i = 2; i + 1 < len; i += 2) utf8 += text[i + 1 - lo] ? '?' : text[i + lo];
    text = utf8.data(), len = utf8.size();
  }
  auto root = Xml(text, len).parse();
  return Reader(out).run(*root);
}

}  // namespace bs::img
