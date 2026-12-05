#pragma once

#include <cstdint>
#include <cstring>
#include <vector>

// Copies an RGB32 frame into tightly packed, top-down BGRX rows.
inline bool CopyVideoFrameRows(bool rgb32, const uint8_t* allocation,
                               size_t length, size_t first, int32_t pitch,
                               uint32_t width, uint32_t height,
                               std::vector<uint8_t>& output) {
  if (!rgb32 || !allocation || !width || !height ||
      static_cast<uint64_t>(width) * height > 20000000ULL || first > length) return false;
  const uint64_t row = static_cast<uint64_t>(width) * 4;
  const int64_t signed_pitch = pitch;
  const uint64_t stride = signed_pitch < 0 ? -signed_pitch : signed_pitch;
  if (stride < row) return false;
  const int64_t last = static_cast<int64_t>(first) + signed_pitch * (height - 1);
  if (last < 0 || static_cast<uint64_t>(last) + row > length ||
      static_cast<uint64_t>(first) + row > length) return false;
  output.resize(static_cast<size_t>(row * height));
  for (uint32_t y = 0; y < height; ++y) {
    const auto offset = static_cast<int64_t>(first) + signed_pitch * y;
    std::memcpy(output.data() + static_cast<size_t>(row * y),
                allocation + static_cast<size_t>(offset), static_cast<size_t>(row));
  }
  return true;
}
