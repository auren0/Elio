#pragma once
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <vector>
#include <string>

struct PngExifResult { bool checked = false; std::vector<uint8_t> tiff; std::string issue = "not_checked"; };
inline uint32_t PngCrc(const uint8_t* bytes, size_t length, uint32_t crc = 0xffffffffu) {
  for (size_t i = 0; i < length; ++i) {
    crc ^= bytes[i];
    for (unsigned bit = 0; bit < 8; ++bit) crc = (crc >> 1) ^ (0xedb88320u & (0u - (crc & 1u)));
  }
  return crc;
}
inline uint32_t PngU32(const uint8_t* p) {
  return (uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | p[3];
}

// Read only metadata before IDAT. Never download pixels to classify a PNG.
template <class Read>
PngExifResult ProbePngExif(Read read) {
  size_t consumed = 0;
  auto exact = [&](uint8_t* out, size_t length) {
    if (length > 128 * 1024 - consumed) return false;
    size_t done = 0;
    while (done < length) {
      const size_t got = read(out + done, length - done);
      if (!got || got > length - done) return false;
      done += got; consumed += got;
    }
    return true;
  };
  const uint8_t signature[] = {137, 80, 78, 71, 13, 10, 26, 10};
  uint8_t header[8]{};
  if (!exact(header, 8) || std::memcmp(header, signature, 8)) return {false, {}, "unreadable_png_header"};
  std::array<uint8_t, 4096> discard{};
  for (unsigned chunk = 0; chunk < 128; ++chunk) {
    if (!exact(header, 8)) return {false, {}, "unreadable_chunk"};
    const uint32_t length = PngU32(header);
    if (!std::memcmp(header + 4, "IDAT", 4) || !std::memcmp(header + 4, "IEND", 4)) return {true, {}, "no_exif_before_pixels"};
    if (length > 128 * 1024 - consumed || length + 4 > 128 * 1024 - consumed) return {false, {}, "prefix_limit"};
    if (!std::memcmp(header + 4, "eXIf", 4)) {
      if (length < 8 || length > 64 * 1024) return {false, {}, "exif_size_limit"};
      std::vector<uint8_t> tiff(length);
      uint8_t checksum[4]{};
      if (!exact(tiff.data(), length) || !exact(checksum, 4)) return {false, {}, "unreadable_exif"};
      const auto crc = PngCrc(tiff.data(), tiff.size(), PngCrc(header + 4, 4)) ^ 0xffffffffu;
      if (crc != PngU32(checksum)) return {false, {}, "invalid_exif_crc"};
      return {true, std::move(tiff), "none"};
    }
    size_t remaining = size_t(length) + 4;
    while (remaining) {
      const auto take = std::min(remaining, discard.size());
      if (!exact(discard.data(), take)) return {false, {}, "unreadable_metadata"};
      remaining -= take;
    }
  }
  return {false, {}, "chunk_limit"};
}
