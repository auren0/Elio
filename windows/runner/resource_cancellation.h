#pragma once
#include <windows.h>
#include <algorithm>
#include <cstddef>

constexpr int kReadCancelledClean = 4;
constexpr int kReadCancelledAborted = 5;

template <typename Drain, typename Cancel, typename Release>
int FinishCancelledResource(Drain drain, Cancel cancel, Release release) {
  const bool complete = drain();
  if (!complete) cancel();
  release();
  return complete ? kReadCancelledClean : kReadCancelledAborted;
}

// A short resource tail is drained without retaining or publishing it. Some
// PTP drivers reject the next resource after aborting even a small transfer.
// Never turn cancellation into an unbounded whole-video download. The parent
// independently enforces its shutdown deadline if a driver read stalls.
template <typename Read>
bool DrainCancelledResource(Read read, size_t limit = 1024 * 1024) {
  char buffer[64 * 1024];
  while (limit > 0) {
    const size_t requested = std::min(limit, sizeof(buffer));
    const auto received = read(buffer, requested);
    if (received < 0 || static_cast<size_t>(received) > requested) return false;
    if (received == 0) return true;
    limit -= static_cast<size_t>(received);
  }
  return false;
}

// Poll the private parent-to-helper pipe between resource reads. Never consume
// an interactive console or block the WPD/UI thread waiting for a command.
inline bool ResourceCancellationRequested(HANDLE input) {
  if (!input || input == INVALID_HANDLE_VALUE || GetFileType(input) != FILE_TYPE_PIPE) return false;
  DWORD available = 0;
  if (!PeekNamedPipe(input, nullptr, 0, nullptr, &available, nullptr) || !available) return false;
  char command = 0;
  DWORD received = 0;
  return ReadFile(input, &command, 1, &received, nullptr) && received == 1 && command == 'c';
}
