# Android companion: Copy and Move (protocol 3)

## Scope and transport

The Android build of Elio is the companion. It supports Android 11 (API 30) and newer. The phone selects images and videos from MediaStore. It never accepts a URI from the network or Dart for reading: Android keeps a private table of selected, random item tokens and only its `stage(token)` method can open one of those URIs. Copy never writes to the phone. The only call that changes the phone is Move's `MediaStore.createTrashRequest`, described in the Move section; there is no permanent-delete call. iPhone Move is not available.

This implementation requires a local IP connection. Pairing uses TCP port 49328 and the read-only companion receiver defaults to TCP port 49329. Devices must be on a mutually reachable local network (or an independently configured IP route). USB-only transfer is **not implemented**. An attached USB cable by itself does not carry this protocol; no ADB port forwarding claim is made.

Elio reuses its existing explicit two-device pairing: both people compare a ten-character code, each endpoint proves possession of its private key, and peer certificates are saved in secure storage. Each transfer uses mutual TLS with an exact pinned peer certificate. A receiver only opens after its user selects a paired peer and an existing destination directory. It asks for a second approval on every offered item, showing the phone URI, name, size, and destination. The phone user must select and send; pairing alone does not expose media. The native bridge asks for Android's normal read media permission (`READ_EXTERNAL_STORAGE` on API 30–32; image/video and selected-visual access on newer Android). It requests neither all-files access nor media-management access.

## Exact identity and wire sequence

One gallery selection creates a random 256-bit session ID and expires after ten minutes. Each selected item gets a different random 256-bit token. The phone binds that token to its exact `content://media/...` URI, volume, `_ID`, `GENERATION_MODIFIED`, MediaStore version, type, displayed name, and size. The gallery is bounded to 500 recent images and 500 recent videos, 100 chosen items for Copy (50 for Move), and 4 GiB per item. Permission loss, missing/cloud-unreadable content, changed metadata, and changed bytes stop that item.

Immediately before transfer, the phone requeries the exact URI, streams it to a private cache file while hashing, requeries it, independently rereads and rehashes the same URI, then requeries once more. The cache is removed after the item, on cancellation, or when the screen closes. A cache copy is necessary because Dart's socket code cannot directly open an Android `content://` URI. The socket sender hashes that private file again before connecting. No filename, WPD object ID, or hash is used to choose an Android original.

Protocol 3 carries one item per TLS connection. The receiver sends 32 fresh random challenge bytes; the sender echoes them in a length-bounded JSON header with the session/item IDs and URI binding. The receiver checks protocol version, URI structure and type, Android API level, identity fields, item uniqueness, expiry, size, filename safety, and an explicit per-item approval. A consumed item ID cannot be reused within that receiver instance, including after rejection or interruption. TLS prevents passive transcript replay across connections; a fresh challenge is required on every connection. Each side has a 30-second I/O idle timeout. The receiver's expiry check allows 60 seconds of device clock skew on the upper bound so a phone clock a few seconds ahead of the desktop does not reject a fresh item; already expired items are still rejected. The receiver accepts at most one active item at a time. These checks do not make a trusted, malicious companion incapable of lying about its own selection; the phone-side capability table is part of the trusted app boundary.

The receiver writes to a private partial directory inside the approved destination. It checks declared byte count and stream SHA-256, flushes the file, independently hashes the saved file, and only then renames it to a unique destination filename and sends a success byte. An interrupted, cancelled, or mismatched partial is removed. A completed verified copy is retained even if the final acknowledgement disconnects; in that case the phone can report an unverified result and the user must inspect the destination instead of automatically resending the same token. The Android original is never changed. The session replay set is process-local; after a receiver restart, an already paired, authorized endpoint can offer a fresh TLS connection with an old unexpired item ID. The user still approves each item, and a new TLS challenge prevents network transcript replay.

## Build, install, connection and discovery

Use a writable Flutter SDK, Java 17+, an installed Android SDK, and the project's locked Dart dependencies. From the repository root run `flutter pub get`, then `flutter build apk --release`. The application ID is `io.github.auren0.elio`. Release builds are signed with the key from `android/key.properties` (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`; git-ignored); without that file the build stops instead of using the debug key. The APK is `build/app/outputs/flutter-apk/app-release.apk`; verify it with `apksigner verify --print-certs` and install it on an Android 11+ device with `adb install -r` or the package installer. `flutter build apk --debug` produces a development APK signed with the debug key. Because the application ID changed from `com.example.elio`, the phone treats Elio as a new app: pair again. Build the desktop Elio app from the same source revision.

