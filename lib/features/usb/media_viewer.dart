import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/usb/usb_media_provider.dart';
import '../../core/usb/viewer_stage.dart';
import '../../core/usb/heic_media.dart';
import '../../core/usb/external_media_launcher.dart';
import '../../core/usb/external_media_staging.dart';
import 'external_heic_dialog.dart';
import '../../core/settings/appearance_settings.dart';
import '../../l10n/app_localizations.dart';

@visibleForTesting
Future<void> openVideoWithAutoplay({
  required Future<void> Function() openPaused,
  required Future<void> Function() play,
  required bool Function() shouldPlay,
}) async {
  await openPaused();
  if (shouldPlay()) await play();
}

/// Lets viewer-level shortcuts reach the video that is currently open.
@visibleForTesting
class ViewerControls {
  Object? owner;
  VoidCallback? togglePlay;
  void Function(double delta)? changeVolume;
}

class MediaViewer extends StatefulWidget {
  const MediaViewer({
    super.key,
    required this.provider,
    required this.device,
    required this.items,
    required this.initialIndex,
    this.settings,
    this.externalMediaLauncher,
    this.externalStagingRoot,
    this.previewFor,
    this.controls,
  });
  final UsbMediaProvider provider;
  final UsbDevice device;
  final List<UsbMedia> items;

  /// Test hook: the callbacks the open video registers for shortcuts.
  @visibleForTesting
  final ViewerControls? controls;
  final int initialIndex;
  final AppearanceSettings? settings;
  final ExternalMediaLauncher? externalMediaLauncher;
  final Directory? externalStagingRoot;

  /// Cheap, already-known preview (the gallery thumbnail) shown while the
  /// original is still being copied from the phone.
  final Future<Uint8List?> Function(UsbMedia item)? previewFor;
  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  static const _window = MethodChannel('elio/viewer_window');

  /// Largest image copied ahead of time; bigger files and videos are only
  /// copied when opened, so a neighbour never competes with the current item
  /// for the USB link for long.
  static const _prefetchLimit = 48 * 1024 * 1024;
  static const _volumeStep = 5.0;
  late int index = widget.initialIndex;
  bool fullscreen = false;
  int _direction = 1;
  late final _controls = widget.controls ?? ViewerControls();
  final _focus = FocusNode();
  final _prefetched = <String, ViewerStage>{};
  ViewerStage? _handoff;
  int _prefetchRun = 0;

  void navigate(int delta) {
    final next = index + delta;
    if (next < 0 || next >= widget.items.length) return;
    _direction = delta < 0 ? -1 : 1;
    // A neighbour that was copied ahead of time is handed to its viewer.
    _handoff = _prefetched.remove(widget.items[next].id);
    setState(() => index = next);
  }

  /// Copies the neighbours of the open item once it is on screen, in the
  /// direction of travel first, one at a time.
  Future<void> _prefetchNeighbours() async {
    final run = ++_prefetchRun;
    final order = [
      index + _direction,
      index - _direction,
    ].where((i) => i >= 0 && i < widget.items.length).toList();
    final keep = {for (final i in order) widget.items[i].id};
    for (final id
        in _prefetched.keys.where((id) => !keep.contains(id)).toList()) {
      unawaited(_prefetched.remove(id)!.dispose());
    }
    for (final i in order) {
      final item = widget.items[i];
      final size = item.size;
      if (item.video ||
          size == null ||
          size > _prefetchLimit ||
          _prefetched.containsKey(item.id)) {
        continue;
      }
      if (!mounted || run != _prefetchRun) return;
      final stage = ViewerStage(widget.provider, widget.device, item);
      _prefetched[item.id] = stage;
      try {
        await stage.start();
      } catch (error) {
        // Not adopted yet: forget it so opening the item retries from scratch.
        debugPrint('Viewer prefetch skipped: $error');
        if (identical(_prefetched[item.id], stage)) _prefetched.remove(item.id);
        await stage.dispose();
      }
    }
  }

