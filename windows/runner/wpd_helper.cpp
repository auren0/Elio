#include <windows.h>
#include <portabledeviceapi.h>
#include <portabledevice.h>
#include <wincodec.h>
#include <shellapi.h>
#include <oleauto.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <shlwapi.h>
#include <atomic>
#include <mutex>
#include <wrl/client.h>
#include <fcntl.h>
#include <io.h>

#include <algorithm>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <cwctype>
#include <iostream>
#include <string>
#include <unordered_set>
#include <vector>
#include "video_frame_rows.h"
#include "media_enumeration.h"
#include "media_object_policy.h"
#include "png_exif_probe.h"
#include "resource_cancellation.h"

using Microsoft::WRL::ComPtr;

static std::string Utf8(const std::wstring& value) {
  if (value.empty()) return {};
  int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(),
      static_cast<int>(value.size()), nullptr, 0, nullptr, nullptr);
  if (!size) return {};
  std::string result(size, '\0');
  WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(),
      static_cast<int>(value.size()), result.data(), size, nullptr, nullptr);
  return result;
}

static std::string Json(const std::wstring& value) {
  std::string result = "\"";
  for (unsigned char c : Utf8(value)) {
    if (c == '"' || c == '\\') { result += '\\'; result += c; }
    else if (c < 0x20) {
      char escaped[7];
      sprintf_s(escaped, "\\u%04x", c);
      result += escaped;
    } else result += c;
  }
  return result + '"';
}

static int Failure(const char* action, HRESULT hr) {
  std::fprintf(stderr, "%s (Windows error 0x%08lX). Unlock the phone and allow file or photo access.\n", action, static_cast<unsigned long>(hr));
  return 1;
}

static std::wstring ManagerString(IPortableDeviceManager* manager, LPCWSTR id,
    HRESULT (STDMETHODCALLTYPE IPortableDeviceManager::*method)(LPCWSTR, LPWSTR, DWORD*)) {
  DWORD length = 0;
  if (FAILED((manager->*method)(id, nullptr, &length)) || length == 0) return {};
  std::vector<wchar_t> value(length);
  if (FAILED((manager->*method)(id, value.data(), &length))) return {};
  return value.data();
}

static int Devices() {
  ComPtr<IPortableDeviceManager> manager;
  HRESULT hr = CoCreateInstance(CLSID_PortableDeviceManager, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&manager));
  if (FAILED(hr)) return Failure("Could not access Windows Portable Devices", hr);
  hr = manager->RefreshDeviceList();
  if (FAILED(hr)) return Failure("Could not refresh portable devices", hr);
  DWORD count = 0;
  hr = manager->GetDevices(nullptr, &count);
  if (FAILED(hr)) return Failure("Could not list portable devices", hr);
  if (!count) return 0;
  std::vector<PWSTR> ids(count, nullptr);
  hr = manager->GetDevices(ids.data(), &count);
  if (FAILED(hr)) {
    for (auto id : ids) CoTaskMemFree(id);
    return Failure("Could not list portable devices", hr);
  }
  for (DWORD i = 0; i < count; ++i) {
    const std::wstring name = ManagerString(manager.Get(), ids[i], &IPortableDeviceManager::GetDeviceFriendlyName);
    const std::wstring maker = ManagerString(manager.Get(), ids[i], &IPortableDeviceManager::GetDeviceManufacturer);
    const std::wstring description = ManagerString(manager.Get(), ids[i], &IPortableDeviceManager::GetDeviceDescription);
    std::cout << "{\"id\":" << Json(ids[i]) << ",\"name\":" << Json(name) << ",\"manufacturer\":" << Json(maker) << ",\"description\":" << Json(description) << "}\n";
    CoTaskMemFree(ids[i]);
  }
  return 0;
}

static HRESULT OpenDevice(LPCWSTR id, ComPtr<IPortableDevice>& device, ComPtr<IPortableDeviceContent>& content) {
  HRESULT hr = CoCreateInstance(CLSID_PortableDeviceFTM, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&device));
  if (FAILED(hr)) return hr;
  ComPtr<IPortableDeviceValues> options;
  hr = CoCreateInstance(CLSID_PortableDeviceValues, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&options));
  if (FAILED(hr)) return hr;
  options->SetStringValue(WPD_CLIENT_NAME, L"Elio");
  options->SetUnsignedIntegerValue(WPD_CLIENT_MAJOR_VERSION, 1);
  options->SetUnsignedIntegerValue(WPD_CLIENT_MINOR_VERSION, 0);
  options->SetUnsignedIntegerValue(WPD_CLIENT_REVISION, 0);
  options->SetUnsignedIntegerValue(WPD_CLIENT_DESIRED_ACCESS, GENERIC_READ);
  hr = device->Open(id, options.Get());
  if (FAILED(hr)) return hr;
  return device->Content(&content);
}

static HRESULT SupportsObjectDeletion(IPortableDevice* device, bool& supported) {
  supported = false;
  ComPtr<IPortableDeviceCapabilities> capabilities;
  HRESULT hr = device->Capabilities(&capabilities);
  if (FAILED(hr)) return hr;
  ComPtr<IPortableDeviceKeyCollection> commands;
  hr = capabilities->GetSupportedCommands(&commands);
  if (FAILED(hr)) return hr;
  DWORD count = 0;
  hr = commands->GetCount(&count);
  if (FAILED(hr)) return hr;
  for (DWORD i = 0; i < count; ++i) {
    PROPERTYKEY command{};
    hr = commands->GetAt(i, &command);
    if (FAILED(hr)) return hr;
    if (IsEqualGUID(command.fmtid,
                    WPD_COMMAND_OBJECT_MANAGEMENT_DELETE_OBJECTS.fmtid) &&
        command.pid == WPD_COMMAND_OBJECT_MANAGEMENT_DELETE_OBJECTS.pid) {
      supported = true;
      return S_OK;
    }
  }
  return S_OK;
}

