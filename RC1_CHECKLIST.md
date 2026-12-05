# Elio 1.0.0 — Release Candidate 1 (RC1) Verification Checklist

This document specifies the validation procedure for Elio 1.0.0 RC1 prior to final release stamping.

---

## 1. Automated Verification Baseline (Passed)

The following invariants have been verified by the automated test suite (`flutter test`, 365 passing tests) and static analysis (`flutter analyze --no-pub`, 0 issues):

- [x] **Static Analysis:** Zero errors, warnings, or lints across all Dart code.
- [x] **Iconography:** 100% FluentIcons across all modules (`fluentui_system_icons`), zero `Icons.*` in `lib/`.
- [x] **Incoming Transfers Area:** Compact summary on main view, zero unlimited row growth.
- [x] **Transfer History:** Bounded FIFO in-memory store (max 100 sessions), lazy batch list view, file details (SHA-256, size, errors).
- [x] **Batch Protocol:** Single batch authorization consent, media ID sequence binding, 60-minute expiration check.
- [x] **Destination Safety:** Collision-safe non-overwriting rename loop, automatic staging cleanup (`cleanStaleCompanionStaging`).
- [x] **Integrity:** SHA-256 calculated on disk and verified before publishing; invalid or partial files discarded immediately.
- [x] **Move Invariant:** Move, deletion, and trash functionality permanently disabled across Android and iPhone USB.

---

## 2. Required Physical-Device Verification Checklist

Perform these tests on physical Windows hardware (Windows 10/11 x64) and a physical Android device (Android 11+):

### A. Windows Installation & Upgrade
- [ ] **Clean Install:** Run `Elio-Setup.exe` on a machine without Elio. Verify it installs to `%LOCALAPPDATA%\Programs\Elio`, creates Start Menu and optional Desktop shortcuts, and launches without admin elevation.
- [ ] **Upgrade Install:** Install a previous build, configure custom settings (accent color, paired devices, destination directory), then run `Elio-Setup.exe` 1.0.0 RC1. Verify:
  - Installer detects running instance and closes it gracefully (`CloseApplications=yes`).
  - Existing settings, paired certificates, and trusted devices in `%APPDATA%` and Credential Manager remain completely intact.
  - No user data or received files are deleted.
- [ ] **Uninstall:** Uninstall from Windows Settings -> Installed apps. Verify application binary is removed while leaving user documents intact.

### B. Android Installation
- [ ] **Sideload APK:** Install `app-debug.apk` (or locally signed release APK) via `adb install` or device package installer.
- [ ] **Permissions:** Launch Elio. Verify it requests only Photo/Video media access (Android 13+ granular media or Android 11-12 read external storage). Confirm no contacts, phone, location, or SMS permissions are requested.
- [ ] **Branding:** Verify app icon and launcher title display as **Elio**.

### C. Pairing and Copy
- [ ] **mTLS Pairing:** Navigate to Pairing screen on both Windows and Android. Complete pairing via PIN code.
- [ ] **Fingerprint Verification:** Verify certificate fingerprint matches between the two devices.
- [ ] **Single Batch Approval:** Select a batch of 5+ photos and videos on Android and initiate transfer. Verify Windows displays exactly **one** batch approval dialog with correct device name and file count.
- [ ] **Live Progress:** Confirm transfer progress card displays real-time MB/s throughput, smooth progress bar, and estimated time remaining (ETA).

### D. Large-Video Transfer
- [ ] **High Bitrate / 4K Video:** Transfer a video file > 1 GB.
- [ ] **Memory Consumption:** Monitor memory usage on Windows and Android during streaming. Verify memory remains stable and streaming uses constant bounded buffer size without Out-Of-Memory errors.
- [ ] **Playback:** Open the received video in Windows Media Player or Elio viewer to verify smooth playback without corruption.

### E. Network Interruption & Recovery
- [ ] **In-Flight Disconnect:** Disable Wi-Fi on Android while transferring a large video.
- [ ] **Cleanup:** Confirm Windows detects disconnect, cleanly deletes the partial staging file in `.elio-companion-*`, and does not leave orphaned corrupted files in the destination folder.
- [ ] **Main Screen Summary:** Confirm Windows surfaces the failure gracefully in the recent batch summary.
- [ ] **Retry:** Reconnect Wi-Fi and retry the transfer. Confirm the file transfers and verifies successfully.

### F. Destination Collision Avoidance
- [ ] **Duplicate Transfer:** Transfer the same photo twice to the same destination folder.
- [ ] **Non-Destructive Write:** Verify the second transfer automatically resolves the name collision with a unique prefix (e.g. `<id>-photo.jpg`) rather than overwriting or erroring out.

### G. iPhone USB Copy (If Hardware Available)
- [ ] **Read-Only Media Enumeration:** Connect iPhone via USB and confirm trust dialog.
- [ ] **Selection & Copy:** Select and copy photos/videos. Verify verified copies appear in target folder.
- [ ] **Source Untouched:** Verify original photos on iPhone remain untouched and Move/Delete options are completely absent.

---

## 3. Known Limitations

1. **AP Isolation on Guest/Corporate Networks:** If the Wi-Fi router isolates clients from each other, automatic mDNS peer discovery may fail. Users should connect to a private Wi-Fi network or use direct Wi-Fi hotspot / manual IP entry.
2. **Transfer History Session Scope:** The redesigned transfer history stores up to 100 sessions in memory during the active application run; session logs reset when the Windows application is fully closed.
3. **Android Release Signing:** The production release APK requires the owner's private signing keystore (`key.properties`). The build produced in this environment uses the local test signing configuration.

---

## 4. Rollback Procedure

If critical regressions occur during real-device testing of RC1:

1. **Windows Desktop:**
   - Terminate `elio.exe`.
   - Run previous installer build (`Elio-Setup-0.9.x.exe`) to roll back executable binaries.
   - User configuration in `%APPDATA%` is backward compatible with 0.9.x.
2. **Android Companion:**
   - Uninstall RC1 APK (`adb uninstall com.example.elio`).
   - Reinstall previous baseline APK (`adb install elio-0.9.x.apk`).
   - Re-pair devices to generate fresh peer certificates.
