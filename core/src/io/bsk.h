// .bsk project file: ZIP with manifest.json, document.json, optional
// thumbnail.png, cache/ (discardable) and any unknown entries (preserved).
#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include "doc/document.h"

namespace bs::io {

// Take the document lock themselves, only to copy what is saved: serializing
// the geometry cache, compressing and writing run without it. Call without
// holding doc.mu to keep the document usable meanwhile. savedRevision: the
// revision that was written.
Status saveToBuffer(Document& doc, std::vector<uint8_t>* out, uint64_t* savedRevision = nullptr);
// Atomic: temp file + fsync + rename.
Status saveToFile(Document& doc, const std::string& path, uint64_t* savedRevision = nullptr);
// Loads into a freshly constructed document. flags: BS_OPEN_*.
Status loadFromBuffer(const uint8_t* data, size_t len, Document& doc, uint32_t* flags);
Status loadFromFile(const std::string& path, Document& doc, uint32_t* flags);
Status peekFile(const std::string& path, json* out);
Status thumbnailFromFile(const std::string& path, std::vector<uint8_t>* png);

bool readFile(const std::string& path, std::vector<uint8_t>* out);

}  // namespace bs::io
