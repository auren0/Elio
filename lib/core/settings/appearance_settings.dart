import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../usb/media_catalog.dart';

enum GalleryGridDensity { comfortable, compact, dense }

class AppearanceSettings extends ChangeNotifier {
  AppearanceSettings([this._preferences]);
  static const mediaOriginsVersion = 3;
  static const monochromeAccent = 4;
  static const defaultVideoVolume = 100.0;
  SharedPreferences? _preferences;
  ThemeMode mode = ThemeMode.system;
  Locale locale = const Locale('ru');
  String font = 'GoogleSans';
  int accent = monochromeAccent;
  bool autoplayVideos = false;
  bool openHeicExternally = false;
  double videoVolume = defaultVideoVolume;
  double videoPreMuteVolume = defaultVideoVolume;
  bool videoMuted = false;
  bool scanPanelCollapsed = false;
  GalleryGridDensity gridDensity = GalleryGridDensity.comfortable;
  Set<MediaOrigin> mediaOrigins = MediaOrigin.values.toSet();
  bool ready = false;
  bool _disposed = false;
  bool _originsModifiedBeforeLoad = false;
  static const colors = [
    Color(0xff446b62),
    Color(0xff3267a8),
    Color(0xff7956a0),
    Color(0xffa65c34),
    Color(0xff18181b),
  ];
  static const accentLabels = [
    'Green',
    'Blue',
    'Purple',
    'Orange',
    'Monochrome',
  ];
  /// Presentation order only. Persisted values in `appearance.accent` remain
  /// indexes into [colors]/[accentLabels], so existing choices are untouched.
  static const accentOrder = [
    monochromeAccent,
    0,
    1,
    2,
    3,
  ];

  bool get isMonochromeAccent => accent == monochromeAccent;

  static ColorScheme colorSchemeFor({
    required int accent,
    required Brightness brightness,
  }) {
    final index = (accent >= 0 && accent < colors.length)
        ? accent
        : monochromeAccent;
    if (index != monochromeAccent) {
      return ColorScheme.fromSeed(
        seedColor: colors[index],
        brightness: brightness,
      );
    }
    final base = ColorScheme.fromSeed(
      seedColor: const Color(0xff18181b),
      brightness: brightness,
    );
    if (brightness == Brightness.light) {
      return base.copyWith(
        primary: const Color(0xff18181b),
        onPrimary: const Color(0xffffffff),
        primaryContainer: const Color(0xffe4e4e7),
        onPrimaryContainer: const Color(0xff18181b),
        secondary: const Color(0xff3f3f46),
        onSecondary: const Color(0xffffffff),
        secondaryContainer: const Color(0xffe4e4e7),
        onSecondaryContainer: const Color(0xff18181b),
        tertiary: const Color(0xff52525b),
        onTertiary: const Color(0xffffffff),
        tertiaryContainer: const Color(0xfff4f4f5),
        onTertiaryContainer: const Color(0xff18181b),
        surface: const Color(0xfffafafa),
        onSurface: const Color(0xff18181b),
        onSurfaceVariant: const Color(0xff52525b),
        surfaceContainerLowest: const Color(0xffffffff),
        surfaceContainerLow: const Color(0xfff4f4f5),
        surfaceContainer: const Color(0xffefeff1),
        surfaceContainerHigh: const Color(0xffe4e4e7),
        surfaceContainerHighest: const Color(0xffd4d4d8),
        outline: const Color(0xff71717a),
        outlineVariant: const Color(0xffd4d4d8),
        surfaceTint: Colors.transparent,
      );
    }
    return base.copyWith(
      primary: const Color(0xfff4f4f5),
      onPrimary: const Color(0xff18181b),
      primaryContainer: const Color(0xff3f3f46),
      onPrimaryContainer: const Color(0xfffafafa),
      secondary: const Color(0xffd4d4d8),
      onSecondary: const Color(0xff18181b),
      secondaryContainer: const Color(0xff3f3f46),
      onSecondaryContainer: const Color(0xfffafafa),
      tertiary: const Color(0xffa1a1aa),
      onTertiary: const Color(0xff18181b),
      tertiaryContainer: const Color(0xff27272a),
      onTertiaryContainer: const Color(0xfff4f4f5),
      surface: const Color(0xff121214),
      onSurface: const Color(0xfff4f4f5),
      onSurfaceVariant: const Color(0xffa1a1aa),
      surfaceContainerLowest: const Color(0xff09090b),
      surfaceContainerLow: const Color(0xff18181b),
      surfaceContainer: const Color(0xff202024),
      surfaceContainerHigh: const Color(0xff27272a),
      surfaceContainerHighest: const Color(0xff3f3f46),
      outline: const Color(0xff71717a),
      outlineVariant: const Color(0xff3f3f46),
      surfaceTint: Colors.transparent,
    );
  }