static int Capabilities(IPortableDevice* device) {
  bool supported = false;
  const HRESULT hr = SupportsObjectDeletion(device, supported);
  std::cout << "{\"deleteObjects\":"
            << (FAILED(hr) ? "null" : supported ? "true" : "false")
            << ",\"readOnlySession\":true,\"safeMoveValidated\":false}\n"
            << std::flush;
  return 0;
}

// Resolve in the session that will actually read the object; IDs from another
// WPD session are not a stable cross-session identity contract.
static HRESULT ResolvePersistentObject(IPortableDeviceContent* content, LPCWSTR persistent_id, std::wstring& id) {
  if (!persistent_id || !*persistent_id) return E_INVALIDARG;
  ComPtr<IPortableDevicePropVariantCollection> input, output;
  HRESULT hr = CoCreateInstance(CLSID_PortableDevicePropVariantCollection, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&input));
  if (FAILED(hr)) return hr;
  PROPVARIANT value{};
  value.vt = VT_LPWSTR;
  value.pwszVal = const_cast<LPWSTR>(persistent_id); // Add copies the borrowed value.
  hr = input->Add(&value);
  if (FAILED(hr)) return hr;
  hr = content->GetObjectIDsFromPersistentUniqueIDs(input.Get(), &output);
  if (FAILED(hr)) return hr;
  PROPVARIANT resolved{};
  hr = output->GetAt(0, &resolved);
  if (SUCCEEDED(hr) && resolved.vt == VT_LPWSTR && resolved.pwszVal && *resolved.pwszVal) id = resolved.pwszVal;
  PropVariantClear(&resolved);
  return FAILED(hr) ? hr : id.empty() ? HRESULT_FROM_WIN32(ERROR_NOT_FOUND) : S_OK;
}

static HRESULT VerifyPersistentObject(IPortableDeviceContent* content, LPCWSTR id, LPCWSTR expected, ULONGLONG* size = nullptr) {
  if (!expected || !*expected) return E_INVALIDARG;
  ComPtr<IPortableDeviceProperties> properties;
  HRESULT hr = content->Properties(&properties);
  if (FAILED(hr)) return hr;
  ComPtr<IPortableDeviceKeyCollection> keys;
  hr = CoCreateInstance(CLSID_PortableDeviceKeyCollection, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&keys));
  if (FAILED(hr)) return hr;
  keys->Add(WPD_OBJECT_PERSISTENT_UNIQUE_ID);
  if (size) keys->Add(WPD_OBJECT_SIZE);
  ComPtr<IPortableDeviceValues> values;
  hr = properties->GetValues(id, keys.Get(), &values);
  if (FAILED(hr)) return hr;
  PWSTR actual = nullptr;
  hr = values->GetStringValue(WPD_OBJECT_PERSISTENT_UNIQUE_ID, &actual);
  const bool matches = SUCCEEDED(hr) && actual && std::wcscmp(actual, expected) == 0;
  CoTaskMemFree(actual);
  if (matches && size && FAILED(values->GetUnsignedLargeIntegerValue(WPD_OBJECT_SIZE, size))) return E_FAIL;
  return matches ? S_OK : HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
}

static int PngMetadata(IPortableDeviceContent* content, LPCWSTR, LPCWSTR expected) {
  PngExifResult result;
  ComPtr<IPortableDeviceResources> resources;
  ULONGLONG declared_size = 0;
  std::wstring resolved;
  auto hr = ResolvePersistentObject(content, expected, resolved);
  if (SUCCEEDED(hr)) hr = VerifyPersistentObject(content, resolved.c_str(), expected, &declared_size);
  if (SUCCEEDED(hr) && (declared_size == 0 || declared_size > 16 * 1024 * 1024)) hr = HRESULT_FROM_WIN32(ERROR_FILE_TOO_LARGE);
  if (SUCCEEDED(hr)) hr = content->Transfer(&resources);
  ComPtr<IStream> original;
  DWORD optimal = 0;
  if (SUCCEEDED(hr)) hr = resources->GetStream(resolved.c_str(), WPD_RESOURCE_DEFAULT, STGM_READ, &optimal, &original);
  if (SUCCEEDED(hr) && original) {
    ULONGLONG received_total = 0;
    std::vector<uint8_t> buffer(std::max<DWORD>(4096, std::min<DWORD>(optimal, 256 * 1024)));
    size_t cursor = 0, available = 0;
    bool eof = false, read_failed = false;
    auto fill = [&]() {
      ULONG received = 0;
      const auto read_hr = original->Read(buffer.data(), static_cast<ULONG>(buffer.size()), &received);
      received_total += received;
      cursor = 0; available = received;
      read_failed = FAILED(read_hr);
      eof = !received && !read_failed;
      return !read_failed && !eof && received_total <= declared_size;
    };
    result = ProbePngExif([&](uint8_t* data, size_t length) -> size_t {
      size_t delivered = 0;
      while (delivered < length) {
        if (cursor == available && !fill()) break;
        const auto take = std::min(length - delivered, available - cursor);
        std::memcpy(data + delivered, buffer.data() + cursor, take);
        cursor += take; delivered += take;
      }
      return delivered;
    });
    // This PTP driver does not reliably recover from short resource reads,
    // including after Cancel. Drain the bounded PNG without retaining pixels.
    // Inspection stays in its own helper, after enumeration has exited.
    while (!read_failed && !eof && received_total <= declared_size) fill();
    if (!eof || received_total != declared_size) result = {false, {}, "incomplete_resource"};
  } else {
    result.issue = "resource_unavailable";
  }
  original.Reset();
  std::string hex;
  const char* digits = "0123456789abcdef";
  for (const auto byte : result.tiff) { hex += digits[byte >> 4]; hex += digits[byte & 15]; }
  std::cout << "{\"pngMetadataChecked\":" << (result.checked ? "true" : "false")
            << ",\"pngMetadataCode\":" << static_cast<unsigned long>(hr)
            << ",\"pngMetadataIssue\":\"" << result.issue << "\",\"pngExifHex\":\"" << hex << "\"}\n" << std::flush;
  return 0;
}

