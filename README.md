[English](README.md) | [Русский](README.ru.md)

<p align="center"><img src="docs/assets/icon.png" alt="Elio icon" width="128"></p>
<h1 align="center">Elio</h1>
<p align="center">Private photo and video transfer from your phone to your PC, with no cloud.</p>

---

Elio transfers photos and videos from a phone to a Windows PC privately, without any cloud. Version 1.0.0 targets Windows and Android.

| Platform | Role |
| --- | --- |
| Windows (x64) | Receiver, USB gallery and copier |
| Android 11+ (API 30) | Companion that sends from the phone |
| iPhone | Source for USB Copy only (no app on the phone) |

Android application ID: `io.github.auren0.elio` (changed from the development ID `com.example.elio`; this is a new app to Android, so the old build is not updated and **devices must be paired again**).

<!-- Uncomment after adding the files listed in docs/screenshots/README.md.
## Screenshots

<table align="center">
  <tr>
    <td align="center"><img src="docs/screenshots/gallery-windows.png" alt="USB gallery on Windows" width="480"><br>USB gallery on Windows</td>
    <td align="center"><img src="docs/screenshots/picker-android.png" alt="Media picker on Android" width="300"><br>Media picker on Android</td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/pairing.png" alt="Pairing" width="300"><br>Pairing</td>
    <td align="center"><img src="docs/screenshots/move-dialog.png" alt="Move confirmation" width="300"><br>Move confirmation</td>
  </tr>
</table>
-->

## Ways to transfer

- **Wi-Fi Copy and Move (Android phone to Windows).** Both devices must be on the same local network and paired once. Copy never changes the phone. Move copies first and trashes the phone originals only after the PC has re-checked them (see below).
- **USB Copy (iPhone and Android to Windows).** Read-only. The PC reads the phone through Windows Portable Devices (WPD) with a bundled helper, shows a gallery, and copies the selected items with SHA-256 verification. Nothing on the phone is written or deleted.
- **iPhone Move is not available.** Over USB (PTP/WPD) a delete is immediate and irreversible, iCloud-optimized photos show up as if they were local, and there is no iOS companion app or `ios/` project that could verify the copy and show a platform confirmation. iPhone USB is copy-only by design.

## Companion protocol v3

- **Pairing:** TCP 49328. Both screens show the same 10-character code; each side proves possession of its private key and the peer certificate is saved in secure storage. There is no automatic discovery: the phone enters the PC's IPv4 address.
- **Transfer:** TCP 49329, mutual TLS with the exact paired certificate pinned, one connection per file, a fresh 32-byte challenge on every connection.
- **Approval:** one approval on the PC for a batch of up to 50 files. The PC writes into a private `.elio-companion-*` folder, verifies byte count and SHA-256, re-hashes the saved file, publishes it under a unique name and only then acknowledges. Existing files are never overwritten.
- Details, firewall rule and acceptance steps: [ANDROID_COMPANION.md](ANDROID_COMPANION.md).

## Move (Android, over Wi-Fi)

1. Choose up to **50 files** and confirm the Move dialog. More than 50 is refused before anything is copied.
2. Each file is copied and verified as in Copy. For Move the PC returns a signed receipt (valid one hour).
3. **PC re-check:** the phone asks the PC over the same mutual TLS to re-hash every copy. The PC locks the copies against write, rename and delete, answers `ok`, `missing`, `changed` or `unavailable`, and holds them until the phone signals that the system dialog is finished. Any answer other than `ok`, or an unreachable PC, cancels the whole Move.
4. The phone verifies each original (id, name, size, modification generation) and asks Android to move them to the **trash** through the system confirmation dialog. Nothing is deleted permanently; items stay recoverable from the Android trash for about 30 days.
5. A persistent journal on the phone records each Move; on the next start Elio reconciles unfinished operations with MediaStore and tells the user the outcome. It never deletes or retries on its own.

Move needs a current Elio on the PC; an older PC build closes the connection and the Move is cancelled.

## Install

- **Windows:** run `Elio-Setup.exe` (per-user, no administrator rights, installs to `%LOCALAPPDATA%\Programs\Elio`). See [windows/INSTALLER.md](windows/INSTALLER.md).
- **Android:** install the signed release APK. Elio asks only for photo and video access (including their location metadata) and network access.

## Build

Install Flutter stable (developed with 3.47.9), then:

```powershell
flutter pub get
flutter analyze
flutter test
flutter build windows --release
flutter build apk --release
```

- Release APK signing reads `android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). The file and keystores are ignored by git; without the file a release build stops with an error instead of falling back to the debug key.
- The Windows installer is built with Inno Setup 6: `ISCC windows\installer.iss`.
- `linux/` exists from the Flutter template but is not built, tested or supported.

## Security notes

Device identities are per-install RSA keys with self-signed certificates, stored with `flutter_secure_storage`. The private key is exportable (Dart's TLS API takes key bytes), so this is encrypted platform storage, not hardware-backed. The certificates and keys in `test/fixtures/tls` are public test fixtures and must never be used outside tests.

## Status

Automated tests cover the protocol, Move safety and the USB pipeline. Real-device acceptance for the Android companion and Move is tracked in [RC1_CHECKLIST.md](RC1_CHECKLIST.md); results and reliability notes are in [RELIABILITY_REPORT.md](RELIABILITY_REPORT.md).
