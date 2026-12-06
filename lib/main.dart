import 'dart:io';
import 'dart:async';

import 'features/gallery/gallery_screen.dart';
import 'features/transfers/transfer_screen.dart';
import 'features/transfers/pairing_screen.dart';
import 'features/transfers/android_companion_screen.dart';
import 'core/security/device_identity.dart';
import 'core/settings/appearance_settings.dart';
import 'core/usb/external_media_staging.dart';
import 'l10n/app_localizations.dart';
import 'features/usb/usb_import_screen.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Load preferences before the first frame so a saved accent, theme or
  // language is applied immediately instead of briefly showing the default.
  var settings = AppearanceSettings();
  try {
    settings = AppearanceSettings(await SharedPreferences.getInstance());
  } catch (error) {
    debugPrint('Could not open preferences: $error');
  }
  try {
    await settings.load();
  } catch (error) {
    debugPrint('Could not load preferences: $error');
  }
  runApp(ElioApp(settings: settings));
}

class ElioApp extends StatefulWidget {
  const ElioApp({super.key, this.settings});
  final AppearanceSettings? settings;
  @override
  State<ElioApp> createState() => _ElioAppState();
}

class _ElioAppState extends State<ElioApp> {
  late final AppearanceSettings settings =
      widget.settings ?? AppearanceSettings();
  late final bool _ownsSettings = widget.settings == null;
  int page = 0;
  final _identityStore = DeviceIdentityStore();
  late Future<DeviceIdentity> _identity;

  @override
  void initState() {
    super.initState();
    settings.addListener(_settingsChanged);
    if (_ownsSettings) unawaited(settings.load());
    if (!kIsWeb && Platform.isWindows) {
      unawaited(() async {
        try {
          await cleanupStaleExternalStages(externalStagingRoot());
        } on FileSystemException {
          // Stale staging cleanup is best effort.
        }
      }());
    }
    if (kIsWeb || (!Platform.isWindows && !Platform.isLinux)) {
      _identity = _identityStore.loadOrCreate();
    }
  }