static std::string GuidText(REFGUID guid) {
  wchar_t value[40]{};
  StringFromGUID2(guid, value, 40);
  return Utf8(value);
}

static std::string BoolJson(IPortableDeviceValues* values, REFPROPERTYKEY key) {
  BOOL value = FALSE;
  return values && SUCCEEDED(values->GetBoolValue(key, &value)) ? (value ? "true" : "false") : "null";
}

static int InspectObject(IPortableDeviceContent* content, LPCWSTR id, LPCWSTR expected) {
  HRESULT hr = VerifyPersistentObject(content, id, expected);
  if (FAILED(hr)) return Failure("Source identity could not be revalidated", hr);
  ComPtr<IPortableDeviceProperties> properties;
  hr = content->Properties(&properties);
  if (FAILED(hr)) return Failure("Object properties unavailable", hr);
  ComPtr<IPortableDeviceKeyCollection> keys;
  hr = properties->GetSupportedProperties(id, &keys);
  if (FAILED(hr)) return Failure("Supported properties unavailable", hr);
  DWORD reported_supported_count = 0;
  keys->GetCount(&reported_supported_count);
  // Probe these documented optional values even when the driver omits them
  // from its advertised list. An error value means unknown, never false.
  keys->Add(WPD_OBJECT_CAN_DELETE);
  keys->Add(WPD_MEDIA_WIDTH);
  keys->Add(WPD_MEDIA_HEIGHT);
  ComPtr<IPortableDeviceValues> values;
  hr = properties->GetValues(id, keys.Get(), &values);
  if (FAILED(hr)) return Failure("Object properties unavailable", hr);
  DWORD count = 0;
  hr = keys->GetCount(&count);
  if (FAILED(hr)) return Failure("Property count unavailable", hr);
  GUID type = GUID_NULL, format = GUID_NULL;
  values->GetGuidValue(WPD_OBJECT_CONTENT_TYPE, &type);
  values->GetGuidValue(WPD_OBJECT_FORMAT, &format);
  const auto kind = ClassifyMediaObject(type, L"", format);
  const char* kind_name = kind == MediaObjectKind::container ? "container" : kind == MediaObjectKind::photo ? "photo" :
      kind == MediaObjectKind::video ? "video" : kind == MediaObjectKind::nonMedia ? "nonMedia" : "unclassified";
  ULONGLONG size = 0;
  const auto size_hr = values->GetUnsignedLargeIntegerValue(WPD_OBJECT_SIZE, &size);
  std::wstring resolved;
  const auto mapping_hr = ResolvePersistentObject(content, expected, resolved);
  const bool mapping_verified = SUCCEEDED(mapping_hr) && SUCCEEDED(VerifyPersistentObject(content, resolved.c_str(), expected));
  std::cout << "{\"identityMatches\":true,\"readOnlySession\":true,\"safeMoveValidated\":false,\"kind\":\"" << kind_name
            << "\",\"size\":" << (SUCCEEDED(size_hr) ? std::to_string(size) : "null")
            << ",\"reportedCanDelete\":" << BoolJson(values.Get(), WPD_OBJECT_CAN_DELETE)
            << ",\"puidMappingVerified\":" << (mapping_verified ? "true" : "false")
            << ",\"objectIdChanged\":" << (mapping_verified && resolved != id ? "true" : "false")
            << ",\"reportedSupportedProperties\":" << reported_supported_count
            << ",\"puidMappingCode\":" << static_cast<unsigned long>(mapping_hr)
            << ",\"properties\":[";
  for (DWORD index = 0; index < count; ++index) {
    PROPERTYKEY key{};
    if (FAILED(keys->GetAt(index, &key))) return Failure("Property key unavailable", E_FAIL);
    PROPVARIANT value{};
    const auto value_hr = values->GetValue(key, &value);
    if (index) std::cout << ',';
    // Report schema, availability and safe dimensions only. Redact all strings,
    // dates, serial numbers, GPS and other image/device metadata values.
    const bool dimension = IsEqualPropertyKey(key, WPD_MEDIA_WIDTH) || IsEqualPropertyKey(key, WPD_MEDIA_HEIGHT);
    std::cout << "{\"key\":\"" << GuidText(key.fmtid) << ':' << key.pid << "\",\"type\":" << value.vt
              << ",\"available\":" << (SUCCEEDED(value_hr) && value.vt != VT_ERROR ? "true" : "false");
    if (dimension && value.vt == VT_UI4) std::cout << ",\"dimension\":" << value.ulVal;
    if (value.vt == VT_ERROR) std::cout << ",\"error\":" << static_cast<unsigned long>(value.scode);
    std::cout << '}';
    PropVariantClear(&value);
  }
  std::cout << "]}\n" << std::flush;
  return 0;
}

