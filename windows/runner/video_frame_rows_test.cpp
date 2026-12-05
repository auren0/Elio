#include "video_frame_rows.h"

#include <cstdio>

int main() {
  std::vector<uint8_t> out;
  const uint8_t padded[] = {1, 2, 3, 4, 5, 6, 7, 8, 99, 99, 99, 99,
                            9, 10, 11, 12, 13, 14, 15, 16, 99, 99, 99, 99};
  const std::vector<uint8_t> expected = {1, 2, 3, 4, 5, 6, 7, 8,
                                         9, 10, 11, 12, 13, 14, 15, 16};
  if (!CopyVideoFrameRows(true, padded, sizeof(padded), 0, 12, 2, 2, out) || out != expected) return 1;
  if (!CopyVideoFrameRows(true, padded, sizeof(padded), 12, -12, 2, 2, out) ||
      out[0] != 9 || out[8] != 1) return 2;
  if (!CopyVideoFrameRows(true, padded, sizeof(padded), 0, 4, 1, 1, out) ||
      out != std::vector<uint8_t>({1, 2, 3, 4})) return 3;
  if (CopyVideoFrameRows(false, padded, sizeof(padded), 0, 12, 2, 2, out)) return 4;
  if (CopyVideoFrameRows(true, padded, 19, 0, 12, 2, 2, out)) return 5;
  if (CopyVideoFrameRows(true, padded, sizeof(padded), 0, 7, 2, 2, out)) return 6;
  if (CopyVideoFrameRows(true, padded, sizeof(padded), 0, -12, 2, 2, out)) return 7;
  if (CopyVideoFrameRows(true, nullptr, sizeof(padded), 0, 12, 2, 2, out)) return 8;
  if (CopyVideoFrameRows(true, padded, sizeof(padded), 0, 12, 0, 2, out)) return 9;
  if (CopyVideoFrameRows(true, padded, sizeof(padded), 0, 12, 2, 20000000, out)) return 10;
  std::puts("Video frame row tests passed");
  return 0;
}
