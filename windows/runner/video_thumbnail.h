// Media Foundation can seek on the WPD stream, but some drivers cannot seek.
// Count all bytes read, including rereads after seeks, to bound USB traffic.
class LimitedReadStream final : public IStream {
 public:
  explicit LimitedReadStream(IStream* input) : input_(input) {}
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** out) override {
    if (!out) return E_POINTER;
    *out = nullptr;
    if (iid == IID_IUnknown || iid == IID_ISequentialStream || iid == IID_IStream) {
      *out = static_cast<IStream*>(this); AddRef(); return S_OK;
    }
    return E_NOINTERFACE;
  }
  ULONG STDMETHODCALLTYPE AddRef() override { return ++refs_; }
  ULONG STDMETHODCALLTYPE Release() override { const ULONG n = --refs_; if (!n) delete this; return n; }
  HRESULT STDMETHODCALLTYPE Read(void* data, ULONG amount, ULONG* read) override {
    const std::lock_guard<std::mutex> guard(mutex_);
    if (read) *read = 0;
    if (amount > 16 * 1024 * 1024 - used_) return HRESULT_FROM_WIN32(ERROR_FILE_TOO_LARGE);
    ULONG count = 0;
    HRESULT hr = input_->Read(data, amount, &count);
    used_ += count;
    if (read) *read = count;
    return hr;
  }
  HRESULT STDMETHODCALLTYPE Write(const void*, ULONG, ULONG*) override { return STG_E_ACCESSDENIED; }
  HRESULT STDMETHODCALLTYPE Seek(LARGE_INTEGER offset, DWORD origin, ULARGE_INTEGER* position) override { const std::lock_guard<std::mutex> guard(mutex_); return input_->Seek(offset, origin, position); }
  HRESULT STDMETHODCALLTYPE SetSize(ULARGE_INTEGER) override { return STG_E_ACCESSDENIED; }
  HRESULT STDMETHODCALLTYPE CopyTo(IStream*, ULARGE_INTEGER, ULARGE_INTEGER*, ULARGE_INTEGER*) override { return E_NOTIMPL; }
  HRESULT STDMETHODCALLTYPE Commit(DWORD) override { return STG_E_ACCESSDENIED; }
  HRESULT STDMETHODCALLTYPE Revert() override { return STG_E_REVERTED; }
  HRESULT STDMETHODCALLTYPE LockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override { return STG_E_INVALIDFUNCTION; }
  HRESULT STDMETHODCALLTYPE UnlockRegion(ULARGE_INTEGER, ULARGE_INTEGER, DWORD) override { return STG_E_INVALIDFUNCTION; }
  HRESULT STDMETHODCALLTYPE Stat(STATSTG* stat, DWORD flags) override { return input_->Stat(stat, flags); }
  HRESULT STDMETHODCALLTYPE Clone(IStream**) override { return E_NOTIMPL; }
 private:
  std::atomic<ULONG> refs_{1};
  ComPtr<IStream> input_;
  ULONG used_ = 0;
  std::mutex mutex_;
};

