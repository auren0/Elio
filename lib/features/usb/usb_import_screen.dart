import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/usb/usb_importer.dart';
import '../../core/usb/usb_media_provider.dart';
import '../../core/usb/usb_read_shutdown.dart';
import '../../core/usb/media_catalog.dart';
import '../../core/usb/disk_thumbnail_cache.dart';
import '../../core/usb/copy_history.dart';
import '../../core/usb/copy_speed.dart';
import '../../core/usb/external_media_launcher.dart';
import '../../core/usb/external_media_staging.dart';
import '../../core/usb/heic_media.dart';
import '../../core/usb/source_deletion_capability.dart';
import '../../core/settings/appearance_settings.dart';
import '../../l10n/app_localizations.dart';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'connection_assistant.dart';
import 'copy_history_dialog.dart';
import 'external_heic_dialog.dart';
import 'media_viewer.dart';

class UsbImportScreen extends StatefulWidget {
  const UsbImportScreen({
    super.key,
    this.provider,
    this.settings,
    this.externalMediaLauncher,
    this.externalStagingRoot,
    this.pollInterval,
  });
  final UsbMediaProvider? provider;
  final AppearanceSettings? settings;
  final ExternalMediaLauncher? externalMediaLauncher;
  final Directory? externalStagingRoot;
  final Duration? pollInterval;
  @override
  State<UsbImportScreen> createState() => _UsbImportScreenState();
}

class _ThumbnailWaiter {
  _ThumbnailWaiter(this.key, this.gate);
  final String key;
  final Completer<bool> gate;
}

class _ThumbnailCache {
  _ThumbnailCache(this.onError, {this.onDecodeError});
  static const _maxCacheEntries = 256;
  static const _maxWaiting = 64;
  static const _idleConcurrent = 3;
  static const _scanConcurrent = 2;
  static const _retryDelays = [
    Duration(milliseconds: 40),
    Duration(milliseconds: 100),
  ];
  final void Function(Object) onError;
  final void Function(Object)? onDecodeError;
  final _cache = <String, Future<Uint8List?>>{};
  final _inFlight = <String, Future<Uint8List?>>{};
  final _disk = DiskThumbnailCache();
  final _waiting = <_ThumbnailWaiter>[];
  final _retries = <Timer, Completer<bool>>{};
  int _active = 0;
  int _generation = 0;
  final revision = ValueNotifier<int>(0);

  /// Bumped when queued work was dropped (suspend) and then allowed again, so
  /// tiles that were told "no thumbnail yet" ask again.
  final epoch = ValueNotifier<int>(0);

  /// While a device scan is running, thumbnails still load, but with fewer
  /// parallel device sessions so the scan itself is not starved.
  bool _scanning = false;
  bool get scanning => _scanning;
  set scanning(bool value) {
    if (_scanning == value) return;
    _scanning = value;
    // Held thumbnails ask again once the scan is over.
    if (!value && holdDuringScan) epoch.value++;
  }

  /// iPhone: on a real device the scan took 0.21 s alone but 0.88 s with one
  /// and 1.42 s with three thumbnail requests running, so previews wait for
  /// the scan there. Android measured no such slowdown.
  bool holdDuringScan = false;
  int get _maxConcurrent => scanning ? _scanConcurrent : _idleConcurrent;
  final _done = <String>{};
  final _loaded = <String>{}, _unavailable = <String>{}, _failed = <String>{};
  int get loaded => _loaded.length;
  int get unavailable => _unavailable.length;
  int get failed => _failed.length;

  void _record(String id, int generation, Set<String> outcome) {
    if (generation != _generation) return;
    _loaded.remove(id);
    _unavailable.remove(id);
    _failed.remove(id);
    outcome.add(id);
    revision.value++;
  }

  bool _suspended = false;

  String _keyFor(UsbDevice device, UsbMedia item) =>
      DiskThumbnailCache.key(device, item) ??
      '${device.id}\u0000${item.id}\u0000${item.size}\u0000${item.modified}';

  /// A tile left the screen: drop its request if it has not started yet so the
  /// slots go to what is visible now.
  void release(UsbDevice device, UsbMedia item) {
    final key = _keyFor(device, item);
    final index = _waiting.indexWhere((w) => w.key == key);
    if (index < 0) return;
    final waiter = _waiting.removeAt(index);
    _cache.remove(key);
    _inFlight.remove(key);
    if (!waiter.gate.isCompleted) waiter.gate.complete(false);
  }

  Future<Uint8List?> get(
    UsbMediaProvider provider,
    UsbDevice device,
    UsbMedia item,
  ) {
    final diskKey = DiskThumbnailCache.key(device, item);
    final key = _keyFor(device, item);
    if (suspended) {
      // Finished thumbnails stay on screen while the device is busy elsewhere.
      final ready = _cache[key];
      return ready != null && _done.contains(key) ? ready : Future.value(null);
    }
    final ongoing = _inFlight[key];
    if (ongoing != null) {
      // Promote already-queued visible item to the front of the dispatch stack.
      final waiterIndex = _waiting.indexWhere((w) => w.key == key);
      if (waiterIndex >= 0 && waiterIndex < _waiting.length - 1) {
        final waiter = _waiting.removeAt(waiterIndex);
        _waiting.add(waiter);
      }
      return ongoing;
    }
    final previous = _cache.remove(key);
    if (previous != null) {
      _cache[key] = previous;
      return previous;
    }
    final future = _load(provider, device, item, _generation, key, diskKey);
    _inFlight[key] = future;
    future.whenComplete(() {
      if (identical(_inFlight[key], future)) _inFlight.remove(key);
    });
    _cache[key] = future;
    if (_cache.length > _maxCacheEntries) {
      final oldest = _cache.keys.first;
      _cache.remove(oldest);
      _done.remove(oldest);
    }
    return future;
  }

  Future<bool> _retryDelay(Duration delay, int generation) {
    final ready = Completer<bool>();
    late final Timer timer;
    timer = Timer(delay, () {
      _retries.remove(timer);
      if (!ready.isCompleted) {
        ready.complete(generation == _generation && !_suspended);
      }
    });
    _retries[timer] = ready;
    return ready.future;
  }

  void _cancelRetries() {
    for (final entry in _retries.entries) {
      entry.key.cancel();
      if (!entry.value.isCompleted) entry.value.complete(false);
    }
    _retries.clear();
  }

  Future<Uint8List?> _load(
    UsbMediaProvider provider,
    UsbDevice device,
    UsbMedia item,
    int generation,
    String key,
    String? diskKey,
  ) async {
    if (_active >= _maxConcurrent) {
      while (_waiting.length >= _maxWaiting) {
        final evicted = _waiting.removeAt(0);
        _cache.remove(evicted.key);
        _done.remove(evicted.key);
        _inFlight.remove(evicted.key);
        if (!evicted.gate.isCompleted) evicted.gate.complete(false);
      }
      final ready = Completer<bool>();
      _waiting.add(_ThumbnailWaiter(key, ready));
      final proceed = await ready.future;
      if (!proceed || generation != _generation || _suspended) {
        _cache.remove(key);
        return null;
      }
    } else {
      _active++;
    }
    try {
      if (generation != _generation || _suspended) {
        _cache.remove(key);
        return null;
      }
      if (diskKey != null) {
        try {
          final cached = await _disk.read(diskKey);
          if (cached != null) {
            try {
              final codec = await ui.instantiateImageCodec(cached);
              codec.dispose();
              _record(item.id, generation, _loaded);
              _done.add(key);
              return cached;
            } catch (error) {
              debugPrint('Invalid cached thumbnail: $error');
              await _disk.remove(diskKey);
            }
          }
        } catch (error) {
          debugPrint('Thumbnail cache read failed: $error');
        }
      }
      if (generation != _generation || _suspended) {
        _cache.remove(key);
        return null;
      }
      Uint8List? bytes;
      Object? transportError;
      for (var attempt = 0; attempt <= _retryDelays.length; attempt++) {
        if (generation != _generation || _suspended) {
          _cache.remove(key);
          return null;
        }
        try {
          bytes = await provider.thumbnail(device, item);
          transportError = null;
          break;
        } on UsbThumbnailUnavailable {
          bytes = null;
          transportError = null;
          break;
        } catch (error) {
          transportError = error;
          if (attempt < _retryDelays.length) {
            if (!await _retryDelay(_retryDelays[attempt], generation)) {
              _cache.remove(key);
              return null;
            }
          }
        }
      }
      if (generation != _generation || _suspended) {
        _cache.remove(key);
        return null;
      }
      if (transportError != null) {
        // Allow a transient transport error to be retried on a future request.
        _cache.remove(key);
        _record(item.id, generation, _failed);
        onError(transportError);
        return null;
      }
      if (bytes != null) {
        try {
          final codec = await ui.instantiateImageCodec(bytes);
          codec.dispose();
        } catch (decodeError) {
          // Do not endlessly retry unsupported or corrupt thumbnail bytes.
          _record(item.id, generation, _failed);
          (onDecodeError ?? onError)(decodeError);
          return null;
        }
        _record(item.id, generation, _loaded);
        if (diskKey != null) {
          try {
            await _disk.write(diskKey, bytes);
          } catch (error) {
            debugPrint('Thumbnail cache write failed: $error');
          }
        }
      } else {
        _record(item.id, generation, _unavailable);
      }
      if (bytes != null) _done.add(key);
      return bytes;
    } finally {
      while (_waiting.isNotEmpty) {
        // Dispatch most-recently-requested (visible) item first.
        final next = _waiting.removeLast();
        if (!next.gate.isCompleted) {
          next.gate.complete(true);
          break;
        }
      }
      if (_waiting.isEmpty && _active > 0) {
        _active--;
      }
    }
  }