static std::string DateJson(IPortableDeviceValues* values, REFPROPERTYKEY key) {
  PROPVARIANT date;
  PropVariantInit(&date);
  SYSTEMTIME time{};
  const bool valid = SUCCEEDED(values->GetValue(key, &date)) && date.vt == VT_DATE &&
      VariantTimeToSystemTime(date.date, &time) && time.wYear >= 1900 && time.wYear <= 2100;
  char text[32]{};
  if (valid) sprintf_s(text, "%04d-%02d-%02dT%02d:%02d:%02d", time.wYear, time.wMonth, time.wDay, time.wHour, time.wMinute, time.wSecond);
  PropVariantClear(&date);
  return valid ? std::string("\"") + text + "\"" : "null";
}

static std::wstring TrimmedName(const std::wstring& name) {
  const auto first = name.find_first_not_of(L" \t\r\n");
  if (first == std::wstring::npos) return L"";
  return name.substr(first, name.find_last_not_of(L" \t\r\n") - first + 1);
}

static HRESULT Enumerate(IPortableDeviceContent* content) {
  ComPtr<IPortableDeviceProperties> properties;
  HRESULT hr = content->Properties(&properties);
  if (FAILED(hr)) return hr;
  ComPtr<IPortableDeviceKeyCollection> keys;
  hr = CoCreateInstance(CLSID_PortableDeviceKeyCollection, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&keys));
  if (FAILED(hr)) return hr;
  keys->Add(WPD_OBJECT_NAME);
  keys->Add(WPD_OBJECT_ORIGINAL_FILE_NAME);
  keys->Add(WPD_OBJECT_CONTENT_TYPE);
  keys->Add(WPD_OBJECT_SIZE);
  keys->Add(WPD_OBJECT_DATE_MODIFIED);
  keys->Add(WPD_OBJECT_DATE_CREATED);
  keys->Add(WPD_OBJECT_DATE_AUTHORED);
  keys->Add(WPD_MEDIA_DURATION);
  keys->Add(WPD_OBJECT_PERSISTENT_UNIQUE_ID);
  keys->Add(WPD_OBJECT_FORMAT);
  keys->Add(WPD_OBJECT_ISHIDDEN);
  // `service` marks app-internal storage (dot-folders, Android/data). Those
  // folders are still scanned, but last, so user media arrives first.
  struct Folder {
    std::wstring id;
    std::string ancestors;
    unsigned chain = 0;
    bool android = false;
    bool service = false;
  };
  auto child_of = [](const Folder& parent, const std::wstring& id, const std::wstring& raw_name) {
    const std::wstring name = TrimmedName(raw_name);
    Folder child{id, "", parent.chain + 1, false, parent.service};
    child.android = parent.chain == 1 && _wcsicmp(name.c_str(), L"android") == 0;
    child.service = parent.service || (!name.empty() && name[0] == L'.') ||
        (parent.android && _wcsicmp(name.c_str(), L"data") == 0);
    return child;
  };
  unsigned int unavailable = 0, folders = 0, photos = 0, videos = 0;
  // Service folders the phone refuses to open (see the scan loop). Not errors.
  unsigned int skipped_service = 0;
  std::unordered_set<std::wstring> emitted;
  std::unordered_set<std::wstring> enumerated, classified;
  unsigned int references = 0, invalid_references = 0, containers = 0;
  unsigned int non_media = 0, unclassified = 0, metadata_unavailable = 0, hidden_media = 0;
  unsigned int excluded_sidecars = 0;
  bool disconnected = false;
  auto recoverable = [](HRESULT error) {
    return error == HRESULT_FROM_WIN32(ERROR_BUSY) ||
        error == HRESULT_FROM_WIN32(ERROR_RETRY) ||
        error == HRESULT_FROM_WIN32(ERROR_SEM_TIMEOUT) ||
        error == HRESULT_FROM_WIN32(ERROR_TIMEOUT) ||
        error == RPC_E_CALL_REJECTED || error == RPC_E_SERVERCALL_RETRYLATER ||
        error == static_cast<HRESULT>(0x80042009u) || error == E_FAIL;
  };
  auto state = [&](HRESULT error) {
    if (error == HRESULT_FROM_WIN32(ERROR_DEVICE_NOT_CONNECTED) ||
        error == HRESULT_FROM_WIN32(ERROR_NOT_READY) || error == RPC_E_DISCONNECTED) {
      disconnected = true;
    }
    return SUCCEEDED(error) ? EnumerationState::more :
        recoverable(error) ? EnumerationState::recoverable : EnumerationState::permanent;
  };
  auto backoff = [](unsigned attempt) { Sleep(100u << attempt); };
  auto progress = [&](const char* event) {
    std::cout << "{\"event\":\"" << event << "\",\"foldersVisited\":" << folders
              << ",\"photos\":" << photos << ",\"videos\":" << videos
              << ",\"errors\":" << unavailable
              << ",\"skippedServiceFolders\":" << skipped_service
              << ",\"diagnostics\":{\"objectReferences\":" << references
              << ",\"objectsEnumerated\":" << enumerated.size()
              << ",\"invalidReferences\":" << invalid_references
              << ",\"containers\":" << containers
              << ",\"excludedNonMedia\":" << non_media
              << ",\"excludedSidecars\":" << excluded_sidecars
              << ",\"unclassified\":" << unclassified
              << ",\"metadataUnavailable\":" << metadata_unavailable
              << ",\"unprocessed\":" << (enumerated.size() - classified.size())
              << ",\"hiddenMedia\":" << hidden_media << "}}\n" << std::flush;
  };
  auto report = [&](const std::wstring& id, HRESULT error, const char* operation,
                    const char* stage = nullptr, const std::string& path = "") {
    ++unavailable;
    std::cout << "{\"event\":\"scanError\",\"id\":" << Json(id)
              << ",\"operation\":\"" << operation << "\",\"code\":"
              << static_cast<unsigned long>(error);
    if (stage) std::cout << ",\"stage\":\"" << stage << "\",\"folders\":[" << path << "]";
    std::cout << "}\n" << std::flush;
  };
  progress("scanStarted");
  TraverseDeviceFolders(Folder{WPD_DEVICE_OBJECT_ID, ""}, [&](const Folder& folder, auto& pending) {
    const std::wstring& parent = folder.id;
    ++folders;
    ComPtr<IEnumPortableDeviceObjectIDs> objects;
    HRESULT folder_error = E_FAIL;
    const unsigned int errors_before = unavailable;
    const char* stage = "open";
    const bool complete = EnumerateFolder(
      [&]() {
        objects.Reset();
        stage = "open";
        if (disconnected) return EnumerationState::permanent;
        folder_error = content->EnumObjects(0, parent.c_str(), nullptr, &objects);
        if (SUCCEEDED(folder_error) && !objects) folder_error = E_UNEXPECTED;
        return state(folder_error);
      },
      [&]() {
        if (disconnected) return EnumerationBatch{{}, EnumerationState::permanent};
        PWSTR ids[64]{};
        DWORD fetched = 0;
        stage = "next";
        folder_error = objects->Next(64, ids, &fetched);
        EnumerationBatch batch;
        for (DWORD i = 0; i < 64; ++i) {
          if (i < fetched) {
            ++references;
            if (ids[i] && *ids[i]) {
              enumerated.insert(ids[i]);
              batch.ids.emplace_back(ids[i]);
            } else {
              ++invalid_references;
              batch.ids.emplace_back(L"");
            }
          }
          CoTaskMemFree(ids[i]);
        }
        batch.state = folder_error == S_FALSE ? EnumerationState::end : state(folder_error);
        return batch;
      },
      [&](const std::wstring& object_id) {
        if (disconnected) return false;
        if (!classified.insert(object_id).second) return true;
        LPCWSTR id = object_id.c_str();
        ComPtr<IPortableDeviceValues> values;
        HRESULT property_error = E_FAIL;
        for (unsigned attempt = 0; attempt < 3; ++attempt) {
          values.Reset();
          property_error = properties->GetValues(id, keys.Get(), &values);
          if (SUCCEEDED(property_error) || !recoverable(property_error)) break;
          if (attempt < 2) backoff(attempt);
        }
        if (FAILED(property_error) || !values) {
          ++metadata_unavailable;
          state(property_error);
          report(object_id, property_error, "properties");
          // Unknown metadata must not hide an entire storage/folder subtree.
          Folder retry{object_id, folder.ancestors, folder.chain, false, folder.service};
          pending.push_back(std::move(retry));
          return false;
        }
        GUID type = GUID_NULL;
        values->GetGuidValue(WPD_OBJECT_CONTENT_TYPE, &type);
        GUID format = GUID_NULL;
        values->GetGuidValue(WPD_OBJECT_FORMAT, &format);
        PWSTR raw_name = nullptr;
        if (FAILED(values->GetStringValue(WPD_OBJECT_ORIGINAL_FILE_NAME, &raw_name)) || !raw_name || !*raw_name) {
          CoTaskMemFree(raw_name);
          raw_name = nullptr;
          values->GetStringValue(WPD_OBJECT_NAME, &raw_name);
        }
        std::wstring name = raw_name ? raw_name : L"";
        CoTaskMemFree(raw_name);
        const auto kind = ClassifyMediaObject(type, name, format);
        if (kind == MediaObjectKind::container) {
          ++containers;
          const std::string part = "{\"id\":" + Json(id) + ",\"name\":" + Json(name.empty() ? L"Unnamed folder" : name) + "}";
          Folder next = child_of(folder, object_id, name);
          next.ancestors = folder.ancestors.empty() ? part : folder.ancestors + "," + part;
          pending.push_back(std::move(next));
        } else if (kind == MediaObjectKind::photo || kind == MediaObjectKind::video) {
          if (!emitted.insert(object_id).second) return true;
          if (name.empty()) name = L"Unnamed media";
          ULONGLONG size = 0, duration = 0;
          const HRESULT size_hr = values->GetUnsignedLargeIntegerValue(WPD_OBJECT_SIZE, &size);
          const HRESULT duration_hr = values->GetUnsignedLargeIntegerValue(WPD_MEDIA_DURATION, &duration);
          const bool video = kind == MediaObjectKind::video;
          BOOL hidden = FALSE;
          if (SUCCEEDED(values->GetBoolValue(WPD_OBJECT_ISHIDDEN, &hidden)) && hidden) ++hidden_media;
          PWSTR persistent_id = nullptr;
          values->GetStringValue(WPD_OBJECT_PERSISTENT_UNIQUE_ID, &persistent_id);
          if (video) ++videos; else ++photos;
          std::cout << "{\"id\":" << Json(id) << ",\"name\":" << Json(name)
                    << ",\"size\":" << (SUCCEEDED(size_hr) ? std::to_string(size) : "null")
                    << ",\"persistentId\":" << (persistent_id ? Json(persistent_id) : "null")
                    << ",\"authored\":" << DateJson(values.Get(), WPD_OBJECT_DATE_AUTHORED)
                    << ",\"created\":" << DateJson(values.Get(), WPD_OBJECT_DATE_CREATED)
                    << ",\"modified\":" << DateJson(values.Get(), WPD_OBJECT_DATE_MODIFIED)
                    << ",\"folders\":[" << folder.ancestors << "]"
                    << ",\"durationMs\":" << (SUCCEEDED(duration_hr) && duration > 0 && duration <= 9223372036854ULL ? std::to_string(duration) : "null")
                    << ",\"video\":" << (video ? "true" : "false") << "}\n";
          CoTaskMemFree(persistent_id);
        } else if (kind == MediaObjectKind::unclassified) {
          ++unclassified;
          report(object_id, E_NOTIMPL, "classification");
          const std::string part = "{\"id\":" + Json(id) + ",\"name\":" + Json(name.empty() ? L"Unnamed folder" : name) + "}";
          Folder next = child_of(folder, object_id, name);
          next.ancestors = folder.ancestors.empty() ? part : folder.ancestors + "," + part;
          pending.push_back(std::move(next));
        } else {
          ++non_media;
          if (name.size() >= 4 && _wcsicmp(name.c_str() + name.size() - 4, L".aae") == 0) ++excluded_sidecars;
        }
        return true;
      }, backoff);
    // A metadata error was already reported for its exact object. Do not
    // misreport that as an additional failed folder/driver HRESULT.
    // Measured on an Android phone: EnumObjects on app-private folders under
    // Android/data fails with 0x80042009 on every scan, and `adb shell` gets
    // "Permission denied" on the same paths. Those folders are service storage
    // the gallery hides, so they are counted separately instead of failing the
    // scan. The same error anywhere else still marks the scan incomplete.
    const bool protected_service_folder = !complete && folder.service &&
        unavailable == errors_before && std::strcmp(stage, "open") == 0 &&
        folder_error == static_cast<HRESULT>(0x80042009u);
    if (protected_service_folder) {
      ++skipped_service;
      std::cout << "{\"event\":\"scanSkipped\",\"id\":" << Json(parent)
                << ",\"code\":" << static_cast<unsigned long>(folder_error)
                << ",\"stage\":\"open\",\"folders\":[" << folder.ancestors << "]}\n" << std::flush;
    } else if (!complete && (FAILED(folder_error) || unavailable == errors_before)) {
      report(parent, FAILED(folder_error) ? folder_error : HRESULT_FROM_WIN32(ERROR_INVALID_DATA), "enumeration", stage, folder.ancestors);
    }
    progress("scanProgress");
  }, [&]() { return !disconnected; }, [](const Folder& folder) { return folder.service; });
  progress(unavailable || disconnected ? "scanIncomplete" : "scanCompleted");
  if (unavailable || disconnected) {
    std::fprintf(stderr, "%u device folders or files became unavailable while scanning. Reload to retry them.\n", unavailable);
    return S_FALSE;
  }
  return S_OK;
}