**Connection and discovery:** there is no automatic discovery. Both devices must be on the same local network (same Wi-Fi/LAN, with client isolation disabled) or have an independently configured IP route. The desktop receiver does not broadcast or browse; the phone user enters the desktop's **IPv4 address** manually. Only the phone needs the desktop address; the desktop does not connect back to the phone. Pairing uses TCP **49328**; the read-only receiver defaults to TCP **49329**. The phone's companion screen has a port field that must match the desktop receiver port. USB-only transfer is not implemented; an attached cable or ADB port forwarding is not used by this protocol. Windows Firewall must allow Elio on the current network profile for both ports, otherwise pairing or transfer will time out.

On both devices open **Pair devices**, compare and confirm the same code. From the companion screen, **Start pairing** opens the pairing screen and automatically starts a desktop pairing listener on the selected LAN address (TCP 49328). The phone opens **Pair devices**, enters that address, and taps **Connect**. After pairing, close the pairing screen with **Done** or Back; the desktop companion screen reloads the paired phone. Select an approved destination folder, then **Start read-only receiver**. The phone's own media selection and the desktop's per-item approval are separate decisions.

### Listener states, address selection, certificate fingerprint and diagnostics

- Both screens show the real listener state: **Stopped**, **Starting**, **Listening**, **Stopping** or **Failed**. The status card only says **Listening** after the socket has bound and shows the actual bound address and port. Startup failures are shown with the attempted address/port and an actionable message. Stopping closes the socket; pressing Start again creates a fresh listener. Duplicate listeners are refused.
- The desktop pairing listener runs only while the pairing screen is listening. The receiver listener runs only while the receiver is started. Starting the receiver does **not** start the pairing server; pairing is a prerequisite and uses a different port.
- The desktop offers a network-address selector instead of assuming the first interface. Private home Ethernet/Wi-Fi addresses rank first; VPN, Radmin, VirtualBox, Hyper-V, WSL and similar adapters remain selectable but are marked **VPN or virtual interface**. The selected IPv4 can be copied. Only that selected address is bound; Elio does not listen on every interface.
- The **desktop certificate SHA-256 fingerprint** is computed from the actual X.509 certificate in use (`SHA-256` of the DER certificate) and can be copied. It is displayed on the pairing and receiver screens; the Android companion shows the paired desktop's certificate fingerprint after pairing and also shows the peer fingerprint in the pairing confirmation dialog. This is deliberately distinct from the **file SHA-256** shown after a verified transfer. Manual fingerprint entry is not required: the code comparison plus pinned mutual TLS authenticates the peer. Never share the private key.
- Common failures are distinguished where the OS provides evidence: port in use/access denied, selected address unavailable, no local IPv4 address, certificate load failure, connection refused/timeout, TLS/pairing mismatch, session expiry, cancellation and interrupted transfer.

If the phone cannot connect even though the desktop shows **Listening**, allow Elio through Windows Firewall for the current network profile. Do not disable the firewall. The installer does not create a broad firewall rule. A narrowly scoped rule for the installed application and the local subnet can be added by the user after explicit approval:

```powershell
New-NetFirewallRule -DisplayName "Elio Android companion (LAN)" -Direction Inbound -Action Allow `
  -Program "$env:LOCALAPPDATA\Programs\Elio\Elio.exe" -Protocol TCP -LocalPort 49328,49329 `
  -Profile Private -RemoteAddress LocalSubnet
```

Use `-Profile Private` for a trusted Private home network. If Windows classifies the home Ethernet as Public, prefer changing that network to Private in Windows settings; only replace `Private` with `Public` (keeping `-RemoteAddress LocalSubnet` and the two ports) when the user explicitly accepts that exposure. Do not add a rule without approval. Verify the currently installed application rather than the development build.

### Listener diagnostics (PowerShell)

Run these on the desktop while the relevant Elio screen is open:

```powershell
Get-NetTCPConnection -State Listen -LocalPort 49328,49329 -ErrorAction SilentlyContinue |
  Select-Object LocalAddress,LocalPort,State,OwningProcess

Get-Process Elio -ErrorAction SilentlyContinue |
  Select-Object Id,Path,StartTime

Get-NetConnectionProfile |
  Select-Object Name,InterfaceAlias,NetworkCategory

Test-NetConnection 192.168.0.131 -Port 49329
```

Interpretation: no 49328 means the pairing listener is not running (press **Start pairing** and wait for **Listening**); no 49329 means the receiver is not running (choose a destination and press **Start read-only receiver**); a listener on `127.0.0.1` only means the wrong address was selected; a listener on the LAN address but a phone timeout points to firewall, guest/client-isolation Wi-Fi, a different subnet, or an incorrect phone target. Replace `192.168.0.131` with the address displayed by Elio; never assume a fixed address.