  void clear() {
    _generation++;
    _cancelRetries();
    for (final waiter in _waiting) {
      if (!waiter.gate.isCompleted) waiter.gate.complete(false);
    }
    _waiting.clear();
    _active = 0;
    _cache.clear();
    _done.clear();
    _inFlight.clear();
    _loaded.clear();
    _unavailable.clear();
    _failed.clear();
  }

  void dispose() {
    clear();
    revision.dispose();
    epoch.dispose();
  }

  /// Stops queued and running requests but keeps finished thumbnails, so the
  /// grid does not go blank while an import or the viewer uses the device.
  void suspend() {
    _suspended = true;
    _generation++;
    _cancelRetries();
    for (final waiter in _waiting) {
      if (!waiter.gate.isCompleted) waiter.gate.complete(false);
    }
    _waiting.clear();
    _active = 0;
    for (final key in _inFlight.keys) {
      if (!_done.contains(key)) _cache.remove(key);
    }
    _inFlight.clear();
  }

  bool get suspended => _suspended || (_scanning && holdDuringScan);

  void resume() {
    if (!_suspended) return;
    _suspended = false;
    epoch.value++;
  }
}

/// One grid thumbnail. Asks the cache when built, asks again after a pause
/// ends, and hands its queue slot back when it scrolls away.
class _ThumbnailImage extends StatefulWidget {
  const _ThumbnailImage({
    required this.cache,
    required this.provider,
    required this.device,
    required this.item,
    required this.onImageError,
  });
  final _ThumbnailCache cache;
  final UsbMediaProvider provider;
  final UsbDevice device;
  final UsbMedia item;
  final ImageErrorListener onImageError;

  @override
  State<_ThumbnailImage> createState() => _ThumbnailImageState();
}

class _ThumbnailImageState extends State<_ThumbnailImage> {
  @override
  void dispose() {
    widget.cache.release(widget.device, widget.item);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: widget.cache.epoch,
    builder: (context, _, _) => FutureBuilder<Uint8List?>(
      future: widget.cache.get(widget.provider, widget.device, widget.item),
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data != null) {
          return Ink.image(
            image: ResizeImage(MemoryImage(data), width: 256),
            fit: BoxFit.cover,
            onImageError: widget.onImageError,
          );
        }
        // Only a finished lookup that produced nothing is "no preview"; while
        // the request is queued the plain icon is shown.
        final missing =
            snapshot.connectionState == ConnectionState.done &&
            !widget.cache.suspended;
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              widget.item.video
                  ? FluentIcons.movies_and_tv_24_regular
                  : FluentIcons.image_24_regular,
              size: 40,
            ),
            if (missing) ...[
              const SizedBox(height: 4),
              Text(
                context.tr('No preview'),
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ],
        );
      },
    ),
  );
}

class _GalleryRow {
  const _GalleryRow.header(this.group) : items = const [];
  const _GalleryRow.items(this.items) : group = null;
  final MediaDateGroup? group;
  final List<UsbMedia> items;
}