  Future<void> load() async {
    try {
      final p = _preferences ??= await SharedPreferences.getInstance();
      final language = p.getString('appearance.language');
      if (language == 'en' || language == 'ru') locale = Locale(language!);
      final theme = p.getString('appearance.theme');
      mode =
          ThemeMode.values.where((entry) => entry.name == theme).firstOrNull ??
          ThemeMode.system;
      final savedFont = p.getString('appearance.font');
      if (savedFont == 'JetBrainsMono' || savedFont == 'GoogleSans') {
        font = savedFont!;
      }
      final color = p.getInt('appearance.accent');
      // Fresh installations default to Monochrome. A saved accent always
      // wins: an older build may have stored Green as an implicit default,
      // but that cannot be distinguished from a deliberate choice, so it is
      // preserved rather than guessed at and overwritten.
      if (color != null && color >= 0 && color < colors.length) {
        accent = color;
      }
      autoplayVideos = p.getBool('viewer.autoplayVideos') ?? false;
      openHeicExternally = p.getBool('viewer.openHeicExternally') ?? false;
      final savedVolume = p.getDouble('viewer.videoVolume');
      if (savedVolume != null &&
          savedVolume.isFinite &&
          savedVolume >= 0 &&
          savedVolume <= 100) {
        videoVolume = savedVolume;
      }
      final savedPreMute = p.getDouble('viewer.videoPreMuteVolume');
      if (savedPreMute != null &&
          savedPreMute.isFinite &&
          savedPreMute > 0 &&
          savedPreMute <= 100) {
        videoPreMuteVolume = savedPreMute;
      } else if (videoVolume > 0) {
        videoPreMuteVolume = videoVolume;
      }
      videoMuted = p.getBool('viewer.videoMuted') ?? (videoVolume == 0);
      if (videoMuted) {
        videoVolume = 0;
      }
      scanPanelCollapsed = p.getBool('gallery.scanPanelCollapsed') ?? false;
      final savedDensity = p.getString('gallery.gridDensity');
      gridDensity =
          GalleryGridDensity.values
              .where((entry) => entry.name == savedDensity)
              .firstOrNull ??
          GalleryGridDensity.comfortable;
      if (!_originsModifiedBeforeLoad) {
        final savedOriginsVersion = p.getInt('gallery.origins.version');
        final savedOrigins = p.getStringList('gallery.origins');
        if (savedOrigins != null) {
          if (savedOriginsVersion == mediaOriginsVersion) {
            mediaOrigins = MediaOrigin.values
                .where((origin) => savedOrigins.contains(origin.name))
                .toSet();
          } else {
            // Older saved filters predate current origin semantics and can
            // silently hide DCIM media on iPhone. Reset them once on upgrade.
            mediaOrigins = MediaOrigin.values.toSet();
          }
        }
        if (savedOrigins != null &&
            savedOriginsVersion != mediaOriginsVersion) {
          await p.setStringList(
            'gallery.origins',
            MediaOrigin.values.map((origin) => origin.name).toList(),
          );
          await p.setInt('gallery.origins.version', mediaOriginsVersion);
        }
      }
    } finally {
      ready = true;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setMode(ThemeMode value) async {
    mode = value;
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setString('appearance.theme', value.name);
  }

  Future<void> setLanguage(String value) async {
    locale = Locale(value);
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setString('appearance.language', value);
  }

  Future<void> setFont(String value) async {
    font = value;
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setString('appearance.font', value);
  }

  Future<void> setAccent(int value) async {
    if (value < 0 || value >= colors.length) return;
    accent = value;
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setInt('appearance.accent', value);
  }

  Future<void> setAutoplayVideos(bool value) async {
    autoplayVideos = value;
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setBool('viewer.autoplayVideos', value);
  }

  Future<void> setOpenHeicExternally(bool value) async {
    openHeicExternally = value;
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setBool('viewer.openHeicExternally', value);
  }

  Future<void> setVideoVolume(
    double value, {
    bool? muted,
    double? preMuteVolume,
  }) async {
    final clamped = value.clamp(0.0, 100.0);
    videoVolume = clamped;
    videoMuted = muted ?? (clamped == 0);
    if (preMuteVolume != null && preMuteVolume > 0) {
      videoPreMuteVolume = preMuteVolume.clamp(0.0, 100.0);
    } else if (clamped > 0) {
      videoPreMuteVolume = clamped;
    }
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setDouble('viewer.videoVolume', videoVolume);
    await p.setDouble('viewer.videoPreMuteVolume', videoPreMuteVolume);
    await p.setBool('viewer.videoMuted', videoMuted);
  }

  Future<void> setScanPanelCollapsed(bool value) async {
    scanPanelCollapsed = value;
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setBool('gallery.scanPanelCollapsed', value);
  }

  Future<void> setGridDensity(GalleryGridDensity value) async {
    gridDensity = value;
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setString('gallery.gridDensity', value.name);
  }

  Future<void> setMediaOrigins(Set<MediaOrigin> value) async {
    _originsModifiedBeforeLoad = true;
    mediaOrigins = Set.of(value);
    if (!_disposed) notifyListeners();
    final p = _preferences ??= await SharedPreferences.getInstance();
    await p.setStringList(
      'gallery.origins',
      value.map((origin) => origin.name).toList(),
    );
    await p.setInt('gallery.origins.version', mediaOriginsVersion);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