static HRESULT VideoThumbnail(IStream* input, ComPtr<IStream>& output) {
  const DWORD videoStream = static_cast<DWORD>(MF_SOURCE_READER_FIRST_VIDEO_STREAM);
  HRESULT hr = MFStartup(MF_VERSION, MFSTARTUP_LITE);
  if (FAILED(hr)) return hr;
  {
    ComPtr<IStream> limited;
    limited.Attach(new LimitedReadStream(input));
    ComPtr<IMFByteStream> bytes;
    hr = MFCreateMFByteStreamOnStreamEx(limited.Get(), &bytes);
    ComPtr<IMFAttributes> attributes;
    if (SUCCEEDED(hr)) hr = MFCreateAttributes(&attributes, 1);
    if (SUCCEEDED(hr)) hr = attributes->SetUINT32(MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING, TRUE);
    ComPtr<IMFSourceReader> reader;
    if (SUCCEEDED(hr)) hr = MFCreateSourceReaderFromByteStream(bytes.Get(), attributes.Get(), &reader);
    ComPtr<IMFMediaType> type;
    if (SUCCEEDED(hr)) hr = MFCreateMediaType(&type);
    if (SUCCEEDED(hr)) hr = type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    if (SUCCEEDED(hr)) hr = type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_RGB32);
    if (SUCCEEDED(hr)) hr = reader->SetCurrentMediaType(videoStream, nullptr, type.Get());
    if (SUCCEEDED(hr)) {
      PROPVARIANT position;
      PropVariantInit(&position);
      position.vt = VT_I8;
      position.hVal.QuadPart = 10000000; // One second, when seeking is supported.
      reader->SetCurrentPosition(GUID_NULL, position);
      PropVariantClear(&position);
      hr = reader->GetCurrentMediaType(videoStream, &type);
    }
    GUID subtype = GUID_NULL;
    if (SUCCEEDED(hr)) hr = type->GetGUID(MF_MT_SUBTYPE, &subtype);
    if (SUCCEEDED(hr) && subtype != MFVideoFormat_RGB32) hr = MF_E_INVALIDMEDIATYPE;
    UINT32 width = 0, height = 0;
    if (SUCCEEDED(hr)) hr = MFGetAttributeSize(type.Get(), MF_MT_FRAME_SIZE, &width, &height);
    if (SUCCEEDED(hr) && (!width || !height || static_cast<UINT64>(width) * height > 20000000ULL)) hr = E_FAIL;
    ComPtr<IMFSample> sample;
    DWORD readFlags = 0;
    for (int i = 0; SUCCEEDED(hr) && i < 60 && !sample; ++i) {
      DWORD flags = 0;
      hr = reader->ReadSample(videoStream, 0, nullptr, &flags, nullptr, &sample);
      readFlags |= flags;
      if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
    }
    if (SUCCEEDED(hr) && !sample) hr = E_FAIL;
    // Decoders often pad the coded size to the macroblock grid (1364 -> 1376)
    // after the first sample. Layout and stride must come from the new type,
    // otherwise rows are read at the wrong pitch and the frame is sheared.
    const bool typeChanged = (readFlags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED) != 0;
    if (SUCCEEDED(hr) && typeChanged) {
      ComPtr<IMFMediaType> current;
      hr = reader->GetCurrentMediaType(videoStream, &current);
      if (SUCCEEDED(hr)) hr = MFGetAttributeSize(current.Get(), MF_MT_FRAME_SIZE, &width, &height);
      if (SUCCEEDED(hr) && (!width || !height || static_cast<UINT64>(width) * height > 20000000ULL)) hr = E_FAIL;
      if (SUCCEEDED(hr)) type = current;
    }
    ComPtr<IMFMediaBuffer> buffer;
    if (SUCCEEDED(hr)) hr = sample->ConvertToContiguousBuffer(&buffer);
    BYTE* pixels = nullptr;
    BYTE* allocation = nullptr;
    DWORD length = 0;
    LONG pitch = 0;
    ComPtr<IMF2DBuffer2> buffer2d;
    bool locked2d = false, locked = false;
    if (SUCCEEDED(hr) && SUCCEEDED(buffer.As(&buffer2d))) {
      hr = buffer2d->Lock2DSize(MF2DBuffer_LockFlags_Read, &pixels, &pitch,
                                &allocation, &length);
      locked2d = SUCCEEDED(hr);
    } else if (SUCCEEDED(hr)) {
      hr = buffer->Lock(&allocation, nullptr, &length);
      locked = SUCCEEDED(hr);
      UINT32 rawStride = 0;
      if (SUCCEEDED(hr)) {
        if (SUCCEEDED(type->GetUINT32(MF_MT_DEFAULT_STRIDE, &rawStride))) {
          pitch = static_cast<LONG>(rawStride);
        } else {
          hr = MFGetStrideForBitmapInfoHeader(MFVideoFormat_RGB32.Data1, width, &pitch);
        }
      }
      if (SUCCEEDED(hr)) {
        const UINT64 offset = pitch < 0 ? static_cast<UINT64>(-static_cast<INT64>(pitch)) * (height - 1) : 0;
        if (offset >= length) hr = E_FAIL;
        else pixels = allocation + static_cast<size_t>(offset);
      }
    }
    if (SUCCEEDED(hr) && typeChanged) {
      UINT32 rawStride = 0;
      if (SUCCEEDED(type->GetUINT32(MF_MT_DEFAULT_STRIDE, &rawStride)) &&
          static_cast<LONG>(rawStride) != 0) {
        pitch = static_cast<LONG>(rawStride);
      }
    }
    std::vector<BYTE> packed;
    if (SUCCEEDED(hr)) {
      const auto base = reinterpret_cast<uintptr_t>(allocation);
      const auto first = reinterpret_cast<uintptr_t>(pixels);
      if (!allocation || !pixels || first < base || first - base > length ||
          !CopyVideoFrameRows(subtype == MFVideoFormat_RGB32, allocation, length,
                              first - base, pitch, width, height, packed)) {
        hr = E_FAIL;
      }
    }
    if (locked2d) buffer2d->Unlock2D();
    if (locked) buffer->Unlock();
    ComPtr<IWICImagingFactory> factory;
    if (SUCCEEDED(hr)) hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory));
    ComPtr<IWICBitmap> bitmap;
    if (SUCCEEDED(hr)) hr = factory->CreateBitmapFromMemory(width, height, GUID_WICPixelFormat32bppBGR, width * 4, static_cast<UINT>(packed.size()), packed.data(), &bitmap);
    // Show only the display aperture (drops codec padding) and apply the
    // rotation recorded in the file, as a player would.
    ComPtr<IWICBitmapSource> source = bitmap;
    UINT srcWidth = width, srcHeight = height;
    MFVideoArea area{};
    if (SUCCEEDED(hr) && SUCCEEDED(type->GetBlob(MF_MT_MINIMUM_DISPLAY_APERTURE, reinterpret_cast<UINT8*>(&area), sizeof(area), nullptr))) {
      const UINT x = static_cast<UINT>(std::max<LONG>(0, area.OffsetX.value));
      const UINT y = static_cast<UINT>(std::max<LONG>(0, area.OffsetY.value));
      const UINT w = static_cast<UINT>(std::max<LONG>(0, area.Area.cx));
      const UINT h = static_cast<UINT>(std::max<LONG>(0, area.Area.cy));
      if (w && h && x + w <= width && y + h <= height && (w != width || h != height)) {
        ComPtr<IWICBitmap> clipped;
        if (SUCCEEDED(factory->CreateBitmapFromSourceRect(bitmap.Get(), x, y, w, h, &clipped))) {
          source = clipped;
          srcWidth = w;
          srcHeight = h;
        }
      }
    }
    UINT32 rotation = 0;
    if (SUCCEEDED(hr)) type->GetUINT32(MF_MT_VIDEO_ROTATION, &rotation);
    if (SUCCEEDED(hr) && (rotation == 90 || rotation == 180 || rotation == 270)) {
      ComPtr<IWICBitmapFlipRotator> rotator;
      hr = factory->CreateBitmapFlipRotator(&rotator);
      if (SUCCEEDED(hr)) {
        hr = rotator->Initialize(source.Get(), rotation == 90 ? WICBitmapTransformRotate90 : rotation == 180 ? WICBitmapTransformRotate180 : WICBitmapTransformRotate270);
      }
      if (SUCCEEDED(hr)) {
        source = rotator;
        if (rotation != 180) std::swap(srcWidth, srcHeight);
      }
    }
    ComPtr<IWICBitmapScaler> scaler;
    if (SUCCEEDED(hr)) hr = factory->CreateBitmapScaler(&scaler);
    const double scale = srcWidth && srcHeight ? std::min(1.0, 256.0 / std::max(srcWidth, srcHeight)) : 1.0;
    const UINT outWidth = std::max<UINT>(1, static_cast<UINT>(srcWidth * scale));
    const UINT outHeight = std::max<UINT>(1, static_cast<UINT>(srcHeight * scale));
    if (SUCCEEDED(hr)) hr = scaler->Initialize(source.Get(), outWidth, outHeight, WICBitmapInterpolationModeFant);
    if (SUCCEEDED(hr)) hr = CreateStreamOnHGlobal(nullptr, TRUE, &output);
    ComPtr<IWICBitmapEncoder> encoder;
    if (SUCCEEDED(hr)) hr = factory->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &encoder);
    if (SUCCEEDED(hr)) hr = encoder->Initialize(output.Get(), WICBitmapEncoderNoCache);
    ComPtr<IWICBitmapFrameEncode> frame;
    if (SUCCEEDED(hr)) hr = encoder->CreateNewFrame(&frame, nullptr);
    if (SUCCEEDED(hr)) hr = frame->Initialize(nullptr);
    if (SUCCEEDED(hr)) hr = frame->SetSize(outWidth, outHeight);
    WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
    if (SUCCEEDED(hr)) hr = frame->SetPixelFormat(&format);
    ComPtr<IWICFormatConverter> converter;
    if (SUCCEEDED(hr)) hr = factory->CreateFormatConverter(&converter);
    if (SUCCEEDED(hr)) hr = converter->Initialize(scaler.Get(), format, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom);
    if (SUCCEEDED(hr)) hr = frame->WriteSource(converter.Get(), nullptr);
    if (SUCCEEDED(hr)) hr = frame->Commit();
    if (SUCCEEDED(hr)) hr = encoder->Commit();
    LARGE_INTEGER start{};
    if (SUCCEEDED(hr)) hr = output->Seek(start, STREAM_SEEK_SET, nullptr);
  }
  MFShutdown();
  return hr;
}