## Read-only real-device acceptance

Use media whose owner approves a read-only copy and an empty, explicitly approved desktop directory. First pair on the local network. Select one small image, approve it on desktop, compare the SHA-256 shown on the phone with the independently verified SHA-256 shown on the desktop, and confirm the phone original is still visible. Repeat with two different items, including same-named or byte-identical items if available, and verify the destination has two distinct copies and URI receipts. Decline an offer, cancel during a large read, disconnect Wi-Fi mid-transfer, and revoke the app's media permission; none should be marked verified or affect originals. Inspect the approved destination for complete files and absence of leftover partial directories. Repeat on API 30, 33, and 34+ with full and partial media access. No trash prompt or source modification is part of this plan. This plan has not been run on a real Android device in this phase.

### Exact checklist for Android 11+ (user-run, with explicit approval)

Do not run installation, pairing or media selection autonomously. Use only a device, test item and desktop destination that the owner explicitly approves.

1. **Install the APK (explicit approval only).** With the phone unlocked and USB debugging enabled, run `adb install -r build\app\outputs\flutter-apk\app-release.apk`, or open the APK on the phone. If Play Protect blocks an app from an unknown source, stop unless the owner explicitly accepts that risk. If installation fails, stop and report the exact error; do not uninstall the app or clear its data without separate approval. Do not install automatically.
2. **Launch and grant access.** Open Elio on the phone → the Android companion screen → **Select phone originals**. Grant Photos/Videos access. Android 14 may offer **Select photos and videos**; either full access or a partial selection works. If access is denied, Elio must show an error and must not change anything.
3. **Pair on the same network.** Connect phone and desktop to the same Wi-Fi/LAN and disable client isolation if the router has it. On desktop: Home → **Receive selected Android originals**. Choose the home Ethernet/Wi-Fi address in the network selector (not a VPN/virtual adapter), copy it, then tap **Start pairing**. The pairing status must show **Listening** and the address:49328. On the phone: **Pair devices** → enter that IPv4 address → **Connect**. Compare the 10-character code on both screens; tap **Codes match** only if they are identical, otherwise decline. The dialog also shows the peer certificate fingerprint for optional comparison. Tap **Done**.
4. **Start the receiver.** On desktop: confirm the paired phone is selected, keep port **49329**, choose the approved empty destination folder, then tap **Start read-only receiver**. The receiver status must show **Listening** and the selected address:49329. If Windows prompts for firewall access, allow Elio only on the trusted home network; do not disable the firewall. See the narrowly scoped rule above if no prompt appears.
5. **Select one approved item.** On the phone: confirm the desktop IPv4 address and port 49329, tap **Select phone originals**, choose exactly one small, harmless, explicitly approved test item, tap **Select**, then **Copy selected originals**. The phone list shows up to 500 recent images and 500 recent videos, newest first, by filename and size; pick the approved item.
6. **Approve and verify on desktop.** The desktop shows the phone URI, name, size and destination. Accept only the expected item. The result must say **Verified copy** and display the SHA-256. The phone result must display the same SHA-256. Optionally confirm on Windows with `Get-FileHash -Algorithm SHA256 "<destination file>"`.
7. **Cancel and reconnect.** Repeat with another approved item and press **Cancel transfer** during the copy (or stop the receiver). Expect a cancelled/unverified result, no published file and no leftover `.elio-companion-*` partial directory. Disconnect the phone's Wi-Fi during another attempt; after reconnecting, select the item again and retry with a new selection. Decline one desktop approval; no file should appear.
8. **Confirm the original is untouched.** The test item must still be visible/playable in the phone's gallery and have the same size/hash as before. Elio only opens `content://media/...` read-only; no trash or delete API is called.
9. **Clean up.** Tap **Stop receiver** on desktop. Exit the companion screen on the phone (this clears its staged cache) and confirm the approved destination contains only the intended copies. Record the result, including API level, full/partial permission mode, hashes, and any firewall or connection error.

**Readiness:** the APK build configuration, permissions, explicit pairing, pinned mutual TLS, session-bound MediaStore URI selection, per-item approval, read-only transfer, independent destination hashing, cancellation/disconnect handling, localized UI, listener state reporting, selected-interface binding and certificate fingerprints are implemented and covered by automated tests. The desktop receiver UI, pairing screen and manual-IP connection flow exist; there is no missing required UI. The desktop listeners are covered by automated bind/stop/repeat/failure tests; real Android hardware acceptance is **not yet completed** and must not be claimed until the checklist above is run with owner-approved media.

## Move to the Android trash (Wi-Fi only)

