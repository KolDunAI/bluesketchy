#include "io/bsk.h"

#include <cerrno>
#include <chrono>
#include <cstring>
#include <filesystem>
#include <cstdio>
#include <ctime>
#include <fstream>
#include <map>
#include <mutex>

#include "bluesketch.h"
#include "miniz.h"
#include "util/upath.h"
#include "doc/compute_cache.h"
#include "occt/occt_loader.h"

#if defined(_WIN32)
#  include <io.h>
#  include <windows.h>
#else
#  include <fcntl.h>
#  include <unistd.h>
#endif

namespace bs::io {

namespace {
std::string isoNow() {
  std::time_t t = std::time(nullptr);
  std::tm tm{};
#if defined(_WIN32)
  gmtime_s(&tm, &t);
#else
  gmtime_r(&t, &tm);
#endif
  char buf[32];
  std::strftime(buf, sizeof buf, "%Y-%m-%dT%H:%M:%SZ", &tm);
  return buf;
}

struct Entry {
  std::string name;
  std::vector<uint8_t> data;
  std::string deflated;  // cache/ entries: the raw deflate stream as stored
  uint32_t crc = 0;
};

bool readZip(const uint8_t* data, size_t len, std::vector<Entry>* out, std::string* err) {
  mz_zip_archive zip{};
  if (!mz_zip_reader_init_mem(&zip, data, len, 0)) {
    *err = "Файл не является архивом .bsk";
    return false;
  }
  mz_uint n = mz_zip_reader_get_num_files(&zip);
  for (mz_uint i = 0; i < n; ++i) {
    mz_zip_archive_file_stat st;
    if (!mz_zip_reader_file_stat(&zip, i, &st)) continue;
    if (st.m_is_directory) continue;
    size_t sz = 0;
    void* p = mz_zip_reader_extract_to_heap(&zip, i, &sz, 0);
    if (!p) {
      mz_zip_reader_end(&zip);
      *err = std::string("Повреждена запись ") + st.m_filename;
      return false;
    }
    Entry e;
    e.name = st.m_filename;
    e.data.assign((uint8_t*)p, (uint8_t*)p + sz);
    mz_free(p);
    e.crc = st.m_crc32;
    if (e.name.rfind("cache/", 0) == 0 && st.m_method == MZ_DEFLATED) {
      size_t csz = 0;
      void* c = mz_zip_reader_extract_to_heap(&zip, i, &csz, MZ_ZIP_FLAG_COMPRESSED_DATA);
      if (c) {
        e.deflated.assign((const char*)c, csz);
        mz_free(c);
      }
    }
    out->push_back(std::move(e));
  }
  mz_zip_reader_end(&zip);
  return true;
}

const Entry* find(const std::vector<Entry>& es, const std::string& name) {
  for (auto& e : es)
    if (e.name == name) return &e;
  return nullptr;
}
}  // namespace

bool readFile(const std::string& path, std::vector<uint8_t>* out) {
  std::ifstream f(u8path(path), std::ios::binary);
  if (!f) return false;
  f.seekg(0, std::ios::end);
  auto n = f.tellg();
  if (n < 0) return false;
  f.seekg(0);
  out->resize((size_t)n);
  if (n > 0) f.read((char*)out->data(), n);
  return (bool)f;
}

// Everything a save needs, copied under the document lock; the slow part
// (cache serialization, compression, disk) runs without it.
struct SaveSnapshot {
  std::string manifest, docJson, history;
  std::vector<uint8_t> thumbnail;
  std::map<std::string, std::vector<uint8_t>> extra;
  std::shared_ptr<const PublishedStates> pub;
  std::shared_ptr<const FileCache> file;
  std::shared_ptr<const CacheBytes> bytes;
};

namespace {
void snapshot(Document& doc, SaveSnapshot* sn) {
  sn->docJson = doc.toJson().dump(1);
  const std::string& docJson = sn->docJson;
  json manifest = {{"format", "bluesketch"},
                   {"format_version", kFormatVersion},
                   {"app_version", kAppVersion},
                   {"name", doc.name()},
                   {"units", lengthUnitName(doc.units())},
                   {"modified", isoNow()},
                   {"feature_count", doc.features().size()},
                   {"has_3d", false},
                   {"has_thumbnail", !doc.thumbnail.empty()}};
  for (auto& f : doc.features())
    if (f->type != "sketch" && f->type != "plane") manifest["has_3d"] = true;
  json entries = json::array();
  entries.push_back({{"name", "document.json"}, {"size", docJson.size()},
                     {"crc32", (uint32_t)mz_crc32(MZ_CRC32_INIT, (const uint8_t*)docJson.data(), docJson.size())}});
  if (!doc.thumbnail.empty())
    entries.push_back({{"name", "thumbnail.png"}, {"size", doc.thumbnail.size()},
                       {"crc32", (uint32_t)mz_crc32(MZ_CRC32_INIT, doc.thumbnail.data(), doc.thumbnail.size())}});
  manifest["entries"] = entries;
  sn->manifest = manifest.dump(1);
  sn->thumbnail = doc.thumbnail;
  sn->extra = doc.extraEntries;
  if (doc.historyLimit > 0) {
    // Undo history, tied to this exact document.json by its CRC.
    json h = doc.historyJson((size_t)doc.historyLimit);
    if (!h["undo"].empty() || !h["redo"].empty()) {
      h["doc_crc32"] = (uint32_t)mz_crc32(MZ_CRC32_INIT, (const uint8_t*)docJson.data(), docJson.size());
      sn->history = h.dump();
    }
  }
  sn->pub = doc.cacheSnapshot();
  sn->file = doc.fileCache;
  sn->bytes = doc.cacheBytes();
}

bool addPart(mz_zip_archive* zip, const char* name, const std::string& data, const std::string& deflated,
             uint32_t crc) {
  if (!deflated.empty())
    return mz_zip_writer_add_mem_ex(zip, name, deflated.data(), deflated.size(), nullptr, 0,
                                    MZ_ZIP_FLAG_COMPRESSED_DATA, data.size(), crc);
  // Big binary blobs: fast compression (they are mostly floats and BRep).
  return mz_zip_writer_add_mem(zip, name, data.data(), data.size(), MZ_BEST_SPEED);
}

Status writeSnapshot(Document& doc, const SaveSnapshot& sn, std::vector<uint8_t>* out) {
  const std::string& docJson = sn.docJson;
  mz_zip_archive zip{};
  if (!mz_zip_writer_init_heap(&zip, 0, 64 * 1024)) return Status::Err(BS_ERR_INTERNAL, "zip init");
  bool ok = mz_zip_writer_add_mem(&zip, "manifest.json", sn.manifest.data(), sn.manifest.size(), MZ_DEFAULT_COMPRESSION) &&
            mz_zip_writer_add_mem(&zip, "document.json", docJson.data(), docJson.size(), MZ_DEFAULT_COMPRESSION);
  if (ok && !sn.thumbnail.empty())
    ok = mz_zip_writer_add_mem(&zip, "thumbnail.png", sn.thumbnail.data(), sn.thumbnail.size(), MZ_NO_COMPRESSION);
  for (auto& [name, data] : sn.extra)
    if (ok) ok = mz_zip_writer_add_mem(&zip, name.c_str(), data.data(), data.size(), MZ_DEFAULT_COMPRESSION);
  if (ok && !sn.history.empty())
    ok = mz_zip_writer_add_mem(&zip, "history/undo.json", sn.history.data(), sn.history.size(), MZ_DEFAULT_COMPRESSION);
  if (ok) {
    // Geometry cache: lets a big project open at once. Each feature state
    // carries the key of its inputs, so a cache older than the document is
    // still safe (stale entries are rebuilt on open). In order of preference:
    // the file's own cache while the model is exactly what it held (copied
    // without compressing again), the last serialized cache of these states,
    // a fresh serialization (only if the 3D kernel is free: a save never waits
    // for a running recompute), the older serialization, the file's cache.
    std::string sj, brep, meshes;
    const FileCache* file = sn.file.get();
    bool have = false, fromFile = false;
    if (file && sn.pub && sn.pub->sameAsFile) {
      fromFile = true;
    } else if (sn.pub && sn.bytes && sn.bytes->pub == sn.pub) {
      sj = sn.bytes->states, brep = sn.bytes->brep, meshes = sn.bytes->meshes;
      have = true;
    } else if (sn.pub && !sn.pub->entries.empty()) {
      geom::Kernel* K = occt::kernel();
      std::unique_lock<std::mutex> kl(occt::kernelMutex(), std::try_to_lock);
      if (K && kl.owns_lock()) {
        auto cb = std::make_shared<CacheBytes>();
        cb->pub = sn.pub;
        if (cacheToBsk(K, *sn.pub, &cb->states, &cb->brep, &cb->meshes)) {
          kl.unlock();
          doc.setCacheBytes(cb);
          sj = cb->states, brep = cb->brep, meshes = cb->meshes;
          have = true;
        }
      }
    }
    if (!have && !fromFile) {
      if (sn.bytes) {
        sj = sn.bytes->states, brep = sn.bytes->brep, meshes = sn.bytes->meshes;
        have = true;
      } else if (file) {
        fromFile = true;
      }
    }
    if (fromFile) {
      sj = file->states.data;
      have = !sj.empty() && !file->brep.data.empty();
    }
    if (have) {
      try {
        json cj = json::parse(sj);
        // Older versions reuse the cache only for this exact document.json.
        cj["doc_crc32"] = (uint32_t)mz_crc32(MZ_CRC32_INIT, (const uint8_t*)docJson.data(), docJson.size());
        sj = cj.dump();
      } catch (...) {
        have = false;
      }
    }
    if (have) {
      ok = mz_zip_writer_add_mem(&zip, "cache/states.json", sj.data(), sj.size(), MZ_DEFAULT_COMPRESSION);
      if (fromFile) {
        if (ok) ok = addPart(&zip, "cache/shapes.brep", file->brep.data, file->brep.deflated, file->brep.crc);
        if (ok && !file->meshes.data.empty())
          ok = addPart(&zip, "cache/meshes.bin", file->meshes.data, file->meshes.deflated, file->meshes.crc);
      } else {
        if (ok) ok = addPart(&zip, "cache/shapes.brep", brep, "", 0);
        if (ok && !meshes.empty()) ok = addPart(&zip, "cache/meshes.bin", meshes, "", 0);
      }
    }
  }
  void* buf = nullptr;
  size_t sz = 0;
  if (ok) ok = mz_zip_writer_finalize_heap_archive(&zip, &buf, &sz);
  if (ok) out->assign((uint8_t*)buf, (uint8_t*)buf + sz);
  if (buf) mz_free(buf);  // finalize hands the buffer over to us
  mz_zip_writer_end(&zip);
  if (!ok) return Status::Err(BS_ERR_INTERNAL, "Не удалось собрать архив");
  return Status::Ok();
}

Status writeFileAtomic(const std::string& path, const std::vector<uint8_t>& bytes);
}  // namespace

Status saveToBuffer(Document& doc, std::vector<uint8_t>* out, uint64_t* savedRevision) {
  std::lock_guard<std::mutex> sl(doc.saveMu);
  SaveSnapshot sn;
  {
    std::lock_guard<std::recursive_mutex> l(doc.mu);
    snapshot(doc, &sn);
    if (savedRevision) *savedRevision = doc.revision();
  }
  return writeSnapshot(doc, sn, out);
}

Status saveToFile(Document& doc, const std::string& path, uint64_t* savedRevision) {
  std::lock_guard<std::mutex> sl(doc.saveMu);
  SaveSnapshot sn;
  {
    std::lock_guard<std::recursive_mutex> l(doc.mu);
    snapshot(doc, &sn);
    if (savedRevision) *savedRevision = doc.revision();
  }
  std::vector<uint8_t> bytes;
  Status s = writeSnapshot(doc, sn, &bytes);
  if (!s.ok()) return s;
  return writeFileAtomic(path, bytes);
}

namespace {
Status writeFileAtomic(const std::string& path, const std::vector<uint8_t>& bytes) {
  std::string tmp = path + ".tmp";
  {
    // The app's project folder may not exist yet on first save.
    std::error_code ec;
    auto parent = u8path(path).parent_path();
    if (!parent.empty() && !std::filesystem::exists(parent, ec)) {
      std::filesystem::create_directories(parent, ec);
      if (ec) return Status::Err(BS_ERR_IO, "Не удалось создать папку: " + ec.message());
    }
  }
#if defined(_WIN32)
  FILE* f = nullptr;
  const std::wstring wtmp = u8path(tmp).wstring(), wpath = u8path(path).wstring();
  if (_wfopen_s(&f, wtmp.c_str(), L"wb") != 0 || !f)
    return Status::Err(BS_ERR_IO, "Не удалось создать файл (код " + std::to_string(errno) + ")");
  bool ok = fwrite(bytes.data(), 1, bytes.size(), f) == bytes.size() && fflush(f) == 0 && _commit(_fileno(f)) == 0;
  fclose(f);
  if (ok) {
    ok = MoveFileExW(wtmp.c_str(), wpath.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
    if (!ok) {
      // Antivirus / indexer may hold the target for a moment: retry briefly.
      for (int i = 0; i < 5 && !ok; ++i) {
        Sleep(50);
        ok = MoveFileExW(wtmp.c_str(), wpath.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
      }
    }
  }
#else
  int fd = ::open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0) return Status::Err(BS_ERR_IO, std::string("Не удалось создать файл: ") + std::strerror(errno));
  size_t off = 0;
  bool ok = true;
  while (off < bytes.size()) {
    ssize_t w = ::write(fd, bytes.data() + off, bytes.size() - off);
    if (w <= 0) { ok = false; break; }
    off += (size_t)w;
  }
  if (ok) ok = ::fsync(fd) == 0;
  ::close(fd);
  if (ok) ok = std::rename(tmp.c_str(), path.c_str()) == 0;
#endif
  if (!ok) {
    std::error_code ec;
    std::filesystem::remove(u8path(tmp), ec);
    return Status::Err(BS_ERR_IO, "Не удалось записать файл");
  }
  return Status::Ok();
}
}  // namespace

Status loadFromBuffer(const uint8_t* data, size_t len, Document& doc, uint32_t* flags) {
  std::vector<Entry> es;
  std::string err;
  if (!readZip(data, len, &es, &err)) return Status::Err(BS_ERR_FORMAT, err);
  const Entry* man = find(es, "manifest.json");
  const Entry* dj = find(es, "document.json");
  if (!man || !dj) return Status::Err(BS_ERR_FORMAT, "В файле нет manifest.json или document.json");
  json m, d;
  try {
    m = json::parse(man->data.begin(), man->data.end());
    d = json::parse(dj->data.begin(), dj->data.end());
  } catch (const std::exception& ex) {
    return Status::Err(BS_ERR_FORMAT, std::string("Повреждённый JSON: ") + ex.what());
  }
  uint32_t fl = 0;
  int fv = m.value("format_version", 1);
  if (fv > kFormatVersion) fl |= BS_OPEN_READ_ONLY_NEWER;
  // Migrations from older format versions go here (none yet: version 1).
  Status s = doc.fromJson(d);
  if (!s.ok()) return s;
  for (auto& e : es) {
    if (e.name == "manifest.json" || e.name == "document.json") continue;
    if (e.name == "thumbnail.png") doc.thumbnail = e.data;
    else if (e.name.rfind("cache/", 0) == 0) continue;  // read below
    else if (e.name == "history/undo.json") {
      // Restored only if it belongs to this document.json; never fatal.
      try {
        json h = json::parse(e.data.begin(), e.data.end());
        uint32_t crc = (uint32_t)mz_crc32(MZ_CRC32_INIT, dj->data.data(), dj->data.size());
        if (h.value("doc_crc32", (uint32_t)0) == crc) doc.restoreHistory(h);
      } catch (...) {
      }
    } else if (e.name.rfind("history/", 0) == 0) continue;
    else doc.extraEntries[e.name] = e.data;
  }
  // Geometry cache: its meshes are shown at once; the first recompute (on the
  // compute thread) reads the BRep and takes the states of features whose
  // inputs still match their key. Never fatal: anything else is rebuilt.
  const Entry* cs = find(es, "cache/states.json");
  const Entry* cb = find(es, "cache/shapes.brep");
  const Entry* cm = find(es, "cache/meshes.bin");
  if (cs && cb && !(fl & BS_OPEN_READ_ONLY_NEWER)) {
    auto raw = std::make_shared<FileCache>();
    auto part = [](const Entry* e, FileCache::Part& p) {
      p.data.assign(e->data.begin(), e->data.end());
      p.deflated = e->deflated;
      p.crc = e->crc;
    };
    part(cs, raw->states);
    part(cb, raw->brep);
    if (cm) part(cm, raw->meshes);
    doc.fileCache = raw;
    auto seed = std::make_unique<SeedFile>();
    seed->file = raw;
    if (cm && !parseCacheMeshes(raw->meshes.data, &seed->meshes)) seed->meshes.clear();
    doc.seedFromFile(std::move(seed));
    fl |= BS_OPEN_CACHE_USED;
  }
  doc.setReadOnly((fl & BS_OPEN_READ_ONLY_NEWER) != 0);
  if (flags) *flags = fl;
  return Status::Ok();
}

Status loadFromFile(const std::string& path, Document& doc, uint32_t* flags) {
  std::vector<uint8_t> bytes;
  if (!readFile(path, &bytes)) return Status::Err(BS_ERR_NOT_FOUND, "Файл не найден: " + path);
  return loadFromBuffer(bytes.data(), bytes.size(), doc, flags);
}

Status peekFile(const std::string& path, json* out) {
  std::vector<uint8_t> bytes;
  if (!readFile(path, &bytes)) return Status::Err(BS_ERR_NOT_FOUND, "Файл не найден: " + path);
  mz_zip_archive zip{};
  if (!mz_zip_reader_init_mem(&zip, bytes.data(), bytes.size(), 0)) return Status::Err(BS_ERR_FORMAT, "Не .bsk");
  size_t sz = 0;
  void* p = mz_zip_reader_extract_file_to_heap(&zip, "manifest.json", &sz, 0);
  mz_zip_reader_end(&zip);
  if (!p) return Status::Err(BS_ERR_FORMAT, "Нет manifest.json");
  try {
    json m = json::parse((char*)p, (char*)p + sz);
    m.erase("entries");
    *out = m;
  } catch (...) {
    mz_free(p);
    return Status::Err(BS_ERR_FORMAT, "Повреждённый manifest.json");
  }
  mz_free(p);
  return Status::Ok();
}

Status thumbnailFromFile(const std::string& path, std::vector<uint8_t>* png) {
  std::vector<uint8_t> bytes;
  if (!readFile(path, &bytes)) return Status::Err(BS_ERR_NOT_FOUND, "Файл не найден: " + path);
  mz_zip_archive zip{};
  if (!mz_zip_reader_init_mem(&zip, bytes.data(), bytes.size(), 0)) return Status::Err(BS_ERR_FORMAT, "Не .bsk");
  size_t sz = 0;
  void* p = mz_zip_reader_extract_file_to_heap(&zip, "thumbnail.png", &sz, 0);
  mz_zip_reader_end(&zip);
  if (!p) return Status::Err(BS_ERR_NOT_FOUND, "Нет превью");
  png->assign((uint8_t*)p, (uint8_t*)p + sz);
  mz_free(p);
  return Status::Ok();
}

}  // namespace bs::io
