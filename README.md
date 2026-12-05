# Elio

Elio is an early-stage Flutter application intended for private, local photo and video transfers. It creates a device identity on launch, but the UI still supports transfers only with externally provisioned credentials; a usable self-service pairing flow is not yet available.

## Current state

The app includes an adaptive Material 3 shell, session-only theme selection, a native media picker and grouping by EXIF capture date. A UI-independent network layer transfers one file per mutually authenticated TLS connection, checks peer certificate fingerprints, limits the header and received file size, streams data to disk, and verifies SHA-256 before acknowledging. It removes partial files on handled failures; a process crash may leave a partial file. The selected media list is temporary.

On each device, import its own certificate and private key, the CA that signed the peer certificate, and the peer certificate SHA-256 fingerprint verified through a trusted channel. The sender's TLS hostname validation also requires the receiver certificate to be valid for the entered IP address. Manually imported credentials stay in memory and must be imported for each session. Choose a destination directory on the receiver and use the same port on both devices; select a file in Media and press its send icon. Every incoming file requires explicit approval. Automatic identity and trust storage exist but are not yet connected to pairing or transfers. The certificates and private keys in `test/fixtures/tls` are public test fixtures and must never be used outside tests. Protocol version 2 uses a four-byte big-endian JSON header length, a UTF-8 JSON header (`version`, `name`, `size`, `sha256`), a one-byte accept/reject response, the exact file bytes after acceptance, and a one-byte success acknowledgement. Version 1 is incompatible. Files are sent without loading them wholly into memory.

Device identities use an individually generated RSA key and self-signed certificate. The private key is exportable because Dart's TLS API takes key bytes; the app stores it in `flutter_secure_storage` and holds it in memory during use. This is encrypted platform storage, not a non-exportable hardware-backed TLS key. Storage corruption or access errors stop identity initialization without silently regenerating it. Platform storage and backup/restore behavior need real-device verification.

## Run and verify

Install Flutter stable (developed with Flutter 3.47.9), then run `flutter pub get`, `flutter run`, `flutter analyze`, and `flutter test`. Windows and Android builds can be attempted from Windows with the relevant toolchains installed. iOS builds require macOS and Xcode; Linux builds require a Linux toolchain.

## Remaining work

Authenticated pairing and device-specific certificate provisioning, discovery, resumable transfer, persistent settings/history, accessibility and performance profiling, and real-device interoperability testing are all outstanding. No platform-to-platform transfer combination has been verified. The receiver currently writes directly to an exclusively created destination; a crash may leave an incomplete file visible. Mobile directory access and lifecycle handling require device testing.

Automated tests include UI-driven sending and approved receiving over localhost TLS with a simulated file picker, a TLS transfer to a separate localhost receiver process, checksum and byte comparison, certificate pin rejection, cancellation, interrupted streams, and malformed headers. They do not establish cross-device or platform compatibility.
