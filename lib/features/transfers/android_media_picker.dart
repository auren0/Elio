import 'dart:async';

import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';

enum MediaFilter { all, photos, videos }

class AndroidMediaItem {
  const AndroidMediaItem({
    required this.token,
    required this.sessionId,
    required this.uri,
    required this.name,
    required this.mimeType,
    required this.size,
    required this.duration,
    required this.dateAdded,
    required this.mediaId,
    required this.volume,
    required this.generation,
    required this.storeVersion,
    required this.expiresAt,
    required this.rawMap,
  });

  factory AndroidMediaItem.fromMap(Map<dynamic, dynamic> map) {
    final stringMap = map.map((key, value) => MapEntry(key.toString(), value));
    return AndroidMediaItem(
      token: stringMap['token'] as String? ?? '',
      sessionId: stringMap['sessionId'] as String? ?? '',
      uri: stringMap['uri'] as String? ?? '',
      name: stringMap['name'] as String? ?? '',
      mimeType: stringMap['mimeType'] as String? ?? '',
      size: (stringMap['size'] as num?)?.toInt() ?? 0,
      duration: (stringMap['duration'] as num?)?.toInt() ?? 0,
      dateAdded: (stringMap['dateAdded'] as num?)?.toInt() ?? 0,
      mediaId: (stringMap['mediaId'] as num?)?.toInt() ?? 0,
      volume: stringMap['volume'] as String? ?? 'external',
      generation: (stringMap['generation'] as num?)?.toInt() ?? 0,
      storeVersion: stringMap['storeVersion'] as String? ?? '',
      expiresAt: (stringMap['expiresAt'] as num?)?.toInt() ?? 0,
      rawMap: stringMap,
    );
  }

  final String token;
  final String sessionId;
  final String uri;
  final String name;
  final String mimeType;
  final int size;
  final int duration; // in milliseconds
  final int dateAdded; // in seconds
  final int mediaId;
  final String volume;
  final int generation;
  final String storeVersion;
  final int expiresAt;
  final Map<String, dynamic> rawMap;

  bool get isImage => mimeType.startsWith('image/');
  bool get isVideo => mimeType.startsWith('video/');

  String get formattedDuration {
    if (duration <= 0) return '';
    final totalSeconds = (duration / 1000).round();
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    final secondsStr = seconds.toString().padLeft(2, '0');
    if (minutes < 60) {
      return '$minutes:$secondsStr';
    }
    final hours = minutes ~/ 60;
    final remMinutes = (minutes % 60).toString().padLeft(2, '0');
    return '$hours:$remMinutes:$secondsStr';
  }

