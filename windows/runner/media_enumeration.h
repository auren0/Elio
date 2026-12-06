#pragma once
#include <string>
#include <unordered_set>
#include <vector>

// Short batches are not EOF. Keep IDs returned alongside an error or S_FALSE.
enum class EnumerationState { more, end, recoverable, permanent };
struct EnumerationBatch {
  std::vector<std::wstring> ids;
  EnumerationState state = EnumerationState::more;
};

// Iterative traversal handles every storage root without a recursion limit.
// Folders for which `defer` is true are visited only after every other pending
// folder, so user media is reported before app-internal storage. Order never
// changes which folders are visited, only when.
template <class Folder, class Visit, class Active, class Defer>
void TraverseDeviceFolders(Folder root, Visit visit, Active active, Defer defer) {
  std::vector<Folder> pending = {std::move(root)};
  std::unordered_set<std::wstring> visited;
  while (!pending.empty() && active()) {
    size_t index = pending.size() - 1;
    for (size_t i = pending.size(); i-- > 0;) {
      if (!defer(pending[i])) { index = i; break; }
    }
    Folder folder = std::move(pending[index]);
    pending.erase(pending.begin() + static_cast<std::ptrdiff_t>(index));
    if (!visited.insert(folder.id).second) continue;
    visit(folder, pending);
  }
}

template <class Folder, class Visit, class Active>
void TraverseDeviceFolders(Folder root, Visit visit, Active active) {
  TraverseDeviceFolders(std::move(root), std::move(visit), std::move(active),
                        [](const Folder&) { return false; });
}

template <class Open, class Next, class Consume, class Backoff>
bool EnumerateFolder(Open open, Next next, Consume consume, Backoff backoff) {
  std::unordered_set<std::wstring> seen;
  bool complete = true;
  for (unsigned attempt = 0; attempt < 3; ++attempt) {
    auto state = open();
    if (state == EnumerationState::permanent) return false;
    if (state != EnumerationState::recoverable) {
      unsigned stalled = 0;
      for (;;) {
        auto batch = next();
        unsigned added = 0;
        for (const auto& id : batch.ids) {
          if (id.empty()) { complete = false; continue; }
          if (!seen.insert(id).second) continue;
          ++added;
          if (!consume(id)) complete = false;
        }
        if (batch.state == EnumerationState::end) return complete;
        if (batch.state == EnumerationState::permanent) return false;
        if (batch.state == EnumerationState::recoverable) break;
        // Bound drivers that return success indefinitely without progress.
        stalled = added ? 0 : stalled + 1;
        if (stalled >= 8) break;
      }
    }
    if (attempt < 2) backoff(attempt);
  }
  return false;
}