static HRESULT MakeThumbnail(IStream* source, ComPtr<IStream>& result) {
  ComPtr<IWICImagingFactory> factory;
  HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory));
  if (FAILED(hr)) return hr;
  ComPtr<IWICBitmapDecoder> decoder;
  hr = factory->CreateDecoderFromStream(source, nullptr, WICDecodeMetadataCacheOnDemand, &decoder);
  if (FAILED(hr)) return hr;
  ComPtr<IWICBitmapFrameDecode> frame;
  hr = decoder->GetFrame(0, &frame);
  if (FAILED(hr)) return hr;
  UINT width = 0, height = 0;
  hr = frame->GetSize(&width, &height);
  if (FAILED(hr) || !width || !height) return E_FAIL;
  const double scale = std::min(1.0, 256.0 / std::max(width, height));
  width = std::max<UINT>(1, static_cast<UINT>(width * scale));
  height = std::max<UINT>(1, static_cast<UINT>(height * scale));
  ComPtr<IWICBitmapScaler> scaler;
  hr = factory->CreateBitmapScaler(&scaler);
  if (FAILED(hr)) return hr;
  hr = scaler->Initialize(frame.Get(), width, height, WICBitmapInterpolationModeFant);
  if (FAILED(hr)) return hr;
  hr = CreateStreamOnHGlobal(nullptr, TRUE, &result);
  if (FAILED(hr)) return hr;
  ComPtr<IWICBitmapEncoder> encoder;
  hr = factory->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &encoder);
  if (FAILED(hr)) return hr;
  hr = encoder->Initialize(result.Get(), WICBitmapEncoderNoCache);
  if (FAILED(hr)) return hr;
  ComPtr<IWICBitmapFrameEncode> output;
  hr = encoder->CreateNewFrame(&output, nullptr);
  if (FAILED(hr)) return hr;
  hr = output->Initialize(nullptr);
  if (FAILED(hr)) return hr;
  hr = output->SetSize(width, height);
  if (FAILED(hr)) return hr;
  WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
  hr = output->SetPixelFormat(&format);
  if (FAILED(hr)) return hr;
  ComPtr<IWICFormatConverter> converter;
  hr = factory->CreateFormatConverter(&converter);
  if (FAILED(hr)) return hr;
  hr = converter->Initialize(scaler.Get(), format, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom);
  if (FAILED(hr)) return hr;
  hr = output->WriteSource(converter.Get(), nullptr);
  if (FAILED(hr)) return hr;
  hr = output->Commit();
  if (FAILED(hr)) return hr;
  hr = encoder->Commit();
  if (FAILED(hr)) return hr;
  LARGE_INTEGER start{};
  return result->Seek(start, STREAM_SEEK_SET, nullptr);
}