class _UsbImportScreenState extends State<UsbImportScreen>
    with SingleTickerProviderStateMixin {
  UsbMediaProvider? provider;
  late final _ThumbnailCache thumbs;
  late final TabController tabs;
  final items = <UsbMedia>[];
  final itemIds = <String>{};
  final catalog = MediaCatalog();
  final scrollController = ScrollController();
  final _tabScrollOffsets = <MediaCategory, double>{};
  final _folderScrollOffsets = <String?, double>{};
  bool _restoringScroll = false;
  MediaCategory category = MediaCategory.all;
  String? folderKey;
  String? focusedMediaId;
  Set<MediaOrigin> localOrigins = MediaOrigin.values.toSet();
  Set<MediaOrigin> get origins => widget.settings?.mediaOrigins ?? localOrigins;
  bool localScanPanelCollapsed = false;
  bool get scanPanelCollapsed =>
      widget.settings?.scanPanelCollapsed ?? localScanPanelCollapsed;
  GalleryGridDensity localGridDensity = GalleryGridDensity.comfortable;
  GalleryGridDensity get gridDensity =>
      widget.settings?.gridDensity ?? localGridDensity;
  MediaView currentView() => catalog.view(
    category,
    folderKey: category == MediaCategory.folders ? folderKey : null,
    origins: origins,
  );
  final selected = <String>{};
  final pending = <UsbMedia>[];
  List<UsbDevice> devices = [];
  UsbDevice? device;
  StreamSubscription<UsbMedia>? mediaSubscription;
  int scanGeneration = 0;
  int automaticScanRetries = 0;
  UsbScanState scanState = UsbScanState.idle;
  UsbScanProgress scanProgress = const UsbScanProgress();
  UsbImportCancellation? cancellation;
  Timer? pollTimer, batchTimer;
  DateTime? lastMediaScan;
  bool polling = false, discovering = false, loading = false, importing = false;
  String? error, scanWarning, deviceError, thumbnailWarning, destination;
  String status = '';
  double? progress;
  String? activeCopy;
  double? fileProgress;
  double? copySpeed;
  Duration? copyEta;
  int copyBytes = 0, copyTotalBytes = 0, copyFileCount = 0;
  bool copyTotalKnown = true;
  final copyResults = <(String, String)>[];
  final copyRevision = ValueNotifier<int>(0);
  final copyHistory = CopyHistoryStore();
  final copiedOriginalIds = <String>{};
  SourceDeletionCapability moveCapability = SourceDeletionCapability.unverified;
  MediaView? _rowView;
  int _rowColumns = 0;
  List<_GalleryRow> _rows = [];

  @override
  void initState() {
    super.initState();
    scrollController.addListener(_onScrollChanged);
    widget.settings?.addListener(_onSettingsChanged);
    if (widget.settings != null) {
      localOrigins = Set.of(widget.settings!.mediaOrigins);
      localScanPanelCollapsed = widget.settings!.scanPanelCollapsed;
      localGridDensity = widget.settings!.gridDensity;
    }
    thumbs = _ThumbnailCache(
      (error) {
        debugPrint('Thumbnail error: $error');
        if (mounted && thumbnailWarning == null) {
          setState(
            () => thumbnailWarning = 'Some previews could not be loaded.',
          );
        }
      },
      onDecodeError: (error) {
        debugPrint('Thumbnail decode error: $error');
        if (mounted && thumbnailWarning == null) {
          setState(
            () => thumbnailWarning = 'Some previews could not be decoded.',
          );
        }
      },
    );
    tabs = TabController(length: MediaCategory.values.length, vsync: this);
    provider =
        widget.provider ??
        (!kIsWeb && Platform.isWindows ? WindowsUsbMediaProvider() : null);
    if (provider != null) {
      unawaited(refreshDevices());
      _schedulePoll();
    }
  }

  @override
  void didUpdateWidget(UsbImportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings != widget.settings) {
      oldWidget.settings?.removeListener(_onSettingsChanged);
      widget.settings?.addListener(_onSettingsChanged);
      if (widget.settings != null) {
        localOrigins = Set.of(widget.settings!.mediaOrigins);
        localScanPanelCollapsed = widget.settings!.scanPanelCollapsed;
        localGridDensity = widget.settings!.gridDensity;
      }
    }
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    setState(() {
      if (widget.settings != null) {
        localOrigins = Set.of(widget.settings!.mediaOrigins);
        localScanPanelCollapsed = widget.settings!.scanPanelCollapsed;
        localGridDensity = widget.settings!.gridDensity;
      }
    });
  }

  void _onScrollChanged() {
    if (!scrollController.hasClients || _restoringScroll) return;
    final offset = scrollController.offset;
    _tabScrollOffsets[category] = offset;
    if (category == MediaCategory.folders) {
      _folderScrollOffsets[folderKey] = offset;
    }
  }

  void _saveCurrentScrollOffset() {
    if (!scrollController.hasClients) return;
    final offset = scrollController.offset;
    _tabScrollOffsets[category] = offset;
    if (category == MediaCategory.folders) {
      _folderScrollOffsets[folderKey] = offset;
    }
  }

  void _restoreScrollForCurrentTab() {
    final target = category == MediaCategory.folders
        ? (_folderScrollOffsets[folderKey] ??
              _tabScrollOffsets[MediaCategory.folders] ??
              0.0)
        : (_tabScrollOffsets[category] ?? 0.0);
    _restoringScroll = true;
    if (scrollController.hasClients) {
      final maxExtent = scrollController.position.maxScrollExtent;
      scrollController.jumpTo(
        target <= 0
            ? 0.0
            : (maxExtent > 0 ? target.clamp(0.0, maxExtent) : target),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _restoringScroll = false;
        return;
      }
      if (scrollController.hasClients) {
        final desired = category == MediaCategory.folders
            ? (_folderScrollOffsets[folderKey] ??
                  _tabScrollOffsets[MediaCategory.folders] ??
                  0.0)
            : (_tabScrollOffsets[category] ?? 0.0);
        final clamped = desired.clamp(
          0.0,
          scrollController.position.maxScrollExtent,
        );
        if ((scrollController.offset - clamped).abs() > 0.5) {
          scrollController.jumpTo(clamped);
        }
      }
      _restoringScroll = false;
    });
  }

  void _resetAllScrollPositions() {
    _tabScrollOffsets.clear();
    _folderScrollOffsets.clear();
    _scrollToTop();
  }

  void setScanPanelCollapsed(bool value) {
    setState(() => localScanPanelCollapsed = value);
    if (widget.settings != null) {
      unawaited(widget.settings!.setScanPanelCollapsed(value));
    }
  }

  void setGridDensity(GalleryGridDensity value) {
    setState(() => localGridDensity = value);
    if (widget.settings != null) {
      unawaited(widget.settings!.setGridDensity(value));
    }
  }

  Duration get _pollDelay =>
      widget.pollInterval ??
      (importing
          ? const Duration(seconds: 12)
          : device == null
          ? const Duration(seconds: 2)
          : const Duration(seconds: 8));

  void _schedulePoll() {
    pollTimer?.cancel();
    if (!mounted || provider == null) return;
    pollTimer = Timer(_pollDelay, () => unawaited(refreshDevices()));
  }

  List<UsbDevice> _uniqueDevices(Iterable<UsbDevice> found) {
    final seen = <String>{};
    return [
      for (final entry in found)
        if (seen.add(entry.id)) entry,
    ];
  }

  @override
  void dispose() {
    scanGeneration++;
    pollTimer?.cancel();
    batchTimer?.cancel();
    mediaSubscription?.cancel();
    cancellation?.cancel();
    widget.settings?.removeListener(_onSettingsChanged);
    scrollController.removeListener(_onScrollChanged);
    scrollController.dispose();
    thumbs.dispose();
    copyRevision.dispose();
    tabs.dispose();
    super.dispose();
  }

  Future<void> refreshDevices() async {
    if (polling || importing || provider == null) return;
    pollTimer?.cancel();
    polling = true;
    if (mounted) setState(() => discovering = true);
    try {
      final found = _uniqueDevices(await provider!.devices());
      if (!mounted) return;
      final current = device;
      setState(() {
        devices = found;
        deviceError = null;
      });
      if (current != null && !found.any((entry) => entry.id == current.id)) {
        scanGeneration++;
        await mediaSubscription?.cancel();
        batchTimer?.cancel();
        batchTimer = null;
        pending.clear();
        if (!mounted) return;
        setState(() {
          device = null;
          items.clear();
          itemIds.clear();
          catalog.clear();
          selected.clear();
          copiedOriginalIds.clear();
          moveCapability = SourceDeletionCapability.unverified;
          loading = false;
          scanState = UsbScanState.cancelled;
          status = 'Device disconnected.';
          progress = null;
        });
        _resetAllScrollPositions();
      }
      if (device == null && found.length == 1) await selectDevice(found.first);
      if (current != null &&
          device?.id == current.id &&
          found.any((entry) => entry.id == current.id) &&
          !loading &&
          items.isEmpty &&
          automaticScanRetries < 2 &&
          (lastMediaScan == null ||
              DateTime.now().difference(lastMediaScan!) >=
                  const Duration(seconds: 8))) {
        await selectDevice(current, automatic: true);
      }
    } catch (e) {
      debugPrint('Device detection failed: $e');
      if (mounted) setState(() => deviceError = 'Could not detect devices.');
    } finally {
      polling = false;
      if (mounted) setState(() => discovering = false);
      _schedulePoll();
    }
  }

  void flush() {
    if (!mounted || pending.isEmpty) return;
    setState(() {
      final additions = pending.where((item) => itemIds.add(item.id)).toList();
      items.addAll(additions);
      catalog.addAll(additions);
      pending.clear();
    });
  }

  Future<void> selectDevice(UsbDevice value, {bool automatic = false}) async {
    if (importing) return;
    automaticScanRetries = automatic ? automaticScanRetries + 1 : 0;
    final generation = ++scanGeneration;
    lastMediaScan = DateTime.now();
    await mediaSubscription?.cancel();
    if (!mounted || generation != scanGeneration || importing) return;
    batchTimer?.cancel();
    batchTimer = null;
    thumbs.clear();
    thumbs.holdDuringScan = value.isAppleMobile;
    thumbs.scanning = true;
    tabs.index = 0;
    setState(() {
      device = value;
      items.clear();
      itemIds.clear();
      catalog.clear();
      catalog.isAppleMobile = value.isAppleMobile;
      selected.clear();
      copiedOriginalIds.clear();
      moveCapability = SourceDeletionCapability.unverified;
      pending.clear();
      error = null;
      scanWarning = null;
      thumbnailWarning = null;
      category = MediaCategory.all;
      folderKey = null;
      focusedMediaId = null;
      status = '';
      progress = null;
      loading = true;
      scanState = UsbScanState.scanning;
      scanProgress = const UsbScanProgress();
    });
    _resetAllScrollPositions();
    final currentProvider = provider!;
    final stream = currentProvider is UsbMediaScanAware
        ? (currentProvider as UsbMediaScanAware).scan(
            value,
            onProgress: (update) {
              if (mounted && generation == scanGeneration) {
                setState(() => scanProgress = update);
              }
            },
          )
        : currentProvider.media(value);
    mediaSubscription = stream.listen(
      (item) {
        if (!mounted || generation != scanGeneration) return;
        pending.add(item);
        batchTimer ??= Timer(const Duration(milliseconds: 500), () {
          if (!mounted || generation != scanGeneration) return;
          batchTimer = null;
          flush();
        });
      },
      onError: (Object e) {
        if (!mounted || generation != scanGeneration) return;
        debugPrint('Media scan failed: $e');
        batchTimer?.cancel();
        batchTimer = null;
        flush();
        thumbs.scanning = false;
        if (!importing) thumbs.resume();
        if (mounted) {
          setState(() {
            loading = false;
            scanState = items.isNotEmpty || e is UsbMediaScanIncomplete
                ? UsbScanState.incomplete
                : UsbScanState.failed;
            if (items.isNotEmpty) {
              scanWarning =
                  e is UsbMediaScanIncomplete &&
                      RegExp(
                        r'^\d+ device folders or files became unavailable while scanning\. Reload to retry them\.$',
                      ).hasMatch(e.message)
                  ? e.message
                  : 'Media scan stopped. Some items may be missing.';
            } else {
              error = value.isAppleMobile
                  ? 'Could not access iPhone media. Unlock it, tap Trust or Allow if prompted, and reconnect it. Check that Apple Devices is installed.'
                  : 'Could not read phone media. Unlock the phone and allow access.';
            }
          });
        }
      },
      onDone: () {
        if (!mounted || generation != scanGeneration) return;
        batchTimer?.cancel();
        batchTimer = null;
        flush();
        thumbs.scanning = false;
        if (!importing) thumbs.resume();
        final reconciled = catalog.matchesScan(
          objectIds: itemIds,
          photos: scanProgress.photosAccepted,
          videos: scanProgress.videosAccepted,
        );
        final discrepancy =
            provider is UsbMediaScanAware &&
            (scanProgress.mediaAccepted != items.length || !reconciled);
        setState(() {
          loading = false;
          scanState = discrepancy
              ? UsbScanState.incomplete
              : UsbScanState.complete;
          if (discrepancy) {
            scanWarning =
                'Catalog counts do not match discovery. Retry the scan.';
          }
        });
        debugPrint(
          'USB pipeline: ${scanProgress.enumeration?.toJson()} '
          'accepted=${provider is UsbMediaScanAware ? scanProgress.mediaAccepted : items.length} catalog=${catalog.totalCount} '
          'photos=${catalog.count(MediaCategory.photos)} videos=${catalog.count(MediaCategory.videos)} '
          'visible=${currentView().items.length} discrepancy=$discrepancy',
        );
        unawaited(_detectMoveCapability(value));
      },
      cancelOnError: true,
    );
  }

  Future<void> _detectMoveCapability(UsbDevice value) async {
    final generation = scanGeneration;
    var capability = SourceDeletionCapability.unverified;
    final currentProvider = provider;
    if (currentProvider is UsbSourceDeletionAware) {
      try {
        capability = await (currentProvider as UsbSourceDeletionAware)
            .sourceDeletionCapability(value);
      } catch (error) {
        debugPrint('Move capability detection failed: $error');
      }
    }
    if (mounted &&
        !importing &&
        generation == scanGeneration &&
        device?.id == value.id) {
      setState(() => moveCapability = capability);
    }
  }

  Future<void> _cancelScan() async {
    if (!loading) return;
    final generation = ++scanGeneration;
    batchTimer?.cancel();
    batchTimer = null;
    await mediaSubscription?.cancel();
    if (!mounted || generation != scanGeneration) return;
    flush();
    thumbs.scanning = false;
    if (!importing) thumbs.resume();
    setState(() {
      loading = false;
      scanState = UsbScanState.cancelled;
      scanWarning = 'Media scan stopped. Some items may be missing.';
    });
  }

  Future<void> _showPipelineDiagnostics() async {
    final counts = scanProgress.enumeration;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('USB pipeline diagnostics')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr(
                  'Counts at opening; discovery and previews may continue.',
                ),
              ),
              if (counts != null) ...[
                Text(
                  '${context.tr('USB objects enumerated')}: ${counts.objectsEnumerated}',
                ),
                Text(
                  '${context.tr('Container objects')}: ${counts.containers}',
                ),
                Text(
                  '${context.tr('Duplicate references')}: ${counts.duplicateReferences}',
                ),
                Text(
                  '${context.tr('Excluded non-media or unsupported')}: ${counts.excludedNonMedia}',
                ),
                if (counts.excludedSidecars != null)
                  Text(
                    '${context.tr('Excluded edit sidecars')}: ${counts.excludedSidecars}',
                  ),
                Text(
                  '${context.tr('Unclassified objects')}: ${counts.unclassified}',
                ),
                Text(
                  '${context.tr('Metadata unavailable')}: ${counts.metadataUnavailable}',
                ),
                Text(
                  '${context.tr('Unprocessed objects')}: ${counts.unprocessed}',
                ),
              ],
              Text(
                '${context.tr('Media accepted')}: ${provider is UsbMediaScanAware ? scanProgress.mediaAccepted : items.length}',
              ),
              Text('${context.tr('Catalog media')}: ${catalog.totalCount}'),
              Text(
                '${context.tr('Visible after filters')}: ${currentView().items.length}',
              ),
              Text(
                '${context.tr('Embedded metadata checked')}: ${scanProgress.captureMetadataChecked}',
              ),
              Text(
                '${context.tr('Metadata-marked screenshots')}: ${scanProgress.captureMetadataScreenshots}',
              ),
              ValueListenableBuilder<int>(
                valueListenable: thumbs.revision,
                builder: (_, _, _) => Text(
                  '${context.tr('Thumbnails loaded (session)')}: ${thumbs.loaded} · '
                  '${context.tr('Thumbnails unavailable')}: ${thumbs.unavailable} · '
                  '${context.tr('Thumbnail errors')}: ${thumbs.failed}',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('Close')),
          ),
        ],
      ),
    );
  }

  Future<void> _recordCopy(
    UsbDevice device,
    UsbMedia item,
    UsbCopyResult result,
  ) async {
    try {
      await copyHistory.add(
        CopyHistoryEntry(
          fileName: item.name,
          sourceObjectId: item.id,
          sourceFolder: mediaFolderPath(item),
          deviceId: device.id,
          deviceName: device.name,
          sourceSize: item.size,
          destinationPath: result.file.path,
          verified: result.sourceVerified,
          copiedAt: DateTime.now().toUtc(),
          sourceSha256: result.sourceVerified ? result.sha256 : null,
          video: item.video,
        ),
      );
    } catch (error) {
      debugPrint('Could not save copy history: $error');
    }
  }

  Future<void> chooseDestination() async {
    try {
      final path = await FilePicker.getDirectoryPath(
        dialogTitle: context.tr('Choose where to import photos and videos'),
      );
      if (path != null && mounted) setState(() => destination = path);
    } catch (e) {
      debugPrint('Folder selection failed: $e');
      if (mounted) setState(() => error = 'Could not choose a folder.');
    }
  }

  String formatCopyBytes(num bytes) {
    final units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final formatted = value.toStringAsFixed(unit == 0 ? 0 : 1);
    final localized = AppLocalizations.of(context).locale.languageCode == 'ru'
        ? formatted.replaceAll('.', ',')
        : formatted;
    return '$localized ${units[unit]}';
  }

  Future<void> startImport() async {
    final current = device;
    final folder = destination;
    if (current == null || folder == null || selected.isEmpty) return;
    final visibleIds = currentView().items.map((item) => item.id).toSet();
    final hidden = selected.difference(visibleIds).length;
    if (hidden > 0) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('Copy selected files?')),
          content: Text(
            '${context.tr('Selected files include items hidden by the current view')}: $hidden. ${context.tr('All selected files will be copied.')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.tr('Copy')),
            ),
          ],
        ),
      );
      if (approved != true || !mounted || device?.id != current.id) return;
    }
    final chosen = items.where((item) => selected.contains(item.id)).toList();
    final token = UsbImportCancellation();
    pollTimer?.cancel();
    thumbs.suspend();
    setState(() {
      importing = true;
      cancellation = token;
      progress = 0;
      error = null;
      status = 'Importing…';
      copyResults.clear();
      activeCopy = null;
      fileProgress = null;
      copySpeed = null;
      copyEta = null;
      copyBytes = 0;
      copyFileCount = chosen.length;
      copyTotalKnown = chosen.every(
        (item) => item.size != null && item.size! >= 0,
      );
      copyTotalBytes = chosen.fold<int>(
        0,
        (sum, item) => sum + (item.size ?? 0),
      );
    });
    copyRevision.value++;
    await _cancelScan();
    if (!mounted) return;
    var lastProgress = DateTime.fromMillisecondsSinceEpoch(0);
    final stopwatch = Stopwatch()..start();
    final speed = CopySpeed();
    final totalBytes = chosen.fold<int>(
      0,
      (sum, item) => sum + (item.size ?? 0),
    );
    var completedBytes = 0;
    var failedBytes = 0;
    var transferredBytes = 0;
    var index = 0;
    final speedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !importing) return;
      setState(() {
        copySpeed = speed.rate(stopwatch.elapsed);
        if (copySpeed == null || fileProgress == 1) copyEta = null;
      });
      copyRevision.value++;
    });
    try {
      final importer = UsbImporter(provider!);
      for (; index < chosen.length; index++) {
        token.check();
        final item = chosen[index];
        var previousBytes = 0;
        if (mounted) {
          setState(() {
            activeCopy = item.name;
            fileProgress = item.size == null ? null : 0;
          });
        }
        try {
          final result = await importer.copyOne(
            device: current,
            item: item,
            destination: Directory(folder),
            cancellation: token,
            onProgress: (bytes) {
              transferredBytes += bytes - previousBytes;
              previousBytes = bytes;
              speed.update(transferredBytes, stopwatch.elapsed);
              final now = DateTime.now();
              if (mounted &&
                  now.difference(lastProgress) >=
                      const Duration(milliseconds: 100)) {
                lastProgress = now;
                setState(() {
                  fileProgress = item.size == null || item.size == 0
                      ? null
                      : bytes / item.size!;
                  copyBytes = completedBytes + bytes;
                  progress = !copyTotalKnown || totalBytes == 0
                      ? null
                      : copyBytes / totalBytes;
                  copySpeed = speed.rate(stopwatch.elapsed);
                  copyEta = copyTotalKnown && fileProgress != 1
                      ? speed.remaining(
                          totalBytes - failedBytes - copyBytes,
                          stopwatch.elapsed,
                        )
                      : null;
                });
                copyRevision.value++;
              }
            },
          );
          copyResults.add((
            result.file.path,
            result.sourceVerified
                ? 'Copied and verified'
                : 'Copied; source could not be rechecked',
          ));
          await _recordCopy(current, item, result);
          selected.remove(item.id);
          completedBytes += item.size ?? 0;
        } on UsbImportCancelled {
          rethrow;
        } catch (e) {
          debugPrint('Copy failed for ${item.name}: $e');
          final code = e is FileSystemException ? e.osError?.errorCode : null;
          final reason = code == 112 || code == 28
              ? 'Not enough destination space'
              : code == 5 || code == 13
              ? 'Access denied'
              : e is FormatException &&
                    e.message == 'Source verification failed.'
              ? 'Verification failed'
              : 'Copy failed';
          copyResults.add((item.name, reason));
          failedBytes += item.size ?? 0;
        }
      }
      if (mounted) {
        setState(() {
          status = 'Copy finished. See results below.';
          progress = null;
          copyBytes = completedBytes;
        });
      }
    } on UsbImportCancelled {
      for (final item in chosen.skip(index)) {
        copyResults.add((item.name, 'Skipped'));
      }
      if (mounted) {
        setState(() {
          final Object? recovery = provider;
          status =
              recovery is UsbReadRecoveryAware &&
                  recovery.lastReadCleanup != null &&
                  recovery.lastReadCleanup != UsbReadCleanup.complete
              ? 'Copy cancelled. USB cleanup was incomplete. If media cannot be read, unlock or reconnect the phone, then refresh.'
              : 'Copy cancelled. Completed copies were kept.';
          progress = null;
        });
      }
    } catch (e) {
      debugPrint('Import failed: $e');
      if (mounted) {
        setState(() {
          error = 'Import stopped. Files already completed were kept.';
          progress = null;
        });
      }
    } finally {
      speedTimer.cancel();
      thumbs.resume();
      if (mounted) {
        setState(() {
          importing = false;
          cancellation = null;
          activeCopy = null;
          fileProgress = null;
          copySpeed = null;
          copyEta = null;
        });
        copyRevision.value++;
      }
      refreshDevices();
    }
  }

  void _toggleServiceFiles() {
    setState(() {
      catalog.showServiceFiles = !catalog.showServiceFiles;
      if (!catalog.showServiceFiles) {
        // Never leave an invisible service file selected for Copy.
        selected.removeAll(
          items.where(MediaCatalog.isServiceFile).map((item) => item.id),
        );
      }
      if (catalog.folder(folderKey) == null) folderKey = null;
      focusedMediaId = null;
    });
  }

  void showInFolder(UsbMedia item) {
    final key = catalog.sourceFolderKey(item);
    if (key == null || device == null) return;
    _saveCurrentScrollOffset();
    _tabScrollOffsets[MediaCategory.folders] = 0;
    _folderScrollOffsets[key] = 0;
    setState(() {
      category = MediaCategory.folders;
      folderKey = key;
      focusedMediaId = item.id;
      tabs.index = MediaCategory.folders.index;
    });
    _restoreScrollForCurrentTab();
  }

  Future<void> showDestination() async {
    final path = destination;
    if (path == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Destination')),
        content: SelectableText(path),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('Close')),
          ),
        ],
      ),
    );
  }

  void setOrigins(Set<MediaOrigin> value) {
    final next = Set<MediaOrigin>.of(value);
    setState(() => localOrigins = next);
    if (widget.settings != null) {
      unawaited(widget.settings!.setMediaOrigins(next));
    }
    _resetAllScrollPositions();
  }

  Future<void> showOriginFilters() async {
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: Text(context.tr('Media origin filters')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (device?.isAppleMobile == true)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      context.tr(
                        'Over iPhone USB, regular photos and videos in DCIM are listed under Unknown origin.',
                      ),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                for (final entry in MediaOrigin.values)
                  CheckboxListTile(
                    value: origins.contains(entry),
                    title: Text(
                      context.tr(switch (entry) {
                        MediaOrigin.camera => 'Captured with phone camera',
                        MediaOrigin.downloaded => 'Downloaded media',
                        MediaOrigin.screen =>
                          'Screenshots and screen recordings',
                        MediaOrigin.unknown => 'Unknown origin',
                      }),
                    ),
                    subtitle: Text(
                      AppLocalizations.of(context).locale.languageCode == 'ru'
                          ? AppLocalizations.of(context).count(
                              catalog.originCount(entry),
                              'элемент',
                              'элемента',
                              'элементов',
                            )
                          : AppLocalizations.of(context).count(
                              catalog.originCount(entry),
                              'item',
                              'items',
                              'items',
                            ),
                    ),
                    onChanged: (checked) {
                      final next = Set<MediaOrigin>.of(origins);
                      if (checked == true) {
                        next.add(entry);
                      } else {
                        next.remove(entry);
                      }
                      setOrigins(next);
                      refresh(() {});
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                setOrigins(MediaOrigin.values.toSet());
                refresh(() {});
              },
              child: Text(context.tr('Reset filters')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.tr('Done')),
            ),
          ],
        ),
      ),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(context.tr(message))));
  }

  Future<void> showCopyHistory() async {
    await showDialog<void>(
      context: context,
      builder: (_) => CopyHistoryDialog(store: copyHistory),
    );
  }

  Future<void> showCopiedOriginals() async {
    final current = device;
    if (current == null) {
      _showMessage('Connect the phone to show copied originals.');
      return;
    }
    final entries = await copyHistory.verifiedForDevice(current.id);
    if (!mounted) return;
    if (entries.isEmpty) {
      _showMessage('No verified copies are recorded for this device.');
      return;
    }
    final objectIds = <String>{
      for (final entry in entries)
        if (entry.sourceObjectId != null) entry.sourceObjectId!,
    };
    final pathKeys = <String>{
      for (final entry in entries)
        if (entry.sourceFolder != null)
          copiedOriginalMatchKey(
            entry.sourceFolder!,
            entry.fileName,
            entry.sourceSize,
          ),
    };
    final matched = <String>{
      for (final item in items)
        if (objectIds.contains(item.id) ||
            (mediaFolderPath(item).isNotEmpty &&
                pathKeys.contains(
                  copiedOriginalMatchKey(
                    mediaFolderPath(item),
                    item.name,
                    item.size,
                  ),
                )))
          item.id,
    };
    if (matched.isEmpty) {
      _showMessage(
        'The copied originals are not available in the current device view.',
      );
      return;
    }
    setState(() {
      copiedOriginalIds
        ..clear()
        ..addAll(matched);
      category = MediaCategory.all;
      folderKey = null;
      focusedMediaId = null;
      tabs.index = MediaCategory.all.index;
    });
    _scrollToTop();
    _showMessage(
      'Showing copied originals on this device. Verified copies are highlighted.',
    );
  }

  Future<void> showCopyDetails() async {
    final current = device;
    await showDialog<void>(
      context: context,
      builder: (context) => ValueListenableBuilder<int>(
        valueListenable: copyRevision,
        builder: (context, _, _) {
          final verified = copyResults
              .where((e) => e.$2 == 'Copied and verified')
              .length;
          final unverified = copyResults
              .where((e) => e.$2 == 'Copied; source could not be rechecked')
              .length;
          final skipped = copyResults.where((e) => e.$2 == 'Skipped').length;
          final failed = copyResults.length - verified - unverified - skipped;
          return AlertDialog(
            title: Text(context.tr('Transfer details')),
            content: SizedBox(
              width: 560,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (destination != null)
                      SelectableText(
                        '${context.tr('Destination')}: $destination',
                      ),
                    if (status.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(context.tr(status)),
                      ),
                    if (activeCopy != null) ...[
                      const SizedBox(height: 12),
                      Text('${context.tr('Current file')}: $activeCopy'),
                      Text(
                        '${context.tr('Copying')}${fileProgress == null ? '' : ': ${(fileProgress! * 100).clamp(0, 100).round()}%'}',
                      ),
                      LinearProgressIndicator(value: fileProgress),
                      const SizedBox(height: 8),
                      Text(
                        '${context.tr('Overall progress')}${progress == null ? '' : ': ${(progress! * 100).clamp(0, 100).round()}%'}',
                      ),
                      LinearProgressIndicator(value: progress),
                      Text(
                        '${formatCopyBytes(copyBytes)} / ${copyTotalKnown ? formatCopyBytes(copyTotalBytes) : context.tr('Unavailable')} · ${context.tr('Files completed')}: ${verified + unverified} / $copyFileCount',
                      ),
                      if (copySpeed != null)
                        Text(
                          '${formatCopyBytes(copySpeed!)}/${context.tr('s')}',
                        ),
                      Text(
                        copyEta == null
                            ? context.tr('Calculating remaining time…')
                            : copyEta!.inSeconds < 60
                            ? context.tr('Less than a minute remaining')
                            : '${context.tr('Estimated time remaining')} ${copyEta!.inMinutes} ${context.tr('min')} ${copyEta!.inSeconds % 60} ${context.tr('sec')}',
                      ),
                    ],
                    if (copyResults.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        '${context.tr('Copied')}: ${verified + unverified} · ${context.tr('Source verified')}: $verified · ${context.tr('Copied without source verification')}: $unverified · ${context.tr('Failed')}: $failed · ${context.tr('Skipped')}: $skipped',
                      ),
                      for (final result in copyResults)
                        SelectableText(
                          '${context.tr(result.$2)}: ${result.$1}',
                        ),
                    ],
                    if (verified + unverified > 0) ...[
                      const SizedBox(height: 12),
                      Text(
                        context.tr(
                          current?.isAppleMobile == true
                              ? 'Copied originals remain on the iPhone. Delete them in Photos on the iPhone when you no longer need them. Elio does not delete originals over USB.'
                              : 'Copied originals remain on the phone. Elio does not delete originals over USB. Remove them on the phone when you no longer need them.',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (verified > 0)
                TextButton.icon(
                  onPressed: () {
                    Navigator.pop(context);
                    unawaited(showCopiedOriginals());
                  },
                  icon: const Icon(
                    FluentIcons.checkmark_circle_24_regular,
                    size: 18,
                  ),
                  label: Text(context.tr('Show copied originals on device')),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(context.tr('Close')),
              ),
            ],
          );
        },
      ),
    );
  }

  String? _copyDisabledReason(BuildContext context) {
    if (importing) return context.tr('A copy is already in progress.');
    if (device == null) return context.tr('Connect a phone to copy files.');
    if (selected.isEmpty) {
      return context.tr('Select at least one file to copy.');
    }
    if (destination == null) {
      return context.tr('Choose a destination folder before copying.');
    }
    return null;
  }

  String _folderName(String path) {
    final parts = path
        .replaceAll('\\', '/')
        .split('/')
        .where((part) => part.isNotEmpty)
        .toList();
    return parts.isEmpty ? path : parts.last;
  }

  String _moveUnavailableMessage(BuildContext context) =>
      context.tr(switch (moveCapability) {
        SourceDeletionCapability.unsupported => 'Move is unavailable. This USB connection does not report delete support. Copy files and delete them on the phone.',
        SourceDeletionCapability.reportedAvailable => 'Move is unavailable. This device reports delete support, but Elio has not verified safe source deletion. Copy files and delete them on the phone.',
        SourceDeletionCapability.unverified => 'Move is unavailable. Safe source deletion has not been verified for this device. Copy files and delete them on the phone.',
      });

  Widget _selectionCount(BuildContext context) {
    final count = MaterialLocalizations.of(context)
        .formatDecimal(selected.length);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: context.tr('Selected'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(FluentIcons.checkmark_circle_24_regular, size: 18),
                const SizedBox(width: 4),
                Text(count, style: Theme.of(context).textTheme.labelLarge),
              ],
            ),
          ),
        ),
        if (selected.isNotEmpty)
          IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 30, height: 30),
            padding: EdgeInsets.zero,
            tooltip: context.tr('Clear selection'),
            onPressed: importing ? null : () => setState(selected.clear),
            icon: const Icon(FluentIcons.dismiss_24_regular, size: 16),
          ),
      ],
    );
  }

  Widget _toolbarSummary(BuildContext context, String? reason) {
    final theme = Theme.of(context);
    if (!importing && copyResults.isNotEmpty) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 34),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: showCopyDetails,
          icon: const Icon(FluentIcons.info_24_regular, size: 18),
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Text(
              context.tr(status),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      );
    }
    if (reason != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            FluentIcons.info_24_regular,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              reason,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      );
    }
    final path = destination;
    if (path != null) {
      return Tooltip(
        message: path,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(FluentIcons.folder_24_regular, size: 18),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                _folderName(path),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  List<Widget> _toolbarControls(BuildContext context, bool canCopy) {
    final compactPadding = const EdgeInsets.symmetric(horizontal: 12);
    const minimumSize = Size(0, 34);
    return [
      Tooltip(
        message: destination ?? context.tr('Choose folder'),
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: compactPadding,
            minimumSize: minimumSize,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: importing ? null : chooseDestination,
          icon: Icon(
            destination == null
                ? FluentIcons.folder_open_24_regular
                : FluentIcons.folder_24_regular,
            size: 18,
          ),
          label: Text(
            context.tr(destination == null ? 'Choose folder' : 'Change folder'),
          ),
        ),
      ),
      const SizedBox(width: 10),
      FilledButton.icon(
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: compactPadding,
          minimumSize: minimumSize,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: canCopy ? startImport : null,
        icon: const Icon(FluentIcons.copy_24_regular, size: 18),
        label: Text(context.tr('Copy')),
      ),
      if (importing) ...[
        SizedBox(width: 64, child: LinearProgressIndicator(value: progress)),
        if (progress != null)
          Text('${(progress! * 100).clamp(0, 100).round()}%'),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: context.tr('Cancel'),
          onPressed: cancellation?.cancel,
          icon: const Icon(FluentIcons.dismiss_24_regular, size: 20),
        ),
      ],
      const SizedBox(width: 10),
      PopupMenuButton<String>(
        tooltip: context.tr('More actions'),
        padding: EdgeInsets.zero,
        icon: const Icon(FluentIcons.more_horizontal_24_regular, size: 20),
        onSelected: (value) {
          if (value == 'details') showCopyDetails();
          if (value == 'destination') showDestination();
          if (value == 'originals') unawaited(showCopiedOriginals());
        },
        itemBuilder: (context) => [
          if (importing || copyResults.isNotEmpty || status.isNotEmpty)
            PopupMenuItem(
              value: 'details',
              child: Text(context.tr('Transfer details')),
            ),
          PopupMenuItem(
            value: 'originals',
            child: Text(context.tr('Show copied originals on device')),
          ),
          if (destination != null)
            PopupMenuItem(
              value: 'destination',
              child: Text(context.tr('Destination')),
            ),
          PopupMenuItem(
            enabled: false,
            child: Text(_moveUnavailableMessage(context)),
          ),
        ],
      ),
    ];
  }

  Widget _compactToolbar(BuildContext context) {
    final reason = _copyDisabledReason(context);
    final canCopy = reason == null;
    final controls = _toolbarControls(context, canCopy);
    return Container(
      key: const ValueKey('selection-toolbar'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest
            .withValues(alpha: .45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final summary = _toolbarSummary(context, reason);
          if (constraints.maxWidth >= 720) {
            return SizedBox(
              height: 40,
              child: Row(
                children: [
                  _selectionCount(context),
                  const SizedBox(width: 8),
                  Expanded(child: summary),
                  const SizedBox(width: 8),
                  ...controls,
                ],
              ),
            );
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  _selectionCount(context),
                  const SizedBox(width: 8),
                  Expanded(child: summary),
                ],
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: controls,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _scrollToTop() {
    if (scrollController.hasClients) scrollController.jumpTo(0);
  }

  List<_GalleryRow> _galleryRows(MediaView view, int columns) {
    if (identical(view, _rowView) && columns == _rowColumns) return _rows;
    _rowView = view;
    _rowColumns = columns;
    final rows = <_GalleryRow>[];
    for (final group in view.groups) {
      rows.add(_GalleryRow.header(group));
      for (var i = 0; i < group.items.length; i += columns) {
        rows.add(
          _GalleryRow.items(
            group.items.sublist(i, (i + columns).clamp(0, group.items.length)),
          ),
        );
      }
    }
    return _rows = rows;
  }

  bool get _externalHeicSupported =>
      widget.externalMediaLauncher != null || (!kIsWeb && Platform.isWindows);

  Future<void> _openMedia(
    UsbDevice device,
    UsbMedia item,
    List<UsbMedia> visibleItems,
  ) async {
    if (widget.settings?.openHeicExternally == true &&
        _externalHeicSupported &&
        isHeicMedia(item)) {
      final currentProvider = provider;
      if (currentProvider == null) return;
      final stager = ExternalMediaStager(
        currentProvider,
        device,
        item,
        root: widget.externalStagingRoot,
      );
      final launcher =
          widget.externalMediaLauncher ?? const WindowsExternalMediaLauncher();
      await showDialog<ExternalHeicOpenResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ExternalHeicOpenDialog(
          stager: stager,
          launcher: launcher,
          fileName: item.name,
        ),
      );
      return;
    }
    thumbs.suspend();
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MediaViewer(
            provider: provider!,
            device: device,
            items: visibleItems,
            initialIndex: visibleItems.indexOf(item),
            previewFor: (entry) => thumbs.get(provider!, device, entry),
            settings: widget.settings,
            externalMediaLauncher: widget.externalMediaLauncher,
            externalStagingRoot: widget.externalStagingRoot,
          ),
        ),
      );
    } finally {
      thumbs.resume();
      if (mounted) setState(() {});
    }
  }

  Widget _mediaOverlayControl({required Key key, required Widget child}) =>
      Container(
        key: key,
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .58),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white.withValues(alpha: .55)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: .35),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Center(child: child),
      );

  Widget _mediaCard(
    UsbDevice device,
    UsbMedia item,
    List<UsbMedia> visibleItems,
  ) {
    final checked = selected.contains(item.id);
    final copiedOriginal = copiedOriginalIds.contains(item.id);
    const radius = BorderRadius.all(Radius.circular(12));
    void toggle() => setState(() {
      if (checked) {
        selected.remove(item.id);
      } else {
        selected.add(item.id);
      }
    });
    return Card(
      key: ValueKey('media-card-${item.id}'),
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: focusedMediaId == item.id && category == MediaCategory.folders
            ? BorderSide(color: Theme.of(context).colorScheme.primary, width: 3)
            : copiedOriginal
            ? const BorderSide(color: Colors.green, width: 2)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: radius,
        onTap: importing ? null : toggle,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _ThumbnailImage(
                    cache: thumbs,
                    provider: provider!,
                    device: device,
                    item: item,
                    onImageError: (error, stack) {
                      if (mounted && thumbnailWarning == null) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && thumbnailWarning == null) {
                            setState(
                              () => thumbnailWarning =
                                  'Some previews could not be decoded.',
                            );
                          }
                        });
                      }
                    },
                  ),
                  Positioned.fill(
                    child: InkWell(
                      onTap: importing
                          ? null
                          : () => _openMedia(device, item, visibleItems),
                    ),
                  ),
                  Positioned(
                    right: 4,
                    top: 4,
                    child: Tooltip(
                      message: context.tr(
                        checked ? 'Deselect item' : 'Select item',
                      ),
                      child: _mediaOverlayControl(
                        key: const ValueKey('media-select-control'),
                        child: SizedBox(
                          width: 32,
                          height: 32,
                          child: Checkbox(
                            value: checked,
                            onChanged: importing ? null : (_) => toggle(),
                            semanticLabel: context.tr(
                              checked ? 'Deselect item' : 'Select item',
                            ),
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(4),
                            ),
                            side: const BorderSide(
                              color: Colors.white,
                              width: 2,
                            ),
                            fillColor: WidgetStateProperty.resolveWith((
                              states,
                            ) {
                              if (!states.contains(WidgetState.selected)) {
                                return Colors.transparent;
                              }
                              return states.contains(WidgetState.disabled)
                                  ? Colors.white70
                                  : Colors.white;
                            }),
                            checkColor: Colors.black,
                            overlayColor: WidgetStateProperty.resolveWith((
                              states,
                            ) {
                              if (states.contains(WidgetState.pressed)) {
                                return Colors.white.withValues(alpha: .18);
                              }
                              if (states.contains(WidgetState.hovered) ||
                                  states.contains(WidgetState.focused)) {
                                return Colors.white.withValues(alpha: .12);
                              }
                              return Colors.transparent;
                            }),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (category != MediaCategory.folders)
                    Positioned(
                      left: 4,
                      top: 4,
                      child: PopupMenuButton<String>(
                        tooltip: context.tr('Media actions'),
                        padding: EdgeInsets.zero,
                        icon: _mediaOverlayControl(
                          key: const ValueKey('media-actions-control'),
                          child: const Icon(
                            FluentIcons.more_horizontal_24_regular,
                            size: 20,
                            color: Colors.white,
                          ),
                        ),
                        onSelected: (_) => showInFolder(item),
                        itemBuilder: (context) => [
                          PopupMenuItem(
                            value: 'folder',
                            enabled: catalog.sourceFolderKey(item) != null,
                            child: Text(
                              context.tr(
                                catalog.sourceFolderKey(item) == null
                                    ? 'Source folder unavailable'
                                    : 'Show in folder',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (item.video)
                    const Positioned(
                      left: 8,
                      bottom: 8,
                      child: Icon(
                        FluentIcons.video_24_regular,
                        color: Colors.white,
                      ),
                    ),
                  if (item.video && item.duration != null)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .65),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          child: Text(
                            formatUsbDuration(item.duration!),
                            style: Theme.of(context).textTheme.labelMedium
                                ?.copyWith(color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (copiedOriginal)
                    Tooltip(
                      message: context.tr('Source verified'),
                      child: const Icon(
                        FluentIcons.checkmark_circle_24_regular,
                        size: 16,
                        color: Colors.green,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _galleryRowGap = 8.0;
  static const _galleryCardAspectRatio = .82;

  double _galleryHeaderExtent(BuildContext context) {
    // Keep the header extent deterministic so the gallery can seek. The text
    // is single-line and clipped to this extent if a large text scale is used.
    final scaled = MediaQuery.textScalerOf(context).scale(16);
    return 26 + scaled * 1.8;
  }

  String _dateHeader(BuildContext context, MediaDateGroup group) {
    if (group.day == null) return context.tr('Date unavailable');
    final label = switch (group.kind) {
      MediaDateKind.authored => 'Content date',
      MediaDateKind.created => 'File created',
      MediaDateKind.modified => 'File modified',
      MediaDateKind.unknown => 'Date unavailable',
    };
    return '${MaterialLocalizations.of(context).formatFullDate(group.day!)} · ${context.tr(label)}';
  }

  Widget _gallery(UsbDevice device, MediaView view) => LayoutBuilder(
    builder: (context, constraints) {
      final (tileWidth, maxColumns) = switch (gridDensity) {
        GalleryGridDensity.comfortable => (190.0, 8),
        GalleryGridDensity.compact => (140.0, 10),
        GalleryGridDensity.dense => (108.0, 12),
      };
      final columns = (constraints.maxWidth / tileWidth).ceil().clamp(
        1,
        maxColumns,
      );
      final rows = _galleryRows(view, columns);
      // Rows and date headers have a known main-axis extent. Giving the sliver
      // that extent lets it seek to a restored offset arithmetically instead
      // of laying out (and requesting thumbnails for) every preceding row.
      final cardWidth =
          ((constraints.maxWidth - _galleryRowGap * (columns - 1)) / columns)
              .clamp(1.0, double.infinity);
      final rowExtent = cardWidth / _galleryCardAspectRatio + _galleryRowGap;
      final headerExtent = _galleryHeaderExtent(context);
      double rowHeight(int index) =>
          rows[index].group == null ? rowExtent : headerExtent;
      final filterActive = origins.length != MediaOrigin.values.length;
      final totalInTab = catalog.unfilteredItemCount(
        category,
        folderKey: folderKey,
      );
      final hiddenInTab = (totalInTab - view.items.length).clamp(0, totalInTab);
      return CustomScrollView(
        key: const ValueKey('media-gallery'),
        controller: scrollController,
        slivers: [
          if (filterActive &&
              (view.items.isNotEmpty || view.folders.isNotEmpty))
            SliverToBoxAdapter(
              child: Container(
                key: const ValueKey('active-filter-banner'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(
                      FluentIcons.filter_24_regular,
                      size: 18,
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        context.tr(
                          hiddenInTab > 0
                              ? 'Origin filter active: showing ${view.items.length} of $totalInTab ($hiddenInTab hidden).'
                              : 'Origin filter active.',
                        ),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context)
                              .colorScheme
                              .onSecondaryContainer,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => setOrigins(MediaOrigin.values.toSet()),
                      icon: const Icon(
                        FluentIcons.filter_dismiss_24_regular,
                        size: 18,
                      ),
                      label: Text(context.tr('Reset filters')),
                    ),
                  ],
                ),
              ),
            ),
          if (category == MediaCategory.folders &&
              focusedMediaId != null &&
              view.items.any((item) => item.id == focusedMediaId))
            SliverToBoxAdapter(
              child: Card(
                color: Theme.of(context).colorScheme.primaryContainer,
                child: ListTile(
                  leading: const Icon(FluentIcons.location_24_regular),
                  title: Text(
                    view.items
                        .firstWhere((item) => item.id == focusedMediaId)
                        .name,
                  ),
                  subtitle: Text(context.tr('Located in this folder')),
                ),
              ),
            ),
          if (view.folders.isNotEmpty)
            SliverList.builder(
              itemCount: view.folders.length,
              itemBuilder: (context, index) {
                final folder = view.folders[index];
                return Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    leading: const Icon(FluentIcons.folder_24_regular),
                    title: Text(folder.name),
                    subtitle: Text(
                      AppLocalizations.of(context).locale.languageCode == 'ru'
                          ? AppLocalizations.of(context)
                                .count(folder.total, 'файл', 'файла', 'файлов')
                          : AppLocalizations.of(context)
                                .count(folder.total, 'item', 'items', 'items'),
                    ),
                    trailing: const Icon(FluentIcons.chevron_right_24_regular),
                    onTap: importing
                        ? null
                        : () {
                            _saveCurrentScrollOffset();
                            _folderScrollOffsets[folder.key] ??= 0;
                            setState(() {
                              folderKey = folder.key;
                              focusedMediaId = null;
                            });
                            _restoreScrollForCurrentTab();
                          },
                  ),
                );
              },
            ),
          SliverVariedExtentList.builder(
            itemCount: rows.length,
            itemExtentBuilder: (index, _) => rowHeight(index),
            itemBuilder: (context, index) {
              final row = rows[index];
              final group = row.group;
              if (group != null) {
                return SizedBox(
                  key: ValueKey('gallery-header-${group.day}-${group.kind}'),
                  height: headerExtent,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 16, bottom: 10),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _dateHeader(context, group),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                );
              }
              return Padding(
                key: ValueKey('gallery-row-${row.items.first.id}'),
                padding: const EdgeInsets.only(bottom: _galleryRowGap),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < columns; i++) ...[
                      if (i > 0) const SizedBox(width: _galleryRowGap),
                      Expanded(
                        child: i < row.items.length
                            ? AspectRatio(
                                aspectRatio: _galleryCardAspectRatio,
                                child: _mediaCard(
                                  device,
                                  row.items[i],
                                  view.items,
                                ),
                              )
                            : const SizedBox(),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          if (view.items.isEmpty &&
              view.folders.isEmpty &&
              !loading &&
              error == null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr(
                        filterActive
                            ? 'No media matches the selected filters.'
                            : category == MediaCategory.folders
                            ? 'No accessible media folders here.'
                            : 'No media in this category.',
                      ),
                    ),
                    if (filterActive && totalInTab > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          context.tr(
                            device.isAppleMobile &&
                                    !origins.contains(MediaOrigin.unknown)
                                ? 'Origin filter hides ${totalInTab == 1 ? '1 item' : 'all $totalInTab items'} in this tab. Over iPhone USB, regular photos and videos in DCIM are listed under Unknown origin.'
                                : 'Origin filter hides ${totalInTab == 1 ? '1 item' : 'all $totalInTab items'} in this tab.',
                          ),
                          key: const ValueKey('active-filter-empty-details'),
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ),
                    if (filterActive)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: TextButton.icon(
                          onPressed: () =>
                              setOrigins(MediaOrigin.values.toSet()),
                          icon: const Icon(
                            FluentIcons.filter_24_regular,
                            size: 18,
                          ),
                          label: Text(context.tr('Reset filters')),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );

  String _connectionStatusText(BuildContext context) {
    if (deviceError != null) return context.tr('Connection error');
    if (status == 'Device disconnected.') {
      return context.tr('Device disconnected');
    }
    if (device == null && devices.isEmpty) {
      return context.tr(
        discovering ? 'Looking for devices' : 'No accessible device found',
      );
    }
    if (device == null && devices.isNotEmpty) {
      return context.tr('Device detected');
    }
    if (loading) return context.tr('Waiting for phone access');
    if (error != null && items.isEmpty) {
      return context.tr(
        'Your phone is not accessible yet. Check the unlock state and USB permissions.',
      );
    }
    return context.tr('Connected and ready');
  }

  @override
  Widget build(BuildContext context) {
    final current = device;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('Import from phone'),
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
              ),
              IconButton(
                onPressed: importing ? null : showCopyHistory,
                tooltip: context.tr('Copy history'),
                icon: const Icon(FluentIcons.history_24_regular),
              ),
              IconButton(
                onPressed: importing ? null : refreshDevices,
                tooltip: context.tr('Refresh devices'),
                icon: const Icon(FluentIcons.arrow_clockwise_24_regular),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (provider == null)
            Expanded(
              child: Center(
                child: Text(
                  context.tr(
                    'USB import is not available on this platform yet. Wi-Fi transfer remains available under Nearby.',
                  ),
                ),
              ),
            )
          else if (current == null) ...[
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: ConnectionAssistant(
                    status: _connectionStatusText(context),
                    discovering: discovering,
                    error: deviceError ?? error,
                    onRefresh: () => unawaited(refreshDevices()),
                    deviceChoices: [
                      if (devices.length > 1)
                        for (final entry in devices)
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                            ),
                            title: Text(entry.name),
                            subtitle: Text(
                              entry.isAppleMobile
                                  ? 'iPhone or iPad · ${entry.manufacturer}'
                                  : entry.manufacturer,
                            ),
                            onTap: () => selectDevice(entry),
                          ),
                    ],
                  ),
                ),
              ),
            ),
          ] else ...[
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight:
                    MediaQuery.sizeOf(context).height *
                    (scanPanelCollapsed
                        ? 0.16
                        : category == MediaCategory.screenshots
                        ? 0.20
                        : 0.24),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          FluentIcons.phone_24_regular,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            current.name.isEmpty
                                ? context.tr('Portable device')
                                : current.name,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (devices.length > 1)
                          TextButton(
                            onPressed: importing
                                ? null
                                : () async {
                                    await _cancelScan();
                                    if (mounted) setState(() => device = null);
                                  },
                            child: Text(context.tr('Change device')),
                          ),
                        TextButton(
                          onPressed: importing
                              ? null
                              : () => selectDevice(current),
                          child: Text(context.tr('Reload media')),
                        ),
                        IconButton(
                          tooltip: context.tr('USB pipeline diagnostics'),
                          onPressed: _showPipelineDiagnostics,
                          icon: const Icon(FluentIcons.info_24_regular),
                        ),
                        IconButton(
                          key: const ValueKey('toggle-scan-panel'),
                          tooltip: context.tr(
                            scanPanelCollapsed
                                ? 'Expand scan details'
                                : 'Collapse scan details',
                          ),
                          onPressed: () =>
                              setScanPanelCollapsed(!scanPanelCollapsed),
                          icon: Icon(
                            scanPanelCollapsed
                                ? FluentIcons.chevron_down_24_regular
                                : FluentIcons.chevron_up_24_regular,
                          ),
                        ),
                      ],
                    ),
                    if (!scanPanelCollapsed) ...[
                      Text(
                        [
                          if (current.isAppleMobile) 'iPhone or iPad',
                          if (current.description.isNotEmpty &&
                              current.description != current.name)
                            current.description,
                          if (current.manufacturer.isNotEmpty)
                            current.manufacturer,
                          if (current.description.isEmpty &&
                              current.manufacturer.isEmpty)
                            context.tr('USB device'),
                          context.tr('Connected via USB'),
                          if (error == null)
                            context.tr(
                              loading
                                  ? 'Scanning media…'
                                  : 'Connected and ready',
                            ),
                        ].join(' · '),
                        style: Theme.of(context).textTheme.bodyMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (current.isAppleMobile)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            context.tr(
                              'Only media exposed over USB is shown. The iPhone may convert files; choose Keep Originals in Settings > Apps > Photos to prevent conversion. Download iCloud originals to the phone first.',
                            ),
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                      const SizedBox(height: 10),
                    ],
                    if (loading) const LinearProgressIndicator(),
                    if (scanPanelCollapsed) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Tooltip(
                              message: scanProgress.lastError ?? '',
                              child: Text(
                                '${context.tr(switch (scanState) {
                                  UsbScanState.scanning => 'Scanning media…',
                                  UsbScanState.complete => 'Scan completed.',
                                  UsbScanState.incomplete => 'Scan incomplete — some folders or objects could not be read.',
                                  UsbScanState.failed => 'Scan failed — retry available.',
                                  UsbScanState.cancelled => 'Scan cancelled — results may be incomplete.',
                                  UsbScanState.idle => 'Waiting for phone access',
                                })} · '
                                '${context.tr('Media discovered')}: ${items.length} · '
                                '${context.tr('Photos')}: ${catalog.count(MediaCategory.photos)} · '
                                '${context.tr('Videos')}: ${catalog.count(MediaCategory.videos)}'
                                '${scanProgress.errors > 0 ? ' · ${context.tr('Enumeration errors')}: ${scanProgress.errors}' : ''}',
                                key: const ValueKey('compact-scan-status'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                          ),
                          if (loading)
                            TextButton(
                              onPressed: importing ? null : _cancelScan,
                              child: Text(context.tr('Stop scan')),
                            )
                          else if (scanState != UsbScanState.complete)
                            TextButton(
                              onPressed: importing
                                  ? null
                                  : () => selectDevice(current),
                              child: Text(context.tr('Retry')),
                            ),
                        ],
                      ),
                    ] else ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              context.tr(switch (scanState) {
                                UsbScanState.scanning => 'Scanning media…',
                                UsbScanState.complete => 'Scan completed.',
                                UsbScanState.incomplete => 'Scan incomplete — some folders or objects could not be read.',
                                UsbScanState.failed =>
                                  'Scan failed — retry available.',
                                UsbScanState.cancelled =>
                                  'Scan cancelled — results may be incomplete.',
                                UsbScanState.idle => 'Waiting for phone access',
                              }),
                            ),
                          ),
                          if (loading)
                            TextButton(
                              onPressed: importing ? null : _cancelScan,
                              child: Text(context.tr('Stop scan')),
                            )
                          else if (scanState != UsbScanState.complete)
                            TextButton(
                              onPressed: importing
                                  ? null
                                  : () => selectDevice(current),
                              child: Text(context.tr('Retry')),
                            ),
                        ],
                      ),
                      Tooltip(
                        message: scanProgress.lastError ?? '',
                        child: Text(
                          '${context.tr('Media discovered')}: ${items.length} · '
                          '${context.tr('Photos')}: ${catalog.count(MediaCategory.photos)} · '
                          '${context.tr('Videos')}: ${catalog.count(MediaCategory.videos)} · '
                          '${context.tr('Folders visited')}: ${scanProgress.foldersVisited} · '
                          '${context.tr('Enumeration errors')}: ${scanProgress.errors}',
                        ),
                      ),
                    ],
                    if (error != null)
                      Text(
                        context.tr(error!),
                        maxLines: scanPanelCollapsed ? 1 : null,
                        overflow: scanPanelCollapsed
                            ? TextOverflow.ellipsis
                            : null,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    if (deviceError != null)
                      Text(
                        context.tr(
                          items.isEmpty ? deviceError! : 'Could not refresh device status. Existing media remains available.',
                        ),
                        maxLines: scanPanelCollapsed ? 1 : null,
                        overflow: scanPanelCollapsed
                            ? TextOverflow.ellipsis
                            : null,
                        style: TextStyle(
                          color: items.isEmpty
                              ? Theme.of(context).colorScheme.error
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    if (scanWarning != null)
                      Text(
                        context.tr(scanWarning!),
                        maxLines: scanPanelCollapsed ? 1 : null,
                        overflow: scanPanelCollapsed
                            ? TextOverflow.ellipsis
                            : null,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    if (thumbnailWarning != null)
                      Text(
                        context.tr(thumbnailWarning!),
                        maxLines: scanPanelCollapsed ? 1 : null,
                        overflow: scanPanelCollapsed
                            ? TextOverflow.ellipsis
                            : null,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    if (!loading && items.isEmpty && error == null)
                      Text(
                        context.tr(
                          current.isAppleMobile
                              ? 'No accessible media. Unlock the iPhone, tap Trust or Allow if prompted, and reload. If it remains unavailable, reconnect it and check that Apple Devices is installed.'
                              : 'No accessible photos or videos. Unlock the phone and allow photo access or select File Transfer, then reload.',
                        ),
                        maxLines: scanPanelCollapsed ? 1 : null,
                        overflow: scanPanelCollapsed
                            ? TextOverflow.ellipsis
                            : null,
                      ),
                    SizedBox(height: scanPanelCollapsed ? 4 : 10),
                  ],
                ),
              ),
            ),
            TabBar(
              controller: tabs,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              onTap: (index) {
                final nextCategory = MediaCategory.values[index];
                _saveCurrentScrollOffset();
                setState(() {
                  if (category == MediaCategory.folders &&
                      nextCategory == MediaCategory.folders) {
                    folderKey = null;
                    focusedMediaId = null;
                  }
                  category = nextCategory;
                });
                _restoreScrollForCurrentTab();
              },
              tabs: [
                for (final entry in MediaCategory.values)
                  Tab(
                    text:
                        '${context.tr(switch (entry) {
                          MediaCategory.all => 'All',
                          MediaCategory.photos => 'Photos',
                          MediaCategory.screenshots => 'Screenshots',
                          MediaCategory.videos => 'Videos',
                          MediaCategory.folders => 'Folders',
                        })} (${catalog.count(entry)})',
                  ),
              ],
            ),
            if (current.isAppleMobile && category == MediaCategory.screenshots)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  context.tr(
                    'Some iPhone screenshots cannot be identified over USB. Recognition uses explicit names, folders and supported embedded capture metadata. Other images remain in Photos and All.',
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (catalog.serviceCount > 0)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  key: const ValueKey('service-files-bar'),
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.trf(
                              catalog.showServiceFiles
                                  ? 'Service files shown: {count}'
                                  : 'Service files hidden: {count}',
                              {'count': '${catalog.serviceCount}'},
                            ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (scanProgress.skippedServiceFolders > 0)
                            Text(
                              context.trf(
                                'Folders protected by Android: {count}',
                                {
                                  'count':
                                      '${scanProgress.skippedServiceFolders}',
                                },
                              ),
                              key: const ValueKey('protected-folders-note'),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('toggle-service-files'),
                      onPressed: importing ? null : _toggleServiceFiles,
                      child: Text(
                        context.tr(catalog.showServiceFiles ? 'Hide' : 'Show'),
                      ),
                    ),
                  ],
                ),
              ),
            if (category == MediaCategory.folders && folderKey != null)
              Row(
                children: [
                  IconButton(
                    tooltip: context.tr('Back to parent folder'),
                    onPressed: () {
                      _saveCurrentScrollOffset();
                      setState(() {
                        folderKey = catalog.folder(folderKey)?.parentKey;
                        focusedMediaId = null;
                      });
                      _restoreScrollForCurrentTab();
                    },
                    icon: const Icon(FluentIcons.arrow_left_24_regular),
                  ),
                  Expanded(
                    child: Text(
                      catalog
                          .folderPath(folderKey)
                          .map((folder) => folder.name)
                          .join(' / '),
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            Builder(
              builder: (context) {
                final view = currentView();
                final visible = view.items;
                final l10n = AppLocalizations.of(context);
                final russian = l10n.locale.languageCode == 'ru';
                final itemCount = russian
                    ? l10n.count(
                        visible.length,
                        'элемент',
                        'элемента',
                        'элементов',
                      )
                    : l10n.count(visible.length, 'item', 'items', 'items');
                final folderCount = russian
                    ? l10n.count(view.folders.length, 'папка', 'папки', 'папок')
                    : l10n.count(
                        view.folders.length,
                        'folder',
                        'folders',
                        'folders',
                      );
                final allSelected =
                    visible.isNotEmpty &&
                    visible.every((item) => selected.contains(item.id));
                final selectedText = MaterialLocalizations.of(context)
                    .formatDecimal(selected.length);
                return Padding(
                  padding: const EdgeInsets.only(top: 8.0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${russian ? 'Выбрано $selectedText' : '$selectedText selected'} · $itemCount${view.folders.isEmpty ? '' : ' · $folderCount'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton(
                        onPressed: importing || visible.isEmpty
                            ? null
                            : () => setState(() {
                                if (allSelected) {
                                  selected.removeAll(
                                    visible.map((item) => item.id),
                                  );
                                } else {
                                  selected.addAll(
                                    visible.map((item) => item.id),
                                  );
                                }
                              }),
                        child: Text(
                          context.tr(
                            allSelected ? 'Clear selection' : 'Select all',
                          ),
                        ),
                      ),
                      PopupMenuButton<GalleryGridDensity>(
                        key: const ValueKey('grid-density-button'),
                        tooltip: context.tr('Grid density'),
                        enabled: !importing,
                        onSelected: setGridDensity,
                        icon: const Icon(FluentIcons.grid_24_regular),
                        itemBuilder: (context) => [
                          for (final entry in GalleryGridDensity.values)
                            CheckedPopupMenuItem<GalleryGridDensity>(
                              value: entry,
                              checked: gridDensity == entry,
                              child: Text(
                                context.tr(switch (entry) {
                                  GalleryGridDensity.comfortable =>
                                    'Comfortable grid',
                                  GalleryGridDensity.compact => 'Compact grid',
                                  GalleryGridDensity.dense => 'Dense grid',
                                }),
                              ),
                            ),
                        ],
                      ),
                      IconButton(
                        tooltip: context.tr('Media origin filters'),
                        onPressed: importing ? null : showOriginFilters,
                        icon: Badge(
                          isLabelVisible:
                              origins.length != MediaOrigin.values.length,
                          child: const Icon(FluentIcons.filter_24_regular),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 14),
            Expanded(child: _gallery(current, currentView())),
            const SizedBox(
              key: ValueKey('selection-toolbar-spacing'),
              height: 8,
            ),
            _compactToolbar(context),
          ],
        ],
      ),
    );
  }
}