Move is a normal Android function with a confirmation dialog; there is no test mode or developer menu. It works only over the paired Wi-Fi/LAN path and never over USB. Limit: **50 files** per Move (more is refused before any copy).

1. **Copy.** `send(isMove: true)` stages each file as in Copy (the original is read twice and the hashes compared) and sends it with `isMove` and a `moveOpId` in the header. The PC verifies the copy and returns a receipt signed with its RSA key, valid for one hour. Move stops if the copy did not finish or there are fewer receipts than files.
2. **Receipt validation on the phone.** Operation type, expiry, device fingerprints, signature and SHA-256 format are checked by `AndroidMoveCoordinator`. A used receipt cannot be replayed.
3. **PC re-check.** Before the system dialog the phone sends a `moveCheck` request over the same mutual TLS. The PC considers only receipts it signed for that phone in the current run, opens every copy with `FILE_SHARE_READ` (writing, truncating, renaming and deleting by any process is blocked), re-hashes it and answers `ok`, `missing`, `changed`, `unavailable` or `unknown`. Any other answer than `ok`, or an unreachable or older PC build, cancels the whole Move. The PC keeps the copies locked until the phone signals that the system dialog ended, the connection drops, or 10 minutes pass (monotonic clock).
4. **Source check.** Kotlin compares `_ID`, name, size, `GENERATION_MODIFIED`, `IS_PENDING` and `IS_TRASHED` for every item; any mismatch cancels the whole batch.
5. **System dialog.** `MediaStore.createTrashRequest` shows Android's own confirmation; afterwards `IS_TRASHED` is checked. The result per item is moved, sourceRetained, failed or uncertain. There is no automatic retry and no permanent deletion; trashed items stay recoverable from the Android trash (about 30 days).
6. **Journal.** Each Move is written to `<app support>/move/move_journal.json` (temp file, flush, rename). A write error stops the Move before the trash step. An unreadable journal is kept as `.corrupt-*`. When the Android screen opens, `reconcileAll` queries MediaStore for unfinished entries and shows the outcome; it never deletes or asks Android again.

**Known limits.** The content of the original is not re-hashed immediately before the trash step (metadata only), so a file changed between the check and the user's tap is detected only by its metadata. The PC signs a receipt for any `isMove` request from a paired phone; the safety gate is on the phone. A PC file can still be removed by the user after the PC releases it.

### Move acceptance (owner-approved test files only)

1. Pair and start the receiver, then select 2–3 harmless test files and choose Move; confirm the dialog.
2. Check that the copies exist on the PC with the same SHA-256, then confirm Android's trash dialog. The originals must be in the Android trash, not gone.
3. Repeat and press Cancel or decline in the system dialog: the originals stay and the PC keeps its copies.
4. Repeat with the PC receiver stopped just before the system dialog: the Move must be cancelled and nothing trashed.
5. Kill the app while the system dialog is open, reopen it: the screen must report the outcome and trash nothing new.
6. Try 51 files: it must be refused before anything is copied.

---

## iPhone Move is not available (justification)

**Conclusion: iPhone Move over USB stays unavailable; iPhone USB is copy-only.**

### 1. WPD / PTP Protocol Limitations
- On Windows, iOS devices connect over USB as Picture Transfer Protocol (PTP) devices via the Windows Portable Devices (WPD) subsystem.
- PTP does NOT support an atomic Move or transactional delete operation.
- The PTP `DeleteObject` command executes an immediate, irreversible deletion without a trash or recycle bin abstraction.
- WPD provides no read-modify-write locks or concurrency guarantees on iOS file handles.

### 2. iCloud Photo Library (Optimized iPhone Storage) Pitfalls
- When iOS "Optimize iPhone Storage" is enabled, full-resolution master photos reside in iCloud; the device retains local low-resolution caches or virtual metadata stubs.
- PTP enumeration exposes these virtual objects as if they were local files.
- Attempting `DeleteObject` over PTP on an optimized iCloud asset frequently yields generic `E_ACCESSDENIED` / `WPD_ERROR_ACCESS_DENIED`, or worse, causes database corruption in the iOS `Photos.sqlite` library resulting in phantom files or photo library re-indexing loops.

### 3. Lack of iOS Background Agent
- Unlike Android where a paired companion app runs with verified mutual TLS and session-bound authorization, iOS does not permit general background helper daemons over standard USB cables without enterprise MDM or specialized developer harnesses.
- There is no trusted iOS-side agent to verify post-copy integrity, re-query generation modified tokens, or present a platform confirmation dialog.

### 4. Decision
Atomic verification, rollback and a recycle bin are not possible over WPD/PTP, and the repository has no iOS project or companion app. Only verified read-only copy is supported for iPhone.