#include "video_thumbnail.h"

static HRESULT BufferedVideoThumbnail(IPortableDeviceContent* content, IPortableDeviceResources* resources,
    LPCWSTR id, ComPtr<IStream>& result) {
  // Non-seekable WPD streams require staging, but thumbnail work must not
  // silently transfer arbitrarily large recordings from the device.
  constexpr ULONGLONG kMaxStagedVideoBytes = 64ULL * 1024 * 1024;
  ComPtr<IPortableDeviceProperties> props;
  HRESULT hr = content->Properties(&props);
  ComPtr<IPortableDeviceKeyCollection> keys;
  if (SUCCEEDED(hr)) hr = CoCreateInstance(CLSID_PortableDeviceKeyCollection, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&keys));
  if (SUCCEEDED(hr)) hr = keys->Add(WPD_OBJECT_SIZE);
  ComPtr<IPortableDeviceValues> values;
  if (SUCCEEDED(hr)) hr = props->GetValues(id, keys.Get(), &values);
  ULONGLONG size = 0;
  if (SUCCEEDED(hr)) hr = values->GetUnsignedLargeIntegerValue(WPD_OBJECT_SIZE, &size);
  if (FAILED(hr) || size == 0 || size > kMaxStagedVideoBytes) return HRESULT_FROM_WIN32(ERROR_FILE_TOO_LARGE);
  wchar_t tempPath[MAX_PATH];
  if (!GetTempPathW(MAX_PATH, tempPath)) return HRESULT_FROM_WIN32(GetLastError());
  GUID unique{};
  hr = CoCreateGuid(&unique);
  if (FAILED(hr)) return hr;
  wchar_t guid[40];
  if (!StringFromGUID2(unique, guid, ARRAYSIZE(guid))) return E_FAIL;
  const std::wstring path = std::wstring(tempPath) + L"elio-video-" + guid + L".tmp";
  HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE | DELETE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
      nullptr, CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr);
  if (file == INVALID_HANDLE_VALUE) return HRESULT_FROM_WIN32(GetLastError());
  {
    ComPtr<IStream> input;
    DWORD optimal = 0;
    hr = resources->GetStream(id, WPD_RESOURCE_DEFAULT, STGM_READ, &optimal, &input);
    std::vector<BYTE> buffer(64 * 1024);
    ULONGLONG total = 0;
    while (SUCCEEDED(hr)) {
      ULONG read = 0;
      hr = input->Read(buffer.data(), static_cast<ULONG>(buffer.size()), &read);
      if (FAILED(hr) || !read) break;
      total += read;
      if (total > size || total > kMaxStagedVideoBytes) { hr = HRESULT_FROM_WIN32(ERROR_FILE_TOO_LARGE); break; }
      DWORD written = 0;
      if (!WriteFile(file, buffer.data(), read, &written, nullptr) || written != read) { hr = HRESULT_FROM_WIN32(GetLastError()); break; }
    }
    if (SUCCEEDED(hr) && total != size) hr = E_FAIL;
    if (SUCCEEDED(hr) && !FlushFileBuffers(file)) hr = HRESULT_FROM_WIN32(GetLastError());
    ComPtr<IStream> buffered;
    if (SUCCEEDED(hr)) hr = SHCreateStreamOnFileEx(path.c_str(), STGM_READ | STGM_SHARE_DENY_NONE, FILE_ATTRIBUTE_NORMAL, FALSE, nullptr, &buffered);
    if (SUCCEEDED(hr)) hr = VideoThumbnail(buffered.Get(), result);
  }
  CloseHandle(file); // FILE_FLAG_DELETE_ON_CLOSE also removes the file on process termination.
  return hr;
}

