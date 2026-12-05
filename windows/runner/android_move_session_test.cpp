#include "android_move_session.h"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <iostream>

using namespace android_move;

struct SyntheticBackend final : Backend {
  Object object;
  Capability device = Capability::supported;
  Capability atomic = Capability::supported;
  Result deletion = Result::deleted;
  Absence absence = Absence::absent;
  bool connected = true, cancelled = false, unique = true, readable = true;
  int deletes = 0, absence_checks = 0;

  bool Connected(const Object&) override { return connected; }
  Capability DeviceCapability() override { return device; }
  Capability AtomicExactDeleteCapability() override { return atomic; }
  bool Observe(const Object&, Object& current, bool& unique_mapping) override {
    current = object;
    unique_mapping = unique;
    return readable;
  }
  bool Cancelled() override { return cancelled; }
  Result DeleteOneConditionally(const Object& expected) override {
    assert(SameObject(expected, object));
    ++deletes;
    return deletion;
  }
  Absence VerifyAbsent(const Object&) override {
    ++absence_checks;
    return absence;
  }
};

int main() {
  const Object expected{L"android", L"serial", L"session", L"object",
      L"puid", L"photo.jpg", L"date", 3, Kind::photo,
      Capability::supported};
  SyntheticBackend backend;
  backend.object = expected;
  assert(DeleteExact(backend, expected, true, true) == Result::deleted);
  assert(backend.deletes == 1 && backend.absence_checks == 1);

  auto blocked = [&](bool selected = true, bool confirmed = true) {
    backend.deletes = 0;
    const auto result = DeleteExact(backend, expected, selected, confirmed);
    assert(result != Result::deleted);
    assert(backend.deletes == 0);
  };
  blocked(false, true);
  blocked(true, false);
  backend.device = Capability::unsupported;
  blocked();
  backend.device = Capability::supported;
  backend.atomic = Capability::unsupported; // Current WPD Delete semantics.
  blocked();
  backend.atomic = Capability::supported;
  backend.unique = false;
  blocked();
  backend.unique = true;
  backend.object.session_id = L"reconnected";
  blocked();
  backend.object = expected;
  backend.object.object_id = L"replacement";
  blocked();
  backend.object = expected;
  backend.object.size++;
  blocked();
  backend.object = expected;
  backend.object.modified = L"changed";
  blocked();
  backend.object = expected;
  backend.object.permission = Capability::unknown;
  blocked();
  backend.object = expected;
  backend.connected = false;
  blocked();
  backend.connected = true;
  backend.cancelled = true;
  blocked();
  backend.cancelled = false;
  backend.readable = false;
  blocked();
  backend.readable = true;

  backend.deletion = Result::uncertain;
  assert(DeleteExact(backend, expected, true, true) == Result::uncertain);
  backend.deletion = Result::rejected;
  assert(DeleteExact(backend, expected, true, true) == Result::rejected);
  backend.deletion = Result::deleted;
  backend.absence = Absence::unknown;
  assert(DeleteExact(backend, expected, true, true) == Result::unverified);
  backend.absence = Absence::present;
  assert(DeleteExact(backend, expected, true, true) == Result::unverified);
  backend.absence = Absence::absent;
  assert(DeleteExact(backend, expected, true, true) == Result::deleted);
  std::cout << "Android Move synthetic native policy tests passed\n";
}