  Future<void> toggleFullscreen() async {
    if (!Platform.isWindows) return;
    try {
      final next = !fullscreen;
      await _window.invokeMethod<void>('fullscreen', next);
      if (mounted) setState(() => fullscreen = next);
    } on PlatformException catch (e) {
      debugPrint('Fullscreen change failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('Could not change fullscreen'))),
        );
      }
    }
  }

  @override
  void dispose() {
    _prefetchRun++;
    _focus.dispose();
    for (final stage in _prefetched.values) {
      unawaited(stage.dispose());
    }
    _prefetched.clear();
    if (fullscreen && Platform.isWindows) {
      unawaited(_window.invokeMethod<void>('fullscreen', false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[index];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => navigate(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => navigate(1),
        const SingleActivator(LogicalKeyboardKey.space): () =>
            _controls.togglePlay?.call(),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _controls.changeVolume?.call(_volumeStep),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _controls.changeVolume?.call(-_volumeStep),
      },
      // Buttons and sliders below never take focus, so keys keep reaching
      // this node after any click.
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Text(item.name, overflow: TextOverflow.ellipsis),
            actions: [
              if (Platform.isWindows)
                ExcludeFocus(
                  child: IconButton(
                    tooltip: fullscreen
                        ? context.tr('Exit fullscreen')
                        : context.tr('Fullscreen'),
                    onPressed: toggleFullscreen,
                    icon: Icon(
                      fullscreen
                          ? FluentIcons.full_screen_minimize_24_regular
                          : FluentIcons.full_screen_maximize_24_regular,
                    ),
                  ),
                ),
            ],
          ),
          body: Row(
            children: [
              ExcludeFocus(
                child: IconButton(
                  tooltip: context.tr('Previous'),
                  onPressed: index > 0 ? () => navigate(-1) : null,
                  icon: const Icon(FluentIcons.chevron_left_24_regular),
                ),
              ),
              Expanded(
                child: _ViewerItem(
                  key: ValueKey(item.id),
                  provider: widget.provider,
                  device: widget.device,
                  item: item,
                  controls: _controls,
                  stage: _handoff,
                  previewFor: widget.previewFor,
                  onLoaded: () => unawaited(_prefetchNeighbours()),
                  settings: widget.settings,
                  externalMediaLauncher: widget.externalMediaLauncher,
                  externalStagingRoot: widget.externalStagingRoot,
                ),
              ),
              ExcludeFocus(
                child: IconButton(
                  tooltip: context.tr('Next'),
                  onPressed: index + 1 < widget.items.length
                      ? () => navigate(1)
                      : null,
                  icon: const Icon(FluentIcons.chevron_right_24_regular),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ViewerItem extends StatefulWidget {
  const _ViewerItem({
    super.key,
    required this.provider,
    required this.device,
    required this.item,
    required this.onLoaded,
    required this.controls,
    this.stage,
    this.previewFor,
    this.settings,
    this.externalMediaLauncher,
    this.externalStagingRoot,
  });
  final UsbMediaProvider provider;
  final UsbDevice device;
  final UsbMedia item;

  /// A copy started earlier by the viewer; this item takes ownership of it.
  final ViewerStage? stage;
  final Future<Uint8List?> Function(UsbMedia item)? previewFor;
  final VoidCallback onLoaded;
  final ViewerControls controls;
  final AppearanceSettings? settings;
  final ExternalMediaLauncher? externalMediaLauncher;
  final Directory? externalStagingRoot;
  @override
  State<_ViewerItem> createState() => _ViewerItemState();
}

class _ViewerItemState extends State<_ViewerItem> {
  late final ViewerStage stage =
      widget.stage ?? ViewerStage(widget.provider, widget.device, widget.item);
  Uint8List? preview;

  // Seek slider: while dragging, the thumb follows the finger and the player
  // is only asked to seek every _seekInterval, then once more on release.
  static const _seekInterval = 150;
  final _seekClock = Stopwatch()..start();
  double? _dragMs;

  // Volume badge shown after the arrow keys change the level.
  Timer? _volumeHide;
  double? _badgeVolume;
  final transform = TransformationController();
  final viewportKey = GlobalKey();
  Size? viewportSize;
  final subscriptions = <StreamSubscription<dynamic>>[];
  File? file;
  Player? player;
  VideoController? video;
  Object? error;
  int copied = 0;
  bool openingExternally = false;

  Future<void> openExternally() async {
    final original = file;
    if (original == null || openingExternally) return;
    setState(() => openingExternally = true);
    try {
      await showDialog<ExternalHeicOpenResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ExternalHeicOpenDialog(
          stager: ExternalMediaStager(
            widget.provider,
            widget.device,
            widget.item,
            root: widget.externalStagingRoot,
            localOriginal: original,
          ),
          launcher:
              widget.externalMediaLauncher ??
              const WindowsExternalMediaLauncher(),
          fileName: widget.item.name,
        ),
      );
    } finally {
      if (mounted) setState(() => openingExternally = false);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.item.video) {
      widget.controls
        ..owner = this
        ..togglePlay = () {
          player?.playOrPause();
        }
        ..changeVolume = _changeVolume;
    }
    unawaited(load());
    unawaited(_loadPreview());
  }

  void _changeVolume(double delta) {
    final current = player;
    if (current == null || !mounted) return;
    final base = _badgeVolume ?? current.state.volume;
    final target = (base + delta).clamp(0.0, 100.0);
    _setVolume(target);
    _volumeHide?.cancel();
    setState(() => _badgeVolume = target);
    _volumeHide = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _badgeVolume = null);
    });
  }

  void _seekWhileDragging(Player current, double value) {
    setState(() => _dragMs = value);
    if (_seekClock.elapsedMilliseconds < _seekInterval) return;
    _seekClock.reset();
    unawaited(current.seek(Duration(milliseconds: value.round())));
  }

  Future<void> _finishSeek(Player current, double value) async {
    setState(() => _dragMs = value);
    try {
      await current.seek(Duration(milliseconds: value.round()));
    } finally {
      if (mounted) setState(() => _dragMs = null);
    }
  }

  Future<void> _loadPreview() async {
    try {
      final bytes = await widget.previewFor?.call(widget.item);
      if (mounted && file == null && bytes != null) {
        setState(() => preview = bytes);
      }
    } catch (error) {
      debugPrint('Viewer preview unavailable: $error');
    }
  }

  Future<void> load() async {
    try {
      final result = await stage.start(
        onProgress: (bytes) {
          if (mounted) setState(() => copied = bytes);
        },
      );
      if (!mounted) return;
      if (widget.item.video) {
        MediaKit.ensureInitialized();
        final current = player = Player();
        video = VideoController(current);
        await _applySavedVolume(current);
        subscriptions.add(
          current.stream.error.listen((message) {
            debugPrint('Video playback failed: $message');
            if (mounted) setState(() => error = message);
          }),
        );
        for (final stream in [
          current.stream.position,
          current.stream.duration,
          current.stream.playing,
          current.stream.volume,
          current.stream.buffering,
        ]) {
          subscriptions.add(
            stream.listen((_) {
              if (mounted) setState(() {});
            }),
          );
        }
        await openVideoWithAutoplay(
          openPaused: () => current.open(Media(result.path), play: false),
          play: current.play,
          shouldPlay: () =>
              mounted &&
              identical(player, current) &&
              (widget.settings?.autoplayVideos ?? false),
        );
      }
      if (mounted) {
        setState(() => file = result);
        widget.onLoaded();
      }
    } catch (e) {
      debugPrint('Media viewer failed: $e');
      if (mounted) setState(() => error = e);
    }
  }

  @override
  void dispose() {
    _volumeHide?.cancel();
    if (identical(widget.controls.owner, this)) {
      widget.controls
        ..owner = null
        ..togglePlay = null
        ..changeVolume = null;
    }
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    final current = player;
    if (current == null) {
      unawaited(stage.dispose());
    } else {
      unawaited(current.dispose().whenComplete(stage.dispose));
    }
    transform.dispose();
    super.dispose();
  }

  double get _savedVolume {
    final settings = widget.settings;
    if (settings == null) return AppearanceSettings.defaultVideoVolume;
    final volume = settings.videoMuted ? 0.0 : settings.videoVolume;
    return volume.clamp(0.0, 100.0);
  }

  Future<void> _applySavedVolume(Player target) async {
    final volume = _savedVolume;
    if (volume != AppearanceSettings.defaultVideoVolume) {
      await target.setVolume(volume);
    }
  }

  void _setVolume(double value) {
    final current = player;
    if (current == null) return;
    final clamped = value.clamp(0.0, 100.0);
    unawaited(current.setVolume(clamped));
    final settings = widget.settings;
    if (settings == null) return;
    unawaited(
      settings.setVideoVolume(
        clamped,
        muted: clamped == 0,
        preMuteVolume: clamped == 0 ? null : clamped,
      ),
    );
  }

  void _toggleMute() {
    final current = player;
    if (current == null) return;
    if (current.state.volume > 0) {
      _setVolume(0);
      return;
    }
    final saved =
        widget.settings?.videoPreMuteVolume ??
        AppearanceSettings.defaultVideoVolume;
    _setVolume(saved > 0 ? saved : AppearanceSettings.defaultVideoVolume);
  }

  void zoom(double factor, {Offset? anchor}) {
    final current = transform.value;
    final oldScale = current.getMaxScaleOnAxis();
    final scale = (oldScale * factor).clamp(1.0, 5.0);
    if (scale <= 1.0) {
      transform.value = Matrix4.identity();
      return;
    }
    final size = viewportKey.currentContext?.size;
    if (size == null) return;
    final point = anchor ?? size.center(Offset.zero);
    final ratio = scale / oldScale;
    transform.value =
        (Matrix4.identity()
          ..translateByDouble(point.dx, point.dy, 0, 1)
          ..scaleByDouble(ratio, ratio, 1, 1)
          ..translateByDouble(-point.dx, -point.dy, 0, 1)) *
        current;
  }

  @override
  Widget build(BuildContext context) {
    if (error != null) {
      return Center(
        child: Text(
          context.tr(
            error is UsbOriginalUnavailable
                ? 'Original unavailable over USB. Unlock the phone and check that the original is downloaded, then try again.'
                : 'Could not open media',
          ),
          textAlign: TextAlign.center,
        ),
      );
    }
    if (file == null) {
      final spinner = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            '${context.tr('Loading from phone')} (${(copied / 1048576).toStringAsFixed(1)} MiB)',
          ),
        ],
      );
      final shown = preview;
      if (shown == null) return Center(child: spinner);
      // The thumbnail is already here: show it at once and let the full file
      // replace it when the copy finishes.
      return Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            shown,
            key: const ValueKey('viewer-preview'),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
          Center(
            child: Card(
              child: Padding(padding: const EdgeInsets.all(16), child: spinner),
            ),
          ),
        ],
      );
    }
    if (!widget.item.video) {
      return Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = Size(constraints.maxWidth, constraints.maxHeight);
                final oldSize = viewportSize;
                viewportSize = size;
                if (oldSize != null &&
                    oldSize != size &&
                    transform.value.getMaxScaleOnAxis() > 1) {
                  final delta =
                      (size.center(Offset.zero) - oldSize.center(Offset.zero)) *
                      (1 - transform.value.getMaxScaleOnAxis());
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && viewportSize == size) {
                      transform.value =
                          Matrix4.translationValues(delta.dx, delta.dy, 0) *
                          transform.value;
                    }
                  });
                }
                return InteractiveViewer(
                  key: viewportKey,
                  transformationController: transform,
                  minScale: 1,
                  maxScale: 5,
                  child: Center(
                    child: Image.file(
                      file!,
                      fit: BoxFit.contain,
                      cacheWidth: 4096,
                      errorBuilder: (_, error, _) {
                        debugPrint('Photo decode failed: $error');
                        final heif = isHeicMedia(widget.item);
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              context.tr(
                                heif && Platform.isWindows
                                    ? 'Could not decode this HEIC photo. Check that Windows HEIF Image Extensions and HEVC Video Extensions are installed, and that the file is not damaged.'
                                    : 'Could not decode photo',
                              ),
                              textAlign: TextAlign.center,
                            ),
                            if (heif &&
                                (Platform.isWindows ||
                                    widget.externalMediaLauncher != null))
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: FilledButton.tonal(
                                  onPressed: openingExternally
                                      ? null
                                      : openExternally,
                                  child: Text(
                                    context.tr('Open HEIC in an external app'),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: context.tr('Zoom out'),
                onPressed: () => zoom(1 / 1.25),
                icon: const Icon(FluentIcons.zoom_out_24_regular),
              ),
              IconButton(
                tooltip: context.tr('Zoom in'),
                onPressed: () => zoom(1.25),
                icon: const Icon(FluentIcons.zoom_in_24_regular),
              ),
              IconButton(
                tooltip: context.tr('Fit to window'),
                onPressed: () => transform.value = Matrix4.identity(),
                icon: const Icon(FluentIcons.arrow_fit_24_regular),
              ),
            ],
          ),
        ],
      );
    }
    final current = player!;
    final state = current.state;
    final duration = state.duration.inMilliseconds;
    final position = math
        .min(state.position.inMilliseconds, duration)
        .toDouble();
    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                key: const ValueKey('video-surface'),
                behavior: HitTestBehavior.opaque,
                onTap: current.playOrPause,
                child: Video(controller: video!, controls: NoVideoControls),
              ),
              if (_badgeVolume != null)
                Positioned(
                  top: 16,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: Card(
                        key: const ValueKey('volume-indicator'),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${context.tr('Volume')}: ${_badgeVolume!.round()}%',
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                width: 140,
                                child: LinearProgressIndicator(
                                  value: _badgeVolume! / 100,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (state.buffering) const LinearProgressIndicator(),
        ExcludeFocus(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final volumeControls = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: state.volume == 0
                        ? context.tr('Unmute')
                        : context.tr('Mute'),
                    onPressed: _toggleMute,
                    icon: Icon(
                      state.volume == 0
                          ? FluentIcons.speaker_mute_24_regular
                          : FluentIcons.speaker_2_24_regular,
                    ),
                  ),
                  SizedBox(
                    width: 88,
                    child: SliderTheme(
                      data: SliderTheme.of(context)
                          .copyWith(padding: EdgeInsets.zero),
                      child: Slider(
                        value: state.volume.clamp(0, 100),
                        max: 100,
                        onChanged: _setVolume,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
              );
              final compact = constraints.maxWidth < 480;
              return Column(
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: state.playing
                            ? context.tr('Pause')
                            : context.tr('Play'),
                        onPressed: current.playOrPause,
                        icon: Icon(
                          state.playing
                              ? FluentIcons.pause_24_regular
                              : FluentIcons.play_24_regular,
                        ),
                      ),
                      Text(
                        formatUsbDuration(
                          Duration(milliseconds: (_dragMs ?? position).round()),
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          key: const ValueKey('seek-slider'),
                          value: (_dragMs ?? position).clamp(
                            0,
                            math.max(1, duration).toDouble(),
                          ),
                          max: math.max(1, duration).toDouble(),
                          onChanged: duration > 0
                              ? (value) => _seekWhileDragging(current, value)
                              : null,
                          onChangeEnd: duration > 0
                              ? (value) =>
                                    unawaited(_finishSeek(current, value))
                              : null,
                        ),
                      ),
                      Text(formatUsbDuration(state.duration)),
                      if (!compact) volumeControls,
                    ],
                  ),
                  if (compact)
                    Align(
                      alignment: Alignment.centerRight,
                      child: volumeControls,
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