static int ReadResource(IPortableDeviceContent* content, LPCWSTR id, bool thumbnail, bool image) {
  ComPtr<IPortableDeviceResources> resources;
  HRESULT hr = content->Transfer(&resources);
  if (FAILED(hr)) return Failure("Could not access device media", hr);
  ComPtr<IStream> stream;
  DWORD optimal = 0;
  hr = resources->GetStream(id, thumbnail ? WPD_RESOURCE_THUMBNAIL : WPD_RESOURCE_DEFAULT, STGM_READ, &optimal, &stream);
  if (FAILED(hr) && thumbnail && image) {
    ComPtr<IStream> original;
    hr = resources->GetStream(id, WPD_RESOURCE_DEFAULT, STGM_READ, &optimal, &original);
    if (SUCCEEDED(hr)) hr = MakeThumbnail(original.Get(), stream);
  }
  if (FAILED(hr) && thumbnail && !image) {
    ComPtr<IStream> original;
    hr = resources->GetStream(id, WPD_RESOURCE_DEFAULT, STGM_READ, &optimal, &original);
    if (SUCCEEDED(hr)) {
      hr = VideoThumbnail(original.Get(), stream);
      if (hr == E_NOTIMPL || hr == STG_E_INVALIDFUNCTION) {
        stream.Reset();
        original.Reset();
        hr = BufferedVideoThumbnail(content, resources.Get(), id, stream);
      }
      if (FAILED(hr) && hr != HRESULT_FROM_WIN32(ERROR_DEVICE_NOT_CONNECTED) && hr != E_ACCESSDENIED) {
        std::fprintf(stderr, "Video preview unavailable (0x%08lX).\n", static_cast<unsigned long>(hr));
        return 3;
      }
    }
  }
  if (FAILED(hr)) {
    if (thumbnail && (hr == E_NOTIMPL || hr == HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED) ||
        hr == HRESULT_FROM_WIN32(ERROR_NOT_FOUND) || hr == HRESULT_FROM_WIN32(ERROR_RESOURCE_NOT_AVAILABLE) ||
        hr == WINCODEC_ERR_COMPONENTNOTFOUND ||
        hr == WINCODEC_ERR_UNKNOWNIMAGEFORMAT || hr == WINCODEC_ERR_UNSUPPORTEDOPERATION ||
        hr == WINCODEC_ERR_UNSUPPORTEDPIXELFORMAT || hr == WINCODEC_ERR_BADIMAGE)) {
      std::fprintf(stderr, "Thumbnail unavailable.\n");
      return 3;
    }
    return Failure(thumbnail ? "Could not load thumbnail" : "Could not open the file from the phone", hr);
  }
  _setmode(_fileno(stdout), _O_BINARY);
  std::vector<unsigned char> buffer(std::max<DWORD>(4096, std::min<DWORD>(optimal, 256 * 1024)));
  size_t total = 0;
  for (;;) {
    if (ResourceCancellationRequested(GetStdHandle(STD_INPUT_HANDLE))) {
      const int cancelled = FinishCancelledResource([&]() { return DrainCancelledResource([&](char* bytes, size_t length) -> long {
        ULONG received = 0;
        const HRESULT result = stream->Read(bytes, static_cast<ULONG>(length), &received);
        return FAILED(result) ? -1 : static_cast<long>(received);
      }); }, [&]() { resources->Cancel(); }, [&]() { stream.Reset(); resources.Reset(); });
      std::fprintf(stderr, "USB read cancelled; cleanup %s.\n", cancelled == kReadCancelledClean ? "complete" : "aborted");
      return cancelled;
    }
    ULONG read = 0;
    hr = stream->Read(buffer.data(), static_cast<ULONG>(buffer.size()), &read);
    if (FAILED(hr)) return Failure("Device disconnected while reading", hr);
    if (!read) break;
    total += read;
    if (thumbnail && total > 1024 * 1024) return Failure("Thumbnail too large", E_FAIL);
    if (std::fwrite(buffer.data(), 1, read, stdout) != read) return Failure("Could not deliver media data", E_FAIL);
  }
  return 0;
}

