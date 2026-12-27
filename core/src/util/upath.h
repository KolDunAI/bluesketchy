// UTF-8 std::string -> filesystem path. On Windows narrow paths would go
// through the ANSI code page and break Cyrillic names; this keeps UTF-8.
#pragma once
#include <filesystem>
#include <string>

namespace bs {
inline std::filesystem::path u8path(const std::string& s) {
  return std::filesystem::path(std::u8string(s.begin(), s.end()));
}
}  // namespace bs
