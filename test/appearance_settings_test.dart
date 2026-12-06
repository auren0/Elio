import 'dart:io';
import 'dart:math' as math;

import 'package:elio/core/settings/appearance_settings.dart';
import 'package:elio/l10n/app_localizations.dart';
import 'package:elio/main.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('transfer messages are localized in both languages', () {
    const ru = AppLocalizations(Locale('ru'));
    const en = AppLocalizations(Locale('en'));
    expect(ru.text('10 / 20 bytes'), '10 / 20 байт');
    expect(en.text('10 / 20 bytes'), '10 / 20 bytes');
    expect(ru.text('Transfer cancelled.'), 'Передача отменена.');
    expect(en.text('Transfer cancelled.'), 'Transfer cancelled.');
    expect(
      ru.text('Connection failed. Check the connection and try again.'),
      'Не удалось подключиться. Проверьте соединение и повторите попытку.',
    );
    expect(
      ru.text('Open HEIC in an external app'),
      'Открывать HEIC во внешнем приложении',
    );
    expect(
      ru.text(
        "Open HEIC and HEIF files using the default Windows app instead of Elio's built-in viewer.",
      ),
      'Открывать HEIC и HEIF через приложение Windows по умолчанию вместо просмотрщика Elio.',
    );
    expect(
      en.text('Open HEIC in an external app'),
      'Open HEIC in an external app',
    );
  });
  test('appearance preferences persist and invalid values fall back', () async {
    SharedPreferences.setMockInitialValues({});
    final first = AppearanceSettings();
    await first.load();
    expect(first.locale.languageCode, 'en');
    expect(first.font, 'GoogleSans');
    expect(first.autoplayVideos, isFalse);
    expect(first.openHeicExternally, isFalse);
    await first.setLanguage('en');
    await first.setAccent(2);
    await first.setFont('JetBrainsMono');
    await first.setMode(ThemeMode.dark);
    await first.setAutoplayVideos(true);
    await first.setOpenHeicExternally(true);
    first.dispose();
    final second = AppearanceSettings();
    await second.load();
    expect(second.locale.languageCode, 'en');
    expect(second.accent, 2);
    expect(second.font, 'JetBrainsMono');
    expect(second.mode, ThemeMode.dark);
    expect(second.autoplayVideos, isTrue);
    expect(second.openHeicExternally, isTrue);
    second.dispose();
  });
  test('monochrome is the default accent for new installations', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppearanceSettings();
    await settings.load();
    expect(settings.accent, AppearanceSettings.monochromeAccent);
    final light = AppearanceSettings.colorSchemeFor(
      accent: settings.accent,
      brightness: Brightness.light,
    );
    final dark = AppearanceSettings.colorSchemeFor(
      accent: settings.accent,
      brightness: Brightness.dark,
    );
    expect(light.primary, const Color(0xff18181b));
    expect(light.onPrimary, const Color(0xffffffff));
    expect(dark.primary, const Color(0xfff4f4f5));
    expect(dark.onPrimary, const Color(0xff18181b));
    settings.dispose();
  });

  test(
    'saved explicit accents and invalid values are handled predictably',
    () async {
      SharedPreferences.setMockInitialValues({'appearance.accent': 2});
      final purple = AppearanceSettings();
      await purple.load();
      expect(purple.accent, 2);
      purple.dispose();

      // A legacy saved Green cannot be distinguished from a deliberate choice,
      // so it is preserved instead of being migrated to Monochrome.
      SharedPreferences.setMockInitialValues({'appearance.accent': 0});
      final green = AppearanceSettings();
      await green.load();
      expect(green.accent, 0);
      green.dispose();

      SharedPreferences.setMockInitialValues({'appearance.accent': 99});
      final invalid = AppearanceSettings();
      await invalid.load();
      expect(invalid.accent, AppearanceSettings.monochromeAccent);
      invalid.dispose();
    },
  );

  test('accent contrast stays readable in light and dark themes', () {
    for (var accent = 0; accent < AppearanceSettings.colors.length; accent++) {
      for (final brightness in Brightness.values) {
        final scheme = AppearanceSettings.colorSchemeFor(
          accent: accent,
          brightness: brightness,
        );
        final ratio = _contrastRatio(scheme.primary, scheme.onPrimary);
        expect(
          ratio,
          greaterThanOrEqualTo(4.5),
          reason: 'Accent $accent ($brightness) contrast was $ratio',
        );
      }
    }
  });

  testWidgets('preloaded settings apply the saved accent on the first frame', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'appearance.accent': 2, 'appearance.language': 'ru'});
    final settings = AppearanceSettings();
    await settings.load();
    await tester.pumpWidget(ElioApp(settings: settings));
    final context = tester.element(find.text('Настройки').first);
    expect(
      Theme.of(context).colorScheme.primary,
      ColorScheme.fromSeed(seedColor: AppearanceSettings.colors[2]).primary,
    );
    // Let the platform device probe finish so its timeout timer is cleared.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    settings.dispose();
  });

  test('video volume persists and mute restores the previous level', () async {
    SharedPreferences.setMockInitialValues({});
    final first = AppearanceSettings();
    await first.load();
    expect(first.videoVolume, AppearanceSettings.defaultVideoVolume);
    expect(first.videoMuted, isFalse);
    await first.setVideoVolume(42);
    expect(first.videoMuted, isFalse);
    expect(first.videoPreMuteVolume, 42);
    await first.setVideoVolume(0, muted: true);
    expect(first.videoMuted, isTrue);
    expect(first.videoPreMuteVolume, 42);
    first.dispose();

    final restored = AppearanceSettings();
    await restored.load();
    expect(restored.videoVolume, 0);
    expect(restored.videoMuted, isTrue);
    expect(restored.videoPreMuteVolume, 42);
    await restored.setVideoVolume(restored.videoPreMuteVolume);
    restored.dispose();

    final unmuted = AppearanceSettings();
    await unmuted.load();
    expect(unmuted.videoVolume, 42);
    expect(unmuted.videoMuted, isFalse);
    unmuted.dispose();
  });

  test('Android companion and pairing strings are localized', () {
    const ru = AppLocalizations(Locale('ru'));
    const en = AppLocalizations(Locale('en'));
    expect(
      ru.text('Start read-only receiver'),
      'Запустить приёмник (только чтение)',
    );
    expect(ru.text('Receiver'), 'Приёмник');
    expect(ru.text('Start pairing'), 'Начать сопряжение');
    expect(
      ru.text('Certificate SHA-256 fingerprint'),
      'Отпечаток сертификата SHA-256',
    );
    expect(ru.text('Copy address'), 'Копировать адрес');
    expect(ru.text('Failed state'), 'Ошибка');
    expect(
      ru.format('Receiver is listening on {address}:{port}.', {
        'address': '192.168.0.131',
        'port': '49329',
      }),
      'Приёмник ожидает на 192.168.0.131:49329.',
    );
    expect(
      en.format(
        'Port {port} is already in use. Stop the other program or choose another port.',
        {'port': '49329'},
      ),
      'Port 49329 is already in use. Stop the other program or choose another port.',
    );
    expect(
      ru.text('Receive selected Android originals'),
      'Принять выбранные оригиналы с Android',
    );
    expect(
      en.text('Receive selected Android originals'),
      'Receive selected Android originals',
    );
  });

  test('Russian plural forms cover 1, 2, 5 and 11', () {
    const text = AppLocalizations(Locale('ru'));
    expect(text.count(1, 'файл', 'файла', 'файлов'), '1 файл');
    expect(text.count(2, 'файл', 'файла', 'файлов'), '2 файла');
    expect(text.count(5, 'файл', 'файла', 'файлов'), '5 файлов');
    expect(text.count(11, 'файл', 'файла', 'файлов'), '11 файлов');
    expect(
      text.count(3154, 'элемент', 'элемента', 'элементов'),
      '3\u00A0154 элемента',
    );
    expect(
      const AppLocalizations(Locale('en'))
          .count(3154, 'item', 'items', 'items'),
      '3,154 items',
    );
    expect(const AppLocalizations(Locale('en')).text('Settings'), 'Settings');
    expect(text.text('Settings'), 'Настройки');
    final warning = text.text(
      'Some previews could not be loaded: FileSystemException: Could not load thumbnail (Windows error 0x800700AA). Unlock the phone and allow file or photo access.',
    );
    expect(warning, contains('Ошибка Windows 0x800700AA'));
    expect(warning, contains('Разблокируйте телефон'));
  });
  test('first launch without a saved language is English, saved Russian stays',
      () async {
    SharedPreferences.setMockInitialValues({});
    final fresh = AppearanceSettings();
    await fresh.load();
    expect(fresh.locale.languageCode, 'en');
    expect((await SharedPreferences.getInstance()).containsKey('appearance.language'), isFalse);

    SharedPreferences.setMockInitialValues({'appearance.language': 'ru'});
    final saved = AppearanceSettings();
    await saved.load();
    expect(saved.locale.languageCode, 'ru');
    expect((await SharedPreferences.getInstance()).getString('appearance.language'), 'ru');

    SharedPreferences.setMockInitialValues({'appearance.language': 'xx'});
    final invalid = AppearanceSettings();
    await invalid.load();
    expect(invalid.locale.languageCode, 'en');
  });
  testWidgets('settings list English first, then Russian; app starts in English',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const ElioApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FluentIcons.settings_24_regular));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsWidgets);
    final segments = tester
        .widget<SegmentedButton<String>>(find.byType(SegmentedButton<String>).first)
        .segments;
    expect(segments.map((e) => e.value), ['en', 'ru']);
    expect(segments.map((e) => (e.label as Text).data), ['English', 'Русский']);
  });
  testWidgets('Monochrome accent chip is displayed first in both languages', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'appearance.language': 'ru'});
    await tester.pumpWidget(const ElioApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FluentIcons.settings_24_regular));
    await tester.pumpAndSettle();

    List<String?> labels() => tester
        .widgetList<ChoiceChip>(find.byType(ChoiceChip))
        .map((chip) => (chip.label as Text).data)
        .toList();

    expect(labels(), [
      'Монохромный',
      'Зелёный',
      'Синий',
      'Фиолетовый',
      'Оранжевый',
    ]);
    expect(
      tester.widget<ChoiceChip>(find.byType(ChoiceChip).first).selected,
      isTrue,
    );

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(labels(), ['Monochrome', 'Green', 'Blue', 'Purple', 'Orange']);

    await tester.tap(find.text('Green'));
    await tester.pumpAndSettle();
    final chips = tester
        .widgetList<ChoiceChip>(find.byType(ChoiceChip))
        .toList();
    expect(chips.first.selected, isFalse);
    expect(chips[1].selected, isTrue);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getInt('appearance.accent'), 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'language, accent, font and theme update without navigation reset',
    (tester) async {
      SharedPreferences.setMockInitialValues({'appearance.language': 'ru'});
      await tester.pumpWidget(const ElioApp());
      await tester.pumpAndSettle();
      expect(find.text('Настройки'), findsOneWidget);
      await tester.tap(find.byIcon(FluentIcons.settings_24_regular));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsOneWidget);
      await tester.ensureVisible(find.text('Autoplay videos'));
      await tester.tap(find.text('Autoplay videos'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SwitchListTile>(
              find.widgetWithText(SwitchListTile, 'Autoplay videos'),
            )
            .value,
        isTrue,
      );
      await tester.ensureVisible(find.text('Purple'));
      await tester.tap(find.text('Purple'));
      await tester.pumpAndSettle();
      final context = tester.element(find.text('Purple'));
      expect(
        Theme.of(context).colorScheme.primary,
        ColorScheme.fromSeed(seedColor: AppearanceSettings.colors[2]).primary,
      );
      await tester.tap(find.text('JetBrains Mono'));
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.text('Purple')))
            .textTheme
            .bodyMedium!
            .fontFamily,
        'JetBrainsMono',
      );
      await tester.drag(find.text('Purple'), const Offset(0, 600));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.text('Purple'))).brightness,
        Brightness.dark,
      );
      await tester.tap(find.text('Nearby'));
      await tester.pumpAndSettle();
      expect(find.text('Discovery is not available yet'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const ElioApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(FluentIcons.settings_24_regular));
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsOneWidget);
      await tester.ensureVisible(find.text('Autoplay videos'));
      expect(
        tester
            .widget<SwitchListTile>(
              find.widgetWithText(SwitchListTile, 'Autoplay videos'),
            )
            .value,
        isTrue,
      );
      final restored = Theme.of(tester.element(find.text('Autoplay videos')));
      expect(restored.brightness, Brightness.dark);
      expect(restored.textTheme.bodyMedium!.fontFamily, 'JetBrainsMono');
      expect(
        restored.colorScheme.primary,
        ColorScheme.fromSeed(
          seedColor: AppearanceSettings.colors[2],
          brightness: Brightness.dark,
        ).primary,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'HEIC external app setting is available on Windows and persists',
    (tester) async {
      if (!Platform.isWindows) return;
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(const ElioApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(FluentIcons.settings_24_regular));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      await tester.drag(find.text('Appearance'), const Offset(0, -800));
      await tester.pumpAndSettle();
      final tile = find.widgetWithText(
        SwitchListTile,
        'Open HEIC in an external app',
      );
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      await tester.tap(find.text('Open HEIC in an external app'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const ElioApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(FluentIcons.settings_24_regular));
      await tester.pumpAndSettle();
      await tester.drag(find.text('Appearance'), const Offset(0, -800));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

double _relativeLuminance(Color color) {
  double channel(double value) => value <= 0.03928
      ? value / 12.92
      : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

double _contrastRatio(Color a, Color b) {
  final first = _relativeLuminance(a);
  final second = _relativeLuminance(b);
  final lighter = first > second ? first : second;
  final darker = first > second ? second : first;
  return (lighter + 0.05) / (darker + 0.05);
}