// Registration/association diagnostics only. Neither proves that a particular
// HEIC variant can be decoded or displayed, and this never opens a user file.
static int ImageSupport() {
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICBitmapDecoder> decoder;
  HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory));
  if (SUCCEEDED(hr)) hr = factory->CreateDecoder(GUID_ContainerFormatHeif, nullptr, &decoder);
  bool association = false;
  for (const ASSOCSTR type : {ASSOCSTR_EXECUTABLE, ASSOCSTR_FRIENDLYAPPNAME}) {
    DWORD length = 0;
    const HRESULT query = AssocQueryStringW(ASSOCF_NONE, type, L".heic", nullptr, nullptr, &length);
    if (SUCCEEDED(query) && length > 1) association = true;
  }
  std::cout << "{\"heifWicDecoderRegistered\":" << (SUCCEEDED(hr) ? "true" : "false")
            << ",\"heifWicDecoderCode\":" << static_cast<unsigned long>(hr)
            << ",\"heicAssociationReported\":" << (association ? "true" : "false") << "}\n";
  return 0;
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  int argc = 0;
  wchar_t** argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (!argv) return Failure("Could not parse device request", HRESULT_FROM_WIN32(GetLastError()));
  const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(init)) {
    LocalFree(argv);
    return Failure("Could not initialize Windows Portable Devices", init);
  }
  int result = 1;
  if (argc == 2 && std::wstring(argv[1]) == L"devices") {
    result = Devices();
  } else if (argc == 2 && std::wstring(argv[1]) == L"image-support") {
    result = ImageSupport();
  } else if (argc == 3 && std::wstring(argv[1]) == L"capabilities") {
    ComPtr<IPortableDevice> device;
    ComPtr<IPortableDeviceContent> content;
    HRESULT hr = OpenDevice(argv[2], device, content);
    if (FAILED(hr)) result = Failure("Could not open the phone", hr);
    else result = Capabilities(device.Get());
    content.Reset();
    if (device) device->Close();
  } else if (argc == 5 && (std::wstring(argv[1]) == L"png-metadata" || std::wstring(argv[1]) == L"inspect")) {
    ComPtr<IPortableDevice> device;
    ComPtr<IPortableDeviceContent> content;
    const auto hr = OpenDevice(argv[2], device, content);
    result = FAILED(hr) ? Failure("Could not inspect image metadata", hr) :
        std::wstring(argv[1]) == L"inspect" ? InspectObject(content.Get(), argv[3], argv[4]) : PngMetadata(content.Get(), argv[3], argv[4]);
    content.Reset();
    if (device) device->Close();
  } else if ((argc == 3 && std::wstring(argv[1]) == L"media") ||
             ((argc == 4 || argc == 5) && std::wstring(argv[1]) == L"read") ||
             ((argc == 5 || argc == 6) && std::wstring(argv[1]) == L"thumbnail")) {
    ComPtr<IPortableDevice> device;
    ComPtr<IPortableDeviceContent> content;
    HRESULT hr = OpenDevice(argv[2], device, content);
    if (FAILED(hr)) result = Failure("Could not open the phone", hr);
    else if (std::wstring(argv[1]) == L"media") {
      hr = Enumerate(content.Get());
      result = FAILED(hr) ? Failure("Could not enumerate the phone", hr) : (hr == S_FALSE ? 2 : 0);
    } else {
      const bool thumbnail = std::wstring(argv[1]) == L"thumbnail";
      const bool has_puid = thumbnail ? argc == 6 : argc == 5;
      std::wstring resolved;
      if (has_puid) {
        hr = ResolvePersistentObject(content.Get(), argv[thumbnail ? 5 : 4], resolved);
        if (SUCCEEDED(hr)) hr = VerifyPersistentObject(content.Get(), resolved.c_str(), argv[thumbnail ? 5 : 4]);
      }
      result = FAILED(hr) ? Failure("Source identity could not be revalidated", hr) :
          ReadResource(content.Get(), has_puid ? resolved.c_str() : argv[3], thumbnail, thumbnail && std::wstring(argv[4]) == L"image");
    }
    content.Reset();
    if (device) device->Close();
  } else std::fprintf(stderr, "Invalid command.\n");
  CoUninitialize();
  LocalFree(argv);
  return result;
}
