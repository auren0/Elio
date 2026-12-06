# Elio 1.0.0 — Release Verification Checklist

This document specifies the validation procedure for Elio 1.0.0 prior to release. Android application ID: `io.github.auren0.elio`; every box in section 2 is still open.

---

## 1. Automated Verification Baseline (Passed)

The following invariants have been verified by the automated test suite (`flutter test`, see the counts recorded in RELIABILITY_REPORT.md) and static analysis (`flutter analyze --no-pub`):

- [x] **Static Analysis:** No errors or warnings; see RELIABILITY_REPORT.md for the info-level count.
- [x] **Iconography:** 100% FluentIcons across all modules (`fluentui_system_icons`), zero `Icons.*` in `lib/`.
- [x] **Incoming Transfers Area:** Compact summary on main view, zero unlimited row growth.
- [x] **Transfer History:** Bounded FIFO in-memory store (max 100 sessions), lazy batch list view, file details (SHA-256, size, errors).
- [x] **Batch Protocol:** Single batch authorization consent, media ID sequence binding, 60-minute expiration check.
- [x] **Destination Safety:** Collision-safe non-overwriting rename loop, automatic staging cleanup (`cleanStaleCompanionStaging`).
- [x] **Integrity:** SHA-256 calculated on disk and verified before publishing; invalid or partial files discarded immediately.
- [x] **Move Invariant:** iPhone and USB Move do not exist. Android Move runs only over Wi-Fi: signed PC receipt, PC re-check that locks the copies, Kotlin source check, system trash dialog, persistent journal; at most 50 files; no permanent deletion.

---

## 2. Required Physical-Device Verification Checklist

Perform these tests on physical Windows hardware (Windows 10/11 x64) and a physical Android device (Android 11+):

### A. Windows Installation & Upgrade
- [ ] **Clean Install:** Run `Elio-Setup.exe` on a machine without Elio. Verify it installs to `%LOCALAPPDATA%\Programs\Elio`, creates Start Menu and optional Desktop shortcuts, and launches without admin elevation.
- [ ] **Upgrade Install:** Install a previous build, configure custom settings (accent color, paired devices, destination directory), then run `Elio-Setup.exe` 1.0.0. Verify:
  - Installer detects running instance and closes it gracefully (`CloseApplications=yes`).
  - Existing settings, paired certificates, and trusted devices in `%APPDATA%` and Credential Manager remain completely intact.
  - No user data or received files are deleted.
- [ ] **Uninstall:** Uninstall from Windows Settings -> Installed apps. Verify application binary is removed while leaving user documents intact.

### B. Android Installation
- [ ] **Sideload APK:** Install the signed `app-release.apk` (`io.github.auren0.elio`) via `adb install -r` or the package installer. Verify `apksigner verify --print-certs` shows the release key, not the Android Debug certificate. The old `com.example.elio` build is a different app: uninstall it and pair again.
- [ ] **Permissions:** Launch Elio. Verify it requests only Photo/Video media access (Android 13+ granular media or Android 11-12 read external storage). Confirm no contacts, phone, location, or SMS permissions are requested.
- [ ] **Branding:** Verify app icon and launcher title display as **Elio**.

### C. Pairing and Copy
- [ ] **mTLS Pairing:** Navigate to Pairing screen on both Windows and Android. Complete pairing by comparing the 10-character code on both screens.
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

### G. Android Move (owner-approved test files only)
- [ ] **Move 2–3 files:** confirm the in-app dialog, check the copies on the PC (SHA-256), confirm Android's system dialog. Originals must be in the Android trash, not deleted.
- [ ] **Decline / cancel:** decline the system dialog; originals stay, PC copies stay.
- [ ] **PC re-check:** stop the receiver (or delete/modify a copy) after the copy but before the system dialog; the whole Move must be cancelled and nothing trashed.
- [ ] **Journal:** kill the app while the system dialog is open and reopen it; the outcome is reported and nothing new is trashed.
- [ ] **Limit:** 51 files are refused before anything is copied.
- [ ] **Older PC build:** a PC running an older Elio closes the connection and the Move is cancelled.

### H. iPhone USB Copy (If Hardware Available)
- [ ] **Read-Only Media Enumeration:** Connect iPhone via USB and confirm trust dialog.
- [ ] **Selection & Copy:** Select and copy photos/videos. Verify verified copies appear in target folder.
- [ ] **Source Untouched:** Verify original photos on iPhone remain untouched and Move/Delete options are completely absent.

---

## 3. Known Limitations

1. **AP Isolation on Guest/Corporate Networks:** There is no automatic discovery; the phone connects to the PC's IPv4 address. If the Wi-Fi router isolates clients from each other, pairing and transfer fail. Use a private network or a hotspot.
2. **Transfer History Session Scope:** The redesigned transfer history stores up to 100 sessions in memory during the active application run; session logs reset when the Windows application is fully closed.
3. **Android Release Signing:** The release APK is signed with the owner's key from `android/key.properties` (git-ignored). Losing that key means updates cannot be installed over existing installs; keep a backup outside the repository.
4. **iPhone Move** is not available (see ANDROID_COMPANION.md); the repository has no iOS project.

---

## 4. Rollback Procedure

If critical regressions occur during real-device testing:

1. **Windows Desktop:**
   - Terminate `Elio.exe`.
   - Run previous installer build (`Elio-Setup-0.9.x.exe`) to roll back executable binaries.
   - User configuration in `%APPDATA%` is backward compatible with 0.9.x.
2. **Android Companion:**
   - Uninstall the APK (`adb uninstall io.github.auren0.elio`).
   - Reinstall the previous APK signed with the same key (`adb install elio-0.9.x.apk`); an APK signed with a different key cannot be installed over it.
   - Re-pair devices to generate fresh peer certificates.
