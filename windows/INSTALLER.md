# Windows installer

1. Run `flutter build windows --release` from the repository root.
2. Install Inno Setup 6, then run `ISCC windows\installer.iss` from the repository root.
3. The setup executable is written to `build\installer\Elio-Setup.exe`.

The installer is per-user. Upgrades use the same application ID and leave settings and cache intact. Uninstall removes installed application files, not imported media.
