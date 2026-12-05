#pragma once
#include <windows.h>
#include <portabledevice.h>
#include <algorithm>
#include <cwctype>
#include <string>
#include <vector>

inline bool VideoExtension(const std::wstring& name) {
  const auto pos = name.find_last_of(L'.');
  if (pos == std::wstring::npos) return false;
  std::wstring ext = name.substr(pos);
  std::transform(ext.begin(), ext.end(), ext.begin(), [](wchar_t c) { return static_cast<wchar_t>(std::towlower(c)); });
  const std::vector<std::wstring> allowed = {L".mp4", L".mov", L".m4v", L".3gp", L".avi", L".mkv", L".webm"};
  return std::find(allowed.begin(), allowed.end(), ext) != allowed.end();
}

inline bool MediaExtension(const std::wstring& name) {
  if (VideoExtension(name)) return true;
  const auto pos = name.find_last_of(L'.');
  if (pos == std::wstring::npos) return false;
  std::wstring ext = name.substr(pos);
  std::transform(ext.begin(), ext.end(), ext.begin(), [](wchar_t c) { return static_cast<wchar_t>(std::towlower(c)); });
  const std::vector<std::wstring> allowed = {L".jpg", L".jpeg", L".png", L".heic", L".heif", L".dng", L".webp", L".gif", L".bmp", L".tif", L".tiff"};
  return std::find(allowed.begin(), allowed.end(), ext) != allowed.end();
}

enum class MediaObjectKind { container, photo, video, nonMedia, unclassified };

inline MediaObjectKind ClassifyMediaObject(REFGUID type, const std::wstring& name, REFGUID format) {
  if (type == WPD_CONTENT_TYPE_FOLDER || type == WPD_CONTENT_TYPE_FUNCTIONAL_OBJECT ||
      type == WPD_CONTENT_TYPE_IMAGE_ALBUM || type == WPD_CONTENT_TYPE_VIDEO_ALBUM) return MediaObjectKind::container;
  if (type == WPD_CONTENT_TYPE_VIDEO || VideoExtension(name) || format == WPD_OBJECT_FORMAT_MP4 ||
      format == WPD_OBJECT_FORMAT_AVI || format == WPD_OBJECT_FORMAT_MPEG) return MediaObjectKind::video;
  if (type == WPD_CONTENT_TYPE_IMAGE || MediaExtension(name) || format == WPD_OBJECT_FORMAT_EXIF ||
      format == WPD_OBJECT_FORMAT_JFIF || format == WPD_OBJECT_FORMAT_PNG || format == WPD_OBJECT_FORMAT_GIF ||
      format == WPD_OBJECT_FORMAT_BMP || format == WPD_OBJECT_FORMAT_TIFF || format == WPD_OBJECT_FORMAT_TIFFEP ||
      format == WPD_OBJECT_FORMAT_TIFFIT) return MediaObjectKind::photo;
  return type == GUID_NULL ? MediaObjectKind::unclassified : MediaObjectKind::nonMedia;
}
