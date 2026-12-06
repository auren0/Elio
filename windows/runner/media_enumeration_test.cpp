#include "media_enumeration.h"
#include "media_object_policy.h"
#include "png_exif_probe.h"
#include "resource_cancellation.h"
#include <cstdio>

int main() {
  HANDLE cancel_read = nullptr, cancel_write = nullptr;
  if (!CreatePipe(&cancel_read, &cancel_write, nullptr, 0)) return 30;
  if (ResourceCancellationRequested(cancel_read) || ResourceCancellationRequested(INVALID_HANDLE_VALUE)) return 31;
  DWORD sent = 0;
  if (!WriteFile(cancel_write, "xc", 2, &sent, nullptr) || sent != 2) return 32;
  if (ResourceCancellationRequested(cancel_read) || !ResourceCancellationRequested(cancel_read) ||
      ResourceCancellationRequested(cancel_read)) return 33;
  CloseHandle(cancel_write);
  if (ResourceCancellationRequested(cancel_read)) return 34;
  CloseHandle(cancel_read);
  size_t remaining = 150000, drained = 0;
  if (!DrainCancelledResource([&](char*, size_t capacity) -> long {
    const size_t received = std::min(remaining, capacity);
    remaining -= received; drained += received;
    return static_cast<long>(received);
  }) || remaining != 0 || drained != 150000) return 35;
  drained = 0;
  if (DrainCancelledResource([&](char*, size_t capacity) -> long {
    drained += capacity; return static_cast<long>(capacity);
  }) || drained != 1024 * 1024) return 36;
  if (DrainCancelledResource([](char*, size_t) -> long { return -1; })) return 37;
  for (const bool clean : {true, false}) {
    std::string lifecycle;
    const int result = FinishCancelledResource([&]() { lifecycle += 'd'; return clean; },
      [&]() { lifecycle += 'c'; }, [&]() { lifecycle += 'r'; });
    if (result != (clean ? kReadCancelledClean : kReadCancelledAborted) ||
        lifecycle != (clean ? "dr" : "dcr")) return 38;
  }
  const uint8_t known[] = {'1','2','3','4','5','6','7','8','9'};
  if ((PngCrc(known, sizeof(known)) ^ 0xffffffffu) != 0xcbf43926u) return 14;
  std::vector<uint8_t> png = {137,80,78,71,13,10,26,10, 0,0,0,8, 'e','X','I','f', 'I','I',42,0,8,0,0,0};
  const auto crc = PngCrc(png.data() + 12, 12) ^ 0xffffffffu;
  for (int shift = 24; shift >= 0; shift -= 8) png.push_back(static_cast<uint8_t>(crc >> shift));
  size_t position = 0;
  auto read = [&](uint8_t* out, size_t length) {
    const auto take = std::min(std::min(length, png.size() - position), size_t(3));
    std::memcpy(out, png.data() + position, take); position += take; return take;
  };
  auto probe = ProbePngExif(read);
  if (!probe.checked || probe.tiff.size() != 8) return 15;
  png.back() ^= 1; position = 0;
  if (ProbePngExif(read).checked) return 16;
  png.resize(19); position = 0;
  if (ProbePngExif(read).checked) return 17;
  png = {137,80,78,71,13,10,26,10, 0,0,0,255, 'I','D','A','T'}; position = 0;
  if (!ProbePngExif(read).checked || position != 16) return 18;
  png[12] = 'e'; png[13] = 'X'; png[14] = 'I'; png[15] = 'f'; png[8] = 0xff; position = 0;
  if (ProbePngExif(read).checked || position != 16) return 19;
  using K = MediaObjectKind;
  if (ClassifyMediaObject(WPD_CONTENT_TYPE_IMAGE_ALBUM, L"Album", GUID_NULL) != K::container ||
      ClassifyMediaObject(WPD_CONTENT_TYPE_VIDEO_ALBUM, L"Album", GUID_NULL) != K::container) return 10;
  if (ClassifyMediaObject(WPD_CONTENT_TYPE_GENERIC_FILE, L"", WPD_OBJECT_FORMAT_PNG) != K::photo ||
      ClassifyMediaObject(GUID_NULL, L"opaque", WPD_OBJECT_FORMAT_MP4) != K::video) return 11;
  if (ClassifyMediaObject(WPD_CONTENT_TYPE_IMAGE, L"", GUID_NULL) != K::photo ||
      ClassifyMediaObject(WPD_CONTENT_TYPE_GENERIC_FILE, L"IMG_1.HEIC", GUID_NULL) != K::photo ||
      ClassifyMediaObject(WPD_CONTENT_TYPE_GENERIC_FILE, L"IMG_1.MOV", GUID_NULL) != K::video) return 12;
  if (ClassifyMediaObject(WPD_CONTENT_TYPE_GENERIC_FILE, L"IMG_1.AAE", GUID_NULL) != K::nonMedia ||
      ClassifyMediaObject(GUID_NULL, L"opaque", GUID_NULL) != K::unclassified) return 13;
  using S = EnumerationState;
  int opens = 0, calls = 0, waits = 0, consumed = 0;
  auto wait = [&](unsigned) { ++waits; };
  auto consume = [&](const std::wstring&) { ++consumed; return true; };
  // Failed Next returns useful children; reopening repeats IDs before new ones.
  bool ok = EnumerateFolder([&]() { ++opens; calls = 0; return S::more; }, [&]() {
    ++calls;
    if (opens == 1) return EnumerationBatch{{L"a"}, S::recoverable};
    return calls == 1 ? EnumerationBatch{{L"a", L"b"}, S::more}
                      : EnumerationBatch{{L"c"}, S::end};
  }, consume, wait);
  if (!ok || opens != 2 || waits != 1 || consumed != 3) return 1;
  // Thousands of short successful batches, duplicate IDs, final nonempty batch.
  consumed = 0; calls = 0;
  ok = EnumerateFolder([] { return S::more; }, [&]() {
    ++calls;
    return EnumerationBatch{{std::to_wstring(calls), std::to_wstring(calls)},
                            calls == 6000 ? S::end : S::more};
  }, consume, wait);
  if (!ok || consumed != 6000) return 2;
  opens = 0; waits = 0;
  ok = EnumerateFolder([&]() { ++opens; return S::recoverable; },
      [] { return EnumerationBatch{}; }, consume, wait);
  if (ok || opens != 3 || waits != 2) return 3;
  opens = 0;
  ok = EnumerateFolder([&]() { ++opens; return S::permanent; },
      [] { return EnumerationBatch{}; }, consume, wait);
  if (ok || opens != 1) return 4;
  // Metadata errors preserve siblings and cannot produce success.
  consumed = 0;
  ok = EnumerateFolder([] { return S::more; },
      [] { return EnumerationBatch{{L"bad", L"good"}, S::end}; },
      [&](const std::wstring& id) { ++consumed; return id != L"bad"; }, wait);
  if (ok || consumed != 2) return 5;
  // A broken driver cannot spin forever with empty S_OK batches.
  calls = 0;
  ok = EnumerateFolder([] { return S::more; },
      [&]() { ++calls; return EnumerationBatch{}; }, consume, wait);
  if (ok || calls != 24) return 6;
  // A disconnect does not retry; partial data remains available.
  consumed = 0; waits = 0;
  ok = EnumerateFolder([] { return S::more; },
      [] { return EnumerationBatch{{L"last"}, S::permanent}; }, consume, wait);
  if (ok || consumed != 1 || waits != 0) return 7;
  // Both storage roots, a deep tree, duplicate/cyclic roots and one failed
  // folder. Exercise the same iterative traversal used by the WPD helper.
  struct Folder { std::wstring id; int depth; };
  int roots = 0, folders = 0, media = 0, failures = 0;
  TraverseDeviceFolders(Folder{L"device", 0}, [&](const Folder& folder, auto& pending) {
    ++folders;
    if (folder.id == L"device") {
      pending.push_back({L"a", 1}); pending.push_back({L"b", 1});
      pending.push_back({L"a", 1}); pending.push_back({L"failed", 1});
    } else if (folder.id == L"failed") {
      ++failures;
    } else if (folder.depth < 2000) {
      if (folder.depth == 1) ++roots;
      pending.push_back({folder.id + L"/child", folder.depth + 1});
      pending.push_back({L"device", 0});
    } else {
      int batch = 0;
      bool all = EnumerateFolder([] { return S::more; }, [&]() {
        ++batch;
        return EnumerationBatch{{std::to_wstring(batch)}, batch == 3000 ? S::end : S::more};
      }, [&](const std::wstring&) { ++media; return true; }, wait);
      if (!all) ++failures;
    }
  }, [] { return true; });
  if (roots != 2 || folders != 4002 || media != 6000 || failures != 1) return 8;
  folders = 0;
  TraverseDeviceFolders(Folder{L"device", 0}, [&](const Folder&, auto& pending) {
    ++folders;
    pending.push_back({L"next", 1});
  }, [&]() { return folders == 0; });
  if (folders != 1) return 9;
  // Deferred (service) folders are visited last, but all of them are visited.
  std::vector<std::wstring> order;
  struct Node { std::wstring id; bool service; };
  TraverseDeviceFolders(Node{L"root", false}, [&](const Node& node, auto& pending) {
    order.push_back(node.id);
    if (node.id == L"root") {
      pending.push_back({L"dcim", false});
      pending.push_back({L".thumbs", true});
      pending.push_back({L"pictures", false});
      pending.push_back({L"data", true});
    }
  }, [] { return true; }, [](const Node& node) { return node.service; });
  const std::vector<std::wstring> expected = {L"root", L"pictures", L"dcim", L"data", L".thumbs"};
  if (order != expected) return 10;
  std::puts("Media enumeration tests passed");
  return 0;
}
