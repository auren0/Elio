# Elio 1.0.0 - Large transfer cancellation and HEIC reliability

## Android listener startup, localization, pairing UX and diagnostics — 17 November 2026

**Status: the production startup sequence was traced, the missing-listener failure path was fixed, both listeners now expose real state and bind a selected LAN address, the desktop Android/pairing UI is localized and responsive, and the certificate fingerprint is displayed from the real certificate. No Android device was connected, no APK was installed, no phone media was accessed and Move remains disabled.**

### Confirmed root cause of the empty 49328/49329 listeners

The previous build had no persistent listener by design, and two startup gates could silently leave both ports closed:

1. The desktop pairing socket was opened only after opening a separate pairing screen **and** pressing a second button (`Enable pairing mode`). Merely opening the companion screen or pressing **Pair devices** did not listen.
2. The receiver aborted **before** binding unless a trusted peer was already selected **and** a destination folder had been chosen. The destination picker was awaited after the peer check, but canceling it returned silently; failures were shown only in a status line at the bottom of a long form. Without a completed pairing, pressing Start could therefore produce no socket and no obvious explanation.

This startup-gating and feedback defect explains the observed empty listeners without requiring a firewall, address or port failure. A local bind test on this machine successfully bound TCP 49328 and 49329 on the desktop LAN address 192.168.0.131, so the ports and address were not blocked by local permissions, and no evidence points to an incorrect port. Other explicit startup errors could also leave the ports closed, but the old UI exposed them only in a status line; no such error was reported. The desktop Ethernet was classified as a Public network, and the only existing inbound rules were for the **development** `build\windows\...\debug\elio.exe`, not the installed app. Firewall policy is therefore a second, independent gate for actual phone connectivity even when the listener is running.

### Startup and listener fixes

- **Pairing auto-start:** opening **Start pairing** from the Android companion screen now opens the pairing screen and automatically starts the real pairing listener on the selected LAN IPv4 and TCP 49328. The status card shows Stopped/Starting/Listening/Stopping/Failed and the actual bound endpoint. Stop closes the socket; Start can be repeated; bind failures show the attempted address/port and an actionable message.
- **Receiver controller:** `CompanionReceiverController` owns the desktop `SecureServerSocket`. It reports `listening` only after a successful bind, exposes the actual address/port and destination, rejects duplicate starts, supports repeated stop/start, closes cleanly on dispose, and maps port-in-use/access-denied, unavailable address and unexpected bind errors.
- **Receiver gating:** Start is disabled until a paired phone is selected, an approved destination folder exists, a valid port is entered and the certificate is available. Missing prerequisites are explained inline instead of failing silently. The folder picker result is now reflected in the UI before Start.
- **Selected interface:** a new network-address selector discovers IPv4 addresses, ranks private non-virtual home LAN addresses first, marks VPN/virtual adapters (Radmin, VirtualBox, Hyper-V, WSL, etc.), allows refresh, and binds **only** the selected address. It never hardcodes 192.168.0.131 and does not listen on every interface.
- **Certificate fingerprint:** the desktop computes the SHA-256 of the actual in-use X.509 certificate (`DeviceIdentity.fingerprint`), displays it on the pairing and receiver screens, and offers a Copy button. The phone displays the paired desktop's certificate fingerprint after pairing; the pairing dialog shows the peer fingerprint. File SHA-256 results are labeled **File SHA-256** so the two are distinct. Private keys are never displayed.
- **Diagnostics:** common failures are differentiated: no local address, certificate load failure, port in use/access denied, address unavailable, connection refused/timeout, TLS/pairing mismatch, session expiry, cancellation and interrupted transfer. Full diagnostic PowerShell commands are in `ANDROID_COMPANION.md`.
- **Firewall:** Elio does not modify firewall policy. The documented user-approved rule is narrowly scoped to the installed `elio.exe`, TCP 49328/49329, and the current trusted profile.

### Localization and layout

- The Nearby entry points, Android companion screen, pairing screen and listener status widgets now use `AppLocalizations` (`tr`/`trf` with `{placeholders}`); statuses are stored as templates, so switching Russian/English updates them without restarting.
- Covered text includes pairing/receiver states, addresses and ports, certificate fingerprint and copy actions, destination folder, per-item approval/decline, verification and file SHA-256, cancellation/timeout/connection/authentication/session-expiry messages, empty states, help and tooltips.
- The receiver form was rebuilt as responsive sections with consistent 12–16 px spacing, full-width 48 px buttons and a scrollable, width-constrained layout. Tests at 380×700 and 1200×800 assert the port field, destination control and Start button do not overlap and that no layout exception occurs.
- The pairing confirmation now shows the short code and peer certificate fingerprint; manual fingerprint entry is not used because pinned TLS plus the compared code authenticates the peer. This is documented rather than inventing an unused input.

### Verification results

| Check | Result |
| --- | --- |
| `flutter analyze --no-pub` | **No issues found** |
| Full `flutter test --no-pub --concurrency=1` | **319 passed, 3 opt-in tests skipped, 0 failed** (log: `build/test_final_listener_fix.log`) |
| New focused tests | Network ranking, receiver controller bind/conflict/repeat/shutdown/cert failure, Android companion RU/EN switching, 380×700/1200×800 layout, startup-failure UI, receiver UI real-bind/listen/stop, unavailable receiver, pairing auto-start/stop/restart, pairing bind failure and certificate-initialization failure |
| Native `elio_android_move_session_tests`, `elio_media_enumeration_tests`, `elio_video_frame_tests` | All passed |
| LAN bind probe | TCP 49328 and 49329 bound successfully on 192.168.0.131 and appeared as Listen; sockets closed afterward |
| Windows Release build | Passed (`build/windows_release_final_listener.log`) |
| Installer | `build\installer\Elio-Setup.exe`, 27,954,042 bytes, SHA-256 `526938379A5A25F25657BC6044EE52858B02284C0847B0E33FDB5614E1ABA982` |
| Android debug APK | `build\app\outputs\flutter-apk\app-debug.apk`, 226,188,613 bytes, SHA-256 `2B4E1BF5799316888562AD7BD5C7D6D104AB9BF3072CB638A3FFDB28B9C352BE` |
| `data\app.so` | Rebuilt with the new `Desktop pairing`, `Copy address`, `File SHA-256` and session-expiry markers present; the installer was compiled from this bundle afterward |
| `elio.exe` | Company `Elio`, version 1.0.0, SHA-256 `0FC89420574C689D0CB8B6D49120DC0B2E1446708A897780689C1EBE0FAB8DE8` (native runner unchanged; Dart AOT payload rebuilt) |

One earlier full-suite attempt stopped on an unrelated pre-existing `android_move_adapter_test.dart` case (`ambiguous deletion and unknown/present absence never claim Moved`). That case passed when run alone, and the complete rerun passed 319/319. The final log is `build/test_final_listener_fix.log`.

### Exact user testing sequence

Do not install or touch media without approval. After installing the new desktop build and, if needed, the new APK:

1. Launch Elio → **Nearby** → **Receive selected Android originals**.
2. Select the home Ethernet/Wi-Fi IPv4 address (not VPN/virtual). Copy it.
3. Press **Start pairing**. Confirm the status says **Listening** on `<address>:49328`; verify with `Get-NetTCPConnection -State Listen -LocalPort 49328`.
4. Copy/compare the **Desktop certificate SHA-256 fingerprint** if desired.
5. On Android, open **Copy selected Android originals** → **Pair devices**, enter the desktop address, **Connect**, and compare the code. Tap **Done** after success.
6. On desktop, select the paired phone, keep receiver port 49329, choose an approved empty destination, press **Start read-only receiver**. Confirm **Listening** on `<address>:49329` and verify with `Get-NetTCPConnection -State Listen -LocalPort 49329`.
7. On Android, select one small, explicitly approved item and **Copy selected originals**. Approve the exact item on desktop.
8. Confirm both screens show the same **File SHA-256** and the desktop says **Verified copy**. Optionally run `Get-FileHash -Algorithm SHA256 "<destination file>"`.
9. Cancel one transfer and disconnect Wi-Fi during another; confirm no partial file remains, reconnect requires a fresh selection, and the phone original is still present and unchanged.
10. Press **Stop receiver** and exit the companion screen. If the phone times out while Elio shows Listening, allow Elio through Windows Firewall for the trusted profile (narrow rule above); do not disable the firewall.

### Remaining real-device verification

- The currently installed copy at `%LOCALAPPDATA%\Programs\Elio` still contains the previous `app.so`; it must not be used as evidence for these fixes. Install the rebuilt `build\installer\Elio-Setup.exe` after explicit approval.
- Install this build and the rebuilt APK, then run the sequence above on the actual phone and the 192.168.0.131 Ethernet / Wi-Fi home LAN. No Android hardware was available in this environment, so no connectivity pass is claimed.
- Confirm the Windows Firewall prompt/rule for the installed `elio.exe` (the existing rules cover only the old debug executable) and that the phone reaches the selected LAN address.
- Repeat with full and partial Android 14 media access, API 30/33/34+, an explicit decline, cancellation, Wi-Fi interruption, permission revocation and a second paired item.
- Android and iPhone Move remain disabled; no trash/delete path was added. Durable receipts, API/device matrix and the prompt-race gates remain before Move.

---

## Accent order, Android companion readiness and acceptance plan — 16 November 2026

**Status: Monochrome is now the first visible accent without changing any persisted accent ID; the Android companion was inspected, three confirmed issues were fixed, and an exact real-device checklist is ready. No real Android device or phone media was accessed, and Move remains disabled on Android and iPhone.**

### Latest user-reported manual acceptance (Windows, latest build)

These are **USER-REPORTED MANUAL ACCEPTANCE PASSES**; the agent did not observe them.

| Check | User-reported result |
| --- | --- |
| Deep Photos → Videos → Photos switching | PASS — significantly faster |
| Rapid tab switching preserves scroll positions | PASS |
| Monochrome accent persists after restart | PASS |

The user considers the very small remaining tab-switch latency acceptable. No further gallery performance refactoring was performed in this phase; no regression was found.

### Task 1 — Monochrome accent first

- Added `AppearanceSettings.accentOrder = [4, 0, 1, 2, 3]` (Monochrome, Green, Blue, Purple, Orange) and used it only for chip presentation in Settings.
- Persisted `appearance.accent` values are unchanged: Green `0`, Blue `1`, Purple `2`, Orange `3`, Monochrome `4`. Existing selections and the fresh-install Monochrome default are untouched.
- All five chips remain available with their existing colors, labels, selection state and `setAccent` behavior. Russian labels: Монохромный, Зелёный, Синий, Фиолетовый, Оранжевый.
- New widget test checks the full visual order in Russian and English, initial Monochrome selection, selecting Green, and that Green still persists as ID `0`.

### Task 2 — Android companion readiness

Inspected without redesign:

- **APK configuration:** `minSdk 30`, Java/Kotlin 17, debug build, debug signing, application ID `com.example.elio` (development placeholder), version `1.0.0+1`. The APK builds successfully.
- **Permissions:** `INTERNET`, `READ_EXTERNAL_STORAGE` (API ≤32), `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, and `READ_MEDIA_VISUAL_USER_SELECTED` (API 34 partial access). No all-files or media-management permission is requested.
- **Pairing / TLS:** explicit 10-character code comparison on both devices, signed transcripts, peer certificates stored in secure storage; transfers use mutual TLS with an exact pinned peer certificate and a fresh 32-byte challenge per connection.
- **URI selection:** the private Android token table binds each token to the exact MediaStore URI, volume, `_ID`, generation, store version, type, name and size; stale/expired/changed items fail closed.
- **Approval, read-only and verification:** desktop approval per item; only `openInputStream` is used on the phone; the receiver hashes the stream, re-hashes the published file, and only then reports a verified copy.
- **Cancellation/disconnect:** cancellation closes the socket, partial directories are deleted, and an interrupted transfer is never published.
- **Desktop UI:** exists (pairing screen, peer/destination selection, receiver, per-item approval). There is no automatic discovery; the phone connects to a manually entered desktop IPv4 address.

Confirmed issues fixed:

1. **Expiry clock skew:** the phone sets expiry to exactly 10 minutes ahead of its own clock; the desktop rejected the item if its clock was even slightly behind the phone's. The upper bound now allows 60 seconds of skew; expired items are still rejected. Regression test added.
2. **Verification visibility:** receiver-verified SHA-256 values are now shown on both the phone result and the desktop receipt/status, so the acceptance checklist can compare them without extra phone tooling. The hash is displayed only after the receiver's independent file hash succeeds.
3. **Error clarity:** common connection, pairing, timeout, phone-action and cancellation failures now produce plain guidance (check IP/port/Wi-Fi/firewall, pair again) instead of raw exception text. Copy verification and TLS behavior are unchanged.

No real Android device was connected and no APK was installed. The readiness conclusion is **implemented and automated-tested, pending owner-approved hardware acceptance**.

### Task 3 — Real-device acceptance

The exact, user-friendly checklist is in `ANDROID_COMPANION.md` under **Exact checklist for Android 11+**. In summary, with explicit owner approval:

1. Install the debug APK (`adb install -r build\app\outputs\flutter-apk\app-debug.apk` or Android Studio).
2. Launch **Copy selected Android originals** and grant Photos/Videos access (full or Android 14 partial selection).
3. Put both devices on the same Wi-Fi/LAN, allow Elio through Windows Firewall, pair via desktop **Enable pairing mode** + phone **Connect** to the desktop IPv4 address, and compare the code.
4. Start the desktop receiver on port 49329 with an approved empty destination.
5. Select exactly one small approved item on the phone and send it; approve only the expected item on desktop.
6. Confirm both screens show the same SHA-256 and that the desktop says **Verified copy**; optionally confirm with `Get-FileHash`.
7. Cancel one transfer and disconnect Wi-Fi during another; confirm no partial file is published and reconnect requires a new selection.
8. Confirm the phone original is still present, unchanged and playable; stop the receiver and clean up.

Both devices need a mutually reachable local IP route; pairing uses TCP 49328 and the receiver uses TCP 49329. USB-only transfer and automatic discovery are not implemented, so the desktop IP must be entered manually.

### Verification results

| Check | Result |
| --- | --- |
| `flutter analyze --no-pub` | **No issues found** |
| Full `flutter test --no-pub --concurrency=1` | **300 passed, 3 opt-in tests skipped, 0 failed** (log: `build/test_final_accent_companion.log`) |
| Focused companion/appearance tests | 21 passed, including clock-skew expiry and accent-order widget tests |
| Native `elio_android_move_session_tests`, `elio_media_enumeration_tests`, `elio_video_frame_tests` | All passed |
| Windows Release build | Passed (`build/windows_release_accent_companion.log`) |
| Installer | `build\installer\Elio-Setup.exe`, 27,931,257 bytes, SHA-256 `FDA806E7D3F1EBCDA307BF7129DE00DE6CB9E0CDD1260837D67BA852A8A5EDB2` |
| Android debug APK | `build\app\outputs\flutter-apk\app-debug.apk`, 217,607,149 bytes, SHA-256 `18819EF2BFFAD604E8359C3EC96D6868E064E7D295BF0BE583454D22A8574B8E` |
| `elio.exe` | Company `Elio`, version 1.0.0, SHA-256 `0FC89420574C689D0CB8B6D49120DC0B2E1446708A897780689C1EBE0FAB8DE8` (runner unchanged; the rebuilt Dart AOT payload changed) |

### Remaining requirements before Android Move to Trash

- Implement and test the future single-URI `MediaStore.createTrashRequest` flow with separate explicit confirmation; none exists in this build.
- Add durable, cross-restart item/receipt tracking and per-URI partial/unknown outcomes.
- Validate API 30/33/34+ permissions, full/partial media access and system prompts on real devices.
- Test denial, app death, disconnect before/after request, changed media and the prompt race; keep the verified copy and original on any uncertainty.
- Obtain separate authorization for named disposable media and neighbor controls, then complete a device/provider matrix before enabling Move for any configuration.
- iPhone Move remains separately unsupported. Both Android and iPhone Move stay disabled in this phase; no trash or deletion code was added.

---

## Gallery tab-switch performance and Monochrome default — 16 November 2026

**Status: the tab-switch lag is fixed at its confirmed root cause, Monochrome remains the fresh-install default and is now applied before the first frame, and the Windows Release/installer were rebuilt and verified. Move remains disabled on Android and iPhone; no phone media was accessed, changed or deleted.**

### User-reported manual acceptance (real iPhone, latest previously installed build)

These are **USER-REPORTED MANUAL ACCEPTANCE PASSES**. The agent did not observe the device, the installed GUI or these results. They were reported for the build installed before this task's rebuild, so the rebuilt installer below still needs a short re-check.

| # | Check | User-reported result |
| --- | --- | --- |
| 1 | All gallery shows ordinary iPhone photos, not only screenshots | PASS |
| 2 | Videos (33) shows actual videos | PASS |
| 3 | Gallery scroll positions survive tab switching | PASS |
| 4 | Video volume persists between videos | PASS |
| 5 | Thumbnails work while scrolling and after reconnecting | PASS |
| 6 | Monochrome accent, collapsible scan panel and adjustable grid density work | PASS |
| 7 | HEIC opens successfully through Elio in Windows Photos | PASS |

### Task 1 — Monochrome accent default

- **Fresh installs:** already default to `AppearanceSettings.monochromeAccent` (index 4) when `appearance.accent` is absent. Green, Blue, Purple and Orange remain selectable, and a saved accent always wins.
- **Initialization flash:** `main()` now loads `SharedPreferences` and awaits `AppearanceSettings.load()` *before* `runApp`, so a saved accent, theme, font or language is applied on the first rendered frame. If prefs cannot be opened, the app still starts with the Monochrome default. `ElioApp(settings: ...)` accepts the preloaded instance; `const ElioApp()` in tests still loads asynchronously.
- **Investigation of the reported green accent:** two preference stores exist on this machine. The legacy development profile (`%APPDATA%\com.example\elio`) contains `appearance.accent = 0` (Green); the installed profile (`%APPDATA%\Elio\Elio`) contains `appearance.accent = 4` (Monochrome). A saved Green is therefore present and was preserved.
- **Migration decision:** no one-time green→monochrome migration was applied. The code has only ever written `appearance.accent` from `setAccent`, but an older build may have seeded its default, and no marker distinguishes an implicit legacy Green from a deliberate Green choice. Per the safety rule, the ambiguous saved value is preserved rather than guessed at; the limitation is documented in `appearance_settings.dart`.
- **Contrast:** a new test checks WCAG contrast of `primary`/`onPrimary` (>= 4.5:1) for every accent in both light and dark schemes.

### Task 2 — Root cause of tab-switch lag

The gallery used `SliverList.builder` with variable-height children (date headers plus card rows). Restoring a saved offset calls `jumpTo(offset)`, but a variable-extent `SliverList` cannot seek arithmetically: it lays out **every preceding row** until the saved offset is reached. Each laid-out row builds 4–8 media cards and calls the thumbnail cache, so switching back to a deeply scrolled Photos tab built almost all ~996 cards, then disposed most of them. The existing immediate jump plus post-frame correction could repeat that work. The thumbnail cache was **not** the primary cause: the bounded queue limited actual transport calls to about 39, while 2–3 seconds were spent in build/layout.

Also inspected and not the dominant cost: `MediaCatalog` already caches sorted/filtered views per category, origin mask and mobile identity; thumbnail disk I/O is asynchronous and serialized; retry timers are cancellable; and the gallery does not generate video frames on the UI isolate (video tiles use the same provider thumbnail path). Provider notifications and tab-count reads are O(categories), not O(media).

### Optimizations made

1. The row sliver is now `SliverVariedExtentList` with `itemExtentBuilder`. Each card row has a precomputed extent (`cardWidth / 0.82 + row gap`) and date headers use a deterministic extent, so the sliver can seek directly to the restored offset without laying out skipped rows.
2. Rows and headers have stable keys derived from the date group / first media ID; lazy virtualization, per-tab and per-folder scroll offsets, selection, filters and the existing single scroll controller are unchanged.
3. Only the visible cards are built. On an 800×600 test surface that is 8 cards instead of ~996; a deep switch now requests 16–18 thumbnails instead of queuing the whole visible library.
4. Existing safeguards were preserved: thumbnail concurrency stays at 3, waiting requests stay bounded at 64, visible requests keep LIFO priority, retries are cancellable, generation invalidation drops stale results, and requests are suspended for scan/import/viewer work.

### Measured results (debug widget tests, this machine)

Not release-GPU timings and not real-device measurements; they are repeatable layout/build comparisons from `test/gallery_tab_performance_test.dart` and the pre-fix probe.

| Scenario | Before | After |
| --- | --- | --- |
| Jump to a saved offset of 31,987 px (996 photos, `pumpAndSettle`) | **3,275 ms** | **155–158 ms** |
| Videos → Photos restore after deep scroll | **2,210 ms** | **169–217 ms first frame, ~320 ms including tab animation** |
| Rapid Videos ↔ Photos round trip | **2,019 ms** | **385–393 ms** |
| 5,000 photos + 100 videos, deep Photos → Videos → Photos | not measured | **63–93 ms / 144–241 ms**, 18 requests, 8 cards |
| Cards built during the 996-item restore | ~996 built then discarded | **8 on the test surface** |
| Transport thumbnail calls during the restore | ~39 (queue-capped) | **16–18** |

### Regression tests added

- `test/gallery_tab_performance_test.dart`: 996/33 deep Photos→Videos→Photos with offset, request and card bounds; 5,000-item catalog; rapid switching across all five tabs with no re-enumeration; gated pending thumbnails during navigation plus no post-disposal requests; deep-scroll disconnect/reconnect; selection and origin-filter preservation across a deep tab switch.
- `test/appearance_settings_test.dart`: saved explicit/invalid accents, legacy saved Green preservation, light/dark contrast for every accent, and a preloaded-settings first-frame accent check.
- Existing per-tab scroll, thumbnail retry/queue, selection/filter and reconnect tests continue to pass unchanged.

### Verification results

| Check | Result |
| --- | --- |
| `flutter analyze --no-pub` | **No issues found** |
| Full `flutter test --no-pub --concurrency=1` | **298 passed, 3 opt-in tests skipped, 0 failed** (log: `build/test_final_gallery_fix.log`) |
| Native `elio_android_move_session_tests`, `elio_media_enumeration_tests`, `elio_video_frame_tests` (Release, `/W4 /WX`) | All passed |
| Windows Release build | Passed; `build\windows\x64\runner\Release\` |
| `elio.exe` | 472,064 bytes, Company `Elio`, product/file version 1.0.0, SHA-256 `0FC89420574C689D0CB8B6D49120DC0B2E1446708A897780689C1EBE0FAB8DE8` |
| `data\app.so` | 10,142,600 bytes; contains both new AOT markers `gallery-row-` and `gallery-header-`, confirming the optimized gallery is in the built bundle |
| Inno Setup installer | `build\installer\Elio-Setup.exe`, 27,929,691 bytes, SHA-256 `8086E2767369B27A8B4096718F8B52BAC6208EFC290736C561AF332E1A50FD50`; compiled after the Release build from this bundle (log: `build/installer_gallery_fix.log`) |

### Remaining real-device / interactive checks

- Install this rebuilt installer over the existing installation and re-run the deep Photos→Videos→Photos scroll switch; confirm the lag is gone in the released AOT build (the numbers above are debug-test measurements).
- Verify a fresh profile opens with Monochrome and that an explicitly chosen Green survives relaunch. Do not reset the current profile without user approval; it currently stores Monochrome (4).
- Re-check thumbnails during fast scrolling and after unplug/replug, pending thumbnail navigation, and HEIC external opening on this build.
- Confirm installer upgrade preserves settings, Copy history and media, and that uninstall still leaves imported data untouched (needs explicit approval).
- Move remains disabled; no deletion or source-media operation was performed.

---

## Gallery visibility, viewing preferences and build verification — 15 November 2026

**Status: the requested gallery, viewing-preference and packaging work is implemented and passed automated checks; installed-GUI and real-iPhone acceptance remain pending. Move is still disabled on Android and iPhone and no phone media was read, changed or deleted in this phase.**

### Implemented or completed

1. **iPhone gallery visibility.** Saved media-origin filters from older builds are reset once to all origins (`gallery.origins.version = 3`), and new installations default to all origins. On iPhone USB, regular DCIM photos/videos are consistently classified as Unknown origin; excluding that origin is what previously left only the ~15 screenshot items visible and the Videos tab empty while counts still reported 996/33. The gallery now shows a filter banner/reset action and an iPhone-specific explanation when a filter hides a whole tab. `MediaCatalog` caches views per origin mask and mobile identity.
2. **Thumbnail reliability.** The gallery thumbnail cache now validates disk entries by decoding, retries transient provider failures twice (40 ms/100 ms), caps concurrent requests at three, promotes visible requests, suspends requests during scan/import/viewer work, and invalidates all in-flight work on reload or dispose. Retry delays are cancellable so no timer or transport request survives disposal; failed entries remain retryable on a later request while unsupported/corrupt bytes are not retried endlessly.
3. **Video volume.** Volume and mute state are stored in preferences (`viewer.videoVolume`, `viewer.videoPreMuteVolume`, `viewer.videoMuted`) and restored for every new video and after restart. The viewer applies the saved level before playback; slider and mute changes persist, and unmuting restores the last non-zero level.
4. **Per-tab scroll positions.** The gallery remembers the scroll offset per category and per folder, restoring it after tab switches and folder navigation while clamping to the new extent.
5. **Monochrome default accent.** A black/white Material scheme is the default for installations without a saved accent (`appearance.accent`); Green, Blue, Purple and Orange remain selectable and saved accents are preserved. The settings list now includes the Monochrome label.
6. **Collapsible scan panel.** The device/status panel can collapse to a single status line with a persisted preference. Its expanded height is capped more tightly so a narrow or short window still leaves usable gallery space and cards are built rather than only the date header.
7. **Adjustable thumbnail size.** Comfortable, Compact and Dense densities change tile width/columns and persist.
8. **HEIC external opening.** The Windows handler no longer pre-rejects `.heic`/`.heif` with `AssocQueryString`, which cannot reliably resolve packaged apps such as Windows Photos. It now lets `ShellExecuteW` resolve the registered handler (using the Elio window as owner) and reports missing association or launch failure from the actual result.
9. **Android APK compilation.** The debug APK now compiles successfully with the workspace Flutter SDK and Gradle cache. The temporary `android/local.properties` change was restored byte-for-byte.

### Automated results

| Check | Result |
| --- | --- |
| `flutter analyze --no-pub` | No issues |
| Full `flutter test --no-pub --concurrency=1` | **289 passed, 3 opt-in tests skipped, 0 failed** |
| New gallery tests | iPhone 996/33 visibility model, legacy-filter reset, transient thumbnail retry, per-tab scroll restore, scan-panel collapse and grid-density size/persistence |
| Native `android_move_session_test`, `media_enumeration_test`, `video_frame_rows_test` | All passed |
| Android debug APK | `build\app\outputs\flutter-apk\app-debug.apk`, 186,071,458 bytes, SHA-256 `DE5786662B9EBB483B40936F34558DCE97D86AD96F5E5AFF757B468D042CC0A8` |
| Windows Release build | Passed; `elio.exe` (Company `Elio`, 1.0.0), `elio_wpd.exe` and video/media DLLs present in `build\windows\x64\runner\Release\` |
| Inno Setup installer | `build\installer\Elio-Setup.exe`, 27,922,089 bytes, SHA-256 `03E16845F0755153CB365BB1CEE4F1CA95899ABC3440290885494F10354613B7` |

### Not verified / remaining

- Real-iPhone gallery: confirm the one-time filter reset shows all 996 items and the 33 videos after upgrading, and that no legitimate saved filter was lost unexpectedly.
- Hardware thumbnail behavior under repeated unplug/replug, unlock prompts and driver stalls; automated coverage uses synthetic providers.
- Video volume persistence and audible level on a real video; only the preference round-trip is automated.
- Interactive Windows HEIC launch through Windows Photos, including a machine whose default handler is the packaged Photos app.
- APK installation, Android 11/13/14 permission prompts and the read-only companion acceptance in `ANDROID_COMPANION.md`.
- Installer execution, upgrade/uninstall and installed-app GUI checks. The rebuilt installer was compiled but not run in this environment.

No Move code path or UI was enabled. Android and iPhone Move remain disabled; this phase performed no device connection, deletion or media write.

---


## Android companion MVP — read-only foundation (2026-11-14)

**Status: source implemented and Dart/Flutter/native checks pass; Android APK compilation and real-device acceptance remain unverified. Move remains disabled. No phone media was accessed or modified.** This section supersedes the older "not implemented" statements below for read-only companion Copy only. It does not change any older Move feasibility conclusions.

The Android build now targets API 30+. `CompanionMediaBridge.kt` gives the phone a bounded MediaStore image/video picker and retains the exact selected URIs in a private token table. It requests normal read media permissions, with Android 14 selected-visual access, and requests no all-files or media-management permission. For each item it binds URI, volume, `_ID`, generation, MediaStore version, name, type, size, session ID and item token; it requeries the URI, stages a private cache copy while hashing, rereads and rehashes the same URI, and fails closed on mismatch, denial, cancellation or expiry. No trash/delete API is called.

Elio's Nearby screen now exposes a dedicated companion Copy path on Android and a corresponding read-only receiver on desktop. It reuses explicit code-confirmed pairing, secure identity storage, pinned mutual TLS, and destination selection. Protocol version 3 adds a fresh receiver challenge, ten-minute transfer expiry, per-item replay consumption, strict URI/type/metadata validation, bounded offers, and per-item desktop approval. The desktop writes into a private partial directory, checks length and stream digest, independently rehashes the saved file, then publishes a uniquely named copy and acknowledges it. Per-item screen results distinguish receiver-verified copies from unverified attempts. An incomplete copy is never published. The original phone item is never written. USB-only communication is not implemented; a mutually reachable local IP path is required. The protocol and acceptance instructions are in `ANDROID_COMPANION.md`.

`android_move_adapter.dart` now returns a stale synthetic inspection record to the existing coordinator, which correctly classifies it as blocked before Copy. Previously it threw, causing the mock test to report `copyFailed` despite no Copy attempt. The production WPD path and real Move UI remain unchanged and disabled. The older v2 general file transfer remains available.

### Automated results

| Check | Result |
| --- | --- |
| Focused companion transfer tests | 9 passed, including exact URI binding, expiry, replay, unsupported API, mismatched identity, multiple items, no cross-item authorization, unpaired peer, denial, bad digest, cancellation and disconnect |
| Complete Flutter test suite | 280 passed, 3 opt-in tests skipped, 0 failed; serial run with workspace Dart on `PATH` |
| Flutter analysis | No issues |
| Native C++ policy, media enumeration and video-frame executables | All 3 compiled with `/W4 /WX` and passed |
| Android Gradle / APK | Attempted; **blocked before companion Kotlin compilation** while compiling the existing `flutter_secure_storage` Java plugin (`AccessDeniedException` on a Gradle cache JAR). No APK result or Android instrumentation result is claimed. |

To run Flutter checks legitimately, a copy of the Flutter SDK and selected Gradle/Pub caches was made under ignored `build/` so their lockfiles and caches were writable. The original SDK and Android SDK were not modified. Earlier Gradle attempts encountered a read-only Kotlin daemon location, a missing writable Pub plugin directory, read restrictions on the installed Android SDK, and a protected preexisting Gradle report. A narrow workspace Android SDK copy and fresh build output resolved those conditions, but the final Gradle attempt stopped while Javac compiled the existing `flutter_secure_storage` plugin: `AccessDeniedException` on the workspace Gradle cache's `lifecycle-common-2.7.0.jar`. Companion Kotlin compilation was not reached. No permission bypass was used. The temporary Gradle build-directory change and `android/local.properties` were restored byte-for-byte. The temporary SDK/cache copies and test logs remain under ignored `build/`.

### Remaining gates

Compile and install the Android APK in a writable Android build environment, add Android instrumentation coverage across API 30/33/34+ including partial permissions, and run the read-only real-device acceptance in `ANDROID_COMPANION.md`. Durable replay records across receiver restarts and a post-transfer phone recheck/receipt should be completed before any Move design advances. Android's trash prompt race, denial/partial/unknown outcomes, exact-URI revalidation at the issue boundary, recovery behavior, and separately authorized disposable-media trials are required before Move to Trash can be enabled. iPhone Move remains disabled.

---

## Android Move transport decision — feasibility review

**Decision: design a companion-assisted MediaStore Move for Android 11+ (API 30+), with the selected source identified and read by the Android companion itself.** Start with an explicitly labeled, recoverable **Move to Android Trash** flow; a later permanent-delete flow would require its own confirmation and validation. Keep existing WPD Copy and browsing independent. Do not infer a MediaStore URI from a WPD filename, path, size, hash or object ID: identical bytes and renamed/replaced items make that cross-transport mapping ambiguous. A desktop-selected WPD item stays Copy-only unless the user selects the corresponding item in the companion and the companion supplies the copy bytes from that same URI. This is a design recommendation, not an implemented or hardware-validated feature. Android and iPhone Move remain disabled.

### Current code: established versus simulated

- `android_move_session.h` checks an exact synthetic fingerprint, one-object selection, capability, unique mapping, cancellation before issue, and absence after a reported operation. Its `Backend` methods and atomic conditional-delete claim are supplied by test fixtures. No production WPD backend can currently claim that atomic capability.
- `android_move_adapter.dart` implements the coordinator interface with an injected `AndroidMoveNativeSession`; tests and a standalone synthetic script supply that session. No production path constructs it. The coordinator's Copy ordering, SHA-256 checks, reinspection, explicit confirmation and uncertain states are real code, but successful source removal and absence are mock behavior.
- `wpd_helper.cpp` opens devices with `GENERIC_READ`, resolves PUIDs for reads/inspection and reports generic command/per-object properties. It has no delete command, writable session or companion URI mapping. `WindowsUsbMediaProvider` is read-only for Move. The Android Flutter test file was added but not run in the prior phase; native and standalone Dart synthetic checks passed. No real Android capability or deletion evidence exists.

### Transport comparison

| Option | Identity and authorization | Versions / companion | Disconnects, UX and residual risk |
| --- | --- | --- | --- |
| **A. Windows WPD/MTP Delete** | PUID can resolve a current WPD object ID, but `Delete` accepts an object ID without expected PUID/hash; generic command support and missing `CAN_DELETE` do not authorize an item. No platform-mediated per-item confirmation. | Windows WPD; no companion, device/driver behavior varies. | Copy can be verified first, but the check-to-delete race and ambiguous device result remain. Disconnect after issue is uncertain; no retry. Do not enable under the current safety contract. [Microsoft PUID mapping](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-getobjectidsfrompersistentuniqueids), [WPD Delete](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-delete). |
| **B. Android companion + MediaStore** | Companion selects a concrete MediaStore URI on the phone, reads that URI for Copy, and submits only the same selected URI to Android's system trash/delete request after verified Copy. The system prompt is authorization, **not** proof of source identity; companion must bind and recheck the URI/content itself. | Companion required. `createTrashRequest` and `createDeleteRequest` start at API 30. Android 10 has a different per-item recoverable-permission flow, so initial release should be API 30+ only. | Android completes the prompted request before returning its result; still requery the URI and report unknown on disconnect, permission loss, app death or inconsistent state. Requires pairing and a new transfer path, but gives a clear phone-side selection/consent experience. [MediaStore requests](https://developer.android.com/reference/android/provider/MediaStore), [shared-media guidance](https://developer.android.com/training/data-storage/shared/media). |
| **C. Companion + Storage Access Framework** | System picker grants a specific document URI; `FLAG_SUPPORTS_DELETE` gates `deleteDocument`. The provider defines document identity and semantics, and picker consent does not necessarily mediate each later deletion. | Companion required; document picker/delete API 19+, tree picker API 21+. Availability varies by document provider and Android restrictions. | Suitable fallback for explicitly picked documents, not a guaranteed mapping for Elio's WPD gallery. Provider-side side effects, moved documents, virtual/cloud files, lost grants and false/ambiguous results require fail-closed handling. [SAF access](https://developer.android.com/training/data-storage/shared/documents-files), [DocumentsContract](https://developer.android.com/reference/android/provider/DocumentsContract). |
| **D. Other platform methods** | Android Photo Picker grants read access, not a general deletion contract. Broad `MANAGE_MEDIA` can suppress per-item prompts and is not needed for a consent-centered Move. Android's MTP object-handle delete has the same cross-transport identity problem when driven from Windows. | Photo Picker availability varies; `MANAGE_MEDIA` begins API 31. | Keep Photo Picker for read-only selection where useful; avoid broad storage/media-management grants, shell/ADB, accessibility automation and vendor-private deletion as Move transports. [Android media permissions](https://developer.android.com/training/data-storage/shared/media), [MTP API](https://developer.android.com/reference/android/mtp/MtpDevice). |

### Companion-assisted implementation specification (not implemented)

1. **Boundaries:** Windows retains destination staging, independent SHA-256 verification, Copy history and final status. A minimal Android companion owns MediaStore selection, URI reads, Android authorization requests and post-request queries. A mutually authenticated, nonce-bound transfer session connects them; existing Elio pairing/TLS components may be reused only after their protocol and threat model are checked for this purpose. WPD remains a separate Copy-only catalog until a trustworthy cross-transport identity bridge exists.
2. **Permissions and versions:** Initial scope is API 30+ local MediaStore images/videos. Request only access needed for user-selected media; handle `READ_MEDIA_IMAGES`/`READ_MEDIA_VIDEO` on API 33+ and Android 14 partial access (`READ_MEDIA_VISUAL_USER_SELECTED`) when the companion maintains a gallery. Treat denial or revoked/partial access as unavailable, not an empty library. Do not request `MANAGE_MEDIA` or all-files access. Use SAF only for a separately specified document flow. [Android media permissions](https://developer.android.com/reference/android/Manifest.permission), [partial visual access](https://developer.android.com/about/versions/14/changes/partial-photo-video-access).
3. **Exact source:** On the phone, select one MediaStore URI and bind it to volume, `_ID`, media-store version/generation, type, size and a full content SHA-256 under a short-lived operation nonce. Requery and rehash the **same URI** before authorization. If changed, duplicate/ambiguous, unavailable, cloud-only, or no longer readable, stop. A hash/filename match to a WPD row is only corroboration; it never selects a deletion target. [MediaStore columns and generation](https://developer.android.com/reference/android/provider/MediaStore.MediaColumns), [change detection](https://developer.android.com/training/data-storage/shared/media).
4. **Copy contract:** Stream bytes from that companion-owned URI to a private Windows partial file, check expected length, flush, hash the saved file and independently re-read/re-hash the same phone URI. Publish only on successful destination/source match. Preserve the copy if later authorization or removal fails. Never convert a completion-only Copy into Move.
5. **Authorization and issue boundary:** Windows shows the verified copy and exact selected item; user confirms Move. Companion revalidates the bound URI/session and invokes Android `createTrashRequest` for **one** URI. Cancellation before the request leaves the original; after submission, wait for the Android result and query state even if Windows cancels or disconnects. Do not automatically retry an issued request. A future permanent-delete mode would use `createDeleteRequest` with a separate, explicit user-facing choice. Android's prompt must display the intended item, but prompt approval alone cannot prove that Elio matched the right source. [MediaStore trash/delete requests](https://developer.android.com/reference/android/provider/MediaStore).
6. **Receipts and recovery:** Return typed `copiedSourceRetained`, `cancelledBeforeIssue`, `userDeclined`, `trashedConfirmed`, `sourceStillPresent`, and `removalUnknown` outcomes bound to nonce/device/session/URI. After Android reports completion, requery the same URI including trash state; if disconnected or ambiguous, report unknown and keep the verified destination. Do not claim permanent deletion for a trashed item. On reconnect, require a new session and fresh source selection before any new request.
7. **Validation gates:** Mock protocol/state-machine tests for replay, wrong-device pairing, URI substitution, duplicate/hash-equal files, metadata and byte changes, permission revocation, partial photo access, cancellation before/after request, denial, app death, disconnect, timeouts and uncertain receipts. Android instrumentation tests across API 30/33/34+ and providers must exercise system prompts and state queries. Then obtain separate authorization for prepared disposable media and destination, test one item with neighboring controls, confirm the retained copy and exact phone-side state, and expand the device matrix before any UI enablement.

**Residual risk:** Android MediaStore requests identify URI items, but there is no documented compare-and-delete-by-hash primitive. Media can change while the user considers the OS prompt. The companion must make that window visible in the threat model, recheck before request, use recoverable trash first, and report uncertainty rather than claim stronger atomicity than Android provides. If tests show a meaningful wrong-item race or the companion cannot bind one phone-side URI to the bytes copied, Move remains unavailable. This is safer than WPD because the selected and copied source originates in the same phone-side content provider and the OS mediates the requested item; it is not a proof of zero race.

### Automated verification restoration attempt

The only discovered Flutter command resolves to `C:\Users\auren\Documents\Dev\flutter\bin\flutter.bat`. No other checked writable SDK location exists. Its cache is about 2.45 GB outside the writable workspace. Setting `APPDATA` to the existing workspace tool cache did not change Flutter's SDK lockfile location. Direct invocation of Flutter's tool snapshot attempted `flutter analyze --no-pub`, `flutter test --no-pub test/android_move_adapter_test.dart`, and the full serial `flutter test`; **all three stopped before analysis/test execution** with `Flutter failed to open a file at ...\flutter\bin\cache\lockfile` (access denied). A prior lock bypass attempt instead failed at `libimobiledevice.stamp`; no permission bypass or SDK/system file modification was used in this review. Copying a multi-gigabyte SDK solely to run the suite was not undertaken. Direct `dart analyze` of the full project **passed with no issues**; it does not substitute for Flutter tests. The previous 268-pass Flutter baseline and synthetic native/Dart checks remain historical evidence only.

This review changed only `RELIABILITY_REPORT.md`. No deletion code, app permission, packaging, real device or user media changed.

---

## Android Move native architecture — phase 1 implementation

**Move remains disabled on all real Android and iPhone devices. No real device deletion or phone media operation was performed.** This phase added a native exact-deletion issue-boundary policy and an Android-specific Dart session adapter connected to the existing `UsbMoveCoordinator` interface. The WPD helper still opens real devices with `GENERIC_READ` and has no deletion command. The new code is exercised only with synthetic objects; it is not a validated real-device Move implementation.

### Implemented

- `windows/runner/android_move_session.h` defines explicit supported/unsupported/unknown capability and absent/present/unknown state, exact source fingerprint (device, stable ID, session, object ID, PUID, name, modified value, size and kind), and typed blocked/unsafe/cancelled/disconnected/rejected/uncertain/deleted/unverified outcomes. It requires a unique current mapping, an identity-conditional single-object non-recursive backend, a cancellation check before issue, and verified absence after a reported delete. It never retries an uncertain operation.
- `lib/core/usb/android_move_adapter.dart` forwards read-only browsing and Copy to an existing provider and delegates Move inspections/receipts to a separately supplied session. A disconnected or changed device/session/version fails closed. It implements the existing `UsbValidatedMoveTransport` contract, so the coordinator retains destination/source SHA-256 verification, confirmation and post-operation checks. No production code constructs this adapter, and the UI Move button remains disabled.
- The existing WPD `Delete` contract does not take an expected PUID/hash as a conditional precondition. The new native policy therefore requires an atomic exact-delete capability that the current WPD helper cannot claim; this is an **unsafe/unsupported** result rather than a deletion attempt. Native WPD deletion and iPhone deletion were not added. [Microsoft WPD Delete](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-delete), [persistent-ID mapping](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-getobjectidsfrompersistentuniqueids).

### Synthetic verification and remaining gate

`windows/runner/android_move_session_test.cpp` passed in Release with assertions active. It covers selection/confirmation, capability denial, ambiguous mapping, stale session, replaced object, changed size/modified value, missing permission, cancellation, disconnect, unreadable observation, uncertain/rejected results and unknown/present absence. The API exposes only one conditional object operation and no recursive option. `test/android_move_adapter_test.dart` adds focused Flutter tests for coordinator integration, source hash mismatch, Copy verification failure, stale identity, permission loss, cancellation/disconnect recovery and uncertain absence. The Flutter test file was **not executed** in this environment; a standalone synthetic Dart adapter/coordinator acceptance script under `build/` passed. Existing native enumeration and video-frame regressions passed. Full-project direct `dart analyze` reported no issues.

`flutter analyze`, focused Flutter tests and the full Flutter suite could not run: the Flutter tool could not write `C:\Users\auren\Documents\Dev\flutter\bin\cache\lockfile` or `libimobiledevice.stamp` outside the writable workspace. `dart test` is not a substitute because this project uses `flutter_test` and has no standalone `package:test` dependency. This is an SDK access/environment blocker, not a reported compilation or test failure. No Windows Release/installer rebuild was needed: the production helper, runner and bundle inputs were unchanged; the CMake addition builds only a native test executable. The existing installer remains the previous build.

**Before Android Move can be enabled:** implement and independently validate a real native backend that can bind device/session/object identity at the irreversible delete boundary, or return unsafe if the transport cannot. Then run the Flutter tests and full packaging checks, obtain separate authorization for named disposable Android media/destination and neighboring controls, verify one-object deletion and absence on actual hardware, and expand the device/driver matrix. The current synthetic adapter is not sufficient for a hardware deletion trial. iPhone remains Copy-only.

Changed source: `lib/core/usb/android_move_adapter.dart`, `windows/runner/android_move_session.h`, `windows/runner/android_move_session_test.cpp`, `windows/runner/CMakeLists.txt`; tests: `test/android_move_adapter_test.dart`; build test scripts under `build/`; this report. No Copy verification logic, real-provider Move enablement or user data changed.

---

## Installed-app acceptance and Move roadmap — planning update

**Status: READY FOR LIMITED BETA; NOT YET READY FOR PUBLIC BETA.** This section adds a user-run procedure and an engineering plan. It records no new installed-app USB result and no Move implementation or deletion test. Move remains disabled on every real provider; Copy does not remove phone originals.

### Installed Windows iPhone checklist (pending user results)

Use only media and a destination you explicitly approve; the previously approved HEIC item is `IMG_0503.heic`. Do not expect the earlier 996/15 counts to remain fixed as the phone library changes.

1. Connect and unlock the iPhone; confirm Elio detects it automatically. Open the gallery and confirm media appears. Record any error or wait that needs a manual refresh.
2. Navigate All, Photos, Screenshots, Videos and Folders. Open an approved photo, then play an approved video. Record rendering, controls and any codec message separately.
3. Refresh the gallery. Disconnect and reconnect the unlocked iPhone, then confirm Elio detects it again and the gallery recovers without stale or duplicated items.
4. With an explicitly approved file and destination, run **Copy**. Confirm the destination file, the reported verification state, and that the phone original remains. Do not use Move.
5. For the previously approved `IMG_0503.heic`, test Elio's **Open HEIC in an external app** button and record whether Windows launches the app and renders the image. This is separate from internal HEIC decoding and the earlier manual Explorer pass.
6. Change a harmless Elio preference, close and reopen Elio, and confirm it persists. Report the exact preference and result.

The agent cannot operate the installed GUI in this environment and will wait for user observations before marking any of these steps passed. No personal media or destination is selected here.

### Move: verified implementation state

- `lib/core/usb/usb_move.dart` already defines an exact single-object deletion contract, device/stable-ID/session/version-bound validation, source identity and SHA-256 checks, verified destination Copy, explicit removal confirmation, cancellation and uncertain-result outcomes, and post-delete absence receipts. Mock tests cover its control flow. It is intentionally not wired to a real provider or UI.
- `lib/core/usb/source_deletion_capability.dart` and `WindowsUsbMediaProvider.inspectSourceCapability` are read-only. They reject missing PUIDs, mismatched size or identity, unavailable `WPD_OBJECT_CAN_DELETE`, containers and helper errors. A positive observation only nominates a disposable validation candidate.
- `windows/runner/wpd_helper.cpp` opens WPD with `GENERIC_READ`, resolves a persistent ID within a read session, and inspects per-object properties. It has no native delete path or writable session. The helper's generic delete-command report is not per-object authorization. Android has no real adapter or hardware deletion evidence; sampled iPhone PNG/HEIC/JPEG/MOV objects had unavailable/null `CAN_DELETE`.

### Android Move: shortest safe implementation path (plan only)

1. Define an adapter for a narrowly identified Android MTP/WPD device and driver configuration. Hold one controlled device session across pre-delete inspection, exact non-recursive deletion, result collection and absence verification. Bind a validation record to stable device identity, session, adapter build/configuration and specifically prepared disposable test objects; invalidate it on reconnect or version change.
2. Resolve the selected object's PUID to exactly one current object ID in that session. Re-read ID, PUID, kind, size, per-object `CAN_DELETE` and relevant parent/relationship metadata immediately before deletion. Reject ambiguous mappings, containers, changed metadata, unavailable permission and unrelated resources. A path or filename match is insufficient. WPD object IDs can change across sessions; its Delete API accepts object IDs rather than a conditional expected-PUID/hash request. The remaining check-to-delete race requires transport-specific validation and must fail closed where it cannot be bounded. [Microsoft PUID mapping](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-getobjectidsfrompersistentuniqueids), [WPD Delete](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-delete).
3. Keep the existing importer and coordinator ordering: complete destination write, verify local SHA-256, independently re-read and hash the source, ensure source/destination hashes match, obtain explicit removal confirmation, then rehash the saved file and re-inspect the source. If any check or source read fails, retain the copy and original. Never describe completion-only Copy as verified Move.
4. Add the native write-capable path only after the above gates can be enforced. Issue one `PORTABLE_DEVICE_DELETE_NO_RECURSION` request for one object, capture per-object result codes, and never infer success from a generic command flag or `S_FALSE`. Cancel safely before the issue boundary; after issue, finish result and absence checks even if cancellation arrives. A timeout, disconnect or unknown receipt means **delete unverified**, with no automatic retry. [WPD Delete options](https://learn.microsoft.com/en-us/windows/win32/wpd_sdk/delete-object-options), [WPD Delete results](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-delete).
5. Independently re-enumerate by persistent identity on the still-reachable device/session and distinguish absent, present and unknown. Preserve the verified destination on any failed/uncertain removal. On disconnect, invalidate validation and require fresh discovery; do not treat an empty result from an unreachable device as absence.
6. Extend mock/native fixture tests for identity substitution, missing/negative permission, duplicate PUID, changed source/destination hash, cancellation at every boundary, disconnect before/after issue, `S_FALSE` and individual errors, stale sessions, uncertain absence and recovery with source retained. Only then request **separate explicit authorization** for a named Android device, prepared disposable files, destination and neighboring control objects. Validate one object at a time, confirm exact absence and unchanged neighbors, then expand device coverage before enabling Move for a validated configuration. Android's MTP API demonstrates object-handle deletion but does not itself validate this Windows adapter. [Android MTP API](https://developer.android.com/reference/android/mtp/MtpDevice).

### iPhone Move feasibility (assessment, no implementation)

The current iPhone/WPD path has generic delete-command support but lacked a usable `WPD_OBJECT_CAN_DELETE` value for each sampled object. It also lacks a writable session, exact deletion adapter and post-delete absence evidence. Therefore safe iPhone Move **cannot currently be established through this transport**. A generic WPD command and successful Copy cannot authorize deletion. [WPD object properties](https://learn.microsoft.com/en-us/windows/win32/wpd_sdk/object-properties).

An iPhone Photos asset can have multiple resources: Live Photos have still and video components; edits may retain originals, rendered versions and adjustment data. The USB-visible object may not describe the complete asset or its relationships, and iCloud Optimize Storage can keep full originals in iCloud. Deleting one WPD object could therefore leave an incomplete asset or affect an unintended representation; the exact effect on this iPhone is untested. [Apple asset resources](https://developer.apple.com/documentation/photos/phassetresource), [Apple iCloud Photos](https://support.apple.com/en-us/108782).

Feasibility gate: obtain documented per-object permission and a supported mapping from USB objects to the complete logical Photos asset, with safe deletion and independently verifiable outcome on a separately authorized disposable asset. If WPD cannot provide those guarantees, keep iPhone Copy-only and direct users to remove originals in Photos on the phone. A future iOS companion using an authorized Photos-library API could be investigated as a separate architecture; it would need its own consent, asset/resource model, pairing and end-to-end validation. No private protocol, guessed sidecar deletion or generic WPD workaround is proposed.

### Priority, dependencies and rough effort

Estimates are engineering time for one developer after access to test hardware; device/driver failures and review time can extend them.

| Priority | Task | Dependency | Estimate |
| --- | --- | --- | --- |
| 1 | Collect installed-app iPhone checklist results | User's approved media/destination for Copy | User acceptance session |
| 2 | Android read-only capability/identity survey and disposable-test design | Named Android device; no deletion yet | 1–2 days |
| 3 | Android controlled native adapter, exact object checks and typed receipts | Positive per-object evidence from step 2 | 4–7 days |
| 4 | Mock/native fault matrix and recovery coverage | Adapter implementation | 2–4 days |
| 5 | One-object disposable Android hardware validation, then broader device matrix | Separate explicit deletion authorization | 2–5 days plus device coverage |
| 6 | UI enablement only for validated Android configurations | Steps 2–5 passed | 1–2 days |
| 7 | iPhone transport/asset feasibility study | Documented deletion and asset-mapping capability, or companion design | 3–5 days investigation; implementation unestimated |

Public-beta gaps remain installed-app USB workflow completion, Android hardware acceptance, upgrade/uninstall and settings preservation, and the external HEIC launch path. Move is a separately gated future feature and must stay disabled; it is not represented as a completed public-beta capability. No code, tests, device media or installer were changed for this planning update.

---

## User-performed Windows installer and GUI acceptance — 13 November 2026

**Recommendation: READY FOR LIMITED BETA; NOT YET READY FOR PUBLIC BETA.** The user manually completed the installer and basic Windows GUI acceptance checks below and reported no errors in those checks. These are **USER-REPORTED MANUAL ACCEPTANCE PASSES**. The agent did not observe the installer or GUI; automated and earlier real-device evidence is documented separately below.

### User-reported manual acceptance passes

| Check | User-reported result |
| --- | --- |
| Installer execution | Completed successfully |
| Launch from Windows | Elio launched successfully |
| Main window | Displayed correctly |
| Localization | Russian and English worked |
| Connection assistant | Displayed correctly |
| Gallery tabs and basic navigation | Worked |
| Close and relaunch | Worked |
| Errors during these checks | None observed by the user |

The report does not include a screenshot, installer log or agent-observed GUI trace for these manual checks. “No errors” applies only to the interactions listed above.

### Passed automated and prior device checks

The earlier `flutter analyze` run was clean; 268 Flutter tests passed, 3 were skipped; native enumeration and video-frame tests, Ninja Release build, Inno Setup compile, and packaged synthetic process acceptance passed. The previously approved real-iPhone Copy and sampled large-transfer cancellation/recovery passed. The user separately reported successful Windows rendering of the retained approved HEIC. These results are distinct from the new GUI report and were not rerun for this documentation update.

### Still unverified for public beta

- Installation over an existing version, upgrade behavior, uninstall, and preservation of settings and user data. The reported successful installation does not establish these.
- USB helper access **from the installed app**, Android hardware connection and gallery refresh, physical disconnection/reconnection, and interactive photo/video viewing or Copy. Earlier packaged-helper and approved iPhone checks support those components but do not exercise this installed GUI workflow.
- Empty states, window resizing, all gallery filters, verified Copy status in the installed GUI, and Elio's external HEIC-launch button. Internal HEIC decoding remains unsupported in the tested helper environment; Windows manual rendering is a separate pass.

No failure was reported in the user-performed checks, so no code fix is indicated from this feedback. Public beta remains pending the unverified installation lifecycle and installed-app hardware/media workflows, particularly Android acceptance. Limited beta can continue with the documented HEIC and screenshot limitations and Move disabled. This update changed only `RELIABILITY_REPORT.md`; no app code, installation or phone media was touched.

---

## Interactive Windows acceptance attempt — 13 November 2026

**Recommendation: READY FOR LIMITED BETA; NOT YET READY FOR PUBLIC BETA.** The user explicitly approved installing the current Elio 1.0.0 installer and launching the installed application. No installation or GUI launch occurred: both available Windows computer-use interfaces failed before returning any app or window. The automated, package and real-iPhone results below remain valid, but they cannot substitute for interactive acceptance.

### Passed interactive checks

None in this attempt. Manual Windows HEIC rendering passed earlier by user report; it did not exercise Elio's GUI or external-launch button.

### Blocked by environment

- Reproduction: initialize `@oai/sky` and call `sky.list_apps()`, or initialize unified computer use with `cua.getState()` on this Windows desktop. Both return `Computer Use native pipe is unavailable: failed to connect native pipe: Не удается найти указанный файл. (os error 2)`. Unified computer use also reported `The browser access host is unavailable`. Neither interface returned a targetable native window.
- Interactive installer completion, installed standalone startup, main-window rendering, English/Russian switching, empty states, connection guidance, gallery navigation, packaged-helper access through the installed app, close and relaunch are therefore **unverified**. No success is inferred from the installer compile or the packaged-helper CLI checks.
- The expected install directory `C:\Users\auren\AppData\Local\Programs\Elio` was absent both before and after this attempt. No Elio uninstall registration or running Elio process was observed. No administrator prompt or system change occurred. Upgrade and uninstall were outside the user's approval and were not attempted.

### Unverified hardware behavior and limitations

No phone media operation was performed. Device connection, gallery refresh, viewing, Copy and HEIC external launch from the installed GUI remain unverified here. The approved real-iPhone Copy and cancellation evidence, manual HEIC rendering, missing internal HEIF decoder, incomplete iPhone screenshot identification, and disabled Move status remain as documented below.

### Manual acceptance needed on this desktop

1. Run `build\installer\Elio-Setup.exe` and confirm it installs to `%LOCALAPPDATA%\Programs\Elio` without an administrator request or overwrite warning. Record any exact setup error.
2. Launch Elio from the Start Menu. Confirm the main window renders with no phone, inspect empty states and connection guidance, resize it, switch English/Russian, and close and relaunch.
3. Confirm `elio_wpd.exe` is beside the installed `elio.exe`. With an explicitly approved device and media, check gallery refresh, navigation, viewer and Copy controls. Do not use Move.
4. Test HEIC external opening separately from internal decoding. Test upgrade or uninstall only after separate authorization.

This attempt changed only `RELIABILITY_REPORT.md`. The previously rebuilt installer remains at `build/installer/Elio-Setup.exe` (SHA-256 `ee6890416abfe6fff2571f53550028d8a81b2626eacb22f2f7aa5c1b26547a13`).

---

## Final Windows installer and GUI acceptance — 13 November 2026

**Recommendation at this checkpoint: READY FOR LIMITED BETA.** Package inspection and the packaged synthetic acceptance passed. Interactive installation and standalone GUI acceptance await explicit user approval. The earlier 268-pass Flutter suite and real-iPhone evidence remain the automated/hardware baseline; they were not rerun for this Windows resource-only change.

### Passed automated and package checks

- Release bundle contains `elio.exe`, `elio_wpd.exe`, Flutter engine and ICU/AOT assets, `libmpv-2.dll`, Media Kit video plugins, graphics DLLs and the secure-storage plugin. Inno Setup includes the entire Release bundle. The installer has Elio 1.0.0 metadata, an icon, a per-user install path, Start Menu shortcut, optional desktop shortcut and uninstaller registration. These are package/configuration checks, not installation evidence.
- The packaged synthetic script completed using the Dart SDK executable directly: clean/abort/clean/stall shutdowns yielded `complete`/`aborted`/`complete`/`terminated`; stalled shutdown took 2.003 s. Every case allowed a subsequent complete read. Synthetic disconnect was reported, a deliberately nonexistent device was rejected, and packaged helper `image-support` returned successfully. The WIC HEIF decoder remains unavailable to that helper.
- The earlier no-result attempt was due to this environment's `dart.bat` launcher stalling before the script ran: even `dart --version` produced no output through it. The direct SDK executable returned its version immediately and ran the unchanged acceptance script in 2.88 s. No application defect or new regression test was needed; the existing script supplies the focused process/pipe coverage. Result: `build/packaged_usb_safety_results.json`.
- Windows executable metadata had the template `com.example` company/copyright strings. `windows/runner/Runner.rc` now identifies the company as `Elio` and omits the placeholder copyright. The Ninja Release build and Inno Setup 6.7.3 compile passed. The rebuilt executable reports `CompanyName: Elio`, `ProductVersion: 1.0.0`. Installer: 27,547,718 bytes, SHA-256 `ee6890416abfe6fff2571f53550028d8a81b2626eacb22f2f7aa5c1b26547a13`.

### Interactive checks and permission boundary

- **No interactive check passed yet.** `%LOCALAPPDATA%\Programs\Elio` was absent before installation. Installer execution and installed-app launch require the user's explicit approval, requested after these package checks. No install, upgrade, uninstall, GUI launch, external HEIC app launch or phone media operation has occurred in this review.
- Upgrade/uninstall and any interaction with existing user data require separate explicit approval. The stable Inno AppId supports an upgrade path; actual upgrade, uninstall and settings preservation remain unverified. Settings and Copy history use shared preferences rather than files in the application bundle, but preservation must be observed in an interactive test.
- Clean startup without a phone, rendering/resizing, English/Russian UI, empty states, connection guidance, USB helper access from the installed app, photo/video viewing and Copy controls remain pending GUI acceptance. Hardware connection/refresh and media operations require an approved device, files and destination.

### Manual GUI checklist if interactive control is unavailable

1. Run the installer, confirm its destination and Start Menu shortcut, then launch the installed `elio.exe` without using the development bundle.
2. With no phone attached, confirm the main window, empty states and Android/iPhone connection guidance; resize the window and switch English/Russian.
3. Connect an approved phone, refresh the gallery, and check All/Photos/Screenshots/Videos/Folders, filters, thumbnails, viewer and video controls. Select media and a destination only with explicit approval.
4. Confirm verified Copy and cancellation status separately; keep Move disabled. For HEIC, distinguish Windows manual rendering, Elio's external-launch action and Elio's internal decode result.
5. Test upgrade and uninstall only after separate approval, recording whether settings and user data remain.

Artifacts: `build/windows/x64/runner/Release/`, `build/installer/Elio-Setup.exe`. Changed source: `windows/runner/Runner.rc`; changed report: `RELIABILITY_REPORT.md`. Build logs: `build/beta_gui_ninja.log`, `build/beta_gui_installer.log`.

---

## Final beta readiness review — 13 November 2026

**Recommendation: READY FOR LIMITED BETA.** The existing Copy safety implementation, approved real-iPhone cancellation/recovery evidence, 268 passing Flutter tests, clean analysis, native regressions, and rebuilt Windows Release/installer support a controlled beta. Public beta still needs interactive installation, upgrade, standalone GUI, and Android hardware acceptance. No release-relevant source defect was established in this review; application code was left unchanged.

### Verified

- **PASS — Manual external HEIC rendering in Windows:** The user opened the retained approved `IMG_0503.heic` in Explorer and reported that it displayed correctly. The 4,810,770-byte staged file matched the approved iPhone original by SHA-256 after a complete read.
- Approved real-iPhone large MOV cancellation and subsequent original reads and verified HEIC Copy passed with development and packaged Release helpers, as detailed below. The sampled cancellation points were near 1 MiB.
- Automated Flutter coverage passed for startup/widgets, connection guidance, gallery tabs and filters, grouping, navigation, viewing, selection, Show in folder, Copy/history/status, cancellation/recovery, HEIC staging/fallback, localization, and existing Wi-Fi flows. These are automated checks, not a standalone GUI walkthrough.
- Copy retains partial files privately until verification and publication; failed independent source verification is rejected, unavailable source verification is labeled completion-only, and cancellation does not publish a completed copy. Move remains disabled for real providers. Native enumeration and video-frame tests passed.

### Partially verified

- iPhone screenshot classification recognizes the 15 sampled metadata-marked screenshots; other screenshot encodings may be missed. Large-transfer cancellation/recovery is established for the approved sampled files and points, not every driver state or cancellation point.
- The HEIC fallback and shell-association error paths have automated tests. Manual Windows rendering confirms the staged file is usable, but Elio's automatic external-launch action failed with access denied in the earlier constrained session.
- Installer configuration uses a stable AppId, per-user `{localappdata}\Programs\Elio` path, Start Menu shortcut, optional desktop shortcut, and Inno Setup uninstaller. Shared preferences are stored separately from the application bundle. Actual upgrade and user-data preservation have not been exercised.

### Not verified

- Standalone Windows GUI startup without a phone, visual responsiveness and resizing, actual video playback, and end-to-end interaction with all tabs and error states.
- Interactive installer install/uninstall, upgrade over an earlier installation, shortcuts, and settings preservation. The installer was compiled but not executed in this review.
- Android hardware acceptance, new real-iPhone operations, physical disconnect during a transfer, and Elio-initiated external HEIC app launch. No new phone media operation or external application launch was performed.

### Blocking issues

- No confirmed blocker for a **limited** beta. Before a public beta, complete interactive installer/upgrade and standalone GUI acceptance, and validate at least one Android device workflow. Treat any failure there as a release blocker.

### Non-blocking limitations

- Internal HEIC decoding remains unavailable in the tested helper environment (WIC HEIF decoder missing); users can use the external-opening guidance, subject to interactive launch validation. Screenshot classification is incomplete for some iPhone formats. Move remains disabled on all real providers.

### Verification results for this review

| Check | Result |
| --- | --- |
| `flutter analyze --no-pub` | Clean, no issues |
| Full `flutter test --no-pub --concurrency=1 --reporter compact` | 268 passed, 3 skipped, 0 failed; matches baseline |
| Native enumeration/accounting and video-frame executables | Passed |
| Cancellation/recovery, HEIC staging, screenshot classification | Passed within full Flutter suite and native enumeration tests |
| Packaged Release helper `image-support` | Passed; HEIF WIC decoder still unavailable (`0x88982F8B`) |
| Packaged synthetic process/invalid-device acceptance | Prior passing result remains in `build/cancel_heic_packaged.log`; a fresh Dart script invocation produced no result and was stopped, so no new pass is claimed |
| Ninja Windows Release build/install | Passed; app, helper, Flutter assets and video DLLs present |
| Inno Setup 6.7.3 installer compile | Passed; 27,548,743 bytes, SHA-256 `6a0d4d5c1a1ccb760194a1d06a181ee310cfba0bf34a8950b737088379359d16` |
| Standard MSBuild | Not rerun; prior sandbox FileTracker access denial is recorded below |
| Standalone GUI and interactive installation | Not run |

Release bundle: `build/windows/x64/runner/Release/`. Installer: `build/installer/Elio-Setup.exe`. This review changed only `RELIABILITY_REPORT.md`; no application code or phone media was modified.

Previous verification, 12 November 2026. The sections below supersede the older acceptance status retained later in this file; the installed-app acceptance and Move roadmap at the top is the latest assessment. No phone media was created, modified or deleted. Move remains disabled on every real provider.

## Large transfer cancellation

### Confirmed root cause and changes

The earlier small-file implementation bounded the resource tail drain but could still finish Copy before native shutdown actually completed. Calling StreamIterator.cancel() from the interrupt callback, then calling it again in finally, does not reliably wait for the first pending cancellation. In the first approved large-file run, Copy returned after 0.004 seconds while the helper cleanup result was still null. A deterministic test with a gated cancellation future confirmed this lifecycle defect, including the independent source-verification phase.

The importer, internal viewer stage and external HEIC stager now retain and await the original cancellation future. Windows provider resource requests wait for pending read shutdowns. This prevents a new catalog/thumbnail/original request racing a helper that is still releasing its WPD session.

Native cancellation still drains/discards at most 1 MiB of a short remaining resource tail. A larger/incomplete tail requests WPD Cancel, releases the stream/resources, releases content, then closes the device. Separate exit codes report clean EOF/drain versus bounded abort. Abort means the resource was not fully drained; it does not mean the phone original was changed or the driver has necessarily failed. WPD cancellation applies to the helper's session. [Microsoft WPD Cancel](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledeviceresources-cancel).

Signaling plus graceful exit has a two-second deadline; forced termination has a further one-second observation deadline. The previous unbounded post-kill wait was removed. An unresponsive read helper blocks further resource operations until its exit is observed, rather than allowing overlapping USB sessions. A racing disconnect error cannot turn an explicit cancellation into a successful or ordinary failed copy. The localized cancellation message gives unlock/reconnect/refresh guidance if media cannot be read; no endless recovery retry was added.

Partial files remain inside the importer's private .elio-copy-* directory and are never published as completed copies. Cancellation before publication cleans them up. Existing completed copies survive batch cancellation. Independent source and destination SHA-256 guarantees remain in place. There is no source-delete path in Copy.

### Approved real-iPhone evidence

The user explicitly selected IMG_0925.MOV (52,736,143 bytes), IMG_0503.HEIC (4,810,770 bytes), and the existing destination `C:\Users\auren\Documents\Local-Projects\elio\build\acceptance_copies`. Before that selection, only native metadata enumeration was used to list choices; automatic PNG-original inspection was bypassed. No other personal media was used for resource tests.

| Check | Development helper | Fresh Release helper |
| --- | --- | --- |
| Large MOV cancelled after | 1,048,576 bytes | 1,048,576 bytes |
| Cancellation including acknowledged shutdown | 0.264 s | 0.276 s |
| Helper result | Bounded abort | Bounded abort |
| Remaining destination/partial entries | 0 | 0 |
| Refreshed catalog / persistent identity set | 996 / unchanged | 996 / unchanged |
| Approved HEIC thumbnail | 12,923 bytes | 12,923 bytes |
| Subsequent approved HEIC original read | Complete | Complete |
| Subsequent HEIC Copy | Independently verified | Independently verified |
| Destination/source hashes | Matched | Matched |
| Unlock/reconnect required | No | No |

The HEIC source SHA-256 was `e8a7d0f924cf7e04c8e7127a3ea834fae0f261942fb0c130a1dc3be13bb92f9d`. The real internal viewer subsequently loaded this approved original, offered its decoder fallback, and returned to the prior route. All cancelled-transfer temporary directories and subsequent Copy test outputs were cleaned up. Real device disconnection during an active transfer was simulated in fixtures, not physically induced during this acceptance run.

This validates early cancellation of the selected approximately 50.3 MiB MOV on this iPhone/driver configuration, including the abort path beyond the 1 MiB drain budget. It does not guarantee every device, arbitrarily large resource, stalled kernel driver or connection state. Forced-kill recovery was tested with a synthetic helper; actual hardware did not require forced termination. Native read sessions remain GENERIC_READ.

Evidence: `build/large_transfer_hardware_waited.log`, `build/large_transfer_packaged_hardware.log`, `build/large_transfer_hardware.json`, `build/large_transfer_acceptance.dart`.

## HEIC findings and changes

The approved HEIC staged at exactly 4,810,770 bytes. Independent USB reads and the local staged file had the same SHA-256. This establishes complete, consistent transport/staging for that resource, not visual or forensic correctness of the original image.

The actual internal viewer/headless codec failed with **Exception: Invalid image data**. An offline helper diagnostic could not instantiate the WIC HEIF decoder: **0x88982F8B / WINCODEC_ERR_COMPONENTNOTFOUND**. Windows nevertheless reported a HEIC application association. The codec is unavailable in the tested helper context; this is not proof that every Windows app or an unrestricted interactive process lacks HEIC support. Flutter's documented guaranteed image formats do not include HEIC. [Flutter decoding support](https://api.flutter.dev/flutter/dart-ui/instantiateImageCodec.html), [Windows HEIF extension codec](https://learn.microsoft.com/en-us/windows/win32/wic/heif-codec).

There is no evidence of an incomplete USB resource causing this failure. The user's subsequent manual Windows rendering establishes that the retained approved copy is renderable there. No native full-resolution decoder, conversion dependency, codec installation or pixel-format guess was introduced. Genuine HEIC internal decoding therefore remains **unsupported in the tested helper environment**, rather than reported as fixed.

The existing internal viewer now offers **Open HEIC in an external app** after a decode failure, with existing English/Russian codec/application guidance. It reuses ExternalHeicOpenDialog and Windows' default association. The completed private viewer original is copied locally into external staging, avoiding another USB read caused by a local decoder failure. This action does not alter the global viewing preference, gallery selection, filters, or navigation position. Navigation and returning to the previous route remain available; unsupported decoding is not automatically retried forever.

External staging retains sanitized names, private directories, a size limit, cancellation, atomic partial-file publication and locked stale cleanup. It now flushes completed output and records a SHA-256 manifest. Reuse requires size and digest agreement; same-size corruption is restaged. Oversized/incomplete reads are rejected before publication, and unrelated files/links are preserved during replacement. Original HEIC bytes are retained without re-encoding or manual orientation changes. Existing orientation tests passed; the user reported that the selected full-resolution HEIC displayed correctly in Windows.

### External opening outcome

**PASS — Manual external HEIC rendering in Windows.** The user opened the retained approved `IMG_0503.heic` in Windows Explorer and reported that the image displayed correctly. The staged file is 4,810,770 bytes; its SHA-256 matched the completely read approved iPhone original. This confirms rendering in the user's Windows environment. The earlier automatic shell request failed with **Access is denied**. Elio's external-launch button remains unverified in an unrestricted interactive session. Elio's internal HEIC decode still fails because the WIC HEIF decoder was unavailable to the helper in its tested environment.

One complete, verified approved HEIC staging copy is retained under `build/acceptance_copies/.elio-heic-view-f38d64c5/`. Its exact file path is recorded in `build/heic_approved_result.json`. Other task-owned process-temp directories were removed. Recursive cleanup was rejected by automatic approval review (sandbox approval disabled); inspecting the two empty owned directories allowed safe non-recursive removal instead. No existing user files were removed.

Evidence: `build/heic_approved_acceptance.log`, `build/heic_approved_result.json`, `build/heic_external_launch.json`, and the user's manual rendering result. Native diagnostic command: `elio_wpd.exe image-support` reads no personal files. Mock shell-association success/failure tests passed; actual launch through Elio remains unverified.

## Verification and packaging

| Check | Result |
| --- | --- |
| Final flutter analyze | Clean |
| Initial cancellation/import/Move focused run | 75 passed |
| Additional cancellation/import focused run | 32 passed, before final exit-race case |
| HEIC/viewer/orientation focused run | 29 passed |
| Complete Flutter suite, serial | **268 passed, 3 skipped, 0 failed** |
| Native enumeration/PNG/classification/cancellation-order tests | Passed, including Release executable |
| Native video-frame tests | Passed, Release executable |
| Synthetic process/pipe acceptance | Clean/abort/repeated cancellation, disconnect and recovery passed |
| Synthetic stalled helper | Forced termination observed after 2.004 s |
| Packaged helper | Image diagnostic and invalid-device rejection passed |
| Packaged real-iPhone approved large-file acceptance | Passed |
| Standard flutter build windows --release | Blocked by MSBuild MSB4018 / 0x80070005 E_ACCESSDENIED |
| Ninja Windows Release | Passed, fresh app AOT/assets/helper bundle |
| Inno Setup installer | Rebuilt successfully |

New deterministic tests cover pre-chunk, mid-stream, near-EOF and verification cancellation, disconnect races, the original cancellation future, partial cleanup, repeated cancellation and verified recovery. Native callback tests verify drain/cancel/release ordering; synthetic child processes exercise the actual production Dart process/pipe adapter. These are not a low-level driver/COM leak audit. No destructive test was performed. The three existing opt-in Android/iPhone import and live thumbnail-cache cases remain skipped; separate approved iPhone tests above ran successfully.

Two intermediate HEIC widget fixtures failed due to a tooltip type assumption and an invalid tiny PNG; the fixtures were corrected, without weakening assertions. Five initial analysis findings were fixed. The full final suite passed. A supported PNG fixture with a HEIC filename tests the successful internal-image branch only; it is explicitly not genuine HEIC decoding evidence. Existing scan/screenshot, assistant, gallery, Copy/history/highlighting, toolbar, Wi-Fi, video and disabled-Move regressions passed. No Linux hardware/build verification or full standalone GUI acceptance is claimed.

Changed source files: `lib/core/usb/usb_importer.dart`, `usb_media_provider.dart`, new `usb_read_shutdown.dart`, `viewer_stage.dart`, `external_media_staging.dart`; `lib/features/usb/media_viewer.dart`, `usb_import_screen.dart`; `lib/l10n/app_localizations.dart`; `windows/runner/wpd_helper.cpp`, `resource_cancellation.h`, `media_enumeration_test.cpp`, new synthetic `usb_read_fixture.cpp`, `CMakeLists.txt`; new `test/usb_cancel_recovery_test.dart`, extended `test/external_heic_test.dart`; this report. Acceptance scripts/logs are under `build/`. No dependencies or platform directories were removed.

Release: `build/windows/x64/runner/Release/`. Installer: `build/installer/Elio-Setup.exe`, **27,548,542 bytes**, SHA-256 `3fe30778fcc8145ccd87d97922bf9aaedbee65a95c6653212e424f7e3ab14ca7`.

Final logs: `build/cancel_heic_analyze.log`, `build/cancel_heic_full_tests.log`, `build/heic_native.log`, `build/cancel_heic_packaged.log`, `build/packaged_usb_safety_results.json`, `build/cancel_heic_windows_standard.log`, `build/cancel_heic_windows_ninja.log`, `build/cancel_heic_installer.log`.

---

## Previous acceptance status (historical)

Final acceptance follow-up, 12 November 2026. The following earlier status is retained as historical evidence. No phone files were created, modified or deleted. Destructive paths were tested exclusively with mocks.

## 1. Real-device acceptance

One Apple iPhone was connected after the user unlocked it and allowed USB access. No Android phone was detected. Detection returned no phone before connection and the iPhone afterward. Following the user's unplug/reconnect, a fresh real-provider gallery automatically detected/selected the iPhone and restored media access without manual device selection. The physical unplug interval was not observed by one continuously mounted gallery; that disconnect/reconnect polling path additionally has mock widget coverage.

Three bounded read-only scans produced these current results without using the historical counts as expectations:

| Measurement | Each scan |
| --- | ---: |
| Unique/raw enumerated objects | 1,012 / 1,012 |
| Containers / visited including device root | 6 / 7 |
| Native supported / Dart accepted / catalog media | 996 / 996 / 996 |
| Photos including screenshots / videos | 963 / 33 |
| Recognized screenshots / positively marked PNGs | 15 / 15 |
| Excluded non-media / .AAE sidecars | 10 / 10 |
| Other exclusions | 0 |
| Unclassified / unavailable metadata / unprocessed | 0 / 0 / 0 |
| Duplicate / invalid references / enumeration errors | 0 / 0 / 0 |
| Persistent media identities | 996 |

Durations: **1.829 s, 1.935 s, 1.982 s**. Subsequent scans had **0 added, 0 removed, 0 changed** identities/metadata. Their within-connection digest was `e9ce784724a17fe5db0ca0879e8ed4bef49b31b311eeca092a49b590ba88d343`. It includes session-scoped folder IDs and is not a cross-reconnect guarantee. All accounting reconciled. These scans requested no thumbnails.

The live gallery acceptance now derives expected counts from the actual full provider stream instead of hardcoding 996/963/33/15. All, Photos, Videos, Screenshots, diagnostics and Reload passed, comparing persistent identity sets across refresh. Post-reconnect and final packaged-helper counts remained 996/963/33/15. The existing classifier recognized 15 explicitly capture-marked screenshots; no classifier rewrite or physical Photos-album count is claimed.

### Resource, viewer and Copy results

| Sample | Bytes | Thumbnail | Original resource | Decode/open result |
| --- | ---: | --- | --- | --- |
| PNG | 284,414 | Decoded | Exact size and independent SHA-256 match | Flutter original decode passed |
| HEIC | 731,328 | Decoded | Exact size and independent SHA-256 match | Flutter headless original decode failed |
| JPEG | 1,296,872 | Decoded | Exact size and independent SHA-256 match | Flutter original decode passed |
| MOV | 487,890 | Decoded | Exact size and independent SHA-256 match | libmpv opened paused, 300 ms duration |

The actual ViewerStage staging path and actual codecs were used. This establishes resource access and the reported decoding/opening, not manually inspected standalone viewer windows, video playback/controls, Windows HEIC extension support or an external Photos-app launch. External HEIC mock regressions passed; a real external launch remains unverified.

The actual UsbImporter copied the PNG to a newly created task-owned local directory: sourceVerified=true, published destination SHA-256 matched. A second transfer was cancelled after data arrived and left no partial file. Task-owned sample/staging files were cleaned up locally; no existing user destination file was removed.

### Confirmed cancellation regression and fix

With the previous behavior, an immediate source read after cancelling Copy failed with **Windows error 0x8007001E**, despite successful reconnection/enumeration. The old Dart cancellation path terminated the helper during a resource read. An intermediate cooperative implementation calling WPD Cancel directly reproduced the failure and was not accepted as the fix.

The final implementation sends a private cancellation signal, drains/discards at most **1 MiB** of a short remaining resource tail, then closes it normally. If that budget is exhausted or a resource fails, the helper requests WPD cancellation. Dart keeps draining helper output, suppresses cancelled stream events and allows at most **two seconds** for shutdown before terminating a stalled helper. This is bounded resource cleanup, not an enumeration delay or transfer retry. Sessions remain GENERIC_READ. WPD Cancel affects the current session, so cleanup stays within the resource-owning helper. [Microsoft WPD cancellation contract](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledeviceresources-cancel).

Verified Copy, cancellation cleanup and an immediate full-size/hash-matching reread passed with the development helper and again with the freshly packaged Release helper. This validates the sampled small PNG. Recovery after cancelling large videos, exceeding the cleanup budget or force-terminating a stalled driver remains **unverified** and may still require reconnecting. No universal cancellation-recovery guarantee is made.

Unreadable/incomplete originals now have a distinct English/Russian viewer message, separate from decode/thumbnail errors; the underlying source error is preserved for diagnostics. Existing scan lifecycle, bounded retries, generation guards, Copy protection, accounting, screenshot predicates and gallery appearance were retained.

Evidence: `build/acceptance_discovery_results.json`, `build/acceptance_discovery.log`, `build/usb_read_only_acceptance_test.dart`, `build/acceptance_resources.json`, `build/acceptance_bounded_cancel.log`, `build/acceptance_packaged.log`. Intermediate failures: `build/acceptance_after_cancel.log`, `build/acceptance_reconnected.log`, `build/acceptance_cooperative_cancel.log`.

All returned supported USB objects were accounted for. This does not prove full physical Photos-library coverage, iCloud-only originals or access to objects omitted by the driver. Enumeration does not prove original availability. Screenshot recognition remains incomplete for unsupported/stripped metadata. No Android acceptance, approved-item Copy or real Android folder/viewer/reconnection check was possible without an Android device.

## 2. Android Move readiness

**Move remains disabled for every real provider. No native delete command, writable session, production Move adapter or UI enablement was added.** WindowsUsbMediaProvider does not implement UsbValidatedMoveTransport.

The existing coordinator was extended with:

- A separate UsbExactDeletionTransport contract for one non-recursive object, without paths, child assets or implicit retries.
- Explicit per-object capability and photo/video kind gates. Unknown/unsupported permission, containers and kind mismatches fail closed despite generic command support.
- Disposable validation bound to device, stable device identity, current session and executing adapter version/configuration. Reconnect/session/version changes invalidate eligibility.
- Destination hashing and exact source identity/hash revalidation after explicit removal confirmation. The adapter must recheck identity, permission and cancellation at the irreversible command boundary.
- Typed absent/present/unknown receipts bound to the expected source/device/session. Errors or stale identity cannot become Moved.
- A provider-scoped guard against concurrent coordinator calls, duplicate persistent-identity skipping, per-item outcomes, cancellation/uncertainty batch stops and destination preservation after deletion failure.
- Result/absence checking after an issued deletion even when cancellation arrives. Issue-boundary exceptions remain unverified and never retry.
- Inspection errors overriding otherwise positive observations.

These are contracts and mock-tested coordinator behavior, not a working native Android deletion adapter. The capability enum distinguishes unsupported, reported available and unknown; reported available never means validated safe Move. No Android capability/deletion evidence was collected.

A production adapter still needs a controlled persistent WPD session, stable device binding, PUID resolution, usable per-object permission, exact non-recursive deletion/per-object results and reliable absence verification on the same reachable device/session. WPD Delete takes object IDs; it does not document a conditional delete on expected PUID/hash. The remaining check-to-delete identity race must be addressed and validated on the actual transport/device. [WPD Delete](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-delete), [WPD object/session identity](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-getobjectidsfrompersistentuniqueids).

Next gate: obtain separate explicit authorization naming the Android device and dedicated disposable files; record adapter/driver/configuration and session binding; verify exact source and destination; issue one non-recursive deletion with individual results; independently confirm absence and unchanged neighboring control objects. Exercise rejection, cancellation, disconnect and uncertainty with controlled fixtures. Creation/deletion of disposable phone files was not authorized or attempted. A capability flag or mock pass cannot satisfy this gate.

## 3. iPhone Move

Fresh read-only PNG, HEIC, JPEG and MOV inspection confirmed identity, size and persistent mapping; **CAN_DELETE remained unavailable/null for all four**. The earlier generic delete-command observation is not per-object permission. Safe deletion and reliable absence verification are not established for this configuration. This does not imply that every iPhone universally prohibits Windows deletion.

iPhone remains **Copy-only**. The existing localized interface explains unvalidated source removal and offers Copy. A new iPhone widget test explicitly checks that generic support leaves Move disabled. No companion, private API, trust bypass or phone write was introduced.

Evidence: `build/acceptance_source_inspection.json`, `build/acceptance_inspection.log`.

## 4. Final regression and packaging

| Check | Result |
| --- | --- |
| flutter analyze | No issues |
| Initial focused discovery/gallery/viewer tests | 70 passed |
| Additional focused run | 79 passed, before final two Move cases |
| Complete Flutter suite, serial | **243 passed, 3 skipped, 0 failed** |
| Move / source-inspection cases within full suite | 45 / 10 passed |
| Fresh packaged-helper real-device acceptance | Passed, including verified Copy, cancellation and immediate reread |
| Native enumeration/classification/PNG/cancellation tests | Passed, including Release executable |
| Native video-frame tests | Passed, Release executable |
| Native helper compilation | Passed with /W4 /WX |
| Standard Flutter Windows Release | Failed: MSBuild MSB4018 / 0x80070005 E_ACCESSDENIED |
| Ninja Release build/install | Passed, fresh AOT/assets/helper bundle |
| Inno Setup | Rebuilt successfully |

The three skips remain existing opt-in Android import, iPhone import and live thumbnail-cache cases. Separate acceptance exercised the actual iPhone/importer/packaged helper. The failed intermediate hardware cancellation checks above are retained; the final corrected packaged check passed. The first new Russian widget fixture lacked Flutter localization delegates and was corrected. Two initial analysis findings were corrected. No assertion or safety gate was disabled.

Headless tests log missing-plugin disk-cache/secure-storage fallbacks; these did not remove catalog objects and are distinct from actual device thumbnail errors. Existing SHA-256 Copy, history/highlighting, Wi-Fi, assistant, selection toolbar, filters, folder navigation, Show in folder, screenshots and external HEIC regressions passed. No dependencies or project platform directories were changed. Installer installation, standalone GUI acceptance and Linux native/device verification were not performed.

### Files changed in this follow-up

- USB/viewer: `lib/core/usb/usb_media_provider.dart`, `lib/core/usb/viewer_stage.dart`, `lib/features/usb/media_viewer.dart`, `lib/l10n/app_localizations.dart`.
- Move/inspection: `lib/core/usb/usb_move.dart`, `lib/core/usb/source_deletion_capability.dart`.
- Native: `windows/runner/wpd_helper.cpp`, new `windows/runner/resource_cancellation.h`, `windows/runner/media_enumeration_test.cpp`.
- Tests: `test/usb_move_test.dart`, `test/source_inspection_test.dart`, `test/media_viewer_test.dart`, `test/usb_scan_widget_test.dart`, `test/usb_iphone_test.dart`.
- `RELIABILITY_REPORT.md`; acceptance scripts/logs and build outputs under `build/`.

Release bundle: `build/windows/x64/runner/Release/`. Installer: `build/installer/Elio-Setup.exe`, **27,543,174 bytes**. SHA-256: `223260644fe2acdee56ecd1b06274a4ddef3beb984b65150b9c9710df47b6766`.

Final logs: `build/acceptance_analyze.log`, `build/acceptance_full_tests.log`, `build/acceptance_native.log`, `build/acceptance_windows_standard.log`, `build/acceptance_windows_ninja.log`, `build/acceptance_packaged.log`, `build/acceptance_installer.log`.

---

## Historical investigation (superseded status)

Follow-up verification on Windows, 12 November 2026. The following earlier report is retained as evidence. No original media was deleted, and no destructive device test was attempted.

## Stage 1 - iPhone discovery completeness

### What was confirmed and changed

The existing retry, cancellation, generation and explicit-completion machinery was retained. The earlier intermittent missing-media event was not reproduced in this session, so its exact original driver cause is not claimed as newly established.

Two additional exclusion gaps were confirmed in the code: image/video album containers were not traversed, and a recognized WPD format could be ignored when the filename/content type was missing or generic. The native classification policy now handles those cases. An empty original filename also falls back to the object's display name. Hidden flags do not filter out otherwise supported media.

Neither gap produced additional media on the connected iPhone in this run: it still returned 996 supported media objects. The important new evidence is complete accounting for the returned object tree, rather than matching media counts alone.

Native progress now accounts for unique enumerated objects, raw/duplicate references, containers, supported media, non-media exclusions, edit sidecars, unclassified objects, unavailable metadata and unprocessed objects. Dart validates the accounting and native media totals before accepting completion. Unclassified objects make enumeration incomplete. Invalid optional metadata never removes an identifiable media item.

The catalog checks identities and photo/video counts independently of gallery filters. A discrepancy produces an incomplete state and Retry. The diagnostics dialog separates accepted media, catalog entries, current visible items and unique thumbnail outcomes. Thumbnail success requires decoding, rather than merely receiving bytes. Diagnostic exports contain counts, schema availability and hashes, not filenames, device identifiers, GPS values or image contents.

Thumbnail requests pause during enumeration and screenshot metadata inspection. They resume after completion, failure or cancellation, except while Copy is active. Existing bounded enumeration retries, cancellation, stale-result guards, Copy protection and indeterminate progress remain in place.

### Real-device results

The following results were identical in all three final scans:

| Pipeline stage | Count |
| --- | ---: |
| Objects returned by WPD enumeration | 1,012 |
| Container objects | 6 |
| Containers visited, including device root | 7 |
| Supported media emitted by native helper | 996 |
| Media accepted by Dart | 996 |
| Media in catalog | 996 |
| Photos, including recognized screenshots | 963 |
| Videos | 33 |
| Excluded edit sidecars (.AAE) | 10 |
| Other non-media exclusions | 0 |
| Unclassified / metadata unavailable / unprocessed | 0 / 0 / 0 |
| Duplicate / invalid object references | 0 / 0 |
| Enumeration errors | 0 |
| Visible with All and no origin filters | 996 |
| Recognized screenshot subset | 15 |

Scan durations were **2.358 s, 2.374 s and 1.984 s**, including screenshot metadata inspection. All 996 media supplied persistent IDs. The final scans had identical identity sets and metadata: **0 added, 0 removed, 0 changed**. Their catalog SHA-256 was `bcde765ca1d2d1ac8d1a665879c12b88ff6415f74b138cdc93745bcfbdc0f288`.

These scans requested no thumbnails, so thumbnail results are recorded as not measured, rather than inferred from the 996 media count. A separate live widget test loaded the real provider, verified All (996), Photos (963), Videos (33), Screenshots (15), visible screenshot cards and the diagnostics dialog.

Evidence: `build/discovery_stage1_results.json`, `build/discovery_completeness_results.json`, `build/final_device_scans.log`, `build/iphone_packaged_acceptance.log`.

### Guarantees and limits

Every returned supported object was represented in the final catalog. All 1,012 returned objects were accounted for. There is no independent authoritative total for all media the device could expose, and no physical Photos-library total was obtained. A WPD driver could omit objects or report premature successful EOF; Elio cannot infer objects never returned by that transport.

The digest includes session-scoped folder IDs and is not a cross-reconnect identity guarantee. An earlier pre-reconnect digest differed. The identical identity/metadata result applies to the final three scans in one connection.

Cached enumeration continued to be available during intermediate device-access/read errors. Original-resource availability therefore must not be inferred from a completed enumeration. Unlocking/reconnecting restored successful reads. No promise is made for iCloud-only originals, hidden/restricted assets or any content not exposed over USB.

## Stage 2 - iPhone screenshot recognition

### Actual metadata examined

The prior implementation examined WPD names/folders but not embedded capture tags. The provider's normal object schema exposed names, original names, parent/container identity, content type, format, size, persistent identity and creation/modification dates. No Photos album or screenshot-subtype property appeared in the advertised schema.

Read-only inspection queried all advertised properties on PNG, HEIC, JPEG and MOV samples. The three additional documented values CAN_DELETE, media width and media height were requested explicitly, despite not being advertised. They returned unavailable/VT_ERROR (`0x80070490`), rather than usable values. Their mere existence in the WPD API was not treated as availability on this iPhone.

Embedded metadata was examined in **all 15 PNGs**, **4 HEIC camera samples** and **2 JPEG camera samples**. The PNGs contained explicit Screenshot capture tags. The HEIC/JPEG samples contained camera model, lens, exposure and Apple MakerNote metadata and no Screenshot user comment. PNG dimensions were examined (828 x 1792) but are not classification evidence. PNG eXIf and iTXt chunks were observed; no XMP/text-content heuristic is used in production. GPS/tag values and image contents were not written to diagnostic records.

### Implemented classification

A positive embedded-metadata result requires all of:

1. An Apple mobile device and an actual PNG resource with supported EXIF metadata.
2. EXIF UserComment exactly equal to Screenshot.
3. ImageDescription exactly equal to Screenshot.
4. No conflicting camera model, lens, exposure, aperture, focal-length or ISO tags.

Both explicit capture tags were present in the 15 PNGs recognized on the connected phone. A format, portrait orientation, matching screen dimensions, iOS software tag or missing camera metadata alone never identifies a screenshot. Metadata is editable; this is conservative capture-marker recognition, not forensic proof or PhotoKit album membership.

Existing explicit filename/folder detection remains, including Android behavior. The same predicate drives screenshot counts and filters, and metadata-marked screenshots have consistent origin filtering. They remain included in Photos and All.

### Transport handling and bounds

Enumeration finishes and its helper exits before optional PNG reads start. Each metadata helper opens a separate read-only session, resolves the persistent ID in that session and checks it before accessing the resource. Optional failures retain the normal photo. PNG rows are preserved even if enumeration ends with an error. Stalled metadata helpers are cancellable.

The native parser retains at most a 128 KiB prefix and 64 KiB of TIFF metadata, verifies the EXIF chunk CRC and never uses pixels to classify. Device experiments showed problems with short resource reads/access-state changes, so the helper completes a bounded PNG transfer and discards the remaining pixels instead of leaving an early-ended resource read. The 15 PNGs totalled 27,763,468 bytes.

Automatic checks are limited to PNGs of at most 16 MiB and 64 MiB of candidate resources per scan. Two consecutive transport failures stop further optional requests. TIFF offsets, field lengths, recursion/cycles and decoded-data volume are checked before invoking the existing EXIF library. Unsupported vendor blocks, oversized or corrupt metadata remain unclassified. No new dependency was added.

### Real result and unresolved cases

**The real iPhone provider and catalog now recognize 15 metadata-marked screenshots with generic IMG filenames.** The live widget test also passed against the freshly packaged Release helper, displaying Screenshots (15) and 15 items in that filtered view. Individual assets were not manually compared with the iPhone's Photos album.

This is incomplete screenshot recognition. HEIC/HDR screenshots, stripped/edited tags, different capture encodings, inaccessible resources and items outside inspection bounds can remain ordinary photos. No count of the physical Screenshots album is claimed. The tab remains available, and English/Russian UI explicitly says that some iPhone screenshots cannot be identified over USB. The screenshot view keeps space for media on smaller windows.

An optional future, user-authorized PhotoKit export/manifest could supply screenshot subtypes for richer matching. No companion app, private API, jailbreak or security bypass was introduced. [Apple PhotoKit screenshot subtype](https://developer.apple.com/documentation/photos/phassetmediasubtype/photoscreenshot?language=objc).

Evidence: `build/iphone_embedded_metadata_results.json`, `build/iphone_capture_tags.json`, `build/screenshot_metadata_tests.log`, `build/iphone_packaged_acceptance.log`.

## Stage 3 - Safe Move feasibility

**Move remains disabled for every real provider/device. Copy has no deletion side effect.** No deletion command or writable USB session was added, and the Windows provider does not implement UsbValidatedMoveTransport.

### Non-destructive implementation

Added a typed, read-only source-inspection interface and native inspect command. They check current object/persistent identity, reported size, object kind, persistent-ID mapping and the actual per-object delete property. Schema/availability information is redacted for diagnostics. Missing identity, changed size, containers, unavailable values and helper errors fail closed when considering further validation. These observations cannot enable Move.

Original and thumbnail reads now resolve and revalidate available persistent IDs in the session performing the read. The existing SHA-256 copy/source/destination verification implementation was left unchanged. Two independent real reads of one PNG and one HEIC matched their reported sizes and SHA-256 values. This verifies source reads; no new real-device destination-copy test was performed.

### Android

Android MTP and WPD expose deletion APIs in principle. A real adapter would still need suitable permissions, exact object identity, non-recursive deletion, per-object result handling and reliable absence verification in a controlled session. There was no connected Android device or explicitly authorized disposable-file validation, so no Android Move provider was enabled. [Android MTP deletion](https://developer.android.com/reference/android/mtp/MtpDevice#deleteObject(int)), [WPD deletion semantics](https://learn.microsoft.com/en-us/windows/win32/api/portabledeviceapi/nf-portabledeviceapi-iportabledevicecontent-delete).

### iPhone

The iPhone reports generic delete-command support, but it did **not** expose a usable CAN_DELETE value for sampled PNG, HEIC, JPEG or MOV objects, even when explicitly requested. Persistent identity and size checks succeeded; deletion permission and safe deletion/absence confirmation were not established. Unknown is not reported as false or as permission to delete. [WPD object-property definitions](https://learn.microsoft.com/en-us/windows/win32/wpd_sdk/object-properties).

There is no claim that every iPhone universally prohibits Windows deletion. This configuration remains unvalidated and Copy-only. USB access/trust restrictions are respected.

### Safety evidence

The existing coordinator's 24 mock tests still pass. Nine additional inspection tests cover missing identity, size mismatch, unavailable/negative delete properties, containers, mapping failures and preserved errors. The coordinator was left unchanged: verification must precede confirmation/removal; exact source identity must be revalidated; uncertain deletion must not retry; copied destinations must survive deletion failure; Moved requires confirmed absence.

These are mock/control-flow guarantees, not hardware deletion evidence. A production adapter, stable device/session binding, explicit authorization and disposable test media are still required before any real Move enablement. Copy and the localized disabled-Move explanations remain available.

Evidence: `build/move_feasibility_tests.log`, `build/source_move_feasibility.json`, `build/source_read_verification.json`.

## Stage 4 - Regression and packaging

| Check | Result |
| --- | --- |
| Flutter analysis | No issues |
| Complete Flutter suite, final serial run | 217 passed, 3 skipped, 0 failed |
| Additional real-iPhone widget acceptance | Passed, including packaged Release helper |
| Native media enumeration/classification/PNG regression executable | Passed |
| Native video-frame regression executable | Passed |
| Native helper compilation | Passed with /W4 /WX |
| Standard Flutter Windows Release build | Attempted; MSBuild FileTracker blocked by sandbox access permissions |
| Previously validated Ninja Release workflow | Passed, fresh AOT/assets/plugins/helper bundle |
| Inno Setup installer | Rebuilt successfully from that bundle |

One intermediate parallel full-suite run failed the existing TLS send widget test. It passed independently; the final complete suite passed with concurrency=1. No TLS/product code or test assertion was changed to obtain that result.

The three skipped tests are the existing opt-in Android USB import, iPhone USB import and live thumbnail-cache cases. Separate non-destructive iPhone scans, metadata reads, source-hash checks and real-provider widget acceptance were performed. The headless widget environment does not register the path_provider disk-cache plugin; its fallback logged cache-plugin messages without losing catalog/media items. Installer installation and a standalone GUI launch were not performed.

Existing verified Copy, connection assistant, Android classification, tabs/origin filters, Show in folder, history/highlighting, external HEIC opening, Wi-Fi transfers, toolbar and cancellation implementations were preserved; their available automated regressions passed. Linux USB discovery remains unsupported by the existing platform selection, and no Linux native build/device verification is claimed.

### Changed source files

- Native: `windows/runner/wpd_helper.cpp`, `windows/runner/media_object_policy.h`, `windows/runner/png_exif_probe.h`, `windows/runner/media_enumeration_test.cpp`, `windows/runner/CMakeLists.txt`.
- Dart: `lib/core/usb/usb_media_provider.dart`, `lib/core/usb/media_catalog.dart`, `lib/core/usb/iphone_screenshot_metadata.dart`, `lib/core/usb/source_deletion_capability.dart`, `lib/features/usb/usb_import_screen.dart`, `lib/l10n/app_localizations.dart`.
- Tests: `test/usb_pipeline_counts_test.dart`, `test/usb_scan_widget_test.dart`, `test/iphone_screenshot_metadata_test.dart`, `test/iphone_screenshot_test.dart`, `test/usb_iphone_test.dart`, `test/source_inspection_test.dart`.
- Report: `RELIABILITY_REPORT.md`. Acceptance scripts/logs and build-cache work are under `build/`.

### Deliverables

- Release app: `build/windows/x64/runner/Release/elio.exe` with its companion files.
- Installer: `build/installer/Elio-Setup.exe` (27,543,810 bytes).
- Installer SHA-256: `b21626345f78068f96e48ade26c0a10f73bc09640b36c2b0a7c210c3c44cd665`.
- Final logs: `build/completeness_final_analyze.log`, `build/completeness_full_tests.log`, `build/native_final_verification.log`, `build/completeness_windows_standard.log`, `build/completeness_windows_ninja.log`, `build/completeness_installer.log`.

No original phone media, user data or project platform directory was deleted.