  String get formattedSize {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    if (size < 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

class CompanionThumbnailManager {
  CompanionThumbnailManager._();
  static final CompanionThumbnailManager instance =
      CompanionThumbnailManager._();

  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _inflight = {};

  Future<Uint8List?> getThumbnail(
    MethodChannel channel,
    String token, {
    int width = 256,
    int height = 256,
  }) async {
    final key = '$token-$width-$height';
    final cached = _cache[key];
    if (cached != null) return cached;

    if (_inflight.containsKey(key)) {
      return _inflight[key];
    }

    final future = _load(channel, token, width, height, key);
    _inflight[key] = future;
    return future;
  }

  Future<Uint8List?> _load(
    MethodChannel channel,
    String token,
    int width,
    int height,
    String key,
  ) async {
    try {
      final bytes = await channel.invokeMethod<Uint8List>('thumbnail', {
        'token': token,
        'width': width,
        'height': height,
      });
      if (bytes != null && bytes.isNotEmpty) {
        if (_cache.length > 500) {
          _cache.remove(_cache.keys.first);
        }
        _cache[key] = bytes;
      }
      return bytes;
    } catch (_) {
      return null;
    } finally {
      _inflight.remove(key);
    }
  }

  void clear() {
    _cache.clear();
    _inflight.clear();
  }
}

class AndroidMediaGalleryPicker extends StatefulWidget {
  const AndroidMediaGalleryPicker({
    super.key,
    this.channel = const MethodChannel('elio/android_companion'),
    this.eventsChannel = const MethodChannel('elio/android_companion_events'),
    this.initialSelectedTokens = const [],
    this.maxSelection = 100,
  });

  final MethodChannel channel;

  /// Native -> Dart: `mediaChanged` when MediaStore reports new media.
  final MethodChannel eventsChannel;
  final List<String> initialSelectedTokens;
  final int maxSelection;

  @override
  State<AndroidMediaGalleryPicker> createState() =>
      _AndroidMediaGalleryPickerState();
}

class _AndroidMediaGalleryPickerState extends State<AndroidMediaGalleryPicker>
    with WidgetsBindingObserver {
  final List<AndroidMediaItem> _allItems = [];
  final List<String> _selectedTokens = [];
  MediaFilter _filter = MediaFilter.all;
  bool _loading = true;
  String? _errorMessage;
  bool _isPartialAccess = false;
  bool _confirming = false;

  Timer? _refreshTimer;
  bool _reloading = false;
  bool _reloadQueued = false;

  @override
  void initState() {
    super.initState();
    _selectedTokens.addAll(widget.initialSelectedTokens);
    WidgetsBinding.instance.addObserver(this);
    widget.eventsChannel.setMethodCallHandler((call) async {
      if (call.method == 'mediaChanged') _scheduleRefresh();
    });
    _loadMedia();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.eventsChannel.setMethodCallHandler(null);
    _refreshTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _scheduleRefresh();
  }

  /// Reloads quietly (no spinner, selection kept); merges bursts of changes.
  void _scheduleRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = Timer(const Duration(milliseconds: 250), () async {
      if (!mounted || _confirming) return;
      if (_loading || _reloading) {
        _reloadQueued = true;
        return;
      }
      _reloading = true;
      try {
        await _loadMedia(silent: true);
      } finally {
        _reloading = false;
        if (_reloadQueued && mounted) {
          _reloadQueued = false;
          _scheduleRefresh();
        }
      }
    });
  }

  Future<void> _loadMedia({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _errorMessage = null;
      });
    }

    try {
      final permStatus = await widget.channel.invokeMapMethod<String, dynamic>(
        'checkPermissions',
      );
      final granted = permStatus?['granted'] == true;
      _isPartialAccess = permStatus?['partial'] == true;

      if (!granted) {
        final req = await widget.channel.invokeMapMethod<String, dynamic>(
          'requestPermissions',
        );
        final reqGranted = req?['granted'] == true;
        _isPartialAccess = req?['partial'] == true;
        if (!reqGranted) {
          if (mounted) {
            setState(() {
              _loading = false;
              _errorMessage = 'PERMISSION_DENIED';
            });
          }
          return;
        }
      }

      final rawData = await widget.channel
          .invokeListMethod<Map<dynamic, dynamic>>('queryMedia');
      if (rawData != null && mounted) {
        _allItems.clear();
        for (final itemMap in rawData) {
          _allItems.add(AndroidMediaItem.fromMap(itemMap));
        }
        // The phone returns photos and videos as two lists; show them as one,
        // newest first, so a fresh video is not buried under 500 photos.
        _allItems.sort((a, b) {
          final byDate = b.dateAdded.compareTo(a.dateAdded);
          return byDate != 0 ? byDate : b.mediaId.compareTo(a.mediaId);
        });
        // Retain only selected tokens that still exist
        final validTokens = _allItems.map((e) => e.token).toSet();
        _selectedTokens.removeWhere((t) => !validTokens.contains(t));
      }
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    } catch (error) {
      // A failed quiet refresh keeps what is already on screen.
      if (mounted && !(silent && _allItems.isNotEmpty)) {
        setState(() {
          _loading = false;
          _errorMessage = error.toString();
        });
      }
    }
  }

  List<AndroidMediaItem> get _filteredItems {
    switch (_filter) {
      case MediaFilter.photos:
        return _allItems.where((item) => item.isImage).toList();
      case MediaFilter.videos:
        return _allItems.where((item) => item.isVideo).toList();
      case MediaFilter.all:
        return _allItems;
    }
  }