  void _settingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    settings.removeListener(_settingsChanged);
    if (_ownsSettings) settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations(settings.locale);
    ThemeData theme(Brightness brightness) => ThemeData(
      useMaterial3: true,
      fontFamily: settings.font,
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      colorScheme: AppearanceSettings.colorSchemeFor(
        accent: settings.accent,
        brightness: brightness,
      ),
    );
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      return MaterialApp(
        title: 'Elio',
        debugShowCheckedModeBanner: false,
        locale: settings.locale,
        supportedLocales: const [Locale('en'), Locale('ru')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: theme(Brightness.light),
        darkTheme: theme(Brightness.dark),
        themeMode: settings.mode,
        home: Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                NavigationRail(
                  selectedIndex: page,
                  labelType: NavigationRailLabelType.all,
                  onDestinationSelected: (value) =>
                      setState(() => page = value),
                  destinations: [
                    NavigationRailDestination(
                      icon: const Icon(FluentIcons.usb_plug_24_regular),
                      label: Text(strings.text('Import')),
                    ),
                    NavigationRailDestination(
                      icon: const Icon(FluentIcons.navigation_24_regular),
                      label: Text(strings.text('Nearby')),
                    ),
                    NavigationRailDestination(
                      icon: const Icon(FluentIcons.image_multiple_24_regular),
                      label: Text(strings.text('Media')),
                    ),
                    NavigationRailDestination(
                      icon: const Icon(FluentIcons.settings_24_regular),
                      label: Text(strings.text('Settings')),
                    ),
                  ],
                ),
                Expanded(
                  child: IndexedStack(
                    index: page,
                    children: [
                      UsbImportScreen(settings: settings),
                      const _Home(),
                      const GalleryScreen(),
                      _Settings(settings: settings),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return MaterialApp(
      title: 'Elio',
      debugShowCheckedModeBanner: false,
      locale: settings.locale,
      supportedLocales: const [Locale('en'), Locale('ru')],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      themeMode: settings.mode,
      home: FutureBuilder<DeviceIdentity>(
        future: _identity,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      strings.text(
                        'Could not access this device’s secure identity.',
                      ),
                    ),
                    Text(
                      strings.text(
                        'Check secure storage and try again. Existing credentials were not replaced.',
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(
                        () => _identity = _identityStore.loadOrCreate(),
                      ),
                      child: Text(strings.text('Retry')),
                    ),
                  ],
                ),
              ),
            );
          }
          if (!snapshot.hasData) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          return Builder(
            builder: (context) {
              final wide = MediaQuery.sizeOf(context).width >= 720;
              final destinations = [
                NavigationDestination(
                  icon: const Icon(FluentIcons.navigation_24_regular),
                  selectedIcon: const Icon(FluentIcons.navigation_24_filled),
                  label: strings.text('Nearby'),
                ),
                NavigationDestination(
                  icon: const Icon(FluentIcons.image_multiple_24_regular),
                  selectedIcon: const Icon(
                    FluentIcons.image_multiple_24_filled,
                  ),
                  label: strings.text('Media'),
                ),
                NavigationDestination(
                  icon: const Icon(FluentIcons.settings_24_regular),
                  selectedIcon: const Icon(FluentIcons.settings_24_filled),
                  label: strings.text('Settings'),
                ),
              ];
              return Scaffold(
                bottomNavigationBar: wide
                    ? null
                    : NavigationBar(
                        selectedIndex: page,
                        destinations: destinations,
                        onDestinationSelected: (v) => setState(() => page = v),
                      ),
                body: SafeArea(
                  child: Row(
                    children: [
                      if (wide)
                        NavigationRail(
                          extended: MediaQuery.sizeOf(context).width >= 1000,
                          selectedIndex: page,
                          onDestinationSelected: (v) =>
                              setState(() => page = v),
                          destinations: [
                            NavigationRailDestination(
                              icon: const Icon(
                                FluentIcons.navigation_24_regular,
                              ),
                              selectedIcon: const Icon(
                                FluentIcons.navigation_24_filled,
                              ),
                              label: Text(strings.text('Nearby')),
                            ),
                            NavigationRailDestination(
                              icon: const Icon(
                                FluentIcons.image_multiple_24_regular,
                              ),
                              selectedIcon: const Icon(
                                FluentIcons.image_multiple_24_filled,
                              ),
                              label: Text(strings.text('Media')),
                            ),
                            NavigationRailDestination(
                              icon: const Icon(FluentIcons.settings_24_regular),
                              selectedIcon: const Icon(
                                FluentIcons.settings_24_filled,
                              ),
                              label: Text(strings.text('Settings')),
                            ),
                          ],
                        ),
                      Expanded(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 850),
                            child: IndexedStack(
                              index: page,
                              children: [
                                const _Home(),
                                const GalleryScreen(),
                                _Settings(settings: settings),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _Home extends StatelessWidget {
  const _Home();
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(28),
      children: [
        Row(
          children: [
            Icon(FluentIcons.apps_24_regular, color: colors.primary),
            const SizedBox(width: 10),
            Text(
              'Elio',
              style: text.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: -1,
              ),
            ),
          ],
        ),
        const SizedBox(height: 48),
        Text(
          context.tr('Your moments,\ncloser together.'),
          style: text.headlineMedium?.copyWith(
            fontWeight: FontWeight.w600,
            height: 1.15,
            letterSpacing: -0.7,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          context.tr(
            'A quiet place for your photos and videos to move between devices.',
          ),
          style: text.bodyLarge?.copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 36),
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: colors.surfaceContainerLow,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    FluentIcons.phone_desktop_24_regular,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 12),
                  Text(
                    context.tr('Nearby devices'),
                    style: text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 28),
              Text(
                context.tr('Discovery is not available yet'),
                style: text.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                context.tr(
                  'Pair devices using an IP address, then send and receive files securely.',
                ),
                style: text.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const PairingScreen(),
                  ),
                ),
                icon: const Icon(FluentIcons.phone_desktop_24_regular),
                label: Text(context.tr('Pair devices')),
              ),
              const SizedBox(height: 12),
              if (!kIsWeb &&
                  (Platform.isAndroid ||
                      Platform.isWindows ||
                      Platform.isLinux)) ...[
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const AndroidCompanionScreen(),
                    ),
                  ),
                  icon: const Icon(FluentIcons.phone_24_regular),
                  label: Text(
                    context.tr(
                      Platform.isAndroid
                          ? 'Copy selected Android originals'
                          : 'Receive selected Android originals',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              FilledButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const TransferScreen(),
                  ),
                ),
                icon: const Icon(FluentIcons.arrow_download_24_regular),
                label: Text(context.tr('Receive files')),
              ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        Text(
          context.tr('Recent transfers'),
          style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        Text(
          context.tr('Your completed transfers will appear here.'),
          style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _Settings extends StatelessWidget {
  const _Settings({required this.settings});
  final AppearanceSettings settings;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(28),
      children: [
        Text(context.tr('Settings'), style: theme.textTheme.headlineMedium),
        const SizedBox(height: 28),
        Text(context.tr('Appearance'), style: theme.textTheme.titleMedium),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(
                  value: ThemeMode.system,
                  label: Text(context.tr('System')),
                ),
                ButtonSegment(
                  value: ThemeMode.light,
                  label: Text(context.tr('Light')),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  label: Text(context.tr('Dark')),
                ),
              ],
              selected: {settings.mode},
              onSelectionChanged: settings.ready
                  ? (value) => settings.setMode(value.first)
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 24),
        Text(context.tr('Language'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'en', label: Text('English')),
                ButtonSegment(value: 'ru', label: Text('Русский')),
              ],
              selected: {settings.locale.languageCode},
              onSelectionChanged: settings.ready
                  ? (value) => settings.setLanguage(value.first)
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 24),
        Text(context.tr('Accent color'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final i in AppearanceSettings.accentOrder)
              ChoiceChip(
                avatar: CircleAvatar(
                  backgroundColor: AppearanceSettings.colors[i],
                ),
                label: Text(context.tr(AppearanceSettings.accentLabels[i])),
                selected: settings.accent == i,
                onSelected: settings.ready
                    ? (_) => settings.setAccent(i)
                    : null,
              ),
          ],
        ),
        const SizedBox(height: 24),
        Text(context.tr('Font'), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'GoogleSans', label: Text('Google Sans')),
                ButtonSegment(
                  value: 'JetBrainsMono',
                  label: Text('JetBrains Mono'),
                ),
              ],
              selected: {settings.font},
              onSelectionChanged: settings.ready
                  ? (value) => settings.setFont(value.first)
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 32),
        SwitchListTile(
          title: Text(context.tr('Autoplay videos')),
          subtitle: Text(
            context.tr('Start playback automatically when opening a video.'),
          ),
          value: settings.autoplayVideos,
          onChanged: settings.ready ? settings.setAutoplayVideos : null,
        ),
        if (!kIsWeb && Platform.isWindows) ...[
          const SizedBox(height: 16),
          SwitchListTile(
            secondary: const Icon(FluentIcons.image_globe_24_regular),
            title: Text(context.tr('Open HEIC in an external app')),
            subtitle: Text(
              context.tr(
                "Open HEIC and HEIF files using the default Windows app instead of Elio's built-in viewer.",
              ),
            ),
            value: settings.openHeicExternally,
            onChanged: settings.ready ? settings.setOpenHeicExternally : null,
          ),
        ],
        const SizedBox(height: 16),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: const Icon(FluentIcons.info_24_regular),
          title: const Text('Elio 1.0.0'),
          subtitle: Text(context.tr('Early development build')),
        ),
      ],
    );
  }
}
