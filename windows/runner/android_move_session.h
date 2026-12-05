#pragma once

#include <cstdint>
#include <string>

// Native issue-boundary policy. The WPD backend is deliberately not exposed:
// WPD Delete has no conditional identity argument, so it cannot implement the
// required atomic delete for a real device without separate validation.
namespace android_move {

enum class Kind { photo, video, other };
enum class Capability { supported, unsupported, unknown };
enum class Absence { absent, present, unknown };
enum class Result { blocked, unsafe_identity, cancelled, disconnected,
                    rejected, uncertain, deleted, unverified };

struct Object {
  std::wstring device_id, stable_device_id, session_id, object_id, persistent_id;
  std::wstring name, modified;
  std::uint64_t size = 0;
  Kind kind = Kind::other;
  Capability permission = Capability::unknown;
};

inline bool SameObject(const Object& a, const Object& b) {
  return a.device_id == b.device_id &&
      a.stable_device_id == b.stable_device_id &&
      a.session_id == b.session_id &&
      a.object_id == b.object_id &&
      a.persistent_id == b.persistent_id && a.name == b.name &&
      a.modified == b.modified && a.size == b.size && a.kind == b.kind &&
      a.permission == b.permission;
}

// A backend must provide a conditional, single-object, non-recursive delete.
// A plain WPD Delete(object ID) cannot satisfy this interface by itself.
class Backend {
 public:
  virtual ~Backend() = default;
  virtual bool Connected(const Object& expected) = 0;
  virtual Capability DeviceCapability() = 0;
  virtual Capability AtomicExactDeleteCapability() = 0;
  virtual bool Observe(const Object& expected, Object& current,
                       bool& unique_mapping) = 0;
  virtual bool Cancelled() = 0;
  virtual Result DeleteOneConditionally(const Object& expected) = 0;
  virtual Absence VerifyAbsent(const Object& expected) = 0;
};

inline Result DeleteExact(Backend& backend, const Object& expected,
                          bool selected, bool confirmed) {
  if (!selected || !confirmed || expected.device_id.empty() ||
      expected.stable_device_id.empty() || expected.session_id.empty() ||
      expected.object_id.empty() || expected.persistent_id.empty() ||
      expected.name.empty() || expected.kind == Kind::other ||
      expected.permission != Capability::supported) return Result::blocked;
  if (backend.Cancelled()) return Result::cancelled;
  if (!backend.Connected(expected)) return Result::disconnected;
  if (backend.DeviceCapability() != Capability::supported ||
      backend.AtomicExactDeleteCapability() != Capability::supported) {
    return Result::unsafe_identity;
  }
  Object current;
  bool unique_mapping = false;
  if (!backend.Observe(expected, current, unique_mapping) ||
      !unique_mapping || !SameObject(expected, current)) {
    return Result::unsafe_identity;
  }
  if (backend.Cancelled()) return Result::cancelled;
  if (!backend.Connected(expected)) return Result::disconnected;
  // The backend must make this recheck and the one-object deletion atomic.
  // Once issued, cancellation cannot turn an uncertain result into success.
  const auto issued = backend.DeleteOneConditionally(expected);
  if (issued == Result::rejected) return Result::rejected;
  if (issued != Result::deleted) return Result::uncertain;
  if (!backend.Connected(expected)) return Result::unverified;
  return backend.VerifyAbsent(expected) == Absence::absent
      ? Result::deleted : Result::unverified;
}

}  // namespace android_move