  int get _photoCount => _allItems.where((item) => item.isImage).length;
  int get _videoCount => _allItems.where((item) => item.isVideo).length;

  void _toggleSelection(String token) {
    setState(() {
      if (_selectedTokens.contains(token)) {
        _selectedTokens.remove(token);
      } else {
        if (_selectedTokens.length >= widget.maxSelection) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                context.trf('Maximum of {max} items reached', {
                  'max': '${widget.maxSelection}',
                }),
              ),
              duration: const Duration(seconds: 2),
            ),
          );
          return;
        }
        _selectedTokens.add(token);
      }
    });
  }

  void _openPreview(AndroidMediaItem item) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AndroidMediaPreviewDialog(
        item: item,
        channel: widget.channel,
        isSelected: _selectedTokens.contains(item.token),
        onToggleSelection: () => _toggleSelection(item.token),
      ),
    );
  }

  Future<void> _confirmSelection() async {
    if (_selectedTokens.isEmpty || _confirming) return;
    setState(() => _confirming = true);

    try {
      final confirmed = await widget.channel
          .invokeListMethod<Map<dynamic, dynamic>>('confirmSelection', {
            'tokens': _selectedTokens,
          });
      if (confirmed != null && mounted) {
        final result = confirmed
            .map((item) => item.map((k, v) => MapEntry(k.toString(), v)))
            .toList();
        Navigator.pop(context, result);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final crossAxisCount = width < 500 ? 3 : (width < 800 ? 4 : 5);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.tr('Select media')),
            Text(
              context.trf('Selected: {count} / {max}', {
                'count': '${_selectedTokens.length}',
                'max': '${widget.maxSelection}',
              }),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          if (_selectedTokens.isNotEmpty)
            TextButton(
              onPressed: () => setState(() => _selectedTokens.clear()),
              child: Text(context.tr('Clear')),
            ),
        ],
      ),
      body: Column(
        children: [
          // Filter Tabs
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 12.0,
              vertical: 8.0,
            ),
            child: Row(
              children: [
                _buildFilterChip(
                  label: context.tr('All'),
                  count: _allItems.length,
                  filter: MediaFilter.all,
                  theme: theme,
                ),
                const SizedBox(width: 8),
                _buildFilterChip(
                  label: context.tr('Photos'),
                  count: _photoCount,
                  filter: MediaFilter.photos,
                  theme: theme,
                ),
                const SizedBox(width: 8),
                _buildFilterChip(
                  label: context.tr('Videos'),
                  count: _videoCount,
                  filter: MediaFilter.videos,
                  theme: theme,
                ),
              ],
            ),
          ),

          // Android 14+ Partial photo access banner
          if (_isPartialAccess)
            MaterialBanner(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              leading: const Icon(FluentIcons.image_multiple_24_regular),
              content: Text(
                context.tr(
                  'Showing photos allowed by system. Tap to select more.',
                ),
                style: theme.textTheme.bodySmall,
              ),
              actions: [
                TextButton(
                  onPressed: () async {
                    await widget.channel.invokeMethod<void>(
                      'requestPermissions',
                    );
                    _loadMedia();
                  },
                  child: Text(context.tr('Manage')),
                ),
              ],
            ),

          // Main gallery grid or status
          Expanded(child: _buildContent(crossAxisCount, theme)),

          // Bottom Confirmation Bar
          _buildBottomBar(theme),
        ],
      ),
    );
  }

  Widget _buildFilterChip({
    required String label,
    required int count,
    required MediaFilter filter,
    required ThemeData theme,
  }) {
    final selected = _filter == filter;
    return ChoiceChip(
      selected: selected,
      label: Text('$label ($count)'),
      onSelected: (_) => setState(() => _filter = filter),
    );
  }

  Widget _buildContent(int crossAxisCount, ThemeData theme) {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(context.tr('Loading media…')),
          ],
        ),
      );
    }

    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                FluentIcons.lock_closed_24_regular,
                size: 56,
                color: theme.colorScheme.error,
              ),
              const SizedBox(height: 16),
              Text(
                context.tr(
                  'Media access is required to choose photos and videos.',
                ),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _loadMedia,
                icon: const Icon(FluentIcons.arrow_clockwise_24_regular),
                label: Text(context.tr('Grant access')),
              ),
            ],
          ),
        ),
      );
    }

    final items = _filteredItems;
    if (items.isEmpty) {
      final message = switch (_filter) {
        MediaFilter.photos => context.tr('No photos found.'),
        MediaFilter.videos => context.tr('No videos found.'),
        MediaFilter.all => context.tr('No media files found.'),
      };
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              FluentIcons.image_multiple_24_regular,
              size: 56,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(message, style: theme.textTheme.bodyLarge),
          ],
        ),
      );
    }

    return GridView.builder(
      key: const ValueKey('android-media-grid'),
      padding: const EdgeInsets.all(3.0),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        crossAxisSpacing: 3.0,
        mainAxisSpacing: 3.0,
        childAspectRatio: 1.0,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        final isSelected = _selectedTokens.contains(item.token);
        final selectionIndex = isSelected
            ? _selectedTokens.indexOf(item.token) + 1
            : 0;

        return _MediaGridTile(
          key: ValueKey('media-tile-${item.token}'),
          item: item,
          channel: widget.channel,
          isSelected: isSelected,
          selectionIndex: selectionIndex,
          onTap: () => _toggleSelection(item.token),
          onPreview: () => _openPreview(item),
        );
      },
    );
  }

  Widget _buildBottomBar(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.3)),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 4,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: Text(
                _selectedTokens.isEmpty
                    ? context.tr('Select media items')
                    : context.trf('Selected: {count}', {
                        'count': '${_selectedTokens.length}',
                      }),
                style: theme.textTheme.titleMedium,
              ),
            ),
            FilledButton.icon(
              key: const ValueKey('confirm-selection-button'),
              onPressed: _selectedTokens.isNotEmpty && !_confirming
                  ? _confirmSelection
                  : null,
              icon: _confirming
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(FluentIcons.checkmark_24_regular),
              label: Text(
                context.trf('Select ({count})', {
                  'count': '${_selectedTokens.length}',
                }),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MediaGridTile extends StatelessWidget {
  const _MediaGridTile({
    super.key,
    required this.item,
    required this.channel,
    required this.isSelected,
    required this.selectionIndex,
    required this.onTap,
    required this.onPreview,
  });

  final AndroidMediaItem item;
  final MethodChannel channel;
  final bool isSelected;
  final int selectionIndex;
  final VoidCallback onTap;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InkWell(
      onTap: onTap,
      onLongPress: onPreview,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Thumbnail image
          _ThumbnailImage(
            channel: channel,
            token: item.token,
            isVideo: item.isVideo,
          ),

          // Selected overlay tint
          if (isSelected)
            Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.25),
                border: Border.all(
                  color: theme.colorScheme.primary,
                  width: 3.0,
                ),
              ),
            ),

          // Selection checkmark & order badge (top-right)
          Positioned(
            top: 6,
            right: 6,
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isSelected ? theme.colorScheme.primary : Colors.black38,
                border: Border.all(color: Colors.white, width: 1.5),
              ),
              child: Center(
                child: isSelected
                    ? Text(
                        '$selectionIndex',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),

          // Video duration indicator (bottom-right)
          if (item.isVideo && item.formattedDuration.isNotEmpty)
            Positioned(
              bottom: 6,
              right: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      FluentIcons.play_24_filled,
                      size: 12,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      item.formattedDuration,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Preview button (bottom-left)
          Positioned(
            bottom: 4,
            left: 4,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: onPreview,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    FluentIcons.full_screen_maximize_24_regular,
                    size: 16,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThumbnailImage extends StatefulWidget {
  const _ThumbnailImage({
    required this.channel,
    required this.token,
    required this.isVideo,
  });

  final MethodChannel channel;
  final String token;
  final bool isVideo;

  @override
  State<_ThumbnailImage> createState() => _ThumbnailImageState();
}

class _ThumbnailImageState extends State<_ThumbnailImage> {
  Uint8List? _bytes;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void didUpdateWidget(covariant _ThumbnailImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.token != widget.token) {
      _bytes = null;
      _loaded = false;
      _fetch();
    }
  }

  Future<void> _fetch() async {
    final thumb = await CompanionThumbnailManager.instance.getThumbnail(
      widget.channel,
      widget.token,
      width: 256,
      height: 256,
    );
    if (mounted) {
      setState(() {
        _bytes = thumb;
        _loaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_bytes != null) {
      return Image.memory(
        _bytes!,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) => _buildFallback(),
      );
    }
    if (_loaded) {
      return _buildFallback();
    }
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          widget.isVideo
              ? FluentIcons.video_24_regular
              : FluentIcons.image_24_regular,
          color: Theme.of(context).colorScheme.outline,
          size: 28,
        ),
      ),
    );
  }

  Widget _buildFallback() {
    return Container(
      color: Colors.black12,
      child: Center(
        child: Icon(
          widget.isVideo
              ? FluentIcons.video_24_filled
              : FluentIcons.image_24_filled,
          color: Colors.black38,
          size: 28,
        ),
      ),
    );
  }
}

class AndroidMediaPreviewDialog extends StatefulWidget {
  const AndroidMediaPreviewDialog({
    super.key,
    required this.item,
    required this.channel,
    required this.isSelected,
    required this.onToggleSelection,
  });

  final AndroidMediaItem item;
  final MethodChannel channel;
  final bool isSelected;
  final VoidCallback onToggleSelection;

  @override
  State<AndroidMediaPreviewDialog> createState() =>
      _AndroidMediaPreviewDialogState();
}

class _AndroidMediaPreviewDialogState extends State<AndroidMediaPreviewDialog> {
  late bool _selected;
  Uint8List? _previewBytes;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _selected = widget.isSelected;
    _loadHighRes();
  }

  Future<void> _loadHighRes() async {
    final bytes = await CompanionThumbnailManager.instance.getThumbnail(
      widget.channel,
      widget.item.token,
      width: 800,
      height: 800,
    );
    if (mounted) {
      setState(() {
        _previewBytes = bytes;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500, maxHeight: 650),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Preview Image / Video frame
            Expanded(
              child: Container(
                color: Colors.black,
                child: _previewBytes != null
                    ? Image.memory(
                        _previewBytes!,
                        fit: BoxFit.contain,
                        errorBuilder: (context, error, stackTrace) => Center(
                          child: Icon(
                            widget.item.isVideo
                                ? FluentIcons.video_24_filled
                                : FluentIcons.image_24_filled,
                            size: 64,
                            color: Colors.white54,
                          ),
                        ),
                      )
                    : (_loading
                          ? const Center(
                              child: CircularProgressIndicator(
                                color: Colors.white,
                              ),
                            )
                          : Center(
                              child: Icon(
                                widget.item.isVideo
                                    ? FluentIcons.video_24_filled
                                    : FluentIcons.image_24_filled,
                                size: 64,
                                color: Colors.white54,
                              ),
                            )),
              ),
            ),

            // Metadata & details
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.item.name,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text(
                        context.trf('Size: {size}', {
                          'size': widget.item.formattedSize,
                        }),
                        style: theme.textTheme.bodySmall,
                      ),
                      Text(
                        context.trf('Type: {type}', {
                          'type': widget.item.mimeType,
                        }),
                        style: theme.textTheme.bodySmall,
                      ),
                      if (widget.item.isVideo &&
                          widget.item.formattedDuration.isNotEmpty)
                        Text(
                          context.trf('Duration: {duration}', {
                            'duration': widget.item.formattedDuration,
                          }),
                          style: theme.textTheme.bodySmall,
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('preview-toggle-button'),
                        onPressed: () {
                          widget.onToggleSelection();
                          setState(() => _selected = !_selected);
                        },
                        icon: Icon(
                          _selected
                              ? FluentIcons.checkmark_circle_24_filled
                              : FluentIcons.circle_24_regular,
                        ),
                        label: Text(
                          _selected
                              ? context.tr('Deselect item')
                              : context.tr('Select item'),
                        ),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(context.tr('Close')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
